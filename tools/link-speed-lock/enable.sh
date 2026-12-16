#!/usr/bin/env bash
# EXPERIMENT: tell the NVIDIA driver itself not to use PCIe Gen4 or Gen5 on the eGPU.
#
# tools/gen3-cap pins the link at Gen3 from outside (LnkCtl2 on both ends, before the driver
# loads). The card's firmware does not know about that and may still try to change speed with
# its power state; each try would retrain the link. This adds the driver's own setting,
#     NVreg_RegistryDwords="RMPcieLinkSpeed=0xA0"
# to /etc/modprobe.d/zz-nvidia-egpu.conf: bits 5:4 = 2 (Gen4 disabled), bits 7:6 = 2 (Gen5
# disabled), Gen2 and Gen3 left at their defaults.
#
# What is NOT known: the setting is undocumented. Only its name and bit layout are in the open
# source (src/nvidia/interface/nvrm_registry.h); it is read by the card's closed firmware, so
# what it does there cannot be checked from the code. Treat any effect as unproven.
#
# Run with sudo. Takes effect when the nvidia module next loads (reboot). Undo: --remove
set -euo pipefail
[ "$EUID" -eq 0 ] || { echo "Run with sudo: sudo bash $0"; exit 1; }
CONF="${LINK_SPEED_LOCK_CONF:-/etc/modprobe.d/zz-nvidia-egpu.conf}"     # env override is for testing only
LINE='options nvidia NVreg_RegistryDwords="RMPcieLinkSpeed=0xA0"'
[ -f "$CONF" ] || { echo "[-] $CONF not found (the repo's install.sh creates it)."; exit 1; }

if [ "${1:-}" = "--remove" ]; then
    if grep -qxF "$LINE" "$CONF"; then
        cp -a "$CONF" "$CONF.bak-link-speed-lock"
        grep -vxF "$LINE" "$CONF.bak-link-speed-lock" > "$CONF"
        echo "[+] Removed the line from $CONF. Reboot to make it effective."
    else
        echo "[=] The line is not in $CONF."
    fi
    exit 0
fi

if grep -qxF "$LINE" "$CONF"; then
    echo "[=] Already set in $CONF"
    exit 0
fi
# One RegistryDwords string per module: a second line would replace this one, or be replaced by it.
others=$(grep -rls "NVreg_RegistryDwords" /etc/modprobe.d /usr/lib/modprobe.d 2>/dev/null | grep -vxF "$CONF" || true)
if grep -q "NVreg_RegistryDwords" "$CONF" || [ -n "$others" ]; then
    echo "[-] NVreg_RegistryDwords is already set somewhere:"
    grep -rHn "NVreg_RegistryDwords" "$CONF" /etc/modprobe.d /usr/lib/modprobe.d 2>/dev/null | sort -u
    echo "    Merge RMPcieLinkSpeed=0xA0 into that string by hand (entries are separated by ';')."
    exit 1
fi
cp -a "$CONF" "$CONF.bak-link-speed-lock"
printf '%s\n' "$LINE" >> "$CONF"
echo "[+] Added to $CONF (backup: $CONF.bak-link-speed-lock):"
echo "      $LINE"
echo ""
echo "    Reboot. With the eGPU attached, check that the driver took it:"
echo "      grep -i RegistryDwords /proc/driver/nvidia/params"
echo "    It should print:  RegistryDwords: \"RMPcieLinkSpeed=0xA0\""
