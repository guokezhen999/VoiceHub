#include "streaming_asr_pipeline.h"

#include <cstring>

// The include dir is the folder that directly contains c-api.h (set by
// build_macos.sh's -DSHERPA_ONNX_INCLUDE_DIR and by CMake's find_path), so we
// include it directly rather than via the "sherpa-onnx/c-api/" prefix.
#include "c-api.h"
#include "llamacpp_ffi.h"
#include "nlohmann/json.hpp"

namespace voice_engine {

static const int32_t kSampleRate = 16000;

static void SanitizeSpecialTokens(std::string& s) {
  size_t asr_pos = s.find("<asr_text>");
  if (asr_pos != std::string::npos) {
    s = s.substr(asr_pos + 10);
  }
  static const std::vector<std::string> kSpecials = {
      "<|endoftext|>", "<|im_end|>", "<|im_start|>",
      "<|audio_end|>", "<|audio_pad|>", "<|padding|>", "<asr_text>"
  };
  for (const auto& sp : kSpecials) {
    size_t pos = 0;
    while ((pos = s.find(sp, pos)) != std::string::npos) {
      s.erase(pos, sp.length());
    }
  }
  while (!s.empty() && (s.front() == ' ' || s.front() == '\n' || s.front() == '\r')) {
    s.erase(s.begin());
  }
}

StreamingAsrPipeline::~StreamingAsrPipeline() { Release(); }

void StreamingAsrPipeline::Release() {
  if (gguf_asr_) {
    llamacpp_destroy_asr(gguf_asr_);
    gguf_asr_ = nullptr;
  }
  if (qwen3_stream_) {
    SherpaOnnxDestroyOnlineQwen3AsrStream(qwen3_stream_);
    qwen3_stream_ = nullptr;
  }
  if (qwen3_recognizer_) {
    SherpaOnnxDestroyOnlineQwen3AsrRecognizer(qwen3_recognizer_);
    qwen3_recognizer_ = nullptr;
  }
  if (online_stream_) {
    SherpaOnnxDestroyOnlineStream(online_stream_);
    online_stream_ = nullptr;
  }
  if (online_recognizer_) {
    SherpaOnnxDestroyOnlineRecognizer(online_recognizer_);
    online_recognizer_ = nullptr;
  }
  if (offline_recognizer_) {
    SherpaOnnxDestroyOfflineRecognizer(offline_recognizer_);
    offline_recognizer_ = nullptr;
  }
  if (vad_) {
    SherpaOnnxDestroyVoiceActivityDetector(vad_);
    vad_ = nullptr;
  }
  if (circular_buffer_) {
    SherpaOnnxDestroyCircularBuffer(circular_buffer_);
    circular_buffer_ = nullptr;
  }
}

void StreamingAsrPipeline::RecreateOnlineStream() {
  if (IsQwen3()) {
    if (qwen3_stream_) {
      SherpaOnnxDestroyOnlineQwen3AsrStream(qwen3_stream_);
      qwen3_stream_ = nullptr;
    }
    qwen3_stream_ = SherpaOnnxCreateOnlineQwen3AsrStream(qwen3_recognizer_);
    return;
  }
  if (online_stream_) {
    SherpaOnnxDestroyOnlineStream(online_stream_);
    online_stream_ = nullptr;
  }
  if (online_recognizer_) {
    online_stream_ = SherpaOnnxCreateOnlineStream(online_recognizer_);
  }
}

std::string StreamingAsrPipeline::GetOnlineText() {
  if (!online_recognizer_ || !online_stream_) return "";
  const SherpaOnnxOnlineRecognizerResult* r =
      SherpaOnnxGetOnlineStreamResult(online_recognizer_, online_stream_);
  std::string text = (r && r->text) ? r->text : "";
  if (r) SherpaOnnxDestroyOnlineRecognizerResult(r);
  return text;
}

bool StreamingAsrPipeline::Init(const VoiceEngineConfig& config) {
  config_ = config;
  Release();
  pre_speech_.clear();
  pre_speech_size_ = 0;
  post_speech_size_ = 0;
  vad_ever_detected_ = false;
  total_samples_popped_ = 0;
  speech_start_sample_ = 0;
  last_endpoint_sample_ = 0;
  stream_samples_processed_ = 0;
  partial_.clear();
  confirmed_.clear();
  interim_.clear();
  is_rollback_ = false;
  finalized_.clear();
  speaking_ = false;

  // ---- VAD (silero) ----
  SherpaOnnxVadModelConfig vad_cfg;
  std::memset(&vad_cfg, 0, sizeof(vad_cfg));
  vad_cfg.silero_vad.model = config_.vad_model.c_str();
  vad_cfg.silero_vad.threshold = config_.vad_threshold;
  vad_cfg.silero_vad.min_silence_duration = config_.vad_min_silence_duration;
  vad_cfg.silero_vad.min_speech_duration = config_.vad_min_speech_duration;
  vad_cfg.silero_vad.window_size = config_.vad_window_size;
  vad_cfg.silero_vad.max_speech_duration = config_.vad_max_speech_duration;
  vad_cfg.sample_rate = config_.vad_sample_rate;
  vad_cfg.num_threads = config_.vad_num_threads;
  vad_cfg.provider = "cpu";
  vad_cfg.debug = 0;

  vad_ = SherpaOnnxCreateVoiceActivityDetector(&vad_cfg,
                                                config_.vad_buffer_size_seconds);
  if (!vad_) {
    last_error_ = "Failed to create VoiceActivityDetector";
    return false;
  }

  circular_buffer_ =
      SherpaOnnxCreateCircularBuffer(config_.circular_buffer_capacity);
  if (!circular_buffer_) {
    last_error_ = "Failed to create CircularBuffer";
    return false;
  }

  bool is_qwen3_gguf = config_.model_type == "qwen3_gguf" ||
                       (!config_.gguf_model.empty() && !config_.mmproj.empty());
  bool is_qwen3 = (config_.model_type == "qwen3" || config_.model_type == "qwen3_asr" ||
                   !config_.conv_frontend.empty());
  if (is_qwen3_gguf) {
    gguf_asr_ = llamacpp_create_asr(
        config_.gguf_model.c_str(), config_.mmproj.c_str(), config_.n_ctx,
        config_.num_threads, config_.n_gpu_layers, config_.max_new_tokens);
    if (!gguf_asr_) {
      const char* error = llamacpp_last_error();
      last_error_ = error ? error : "Failed to create llama.cpp Qwen3-ASR";
      return false;
    }
  } else if (is_qwen3) {
    SherpaOnnxOnlineQwen3AsrConfig cfg;
    std::memset(&cfg, 0, sizeof(cfg));
    cfg.model_config.conv_frontend = config_.conv_frontend.c_str();
    cfg.model_config.encoder = config_.encoder.c_str();
    cfg.model_config.decoder = config_.decoder.c_str();
    cfg.model_config.tokenizer = config_.tokenizer.c_str();
    cfg.model_config.hotwords = config_.hotwords.c_str();
    cfg.model_config.chunk_size_ms = config_.chunk_size_ms;
    cfg.model_config.max_total_len = config_.max_total_len;
    cfg.model_config.max_new_tokens = config_.max_new_tokens;
    cfg.model_config.temperature = config_.temperature;
    cfg.model_config.top_p = config_.top_p;
    cfg.model_config.seed = config_.seed;
    cfg.model_config.num_threads = config_.num_threads;
    cfg.model_config.provider = config_.provider.c_str();
    cfg.model_config.debug = config_.debug ? 1 : 0;

    qwen3_recognizer_ = SherpaOnnxCreateOnlineQwen3AsrRecognizer(&cfg);
    if (!qwen3_recognizer_) {
      last_error_ = "Failed to create OnlineQwen3AsrRecognizer";
      return false;
    }
    qwen3_stream_ = SherpaOnnxCreateOnlineQwen3AsrStream(qwen3_recognizer_);
    if (!qwen3_stream_) {
      last_error_ = "Failed to create OnlineQwen3AsrStream";
      return false;
    }
  } else if (config_.mode == AsrMode::kOnline) {
    SherpaOnnxOnlineRecognizerConfig cfg;
    std::memset(&cfg, 0, sizeof(cfg));
    cfg.feat_config.sample_rate = kSampleRate;
    cfg.feat_config.feature_dim = 80;
    cfg.model_config.transducer.encoder = config_.encoder.c_str();
    cfg.model_config.transducer.decoder = config_.decoder.c_str();
    cfg.model_config.transducer.joiner = config_.joiner.c_str();
    cfg.model_config.tokens = config_.tokens.c_str();
    cfg.model_config.num_threads = config_.num_threads;
    cfg.model_config.provider = config_.provider.c_str();
    cfg.model_config.debug = config_.debug ? 1 : 0;
    cfg.model_config.model_type = config_.model_type.c_str();
    cfg.decoding_method = config_.decoding_method.c_str();
    cfg.max_active_paths = config_.max_active_paths;
    cfg.enable_endpoint = config_.enable_endpoint ? 1 : 0;
    cfg.rule1_min_trailing_silence = config_.rule1_min_trailing_silence;
    cfg.rule2_min_trailing_silence = config_.rule2_min_trailing_silence;
    cfg.rule_fsts = "";
    cfg.rule_fars = "";

    online_recognizer_ = SherpaOnnxCreateOnlineRecognizer(&cfg);
    if (!online_recognizer_) {
      last_error_ = "Failed to create OnlineRecognizer";
      return false;
    }
    online_stream_ = SherpaOnnxCreateOnlineStream(online_recognizer_);
    if (!online_stream_) {
      last_error_ = "Failed to create OnlineStream";
      return false;
    }
  } else {
    SherpaOnnxOfflineRecognizerConfig cfg;
    std::memset(&cfg, 0, sizeof(cfg));
    cfg.feat_config.sample_rate = kSampleRate;
    cfg.feat_config.feature_dim = 80;
    cfg.model_config.transducer.encoder = config_.encoder.c_str();
    cfg.model_config.transducer.decoder = config_.decoder.c_str();
    cfg.model_config.transducer.joiner = config_.joiner.c_str();
    cfg.model_config.tokens = config_.tokens.c_str();
    cfg.model_config.num_threads = config_.num_threads;
    cfg.model_config.provider = config_.provider.c_str();
    cfg.model_config.debug = config_.debug ? 1 : 0;
    cfg.model_config.model_type = config_.model_type.c_str();
    cfg.decoding_method = config_.decoding_method.c_str();
    cfg.max_active_paths = config_.max_active_paths;
    cfg.rule_fsts = "";
    cfg.rule_fars = "";

    offline_recognizer_ = SherpaOnnxCreateOfflineRecognizer(&cfg);
    if (!offline_recognizer_) {
      last_error_ = "Failed to create OfflineRecognizer";
      return false;
    }
  }

  return true;
}

void StreamingAsrPipeline::AcceptWaveform(const float* samples, int32_t n) {
  if (!vad_ || !circular_buffer_ || !samples || n <= 0) return;

  SherpaOnnxCircularBufferPush(circular_buffer_, samples, n);
  const int32_t window = config_.vad_window_size;

  if (IsQwen3Gguf()) {
    while (SherpaOnnxCircularBufferSize(circular_buffer_) >= window) {
      const int32_t head = SherpaOnnxCircularBufferHead(circular_buffer_);
      const float* frame =
          SherpaOnnxCircularBufferGet(circular_buffer_, head, window);
      SherpaOnnxCircularBufferPop(circular_buffer_, window);
      SherpaOnnxVoiceActivityDetectorAcceptWaveform(vad_, frame, window);
      ProcessGgufLiveStream(frame, window);
      SherpaOnnxCircularBufferFree(frame);
      DrainGgufSegments();
    }
    speaking_ = SherpaOnnxVoiceActivityDetectorDetected(vad_) != 0;
    return;
  }

  if (IsQwen3()) {
    while (SherpaOnnxCircularBufferSize(circular_buffer_) >= window) {
      const int32_t head = SherpaOnnxCircularBufferHead(circular_buffer_);
      const float* w = SherpaOnnxCircularBufferGet(circular_buffer_, head, window);
      SherpaOnnxCircularBufferPop(circular_buffer_, window);
      total_samples_popped_ += window;

      SherpaOnnxVoiceActivityDetectorAcceptWaveform(vad_, w, window);

      if (SherpaOnnxVoiceActivityDetectorDetected(vad_)) {
        if (!vad_ever_detected_) {
          vad_ever_detected_ = true;
          speech_start_sample_ = total_samples_popped_ - pre_speech_size_;
          last_endpoint_sample_ = speech_start_sample_;
          stream_samples_processed_ = 0;
          for (const auto& buffered : pre_speech_) {
            SherpaOnnxOnlineQwen3AsrAcceptWaveform(qwen3_stream_, kSampleRate,
                                                  buffered.data(),
                                                  static_cast<int32_t>(buffered.size()));
            stream_samples_processed_ += static_cast<int32_t>(buffered.size());
          }
          pre_speech_.clear();
          pre_speech_size_ = 0;
        }
        post_speech_size_ = 0;
        SherpaOnnxOnlineQwen3AsrAcceptWaveform(qwen3_stream_, kSampleRate, w, window);
        stream_samples_processed_ += window;
      } else if (!vad_ever_detected_) {
        pre_speech_.emplace_back(w, w + window);
        pre_speech_size_ += window;
        while (pre_speech_size_ > config_.max_pre_speech_samples) {
          pre_speech_size_ -= static_cast<int32_t>(pre_speech_.front().size());
          pre_speech_.erase(pre_speech_.begin());
        }
      } else if (post_speech_size_ + window <= config_.max_post_speech_samples) {
        SherpaOnnxOnlineQwen3AsrAcceptWaveform(qwen3_stream_, kSampleRate, w, window);
        post_speech_size_ += window;
        stream_samples_processed_ += window;
      }

      SherpaOnnxCircularBufferFree(w);

      // Real-time decode
      if (vad_ever_detected_) {
        while (SherpaOnnxIsOnlineQwen3AsrStreamReady(qwen3_recognizer_, qwen3_stream_)) {
          SherpaOnnxDecodeOnlineQwen3AsrStream(qwen3_recognizer_, qwen3_stream_);
          const SherpaOnnxOnlineQwen3AsrResult* r =
              SherpaOnnxGetOnlineQwen3AsrResult(qwen3_recognizer_, qwen3_stream_);
          if (r) {
            confirmed_ = r->confirmed_text ? r->confirmed_text : "";
            interim_ = r->interim_text ? r->interim_text : "";
            SanitizeSpecialTokens(confirmed_);
            SanitizeSpecialTokens(interim_);
            is_rollback_ = (r->is_rollback != 0);
            partial_ = (r->text ? r->text : (confirmed_ + interim_));
            SanitizeSpecialTokens(partial_);
            SherpaOnnxDestroyOnlineQwen3AsrResult(r);
          }
        }
      }

      // Completed VAD segment signals utterance end: fallback finalize.
      while (!SherpaOnnxVoiceActivityDetectorEmpty(vad_)) {
        const SherpaOnnxSpeechSegment* seg =
            SherpaOnnxVoiceActivityDetectorFront(vad_);
        SherpaOnnxVoiceActivityDetectorPop(vad_);

        SherpaOnnxOnlineQwen3AsrInputFinished(qwen3_stream_);
        while (SherpaOnnxIsOnlineQwen3AsrStreamReady(qwen3_recognizer_, qwen3_stream_)) {
          SherpaOnnxDecodeOnlineQwen3AsrStream(qwen3_recognizer_, qwen3_stream_);
        }

        const SherpaOnnxOnlineQwen3AsrResult* r =
            SherpaOnnxGetOnlineQwen3AsrResult(qwen3_recognizer_, qwen3_stream_);
        std::string final_text = (r && r->text) ? r->text : (confirmed_ + interim_);
        SanitizeSpecialTokens(final_text);
        if (r) SherpaOnnxDestroyOnlineQwen3AsrResult(r);

        RecreateOnlineStream();
        vad_ever_detected_ = false;
        pre_speech_.clear();
        pre_speech_size_ = 0;
        post_speech_size_ = 0;
        last_endpoint_sample_ = 0;
        stream_samples_processed_ = 0;

        if (!final_text.empty()) {
          double start_sec = 0.0;
          double end_sec = 0.0;
          if (seg) {
            start_sec = seg->start / static_cast<double>(kSampleRate);
            end_sec = (seg->start + seg->n) / static_cast<double>(kSampleRate);
          }
          finalized_.push_back({final_text, start_sec, end_sec});
        }
        if (seg) {
          SherpaOnnxDestroySpeechSegment(seg);
        }
        partial_.clear();
        confirmed_.clear();
        interim_.clear();
        is_rollback_ = false;
      }
    }

    speaking_ = SherpaOnnxVoiceActivityDetectorDetected(vad_) != 0;
    return;
  }

  if (config_.mode == AsrMode::kOnline) {
    // ---- Online path ----
    while (SherpaOnnxCircularBufferSize(circular_buffer_) >= window) {
      const int32_t head = SherpaOnnxCircularBufferHead(circular_buffer_);
      const float* w = SherpaOnnxCircularBufferGet(circular_buffer_, head, window);
      SherpaOnnxCircularBufferPop(circular_buffer_, window);
      total_samples_popped_ += window;

      SherpaOnnxVoiceActivityDetectorAcceptWaveform(vad_, w, window);

      if (SherpaOnnxVoiceActivityDetectorDetected(vad_)) {
        if (!vad_ever_detected_) {
          vad_ever_detected_ = true;
          speech_start_sample_ = total_samples_popped_ - pre_speech_size_;
          last_endpoint_sample_ = speech_start_sample_;
          stream_samples_processed_ = 0;
          for (const auto& buffered : pre_speech_) {
            SherpaOnnxOnlineStreamAcceptWaveform(online_stream_, kSampleRate,
                                                 buffered.data(),
                                                 static_cast<int32_t>(buffered.size()));
            stream_samples_processed_ += static_cast<int32_t>(buffered.size());
          }
          pre_speech_.clear();
          pre_speech_size_ = 0;
        }
        post_speech_size_ = 0;
        SherpaOnnxOnlineStreamAcceptWaveform(online_stream_, kSampleRate, w, window);
        stream_samples_processed_ += window;
      } else if (!vad_ever_detected_) {
        pre_speech_.emplace_back(w, w + window);
        pre_speech_size_ += window;
        while (pre_speech_size_ > config_.max_pre_speech_samples) {
          pre_speech_size_ -= static_cast<int32_t>(pre_speech_.front().size());
          pre_speech_.erase(pre_speech_.begin());
        }
      } else if (post_speech_size_ + window <= config_.max_post_speech_samples) {
        SherpaOnnxOnlineStreamAcceptWaveform(online_stream_, kSampleRate, w, window);
        post_speech_size_ += window;
        stream_samples_processed_ += window;
      }

      // Real-time decode + native endpoint check
      if (vad_ever_detected_) {
        while (SherpaOnnxIsOnlineStreamReady(online_recognizer_, online_stream_)) {
          SherpaOnnxDecodeOnlineStream(online_recognizer_, online_stream_);
        }

        if (config_.enable_endpoint &&
            SherpaOnnxOnlineStreamIsEndpoint(online_recognizer_, online_stream_)) {
          const std::string final_text = GetOnlineText();
          if (!final_text.empty()) {
            double start_sec = last_endpoint_sample_ / static_cast<double>(kSampleRate);
            double end_sec = (last_endpoint_sample_ + stream_samples_processed_) / static_cast<double>(kSampleRate);
            finalized_.push_back({final_text, start_sec, end_sec});
          }
          RecreateOnlineStream();
          vad_ever_detected_ = false;
          pre_speech_.clear();
          pre_speech_size_ = 0;
          post_speech_size_ = 0;
          last_endpoint_sample_ = 0;
          stream_samples_processed_ = 0;
        }
      }

      // A completed VAD segment signals utterance end: fallback finalize.
      while (!SherpaOnnxVoiceActivityDetectorEmpty(vad_)) {
        const SherpaOnnxSpeechSegment* seg =
            SherpaOnnxVoiceActivityDetectorFront(vad_);
        SherpaOnnxVoiceActivityDetectorPop(vad_);

        while (SherpaOnnxIsOnlineStreamReady(online_recognizer_, online_stream_)) {
          SherpaOnnxDecodeOnlineStream(online_recognizer_, online_stream_);
        }

        const std::string final_text = GetOnlineText();
        RecreateOnlineStream();
        vad_ever_detected_ = false;
        pre_speech_.clear();
        pre_speech_size_ = 0;
        post_speech_size_ = 0;
        last_endpoint_sample_ = 0;
        stream_samples_processed_ = 0;

        if (!final_text.empty()) {
          double start_sec = 0.0;
          double end_sec = 0.0;
          if (seg) {
            start_sec = seg->start / static_cast<double>(kSampleRate);
            end_sec = (seg->start + seg->n) / static_cast<double>(kSampleRate);
          }
          finalized_.push_back({final_text, start_sec, end_sec});
        }
        if (seg) {
          SherpaOnnxDestroySpeechSegment(seg);
        }
      }

      SherpaOnnxCircularBufferFree(w);
    }

    speaking_ = SherpaOnnxVoiceActivityDetectorDetected(vad_) != 0;
    partial_ = GetOnlineText();
  } else {
    // ---- Offline path ----
    while (SherpaOnnxCircularBufferSize(circular_buffer_) >= window) {
      const int32_t head = SherpaOnnxCircularBufferHead(circular_buffer_);
      const float* w = SherpaOnnxCircularBufferGet(circular_buffer_, head, window);
      SherpaOnnxCircularBufferPop(circular_buffer_, window);
      SherpaOnnxVoiceActivityDetectorAcceptWaveform(vad_, w, window);
      SherpaOnnxCircularBufferFree(w);
    }

    speaking_ = SherpaOnnxVoiceActivityDetectorDetected(vad_) != 0;

    while (!SherpaOnnxVoiceActivityDetectorEmpty(vad_)) {
      const SherpaOnnxSpeechSegment* seg =
          SherpaOnnxVoiceActivityDetectorFront(vad_);
      SherpaOnnxVoiceActivityDetectorPop(vad_);
      if (!seg) continue;

      const SherpaOnnxOfflineStream* stream =
          SherpaOnnxCreateOfflineStream(offline_recognizer_);
      SherpaOnnxAcceptWaveformOffline(stream, kSampleRate, seg->samples, seg->n);
      SherpaOnnxDecodeOfflineStream(offline_recognizer_, stream);

      const SherpaOnnxOfflineRecognizerResult* r =
          SherpaOnnxGetOfflineStreamResult(stream);
      std::string text = (r && r->text) ? r->text : "";
      if (r) SherpaOnnxDestroyOfflineRecognizerResult(r);

      SherpaOnnxDestroyOfflineStream(stream);

      if (!text.empty()) {
        double start_sec = seg->start / static_cast<double>(kSampleRate);
        double end_sec = (seg->start + seg->n) / static_cast<double>(kSampleRate);
        finalized_.push_back({text, start_sec, end_sec});
      }
      SherpaOnnxDestroySpeechSegment(seg);
    }
  }
}

void StreamingAsrPipeline::ProcessGgufLiveStream(const float* w, int32_t window) {
  if (!vad_ || !gguf_asr_) return;
  bool detected = (SherpaOnnxVoiceActivityDetectorDetected(vad_) != 0);
  if (detected) {
    if (!vad_ever_detected_) {
      vad_ever_detected_ = true;
      gguf_live_samples_.clear();
      gguf_samples_since_last_decode_ = 0;
      for (const auto& buffered : pre_speech_) {
        gguf_live_samples_.insert(gguf_live_samples_.end(), buffered.begin(), buffered.end());
      }
      pre_speech_.clear();
      pre_speech_size_ = 0;
    }
    gguf_live_samples_.insert(gguf_live_samples_.end(), w, w + window);
    gguf_samples_since_last_decode_ += window;

    // Decode every ~0.4s (6400 samples) once we have at least 0.5s (8000 samples)
    const int32_t chunk_samples = config_.chunk_size_ms > 0 ? (config_.chunk_size_ms * kSampleRate / 1000) : 32000;
    if (gguf_live_samples_.size() >= chunk_samples && gguf_samples_since_last_decode_ >= chunk_samples) {
      gguf_samples_since_last_decode_ = 0;
      const char* result = llamacpp_asr_transcribe_pcm(
          gguf_asr_, gguf_live_samples_.data(), static_cast<int32_t>(gguf_live_samples_.size()), kSampleRate);
      if (result) {
        try {
          nlohmann::json j = nlohmann::json::parse(result);
          std::string cur_text = j.value("text", "");
          SanitizeSpecialTokens(cur_text);
          if (!cur_text.empty()) {
            size_t common_len = 0;
            size_t min_len = std::min(partial_.size(), cur_text.size());
            while (common_len < min_len && partial_[common_len] == cur_text[common_len]) {
              common_len++;
            }
            while (common_len > 0 && (static_cast<unsigned char>(partial_[common_len]) & 0xC0) == 0x80) {
              common_len--;
            }

            if (partial_.size() > common_len) {
              is_rollback_ = true;
            } else {
              is_rollback_ = false;
            }

            if (cur_text.size() > 12) {
              size_t split_pos = cur_text.size() * 3 / 4;
              while (split_pos > 0 && (static_cast<unsigned char>(cur_text[split_pos]) & 0xC0) == 0x80) {
                split_pos--;
              }
              confirmed_ = cur_text.substr(0, split_pos);
              interim_ = cur_text.substr(split_pos);
            } else {
              confirmed_.clear();
              interim_ = cur_text;
            }
            partial_ = cur_text;
          }
        } catch (...) {}
        llamacpp_free_string(result);
      }
    }
  } else if (!vad_ever_detected_) {
    pre_speech_.emplace_back(w, w + window);
    pre_speech_size_ += window;
    while (pre_speech_size_ > config_.max_pre_speech_samples) {
      pre_speech_size_ -= static_cast<int32_t>(pre_speech_.front().size());
      pre_speech_.erase(pre_speech_.begin());
    }
  }
}

void StreamingAsrPipeline::DrainGgufSegments() {
  while (!SherpaOnnxVoiceActivityDetectorEmpty(vad_)) {
    const SherpaOnnxSpeechSegment* segment =
        SherpaOnnxVoiceActivityDetectorFront(vad_);
    SherpaOnnxVoiceActivityDetectorPop(vad_);
    if (!segment) continue;

    const char* result = llamacpp_asr_transcribe_pcm(
        gguf_asr_, segment->samples, segment->n, kSampleRate);
    if (result) {
      try {
        nlohmann::json json = nlohmann::json::parse(result);
        std::string text = json.value("text", "");
        SanitizeSpecialTokens(text);
        if (!text.empty()) {
          const double start = segment->start / static_cast<double>(kSampleRate);
          const double end =
              (segment->start + segment->n) / static_cast<double>(kSampleRate);
          finalized_.push_back({text, start, end});
          partial_.clear();
          confirmed_.clear();
          interim_.clear();
          is_rollback_ = false;
          gguf_live_samples_.clear();
          gguf_samples_since_last_decode_ = 0;
          vad_ever_detected_ = false;
        }
      } catch (const std::exception& e) {
        last_error_ = std::string("Invalid llama.cpp ASR result: ") + e.what();
      }
      llamacpp_free_string(result);
    } else {
      const char* error = llamacpp_last_error();
      last_error_ = error ? error : "llama.cpp ASR inference failed";
    }
    SherpaOnnxDestroySpeechSegment(segment);
  }
}

void StreamingAsrPipeline::Flush() {
  if (!vad_) return;
  SherpaOnnxVoiceActivityDetectorFlush(vad_);

  if (IsQwen3Gguf()) {
    DrainGgufSegments();
    speaking_ = false;
    partial_.clear();
    return;
  }

  if (IsQwen3()) {
    if (!qwen3_recognizer_ || !qwen3_stream_) return;
    SherpaOnnxOnlineQwen3AsrInputFinished(qwen3_stream_);
    while (SherpaOnnxIsOnlineQwen3AsrStreamReady(qwen3_recognizer_, qwen3_stream_)) {
      SherpaOnnxDecodeOnlineQwen3AsrStream(qwen3_recognizer_, qwen3_stream_);
    }
    const SherpaOnnxOnlineQwen3AsrResult* r =
        SherpaOnnxGetOnlineQwen3AsrResult(qwen3_recognizer_, qwen3_stream_);
    std::string final_text = (r && r->text) ? r->text : (confirmed_ + interim_);
    SanitizeSpecialTokens(final_text);
    if (r) SherpaOnnxDestroyOnlineQwen3AsrResult(r);

    while (!SherpaOnnxVoiceActivityDetectorEmpty(vad_)) {
      const SherpaOnnxSpeechSegment* seg =
          SherpaOnnxVoiceActivityDetectorFront(vad_);
      SherpaOnnxVoiceActivityDetectorPop(vad_);
      if (seg) {
        SherpaOnnxDestroySpeechSegment(seg);
      }
    }

    RecreateOnlineStream();
    vad_ever_detected_ = false;
    pre_speech_.clear();
    pre_speech_size_ = 0;
    post_speech_size_ = 0;

    if (!final_text.empty()) {
      double start_sec = last_endpoint_sample_ / static_cast<double>(kSampleRate);
      double end_sec = (last_endpoint_sample_ + stream_samples_processed_) / static_cast<double>(kSampleRate);
      finalized_.push_back({final_text, start_sec, end_sec});
    }
    partial_.clear();
    confirmed_.clear();
    interim_.clear();
    is_rollback_ = false;
    return;
  }

  if (config_.mode == AsrMode::kOnline) {
    if (!online_recognizer_ || !online_stream_) return;
    while (!SherpaOnnxVoiceActivityDetectorEmpty(vad_)) {
      const SherpaOnnxSpeechSegment* seg =
          SherpaOnnxVoiceActivityDetectorFront(vad_);
      SherpaOnnxVoiceActivityDetectorPop(vad_);

      while (SherpaOnnxIsOnlineStreamReady(online_recognizer_, online_stream_)) {
        SherpaOnnxDecodeOnlineStream(online_recognizer_, online_stream_);
      }

      const std::string final_text = GetOnlineText();
      RecreateOnlineStream();
      vad_ever_detected_ = false;
      pre_speech_.clear();
      pre_speech_size_ = 0;
      post_speech_size_ = 0;

      if (!final_text.empty()) {
        double start_sec = 0.0;
        double end_sec = 0.0;
        if (seg) {
          start_sec = seg->start / static_cast<double>(kSampleRate);
          end_sec = (seg->start + seg->n) / static_cast<double>(kSampleRate);
        }
        finalized_.push_back({final_text, start_sec, end_sec});
      }
      if (seg) {
        SherpaOnnxDestroySpeechSegment(seg);
      }
      partial_.clear();
    }
  } else {
    if (!offline_recognizer_) return;
    while (!SherpaOnnxVoiceActivityDetectorEmpty(vad_)) {
      const SherpaOnnxSpeechSegment* seg =
          SherpaOnnxVoiceActivityDetectorFront(vad_);
      SherpaOnnxVoiceActivityDetectorPop(vad_);
      if (!seg) continue;

      const SherpaOnnxOfflineStream* stream =
          SherpaOnnxCreateOfflineStream(offline_recognizer_);
      SherpaOnnxAcceptWaveformOffline(stream, kSampleRate, seg->samples, seg->n);
      SherpaOnnxDecodeOfflineStream(offline_recognizer_, stream);

      const SherpaOnnxOfflineRecognizerResult* r =
          SherpaOnnxGetOfflineStreamResult(stream);
      std::string text = (r && r->text) ? r->text : "";
      if (r) SherpaOnnxDestroyOfflineRecognizerResult(r);

      SherpaOnnxDestroyOfflineStream(stream);

      if (!text.empty()) {
        double start_sec = seg->start / static_cast<double>(kSampleRate);
        double end_sec = (seg->start + seg->n) / static_cast<double>(kSampleRate);
        finalized_.push_back({text, start_sec, end_sec});
      }
      SherpaOnnxDestroySpeechSegment(seg);
    }
  }
}

void StreamingAsrPipeline::Reset() {
  if (vad_) SherpaOnnxVoiceActivityDetectorReset(vad_);
  if (circular_buffer_) SherpaOnnxCircularBufferReset(circular_buffer_);
  if (online_recognizer_ && online_stream_)
    SherpaOnnxOnlineStreamReset(online_recognizer_, online_stream_);
  if (qwen3_recognizer_ && qwen3_stream_)
    SherpaOnnxResetOnlineQwen3AsrStream(qwen3_stream_);
  vad_ever_detected_ = false;
  pre_speech_.clear();
  pre_speech_size_ = 0;
  post_speech_size_ = 0;
  partial_.clear();
  confirmed_.clear();
  interim_.clear();
  is_rollback_ = false;
  finalized_.clear();
  speaking_ = false;
}

std::string StreamingAsrPipeline::PollJson() {
  nlohmann::json j;
  j["speaking"] = speaking_;
  j["partial"] = partial_;
  j["confirmed"] = confirmed_;
  j["interim"] = interim_;
  j["is_rollback"] = is_rollback_;
  std::vector<std::string> out;
  nlohmann::json segments = nlohmann::json::array();
  out.reserve(finalized_.size());
  while (!finalized_.empty()) {
    const auto& seg = finalized_.front();
    out.push_back(seg.text);

    nlohmann::json s;
    s["text"] = seg.text;
    s["start"] = seg.start_sec;
    s["end"] = seg.end_sec;
    segments.push_back(s);

    finalized_.pop_front();
  }
  j["finalized"] = out;
  j["segments"] = segments;
  return j.dump();
}

}  // namespace voice_engine
