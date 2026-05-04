-- ============================================================
--  LOW LAUNCH SCORER  v2.3.1  (EdgeTX Widget Script)
--  Platform : Radiomaster TX16S | Firmware: EdgeTX
--
--  Coded by Claude Sonnet 4.6 as guided by Brent Lytle - April 2026
--
--  Install to: /SCRIPTS/WIDGETS/LLScore/main.lua
--  NOTE: Create folder /SCRIPTS/WIDGETS/LLScore/ on SD card.
--        Assign widget in Model > Display > add widget > LLScore.
--        Recommended: full-screen zone for best layout.
--        Script adapts to any widget zone size via LCD_W / LCD_H constants.
--
--  TX16S: use any 3-position switch for launch (SF recommended).
--
--  CHANGELOG:
--    v2.3.1 (April 2026)
--           Initial TX16S EdgeTX widget port from ETHOS ll_main.lua
--           Fix: lcd.getWindowSize() replaced with LCD_W/LCD_H constants
--             (getWindowSize is ETHOS only; EdgeTX uses LCD_W/LCD_H)
--           EdgeTX widget API: refresh()/background() replaces paint()/wakeup()
--           Timing: getTime()/100 replaces os.clock()
--           Audio: playTone()/playNumber() replaces system.*
--           Sources: getValue() replaces system.getSource():value()
--           Alt unit: feet = code 10 (OpenTX/EdgeTX convention)
--           No DETECT_VIEW_SW screen (not needed for EdgeTX widget)
--           A/B dual-score toggle: double-click ENTER < 500 ms
--    v2.2 (April 2026)
--           Dual scoring screens A/B
--           Screen A: T-H per flight, sum across round
--           Screen B: nonlinear formula, average across round
--    v2.0 (April 2026) - Official release
--           Nonlinear scoring, best-of-round, switch opens window
--    v1.0 - Initial release
-- ============================================================

-- ============================================================
--  CONSTANTS
-- ============================================================
local PICKER_STEP       = 5
local LL_DEFAULT        = 180    -- 3:00
local LL_MIN            = 30
local LL_MAX            = 1800
local SCORE_TIME_EXP    = 0.425
local SCORE_MAX         = 1100
local SCORE_MIN         = 0
local BONUS_THRESHOLD   = 100
local BONUS_EXP         = 1.6
local BONUS_SCALE       = 0.113
local PENALTY_EXP       = 2.3
local PENALTY_SCALE     = 0.09
local COUNT_IN_SECS     = 5
local ALT_WINDOW        = 5
local BASELINE_MAX_SAMP = 10
local SW_THRESH         = 500    -- getValue() threshold for switch pressed (EdgeTX)
local SIM_ALT_MAX       = 200    -- throttle sim: full-up = 200 ft
local ALT_UNIT_FEET     = 10     -- EdgeTX/OpenTX: feet unit code = 10
local ALT_SCALE_M       = 3.28

-- Switches to scan (EdgeTX getValue names, lower-case)
local SWITCH_LIST   = {"sa","sb","sc","sd","se","sf","sg","sh"}
local SWITCH_LABELS = {"SA","SB","SC","SD","SE","SF","SG","SH"}
local DEFAULT_SW_IDX = 6   -- SF as fallback default

-- Altitude sensors to scan
local ALT_SCAN_LIST  = {"Alt","Altitude","GAlt","altitude","alt","thr"}
local ALT_SCAN_LABELS= {"Alt","Altitude","GAlt","altitude","alt","Thr(sim)"}
local DEFAULT_ALT    = "Alt"

-- EdgeTX virtual key events
local EVT_ENTER_BRK = EVT_VIRTUAL_ENTER
local EVT_EXIT_BRK  = EVT_VIRTUAL_EXIT
local EVT_UP        = EVT_VIRTUAL_PREV
local EVT_DN        = EVT_VIRTUAL_NEXT
local EVT_UP_REPT   = EVT_VIRTUAL_PREV_REPT
local EVT_DN_REPT   = EVT_VIRTUAL_NEXT_REPT

-- ============================================================
--  AUDIO
-- ============================================================
local function beepShort()  playTone(1760, 100, 0) end
local function beepLong()   playTone(1320, 500, 0) end
local function beepTriple()
  playTone(1760, 80, 0)
  playTone(1760, 80, 0)
  playTone(1760, 80, 0)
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
--  TIMING  (EdgeTX: getTime() returns centiseconds)
-- ============================================================
local function now()
  return getTime() / 100
end

-- ============================================================
--  SCORING
-- ============================================================
local function calcScore(widget, dur, peak)
  local tmax = widget.maxFlightTime
  if tmax <= 0 then return 0 end
  local ratio = math.max(0, math.min(1, dur / tmax))
  local st    = (ratio ^ SCORE_TIME_EXP) * 1000
  local score
  if peak <= BONUS_THRESHOLD then
    score = st + ((BONUS_THRESHOLD - peak) ^ BONUS_EXP) * BONUS_SCALE
  else
    score = st - ((peak - BONUS_THRESHOLD) ^ PENALTY_EXP) * PENALTY_SCALE
  end
  return math.max(SCORE_MIN, math.min(SCORE_MAX, score))
end

-- ============================================================
--  ALTITUDE HELPERS  (EdgeTX: getValue() returns raw value)
-- ============================================================
local function getRawAlt(widget)
  if widget.altId >= 0 then
    local v = getValue(widget.altId)
    if type(v) == "number" then
      if widget.thrSimMode then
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
  widget.altBaseSampleStart = now()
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
--  SWITCH HELPERS  (EdgeTX: getValue() returns -1024..+1024)
-- ============================================================
local function getSwVal(widget)
  if widget.swId >= 0 then
    local v = getValue(widget.swId)
    if type(v) == "number" then return v end
  end
  return 0
end

-- ============================================================
--  SWITCH DETECTION
-- ============================================================
local function confirmSwitch(widget, idx)
  widget.swName     = SWITCH_LIST[idx]
  local info        = getFieldInfo(widget.swName)
  widget.swId       = info and info.id or -1
  widget.swDetected = true
  widget.lastSwVal  = getSwVal(widget)
  widget.swPressed  = false
  beepTriple()
end

local function updateDetect(widget)
  if widget.swDetected or widget.manualMode then return end
  for i = 1, #SWITCH_LIST do
    local id = widget.swIds[i]
    if id and id >= 0 then
      local v = getValue(id)
      if type(v) == "number" then
        local wasHigh = (widget.swLastVals[i] or 0) > SW_THRESH
        local isHigh  = v > SW_THRESH
        widget.swLastVals[i] = v   -- keep shadow current (v2.3.1 bugfix)
        if wasHigh and not isHigh then
          confirmSwitch(widget, i)
          return
        end
      end
    end
  end
end

-- ============================================================
--  ALT SENSOR DETECTION  (EdgeTX: getFieldInfo())
-- ============================================================
local function scanAltSensors(widget)
  for i = 1, #ALT_SCAN_LIST do
    local info = getFieldInfo(ALT_SCAN_LIST[i])
    if info then return ALT_SCAN_LIST[i] end
  end
  return ""
end

local function confirmAlt(widget, name)
  if name == "thr" then
    local info = getFieldInfo(name)
    widget.altId          = info and info.id or -1
    widget.altName        = name
    widget.thrSimMode     = true
    widget.altScaleFactor = 1.0
    widget.altUnitChecked = true
    widget.altDetected    = true
    beepShort()
    return
  end
  local info = getFieldInfo(name)
  widget.altName        = name
  widget.altId          = info and info.id or -1
  widget.thrSimMode     = false
  widget.altUnitCode    = info and info.unit or -1
  if widget.altUnitCode ~= ALT_UNIT_FEET and widget.altUnitCode >= 0 then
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
--  SESSION MANAGEMENT
-- ============================================================
local function startPicker(widget)
  widget.pickerStep = 1
  widget.screen     = "PICKER"
end

local function resetSession(widget)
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
  widget.lastSwVal       = getSwVal(widget)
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
  resetSession(widget)
  widget.windowDuration = widget.pickerWindow
  widget.maxFlightTime  = widget.pickerMaxFlight
  widget.screen         = "FLYING"
  beepShort()
end

local function openWindow(widget)
  widget.lastSwVal    = getSwVal(widget)
  widget.countIn      = true
  widget.countInStart = now()
  widget.countInBeep3 = false
  widget.countInBeep2 = false
  widget.countInBeep1 = false
  widget.enterLastTime = 0
end

local function startFlight(widget)
  if widget.flightRunning or not widget.windowReady then return end
  widget.flightStart   = now()
  widget.flightRunning = true
  widget.peak1         = 0
  widget.peak2         = 0
  widget.peak3         = 0
  widget.altFrozen     = false
  widget.fltCallout30  = false
  widget.fltCallout10  = false
  widget.fltCallout5   = false
  widget.fltCallout4   = false
  widget.fltCallout3   = false
  widget.fltCallout2   = false
  widget.fltCallout1   = false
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
  local dur = now() - widget.flightStart
  if capDur and capDur < dur then dur = capDur end
  widget.flightRunning = false
  local peak = widget.altFrozen and widget.peak3
               or math.max(0, getRelAlt(widget))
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
--  TIMER LOGIC  (called every refresh and background)
-- ============================================================
local function updateTimers(widget)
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

  local t = now()

  -- Count-in: beeps at t=2,3,4 then long beep opens window at t=5
  if widget.countIn then
    local elapsed = t - widget.countInStart
    if not widget.countInBeep3 and elapsed >= 2 then
      widget.countInBeep3 = true ; beepShort()
    end
    if not widget.countInBeep2 and elapsed >= 3 then
      widget.countInBeep2 = true ; beepShort()
    end
    if not widget.countInBeep1 and elapsed >= 4 then
      widget.countInBeep1 = true ; beepShort()
    end
    if elapsed >= COUNT_IN_SECS then
      widget.countIn       = false
      widget.windowStart   = t
      widget.windowRunning = true
      widget.windowReady   = true
      beepLong()
    end
    return
  end

  -- Pre-window: watch for switch press to open window
  if not widget.windowReady then
    local val = getSwVal(widget)
    if val ~= widget.lastSwVal then
      local wasPressed = widget.swPressed
      widget.swPressed = (val > SW_THRESH)
      widget.lastSwVal = val
      if widget.swPressed and not wasPressed and not widget.countIn then
        openWindow(widget)
      end
    end
    return
  end

  -- Window countdown alarms
  if widget.windowRunning then
    local remaining = widget.windowDuration - (t - widget.windowStart)
    if remaining <= 0 then endTask(widget) ; return end
    if remaining <= 60 and not widget.alarm60fired then
      widget.alarm60fired = true
      playNumber(60, 0) ; beepLong()
    end
    if remaining <= 30 and not widget.alarm30fired then
      widget.alarm30fired = true
      playNumber(30, 0) ; beepShort() ; beepShort()
    end
  end

  -- Auto-stop at max flight time + verbal countdown
  if widget.flightRunning then
    local fltElap = t - widget.flightStart
    if fltElap >= widget.maxFlightTime then
      stopFlight(widget) ; return
    end
    local fltRem = widget.maxFlightTime - fltElap
    if not widget.fltCallout30 and fltRem <= 30 and fltRem > 29 then
      widget.fltCallout30 = true ; playNumber(30, 0)
    end
    if not widget.fltCallout10 and fltRem <= 10 and fltRem > 9 then
      widget.fltCallout10 = true ; playNumber(10, 0)
    end
    if not widget.fltCallout5 and fltRem <= 5 and fltRem > 4 then
      widget.fltCallout5 = true ; playNumber(5, 0)
    end
    if not widget.fltCallout4 and fltRem <= 4 and fltRem > 3 then
      widget.fltCallout4 = true ; playNumber(4, 0)
    end
    if not widget.fltCallout3 and fltRem <= 3 and fltRem > 2 then
      widget.fltCallout3 = true ; playNumber(3, 0)
    end
    if not widget.fltCallout2 and fltRem <= 2 and fltRem > 1 then
      widget.fltCallout2 = true ; playNumber(2, 0)
    end
    if not widget.fltCallout1 and fltRem <= 1 and fltRem > 0 then
      widget.fltCallout1 = true ; playNumber(1, 0)
    end
  end

  -- Peak altitude monitoring
  if widget.altMonitoring and not widget.altFrozen then
    local elapsed = t - widget.altMonitorStart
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
      playNumber(math.floor(widget.peak3 + 0.5), 0)
      beepShort()
    end
  end

  -- Launch switch handling
  local val = getSwVal(widget)
  if val ~= widget.lastSwVal then
    local wasPressed = widget.swPressed
    widget.swPressed = (val > SW_THRESH)
    widget.lastSwVal = val

    if widget.swPressed and not wasPressed then
      stopFlight(widget)
      startBaselineCapture(widget)
      widget.peak1         = 0
      widget.peak2         = 0
      widget.peak3         = 0
      widget.altMonitoring = false
      widget.altFrozen     = false

    elseif not widget.swPressed and wasPressed then
      commitBaseline(widget)
      if widget.windowReady then
        startFlight(widget)
        local t2 = now()
        widget.altMonitorStart = t2
        widget.altMonitoring   = true
        widget.altFrozen       = false
        widget.peak3           = 0
      end
    end
  else
    if widget.swPressed then addBaselineSample(widget) end
  end
end

-- ============================================================
--  COLOUR HELPERS  (EdgeTX: lcd.RGB() same as ETHOS)
-- ============================================================
local C_BG       = lcd.RGB(8,  10, 16)
local C_HDR_BG   = lcd.RGB(16, 20, 52)
local C_HDR_TXT  = lcd.RGB(255,220,60)
local C_MUTED    = lcd.RGB(120,120,120)
local C_DIM      = lcd.RGB(60, 65, 90)
local C_LABEL    = lcd.RGB(70, 100,150)
local C_VAL      = lcd.RGB(80, 200,255)
local C_WHITE    = lcd.RGB(220,220,220)
local C_GREEN    = lcd.RGB(60, 200, 80)
local C_YELLOW   = lcd.RGB(255,220,60)
local C_ORANGE   = lcd.RGB(255,140, 0)
local C_RED      = lcd.RGB(220, 60, 60)
local C_SCORE    = lcd.RGB(255,220,60)

-- EdgeTX uses CUSTOM_COLOR slot: set then pass flag
-- We pack color into a helper that draws with a temporary CUSTOM_COLOR slot
-- EdgeTX lcd API: lcd.color(COLOR_FLAG) sets draw colour; lcd.drawText uses flags
-- Use COLOR_CUSTOM approach: lcd.setColor(CUSTOM_COLOR, rgb); flags include CUSTOM_COLOR
local function col(c)
  lcd.setColor(CUSTOM_COLOR, c)
end

local function drawTextC(x, y, s, c, flags)
  lcd.setColor(CUSTOM_COLOR, c)
  lcd.drawText(x, y, s, (flags or 0) + CUSTOM_COLOR)
end

local function fillRect(x, y, w, h, c)
  lcd.setColor(CUSTOM_COLOR, c)
  lcd.drawFilledRectangle(x, y, w, h, CUSTOM_COLOR)
end

local function drawLine2(x1, y1, x2, y2, c)
  lcd.setColor(CUSTOM_COLOR, c)
  lcd.drawLine(x1, y1, x2, y2, SOLID, CUSTOM_COLOR)
end

-- ============================================================
--  DRAW: HEADER BAR
-- ============================================================
local function drawHdr(w, title)
  fillRect(0, 0, w, 28, C_HDR_BG)
  drawTextC(6, 4, title, C_HDR_TXT, MIDSIZE)
end

-- ============================================================
--  DRAW: DETECT  (switch auto-detection)
-- ============================================================
local function drawDetect(widget, w, h)
  drawHdr(w, "LOW LAUNCH v2.3 - Switch")
  if not widget.manualMode then
    drawTextC(6, 38, widget.swDetectMsg,  C_WHITE, 0)
    drawTextC(6, 58, widget.swDetectMsg2, C_WHITE, 0)
    drawTextC(6, h-40, "Waiting for switch...", C_MUTED, 0)
    drawTextC(6, h-20, "SCROLL=manual   ENTER=use "..SWITCH_LABELS[DEFAULT_SW_IDX].." default", C_MUTED, 0)
  else
    drawTextC(6, 38, "Manual switch select:", C_WHITE, 0)
    local sw = SWITCH_LABELS[widget.manualIdx]
    drawTextC(w/2 - #sw*8, 60, sw, C_VAL, DBLSIZE)
    drawTextC(6, h-40, "SCROLL=change   ENTER=confirm", C_MUTED, 0)
    drawTextC(6, h-20, "EXIT=back to auto-detect",       C_MUTED, 0)
  end
end

-- ============================================================
--  DRAW: DETECT ALT
-- ============================================================
local function drawDetectAlt(widget, w, h)
  drawHdr(w, "LOW LAUNCH v2.3 - Altimeter")
  if not widget.altManualMode then
    if widget.altFoundName ~= "" then
      drawTextC(6, 38, "Altitude sensor found:", C_WHITE, 0)
      drawTextC(w/2 - #widget.altFoundName*8, 62, widget.altFoundName, C_VAL, DBLSIZE)
      drawTextC(6, h-40, "Verify radio settings are set to Feet", lcd.RGB(255,200,0), 0)
      drawTextC(6, h-20, "ENTER=confirm   SCROLL=choose different", C_MUTED, 0)
    else
      drawTextC(6, 38, "No altitude sensor found.", lcd.RGB(220,100,60), 0)
      drawTextC(6, 58, "Default '"..DEFAULT_ALT.."' will be used.", C_WHITE, 0)
      drawTextC(6, 78, "Check Model > Telemetry sensor names.",   C_WHITE, 0)
      drawTextC(6, h-40, "Verify radio settings are set to Feet", lcd.RGB(255,200,0), 0)
      drawTextC(6, h-20, "ENTER=use default   SCROLL=pick manually", C_MUTED, 0)
    end
  else
    drawTextC(6, 38, "Manual sensor select:", C_WHITE, 0)
    local nm = ALT_SCAN_LABELS[widget.altManualIdx]
    drawTextC(w/2 - #nm*8, 62, nm, C_VAL, DBLSIZE)
    drawTextC(6, h-40, "Verify radio settings are set to Feet", lcd.RGB(255,200,0), 0)
    drawTextC(6, h-20, "SCROLL=change   ENTER=confirm   EXIT=back", C_MUTED, 0)
  end
end

-- ============================================================
--  DRAW: UNIT PROMPT
-- ============================================================
local function drawUnitPrompt(widget, w, h)
  drawHdr(w, "LOW LAUNCH v2.3 - Alt Units")
  drawTextC(6, 38, "Altitude unit check:", C_WHITE, 0)
  local ustr = widget.altUnitCode >= 0
    and string.format("Sensor '%s' unit code: %d", widget.altName, widget.altUnitCode)
    or  string.format("Sensor '%s' unit: unknown", widget.altName)
  drawTextC(6, 58,  ustr,                                       C_MUTED, 0)
  drawTextC(6, 78,  "Expected feet (code 10). Metres = other.", lcd.RGB(255,200,0), 0)
  drawTextC(6, 98,  "Looks like you might be using Metres.",   lcd.RGB(220,180,80), 0)
  drawTextC(6, h-20,"ENTER=apply 3.28x   EXIT=use as-is",       C_MUTED, 0)
end

-- ============================================================
--  DRAW: PICKER
-- ============================================================
local function drawPicker(widget, w, h)
  drawHdr(w, "LOW LAUNCH v2.3 - Setup")
  local label, valStr, hint
  if widget.pickerStep == 1 then
    label  = "Step 1 of 2 - Window duration:"
    valStr = fmtTimeWhole(widget.pickerWindow)
    hint   = "SCROLL=+/-5s   ENTER=next   EXIT=re-detect"
  else
    label  = "Step 2 of 2 - Max flight time:"
    valStr = fmtTimeWhole(widget.pickerMaxFlight)
    hint   = "SCROLL=+/-5s   ENTER=start   EXIT=step 1"
  end
  drawTextC(6, 36, label, C_WHITE, 0)
  drawTextC(w/2 - #valStr*12, 62, valStr, C_VAL, DBLSIZE)
  drawTextC(6, h-20, hint, C_MUTED, 0)
end

-- ============================================================
--  DRAW: SIDEBAR  (flight log)
-- ============================================================
local function drawSidebar(widget, sx, w, h)
  fillRect(sx, 32, w - sx, h - 32, lcd.RGB(12, 14, 20))

  if #widget.flightLog == 0 then
    drawTextC(sx + 8, 60, "NO", C_DIM, 0)
    drawTextC(sx + 8, 78, "FLT", C_DIM, 0)
    return
  end

  -- Find best score
  local bestSc = 0
  for _, e in ipairs(widget.flightLog) do
    local sc = (widget.viewScreen == "A") and (e.scoreA or 0) or (e.f3k or 0)
    if sc > bestSc then bestSc = sc end
  end

  local y = 36
  for i, e in ipairs(widget.flightLog) do
    if y > h - 50 then break end
    local fn     = widget.flightCount - i + 1
    local dispSc = (widget.viewScreen == "A") and (e.scoreA or 0) or (e.f3k or 0)
    local best   = (dispSc == bestSc and bestSc > 0)

    if best then
      fillRect(sx + 2, y - 1, w - sx - 4, 44, lcd.RGB(20, 40, 20))
    end

    -- Flight badge
    local badgeC = (i == 1) and lcd.RGB(80,220,80) or lcd.RGB(50,55,65)
    fillRect(sx + 4, y, 24, 18, badgeC)
    drawTextC(sx + 7, y + 2, string.format("F%d", fn), lcd.RGB(0,0,0), SMLSIZE)

    -- Time
    local timeC = (i == 1) and C_WHITE or C_MUTED
    drawTextC(sx + 32, y, fmtTimeWhole(e.dur), timeC, 0)

    y = y + 20
    -- Alt + score
    drawTextC(sx + 4,  y, string.format("%.0fft", e.peakAlt), C_VAL, SMLSIZE)
    local scC = best and C_YELLOW or lcd.RGB(160,160,80)
    drawTextC(sx + 52, y, string.format("%.0f", dispSc), scC, SMLSIZE)

    y = y + 18
    if i < #widget.flightLog and y < h - 30 then
      drawLine2(sx + 4, y, w - 4, y, lcd.RGB(30,33,40))
      y = y + 4
    end
  end
end

-- ============================================================
--  DRAW: FLYING  (adaptive — uses LCD_W / LCD_H constants)
--
--  Layout (proportional to h):
--    y=  0-HDR       Header ribbon
--    y=HDR-CHIP_BOT  WIN + FLT chips
--    y=CHIP_BOT-ALT_BOT  PK + ALT chips
--    y=ALT_BOT-SCORE_BOT Score zone
--    y=h-HINT_H      Hint bar
--  Sidebar: right 38% of width
-- ============================================================
local function drawFlying(widget, w, h)
  local t       = now()
  local fltElap = widget.flightRunning and (t - widget.flightStart) or 0
  local winRem  = widget.countIn and widget.pickerWindow
                  or (widget.windowRunning
                     and math.max(0, widget.windowDuration - (t - widget.windowStart))
                     or  widget.pickerWindow)

  local SX    = math.floor(w * 0.62)   -- sidebar x
  local HALF  = math.floor(SX / 2)
  local P     = 8
  local HDR   = 32
  local HINT  = 22
  local BODY  = h - HDR - HINT         -- usable body height
  local CHIP_H  = math.floor(BODY * 0.32)
  local ALT_H   = math.floor(BODY * 0.22)
  local SCORE_H = math.floor(BODY * 0.32)

  local CHIP_Y  = HDR + 2
  local ALT_Y   = CHIP_Y + CHIP_H + 2
  local SCORE_Y = ALT_Y  + ALT_H  + 2
  local HINT_Y  = h - HINT

  -- Canvas
  fillRect(0, 0, w, h, C_BG)

  -- Sidebar background + divider
  fillRect(SX, 0, w - SX, h, lcd.RGB(12, 14, 20))
  drawLine2(SX, 0, SX, h, lcd.RGB(40, 45, 60))

  -- Header ribbon
  fillRect(0, 0, SX, HDR, C_HDR_BG)
  if widget.thrSimMode then
    drawTextC(P, 6, "LOW LAUNCH  [SIM]", lcd.RGB(255,100,40), MIDSIZE)
  else
    drawTextC(P, 6, "LOW LAUNCH", C_HDR_TXT, MIDSIZE)
  end
  drawTextC(P, HDR - 10, "v2.3.1", lcd.RGB(60,80,160), SMLSIZE)

  -- Sidebar header
  fillRect(SX, 0, w - SX, HDR, lcd.RGB(60, 65, 90))
  drawTextC(SX + 6, 8, "LOG", lcd.RGB(100,110,140), 0)

  -- State badge (right of header)
  local stateStr, stateCol, stateBg
  if widget.countIn then
    stateStr = "STARTING" ; stateCol = lcd.RGB(0,0,0) ; stateBg = lcd.RGB(255,200,0)
  elseif not widget.windowReady then
    stateStr = "READY"    ; stateCol = lcd.RGB(160,170,220) ; stateBg = lcd.RGB(24,28,64)
  elseif widget.flightRunning then
    stateStr = "FLIGHT"   ; stateCol = lcd.RGB(0,0,0) ; stateBg = lcd.RGB(60,200,80)
  else
    stateStr = "WINDOW"   ; stateCol = lcd.RGB(0,0,0) ; stateBg = lcd.RGB(60,140,255)
  end
  local bw = #stateStr * 7 + 12
  local bx = SX - bw - 6
  fillRect(bx, 4, bw, 22, stateBg)
  drawTextC(bx + 6, 6, stateStr, stateCol, SMLSIZE)

  -- ── Count-in screen ────────────────────────────────────────
  if widget.countIn then
    local beepsLeft = math.max(0, COUNT_IN_SECS - math.floor(t - widget.countInStart))
    -- WIN chip
    fillRect(P, CHIP_Y, HALF - P - 2, CHIP_H, lcd.RGB(14, 18, 36))
    fillRect(P, CHIP_Y, 3, CHIP_H, C_VAL)
    drawTextC(P + 8, CHIP_Y + 2, "WINDOW", C_LABEL, SMLSIZE)
    local winC = winRem<=30 and C_RED or winRem<=60 and C_ORANGE or C_VAL
    drawTextC(P + 8, CHIP_Y + 14, fmtTimeWhole(winRem), winC, MIDSIZE)
    -- Countdown box
    fillRect(HALF + 2, CHIP_Y, SX - HALF - P - 2, CHIP_H + ALT_H + 2, lcd.RGB(24,16,8))
    drawTextC(HALF + 2, CHIP_Y, string.rep(" ", SX-HALF), lcd.RGB(255,200,0), 0)
    local cs = tostring(beepsLeft)
    drawTextC(HALF + (SX-HALF)/2 - #cs*12, CHIP_Y + CHIP_H/2 - 16, cs, lcd.RGB(255,220,0), DBLSIZE)
    -- Hint
    fillRect(0, HINT_Y, SX, HINT, lcd.RGB(12,14,22))
    drawLine2(0, HINT_Y, SX, HINT_Y, lcd.RGB(28,32,46))
    drawTextC(P, HINT_Y + 4, "Wait for long beep...", C_DIM, SMLSIZE)
    drawSidebar(widget, SX, w, h)
    return
  end

  -- ── WIN + FLT chips ────────────────────────────────────────
  local winC = winRem<=30 and C_RED or winRem<=60 and C_ORANGE or C_VAL
  local fltC = widget.flightRunning and C_GREEN or C_DIM
  if widget.flightRunning and fltElap > widget.maxFlightTime - 10 then fltC = C_ORANGE end

  -- WIN
  fillRect(P, CHIP_Y, HALF - P - 2, CHIP_H, lcd.RGB(12,16,30))
  fillRect(P, CHIP_Y, 3, CHIP_H, winC)
  drawTextC(P + 8, CHIP_Y + 2,  "WINDOW",              C_LABEL, SMLSIZE)
  drawTextC(P + 8, CHIP_Y + 14, fmtTimeWhole(winRem),  winC,    MIDSIZE)

  -- FLT
  fillRect(HALF + 2, CHIP_Y, SX - HALF - P - 2, CHIP_H, lcd.RGB(12,18,14))
  fillRect(HALF + 2, CHIP_Y, 3, CHIP_H, fltC)
  drawTextC(HALF + 10, CHIP_Y + 2,  "FLIGHT",             lcd.RGB(50,80,55), SMLSIZE)
  drawTextC(HALF + 10, CHIP_Y + 14, fmtTimeWhole(fltElap), fltC,             MIDSIZE)

  -- separator
  drawLine2(P, ALT_Y - 1, SX - P, ALT_Y - 1, lcd.RGB(24,27,38))

  -- ── PK + ALT chips ─────────────────────────────────────────
  local liveAlt = getRelAlt(widget)
  local altC    = widget.thrSimMode and lcd.RGB(255,120,40) or C_VAL

  if widget.swPressed then
    local n = #widget.altBaseSamples
    fillRect(P, ALT_Y, SX - P*2, ALT_H, lcd.RGB(36,28,8))
    fillRect(P, ALT_Y, 3, ALT_H, lcd.RGB(255,200,0))
    drawTextC(P + 8, ALT_Y + 2,  "AVERAGING BASELINE",           lcd.RGB(140,110,30), SMLSIZE)
    drawTextC(P + 8, ALT_Y + 14, string.format("%d samples", n), lcd.RGB(255,200,0),  MIDSIZE)
  elseif widget.altFrozen or widget.altMonitoring then
    -- LAUNCH HT (left)
    fillRect(P, ALT_Y, HALF - P - 2, ALT_H, lcd.RGB(8,18,34))
    fillRect(P, ALT_Y, 3, ALT_H, lcd.RGB(40,120,200))
    drawTextC(P + 8, ALT_Y + 2,  "LAUNCH HT",                           lcd.RGB(50,90,150), SMLSIZE)
    drawTextC(P + 8, ALT_Y + 14, string.format("%.0f ft", widget.peak3), C_VAL,              MIDSIZE)
    -- ALT (right)
    fillRect(HALF + 2, ALT_Y, SX - HALF - P - 2, ALT_H, lcd.RGB(8,18,24))
    fillRect(HALF + 2, ALT_Y, 3, ALT_H, altC)
    drawTextC(HALF + 10, ALT_Y + 2,  "ALTITUDE",                         lcd.RGB(50,90,90), SMLSIZE)
    drawTextC(HALF + 10, ALT_Y + 14, string.format("%.0f ft", liveAlt),  altC,              MIDSIZE)
  else
    fillRect(P, ALT_Y, SX - P*2, ALT_H, lcd.RGB(8,18,24))
    fillRect(P, ALT_Y, 3, ALT_H, altC)
    drawTextC(P + 8, ALT_Y + 2,  "ALTITUDE",                        lcd.RGB(50,90,90), SMLSIZE)
    drawTextC(P + 8, ALT_Y + 14, string.format("%.0f ft", liveAlt), altC,              MIDSIZE)
  end

  -- separator
  drawLine2(P, SCORE_Y - 1, SX - P, SCORE_Y - 1, lcd.RGB(24,27,38))

  -- ── Score zone ─────────────────────────────────────────────
  local isA = (widget.viewScreen == "A")
  local liveSc = nil
  if widget.flightRunning and widget.altFrozen then
    liveSc = isA and (fltElap - widget.peak3)
                 or  calcScore(widget, fltElap, widget.peak3)
  end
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
    -- THIS FLIGHT (left)
    fillRect(P, SCORE_Y, HALF - P - 2, SCORE_H, lcd.RGB(8,28,12))
    fillRect(P, SCORE_Y, 3, SCORE_H, lcd.RGB(40,180,60))
    drawTextC(P + 8, SCORE_Y + 2,  fltLabel,                         lcd.RGB(40,110,50), SMLSIZE)
    drawTextC(P + 8, SCORE_Y + 14, string.format("%.0f", liveSc or 0), lcd.RGB(80,220,80), MIDSIZE)
    -- ROUND (right)
    fillRect(HALF + 2, SCORE_Y, SX - HALF - P - 2, SCORE_H, lcd.RGB(18,16,6))
    fillRect(HALF + 2, SCORE_Y, 3, SCORE_H, lcd.RGB(220,180,40))
    drawTextC(HALF + 10, SCORE_Y + 2,  rndLabel,                          lcd.RGB(110,90,25),  SMLSIZE)
    drawTextC(HALF + 10, SCORE_Y + 14, string.format("%.0f", liveRnd),    C_SCORE,             MIDSIZE)
  else
    -- ROUND full width
    fillRect(P, SCORE_Y, SX - P*2, SCORE_H, lcd.RGB(18,16,6))
    fillRect(P, SCORE_Y, 3, SCORE_H, lcd.RGB(220,180,40))
    drawTextC(P + 8, SCORE_Y + 2,  rndLabel,                       lcd.RGB(110,90,25), SMLSIZE)
    drawTextC(P + 8, SCORE_Y + 14, string.format("%.0f", liveRnd), C_SCORE,            MIDSIZE)
  end

  -- ── Hint bar ───────────────────────────────────────────────
  fillRect(0, HINT_Y, SX, HINT, lcd.RGB(12,14,22))
  drawLine2(0, HINT_Y, SX, HINT_Y, lcd.RGB(28,32,46))
  local hint
  if not widget.windowReady and not widget.countIn then
    hint = "SW/ENT=open win   EXIT=menu"
  elseif widget.flightRunning then
    hint = "SW=stop   ENT\xc3\x97\xc3\x972=A/B   EXIT=end"
  else
    hint = "SW=start  ENT\xc3\x97\xc3\x972=A/B   EXIT=end"
  end
  drawTextC(P, HINT_Y + 4, hint, C_DIM, SMLSIZE)

  -- Sidebar
  drawSidebar(widget, SX, w, h)
end

-- ============================================================
--  DRAW: RESULTS
-- ============================================================
local function drawResults(widget, w, h)
  drawHdr(w, "ROUND COMPLETE")

  local y = 36
  local sumA = widget.totalA
  local avgB = widget.flightCount > 0 and widget.totalF3K / widget.flightCount or 0
  local s = string.format("Avg B: %s   (Sum A: %s)", fmtScore(avgB), fmtScore(sumA))
  fillRect(4, y, w - 8, 28, lcd.RGB(40,40,20))
  drawTextC(8, y + 4, s, C_YELLOW, 0)
  y = y + 32

  drawTextC(4, y, string.format(
    "Window: %s   Max flt: %s   Flights: %d",
    fmtTimeWhole(widget.windowDuration),
    fmtTimeWhole(widget.maxFlightTime),
    widget.flightCount), C_MUTED, SMLSIZE)
  y = y + 18

  if #widget.flightLog > 0 then
    drawTextC(4, y, "Flight log:", lcd.RGB(150,200,150), SMLSIZE)
    y = y + 16
    for i, e in ipairs(widget.flightLog) do
      if y > h - 24 then break end
      local fn = widget.flightCount - i + 1
      local s2 = string.format("  F%d %s  %.0fft  %s  (%s)",
        fn, fmtTimeTenths(e.dur), e.peakAlt,
        fmtScore(e.f3k or 0), fmtScore(e.scoreA or 0))
      drawTextC(4, y, s2, C_WHITE, SMLSIZE)
      y = y + 16
    end
  end

  drawTextC(4, h - 18, "ENTER=next round   EXIT=new setup", C_MUTED, SMLSIZE)
end

-- ============================================================
--  WIDGET CALLBACKS
-- ============================================================
local function create(zone, options)
  local w = {
    -- Screen
    screen          = "DETECT",
    -- Switch detection
    swName          = "",
    swId            = -1,
    swIds           = {},
    swLastVals      = {},
    swDetected      = false,
    swDetectMsg     = "Hold your launch switch,",
    swDetectMsg2    = "then release it.",
    manualIdx       = 1,
    manualMode      = false,
    -- Picker
    pickerStep      = 1,
    pickerWindow    = LL_DEFAULT,
    pickerMaxFlight = LL_DEFAULT,
    -- Window / flight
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
    viewScreen      = "B",
    lastSwVal       = 0,
    swPressed       = false,
    exitRequested   = false,
    -- Baseline
    altBaseline        = 0,
    altBaseSamples     = {},
    altBaseSampleStart = 0,
    -- Peak altitude
    peak1           = 0,
    peak2           = 0,
    peak3           = 0,
    altMonitoring   = false,
    altMonitorStart = 0,
    altFrozen       = false,
    -- Alarms / callouts
    alarm60fired    = false,
    alarm30fired    = false,
    fltCallout30    = false,
    fltCallout10    = false,
    fltCallout5     = false,
    fltCallout4     = false,
    fltCallout3     = false,
    fltCallout2     = false,
    fltCallout1     = false,
    -- Alt sensor
    altId           = -1,
    altName         = DEFAULT_ALT,
    altManualMode   = false,
    altManualIdx    = 1,
    altFoundName    = "",
    altUnitCode     = -1,
    altScaleFactor  = 1.0,
    thrSimMode      = false,
    altUnitChecked  = false,
    altUnitPrompt   = false,
    -- Source init flag
    sourcesReady    = false,
    -- Double-click guard for A/B toggle (centiseconds via getTime)
    enterLastTime   = 0,
  }
  return w
end

local function update(widget, options)
  -- No configurable options; kept for API compliance
end

-- background(): called when widget is not in focus / screen off
local function background(widget)
  updateTimers(widget)
end

-- refresh(): called every frame when widget is visible; also receives events
local function refresh(widget, event, touchState)
  -- Source init: resolve switch and alt field IDs once
  if not widget.sourcesReady then
    widget.altFoundName = scanAltSensors(widget)
    for i = 1, #SWITCH_LIST do
      local info = getFieldInfo(SWITCH_LIST[i])
      if info then
        widget.swIds[i]      = info.id
        widget.swLastVals[i] = getValue(info.id) or 0
      else
        widget.swIds[i]      = -1
        widget.swLastVals[i] = 0
      end
    end
    widget.sourcesReady = true
  end

  -- Screen auto-advances
  if widget.screen == "DETECT" and widget.swDetected then
    widget.screen        = "DETECT_ALT"
    widget.altFoundName  = scanAltSensors(widget)
    widget.altManualMode = false
    widget.altManualIdx  = 1
  end
  if widget.screen == "DETECT_ALT" and widget.altDetected then
    widget.screen = widget.altUnitPrompt and "UNIT_PROMPT" or "PICKER"
  end
  if widget.screen == "UNIT_PROMPT" and widget.altUnitChecked then
    widget.screen = "PICKER"
  end

  updateTimers(widget)

  -- ── EVENT HANDLING ────────────────────────────────────────
  if event ~= 0 then
    if widget.screen == "DETECT" then
      if not widget.manualMode then
        if event == EVT_UP or event == EVT_DN then
          widget.manualMode = true
          widget.manualIdx  = 1
        elseif event == EVT_ENTER_BRK then
          confirmSwitch(widget, DEFAULT_SW_IDX)
        end
      else
        if event == EVT_UP or event == EVT_UP_REPT then
          widget.manualIdx = math.max(1, widget.manualIdx - 1)
        elseif event == EVT_DN or event == EVT_DN_REPT then
          widget.manualIdx = math.min(#SWITCH_LIST, widget.manualIdx + 1)
        elseif event == EVT_ENTER_BRK then
          confirmSwitch(widget, widget.manualIdx)
        elseif event == EVT_EXIT_BRK then
          widget.manualMode = false
        end
      end

    elseif widget.screen == "DETECT_ALT" then
      if not widget.altManualMode then
        if event == EVT_UP or event == EVT_DN then
          widget.altManualMode = true
          widget.altManualIdx  = 1
        elseif event == EVT_ENTER_BRK then
          local name = widget.altFoundName ~= "" and widget.altFoundName or DEFAULT_ALT
          confirmAlt(widget, name)
        elseif event == EVT_EXIT_BRK then
          widget.screen       = "DETECT"
          widget.swDetected   = false
          widget.manualMode   = false
          widget.swDetectMsg  = "Hold your launch switch,"
          widget.swDetectMsg2 = "then release it."
          for i = 1, #SWITCH_LIST do
            local info = getFieldInfo(SWITCH_LIST[i])
            widget.swLastVals[i] = info and getValue(info.id) or 0
          end
        end
      else
        if event == EVT_UP or event == EVT_UP_REPT then
          widget.altManualIdx = math.max(1, widget.altManualIdx - 1)
        elseif event == EVT_DN or event == EVT_DN_REPT then
          widget.altManualIdx = math.min(#ALT_SCAN_LIST, widget.altManualIdx + 1)
        elseif event == EVT_ENTER_BRK then
          confirmAlt(widget, ALT_SCAN_LIST[widget.altManualIdx])
        elseif event == EVT_EXIT_BRK then
          widget.altManualMode = false
        end
      end

    elseif widget.screen == "UNIT_PROMPT" then
      if event == EVT_ENTER_BRK then
        widget.altScaleFactor = ALT_SCALE_M
        widget.altUnitChecked = true
        beepShort()
      elseif event == EVT_EXIT_BRK then
        widget.altScaleFactor = 1.0
        widget.altUnitChecked = true
        beepShort()
      end

    elseif widget.screen == "PICKER" then
      if event == EVT_UP or event == EVT_UP_REPT then
        if widget.pickerStep == 1 then
          widget.pickerWindow    = math.min(LL_MAX, widget.pickerWindow    + PICKER_STEP)
        else
          widget.pickerMaxFlight = math.min(LL_MAX, widget.pickerMaxFlight + PICKER_STEP)
        end
      elseif event == EVT_DN or event == EVT_DN_REPT then
        if widget.pickerStep == 1 then
          widget.pickerWindow    = math.max(LL_MIN, widget.pickerWindow    - PICKER_STEP)
        else
          widget.pickerMaxFlight = math.max(LL_MIN, widget.pickerMaxFlight - PICKER_STEP)
        end
      elseif event == EVT_ENTER_BRK then
        if widget.pickerStep == 1 then
          widget.pickerMaxFlight = math.min(widget.pickerWindow, LL_DEFAULT)
          widget.pickerStep = 2
        else
          startTask(widget)
        end
      elseif event == EVT_EXIT_BRK then
        if widget.pickerStep == 2 then
          widget.pickerStep = 1
        else
          if widget.altUnitPrompt then
            widget.screen         = "UNIT_PROMPT"
            widget.altUnitChecked = false
          else
            widget.screen        = "DETECT_ALT"
            widget.altDetected   = false
            widget.altManualMode = false
            widget.altFoundName  = scanAltSensors(widget)
          end
        end
      end

    elseif widget.screen == "FLYING" then
      if event == EVT_ENTER_BRK then
        if not widget.windowReady and not widget.countIn then
          openWindow(widget)
          widget.enterLastTime = 0
        else
          -- Double-click guard for A/B toggle (getTime() = centiseconds)
          local t = getTime()
          if t - widget.enterLastTime <= 50 then   -- 50 cs = 500 ms
            widget.viewScreen    = (widget.viewScreen == "A") and "B" or "A"
            beepShort()
            widget.enterLastTime = 0
          else
            widget.enterLastTime = t
          end
        end
      elseif event == EVT_EXIT_BRK then
        widget.exitRequested = true
      end

    elseif widget.screen == "RESULTS" then
      if event == EVT_ENTER_BRK then
        nextRound(widget)
      elseif event == EVT_EXIT_BRK then
        startPicker(widget)
      end
    end
  end

  -- ── DRAW ─────────────────────────────────────────────────
  -- EdgeTX: use LCD_W / LCD_H constants (lcd.getWindowSize() is ETHOS only)
  local w, h = LCD_W, LCD_H
  fillRect(0, 0, w, h, C_BG)
  if     widget.screen == "DETECT"      then drawDetect(widget, w, h)
  elseif widget.screen == "DETECT_ALT"  then drawDetectAlt(widget, w, h)
  elseif widget.screen == "UNIT_PROMPT" then drawUnitPrompt(widget, w, h)
  elseif widget.screen == "PICKER"      then drawPicker(widget, w, h)
  elseif widget.screen == "FLYING"      then drawFlying(widget, w, h)
  elseif widget.screen == "RESULTS"     then drawResults(widget, w, h)
  end
end

-- ============================================================
--  WIDGET REGISTRATION  (EdgeTX widget API)
-- ============================================================
return {
  name       = "LLScore",
  options    = {},
  create     = create,
  update     = update,
  refresh    = refresh,
  background = background,
}
