-- +1 Bow Forge (place 85664262792712) -- Auto Farm keeper + Auto Rebirth + Auto rewards + Auto equip best.
-- MacLib window, RightShift toggles it, settings persist (BowForge/cfg_<userId>.json). Local only, not in RobloxScripts yet.
-- Auto Reconnect re-runs this script after a rejoin from the executor workspace copy BowForge/bow_forge.lua
--   (AppData/Local/Real/workspace/BowForge) -- re-sync that copy after every edit.
--
-- How the game works (verified 2026-12-10):
--   Every client action is ReplicatedStorage.Remotes.Cmd:FireServer(name, ...)  (Shared.Net.Cmd).
--   Client state: PlayerScripts.Client.State -> .profile (coins, level, rebirths, canRebirth, kept = bows,
--     armour = cloaks/quivers, bow = equipped bow, cloak / quiver = equipped armour uid) and .live (daily stuff).
--   Auto Farm is the game's own (Client.AutoFarm: on/start/stop), free for group members (attr GroupMember),
--     works "in a fight or from the lobby", sends Cmd("FarmState", bool). The game fires Cmd("Fire") itself.
--   Rebirth   Cmd("Rebirth")                    when profile.canRebirth
--   Bows      Cmd("EquipBow", uid)              profile.kept[i] = {uid, power, name, ...}
--   Armour    Cmd("EquipArmour", uid)           profile.armour[i] = {uid, slot = Cloak|Quiver, defence, dmg}
--   Rewards   CheckIn (live.checkin.ready) · DailyClaim (live.daily28.free) · ClaimGoal(id) (live.goals.shown[i].ready)
--             ClaimQuest(i) / ClaimQuestBonus (live.quests, live.bonusClaimed)
--             ClaimGift(i) (live.gifts[i].minutes <= live.online / 60) · ClaimMilestone (live.indexClaimable > 0)
--   Season    State.season: SeasonClaim() = the pass's "Claim all" (tier k claimable when k <= season.tier and k not in
--             season.free / season.prem (prem only with season.premium)) · SeasonChest (season.chestsReady > 0)
--             SeasonQuest(i) (season.quests.list[i] progress >= target, not claimed) · SeasonSpin (season.spins.held > 0)
--   Upgrade(key)  profile.upgrades[key] = {cost, level, max}, paid in profile.coins
--   SellUpTo(rarity)  sells stored loot (profile.storage) up to and including that Craft.Rarity
--   UsePotion(kind)   profile.potions[kind] count, active while profile.boosts[kind].untilTime > server time
--   Pets      State.pets: PetHatch(eggId, 1) (pets.eggs[id] = {price, currency coins|tokens, open, worldOk}),
--             PetEquipBest, PetMergeAll (pets.mergesReady > 0). All of these work from anywhere.
--   Admin Abuse  Shared.Events.aaAt(now) phases · BoostVote(kind) · AscentUi.startAdmin() (Admin Spire) ·
--             StormUi.enter() (World/Admin Boss arena) · SpireGiveUp when downed (Revive is never pressed).
--             AARsvp needs a real Roblox event RSVP (SocialService prompt), so it is left to the player.

getgenv().__BOWF = (getgenv().__BOWF or 0) + 1
local G = getgenv().__BOWF
pcall(function() if getgenv().__BOWFW then getgenv().__BOWFW:Unload() end end)
local function alive() return getgenv().__BOWF == G end

local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local HS = game:GetService("HttpService")
local plr = Players.LocalPlayer
local Client = plr:WaitForChild("PlayerScripts"):WaitForChild("Client")
local Cmd = RS:WaitForChild("Remotes"):WaitForChild("Cmd")
local State = require(Client:WaitForChild("State"))
local AF = require(Client:WaitForChild("AutoFarm"))
local function opt(f) local ok, m = pcall(f) return ok and m or nil end
local Events = opt(function() return require(RS.Shared.Events) end)
local AAmod = opt(function() return require(RS.Shared.AdminAbuse) end)
local AscentUi = opt(function() return require(Client.AscentUi) end)
local StormUi = opt(function() return require(Client.StormUi) end)
local HudMod = opt(function() return require(Client.Hud) end)
local AdminPortal = opt(function() return require(Client.AdminPortal) end)
local Combat = opt(function() return require(Client.Combat) end)
local Economy = opt(function() return require(RS.Shared.Economy) end)
local Dungeon = opt(function() return require(RS.Shared.Dungeon) end)
local CampWorld = opt(function() return require(Client.CampWorld) end)

-- ------------------------------------------------------------------ settings
local SF = ("BowForge/cfg_%d.json"):format(plr.UserId)
local DEFAULTS = {
	v = 2,
	farm = true, rebirth = true, equip = true, claim = true,
	train = false,   -- stand on the best open range (beats Auto Farm; Admin Abuse beats both)
	hover = true, hoverAlt = 25,   -- while Auto Farm fights a stage: float this high over the pack
	autoSkill = true,              -- cast every ready skill when something is in reach
	autoBank = true,               -- bag full while farming → Back to the lobby to bank, Auto Farm returns
	instantLoot = true,            -- ask for every bag drop as soon as it lands
	lootMin = "",                  -- Instant Loot: skip drops below this rarity ("" = take every rarity)
	lootMuts = {},                 -- ...but always take these mutations (gilded/frozen/molten/void/admin)
	lootChase = true,              -- fly over a wanted drop the server didn't hand over from afar (pickup 9 studs)
	farmMuts = {},                 -- Auto Farm only while one of these mutation weathers is up ({} = always)
	farmPush = false,              -- farm stage = the stage after the furthest reached in this world
	autoClick = true,              -- keep the game's own Auto Click (HUD "ON/OFF", group perk) switched on
	hoverTower = true,             -- also float over the pack inside towers (Spire / Pagoda / Tide) and Raids
	wxPot = false,                 -- drink picked potions while a picked farm weather is up, pause them when it ends
	wxPots = {},                   -- gain (Damage) / luck / mutation
	raid = false,                  -- Auto Raid: start a Raid whenever free, press Back on the results, again
	raidMode = "climb", raidLevel = 1,   -- climb / best / top / custom (raidLevel)
	raidWhen = "always",           -- "always" or "idle" (only while the picked farm weather isn't up)
	claimOff = {},   -- reward keys switched off in Settings (new kinds default on)
	antiAfk = true, autoRejoin = true,
	-- everything that spends or sells starts OFF: the user turns these on themselves
	upgrade = false,              -- buy every Upgrades row (BagSize, TrainBoost, LuckBoost, WalkSpeed) when coins allow
	sell = false, sellUpTo = "Common",  -- Grub's "Sell below": sells stored loot up to and including this rarity
	potion = false, potions = {"gain", "luck"},
	-- Auto Open Egg (own tab); everything here spends or merges, so it all starts OFF
	eggOn = false, eggPick = {},   -- egg ids to open
	eggOrder = "best",             -- best (strongest affordable first) / cheap / turn (one each, round and round)
	eggCount = 3,                  -- 3 only counts with the game's Hatch 3 pass, otherwise 1 at a time
	eggOwned = true,               -- open eggs already held first (free)
	eggKeepCoins = "", eggKeepTokens = "",   -- never spend below this ("100T", "500")
	eggLimit = 0, eggDone = 0,     -- stop after N eggs (0 = no limit); eggDone counts since it was switched on
	eggStopRank = "", eggStopShiny = false, eggStopPets = {},   -- switch itself off when one of these hatches
	eggDel = "", eggMarks = {},    -- auto-delete hatches up to this rarity (the game's own marks); eggMarks = marks we set
	eggQuiet = true,               -- skip the full-screen hatch animation for eggs opened here
	eggWhen = "free",              -- "free" = not inside a tower / boss arena / Raid, "always"
	petBest = false, petMerge = false,
	-- Admin Abuse tab: master switch + one switch per part
	admin = true,
	aaSpire = true,                         -- climb the Admin Spire while its portal is open
	aaVote = true, vote1 = "luck", vote2 = "train",
	aaBoss = true,                          -- walk into the Admin Boss arena
	worldBoss = false,                      -- Auto World Boss: go in every opening (every 30 min)
	wbPick = true,                          -- turn a reward card after any boss (free)
	wbBack = true,                          -- World Boss over -> back to Auto Train/Farm
	wbDodge = true,                         -- in a boss arena: keep out of every telegraph, get into whiteout shelters
	wbHover = true,                         -- ...and float (hoverAlt) over the ring around the boss while dodging
	aaFarm = true,                          -- keep the game's Auto Farm on for the whole run (ADMIN weather loot)
	aaGiveUp = true, aaGiveUpSec = 12,      -- downed in the Spire: give up after N s (Revive is never pressed)
	aaBack = true,                          -- after the Spire / boss results, go back and keep farming
	aaPotions = {},                         -- potions to drink during the run (player picks; none by default)
	aaPotWhen = "weather",                  -- "weather" = only in ADMIN weather, "all" = the whole run
}
local SELL_RARITIES = {"Common", "Uncommon", "Rare", "Epic", "Legendary", "Mythic"}
-- one "Auto รับรางวัล" switch covers all of these; Settings picks which
local REWARDS = {
	{key = "checkin", label = "Check-in รายวัน"},
	{key = "daily", label = "ปฏิทิน 28 วัน"},
	{key = "goals", label = "Goals"},
	{key = "quests", label = "Quests + โบนัส"},
	{key = "gifts", label = "ของขวัญออนไลน์"},
	{key = "index", label = "Index milestone"},
	{key = "season", label = "Season Pass (Tier + Chest)"},
	{key = "squests", label = "Season quests"},
	{key = "spin", label = "หมุนวงล้อ Season ฟรี"},
}
local e = {}
pcall(function() if isfile and isfile(SF) then local t = HS:JSONDecode(readfile(SF)); if type(t) == "table" then e = t end end end)
if e.v ~= 2 then e = {} end   -- v1 had one switch per item
for k, v in pairs(DEFAULTS) do if e[k] == nil then e[k] = v end end
if type(e.claimOff) ~= "table" then e.claimOff = {} end
for _, k in ipairs({"eggPick", "eggStopPets", "eggMarks"}) do if type(e[k]) ~= "table" then e[k] = {} end end
if e.pets ~= nil then   -- the old single "pets" switch became the Auto Open Egg tab
	if e.pets == true then
		e.eggOn, e.petBest, e.petMerge = true, true, true
		if #e.eggPick == 0 then e.eggPick = {type(e.egg) == "string" and e.egg or "Frostfall"} end
	end
	e.pets, e.egg = nil, nil
end
if type(e.potions) ~= "table" then e.potions = {"gain", "luck"} end
if type(e.aaPotions) ~= "table" then e.aaPotions = {} end
local function want(key) return e.claim and not table.find(e.claimOff, key) end
local function sv()
	pcall(function()
		if makefolder and not isfolder("BowForge") then makefolder("BowForge") end
		writefile(SF, HS:JSONEncode(e))
	end)
end

-- ------------------------------------------------------------------ log / throttle
local logs = {}
local stats = {rebirths = 0, claims = 0, equips = 0, farmStarts = 0}
local function log(msg)
	table.insert(logs, 1, os.date("%H:%M:%S ") .. msg)
	if #logs > 10 then logs[#logs] = nil end
end
local last = {}
local function ready(key, gap)
	local t = os.clock()
	if last[key] and t - last[key] < gap then return false end
	last[key] = t
	return true
end
local function send(...)
	local ok, err = pcall(Cmd.FireServer, Cmd, ...)
	if not ok then log("ส่งไม่ได้: " .. tostring(err)) end
	return ok
end

local aaLive   -- set below: true while an Admin Abuse run is live
local aaAt     -- set below: the live run's phase table (Events.aaAt) or nil

-- in a Spire climb or the World Boss arena: Auto Farm must not pull us out
local function climbing()
	local c = false
	pcall(function() c = AscentUi.isClimbing() or AscentUi.isAdmin() or AscentUi.resultsUp() end)
	return c
end
local function inArena()
	local a = false
	pcall(function() a = StormUi.inArena() end)
	return a
end
-- right after asking to enter the Spire / arena the game takes a few seconds (party gather, travel) before
-- isClimbing / inArena turn true: hold Auto Train / Auto Farm off for that window so they can't pull us back
local holdUntil = 0
local function hold(sec) holdUntil = math.max(holdUntil, os.clock() + sec) end
-- a trip (World Boss gate, Rebirth at camp) owns the archer: the farm keeper must not start Auto Farm/Train
-- again meanwhile (it used to, every 10 s, and the game's Auto Farm walked us straight back to the stage)
local farmPauseUntil = 0
local function pauseFarm(sec) farmPauseUntil = math.max(farmPauseUntil, os.clock() + sec) end
local function releaseFarm() farmPauseUntil = 0 end
local function stopFarm() pcall(function() if AF.on() then AF.stop() end end) end
-- mutation weather (Shared.Weather.weatherAt(now) → {kind, tier, name, endsAt}): golden→gilded, blizzard→frozen,
-- meteor→molten, redmoon→void (7 min each, every hour on a fixed rotation), admin→admin; rain = Loot Surge, no tier
local WeatherS = opt(function() return require(RS.Shared.Weather) end)
local MUT_TIERS = {
	{tier = "gilded", label = "Gilded (Golden Hour)"},
	{tier = "frozen", label = "Frozen (Blizzard)"},
	{tier = "molten", label = "Molten (Meteor Shower)"},
	{tier = "void", label = "Void (Red Moon)"},
	{tier = "admin", label = "Admin (ADMIN Weather)"},
}
-- the farm trigger also takes Loot Surge (kind "rain": x2 Surge Chests, no loot tier) under the key "surge"
local FARM_WEATHERS = {}
for _, x in ipairs(MUT_TIERS) do FARM_WEATHERS[#FARM_WEATHERS + 1] = x end
FARM_WEATHERS[#FARM_WEATHERS + 1] = {tier = "surge", label = "Loot Surge (Surge Chest x2)"}
local function weatherKey(kind, tier) return tier or (kind == "rain" and "surge") or nil end
local function weatherNow()
	if not WeatherS then return nil end
	local ok, w = pcall(function() return WeatherS.weatherAt(WeatherS.now()) end)
	return ok and type(w) == "table" and w or nil
end
local function listSet(list)
	local set = {}
	for _, v in ipairs(type(list) == "table" and list or {}) do set[v] = true end
	return set
end
-- nil = no mutation filter; true/false = the picked mutation weather is up right now
local function farmMutOk()
	local set = listSet(e.farmMuts)
	if next(set) == nil then return nil end
	local w = weatherNow()
	local key = w and weatherKey(w.kind, w.tier)
	return key ~= nil and set[key] == true
end
-- the next picked mutation weather on the fixed rotation (called weathers aren't known ahead)
local function nextFarmMut()
	local set = listSet(e.farmMuts)
	if not WeatherS or next(set) == nil then return nil end
	local ok, res = pcall(function()
		local T = WeatherS.Tuning
		local now = WeatherS.now()
		local slot = WeatherS.slotAt(now)
		for i = 1, 24 do
			local kind = WeatherS.kindOf(slot + i)
			local def = WeatherS.Kinds[kind]
			local key = def and weatherKey(kind, def.tier)
			if key and set[key] then return {name = def.name, inSec = T.at + (slot + i) * T.every - now} end
		end
	end)
	return ok and res or nil
end
-- set by the busy watchdog when the game's Spire/arena flags are stuck on after the phase is over
local staleFlags = false
-- a Raid run: the game's Auto Farm reports "arena" there (not a Spire climb, not the World Boss arena)
-- raidRun.active: between a Raid "start" event and its "end" (the loading screen isn't "arena" yet); every Raid
-- event refreshes raidRun.at, so a start that never turned into a run lets go after 40 s instead of holding
-- Auto Farm / Train back
local raidRun = {active = false, at = 0}
local function inRaid()
	if raidRun.active and os.clock() - raidRun.at < 40 then return true end
	local w
	pcall(function() w = AF.where() end)
	return w == "arena" and not climbing() and not inArena()
end
local function busy() return os.clock() < holdUntil or (not staleFlags and (climbing() or inArena() or inRaid())) end

-- ------------------------------------------------------------------ Auto Train
-- Standing on a range's Stand part makes the game's own combat loop train there (Combat: train(range),
-- Cmd "Train" at the bow's normal fire interval). So Auto Train only gets the archer onto the best open
-- range: Economy.Ranges[id] = {mult, rebirths, pass?, w3?}, open per CampWorld.rangeOpen(def).
-- Every world has its own camp with its own ranges (verified 2026-12-11):
--   W1 Map.Camp.Stations.Ranges (Hay..Galaxy) · W2 Map.SpiritCamp.Stations.Ranges (Galaxy..Thunder/Moon, Lantern x100)
--   W3 Map.TideCamp.Stations.Ranges (Reef/Wreck/Abyss/Atlantis ...). The world we're in is profile.world2At.
-- Only the camp of the world we're in counts -- the old code read W1's camp only and dragged a W2 archer
-- back to W1. The map streams, so a range far away may have no Stand yet: walk to its pivot and it loads.
-- Out of a stage: stop the game's Auto Farm first, then Combat.warp(0) on a later tick (same-tick races it).
local CAMP_OF = {"Camp", "SpiritCamp", "TideCamp"}
local train = {range = nil, world = nil, note = nil}
local function hereWorld() return tonumber((State.profile or {}).world2At) or 1 end
local function campRanges(w)
	return opt(function() return workspace.Map[CAMP_OF[w] or "Camp"].Stations.Ranges end)
end
local function rangeSpot(node)
	local stand = node:FindFirstChild("Stand")
	if stand and stand:IsA("BasePart") then return stand, stand.Position end
	if node:IsA("Model") then return nil, node.WorldPivot.Position end
	return nil, nil
end
local function bestRange()
	if not (Economy and CampWorld) then return nil end
	local w = hereWorld()
	local folder = campRanges(w)
	if not folder then return nil end
	local best
	for _, node in ipairs(folder:GetChildren()) do
		local def = Economy.Ranges and Economy.Ranges[node.Name]
		if def then
			local ok, open = pcall(CampWorld.rangeOpen, def)
			if ok and open == true and (not best or (def.mult or 0) > (best.def.mult or 0)) then
				local stand, pos = rangeSpot(node)
				if pos then best = {id = node.Name, def = def, stand = stand, pos = pos, node = node, world = w} end
			end
		end
	end
	return best
end

local function trainTick()
	local on = false
	pcall(function() on = AF.on() end)
	if on then
		pcall(AF.stop)
		hold(2)   -- let the game's farm loop let go before anything moves the archer
		return
	end
	local where = "other"
	pcall(function() where = AF.where() end)
	if where == "stages" then
		if Combat and ready("trainWarp", 8) then
			pcall(Combat.warp, 0)
			hold(3)
			log("Auto Train: ออกจากด่าน กลับแคมป์โลก " .. hereWorld())
		end
		return
	end
	if where ~= "camp" then return end
	local r = bestRange()
	if not r then
		if ready("trainNone", 60) then log(("Auto Train: แคมป์โลก %d ไม่มีสนามที่เปิด"):format(hereWorld())) end
		return
	end
	local char = plr.Character
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	local hrp = char and char:FindFirstChild("HumanoidRootPart")
	if not (hum and hrp) or hum.Health <= 0 then return end
	if train.range ~= r.id or train.world ~= r.world then
		train.range, train.world = r.id, r.world
		log(("Auto Train: %s (x%s) · โลก %d"):format(tostring(r.def.name or r.id), tostring(r.def.mult), r.world))
	end
	local flat = (hrp.Position - r.pos) * Vector3.new(1, 0, 1)
	if flat.Magnitude <= 2.5 or not ready("trainTp", 2) then return end
	-- teleport is fine here (player OK'd it 2026-12-10): stand on the Stand part, facing the way it faces
	hrp.AssemblyLinearVelocity = Vector3.zero
	if r.stand then
		local look = r.stand.CFrame.LookVector * Vector3.new(1, 0, 1)
		local at = r.pos + Vector3.new(0, r.stand.Size.Y / 2 + 3, 0)
		hrp.CFrame = look.Magnitude > 0.1 and CFrame.lookAt(at, at + look) or CFrame.new(at)
	else
		hrp.CFrame = CFrame.new(r.pos + Vector3.new(0, 4, 0))   -- Stand not streamed in yet: go there, next tick snaps on
		pcall(function() plr:RequestStreamAroundAsync(r.pos) end)
	end
end

-- what the archer should be doing right now: "train", "farm" or nil (leave it alone)
local function pickMode()
	local at = e.admin and aaAt and aaAt() or nil
	if at then
		local adminWeather = type(at.weather) == "table" and at.weather.kind == "admin"
		local trainBoost = type(at.boost) == "table" and at.boost.kind == "train"
		if e.train and trainBoost and not adminWeather then return "train" end   -- x10 Training: be on the range
		if e.aaFarm or e.farm then return "farm" end                             -- ADMIN weather loot / boosts
		if e.train then return "train" end
		return nil
	end
	if e.farm then
		local mutOk = farmMutOk()
		if mutOk == true then return "farm" end          -- picked mutation is up: farm it
		if mutOk == false then return e.train and "train" or nil end
	end
	if e.train then return "train" end
	if e.farm then return "farm" end
	return nil
end

-- ------------------------------------------------------------------ Auto Farm keeper
local farmForAA = false   -- Auto Farm was switched on only for the Admin Abuse run
local function farmTick()
	if busy() or os.clock() < farmPauseUntil then return end
	local mode = pickMode()
	if mode == "train" then trainTick() return end
	train.range, train.world = nil, nil
	local forAA = mode == "farm" and not e.farm
	local on = false
	pcall(function() on = AF.on() end)
	if mode ~= "farm" and e.farm and farmMutOk() == false and on then
		pcall(AF.stop, "leave")
		if ready("mutStop", 20) then
			log("สภาพอากาศที่เลือกหมดแล้ว → หยุดฟาม" .. (e.train and " ไป Auto Train" or " กลับแคมป์"))
			task.delay(0.5, function()
				local where = "other"
				pcall(function() where = AF.where() end)
				if alive() and where == "stages" and Combat then pcall(Combat.warp, 0) end
			end)
		end
		return
	end
	if mode ~= "farm" then
		-- run is over: hand Auto Farm back the way the player had it
		if farmForAA then
			farmForAA = false
			if on then pcall(AF.stop) end
			log("Admin Abuse จบ → ปิด Auto Farm คืน")
		end
		return
	end
	if forAA and on then farmForAA = true end
	if on or not ready("farm", 4) then return end
	if plr:GetAttribute("GroupMember") ~= true then
		if ready("farmNote", 60) then log("Auto Farm ของเกมต้องอยู่ในกลุ่มก่อน") end
		return
	end
	local ok, res = pcall(AF.start)
	if ok and res ~= false then
		stats.farmStarts += 1
		log("เปิด Auto Farm ของเกมให้แล้ว")
	end
end

-- ------------------------------------------------------------------ Sky Hover + Auto Skill
-- Combat keeps its live fight in a private table (modeId, stages, section, fighting, stats.range,
-- stats.abilities); Combat.fighting closes over it, so read it from there. Mobs.all() holds the
-- client's mobs {x, z, floorY, predHp, def = {radius, height}}; the game aims and picks targets by
-- flat (x, z) distance only (Mobs.targets), so hovering straight above the pack still shoots normally
-- while melee mobs can't reach. Hover only while a stage still has live mobs: once it's cleared we let
-- go so the game's Auto Farm walks over the loot and through the next gate itself.
local Mobs = opt(function() return require(Client.Mobs) end)
local RunService = game:GetService("RunService")
local runIdx
local function fightRun()
	if not Combat or type(Combat.fighting) ~= "function" then return nil end
	if runIdx then
		local t = debug.getupvalue(Combat.fighting, runIdx)
		if t == nil or (type(t) == "table" and rawget(t, "modeId") ~= nil) then return t end
		runIdx = nil
	end
	for i, uv in ipairs(debug.getupvalues(Combat.fighting)) do
		if type(uv) == "table" and rawget(uv, "modeId") ~= nil then runIdx = i return uv end
	end
	return nil
end
local function liveMobs()
	local list = {}
	if not Mobs then return list end
	for _, m in pairs(Mobs.all()) do
		if type(m) == "table" and (m.predHp or 0) > 0 and m.x and m.z and not (Mobs.rising and Mobs.rising(m)) then
			list[#list + 1] = m
		end
	end
	return list
end

local hover = {at = nil, pickAt = 0}
-- standing height on the current stage: Combat's stage table carries the floor (stages[i].y, 606.05 in W2) and the
-- archer's root stands ~3.5 above it. The old "remember where we last stood" could keep a camp/arena height and
-- park us 600 studs over the stage (still shooting, but no drop in pickup range).
local function stageFloor(run, x, z)
	local stages = run and type(run.stages) == "table" and run.stages
	if not stages then return nil end
	local st = stages[run.section or 0]
	if type(st) ~= "table" or not st.y then
		local best, bd
		for _, s2 in pairs(stages) do
			if type(s2) == "table" and s2.y and s2.gz then
				local d = (s2.gx and (s2.gx - x) ^ 2 or 0) + (s2.gz - z) ^ 2
				if not bd or d < bd then best, bd = s2, d end
			end
		end
		st = best
	end
	return st and tonumber(st.y) and st.y + 3.5 or nil
end
-- the spot over the pack: centre of the live mobs within 30 studs of the one nearest to us
local function hoverSpot(hrp, mobs, floorY)
	local p = hrp.Position
	local near, nd
	for _, m in ipairs(mobs) do
		local d = (m.x - p.X) ^ 2 + (m.z - p.Z) ^ 2
		if not nd or d < nd then near, nd = m, d end
	end
	if not near then return nil end
	local sx, sz, n = 0, 0, 0
	for _, m in ipairs(mobs) do
		if (m.x - near.x) ^ 2 + (m.z - near.z) ^ 2 <= 900 then
			sx += m.x; sz += m.z; n += 1
		end
	end
	-- mob floorY is in the mob sim's own frame (606 where the archer stands at 631), so measure height
	-- from where the archer last stood on the stage floor instead
	local floor = floorY or stageFloor(fightRun(), sx / n, sz / n) or hover.ground or p.Y
	return Vector3.new(sx / n, floor + (tonumber(e.hoverAlt) or 25), sz / n)
end
local function hoverTick()
	local was = hover.at
	hover.at = nil
	-- remember the floor height (HRP Y) whenever the archer is standing, not floating
	local chr = plr.Character
	local h0 = chr and chr:FindFirstChildOfClass("Humanoid")
	local r0 = chr and chr:FindFirstChild("HumanoidRootPart")
	if not was and h0 and r0 and h0.FloorMaterial ~= Enum.Material.Air then hover.ground = r0.Position.Y end
	if not e.hover then hover.ground = nil return end
	-- towers (Spire / Admin Spire / Pagoda / Tide climbs) and Raids: Combat's run has no stage list there, only
	-- the arena centre (run.center; the archer stands 3-5 above it). In a Raid run.fighting stays false, so there
	-- it's "live mobs around the centre". Not the World Boss arena: the dodger owns that.
	local tower = e.hoverTower and climbing() and not inArena()
	local raid = e.hoverTower and not tower and inRaid()
	local run = fightRun()
	local floorY, nearC
	if tower or raid then
		if not run or typeof(run.center) ~= "Vector3" or (tower and not run.fighting) then return end
		floorY = run.center.Y + (tower and 3.3 or 5)
		nearC = run.center
	else
		if busy() then hover.ground = nil return end
		local on, where = false, nil
		pcall(function() on = AF.on(); where = AF.where() end)
		if not on or where ~= "stages" then return end
		if not run or not run.fighting then return end
	end
	local hrp = plr.Character and plr.Character:FindFirstChild("HumanoidRootPart")
	local hum = plr.Character and plr.Character:FindFirstChildOfClass("Humanoid")
	if not hrp or not hum or hum.Health <= 0 then return end
	local mobs = liveMobs()
	if nearC then
		local kept = {}
		for _, m in ipairs(mobs) do
			if (m.x - nearC.X) ^ 2 + (m.z - nearC.Z) ^ 2 <= 300 * 300 then kept[#kept + 1] = m end
		end
		mobs = kept
	end
	if #mobs == 0 then return end
	hover.at = hoverSpot(hrp, mobs, floorY)
end
local function skillTick()
	if not e.autoSkill or not HudMod or type(HudMod.ready) ~= "function" or type(HudMod.onAbility) ~= "function" then return end
	local run = fightRun()
	if not run or not run.fighting or type(run.stats) ~= "table" or type(run.stats.abilities) ~= "table" then return end
	local hrp = plr.Character and plr.Character:FindFirstChild("HumanoidRootPart")
	if not hrp then return end
	local inReach = inArena()
	if not inReach and Mobs and Mobs.targets then
		local ok, t = pcall(Mobs.targets, hrp.Position, (run.stats.range or 40))
		inReach = ok and type(t) == "table" and #t > 0
	end
	if not inReach then return end
	for slot in pairs(run.stats.abilities) do
		local ok, isReady = pcall(HudMod.ready, slot)
		if ok and isReady then pcall(HudMod.onAbility, slot) end
	end
end
-- bag: HUD shows "n/size". Full while farming → Back to the lobby (Combat.warp(0)); the server banks the
-- bag there ("Banked" event) and the game's Auto Farm travels straight back to its stage by itself.
local LootC = opt(function() return require(Client.Loot) end)
local function bagCount()
	local n, size
	pcall(function()
		local t = plr.PlayerGui.UI_HUD.Canvas.Safe.Stats.Bag.Value.Text
		n, size = t:match("(%d+)%s*/%s*(%d+)")
		n, size = tonumber(n), tonumber(size)
	end)
	return n, size
end
-- Back while the game's Auto Farm is still on races it: the server banks + warps us to the lobby, Auto Farm
-- instantly asks to Travel back, and the lobby teleport lands after that, leaving the archer at the stage-1
-- door with section = 22 (walks into a wall forever). So: Auto Farm off → Back → wait in the lobby → the
-- farm keeper turns Auto Farm on again once the hold is over, and it travels to its stage cleanly.
local function resetFarm(msg)
	hover.at = nil
	hold(7)
	pcall(AF.stop, nil)
	task.delay(0.5, function() if alive() and Combat then pcall(Combat.warp, 0) end end)
	log(msg)
end
local bank = {at = 0}
local function bankTick()
	if not e.autoBank or busy() then return end
	local on, where = false, nil
	pcall(function() on = AF.on(); where = AF.where() end)
	if not on or where ~= "stages" then return end
	local n, size = bagCount()
	if not n or not size or n < size or os.clock() - bank.at < 20 then return end
	bank.at = os.clock()
	stats.banks = (stats.banks or 0) + 1
	resetFarm(("กระเป๋าเต็ม %d/%d → กลับล็อบบี้ฝากของ แล้ววนกลับมาฟาม"):format(n, size))
end
-- stuck guard: Auto Farm on in the stages, not fighting, far (> 400 studs) from its own stage and not
-- moving for 12 s → same reset
local stuck = {pos = nil, since = 0}
local function stuckTick()
	local on, where = false, nil
	pcall(function() on = AF.on(); where = AF.where() end)
	local run = fightRun()
	local hrp = plr.Character and plr.Character:FindFirstChild("HumanoidRootPart")
	if busy() or not on or where ~= "stages" or not run or run.fighting or not hrp then stuck.pos = nil return end
	local st = type(run.stages) == "table" and run.stages[run.section or 0]
	if type(st) ~= "table" or not st.gz then stuck.pos = nil return end
	local p = hrp.Position
	if (Vector2.new(p.X, p.Z) - Vector2.new(st.gx or p.X, st.gz)).Magnitude < 400 then stuck.pos = nil return end
	if not stuck.pos or (Vector2.new(p.X, p.Z) - stuck.pos).Magnitude > 6 then
		stuck.pos, stuck.since = Vector2.new(p.X, p.Z), os.clock()
		return
	end
	if os.clock() - stuck.since >= 12 then
		stuck.pos = nil
		resetFarm(("Auto Farm ค้าง (ด่าน %s แต่ตัวอยู่ไกล) → กลับล็อบบี้แล้วเริ่มใหม่"):format(tostring(run.section)))
	end
end
-- instant loot: every bag drop the game knows about (Client.Loot's drop table, entries {id, pos, t, asked})
-- is asked for straight away with the same Cmd("Collect", id, false) the hold-to-pick prompt sends.
local function lootTable()
	if not LootC or type(LootC.anyLeft) ~= "function" then return nil end
	local t = debug.getupvalue(LootC.anyLeft, 1)
	return type(t) == "table" and t or nil
end
-- best first: when the bag has fewer free slots than there are drops, the rarest ones (Craft.Rarity[r].index,
-- Common 1 .. Primordial 33) are asked for first; same rarity → the better mutation (item key "<base>@<mutation>",
-- Shared.MutationKeys.rank: plain 0, gilded 1 .. void 4 ..)
local CraftS = opt(function() return require(RS.Shared.Craft) end)
local MutKeys = opt(function() return require(RS.Shared.MutationKeys) end)
local function dropRank(d)
	local def = type(d.def) == "table" and d.def or nil
	local r = def and CraftS and CraftS.Rarity and CraftS.Rarity[def.rarity]
	local rank = type(r) == "table" and tonumber(r.index) or 0
	local mut = 0
	if type(d.item) == "string" and MutKeys then
		local ok, v = pcall(MutKeys.rank, d.item)
		mut = ok and tonumber(v) or 0
	end
	return rank * 100 + math.clamp(mut, 0, 99)
end
-- what to take: sacks / materials / Loot.alwaysFits items never use a bag slot, so always; otherwise a picked
-- "always take" mutation (MutationKeys.tierOf(item)), else rarity ≥ the floor (e.lootMin, "" = every rarity)
local LootS = opt(function() return require(RS.Shared.Loot) end)
local function rarityIdx(name)
	local r = CraftS and CraftS.Rarity and CraftS.Rarity[name]
	return type(r) == "table" and tonumber(r.index) or 0
end
local function dropTier(d)
	if type(d.item) ~= "string" or not MutKeys then return nil end
	local ok, t = pcall(MutKeys.tierOf, d.item)
	return ok and type(t) == "string" and t ~= "" and t or nil
end
local function freeSlot(d)
	local def = type(d.def) == "table" and d.def or nil
	if def and (def.sack or def.mat) then return true end
	if LootS and type(LootS.alwaysFits) == "function" and d.item ~= nil then
		local ok, r = pcall(LootS.alwaysFits, d.item)
		if ok and r == true then return true end
	end
	return false
end
local function wantDrop(d)
	if freeSlot(d) then return true end
	local tier = dropTier(d)
	if tier and listSet(e.lootMuts)[tier] then return true end
	local floor = rarityIdx(e.lootMin)
	if floor <= 1 then return true end
	local def = type(d.def) == "table" and d.def or nil
	return def ~= nil and rarityIdx(def.rarity) >= floor
end
-- where a drop lies: its model when the client has built one, else the drop table's pos
local function dropPos(d)
	local m = d.model
	if typeof(m) == "Instance" and m.Parent then
		local ok, cf = pcall(function() return m:IsA("Model") and m:GetPivot() or m.CFrame end)
		if ok and typeof(cf) == "CFrame" then return cf.Position end
	end
	return typeof(d.pos) == "Vector3" and d.pos or nil
end
-- the server hands a drop over only inside pickup range (Loot.Tuning.pickupRange 9 studs): asking from afar
-- does nothing, so a wanted drop still lying there 1.2 s after the first ask is one we have to go to
local loot = {chase = nil, chaseAt = 0}
local function lootTick()
	if not e.instantLoot then loot.chase = nil return end
	local drops = lootTable()
	if not drops or next(drops) == nil then loot.chase = nil return end
	local n, size = bagCount()
	local room = (n and size) and (size - n) or 99
	local now = os.clock()
	local slotted, free = {}, {}
	for id, d in pairs(drops) do
		if type(d) == "table" and (d.t or 0) >= 0.3 and wantDrop(d) then
			local x = {id = d.id or id, d = d, rank = dropRank(d)}
			if freeSlot(d) then free[#free + 1] = x else slotted[#slotted + 1] = x end
		end
	end
	table.sort(slotted, function(a, b)
		if a.rank ~= b.rank then return a.rank > b.rank end
		return (a.d.t or 0) > (b.d.t or 0)   -- same worth: the one that's been lying there longest
	end)
	local asking = {}
	for _, x in ipairs(free) do asking[#asking + 1] = x end
	for i = 1, math.min(math.max(room, 0), #slotted) do asking[#asking + 1] = slotted[i] end
	-- in range (9 studs): ask every 0.3 s until the server takes it. Out of range: asking does nothing, so go
	-- there straight away, nearest first (the route through a pile is short hops, not back-and-forth by rarity)
	local hrp = plr.Character and plr.Character:FindFirstChild("HumanoidRootPart")
	local here = hrp and hrp.Position
	local far, farD
	for _, x in ipairs(asking) do
		local d = x.d
		local pos = dropPos(d)
		local dist = (here and pos) and (Vector2.new(pos.X, pos.Z) - Vector2.new(here.X, here.Z)).Magnitude or 0
		if dist <= 8 and now - (d.asked or 0) > 0.3 then
			d.asked = now
			send("Collect", x.id, false)
		elseif dist > 8 and now - (d.asked or 0) > 1.5 then
			d.asked = now   -- a long shot every 1.5 s costs nothing (some drops may be handed over from afar)
			send("Collect", x.id, false)
		end
		if dist > 8 and not d.bfGaveUp and (not farD or dist < farD) then far, farD = x, dist end
	end
	loot.chase = far and far.d or nil
end
-- go stand on the wanted drop the server wouldn't hand over (only while the game's Auto Farm is in a stage);
-- 4 s on one drop without it going away → give up on that one
local function chaseTick()
	loot.target = nil
	local d = loot.chase
	if not (d and e.lootChase and e.instantLoot) or busy() then loot.visit = nil return end
	local on, where = false, nil
	pcall(function() on = AF.on(); where = AF.where() end)
	if not on or where ~= "stages" then loot.visit = nil return end
	local hrp = plr.Character and plr.Character:FindFirstChild("HumanoidRootPart")
	local hum = plr.Character and plr.Character:FindFirstChildOfClass("Humanoid")
	if not hrp or not hum or hum.Health <= 0 then return end
	local pos = dropPos(d)
	if not pos or (Vector2.new(pos.X, pos.Z) - Vector2.new(hrp.Position.X, hrp.Position.Z)).Magnitude > 400 then
		d.bfGaveUp = true
		return
	end
	if loot.visit ~= d then loot.visit, loot.visitAt = d, os.clock() end
	if os.clock() - loot.visitAt > 2.5 then
		d.bfGaveUp, loot.visit = true, nil
		return
	end
	-- height from where the archer stands on this floor (drop pos may sit in the sim's own frame)
	loot.target = Vector3.new(pos.X, (stageFloor(fightRun(), pos.X, pos.Z) or hover.ground or hrp.Position.Y) + 0.5, pos.Z)
end
local hoverConn
hoverConn = RunService.Heartbeat:Connect(function()
	if not alive() then hoverConn:Disconnect() return end
	local now = os.clock()
	if now >= hover.pickAt then
		hover.pickAt = now + 0.25
		pcall(bankTick)
		pcall(stuckTick)
		pcall(hoverTick)
		pcall(skillTick)
	end
	if now >= (loot.tickAt or 0) then
		loot.tickAt = now + 0.1
		pcall(lootTick)
		pcall(chaseTick)
	end
	local at = loot.target or hover.at
	if not at then return end
	local hrp = plr.Character and plr.Character:FindFirstChild("HumanoidRootPart")
	if not hrp then return end
	local look = hrp.CFrame.LookVector * Vector3.new(1, 0, 1)
	hrp.AssemblyLinearVelocity = Vector3.zero
	hrp.CFrame = look.Magnitude > 0.1 and CFrame.lookAt(at, at + look) or CFrame.new(at)
end)

-- ------------------------------------------------------------------ Auto Rebirth
-- profile.canRebirth / profile.level only refresh on a server profile push, so they lag (stayed false at the
-- gate). The game's own button asks Economy.canRebirth(State.damage or profile.damage, rebirths) (level comes
-- from damage) and the server wants us in camp (Shared.Guide rebirth.can: inCamp): so go home first.
local reb = {tries = 0, at = 0, from = nil}
local function rebirthReady(p)
	if p.canRebirth then return true end
	if not Economy or type(Economy.canRebirth) ~= "function" then return false end
	local ok, r = pcall(Economy.canRebirth, State.damage or p.damage, tonumber(p.rebirths) or 0)
	return ok and r == true
end
local function rebirthTick(p)
	if not e.rebirth then return end
	local rb = tonumber(p.rebirths) or 0
	if reb.from and rb > reb.from then   -- it went through
		stats.rebirths += 1
		log(("Rebirth → %d"):format(rb))
		reb.from, reb.tries = nil, 0
		releaseFarm()
		return
	end
	if not rebirthReady(p) or busy() then return end
	local where = "other"
	pcall(function() where = AF.where() end)
	if where == "stages" then
		if ready("rebirthHome", 8) then
			pauseFarm(25)
			stopFarm()
			log("พร้อม Rebirth → กลับแคมป์ก่อน")
			task.delay(0.5, function() if alive() and Combat then pcall(Combat.warp, 0) end end)
		end
		return
	end
	if where ~= "camp" or not ready("rebirth", 8) then return end
	if reb.tries >= 4 then
		if ready("rebirthFail", 120) then log("Rebirth: เซิร์ฟไม่รับ 4 ครั้ง → พักไว้ 2 นาที") end
		if os.clock() - reb.at > 120 then reb.tries = 0 end
		return
	end
	pauseFarm(12)
	if send("Rebirth") then reb.from, reb.tries, reb.at = rb, reb.tries + 1, os.clock() end
end

-- ------------------------------------------------------------------ Auto equip best
local function bowTick(p)
	if not e.equip or type(p.kept) ~= "table" then return end
	local best
	for _, b in pairs(p.kept) do
		if type(b) == "table" and b.uid and (not best or (b.power or 0) > (best.power or 0)) then best = b end
	end
	local cur = p.bow
	if not best or (cur and cur.uid == best.uid) then return end
	if cur and (cur.power or 0) >= (best.power or 0) then return end
	if ready("bow" .. tostring(best.uid), 15) and send("EquipBow", best.uid) then
		stats.equips += 1
		log(("ใส่ธนู %s (%d)"):format(tostring(best.name), best.power or 0))
	end
end

local function armourScore(a) return (a.dmg or 0) * 1e6 + (a.defence or 0) end
local function armourTick(p)
	if not e.equip or type(p.armour) ~= "table" then return end
	local bestBySlot = {}
	for _, a in pairs(p.armour) do
		if type(a) == "table" and a.uid and a.slot then
			local b = bestBySlot[a.slot]
			if not b or armourScore(a) > armourScore(b) then bestBySlot[a.slot] = a end
		end
	end
	for slot, best in pairs(bestBySlot) do
		local worn = p[slot:lower()]
		if worn ~= best.uid then
			local cur
			for _, a in pairs(p.armour) do if type(a) == "table" and a.uid == worn then cur = a end end
			if (not cur or armourScore(best) > armourScore(cur)) and ready("arm" .. tostring(best.uid), 15) and send("EquipArmour", best.uid) then
				stats.equips += 1
				log(("ใส่เกราะ %s: %s"):format(slot, tostring(best.name)))
			end
		end
	end
end

-- ------------------------------------------------------------------ Auto rewards
local function claim(key, label, ...)
	if not ready("c:" .. key, 6) then return end
	if send(...) then
		stats.claims += 1
		log("รับ " .. label)
	end
end
local function rewardsTick(L)
	if type(L) ~= "table" then return end
	if want("checkin") and type(L.checkin) == "table" and L.checkin.ready then claim("checkin", "Check-in", "CheckIn") end
	if want("daily") and type(L.daily28) == "table" and L.daily28.free then claim("daily", "Daily", "DailyClaim") end
	if want("goals") and type(L.goals) == "table" and type(L.goals.shown) == "table" then
		for _, g in pairs(L.goals.shown) do
			if type(g) == "table" and g.ready and g.id then claim("goal" .. g.id, "Goal: " .. tostring(g.text), "ClaimGoal", g.id) end
		end
	end
	if want("quests") and type(L.quests) == "table" then
		local all = true
		for i, q in ipairs(L.quests) do
			if type(q) == "table" then
				if not q.claimed then
					all = false
					if (q.progress or 0) >= (q.target or math.huge) then claim("quest" .. i, "Quest: " .. tostring(q.text), "ClaimQuest", i) end
				end
			end
		end
		if all and #L.quests > 0 and L.bonusClaimed == false then claim("qbonus", "โบนัสเควส", "ClaimQuestBonus") end
	end
	if want("gifts") and type(L.gifts) == "table" and type(L.online) == "number" then
		local mins = L.online / 60
		for i, g in ipairs(L.gifts) do
			if type(g) == "table" and not g.claimed and (g.minutes or math.huge) <= mins then
				claim("gift" .. i, ("ของขวัญ %d นาที"):format(g.minutes), "ClaimGift", i)
			end
		end
	end
	if want("index") and (L.indexClaimable or 0) > 0 then claim("index", "Index milestone", "ClaimMilestone") end
end

local function seasonTick(S)
	if type(S) ~= "table" or S.on == false then return end
	if want("season") then
		local tier, pending = S.tier or 0, false
		for k = 1, tier do
			if type(S.free) == "table" and not table.find(S.free, k) then pending = true break end
			if S.premium and type(S.prem) == "table" and not table.find(S.prem, k) then pending = true break end
		end
		if pending then claim("season", ("Season Pass (tier %d)"):format(tier), "SeasonClaim") end
		if (S.chestsReady or 0) > 0 then claim("schest", "Season chest", "SeasonChest") end
	end
	if want("squests") and type(S.quests) == "table" and type(S.quests.list) == "table" then
		for i, q in ipairs(S.quests.list) do
			if type(q) == "table" and not q.claimed and (q.progress or 0) >= (q.target or math.huge) then
				claim("squest" .. i, "Season quest: " .. tostring(q.text), "SeasonQuest", i)
			end
		end
	end
	if want("spin") and type(S.spins) == "table" and (S.spins.held or 0) > 0 then
		claim("sspin", "หมุนวงล้อ Season ฟรี", "SeasonSpin")
	end
end

-- ------------------------------------------------------------------ Auto upgrade / sell / potion / pets
-- all four remotes work from anywhere (verified 2026-12-10)
local function upgradeTick(p)
	if not e.upgrade or type(p.upgrades) ~= "table" then return end
	local cheapest, key
	for k, u in pairs(p.upgrades) do
		if type(u) == "table" and u.cost and (not u.max or (u.level or 0) < u.max) and (not cheapest or u.cost < cheapest) then
			cheapest, key = u.cost, k
		end
	end
	if key and (p.coins or 0) >= cheapest and ready("upg", 0.6) and send("Upgrade", key) then
		log(("อัป %s → Lv %d"):format(key, (p.upgrades[key].level or 0) + 1))
	end
end

local function sellTick(p)
	if not e.sell or type(p.storage) ~= "table" or not ready("sell", 20) then return end
	local cap = table.find(SELL_RARITIES, e.sellUpTo) and e.sellUpTo or "Common"
	if next(p.storage) then send("SellUpTo", cap) end
end

-- a potion's state (profile.boosts[kind]: {untilTime} running, {paused = seconds left} paused; Hud/ShopUi
-- "Pause"/"Resume" both send Cmd("PotionPause", kind), a toggle). Mutation Potions are held in
-- State.mutations.potion.held and drunk with Cmd("MutationPotionUse").
local POT_LABEL = {gain = "Damage", luck = "Luck", mutation = "Mutation"}
local function potState(p, kind)
	local b = type(p.boosts) == "table" and p.boosts[kind] or nil
	if type(b) ~= "table" then return "none", 0 end
	if type(b.paused) == "number" then return b.paused >= 1 and "paused" or "none", b.paused end
	local left = (tonumber(b.untilTime) or 0) - workspace:GetServerTimeNow()
	return left > 1 and "running" or "none", left
end
local function potHeld(p, kind)
	if kind == "mutation" then
		local m = type(State.mutations) == "table" and type(State.mutations.potion) == "table" and State.mutations.potion
		return m and tonumber(m.held) or 0
	end
	return type(p.potions) == "table" and tonumber(p.potions[kind]) or 0
end
local function drinkPot(kind)
	if kind == "mutation" then return send("MutationPotionUse") end
	return send("UsePotion", kind)
end
local function potionTick(p)
	if not e.potion or type(p.potions) ~= "table" then return end
	local wx = e.wxPot and listSet(e.wxPots) or {}
	for _, kind in ipairs(e.potions) do
		if not wx[kind] then   -- picked for weather potions: that one owns it
			local st = potState(p, kind)
			if st == "paused" then
				if ready("potResume" .. kind, 10) and send("PotionPause", kind) then log(("เล่นยา %s ต่อ (ที่หยุดไว้)"):format(POT_LABEL[kind] or kind)) end
			elseif st == "none" and potHeld(p, kind) > 0 and ready("pot" .. kind, 10) and send("UsePotion", kind) then
				log(("ใช้ยา %s (เหลือ %d)"):format(kind, potHeld(p, kind) - 1))
			end
		end
	end
end

-- ------------------------------------------------------------------ Auto Open Egg
-- Cmd "PetHatch"(egg, 1 | 3) buys and opens (3 needs the PetHatch3 pass, pets.owns.hatch3), Cmd "PetOpen"(egg, 1)
-- opens one already held (pets.eggs[id].owned). The answer is Evt "Hatched" {egg, pets = {{id, t, sh, rarity, new,
-- kept}}, full} or {refused = coins / tokens / tokens_paid / full / wait / soon / world / ended / pass}. The server
-- takes one every Pets.HATCH_GAP (1.1 s). Tokens bought with Robux can't open eggs: pets.tokensFree is what counts.
-- PetMark(petId, on) = the game's auto-delete for future hatches; only pets already found can be marked and a
-- shiny one is still kept. One table holds it all: this file is close to Luau's 200 locals.
local eggs = {S = opt(function() return require(RS.Shared.Pets) end), pend = nil, nextAt = 0, blocked = {}, turn = 0,
	opened = 0, got = {}, last = nil, why = nil, stopWhy = nil, dirty = true, toggle = nil, lbl = nil, mineAt = -1e9, mineId = nil}
eggs.WHY = {coins = "เหรียญไม่พอ", tokens = "โทเคนไม่พอ", tokens_paid = "โทเคนที่เหลือมาจาก Robux เปิดไข่ไม่ได้", full = "กระเป๋าสัตว์เต็ม",
	soon = "ไข่ยังไม่เปิดขาย", world = "ยังไปโลกนั้นไม่ได้", ended = "ไข่หมดช่วงแล้ว", pass = "ต้องมีพาสของเกม", noegg = "ไม่มีไข่ให้เปิด"}
function eggs.rank(r) return eggs.S and eggs.S.Rank[r] or 0 end
function eggs.rarityOf(pet)
	local d = eggs.S and eggs.S.Defs[pet.id]
	return pet.rarity or (d and d.rarity) or "Common"
end
function eggs.nameOf(id)
	local d = eggs.S and eggs.S.Defs[id]
	return d and d.name or tostring(id)
end
-- "1.5T" / "100b" / "5,000" → number; "" → 0; unreadable → nil
function eggs.num(txt)
	txt = tostring(txt or ""):gsub("[%s,]", "")
	if txt == "" then return 0 end
	local n, u = txt:match("^(%d+%.?%d*)(%a*)$")
	local mul = u and ({[""] = 1, k = 1e3, m = 1e6, b = 1e9, t = 1e12, qa = 1e15, qi = 1e18})[u:lower()]
	return n and mul and tonumber(n) * mul or nil
end
function eggs.stop(why)
	e.eggOn = false
	eggs.stopWhy = why
	sv()
	log("หยุดเปิดไข่: " .. why)
	pcall(function() eggs.toggle:UpdateState(false) end)
end
function eggs.wallet(egg, P, p)
	if egg.currency == "tokens" then return (tonumber(P.tokensFree) or tonumber(P.tokens) or 0) - (eggs.num(e.eggKeepTokens) or math.huge) end
	if egg.currency == "coins" then return (tonumber(p.coins) or 0) - (eggs.num(e.eggKeepCoins) or math.huge) end
	return -1   -- Robux eggs are never bought
end
function eggs.choose(P, p)
	local now = os.clock()
	local function free(id) return (eggs.blocked[id] or 0) <= now end
	if e.eggOwned then
		for id, egg in pairs(P.eggs) do
			if type(egg) == "table" and (tonumber(egg.owned) or 0) > 0 and free(id) then return {id = id, held = true, n = 1} end
		end
	end
	if #e.eggPick == 0 then return nil, "ยังไม่ได้เลือกไข่" end
	local can, why = {}, "เหรียญ/โทเคนไม่พอ (หักที่กันไว้แล้ว)"
	for i, id in ipairs(e.eggPick) do
		local egg = P.eggs[id]
		if type(egg) == "table" and egg.open and egg.worldOk and (tonumber(egg.price) or 0) > 0 then
			if not free(id) then why = "รอลองใหม่"
			elseif eggs.wallet(egg, P, p) >= egg.price then
				can[#can + 1] = {id = id, i = i, price = egg.price, power = eggs.S and eggs.S.Eggs[id] and tonumber(eggs.S.Eggs[id].power) or 0,
					afford = math.floor(eggs.wallet(egg, P, p) / egg.price)}
			end
		end
	end
	if #can == 0 then return nil, why end
	if e.eggOrder == "turn" then
		table.sort(can, function(a, b) return a.i < b.i end)
		local x = can[1]
		for _, c in ipairs(can) do if c.i > eggs.turn then x = c break end end
		return x
	end
	table.sort(can, function(a, b)
		if a.power ~= b.power then return (a.power > b.power) == (e.eggOrder ~= "cheap") end
		return (a.price > b.price) == (e.eggOrder ~= "cheap") and a.price ~= b.price
	end)
	return can[1]
end
-- keep the game's auto-delete marks in step with "delete up to": add for the egg being opened, take back only ours
-- (also once switched off, so eggs the player opens by hand aren't deleted by a mark we left behind)
function eggs.marks(P, id)
	if type(P.autoDelete) ~= "table" or not eggs.S then return false end
	local top, keep = e.eggOn and eggs.rank(e.eggDel) or 0, listSet(e.eggStopPets)
	for i = #e.eggMarks, 1, -1 do
		local pet = e.eggMarks[i]
		local d = eggs.S.Defs[pet]
		if not d or (not e.eggOn or e.eggDel == "" or eggs.rank(d.rarity) > eggs.rank(e.eggDel) or keep[pet]) then
			table.remove(e.eggMarks, i); sv()
			if P.autoDelete[pet] then send("PetMark", pet, false) return true end
		end
	end
	local def = id and top > 0 and eggs.S.Eggs[id]
	for _, x in ipairs(def and def.pets or {}) do
		local pet = x[1]
		local d = eggs.S.Defs[pet]
		if d and eggs.rank(d.rarity) <= top and not keep[pet] and not P.autoDelete[pet]
			and eggs.S.canMark({found = P.found or {}}, pet) and ready("mark" .. pet, 20) then
			if send("PetMark", pet, true) then
				if not table.find(e.eggMarks, pet) then e.eggMarks[#e.eggMarks + 1] = pet; sv() end
				log("ตั้งลบอัตโนมัติ: " .. eggs.nameOf(pet))
			end
			return true
		end
	end
	return false
end
function eggs.onHatched(d)
	local pend = eggs.pend
	if not pend or d.gift or (d.egg ~= nil and d.egg ~= pend.id) then return end
	eggs.pend = nil
	local now = os.clock()
	if d.refused then
		local why = tostring(d.refused)
		eggs.why = eggs.WHY[why] or why
		if why == "wait" then eggs.nextAt = now + 1.5 return end
		eggs.blocked[pend.id] = now + ((why == "coins" or why == "tokens" or why == "full") and 30 or 600)
		if ready("eggRefuse" .. why, 120) then log(("เปิดไข่ %s ไม่ได้: %s"):format(pend.id, eggs.why)) end
		return
	end
	eggs.mineAt, eggs.mineId, eggs.dirty = now, pend.id, true
	local stopRank, stopPets, stopAt = eggs.rank(e.eggStopRank), listSet(e.eggStopPets), nil
	local n = 0
	for _, pet in ipairs(type(d.pets) == "table" and d.pets or {}) do
		n += 1
		local r = eggs.rarityOf(pet)
		eggs.got[r] = (eggs.got[r] or 0) + 1
		local name = ("%s%s (%s)"):format(pet.sh and "SHINY " or "", eggs.nameOf(pet.id), r)
		eggs.last = name .. (pet.kept == false and " · ลบอัตโนมัติ" or "")
		if eggs.rank(r) >= eggs.rank("Mythic") or pet.sh or pet.new then log("ไข่ " .. pend.id .. ": ได้ " .. name) end
		if stopPets[pet.id] or (stopRank > 0 and eggs.rank(r) >= stopRank) or (e.eggStopShiny and pet.sh) then stopAt = "ได้ " .. name end
	end
	eggs.opened += n
	e.eggDone = (tonumber(e.eggDone) or 0) + n
	local limit = tonumber(e.eggLimit) or 0
	if stopAt then eggs.stop(stopAt)
	elseif limit > 0 then
		if e.eggDone >= limit then eggs.stop(("ครบ %d ใบแล้ว"):format(limit)) else sv() end
	end
end
pcall(function()
	eggs.conn = RS.Remotes.Evt.OnClientEvent:Connect(function(name, d)
		if not alive() then pcall(function() eggs.conn:Disconnect() end) return end
		if name == "Hatched" and type(d) == "table" then
			local ok, err = pcall(eggs.onHatched, d)
			if not ok then log("Auto Open Egg error: " .. tostring(err)) end
		end
	end)
end)
-- PetsUi plays every answer through Hatch.play(payload, {after}): full screen, ~3 s, HUD hidden. For our own eggs
-- only the "after" part runs. The game's function stays in getgenv so a reload never wraps a wrapper.
pcall(function()
	local H, G0 = require(Client.Hatch), getgenv()
	G0.__BOWF_HATCHPLAY = G0.__BOWF_HATCHPLAY or H.play
	local orig = G0.__BOWF_HATCHPLAY
	H.play = function(payload, o, ...)
		if alive() and e.eggQuiet and type(payload) == "table" and not payload.gift then
			local ours = eggs.pend and eggs.pend.id == payload.egg or (eggs.mineId == payload.egg and os.clock() - eggs.mineAt < 1)
			if ours then
				if type(o) == "table" and o.after and not payload.full then task.spawn(o.after) end
				return
			end
		end
		return orig(payload, o, ...)
	end
end)
function eggs.tick(P, p)
	if type(P) ~= "table" or type(P.eggs) ~= "table" then return end
	if e.petMerge and (P.mergesReady or 0) > 0 and ready("merge", 10) then send("PetMergeAll"); eggs.dirty = true end
	if e.petBest and ready("petBest", eggs.dirty and 8 or 120) then eggs.dirty = false; send("PetEquipBest") end
	if eggs.marks(P, nil) then return end   -- marks to take back, also while switched off
	local now = os.clock()
	if eggs.pend and now - eggs.pend.at > 6 then eggs.pend = nil; eggs.nextAt = now + 5; eggs.why = "เซิร์ฟไม่ตอบ กำลังลองใหม่" end
	if not e.eggOn or eggs.pend or now < eggs.nextAt then return end
	if e.eggWhen ~= "always" and busy() then eggs.why = "รอออกจากหอคอย/บอส/Raid" return end
	local room = (tonumber(P.bag) or 50) - #(P.list or {})
	if room <= 0 then
		eggs.why = "กระเป๋าสัตว์เต็ม" .. (e.petMerge and "" or " (เปิดรวมตัวซ้ำ หรือลบเอง)")
		if ready("eggFull", 300) then log(eggs.why .. " → พักเปิดไข่") end
		return
	end
	local x, why = eggs.choose(P, p)
	if not x then eggs.why = why return end
	if eggs.marks(P, x.id) then return end
	local limit = tonumber(e.eggLimit) or 0
	local left = limit > 0 and limit - (tonumber(e.eggDone) or 0) or math.huge
	if left <= 0 then eggs.stop(("ครบ %d ใบแล้ว"):format(limit)) return end
	local n = not x.held and e.eggCount == 3 and P.owns and P.owns.hatch3 and x.afford >= 3 and room >= 3 and left >= 3 and 3 or 1
	eggs.pend = {id = x.id, at = now}
	eggs.nextAt, eggs.turn, eggs.why = now + 1.3, x.i or eggs.turn, nil
	send(x.held and "PetOpen" or "PetHatch", x.id, n)
end

-- ------------------------------------------------------------------ Auto Admin Abuse
-- Events.aaAt(now) -> {portal = {id}, vote = {key, i, options}, boss = {endsAt}, weather, boost} for the live run.
-- Wednesday run: 2:00 Admin Spire portal (10 min, once per portal: player attr AdminClimb == portal.id),
-- 12:15 vote 1 (its boost runs through the 15 min ADMIN weather), 30:00 Admin Boss (5 min), 35:00 vote 2,
-- 41:00 Admin Crate for everyone online. Admin Loot only drops in ADMIN weather, so Auto Farm runs stages then.
local BOOSTS = {"luck", "train", "golden", "mutation"}
local BOOST_TH = {luck = "x10 Loot Luck", train = "x10 Training", golden = "Gilded Hordes", mutation = "Mutation Rush"}
local aa = {voted = {}, climbed = false, fought = false}
local function aaNow()
	if not Events then return nil end
	local ok, at = pcall(Events.aaAt, Events.now())
	return ok and type(at) == "table" and at or nil
end

local function voteRound(at)
	local steps = type(at.def) == "table" and at.def.steps
	if type(steps) ~= "table" then return (at.vote.i or 0) > 12 and 2 or 1 end
	local n = 1
	for i, st in ipairs(steps) do if i < at.vote.i and type(st) == "table" and st.what == "vote" then n += 1 end end
	return n
end

aaLive = function() return aaNow() ~= nil end
aaAt = aaNow

-- potions during the run: gain / luck via UsePotion (active while profile.boosts[kind].untilTime > now),
-- mutation via MutationPotionUse (State.mutations.potion.held). Each lasts 15 min; never start one with
-- under 2 min of the window left, and never on top of one still running.
local AA_POTIONS = {
	{key = "luck", label = "Luck (x2 Loot Luck)"},
	{key = "gain", label = "Gain (x2 Training)"},
	{key = "mutation", label = "Mutation (x3 Mutation)"},
}
local function aaPotionTick(at)
	if #e.aaPotions == 0 then return end
	local now = workspace:GetServerTimeNow()
	local windowEnd
	if e.aaPotWhen == "all" then
		windowEnd = tonumber(at.endsAt)
	elseif type(at.weather) == "table" and at.weather.kind == "admin" then
		windowEnd = tonumber(at.weather.endsAt)
	end
	if not windowEnd or windowEnd - now < 120 then return end
	local p = State.profile
	if type(p) ~= "table" then return end
	for _, kind in ipairs(e.aaPotions) do
		if kind == "mutation" then
			local mp = type(State.mutations) == "table" and State.mutations.potion
			local held = type(mp) == "table" and tonumber(mp.held) or 0
			local untilT = type(mp) == "table" and tonumber(mp.untilTime or mp.endsAt or mp.ends) or aa.mutUntil or 0
			if held > 0 and untilT < now + 5 and ready("aaPotMut", 10) and send("MutationPotionUse") then
				aa.mutUntil = now + (tonumber(mp.minutes) or 15) * 60
				log(("Admin Abuse: ใช้ยา Mutation (เหลือ %d)"):format(held - 1))
			end
		else
			local b = type(p.boosts) == "table" and p.boosts[kind]
			if type(b) == "table" and type(b.paused) == "number" and b.paused >= 1 then
				-- paused (by the weather potions or by hand): resume it rather than open a new bottle
				if ready("aaPot" .. kind, 10) and send("PotionPause", kind) then log(("Admin Abuse: เล่นยา %s ต่อ"):format(kind)) end
				continue
			end
			local active = type(b) == "table" and (b.untilTime or 0) > now + 5
			local held = type(p.potions) == "table" and p.potions[kind] or 0
			if not active and held > 0 and ready("aaPot" .. kind, 10) and send("UsePotion", kind) then
				log(("Admin Abuse: ใช้ยา %s (เหลือ %d)"):format(kind, held - 1))
			end
		end
	end
end

local function aaTick()
	local at = e.admin and aaNow() or nil
	local stormOpen = RS:GetAttribute("StormOpen") == true

	-- boost votes: one per vote key
	if at and e.aaVote and type(at.vote) == "table" and at.vote.key and type(at.vote.options) == "table" and not aa.voted[at.vote.key] then
		local mine = AAmod and type(AAmod.live) == "table" and type(AAmod.live.votes) == "table" and AAmod.live.votes[at.vote.key]
		if mine then
			aa.voted[at.vote.key] = true
		elseif ready("aaVote", 3) then
			local want = voteRound(at) >= 2 and e.vote2 or e.vote1
			local pick = table.find(at.vote.options, want) and want
			if not pick then for _, k in ipairs(BOOSTS) do if table.find(at.vote.options, k) then pick = k break end end end
			if pick and send("BoostVote", pick) then
				aa.voted[at.vote.key] = true
				log("โหวต " .. (BOOST_TH[pick] or pick))
			end
		end
	end

	if at then aaPotionTick(at) end

	-- Admin Spire: free climb + Admin Bow, once per portal
	if at and e.aaSpire and type(at.portal) == "table" and at.portal.id and not at.boss and AscentUi
		and plr:GetAttribute("AdminClimb") ~= at.portal.id and not busy() and ready("aaSpire", 12) then
		stopFarm()
		pcall(function() if AdminPortal and AdminPortal.leaveRun then AdminPortal.leaveRun() end end)
		hold(20)
		if pcall(AscentUi.startAdmin) then
			aa.climbed = true
			log("เข้า Admin Spire")
		end
	end

	-- downed in the Admin Spire: never press Revive, give up after N s so the run can go on
	if aa.climbed then
		local down = opt(function() return plr.PlayerGui.UI_Ascent.Canvas.Safe.Climb.Down end)
		if down and down.Visible and e.aaGiveUp then
			aa.downAt = aa.downAt or os.clock()
			if os.clock() - aa.downAt > (tonumber(e.aaGiveUpSec) or 12) and ready("aaGiveUp", 10) then
				send("SpireGiveUp"); log("ตายใน Spire → จบรอบ")
			end
		else
			aa.downAt = nil
		end
		local results = false
		pcall(function() results = AscentUi.resultsUp() end)
		if results then
			aa.resultsAt = aa.resultsAt or os.clock()
			if e.aaBack and os.clock() - aa.resultsAt > 6 and ready("aaSpireBack", 8) then
				pcall(function() HudMod.onBack() end)
				log("Spire จบ → กลับไปฟาร์ม")
			end
		else
			aa.resultsAt = nil
			if not climbing() then aa.climbed = false; hold(8) end   -- let the game finish leaving before Auto Farm/Train move us
		end
	end

	-- Admin Boss: walk into the arena (leaving it afterwards is arenaTick's, shared with the World Boss)
	-- NB: StormUi.over() is NOT a query: it ends the arena client-side. Never call it.
	if at and e.aaBoss and at.boss ~= nil and StormUi and not busy() and ready("aaBoss", 10) then
		stopFarm()
		hold(20)
		if pcall(StormUi.enter) then
			aa.fought, aa.fightAt = true, os.clock()
			log("เข้า Admin Boss")
		end
	end
end

-- ------------------------------------------------------------------ World Boss
-- ReplicatedStorage attrs: StormAt (next opening, game-clock stamp = Clock.stamp(now) + Events.shift(now)),
-- StormOpen, StormState ("fight" once it started), StormArena. Shared.WorldBoss.Tuning: period 1800 (every 30 min),
-- gather 30, maxFight 480, unlock = Rebirth 4. Main sets StormUi.enter = play("beginner", "storm"), the same call
-- walking into the camp gate makes. After the fight the Reward screen (UI_Storm...Safe.Reward) deals hidden cards:
-- Cards.Timer shows only while it's our turn to pick, Cmd("StormPick", i) turns card i (one whose Face.Front is
-- still hidden); the game itself takes us back to camp ~2.6 s after our pick.
local Clock = opt(function() return require(RS.Shared.Clock) end)
local WBdef = opt(function() return require(RS.Shared.WorldBoss) end)
local wb = {fought = false, fightAt = 0, lastEnter = -1e9, enteredFor = nil, enters = 0, picks = 0}
local function gameNow()
	local now = workspace:GetServerTimeNow()
	local ok, v = pcall(function() return Clock.stamp(now) + Events.shift(now) end)
	return ok and type(v) == "number" and v or now
end
local function wbNextIn()
	local at = tonumber(RS:GetAttribute("StormAt"))
	return at and math.max(0, at - gameNow()) or nil
end
local function rewardUi() return opt(function() return plr.PlayerGui.UI_Storm.Canvas.Safe.Reward end) end

local function cardTick()
	if not e.wbPick then return end
	local reward = rewardUi()
	local cards = reward and reward.Visible and reward:FindFirstChild("Cards")
	local timer = cards and cards:FindFirstChild("Timer")
	if not (cards and cards.Visible and timer and timer.Visible) or not ready("wbPick", 1.2) then return end
	local free = {}
	for i = 1, 12 do
		local c = cards.Grid:FindFirstChild("Card" .. i)
		local front = c and opt(function() return c.Face.Front end)
		if c and c.Visible and front and not front.Visible then free[#free + 1] = i end
	end
	if #free == 0 then return end
	local i = free[math.random(#free)]
	if send("StormPick", i) and ready("wbPickLog", 15) then
		wb.picks += 1
		log(("บอส: เปิดการ์ดรางวัลใบที่ %d"):format(i))
	end
end

local function wbTick()
	local open = RS:GetAttribute("StormOpen") == true
	local at = aaNow()
	local stamp = RS:GetAttribute("StormAt")
	if wb.going then
		-- on the way: farm stays paused until we're in the arena (or give up after 75 s)
		if inArena() then
			wb.fought, wb.fightAt, wb.lastEnter, wb.enteredFor = true, os.clock(), os.clock(), wb.going.stamp
			wb.enters += 1
			wb.going = nil
			releaseFarm()
			log("เข้า World Boss แล้ว")
			return
		end
		if not open or os.clock() - wb.going.t0 > 75 then
			log(open and "เข้า World Boss ไม่ทัน (75 วิ) → ฟามต่อ" or "World Boss ปิดรับก่อนเข้า → ฟามต่อ")
			wb.enteredFor, wb.going = wb.going.stamp, nil
			releaseFarm()
			return
		end
		pauseFarm(10)
		stopFarm()
		local where = "other"
		pcall(function() where = AF.where() end)
		if where == "stages" then
			if ready("wbWarp", 6) then pcall(Combat.warp, 0) end
		elseif where == "camp" and ready("wbEnter", 6) then
			hold(6)
			pcall(StormUi.enter)
		end
		return
	end
	if not (e.worldBoss and open and StormUi) or (at and at.boss) then return end   -- Admin Boss is aaTick's
	if wb.enteredFor == stamp or os.clock() - wb.lastEnter < 12 * 60 then return end   -- once per opening
	if busy() then return end
	wb.going = {stamp = stamp, t0 = os.clock()}
	pauseFarm(10)
	stopFarm()
	log("World Boss เปิด → ไปตี")
end

-- after either boss: the game walks us home on its own once we've picked; this only covers the cases where it
-- doesn't (no card for us, cards never dealt, the boss gone) so Auto Train/Farm can go on
local function arenaTick()
	local mine = aa.fought or wb.fought
	if not mine then return end
	local since = os.clock() - math.max(aa.fightAt or 0, wb.fightAt or 0)
	if not inArena() then
		if since > 25 then   -- give the trip in time to land first
			aa.fought, wb.fought, aa.overAt = false, false, nil
			hold(8)
		end
		return
	end
	local back = (aa.fought and e.aaBack) or (wb.fought and e.wbBack)
	local reward = rewardUi()
	local rewardUp = reward and reward.Visible
	local fightLive = RS:GetAttribute("StormOpen") == true or RS:GetAttribute("StormState") == "fight" or (aaNow() and aaNow().boss ~= nil)
	if rewardUp or not fightLive then
		aa.overAt = aa.overAt or os.clock()
		local cards = rewardUp and reward:FindFirstChild("Cards")
		local pickPending = cards and cards.Visible and cards:FindFirstChild("Timer") and cards.Timer.Visible
		local waitFor = pickPending and 45 or 15
		if back and os.clock() - aa.overAt > waitFor and ready("arenaBack", 10) then
			pcall(function() StormUi.toCamp() end)
			log("บอสจบ → กลับไปทำต่อ")
		end
	else
		aa.overAt = nil
	end
end

-- ------------------------------------------------------------------ Boss dodge (World Boss / Admin Boss arena)
-- Every boss attack is announced on Remotes.Evt as ("Tele", {move, kind, x, z, r | x2, z2, w, dur, last}) before
-- it lands (Client.StormFx / WinterBossFx draw them): kind "circle" = disc of radius r at (x, z), "line" = strip of
-- width w from (x, z) to (x2, z2), "safe" = a whiteout shelter (FrostWhiteout: everyone OUTSIDE every shelter
-- is hit when the fuse runs out), "pose"/"roar" = animation only. StormField keeps burning `last` s after it lands.
-- While we're in the arena: float over a ring around the boss inside bow range (like the stage hover), pick the
-- spot no live telegraph covers, and drop into the nearest shelter for a whiteout.
local dodge = {hz = {}, safe = {}, at = nil, ground = nil, conn = nil, evConn = nil}
local DODGE_PAD = 4
local function onTeleEvt(t)
	if type(t) ~= "table" or not (tonumber(t.x) and tonumber(t.z)) then return end
	local now = os.clock()
	local dur = tonumber(t.dur) or 1
	if t.kind == "safe" then
		dodge.safe[#dodge.safe + 1] = {x = t.x, z = t.z, r = tonumber(t.r) or 9, untilT = now + dur + 0.6}
	elseif t.kind == "circle" then
		dodge.hz[#dodge.hz + 1] = {kind = "circle", x = t.x, z = t.z, r = tonumber(t.r) or 8,
			untilT = now + dur + 0.5 + (tonumber(t.last) or 0)}
	elseif t.kind == "line" and tonumber(t.x2) and tonumber(t.z2) then
		dodge.hz[#dodge.hz + 1] = {kind = "line", x = t.x, z = t.z, x2 = t.x2, z2 = t.z2, w = tonumber(t.w) or 10,
			untilT = now + dur + 0.5 + (tonumber(t.last) or 0)}
	end
end
pcall(function()
	dodge.evConn = RS.Remotes.Evt.OnClientEvent:Connect(function(name, data)
		if name == "Tele" and alive() then pcall(onTeleEvt, data) end
	end)
end)
local function segDist(px, pz, h)
	local ax, az, bx, bz = h.x, h.z, h.x2, h.z2
	local dx, dz = bx - ax, bz - az
	local len2 = dx * dx + dz * dz
	local u = len2 > 0 and math.clamp(((px - ax) * dx + (pz - az) * dz) / len2, 0, 1) or 0
	local cx, cz = ax + dx * u, az + dz * u
	return math.sqrt((px - cx) ^ 2 + (pz - cz) ^ 2)
end
local function dangerAt(px, pz)
	local pen = 0
	for _, h in ipairs(dodge.hz) do
		local inside
		if h.kind == "circle" then
			inside = h.r + DODGE_PAD - math.sqrt((px - h.x) ^ 2 + (pz - h.z) ^ 2)
		else
			inside = h.w / 2 + DODGE_PAD - segDist(px, pz, h)
		end
		if inside > 0 then pen += 1000 + inside * 20 end
	end
	return pen
end
local function arenaBoss()
	local best
	for _, m in ipairs(liveMobs()) do
		local rad = type(m.def) == "table" and tonumber(m.def.radius) or 0
		if m.boss or (not best or rad > best.rad) then
			best = {x = m.x, z = m.z, rad = rad}
			if m.boss then break end
		end
	end
	if best then return best end
	local c = RS:GetAttribute("StormArena")
	return typeof(c) == "Vector3" and {x = c.X, z = c.Z, rad = 0} or nil
end
local function dodgeTick()
	local now = os.clock()
	for i = #dodge.hz, 1, -1 do if dodge.hz[i].untilT < now then table.remove(dodge.hz, i) end end
	for i = #dodge.safe, 1, -1 do if dodge.safe[i].untilT < now then table.remove(dodge.safe, i) end end
	local reward = rewardUi()
	local char = plr.Character
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	local hrp = char and char:FindFirstChild("HumanoidRootPart")
	if not (e.wbDodge and inArena() and hrp and hum and hum.Health > 0) or (reward and reward.Visible) then
		dodge.at = nil
		if not inArena() then dodge.ground = nil; table.clear(dodge.hz); table.clear(dodge.safe) end
		return
	end
	local p = hrp.Position
	-- only once the archer is physically in the arena: inArena() turns true at the gate while the game is still
	-- carrying us there (gather), and gliding toward the arena from a stage 8000 studs away fights that trip
	local c = RS:GetAttribute("StormArena")
	if typeof(c) ~= "Vector3" or (Vector2.new(p.X, p.Z) - Vector2.new(c.X, c.Z)).Magnitude > 300 or math.abs(p.Y - c.Y) > 120 then
		dodge.at, dodge.ground = nil, nil
		return
	end
	if not dodge.at and hum.FloorMaterial ~= Enum.Material.Air then dodge.ground = p.Y end
	local groundY = dodge.ground or c.Y + 1.5
	local boss = arenaBoss()
	if not boss then dodge.at = nil return end
	local lookAt = Vector3.new(boss.x, groundY, boss.z)
	-- whiteout: the nearest shelter, standing on the floor inside it
	if #dodge.safe > 0 then
		local best, bd
		for _, s in ipairs(dodge.safe) do
			local d = (Vector2.new(s.x, s.z) - Vector2.new(p.X, p.Z)).Magnitude
			if not bd or d < bd then best, bd = s, d end
		end
		local at = Vector3.new(best.x, groundY, best.z)
		dodge.at = CFrame.lookAt(at, Vector3.new(lookAt.X, at.Y, lookAt.Z))
		return
	end
	-- ring around the boss: outside its body/contact + stomp, inside bow range
	local run = fightRun()
	local range = run and run.stats and tonumber(run.stats.range) or 40
	local minR = math.max(26, (boss.rad or 0) + 10)
	local ideal = math.clamp(range * 0.7, minR, math.max(minR, range - 6))
	local alt = e.wbHover and (tonumber(e.hoverAlt) or 25) or 0
	local function score(x, z)
		local dBoss = (Vector2.new(x, z) - Vector2.new(boss.x, boss.z)).Magnitude
		local band = dBoss < minR and (minR - dBoss) * 40 or dBoss > range - 4 and (dBoss - (range - 4)) * 40 or 0
		return dangerAt(x, z) + band + math.abs(dBoss - ideal) * 0.6
			+ (Vector2.new(x, z) - Vector2.new(p.X, p.Z)).Magnitude * 0.12
	end
	local curScore = score(p.X, p.Z)
	local bx, bz, bs = p.X, p.Z, curScore
	for _, rr in ipairs({ideal, ideal - 6, ideal + 5}) do
		for k = 0, 23 do
			local a = k / 24 * math.pi * 2
			local x, z = boss.x + math.cos(a) * rr, boss.z + math.sin(a) * rr
			local sc = score(x, z)
			if sc < bs then bx, bz, bs = x, z, sc end
		end
	end
	if dodge.at and bs > curScore - 3 then bx, bz = p.X, p.Z end   -- hold still unless it's clearly better
	local at = Vector3.new(bx, groundY + alt, bz)
	dodge.at = CFrame.lookAt(at, Vector3.new(lookAt.X, at.Y, lookAt.Z))
end
dodge.conn = RunService.Heartbeat:Connect(function(dt)
	if not alive() then
		pcall(function() dodge.conn:Disconnect() end)
		pcall(function() dodge.evConn:Disconnect() end)
		return
	end
	pcall(dodgeTick)
	if not dodge.at then return end
	local hrp = plr.Character and plr.Character:FindFirstChild("HumanoidRootPart")
	if not hrp then return end
	-- glide there fast enough to clear any fuse (≥ 0.85 s) but without a single huge jump
	local from = hrp.Position
	local to = dodge.at.Position
	local step = math.min((to - from).Magnitude, 90 * dt)
	local pos = (to - from).Magnitude > 0.05 and from + (to - from).Unit * step or to
	hrp.AssemblyLinearVelocity = Vector3.zero
	hrp.CFrame = CFrame.new(pos) * (dodge.at - dodge.at.Position)
end)

-- ------------------------------------------------------------------ busy watchdog
-- 2026-12-10 Admin Abuse: after the Admin Spire the game's flags (AscentUi.isAdmin/isClimbing, StormUi.inArena)
-- stayed on with the archer frozen in the Spire from 09:02 to 15:03, so busy() blocked Auto Farm/Train for 6 h.
-- If we're held "busy" by those flags while no Spire/boss phase is live (or longer than any phase lasts) and
-- the archer hasn't moved, leave the way the Back button does (Main's back = RaidUi.back), warp to camp as a
-- fallback, and stop trusting the flags until they clear by themselves.
local RaidUi = opt(function() return require(Client.RaidUi) end)
local bw = {since = nil, pos = nil, movedAt = 0, tries = 0, nextTry = 0}
local function bwTick()
	local flags = climbing() or inArena()
	if not flags then
		if staleFlags then log("ธงค้างของเกมหายแล้ว → กลับมาทำงานปกติ") end
		staleFlags = false
		bw.since, bw.pos, bw.tries = nil, nil, 0
		return
	end
	if staleFlags then return end
	local isAdmin = false
	pcall(function() isAdmin = AscentUi.isAdmin() end)
	if not (aa.climbed or aa.fought or wb.fought or isAdmin) then return end   -- a climb/fight the player started: leave it alone
	local now = os.clock()
	bw.since = bw.since or now
	local hrp = plr.Character and plr.Character:FindFirstChild("HumanoidRootPart")
	if hrp then
		if not bw.pos or (hrp.Position - bw.pos).Magnitude > 4 then bw.pos, bw.movedAt = hrp.Position, now end
	end
	local at = aaNow()
	local phaseLive = at and (at.portal ~= nil or at.boss ~= nil) or ((RS:GetAttribute("StormOpen") == true or RS:GetAttribute("StormState") == "fight") and (aa.fought or wb.fought))
	local still = now - bw.movedAt
	local busyFor = now - bw.since
	local run = fightRun()
	local fightingNow = run and run.fighting and #liveMobs() > 0
	local stuckNow = not fightingNow and ((not phaseLive and still >= 90 and busyFor >= 90) or (busyFor >= 15 * 60 and still >= 90))
	if not stuckNow or now < bw.nextTry then return end
	local whereNow = "other"
	pcall(function() whereNow = AF.where() end)
	if whereNow == "camp" or whereNow == "stages" then
		-- already out (Back here would start a stage run): only the flags are stale
		staleFlags, holdUntil = true, 0
		log("ออกมาแล้วแต่ธง Spire/อารีน่าของเกมค้าง → ไม่สนธงนี้ กลับไป Auto Train/Farm ต่อ")
		return
	end
	bw.tries += 1
	bw.nextTry = now + 45
	log(("ค้างใน Spire/อารีน่า %d นาที (เฟสจบแล้ว) → ออกเอง ครั้งที่ %d"):format(math.floor(busyFor / 60), bw.tries))
	aa.resultsAt, aa.overAt = nil, nil
	pcall(function() if inArena() then StormUi.toCamp() end end)
	pcall(function() RaidUi.back() end)
	task.delay(4, function()
		if not alive() then return end
		local where = "other"
		pcall(function() where = AF.where() end)
		if where ~= "camp" and where ~= "stages" and Combat then pcall(Combat.warp, 0) end
	end)
	if bw.tries >= 2 and not staleFlags then
		staleFlags = true
		holdUntil = 0
		log("ธงของเกมยังค้าง → ไม่สนธงนี้แล้ว กลับไป Auto Train/Farm ต่อ")
	end
end

local function aaStatus()
	if not Events then return "-" end
	local at = aaNow()
	if at then
		if at.boss then return "Admin Boss" end
		if at.vote then return "กำลังโหวต" end
		if at.portal then return "Admin Spire เปิด" end
		if type(at.weather) == "table" and at.weather.kind == "admin" then return "ADMIN Weather" end
		return "กำลังจัด"
	end
	local ok, nx = pcall(Events.aaNext, Events.now())
	if ok and type(nx) == "number" then
		local s = math.max(0, math.floor(nx - Events.now()))
		return ("อีก %d:%02d:%02d"):format(s // 3600, s % 3600 // 60, s % 60)
	end
	return "-"
end

-- the run's plan in local time: the live run, else the next one
local STEP_TH = {portal = "Admin Spire เปิด", vote = "โหวต Boost", weather = "Weather", boss = "Admin Boss", crate = "Admin Crate (ทุกคน)"}
local function aaPlan()
	if not (Events and AAmod) then return "-" end
	local now = Events.now()
	local run = opt(function() return AAmod.at(now) end)
	if type(run) ~= "table" or type(run.run) ~= "table" then
		local nx = opt(function() return Events.aaNext(now) end)
		run = nx and opt(function() return AAmod.at(nx + 5) end)
	end
	if type(run) ~= "table" or type(run.run) ~= "table" or type(run.def) ~= "table" then return "-" end
	local t0, out, n = run.run.startsAt or 0, {}, 0
	for _, st in ipairs(run.def.steps or {}) do
		local name = type(st) == "table" and STEP_TH[st.what]
		if name and not (st.what == "weather" and st.kind ~= "admin") then
			if st.what == "vote" then n += 1; name = ("โหวตรอบ %d → %s"):format(n, BOOST_TH[n >= 2 and e.vote2 or e.vote1] or "-") end
			if st.what == "weather" then name = "ADMIN Weather (ของ Admin ดรอป)" end
			out[#out + 1] = (now >= t0 + st.at and "✓ " or "  ") .. os.date("%H:%M", t0 + st.at) .. "  " .. name
		end
	end
	local pots = {}
	for _, k in ipairs(e.aaPotions) do pots[#pots + 1] = k end
	out[#out + 1] = "ยา: " .. (#pots > 0 and table.concat(pots, ", ") .. (e.aaPotWhen == "all" and " (ตลอดงาน)" or " (ช่วง ADMIN Weather)") or "ไม่ใช้")
	return table.concat(out, "\n")
end

-- push mode: the game's Auto Farm goal (Shared.AutoFarm.goal) only walks past the furthest stage when our damage
-- meets the next stage's door (stages[i].shown), and otherwise travels back down: entering 46 with less damage
-- than its door sent us straight back to 45. Hovering, the door number doesn't matter, so in push mode the goal
-- is the stage after the furthest one reached (stages[i].reached, live; profile.furthest lags), inside the
-- world we're in. A defeat still caps it the game's way (AutoFarm.defeat → capped): then the game decides.
-- Combat calls AutoFarm.goal through the module table, so wrapping the field is enough; the original is kept in
-- getgenv so a reload never wraps a wrapper.
local AFS = opt(function() return require(RS.Shared.AutoFarm) end)
if AFS and type(AFS.goal) == "function" then
	local G0 = getgenv()
	G0.__BOWF_AFGOAL = G0.__BOWF_AFGOAL or AFS.goal
	local origGoal = G0.__BOWF_AFGOAL
	AFS.goal = function(state, stages, dmg, furthest, rebirths, first, ...)
		if alive() and e.farm and e.farmPush and type(stages) == "table" and Dungeon then
			local ok, target = pcall(function()
				local p = State.profile or {}
				local wFirst, wLast = Dungeon.worldStages(tonumber(p.world2At) or 1)
				if type(state) == "table" and AFS.capped(state, dmg, rebirths) then return nil end
				local top = math.min(tonumber(furthest) or 0, wLast)
				for i = wFirst, wLast do
					if type(stages[i]) == "table" and stages[i].reached and i > top then top = i end
				end
				if top < wFirst then return nil end
				local nxt = math.min(top + 1, wLast, #stages)
				if type(stages[nxt]) == "table" and not stages[nxt].locked then return nxt end
				return top
			end)
			if ok and type(target) == "number" then return target end
		end
		return origGoal(state, stages, dmg, furthest, rebirths, first, ...)
	end
end

-- weather potions: while a picked farm weather (e.farmMuts) is up, keep the picked potions running (resume a
-- paused one first, drink a new one only when none is left); when it ends, pause them so the time left waits
-- for the next one. Admin Abuse runs its own potions, so hands off while a run is live.
local function wxPotTick(p)
	if not e.wxPot then return end
	local kinds = type(e.wxPots) == "table" and e.wxPots or {}
	if #kinds == 0 then return end
	if e.admin and aaNow() then return end
	local on = farmMutOk()
	if on == nil then return end   -- no weather picked: nothing to follow
	for _, kind in ipairs(kinds) do
		local st = potState(p, kind)
		if on then
			if st == "paused" then
				if ready("wxPot" .. kind, 4) and send("PotionPause", kind) then log(("สภาพอากาศมา → เล่นยา %s ต่อ"):format(POT_LABEL[kind] or kind)) end
			elseif st == "none" and potHeld(p, kind) > 0 then
				-- one bottle per minute at most: the boost shows up in the profile a moment after drinking
				if ready("wxPot" .. kind, 6) and ready("wxDrink" .. kind, 60) and drinkPot(kind) then log(("สภาพอากาศมา → ใช้ยา %s (เหลือ %d)"):format(POT_LABEL[kind] or kind, potHeld(p, kind) - 1)) end
			end
		elseif st == "running" and ready("wxPot" .. kind, 4) and send("PotionPause", kind) then
			log(("สภาพอากาศหมด → หยุดยา %s ไว้"):format(POT_LABEL[kind] or kind))
		end
	end
end

-- ------------------------------------------------------------------ Auto Raid
-- RaidUi.go = RaidUi.farmOff() then Cmd("Start", "beginner", "raid", level); a party of 2+ starts from its
-- leader with Cmd("Raid", "partyGo", level). Cmd("Raid", "info") answers Evt("Raid", {phase = "menu", opened,
-- best, members, leader, why}). A run sends phase start / room / cleared / end {win, why (fell / time / brazier /
-- left / noshow), rooms, level, newBest, opened, shards, pet}; the results' Back button is RaidUi.leave (camp).
-- Rooms: Outer Wall (7 waves), Courtyard (keep them off the Brazier 60 s), Crypt (4 tombs), Boss Hall
-- (Warlord + War Banner); between rooms the open gate pulls you on by itself after ~15 s.
local raid = {info = nil, infoAt = -1e9, endedAt = -1e9, startAt = -1e9, leaveAt = nil, fails = {}, failsAt = 0,
	runs = 0, wins = 0, last = nil, level = nil}
local RAID_MODES = {
	{key = "climb", label = "ไต่ระดับ (ผ่านแล้วขึ้น · แพ้ 2 ครั้งกลับไปเล่นระดับที่ผ่าน)"},
	{key = "best", label = "ระดับสูงสุดที่เคยผ่าน"},
	{key = "top", label = "ระดับสูงสุดที่เปิด"},
	{key = "custom", label = "กำหนดเอง"},
}
local RAID_WHY = {fell = "ตาย", time = "หมดเวลา", brazier = "ไฟ Brazier ดับ", left = "ออกเอง", noshow = "เข้าไม่ได้"}
local function raidLevel()
	local i = raid.info
	if type(i) ~= "table" then return nil end
	local opened = math.max(1, tonumber(i.opened) or 1)
	local best = math.max(0, tonumber(i.best) or 0)
	local m, lv = e.raidMode, nil
	if m == "top" then lv = opened
	elseif m == "best" then lv = math.max(1, best)
	elseif m == "custom" then lv = tonumber(e.raidLevel) or 1
	else
		lv = best + 1
		if (raid.fails[lv] or 0) >= 2 then lv = math.max(1, best) end
	end
	return math.clamp(math.floor(lv), 1, opened)
end
pcall(function()
	raid.conn = RS.Remotes.Evt.OnClientEvent:Connect(function(name, d)
		if not alive() then pcall(function() raid.conn:Disconnect() end) return end
		if name ~= "Raid" or type(d) ~= "table" then return end
		local ph = d.phase
		if raidRun.active then raidRun.at = os.clock() end
		if ph == "menu" then
			raid.info, raid.infoAt = d, os.clock()
		elseif ph == "start" then
			raidRun.active, raidRun.at = true, os.clock()
		elseif ph == "refused" then
			raid.startAt = os.clock() + 30   -- back off a while
			if e.raid then log("Raid: เข้าไม่ได้ (" .. tostring(d.why) .. ")") end
		elseif ph == "end" then
			raidRun.active = false
			if os.clock() - raid.endedAt < 10 then return end   -- the server sends "end" twice
			raid.endedAt = os.clock()
			raid.runs += 1
			local lv = tonumber(d.level)
			if d.win then
				raid.wins += 1
				if lv then raid.fails[lv] = nil end
			elseif lv and d.why ~= "left" then
				raid.fails[lv] = (raid.fails[lv] or 0) + 1
			end
			if type(raid.info) == "table" then
				if d.win and lv and lv > (tonumber(raid.info.best) or 0) then raid.info.best = lv end
				if tonumber(d.opened) then raid.info.opened = math.max(tonumber(raid.info.opened) or 1, tonumber(d.opened)) end
			end
			raid.last = d.win and ("ผ่าน ระดับ %s (+%s Shards%s)"):format(tostring(d.level), tostring(d.shards or 0), d.pet and (" · ได้สัตว์ " .. tostring(d.pet)) or "")
				or ("แพ้ ระดับ %s · %s · ผ่าน %s/4 ห้อง"):format(tostring(d.level), RAID_WHY[d.why] or tostring(d.why), tostring(d.rooms or 0))
			if e.raid then
				log("Raid: " .. raid.last)
				raid.leaveAt = os.clock() + 4
				pauseFarm(12)
			end
		end
	end)
end)
local function raidTick()
	local now = os.clock()
	if raid.leaveAt and now >= raid.leaveAt then
		raid.leaveAt = nil
		local over = false
		pcall(function() over = RaidUi.over() end)
		if e.raid and over then
			-- Back = toCamp + homeToPortal (that one moves us once more on the next "Room" event): give the trip
			-- home time to finish, a Start sent in the middle of it never turned into a run
			pcall(RaidUi.leave)
			raid.leftAt = now
			pauseFarm(8)
		end
		return
	end
	if not e.raid or not RaidUi then return end
	if now - raid.failsAt > 1800 then raid.fails, raid.failsAt = {}, now end   -- retry the harder level now and then
	if busy() or raidRun.active or raid.leaveAt then return end
	if now - raid.endedAt < 6 or now - (raid.leftAt or -1e9) < 15 or now < raid.startAt + 25 then return end
	local where = "other"
	pcall(function() where = AF.where() end)
	if where ~= "camp" and where ~= "stages" then return end
	-- other jobs go first: Admin Abuse, the World Boss (also one opening within 6 min), a ready Rebirth
	if e.admin and aaNow() then return end
	if RS:GetAttribute("StormOpen") == true or wb.going then return end
	if e.worldBoss then
		local nx = wbNextIn()
		if nx and nx < 360 then return end
	end
	local p = State.profile
	if e.rebirth and type(p) == "table" and rebirthReady(p) then return end
	if e.raidWhen == "idle" and farmMutOk() == true then return end
	if now - raid.infoAt > 60 then
		if ready("raidInfo", 15) then send("Raid", "info") end
		return
	end
	local i = raid.info
	if type(i) ~= "table" or i.why == "locked" or i.why == "off" then return end
	local lv = raidLevel()
	if not lv then return end
	local party = type(i.members) == "table" and #i.members or 0
	if party >= 2 and not i.leader then return end   -- the party's leader starts it
	pauseFarm(20); hold(12)
	pcall(function() if RaidUi.farmOff then RaidUi.farmOff() end end)
	raid.startAt, raid.level = now, lv
	local ok = party >= 2 and send("Raid", "partyGo", lv) or send("Start", "beginner", "raid", lv)
	if ok then log(("Raid: เริ่มระดับ %d%s"):format(lv, party >= 2 and " (ปาร์ตี้)" or "")) end
end

-- the game's Auto Click: GroupUi keeps its on/off in the first upvalue of GroupUi.autoClicking (the HUD button
-- just flips it; group members only). Its own pace (Config.Community.autoClickPace) is untouched.
local GroupUi = opt(function() return require(Client.GroupUi) end)
local function clickTick()
	if not e.autoClick or not GroupUi or type(GroupUi.autoClicking) ~= "function" then return end
	if plr:GetAttribute("GroupMember") ~= true then return end
	if debug.getupvalue(GroupUi.autoClicking, 1) ~= false then return end
	debug.setupvalue(GroupUi.autoClicking, 1, true)
	pcall(function()
		local btn = plr.PlayerGui.UI_HUD.Canvas.Safe.Bottom:FindFirstChild("AutoClick") or plr.PlayerGui.UI_HUD.Canvas.Safe.Stats.AutoClick
		btn.OnOff.Text = "ON"
	end)
	if ready("autoClickLog", 30) then log("เปิด Auto Click ของเกมให้แล้ว") end
end

-- ------------------------------------------------------------------ main loop
task.spawn(function()
	while alive() do
		local p, L = State.profile, State.live
		if type(p) == "table" then
			pcall(farmTick)
			pcall(clickTick)
			pcall(wxPotTick, p)
			do
				local okR, errR = pcall(raidTick)
				if not okR and ready("raidErr", 30) then log("Raid error: " .. tostring(errR)) end
			end
			pcall(rebirthTick, p)
			pcall(bowTick, p)
			pcall(armourTick, p)
			pcall(rewardsTick, L)
			pcall(seasonTick, State.season)
			pcall(upgradeTick, p)
			pcall(sellTick, p)
			pcall(potionTick, p)
			do
				local okE, errE = pcall(eggs.tick, State.pets, p)
				if not okE and ready("eggErr", 30) then log("Auto Open Egg error: " .. tostring(errE)) end
			end
		end
		local okA, errA = pcall(aaTick)
		if not okA and ready("aaErr", 30) then log("Admin Abuse error: " .. tostring(errA)) end
		for _, f in ipairs({wbTick, cardTick, arenaTick}) do
			local okB, errB = pcall(f)
			if not okB and ready("wbErr", 30) then log("World Boss error: " .. tostring(errB)) end
		end
		local okW, errW = pcall(bwTick)
		if not okW and ready("bwErr", 30) then log("watchdog error: " .. tostring(errW)) end
		task.wait(0.5)
	end
end)

-- anti-AFK: Roblox kicks after 20 min idle
local idleConn = plr.Idled:Connect(function()
	if not alive() or not e.antiAfk then return end
	pcall(function()
		local VU = game:GetService("VirtualUser")
		VU:CaptureController()
		VU:ClickButton2(Vector2.new())
	end)
end)

-- auto reconnect: kicked / lost connection -> keep rejoining, this script is queued to run again after the hop
local SELF = "BowForge/bow_forge.lua"
local rejoining, teleporting = false, false
pcall(function()
	plr.OnTeleport:Connect(function(state) teleporting = state ~= Enum.TeleportState.Failed end)
end)
local function rejoin(msg)
	if rejoining or not alive() or not e.autoRejoin then return end
	local low = tostring(msg or ""):lower()
	if teleporting or low:find("clientinitiated") or low:find("teleport") then return end
	if low:find("banned") or low:find("cheating") or low:find("ban ") then log("ถูกเตะ (แบน) ไม่เข้าใหม่: " .. tostring(msg)) return end
	if low:find("same account") or low:find("different device") or low:find("another device") then log("มีคนล็อกอินที่อื่น ไม่เข้าใหม่") return end
	rejoining = true
	log("หลุด: " .. tostring(msg) .. " → กำลังเข้าใหม่")
	local qot = queue_on_teleport or queueonteleport or (syn and syn.queue_on_teleport)
	if qot and isfile and isfile(SELF) then pcall(qot, ('loadstring(readfile("%s"))()'):format(SELF)) end
	local TPS = game:GetService("TeleportService")
	local place, job = game.PlaceId, game.JobId
	task.spawn(function()
		task.wait(3)
		local n = 0
		while e.autoRejoin and not teleporting do
			n += 1
			pcall(function()
				if n <= 2 and job ~= "" then TPS:TeleportToPlaceInstance(place, job, plr) else TPS:Teleport(place, plr) end
			end)
			task.wait(n <= 5 and 10 or 30)
		end
		rejoining = false
	end)
end
pcall(function()
	game:GetService("GuiService").ErrorMessageChanged:Connect(function(msg) if msg ~= "" then rejoin(msg) end end)
end)
pcall(function()
	game:GetService("CoreGui").RobloxPromptGui.promptOverlay.ChildAdded:Connect(function(c)
		if c.Name == "ErrorPrompt" then task.wait(1); rejoin(game:GetService("GuiService"):GetErrorMessage()) end
	end)
end)

-- ---------------------------------------------------------------------- UI
local okL, Lib = pcall(function()
	return loadstring(game:HttpGet("https://github.com/biggaboy212/Maclib/releases/latest/download/maclib.txt"))()
end)
if not okL or not Lib then warn("[BowForge] MacLib failed: " .. tostring(Lib)) return end
if not alive() then return end
local Win = Lib:Window({Title = "+1 Bow Forge", Subtitle = "Farm · Rebirth · Upgrade · Pets", DragStyle = 1, ShowUserInfo = true, AcrylicBlur = false})
getgenv().__BOWFW = Win
local TG = Win:TabGroup()
local Tab = TG:Tab({Name = "หลัก", Image = "rbxassetid://10723346959"})
local AATab = TG:Tab({Name = "Admin Abuse", Image = "rbxassetid://10723407389"})
local WBTab = TG:Tab({Name = "Auto World Boss", Image = "rbxassetid://10734943902"})
local RaidTab = TG:Tab({Name = "Auto Raid", Image = "rbxassetid://10723407389"})
eggs.tab = TG:Tab({Name = "Auto Open Egg", Image = "rbxassetid://10723346959"})
local SetTab = TG:Tab({Name = "ตั้งค่า", Image = "rbxassetid://10734950309"})
local function setText(lbl, txt) pcall(function() lbl:UpdateName(txt) end) end
-- MacLib single dropdowns take Default as the option's INDEX (a label string shows nothing selected)
local function pickIndex(options, label, fallback) return table.find(options, label) or fallback end
-- MacLib bug: while building a single dropdown, every option added after the default runs Toggle(opt, false),
-- which resets Selected = {} -> the header reads "Name..." although the saved value is fine. Re-draw it.
local function single(section, settings, flag)
	local dd = section:Dropdown(settings, flag)
	local label = settings.Options[settings.Default]
	if label then pcall(function() dd:UpdateName(settings.Name .. " • " .. label) end) end
	return dd
end

-- multi dropdown over MUT_TIERS that stores a list of tier keys in e[key]
local function mutMulti(section, name, key, flag, list)
	local labels, keyOf, def = {}, {}, {}
	for _, x in ipairs(list or MUT_TIERS) do
		labels[#labels + 1] = x.label; keyOf[x.label] = x.tier
		if table.find(type(e[key]) == "table" and e[key] or {}, x.tier) then def[#def + 1] = x.label end
	end
	section:Dropdown({Name = name, Multi = true, Required = false, Search = #labels > 20, Options = labels, Default = def,
		Callback = function(v)
			local on = {}
			for k, x in pairs(type(v) == "table" and v or {}) do
				local label = type(k) == "number" and x or (x and k)
				if type(label) == "string" and keyOf[label] then on[#on + 1] = keyOf[label] end
			end
			e[key] = on; sv()
		end}, flag)
end

local A = Tab:Section({Side = "Left"})
A:Header({Text = "Auto"})
A:Toggle({Name = "Auto Farm (คุม Auto Farm ของเกม)", Default = e.farm, Callback = function(v)
	e.farm = v; sv()
	if not v then pcall(function() if AF.on() then AF.stop("leave") end end) end
end}, "BFFarm")
-- farm stage: the game's own setting (Settings → Auto Farm start; Cmd "FarmStage", n, 0 = auto: the highest
-- stage your damage meets), kept in profile.farmStage on the server. It only counts inside the world you're at
-- (profile.world2At; Dungeon.WORLDS: W1 1-30, W2 31-54, W3 55-78), so a stage in another world first sails
-- there: Cmd "Sail", w (WorldsUi: open once furthest ≥ the previous world's last stage and Soon.opens(w) has
-- passed; all three camps are in this same place, no teleport).
local Soon = opt(function() return require(RS.Shared.Soon) end)
local function worldOfStage(n)
	if not Dungeon then return 1 end
	local ok, w = pcall(Dungeon.worldOf, n)
	return ok and tonumber(w) or 1
end
local function canSail(w)
	local p = State.profile
	if not (p and Dungeon) then return false, "ยังโหลดโปรไฟล์ไม่เสร็จ" end
	if w <= 1 then return true end
	local okO, opens = pcall(function() return Soon.opens(w) end)
	if okO and type(opens) == "number" and opens > (Events and Events.now() or 0) then return false, "โลก " .. w .. " ยังไม่เปิด" end
	local _, prevLast = Dungeon.worldStages(w - 1)
	if (tonumber(p.furthest) or 0) < prevLast then
		return false, ("ต้องผ่านด่าน %d ก่อนถึงจะไปโลก %d ได้"):format(prevLast, w)
	end
	return true
end
local sailing = false
local function goFarmStage(w, n)   -- n = 0: auto inside world w
	if sailing then log("กำลังย้ายโลกอยู่ รอแป๊บ") return end
	local p = State.profile
	if not p then return end
	if n > 0 and n > (tonumber(p.furthest) or 0) then
		log(("ยังไปไม่ถึงด่าน %d (ไกลสุดตอนนี้ด่าน %s) → ไม่เปลี่ยน"):format(n, tostring(p.furthest)))
		return
	end
	local function setStage()
		local prof = State.profile
		if not prof then return end
		prof.farmStage = n ~= 0 and n or nil
		if send("FarmStage", n) then
			log(n == 0 and ("ด่านฟาม: อัตโนมัติ (โลก %d)"):format(w) or ("ด่านฟาม: %d (โลก %d)"):format(n, w))
		end
	end
	if (tonumber(p.world2At) or 1) == w then setStage() return end
	local ok, why = canSail(w)
	if not ok then log("ไปโลก " .. w .. " ไม่ได้: " .. tostring(why)) return end
	sailing = true
	task.spawn(function()
		hold(25)
		pcall(function() if AF.on() then AF.stop("leave") end end)
		local where = "other"
		pcall(function() where = AF.where() end)
		if where == "stages" and Combat then pcall(Combat.warp, 0); task.wait(4) end
		log(("ย้ายไปโลก %d (นั่งเรือ)"):format(w))
		send("Sail", w)
		local t0 = os.clock()
		while alive() and os.clock() - t0 < 20 and (tonumber((State.profile or {}).world2At) or 1) ~= w do task.wait(0.5) end
		if (tonumber((State.profile or {}).world2At) or 1) == w then
			task.wait(2)
			setStage()
		else
			log(("ย้ายไปโลก %d ไม่สำเร็จ (เซิร์ฟไม่ตอบ)"):format(w))
		end
		holdUntil = 0
		sailing = false
	end)
end
do
	local run = fightRun()
	local stages = run and type(run.stages) == "table" and run.stages or {}
	local function short(n)
		n = tonumber(n) or 0
		for _, u in ipairs({{1e33, "Dc"}, {1e30, "No"}, {1e27, "Oc"}, {1e24, "Sp"}, {1e21, "Sx"}, {1e18, "Qi"},
			{1e15, "Qa"}, {1e12, "T"}, {1e9, "B"}, {1e6, "M"}, {1e3, "K"}}) do
			if n >= u[1] then return ("%.3g%s"):format(n / u[1], u[2]) end
		end
		return tostring(math.floor(n))
	end
	local p = State.profile or {}
	local hereW = tonumber(p.world2At) or 1
	local lastW = Dungeon and tonumber(Dungeon.LAST_WORLD) or 3
	local AUTO_HERE = "อัตโนมัติ (โลกที่อยู่ตอนนี้ · ด่านสูงสุดที่ไหว)"
	local PUSH = "ดันด่าน (ไปด่านถัดจากไกลสุดเรื่อยๆ · ใช้คู่กับลอย)"
	local options, pick = {AUTO_HERE, PUSH}, {[AUTO_HERE] = {w = 0, n = 0}, [PUSH] = {push = true}}
	for w = 1, lastW do
		local a = ("โลก %d · อัตโนมัติ"):format(w)
		options[#options + 1] = a
		pick[a] = {w = w, n = 0}
	end
	for w = 1, lastW do
		local first, last = w == 1 and 1 or 31, w == 1 and 30 or 54
		if Dungeon then pcall(function() first, last = Dungeon.worldStages(w) end) end
		for i = first, last do
			local st = stages[i]
			local label = ("W%d · %d %s (%s)"):format(w, i, st and st.name or "?", short(st and (st.shown or st.rec)))
			options[#options + 1] = label
			pick[label] = {w = w, n = i}
		end
	end
	local cur = tonumber(p.farmStage) or 0
	local def = 1
	if e.farmPush then def = 2
	elseif cur > 0 then
		for idx, label in ipairs(options) do if pick[label].n == cur then def = idx end end
	end
	local building = true   -- MacLib may poke options while it builds the list: never send then
	single(A, {Name = "ด่านที่ฟาม (โลก 1-3)", Options = options, Default = def, Callback = function(v)
		if building then return end
		local x = pick[v]
		if not x then return end
		if x.push then
			e.farmPush = true; sv()
			log("ด่านฟาม: ดันด่าน (ไปด่านไกลสุดเรื่อยๆ)")
			return
		end
		if e.farmPush then e.farmPush = false; sv() end
		local w = x.w == 0 and (tonumber((State.profile or {}).world2At) or hereW) or x.w
		goFarmStage(w, x.n)
	end}, "BFFarmStage")
	building = false
end
mutMulti(A, "ฟามเฉพาะตอนสภาพอากาศ (ไม่เลือก = ฟามตลอด)", "farmMuts", "BFFarmMuts", FARM_WEATHERS)
local mutLbl = A:Label({Text = "-"})
A:Toggle({Name = "ใช้ยาตอนสภาพอากาศที่เลือกมา (หมดแล้วหยุดยาไว้)", Default = e.wxPot, Callback = function(v) e.wxPot = v; sv() end}, "BFWxPot")
mutMulti(A, "ยาที่ใช้ตอนนั้น", "wxPots", "BFWxPots", {
	{tier = "gain", label = "Damage Potion (2x Damage)"},
	{tier = "luck", label = "Luck Potion (2x Luck)"},
	{tier = "mutation", label = "Mutation Potion"},
})
A:Toggle({Name = "Auto Train (สนามดีสุด · Admin Abuse มาก่อน)", Default = e.train, Callback = function(v)
	e.train = v; sv()
	if not v then train.range = nil end
end}, "BFTrain")
A:Toggle({Name = "ลอยฟามบนหัวมอน (ตอน Auto Farm)", Default = e.hover, Callback = function(v) e.hover = v; sv() end}, "BFHover")
A:Toggle({Name = "ลอยในหอคอย / Raid ด้วย (Spire / Pagoda / Tide / Raid)", Default = e.hoverTower, Callback = function(v) e.hoverTower = v; sv() end}, "BFHoverTower")
A:Slider({Name = "ความสูงที่ลอย", Minimum = 8, Maximum = 40, Default = tonumber(e.hoverAlt) or 25, Precision = 0,
	DisplayMethod = "Value", Suffix = " stud", Callback = function(v) e.hoverAlt = v; sv() end}, "BFHoverAlt")
A:Toggle({Name = "Auto Click (เปิดปุ่ม Auto Click ของเกมค้างไว้)", Default = e.autoClick, Callback = function(v) e.autoClick = v; sv() end}, "BFAutoClick")
A:Toggle({Name = "Auto Skill (ใช้สกิลทุกอันที่พร้อม)", Default = e.autoSkill, Callback = function(v) e.autoSkill = v; sv() end}, "BFAutoSkill")
A:Toggle({Name = "กระเป๋าเต็ม → กลับฝาก แล้ววนกลับมาฟาม", Default = e.autoBank, Callback = function(v) e.autoBank = v; sv() end}, "BFAutoBank")
A:Toggle({Name = "เก็บของทันที (Instant Loot)", Default = e.instantLoot, Callback = function(v) e.instantLoot = v; sv() end}, "BFInstantLoot")
do
	-- Craft.Rarity order (index 1..33); read live so new rarities show up, this list is only the fallback
	local LOOT_RARITIES = {"Common", "Uncommon", "Rare", "Epic", "Legendary", "Mythic", "Eternal", "Secret", "Ancient", "Infinite", "Astral", "Seraphic", "Starborn", "Spirit", "Sacred", "Shadow", "Phantom", "Tempest", "Titan", "Lunar", "Imperial", "Divine", "Relic", "Tidal", "Coral", "Corsair", "Drowned", "Luminous", "Abyssal", "Atlantean", "Leviathan", "Tideborn", "Primordial"}
	if CraftS and type(CraftS.Rarity) == "table" then
		local live = {}
		for name, r in pairs(CraftS.Rarity) do if type(r) == "table" and r.index then live[#live + 1] = {name, r.index} end end
		table.sort(live, function(a, b) return a[2] < b[2] end)
		if #live > 0 then
			LOOT_RARITIES = {}
			for _, x in ipairs(live) do LOOT_RARITIES[#LOOT_RARITIES + 1] = x[1] end
		end
	end
	local ALL = "ทุกระดับ"
	local opts = {ALL}
	for _, r in ipairs(LOOT_RARITIES) do opts[#opts + 1] = r .. " ขึ้นไป" end
	local def = 1
	for i, r in ipairs(LOOT_RARITIES) do if r == e.lootMin then def = i + 1 end end
	single(A, {Name = "เก็บตั้งแต่ระดับ", Options = opts, Default = def, Callback = function(v)
		if v == ALL then e.lootMin = "" else e.lootMin = (type(v) == "string" and v:gsub(" ขึ้นไป$", "")) or "" end
		sv()
	end}, "BFLootMin")
	mutMulti(A, "มิวเทชันที่เก็บเสมอ (ต่อให้ต่ำกว่าระดับ)", "lootMuts", "BFLootMuts")
	A:Toggle({Name = "บินไปเก็บของที่อยู่ไกล (ตอน Auto Farm)", Default = e.lootChase, Callback = function(v) e.lootChase = v; sv() end}, "BFLootChase")
	A:Label({Text = "ถุง/วัตถุดิบเก็บเสมอ (ไม่กินช่อง) · ของที่ไม่ผ่านเงื่อนไขปล่อยทิ้งไว้"})
end
A:Toggle({Name = "Auto Rebirth", Default = e.rebirth, Callback = function(v) e.rebirth = v; sv() end}, "BFRebirth")
A:Toggle({Name = "ใส่ของดีสุดเอง (ธนู + เกราะ)", Default = e.equip, Callback = function(v) e.equip = v; sv() end}, "BFEquip")
A:Toggle({Name = "Auto รับรางวัล (ทุกอย่าง)", Default = e.claim, Callback = function(v) e.claim = v; sv() end}, "BFClaim")
A:Header({Text = "ปั้นตัว"})
A:Toggle({Name = "Auto Upgrade (ซื้ออัปเกรดทุกช่อง)", Default = e.upgrade, Callback = function(v) e.upgrade = v; sv() end}, "BFUpgrade")
A:Toggle({Name = "Auto ขายของ (ตามระดับที่ตั้งไว้)", Default = e.sell, Callback = function(v) e.sell = v; sv() end}, "BFSell")
A:Toggle({Name = "Auto ใช้ยา (ต่อเวลาเองตอนหมด)", Default = e.potion, Callback = function(v) e.potion = v; sv() end}, "BFPotion")
A:Label({Text = "ระดับขาย / ยา / รางวัล ตั้งได้ที่แท็บ ตั้งค่า · ไข่และสัตว์เลี้ยงอยู่แท็บ Auto Open Egg"})

local B = Tab:Section({Side = "Right"})
B:Header({Text = "สถานะ"})
local statLbl = B:Label({Text = "-"})
B:Header({Text = "ล่าสุด"})
local logLbl = B:Label({Text = "-"})

local AL = AATab:Section({Side = "Left"})
AL:Header({Text = "เปิด/ปิด"})
AL:Toggle({Name = "Auto Admin Abuse (สวิตช์หลัก)", Default = e.admin, Callback = function(v) e.admin = v; sv() end}, "BFAdmin")
AL:Toggle({Name = "ไต่ Admin Spire (ได้ Admin Bow)", Default = e.aaSpire, Callback = function(v) e.aaSpire = v; sv() end}, "BFAASpire")
AL:Toggle({Name = "โหวต Boost", Default = e.aaVote, Callback = function(v) e.aaVote = v; sv() end}, "BFAAVote")
AL:Toggle({Name = "เข้า Admin Boss", Default = e.aaBoss, Callback = function(v) e.aaBoss = v; sv() end}, "BFAABoss")
AL:Toggle({Name = "เปิด Auto Farm ตลอดงาน (เก็บของ Admin)", Default = e.aaFarm, Callback = function(v) e.aaFarm = v; sv() end}, "BFAAFarm")
AL:Toggle({Name = "จบ Spire/บอส แล้วกลับไปฟาร์มเอง", Default = e.aaBack, Callback = function(v) e.aaBack = v; sv() end}, "BFAABack")
AL:Header({Text = "โหวต"})
do
	local labels, keyOf, labelOf = {}, {}, {}
	for _, k in ipairs(BOOSTS) do labels[#labels + 1] = BOOST_TH[k]; keyOf[BOOST_TH[k]] = k; labelOf[k] = BOOST_TH[k] end
	single(AL, {Name = "รอบ 1 (ช่วง ADMIN Weather)", Options = labels, Default = pickIndex(labels, labelOf[e.vote1], 1),
		Callback = function(v) if keyOf[v] then e.vote1 = keyOf[v]; sv() end end}, "BFVote1")
	single(AL, {Name = "รอบ 2 (หลังบอส)", Options = labels, Default = pickIndex(labels, labelOf[e.vote2], 2),
		Callback = function(v) if keyOf[v] then e.vote2 = keyOf[v]; sv() end end}, "BFVote2")
	AL:Label({Text = "ถ้าตัวที่เลือกไม่อยู่ในรอบนั้น จะเลือก Luck > Training > Gilded > Mutation"})
end
AL:Header({Text = "ยาช่วง Admin Abuse"})
do
	local labels, keyOf, def = {}, {}, {}
	for _, x in ipairs(AA_POTIONS) do
		labels[#labels + 1] = x.label; keyOf[x.label] = x.key
		if table.find(e.aaPotions, x.key) then def[#def + 1] = x.label end
	end
	AL:Dropdown({Name = "ยาที่จะใช้ (เลือกได้หลายอัน)", Multi = true, Required = false, Options = labels, Default = def,
		Callback = function(v)
			local on = {}
			for k, x in pairs(type(v) == "table" and v or {}) do
				local label = type(k) == "number" and x or (x and k)
				if type(label) == "string" and keyOf[label] then on[#on + 1] = keyOf[label] end
			end
			e.aaPotions = on; sv()
		end}, "BFAAPotions")
	local WHEN = {weather = "เฉพาะ ADMIN Weather (แนะนำ)", all = "ตลอดงาน"}
	single(AL, {Name = "ใช้ตอนไหน", Options = {WHEN.weather, WHEN.all}, Default = e.aaPotWhen == "all" and 2 or 1,
		Callback = function(v) e.aaPotWhen = v == WHEN.all and "all" or "weather"; sv() end}, "BFAAPotWhen")
	AL:Label({Text = "ยาอยู่ได้ 15 นาที ไม่ซ้อนตอนยาเดิมยังไม่หมด และไม่เปิดขวดใหม่ถ้าเหลือเวลาไม่ถึง 2 นาที"})
end
local potLbl = AL:Label({Text = "-"})
AL:Header({Text = "ตายใน Spire"})
AL:Toggle({Name = "ยอมแพ้เอง (ไม่กด Revive)", Default = e.aaGiveUp, Callback = function(v) e.aaGiveUp = v; sv() end}, "BFAAGiveUp")
AL:Slider({Name = "รอกี่วินาทีก่อนยอมแพ้", Minimum = 5, Maximum = 60, Default = tonumber(e.aaGiveUpSec) or 12, Precision = 0,
	DisplayMethod = "Value", Suffix = " วิ",
	Callback = function(v) e.aaGiveUpSec = math.floor(tonumber(v) or 12); sv() end}, "BFAAGiveUpSec")

local AR = AATab:Section({Side = "Right"})
AR:Header({Text = "ตอนนี้"})
local aaNowLbl = AR:Label({Text = "-"})
AR:Header({Text = "ตารางงาน (เวลาเครื่อง)"})
local aaPlanLbl = AR:Label({Text = "-"})
AR:Label({Text = "Admin Crate แจกตอนท้ายให้ทุกคนที่ออนไลน์ เปิดกันหลุด AFK + Auto Reconnect ไว้ (แท็บ ตั้งค่า)"})

local WL = WBTab:Section({Side = "Left"})
WL:Header({Text = "World Boss (เปิดทุก 30 นาที)"})
WL:Toggle({Name = "Auto World Boss (เข้าทุกรอบ)", Default = e.worldBoss, Callback = function(v) e.worldBoss = v; sv() end}, "BFWorldBoss")
WL:Toggle({Name = "เปิดการ์ดรางวัลเอง (World/Admin Boss)", Default = e.wbPick, Callback = function(v) e.wbPick = v; sv() end}, "BFWBPick")
WL:Toggle({Name = "บอสจบ → กลับไป Train/Farm ต่อ", Default = e.wbBack, Callback = function(v) e.wbBack = v; sv() end}, "BFWBBack")
WL:Toggle({Name = "หลบท่าบอส + เข้าวงหลบ (Whiteout)", Default = e.wbDodge, Callback = function(v) e.wbDodge = v; sv() end}, "BFWBDodge")
WL:Toggle({Name = "ลอยตอนสู้บอส (ใช้ความสูงเดียวกับฟาม)", Default = e.wbHover, Callback = function(v) e.wbHover = v; sv() end}, "BFWBHover")
WL:Label({Text = "ตอนบอสเปิดจะหยุด Train/Farm เข้าอารีน่า ยิงด้วยระบบของเกม + Auto Skill พอจบจะเปิดการ์ด 1 ใบแล้วกลับไปทำต่อ · Admin Boss ตอน Admin Abuse ใช้สวิตช์ในแท็บ Admin Abuse"})

local WR = WBTab:Section({Side = "Right"})
WR:Header({Text = "ตอนนี้"})
local wbLbl = WR:Label({Text = "-"})

local RL = RaidTab:Section({Side = "Left"})
RL:Header({Text = "Raid (4 ห้อง: กำแพง · ลาน · สุสาน · บอส)"})
RL:Toggle({Name = "Auto Raid (เข้าเอง · จบแล้วกดกลับ · เข้าใหม่)", Default = e.raid, Callback = function(v) e.raid = v; sv() end}, "BFRaid")
do
	local labels, keyOf, def = {}, {}, 1
	for i, m in ipairs(RAID_MODES) do
		labels[i] = m.label; keyOf[m.label] = m.key
		if m.key == e.raidMode then def = i end
	end
	single(RL, {Name = "เลือกระดับ", Options = labels, Default = def,
		Callback = function(v) if keyOf[v] then e.raidMode = keyOf[v]; sv() end end}, "BFRaidMode")
end
RL:Slider({Name = "ระดับ (ใช้ตอนเลือก กำหนดเอง)", Minimum = 1, Maximum = 300, Default = tonumber(e.raidLevel) or 1, Precision = 0,
	Callback = function(v) e.raidLevel = math.floor(tonumber(v) or 1); sv() end}, "BFRaidLevel")
do
	local W_OPTS = {"ตลอด", "เฉพาะตอนสภาพอากาศที่เลือกไม่มา (ว่างจากฟาม)"}
	single(RL, {Name = "เข้า Raid เมื่อ", Options = W_OPTS, Default = e.raidWhen == "idle" and 2 or 1,
		Callback = function(v) e.raidWhen = v == W_OPTS[2] and "idle" or "always"; sv() end}, "BFRaidWhen")
end
RL:Label({Text = "ลอยใน Raid ใช้สวิตช์ \"ลอยในหอคอย / Raid\" ในแท็บหลัก · ไม่เข้าตอน Admin Abuse, World Boss เปิด/ใกล้เปิด (6 นาที) หรือ Rebirth พร้อม"})
local RR = RaidTab:Section({Side = "Right"})
RR:Header({Text = "ตอนนี้"})
local raidLbl = RR:Label({Text = "-"})

do
	local S = eggs.S or {}
	local function short(n)
		for _, u in ipairs({{1e12, "T"}, {1e9, "B"}, {1e6, "M"}, {1e3, "K"}}) do if n >= u[1] then return ("%g%s"):format(n / u[1], u[2]) end end
		return tostring(n)
	end
	local EL = eggs.tab:Section({Side = "Left"})
	EL:Header({Text = "เปิดไข่"})
	eggs.toggle = EL:Toggle({Name = "Auto Open Egg (ใช้เหรียญ/โทเคนจริง)", Default = e.eggOn, Callback = function(v)
		if v then eggs.stopWhy, e.eggDone, eggs.blocked = nil, 0, {} end
		e.eggOn = v; sv()
	end}, "BFEggOn")
	do
		local list, P = {}, type(State.pets) == "table" and State.pets.eggs or {}
		for _, id in ipairs(S.EggOrder or {}) do
			local x = P[id]
			if type(x) == "table" and x.open and (tonumber(x.price) or 0) > 0 and (x.currency == "coins" or x.currency == "tokens") then
				list[#list + 1] = {tier = id, label = ("%s · %s %s"):format(S.Eggs[id].name or id, short(x.price), x.currency == "tokens" and "โทเคน" or "เหรียญ")}
			end
		end
		mutMulti(EL, "ไข่ที่จะเปิด (เลือกได้หลายแบบ)", "eggPick", "BFEggPick", list)
	end
	-- single dropdown over {key, label} rows stored in e[key]
	local function choice(name, key, flag, rows)
		local labels, keyOf, def = {}, {}, 1
		for i, r in ipairs(rows) do
			labels[i] = r[2]; keyOf[r[2]] = r[1]
			if r[1] == e[key] then def = i end
		end
		single(EL, {Name = name, Options = labels, Default = def,
			Callback = function(v) if keyOf[v] ~= nil then e[key] = keyOf[v]; sv() end end}, flag)
	end
	choice("เลือกหลายแบบแล้วเปิดอันไหนก่อน", "eggOrder", "BFEggOrder", {
		{"best", "ไข่ดีสุดที่ซื้อไหวก่อน"}, {"cheap", "ไข่ถูกสุดก่อน"}, {"turn", "สลับกันทีละใบ"}})
	choice("เปิดครั้งละ", "eggCount", "BFEggCount", {{3, "3 ใบ (ถ้ามีพาส Hatch 3 · ไม่มี = 1)"}, {1, "1 ใบ"}})
	choice("เปิดตอนไหน", "eggWhen", "BFEggWhen", {{"free", "เว้นตอนอยู่ในหอคอย / บอส / Raid"}, {"always", "ตลอดเวลา"}})
	EL:Toggle({Name = "เปิดไข่ที่มีอยู่แล้วก่อน (ฟรี)", Default = e.eggOwned, Callback = function(v) e.eggOwned = v; sv() end}, "BFEggOwned")
	EL:Toggle({Name = "ข้ามอนิเมชันเปิดไข่", Default = e.eggQuiet, Callback = function(v) e.eggQuiet = v; sv() end}, "BFEggQuiet")

	EL:Header({Text = "กันเงินไว้ (ไม่ใช้ต่ำกว่านี้)"})
	local function keepBox(name, key, hint, flag)
		EL:Input({Name = name, Placeholder = hint, Default = tostring(e[key] or ""), AcceptedCharacters = "All", Callback = function(v)
			e[key] = tostring(v or ""); sv()
			if not eggs.num(v) then log(name .. ": อ่านตัวเลขไม่ออก → จะไม่ซื้อไข่จนกว่าจะแก้ (ตัวอย่าง 100T)") end
		end}, flag)
	end
	keepBox("เก็บเหรียญไว้", "eggKeepCoins", "เช่น 100T", "BFEggKeepCoins")
	keepBox("เก็บโทเคนไว้", "eggKeepTokens", "เช่น 200", "BFEggKeepTokens")

	EL:Header({Text = "หยุดเองเมื่อ"})
	EL:Input({Name = "เปิดครบกี่ใบ (0 = ไม่จำกัด)", Placeholder = "0", Default = tostring(e.eggLimit or 0), AcceptedCharacters = "Numeric",
		Callback = function(v) e.eggLimit = math.max(0, math.floor(tonumber(v) or 0)); sv() end}, "BFEggLimit")
	choice("ได้ระดับนี้ขึ้นไป", "eggStopRank", "BFEggStopRank", {
		{"", "ไม่หยุด"}, {"Legendary", "Legendary ขึ้นไป"}, {"Mythic", "Mythic ขึ้นไป"}, {"Secret", "Secret"}})
	EL:Toggle({Name = "ได้ตัว Shiny", Default = e.eggStopShiny, Callback = function(v) e.eggStopShiny = v; sv() end}, "BFEggStopShiny")
	do
		local list = {}
		for _, id in ipairs(S.EggOrder or {}) do
			local x = type(State.pets) == "table" and type(State.pets.eggs) == "table" and State.pets.eggs[id]
			if type(x) == "table" and x.open and x.currency ~= "robux" then
				for i = #S.Eggs[id].pets, 1, -1 do
					local pet = S.Eggs[id].pets[i][1]
					local d = S.Defs[pet]
					if d then list[#list + 1] = {tier = pet, label = ("%s · %s · %s"):format(d.name, d.rarity, id)} end
				end
			end
		end
		mutMulti(EL, "ได้ตัวที่เลือก", "eggStopPets", "BFEggStopPets", list)
	end

	local ER = eggs.tab:Section({Side = "Right"})
	ER:Header({Text = "ตอนนี้"})
	eggs.lbl = ER:Label({Text = "-"})
	ER:Header({Text = "จัดการสัตว์เลี้ยง"})
	ER:Toggle({Name = "ใส่ตัวดีสุดเอง", Default = e.petBest, Callback = function(v) e.petBest = v; sv() end}, "BFPetBest")
	ER:Toggle({Name = "รวมตัวซ้ำเอง (5 ตัว → Golden / Rainbow)", Default = e.petMerge, Callback = function(v) e.petMerge = v; sv() end}, "BFPetMerge")
	EL = ER
	choice("ลบตัวที่เปิดได้อัตโนมัติ", "eggDel", "BFEggDel", {
		{"", "ไม่ลบ"}, {"Common", "Common"}, {"Uncommon", "Uncommon ลงไป"}, {"Rare", "Rare ลงไป"}, {"Epic", "Epic ลงไป"}, {"Legendary", "Legendary ลงไป"}})
	ER:Label({Text = "ใช้ระบบ Auto-delete ของเกม: มีผลกับตัวที่เปิดใหม่เท่านั้น ตัวที่ยังไม่เคยได้ ตัว Shiny และตัวที่เลือกไว้ใน \"ได้ตัวที่เลือก\" จะเก็บไว้ · ตัวที่คุณตั้งลบในเกมเองไม่ถูกแก้"})
end

local SL = SetTab:Section({Side = "Left"})
SL:Header({Text = "รับรางวัลอะไรบ้าง"})
do
	local labels, keyOf, def = {}, {}, {}
	for _, r in ipairs(REWARDS) do
		labels[#labels + 1] = r.label; keyOf[r.label] = r.key
		if not table.find(e.claimOff, r.key) then def[#def + 1] = r.label end
	end
	SL:Dropdown({Name = "รายการ (เลือกได้หลายอัน)", Multi = true, Required = false, Options = labels, Default = def,
		Callback = function(v)
			local on = {}
			for k, x in pairs(type(v) == "table" and v or {}) do
				local label = type(k) == "number" and x or (x and k)
				if type(label) == "string" and keyOf[label] then on[keyOf[label]] = true end
			end
			local off = {}
			for _, r in ipairs(REWARDS) do if not on[r.key] then off[#off + 1] = r.key end end
			e.claimOff = off; sv()
		end}, "BFClaimWhat")
end
SL:Header({Text = "ปั้นตัว"})
single(SL, {Name = "ขายของถึงระดับ (รวมระดับนี้)", Options = SELL_RARITIES, Default = pickIndex(SELL_RARITIES, e.sellUpTo, 1),
	Callback = function(v) if type(v) == "string" then e.sellUpTo = v; sv() end end}, "BFSellUpTo")
SL:Dropdown({Name = "ยาที่จะใช้", Multi = true, Required = false, Options = {"gain", "luck"},
	Default = type(e.potions) == "table" and e.potions or {"gain", "luck"},
	Callback = function(v)
		local on = {}
		for k, x in pairs(type(v) == "table" and v or {}) do
			local name = type(k) == "number" and x or (x and k)
			if name == "gain" or name == "luck" then on[#on + 1] = name end
		end
		e.potions = on; sv()
	end}, "BFPotions")
local SR = SetTab:Section({Side = "Right"})
SR:Header({Text = "ปุ่มลัด"})
SR:Keybind({Name = "เปิด/ปิด UI", Blacklist = false, Default = Enum.KeyCode.RightShift,
	Callback = function() pcall(function() Win:SetState(not Win:GetState()) end) end}, "BFToggleUI")
SR:Header({Text = "กันหลุด"})
SR:Toggle({Name = "กันหลุด AFK", Default = e.antiAfk, Callback = function(v) e.antiAfk = v; sv() end}, "BFAntiAfk")
SR:Toggle({Name = "Auto Reconnect (โดนเตะ/เน็ตหลุด → เข้าใหม่ + รันสคริปต์ต่อ)", Default = e.autoRejoin, Callback = function(v) e.autoRejoin = v; sv() end}, "BFAutoRejoin")
SR:Header({Text = "สคริปต์"})
SR:Button({Name = "ปิดสคริปต์", Callback = function() pcall(function() Win:Unload() end) end})

task.delay(0.3, function() pcall(function() Tab:Select() end) end)

local function fmt(n)
	n = tonumber(n) or 0
	for _, u in ipairs({{1e12, "T"}, {1e9, "B"}, {1e6, "M"}, {1e3, "K"}}) do
		if n >= u[1] then return ("%.2f%s"):format(n / u[1], u[2]) end
	end
	return tostring(math.floor(n))
end

task.spawn(function()
	while alive() do
		local p = State.profile
		if type(p) == "table" then
			local farmOn = false
			pcall(function() farmOn = AF.on() end)
			local bow = p.bow or {}
			setText(statLbl, ("Admin Abuse: %s\nตอนนี้: %s\nเลเวล %d / %d (Rebirth %d%s)\nเหรียญ %s · ดาเมจ %s\nธนู: %s (%s)\nRebirth %d · รับรางวัล %d · เปลี่ยนของ %d"):format(
				e.admin and aaStatus() or "ปิด",
				busy() and "Spire/บอส"
					or train.range and ("เทรน " .. train.range .. " x" .. tostring(Economy and Economy.Ranges[train.range] and Economy.Ranges[train.range].mult or "?"))
					or farmOn and "Auto Farm" or "ว่าง",
				(Economy and opt(function() return Economy.level(State.damage or p.damage) end)) or p.level or 0,
				(Economy and opt(function() return Economy.rebirthLevel(p.rebirths) end)) or p.rebirthLevel or 0,
				p.rebirths or 0, rebirthReady(p) and " · พร้อม" or "",
				fmt(p.coins), fmt(tonumber(State.damage) or p.damage),
				tostring(bow.name or "-"), fmt(bow.power),
				stats.rebirths, stats.claims, stats.equips))
		end
		setText(logLbl, #logs > 0 and table.concat(logs, "\n") or "-")
		setText(aaNowLbl, e.admin and aaStatus() or "ปิดอยู่")
		do
			local w = weatherNow()
			local txt = "สภาพอากาศ: " .. (w and (tostring(w.name) .. (w.endsAt and WeatherS and
				(" (เหลือ %d นาที)"):format(math.max(0, math.floor((w.endsAt - WeatherS.now()) / 60))) or "")) or "ปกติ")
			if next(listSet(e.farmMuts)) then
				local ok = farmMutOk()
				local nx = nextFarmMut()
				txt ..= ok and "\nสภาพอากาศที่เลือกมาแล้ว → ฟาม" or ("\nรอสภาพอากาศที่เลือก" .. (nx and
					(" · %s อีก %d นาที"):format(nx.name, math.floor(nx.inSec / 60)) or "") .. (e.train and " (ระหว่างนี้ Auto Train)" or ""))
			end
			setText(mutLbl, txt)
		end
		do
			local open = RS:GetAttribute("StormOpen") == true
			local st = RS:GetAttribute("StormState")
			local nx = wbNextIn(); nx = nx and math.floor(nx)
			local where = inArena() and (rewardUi() and rewardUi().Visible and "หน้ารางวัล" or "ในอารีน่า")
				or open and (st == "fight" and "กำลังสู้ (เข้าได้)" or "เปิดแล้ว รอเริ่ม")
				or nx and ("เปิดอีก %d:%02d"):format(nx // 60, nx % 60) or "-"
			setText(wbLbl, ("Auto World Boss: %s\nบอส: %s\nเข้าไปแล้ว %d รอบ · เปิดการ์ด %d ใบ"):format(
				e.worldBoss and "เปิด" or "ปิด", where, wb.enters, wb.picks))
		end
		do
			local i = raid.info
			local where = inRaid() and "อยู่ใน Raid" or raid.leaveAt and "จบแล้ว กำลังกลับ" or "ไม่ได้อยู่ใน Raid"
			setText(raidLbl, ("Auto Raid: %s · %s\nระดับที่เปิด %s · ผ่านสูงสุด %s · Shards %s\nรอบถัดไป: ระดับ %s\nเล่นไป %d รอบ · ผ่าน %d\nล่าสุด: %s"):format(
				e.raid and "เปิด" or "ปิด", where,
				i and tostring(i.opened or "-") or "-", i and tostring(i.best or 0) or "-", i and tostring(i.bank or "-") or "-",
				tostring(raidLevel() or "-"), raid.runs, raid.wins, raid.last or "-"))
		end
		do
			local P = type(State.pets) == "table" and State.pets or {}
			local x, why
			if type(P.eggs) == "table" and type(p) == "table" then x, why = eggs.choose(P, p) end
			local odds = {}
			for _, r in ipairs(eggs.S and eggs.S.RarityOrder or {}) do if eggs.got[r] then odds[#odds + 1] = r .. " " .. eggs.got[r] end end
			local egg = x and P.eggs[x.id]
			local limit = tonumber(e.eggLimit) or 0
			setText(eggs.lbl, ("Auto Open Egg: %s\nใบถัดไป: %s\nเหรียญ %s · โทเคนที่ใช้ได้ %s\nกระเป๋าสัตว์ %d/%d · รวมได้ %d ชุด\nเปิดไป %d ใบ%s\nได้: %s\nล่าสุด: %s"):format(
				e.eggOn and ("เปิด" .. (eggs.why and " · " .. eggs.why or "")) or ("ปิด" .. (eggs.stopWhy and " · หยุดเพราะ" .. eggs.stopWhy or "")),
				x and (x.id .. (x.held and " (มีอยู่แล้ว)" or "") .. (tonumber(egg.pity) and (" · การันตีอีก %d ใบ"):format(egg.pity) or "")) or why or "-",
				fmt(type(p) == "table" and p.coins), fmt(P.tokensFree or P.tokens), #(P.list or {}), tonumber(P.bag) or 0, tonumber(P.mergesReady) or 0,
				eggs.opened, limit > 0 and (" · รอบนี้ %d/%d"):format(tonumber(e.eggDone) or 0, limit) or "",
				#odds > 0 and table.concat(odds, " · ") or "-", eggs.last or "-"))
		end
		if ready("aaPlanUi", 5) then
			setText(aaPlanLbl, aaPlan())
			local pp = type(State.profile) == "table" and type(State.profile.potions) == "table" and State.profile.potions or {}
			local mp = type(State.mutations) == "table" and type(State.mutations.potion) == "table" and State.mutations.potion or {}
			setText(potLbl, ("มีอยู่: Luck %d · Gain %d · Mutation %d"):format(pp.luck or 0, pp.gain or 0, tonumber(mp.held) or 0))
		end
		task.wait(0.5)
	end
	pcall(function() idleConn:Disconnect() end)
end)

pcall(function()
	Win.onUnloaded(function() if getgenv().__BOWF == G then getgenv().__BOWF = G + 1 end end)
end)
-- read-only window for an outside watchdog (live tables, not copies)
getgenv().__BOWF_DBG = {gen = G, logs = logs, aa = aa, wb = wb, raid = raid, eggs = eggs, dodge = dodge, train = train, e = e, stats = stats, reset = function(m) resetFarm(m or "test reset") end,
	mode = function() return busy() and "busy" or pickMode() end, phase = aaStatus, bestRange = bestRange}
log("โหลดแล้ว")
