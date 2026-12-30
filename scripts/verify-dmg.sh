#!/bin/zsh
set -euo pipefail

if (( $# != 2 )); then
    print -u2 "Usage: zsh scripts/verify-dmg.sh <app> <disk-image>"
    exit 64
fi

app=${1:A}
image=${2:A}
hdiutil verify "$image"

work=$(mktemp -d /private/tmp/propermultitask-verify.XXXXXX)
volume="$work/volume"
mounted=0
cleanup() {
    if (( mounted )); then
        "${detach[@]}" "$volume" >/dev/null || exit 1
    fi
    /bin/rm -rf "$work"
}
trap cleanup EXIT

mkdir "$volume"
if diskutil image --help >/dev/null 2>&1; then
    detach=(diskutil eject)
    diskutil image attach "$image" --readOnly --nobrowse --mountPoint "$volume" >/dev/null
else
    detach=(hdiutil detach)
    hdiutil attach "$image" -readonly -nobrowse -mountpoint "$volume" >/dev/null
fi
mounted=1

copy="$volume/ProperMultitask.app"
[[ -x "$copy/Contents/MacOS/ProperMultitask" ]]
[[ ! -e "$volume/Applications" && ! -L "$volume/Applications" ]]
cmp "${0:A:h:h}/Resources/dmg-background.tiff" "$volume/.background/dmg-background.tiff"

# Compare both manifests so extra files and changed framework symlinks also fail.
mtree -c -k link,sha256digest -p "$app" > "$work/source"
mtree -c -k link,sha256digest -p "$copy" > "$work/mounted"
mtree -f "$work/source" -f "$work/mounted"
codesign --verify --deep --strict "$copy"
