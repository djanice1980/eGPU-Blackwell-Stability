import QtQuick
import QtQuick.Layouts
import QtQuick.Controls as QQC2
import org.kde.plasma.plasmoid
import org.kde.plasma.extras as PlasmaExtras
import org.kde.plasma.components as PlasmaComponents
import org.kde.kirigami as Kirigami
import org.kde.plasma.plasma5support as P5Support
import "i18n.js" as I18n

PlasmoidItem {
    id: root

    function tr(text, param) {
        return I18n.t(text, param);
    }

    // PCIe rate label: MB/s below 1000, GB/s (2 decimals) above — keeps 4-digit values from crowding
    function fmtRate(mb) {
        return mb >= 1000 ? (mb / 1000).toFixed(2) + " GB/s" : mb + " MB/s";
    }

    preferredRepresentation: compactRepresentation

    implicitWidth: Kirigami.Units.gridUnit * 24
    implicitHeight: Kirigami.Units.gridUnit * 24

    // Domyślnie aplet chowa się przy kliknięciu obok (true)
    hideOnWindowDeactivate: true

    property bool initialLoaded: false
    property int currentMode: 0
    property bool isWaiting: false
    property string igpuName: "Integrated Graphics"
    property string igpuName2: "Integrated GPU"
    property string egpuName: "None"
    property string egpuName2: "None"
    property string pcieLink: "N/A"

    // Właściwości telemetrii eGPU (Mode 3 & 4)
    property int gpuUtil: 0
    property real pwrCurr: 0.0
    property real vramUsed: 0.0
    property real vramTotal: 0.0
    property int gpuTemp: 0
    property int pcieRx: 0
    property int pcieTx: 0

    // Integrated GPU telemetry (amdgpu sysfs); igpuTel is false when the driver publishes none
    property bool igpuTel: false
    property int igpuUtil: 0
    property real igpuVramUsed: 0.0
    property real igpuVramTotal: 0.0
    property real igpuGttUsed: 0.0
    property real igpuGttTotal: 0.0
    property int igpuTemp: 0
    property int igpuPkgPwr: 0      // whole APU package (CPU + GPU), not the GPU alone

    // Driver build check from the backend: "ok", "unpatched" (stock NVIDIA build, the eGPU
    // patches are missing), "reboot" (a new build is installed, the old one is loaded) or "".
    property string drvState: ""
    // The eGPU's own PCIe link (generation, width) and whether the Gen cap is still on it
    // (1 yes, 0 no, -1 not known). After a link drop the card comes back uncapped.
    property int linkGen: 0
    property int linkWidth: 0
    property int linkCap: -1
    // BAR1 of the eGPU in MiB and the largest size it offers; smaller than the largest
    // means Resizable BAR is not in effect.
    property int bar1Mb: 0
    property int bar1MaxMb: 0
    readonly property bool rebarOff: bar1Mb > 0 && bar1MaxMb > 0 && bar1Mb < bar1MaxMb

    function fmtBar(mb) {
        return mb >= 1024 ? (mb / 1024) + " GB" : mb + " MB";
    }
    property string drvNote: ""

    toolTipMainText: root.tr("GPU Monitor")
    toolTipSubText: root.drvNote

    // One telemetry block (usage bar, memory bar, a detail row, temperature), used for both
    // GPUs. An inline component cannot see `root`, so everything arrives through properties.
    component TelemetryColumn : ColumnLayout {
        property int util: 0
        property string usageSuffix: ""
        property real memUsed: 0.0      // MiB
        property real memTotal: 0.0     // MiB
        property string detailLeft: ""
        property string detailRight: ""
        property real detailLeftOpacity: 0.8
        property real detailRightOpacity: 0.8
        property bool detailLeftHot: false
        property bool detailRightHot: false
        property int temp: 0
        property string footLabel: ""   // optional last row, hidden when empty
        property string footValue: ""

        Layout.minimumWidth: 150
        Layout.rightMargin: Kirigami.Units.gridUnit * 0.25
        Layout.alignment: Qt.AlignRight | Qt.AlignTop
        spacing: 2

        Item {
            implicitHeight: Kirigami.Units.gridUnit * 0.1
        }

        // Usage
        Item {
            Layout.fillWidth: true
            implicitHeight: usageLabel.implicitHeight

            QQC2.Label {
                id: usageLabel
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                text: I18n.t("Usage")
                font.pixelSize: Kirigami.Units.gridUnit * 0.7
                opacity: 0.8
            }

            QQC2.Label {
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                text: util + "%" + usageSuffix
                font.pixelSize: Kirigami.Units.gridUnit * 0.7
                opacity: 0.8
            }
        }

        Rectangle {
            Layout.fillWidth: true
            Layout.bottomMargin: Kirigami.Units.smallSpacing * 2
            implicitHeight: 4
            radius: 2
            color: Kirigami.Theme.disabledTextColor
            opacity: 0.3

            Rectangle {
                anchors.left: parent.left
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                width: Math.min(parent.width, Math.max(0, parent.width * (util / 100.0)))
                radius: 2
                color: util >= 90 ? Kirigami.Theme.negativeTextColor : Kirigami.Theme.highlightColor
            }
        }

        // VRAM
        Item {
            Layout.fillWidth: true
            implicitHeight: vramLabel.implicitHeight

            QQC2.Label {
                id: vramLabel
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                text: I18n.t("VRAM")
                font.pixelSize: Kirigami.Units.gridUnit * 0.7
                opacity: 0.8
            }

            QQC2.Label {
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                text: (memUsed / 1024).toFixed(1) + " / " + (memTotal / 1024).toFixed(0) + " GB"
                font.pixelSize: Kirigami.Units.gridUnit * 0.7
                opacity: 0.8
            }
        }

        Rectangle {
            Layout.fillWidth: true
            implicitHeight: 4
            radius: 2
            color: Kirigami.Theme.disabledTextColor
            opacity: 0.3

            Rectangle {
                anchors.left: parent.left
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                width: Math.min(parent.width, Math.max(0, memTotal > 0 ? parent.width * (memUsed / memTotal) : 0))
                radius: 2
                color: (memTotal > 0 && (memUsed / memTotal) >= 0.9) ? Kirigami.Theme.negativeTextColor : Kirigami.Theme.highlightColor
            }
        }

        // Detail row, directly under the memory bar (eGPU: PCIe RX / TX; iGPU: shared memory)
        Item {
            Layout.fillWidth: true
            implicitHeight: detailLeftLabel.implicitHeight
            Layout.bottomMargin: Kirigami.Units.smallSpacing * 2

            QQC2.Label {
                id: detailLeftLabel
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                text: detailLeft
                font.pixelSize: Kirigami.Units.gridUnit * 0.68
                opacity: detailLeftOpacity
                color: detailLeftHot ? Kirigami.Theme.highlightColor : Kirigami.Theme.textColor
            }

            QQC2.Label {
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                text: detailRight
                font.pixelSize: Kirigami.Units.gridUnit * 0.68
                opacity: detailRightOpacity
                color: detailRightHot ? Kirigami.Theme.highlightColor : Kirigami.Theme.textColor
            }
        }

        // Temp
        RowLayout {
            Layout.fillWidth: true

            QQC2.Label {
                text: I18n.t("Temp")
                font.pixelSize: Kirigami.Units.gridUnit * 0.7
                opacity: 0.8
            }

            Item {
                Layout.fillWidth: true
            }

            QQC2.Label {
                text: temp + "°C"
                font.pixelSize: Kirigami.Units.gridUnit * 0.7
                color: temp >= 80 ? Kirigami.Theme.negativeTextColor : (temp >= 70 ? Kirigami.Theme.neutralTextColor : Kirigami.Theme.textColor)
                opacity: temp >= 70 ? 1.0 : 0.8
            }
        }

        // Optional last row (iGPU: package power)
        RowLayout {
            Layout.fillWidth: true
            visible: footLabel !== ""

            QQC2.Label {
                text: footLabel
                font.pixelSize: Kirigami.Units.gridUnit * 0.7
                opacity: 0.8
            }

            Item {
                Layout.fillWidth: true
            }

            QQC2.Label {
                text: footValue
                font.pixelSize: Kirigami.Units.gridUnit * 0.7
                opacity: 0.8
            }
        }
    }

    P5Support.DataSource {
        id: backend
        engine: "executable"
        connectedSources: []

        onNewData: function(sourceName, data) {
            var stdout = (data["stdout"] || "").trim();

            if (sourceName.indexOf("blackwell-egpu-status") !== -1 && stdout.length > 0) {
                try {
                    var parsed = JSON.parse(stdout);
                    root.currentMode = parsed.mode;
                    root.isWaiting = (parsed.wait === 1);
                    root.igpuName = parsed.igpu;
                    root.igpuName2 = parsed.igpu2 || parsed.igpu;
                    root.egpuName = parsed.egpu;
                    root.egpuName2 = parsed.egpu2 || parsed.egpu;
                    root.pcieLink = parsed.link;

                    // Odczyt pól telemetrii
                    root.gpuUtil = parsed.gpu_util || 0;
                    root.pwrCurr = parsed.pwr_curr || 0.0;
                    root.vramUsed = parsed.vram_used || 0.0;
                    root.vramTotal = parsed.vram_total || 0.0;
                    root.gpuTemp = parsed.temp || 0;
                    root.pcieRx = parsed.pcie_rx || 0;
                    root.pcieTx = parsed.pcie_tx || 0;

                    root.igpuTel = (parsed.igpu_tel === 1);
                    root.igpuUtil = parsed.igpu_util || 0;
                    root.igpuVramUsed = parsed.igpu_vram_used || 0.0;
                    root.igpuVramTotal = parsed.igpu_vram_total || 0.0;
                    root.igpuGttUsed = parsed.igpu_gtt_used || 0.0;
                    root.igpuGttTotal = parsed.igpu_gtt_total || 0.0;
                    root.igpuTemp = parsed.igpu_temp || 0;
                    root.igpuPkgPwr = parsed.igpu_pkg_pwr || 0;
                    root.drvState = parsed.drv_state || "";
                    root.drvNote = parsed.drv_note || "";
                    root.linkGen = parsed.link_gen || 0;
                    root.linkWidth = parsed.link_width || 0;
                    root.linkCap = (parsed.link_cap === undefined) ? -1 : parsed.link_cap;
                    root.bar1Mb = parsed.bar1_mb || 0;
                    root.bar1MaxMb = parsed.bar1_max_mb || 0;

                    root.initialLoaded = true;
                } catch(e) {
                    console.log("JSON Parse Error:", e);
                }
            }
            disconnectSource(sourceName);
        }

        function refresh() {
            connectSource("__HOME__/.local/bin/blackwell-egpu-status");
        }
    }

    Timer {
        id: pollTimer
        interval: 2000
        running: root.expanded
        repeat: true
        onTriggered: backend.refresh()
    }

    Timer {
        id: slowPollTimer
        interval: 600000
        running: !root.expanded
        repeat: true
        onTriggered: backend.refresh()
    }

    onExpandedChanged: {
        if (root.expanded) {
            backend.refresh();
        }
    }

    Component.onCompleted: {
        backend.refresh();
    }

    compactRepresentation: MouseArea {
        anchors.fill: parent
        onClicked: root.expanded = !root.expanded
        Kirigami.Icon {
            anchors.fill: parent
            // A stock driver build replaces the icon outright: it must not be missed.
            source: root.drvState === "unpatched" ? "dialog-warning"
                  : (root.drvState === "reboot" ? "system-reboot"
                  : (root.currentMode >= 3 ? "video-display" : "video-television"))
        }
    }

    fullRepresentation: ColumnLayout {
        implicitWidth: Kirigami.Units.gridUnit * 24
        implicitHeight: Kirigami.Units.gridUnit * 24
        Layout.minimumWidth: Kirigami.Units.gridUnit * 24
        Layout.minimumHeight: Kirigami.Units.gridUnit * 24
        Layout.preferredWidth: Kirigami.Units.gridUnit * 24
        Layout.preferredHeight: Kirigami.Units.gridUnit * 24
        spacing: 0

        // === SYSTEMOWY NAGŁÓWEK (BACK ARROW + TITLE + WORKING PIN) ===
        PlasmaExtras.PlasmoidHeading {
            Layout.fillWidth: true
            implicitHeight: Kirigami.Units.gridUnit * 2.2

            contentItem: RowLayout {
                anchors.fill: parent
                spacing: Kirigami.Units.smallSpacing

                PlasmaComponents.ToolButton {
                    icon.name: Qt.application.layoutDirection === Qt.RightToLeft ? "go-next" : "go-previous"
                    icon.width: Kirigami.Units.iconSizes.smallMedium
                    icon.height: Kirigami.Units.iconSizes.smallMedium
                    Layout.alignment: Qt.AlignVCenter
                    onClicked: {
                        root.expanded = false;
                    }
                }

                Kirigami.Heading {
                    level: 1
                    text: root.tr("GPU Monitor")
                    Layout.fillWidth: true
                    elide: Text.ElideRight
                    Layout.alignment: Qt.AlignVCenter
                }

                PlasmaComponents.ToolButton {
                    icon.name: "window-pin"
                    icon.width: Kirigami.Units.iconSizes.smallMedium
                    icon.height: Kirigami.Units.iconSizes.smallMedium
                    checkable: true
                    checked: !root.hideOnWindowDeactivate
                    Layout.alignment: Qt.AlignVCenter
                    onToggled: {
                        root.hideOnWindowDeactivate = !checked;
                    }
                }
            }
        }

        Kirigami.Separator {
            Layout.fillWidth: true
        }

        Kirigami.InlineMessage {
            Layout.fillWidth: true
            Layout.margins: Kirigami.Units.smallSpacing
            visible: root.drvState === "unpatched" || root.drvState === "reboot"
            type: root.drvState === "unpatched" ? Kirigami.MessageType.Error : Kirigami.MessageType.Warning
            text: root.drvNote
        }

        Item {
            implicitHeight: Kirigami.Units.largeSpacing
        }

        ColumnLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.leftMargin: Kirigami.Units.gridUnit * 0.5
            Layout.rightMargin: Kirigami.Units.gridUnit * 0.5
            spacing: Kirigami.Units.largeSpacing

            ColumnLayout {
                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.alignment: Qt.AlignHCenter | Qt.AlignVCenter
                spacing: Kirigami.Units.largeSpacing
                visible: !root.initialLoaded

                QQC2.BusyIndicator {
                    Layout.alignment: Qt.AlignHCenter
                    running: !root.initialLoaded
                    implicitWidth: Kirigami.Units.gridUnit * 2
                    implicitHeight: Kirigami.Units.gridUnit * 2
                }

                QQC2.Label {
                    text: root.tr("Checking hardware state...")
                    font.pixelSize: Kirigami.Units.gridUnit * 0.8
                    opacity: 0.6
                    Layout.alignment: Qt.AlignHCenter
                }
            }

            ColumnLayout {
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: Kirigami.Units.largeSpacing
                visible: root.initialLoaded

                // === SEKCJA iGPU ===
                RowLayout {
                    Layout.fillWidth: true
                    spacing: Kirigami.Units.smallSpacing

                    QQC2.Label {
                        text: root.tr("iGPU")
                        font.bold: true
                        font.pixelSize: Kirigami.Units.gridUnit * 0.75
                        opacity: 0.7
                    }

                    Kirigami.Separator {
                        Layout.fillWidth: true
                    }
                }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Kirigami.Units.largeSpacing

                    Kirigami.Icon {
                        source: "video-television"
                        implicitWidth: Kirigami.Units.iconSizes.medium
                        implicitHeight: Kirigami.Units.iconSizes.medium
                        opacity: root.currentMode === 4 ? 0.4 : 1.0
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 2

                        QQC2.Label {
                            text: root.igpuName2
                            font.bold: true
                            font.pixelSize: Kirigami.Units.gridUnit * 0.8
                            wrapMode: Text.Wrap
                            Layout.fillWidth: true
                            opacity: root.currentMode === 4 ? 0.5 : 1.0
                        }

                        QQC2.Label {
                            text: root.tr("Device: %1", root.igpuName)
                            font.pixelSize: Kirigami.Units.gridUnit * 0.7
                            opacity: 0.5
                            wrapMode: Text.Wrap
                            Layout.fillWidth: true
                            visible: root.igpuName !== "" && root.igpuName !== root.igpuName2
                        }

                        QQC2.Label {
                            text: root.currentMode === 4 ? root.tr("Status: Inactive") : (root.currentMode === 3 ? root.tr("Status: Primary Display") : root.tr("Status: Active"))
                            font.pixelSize: Kirigami.Units.gridUnit * 0.75
                            opacity: 0.6
                        }
                    }

                    // Right side: integrated GPU telemetry
                    TelemetryColumn {
                        visible: root.igpuTel
                        util: root.igpuUtil
                        memUsed: root.igpuVramUsed
                        memTotal: root.igpuVramTotal
                        detailLeft: root.tr("Shared")
                        detailRight: (root.igpuGttUsed / 1024).toFixed(1) + " / " + (root.igpuGttTotal / 1024).toFixed(0) + " GB"
                        temp: root.igpuTemp
                        footLabel: root.igpuPkgPwr > 0 ? root.tr("Package power") : ""
                        footValue: root.igpuPkgPwr + " W"
                    }
                }

                // === SEKCJA eGPU ===
                RowLayout {
                    Layout.fillWidth: true
                    spacing: Kirigami.Units.smallSpacing

                    QQC2.Label {
                        text: root.tr("eGPU")
                        font.bold: true
                        font.pixelSize: Kirigami.Units.gridUnit * 0.75
                        opacity: 0.7
                    }

                    Kirigami.Separator {
                        Layout.fillWidth: true
                    }
                }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Kirigami.Units.largeSpacing

                    Kirigami.Icon {
                        source: "video-display"
                        implicitWidth: Kirigami.Units.iconSizes.medium
                        implicitHeight: Kirigami.Units.iconSizes.medium
                        opacity: root.currentMode === 0 ? 0.4 : 1.0
                    }

                    // Lewa strona: Dane sprzętowe
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 2

                        QQC2.Label {
                            text: {
                                if (root.currentMode === 0) return root.tr("No Blackwell eGPU found");
                                if (root.egpuName2 !== "None" && root.egpuName2 !== "NVIDIA Graphics" && root.egpuName2 !== "") return root.egpuName2;
                                return root.egpuName;
                            }
                            font.bold: root.currentMode !== 0
                            font.pixelSize: Kirigami.Units.gridUnit * 0.8
                            wrapMode: Text.Wrap
                            Layout.fillWidth: true
                            opacity: root.currentMode === 0 ? 0.5 : 1.0
                        }

                        QQC2.Label {
                            text: root.tr("Box: %1", root.egpuName)
                            font.pixelSize: Kirigami.Units.gridUnit * 0.7
                            opacity: 0.5
                            wrapMode: Text.Wrap
                            Layout.fillWidth: true
                            visible: root.currentMode !== 0 && root.egpuName2 !== "None" && root.egpuName2 !== "" && root.egpuName2 !== root.egpuName
                        }

                        QQC2.Label {
                            text: root.tr("Authorized: %1", root.currentMode >= 2 ? root.tr("yes") : root.tr("no"))
                            font.pixelSize: Kirigami.Units.gridUnit * 0.7
                            opacity: 0.6
                            visible: root.currentMode !== 0
                        }

                        QQC2.Label {
                            // the card's own link to the enclosure, not the tunnel's
                            text: root.tr("Link: %1", "Gen" + root.linkGen + " x" + root.linkWidth
                                          + (root.linkCap === 0 ? " (" + root.tr("not capped") + ")" : ""))
                            font.pixelSize: Kirigami.Units.gridUnit * 0.7
                            color: root.linkCap === 0 ? Kirigami.Theme.neutralTextColor : Kirigami.Theme.textColor
                            opacity: root.linkCap === 0 ? 1.0 : 0.6
                            visible: root.currentMode >= 3 && root.linkGen > 0
                        }

                        QQC2.Label {
                            // BAR1: how much of the card's memory the CPU can reach directly
                            text: root.rebarOff
                                  ? root.tr("ReBAR: off (%1)", root.fmtBar(root.bar1Mb) + " / " + root.fmtBar(root.bar1MaxMb))
                                  : root.tr("ReBAR: %1", (root.bar1MaxMb > 0 ? root.tr("on") + ", " : "") + "BAR1 " + root.fmtBar(root.bar1Mb))
                            font.pixelSize: Kirigami.Units.gridUnit * 0.7
                            color: root.rebarOff ? Kirigami.Theme.neutralTextColor : Kirigami.Theme.textColor
                            opacity: root.rebarOff ? 1.0 : 0.6
                            visible: root.currentMode >= 2 && root.bar1Mb > 0
                        }

                        QQC2.Label {
                            text: {
                                if (root.currentMode === 0) return root.tr("Status: Disconnected");
                                if (root.currentMode === 1) return root.tr("Status: Unauthorized (USB4)");
                                if (root.currentMode === 2) return root.tr("Status: Standby (Ready)");
                                if (root.currentMode === 3) return root.tr("Status: Hybrid Offload");
                                if (root.currentMode === 4) return root.tr("Status: Dedicated Primary");
                                return root.tr("Status: Unknown");
                            }
                            font.pixelSize: Kirigami.Units.gridUnit * 0.75
                            opacity: 0.6
                        }
                    }

                    // Right side: eGPU telemetry
                    TelemetryColumn {
                        visible: root.currentMode >= 3
                        util: root.gpuUtil
                        usageSuffix: " (" + Math.round(root.pwrCurr) + " W)"
                        memUsed: root.vramUsed
                        memTotal: root.vramTotal
                        detailLeft: "↓ " + root.fmtRate(root.pcieTx)
                        detailRight: "↑ " + root.fmtRate(root.pcieRx)
                        detailLeftOpacity: root.pcieTx > 0 ? 1.0 : 0.6
                        detailRightOpacity: root.pcieRx > 0 ? 1.0 : 0.6
                        detailLeftHot: root.pcieTx > 100
                        detailRightHot: root.pcieRx > 100
                        temp: root.gpuTemp
                    }
                }

                Item {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                }
            }
        }
    }
}
