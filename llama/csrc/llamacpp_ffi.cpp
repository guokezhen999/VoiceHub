#include "llamacpp_ffi.h"
#include "llamacpp_config.h"
#include "llamacpp_translator.h"
#include "llamacpp_asr.h"

#include <cstring>
#include <exception>
#include <memory>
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

// ---------------------------------------------------------------------------
// Thread-local error state
// ---------------------------------------------------------------------------

static thread_local std::string g_last_error;

static void set_error(const std::string& err) {
    g_last_error = err;
}

// ---------------------------------------------------------------------------
// Helper: copy string to heap (caller must free with llamacpp_free_string)
// ---------------------------------------------------------------------------

static const char* str_to_heap(const std::string& s) {
    if (s.empty()) return nullptr;
    char* buf = new char[s.size() + 1];
    std::memcpy(buf, s.c_str(), s.size() + 1);
    return buf;
}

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
    try {
        g_last_error.clear();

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
            set_error(h->translator.LastError());
            return nullptr;
        }

        h->ready = true;
        return h.release();
    } catch (const std::exception& e) {
        set_error(e.what());
        return nullptr;
    } catch (...) {
        set_error("unknown C++ exception in llamacpp_create_translator");
        return nullptr;
    }
}

const char* llamacpp_translate(LlamaTranslatorHandle* handle, const char* source_text) {
    try {
        g_last_error.clear();

        if (!handle || !handle->ready) {
            set_error("Translator not initialized");
            return nullptr;
        }

        std::string result = handle->translator.Translate(source_text ? source_text : "");
        if (result.empty() && !handle->translator.LastError().empty()) {
            set_error(handle->translator.LastError());
            return nullptr;
        }

        return str_to_heap(result);
    } catch (const std::exception& e) {
        set_error(e.what());
        return nullptr;
    } catch (...) {
        set_error("unknown C++ exception in llamacpp_translate");
        return nullptr;
    }
}

const char* llamacpp_translate_streaming(
    LlamaTranslatorHandle* handle,
    const char* source_text,
    llamacpp_token_callback on_token,
    void* user_data)
{
    try {
        g_last_error.clear();

        if (!handle || !handle->ready) {
            set_error("Translator not initialized");
            return nullptr;
        }

        // Wrap C callback in a C++ std::function.
        LlamaTranslator::TokenCallback cpp_callback = nullptr;
        if (on_token) {
            cpp_callback = [on_token, user_data](const std::string& partial) {
                on_token(partial.c_str(), user_data);
            };
        }

        std::string result = handle->translator.TranslateStreaming(
            source_text ? source_text : "", cpp_callback);
        if (result.empty() && !handle->translator.LastError().empty()) {
            set_error(handle->translator.LastError());
            return nullptr;
        }

        return str_to_heap(result);
    } catch (const std::exception& e) {
        set_error(e.what());
        return nullptr;
    } catch (...) {
        set_error("unknown C++ exception in llamacpp_translate_streaming");
        return nullptr;
    }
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
    try {
        if (handle) {
            handle->config.enable_thinking = (enable_thinking != 0);
            handle->translator.SetEnableThinking(enable_thinking != 0);
        }
    } catch (const std::exception& e) {
        set_error(e.what());
    } catch (...) {
        set_error("unknown C++ exception in llamacpp_set_enable_thinking");
    }
}

void llamacpp_set_languages(
    LlamaTranslatorHandle* handle,
    const char* source_lang,
    const char* target_lang) {
    try {
        if (!handle) return;
        handle->config.source_lang = source_lang ? source_lang : "";
        handle->config.target_lang = target_lang ? target_lang : "";
        handle->translator.SetLanguages(handle->config.source_lang, handle->config.target_lang);
    } catch (const std::exception& e) {
        set_error(e.what());
    } catch (...) {
        set_error("unknown C++ exception in llamacpp_set_languages");
    }
}

void llamacpp_free_string(const char* str) {
    try {
        delete[] str;
    } catch (...) {}
}

const char* llamacpp_last_error() {
    try {
        return g_last_error.empty() ? nullptr : g_last_error.c_str();
    } catch (...) {
        return nullptr;
    }
}

LlamaAsrHandle* llamacpp_create_asr(
    const char* model_path,
    const char* mmproj_path,
    int32_t n_ctx,
    int32_t n_threads,
    int32_t n_gpu_layers,
    int32_t max_tokens) {
    try {
        g_last_error.clear();
        auto handle = std::make_unique<LlamaAsrHandle>();
        LlamaAsrConfig config;
        config.model_path = model_path ? model_path : "";
        config.mmproj_path = mmproj_path ? mmproj_path : "";
        config.n_ctx = n_ctx > 0 ? n_ctx : 2048;
        config.n_threads = n_threads > 0 ? n_threads : 4;
        config.n_gpu_layers = n_gpu_layers;
        config.max_tokens = max_tokens > 0 ? max_tokens : 256;
        if (!handle->asr.Init(config)) {
            set_error(handle->asr.LastError());
            return nullptr;
        }
        handle->ready = true;
        return handle.release();
    } catch (const std::exception& e) {
        set_error(e.what());
        return nullptr;
    } catch (...) {
        set_error("unknown C++ exception in llamacpp_create_asr");
        return nullptr;
    }
}

const char* llamacpp_asr_transcribe_pcm(
    LlamaAsrHandle* handle,
    const float* samples,
    int32_t n_samples,
    int32_t sample_rate) {
    try {
        g_last_error.clear();
        if (!handle || !handle->ready) {
            set_error("ASR not initialized");
            return nullptr;
        }
        std::string result = handle->asr.TranscribePcm(
            samples, n_samples > 0 ? static_cast<size_t>(n_samples) : 0,
            sample_rate);
        if (result.empty()) {
            set_error(handle->asr.LastError());
            return nullptr;
        }
        return str_to_heap(result);
    } catch (const std::exception& e) {
        set_error(e.what());
        return nullptr;
    } catch (...) {
        set_error("unknown C++ exception in llamacpp_asr_transcribe_pcm");
        return nullptr;
    }
}

const char* llamacpp_asr_transcribe_file(
    LlamaAsrHandle* handle,
    const char* audio_path) {
    try {
        g_last_error.clear();
        if (!handle || !handle->ready) {
            set_error("ASR not initialized");
            return nullptr;
        }
        std::string result = handle->asr.TranscribeFile(audio_path ? audio_path : "");
        if (result.empty()) {
            set_error(handle->asr.LastError());
            return nullptr;
        }
        return str_to_heap(result);
    } catch (const std::exception& e) {
        set_error(e.what());
        return nullptr;
    } catch (...) {
        set_error("unknown C++ exception in llamacpp_asr_transcribe_file");
        return nullptr;
    }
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
