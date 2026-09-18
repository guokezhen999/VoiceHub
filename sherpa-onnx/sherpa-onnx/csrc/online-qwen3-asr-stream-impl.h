// sherpa-onnx/csrc/online-qwen3-asr-stream-impl.h
//
// Copyright (c)  2026 VoiceHub Team & Xiaomi Corporation

#ifndef SHERPA_ONNX_CSRC_ONLINE_QWEN3_ASR_STREAM_IMPL_H_
#define SHERPA_ONNX_CSRC_ONLINE_QWEN3_ASR_STREAM_IMPL_H_

#include <algorithm>
#include <memory>
#include <string>
#include <utility>
#include <vector>

#include "onnxruntime_cxx_api.h"
#include "sherpa-onnx/csrc/online-qwen3-asr-stream.h"
#include "sherpa-onnx/csrc/resample.h"
#include <unordered_map>
#include "sherpa-onnx/csrc/text-utils.h"

namespace sherpa_onnx {

class OnlineQwen3AsrStream::Impl {
 public:
  explicit Impl(std::vector<std::pair<Ort::Value, Ort::Value>> cache_kv)
      : cache_kv_(std::move(cache_kv)) {}

  void AcceptWaveform(int32_t sampling_rate, const float *waveform, int32_t n) {
    if (n <= 0 || waveform == nullptr) return;

    if (sampling_rate == 16000) {
      audio_buffer_.insert(audio_buffer_.end(), waveform, waveform + n);
    } else {
      if (!resampler_ || resampler_->GetInputSamplingRate() != sampling_rate) {
        float min_freq = std::min<int32_t>(sampling_rate, 16000);
        float lowpass_cutoff = 0.99f * 0.5f * min_freq;
        int32_t lowpass_filter_width = 6;
        resampler_ = std::make_unique<LinearResample>(
            sampling_rate, 16000, lowpass_cutoff, lowpass_filter_width);
      }
      std::vector<float> resampled;
      resampler_->Resample(waveform, n, false, &resampled);
      audio_buffer_.insert(audio_buffer_.end(), resampled.begin(),
                           resampled.end());
    }
  }

  void InputFinished() {
    if (resampler_) {
      std::vector<float> resampled;
      resampler_->Resample(nullptr, 0, true, &resampled);
      if (!resampled.empty()) {
        audio_buffer_.insert(audio_buffer_.end(), resampled.begin(),
                             resampled.end());
      }
    }
    input_finished_ = true;
  }

  bool IsInputFinished() const { return input_finished_; }

  void Reset() {
    audio_buffer_.clear();
    last_processed_sample_idx_ = 0;
    processed_audio_tokens_ = 0;
    input_finished_ = false;

    current_kv_len_ = prompt_kv_len_;
    confirmed_tokens_.clear();
    interim_tokens_.clear();
    confirmed_text_.clear();
    interim_text_.clear();
    prev_hypothesis_.clear();
    result_ = OnlineQwen3AsrResult();
    if (resampler_) {
      resampler_->Reset();
    }
  }

  const OnlineQwen3AsrResult &GetResult() const { return result_; }
  void SetResult(const OnlineQwen3AsrResult &result) { result_ = result; }

  const std::vector<float> &GetAudioBuffer() const { return audio_buffer_; }
  int32_t GetLastProcessedSampleIdx() const { return last_processed_sample_idx_; }
  void SetLastProcessedSampleIdx(int32_t idx) { last_processed_sample_idx_ = idx; }

  int32_t GetProcessedAudioTokens() const { return processed_audio_tokens_; }
  void SetProcessedAudioTokens(int32_t n) { processed_audio_tokens_ = n; }

  int32_t GetPromptKvLen() const { return prompt_kv_len_; }
  void SetPromptKvLen(int32_t n) { prompt_kv_len_ = n; }

  int32_t GetCurrentKvLen() const { return current_kv_len_; }
  void SetCurrentKvLen(int32_t n) { current_kv_len_ = n; }

  std::vector<std::pair<Ort::Value, Ort::Value>> &GetCacheKv() { return cache_kv_; }

  const std::vector<int64_t> &GetConfirmedTokens() const { return confirmed_tokens_; }
  void SetConfirmedTokens(const std::vector<int64_t> &tokens) { confirmed_tokens_ = tokens; }

  const std::vector<int64_t> &GetInterimTokens() const { return interim_tokens_; }
  void SetInterimTokens(const std::vector<int64_t> &tokens) { interim_tokens_ = tokens; }

  const std::string &GetConfirmedText() const { return confirmed_text_; }
  void SetConfirmedText(const std::string &text) { confirmed_text_ = text; }

  const std::string &GetInterimText() const { return interim_text_; }
  void SetInterimText(const std::string &text) { interim_text_ = text; }

  const std::string &GetPrevHypothesis() const { return prev_hypothesis_; }
  void SetPrevHypothesis(const std::string &hyp) { prev_hypothesis_ = hyp; }

  void SetOption(const std::string &key, const std::string &value) {
    options_[key] = value;
  }

  bool HasOption(const std::string &key) const {
    return options_.count(key) != 0;
  }

  const std::string &GetOption(const std::string &key) const {
    auto it = options_.find(key);
    if (it != options_.end()) {
      return it->second;
    }
    static const std::string kEmpty;
    return kEmpty;
  }

  int32_t GetOptionInt(const std::string &key, int32_t default_value = 0) const {
    auto it = options_.find(key);
    if (it != options_.end()) {
      return ToIntOrDefault(it->second, default_value);
    }
    return default_value;
  }

  float GetOptionFloat(const std::string &key, float default_value = 0.0f) const {
    auto it = options_.find(key);
    if (it != options_.end()) {
      return ToFloatOrDefault(it->second, default_value);
    }
    return default_value;
  }

 private:
  std::vector<std::pair<Ort::Value, Ort::Value>> cache_kv_;
  std::vector<float> audio_buffer_;
  int32_t last_processed_sample_idx_ = 0;
  int32_t processed_audio_tokens_ = 0;
  bool input_finished_ = false;

  int32_t prompt_kv_len_ = 0;
  int32_t current_kv_len_ = 0;

  std::vector<int64_t> confirmed_tokens_;
  std::vector<int64_t> interim_tokens_;
  std::string confirmed_text_;
  std::string interim_text_;
  std::string prev_hypothesis_;

  OnlineQwen3AsrResult result_;
  std::unique_ptr<LinearResample> resampler_;
  std::unordered_map<std::string, std::string> options_;
};

}  // namespace sherpa_onnx

#endif  // SHERPA_ONNX_CSRC_ONLINE_QWEN3_ASR_STREAM_IMPL_H_
