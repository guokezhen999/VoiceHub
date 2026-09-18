// sherpa-onnx/csrc/sherpa-onnx-online-qwen3-asr-stream.cc
//
// Phase 2: Online Qwen3-ASR Stream API & CLI Test Runner
// Copyright (c) 2026 VoiceHub Team & Xiaomi Corporation

#include <stdio.h>

#include <chrono>
#include <iomanip>
#include <iostream>
#include <memory>
#include <string>
#include <thread>
#include <vector>

#include "sherpa-onnx/csrc/online-qwen3-asr-model-config.h"
#include "sherpa-onnx/csrc/online-qwen3-asr-recognizer.h"
#include "sherpa-onnx/csrc/online-qwen3-asr-stream.h"
#include "sherpa-onnx/csrc/parse-options.h"
#include "sherpa-onnx/csrc/wave-reader.h"

#define ANSI_RESET "\033[0m"
#define ANSI_BOLD "\033[1m"
#define ANSI_RED "\033[31m"
#define ANSI_GREEN "\033[32m"
#define ANSI_YELLOW "\033[33m"
#define ANSI_MAGENTA "\033[35m"
#define ANSI_CYAN "\033[36m"

int32_t main(int32_t argc, char *argv[]) {
  const char *kUsageMessage = R"usage(
Phase 2: Online Qwen3-ASR Stream CLI Test Runner

Usage:
  ./bin/sherpa-onnx-online-qwen3-asr-stream \
    --qwen3-asr-conv-frontend=/path/to/conv_frontend.onnx \
    --qwen3-asr-encoder=/path/to/encoder.int8.onnx \
    --qwen3-asr-decoder=/path/to/decoder.int8.onnx \
    --qwen3-asr-tokenizer=/path/to/tokenizer \
    --chunk-size-ms=2000 \
    /path/to/foo.wav
)usage";

  sherpa_onnx::ParseOptions po(kUsageMessage);
  sherpa_onnx::OnlineQwen3ASRModelConfig config;
  config.Register(&po);

  po.Read(argc, argv);
  if (po.NumArgs() != 1) {
    fprintf(stderr, "Error: Please provide exactly 1 wave file.\n\n");
    po.PrintUsage();
    return -1;
  }

  if (!config.Validate()) {
    fprintf(stderr, "Invalid model configuration.\n");
    return -1;
  }

  fprintf(stdout, "\n" ANSI_CYAN ANSI_BOLD "==================================================================" ANSI_RESET "\n");
  fprintf(stdout, ANSI_CYAN ANSI_BOLD " [Phase 2] Online Qwen3-ASR Stream API & Real-time Runner" ANSI_RESET "\n");
  fprintf(stdout, ANSI_CYAN ANSI_BOLD "==================================================================" ANSI_RESET "\n");
  fprintf(stdout, "Chunk Duration:     " ANSI_YELLOW ANSI_BOLD "%d ms" ANSI_RESET "\n", config.chunk_size_ms);
  fprintf(stdout, "Max New Tokens:     " ANSI_YELLOW ANSI_BOLD "%d" ANSI_RESET "\n", config.max_new_tokens);
  fprintf(stdout, "Threads:            %d\n", config.num_threads);
  fprintf(stdout, "Provider:           %s\n", config.provider.c_str());
  fprintf(stdout, "------------------------------------------------------------------\n");

  fprintf(stdout, "Initializing OnlineQwen3AsrRecognizer...\n");
  auto start_init = std::chrono::steady_clock::now();
  sherpa_onnx::OnlineQwen3AsrRecognizer recognizer(config);
  auto end_init = std::chrono::steady_clock::now();
  float init_s = std::chrono::duration_cast<std::chrono::milliseconds>(end_init - start_init).count() / 1000.0f;
  fprintf(stdout, ANSI_GREEN "✓ OnlineQwen3AsrRecognizer initialized in %.2f s" ANSI_RESET "\n\n", init_s);

  // Read input wav file
  std::string wav_path = po.GetArg(1);
  int32_t sampling_rate = 0;
  bool is_ok = false;
  auto samples = sherpa_onnx::ReadWave(wav_path, &sampling_rate, &is_ok);
  if (!is_ok) {
    fprintf(stderr, "Failed to read audio file: %s\n", wav_path.c_str());
    return -1;
  }

  float duration = samples.size() / static_cast<float>(sampling_rate);
  fprintf(stdout, ANSI_BOLD "Audio File: " ANSI_RESET "%s (%.2f s, %d Hz)\n",
          wav_path.c_str(), duration, sampling_rate);
  fprintf(stdout, ANSI_YELLOW ">>> Starting Real-Time Stream Ingestion >>>" ANSI_RESET "\n\n");

  auto stream = recognizer.CreateStream();

  // Feed in chunks of 0.2s (simulating live mic audio stream feed)
  const int32_t feed_chunk_size = static_cast<int32_t>(sampling_rate * 0.2f);
  int32_t offset = 0;
  int32_t step_count = 0;

  while (offset < samples.size()) {
    int32_t cur_feed = std::min<int32_t>(feed_chunk_size, samples.size() - offset);
    stream->AcceptWaveform(sampling_rate, samples.data() + offset, cur_feed);
    offset += cur_feed;

    if (offset >= samples.size()) {
      stream->InputFinished();
    }

    while (recognizer.IsReady(stream.get())) {
      step_count++;
      auto t0 = std::chrono::steady_clock::now();
      recognizer.DecodeStream(stream.get());
      auto t1 = std::chrono::steady_clock::now();
      float step_ms = std::chrono::duration_cast<std::chrono::milliseconds>(t1 - t0).count();

      auto res = recognizer.GetResult(stream.get());

      std::cout << ANSI_CYAN << "[Stream Step #" << step_count << " | Latency: "
                << std::fixed << std::setprecision(0) << step_ms << "ms (Prefill: "
                << res.prefill_time_ms << "ms, Decode: " << res.decode_time_ms << "ms"
                << " | " << res.num_generated_tokens << " tokens, "
                << std::setprecision(1) << res.tokens_per_second << " tok/s, "
                << std::setprecision(1) << res.ms_per_token << " ms/tok)]"
                << ANSI_RESET << "\n";

      if (res.is_rollback) {
        std::cout << "    " ANSI_MAGENTA "⟲ [ROLLBACK EVENT OCCURRED]" ANSI_RESET "\n";
      }

      std::cout << "    " ANSI_GREEN << res.confirmed_text << ANSI_RESET
                << ANSI_YELLOW ANSI_BOLD << res.interim_text << ANSI_RESET << "\n\n";
    }
  }

  auto final_res = recognizer.GetResult(stream.get());
  fprintf(stdout, "==================================================================\n");
  fprintf(stdout, ANSI_GREEN ANSI_BOLD "Final Stream Result:" ANSI_RESET " %s\n", final_res.text.c_str());
  fprintf(stdout, ANSI_CYAN "JSON Payload: " ANSI_RESET "%s\n", final_res.json.c_str());
  fprintf(stdout, "==================================================================\n\n");

  return 0;
}
