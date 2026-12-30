#!/bin/zsh
set -euo pipefail

if (( $# != 2 )); then
    print -u2 "Usage: zsh scripts/package-dmg.sh <app> <output.dmg>"
    exit 64
fi

root=${0:A:h:h}
app=${1:A}
output=${2:a}
work=$(mktemp -d /private/tmp/propermultitask-dmg.XXXXXX)
trap '/bin/rm -rf "$work"' EXIT

mkdir "$work/stage"
ditto "$app" "$work/stage/ProperMultitask.app"
create-dmg \
    --volname ProperMultitask \
    --volicon "$app/Contents/Resources/ProperMultitask.icns" \
    --background "$root/Resources/dmg-background.tiff" \
    --window-pos 200 120 --window-size 640 373 \
    --text-size 12 --icon-size 96 \
    --icon ProperMultitask.app 320 150 --hide-extension ProperMultitask.app \
    --no-internet-enable \
    "$work/ProperMultitask.dmg" "$work/stage"

/bin/zsh "$root/scripts/verify-dmg.sh" "$app" "$work/ProperMultitask.dmg"
mv "$work/ProperMultitask.dmg" "$output"
