# Nov 30 21:54: oops in nvidia-modeset after an eGPU link drop (use-after-free of `nv_dev`)

Log: [logs/2026-11-30-2154-egpu-link-drop-nvkms-oops.log](logs/2026-11-30-2154-egpu-link-drop-nvkms-oops.log). Driver: 620.73.04 with
`patches-620.73.04` (first boot on it).

## Sequence

| Time | Event |
|---|---|
| 21:54:35 | USB4 link lost: host and device retimers disconnected, `pciehp: Link Down / Card not present`. |
| 21:54:35 | `nv_drm_remove()`: G10 lost path (`gpuLost=true`) runs `nv_drm_dev_destroy_lost()`, which ends in `nv_drm_free(nv_dev)`. |
| 21:54:35 | RM handles the loss cleanly: Xid 79, C5 sink (`detector_class=1`), C8 skips PTE/PDE/TLB writes, C7 log-once. |
| 21:54:35 | `master_drop on an unplugged device ... (C7)` prints **GPU ID 0x000003d8**. The eGPU is 0x00006300, so this line already reads the freed `nv_dev`. |
| 21:54:35 | gamescope-wl aborts (SIGABRT, core dumped). |
| 21:54:39 | gamescope's exit releases a dma-buf: `drm_gem_dmabuf_release` -> `__nv_drm_gem_nvkms_memory_free` -> `nvKms->freeMemory(nv_dev->pDevice, ...)` -> `FreeMemory` -> `nvKmsKapiFreeRmHandle` -> `nvkms_sema_down(device->pSema)` -> **GPF in `__down_common`** on a non-canonical address. "Fixing recursive fault but reboot is needed!" |
| 21:54:40 | The link returns by itself; the GPU re-probes and `external GPU detected`. |

## Root cause

The `struct nv_drm_device` wrapper is freed when the device is removed, but the DRM objects
that point at it live on. These include GEM objects, dma-bufs and the open `drm_file`s. The
`drm_device` itself stays alive because `drm_open` and the dma-buf export each hold a
reference, so `drm_dev_put()` in the removal path is not the final put. `nv_dev` has no such
reference: it is freed immediately.

- G10 lost path (`nv_drm_dev_destroy_lost`): sets `nv_dev->pDevice = NULL`, then
  `drm_dev_put(dev)` and `nv_drm_free(nv_dev)`.
- NVIDIA's normal path (`nv_drm_dev_destroy`, unchanged since 615): `nv_drm_dev_unload()` (which
  calls `freeDevice` and NULLs `pDevice`), then `drm_dev_put(dev)` and `nv_drm_free(nv_dev)`. The
  same lifetime bug exists upstream on any removal while a client still holds buffers. G10 did
  not introduce it, and it does not avoid it either.

When the last holder (here gamescope's exit) drops its buffer, the GEM `.free` callback reads
`nv_gem->nv_dev` from freed memory. The memory had been reused, so `pDevice` was garbage, and
`FreeMemory` took a semaphore inside it.

## Fix: C9 (`patches-620.73.04/09-C9-nv-dev-lifetime-after-removal.patch`), built Nov 30, confirmed in four removals since

1. Tie `nv_dev`'s lifetime to the `drm_device`: free it from a DRM-managed release action
   (`drmm_add_action`, which runs at the final `drm_dev_put`) instead of in `nv_drm_remove`,
   in both the lost and the normal paths. The action is registered at probe, before anything
   else can hold the device, so if registering it fails, probe fails and frees `nv_dev` at once.
   Older kernels without `drm/drm_managed.h` keep NVIDIA's original free.
2. Make the GEM free paths safe once removal has cleared `nv_dev->pDevice`. With `pDevice ==
   NULL`, skip every `nvKms->` call and free only the driver's own wrappers.
   `RmGc6BlockerRefCntAction` dereferenced `device` without a NULL check; it now returns early on
   NULL. `FreeMemory` and
   `UnmapMemory` already return early on NULL. Audit done: the framebuffer destroy path
   (`DestroySurface`) dereferenced `device` too and is fixed. The fence-context teardown
   calls (`freeChannelEvent`, `unregisterSemaphoreSurfaceCallback`,
   `freeSemaphoreSurface`) already return early on NULL.
3. The C7 `master_drop` / `master_set` hooks read `nv_dev` after removal. They are covered by
   (1), because `nv_dev` then stays valid until the last file closes.

Leaked on the lost path: the per-buffer `NvKmsKapiMemory` structs and their RM handles, which
belong to a dead device. This is the same bounded leak G10 already accepts for the
`NvKmsKapiDevice`.

## Open

- **Link drop cause:** both drops on Nov 30 lost the USB4 link itself. The one that preceded
  the frozen shutdown and the EC drain was on the unpatched driver. Cable, enclosure power or
  host port are all unproven.

## Nov 30 22:34: second drop, first on C9: a different oops (NVKMS client close)

Log: [logs/2026-11-30-2234-egpu-link-drop-nvkms-close-oops.log](logs/2026-11-30-2234-egpu-link-drop-nvkms-close-oops.log).

**C9 did its part.** The C7 `master_drop` line printed the correct GPU ID 0x00006300 (21:54: 0x3d8,
freed memory), and no fault came from the DRM GEM path.

**New fault, 4 s after the drop**, in gamescope's exit: closing its `/dev/nvidia-modeset` file
(a direct NVKMS client, not DRM) ran `nvkms_close` -> `nvKmsClose` -> `FreeDeviceReference` ->
`nvEvoDisableVblankSemControl` -> `DisableVblankSemControl`, a page fault on `mov edx,[rcx]` with
`rcx = pEntry->pDataOneHead`. That is the kernel CPU mapping of the client's vblank-semaphore
surface; its PTE was already 0.

**Cause:** on an eGPU, `nv_pci_remove_helper` deliberately does not wait for clients ("fall off
the bus along with clients active is a valid scenario") and runs `nv_stop_device` and
`nv_shutdown_adapter`, which destroys RM state and its mappings. NVKMS's own removal hook does
nothing for direct clients. NVIDIA's comment in `nvkms_remove()`:
"Eventually, this function should also terminate all NVKMS clients and free the NVDevEvoRec. Until
that is implemented, all NVKMS clients must be closed before a device is removed."
So any direct NVKMS client still open at removal tears down through dead mappings. Not fixed yet.

**Trigger:** all three Nov 30 drops (18:20, 21:54, 22:34) were the same test: the VF4FT recomp's
SSAO case (`occlusion = ssao`, `scale = 2`) in headless gamescope at 120 Hz, about 15 s in, at
game vblank 3253, 3360 and 3315. The two cases before it (no SSAO) never dropped. Each drop is
the whole Thunderbolt device (retimers and router), with the enclosure's USB hub following ~2.7 s
later, and the link returns by itself ~5 s later.

## Nov 30 23:39: the SSAO drop also happens on 615.78.08

Log: [logs/2026-11-30-2339-egpu-link-drop-615-gem-free-oops.log](logs/2026-11-30-2339-egpu-link-drop-615-gem-free-oops.log).

To test whether 620 causes the drops, I put the machine back on 615.78.08 with `patches-615.78.08`
(no C9; it is 620-only).

- First pass (s118): the SSAO case ran clean, but it stops at `--frames 5100`.
- Second pass (s119), same settings: the SSAO case dropped at game vblank 5659, 54 s in. Same
  signature as on 620: `Link Down`, the Thunderbolt device disconnected, Xid 79 and 154, link back
  a few seconds later.
- Two oopses followed (gamescope-wl, then Xwayland), both in `__nv_drm_gem_nvkms_memory_free` ->
  `FreeMemory` -> `down`: the `nv_dev` use-after-free C9 fixes, here on a driver without C9.

| Driver | SSAO runs | Result |
|---|---|---|
| 620.70.06 / 620.73.04 | 3 | all dropped at vblank 3253-3360 (~15 s) |
| 615.78.08 | 2 | one survived to its 5100-frame limit; one dropped at 5659 (54 s) |

So the drop is not 620-only. 620 may make it come sooner, but two 615 runs cannot show that.
The cause of the drop is still open.

## Dec 1 02:01: the drop also happens with the released game build (0.5.30)

Log: [logs/2026-12-01-0201-egpu-link-drop-released-game-build.log](logs/2026-12-01-0201-egpu-link-drop-released-game-build.log).

Back on 620.73.04 with C9 (kernel 7.3.6-3), first test after a clean boot: the SSAO case with the
game built from its v0.5.30 tag (source compared byte for byte against the tag), the NVIDIA card
named in the settings. It dropped in the first run, 11.4 s in, at game vblank 3062. Same
signature: retimer disconnected, `Link Down`, device disconnected, Xid 79 and 154, link back 6 s
later. The NVKMS-close oops (`DisableVblankSemControl`) followed 5 s after the drop, as on Nov 30
22:34. C9 held again (C7 printed GPU ID 0x00006300).

So the game's uncommitted code (its sections 117 to 119) is not the cause either. What the
record now rules out as the single cause:

| Suspect | Why it is out |
|---|---|
| Driver 620.73.04 | dropped on 620.70.06 (18:20) and 615.78.08 (23:39) |
| Kernel 7.3.6-3 | the 18:20 drop was before the 21:15 update, on 7.3.4 |
| The eGPU patches | the 18:20 drop was on an unpatched module |
| The game's new code | the released 0.5.30 dropped (this run) |

Every drop so far (6 of 8 SSAO runs on the NVIDIA card) was the SSAO case under gamescope's
headless backend at 120 Hz, with gamescope itself on the NVIDIA card too. That test harness dates
from Nov 28, and every game log kept from Nov 28 has ambient occlusion off. The clean SSAO runs of
Nov 24 to 27 predate the harness. So SSAO under headless gamescope may never have run before the
first drop on Nov 30 18:19. Not yet tested: the SSAO case on the NVIDIA card outside gamescope.

My power log did not capture this drop: I started it after the card had already gone.

## Dec 1 02:12: the drop also happens outside gamescope, with the card nearly idle

Log: [logs/2026-12-01-0212-egpu-link-drop-kwin-card-idle.log](logs/2026-12-01-0212-egpu-link-drop-kwin-card-idle.log).

Same build (released 0.5.30), same SSAO case, 620.73.04 with C9, but under a hidden KWin at
120 Hz instead of gamescope. It dropped in the first run, 32.6 s in, after game vblank 4300.
That KWin was also on the NVIDIA card (21 MiB), so a compositor on the card is in every drop.

A 100 ms `nvidia-smi` log covers this drop. In the last 5 s the card drew 24 to 29 W on average
(22 to 35 W instant), stayed in P8 at 667 to 900 MHz, and was 6 to 15% utilized. The peak of the
whole run was 42 W at the game's start. **A power transient is ruled out for this drop.**

Also checked, and ruled out:

- **Thunderbolt runtime suspend:** both USB4 host routers (`c6:00.5`, `c6:00.6`) show
  `runtime_suspended_time` 0 for the boot.
- **Kernel messages before the drop:** none. The first line is `pciehp: Slot(0-1): Link Down`
  on `00:01.2`, and the retimer and device disconnects follow in the same millisecond.
- **The Gen3 cap being absent:** in the boots of 23:08, 01:59 and 02:10 the cap script ran
  (`62:00.0` and `63:00.0` to Target Gen3 + HASD, retrained to Gen3 x4, then the driver
  loaded). The card dropped anyway in all three. After each drop the modules are busy, so the
  card re-attaches uncapped and idles at Gen1.

Tally: 7 drops in 9 SSAO runs on the NVIDIA card, none in any other case. The mechanism is
still unknown. Not yet measured: whether the card's own PCIe link changes speed during the
SSAO run (`pcie.link.gen.current`), and what the Thunderbolt driver sees just before the drop
(`thunderbolt` dynamic debug).

## Dec 1 02:25: instrumented drop: the USB-C connection itself is re-made

Logs: [kernel with Thunderbolt debug](logs/2026-12-01-0225-egpu-link-drop-tb-debug.log),
[100 ms power and link-speed log](logs/2026-12-01-0225-egpu-link-drop-power-linkspeed.csv).

Same run again (released 0.5.30, SSAO, hidden KWin, 620.73.04 + C9, Gen3 cap applied at boot),
with `module thunderbolt +p` and `pcie.link.gen.current` in the 100 ms log. It dropped 128 s
into the run, at 02:25:43.711.

- **The card's PCIe link never changed speed.** Gen3 x4 on every sample from the driver load to
  the drop, P8 for the last 122 s, 27 W at the last sample. The link-speed-change idea is out.
- **The Thunderbolt driver saw a plain unplug.** No debug line in the 25 s before. Then, within
  2 ms: `pciehp: Link Down`, `acking hot unplug event on 0:2`, `0:2: switch unplugged`, and the
  USB3 and PCIe tunnels deactivated. No error or retrain notification precedes it.
- **The USB-C partner was re-created.** The enclosure is on `typec port1`, where it also charges
  the laptop over USB PD (sink, 4.8 A). udev first saw `port1-partner` 214.3 s after boot and its
  PD object at 215.3 s; the drop was at 209 s. `port0-partner` (another device) dates from 5.9 s.
  So the host saw the whole Type-C connection on that port detach and attach again, not only the
  USB4 link above it.

**Correction (same night):** I first read that as "the event starts at the connector". The USB
timing says otherwise. The enclosure's USB 2.0 devices use their own wires in the cable, not the
USB4 link, and they outlived the link by 2.3 s:

| Time | Event |
|---|---|
| 02:25:43.711 | USB4 link lost (`Link Down`, hot unplug on `0:2`) |
| 02:25:43.905 | tunneled USB3 hub (`8-1`) gone |
| 02:25:46.009 | USB 2.0 hub (`7-1`, Fresco Logic) and its two Razer devices (`DMC Device`, `Razer Core X V2`) disconnect |
| 02:25:49.294 | USB 2.0 hub back |
| 02:25:50.4 | Thunderbolt device, USB3 hub and Type-C partner back |

So the high-speed USB4 link fails first while the cable's USB 2.0 pair, and so the enclosure's
own controller, stay up. The port is reset as a whole only 2.3 s later, and that reset is what
re-creates the Type-C partner. The earlier drops show the same gap (about 2.7 s). This rules out
the enclosure losing power and the cable losing contact altogether: both would take USB 2.0 down
at once. It leaves a failure of the USB4 link itself: the lanes and retimers (cable, either
port), or one of the two routers taking the link down.

Laptop power is not involved: its own charger is connected (`AC0` online), the upower history
has no charge-state change at any of the seven drops, and the PD contract on `port1` is only a
standing offer from the enclosure.

Why it happens in the SSAO case and no other is still unexplained.

## Dec 1 afternoon: the drops go with a compositor on the card, not with SSAO

Summary from the game's session: [2026-12-01-egpu-drop-synopsis.md](2026-12-01-egpu-drop-synopsis.md).

Every section above names the SSAO case as the trigger. That was wrong. The game's session ran
the controls I had not: game versions 0.5.23 to 0.5.30 all dropped or all ran clean depending on
the boot, and the SSAO case itself ran 5 times clean before dropping on the 6th. What all 16
drops share is a hidden compositor running on the eGPU: gamescope's headless backend or a nested
`kwin_wayland --virtual`, both of which pick the NVIDIA card by themselves. With the nested KWin
forced onto the Radeon and the game still rendering on the eGPU, 30 sessions (240 runs) were
clean; the control in the same boot dropped in its 19th session.

I had the pieces and did not join them: the first lines of the runbook have said since September
that KWin cannot render on this eGPU, and I noted at 02:12 that a compositor was on the card in
every drop I could check, then went on to instrument the link instead of moving the compositor.

In the four crashes saved here the faulting process was gamescope (22:34), gamescope-eis
(02:01), kwin_wayland (02:12) and the game (02:25), each in NVKMS's vblank-semaphore control.
So the compositor was an NVKMS client of a card that drives no display. Whether that use is what
takes the link down is not shown.

The mechanism is still unknown. The link-side findings above stand: the USB4 link goes first
with nothing logged before it, the card is nearly idle, its PCIe link does not change speed, and
the enclosure keeps power.

## Dec 1 evening: C10 for the NVKMS-close crash

The crash described under "Nov 30 22:34" has a patch now:
`patches-620.73.04/10-C10-nvkms-revoke-clients-on-gpu-loss.patch`, described in
[that set's README](../patches-620.73.04/README.md). It frees the user clients' device references
inside `nvkms_remove()`, before nvidia.ko destroys the mappings they would otherwise walk at
close. Built, not yet tested in a real removal.

## Dec 2: C10 withdrawn

C10's first real removal froze the desktop (it also revoked the desktop's own KWin, which had
survived every earlier drop). It is out of the patch set. The crash after a removal described
above is unfixed again. See the Dec 2 runbook entry.

