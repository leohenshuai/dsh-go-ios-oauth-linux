#pragma once
#include <node.h>
#include <node_api.h>
#include <atomic>
#include <cstdlib>
#include <cstring>
#include <memory>

namespace dsh_ios::command_environment {
// The App owns the read callback. It returns a malloc-owned UTF-8 JSON snapshot
// for this call; neither the Host launch options nor process.env store it.
using Reader = char* (*)();
inline std::atomic<Reader> reader{nullptr};
inline thread_local bool engine_thread = false;
class EngineThread final {
 public:
  EngineThread() { engine_thread = true; }
  ~EngineThread() { engine_thread = false; }
  EngineThread(const EngineThread&) = delete;
  EngineThread& operator=(const EngineThread&) = delete;
};

inline napi_value Read(napi_env env, napi_callback_info) {
  if (!engine_thread) {
    napi_throw_error(env, "ERR_IOS_COMMAND_ENV_SCOPE", "Only the native engine can obtain command variables");
    return nullptr;
  }
  const auto callback = reader.load(std::memory_order_acquire);
  const std::unique_ptr<char, decltype(&std::free)> text(callback ? callback() : nullptr, &std::free);
  constexpr size_t limit = 128 * 1024;
  const size_t bytes = text ? strnlen(text.get(), limit + 1) : 0;
  if (!bytes || bytes > limit) {
    napi_throw_error(env, "ERR_IOS_COMMAND_ENV_UNAVAILABLE", "Command environment variables are unavailable");
    return nullptr;
  }
  napi_value result;
  if (napi_create_string_utf8(env, text.get(), bytes, &result) != napi_ok) return nullptr;
  return result;
}

inline napi_value Initialize(napi_env env, napi_value exports) {
  napi_value read;
  if (napi_create_function(env, "read", NAPI_AUTO_LENGTH, Read, nullptr, &read) != napi_ok ||
      napi_set_named_property(env, exports, "read", read) != napi_ok) return nullptr;
  return exports;
}
inline napi_module module = {NAPI_MODULE_VERSION, node::ModuleFlags::kLinked,
  "runtime/ios/host/command_environment_binding.h", Initialize, "dsh_ios_command_environment", nullptr,
  {nullptr, nullptr, nullptr, nullptr}};
inline void Register() { napi_module_register(&module); }
}  // namespace dsh_ios::command_environment
