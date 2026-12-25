#!/bin/sh
# Rebuilds the checked-in SPIR-V (needs glslc from shaderc).
cd "$(dirname "$0")" || exit 1
for f in ui.vert ui.frag; do glslc -O --target-env=vulkan1.3 "$f" -o "$f.spv" || exit 1; done
