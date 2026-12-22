# RTX 5070 Ti eGPU on CachyOS — Working Config & Rebuild Runbook (v2)

**System:** ASUS ROG Flow Z13 GZ302EA (Strix Halo) · CachyOS · kernel 7.2.0-1-cachyos
**eGPU:** RTX 5070 Ti (GB203, `10de:2c05`) in Razer Core X V2 (Intel JHL9480, `8086:5786`) over USB4
**Driver:** `open-gpu-kernel-modules` 610.57.04 + 6 patches (5 apnex base patches applied as-is, plus C5 rebased for 610)

Supersedes v1, which documented a hand-written `RmForceExternalGpu` patch. That patch is
obsolete — apnex's E1 replaces it with a proper fix.

---

## What works / what doesn't

**Works**
- eGPU auto-detected as external, no registry key needed
- Clean cold boot with enclosure attached, no manual rescan
- No Xid, no GSP heartbeat timeouts, no `RmInitAdapter failed`
- CUDA / compute
- PRIME render offload for individual apps
- **GL titles via PRIME offload — WITH clock locks held (adopted config, Aug 30).**
  Previously the ~75%-fatal workload; with the card pinned in P0 it has been stable in
  actual use: 8/8 clean launches, 1h+ sustained play, dmesg silent. Clock locking is
  now part of the standing stability configuration on this machine (pinned via the
  widget's clocklock helper), not an experiment.
  **Sep 5 revision:** that 8/8 was measured while `NVreg_DynamicPowerManagement` was
  silently 2 (see CORRECTION below). With DPM=0 actually in effect, **5 unlocked
  launches + hours of play = 0 fatal, 1 non-fatal `Xid 32`**. GL titles now work
  *without* the lock; the lock is optional belt-and-braces. See the gauntlet result.
- Monitor on the **laptop's** HDMI at 4K120 HDR 10-bit (via DSC), KWin on the AMD 8060S

**CURRENT CONFIGURATION (Aug 26, evening): full display stack loaded.**
`nvidia_drm` + `nvidia_modeset` load normally. `/etc/modprobe.d/99-nvidia-egpu.conf`
holds only the three NVreg options + `softdep nvidia post: nvidia-uvm`. No blacklists,
no EGL/Vulkan pins, no `KWIN_DRM_DEVICES`. Monitor on the laptop HDMI (AMD 8060S).
**CORRECTION (Sep 5): `NVreg_DynamicPowerManagement=0` was NEVER in effect.** The driver
reports `DynamicPowerManagement: 2` (`/proc/driver/nvidia/params`). A distro-shipped
modprobe file carries `options nvidia … NVreg_DynamicPowerManagement=0x02`, and because
letter-named files sort *after* `99-…` in modprobe.d, its value is passed last and wins
(kernel module params: last assignment wins). The patches README's "99- prefix matters"
advice is insufficient — the override file must sort after every letter-named file
(`zz-nvidia-egpu.conf`) or shadow the distro file by name in `/etc/modprobe.d`. In
addition NVIDIA's own `/usr/lib/udev/rules.d/71-nvidia.rules` sets the GPU's
`power/control=auto`, so the kernel is *permitted* to runtime-suspend the card
(`d3cold_allowed=1`); the driver's own view is `Runtime D3 status: Not supported` and the
card has never actually runtime-suspended (`runtime_suspended_time=0`), so the practical
effect so far is unknown — but every result in this runbook was obtained under DPM=2,
not 0. **Fix applied Sep 5:** override renamed to `zz-nvidia-egpu.conf`; udev rule now forces
the GPU + HDA function to `power/control=on` (verified `on` immediately, pre-reboot).
`DynamicPowerManagement: 0` takes effect at the next module load (reboot) — verify with
`grep DynamicPowerManagement /proc/driver/nvidia/params`. **VERIFIED Sep 5 after reboot:
`DynamicPowerManagement: 0`.** Visible driver-side difference: `/proc/driver/nvidia/gpus/<bdf>/power` now reports `Runtime D3 status: Disabled` (under DPM=2 it said `Not supported`); GPU and HDA function hold `power/control=on` via the udev pin (matched by vendor/class, so it followed the card to `63:00.0`). Every stability result after this point is under DPM=0;
earlier ones (clock-lock 8/8, sustained-play Xid 31, scanout re-test, all tally rows
before this one) were under DPM=2. Note the eGPU can enumerate on either USB4 domain
(`0-2` → GPU `03:00.0` via root port `00:01.1`, or `1-2` → GPU `63:00.0` via `00:01.2`),
so never hardcode the GPU's bus address — match by vendor/class (the udev rule does). Upstream context: NVIDIA/open-gpu-kernel-modules
#1228 / #1229 (same GZ302EA + Core X V2 host, RTX 5090).

**The hard compute-only block was tried and REVERTED.** For the record, since it works
and may be wanted later: `blacklist nvidia_drm` + `blacklist nvidia_modeset` alone are
INSUFFICIENT — kwin_wayland reaches the card through the GLVND EGL side door
(nvidia-modprobe loads nvidia_modeset by explicit name, bypassing blacklists; confirmed
via `fuser` showing kwin holding /dev/nvidia-modeset). Hard enforcement needs
`install nvidia_modeset /bin/false` + `install nvidia_drm /bin/false`, plus
`~/.config/environment.d/` pins `VK_DRIVER_FILES=/usr/share/vulkan/icd.d/radeon_icd.json`
and `__EGL_VENDOR_LIBRARY_FILENAMES=/usr/share/glvnd/egl_vendor.d/50_mesa.json`.
That configuration is the only one in which the display stack provably cannot touch the
card — but it also makes the card invisible to ALL Vulkan/GL apps (NVIDIA's Vulkan ICD
needs the blocked modeset device), which cost pcbview its GPU. Reverted for that reason.

**Evidence caveat on the "three triggers":** two of the three original kill triggers
(DPMS screen-wake; the ~10:53 soft-blacklist death) occurred while `pcie_ports=native`
was on the cmdline — the flag later proven to break MSI-X (see cmdline section). Those
two are contaminated evidence. Only the Sunday hotplug-probe Xid 79 and the pcbview
KPerfBoost crash are clean. A DPMS cycle on the clean cmdline was survived without
incident.

**API / phase stability rule (Aug 26, well supported):**
The failures are about *what phase of GPU work* happens over the tunnel, not which API:
- **Stable:** CUDA; Vulkan render-and-return (pcbview, hours); sustained GL once its
  context exists; SDDM rendering on the eGPU with a monitor plugged into it.
- **Fragile — state creation over the tunnel:** GL context creation via PRIME offload
  (`__NV_PRIME_RENDER_OFFLOAD=1 __GLX_VENDOR_LIBRARY_NAME=nvidia`) kills the card
  **~75% of launches** (Wolfenstein: The New Order, id Tech 5, GL-only, via Proton).
  Signature: `tmrGetTimeEx_GH100: Consistently Bad TimeLo value ffffffff` →
  `_kgspIsHeartbeatTimedOut` → `_kgspRpcRecvPoll: LibOS heartbeat timed out` → Xid 154.
  Window never appears; card dies at context creation. Same class: KWin hotplug device
  probe, `KPerfBoost` perf-state transitions.
- **Degraded — scanout from the card:** monitor plugged into the 5070 Ti sparkles even
  at SDDM (real-time DSC scanout over the tunnel), then dies at session start when KWin
  applies the full display config. Meanwhile the same card renders a game and hands
  finished buffers to the AMD compositor with **no sparkles** — so bulk data over the
  tunnel is clean; it's the display engine's real-time path that isn't.
  Practical rule: **the card is reliable as a render device, unreliable as a display
  device.** Untested idea: a conservative output profile (1080p60, no HDR, no VRR) may
  survive session start — would distinguish bandwidth from GSP-side failure.
  **Re-tested Sep 4 on BIOS 314 / kernel 7.2.3 / host_reset default / port-pin udev:**
  monitor moved directly to the 5070 Ti, KWin ran it as `HDMI-A-2` at 3840x2160@119.88
  + HDR + WCG (clock lock OFF; card at P0 from load). Clean for ~90 s with **no sparkles**
  — then sparkles, and the identical Aug 11 signature: `Xid 56` (display engine) at
  16:54:21 → `Xid 56` + **`Xid 31` MMU fault by `kwin_wayland`** at 16:55:14 →
  `Pageflip timed out! This is a bug in the nvidia-drm kernel driver` every second →
  `Flip event timeout on head 0` / `Lost display notification`. Escape that worked:
  physically moving the HDMI cable back to the laptop port *before* KWin wedged; KWin
  re-detected the monitor on amdgpu, the card stayed alive (nvidia-smi answered, P5).
  **Afterwards the card kept working for render offload with NO both-sides reset** — the
  driver never declared the GPU lost, so a display-path Xid 56/31 is survivable if the
  output is removed before that happens. First time a GPU-error episode ended without
  the recovery procedure. **Precision (from the journal):** zero Xids for the next 14 min
  of use; but `nvidia-modeset` was still wedged on the dead head — `Error while waiting
  for GPU progress` every 5 s from 17:09:33 once the session started shutting down — and
  the reboot's tunnel teardown then produced `Xid 79 GPU has fallen off the bus` +
  `detector_class=1` at 17:10:07 (reboot.target already queued that second). So: the
  *render* side survived; the *display-engine* side did not, and would have needed a
  reboot anyway. Expect a shutdown-time Xid 79 after any such episode; it's not a new loss.
  Snapshot: `~/egpu-scanout-20260904-165524.log`. **Verdict (Sep 6): the display limit is
  sustained scanout stability, NOT bandwidth — and 1080p60 is the stable ceiling.**
  Ladder test Sep 6 (clocks locked 2000-max/14001, DPM=0, eDP kept as fallback,
  `tools/egpu-display-test.sh` v2 which refuses to run unlocked and disables the output on
  mismatch/first Xid):
  - **1080p60 SDR: STABLE.** 12 min sustained motion, 0 Xid, 0 pageflip. First proof the
    cross-GPU real-time scanout path works at all on this host. Usable as a daily config.
  - **1440p60: not offered** by the test monitor over the eGPU HDMI (only 1440p120 exists).
  - **4K60 SDR: LIT CLEAN, then HARD-FROZE ~5 min into real load.** The modeset itself
    committed with zero kernel errors (contrast the Aug/Sep 4 attempts that sparkled
    immediately), so 4K60 is within link margin — 3840×2160×4 B×60 Hz ≈ 2.0 GB/s, ~52% of
    the 3.86 GB/s tunnel. It is sustained scanout that fails, not the initial mode. The
    freeze was a full hard lock (no journal Xid captured — journald died with it); reboot
    left the GPU off-bus behind a healthy tunnel (card GSP wedged, enclosure fine).
    Recovery: enclosure power-cycle (15 s) resets the card, then `echo 1 >
    /sys/bus/pci/devices/0000:62:00.0/rescan`; the laptop EC drain was NOT needed (that is
    only for when the *tunnel* is also dead — see [[z13-egpu-freeze-ec-recovery]]).
  - **1080p120 + HDR + VRR auto: STABLE.** 10 min sustained motion, 0 Xid (Sep 6, log
    `egpu-display-test-20260906-010518.log`). This clears refresh rate (120 Hz), HDR, and
    VRR-auto as the trigger — none of them is the cause.
  - 4K60 HDR and 1440p120 deliberately NOT run: 4K60 SDR already froze, and the stable runs
    isolate the variable without them.
  **Config confirmed (Sep 6, KWin supportInformation):** the compositor renders on the
  **AMD iGPU** (`OpenGL renderer: AMD Radeon 8060S Graphics`, radeonsi/Mesa); card0=nvidia
  drives `HDMI-A-2` as **scanout-only** (0%% render util, ~30 W). So the whole ladder is
  iGPU-rendered frames copied across the tunnel for the 5070 Ti to scan out — and the 4K60
  freeze happened with the card **compute-idle**. It is the tunnel scanout-copy path that
  hits the ceiling, not GPU load. Corollary: a game run in THIS config renders on the iGPU
  and gets iGPU performance — the card does no rendering. The untested alternative is a game
  rendered ON the 5070 Ti with the monitor also on it: finished 4K frames then never cross
  the tunnel (only assets/commands do), so it may survive 4K where iGPU-render->eGPU-scanout
  froze. That is a separate test worth running before concluding the card can't be a 4K
  gaming display.
  **Refined verdict (Sep 6): the trigger is pixel THROUGHPUT on the real-time scanout path,
  not resolution/refresh/HDR/VRR per se.** Stable: 1080p60 (~0.5 GB/s), 1080p120+HDR
  (~1.2 GB/s). Freezes: 4K60 (~2.0 GB/s). The boundary sits ~1.2-2.0 GB/s — far below the
  3.86 GB/s the tunnel does for BULK copies, because the display engine's latency-sensitive
  real-time path has a much lower usable ceiling than render-and-hand-off. Practical: any
  1080p mode (incl. 120 Hz + HDR) is usable as a daily eGPU display; 4K is not.
  So: 1080p60 SDR is safe and usable; anything at 4K hard-freezes under load on this host.
  Do not attach a 4K display to the eGPU for real use. The old blanket "do not attach a
  display" is now narrowed to "4K scanout under load is the failing case."
  **Bandwidth hypothesis (Sep 5) — quantitative:** with KWin compositing on the AMD iGPU
  and the monitor on the eGPU, every frame crosses the tunnel to the card that scans it
  out: 3840×2160×4 B×120 Hz ≈ **4.0 GB/s**, above the measured **~2.8 GB/s** tunnel
  ceiling (`nvbandwidth`). 4K60 ≈ 2.0 GB/s (marginal), 1440p120 ≈ 1.8 GB/s, 1080p60 ≈
  0.5 GB/s. Fits the signature (late frames → pageflip timeouts; GPU faults on imported
  host buffers → `Xid 31 FAULT_PDE` by kwin_wayland) and the "clean until something
  animates" honeymoon (KWin only pushes frames on damage). Games are fine because
  finished frames flow the *other* way at game rates. **Measured Sep 4 (GPU-PCIe-Test v3.0, Vulkan, 256 MB copies):** CPU→GPU 2.37 GB/s,
  GPU→CPU 2.35 GB/s, bidirectional 3.44 GB/s — "94% of Thunderbolt 3"; use **2.37 GB/s
  host→GPU** as the ceiling for display copies. Shares: 1080p60 21%, 1440p60 37%,
  1080p120 42%, 1440p120 75%, 4K60 85% (too tight), 4K120 168%. The widget's PCIe line
  (nvidia-smi dmon TLP counters) over-reads ~2× versus measured payload — an activity
  indicator, not a measurement.
  **Revised Sep 5 — the 2.37 GB/s figure was contended.** Re-measured with GPU-PCIe-Test
  v3.4.1 (UI rendered on the iGPU, native Wayland — the tester'"'"'s own window no longer
  competing on the eGPU): **GPU→CPU 3.91 GB/s, CPU→GPU 3.86 GB/s, bidirectional 5.96
  GB/s**, two identical runs, zero Xids. That is the 32 Gbps PCIe-tunnel allocation of a
  40 Gbps USB4 link (~4.0 GB/s cap) — the tunnel is *not* TB3-class after all. Use **3.86
  GB/s host→GPU** as the display-copy ceiling. Revised shares: 1080p60 13%, 1440p60 23%,
  1080p120 26%, 1440p120 46%, **4K60 52% (now plausible)**, 4K120 104% (still over).
  Lesson: any bandwidth number taken while something else was rendering on the eGPU
  (including the benchmark'"'"'s own GUI) understates the tunnel. Prediction: 1080p60 SDR works;
  4K120 never will in this topology. Likely what #1229's reporter does differently: a
  lower mode, or KWin rendering *on* the 5090 (no per-frame copy) — ask them.
- Workarounds for GL titles: Zink (`MESA_LOADER_DRIVER_OVERRIDE=zink GALLIUM_DRIVER=zink`,
  drop `__GLX_VENDOR_LIBRARY_NAME`) routes GL through Vulkan — untested; or just run
  older GL titles on the 8060S, which handles them easily.
- **Fragile — MMU fault during sustained play (NEW, Sep 1, distinct from the launch
  killer):** a title that launched clean and ran **over an hour** died mid-session with
  `Xid 31 … MMU Fault: ENGINE GR_HOST0 HUBCLIENT_ESC0 faulted @ 0x100_00000000 …
  FAULT_PDE ACCESS_TYPE_VIRT_READ` (Wolfenstein: TNO). ~1 h later the driver declared the
  GPU lost (`cleanupGpuLostStateAtomic: GPU 0 lost via detector_class=0`, then Xid 154 /
  PF FLR). This is **not** the P-state context-creation death — it is a virtual-memory
  page fault deep into a running render, a different and much rarer failure class (same
  Xid 31 MMU-fault family seen on the scanout path). **Clocks were OFF for this run**, so
  it does not undercut the clock-lock result, but it also is not yet known whether locks
  help here — locking targets P-state transitions, and a mid-render MMU fault may be
  independent of clocks. Open test: a full locked long-session (P0 held) to see whether
  this fault recurs. C5 contained it cleanly (single detector_class line, no dead-bus
  cascade, no cgroup/D-state wedge). Recovery notes for this one: see the soft-loss
  procedure below — the device kept answering config reads (soft loss), and unplugging the
  cable with `nvidia_drm` still loaded froze the display (KWin held the DRM node).

**Clock-lock mitigation for the GL-context-creation killer (Aug 30 — CONFIRMED, 8/8):**
Pinning the card in P0 so the fragile phase never crosses a P-state transition:
```
sudo nvidia-smi --lock-gpu-clocks=2000,3210 && sudo nvidia-smi --lock-memory-clocks=14001,14001
```
(3210/14001 = this card's max clocks; query with `--query-gpu=clocks.max.graphics,clocks.max.memory`.)
With locks held, Wolfenstein: TNO launched clean **8 times consecutively** plus over an
hour of sustained play — at the ~25% baseline survival rate, 8/8 is p≈1.5e-5 by chance.
dmesg fully silent throughout: no Xid, no heartbeat, and **no C3 transient-retry lines
either** — the failure window is not being entered, not merely survived, which is exactly
what the P-state-transition theory predicts. This upgrades the phase-stability rule: the
fragile phase is state creation *across a P-state transition*; hold the card in P0 and
GL context creation over the tunnel is safe. Cost: idle draw 10.6 W → 30.6 W (card held in P0, VRAM at full clock); load
behaviour unchanged. Locks do NOT persist across driver reload/reboot and die with any
GPU loss — reapply before each trial session (verify with `pstate` = P0). Do not enable
nvidia-persistenced to keep them — it blocks the `modprobe -r` the recovery procedure
needs. If the tally keeps holding, the ergonomic endgame is a per-game wrapper:
lock → launch → reset (`--reset-gpu-clocks --reset-memory-clocks`) on exit.

**Unlocked-launch gauntlet under DPM=0 (Sep 5, in progress):** with
`NVreg_DynamicPowerManagement=0` finally in effect (see CORRECTION above), testing whether
the clock lock is still required. Launch 1 (Wolfenstein: TNO, P8 unlocked, Proton):
**`Xid 32`** (invalid/corrupted push buffer stream, pid = the game, channel 0x20) 16 s
after launch — a corrupted command stream during the P8→P0 ramp. Different and milder
than the old launch killer: no `BadTimeLo`, no GSP heartbeat timeout, no Xid 154, no GPU
loss; **the game came up and played fine** — the Xid 32 was non-fatal to both the app and the card (nvidia-smi fine, P8 afterwards). Only one Xid this boot.
**Result (Sep 5, one 5 h boot, card unlocked throughout, verified P8/300 MHz at idle):**
~5 distinct Proton launches (17:20, 17:30, 17:39, 21:36, 21:50 — Wolfenstein: TNO
sessions plus a GPU benchmark), hours of play. **Exactly one Xid the whole boot** — the
non-fatal `Xid 32` above. No `Xid 154`, no heartbeat timeout, no GPU loss, no
sustained-play `Xid 31`. Against the ~75%-fatal launch baseline, five clean unlocked
launches is p≈0.001 by chance. **Conclusion: the DPM=2 misconfiguration was a major
driver of the launch killer; DPM=0 (properly in effect) removes the *fatal* outcome. The
clock lock was compensating for it.** The residual `Xid 32` shows the tunnel still glitches
across the P8→P0 ramp, so the lock remains a legitimate belt-and-braces for a zero-Xid
session (at its ~20 W idle cost) — but it is no longer *required* to game. Standing
config: **DPM=0 mandatory; clock lock optional.** The Aug 30 "8/8 with locks" result
stands as a valid observation under DPM=2; it should not be read as "locks are the fix".
**Counter-evidence (Sep 4, 23:41, same 5 h boot, DPM=0, unlocked):** running the latest
build of the GPU-PCIe-Test tool (Vulkan DMA bandwidth/latency loops, 256 MB copies,
"CPU round-trip" latency method) produced the **original GSP death**:
`GSP_LOCKDOWN_NOTICE` → `tmrGetTimeEx_GH100: Consistently Bad TimeLo value ffffffff` →
`_kgspIsHeartbeatTimedOut` → `LibOS heartbeat timed out` → `Xid 154 (PF FLR)` → teardown
asserts. Soft loss (device answers config reads, tunnel `link=usb4`, no IO_PAGE_FAULT, no
D-state). So DPM=0 made **game launches** survivable (5/5 + hours of play), but a
DMA-hammering test app still reached the GSP-hang class. The hazard is reduced, not
eliminated; whether the clock lock would have prevented this run is unknown (it was off).
Precursors in the log: the tester (`AppRun`) threw `Xid 32` (corrupted pushbuffer) at 23:32:10 on an earlier run and again at 23:40:45, five seconds after this run started; the GSP heartbeat died 72 s later. C5 contained it (`cleanupGpuLostStateAtomic: GPU 0 lost via detector_class=0`, single line) and its known cosmetic `nvidia_dev_put` refcount WARN (nv.c:5361) fired in the app's teardown. Log: `~/egpu-gsp-loss-20260904-234430.log`. Practical rule: PCIe stress testers are the
riskiest workload on this tunnel — lock clocks before running one, or expect a reset.
**Deterministic reproducer found (Sep 4, 23:49, fresh boot after the both-sides reset,
clean attach at 19.3 s):** merely *opening* GPU-PCIe-Test 3.4.0 — no benchmark started —
produced `Xid 32` on its channel **5 s after launch** (pid = `AppRun`, identical method
words `8006006c`/`8006005c` as the two hits the night before). The app's Vulkan device is
lost (its GPU list goes empty — looks like "the 5070 Ti is gone"), but the driver and card
survive: `nvidia-smi` answers, config reads answer, other clients work. So the tool's
startup path does something — a probe/warm-up transfer or timestamp query during device
creation — that corrupts a command stream over the tunnel every time. Same
"state creation across the tunnel" phase as the GL launch killer; under DPM=0 it stays a
channel error unless something (the full benchmark last night) escalates it to a GSP
heartbeat loss. **Identified (Sep 4/5):** not a startup probe at all. The clean v3.0 run and the faulting
3.4.0 runs execute the same GUI code; the difference is the binary. The 3.4.0 **AppImage
bundles GLFW 3.3.6 built X11-only** (no Wayland symbols), so its window is an **XWayland
client** while the GUI renders on the eGPU (`InitVulkan` picks the first *discrete* GPU
for the UI) — every frame is presented through Xwayland'"'"'s cross-GPU buffer sharing.
The v3.0 binary used the system GLFW 3.5.1 with native Wayland, where KWin imports the
NVIDIA dma-buf directly, and ran a full benchmark with zero Xids. So the reproducer is
"eGPU-rendered window presented via XWayland" — the same imported-buffer-across-the-tunnel
family as the monitor-on-eGPU Xid 31/56 failure, at window scale. `vulkaninfo` (no
window) doesn'"'"'t trigger it. A/B prepared: the AppImage extracted with its bundled GLFW
removed (`~/Downloads/gpu-pcie-test-3.4.0-sysglfw/squashfs-root/AppRun`) runs native
Wayland; the v3.0 binary forced to X11 (`WAYLAND_DISPLAY= ~/Downloads/gpu-pcie-test-vulkan`)
should reproduce. Fix for the tool: ship a Wayland-capable GLFW (≥3.4) in the AppImage,
and/or render the GUI on the *integrated* GPU when the benchmark target is a tunneled eGPU.
**Sep 5 evening: the widget's lock/pin toggles and the root helper (sudoers entry,
`egpu-clocklock.service`, its udev rule) were removed** — the widget is read-only again.
**Gotcha (Sep 5):** the clock-lock uninstaller did `rm -rf /etc/blackwell-egpu`, which also
deleted the pacman hook's config that lived there. The hook config now lives at
`/etc/nvidia-egpu-rebuild.conf` (own file, nothing else touches it); after any such
cleanup re-run `sudo bash pacman-hook/install-hook.sh`, then `sudo nvidia-egpu-rebuild`
must report "already installed -- nothing to do" — otherwise the next kernel update boots
driverless.
**Gotcha:** the clock-lock uninstaller did `rm -rf /etc/blackwell-egpu`, which also deleted
the pacman hook's `rebuild.conf` (same directory). After removing the helper, re-run
`sudo bash pacman-hook/install-hook.sh` — otherwise the next kernel update fails with
"rebuild.conf missing" and boots driverless.
Manual lock, if ever wanted for a zero-Xid session:
`sudo nvidia-smi --lock-gpu-clocks=2000,3210 && sudo nvidia-smi --lock-memory-clocks=14001,14001`
(reset with `--reset-gpu-clocks --reset-memory-clocks`).

**Recovery procedure after ANY GPU death.** A host reboot alone does NOT reset the card
(enclosure keeps it powered; wedged GSP persists). An enclosure power-cycle alone does NOT
clear the host (driver reuses stale state → AMD-Vi IO_PAGE_FAULT storm at re-probe,
repeating identical addresses). BOTH sides must reset — but **the ORDER depends on
whether it is a soft or hard loss.** Decide first:

```
setpci -s <gpu-addr> VENDOR_ID     # e.g. 03:00.0
```
- Returns `10de` (device still answers config reads, no fault storm in dmesg) = **SOFT
  loss** — the tunnel stays `authorized`, device still in lspci, only driver-side state
  died (`nvidia-smi` reports no devices).
- Returns `ffff`, or dmesg is storming `IO_PAGE_FAULT` = **HARD loss / faulting device.**

**SOFT loss — unload modules BEFORE unplugging (corrected Sep 1, learned the hard way):**
1. Quit the app holding the GPU (the game window).
2. `sudo fuser -k /dev/nvidia*` if anything still holds it.
3. `sudo modprobe -r nvidia_drm nvidia_modeset nvidia_uvm nvidia` — unload the DRM node
   FIRST, while the device is on the bus but no longer faulting. This releases KWin's
   handle cleanly. (Module busy = something still holds it; find with `fuser`, don't force.)
4. THEN unplug the TB cable.
5. Enclosure power switch off, 15 s, on.
6. Replug; module autoloads on attach; verify `external GPU detected`, no Xid.
   **If you cannot close every holder** (`fuser -v /dev/nvidia*` — e.g. an Electron app
   you are working in, or anything you'd rather not kill), the unload will fail (`nvidia`
   stays busy). Use the **reboot both-sides reset** instead: reboot the laptop; while it is
   down, enclosure power switch off ≥15 s then on; boot with the cable attached. A host
   reboot alone does NOT reset a wedged GSP — the enclosure cycle is the part that matters.
   Expect benign shutdown-time noise (`Xid 79` / `detector_class` as the tunnel tears down).
   **Why this order:** with `nvidia_drm` loaded, KWin holds the card's DRM node open as a
   *secondary* device even though it composits on the AMD 8060S. Pulling the cable first
   rips that node out from under the compositor → **both displays freeze** (OS stays
   responsive underneath; hard power-off required). Confirmed Sep 1.

**HARD loss / faulting device — cable OUT first (original order):**
1. Unplug the TB cable FIRST (device off the bus).
2. THEN `sudo modprobe -r nvidia_uvm nvidia` — instant with the device gone.
   **NEVER rmmod while a faulting device is on the bus** — teardown wedges in-kernel and
   freezes the session.
3. Enclosure power switch off, 15 s, on.
4. Replug cable; module autoloads on attach; verify no IO_PAGE_FAULT in dmesg.

Also **NEVER** `echo 1 > .../remove` + rescan on a device the compositor holds open —
even "holds but not rendering." It freezes KWin. (Frozen sessions prove all these rules.)

Note: PCIe-layer AER visibility for soft losses was only ever obtained under
`pcie_ports=native`, which is removed — losses are silent at the PCIe layer again, and
that is the accepted trade.

**Separate issue — external display goes dark after DPMS off (amdgpu, NOT the eGPU).**
The monitor is on the laptop HDMI driven by the AMD iGPU; this has nothing to do with
the 5070 Ti. Signature at the moment it goes dark:
`amdgpu 0000:c4:00.0: [drm] enabling link 1 failed: 19` (-ENODEV) — the DPMS *re-enable*
fast path fails link training and does not retry, so input never wakes it. Opening the
folio (or any udev event) forces powerdevil/libddcutil full display redetection, which
retrains from scratch and succeeds. Keyboard-driven equivalent workaround:
`kscreen-doctor output.HDMI-A-1.disable && sleep 2 && kscreen-doctor output.HDMI-A-1.enable`
Hypothesis under test: the link is marginal because 4K120 + HDR + VRR on an HDMI **2.0**
cable requires DSC and sits at the bandwidth ceiling, so the fast re-enable fails where a
cold train succeeds.
**Sep 4 event — the picture changed.** Dark after DPMS again, but this time: (1) the kernel
logged **nothing** — no `enabling link 1 failed`; (2) powerdevil's libddcutil display
redetection ran at 08:27 (`Display redetection finished`) and did **not** recover it;
(3) `kscreen-doctor output.HDMI-A-1.disable/enable` at 08:30 did recover it — kernel showed
a fresh modeset with `HDR SB:` infoframes. So the failure is not (only) amdgpu link
training, and the "any udev event fixes it" rule is not reliable. Monitor EDID
(edid-decode, LG GSM/49352): FRL max **6 Gbps × 4 lanes = 24 Gbps**, **DSC 1.2a**, VRR
40–120 Hz, 10/12-bit deep color. 4K120 10-bit HDR needs ~40 Gbps uncompressed → the link
is FRL+DSC, i.e. the most fragile wake negotiation. Active profile at the time: 4K120,
HDR on, WCG on, VRR Never (the Aug 26 "4K60 test" turns out to live in a *different*
lid-state entry of `kwinoutputconfig.json`, so it was never actually in effect here).
Controlled repro is available — no need to wait for idle blanking:
`kscreen-doctor --dpms off` then wake with input. Ladder, one variable per step:
(a) reproduce at 4K120+HDR; (b) HDR off (`kscreen-doctor output.HDMI-A-1.hdr.disable`),
same mode; (c) 4K120 SDR → 4K60 SDR; (d) 1080p60. If (d) still fails → amdgpu/KWin DPMS
bug independent of bandwidth; if it survives from (b) on → HDR re-enable on wake is the
trigger; if only (c)/(d) survive → FRL/DSC bandwidth margin.
**Ladder result (Sep 4): more stable at lower resolution/refresh** — i.e. bandwidth sets
the margin. Refined from recollection (not re-verified): with IPS still enabled, **4K120
+ HDR failed; 4K120 HDR-off passed; 4K60 passed.** Since 4K120 8-bit is still above the
sink's 24 Gbps FRL ceiling (same FRL+DSC link class as the HDR mode), the discriminator
is the HDR/10-bpc configuration, not bandwidth — the IPS exit fails to re-lock the link
when HDR metadata / deep color is active. **But the decisive control is Windows on the same host + same monitor + same
cable: never fails.** A second monitor/cable at work fails the same way on Linux and never
did on Windows. Cable and monitor are exonerated; this is Linux's DPMS re-enable path.
**Upstream context (Sep 4, corrected after digging):**
- Display core: **DCN 3.5.1**, DC v3.2.384, DMUB 0x09004E00. The HDMI port is behind a
  **DP-to-HDMI FRL PCON** (`[drm] DP-HDMI FRL PCON supported`) — FRL training happens in
  the converter, driven over DPCD. The work monitor goes through the same PCON.
- HDMI FRL+DSC support in amdgpu is new in 7.2 (series "HDMI FRL and DSC Support for
  amdgpu", May 2026) — relevant, but NOT the whole story:
- A 6.18-era regression, commit 3471b9a31ce3 "drm/amd/display: Rework HDMI data channel
  reads" (SCDC/scrambling init skipped → LG sink "No Signal" after power-cycle, 7900XTX),
  was **fixed** by "drm/amd/display: Improve HDMI info retrieval"; the running module
  already carries the fix's `skip_scdc_overwrite` path, so that one is likely not ours.
- **Still open and the closest match:** "External HDMI monitor fails to wake up from
  DPMS/consoleblank since kernel 6.18" (amd-gfx, Jan 2026) — Radeon 880M/890M, i.e.
  **DCN 3.5 like this machine**, external HDMI dark after DPMS while eDP resumes, 6.17
  fine. Alex Deucher asked for a bisect + gitlab ticket; none visible. No bisect done.
- DCN 3.5 has **IPS (idle power states)**, which engages precisely when displays blank.
  Prime suspect for the APU-specific variant. Testable with one documented flag.

**Decisive test ladder (cmdline, one reboot each, then `kscreen-doctor --dpms off` + wake
at 4K120/HDR):**
1. `amdgpu.dcdebugmask=0x800` (DC_DISABLE_IPS). Survives → IPS exit path is the bug.
2. else `amdgpu.dcdebugmask=0x4` (DC_DISABLE_DSC) — forces non-DSC link; if the driver
   then can't do 4K120 10-bit, that itself narrows it to the DSC/FRL re-enable path.
3. else it's PCON FRL re-training on re-enable — report as such.
(Bit values from `enum DC_DEBUG_MASK`, drivers/gpu/drm/amd/include/amd_shared.h.)
Runtime check of IPS state (root): `cat /sys/kernel/debug/dri/1/amdgpu_dm_ips_status`.
**Step 1 result (Sep 4): CONFIRMED — 6/6 clean wakes at 4K120 + HDR with IPS disabled.**
With `amdgpu.dcdebugmask=0x800` on the cmdline (`dcdebugmask=2048`;
`amdgpu_dm_ips_status` shows `IPS config: 1` = DMUB_IPS_DISABLE_ALL and all IPS
entry/exit counts 0), the deterministic repro that previously failed at this mode passed
once by hand and then 5/5 in a scripted run (`dpms-cycle.sh`, log
`~/dpms-cycle-20260904-1112.log`). **Re-validated Sep 7 at full-rate FRL** (10-bit BT2020 RGB, after
`dcfeaturemask=0x402` — the Sep 4 runs were unknowingly on the 8-bit 4:2:0 link): **5/5**,
log `~/dpms-cycle-20260907-1020.log`. The IPS fix holds on the heavier link. **Mechanism: DCN 3.5.1 IPS entry during DPMS-off with
an exit path that does not bring the PCON-attached HDMI link back**, while eDP recovers
and the driver logs nothing. **`0x800` is now standing config.** Cost: the iGPU display
core skips its idle power states — roughly a few hundred mW to ~1 W at idle, no
functional loss. Meta+Shift+D rescue stays as belt-and-braces. Steps 2/3 of the ladder
are moot. This also retro-explains every earlier clue: Windows fine (different IPS exit
handling), eDP fine (different link), lower modes more tolerant (cheaper re-lock), no
kernel error (driver believes the exit succeeded).
Side note seen on the same boot: the external display stayed dark on the **plasmalogin**
greeter (Plasma's login manager; its own KWin runs as user `plasmalogin`) and only lit
after login. Diagnosed with `greeter-display-diag.sh`: the greeter's KWin *did* detect and
configure HDMI-A-1 (its `/var/lib/plasmalogin/.config/kwinoutputconfig.json` holds the LG
at 3840x2160@120, HDR off) and logged **no** output errors for the whole greeter phase;
the only error is `atomic commit failed: Permission denied` at login = losing DRM master
to the user session, expected. So it's the same silent-failure class at *first light-up*
of a 4K120 FRL/DSC link, not IPS (which was already disabled on that boot). Cosmetic.
If it recurs: `sudo bash ~/Downloads/greeter-hdmi-4k60.sh` pins the greeter's LG entry to
3840x2160@60 (backs up the file first); the user session keeps its own 4K120/HDR config.
Schema note: outputs in `kwinoutputconfig.json` are keyed by `connectorName` +
`edidIdentifier`/`edidHash`/`uuid`, `mode.refreshRate` is in mHz — the "4K60" entry in
the user config belongs to a different (office, `YCT 23201`) monitor, which is why the Aug
26 "4K60 test" on the LG never actually took effect.

Report target: gitlab.freedesktop.org/drm/amd (draft in `docs/dpms-wake-bug-report.md`),
citing the 890M thread as the same bug on DCN 3.5. Mitigation in place: **Meta+Shift+D**
runs `~/.local/bin/display-rescue` (disable/enable every connected external output → full
modeset). Registered via KGlobalAccel DBus (`doRegister` + `setShortcut`, key int
0x12000044 = Meta+Shift+D); on Plasma 6.7 the shortcut daemon lives inside kwin_wayland. **Test in flight (from Aug 26 evening): dropped to 4K60**, HDR and
VRR left on, one variable. If stable for a few days → bandwidth confirmed → fix is a
certified 48 Gbps HDMI 2.1 cable, then 120 Hz + HDR can come back. If still dark at
60 Hz → drop VRR, then HDR. If none help, it's the amdgpu fast-path bug alone, which is
worth reporting upstream (amdgpu is actively maintained, unlike the rest of this stack).
kwin_wayland held DRM state on the card ~10h overnight with zero Xid after a cold-boot-present
attach. The fragile case remains hotplug-attach into a live session (Xid 79 on Aug 24). If
instability returns, re-add to `/etc/modprobe.d/99-nvidia-egpu.conf`:
`blacklist nvidia_drm`, `blacklist nvidia_modeset`, `softdep nvidia post: nvidia-uvm` — and set
`VK_DRIVER_FILES=/usr/share/vulkan/icd.d/radeon_icd.json` (note: NOT *.x86_64.json on CachyOS)
so Vulkan apps present via AMD.

**Does NOT work**
- **Driving the KDE/Wayland desktop from the eGPU.** Sparkles and blanking, reproducible.
  Tested against stock driver, a hand-written detection patch, and apnex's 5-patch set.
  Not a cable issue — the same short cable is stable on the AMD iGPU at the same mode.
  apnex runs compute-only and blacklists `nvidia_drm`/`nvidia_modeset`.
  **Correction (Aug 30):** display over a USB4 tunnel on Blackwell + Linux is NOT
  universally broken — DamianKA1993 reports working scanout on his Ryzen mini PC +
  AORUS 5060 Ti AI BOX driving a 2560x1080 ultrawide plugged into the enclosure (AAA
  gaming, CachyOS forum). That is (a) a different AMD USB4 host, and (b) ~1080p-class
  bandwidth. So the GZ302EA scanout failure is likely host-platform-specific (consistent
  with the stale-MPIO finding in the firmware analysis) rather than GSP-universal — and
  it raises the odds on the still-untested conservative profile (1080p60, no HDR/VRR)
  from open item 4.

**Cold-boot USB4 tunnel — VERDICT (Aug 25): unfixable locally, live with the replug.**
Symptom: at cold boot with enclosure attached, both NHIs register (domain0/domain1) but no
child device (`0-2`) appears; boltctl shows `disconnected`; `NVRM: No NVIDIA GPU found`.
~70% failure rate matches the upstream-documented AMD USB4 gap. Established tonight:
- Software replug does NOT work: unbind/rebind of both NHIs
  (`/sys/bus/pci/drivers/thunderbolt/unbind` → `bind` on c6:00.5/.6) leaves the device
  `disconnected`. The failure is below driver probe — USB4 CM/PHY level.
- `host_reset` removal didn't fix it; `pcie_ports=native` didn't fix it; hvico's rescan
  service can't fix it (it waits for a PCI device that never appears); no config does.
- Physical replug: 100% success all week. That's the workaround. Boot attached anyway
  (~30% it just works), replug when nvidia-smi says no.
Reference repos with the same hardware shape (none fix the cold-boot case):
apnex/nvidia-driver-injector (the patch set), hvico/Razer-Core-v2-Linux-Fix (GZ302EA +
Core X V2, but Ampere + proprietary driver — its `NVreg_EnableGpuFirmware=0` fix is a
NO-OP on Blackwell/open modules), cpburnz gist (Strix Halo + Core X V2, headless),
DamianKA1993/blackwell-egpu-manager (CachyOS/Plasma 6/Blackwell state-manager applet +
udev rules; stock modules, no driver patches; its Mode 4 removes the iGPU from the PCI
tree at runtime — do NOT use that on this machine, same operation class that froze the
session twice).
Real fixes to watch: kernel "thunderbolt: Fix PCIe device enumeration with delayed rescan"
(AceLan/Westerberg/Limonciello, Jan–Feb 2026) landing in a CachyOS kernel; ASUS GZ302EA
BIOS update (Minisforum shipped a TB fix for the same platform generation in their 1.05).

**Cold-boot tally since kernel 7.2.2 / BIOS 314** (enclosure attached at power-on;
"success" = child router `N-2` appears and `external GPU detected` without a replug).
The ~70% failure figure above was measured on kernel 7.2.0 + BIOS 311 — re-baseline here:

| Date | Kernel | BIOS | Result | Notes |
|---|---|---|---|---|
| Aug 30 14:19 | 7.2.2 | 311 | success | tunnel up, card enumerated (driverless boot, see kernel-update trap) |
| Sep 3 11:06 | 7.2.2 | 311 | success | `thunderbolt 0-2: Razer Core X V2` 6 s after USB init — firmware-prebuilt tunnel preserved by `host_reset=0` |
| Sep 3 13:19 | 7.2.2 | **314** | FAIL | first boot after the flash (settings reset) — contaminated sample; `usb4_port link=none`, USB3 fallback |
| Sep 3 13:5x | 7.2.2 | 314 | **success** | **first boot with `host_reset=1`** (flag removed from cmdline). Firmware had prebuilt the tunnel; the reset tore it down at 7.25 s (`pciehp Link Down`), router back at 7.52 s, PCIe `Link Up` at 18.3 s, `external GPU detected` at 19.65 s. **Rebuild cost ≈ 12 s**, not the ~58 s measured in August. Does not yet prove the reset rescues a `link=none` boot — needs a sample where firmware left the port in USB3 fallback. |
| Sep 3 (2nd) | 7.2.2 | 314 | **success** | `host_reset=1`, same shape: firmware-prebuilt tunnel reset at 7.37 s, `Link Up` 18.8 s, GPU 20.1 s, no Xid. Still no fallback sample. Note: 2/2 firmware-prebuilt on 314 vs. ~30% on 311 — small n, but consistent with the MPIO bump helping firmware-side link bring-up. |
| Sep 4 15:4x | **7.2.3** | 314 | **success** | First boot on a NEW kernel: the pacman hook rebuilt the patched modules in-transaction (39 s build, LLVM flags auto-detected), so the boot had a driver. Firmware-prebuilt tunnel reset at 7.13 s, `Link Up` 18.2 s, GPU 19.5 s, no Xid. External display lit on the greeter this time (the Sep 4 morning dark-greeter was a one-off so far). Tally with `host_reset` default: **3/3**. |
| Sep 5 | 7.2.3 | 314 | success, **late** | Experiment: `pcie_port_pm=off` REMOVED. Reset at 7.07 s, router 7.34 s — then root port `00:01.1` runtime-suspended (337.5 s in D3) and the PCIe tunnel only came up at **344.7 s, 3 s after login**; GPU at 347 s. No link drop afterwards (August symptom gone). Verdict: port PM must stay off for the two tunnel root ports — narrow udev pin adopted, pending validation. |
| Sep 5 (2nd) | 7.2.3 | 314 | **success** | `pcie_port_pm` default + udev pin on `00:01.1/.2`: reset 7.03 s, `Link Up` 18.22 s, GPU 19.55 s, login 90 s. `00:01.1` suspended 0 ms. **Pin validated; global flag retired.** Unaided cold boots with `host_reset` default: 5/5 (one late, explained). |
| Sep 5 (3rd) | 7.2.3 | 314 | **success** | First boot with **DPM=0 actually in effect** + GPU `power/control=on` pin. Enclosure came up on domain **1** (`1-2`, root port `00:01.2`, GPU `63:00.0` — cable moved to the laptop's other USB4 port), proving the udev pin covers both tunnel ports and the GPU rule follows the card; no firmware-prebuilt tunnel this time (no `Link Down`), kernel CM built it fresh: router 6.49 s, `Link Up` 17.16 s, GPU 18.73 s, login 34.5 s. 6/6. |
| Sep 5 16:49 | 7.2.3 | 314 | success | blackwell-egpu-manager test, root-port pin and DPM=0 file moved aside: `00:01.2` runtime-suspended at boot, tunnel `Link Up` ~30 s wall, GPU bound at +1 s, then the manager's udev rule detached the tree (clean, 0 Xid). Same shape 15:33 and 16:52 — 3/3 for the day, see the manager section. |

Keep adding rows. Two clean successes on 7.2.2/311 already look better than the old
~30%; whether 314 helps or hurts needs several uncontaminated boots.

**Failure fingerprint, sharpened (Sep 3):** on the failed boot the enclosure's *USB*
devices enumerated normally on the xHCI (`Razer Core X V2` HID at `usb 5-1.4`), Type-C
`port0` showed a partner sourcing power, and both host routers reported
`usb4_portN/link = none`. I.e. the cable came up as plain **USB 3.x fallback** — the
USB4 link itself was never negotiated, so there was no router to enumerate and nothing for
the PCI layer to see. This is the same shape as Framework's PI-regression report
("degrades from USB4 to USB3.2"). Diagnostic one-liner:
`for p in /sys/bus/thunderbolt/devices/*-0/usb4_port*; do echo $p $(cat $p/link); done`
→ `none` with the enclosure's USB gear visible in `lsusb` = USB3 fallback.

**Two distinct "no child router at cold boot" mechanisms are now catalogued** (both
invisible to PCI-layer udev rules, both look the same from `boltctl`):
1. **Intel (DamianKA1993, Tiger Lake, Sep 5):** the Thunderbolt root ports
   (`0000:00:07.*`) start runtime-suspended (D3), so the host controller never attempts
   the tunnel. Fix: runtime-resume them — `echo 1 > /sys/bus/pci/devices/0000:00:*/rescan`
   (a rescan runtime-resumes the bridge), then a global rescan. Diagnostic:
   `cat /sys/bus/pci/devices/0000:00:0*/power/runtime_status` → `suspended`.
2. **AMD GZ302EA (this machine):** root ports are never suspended (`pcie_port_pm=off`),
   both NHIs are bound, but the USB4 **link** was never negotiated — `usb4_port link=none`
   with the enclosure's USB gear enumerated (USB3 fallback). A rescan cannot fix this;
   only a host-router reset (`thunderbolt.host_reset` default) or a physical replug
   renegotiates the link. Diagnostic: the `usb4_port*/link` one-liner below.
Classify first, then pick the fix — the two are not interchangeable. Verified Sep 5 on the
GZ302EA: every `0000:00:*` device reports `runtime_status=active` with `power/control=on`
(`pcie_port_pm=off` in effect), so the Intel root-port wake loop is a guaranteed no-op
here — and its trailing bare `/sys/bus/pci/rescan` is the operation this runbook warns
about for stale tunnel devices (re-add without bridge-window resize → `BAR0 is 0M`).

**Hypothesis under test:** `thunderbolt.host_reset=0` makes the kernel *skip* the host
router reset at probe, so a port that firmware left in USB3 fallback is never
renegotiated. `host_reset=1` (the default) resets the router and re-runs link
negotiation — potentially a software fix for the cold-boot lottery at the cost of the
~58 s rebuild on boots where firmware had already built a tunnel.
**Cannot be tested at runtime:** `/sys/module/thunderbolt/parameters/host_reset` is
read-only (0444) and the module is pinned by `typec` (UCSI), so reloading it means
tearing down Type-C/PD management — not worth it. The test is a cmdline change:
drop `thunderbolt.host_reset=0` from `/etc/default/limine`, `sudo limine-update`, then
tally cold boots with the enclosure attached. Reversible; worst case is the ~58 s
tunnel rebuild on boots that would have worked anyway.

**Replug data point (Sep 3 13:31, BIOS 314):** physical replug on the failed boot →
`usb4_port2 link=usb4`, `thunderbolt 0-2: Razer Core X V2`, `external GPU detected`
3 s later, no Xid. Replug remains 100%.

**GPU-loss → session deadlock (kernel bug, discovered Aug 25).**
When the GPU drops under display-path load with nvidia_drm loaded, C5 contains the driver
side (single `cleanupGpuLostStateAtomic: GPU N lost via detector_class=N` line — verified
in the field), but two `nvidia_dev_put` refcount WARNs fire in nvkms_close_gpu/nvidia_close
(C5 port follow-up gap, cosmetic), and then the systemd *user manager* can wedge in D state
inside `cgroup_lock_and_drain_offline` draining the dead process's cgroup. Symptom: no new
apps launch (Dolphin/Konsole dead, existing terminals fine), `ps aux | awk '$8 ~ /D/'`
shows systemd. Unkillable; reboot required (`sudo systemctl reboot`, add `--force` if it
stalls). This is a Linux cgroup bug interacting with tasks that died holding a vanished
device — reportable to kernel bugzilla, not fixable driver-side.

**Unresolved, unrelated to the GPU**
- ~~Shutdown does not power off.~~ **FIXED by a kernel update (observed Aug 30, on
  7.2.2-1-cachyos; last known-broken on 7.2.0).** The original attribution — "sysrq-o
  also fails, so it is ACPI S5 / firmware, not Linux" — was WRONG: a kernel change fixed
  it, so the trigger was in how Linux prepared the platform for S5 (likely device
  quiesce/teardown ordering), even though the hang manifested below the sysrq layer.
  Lesson recorded: "fails below Linux's last visible step" does not mean "not caused by
  Linux." This also withdraws the S5 leg of the SMU-firmware symptom mapping in
  `gz302ea-bios311-firmware-analysis.md` — the version-currency facts there stand, but
  S5 is no longer evidence for them.
- Suspend enters s2idle and never resumes. Requires hard power-off.
  `amd_pmc` is loaded and bound to `AMDI000B:00`, so not a missing-driver problem.
  **Worth one retest on ≥7.2.2** — the S5 fix proves this kernel range touched
  power-state paths relevant to this platform.

---

## Current configuration

### Kernel cmdline — `/etc/default/limine`, apply with `sudo limine-update`

```
gpiolib_acpi.ignore_wake=AMDI0030:00@58
pcie_aspm.policy=performance
thunderbolt.clx=0
pci=realloc=off
amdgpu.dcdebugmask=0x800
```
(Current as of Sep 5 2026 — `pcie_ports=native` removed Aug 26, `thunderbolt.host_reset=0`
removed Sep 3, `amdgpu.dcdebugmask=0x800` added Sep 4, `pcie_port_pm=off` removed Sep 5 with the
two USB4 tunnel root ports pinned awake by udev instead; see the bullets for why.)

- `amdgpu.dcdebugmask=0x800` — **DC_DISABLE_IPS (added Sep 4).** Not eGPU-related: fixes
  the AMD iGPU's external HDMI display staying dark after DPMS wake (DCN 3.5.1 IPS exit
  bug; 6/6 clean wakes at 4K120+HDR with it vs. reliable failure without). See the DPMS
  section. Bit from `enum DC_DEBUG_MASK` in amd_shared.h.

- `/etc/modprobe.d/99-amdgpu-hdmi-frl.conf` → `options amdgpu dcfeaturemask=0x402` —
  **HDMI 2.1 FRL re-enabled (added Sep 7).** Not eGPU-related. linux-cachyos 7.2.3 ships the
  upstream default `dcfeaturemask=2` (DC_FRL_MASK 0x400 off, because HDMI VRR is unfinished);
  7.2.0–7.2.2 had 0x402. With FRL off the laptop HDMI (a DP-HDMI FRL **PCON** — the flag
  gates that path too) silently ran 4K120 HDR as **8-bit YCbCr 4:2:0** (limited range,
  banding). With 0x402: **10-bit BT2020 RGB**. The file is baked into the initramfs by the
  `modconf` hook → `sudo limine-mkinitcpio` after editing. Verify live (root):
  `grep -A2 HDMI-A-1 /sys/kernel/debug/dri/1/state` for the crtc, then
  `dri/1/<crtc>/amdgpu_current_bpc` + `amdgpu_current_colorspace` (want `Current: 10`,
  `BT2020_RGB`). The connector-level `output_bpc`/`output_format` in the state dump are NOT
  live on amdgpu, and the `hdmi_frl_status_polling_workqueue` exists either way. Keep
  `HDMI-A-1` at `Vrr: Never` while this is forced. Drop the file once upstream flips the
  default back. Source: discuss.cachyos.org/t/35350.

- **Gen3 bridge cap + late NVIDIA load (added Sep 16)** — `tools/gen3-cap/`:
  `/etc/modprobe.d/zz-nvidia-egpu-lateload.conf` (blacklists nvidia* for udev autoload only),
  `/etc/udev/rules.d/99-nvidia-egpu-cap-and-load.rules`,
  `/etc/systemd/system/nvidia-egpu-cap-and-load.service`, `/usr/local/bin/nvidia-egpu-cap-and-load`
  and `/usr/local/bin/nvidia-egpu-unload`. On every GPU add: LnkCtl2 on the port above the GPU
  (`62:00.0`) = Gen3 + Hardware Autonomous Speed Disable, retrain, then modprobe; on GPU
  remove: unload so the boot-time tunnel rebuild is re-capped before the GSP boots. Refuses
  to retrain under a bound driver. Why: efenex on #979 — the JHL9480 port renegotiating
  speed under the GSP is the Xid-154 trigger; capped, his box is stable even on the stock
  driver. Verified here: Gen3 x4 at P0 under FurMark. Cost: none measurable (tunnel-bound).
  Cold boot only — never hot-plug. Status: `sudo nvidia-egpu-cap-and-load --status`;
  remove: `sudo bash tools/gen3-cap/install.sh --remove` + reboot.
  **BAR1 resize step (added Dec 20; boot-tested the same day: on the 13:57 boot the journal has
  `bar: BAR1 of 0000:63:00.0: 256 -> 16384 MiB at 0x2400000000-0x27ffffffff; sibling port
  windows checked`, and the driver bound with BAR1 at 16384 MiB)** —
  `/usr/local/bin/nvidia-egpu-bar-resize`, called by cap-and-load between the retrain and
  the modprobe; it acts only when `NVreg_EnableResizableBar=1` is set. Why: after the
  boot-time tunnel rebuild BAR1 is back at 256 MB, and the kernel gives the three empty ports
  beside the card's port (`62:01.0`-`62:03.0`) about 43 GB each, so the driver's own resize
  fails with "can't assign; no space" at every size (`61:00.0 ... was not released (still
  contains assigned resources)`, Dec 20 boot log). The step soft-removes those empty ports,
  writes the largest size to the card's `resource1_resize`, rescans so the ports return with
  their windows programmed again (a soft-removed port keeps its old window in its registers,
  which would overlap the card's), then checks the registers. A layout that fails the check
  makes it exit 2 and the driver is not loaded. Side effect: the root port's prefetchable
  window shrinks from 128 GB to what the card needs until the next boot. Dry run, no root:
  `nvidia-egpu-bar-resize --plan`. Off switch: `NVreg_EnableResizableBar=0` + reboot.
  **Cost of FRL (Sep 7 23:15):** first-ever `amdgpu: enabling link 1 failed: 19` at a
  lock-screen wake with the lid closed. `dc_status` 19 = `DC_FAIL_HDMI_FRL_LINK_TRAINING`
  (core_status.h) — the FRL link training itself failed once (sink not ready ~7 s after the
  wake keypress) and DC never retried; the monitor stayed dark until the next modeset (a
  lid close/open 2 min later re-applied the layout). Never seen on the 4:2:0 TMDS link
  (journal total before this: 0). The Meta+Shift+D rescue is a global shortcut and may be
  blocked on the lock screen. **Workaround (not a fix):** user service
  `hdmi-link-retry.service` (`tools/hdmi-link-retry{,.service}`) follows the kernel journal
  and forces a modeset via `display-rescue` (KScreen over DBus, works while locked) **8 s**
  after that message (the monitor's own HPD pulse arrived at +8 s), up to 3 rounds per
  episode. Why no driver-side option: `enable_link_hdmi_frl()` retries only 3×200 ms,
  `link_set_dpms_on_enable_link()` then returns `DC_DPMS_SUCCESS` regardless ("some DP
  monitors will recover and show the stream"), so DRM/KWin see success; the SCDC polling
  worker that re-trains an established link is armed only on success; and
  `amdgpu_dm_debugfs.c` exposes no FRL knob (`trigger_hotplug` only re-detects). The fix is
  a few lines in `link_hdmi_frl.c` (longer wait when SCDC is unresponsive, or arm polling on
  failure). Validation of the workaround pending the next real occurrence.
  **Sep 8 — the same failure in two more places, and the workaround validated once:**
  (a) 11:17 lock-screen wake: `enabling link 1 failed: 19` again; `hdmi-link-retry` fired at
  +8 s (`retry 1/3`), the hotkey fired 35 s later too, both modesets reported success — and the
  monitor still stayed dark for minutes before lighting on its own with no logged trigger.
  (b) Boot with the folio closed: the greeter's lid-closed layout is correct (eDP off, LG
  enabled at its stored 3840x2160@120), it tried the FRL modeset, no error, no picture; the
  user session's modeset 9 s after login lit it. So the sharper description is: **the first
  FRL modeset after the monitor has been in standby can come up dark while DC reports
  success** (`hdmi_frl_poll_start` waits only 200 ms for the sink's FRL_START and proceeds
  regardless); a later modeset lights it. Workarounds now in place for both entry points:
  the retry service for in-session wakes, and `tools/greeter-hdmi-4k60.sh` pinning the
  greeter's LG entry to 3840x2160@60 SDR (TMDS, no FRL) — applied Sep 8, verify on the next
  lid-closed boot; the greeter's KWin rewrites that file, so check with
  `tools/kwin-outputconfig-dump.py` if it regresses. The monitor is an **LG TV (`LG TV
  SSCR2`) with no DDC/CI**, so PowerDevil's DDC backend has no value on this display.
  **Sep 10 00:13 — third instance, and a sibling upstream bug.** DPMS wake with the screen
  locked: no FRL failure logged at all; PowerDevil's ddcutil watcher saw the LG's EDID appear
  on **i2c-13 (a DP AUX bus)** at +2 s and move to **i2c-5 (HDMI DDC)** at +11 s — the PCON
  re-detected first in active FRL mode, then in HDMI passthrough — and the TV showed nothing
  through either. Six hotkey presses over 22 s eventually lit it. The rescue's 2 s off-time is
  the suspect: `display-rescue` now holds the output off for **8 s** and takes a lock so
  presses queue instead of overlapping (backup `~/.local/bin/display-rescue.bak-20260910`).
  Hypothesis, not proof: the TV needs a longer no-signal gap to reset its receiver after
  standby. Upstream sibling: **drm/amd #5757** ("[7.2.x – 780M] HDMI: no signal when display
  requests YCbCr 4:2:0", 780M + Samsung TV, works on 7.1 and 6.18 LTS, "the system thinks the
  display works", no AMD reply yet) — same shape (source reports success, sink dark) from the
  7.2 HDMI rework, different mode. Reddit r/cachyos "no signal after logging in" is an NVIDIA
  4070 Ti user, unrelated. **Decided (Sep 10 evening):** the 8 s rescue did not help either — at the
  20:34 wake the training failed once, the service's modeset and a hotkey modeset both
  "succeeded" per DC, and the TV stayed dark for minutes until it synced on its own. So the
  dark wake is the sink failing to lock onto the first FRL stream after standby; no host-side
  modeset timing fixes it. David chose to **keep FRL (10-bit RGB, 120 Hz) and live with it**:
  known behaviour, comes up eventually, hotkey optional. `hdmi-link-retry` service removed;
  the modprobe flag and the greeter 4K60 pin stay. Fallback if it ever becomes intolerable:
  delete `/etc/modprobe.d/99-amdgpu-hdmi-frl.conf` + `limine-mkinitcpio` (back to 4:2:0
  8-bit, which woke 6/6), or pick 4K60 in Display Settings for 8-bit RGB over TMDS.

- `pcie_port_pm=off` — was **required** in August: without it the PCIe link dropped ~1 s
  after the nvidia module loaded (`pciehp: Link Down` / `Card not present`).
  **Retested Sep 5 (removed, kernel 7.2.3 / BIOS 314):** that post-load drop did NOT
  recur — the link held. But a different problem appeared: after `host_reset` tears down
  firmware's tunnel at ~7 s, root port `00:01.1` has no child and runtime-suspends
  (`power/control=auto`); the PCIe tunnel then cannot come up until something wakes the
  port. Measured: `runtime_suspended_time` = 337.5 s, `Link Up` at 344.7 s = **3 s after
  login** (session start touched the bus). eGPU effectively absent until login. This is
  DamianKA1993's Intel root-port-D3 mechanism, reproduced on AMD once port PM is enabled.
  **Better fix than the global flag:** pin only the two USB4 tunnel root ports awake via
  udev (`ATTR{power/control}="on"` for `0000:00:01.1` and `0000:00:01.2`), leaving every
  other port on default runtime PM — see `99-usb4-tunnel-ports-awake.rules` (tools/).
  **VALIDATED Sep 5:** next cold boot with the rule and no flag — reset 7.03 s, `Link Up`
  18.22 s, GPU 19.55 s, login at 90 s; `00:01.1` runtime_suspended_time = 0 ms. Adopted.
  Caveat: the rule applies at udev coldplug, so an unused port can nap a few seconds first
  (`00:01.2` logged 6.4 s); worst case for `00:01.1` is a few seconds' delay, not
  "until login". Fallback remains restoring `pcie_port_pm=off`. Never adopt the Intel
  rescan loop here — its global bare rescan is the stale-device `BAR0 is 0M` hazard.
- `pcie_aspm.policy=performance` — minimizes ASPM transitions.
  **Never use `pcie_aspm=off`** on this AMD platform: it breaks the ACPI `_OSC` handoff
  (`OS requires [ExtendedConfig ASPM ClockPM MSI]`), the OS never takes PCIe ownership,
  and MSI-X allocation fails → `NVRM: Failed to enable MSI-X` → `RmInitAdapter failed! (0x22:0x56:894)`.
- `pci=realloc=off` — from a report with the identical Razer Core X V2. Replaced the earlier
  `pci=assign-busses,hpbussize=...,realloc`. An HPE advisory documents `pci=realloc` removing
  BIOS-assigned BARs without reassigning them.
- `thunderbolt.clx=0` — disables TB low-power lane states.
- `thunderbolt.host_reset=0` — **REMOVED Sep 3 2026 (default `=1` now in effect).**
  History: added in August to preserve firmware-prebuilt tunnels; an Aug 26 attempt to
  remove it never took, so it was never actually tested until now. Why it was removed:
  the cold-boot failure fingerprint is a port left in USB3 fallback (`usb4_port link=none`),
  and `=0` tells the kernel to skip the host-router reset that would renegotiate it. With
  the default `=1`, the first boot showed the reset tearing down firmware's tunnel at
  7.25 s and the GPU detected at 19.65 s — a **~12 s rebuild cost**, not the ~58 s measured
  in August (kernel 7.2.2 / BIOS 314 era). Whether it rescues a genuine fallback boot is
  still being tallied (see the cold-boot section). Revert = re-append `=0` + `limine-update`.
- `pcie_ports=native` — **TRIED AND REMOVED (Aug 26). DO NOT RE-ADD.** Forces kernel-native
  PCIe control past the firmware `_OSC` denial. It does buy AER visibility on GPU loss
  (`AER: Uncorrectable (Non-Fatal) error message received from 0000:63:00.0`, previously
  silent) — but it **breaks MSI-X vector allocation on the hotplugged tunnel device**:
  `NVRM: GPU 0000:63:00.0: Failed to enable MSI-X.` → `RmInitAdapter failed! (0x22:0x38:859)`
  → with no interrupts the GPU DMAs into torn-down mappings: ~23,000 AMD-Vi IO_PAGE_FAULTs
  per second (addresses stepping by 0x20, `flags=0x0020`, plus `0xffe01000` = MSI region).
  Same failure class as `pcie_aspm=off` on this platform, same cause: overriding the
  platform's `_OSC` arrangement on firmware that denies those services. Removing it
  restores clean init immediately. Cold-boot tunnel behaviour was unaffected either way.
- `nvidia-persistenced` — disabled. It holds the module and blocks every `modprobe -r`.

---

## The patch set

Source: `https://github.com/apnex/nvidia-driver-injector` → `patches/base/`
Written against 595.71.05; **five of seven apply cleanly to 610.57.04**, and C5 applies via the rebased `C5-crash-safety-610.57.04.patch` (apply it AFTER the five base patches).

| Patch | Applies to 610? | What it does |
|---|---|---|
| `E1-egpu-detection` | ✅ | Rewrites `RmCheckForExternalGpu()` to use the kernel's own Thunderbolt classification (`os_pci_is_thunderbolt_attached()`) instead of walking the bus for TB3-era vendor IDs. **This is the fix.** |
| `C3-gpu-lost-retry` | ✅ | Retries `NV_PMC_BOOT_0` 10× at 100 µs before declaring the GPU lost. Stock driver commits to `PDB_PROP_GPU_IS_LOST` on a **single** `0xFFFFFFFF` read — routine link noise on a tunnel. |
| `C2-aer-internal-unmask` | ✅ | Clears AER Uncorrectable Mask at probe so real PCIe errors reach the kernel's handlers instead of being demoted to advisory correctables. |
| `C4-err-handlers-scaffold` | ✅ | Registers `pci_error_handlers`, which upstream open leaves empty. |
| `C6-cond-acquire-rwlock-fix` | ✅ | Inverted rwlock conditional-acquire primitive fix. |
| `C1-kbuild-version-mk` | ❌ | Build metadata only. **Skip — no value.** |
| `C5-crash-safety` | ✅ (rebased) | Ported to 610.57.04 as `C5-crash-safety-610.57.04.patch` (kept alongside the runbook). Guards ~36 files so a lost GPU is contained instead of cascading: single `GPU lost via detector_class=N` log line, no repeated dead-bus dump calls, DRM-layer dead-bus guards (110 lines in `nvidia-drm-drv.c`). Original failed on 610 only from context drift (`is_cxl_dev` added to `nv_state_t`, new include in `rs_server.c`). |

**Why detection failed before E1** — the old code required BOTH:
1. `approvedBusType == NV2080_CTRL_INTERNAL_EGPU_BUS_TYPE_TB3` (closed-source TB3 list — a TB5
   controller can never match), AND
2. `CL_PCIE_SLOT_CAP_HOTPLUG_CAPABLE && CL_PCIE_SLOT_CAP_HOTPLUG_SURPRISE`

The JHL9480 reports `SltCap: ... HotPlug- Surprise+`, failing the AND. Both gates missed, so
`PDB_PROP_GPU_IS_EXTERNAL_GPU` was never set and internal-GPU power management ran against a
device behind a PCIe tunnel.

Verify with: `sudo lspci -vv -s <upstream-bridge> | grep -i 'HotPlug\|Surprise'`

---

## Rebuild after a kernel update

The modules install to `/lib/modules/$(uname -r)/kernel/drivers/video/` and are **not**
DKMS-managed. After a kernel update you boot with no NVIDIA modules until you rebuild.

### CRITICAL: CachyOS kernels are built with Clang/LLVM

Always pass `LLVM=1 CC=clang LD=ld.lld` or the build fails at link with:
```
/usr/bin/ld: unrecognised emulation mode: llvm
*** Failed CC version check. ***
```

### Procedure

**1. Reboot into the new kernel first.** Verify they match:
```bash
uname -r; pacman -Q linux-cachyos linux-cachyos-headers
```

**2. Confirm the source tree is still patched:**
```bash
cd ~/open-gpu-kernel-modules && git diff --stat
```
Expect ~40 files, ~1330 insertions / ~132 deletions (5 base patches + rebased C5). If empty, re-apply (see below).

**3. Check userspace still matches:**
```bash
pacman -Q nvidia-utils   # must be 610.57.04
```
If pacman upgraded it, see "Userspace upgrade" below.

**4. Build and install:**
```bash
cd ~/open-gpu-kernel-modules && \
  make clean && \
  make -j$(nproc) modules LLVM=1 CC=clang LD=ld.lld && \
  sudo make modules_install -j$(nproc) && \
  sudo depmod -a && \
  modinfo nvidia | grep -E 'filename|version|vermagic'
```

`vermagic` must match the running kernel. SSL/`sign-file` errors are cosmetic — no signing key
in the kernel tree, and Secure Boot isn't enforcing.

**5. Reboot with the enclosure connected and verify:**
```bash
sudo dmesg -T | grep -iE 'external GPU detected|NVRM|Xid|transient'
nvidia-smi | head -12
```

Success looks like:
```
NVRM: loading NVIDIA UNIX Open Kernel Module for x86_64 610.57.04
nvidia 0000:63:00.0: external GPU detected (thunderbolt-attached=yes, external/untrusted=yes)
```

No Xid, no `RmInitAdapter failed`, no `Link Down`.

`transient PCIe read recovered after N retries` = C3 caught a glitch that would previously
have killed the card. That line is a **good** sign.

On any future GPU loss, C5's signature is a single `GPU lost via detector_class=N` line and
contained teardown — not the pre-C5 cascade of `nvdEngineDumpCallbackHelper` failures
hammering a dead bus.

### Re-applying the patches

```bash
cd ~/nvidia-driver-injector && git pull
cd ~/open-gpu-kernel-modules
for p in E1-egpu-detection C2-aer-internal-unmask C3-gpu-lost-retry \
         C4-err-handlers-scaffold C6-cond-acquire-rwlock-fix; do
  printf '%-35s ' "$p"
  git apply ~/nvidia-driver-injector/patches/base/$p.patch && echo OK || echo FAILED
done
git apply C5-crash-safety-610.57.04.patch   # rebased copy kept in ~/ or with this runbook
git diff --stat
```

Test first with `git apply --check` if unsure. If one fails mid-sequence, **stop** — later
patches may depend on earlier ones and a partial apply is worse than none.

### Userspace upgrade

Kernel modules and userspace libs must be the same version. When pacman moves `nvidia-utils`
past 610.57.04:

```bash
cd ~/open-gpu-kernel-modules
git fetch --tags && git tag | tail -20      # find the matching tag
git checkout <new-tag>
# re-apply patches; expect some to need porting
```

To pin instead, add to `/etc/pacman.conf`:
```
IgnorePkg = nvidia-utils lib32-nvidia-utils opencl-nvidia lib32-opencl-nvidia nvidia-settings
```

### 615.71.09 status (Sep 9) — the next-driver gate has opened, but only halfway

NVIDIA published `NVIDIA-Linux-x86_64-615.71.09.run` (packaged Sep 5; in `~/Downloads`). As
of Sep 9: Arch `extra` still ships `nvidia-utils 610.57.04-1` (nothing in `extra-testing`),
and `NVIDIA/open-gpu-kernel-modules` has **no 615 tag yet** (latest 610.57.04). Do NOT run the
`.run` on this system: it would replace pacman's userspace, install unpatched modules outside
the hook, and it ships the RM only as `nv-kernel.o_binary` — the `src/nvidia` tree our E1/C3/C5
patches modify is not in it. Wait for both the Arch package and the GitHub tag.

**Pre-check done from the `.run`'s `kernel-open/` tree** (`sh ... --extract-only`, then
`git apply --check --include='kernel-open/*'` per patch; RM-side hunks not checkable yet):

| Patch | kernel-open hunks vs 615 | Notes |
|---|---|---|
| 01 E1 egpu-detection | apply clean | RM hunks (`osinit.c`, `os-interface.h`) pending tag |
| 02 C2 AER unmask | **fail** at `nv-pci.c:1759` | context drift only — see below |
| 03 C3 gpu-lost retry | n/a (RM-only) | pending tag |
| 04 C4 err-handlers scaffold | **fail** at `nv-pci.c:2810` | context drift only |
| 05 C6 rwlock fix | apply clean | `os-interface.c` changed 367 lines but not there |
| 06 C5 crash-safety | **fail** in `nv.h`, `os-interface.h`, `nv-pci.c`, `os-pci.c` | plus ~30 RM files pending tag |

`nv-pci.c` changed by ~1070 lines between 610.57.04 and 615.71.09, but **none of it is error
handling**: no new `pci_error_handlers`/AER/`slot_reset`/hotplug code (keyword counts
unchanged); the additions are Tegra devfreq plumbing and `nv_pci_wait_for_probe_complete()`.
So C2 and C4 are not obsoleted upstream — they need re-basing, not rethinking. `drm_dev_unplug`
in `nvidia-drm-drv.c` was already present in 610; NVIDIA added no lost-GPU teardown, so C5's
G10 path is still the only one. Changelog items worth a look at test time: "Fixed a bug that
could cause corruption when display output scaling is used on Blackwell GPUs" (possible
relevance to the eGPU-display Xid 56 sparkles — retest the ladder), the new
`RmDisableDisplayGlitchPerfLimit` registry token (memory-clock switching while display is
using memory — leave off; our lock pins mclk anyway), and PR #1199 (resume after hibernate).

**Port done (Sep 10):** NVIDIA tagged `615.71.09` on GitHub and CachyOS shipped
`nvidia-utils 615.71.09-1` the same day (Arch extra still 610). All six patches are re-based on
a separate worktree `~/open-gpu-kernel-modules-615` (branch `egpu-615.71.09`, 6 commits on the
tag) and exported to `patches-615.71.09/` in this repo with port notes; the set applies in
sequence on a pristine tag and **builds clean** for `7.2.3-1-cachyos` with the hook's Clang
flags (39 s, 0 errors, modinfo 615.71.09). Not runtime-tested yet.

**Switch-over is now automatic (hook v2, Sep 10).** `nvidia-egpu-rebuild` ports the tree
itself when `nvidia-utils` changes: finds `patches-<ver>/` in the repo (pulls the repo if
missing), fetches the tag, `checkout -B egpu-<ver>-auto`, applies, commits, builds, installs —
all inside the pacman transaction, before the reboot. Tested end-to-end with
`--utils 615.71.09 --no-install` on a scratch worktree (6/6 applied, built 615.71.09 in 39 s);
missing-tag case fails cleanly with the tree untouched; no-patch-set case builds the pristine
tag with a loud warning (`FALLBACK_UNPATCHED=yes`). Two real bugs found by the test and fixed:
the config is sourced by shell and paths with spaces broke it (values now quoted by
install-hook.sh), and `-d .git` rejected git worktrees (now `git rev-parse --git-dir`).

Procedure for this machine:
1. Re-install the hook once so the config gains `PATCHES=` and quoted values:
   `sudo bash pacman-hook/install-hook.sh` (keeps `TREE=~/open-gpu-kernel-modules`).
2. Preview: `sudo nvidia-egpu-rebuild --check --utils 615.71.09`.
3. Kernel first, driver second (so a failure is attributable): `sudo pacman -Syu --ignore nvidia-utils,lib32-nvidia-utils,opencl-nvidia,lib32-opencl-nvidia,nvidia-settings,libxnvctrl`, reboot, confirm the eGPU on 610.
4. Then a plain `sudo pacman -Syu`: nvidia-utils → 615.71.09, the hook ports and builds in-transaction (`/var/log/nvidia-egpu-rebuild.log`), reboot with the enclosure attached.
5. Verify: `nvidia-smi` 615.71.09, `/proc/driver/nvidia/params` DPM=0, `external GPU detected`, a game, then the display ladder rung 1080p60 (and one 4K60 retry, clocks locked — the 615 changelog has a Blackwell display-scaling corruption fix).
6. Rollback: `sudo pacman -U /var/cache/pacman/pkg/nvidia-utils-610.57.04-3-*.pkg.tar.zst` + the lib32/opencl/settings siblings; the hook then auto-ports back to 610 (patches/VERSION = 610.57.04), reboot.
The separate worktree `~/open-gpu-kernel-modules-615` is now just the reference port; it can be
removed after the real switch succeeds.
**First real run (Sep 10 16:5x) FAILED, my bug:** the hook's log was `/tmp/nvidia-egpu-rebuild.log`;
my non-root tests had created that file as `davidj`, and with `fs.protected_regular=1` root
cannot append to another user's file in sticky `/tmp`, so every `2>>$LOG` redirect failed and
bash skipped the commands behind them (fetch, checkout) → "git checkout failed". Tree was left
untouched (good), but the transaction had already replaced the userspace with 615 and removed
the 7.2.3 module directory, so the system was one reboot away from a driverless kernel. Fixed:
root logs to `/var/log/nvidia-egpu-rebuild.log`, non-root to `$XDG_RUNTIME_DIR/…-<uid>.log`.
Recovery = reinstall hook (install-hook.sh) and run `sudo nvidia-egpu-rebuild` before rebooting.
Done at 16:5x: the real hook run ported and built 615.71.09 for 7.2.4 in 40 s.

**First boot on 615.71.09 (Sep 10 16:59) — GSP death at +18 s, then a hard reset.**
Journal (boot -1): 16:59:42 the usual host_reset tunnel teardown; 16:59:53 pciehp Link Up,
GPU re-enumerated, `AER: unmasked … at probe` (C2 alive), `external GPU detected` (E1 alive),
`NVRM: loading … 615.71.09`. 17:00:11, card idle at the greeter: `GspMsgQueueReceiveStatus:
Incorrect message length 6/0`, `Read failed after 3 retries`, every RPC status 0x3a
(GSP_RM_CONTROL/ALLOC from the greeter's KWin allocating VA spaces), then C5's detector:
`cleanupGpuLostStateAtomic: GPU 0 lost via detector_class=0` + `Xid 154 … PF FLR`. **No
IOMMU faults, no link/pciehp events** after the probe: the tunnel stayed up; the GSP died on
its own. Same class as the 610 losses (Sep 5 under load, Sep 8 at lock). The RPC/GSP hunks of
C5 are byte-identical between the 610 and 615 trees, and boot 2 on 615 is clean (0 Xid,
P8, Gen4 x4) — so not a port defect, one more sample of the known GSP-death class.
**New and worse:** 17:00:21 David logged in (greeter session exited normally); the user
session's KWin started with the dead NVIDIA DRM device still present (no `Removing device`
ran — soft loss, device on bus); 17:01:07 `amdgpu: Fence fallback timer expired on ring
gfx_0.0.0 / sdma0` → black screen; 17:01:09 last journal line, then a **hard reset with no
shutdown or panic text** (kernel.panic=0, nowatchdog; journald likely lost the final
seconds). Hypothesis: the new compositor blocked on a dma-fence from the dead GPU and the
iGPU's rings starved; on Sep 8 (610) the same loss did NOT hang amdgpu because KWin was
already running. Check `/sys/fs/pstore` (root) for a panic record. Verdict so far: 615 +
ported patches work (E1/C2/C5 all visibly active); whether 615 changes the GSP-death rate
needs days of samples (610: ~2 in 5 days).

**Pin declined (Sep 9):** David prefers not to add standing customisations that can bite
later; he watches the `-Syu` package list for `nvidia-utils` and stops before confirming the
upgrade. If an update ever does slip through, the symptom is the hook refusing the build and
`nvidia-smi` failing after reboot; recovery is `pacman -U` the cached 610.57.04 packages from
`/var/cache/pacman/pkg/` (or the port). The pin, if ever wanted:
```
IgnorePkg = nvidia-utils lib32-nvidia-utils opencl-nvidia lib32-opencl-nvidia nvidia-settings
```
in `/etc/pacman.conf`. Lift it deliberately when the tag exists and the six patches are
re-based and `git apply --check` clean against it. Then run the standing plan: stock 615 vs
patched 615 under DPM=0 (launch gauntlet + display ladder), decide with data.

### Never install nvidia-open-dkms

It builds an **unpatched** module into `/lib/modules/$(uname -r)/updates/dkms/`, which takes
precedence over `kernel/drivers/video/`. Your patched module is silently shadowed.

```bash
pacman -Q | grep dkms
ls /lib/modules/$(uname -r)/updates/dkms/ 2>/dev/null
```

---

## Hard bus drop during 3D development (Sep 16 15:11) — KWin oops in nvidia_modeset, journal flooded

Boot of 13:48 (615.71.09 + Gen3 cap active, Gen3 x4 confirmed). At 15:11:45, while David
was doing 3D software development (Vulkan app iterations), the **whole enclosure tree left
the bus** (`pci_bus 0000:62..c0: busn_res released`, `GPU lost from the bus`, PMC_BOOT_0 reads
`0xffffffff`) — a hard loss / surprise removal, NOT the GSP-death class the Gen3 cap targets.
Consequences, in order:
1. **Journal flood:** 23,026 × `_intrServiceStallCommonCheckBegin: Failed GPU reg read` and
   13,296 × `GPU lost from the bus` inside ONE second (interrupt service loop on a dead
   device). journald rotated five 6.5 MB files at 15:11 and **everything before 15:11:45 in
   that boot is gone** — including whatever triggered the drop. The print at
   `intr.c:141/1567` is not covered by C5's `NV_GPU_LOST_LOG_ONCE`.
2. **kwin_wayland (PID 2198) took a kernel general protection fault** at
   `nvkms_ioctl_from_kapi+0x7b` ← `nvKmsKapiReleaseOwnership` ← `nv_drm_master_drop` ←
   `drm_master_release` ← `drm_release` ← `close()`. KWin closed its DRM fd on the removed
   card; nvidia-drm's `master_drop` still calls into NVKMS for a device that no longer
   exists. C5's G10 guard covers the device-remove teardown (`nv_drm_remove`) but **not the
   master-drop path** — even though 615's `nv_drm_remove()` calls `drm_dev_unplug()` first,
   `nv_drm_master_drop()` never checks `drm_dev_is_unplugged()`. The oops killed the
   compositor → black screen → reboot at 15:20.
3. The cap's unload twin could not unload (modules held by PID 46554, the 3D app); the GPU
   re-enumerated 3 s later and bound **uncapped** (the script correctly refused to retrain
   under the bound driver). Design consequence: after any drop with a live holder the
   session runs at Gen4 until the next cold boot.
**Trigger (David): launching a 3D game** — the P8→P0 ramp, which on this link is also the
Gen1→Gen3 retrain (idle sits at Gen1, `--status` showed it). Hypothesis, not proven: the drop
*is* that retrain. Two responses, both applied the same evening:
1. `tools/gen3-cap` now also writes Target=Gen3 + HASD on the **GPU's** LnkCtl2 (not just the
   bridge), asking the endpoint not to change speed autonomously, so the link should sit at
   Gen3 across P-states and a launch has nothing to retrain. RM may override it; check
   `sudo nvidia-egpu-cap-and-load --status` at idle after the next cold boot — Gen3 means
   honoured, Gen1 means overridden; either is safe.
2. **C7 applied** as `patches-615.71.09/07-C7-surprise-removal-unplug-guard-and-log-once.patch`
   (committed on the hook's `egpu-615.71.09-auto` branch, build-verified 0 errors, installed
   with the new `sudo nvidia-egpu-rebuild --force`): (a) `drm_dev_is_unplugged()` early-return
   in `__nv_drm_master_set()` / `nv_drm_master_drop()` — stops the compositor dying when the
   card is yanked; (b) the two `intr.c` "Failed GPU reg read" prints and the two
   `NV_ASSERT_OK_OR_ELSE` on `_intrServiceStallCommonCheckBegin` become `NV_GPU_LOST_LOG_ONCE`
   + silent return on `NV_ERR_GPU_IS_LOST`, so a surprise removal cannot erase the journal.
   Neither has been exercised by a real drop yet. The trigger of the drop itself stays
   unproven until a drop survives with its preceding seconds intact — (b) makes that possible.

**Cold boot 23:37 (Sep 16) with both changes:** cap log shows both writes (`62:00.0 0044→0063`,
`63:00.0 0005→0023`), retrain to Gen3 x4, driver loaded 23:46:29 (build stamp 11:26 PM =
the C7 build; the C7 strings are in the installed `nvidia.ko`). `--status` at idle, driver
bound, P8: bridge and GPU **Gen3 x4, hasd=1** — the GPU honoured the pin, the link no longer
downshifts to Gen1 at idle. `nvidia-smi` gen.current 3 / max 3. No Xid in the boot. Since the
launch-time retrain no longer exists, the hypothesis is now testable the other way: if the
drop still happens at game launch, the retrain was not the cause.
Note: this boot's journal begins at 15:11:45 only because of the flood; the cap
validation lines from 13:48 survived only because they were captured in this runbook.

## GPU loss observed through a DDC/CI brightness probe (Sep 8) — probe NOT the cause

11:17:46 lock screen → DPMS off. 11:17:47: PowerDevil's libddcutil `watch_displays` thread ran
an i2c transaction on one of the eGPU's five i2c adapters (`NVIDIA i2c adapter 2..6 at
63:00.0`, the card's empty physical connectors). On the open driver that is an RM control RPC
to the GSP (`rm_i2c_transfer → rmapiControl → _issueRpcAndWait`, stack in the journal); it
never returned, PTIMER read `ffffffff`, heartbeat timed out → **Xid 154, GPU lost**. No
pciehp/thunderbolt/AER event at that instant; config space still answered `10de` → soft loss.
The RPC history before the hang is 100% that thread's i2c controls. No monitor was on the
eGPU. First event of this kind in the persisted journal. Collateral: KWin `atomic commit
failed`, then the amdgpu HDMI FRL wake failure 8 s later (separate mechanism, see the FRL
notes). A udev mitigation was tried and then removed once the hypothesis failed (see below).
Recovery for this loss: KWin holds the dead card's DRM node → reboot-both-sides.
**Reproduction attempts (Sep 8 13:xx, eGPU healthy):** `sudo i2cdetect -y 24..28` — all five
NVIDIA adapters scanned (~120 transactions each through the same `rm_i2c_transfer → GSP RPC`
path), and `kscreen-doctor --dpms off; sleep 1; i2cdetect -y 24` to mimic the lock-screen
ordering: **0 Xid, GPU fine every time.** So the i2c probe is not sufficient to hang the GSP,
alone or during a DPMS-off. Reclassified: the 11:17 event is a GSP death of the known Xid 154
class in which an i2c RPC happened to be the request in flight — the probe is the witness,
not the trigger. The udev rule (`61-ddcutil-skip-egpu-i2c.rules`) was **removed the same day** at
David's request — a hardware-specific rule guarding a non-cause is a future trap. Standing state
is stock ddcutil access to all i2c buses. Nothing to post from this.

## Recovery

**Card missing after boot:**
```bash
sudo boltctl list; lspci -D -d 10de:; nvidia-smi
```
- bolt says `disconnected` → unplug/replug the TB cable. Nothing else helps.
- device listed but `sudo setpci -s <addr> VENDOR_ID` returns `ffff` → stale/D3cold. Remove the
  upstream bridge and rescan:
```bash
UP=$(basename $(dirname $(dirname $(readlink -f /sys/bus/pci/devices/$(lspci -D -d 10de: | head -1 | cut -d' ' -f1)))))
echo 1 | sudo tee /sys/bus/pci/devices/$UP/remove; sleep 3; echo 1 | sudo tee /sys/bus/pci/rescan
```

**Warnings:**
- A bare `/sys/bus/pci/rescan` on a stale device re-adds it **without resizing the parent bridge
  windows** → `NVRM: BAR0 is 0M @ 0x0`, every BAR fails. Remove the bridge first.
- **Never** run remove/rescan while the GPU is driving your session — it tears the DRM device out
  from under KWin: frozen display, TTY switching stops working, hard power-off required.

**No desktop after a display config change:** Ctrl+Alt+F2, then
`rm ~/.config/plasma-workspace/env/egpu.sh`, reboot. No sudo needed.

---

## Display notes

- **KWin output state lives in `~/.config/kwinoutputconfig.json`**, not `~/.local/share/kscreen`.
  Resetting the latter does nothing on Plasma 6 Wayland. Deleting the former fixed an inverted
  lid-open/close layout that survived every other reset.
- KWin prefers the AMD iGPU as render device even when NVIDIA is `card0`. That's deliberate on
  its part, not an accident.
- `KWIN_DRM_DEVICES` pinning to the eGPU **black-screened twice** and produced a KWin segfault
  during multi-GPU teardown. Not viable here.
- PowerDevil logs `There are no outputs - creating placeholder screen` constantly. It's a generic
  Qt Wayland message emitted during output reconfiguration by many processes — cosmetic.
- 4K120 HDR 10-bit works on the laptop HDMI over a **2.0** cable via DSC (~32 Gbps payload,
  ~18 Gbps link). **Caveat (Sep 7):** that was true on 7.2.0–7.2.2; on 7.2.3 the driver
  default dropped FRL and the same mode silently became 8-bit 4:2:0 until
  `dcfeaturemask=0x402` was set (see Current configuration). The Sep 4 DPMS 6/6 wakes were
  measured on the 4:2:0 link — re-validated Sep 7 with `tools/dpms-cycle.sh` at full FRL: 5/5.
  The certified 48 Gbps **10-foot** cable was *less* stable — it advertised
  enough bandwidth to attempt uncompressed, then couldn't deliver at that length.
- Requesting **16 bpc** reproducibly triggers `amdgpu ... enabling link 1 failed: 19`.
  HDMI carries 8/10/12 bpc only. Stay at 10.
- `LnkSta` on a Thunderbolt-tunnelled device is **virtualized** by the TB controller and does not
  reflect real bandwidth. "Gen1 x4 (downgraded)" is a red herring — measure with `nvbandwidth`
  instead (~2.8 GB/s on TB4 is the tunnel saturated).

## Using the eGPU without pinning the compositor

Per-app offload — compositor stays on AMD:
```
__NV_PRIME_RENDER_OFFLOAD=1 VK_DRIVER_FILES=/usr/share/vulkan/icd.d/nvidia_icd.json %command%
```
CUDA needs nothing — it targets the card directly regardless of display topology.

---

## Upstream

- Issue: `NVIDIA/open-gpu-kernel-modules#979`
- PR #984 — `RmForceExternalGpu` registry key (detection only; does not fix crash-on-write)
- PR #981 — closed without merge
- apnex's repos: `apnex/aorus-5090-egpu` (investigation/forensics),
  `apnex/nvidia-driver-injector` (current, containerized)
- NVIDIA developer forum, "RTX 5060 Ti eGPU Thunderbolt 4 CUDA hard-lock / GSP firmware
  hang" (DamianKA1993, Intel ThinkPad TB4 + AORUS AI BOX, 610.43.03): `kfspWaitForResponse:
  FSP command timed out`, no Xid. His eventual working config there = `setpci` LnkCtl2
  target-speed lock on the bridge before driver load **plus** `pcie_port_pm=off
  pcie_aspm.policy=performance thunderbolt.clx=0` (the flags this runbook runs) and
  `iommu=off` (do NOT copy — it removes DMA protection for a device on an external cable).
  His named mechanism, bridge speed oscillating Gen3↔Gen4 until GSP locks, is the #1229
  link-renegotiation class; the clock lock here attacks it from the GPU side, his setpci
  from the bridge side (virtualized/no-op registers on this tunnel). No NVIDIA reply.

Author's own framing: **a mitigation, not a fix.** Behaviour still varies by host.

**#979 developments read Sep 16:** (a) elvetemedve (Intel Meteor Lake + AORUS 5060 Ti
box) dropped `pcie_aspm.policy=performance` and `pcie_port_pm=off` — Damian's manager still
works; only `pci=realloc` is required for him (without it: `bridge window … can't assign; no
space`, the same two-phase sizing we hit). So on his host the active ingredient is the
manager's deferred attach + setpci ASPM/L1SS clear + retrain, not the flags. (b) **efenex
(Arrow Lake-HX, Minisforum MS-02 Ultra, JHL9580 host + JHL9480 AORUS 5090 box):** hard-lock
on first CUDA allocation with every combination he tried — until he **capped the bridge above
the GPU at Gen3 with Hardware Autonomous Speed Disable (LnkCtl2 target speed = Gen3 + bit 5),
retrained, and only then loaded nvidia** (driver blacklisted at boot, loaded by a script/systemd
unit). Then: 8 boots, 387 GB verified H2D/D2H at ~3 GB/s, 2 min FP16 matmul at 575 W, 24 GiB
allocation, 0 Xid/AER. **Also works with STOCK 610.57.04, no patches** (6 boots Ubuntu 7.0 +
4 boots CachyOS 7.2.3, same soak). His words: "on this hardware the bridge cap is what
mattered, not the driver patches" (stock-without-cap untested). He also reports
**615.71.09 oopsed at module load** on his Intel box (ours loads fine on AMD). Intel-only
wrinkles: `thunderbolt.host_reset=false` broke JHL9580 probe → `module_blacklist=thunderbolt`.
**Implication for this host (untested):** our remaining failure is the idle GSP death
(Xid 154, ~2 per 5 days on 610, 1 so far on 615). It is in the #1229 link-renegotiation
class that a Gen3 cap on `62:00.0` would address from the bridge side (our clock lock
addressed it from the GPU side). Gen3 x4 costs almost nothing here: the tunnel already tops
out ~3.86 GB/s bulk. Cost is a late-load arrangement (nvidia must not bind before the cap).
**Adopted Sep 16 (David's call) — `tools/gen3-cap/`.** Mechanism on this host: nvidia is
blacklisted for udev autoload; a udev rule on the GPU's PCI add starts
`nvidia-egpu-cap-and-load.service`, which writes LnkCtl2 (Target Link Speed = Gen3, HASD) on
the port above the GPU (`62:00.0`), retrains, waits for DL-active at ≤Gen3, then
`modprobe -a nvidia nvidia_uvm nvidia_modeset nvidia_drm`. Because this host enumerates the
GPU twice per boot (firmware tunnel, then the host-reset rebuild ~20–30 s), a twin
`nvidia-egpu-unload` runs on the GPU's remove so the second add finds no driver loaded — a
loaded driver binds in-kernel before udev can cap, and the script refuses to retrain under a
bound driver. Cold boot only, no hot-plug. Scope: that one port + the nvidia modules.
**Validated on the first cold boot (Sep 16 13:48):** the firmware-enumerated GPU was already
torn down when udev replayed its add (service: "no NVIDIA GPU on the bus"); at the rebuild
(+9 s) the GPU arrived with `driver=none` (blacklist held), LnkCtl2 `0044 → 0063`, retrain
settled at **Gen3 x4** on bridge and GPU, then the four modules loaded and bound. At idle the
link sits at Gen1 (P8 downclock, same as before); **under FurMark: P0, Gen3 x4** (was Gen4).
Then the real measure is Xid-154 frequency over the following weeks (610: ~2 in 5 days;
615: 1 on the first boot). Rollback: `sudo bash tools/gen3-cap/install.sh --remove` + reboot.

**Patch-free counterexample (DamianKA1993, Sep 1):** the same JHL9480 bridge
(`HotPlug- Surprise+`), stock `nvidia-open` DKMS, zero kernel cmdline flags, zero
modprobe blacklists — stable on his Ryzen mini PC + AORUS 5060 Ti AI BOX, carried by
userspace alone: `NVreg_DynamicPowerManagement=0` at modprobe + P0 clock locks + his
udev attach-gating. So the patch set is not *universally* required on this bridge.
What does NOT transfer to the GZ302EA without retesting: (a) "zero kernel flags" —
`pcie_port_pm=off` was proven required here (link drops ~1 s after module load without
it). **This is a HOST-PLATFORM difference, not an enclosure one** (correction Sep 3):
both enclosures are self-powered mains devices that deliver USB-PD *upstream* to the
host — the Core X V2 supplies up to 100 W to the Z13, just as his AORUS does to his mini
PC. Neither draws bus power from the host, so the flag requirement is about how the
GZ302EA / Strix Halo laptop power-manages its own PCIe ports, not about enclosure power
topology. (An earlier "self-powered vs host-powered" framing was wrong.)
(b) his udev settling/gating operates at the PCI layer and cannot touch this
host's below-PCI cold-boot failure; (c) dropping C3/C5 forfeits the loss-containment
that demonstrably mattered on this tunnel (single-line loss signature vs. dead-bus
cascade + the cgroup session wedge). His "don't override platform ACPI" advice agrees
with findings here (`pcie_ports=native` / `pcie_aspm=off` broke MSI-X when *added*).
If a patch-free trial is ever wanted: one variable at a time — stock modules first with
the current cmdline intact, full launch gauntlet + attach/detach cycles, and expect
losses (if any) to be uglier without C5. Not scheduled; current config is validated and
stable.

**`NVreg_EnableGpuFirmware=0` does NOT apply to Blackwell.** It appears in eGPU guides
(hvico's GZ302EA+Core X V2 repo with an Ampere 3090, cpburnz's Strix Halo gist) because on
the proprietary driver through Ada it falls back to legacy CPU-based RM and sidesteps GSP
entirely. Blackwell requires the open modules; the open modules always run GSP. The knob is
a silent no-op here — do not chase it.


---

## blackwell-egpu-manager v1.5.5 tested on this host (Sep 5)

DamianKA1993 asked for an out-of-the-box test on other hardware. Done snapshot-protected
on the live install (snapper + limine-snapper-sync) rather than a fresh CachyOS, with our
DPM=0 modprobe file and the root-port udev pin moved aside, patches and cmdline left in
place and disclosed. Full timestamped notes: `docs/blackwell-egpu-manager-test-2026-09-05.md`;
helpers in `tools/manager-test/`. Summary:

- **Its udev rule does not gate attach here.** nvidia autoloads by modalias; the tunnel
  rebuilds ~30 s into boot; the driver binds and boots GSP; the rule PCI-removes the
  5786 tree ~2 s later. Teardown was orderly (gpuLost=false) on 3/3 cold boots, 0 Xid, so
  the intended Mode 2 end state is reached — but as a post-init detach, not a pre-attach
  block. On an Intel host stuck in `kgspInitRm` the remove would land on a hung probe.
- **Mode 3 as shipped failed** (`NVRM: BAR0 is 0M @ 0x0`). Journal: two-phase enumeration.
  Its root-port rescan sizes the switch windows while the GPU port (62:00.0, `HotPlug-`)
  link is still down → 6 MB for three empty ports; the GPU appears moments later needing
  ~640 MB → every BAR "can't assign; no space". Not the driver, not its setpci work, and
  not `pci=realloc=off`: a full pass with the GPU present sizes correctly under it.
- **Working attach (3/3):** after the rescan check `/sys/bus/pci/devices/<gpu>/resource`
  line 1; if BAR0 is 0, remove the 5786 upstream port, wait ~8 s (link retrains 3–5 s
  after re-enable; poll `setpci CAP_EXP+12.w` bit 13), rescan the root port again.
  Timing-dependent: 1 of 3 immediate rescans happened to work (22 s after the detach).
- **`fuser -k /dev/nvidia*` in set3 SIGKILLed kwin_wayland.** KWin holds `/dev/nvidiactl`
  whenever the module is loaded, GPU present or not. Plasma 6 respawned it; every Wayland
  client that could not reconnect died. Reported.
- **Its DPM=0x00 modprobe was a no-op:** udev autoload had already loaded the module with
  the distro default (2) during the rescan. Same trap as our own Sep 5 finding, different
  route. Verify with `/proc/driver/nvidia/params`, always.
- **Load:** ~50 min game with its clock lock (DPM=2 in effect), 0 Xid — consistent with
  the lock-under-DPM=2 gauntlet above.
- **Mode 6 safe detach: clean.** Software PCI removal of a GPU the compositor had open
  did NOT freeze the display (contrast: the Sep 2 cable-pull freeze). KWin, plasmashell,
  Xwayland kept their PIDs. Leftover: the HDA function 63:00.1 stays bound to
  snd_hda_intel (only the VGA function is removed) — likely his known audio issue.
  Caveat: the removal ran through the patched teardown path (C5), so this does not prove
  a stock driver unwinds identically.
- Mode 4 not tested (removes the 8060S = the only panel path). Never press it here.
- Side observation: with the root-port pin absent, `00:01.2` was runtime-suspended at
  boot and the tunnel came up at ~30–35 s uptime on all three boots vs ~18 s with the pin
  (n=3, same kernel/BIOS) — consistent with the pin's purpose, not proof.

Net for this host: the manager's working ingredients reduce to ASPM/L1SS off, locked
clocks, and DPM=0 actually in effect — the same set already adopted here. Its value is
the attach/detach state machine, and Mode 6 is genuinely useful; Mode 3 needs the BAR0
check and the compositor guard before it is safe on KDE Wayland hosts that autoload
nvidia. Config restored and the manager uninstalled afterwards (snapshot kept).

## Open items as of Aug 26 evening

**Standing plan (Sep 5):** configuration is stable and frozen — DPM=0 verified, udev pin
for tunnel ports + GPU, IPS disabled, `host_reset` default, patches in, hook maintaining
them. The patches are not harming anything; the open question "are they still necessary
under DPM=0?" is deferred to the **next NVIDIA driver release**, when the patches must be
ported anyway (the hook will refuse the build until they are). At that point run the stock
vs. patched launch gauntlet under DPM=0 and decide with data. Display-from-eGPU is now
characterised (Sep 6): 1080p60 SDR is stable (12 min soak, usable daily); 4K60 lights
cleanly but hard-freezes ~5 min into load, so the limit is sustained scanout stability, not
bandwidth. Remaining lead for pushing 4K:
NVIDIA/open-gpu-kernel-modules#1229's reporter drives a Plasma Wayland desktop from a 5090
in the same Core X V2 on the same GZ302EA (610.43.02, kernel 7.0.13, NixOS) — so it is
not impossible on this host; differences to probe at the next driver release are driver
version (610.43 vs 610.57), GPU (GB202 vs GB203), and output mode.

1. **HDMI 4K60 test running** — see the amdgpu link-training section. Watch for
   dark-after-blank episodes over the next few days.
2. **Publish the patch bundle** — `nvidia-610.57.04-egpu-patches.tar.gz` (README + GPL-2.0
   LICENSE + 6 numbered patches, validated end-to-end on a pristine 610.57.04 tree:
   37 files / +1330 / -132). Suggested repo `nvidia-610-egpu-patches`; topics: egpu,
   nvidia, thunderbolt, usb4, blackwell, open-gpu-kernel-modules. Discoverable from
   issue #979 without posting in that thread.
3. **Firmware analysis** — `gz302ea-bios311-firmware-analysis.md`: ASUS 311 ships SMU
   A.64.2.0 (7 revs behind) and MPIO 0.10.2.FA (4 revs behind) vs Minisforum 1.09 on
   current AMD PI. Candidate destinations: drm/amd work item 5208 (as an affected-machine
   fingerprint), the ROG forum BIOS-311 thread, strixhalo.wiki.
4. **Untested variables** — `thunderbolt.host_reset` has never actually been tested
   removed (the earlier edit didn't take). A conservative eGPU display profile
   (1080p60, no HDR/VRR) has never been tried. Zink for GL titles is untested.
5. ~~**Audit before installing** blackwell-egpu-manager~~ — DONE Sep 5: audited and
   tested v1.5.5 snapshot-protected, see the section above. Its udev rule cannot gate
   attach on this host (driver autoloads first); Mode 3 needs a BAR0 check and a
   compositor guard; Mode 6 works. Findings reported to the author. Mode 4 still never.
6. ~~**S5 poweroff test** with the eGPU cable fully detached~~ — SUPERSEDED: S5
   poweroff fixed by kernel update (7.2.2), see the Unresolved section. Follow-up
   worth watching instead: whether the same kernel range changed the **cold-boot
   tunnel lottery** — the watched fix ("thunderbolt: Fix PCIe device enumeration
   with delayed rescan") may have landed in this window. Track cold-boot success
   rate on ≥7.2.2 before concluding the ~70% failure figure still holds.
7. **Persistent journal** is worth enabling for future crashes:
   `sudo mkdir -p /var/log/journal && sudo systemd-tmpfiles --create --prefix /var/log/journal && sudo systemctl restart systemd-journald`
   Then `journalctl -b -1 -k` reads the previous boot after a hard crash.

## Sep 19 — HDMI FRL: why 4K60 wakes reliably and 4K120 does not (kernel 7.2.6 source)

David's observation: after DPMS the LG C2 comes back "pretty consistent" at 4K60 and fails
"pretty regular" at 4K120. Checked against the 7.2 amdgpu display code, not guessed:

- **The EDID is fine.** The C2 declares 4K120/100 as plain CTA VICs 118/117/219/218 at
  1188 MHz, one CTA block, no DisplayID; the kernel's mode list carries exactly the CTA
  timing (4400x2250 @ 1188000 kHz). The drm_edid.c quirk table has LG entries only for the
  27GP950/27GN950 (DSC bitrate cap), nothing for GSM 49352. An EDID override (the Samsung
  G80SD trick) has nothing to fix here.
- **The rate is what differs.** `hdmi_frl_decide_link_settings()` picks the *lowest* FRL
  rate that carries the timing, stepping up from 3G x3. 4K60 10-bit ≈ 17.8 Gbit/s → 6G x4;
  4K120 10-bit RGB ≈ 35.6 Gbit/s → 10G x4 (8G x4 = 32 is too small). So "60 works, 120
  fails" is "6 Gbit/lane trains after wake, 10 Gbit/lane does not".
- **The DPMS-on path never steps down.** `enable_link_hdmi_frl()` calls
  `hdmi_frl_perform_link_training_with_retries()`: same rate, up to 4 attempts 200 ms apart,
  then gives up (and `link_set_dpms_on` still reports success — the earlier finding). The
  rate-stepping variant `..._with_fallback()` is used only at detection
  (`hdmi_frl_verify_link_cap`). A "sink requesting lower link rate" reply also ends the loop
  without a retry at a lower rate.
- **No userspace knob.** `dc->debug.max_frl_rate / force_frl_rate / force_frl_dsc` exist but
  are set only from per-ASIC defaults; not a module parameter, not in debugfs. The per-panel
  quirk table (`apply_edid_quirks()` in amdgpu_dm_helpers.c) can set
  `panel_patch.delay_hdmi_link_training`, but link_dpms.c applies it only when
  `pix_clk_100hz == 6627500` (one specific panel's mode), so it is not usable as-is.
- **Which failure it is decides the fix.** The training log is drm_dbg() (silent by default).
  `tools/hdmi-frl-lt-capture.sh` turns the driver debug class on for one DPMS cycle and
  summarises: `FLT_READY not set` = the TV's receiver is slow to wake (a delay before LT, or
  a retry after the TV is up, fixes it — that is what the removed hdmi-link-retry service
  did); `Timeout waiting for FLT_UPDATE` = lanes never lock at 10G (cable / PCON / TV input
  signal quality — a certified 48G cable is the first thing to check); `lower link rate` =
  the TV refuses 10G after wake. Not captured yet.
- 7.4 candidates: the "restore FRL cap on non-destructive HDMI link verify" patch is a
  hotplug TMDS-fallback fix, not this. The "FRL LT timeout behaviour" change (Aug 10 DC
  series) is the only one whose description fits; text not yet read.

### Sep 19 19:22 — captured: the 4K120 failure is the driver's FLT_update budget, not the TV, not the cable

Two runs of `tools/hdmi-frl-lt-capture.sh` (logs in `docs/logs/frl-lt-4k{60,120}-2026-09-19.log`):

| mode | rate written | FLT_READY | sink's LTP request (poll #) | lock | result |
|---|---|---|---|---|---|
| 4K60 10-bit | 3 (6G x4) | poll 1 | poll 11 (21 ms after rate write) | poll 100, 179 ms after the request | PASSED 1st try |
| 4K120 10-bit RGB, try 1 | 5 (10G x4) | poll 1 | poll 22 (44 ms) | — | **FAILED at poll 105** (211 ms) |
| 4K120, try 2 (200 ms later) | 5 (10G x4) | poll 1 | poll 11 (21 ms) | poll 101, 181 ms after the request | PASSED |

Reading (from `hdmi_frl_perform_link_training()` in link_hdmi_frl.c, 7.2):
- The TV is awake: FLT_READY answers on the first poll every time. Not a slow-wake problem.
- The TV needs a steady **~180 ms** after it asks for the training patterns (LTP 5/6/7/8 on
  all four lanes) before it reports lock, at 6G and at 10G alike. Not a signal-quality
  problem either — the one 10G attempt that got its request in early locked fine.
- The driver's budget is **`max_polls = 105` × `wait_time_ns = 2 ms` ≈ 210 ms, started once at
  the rate write and never restarted**: the wait for the TV's LTP request and the wait for
  lock share it. 21 ms + 180 ms fits; 44 ms + 180 ms does not. At 10G the TV takes longer to
  produce its LTP request (44 vs 21 ms here), so the 120 Hz mode falls over the edge and the
  60 Hz mode does not. That is the whole difference between "60 pretty consistent" and
  "120 pretty regular".
- In this run the 200 ms retry saved it (try 2 passed). Real DPMS wakes that stay dark are the
  cases where all four tries land on the wrong side of the edge.

Fix candidates:
1. **Driver (the real fix):** a longer budget at 10G/12G. Intel's independent FRL
   implementation (i915 "Enable HDMI FRL for MTL+", Aug 2026, patch 14/44) also runs LTS:3
   on one 200 ms budget, so a per-event restart is not the agreed spec reading — but AMD's
   own 7.4 patch (below) already relaxes the budget to ~300 ms for ≥ 16 Gbps, and this TV
   needs ~225 ms at 10G. Extending that relaxation to ≥ 10 Gbps (`max_polls = 155` for
   `frl_link_rate >= HDMI_FRL_LINK_RATE_10GBPS`) is a one-line change to `link_hdmi_frl.c`
   with these two logs as the justification; worth sending to amd-gfx. Not built or tested.
2. **7.4 does not cover this.** The "Update and revert FRL LT Timeout behaviour" patch
   (Tom Chung / Relja Vojvodic, DC patches Aug 10, in the 7.4 pull) raises `max_polls` to 155
   (~300 ms) **only for link rates ≥ 16 Gbps** (HDMI 2.2 rates). 10G x4 keeps 105.
3. **Workarounds without a custom kernel:** (a) stay at 4K60 (6G x4) for reliable wakes, which
   is the current setting; (b) a modeset retry after a dark wake (the removed hdmi-link-retry
   service, or the Meta+Shift+D rescue); (c) 4K120 8-bit RGB is 28.5 Gbit/s → 8G x4, untested
   whether the TV's LTP request comes faster at 8G.

### Sep 19 20:15 — fix built, installed as a module override, verified 5/5 at 4K120

`kernel-patches/0001-drm-amd-display-Allow-300-ms-for-HDMI-FRL-link-train.patch` (LTS:3
budget 105 → 155 polls, ~300 ms, every rate) built in 68 s with
`tools/amdgpu-frl-module/build.sh` (srctree = CachyOS 7.2.6-1 source, O= a copy of the
installed headers tree, LLVM=1; vermagic and module BTF match the running kernel — the headers
package ships the real vmlinux, whose BTF is byte-identical to /sys/kernel/btf/vmlinux),
installed to `/usr/lib/modules/7.2.6-1-cachyos/updates/amdgpu-frl-lt/amdgpu.ko`, initramfs
rebuilt, reboot 20:15. `modinfo -n amdgpu` → the override; kernel logs the expected
unsigned-module taint.

Five DPMS cycles at 4K120 10-bit RGB (10G x4), logs in `docs/logs/frl-lt-4k120-fixed-*.log`:

| run | LTP request at poll | lock at poll | result |
|---|---|---|---|
| 20:17:08 | 11 | 101 | PASSED, try 1 |
| 20:17:49 | 15 | 105 | PASSED, try 1 |
| 20:18:25 | 14 | 104 | PASSED, try 1 |
| 20:19:03 | 16 | 105 | PASSED, try 1 |
| 20:19:40 | 16 | 105 | PASSED, try 1 |

Reading: no retries, no FAILED. Note that three of the five locked at poll 104–105, i.e. with
0–1 polls of margin under the OLD budget — exactly the edge the analysis predicted; any request
that arrives a few ms later (the 22-poll one captured at 19:23) needs poll 106+ and used to
fail. With 155 polls the margin is ~50 polls (~100 ms). Strictly, none of these five runs
*needed* the extra budget (all ≤ 105), so the proof of the fix's effect is the earlier failing
capture plus the arithmetic, not a >105 pass; a pass above 105 will show up in normal use and
is worth noting when seen. Standing state: override active; `--remove` reverts; a kernel
package update makes it moot (rebuild with the script if the wake regresses on the new kernel).
**Sent upstream 20:30:** `[PATCH] drm/amd/display: Allow 300 ms for HDMI FRL link training at
every rate` to amd-gfx (Cc Wentland, Li, Siqueira, Deucher, Zuo, dri-devel), Message-ID
`20260920013050.21259-1-djanice1980@gmail.com`. Tracking in `kernel-patches/SUBMITTING.md`.

## Sep 20 — CORRECTION: the overnight "No Signal" is NOT the FRL link-training timeout

David, after an overnight DPMS standby: *"the tv said no signal until changing refresh rate."*
He then ran `tools/hdmi-frl-lt-capture.sh` twice **while the TV was already dark** (11:50, 11:52;
logs `docs/logs/frl-lt-4k120-darkwake-*.log`). Neither DPMS cycle brought the picture back, and
both show a completely clean bring-up:

| step | 11:50 run | 11:52 run | good wake (Sep 19 20:17) |
|---|---|---|---|
| FRL rate written | 5 (10G x4) | 5 | 5 |
| link training | PASSED, try 1 (poll 99) | PASSED, try 1 | PASSED, try 1 |
| sink FRL_START in LTS:P | **1** (after 67 polls) | **1** (after 69 polls) | 1 |
| stream enable | HDMISTREAMCLK_EN=1, hpo_enc3_enable, unblank, no error | same | same |
| stream params | 3840x2160, 1188000 kHz, RGB 10-bpc, colorSpace 11, dsc 0 | same | same |
| **picture** | **none — TV says No Signal** | **none** | picture |

The driver-visible state is identical between a wake that produces a picture and one that does
not, down to the sink's own `FRL_START=1` acknowledgement, which is the sink saying "I am
locked, send video". So:

- **The C7-style LT fix does what it claims and no more.** With `max_polls = 155` the LT
  timeout is gone (7/7 first-try passes across two days). It does **not** fix this.
- **The failure is after LTS:P**, in the sink or the DP->HDMI PCON, and is invisible to the
  source. Both a 20 s DPMS cycle and (per Sep 10) an output disable/enable at the *same* mode
  fail to clear it; only a modeset to a **different timing** does (David used the refresh-rate
  switch; `kwinoutputconfig.json` rewritten 11:54:29, output now sitting at 3840x2160@60).
- Working hypothesis, unproven: after a long standby the PCON or the TV's receiver holds a
  stale state that survives an identical re-enable, and only a rate change (10G x4 -> TMDS or
  6G x4 and back) re-initialises it. Distinguishing PCON from TV needs data taken while dark.

Actions:
1. `tools/display-rescue` rewritten to **bounce the mode** (same resolution at its lowest
   refresh, 4 s, then back) instead of disabling/re-enabling at the same mode. This is exactly
   what worked by hand. `--hard` keeps the old disable/enable path.
2. `tools/hdmi-dark-diag.sh` added: run it **while dark, before rescuing** — connector status,
   EDID byte count (does the sink still answer DDC?), live CRTC bpc/colorspace, amdgpu
   connector/DP debugfs, recent kernel lines. Not yet run against a real dark screen.
3. The upstream patch's commit message claims the LT timeout is "the difference between
   reliable DPMS wakes at 4K60 and mostly dark ones at 4K120". Today's evidence contradicts
   that. A correction to the amd-gfx thread is drafted in `kernel-patches/SUBMITTING.md`.

### Sep 20 12:19 — caught it dark, with the source fully up; and the picture returned with no source action

`tools/hdmi-dark-diag.sh` run while the TV showed No Signal
(`docs/logs/hdmi-dark-20260920-121935.txt`). With the panel dark the source was **completely
up and scanning out**:

| probe | value while dark |
|---|---|
| connector `card1-HDMI-A-1` | status=connected, enabled, dpms=On, edid 256 B |
| live CRTC (crtc-1 = the LG) | `amdgpu_current_bpc` = 10, `amdgpu_current_colorspace` = **BT2020_RGB** |
| connector `output_bpc` | Maximum: 12 |
| FRL link training (11:50/11:52 captures) | PASSED first try; sink set FRL_START=1 |

So the GPU was driving 4K120 10-bit BT2020 RGB, the sink had acknowledged the FRL start, and
the TV still reported No Signal.

**Then the picture came back on its own.** Every display reconfiguration prints an HDR
infoframe burst even with `drm.debug=0`, so they can be timed exactly. Today's bursts:

    11:48:25  first bring-up after the overnight standby   -> dark
    11:50:35  capture 1 DPMS on                            -> dark
    11:52:22  capture 2 DPMS on                            -> dark
    11:53:42  mode -> 4K60                                 -> picture returned (delay unmeasured)
    12:19:16  mode -> 4K120                                -> dark at 12:19:35-40 (the diag above)
    (nothing after 12:19:16)                               -> picture appeared anyway

There is **no** amdgpu/drm activity in the journal between 12:19:41 and 12:25. The diag script
only reads sysfs/debugfs; opening the folio produced no reconfiguration. So the TV locked by
itself, more than ~25 s after the 12:19:16 modeset, with nothing further from the source.

**Consequences, and two claims of mine that the evidence has now retired:**
1. ~~The LT timeout causes the dark wake~~ — retired Sep 20 (LT passes, still dark).
2. ~~Only a modeset to a different timing recovers it~~ — retired by this capture: no action
   recovered it. What "worked" before was probably just elapsed time. Matches the earlier
   (Sep 7-10) observations *"it came up after about 2 minutes"* and *"screen just now came up"*.

**Where that leaves the diagnosis.** The source side is exonerated on every probe available.
The remaining candidates are the TV's own HDMI receiver and the DP->HDMI FRL PCON, taking tens
of seconds to minutes to lock **this particular signal** (4K120, 10 bpc, BT2020/HDR, 10G x4)
after a deep standby. Unproven. `tools/display-rescue` (mode bounce) is therefore **not** known
to help; it is kept because it forces a fresh attempt, not because it is demonstrated.

**The three experiments that would settle it** (each needs one overnight standby):
1. **Do nothing and time it.** Wake, touch nothing, and note when the picture appears. If it
   always appears within a couple of minutes, there is nothing to fix on the source and the
   answer is patience or a different signal.
2. **HDR off, 4K120.** If the picture is immediate, BT2020/HDR entry after deep standby is the
   trigger (the colorspace probe above makes this the leading suspect).
3. **4K60 overnight** as the control: known-good, 6G x4, no HDR change.

## Sep 20 — there is no DP-to-HDMI converter in this path (correcting a claim I repeated for weeks)

David asked me to look into "the DP to HDMI chip". There isn't one. Evidence from this machine:

- The LG link runs as **`SIGNAL_TYPE_HDMI_FRL`** — the DPMS logs print `signal=100`, and that is
  hex: `signal_types.h` has `SIGNAL_TYPE_HDMI_FRL = (1 << 8)` = 0x100 (and eDP's `signal=80` =
  0x80 = `SIGNAL_TYPE_EDP`, which confirms the hex reading). A converter-attached port would be
  `SIGNAL_TYPE_DISPLAY_PORT` (0x20).
- SCDC — the channel all the FRL link training runs over — is read and written with
  `link_query_ddc_data()`, i.e. straight over the HDMI DDC pins, not tunnelled through DPCD.
- The encoder is the APU's own HPO FRL link encoder (`hpo_frl_link_enc3_*`, `hpo_enc3_*`).
- The boot line **`[drm] DP-HDMI FRL PCON supported` is not a detection**. It is printed from
  `amdgpu_dm.c` whenever `dc->caps.dp_hdmi21_pcon_support` is set, and `dcn35_resource.c` sets
  that unconditionally for every DCN 3.5 ASIC. It says "this ASIC can drive a PCON", not "there
  is one attached".
- No HDMI bridge or retimer exists in the system: the only retimers the kernel knows about are
  the two Thunderbolt ones on the USB4 ports (`vendor=0x1da0 device=0x8833`).

So the only two parties on this link are the Strix Halo HDMI FRL transmitter and the LG C2.
Anywhere else in this repo that says "PCON" about the Z13's HDMI port is wrong; the statements
in `tools/` have been corrected, and `docs/dpms-wake-bug-report.md` now carries a correction
banner. **The patch already sent to amd-gfx also says "driven by a Strix Halo DP-HDMI FRL
PCON"** — that must be corrected whenever the follow-up goes out (noted in
`kernel-patches/SUBMITTING.md`).

## Sep 20 — someone else reports the same shape of failure on the same display engine

`External HDMI monitor fails to wake up from DPMS/consoleblank since kernel 6.18`, amd-gfx /
dri-devel, 2026-01-08 (https://ratatoskr.run/amd-gfx/2026/01/9269308/t):

- Strix **Radeon 880M / 890M** — same DCN 3.5 family as the 8060S here.
- External HDMI does not come back from DPMS or console blanking; the **internal panel resumes
  fine**; **nothing in dmesg**.
- The decisive detail: *"Users must wait several minutes in the off state before attempting
  wake — immediate wake attempts succeed, but delayed wake fails consistently."* That is
  exactly our pattern: 20 s capture cycles always recover, an overnight standby does not.
- Regression: 6.17 good, 6.18 bad. Alex Deucher asked for a GitLab ticket and a bisect. No fix,
  no workaround, and no sign the ticket was ever filed.

Notes on how it relates to us: their report predates FRL-by-default and never mentions
`dcfeaturemask`, so their link is probably plain TMDS — which would mean **the wake fault is not
FRL-specific**. And this machine already runs `amdgpu.dcdebugmask=0x800` (`DC_DISABLE_IPS`,
confirmed live: `/sys/module/amdgpu/parameters/dcdebugmask` = 2048), the Sep 7 fix for the
earlier IPS-exit variant, so whatever remains is *not* the IPS path. If their bug is IPS, 0x800
may fix theirs and not ours — i.e. possibly two faults with one symptom.

Also seen: Valve's SteamOS issue #2809 (LG OLED83C4 + FRL on kernel 7.2) — FRL gives 4K144
10 bpc HDR but loses VRR, fixed by using `dc_is_hdmi_signal()` in
`amdgpu_dm_update_freesync_caps()`. Unrelated to the wake fault, but it is the same
FRL-plus-LG-OLED combination in other hands, and it is the VRR answer for our earlier question.

**Added experiment (cheapest discriminator yet, TV side):** next time it is dark, *before*
touching the computer, use the TV remote to switch to another HDMI input and back. If the
picture returns immediately, the TV's receiver was stuck and the source is exonerated outright.

## Sep 20 — audit of every newer FRL/HDMI patch, i.e. "would a backport fix this?"

David asked this back when 7.4 was the topic and I answered about VRR instead. Proper answer,
from AMD's own `amd-staging-drm-next` (ahead of 7.4): **400 display commits since 2026-06-01**;
the ones touching FRL, HDMI, idle power or resume are listed below, with what each actually does.

| commit (date) | what it is | relevant to a sink that will not lock after standby? |
|---|---|---|
| Add DC link support for FRL / HDMI 2.1 DSC over FRL (06-03) | the original FRL series | already in 7.2.6 |
| dispatch compressed FRL cap check (07-25) | DML refactor | no |
| Silence link_dpms I2C retimer failures (07-27) | logging | no |
| Fix force FRL rate debug setting (07-24) | `<` → `<=` in `force_frl_rate` | no (debug knob) |
| Split DPMS ON into parts / Remove sink usage from DPMS / indenting (07-14..20) | refactor | no |
| Gate HDMI FRL status polling on active FRL link rate (08-04) | swaps the watchdog's gate from `connector_signal == HDMI_FRL` to `frl_link_rate != 0` | equivalent for us |
| switch max FFE level cap based on FRL link rate (08-04) | FFE levels 3 → 7 above 12G | no (we run 10G) |
| Cover crtc vblank IPS self-refresh restore (08-04) | KUnit | no |
| Decide zstate_support based off Z8 global support (08-09) | power states | IPS/Z path — **already disabled here** |
| Update and revert FRL LT Timeout behaviour (08-09) | 300 ms budget, **≥16 Gbps only** | no (this is what our own patch generalises) |
| restore FRL cap on non-destructive HDMI link verify (08-09) | stops a TMDS fallback across **hotplug** | no (we never fall back) |
| Cover / Refactor hdmi_frl_status_polling_work (08-21) | KUnit + move to `amdgpu_dm_connector.c` | no |
| HDMI 2.1 FreeSync / VRR (HF-VSDB) / ALLM (08-27) | gaming features | no (but this is the VRR answer) |
| Update HDMI link rate and DSC handling for DCN60 (08-28) | DCN 6.0 | no |
| **Exit IPS before connector detection on resume (09-04)** | IPS exit ordering on resume | **closest hit — but moot here**: this machine runs `dcdebugmask=0x800` (`DC_DISABLE_IPS`), all idle power states off, since Sep 7 |
| Shorten hdmi_frl_status_polling_workqueue (09-04) | fixes the `WQ_NAME_LEN` truncation we see in dmesg | cosmetic |
| Fix HDMI FRL audio enable (09-11) | audio | no |
| Use unsigned types for FRL cap check (09-11), Test * (09-11) | types, KUnit | no |

**Verdict: a backport is possible but there is nothing in it for this bug.** Nobody upstream is
working on "sink will not lock at FRL rates after a long standby", because as far as I can find
nobody has reported it — the closest report (Strix 880M/890M, Jan 2026, delayed wakes only) was
never ticketed or bisected.

### What your kernel already has, and the gap in it

7.2.6 runs a **200 ms FRL watchdog**: `hdmi_frl_status_polling_work()` in `amdgpu_dm.c` walks
every FRL link, calls `hdmi_frl_poll_status_flag()` (a raw SCDC read over DDC), and on
`FLT_UPDATE` runs `dc_link_detect(DETECT_REASON_RETRAIN)`. So the machinery to rescue a stuck
FRL link exists and is armed while the stream is committed.

During the dark minutes it never fired. The TV never asked for a retrain.

**The gap:** `hdmi_frl_poll_status_flag()` ignores the return value of `link_query_ddc_data()`.
If the sink's DDC were unreadable, the flags read back as zero and the watchdog silently does
nothing — *indistinguishable from "the sink is happy"*. So today we cannot tell "the TV is fine
and just slow" from "the TV is not answering at all". That is the next thing to instrument: a
print of the raw SCDC byte plus the DDC read result, built into the module override we already
run, then `tools/hdmi-frl-watch.sh` on the next dark morning.

## Sep 20 20:39 — the FRL watchdog is dead code in 7.2.x, and that IS the backport David asked for

The diagnostic from 0002 was installed (module override, boot 13:45) and
`tools/hdmi-frl-watch.sh` ran for five minutes from 20:39:22 with a live 4K120 10 bpc FRL stream
and `drm.debug=0x2`. Result: **not one `FRL WATCHDOG` line**. 3664 lines in the capture, every
one of them `amdgpu_dm_atomic_commit_tail` noise. The string is present in the running module,
so the print was compiled in and never executed.

Cause, in `hdmi_frl_status_polling_work()` (amdgpu_dm.c, 7.2.6):

    if (!dc_is_hdmi_signal(dc_link->connector_signal))
            continue;
    if (dc_link->connector_signal != SIGNAL_TYPE_HDMI_FRL)   /* never true */
            continue;

`link->connector_signal` is assigned once per link from the connector type in
`link_factory.c` — `SIGNAL_TYPE_HDMI_TYPE_A` for an HDMI connector — and **nothing in the tree
ever assigns `SIGNAL_TYPE_HDMI_FRL` to it**; only `stream->signal` takes that value (which is
why our DPMS logs show `signal=100`). So the second test always continues, the loop body is
never reached, and the 200 ms FRL watchdog has never polled a link on any 7.2 system. The work
item is queued and re-queues itself forever, doing nothing.

Upstream fixed this on 2026-08-04 — *"drm/amd/display: Gate HDMI FRL status polling on active
FRL link rate"* — by gating on `frl_link_settings.frl_link_rate == 0` instead. I had listed that
commit in the audit above as "equivalent for us". **That was wrong: it is the difference between
a working watchdog and dead code.** Backported here as
`kernel-patches/0003-drm-amd-display-Gate-HDMI-FRL-status-polling-on-active-rate.patch`,
built into the same module override (3 patches, clean build).

What this changes, and what it does not:
- It makes the sink-state diagnostic from 0002 actually emit, so the next dark morning finally
  answers whether the TV is talking and whether its lanes are locked.
- It restores the automatic recovery path: if the TV raises FLT_UPDATE while dark, the driver
  will now run `dc_link_detect(DETECT_REASON_RETRAIN)` within 200 ms. **That may fix the dark
  screen outright** — or reveal that the TV never asks, in which case it fixes nothing and the
  fault is wholly inside the TV. Unknown until a dark morning with this build.
- Timeline note for the earlier claim "nobody upstream is working on this": still true in the
  sense that nobody is chasing a slow-locking sink, but one upstream commit does bear directly
  on our symptom, and it was in the list I dismissed.

## Sep 20 22:51 — ROOT CAUSE, measured: the sink reports the link DOWN and nothing retrains

With 0003 installed the watchdog runs. `tools/hdmi-frl-watch.sh` caught a real dark screen
(after login, switching to 4K120, no external picture) and polled for five minutes:
**1443 consecutive polls, every single one identical** (log:
`docs/logs/frl-watch-4k120-darkwake-20260920-2251.log`):

    FRL WATCHDOG: rate=5 update0[ddc=1]=0x43 (FRL_START=0 FLT_UPDATE=0)
                  status[ddc=1]=0x40 (clk=0 ln0=0 ln1=0 ln2=0 ln3=0 flt_ready=1 dsc_fail=0)

Decoded:

| field | value | meaning |
|---|---|---|
| both DDC reads | ok | the sink is answering; it is not asleep or mute |
| `update0` 0x43 | STATUS_UPDATE, CED_UPDATE, RSED_UPDATE | **the sink is telling us its status changed** (and reporting character / RS error updates) |
| `FLT_UPDATE` | 0 | the sink is *not* using the one flag the driver reacts to |
| `status` 0x40 | FLT_READY=1 | the sink is **ready to be trained** |
| `CLOCK_DETECTED` | **0** | the sink sees **no clock** |
| all four lane locks | **0** | **no lane is locked** |
| source side | rate=5 active, CRTC scanning 10 bpc BT2020 | the source believes the link is up and is sending video |

So the link is genuinely **down** while the source believes it is up. The sink says so, in two
different ways, every 200 ms, for six minutes — and the driver ignores both, because
`hdmi_frl_poll_status_flag()` only returns "retrain me" on `FLT_UPDATE`. There is no reconfiguration
in the journal between 22:50:53 and the picture appearing around 22:57-22:58, so once again it
recovered without source action — the sink's receiver eventually latched on by itself.

That retires the "HDR/BT2020 entry" suspicion and the "TV is happy but slow" reading: the TV is
not happy, it is unlocked and asking for attention.

**Fix written and built: `kernel-patches/0004-...-retrain-FRL-link-on-sink-loss-of-lock.patch`.**
While an FRL rate is active and the sink reports no detected clock and no locked lane, the
watchdog now requests the retrain (`dc_link_detect(DETECT_REASON_RETRAIN)`), rate-limited to one
request every 5 s. Four patches now build clean into the module override.

This is simultaneously the candidate fix and the decisive experiment:
- if the next dark screen clears within a few seconds, the diagnosis is confirmed and the driver
  behaviour (retrain on loss of lock, not only on FLT_update) is the real bug — worth taking
  upstream with these logs;
- if retraining runs and the sink still reports no lock, the retrain itself is failing and the
  next question is whether the source PHY is actually transmitting (the `clk=0` hint), which
  needs the HPO FRL encoder state dumped;
- either way the log now says which.

Local-only caveat: the 5 s limiter is a file static (one FRL link assumed), so 0004 is not an
upstream candidate as written.

## Sep 21 — first overnight with the retrain patch: the monitor came up immediately

David: *"this morning the external monitor worked immediately. I did not get an opportunity to
run the script because of it."* The four-patch module was installed 2026-09-20 23:04 and the
machine booted 23:05, so this was its first overnight test.

**Not yet evidence.** The retrain request prints through `FRL_INFO` (drm_dbg), which is silent
unless `drm.debug=0x2` is set by hand, and it was not. The journal for this boot contains no FRL
lines at all. So we cannot tell whether:
- the watchdog saw loss of lock, retrained, and fixed it in under a second (the hoped-for case), or
- the sink simply locked on its own this time, as it has on plenty of mornings before.

One good overnight proves nothing either way — the fault has always been intermittent.

**Fixed by making the event self-recording:**
`kernel-patches/0005-...-log-FRL-loss-of-lock-at-warning-level.patch` promotes the request to
`DC_LOG_WARNING` and adds a matching line when the sink reports lock again, so an ordinary
journal (no debug flag, no watching) records the pair:

    HDMI FRL: sink reports loss of lock (status=0x40) with rate=5 active -- requesting retrain
    HDMI FRL: sink lock restored (status=0x5f)

At most one line per 5 s while unlocked, nothing at all on a healthy link. Five patches build
clean. From here the confirmation is passive: over the coming days,
`journalctl -b -k | grep "HDMI FRL"` (or `--since yesterday` across boots) answers three
questions at once — does the fault still occur, does the retrain fire when it does, and does the
lock come back within a poll or two of the request.

## Sep 21 — second dark morning, nothing logged, because 0005 was never installed

David: *"i logged in and it was not working. i opened the folio and before I could run the script
it came up. I ran the command anyway"* — and `journalctl -k --since yesterday | grep "HDMI FRL"`
returned only the boot capability line.

Cause: the running module was still the **four-patch** build installed 09-20 23:04 (boot 09-21
23:47). The warning-level logging (then 0005) was built but never installed, so the retrain code
*was* live during the dark screen and said nothing. Nothing is learnable from this morning.

Also fixed the underlying mess: the local patches had grown to four files, each rewriting lines an
earlier one added, which broke the build script's already-applied check twice (0004 after 0005,
then again). They are now **one** consolidated local patch, and the series is three files:

| patch | what | destination |
|---|---|---|
| 0001 | 300 ms LTS:3 budget at every FRL rate | upstream candidate (already sent; correction pending) |
| 0002 | gate the watchdog on the active FRL rate | backport of an upstream commit |
| 0003 | watchdog diagnostics, retrain on loss of lock, warning-level records | local only |

Verified: the three apply in order to pristine 7.2.6 sources, and the module builds clean from a
reset tree. `tools/amdgpu-frl-module/build.sh` header now warns against patches that edit each
other's lines.

### The build script now resets instead of guessing (Sep 21)

Three consecutive attempts to work out whether a patch was already applied in the source tree all
failed, and each failure stopped David from installing a module that was otherwise ready:
a reverse dry-run (broken by a later patch adding lines after an earlier one's hunk), then a
content marker taken from the patch's longest added line (broken first when a later patch rewrote
that line, then again on a patch touching two files, where the marker came from one file and the
filename from the other).

`tools/amdgpu-frl-module/build.sh` no longer guesses. It stamps `$SRC/.egpu-frl-patch-stamp` with
a hash of the patch set; if the stamp matches, the tree is already exactly right and nothing is
touched. If it does not match, every file the series touches is extracted fresh from the pristine
`cachyos-<ver>.tar.gz` next to the PKGBUILD and the whole series is applied from scratch.
Verified three ways: fully-patched tree without a stamp (reset and reapplied), stamp matching
(untouched), and a hand-corrupted file (reset and reapplied). All four log strings present in the
built module each time.

## Sep 22 00:05 — the retrain fires and restores lock in about a second (first live evidence)

First boot with the three-patch series loaded. `journalctl -k -b | grep -E "frl status polling|HDMI FRL"`:

    00:05:49  200ms frl status polling starts ...
    00:05:49  sink state changed -- status=0x5e (clk=0 lanes=1111 flt_ready=1) update0=0x43 rate=3
    00:06:00  sink state changed -- status=0x40 (clk=0 lanes=0000 flt_ready=1) rate=3
    00:06:00  sink reports loss of lock (status=0x40) with rate=3 active -- requesting retrain
    00:06:01  sink lock restored (status=0x5e)
    00:06:01  loss of lock -> requesting retrain      -> 00:06:02 lock restored
    00:06:21  loss of lock -> requesting retrain      -> 00:06:22 lock restored (rate=5)

Three loss/restore pairs, each restored in **0.3 - 1.3 s** of the request. The watchdog is armed,
the gate backport works, and the retrain does what it was written to do.

**Two things this log teaches about reading the status byte:**
- `CLOCK_DETECTED` is a TMDS-era bit and reads **0 on a healthy FRL link**. The healthy state
  here is `status=0x5e`: four lanes locked, FLT_READY, clock bit clear. The dark state is `0x40`:
  FLT_READY alone, **no lane locked**. So "clk=0" in the Sep 20 capture was not the smoking gun I
  read it as — the lane-lock bits were. The retrain condition requires both, so it is correct as
  written, but the Sep 20 note overstated the clock bit.
- `update0=0x43` is constant in both states (STATUS_UPDATE, CED_UPDATE, RSED_UPDATE), which is why
  the transition log masks it.

**Open question to watch, not yet a problem:** the three losses coincide with login-time mode
changes (greeter 4K60 = rate 3, then 4K120 = rate 5), so some of these are probably the normal
disable/enable transient rather than the fault, and the watchdog is retraining over the top of a
modeset in progress. It converged each time within about a second and the display came up at
4K120, which is exactly the case that has been failing. If spurious retrains become a nuisance —
or if a modeset ever gets stuck in a loop — the fix is a debounce: require the unlocked state to
persist two or three consecutive polls (400-600 ms) before requesting, which the real fault
(minutes long) would still trigger.

Status: waiting on days of ordinary use. Check any time with
`journalctl -k --since yesterday | grep -E "HDMI FRL|frl status polling"`.

## Sep 22 08:36 — the fault reproduced with the watchdog live, and the retrain was the WRONG retrain

Overnight the watchdog was correctly idle (`polling stops` at 00:43 when the stream went away).
At the morning wake:

    08:36:01  200ms frl status polling starts ...
    08:36:01  sink state changed -- status=0x40 (clk=0 lanes=0000 flt_ready=1) rate=5
    08:36:01  loss of lock -> requesting retrain
    08:36:06  loss of lock -> requesting retrain       (and again at :11 :16 :21 :26
    08:36:31  ...                                       :36 :41 :46 :51 :56 -- twelve in all)
    08:36:57  sink lock restored (status=0x5e)
    08:37:01  loss of lock -> requesting retrain  ->  08:37:05 lock restored

So the fault is reproducible and now fully recorded: **56 seconds** with every lane unlocked at
rate 5 (4K120). Twelve retrain requests fired and **none of them worked** — note there is no
`polling starts` line between 08:36:01 and 08:37:01, and that line appears whenever a commit
re-arms the watchdog. No commit happened, so no link re-enable happened. The picture returned at
08:36:57 the same way it always has: the sink latched on by itself.

**Why the requests did nothing.** The request called `dc_link_detect(link, DETECT_REASON_RETRAIN)`.
With the sink unchanged that re-reads the EDID and leaves the link alone; it does not re-run FRL
link training. The 00:06 successes were coincidence in the other direction — each of those losses
happened *during* a login-time modeset, so a commit was coming anyway, and the restore that
followed was the modeset's own link enable, not the request.

**Fixed:** the local patch now recovers with `dc_link_dp_handle_link_loss()`, which is the path the
DP hot-plug handler uses for link loss. Despite the name it is generic — it collects the link's
master pipes, runs `link_set_dpms_off()` on each and `link_set_dpms_on()` back, which for an FRL
link re-runs link training. Its only DP-specific block is guarded by `skip_fallback_on_link_loss`,
false here. It is already called from `amdgpu_dm.c` under the same `dc_lock` this watchdog takes.

Also in the rebuilt patch:
- **Debounce of three polls (~600 ms)** before acting, so the transient at a modeset (which is what
  the 00:06 lines were) no longer triggers a re-enable.
- **All four lane bits** are now required to be clear, not three; `LANE3_LOCKED` was missing.
- **Cap of twelve attempts** (~1 minute) per episode, then one `giving up until its state changes`
  line, so a sink that cannot come back cannot drive an endless modeset loop.
- The wording changed from "requesting retrain" to "re-enabling the link (attempt N)", and the
  restore line now says how many attempts it took — which is exactly the number that will say
  whether the re-enable works.

Next dark screen decides it: `lock restored ... after 1 re-enable request(s)` means the recovery
works and the wait is over. Twelve attempts then `giving up` means the re-enable does not help the
sink either, and the remaining suspect is the source PHY not driving the wire.

## Sep 22-23 — the link re-enable works: four recoveries, including the overnight wake

First full day with the corrected local patch (boot Sep 22 08:48). Every event recorded by the
driver itself, no tooling, no watching:

| when | attempts | dark for | note |
|---|---|---|---|
| Sep 22 08:48:29 | 1 | <1 s | at the 4K120 switch after login |
| Sep 22 09:07:17 | 1 | 1 s | |
| Sep 22 10:02:27 | **0** | 1 s | unlocked and re-locked inside the debounce — no re-enable fired, which is the debounce doing its job |
| Sep 22 20:13:36 | **0** | — | unlocked, then `polling stops`: the display was being turned off, correctly left alone |
| Sep 22 22:08:07 | 2 | 10 s | |
| **Sep 23 08:34:44** | **6** | **27 s** | **the overnight wake — the case that has never recovered on its own in under a minute** |

For comparison, the same wake on the two previous mornings: **56 s** with twelve `dc_link_detect`
requests that caused no modeset at all, and **six minutes** on Sep 20 before the watchdog existed.

Three things this establishes:
- `dc_link_dp_handle_link_loss()` reaches the sink where `dc_link_detect(DETECT_REASON_RETRAIN)`
  never did. Each attempt is a real pipe dpms off/on and re-runs FRL link training; the restore
  follows an attempt every time, never independently.
- The debounce is correctly sized: one genuine transient (10:02) and one display-off (20:13) both
  passed without triggering anything.
- The 12-attempt cap was never reached and no `giving up` line was printed.

Remaining honest gaps: this is one machine and one sink, and it cannot be proven that the sink
would not have locked at the same moment anyway on the 6-attempt case — only that the 1- and
2-attempt cases restored within a second of an attempt, repeatedly. The 5 s interval is also
arbitrary; the overnight case would likely clear faster with a shorter first retry, at the cost of
more modesets.

**Upstream shape, when David decides to send anything.** The behaviour is defensible as an upstream
fix — a sink that reports every lane unlocked while the source holds an active FRL rate is a link
that needs retraining, and nothing in-tree notices. What is not upstream-shaped is the state: the
debounce counter, attempt count and timestamp are file statics assuming one FRL link, and would
need to live in `struct dc_link`. That is a mechanical change whenever it is wanted.

## Sep 23-24 — patched 7.2.7: second overnight wake recovers in 8 s; running tally

Rebuilt for 7.2.7 (boot Sep 23 18:57, module under `/lib/modules/7.2.7-1-cachyos/updates/`).

| when | attempts | dark for | note |
|---|---|---|---|
| Sep 23 18:57:10 | 0 | ~1 s | four 0x40/0x5e flaps at rate 3 during greeter bring-up — all inside the debounce |
| Sep 23 18:57:40 | 1 | 0.5 s | login, 4K60 -> 4K120 |
| Sep 23 19:31 / 20:42 | 0 | — | display switched off; correctly left alone |
| Sep 23 19:50:30 | 2 | 6.3 s | |
| **Sep 24 08:36:24** | **2** | **7.7 s** | **overnight wake** |

David's account of the morning: *"screen was blank but as SOON as I opened the folio it
immediately came up. After login everything just worked."* The journal agrees and explains it:
polling had stopped at 20:42 (output off overnight), so the blank screen before the folio was
simply the display asleep, and opening the folio *was* the wake (`polling starts` at
08:36:23.967). The sink then came up with every lane unlocked — the fault — and two re-enables
brought it back 7.7 s later. Against the old baseline of minutes, that reads as "immediately".

**Running tally since the recovery became a real link re-enable (Sep 22 08:48), across two
kernels:** seven recoveries (1, 1, 2, 6, 1, 2, 2 attempts), worst case 27 s, **zero give-ups**,
several transients correctly ignored by the debounce, every display-off correctly ignored.

**Overnight wakes specifically:**

| date | driver | result |
|---|---|---|
| Sep 20 | stock watchdog (dead code) | ~6 min dark, recovered by itself |
| Sep 22 | `dc_link_detect` retry | 56 s dark, twelve requests did nothing |
| Sep 23 | stock 7.2.7 (override not yet rebuilt) — **control** | several minutes, recovered by itself |
| Sep 23 | link re-enable (7.2.6) | 27 s, 6 attempts |
| Sep 24 | link re-enable (7.2.7) | **8 s, 2 attempts** |

## Sep 24-25 — three more recoveries; overnight wakes settle at about 27 s

| when | attempts | dark for | note |
|---|---|---|---|
| Sep 24 10:45 / 18:27 | 0 | — | display switched off, correctly ignored |
| Sep 24 11:20:14 | 3 | 13 s | a KWin modeset landed mid-episode (`polling stops/starts` at :18/:20); the attempt counter carried across it as intended |
| Sep 24 17:03:31 | 1 | 1 s | |
| **Sep 25 05:21:34** | **6** | **27 s** | **overnight wake** |

**Tally since the recovery became a real link re-enable (Sep 22 08:48):** ten recoveries —
1, 1, 2, 6, 1, 2, 2, 3, 1, 6 attempts — worst case 27 s, **zero give-ups**, the 12-attempt cap
never approached.

**A pattern in the overnight wakes.** Patched: 27 s, 8 s, 27 s. Both 27 s cases restored one
second after attempt 6, i.e. about 26 s after the wake. Attempts fire at wake +1 s and then every
5 s, and the lock always lands about a second after an attempt, so the restore time is quantised
to the retry grid. The likeliest reading: after a long standby the TV is not ready to lock for
roughly 20-25 s whatever the source does, and the re-enable is what completes the lock once it is
ready — without it the TV took minutes (Sep 20 ~6 min, Sep 23 unpatched control several minutes).
So the ~27 s floor is the TV, not the patch. A shorter retry interval would shave at most a few
seconds off it for more modesets; not worth it.

**Failure mode if a night ever needs longer:** the cap gives up after twelve attempts (~56 s) and
logs one `giving up until its state changes` line, and the system falls back to the stock
behaviour, where the TV eventually latches by itself. Safe, and visible in the journal.

## Sep 25 — no hard stop: fast retries, then once a minute (David's call)

David: *"so after 56 seconds it just...stops? why wouldn't we program a loop to have it keep
trying? as long as the display is connected anyways"*. Fair: the 12-attempt cap was insurance from
before the re-enable was known to work, and ten recoveries later it is only a way to fall back to
the old minutes-long wait on a bad night.

Rebuilt `kernel-patches/0003-...` (on pristine 7.2.7 sources):
- **First 12 attempts every 5 s** — unchanged, covers the ~25 s the sink needs after a deep standby.
- **Then once a minute with no stop**, one warning line when the slow phase starts
  (`sink still unlocked after 12 re-enable attempts -- continuing once a minute while the output is
  active`) and one per attempt after that.
- **"As long as the display is connected" was already the gate**: the watchdog is cancelled when the
  output is switched off, and a retry needs the sink to answer DDC *and* report every lane
  unlocked, so an unplugged or powered-off TV never triggers it. The once-a-minute pace bounds the
  cost in the one remaining case: the TV awake but showing another input (and possibly
  auto-switching back to the PC when it sees a fresh signal).
- **Bug found while doing this, fixed:** the debounce and attempt counters survived a display-off,
  because the watchdog simply stops being called and nothing reset them. A wake that followed an
  unfinished episode would therefore have started with the debounce already satisfied (visible on
  Sep 24 11:20:14, where attempt 1 fired in the same second as `polling starts`) and, with the new
  backoff, could have started straight in the slow phase. Now any gap of more than 2 s between polls
  resets the episode.

Built clean, no compiler warnings on the edited file, the old `giving up until its state changes`
string is gone and the new one is present. Needs install and reboot; the observation period
restarts from that boot.

## Sep 25 — backoff build live (boot 11:40:55); five more recoveries, longest yet 36 s

Verified running: the installed module (11:38) carries `continuing once a minute` and not the old
`until its state changes`.

| when | attempts | dark for | note |
|---|---|---|---|
| 11:41:04 | 0 | <1 s | greeter flap at rate 3, debounced |
| 11:41:06 | 1 | <1 s | greeter, rate 3 |
| 11:41:29 | 2 | 6 s | login, 4K60 -> 4K120 |
| 16:03:31 | 1 | <1 s | wake |
| 20:09:52 | 2 | 6 s | wake |
| **22:02:15** | **8** | **36 s** | **wake after only ~21 min off — the longest so far** |

The 22:02 case is the useful one. It needed **eight** attempts, two more than any overnight wake,
after only about 21 minutes of standby, so the TV's time-to-ready is not simply a function of how
long it slept. At 36 s it came within 20 s of where the old 12-attempt cap (~56 s) would have given
up — support for dropping the hard stop. It also shows the episode-reset fix working: polling had
stopped at 21:40:52, the wake at 22:02:15 started a fresh episode, and attempt 1 fired about a
second later in the fast phase.

**Tally since the recovery became a real link re-enable:** fifteen recoveries — 1, 1, 2, 6, 1, 2,
2, 3, 1, 6, 1, 2, 1, 2, 8 attempts — longest 36 s, **zero failures**, the slow phase not yet
reached.

## Sep 25-26 late evening — three more wakes

| when | off for | attempts | dark for |
|---|---|---|---|
| Sep 25 23:21:37 | 23 min | 3 | 12 s |
| Sep 26 00:38:07 | 21 min | 0 | <1 s — the sink locked by itself inside the debounce |
| Sep 26 01:37:01 | 52 min | 3 | 12 s |

**Tally:** seventeen recoveries (1, 1, 2, 6, 1, 2, 2, 3, 1, 6, 1, 2, 1, 2, 8, 3, 3 attempts), longest
36 s, zero failures, slow phase never reached. The 00:38 wake is the first where the sink came up
cleanly on its own after a standby and the debounce correctly stayed out of the way.

## Sep 26 14:34 — longest standby yet (12.5 h), sink locked on the first poll

Output off at 01:55:58, woken at 14:34:00. The journal shows `polling starts` and nothing else:
no `sink state changed`, no loss of lock. The transition log is edge-triggered against the last
state seen (locked, 0x5e, at 01:37:13), so silence means the very first poll read the sink locked
again — a clean wake with nothing for the patch to do. (Silence would also result if the sink
stopped answering DDC entirely, since both the log and the retry require a successful read; David
reported no dark screen, so this is the clean case.)

Worth noting: the longest standby so far produced no fault at all, while a 21-minute standby the
evening before needed eight attempts. Standby length does not predict the fault.

**Tally unchanged at seventeen recoveries, zero failures;** plus two wakes where the sink came up
on its own (Sep 26 00:38 inside the debounce, and this one on the first poll).

## Sep 26-27 — three more clean wakes; overnight wake recovers in 2 s

| when | off for | attempts | dark for |
|---|---|---|---|
| Sep 26 14:34:00 | 12.5 h | 0 | — sink locked on the first poll |
| Sep 26 14:53:25 | 3 min | 0 | — clean |
| Sep 26 15:04:50 | 3 min | 0 | — clean |
| Sep 26 15:25:23 | — | 0 | display switched off, correctly ignored |
| **Sep 27 09:01:23** | **17.6 h** | **1** | **2 s — overnight wake** |

On the 09:01 wake there is no `sink state changed -- status=0x40` line before the request. That is
correct: the log is edge-triggered and the last state recorded was already 0x40 (at 15:25:23, as
the output went off), so the wake did not change it. The episode reset still started the wake in
the fast phase, and one re-enable restored lock two seconds later.

**Tally:** eighteen recoveries, zero failures, longest 36 s; plus four wakes where the sink came up
on its own. Patched overnight wakes: 27 s, 8 s, 27 s, 2 s.

## Sep 27 — reading the sink's error counters, to look for a readiness signal

David: *"is there no way to actively poll or ping the television when 0000 is handed over instead of
1111?"* We already poll it every 200 ms; the problem is that every register read so far looks
identical while the TV is "not ready yet" and at the moment it becomes ready (status 0x40, update
0x43, FLT_READY=1), so there is nothing to trigger on — hence retrying on a fixed timer.

**HDMI-CEC, the purpose-built ping, is not available here.** The `cec` module is loaded, but amdgpu
only registers a CEC *notifier* (`cec_notifier_conn_register`), which hands the TV's physical
address to a separate CEC adapter driver. The Z13 has no such adapter: no `/dev/cec*`, no
`/sys/class/cec`. The only route would be an external USB-CEC adapter on another TV input (CEC is a
bus shared across the TV's HDMI ports); an inline adapter on this cable would break 48 Gbps FRL.

**What was added instead:** the sink's per-lane error counters, which nothing in the driver reads
although `union hdmi_scdc_ced_data` already describes them (SCDC 0x50-0x5A: 15-bit counts for lanes
0-3, a checksum, and the Reed-Solomon correction count, each with a valid flag). The local patch now
reads them only while every lane is unlocked and once when lock returns, never on a healthy link, and
logs at warning level with the time since the episode started:

    HDMI FRL: t=+0.0s unlocked -- errors ln0=0(-) ln1=0(-) ln2=0(-) ln3=0(-) rs_corr=0(-)
    HDMI FRL: t=+19.4s unlocked -- errors ln0=37(v) ...        (only on change, at most 1/s)
    HDMI FRL: t=+26.1s locked -- errors ln0=0(v) ...

What each outcome would mean:
- **Valid flags or counts start moving some seconds before lock:** the receiver wakes before it can
  lock, and that change is the moment to re-enable — one attempt instead of a series.
- **Nothing changes until the lock line:** the counters give no warning, the fixed timer stays, and
  the possible gain was at most the up-to-5 s between the TV becoming ready and the next attempt.

Built clean for 7.2.7 (no warnings on the edited file), string verified in the module.

## Sep 27 20:19 — first error-counter data (7.2.8 build, login sequence)

Two short episodes, both fixed by one re-enable:

    6G x4 (greeter)
      t=+0.0s unlocked  ln0=1235(-) ln1=2927(-) ln2=1275(-) ln3=0(-) rs_corr=32767(-)   <- 32767 = 15-bit ceiling
      attempt 1
      t=+1.1s unlocked  all 0(-)
      t=+1.3s locked    all 0(v)
    10G x4 (login, 4K60 -> 4K120)
      t=+0.0s unlocked  ln0=4(-) ln1=0(-) ln2=6(-) ln3=0(-) rs_corr=0(-)
      attempt 1
      t=+0.8s locked    ln0-3 0(v)  rs_corr=23568(v)

**Readiness signal: none in these two, and the counters look unlikely to give one.** The valid flags
stay clear for the whole unlocked period and come on exactly at lock. The numbers seen while unlocked
are leftovers from the moment the previous link fell over (the 6G episode opens with thousands of
character errors per lane and the correction counter pinned at its ceiling), and a re-enable resets
them to zero. These episodes were one attempt long, though; a long overnight episode is the real
test of whether anything stirs before lock.

**A new lead instead.** At the moment of locking at **10G**, the TV had already corrected **23,568**
symbols with Reed-Solomon forward error correction; at 6G the figure was **0**. Two readings:
- the burst that comes with acquiring lock, which would be harmless; or
- a link that is **marginal at 10 Gbit/s per lane** and stays up only because error correction is
  working hard. That would matter a great deal: a link running close to the edge is a plausible reason
  it drops at wake at all, and the fix would then be physical (cable, or the port at that rate), not
  software.

Only steady-state samples distinguish the two, and the watchdog deliberately never reads the counters on
a healthy link. `tools/hdmi-frl-errors.sh` reads them **from userspace, read-only**, over the HDMI
connector's own DDC bus (`/sys/class/drm/card1-HDMI-A-1/ddc` -> `i2c-5`, SCDC at 0x54) with
`i2ctransfer`, printing lane lock, all five counters with valid flags, and the change in corrections
between samples. Run it with the picture up at 4K120, then at 4K60 for comparison.

## Sep 27 20:33 — DESKTOP HANG, root-caused: a deadlock my patches made reachable

David: *"I left the computer and when i came back the screen was unresponsive and the computer appeared
non-responsive as well when i opened the folio."* Boot 20:19:11 ended in a power-off at 21:13; the
kernel stayed alive throughout (journald kept writing; `z13ctl-plus` logged `display reconciliation
failed err="signal: killed"` every 3 s), but anything touching the display was stuck.

Sequence (kernel log, 7.2.8 with the three-patch module):

    20:27:14  WARNING power_psr.c:236 mod_power_set_psr_event   (stock eDP PSR code, via
              dm_ism_commit_idle_optimization_state; a warning, not fatal)
    20:33:44.452  HDMI FRL: sink state changed -- status=0x40 ... rate=5
    20:33:44.870  HDMI FRL: sink reports loss of lock ... re-enabling the link (attempt 1)
    20:33:44.948 -> 20:33:46.850  five x  *ERROR* dc_dmub_srv_log_diagnostic_data: DMCUB error
    20:37:36  INFO: task kwin_wayland blocked for more than 122 seconds
              INFO: task kworker (hdmi_frl_status_polling_work) blocked ...
              INFO: task kworker (dm_ism_delayed_work_func) blocked ... on a mutex owned by kwin_wayland

The stack traces make it an ABBA deadlock on `dm->dc_lock`:
- **kwin_wayland**: `amdgpu_dm_atomic_commit_tail` took `dc_lock` (amdgpu_dm.c:11299), then, because the
  commit left no FRL stream (the output going off after David walked away), called
  `cancel_delayed_work_sync(&dm->hdmi_frl_status_polling_work)` (line 11319) — which waits for the
  running watchdog pass to finish.
- **hdmi_frl_status_polling_work**: had just decided to re-enable the link and was in
  `mutex_lock(&dm->dc_lock)` (line 2032) — waiting for kwin.
- `dm_ism_delayed_work_func` queued behind the same lock.

The pattern is upstream's: the watchdog has always taken `dc_lock` for its `dc_link_detect()`, and
commit_tail has always cancelled it synchronously under that lock. It was harmless in 7.2.x only because
the watchdog was dead code; patch 0002 revived it, and 0003 makes it take the lock far more often — every
loss of lock, which clusters exactly around display state changes. Eighteen earlier recoveries got
lucky with timing; here the display-off commit was slow (the DMCUB errors) and the 600 ms debounce
expired inside it.

**Fix (in local patch 0003, built for 7.2.8, clean):** the watchdog takes `dc_lock` with
`mutex_trylock()`. If a commit holds it, the display is being changed anyway: the pass is skipped with
`HDMI FRL: display commit in progress -- link re-enable skipped this pass` and the retry schedule tries
again. The work can therefore never block while commit_tail waits for it. Upstream's staging tree has the
same deadlock whenever an `FLT_UPDATE` retrain coincides with a stream-removing commit — worth reporting
with these traces.

**Open, new in 7.2.8:** in ~40 boots on 7.2.6/7.2.7 there was not a single `DMCUB error` nor a
`power_psr.c` warning; this boot had both. They are not the hang (the traces are unambiguous), but the
DMCUB errors slowed the display-off commit enough to open the window, and the PSR warning comes from
`dm_ism` idle-state code that also showed up blocked. Watch for either recurring:
`journalctl -k --since yesterday | grep -E "DMCUB error|power_psr"`.

## Sep 27 21:35 — trylock fix installed and exercised; the error-correction lead weakens

Boot 21:35:23 with the fix (`strings $(modinfo -n amdgpu) | grep -c "skipped this pass"` -> 1).

**The skip path fired on the first login:** at 21:37:20 (4K60 -> 4K120 switch) the sink lost lock, the
watchdog asked to re-enable, found `dc_lock` held by the mode-switch commit, logged `display commit in
progress -- link re-enable skipped this pass` and let go. Attempt 2 five seconds later went through and
lock returned at 21:37:29 (8.9 s). Precisely: this commit kept an FRL stream, so it was the harmless kind
of collision; the deadlocking kind is a commit that *removes* the stream (output going off). But the
mechanism that makes the watchdog step aside is proven under a real collision, which it never faced
before without blocking. No `DMCUB error` and no `power_psr` warning in this boot so far.

**The Reed-Solomon lead weakens.** Corrections read at the moment of lock so far:

| lock at | rate | rs_corr |
|---|---|---|
| Sep 27 20:19:26 | 6G | 0 |
| Sep 27 20:19:45 | 10G | 23568 |
| Sep 27 21:35:29 | 6G | 21078 |
| Sep 27 21:37:29 | 10G | 0 |

Large counts appear at both rates and zero at both rates, so they track the timing of the read against
lock acquisition, not the link rate. Most likely the burst of corrections while the receiver locks, not a
link that is marginal at 10G. `tools/hdmi-frl-errors.sh` (steady-state samples) would settle it
definitively, but it is now a low-priority check.

## Sep 27 21:41 — steady-state link errors at 4K120: zero (not marginal in normal running)

`tools/hdmi-frl-errors.sh`, output at 3840x2160@120 (10G x4, no mode change since the 21:37:29 lock),
12 samples 10 s apart:

    all 12 samples: lanes 1111, ln0-ln3 = 0(v), rs_corr = 0(v), change 0

Every counter valid and zero for two minutes: no character errors on any lane and not one Reed-Solomon
correction. (Whether the TV clears the counters on read or accumulates them, zero is zero.) The 10G link
is clean in steady state, so the large correction counts seen at some lock moments are the burst while
the receiver acquires lock, not a cable that is marginal during normal viewing.

**What this does NOT rule out** (corrected after David pushed back on "can never be the cable"): the
sample covered two minutes of steady state, at one temperature, with the connector seated one way. It
says nothing about link training at wake, which is the hardest moment for a cable and exactly where the
fault happens. The evidence leans toward the TV's receiver (it reports ready with no lane locked, and a
source retrain fixes it within a few attempts), but the only real test of the cable is a swap: a
certified Ultra High Speed (48 Gbps) cable for a week or two, comparing dark wakes and retry counts.

### Cable: ruled out by an actual swap (David, Sep 27)

David replaced the HDMI cable with a **certified Ultra High Speed (48 Gbps) cable about two weeks before
Sep 27, i.e. around Sep 13**. Every dark wake recorded in this runbook (Sep 19 onward: the six-minute one,
the patched recoveries, the Sep 27 night) happened on that cable. Combined with zero steady-state errors at
4K120 on it, the cable is ruled out by the swap test itself, not just by the counters. The correction
above stands as a note on method; the conclusion is now settled.

TV input port: also ruled out. David has used a different C2 HDMI input every day this week, and the
journal shows dark wakes and recoveries on each of those days.

**Where that leaves it.** Cable, input port, steady-state link quality, EDID, a converter chip (there is
none), link-training timeout (fixed) and IPS (disabled) are all excluded. What remains is the TV's
receiver sometimes coming out of standby unlocked and waiting, instead of requesting a retrain. Earlier
testing had the same setup clean under Windows, so this is not simply a defective TV: the Windows AMD
driver evidently recovers from that state and the stock Linux driver does not. That is the gap the local
patch fills, and the main argument for proposing the recovery upstream.

## Sep 27 late — code review of my own patches: the revived watchdog races link training

The "where that leaves it" paragraph above was written before I re-checked my own code. David asked me
to do that first, and the review found a real defect in what patch 0002 switched on.

**The defect.** Upstream's poll, `hdmi_frl_poll_status_flag()`, does not just read the sink's flags. It acts
on them directly, from the polling work, with **no lock held**:

- `FRL_START`: clears it in the sink.
- `FLT_UPDATE`: reads the LTP request, reprograms the training pattern and the transmitter FFE, and in the
  common case re-runs the entire link training (`hdmi_frl_perform_link_training_with_retries`). Then it
  clears the flag. None of this is logged at a level the journal keeps.
- `SOURCE_TEST_UPDATE`: reprograms the transmitter FFE and clears the flag.

A commit's own link training polls those same Update_0 flags every 2 ms (LTS:3, LTS:P) and clears them
itself. A 10G x4 training takes ~225 ms, longer than the 200 ms poll period. So a watchdog poll can land
inside a commit's training and do two kinds of damage:

- consume the `FLT_UPDATE` or `FRL_START` that the training is waiting for, which makes the training
  time out;
- reprogram the transmitter underneath it.

Upstream is only safe because patch 0002's bug kept the watchdog from ever running. Reviving the
watchdog revived this race too. It is the same class of mistake as the 20:33 deadlock: the upstream
watchdog path had never been exercised.

**Has it actually fired? No sign so far.** Any poll that sees either flag set changes the logged lock
state, so it produces a `sink state changed` line with bit 0x10 or 0x20 in `update0`. In the retained
journal (Sep 27 09:01 onward) there are 32 transitions. Every one shows `update0=0x43` or `0x41`: status,
CED and RSED updates only, never `FRL_START` or `FLT_UPDATE`. This fits the timing: a flag raised during
training lives about 2 ms, and a poll comes every 200 ms. So the race is a real hole, but there is no
evidence that it caused any of the multi-attempt recoveries. It is fixed on principle, and it is now
directly logged.

**The build (measure + fix together, David's call).** Patch 0003 point 6:

- The watchdog no longer writes to the sink or touches the transmitter. All three flags are logged at
  warning level when raised and when cleared:
  - on raise: the LTP request, Source_Test_Req and status bytes;
  - on clear: how long the flag was up.
- `FRL_START` and `SOURCE_TEST_UPDATE` get no action. `FRL_START` is bookkeeping that training does
  itself. `SOURCE_TEST_UPDATE` is a compliance-tester request.
- If `FLT_UPDATE` is still raised on two consecutive polls, nothing is servicing it; training would have
  handled it within 2 ms. The poll then requests the same full link re-enable used for loss of lock. That
  re-enable runs under the `dc_lock` trylock and re-trains from LTS:L, which clears the flag.
- Requests go every 5 s for the first three, then once a minute while the flag stays up. Every re-enable
  in the journal now states its reason: loss of lock, or an unserviced `FLT_UPDATE`.

Our two files compiled with no warnings. The module carries the new strings.

| new journal line | reading |
|---|---|
| `sink raised FLT_UPDATE ... ltp_req=...` then `cleared after N ms` (small N) | the watchdog caught a training handshake in flight and left it alone; the case the fix is for |
| `FLT_UPDATE still raised after 2 polls ... re-enabling the link` | the TV asked for a retrain that nobody was running; before this build, the watchdog did it silently and lock-free |
| `sink raised FRL_START` with no `cleared` line | the TV set FRL_START outside a training; upstream used to clear it, this build does not; tells us whether that matters |
| `sink raised SOURCE_TEST_UPDATE` | not expected from a TV; worth a look if it appears |
| none of these, as in the 32 transitions so far | the upstream flag path never ran, and the race was not a factor in the dark wakes |

**Journal command correction.** `journalctl -k` implies `-b` (current boot only), even with `--since`. A
morning check after a reboot would silently miss the previous night. From now on:

    journalctl _TRANSPORT=kernel --since yesterday | grep -E "HDMI FRL|frl status polling|DMCUB error|power_psr"

## Sep 27 22:03 — point-6 build live: the watchdog caught a training handshake in flight on the first login

Boot 22:03:17 with fbd9a64 installed. The first login modeset produced the case point 6 was built for:

    22:03:22  200ms frl status polling starts ...
    22:03:23  sink state changed -- status=0x40 ... update0=0x63 rate=3
    22:03:23  sink raised FLT_UPDATE -- update0=0x63 ltp_req=5678 test_req=0x00 status=0x40 rate=3
    22:03:23  sink FLT_UPDATE cleared after 206 ms
    22:03:23  sink reports loss of lock ... re-enabling the link (attempt 1)
    22:03:23  display commit in progress -- link re-enable skipped this pass
    22:03:24  sink lock restored (status=0x5e) after 1 re-enable request(s)     [t=+0.8s]

- `ltp_req=5678` means each lane requested a different LFSR pattern (LTP5-8). That is the normal LTS:3
  step of a link training, and that training belonged to the login commit that was still running.
- The flag was gone one poll later. "206 ms" is the poll resolution, not the flag's real lifetime.
  Training serviced it, and the persistence rule correctly did not fire.
- The loss-of-lock request also stepped aside, because the commit held `dc_lock`. The commit's own
  training brought lock 0.8 s after the episode began. (The "after 1 re-enable request(s)" wording
  counts requests, including skipped ones.)

**What the pre-fbd9a64 code would have done at that poll:** on `FLT_UPDATE` with pattern requests other
than 0xE, and with no test mode, upstream's poll does all of the following:

1. clears the sink's FRL_Rate to 0 (`hdmi_frl_LTS_clear_Link_Setting`);
2. clears the flag;
3. zeroes the training pattern;
4. starts a second, complete `hdmi_frl_perform_link_training_with_retries` in parallel with the
   commit's training.

Two trainings would have driven the same SCDC registers and HPO encoder at once. The race is no
longer theoretical: the first boot of the logging build hit its window. This is the first time the
retained journal shows the watchdog seeing `FLT_UPDATE`; the 32 earlier transitions never did.

**What it does not explain.** The slow recoveries are all at **rate 5 (10G x4, 4K120)**, and the new
build still has one:

| episode | rate | re-enables | to lock |
|---|---|---|---|
| 09:01:23 | 5 | 1 | 2 s |
| 11:30:35 | 5 | 12 | 58 s |
| 19:11:31 | 5 | 5 | 21 s |
| 20:19:44 | 5 | 1 | 0.8 s |
| 21:14:40 | 5 | 1 | 4 s |
| 21:37:20 | 5 | 2 (first skipped) | 8.9 s |
| **22:05:39** (fbd9a64) | 5 | 3 (first skipped) | 11.2 s |
| nine rate-3 episodes, 20:11-22:03 | 3 | 0-1 | 0.2-1.3 s |

At 22:05:39 no update flag was seen at all, so the lock-free flag path was not involved. The remaining
open question is narrower now: after a 10G x4 training that the driver counts as done (the rate stays
5 and the stream stays up), why does the sink sit unlocked until a second or third full re-enable?
At 6G x4 it locks almost at once.

- DMCUB errors and the `power_psr` WARN have not recurred in the three boots since the 20:33 deadlock
  boot (21:14, 21:35, 22:03). Both appeared only in that one boot.

## Sep 28 00:02 — first wake on the point-6 build: 1 re-enable, lock in 1.0 s

Output off at 22:14:16, back at 00:02:01 (1 h 48 min), rate 5 (10G x4). The sink came up unlocked (status=0x40).
The first re-enable landed, and lock followed at 00:02:02, t=+1.0 s. No update flags were raised, no commit collided with the
re-enable, and there was no DMCUB error or power_psr WARN.

## Sep 28 00:06 — 4K60 -> 4K120 switch capture: training is clean, and MY watchdog kills the fresh link

`tools/hdmi-frl-switch-capture.sh` ran three cycles (log `~/frl-switch-20260928-000611.log`). Results:

| cycle | watchdog re-enables | to lock |
|---|---|---|
| 1 | 1 | ~3 s |
| 2 | 5 | ~22 s |
| 3 | 2 | ~7 s |

(Script bug, fixed: it read the root-only `drm.debug` parameter without sudo, so the restore wrote an
empty value and debug stayed on after the run, flooding the kernel log until reset by hand.)

**1. Link training at 10G x4 is not the problem.** All 11 trainings were identical and textbook:

- FLT_READY on the first poll;
- rate 5 written;
- the TV requests LTP 5/6/7/8 about 25-80 ms later;
- all lanes report pass (LTP 0/0/0/0) about 180 ms after that;
- PASSED;
- `FRL_START = 1` read about 205 ms later;
- `LTS:P Success`, then the HDMI stream clock is enabled.

There were no FAILED lines, no retries within an enable, and no FLT_UPDATE after training. The
trainings that were followed by lock and the ones that were not are indistinguishable. (The
`HDMISTREAMCLK0_ROOT_GATE_DISABLE` line appears around some enables and not others. It does not track
the outcome.)

**2. Defect in my patch: the first re-enable fires 21-117 ms after the commit's own training
completes.** The loss-of-lock debounce (3 polls, ~600 ms) starts counting at the first unlocked poll.
During a mode switch, that poll is taken *during the commit's link training*, when the TV is
legitimately unlocked. By the time the commit reaches FRL_START, the debounce is already spent:

| cycle | commit's FRL_START | watchdog re-enable | gap |
|---|---|---|---|
| 1 | 00:06:24.905 | 00:06:24.974 | 69 ms |
| 2 | 00:06:44.049 | 00:06:44.166 | 117 ms |
| 3 | 00:07:29.472 | 00:07:29.493 | 21 ms |

When the TV did lock, it took 0.42-0.83 s after FRL_START:

- 00:06:25.442 -> 26.277
- 00:07:04.943 -> 05.365
- 00:07:35.054 -> 35.885

In none of the three cycles did the commit's link get the time it needed; the watchdog tore it down
first. Every "attempt 1" at a mode switch is therefore self-inflicted, and the same probably holds at
login and at wake (00:02:01: first re-enable 0.4 s after polling started).

**3. What remains unexplained: a trained link the TV never locks to.** After some clean trainings
(cycle 2 attempts 1-4, cycle 3 attempt 1), the TV reported 0x40 on every one of ~22 polls for the next
4.5 s, until the next re-enable. Its error counters read zero with every valid flag clear, so the
receiver was not decoding anything. Nothing in the training separates these links from the ones that
locked.

The question now: does (3) happen on its own, or is it the TV recovering from having a link torn down
~0.1 s into its lock-up (2)? Only removing (2) and repeating the capture answers that.

## Sep 28 — point 7 built: a 2 s settle window after every link training

This fixes defect (2) from the switch capture. Training start and the end of the FRL_START handshake
(LTS:P) stamp a timestamp. Unlocked polls within 2 s of it do not count toward the loss-of-lock
debounce, so the first re-enable comes at least ~2.6 s after FRL_START instead of 21-117 ms. When the TV
locks, the watchdog logs `sink locked N ms after the last link training`, which measures the latency
the window has to cover. The compile is clean (only the three known DML stack-frame warnings), and
the module carries the new string.

Test: install, reboot, then rerun `tools/hdmi-frl-switch-capture.sh` (now fixed to restore
drm.debug). Reading it:

- commit link locks within the window, no re-enable: defect (2) was causing the multi-attempt
  switches;
- clean training, still 0x40 after the window: problem (3) is real on its own and needs its own
  investigation.

## Sep 28 00:21 — settle window installed, switch capture rerun (6 cycles)

Logs: `~/frl-switch-20260928-002113.log` and `~/frl-switch-20260928-002245.log`. The script's debug
restore now works (`drm debug restored to 0`).

| cycle | watchdog re-enables | TV locked N ms after the last training |
|---|---|---|
| run 1 / 1 | 1 | 2706 (after the re-enable) |
| run 1 / 2 | **0** | 192 |
| run 1 / 3 | **0** | 1395 |
| run 2 / 1 | **0** | 195 |
| run 2 / 2 | **0** | 1524 |
| run 2 / 3 | 3 | 627 (after the third re-enable) |

**Defect (2) was real and is fixed.** Before the window, 0 of 3 switches locked on the commit's own
link; now 4 of 6 do. Two of those four (1395 and 1524 ms) would have been torn down under the old
~600 ms debounce. At least part of the "multi-attempt login switches" was the watchdog's doing.

**Lock latency is wider than the first sample suggested:** 192 to 2706 ms after FRL_START. The two
fast values (~0.2 s) are one poll after FRL_START. The 2706 ms lock (run 1/1) arrived *after* the
2 s window had expired. It survived only because the 5 s interval since the previous re-enable had
not elapsed. In the same cycle, the commit's own link was torn down 2.52 s after its FRL_START. It
might have locked too with a little more time; that cannot be told from the log.

**Problem (3) is real on its own.** In run 2/3:

- the commit's link and the links from re-enables 1 and 2 all trained textbook-clean;
- the TV stayed at 0x40 for 2.5 s, then 4.6 s, then 4.6 s;
- re-enable 3 locked in 627 ms.

The watchdog saw only two status values across both runs, 0x40 and 0x5e: never a partial lane lock.
The error counters stay invalid until lock. The TV either locks all four lanes within ~2.7 s of
FRL_START or not at all within 4.6 s. (That cycle also caught a mid-training FLT_UPDATE, ltp 5678,
which point 6 correctly left alone.)

## Sep 28 — settle window lengthened to 4.4 s (David's call)

With the 2 s window, the first re-enable could fire ~2.6 s after FRL_START, inside the measured lock
tail (up to 2706 ms). The window is now 4.4 s. With the ~0.6 s debounce, the first re-enable comes
~5 s after training, the same time each re-enabled link already gets before the next attempt.

Trade-off: a link that will never lock (a dark wake) waits ~2.4 s longer for its first retry.

The build is clean. To check it, rerun the switch capture:

- no switch whose lock latency is below ~5 s should get a re-enable;
- latencies should keep appearing in `sink locked N ms after the last link training`.

## Sep 28 00:33 — 4.4 s window live; per-link table across all four switch captures

The window works as built: the first re-enable came 5.02 s after the commit's FRL_START
(00:33:36.168 -> 00:33:41.187). This run needed 2, 1 and 0 re-enables.

`tools/hdmi-frl-links.py` (new) splits every capture into individual trained links. It covers 29
links in 12 switches; links torn down within 0.2 s by the pre-window bug are excluded below.

| | links | detail |
|---|---|---|
| locked | 12 | 193, 196, 210, 333, 421, 628, 830, 834, 1396, 1524, 1663, 2709 ms after FRL_START |
| never locked, given >= 4.5 s | 9 | status 0x40 on every poll until torn down |
| never locked, given ~2.5 s | 3 | window was 2 s then; cannot tell |

**Training is identical between the two groups:**

- LTP 5/6/7/8 -> 0 took 178-181 ms every time;
- PASSED -> FRL_START took 202-205 ms (67-71 LTS:P polls) in 27 of 29 links.

The two exceptions, where FRL_START came early (26 and 46 polls, 81 and 139 ms), both locked fast
(196 and 210 ms). That is suggestive, but n=2.

**Lock is bimodal.** Every lock came within 2.71 s of FRL_START, and no link that waited 2.7-4.6 s
locked late. So a link either locks within ~2.7 s or not at all. The extra time from 4.4 s over 2 s
bought nothing in this sample: each dead link now costs ~5 s instead of ~2.6 s.

**Roughly half of all 10G x4 links never lock** (9-12 of 21-24), and failures cluster: four dead links
in a row in one cycle, three in a row in two others. That looks more like a sink state lasting several
seconds than independent coin flips.

**Not caused by the watchdog.** The same "clean training, FRL_START=1, no picture" state was captured
on Sep 20 (11:50, 11:52) while the watchdog was still dead code, i.e. with no SCDC polling at all. The
watchdog could still change the *rate* (its SCDC reads, including the 11-byte error-counter read, run
every 200 ms during lock-up), but it is not the origin.

## Sep 28 — settle window 3 s, fast retry interval 3 s (David's call)

The per-link table showed that lock is bimodal: within 2.71 s of FRL_START, or never. The 4.4 s
window therefore only made each dead link cost more. The new settings:

- **`FRL_SETTLE_NS` = 3 s.** With the ~0.6 s debounce, every link gets ~3.6 s after FRL_START before
  it is torn down. That is above every lock measured (the maximum was 2709 ms).
- **`FRL_REENABLE_FAST_NS` 5 s -> 3 s.** It is now only a floor. The window sets the real spacing,
  so the commit's link and each re-enabled link get the same ~3.6 s, and retries run ~4 s apart
  instead of 5.
- **The fast phase** is 12 attempts over ~48 s instead of 60. That still covers the ~25 s this TV
  needs after a deep standby. The once-a-minute phase follows as before.
- **The FLT_UPDATE rate limit** follows the same interval: 3 s.

Expected saving per dead link: ~1.4 s against 4.4 s, and ~1 s against the original 5 s spacing. The
build is clean.

Check with the switch capture. Every `sink locked N ms` value should stay well under 3000. A lock at
or above ~3000 ms would mean a slow link is being torn down, and the window needs widening.

## Sep 28 00:43 — 3 s build: three switches, three first-link locks, no re-enables

Log: `~/frl-switch-20260928-004254.log`. All three commit links locked on their own, with no watchdog
re-enable:

| cycle | locked after FRL_START |
|---|---|
| 1 | 1949 ms |
| 2 | **2940 ms** |
| 3 | 441 ms |

Training was identical to every earlier link: LTP 178-181 ms, FRL_START 204-205 ms after PASSED.

**Correction to "bimodal, <= 2.71 s":** the 2940 ms lock beats the previous maximum. The 15 locks so far
(ms after FRL_START) are:

    193 196 210 333 421 441 628 830 834 1396 1524 1663 1949 2709 2940

The tail is still growing as samples accumulate. What stands is that none of the 9 links given >= 4.5 s
ever locked. The range between ~3 s and 4.5 s has almost no data. (My note that "values near 3000 mean
the window is too short" was also imprecise. The real deadline is ~3.6 s after training: the 3 s window
plus the ~0.6 s debounce. The 2940 ms lock had ~0.6 s to spare. The README now says so.)

Zero dead links in this run, against about half before, is most likely chance: failures cluster, and
n=3. The window does not affect whether a link can lock, only how long it is given.

**Decision rule going forward:** keep 3 s, and watch the `sink locked N ms` lines in the journal
(overnight wakes, logins) and in any further captures. A lock above ~3.2 s means the window should
grow.

## Sep 28 morning — first overnight wake on the 3 s build, and a 3271 ms lock that trips the widen rule

**Overnight wake 08:36:53 (rate 5, output off since 00:52:12):**

- the sink came up unlocked;
- one re-enable at 08:36:56, ~3.6 s after the commit's training, as designed;
- lock 209 ms after that training;
- ~4 s dark in all.

A second wake at 08:59:30 locked on the commit's own link, 1877 ms after training, with no re-enable.
Neither wake logged a DMCUB error or a power_psr warning.

**Login after the 00:42 boot (3 s build):** the rate-3 link locked in 65 ms. The switch to 4K120 at
00:42:28 did not lock, the re-enable came at 00:42:32, and lock followed 829 ms later.

**A lock at 3271 ms (00:32:35).** This was the login modeset right after the 00:32 reboot, at rate 3
(6G x4), with the 4.4 s build running, so it was not torn down. It is the slowest lock yet at any rate.
Under the 3 s build it would have had only ~0.3 s to spare. It trips the rule written at 00:43 ("a lock
above ~3.2 s means the window should grow").

Every `sink locked` value in the journal since the settle window arrived:

    rate 5: 192 195 208 209 209 210 332 411 440 627 829 1395 1524 1662 1877 1948 2706 2939
    rate 3: 12 43 65 141 144 148 152 160 192 199 230 334 355 844 3271

## Sep 28 day — two more slow locks, and a bug in my settle window: retry links do not get it

**Wakes on the 3 s build:**

| wake | re-enables | TV locked N ms after the last training |
|---|---|---|
| 09:29:03 | none | **3123** |
| 11:07:29 | none | 1871 |

The 3123 ms lock survived with ~0.5 s to spare. Together with the 3271 ms one (00:32), there are now
two locks above 3.1 s.

**Bug (mine, point 7):** at 17:51:26 a switch to 4K120 needed two re-enables:

- attempt 1 at 17:51:29;
- attempt 2 at **17:51:32**, 3 s later;
- lock 835 ms after the third training.

Attempt 2 is too early. A re-enabled link should get the same ~3.6 s after FRL_START as the first
one, i.e. ~4 s between attempts. The cause is `frl_debounce_polls`:

- it is reset only on lock and on a polling gap, **not when a re-enable is requested**;
- after attempt 1 it is still >= 3, so the settle window stops it growing but not firing;
- the request then goes out as soon as the 3 s `FRL_REENABLE_FAST_NS` floor elapses, ~2.5 s after
  that link's FRL_START.

This did not show on the 4.4 s build, where the old 5 s interval exceeded training plus window. It
became visible when the interval dropped to 3 s so that the window would govern. Every re-enabled link
on the 3 s build has had ~2.5 s instead of ~3.6 s. Only the commit's own link got the full window.

Fix: reset `frl_debounce_polls` when a re-enable is requested, so each new link must show three unlocked
polls after its own window closes.

## Sep 28 evening — debounce reset on re-enable + settle window 3.5 s (David's call: "build both")

- **Fix:** `frl_debounce_polls` is now reset whenever a re-enable is requested. Each re-enabled link
  must show three unlocked polls after its *own* settle window, the same as the commit's link. It no
  longer fires on the 3 s interval floor ~2.5 s after its FRL_START.
- **`FRL_SETTLE_NS` 3 s -> 3.5 s,** following the rule (locks of 3123 and 3271 ms). Every link now gets
  ~4.1 s after FRL_START.
- **Retry spacing** is now ~4.5 s (training ~0.45 s + 3.5 s window + ~0.6 s debounce). The fast phase
  of 12 attempts takes ~55 s. The once-a-minute phase is unchanged.

The build is clean (only the three known DML stack-frame warnings).

**How to check:**

- in a multi-attempt episode, consecutive `re-enabling the link (attempt N)` lines should be ~4.5 s
  apart, not 3 s;
- every `sink locked N ms` value should stay below ~4100.

## Sep 29 18:44 — back at the TV: the debounce-reset fix and the 3.5 s window confirmed

The build installed Sep 28 21:31 was first exercised at the Sep 29 18:44 boot. Log:
`~/frl-switch-20260929-184554.log`, plus the journal.

**Retry spacing is fixed.** Capture cycle 1 needed four re-enables:

| attempt | at | time since the previous link's FRL_START |
|---|---|---|
| 1 | 18:46:11.339 | 4.08 s |
| 2 | 18:46:15.747 | 3.95 s |
| 3 | 18:46:20.211 | 3.96 s |
| 4 | 18:46:24.675 | 3.96 s |

Consecutive attempts were 4.41-4.46 s apart, where the old bug gave 3 s (Sep 28 17:51). Every link got
~4 s, the first link and each re-enabled one alike, as designed.

**Locks in this boot** (ms after training):

- rate 5: 1877, 212, 366, 2208;
- rate 3: 828, 1127, 35, 132, 147.

All are well under the ~4100 ms deadline.

**Point 6 again:** at 18:45:58 the watchdog caught `FRL_START` raised during a rate-3 training
(status already 0x5e), left it alone, and training cleared it 205 ms later.

**Dead links are still clustered:** four in a row in cycle 1, then a lock. Totals over all six
captures, excluding links torn down in under 1 s by the old bug:

| FRL_START raised | locked | never locked |
|---|---|---|
| early (0-46 LTS:P polls, 4-139 ms after PASSED) | 3 | 0 |
| normal (67-71 polls, ~205 ms after PASSED) | 15 | 16 |

The three early-FRL_START links all locked within ~215 ms. The one in cycle 1 (link 4) also trained
unusually fast: LTP 5/6/7/8 -> pass in 68 ms instead of ~180. The count is still small (3/3 against
15/31, p ~0.1), but it is the only thing yet that separates good links from bad on the source-visible
side. It suggests that on the good links the TV's receiver is already locked, or nearly so, by the time
LTS:P starts.

No DMCUB errors and no power_psr warnings.

## Sep 29 18:49 — HDR off: 4 of 4 links at 10G x4 locked first time

David turned HDR off in KDE at 18:49 and reran the switch capture. `kscreen-doctor -o` afterwards showed
HDMI-A-1 with:

- `HDR: disabled`;
- `Wide Color Gamut: disabled`;
- `Color resolution: automatic (10)`.

So the change is SDR/BT.709 signalling in place of HDR/BT.2020. The bit depth stayed at 10 and the FRL
rate stayed at 5.

| link | re-enables | locked after FRL_START |
|---|---|---|
| 18:49:44, the HDR-off modeset itself | 0 | 1087 ms |
| capture cycle 1 | 0 | 116 ms |
| capture cycle 2 | 0 | 506 ms |
| capture cycle 3 | 0 | 694 ms |

Training was identical to every HDR-on link (LTP 180-181 ms, FRL_START after 67-68 polls). All three
capture links had *normal* FRL_START timing and still locked, so an early FRL_START is not required
for a good link.

**How much this proves:** with HDR on, links with normal FRL_START timing locked 15 times out of 31
(~48%). Four locks in a row at that rate would happen by chance ~5% of the time. HDR-on runs have
also produced clean streaks (Sep 28 00:43, 3/3). So this points at HDR/BT.2020 entry, but it is not
yet proof.

**What would settle it:** a larger paired run in one sitting, so the time-of-day and warm-up clustering
affects both arms equally:

- `CYCLES=10` with HDR off;
- then `CYCLES=10` with HDR on.

If HDR off stays at or near 10/10 while HDR on loses about half its links, HDR entry is the trigger
for the never-lock state. That was the leading suspect on Sep 20; this is the first data on it.

## Sep 29 18:57 — HDR off, 10 cycles: better, but dead links still happen

Log: `~/frl-switch-20260929-185732.log`, with HDR still off.

- **9 of 10 switches** locked on the first link, with no re-enable.
- **Cycle 7** lost three links in a row, and the fourth locked in 211 ms.
- **Cycle 2** locked before the watchdog's first poll ever saw it unlocked: LTP pass in 67 ms and
  FRL_START on the first LTS:P poll.
- **Tool fixes, both for cycle 2:**
  - `hdmi-frl-links.py` had labelled that link "never locked". It now reports "LOCKED (never seen
    unlocked; < 200 ms)".
  - The capture's "locked after ~10 s" for cycle 2 was its 8 s fallback wait, now 3 s.

**Tally, all captures** (links torn down < 1 s by the pre-window bug excluded):

| | links locked | never locked | lock rate | first link of a switch |
|---|---|---|---|---|
| HDR on (Sep 28 - Sep 29 18:46) | 18 | 16 | 53% | 10 locked, 5 never |
| HDR off (Sep 29 18:49 onward) | 13 | 3 | 81% | 12 locked, 1 never |

**Early FRL_START** (fewer than 60 LTS:P polls, i.e. the TV asks for video almost at once): 7 of 7 locked,
all within ~215 ms, at either HDR setting. Every dead link so far had normal FRL_START timing, raised
~205 ms after PASSED. It looks as though the TV raises FRL_START early when its receiver has already
acquired the link, and falls back to raising it on a ~200 ms timer when it has not. Links in that
second group lock later (0.1-3 s) or never.

**Reading:**

- HDR off lowers the dead-link rate (19% against 47% of links), but does **not** remove it: cycle 7
  is three dead links in a row with HDR off.
- HDR/BT.2020 entry is therefore at most an aggravating factor, not the cause.
- The difference is still not conclusive (roughly p ~0.07). The HDR-on arm was also collected on
  other days, at other times, and partly with other builds.
- The same-session control, `CYCLES=10` with HDR back on, is still needed to compare like with like.

## Sep 29 20:24 — same-session control, HDR on: HDR is NOT the factor

Log: `~/frl-switch-20260929-202424.log`. `kscreen-doctor -o` confirmed HDR enabled and Wide Color Gamut
enabled, at 10-bit.

- **9 of 10 switches** locked on the first link, with no re-enable.
- **Cycle 8** lost one link; the re-enabled link locked in 211 ms.
- **Links:** 10 locked, 1 never (91%).

| session | HDR | links locked / never | first link of a switch |
|---|---|---|---|
| Sep 29 18:57 | off | 10 / 3 | 9 of 10 |
| Sep 29 20:24 | **on** | 10 / 1 | 9 of 10 |

Under matched conditions HDR on did as well as HDR off. The earlier 53%-vs-81% gap came from comparing
different days, times and builds, not from HDR. **HDR/BT.2020 is ruled out** as the trigger for the
never-lock state. Leave HDR on.

What the sessions do show is that the dead-link rate varies **between sessions**:

- about half of links on Sep 28 00:06-00:34 and Sep 29 18:46;
- about 1 in 10 this evening.

Something about the TV's (or the link's) state at the time matters more than any setting tested so far.

**New maximum lock latency: 3295 ms** (cycle 2). The current deadline is ~4.1 s (3.5 s window + ~0.6 s
debounce), so there was ~0.8 s to spare. Keep watching; widen if a lock comes within ~0.5 s of the
deadline.

**Early FRL_START:** cycles 6, 7, 9 and 8/link 1 (0-20 LTS:P polls) all locked within 211 ms. That is
now 11 of 11 across all captures. Every dead link (20 of them) had normal ~205 ms FRL_START timing.

## Sep 30 01:10 — overnight hang: eGPU Thunderbolt link dropped at idle, NVRM storm, machine wedged

Report (David, morning): the laptop was making a repeating wake/connect-style sound, both screens were
black, and a hard power-off was needed. After the reboot the TV showed nothing until after login.

**Journal of boot -1 (18:44 -> 01:10:31):**

    01:04:15.986  amdgpu: 200ms frl status polling stops ...      <- output off (DPMS); last amdgpu line
    01:10:30.739  thunderbolt 1-0:2.1: retimer disconnected
    01:10:30.739  pcieport 0000:00:01.2: pciehp: Slot(0-1): Link Down / Card not present
    01:10:30.739  thunderbolt 1-2: device disconnected                (boltd: Core X V2 disconnected)
    01:10:30.903  NVRM: Xid 79, GPU has fallen off the bus; Xid 154 -> recovery action "OS Reboot"
    01:10:30.985  nvidia-drm: Removing device (v4 G10 teardown entry; gpuLost=true)
    01:10:30.991+ NVRM: kgmmuInvalidateTlb ... failed / mmuWalkUnmap failed / virtmemDestruct failed
                  -- ~6,300 lines within about a second --
    01:10:31.035  (journal ends)

**What it is not:** the amdgpu FRL watchdog. It had been stopped since 01:04:15, because polling stops
when the output switches off, and there is no amdgpu line of any kind between then and the end. The
first failing event is on the USB4/Thunderbolt link to the Core X V2, at idle, ~6 minutes after the
displays went off.

**What it looks like:** the eGPU hard-loss path.

- The link drops; the GPU is lost.
- The patched nvidia-drm teardown correctly skips hardware-touching calls.
- NVRM then floods TLB-invalidate/unmap failures while memory is freed against the lost GPU, and
  the machine stops logging within about a second.

Two separate questions:

1. Why did the TB link drop at idle? Unknown. No earlier `retimer disconnected` or Xid 79 exists in the
   retained journal (Sep 27 onward).
2. Why does a GPU loss take the whole machine down, instead of leaving it running without the eGPU
   as C7 intends?

**State after the reboot (08:34):** `boltctl` shows the Core X V2 *disconnected*, no NVIDIA device on
the bus, nvidia-smi fails. This matches the Sep 5 pattern: after a hard power-off during an eGPU
freeze, the laptop EC holds the USB4 host wedged until a power-button drain. See
`z13-egpu-freeze-ec-recovery`.

The TV side at this boot:

- 4K60 link locked at 08:34:11, during the login screen;
- relocked at 08:34:14;
- 4K120 after login locked in 978 ms, with no re-enable.

The source was sending a picture during the login screen. A black TV there is what the greeter drew
on that output, or the TV was still waking; it is not a link failure.

**Recovery (08:41):** David unplugged the TB cable, switched the enclosure off, waited ~10 s, switched it on and replugged. The eGPU came straight back: Core X V2 `authorized`, 5070 Ti on the bus, Gen3 x4 (the standing cap), P8 idle, patched 615.71.09 module loaded, no Xid. **No laptop EC drain was needed this time**, so the Sep 5 EC-wedge pattern I suggested did not apply. The stuck part this morning was the enclosure side, and an enclosure power cycle plus replug cleared it. Try that first next time; do the EC drain only if the enclosure cycle does not bring it back.

## Sep 30 — why the eGPU loss took the whole machine down (investigation, part 1)

**What stopped, and when:**

- **Journal:** ends at 01:10:31.035, 0.3 s after the link drop.
- **The storm was far bigger than the log shows:** 6,808 lines were written, and journald also reported
  4,969 kernel messages it *missed*, i.e. ~11,800 NVRM messages in 0.3 s.
- **Every message fails fast** with `status=0xf` = `NV_ERR_GPU_IS_LOST`. They are immediate
  failures, not timeouts.
- **Last sign of life:** one file write at 01:10:37 (`~/.config/Claude/TransportSecurity`). After that
  there are **zero** file writes in `/home`, `/var/log`, `/var/lib/systemd` or `/var/tmp` for 7 h 20 min.
  The same tree normally sees about one write a minute (40 between 00:30 and 01:10:30: Steam caches,
  Chrome, Claude, the user journal).
- **Conclusion:** the whole kernel stopped within ~6 s of the drop, not just the displays or KWin.
- **The repeating sound fits a hard lockup:** the HDA DMA ring keeps replaying its last buffer when the
  CPUs stop. The last sound was most likely the KDE device-removed chime for `usb 8-1: USB disconnect`
  at 01:10:30.935.

**Where the storm came from:** RM freeing clients' GPU memory on the lost GPU. By count:

| messages | path |
|---|---|
| 1,432 | `kgmmuInvalidateTlb ... failed` |
| ~1,300 | `mmuWalkUnmap` failures and asserts |
| 818 | `pEntries != NULL @ gmmu_walk.c` |
| 225 | `dmaFreeMapping_GM107: error updating VA space` |
| 70 | `virtmemDestruct_IMPL: memmgrFree failed` |

The frees belong to clients c1d00011, c1d00012 and c1d00159.

**C7 does not cover this path.** C7's log-once is on the *interrupt* path (`intr.c`, "Failed GPU reg
read") and its guards are in nvidia-drm master set/drop. C5's G10 guard skips the hardware-touching
calls in `nv_drm_remove`. None of them touch RM's memory-teardown path (`virtmemDestruct` ->
`dmaFreeMapping` -> `mmuWalkUnmap` / `kgmmuInvalidateTlb`), which still walks GPU page tables and
asserts on every level after the GPU is gone. This was the first real drop on the 615.71.09 + C7
module (built Sep 27 for 7.2.8).

**Why there is no stack trace:** `nowatchdog` is on the kernel command line (CachyOS default, in
`/etc/default/limine`). `/proc/sys/kernel/{watchdog,nmi_watchdog,soft_watchdog}` are all 0, so a
soft or hard lockup is completely silent. The kernel has `CONFIG_EFI_VARS_PSTORE=y`, so a
*panic* would be saved to EFI pstore and recovered into `/var/lib/systemd/pstore` at the next boot.
It is currently empty.

**What is established:**

- The machine hard-locked within ~6 s of an idle eGPU link drop.
- In that window, RM's memory-teardown path ran unguarded on a lost GPU and flooded the log.

**What is not established:** which code path locked the CPUs. The flood is the obvious suspect, and the
teardown touches hardware paths after the loss, but nothing yet ties the lockup to a specific call.

## Oct 1 20:34 — kernel 7.2.8-1 -> 7.2.8-2 dropped the amdgpu override; C8 went in with the NVIDIA hook

- `linux-cachyos` 7.2.8-1 -> 7.2.8-2 (a CachyOS pkgrel bump). The amdgpu override exists only under `/usr/lib/modules/7.2.8-1-cachyos/updates`, so the 22:09 boot loaded the **stock** amdgpu, with no FRL watchdog. David saw the old symptom at once: TV dark at the login screen, picture only when the login switch to 4K120 retrained the link. Fix: rerun `tools/amdgpu-frl-module/build.sh`, which fetches the 7.2.8-2 source itself, then reboot.
- The NVIDIA pacman hook rebuilt 615.71.09 for 7.2.8-2 at 20:35 from the tree HEAD, which already carried **C8** (`c26ac2d2`). The installed `nvidia.ko.zst` contains the three C8 log strings, so C8 is live from the 22:09 boot.
- Oct 1 08:32 (7.2.8-1, patched): an overnight wake needed 7 re-enables and 31 s, a bad-session wake of the kind seen on Sep 28. 11:53: FLT_UPDATE caught mid-training again, left alone, one re-enable, lock 2914 ms after training.

## Oct 2 — build.sh: CachyOS pkgrel-only rebuilds, and a header-shadowing bug found on the way

**Why the rerun failed:** `linux-cachyos` 7.2.8-2 has no published PKGBUILD. The CachyOS git repo still
says `pkgrel=1`, so `build.sh` refused ("no matching source"). The -2 kernel is a toolchain rebuild of
-1: `/proc/version` shows clang 23.1.1 (was 22.1.8). Its `.config` matches 7.2.8-1 exactly apart from
15 compiler-probed lines (`*_VERSION`, `CC_MS_EXTENSIONS`, `WARN_CONTEXT_ANALYSIS`). There is no
source change.

**Changes to `build.sh`:**

- **`reuse_pkgrel_rebuild`:** when the PKGBUILD's version has the same upstream x.y.z as the running
  kernel and only the pkgrel differs, the script compares the running kernel's `.config` with the one
  the existing source was last built against. Toolchain-probed symbols are ignored. If nothing else
  differs, it symlinks `src/cachyos-<running>` to that tree. Any other difference still refuses, and
  the differing lines are printed.
- **Each successful build records its `.config`** as `<source>/.egpu-kconfig-<kver>`, the reference for
  the next comparison.
- **Cleanup never deletes a source tree** that the running kernel or the kernel being built reaches
  through such a symlink. For the old kernel it removes only the object tree, the built `.ko` and
  `/usr/lib/modules/<old>`.
- **Bug found by the first -2 build:** `makepkg`'s `prepare()` had left `.config` and
  `include/generated/` in the source tree. kbuild searches `$(srctree)/include` before
  `$(objtree)/include`, so 7.2.8-1's `utsrelease.h` won and the module came out with vermagic 7.2.8-1.
  The existing vermagic check refused to install it. 7.2.8-1's `autoconf.h` would have shadowed the
  running kernel's in the same way. On 7.2.8-1 the two matched, so the defect never showed.
  `build.sh` now runs `make mrproper` on the source tree when any generated config or headers are
  present, so everything generated comes from the object tree (a copy of the running kernel's headers).

The result: a build-only run gives vermagic `7.2.8-2-cachyos`, with all three patch markers present and
only the three known DML warnings. A cleanup dry run keeps the shared 7.2.8-1 source and tarball.

## Oct 6 — kernel 7.2.9-1: override dropped again; build.sh assumed source tree = pkgrel

`linux-cachyos` 7.2.8-2 -> 7.2.9-1 (Oct 3). The TV was dark at login again (stock amdgpu). The
rebuild failed with "the fetch did not produce src/cachyos-7.2.9-1": the PKGBUILD matched (7.2.9-1)
and makepkg worked, but CachyOS names the tarball and tree by its own tag revision, `_tagrel`
(`_srcname=cachyos-${_major}.${_minor}-${_tagrel}`), not by pkgrel. 7.2.9-1 has `_tagrel=2`, so
the tree is `src/cachyos-7.2.9-2`. At 7.2.8-1 both were 1, which hid the assumption.

**`build.sh` fix:** read `_tagrel` from the PKGBUILD and link `src/cachyos-<running>` to the real
tree. `reuse_pkgrel_rebuild` (Oct 2) had the same assumption and now uses the `_tagrel` name too.

**Result:**

- all three patches applied unchanged to 7.2.9;
- vermagic `7.2.9-1-cachyos`, all patch markers present;
- 0 compiler warnings (the old DML stack-frame warnings are gone on 7.2.9);
- the cleanup dry run keeps the 7.2.9 tree and drops 4.4 GB of 7.2.8 leftovers.

## Oct 6 — automatic rebuild hook for the amdgpu override (David's call)

The override has now been dropped by three kernel updates, and the warning hook meant to catch that
was never installed. In place of a warning, `pacman-hook/zy-amdgpu-frl-rebuild.hook` now rebuilds the
module during the update:

- it builds as the user (`build.sh --build-only`, `KVER=<new kernel>`, fetching the source if needed);
- it installs as root (`build.sh --install-only`);
- it cleans up old kernels' leftovers.

It runs after the kernel's own initramfs hook and after the NVIDIA rebuild hook. It never fails the
transaction, and prints what to run by hand if a build fails.

**`build.sh` changes:**

- new `--install-only` mode;
- `KVER=` targeting documented;
- every privileged step goes through `as_root`, which runs directly as root and otherwise uses sudo.
  No password prompt can occur inside a pacman transaction.

**Tested:**

- the build half as the hook runs it (KVER=7.2.9-1-cachyos, 2 s with the tree already built);
- the missing-kernel detection (7.2.9-1 already has the override; -lts skipped).

The root half is exercised by the install test below or by the next kernel update.

## Oct 8 — first update through both hooks; the eGPU needed a replug (cold-boot tunnel, not the driver)

The Oct 8 15:51 update installed `nvidia-utils` 615.71.09 -> 615.78.08 and `linux-cachyos`
7.2.9-1 -> 7.2.9-2. Both hooks worked unattended:

- **`nvidia-egpu-rebuild`:**
  - ported the tree to 615.78.08 with `patches-615.78.08` (prepared on Oct 7);
  - applied all 8 patches and built and installed in 38 s;
  - its `git fetch` failed, but the tag was already local.
- **`zy-amdgpu-frl-rebuild`:** its first real run built and installed the TV fix for 7.2.9-2 in 74 s.

After the reboot the eGPU did not appear until David replugged the cable at +212 s. Then the router
showed, along with `external GPU detected` and `NVRM 615.78.08`. This is the documented **cold-boot
USB4 tunnel** fingerprint: the enclosure's USB HID enumerated at boot, but no `thunderbolt 1-2`
router, and `usb4_port link=none` until the replug. The new driver is not involved: no tunnel means
no PCI device, so nothing to probe, and the same happened on Oct 7 with 615.71.09.

**Tally rows** (enclosure attached; "warm" = a reboot that started seconds after a clean shutdown):

| Date | Kernel | BIOS | Boot | Result |
|---|---|---|---|---|
| Oct 1 22:09 | 7.2.8-2 | 314 | ? | **success** (NVRM loaded ~6 s into boot; seen in that boot's log on Oct 2) |
| Oct 7 15:50 | 7.2.9-1 | 314 | after a hard power-off / crash | FAIL (USB HID only, no router, whole boot) |
| Oct 7 15:52 | 7.2.9-1 | 314 | warm | FAIL |
| Oct 7 16:06 | 7.2.9-1 | 314 | warm | FAIL |
| Oct 8 15:56 | 7.2.9-2 | 314 | warm (post-update) | FAIL, replug at +212 s fixed it |
| (Oct 7 15:02) | 7.2.9-1 | 314 | | excluded: no enclosure USB at boot, so not attached or off |

**What was checked:**

- **Still in place:** the root-port wake pin (`00:01.1/.2` `control=on`, `active`); `host_reset` at its
  default (no `=0` on the cmdline); BIOS 314.
- **7.2.9 stable changelog:** no thunderbolt/USB4/typec/ucsi/xhci changes. The only USB4 mention is an
  amdgpu DP-tunnelling assert, so the kernel-version correlation is probably coincidence.
- **The pattern:** every September success was a **cold power-on**, and every failure here is a **warm
  reboot**. One hypothesis: on a warm reboot the enclosure stays powered and its router keeps
  link state, so the host's USB4 link falls back to USB3. Unproven; it needs a cold-boot sample on
  7.2.9 to separate "warm reboot" from "kernel 7.2.9".

**Online check, Oct 8 (since the Aug 25 verdict).** Nothing fixes this machine's failure mode, which
is `usb4_port link=none`: the USB4 link is never negotiated at boot.

- **AceLan "thunderbolt: Fix PCIe device enumeration with delayed rescan" (Jan-Feb 2026): not merged**,
  and not in 7.2.9. Westerberg: "This is not a TB issue, it's a PCIe issue", meaning PME/GPE handling
  on AMD. AMD (Limonciello) said they would keep digging. The workaround found in that thread,
  runtime PM off on the tunnel root ports, is what our `99-usb4-tunnel-ports-awake.rules` already
  does. It also targets a different failure: link up, but pciehp misses the device.
- **"thunderbolt: Assert downstream port reset on shutdown" v4 (Jun 2026):** applied to
  `thunderbolt.git/next`, not yet in a CachyOS kernel. At shutdown it sends DPR so attached devices
  see a disconnect at once. It is restricted to **TB3 devices; USB4 routers are excluded**, and boltd
  reports the Core X V2 as generation USB4. So it does not apply as-is, though it is the
  closest thing yet to the warm-reboot hypothesis: the device is never told the host went away.
- **"thunderbolt: Quiesce AMD NHI during suspend" RFC (Jul 2026):** an s2idle resume hang with a dock
  on AMD Phoenix. A different problem; not merged.
- **kernel bugzilla 221822, `tb-retry.patch` (Aug 2026):** retry with backoff on CL/TMU/USB3/PCIe tunnel
  setup, for Strix Point + CalDigit TB5. Out of tree, with no maintainer reply. It acts after the
  router exists; our failure has no router, so it does not apply.
- **linux-usb, Jul 2026: "ucsi_acpi ... PPM init failed" on another Strix Halo box:** maintainers called
  it OEM EC/PD firmware. This machine shows only the benign `GET_CURRENT_CAM command failed`, not a
  PPM init failure.
- **CachyOS #1021 (Sep 2026):** same laptop (GZ302EA, BIOS 311) with a GPD TBT5 (JHL9480) and an RTX 4090.
  The bridge becomes inaccessible after enumeration. A different symptom; open, no fix.
- **ASUS BIOS:** 314 (2026-08-31) is still the newest for the GZ302EA; there is no 315.

Conclusion: still "live with the replug". Worth testing locally: whether a **cold power-on** succeeds
where warm reboots fail, since all four Oct 7-8 failures were warm reboots.

## Oct 15 — new "8K/10K HDMI 2.1" cable: 4K120 trains every time and never locks; we advertise 0 FFE levels

David swapped in a new cable sold as "8K/10K, VRR, HDR, HDMI 2.1 certified". The old certified
48 Gbps cable had locked 4K120 at 08:36 and 10:58 the same day. The new one failed at 12:59-13:00,
16 links with 0 locks, while 4K60 (6G x4) locked at once. The switch capture
(`~/frl-switch-20261015-130502.log`, 3 cycles, ~39 links at rate 5) shows:

- **Every training PASSED:** LTP 5/6/7/8 -> 0, then FRL_START after 33-34 LTS:P polls (~205 ms).
- **0 locks within the ~4 s settle window, on every link.** One lock came 38.7 s after the last
  training (cycle 2), with no source action in between.

That is the same "trains but never locks" signature tallied since Sep 28, but at 100% instead of
~20-50%. A cable swap changing the rate of that failure ties it to **signal margin**. LTP patterns pass
while the TV fails to lock to the real FRL stream when the eye is marginal.

**Lead: `Max FFE_Levels = 0` in every training log.** In HDMI 2.1 FRL training the source declares
how many TxFFE (pre-emphasis) levels it supports, and the sink may request "next FFE" (LTP 0xE) when
the channel needs equalization. In 7.2.9 amdgpu, `dc->debug.limit_ffe` is declared in `dc.h`
and **never assigned anywhere**, so Linux always advertises 0 levels. If the sink asks anyway, the
training code turns it into LINK_RESULT_LOWER_LINKRATE. The hardware path exists: DCN 3.5's
link encoder has `prog_eq_setting = dpcs32_program_eq_setting`, which programs FFE levels 0-3
through the VBIOS transmitter-control table, the same mechanism the vendor driver uses. The training
loop already steps `current_FFE` 1-3 on 0xE requests. Nothing turns it on.

**Hypothesis (unproven):** with 0 FFE levels, a lossy channel trains on LTPs but the TV cannot lock
to live data. Advertising FFE levels would let the TV ask for the pre-emphasis it needs. This could
also explain part of the ~20-50% dead links on the old cable.

**Proposed experiment:** a runtime-switchable `amdgpu.frl_ffe_levels` parameter (default 0 = stock
behaviour), then an A/B in one boot with the switch capture at 0 and at 3, on both cables.

## Oct 15 — patch 0004 built: `amdgpu.frl_ffe_levels` (TxFFE A/B)

`kernel-patches/0004-local-amdgpu.frl_ffe_levels-...patch` adds a module parameter that sets the
number of TxFFE levels advertised in SCDC Config_1 at every link training, in place of the
never-assigned `dc->debug.limit_ffe`.

- **Default 0 = stock behaviour**, bit for bit the same training as before.
- **Runtime-writable** (`0644`): `/sys/module/amdgpu/parameters/frl_ffe_levels`, read at each
  training, so the A/B needs no reboot once the module is installed.
- **Logs (warning level, only when the value is non-zero):**
  - `sink requested next TxFFE -> level N (advertised M, rate=R, poll P)` for every 0xE request;
  - `trained rate=R with TxFFE level N after K request(s) (advertised M)` at each PASSED.
- **Build:** 7.2.9-2, 0 warnings. `modinfo -p` shows the parameter.
- The switch capture's timeline now shows the FFE lines too.

**A/B procedure, one boot, both cables:**

1. `cat /sys/module/amdgpu/parameters/frl_ffe_levels` -> 0. Run the switch capture (baseline).
2. `echo 3 | sudo tee /sys/module/amdgpu/parameters/frl_ffe_levels`. Run the capture again.
3. Swap to the other cable, repeat 1-2.
4. `python3 tools/hdmi-frl-links.py ~/frl-switch-*.log` for the per-link table.

Readings:

- **The TV never asks for FFE** (no `sink requested next TxFFE` lines even at 3): the FFE hypothesis
  is wrong for this sink, and the never-lock state is something else.
- **It asks, and links at level 1-3 lock where level 0 did not:** the signal margin story holds, and a
  non-zero default is the fix candidate (with a decision on which level).
- **It asks, trains at a higher level, and still does not lock:** FFE is not sufficient; back to the
  sink's post-FRL_START behaviour.

## Oct 15 13:43-13:55 — FFE A/B on the new cable: the TV never asks for FFE. Hypothesis falsified.

Patch 0004 installed (`frl_ffe_levels` readable at 0, then set to 3 at runtime). Switch capture,
new cable, three cycles each:

| setting | trainings at 10G x4 | PASSED | "next FFE" requests | locks | log |
|---|---|---|---|---|---|
| FFE levels = 0 | 29 | 29 | n/a | 1 (first link of cycle 2, 2687 ms) | `frl-switch-20261015-134256.log` |
| FFE levels = 3 | 42 | 42 | **0** | **0** | `frl-switch-20261015-134847.log` |

With three levels on offer, every training logged `trained rate=5 with TxFFE level 0 after 0
request(s) (advertised 3)`. The LG C2 passes LTP 5/6/7/8 at level 0 and never requests
equalisation, so the FFE lever does not exist with this sink. **The FFE hypothesis is wrong.** Patch
0004 stays in the tree as an inert, documented knob (default 0, identical to stock) and as a record
of the test; it is not a fix.

**What the day's data does establish:**

- Training at 10G x4 is not the failure point with either cable: 110 of 110 trainings PASSED today.
- The failure is the sink not locking to the live FRL stream after FRL_START. The new cable raises
  that from ~20-50% (certified cable, Sep 28-Oct 2 tallies) to ~97% (2 locks in ~80 links today).
- A late lock is possible after all: cycle 2 of the 13:05 run locked **38.7 s** after the last
  training, during the once-a-minute phase, with no source action. The September "within 2.7 s or
  never" rule was a product of tearing links down at ~4-5 s; given long enough, a marginal link
  sometimes locks on its own. That is the TV's receiver re-acquiring, not the source.
- LTP passing while live data does not lock means the LTP check is more tolerant than live-stream
  lock (scrambled, FEC-coded super blocks), i.e. the eye at 10G is marginal on the certified cable
  and bad on the new one. Nothing on the source side has changed that so far.

**Remaining source-side knob (speculative):** force a non-zero TxFFE level at training start
regardless of sink requests (`dpcs32_program_eq_setting(level)` where level 0 is programmed at
FLT_READY). The sink not *asking* does not prove pre-emphasis would not help the live-data eye; it
only says the LTP check is satisfied. Reversible at runtime; one more parameter. Unproven.

**Practical position:** the new cable is unfit for 4K120 with this source and TV; the certified
cable is the better of the two but still marginal.

## Oct 15 14:05 — certified cable back: 6 of 6 first links lock in 61-485 ms

Same boot, same `frl_ffe_levels=3` (both runs; the parameter was not reset to 0 between them, so this
is not a 0-vs-3 comparison, which no longer matters since the TV never requests FFE), only the cable
swapped back to the certified 48 Gbps one. Two captures, three cycles each:

| run | first-link locks | lock latency after training | re-enables | FFE requests |
|---|---|---|---|---|
| 14:05 (`frl-switch-20261015-140542.log`) | 3/3 | 231, 423, 199 ms | 0 | 0 |
| 14:07 (`frl-switch-20261015-140706.log`) | 3/3 | 61, 485, 455 ms | 0 | 0 |

Against the new cable in the same hour: ~2 locks in ~80 links. The cable is the whole difference,
and with the certified cable this session is a clean one (compare Sep 28 sessions at ~50% dead).
Two early-FRL_START links (LTS:P polls 100 and 89) locked in 199 and 61 ms, extending that
observation to 13 of 13.

New cable: same length as the certified one, no issue at 4K60 or elsewhere; it cannot carry 10G x4
to this TV reliably. The certified cable is the daily cable.

## Oct 15 — patch 0004 extended: `amdgpu.frl_ffe_force` (forced pre-emphasis test)

The TV never requests FFE, so `frl_ffe_levels` is inert for it. `frl_ffe_force` (0-3, default 0,
runtime-writable) starts every training at TxFFE level N instead of 0: the `prog_eq_setting` call at
FLT_READY, which the stock code makes with level 0, is made with N. Everything else in training is
unchanged, and the sink can still step the level if it ever asks. With 0 the call is the stock one.

Each PASSED now logs `trained rate=R with TxFFE level N after K request(s) (advertised M, forced F)`.

**Test, new cable as the test bed** (it fails ~97% at level 0, so any gain is visible at once):

    for L in 1 2 3; do echo $L | sudo tee /sys/module/amdgpu/parameters/frl_ffe_force; bash tools/hdmi-frl-switch-capture.sh; done
    echo 0 | sudo tee /sys/module/amdgpu/parameters/frl_ffe_force

Readings:

- a level lifts the new cable's first-link lock rate well above ~3%: pre-emphasis helps the live-stream
  eye; test the same level on the certified cable over a few days against its 20-50% bad-session rate;
- no level changes anything: the source-side knobs are exhausted; the fault is the sink's receiver
  margin at 10G and the certified cable plus the watchdog is the answer;
- training starts failing at a level (FAILED / lower link rate): that level over-drives the link;
  the lower levels still tell the story.

## Oct 15 14:34 — forced TxFFE 1/2/3 on the certified cable: safe at every level, 9/9 first-link locks

`frl_ffe_force` installed; certified cable; three captures of three cycles, one per level:

| forced level | first-link locks | lock latency after training | training | log |
|---|---|---|---|---|
| 1 | 3/3 | 111, 61, 59 ms | PASSED x3, `TxFFE level 1` | `frl-switch-20261015-143449.log` |
| 2 | 3/3 | 185, 114, 116 ms | PASSED x3, `TxFFE level 2` | `frl-switch-20261015-143620.log` |
| 3 | 3/3 | 1542, 19, 266 ms | PASSED x3, `TxFFE level 3` | `frl-switch-20261015-143804.log` |

- No level over-drives the link: training passes at all three, the TV still sends FRL_START on
  schedule, and lock follows. So forcing pre-emphasis is safe with this TV at every level.
- No efficacy signal here, as expected: this is a clean session for the certified cable (6/6 at
  level 0 an hour earlier), so there was nothing to improve. The discriminating run is the new
  cable, where level 0 locks ~3%.
- Early-FRL_START links (LTS:P polls 100, 93, 70) locked in 111, 59 and 19 ms: now 16 of 16.

## Oct 15 14:43-14:57 — forced TxFFE on the new cable: no effect. Source-side knobs exhausted.

New cable, three cycles per level (level 2 skipped; 1 and 3 bracket it):

| forced level | trainings at 10G x4 | PASSED | locks | log |
|---|---|---|---|---|
| 0 (earlier today) | 29 + 42 | all | 1 (2687 ms) + 0 | `134256`, `134847` |
| 1 | 42 | 42 | **0** | `frl-switch-20261015-144303.log` |
| 3 | 42 | 42 | **0** | `frl-switch-20261015-145104.log` |

Pre-emphasis at the maximum level changes nothing: training still passes, FRL_START still arrives at
~205 ms, and the TV still never locks to the live stream within ~4 s. On the certified cable the same
levels locked 9/9, so the knob works and is harmless; it just does not address what this TV needs on
a marginal cable.

**Verdict for the whole Oct 15 series:**

- Training is never the failure (152 of 152 PASSED today across both cables and all settings).
- The LG C2's live-stream lock after FRL_START is what fails, and its probability is set by the
  cable (certified: 0-50% dead per session; the new one: ~97%), not by anything the source can
  signal: advertised FFE (never requested), forced FFE (no effect), timing (settle window, retry
  spacing) only change how fast a retry comes.
- Patch 0004 stays in the series as two inert, default-0 knobs with the experiment recorded in its
  message; stock behaviour is unchanged with both at 0.
- Working configuration: the certified 48 Gbps cable + the watchdog (0001-0003). The new cable goes
  back.

What remains unexplained is why the certified cable has bad sessions at all. The one source-visible
correlate is still the early-FRL_START pattern (16 of 16 locked fast), which says the TV sometimes
has the link acquired before FRL_START; what decides that is on the TV side.

## Oct 16 — 7.2.10-1: the hook lost the network mid-update; build.sh now fetches the release tarball itself

**What happened.** The Oct 15 15:05 update installed `linux-cachyos` 7.2.10-1. The `zy-amdgpu-frl-rebuild`
hook ran at 15:06:36, its `git pull` of the CachyOS PKGBUILD checkout failed at once
(`Failed to connect to github.com:443 after 81 ms`), and `build.sh` treated that as fatal. The hook
printed its failure banner in the pacman output, which was not noticed. Today's 15:08 boot loaded the
**stock** amdgpu, and 4K120 did not come up: the TV sat unlocked with no watchdog to retrain it.

**A second problem on the rerun.** By Oct 16 the CachyOS PKGBUILD had moved to 7.2.11-1 (no package in
the repos yet), so `build.sh` refused ("PKGBUILD is at 7.2.11-1 but the running kernel is 7.2.10-1").

**Fixes in `build.sh`:**

- `git pull` is best-effort: three tries 10 s apart, then it carries on with the local history.
- New `fetch_release_tarball`: when the PKGBUILD's version is not the running kernel's, walk the
  checkout's PKGBUILD history for the commit whose version matches, read its `_tagrel`, and download
  `https://github.com/CachyOS/linux/releases/download/cachyos-<ver>-<tagrel>/...tar.gz` directly
  (254 MB, ~6 s). The tree is equal to what `makepkg --nobuild` produces: their `prepare()` applies
  only `.patch` entries in `source[]`, the base list has none, and the `.config` it copies in is
  removed by `make mrproper` anyway.
- Order: release tarball first, then the pkgrel-rebuild reuse, then refuse.

Verified: 7.2.10-1 built from `cachyos-7.2.10-1`, all four patches applied, 0 warnings, vermagic
correct, both FFE parameters and the watchdog strings present.

**Still open:** the hook's failure is only a banner in pacman's scroll-back. A boot-time catch-up
(a oneshot service that runs `amdgpu-frl-rebuild` when the running kernel lacks the override) would
have repaired this on the next boot without anyone reading the banner. Not built yet.

## Oct 23 — 7.3.0-4 booted on the stock amdgpu: the hook has never had network. Fixed; 7.3 series ported.

**Root cause (my bug).** pacman 7.1 runs every hook in a fresh network namespace with only loopback
unless the hook declares `NetworkAccess = allowed` (alpm-hooks(5); `DisableSandboxNetwork` in
pacman.conf is the global switch). The `zy-amdgpu-frl-rebuild` hook never declared it, so its
`git pull` failed in 1 ms ("Failed to connect to github.com:443 after 1 ms") on Oct 15 (7.2.10-1)
and again on Oct 22 (7.3.0-4), while the rest of the machine was online. The Oct 8 run that
"worked" never touched the network (the source was already on disk), so the download path had
never once succeeded inside pacman. The Oct 16 retry logic could not help. The NVIDIA hook has the
same flaw; its `git fetch` falls back to local tags, which is enough until a new driver version.

**Fixes:**

- `NetworkAccess = allowed` in both `pacman-hook/*.hook` files (install below).
- `build.sh`: a CachyOS repo-only pkgrel rebuild ahead of their PKGBUILD git (7.3.0-4 installed,
  git at 7.3.0-3) is built from the newest PKGBUILD's source tag **only when** that tag is also
  the newest release CachyOS has published for the version (`git ls-remote` on CachyOS/linux); no
  other tag is then possible. This kernel has no `CONFIG_MODVERSIONS`, so the tag proof is the
  only guard and an unproven tag refuses.
- `build.sh`: per-kernel patch series. `kernel-patches/<major>.<minor>/` replaces the default set
  when it exists.
- **`kernel-patches/7.3/`** (0001, 0003, 0004):
  - 0002 dropped: upstream in 7.3 (the polling gate now tests `frl_link_rate == 0`).
  - 0003: the polling worker moved to `amdgpu_dm_connector.c` in 7.3; the trylock +
    `dc_link_dp_handle_link_loss` hunk is retargeted there, unchanged. Everything else applies
    with zero fuzz.
  - 0004: 7.3 reads the FFE level through the new `hdmi_frl_get_max_ffe_level()`, which still
    caps at `dc->debug.limit_ffe` (0 on Linux). `frl_ffe_levels=0` keeps that call, so 0 is
    still exactly stock.
  - Built for 7.3.0-4: 0 warnings, vermagic correct, watchdog and FFE strings present.

Install (once): copy the two hooks, then install the built module and reboot:

    sudo install -m 644 pacman-hook/zy-amdgpu-frl-rebuild.hook /usr/share/libalpm/hooks/zy-amdgpu-frl-rebuild.hook
    sudo install -m 644 pacman-hook/nvidia-egpu-rebuild.hook /etc/pacman.d/hooks/nvidia-egpu-rebuild.hook
    bash tools/amdgpu-frl-module/build.sh

## Oct 23 — AMD's reply to 0001: superseded by d6751306 (220 ms), which this LG still overruns

Jerry Zuo (AMD) answered the Sep 19 submission of 0001: covered by two AMD changes:

- `ae5df7bc` "Fix HDMI2.2 LT timeout duration" (in torvalds/linux after v7.3): the FLT loops are
  timed from their start instead of counted, so 200 ms (300 ms >= 16G) is now exact.
- `d6751306` "Adjust HDMI FRL LT timeout" (agd5f amd-staging-drm-next, Oct 16): the < 16G
  timeout goes 200 -> **220 ms**.

Measured against every capture (`frl-switch-*.log`; time from the first FLT_UPDATE poll to
PASSED, which is what the new code times), LG C2, 10G x4:

| cable | trainings | median | p90 | max | > 220 ms | > 250 ms |
|---|---|---|---|---|---|---|
| certified 48G | 79 | 207 ms | 250 ms | 257 ms | 20% | 10% |
| uncertified "8K" | 193 | 227 ms | 240 ms | 247 ms | 50% | 0% |

So 220 ms still fails about one training in five on the daily cable; 0001 (~300 ms at every rate)
stays. When ae5df7bc reaches a CachyOS kernel, 0001 conflicts (the counted loop is gone) and is
rebased to a one-line change of `poll_timeout_ns`.

## Oct 23 — test series `kernel-patches/7.3-amd-lt`: AMD's LT timing on the LG before asking for more

Before replying to AMD, measure their fix on this TV. The series replaces our 0001 with AMD's
code and keeps 0003 (watchdog, diagnostics) and 0004 (inert at 0) on top; neither touches the
FLT loops' timing.

- 0001-TEST: `link_hdmi_frl.c` = AMD's file as of `ae5df7bc` (loops timed from their start: 200 ms
  FLT_READY, 300 ms >= 16G, 1 s FLT_no_timeout) + `d6751306`'s one line (220 ms below 16G). It
  includes the two upstream hunks between 7.3 and ae5df7bc (16G branch, no-timeout restructure);
  the staging commits that rework the FLT_no_timeout compliance path are left out (need dc_link
  fields 7.3 lacks; only a compliance tester sets FLT_no_timeout).
- `build.sh`: `PATCH_SERIES=7.3-amd-lt` picks it; the 300 ms sanity check is skipped only then
  and the tree's timeouts are printed instead. Plain `build.sh` and the pacman hook keep the
  default series.

Prediction from the captures (time first poll -> PASSED, certified cable): ~20% of 4K120
trainings exceed 220 ms, so expect `FAILED - Timeout waiting for FLT_UPDATE` followed by a retry
in about one training in five.

Procedure (certified cable, 4K120):

    # A: ours (installed)  -> reboot, CYCLES=20 bash tools/hdmi-frl-switch-capture.sh
    PATCH_SERIES=7.3-amd-lt bash tools/amdgpu-frl-module/build.sh   -> reboot, CYCLES=20 capture
    bash tools/amdgpu-frl-module/build.sh                          -> reboot (back to ours)

## Oct 23 — 7.3 sends 4K60 as TMDS; the switch capture waited forever at 4K60. Fixed.

First A/B attempt: `cycle 1: TV not locked at 4K60 after 60s -- skipping this cycle`, every cycle.
7.3 marks a stream FRL only above the 600 MHz TMDS limit (`dc_stream.c`: `pix_clk <
HDMI2_TMDS_MAX_PIXEL_CLOCK` -> `SIGNAL_TYPE_HDMI_TYPE_A`), so 4K60 8-bit (594 MHz) is TMDS; on 7.2
it trained FRL at 6G x4. No FRL stream means no watchdog polling and no "sink state changed" line,
which the capture used as its 4K60 lock signal. The picture was fine.

Confirmed on 7.3.0-4 (11:34:13): switching to 4K120 trained rate 5, "frl status polling starts",
sink locked 2909 ms after training -- the watchdog runs as on 7.2 whenever an FRL stream exists.
The `rate=6` training at boot (11:27:10) is the detection-time max-rate probe, not the picture.

Also on 7.3: stock advertises **3** TxFFE levels (the 0004 line says "advertised 3, forced 0" at
the default), so something in 7.3 now sets `dc->debug.limit_ffe`; the earlier note that 7.3 still
advertises 0 was wrong. 0004 at 0 leaves the stock value alone, so behaviour is stock either way.

Capture fix: at the FROM mode the tool checks the newest "frl status polling starts/stops" line
this boot; anything but "starts" means the mode is TMDS and the cycle goes straight on. Each 7.3
cycle is therefore a TMDS -> FRL 4K120 training, like a cold link-up.

## Oct 23 — A/B on 7.3.0-4, certified cable, warm TV: ours (~300 ms) vs AMD (220 ms)

Switch captures, 20 cycles each, 4K60 (TMDS on 7.3) -> 4K120; `tools/hdmi-frl-flt-time.py`
(FLT_UPDATE loop time from "Poll for FLT_UPDATE" to PASSED/FAILED, what AMD's code times):

| build | log | trainings | FAILED-timeout | PASSED loop time |
|---|---|---|---|---|
| ours, 0001 ~300 ms | `frl-switch-20261023-114202.log` | 29 | 0 | 196-244 ms, median 208; 9 of 29 > 220 ms |
| AMD ae5df7bc + d6751306 | `frl-switch-20261023-115124.log` | 28 | 4 (14%), all at 221 ms | 181-221 ms, median 203 |

Every AMD timeout was followed by the driver's own retry ("Retry count = 2 out of 3"), which
passed ~0.4 s later; no lower-rate fallback, no dark screen. So on a warm TV AMD's 220 ms works,
at the cost of a ~0.4 s retry on one link-up in three to seven. Not yet tested: DPMS wake with
AMD's build (the case 0001 was written for; the TV was measured slower there).

Two AMD cycles needed a manual switch: the capture's TMDS check read the newest "frl status
polling starts/stops" line, and the stop line is only printed when the work was pending at that
instant (cancel_delayed_work_sync returned false at 11:54:12). Those cycles have 0 trainings.

## Oct 23 — 7.3 regression: 4K60 drops from 10-bit FRL to 8-bit TMDS (no HDR at 4K60)

Seen by eye: at 4K60 the TV no longer enters HDR mode; at 4K120 it does. Cause, upstream:

- v7.2 `amdgpu_dm.c` clamped the colour depth to the sink's max TMDS clock only for
  `stream->signal == SIGNAL_TYPE_HDMI_TYPE_A`.
- v7.3 `amdgpu_dm_connector.c` clamps for every HDMI endpoint (`if (is_hdmi_ep)
  adjust_colour_depth_from_display_info(...)`), FRL-capable sinks included.

The LG reports 600 MHz max TMDS. 4K60 10-bit needs 742 MHz, so 7.3 lowers it to 8-bit (594 MHz),
and `dc_stream.c` then demotes the stream to TMDS. 4K120 fits no depth under 600 MHz, the clamp
gives up and leaves 10-bit, so 4K120 stays FRL 10-bit with HDR. This also explains the capture
finding that 4K60 has no FRL link on 7.3. Not caused by the local patches (none touch this).

## Oct 23 — 0005 (7.3 series): no TMDS colour-depth clamp for HDMI FRL streams

`kernel-patches/7.3/0005-local-do-not-clamp-HDMI-FRL-colour-depth-to-the-max-TMDS-clock.patch`:
`if (is_hdmi_ep)` -> `if (is_hdmi_ep && stream->signal != SIGNAL_TYPE_HDMI_FRL)` in
`fill_stream_properties_from_drm_display_mode()`. Why it is safe:

- ordering: `dc_create_stream_for_sink()` runs `update_stream_signal()` before the timing exists,
  so at the clamp `stream->signal` is the sink's signal (HDMI_FRL for the LG; 4K120 could not be
  FRL otherwise). `update_stream_signal()` runs again after the fill and still demotes to TMDS
  anything that fits under 600 MHz at the chosen depth;
- bandwidth: `dc_validate_stream()` checks the FRL link, and
  `amdgpu_dm_create_validate_stream_for_sink()` walks depths best-first, so a depth that does not
  fit FRL falls back to the next one;
- TMDS-only HDMI sinks and DP-to-HDMI dongles keep 7.3's clamp.

Built for 7.3.0-4 with 0001/0003/0004 (default series): 0 warnings. The AMD test series stays in
`kernel-patches/7.3-amd-lt/` (DPMS-wake test skipped by decision: the warm-TV result was enough).

Expected after install: at 4K60 the journal shows "HDMI FRL: trained rate=3" (6G x4) and "frl
status polling starts", and the TV enters HDR at 4K60 again.

## Oct 23 — 0005 installed: 4K60 HDR back; login screen "No signal" on 1 of 2 boots

4K60 in the session: FRL rate 3 (6G x4), 10-bit, TV in HDR mode again. 0005 confirmed.

Login screen (folio closed, so the TV is the only lit output), two boots, same kernel and module:

| | 12:22 boot | 12:31 boot |
|---|---|---|
| console link-up, rate 3 | locked | locked |
| greeter link-up | trained, then unlocked with errors ~0.9 s later | same |
| second training | +1.12 s | +1.06 s |
| final state | locked, 0 errors, stable to login | same |
| TV showed | **"No signal"** until login (4K120 modeset) | **login screen** |

At warning-level logging the two boots are indistinguishable, so the failure is not visible from
the source: the TV reports all lanes locked while showing "No signal". Before 0005 the greeter's
4K60 was TMDS 8-bit on 7.3 and came up both times. On 7.2 (FRL greeter) the same symptom was
reported Sep 30 and Oct 2.

**Correction to the Sep 30 entry:** "a black TV there is what the greeter drew on that output … not
a link failure" was written without asking what the TV showed. It shows "No signal" with the link
locked, so the greeter drawing nothing is not the explanation.

Open, by decision: keep 0005 and watch. If it recurs: (A) workaround -- greeter-only 8 bpc in
/var/lib/plasmalogin's kwinoutputconfig.json so its 4K60 goes TMDS (extend
`tools/greeter-hdmi-4k60.sh`); or (B) root cause -- one boot with `drm.debug=0x2` on the kernel
command line to see the full training/stream sequence of the three link-ups.

## Oct 23 — reply sent to AMD (Jerry Zuo), on-list (amd-gfx, dri-devel)

Contents: the A/B of AMD's 220 ms (4/28 timeouts, each retried ~0.4 s later) against our ~300 ms
(0/29; max 257 ms over ~270 trainings), asking for 300 ms at every rate; plus the 7.3 colour-depth
clamp regression with the 0005 one-line fix, offered as a proper patch. TV: LG C2, firmware
43.21.74. If AMD takes the offer: rebase 0005 onto amd-staging-drm-next and send it with
git send-email.

## Nov 9 — 7.3.3: a wake left the TV dark until a cable replug (detection's rate-6 test mid-recovery)

12:39:23 wake: rate 6 training, then rate 5 (picture), sink unlocked, watchdog re-enable 1 at
12:39:28 trained rate 5. At 12:39:30.27 another rate 6 training, then the sink raised FRL_START
and the FRL_START handler retrained at rate 6. From there every watchdog line says "rate=6
active", re-enables 2-13 (12:39:34-12:41:05) logged NO training at all, and the TV stayed dark
until the cable was replugged at 12:41:18 (rate 6, rate 5, six re-enables, locked at +28 s).

Reading of the source (link_detection.c, identical in 7.3.0, 7.3.1 and 7.3.3 apart from an eDP
hunk): every link_detect() runs verify_link_capability(); for an FRL sink with fewer than two
HDMI connectors it is always destructive -- link_set_all_streams_dpms_off_for_link(), then
hdmi_frl_verify_link_cap() trains at the sink's max (the C2's HF-VSDB says Max_FRL_Rate 6). At a
normal wake the following commit re-enables the stream at rate 5. At 12:39:30 nothing did, and the
watchdog's dc_link_dp_handle_link_loss() only cycles pipes that have a live stream, which would
explain the re-enables that trained nothing. Not yet known: why no stream came back, and why
rate 6 tests show up at every wake on 7.3.3 (17 in two boots) but never in the Oct 23-24 7.3.0
logs. Only the one wake got stuck so far.

Decision: evidence first. `tools/frl-wake-debug/install.sh` sets drm.debug=0x6 at every boot and
raises the journal cap to 3G (the watchdog's per-poll debug line is ~5/s). Rescue meanwhile:
Meta+Shift+D, then a replug. Candidate fixes after the capture: 0006 skip the destructive FRL test
when the link has an active stream (the existing skip_frl_pre_training path); watchdog falls back
to a full re-detect + commit when no stream is enabled.

Also committed: `tools/thermal-logger.sh` (Oct 24 folio-closed power-offs: asus_wmi 0x6d ~1.5 min
before each, no FCH reset reason -- consistent with an EC power cut; logger never run yet).

## Nov 9 20:44 — second stuck wake, captured at drm.debug=0x6: root cause found

Condensed trace: `docs/logs/2026-11-09-2044-wake-stuck-drm-debug-condensed.log` (per-poll lines
dropped). Sequence:

1. 20:44:12 TV drops HPD (powering on), 20:44:14 reconnects: detect, destructive FRL test at
   rate 6, new stream committed at rate 5 -- the normal wake.
2. 20:44:18.79 sink status 0x00; watchdog re-enable 1: two trainings fail "FLT_READY not set by
   sink" (the TV's receiver is still restarting), the third passes at rate 5 (20:44:19.87).
3. 20:44:20.10 and 20:44:20.63 the TV pulses HPD twice. Each link_detect() runs
   verify_link_capability_destructive(): link_set_all_streams_dpms_off_for_link() commits
   dpms_off=true on the live stream, then hdmi_frl_verify_link_cap() trains at rate 6 and
   disables the encoder output. amdgpu_dm logs "dc_sink didn't change", so
   dm_restore_drm_connector_state() does nothing (it forces a commit only when the sink pointer
   changed) and only a hotplug uevent goes out.
4. 20:44:21.17 KWin answers the uevent with a commit of the same HDMI stream: dc_commit_streams
   takes 11 ms, no link enable, no training -- the stream stays dpms_off.
5. Watchdog re-enables 2-12 do nothing at all (dc_link_dp_handle_link_loss() only cycles master
   pipes with dpms on; there are none), hence "rate=6 active" and no training lines.
6. 20:45:51 0 streams, 20:48:15 a fresh stream (Meta+Shift+D): rate 5, locked in 2 s.

So the dark screen is a stock DC/DM gap: a destructive FRL capability test on an HPD pulse from
an unchanged sink turns the active stream off and nothing turns it back on. Our watchdog is not
the cause (it only provides the re-enable that the TV answers with HPD pulses) but cannot
recover from it either. Still open: why the 7.3.0 logs (Oct 23-24) show no rate-6 tests.

Proposed real fix (0006, not built yet): in should_verify_link_capability_destructively(), for
an FRL-capable HDMI sink, skip the destructive test when the link is active with a stream on it
-- the condition upstream already applies under panel_patch.skip_frl_pre_training, made
unconditional. The verified cap from the earlier test stays in use.

## Nov 9 — 0006 (7.3 series): no destructive FRL test on a live link with an unchanged sink

`kernel-patches/7.3/0006-local-no-destructive-FRL-link-test-on-a-live-link-with-an-unchanged-sink.patch`,
in `should_verify_link_capability_destructively()` (link_detection.c): a new `else` after the
skip_frl_pre_training branch skips the destructive test when a pipe's stream is on this link,
`stream->sink == link->local_sink` (detection kept the old sink: same EDID, so it still has
sink_signal HDMI_FRL and the earlier verified cap) and the link is active. Cold plug, a wake after
the compositor removed the stream, or a changed EDID still get the full test.

Built for 7.3.3-1 (`build.sh --build-only`): all five patches applied to pristine, 0 warnings.
Expected after install: an HPD pulse during the picture shows "dc_sink didn't change" with no
"FRL LINK TRAINING: Validation" / rate 6 training after it; normal wakes keep their rate-6 test
(the stream was removed while the TV was off). The drm.debug capture stays on to see the next HPD.

## Nov 10 — first day on 0006: two slow locks, no stuck stream

Booted 09:11 with 0006 (installed module == the --build-only build). Two dark periods, both the
old sink-side slow lock at 10G x4, both ended by the watchdog with no source-side stall:

| | event | re-enables | dark |
|---|---|---|---|
| 09:12:27 | login, greeter 4K60 -> session 4K120 | 7 | ~32 s |
| 15:17:22 | TV back on at the lock screen (HPD low 15:17:15, new sink, edid same=0) | 10 | ~45 s |

15:17:22 was a real reconnect (prev_sink NULL), so the destructive rate-6 test ran as 0006
intends. No HPD pulse arrived while a stream was live, so 0006 was not exercised yet. Every
re-enable trained rate 5 (the Nov 9 signature, "rate=6 active" with no trainings, is absent).

The Meta+Shift+D press at the lock screen left no trace: no commit between 15:17:23 and the lock
at 15:18:08, and display-rescue always commits a mode change. Plasma does not run global
shortcuts while the screen is locked, so the rescue only works after unlocking; the lock at
15:18:08 came from watchdog re-enable 10. 45 s is the longest slow lock on record (was 36 s).


## Nov 30 — NVIDIA 620.73.04: running UNPATCHED since Nov 7; set ported; hook re-port gap fixed

The Nov 7 update moved `nvidia-utils` from 615.78.08 to 620.70.06, and the Nov 30 update to
620.73.04 (pacman.log; an earlier version of this entry said 620.73.04 for Nov 7). With no `patches-620.73.04/` the hook did what
`FALLBACK_UNPATCHED=yes` says: it built the pristine tag ("OK: nvidia 620.73.04 installed for
7.3.6-3-cachyos ... -- UNPATCHED"). So the eGPU has run with none of E1/C2/C3/C5/C7/C8 since then.

**Port** (`patches-620.73.04/`, details in its README):
- E1 and C7 apply clean.
- C2, C3, C5 and C8 are hand-ported around NVIDIA's new code at the same spots:
  - TDISP DMA readiness and the FallenOffBus event worker;
  - the `controlCmd` extraction in `_issueRpcLarge`;
  - single-GPU `_gvaspaceInternalFree`;
  - `gps.h`, which 620 deleted.
- C6 is dropped: NVIDIA made the identical `os_cond_acquire_rwlock_*` fix.
- C4 is dropped: 620 ships its own `pci_error_handlers`, on by default
  (`NVreg_EnablePCIeErrorRecovery=1`). They fence with `NV_FLAG_IN_PCIE_ERROR_RECOVERY`, then
  `NEED_RESET`, then `slot_reset` (identity check, config restore, bus mastering off), then
  `DISCONNECT`. The first build with C4 failed on the redefined `nv_pci_error_detected` and
  `nv_pci_slot_reset`.
- C5's AER hook (`rm_cleanup_gpu_lost_state`, which sets `PDB_PROP_GPU_IS_LOST`) moved into
  NVIDIA's `nv_pci_error_detected` for every fatal state.
  - It marks the pci_dev `perm_failure`, so on my reading of `pcie_do_recovery` NVIDIA's
    `slot_reset` is then skipped. Not tested on hardware.
  - The end state is the same either way: replug.

**Build:** 7.3.6-3-cachyos, all five modules 620.73.04, 84 compiler warnings, none on a port line.
The six patches apply to a pristine tag and give a tree identical to the one built.

**Hook gap (bug in `nvidia-egpu-rebuild`):** the port step ran only when the tree version differed
from `nvidia-utils`. After the fallback the tree was on `egpu-620.73.04-auto` at the pristine tag,
so a re-run saw 620.73.04 == 620.73.04 and either did nothing or rebuilt the pristine tree. Its
own "Re-run when it does" advice could not work.

Fixed: when the versions match, the tree has no eGPU patches (`patches_present` fails) and a set
for that version exists, the hook re-ports and forces the rebuild. `--check` now prints
"tree is 620.73.04 WITHOUT the eGPU patches and a patch set now exists -- re-porting 620.73.04".

**Install:**
1. `sudo bash pacman-hook/install-hook.sh` (copies the fixed hook)
2. `sudo nvidia-egpu-rebuild`
3. Reboot.

**Verify after the reboot:**
- `modinfo -F version nvidia` gives 620.73.04.
- `grep -c os_pci_is_thunderbolt_attached ~/open-gpu-kernel-modules/kernel-open/nvidia/os-pci.c` is non-zero.
- `journalctl -k -b | grep -i "external GPU detected"`.

## Nov 30 21:54 — link drop on the patched 620 driver, then an oops in nvidia-modeset; C9 built

First boot on the patched 620 set. The USB4 link dropped by itself at 21:54:35. RM handled the loss
as designed (G10, Xid 79, C5 sink `detector_class=1`, C8, C7), and the link came back 5 s later.
gamescope aborted, and its exit freed a dma-buf through the already-freed `nv_drm_device`. That
ended in a GPF in `nvkms_sema_down` ("reboot is needed").

- **Cause:** `nv_drm_remove()` frees `nv_dev` straight away, but open DRM files, GEM objects and
  dma-bufs outlive removal and read it when released. This is NVIDIA's own lifetime, unchanged
  since 615. The C7 line that printed GPU ID 0x3d8 instead of 0x6300 was already reading freed
  memory.
- **Fix, C9** (`patches-620.73.04/09-C9-nv-dev-lifetime-after-removal.patch`):
  - `nv_dev` is freed by a `drm_managed` release action at the final `drm_dev_put`;
  - the kapi `DestroySurface` and the GC6 blocker refcount accept the NULL device that removal
    leaves behind.
- **Analysis:** `docs/2026-11-30-nvkms-oops-use-after-free.md`; log in `docs/logs/`.
- **Build:** clean on 7.3.6-3-cachyos. The seven patches apply to a pristine tag and match the
  built tree.
- **Status:** confirmed in four real removals (Nov 30 22:34; Dec 1 02:01, 02:12, 02:25) while a
  compositor and a game held buffers: no fault in the GEM path, and the C7 line prints the right
  GPU ID. A different crash still follows a removal (an NVKMS client closing its file); it has no
  fix yet. See [the oops notes](2026-11-30-nvkms-oops-use-after-free.md).
- **Still open:** what drops the USB4 link. The drops go with a hidden compositor running on the
  card (Dec 1 entry below); the driver version, the kernel, these patches, GPU power draw,
  enclosure power loss and a loose cable are ruled out. The mechanism is unknown.

**Install:** the C9 commit is already on `egpu-620.73.04-auto` in `~/open-gpu-kernel-modules`, so
`sudo nvidia-egpu-rebuild --force`, then reboot.

**Verify after the reboot:**
- `modinfo -F version nvidia` gives 620.73.04.
- `zstdcat $(modinfo -n nvidia-drm) | strings | grep -c "Failed to register device release action"`
  gives 1 (0 means C9 is not in the installed module).
- `journalctl -k -b | grep -i "external GPU detected"`.

## Dec 1 — the link drops trace to one workload; C9 confirmed; widget becomes GPU Monitor

Full notes and logs: [2026-11-30-nvkms-oops-use-after-free.md](2026-11-30-nvkms-oops-use-after-free.md).

- **Trigger (corrected Dec 1 afternoon):** a hidden test compositor running on the NVIDIA card,
  not the game. gamescope's headless backend and a nested `kwin_wayland --virtual` both pick the
  eGPU by themselves. All 16 drops of Nov 30 and Dec 1 came within 230 s of such a compositor
  starting. With the nested KWin forced onto the Radeon and the game still on the eGPU: 30
  sessions, 240 runs, no drop. My morning reading ("the ambient occlusion case") was wrong: the
  same build and settings later ran 5 times clean and dropped on the 6th, and game versions
  0.5.23 to 0.5.30 all dropped or all ran clean depending on the boot. It matches the September
  finding at the top of this runbook that KWin cannot render on the eGPU. Synopsis from the
  game's session, with the reproduction and the environment variable that keeps KWin off the
  card: [2026-12-01-egpu-drop-synopsis.md](2026-12-01-egpu-drop-synopsis.md).
- **Rule:** never let a compositor land on the eGPU, hidden or not. Nested KWin:
  `__EGL_VENDOR_LIBRARY_FILENAMES=/usr/share/glvnd/egl_vendor.d/50_mesa.json` in its environment
  (unset again for the application). gamescope: `--prefer-vk-device 1002:1586` is the candidate,
  not yet verified.
- **Lead, not proven:** in the four crashes I saved, the faulting process was the compositor in
  three (gamescope twice, kwin_wayland once) and the game in one, each time in NVKMS's
  vblank-semaphore control. So these processes were NVKMS clients of a card with no display.
- **Ruled out as the single cause:** driver version (dropped on 620.70.06, 620.73.04 and
  615.78.08), kernel (7.3.4 and 7.3.6-3), my patches (dropped on an unpatched module), the
  Nov 30 system update (the first drop came 54 minutes before it), gamescope (dropped under a
  hidden KWin too), GPU power (27 W, P8 at the drop), a PCIe link speed change (Gen3 x4 on every
  100 ms sample), Thunderbolt runtime suspend, a missing Gen3 cap, laptop power, enclosure power
  loss and a loose cable (the enclosure's USB 2.0 devices outlive the USB4 link by 2.3 s).
- **What the host sees:** a plain hot unplug of the USB4 link with nothing before it, then a
  reset of the whole port 2.3 s later, and everything back about 6 s after the drop.
- **C9:** held in four real removals. The GEM-path use-after-free is gone.
- **Still crashes after a drop:** gamescope or KWin closing `/dev/nvidia-modeset` faults in
  `DisableVblankSemControl`. No fix yet (planned as C10). Reboot after any drop.
- **After a drop the card is uncapped:** the modules are still held, so the cap script skips the
  Gen3 retrain on the re-attach and the card idles at Gen1 until the next boot.
- **Capturing a drop:** save the kernel log at once (`journalctl -k -b -o short-precise`); the
  driver's messages after a drop push the journal past its size limit within the hour. Useful
  instruments: `echo 'module thunderbolt +p' | sudo tee /sys/kernel/debug/dynamic_debug/control`,
  and `nvidia-smi --query-gpu=timestamp,power.draw,pstate,pcie.link.gen.current --format=csv -lms 100`.
- **Widget:** renamed to GPU Monitor and now shows the integrated AMD GPU's usage, VRAM, shared
  memory, temperature and package power (`widget/`, v1.6.0). `tools/widget-render-test.sh`
  renders its panel offscreen for a check without restarting plasmashell.

## Dec 1 evening — C10 built: NVKMS clients revoked when the GPU is lost

Patch and full write-up: `patches-620.73.04/10-C10-nvkms-revoke-clients-on-gpu-loss.patch` and the
C10 section of [that set's README](../patches-620.73.04/README.md).

- **What it is for:** the crash that still followed every removal with C9 in (page fault in
  `DisableVblankSemControl()` when gamescope, KWin or the game let go of `/dev/nvidia-modeset`).
- **How:** `nvkms_remove()` now calls a new `nvKmsGpuLost()` when the GPU is lost. It runs before
  nvidia.ko tears RM down, so NVKMS's mappings are still valid, and frees every user client's
  reference to the device there. Waits on the lost hardware end at once.
- **State:** built against 7.3.7-1-cachyos, all eight patches apply to the pristine 620.73.04 tag
  and give the tree I built. **Not installed, not tested.**
- **Install:** `sudo bash pacman-hook/install-hook.sh` (new hook, see the next entry), then
  `sudo nvidia-egpu-rebuild`, reboot, then
  `zstdcat $(modinfo -n nvidia-modeset) | strings | grep -c "revoked (C10)"` must give 1.
- **Test:** one deliberate drop, for example the game's `s124sess.sh` with the compositor left on
  the card. Pass = the C10 line in the kernel log, no `Oops`, taint still 12288. Also worth
  noting then: whether the card can present again after the link returns, without a reboot.

## Dec 2 — the hook did not install C10: it never re-applied a changed patch set

David ran `sudo nvidia-egpu-rebuild --force` and rebooted; the C10 check gave 0.

- **Cause:** the hook ported the tree only when the driver version changed, or when the tree had
  no eGPU patches at all. A patch added to the set at the same version was not noticed. `--force`
  only forced the build, so it rebuilt and installed the old seven-patch tree. C9 had gone in on
  Nov 30 only because I had committed it straight onto the hook's branch. My install line for C10
  was wrong, and so was my note that the next kernel update would pick it up.
- **Fix (`pacman-hook/nvidia-egpu-rebuild`):** when the hook applies a set it records the set's
  SHA-256 in the tree's git config (`egpu-rebuild.patchset`). Every run compares it with the set
  on disk and ports again when they differ. The branch's old head is kept as
  `egpu-<ver>-auto.prev`. If the changed set does not apply, the tree goes back to it and nothing
  is installed. The final line now names the set: `... -- patch set <first 12 hex digits>`.
- **Tested on a scratch clone of the tree, build only:** an old tree is re-ported (8 patches, C10
  string in the built module); a second run sees no change; a set with a patch that does not apply
  restores the tree and exits 1.
- **To install C10:** `sudo bash pacman-hook/install-hook.sh`, `sudo nvidia-egpu-rebuild`, reboot.

## Dec 2 01:32 — C10's first real removal froze the desktop; C10 withdrawn

Log: [logs/2026-12-02-0132-c10-first-test-desktop-froze.log](logs/2026-12-02-0132-c10-first-test-desktop-froze.log).
Details: the C10 section of [the patch set's README](../patches-620.73.04/README.md).

- **Test:** C10 installed (check gave 1), `s124sess.sh` with the hidden KWin on the card. The link
  dropped at 01:32:40, 17 minutes into the run.
- **What C10 did:** revoked 3 user clients in 3 ms and logged its line. No `Oops`. The removal
  finished and the link came back at 01:32:47.
- **What went wrong:** the desktop froze within about 20 s and David had to power the machine
  off. One of the three clients was the desktop's own KWin, which keeps a small context on the
  eGPU. Before C10 it rode out every drop. Mechanism not captured: the journal's tail was lost.
- **Decision:** C10 is out of the patch set (`patches-620.73.04/withdrawn/`). The set is the seven
  patches of v1.6.0 again. Known state after a drop is back to: desktop survives, kernel crashes
  when the program that held the card exits, reboot needed.
- **To get C10 out of an installed driver:** `sudo nvidia-egpu-rebuild`, reboot, check gives 0.
- **If C10 is taken up again:** it must leave the desktop's KWin alone. Either make the later
  close of a client safe instead of tearing it down at removal, or find out first what the
  desktop's KWin did after the revoke (needs a second way into the machine: ssh from another
  device, then `cat /proc/<pid>/stack` and `sysrq-w` before powering off).

## Dec 13 — a week on the stock driver; one drop hung hot-plug for 24 hours; set ported to 620.85.02

Details and log: [the 620.85.02 set's README](../patches-620.85.02/README.md).

- **Dec 7:** `nvidia-utils` 620.85.02 arrived with kernel 7.3.8-1. No patch set existed, so the hook
  built the stock driver. Its warning was only in pacman's output and nobody saw it.
- **Dec 12 11:49:21:** link drop while a game ran on the card. NVIDIA's own removal path waited
  on the dead GPU forever inside the kernel's hot-plug thread, with the NVKMS lock held. For the
  next 24 hours: replugging did nothing, there was no NVIDIA DRM node, hidden KWin test sessions
  stuck in state R, and the Bluetooth keyboard paused and repeated keys (the stuck thread runs at
  real-time priority). The keyboard was fine again right after the reboot that cleared the thread,
  so treat keyboard pauses and repeating keys as a sign of this hang.
- **How to recognize it:** `ps -eo pid,stat,time,comm | grep pciehp` shows an `irq/*-pciehp`
  thread in state R with hours of CPU time, and the kernel log repeats
  `Error while waiting for GPU progress` every 5 s. Reboot; nothing else clears it.
- **Dec 13:** the seven patches ported to 620.85.02 (no overlap with NVIDIA's changes), built
  for 7.3.8-1. Install: `sudo nvidia-egpu-rebuild`, reboot.
- **Check after any driver update:** the hook's last line must not end in `UNPATCHED`:
  `grep "egpu-rebuild\] OK" /var/log/pacman.log | tail -1`.
- **Done the same day: an unpatched build can no longer go unnoticed.**
  - The hook writes `/var/lib/nvidia-egpu-rebuild/status` after every install: version, kernel,
    `patched=yes|no`, the patch set's fingerprint and, for a stock build, the reason.
  - The GPU Monitor widget (v1.7.0) checks the installed module itself. A stock build turns
    its panel icon into a warning sign and puts a red banner in the popup; a build that is
    installed but not yet loaded shows "reboot pending".
  - The hook's "already installed, nothing to do" now requires that the status file matches
    the tree (version, kernel, patch set), so a port whose build or install failed is not
    skipped on the next run.
  - Tested on a scratch clone with only the root-only install stubbed: no set -> stock build
    and `patched=no`; set present -> re-port and `patched=yes`; second run -> nothing to do;
    status file missing -> rebuilds.
  - Install: `sudo bash pacman-hook/install-hook.sh`, `widget/install.sh`.

## Dec 13 15:26 — link drop in ordinary desktop use, then a kernel panic (patched 620.85.02)

Log: [logs/2026-12-13-1526-drop-on-desktop-kernel-panic.log](logs/2026-12-13-1526-drop-on-desktop-kernel-panic.log)
(it ends at the first line of the fault; the panic took the rest).

- **What ran:** the game, started on the real desktop at 15:20:34, rendering on the 5070 Ti at
  2562 x 1440 (its own log), shown by the desktop's KWin on the Radeon's screen. No hidden test
  compositor was involved.
- **15:26:46:** `Link Down`, about 372 s into the game. The patched driver's removal ran as
  designed: G10 (`gpuLost=true`), the C5 sink (`detector_class=1`), C7, C8.
- **15:26:51.025:** the desktop's KWin logged `A graphics reset attributable to the current GL
  context occurred.` It keeps a context on the eGPU (17 MiB in `nvidia-smi`).
- **15:26:51.031:** `BUG: unable to handle page fault for address: ffffcc0f0dca2a00`, in the same
  millisecond as RM's `iovaspaceDestruct_IMPL: 2 left-over mappings`. The journal ends there and
  the screen showed a kernel panic. Same class as the earlier post-drop faults (a mapping the
  driver had just destroyed), but fatal to the kernel this time, and the trace is lost.
- **Not known:** which code faulted, and why the link dropped in desktop use.
- **To capture the next one:** nothing persists a panic on this machine today (`pstore` has no
  backend: `CONFIG_EFI_VARS_PSTORE_DEFAULT_DISABLE=y`, `systemd-pstore` disabled).
- **Why the desktop's KWin is on the card at all (checked Dec 13):** KWin composites on the Radeon
  (its own report: OpenGL ES on "AMD Radeon 8060S", both screens on `card1`), but it opens both
  cards ("Atomic Mode Setting on GPU 0 / GPU 1") and offers `zwp_linux_dmabuf_v1` version 6. Its
  binary carries `KWIN_DRM_FORCE_GL_FINISH_MGPU_COPY` and `KWIN_ALLOW_VULKAN_MGPU_COPIES`: since
  6.8.0 (here from Oct 15) KWin does the cross-GPU copy of a client's frames itself.
- **Two tools added for this:** `tools/panic-capture/` (EFI pstore, so the next panic leaves a
  record) and `tools/desktop-kwin-off-egpu/` (`KWIN_DRM_DEVICES` = the Radeon only, with a login
  script that turns itself off after a failed login). Whether keeping KWin off the card prevents
  the drop is the open test.

## Dec 16 — widget shows the card's link; experiment: the driver's own link-speed setting

- **GPU Monitor 1.8.0** shows the card's own link (`Link: Gen3 x4`) and `(not capped)` when the
  Gen3 cap is gone, which is the state after a drop until the next boot.
- **State:** kernel 7.3.9-1 with the patched 620.85.02; panic capture (`efi_pstore`) and
  `KWIN_DRM_DEVICES` = the Radeon are both active. No desktop game session with the card yet.
- **Experiment, `tools/link-speed-lock/`:** David pointed at a report of an AMD eGPU behind an
  Intel Barlow Ridge controller whose link only behaved once the GPU driver's own PCIe speed
  management was turned off (amdgpu's PCIe DPM; pinning the speed with `setpci` was undone
  within 0.2 s there). Same controller family as the Core X V2. Here the outside pin holds
  (Gen3 on every sample on Dec 1), but that shows where the link ends up, not whether the
  card's firmware still tries to change speed and retrains the link each time. The NVIDIA
  counterpart is `NVreg_RegistryDwords="RMPcieLinkSpeed=0xA0"` (Gen4 and Gen5 disabled).
  Undocumented and read by closed firmware, so its effect is unproven. Check after a reboot
  with the card attached: `grep -i RegistryDwords /proc/driver/nvidia/params`.
- **Dec 16 10:24, first desktop soak with all three changes live: 30 minutes, no drop.**
  Summary: [logs/2026-12-16-desktop-soak-30min-summary.txt](logs/2026-12-16-desktop-soak-30min-summary.txt).
  `tools/desktop-soak.sh 1800 1920 1080`: `vkcube` on the 5070 Ti in a 1920 x 1080 window on the
  desktop, KWin off the card (only `vkcube` in `nvidia-smi`), `RMPcieLinkSpeed=0xA0` confirmed in
  `/proc/driver/nvidia/params`, Gen3 cap applied.
  - Link: Gen3 x4 on all 9,015 samples, through many power-state changes (P0 6,405, P8 2,122,
    P1 179, P3 164, P5 145 samples).
  - Traffic: 908 MB/s card-to-host on average, peaks of 2.0 GB/s.
  - AER: 0 correctable, non-fatal and fatal on all four devices, before, during and after.
  - Kernel: no link or driver error line; taint 12288.
  - Reading: the same frame size dropped the link 16 times within 17 minutes when a compositor
    ran on the card. One clean run does not prove the fix, and it cannot say which of the two
    changes since Dec 13 (KWin off the card, the driver's link-speed setting) matters.

## Dec 22 — kernel 7.4.0-1: the HDMI module did not build; series ported to 7.4

The update to 7.4.0-1-cachyos left the machine on the stock amdgpu (booted Dec 22 00:04,
`modinfo -n amdgpu` = the kernel's own `amdgpu.ko.zst`). Two separate causes, found in order.

1. **The kernel source fetch failed.** `~/kbuild/prepare-7.4.0-1.log`: makepkg's checksum
   validation reported `dkms-clang.patch ... FAILED`. makepkg reuses a source file that is
   already beside the PKGBUILD, by name. `dkms-clang.patch` was an untracked download from
   Sep 19, and CachyOS has changed that file since, so the cached copy no longer matched the
   PKGBUILD's checksum and makepkg stopped before extracting the tarball.
   Fix, `build.sh` `makepkg_fetch()`: after a failed run, every file makepkg marks `FAILED`
   that is not tracked by the PKGBUILD's git checkout is deleted and makepkg is run once more,
   so it downloads the current file. Tracked files are never touched.
2. **The 7.3 series does not fit 7.4.** 7.4 carries AMD's reworked link training (`ae5df7bc`,
   `d6751306`), which the Oct 23 entry predicted would conflict with 0001. Ported as
   `kernel-patches/7.4/`; the per-patch notes are in
   [kernel-patches/README.md](../kernel-patches/README.md).
   - 0001 is one assignment now: 320 ms at every rate (stock 7.4 gives this TV's 10G link
     220 ms, the value that failed 4 of 28 trainings on Oct 23).
   - 0003: 7.4 already uses `mutex_trylock()` in the polling work; the link re-enable call is
     what remains of that hunk.
   - 0006 needed placing by hand. With patch's default fuzz it applied without an error into
     the DisplayPort branch of the same function, which is wrong and would not have compiled.

**Change to the build:** patches are applied with `--fuzz=0`. A hunk whose context changed now
stops the build instead of being placed by guesswork. `7.3/0005` needed fuzz even on 7.3.10
(its context drifted during 7.3.x) and landed in the right place; it is refreshed so the 7.3
series applies exactly too (checked against the 7.3.10 tarball, all five in order).

**State:** module built for 7.4.0-1-cachyos, 0 warnings, vermagic matches, `frl_ffe_levels` /
`frl_ffe_force` parameters and the watchdog strings present. Install needs root and a reboot:

    bash "/home/davidj/Claude Data/eGPU-Blackwell-Stability/tools/amdgpu-frl-module/build.sh" --install-only

Not measured yet: any wake on 7.4 with the module. 7.4's training code differs from what the
Sep to Nov captures ran on, so the first days need the same check as after 0006
(`journalctl -k | grep "FRL WATCHDOG"`).
