// sherpa-onnx/csrc/online-qwen3-asr-recognizer.cc
//
// Copyright (c)  2026 VoiceHub Team & Xiaomi Corporation

#include "sherpa-onnx/csrc/online-qwen3-asr-recognizer.h"

#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>
#include <cstring>
#include <limits>
#include <numeric>
#include <sstream>
#include <utility>
#include <vector>

#include "onnxruntime_cxx_api.h"
#include "sherpa-onnx/csrc/math.h"
#include "sherpa-onnx/csrc/offline-model-config.h"
#include "sherpa-onnx/csrc/offline-qwen3-asr-model.h"
#include "sherpa-onnx/csrc/offline-stream.h"
#include "sherpa-onnx/csrc/onnx-utils.h"
#include "sherpa-onnx/csrc/online-qwen3-asr-stream.h"
#include "sherpa-onnx/csrc/online-qwen3-asr-stream-impl.h"
#include "sherpa-onnx/csrc/qwen-asr-tokenizer.h"

namespace sherpa_onnx {

constexpr int32_t kQwen3ChunkSize = 100;
constexpr int32_t kQwen3MelDim = 128;
constexpr char kQwen3SystemPromptPrefix[] = "<|im_start|>system\n";
constexpr char kQwen3SystemPromptSuffix[] =
    "<|im_end|>\n<|im_start|>user\n<|audio_start|>";

static int32_t FeatToAudioTokensLen(int32_t feat_len, int32_t chunk_size) {
  if (feat_len <= 0 || chunk_size <= 0) return 0;

  auto conv_out_len_3x_stride2 = [](int32_t n) -> int32_t {
    int32_t x = (n + 1) / 2;
    x = (x + 1) / 2;
    return (x + 1) / 2;
  };

  auto aftercnn = [](int32_t x) -> int32_t {
    if (x <= 0) return 0;
    x = (x - 1) / 2 + 1;
    x = (x - 1) / 2 + 1;
    return (x - 1) / 2 + 1;
  };

  const int32_t cs = chunk_size;
  const int32_t full = feat_len / cs;
  const int32_t rem = feat_len % cs;
  const int32_t tn = conv_out_len_3x_stride2(cs);

  int32_t out = full * tn;
  if (rem > 0) {
    out += aftercnn(rem);
  }
  return std::max(out, 0);
}

static Ort::Value TruncateAudioFeatures(Ort::Value audio_features,
                                        int32_t keep_frames,
                                        OrtAllocator *allocator) {
  if (keep_frames <= 0) return audio_features;

  auto info = audio_features.GetTensorTypeAndShapeInfo();
  auto shape = info.GetShape();
  if (shape.size() != 3 || shape[0] != 1 || shape[1] <= 0 || shape[2] <= 0) {
    return audio_features;
  }

  int32_t A = static_cast<int32_t>(shape[1]);
  int32_t H = static_cast<int32_t>(shape[2]);
  if (keep_frames >= A) {
    return audio_features;
  }

  auto elem_type =
      static_cast<ONNXTensorElementDataType>(info.GetElementType());
  std::array<int64_t, 3> new_shape{1, static_cast<int64_t>(keep_frames), H};
  Ort::Value truncated = Ort::Value::CreateTensor(
      allocator, new_shape.data(), new_shape.size(), elem_type);

  if (elem_type == ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT) {
    const float *src = audio_features.GetTensorData<float>();
    float *dst = truncated.GetTensorMutableData<float>();
    std::memcpy(
        dst, src,
        static_cast<size_t>(keep_frames) * static_cast<size_t>(H) * sizeof(float));
  } else {
    const uint16_t *src = audio_features.GetTensorData<uint16_t>();
    uint16_t *dst = truncated.GetTensorMutableData<uint16_t>();
    std::memcpy(
        dst, src,
        static_cast<size_t>(keep_frames) * static_cast<size_t>(H) *
            sizeof(uint16_t));
  }

  return truncated;
}

static int64_t SampleGreedyToken(const Ort::Value &logits, int32_t step_index) {
  auto info = logits.GetTensorTypeAndShapeInfo();
  auto shape = info.GetShape();
  int32_t seq_len = static_cast<int32_t>(shape[1]);
  int32_t vocab_size = static_cast<int32_t>(shape[2]);
  if (step_index < 0) step_index = seq_len - 1;

  auto elem_type =
      static_cast<ONNXTensorElementDataType>(info.GetElementType());
  if (elem_type == ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT) {
    const float *p = logits.GetTensorData<float>() +
                     static_cast<size_t>(step_index) * vocab_size;
    return std::distance(p, std::max_element(p, p + vocab_size));
  } else {
    const uint16_t *p = logits.GetTensorData<uint16_t>() +
                        static_cast<size_t>(step_index) * vocab_size;
    float max_v = -std::numeric_limits<float>::infinity();
    int64_t max_idx = 0;
    for (int32_t i = 0; i < vocab_size; ++i) {
      float v = HalfBitsToFloat(p[i]);
      if (v > max_v) {
        max_v = v;
        max_idx = i;
      }
    }
    return max_idx;
  }
}

static void RemoveUtf8ReplacementChars(std::string *s) {
  if (!s || s->empty()) return;
  const std::string bad = "\xEF\xBF\xBD";
  size_t p = 0;
  while ((p = s->find(bad, p)) != std::string::npos) {
    s->erase(p, bad.size());
  }
}

static std::vector<std::string> Utf8ToChars(const std::string &str) {
  std::vector<std::string> chars;
  for (size_t i = 0; i < str.size();) {
    unsigned char c = static_cast<unsigned char>(str[i]);
    size_t len = 1;
    if ((c & 0x80) == 0) {
      len = 1;
    } else if ((c & 0xE0) == 0xC0) {
      len = 2;
    } else if ((c & 0xF0) == 0xE0) {
      len = 3;
    } else if ((c & 0xF8) == 0xF0) {
      len = 4;
    }
    if (i + len > str.size()) {
      len = str.size() - i;
    }
    chars.push_back(str.substr(i, len));
    i += len;
  }
  return chars;
}

static std::string JoinChars(const std::vector<std::string> &chars,
                             size_t start, size_t count) {
  std::string result;
  size_t end = std::min(start + count, chars.size());
  for (size_t i = start; i < end; ++i) {
    result += chars[i];
  }
  return result;
}

static size_t GetLcpLength(const std::vector<std::string> &a,
                           const std::vector<std::string> &b) {
  size_t n = std::min(a.size(), b.size());
  size_t lcp = 0;
  while (lcp < n && a[lcp] == b[lcp]) {
    lcp++;
  }
  return lcp;
}

static std::string EscapeJsonString(const std::string &s) {
  std::ostringstream o;
  for (auto c : s) {
    if (c == '"') {
      o << "\\\"";
    } else if (c == '\\') {
      o << "\\\\";
    } else if (c == '\b') {
      o << "\\b";
    } else if (c == '\f') {
      o << "\\f";
    } else if (c == '\n') {
      o << "\\n";
    } else if (c == '\r') {
      o << "\\r";
    } else if (c == '\t') {
      o << "\\t";
    } else if (static_cast<unsigned char>(c) <= '\x1f') {
      char buf[8];
      snprintf(buf, sizeof(buf), "\\u%04x", c);
      o << buf;
    } else {
      o << c;
    }
  }
  return o.str();
}

class OnlineQwen3AsrRecognizer::Impl {
 public:
  explicit Impl(const OnlineQwen3ASRModelConfig &config)
      : config_(config),
        memory_info_(Ort::MemoryInfo::CreateCpu(OrtDeviceAllocator,
                                                OrtMemTypeDefault)) {
    OfflineModelConfig offline_config;
    offline_config.qwen3_asr.conv_frontend = config.conv_frontend;
    offline_config.qwen3_asr.encoder = config.encoder;
    offline_config.qwen3_asr.decoder = config.decoder;
    offline_config.qwen3_asr.tokenizer = config.tokenizer;
    offline_config.qwen3_asr.hotwords = config.hotwords;
    offline_config.qwen3_asr.max_total_len = config.max_total_len;
    offline_config.qwen3_asr.max_new_tokens = config.max_new_tokens;
    offline_config.qwen3_asr.temperature = config.temperature;
    offline_config.qwen3_asr.top_p = config.top_p;
    offline_config.qwen3_asr.seed = config.seed;
    offline_config.num_threads = config.num_threads;
    offline_config.provider = config.provider;
    offline_config.debug = config.debug;

    model_ = std::make_unique<OfflineQwen3ASRModel>(offline_config);
    tokenizer_ = std::make_unique<QwenAsrTokenizer>(config.tokenizer);

    const std::string before_utf8 =
        std::string(kQwen3SystemPromptPrefix) + kQwen3SystemPromptSuffix;
    prompt_ids_before_ = tokenizer_->Encode(before_utf8);
    audio_pad_ids_ = tokenizer_->Encode("<|audio_pad|>");
    prompt_ids_after_ =
        tokenizer_->Encode("<|audio_end|><|im_end|>\n<|im_start|>assistant\n");
    eos_id_ = tokenizer_->GetEosTokenId();
    endoftext_id_ = tokenizer_->GetTokenId("<|endoftext|>");
    im_end_id_ = tokenizer_->GetTokenId("<|im_end|>");
    pad_id_ = tokenizer_->GetTokenId("<|padding|>");
    asr_text_token_id_ = tokenizer_->GetTokenId("<asr_text>");
  }

  std::unique_ptr<OnlineQwen3AsrStream> CreateStream() const {
    auto cache_kv = model_->CreateEmptyKVCache(1);
    auto stream_impl = std::make_unique<OnlineQwen3AsrStream::Impl>(std::move(cache_kv));
    return std::make_unique<OnlineQwen3AsrStream>(std::move(stream_impl));
  }

  bool IsReady(OnlineQwen3AsrStream *stream) const {
    if (!stream) return false;
    auto impl = stream->GetImpl();
    const auto &buf = impl->GetAudioBuffer();
    int32_t offset = impl->GetLastProcessedSampleIdx();
    int32_t remaining = static_cast<int32_t>(buf.size()) - offset;

    const int32_t chunk_samples =
        static_cast<int32_t>(16000 * (config_.chunk_size_ms / 1000.0f));

    if (remaining >= chunk_samples) {
      return true;
    }
    if (impl->IsInputFinished() && remaining > 0) {
      return true;
    }
    return false;
  }

  void DecodeStream(OnlineQwen3AsrStream *stream) const {
    if (!stream) return;
    auto impl = stream->GetImpl();

    const auto &audio_buf = impl->GetAudioBuffer();
    int32_t sample_offset = impl->GetLastProcessedSampleIdx();
    int32_t remaining_samples =
        static_cast<int32_t>(audio_buf.size()) - sample_offset;
    if (remaining_samples <= 0) {
      return;
    }

    const int32_t target_sr = 16000;
    const int32_t chunk_samples =
        static_cast<int32_t>(target_sr * (config_.chunk_size_ms / 1000.0f));

    if (remaining_samples < chunk_samples && !impl->IsInputFinished()) {
      return;
    }

    int32_t cur_len = std::min<int32_t>(chunk_samples, remaining_samples);
    std::vector<float> padded_chunk;
    const float *chunk_ptr = nullptr;
    if (cur_len < chunk_samples) {
      padded_chunk.resize(chunk_samples, 0.0f);
      if (cur_len > 0) {
        std::copy(audio_buf.data() + sample_offset,
                  audio_buf.data() + sample_offset + cur_len,
                  padded_chunk.begin());
      }
      chunk_ptr = padded_chunk.data();
    } else {
      chunk_ptr = audio_buf.data() + sample_offset;
    }

    // 1. Acoustic FrontEnd & Encoder
    auto enc_start = std::chrono::steady_clock::now();
    OfflineStream feat_stream(WhisperTag{kQwen3MelDim});
    feat_stream.AcceptWaveform(target_sr, chunk_ptr, chunk_samples);
    std::vector<float> f = feat_stream.GetFrames();

    int32_t num_frames =
        static_cast<int32_t>(f.size() / static_cast<size_t>(kQwen3MelDim));
    if (num_frames < 2) {
      impl->SetLastProcessedSampleIdx(sample_offset + cur_len);
      return;
    }

    NormalizeWhisperFeatures(f.data(), num_frames, kQwen3MelDim);

    int32_t F = kQwen3MelDim;
    std::array<int64_t, 3> conv_input_shape{1, static_cast<int64_t>(num_frames),
                                            static_cast<int64_t>(F)};
    Ort::Value conv_input = Ort::Value::CreateTensor<float>(
        memory_info_, f.data(), static_cast<size_t>(num_frames) * F,
        conv_input_shape.data(), conv_input_shape.size());

    Ort::Value conv_output = model_->ForwardConvFrontend(std::move(conv_input));
    auto conv_shape = conv_output.GetTensorTypeAndShapeInfo().GetShape();
    int32_t conv_num_frames = static_cast<int32_t>(conv_shape[1]);
    int32_t expected_audio_token_len =
        FeatToAudioTokensLen(num_frames, kQwen3ChunkSize);
    int32_t valid_frames = std::min(expected_audio_token_len, conv_num_frames);

    auto mask_buf =
        std::make_unique<bool[]>(static_cast<size_t>(conv_num_frames));
    std::fill_n(mask_buf.get(), static_cast<size_t>(valid_frames), true);
    std::array<int64_t, 2> tok_mask_shape{1, conv_num_frames};
    Ort::Value feat_mask = Ort::Value::CreateTensor<bool>(
        memory_info_, mask_buf.get(), static_cast<size_t>(conv_num_frames),
        tok_mask_shape.data(), tok_mask_shape.size());

    Ort::Value audio_feats =
        model_->ForwardEncoder(std::move(conv_output), std::move(feat_mask));
    audio_feats = TruncateAudioFeatures(std::move(audio_feats), valid_frames,
                                        model_->Allocator());

    auto af_shape = audio_feats.GetTensorTypeAndShapeInfo().GetShape();
    int32_t chunk_audio_tokens = static_cast<int32_t>(af_shape[1]);

    // 2. Incremental Audio Prefill into In-Place KV Cache
    auto prefill_start = std::chrono::steady_clock::now();
    std::vector<int64_t> inc_input_ids;
    int32_t start_pos = 0;
    const auto &prev_confirmed_tokens = impl->GetConfirmedTokens();

    if (impl->GetProcessedAudioTokens() == 0) {
      inc_input_ids.insert(inc_input_ids.end(), prompt_ids_before_.begin(),
                           prompt_ids_before_.end());
      for (int32_t k = 0; k < chunk_audio_tokens; ++k) {
        inc_input_ids.insert(inc_input_ids.end(), audio_pad_ids_.begin(),
                             audio_pad_ids_.end());
      }
      inc_input_ids.insert(inc_input_ids.end(), prompt_ids_after_.begin(),
                           prompt_ids_after_.end());
      start_pos = 0;
    } else {
      start_pos = static_cast<int32_t>(prompt_ids_before_.size()) +
                  impl->GetProcessedAudioTokens();
      for (int32_t k = 0; k < chunk_audio_tokens; ++k) {
        inc_input_ids.insert(inc_input_ids.end(), audio_pad_ids_.begin(),
                             audio_pad_ids_.end());
      }
      inc_input_ids.insert(inc_input_ids.end(), prompt_ids_after_.begin(),
                           prompt_ids_after_.end());
      // Append previously confirmed tokens to resume generation from last confirmed state
      inc_input_ids.insert(inc_input_ids.end(), prev_confirmed_tokens.begin(),
                           prev_confirmed_tokens.end());
    }

    int32_t inc_len = static_cast<int32_t>(inc_input_ids.size());
    std::array<int64_t, 2> ids_shape{1, inc_len};
    Ort::Value input_ids_tensor = Ort::Value::CreateTensor<int64_t>(
        memory_info_, inc_input_ids.data(), inc_input_ids.size(),
        ids_shape.data(), ids_shape.size());

    std::array<int64_t, 2> attn_mask_shape{1, inc_len};
    std::vector<int64_t> attn_mask_vec(inc_len, 1);
    Ort::Value attention_mask = Ort::Value::CreateTensor<int64_t>(
        memory_info_, attn_mask_vec.data(), attn_mask_vec.size(),
        attn_mask_shape.data(), attn_mask_shape.size());

    std::array<int64_t, 1> pos_shape{inc_len};
    Ort::Value cache_position = Ort::Value::CreateTensor<int64_t>(
        model_->Allocator(), pos_shape.data(), pos_shape.size());
    int64_t *pos_ptr = cache_position.GetTensorMutableData<int64_t>();
    std::iota(pos_ptr, pos_ptr + inc_len, static_cast<int64_t>(start_pos));

    Ort::Value audio_feats_view = View(&audio_feats);
    auto tmp = model_->ForwardLLM(
        std::move(input_ids_tensor), std::move(audio_feats_view),
        std::move(attention_mask), cache_position, impl->GetCacheKv());
    Ort::Value logits = std::move(tmp.first);
    auto kv_outputs = std::move(tmp.second);

    model_->ApplyKvDeltaInplace(&impl->GetCacheKv(), kv_outputs,
                                cache_position);

    auto prefill_end = std::chrono::steady_clock::now();
    float prefill_ms = std::chrono::duration_cast<std::chrono::milliseconds>(
                           prefill_end - prefill_start)
                           .count();

    impl->SetProcessedAudioTokens(impl->GetProcessedAudioTokens() +
                                  chunk_audio_tokens);
    impl->SetLastProcessedSampleIdx(sample_offset + cur_len);

    // 3. Autoregressive Decode Step (Bounded tokens per streaming chunk)
    auto decode_start = std::chrono::steady_clock::now();
    std::vector<int64_t> newly_generated_tokens;
    int64_t next_id = SampleGreedyToken(logits, -1);
    int32_t cur_decode_pos = start_pos + inc_len;

    if (!IsEos(next_id)) {
      newly_generated_tokens.push_back(next_id);
    }

    const int32_t default_max_tokens =
        config_.max_new_tokens > 0 ? config_.max_new_tokens : 32;
    int32_t step_max_tokens =
        impl->GetOptionInt("max_new_tokens", default_max_tokens);
    if (step_max_tokens <= 0) {
      step_max_tokens = default_max_tokens;
    }

    // Ensure we do not overflow KV cache capacity
    int32_t kv_remaining = model_->GetMaxTotalLen() - cur_decode_pos;
    if (kv_remaining > 0 && step_max_tokens > kv_remaining) {
      step_max_tokens = kv_remaining;
    }
    const size_t max_tokens_this_step =
        static_cast<size_t>(std::max<int32_t>(0, step_max_tokens));

    while (!IsEos(next_id) &&
           newly_generated_tokens.size() < max_tokens_this_step) {
      std::vector<int64_t> one_id{next_id};
      std::array<int64_t, 2> one_shape{1, 1};
      Ort::Value one_tensor = Ort::Value::CreateTensor<int64_t>(
          memory_info_, one_id.data(), 1, one_shape.data(), 2);

      std::array<int64_t, 2> one_mask_shape{1, 1};
      std::vector<int64_t> one_mask_vec{1};
      Ort::Value one_mask = Ort::Value::CreateTensor<int64_t>(
          memory_info_, one_mask_vec.data(), 1, one_mask_shape.data(), 2);

      std::array<int64_t, 1> one_pos_shape{1};
      Ort::Value one_pos = Ort::Value::CreateTensor<int64_t>(
          model_->Allocator(), one_pos_shape.data(), 1);
      one_pos.GetTensorMutableData<int64_t>()[0] =
          static_cast<int64_t>(cur_decode_pos);

      Ort::Value audio_view_dec = View(&audio_feats);

      auto dec_step_tmp = model_->ForwardLLM(
          std::move(one_tensor), std::move(audio_view_dec), std::move(one_mask),
          one_pos, impl->GetCacheKv());
      model_->ApplyKvDeltaInplace(&impl->GetCacheKv(), dec_step_tmp.second,
                                  one_pos);

      next_id = SampleGreedyToken(dec_step_tmp.first, 0);
      if (IsEos(next_id)) break;
      newly_generated_tokens.push_back(next_id);
      cur_decode_pos++;
    }
    auto decode_end = std::chrono::steady_clock::now();
    float dec_ms = std::chrono::duration_cast<std::chrono::milliseconds>(
                       decode_end - decode_start)
                       .count();

    impl->SetCurrentKvLen(cur_decode_pos);

    // 4. Token Assembly & Bounded Fixed Rollback
    std::vector<int64_t> all_tokens = prev_confirmed_tokens;
    all_tokens.insert(all_tokens.end(), newly_generated_tokens.begin(),
                      newly_generated_tokens.end());

    int32_t max_rollback = config_.max_rollback_tokens > 0 ? config_.max_rollback_tokens : 3;
    std::vector<int64_t> next_confirmed_tokens;
    if (impl->IsInputFinished()) {
      next_confirmed_tokens = all_tokens;
    } else {
      if (all_tokens.size() > static_cast<size_t>(max_rollback)) {
        next_confirmed_tokens.assign(all_tokens.begin(),
                                     all_tokens.end() - max_rollback);
      }
    }
    impl->SetConfirmedTokens(next_confirmed_tokens);

    auto clean_prompt_tokens = [this](const std::vector<int64_t> &toks) {
      if (toks.empty() || asr_text_token_id_ < 0) return toks;
      const size_t prefix_window = std::min<size_t>(16, toks.size());
      auto it = std::find(toks.begin(), toks.begin() + prefix_window, asr_text_token_id_);
      if (it != toks.begin() + prefix_window) {
        return std::vector<int64_t>(std::next(it), toks.end());
      }
      return toks;
    };

    std::vector<int64_t> display_confirmed = clean_prompt_tokens(next_confirmed_tokens);
    std::vector<int64_t> display_all = clean_prompt_tokens(all_tokens);

    std::string confirmed_str = tokenizer_->Decode(display_confirmed);
    RemoveUtf8ReplacementChars(&confirmed_str);

    std::string all_str = tokenizer_->Decode(display_all);
    RemoveUtf8ReplacementChars(&all_str);

    auto strip_prefix_str = [](std::string &s) {
      const std::string p1 = "<asr_text>";
      auto pos = s.find(p1);
      if (pos != std::string::npos) s = s.substr(pos + p1.size());
      if (s.rfind("language Chinese", 0) == 0) s = s.substr(16);

      const std::vector<std::string> special_tokens = {
          "<|endoftext|>", "<|im_end|>", "<|im_start|>",
          "<|audio_end|>", "<|audio_pad|>", "<|padding|>"
      };
      for (const auto &token : special_tokens) {
        size_t sp = 0;
        while ((sp = s.find(token, sp)) != std::string::npos) {
          s.erase(sp, token.length());
        }
      }

      while (!s.empty() && (s.front() == ' ' || s.front() == '\n' || s.front() == '\r')) s.erase(s.begin());
      while (!s.empty() && (s.back() == ' ' || s.back() == '\n' || s.back() == '\r')) s.pop_back();
    };
    strip_prefix_str(confirmed_str);
    strip_prefix_str(all_str);

    std::string interim_str;
    if (all_str.size() >= confirmed_str.size() &&
        all_str.compare(0, confirmed_str.size(), confirmed_str) == 0) {
      interim_str = all_str.substr(confirmed_str.size());
    } else {
      interim_str = all_str;
    }

    bool rollback_occurred = false;
    if (!impl->GetPrevHypothesis().empty() && all_str != impl->GetPrevHypothesis()) {
      if (!impl->GetConfirmedText().empty() &&
          all_str.find(impl->GetConfirmedText()) != 0) {
        rollback_occurred = true;
      }
    }

    impl->SetConfirmedText(confirmed_str);
    impl->SetInterimText(interim_str);
    impl->SetPrevHypothesis(all_str);

    // 5. Construct Result & JSON
    int32_t num_generated = static_cast<int32_t>(newly_generated_tokens.size());
    float tokens_per_sec = (dec_ms > 0.0f && num_generated > 0)
                               ? (num_generated * 1000.0f / dec_ms)
                               : 0.0f;
    float ms_per_tok = (num_generated > 0 && dec_ms > 0.0f)
                           ? (dec_ms / num_generated)
                           : 0.0f;
    OnlineQwen3AsrResult res;
    res.text = all_str;
    res.confirmed_text = confirmed_str;
    res.interim_text = interim_str;
    res.is_rollback = rollback_occurred;
    res.prefill_time_ms = prefill_ms;
    res.decode_time_ms = dec_ms;
    res.num_generated_tokens = num_generated;
    res.tokens_per_second = tokens_per_sec;
    res.ms_per_token = ms_per_tok;

    std::ostringstream json_os;
    json_os << "{"
            << "\"text\":\"" << EscapeJsonString(res.text) << "\","
            << "\"confirmed_text\":\""
            << EscapeJsonString(res.confirmed_text) << "\","
            << "\"interim_text\":\"" << EscapeJsonString(res.interim_text)
            << "\","
            << "\"is_rollback\":" << (res.is_rollback ? "true" : "false")
            << ","
            << "\"prefill_time_ms\":" << res.prefill_time_ms << ","
            << "\"decode_time_ms\":" << res.decode_time_ms << ","
            << "\"num_generated_tokens\":" << res.num_generated_tokens << ","
            << "\"tokens_per_second\":" << res.tokens_per_second << ","
            << "\"ms_per_token\":" << res.ms_per_token << "}";
    res.json = json_os.str();

    impl->SetResult(res);
  }

  OnlineQwen3AsrResult GetResult(OnlineQwen3AsrStream *stream) const {
    if (!stream) return OnlineQwen3AsrResult();
    return stream->GetResult();
  }

  const OnlineQwen3ASRModelConfig &GetConfig() const { return config_; }

 private:
  OnlineQwen3ASRModelConfig config_;
  std::unique_ptr<OfflineQwen3ASRModel> model_;
  std::unique_ptr<QwenAsrTokenizer> tokenizer_;
  Ort::MemoryInfo memory_info_;

  std::vector<int64_t> prompt_ids_before_;
  std::vector<int64_t> audio_pad_ids_;
  std::vector<int64_t> prompt_ids_after_;
  int64_t eos_id_ = 151645;
  int64_t endoftext_id_ = -1;
  int64_t im_end_id_ = -1;
  int64_t pad_id_ = -1;
  int64_t asr_text_token_id_ = 151704;

  bool IsEos(int64_t id) const {
    if (id == eos_id_) return true;
    if (endoftext_id_ >= 0 && id == endoftext_id_) return true;
    if (im_end_id_ >= 0 && id == im_end_id_) return true;
    if (pad_id_ >= 0 && id == pad_id_) return true;
    return false;
  }
};

OnlineQwen3AsrRecognizer::OnlineQwen3AsrRecognizer(
    const OnlineQwen3ASRModelConfig &config)
    : impl_(std::make_unique<Impl>(config)) {}

OnlineQwen3AsrRecognizer::~OnlineQwen3AsrRecognizer() = default;

std::unique_ptr<OnlineQwen3AsrStream>
OnlineQwen3AsrRecognizer::CreateStream() const {
  return impl_->CreateStream();
}

bool OnlineQwen3AsrRecognizer::IsReady(OnlineQwen3AsrStream *stream) const {
  return impl_->IsReady(stream);
}

void OnlineQwen3AsrRecognizer::DecodeStream(
    OnlineQwen3AsrStream *stream) const {
  impl_->DecodeStream(stream);
}

OnlineQwen3AsrResult OnlineQwen3AsrRecognizer::GetResult(
    OnlineQwen3AsrStream *stream) const {
  return impl_->GetResult(stream);
}

const OnlineQwen3ASRModelConfig &OnlineQwen3AsrRecognizer::GetConfig() const {
  return impl_->GetConfig();
}

}  // namespace sherpa_onnx
