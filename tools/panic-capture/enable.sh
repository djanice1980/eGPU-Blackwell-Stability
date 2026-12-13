#!/usr/bin/env bash
# Makes a kernel panic leave a record. Today nothing on this machine survives one: the journal
# loses its last seconds and pstore has no backend.
#   1. Turns on the kernel's EFI pstore backend (built in, off by default) with the kernel
#      parameter efi_pstore.pstore_disable=0. On a panic the kernel then writes its last
#      messages (about 10 KB, compressed) to EFI variables.
#   2. Enables systemd-pstore.service, which moves those records to /var/lib/systemd/pstore/
#      at the next boot and clears them from the firmware.
# For a Limine setup that keeps its command line in /etc/default/limine (CachyOS).
# Run with sudo. Takes effect after a reboot. Undo: sudo ./enable.sh --remove
set -euo pipefail
[ "$EUID" -eq 0 ] || { echo "Run with sudo: sudo bash $0"; exit 1; }
CONF="${PANIC_CAPTURE_LIMINE_CONF:-/etc/default/limine}"     # env override is for testing only
PARAM="efi_pstore.pstore_disable=0"
[ -f "$CONF" ] || { echo "[-] $CONF not found: this script only knows the Limine layout."; exit 1; }
grep -q '^KERNEL_CMDLINE\[default\]+="' "$CONF" || { echo "[-] no KERNEL_CMDLINE[default]+=\"...\" line in $CONF; not touching it."; exit 1; }

apply() {   # regenerate the boot entries, unless testing against a copy
    if [ -n "${PANIC_CAPTURE_LIMINE_CONF:-}" ]; then echo "(test mode: limine-update not run)"; return 0; fi
    limine-update
}

if [ "${1:-}" = "--remove" ]; then
    if grep -q " $PARAM" "$CONF"; then
        cp -a "$CONF" "$CONF.bak-panic-capture"
        sed -i "s| $PARAM||" "$CONF"
        apply
    fi
    [ -n "${PANIC_CAPTURE_LIMINE_CONF:-}" ] || systemctl disable systemd-pstore.service
    echo "[+] Removed. Reboot to make it effective."
    exit 0
fi

if grep -q "$PARAM" "$CONF"; then
    echo "[=] $PARAM is already in $CONF"
else
    cp -a "$CONF" "$CONF.bak-panic-capture"
    # append inside the closing quote of the default command line
    sed -i "/^KERNEL_CMDLINE\[default\]+=\"/ s|\"\$| $PARAM\"|" "$CONF"
    grep -q "$PARAM" "$CONF" || { cp -a "$CONF.bak-panic-capture" "$CONF"; echo "[-] could not add the parameter; $CONF restored."; exit 1; }
    echo "[+] added $PARAM to $CONF (backup: $CONF.bak-panic-capture)"
    apply
fi
if [ -z "${PANIC_CAPTURE_LIMINE_CONF:-}" ]; then
    if grep -rqs "$PARAM" /boot/limine.conf; then
        echo "[+] /boot/limine.conf carries the parameter"
    else
        echo "[!] /boot/limine.conf does not show the parameter. Run 'sudo limine-update' and check its output."
    fi
    systemctl enable systemd-pstore.service
fi
echo ""
echo "[+] Done. Reboot, then check:"
echo "      cat /sys/module/pstore/parameters/backend      (should print efi_pstore, not (null))"
echo "    After a panic and the next boot, the record is in /var/lib/systemd/pstore/"
