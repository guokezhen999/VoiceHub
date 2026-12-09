#ifndef VOICEHUB_COMMON_FFI_COMMON_H_
#define VOICEHUB_COMMON_FFI_COMMON_H_

#include <cstring>
#include <exception>
#include <string>

namespace voicehub {
namespace ffi {

// Per-engine thread-local error storage parameterized by a unique tag type so
// dynamically linked engines in the same process never clobber each other's
// last-error string.
template <typename Tag>
inline std::string& LastErrorStorage() {
  static thread_local std::string last_error;
  return last_error;
}

template <typename Tag>
inline void SetLastError(const std::string& msg) {
  LastErrorStorage<Tag>() = msg;
}

template <typename Tag>
inline void ClearLastError() {
  LastErrorStorage<Tag>().clear();
}

template <typename Tag>
inline const char* GetLastError() noexcept {
  try {
    const auto& err = LastErrorStorage<Tag>();
    return err.empty() ? nullptr : err.c_str();
  } catch (...) {
    return nullptr;
  }
}

// Allocate a heap-owned NUL-terminated C string that callers release with
// FreeCString(). When empty_as_null is true, returns nullptr for empty input.
inline const char* AllocCString(const std::string& s,
                                bool empty_as_null = false) {
  if (empty_as_null && s.empty()) return nullptr;
  char* buf = new char[s.size() + 1];
  std::memcpy(buf, s.c_str(), s.size() + 1);
  return buf;
}

inline void FreeCString(const char* str) noexcept {
  try {
    delete[] str;
  } catch (...) {
  }
}

}  // namespace ffi
}  // namespace voicehub

// Bind per-TU SetLastError / ClearLastError / GetLastError helpers for an FFI
// module so exception macros can record errors cleanly without symbol clashes.
#define VOICEHUB_FFI_DECLARE_ENGINE_ERROR_STATE(TagName)                      \
  namespace {                                                                 \
  struct TagName {};                                                          \
  inline void SetLastError(const std::string& msg) {                          \
    ::voicehub::ffi::SetLastError<TagName>(msg);                              \
  }                                                                           \
  inline void ClearLastError() { ::voicehub::ffi::ClearLastError<TagName>(); }\
  inline const char* GetLastError() noexcept {                                \
    return ::voicehub::ffi::GetLastError<TagName>();                          \
  }                                                                           \
  }

// Exception boundary macros for extern "C" FFI entry points.
#define VOICEHUB_FFI_TRY try {

#define VOICEHUB_FFI_CATCH_RETURN(ret)                                        \
  } catch (const std::exception& e) {                                         \
    SetLastError(e.what());                                                   \
    return (ret);                                                             \
  } catch (...) {                                                             \
    SetLastError(std::string("unknown C++ exception in ") + __func__);        \
    return (ret);                                                             \
  }

#define VOICEHUB_FFI_CATCH_VOID()                                             \
  } catch (const std::exception& e) {                                         \
    SetLastError(e.what());                                                   \
  } catch (...) {                                                             \
    SetLastError(std::string("unknown C++ exception in ") + __func__);        \
  }

#endif  // VOICEHUB_COMMON_FFI_COMMON_H_
