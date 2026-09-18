// c-api-examples/online-qwen3-asr-c-api.c
//
// Phase 2: Online Qwen3-ASR C-API Example & Test
// Copyright (c)  2026 VoiceHub Team & Xiaomi Corporation

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "sherpa-onnx/c-api/c-api.h"

int32_t main(int32_t argc, char *argv[]) {
  const char *base_dir =
      "/Users/guokezhen/Desktop/实习-时空壶/VoiceHub/models/asr/"
      "sherpa-onnx-qwen3-asr-0.6B-int8-2026-03-25";

  char conv_frontend[512];
  char encoder[512];
  char decoder[512];
  char tokenizer[512];
  char wav_filename[512];

  snprintf(conv_frontend, sizeof(conv_frontend), "%s/conv_frontend.onnx",
           base_dir);
  snprintf(encoder, sizeof(encoder), "%s/encoder.int8.onnx", base_dir);
  snprintf(decoder, sizeof(decoder), "%s/decoder.int8.onnx", base_dir);
  snprintf(tokenizer, sizeof(tokenizer), "%s/tokenizer", base_dir);

  if (argc > 1) {
    snprintf(wav_filename, sizeof(wav_filename), "%s", argv[1]);
  } else {
    snprintf(wav_filename, sizeof(wav_filename),
             "%s/test_wavs/codeswitch.wav", base_dir);
  }

  printf("Reading audio file: %s\n", wav_filename);
  const SherpaOnnxWave *wave = SherpaOnnxReadWave(wav_filename);
  if (wave == NULL) {
    fprintf(stderr, "Failed to read %s\n", wav_filename);
    return -1;
  }

  SherpaOnnxOnlineQwen3AsrConfig config;
  memset(&config, 0, sizeof(config));
  config.model_config.conv_frontend = conv_frontend;
  config.model_config.encoder = encoder;
  config.model_config.decoder = decoder;
  config.model_config.tokenizer = tokenizer;
  config.model_config.chunk_size_ms = 2000;
  config.model_config.max_total_len = 512;
  config.model_config.max_new_tokens = 32;
  config.model_config.temperature = 1e-6f;
  config.model_config.top_p = 0.8f;
  config.model_config.seed = 42;
  config.model_config.num_threads = 2;
  config.model_config.provider = "cpu";
  config.model_config.debug = 0;

  printf("Creating OnlineQwen3AsrRecognizer via C-API...\n");
  const SherpaOnnxOnlineQwen3AsrRecognizer *recognizer =
      SherpaOnnxCreateOnlineQwen3AsrRecognizer(&config);
  if (recognizer == NULL) {
    fprintf(stderr, "Failed to create recognizer from C-API!\n");
    SherpaOnnxFreeWave(wave);
    return -1;
  }
  printf("✓ Recognizer created successfully.\n");

  const SherpaOnnxOnlineQwen3AsrStream *stream =
      SherpaOnnxCreateOnlineQwen3AsrStream(recognizer);
  if (stream == NULL) {
    fprintf(stderr, "Failed to create stream from C-API!\n");
    SherpaOnnxDestroyOnlineQwen3AsrRecognizer(recognizer);
    SherpaOnnxFreeWave(wave);
    return -1;
  }

  printf("Simulating live audio stream chunk feed (0.2s chunks)...\n\n");
  int32_t chunk_step_samples = (int32_t)(wave->sample_rate * 0.2f);
  int32_t offset = 0;
  int32_t step = 0;

  while (offset < wave->num_samples) {
    int32_t cur = chunk_step_samples;
    if (offset + cur > wave->num_samples) {
      cur = wave->num_samples - offset;
    }

    SherpaOnnxOnlineQwen3AsrAcceptWaveform(stream, wave->sample_rate,
                                          wave->samples + offset, cur);
    offset += cur;

    if (offset >= wave->num_samples) {
      SherpaOnnxOnlineQwen3AsrInputFinished(stream);
    }

    while (SherpaOnnxIsOnlineQwen3AsrStreamReady(recognizer, stream)) {
      step++;
      SherpaOnnxDecodeOnlineQwen3AsrStream(recognizer, stream);
      const SherpaOnnxOnlineQwen3AsrResult *result =
          SherpaOnnxGetOnlineQwen3AsrResult(recognizer, stream);

      printf("[C-API Step #%d] Rollback: %s | Prefill: %.1fms | Decode: %.1fms\n",
             step, result->is_rollback ? "YES" : "NO", result->prefill_time_ms,
             result->decode_time_ms);
      printf("   Confirmed: \"%s\"\n", result->confirmed_text);
      printf("   Interim:   \"%s\"\n", result->interim_text);
      printf("   JSON:      %s\n\n", result->json);

      SherpaOnnxDestroyOnlineQwen3AsrResult(result);
    }
  }

  const SherpaOnnxOnlineQwen3AsrResult *final_result =
      SherpaOnnxGetOnlineQwen3AsrResult(recognizer, stream);
  printf("==================================================================\n");
  printf("Final Decoded Text: %s\n", final_result->text);
  printf("==================================================================\n");
  SherpaOnnxDestroyOnlineQwen3AsrResult(final_result);

  SherpaOnnxDestroyOnlineQwen3AsrStream(stream);
  SherpaOnnxDestroyOnlineQwen3AsrRecognizer(recognizer);
  SherpaOnnxFreeWave(wave);

  return 0;
}
