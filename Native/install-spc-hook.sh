#!/bin/sh
set -eu
destination="${1:?Pass the upstream gme source directory}"
src="$(cd "$(dirname "$0")" && pwd)"
grep -q 'SPC_DSP_WRITE_HOOK' "$destination/Spc_Cpu.cpp"
cp "$src"/StudioSpc.h "$src"/StudioSpc.cpp "$src"/StudioSpcHook.h "$destination/"
if ! grep -q 'StudioSpc.cpp' "$destination/CMakeLists.txt"; then
    cat >> "$destination/CMakeLists.txt" <<'CMAKE'

# VGM Studio captures DSP writes only while explicitly tracing a separate SPC instance.
target_sources(gme_static PRIVATE StudioSpc.cpp)
set_property(SOURCE Spc_Cpu.cpp APPEND PROPERTY COMPILE_OPTIONS -include "${CMAKE_CURRENT_SOURCE_DIR}/StudioSpcHook.h")
CMAKE
fi
