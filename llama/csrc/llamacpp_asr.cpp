#include "llamacpp_asr.h"

#include "llama.h"
#include "ggml-backend.h"
#include "mtmd-helper.h"
#include "mtmd.h"
#include "nlohmann/json.hpp"

#include <algorithm>
#include <chrono>
#include <cstring>
#include <vector>

namespace {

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

}  // namespace

LlamaAsr::~LlamaAsr() {
    if (mtmd_ctx_) mtmd_free(mtmd_ctx_);
    if (sampler_) llama_sampler_free(sampler_);
    if (ctx_) llama_free(ctx_);
    if (model_) llama_model_free(model_);
}

bool LlamaAsr::Init(const LlamaAsrConfig& config) {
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
    if (size > static_cast<int32_t>(buffer.size())) {
        buffer.resize(static_cast<size_t>(size));
        size = llama_chat_apply_template(model_template, &message, 1, true,
                                         buffer.data(),
                                         static_cast<int32_t>(buffer.size()));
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
    int32_t generated = 0;
    for (; generated < config_.max_tokens; ++generated) {
        llama_token token = llama_sampler_sample(sampler_, ctx_, -1);
        if (llama_vocab_is_eog(vocab_, token)) break;
        llama_sampler_accept(sampler_, token);
        output += TokenToPiece(vocab_, token);

        llama_batch batch = llama_batch_init(1, 0, 1);
        batch.n_tokens = 1;
        batch.token[0] = token;
        batch.pos[0] = n_past++;
        batch.n_seq_id[0] = 1;
        batch.seq_id[0][0] = 0;
        batch.logits[0] = true;
        result = llama_decode(ctx_, batch);
        llama_batch_free(batch);
        if (result != 0) {
            error_ = "Failed to decode ASR token: " + std::to_string(result);
            return "";
        }
    }
    auto decode_end = std::chrono::steady_clock::now();

    nlohmann::json json;
    json["text"] = output;
    json["sample_rate"] = mtmd_get_audio_sample_rate(mtmd_ctx_);
    json["encoder_ms"] = std::chrono::duration<double, std::milli>(
        encode_end - encode_start).count();
    json["decoder_ms"] = std::chrono::duration<double, std::milli>(
        decode_end - decode_start).count();
    json["decoder_tokens"] = generated;
    return json.dump();
}
