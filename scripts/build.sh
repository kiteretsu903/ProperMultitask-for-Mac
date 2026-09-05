#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export CLANG_MODULE_CACHE_PATH="$PWD/.build/ModuleCache"
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/ModuleCache"
swift build --disable-sandbox --cache-path .build/cache -c debug
build_dir="$(swift build --disable-sandbox --show-bin-path)"
mkdir -p 'dist/Mac Taskbar.app/Contents/MacOS' 'dist/Taskbar Fixture.app/Contents/MacOS'
cp "$build_dir/MacTaskbar" 'dist/Mac Taskbar.app/Contents/MacOS/MacTaskbar.new'
mv 'dist/Mac Taskbar.app/Contents/MacOS/MacTaskbar.new' 'dist/Mac Taskbar.app/Contents/MacOS/MacTaskbar'
cp "$build_dir/TaskbarFixture" 'dist/Taskbar Fixture.app/Contents/MacOS/TaskbarFixture.new'
mv 'dist/Taskbar Fixture.app/Contents/MacOS/TaskbarFixture.new' 'dist/Taskbar Fixture.app/Contents/MacOS/TaskbarFixture'
python3 scripts/bundle.py
sign_identity="${MAC_TASKBAR_SIGN_IDENTITY:-}"
if [ -z "$sign_identity" ]; then
    sign_identity="$(python3 -c 'import re,subprocess; s=subprocess.run(["security","find-identity","-v","-p","codesigning"],capture_output=True,text=True).stdout; m=re.search(r"([A-F0-9]{40}) \"Apple Development:",s); print(m.group(1) if m else "-")')"
fi
codesign --force --sign "$sign_identity" --identifier app.mactaskbar.local 'dist/Mac Taskbar.app'
codesign --force --sign "$sign_identity" --identifier app.mactaskbar.fixture 'dist/Taskbar Fixture.app'
