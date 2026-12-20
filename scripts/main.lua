-- AsgardsWrath_bhaptics
-- UE4SS Lua mod for Asgard's Wrath (Sanzaru Games, Unreal Engine 4.19)
-- Triggers haptic feedback on bHaptics devices via bhaptics_wrapper.dll
--
-- NO HOOKS ON PURPOSE. With a single blueprint hook, UE4SS looks up the full name
-- of every blueprint function the game calls, and on Unreal 4.19 this game froze on
-- the calibration screen. Everything here is read from the game's objects instead,
-- in one loop. See README_build.md before adding a hook.
--
-- NO FUNCTION CALLS WHILE A LEVEL LOADS. The player exists before it is set up and after
-- it has been torn down, and the game's functions can crash then. See "Player" below.

-- From the bHaptics developer portal. While they are empty, the mod only logs
-- the effects instead of playing them.
local APP_ID  = "6b27bc04454db579825238bc"
local API_KEY = "GQomSgnM5TGcyUSTwTZv"

local MOD_VERSION = "0.5.0"  -- keep in sync with the release tag (v0.5.0)
local MOD_TAG     = "[AsgardsWrath_bhaptics] "
local DEBUG       = false     -- true: log effects, state changes and timing. Set to false for a release!
local WATCH       = false    -- true: also log many values of the game, to find new effects. Takes more time, needs DEBUG

-- ─── Tuning ───────────────────────────────────────────────────────────────────

local PAUSE_MS       = 16      -- pause between two passes
local ENEMY_MS       = 30      -- enemies
local SLOW_MS        = 100     -- health, loot, explosions
local STATUS_MS      = 250     -- status effects, companion, quests
local SEARCH_MS      = 2000    -- how often the local player is searched for at the start
local RESTART_MS     = 1000    -- status effects: a longer pattern starts again after this time
local HEARTBEAT_MS   = 1000    -- low-health heartbeat interval
local READY_MS       = 3000    -- the same player has to be there for so long and for
local READY_PASSES   = 60      -- so many passes before any of its functions is called
local SETTLE_MS      = 4000    -- nothing plays right after a level has loaded
local MODE_QUIET_MS  = 1000    -- no weapon effects this soon after switching between god and mortal
local HOLSTER_MS     = 300     -- how long ago the hand may have been at the holster
local SWING_MS       = 250     -- a contact this soon after a swing is a hit, otherwise a block
local THROW_SPEED    = 250     -- hand speed in cm/s that makes letting go a throw
local THROW_AT_SLOT  = 400     -- same with the hand at a holster, e.g. over the shoulder
local EXPLOSION_RANGE = 2500   -- how far away an explosion can be felt, in cm
local ENEMY_RANGE    = 500     -- how far away an enemy that hits or is blocked can be, in cm
local TELEPORT_DISTANCE = 300  -- moving so far between two passes is a teleport, in cm
local TRACK_MS       = 30000   -- how long a thrown weapon is watched

local LOW_HEALTH     = 0.25    -- heartbeat below this share of the maximum health
local MIN_CHANGE     = 0.01    -- smaller health changes are ignored (share of the maximum)
local AILMENT_CHANGE = 0.05    -- same while burning, poisoned, ... which hurts all the time
local HIT_PAUSE_MS   = 150     -- one swing can touch several body parts: at most one effect in this time
local CRUSH_SQUEEZE  = 0.7     -- how far trigger or grip have to be pressed for crushing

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

-- Tells if this is the game's main thread. See native\game_thread.c for the odd way to call it.
local IsGameThread
do
    local path = package.searchpath("game_thread", package.cpath)
    local func = path and package.loadlib(path, "is_game_thread")
    if func then
        IsGameThread = function() return func(true) == true end
        IsGameThread()      -- finds the main thread, which takes a moment
    else
        Log("WARNING: Could not load game_thread.dll. The game might crash now and then, or not close completely.")
    end
end

local LOG_ONLY = APP_ID == "" or API_KEY == ""

-- ─── bHaptics play helpers ────────────────────────────────────────────────────
-- Event names are CamelCase here for readability; they are converted to lower
-- case, as in the developer portal, before they go to the SDK.

-- Always plays, even if the same event is still running
local function Effect(eventName, intensity, angleX)
    intensity = intensity or 1.0
    angleX    = (angleX or 0.0) % 360
    Debug("Effect %s (intensity %.2f, angle %.0f)", eventName, intensity, angleX)
    if LOG_ONLY then return end
    local reqId = bhaptics.play_param(eventName:lower(), 0, intensity, 1.0, angleX, 0.0)
    if type(reqId) == "number" and reqId < 0 then
        LogOnce("Could not play '" .. eventName:lower() .. "' - does the event exist in the developer portal?")
    end
end

-- Skipped while the same event is still running
local function EffectOnce(eventName, intensity, angleX)
    if not LOG_ONLY and bhaptics.is_playing_by_event_id(eventName:lower()) then return end
    Effect(eventName, intensity, angleX)
end

local function Stop(eventName)
    if LOG_ONLY then return end
    local ran, err = pcall(bhaptics.stop_by_event_id, eventName:lower())
    if not ran then LogOnce("Could not stop '" .. eventName:lower() .. "': " .. tostring(err)) end
end

-- ─── General helpers ──────────────────────────────────────────────────────────

local function NowMs()
    return os.clock() * 1000
end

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
local function Prop(obj, name)
    local ran, value = pcall(function() return obj[name] end)
    if ran and IsValid(value) then return value end
    return nil
end

-- Number or boolean property
local function Value(obj, name)
    local ran, value = pcall(function() return obj[name] end)
    if ran and (type(value) == "number" or type(value) == "boolean") then return value end
    return nil
end

-- Result of a function of an object, nil if that fails
local function Call(obj, name, ...)
    local args = { ... }
    local ran, value = pcall(function() return obj[name](obj, table.unpack(args)) end)
    if ran then return value end
    LogOnce("Could not call " .. name .. ": " .. tostring(value))
    return nil
end

-- Full path of an object without the class name in front
local function PathOf(obj)
    if not IsValid(obj) then return nil end
    local ran, name = pcall(function() return obj:GetFullName() end)
    if not ran or type(name) ~= "string" then return nil end
    return name:match("^%S+%s+(.+)$") or name
end

local function ShortName(obj)
    local path = PathOf(obj)
    return path and path:match("[^./:]+$") or "unknown"
end

-- Copies X/Y/Z out of whatever UE4SS hands us (struct userdata or table)
local function ToVector(v)
    if v == nil then return nil end
    local ran, x, y, z = pcall(function() return v.X, v.Y, v.Z end)
    if ran and type(x) == "number" and type(y) == "number" and type(z) == "number" then
        return { X = x, Y = y, Z = z }
    end
    return nil
end

local function ToRotation(v)
    if v == nil then return nil end
    local ran, pitch, yaw, roll = pcall(function() return v.Pitch, v.Yaw, v.Roll end)
    if ran and type(pitch) == "number" and type(yaw) == "number" and type(roll) == "number" then
        return { Pitch = pitch, Yaw = yaw, Roll = roll }
    end
    return nil
end

local function Struct(obj, name)
    local ran, value = pcall(function() return obj[name] end)
    return ran and value or nil
end

local function LocationOf(actor)
    if not IsValid(actor) then return nil end
    local ran, location = pcall(function() return actor:K2_GetActorLocation() end)
    return ran and ToVector(location) or nil
end

-- Distance between two vectors or rotations, 0 if one of them is missing
local function Difference(a, b)
    if a == nil or b == nil then return 0 end
    local sum = 0
    for key, value in pairs(a) do
        local d = value - b[key]
        if key == "Yaw" or key == "Pitch" or key == "Roll" then d = (d + 180) % 360 - 180 end
        sum = sum + d * d
    end
    return math.sqrt(sum)
end

-- Objects in an array property. Never read outside of 1..#: UE4SS would make the game's
-- array longer then!
local function Each(obj, name, func)
    local ran, list = pcall(function() return obj[name] end)
    if not ran or list == nil then return end
    local counted, count = pcall(function() return list:GetArrayNum() end)
    if not counted or type(count) ~= "number" then return end
    for i = 1, math.min(count, 200) do
        local item = list[i]
        if IsValid(item) then func(item) end
    end
end

local function Count(obj, name)
    local ran, count = pcall(function() return obj[name]:GetArrayNum() end)
    return ran and type(count) == "number" and count or nil
end

local function AddressOf(obj)
    local ran, address = pcall(function() return obj:GetAddress() end)
    return ran and address or nil
end

-- ─── State ────────────────────────────────────────────────────────────────────
-- Only object paths are kept between passes, never the objects themselves: a stale
-- object reference can crash the game after a level change. The one exception is the
-- engine's local player, which stays the same until the game is closed.
-- God and mortal are the same pawn (PlayerGodPawn) in different player modes.

-- EPlayerMode
local MODE_GOD, MODE_MORTAL, MODE_POSSESSION = 0, 1, 5

local NONE = -100000        -- time of something that hasn't happened yet

local localPlayer
local playerAddress         -- a level that is loaded again has a new player with the same path
local playerPath, playerSince, playerPasses, ready = nil, 0, 0, false
local mode, modeSince, announced          -- announced: god or mortal, whichever had its effect last
local health, launched, companion, questNotify
local lastDeath, convertAt, hurtAt, stompAt, launchAt, launchAngle, holsterAt
local hands, weapons, drawn, ailments, units, shakes, lootNotes, dashing, stomping, causer, statusAt, watched
local place, placeAt, dashAt, climbAt

local function ResetState()
    mode, modeSince, announced = nil, NONE, nil
    health, launched, companion, questNotify = nil, nil, nil, nil
    convertAt, hurtAt, stompAt, launchAt, launchAngle = NONE, NONE, NONE, NONE, nil
    holsterAt = NONE
    dashing, stomping, causer = nil, nil, nil
    place, placeAt, dashAt, climbAt = nil, NONE, NONE, NONE
    lootNotes, statusAt = {}, {}
    hands    = { L = { slotAt = NONE }, R = { slotAt = NONE } }   -- item, squeeze, convert, slot, slotAt, positions
    weapons  = {}       -- path -> state of a weapon that is or was in a hand
    drawn    = {}       -- path -> true for every weapon that has been in a hand
    ailments = {}       -- EStatusAilmentType -> true
    units    = {}       -- address of an enemy -> time since it was hit last, health
    shakes   = nil      -- addresses of the camera shakes that are running
    watched  = {}       -- for the debug log
end
lastDeath = NONE
ResetState()

-- While a level loads, the game fills holsters and sets the health
local function Settled()
    return ready and NowMs() - playerSince > SETTLE_MS
end

-- Holding weapons as a mortal, and not just changing modes
local function Fighting()
    return Settled() and mode == MODE_MORTAL and NowMs() - modeSince > MODE_QUIET_MS
end

local HAND_NAMES = { L = "LeftHand", R = "RightHand" }

-- ─── Direction ────────────────────────────────────────────────────────────────

-- bHaptics angle of a world direction that points from the player to the source.
-- 0 = front, counter-clockwise: 90 = left, 180 = back, 270 = right. nil if unknown
local function VestAngle(player, dx, dy)
    if math.abs(dx) < 0.001 and math.abs(dy) < 0.001 then return nil end
    -- The camera follows the headset, the player's capsule might not
    local ran, yaw = pcall(function()
        return player.Controller.PlayerCameraManager:GetCameraRotation().Yaw
    end)
    if not ran or type(yaw) ~= "number" then return nil end
    return (yaw - math.deg(math.atan(dy, dx))) % 360
end

-- ─── God and mortal ───────────────────────────────────────────────────────────

local function ModeTick(player)
    local new = Value(player, "PlayerMode")
    if type(new) ~= "number" or new == mode then return end
    local old = mode
    mode, modeSince = new, NowMs()
    health = nil        -- god and mortal have separate health
    Debug("Player mode %s -> %d", tostring(old), new)

    -- The change begins with the possession mode, if there is one
    local target
    if new == MODE_POSSESSION then
        target = old == MODE_MORTAL and MODE_GOD or MODE_MORTAL
    elseif new == MODE_GOD or new == MODE_MORTAL then
        target = new
    end
    if target == nil or target == announced then return end
    local silent = announced == nil or not Settled()
    announced = target
    if not silent then Effect(target == MODE_GOD and "GodMode" or "MortalMode") end
end

-- ─── Health ───────────────────────────────────────────────────────────────────

local FACTION_ENEMY  = 1    -- EFaction
local HEALTH_CURRENT = 3    -- EPlayerHealthMode: whichever of god or mortal is active

-- Location and name of the closest enemy that is alive
local function ClosestEnemy(player, from)
    local game = Prop(player, "Mode")
    if game == nil or from == nil then return nil end
    local best, name, distance = nil, nil, ENEMY_RANGE
    local function Check(unit)
        if Value(unit, "Faction") ~= FACTION_ENEMY or (Value(unit, "Health") or 0) <= 0 then return end
        local location = LocationOf(unit)
        local d = location and Difference(location, from) or distance
        if d < distance then best, name, distance = location, ShortName(unit), d end
    end
    Each(game, "UnitList", Check)
    Each(game, "UnmanagedUnitList", Check)
    return best, name
end

local function OnDamage(player, lost)
    -- Fire, poison etc. hurt all the time and have an effect of their own
    if next(ailments) ~= nil and lost < AILMENT_CHANGE then return end
    hurtAt = NowMs()
    local causer = Prop(player, "CurrentDamageCauser")
    local from, to = LocationOf(player), LocationOf(causer)
    local angle = from and to and VestAngle(player, to.X - from.X, to.Y - from.Y)
    local source = ShortName(causer)
    if angle == nil and NowMs() - launchAt < 300 then
        angle, source = launchAngle, "knockback"
    elseif angle == nil then
        -- The game rarely tells who it was, so it's the closest enemy
        local enemy, name = ClosestEnemy(player, from)
        if enemy ~= nil then
            angle, source = VestAngle(player, enemy.X - from.X, enemy.Y - from.Y), name .. " (closest)"
        end
    end
    Debug("Lost %.1f %% health, caused by %s", lost * 100, source)
    Effect("Impact", math.min(1.0, 0.5 + lost * 2), angle)
end

local function HealthTick(player)
    local value, max = Call(player, "GetHealth", HEALTH_CURRENT), Call(player, "GetHealthMax", HEALTH_CURRENT)
    if type(value) ~= "number" or type(max) ~= "number" or max <= 0 then return end
    local new, old = value / max, health
    health = new

    -- Hits that cost no health, for example because of armor
    local source = Prop(player, "CurrentDamageCauser")
    source = source and AddressOf(source)
    if source ~= causer then
        local hit = source ~= nil and old ~= nil and new > old - MIN_CHANGE
        causer = source
        Debug("Damage causer: %s", source and ShortName(Prop(player, "CurrentDamageCauser")) or "none")
        if hit and next(ailments) == nil and Settled() and not Throttled("Impact", 300) then
            OnDamage(player, 0)
            return
        end
    end
    if old == nil then
        Debug("Health %.0f %%", new * 100)
        return
    end
    if new <= 0 and old > 0 then
        if mode == MODE_MORTAL or mode == MODE_GOD then
            lastDeath = NowMs()
            if Settled() then Effect("Death") end
        end
    elseif old > 0 and Settled() then
        if new <= old - MIN_CHANGE then
            Throttled("Impact", 0)
            OnDamage(player, old - new)
        elseif new >= old + MIN_CHANGE then
            EffectOnce("Heal")
        end
    end
    if new > 0 and new < LOW_HEALTH and Settled() and not Throttled("LowHealth", HEARTBEAT_MS) then
        EffectOnce("HeartBeat")
    end
end

-- Thrown back by an enemy. The direction is where the player flies to.
local function LaunchTick(player)
    local active = Value(player, "bIsPlayerLaunchActive") == true
    if active and launched == false and Settled() and not Throttled("Knockback", 500) then
        local ran, direction = pcall(function() return ToVector(player.LaunchDirection) end)
        launchAt, launchAngle = NowMs(), ran and direction and VestAngle(player, -direction.X, -direction.Y) or nil
        Effect("Knockback", 1.0, launchAngle)
    end
    launched = active
end

-- EStatusAilmentType
local AILMENTS = {
    [1] = "StatusFire",  [2] = "StatusIce",  [3] = "StatusShock", [4] = "StatusPoison",
    [5] = "StatusBleed", [6] = "StatusBind", [9] = "StatusCurse",
}

local function AilmentTick(player)
    for ailment, eventName in pairs(AILMENTS) do
        local active = Call(player, "GetIsStatusAilmentActive", ailment) == true
        if active ~= (ailments[ailment] == true) then
            Debug("%s %s", eventName, active and "begins" or "ends")
        end
        ailments[ailment] = active or nil
        -- Again when the pattern is over, but at least every second
        if active and Settled() then
            local playing = not LOG_ONLY and bhaptics.is_playing_by_event_id(eventName:lower())
            if not playing or NowMs() - (statusAt[ailment] or NONE) >= RESTART_MS then
                if playing then Stop(eventName) end
                statusAt[ailment] = NowMs()
                Effect(eventName)
            end
        elseif statusAt[ailment] ~= nil then
            statusAt[ailment] = nil
            Stop(eventName)
        end
    end
end

-- ─── Teleport, dash and stomp ─────────────────────────────────────────────────

-- The game moves the player to another place in the same level. Nothing in the game tells
-- about that, so it is whenever the player is suddenly somewhere else.
local function TeleportTick(player)
    local now = NowMs()
    if Value(player, "bIsClimbing") == true then climbAt = now end      -- the game helps at the top
    local last, pause = place, now - placeAt
    place, placeAt = LocationOf(player), now
    -- The menu and changing between god and mortal move the player, too
    if mode ~= MODE_MORTAL and mode ~= MODE_GOD or now - modeSince < MODE_QUIET_MS then place = nil end
    if last == nil or place == nil then return end

    local distance = Difference(place, last)
    -- Someone who is moving gets further when the game stutters
    if distance < TELEPORT_DISTANCE + math.min(pause, 1000) then return end
    -- Walking by teleport, if it is turned on in the game's settings
    local walking = Value(player, "bIsMoveTeleportCoolDownActive") == true
        or Value(player, "bIsMoveTeleportInterpActive") == true
    local reason = not Settled() and "level has just loaded" or now - lastDeath < 15000 and "death"
        or now - climbAt < 1000 and "climbing" or now - dashAt < 500 and "dash" or walking and "walking"
    Debug("Moved %.0f cm within %.0f ms%s", distance, pause, reason and ", no teleport: " .. reason or "")
    if not reason and not Throttled("Teleport", 1000) then Effect("Teleport") end
end

local function MoveTick(player)
    local dash = Call(player, "IsPlayerDashActive") == true
    if dash and dashing == false and Settled() and not Throttled("Dash", 200) then
        local root = Prop(player, "RootComponent")
        local velocity = root and ToVector(Struct(root, "ComponentVelocity"))
        Effect("Dash", 1.0, velocity and VestAngle(player, velocity.X, velocity.Y))
    end
    dashing = dash
    if dash then dashAt = NowMs() end

    -- The mortal stomps on the ground
    local avatar = Prop(player, "ModelAvatar")
    local animation = avatar and Prop(avatar, "AnimScriptInstance")
    local stomp = animation ~= nil and Value(animation, "bHeroStompAnimPlaying") == true
    if stomp and stomping == false and mode == MODE_MORTAL and Settled() and not Throttled("Stomp", 500) then
        stompAt = NowMs()
        Effect("Stomp")
    end
    stomping = stomp
end

-- ─── Holsters ─────────────────────────────────────────────────────────────────
-- The hand knows the holster it is at. If not, the holster knows the weapons that have
-- been drawn from it.

local SLOT_NAMES = {
    Hip_L      = "LeftPlayerItemAttachment",     Hip_R      = "RightPlayerItemAttachment",
    Shoulder_L = "BackLeftPlayerItemAttachment", Shoulder_R = "BackRightPlayerItemAttachment",
}

-- Remembers the holster that a hand is at
local function SlotTick(player, obj, hand)
    local at = Prop(obj, "pendingItemAttach") or Prop(obj, "InteractAttach")
    local address = at and AddressOf(at)
    if address == nil then return end
    for slot, name in pairs(SLOT_NAMES) do
        local attachment = Prop(player, name)
        if attachment ~= nil and AddressOf(attachment) == address then
            hand.slot, hand.slotAt = slot, NowMs()
            return
        end
    end
end

-- Calls func(slot, weapon) for every weapon that has been drawn from a holster
local function EachDrawn(player, func)
    for slot, name in pairs(SLOT_NAMES) do
        local proxy = Prop(player, name)
        proxy = proxy and Prop(proxy, "AttachedItem")
        if proxy ~= nil then
            Each(proxy, "WeaponList", function(weapon) func(slot, weapon) end)
            local second = Prop(proxy, "SubWeapon")
            if second ~= nil then func(slot, second) end
        end
    end
end

local function NearSlot(hand)
    return NowMs() - hand.slotAt < HOLSTER_MS and hand.slot or nil
end

-- ─── Weapons ──────────────────────────────────────────────────────────────────

-- EThrowState
local THROW_DEFAULT, THROW_GRAB, THROW_THROWN = 0, 1, 2
local THROW_PULL, THROW_RETRACT, THROW_DROPPED = 4, 5, 6
local PARRY_PERFECT = 1     -- EWeaponPerfectReflectResult

local function Hit(weapon, side, reason)
    weapon.lastContact = NowMs()
    weapon.pendingAt = nil
    if not Fighting() or Throttled("MeleeHit" .. side, HIT_PAUSE_MS) then return end
    Debug("Melee hit (%s)", reason)
    Effect("MeleeHit_" .. side)
end

-- The weapon touched something. If that was no enemy, it's a hit or a block, depending on
-- whether it was swung. block: it was a block in any case.
local function Contact(weapon, reason, block)
    if block and weapon.pendingAt ~= nil then weapon.block = true end
    if weapon.pendingAt ~= nil or NowMs() - (weapon.lastContact or NONE) < HIT_PAUSE_MS then return end
    Debug("Contact (%s)", reason)
    weapon.pendingAt, weapon.block = NowMs(), block
end

-- A weapon that left the hand: the hand knows the one that was thrown, the holster the
-- ones that were drawn from it
local function FindReleased(player, path)
    for _, name in pairs(HAND_NAMES) do
        local hand = Prop(player, name)
        local thrown = hand and Prop(hand, "RegisterThrowableWeapon")
        if thrown ~= nil and PathOf(thrown) == path then return thrown end
    end
    local found
    EachDrawn(player, function(_, weapon)
        if found == nil and PathOf(weapon) == path then found = weapon end
    end)
    return found
end

-- Reads everything about one weapon that is or was in a hand
local function WeaponTick(player, path, weapon)
    local obj = weapon.held
    weapon.held = nil           -- HandTick sets it again at the next pass
    local released = obj == nil
    if released then
        -- Only throwable weapons are still interesting, until they are back to normal
        local away = NowMs() - weapon.seen
        if weapon.throw == nil or away > TRACK_MS
            or ((weapon.throw == THROW_DEFAULT or weapon.throw == THROW_DROPPED) and away > 1000) then
            weapons[path] = nil
            return
        end
        if Throttled("Find" .. path, 50) then return end
        obj = FindReleased(player, path)
        if obj == nil then
            -- Put into a holster, so it doesn't exist anymore
            if weapon.throw == THROW_GRAB and away > 500 then weapons[path] = nil end
            return
        end
    end
    local side = weapon.side
    local first = weapon.freeze == nil

    -- Thrown and caught. Only throwable weapons have a throw state.
    local state = Value(obj, "ThrowState")
    if state ~= weapon.throw then
        if not first and state ~= nil then
            Debug("Throw state of %s: %s -> %d", ShortName(obj), tostring(weapon.throw), state)
            if Fighting() then
                if state == THROW_THROWN then
                    if not Throttled("Throw" .. side, 500) then Effect("Throw_" .. side) end
                elseif state == THROW_GRAB and (weapon.throw == THROW_THROWN or weapon.throw == THROW_PULL
                    or weapon.throw == THROW_RETRACT) then
                    Effect("Catch_" .. side)
                end
            end
        end
        weapon.throw = state
    end

    -- Special attacks: the ability is switched on, or the weapon is charged with it
    local ability = Value(obj, "CurrentAbilityMode") or Value(obj, "CurrentFistAbility") or 0
    local buff = Value(obj, "bIsSwingBuffActive") == true
    if not first and ((ability ~= weapon.ability and ability ~= 0) or (buff and not weapon.buff)) then
        Debug("Special of %s: ability %d, buff %s", ShortName(obj), ability, tostring(buff))
        if Fighting() and not Throttled("Special", 500) then Effect("Special_" .. side) end
    end
    weapon.ability, weapon.buff = ability, buff

    if released then
        weapon.freeze = false
        return
    end

    -- Contact with an enemy: UnitTick notices it, and the gauge for the special rises
    if Value(obj, "MeleeSwingActive") == true then weapon.swungAt = NowMs() end
    local swung = NowMs() - (weapon.swungAt or NONE) < SWING_MS
    local gauge = Value(obj, "WeaponGauge") or 0
    local enemy = Prop(obj, "OverlappingEnemy")
    enemy = enemy and AddressOf(enemy)
    if not first then
        if gauge > weapon.gauge + 0.001 then Hit(weapon, side, "gauge") end
        if enemy ~= nil and enemy ~= weapon.enemy and swung then Hit(weapon, side, "enemy") end
    end
    weapon.gauge, weapon.enemy = gauge, enemy

    -- Contact with anything: the weapon wears off, recoils, or the game holds the hand for
    -- a moment
    local wear = Value(obj, "Health")
    if not first and wear and weapon.wear and wear < weapon.wear then Contact(weapon, "wear") end
    weapon.wear = wear

    local pivot = Prop(obj, "RecoilPivotScene")
    if pivot ~= nil then
        local location = ToVector(Struct(pivot, "RelativeLocation"))
        local rotation = ToRotation(Struct(pivot, "RelativeRotation"))
        local moved = Difference(location, weapon.location) > 0.5 or Difference(rotation, weapon.rotation) > 2
        weapon.location, weapon.rotation = location, rotation
        if moved then
            if not first and NowMs() - (weapon.movedAt or NONE) > 100 then Contact(weapon, "recoil") end
            weapon.movedAt = NowMs()
        end
    end

    local handObj = Prop(player, HAND_NAMES[side])
    local freeze = Call(obj, "GetIsWeaponHandFreeze") == true
        or (handObj ~= nil and Value(handObj, "bIsHandFreezeActive") == true)
    if freeze and not first and not weapon.freeze then Contact(weapon, "freeze") end
    weapon.freeze = freeze

    if weapon.pendingAt ~= nil and NowMs() - weapon.pendingAt > 30 then
        weapon.pendingAt = nil
        if swung and not weapon.block and not path:find("Shield", 1, true) then
            Hit(weapon, side, "swing")
        else
            weapon.lastContact = NowMs()
            if Fighting() and not Throttled("Block" .. side, HIT_PAUSE_MS) then Effect("Block_" .. side) end
        end
    end

    -- Arrows and the like that are caught or knocked away
    local arrow = Prop(obj, "CurrentSwatProjectile")
    arrow = arrow and AddressOf(arrow)
    if not first and arrow ~= nil and arrow ~= weapon.arrow then Contact(weapon, "projectile", true) end
    weapon.arrow = arrow

    local parry = Value(obj, "PerfectParryResult")
    if not first and parry ~= weapon.parry and parry == PARRY_PERFECT and Fighting() then
        Effect("Parry_" .. side)
    end
    weapon.parry = parry

    -- Shots: crossbow and staff are loaded until they fire, the bow reloads afterwards
    local loaded = Value(obj, "bIsCrossBowLoaded")
    if loaded == nil then loaded = Value(obj, "bIsProjectileLoaded") end
    if loaded == nil then
        local reloading = Value(obj, "bIsBowReloadPending")
        if reloading ~= nil then loaded = not reloading end
    end
    local bow = Prop(obj, "BowProjectileAttachment")
    if bow ~= nil then loaded = Prop(bow, "CurrentProjectile") ~= nil end
    if not first and loaded == false and weapon.loaded == true and Fighting()
        and not Throttled("Shoot" .. side, 200) then
        Effect("Shoot_" .. side)
    end
    weapon.loaded = loaded
end

-- ─── Hands ────────────────────────────────────────────────────────────────────

local function Crush(side, what)
    if not Settled() or Throttled("Crush" .. side, 400) then return end
    Debug("Crushed %s", what)
    Effect("Crush_" .. side)
end

local function IsWeapon(path)
    return path:find("Weapon", 1, true) ~= nil or path:find("Sword", 1, true) ~= nil
        or path:find("Axe", 1, true) ~= nil or path:find("Shield", 1, true) ~= nil
        or path:find("Bow", 1, true) ~= nil or path:find("Staff", 1, true) ~= nil
        or path:find("Dagger", 1, true) ~= nil or path:find("Fist", 1, true) ~= nil
        or path:find("Spear", 1, true) ~= nil or path:find("Summoner", 1, true) ~= nil
end

-- Speed of the controller in cm/s during the last moments
local function HandSpeed(player, side, hand)
    local controller = Prop(player, side == "L" and "LeftMotionController" or "RightMotionController")
    local location = controller and ToVector(Struct(controller, "RelativeLocation"))
    local now, list = NowMs(), hand.positions or {}
    hand.positions = list
    if location ~= nil then list[#list + 1] = { at = now, location = location } end
    while list[1] ~= nil and (now - list[1].at > 150 or #list > 16) do table.remove(list, 1) end
    local speed = 0
    for i = 2, #list do
        local ms = list[i].at - list[i - 1].at
        if ms > 5 then
            speed = math.max(speed, Difference(list[i].location, list[i - 1].location) * 1000 / ms)
        end
    end
    return speed
end

local function OnGrab(player, side, hand, item)
    if not IsWeapon(item) then return end
    weapons[item] = weapons[item] or { gauge = 0 }
    local slot = NearSlot(hand)
    local near = slot
    if slot == nil then
        EachDrawn(player, function(name, weapon)
            if slot == nil and PathOf(weapon) == item then slot = name end
        end)
    end
    Debug("Grabbed at %s, drawn from %s", tostring(near), tostring(slot))
    -- The holster knows its weapons all the time, also when they are picked up or caught
    local new = not drawn[item]
    drawn[item] = true
    if slot ~= nil and Fighting() and (near ~= nil or new) then Effect("Unholster" .. slot) end
end

local function OnRelease(player, side, hand, item, speed, selected)
    local slot = IsWeapon(item) and NearSlot(hand) or nil
    Debug("Released at %s, %.0f cm/s, squeeze %.1f, inventory %s",
        tostring(slot), speed, hand.squeeze or 0, tostring(selected))
    if not Settled() or NowMs() - modeSince < MODE_QUIET_MS then return end
    if mode == MODE_MORTAL then
        if slot ~= nil and speed < THROW_AT_SLOT then
            holsterAt = NowMs()
            Effect("Holster" .. slot)
        elseif selected then
            if not Throttled("Loot", 500) then Effect("Loot") end
        elseif speed > THROW_SPEED and not hand.fixed and not Throttled("Throw" .. side, 500) then
            Effect("Throw_" .. side)
        end
    elseif mode == MODE_GOD and (hand.squeeze or 0) > CRUSH_SQUEEZE and speed < THROW_SPEED then
        -- The hand is still closed, so the thing in it is gone
        Crush(side, item:match("[^./:]+$"))
    end
end

local function HandTick(player, side)
    local obj, hand = Prop(player, HAND_NAMES[side]), hands[side]
    if obj == nil then return end
    local itemObj = Prop(obj, "grabbedItem")
    local item = PathOf(itemObj)
    local speed = HandSpeed(player, side, hand)
    hand.squeeze = math.max(Value(obj, "TriggerAxis") or 0, Value(obj, "GripAxis") or 0)
    hand.address = AddressOf(obj)
    SlotTick(player, obj, hand)

    -- An animal is being converted. That replaces the thing in the hand, too.
    local convert = Prop(obj, "ConvertCompleteVFX")
    convert = convert and AddressOf(convert)
    if convert ~= nil and convert ~= hand.convert then
        convertAt = NowMs()
        if mode == MODE_GOD and Settled() and not Throttled("Convert", 1500) then Effect("Convert") end
    end
    hand.convert = convert

    if item ~= hand.item then
        local old = hand.item
        hand.item = item
        Debug("Hand %s: %s", side, item and item:match("[^./:]+$") or "empty")
        if old ~= nil and item ~= nil and mode == MODE_GOD then
            -- A crushed animal leaves something in the hand, like a feather
            if NowMs() - convertAt > 1500 then Crush(side, old:match("[^./:]+$")) end
        elseif old ~= nil and item == nil then
            OnRelease(player, side, hand, old, speed, hand.selected == true)
        end
        if item ~= nil then
            -- Chests, doors, levers and ladders can be grabbed, but not thrown
            hand.fixed = Value(itemObj, "m_maxTurnAngle") ~= nil
                or Value(itemObj, "bApplyRotationOnTeleportDown") ~= nil
            OnGrab(player, side, hand, item)
        end
    end
    hand.selected = Prop(obj, "InventorySelection") ~= nil
    if item ~= nil and weapons[item] ~= nil then
        local weapon = weapons[item]
        weapon.side, weapon.held, weapon.seen = side, itemObj, NowMs()
        weapon.address = AddressOf(itemObj)
    end

    -- Crushed enemies can stay in the hand
    if mode == MODE_GOD and item ~= nil and hand.squeeze > CRUSH_SQUEEZE and hand.crushed ~= item then
        local life = Value(itemObj, "Health")
        if life ~= nil and life <= 0 and hand.alive == item then
            hand.crushed = item
            Crush(side, item:match("[^./:]+$"))
        elseif life ~= nil and life > 0 then
            hand.alive = item
        end
    end

    -- The god hits the ground
    local smash = Value(obj, "bIsGroundSmashStarted") == true
    if smash and hand.smash == false and mode == MODE_GOD and Settled() and not Throttled("Stomp", 500) then
        Effect("Stomp")
    end
    hand.smash = smash
end

-- ─── Enemies ──────────────────────────────────────────────────────────────────
-- Every enemy knows when and by what it has been hit last, and what it is doing.

-- EUnitState
local UNIT_RECOIL, UNIT_GUARD_REACT = 26, 35

-- An attack of the enemy has been stopped: by the shield, or else by the weapon that is
-- closer to the enemy
local function OnUnitBlocked(player, unit)
    local to, from = LocationOf(unit), LocationOf(player)
    if to == nil or from == nil or Difference(to, from) > ENEMY_RANGE then return end
    local best, distance
    for path, weapon in pairs(weapons) do
        if weapon.held ~= nil then
            local at = LocationOf(weapon.held)
            local d = path:find("Shield", 1, true) and -1 or (at and Difference(at, to) or 10000)
            if best == nil or d < distance then best, distance = weapon, d end
        end
    end
    Debug("%s was blocked", ShortName(unit))
    if best ~= nil then Contact(best, "enemy recoil", true) end
end

-- The enemy has stopped an attack of the player
local function OnUnitGuarded(unit)
    Debug("%s guarded", ShortName(unit))
    local best
    for _, weapon in pairs(weapons) do
        if weapon.held ~= nil and NowMs() - (weapon.swungAt or NONE) < 500
            and (best == nil or weapon.swungAt > best.swungAt) then best = weapon end
    end
    if best ~= nil then Contact(best, "enemy guard") end
end

-- A barrel that hits at least one enemy. The camera doesn't shake then.
local function Explosion(player, location)
    local from = LocationOf(player)
    local distance = from and location and Difference(from, location) or EXPLOSION_RANGE / 2
    Debug("Explosion at %.0f cm", distance)
    if distance < EXPLOSION_RANGE and Settled() and not Throttled("Shake", 500) then
        Effect("ExplosionNearby", 1.0 - 0.7 * distance / EXPLOSION_RANGE)
    end
end

-- maybe: only the health is lower, which can be fire or poison as well
local function OnUnitHit(player, unit, maybe)
    local source = Prop(unit, "CurrentDamageCauser")
    local address = source and AddressOf(source)
    if address ~= nil and address == AddressOf(unit) then return end    -- burning, for example
    Debug("%s was hit by %s", ShortName(unit), source and ShortName(source) or "unknown")
    if address == nil then return end
    for _, weapon in pairs(weapons) do
        if weapon.address == address then
            -- Not for weapons that have been thrown
            if weapon.held ~= nil and (not maybe or NowMs() - (weapon.swungAt or NONE) < 500) then Hit(weapon, weapon.side, "unit") end
            return
        end
    end
    if ShortName(source):find("Explosive", 1, true) and Value(source, "ThrowState") == nil then
        Explosion(player, LocationOf(source) or LocationOf(unit))
        return
    end
    -- The giant's fist is worn and not held, so it only knows its hand
    local worn = Value(source, "ThrowState") ~= THROW_THROWN and Prop(source, "WeaponHand")
    if worn then address = AddressOf(worn) end
    for side, hand in pairs(hands) do
        if hand.address == address and not maybe and Settled() and not Throttled("Punch" .. side, HIT_PAUSE_MS) then
            if mode == MODE_GOD then
                Effect("GodHit_" .. side)
            elseif mode == MODE_MORTAL then
                Effect("MeleeHit_" .. side)
            end
        end
    end
end

local function UnitTick(player)
    local game = Prop(player, "Mode")
    if game == nil then return end
    local current = {}
    local function Check(unit)
        local address = AddressOf(unit)
        local since, life = Value(unit, "TimeSinceLastDamage"), Value(unit, "Health")
        if address == nil or since == nil then return end
        local old = units[address]
        local state = Value(unit, "unitState")
        current[address] = { since = since, life = life, state = state }
        if old == nil then return end
        if state ~= old.state and Value(unit, "Faction") == FACTION_ENEMY then
            if state == UNIT_RECOIL then OnUnitBlocked(player, unit) end
            if state == UNIT_GUARD_REACT then OnUnitGuarded(unit) end
        end
        if since < old.since - 0.1 then
            OnUnitHit(player, unit)
        elseif life and old.life and life < old.life then
            OnUnitHit(player, unit, true)
        end
    end
    Each(game, "UnitList", Check)
    Each(game, "UnmanagedUnitList", Check)
    units = current
end

-- ─── Explosions and loot ──────────────────────────────────────────────────────

-- Explosions and heavy steps shake the camera
local function ShakeTick(player)
    local controller = Prop(player, "Controller")
    local camera = controller and Prop(controller, "PlayerCameraManager")
    local modifier = camera and Prop(camera, "CachedCameraShakeMod")
    if modifier == nil then return end
    local current = {}
    Each(modifier, "ActiveShakes", function(shake)
        local address = AddressOf(shake)
        if address == nil then return end
        current[address] = true
        if shakes ~= nil and not shakes[address] then
            local name, scale = ShortName(shake), Value(shake, "ShakeScale") or 1
            Debug("Camera shake %s, scale %.2f", name, scale)
            -- The game also shakes the camera when the player is hit (Generic) or stomps
            local own = name:find("Generic", 1, true) or NowMs() - stompAt < 800
            if Settled() and not own and not Throttled("Shake", 500) then
                Effect("ExplosionNearby", name:find("Light", 1, true) and 0.5 or 1.0)
            end
        end
    end)
    shakes = current
end

-- The game shows a note for everything that goes into the inventory. The list of notes
-- always has the same size, but the timer of a note only runs while it is shown.
local function LootTick(player)
    local ran, list = pcall(function() return player.LootNotificationQueue end)
    local count = ran and Count(player, "LootNotificationQueue") or 0
    for i = 1, math.min(count, 10) do
        local read, timer, number = pcall(function() return list[i].Timer, list[i].ItemNum end)
        if read and type(timer) == "number" then
            local note = lootNotes[i]
            if note == nil then
                note = { timer = timer, number = number, active = false }
                lootNotes[i] = note
            end
            local runs = timer ~= note.timer or number ~= note.number
            if runs and not note.active then
                Debug("Loot note %d: timer %.2f, number %s", i, timer, tostring(number))
                -- There is also a note for a weapon that is put into a holster
                if Settled() and NowMs() - holsterAt > 700 and not Throttled("Loot", 500) then Effect("Loot") end
            end
            note.timer, note.number, note.active = timer, number, runs
        end
    end
end

-- ─── Companion and quests ─────────────────────────────────────────────

local function AdventureTick(player)
    local path = PathOf(Call(player, "GetHeroCompanion")) or ""
    if path ~= companion then
        Debug("Companion: %s", path == "" and "none" or path:match("[^./:]+$"))
        if companion ~= nil and path ~= "" and Settled() and not Throttled("Companion", 1000) then
            Effect("Companion")
        end
        companion = path
    end

    local notify = Call(player, "GetIsPostQuestNotifyActive") == true
    if notify and questNotify == false and Settled() then Effect("QuestComplete") end
    questNotify = notify

end

-- ─── Debug log ────────────────────────────────────────────────────────────────
-- Values that might tell about effects that are missing or wrong.
-- Logged whenever they change, with DEBUG and WATCH = true.

-- Splits a list of names once and keeps the names. They must never be put together again
-- and again: UE4SS remembers where a property name is in memory, but not that Lua throws
-- unused text away. After a while, that crashes the game (UE4SS 3.0.1, to_const_wstring).
local function Names(text)
    local names = {}
    for name in text:gmatch("%S+") do names[#names + 1] = name end
    return names
end

local WATCH_PLAYER = Names [[
    PlayerStamina PlayerDashMode CurrentPendingCompanionCommand MouthAttachItem ActiveBattle
    bIsPlayerInCombatOld bIsLoadingScenePending bIsSlowmoActive bIsInventorySpaceActive bIsGameMenuActive
    bIsDelayedPostQuestNotifyActive PostQuestNotifyPopup bIsClimbing
]]
local WATCH_HAND = Names [[
    bIsHandDamageSupressActive bIsGroundSmashSwingStarted bIsGroundSmashStarted LiftedItem
    AnimalConvertVFX pendingItemAttach InventorySelection RegisterThrowableWeapon bIsHandFreezeActive
]]
local WATCH_WEAPON = { "PerfectParryResult", "OverlappingEnemy", "bIsWeaponActionStarted", "weaponActionIndex", "bIsAttackBuffActive" }

local function Report(key, value, text)
    local entry = watched[key]
    if entry == nil then
        watched[key] = { value = value, changes = 0, since = NowMs() }
        return
    end
    if entry.value == value then return end
    entry.value = value
    if NowMs() - entry.since > 10000 then entry.changes, entry.since = 0, NowMs() end
    entry.changes = entry.changes + 1
    if entry.changes <= 12 then
        Debug("Watch %s = %s%s", key, text and text() or tostring(value), entry.changes == 12 and " (too often)" or "")
    end
end

local function Watch(label, obj, names)
    if obj == nil then return end
    for _, name in ipairs(names) do
        local ran, value = pcall(function() return obj[name] end)
        if ran then
            if type(value) == "number" then
                value = value % 1 == 0 and math.floor(value) or (value > 0.5 and 1 or 0)
                Report(label .. "." .. name, value)
            elseif type(value) == "boolean" then
                Report(label .. "." .. name, value)
            elseif IsValid(value) then
                Report(label .. "." .. name, AddressOf(value), function() return ShortName(value) end)
            else
                Report(label .. "." .. name, "none")
            end
        end
    end
end

-- Quick values of the weapons, at every pass
local function WatchWeapons(player)
    if not (DEBUG and WATCH) then return end
    for side, hand in pairs(hands) do
        local weapon = hand.item and weapons[hand.item]
        if weapon and weapon.held then Watch("Weapon " .. side, weapon.held, WATCH_WEAPON) end
    end
end

local function WatchTick(player)
    if not (DEBUG and WATCH) then return end
    for side, name in pairs(HAND_NAMES) do Watch("Hand " .. side, Prop(player, name), WATCH_HAND) end
    Watch("Player", player, WATCH_PLAYER)
    local game = Prop(player, "Mode")
    if game ~= nil then
        Report("Enemies", (Count(game, "UnitList") or 0) + (Count(game, "UnmanagedUnitList") or 0))
    end
end

-- ─── Main loop ────────────────────────────────────────────────────────────────

-- The player that the engine's local player controls right now. During a level change
-- there is none, so a pawn of the old level isn't used anymore.
local function CurrentPlayer()
    if not localPlayer then
        if Throttled("Search", SEARCH_MS) then return nil end
        -- Takes 10 to 50 ms, so it's the only time that the mod searches for an object
        local found = StaticFindObject("/Engine/Transient.GameEngine_0:LocalPlayer_0")
        localPlayer = IsValid(found) and found or nil
        Debug("Local player %s", localPlayer and "found" or "not found yet")
        if not localPlayer then return nil end
    end
    local controller = Prop(localPlayer, "PlayerController")
    local pawn = controller and Prop(controller, "Pawn")
    if pawn == nil or Value(pawn, "bActorIsBeingDestroyed") == true then return nil end
    local path = PathOf(pawn)
    if path == nil or not path:find("PlayerGodPawn", 1, true) then
        LogOnce("Controlling something else: " .. tostring(path))
        return nil
    end
    return pawn, path
end

-- Returns the player once it is safe to call its functions, otherwise nil.
-- Only plain values are read until then.
local function ReadyPlayer()
    local player, path = CurrentPlayer()
    local address = player and AddressOf(player)
    if path ~= playerPath or address ~= playerAddress then
        -- Leaving a level, but not the start screen or after a death
        if path == nil and playerPath ~= nil and not playerPath:find("BootSequence", 1, true)
            and Settled() and NowMs() - lastDeath > 15000 and not Throttled("Travel", 10000) then
            Effect("Travel")
        end
        Debug("Player: %s", path or "none")
        playerPath, playerAddress = path, address
        playerSince, playerPasses, ready = NowMs(), 0, false
        ResetState()
    end
    if player == nil then return nil end

    if Value(player, "bIsLoadingSpaceActive") == true or Value(player, "bIsLoadingSceneActive") == true then
        if ready or playerPasses > 0 then Debug("Loading screen") end
        -- It also shows up when the last save is loaded after a death
        if Settled() and NowMs() - lastDeath > 15000 and not Throttled("Travel", 10000) then
            Effect("Travel")
        end
        playerSince, playerPasses, ready = NowMs(), 0, false
        ResetState()
        return nil
    end

    playerPasses = playerPasses + 1
    if not ready then
        if playerPasses < READY_PASSES or NowMs() - playerSince < READY_MS then return nil end
        ready = true
        Debug("Player is ready.")
    end
    return player
end

-- A failing part doesn't stop the others
local function Part(name, func, ...)
    local ran, err = pcall(func, ...)
    if not ran then LogOnce(name .. " failed: " .. tostring(err)) end
end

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
        if not Throttled("Status", STATUS_MS) then
            Part("Adventure", AdventureTick, player)
            Part("Ailments",  AilmentTick, player)
        end
        Part("Mode",       ModeTick, player)
        Part("Move",       MoveTick, player)
        Part("Teleport",   TeleportTick, player)
        Part("Left hand",  HandTick, player, "L")
        Part("Right hand", HandTick, player, "R")
        Part("Watch weapons", WatchWeapons, player)
        if not Throttled("Enemies", ENEMY_MS) then Part("Enemies", UnitTick, player) end
        local paths = {}
        for path in pairs(weapons) do paths[#paths + 1] = path end
        for _, path in ipairs(paths) do Part("Weapon", WeaponTick, player, path, weapons[path]) end
        if not Throttled("Slow", SLOW_MS) then
            Part("Launch",  LaunchTick, player)
            Part("Health",  HealthTick, player)
            Part("Shake",   ShakeTick, player)
            Part("Loot",    LootTick, player)
            Part("Watch",   WatchTick, player)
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

    -- ExecuteInGameThread() can also end up in one of Unreal's worker threads, where
    -- using game objects can crash the game. Try again then.
    if IsGameThread ~= nil and not IsGameThread() then
        wrongThread = wrongThread + 1
        if not rightThread and wrongThread > 2000 then
            Log("WARNING: The game thread was not recognized, going on without the check.")
            IsGameThread = nil
        end
        ExecuteWithDelay(1, Next)
        return
    end
    rightThread = true
    Part("Main loop", Tick)
    ExecuteWithDelay(PAUSE_MS, Next)
end

Next = function()
    started = false
    ExecuteInGameThread(Pass)
    started = true
end

ExecuteWithDelay(500, Next)

Log("Version " .. MOD_VERSION .. " loaded" .. (DEBUG and " (debug logging on)" or "") .. ", waiting for the player...")
