-- Fracked_bhaptics
-- UE4SS Lua mod for FRACKED (nDreams, Unreal Engine 4.25, Steam version)
-- Triggers haptic feedback on bHaptics devices via bhaptics_wrapper.dll
--
-- NO HOOKS ON PURPOSE. The blueprints of this game are compiled to C++ ("nativized"), and that
-- code calls its functions directly, so UE4SS wouldn't notice most of the calls. Everything
-- here is read from the game's objects instead, in one loop.

-- From the bHaptics developer portal. While they are empty, the mod only logs
-- the effects instead of playing them.
local APP_ID  = "6b323e28613c59dc30b9f85b"
local API_KEY = "bGlhbJuK1233mzYMsH2p"

local MOD_VERSION = "1.0.0"  -- keep in sync with the release tag (v1.0.0)
local MOD_TAG     = "[Fracked_bhaptics] "
local DEBUG       = false     -- true: log effects, state changes and timing. Set to false for a release!

-- ─── Tuning ───────────────────────────────────────────────────────────────────

local PAUSE_MS      = 10     -- pause between two passes
local BLAST_MS      = 30     -- how often explosions are looked for
local SLOW_MS       = 100    -- camera shakes
local LEVELS_MS     = 500    -- how often the streamed levels are checked for new barrels, snowmobiles, ...
local SEARCH_MS     = 2000   -- how often the local player is searched for at the start
local READY_MS      = 1000   -- the same player has to be there for so long and for
local READY_PASSES  = 40     -- so many passes before any of its functions is called
local SETTLE_MS     = 1000   -- nothing but loops plays right after that, or after a pause

local LOW_HEALTH    = 0.35   -- heartbeat below this share of the maximum health
local HEARTBEAT_SLOW_MS = 2000   -- heartbeat interval just below LOW_HEALTH ...
local HEARTBEAT_FAST_MS = 1000   -- ... and close to death
local HEARTBEAT_FAST_AT = 0.05
local HEAL_MS       = 1000   -- healing: the pattern starts again after this time
local HEAL_POWER    = 0.7    -- and its intensity
local HEAL_WAIT_MS  = 2000   -- no healing effect so soon after a hit

local SHOT_MS       = 60     -- two shots of the same gun are at least so far apart
local COCK_MS       = 300    -- no shot so soon after the other hand held the same gun: it's being cocked

local ZIPLINE_MS    = 480    -- zipline: the 500 ms pattern starts again after this time
local SKI_MS        = 480    -- same for skiing
local SKI_MIN_SPEED = 0.05   -- share of the top speed where skiing can be felt
local SKI_POWER     = { 0.15, 0.6 }  -- intensity of skiing when slow and at top speed
local SKI_GRACE_MS  = 150    -- shorter bumps don't interrupt skiing and turning
local TURN_MS       = 100    -- how often the direction of travel is measured
local TURN_RATE     = 40     -- turning so many degrees per second counts as a full turn ...
local TURN_TILT     = 25     -- ... and so does tilting the head this far; the mod uses the average
local TURN_MIN      = 0.2    -- share of a full turn from which it can be felt
local AIR_MIN_MS    = 250    -- shorter jumps have no landing effect
local AIR_FULL_MS   = 1500   -- landing has full intensity after so much time in the air

local ENEMY_FAR     = 6000   -- enemies within this distance (cm) can be the reason for a hit
local BLAST_NEAR    = 600    -- explosions: distance (cm) with full intensity
local BLAST_FAR     = 5000   -- nothing beyond this distance
local BLAST_HIT_MS  = 400    -- damage so soon after an explosion ...
local BLAST_HIT_CM  = 1200   -- ... that is so close comes from it
local BLAST_SAME_MS = 700    -- the same explosion can be noticed in several ways: closer together
local BLAST_SAME_CM = 500    -- than this, they count as one

-- ─── Logging ──────────────────────────────────────────────────────────────────

local function Log(msg)
    print(MOD_TAG .. tostring(msg) .. "\n")
end

local function Debug(fmt, ...)
    if DEBUG then Log(string.format(fmt, ...)) end
end

local reportedErrors = {}
local function LogOnce(msg)
    if reportedErrors[msg] then return end
    reportedErrors[msg] = true
    Log(msg)
end

-- ─── Load wrapper ─────────────────────────────────────────────────────────────

local ok, bhaptics = pcall(require, "bhaptics_wrapper")
if not ok then
    Log("ERROR: Could not load bhaptics_wrapper.dll")
    Log(tostring(bhaptics))
    return
end

-- UE4SS 3.0.1 may run delayed functions in one of Unreal's worker threads or not at all, so
-- game_thread.dll makes sure that they run in the game thread. See native\game_thread.c, also for the odd way to call it.
local IsGameThread, Prepare, StartPump
local nativeLog
do
    local path = package.searchpath("game_thread", package.cpath)
    local function Load(name)
        return path and package.loadlib(path, name) or nil
    end
    local isGameThread = Load("is_game_thread")
    Prepare, StartPump = Load("prepare"), Load("start_pump")
    if not isGameThread or not Prepare or not StartPump then
        Log("ERROR: Could not load game_thread.dll")
        return
    end
    IsGameThread = function() return isGameThread(true) == true end
    IsGameThread()      -- finds the main thread, which takes a moment
    nativeLog = path:gsub("%.dll$", ".log")
end

local function LogNative()
    local file = io.open(nativeLog, "r")
    if not file then return end
    for line in file:lines() do Log("  " .. line) end
    file:close()
end

local LOG_ONLY = APP_ID == "" or API_KEY == ""

-- ─── bHaptics play helpers ────────────────────────────────────────────────────
-- Event names are CamelCase here for readability; they are converted to lower
-- case, as in the developer portal, before they go to the SDK.

local function Play(eventName, intensity, angleX)
    if LOG_ONLY then return end
    local reqId = bhaptics.play_param(eventName:lower(), 0, intensity, 1.0, angleX, 0.0)
    if type(reqId) == "number" and reqId < 0 then
        LogOnce("Could not play '" .. eventName:lower() .. "' - does the event exist in the developer portal?")
    end
end

local function Effect(eventName, intensity, angleX)
    intensity = intensity or 1.0
    angleX    = (angleX or 0.0) % 360
    Debug("Effect %s (intensity %.2f, angle %.0f)", eventName, intensity, angleX)
    Play(eventName, intensity, angleX)
end

local function NowMs()
    return os.clock() * 1000
end

-- Patterns that are repeated as long as something lasts. Only begin and end are logged.
local loops = {}        -- event name -> time of the last start

local function StopLoop(eventName)
    if not loops[eventName] then return end
    loops[eventName] = nil
    Debug("Loop %s ends", eventName)
    if LOG_ONLY then return end
    local ran, err = pcall(bhaptics.stop_by_event_id, eventName:lower())
    if not ran then LogOnce("Could not stop '" .. eventName:lower() .. "': " .. tostring(err)) end
end

local function Loop(eventName, active, ms, intensity)
    if not active then return StopLoop(eventName) end
    local last = loops[eventName]
    if last and NowMs() - last < ms then return end
    if not last then Debug("Loop %s begins", eventName) end
    loops[eventName] = NowMs()
    Play(eventName, intensity or 1.0, 0.0)
end

local function StopLoops()
    for eventName in pairs(loops) do StopLoop(eventName) end    -- clearing the current entry is fine
end

-- ─── General helpers ──────────────────────────────────────────────────────────

-- True if the same key was used less than ms ago
local lastUse = {}
local function Throttled(key, ms)
    local now = NowMs()
    if lastUse[key] and now - lastUse[key] < ms then return true end
    lastUse[key] = now
    return false
end

local function IsValid(obj)
    if obj == nil then return false end
    local ran, valid = pcall(function() return obj:IsValid() end)
    return ran and valid == true
end

-- Object property, nil if it isn't a valid object
-- Property names have to be fixed text: UE4SS 3.0.1 remembers their address in memory.
local function Prop(obj, name)
    if obj == nil then return nil end
    local ran, value = pcall(function() return obj[name] end)
    if ran and IsValid(value) then return value end
    return nil
end

-- Number, enum or boolean property. Also nil if the object doesn't have it.
local function Value(obj, name)
    if obj == nil then return nil end
    local ran, value = pcall(function() return obj[name] end)
    if ran and (type(value) == "number" or type(value) == "boolean") then return value end
    return nil
end

local function Struct(obj, name)
    if obj == nil then return nil end
    local ran, value = pcall(function() return obj[name] end)
    return ran and value or nil
end

-- False if game_thread.dll didn't recognize the engine function that is needed to call the game's
-- functions. Everything that is only read from properties still works then.
local canCall = false

-- Result of a function of an object, nil if that fails
local function Call(obj, name, ...)
    if obj == nil or not canCall then return nil end
    local args = { ... }
    local ran, value = pcall(function() return obj[name](obj, table.unpack(args)) end)
    if ran then return value end
    LogOnce("Could not call " .. name .. ": " .. tostring(value))
    return nil
end

local function PathOf(obj)
    if not IsValid(obj) then return nil end
    local ran, name = pcall(function() return obj:GetFullName() end)
    if not ran or type(name) ~= "string" then return nil end
    return name:match("^%S+%s+(.+)$") or name
end

local function ShortName(obj)
    local path = PathOf(obj)
    return path and path:match("[^./:]+$") or "none"
end

local function AddressOf(obj)
    if obj == nil then return nil end
    local ran, address = pcall(function() return obj:GetAddress() end)
    return ran and address or nil
end

local function ToVector(v)
    if v == nil then return nil end
    local ran, x, y, z = pcall(function() return v.X, v.Y, v.Z end)
    if ran and type(x) == "number" and type(y) == "number" and type(z) == "number" then
        return { X = x, Y = y, Z = z }
    end
    return nil
end

-- Calls func(item) for every entry of an array property. Never read outside of 1..#: UE4SS
-- would make the game's array longer then!
local function Each(obj, name, func)
    local list = Struct(obj, name)
    if list == nil then return end
    local counted, count = pcall(function() return list:GetArrayNum() end)
    if not counted or type(count) ~= "number" then return end
    for i = 1, math.min(count, 200) do func(list[i]) end
end

-- 0 .. 1, depending on where value is between low and high
local function Share(value, low, high)
    return math.max(0, math.min(1, (value - low) / (high - low)))
end

local function Distance(a, b)
    return math.sqrt((a.X - b.X) ^ 2 + (a.Y - b.Y) ^ 2 + (a.Z - b.Z) ^ 2)
end

-- Class name, e.g. BP_MP5_SMG_C
local function ClassOf(obj)
    if not IsValid(obj) then return "none" end
    local ran, name = pcall(function() return obj:GetFullName() end)
    return ran and type(name) == "string" and name:match("^%S+") or "none"
end

local function Valid(obj) return IsValid(obj) and obj or nil end

-- A failing part doesn't stop the others
local function Part(name, func, ...)
    local ran, err = pcall(func, ...)
    if not ran then LogOnce(name .. " failed: " .. tostring(err)) end
end

-- ─── Memory ───────────────────────────────────────────────────────────────────
-- Some things can't be reached through UE4SS: the list of actors in a level and the particle
-- systems that the engine plays. memory_reader.dll reads them directly. It only reads, and an
-- outdated address gives nil instead of a crash. See native\memory_reader.c
--
-- The offsets are from the header dump. * has no name there and follows from the gaps around it.

local readOk, ReadMemory = pcall(require, "memory_reader")
if not readOk then
    Log("ERROR: Could not load memory_reader.dll, there will be no effects for explosions.")
    Log(tostring(ReadMemory))
    ReadMemory = function() return nil end
end

local OBJECT_CLASS       = 0x10     -- UObject: class, name at 0x18
local ACTOR_ROOT         = 0x130    -- AActor.RootComponent
local LEVEL_ACTORS       = 0x98     -- * ULevel.Actors
local WORLD_PARTICLES    = 0x5F0    -- UWorld.PSCPool, a map: particle system -> lists of components
local PARTICLES_ENTRY    = 0x48     -- size of an entry of that map
local COMPONENT_ACTIVE   = 0x8A     -- UActorComponent.bIsActive, lowest bit
local COMPONENT_PARENT   = 0xC0     -- USceneComponent.AttachParent
local COMPONENT_LOCATION = 0x11C    -- USceneComponent.RelativeLocation
local PARTICLE_TEMPLATE  = 0x420    -- UParticleSystemComponent.Template
local POOL_COMPONENTS    = 0x30     -- UBlackParticleSystemPool.ParticleSystems
local BARREL_DESTROYED   = 0x251    -- BP_ExplosiveBarrel_C.IsDestroyed
local GRENADE_IMPACT     = 0x578    -- BP_Projectile_Grenade_Player_C.K2Node_CustomEvent_StartPosition
local BOOMER_EXPLODING   = 0x11C4   -- BP_NPC_Boomer_C.IsExploding
local SNOWMOBILE_HEALTH  = 0x470    -- BP_BlackEnemySnowmobile_C.BlackDamageable
local HEALTH_DEAD        = 0x174    -- UBlackDamageableComponent.IsDead

local function IsPointer(value)
    return value > 0x10000 and value < 0x7FFFFFFFFFFF and value % 8 == 0
end

local function ReadPointer(address)
    local bytes = ReadMemory(address, 8)
    local value = bytes and string.unpack("<i8", bytes)
    return value and IsPointer(value) and value or nil
end

local function ReadByte(address)
    local bytes = ReadMemory(address, 1)
    return bytes and bytes:byte()
end

-- Location, nil if it can't be one
local function ReadVector(address)
    local bytes = ReadMemory(address, 12)
    if bytes == nil then return nil end
    local x, y, z = string.unpack("<fff", bytes)
    if x ~= x or y ~= y or z ~= z or math.max(math.abs(x), math.abs(y), math.abs(z)) > 1e7 then return nil end
    return { X = x, Y = y, Z = z }
end

-- Data pointer and number of entries of an array, nil if it is empty or can't be one
local function ReadArray(address, limit)
    local bytes = ReadMemory(address, 16)
    if bytes == nil then return nil end
    local data, count, max = string.unpack("<i8i4i4", bytes)
    if count < 1 or count > max or count > limit or not IsPointer(data) then return nil end
    return data, count
end

-- The pointers in an array, as a string, and their number
local function ReadPointers(address, limit)
    local data, count = ReadArray(address, limit)
    local list = data and ReadMemory(data, count * 8)
    if list == nil then return nil, 0 end
    return list, count
end

local function PointerAt(list, i)
    local value = string.unpack("<i8", list, i * 8 - 7)
    return IsPointer(value) and value or nil
end

-- UE4SS always adds "_0" to a name that is made from its index alone, so that has to go
local nameCache = {}
local function NameText(index)
    local text = nameCache[index]
    if text == nil then
        local ran, value = pcall(function() return FName(index):ToString() end)
        text = ran and type(value) == "string" and value:gsub("_0$", "") or "?"
        nameCache[index] = text
    end
    return text
end

-- Address of the class and name of an object, nil if there is none
local function ReadObject(address)
    local bytes = ReadMemory(address + OBJECT_CLASS, 16)
    if bytes == nil then return nil end
    local class, name = string.unpack("<i8i4", bytes)
    if not IsPointer(class) or name < 0 then return nil end
    return class, name
end

local classNames = {}       -- address of a class -> name
local function ClassNameAt(class)
    local text = classNames[class]
    if text == nil then
        local _, name = ReadObject(class)
        text = name and NameText(name) or "?"
        classNames[class] = text
    end
    return text
end

local function RootLocation(actor)
    local root = ReadPointer(actor + ACTOR_ROOT)
    return root and not ReadPointer(root + COMPONENT_PARENT) and ReadVector(root + COMPONENT_LOCATION) or nil
end

-- ─── State ────────────────────────────────────────────────────────────────────
-- No game objects are kept between passes: a stale reference can crash the game. The
-- exception is the engine's local player.

local SIDES = { "L", "R" }

local localPlayer
local playerAddress, playerPath, playerSince, playerPasses, readyAt = nil, nil, 0, 0, nil
local hands, guns, health, healing, hitAt, healAt, dead, ski, shakes
local blasts, levels, pools, playing

-- Things that have to be looked at again after a pause
local function ResetState()
    StopLoops()
    hands      = {}         -- side -> address of what it holds, nil: not looked yet
    guns       = {}         -- address -> bullets, magazine, ...
    health, healing, dead = nil, false, false
    hitAt, healAt = -100000, -100000
    ski        = {}
    shakes     = nil
    blasts     = {}         -- explosions of the last moments
    playing    = nil        -- particle components that already count, nil: not looked yet
end

local function ResetLevel()
    levels = {}             -- address of a level -> its actors
    pools  = nil            -- the game's own pools of particle components
end
ResetState()
ResetLevel()

local function Settled()
    return readyAt ~= nil and NowMs() - readyAt > SETTLE_MS
end

-- ─── Direction ────────────────────────────────────────────────────────────────

-- What the camera saw in the last frame. Works without calling a function of the game.
local function Camera(player)
    local manager = Prop(Prop(player, "Controller"), "PlayerCameraManager")
    local view = Struct(Struct(manager, "CameraCachePrivate"), "POV")
    local at, rotation = ToVector(Struct(view, "Location")), Struct(view, "Rotation")
    return at, Value(rotation, "Yaw"), Value(rotation, "Roll")
end

-- Where the player's head is, which way it faces and how far it is tilted to the right (degrees)
local function Head(player)
    local head = Prop(player, "Head")
    local at = ToVector(Call(head, "K2_GetComponentLocation"))
    local rotation = Call(head, "K2_GetComponentRotation")
    local yaw, roll = Value(rotation, "Yaw"), Value(rotation, "Roll")
    if at and yaw then return at, yaw, roll end
    at, yaw, roll = Camera(player)
    if at and yaw then return at, yaw, roll end
    return nil
end

-- bHaptics angle of a world direction that points from the player to the source.
-- 0 = front, counter-clockwise: 90 = left, 180 = back, 270 = right. nil if unknown
local function VestAngle(player, dx, dy)
    if math.abs(dx) < 0.001 and math.abs(dy) < 0.001 then return nil end
    local _, yaw = Head(player)
    return yaw and (yaw - math.deg(math.atan(dy, dx))) % 360
end

-- ─── Explosions ───────────────────────────────────────────────────────────────

local function Explosion(player, place, source)
    if place == nil then return end
    local now, at = NowMs(), Head(player)
    local distance = at and Distance(at, place) or BLAST_HIT_CM
    for i = #blasts, 1, -1 do
        local blast = blasts[i]
        if now - blast.time > 2000 then
            table.remove(blasts, i)
        elseif now - blast.time < BLAST_SAME_MS and Distance(blast.place, place) < BLAST_SAME_CM then
            return
        end
    end
    blasts[#blasts + 1] = { time = now, place = place, distance = distance }
    Debug("Explosion: %s, %.0f cm away%s", source, distance, at and "" or " (guessed, head not found)")
    if distance > BLAST_FAR or not Settled() then return end
    Effect("ExplosionNearby", 1.0 - 0.75 * Share(distance, BLAST_NEAR, BLAST_FAR),
        at and VestAngle(player, place.X - at.X, place.Y - at.Y))
end

-- An explosion that can be the reason for a hit right now
local function RecentBlast()
    for _, blast in ipairs(blasts) do
        if NowMs() - blast.time < BLAST_HIT_MS and blast.distance < BLAST_HIT_CM then return blast end
    end
    return nil
end

-- 1) Actors that explode. "gone" means that they explode when they disappear.
local EXPLODING = {
    { "^BP_ExplosiveBarrel_C",            "barrel" },
    { "^BP_Projectile_Grenade_Player_C",  "grenade" },
    { "^BP_BlackEnemySnowmobile_C",       "snowmobile" },
    { "^BP_NPC_Boomer_C",                 "boomer" },
    { "^BP_BlasterMine_C",                "gone" },
    { "^BP_FragGrenade_C",                "gone" },
    { "^BP_NPC_",                         "enemy" },     -- only to know where hits come from
}

local function WatchOf(actor)
    local class = ReadObject(actor)
    if class == nil then return false end
    local name = ClassNameAt(class)
    for _, entry in ipairs(EXPLODING) do
        if name:find(entry[1]) then return { actor = actor, class = class, name = name, kind = entry[2] } end
    end
    return false
end

local function LevelTick(player, address)
    if address == nil then return end
    local list, count = ReadPointers(address + LEVEL_ACTORS, 8192)
    local old = levels[address]
    if list == nil or (old and old.list == list) then return end
    local new = { list = list, actors = {}, watches = {} }
    for i = 1, count do
        local actor = PointerAt(list, i)
        if actor then
            local watch = old and old.actors[actor]
            if watch == nil then watch = WatchOf(actor) end
            new.actors[actor] = watch
            if watch then new.watches[#new.watches + 1] = watch end
        end
    end
    levels[address] = new
    if old == nil then
        Debug("Level with %d actors, %d of them matter", count, #new.watches)
        return
    end
    for _, watch in ipairs(old.watches) do
        if watch.kind == "gone" and new.actors[watch.actor] == nil then Explosion(player, watch.place, watch.name) end
    end
end

local function WatchTick(player, watch)
    local kind, state = watch.kind, nil
    if kind == "enemy" or ReadPointer(watch.actor + OBJECT_CLASS) ~= watch.class then return end
    if kind == "barrel" then
        state = ReadByte(watch.actor + BARREL_DESTROYED)
    elseif kind == "boomer" then
        state = ReadByte(watch.actor + BOOMER_EXPLODING)
    elseif kind == "snowmobile" then
        local component = ReadPointer(watch.actor + SNOWMOBILE_HEALTH)
        state = component and ReadByte(component + HEALTH_DEAD)
    elseif kind == "grenade" then
        state = ReadMemory(watch.actor + GRENADE_IMPACT, 12)
    else
        watch.place = RootLocation(watch.actor) or watch.place
        return
    end
    if state == nil then return end
    local old = watch.state
    watch.state = state
    if old == nil or old == state then return end
    if kind == "grenade" then
        Explosion(player, ReadVector(watch.actor + GRENADE_IMPACT), watch.name)
    elseif kind == "boomer" then
        -- When exactly it goes off is not known: the particles tell that
        Debug("%s: exploding %d", watch.name, state)
    elseif old == 0 and state == 1 then
        Explosion(player, RootLocation(watch.actor), watch.name)
    end
end

-- 2) Particle systems that look like an explosion
local function LooksLikeExplosion(name)
    if name:find("Idle", 1, true) or name:find("Death", 1, true) or name:find("Damaged", 1, true) then return false end
    return name:find("Explosi", 1, true) ~= nil or name:find("Grenade", 1, true) ~= nil
end

local function TemplateName(template)
    if template == nil then return nil end
    local _, name = ReadObject(template)
    return name and NameText(name)
end

-- The game's own pools: the same components are used again and again
local function FindPools(world)
    pools = {}
    local manager = AddressOf(Prop(Prop(world, "AuthorityGameMode"), "ParticleManager"))
    local list = manager and ReadPointers(manager + 0x220, 200)     -- ParticleSystemsPools
    if list == nil then
        Debug("No particle pools found")
        return
    end
    local names = {}
    for i = 1, #list // 8 do
        local pool = PointerAt(list, i)
        local components, count = nil, 0
        if pool then components, count = ReadPointers(pool + POOL_COMPONENTS, 200) end
        for k = 1, count do
            local component = PointerAt(components, k)
            local name = component and TemplateName(ReadPointer(component + PARTICLE_TEMPLATE))
            if k == 1 then names[#names + 1] = name or "?" end
            if name and LooksLikeExplosion(name) then pools[#pools + 1] = { component = component, name = name } end
        end
    end
    Debug("Particle pools: %s", table.concat(names, " "))
end

local function ParticleKey(component)
    local place = ReadVector(component + COMPONENT_LOCATION)
    return place and string.format("%d %.0f %.0f %.0f", component, place.X, place.Y, place.Z), place
end

local function ParticleTick(player, world, worldAddress)
    if pools == nil then FindPools(world) end
    local old, new = playing, {}
    local function Check(component, name)
        local active = ReadByte(component + COMPONENT_ACTIVE)
        if active == nil or active % 2 == 0 then return end
        local key, place = ParticleKey(component)
        if key == nil then return end
        new[key] = true
        if old and not old[key] then Explosion(player, place, name) end
    end
    for _, entry in ipairs(pools) do Check(entry.component, entry.name) end

    -- The engine's pools, for everything else
    local data, count = ReadArray(worldAddress + WORLD_PARTICLES, 800)
    local entries = data and ReadMemory(data, count * PARTICLES_ENTRY)
    for i = 0, entries and count - 1 or -1 do
        local template = string.unpack("<i8", entries, i * PARTICLES_ENTRY + 1)
        local name = IsPointer(template) and TemplateName(template)
        if name and LooksLikeExplosion(name) then
            for _, offset in ipairs({ 0x18, 0x28 }) do      -- in use, automatic and manual
                local components, used = ReadPointers(data + i * PARTICLES_ENTRY + offset, 200)
                for k = 1, used do
                    local component = PointerAt(components, k)
                    if component then Check(component, name) end
                end
            end
        end
    end
    playing = new
end

local function BlastTick(player, world)
    if world == nil then return end
    if not Throttled("Levels", LEVELS_MS) then
        local current = {}
        Each(world, "Levels", function(level)
            local address = AddressOf(level)
            if address then
                current[address] = true
                Part("Level", LevelTick, player, address)
            end
        end)
        for address in pairs(levels) do
            if not current[address] then levels[address] = nil end
        end
    end
    -- New grenades and mines are always here
    LevelTick(player, AddressOf(Prop(world, "PersistentLevel")))
    for _, level in pairs(levels) do
        for _, watch in ipairs(level.watches) do WatchTick(player, watch) end
    end
    ParticleTick(player, world, AddressOf(world))
end

-- ─── Hits and health ──────────────────────────────────────────────────────────

-- The game says where a hit came from, but not if that direction points to the shooter or away
-- from him. So this compares it with where the enemies are, until it is clear.
local votes = 0         -- positive: points to the shooter
local function HitDirection(player)
    local d = ToVector(Struct(player, "K2Node_ComponentBoundEvent_SourceDirection"))
    if d == nil then return nil end
    Debug("Hit direction of the game: %.2f %.2f %.2f", d.X, d.Y, d.Z)
    local length = math.sqrt(d.X * d.X + d.Y * d.Y)
    if length < 0.001 then return nil end
    local dx, dy = d.X / length, d.Y / length

    local at = Head(player)
    if at and math.abs(votes) < 20 then
        local to, from = -1, -1
        for _, level in pairs(levels) do
            for _, watch in ipairs(level.watches) do
                local place = (watch.kind == "enemy" or watch.kind == "boomer") and RootLocation(watch.actor)
                if place and Distance(at, place) < ENEMY_FAR then
                    local ex, ey = place.X - at.X, place.Y - at.Y
                    local size = math.sqrt(ex * ex + ey * ey)
                    if size > 1 then
                        local match = (dx * ex + dy * ey) / size
                        to, from = math.max(to, match), math.max(from, -match)
                    end
                end
            end
        end
        if to > 0.9 and from < 0.7 then votes = votes + 1
        elseif from > 0.9 and to < 0.7 then votes = votes - 1 end
        Debug("Hit direction (%.2f, %.2f): enemy that way %.2f, the other way %.2f, votes %d", dx, dy, to, from, votes)
    end
    if votes < 0 then dx, dy = -dx, -dy end
    return dx, dy
end

local function HitEffect(player, old, new)
    local power = 0.4 + 0.6 * Share(old - new, 0, 0.25)
    local blast = RecentBlast()
    if ski.crashAt and NowMs() - ski.crashAt < 300 then return end
    if blast then
        local at = Head(player)
        Debug("Hit by an explosion: health %.2f -> %.2f", old, new)
        Effect("ExplosionHit", power, at and VestAngle(player, blast.place.X - at.X, blast.place.Y - at.Y))
        return
    end
    local dx, dy = HitDirection(player)
    local angle = dx and VestAngle(player, dx, dy)
    Debug("Hit: health %.2f -> %.2f, angle %.0f", old, new, angle or -1)
    Effect(angle and "BulletHit" or "Impact", power, angle)
end

local function HealthTick(player)
    local component = Prop(player, "BlackDamageable")
    local value, max = Value(component, "CurrentHealth"), Value(component, "MaxHealth")
    if value == nil or max == nil or max <= 0 then return end
    local new, old = value / max, health
    health = new
    local isDead = Value(component, "IsDead") == true or new <= 0
    if isDead then
        if not dead and old and Settled() then Effect("Death") end
        dead = true
        StopLoop("Heal")
        return
    end
    if dead then
        dead = false
        Debug("Back to life")
        return
    end
    if old and new < old - 0.001 then
        hitAt = NowMs()
        if Settled() and not Throttled("Hit", 80) then HitEffect(player, old, new) end
    elseif old and new > old then
        healAt = NowMs()
    end

    -- IsHealing is already set by the hit itself, so this looks at the health
    local now = NowMs() - healAt < 300 and NowMs() - hitAt > HEAL_WAIT_MS and new < 0.999
    if now ~= healing then Debug("Healing: %s at %.2f", tostring(now), new) end
    healing = now
    Loop("Heal", healing and Settled(), HEAL_MS, HEAL_POWER)

    if new < LOW_HEALTH and Settled() then
        local severity = Share(LOW_HEALTH - new, 0, LOW_HEALTH - HEARTBEAT_FAST_AT)
        if not Throttled("LowHealth", HEARTBEAT_SLOW_MS - severity * (HEARTBEAT_SLOW_MS - HEARTBEAT_FAST_MS)) then
            Effect("HeartBeat")
        end
    end
end

-- ─── Guns ─────────────────────────────────────────────────────────────────────

-- The first match with the class name counts
local RECOIL_POWER = {
    { "MP5K", 0.6 }, { "SMG", 0.6 }, { "Pistol", 0.7 }, { "Revolver", 1.0 }, { "Shotgun", 1.0 },
    { "Flare", 0.9 }, { "Grenade", 1.0 }, { "OneWeapon", 0.8 },
}

local function OtherSide(side) return side == "L" and "R" or "L" end

-- cocking: the other hand holds the same gun
local function GunTick(gun, address, class, side, cocking)
    local old, now = guns[address], NowMs()
    local magazine = Prop(gun, "CurrentMagazineReference")
    local new = {
        side      = side,
        magazine  = magazine and AddressOf(magazine),
        bullets   = Value(magazine, "CurrentBulletCount") or 0,
        chambered = Value(gun, "bIsRoundChambered") == true,
        fired     = Value(gun, "bFiredLastFrame") == true,
        trigger   = Value(gun, "bIsTriggerPressed") == true,
        cockedAt  = cocking and now or (old and old.cockedAt) or -100000,
        shotAt    = old and old.shotAt or -100000,
    }
    new.live   = Value(gun, "bIsChamberedRoundLive") == true
    new.total  = new.bullets + (new.live and 1 or 0)
    if old == nil or old.side ~= side then
        Debug("Gun %s: %s, %d bullets", side, class, new.total)
        return new
    end

    if DEBUG and (new.total ~= old.total or new.live ~= old.live or new.fired ~= old.fired or new.trigger ~= old.trigger) then
        Debug("Gun %s: magazine %d, chamber %s, fired %s, trigger %s", side, new.bullets, new.live and "live" or "empty",
            tostring(new.fired), tostring(new.trigger))
    end

    -- A bullet less in magazine and chamber together. The last shot can also throw out the
    -- magazine, and the flare gun always does. The game's flag is for guns that never run out.
    -- The trigger can't be used: it is often released again before the mod sees it.
    local spent
    if new.magazine == old.magazine then
        spent = new.total < old.total
    else
        -- The chamber of an empty gun is also cleared when a new magazine goes in
        spent = new.magazine == nil and old.live and not new.live or class:find("Flare", 1, true) ~= nil and new.magazine == nil and old.total > 0
    end
    local flag = new.fired and not old.fired and Value(gun, "K2Node_CustomEvent_bWasFiringSuccessful") ~= false
    if (spent or flag) and now - new.cockedAt > COCK_MS and now - new.shotAt > SHOT_MS then
        new.shotAt = now
        local power = 0.8
        for _, entry in ipairs(RECOIL_POWER) do
            if class:find(entry[1], 1, true) then power = entry[2] break end
        end
        if Settled() then Effect("Recoil_" .. side, power) end
    end

    if new.magazine ~= old.magazine then
        Debug("Magazine %s: %s", side, new.magazine and "in, " .. new.bullets .. " bullets" or "out")
        if new.magazine and Settled() then Effect("Reload_" .. side) end
    end
    if new.chambered and not old.chambered and now - new.shotAt > 300 and Settled() then
        Effect("GunCock_" .. OtherSide(side))       -- pulled by the other hand
    end
    return new
end

-- ─── Hands ────────────────────────────────────────────────────────────────────

-- What a hand is coupled to. A coupler always belongs to an actor.
local function HeldBy(coupler)
    local result
    Each(coupler, "CurrentPartners", function(partner)
        partner = Valid(partner)
        if result or partner == nil then return end
        local ran, actor = pcall(function() return partner:GetOuter() end)
        if ran and IsValid(actor) then result = { partner = partner, actor = actor, class = ClassOf(actor) } end
    end)
    return result
end

-- The strange fruit is eaten when the hand lets go of it. That lets the player see enemies
-- through walls for a moment, which the game calls battlefield intuition.
local fruits = {}       -- side -> true if the hand holds a fruit that has come off the plant
local intuition

local function Hallucination(reason)
    Debug("Hallucination: %s", reason)
    if Settled() and not Throttled("Hallucination", 3000) then Effect("Hallucination") end
end

local function FruitTick(side, item)
    if item and item.class:find("MushroomCap", 1, true) then
        local picked = Value(item.actor, "bHasBeenPickedFromPlant") == true
        if picked and not fruits[side] then Debug("Fruit %s: picked", side) end
        fruits[side] = picked
    elseif fruits[side] ~= nil then
        if fruits[side] then Hallucination("fruit eaten") else Debug("Fruit %s: let go, still on the plant", side) end
        fruits[side] = nil
    end
end

local function IntuitionTick()
    local instance = Prop(Prop(localPlayer, "ViewportClient"), "GameInstance")
    local now = Value(Prop(instance, "BattlefieldIntuitionManager"), "bBattlefieldIntuitionEnabled")
    if now == intuition then return end
    Debug("Battlefield intuition: %s", tostring(now))
    if now == true and intuition == false then Hallucination("battlefield intuition") end
    intuition = now
end

local function HandsTick(player)
    local climbing = Prop(player, "BlackPlayerClimbingInventory")
    local held = { L = HeldBy(Prop(player, "NDNTCouplerHand_Left")), R = HeldBy(Prop(player, "NDNTCouplerHand_Right")) }
    local holds = { L = Prop(climbing, "ClimbingHoldLeftHand") ~= nil, R = Prop(climbing, "ClimbingHoldRightHand") ~= nil }
    local newGuns, zipping, power = {}, { L = false, R = false }, 1.0

    for _, side in ipairs(SIDES) do
        local item = held[side]
        FruitTick(side, item)
        local address, isGun = item and AddressOf(item.partner) or 0, false
        if item then
            -- The other hand can hold the slide or the magazine slot of the same gun
            local partner = address
            isGun = partner == AddressOf(Prop(item.actor, "LeftHandHandleCouplerReference"))
                or partner == AddressOf(Prop(item.actor, "RightHandHandleCouplerReference"))
            if isGun then
                local gun = AddressOf(item.actor)
                local other = held[OtherSide(side)]
                newGuns[gun] = GunTick(item.actor, gun, item.class, side, other ~= nil and AddressOf(other.actor) == gun)
            elseif item.class:find("Zipline", 1, true) then
                zipping[side] = Value(item.actor, "bAtZiplineEnd") ~= true
                local speed, max = Value(item.actor, "Speed"), Value(item.actor, "MaxSpeed")
                if speed and max and max > 0 then power = 0.4 + 0.6 * Share(math.abs(speed) / max, 0, 1) end
            end
        end
        local last = hands[side]
        hands[side] = address
        if last ~= nil and last ~= address then
            local kind = item == nil and "empty" or isGun and "gun" or zipping[side] and "zipline"
                or item.class:find("Cover", 1, true) and "cover" or holds[side] and "climbing" or "other"
            Debug("Hand %s: %s (%s)", side, item and item.class or "nothing", kind)
            if item and kind ~= "zipline" and Settled() and not Throttled("Grab" .. side, 100) then
                Effect((kind == "climbing" and "ClimbGrab_" or kind == "cover" and "CoverGrab_" or "Grab_") .. side)
            end
        end
    end
    guns = newGuns
    Loop("Zipline_L", zipping.L, ZIPLINE_MS, power)
    Loop("Zipline_R", zipping.R, ZIPLINE_MS, power)
end

-- ─── Skiing ───────────────────────────────────────────────────────────────────

-- 0 .. 1 to the right, 0 .. -1 to the left. The game steers with the tilt of the head, and its own
-- value for the sharpness of a turn is always 0. So this takes the tilt together with how fast
-- the direction of travel really changes.
local function TurnShare(player, vehicle)
    local now = NowMs()
    if not ski.placeAt or now - ski.placeAt >= TURN_MS then
        local place = ToVector(Struct(Prop(vehicle, "RootComponent"), "RelativeLocation"))
        local last, seconds = ski.place, (now - (ski.placeAt or now)) / 1000
        if place and last and seconds > 0 and seconds < 0.5 then
            local dx, dy = place.X - last.X, place.Y - last.Y
            local heading = dx * dx + dy * dy > 100 and math.deg(math.atan(dy, dx)) or nil
            if heading and ski.heading then
                local rate = ((heading - ski.heading + 180) % 360 - 180) / seconds
                ski.rate = 0.6 * (ski.rate or 0) + 0.4 * math.max(-120, math.min(120, rate))
            else
                ski.rate = nil
            end
            ski.heading = heading
        else
            ski.rate, ski.heading = nil, nil
        end
        ski.place, ski.placeAt = place, now
    end
    local _, _, roll = Head(player)
    local function Limit(value, full) return value and math.max(-1, math.min(1, value / full)) end
    local rate, tilt = Limit(ski.rate, TURN_RATE), Limit(roll, TURN_TILT)
    ski.tilt = roll
    if rate and tilt then return (rate + tilt) / 2 end
    return rate or tilt or 0
end

local function SkiTick(player)
    local vehicle = Prop(player, "CurrentBlackVehicle") or Prop(Prop(player, "BlackVehicleOverseer"), "CurrentActiveVehicle")
    local class = vehicle and ClassOf(vehicle) or "none"
    if class ~= ski.class then
        Debug("Moving with: %s", class)
        ski = { class = class }
    end
    local speed = class:find("Ski", 1, true) and Value(vehicle, "NormalisedGroundSpeed")
    if not speed then
        Loop("Skiing", false)
        Loop("SkiTurn_L", false)
        Loop("SkiTurn_R", false)
        return
    end
    local now, onGround = NowMs(), Value(vehicle, "bInOnLandThisFrame") == true

    if onGround then
        if ski.airSince and now - ski.airSince > AIR_MIN_MS and Settled() then
            Debug("Landed after %.0f ms", now - ski.airSince)
            Effect("Land", 0.4 + 0.6 * Share(now - ski.airSince, AIR_MIN_MS, AIR_FULL_MS))
        end
        ski.airSince = nil
        ski.groundAt = now
        ski.speed = math.min(math.abs(speed), 1)
    elseif ski.wasOnGround then
        ski.airSince = now
    end
    ski.wasOnGround = onGround

    -- This is set for a while each time that a collision hurts the player
    local crashed = Value(vehicle, "bCollisionDamageIsCooldown") == true
    if crashed and ski.crashed == false and Settled() then
        ski.crashAt = now
        Effect("SkiCrash")
    end
    ski.crashed = crashed

    -- The skis lose the ground for a moment all the time, and the speed is 0 then
    local moving = ski.groundAt ~= nil and now - ski.groundAt < SKI_GRACE_MS and ski.speed > SKI_MIN_SPEED
    local turn = TurnShare(player, vehicle)
    local power = 0.4 + 0.6 * Share(math.abs(turn), TURN_MIN, 0.8)
    Loop("Skiing", moving, SKI_MS, SKI_POWER[1] + (SKI_POWER[2] - SKI_POWER[1]) * (ski.speed or 0))
    Loop("SkiTurn_L", moving and turn < -TURN_MIN, SKI_MS, power)
    Loop("SkiTurn_R", moving and turn > TURN_MIN, SKI_MS, power)
    if DEBUG and not Throttled("SkiLog", 500) then
        Debug("Skis: speed %.2f, ground %s, turn %.2f (%.0f degrees per second, head tilted %.0f)", ski.speed or 0,
            tostring(onGround), turn, ski.rate or 0, ski.tilt or 0)
    end
end

-- ─── Camera shakes ────────────────────────────────────────────────────────────

local function ShakeTick(player)
    local modifier = Prop(Prop(Prop(player, "Controller"), "PlayerCameraManager"), "CachedCameraShakeMod")
    if modifier == nil then return end
    local current = {}
    Each(modifier, "ActiveShakes", function(info)
        local shake = Prop(info, "ShakeInstance")
        local address = AddressOf(shake)
        if not address then return end
        current[address] = true
        if shakes == nil or shakes[address] then return end
        local scale = Value(shake, "ShakeScale") or 1
        Debug("Camera shake %s, scale %.2f", ShortName(shake), scale)
        if not Settled() or Throttled("Shake", 300) then return end
        local last = blasts[#blasts]
        if last and NowMs() - last.time < 500 then return end
        Effect("Rumble", math.max(0.2, math.min(1, scale)))
    end)
    shakes = current
end

-- ─── Player ───────────────────────────────────────────────────────────────────

-- The player once it is safe to call its functions, otherwise nil. The pawn is taken from
-- the engine's local player at every pass, so one of an old level isn't used anymore.
local function ReadyPlayer()
    if not localPlayer then
        if Throttled("Search", SEARCH_MS) then return nil end
        -- Takes 10 to 50 ms, so the mod only searches for objects that stay
        for _, found in pairs(FindAllOf("LocalPlayer") or {}) do
            local path = PathOf(found)
            if path and not path:find("Default__", 1, true) then localPlayer = found end
        end
        Debug("Local player %s", localPlayer and "found" or "not found yet")
        if not localPlayer then return nil end
    end
    local pawn = Prop(Prop(localPlayer, "PlayerController"), "Pawn")
    if pawn and Value(pawn, "bActorIsBeingDestroyed") == true then pawn = nil end
    local path = PathOf(pawn)
    -- The menus have pawns of their own
    if path and not ClassOf(pawn):find("BP_BlackPawn", 1, true) then
        if DEBUG then LogOnce("Controlling something else: " .. path) end
        pawn, path = nil, nil
    end

    local address = AddressOf(pawn)
    if path ~= playerPath or address ~= playerAddress then
        Debug("Player: %s", path or "none")
        playerPath, playerAddress = path, address
        playerSince, playerPasses, readyAt = NowMs(), 0, nil
        ResetState()
        ResetLevel()
    end
    if pawn == nil then return nil end

    playerPasses = playerPasses + 1
    if readyAt == nil then
        if playerPasses < READY_PASSES or NowMs() - playerSince < READY_MS then return nil end
        readyAt = NowMs()
        Debug("Player is ready.")
    end

    return pawn
end

-- ─── Main loop ────────────────────────────────────────────────────────────────

local connectAt, greetAt = nil, nil     -- when to connect and to play the first heartbeat

local function Connect()
    connectAt = nil
    local initOk, initErr = bhaptics.registry_and_init(API_KEY, APP_ID, "{}")
    if not initOk then
        Log("ERROR: Init failed: " .. tostring(initErr))
        return
    end
    Log("Connected.")
    greetAt = NowMs() + 500
end

local passes, busyMs, statsAt, slowestMs = 0, 0, NowMs(), 0
local wrongThread, rightThread = 0, false

local function Tick()
    local start = NowMs()
    if connectAt ~= nil and start >= connectAt then Connect() end
    if greetAt ~= nil and start >= greetAt then
        greetAt = nil
        Effect("HeartBeat")
    end

    local player = ReadyPlayer()
    if player ~= nil then
        Part("Hands",  HandsTick,  player)
        Part("Skis",   SkiTick,    player)
        if not Throttled("Blasts", BLAST_MS) then
            Part("Explosions", BlastTick, player, Prop(Prop(localPlayer, "ViewportClient"), "World"))
        end
        Part("Health", HealthTick, player)
        if not Throttled("Slow", SLOW_MS) then
            Part("Shakes",    ShakeTick, player)
            Part("Intuition", IntuitionTick)
        end
    end

    passes, busyMs = passes + 1, busyMs + NowMs() - start
    slowestMs = math.max(slowestMs, NowMs() - start)
    if DEBUG and start - statsAt > 10000 then
        Debug("Timing: %.1f passes per second, %.2f ms each, slowest %.1f ms, %d in a wrong thread",
            passes * 1000 / (start - statsAt), busyMs / passes, slowestMs, wrongThread)
        passes, busyMs, statsAt, slowestMs, wrongThread = 0, 0, start, 0, 0
    end
end

if LOG_ONLY then
    Log("No APP_ID / API_KEY set: effects are only logged, nothing will be played.")
elseif bhaptics.is_player_installed() and not bhaptics.is_player_running() then
    Log("bHaptics Player not running, launching it...")
    bhaptics.launch_player(true)
    connectAt = NowMs() + 3000
else
    Connect()
end

-- UE4SS runs delayed functions in a thread of its own, but Lua can't run in two threads
-- at once. So there is no LoopAsync: each pass asks for the next one when it is done,
-- and until then nothing of this mod runs in the other thread.
local Next

local started = false
local function Pass()
    -- Next() is still finishing in the other thread if the game was very quick
    local spins = 0
    while not started and spins < 1000000 do spins = spins + 1 end

    -- The hook of UE4SS could also run this in one of Unreal's worker threads, where
    -- using game objects can crash the game. Try again then.
    if not IsGameThread() then
        wrongThread = wrongThread + 1
        ExecuteWithDelay(1, Next)
        return
    end
    if not rightThread then
        rightThread = true
        Debug("First pass in the game thread")
    end
    Part("Main loop", Tick)
    ExecuteWithDelay(PAUSE_MS, Next)
end

Next = function()
    started = false
    ExecuteInGameThread(Pass)
    started = true
end

local object = StaticFindObject("/Script/CoreUObject.Default__Object")
if object:IsValid() then
    local address = object:GetAddress()
    canCall = Prepare(address) == address
    Debug("The game's functions can%s be called", canCall and "" or "not")
end
local pumping = StartPump(true) == true
if DEBUG or not canCall or not pumping then LogNative() end
if not canCall then Log("WARNING: The game's functions can't be called: most effects still work, but not all.") end
if not pumping then Log("ERROR: Could not start the main loop.") end

ExecuteWithDelay(500, Next)

Log("Version " .. MOD_VERSION .. " loaded" .. (DEBUG and " (debug logging on)" or "") .. ", waiting for the player...")