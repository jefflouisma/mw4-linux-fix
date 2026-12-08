#!/usr/bin/env bash
set -euo pipefail

export HOME=/home/mw4
source_game=/game-source
game=/game
overlay=$HOME/game-overlay

for required in \
    "$source_game/sp26/sp26-cod.exe" \
    "$source_game/sp26/rex_sp.dll" \
    /opt/mw4-fix/mw4-launch \
    /opt/mw4-fix/bin/codpatch \
    /opt/mw4-fix/bin/mw4-preload.so; do
    if [[ ! -r $required ]]; then
        printf 'MW4: required file is missing: %s\n' "$required" >&2
        exit 66
    fi
done

expected_rex=3f745a446fd1242f0303c2220acc931136acdef1200090eb783a09dec1457a29
actual_rex=$(sha256sum "$source_game/sp26/rex_sp.dll")
actual_rex=${actual_rex%% *}
if [[ $actual_rex != "$expected_rex" ]]; then
    printf 'MW4: the read-only source has an unsupported rex_sp.dll (%s).\n' "$actual_rex" >&2
    exit 66
fi

install -d -o 1000 -g 1000 "$HOME" "$overlay/upper" "$overlay/work"
mkdir -p "$game"
if mountpoint -q "$game"; then
    printf 'MW4: %s is already a mount point.\n' "$game" >&2
    exit 73
fi
mount -t overlay mw4-game \
    -o "lowerdir=$source_game,upperdir=$overlay/upper,workdir=$overlay/work" "$game"
mounted=true
cleanup() {
    if [[ ${mounted:-false} == true ]]; then umount "$game" 2>/dev/null || true; fi
}
trap cleanup EXIT
trap 'exit 143' TERM
trap 'exit 130' INT

# Install only the Linux fix into the writable overlay. The 77 GB source tree
# remains recursively read-only on the fenrir-games PVC.
cp -a /opt/mw4-fix/. "$game/"
install -d -o 1000 -g 1000 "$game/xpak_cache"
unlink "$HOME/.xwayland-display" 2>/dev/null || true

set +e
setpriv --reuid=1000 --regid=1000 --groups=996 --inh-caps=-all \
    env HOME=/home/mw4 /usr/local/bin/mw4-runtime
status=$?
set -e
exit "$status"
