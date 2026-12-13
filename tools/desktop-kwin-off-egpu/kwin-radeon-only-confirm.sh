#!/bin/sh
# Run from the desktop's autostart. Confirms that the login with KWIN_DRM_DEVICES worked: once
# KWin answers and reports a screen, the "pending" mark is removed, so the next login uses the
# setting again. If KWin never gets that far, the mark stays and the next login runs without it.
state="${XDG_STATE_HOME:-$HOME/.local/state}/kwin-radeon-only"
[ -e "$state/pending" ] || exit 0
i=0
while [ "$i" -lt 30 ]; do
    if qdbus6 org.kde.KWin /KWin org.kde.KWin.supportInformation 2>/dev/null | grep -q '^Screen 0:'; then
        rm -f "$state/pending"
        exit 0
    fi
    i=$((i + 1))
    sleep 2
done
exit 1
