#include "llamacpp_asr.h"

#include <cstdio>
#include <cstdlib>

int main(int argc, char** argv) {
    if (argc < 4) {
        std::fprintf(stderr,
                     "Usage: %s <model.gguf> <mmproj.gguf> <audio.wav> "
                     "[n_gpu_layers]\n",
                     argv[0]);
        return 1;
    }

    LlamaAsrConfig config;
    config.model_path = argv[1];
    config.mmproj_path = argv[2];
    config.n_gpu_layers = argc > 4 ? std::atoi(argv[4]) : -1;
    config.n_ctx = 2048;
    config.n_batch = 512;
    config.n_threads = 4;
    config.max_tokens = 256;

    std::fprintf(stderr, "[1/2] Loading Qwen3-ASR Q8_0...\n");
    LlamaAsr asr;
    if (!asr.Init(config)) {
        std::fprintf(stderr, "FAILED: %s\n", asr.LastError().c_str());
        return 1;
    }

    std::fprintf(stderr, "[2/2] Transcribing %s...\n", argv[3]);
    std::string result = asr.TranscribeFile(argv[3]);
    if (result.empty()) {
        std::fprintf(stderr, "FAILED: %s\n", asr.LastError().c_str());
        return 1;
    }
    std::printf("%s\n", result.c_str());
    return 0;
}
