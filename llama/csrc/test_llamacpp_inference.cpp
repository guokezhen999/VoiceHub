// test_llamacpp_inference.cpp — E2E inference test for llama.cpp NMT C++ library.
//
// Build (from VoiceHub root):
//   cd llama/csrc && mkdir -p build && cd build
//   cmake .. && make -j$(sysctl -n hw.logicalcpu)
//
// Run:
//   ./llama/csrc/build/test_llamacpp_inference \
//     model/llm/qwen3-0.6B/qwen3-0.6b-instruct-q4_k_m.gguf \
//     "你好，今天天气怎么样？"

#include <cstdio>
#include <cstdlib>
#include <memory>
#include <string>
#include <thread>

#include "llamacpp_translator.h"
#include "llamacpp_config.h"
#include "llamacpp_ffi.h"

int TestChatCancellation(const char* model_path, int gpu_layers) {
    using Translator = std::unique_ptr<LlamaTranslatorHandle, decltype(&llamacpp_destroy_translator)>;
    using Token = std::unique_ptr<LlamaCancelToken, decltype(&llamacpp_destroy_cancel_token)>;
    using Result = std::unique_ptr<const char, decltype(&llamacpp_free_string)>;
    Translator translator(llamacpp_create_translator(model_path, "", "", 2048,
                          4, gpu_layers, 128, 2, "You are a helpful assistant."),
                          llamacpp_destroy_translator);
    if (!translator) {
        fprintf(stderr, "Failed to load model: %s\n", llamacpp_last_error());
        return 1;
    }

    const char* prompt = R"([{"role":"user","content":"Write a detailed story about a fox."}])";
    for (const bool cancel_before_start : {true, false}) {
        Token token(llamacpp_create_cancel_token(), llamacpp_destroy_cancel_token);
        if (!token) return 1;
        struct Request {
            LlamaCancelToken* token;
            int callbacks;
        } request{token.get(), 0};
        if (cancel_before_start) llamacpp_request_cancel(token.get());
        Result cancelled(llamacpp_chat_streaming_cancellable(
            translator.get(), prompt,
            [](const char*, void* state) {
                auto* request = static_cast<Request*>(state);
                ++request->callbacks;
                std::thread(llamacpp_request_cancel, request->token).join();
            }, &request, token.get()), llamacpp_free_string);
        if (!cancelled || std::string(cancelled.get()) != R"({"cancelled":true})" ||
            request.callbacks != (cancel_before_start ? 0 : 1)) {
            fprintf(stderr, "Chat failed to stop at the cancellation boundary.\n");
            return 1;
        }
    }

    Token token(llamacpp_create_cancel_token(), llamacpp_destroy_cancel_token);
    const char* next_prompt = R"([{"role":"user","content":"Say hello in one sentence."}])";
    Result next(llamacpp_chat_streaming_cancellable(translator.get(), next_prompt,
                nullptr, nullptr, token.get()), llamacpp_free_string);
    if (!token || !next || std::string(next.get()).find("\"text\":\"\"") != std::string::npos ||
        std::string(next.get()).find("\"text\":") == std::string::npos) {
        fprintf(stderr, "A new chat request did not produce a reply after cancellation.\n");
        return 1;
    }
    fprintf(stderr, "Chat cancellation and model reuse passed.\n");
    return 0;
}

int main(int argc, char* argv[]) {
    if (argc < 3) {
        fprintf(stderr, "Usage: %s <model.gguf> <source_text|--cancel-chat> [n_gpu_layers] [n_batch]\n", argv[0]);
        fprintf(stderr, "  n_gpu_layers: GPU offload layers, -1=all (default: -1)\n");
        fprintf(stderr, "  n_batch:      prompt batch size (default: 512)\n");
        return 1;
    }

    const char* model_path  = argv[1];
    const char* source_text = argv[2];
    int n_gpu_layers = argc > 3 ? atoi(argv[3]) : -1;
    int n_batch      = argc > 4 ? atoi(argv[4]) : 512;
    if (std::string(source_text) == "--cancel-chat") {
        return TestChatCancellation(model_path, n_gpu_layers);
    }

    fprintf(stderr, "=== llama.cpp NMT C++ inference test ===\n");
    fprintf(stderr, "Model:        %s\n", model_path);
    fprintf(stderr, "Source:       %s\n", source_text);
    fprintf(stderr, "n_batch:      %d\n", n_batch);
    fprintf(stderr, "n_gpu_layers: %d\n\n", n_gpu_layers);

    // ---- Build config ----
    LlamaConfig config;
    config.model_path   = model_path;
    config.source_lang  = "Chinese";
    config.target_lang  = "English";
    config.n_ctx        = 2048;
    config.n_threads    = 4;
    config.n_gpu_layers = n_gpu_layers;
    config.max_tokens   = 256;
    config.n_batch      = n_batch;
    config.temperature  = 0.0f;
    if (source_text[0] == '[') {
        config.chat_mode = true;
        config.system_prompt = "You are a helpful assistant.";
    } else {
        config.enable_thinking = false;
    }

    // ---- Init translator ----
    fprintf(stderr, "[1/3] Loading model and creating context...\n");
    LlamaTranslator translator;
    if (!translator.Init(config)) {
        fprintf(stderr, "FAILED to init: %s\n", translator.LastError().c_str());
        return 1;
    }
    fprintf(stderr, "      Model loaded OK.\n\n");

    // ---- Translate ----
    fprintf(stderr, "[2/3] Translating (non-streaming)...\n");
    std::string result = translator.Translate(source_text);
    if (result.empty()) {
        fprintf(stderr, "FAILED to translate: %s\n", translator.LastError().c_str());
        return 1;
    }
    fprintf(stderr, "      Result: %s\n\n", result.c_str());

    // ---- Translate streaming ----
    fprintf(stderr, "[3/3] Translating (streaming)...\n");
    int token_count = 0;
    std::string result2 = translator.TranslateStreaming(
        source_text,
        [&token_count](const std::string& partial) {
            token_count++;
            fprintf(stderr, "  token %3d: %s\n", token_count, partial.c_str());
        });

    if (result2.empty()) {
        fprintf(stderr, "FAILED to translate streaming: %s\n", translator.LastError().c_str());
        return 1;
    }
    fprintf(stderr, "\n      Final: %s\n", result2.c_str());

    fprintf(stderr, "\n=== TEST PASSED ===\n");
    return 0;
}
