#include "llama_gguf_decoder.h"

#include <algorithm>
#include <cerrno>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fcntl.h>
#include <limits>
#include <mutex>
#include <string_view>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>
#include <vector>

#include "ggml.h"
#include "gguf.h"
#include "llama.h"

namespace simulst {
namespace {

std::once_flag g_simulst_llama_backend_once;

bool SimulstDebugEnabled() {
  const char* v = std::getenv("SIMULST_DEBUG");
  return v && v[0] != '\0' && std::string_view(v) != "0";
}

bool PreadExact(int fd, void* dst, size_t nbytes, off_t offset) {
  auto* out = static_cast<uint8_t*>(dst);
  size_t done = 0;
  while (done < nbytes) {
    const ssize_t n =
        ::pread(fd, out + done, nbytes - done, offset + static_cast<off_t>(done));
    if (n < 0) {
      if (errno == EINTR) continue;
      return false;
    }
    if (n == 0) return false;
    done += static_cast<size_t>(n);
  }
  return true;
}

void EnsureLlamaBackendInit() {
  std::call_once(g_simulst_llama_backend_once, []() {
    llama_backend_init();
  });
}

// Symmetric per-token INT8 roundtrip used by quantized SpeechLLM exports.
static void RoundtripAudioEmbedsInt8(float* embeds, int32_t num_frames,
                                     int32_t n_embd, int32_t qmax) {
  if (!embeds || num_frames <= 0 || n_embd <= 0 || qmax <= 0) return;
  for (int32_t t = 0; t < num_frames; ++t) {
    float* row = embeds + static_cast<size_t>(t) * static_cast<size_t>(n_embd);
    float absmax = 0.0f;
    for (int32_t i = 0; i < n_embd; ++i) {
      absmax = std::max(absmax, std::fabs(row[i]));
    }
    if (absmax <= 0.0f) continue;
    const float scale = absmax / static_cast<float>(qmax);
    for (int32_t i = 0; i < n_embd; ++i) {
      float q = std::round(row[i] / scale);
      if (q > static_cast<float>(qmax)) q = static_cast<float>(qmax);
      if (q < static_cast<float>(-qmax)) q = static_cast<float>(-qmax);
      row[i] = q * scale;
    }
  }
}

}  // namespace

LlamaGgufModel::~LlamaGgufModel() {
  ReleaseTokenEmbd();
  if (model_) {
    llama_model_free(model_);
    model_ = nullptr;
  }
}

void LlamaGgufModel::ReleaseTokenEmbd() {
  {
    std::lock_guard<std::mutex> lock(embd_cache_mutex_);
    embd_cache_.clear();
    embd_cache_order_.clear();
  }
  if (embd_mmap_base_ && embd_mmap_base_ != MAP_FAILED) {
    ::munmap(embd_mmap_base_, embd_mmap_size_);
  }
  embd_mmap_base_ = nullptr;
  embd_mmap_size_ = 0;
  embd_data_ = nullptr;
  if (embd_fd_ >= 0) {
    ::close(embd_fd_);
    embd_fd_ = -1;
  }
  embd_type_ = -1;
  embd_file_offset_ = 0;
  embd_row_bytes_ = 0;
  embd_total_bytes_ = 0;
}

bool LlamaGgufModel::LoadTokenEmbdTable(const std::string& gguf_path, std::string* error) {
  ReleaseTokenEmbd();

  ggml_context* ctx_meta = nullptr;
  gguf_init_params params{};
  params.no_alloc = true;
  params.ctx = &ctx_meta;
  gguf_context* ctx_gguf = gguf_init_from_file(gguf_path.c_str(), params);
  if (!ctx_gguf) {
    if (error) *error = "failed to open GGUF for token_embd: " + gguf_path;
    return false;
  }

  const int64_t tensor_id = gguf_find_tensor(ctx_gguf, "token_embd.weight");
  if (tensor_id < 0) {
    gguf_free(ctx_gguf);
    ggml_free(ctx_meta);
    if (error) *error = "token_embd.weight not found in " + gguf_path;
    return false;
  }

  ggml_tensor* tensor = ggml_get_tensor(ctx_meta, "token_embd.weight");
  const int64_t n_rows = tensor->ne[1] > 0 ? tensor->ne[1] : n_vocab_;
  const int64_t n_cols = tensor->ne[0] > 0 ? tensor->ne[0] : n_embd_;
  if (n_rows != n_vocab_ || n_cols != n_embd_) {
    gguf_free(ctx_gguf);
    ggml_free(ctx_meta);
    if (error) {
      *error = "unexpected token_embd.weight shape in " + gguf_path;
    }
    return false;
  }

  const ggml_type tensor_type = gguf_get_tensor_type(ctx_gguf, tensor_id);
  const int64_t blck_size = ggml_blck_size(tensor_type);
  if (blck_size <= 0 || (n_embd_ % blck_size) != 0) {
    gguf_free(ctx_gguf);
    ggml_free(ctx_meta);
    if (error) {
      *error = std::string("incompatible token_embd block size for dtype ") +
               ggml_type_name(tensor_type) + " in " + gguf_path;
    }
    return false;
  }

  if (tensor_type != GGML_TYPE_F32 && tensor_type != GGML_TYPE_F16) {
    const ggml_type_traits* traits = ggml_get_type_traits(tensor_type);
    if (!traits || !traits->to_float) {
      gguf_free(ctx_gguf);
      ggml_free(ctx_meta);
      if (error) {
        *error = std::string("unsupported token_embd dtype ") +
                 ggml_type_name(tensor_type) + " in " + gguf_path;
      }
      return false;
    }
  }

  const size_t row_bytes = ggml_row_size(tensor_type, n_embd_);
  const size_t total_bytes = static_cast<size_t>(n_vocab_) * row_bytes;
  const size_t tensor_nbytes = gguf_get_tensor_size(ctx_gguf, tensor_id);
  if (row_bytes == 0 || tensor_nbytes < total_bytes) {
    gguf_free(ctx_gguf);
    ggml_free(ctx_meta);
    if (error) {
      *error = "invalid token_embd.weight byte size in " + gguf_path;
    }
    return false;
  }

  const size_t file_offset =
      gguf_get_data_offset(ctx_gguf) + gguf_get_tensor_offset(ctx_gguf, tensor_id);

  // Release GGUF metadata contexts immediately before mapping the tensor slice.
  gguf_free(ctx_gguf);
  ggml_free(ctx_meta);

  const int fd = ::open(gguf_path.c_str(), O_RDONLY);
  if (fd < 0) {
    if (error) *error = "failed to open GGUF file: " + gguf_path;
    return false;
  }

  struct stat st{};
  if (::fstat(fd, &st) != 0 || st.st_size < 0 ||
      static_cast<uint64_t>(st.st_size) <
          static_cast<uint64_t>(file_offset) + static_cast<uint64_t>(total_bytes)) {
    ::close(fd);
    if (error) *error = "truncated GGUF token_embd.weight in " + gguf_path;
    return false;
  }

  embd_type_ = static_cast<int32_t>(tensor_type);
  embd_file_offset_ = file_offset;
  embd_row_bytes_ = row_bytes;
  embd_total_bytes_ = total_bytes;

  const long page_size_raw = ::sysconf(_SC_PAGESIZE);
  const size_t page_size =
      page_size_raw > 0 ? static_cast<size_t>(page_size_raw) : 4096;
  const size_t aligned_offset = (file_offset / page_size) * page_size;
  const size_t delta = file_offset - aligned_offset;
  const size_t map_len = delta + total_bytes;

  void* mapped = ::mmap(nullptr, map_len, PROT_READ, MAP_PRIVATE, fd,
                        static_cast<off_t>(aligned_offset));
  if (mapped != MAP_FAILED) {
    embd_mmap_base_ = mapped;
    embd_mmap_size_ = map_len;
    embd_data_ = static_cast<const uint8_t*>(mapped) + delta;
    ::close(fd);
  } else {
    // Fallback to pread() if mmap is unavailable (e.g., VA pressure).
    embd_fd_ = fd;
  }
  return true;
}

bool LlamaGgufModel::DequantizeRowLocked(int32_t token_id, float* out) const {
  if (!out || token_id < 0 || token_id >= n_vocab_ || n_embd_ <= 0 ||
      embd_row_bytes_ == 0) {
    return false;
  }

  const uint8_t* src = nullptr;
  std::vector<uint8_t> scratch;
  if (embd_data_) {
    src = embd_data_ + static_cast<size_t>(token_id) * embd_row_bytes_;
  } else if (embd_fd_ >= 0) {
    scratch.resize(embd_row_bytes_);
    const off_t row_off = static_cast<off_t>(
        embd_file_offset_ + static_cast<size_t>(token_id) * embd_row_bytes_);
    if (!PreadExact(embd_fd_, scratch.data(), embd_row_bytes_, row_off)) {
      return false;
    }
    src = scratch.data();
  } else {
    return false;
  }

  const ggml_type tensor_type = static_cast<ggml_type>(embd_type_);
  if (tensor_type == GGML_TYPE_F32) {
    std::memcpy(out, src, static_cast<size_t>(n_embd_) * sizeof(float));
    return true;
  }
  if (tensor_type == GGML_TYPE_F16) {
    const auto* f16 = reinterpret_cast<const ggml_fp16_t*>(src);
    for (int32_t i = 0; i < n_embd_; ++i) {
      out[i] = ggml_fp16_to_fp32(f16[i]);
    }
    return true;
  }

  const ggml_type_traits* traits = ggml_get_type_traits(tensor_type);
  if (!traits || !traits->to_float) {
    return false;
  }
  traits->to_float(src, out, n_embd_);
  return true;
}

bool LlamaGgufModel::GetTokenEmbedding(int32_t token_id, float* out) const {
  if (!out || token_id < 0 || token_id >= n_vocab_ || n_embd_ <= 0 ||
      !has_token_embd()) {
    return false;
  }

  const size_t bytes = static_cast<size_t>(n_embd_) * sizeof(float);
  std::lock_guard<std::mutex> lock(embd_cache_mutex_);
  auto it = embd_cache_.find(token_id);
  if (it != embd_cache_.end()) {
    std::memcpy(out, it->second.data(), bytes);
    return true;
  }

  std::vector<float> row(static_cast<size_t>(n_embd_), 0.0f);
  if (!DequantizeRowLocked(token_id, row.data())) {
    return false;
  }
  std::memcpy(out, row.data(), bytes);

  if (embd_cache_.size() >= kMaxCachedEmbdRows && !embd_cache_order_.empty()) {
    const int32_t evict_id = embd_cache_order_.front();
    embd_cache_order_.pop_front();
    embd_cache_.erase(evict_id);
  }
  embd_cache_.emplace(token_id, std::move(row));
  embd_cache_order_.push_back(token_id);
  return true;
}

std::vector<float> LlamaGgufModel::GetTokenEmbedding(int32_t token_id) const {
  std::vector<float> out(static_cast<size_t>(std::max(0, n_embd_)), 0.0f);
  if (n_embd_ > 0) {
    GetTokenEmbedding(token_id, out.data());
  }
  return out;
}

std::shared_ptr<LlamaGgufModel> LlamaGgufModel::Load(const std::string& gguf_path,
                                                     const SpeechLlmMeta& meta,
                                                     int32_t n_gpu_layers,
                                                     std::string* error) {
  EnsureLlamaBackendInit();
  auto model = std::shared_ptr<LlamaGgufModel>(new LlamaGgufModel());

  llama_model_params model_params = llama_model_default_params();
  model_params.n_gpu_layers = n_gpu_layers;
  model_params.use_mmap = true;
  model_params.use_mlock = false;

  model->model_ = llama_model_load_from_file(gguf_path.c_str(), model_params);
  if (!model->model_) {
    if (error) *error = "failed to load GGUF: " + gguf_path;
    return nullptr;
  }

  model->vocab_ = llama_model_get_vocab(model->model_);
  model->n_embd_ = llama_model_n_embd(model->model_);
  model->n_vocab_ = llama_vocab_n_tokens(model->vocab_);

  if (model->n_embd_ != meta.llm_dim) {
    if (error) {
      *error = "GGUF n_embd=" + std::to_string(model->n_embd_) +
               " does not match llm_dim=" + std::to_string(meta.llm_dim);
    }
    return nullptr;
  }
  if (!model->LoadTokenEmbdTable(gguf_path, error)) {
    return nullptr;
  }
  return model;
}

LlamaGgufDecoder::~LlamaGgufDecoder() {
  if (has_single_token_batch_) {
    llama_batch_free(single_token_batch_);
    has_single_token_batch_ = false;
  }
  if (ctx_) {
    llama_free(ctx_);
    ctx_ = nullptr;
  }
  owned_model_.reset();
  shared_model_.reset();
}

bool LlamaGgufDecoder::InitContext(const SpeechLlmMeta& meta, int32_t n_ctx,
                                   int32_t n_batch, int32_t n_threads,
                                   std::string* error) {
  meta_ = meta;
  n_ctx_ = n_ctx;
  n_batch_ = n_batch;

  if (!shared_model_ || !shared_model_->model()) {
    if (error) *error = "shared GGUF model is not loaded";
    return false;
  }

  n_embd_ = shared_model_->n_embd();
  n_vocab_ = shared_model_->n_vocab();

  if (static_cast<int32_t>(meta_.emb_a.size()) != meta_.llm_dim ||
      static_cast<int32_t>(meta_.emb_a_end.size()) != meta_.llm_dim) {
    if (error) *error = "invalid <A>/</A> patch embedding size";
    return false;
  }

  if (has_single_token_batch_) {
    llama_batch_free(single_token_batch_);
    has_single_token_batch_ = false;
  }
  if (ctx_) {
    llama_free(ctx_);
    ctx_ = nullptr;
  }

  llama_context_params ctx_params = llama_context_default_params();
  ctx_params.n_ctx = n_ctx;
  ctx_params.n_batch = n_batch;
  ctx_params.n_ubatch = n_batch;
  ctx_params.n_seq_max = 1;

  ctx_ = llama_init_from_model(shared_model_->model(), ctx_params);
  if (!ctx_) {
    if (error) *error = "failed to create llama context";
    return false;
  }

  single_token_batch_ = llama_batch_init(1, n_embd_, 1);
  has_single_token_batch_ = true;

  if (n_threads > 0) {
    llama_set_n_threads(ctx_, n_threads, n_threads);
  }

  Reset();
  return true;
}

bool LlamaGgufDecoder::Init(const std::string& gguf_path, const SpeechLlmMeta& meta,
                            int32_t n_ctx, int32_t n_batch, int32_t n_threads,
                            int32_t n_gpu_layers, std::string* error) {
  owned_model_ = LlamaGgufModel::Load(gguf_path, meta, n_gpu_layers, error);
  if (!owned_model_) {
    return false;
  }
  shared_model_ = owned_model_;
  return InitContext(meta, n_ctx, n_batch, n_threads, error);
}

bool LlamaGgufDecoder::InitFromSharedModel(const std::shared_ptr<LlamaGgufModel>& model,
                                           const SpeechLlmMeta& meta, int32_t n_ctx,
                                           int32_t n_batch, int32_t n_threads,
                                           std::string* error) {
  if (!model) {
    if (error) *error = "shared GGUF model is null";
    return false;
  }
  shared_model_ = model;
  return InitContext(meta, n_ctx, n_batch, n_threads, error);
}

void LlamaGgufDecoder::Reset() {
  if (ctx_) {
    llama_memory_clear(llama_get_memory(ctx_), true);
  }
  n_past_ = 0;
  prompt_kv_len_ = -1;
  segment_count_ = 0;
  current_segment_chunk_index_ = 0;
  total_chunks_prefilled_ = 0;
  sys_prompt_len_ = 0;
  segment_start_positions_.clear();
  segment_history_.clear();
  system_prompt_.clear();
  current_segment_audio_.clear();
  last_generated_ids_.clear();
}

std::vector<float> LlamaGgufDecoder::EmbedText(const std::string& text) const {
  if (text.empty() || !shared_model_ || !shared_model_->has_token_embd()) {
    return {};
  }

  const llama_vocab* vocab = shared_model_->vocab();

  std::vector<llama_token> tmp;
  int n = llama_tokenize(vocab, text.c_str(), static_cast<int32_t>(text.size()),
                         nullptr, 0, false, true);
  if (n < 0) {
    tmp.resize(static_cast<size_t>(-n));
    n = llama_tokenize(vocab, text.c_str(), static_cast<int32_t>(text.size()),
                       tmp.data(), static_cast<int32_t>(tmp.size()), false, true);
    if (n > 0) tmp.resize(static_cast<size_t>(n));
  } else if (n > 0) {
    tmp.resize(static_cast<size_t>(n));
    llama_tokenize(vocab, text.c_str(), static_cast<int32_t>(text.size()), tmp.data(),
                   n, false, true);
  }
  if (tmp.empty()) return {};

  std::vector<float> out(tmp.size() * static_cast<size_t>(n_embd_), 0.0f);
  for (size_t i = 0; i < tmp.size(); ++i) {
    const int32_t tok = static_cast<int32_t>(tmp[i]);
    if (tok < 0 || tok >= n_vocab_) continue;
    shared_model_->GetTokenEmbedding(
        tok, out.data() + i * static_cast<size_t>(n_embd_));
  }
  return out;
}

std::vector<float> LlamaGgufDecoder::EmbedTokenId(int32_t token_id) const {
  if (!shared_model_ || token_id < 0 || token_id >= n_vocab_ ||
      !shared_model_->has_token_embd()) {
    return std::vector<float>(static_cast<size_t>(std::max(0, n_embd_)), 0.0f);
  }
  return shared_model_->GetTokenEmbedding(token_id);
}

bool LlamaGgufDecoder::PrefillEmbeddings(const float* embeddings,
                                         int32_t num_frames, bool want_logits) {
  if (!ctx_ || !embeddings || num_frames <= 0) return false;

  int32_t offset = 0;
  const int32_t batch_limit = std::max(1, n_batch_);
  while (offset < num_frames) {
    const int32_t cur = std::min(batch_limit, num_frames - offset);
    const bool reuse_single = (cur == 1 && has_single_token_batch_);
    llama_batch batch = reuse_single ? single_token_batch_
                                     : llama_batch_init(cur, n_embd_, 1);
    batch.n_tokens = cur;
    for (int32_t i = 0; i < cur; ++i) {
      float* dst = batch.embd + static_cast<size_t>(i) * n_embd_;
      std::memcpy(dst, embeddings + static_cast<size_t>(offset + i) * n_embd_,
                  static_cast<size_t>(n_embd_) * sizeof(float));
      batch.pos[i] = static_cast<llama_pos>(n_past_ + i);
      batch.n_seq_id[i] = 1;
      batch.seq_id[i][0] = 0;
      batch.logits[i] = false;
    }
    if (want_logits && offset + cur == num_frames) {
      batch.logits[cur - 1] = true;
    }
    const int rc = llama_decode(ctx_, batch);
    if (!reuse_single) {
      llama_batch_free(batch);
    }
    if (rc != 0) {
      std::fprintf(stderr,
                   "[simulst] llama_decode failed: rc=%d (n_past=%d, cur=%d, n_ctx=%d)\n",
                   rc, n_past_, cur, n_ctx_);
      return false;
    }
    n_past_ += cur;
    offset += cur;
  }
  return true;
}

std::vector<float> LlamaGgufDecoder::SampleLogits() const {
  std::vector<float> logits(static_cast<size_t>(n_vocab_), 0.0f);
  float* src = llama_get_logits_ith(ctx_, -1);
  if (src) {
    std::memcpy(logits.data(), src, static_cast<size_t>(n_vocab_) * sizeof(float));
  }
  return logits;
}

void LlamaGgufDecoder::TruncateKv(int32_t remove_len) {
  if (remove_len <= 0 || n_past_ <= 0 || !ctx_) return;
  const int32_t new_len = std::max(0, n_past_ - remove_len);
  llama_memory_seq_rm(llama_get_memory(ctx_), 0, new_len, n_past_);
  n_past_ = new_len;
}

void LlamaGgufDecoder::EvictCacheKeepRecent(int32_t keep_count) {
  if (!ctx_ || segment_history_.size() <= static_cast<size_t>(keep_count) || keep_count <= 0) {
    return;
  }

  // 1. Keep only the recent segment inputs in history
  const size_t discard_count = segment_history_.size() - keep_count;
  segment_history_.erase(segment_history_.begin(), segment_history_.begin() + discard_count);

  // 2. Clear KV Cache completely
  llama_memory_clear(llama_get_memory(ctx_), true);
  n_past_ = 0;
  prompt_kv_len_ = -1;
  current_segment_chunk_index_ = 0;
  total_chunks_prefilled_ = 0;

  // 3. Re-prefill the system prompt (if any)
  if (!system_prompt_.empty()) {
    std::vector<float> prompt_emb = EmbedText(system_prompt_);
    if (!prompt_emb.empty()) {
      PrefillEmbeddings(prompt_emb.data(), prompt_emb.size() / n_embd_, false);
    }
  }
  sys_prompt_len_ = n_past_;

  // 4. Re-prefill the recent segments sequentially
  segment_start_positions_.clear();
  for (size_t i = 0; i < segment_history_.size(); ++i) {
    segment_start_positions_.push_back(n_past_);
    const auto& seg = segment_history_[i];

    std::vector<float> segment_prefix;
    segment_prefix.insert(segment_prefix.end(), meta_.emb_a.begin(), meta_.emb_a.end());
    segment_prefix.insert(segment_prefix.end(), seg.audio_embeds.begin(), seg.audio_embeds.end());
    segment_prefix.insert(segment_prefix.end(), meta_.emb_a_end.begin(), meta_.emb_a_end.end());

    // Prefill segment prefix (<A> + audio + </A>)
    PrefillEmbeddings(segment_prefix.data(), segment_prefix.size() / n_embd_, false);

    // Prefill generated tokens one by one
    for (int32_t tok_id : seg.generated_ids) {
      std::vector<float> emb = EmbedTokenId(tok_id);
      PrefillEmbeddings(emb.data(), 1, false);
    }
  }

  // 5. Update prompt_kv_len_
  if (!segment_history_.empty()) {
    prompt_kv_len_ = n_past_ - static_cast<int32_t>(segment_history_.back().generated_ids.size());
    if (prompt_kv_len_ < 0) prompt_kv_len_ = 0;
  }
}

int32_t LlamaGgufDecoder::ArgMax(const std::vector<float>& logits) {
  if (logits.empty()) return 0;
  return static_cast<int32_t>(
      std::max_element(logits.begin(), logits.end()) - logits.begin());
}

std::vector<float> LlamaGgufDecoder::Softmax(const std::vector<float>& logits) {
  if (logits.empty()) return {};
  float max_v = *std::max_element(logits.begin(), logits.end());
  std::vector<float> probs(logits.size());
  double sum = 0.0;
  for (size_t i = 0; i < logits.size(); ++i) {
    probs[i] = std::exp(logits[i] - max_v);
    sum += probs[i];
  }
  if (sum > 0.0) {
    for (float& p : probs) p = static_cast<float>(p / sum);
  }
  return probs;
}

bool LlamaGgufDecoder::EndsWithSentencePunct(const std::string& text) {
  size_t end = text.size();
  while (end > 0) {
    const char c = text[end - 1];
    if (c == ' ' || c == '\n' || c == '\r' || c == '\t') {
      --end;
      continue;
    }
    break;
  }
  if (end == 0) return false;
  const char last = text[end - 1];
  if (last == '.' || last == '?' || last == '!') {
    return true;
  }
  if (end >= 3) {
    const std::string_view tail(text.data() + end - 3, 3);
    // Match full 3-byte UTF-8 CJK sentence punctuation: 。(E3 80 82), ？(EF BC 9F), ！(EF BC 81)
    if (tail == "\xE3\x80\x82" || tail == "\xEF\xBC\x9F" || tail == "\xEF\xBC\x81") {
      return true;
    }
  }
  return false;
}

std::string LlamaGgufDecoder::MaybeEvictCache(std::string text) {
  ++segment_count_;
  if (EndsWithSentencePunct(text)) {
    if (!text.empty() && text.back() != ' ') {
      text.push_back(' ');
    }
    Reset();
    return text;
  }
  return text;
}

std::string LlamaGgufDecoder::AutoregressAfterAEnd(
    int32_t max_new_tokens, float repetition_penalty,
    float first_token_eos_threshold, int32_t punct_kv_mode,
    bool apply_first_token_eos_threshold, const StreamPartialFn& on_partial) {
  std::vector<int32_t> generated_ids;
  const llama_vocab* vocab = shared_model_ ? shared_model_->vocab() : nullptr;

  auto emit_partial = [&]() {
    if (!on_partial || generated_ids.empty() || !vocab) return;
    std::vector<llama_token> out_tokens(generated_ids.begin(), generated_ids.end());
    std::vector<char> buf(generated_ids.size() * 8 + 16, 0);
    int n = llama_detokenize(vocab, out_tokens.data(),
                             static_cast<int32_t>(out_tokens.size()), buf.data(),
                             static_cast<int32_t>(buf.size()), true, true);
    if (n < 0) {
      buf.resize(static_cast<size_t>(-n));
      n = llama_detokenize(vocab, out_tokens.data(),
                           static_cast<int32_t>(out_tokens.size()), buf.data(),
                           static_cast<int32_t>(buf.size()), true, true);
    }
    if (n > 0) {
      on_partial(std::string(buf.data(), static_cast<size_t>(n)));
    }
  };

  for (int step = 0; step < max_new_tokens; ++step) {
    std::vector<float> logits = SampleLogits();
    if (logits.empty()) break;

    if (step == 0 && apply_first_token_eos_threshold &&
        first_token_eos_threshold < 1.0f &&
        meta_.token_w_id >= 0 &&
        static_cast<size_t>(meta_.token_w_id) < logits.size()) {
      std::vector<float> probs = Softmax(logits);
      if (static_cast<size_t>(meta_.token_w_id) < probs.size() &&
          probs[static_cast<size_t>(meta_.token_w_id)] > first_token_eos_threshold &&
          ArgMax(logits) == meta_.token_w_id) {
        logits[static_cast<size_t>(meta_.token_w_id)] =
            -std::numeric_limits<float>::infinity();
      }
    }

    if (repetition_penalty != 1.0f && !generated_ids.empty()) {
      for (int32_t tok_id : generated_ids) {
        if (tok_id < 0 || tok_id >= n_vocab_) continue;
        float& v = logits[static_cast<size_t>(tok_id)];
        if (v < 0.0f) v *= repetition_penalty;
        else v /= repetition_penalty;
      }
    }

    const int32_t token_id = ArgMax(logits);
    if (token_id == meta_.token_w_id) {
      if (punct_kv_mode != 0 && !generated_ids.empty() && vocab) {
        std::vector<llama_token> prev = {generated_ids.back()};
        std::vector<char> buf(8, 0);
        int n = llama_detokenize(vocab, prev.data(), 1, buf.data(),
                                 static_cast<int32_t>(buf.size()), false, true);
        if (n < 0) {
          buf.resize(static_cast<size_t>(-n));
          n = llama_detokenize(vocab, prev.data(), 1, buf.data(),
                               static_cast<int32_t>(buf.size()), false, true);
        }
        std::string prev_text(buf.data(), n > 0 ? static_cast<size_t>(n) : 0);
        if (EndsWithSentencePunct(prev_text)) {
          if (punct_kv_mode == 1) {
            TruncateKv(1);
          } else if (punct_kv_mode == 2 && prompt_kv_len_ >= 0 &&
                     n_past_ > prompt_kv_len_) {
            TruncateKv(n_past_ - prompt_kv_len_);
          }
        }
      }
      break;
    }

    generated_ids.push_back(token_id);
    emit_partial();
    const std::vector<float> emb = EmbedTokenId(token_id);
    if (!PrefillEmbeddings(emb.data(), 1, true)) {
      break;
    }
  }

  if (prompt_kv_len_ < 0) {
    prompt_kv_len_ = n_past_ - static_cast<int32_t>(generated_ids.size());
    if (prompt_kv_len_ < 0) prompt_kv_len_ = 0;
  }

  last_generated_ids_ = generated_ids;

  if (generated_ids.empty() || !vocab) return "";

  std::vector<llama_token> out_tokens(generated_ids.begin(), generated_ids.end());
  std::vector<char> buf(generated_ids.size() * 8 + 16, 0);
  int n = llama_detokenize(vocab, out_tokens.data(),
                           static_cast<int32_t>(out_tokens.size()), buf.data(),
                           static_cast<int32_t>(buf.size()), true, true);
  if (n < 0) {
    buf.resize(static_cast<size_t>(-n));
    n = llama_detokenize(vocab, out_tokens.data(),
                         static_cast<int32_t>(out_tokens.size()), buf.data(),
                         static_cast<int32_t>(buf.size()), true, true);
  }
  if (n <= 0) return "";
  return std::string(buf.data(), static_cast<size_t>(n));
}

std::string LlamaGgufDecoder::FeedChunk(
    const std::string& prompt, const float* audio_embeds, int32_t num_frames,
    int32_t max_new_tokens, float repetition_penalty,
    float first_token_eos_threshold, int32_t punct_kv_mode, bool is_new_segment,
    bool is_segment_end, bool eos_penalty_only_last_chunk,
    bool clear_kv_on_sentence_end, const StreamPartialFn& on_partial) {
  const int32_t n_past_at_start = n_past_;
  int32_t prompt_emb_frames = 0;
  int32_t a_token_frames = 0;

  std::vector<float> prefix;
  if (n_past_ == 0) {
    system_prompt_ = prompt;
    if (!prompt.empty()) {
      std::vector<float> prompt_emb = EmbedText(prompt);
      prompt_emb_frames =
          static_cast<int32_t>(prompt_emb.size() / static_cast<size_t>(n_embd_));
      prefix.insert(prefix.end(), prompt_emb.begin(), prompt_emb.end());
    }
    prefix.insert(prefix.end(), meta_.emb_a.begin(), meta_.emb_a.end());
    a_token_frames = 1;

    sys_prompt_len_ = prompt_emb_frames;
    segment_start_positions_.clear();
    segment_start_positions_.push_back(sys_prompt_len_);
  } else if (is_new_segment) {
    prefix.insert(prefix.end(), meta_.emb_a.begin(), meta_.emb_a.end());
    a_token_frames = 1;

    segment_start_positions_.push_back(n_past_at_start);
  }

  const int32_t audio_frames = (audio_embeds && num_frames > 0) ? num_frames : 0;
  if (audio_embeds && num_frames > 0) {
    const size_t audio_elems =
        static_cast<size_t>(num_frames) * static_cast<size_t>(n_embd_);
    std::vector<float> audio_buf(audio_embeds, audio_embeds + audio_elems);
    if (meta_.audio_embed_int8_roundtrip) {
      RoundtripAudioEmbedsInt8(audio_buf.data(), num_frames, n_embd_,
                               meta_.audio_qmax);
    }
    current_segment_audio_.insert(current_segment_audio_.end(), audio_buf.begin(),
                                  audio_buf.end());
    prefix.insert(prefix.end(), audio_buf.begin(), audio_buf.end());
  }

  const int32_t prefill_frames =
      static_cast<int32_t>(prefix.size() / static_cast<size_t>(n_embd_));

  if (is_new_segment) {
    current_segment_chunk_index_ = 0;
  }
  int32_t current_chunk = current_segment_chunk_index_;
  current_segment_chunk_index_++;
  total_chunks_prefilled_++;

  bool prefill_ok = true;
  if (!prefix.empty()) {
    prefill_ok = PrefillEmbeddings(prefix.data(), prefill_frames, false);
  }

  if (prefill_ok && is_segment_end) {
    prefill_ok = PrefillEmbeddings(meta_.emb_a_end.data(), 1, true);
  }

  if (SimulstDebugEnabled()) {
    std::string current_str;
    if (a_token_frames > 0) {
      current_str += "<A>";
    }
    current_str += "[" + std::to_string(audio_frames) + " audio embeds]";
    if (is_segment_end) {
      current_str += "</A>";
    }

    std::fprintf(stderr,
                 "[simulst] decode_input: prompt=\"%s\" segment=%d(chunk=%d, total=%d) current=%s n_past=%d->%d\n",
                 prompt.c_str(), segment_count_, current_chunk, total_chunks_prefilled_,
                 current_str.c_str(), n_past_at_start, n_past_);
  }

  if (!is_segment_end || !prefill_ok) {
    return "";
  }

  const bool apply_penalty = (!eos_penalty_only_last_chunk) || is_segment_end;
  std::string text = AutoregressAfterAEnd(
      max_new_tokens, repetition_penalty, first_token_eos_threshold, punct_kv_mode,
      apply_penalty, on_partial);

  {
    SavedSegmentInputs saved;
    saved.audio_embeds = std::move(current_segment_audio_);
    saved.generated_ids = last_generated_ids_;
    segment_history_.push_back(std::move(saved));
    current_segment_audio_.clear();
  }

  if (clear_kv_on_sentence_end && !text.empty()) {
    text = MaybeEvictCache(std::move(text));
  }
  if (SimulstDebugEnabled()) {
    std::fprintf(stderr, "[simulst] decode_output: text_len=%zu text=\"%s\"\n",
                 text.size(), text.c_str());
  }
  return text;
}

std::string LlamaGgufDecoder::GenerateChunk(
    const std::string& prompt, const float* audio_embeds, int32_t num_frames,
    int32_t max_new_tokens, float repetition_penalty,
    float first_token_eos_threshold, int32_t punct_kv_mode, bool is_first_chunk,
    bool is_last_chunk, bool eos_penalty_only_last_chunk) {
  (void)is_first_chunk;
  return FeedChunk(prompt, audio_embeds, num_frames, max_new_tokens,
                   repetition_penalty, first_token_eos_threshold, punct_kv_mode,
                   true, is_last_chunk, eos_penalty_only_last_chunk, true);
}

}  // namespace simulst
