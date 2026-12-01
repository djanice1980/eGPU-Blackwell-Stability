# eGPU link drops during vf4ft-recomp tests: synopsis (2026-11-30 to 2026-12-01)

From the vf4ft-recomp session, for the eGPU session. Times are local (CST).

## Bottom line

The drops go with a hidden test compositor running on the RTX 5070 Ti, not with the game.
Every hidden-screen test since Nov 30 put a compositor on the eGPU by its own choice:

- gamescope `--backend headless`: its log says `selecting physical device 'NVIDIA GeForce RTX 5070 Ti'`
  (`work/sync-kit/out120base/gs.log`, line 26).
- `kwin_wayland --virtual`: `nvidia-smi` at 02:12 on Dec 1 listed `kwin_wayland` (21 MiB) on the card
  next to the game (200 MiB).

With the hidden KWin kept off the card and the game still drawing on it: 30 sessions, 240 game runs,
24 minutes, no drop. Control in the same boot with KWin left alone: dropped in session 19.

This matches the September note in the eGPU notes: "KWin cannot render on the eGPU".

## What is and is not shown

Shown:
- 14 logged drops on Dec 1 and late Nov 30, every one within 221 s of a hidden compositor starting.
- 6 sessions that got past that point ran clean for 10 to 13 minutes and ended normally.
- The game alone on the card (compositor on the Radeon): 240 runs clean.
- Kernel log order is the same every time: `pciehp Slot(0-1): Link Down`, `thunderbolt 1-2: device
  disconnected`, `NVRM Xid 79`, `Xid 154 (PF FLR)`, `Link Up` about 7 s later. No driver fault before
  the link goes.

Not shown:
- The mechanism. Nothing here says why compositing on the card takes the Thunderbolt link down.
- The two-arm test alone is weak: the control held 18 sessions before dropping, so 30 clean sessions
  in the other arm could be luck about 1 time in 5. The weight is in all 14 drops together.
- Whether it is the compositor being on the card at all, or something at its start. Drops cluster
  early in a session (10 to 221 s); sessions that survive that stay up.
- The Nov 30 18:20 drop: believed to be one of these gamescope tests (the test script was written at
  18:18), but those logs are gone.
- The real desktop. There KWin composites on the Radeon; none of this tested that case.

## Ruled out as the trigger (each failed a control)

- Game version: 0.5.23, 0.5.28, 0.5.29, 0.5.30 and commit 35b05e2 all dropped or all ran clean
  depending on the boot and session, not the build. An apparent 0.5.28 clean / 0.5.29 drop split came
  from one boot; 0.5.28 dropped 11 s into a fresh boot.
- The uncommitted renderer work (sections 117 to 119): the released 0.5.30 drops without it.
- Ambient occlusion: same build and settings ran 5 times clean, dropped on the 6th.
- Screen captures (readback from the card): a run with none dropped at 32.7 s.
- Scene content: the cut at vertical blank 4325 replayed 9 times clean; the 9th run dropped as it closed.
- Power draw: 24 to 35 W, P8, 667 to 900 MHz, 6 to 15% utilization in the 5 s before the 02:12 drop
  (`work/sync-kit/power-120kwin.csv`). Peak of that run 42 W.
- gamescope specifically: nested KWin drops the same way.
- nvidia-smi polling: drops with and without a logger.

## System during the tests

- Z13, RTX 5070 Ti (PCI 0000:63:00.0, 10de:2c05) in a Razer Core X V2, Radeon 8060S (1002:1586).
- Kernel 7.3.4 until Nov 30 21:15, 7.3.6-3 until Dec 1 10:55, then 7.3.7-1. Drops on all three.
- Driver 620.70.06 until Nov 30 21:15; 620.73.04 unpatched until 23:05; 615.78.08 with 8 patches until
  Dec 1 01:54; 620.73.04 with 7 patches since. Drops on all.
- Link at idle on Dec 1 12:22: card 8.0 GT/s x4, bridge 62:00.0 8.0 GT/s x4.

## Drop list (Dec 1 unless noted; time into the hidden compositor's session)

| Link down | Compositor | What ran | Into session |
|---|---|---|---|
| Nov 30 18:20, 21:54, 22:34 | gamescope | dev build, 3rd case of a batch | about 100 s |
| Nov 30 23:39:53 | gamescope | dev build, 4th case | about 230 s |
| 02:01:19 | gamescope | 0.5.30 | 10 s |
| 02:12:13 | KWin | 0.5.30 | 33 s |
| 02:25:43 | KWin | 0.5.30 | 128 s |
| 10:00:47 | KWin | 0.5.29, 2nd run | 221 s |
| 10:15:30 | KWin | commit 35b05e2 | 21 s |
| 10:24:07 | KWin | 35b05e2 variant | 121 s |
| 10:32:02 | KWin | 35b05e2 variant, 2nd run | 200 s |
| 10:51:40 | KWin | 0.5.28 | 11 s |
| 11:29:58 | KWin | 0.5.30 (3rd session of the boot) | 36 s |
| 11:50:34 | KWin | 0.5.30 | 32 s |
| 12:05:51 | KWin | 0.5.30, no captures | 32 s |
| 12:26:41 | KWin | 5.5 s replays, 9th | 52 s |
| 12:54:52 | KWin | 5.5 s replays (2nd session of the boot) | 35 s |
| 13:37:40 | KWin | 5.5 s replays (19th session, control) | 41 s |

Clean sessions, compositor on the card: 09:14 to 09:28, 09:28 to 09:41, 09:41 to 09:55, 11:02 to 11:15,
11:15 to 11:29, 12:44 to 12:54 (100 replays), and control sessions 1 to 18 (13:22 to 13:36).
Clean, compositor off the card: 30 sessions, 12:58:48 to 13:22:35.

## After a drop, in the same boot

- Vulkan's device listing hangs or leaves the NVIDIA card out (`vulkaninfo --summary` hung; the game
  logged `GPU "NVIDIA GeForce RTX 5070 Ti" is not here`), although the link is back and `nvidia-smi`
  still answers. Under gamescope: "This surface does not support presenting".
- Processes that held the device hang on exit (the game closing its window, gamescope, kwin).
- A reboot clears all of it. Runs after a drop fall back to the Radeon and must not be counted.

## How the compositor was kept off the card

- Nested KWin: `__EGL_VENDOR_LIBRARY_FILENAMES=/usr/share/glvnd/egl_vendor.d/50_mesa.json` in
  kwin_wayland's environment, and unset again before the game starts (with it set, the game's Vulkan
  does not list the NVIDIA card).
- Check: `nvidia-smi` 6 s in showed only the game on the card (201 MiB, P5, 31 W, 17%).
- gamescope: `--prefer-vk-device 1002:1586` is the candidate; NOT verified.

## Reproduce

All under `~/Claude Data/vf4ft-recomp/work/sync-kit/`, fresh boot, the installed game not running.

- Compositor on the card (expected to drop, needs a reboot afterwards):
  `bash s124sess.sh`
- Compositor off the card, game on the card (expected clean, about 25 minutes):
  `KWINGPU=radeon bash s124sess.sh`
- Results: `s124sess.out`, `s124sess-radeon.out`; per-run game logs in `out123cuts/c*/vf4ft.log`
  (the line `renderer: GPU ... on <name>` says which card drew).

Each session is a new hidden KWin (1920 x 1080, 120 Hz) with eight 5.5-second runs of the released
0.5.30 resumed from a snapshot. Neither script starts nvidia-smi logging except the one check above.
