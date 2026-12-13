# Sourced by startplasma at login (installed as ~/.config/plasma-workspace/env/kwin-radeon-only.sh).
# Tells the desktop's KWin to open only the integrated Radeon, so it holds no context on the
# eGPU and does no per-frame work there. Programs still render on the eGPU; their own driver
# then copies each frame across, as it did before KWin took that copy over.
#
# It protects itself against a login that fails with the setting:
#   - it sets the variable only if the stable name for the Radeon's device node exists
#     (the udev rule from this folder makes it);
#   - each login that uses the setting leaves a "pending" mark, and the confirm script removes
#     it once the desktop is up with a screen. If the mark is still there at the next login,
#     that login failed: the setting stays off from then on (mark renamed to "failed").
# Off switch: touch ~/.config/kwin-radeon-only.off     On again: remove that file and
# ~/.local/state/kwin-radeon-only/failed
# POSIX sh; no output (startplasma reads this script's environment from stdout).

_kro_link="${KWIN_RADEON_ONLY_LINK:-/dev/dri/radeon-card}"
_kro_state="${XDG_STATE_HOME:-$HOME/.local/state}/kwin-radeon-only"

if [ -e "$HOME/.config/kwin-radeon-only.off" ]; then
    unset KWIN_DRM_DEVICES
elif [ ! -e "$_kro_link" ]; then
    unset KWIN_DRM_DEVICES
elif [ -e "$_kro_state/failed" ]; then
    unset KWIN_DRM_DEVICES
elif [ -e "$_kro_state/pending" ]; then
    mv -f "$_kro_state/pending" "$_kro_state/failed" 2>/dev/null
    unset KWIN_DRM_DEVICES
else
    mkdir -p "$_kro_state" 2>/dev/null && : > "$_kro_state/pending" 2>/dev/null
    if [ -e "$_kro_state/pending" ]; then
        KWIN_DRM_DEVICES="$_kro_link"
        export KWIN_DRM_DEVICES
    fi
fi
unset _kro_link _kro_state
