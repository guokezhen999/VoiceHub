#include <iostream>
#include <string>
#include <vector>
#include <chrono>
#include <thread>
#include "voice_engine_ffi.h"
#include "nlohmann/json.hpp"

#define ANSI_RESET "\033[0m"
#define ANSI_BOLD "\033[1m"
#define ANSI_GREEN "\033[32m"
#define ANSI_YELLOW "\033[33m"
#define ANSI_MAGENTA "\033[35m"
#define ANSI_CYAN "\033[36m"

int main() {
  std::cout << ANSI_CYAN ANSI_BOLD << "==================================================================" << std::endl;
  std::cout << " [Phase 3] Testing VoiceEngine FFI Integration with Qwen3-ASR" << std::endl;
  std::cout << "==================================================================" << ANSI_RESET << std::endl;

  nlohmann::json cfg;
  cfg["mode"] = "online";
  cfg["model_type"] = "qwen3";
  cfg["conv_frontend"] = "/Users/guokezhen/Desktop/实习-时空壶/VoiceHub/models/asr/sherpa-onnx-qwen3-asr-0.6B-int8-2026-03-25/conv_frontend.onnx";
  cfg["encoder"] = "/Users/guokezhen/Desktop/实习-时空壶/VoiceHub/models/asr/sherpa-onnx-qwen3-asr-0.6B-int8-2026-03-25/encoder.int8.onnx";
  cfg["decoder"] = "/Users/guokezhen/Desktop/实习-时空壶/VoiceHub/models/asr/sherpa-onnx-qwen3-asr-0.6B-int8-2026-03-25/decoder.int8.onnx";
  cfg["tokenizer"] = "/Users/guokezhen/Desktop/实习-时空壶/VoiceHub/models/asr/sherpa-onnx-qwen3-asr-0.6B-int8-2026-03-25/tokenizer";
  cfg["vad_model"] = "/Users/guokezhen/Desktop/实习-时空壶/VoiceHub/voice_app/assets/silero_vad.onnx";
  cfg["chunk_size_ms"] = 2000;
  cfg["num_threads"] = 2;
  cfg["provider"] = "coreml";
  cfg["debug"] = true;

  std::cout << "1. Creating VoiceEngineHandle with Qwen3-ASR config..." << std::endl;
  auto start_create = std::chrono::steady_clock::now();
  VoiceEngineHandle* handle = voice_engine_create(cfg.dump().c_str());
  auto end_create = std::chrono::steady_clock::now();
  if (!handle) {
    std::cerr << "Error creating voice engine: " << (voice_engine_last_error() ? voice_engine_last_error() : "unknown") << std::endl;
    return 1;
  }
  float create_s = std::chrono::duration_cast<std::chrono::milliseconds>(end_create - start_create).count() / 1000.0f;
  std::cout << ANSI_GREEN << "✓ Engine created in " << create_s << " s" << ANSI_RESET << std::endl << std::endl;

  std::string wav_path = "/Users/guokezhen/Desktop/实习-时空壶/VoiceHub/models/asr/sherpa-onnx-qwen3-asr-0.6B-int8-2026-03-25/test_wavs/raokouling.wav";
  std::cout << "2. Decoding audio file: " << wav_path << std::endl;
  int32_t num_samples = 0;
  float* samples = voice_engine_decode_file(wav_path.c_str(), &num_samples);
  if (!samples || num_samples <= 0) {
    std::cerr << "Failed to decode wav file" << std::endl;
    voice_engine_destroy(handle);
    return 1;
  }
  std::cout << "Decoded " << num_samples << " samples (" << (num_samples / 16000.0f) << " s)" << std::endl << std::endl;

  std::cout << "3. Simulating real-time streaming feed (200ms audio chunks)..." << std::endl;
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

      if (!partial.empty() || is_rollback) {
        poll_count++;
        std::cout << ANSI_CYAN << "[Poll #" << poll_count << " | speaking=" << (speaking ? "true" : "false") << "]" << ANSI_RESET << std::endl;
        if (is_rollback) {
          std::cout << "    " << ANSI_MAGENTA << "⟲ [ROLLBACK EVENT OCCURRED]" << ANSI_RESET << std::endl;
        }
        std::cout << "    Confirmed: " << ANSI_GREEN << confirmed << ANSI_RESET << std::endl;
        std::cout << "    Interim:   " << ANSI_YELLOW << interim << ANSI_RESET << std::endl;
        std::cout << "    Partial:   " << partial << std::endl << std::endl;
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
