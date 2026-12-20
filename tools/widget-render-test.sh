#!/usr/bin/env bash
# Renders the GPU Monitor widget's panel offscreen to a PNG, with live values from this machine.
# No window opens and plasmashell is not touched: main.qml is loaded in a plain Qt Quick harness
# (PlasmoidItem swapped for an Item) under the offscreen platform and the software renderer.
# Usage: tools/widget-render-test.sh [out.png]     (default: /tmp/gpu-monitor-test.png)
# WIDGET_TEST_JSON=<file> renders that backend output instead of the live one (to show states
# this machine is not in, such as an attached card when the enclosure is unplugged).
set -euo pipefail
REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
PKG="$REPO/widget/com.github.blackwellegpu.status/contents/ui"
OUT=$(readlink -f "${1:-/tmp/gpu-monitor-test.png}")
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/.local/bin"
if [ -n "${WIDGET_TEST_JSON:-}" ]; then
    cp "$WIDGET_TEST_JSON" "$T/canned.json"
    printf '#!/bin/sh\ncat "%s"\n' "$T/canned.json" > "$T/.local/bin/blackwell-egpu-status"
    chmod +x "$T/.local/bin/blackwell-egpu-status"
else
    cp "$REPO/widget/blackwell-egpu-status" "$T/.local/bin/"
fi
cp "$PKG/i18n.js" "$T/"
python3 - "$PKG/main.qml" "$T/test.qml" "$OUT" "$T" <<'EOF'
import sys
src, dst, png, home = sys.argv[1:5]
s = open(src).read().replace("__HOME__", home)
stub = '''Item {
    property Component fullRepresentation
    property Component compactRepresentation
    property var preferredRepresentation
    property bool expanded: true
    property bool hideOnWindowDeactivate
    property string toolTipMainText
    property string toolTipSubText
    width: 460; height: 460
    Rectangle { id: harnessBox; anchors.fill: parent; color: "#eff0f1"
        Loader { anchors.fill: parent; sourceComponent: root.fullRepresentation } }
    Timer { interval: 4000; running: true; onTriggered: harnessBox.grabToImage(function(r) {
        r.saveToFile("%s");
        console.log("HARNESS drv=" + root.drvState + " igpu tel=" + root.igpuTel + " util=" + root.igpuUtil + " vram=" + root.igpuVramUsed + "/" + root.igpuVramTotal
            + " gtt=" + root.igpuGttUsed + "/" + root.igpuGttTotal + " temp=" + root.igpuTemp + " pkg=" + root.igpuPkgPwr
            + " | egpu mode=" + root.currentMode + " link=Gen" + root.linkGen + "x" + root.linkWidth + " cap=" + root.linkCap + " bar1=" + root.bar1Mb + "/" + root.bar1MaxMb + " util=" + root.gpuUtil + " vram=" + root.vramUsed + "/" + root.vramTotal);
        Qt.quit(); }) }
''' % png
assert "PlasmoidItem {" in s
open(dst, "w").write(s.replace("PlasmoidItem {", stub, 1).replace("import org.kde.plasma.plasmoid\n", ""))
EOF
QML=$(command -v qml6 || command -v qml)
cd "$T"
QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software QT_FORCE_STDERR_LOGGING=1 timeout 30 "$QML" test.qml 2>&1 \
    | grep -vE "propagateSizeHints|installEventFilter|platform plugin|QProcess: Destroyed|^$" || true
[ -s "$OUT" ] && echo "rendered: $OUT" || { echo "no image produced"; exit 1; }
