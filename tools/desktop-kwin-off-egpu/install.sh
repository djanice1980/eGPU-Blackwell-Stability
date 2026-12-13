#!/usr/bin/env bash
# Keeps the desktop's KWin off the eGPU (KWIN_DRM_DEVICES = the Radeon only).
# Run as your normal user: it asks for sudo once, for the udev rule.
# Takes effect at the next login. Undo: ./install.sh --remove
set -euo pipefail
[ "$EUID" -ne 0 ] || { echo "Run as your normal user, not with sudo."; exit 1; }
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RULE=/etc/udev/rules.d/61-radeon-card-symlink.rules
ENVDIR="$HOME/.config/plasma-workspace/env"
AUTODIR="$HOME/.config/autostart"
BIN="$HOME/.local/bin"
STATE="${XDG_STATE_HOME:-$HOME/.local/state}/kwin-radeon-only"

if [ "${1:-}" = "--remove" ]; then
    rm -f "$ENVDIR/kwin-radeon-only.sh" "$AUTODIR/kwin-radeon-only-confirm.desktop" "$BIN/kwin-radeon-only-confirm"
    rm -rf "$STATE"; rm -f "$HOME/.config/kwin-radeon-only.off"
    sudo rm -f "$RULE" && sudo udevadm control --reload && sudo udevadm trigger --subsystem-match=drm --action=change
    echo "[+] Removed. KWin opens every card again from the next login."
    exit 0
fi

echo "=== udev rule: /dev/dri/radeon-card (needs sudo) ==="
sudo install -o root -g root -m 644 "$HERE/61-radeon-card-symlink.rules" "$RULE"
sudo udevadm control --reload
sudo udevadm trigger --subsystem-match=drm --action=change
sudo udevadm settle
[ -e /dev/dri/radeon-card ] || { echo "[-] /dev/dri/radeon-card was not created; nothing else installed."; exit 1; }
target=$(readlink -f /dev/dri/radeon-card)
drv=$(basename "$(readlink -f "/sys/class/drm/$(basename "$target")/device/driver")")
[ "$drv" = amdgpu ] || { echo "[-] /dev/dri/radeon-card points at $target (driver $drv), not the Radeon; nothing else installed."; exit 1; }
echo "[+] /dev/dri/radeon-card -> $target (amdgpu)"

echo "=== login script and its confirm step (user level) ==="
mkdir -p "$ENVDIR" "$AUTODIR" "$BIN"
install -m 644 "$HERE/kwin-radeon-only.sh" "$ENVDIR/kwin-radeon-only.sh"
install -m 755 "$HERE/kwin-radeon-only-confirm.sh" "$BIN/kwin-radeon-only-confirm"
printf '[Desktop Entry]\nType=Application\nName=Confirm KWin Radeon-only login\nExec=%s\nX-KDE-autostart-phase=2\nNoDisplay=true\n' \
    "$BIN/kwin-radeon-only-confirm" > "$AUTODIR/kwin-radeon-only-confirm.desktop"
rm -rf "$STATE"; rm -f "$HOME/.config/kwin-radeon-only.off"

echo ""
echo "[+] Installed. It takes effect at the next login (or reboot)."
echo "    Check afterwards:  nvidia-smi | grep kwin        (should print nothing)"
echo "    If a login ever fails with it, just log in again: the setting turns itself off"
echo "    after one failed login. To turn it off by hand from a text console"
echo "    (Ctrl+Alt+F3, log in):  touch ~/.config/kwin-radeon-only.off   then reboot."
