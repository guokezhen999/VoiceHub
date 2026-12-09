#include "llamacpp_asr.h"

#include "llama.h"
#include "ggml-backend.h"
#include "mtmd-helper.h"
#include "mtmd.h"
#include "nlohmann/json.hpp"

#include <algorithm>
#include <chrono>
#include <cstring>
#include <mutex>
#include <vector>

namespace {

std::once_flag g_llama_asr_backend_once;

void EnsureLlamaBackendInit() {
    std::call_once(g_llama_asr_backend_once, []() {
        llama_backend_init();
    });
}

// Return the byte length of the longest prefix of `s` that ends on a complete
// UTF-8 codepoint boundary (leaving any incomplete trailing multi-byte sequence
// in the remainder so it can be coalesced with the next BPE token).
size_t CompleteUtf8PrefixLength(const std::string& s) {
    const size_t len = s.size();
    size_t i = 0;
    while (i < len) {
        const unsigned char b = static_cast<unsigned char>(s[i]);
        if (b < 0x80) {
            i += 1;
            continue;
        }
        size_t need = 0;
        if ((b & 0xE0) == 0xC0) {
            need = 2;
        } else if ((b & 0xF0) == 0xE0) {
            need = 3;
        } else if ((b & 0xF8) == 0xF0) {
            need = 4;
        } else {
            // Stray continuation byte or invalid lead byte; consume 1 byte.
            i += 1;
            continue;
        }
        if (i + need > len) {
            // Check whether remaining bytes are valid continuation bytes;
            // if so, stop here and wait for the rest of the codepoint.
            bool all_cont = true;
            for (size_t k = i + 1; k < len; ++k) {
                if ((static_cast<unsigned char>(s[k]) & 0xC0) != 0x80) {
                    all_cont = false;
                    break;
                }
            }
            if (all_cont) {
                return i;
            }
            // Malformed sequence; consume the lead byte and continue.
            i += 1;
            continue;
        }
        bool valid = true;
        for (size_t k = 1; k < need; ++k) {
            if ((static_cast<unsigned char>(s[i + k]) & 0xC0) != 0x80) {
                valid = false;
                break;
            }
        }
        i += valid ? need : 1;
    }
    return i;
}

std::string TokenToPiece(const llama_vocab* vocab, llama_token token) {
    std::vector<char> buffer(64);
    int32_t size = llama_token_to_piece(vocab, token, buffer.data(),
                                        static_cast<int32_t>(buffer.size()),
                                        0, false);
    if (size < 0) {
        buffer.resize(static_cast<size_t>(-size));
        size = llama_token_to_piece(vocab, token, buffer.data(),
                                    static_cast<int32_t>(buffer.size()),
                                    0, false);
    }
    return size > 0 ? std::string(buffer.data(), static_cast<size_t>(size)) : "";
}

struct ScopedLlamaBatch {
    llama_batch batch;
    ScopedLlamaBatch(int32_t n_tokens, int32_t embd, int32_t n_seq_max)
        : batch(llama_batch_init(n_tokens, embd, n_seq_max)) {}
    ~ScopedLlamaBatch() { llama_batch_free(batch); }
    ScopedLlamaBatch(const ScopedLlamaBatch&) = delete;
    ScopedLlamaBatch& operator=(const ScopedLlamaBatch&) = delete;
};

}  // namespace

LlamaAsr::~LlamaAsr() {
    if (mtmd_ctx_) mtmd_free(mtmd_ctx_);
    if (sampler_) llama_sampler_free(sampler_);
    if (ctx_) llama_free(ctx_);
    if (model_) llama_model_free(model_);
}

bool LlamaAsr::Init(const LlamaAsrConfig& config) {
    EnsureLlamaBackendInit();

    if (mtmd_ctx_) { mtmd_free(mtmd_ctx_); mtmd_ctx_ = nullptr; }
    if (sampler_) { llama_sampler_free(sampler_); sampler_ = nullptr; }
    if (ctx_) { llama_free(ctx_); ctx_ = nullptr; }
    if (model_) { llama_model_free(model_); model_ = nullptr; }
    vocab_ = nullptr;

    config_ = config;
    error_.clear();

    llama_model_params model_params = llama_model_default_params();
    model_params.n_gpu_layers = config_.n_gpu_layers;
    model_params.use_mmap = true;
    ggml_backend_dev_t cpu_devices[] = {
        ggml_backend_dev_by_type(GGML_BACKEND_DEVICE_TYPE_CPU), nullptr};
    if (config_.n_gpu_layers == 0) model_params.devices = cpu_devices;
    model_ = llama_model_load_from_file(config_.model_path.c_str(), model_params);
    if (!model_) {
        error_ = "Failed to load ASR model: " + config_.model_path;
        return false;
    }

    vocab_ = llama_model_get_vocab(model_);
    llama_context_params context_params = llama_context_default_params();
    context_params.n_ctx = config_.n_ctx;
    context_params.n_batch = config_.n_batch;
    context_params.n_ubatch = config_.n_batch;
    if (config_.n_gpu_layers == 0) {
        context_params.offload_kqv = false;
        context_params.op_offload = false;
    }
    ctx_ = llama_init_from_model(model_, context_params);
    if (!ctx_) {
        error_ = "Failed to create ASR context";
        return false;
    }
    llama_set_n_threads(ctx_, config_.n_threads, config_.n_threads);

    mtmd_context_params mtmd_params = mtmd_context_params_default();
    mtmd_params.use_gpu = config_.n_gpu_layers != 0;
    mtmd_params.n_threads = config_.n_threads;
    mtmd_params.print_timings = false;
    mtmd_params.warmup = false;
    mtmd_ctx_ = mtmd_init_from_file(config_.mmproj_path.c_str(), model_, mtmd_params);
    if (!mtmd_ctx_) {
        error_ = "Failed to load ASR mmproj: " + config_.mmproj_path;
        return false;
    }
    if (!mtmd_support_audio(mtmd_ctx_)) {
        error_ = "The mmproj model does not support audio";
        return false;
    }

    sampler_ = llama_sampler_chain_init(llama_sampler_chain_default_params());
    llama_sampler_chain_add(sampler_, llama_sampler_init_greedy());
    return true;
}

bool LlamaAsr::IsReady() const {
    return model_ && ctx_ && mtmd_ctx_ && sampler_;
}

std::string LlamaAsr::BuildPrompt() {
    const char* model_template = llama_model_chat_template(model_, nullptr);
    const std::string content = mtmd_default_marker();
    llama_chat_message message{"user", content.c_str()};
    std::vector<char> buffer(2048);
    int32_t size = llama_chat_apply_template(model_template, &message, 1, true,
                                             buffer.data(),
                                             static_cast<int32_t>(buffer.size()));
    if (size < 0) {
        error_ = "Failed to apply Qwen3-ASR chat template";
        return "";
    }
    if (size >= static_cast<int32_t>(buffer.size())) {
        buffer.resize(static_cast<size_t>(size) + 1);
        size = llama_chat_apply_template(model_template, &message, 1, true,
                                         buffer.data(),
                                         static_cast<int32_t>(buffer.size()));
        if (size < 0) {
            error_ = "Failed to apply Qwen3-ASR chat template on retry";
            return "";
        }
    }
    return size > 0 ? std::string(buffer.data(), static_cast<size_t>(size)) : "";
}

std::string LlamaAsr::TranscribePcm(const float* samples, size_t n_samples,
                                    int32_t sample_rate) {
    error_.clear();
    if (!IsReady() || !samples || n_samples == 0) {
        error_ = "Invalid ASR PCM input";
        return "";
    }
    const int32_t expected_rate = mtmd_get_audio_sample_rate(mtmd_ctx_);
    if (sample_rate != expected_rate) {
        error_ = "Qwen3-ASR requires " + std::to_string(expected_rate) +
                 " Hz PCM input";
        return "";
    }
    mtmd_bitmap* bitmap = mtmd_bitmap_init_from_audio(n_samples, samples);
    if (!bitmap) {
        error_ = "Failed to create audio bitmap";
        return "";
    }
    std::string result = TranscribeBitmap(bitmap);
    mtmd_bitmap_free(bitmap);
    return result;
}

std::string LlamaAsr::TranscribeFile(const std::string& audio_path) {
    error_.clear();
    if (!IsReady() || audio_path.empty()) {
        error_ = "Invalid ASR audio file";
        return "";
    }
    mtmd_helper_bitmap_wrapper wrapper =
        mtmd_helper_bitmap_init_from_file(mtmd_ctx_, audio_path.c_str(), false);
    if (!wrapper.bitmap) {
        error_ = "Failed to decode audio file: " + audio_path;
        return "";
    }
    std::string result = TranscribeBitmap(wrapper.bitmap);
    mtmd_bitmap_free(wrapper.bitmap);
    if (wrapper.video_ctx) mtmd_helper_video_free(wrapper.video_ctx);
    return result;
}

std::string LlamaAsr::TranscribeBitmap(mtmd_bitmap* bitmap) {
    error_.clear();
    llama_memory_clear(llama_get_memory(ctx_), true);
    llama_sampler_reset(sampler_);

    std::string prompt = BuildPrompt();
    if (prompt.empty()) return "";

    mtmd_input_text text{prompt.c_str(), true, true};
    const mtmd_bitmap* bitmaps[] = {bitmap};
    mtmd_input_chunks* chunks = mtmd_input_chunks_init();
    if (!chunks) {
        error_ = "Failed to allocate ASR input chunks";
        return "";
    }
    int32_t result = mtmd_tokenize(mtmd_ctx_, chunks, &text, bitmaps, 1);
    if (result != 0) {
        mtmd_input_chunks_free(chunks);
        error_ = "Failed to tokenize ASR input: " + std::to_string(result);
        return "";
    }

    auto encode_start = std::chrono::steady_clock::now();
    llama_pos n_past = 0;
    result = mtmd_helper_eval_chunks(mtmd_ctx_, ctx_, chunks, 0, 0,
                                     config_.n_batch, true, &n_past);
    mtmd_input_chunks_free(chunks);
    if (result != 0) {
        error_ = "Failed to encode ASR audio: " + std::to_string(result);
        return "";
    }
    auto encode_end = std::chrono::steady_clock::now();

    auto decode_start = std::chrono::steady_clock::now();
    std::string output;
    std::string utf8_pending;
    std::vector<std::string> pieces;
    std::vector<int64_t> tokens;
    int32_t generated = 0;
    ScopedLlamaBatch batch_guard(1, 0, 1);
    llama_batch& batch = batch_guard.batch;
    batch.n_tokens = 1;
    batch.n_seq_id[0] = 1;
    batch.seq_id[0][0] = 0;
    batch.logits[0] = true;

    for (; generated < config_.max_tokens; ++generated) {
        llama_token token = llama_sampler_sample(sampler_, ctx_, -1);
        if (llama_vocab_is_eog(vocab_, token)) break;
        llama_sampler_accept(sampler_, token);
        std::string piece = TokenToPiece(vocab_, token);
        tokens.push_back(token);
        output += piece;

        utf8_pending += piece;
        const size_t complete_len = CompleteUtf8PrefixLength(utf8_pending);
        if (complete_len > 0) {
            pieces.push_back(utf8_pending.substr(0, complete_len));
            utf8_pending.erase(0, complete_len);
        }

        batch.token[0] = token;
        batch.pos[0] = n_past++;
        result = llama_decode(ctx_, batch);
        if (result != 0) {
            error_ = "Failed to decode ASR token: " + std::to_string(result);
            return "";
        }
    }
    if (!utf8_pending.empty()) {
        pieces.push_back(std::move(utf8_pending));
    }
    auto decode_end = std::chrono::steady_clock::now();

    nlohmann::json json;
    json["text"] = output;
    json["tokens"] = tokens;
    json["pieces"] = pieces;
    json["sample_rate"] = mtmd_get_audio_sample_rate(mtmd_ctx_);
    json["encoder_ms"] = std::chrono::duration<double, std::milli>(
        encode_end - encode_start).count();
    json["decoder_ms"] = std::chrono::duration<double, std::milli>(
        decode_end - decode_start).count();
    json["decoder_tokens"] = generated;
    return json.dump(-1, ' ', false, nlohmann::json::error_handler_t::replace);
}
