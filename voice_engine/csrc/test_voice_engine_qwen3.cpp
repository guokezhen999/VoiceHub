#include <iostream>
#include <string>
#include <vector>
#include <chrono>
#include <thread>
#include <cstdlib>
#include "voice_engine_ffi.h"
#include "nlohmann/json.hpp"

#define ANSI_RESET "\033[0m"
#define ANSI_BOLD "\033[1m"
#define ANSI_GREEN "\033[32m"
#define ANSI_YELLOW "\033[33m"
#define ANSI_MAGENTA "\033[35m"
#define ANSI_CYAN "\033[36m"

int main(int argc, char** argv) {
  std::cout << ANSI_CYAN ANSI_BOLD << "==================================================================" << std::endl;
  std::cout << " [VoiceEngine] Testing Streaming ASR Pipeline with llama.cpp (GGUF)" << std::endl;
  std::cout << "==================================================================" << ANSI_RESET << std::endl;

  int gpu_layers = 0;
  if (const char* env_gpu = std::getenv("ASR_GPU_LAYERS")) {
    gpu_layers = std::atoi(env_gpu);
  } else if (argc > 1) {
    gpu_layers = std::atoi(argv[1]);
  }

  nlohmann::json cfg;
  cfg["mode"] = "online";
  cfg["model_type"] = "qwen3_gguf";
  cfg["gguf_model"] = "/Users/guokezhen/Desktop/实习-时空壶/VoiceHub/models/asr/qwen3-asr-0.6B-gguf-q8_0/Qwen3-ASR-0.6B-Q8_0.gguf";
  cfg["mmproj"] = "/Users/guokezhen/Desktop/实习-时空壶/VoiceHub/models/asr/qwen3-asr-0.6B-gguf-q8_0/mmproj-Qwen3-ASR-0.6B-Q8_0.gguf";
  cfg["vad_model"] = "/Users/guokezhen/Desktop/实习-时空壶/VoiceHub/voice_app/assets/silero_vad.onnx";
  cfg["n_ctx"] = 2048;
  cfg["max_new_tokens"] = 128;
  cfg["num_threads"] = 4;
  cfg["n_gpu_layers"] = gpu_layers;
  cfg["debug"] = true;

  std::cout << "1. Creating VoiceEngineHandle with llama.cpp Qwen3-ASR config (n_gpu_layers=" << gpu_layers << ")..." << std::endl;
  auto start_create = std::chrono::steady_clock::now();
  VoiceEngineHandle* handle = voice_engine_create(cfg.dump().c_str());
  auto end_create = std::chrono::steady_clock::now();
  if (!handle) {
    std::cerr << "Error creating voice engine: " << (voice_engine_last_error() ? voice_engine_last_error() : "unknown") << std::endl;
    return 1;
  }
  float create_s = std::chrono::duration_cast<std::chrono::milliseconds>(end_create - start_create).count() / 1000.0f;
  std::cout << ANSI_GREEN << "✓ Engine created in " << create_s << " s" << ANSI_RESET << std::endl << std::endl;

  std::string wav_path = (argc > 2) ? argv[2] : "/Users/guokezhen/Desktop/实习-时空壶/VoiceHub/models/asr/sherpa-onnx-qwen3-asr-0.6B-int8-2026-03-25/test_wavs/raokouling.wav";
  cfg["chunk_size_ms"] = 2000;
  std::cout << "2. Decoding audio file: " << wav_path << std::endl;
  int32_t num_samples = 0;
  float* samples = voice_engine_decode_file(wav_path.c_str(), &num_samples);
  if (!samples || num_samples <= 0) {
    std::cerr << "Failed to decode wav file" << std::endl;
    voice_engine_destroy(handle);
    return 1;
  }
  std::cout << "Decoded " << num_samples << " samples (" << (num_samples / 16000.0f) << " s)" << std::endl << std::endl;

  std::cout << "3. Simulating real-time streaming feed (200ms audio chunks = 3200 samples)..." << std::endl;
  const int32_t feed_chunk_size = 3200; // 200ms @ 16kHz
  int32_t offset = 0;
  int32_t poll_count = 0;

  while (offset < num_samples) {
    int32_t cur_chunk = std::min<int32_t>(feed_chunk_size, num_samples - offset);
    voice_engine_accept_waveform(handle, samples + offset, cur_chunk);
    offset += cur_chunk;

    const char* poll_res = voice_engine_poll(handle);
    if (poll_res) {
      nlohmann::json j = nlohmann::json::parse(poll_res);
      voice_engine_free_string(poll_res);

      std::string partial = j.value("partial", "");
      std::string confirmed = j.value("confirmed", "");
      std::string interim = j.value("interim", "");
      bool is_rollback = j.value("is_rollback", false);
      bool speaking = j.value("speaking", false);
      auto finalized = j.value("finalized", std::vector<std::string>{});

      if (!partial.empty() || !finalized.empty() || is_rollback) {
        poll_count++;
        float cur_time_sec = offset / 16000.0f;
        std::cout << ANSI_CYAN << "[Audio Time: " << cur_time_sec << "s | Chunk #" << poll_count << " (step: 2.0s)]" << ANSI_RESET << std::endl;
        if (is_rollback) {
          std::cout << "    " << ANSI_MAGENTA << "⟲ [ROLLBACK EVENT OCCURRED]" << ANSI_RESET << std::endl;
        }
        if (!confirmed.empty()) std::cout << "    Confirmed: " << ANSI_GREEN << confirmed << ANSI_RESET << std::endl;
        if (!interim.empty()) std::cout << "    Interim:   " << ANSI_YELLOW << interim << ANSI_RESET << std::endl;
        if (!partial.empty()) std::cout << "    Partial:   " << partial << std::endl;
        for (const auto& f : finalized) {
          std::cout << "    " << ANSI_GREEN ANSI_BOLD << "✓ Finalized Segment: " << f << ANSI_RESET << std::endl;
        }
        std::cout << std::endl;
      }
    }
  }

  std::cout << "4. Flushing engine tail..." << std::endl;
  voice_engine_flush(handle);
  const char* final_poll = voice_engine_poll(handle);
  if (final_poll) {
    nlohmann::json j = nlohmann::json::parse(final_poll);
    voice_engine_free_string(final_poll);
    std::cout << ANSI_GREEN ANSI_BOLD << "Final JSON Output: " << ANSI_RESET << j.dump(2) << std::endl << std::endl;
  }

  voice_engine_free_samples(samples);
  voice_engine_destroy(handle);
  std::cout << ANSI_GREEN << "✓ Test completed successfully and cleaned up." << ANSI_RESET << std::endl;
  return 0;
}
