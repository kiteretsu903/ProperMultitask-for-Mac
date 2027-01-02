#!/bin/bash
# Source from build/test scripts. Swift Build may otherwise stamp the deployment
# target as the SDK version, selecting compatibility UI despite a modern SDK.
taskbar_sdk_path="$(xcrun --sdk macosx --show-sdk-path)"
taskbar_sdk_version="$(xcrun --sdk macosx --show-sdk-version)"
taskbar_sdk_options=(--sdk "$taskbar_sdk_path" -Xlinker -platform_version -Xlinker macos -Xlinker 14.0 -Xlinker "$taskbar_sdk_version")
if [ "${PROPERMULTITASK_EXPERIMENTAL_DIAGNOSTICS:-0}" = "1" ]; then
    taskbar_sdk_options+=(-Xswiftc -DEXPERIMENTAL_DIAGNOSTICS)
fi
taskbar_scratch="$PWD/.build"
if [ "${PROPERMULTITASK_SANDBOXED:-0}" = "1" ]; then
    taskbar_scratch="$PWD/.build/native-scratch"
    mkdir -p "$PWD/.build/tmp" "$PWD/.build/ModuleCache"
    export TMPDIR="$PWD/.build/tmp"
    export CLANG_MODULE_CACHE_PATH="$PWD/.build/ModuleCache"
    export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/ModuleCache"
    taskbar_swift_sandbox_options=(--build-system native --disable-sandbox --scratch-path "$taskbar_scratch" --cache-path "$PWD/.build/cache" --config-path "$PWD/.build/config" --security-path "$PWD/.build/security")
else
    taskbar_swift_sandbox_options=()
fi
