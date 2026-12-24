#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export CLANG_MODULE_CACHE_PATH="$PWD/.build/ModuleCache"
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/ModuleCache"
python3 scripts/repo_lint.py
taskbar_build_configuration="${MAC_TASKBAR_BUILD_CONFIGURATION:-release}"
case "$taskbar_build_configuration" in
    debug|release) ;;
    *) echo "MAC_TASKBAR_BUILD_CONFIGURATION must be debug or release" >&2; exit 1 ;;
esac
sign_identity="${MAC_TASKBAR_SIGN_IDENTITY:-}"
if [ -z "$sign_identity" ]; then
    sign_identity="$(python3 -c 'import re,subprocess,sys; s=subprocess.run(["security","find-identity","-v","-p","codesigning"],capture_output=True,text=True).stdout; m=re.search(r"([A-F0-9]{40}) \"Apple Development:",s); sys.exit(1) if not m else print(m.group(1))')" || {
        echo "No Apple Development signing identity found. Pass MAC_TASKBAR_SIGN_IDENTITY=- to opt into ad-hoc signing." >&2
        exit 1
    }
fi
source scripts/swift-sdk-options.sh
swift build "${taskbar_sdk_options[@]}" "${taskbar_swift_sandbox_options[@]+"${taskbar_swift_sandbox_options[@]}"}" --disable-sandbox --cache-path .build/cache -c "$taskbar_build_configuration"
build_dir="$(swift build "${taskbar_sdk_options[@]}" "${taskbar_swift_sandbox_options[@]+"${taskbar_swift_sandbox_options[@]}"}" --disable-sandbox -c "$taskbar_build_configuration" --show-bin-path)"
mkdir -p 'dist/ProperTaskbar.app/Contents/MacOS' 'dist/ProperTaskbar.app/Contents/Helpers' 'dist/Taskbar Fixture.app/Contents/MacOS'
cp "$build_dir/TaskbarTrash" 'dist/ProperTaskbar.app/Contents/Helpers/TaskbarTrash.new'
mv 'dist/ProperTaskbar.app/Contents/Helpers/TaskbarTrash.new' 'dist/ProperTaskbar.app/Contents/Helpers/TaskbarTrash'
cp "$build_dir/ProperTaskbar" 'dist/ProperTaskbar.app/Contents/MacOS/ProperTaskbar.new'
mv 'dist/ProperTaskbar.app/Contents/MacOS/ProperTaskbar.new' 'dist/ProperTaskbar.app/Contents/MacOS/ProperTaskbar'
cp "$build_dir/TaskbarFixture" 'dist/Taskbar Fixture.app/Contents/MacOS/TaskbarFixture.new'
mv 'dist/Taskbar Fixture.app/Contents/MacOS/TaskbarFixture.new' 'dist/Taskbar Fixture.app/Contents/MacOS/TaskbarFixture'
python3 scripts/bundle.py
codesign --force --sign "$sign_identity" --identifier app.mactaskbar.trash 'dist/ProperTaskbar.app/Contents/Helpers/TaskbarTrash'
codesign --force --sign "$sign_identity" --identifier app.mactaskbar.local 'dist/ProperTaskbar.app'
codesign --force --sign "$sign_identity" --identifier app.mactaskbar.fixture 'dist/Taskbar Fixture.app'
python3 -c 'import sys; sys.path.insert(0, "scripts"); from proof_support import verify_build_metadata; verify_build_metadata("dist/ProperTaskbar.app/Contents/MacOS/ProperTaskbar"); verify_build_metadata("dist/ProperTaskbar.app/Contents/Helpers/TaskbarTrash")'
