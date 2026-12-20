# eGPU Blackwell Stability

Making an NVIDIA Blackwell eGPU (RTX 5070 Ti) actually usable on Linux over USB4 —
driver patches, a read-only Plasma 6 status widget, and the field notes behind them.

**Reference system** (everything here is verified on this hardware):

| | |
|---|---|
| Host | ASUS ROG Flow Z13 GZ302EA (AMD Strix Halo / Ryzen AI Max, integrated AMD USB4) |
| Enclosure | Razer Core X V2 (Intel JHL9480 "Barlow Ridge" TB5, `8086:5786`) |
| GPU | RTX 5070 Ti (GB203, `10de:2c05`) |
| OS / driver | CachyOS (Clang-built kernel), open-gpu-kernel-modules **620.85.02** + 7 patches (`patches-620.85.02/`; earlier sets in `patches-620.73.04/`, `patches-615.78.08/`, `patches-615.71.09/` and `patches/` for 610.57.04) |

**State of play:** eGPU auto-detected as external, clean attach, CUDA and Vulkan
compute/render-offload stable for hours at full power (~260 W sustained over the
tunnel). PRIME render offload works per-app while the desktop stays composited on the
iGPU — including GL titles, now without clock locks once `NVreg_DynamicPowerManagement=0` is genuinely in effect (see the Sep 5 update). Driving the desktop
*from* the eGPU, or hanging a monitor off it, fails on this host (sparkles, then GPU
loss) — but a working scanout report on other AMD USB4 hardware means that failure is
host-platform-specific, not universal; see the runbook.

**Open issue (Dec 1): keep compositors off the eGPU.** A compositor running on the card
(gamescope's headless backend or a nested `kwin_wayland --virtual`, which both pick the NVIDIA
card by themselves) goes with the enclosure dropping off the USB4 link within seconds to
minutes, with the card nearly idle (27 W). The link returns by itself about 6 s later. With
the compositor forced onto the integrated GPU and the application still rendering on the eGPU,
240 runs were clean. The mechanism is not known. After a drop the kernel still crashes when a
program that held the card exits (an NVKMS client closing its file), so a reboot is needed. My
first patch for that (C10) froze the desktop in its first test and is withdrawn.
Summary and how to keep a compositor off the card:
[docs/2026-12-01-egpu-drop-synopsis.md](docs/2026-12-01-egpu-drop-synopsis.md); my own logs and
what is ruled out: [docs/2026-11-30-nvkms-oops-use-after-free.md](docs/2026-11-30-nvkms-oops-use-after-free.md).

## Quick start

```sh
git clone https://github.com/djanice1980/eGPU-Blackwell-Stability
cd eGPU-Blackwell-Stability
./install.sh          # interactive; or --all / --patches / --hook / --widget
```

`./install.sh --check` reports what's installed and what's missing without changing
anything. The installer runs as a normal user and uses sudo only for the module
install and the pacman hook; the widget is entirely user-level. It clones the
NVIDIA driver source (with confirmation) if you don't already have it, refuses to
apply patches onto a dirty or mismatched tree, and auto-detects Clang-built kernels.

## [`patches/`](patches/)

Six patches against open-gpu-kernel-modules 610.57.04 that fix eGPU detection on
modern TB4/TB5/USB4 hosts and make GPU-loss handling survivable. Patches 01–05 are the
unmodified base set from [apnex/nvidia-driver-injector](https://github.com/apnex/nvidia-driver-injector)
— all design credit to apnex (see
[NVIDIA/open-gpu-kernel-modules#979](https://github.com/NVIDIA/open-gpu-kernel-modules/issues/979)).
Patch 06 is apnex's C5 crash-safety patch rebased for 610.57.04.

The [patches README](patches/README.md) covers what each patch does, apply order,
build instructions (including the Clang/LLVM flags CachyOS-style kernels require),
module options, and the platform flags that break AMD USB4 hosts (`pcie_aspm=off`,
`pcie_ports=native` — don't).

## [`pacman-hook/`](pacman-hook/)

The patched modules are not DKMS-managed, so a kernel update normally means booting
driverless until you rebuild. This pacman hook closes that gap: on every
`linux-cachyos` upgrade it rebuilds and installs the patched modules **for the new
kernel, inside the pacman transaction**, so the next reboot always has a driver.
**Driver upgrades are handled too.** When `nvidia-utils` moves to a new version, the hook
ports the tree in the same transaction: it looks for a matching patch set in this repo
(`patches-<version>/`, or `patches/` whose `VERSION` matches; it fast-forward-pulls the repo
if it has none), fetches NVIDIA's tag, checks it out on `egpu-<version>-auto`, applies the
patches in order, commits, and builds. So a plain `pacman -Syu` takes you from 610.57.04 to
615.71.09 with nothing to edit. If NVIDIA has not tagged the version yet it fails loudly and
leaves the tree untouched; if no patch set exists (or one no longer applies) it builds the
pristine tag so the next boot still has a working driver, with an unmissable warning
(`FALLBACK_UNPATCHED=no` in the config turns that into a refusal). Other guards: warns if the
patches are missing from the tree, auto-detects Clang-built kernels, verifies vermagic, and is
a no-op when the modules are already current. Test the plan without changing anything:
`sudo nvidia-egpu-rebuild --check` (add `--utils 615.71.09` to preview a port); after
adding or changing a patch in the current set, `sudo nvidia-egpu-rebuild` notices (it records
the set's SHA-256 in the tree), ports the tree again and installs the same version.
**Verified in production** on the `linux-cachyos` 7.2.2 → 7.2.3 update (built in 39 s inside
the transaction, next boot loaded the patched module), and the automatic port was exercised
end-to-end for 610.57.04 → 615.71.09 with `--no-install`: six patches applied, built clean.

```sh
sudo bash pacman-hook/install-hook.sh
```

## [`tools/gen3-cap/`](tools/gen3-cap/) — Gen3 bridge cap + late driver load

Caps the PCIe port directly above the eGPU at Gen3 with Hardware Autonomous Speed Disable,
retrains, and only then loads the NVIDIA modules (udev-triggered on every GPU add; a twin
unloads on remove so the boot-time tunnel rebuild is re-capped before the GSP boots). This is
the recipe efenex found on NVIDIA#979 that made a JHL9480 enclosure stable under heavy CUDA
even with the stock driver: the Barlow Ridge port renegotiating link speed under the GSP is
the Xid-154 trigger. Gen3 x4 costs nothing on a USB4 tunnel. Touches that one port and the
nvidia modules, nothing else; no kernel command-line change. Cold boot only.

With `NVreg_EnableResizableBar=1` set, it also grows the card's BAR1 to its largest size
before the driver loads (`nvidia-egpu-bar-resize`). After the boot-time tunnel rebuild the
driver cannot do that itself, because the enclosure's empty ports hold the address space;
this step soft-removes those empty ports, resizes through the kernel's `resource1_resize`
file and rescans. `nvidia-egpu-bar-resize --plan` shows what it would do without changing
anything.

```sh
sudo bash tools/gen3-cap/install.sh      # --remove to undo; reboot with the enclosure attached
```

## [`widget/`](widget/)

**GPU Monitor** (formerly Blackwell eGPU Status) — a KDE Plasma 6 panel widget with live eGPU and integrated-GPU telemetry
(utilization, watts, VRAM, temperature, PCIe RX/TX) and enclosure/driver state.

It is a deliberately read-only fork of the applet from
[**DamianKA1993/blackwell-egpu-manager**](https://github.com/DamianKA1993/blackwell-egpu-manager),
whose author designed the UI and the original manager — thank you. This fork removes
all control actions (mode switching, PCI remove/rescan, udev gating, passwordless
sudo) for setups where the eGPU is a pure offload/compute device and those operations
are hazards rather than features. Install is entirely user-level: `widget/install.sh`.

## [`tools/`](tools/)

Helpers from the investigations: a one-keypress external-display rescue, a scripted
DPMS wake test, and plasmalogin greeter diagnostics. Not eGPU-specific — the big finding
here is that on this AMD **DCN 3.5.1** iGPU the external HDMI display staying dark after
DPMS wake is the display core's **IPS** exit path, fixed by `amdgpu.dcdebugmask=0x800`
(6/6 clean wakes at 4K120+HDR vs. reliable failure without). Details in the runbook and
`docs/dpms-wake-bug-report.md`.

## [`docs/`](docs/)

- [`egpu-runbook-v2.md`](docs/egpu-runbook-v2.md) — the full working-config runbook:
  what works and what doesn't (with evidence), kernel cmdline and why each flag is
  there, the rebuild-after-kernel-update procedure, recovery procedure after GPU loss
  (both sides must reset, in order), display-stack findings, and the failure taxonomy —
  the card is reliable as a *render* device and unreliable as a *display* device, and
  it's the phase of GPU work (state creation over the tunnel) that kills it, not the API.
- [`gz302ea-bios311-firmware-analysis.md`](docs/gz302ea-bios311-firmware-analysis.md) —
  PSP/UEFI decomposition of ASUS BIOS 311 vs. a current-AMD-PI Strix Halo BIOS: the
  SMU/MPIO components ASUS ships are multiple revisions behind, mapping cleanly onto
  the observed cold-boot USB4 tunnel failures and power-state hangs. Read-only
  intelligence for bug reports and BIOS-update requests.

## Update Sep 5: the real fix was `NVreg_DynamicPowerManagement=0` — actually in effect

The clock-lock result below is real but was measured while `DynamicPowerManagement` was
**silently 2**: a distro modprobe file (`nvidia.conf`, letter-named) sorts after `99-…`
and its `0x02` won. Once the override was renamed to sort last (`zz-nvidia-egpu.conf`)
and the driver reported `DynamicPowerManagement: 0`, the same launch that killed the card
~75% of the time was run **5× unlocked with 0 fatal outcomes** (one non-fatal `Xid 32`
the game never noticed), plus hours of unlocked play — p≈0.001 against the old baseline.
So: **DPM=0 (verified via `/proc/driver/nvidia/params`, not `modprobe -c`) is mandatory;
the clock lock is optional belt-and-braces** for a zero-Xid session at ~20 W idle.
Check your own `/proc/driver/nvidia/params` before concluding "`=0` doesn't help".

## Clock-lock mitigation (confirmed under DPM=2 — now optional)

Locking GPU clocks (`nvidia-smi --lock-gpu-clocks` / `--lock-memory-clocks`) holds the
card in P0 and suppresses P-state transitions — one of the two confirmed kill triggers
(`KPerfBoost` perf-state changes during GL context creation over the tunnel). With
clocks locked, the GL-via-PRIME workload that previously killed the card on ~75% of
launches survived **8/8 consecutive launches and over an hour of sustained play**
(p≈1.5e-5 by chance) with dmesg completely silent — not even transient-retry lines,
meaning the failure window is not entered at all. On the reference system this is no
longer an experiment at the time: clock locking was the adopted day-to-day configuration (pinned at
boot via the widget's since-removed clock-lock helper) and maintained stability in real gaming use — until the DPM=0 finding above superseded it. Cost: ~20 W extra at idle (10.6 W → 30.6 W measured); load behaviour
unchanged. Details, exact commands, and caveats in the
[runbook](docs/egpu-runbook-v2.md).

Credit: clock-locking for tunnel stability is also what DamianKA1993's manager does in
its connect path ("clock stabilization … enforces P0") — this result independently
corroborates that choice on different hardware (AMD Strix Halo + TB5 enclosure here;
Ryzen mini PC + USB4 AI BOX there). The widget briefly carried lock/pin switches for
this (v1.1–v1.4); they were removed in v1.5.0 once DPM=0 proved to be the actual fix,
returning the widget to strictly read-only with no privileged component. The manual
`nvidia-smi` lock commands remain in the runbook for anyone who wants a zero-Xid session.

## Licensing

- `patches/` — **GPL-2.0** (inherited from apnex/nvidia-driver-injector, matching the
  GPL leg of NVIDIA's dual MIT/GPL-2.0 open modules): [patches/LICENSE](patches/LICENSE)
- `widget/` — **MIT** (inherited from DamianKA1993/blackwell-egpu-manager):
  [widget/LICENSE](widget/LICENSE)
- `docs/` — CC-BY 4.0: reuse freely with attribution.

## Credits

- **[apnex](https://github.com/apnex)** — the entire patch investigation and base set;
  months of Blackwell eGPU forensics documented across
  [aorus-5090-egpu](https://github.com/apnex/aorus-5090-egpu) and
  [nvidia-driver-injector](https://github.com/apnex/nvidia-driver-injector).
- **[DamianKA1993](https://github.com/DamianKA1993)** — the Plasma applet this repo's
  widget is forked from.
- hvico/Razer-Core-v2-Linux-Fix and cpburnz's Strix Halo notes for prior art on this
  exact hardware combination.
