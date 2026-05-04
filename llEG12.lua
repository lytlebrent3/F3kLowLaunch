-- ============================================================
--  LOW LAUNCH SCORER — ELECTRIC  v2.3.1  (OpenTX/EdgeTX Telemetry Script)
--  Platform : Radiomaster GX12 | Firmware: EdgeTX
--  Branch   : EGX12 — Electric motor glider variant
--
--  Coded by Claude Sonnet 4.6 as guided by Brent Lytle - April 2026
--
--  Install to: /SCRIPTS/TELEMETRY/llEG12.lua
--  NOTE: Filename must be 6 chars or less (excl. extension).
--        Assign in Model > Telemetry > Screens > Script.
--        Power cycle after install if script does not appear.
--
--  ELECTRIC VARIANT DIFFERENCES FROM DLG (llGX12):
--    Launch switch:  hold=baseline, release=start flight (identical to DLG)
--    Stop switch:    new dedicated switch (default SG, auto-detectable)
--                    single press stops current flight immediately
--    Scoring:        identical A/B dual scoring to DLG branch
--
--  CHANGELOG:
--    v2.3.1 (April 2026) - Initial electric branch (EGX12)
--           Forked from llGX12.lua v2.3.1
--           Added dedicated stop switch: hold+release auto-detect,
--           default SG (idx 7), single press stops current flight
--           Added DETECT_STOP_SW setup screen (after DETECT_VIEW_SW)
--           Hint bar updated to show stop switch label during flight
--           Launch switch behaviour unchanged (hold=baseline, release=start)
-- ============================================================
local ALT_UNIT_FEET     = 10    -- confirmed unit code for feet on OpenTX 2.3.15 / X9D+
local SIM_ALT_MAX       = 200   -- feet: throttle full-up maps to this altitude
local ALT_SCALE_METERS  = 3.28  -- multiply metres reading to get feet
local SCORE_TIME_EXP    = 0.425 -- exponent for concave time score curve
local SCORE_MAX         = 1100  -- hard ceiling
local SCORE_MIN         = 0     -- hard floor
local BONUS_THRESHOLD   = 100   -- ft: below this earns a bonus
local BONUS_EXP         = 1.6   -- exponent for bonus curve
local BONUS_SCALE       = 0.113 -- multiplier for bonus
local PENALTY_EXP       = 2.3   -- exponent for penalty curve
local PENALTY_SCALE     = 0.09  -- multiplier for penalty
local COUNT_IN_SECS     = 5     -- total count-in duration before window opens
local ALT_WINDOW        = 5     -- seconds to monitor peak altitude
local BASELINE_MAX_SAMP = 10    -- number of samples to average for baseline
local PICKER_MIN        = 30     -- 0:30
local PICKER_MAX        = 1800   -- 30:00
local PICKER_STEP       = 5
local PICKER_DEF        = 180    -- 3:00
local SW_THRESH         = 500   -- getValue threshold for switch pressed
local SPLIT             = 86    -- x-position of sidebar divider
local W                 = 128   -- screen width
local H                 = 64    -- screen height
local EVT_ENTER_BRK = EVT_VIRTUAL_ENTER
local EVT_EXIT_BRK  = EVT_VIRTUAL_EXIT
local EVT_UP        = EVT_VIRTUAL_PREV
local EVT_DN        = EVT_VIRTUAL_NEXT
local EVT_UP_REPT   = EVT_VIRTUAL_PREV_REPT
local EVT_DN_REPT   = EVT_VIRTUAL_NEXT_REPT
local SWITCH_LIST   = {"sa","sb","sc","sd","se","sf","sg","sh"}
local SWITCH_LABELS = {"SA","SB","SC","SD","SE","SF","SG","SH"}
local DEFAULT_SW_IDX      = 6  -- SF as fallback default for launch
local DEFAULT_VIEW_SW_IDX = 4  -- SD as fallback default for view toggle
local DEFAULT_STOP_SW_IDX = 7  -- SG as fallback default for stop switch
local ALT_SCAN_LIST   = {"Alt","Altitude","GAlt","altitude","alt","thr"}
local ALT_SCAN_LABELS = {"Alt","Altitude","GAlt","altitude","alt","Thr(sim)"}
local DEFAULT_ALT     = "Alt"  -- fallback if ENTER pressed without finding
local state = {
  screen          = "DETECT",
  swName          = "",
  swId            = -1,
  swIds           = {},
  swLastVals      = {},
  swDetected      = false,
  swDetectMsg     = "Hold your launch switch,",
  swDetectMsg2    = "then release it.",
  manualIdx       = 1,
  manualMode      = false,
  altDetected     = false,
  altName         = DEFAULT_ALT,
  altManualMode   = false,
  altManualIdx    = 1,
  altFoundName    = "",   -- name of first auto-found sensor
  altUnitCode     = -1,   -- raw unit code from getFieldInfo
  altScaleFactor  = 1.0,  -- 1.0 = feet (no scaling), 3.28 = metres->feet
  thrSimMode      = false, -- true when throttle stick selected as alt source
  altUnitChecked  = false,-- true once unit prompt has been handled
  altUnitPrompt   = false,-- true when showing the metres prompt
  pickerStep      = 1,
  pickerWindow    = PICKER_DEF,
  pickerMaxFlight = PICKER_DEF,
  windowDuration  = 0,
  windowStart     = 0,
  windowRunning   = false,
  windowReady     = false,
  countIn         = false,   -- true during 3-beep count-in before window opens
  countInStart    = 0,
  countInBeep3    = false,
  countInBeep2    = false,
  countInBeep1    = false,
  flightStart     = 0,
  flightRunning   = false,
  flightCount     = 0,
  flightLog       = {},
  totalScore      = 0,
  totalF3K        = 0,
  lastSwVal       = 0,
  swPressed       = false,
  altBaseSamples     = {},
  altBaseSampleStart = 0,
  altBaseline        = 0,
  peak1           = 0,
  peak2           = 0,
  peak3           = 0,
  altMonitoring   = false,
  altMonitorStart = 0,
  altFrozen       = false,
  viewSwName      = "",
  viewSwId        = -1,
  viewSwDetected  = false,
  viewSwLastVal   = 0,
  viewSwPressed   = false,
  viewSwManualMode= false,
  viewSwManualIdx = 1,
  -- Stop switch (electric branch)
  stopSwName      = "",
  stopSwId        = -1,
  stopSwDetected  = false,
  stopSwLastVal   = 0,
  stopSwPressed   = false,
  stopSwManualMode= false,
  stopSwManualIdx = 1,
  stopSwLabel     = "STOP",  -- display label, set on confirm
  viewScreen      = "B",
  totalA          = 0,
  altId           = -1,
  alarm60         = false,
  alarm30         = false,
  exitRequested   = false,
  resultsScroll   = 0,
  enterLastTime   = 0,   -- centiseconds; for A/B double-click guard
}
local function fmtWhole(secs)
  secs = math.max(0, math.floor(secs or 0))
  return string.format("%d:%02d", math.floor(secs/60), secs%60)
end
local function fmtTenths(secs)
  secs = math.max(0, secs or 0)
  local w = math.floor(secs)
  local t = math.floor((secs - w) * 10)
  return string.format("%d:%02d.%d", math.floor(w/60), w%60, t)
end
local function fmtScore(val)
  return string.format("%.1f", val or 0)
end
local function beepShort() playTone(1760, 100, 0) end
local function beepLong()  playTone(1320, 500, 0) end
local function beepTriple()
  playTone(1760, 80, 0)
  playTone(1760, 80, 0)
  playTone(1760, 80, 0)
end
local function getRawAlt()
  if state.altId >= 0 then
    local v = getValue(state.altId)
    if type(v) == "number" then
      if state.thrSimMode then
        return math.max(0, (v + 1024) / 2048 * SIM_ALT_MAX)
      else
        return v * state.altScaleFactor
      end
    end
  end
  return nil
end
local function getRelAlt()
  local r = getRawAlt()
  if r == nil then return 0 end
  return r - state.altBaseline
end
local function getSwVal()
  if state.swId >= 0 then
    local v = getValue(state.swId)
    if type(v) == "number" then return v end
  end
  return 0
end
local function startBaselineCapture()
  state.altBaseSamples      = {}
  state.altBaseSampleStart  = getTime() / 100
end
local function addBaselineSample()
  if #state.altBaseSamples < BASELINE_MAX_SAMP then
    local raw = getRawAlt()
    if raw then
      state.altBaseSamples[#state.altBaseSamples + 1] = raw
    end
  end
end
local function commitBaseline()
  local n = #state.altBaseSamples
  if n == 0 then
    state.altBaseline = getRawAlt() or 0
  else
    local sum = 0
    for i = 1, n do sum = sum + state.altBaseSamples[i] end
    state.altBaseline = sum / n
  end
  state.altBaseSamples = {}
end
local function confirmSwitch(idx)
  state.swName     = SWITCH_LIST[idx]
  local info       = getFieldInfo(state.swName)
  state.swId       = info and info.id or -1
  state.swDetected = true
  state.lastSwVal  = getSwVal()
  state.swPressed  = false
  beepTriple()
end
local function updateDetect()
  if state.swDetected or state.manualMode then return end
  for i = 1, #SWITCH_LIST do
    local id = state.swIds[i]
    if id and id >= 0 then
      local v = getValue(id)
      if type(v) == "number" then
        local wasHigh = (state.swLastVals[i] or 0) > SW_THRESH
        local isHigh  = v > SW_THRESH
        if wasHigh and not isHigh then
          confirmSwitch(i)
          return
        end
        state.swLastVals[i] = v
      end
    end
  end
end
local function confirmViewSwitch(idx)
  state.viewSwName     = SWITCH_LIST[idx]
  local info           = getFieldInfo(state.viewSwName)
  state.viewSwId       = info and info.id or -1
  state.viewSwDetected = true
  if state.viewSwId >= 0 then
    local v = getValue(state.viewSwId)
    if type(v) == "number" then state.viewSwLastVal = v end
  end
  beepShort()
end
local function updateDetectView()
  if state.viewSwDetected or state.viewSwManualMode then return end
  for i = 1, #SWITCH_LIST do
    local id = state.swIds[i]
    if id and id >= 0 then
      local v = getValue(id)
      if type(v) == "number" then
        local wasHigh = (state.swLastVals[i] or 0) > SW_THRESH
        local isHigh  = v > SW_THRESH
        state.swLastVals[i] = v   -- keep shadow current so launch-sw state stays accurate
        if wasHigh and not isHigh then
          confirmViewSwitch(i)
          return
        end
      end
    end
  end
end
local function confirmStopSwitch(idx)
  state.stopSwName     = SWITCH_LIST[idx]
  state.stopSwLabel    = SWITCH_LABELS[idx]
  local info           = getFieldInfo(state.stopSwName)
  state.stopSwId       = info and info.id or -1
  state.stopSwDetected = true
  if state.stopSwId >= 0 then
    local v = getValue(state.stopSwId)
    if type(v) == "number" then state.stopSwLastVal = v end
  end
  beepShort()
end
local function updateDetectStopSw()
  if state.stopSwDetected or state.stopSwManualMode then return end
  for i = 1, #SWITCH_LIST do
    local id = state.swIds[i]
    if id and id >= 0 then
      local v = getValue(id)
      if type(v) == "number" then
        local wasHigh = (state.swLastVals[i] or 0) > SW_THRESH
        local isHigh  = v > SW_THRESH
        state.swLastVals[i] = v   -- keep shadow current (v2.3.1 bugfix)
        if wasHigh and not isHigh then
          confirmStopSwitch(i)
          return
        end
      end
    end
  end
end
local function confirmAlt(name)
  if name == "thr" then
    local info = getFieldInfo(name)
    state.altId       = info and info.id or -1
    state.altName     = name
    state.thrSimMode  = true
    state.altScaleFactor = 1.0
    state.altUnitChecked = true
    state.altDetected = true
    beepShort()
    return
  end
  state.thrSimMode = false
  local info = getFieldInfo(name)
  if info then
    state.altId       = info.id
    state.altName     = name
    state.altUnitCode = info.unit or -1
  else
    state.altName     = name
    state.altUnitCode = -1
  end
  if state.altUnitCode ~= ALT_UNIT_FEET then
    state.altUnitPrompt  = true
    state.altScaleFactor = 1.0
  else
    state.altScaleFactor = 1.0
    state.altUnitChecked = true
  end
  state.altDetected = true
  beepShort()
end
local function scanAltSensors()
  for i = 1, #ALT_SCAN_LIST do
    local info = getFieldInfo(ALT_SCAN_LIST[i])
    if info then return ALT_SCAN_LIST[i] end
  end
  return ""
end
local function calcScore(dur, peak)
  local tmax = state.pickerMaxFlight
  if tmax <= 0 then return 0 end
  local ratio = dur / tmax
  if ratio < 0 then ratio = 0 end
  if ratio > 1 then ratio = 1 end
  local st = (ratio ^ SCORE_TIME_EXP) * 1000
  local score
  if peak <= BONUS_THRESHOLD then
    score = st + ((BONUS_THRESHOLD - peak) ^ BONUS_EXP) * BONUS_SCALE
  else
    score = st - ((peak - BONUS_THRESHOLD) ^ PENALTY_EXP) * PENALTY_SCALE
  end
  if score > SCORE_MAX then score = SCORE_MAX end
  if score < SCORE_MIN then score = SCORE_MIN end
  return score
end
local function resetSession()
  state.windowStart    = 0
  state.windowRunning  = false
  state.windowReady    = false
  state.countIn        = false
  state.countInStart   = 0
  state.countInBeep3   = false
  state.countInBeep2   = false
  state.countInBeep1   = false
  state.flightRunning  = false
  state.flightStart    = 0
  state.flightCount    = 0
  state.flightLog      = {}
  state.totalScore     = 0
  state.totalF3K       = 0
  state.totalA         = 0
  state.alarm60        = false
  state.alarm30        = false
  state.exitRequested  = false
  state.altBaseline    = 0
  state.altBaseSamples = {}
  state.peak1          = 0
  state.peak2          = 0
  state.peak3          = 0
  state.altMonitoring  = false
  state.altFrozen      = false
  state.resultsScroll  = 0
  state.enterLastTime  = 0
end
local function startTask()
  resetSession()
  state.windowDuration = state.pickerWindow
  state.lastSwVal      = getSwVal()
  state.swPressed      = (state.lastSwVal > SW_THRESH)
  state.screen         = "FLYING"
  beepShort()
end
local function nextRound()
  resetSession()
  state.windowDuration = state.pickerWindow
  state.lastSwVal      = getSwVal()
  state.swPressed      = (state.lastSwVal > SW_THRESH)
  state.screen         = "FLYING"
  beepShort()
end
local function openWindow()
  state.lastSwVal    = getSwVal()
  state.swPressed    = (state.lastSwVal > SW_THRESH)
  state.countIn      = true
  state.countInStart = getTime() / 100
  state.countInBeep3 = false
  state.countInBeep2 = false
  state.countInBeep1 = false
end
local function startFlight()
  if state.flightRunning or not state.windowReady then return end
  state.flightStart    = getTime() / 100
  state.flightRunning  = true
  state.peak1          = 0
  state.peak2          = 0
  state.peak3          = 0
  state.altFrozen      = false
  beepShort()
end
local function recordFlight(dur, peak)
  local llScore  = (dur - peak) / 2
  local score    = calcScore(dur, peak)
  local scoreA   = dur - peak
  state.flightCount = state.flightCount + 1
  state.totalScore  = math.max(state.totalScore, llScore)
  state.totalF3K    = state.totalF3K + score       -- Screen B: running sum for average
  state.totalA      = state.totalA + scoreA
  local newEntry    = { dur=dur, peakAlt=peak, score=llScore, f3k=score, scoreA=scoreA }
  for i = #state.flightLog, 1, -1 do
    state.flightLog[i + 1] = state.flightLog[i]
  end
  state.flightLog[1] = newEntry
  beepLong()
end
local function stopFlight(capDur)
  if not state.flightRunning then return end
  local dur           = getTime() / 100 - state.flightStart
  if capDur and capDur < dur then dur = capDur end  -- cap at window boundary if given
  state.flightRunning = false
  local peak = state.altFrozen and state.peak3
               or math.max(0, getRelAlt())
  if dur >= 10 and peak >= 7 then
    recordFlight(dur, peak)
  end
end
local function endTask()
  if state.flightRunning then
    local windowEnd = state.windowStart + state.windowDuration
    local capDur    = windowEnd - state.flightStart
    stopFlight(math.max(0, capDur))
  end
  state.windowRunning = false
  state.screen        = "RESULTS"
  state.resultsScroll = 0
  beepTriple()
end
local function updateTimers()
  if state.screen == "DETECT" then
    updateDetect()
    return
  end
  if state.screen == "DETECT_STOP_SW" then
    updateDetectStopSw()
    return
  end
  if state.exitRequested then
    state.exitRequested = false
    if state.screen == "FLYING" then endTask() end
    return
  end
  if state.screen ~= "FLYING" then return end
  if state.countIn then
    local now     = getTime() / 100
    local elapsed = now - state.countInStart
    if not state.countInBeep3 and elapsed >= 2 then
      state.countInBeep3 = true ; beepShort()  -- "3"
    end
    if not state.countInBeep2 and elapsed >= 3 then
      state.countInBeep2 = true ; beepShort()  -- "2"
    end
    if not state.countInBeep1 and elapsed >= 4 then
      state.countInBeep1 = true ; beepShort()  -- "1"
    end
    if elapsed >= COUNT_IN_SECS then
      state.countIn        = false
      state.windowStart    = now
      state.windowRunning  = true
      state.windowReady    = true
      beepLong()
    end
    return
  end
  if state.windowRunning then
    local now = getTime() / 100
    local rem = state.windowDuration - (now - state.windowStart)
    if rem <= 0 then endTask() ; return end
    if rem <= 60 and not state.alarm60 then
      state.alarm60 = true ; playNumber(60, 0) ; beepLong()
    end
    if rem <= 30 and not state.alarm30 then
      state.alarm30 = true ; playNumber(30, 0) ; beepShort() ; beepShort()
    end
    if state.flightRunning then
      if now - state.flightStart >= state.pickerMaxFlight then
        stopFlight() ; return
      end
    end
    if state.altMonitoring and not state.altFrozen then
      local rel = getRelAlt()
      if rel > state.peak1 then
        state.peak3 = state.peak2 ; state.peak2 = state.peak1 ; state.peak1 = rel
      elseif rel > state.peak2 then
        state.peak3 = state.peak2 ; state.peak2 = rel
      elseif rel > state.peak3 then
        state.peak3 = rel
      end
      if now - state.altMonitorStart > ALT_WINDOW then
        state.altFrozen     = true
        state.altMonitoring = false
        playNumber(math.floor(state.peak3 + 0.5), 0)
        beepShort()
      end
    end
  end
  if state.viewSwId >= 0 then
    local vv = getValue(state.viewSwId)
    if type(vv) == "number" and vv ~= state.viewSwLastVal then
      state.viewSwPressed = (vv > SW_THRESH)
      state.viewSwLastVal = vv
    end
  end
  -- Stop switch: single press stops current flight
  if state.stopSwId >= 0 then
    local sv = getValue(state.stopSwId)
    if type(sv) == "number" then
      local wasStop = state.stopSwPressed
      state.stopSwPressed = (sv > SW_THRESH)
      state.stopSwLastVal = sv
      if state.stopSwPressed and not wasStop then
        if state.flightRunning then
          stopFlight()
          beepShort()
        end
      end
    end
  end
  local swVal = getSwVal()
  if swVal ~= state.lastSwVal then
    local wasPressed = state.swPressed
    state.swPressed  = (swVal > SW_THRESH)
    state.lastSwVal  = swVal
    if state.swPressed and not wasPressed then
      if not state.windowReady and not state.countIn then
        openWindow()
      else
        stopFlight()
        startBaselineCapture()
        state.peak1          = 0
        state.peak2          = 0
        state.peak3          = 0
        state.altMonitoring  = false
        state.altFrozen      = false
      end
    elseif not state.swPressed and wasPressed then
      commitBaseline()
      if state.windowReady then
        startFlight()
        local now             = getTime() / 100
        state.altMonitorStart = now
        state.altMonitoring   = true
        state.altFrozen       = false
        state.peak1          = 0
        state.peak2          = 0
        state.peak3          = 0
      end
    end
  else
    if state.swPressed then addBaselineSample() end
  end
end
local function invBar(x, y, w, h)
  lcd.drawFilledRectangle(x, y, w, h, FORCE)
end
local function hline(x1, x2, y)
  lcd.drawLine(x1, y, x2, y, SOLID, FORCE)
end
local function vline(x, y1, y2)
  lcd.drawLine(x, y1, x, y2, SOLID, FORCE)
end
local function drawRect(x, y, w, h)
  lcd.drawRectangle(x, y, w, h, FORCE)
end
local function drawDetect()
  invBar(0, 0, W, 9)
  lcd.drawText(2, 1, "EL v2.3.1", INVERS + SMLSIZE)
  if not state.manualMode then
    lcd.drawText(2, 13, state.swDetectMsg,  SMLSIZE)
    lcd.drawText(2, 21, state.swDetectMsg2, SMLSIZE)
    hline(0, W, 31)
    lcd.drawText(2, 34, "Waiting for switch...", SMLSIZE)
    hline(0, W, 44)
    lcd.drawText(2, 47, "SCROLL=manual  ENTER=use SF default", SMLSIZE)
  else
    lcd.drawText(2, 13, "Manual switch select:", SMLSIZE)
    hline(0, W, 22)
    lcd.drawText(48, 27, SWITCH_LABELS[state.manualIdx], DBLSIZE + INVERS)
    hline(0, W, 44)
    lcd.drawText(2, 47, "SCROLL=change  ENTER=confirm", SMLSIZE)
    lcd.drawText(2, 55, "EXIT=back to auto-detect", SMLSIZE)
  end
end
local function drawDetectAlt()
  invBar(0, 0, W, 9)
  lcd.drawText(2, 1, "EL v2.3.1", INVERS + SMLSIZE)
  if not state.altManualMode then
    if state.altFoundName ~= "" then
      lcd.drawText(2, 13, "Altitude sensor found:", SMLSIZE)
      hline(0, W, 22)
      lcd.drawText(44, 27, state.altFoundName, DBLSIZE + INVERS)
      hline(0, W, 44)
      lcd.drawText(2, 47, "Verify: Model>Telemetry>Alt unit=ft", SMLSIZE)
      lcd.drawText(2, 55, "ENTER=confirm  SCROLL=choose different", SMLSIZE)
    else
      lcd.drawText(2, 13, "No altitude sensor found.", SMLSIZE)
      lcd.drawText(2, 21, "Default 'Alt' will be used.", SMLSIZE)
      hline(0, W, 31)
      lcd.drawText(2, 34, "Check Model > Telemetry sensor names.", SMLSIZE)
      lcd.drawText(2, 42, "Verify: Model>Telemetry>Alt unit=ft", SMLSIZE)
      hline(0, W, 51)
      lcd.drawText(2, 54, "ENTER=use default  SCROLL=pick manually", SMLSIZE)
    end
  else
    lcd.drawText(2, 13, "Manual sensor select:", SMLSIZE)
    hline(0, W, 22)
    lcd.drawText(44, 27, ALT_SCAN_LABELS[state.altManualIdx], DBLSIZE + INVERS)
    hline(0, W, 44)
    lcd.drawText(2, 47, "Verify: Model>Telemetry>Alt unit=ft", SMLSIZE)
    lcd.drawText(2, 55, "ENTER=confirm  EXIT=back", SMLSIZE)
  end
end
local function drawUnitPrompt()
  invBar(0, 0, W, 9)
  lcd.drawText(2, 1, "EL v2.3.1", INVERS + SMLSIZE)
  lcd.drawText(2, 13, "Altitude unit check:", SMLSIZE)
  hline(0, W, 22)
  local unitStr = state.altUnitCode >= 0
    and string.format("Sensor '%s' unit code: %d", state.altName, state.altUnitCode)
    or  string.format("Sensor '%s' unit: unknown", state.altName)
  lcd.drawText(2, 25, unitStr, SMLSIZE)
  lcd.drawText(2, 33, "Expected feet (code 10).", SMLSIZE)
  lcd.drawText(2, 41, "Looks like you might be using Meters.", SMLSIZE)
  hline(0, W, 50)
  lcd.drawText(2, 53, "ENTER=apply 3.28x  EXIT=use as-is", SMLSIZE)
end
local function drawSidebar()
  vline(SPLIT, 0, H)
  if #state.flightLog == 0 then
    lcd.drawText(SPLIT + 3, 20, "---", SMLSIZE)
    return
  end
  local y = 9
  for i, e in ipairs(state.flightLog) do
    if y > H - 8 then break end
    local fn = state.flightCount - i + 1
    lcd.drawText(SPLIT + 3, y,
      string.format("F%d %s", fn, fmtTenths(e.dur)), SMLSIZE)
    y = y + 8
    if y > H - 1 then break end
    lcd.drawText(SPLIT + 3, y,
      string.format("%.0fft %s", e.peakAlt,
        fmtScore((state.viewScreen=="A") and (e.scoreA or 0) or (e.f3k or 0))), SMLSIZE)
    y = y + 8
    if i < #state.flightLog and y < H - 1 then
      hline(SPLIT + 1, W - 1, y)
      y = y + 2
    end
  end
end
local function drawDetectViewSw()
  invBar(0, 0, W, 9)
  lcd.drawText(2, 1, "EL v2.3.1", INVERS + SMLSIZE)
  if not state.viewSwManualMode then
    lcd.drawText(2, 13, "Hold your A/B view switch,", SMLSIZE)
    lcd.drawText(2, 21, "then release it.", SMLSIZE)
    hline(0, W, 31)
    lcd.drawText(2, 34, "Waiting for switch...", SMLSIZE)
    hline(0, W, 44)
    lcd.drawText(2, 47, "SCROLL=manual  ENTER=SD default", SMLSIZE)
  else
    lcd.drawText(2, 13, "Manual view switch select:", SMLSIZE)
    hline(0, W, 22)
    lcd.drawText(48, 27, SWITCH_LABELS[state.viewSwManualIdx], DBLSIZE + INVERS)
    hline(0, W, 44)
    lcd.drawText(2, 47, "SCROLL=change  ENTER=confirm", SMLSIZE)
    lcd.drawText(2, 55, "EXIT=back to auto-detect", SMLSIZE)
  end
end
local function drawDetectStopSw()
  invBar(0, 0, W, 9)
  lcd.drawText(2, 1, "EL v2.3.1", INVERS + SMLSIZE)
  if not state.stopSwManualMode then
    lcd.drawText(2, 13, "Hold your STOP switch,", SMLSIZE)
    lcd.drawText(2, 21, "then release it.", SMLSIZE)
    hline(0, W, 31)
    lcd.drawText(2, 34, "Waiting for switch...", SMLSIZE)
    hline(0, W, 44)
    lcd.drawText(2, 47, "SCROLL=manual  ENTER=SG default", SMLSIZE)
  else
    lcd.drawText(2, 13, "Manual stop switch select:", SMLSIZE)
    hline(0, W, 22)
    lcd.drawText(48, 27, SWITCH_LABELS[state.stopSwManualIdx], DBLSIZE + INVERS)
    hline(0, W, 44)
    lcd.drawText(2, 47, "SCROLL=change  ENTER=confirm", SMLSIZE)
    lcd.drawText(2, 55, "EXIT=back to auto-detect", SMLSIZE)
  end
end
local function drawPicker()
  invBar(0, 0, W, 9)
  lcd.drawText(2, 1, "EL v2.3.1", INVERS + SMLSIZE)
  local label, val, hint
  if state.pickerStep == 1 then
    label = "Step 1 of 2:  Set window duration"
    val   = fmtWhole(state.pickerWindow)
    hint  = "ENTER=next  EXIT=re-detect sensor"
  else
    label = "Step 2 of 2:  Set max flight time"
    val   = fmtWhole(state.pickerMaxFlight)
    hint  = "ENTER=start  EXIT=step 1"
  end
  lcd.drawText(2, 11, label, SMLSIZE)
  hline(0, W, 20)
  lcd.drawText(44, 23, val, DBLSIZE)
  hline(0, W, 42)
  if state.pickerStep == 1 then
    lcd.drawText(2, 44, "", SMLSIZE)
  else
    lcd.drawText(2, 44, string.format("Min:%s  Max:%s  SCROLL=+/-5s",
      fmtWhole(PICKER_MIN), fmtWhole(PICKER_MAX)), SMLSIZE)
  end
  lcd.drawText(2, 57, hint, SMLSIZE)
end
local function drawFlying()
  local now     = getTime() / 100
  local winRem  = state.windowRunning
                  and math.max(0, state.windowDuration - (now - state.windowStart))
                  or  state.pickerWindow
  local fltElap = state.flightRunning and (now - state.flightStart) or 0
  invBar(0, 0, W, 8)
  local simTag = state.thrSimMode and " SIM" or ""
  local viewTag = "[" .. state.viewScreen .. simTag .. "]"
  lcd.drawText(2, 1, "EL v2.3.1 " .. viewTag, INVERS + SMLSIZE)
  lcd.drawText(SPLIT + 3, 1, "LOG", INVERS + SMLSIZE)
  if state.countIn then
    local elapsed   = now - state.countInStart
    local beepsLeft = math.max(0, COUNT_IN_SECS - math.floor(elapsed))
    lcd.drawText(2, 8, "Wn", SMLSIZE)
    lcd.drawText(10, 8, fmtWhole(winRem), DBLSIZE)
    hline(0, SPLIT, 24)
    lcd.drawText(2, 26, string.format("Starting in %ds...", beepsLeft), MIDSIZE)
    hline(0, W, 49)
    lcd.drawText(2, 51, "Wait for long beep...", SMLSIZE)
    drawSidebar()
    return
  end
  lcd.drawText(2,              8, "Wn", SMLSIZE)
  lcd.drawText(10,             8, fmtWhole(winRem),   DBLSIZE)
  lcd.drawText(SPLIT / 2 + 2,  8, "Fl",               SMLSIZE)
  lcd.drawText(SPLIT / 2 + 10, 8, fmtWhole(fltElap),  DBLSIZE)
  hline(0, SPLIT, 24)
  local liveSc
  if state.flightRunning and state.altFrozen then
    if state.viewScreen == "A" then
      liveSc = fltElap - state.peak3
    else
      liveSc = calcScore(fltElap, state.peak3)
    end
  end
  if state.swPressed then
    lcd.drawText(2, 25, string.format("Base:%dsmp", #state.altBaseSamples), MIDSIZE)
  elseif state.altFrozen or state.altMonitoring then
    if liveSc then
      lcd.drawText(2, 25, string.format("%.0fft  %.0f", state.peak3, liveSc), MIDSIZE)
    else
      lcd.drawText(2, 25, string.format("%.0fft", state.peak3), MIDSIZE)
    end
  else
    lcd.drawText(2, 25, string.format("%.0fft", getRelAlt()), MIDSIZE)
  end
  local rndVal, showRnd
  if state.viewScreen == "A" then
    if liveSc then
      rndVal = state.totalA + liveSc
    else
      rndVal = state.totalA
    end
    showRnd = state.windowReady
  else
    local n = state.flightCount + (liveSc and 1 or 0)
    if n > 0 then
      rndVal = (state.totalF3K + (liveSc or 0)) / n
    elseif liveSc then
      rndVal = liveSc
    else
      rndVal = 0
    end
    showRnd = state.windowReady
  end
  if showRnd then
    lcd.drawText(2, 37, string.format("Rnd:%.0f", rndVal), MIDSIZE)
  end
  hline(0, W, 49)
  local hint
  if not state.windowReady and not state.countIn then
    hint = "SW/ENT=start win  EXIT=menu"
  elseif state.flightRunning then
    local stopLbl = state.stopSwLabel or "STOP"
    hint = "SW=start  " .. stopLbl .. "=stop  ENT=A/B"
  else
    hint = "SW=start  ENT=A/B  EXIT=end"
  end
  lcd.drawText(2, 51, hint, SMLSIZE)
  drawSidebar()
end
local function drawResults()
  local VISIBLE   = 2
  local total     = #state.flightLog
  local maxScroll = math.max(0, total - VISIBLE)
  local offset    = math.max(0, math.min(state.resultsScroll, maxScroll))
  state.resultsScroll = offset
  invBar(0, 0, W, 9)
  lcd.drawText(2, 1, "ROUND COMPLETE", INVERS + SMLSIZE)
  local isA    = state.viewScreen == "A"
  local rndScr = isA and state.totalA
                 or (state.flightCount > 0 and state.totalF3K / state.flightCount or 0)
  local avgB  = state.flightCount > 0 and state.totalF3K / state.flightCount or 0
  local rndTag = isA
                 and string.format("B:(%s)", fmtScore(avgB))
                 or  string.format("A:(%s)", fmtScore(state.totalA))
  drawRect(1, 11, W - 2, 20)
  lcd.drawText(4, 11, string.format("Score: %s", fmtScore(rndScr)), MIDSIZE)
  lcd.drawText(W - 50, 22, rndTag, SMLSIZE)
  lcd.drawText(2, 33, string.format("Win:%s  Max:%s  Flts:%d",
    fmtWhole(state.windowDuration),
    fmtWhole(state.pickerMaxFlight),
    state.flightCount), SMLSIZE)
  hline(0, W, 40)
  local y = 42
  for i = 1 + offset, math.min(total, offset + VISIBLE) do
    local e  = state.flightLog[i]
    local fn = state.flightCount - i + 1
    lcd.drawText(2, y, string.format("F%d %s alt:%.0fft Score:%s",
      fn, fmtTenths(e.dur), e.peakAlt,
      fmtScore(isA and (e.scoreA or 0) or e.f3k)), SMLSIZE)
    y = y + 7
  end
  hline(0, W, 56)
  local hint = "ENTER=next  EXIT=setup"
  if offset > 0 then hint = "^  " .. hint end
  if offset < maxScroll then hint = hint .. "  v" end
  lcd.drawText(2, 57, hint, SMLSIZE)
end
local function init()
  state.altFoundName = scanAltSensors()
  for i = 1, #SWITCH_LIST do
    local info = getFieldInfo(SWITCH_LIST[i])
    if info then
      state.swIds[i]      = info.id
      state.swLastVals[i] = getValue(info.id) or 0
    else
      state.swIds[i]      = -1
      state.swLastVals[i] = 0
    end
  end
end
local function background()
  updateTimers()
end
local function run(event)
  updateTimers()
  lcd.clear()
  if state.screen == "DETECT" and state.swDetected then
    state.screen     = "DETECT_ALT"
    state.altFoundName = scanAltSensors()
    state.altManualMode = false
    state.altManualIdx  = 1
  end
  if state.screen == "DETECT_ALT" and state.altDetected then
    if state.altUnitPrompt then
      state.screen = "UNIT_PROMPT"
    else
      state.screen = "DETECT_VIEW_SW"
    end
  end
  if state.screen == "UNIT_PROMPT" and state.altUnitChecked then
    state.screen = "DETECT_VIEW_SW"
  end
  if state.screen == "DETECT_VIEW_SW" and state.viewSwDetected then
    state.screen = "DETECT_STOP_SW"
  end
  if state.screen == "DETECT_VIEW_SW" then
    updateDetectView()
  end
  if state.screen == "DETECT_STOP_SW" and state.stopSwDetected then
    state.screen = "PICKER"
  end
  if state.screen == "DETECT" then
    drawDetect()
  elseif state.screen == "DETECT_ALT" then
    drawDetectAlt()
  elseif state.screen == "UNIT_PROMPT" then
    drawUnitPrompt()
  elseif state.screen == "DETECT_VIEW_SW" then
    drawDetectViewSw()
  elseif state.screen == "DETECT_STOP_SW" then
    drawDetectStopSw()
  elseif state.screen == "PICKER" then
    drawPicker()
  elseif state.screen == "FLYING" then
    drawFlying()
  elseif state.screen == "RESULTS" then
    drawResults()
  end
  if state.screen == "DETECT" then
    if not state.manualMode then
      if event == EVT_UP or event == EVT_DN then
        state.manualMode = true
        state.manualIdx  = 1
      elseif event == EVT_ENTER_BRK then
        confirmSwitch(DEFAULT_SW_IDX)
      end
    else
      if event == EVT_UP then
        state.manualIdx = math.max(1, state.manualIdx - 1)
      elseif event == EVT_DN then
        state.manualIdx = math.min(#SWITCH_LIST, state.manualIdx + 1)
      elseif event == EVT_ENTER_BRK then
        confirmSwitch(state.manualIdx)
      elseif event == EVT_EXIT_BRK then
        state.manualMode = false
      end
    end
  elseif state.screen == "DETECT_ALT" then
    if not state.altManualMode then
      if event == EVT_UP or event == EVT_DN then
        state.altManualMode = true
        state.altManualIdx  = 1
      elseif event == EVT_ENTER_BRK then
        local name = state.altFoundName ~= "" and state.altFoundName or DEFAULT_ALT
        confirmAlt(name)
      elseif event == EVT_EXIT_BRK then
        state.screen       = "DETECT"
        state.swDetected   = false
        state.manualMode   = false
        state.swDetectMsg  = "Hold your launch switch,"
        state.swDetectMsg2 = "then release it."
        for i = 1, #SWITCH_LIST do
          if state.swIds[i] and state.swIds[i] >= 0 then
            state.swLastVals[i] = getValue(state.swIds[i]) or 0
          end
        end
      end
    else
      if event == EVT_UP then
        state.altManualIdx = math.max(1, state.altManualIdx - 1)
      elseif event == EVT_DN then
        state.altManualIdx = math.min(#ALT_SCAN_LIST, state.altManualIdx + 1)
      elseif event == EVT_ENTER_BRK then
        confirmAlt(ALT_SCAN_LIST[state.altManualIdx])
      elseif event == EVT_EXIT_BRK then
        state.altManualMode = false
      end
    end
  elseif state.screen == "DETECT_STOP_SW" then
    if not state.stopSwManualMode then
      if event == EVT_UP or event == EVT_DN then
        state.stopSwManualMode = true
        state.stopSwManualIdx  = 1
      elseif event == EVT_ENTER_BRK then
        confirmStopSwitch(DEFAULT_STOP_SW_IDX)
      elseif event == EVT_EXIT_BRK then
        -- Back to view switch detect
        state.screen         = "DETECT_VIEW_SW"
        state.viewSwDetected = false
        state.viewSwManualMode = false
      end
    else
      if event == EVT_UP then
        state.stopSwManualIdx = math.max(1, state.stopSwManualIdx - 1)
      elseif event == EVT_DN then
        state.stopSwManualIdx = math.min(#SWITCH_LIST, state.stopSwManualIdx + 1)
      elseif event == EVT_ENTER_BRK then
        confirmStopSwitch(state.stopSwManualIdx)
      elseif event == EVT_EXIT_BRK then
        state.stopSwManualMode = false
      end
    end
  elseif state.screen == "PICKER" then
    if event == EVT_UP or event == EVT_UP_REPT then
      if state.pickerStep == 1 then
        state.pickerWindow    = math.min(PICKER_MAX, state.pickerWindow + PICKER_STEP)
      else
        state.pickerMaxFlight = math.min(PICKER_MAX, state.pickerMaxFlight + PICKER_STEP)
      end
    elseif event == EVT_DN or event == EVT_DN_REPT then
      if state.pickerStep == 1 then
        state.pickerWindow    = math.max(PICKER_MIN, state.pickerWindow - PICKER_STEP)
      else
        state.pickerMaxFlight = math.max(PICKER_MIN, state.pickerMaxFlight - PICKER_STEP)
      end
    elseif event == EVT_ENTER_BRK then
      if state.pickerStep == 1 then
        state.pickerMaxFlight = math.min(state.pickerWindow, PICKER_DEF)
        state.pickerStep = 2
      else
        startTask()
      end
    elseif event == EVT_EXIT_BRK then
      if state.pickerStep == 2 then
        state.pickerStep = 1
      else
        state.screen           = "DETECT_STOP_SW"
        state.stopSwDetected   = false
        state.stopSwManualMode = false
      end
    end
  elseif state.screen == "UNIT_PROMPT" then
    if event == EVT_ENTER_BRK then
      state.altScaleFactor = ALT_SCALE_METERS
      state.altUnitChecked = true
      beepShort()
    elseif event == EVT_EXIT_BRK then
      state.altScaleFactor = 1.0
      state.altUnitChecked = true
      beepShort()
    end
  elseif state.screen == "DETECT_VIEW_SW" then
    if not state.viewSwManualMode then
      if event == EVT_UP or event == EVT_DN then
        state.viewSwManualMode = true
        state.viewSwManualIdx  = 1
      elseif event == EVT_ENTER_BRK then
        confirmViewSwitch(DEFAULT_VIEW_SW_IDX)
      elseif event == EVT_EXIT_BRK then
        if state.altUnitPrompt then
          state.screen         = "UNIT_PROMPT"
          state.altUnitChecked = false
        else
          state.screen        = "DETECT_ALT"
          state.altDetected   = false
          state.altManualMode = false
          state.altFoundName  = scanAltSensors()
        end
      end
    else
      if event == EVT_UP then
        state.viewSwManualIdx = math.max(1, state.viewSwManualIdx - 1)
      elseif event == EVT_DN then
        state.viewSwManualIdx = math.min(#SWITCH_LIST, state.viewSwManualIdx + 1)
      elseif event == EVT_ENTER_BRK then
        confirmViewSwitch(state.viewSwManualIdx)
      elseif event == EVT_EXIT_BRK then
        state.viewSwManualMode = false
      end
    end
  elseif state.screen == "FLYING" then
    if event == EVT_ENTER_BRK then
      if not state.windowReady and not state.countIn then
        openWindow()
        state.enterLastTime = 0
      else
        local now = getTime()
        if now - state.enterLastTime <= 50 then   -- 50 cs = 500 ms double-click window
          state.viewScreen    = (state.viewScreen == "A") and "B" or "A"
          beepShort()
          state.enterLastTime = 0                 -- reset so triple-click won't re-fire
        else
          state.enterLastTime = now               -- first click: arm the double-click window
        end
      end
    elseif event == EVT_EXIT_BRK then
      state.exitRequested = true
    end
  elseif state.screen == "RESULTS" then
    local maxScroll = math.max(0, #state.flightLog - 2)
    if event == EVT_UP then
      state.resultsScroll = math.max(0, state.resultsScroll - 1)
    elseif event == EVT_DN then
      state.resultsScroll = math.min(maxScroll, state.resultsScroll + 1)
    elseif event == EVT_ENTER_BRK then
      nextRound()
    elseif event == EVT_EXIT_BRK then
      state.screen     = "PICKER"
      state.pickerStep = 1
    end
  end
end
return { init=init, run=run, background=background }
