# Patches for NVIDIA open-gpu-kernel-modules 620.73.04

This is the `../patches-615.78.08/` set ported to 620.73.04 on 2026-11-30. NVIDIA 620 first reached CachyOS
on Nov 7 as 620.70.06 (from 615.78.08), and 620.73.04 followed on Nov 30. Neither had a matching
set, so the `nvidia-egpu-rebuild` hook fell back to an UNPATCHED build (`FALLBACK_UNPATCHED=yes`)
and the eGPU ran without these patches from Nov 7 until this set was installed.

Six patches came over from 615: E1, C2, C3, C5, C7 and C8. C9 (added Nov 30) is new. NVIDIA's own 620 changes supersede C4 and C6, so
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
