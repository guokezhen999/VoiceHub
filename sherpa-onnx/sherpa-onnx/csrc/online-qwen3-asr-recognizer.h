// sherpa-onnx/csrc/online-qwen3-asr-recognizer.h
//
// Copyright (c)  2026 VoiceHub Team & Xiaomi Corporation

#ifndef SHERPA_ONNX_CSRC_ONLINE_QWEN3_ASR_RECOGNIZER_H_
#define SHERPA_ONNX_CSRC_ONLINE_QWEN3_ASR_RECOGNIZER_H_

#include <memory>
#include <string>

#include "sherpa-onnx/csrc/online-qwen3-asr-model-config.h"
#include "sherpa-onnx/csrc/online-qwen3-asr-stream.h"

namespace sherpa_onnx {

class OnlineQwen3AsrRecognizer {
 public:
  explicit OnlineQwen3AsrRecognizer(const OnlineQwen3ASRModelConfig &config);
  ~OnlineQwen3AsrRecognizer();

  std::unique_ptr<OnlineQwen3AsrStream> CreateStream() const;
  bool IsReady(OnlineQwen3AsrStream *stream) const;
  void DecodeStream(OnlineQwen3AsrStream *stream) const;
  OnlineQwen3AsrResult GetResult(OnlineQwen3AsrStream *stream) const;

  const OnlineQwen3ASRModelConfig &GetConfig() const;

 private:
  class Impl;
  std::unique_ptr<Impl> impl_;
};

}  // namespace sherpa_onnx

#endif  // SHERPA_ONNX_CSRC_ONLINE_QWEN3_ASR_RECOGNIZER_H_
