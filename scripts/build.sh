#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export CLANG_MODULE_CACHE_PATH="$PWD/.build/ModuleCache"
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/ModuleCache"
python3 scripts/repo_lint.py
taskbar_build_configuration="${PROPERMULTITASK_BUILD_CONFIGURATION:-release}"
case "$taskbar_build_configuration" in
    debug|release) ;;
    *) echo "PROPERMULTITASK_BUILD_CONFIGURATION must be debug or release" >&2; exit 1 ;;
esac
source scripts/swift-sdk-options.sh
swift build "${taskbar_sdk_options[@]}" "${taskbar_swift_sandbox_options[@]+"${taskbar_swift_sandbox_options[@]}"}" --disable-sandbox --cache-path .build/cache -c "$taskbar_build_configuration" -Xlinker -rpath -Xlinker @executable_path/../Frameworks
build_dir="$(swift build "${taskbar_sdk_options[@]}" "${taskbar_swift_sandbox_options[@]+"${taskbar_swift_sandbox_options[@]}"}" --disable-sandbox -c "$taskbar_build_configuration" --show-bin-path)"
mkdir -p 'dist/ProperMultitask.app/Contents/MacOS' 'dist/ProperMultitask.app/Contents/Helpers'
cp "$build_dir/TaskbarTrash" 'dist/ProperMultitask.app/Contents/Helpers/TaskbarTrash.new'
mv 'dist/ProperMultitask.app/Contents/Helpers/TaskbarTrash.new' 'dist/ProperMultitask.app/Contents/Helpers/TaskbarTrash'
cp "$build_dir/ProperMultitask" 'dist/ProperMultitask.app/Contents/MacOS/ProperMultitask.new'
mv 'dist/ProperMultitask.app/Contents/MacOS/ProperMultitask.new' 'dist/ProperMultitask.app/Contents/MacOS/ProperMultitask'
python3 scripts/bundle.py --sign ${PROPERMULTITASK_SIGN_IDENTITY:+"$PROPERMULTITASK_SIGN_IDENTITY"} "$taskbar_scratch/artifacts/sparkle/Sparkle"
python3 scripts/bundle.py --verify-metadata 'dist/ProperMultitask.app/Contents/MacOS/ProperMultitask' 'dist/ProperMultitask.app/Contents/Helpers/TaskbarTrash'
