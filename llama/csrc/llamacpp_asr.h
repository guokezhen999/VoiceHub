#ifndef LLAMACPP_ASR_H_
#define LLAMACPP_ASR_H_

#include <cstddef>
#include <cstdint>
#include <string>

struct llama_context;
struct llama_model;
struct llama_sampler;
struct llama_vocab;
struct mtmd_bitmap;
struct mtmd_context;

struct LlamaAsrConfig {
    std::string model_path;
    std::string mmproj_path;
    int32_t n_ctx = 2048;
    int32_t n_batch = 512;
    int32_t n_threads = 4;
    int32_t n_gpu_layers = -1;
    int32_t max_tokens = 256;
};

class LlamaAsr {
public:
    LlamaAsr() = default;
    ~LlamaAsr();

    LlamaAsr(const LlamaAsr&) = delete;
    LlamaAsr& operator=(const LlamaAsr&) = delete;

    bool Init(const LlamaAsrConfig& config);
    bool IsReady() const;
    std::string TranscribePcm(const float* samples, size_t n_samples,
                              int32_t sample_rate);
    std::string TranscribeFile(const std::string& audio_path);
    const std::string& LastError() const { return error_; }

private:
    std::string TranscribeBitmap(mtmd_bitmap* bitmap);
    std::string BuildPrompt();

    LlamaAsrConfig config_;
    llama_model* model_ = nullptr;
    llama_context* ctx_ = nullptr;
    const llama_vocab* vocab_ = nullptr;
    llama_sampler* sampler_ = nullptr;
    mtmd_context* mtmd_ctx_ = nullptr;
    std::string error_;
};

#endif  // LLAMACPP_ASR_H_
