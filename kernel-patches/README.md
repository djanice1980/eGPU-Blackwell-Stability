# Kernel patches (amdgpu)

Driver-side fixes found on this machine that are not (yet) upstream. Unlike `patches*/`
(NVIDIA open modules, applied by the pacman hook), these touch the in-tree amdgpu driver.

## 0001-drm-amd-display-Allow-300-ms-for-HDMI-FRL-link-training.patch (Sep 19, 2026)

One line in `drivers/gpu/drm/amd/display/dc/link/protocols/link_hdmi_frl.c`: the LTS:3
FLT_update budget goes from 105 polls (~210 ms) to 155 (~300 ms) at every FRL rate. Root cause
and the two captured trainings are in the runbook (Sep 19); the short form: the LG C2 needs
~180 ms after its LTP request to lock, and at 10G x4 (4K120 10-bit) its LTP request itself
comes ~45 ms after the rate write, so the total misses the single 210 ms budget that the driver
never restarts, while at 6G x4 (4K60) it just fits. AMD's own 7.4 change grants 300 ms only
for >= 16 Gbps.

- `*.patch` — for kernel 7.2.x (what CachyOS ships). Built and installed with
  `tools/amdgpu-frl-module/build.sh` as a module override, no custom kernel package.
  **Verified Sep 19 20:15**: 5/5 DPMS wakes at 4K120 10-bit RGB (10G x4) trained on the first
  try (logs in `docs/logs/frl-lt-4k120-fixed-*.log`), versus 1 in 2 failing before.
- `*.amd-staging-drm-next.patch` — the same change rebased on AMD's staging branch, which
  already carries the >= 16 Gbps conditional; this is the form to send to amd-gfx.

## 0002-drm-amd-display-Gate-HDMI-FRL-status-polling-on-active-rate.patch (Sep 20, backport)

Straight backport of upstream `drm/amd/display: Gate HDMI FRL status polling on active FRL link
rate` (amd-staging-drm-next, 2026-08-04), absent from 7.2.x. One line:

    -		if (dc_link->connector_signal != SIGNAL_TYPE_HDMI_FRL)
    +		if (dc_link->frl_link_settings.frl_link_rate == 0)

Without it the 200 ms FRL watchdog is dead code — `connector_signal` is `SIGNAL_TYPE_HDMI_TYPE_A`
for an HDMI connector and never `SIGNAL_TYPE_HDMI_FRL`, so every link is skipped. Proven on this
machine: five minutes of `drm.debug=0x2` with the diagnostics below installed and a live FRL
stream produced zero lines.

## 0003-local-HDMI-FRL-watchdog-diagnostics-and-retrain-on-loss-of-lock.patch (Sep 20-21, local)

Local only — the rate limiter and edge-detect state are file statics, fine for one FRL link. It
began as four separate patches; they were consolidated because each was rewriting lines the
previous one had added, which broke the build script's "is it already applied" check. Keep it as
one patch.

1. **Diagnostics, per 200 ms poll, `drm_dbg`** (silent unless `drm.debug=0x2`): the DDC result of
   each read, the Update_0 byte, and the status flags with clock-detect and per-lane lock bits.
   Upstream ignores the DDC return value, so a mute sink reads back as all-zero flags and looks
   identical to a happy one.
2. **Link re-enable on loss of lock.** While an FRL rate is active and the sink reports all four
   lanes unlocked, run `dc_link_dp_handle_link_loss()` — the DP hot-plug path's recovery, which
   is generic: dpms off then on over the link's pipes, re-running FRL link training. Debounced
   three polls (~600 ms) so modeset transients are ignored, then one attempt every ~4.5 s (5 s
   until Sep 28; see point 7) for twelve attempts, then once a minute with no hard stop
   (Sep 25). A polling gap over 2 s
   (output switched off) resets the episode. Upstream reacts only to `FLT_UPDATE`, which the sink raises during training, so a
   link that trains, is acknowledged with FRL_START, then loses lock is never noticed.
   `dc_link_detect(DETECT_REASON_RETRAIN)` was tried first and does **not** work: measured
   2026-09-22, twelve requests over 56 s caused no modeset and no lock.
3. **Warning-level record.** Lock-state transitions (masked to the lock-relevant bits, because the
   sink toggles its error-counter bits constantly), the retrain request, the recovery, and the
   `200ms frl status polling starts/stops` messages all land in an ordinary journal.
4. **Sink error counters (Sep 27).** While every lane is unlocked, and once at lock, read SCDC
   0x50-0x5A (per-lane error counts + Reed-Solomon corrections, each with a valid flag) and log
   them with the time since the episode began — at the first unlocked poll, on any change (at
   most 1/s), and at lock. Looking for a readiness signal to replace the fixed retry timer. There
   is none: the valid flags stay clear until lock.
5. **`mutex_trylock`, never `mutex_lock` (Sep 27).** `amdgpu_dm_atomic_commit_tail()` holds
   `dc_lock` while it calls `cancel_delayed_work_sync()` on this work; a blocking lock here froze
   the desktop at 20:33 on Sep 27. A commit holding the lock is changing the display anyway, so
   the pass is skipped (logged) and the retry schedule tries again.
6. **No lock-free action on the sink's update flags (Sep 27).** Upstream's poll cleared
   `FRL_START`/`FLT_UPDATE`/`SOURCE_TEST_UPDATE` in the sink and reprogrammed the transmitter, even
   re-running link training, with no lock held. That races a commit's own training, which polls
   the same flags every 2 ms. Now the flags are only logged (raised, cleared, how long). A
   `FLT_UPDATE` still up on two consecutive polls requests the same locked full re-enable as
   point 2: every 3 s for three requests, then once a minute. Every re-enable is logged with its
   reason.
7. **Settle window after link training (Sep 28).** The debounce used to count polls taken during
   a commit's own link training, when the TV is unlocked by definition. At a 4K60 -> 4K120 switch
   that made the watchdog tear down the fresh link 21-117 ms after FRL_START, but the TV needs
   0.42-0.83 s after FRL_START to lock. Every training start and the end of the FRL_START
   handshake now stamp a timestamp, and unlocked polls within 3.5 s of it are not counted, so
   every link gets ~4.1 s after FRL_START before it is torn down. The fast retry interval
   dropped from 5 s to 3 s, so the window now sets the retry spacing (~4.5 s). The debounce count
   restarts at each re-enable request, so re-enabled links get the window too; before that fix
   (Sep 28 evening) they got only ~2.5 s. The window went 2 s -> 4.4 s (no extra locks) -> 3 s ->
   3.5 s, after locks of 3123 and 3271 ms. No link given 4.5 s or more has ever locked late.
   When the TV locks, the watchdog logs `sink locked N ms after the last link training`.

Confirmation is then passive. `journalctl -k` covers **only the current boot**, even with
`--since`, so this form reads every boot in range:

    journalctl _TRANSPORT=kernel --since yesterday | grep -E "HDMI FRL|frl status polling|DMCUB error|power_psr"

| what the journal shows | reading |
|---|---|
| nothing but the boot `DP-HDMI FRL PCON supported` line | the fault did not occur, or the watchdog is not armed (check for the `polling starts` line) |
| `loss of lock ... re-enabling the link` then `lock restored` | the fault occurred and the re-enable fixed it |
| `continuing once a minute` then more `loss of lock` lines | the sink is not locking even after a minute of fast retries; the loop keeps going at one attempt a minute |
| `display commit in progress -- link re-enable skipped this pass` | a request collided with a commit and stepped aside (point 5); the next attempt follows |
| `sink raised FLT_UPDATE` / `FRL_START` / `SOURCE_TEST_UPDATE`, then `cleared after N ms` | the watchdog saw a sink flag (point 6); before Sep 27 it would have acted on it lock-free |
| `FLT_UPDATE still raised after 2 polls ... re-enabling the link` | the sink asked for a retrain that nothing was running; handled through the locked path |
| `sink locked N ms after the last link training` | lock latency after training (point 7); a link is torn down ~4100 ms after training (3.5 s window + ~0.6 s debounce); values approaching that mean the window is too short |
| `sink state changed` lines only | transitions happened without meeting the retrain condition; the sink was reporting lock while the panel was dark |


## 0004-local-amdgpu.frl_ffe_levels-advertise-TxFFE-levels-to-the-HDMI-FRL-sink.patch (Oct 15, local, experimental)

Adds `amdgpu.frl_ffe_levels` (uint, 0-3, default 0, `0644`): the number of TxFFE (transmitter
pre-emphasis) levels advertised to the sink in SCDC Config_1 at every FRL link training. On Linux
`dc->debug.limit_ffe` is declared and never assigned, so amdgpu has always advertised 0 and the TV
could never ask for equalisation; a 0xE ("next FFE") request was turned into "lower link rate". The
hardware path exists on DCN 3.5 (`dpcs32_program_eq_setting`, levels 0-3 via the VBIOS table) and the
training loop already steps the level on 0xE.

- **0 (default):** stock behaviour, unchanged training.
- **Non-zero:** the sink may request FFE; each request and the level a link trained at are logged at
  warning level (`sink requested next TxFFE -> level N`, `trained rate=R with TxFFE level N`).
- **Runtime:** `echo 3 | sudo tee /sys/module/amdgpu/parameters/frl_ffe_levels`; read at each training.
- **`amdgpu.frl_ffe_force` (0-3, default 0, added the same day):** start every training at TxFFE level
  N instead of 0, whether or not the sink asks. The first A/B showed the LG C2 never requests FFE
  (0 of 42 at 3 levels), so this is the remaining source-side lever: pre-emphasis the sink did not
  ask for, tested for its effect on live-stream lock. Runtime-writable the same way; the PASSED log
  line reports `forced N`.

Why: on 2026-10-15 a cable sold as "8K/10K HDMI 2.1" trained 10G x4 39/39 times and the LG C2 locked
0/39 within the settle window, the same "trains but never locks" signature as the certified cable at
~20-50%. A cable changing the rate points at signal margin, which TxFFE exists to correct. Unproven
until the A/B in the runbook (Oct 15) is run.

## Which series a kernel gets

`tools/amdgpu-frl-module/build.sh` uses `kernel-patches/<major>.<minor>/` when that directory
exists, and the numbered patches in this directory otherwise (7.2.x).

| Directory | Kernel | Contents |
|---|---|---|
| (this one) | 7.2.x | 0001 to 0004 |
| `7.3/` | 7.3.x | 0001, 0003, 0004, 0005 (no color-depth clamp on FRL), 0006 (no destructive FRL test on a live link). 0002 is upstream there. |
| `7.3-amd-lt/` | 7.3.x, test only | AMD's own training timing in place of 0001, for the Oct 23 A/B. Select with `PATCH_SERIES=7.3-amd-lt`. |
| `7.4/` | 7.4.x | The same five as `7.3/`, ported Dec 22 (below). |

Patches are applied with `patch --fuzz=0`: line offsets are accepted, changed context is not.
A patch that no longer fits stops the build with "the patch needs rebasing" instead of being
placed by guesswork. The reason is the 7.4 port: with patch's default fuzz, `7.3/0006` applied
"cleanly" to 7.4 into the DisplayPort branch of
`should_verify_link_capability_destructively()` rather than the HDMI FRL branch, because 7.4
added one `else if` there and both branches end in the same closing braces.

## 7.4 series (`7.4/`, Dec 22, 2026)

Kernel 7.4 carries AMD's rework of FRL link training (`ae5df7bc`, `d6751306`): the loops are
timed by timestamps instead of counted polls, with 220 ms allowed, or 320 ms at >= 16 Gbps.

- **0001** is now one assignment: `poll_timeout_ns = 320 * 1000 * 1000` at every rate. The LG
  C2 trains at 10G, so stock 7.4 gives it 220 ms; that code failed 4 of 28 trainings at 221 ms
  on this TV in the Oct 23 A/B (each retried about 0.4 s later).
- **0003**: four hunks unchanged, three redone on 7.4's context. 7.4's
  `hdmi_frl_status_polling_work()` already takes `dc_lock` with `mutex_trylock()`, so the
  deadlock half of the 7.3 patch is upstream. What the patch still changes in that function is
  the recovery call: `dc_link_dp_handle_link_loss()` in place of
  `dc_link_detect(DETECT_REASON_RETRAIN)`, which re-reads the EDID and leaves the link alone.
- **0004, 0005**: same changes, regenerated with 7.4's context after each hunk's placement was
  read.
- **0006**: placed by hand as the final `else` of the HDMI FRL chain (see above).

State: built for 7.4.0-1-cachyos with 0 compiler warnings and the expected module parameters.
Not yet run on the TV; the wake behavior on 7.4 is unmeasured.
