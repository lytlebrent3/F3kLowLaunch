-- ============================================================
--  LOW LAUNCH SCORER  v2.3
--  Platform : FrSky Twin X-Lite S | Firmware: ETHOS 1.6.1
--
--  Coded by Claude Sonnet 4.6 as guided by Brent Lytle - April 2026
--
--  Install to: /scripts/LLScore/main.lua
--  NOTE: If widget does not appear in ETHOS picker after install,
--        delete the entire folder and recreate it fresh.
--
--  CHANGELOG:
--    v2.3 (April 2026)
--           A/B dual-score toggle now requires double-click (< 500 ms)
--           to prevent accidental mode changes during flight
--    v2.2 (April 2026)
--           Dual scoring screens A/B, toggled with ENTER key
--           Screen A: T-H per flight, sum across round
--           Screen B: nonlinear formula, average across round
--           T_max fixed to max flight time (not window duration)
--           Throttle stick selectable as simulated altimeter
--           Window extended to 30 minutes, max flight caps at 3:00
--           Round results show B score primary, A score in parens
--           Launch switch opens window and controls all flight start/stop
--    v2.0 (April 2026) - Official release
--           Nonlinear scoring, best-of-round, switch opens window
--           Race-dash chip display, state badge, sidebar log
--    v1.3 - F3K normalized score, 3rd-highest peak, count-in beeps
--    v1.2 - Altitude unit detection, ETHOS unit codes confirmed
--    v1.1 - Switch auto-detect, averaged baseline, next-round flow
--    v1.0 - Initial release
-- ============================================================
--
--  LOW LAUNCH RULES:
--
--  On startup: hold launch switch then release to auto-detect it.
--  Manual fallback: scroll to select switch, ENTER to confirm.
--
--  Setup: pilot selects window duration and max flight time
--         (default 3:00, 5s increments, 0:30 to 10:00).
--
--  Each flight:
--    1. Hold launch switch -> averages altitude baseline over hold
--       period (up to 1 second of samples).
--    2. Release switch -> starts flight timer + 5s peak altitude window.
--    3. During 5s window: highest relative altitude tracked.
--       After 5s: peak altitude locked in, spoken aloud, beep confirms.
--    4. Flight ends: ENTER, switch press, or max flight time reached.
--
--  Score per flight: (flight_time_seconds - peak_altitude_feet) / 2
--  Negative scores valid. Total = sum of all flight scores.
--  Results: ENTER = next round (reuse times), EXIT = new setup.
--
--  Audio callouts: 30s, 10s, 5, 4, 3, 2, 1 remaining before max flight time.
--  All audio via system.playNumber() - no audio files required.
--
--  CHANGELOG:
--    v2.0 (April 2026) - Official release
--           New nonlinear scoring formula (replaces F3K normalized score)
--             S_t = (T/T_max)^0.425 * 1000
--             H<=100ft bonus: + (100-H)^1.6 * 0.113
--             H>100ft penalty: - (H-100)^2.3 * 0.09  clamped 0..1100
--           Best-of-round scoring (highest single flight kept)
--           Launch switch first press opens window (ETHOS bug fixed)
--           Flight qualification: >=10s AND >=7ft only
--           Race-dash flying screen: coloured chips, state badge, sidebar
--           Throttle stick selectable as simulated altimeter (debug)
--    v1.3 - F3K normalized score, 3rd-highest peak method, count-in beeps
--    v1.2 - Altitude unit detection; ETHOS: 12=feet, 10=metres confirmed
--    v1.1 - Switch auto-detect, averaged baseline, next-round flow
--    v1.0 - Initial release
-- ============================================================

-- ============================================================
--  CONFIRMED EVENT VALUES FOR THIS TX
-- ============================================================
local EVT_SCROLL_CW  = 4100
local EVT_SCROLL_CCW = 4099
local EVT_ENTER      = 97
local EVT_ENTER_REL  = 33
local EVT_EXIT       = 99
local EVT_EXIT_REL   = 35

-- ============================================================
--  CONSTANTS
-- ============================================================
local PICKER_STEP        = 5
local LL_DEFAULT         = 180    -- 3:00
local LL_MIN             = 30
local LL_MAX             = 1800
-- v2.0 scoring constants
local SCORE_TIME_EXP     = 0.425 -- exponent for concave time score curve
local SCORE_MAX          = 1100  -- hard ceiling
local SCORE_MIN          = 0     -- hard floor
local BONUS_THRESHOLD    = 100   -- ft: below this earns a bonus
local BONUS_EXP          = 1.6   -- exponent for bonus curve
local BONUS_SCALE        = 0.113 -- multiplier for bonus
local PENALTY_EXP        = 2.3   -- exponent for penalty curve
local PENALTY_SCALE      = 0.09  -- multiplier for penalty
local COUNT_IN_SECS      = 5      -- total count-in duration before window opens
local ALT_WINDOW         = 5      -- seconds to monitor peak altitude
local BASELINE_MAX_SAMP  = 10     -- number of samples to average for baseline
local SW_PRESSED         =  100   -- ETHOS switch value when pressed
local SW_RELEASED        = -100   -- ETHOS switch value when released
local SIM_ALT_MAX        = 200    -- feet: throttle full-up maps to this altitude

-- Switches to scan during auto-detect (ETHOS source names)
-- Hardware switches: SA-SH (top switches)
-- SI, SJ: rear momentary fingertip buttons (confirmed on X18/X20 series)
-- SK-SP: logical/custom switches defined in ETHOS hardware menu (scanned for safety)
local SWITCH_LIST   = {"SA","SB","SC","SD","SE","SF","SG","SH",
                       "SI","SJ","SK","SL","SM","SN","SO","SP"}
local DEFAULT_SW    = "SF"   -- fallback if ENTER is pressed on detect screen

-- Altitude sensors to scan during auto-detect
local ALT_SCAN_LIST  = {"Altitude","Alt","GAlt","altitude","alt","Throttle"}
local DEFAULT_ALT    = "Altitude"  -- ETHOS default sensor name
-- Confirmed on ETHOS / Twin X-Lite S:
--   unit() = 12 -> feet
--   unit() = 10 -> metres  (NOTE: opposite to OpenTX where 10 = feet)
local ALT_UNIT_FEET  = 12    -- confirmed: feet on ETHOS
local ALT_UNIT_M_ETH = 10    -- confirmed: metres on ETHOS (for reference only)
local ALT_SCALE_M    = 3.28  -- multiply metres reading to get feet

-- ============================================================
--  AUDIO HELPERS
-- ============================================================
local function beepShort()  system.playTone(1760, 100, 0) end
local function beepLong()   system.playTone(1320, 500, 0) end
local function beepTriple()
  system.playTone(1760, 80, 0)
  system.playTone(1760, 80, 0)
  system.playTone(1760, 80, 0)
end

-- ============================================================
--  FORMATTING
-- ============================================================
local function fmtTimeWhole(secs)
  secs = math.max(0, math.floor(secs or 0))
  return string.format("%d:%02d", math.floor(secs/60), secs%60)
end

local function fmtTimeTenths(secs)
  secs = math.max(0, secs or 0)
  local w = math.floor(secs)
  local t = math.floor((secs - w) * 10)
  return string.format("%d:%02d.%d", math.floor(w/60), w%60, t)
end

local function fmtScore(val)
  return string.format("%.1f", val or 0)
end

-- ============================================================
--  SCORING
-- ============================================================
-- Legacy LL score — kept for reference display in parentheses

-- v2.0 primary score
local function calcScore(widget, dur, peak)
  local tmax = widget.maxFlightTime
  if tmax <= 0 then return 0 end
  local ratio = math.max(0, math.min(1, dur / tmax))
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

-- ============================================================
--  ALTITUDE HELPERS
-- ============================================================
local function getRawAlt(widget)
  if widget.srcAlt then
    local v = widget.srcAlt:value()
    if v ~= nil then
      if widget.thrSimMode then
        -- Throttle: -1024 (full down) = 0ft, +1024 (full up) = SIM_ALT_MAX ft
        return math.max(0, (v + 1024) / 2048 * SIM_ALT_MAX)
      else
        return v * widget.altScaleFactor
      end
    end
  end
  return nil
end

local function getRelAlt(widget)
  local r = getRawAlt(widget)
  if r == nil then return 0 end
  return r - widget.altBaseline
end

-- ============================================================
--  BASELINE AVERAGING
-- ============================================================
local function startBaselineCapture(widget)
  widget.altBaseSamples     = {}
  widget.altBaseSampleStart = os.clock()
end

local function addBaselineSample(widget)
  if #widget.altBaseSamples < BASELINE_MAX_SAMP then
    local raw = getRawAlt(widget)
    if raw then
      widget.altBaseSamples[#widget.altBaseSamples + 1] = raw
    end
  end
end

local function commitBaseline(widget)
  local n = #widget.altBaseSamples
  if n == 0 then
    widget.altBaseline = getRawAlt(widget) or 0
  else
    local sum = 0
    for i = 1, n do sum = sum + widget.altBaseSamples[i] end
    widget.altBaseline = sum / n
  end
  widget.altBaseSamples = {}
end

-- ============================================================
--  SWITCH DETECTION
-- ============================================================
local function confirmSwitch(widget, name)
  widget.swName        = name
  widget.srcLaunchSw   = system.getSource(name)
  widget.swDetected    = true
  widget.lastSwVal     = 0
  if widget.srcLaunchSw then
    local v = widget.srcLaunchSw:value()
    if v ~= nil then widget.lastSwVal = v end
  end
  beepTriple()
end

local function updateDetect(widget)
  if widget.swDetected or widget.manualMode then return end
  for i = 1, #SWITCH_LIST do
    local src = widget.swSources[i]
    if src then
      local v = src:value()
      if v ~= nil then
        local wasHigh = (widget.swLastVals[i] or 0) >= SW_PRESSED - 50
        local isHigh  = v >= SW_PRESSED - 50
        if wasHigh and not isHigh then
          confirmSwitch(widget, SWITCH_LIST[i])
          return
        end
        widget.swLastVals[i] = v
      end
    end
  end
end

-- ============================================================
--  ALT SENSOR DETECTION
-- ============================================================
local function scanAltSensors()
  for i = 1, #ALT_SCAN_LIST do
    local src = system.getSource(ALT_SCAN_LIST[i])
    if src then return ALT_SCAN_LIST[i] end
  end
  return ""
end

local function confirmAlt(widget, name)
  local src = system.getSource(name)
  widget.altName    = name
  widget.srcAlt     = src
  -- Throttle stick selected as simulated altimeter
  if name == "Throttle" then
    widget.thrSimMode     = true
    widget.altScaleFactor = 1.0
    widget.altUnitChecked = true  -- skip unit prompt
    widget.altDetected    = true
    beepShort()
    return
  end
  widget.thrSimMode  = false
  widget.altUnitCode = src and src:unit() or -1
  -- If unit is not the confirmed feet code, show prompt
  if widget.altUnitCode ~= ALT_UNIT_FEET then
    widget.altUnitPrompt  = true
    widget.altScaleFactor = 1.0
  else
    widget.altScaleFactor = 1.0
    widget.altUnitChecked = true
  end
  widget.altDetected = true
  beepShort()
end

-- ============================================================
--  SCREENS:  PICKER -> FLYING -> RESULTS
-- ============================================================

local function startPicker(widget)
  -- Go back to picker to change times (does not reset times)
  widget.pickerStep = 1
  widget.screen     = "PICKER"
end

local function resetSession(widget)
  local sw = 0
  if widget.srcLaunchSw then
    local v = widget.srcLaunchSw:value()
    if v ~= nil then sw = v end
  end
  widget.windowStart     = 0
  widget.windowRunning   = false
  widget.windowReady     = false
  widget.windowDone      = false
  widget.countIn         = false
  widget.countInStart    = 0
  widget.countInBeep3    = false
  widget.countInBeep2    = false
  widget.countInBeep1    = false
  widget.flightRunning   = false
  widget.flightStart     = 0
  widget.flightCount     = 0
  widget.flightLog       = {}
  widget.totalScore      = 0
  widget.totalF3K        = 0
  widget.totalA          = 0
  widget.lastSwVal       = sw
  widget.swPressed       = false
  widget.exitRequested   = false
  widget.altBaseline     = 0
  widget.altBaseSamples  = {}
  widget.peak1           = 0
  widget.peak2           = 0
  widget.peak3           = 0
  widget.altMonitoring   = false
  widget.altMonitorStart = 0
  widget.altFrozen       = false
  widget.alarm60fired    = false
  widget.alarm30fired    = false
  widget.fltCallout30    = false
  widget.fltCallout10    = false
  widget.fltCallout5     = false
  widget.fltCallout4     = false
  widget.fltCallout3     = false
  widget.fltCallout2     = false
  widget.fltCallout1     = false
  widget.countdownStart  = os.clock()
  widget.countdownDone   = true   -- no countdown in v1.1, window starts on ENTER
  widget.cdBeep3         = false
  widget.cdBeep2         = false
  widget.cdBeep1         = false
  widget.enterLastTime   = 0
end

local function startTask(widget)
  resetSession(widget)
  widget.windowDuration = widget.pickerWindow
  widget.maxFlightTime  = widget.pickerMaxFlight
  widget.screen         = "FLYING"
  beepShort()
end

local function nextRound(widget)
  -- Reuse pickerWindow and pickerMaxFlight, reset everything else
  resetSession(widget)
  widget.windowDuration = widget.pickerWindow
  widget.maxFlightTime  = widget.pickerMaxFlight
  widget.screen         = "FLYING"
  beepShort()
end

local function openWindow(widget)
  -- 5s count-in: beeps at t=2,3,4s ("3,2,1") then long beep opens window at t=5
  if widget.srcLaunchSw then
    local v = widget.srcLaunchSw:value()
    if v ~= nil then widget.lastSwVal = v end
  end
  widget.countIn      = true
  widget.countInStart = os.clock()
  widget.countInBeep3 = false
  widget.countInBeep2 = false
  widget.countInBeep1 = false
end

local function startFlight(widget)
  if widget.flightRunning or not widget.windowReady then return end
  widget.flightStart    = os.clock()
  widget.flightRunning  = true
  widget.peak1          = 0
  widget.peak2          = 0
  widget.peak3          = 0
  widget.altFrozen      = false
  widget.fltCallout30   = false
  widget.fltCallout10   = false
  widget.fltCallout5    = false
  widget.fltCallout4    = false
  widget.fltCallout3    = false
  widget.fltCallout2    = false
  widget.fltCallout1    = false
  beepShort()
end

local function recordFlight(widget, dur, peak)
  local llScore = (dur - peak) / 2
  local score   = calcScore(widget, dur, peak)
  local scoreA  = dur - peak
  widget.flightCount = widget.flightCount + 1
  table.insert(widget.flightLog, 1, {
    dur     = dur,
    peakAlt = peak,
    score   = llScore,
    f3k     = score,
    scoreA  = scoreA,
  })
  widget.totalScore = math.max(widget.totalScore, llScore)
  widget.totalF3K   = widget.totalF3K + score
  widget.totalA     = widget.totalA   + scoreA
  beepLong()
end

local function stopFlight(widget, capDur)
  if not widget.flightRunning then return end
  local dur            = os.clock() - widget.flightStart
  if capDur and capDur < dur then dur = capDur end
  widget.flightRunning = false
  local peak = widget.altFrozen and widget.peak3
               or math.max(0, getRelAlt(widget))
  -- Flight qualifies if >=10s AND >=7ft
  if dur >= 10 and peak >= 7 then
    recordFlight(widget, dur, peak)
  end
end

local function endTask(widget)
  if widget.flightRunning then
    local capDur = (widget.windowStart + widget.windowDuration) - widget.flightStart
    stopFlight(widget, math.max(0, capDur))
  end
  widget.windowRunning = false
  widget.windowDone    = true
  widget.screen        = "RESULTS"
  beepTriple()
end

-- ============================================================
--  TIMER LOGIC (called every wakeup)
-- ============================================================
local function updateTimers(widget)
  -- Run switch detection if not yet on FLYING/RESULTS/PICKER
  if widget.screen == "DETECT" then
    updateDetect(widget)
    return
  end

  if widget.exitRequested then
    widget.exitRequested = false
    if widget.screen == "FLYING" then endTask(widget) end
    return
  end

  if widget.screen ~= "FLYING" then return end

  local now = os.clock()

  -- Count-in: beeps at t=2,3,4 then long beep opens window at t=5
  if widget.countIn then
    local elapsed = now - widget.countInStart
    if not widget.countInBeep3 and elapsed >= 2 then
      widget.countInBeep3 = true ; beepShort()  -- "3"
    end
    if not widget.countInBeep2 and elapsed >= 3 then
      widget.countInBeep2 = true ; beepShort()  -- "2"
    end
    if not widget.countInBeep1 and elapsed >= 4 then
      widget.countInBeep1 = true ; beepShort()  -- "1"
    end
    if elapsed >= COUNT_IN_SECS then
      widget.countIn        = false
      widget.windowStart    = now
      widget.windowRunning  = true
      widget.windowReady    = true
      beepLong()
    end
    return
  end

  if not widget.windowReady then
    -- Still check switch so first press can open the window
    if widget.srcLaunchSw then
      local val = widget.srcLaunchSw:value()
      if val ~= nil and val ~= widget.lastSwVal then
        local wasPressed = widget.swPressed
        widget.swPressed = (val >= SW_PRESSED - 50)
        widget.lastSwVal = val
        if widget.swPressed and not wasPressed and not widget.countIn then
          openWindow(widget)
        end
      end
    end
    return
  end

  -- Window countdown alarms
  if widget.windowRunning then
    local remaining = widget.windowDuration - (now - widget.windowStart)
    if remaining <= 0 then endTask(widget) return end
    if remaining <= 60 and not widget.alarm60fired then
      widget.alarm60fired = true
      system.playNumber(60, 0) ; beepLong()
    end
    if remaining <= 30 and not widget.alarm30fired then
      widget.alarm30fired = true
      system.playNumber(30, 0) ; beepShort() ; beepShort()
    end
  end

  -- Auto-stop at max flight time
  if widget.flightRunning then
    local fltElap = now - widget.flightStart
    if fltElap >= widget.maxFlightTime then
      stopFlight(widget)
      return
    end

    -- Verbal countdown to max flight time
    local fltRem = widget.maxFlightTime - fltElap
    if not widget.fltCallout30 and fltRem <= 30 and fltRem > 29 then
      widget.fltCallout30 = true ; system.playNumber(30, 0)
    end
    if not widget.fltCallout10 and fltRem <= 10 and fltRem > 9 then
      widget.fltCallout10 = true ; system.playNumber(10, 0)
    end
    if not widget.fltCallout5 and fltRem <= 5 and fltRem > 4 then
      widget.fltCallout5 = true ; system.playNumber(5, 0)
    end
    if not widget.fltCallout4 and fltRem <= 4 and fltRem > 3 then
      widget.fltCallout4 = true ; system.playNumber(4, 0)
    end
    if not widget.fltCallout3 and fltRem <= 3 and fltRem > 2 then
      widget.fltCallout3 = true ; system.playNumber(3, 0)
    end
    if not widget.fltCallout2 and fltRem <= 2 and fltRem > 1 then
      widget.fltCallout2 = true ; system.playNumber(2, 0)
    end
    if not widget.fltCallout1 and fltRem <= 1 and fltRem > 0 then
      widget.fltCallout1 = true ; system.playNumber(1, 0)
    end
  end

  -- Peak altitude monitoring
  if widget.altMonitoring and not widget.altFrozen then
    local elapsed = now - widget.altMonitorStart
    if elapsed <= ALT_WINDOW then
      local rel = getRelAlt(widget)
      if rel > widget.peak1 then
        widget.peak3 = widget.peak2 ; widget.peak2 = widget.peak1 ; widget.peak1 = rel
      elseif rel > widget.peak2 then
        widget.peak3 = widget.peak2 ; widget.peak2 = rel
      elseif rel > widget.peak3 then
        widget.peak3 = rel
      end
    else
      widget.altFrozen     = true
      widget.altMonitoring = false
      -- Announce 3rd highest peak
      system.playNumber(math.floor(widget.peak3 + 0.5), 0)
      beepShort()
    end
  end

  -- Launch switch handling with averaged baseline
  if widget.srcLaunchSw then
    local val = widget.srcLaunchSw:value()
    if val ~= nil and val ~= widget.lastSwVal then
      local wasPressed = widget.swPressed
      widget.swPressed  = (val >= SW_PRESSED - 50)
      widget.lastSwVal  = val

      if widget.swPressed and not wasPressed then
        -- Window is running: stop any flight and begin baseline
        stopFlight(widget)
        startBaselineCapture(widget)
        widget.peak1          = 0
        widget.peak2          = 0
        widget.peak3          = 0
        widget.altMonitoring  = false
        widget.altFrozen      = false

      elseif not widget.swPressed and wasPressed then
        -- Switch released: commit averaged baseline, start flight
        commitBaseline(widget)
        if widget.windowReady then
          startFlight(widget)
          widget.altMonitorStart = now
          widget.altMonitoring   = true
          widget.altFrozen       = false
          widget.peak3  = 0
        end
      end
    else
      -- Switch held: keep collecting baseline samples
      if widget.swPressed then addBaselineSample(widget) end
    end
  end
end

-- ============================================================
--  DRAW HELPERS
-- ============================================================
local function hdr(title)
  local w,_ = lcd.getWindowSize()
  lcd.color(lcd.RGB(30,30,100))
  lcd.drawFilledRectangle(0,0,w,26)
  lcd.font(FONT_XL) ; lcd.color(lcd.RGB(255,220,0))
  lcd.drawText(4,2,title)
end

local function scoreBox(y, txt)
  local w,_ = lcd.getWindowSize()
  lcd.color(lcd.RGB(40,40,20))
  lcd.drawFilledRectangle(4,y,w-8,32)
  lcd.font(FONT_XL) ; lcd.color(lcd.RGB(255,220,0))
  local tw,_ = lcd.getTextSize(txt)
  lcd.drawText(w/2-tw/2, y+4, txt)
  return y+36
end

-- ============================================================
--  DRAW: DETECT  (switch auto-detection)
-- ============================================================
local function drawDetect(widget)
  local w,h = lcd.getWindowSize()
  hdr("LOW LAUNCH v2.3 - Switch")

  if not widget.manualMode then
    lcd.font(FONT_L) ; lcd.color(lcd.RGB(180,180,180))
    lcd.drawText(4, 34, widget.swDetectMsg)
    lcd.drawText(4, 58, widget.swDetectMsg2)
    lcd.font(FONT_L) ; lcd.color(lcd.RGB(120,120,120))
    lcd.drawText(4, h-40, "Waiting for switch...")
    lcd.drawText(4, h-18, "SCROLL=manual   ENTER=use "..DEFAULT_SW.." default")
  else
    lcd.font(FONT_L) ; lcd.color(lcd.RGB(180,180,180))
    lcd.drawText(4, 34, "Manual switch select:")
    lcd.font(FONT_XXL) ; lcd.color(lcd.RGB(80,200,255))
    local sw = SWITCH_LIST[widget.manualIdx]
    local tw,_ = lcd.getTextSize(sw)
    lcd.drawText(w/2-tw/2, 58, sw)
    lcd.font(FONT_L) ; lcd.color(lcd.RGB(120,120,120))
    lcd.drawText(4, h-40, "SCROLL=change   ENTER=confirm")
    lcd.drawText(4, h-18, "EXIT=back to auto-detect")
  end
end

-- ============================================================
--  DRAW: DETECT ALT
-- ============================================================
local function drawDetectAlt(widget)
  local w,h = lcd.getWindowSize()
  hdr("LOW LAUNCH v2.3 - Altimeter")

  lcd.font(FONT_L)
  if not widget.altManualMode then
    if widget.altFoundName ~= "" then
      lcd.color(lcd.RGB(180,180,180))
      lcd.drawText(4, 34, "Altitude sensor found:")
      lcd.font(FONT_XXL) ; lcd.color(lcd.RGB(80,200,255))
      local tw,_ = lcd.getTextSize(widget.altFoundName)
      lcd.drawText(w/2-tw/2, 60, widget.altFoundName)
      lcd.font(FONT_L) ; lcd.color(lcd.RGB(255,200,0))
      lcd.drawText(4, h-40, "Verify radio settings are set to Feet")
      lcd.color(lcd.RGB(120,120,120))
      lcd.drawText(4, h-18, "ENTER=confirm   SCROLL=choose different")
    else
      lcd.color(lcd.RGB(220,100,60))
      lcd.drawText(4, 34, "No altitude sensor found.")
      lcd.color(lcd.RGB(180,180,180))
      lcd.drawText(4, 56, "Default '"..DEFAULT_ALT.."' will be used.")
      lcd.drawText(4, 78, "Check Model > Telemetry sensor names.")
      lcd.color(lcd.RGB(255,200,0))
      lcd.drawText(4, h-40, "Verify radio settings are set to Feet")
      lcd.color(lcd.RGB(120,120,120))
      lcd.drawText(4, h-18, "ENTER=use default   SCROLL=pick manually")
    end
  else
    lcd.color(lcd.RGB(180,180,180))
    lcd.drawText(4, 34, "Manual sensor select:")
    lcd.font(FONT_XXL) ; lcd.color(lcd.RGB(80,200,255))
    local nm = ALT_SCAN_LIST[widget.altManualIdx]
    local tw,_ = lcd.getTextSize(nm)
    lcd.drawText(w/2-tw/2, 60, nm)
    lcd.font(FONT_L) ; lcd.color(lcd.RGB(255,200,0))
    lcd.drawText(4, h-40, "Verify radio settings are set to Feet")
    lcd.color(lcd.RGB(120,120,120))
    lcd.drawText(4, h-18, "SCROLL=change   ENTER=confirm   EXIT=back")
  end
end

-- ============================================================
--  DRAW: UNIT PROMPT
-- ============================================================
local function drawUnitPrompt(widget)
  local w,h = lcd.getWindowSize()
  hdr("LOW LAUNCH v2.3 - Alt Units")

  lcd.font(FONT_L) ; lcd.color(lcd.RGB(180,180,180))
  lcd.drawText(4, 34, "Altitude unit check:")

  local ustr = widget.altUnitCode >= 0
    and string.format("Sensor '%s' unit code: %d", widget.altName, widget.altUnitCode)
    or  string.format("Sensor '%s' unit: unknown", widget.altName)
  lcd.color(lcd.RGB(150,150,150))
  lcd.drawText(4, 56, ustr)

  lcd.color(lcd.RGB(255,200,0))
  lcd.drawText(4, 78, "Expected feet (code 12), metres = code 10.")
  lcd.color(lcd.RGB(220,180,80))
  lcd.drawText(4, 100, "Looks like you might be using Meters.")

  lcd.color(lcd.RGB(120,120,120))
  lcd.drawText(4, h-18, "ENTER=apply 3.28x   EXIT=use as-is")
end

-- ============================================================
--  DRAW: PICKER  (two-step: window duration -> max flight time)
-- ============================================================
local function drawPicker(widget)
  local w,h = lcd.getWindowSize()
  hdr("LOW LAUNCH v2.3 - Setup")

  local label, valStr, hint, subhint
  if widget.pickerStep == 1 then
    label   = "Step 1 of 2 - Window duration:"
    valStr  = fmtTimeWhole(widget.pickerWindow)
    subhint = ""
    hint    = "SCROLL=+/-5s   ENTER=next   EXIT=re-detect"
  else
    label   = "Step 2 of 2 - Max flight time:"
    valStr  = fmtTimeWhole(widget.pickerMaxFlight)
    subhint = "Min: "..fmtTimeWhole(LL_MIN).."   Max: "..fmtTimeWhole(LL_MAX)
    hint    = "SCROLL=+/-5s   ENTER=start   EXIT=step 1"
  end

  lcd.font(FONT_L) ; lcd.color(lcd.RGB(180,180,180))
  lcd.drawText(4, 34, label)

  lcd.font(FONT_XXL)
  local tw,th = lcd.getTextSize(valStr)
  lcd.color(lcd.RGB(80,200,255))
  lcd.drawText(w/2-tw/2, 60, valStr)

  lcd.font(FONT_L) ; lcd.color(lcd.RGB(120,120,120))
  lcd.drawText(4, 60+th+8, subhint)
  lcd.drawText(4, h-18, hint)
end


-- ============================================================
--  DRAW: SIDEBAR  (ETHOS)
-- ============================================================
local function drawSidebar(widget, sx, scrW, scrH)
  -- Column background
  lcd.color(lcd.RGB(12, 14, 20))
  lcd.drawFilledRectangle(sx, 42, scrW - sx, scrH - 42)

  if #widget.flightLog == 0 then
    lcd.font(FONT_L) ; lcd.color(lcd.RGB(50, 55, 65))
    lcd.drawText(sx + 12, 70, "NO FLIGHTS")
    return
  end

  -- Find best score for highlight (view-dependent)
  local bestSc = 0
  for _, e in ipairs(widget.flightLog) do
    local sc = (widget.viewScreen == "A") and (e.scoreA or 0) or (e.f3k or 0)
    if sc > bestSc then bestSc = sc end
  end

  local y = 50
  for i, e in ipairs(widget.flightLog) do
    if y > scrH - 68 then break end
    local fn   = widget.flightCount - i + 1
    local dispSc = (widget.viewScreen == "A") and (e.scoreA or 0) or (e.f3k or 0)
    local best = (dispSc == bestSc and bestSc > 0)

    -- Highlight strip for best flight
    if best then
      lcd.color(lcd.RGB(20, 40, 20))
      lcd.drawFilledRectangle(sx + 4, y - 2, scrW - sx - 8, 50)
    end

    -- Flight number badge
    local badgeCol = (i == 1) and lcd.RGB(80,220,80) or lcd.RGB(50,55,65)
    lcd.color(badgeCol)
    lcd.drawFilledRectangle(sx + 6, y, 28, 20)
    lcd.font(FONT_STD) ; lcd.color(lcd.RGB(0,0,0))
    lcd.drawText(sx + 10, y + 2, string.format("F%d", fn))

    -- Time
    lcd.font(FONT_L)
    lcd.color((i == 1) and lcd.RGB(220,220,220) or lcd.RGB(130,135,145))
    lcd.drawText(sx + 40, y, fmtTimeWhole(e.dur))

    y = y + 24
    -- Alt + score
    lcd.font(FONT_STD)
    lcd.color(lcd.RGB(80,180,255))
    lcd.drawText(sx + 8, y, string.format("%.0fft", e.peakAlt))
    lcd.color(best and lcd.RGB(255,220,60) or lcd.RGB(160,160,80))
    lcd.drawText(sx + 70, y, string.format("%.0f", dispSc))

    y = y + 22
    -- Divider
    if i < #widget.flightLog and y < scrH - 40 then
      lcd.color(lcd.RGB(30, 33, 40))
      lcd.drawLine(sx + 6, y, scrW - 6, y)
      y = y + 6
    end
  end
end

-- ============================================================
--  DRAW: FLYING  (ETHOS 480x320 — Race Dash)
--
--  Zone map (H=320):
--    y=  0- 42  Header ribbon
--    y= 46-118  WIN chip (left) + FLT chip (right)   h=72
--    y=120-121  Separator
--    y=124-176  LAUNCH HT chip (left) + ALT chip (right)  h=52
--    y=180-252  Score zone — BEST or THIS FLIGHT + BEST  h=72
--    y=280-320  Hint bar
-- ============================================================
local function drawFlying(widget)
  local w, h = lcd.getWindowSize()
  local now  = os.clock()

  local fltElap = widget.flightRunning and (now - widget.flightStart) or 0
  local winRem  = widget.countIn and widget.pickerWindow
                  or (widget.windowRunning
                     and math.max(0, widget.windowDuration - (now - widget.windowStart))
                     or  widget.pickerWindow)

  local SIDEBAR_X = math.floor(w * 0.62)
  local HALF      = math.floor(SIDEBAR_X / 2)
  local P         = 10   -- inner padding
  local HDR       = 42   -- header height
  local CHIP_Y    = 46   -- top of WIN/FLT chips
  local CHIP_H    = 72   -- chip height (label 16px + 4 + value 46px + 6)
  local CHIP_BOT  = CHIP_Y + CHIP_H        -- 118
  local SEP1      = CHIP_BOT + 2           -- 120
  local ALT_Y     = SEP1 + 4              -- 124
  local ALT_H     = 52
  local ALT_BOT   = ALT_Y + ALT_H         -- 176
  local SCORE_Y   = ALT_BOT + 4           -- 180
  local SCORE_H   = 72
  local HINT_Y    = h - 40                -- 280

  -- ── Full canvas ────────────────────────────────────────
  lcd.color(lcd.RGB(8, 10, 16))
  lcd.drawFilledRectangle(0, 0, w, h)

  -- ── Sidebar column ─────────────────────────────────────
  lcd.color(lcd.RGB(12, 14, 20))
  lcd.drawFilledRectangle(SIDEBAR_X, 0, w - SIDEBAR_X, h)
  lcd.color(lcd.RGB(40, 45, 60))
  lcd.drawLine(SIDEBAR_X, 0, SIDEBAR_X, h)

  -- ── Header ribbon ──────────────────────────────────────
  lcd.color(lcd.RGB(16, 20, 52))
  lcd.drawFilledRectangle(0, 0, SIDEBAR_X, HDR)
  -- Bottom fade strip
  lcd.color(lcd.RGB(10, 12, 32))
  lcd.drawFilledRectangle(0, HDR - 10, SIDEBAR_X, 10)

  -- Title
  lcd.font(FONT_XL)
  if widget.thrSimMode then
    lcd.color(lcd.RGB(255, 100, 40))
    lcd.drawText(P, 4, "LOW LAUNCH  [SIM]")
  else
    lcd.color(lcd.RGB(255, 220, 60))
    lcd.drawText(P, 4, "LOW LAUNCH")
  end
  -- Version small, below title
  lcd.font(FONT_STD)
  lcd.color(lcd.RGB(60, 80, 160))
  lcd.drawText(P, 32, "v2.3")

  -- State badge (right side of header, vertically centred)
  local stateStr, stateCol, stateBg
  if widget.countIn then
    stateStr = "STARTING" ; stateCol = lcd.RGB(0,0,0)   ; stateBg = lcd.RGB(255,200,0)
  elseif not widget.windowReady then
    stateStr = "READY"    ; stateCol = lcd.RGB(160,170,220) ; stateBg = lcd.RGB(24,28,64)
  elseif widget.flightRunning then
    stateStr = "FLIGHT"   ; stateCol = lcd.RGB(0,0,0)   ; stateBg = lcd.RGB(60,200,80)
  else
    stateStr = "WINDOW"   ; stateCol = lcd.RGB(0,0,0)   ; stateBg = lcd.RGB(60,140,255)
  end
  lcd.font(FONT_STD)
  local sw, sh = lcd.getTextSize(stateStr)
  local bx = SIDEBAR_X - sw - 20   -- right-align to panel edge
  local by = 6
  lcd.color(stateBg)
  lcd.drawFilledRectangle(bx, by, sw + 14, sh + 6)
  lcd.color(stateCol)
  lcd.drawText(bx + 7, by + 3, stateStr)

  -- Sidebar LOG label
  lcd.color(lcd.RGB(60, 65, 90))
  lcd.drawFilledRectangle(SIDEBAR_X, 0, w - SIDEBAR_X, HDR)
  lcd.font(FONT_STD) ; lcd.color(lcd.RGB(100, 110, 140))
  lcd.drawText(SIDEBAR_X + 10, 12, "LOG")

  -- ── Count-in ────────────────────────────────────────────
  if widget.countIn then
    local beepsLeft = math.max(0, COUNT_IN_SECS - math.floor(now - widget.countInStart))
    -- WIN chip only
    lcd.color(lcd.RGB(14, 18, 36))
    lcd.drawFilledRectangle(P, CHIP_Y, HALF - P - 4, CHIP_H)
    lcd.color(lcd.RGB(80,200,255))
    lcd.drawFilledRectangle(P, CHIP_Y, 3, CHIP_H)
    lcd.font(FONT_STD) ; lcd.color(lcd.RGB(60,100,160))
    lcd.drawText(P + 10, CHIP_Y + 4, "WINDOW")
    local winCol = winRem<=30 and lcd.RGB(220,60,60) or winRem<=60 and lcd.RGB(255,140,0) or lcd.RGB(80,200,255)
    lcd.font(FONT_XXL) ; lcd.color(winCol)
    lcd.drawText(P + 10, CHIP_Y + 20, fmtTimeWhole(winRem))
    -- Countdown centred right half
    lcd.color(lcd.RGB(24, 16, 8))
    lcd.drawFilledRectangle(HALF + P, CHIP_Y, HALF - P*2, CHIP_H + 120)
    lcd.color(lcd.RGB(255,200,0))
    lcd.drawRectangle(HALF + P, CHIP_Y, HALF - P*2, CHIP_H + 120)
    local cs = tostring(beepsLeft)
    local cw, _ = lcd.getTextSize(cs)
    lcd.font(FONT_XXL) ; lcd.color(lcd.RGB(255,220,0))
    lcd.drawText(HALF + (HALF - P*2)/2 - cw/2 + P, CHIP_Y + 50, cs)
    -- Hint
    lcd.color(lcd.RGB(14, 16, 24))
    lcd.drawFilledRectangle(0, HINT_Y, SIDEBAR_X, h - HINT_Y)
    lcd.color(lcd.RGB(30,33,48))
    lcd.drawLine(0, HINT_Y, SIDEBAR_X, HINT_Y)
    lcd.font(FONT_L) ; lcd.color(lcd.RGB(70,75,100))
    lcd.drawText(P, HINT_Y + 10, "Wait for long beep...")
    drawSidebar(widget, SIDEBAR_X, w, h)
    return
  end

  -- ╔══ WIN + FLT CHIPS ════════════════════════════════════╗
  local winCol = winRem<=30 and lcd.RGB(220,60,60) or winRem<=60 and lcd.RGB(255,140,0) or lcd.RGB(80,200,255)
  local fltCol = widget.flightRunning and lcd.RGB(60,220,80) or lcd.RGB(70,75,100)
  if widget.flightRunning and fltElap > widget.maxFlightTime - 10 then fltCol = lcd.RGB(255,140,0) end

  -- WIN
  lcd.color(lcd.RGB(12, 16, 30))
  lcd.drawFilledRectangle(P, CHIP_Y, HALF - P - 4, CHIP_H)
  lcd.color(winCol)
  lcd.drawFilledRectangle(P, CHIP_Y, 3, CHIP_H)
  lcd.font(FONT_STD) ; lcd.color(lcd.RGB(70,100,150))
  lcd.drawText(P + 10, CHIP_Y + 4, "WINDOW")
  lcd.font(FONT_XXL) ; lcd.color(winCol)
  lcd.drawText(P + 10, CHIP_Y + 20, fmtTimeWhole(winRem))

  -- FLT
  lcd.color(lcd.RGB(12, 18, 14))
  lcd.drawFilledRectangle(HALF + 4, CHIP_Y, HALF - P - 8, CHIP_H)
  lcd.color(fltCol)
  lcd.drawFilledRectangle(HALF + 4, CHIP_Y, 3, CHIP_H)
  lcd.font(FONT_STD) ; lcd.color(lcd.RGB(50,80,55))
  lcd.drawText(HALF + 14, CHIP_Y + 4, "FLIGHT")
  lcd.font(FONT_XXL) ; lcd.color(fltCol)
  lcd.drawText(HALF + 14, CHIP_Y + 20, fmtTimeWhole(fltElap))

  -- Separator
  lcd.color(lcd.RGB(24, 27, 38))
  lcd.drawLine(P, SEP1, SIDEBAR_X - P, SEP1)

  -- ╔══ PK + ALT CHIPS ═════════════════════════════════════╗
  local liveAlt = getRelAlt(widget)
  local altCol  = widget.thrSimMode and lcd.RGB(255,120,40) or lcd.RGB(80,200,255)

  if widget.swPressed then
    local n = #widget.altBaseSamples
    lcd.color(lcd.RGB(36, 28, 8))
    lcd.drawFilledRectangle(P, ALT_Y, SIDEBAR_X - P*2, ALT_H)
    lcd.color(lcd.RGB(255,200,0))
    lcd.drawFilledRectangle(P, ALT_Y, 3, ALT_H)
    lcd.font(FONT_STD) ; lcd.color(lcd.RGB(140,110,30))
    lcd.drawText(P + 10, ALT_Y + 4, "AVERAGING BASELINE")
    lcd.font(FONT_XL) ; lcd.color(lcd.RGB(255,200,0))
    lcd.drawText(P + 10, ALT_Y + 20, string.format("%d samples", n))

  elseif widget.altFrozen or widget.altMonitoring then
    -- LAUNCH HT
    lcd.color(lcd.RGB(8, 18, 34))
    lcd.drawFilledRectangle(P, ALT_Y, HALF - P - 4, ALT_H)
    lcd.color(lcd.RGB(40,120,200))
    lcd.drawFilledRectangle(P, ALT_Y, 3, ALT_H)
    lcd.font(FONT_STD) ; lcd.color(lcd.RGB(50,90,150))
    lcd.drawText(P + 10, ALT_Y + 4, "LAUNCH HT")
    lcd.font(FONT_XL) ; lcd.color(lcd.RGB(80,200,255))
    lcd.drawText(P + 10, ALT_Y + 20, string.format("%.0f ft", widget.peak3))
    -- ALT
    lcd.color(lcd.RGB(8, 18, 24))
    lcd.drawFilledRectangle(HALF + 4, ALT_Y, HALF - P - 8, ALT_H)
    lcd.color(altCol)
    lcd.drawFilledRectangle(HALF + 4, ALT_Y, 3, ALT_H)
    lcd.font(FONT_STD) ; lcd.color(lcd.RGB(50,90,90))
    lcd.drawText(HALF + 14, ALT_Y + 4, "ALTITUDE")
    lcd.font(FONT_XL) ; lcd.color(altCol)
    lcd.drawText(HALF + 14, ALT_Y + 20, string.format("%.0f ft", liveAlt))

  else
    lcd.color(lcd.RGB(8, 18, 24))
    lcd.drawFilledRectangle(P, ALT_Y, SIDEBAR_X - P*2, ALT_H)
    lcd.color(altCol)
    lcd.drawFilledRectangle(P, ALT_Y, 3, ALT_H)
    lcd.font(FONT_STD) ; lcd.color(lcd.RGB(50,90,90))
    lcd.drawText(P + 10, ALT_Y + 4, "ALTITUDE")
    lcd.font(FONT_XL) ; lcd.color(altCol)
    lcd.drawText(HALF + 14, ALT_Y + 20, string.format("%.0f ft", liveAlt))
  end

  -- ╔══ SCORE ZONE ══════════════════════════════════════════╗
  local isA = widget.viewScreen == "A"

  -- Compute live score for current flight (view-correct)
  local liveSc = nil
  if widget.flightRunning and widget.altFrozen then
    if isA then
      liveSc = fltElap - widget.peak3
    else
      liveSc = calcScore(widget, fltElap, widget.peak3)
    end
  end

  -- Compute round score (view-correct)
  local liveRnd
  if isA then
    liveRnd = widget.totalA + (liveSc or 0)
  else
    local n = widget.flightCount + (liveSc and 1 or 0)
    liveRnd = n > 0 and (widget.totalF3K + (liveSc or 0)) / n or 0
  end

  local rndLabel = isA and "SUM [A]" or "AVG [B]"
  local fltLabel = isA and "THIS FLT [A]" or "THIS FLT [B]"

  if widget.flightRunning and widget.altFrozen then
    -- THIS FLIGHT chip (left)
    lcd.color(lcd.RGB(8, 28, 12))
    lcd.drawFilledRectangle(P, SCORE_Y, HALF - P - 4, SCORE_H)
    lcd.color(lcd.RGB(40,180,60))
    lcd.drawFilledRectangle(P, SCORE_Y, 3, SCORE_H)
    lcd.font(FONT_STD) ; lcd.color(lcd.RGB(40,110,50))
    lcd.drawText(P + 10, SCORE_Y + 4, fltLabel)
    lcd.font(FONT_XXL) ; lcd.color(lcd.RGB(80,220,80))
    lcd.drawText(P + 10, SCORE_Y + 20, string.format("%.0f", liveSc or 0))
    -- ROUND chip (right)
    lcd.color(lcd.RGB(18, 16, 6))
    lcd.drawFilledRectangle(HALF + 4, SCORE_Y, HALF - P - 8, SCORE_H)
    lcd.color(lcd.RGB(220,180,40))
    lcd.drawFilledRectangle(HALF + 4, SCORE_Y, 3, SCORE_H)
    lcd.font(FONT_STD) ; lcd.color(lcd.RGB(110,90,25))
    lcd.drawText(HALF + 14, SCORE_Y + 4, rndLabel)
    lcd.font(FONT_XXL) ; lcd.color(lcd.RGB(255,220,60))
    lcd.drawText(HALF + 14, SCORE_Y + 20, string.format("%.0f", liveRnd))
  else
    -- ROUND chip full width
    lcd.color(lcd.RGB(18, 16, 6))
    lcd.drawFilledRectangle(P, SCORE_Y, SIDEBAR_X - P*2, SCORE_H)
    lcd.color(lcd.RGB(220,180,40))
    lcd.drawFilledRectangle(P, SCORE_Y, 3, SCORE_H)
    lcd.font(FONT_STD) ; lcd.color(lcd.RGB(110,90,25))
    lcd.drawText(P + 10, SCORE_Y + 4, rndLabel)
    lcd.font(FONT_XXL) ; lcd.color(lcd.RGB(255,220,60))
    lcd.drawText(P + 10, SCORE_Y + 20, string.format("%.0f", liveRnd))
  end

  -- ── Hint bar ────────────────────────────────────────────
  lcd.color(lcd.RGB(12, 14, 22))
  lcd.drawFilledRectangle(0, HINT_Y, SIDEBAR_X, h - HINT_Y)
  lcd.color(lcd.RGB(28, 32, 46))
  lcd.drawLine(0, HINT_Y, SIDEBAR_X, HINT_Y)
  lcd.font(FONT_L) ; lcd.color(lcd.RGB(65, 70, 95))
  if not widget.windowReady and not widget.countIn then
    lcd.drawText(P, HINT_Y + 10, "SW/ENT = start win    EXIT = menu")
  elseif widget.flightRunning then
    lcd.drawText(P, HINT_Y + 10, "SW=stop   ENT=A/B   EXIT=end")
  else
    lcd.drawText(P, HINT_Y + 10, "SW=start  ENT=A/B   EXIT=end")
  end

  -- ── Sidebar ─────────────────────────────────────────────
  drawSidebar(widget, SIDEBAR_X, w, h)
end

-- ============================================================
--  DRAW: RESULTS
-- ============================================================
local function drawResults(widget)
  local w,h = lcd.getWindowSize()
  hdr("ROUND COMPLETE")

  local y = 32

  -- Round score: A sum primary, B average in parens
  local sumA = widget.totalA
  local avgB = widget.flightCount > 0 and widget.totalF3K / widget.flightCount or 0
  y = scoreBox(y, string.format("Avg: %s  (Sum: %s)", fmtScore(avgB), fmtScore(sumA)))

  lcd.font(FONT_L) ; lcd.color(lcd.RGB(150,150,150))
  lcd.drawText(4,y,"Window: "..fmtTimeWhole(widget.windowDuration)
    .."   Max flt: "..fmtTimeWhole(widget.maxFlightTime)
    .."   Flights: "..widget.flightCount)
  y = y + 22

  if #widget.flightLog > 0 then
    lcd.font(FONT_L) ; lcd.color(lcd.RGB(150,200,150))
    lcd.drawText(4,y,"Flight log:")
    y = y + 20
    for i,e in ipairs(widget.flightLog) do
      if y > h-22 then break end
      local fn = widget.flightCount-i+1
      lcd.color(lcd.RGB(255,255,255))
      lcd.drawText(4,y,string.format("  F%d %s  %.0fft  %s  (%s)",
        fn, fmtTimeTenths(e.dur), e.peakAlt,
        fmtScore(e.f3k or 0), fmtScore(e.scoreA or 0)))
      y = y + 20
    end
  end

  lcd.font(FONT_L) ; lcd.color(lcd.RGB(120,120,120))
  lcd.drawText(4,h-18,"ENTER=next round   EXIT=new setup")
end

-- ============================================================
--  WIDGET CALLBACKS
-- ============================================================
local function create()
  return {
    -- Screen state
    screen          = "DETECT",
    -- Switch detection
    swName          = "",
    swDetected      = false,
    swDetectMsg     = "Hold your launch switch,",
    swDetectMsg2    = "then release it.",
    manualIdx       = 1,
    manualMode      = false,
    swSources       = {},
    swLastVals      = {},
    swPressed       = false,
    -- Picker
    pickerStep      = 1,
    pickerWindow    = LL_DEFAULT,
    pickerMaxFlight = LL_DEFAULT,
    -- Window/flight
    windowDuration  = 0,
    maxFlightTime   = LL_DEFAULT,
    windowStart     = 0,
    windowRunning   = false,
    windowReady     = false,
    windowDone      = false,
    countIn         = false,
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
    totalA          = 0,
    viewScreen      = "B",    lastSwVal       = 0,
    sourcesReady    = false,
    exitRequested   = false,
    -- Baseline averaging
    altBaseline        = 0,
    altBaseSamples     = {},
    altBaseSampleStart = 0,
    -- Peak altitude (3-register method: peak1>=peak2>=peak3)
    peak1           = 0,
    peak2           = 0,
    peak3           = 0,
    altMonitoring   = false,
    altMonitorStart = 0,
    altFrozen       = false,
    -- Alarms and callouts
    alarm60fired    = false,
    alarm30fired    = false,
    countdownStart  = 0,
    countdownDone   = false,
    cdBeep3         = false,
    cdBeep2         = false,
    cdBeep1         = false,
    fltCallout30    = false,
    fltCallout10    = false,
    fltCallout5     = false,
    fltCallout4     = false,
    fltCallout3     = false,
    fltCallout2     = false,
    fltCallout1     = false,
    srcLaunchSw     = nil,
    srcViewSw       = nil,
    viewSwDetected  = false,
    viewSwLastVal   = 0,
    viewSwPressed   = false,
    srcAlt          = nil,
    -- Alt sensor detection
    altDetected     = false,
    altName         = DEFAULT_ALT,
    altManualMode   = false,
    altManualIdx    = 1,
    altFoundName    = "",
    -- Unit detection
    altUnitCode     = -1,
    altScaleFactor  = 1.0,
    thrSimMode      = false,  -- true when throttle stick selected as alt source
    altUnitChecked  = false,
    altUnitPrompt   = false,
    enterLastTime   = 0,    -- seconds (os.clock); for A/B double-click guard
  }
end

local function paint(widget)
  local w,h = lcd.getWindowSize()
  lcd.color(lcd.RGB(18,18,18))
  lcd.drawFilledRectangle(0,0,w,h)
  if     widget.screen=="DETECT"     then drawDetect(widget)
  elseif widget.screen=="DETECT_ALT" then drawDetectAlt(widget)
  elseif widget.screen=="UNIT_PROMPT" then drawUnitPrompt(widget)
  elseif widget.screen=="PICKER"     then drawPicker(widget)
  elseif widget.screen=="FLYING"     then drawFlying(widget)
  elseif widget.screen=="RESULTS"    then drawResults(widget)
  end
end

local function wakeup(widget)
  if not widget.sourcesReady then
    -- Pre-scan alt sensors immediately so detect screen shows result
    widget.altFoundName = scanAltSensors()
    -- Pre-resolve all candidate switch sources for detection
    for i = 1, #SWITCH_LIST do
      widget.swSources[i]  = system.getSource(SWITCH_LIST[i])
      local src = widget.swSources[i]
      widget.swLastVals[i] = src and src:value() or 0
    end
    widget.sourcesReady = true
  end
  -- Auto-advance DETECT -> DETECT_ALT once switch confirmed
  if widget.screen == "DETECT" and widget.swDetected then
    widget.screen        = "DETECT_ALT"
    widget.altFoundName  = scanAltSensors()
    widget.altManualMode = false
    widget.altManualIdx  = 1
  end
  -- Auto-advance DETECT_ALT -> UNIT_PROMPT or PICKER once alt confirmed
  if widget.screen == "DETECT_ALT" and widget.altDetected then
    if widget.altUnitPrompt then
      widget.screen = "UNIT_PROMPT"
    else
      widget.screen = "PICKER"
    end
  end
  -- Auto-advance UNIT_PROMPT -> PICKER once handled
  if widget.screen == "UNIT_PROMPT" and widget.altUnitChecked then
    widget.screen = "PICKER"
  end
  updateTimers(widget)
  lcd.invalidate()
end

local function menu(widget)
  return {{"Low Launch Scorer v2.3", function() end}}
end

local function event(widget, category, value, x, y)
  if value==EVT_EXIT_REL then return true end

  -- ---- DETECT ----
  if widget.screen=="DETECT" then
    if not widget.manualMode then
      if value==EVT_SCROLL_CW or value==EVT_SCROLL_CCW then
        widget.manualMode = true
        widget.manualIdx  = 1
      elseif value==EVT_ENTER then
        confirmSwitch(widget, DEFAULT_SW)
      end
    else
      if value==EVT_SCROLL_CW then
        widget.manualIdx = math.min(#SWITCH_LIST, widget.manualIdx+1)
      elseif value==EVT_SCROLL_CCW then
        widget.manualIdx = math.max(1, widget.manualIdx-1)
      elseif value==EVT_ENTER then
        confirmSwitch(widget, SWITCH_LIST[widget.manualIdx])
      elseif value==EVT_EXIT then
        widget.manualMode = false
      end
    end
    return true

  -- ---- DETECT_ALT ----
  elseif widget.screen=="DETECT_ALT" then
    if not widget.altManualMode then
      if value==EVT_SCROLL_CW or value==EVT_SCROLL_CCW then
        widget.altManualMode = true
        widget.altManualIdx  = 1
      elseif value==EVT_ENTER then
        local name = widget.altFoundName ~= "" and widget.altFoundName or DEFAULT_ALT
        confirmAlt(widget, name)
      elseif value==EVT_EXIT then
        -- Back to switch detect
        widget.screen       = "DETECT"
        widget.swDetected   = false
        widget.manualMode   = false
        widget.swDetectMsg  = "Hold your launch switch,"
        widget.swDetectMsg2 = "then release it."
        for i = 1, #SWITCH_LIST do
          local src = widget.swSources[i]
          widget.swLastVals[i] = src and src:value() or 0
        end
      end
    else
      if value==EVT_SCROLL_CW then
        widget.altManualIdx = math.min(#ALT_SCAN_LIST, widget.altManualIdx+1)
      elseif value==EVT_SCROLL_CCW then
        widget.altManualIdx = math.max(1, widget.altManualIdx-1)
      elseif value==EVT_ENTER then
        confirmAlt(widget, ALT_SCAN_LIST[widget.altManualIdx])
      elseif value==EVT_EXIT then
        widget.altManualMode = false
      end
    end
    return true

  -- ---- UNIT_PROMPT ----
  elseif widget.screen=="UNIT_PROMPT" then
    if value==EVT_ENTER then
      widget.altScaleFactor = ALT_SCALE_M
      widget.altUnitChecked = true
      beepShort()
    elseif value==EVT_EXIT then
      widget.altScaleFactor = 1.0
      widget.altUnitChecked = true
      beepShort()
    end
    return true

  -- ---- PICKER ----
  elseif widget.screen=="PICKER" then
    if value==EVT_SCROLL_CW then
      if widget.pickerStep==1 then
        widget.pickerWindow    = math.min(LL_MAX, widget.pickerWindow+PICKER_STEP)
      else
        widget.pickerMaxFlight = math.min(LL_MAX, widget.pickerMaxFlight+PICKER_STEP)
      end
    elseif value==EVT_SCROLL_CCW then
      if widget.pickerStep==1 then
        widget.pickerWindow    = math.max(LL_MIN, widget.pickerWindow-PICKER_STEP)
      else
        widget.pickerMaxFlight = math.max(LL_MIN, widget.pickerMaxFlight-PICKER_STEP)
      end
    elseif value==EVT_ENTER then
      if widget.pickerStep==1 then
        -- Default max flight = window - 5s, clamped to valid range
        widget.pickerMaxFlight = math.min(widget.pickerWindow, LL_DEFAULT)
        widget.pickerStep = 2
      else
        startTask(widget)
      end
    elseif value==EVT_EXIT then
      if widget.pickerStep==2 then
        widget.pickerStep = 1
      else
        -- Back to unit prompt if it was shown, otherwise alt detect
        if widget.altUnitPrompt then
          widget.screen         = "UNIT_PROMPT"
          widget.altUnitChecked = false
        else
          widget.screen        = "DETECT_ALT"
          widget.altDetected   = false
          widget.altManualMode = false
          widget.altFoundName  = scanAltSensors()
        end
      end
    end
    return true

  -- ---- FLYING ----
  elseif widget.screen=="FLYING" then
    if value==EVT_ENTER then
      if not widget.windowReady and not widget.countIn then
        openWindow(widget)
      end
    elseif value==EVT_ENTER_REL then
      if widget.windowReady or widget.countIn then
        local now = os.clock()
        if now - widget.enterLastTime <= 0.5 then   -- 500 ms double-click window
          widget.viewScreen    = (widget.viewScreen == "A") and "B" or "A"
          beepShort()
          widget.enterLastTime = 0                  -- reset so triple-click won't re-fire
        else
          widget.enterLastTime = now                -- first click: arm the double-click window
        end
      end
    elseif value==EVT_EXIT then
      widget.exitRequested = true
    end
    return true

  -- ---- RESULTS ----
  elseif widget.screen=="RESULTS" then
    if value==EVT_ENTER then
      nextRound(widget)
    elseif value==EVT_EXIT then
      startPicker(widget)
    end
    return true
  end

  return false
end

local function init()
  system.registerWidget({key="LLScore", name="Low Launch Scorer V2.0",
    create=create, paint=paint, wakeup=wakeup, event=event, menu=menu})
end

return {init=init}
