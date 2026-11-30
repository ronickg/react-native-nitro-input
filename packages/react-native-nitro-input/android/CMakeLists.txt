cmake_minimum_required(VERSION 3.22.1)
project(NitroInput)

set (PACKAGE_NAME NitroInput)
set (CMAKE_VERBOSE_MAKEFILE ON)
set (CMAKE_CXX_STANDARD 20)

# Define C++ library and add all sources
add_library(${PACKAGE_NAME} SHARED
        src/main/cpp/cpp-adapter.cpp
        src/main/cpp/JReflowEngine.cpp
        src/main/cpp/JAmountFormatter.cpp
        src/main/cpp/JMaskEngine.cpp
        src/main/cpp/JOutlineGeometry.cpp
        src/main/cpp/JNitroInputWorklets.cpp
        src/main/cpp/JRollingEngine.cpp
        ../cpp/ReflowEngine.cpp
        ../cpp/AmountFormatter.cpp
        ../cpp/MaskEngine.cpp
        ../cpp/OutlineGeometry.cpp
        ../cpp/RollingEngine.cpp
        ../cpp/worklets/NitroInputWorkletsBridge.cpp
        ../cpp/worklets/HybridNitroInputWorklets.cpp
        ../cpp/numberformat/NumberFormatCore.cpp
        ../cpp/numberformat/FormatFigure.cpp
        ../cpp/numberformat/NumberFormatProbe.cpp
        ../cpp/numberformat/HybridNitroNumberFormat.cpp
)

# Add Nitrogen specs :)
include(${CMAKE_SOURCE_DIR}/../nitrogen/generated/android/NitroInput+autolinking.cmake)

# Set up local includes
include_directories(
        "src/main/cpp"
        "../cpp"
        "../cpp/worklets"
        "../cpp/numberformat"
)

# Worklets are optional: with react-native-worklets installed the views can
# run `transform` / `onChangeText` worklets synchronously on the UI thread.
#
# Headers only, deliberately NOT linked: the bridge uses worklets' header-inline
# API and imports no symbol from libworklets.so (NDK links with --no-undefined,
# so if that ever changes the build fails here instead of misbehaving). The one
# exception is worklets::JSLogger::handleJSError, which worklets 0.14+ reaches
# from every runSync in debug builds: WorkletsJSLoggerShim.cpp defines it, hidden,
# and forwards to the copy in the already-loaded libworklets.so at run time.
# Linking would add a DT_NEEDED on libworklets.so, and since NitroInput is a
# Nitro package (loaded at app start, ahead of most libraries) it would become
# the first library to load libworklets.so. On Android that changes which copy
# of worklets' weak RTTI (e.g. worklets::AsyncQueue) each library binds to, and
# react-native-vision-camera-worklets' frame-processor queue then fails worklets'
# dynamic_cast: null queue, SIGSEGV in WorkletRuntime::scheduleImpl.
find_package(react-native-worklets CONFIG QUIET)
if(react-native-worklets_FOUND)
  target_compile_definitions(${PACKAGE_NAME} PRIVATE NITRO_INPUT_WORKLETS=1)
  # Hidden: NitroInput's own calls bind to it, and it is never exported, so no
  # other library (libworklets.so included) can bind to this copy instead.
  target_sources(${PACKAGE_NAME} PRIVATE src/main/cpp/WorkletsJSLoggerShim.cpp)
  set_source_files_properties(src/main/cpp/WorkletsJSLoggerShim.cpp
    PROPERTIES COMPILE_OPTIONS "-fvisibility=hidden")
  target_include_directories(${PACKAGE_NAME} PRIVATE
    $<TARGET_PROPERTY:react-native-worklets::worklets,INTERFACE_INCLUDE_DIRECTORIES>)
  target_compile_definitions(${PACKAGE_NAME} PRIVATE
    $<TARGET_PROPERTY:react-native-worklets::worklets,INTERFACE_COMPILE_DEFINITIONS>)
  message(STATUS "NitroInput: react-native-worklets found, worklet support enabled")
else()
  message(STATUS "NitroInput: react-native-worklets not found, worklet support disabled")
endif()

find_library(LOG_LIB log)

# Link all libraries together
target_link_libraries(
        ${PACKAGE_NAME}
        ${LOG_LIB}
        android                                   # <-- Android core
)
