// sherpa-onnx/csrc/online-qwen3-asr-model-config.cc
//
// Copyright (c)  2026 VoiceHub Team & Xiaomi Corporation

#include "sherpa-onnx/csrc/online-qwen3-asr-model-config.h"

#include <sstream>
#include <string>

#include "sherpa-onnx/csrc/file-utils.h"
#include "sherpa-onnx/csrc/macros.h"

namespace sherpa_onnx {

void OnlineQwen3ASRModelConfig::Register(ParseOptions *po) {
  po->Register("qwen3-asr-conv-frontend", &conv_frontend,
               "Path to conv_frontend.onnx for Qwen3-ASR");

  po->Register("qwen3-asr-encoder", &encoder,
               "Path to encoder.onnx for Qwen3-ASR");

  po->Register("qwen3-asr-decoder", &decoder,
               "Path to decoder.onnx for Qwen3-ASR (KV cache mode)");

  po->Register(
      "qwen3-asr-tokenizer", &tokenizer,
      "Path to tokenizer directory (e.g., Qwen3-ASR-0.6B) for Qwen3-ASR");

  po->Register("qwen3-asr-hotwords", &hotwords,
               "Optional comma-separated hotwords (UTF-8, ASCII ','), e.g. "
               "\"foo,bar,baz\".");

  po->Register("chunk-size-ms", &chunk_size_ms,
               "Streaming audio chunk duration in milliseconds (default: 2000)");

  po->Register("qwen3-asr-max-total-len", &max_total_len,
               "Maximum total sequence length for Qwen3-ASR decoder KV cache");

  po->Register("qwen3-asr-max-new-tokens", &max_new_tokens,
               "Maximum number of new tokens to generate per decode step (default: 32)");

  po->Register("max-rollback-tokens", &max_rollback_tokens,
               "Maximum number of tokens/characters allowed to roll back per step (default: 3)");

  po->Register("qwen3-asr-max-rollback-tokens", &max_rollback_tokens,
               "Maximum number of tokens/characters allowed to roll back per step (default: 3)");

  po->Register("qwen3-asr-temperature", &temperature,
               "Sampling temperature for Qwen3-ASR");

  po->Register("qwen3-asr-top-p", &top_p,
               "Top-p (nucleus) sampling threshold for Qwen3-ASR");

  po->Register("qwen3-asr-seed", &seed, "Random seed for Qwen3-ASR");

  po->Register("num-threads", &num_threads,
               "Number of threads for ONNX runtime");

  po->Register("provider", &provider,
               "Execution provider (cpu, coreml, cuda, etc.)");

  po->Register("debug", &debug, "Enable verbose debug logs");
}

bool OnlineQwen3ASRModelConfig::Validate() const {
  if (conv_frontend.empty()) {
    SHERPA_ONNX_LOGE("--qwen3-asr-conv-frontend is required");
    return false;
  }

  if (!FileExists(conv_frontend)) {
    SHERPA_ONNX_LOGE("--qwen3-asr-conv-frontend: '%s' does not exist",
                     conv_frontend.c_str());
    return false;
  }

  if (encoder.empty()) {
    SHERPA_ONNX_LOGE("--qwen3-asr-encoder is required");
    return false;
  }

  if (!FileExists(encoder)) {
    SHERPA_ONNX_LOGE("--qwen3-asr-encoder: '%s' does not exist",
                     encoder.c_str());
    return false;
  }

  if (decoder.empty()) {
    SHERPA_ONNX_LOGE("--qwen3-asr-decoder is required");
    return false;
  }

  if (!FileExists(decoder)) {
    SHERPA_ONNX_LOGE("--qwen3-asr-decoder: '%s' does not exist",
                     decoder.c_str());
    return false;
  }

  if (tokenizer.empty()) {
    SHERPA_ONNX_LOGE("--qwen3-asr-tokenizer is required");
    return false;
  }

  if (!FileExists(tokenizer + "/vocab.json")) {
    SHERPA_ONNX_LOGE(
        "'%s/vocab.json' does not exist. Please check --qwen3-asr-tokenizer",
        tokenizer.c_str());
    return false;
  }

  if (!FileExists(tokenizer + "/merges.txt")) {
    SHERPA_ONNX_LOGE(
        "'%s/merges.txt' does not exist. Please check --qwen3-asr-tokenizer",
        tokenizer.c_str());
    return false;
  }

  if (!FileExists(tokenizer + "/tokenizer_config.json")) {
    SHERPA_ONNX_LOGE(
        "'%s/tokenizer_config.json' does not exist. Please check "
        "--qwen3-asr-tokenizer",
        tokenizer.c_str());
    return false;
  }

  if (chunk_size_ms <= 0) {
    SHERPA_ONNX_LOGE("--chunk-size-ms should be > 0. Given: %d", chunk_size_ms);
    return false;
  }

  if (max_total_len <= 0) {
    SHERPA_ONNX_LOGE("--qwen3-asr-max-total-len should be > 0. Given: %d",
                     max_total_len);
    return false;
  }

  if (max_new_tokens <= 0) {
    SHERPA_ONNX_LOGE("--qwen3-asr-max-new-tokens should be > 0. Given: %d",
                     max_new_tokens);
    return false;
  }

  if (temperature < 0.0f) {
    SHERPA_ONNX_LOGE("--qwen3-asr-temperature should be >= 0.0. Given: %f",
                     temperature);
    return false;
  }

  if (top_p < 0.0f || top_p > 1.0f) {
    SHERPA_ONNX_LOGE("--qwen3-asr-top-p should be in [0.0, 1.0]. Given: %f",
                     top_p);
    return false;
  }

  if (num_threads <= 0) {
    SHERPA_ONNX_LOGE("--num-threads should be > 0. Given: %d", num_threads);
    return false;
  }

  return true;
}

std::string OnlineQwen3ASRModelConfig::ToString() const {
  std::ostringstream os;

  os << "OnlineQwen3ASRModelConfig(";
  os << "conv_frontend=\"" << conv_frontend << "\", ";
  os << "encoder=\"" << encoder << "\", ";
  os << "decoder=\"" << decoder << "\", ";
  os << "tokenizer=\"" << tokenizer << "\", ";
  os << "hotwords=\"" << hotwords << "\", ";
  os << "chunk_size_ms=" << chunk_size_ms << ", ";
  os << "max_total_len=" << max_total_len << ", ";
  os << "max_new_tokens=" << max_new_tokens << ", ";
  os << "max_rollback_tokens=" << max_rollback_tokens << ", ";
  os << "temperature=" << temperature << ", ";
  os << "top_p=" << top_p << ", ";
  os << "seed=" << seed << ", ";
  os << "num_threads=" << num_threads << ", ";
  os << "provider=\"" << provider << "\", ";
  os << "debug=" << (debug ? "true" : "false") << ")";

  return os.str();
}

}  // namespace sherpa_onnx
