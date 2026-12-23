--@name Supra
--@shared

-- CHANGE THIS to the raw GitHub folder that holds car.bin and the .png files (end with /)
local BASE = "https://raw.githubusercontent.com/YOURNAME/YOURREPO/main/supra/"
local VERSION = "1" -- change after you update the files, so old temp textures aren't reused

local MODEL = "models/hunter/plates/plate2x4.mdl" -- invisible chassis
local H = 20 -- chassis height above the ground

if SERVER then
    local TOP_SPEED, ACCEL, BRAKE = 1400, 500, 800
    local STEER, GRIP, MASS = 34, 9, 1000
    local TRAVEL, SPRING, DAMP = 26, 25, 4

    local o = owner()
    local yaw = o:getEyeAngles().y
    local pos = o:getPos() + Angle(0, yaw, 0):getForward() * 180 + Vector(0, 0, H + 10)
    local car = prop.create(pos, Angle(0, yaw - 90, 0), MODEL, true)

    -- car space: x forward, y left, z up from the ground
    local function toWorld(x, y, z) return car:localToWorld(Vector(-y, x, z - H)) end

    local seat = prop.createSeat(toWorld(-12, 14, 12), car:getAngles(), "models/nova/airboat_seat.mdl", true)
    seat:setParent(car)
    seat:setColor(Color(0, 0, 0, 0))
    car:setColor(Color(0, 0, 0, 0))
    car:setMass(MASS)
    car:setFrozen(false)

    local wheels = { { 50, 30 }, { 50, -30 }, { -50, 30 }, { -50, -30 } }
    local steer, last, nextSend = 0, timer.curtime(), 0

    hook.add("think", "drive", function()
        if not (car:isValid() and seat:isValid()) then return end
        local now = timer.curtime()
        local dt = math.min(now - last, 0.05)
        last = now
        if dt <= 0 then return end

        local driver = seat:getDriver()
        local driving = driver and driver:isValid()
        local function key(k) return driving and driver:keyDown(k) end
        local throttle = (key(IN_KEY.FORWARD) and 1 or 0) - (key(IN_KEY.BACK) and 1 or 0)
        local turn = (key(IN_KEY.MOVELEFT) and 1 or 0) - (key(IN_KEY.MOVERIGHT) and 1 or 0)
        local handbrake = key(IN_KEY.JUMP) or not driving

        local origin, vel = car:getPos(), car:getVelocity()
        local spinW = car:localToWorld(car:getAngleVelocity()) - origin
        spinW = spinW * (math.pi / 180)
        local fwd = toWorld(1, 0, H) - toWorld(0, 0, H)
        local up = car:getUp()
        local speed = vel:dot(fwd)

        local target = turn * STEER / (1 + math.abs(speed) / 700)
        steer = steer + math.clamp(target - steer, -120 * dt, 120 * dt)

        for i, w in ipairs(wheels) do
            local top = toWorld(w[1], w[2], H)
            local tr = trace.line(top, top - up * TRAVEL, { car, seat, driver })
            if tr.Hit then
                local function pointVel(p) return car:getVelocity() + spinW:cross(p - origin) end
                local push = (TRAVEL - tr.Fraction * TRAVEL) * SPRING - pointVel(top):dot(up) * DAMP
                if push > 0 then car:applyForceOffset(up * (push * MASS * dt), top) end

                local ang = math.rad(i <= 2 and steer or 0)
                local left = toWorld(0, 1, H) - toWorld(0, 0, H)
                local wf = fwd * math.cos(ang) + left * math.sin(ang)
                local ws = left * math.cos(ang) - fwd * math.sin(ang)
                local at = toWorld(w[1], w[2], H - 2)
                local v = pointVel(at)

                local grip = (handbrake and i > 2 and driving) and 2 or GRIP
                local side = math.clamp(-v:dot(ws) * grip / 4, -220, 220)

                local drive = 0
                if handbrake and (i > 2 or not driving) then
                    drive = math.clamp(-v:dot(wf) * 3, -BRAKE / 4, BRAKE / 4)
                elseif throttle ~= 0 and speed * throttle < -20 then
                    drive = throttle * BRAKE / 4
                elseif i > 2 and throttle ~= 0 then
                    local limit = throttle > 0 and TOP_SPEED or TOP_SPEED * 0.3
                    if math.abs(speed) < limit then drive = throttle * ACCEL / 2 end
                elseif throttle == 0 then
                    drive = math.clamp(-v:dot(wf) * 0.4, -40, 40)
                end

                car:applyForceOffset((wf * drive + ws * side) * (MASS * dt), at)
            end
        end

        if now >= nextSend then
            nextSend = now + 0.1
            net.start("steer")
            net.writeFloat(steer)
            net.send(nil, true)
        end
    end)

    net.receive("ready", function(_, ply)
        net.start("car")
        net.writeEntity(car)
        net.send(ply)
    end)
    return
end

---------------------------------------------------------------- CLIENT
local PERMS = { "http.get", "file.writeTemp", "material.create", "material.imagecreate",
    "mesh", "hologram.create" }

local COLORS = {
    black = Vector(0.02, 0.02, 0.02), calliper = Vector(0.5, 0.03, 0.02),
    glass = Vector(0.03, 0.04, 0.05), red = Vector(0.6, 0, 0), orange = Vector(0.8, 0.25, 0),
}
local CUTOUT = { engine = true, interior = true, grille1 = true, grille4 = true }

local car, root, steer, spin = nil, nil, 0, 0
local wheelHolos, wheelPos, radius = {}, {}, 12.7

local function fetch(url)
    local result, err
    while not http.canRequest() do coroutine.yield() end
    http.get(url, function(body, _, _, code)
        if code == 200 then result = body else err = "HTTP " .. code end
    end, function(e) err = e end)
    while not (result or err) do coroutine.yield() end
    if err then error("download failed: " .. url .. " (" .. tostring(err) .. ")") end
    return result
end

local function pause()
    if cpuTotalAverage() > cpuMax() * 0.4 then coroutine.yield() end
end

local function makeMaterial(name)
    local color = COLORS[name]
    if not color then
        local path = file.writeTemp("supra" .. VERSION .. "_" .. name .. ".png", fetch(BASE .. name .. ".png"))
        local params = "vertexlitgeneric mips smooth noclamp nocull"
        if CUTOUT[name] then params = params .. " alphatest" end
        return material.createFromImage(path, params)
    end
    local m = material.create("VertexLitGeneric")
    m:setTexture("$basetexture", "models/debug/debugwhite")
    m:setVector("$color2", color)
    if name == "glass" then
        m:setInt("$flags", 2097152 + 8192) -- translucent, two sided
        m:setFloat("$alpha", 0.45)
    else
        m:setInt("$flags", 8192)
    end
    return m
end

local function load()
    local d = fetch(BASE .. "car.bin")
    assert(string.sub(d, 1, 4) == "CAR1", "car.bin is wrong, check BASE")
    local p = 5
    local function u8() local a = string.byte(d, p) p = p + 1 return a end
    local function u16() local a, b = string.byte(d, p, p + 1) p = p + 2 return a + b * 256 end
    local function s16() local v = u16() return v < 32768 and v or v - 65536 end
    local function s8() local v = u8() return v < 128 and v or v - 256 end

    radius = u16() / 100
    for i = 1, 4 do wheelPos[i] = Vector(s16() / 100, s16() / 100, s16() / 100) end
    local names, mats = {}, {}
    for i = 1, u8() do
        local n = u8()
        names[i] = string.sub(d, p, p + n - 1)
        p = p + n
    end
    for i, n in ipairs(names) do mats[i] = makeMaterial(n) end

    local function holo(pos, parent)
        local h = holograms.create(pos, root:getAngles(), "models/holograms/cube.mdl")
        h:setParent(parent)
        return h
    end

    local count = u16()
    for c = 1, count do
        local part, spins, mat, nv, ni, um = u8(), u8(), u8() + 1, u16(), u16(), u16()
        local us, verts, tris = um / 65535, {}, {}
        for i = 1, nv do
            local pos = Vector(s16() / 100, s16() / 100, s16() / 100)
            local normal = Vector(s8() / 127, s8() / 127, s8() / 127)
            verts[i] = { pos = pos, normal = normal, u = u16() * us, v = u16() * us }
            if i % 50 == 0 then pause() end
        end
        for i = 1, ni do
            tris[i] = verts[u16() + 1]
            if i % 100 == 0 then pause() end
        end
        local m = mesh.createFromTable(tris, true)
        local h = holo(part == 0 and root:getPos() or root:localToWorld(wheelPos[part]), root)
        h:setMesh(m)
        h:setMeshMaterial(mats[mat])
        if names[mat] == "glass" then h:setRenderGroup(RENDERGROUP.TRANSLUCENT) end
        if part > 0 then wheelHolos[#wheelHolos + 1] = { h = h, part = part, spins = spins == 1 } end
        if c % 10 == 0 then print("Supra: " .. c .. "/" .. count) end
        coroutine.yield()
    end
    print("Supra loaded. Sit in it: aim at the driver's side and press E.")
end

local function start()
    root = holograms.create(car:localToWorld(Vector(0, 0, -H)), car:localToWorldAngles(Angle(0, 90, 0)),
        "models/holograms/cube.mdl")
    root:setParent(car)
    root:setColor(Color(0, 0, 0, 0))

    local co, done = coroutine.wrap(function() load() return true end), false
    hook.add("think", "load", function()
        while not done and cpuTotalAverage() < cpuMax() * 0.4 do
            done = co()
            if not done then break end
        end
        if done then hook.remove("think", "load") end
    end)

    hook.add("think", "wheels", function()
        if not car:isValid() then return end
        local speed = car:getVelocity():dot(root:getForward())
        spin = (spin + math.deg(speed / radius) * timer.frametime()) % 360
        for _, w in ipairs(wheelHolos) do
            local s = w.part <= 2 and steer or 0
            w.h:setAngles(root:localToWorldAngles(Angle(w.spins and spin or 0, s, 0)))
        end
    end)
end

net.receive("steer", function() steer = net.readFloat() end)
net.receive("car", function()
    net.readEntity(function(ent)
        if ent and not car then car = ent start() end
    end)
end)

local function ready()
    net.start("ready")
    net.send()
end

local function allowed()
    for _, perm in ipairs(PERMS) do
        if not hasPermission(perm, perm == "http.get" and BASE or nil) then return false end
    end
    return true
end

if allowed() then
    ready()
else
    setupPermissionRequest(PERMS, "Loads and shows a drivable Supra", true)
    print("Supra: use the chip (press E on it) to allow permissions.")
    hook.add("permissionrequest", "go", function()
        if allowed() then ready() end
    end)
end
