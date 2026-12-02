# Patches for NVIDIA open-gpu-kernel-modules 620.73.04

This is the `../patches-615.78.08/` set ported to 620.73.04 on 2026-11-30. NVIDIA 620 first reached CachyOS
on Nov 7 as 620.70.06 (from 615.78.08), and 620.73.04 followed on Nov 30. Neither had a matching
set, so the `nvidia-egpu-rebuild` hook fell back to an UNPATCHED build (`FALLBACK_UNPATCHED=yes`)
and the eGPU ran without these patches from Nov 7 until this set was installed.

Six patches came over from 615: E1, C2, C3, C5, C7 and C8. C9 (added Nov 30) is new. C10 (Dec 1) was withdrawn after its first test and is not part of the set. NVIDIA's own 620 changes supersede C4 and C6, so
I dropped both. The file names are kept from 615 for traceability (`06-C5-crash-safety-615.71.09.patch`
included). The numbering has gaps at 04 and 05, which is harmless because the hook applies
`[0-9]*.patch` in sorted order.

## What changed in the port

| Patch | 620.73.04 | Notes |
|---|---|---|
| 01-E1 egpu-detection | applies clean | |
| 02-C2 aer-internal-unmask | hand-ported | NVIDIA added `nv_tdisp_probe_dma_mapping_readiness()` at the same spot in `nv-pci.c`; both kept. |
| 03-C3 gpu-lost-retry | hand-ported | NVIDIA added `_emitGpuFallenOffBusEventWorker` next to the `NV_GPU_LOST_RETRY_*` defines in `osinit.c`; both kept. The retry loop in `osHandleGpuLost` applied unchanged. |
| 04-C4 err-handlers-scaffold | **dropped** | 620 ships its own `struct pci_error_handlers` (see below). Keeping C4 redefined `nv_pci_error_detected` / `nv_pci_slot_reset` and the build failed. |
| 05-C6 cond-acquire-rwlock-fix | **dropped** | NVIDIA fixed `os_cond_acquire_rwlock_read/write` the same way in 620. The patch became empty. |
| 06-C5 crash-safety | hand-ported | Kept NVIDIA's new includes and added `gpu/nv-gpu-lost.h`. Removed a stale `#include "gps.h"` that came along from 615 context (620 deleted that header). In `rpc.c` `_issueRpcLarge` the `PDB_PROP_GPU_IS_LOST` guard runs first, before NVIDIA's new `controlCmd` extraction. The AER hook moved into NVIDIA's `nv_pci_error_detected` (below). |
| 07-C7 surprise-removal guard | applies clean | |
| 08-C8 lost-GPU page-table teardown | hand-ported | 620's `_gvaspaceInternalFree` uses the VA space's single `pVAS->pGpu` instead of looping over `gpuMask`; the flush and the flush + TLB invalidate are wrapped in the C8 `PDB_PROP_GPU_IS_LOST` check. |
| 09-C9 nv-dev lifetime after removal | new | Added Nov 30 after an oops; see below. |
| 10-C10 NVKMS clients revoked on GPU loss | **withdrawn** | Its first real removal (Dec 2) froze the desktop. The file is in `withdrawn/`, where the hook does not pick it up; see below. |

## C10: NVKMS clients are revoked when the GPU is lost (Dec 1; WITHDRAWN Dec 2)

**Status: withdrawn. Do not install it.** In its first real removal (Dec 2 01:32) the desktop
froze about 20 s after the drop and the machine had to be powered off. The patch file is kept
in `withdrawn/` for reference. What happened:

- C10 itself ran and returned in 3 ms: `GPU 0x6300 lost: device taken off the list, 3 user
  client reference(s) revoked (C10)`. There was no `Oops`.
- The three clients were the hidden test KWin, the game, **and the desktop's own KWin**. The
  desktop's KWin keeps a small context on the eGPU (13 MiB) although it composites on the
  Radeon. Before C10 it rode out every drop, 16 of them, with its NVKMS state left in place.
- The hidden KWin logged `Primary GPU ... was removed` and moved to the Radeon 11 s later.
  The desktop's KWin logged nothing more. The journal's last lines were lost in the power-off,
  so I do not know whether it blocked, spun, or the kernel hung.
- Each revoke also tripped `WARN_ON` at `nv.c:5589` in `nvidia_dev_put()`:
  `rm_set_external_kernel_client_count()` returned `NV_ERR_INVALID_DEVICE` (0x26), which the
  G7 guard does not tolerate (only `NV_ERR_GPU_IS_LOST`). Noise, not the freeze.
- On the card's return NVKMS logged `Failed to query attached GPUs` and nvidia-drm came up
  without it. That is new with C10 (before, it was handed the stale device) and unexplained.

Log: [../docs/logs/2026-12-02-0132-c10-first-test-desktop-froze.log](../docs/logs/2026-12-02-0132-c10-first-test-desktop-froze.log).

So tearing clients down at removal time is not safe as written: a client that would have
lived on is disturbed. The design below is kept as a record, not as a recommendation.

With C9 in, a removal still ended in a kernel crash a few seconds later, four times out of four:
a page fault in `DisableVblankSemControl()` in nvidia-modeset, in gamescope, gamescope-eis,
kwin_wayland, and once in a game through the DISABLE ioctl.

**Cause.** `nvkms_remove()` only forwards the removal to nvidia-drm. NVIDIA's comment there says
the rest is not implemented and that "all NVKMS clients must be closed before a device is
removed". On an eGPU they are not, and `nv_pci_remove_helper()` deliberately does not wait for
them. nvidia.ko then stops the device and destroys RM state and every CPU mapping NVKMS got from
it. A client that later closes `/dev/nvidia-modeset`, or calls an ioctl, sends NVKMS through that
dead state. The vblank semaphore surface is the first mapping it touches.

**Fix.** `nvidia_modeset_remove()` is the first step of `nv_pci_remove_helper()`, before RM is
torn down. When the GPU is lost (the same `nvkms_is_gpu_lost()` test G10 uses), C10 does the
client side of the teardown there, while every mapping is still valid:

- **`nvKmsGpuLost(gpuId)`** (new, under `nvkms_lock`): marks the `NVDevEvoRec` lost, takes it off
  the device list, stops its two timers, and frees each user-space client's reference with
  `FreeDeviceReference()`, the way NVIDIA's own `nvRevokeDevice()` does. A revoked client's device
  handle is stale: its ioctls fail in `GetPerOpenDev()`, and its close finds nothing to free.
- **`nvExceedsTimeoutUSec()`**: all 17 NVKMS waits on hardware use this helper. For a lost device
  it reports the timeout at once, so the teardown does not sleep through each wait in turn.
- **`ReleaseModesetOwnership()`**: no `RestoreConsole()` on a lost device. It would try a modeset
  on dead hardware and then call `nvRevokeDevice()` from inside `FreeDeviceReference()`.

nvidia-drm's own NVKMS reference is left alone, as G10 intends, so the lost device stays
allocated but unlisted. Taking it off the list also means a GPU that comes back gets a new
`NVDevEvoRec`. Before C10 it was handed the dead one, which may be why the card could not present
again after a drop until a reboot; I have not tested that.

A normal removal (GPU not lost) is unchanged.

**Not covered:**
- An NVKMS timer or work item that touches the lost device after RM is gone. I found none in the
  crashes so far.
- The full `nvFreeDevEvo()` teardown on lost hardware. It runs only if no kernel client holds the
  device, which is not the case with nvidia-drm loaded with `modeset=1`.

**To remove it where it was installed:** with the patch out of the set (it is, in `withdrawn/`),
`sudo nvidia-egpu-rebuild` ports the tree again from the seven remaining patches; then reboot.
`zstdcat $(modinfo -n nvidia-modeset) | strings | grep -c "revoked (C10)"` must give 0.

**Verify after the reboot:**
`zstdcat $(modinfo -n nvidia-modeset) | strings | grep -c "revoked (C10)"` gives 1.

**Test:** a real removal while a program holds the card through NVKMS (a compositor or a Vulkan
window on it). Pass: the kernel log has `GPU 0x... lost: device taken off the list, N user client
reference(s) revoked (C10)`, no `Oops`, and `cat /proc/sys/kernel/tainted` still gives 12288.

## NVIDIA's new PCIe error recovery, and C5's hook in it

620 adds `nv_pci_error_detected` / `nv_pci_slot_reset`. They are registered at `pci_register_driver`
time when `NVreg_EnablePCIeErrorRecovery` is set, which it is by default.

- **Non-fatal error:** returns `CAN_RECOVER`, the same as C4.
- **Fatal (`frozen`):**
  - sets `NV_FLAG_IN_PCIE_ERROR_RECOVERY`, which fences RM API entry through `NV_IS_DEVICE_INACCESSIBLE`;
  - returns `NEED_RESET`.
  - Its `slot_reset` then checks the device identity, restores the config space saved at probe,
    clears bus mastering and returns `DISCONNECT`.
- **Compared with C4:** this does more than C4 did (C4 returned `DISCONNECT` straight away), so I
  dropped C4.

C4 also carried C5's AER hook: a call to `rm_cleanup_gpu_lost_state(..., NV_GPU_LOST_DETECTOR_AER_FATAL)`.
That sets the RM-side `PDB_PROP_GPU_IS_LOST` marker. The rpc, GSP and C8 guards all key on that marker,
and NVIDIA's fence does not set it. I moved the hook into NVIDIA's `nv_pci_error_detected`, after its
fence and TDISP report, for every non-`normal` state.

The hook keeps to the rule in NVIDIA's comment for that callback (no BAR0 access, no DMA, no
`osHandleGpuLost`). `cleanupGpuLostStateAtomic` only writes software state.

**Known interaction.** The hook also marks the `pci_dev` `perm_failure`. On my reading of the kernel's
`pcie_do_recovery`, a device in `perm_failure` cannot go back to `normal`, so the kernel then skips
NVIDIA's `slot_reset`. That means no config restore and no "PCIe link reset after DPC/AER containment"
message. I have not tested this on hardware.

The end state is the same as without the hook: the GPU is unusable until it is replugged. The
C5 MMIO-dead detector marks `perm_failure` anyway as soon as RM reads all-ones from a contained link.

If NVIDIA's full sequence is wanted instead, the hook can be limited to the `perm_failure` state. The
kernel calls `error_detected` again with that state when recovery fails.

## C9: `nv_drm_device` lifetime after removal (added Nov 30)

`nv_drm_remove()` freed the `nv_drm_device` wrapper as soon as the device was removed.
Open DRM files, GEM objects and dma-bufs outlive removal and dereference it when
released. This is NVIDIA's code, and G10 did not change it. After a USB4 link drop,
gamescope's exit freed a dma-buf through the freed wrapper and crashed in nvkms
`FreeMemory`. The analysis is in `../docs/2026-11-30-nvkms-oops-use-after-free.md`.

C9 makes two changes:

- **nvidia-drm:** it frees the wrapper from a `drm_managed` release action, which runs at
  the final `drm_dev_put`, so the wrapper lives until the last reference to the device is
  gone.
- **nvidia-modeset kapi:** `DestroySurface` and the GC6 blocker refcount now accept the
  NULL `pDevice` that removal leaves behind.

Built against 7.3.6-3-cachyos: clean, with no warnings in either file. It has not yet
been tested by a removal while a client holds buffers.

## Port check

- **Applies:** all seven apply with `git apply`, in hook order, to a pristine `620.73.04` tag. The
  result is identical to the tree I built (re-checked with C9 on Nov 30).
- **Build:** verified 2026-11-30 against `7.3.6-3-cachyos` (clang, `LLVM=1 CC=clang LD=ld.lld`).
  - All five modules report version 620.73.04 and vermagic 7.3.6-3-cachyos.
  - `nvidia.ko` carries the E1 Thunderbolt detection, the C5 sink primitive (`GPU %u lost via
    detector_class`, `rm_cleanup_gpu_lost_state`, the probe-time `IORESOURCE_UNSET` check) and NVIDIA's
    own DPC message. C4's `nv_pci_err_handlers` is absent.
  - There are 84 non-objtool compiler warnings and 12,917 objtool warnings. `git blame` puts none of
    the warning lines in the port's commits; they are all NVIDIA's own code.
- **Other overlap checked:** NVIDIA's 620 `nvidia-drm-drv.c` changes are new connector properties and
  an HDCP event worker, not teardown, so C5 G10 and C7 are unaffected. The `nv.c` lost-device change
  (`bRemove` now uses `NV_IS_DEVICE_INACCESSIBLE`) is outside my hunks.
- **Runtime:** in use since Nov 30. Detection, the C5 sink, C7 and C8 all ran in the Nov 30 21:54
  link drop and in four later ones.
