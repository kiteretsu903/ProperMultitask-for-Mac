#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
contents=dist/ProperMultitask.app/Contents
for executable in "$contents/MacOS/ProperMultitask" "$contents/Helpers/TaskbarTrash"; do
    test "$(lipo -archs "$executable")" = arm64
done
"$contents/MacOS/ProperMultitask" --help
test -x "$contents/Helpers/TaskbarTrash"
test -s "$contents/embedded.provisionprofile"
for name in ProperMultitask.icns Teal.avif Night.avif LICENSE GenieWarpMesh-LICENSE.txt Rectangle-LICENSE.txt Sparkle-LICENSE.txt; do
    test -s "$contents/Resources/$name"
done
for table in Sources/TaskbarCore/Resources/*.lproj/*.strings; do
    cmp "$table" "$contents/Resources/${table#Sources/TaskbarCore/Resources/}"
done
test "$(/usr/bin/plutil -extract SUEnableAutomaticChecks raw "$contents/Info.plist")" = true
