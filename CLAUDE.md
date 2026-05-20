# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this repo is

Lua scripts that run **on the radio transmitter** (not on a PC) to score F3K "low launch" gliding rounds. Each `.lua` at the repo root is a self-contained build of the same scorer ported to a specific radio + firmware combination. There is no build system, package manager, or test harness — the scripts are copied to the radio's SD card and the radio's Lua VM runs them.

Authoritative version/release notes live in `MANIFEST.txt`. `PilotGuide.html` is the end-user manual.

## Working principles

- **One change at a time, verified on the radio before the next.** This rule was paid for. A multi-patch debugging session in this repo accumulated speculative changes across several variants, introduced a memory error mid-stack, and required a full revert to a known-good baseline. After each meaningful edit, copy to the SD card, run on the matching radio, and confirm correct behavior before continuing.
- **The known-good baseline is tagged `v2.0`.** When in doubt, `git diff v2.0 -- llXLit.lua` (or whichever variant) to see what's drifted from a verified-working state. The v2.0 feature set was confirmed working on hardware: scoring formula intact, 3-register peak tracking with `peak3` scored, side-by-side WIN/FLT timer display, flight minimum thresholds enforced.
- **Apply logic changes to every variant in the same family.** The OpenTX/EdgeTX telemetry scripts share ~95% of their logic and drift constantly. A fix landed in one file is *not* a fix until it lands in all five sibling DLG scripts (and `llEG12` carefully). See "Variants within OpenTX/EdgeTX telemetry" below.

## How to "test" changes

There is no automated test path. Verification means:
1. Read the diff against a working sibling script — they share ~95% of logic, so most logic regressions are visible by comparison.
2. Push the file to an SD card on the matching radio and exercise the flow.

When making logic changes, **apply the same change to every variant on the same platform** (see "Variants" below). The variants drift constantly; do not assume they are in sync without checking.

## Three platform families — these are NOT interchangeable

The scripts split into three families with **different runtime APIs**. Patches from one family rarely port directly to another:

| Family            | Files                                                                    | API entry points                          | Drawing                          | Audio                             | Time                |
|-------------------|--------------------------------------------------------------------------|-------------------------------------------|----------------------------------|-----------------------------------|---------------------|
| OpenTX / EdgeTX telemetry | `llXLit.lua`, `llX9L.lua`, `llX9D.lua`, `llGX12.lua`, `llPkt.lua`, `llEG12.lua` | `return { init, run, background }`        | Monochrome `lcd.draw*`, `INVERS`, `DBLSIZE`, `SMLSIZE`, `MIDSIZE` | `playTone`, `playNumber`          | `getTime() / 100` (centiseconds → seconds) |
| EdgeTX widget     | `llT16.lua` (also copied verbatim as `main.lua`)                         | `return { name, create, update, refresh, background }` | Color `lcd.color()`, `LCD_W`/`LCD_H` constants | `playTone`, `playNumber`          | `getTime() / 100`   |
| ETHOS widget      | `ll_main.lua`, `llX18.lua`                                               | ETHOS widget API (`paint`/`wakeup` per ETHOS conventions) | Color paint, `lcd.getWindowSize()` | `system.playNumber`, `system.playTone` | `os.clock()`        |

Notable cross-family pitfalls:
- `lcd.getWindowSize()` exists **only on ETHOS**. EdgeTX widgets must use `LCD_W` / `LCD_H`. (This was the v2.3.1 TX16S port fix.)
- Altitude unit code for **feet** is `10` on OpenTX/EdgeTX but `12` on ETHOS.
- Switch read threshold is `getValue() > 500` on OpenTX/EdgeTX — ETHOS uses `system.getSource(...):value()`.
- Event constants differ: OpenTX/EdgeTX use `EVT_VIRTUAL_*`; ETHOS uses concrete numeric codes (`EVT_ENTER = 97`, etc., declared at the top of each ETHOS file).

## Variants within OpenTX/EdgeTX telemetry

These six scripts share the **same** core logic — the differences are screen geometry, default switch, and (for `llEG12`) a feature add:

- `llXLit.lua` — Taranis X-Lite (W=128, SPLIT=86, default switch SC)
- `llX9L.lua` — Taranis X9 Lite
- `llX9D.lua` — Taranis X9D+ (W=212, SPLIT=142, default switch SF)
- `llGX12.lua` — Radiomaster GX12
- `llPkt.lua` — Radiomaster Pocket
- `llEG12.lua` — **Electric glider variant** of `llGX12`. Adds a dedicated **stop switch** (default SG) with its own `DETECT_STOP_SW` setup screen. Single press stops the current flight. Launch switch behavior is unchanged.

When fixing a bug in any of the five DLG scripts, apply the same fix to the other four. `llEG12` shares the bulk of the logic but has additional state for the stop switch — port carefully.

## Architecture of a single script

Every variant follows the same shape — read one file end-to-end and you understand all of them:

1. **Constants block** — scoring exponents, picker bounds, switch list, screen geometry. Tuning the scoring curve means editing `SCORE_TIME_EXP`, `BONUS_*`, `PENALTY_*` constants identically across all variants.
2. **`state` table** (or `widget` table for EdgeTX/ETHOS widgets) — the entire runtime state. There is no module system; everything hangs off this one table.
3. **Helper fns** — `getRawAlt`, `getRelAlt`, `getSwVal`, `beepShort/Long/Triple`, formatting.
4. **Detection** — `updateDetect` (launch switch), `updateDetectView` (A/B view switch), `confirmSwitch` / `confirmAlt`. Detection works by snapshotting all switches at `init()` (the `swLastVals` array) and watching for a HIGH→LOW transition.
5. **Round/flight lifecycle** — `resetSession`, `startTask`, `openWindow` (count-in), `startFlight`, `recordFlight`, `stopFlight`, `endTask`, `nextRound`.
6. **`updateTimers`** — the per-frame state machine that drives count-in, window timer, baseline sampling, peak tracking, and reads the launch switch.
7. **Draw fns** per screen — `drawDetect`, `drawDetectAlt`, `drawDetectViewSw`, `drawPicker`, `drawFlying`, `drawResults`.
8. **Screen state machine** — `state.screen` cycles `DETECT → DETECT_ALT → [UNIT_PROMPT] → DETECT_VIEW_SW → PICKER → FLYING → RESULTS`. Transitions live at the top of `run(event)`.

### Subtle invariants to preserve

- **`swLastVals[]` must be kept current on every frame in every detect-loop.** v2.3.1's bugfix was specifically that `updateDetectView()` was reading `swLastVals[]` without writing it back, so a launch switch held HIGH at `init()` time got masked after the view-switch screen. **Both `updateDetect()` and `updateDetectView()` must write `state.swLastVals[i] = v` inside their scan loop.** This bug exists only on the OpenTX/EdgeTX path; ETHOS files (`ll_main.lua`, `llX18.lua`) handle view-switch detection differently and are not affected.
- **A/B toggle requires double-click ENTER within 500 ms** (`50` centiseconds, since `getTime()` returns cs). Single ENTER only arms the timer; second ENTER within window fires. `enterLastTime` must reset to `0` in `openWindow()` so the window-open ENTER never half-arms a toggle.
- **Flight qualification:** a flight scores only if `dur >= 10 AND peak >= 7ft`. Do not relax these thresholds without also updating `MANIFEST.txt` and `PilotGuide.html`.
- **`pickerMaxFlight` (not window duration) is `T_max`** in the Screen B nonlinear formula. v2.2 changed this; do not regress.
- **Window cap on in-progress flights:** if the window expires while flying, `endTask()` calls `stopFlight(capDur)` so the recorded duration is clamped to the window boundary.

### Scoring formula invariants — DO NOT change without intent

`calcScore(dur, peak)` at the top of every variant is the single source of truth for the F3K-normalized score. Its constants are tuned to the F3K rule set and the pilot community's feel for "fair scoring":

    local SCORE_TIME_EXP    = 0.425  -- concave time-score curve
    local BONUS_THRESHOLD   = 100    -- ft: below earns a bonus, above earns a penalty
    local BONUS_EXP         = 1.6    -- bonus-curve exponent (low-launch reward)
    local BONUS_SCALE       = 0.113  -- bonus multiplier
    local PENALTY_EXP       = 2.3    -- penalty-curve exponent (high-launch deterrent)
    local PENALTY_SCALE     = 0.09   -- penalty multiplier

The formula evaluated is:

    st    = (dur / pickerMaxFlight) ^ SCORE_TIME_EXP  *  1000
    if peak <= 100:
        score = st + (100 - peak) ^ 1.6  * 0.113
    else:
        score = st - (peak - 100) ^ 2.3  * 0.09

**These are fractional exponents on purpose.** A future session looking at `^0.425` will feel an urge to round to `^0.4` or "simplify" to a polynomial. Don't. The curve shape is the whole point: `0.425` produces the right concavity for time scoring, `1.6` and `2.3` produce asymmetric reward/punishment around the 100 ft launch threshold. The scale constants (`0.113` and `0.09`) are tuned to keep the bonus/penalty magnitudes balanced against the 1000-point time component. Changing any single number without changing the others as a coordinated tuning pass will produce nonsense scores that look almost-right and are insidiously wrong.

**The peak that goes into `calcScore` is `peak3`, not `peak1`.** The three-register sift in `updateTimers` (around line 465 in `llXLit.lua`) tracks the three highest altitude samples in the post-launch monitoring window (`ALT_WINDOW = 5` seconds). `peak3` is the third-highest — deliberately. This is anti-spike behavior: a single bad altimeter sample at apex won't dominate the scored peak. Do not "fix" this to use `peak1`; it isn't broken.

**Pre-launch baseline is implicit in `getRelAlt`.** Peak tracking compares relative altitude (`rel = getRelAlt(...)`), so the baseline tare happens before the launch detection — not afterward. Don't move baseline sampling into the post-launch path.

## Editing conventions

- Keep the file header changelog block in sync with `MANIFEST.txt`. Bumping the version means editing the `v2.3.1` literal in **every** affected script header *and* in every `lcd.drawText(..., "LL v2.3.1 ...")` UI string.
- The header `Install to:` path in OpenTX/EdgeTX scripts must match the filename — telemetry script filenames are limited to **6 characters** (excl. extension).
- ETHOS install path is always `/scripts/LLScore/main.lua` — the per-radio file (`ll_main.lua`, `llX18.lua`) is **renamed to `main.lua`** at install time. This is why `main.lua` and `llT16.lua` are byte-identical at the repo root: `main.lua` is the staged install copy.

## Deferred work

Two pilot-requested features were planned but deferred during the v2.0 recovery — they are not lost, just gated behind "baseline must stay stable first":

1. **Assignable window-start button** (requested by Chris). A configurable switch source that, when activated, opens the working window directly — bypassing the count-in beep sequence on the picker screen. Useful for pilots who prefer to self-cue. Implementation note: this is an addition to the picker screen state, not a replacement; the existing count-in path must remain available as the default.

2. **More prominent window-timer display** (requested by Dave). The current side-by-side WIN/FLT layout on the flying screen is correct, but the WIN timer is the same size as FLT, and Dave finds it hard to read in sunlight at arm's length. The intended fix is a larger WIN font with FLT demoted to a secondary position — geometry only, no logic change.

Both deferrals follow the same discipline: the v2.0 baseline is verified working on hardware, so adding features happens **one change, on one variant, tested on the matching radio, before propagating**. The recovery this repo went through is the reason for that rule.

## Cross-repo invariants

This repo is independent of the on-board telemetry/scoring hardware path:

- [F3kTransponder](https://github.com/lytlebrent3/F3kTransponder) — ESP32-S3 on-board flight unit firmware. Different score paradigm (rule-set + window-based, communicated over UDP to a BaseStation), unrelated wire format.
- [F3kBaseStation](https://github.com/lytlebrent3/F3kBaseStation) — Python scoring/contest server paired with F3kTransponder.

These radio-side Lua widgets are pilot-personal practice tools. They do not consume or produce data from the Transponder/BaseStation system. Same author, related sport, separate scoring lineage.

## Line endings

`.gitattributes` pins source files to LF in the repo and converts to native on checkout. This forward-compat exists for cross-platform consistency with the sister repos.
