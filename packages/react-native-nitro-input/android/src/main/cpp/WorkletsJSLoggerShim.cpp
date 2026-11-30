//
//  WorkletsJSLoggerShim.cpp
//  NitroInput
//
//  Lets the worklets bridge link in debug builds without linking libworklets.so.
//
//  From react-native-worklets 0.14, every `WorkletRuntime::runSync` instantiates
//  a microtask checkpoint that, in debug builds (no NDEBUG), catches a
//  `jsi::JSError` from `drainMicrotasks()` and hands it to
//  `worklets::JSLogger::handleJSError`. That function is defined out of line in
//  libworklets.so, which NitroInput deliberately does not link (see
//  android/CMakeLists.txt), so the link fails with an undefined symbol. Release
//  builds never reference it. Worklets 0.13 and earlier only referenced it on
//  paths the bridge does not instantiate.
//
//  This file gives NitroInput its own definition, compiled with hidden
//  visibility (see CMakeLists.txt): the bridge's call binds to it at link time,
//  it is not exported, so no other library can bind to it, and it adds no
//  DT_NEEDED and no RTTI (JSLogger has no virtual members). At run time it
//  forwards to the real implementation in the libworklets.so the process has
//  already loaded (the bridge only ever runs on a runtime that library created),
//  so a worklet error still reaches LogBox exactly as it would from worklets
//  itself. If the symbol cannot be found (a libworklets.so built without it,
//  e.g. a release build of worklets under a debug NitroInput), it logs the
//  error instead.
//
//  Compiled only when react-native-worklets is installed, and only in builds
//  without NDEBUG: that is when the header declares the function and when the
//  bridge can reference it.
//

#if NITRO_INPUT_WORKLETS && !defined(NDEBUG)

#include <worklets/Tools/JSLogger.h>

#include <android/log.h>
#include <dlfcn.h>

#include <memory>
#include <optional>
#include <string>
#include <type_traits>

namespace {

using HandleJSError = void (*)(const std::shared_ptr<worklets::JSScheduler>&, facebook::jsi::Runtime&,
                               const std::string&, facebook::jsi::JSError&, const std::optional<std::string>&);

// If worklets ever changes the signature, fail the build here rather than call
// through a pointer of the wrong type (the definition below would not compile
// either, but this names the reason).
static_assert(std::is_same_v<decltype(&worklets::JSLogger::handleJSError), HandleJSError>,
              "worklets::JSLogger::handleJSError changed: update WorkletsJSLoggerShim.cpp");

// The mangled name of the declaration this file defines, so the lookup below
// resolves the very function the bridge was compiled to call. Itanium mangling
// of `worklets::JSLogger::handleJSError` against the NDK's libc++ (std::__ndk1).
constexpr auto kSymbol = "_ZN8worklets8JSLogger13handleJSErrorERKNSt6__ndk110shared_ptrINS_11JSSchedulerEEERN8facebook3jsi"
                         "7RuntimeERKNS1_12basic_stringIcNS1_11char_traitsIcEENS1_9allocatorIcEEEERNS8_7JSErrorERKNS1_"
                         "8optionalISG_EE";

HandleJSError resolve() {
  // RTLD_NOLOAD: never load libworklets.so from here, only find the copy the
  // process already has. Loading it first is exactly what CMakeLists.txt avoids.
  if (void* handle = dlopen("libworklets.so", RTLD_NOW | RTLD_NOLOAD)) {
    void* symbol = dlsym(handle, kSymbol);
    dlclose(handle); // Drops the reference NOLOAD took; the library stays loaded.
    if (symbol) return reinterpret_cast<HandleJSError>(symbol);
  }
  return nullptr;
}

} // namespace

namespace worklets {

void JSLogger::handleJSError(const std::shared_ptr<JSScheduler>& jsScheduler, facebook::jsi::Runtime& workletRuntime,
                             const std::string& runtimeName, facebook::jsi::JSError& error,
                             const std::optional<std::string>& scheduleStack) {
  static const HandleJSError real = resolve();
  if (real) {
    real(jsScheduler, workletRuntime, runtimeName, error, scheduleStack);
    return;
  }
  __android_log_print(ANDROID_LOG_ERROR, "NitroInput", "[%s] worklet error: %s\n%s", runtimeName.c_str(),
                      error.getMessage().c_str(), error.getStack().c_str());
}

} // namespace worklets

#endif // NITRO_INPUT_WORKLETS && !defined(NDEBUG)
