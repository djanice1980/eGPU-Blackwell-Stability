# Patches for NVIDIA open-gpu-kernel-modules 620.85.02

The `../patches-620.73.04/` set carried over to 620.85.02 on 2026-12-13. Read
[that set's README](../patches-620.73.04/README.md) for what each patch does; nothing changed in
content.

- **Same seven patches:** E1, C2, C3, C5, C7, C8, C9. The withdrawn C10 is not included.
- **No overlap with NVIDIA's changes:** 620.73.04 -> 620.85.02 changes 90 files, none of the 40
  files these patches touch. The patches were re-exported from the port so that plain
  `git apply` takes them (two of the old files needed a 3-way merge only for their context).
- **Checked:** all seven apply with `git apply`, in hook order, to a pristine `620.85.02` tag, and
  the result is identical to the tree I built. Built against 7.3.8-1-cachyos with
  `LLVM=1 CC=clang LD=ld.lld`: all five modules report 620.85.02, and each patch's marker string
  is in `nvidia.ko` or `nvidia-drm.ko`.
- **Runtime:** booted on Dec 13 12:27. `external GPU detected` logged, the Gen3 cap applied, the
  driver bound, both DRM nodes present, kernel taint 12288. No link drop on it yet.

## Why this set matters: Dec 7 to Dec 13 without it

CachyOS moved `nvidia-utils` to 620.85.02 on Dec 7. No set existed for it, so the rebuild hook
built the stock driver (`FALLBACK_UNPATCHED=yes`) and said so only in pacman's output. The next
link drop, on Dec 12 at 11:49:21, met NVIDIA's own removal path:

- `nv_drm_remove()` took the normal teardown (`Unloading driver`), which frees the NVKMS device on
  a GPU that is gone. NVKMS then waited for the dead hardware and never gave up:
  `nvidia-modeset: ERROR: GPU:0: Error while waiting for GPU progress`, every 5 s, more than
  17,500 times in 24 hours.
- That wait runs in the kernel's hot-plug thread (`irq/32-pciehp`, real-time priority) with
  `nvkms_lock` held. So the PCI removal never finished, the card could not come back (a replug did
  nothing), and every process that opened or closed `/dev/nvidia-modeset` blocked or spun. The
  kernel named the holder: `blocked on a semaphore likely last held by task irq/32-pciehp`.
- Only a reboot clears it.

This is the hang G10 (in C5) exists for: with the set applied, removal skips that teardown and
finishes in seconds. Log: [../docs/logs/2026-12-12-1149-unpatched-620.85.02-removal-hang.log](../docs/logs/2026-12-12-1149-unpatched-620.85.02-removal-hang.log).

**Install:** `sudo nvidia-egpu-rebuild`, then reboot. The hook sees a 620.85.02 tree without the
patches and a set that now exists, and ports the tree.

**Verify after the reboot:**
- `journalctl -k -b | grep "external GPU detected"` prints a line.
- `zstdcat $(modinfo -n nvidia-drm) | strings | grep -c "v4 G10"` gives 2.
