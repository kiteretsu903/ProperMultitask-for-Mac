#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p "$PWD/.build/ModuleCache"
export CLANG_MODULE_CACHE_PATH="$PWD/.build/ModuleCache"
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/ModuleCache"
source scripts/swift-sdk-options.sh
extra_args=()
while [ "$#" -gt 0 ]; do
    case "$1" in
        --release)
            export PROPERMULTITASK_RELEASE=1
            shift
            ;;
        --filter|--skip)
            extra_args+=("$1")
            if [ "$#" -gt 1 ]; then
                extra_args+=("$2")
                shift 2
            else
                shift
            fi
            ;;
        -*)
            extra_args+=("$1")
            shift
            ;;
        *)
            extra_args+=(--filter "$1")
            shift
            ;;
    esac
done
exec swift test "${taskbar_sdk_options[@]}" "${taskbar_swift_sandbox_options[@]+"${taskbar_swift_sandbox_options[@]}"}" --disable-sandbox --cache-path .build/cache --no-parallel "${extra_args[@]+"${extra_args[@]}"}"
