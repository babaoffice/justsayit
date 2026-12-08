# Windows CI: every CMake-built C/C++ library (llama.cpp, whisper.cpp) links the static MSVC runtime (/MT),
# like sherpa-onnx's prebuilt static libraries and Rust's +crt-static. llama.cpp's CMake has policy CMP0091 on,
# so the /MT flags the cmake crate adds for LLAMA_STATIC_CRT are ignored and it falls back to /MD (run 48024883395:
# LNK2038 RuntimeLibrary mismatch). This variable is what CMake actually honours.
set(CMAKE_MSVC_RUNTIME_LIBRARY "MultiThreaded$<$<CONFIG:Debug>:Debug>" CACHE STRING "" FORCE)
