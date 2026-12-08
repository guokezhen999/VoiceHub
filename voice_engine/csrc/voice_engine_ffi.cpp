#include "voice_engine_ffi.h"

#ifdef __APPLE__
#include <AudioToolbox/AudioToolbox.h>
#endif

#include <cstring>
#include <exception>
#include <memory>
#include <string>

#include "nlohmann/json.hpp"
#include "streaming_asr_pipeline.h"
#include "voice_engine_config.h"

namespace {

thread_local std::string g_last_error;

void SetError(const std::string& msg) {
  g_last_error = msg;
}

#ifdef __APPLE__
struct ExtAudioFileGuard {
  ExtAudioFileRef ref = nullptr;
  ~ExtAudioFileGuard() {
    if (ref) ExtAudioFileDispose(ref);
  }
};
#endif

// Copy a std::string to a heap C string the caller frees with voice_engine_free_string.
const char* ToHeap(const std::string& s) {
  char* buf = new char[s.size() + 1];
  std::memcpy(buf, s.c_str(), s.size() + 1);
  return buf;
}

}  // namespace

struct VoiceEngineHandle {
  voice_engine::StreamingAsrPipeline pipeline;
};

VoiceEngineHandle* voice_engine_create(const char* json_config) {
  try {
    g_last_error.clear();
    if (!json_config) {
      SetError("json_config is null");
      return nullptr;
    }

    voice_engine::VoiceEngineConfig cfg;
    try {
      nlohmann::json j = nlohmann::json::parse(json_config);

      std::string mode = j.value("mode", "online");
      cfg.mode = (mode == "offline") ? voice_engine::AsrMode::kOffline
                                     : voice_engine::AsrMode::kOnline;
      cfg.encoder = j.value("encoder", "");
      cfg.decoder = j.value("decoder", "");
      cfg.joiner = j.value("joiner", "");
      cfg.tokens = j.value("tokens", "");
      cfg.model_type = j.value("model_type", "");
      cfg.decoding_method = j.value("decoding_method", "modified_beam_search");
      cfg.max_active_paths = j.value("max_active_paths", 4);
      cfg.num_threads = j.value("num_threads", 1);
      cfg.provider = j.value("provider", "cpu");
      cfg.debug = j.value("debug", false);

      // Qwen3 ASR
      cfg.conv_frontend = j.value("conv_frontend", "");
      cfg.tokenizer = j.value("tokenizer", "");
      cfg.hotwords = j.value("hotwords", "");
      cfg.chunk_size_ms = j.value("chunk_size_ms", 2000);
      cfg.max_total_len = j.value("max_total_len", 512);
      cfg.max_new_tokens = j.value("max_new_tokens", 64);
      cfg.temperature = j.value("temperature", 0.0f);
      cfg.top_p = j.value("top_p", 0.8f);
      cfg.seed = j.value("seed", 42);
      cfg.gguf_model = j.value("gguf_model", "");
      cfg.mmproj = j.value("mmproj", "");
      cfg.n_ctx = j.value("n_ctx", 2048);
      cfg.n_gpu_layers = j.value("n_gpu_layers", -1);

      if (j.contains("vad")) {
        const auto& v = j["vad"];
        cfg.vad_model = v.value("model", "");
        cfg.vad_threshold = v.value("threshold", 0.5f);
        cfg.vad_min_silence_duration = v.value("min_silence_duration", 0.5f);
        cfg.vad_min_speech_duration = v.value("min_speech_duration", 0.25f);
        cfg.vad_window_size = v.value("window_size", 512);
        cfg.vad_max_speech_duration = v.value("max_speech_duration", 20.0f);
        cfg.vad_sample_rate = v.value("sample_rate", 16000);
        cfg.vad_num_threads = v.value("num_threads", 1);
        cfg.vad_buffer_size_seconds = v.value("buffer_size_seconds", 60.0f);
      }
      if (j.contains("vad_model")) cfg.vad_model = j.value("vad_model", cfg.vad_model);

      if (j.contains("endpoint")) {
        const auto& e = j["endpoint"];
        cfg.enable_endpoint = e.value("enable", true);
        cfg.rule1_min_trailing_silence = e.value("rule1_min_trailing_silence", 2.4f);
        cfg.rule2_min_trailing_silence = e.value("rule2_min_trailing_silence", 1.0f);
      }

      cfg.circular_buffer_capacity = j.value("circular_buffer_capacity", 480000);
      cfg.max_pre_speech_samples = j.value("max_pre_speech_samples", 8000);
      cfg.max_post_speech_samples = j.value("max_post_speech_samples", 8000);
    } catch (const std::exception& e) {
      SetError(std::string("invalid json config: ") + e.what());
      return nullptr;
    }

    auto handle = std::make_unique<VoiceEngineHandle>();
    if (!handle->pipeline.Init(cfg)) {
      SetError(handle->pipeline.LastError());
      return nullptr;
    }
    return handle.release();
  } catch (const std::exception& e) {
    SetError(e.what());
    return nullptr;
  } catch (...) {
    SetError("unknown C++ exception in voice_engine_create");
    return nullptr;
  }
}

void voice_engine_accept_waveform(VoiceEngineHandle* handle,
                                  const float* samples, int32_t n) {
  try {
    if (!handle) return;
    handle->pipeline.AcceptWaveform(samples, n);
  } catch (const std::exception& e) {
    SetError(e.what());
  } catch (...) {
    SetError("unknown C++ exception in voice_engine_accept_waveform");
  }
}

const char* voice_engine_poll(VoiceEngineHandle* handle) {
  try {
    g_last_error.clear();
    if (!handle) {
      SetError("handle is null");
      return nullptr;
    }
    return ToHeap(handle->pipeline.PollJson());
  } catch (const std::exception& e) {
    SetError(e.what());
    return nullptr;
  } catch (...) {
    SetError("unknown C++ exception in voice_engine_poll");
    return nullptr;
  }
}

void voice_engine_flush(VoiceEngineHandle* handle) {
  try {
    if (!handle) return;
    handle->pipeline.Flush();
  } catch (const std::exception& e) {
    SetError(e.what());
  } catch (...) {
    SetError("unknown C++ exception in voice_engine_flush");
  }
}

void voice_engine_reset(VoiceEngineHandle* handle) {
  try {
    if (!handle) return;
    handle->pipeline.Reset();
  } catch (const std::exception& e) {
    SetError(e.what());
  } catch (...) {
    SetError("unknown C++ exception in voice_engine_reset");
  }
}

void voice_engine_destroy(VoiceEngineHandle* handle) {
  try {
    delete handle;
  } catch (...) {}
}

void voice_engine_free_string(const char* str) {
  try {
    delete[] str;
  } catch (...) {}
}

const char* voice_engine_last_error() {
  try {
    if (g_last_error.empty()) return nullptr;
    return g_last_error.c_str();
  } catch (...) {
    return nullptr;
  }
}

float* voice_engine_decode_file(const char* path, int32_t* out_n) {
  try {
    g_last_error.clear();
    if (!path || !out_n) return nullptr;
    *out_n = 0;

#ifdef __APPLE__
    CFStringRef pathStr = CFStringCreateWithCString(nullptr, path, kCFStringEncodingUTF8);
    if (!pathStr) return nullptr;

    CFURLRef url = CFURLCreateWithFileSystemPath(nullptr, pathStr, kCFURLPOSIXPathStyle, false);
    CFRelease(pathStr);
    if (!url) return nullptr;

    ExtAudioFileGuard audioFileGuard;
    OSStatus status = ExtAudioFileOpenURL(url, &audioFileGuard.ref);
    CFRelease(url);
    if (status != noErr || !audioFileGuard.ref) return nullptr;

    // Set client format to 16kHz Float32 mono PCM
    AudioStreamBasicDescription clientFormat;
    std::memset(&clientFormat, 0, sizeof(clientFormat));
    clientFormat.mSampleRate = 16000.0;
    clientFormat.mFormatID = kAudioFormatLinearPCM;
    clientFormat.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked;
    clientFormat.mBitsPerChannel = 32;
    clientFormat.mChannelsPerFrame = 1;
    clientFormat.mFramesPerPacket = 1;
    clientFormat.mBytesPerFrame = 4;
    clientFormat.mBytesPerPacket = 4;

    status = ExtAudioFileSetProperty(audioFileGuard.ref, kExtAudioFileProperty_ClientDataFormat,
                                     sizeof(clientFormat), &clientFormat);
    if (status != noErr) {
      return nullptr;
    }

    std::vector<float> allSamples;
    const int kBufferSize = 4096;
    std::vector<float> buffer(kBufferSize);

    AudioBufferList bufferList;
    bufferList.mNumberBuffers = 1;
    bufferList.mBuffers[0].mNumberChannels = 1;
    bufferList.mBuffers[0].mData = buffer.data();

    while (true) {
      UInt32 numFrames = kBufferSize;
      // ExtAudioFileRead updates mDataByteSize in-place to bytes read; reset it
      // every iteration to prevent progressive buffer shrinking / truncation.
      bufferList.mBuffers[0].mDataByteSize = kBufferSize * sizeof(float);
      bufferList.mBuffers[0].mData = buffer.data();
      status = ExtAudioFileRead(audioFileGuard.ref, &numFrames, &bufferList);
      if (status != noErr || numFrames == 0) break;
      allSamples.insert(allSamples.end(), buffer.begin(), buffer.begin() + numFrames);
    }

    if (allSamples.empty()) return nullptr;

    *out_n = static_cast<int32_t>(allSamples.size());
    float* outSamples = new float[allSamples.size()];
    std::memcpy(outSamples, allSamples.data(), allSamples.size() * sizeof(float));
    return outSamples;
#else
    return nullptr;
#endif
  } catch (const std::exception& e) {
    SetError(e.what());
    if (out_n) *out_n = 0;
    return nullptr;
  } catch (...) {
    SetError("unknown C++ exception in voice_engine_decode_file");
    if (out_n) *out_n = 0;
    return nullptr;
  }
}

void voice_engine_free_samples(float* samples) {
  try {
    delete[] samples;
  } catch (...) {}
}
