--[[
    sata - Sneak Attack / Trick Attack lineup radar for Ashita v4.
    Read-only: it only reads positions from client memory and draws a window.
    It sends nothing to the server.

    Rules match LandSandBoat (battleutils.cpp / common/utils.cpp):
      Sneak Attack : you are inside a 90 degree cone behind the mob
                     (behind(you, mob, 64): more than 96 of 128 angle units off its facing).
      Trick Attack : a living party/alliance member (or trust) is closer to the mob than you,
                     at least 0.5 yalms from it, and within 8 angle units (about 11.25 degrees)
                     of the line from the mob to you. The nearest one that fits gets the hate.
      SATA         : both at once, so the partner has to stand on the mob's back side too.

    Commands:
      /sata              toggle the window
      /sata always       show on every job (default: only when THF main or sub)
      /sata range <y>    radar radius in yalms (default 10)
      /sata size <px>    radar size in pixels (default 240)
      /sata lock         lock or unlock the window position
      /sata debug        print raw angles to chat once
      /sata world        toggle the lines drawn on the ground from the mob
      /sata radar        toggle the radar window
      /sata flipz        calibration: flip height if the ground lines float or sink
      /sata when         toggle: show only near SA/TA ready (default) or all the time
      /sata lead <sec>   how many seconds before SA/TA is ready to start showing (default 8)
      /sata style        toggle clean (default) or full drawing
      /sata ring         toggle the target ring (shown on every mob you target, any job)
      /sata ringsize <x> ring size multiplier (default 1.0)
      /sata thick <px>   ring line thickness (default 4)
      /sata cam [auto|begin|present]  where the camera is read from (calibration)
      /sata dot          toggle a calibration dot at your feet
      Target ring ideas (rear arc, TP/cast pulse, model-size ring) borrowed from FarplaneUI.
]]

addon.name    = 'sata'
addon.author  = 'Swif'
addon.version = '1.3'
addon.desc    = 'Sneak Attack / Trick Attack lineup radar (read-only)'

require('common')
local imgui    = require('imgui')
local settings = require('settings')
local ffi      = require('ffi')
local d3d8     = require('d3d8')

local defaults = T{
    visible = true,
    always  = false,
    range   = 10,
    size    = 240,
    locked  = false,
    world   = true,
    radar   = true,
    flipz   = false,
    onlyReady = true,
    lead    = 8,
    clean   = true,
    ring    = true,
    ringScale = 1.0,
    thick   = 4,
    cam     = 'auto',
    dot     = false,
}
local cfg = settings.load(defaults)

local UNIT        = 256 / (2 * math.pi)   -- radians to server angle units
local SA_LIMIT    = 96                    -- behind() with cone 64: |facing diff| > 128 - 32
local TA_DEVIANCE = 8                     -- worldAngleMaxDeviance
local TA_MIN_DIST = 0.5                   -- worldAngleMinDistance
local BUFF_SA, BUFF_TA, BUFF_HIDE = 65, 87, 76
local debugOnce = false

-- colors
local function col(r, g, b, a) return imgui.GetColorU32({ r, g, b, a or 1 }) end
local C = {}
local function initColors()
    C.bg      = col(0.08, 0.08, 0.10, 0.85)
    C.ring    = col(0.35, 0.35, 0.40, 0.6)
    C.front   = col(0.85, 0.25, 0.25, 0.18)
    C.saZone  = col(0.20, 0.80, 0.35, 0.22)
    C.saEdge  = col(0.20, 0.80, 0.35, 0.7)
    C.taWedge = col(0.95, 0.80, 0.25, 0.20)
    C.ray     = col(0.95, 0.80, 0.25, 0.55)
    C.rayBad  = col(0.6, 0.6, 0.6, 0.25)
    C.mob     = col(0.90, 0.30, 0.30, 1)
    C.me      = col(0.35, 0.75, 1.00, 1)
    C.member  = col(0.85, 0.85, 0.85, 1)
    C.partner = col(1.00, 0.85, 0.20, 1)
    C.text    = col(0.9, 0.9, 0.9, 1)
end

-- helpers ---------------------------------------------------------------
-- world angle from A to B in the server's convention (radians, clockwise from east)
local function worldAngle(ax, ay, bx, by)
    return -(math.atan2 or math.atan)(by - ay, bx - ax)
end

local function wrap(a)   -- to (-pi, pi]
    a = (a + math.pi) % (2 * math.pi) - math.pi
    if a <= -math.pi then a = a + 2 * math.pi end
    return a
end

local function units(a) return math.abs(wrap(a)) * UNIT end

local function dist3(a, b)
    local dx, dy, dz = a.x - b.x, a.y - b.y, a.z - b.z
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

local function hasBuff(id)
    local buffs = AshitaCore:GetMemoryManager():GetPlayer():GetBuffs()
    if buffs == nil then return false end
    for _, b in pairs(buffs) do if b == id then return true end end
    return false
end

-- seconds until an ability is ready (0 = ready); 'nil' never happens, missing = ready
local function recastLeft(name)
    local rc  = AshitaCore:GetMemoryManager():GetRecast()
    local res = AshitaCore:GetResourceManager()
    for x = 1, 31 do
        local id, t = rc:GetAbilityTimerId(x), rc:GetAbilityTimer(x)
        if id ~= 0 and t > 0 then
            local a = res:GetAbilityByTimerId(id)
            if a ~= nil and a.Name[1] == name then return t / 60 end
        end
    end
    return 0
end

-- true when SA or TA is ready (or about to be), or one of them is already up
local function inWindow()
    if not cfg.onlyReady then return true end
    if hasBuff(BUFF_SA) or hasBuff(BUFF_TA) then return true end
    return recastLeft('Sneak Attack') <= cfg.lead or recastLeft('Trick Attack') <= cfg.lead
end

local function readEntity(ent, idx)
    if idx == nil or idx == 0 then return nil end
    local x = ent:GetLocalPositionX(idx)
    local y = ent:GetLocalPositionY(idx)
    if x == nil or (x == 0 and y == 0) then return nil end
    return {
        idx  = idx,
        x    = x,
        y    = y,
        z    = ent:GetLocalPositionZ(idx),
        yaw  = ent:GetLocalPositionYaw(idx),
        hpp  = ent:GetHPPercent(idx),
        name = ent:GetName(idx) or '?',
    }
end

local function shouldShow()
    if not cfg.visible then return false end
    if cfg.always then return true end
    local p = AshitaCore:GetMemoryManager():GetPlayer()
    return p:GetMainJob() == 6 or p:GetSubJob() == 6
end

-- core math ---------------------------------------------------------------
local function evaluate()
    local mm  = AshitaCore:GetMemoryManager()
    local ent = mm:GetEntity()
    local tgt = mm:GetTarget()
    local party = mm:GetParty()

    local tidx = tgt:GetTargetIndex(tgt:GetIsSubTargetActive())
    if tidx == nil or tidx == 0 then return nil end
    if bit.band(ent:GetSpawnFlags(tidx) or 0, 0x10) == 0 then return nil end   -- mobs only

    local mob = readEntity(ent, tidx)
    local me  = readEntity(ent, party:GetMemberTargetIndex(0))
    if mob == nil or me == nil then return nil end

    local r = { mob = mob, me = me, members = {} }

    -- Sneak Attack
    local myAngle = worldAngle(mob.x, mob.y, me.x, me.y)
    r.meRel   = wrap(myAngle - mob.yaw)          -- 0 = in front, +/-pi = behind, + = clockwise
    r.meUnits = units(r.meRel)
    r.saOK    = r.meUnits > SA_LIMIT
    r.meDist  = dist3(me, mob)

    -- Trick Attack candidates
    local myZone = party:GetMemberZone(0)
    for i = 1, 17 do
        if party:GetMemberIsActive(i) == 1 and party:GetMemberZone(i) == myZone then
            local m = readEntity(ent, party:GetMemberTargetIndex(i))
            if m ~= nil and m.hpp > 0 then
                m.name  = party:GetMemberName(i) or m.name
                local a = worldAngle(mob.x, mob.y, m.x, m.y)
                m.rel   = wrap(a - mob.yaw)
                m.dist  = dist3(m, mob)
                m.off   = wrap(a - myAngle)                  -- angle off your line
                m.offU  = units(m.off)
                m.inLine = m.offU <= TA_DEVIANCE
                m.closer = m.dist >= TA_MIN_DIST and m.dist < r.meDist
                m.ta     = m.inLine and m.closer
                m.backside = units(m.rel) > SA_LIMIT          -- a SATA line through them exists
                table.insert(r.members, m)
            end
        end
    end

    -- the server picks the nearest qualifying member
    table.sort(r.members, function(a, b) return a.dist < b.dist end)
    for _, m in ipairs(r.members) do
        if m.ta then r.partner = m; break end
    end

    -- best member to line up on for SATA: on the mob's back side, smallest turn for you
    local best
    for _, m in ipairs(r.members) do
        if m.backside and m.dist >= TA_MIN_DIST then
            if best == nil or math.abs(m.off) < math.abs(best.off) then best = m end
        end
    end
    r.guide = best

    if debugOnce then
        debugOnce = false
        print(string.format('[sata] recast SA %.1fs  TA %.1fs', recastLeft('Sneak Attack'), recastLeft('Trick Attack')))
        print(string.format('[sata] mob yaw %.2f  you rel %.1f deg (%.0f units, need >%d)  dist %.1f',
            mob.yaw, math.deg(r.meRel), r.meUnits, SA_LIMIT, r.meDist))
        for _, m in ipairs(r.members) do
            print(string.format('[sata]   %s rel %.1f deg  off-line %.1f units  dist %.1f  TA=%s',
                m.name, math.deg(m.rel), m.offU, m.dist, tostring(m.ta)))
        end
    end
    return r
end

-- drawing -----------------------------------------------------------------
local function fan(dl, cx, cy, radius, a0, a1, color)
    -- a0..a1 are bearings relative to mob facing (0 = up, + = clockwise)
    local steps = math.max(6, math.floor(math.abs(a1 - a0) / 0.08))
    local px, py
    for s = 0, steps do
        local a = a0 + (a1 - a0) * s / steps
        local x, y = cx + math.sin(a) * radius, cy - math.cos(a) * radius
        if px then dl:AddTriangleFilled({ cx, cy }, { px, py }, { x, y }, color) end
        px, py = x, y
    end
end

local function toScreen(cx, cy, scale, rel, d)
    return cx + math.sin(rel) * d * scale, cy - math.cos(rel) * d * scale
end

local function strafe(delta)
    -- delta > 0 means you need to move clockwise around the mob; facing the mob that is your left
    return delta > 0 and 'left' or 'right'
end

local function draw(r)
    local size  = cfg.size
    local flags = bit.bor(ImGuiWindowFlags_NoTitleBar, ImGuiWindowFlags_AlwaysAutoResize,
        ImGuiWindowFlags_NoScrollbar, ImGuiWindowFlags_NoFocusOnAppearing)
    if cfg.locked then flags = bit.bor(flags, ImGuiWindowFlags_NoMove) end

    imgui.SetNextWindowBgAlpha(0.0)
    if not imgui.Begin('sata##radar', true, flags) then imgui.End(); return end

    local ox, oy = imgui.GetCursorScreenPos()
    local dl = imgui.GetWindowDrawList()
    local cx, cy = ox + size / 2, oy + size / 2
    local R = size / 2 - 4
    local scale = R / cfg.range

    dl:AddCircleFilled({ cx, cy }, R, C.bg, 48)
    dl:AddCircle({ cx, cy }, R, C.ring, 48)
    dl:AddCircle({ cx, cy }, R / 2, C.ring, 48)

    -- mob front (red) and SA zone (green): 90 degrees each side of dead astern = 135..180
    local saEdge = SA_LIMIT / UNIT
    fan(dl, cx, cy, R, -math.pi / 4, math.pi / 4, C.front)
    fan(dl, cx, cy, R, saEdge, 2 * math.pi - saEdge, C.saZone)
    for _, a in ipairs({ saEdge, -saEdge }) do
        local x, y = toScreen(cx, cy, scale, a, cfg.range)
        dl:AddLine({ cx, cy }, { x, y }, C.saEdge, 1)
    end

    -- TA wedge along your line
    local taHalf = TA_DEVIANCE / UNIT
    fan(dl, cx, cy, math.min(R, r.meDist * scale), r.meRel - taHalf, r.meRel + taHalf, C.taWedge)

    -- SATA rays: from the mob out through each member, beyond them
    for _, m in ipairs(r.members) do
        local x1, y1 = toScreen(cx, cy, scale, m.rel, m.dist)
        local x2, y2 = toScreen(cx, cy, scale, m.rel, cfg.range)
        dl:AddLine({ x1, y1 }, { x2, y2 }, m.backside and C.ray or C.rayBad, 2)
    end

    -- mob with facing arrow
    dl:AddCircleFilled({ cx, cy }, 6, C.mob, 16)
    dl:AddTriangleFilled({ cx, cy - 16 }, { cx - 5, cy - 7 }, { cx + 5, cy - 7 }, C.mob)

    -- members
    for _, m in ipairs(r.members) do
        local x, y = toScreen(cx, cy, scale, m.rel, math.min(m.dist, cfg.range))
        local c = (r.partner == m) and C.partner or C.member
        dl:AddCircleFilled({ x, y }, 5, c, 12)
        dl:AddText({ x + 7, y - 7 }, c, m.name)
    end

    -- you
    local mx, my = toScreen(cx, cy, scale, r.meRel, math.min(r.meDist, cfg.range))
    dl:AddCircleFilled({ mx, my }, 6, C.me, 12)
    dl:AddCircle({ mx, my }, 8, C.me, 12)

    imgui.Dummy({ size, size })

    -- status lines
    local hide = hasBuff(BUFF_HIDE)
    local saTxt
    if r.saOK or hide then
        saTxt = hide and 'SA: OK (Hide)' or 'SA: OK  behind'
        imgui.TextColored({ 0.3, 0.9, 0.4, 1 }, saTxt)
    else
        local need = saEdge - math.abs(r.meRel)
        imgui.TextColored({ 0.95, 0.4, 0.4, 1 }, string.format('SA: NO  strafe %s ~%d deg',
            strafe(r.meRel), math.ceil(math.deg(need)) + 1))
    end

    if r.partner then
        imgui.TextColored({ 1.0, 0.85, 0.2, 1 }, 'TA: ' .. r.partner.name)
    elseif r.guide then
        local g = r.guide
        local hint = string.format('strafe %s ~%d deg', strafe(g.off), math.max(1, math.floor(math.deg(math.abs(g.off)) - 11)))
        if g.offU <= TA_DEVIANCE then
            hint = (g.dist >= r.meDist) and 'step back' or 'too close to mob'
        end
        imgui.TextColored({ 0.95, 0.6, 0.3, 1 }, 'TA: none  line up on ' .. g.name .. ', ' .. hint)
    else
        imgui.TextColored({ 0.6, 0.6, 0.6, 1 }, 'TA: nobody on the mob\'s back side')
    end

    if (r.saOK or hide) and r.partner then
        imgui.TextColored({ 0.3, 1.0, 0.5, 1 }, '>> SATA READY <<')
    end

    local sa, ta = hasBuff(BUFF_SA), hasBuff(BUFF_TA)
    if sa or ta then
        imgui.TextDisabled(string.format('active: %s%s', sa and 'SA ' or '', ta and 'TA' or ''))
    end
    imgui.End()
end


-- world overlay: lines on the ground starting at the targeted mob ----------
local MKEYS = { '_11','_12','_13','_14','_21','_22','_23','_24','_31','_32','_33','_34','_41','_42','_43','_44' }
local camCache = { begin = nil }
local function readCam()
    local dev = d3d8.get_device()
    if dev == nil then return nil end
    local _, view = dev:GetTransform(2)
    local _, proj = dev:GetTransform(3)
    local _, vp   = dev:GetViewport()
    if view == nil or proj == nil or vp == nil then return nil end
    -- a 3D perspective camera has _34 = 1 and _44 = 0; the menus use a flat (orthographic) one
    if math.abs(proj._34) < 0.5 or math.abs(proj._44) > 0.01 then return nil end
    local c = { v = {}, p = {}, vp = { X = vp.X, Y = vp.Y, Width = vp.Width, Height = vp.Height } }
    for _, k in ipairs(MKEYS) do c.v[k] = view[k]; c.p[k] = proj[k] end
    return c
end
-- the 3D scene's camera, grabbed when the game starts drawing the scene (the end of the frame
-- may already hold the menus' camera, which put the old ground lines in the wrong place)
ashita.events.register('d3d_beginscene', 'sata_beginscene', function(isRenderingBackBuffer)
    if isRenderingBackBuffer == false then return end
    local ok, c = pcall(readCam)
    if ok and c then camCache.begin = c end
end)
local function getCamera()
    if cfg.cam == 'begin' then return camCache.begin end
    if cfg.cam == 'present' then return readCam() end
    return camCache.begin or readCam()
end

-- game x / north / height  ->  screen x, y   (nil when behind the camera)
local function project(cam, x, north, h)
    if cfg.flipz then h = -h end
    local px, py, pz = x, h, north            -- FFXI world space is x, height, north
    local v, p = cam.v, cam.p
    local vx = px * v._11 + py * v._21 + pz * v._31 + v._41
    local vy = px * v._12 + py * v._22 + pz * v._32 + v._42
    local vz = px * v._13 + py * v._23 + pz * v._33 + v._43
    local cx = vx * p._11 + vy * p._21 + vz * p._31 + p._41
    local cy = vx * p._12 + vy * p._22 + vz * p._32 + p._42
    local cw = vx * p._14 + vy * p._24 + vz * p._34 + p._44
    if cw <= 0.1 then return nil end
    local sx = cam.vp.X + (cx / cw + 1) * 0.5 * cam.vp.Width
    local sy = cam.vp.Y + (1 - cy / cw) * 0.5 * cam.vp.Height
    return sx, sy
end

-- point on the ground at a bearing (relative to mob facing) and distance from the mob
local function groundPoint(r, rel, d)
    local a = r.mob.yaw + rel
    return r.mob.x + math.cos(a) * d, r.mob.y - math.sin(a) * d
end

local function worldLine(fg, cam, r, ax, ay, bx, by, color, thick)
    local x1, y1 = project(cam, ax, ay, r.mob.z)
    local x2, y2 = project(cam, bx, by, r.mob.z)
    if x1 and x2 then fg:AddLine({ x1, y1 }, { x2, y2 }, color, thick or 2) end
end

local function worldFan(fg, cam, r, a0, a1, d, color)
    local steps = math.max(4, math.floor(math.abs(a1 - a0) / 0.1))
    local ox, oy = project(cam, r.mob.x, r.mob.y, r.mob.z)
    if not ox then return end
    local px, py
    for s = 0, steps do
        local gx, gy = groundPoint(r, a0 + (a1 - a0) * s / steps, d)
        local x, y = project(cam, gx, gy, r.mob.z)
        if x and px then fg:AddTriangleFilled({ ox, oy }, { px, py }, { x, y }, color) end
        px, py = x, y
    end
end

local function worldCircle(fg, cam, r, gx, gy, radius, color)
    local px, py
    for s = 0, 24 do
        local a = s / 24 * 2 * math.pi
        local x, y = project(cam, gx + math.cos(a) * radius, gy + math.sin(a) * radius, r.mob.z)
        if x and px then fg:AddLine({ px, py }, { x, y }, color, 2) end
        px, py = x, y
    end
end

local function drawWorld(r, cam)
    local fg = imgui.GetForegroundDrawList()
    local len = 6
    local saEdge = SA_LIMIT / UNIT
    local mx, my = r.mob.x, r.mob.y
    local hide  = hasBuff(BUFF_HIDE)
    local saOK  = r.saOK or hide
    local ready = saOK and r.partner ~= nil

    -- mob facing (the target ring's arrow shows it when the ring is on)
    if not cfg.ring then
        local fx, fy = groundPoint(r, 0, 2)
        worldLine(fg, cam, r, mx, my, fx, fy, C.mob, 2)
    end

    if cfg.clean then
        -- Sneak Attack zone as two thin edge lines, only while you are outside it
        if not saOK then
            for _, a in ipairs({ saEdge, -saEdge }) do
                local gx, gy = groundPoint(r, a, len)
                worldLine(fg, cam, r, mx, my, gx, gy, C.saEdge, 1.5)
            end
        end
        -- one ray only: your current partner, or the best member to line up on
        local m = r.partner or r.guide
        if m then
            local x2, y2 = groundPoint(r, m.rel, math.max(m.dist + 4, len))
            local c = ready and col(0.3, 1.0, 0.5, 0.9) or C.ray
            worldLine(fg, cam, r, mx, my, x2, y2, c, ready and 3 or 2)
            if not r.partner then
                local gx, gy = groundPoint(r, m.rel, m.dist + 1.5)
                worldCircle(fg, cam, r, gx, gy, 0.5, C.partner)
            end
        end
    else
        worldFan(fg, cam, r, saEdge, 2 * math.pi - saEdge, len, C.saZone)
        for _, a in ipairs({ saEdge, -saEdge }) do
            local gx, gy = groundPoint(r, a, len)
            worldLine(fg, cam, r, mx, my, gx, gy, C.saEdge, 2)
        end
        local taHalf = TA_DEVIANCE / UNIT
        worldFan(fg, cam, r, r.meRel - taHalf, r.meRel + taHalf, r.meDist, C.taWedge)
        for _, m in ipairs(r.members) do
            local x1, y1 = groundPoint(r, m.rel, m.dist)
            local x2, y2 = groundPoint(r, m.rel, math.max(m.dist + 4, len))
            worldLine(fg, cam, r, x1, y1, x2, y2, m.backside and C.ray or C.rayBad, m.backside and 3 or 1)
        end
        if r.guide and not r.partner then
            local gx, gy = groundPoint(r, r.guide.rel, r.guide.dist + 1.5)
            worldCircle(fg, cam, r, gx, gy, 0.6, C.partner)
        end
    end

    -- one short status line above the mob
    local tx, ty = project(cam, mx, my, r.mob.z)
    if tx then
        local txt, c
        if ready then
            txt, c = 'SATA', col(0.3, 1.0, 0.5, 1)
        elseif not saOK then
            txt, c = 'go behind', col(1.0, 0.45, 0.4, 1)
        else
            txt, c = r.guide and ('line up: ' .. r.guide.name) or 'no TA partner', col(1.0, 0.8, 0.3, 1)
        end
        fg:AddText({ tx - 20, ty - 60 }, c, txt)
    end
end


-- target ring (FarplaneUI-style): glow ring, facing arrow, rear arc, TP/cast pulse ---------
local pulse = { actor = 0, start = -100, kind = 0, label = '' }
local PULSE_DUR = 3.0
local function now() return os.clock() end

ashita.events.register('packet_in', 'sata_packet_in', function(e)
    if e.id ~= 0x028 then return end
    local ok, actor, cat = pcall(function()
        return ashita.bits.unpack_be(e.data_raw or e.data_modified_raw, 40, 32), ashita.bits.unpack_be(e.data_raw or e.data_modified_raw, 82, 4)
    end)
    if not ok then return end
    if cat == 7 or cat == 8 then            -- readies a TP move / starts casting
        pulse.actor, pulse.start, pulse.kind, pulse.label = actor, now(), (cat == 7) and 1 or 2, ''
    elseif (cat == 11 or cat == 4) and pulse.actor == actor then
        pulse.start = -100                   -- the move or spell went off
    end
end)

ashita.events.register('text_in', 'sata_text_in', function(e)
    if now() - pulse.start > 1.5 then return end
    local msg = (e.message_modified or e.message or ''):gsub('[\30\31].', '')
    local what = msg:match(' readies (.-)%.') or msg:match(' starts casting (.-)%.')
    if what then pulse.label = what end
end)

local function polyLine(fg, pts, color, w)
    for i = 2, #pts do
        local a, b = pts[i - 1], pts[i]
        if a and b and a ~= false and b ~= false then fg:AddLine(a, b, color, w) end
    end
end

-- screen points along an arc on the ground around the mob, angles relative to its facing
local function arcPoints(cam, r, rad, a0, a1, steps)
    local pts = {}
    for s = 0, steps do
        local gx, gy = groundPoint(r, a0 + (a1 - a0) * s / steps, rad)
        local x, y = project(cam, gx, gy, r.mob.z)
        pts[#pts + 1] = x and { x, y } or false
    end
    return pts
end

local function glowArc(fg, cam, r, rad, a0, a1, rgb, alpha, w)
    local steps = math.max(8, math.floor(math.abs(a1 - a0) / 0.06))
    local pts = arcPoints(cam, r, rad, a0, a1, steps)
    polyLine(fg, pts, col(rgb[1], rgb[2], rgb[3], 0.12 * alpha), w * 3.2)
    polyLine(fg, pts, col(rgb[1], rgb[2], rgb[3], 0.28 * alpha), w * 1.9)
    polyLine(fg, pts, col(rgb[1], rgb[2], rgb[3], 0.95 * alpha), w)
end

local function drawRing(r, cam)
    local fg  = imgui.GetForegroundDrawList()
    local ent = AshitaCore:GetMemoryManager():GetEntity()
    local ms  = ent:GetModelSize(r.mob.idx) or 0
    local rad = (ms > 0) and ms * 0.5 * cfg.ringScale or 1.0 * cfg.ringScale
    rad = math.max(0.6, math.min(8, rad))
    local w = cfg.thick

    local base = { 1.0, 0.86, 0.55 }                -- warm ivory
    local age = now() - pulse.start
    local sid = ent:GetServerId(r.mob.idx)
    local pulsing = age >= 0 and age < PULSE_DUR and pulse.actor == sid
    if pulsing then base = (pulse.kind == 1) and { 1.0, 0.36, 0.21 } or { 0.66, 0.49, 1.0 } end

    -- main ring with a small gap at the front, and an arrow in the gap
    local notch = 0.14
    glowArc(fg, cam, r, rad, notch, 2 * math.pi - notch, base, 1.0, w)
    local tgx, tgy = groundPoint(r, 0, rad * 1.30)
    local tip = { project(cam, tgx, tgy, r.mob.z) }
    local b1x, b1y = groundPoint(r, 0.20, rad * 0.98)
    local b2x, b2y = groundPoint(r, -0.20, rad * 0.98)
    local p1 = { project(cam, b1x, b1y, r.mob.z) }
    local p2 = { project(cam, b2x, b2y, r.mob.z) }
    if tip[1] and p1[1] and p2[1] then
        fg:AddTriangleFilled({ tip[1], tip[2] }, { p1[1], p1[2] }, { p2[1], p2[2] }, col(base[1], base[2], base[3], 0.95))
    end

    -- rear arc: the Sneak Attack zone (45 degrees either side of straight behind)
    local dx, dy = r.me.x - r.mob.x, r.me.y - r.mob.y
    local flat = math.sqrt(dx * dx + dy * dy)
    local rearIn = r.saOK and flat < rad + 3.0
    local saEdge = SA_LIMIT / UNIT
    local green = { 0.30, 1.0, 0.45 }
    glowArc(fg, cam, r, rad * 0.88, saEdge, 2 * math.pi - saEdge, green, rearIn and 1.0 or 0.45, rearIn and w * 1.4 or w * 0.8)

    -- TP move / cast: two waves growing out of the ring, and the move's name above it
    if pulsing then
        for k = 0, 1 do
            local ph = (age * 1.2 + k * 0.5) % 1.0
            local pts = arcPoints(cam, r, rad * (1 + ph * 0.35), 0, 2 * math.pi, 48)
            polyLine(fg, pts, col(base[1], base[2], base[3], (1 - ph) * 0.7), w * 0.8)
        end
        local tx, ty = project(cam, r.mob.x, r.mob.y, r.mob.z)
        if tx then
            local label = (pulse.label ~= '' and pulse.label) or ((pulse.kind == 1) and 'TP move!' or 'Casting!')
            fg:AddText({ tx - #label * 3.5 + 1, ty - 90 + 1 }, col(0, 0, 0, 0.9), label)
            fg:AddText({ tx - #label * 3.5, ty - 90 }, col(base[1], base[2], base[3], 1), label)
        end
    end

    if cfg.dot then
        local px, py = project(cam, r.me.x, r.me.y, r.me.z)
        if px then fg:AddCircleFilled({ px, py }, 6, col(0.2, 0.8, 1, 1), 12) end
    end
end

-- events ------------------------------------------------------------------
local colorsReady = false
ashita.events.register('d3d_present', 'sata_present', function()
    if not cfg.visible then return end
    local ok, r = pcall(evaluate)
    if not ok then
        if debugOnce then print('[sata] error: ' .. tostring(r)); debugOnce = false end
        return
    end
    if r == nil then return end
    if not colorsReady then initColors(); colorsReady = true end
    local cam = cfg.world and getCamera() or nil
    -- the target ring shows on every mob you target, on any job
    if cam and cfg.ring then
        local okr, err = pcall(drawRing, r, cam)
        if not okr and debugOnce then print('[sata] ring error: ' .. tostring(err)) end
    end
    -- the SATA guide only on THF (or /sata always), near Sneak Attack / Trick Attack ready
    if not shouldShow() or not inWindow() then return end
    if cam then
        local okw, err = pcall(drawWorld, r, cam)
        if not okw and debugOnce then print('[sata] world error: ' .. tostring(err)) end
    end
    if cfg.radar then draw(r) end
end)

ashita.events.register('command', 'sata_command', function(e)
    local args = e.command:args()
    if #args == 0 or args[1]:lower() ~= '/sata' then return end
    e.blocked = true
    local sub = (args[2] or ''):lower()
    if sub == '' then
        cfg.visible = not cfg.visible
        print('[sata] ' .. (cfg.visible and 'shown' or 'hidden'))
    elseif sub == 'always' then
        cfg.always = not cfg.always
        print('[sata] show on all jobs: ' .. tostring(cfg.always))
    elseif sub == 'range' and tonumber(args[3]) then
        cfg.range = math.max(3, tonumber(args[3]))
        print('[sata] range ' .. cfg.range .. ' yalms')
    elseif sub == 'size' and tonumber(args[3]) then
        cfg.size = math.max(120, tonumber(args[3]))
        print('[sata] size ' .. cfg.size .. ' px')
    elseif sub == 'lock' then
        cfg.locked = not cfg.locked
        print('[sata] locked: ' .. tostring(cfg.locked))
    elseif sub == 'world' then
        cfg.world = not cfg.world
        print('[sata] ground lines: ' .. tostring(cfg.world))
    elseif sub == 'radar' then
        cfg.radar = not cfg.radar
        print('[sata] radar: ' .. tostring(cfg.radar))
    elseif sub == 'flipz' then
        cfg.flipz = not cfg.flipz
        print('[sata] flipped height: ' .. tostring(cfg.flipz))
    elseif sub == 'when' then
        cfg.onlyReady = not cfg.onlyReady
        print('[sata] ' .. (cfg.onlyReady and ('showing only within ' .. cfg.lead .. 's of SA/TA ready') or 'showing all the time'))
    elseif sub == 'lead' and tonumber(args[3]) then
        cfg.lead = math.max(0, tonumber(args[3]))
        print('[sata] lead ' .. cfg.lead .. 's')
    elseif sub == 'style' then
        cfg.clean = not cfg.clean
        print('[sata] style: ' .. (cfg.clean and 'clean' or 'full'))
    elseif sub == 'ring' then
        cfg.ring = not cfg.ring
        print('[sata] target ring: ' .. tostring(cfg.ring))
    elseif sub == 'ringsize' and tonumber(args[3]) then
        cfg.ringScale = math.max(0.3, math.min(4, tonumber(args[3])))
        print('[sata] ring size x' .. cfg.ringScale)
    elseif sub == 'thick' and tonumber(args[3]) then
        cfg.thick = math.max(1, math.min(12, tonumber(args[3])))
        print('[sata] ring thickness ' .. cfg.thick .. ' px')
    elseif sub == 'cam' then
        local m = (args[3] or ''):lower()
        if m == 'auto' or m == 'begin' or m == 'present' then cfg.cam = m end
        local b, p = camCache.begin ~= nil, readCam() ~= nil
        print(string.format('[sata] camera: %s (scene-start camera %s, end-of-frame camera %s)', cfg.cam,
            b and 'found' or 'missing', p and 'found' or 'missing'))
    elseif sub == 'dot' then
        cfg.dot = not cfg.dot
        print('[sata] calibration dot: ' .. tostring(cfg.dot) .. ' (it should sit at your feet)')
    elseif sub == 'debug' then
        debugOnce = true
        print('[sata] printing one frame of angles (needs a mob targeted)')
    else
        print('[sata] /sata | world | radar | always | range <yalms> | size <px> | lock | flipz | when | lead <s> | style | ring | ringsize <x> | thick <px> | cam [auto|begin|present] | dot | debug')
    end
    settings.save()
end)
