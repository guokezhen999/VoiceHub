// sherpa-onnx/csrc/sherpa-onnx-qwen3-asr-simulate-streaming.cc
//
// Copyright (c) 2026 VoiceHub Team & Xiaomi Corporation

#include <stdio.h>

#include <algorithm>
#include <chrono>
#include <iomanip>
#include <iostream>
#include <memory>
#include <sstream>
#include <string>
#include <thread>
#include <utility>
#include <vector>

#include "sherpa-onnx/csrc/macros.h"
#include "sherpa-onnx/csrc/offline-recognizer.h"
#include "sherpa-onnx/csrc/parse-options.h"
#include "sherpa-onnx/csrc/resample.h"
#include "sherpa-onnx/csrc/voice-activity-detector.h"
#include "sherpa-onnx/csrc/wave-reader.h"

// ANSI color escape codes for terminal visualization
#define ANSI_RESET "\033[0m"
#define ANSI_BOLD "\033[1m"
#define ANSI_RED "\033[31m"
#define ANSI_GREEN "\033[32m"
#define ANSI_YELLOW "\033[33m"
#define ANSI_BLUE "\033[34m"
#define ANSI_MAGENTA "\033[35m"
#define ANSI_CYAN "\033[36m"
#define ANSI_WHITE "\033[37m"
#define ANSI_GRAY "\033[90m"

static std::vector<std::string> Utf8ToChars(const std::string &str) {
  std::vector<std::string> chars;
  for (size_t i = 0; i < str.size();) {
    unsigned char c = static_cast<unsigned char>(str[i]);
    size_t len = 1;
    if ((c & 0x80) == 0) {
      len = 1;
    } else if ((c & 0xE0) == 0xC0) {
      len = 2;
    } else if ((c & 0xF0) == 0xE0) {
      len = 3;
    } else if ((c & 0xF8) == 0xF0) {
      len = 4;
    }
    if (i + len > str.size()) {
      len = str.size() - i;
    }
    chars.push_back(str.substr(i, len));
    i += len;
  }
  return chars;
}

static std::string JoinChars(const std::vector<std::string> &chars,
                             size_t start, size_t count) {
  std::string result;
  size_t end = std::min(start + count, chars.size());
  for (size_t i = start; i < end; ++i) {
    result += chars[i];
  }
  return result;
}

static size_t GetLcpLength(const std::vector<std::string> &a,
                           const std::vector<std::string> &b) {
  size_t n = std::min(a.size(), b.size());
  size_t lcp = 0;
  while (lcp < n && a[lcp] == b[lcp]) {
    lcp++;
  }
  return lcp;
}

// Convert audio duration (samples) to exact Qwen3-ASR Audio Token count
static int32_t SamplesToAudioTokens(int32_t num_samples) {
  int32_t feat_frames = num_samples / 160; // 10ms hop
  if (feat_frames <= 0) return 0;
  // 3-layer stride-2 conv downsampling
  int32_t x = (feat_frames + 1) / 2;
  x = (x + 1) / 2;
  return (x + 1) / 2;
}

int32_t main(int32_t argc, char *argv[]) {
  const char *kUsageMessage = R"usage(
Simulated Streaming Speech Recognition with Qwen3-ASR (2s Chunk / 25 Audio Tokens).

Feeds audio file in 2s (or custom) chunks, computes exact Audio Tokens (25 tokens per 2s),
performs real-time interim decoding, and dynamically detects rollback/confirmed text.

Usage:
  ./bin/sherpa-onnx-qwen3-asr-simulate-streaming \
    --silero-vad-model=/path/to/silero_vad.onnx \
    --qwen3-asr-conv-frontend=/path/to/conv_frontend.onnx \
    --qwen3-asr-encoder=/path/to/encoder.int8.onnx \
    --qwen3-asr-decoder=/path/to/decoder.int8.onnx \
    --qwen3-asr-tokenizer=/path/to/tokenizer \
    --chunk-size-ms=2000 \
    --decode-interval-ms=2000 \
    /path/to/foo.wav
)usage";

  sherpa_onnx::ParseOptions po(kUsageMessage);
  sherpa_onnx::OfflineRecognizerConfig asr_config;
  asr_config.Register(&po);

  sherpa_onnx::VadModelConfig vad_config;
  vad_config.Register(&po);

  int32_t chunk_size_ms = 2000;
  po.Register("chunk-size-ms", &chunk_size_ms,
              "Streaming chunk size in milliseconds (default: 2000ms = 2.0s = 25 tokens)");

  int32_t decode_interval_ms = 2000;
  po.Register("decode-interval-ms", &decode_interval_ms,
              "Interim decoding interval in milliseconds (default: 2000ms)");

  bool simulate_realtime = false;
  po.Register("simulate-realtime", &simulate_realtime,
              "If true, sleep between chunks to simulate real-time audio (default: false)");

  po.Read(argc, argv);
  if (po.NumArgs() != 1) {
    fprintf(stderr, "Error: Please provide exactly 1 wave file. Given: %d\n\n",
            po.NumArgs());
    po.PrintUsage();
    SHERPA_ONNX_EXIT(EXIT_FAILURE);
  }

  if (!vad_config.Validate()) {
    fprintf(stderr, "Errors in vad_config!\n");
    return -1;
  }

  if (!asr_config.Validate()) {
    fprintf(stderr, "Errors in ASR config!\n");
    return -1;
  }

  int32_t token_count_per_chunk = SamplesToAudioTokens(16000 * chunk_size_ms / 1000);

  fprintf(stdout, "\n" ANSI_CYAN ANSI_BOLD "================================================================" ANSI_RESET "\n");
  fprintf(stdout, ANSI_CYAN ANSI_BOLD "   Qwen3-ASR 0.6B Streaming Inference (2.0s / 25 Audio Tokens)" ANSI_RESET "\n");
  fprintf(stdout, ANSI_CYAN ANSI_BOLD "================================================================" ANSI_RESET "\n");
  fprintf(stdout, "Chunk Size:         " ANSI_YELLOW ANSI_BOLD "%d ms (%.1f s)" ANSI_RESET "\n", chunk_size_ms, chunk_size_ms / 1000.0f);
  fprintf(stdout, "Audio Tokens/Chunk: " ANSI_GREEN ANSI_BOLD "%d Tokens" ANSI_RESET " (ConvFrontend 3x Stride-2 Downsampling)\n", token_count_per_chunk);
  fprintf(stdout, "Decode Interval:    %d ms\n", decode_interval_ms);
  fprintf(stdout, "CPU Threads:        %d\n", asr_config.model_config.num_threads);
  fprintf(stdout, "Simulate Realtime:  %s\n", simulate_realtime ? "true" : "false");
  fprintf(stdout, "----------------------------------------------------------------\n");

  fprintf(stdout, "Loading ASR Model & Silero VAD Engine...\n");
  auto init_start = std::chrono::steady_clock::now();
  sherpa_onnx::OfflineRecognizer recognizer(asr_config);
  auto vad = std::make_unique<sherpa_onnx::VoiceActivityDetector>(vad_config);
  auto init_end = std::chrono::steady_clock::now();
  float init_seconds = std::chrono::duration_cast<std::chrono::milliseconds>(init_end - init_start).count() / 1000.0f;
  fprintf(stdout, ANSI_GREEN "✓ Models loaded successfully in %.2f s" ANSI_RESET "\n\n", init_seconds);

  std::string wave_filename = po.GetArg(1);
  int32_t sampling_rate = -1;
  bool is_ok = false;
  auto samples = sherpa_onnx::ReadWave(wave_filename, &sampling_rate, &is_ok);
  if (!is_ok) {
    fprintf(stderr, "Failed to read '%s'\n", wave_filename.c_str());
    return -1;
  }

  if (sampling_rate != 16000) {
    fprintf(stdout, "Resampling from %d Hz to 16000 Hz...\n", sampling_rate);
    float min_freq = std::min<int32_t>(sampling_rate, 16000);
    float lowpass_cutoff = 0.99f * 0.5f * min_freq;
    int32_t lowpass_filter_width = 6;
    auto resampler = std::make_unique<sherpa_onnx::LinearResample>(
        sampling_rate, 16000, lowpass_cutoff, lowpass_filter_width);
    std::vector<float> out_samples;
    resampler->Resample(samples.data(), samples.size(), true, &out_samples);
    samples = std::move(out_samples);
  }

  const int32_t target_sr = 16000;
  const int32_t chunk_samples = static_cast<int32_t>(target_sr * (chunk_size_ms / 1000.0f));
  const int32_t vad_window_size = vad_config.silero_vad.window_size;
  const float total_audio_duration = samples.size() / static_cast<float>(target_sr);

  fprintf(stdout, ANSI_BOLD "Audio File:" ANSI_RESET " %s (Duration: %.2f s, Total ~%d Audio Tokens)\n",
          wave_filename.c_str(), total_audio_duration, SamplesToAudioTokens(samples.size()));
  fprintf(stdout, ANSI_YELLOW ">>> Starting Streaming Chunk Pipeline >>>" ANSI_RESET "\n\n");

  std::vector<float> active_utterance_buffer;
  std::string prev_hypothesis = "";
  std::string confirmed_prefix = "";
  int32_t total_interim_decodes = 0;
  int32_t total_rollback_events = 0;
  int32_t sentence_idx = 0;
  int32_t chunk_idx = 0;

  float last_decode_audio_time = 0.0f;
  float current_audio_time = 0.0f;
  float utterance_start_audio_time = 0.0f;
  bool in_speech = false;

  auto stream_start_wall = std::chrono::steady_clock::now();
  int32_t sample_offset = 0;

  while (sample_offset < samples.size()) {
    int32_t cur_chunk_len = std::min<int32_t>(chunk_samples, samples.size() - sample_offset);
    const float *chunk_ptr = samples.data() + sample_offset;

    // Feed VAD in vad_window_size slices
    for (int32_t v_off = 0; v_off < cur_chunk_len; v_off += vad_window_size) {
      int32_t v_len = std::min(vad_window_size, cur_chunk_len - v_off);
      if (v_len == vad_window_size) {
        vad->AcceptWaveform(chunk_ptr + v_off, v_len);
      }
    }

    current_audio_time = (sample_offset + cur_chunk_len) / static_cast<float>(target_sr);
    chunk_idx++;

    bool speech_detected = vad->IsSpeechDetected();

    if (speech_detected) {
      if (!in_speech) {
        in_speech = true;
        utterance_start_audio_time = current_audio_time;
        active_utterance_buffer.clear();
        prev_hypothesis = "";
        confirmed_prefix = "";
        last_decode_audio_time = current_audio_time;
      }
      active_utterance_buffer.insert(active_utterance_buffer.end(), chunk_ptr, chunk_ptr + cur_chunk_len);

      int32_t accumulated_tokens = SamplesToAudioTokens(active_utterance_buffer.size());
      float speech_len = active_utterance_buffer.size() / static_cast<float>(target_sr);
      float time_since_last_decode = current_audio_time - last_decode_audio_time;

      if (speech_len >= 0.5f && (time_since_last_decode >= (decode_interval_ms / 1000.0f) || time_since_last_decode == 0.0f)) {
        auto dec_start = std::chrono::steady_clock::now();
        auto stream = recognizer.CreateStream();
        stream->AcceptWaveform(target_sr, active_utterance_buffer.data(), active_utterance_buffer.size());
        recognizer.DecodeStream(stream.get());
        auto dec_end = std::chrono::steady_clock::now();
        float dec_ms = std::chrono::duration_cast<std::chrono::milliseconds>(dec_end - dec_start).count();

        std::string cur_hypothesis = stream->GetResult().text;
        total_interim_decodes++;
        last_decode_audio_time = current_audio_time;

        // Analyze Agreement & Rollback
        auto prev_chars = Utf8ToChars(prev_hypothesis);
        auto cur_chars = Utf8ToChars(cur_hypothesis);
        size_t lcp = GetLcpLength(prev_chars, cur_chars);

        bool rollback_occurred = false;
        std::string rolled_back_part = "";
        std::string rewritten_part = "";

        if (!prev_chars.empty() && lcp < prev_chars.size() && !cur_chars.empty()) {
          rollback_occurred = true;
          total_rollback_events++;
          rolled_back_part = JoinChars(prev_chars, lcp, prev_chars.size() - lcp);
          rewritten_part = JoinChars(cur_chars, lcp, cur_chars.size() - lcp);
        }

        // Compute confirmed vs hypothesized
        std::string lcp_str = JoinChars(cur_chars, 0, lcp);
        std::string hypothesis_tail = JoinChars(cur_chars, lcp, cur_chars.size() - lcp);

        // Display Streaming Status
        std::cout << ANSI_CYAN << "[Chunk #" << chunk_idx << " | T=" << std::fixed << std::setprecision(1) << current_audio_time
                  << "s (" << accumulated_tokens << " Audio Tokens) | Latency: " << std::setprecision(0) << dec_ms << "ms]" ANSI_RESET;

        if (rollback_occurred) {
          std::cout << ANSI_MAGENTA << " ⟲ [ROLLBACK: " ANSI_RED << rolled_back_part
                    << ANSI_MAGENTA << " ➔ " ANSI_GREEN << rewritten_part << ANSI_MAGENTA << "]" ANSI_RESET << "\n  ";
        }

        std::cout << "\n  " ANSI_GREEN << lcp_str << ANSI_RESET
                  << ANSI_YELLOW << ANSI_BOLD << hypothesis_tail << ANSI_RESET << "\n\n";

        prev_hypothesis = cur_hypothesis;
      }
    }

    // Check if VAD popped an utterance boundary (Silence / Speech End)
    while (!vad->Empty()) {
      const auto &segment = vad->Front();
      float seg_duration = segment.samples.size() / static_cast<float>(target_sr);
      float seg_start = segment.start / static_cast<float>(target_sr);
      float seg_end = seg_start + seg_duration;

      if (seg_duration >= 0.2f) {
        sentence_idx++;
        auto stream = recognizer.CreateStream();
        stream->AcceptWaveform(target_sr, segment.samples.data(), segment.samples.size());
        recognizer.DecodeStream(stream.get());
        std::string final_text = stream->GetResult().text;

        std::cout << ANSI_GREEN ANSI_BOLD "✔ [COMMITTED SENTENCE #" << sentence_idx << "]" ANSI_RESET
                  << " (" << std::fixed << std::setprecision(2) << seg_start << "s - " << seg_end
                  << "s | " << SamplesToAudioTokens(segment.samples.size()) << " Audio Tokens):\n"
                  << "   " ANSI_BOLD << final_text << ANSI_RESET << "\n\n";
      }

      vad->Pop();
      active_utterance_buffer.clear();
      prev_hypothesis = "";
      confirmed_prefix = "";
      in_speech = false;
    }

    if (simulate_realtime) {
      std::this_thread::sleep_for(std::chrono::milliseconds(chunk_size_ms));
    }

    sample_offset += cur_chunk_len;
  }

  // Flush remaining audio in VAD if any
  vad->Flush();
  while (!vad->Empty()) {
    const auto &segment = vad->Front();
    float seg_duration = segment.samples.size() / static_cast<float>(target_sr);
    float seg_start = segment.start / static_cast<float>(target_sr);
    float seg_end = seg_start + seg_duration;

    if (seg_duration >= 0.2f) {
      sentence_idx++;
      auto stream = recognizer.CreateStream();
      stream->AcceptWaveform(target_sr, segment.samples.data(), segment.samples.size());
      recognizer.DecodeStream(stream.get());
      std::string final_text = stream->GetResult().text;

      std::cout << ANSI_GREEN ANSI_BOLD "✔ [COMMITTED SENTENCE #" << sentence_idx << "]" ANSI_RESET
                << " (" << std::fixed << std::setprecision(2) << seg_start << "s - " << seg_end
                << "s | " << SamplesToAudioTokens(segment.samples.size()) << " Audio Tokens):\n"
                << "   " ANSI_BOLD << final_text << ANSI_RESET << "\n\n";
    }
    vad->Pop();
  }

  auto stream_end_wall = std::chrono::steady_clock::now();
  float total_wall_seconds = std::chrono::duration_cast<std::chrono::milliseconds>(stream_end_wall - stream_start_wall).count() / 1000.0f;

  fprintf(stdout, "================================================================\n");
  fprintf(stdout, ANSI_CYAN ANSI_BOLD "=== 2.0s Chunk / 25 Tokens Streaming Benchmark Summary ===" ANSI_RESET "\n");
  fprintf(stdout, "Total Audio Duration:   %.2f s\n", total_audio_duration);
  fprintf(stdout, "Total Wall Time:        %.2f s\n", total_wall_seconds);
  fprintf(stdout, "Real Time Factor (RTF): %.3f\n", total_wall_seconds / total_audio_duration);
  fprintf(stdout, "Total 2s Chunks:        %d\n", chunk_idx);
  fprintf(stdout, "Audio Tokens Processed: %d tokens (Avg 25 tokens/chunk)\n", SamplesToAudioTokens(samples.size()));
  fprintf(stdout, "Total Interim Decodes:  %d\n", total_interim_decodes);
  fprintf(stdout, "Total Sentences:        %d\n", sentence_idx);
  fprintf(stdout, "Rollback Events:        %d\n", total_rollback_events);
  fprintf(stdout, "================================================================\n\n");

  return 0;
}
