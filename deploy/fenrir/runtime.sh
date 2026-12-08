#!/usr/bin/env bash
set -euo pipefail

export HOME=/home/mw4
game=/game
export XDG_CACHE_HOME="$HOME/cache"
export XDG_CONFIG_HOME="$HOME/config"
export XDG_DATA_HOME="$HOME/data"
export XDG_STATE_HOME="$HOME/state"
export STEAM_COMPAT_DATA_PATH="$HOME/compatdata"
export STEAM_COMPAT_CLIENT_INSTALL_PATH="$HOME/steam"
export PROTON_LOG_DIR="$HOME/logs"
export VKD3D_SHADER_CACHE_PATH="$XDG_CACHE_HOME/vkd3d"
export DXVK_STATE_CACHE_PATH="$XDG_CACHE_HOME/dxvk"
export SDL_JOYSTICK_DISABLE_UDEV=1
export PROTONFIXES_DISABLE=1
export PROTON_USE_XALIA=0
export PROTON_ENABLE_WAYLAND=0
export MW4_NO_GAMESCOPE=1
export MW4_NO_GAMEMODE=1
export COD_GAME_ROOT="$game"
mkdir -p "$XDG_CACHE_HOME" "$XDG_CONFIG_HOME" "$XDG_DATA_HOME" "$XDG_STATE_HOME" \
    "$STEAM_COMPAT_DATA_PATH" "$STEAM_COMPAT_CLIENT_INSTALL_PATH" "$PROTON_LOG_DIR" \
    "$VKD3D_SHADER_CACHE_PATH" "$DXVK_STATE_CACHE_PATH"

wolf_runtime=${XDG_RUNTIME_DIR:-/tmp/.X11-unix}
parent_display=${WAYLAND_DISPLAY:-wayland-1}
if [[ $parent_display != /* ]]; then parent_display="$wolf_runtime/$parent_display"; fi
export WAYLAND_DISPLAY="$parent_display"
export PULSE_SERVER="${PULSE_SERVER:-unix:$wolf_runtime/pulse-socket}"
export PULSE_COOKIE="${PULSE_COOKIE:-$wolf_runtime/.config/pulse/cookie}"

for ((attempt = 0; attempt < 60; attempt++)); do
    if [[ -S $parent_display && -w $parent_display ]] \
        && sinks=$(pactl list short sinks 2>/dev/null) && [[ -n $sinks ]]; then
        break
    fi
    sleep 1
done
if ((attempt == 60)); then
    printf 'MW4: timed out waiting for Fenrir Wayland and PulseAudio.\n' >&2
    exit 1
fi
PULSE_SINK=$(awk '$2 ~ /^virtual_sink/ {print $2; exit}' <<< "$sinks")
if [[ -n $PULSE_SINK ]]; then export PULSE_SINK; fi
printf 'Fenrir Wayland %s, PulseAudio sink %s\n' "$parent_display" "${PULSE_SINK:-default}"

runtime=$(mktemp -d /tmp/mw4-runtime.XXXXXXXX)
chmod 700 "$runtime"
export XDG_RUNTIME_DIR=$runtime
weston_pid=
display_file=
cleanup() {
    if [[ -n $weston_pid ]]; then
        kill "$weston_pid" 2>/dev/null || true
        wait "$weston_pid" 2>/dev/null || true
    fi
    if [[ -n $display_file ]]; then unlink "$display_file" 2>/dev/null || true; fi
    rm -rf -- "$runtime"
}
trap cleanup EXIT
trap 'exit 143' TERM
trap 'exit 130' INT

unset DISPLAY DBUS_SESSION_BUS_ADDRESS
weston_log=$runtime/weston.log
weston --backend=wayland-backend.so --shell=kiosk-shell.so --xwayland \
    --socket=mw4-wayland --fullscreen --renderer=gl --idle-time=0 --log="$weston_log" &
weston_pid=$!
for ((attempt = 0; attempt < 45; attempt++)); do
    if ! kill -0 "$weston_pid" 2>/dev/null; then break; fi
    DISPLAY=$(sed -n 's/.*xserver listening on display \(:[0-9][0-9]*\).*/\1/p' "$weston_log" 2>/dev/null | tail -1) || true
    if [[ -n ${DISPLAY:-} ]] && timeout 3 xdpyinfo -display "$DISPLAY" >/dev/null 2>&1; then break; fi
    sleep 1
done
cat "$weston_log"
if [[ -z ${DISPLAY:-} ]] || ((attempt == 45)) || ! kill -0 "$weston_pid" 2>/dev/null; then
    printf 'MW4: nested XWayland display failed to start.\n' >&2
    exit 1
fi
export DISPLAY
export WAYLAND_DISPLAY=mw4-wayland
display_file="$HOME/.xwayland-display"
display_temp=$(mktemp "$HOME/.xwayland-display.XXXXXXXX")
printf '%s\n' "$DISPLAY" >"$display_temp"
mv -f -- "$display_temp" "$display_file"

printf 'Starting MW4 on %s with %s\n' "$DISPLAY" "$(cat /opt/proton/version)"
cd "$game/sp26"
bash "$game/mw4-launch" env \
    STEAM_COMPAT_CLIENT_INSTALL_PATH="$STEAM_COMPAT_CLIENT_INSTALL_PATH" \
    STEAM_COMPAT_DATA_PATH="$STEAM_COMPAT_DATA_PATH" \
    /opt/proton/proton waitforexitandrun \
    "$game/sp26/sp26-cod.exe" hdeyguxs3zaumvlgvybm2vyc
