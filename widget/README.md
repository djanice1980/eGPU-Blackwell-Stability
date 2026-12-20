# GPU Monitor — read-only Plasma 6 widget

A KDE Plasma 6 panel widget showing live status and telemetry for both GPUs of an eGPU
setup:

- **eGPU** (an NVIDIA Blackwell card over USB4/Thunderbolt): enclosure name and
  authorization state, driver state, GPU utilization, power draw, VRAM, temperature, and
  PCIe RX/TX throughput.
- **Integrated GPU** (AMD, through the `amdgpu` driver): utilization, dedicated VRAM,
  shared memory (GTT), temperature and the APU's package power.

It was called "Blackwell eGPU Status" until v1.6.0. The applet's ID
(`com.github.blackwellegpu.status`) and the backend's file name are unchanged, so an
installed copy keeps its place in the panel across the update.

## Credit

This is a stripped-down fork of the applet from
[**DamianKA1993/blackwell-egpu-manager**](https://github.com/DamianKA1993/blackwell-egpu-manager)
(MIT). All of the UI design, layout, and the original status/telemetry concept are
DamianKA1993's work — this fork removes things, and adds only the integrated GPU's telemetry. If you want the full manager
(mode switching, authorize/connect buttons, eGPU-only mode), use the original project.

## What was changed, and why

The upstream manager is a *controller*: its buttons load/unload driver modules, gate
PCI rescans through udev rules, and its "eGPU Only" mode removes the integrated GPU
from the PCI tree at runtime. On some machines those operations are exactly right. On
others — e.g. a Wayland session composited on the iGPU, where the eGPU is used purely
for PRIME offload/compute, or hardware where PCI remove/rescan on live devices wedges
the compositor — they are the most dangerous operations available, one misclick away.

This fork keeps the excellent status panel and deletes every side effect:

- **All action buttons removed** (Authorize / Connect eGPU / eGPU Only / Screen Manager).
  The widget can only observe.
- **No root anywhere.** Upstream installs a passwordless-sudo wrapper
  (`NOPASSWD: /usr/local/bin/blackwell-egpu`) so the applet can switch modes; with no
  actions there is nothing to elevate. No sudoers entry, nothing in `/usr/local`.
- **No udev rules.** Upstream ships rules that PCI-remove eGPU enclosure controllers on
  enumeration (gated by a `/tmp` flag file) so it can control driver bind timing. This
  fork does not touch how or when your eGPU attaches.
- **New self-contained status backend** (`blackwell-egpu-status`, installed to
  `~/.local/bin`). Strictly read-only: reads Thunderbolt sysfs for the enclosure, runs
  one `nvidia-smi` query (which doubles as a liveness probe) and one `nvidia-smi dmon`
  sample for PCIe throughput. If the card soft-dies, the widget visibly drops from
  "Hybrid Offload" back to "Standby" — a free health indicator.
- **Integrated GPU telemetry added (v1.6.0).** The backend reads `gpu_busy_percent`,
  `mem_info_vram_*`, `mem_info_gtt_*` and the hwmon temperature from the `amdgpu` device in
  sysfs: plain file reads, no tool and no root. The driver's power reading on an APU is the
  whole chip's package power (CPU and GPU together), so the widget shows it in its own row
  labeled "Package power", not beside the usage figure as it does for the eGPU. With another driver (Intel) those files do not exist and the widget shows the
  name and status only.
- **Driver build warning (v1.7.0).** Where this repo's rebuild hook is installed, the backend
  checks the NVIDIA module installed for the running kernel. If it is a stock build (the eGPU
  patches are missing, as happens when a driver update arrives before its patch set), the
  panel icon turns into a warning sign and the popup shows a red banner with the hook's
  reason. If a new build is installed but the old one is still loaded, it says a reboot is
  pending. On a machine without the hook nothing is checked. The widget also re-checks every
  10 minutes while closed, and `nvidia-smi` calls are bounded to 5 s so a wedged driver cannot
  hang the backend.
- **Link line for the eGPU (v1.8.0).** Shows the card's own PCIe link to the enclosure as the
  NVIDIA driver reports it (`pcie.link.gen.current` and width), for example `Link: Gen3 x4`.
  Where `tools/gen3-cap` is installed it also compares the highest generation the link may use
  with the cap's target and, when the cap is gone, shows `(not capped)` in the warning color.
  That is the state after a link drop: the card returns with the driver still loaded, the cap
  script skips it, and it stays uncapped until the next boot. This is not the field upstream
  had (next item): that one read the tunnel's virtual link, this one the card's real link.
- **ReBAR line for the eGPU (v1.9.0).** Shows the size of the card's BAR1, the window through
  which the CPU reaches the card's memory, read from sysfs: `ReBAR: on, BAR1 16 GB` when it is
  at the largest size the card offers, and `ReBAR: off (256 MB / 16 GB)` in the warning color
  when it is not. On this hardware the boot-time tunnel rebuild leaves it at 256 MB unless
  `tools/gen3-cap/nvidia-egpu-bar-resize` grows it before the driver loads.
- **"Speed" (PCIe link) field removed** — `LnkSta` on a Thunderbolt-tunneled device is
  virtualized by the TB controller and does not reflect real bandwidth. Showing it
  invites wrong conclusions; measure with `nvbandwidth` instead.
- Detection fixes picked up along the way: the iGPU can enumerate as PCI class
  "Display controller" rather than "VGA" (AMD Strix Halo does), and the Thunderbolt
  sysfs glob must skip retimer entries (`1-0:2.1`) or it grabs the wrong device.

## Requirements

- KDE Plasma 6 (Wayland or X11)
- `nvidia-smi` in PATH (any driver arrangement — works fine with manually built
  open-gpu-kernel-modules)
- Optional: `glxinfo` (mesa-utils) for a friendlier iGPU name
- Integrated GPU telemetry needs the `amdgpu` driver (any recent kernel)

## Install

```sh
./install.sh
```

User-level only; the script prints how to add the widget to a panel (or run it as a
standalone window with `plasmawindowed`) and how to uninstall.

## Clock-lock toggles — removed (v1.5.0)

Versions 1.1–1.4 of this fork carried an optional pair of switches (lock the card in P0,
pin across reboots) behind a scoped root helper, because holding P0 was the only thing
that made GL launches over the tunnel survivable on the reference system. It turned out
the lock was compensating for `NVreg_DynamicPowerManagement` being **silently 2** (a
distro modprobe file sorted after the override). With `=0` genuinely in effect, unlocked
launches stopped being fatal — so the toggles, the helper, the sudoers entry, the
systemd unit and the udev rule are gone, and the widget is read-only again with **no
privileged component at all**. If you still want a manual lock for a zero-Xid session,
the two `nvidia-smi` commands are in the runbook; the widget's telemetry will show P0.
Credit stands: locking clocks for tunnel stability was DamianKA1993's design choice
first, and it worked for the right reason on his hardware.

## License

MIT, same as upstream — see [LICENSE](LICENSE). Original applet copyright
DamianKA1993.
