-- AsgardsWrath_bhaptics
-- UE4SS Lua mod for Asgard's Wrath (Sanzaru Games, Unreal Engine 4.19)
-- Triggers haptic feedback on bHaptics devices via bhaptics_wrapper.dll

-- From the bHaptics developer portal. While they are empty, the mod only logs
-- the effects instead of playing them.
local APP_ID  = "6b27bc04454db579825238bc"
local API_KEY = "GQomSgnM5TGcyUSTwTZv"

local MOD_VERSION = "0.1.0"  -- keep in sync with the release tag (v0.1.0)
local MOD_TAG     = "[AsgardsWrath_bhaptics] "
local DEBUG       = true     -- true: log every hook, effect, game sound and rumble. Set to false for a release!

-- ─── Tuning ───────────────────────────────────────────────────────────────────

local POLL_INTERVAL_MS = 2000   -- how often we look for the player / newly loaded blueprints
local HAND_MS          = 50     -- how often the hands are checked
local STATUS_MS        = 100    -- how often health, companion and status effects are checked
local HEARTBEAT_MS     = 1000   -- low-health heartbeat interval
local SETTLE_MS        = 3000   -- nothing plays right after a level has loaded
local MODE_QUIET_MS    = 1000   -- no holster effects this soon after switching between god and mortal

local LOW_HEALTH       = 0.25   -- heartbeat below this share of the maximum health
local MIN_CHANGE       = 0.01   -- smaller health changes are ignored (share of the maximum)
local HIT_PAUSE_MS     = 120    -- one swing can touch several body parts: at most one effect in this time
local EXPLOSION_RADIUS = 2500   -- Unreal units (cm) = 25 m
local EXPLOSION_MIN    = 0.3    -- intensity at that distance, 1.0 next to the player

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

-- sides: list of "L" / "R"
local function HandEffect(eventName, sides, intensity)
    for _, side in ipairs(sides) do Effect(eventName .. "_" .. side, intensity) end
end

-- ─── Connect to bHaptics Player ───────────────────────────────────────────────

local function Connect()
    local initOk, initErr = bhaptics.registry_and_init(API_KEY, APP_ID, "{}")
    if not initOk then
        Log("ERROR: Init failed: " .. tostring(initErr))
        return
    end
    Log("Connected.")
    ExecuteWithDelay(500, function() Effect("HeartBeat") end)
end

if LOG_ONLY then
    Log("No APP_ID / API_KEY set: effects are only logged, nothing will be played.")
elseif bhaptics.is_player_installed() and not bhaptics.is_player_running() then
    Log("bHaptics Player not running, launching it...")
    bhaptics.launch_player(true)
    ExecuteWithDelay(3000, Connect)
else
    Connect()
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

-- Value of a hook parameter, nil if it can't be read
local function Get(param)
    if param == nil then return nil end
    local ran, value = pcall(function() return param:get() end)
    if ran then return value end
    return nil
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

-- Works for actors and components
local function LocationOf(obj)
    if not IsValid(obj) then return nil end
    local ran, location = pcall(function() return obj:K2_GetActorLocation() end)
    if not ran then ran, location = pcall(function() return obj:K2_GetComponentLocation() end) end
    return ran and ToVector(location) or nil
end

-- ─── Player ───────────────────────────────────────────────────────────────────
-- Only object paths are kept between frames, never the objects themselves: a
-- stale object reference can crash the game after a level change.
-- God and mortal are the same pawn (PlayerGodPawn) in different player modes.

-- EPlayerMode
local MODE_GOD, MODE_MORTAL, MODE_POSSESSION = 0, 1, 5

local playerPath  = nil
local playerSince = 0
local mode        = nil      -- last player mode, nil = not known yet
local modeSince   = -10000
local announced   = nil      -- god or mortal, whichever had its effect last
local health      = nil      -- share of the maximum health (0..1), nil = not known yet
local lastDeath   = -100000
local lastHit     = -10000
local companion   = nil      -- path of the current companion, "" = none, nil = not known yet
local lastHeld    = {}       -- weapon path -> { side, time }
local throwState  = {}       -- weapon path -> last EThrowState

local function Player()
    if playerPath == nil then return nil end
    local player = StaticFindObject(playerPath)
    return IsValid(player) and player or nil
end

-- While a level loads, the game fills holsters and inventory and sets the health
local function Settled()
    return playerPath ~= nil and NowMs() - playerSince > SETTLE_MS
end

local function IsPlayer(obj)
    return playerPath ~= nil and PathOf(obj) == playerPath
end

-- ─── Hands ────────────────────────────────────────────────────────────────────

-- Only the player has AHand actors, so a valid hand is always the player's
local function HandSide(hand)
    if not IsValid(hand) then return nil end
    local left = Value(hand, "bIsLeft")
    if left == nil then return nil end
    return left and "L" or "R"
end

-- Hands that hold the item right now, as a list of "L" / "R". Empty for the
-- enemies' weapons, which use the same classes as the player's.
local function HeldSides(item)
    local sides = {}
    local path, player = PathOf(item), Player()
    if path == nil or player == nil then return sides end
    for _, name in ipairs({ "LeftHand", "RightHand" }) do
        local hand = Prop(player, name)
        if hand ~= nil and PathOf(Prop(hand, "grabbedItem")) == path then
            sides[#sides + 1] = name == "LeftHand" and "L" or "R"
        end
    end
    if #sides > 0 then return sides end
    -- Fists aren't held but worn
    if path:find("HeroFist_Left", 1, true)  then return { "L" } end
    if path:find("HeroFist_Right", 1, true) then return { "R" } end
    if path:find("LittleGiant_MechFist", 1, true) then
        local side = HandSide(Prop(item, "ThrowHand"))
        if side ~= nil then return { side } end
    end
    return sides
end

-- Remembers which hand held a weapon, because a thrown one has already left it
local function HandTick(player)
    for _, name in ipairs({ "LeftHand", "RightHand" }) do
        local hand = Prop(player, name)
        local path = hand and PathOf(Prop(hand, "grabbedItem"))
        if path ~= nil then
            lastHeld[path] = { side = name == "LeftHand" and "L" or "R", time = NowMs() }
        end
    end
end

-- ─── Direction ────────────────────────────────────────────────────────────────

-- The camera follows the headset, the player's capsule might not
local function HeadYaw(player)
    local ran, yaw = pcall(function()
        return player.Controller.PlayerCameraManager:GetCameraRotation().Yaw
    end)
    if ran and type(yaw) == "number" then return yaw end
    ran, yaw = pcall(function() return player:K2_GetActorRotation().Yaw end)
    if ran and type(yaw) == "number" then return yaw end
    return nil
end

-- 0 = front, counter-clockwise: 90 = left, 180 = back, 270 = right. nil if unknown
local function VestAngle(dx, dy)
    local player = Player()
    if player == nil or (math.abs(dx) < 0.001 and math.abs(dy) < 0.001) then return nil end
    local yaw = HeadYaw(player)
    if yaw == nil then return nil end
    return (yaw - math.deg(math.atan(dy, dx))) % 360
end

local function VestAngleTo(location)
    local from = LocationOf(Player())
    if location == nil or from == nil then return nil end
    return VestAngle(location.X - from.X, location.Y - from.Y)
end

-- ─── Status effects ───────────────────────────────────────────────────────────

-- EStatusAilmentType
local AILMENTS = {
    [1] = "StatusFire",  [2] = "StatusIce",  [3] = "StatusShock", [4] = "StatusPoison",
    [5] = "StatusBleed", [6] = "StatusBind", [9] = "StatusCurse",
}
local activeAilments = {}

local function AilmentTick(player)
    for ailment, eventName in pairs(AILMENTS) do
        local active = Call(player, "GetIsStatusAilmentActive", ailment) == true
        if active ~= (activeAilments[ailment] == true) then
            Debug("%s %s", eventName, active and "begins" or "ends")
        end
        activeAilments[ailment] = active or nil
        if active and Settled() and not Throttled(eventName, 250) then EffectOnce(eventName) end
    end
end

-- ─── Health and damage ────────────────────────────────────────────────────────

local HEALTH_CURRENT = 3    -- EPlayerHealthMode: whichever of god or mortal is active

local function ReadHealth(player)
    local value, max = Call(player, "GetHealth", HEALTH_CURRENT), Call(player, "GetHealthMax", HEALTH_CURRENT)
    if type(value) ~= "number" or type(max) ~= "number" or max <= 0 then return nil end
    return value / max
end

local function PlayDamage(lost, angle)
    lastHit = NowMs()
    if Throttled("Impact", 80) then return end
    Effect("Impact", math.max(0.5, math.min(1.0, 0.5 + lost * 2)), angle)
end

local function OnDamageTaken(Context, Causer)
    local player = Player()
    if player == nil or not Settled() or not IsPlayer(Get(Context)) then return end
    local causer = Get(Causer)
    local angle = VestAngleTo(LocationOf(causer))
    local now = ReadHealth(player)
    local lost = (health and now) and math.max(0, health - now) or 0
    health = now or health
    Debug("Damage %.1f %% by %s", lost * 100, ShortName(causer))
    -- Fire, poison etc. hurt again and again: they have an effect of their own
    if not IsValid(causer) and next(activeAilments) ~= nil then
        lastHit = NowMs()
        return
    end
    PlayDamage(lost, angle)
end

local function HealthTick(player)
    local new = ReadHealth(player)
    if new == nil then return end
    if health == nil then Debug("Health %.0f %%", new * 100) end
    if health ~= nil and Settled() and NowMs() - lastDeath > 3000 then
        if new <= health - MIN_CHANGE and NowMs() - lastHit > 300 and next(activeAilments) == nil then
            Debug("Damage %.1f %%, not reported by the game", (health - new) * 100)
            PlayDamage(health - new)
        elseif new >= health + MIN_CHANGE then
            EffectOnce("Heal")
        end
    end
    health = new
end

local function HeartbeatTick()
    if health ~= nil and health > 0 and health < LOW_HEALTH and Settled() then EffectOnce("HeartBeat") end
end

local function OnDeath(Context)
    if not IsPlayer(Get(Context)) or Throttled("Death", 2000) then return end
    lastDeath = NowMs()
    Effect("Death")
end

-- Thrown back by an enemy; the parameter is where that came from
local function OnPlayerLaunch(Context, Source)
    if not Settled() or Throttled("Knockback", 500) then return end
    Effect("Knockback", 1.0, VestAngleTo(ToVector(Get(Source))))
end

-- ─── Explosions ───────────────────────────────────────────────────────────────
-- A ground rumble that fades with the distance, in any direction.

local function ExplosionAt(location, name)
    if not Settled() then return end
    local intensity = 0.6   -- if the game doesn't tell where it was
    local from = LocationOf(Player())
    if location ~= nil and from ~= nil then
        local dx, dy, dz = location.X - from.X, location.Y - from.Y, location.Z - from.Z
        local distance = math.sqrt(dx * dx + dy * dy + dz * dz)
        Debug("Explosion %s at %.0f units", name, distance)
        if distance > EXPLOSION_RADIUS then return end
        intensity = 1.0 - (1.0 - EXPLOSION_MIN) * distance / EXPLOSION_RADIUS
    else
        Debug("Explosion %s, place unknown", name)
    end
    if Throttled("Explosion", 100) then return end
    Effect("ExplosionNearby", intensity)
end

-- ─── God and mortal ───────────────────────────────────────────────────────────

local function OnModeChanged(new)
    if new == mode then return end
    local old = mode
    mode, modeSince = new, NowMs()
    health = nil        -- god and mortal have separate health
    Debug("Player mode %s -> %s", tostring(old), tostring(new))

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
    if silent then return end
    Effect(target == MODE_GOD and "GodMode" or "MortalMode")
end

local function OnEnterPlayerMode(Context, Mode)
    local new = Get(Mode)
    if IsPlayer(Get(Context)) and type(new) == "number" then OnModeChanged(new) end
end

-- In case the event above doesn't arrive
local function ModeTick(player)
    local new = Call(player, "GetPlayerMode")
    if type(new) == "number" then OnModeChanged(new) end
end

-- Right after a change the game puts the weapons away or back by itself
local function ModeSettled()
    return Settled() and NowMs() - modeSince > MODE_QUIET_MS
end

-- The trigger that is pressed further belongs to the hand that crushes
local function SqueezingSide()
    local player = Player()
    local left  = player and Value(Prop(player, "LeftHand"),  "TriggerAxis") or 0
    local right = player and Value(Prop(player, "RightHand"), "TriggerAxis") or 0
    return left > right and "L" or "R"
end

local function Crush(side, source)
    if not Settled() or Throttled("Crush", 400) then return end
    Debug("Crushed (%s)", source)
    Effect("Crush_" .. (side or SqueezingSide()))
end

local function OnSquished(Context, Squishable, Hand)
    Crush(HandSide(Get(Hand)), "animal")
end

local function OnEnemyCrushed(Context)
    Crush(HandSide(Get(Context)), "enemy")
end

-- An animal turned into a warrior
local function OnConvertComplete()
    if Settled() and not Throttled("Convert", 1000) then Effect("Convert") end
end

local function OnGodHit(Context)
    local side = HandSide(Get(Context))
    if side == nil or not Settled() or Throttled("GodHit" .. side, 300) then return end
    Effect("GodHit_" .. side)
end

-- ─── Holsters ─────────────────────────────────────────────────────────────────

-- EPlayerItemSlot. 5 and 6 are the arms, which only carry armour.
local SLOTS = { [1] = "Hip_L", [2] = "Hip_R", [3] = "Shoulder_L", [4] = "Shoulder_R" }

local function HolsterEffect(prefix, attachment)
    if not IsValid(attachment) then return end
    local slot = SLOTS[Value(attachment, "itemSlot") or 0]
    if slot == nil or not ModeSettled() or Throttled(prefix .. slot, 200) then return end
    -- "Holster" + "Hip_L" = HolsterHip_L
    Effect(prefix .. slot)
end

local function OnHolster(Context, Attachment)
    HolsterEffect("Holster", Get(Attachment))
end

-- A proxy is what stays in the holster while the weapon is in the hand
local function OnUnholster(Context, ItemProxy)
    HolsterEffect("Unholster", Prop(Get(ItemProxy), "ParentItemAttach"))
end

-- ─── Melee ────────────────────────────────────────────────────────────────────

local function OnMeleeHit(Context)
    if not Settled() then return end
    for _, side in ipairs(HeldSides(Get(Context))) do
        if not Throttled("MeleeHit" .. side, HIT_PAUSE_MS) then Effect("MeleeHit_" .. side) end
    end
end

-- Sides of whichever of the two weapons is the player's. Empty if both are: then
-- the player only knocked the own weapons together.
local function ClashSides(one, other)
    local a, b = HeldSides(one), HeldSides(other)
    if #a > 0 and #b > 0 and PathOf(one) ~= PathOf(other) then return {} end
    return #a > 0 and a or b
end

local function OnWeaponClash(Context, Weapon)
    if not Settled() then return end
    for _, side in ipairs(ClashSides(Get(Context), Get(Weapon))) do
        if not Throttled("Block" .. side, HIT_PAUSE_MS) then Effect("Block_" .. side) end
    end
end

local PARRY_PERFECT = 1     -- EWeaponPerfectReflectResult
local function OnPerfectParry(Context, Location, Result, Weapon)
    if not Settled() or Get(Result) ~= PARRY_PERFECT then return end
    for _, side in ipairs(ClashSides(Get(Context), Get(Weapon))) do
        if not Throttled("Parry" .. side, 300) then Effect("Parry_" .. side) end
    end
end

-- Arrows and the like caught with the shield
local function OnShieldProjectile(Context)
    if not Settled() then return end
    for _, side in ipairs(HeldSides(Get(Context))) do
        if not Throttled("Block" .. side, HIT_PAUSE_MS) then Effect("Block_" .. side, 0.8) end
    end
end

-- ─── Throwing, shooting, special attacks ──────────────────────────────────────

-- EThrowState
local THROW_GRAB, THROW_THROWN, THROW_PULL, THROW_RETRACT = 1, 2, 4, 5

-- Several classes of one weapon report the same change: only the first one counts
local function OnThrowState(Context, State)
    local weapon, state = Get(Context), Get(State)
    local path = PathOf(weapon)
    if path == nil or type(state) ~= "number" or throwState[path] == state then return end
    local before = throwState[path]
    throwState[path] = state

    local held = lastHeld[path]
    local side = HandSide(Prop(weapon, "ThrowHand")) or (held and held.side)
    if side == nil then return end      -- thrown by an enemy
    Debug("Throw state of %s: %s -> %d", ShortName(weapon), tostring(before), state)
    if not ModeSettled() then return end
    if state == THROW_THROWN then
        Effect("Throw_" .. side)
    elseif state == THROW_GRAB and (before == THROW_PULL or before == THROW_RETRACT) then
        Effect("Catch_" .. side)
    end
end

local function OnShoot(Context)
    if not Settled() then return end
    for _, side in ipairs(HeldSides(Get(Context))) do
        if not Throttled("Shoot" .. side, 80) then Effect("Shoot_" .. side) end
    end
end

-- The parameter says whether the game rumbles as well: it doesn't when the
-- special attack is only reset
local function OnSpecial(Context, FireHaptic)
    if Get(FireHaptic) ~= true or not Settled() then return end
    local weapon = Get(Context)
    local sides = HeldSides(weapon)
    if #sides == 0 then
        local side = HandSide(Prop(weapon, "ThrowHand"))
        if side ~= nil then sides = { side } end
    end
    if #sides == 0 or Throttled("Special", 300) then return end
    HandEffect("Special", sides)
end

local function OnStomp()
    if Settled() and not Throttled("Stomp", 500) then Effect("Stomp") end
end

-- ─── Companion, map, quests, loot ─────────────────────────────────────────────

local function CompanionTick(player)
    local path = PathOf(Call(player, "GetHeroCompanion")) or ""
    if path == companion then return end
    Debug("Companion: %s", path == "" and "none" or path:match("[^./:]+$"))
    local known = companion ~= nil
    companion = path
    if known and path ~= "" and Settled() and not Throttled("Companion", 1000) then Effect("Companion") end
end

-- Also called when the game loads the last save after a death
local function OnTravel()
    if not Settled() or NowMs() - lastDeath < 15000 or Throttled("Travel", 10000) then return end
    Effect("Travel")
end

local function OnQuestComplete()
    if Settled() and not Throttled("QuestComplete", 2000) then Effect("QuestComplete") end
end

local function OnItemAdded()
    if ModeSettled() and not Throttled("Loot", 250) then Effect("Loot") end
end

-- ─── Game sounds ──────────────────────────────────────────────────────────────
-- Some things can only be recognized by the sound that the game plays.

-- The ground doesn't shake when a barrel is only hit, picked up or lit
local function IsExplosionSound(name)
    return name:find("_Explode$") ~= nil or name:find("_Explosion$") ~= nil or name == "SFX_Bruiser_Explode_Death"
end

local function OnSound(event, location)
    local name = ShortName(event)
    if DEBUG and not name:find("Foot") and not name:find("Movement") and not Throttled("sound " .. name, 1000) then
        Debug("Sound %s", name)
    end
    if name == "SFX_UI_Global_GodMode_SeekBeacon" then
        -- The golden wave of the god
        if Settled() and not Throttled("GodSense", 500) then Effect("GodSense") end
    elseif name:find("^SFX_Animal_Squish") then
        Crush(nil, "animal sound")
    elseif IsExplosionSound(name) then
        ExplosionAt(location(), name)
    end
end

local function OnSound2D(Context, World, Event)
    OnSound(Get(Event), function() return nil end)
end

local function OnSoundAtLocation(Context, World, Event, Transform)
    OnSound(Get(Event), function()
        local ran, translation = pcall(function() return Get(Transform).Translation end)
        return ran and ToVector(translation) or nil
    end)
end

local function OnSoundAttached(Context, Event, Component)
    OnSound(Get(Event), function() return LocationOf(Get(Component)) end)
end

-- ─── Hook list ────────────────────────────────────────────────────────────────
-- Each hook is registered as soon as its class is loaded. Blueprint functions that
-- a subclass replaces have to be hooked there as well, hence the long lists.

local PLAYER = "/Game/Characters/Players/PlayerGodPawn_BP.PlayerGodPawn_BP_C:"
local HAND   = "/Game/Characters/Players/Hands/Hand_BP.Hand_BP_C:"
local FMOD   = "/Script/FMODStudio.FMODBlueprintStatics:"

local HOOKS = {
    { PLAYER .. "OnDamageTaken",          OnDamageTaken },
    { PLAYER .. "OnDeath",                OnDeath },
    { PLAYER .. "OnPlayerLaunch",         OnPlayerLaunch },
    { PLAYER .. "OnEnterPlayerMode",      OnEnterPlayerMode },
    { PLAYER .. "OnAttachItemProxy",      OnHolster },
    { PLAYER .. "OnQuestComplete",        OnQuestComplete },
    { PLAYER .. "OnItemAddedToInventory", OnItemAdded },
    { PLAYER .. "OnHeroStompUnleash",     OnStomp },

    { HAND .. "OnConvertComplete",        OnConvertComplete },
    { HAND .. "ExcecuteGrabEnemyBP",      OnEnemyCrushed },
    { HAND .. "SlapEnemyBP",              OnGodHit },
    { HAND .. "OnGroundSmash",            OnGodHit },
    { "/Script/WrathGame.Critter:OnSquished", OnSquished },

    { "/Game/Game/MainGameMode_BP.MainGameMode_BP_C:OnLoadMapWithFade", OnTravel },

    { FMOD .. "PlayEvent2D",              OnSound2D },
    { FMOD .. "PlayEventAtLocation",      OnSoundAtLocation },
    { FMOD .. "PlayEventAttached",        OnSoundAttached },
}

-- "Folder/Name" -> full path of the weapon's blueprint class
local function WeaponHooks(functionName, callback, weapons)
    for _, weapon in ipairs(weapons) do
        local name = weapon:match("[^/]+$")
        HOOKS[#HOOKS + 1] = {
            "/Game/Characters/Equipment/Weapons/" .. weapon .. "." .. name .. "_C:" .. functionName, callback
        }
    end
end

local SUMMONER = "Gothi/Gothi_SpellBomb/GothiSummoner_Base_BP"
local MECHFIST = "LittleGiant/LittleGiant_MechanicalArm/LittleGiant_MechFist_BP"
local DAGGER   = "SeaKing/SeaKing_Dagger/SeaKing_Weapon_Dagger_BP"
local AXE      = "Shieldmaiden/Maiden_Axe/Maiden_Axe_BP"
local SWORDS   = "Smuggler/Smuggler_Sword/"

WeaponHooks("OnGrabbedFromItemProxy", OnUnholster, {
    "Bow2_Base_BP", "MortalBowBase_BP", "MortalCrossBowBase_BP", "MortalShieldBase_BP", "MortalStaffBase_BP",
    "MortalThrowableWeaponBase_BP", "MortalTransformableSwordBase_BP", "MortalWeapon_Base_BP", SUMMONER,
})
for _, functionName in ipairs({ "OnCapsuleUnitHit", "OnCapsuleArmorHit" }) do
    WeaponHooks(functionName, OnMeleeHit, {
        "Bow2_Base_BP", "MortalBowBase_BP", "MortalCrossBowBase_BP", "MortalStaffBase_BP",
        "MortalThrowableSword_Base_BP", "MortalThrowableWeaponBase_BP", "MortalTransformableSwordBase_BP",
        "MortalWeapon_Base_BP", SUMMONER,
    })
end
WeaponHooks("OnCapsuleUnitHit", OnMeleeHit, {
    SWORDS .. "Smuggler_Sword_Single_Base_BP", "TorchA/TorchA_Weapon_BP",
})
WeaponHooks("OnPlayerHitEnemyMesh", OnMeleeHit, { "MortalHeroFist_Base_BP", MECHFIST })
WeaponHooks("OnCapsuleWeaponHit", OnWeaponClash, {
    "Bow2_Base_BP", "MortalBowBase_BP", "MortalCrossBowBase_BP", "MortalHeroFist_Base_BP", "MortalShieldBase_BP",
    "MortalStaffBase_BP", "MortalThrowableSword_Base_BP", "MortalThrowableWeaponBase_BP",
    "MortalTransformableSwordBase_BP", "MortalWeapon_Base_BP", SUMMONER, MECHFIST,
    "HelMelee/Hel_Sword/HelMelee_Weapon_Sword_BP", "RavenMelee/RavenMelee_Weapon_Sword_BP",
    "ThorMelee/Thor_Sword/ThorMelee_Weapon_Sword_BP", "TyrMelee/Tyr_BattleAxe/TyrMelee_Weapon_BattleAxe_BP",
    "TyrMelee/Tyr_Sword/TyrMelee_Weapon_Sword_BP",
})
WeaponHooks("OnPerfectReflectOtherWeapon", OnPerfectParry, {
    "Bow2_Base_BP", "MortalBowBase_BP", "MortalCrossBowBase_BP", "MortalShieldBase_BP", "MortalStaffBase_BP",
    "MortalThrowableWeaponBase_BP", "MortalTransformableSwordBase_BP", "MortalWeapon_Base_BP", SUMMONER,
})
WeaponHooks("OnProjectileAttach", OnShieldProjectile, { "MortalShieldBase_BP" })
WeaponHooks("OnProjectileSwat",   OnShieldProjectile, { "MortalShieldBase_BP" })
WeaponHooks("OnThrowStateChanged", OnThrowState, {
    "MortalAxeBase_BP", "MortalDaggerBase_BP", "MortalSpearBase_BP", "MortalThrowableSword_Base_BP",
    "MortalThrowableWeaponBase_BP", "MortalTransformableSwordBase_BP",
    AXE, DAGGER, MECHFIST, SUMMONER, "Gothi/Gothi_SpellBomb/Gothi_SpellBomb_BP",
    SWORDS .. "Smuggler_Sword_BP", SWORDS .. "Smuggler_Sword_Single_BP", SWORDS .. "Smuggler_Sword_Single_Base_BP",
    "HelMelee/Hel_Bomb/HelMelee_Weapon_Bomb_BP", "HelMelee/Hel_Dagger/HelMelee_Weapon_Dagger_BP",
    "HelMelee/Hel_Dagger/HelMelee_Weapon_Dagger_Explosive_BP",
    "ThorMelee/Thor_Hammer/ThorMelee_Weapon_ThrowingHammer_BP",
    "ThorMelee/Thor_Hammer/ThorMelee_Weapon_ThrowingHammer_Explosive_BP",
    "TyrMelee/Tyr_Axe/TyrMelee_Weapon_Axe_Explosive_BP",
})
WeaponHooks("OnFireProjectile", OnShoot, {
    "Bow2_Base_BP", "MortalBowBase_BP", "MortalCrossBowBase_BP", "MortalStaffBase_BP",
})
WeaponHooks("UpdateAxeAbilityMode",    OnSpecial, { AXE })
WeaponHooks("UpdateWeaponAbilityMode", OnSpecial, { SWORDS .. "Smuggler_Sword_Single_BP" })
WeaponHooks("UpdateFistAbilityMode",   OnSpecial, { MECHFIST })

-- Functions that might be useful, but nobody knows yet when the game calls them.
-- They are only logged, and only with DEBUG = true.
local WATCH = {
    "/Script/WrathGame.Weapon:OnCapsuleWeaponParry",
    "/Script/WrathGame.Weapon:OnCapsuleWeaponBlock",
    "/Script/WrathGame.Weapon:OnPerfectReflectProjectile",
    "/Script/WrathGame.PlayerGodPawn:PlayHapticEffectHaptic",
    "/Script/WrathGame.PlayerGodPawn:OnCompanionCommand",
    "/Script/WrathGame.Interactable:PlayHapticEffectOnHand",
    "/Script/WrathGame.Interactable:PlayHapticEffectOnGrabHand",
    "/Script/WrathGame.ThrowableWeapon:PlayHapticEffectOnGrabHand",
    "/Game/Characters/Equipment/Weapons/" .. AXE .. ".Maiden_Axe_BP_C:ApplySwingBlast",
    "/Game/Characters/Equipment/Weapons/" .. AXE .. ".Maiden_Axe_BP_C:ApplyLandBlast",
    "/Game/Characters/Equipment/Weapons/" .. AXE .. ".Maiden_Axe_BP_C:OnSwingBuffActive",
    "/Game/Characters/Equipment/Weapons/" .. AXE .. ".Maiden_Axe_BP_C:OnWeaponAction",
    "/Game/UI/UnitCommands/UI_CompanionSelectorMenu_BP.UI_CompanionSelectorMenu_BP_C:OnSelectionConfirmed",
    "/Game/Characters/Units/UnitBase_BP.UnitBase_BP_C:OnCompanionQuickswapSpawned",
}
if DEBUG then
    for _, path in ipairs(WATCH) do
        local name = path:match(":(.+)$")
        HOOKS[#HOOKS + 1] = { path, function(Context, First)
            if Throttled("watch " .. name, 200) then return end
            local first = Get(First)
            Debug("Watch %s on %s (%s)", name, ShortName(Get(Context)),
                IsValid(first) and ShortName(first) or tostring(first))
        end }
    end
end

-- ─── Deferred hook registration ───────────────────────────────────────────────
-- Nothing is hooked at startup. A poll loop waits until the player exists, then
-- registers every hook whose class is loaded. Classes that load later are picked
-- up on a later pass.
-- Every hook is registered only once: UE4SS finds blueprint hooks by the
-- function's full name, so they keep working when a level change reloads the
-- class. Registering them again would call every callback twice.

local registered = {}   -- path -> true
local failed     = {}   -- path -> class address at the time registration failed

local function ObjectAddress(obj)
    local ran, addr = pcall(function() return obj:GetAddress() end)
    if ran and addr ~= nil then return addr end
    return 1   -- unknown: treat the class as unchanged
end

-- Errors in a callback are logged once. Never returns a value, because UE4SS
-- would use it as the return value of the hooked function.
local function Safe(path, callback)
    return function(...)
        local ran, err = pcall(callback, ...)
        if not ran then LogOnce("Error in hook " .. path .. ": " .. tostring(err)) end
    end
end

local function RegisterAvailableHooks()
    local added = 0
    for _, entry in ipairs(HOOKS) do
        local path, callback = entry[1], entry[2]
        if not registered[path] then
            local cls = StaticFindObject(path:match("^(.-):"))
            if IsValid(cls) then
                local addr = ObjectAddress(cls)
                if failed[path] ~= addr then
                    local ran, err = pcall(RegisterHook, path, Safe(path, callback))
                    if ran then
                        registered[path] = true
                        failed[path] = nil
                        added = added + 1
                        Debug("Hooked %s", path)
                    else
                        failed[path] = addr
                        Log("Hook failed: " .. path .. " (" .. tostring(err) .. ")")
                    end
                end
            end
        end
    end
    if added > 0 then
        local total = 0
        for _ in pairs(registered) do total = total + 1 end
        Log("Registered " .. added .. " new hooks (" .. total .. "/" .. #HOOKS .. " active).")
    end
end

local function UpdatePlayer()
    if Player() ~= nil then return true end

    local path = PathOf(FindFirstOf("PlayerGodPawn_BP_C"))
    if path ~= nil and path:find("Default__", 1, true) then path = nil end
    if path == playerPath then return path ~= nil end

    playerPath, playerSince = path, NowMs()
    mode, announced, health, companion = nil, nil, nil, nil
    lastHeld, throwState, activeAilments = {}, {}, {}
    if path == nil then
        Debug("Player gone, waiting for the next one.")
        return false
    end
    Debug("Player found: %s", path)
    return true
end

-- ─── Loops ────────────────────────────────────────────────────────────────────

local function PollTick()
    if UpdatePlayer() then RegisterAvailableHooks() end
end

-- Runs ticks that need the player. A failing tick doesn't stop the others.
local function PlayerTicks(ticks)
    return function()
        local player = Player()
        if player == nil then return end
        for _, entry in ipairs(ticks) do
            local ran, err = pcall(entry[2], player)
            if not ran then LogOnce(entry[1] .. " failed: " .. tostring(err)) end
        end
    end
end

local function Loop(name, intervalMs, tick)
    LoopAsync(intervalMs, function()
        ExecuteInGameThread(function()
            local ran, err = pcall(tick)
            if not ran then LogOnce(name .. " failed: " .. tostring(err)) end
        end)
        return false
    end)
end

Loop("Poll",      POLL_INTERVAL_MS, PollTick)
Loop("Hands",     HAND_MS,          PlayerTicks({ { "Hands", HandTick } }))
Loop("Status",    STATUS_MS,        PlayerTicks({
    { "Mode",      ModeTick },
    { "Ailments",  AilmentTick },
    { "Health",    HealthTick },
    { "Companion", CompanionTick },
}))
Loop("Heartbeat", HEARTBEAT_MS,     PlayerTicks({ { "Heartbeat", HeartbeatTick } }))

Log("Version " .. MOD_VERSION .. " loaded" .. (DEBUG and " (debug logging on)" or "") .. ", waiting for the player...")