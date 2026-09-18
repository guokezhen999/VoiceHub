// sherpa-onnx/csrc/online-qwen3-asr-model-config.h
//
// Copyright (c)  2026 VoiceHub Team & Xiaomi Corporation

#ifndef SHERPA_ONNX_CSRC_ONLINE_QWEN3_ASR_MODEL_CONFIG_H_
#define SHERPA_ONNX_CSRC_ONLINE_QWEN3_ASR_MODEL_CONFIG_H_

#include <string>

#include "sherpa-onnx/csrc/parse-options.h"

namespace sherpa_onnx {

struct OnlineQwen3ASRModelConfig {
  // Path to conv_frontend.onnx
  std::string conv_frontend;

  // Path to encoder.onnx
  std::string encoder;

  // Path to decoder.onnx (KV cache model)
  std::string decoder;

  // Path to tokenizer directory (e.g., Qwen3-ASR-0.6B)
  std::string tokenizer;

  // Optional comma-separated hotwords (UTF-8, ASCII ','), e.g. "foo,bar,baz".
  std::string hotwords;

  // Chunk size in milliseconds (e.g. 2000ms = 2.0s = 25 tokens)
  int32_t chunk_size_ms = 2000;

  // Maximum total sequence length for decoder KV cache
  int32_t max_total_len = 512;

  // Maximum number of new tokens to generate per decode step
  int32_t max_new_tokens = 32;

  // Maximum number of tokens/characters allowed to roll back per step (fixed rollback window)
  int32_t max_rollback_tokens = 3;

  // Sampling temperature
  float temperature = 1e-6f;

  // Top-p (nucleus) sampling threshold
  float top_p = 0.8f;

  // Random seed for reproducibility
  int32_t seed = 42;

  // Number of threads for ONNX runtime
  int32_t num_threads = 2;

  // Execution provider ("cpu", "coreml", "cuda", etc.)
  std::string provider = "cpu";

  // Debug logging
  bool debug = false;

  OnlineQwen3ASRModelConfig() = default;

  OnlineQwen3ASRModelConfig(const std::string &conv_frontend,
                            const std::string &encoder,
                            const std::string &decoder,
                            const std::string &tokenizer,
                            int32_t chunk_size_ms = 2000,
                            int32_t max_total_len = 512,
                            int32_t max_new_tokens = 32,
                            int32_t max_rollback_tokens = 3,
                            float temperature = 1e-6f,
                            float top_p = 0.8f,
                            int32_t seed = 42,
                            int32_t num_threads = 2,
                            const std::string &provider = "cpu",
                            bool debug = false,
                            const std::string &hotwords = "")
      : conv_frontend(conv_frontend),
        encoder(encoder),
        decoder(decoder),
        tokenizer(tokenizer),
        hotwords(hotwords),
        chunk_size_ms(chunk_size_ms),
        max_total_len(max_total_len),
        max_new_tokens(max_new_tokens),
        max_rollback_tokens(max_rollback_tokens),
        temperature(temperature),
        top_p(top_p),
        seed(seed),
        num_threads(num_threads),
        provider(provider),
        debug(debug) {}

  void Register(ParseOptions *po);
  bool Validate() const;

  std::string ToString() const;
};

}  // namespace sherpa_onnx

#endif  // SHERPA_ONNX_CSRC_ONLINE_QWEN3_ASR_MODEL_CONFIG_H_
