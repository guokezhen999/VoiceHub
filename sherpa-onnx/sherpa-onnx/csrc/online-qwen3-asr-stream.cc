// sherpa-onnx/csrc/online-qwen3-asr-stream.cc
//
// Copyright (c)  2026 VoiceHub Team & Xiaomi Corporation

#include "sherpa-onnx/csrc/online-qwen3-asr-stream.h"
#include "sherpa-onnx/csrc/online-qwen3-asr-stream-impl.h"

namespace sherpa_onnx {

OnlineQwen3AsrStream::OnlineQwen3AsrStream(std::unique_ptr<Impl> impl)
    : impl_(std::move(impl)) {}

OnlineQwen3AsrStream::~OnlineQwen3AsrStream() = default;

void OnlineQwen3AsrStream::AcceptWaveform(int32_t sampling_rate,
                                         const float *waveform, int32_t n) {
  impl_->AcceptWaveform(sampling_rate, waveform, n);
}

void OnlineQwen3AsrStream::InputFinished() {
  impl_->InputFinished();
}

bool OnlineQwen3AsrStream::IsInputFinished() const {
  return impl_->IsInputFinished();
}

void OnlineQwen3AsrStream::Reset() {
  impl_->Reset();
}

const OnlineQwen3AsrResult &OnlineQwen3AsrStream::GetResult() const {
  return impl_->GetResult();
}

void OnlineQwen3AsrStream::SetResult(const OnlineQwen3AsrResult &result) {
  impl_->SetResult(result);
}

void OnlineQwen3AsrStream::SetOption(const std::string &key,
                                     const std::string &value) {
  impl_->SetOption(key, value);
}

const std::string &OnlineQwen3AsrStream::GetOption(
    const std::string &key) const {
  return impl_->GetOption(key);
}

bool OnlineQwen3AsrStream::HasOption(const std::string &key) const {
  return impl_->HasOption(key);
}

int32_t OnlineQwen3AsrStream::GetOptionInt(const std::string &key,
                                          int32_t default_value) const {
  return impl_->GetOptionInt(key, default_value);
}

float OnlineQwen3AsrStream::GetOptionFloat(const std::string &key,
                                            float default_value) const {
  return impl_->GetOptionFloat(key, default_value);
}

}  // namespace sherpa_onnx
