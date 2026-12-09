#ifndef LLAMA_GGUF_DECODER_H_
#define LLAMA_GGUF_DECODER_H_

#include <cstddef>
#include <cstdint>
#include <deque>
#include <functional>
#include <memory>
#include <mutex>
#include <string>
#include <unordered_map>
#include <vector>

#include "llama.h"

namespace simulst {

using StreamPartialFn = std::function<void(const std::string&)>;

struct SpeechLlmMeta {
  int32_t llm_dim = 1024;
  int32_t token_a_id = 0;
  int32_t token_a_end_id = 0;
  int32_t token_w_id = 0;
  std::vector<float> emb_a;
  std::vector<float> emb_a_end;
  // Match SpeechLLM embedding quantization at decode time (Q4/Q8 exports).
  bool audio_embed_int8_roundtrip = false;
  int32_t audio_qmax = 127;
};

struct SavedSegmentInputs {
  std::vector<float> audio_embeds;
  std::vector<int32_t> generated_ids;
};

// Shared GGUF weights + token embedding table. One instance per export_dir.
class LlamaGgufModel {
 public:
  ~LlamaGgufModel();

  LlamaGgufModel(const LlamaGgufModel&) = delete;
  LlamaGgufModel& operator=(const LlamaGgufModel&) = delete;

  static std::shared_ptr<LlamaGgufModel> Load(const std::string& gguf_path,
                                              const SpeechLlmMeta& meta,
                                              int32_t n_gpu_layers,
                                              std::string* error);

  llama_model* model() const { return model_; }
  const llama_vocab* vocab() const { return vocab_; }
  int32_t n_embd() const { return n_embd_; }
  int32_t n_vocab() const { return n_vocab_; }
  bool has_token_embd() const { return embd_data_ != nullptr || embd_fd_ >= 0; }

  // On-demand single-row dequantization from mmap'd GGUF with bounded LRU/FIFO cache.
  bool GetTokenEmbedding(int32_t token_id, float* out) const;
  std::vector<float> GetTokenEmbedding(int32_t token_id) const;

 private:
  static constexpr size_t kMaxCachedEmbdRows = 2048;

  LlamaGgufModel() = default;
  bool LoadTokenEmbdTable(const std::string& gguf_path, std::string* error);
  void ReleaseTokenEmbd();
  bool DequantizeRowLocked(int32_t token_id, float* out) const;

  llama_model* model_ = nullptr;
  const llama_vocab* vocab_ = nullptr;
  int32_t n_embd_ = 0;
  int32_t n_vocab_ = 0;

  // On-demand GGUF token_embd.weight view (mmap or pread fallback).
  int32_t embd_type_ = -1;
  size_t embd_file_offset_ = 0;
  size_t embd_row_bytes_ = 0;
  size_t embd_total_bytes_ = 0;
  void* embd_mmap_base_ = nullptr;
  size_t embd_mmap_size_ = 0;
  const uint8_t* embd_data_ = nullptr;
  int embd_fd_ = -1;

  mutable std::mutex embd_cache_mutex_;
  mutable std::unordered_map<int32_t, std::vector<float>> embd_cache_;
  mutable std::deque<int32_t> embd_cache_order_;
};

class LlamaGgufDecoder {
 public:
  LlamaGgufDecoder() = default;
  ~LlamaGgufDecoder();

  LlamaGgufDecoder(const LlamaGgufDecoder&) = delete;
  LlamaGgufDecoder& operator=(const LlamaGgufDecoder&) = delete;

  bool Init(const std::string& gguf_path, const SpeechLlmMeta& meta, int32_t n_ctx,
            int32_t n_batch, int32_t n_threads, int32_t n_gpu_layers,
            std::string* error);

  bool InitFromSharedModel(const std::shared_ptr<LlamaGgufModel>& model,
                           const SpeechLlmMeta& meta, int32_t n_ctx, int32_t n_batch,
                           int32_t n_threads, std::string* error);

  void Reset();
  void EvictCacheKeepRecent(int32_t keep_count);

  int32_t NPast() const { return n_past_; }

  // Incremental streaming decode matching python_ref/llama_gguf_decoder.feed_chunk().
  // Invokes [on_partial] with cumulative chunk text after each generated token.
  std::string FeedChunk(const std::string& prompt, const float* audio_embeds,
                        int32_t num_frames, int32_t max_new_tokens,
                        float repetition_penalty, float first_token_eos_threshold,
                        int32_t punct_kv_mode, bool is_new_segment,
                        bool is_segment_end, bool eos_penalty_only_last_chunk,
                        bool clear_kv_on_sentence_end,
                        const StreamPartialFn& on_partial = nullptr);

  std::string GenerateChunk(const std::string& prompt, const float* audio_embeds,
                            int32_t num_frames, int32_t max_new_tokens,
                            float repetition_penalty,
                            float first_token_eos_threshold, int32_t punct_kv_mode,
                            bool is_first_chunk, bool is_last_chunk,
                            bool eos_penalty_only_last_chunk);

  static bool EndsWithSentencePunct(const std::string& text);

 private:
  bool InitContext(const SpeechLlmMeta& meta, int32_t n_ctx, int32_t n_batch,
                   int32_t n_threads, std::string* error);
  std::vector<float> EmbedText(const std::string& text) const;
  std::vector<float> EmbedTokenId(int32_t token_id) const;
  bool PrefillEmbeddings(const float* embeddings, int32_t num_frames,
                         bool want_logits);
  std::string AutoregressAfterAEnd(int32_t max_new_tokens,
                                   float repetition_penalty,
                                   float first_token_eos_threshold,
                                   int32_t punct_kv_mode,
                                   bool apply_first_token_eos_threshold,
                                   const StreamPartialFn& on_partial = nullptr);
  std::string MaybeEvictCache(std::string text);
  std::vector<float> SampleLogits() const;
  void TruncateKv(int32_t remove_len);
  static int32_t ArgMax(const std::vector<float>& logits);
  static std::vector<float> Softmax(const std::vector<float>& logits);

  std::shared_ptr<LlamaGgufModel> shared_model_;
  std::shared_ptr<LlamaGgufModel> owned_model_;
  llama_context* ctx_ = nullptr;
  llama_batch single_token_batch_{};
  bool has_single_token_batch_ = false;

  SpeechLlmMeta meta_;
  int32_t n_ctx_ = 8192;
  int32_t n_batch_ = 512;
  int32_t n_embd_ = 0;
  int32_t n_vocab_ = 0;
  int32_t n_past_ = 0;
  int32_t prompt_kv_len_ = -1;
  int32_t segment_count_ = 0;
  int32_t current_segment_chunk_index_ = 0;
  int32_t total_chunks_prefilled_ = 0;
  int32_t sys_prompt_len_ = 0;
  std::vector<int32_t> segment_start_positions_;
  std::string system_prompt_;
  std::vector<float> current_segment_audio_;
  std::vector<int32_t> last_generated_ids_;
  std::vector<SavedSegmentInputs> segment_history_;
};

}  // namespace simulst

#endif  // LLAMA_GGUF_DECODER_H_
