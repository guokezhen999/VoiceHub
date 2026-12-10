#include "llamacpp_ffi.h"
#include "ffi_common.h"
#include "llamacpp_config.h"
#include "llamacpp_translator.h"
#include "llamacpp_asr.h"

#include <atomic>
#include <memory>
#include <new>
#include <string>

// ---------------------------------------------------------------------------
// Handle definition
// ---------------------------------------------------------------------------

struct LlamaTranslatorHandle {
    LlamaTranslator translator;
    LlamaConfig config;
    bool ready = false;
};

struct LlamaAsrHandle {
    LlamaAsr asr;
    bool ready = false;
};

struct LlamaCancelToken {
    std::atomic<bool> requested{false};
};

// ---------------------------------------------------------------------------
// Thread-local error state & heap string helper
// ---------------------------------------------------------------------------

VOICEHUB_FFI_DECLARE_ENGINE_ERROR_STATE(LlamaFfiTag)

// ---------------------------------------------------------------------------
// C API implementation
// ---------------------------------------------------------------------------

LlamaTranslatorHandle* llamacpp_create_translator(
    const char* model_path,
    const char* source_lang,
    const char* target_lang,
    int32_t n_ctx,
    int32_t n_threads,
    int32_t n_gpu_layers,
    int32_t max_tokens,
    int32_t chat_mode,
    const char* system_prompt)
{
    VOICEHUB_FFI_TRY
        ClearLastError();

        auto h = std::make_unique<LlamaTranslatorHandle>();

        // Defaults
        if (n_ctx     <= 0) n_ctx     = 2048;
        if (n_threads <= 0) n_threads = 4;
        if (max_tokens <= 0) max_tokens = 512;

        h->config.model_path    = model_path ? model_path : "";
        h->config.source_lang   = source_lang ? source_lang : "";
        h->config.target_lang   = target_lang ? target_lang : "";
        h->config.n_ctx         = n_ctx;
        h->config.n_threads     = n_threads;
        h->config.n_gpu_layers  = n_gpu_layers;
        h->config.max_tokens    = max_tokens;
        h->config.chat_mode     = (chat_mode != 0);
        h->config.enable_thinking = (chat_mode == 1);
        h->config.system_prompt = system_prompt ? system_prompt : "";

        if (!h->translator.Init(h->config)) {
            SetLastError(h->translator.LastError());
            return nullptr;
        }

        h->ready = true;
        return h.release();
    VOICEHUB_FFI_CATCH_RETURN(nullptr)
}

const char* llamacpp_translate(LlamaTranslatorHandle* handle, const char* source_text) {
    VOICEHUB_FFI_TRY
        ClearLastError();

        if (!handle || !handle->ready) {
            SetLastError("Translator not initialized");
            return nullptr;
        }

        std::string result = handle->translator.Translate(source_text ? source_text : "");
        if (result.empty() && !handle->translator.LastError().empty()) {
            SetLastError(handle->translator.LastError());
            return nullptr;
        }

        return voicehub::ffi::AllocCString(result, /*empty_as_null=*/true);
    VOICEHUB_FFI_CATCH_RETURN(nullptr)
}

const char* llamacpp_translate_streaming(
    LlamaTranslatorHandle* handle,
    const char* source_text,
    llamacpp_token_callback on_token,
    void* user_data)
{
    return llamacpp_chat_streaming_cancellable(handle, source_text, on_token,
                                                user_data, nullptr);
}

LlamaCancelToken* llamacpp_create_cancel_token(void) {
    return new (std::nothrow) LlamaCancelToken;
}

void llamacpp_request_cancel(LlamaCancelToken* token) {
    if (token) token->requested.store(true, std::memory_order_relaxed);
}

void llamacpp_destroy_cancel_token(LlamaCancelToken* token) {
    delete token;
}

const char* llamacpp_chat_streaming_cancellable(
    LlamaTranslatorHandle* handle,
    const char* source_text,
    llamacpp_token_callback on_token,
    void* user_data,
    const LlamaCancelToken* token)
{
    VOICEHUB_FFI_TRY
        ClearLastError();

        if (!handle || !handle->ready) {
            SetLastError("Translator not initialized");
            return nullptr;
        }

        // Wrap C callback in a C++ std::function.
        LlamaTranslator::TokenCallback cpp_callback = nullptr;
        if (on_token) {
            cpp_callback = [on_token, user_data](const std::string& partial) {
                on_token(partial.c_str(), user_data);
            };
        }

        if (token && !handle->config.chat_mode) {
            SetLastError("Cancellable requests require chat mode");
            return nullptr;
        }
        LlamaTranslator::CancelCheck cancelled;
        if (token) {
            cancelled = [token] {
                return token->requested.load(std::memory_order_relaxed);
            };
        }
        std::string result = handle->translator.TranslateStreaming(
            source_text ? source_text : "", cpp_callback, cancelled);
        if (result.empty() && !handle->translator.LastError().empty()) {
            SetLastError(handle->translator.LastError());
            return nullptr;
        }

        return voicehub::ffi::AllocCString(result, /*empty_as_null=*/true);
    VOICEHUB_FFI_CATCH_RETURN(nullptr)
}

int32_t llamacpp_is_ready(const LlamaTranslatorHandle* handle) {
    try {
        return (handle && handle->ready) ? 1 : 0;
    } catch (...) {
        return 0;
    }
}

void llamacpp_destroy_translator(LlamaTranslatorHandle* handle) {
    try {
        delete handle;
    } catch (...) {}
}

void llamacpp_set_enable_thinking(LlamaTranslatorHandle* handle, int32_t enable_thinking) {
    VOICEHUB_FFI_TRY
        if (handle) {
            handle->config.enable_thinking = (enable_thinking != 0);
            handle->translator.SetEnableThinking(enable_thinking != 0);
        }
    VOICEHUB_FFI_CATCH_VOID()
}

void llamacpp_set_languages(
    LlamaTranslatorHandle* handle,
    const char* source_lang,
    const char* target_lang) {
    VOICEHUB_FFI_TRY
        if (!handle) return;
        handle->config.source_lang = source_lang ? source_lang : "";
        handle->config.target_lang = target_lang ? target_lang : "";
        handle->translator.SetLanguages(handle->config.source_lang, handle->config.target_lang);
    VOICEHUB_FFI_CATCH_VOID()
}

void llamacpp_free_string(const char* str) {
    voicehub::ffi::FreeCString(str);
}

const char* llamacpp_last_error() {
    return GetLastError();
}

LlamaAsrHandle* llamacpp_create_asr(
    const char* model_path,
    const char* mmproj_path,
    int32_t n_ctx,
    int32_t n_threads,
    int32_t n_gpu_layers,
    int32_t max_tokens) {
    VOICEHUB_FFI_TRY
        ClearLastError();
        auto handle = std::make_unique<LlamaAsrHandle>();
        LlamaAsrConfig config;
        config.model_path = model_path ? model_path : "";
        config.mmproj_path = mmproj_path ? mmproj_path : "";
        config.n_ctx = n_ctx > 0 ? n_ctx : 2048;
        config.n_threads = n_threads > 0 ? n_threads : 4;
        config.n_gpu_layers = n_gpu_layers;
        config.max_tokens = max_tokens > 0 ? max_tokens : 256;
        if (!handle->asr.Init(config)) {
            SetLastError(handle->asr.LastError());
            return nullptr;
        }
        handle->ready = true;
        return handle.release();
    VOICEHUB_FFI_CATCH_RETURN(nullptr)
}

const char* llamacpp_asr_transcribe_pcm(
    LlamaAsrHandle* handle,
    const float* samples,
    int32_t n_samples,
    int32_t sample_rate) {
    VOICEHUB_FFI_TRY
        ClearLastError();
        if (!handle || !handle->ready) {
            SetLastError("ASR not initialized");
            return nullptr;
        }
        std::string result = handle->asr.TranscribePcm(
            samples, n_samples > 0 ? static_cast<size_t>(n_samples) : 0,
            sample_rate);
        if (result.empty()) {
            SetLastError(handle->asr.LastError());
            return nullptr;
        }
        return voicehub::ffi::AllocCString(result, /*empty_as_null=*/true);
    VOICEHUB_FFI_CATCH_RETURN(nullptr)
}

const char* llamacpp_asr_transcribe_file(
    LlamaAsrHandle* handle,
    const char* audio_path) {
    VOICEHUB_FFI_TRY
        ClearLastError();
        if (!handle || !handle->ready) {
            SetLastError("ASR not initialized");
            return nullptr;
        }
        std::string result = handle->asr.TranscribeFile(audio_path ? audio_path : "");
        if (result.empty()) {
            SetLastError(handle->asr.LastError());
            return nullptr;
        }
        return voicehub::ffi::AllocCString(result, /*empty_as_null=*/true);
    VOICEHUB_FFI_CATCH_RETURN(nullptr)
}

int32_t llamacpp_asr_is_ready(const LlamaAsrHandle* handle) {
    try {
        return (handle && handle->ready) ? 1 : 0;
    } catch (...) {
        return 0;
    }
}

void llamacpp_destroy_asr(LlamaAsrHandle* handle) {
    try {
        delete handle;
    } catch (...) {}
}
