# tools/

Small helpers that came out of the investigations in `docs/`. All user-level unless noted.

| Script | Purpose |
|---|---|
| `display-rescue` | Disable/re-enable every connected non-eDP output (forces a fresh modeset). Recovers an external display that stayed dark after DPMS wake. Bind it to a global shortcut — on Plasma 6 via KGlobalAccel DBus (`doRegister` + `setShortcut`) or System Settings → Shortcuts → Add Command. |
| `dpms-cycle.sh [N]` | Deterministic DPMS wake test: N blank/wake cycles with a y/n prompt per cycle, logged with kernel, `amdgpu.dcdebugmask`, mode and HDR state — the evidence format used in `docs/dpms-wake-bug-report.md`. |
| `greeter-display-diag.sh` | (sudo) Dumps the **plasmalogin** greeter's own KWin output config and its KWin log lines for this boot — for "external display dark until login" questions. |
| `kwin-outputconfig-dump.py [path]` | Readable dump of any `kwinoutputconfig.json` (handles the list-of-sections schema that `greeter-display-diag.sh`'s parser does not): every output with connector/EDID/mode/HDR, every saved setup with lid state and per-output enabled/priority. `sudo` it against `/var/lib/plasmalogin/.config/kwinoutputconfig.json` for the greeter. |
| `greeter-hdmi-4k60.sh` | (sudo) Pins the greeter's entry for a specific monitor (edit the `edidIdentifier` prefix inside — it ships with the reference LG) to 3840x2160@60 / HDR off, with a backup. Use only if the greeter reliably fails to light a 4K120 FRL/DSC link at first modeset. |
| `99-usb4-tunnel-ports-awake.rules` | udev rule that pins the two AMD USB4 PCIe-tunnel root ports (`0000:00:01.1/.2` on the GZ302EA) to `power/control=on`, so tunnels can establish without waiting for something to wake a runtime-suspended port — a narrow replacement for the global `pcie_port_pm=off` flag. Also forces the NVIDIA eGPU (matched by vendor/class, any bus address) and its HDA function to `power/control=on`, overriding the shipped `71-nvidia.rules` that sets `auto` — see NVIDIA/open-gpu-kernel-modules#1228. Adjust the root-port addresses for other boards. |
| `hdmi-link-retry` + `hdmi-link-retry.service` | Workaround for amdgpu `enabling link N failed: 19` (`DC_FAIL_HDMI_FRL_LINK_TRAINING`) at DPMS/lock-screen wake on an HDMI 2.1 FRL link: a user service that follows the kernel journal and waits 8 s (the monitor's own HPD pulse came at +8 s) then forces a modeset via `display-rescue`, up to 3 rounds per episode. Works while the screen is locked, unlike the Meta+Shift+D shortcut. **Not in use on the reference host since Sep 10:** the dark wake turned out to be the TV not syncing to the first FRL stream after standby; a second modeset (any timing) does not reliably light it, so the service was removed. Kept as an option for sinks where a retry does help. Install: copy to `~/.local/bin/` and `~/.config/systemd/user/`, then `systemctl --user enable --now hdmi-link-retry.service`. |
| `gen3-cap/` (`install.sh`) | **Gen3 bridge cap + late NVIDIA load** (efenex's recipe from NVIDIA#979, adapted): a udev rule starts a oneshot unit on every NVIDIA GPU add that sets Target Link Speed = Gen3 + Hardware Autonomous Speed Disable on the port directly above the GPU **and on the GPU's own link register** (Sep 16: so the endpoint does not downshift to Gen1 at idle and retrain at every game launch, which is where the Sep 16 hard drop happened; verified honoured on the 5070 Ti: Gen3 at idle P8 with the driver bound), retrains, then `modprobe`s nvidia; a twin unloads nvidia when the GPU leaves the bus so the boot-time tunnel rebuild is re-capped before the GSP boots. nvidia is blacklisted for udev autoload only (explicit modprobe works). Never retrains under a live driver. Cold boot only. Touches nothing but that one port and the nvidia modules. `sudo bash tools/gen3-cap/install.sh` / `--remove`; status: `sudo nvidia-egpu-cap-and-load --status`. Dec 20: before the modprobe it also calls `nvidia-egpu-bar-resize`, which grows the card's BAR1 to its largest size when `NVreg_EnableResizableBar=1` is set (the driver cannot do it after the tunnel rebuild: the enclosure's empty ports hold the address space); dry run with `nvidia-egpu-bar-resize --plan`. |
| `egpu-display-test.sh W×H@R [hdr]` | Ladder test for driving an external display FROM the eGPU. Refuses to run unless clocks are locked (P0, gr>=1900), waits for KWin to expose the NVIDIA connector, resolves the mode by id from KWin's own list, **enables** the output, verifies the applied mode, and disables the eGPU output on a mode mismatch or the first Xid/loss line. Result on the reference host (Sep 6): 1080p60 SDR stable 12 min; 4K60 SDR lights clean then hard-freezes ~5 min into load. Escape: pull HDMI from the eGPU, not the TB cable. |
| `manager-test/manager-test-prep.sh` | Snapshot-protected test harness for DamianKA1993/blackwell-egpu-manager on this host: creates a snapper snapshot published to the Limine menu, moves our DPM modprobe file and root-port udev pin aside (copies kept), prints the run order. `manager-test-restore.sh` reverses it. |
| `manager-test/manager-test-log.sh <label>` | Appends a fingerprint (manager state, 5786/NVIDIA PCI tree, USB4 links, root-port PM, nvidia params/clocks, relevant journal) to `~/egpu-manager-test-<date>.log`. |
| `manager-test/manager-mode3-retry.sh` | (sudo) The corrected Mode 3 attach: rescans, checks BAR0 via sysfs, and if unassigned removes the 5786 upstream port, waits 3/8/15 s for the GPU-port link, rescans the root port again; then finishes the manager's own modeset/persistence/clock-lock steps. Never runs `fuser -k`. |

One DPMS wake problem on the reference system (AMD DCN 3.5.1 iGPU) turned out to be the display
core's **IPS** (idle power states) exit path; the fix is the kernel parameter
`amdgpu.dcdebugmask=0x800` (`DC_DISABLE_IPS`), still in force. A *second*, different wake fault
remains after long standby — see the runbook's Sep 20 sections. (Correction, Sep 20: this port is
**not** behind a DP-to-HDMI PCON. It is a native `SIGNAL_TYPE_HDMI_FRL` link; the
`DP-HDMI FRL PCON supported` boot line is an unconditional ASIC capability advert.)

## hdmi-frl-lt-capture.sh (Sep 19)
Logs amdgpu's HDMI FRL link-training messages across one DPMS off/on cycle (turns the drm
driver debug class on only for the cycle) and summarises which way training failed. See the
runbook, Sep 19 section, for what each outcome means.

## amdgpu-frl-module/build.sh (Sep 19)
Builds only the amdgpu module with `kernel-patches/0001-*.patch` applied, against the running
kernel (srctree = CachyOS kernel source, O= a copy of the installed headers tree), installs it
under `/usr/lib/modules/<ver>/updates/` and rebuilds the initramfs. `--remove` reverts.
Stock module is never touched; a kernel update makes the override moot by itself.

## hdmi-dark-diag.sh (Sep 20)
Run **while the external display is dark, before rescuing it**: connector status, EDID byte
count, live CRTC bpc/colorspace, amdgpu connector/DP debugfs, recent kernel lines. Answers
"is the sink still talking, and does the source think it is scanning out?".

## display-rescue (rewritten Sep 20)
Bounces the MODE (same resolution at its lowest refresh, then back) instead of
disabling/re-enabling at the same mode. **Its value is unproven**: the Sep 20 12:19 capture
showed the picture returning with no source action at all, so earlier "fixes" by changing the
refresh rate may just have been elapsed time. Kept because it forces a fresh attempt.
`--hard` keeps the old disable/enable behaviour.

## hdmi-frl-watch.sh (Sep 20)
Watches the FRL path for N seconds (default 300) **without touching the display** — for the
morning the TV says No Signal. Answers whether the sink asks for anything during the dark
minutes (the driver's 200 ms FRL watchdog would retrain if it did) or whether the link is
silent until the TV locks by itself.

### amdgpu-frl-module/build.sh clean-up (Sep 27)
After a successful install the script removes what old kernels leave behind: the ~4 GB of source,
tarball and object tree per version in `~/kbuild`, and the `/usr/lib/modules/<ver>` directory that
survives a kernel removal because it still holds out-of-tree modules (this override, the NVIDIA
hook's modules). A version is removed only if it is a mainline CachyOS kernel, not the running one,
not the one just built, has no `vmlinuz`, and no package owns its module directory — so the current
kernel and `-lts` are never touched. Preview with `bash build.sh --cleanup --dry-run`; run alone
with `bash build.sh --cleanup`.

## hdmi-frl-errors.sh (Sep 27)
Read-only sampler for the TV's HDMI 2.1 link-error counters while the picture is on: reads SCDC over
the connector's DDC bus with `i2ctransfer` every N seconds and prints lane lock, per-lane error counts,
the Reed-Solomon correction count, and how much it grew since the last sample. Tells a clean link
(corrections stay near zero) from a marginal one (corrections climbing or pinned at 32767). Needs
i2c-tools and sudo.


## hdmi-frl-switch-capture.sh (Sep 28)
Traces link training across a 4K60 -> 4K120 switch, the case that most reliably needs several link
re-enables at 10G x4. Each cycle switches to 4K60 and waits for lock, then turns on drm.debug=0x2,
switches to 4K120 and waits for lock (`LOCK_TIMEOUT`, default 120 s), then turns debug off. Default
is 3 cycles (`CYCLES=`). Every training start, rate, PASSED/FAILED and retry lands next to the
watchdog's 200 ms status polls and re-enables. Each cycle ends with a summary and timeline, and at the
end the original mode is restored. Run it from the desktop session as your user; it needs
kscreen-doctor, python3 and sudo. Output goes to `~/frl-switch-<stamp>.log`.

## hdmi-frl-links.py (Sep 28)
Splits `hdmi-frl-switch-capture.sh` logs into individual trained links and shows each one's training timing (LTP request -> pass, PASSED -> FRL_START) and its outcome: locked N ms after FRL_START, or torn down unlocked after N s. Usage: `python3 tools/hdmi-frl-links.py ~/frl-switch-*.log`.

## widget-render-test.sh (Dec 1)
Renders the GPU Monitor widget's panel offscreen to a PNG with live values from this machine, to check a
change to `widget/` without restarting plasmashell or opening a window. It loads `main.qml` in a plain
Qt Quick harness under the offscreen platform and prints the values the panel received.
Usage: `tools/widget-render-test.sh [out.png]`. Needs `qml6` (qt6-declarative) and python3.

## desktop-kwin-off-egpu/ (Dec 13)
Keeps the desktop's KWin off the eGPU. KWin opens every card that has display connectors and keeps
a context on each; since KWin 6.8 it also copies the frames of a program that renders on the eGPU
itself (linux-dmabuf v6), so with a game on the eGPU the desktop compositor works on the card every
frame. `install.sh` (run as the user; asks for sudo once) adds a udev rule for a stable, colon-free
name, `/dev/dri/radeon-card`, and a login script that sets `KWIN_DRM_DEVICES` to it. Programs still
render on the eGPU; their own driver does the copy. A monitor plugged into the eGPU's own ports
will not light up while this is on.

The login script protects itself: it does nothing if the link is missing, and after one login that
never reaches the desktop it turns itself off (`~/.local/state/kwin-radeon-only/failed`). Off switch:
`touch ~/.config/kwin-radeon-only.off`. Remove everything: `install.sh --remove`.
**Status: logic tested in a sandbox; not yet run on a real login when this was written.**

## panic-capture/ (Dec 13)
`sudo bash enable.sh` turns on the kernel's EFI pstore backend (`efi_pstore.pstore_disable=0` in
`/etc/default/limine`, then `limine-update`) and enables `systemd-pstore.service`, so a kernel panic
leaves its last messages in `/var/lib/systemd/pstore/` at the next boot. Without it a panic on this
machine leaves nothing: the Dec 13 15:26 panic's trace was lost. Limine layout only (CachyOS).
`--remove` undoes it. The config edit was tested against a copy (add, repeat, remove restores the
file byte for byte); the root steps were not run by me.

## link-speed-lock/ (Dec 16) — experiment
`sudo bash enable.sh` adds `options nvidia NVreg_RegistryDwords="RMPcieLinkSpeed=0xA0"` to
`/etc/modprobe.d/zz-nvidia-egpu.conf`: the NVIDIA driver's own setting for which PCIe generations
the card may use, here with Gen4 and Gen5 disabled. `gen3-cap` already pins the link at Gen3 from
outside, but the card's firmware does not know that and may still try to change speed with its
power state. A report of an AMD eGPU on an Intel Barlow Ridge controller found the link became
stable only when the GPU driver itself stopped managing the link speed; this is the NVIDIA
counterpart of that change.

**Unproven.** The setting is undocumented: the open source has only its name and bit layout
(`nvrm_registry.h`), and it is read by the card's closed firmware. `--remove` undoes it. The file
edit was tested against a copy; no result on the real card yet.

## desktop-soak.sh (Dec 16)
Soak test for the link in desktop use: `vkcube` rendered on the NVIDIA card in a window on the real
desktop for a set time, while it logs the card's link generation, width, power state and draw (5 Hz),
PCIe traffic (1 Hz) and the AER counters of the four devices on the path (0.5 Hz), then prints a
summary with the kernel's link and driver error lines.
Usage: `tools/desktop-soak.sh <seconds> <width> <height> <tag>`; output goes next to the script.
It opens a window. A drop during the test can crash the kernel (see the runbook), so save work first.
