// sherpa-onnx/csrc/online-qwen3-asr-stream.h
//
// Copyright (c)  2026 VoiceHub Team & Xiaomi Corporation

#ifndef SHERPA_ONNX_CSRC_ONLINE_QWEN3_ASR_STREAM_H_
#define SHERPA_ONNX_CSRC_ONLINE_QWEN3_ASR_STREAM_H_

#include <memory>
#include <string>
#include <vector>

namespace sherpa_onnx {

struct OnlineQwen3AsrResult {
  std::string text;
  std::string confirmed_text;
  std::string interim_text;
  bool is_rollback = false;
  float prefill_time_ms = 0.0f;
  float decode_time_ms = 0.0f;
  int32_t num_generated_tokens = 0;
  float tokens_per_second = 0.0f;
  float ms_per_token = 0.0f;
  std::string json;
};

class OnlineQwen3AsrStream {
 public:
  class Impl;
  explicit OnlineQwen3AsrStream(std::unique_ptr<Impl> impl);
  ~OnlineQwen3AsrStream();

  void AcceptWaveform(int32_t sampling_rate, const float *waveform, int32_t n);
  void InputFinished();
  bool IsInputFinished() const;
  void Reset();

  const OnlineQwen3AsrResult &GetResult() const;
  void SetResult(const OnlineQwen3AsrResult &result);

  void SetOption(const std::string &key, const std::string &value);
  const std::string &GetOption(const std::string &key) const;
  bool HasOption(const std::string &key) const;
  int32_t GetOptionInt(const std::string &key, int32_t default_value = 0) const;
  float GetOptionFloat(const std::string &key, float default_value = 0.0f) const;

  Impl *GetImpl() { return impl_.get(); }
  const Impl *GetImpl() const { return impl_.get(); }

 private:
  std::unique_ptr<Impl> impl_;
};

}  // namespace sherpa_onnx

#endif  // SHERPA_ONNX_CSRC_ONLINE_QWEN3_ASR_STREAM_H_
