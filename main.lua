---- ######################################################################
---- Exp/Weight + Stab Gain Live  (Ethos dashboard widget)
----
---- Combines a live Aileron/Elevator/Rudder Expo+Weight editor with live
---- STAB1 Rate Gain and Auto-Level Gain/Offset control over S.Port
---- telemetry, in ONE registerWidget dashboard tile. A tab bar across
---- the top switches between five pages with a touch tap:
----   EXPO           - live Expo value per channel, with a small
----                    response-curve preview graph next to the
----                    percentage
----   WEIGHT         - live mixer Weight value per channel, same
----                    layout as EXPO
----   STABILIZATION  - live Stab 1 Rate Gain (mirrored to Stab 2)
----   SELF LEVEL     - live Auto-Level Gain; tap the tab again to flip
----                    to OFFSET (shares one tab slot with OFFSET)
----
---- HOW VALUES REACH THE MODEL:
----   - EXPO/WEIGHT write directly into six Vars (created manually
----     under Model > Vars - see "One-time setup" below), which are
----     then assigned as the source for the matching mix field. No Lua
----     source/curve management is needed on the model side.
----   - STABILIZATION/SELF LEVEL read and write the stabilizer
----     receiver's registers live over S.Port (sport.getSensor), gated
----     by a LIVE WRITE arm switch that auto-disarms on telemetry loss.
----
---- TOUCH MODEL (dashboard widget, not a system tool):
----   Ethos treats an unclaimed tap on a widget as "open the options
----   page" (this widget's configure() callback - the Var slot mapping
----   editor). Every tab/cell/button here claims its own touch zone and
----   returns true so it's never mistaken for one of those unclaimed
----   taps; everything else (margins, footer, etc.) is left unclaimed
----   on purpose so there's still a way to reach the options page
----   without a dedicated on-screen button. TOUCH_START only ARMS a
----   zone (for the pressed highlight and the hold-to-repeat timing
----   read in wakeup()); the actual value change is applied on
----   TOUCH_END unless a hold already repeated it - a value change
----   applied directly on TOUCH_START was found not to register
----   reliably on hardware for widgets (unlike system tools).
----
---- One-time setup
----   1. Copy this folder to  radio/scripts/RatesExpStb/
----   2. Add this widget to a dashboard layout (Ethos does not need an
----      icon for widgets, unlike system tools).
----   3. Models > Vars - create ONE Var, then use Clone (not "Add new
----      Var" six times - clone is the confirmed-needed-for-consistency
----      method) to make the other five. Name them exactly:
----        Aileron Expo   Elevator Expo   Rudder Expo    (expo, 0-100)
----        Aileron Rates  Elevator Rates  Rudder Rates   (mixer weight, 0-100)
----   4. Models > Mixes, per channel, long-press each field's value to
----      open the source picker and select the matching Var:
----        Curve (Expo value) -> Aileron Expo  / Elevator Expo  / Rudder Expo
----        Weight              -> Aileron Rates / Elevator Rates / Rudder Rates
----      The Var must exist (step 3) BEFORE this option is selectable -
----      if no Vars exist yet, "Var" won't even appear as a source type
----      in the picker.
----   5. Open this widget's options page (tap anywhere outside the tab
----      bar/cells) to map each slot to its Var if the default names
----      don't match.
----
---- DESIGN DECISIONS (flag for review / easy to flip if you want it
---- different):
----   1. Background wakeup work for ALL FIVE pages runs every cycle
----      regardless of which page is currently shown, so switching
----      pages never shows a stale "loading..." - telemetry polling and
----      Var writes stay current even while a different page is on
----      screen. This is safe because edits can only originate from a
----      page's own drawn touch zones, and a hidden page's zones are
----      never in the active hit-test list.
----   2. Switching pages immediately clears any in-progress
----      press/auto-repeat state, so a held edit can never bleed across
----      the tab switch.
----   3. Expo/Weight values, the Stab sensor cache, and LIVE WRITE arm
----      state all persist independently of which page is active -
----      flipping tabs is purely a display/touch-routing change, not a
----      reset.
---- ######################################################################

local VERSION = "1.0.0"

-- =====================================================================
-- Minimum usable size - dashboard widgets can be dropped into small
-- zones, unlike a system tool which was always full screen. Below this,
-- show a "full screen only" notice instead of a cramped, mis-tappable
-- layout (same idiom as the PFD widget in this project). Bumped up from
-- the original 3-tab/2-column layout's minimum - a 3-column layout with
-- a graph AND an arrow/value box per column needs more room to stay
-- legible than the old shared 2-column page did.
-- =====================================================================
local MIN_W, MIN_H = 560, 280

-- =====================================================================
-- Page state - layout modeled on the ExpStbV3.8 system-tool version:
-- EXPO and WEIGHT split onto their own full-width pages (was one shared
-- two-column page), and SELF LEVEL splits into GAIN/OFFSET sharing one
-- tab slot (toggled by re-tapping it), instead of one page showing both
-- stacked. Unlike V3.8 (which dropped the per-channel response-curve
-- graph to keep each cell the single dominant element), this version
-- keeps the graph - see egPaintSingle.
-- =====================================================================
local PAGE_EXPO         = 1
local PAGE_WEIGHT       = 2
local PAGE_LEVEL_GAIN   = 3
local PAGE_LEVEL_OFFSET = 4
local PAGE_RATE         = 5
local TAB_H             = 56  -- taller tap target for the 4-tab bar

-- True for either split Exp/Weight page - both use the widget.cells
-- touch-routing path (see event()/wakeup()), as opposed to the SELF
-- LEVEL / STABILIZATION pages which use widget.sgZones/cellRects.
local function isEgPage(page)
    return page == PAGE_EXPO or page == PAGE_WEIGHT
end

-- True for either SELF LEVEL sub-page (GAIN/OFFSET) - these share one
-- tab slot (see drawTabBar), toggled by tapping it again while already
-- on one of them.
local function isLevelPage(page)
    return page == PAGE_LEVEL_GAIN or page == PAGE_LEVEL_OFFSET
end

-- True for any of the three S.Port-driven gain-cell pages (the two Level
-- sub-pages plus STABILIZATION) - these share the sgZones/cellRects
-- touch-routing path.
local function isSgPage(page)
    return isLevelPage(page) or page == PAGE_RATE
end

-- Category 17 = user Variables. No named constant exists in the Ethos API
-- for this category (confirmed absent from the KB constant list and via
-- runtime probe of all 20 documented CATEGORY_* values); discovered via
-- s:category() on a known Var source. Declared here so both egResolveVars
-- and stgEnsureVars (defined later) are in scope.
local CATEGORY_VARIABLE = 17

-- =====================================================================
-- Tab-bar-only colors (kept fully separate from each page's own
-- palette so neither page's look-and-feel changes at all)
-- =====================================================================
local TAB_BG          = lcd.RGB( 18,  18,  18)
local TAB_PANEL       = lcd.RGB( 26,  26,  26)
local TAB_BORDER      = lcd.RGB( 70,  70,  70)
local TAB_TEXT        = lcd.RGB(150, 150, 150)
local TAB_TEXT_ACTIVE = lcd.RGB( 18,  18,  18)
local TAB_EXPO_COL         = lcd.RGB(  0, 190, 220)  -- matches EG_EXPO_COL
local TAB_WEIGHT_COL       = lcd.RGB( 60, 210, 110)  -- matches EG_WEIGHT_COL
local TAB_LEVEL_GAIN_COL   = lcd.RGB( 60, 150, 255)  -- matches SG_AUTO_COL
local TAB_LEVEL_OFFSET_COL = lcd.RGB(190,  90, 230)  -- matches SG_OFFSET_COL
local TAB_RATE_COL         = lcd.RGB(255, 165,  40)

local function drawTabBtn(x, y, w, h, label, active, accentCol)
    lcd.color(active and accentCol or TAB_PANEL)
    lcd.drawFilledRectangle(x, y, w, h)
    lcd.color(TAB_BORDER)
    lcd.drawRectangle(x, y, w, h)
    lcd.color(active and TAB_TEXT_ACTIVE or TAB_TEXT)
    -- Auto-shrink so "STABILIZATION" (longest label) still fits at
    -- narrower tab widths, same fit-the-biggest-font pattern used for
    -- the value cells elsewhere in this file.
    for _, f in ipairs({ FONT_S, FONT_XS, FONT_XXS }) do
        lcd.font(f)
        local tw, th = lcd.getTextSize(label)
        if tw <= w - 8 then
            lcd.drawText(x + math.floor((w - tw) / 2), y + math.floor((h - th) / 2), label)
            break
        end
    end
end

-- One shared footer - same position (bottom, centered), style
-- (FONT_XXS, gray), and text - used by all five pages, so there's a
-- single version stamp read consistently everywhere instead of the old
-- EG-footer / SG-header-version split (SG_VERSION removed entirely).
local FOOTER_H    = 16
local FOOTER_GRAY = lcd.RGB(150, 150, 150)

local function drawFooter(ox, oy, w, h)
    lcd.font(FONT_XXS)
    lcd.color(FOOTER_GRAY)
    local text = "TAP top = increase  |  TAP bottom = decrease   v" .. VERSION
    local tw = lcd.getTextSize(text)
    lcd.drawText(ox + math.floor((w - tw) / 2), oy + h - FOOTER_H + 3, text)
end

-- =====================================================================
-- =====================================================================
--  EXP/GAIN PAGE  (ported from mainExpGn.lua - all names prefixed eg/EG_)
-- =====================================================================
-- =====================================================================

local egState = {
    expo   = { 40, 40, 40 },
    weight = { 100, 100, 100 },
}

-- Var names (created manually on the radio, Model > Vars - see header
-- setup notes; clone from the first one rather than creating each
-- independently, per the confirmed-needed-for-consistency finding).
-- Var names can exceed 7 chars (KB F7a) so these are spelled out in
-- full, human-readable "Channel Parameter" form - no "VAR" suffix or
-- abbreviation, per request.
local EG_EXPO_VAR_NAMES = { "Aileron Expo",  "Elevator Expo",  "Rudder Expo"  }
local EG_WEIGHT_VAR_NAMES = { "Aileron Rates", "Elevator Rates", "Rudder Rates" }
local EG_ROW_LABELS     = { "AILERON",    "ELEVATOR",   "RUDDER"     }

local EG_EXPO_MIN, EG_EXPO_MAX = 0, 100
local EG_WEIGHT_MIN, EG_WEIGHT_MAX = 0, 100

-- Colors (unchanged from mainExpGn.lua, just renamed/prefixed)
local EG_DARK       = lcd.RGB( 22,  22,  22)
local EG_DIM        = lcd.RGB( 70,  70,  70)
local EG_GRAY       = lcd.RGB(140, 140, 140)
local EG_WHITE      = lcd.RGB(255, 255, 255)
local EG_GRAPH_BG   = lcd.RGB( 16,  16,  16)
local EG_AXIS_COL   = lcd.RGB( 48,  48,  48)

local EG_EXPO_COL = lcd.RGB(  0, 190, 220)
local EG_WEIGHT_COL = lcd.RGB( 60, 210, 110)

local EG_ROW_COLORS = {
    lcd.RGB(255, 165,  40),
    lcd.RGB( 60, 150, 255),
    lcd.RGB( 50, 215, 120),
}

-- -----------------------------------------------------------------------
-- Var helpers - replaces direct curve-object manipulation entirely. No
-- more model.createCurve()/cv:exponent() from Lua, and no more ExpGnSrc
-- companion source script. The 6 Vars below are created ONCE, manually,
-- on the radio (Model > Vars), then long-press-assigned as the source
-- for each channel's Expo curve value and Weight field (Models > Mixes).
-- Both Vars and Lua sources are valid picks there - Vars win here
-- because writing one from this same file needs no companion script,
-- no Models > Lua enable step, and no _G sharing between scripts.
--
-- ASSUMPTION FLAGGED FOR BENCH CHECK: this writes the raw 0-100 percent
-- straight into the Var, with no /1024 scaling (unlike a registerSource
-- Lua source, which needs that per KB E16). If the radio's Expo/Weight
-- fields show a value 1024x off from what's set in the editor, that
-- scaling assumption is wrong and needs a conversion factor added.
-- -----------------------------------------------------------------------
local egExpoVarSrcs     = { nil, nil, nil }
local egWeightVarSrcs     = { nil, nil, nil }
local egExpoVarLastSent = { nil, nil, nil }
local egWeightVarLastSent = { nil, nil, nil }
local egExpoLoaded      = { false, false, false }
local egWeightLoaded      = { false, false, false }

local function egResolveVars()
    for i = 1, 3 do
        if not egExpoVarSrcs[i] then
            local ok, s = pcall(system.getSource, { name = EG_EXPO_VAR_NAMES[i] })
            if ok and s then
                local cok, cat = pcall(function() return s:category() end)
                if cok and cat == CATEGORY_VARIABLE then egExpoVarSrcs[i] = s end
            end
        end
        if not egWeightVarSrcs[i] then
            local ok, s = pcall(system.getSource, { name = EG_WEIGHT_VAR_NAMES[i] })
            if ok and s then
                local cok, cat = pcall(function() return s:category() end)
                if cok and cat == CATEGORY_VARIABLE then egWeightVarSrcs[i] = s end
            end
        end
    end
end

-- -----------------------------------------------------------------------
-- Cell helpers - each split page (EXPO or WEIGHT) has exactly one value
-- column, so a cell index is simply the row (1-3); column is determined
-- by which page is active.
-- -----------------------------------------------------------------------
local function egColForPage(page)
    return page == PAGE_EXPO and 1 or 2
end

local function egGetValue(row, col)
    return col == 1 and egState.expo[row] or egState.weight[row]
end

local function egSetValue(widget, row, col, v)
    if col == 1 then
        v = math.max(EG_EXPO_MIN, math.min(EG_EXPO_MAX, v))
        egState.expo[row] = v
    else
        v = math.max(EG_WEIGHT_MIN, math.min(EG_WEIGHT_MAX, v))
        egState.weight[row] = v
    end
    -- No storage.write/_G needed any more - the Var persists natively,
    -- and egWakeupTick pushes the new value to it on the next cycle.
end

-- -----------------------------------------------------------------------
-- Graph drawing
-- -----------------------------------------------------------------------
local EG_STICK_NAMES = {
    { "Ailerons",  "Aileron",  "Ail",  "AIL"  },
    { "Elevator",  "Ele",      "Elev", "ELE"  },
    { "Rudder",    "Rud",      "RUD"          },
}
local egStickSrcs = { nil, nil, nil }

local function egResolveSticks()
    for _, i in ipairs({ 1, 3 }) do
        if not egStickSrcs[i] then
            for _, name in ipairs(EG_STICK_NAMES[i]) do
                local ok, s = pcall(system.getSource, { name = name })
                if ok and s then egStickSrcs[i] = s; break end
            end
        end
    end
    -- Elevator: name lookup hits a channel output on this radio, so use
    -- CATEGORY_ANALOG member 1 directly. CONFIRMED ON HARDWARE (X18RS,
    -- Mode 2): member=1 is the elevator stick; member=2 (the original
    -- mainExpGn.lua assumption, never actually hardware-verified) is
    -- throttle - same ±1024 range, wrong axis.
    if not egStickSrcs[2] then
        local ok, s = pcall(system.getSource,
                            { category = CATEGORY_ANALOG, member = 1 })
        if ok and s then
            egStickSrcs[2] = s
        else
            for _, name in ipairs(EG_STICK_NAMES[2]) do
                local ok2, s2 = pcall(system.getSource, { name = name })
                if ok2 and s2 then egStickSrcs[2] = s2; break end
            end
        end
    end
end

-- Draw the response curve in Ethos Mix graph style.
local function egDrawGraph(x, y, gw, gh, expoVal, weightVal, rowIdx)
    local pad   = 3
    local gx    = x + pad
    local gy    = y + pad
    local gcw   = gw - pad * 2
    local gch   = gh - pad * 2
    local midX  = x + math.floor(gw / 2)
    local midY  = y + math.floor(gh / 2)
    local halfH = math.floor(gch / 2)

    lcd.color(EG_GRAPH_BG)
    lcd.drawFilledRectangle(x, y, gw, gh)

    lcd.setClipping(x + 1, y + 1, gw - 2, gh - 2)

    local gridCol = lcd.RGB(55, 55, 55)
    lcd.color(gridCol)
    lcd.drawLine(x + math.floor(gw * 0.25), gy, x + math.floor(gw * 0.25), gy + gch)
    lcd.drawLine(x + math.floor(gw * 0.75), gy, x + math.floor(gw * 0.75), gy + gch)
    lcd.drawLine(gx, y + math.floor(gh * 0.25), gx + gcw, y + math.floor(gh * 0.25))
    lcd.drawLine(gx, y + math.floor(gh * 0.75), gx + gcw, y + math.floor(gh * 0.75))

    lcd.color(EG_AXIS_COL)
    lcd.drawLine(gx, midY, gx + gcw, midY)
    lcd.drawLine(midX, gy, midX, gy + gch)

    local e        = expoVal / 100
    local weightFrac = weightVal  / 100
    lcd.color(lcd.RGB(220, 50, 50))
    local STEP = 2
    local prevSX, prevSY
    for px = 0, gcw, STEP do
        local nx = (px / gcw) * 2 - 1
        local ny = (nx * (1 - e) + nx * (nx * nx) * e) * weightFrac
        local sx = gx + px
        local sy = midY - math.floor(ny * halfH)
        if prevSX then lcd.drawLine(prevSX, prevSY, sx, sy) end
        prevSX, prevSY = sx, sy
    end

    local stickX = midX
    local norm   = 0
    if egStickSrcs[rowIdx] then
        local ok, sv = pcall(function() return egStickSrcs[rowIdx]:value() end)
        if ok and type(sv) == "number" then
            norm   = math.max(-1, math.min(1, sv / 1024))
            stickX = gx + math.floor((norm + 1) / 2 * gcw)
        end
    end
    lcd.color(lcd.RGB(60, 140, 255))
    lcd.drawLine(stickX, gy, stickX, gy + gch)

    local ny   = (norm * (1 - e) + norm * (norm * norm) * e) * weightFrac
    local dotY = midY - math.floor(ny * halfH)
    lcd.color(EG_WHITE)
    lcd.drawFilledCircle(stickX, dotY, 2)

    lcd.setClipping()

    lcd.color(EG_WHITE)
    lcd.drawRectangle(x, y, gw, gh)
end

-- -----------------------------------------------------------------------
-- Lifecycle pieces (called from the merged create/wakeup/close below)
-- -----------------------------------------------------------------------
local function egInit(widget)
    widget.cells = {}
    -- egLoaded tracking moved to per-Var egExpoLoaded/egWeightLoaded arrays
    -- (module-level, alongside the other Var-tracking tables) - see
    -- egWakeupTick for why this can't be a single all-or-nothing flag.
end

local function egWakeupTick(widget)
    egResolveSticks()
    egResolveVars()

    -- Read each Var every tick. On the first successful read, seed egState
    -- (same as before). On subsequent reads, if the value coming back
    -- differs from what we last wrote AND we have no pending local edit
    -- (egLastSent == egState), it means the active switch position changed
    -- and we must sync egState to the newly active value.
    for i = 1, 3 do
        if egExpoVarSrcs[i] then
            local ok, v = pcall(function() return egExpoVarSrcs[i]:value() end)
            if ok and type(v) == "number" then
                v = math.floor(v + 0.5)
                if not egExpoLoaded[i] then
                    egState.expo[i]      = v
                    egExpoVarLastSent[i] = v
                    egExpoLoaded[i]      = true
                elseif egExpoVarLastSent[i] == egState.expo[i] and v ~= egState.expo[i] then
                    egState.expo[i]      = v
                    egExpoVarLastSent[i] = v
                end
            end
        end
        if egWeightVarSrcs[i] then
            local ok, v = pcall(function() return egWeightVarSrcs[i]:value() end)
            if ok and type(v) == "number" then
                v = math.floor(v + 0.5)
                if not egWeightLoaded[i] then
                    egState.weight[i]      = v
                    egWeightVarLastSent[i] = v
                    egWeightLoaded[i]      = true
                elseif egWeightVarLastSent[i] == egState.weight[i] and v ~= egState.weight[i] then
                    egState.weight[i]      = v
                    egWeightVarLastSent[i] = v
                end
            end
        end
    end

    -- Push an edited value to its Var, only when it actually changed.
    for i = 1, 3 do
        if egExpoVarSrcs[i] and egExpoVarLastSent[i] ~= egState.expo[i] then
            local v  = egState.expo[i]
            local ok = pcall(function() egExpoVarSrcs[i]:value(v) end)
            if ok then egExpoVarLastSent[i] = v end
        end
        if egWeightVarSrcs[i] and egWeightVarLastSent[i] ~= egState.weight[i] then
            local v  = egState.weight[i]
            local ok = pcall(function() egWeightVarSrcs[i]:value(v) end)
            if ok then egWeightVarLastSent[i] = v end
        end
    end
end

-- No egClose needed any more - Vars persist natively on the radio, so
-- there's nothing left to flush at tool close (and per KB F3e, close()
-- isn't even guaranteed to fire reliably on RTN in Ethos 1.6.6 - the old
-- design depended on it firing, this one no longer does).

-- =====================================================================
-- SHARED ARROW/VALUE BOX (layout modeled on ExpStbV3.8's
-- drawArrowValueBox - "make all the arrows on all pages the same, with
-- values between the top and bottom"). Used by every value cell on
-- every page (EXPO, WEIGHT, SELF LEVEL GAIN/OFFSET, STABILIZATION): up
-- arrow (full box width, top) / value (middle) / down arrow (full box
-- width, bottom). Pulling the drawing into one shared function means
-- the pages' cells literally can't drift apart in style again.
--
-- Caller's responsibility: draw any label ABOVE this box, not inside
-- it, and pass the box's true bounds unmodified - that's what keeps the
-- up/down split exactly symmetric (midY = y + h/2) and matching
-- event()'s own touch threshold for whatever rect the caller registers
-- (cells[idx] / cellRects[key]), which must be these same x,y,w,h.
--
-- Optional sideGraph(gx, gy, gSize): if given, a small square graph is
-- drawn immediately to the left of the percentage (EXPO/WEIGHT's
-- response-curve preview), and the (graph + value) pair is centered as
-- one block in the zone between the two arrows, instead of the value
-- alone filling the full box width. Nil for pages with no graph (SELF
-- LEVEL / STABILIZATION).
-- =====================================================================
local ARROW_PRESS_RED = lcd.RGB(255, 50, 50)

local function drawArrowValueBox(x, y, w, h, valStr, accentCol, pressDir, valCol, sideGraph)
    lcd.color(lcd.RGB(22, 22, 22))
    lcd.drawFilledRectangle(x, y, w, h)

    local midY = y + math.floor(h / 2)

    lcd.color(accentCol)
    lcd.drawRectangle(x, y, w, h)

    local cax      = x + math.floor(w / 2)
    local pad2     = 6
    local arrZoneH = math.floor(h * 0.30)
    local headW    = math.floor(w * 0.55)
    local stemW    = math.floor(headW * 0.40)
    local headH    = math.floor(arrZoneH * 0.55)
    local stemH    = arrZoneH - headH
    local headHW   = math.floor(headW / 2)
    local stemHW   = math.floor(stemW / 2)

    -- Up arrow - top zone (tapping anywhere in the top half increases)
    lcd.color(pressDir == 1 and ARROW_PRESS_RED or accentCol)
    local uy = y + pad2
    lcd.drawFilledTriangle(cax, uy, cax - headHW, uy + headH, cax + headHW, uy + headH)
    lcd.drawFilledRectangle(cax - stemHW, uy + headH, stemW, stemH)

    -- Down arrow - bottom zone (tapping anywhere in the bottom half decreases)
    lcd.color(pressDir == -1 and ARROW_PRESS_RED or accentCol)
    local dy = y + h - pad2 - arrZoneH
    lcd.drawFilledRectangle(cax - stemHW, dy, stemW, stemH)
    lcd.drawFilledTriangle(cax, dy + stemH + headH, cax - headHW, dy + stemH, cax + headHW, dy + stemH)

    -- Value zone - between the two arrows.
    local zoneTop = y + pad2 + arrZoneH
    local zoneBot = y + h - pad2 - arrZoneH
    local zoneH   = zoneBot - zoneTop

    if sideGraph then
        local gPad = 4
        local gGap = 3  -- tight gap between graph and value text
        local gSize = math.max(0, math.min(zoneH - gPad * 2, math.floor(w * 0.30)))

        -- Pick the best-fitting font for the value text within the space
        -- left after the graph + gap, then center the (graph + gap +
        -- text) block as a whole in the box.
        local maxTextW = w - gSize - gGap - 12
        local chosenF, vw, vh = FONT_XXS, nil, nil
        for _, f in ipairs({ FONT_XL, FONT_L, FONT_STD, FONT_S, FONT_XXS }) do
            lcd.font(f)
            local tw, th = lcd.getTextSize(valStr)
            if tw <= maxTextW and th <= zoneH then
                chosenF, vw, vh = f, tw, th
                break
            end
        end
        if not vw then
            lcd.font(chosenF)
            vw, vh = lcd.getTextSize(valStr)
        end

        local blockW = gSize + gGap + vw
        local blockX = x + math.floor((w - blockW) / 2)
        sideGraph(blockX, midY - math.floor(gSize / 2), gSize)

        lcd.font(chosenF)
        lcd.color(valCol)
        lcd.drawText(blockX + gSize + gGap, midY - math.floor(vh / 2), valStr)
    else
        for _, f in ipairs({ FONT_XL, FONT_L, FONT_STD, FONT_S, FONT_XXS }) do
            lcd.font(f)
            local vw, vh = lcd.getTextSize(valStr)
            if vw <= w - 12 and vh <= zoneH then
                lcd.color(valCol)
                lcd.drawText(x + math.floor((w - vw) / 2), midY - math.floor(vh / 2), valStr)
                break
            end
        end
    end
end

-- -----------------------------------------------------------------------
-- Paint  (ox, oy, w, h = content rect below the tab bar) - the three
-- channels sit as COLUMNS side by side (each with a tall, near-full-
-- content-height cell), per the ExpStbV3.8 layout. Unlike that version
-- (which dropped the per-channel response-curve graph to keep the cell
-- the single dominant element), this keeps a graph - small, in the
-- box's middle zone next to the percentage (drawArrowValueBox's
-- sideGraph), rather than its own band above the box.
-- -----------------------------------------------------------------------
local function egPaintSingle(widget, ox, oy, w, h, page, accentCol)
    lcd.color(EG_DARK)
    lcd.drawFilledRectangle(ox, oy, w, h)

    local margin = 10
    local gap    = 10
    local n      = 3
    local colW   = math.floor((w - margin * 2 - gap * (n - 1)) / n)
    local labelH = 22  -- channel name band above each column

    local top    = oy + 6
    local boxTop = top + labelH + 2
    local boxBot = oy + h - FOOTER_H - 4
    local boxH   = boxBot - boxTop

    local col  = egColForPage(page)
    local arr  = (col == 1) and egState.expo or egState.weight
    local srcs = (col == 1) and egExpoVarSrcs or egWeightVarSrcs

    for idx = 1, 3 do
        local colX = ox + margin + (idx - 1) * (colW + gap)

        lcd.font(FONT_S)
        lcd.color(EG_ROW_COLORS[idx])
        local lbl    = EG_ROW_LABELS[idx]
        local lw, lh = lcd.getTextSize(lbl)
        lcd.drawText(colX + math.floor((colW - lw) / 2),
                     top + math.floor((labelH - lh) / 2), lbl)

        local mapped    = srcs[idx] ~= nil
        local isPressed = widget.pressed and widget.pressed.page == page
                           and widget.pressed.idx == idx
        local pressDir  = isPressed and widget.pressed.dir or 0
        local boxCol    = mapped and accentCol or EG_DIM
        local valStr    = mapped and (tostring(arr[idx]) .. "%") or "n/a"
        local valCol    = mapped and EG_WHITE or EG_GRAY

        local rowIdx    = idx
        local sideGraph = mapped and function(gx, gy, gSize)
            egDrawGraph(gx, gy, gSize, gSize, egState.expo[rowIdx], egState.weight[rowIdx], rowIdx)
        end or nil

        drawArrowValueBox(colX, boxTop, colW, boxH, valStr, boxCol, pressDir, valCol, sideGraph)

        -- Unmapped (no Var resolved for this slot yet - see the widget's
        -- options page) cells are drawn dimmed and get no touch zone, so
        -- an edit can never be "applied" somewhere it can't actually be
        -- written - same disabled-cell idiom the STAB gain cells use.
        if mapped then
            widget.cells[idx] = { x = colX, y = boxTop, w = colW, h = boxH }
        else
            widget.cells[idx] = nil
        end
    end

    drawFooter(ox, oy, w, h)
end

local function egPaintExpo(widget, ox, oy, w, h)
    egPaintSingle(widget, ox, oy, w, h, PAGE_EXPO, EG_EXPO_COL)
end

local function egPaintWeight(widget, ox, oy, w, h)
    egPaintSingle(widget, ox, oy, w, h, PAGE_WEIGHT, EG_WEIGHT_COL)
end

-- =====================================================================
-- =====================================================================
--  STAB GAIN PAGE  (ported from MainSelfStab.lua - all names prefixed
--  sg/SG_)
-- =====================================================================
-- =====================================================================

local SG_APPID                       = 0x0C30
local SG_MODULE_INTERNAL, SG_MODULE_EXTERNAL = 0x00, 0x01
local SG_ADDR_STAB                   = 0xAB  -- STAB 1 rate gain (stab1.lua)
local SG_ADDR_STAB2                  = 0xC6  -- STAB 2 rate gain (stab2.lua) - mirrored
local SG_ADDR_AUTOLVL                = 0xAC
local SG_ADDR_OFFSET                 = 0xAF  -- CHAutoLvlOffset, confirmed
                                              -- from FrSky stab1.lua source
local SG_REQUEST_TIMEOUT             = 1.0
local SG_WRITE_MIN_INTERVAL          = 0.25
local SG_STAB2_RECHECK_INTERVAL      = 5.0  -- seconds between Stab 2 presence re-checks
local SG_GAIN_MIN,   SG_GAIN_MAX     = 0, 200
local SG_OFFSET_MIN, SG_OFFSET_MAX   = -20, 20
local SG_OFFSET_BIAS                 = 0x80  -- signed range packed into an
                                              -- unsigned byte: the raw byte
                                              -- on the wire = realValue+0x80
local SG_STEP                        = 1
local SG_HOLD_START, SG_HOLD_FAST_AT = 0.5, 2.0
local SG_REPEAT_NORMAL, SG_REPEAT_FAST = 0.15, 0.06

local sgSensor = nil

local sgState = {
    moduleSel   = SG_MODULE_INTERNAL,
    liveWriteOn = false,

    stabPacked   = nil, stabLoaded   = false, stabLastSent   = nil, stabLastWriteClock   = 0,
    stab2Packed  = nil,                       stab2LastSent  = nil, stab2LastWriteClock  = 0,
    autoPacked   = nil, autoLoaded   = false, autoLastSent   = nil, autoLastWriteClock   = 0,
    offsetPacked = nil, offsetLoaded = false, offsetLastSent = nil, offsetLastWriteClock = 0,

    -- Independent Stab 2 PRESENCE check (separate from the mirrored
    -- write above, which succeeds/fails silently on its own) - a low
    -- priority, throttled read of 0xC6 so a misconfigured/absent second
    -- board is visible on screen instead of looking identical to Stab 1
    -- working fine. nil = not checked yet, true = responded, false =
    -- confirmed absent (last request timed out).
    stab2Present = nil, stab2CheckAt = 0,

    ailStab   = { page = SG_ADDR_STAB,    sub = 1, cmd = 0, min = SG_GAIN_MIN,   max = SG_GAIN_MAX   },
    eleStab   = { page = SG_ADDR_STAB,    sub = 2, cmd = 0, min = SG_GAIN_MIN,   max = SG_GAIN_MAX   },
    rudStab   = { page = SG_ADDR_STAB,    sub = 3, cmd = 0, min = SG_GAIN_MIN,   max = SG_GAIN_MAX   },
    -- STAB 2 mirrors: same sub indices at 0xC6; cmd kept in sync with STAB 1
    ailStab2  = { page = SG_ADDR_STAB2,   sub = 1, cmd = 0, min = SG_GAIN_MIN,   max = SG_GAIN_MAX   },
    eleStab2  = { page = SG_ADDR_STAB2,   sub = 2, cmd = 0, min = SG_GAIN_MIN,   max = SG_GAIN_MAX   },
    rudStab2  = { page = SG_ADDR_STAB2,   sub = 3, cmd = 0, min = SG_GAIN_MIN,   max = SG_GAIN_MAX   },
    ailAuto   = { page = SG_ADDR_AUTOLVL, sub = 1, cmd = 0, min = SG_GAIN_MIN,   max = SG_GAIN_MAX   },
    eleAuto   = { page = SG_ADDR_AUTOLVL, sub = 2, cmd = 0, min = SG_GAIN_MIN,   max = SG_GAIN_MAX   },
    ailOffset = { page = SG_ADDR_OFFSET,  sub = 1, cmd = 0, min = SG_OFFSET_MIN, max = SG_OFFSET_MAX },
    eleOffset = { page = SG_ADDR_OFFSET,  sub = 2, cmd = 0, min = SG_OFFSET_MIN, max = SG_OFFSET_MAX },

    reqState    = "IDLE",
    reqAddr     = nil,
    reqPurpose  = nil,
    reqDeadline = 0,

    srcTlm    = nil,
    tlmActive = false,
}

local SG_CHANNELS_BY_KEY = {
    AS = "ailStab",  ES = "eleStab",  RS = "rudStab",
    AS2 = "ailStab2", ES2 = "eleStab2", RS2 = "rudStab2",
    AA = "ailAuto",  EA = "eleAuto",
    AO = "ailOffset", EO = "eleOffset",
}

-- Per-page bookkeeping field names, keyed by register address - lets
-- sgBuildPacked/sgMaybeWritePage/sgChannelLoaded handle any number of
-- pages generically instead of a hardcoded STAB-or-AUTO binary choice.
local SG_PAGE_FIELDS = {
    [SG_ADDR_STAB]    = { loaded = "stabLoaded",   sent = "stabLastSent",   clock = "stabLastWriteClock",   packed = "stabPacked"   },
    [SG_ADDR_STAB2]   = { loaded = "stabLoaded",   sent = "stab2LastSent",  clock = "stab2LastWriteClock",  packed = "stab2Packed"  },
    [SG_ADDR_AUTOLVL] = { loaded = "autoLoaded",   sent = "autoLastSent",   clock = "autoLastWriteClock",   packed = "autoPacked"   },
    [SG_ADDR_OFFSET]  = { loaded = "offsetLoaded", sent = "offsetLastSent", clock = "offsetLastWriteClock", packed = "offsetPacked" },
}

local SG_DARK      = lcd.RGB( 18,  18,  18)
local SG_PANEL     = lcd.RGB( 26,  26,  26)
local SG_DIM       = lcd.RGB( 70,  70,  70)
local SG_GRAY      = lcd.RGB(150, 150, 150)
local SG_WHITE     = lcd.RGB(255, 255, 255)
local SG_GREEN     = lcd.RGB( 60, 210, 110)
local SG_RED       = lcd.RGB(220,  60,  60)
local SG_AMBER     = lcd.RGB(255, 170,   0)
local SG_STAB_COL  = lcd.RGB(255, 165,  40)
local SG_AUTO_COL  = lcd.RGB( 60, 150, 255)  -- SELF LEVEL / GAIN accent
local SG_OFFSET_COL = lcd.RGB(190,  90, 230)  -- SELF LEVEL / OFFSET accent -
                                               -- distinct hue from GAIN's
                                               -- blue so the page-vs-page
                                               -- difference is obvious at
                                               -- a glance, not just the
                                               -- tab label text

-- -----------------------------------------------------------------------
-- Sensor helpers
-- -----------------------------------------------------------------------
local function sgEnsureSensor()
    if sgSensor then return sgSensor end
    local ok, s = pcall(sport.getSensor, SG_APPID)
    if ok and s then
        sgSensor = s
        pcall(function() sgSensor:module(sgState.moduleSel) end)
    end
    return sgSensor
end

local function sgTrySetModule(m)
    sgState.moduleSel = m
    if sgEnsureSensor() then pcall(function() sgSensor:module(m) end) end
end

local function sgTryRequest(addr)
    if not sgEnsureSensor() then return false end
    local ok, res = pcall(function() return sgSensor:requestParameter(addr) end)
    return ok and res
end

local function sgTryGetParam()
    if not sgEnsureSensor() then return nil end
    local ok, v = pcall(function() return sgSensor:getParameter() end)
    if ok then return v end
    return nil
end

local function sgTryWrite(addr, value)
    if not sgEnsureSensor() then return false end
    local ok, res = pcall(function() return sgSensor:writeParameter(addr, value) end)
    return ok and res
end

-- -----------------------------------------------------------------------
-- Packed-register helpers
-- -----------------------------------------------------------------------
local function sgByteAt(packed, sub)
    return (packed >> (8 * (sub - 1))) & 0xFF
end

local function sgBuildPacked(page)
    local f    = SG_PAGE_FIELDS[page]
    local base = (f and sgState[f.packed]) or 0
    local D1, D2, D3 = base & 0xFF, (base >> 8) & 0xFF, (base >> 16) & 0xFF
    local bias = (page == SG_ADDR_OFFSET) and SG_OFFSET_BIAS or 0
    for _, key in pairs(SG_CHANNELS_BY_KEY) do
        local c = sgState[key]
        if c.page == page then
            local byteVal = c.cmd + bias
            if c.sub == 1 then D1 = byteVal
            elseif c.sub == 2 then D2 = byteVal
            elseif c.sub == 3 then D3 = byteVal end
        end
    end
    return D1 + D2 * 256 + D3 * 65536
end

-- -----------------------------------------------------------------------
-- Request / response engine
-- -----------------------------------------------------------------------
local function sgApplyLoadedValue(purpose, packed)
    if purpose == "STAB" then
        sgState.stabPacked, sgState.stabLoaded = packed, true
        sgState.ailStab.cmd = sgByteAt(packed, 1)
        sgState.eleStab.cmd = sgByteAt(packed, 2)
        sgState.rudStab.cmd = sgByteAt(packed, 3)
        -- Seed STAB 2 mirrors from STAB 1 so first write is consistent
        sgState.ailStab2.cmd = sgState.ailStab.cmd
        sgState.eleStab2.cmd = sgState.eleStab.cmd
        sgState.rudStab2.cmd = sgState.rudStab.cmd
    elseif purpose == "AUTO" then
        sgState.autoPacked, sgState.autoLoaded = packed, true
        sgState.ailAuto.cmd = sgByteAt(packed, 1)
        sgState.eleAuto.cmd = sgByteAt(packed, 2)
    elseif purpose == "OFFSET" then
        sgState.offsetPacked, sgState.offsetLoaded = packed, true
        sgState.ailOffset.cmd = sgByteAt(packed, 1) - SG_OFFSET_BIAS
        sgState.eleOffset.cmd = sgByteAt(packed, 2) - SG_OFFSET_BIAS
    end
end

local function sgRequestRefresh()
    sgState.stabLoaded, sgState.autoLoaded, sgState.offsetLoaded = false, false, false
    -- Re-verify Stab 2 presence promptly on reconnect too, instead of
    -- waiting out whatever's left of the previous throttle window.
    sgState.stab2CheckAt = 0
end

-- True once telemetry is up AND all three registers have loaded at least
-- once since the last refresh - i.e. nothing left to reload. Used to
-- skip pointless re-fetches on tab taps (see drawTabBar) - the
-- background sgCheckLink() already triggers sgRequestRefresh() on its
-- own whenever a refresh is actually needed, so by the time the user
-- taps into a page, a real state change has already been caught.
-- Tapping a tab while this is already true has nothing stale to reload.
local function sgFullyLoaded()
    return sgState.tlmActive and sgState.stabLoaded and sgState.autoLoaded and sgState.offsetLoaded
end

local function sgResolveTlm()
    if sgState.srcTlm then return end
    local ok, src = pcall(system.getSource, { category = CATEGORY_SYSTEM_EVENT, member = TELEMETRY_ACTIVE })
    if ok and src then sgState.srcTlm = src end
end

local function sgCheckLink()
    sgResolveTlm()
    local active = false
    if sgState.srcTlm then
        local ok, v = pcall(function() return sgState.srcTlm:value() end)
        active = ok and v ~= nil and v > 0
    end
    if active and not sgState.tlmActive then
        sgRequestRefresh()
    elseif not active and sgState.tlmActive then
        sgState.liveWriteOn = false
    end
    sgState.tlmActive = active
end

local function sgPickNextRequest()
    if not sgState.tlmActive then return nil end
    if not sgState.stabLoaded then return SG_ADDR_STAB, "STAB" end
    if not sgState.autoLoaded then return SG_ADDR_AUTOLVL, "AUTO" end
    if not sgState.offsetLoaded then return SG_ADDR_OFFSET, "OFFSET" end
    -- Lowest priority: a throttled Stab 2 presence check. Only runs once
    -- the three mandatory registers are loaded, and re-checked at most
    -- every SG_STAB2_RECHECK_INTERVAL - a second board may genuinely not
    -- exist, so this must never compete with or block the real reads
    -- above. Purely a presence probe: does NOT feed ailStab2/eleStab2/
    -- rudStab2.cmd, which still always mirror Stab 1 (see sgChangeValue).
    if os.clock() - sgState.stab2CheckAt >= SG_STAB2_RECHECK_INTERVAL then
        return SG_ADDR_STAB2, "STAB2_PRESENCE"
    end
    return nil
end

local function sgHandleResponse(addr, val)
    if sgState.reqPurpose == "STAB" then
        sgApplyLoadedValue("STAB", val)
    elseif sgState.reqPurpose == "AUTO" then
        sgApplyLoadedValue("AUTO", val)
    elseif sgState.reqPurpose == "OFFSET" then
        sgApplyLoadedValue("OFFSET", val)
    elseif sgState.reqPurpose == "STAB2_PRESENCE" then
        sgState.stab2Present, sgState.stab2CheckAt = true, os.clock()
    end
end

local function sgHandleTimeout()
    -- leave loaded=false, sgPickNextRequest retries next cycle while tlmActive
    if sgState.reqPurpose == "STAB2_PRESENCE" then
        sgState.stab2Present, sgState.stab2CheckAt = false, os.clock()
    end
end

local function sgStepRequestEngine()
    if sgState.reqState == "WAIT" then
        local raw = sgTryGetParam()
        if raw ~= nil and (raw & 0xFF) == sgState.reqAddr then
            sgHandleResponse(sgState.reqAddr, raw >> 8)
            sgState.reqState = "IDLE"
        elseif os.clock() >= sgState.reqDeadline then
            sgHandleTimeout()
            sgState.reqState = "IDLE"
        end
        return
    end
    local addr, purpose = sgPickNextRequest()
    if addr and sgTryRequest(addr) then
        sgState.reqAddr, sgState.reqPurpose = addr, purpose
        sgState.reqDeadline = os.clock() + SG_REQUEST_TIMEOUT
        sgState.reqState = "WAIT"
    end
end

-- -----------------------------------------------------------------------
-- Value editing + live write
-- -----------------------------------------------------------------------
local function sgChannelLoaded(key)
    local c = sgState[key]
    if c.page == SG_ADDR_STAB    then return sgState.stabLoaded   end
    if c.page == SG_ADDR_AUTOLVL then return sgState.autoLoaded   end
    if c.page == SG_ADDR_OFFSET  then return sgState.offsetLoaded end
    return false
end

local SG_STAB_MIRROR = { ailStab = "ailStab2", eleStab = "eleStab2", rudStab = "rudStab2" }

local function sgChangeValue(key, dir)
    if not sgChannelLoaded(key) then return end
    local c = sgState[key]
    c.cmd = math.max(c.min, math.min(c.max, c.cmd + dir * SG_STEP))
    local mirror = SG_STAB_MIRROR[key]
    if mirror then sgState[mirror].cmd = c.cmd end
end

-- optional=true: update clock even on write failure so an absent STAB 2
-- board doesn't cause a write-flood; does not affect STAB 1 path.
local function sgMaybeWritePage(page, optional)
    if not sgState.liveWriteOn or not sgState.tlmActive then return end
    local f = SG_PAGE_FIELDS[page]
    if not sgState[f.loaded] then return end
    local now = os.clock()
    if now - sgState[f.clock] < SG_WRITE_MIN_INTERVAL then return end
    local packed = sgBuildPacked(page)
    if sgState[f.sent] == packed then return end
    if sgTryWrite(page, packed) then
        sgState[f.sent], sgState[f.clock], sgState[f.packed] = packed, now, packed
    elseif optional then
        sgState[f.clock] = now  -- rate-limit retries when STAB 2 board is absent
    end
end

-- -----------------------------------------------------------------------
-- Lifecycle pieces
-- -----------------------------------------------------------------------
local function sgInit(widget)
    sgEnsureSensor()
    widget.sgZones   = {}
    widget.cellRects = {}
end

local function sgWakeupTick(widget)
    sgCheckLink()
    sgMaybeWritePage(SG_ADDR_STAB)
    sgMaybeWritePage(SG_ADDR_STAB2, true)  -- optional: silently skip if STAB 2 absent
    sgMaybeWritePage(SG_ADDR_AUTOLVL)
    sgMaybeWritePage(SG_ADDR_OFFSET)
    sgStepRequestEngine()
end

-- -----------------------------------------------------------------------
-- Paint helpers
-- -----------------------------------------------------------------------
local function sgAddZone(widget, x, y, w, h, action)
    widget.sgZones[#widget.sgZones + 1] = { x = x, y = y, w = w, h = h, action = action }
end

local function sgDrawButton(x, y, w, h, label, active, accentCol)
    lcd.color(active and accentCol or SG_PANEL)
    lcd.drawFilledRectangle(x, y, w, h)
    lcd.color(SG_DIM)
    lcd.drawRectangle(x, y, w, h)
    lcd.font(FONT_XS)
    lcd.color(active and SG_DARK or SG_GRAY)
    local tw, th = lcd.getTextSize(label)
    lcd.drawText(x + math.floor((w - tw) / 2), y + math.floor((h - th) / 2), label)
end

-- v3.5-style: thin wrapper around the SAME shared drawArrowValueBox()
-- the EXPO/WEIGHT cells use, instead of its own separate side-by-side
-- (arrow-column + value-column) layout - see the "SHARED ARROW/VALUE
-- BOX" note above egPaintSingle. The axis label is drawn by the caller
-- (sgPaintGroupRow), above the box, exactly like egPaintSingle does for
-- its channel labels - so there's no internal label-vs-box asymmetry to
-- reason about here.
local function sgDrawGainCell(widget, x, y, w, h, key, accentCol)
    local loaded    = sgChannelLoaded(key)
    local val       = sgState[key].cmd
    local isPressed = widget.pressed and isSgPage(widget.pressed.page) and widget.pressed.key == key
    local pressDir  = isPressed and widget.pressed.dir or 0
    local col       = loaded and accentCol or SG_DIM
    local valStr    = loaded and (val .. "%") or "..."
    local valCol    = loaded and SG_WHITE or SG_GRAY

    drawArrowValueBox(x, y, w, h, valStr, col, pressDir, valCol)

    if loaded then
        widget.cellRects[key] = { x = x, y = y, w = w, h = h }
    else
        widget.cellRects[key] = nil
    end
end

-- Draws the axis label (AIL/ELE/RUD) ABOVE each cell, same convention
-- egPaintSingle uses for its channel labels (FONT_S, same labelH=22
-- band) - keeps the box itself a clean symmetric up/value/down split
-- with no asymmetry, matching EXPO/WEIGHT exactly.
local function sgPaintGroupRow(widget, x, y, w, h, accentCol, cells)
    lcd.color(SG_DIM)
    lcd.drawLine(x, y, x + w, y)

    local margin = 16
    local gap    = 14
    local n      = #cells
    local contentX = x + margin
    local contentW = w - margin * 2
    local cellW    = math.floor((contentW - gap * (n - 1)) / n)
    local labelH   = 22
    local cellY    = y + 6 + labelH + 2
    local cellH    = h - 10 - labelH - 2

    for i, cell in ipairs(cells) do
        local cx     = contentX + (i - 1) * (cellW + gap)
        local loaded = sgChannelLoaded(cell.key)

        lcd.font(FONT_S)
        lcd.color(loaded and accentCol or SG_GRAY)
        local lw, lh = lcd.getTextSize(cell.label)
        lcd.drawText(cx + math.floor((cellW - lw) / 2), y + 6 + math.floor((labelH - lh) / 2), cell.label)

        sgDrawGainCell(widget, cx, cellY, cellW, cellH, cell.key, accentCol)
    end
end

local function sgLinkStatus()
    if not sgState.tlmActive then return "NO TELEMETRY", SG_RED end
    if not (sgState.stabLoaded and sgState.autoLoaded and sgState.offsetLoaded) then return "loading...", SG_AMBER end
    return "connected", SG_GREEN
end

-- -----------------------------------------------------------------------
-- Paint  (ox, oy, w, h = content rect below the tab bar) - no title text
-- any more (was here, but the tab above already says "SELF LEVEL" /
-- "OFFSET" / "STABILIZATION" - the title was pure redundancy). MOD /
-- LIVE WRITE / status stay at their existing fixed positions. No
-- version stamp here either any more - it's shown once, consistently,
-- in the shared drawFooter() every page ends with (see drawTabBtn area).
-- -----------------------------------------------------------------------
local function sgDrawHeader(widget, ox, oy, w)
    local hdrH = 40
    lcd.color(SG_PANEL)
    lcd.drawFilledRectangle(ox, oy, w, hdrH)

    sgDrawButton(ox + 330, oy + 4, 90, 32,
        sgState.moduleSel == SG_MODULE_INTERNAL and "MOD: INT" or "MOD: EXT", false, SG_GRAY)
    sgAddZone(widget, ox + 330, oy + 4, 90, 32, function()
        sgTrySetModule(sgState.moduleSel == SG_MODULE_INTERNAL and SG_MODULE_EXTERNAL or SG_MODULE_INTERNAL)
    end)

    sgDrawButton(ox + 435, oy + 4, 150, 32,
        sgState.liveWriteOn and "LIVE WRITE: ON" or "LIVE WRITE: OFF",
        true, sgState.liveWriteOn and SG_GREEN or SG_RED)
    sgAddZone(widget, ox + 435, oy + 4, 150, 32, function() sgState.liveWriteOn = not sgState.liveWriteOn end)

    local statusText, statusCol = sgLinkStatus()
    lcd.font(FONT_XS)
    lcd.color(statusCol)
    lcd.drawText(ox + 600, oy + 14, statusText)

    return hdrH
end

-- -----------------------------------------------------------------------
-- Paint - SELF LEVEL, split into two pages sharing one tab slot
-- (GAIN/OFFSET - see drawTabBar). Each gets the FULL body height now
-- instead of half of it, same width per cell as before, double the
-- height.
-- -----------------------------------------------------------------------
local function sgPaintLevelGain(widget, ox, oy, w, h)
    widget.sgZones   = {}
    widget.cellRects = {}

    lcd.color(SG_DARK)
    lcd.drawFilledRectangle(ox, oy, w, h)

    local hdrH = sgDrawHeader(widget, ox, oy, w)
    local bodyY, bodyH = oy + hdrH, h - hdrH - FOOTER_H

    sgPaintGroupRow(widget, ox, bodyY, w, bodyH, SG_AUTO_COL, {
        { key = "ailAuto", label = "AIL" },
        { key = "eleAuto", label = "ELE" },
    })
    drawFooter(ox, oy, w, h)
end

local function sgPaintLevelOffset(widget, ox, oy, w, h)
    widget.sgZones   = {}
    widget.cellRects = {}

    lcd.color(SG_DARK)
    lcd.drawFilledRectangle(ox, oy, w, h)

    local hdrH = sgDrawHeader(widget, ox, oy, w)
    local bodyY, bodyH = oy + hdrH, h - hdrH - FOOTER_H

    sgPaintGroupRow(widget, ox, bodyY, w, bodyH, SG_OFFSET_COL, {
        { key = "ailOffset", label = "AIL" },
        { key = "eleOffset", label = "ELE" },
    })
    drawFooter(ox, oy, w, h)
end

-- -----------------------------------------------------------------------
-- Paint - STAB 1 page: rate gain, AIL/ELE/RUD (its own page, so the
-- single row gets the full body height instead of half of it)
-- -----------------------------------------------------------------------
local function sgPaintRate(widget, ox, oy, w, h)
    widget.sgZones   = {}
    widget.cellRects = {}

    lcd.color(SG_DARK)
    lcd.drawFilledRectangle(ox, oy, w, h)

    local hdrH = sgDrawHeader(widget, ox, oy, w)

    -- Stab 2 presence, confirmed independently via a periodic read (see
    -- sgPickNextRequest's STAB2_PRESENCE case) - distinct from whether
    -- the mirrored write to it is succeeding, so a misconfigured/absent
    -- second board is visible here instead of looking identical to
    -- Stab 1 working fine.
    local stab2H = 18
    lcd.font(FONT_XS)
    local stab2Text, stab2Col
    if sgState.stab2Present == true then
        stab2Text, stab2Col = "STAB 2: mirrored OK", SG_GREEN
    elseif sgState.stab2Present == false then
        stab2Text, stab2Col = "STAB 2: not detected", SG_GRAY
    else
        stab2Text, stab2Col = "STAB 2: checking...", SG_GRAY
    end
    lcd.color(stab2Col)
    lcd.drawText(ox + 6, oy + hdrH + 2, stab2Text)

    local bodyY, bodyH = oy + hdrH + stab2H, h - hdrH - stab2H - FOOTER_H

    sgPaintGroupRow(widget, ox, bodyY, w, bodyH, SG_STAB_COL, {
        { key = "ailStab", label = "AIL" },
        { key = "eleStab", label = "ELE" },
        { key = "rudStab", label = "RUD" },
    })
    drawFooter(ox, oy, w, h)
end

-- =====================================================================
-- =====================================================================
--  VAR SLOT MAPPING  (persisted via file + storage.read/write, edited
--  through the widget's native options page - see configure() below)
--
--  EG_EXPO_VAR_NAMES and EG_WEIGHT_VAR_NAMES (lines ~126-127) are the
--  two arrays that drive every Var lookup in this tool. configure()
--  lets the user pick which Var name goes in each slot via a plain
--  form.addChoiceField, then saves the choice so it survives reloads.
--  On startup stgLoadConfig() runs before egInit() and overwrites the
--  hardcoded defaults with whatever was last saved.
-- =====================================================================
-- =====================================================================

local STG_SLOTS = {
    { label = "Aileron Expo",   varType = "expo",   idx = 1 },
    { label = "Elevator Expo",  varType = "expo",   idx = 2 },
    { label = "Rudder Expo",    varType = "expo",   idx = 3 },
    { label = "Aileron Rates",  varType = "weight", idx = 1 },
    { label = "Elevator Rates", varType = "weight", idx = 2 },
    { label = "Rudder Rates",   varType = "weight", idx = 3 },
}

local stgState = {
    availVars = nil,   -- lazily populated list of Var names; nil = not yet fetched
}

-- -----------------------------------------------------------------------
-- Persistence
--
-- Primary: io.open to a fixed file — survives reboots in both simulator
-- and hardware. Path is inside this script's own folder so no extra
-- directory is needed.
-- Secondary: storage.read/write kept as a fallback; storage is
-- model-scoped and may not flush to disk in the simulator.
-- -----------------------------------------------------------------------
local STG_CFG_PATH = "SCRIPTS:/RatesExpStb/varemapping.cfg"

local function stgLoadConfig()
    local f = io.open(STG_CFG_PATH, "r")
    if f then
        local line = f:read("l")
        while line do
            local key, val = line:match("^(%a+%d)=(.+)$")
            if key and val then
                for i = 1, 3 do
                    if key == "egEx" .. i then EG_EXPO_VAR_NAMES[i]   = val end
                    if key == "egWt" .. i then EG_WEIGHT_VAR_NAMES[i] = val end
                end
            end
            line = f:read("l")
        end
        f:close()
        return
    end
    -- File not found yet: fall back to storage (first run, or simulator)
    for i = 1, 3 do
        local v = storage.read("egEx" .. i)
        if type(v) == "string" and v ~= "" then EG_EXPO_VAR_NAMES[i]   = v end
        local w = storage.read("egWt" .. i)
        if type(w) == "string" and w ~= "" then EG_WEIGHT_VAR_NAMES[i] = w end
    end
end

local function stgSaveConfig()
    local f = io.open(STG_CFG_PATH, "w")
    if f then
        for i = 1, 3 do
            f:write("egEx" .. i .. "=" .. EG_EXPO_VAR_NAMES[i] .. "\n")
            f:write("egWt" .. i .. "=" .. EG_WEIGHT_VAR_NAMES[i] .. "\n")
        end
        f:close()
    end
    for i = 1, 3 do
        pcall(function() storage.write("egEx" .. i, EG_EXPO_VAR_NAMES[i]) end)
        pcall(function() storage.write("egWt" .. i, EG_WEIGHT_VAR_NAMES[i]) end)
    end
end

-- -----------------------------------------------------------------------
-- Apply a new Var name to a slot; clears cached source so egWakeupTick
-- re-resolves it on the next cycle.
-- -----------------------------------------------------------------------
local function stgApplyVarName(slotIdx, name)
    local slot = STG_SLOTS[slotIdx]
    local i    = slot.idx
    if slot.varType == "expo" then
        EG_EXPO_VAR_NAMES[i]   = name
        egExpoVarSrcs[i]       = nil
        egExpoLoaded[i]        = false
        egExpoVarLastSent[i]   = nil
    else
        EG_WEIGHT_VAR_NAMES[i]  = name
        egWeightVarSrcs[i]      = nil
        egWeightLoaded[i]       = false
        egWeightVarLastSent[i]  = nil
    end
    stgSaveConfig()
end

local function stgCurrentName(slotIdx)
    local slot = STG_SLOTS[slotIdx]
    return slot.varType == "expo"
        and EG_EXPO_VAR_NAMES[slot.idx]
        or  EG_WEIGHT_VAR_NAMES[slot.idx]
end

-- -----------------------------------------------------------------------
-- Enumerate available Vars (lazy, cached until settings tab is re-opened)
--
-- Uses CATEGORY_VARIABLE (17, hardcoded — no named constant exists in the
-- Ethos API) directly with system.getSources(17) when available (26.x),
-- or falls back to member-index iteration via system.getSource({category,
-- member}) on older firmware.
-- -----------------------------------------------------------------------
local function stgEnsureVars()
    if stgState.availVars then return end
    local vars = {}
    local seen = {}

    local function addIfNew(n)
        if type(n) == "string" and n ~= "" and not seen[n] then
            vars[#vars + 1] = n
            seen[n] = true
        end
    end

    -- Enumerate all sources in the Variables category directly.
    if system.getSources then
        local ok, list = pcall(system.getSources, CATEGORY_VARIABLE)
        if ok and type(list) == "table" then
            for _, s in ipairs(list) do
                local nok, n = pcall(function() return s:name() end)
                if nok then addIfNew(n) end
            end
        end
    end
    -- Fallback for older firmware without system.getSources.
    if #vars == 0 then
        for mem = 1, 200 do
            local ok, s = pcall(system.getSource, { category = CATEGORY_VARIABLE, member = mem })
            if not ok or not s then break end
            local nok, n = pcall(function() return s:name() end)
            if nok then addIfNew(n) end
        end
    end

    stgState.availVars = vars
end

-- -----------------------------------------------------------------------
-- Options page (widget's native configure callback - replaces the old
-- hand-rolled settings tab + picker overlay entirely). One
-- form.addChoiceField per slot; the current Var name is kept selectable
-- even if it's no longer in the enumerated list (e.g. a renamed/deleted
-- Var) so opening this page can never silently reassign a slot away
-- from whatever was actually saved.
-- -----------------------------------------------------------------------
-- {label, INTEGER} pair form - confirmed working pattern (matches the
-- Batt and advgauge widgets shipped in this project; every real
-- form.addChoiceField call in this codebase uses a numeric value, never
-- a string). Since our real "values" are Var-name strings, `values` is a
-- side lookup table from that integer back to the Var name, applied in
-- the setter - so a "(not found)" annotation can be shown in the label
-- without that annotation text itself ever being written into the
-- Var-name slot.
local function stgVarChoiceLists(curName)
    stgEnsureVars()
    local values = {}
    local seen   = {}
    for _, n in ipairs(stgState.availVars or {}) do
        values[#values + 1] = n
        seen[n] = true
    end
    local notFoundIdx = nil
    if curName and curName ~= "" and not seen[curName] then
        table.insert(values, 1, curName)
        notFoundIdx = 1
    end
    if #values == 0 then
        values[1] = curName or ""
        notFoundIdx = 1
    end

    local choices = {}
    for i, n in ipairs(values) do
        choices[i] = { (i == notFoundIdx) and (n .. "  (not found)") or n, i }
    end
    return choices, values
end

local function configure(widget)
    stgState.availVars = nil  -- refresh the Var list every time this opens
    for si = 1, #STG_SLOTS do
        local slot = STG_SLOTS[si]
        -- pcall per row: one bad slot must not blank out the whole page.
        pcall(function()
            local choices, values = stgVarChoiceLists(stgCurrentName(si))
            local line = form.addLine(slot.label)
            form.addChoiceField(line, nil, choices,
                function()
                    local cur = stgCurrentName(si)
                    for i, v in ipairs(values) do
                        if v == cur then return i end
                    end
                    return 1
                end,
                function(v) stgApplyVarName(si, values[v] or values[1]) end
            )
        end)
    end
end

-- =====================================================================
-- =====================================================================
--  TAB BAR + MERGED LIFECYCLE
-- =====================================================================
-- =====================================================================

-- No SETTINGS tab/button here - a tap that doesn't land on one of the
-- four zones below is left unclaimed by event() (returns false), which
-- is what lets Ethos fall through to this widget's native options page
-- (configure(), registered below) - see the header note on why this
-- edge-to-edge 4-tab layout has no dedicated blank corner to draw one
-- into any more, and doesn't need one.
local function drawTabBar(widget, w)
    lcd.color(TAB_PANEL)
    lcd.drawFilledRectangle(0, 0, w, TAB_H)

    -- Dynamic width so 4 tabs fill the available screen width (and stay
    -- large) regardless of the widget's actual zone size.
    local margin = 8
    local gap    = 8
    local n      = 4
    local tabW   = math.floor((w - margin * 2 - gap * (n - 1)) / n)

    local function tab(x, label, page, accentCol)
        drawTabBtn(x, 4, tabW, TAB_H - 8, label, widget.page == page, accentCol)
        widget.tabZones[#widget.tabZones + 1] = {
            x = x, y = 4, w = tabW, h = TAB_H - 8,
            action = function()
                widget.page = page
                widget.pressed, widget.pressTime, widget.lastRpt, widget.stepped = nil, nil, nil, nil
                if page == PAGE_RATE and not sgFullyLoaded() then
                    sgRequestRefresh()
                end
            end,
        }
    end

    tab(margin,                   "EXPO",   PAGE_EXPO,   TAB_EXPO_COL)
    tab(margin + (tabW + gap),    "WEIGHT", PAGE_WEIGHT, TAB_WEIGHT_COL)
    tab(margin + (tabW + gap) * 2, "STABILIZATION", PAGE_RATE, TAB_RATE_COL)

    -- SELF LEVEL / OFFSET - one tab slot, two pages, toggled (same idea
    -- as EXPO/WEIGHT but without spending a 5th tab slot, which would
    -- shrink every tab's width). Tapping it while NOT already on a
    -- Level page navigates IN to whichever sub-page was last shown
    -- (widget.levelSubPage). Tapping it WHILE ALREADY on a Level page
    -- instead flips GAIN<->OFFSET in place - both registers are kept
    -- live every wakeup tick regardless of which page is shown, so
    -- there's nothing stale to refresh on that in-place toggle.
    do
        local levelX    = margin + (tabW + gap) * 3
        local onLevel    = isLevelPage(widget.page)
        local onOffset    = widget.levelSubPage == PAGE_LEVEL_OFFSET
        local levelLabel = onOffset and "OFFSET" or "SELF LEVEL"
        -- Tab color tracks the GAIN/OFFSET color split too - the page
        -- distinction should be obvious from color, not just the label
        -- text, so the tab itself previews/confirms which color you're
        -- about to land on (or are currently on).
        local levelCol   = onOffset and TAB_LEVEL_OFFSET_COL or TAB_LEVEL_GAIN_COL
        drawTabBtn(levelX, 4, tabW, TAB_H - 8, levelLabel, onLevel, levelCol)
        widget.tabZones[#widget.tabZones + 1] = {
            x = levelX, y = 4, w = tabW, h = TAB_H - 8,
            action = function()
                if isLevelPage(widget.page) then
                    widget.page = (widget.page == PAGE_LEVEL_GAIN) and PAGE_LEVEL_OFFSET or PAGE_LEVEL_GAIN
                else
                    widget.page = widget.levelSubPage
                    if not sgFullyLoaded() then
                        sgRequestRefresh()
                    end
                end
                widget.levelSubPage = widget.page
                widget.pressed, widget.pressTime, widget.lastRpt, widget.stepped = nil, nil, nil, nil
            end,
        }
    end
end

local function create()
    local widget = {
        page         = PAGE_EXPO,
        levelSubPage = PAGE_LEVEL_GAIN,  -- remembers which Self-Level
                                          -- sub-page to return to when
                                          -- navigating back in from
                                          -- elsewhere (see drawTabBar)
        tabZones  = {},
        pressed   = nil, -- { action= } for a one-shot button, or
                         -- { page=, idx=, dir= } / { page=, key=, dir= } for a cell
        pressTime = nil,
        lastRpt   = nil,
        stepped   = false, -- true once a hold-repeat has fired for this press
    }
    stgLoadConfig()
    egInit(widget)
    sgInit(widget)
    return widget
end

local function wakeup(widget)
    if lcd and lcd.resetFocusTimeout then lcd.resetFocusTimeout() end

    local p = widget.pressed
    if p and widget.pressTime and (p.idx or p.key) then
        local now  = os.clock()
        local held = now - widget.pressTime
        if held >= SG_HOLD_START then
            local interval = held >= SG_HOLD_FAST_AT and SG_REPEAT_FAST or SG_REPEAT_NORMAL
            if not widget.lastRpt or (now - widget.lastRpt) >= interval then
                if p.idx then
                    local row = p.idx
                    local col = egColForPage(p.page)
                    egSetValue(widget, row, col, egGetValue(row, col) + p.dir)
                else
                    sgChangeValue(p.key, p.dir)
                end
                widget.lastRpt = now
                widget.stepped = true
            end
        end
    end

    -- All five pages' background upkeep runs every cycle - see header
    -- note on why this is safe (no edits can land on a hidden page).
    egWakeupTick(widget)
    sgWakeupTick(widget)

    if lcd and lcd.invalidate then lcd.invalidate() end
end

local function paint(widget)
    local w, h = lcd.getWindowSize()
    if not w or not h then return end

    -- Dashboard widgets can be dropped into small zones, unlike the old
    -- always-full-screen system tool - refuse to cram tabs/cells/graphs
    -- into a space too small to tap reliably (KB PFD "Full screen only"
    -- idiom).
    if w < MIN_W or h < MIN_H then
        lcd.color(TAB_BG)
        lcd.drawFilledRectangle(0, 0, w, h)
        lcd.font(FONT_S)
        lcd.color(TAB_TEXT)
        local l1 = "Full screen widget only"
        local w1 = lcd.getTextSize(l1)
        lcd.drawText(math.floor((w - w1) / 2), math.floor(h / 2) - 14, l1)
        lcd.font(FONT_XS)
        local l2 = string.format("this zone: %dx%d (need %dx%d)", w, h, MIN_W, MIN_H)
        local w2 = lcd.getTextSize(l2)
        lcd.drawText(math.floor((w - w2) / 2), math.floor(h / 2) + 6, l2)
        return
    end

    widget.tabZones = {}

    lcd.color(TAB_BG)
    lcd.drawFilledRectangle(0, 0, w, h)

    drawTabBar(widget, w)

    local contentY = TAB_H
    local contentH = h - TAB_H

    if widget.page == PAGE_EXPO then
        widget.sgZones   = {}
        widget.cellRects = {}
        widget.cells     = {}
        egPaintExpo(widget, 0, contentY, w, contentH)
    elseif widget.page == PAGE_WEIGHT then
        widget.sgZones   = {}
        widget.cellRects = {}
        widget.cells     = {}
        egPaintWeight(widget, 0, contentY, w, contentH)
    elseif widget.page == PAGE_LEVEL_GAIN then
        widget.cells = {}
        sgPaintLevelGain(widget, 0, contentY, w, contentH)
    elseif widget.page == PAGE_LEVEL_OFFSET then
        widget.cells = {}
        sgPaintLevelOffset(widget, 0, contentY, w, contentH)
    else -- PAGE_RATE
        widget.cells = {}
        sgPaintRate(widget, 0, contentY, w, contentH)
    end
end

-- -----------------------------------------------------------------------
-- Touch: TOUCH_START only ARMS a zone (records it in widget.pressed for
-- the pressed-highlight + hold-to-repeat timing read by wakeup()). The
-- actual single-tap action fires on TOUCH_END, unless a hold already
-- repeated it - this matches the KB's confirmed-on-hardware finding that
-- widget taps must be applied on TOUCH_END, not TOUCH_START, to register
-- reliably. Every zone that claims TOUCH_START also claims the matching
-- TOUCH_END/cancel (returns true), so a button press can never leak
-- through as a stray unclaimed tap that pops open the options page
-- right after use. A TOUCH_START that hits nothing returns false and is
-- left unclaimed, which is what lets a tap on blank space (there's
-- plenty outside the tab bar's four edge-to-edge zones and each page's
-- own cells) open the widget's native options page instead.
-- -----------------------------------------------------------------------
local function event(widget, category, value, x, y)
    if category ~= EVT_TOUCH then return false end

    if value == TOUCH_START then
        for _, z in ipairs(widget.tabZones) do
            if x >= z.x and x <= z.x + z.w and y >= z.y and y <= z.y + z.h then
                widget.pressed   = { action = z.action }
                widget.pressTime = os.clock()
                widget.lastRpt   = nil
                widget.stepped   = false
                lcd.invalidate()
                return true
            end
        end

        if isSgPage(widget.page) then
            for _, z in ipairs(widget.sgZones or {}) do
                if x >= z.x and x <= z.x + z.w and y >= z.y and y <= z.y + z.h then
                    widget.pressed   = { action = z.action }
                    widget.pressTime = os.clock()
                    widget.lastRpt   = nil
                    widget.stepped   = false
                    lcd.invalidate()
                    return true
                end
            end
            for key, rect in pairs(widget.cellRects or {}) do
                if x >= rect.x and x <= rect.x + rect.w and
                   y >= rect.y and y <= rect.y + rect.h then
                    local dir = (y < rect.y + math.floor(rect.h / 2)) and 1 or -1
                    widget.pressed   = { page = widget.page, key = key, dir = dir }
                    widget.pressTime = os.clock()
                    widget.lastRpt   = nil
                    widget.stepped   = false
                    lcd.invalidate()
                    return true
                end
            end
        elseif isEgPage(widget.page) then
            -- widget.cells is keyed by row (1-3)
            for idx, rect in ipairs(widget.cells or {}) do
                if rect and x >= rect.x and x <= rect.x + rect.w and
                            y >= rect.y and y <= rect.y + rect.h then
                    local dir = (y < rect.y + math.floor(rect.h / 2)) and 1 or -1
                    widget.pressed   = { page = widget.page, idx = idx, dir = dir }
                    widget.pressTime = os.clock()
                    widget.lastRpt   = nil
                    widget.stepped   = false
                    lcd.invalidate()
                    return true
                end
            end
        end

        return false
    end

    -- Not a TOUCH_START: if a zone armed on the way down, this touch
    -- belongs to us regardless of what value this event carries.
    if widget.pressed then
        if value == TOUCH_END then
            -- Finger actually lifted: apply the single-tap action (unless
            -- a hold already repeated it in wakeup()), then release the
            -- zone.
            local p = widget.pressed
            if not widget.stepped then
                if p.action then
                    p.action()
                elseif p.idx then
                    local row = p.idx
                    local col = egColForPage(p.page)
                    egSetValue(widget, row, col, egGetValue(row, col) + p.dir)
                elseif p.key then
                    sgChangeValue(p.key, p.dir)
                end
            end
            widget.pressed, widget.pressTime, widget.lastRpt, widget.stepped = nil, nil, nil, nil
            lcd.invalidate()
        end
        -- TOUCH_MOVE (finger jitter during a tap/hold) must NOT clear the
        -- armed press - doing so would drop the zone before the matching
        -- TOUCH_END arrives, leaving that release unclaimed and letting
        -- Ethos treat it as a stray tap that opens the options page right
        -- after a button press (the exact bug this comment is guarding
        -- against - confirmed reproducible: a press followed by a second
        -- press would pop the options page instead of registering).
        return true
    end

    return false
end

-- =====================================================================
-- Registration
-- =====================================================================
local function read(widget)
    stgLoadConfig()
end

local function write(widget)
    stgSaveConfig()
end

local function init()
    system.registerWidget({
        key        = "RaExStb",
        name       = "Rate/Exp/Stab Panel",
        create     = create,
        paint      = paint,
        wakeup     = wakeup,
        event      = event,
        configure  = configure,
        read       = read,
        write      = write,
        persistent = true,
        title      = false,
    })
end

return { init = init }
