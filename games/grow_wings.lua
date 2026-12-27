-- Grow Wings! (placeId 135213262003668)
-- Auto catch pets (teleport catch for rarities the server does not guard), auto bring home, auto collect pen / sky
-- feathers, auto claim (playtime gifts, daily, index, free pet), auto upgrade, auto molt, auto ascend.
-- MacLib window, RightShift toggles it, settings persist (GrowWings/state_<userId>.json).
--
-- How the game works (read from the client 2026-12-27):
--   Wild pets = ReplicatedStorage.GrowWings.Runtime.Pets children; attributes {State = "Wild", Species, Size,
--     Mutation, CX/CY/CZ, RX/RZ, T0, Phase, ...}; world position = Shared.Util.PetPosition(attrs, Store.ServerNow()).
--     Rarity = Config.Species[Species].Rarity, order = Config.Rarities[r].Order (Common 1 .. Secret 8 ..).
--   Remotes.Catch:FireServer(petName) catches when the character is within the catch radius (verified: teleport
--     next to a Sparrow, CarryCount 0 -> 1). Config.CatchGuard: only rarities >= MinRarity (Cosmic) are checked for
--     "teleporting to rare pets" (3 strikes = kick), so the teleport catch is limited to rarities below that.
--   Landing inside the home zone (Config.InHomeZone: within 83 studs of 0,0 and below GroundY + 30) banks every
--     carried pet (verified: Pets 13 -> 14). CarryCap / CarryCount player attributes.
--   Feathers: Client.Feathers.NestPosition(); its piles table (upvalue of NearestPen) {Kind = "Pen"|..., Base,
--     State}; the server hands a pile over when the character is within ~9 studs (Config.Feathers.PenMagnet /
--     SkyPickup). Molt:FireServer() grows a stage for Config.Stage(stage + 1).Cost feathers.
--   Invoke remotes: Upgrade(name), ClaimGift(index), ClaimDaily(), IndexClaim("All"), FreePet("Check"/"Claim"),
--     Ascend("Ascend").

getgenv().__GWS = (getgenv().__GWS or 0) + 1
local G = getgenv().__GWS
pcall(function() if getgenv().__GWSW then getgenv().__GWSW:Unload() end end)
local function alive() return getgenv().__GWS == G end

local setIdentity = setthreadidentity or set_thread_identity or setidentity or setthreadcontext
local function restoreCaps() pcall(function() if setIdentity then setIdentity(8) end end) end

local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local HS = game:GetService("HttpService")
local Run = game:GetService("RunService")
local plr = Players.LocalPlayer

local GW = RS:WaitForChild("GrowWings")
local Remotes = GW:WaitForChild("Remotes")
local C = require(GW.Shared.Config)
local Util = require(GW.Shared.Util)
local Store = require(GW.Client.Store)
local Feathers = nil
pcall(function() Feathers = require(GW.Client.Feathers) end)
local PetsFolder = GW:WaitForChild("Runtime"):WaitForChild("Pets")
restoreCaps()

local RAR_ORDER = {}
for name, r in pairs(C.Rarities) do RAR_ORDER[name] = tonumber(r.Order) or 0 end
local RARS = {}
for name in pairs(RAR_ORDER) do RARS[#RARS + 1] = name end
table.sort(RARS, function(a, b) return RAR_ORDER[a] < RAR_ORDER[b] end)
local GUARD_ORDER = RAR_ORDER[C.CatchGuard and C.CatchGuard.MinRarity or "Cosmic"] or 7
local SAFE_RARS = {}
for _, r in ipairs(RARS) do if RAR_ORDER[r] < GUARD_ORDER then SAFE_RARS[#SAFE_RARS + 1] = r end end
local RAR_TH = {Common = "ธรรมดา", Uncommon = "ไม่ธรรมดา", Rare = "แรร์", Epic = "เอพิค", Legendary = "ตำนาน",
	Mythic = "มิธิค", Cosmic = "คอสมิค", Secret = "ซีเคร็ต", Exclusive = "เอ็กคลูซีฟ", Eternal = "นิรันดร์",
	Divine = "เทพ", Ethereal = "อีเธอเรียล"}
local GROUND = (C.World and C.World.GroundY) or 0
local HOME = Vector3.new(0, GROUND + 6, 30)
local UPGRADES = C.UpgradeOrder or {"Training", "Trampoline", "Pens"}
local UPG_ATTR = {Training = "TrainingLevel", Trampoline = "TrampolineLevel", Pens = "PenLevel"}
local UPG_TH = {Training = "ฝึก (Training)", Trampoline = "แทรมโพลีน", Pens = "คอก (Pens)"}

-- ------------------------------------------------------------------ settings
local SF = ("GrowWings/state_%d.json"):format(plr.UserId)
local DEFAULTS = {
	farmOn = false, farmRars = {"Legendary", "Mythic"}, farmPick = "income", farmMaxY = 0, farmFallback = false, penBest = false, betterOnly = true, flyOn = false, abilOn = false, rideOn = false,
	featherOn = false, featherEvery = 20, skyOn = false,
	claimOn = false, deerOn = false, deliverOn = false, treeOn = false, upgOn = false, upgList = {}, upgKeep = 0,
	moltOn = false, ascOn = false, antiAfk = false,
}
local e = {}
pcall(function() if isfile and isfile(SF) then local t = HS:JSONDecode(readfile(SF)); if type(t) == "table" then e = t end end end)
for k, v in pairs(DEFAULTS) do if e[k] == nil then e[k] = v end end
if e.farmMaxY == 7000 then e.farmMaxY = 0 end -- old default; 0 = no limit
e.upgOn, e.moltOn, e.treeOn = false, false, false -- spend cash / feathers: never resume on load (Auto Ascend does: it waits for the worth-it point)
getgenv().__GWSe = e
local function sv()
	pcall(function()
		if makefolder and not isfolder("GrowWings") then makefolder("GrowWings") end
		writefile(SF, HS:JSONEncode(e))
	end)
end

-- ------------------------------------------------------------------ helpers
local conns = {}
local function short(n)
	n = tonumber(n) or 0
	local units = {"", "K", "M", "B", "T", "Qa", "Qi", "Sx", "Sp", "Oc", "No", "Dc"}
	local i = 1
	while math.abs(n) >= 1000 and i < #units do n = n / 1000; i += 1 end
	if i == 1 then return tostring(math.floor(n)) end
	return ("%.2f%s"):format(n, units[i])
end
local function attr(n) return plr:GetAttribute(n) end
local function hrp() local c = plr.Character; return c and c:FindFirstChild("HumanoidRootPart") end
local function remote(name) return Remotes:FindFirstChild(name) end
local function fire(name, ...) local r = remote(name); if r then r:FireServer(...) return true end return false end
local function invoke(name, ...)
	local r = remote(name)
	if not r then return false, "no remote" end
	local args = table.pack(...)
	local ok, a, b = pcall(function() return r:InvokeServer(table.unpack(args, 1, args.n)) end)
	restoreCaps()
	if not ok then return false, tostring(a) end
	return a, b
end
local function setOf(list) local s = {} for _, v in ipairs(list or {}) do s[v] = true end return s end
local function push(log, line)
	table.insert(log, 1, os.date("%H:%M:%S ") .. line)
	while #log > 8 do table.remove(log) end
end
local function carryCount()
	local n = attr("CarryCount")
	if n == nil then n = (attr("CarryingPetId") or "") == "" and 0 or 1 end
	return n
end
local function carryCap() return tonumber(attr("CarryCap")) or 1 end
local function serverNow() local ok, t = pcall(Store.ServerNow); return ok and t or workspace:GetServerTimeNow() end
local function petPos(A) local ok, p = pcall(Util.PetPosition, A, serverNow()); return ok and typeof(p) == "Vector3" and p or nil end
local function speciesOf(A) return C.Species and C.Species[A.Species] end
local function rarityOf(A) local sp = speciesOf(A); return sp and sp.Rarity or "?" end
-- the game's formula: species income x size^1.85 (softer past size 5) x mutation multiplier
local function petIncome(species, size, mutation, fixed)
	local ok, v = pcall(C.PetIncome, species, tonumber(size) or 1, mutation or "None", fixed)
	return ok and tonumber(v) or 0
end
local function incomeOf(A) return petIncome(A.Species, A.Size, A.Mutation) end
local function snap() return Store.Snapshot or {} end

-- only one job may move the character at a time (farm / feathers / molt / event)
local mover = nil
local function withBody(name, fn)
	while mover and alive() do task.wait(0.05) end
	if not alive() then return false end
	mover = name
	local ok, a = pcall(fn)
	mover = nil
	if not ok then warn("[GWS] " .. name .. ": " .. tostring(a)) return false, a end
	return true, a
end

-- hold the character still at a spot for a moment (the server reads position on its own tick)
local lastWarp = os.clock()
local function pin(pos, seconds)
	lastWarp = os.clock()
	local h = hrp()
	if not h then return end
	local t0 = os.clock()
	repeat
		h.CFrame = CFrame.new(pos)
		h.AssemblyLinearVelocity = Vector3.zero
		Run.Heartbeat:Wait()
	until os.clock() - t0 >= seconds or not alive()
end

-- ------------------------------------------------------------------ feathers
local function featherPiles()
	if not Feathers or not Feathers.NearestPen then return {} end
	for i = 1, 6 do
		local ok, v = pcall(debug.getupvalue, Feathers.NearestPen, i)
		if ok and type(v) == "table" then
			local any = next(v)
			if any == nil or (type(v[any]) == "table" and v[any].Base ~= nil) then return v end
		end
	end
	return {}
end
local fst = {status = "ปิดอยู่", got = 0, sweeps = 0, last = 0}
-- visit every waiting pile (piles within 7 studs of each other share one stop)
local function sweepFeathers(maxDist, kind)
	local h = hrp()
	if not h then return 0 end
	local stops = {}
	for _, p in pairs(featherPiles()) do
		if type(p) == "table" and typeof(p.Base) == "Vector3" and p.State ~= "Fly" and (not kind or (p.Kind == "Pen") == (kind == "Pen")) then
			if not maxDist or (p.Base - h.Position).Magnitude <= maxDist then
				local merged = false
				for _, s in ipairs(stops) do
					if (s - p.Base).Magnitude < 7 then merged = true break end
				end
				if not merged then stops[#stops + 1] = p.Base end
			end
		end
	end
	if #stops == 0 then return 0 end
	local before = tonumber(attr("Feathers")) or 0
	for _, s in ipairs(stops) do
		if not alive() then break end
		pin(s + Vector3.new(0, 2.5, 0), 0.22)
	end
	fst.sweeps += 1
	fst.last = os.clock()
	task.wait(0.3)
	local gained = (tonumber(attr("Feathers")) or 0) - before
	if gained > 0 then fst.got += gained end
	return #stops
end

-- ------------------------------------------------------------------ farm
local pst = {status = "ปิดอยู่", caught = 0, banked = 0, fails = 0, skip = {}, log = {}, target = "-", refills = 0}
-- teleporting up costs stamina; how high is fine depends on the stamina stat (2026-12-27: 488M reached 6,266 on
-- 2-4% of the bar, 20M ran dry near 5,000). No ceiling until a trip ends Exhausted; it lifts again after 2 min.
pst.ceil, pst.ceilAt = math.huge, 0
local function stamina() return tonumber(attr("Stamina")) or 0, math.max(tonumber(attr("MaxStamina")) or 1, 1) end
local function exhausted() return attr("FlightState") == "Exhausted" end
getgenv().__GWSp = pst
local function wanted(A, any)
	if A.State ~= "Wild" then return false end
	if (tonumber(A.OwnerUserId) or 0) ~= 0 and A.OwnerUserId ~= plr.UserId then return false end
	if (tonumber(A.CarrierUserId) or 0) ~= 0 then return false end
	if (tonumber(A.ReservedFor) or 0) ~= 0 and A.ReservedFor ~= plr.UserId and serverNow() < (tonumber(A.ReservedUntil) or 0) then return false end
	if (tonumber(A.TutorialOwner) or 0) ~= 0 and A.TutorialOwner ~= plr.UserId then return false end
	local r = rarityOf(A)
	local o = RAR_ORDER[r]
	if not o or o >= GUARD_ORDER then return false end -- the server guards these against teleport catches
	return any or setOf(e.farmRars)[r] == true
end
-- weakest pet earning in the pens (0 while a pen slot is empty): anything below it is not worth a trip
local weak = {at = 0, v = 0}
-- the pen pet that the next catch would replace; extra = pets already in hand (each takes one weak slot)
local function weakestPen(extra)
	if os.clock() - weak.at >= 1 or not weak.list then
		weak.at = os.clock()
		local s, list = snap(), {}
		for _, id in pairs(s.Pen or {}) do
			local pet = s.Pets and s.Pets[id]
			if not pet then for _, q in pairs(s.Pets or {}) do if q.Id == id then pet = q break end end end
			if pet and C.Species[pet.S] then list[#list + 1] = petIncome(pet.S, pet.Z, pet.M, pet.I) end
		end
		-- pens still loading (or being swapped by Equip Best) read as empty slots and would make any junk look good: keep the last list
		if weak.list and weak.list[1] > 0 and #list < #weak.list and os.clock() - (weak.full or 0) < 30 then return weak.list[math.min(1 + (extra or 0), #weak.list)] end
		if #list >= (tonumber(s.PenSlots) or 0) then weak.full = os.clock() end
		while #list < (tonumber(s.PenSlots) or 0) do list[#list + 1] = 0 end
		table.sort(list)
		weak.list, weak.total = list, 0
		for _, v in ipairs(list) do weak.total += v end
	end
	return weak.list[math.min(1 + (extra or 0), #weak.list)] or 0
end
-- a flight takes most of a sky cycle: the pet has to raise the whole pen by at least 1%, not just beat the weakest by a hair
local function flightFloor(extra)
	local w = weakestPen(extra)
	return (extra or 0) > 0 and w * 1.1 or w + (weak.total or 0) * 0.01
end
local function worthIt(A)
	if e.farmPick == "new" and not (snap().Discovered or {})[A.Species] then return true end
	-- even with "better than the pen only" off, a pet under 1% of the weakest pen pet is junk
	return incomeOf(A) > weakestPen() * (e.betterOnly and 1 or 0.01)
end
local function ceiling()
	if os.clock() - pst.ceilAt > 120 then pst.ceil = math.huge end
	local cap = tonumber(e.farmMaxY) or 0
	return math.min(cap > 0 and cap or math.huge, pst.ceil)
end
local function petTotal() local n = 0 for _ in pairs(snap().Pets or {}) do n += 1 end return n end
local function bagCap() return tonumber(snap().InventoryCap) or math.huge end
local function pickTarget(any)
	local h = hrp()
	if not h then return nil end
	local best, bestScore
	local now = os.clock()
	for _, inst in ipairs(PetsFolder:GetChildren()) do
		if (pst.skip[inst.Name] or 0) < now then
			local A = inst:GetAttributes()
			if wanted(A, any) and worthIt(A) then
				local p = petPos(A)
				if p and p.Y <= ceiling() then
					local score = e.farmPick == "near" and -(p - h.Position).Magnitude or incomeOf(A)
					if e.farmPick == "new" and not (snap().Discovered or {})[A.Species] then score += 1e15 end
					if not bestScore or score > bestScore then best, bestScore = inst, score end
				end
			end
		end
	end
	return best
end
local function grab(inst)
	local h = hrp()
	if not h then return false end
	local c0 = carryCount()
	lastWarp = os.clock()
	local t0, lastFire = os.clock(), 0
	while alive() and os.clock() - t0 < 1.1 do
		if not inst.Parent or inst:GetAttribute("State") ~= "Wild" then break end
		local p = petPos(inst:GetAttributes())
		if not p then break end
		h.CFrame = CFrame.new(p + Vector3.new(0, 1, 0))
		h.AssemblyLinearVelocity = Vector3.zero
		if os.clock() - t0 > 0.12 and os.clock() - lastFire > 0.45 then
			lastFire = os.clock()
			fire("Catch", inst.Name)
		end
		if carryCount() > c0 then return true end
		Run.Heartbeat:Wait()
	end
	return carryCount() > c0
end
-- land at home: banks every carried pet and refills stamina at once
local function bankHome(full)
	local c0 = carryCount()
	local t0 = os.clock()
	while alive() and os.clock() - t0 < 4 do
		pin(HOME, 0.2)
		local st, mx = stamina()
		local landed = carryCount() == 0 and attr("FlightState") == "Grounded"
		if landed and (not full or st >= mx * 0.9) then break end
	end
	if c0 > 0 and carryCount() == 0 then
		pst.banked += c0
		push(pst.log, ("พาเข้าบ้าน %d ตัว"):format(c0))
	end
	return carryCount() == 0
end

-- PenBest = the game's own "Equip Best" button: strongest pets go into the pens (moves pets, spends nothing)
local penState = {at = 0, count = -1, runs = 0}
local function penBest(force)
	if not force and (penState.count == petTotal() or os.clock() - penState.at < 5) then return end
	penState.at = os.clock()
	local n = petTotal()
	local ok, why = invoke("PetAction", "PenBest")
	penState.count = n
	if ok then penState.runs += 1 else penState.why = tostring(why) end
	return ok, why
end
task.spawn(function()
	while alive() do
		if e.penBest then pcall(penBest) end
		task.wait(3)
	end
end)

-- the sky resets every 300 s (all wild pets are replaced); fog covers the last 15 s and whoever still carries a pet
-- up there is at risk, so every trip has to be home before the fog
local function skyClock()
	local ok, phase = pcall(C.SkyPhase, workspace:GetServerTimeNow(), GW.Runtime:GetAttribute("SkyOffset") or 0)
	phase = ok and tonumber(phase) or 0
	return phase, C.SkyReset.Period - C.SkyReset.FogSeconds - phase -- seconds since reset, seconds until fog
end
-- Cosmic+ flights need 65 s without a warp, so warps stop late in the cycle and the first seconds after a reset
local function warpAllowed()
	if not e.flyOn then return true end
	local phase = skyClock()
	return phase > 8 and phase < 220
end

local function farmStep()
	local st, mx = stamina()
	if exhausted() or st < mx * 0.35 then
		pst.status = "สตามิน่าหมด กลับบ้านเติม"
		pst.refills += 1
		bankHome(true)
		return
	end
	local full = petTotal() + carryCount() >= bagCap()
	if carryCount() >= carryCap() or (full and carryCount() > 0) then
		pst.status = "พาเพ็ทกลับบ้าน"
		bankHome(true)
		if e.featherOn then sweepFeathers(400, "Pen") end
		return
	end
	if full then
		pst.status = ("กระเป๋าเต็ม %d/%d ขายหรือรวมเพ็ทก่อน"):format(petTotal(), bagCap())
		return 2
	end
	if not warpAllowed() then
		pst.status = "หยุดวาร์ปไว้ก่อน เตรียมบินรอบใหม่"
		if carryCount() > 0 then bankHome() end
		return 0.5
	end
	local inst = pickTarget(false) or (e.farmFallback and pickTarget(true) or nil)
	if not inst then
		if carryCount() > 0 then bankHome() end
		pst.status = e.betterOnly and ("รอตัวใหม่ที่ดีกว่าในคอก (> %s/วิ)"):format(short(weakestPen())) or ("ไม่มีตัวคุ้ม ข้ามตัวที่ต่ำกว่า %s/วิ"):format(short(weakestPen() * 0.01))
		return 0.5
	end
	local A = inst:GetAttributes()
	pst.target = ("%s · %s · รายได้ %s/วิ"):format(tostring(A.Species), RAR_TH[rarityOf(A)] or rarityOf(A), short(incomeOf(A)))
	pst.status = "จับ " .. pst.target
	local py = (petPos(A) or Vector3.zero).Y
	local got = grab(inst)
	if exhausted() and not got then
		pst.ceil, pst.ceilAt = math.max(800, py * 0.9), os.clock()
		push(pst.log, ("หมดแรงที่สูง %d → พักโซนสูง 2 นาที"):format(py))
	end
	if got then
		pst.caught += 1
		push(pst.log, "จับได้ " .. pst.target)
		if e.skyOn then sweepFeathers(120, "Sky") end
	else
		pst.fails += 1
		pst.skip[inst.Name] = os.clock() + 15
	end
end
task.spawn(function()
	while alive() do
		if e.farmOn and hrp() then
			local ok, waitFor = withBody("farm", farmStep)
			if not ok then pst.status = "error: " .. tostring(waitFor) end
			task.wait(ok and type(waitFor) == "number" and waitFor or 0.05)
		else
			if pst.status ~= "ปิดอยู่" and carryCount() > 0 and hrp() then withBody("farm", bankHome) end -- switched off mid-trip
			pst.status = "ปิดอยู่"
			task.wait(0.4)
		end
	end
end)

-- riding the home current trains max stamina for good (measured +24M a minute): do it whenever nothing else moves
local rst = {status = "ปิดอยู่", at = 0, base = nil}
local flyTo
local FlightMod = nil
pcall(function() FlightMod = require(GW.Client.Flight) end)
restoreCaps()
-- riding needs both sides: the server's FlightState and the game's own local mode (one without the other just hovers)
local function riding() return attr("FlightState") == "Current" and Store.Local.Mode == "Current" end
local function pressRide() -- same as the game's Ride button (F)
	if Store.Local.Mode == "Current" then
		if attr("FlightState") ~= "Current" then fire("Current", true) end
	elseif FlightMod and FlightMod.ToggleCurrent then
		pcall(FlightMod.ToggleCurrent)
		restoreCaps()
	end
end
local function ride()
	local h = hrp()
	if not h then return false end
	local r = (C.World.Current and C.World.Current.Radius) or 94
	local out = Vector3.new(h.Position.X, 0, h.Position.Z)
	out = out.Magnitude > 1 and out.Unit or Vector3.xAxis
	local spot = out * r + Vector3.new(0, GROUND + 20, 0)
	-- close by: glide over at wing speed so the no-warp timer for Cosmic+ flights keeps running
	if e.flyOn and h.Position.Y < GROUND + 60 and h.Position.Magnitude < 300 then
		local t0 = os.clock()
		flyTo(function() if riding() or os.clock() - t0 > 6 then return nil end return spot end, 1)
	else
		pin(spot, 0.3)
	end
	for _ = 1, 4 do
		local t0 = os.clock()
		while alive() and not riding() and os.clock() - t0 < 0.5 do Run.Heartbeat:Wait() end
		if riding() then return true end
		pressRide()
	end
	task.wait(0.5)
	return riding()
end
task.spawn(function()
	while alive() do
		if e.rideOn and hrp() then
			local _, mx = stamina()
			if not rst.base then rst.base, rst.at = mx, os.clock() end
			if riding() then
				rst.status = "กำลังฝึก"
			elseif not mover and carryCount() == 0 then
				rst.status = "กลับไปขี่กระแสลม"
				withBody("ride", ride)
			else
				rst.status = "พักไว้ มีงานอื่นอยู่"
			end
		else
			rst.status, rst.base = "ปิดอยู่", nil
		end
		task.wait(1.5)
	end
end)

-- Cosmic and rarer: the server refuses (then kicks) characters that teleported there, so this mode really flies:
-- wing speed only, no warp for 65 s before take-off or during the trip, landing on islands to refill stamina.
local vst = {status = "ปิดอยู่", caught = 0, trips = 0, log = {}, skip = {}}
local function wing() local ok, i = pcall(Store.SpeciesInfo); return ok and type(i) == "table" and i or {} end
-- wing ability (E). Sunburst: 15 s of 2x sideways speed, climbing is free up to the highest island ever landed on
-- and costs half above it, so it is kept for the expensive part of the climb.
local function ability()
	local name = wing().Ability
	local a = name and C.Abilities and C.Abilities[name]
	if not a or a.Passive then return nil end
	return a, name
end
local function abilityCooldown()
	local a = ability()
	if not a then return math.huge end
	local cd = tonumber(a.Cooldown) or 60
	if not a.FixedCooldown then
		local okB, buff = pcall(C.CooldownBuffMult, attr("CooldownBuffUntil"), serverNow())
		cd *= math.max(0.3, 1 - (tonumber(attr("T_AbilityCD")) or 0)) * (okB and tonumber(buff) or 1)
	end
	return cd
end
-- seconds until each charge is ready (Sky Tree "Echo" gives a second, separately recharging one)
local function charges()
	if not ability() then return math.huge, math.huge end
	local now = serverNow()
	local r1 = math.max(0, (tonumber(attr("AbilityR1")) or 0) - now)
	local r2 = (tonumber(attr("T_Echo")) or 0) > 0 and math.max(0, (tonumber(attr("AbilityR2")) or 0) - now) or math.huge
	return r1, r2
end
local function abilityLeft() return math.min(charges()) end
local function chargesFull() local a, b = charges(); return a <= 0 and (b <= 0 or b == math.huge) end
local function abilityActive()
	local a = ability()
	return a ~= nil and serverNow() - (tonumber(attr("AbilityUsedAt")) or 0) < (tonumber(a.Duration) or 0) - 0.5
end
local abilTry = 0
local function useAbility()
	if e.abilOn and abilityLeft() <= 0 and os.clock() - abilTry > 1.5 then
		abilTry = os.clock()
		fire("Ability")
		vst.abil = (vst.abil or 0) + 1
	end
end
local function sunburst() local _, n = ability(); return e.abilOn and n == "Sunburst" end
-- wings whose ability refills part of the bar (Borealis Stag: Aurora Surge, +40%)
local function surge()
	local a = ability()
	local refill = e.abilOn and a and tonumber(a.Refill)
	return refill and refill > 0 and refill < 1 and not a.NeedsCarry and refill or nil
end
local function charged() return sunburst() or surge() ~= nil end
local climbSum, climbKey = nil, nil
local function climbCost(y0, y1)
	-- the Sky Tree cost nodes count too; 1.04 = safety margin (measured 0.80 of the raw formula at 0.79 from the nodes)
	local cm = (tonumber(wing().CostMult) or 1) * (1 - (tonumber(attr("T_CostClimb")) or 0)) * (1 - (tonumber(attr("T_CostAll")) or 0)) * 1.04
	if climbKey ~= cm then
		climbKey, climbSum = cm, {[0] = 0}
		local acc = 0
		for i = 1, 800 do
			acc += C.ThinAirAt(i * 20) * 20 * C.Stamina.ClimbCostPerStud * cm
			climbSum[i] = acc
		end
	end
	local function at(y) return climbSum[math.clamp(math.floor(y / 20), 0, 800)] end
	return math.max(0, at(y1) - at(y0))
end
local islands = nil
-- bought Sky Tree nodes that change how a trip should be flown
local perk = {}
function perk.has(stat) return (tonumber(attr("T_" .. stat)) or 0) > 0 end
-- bar share to keep while carrying: Gravity Grip = pets stay even when the bar runs out, so far less is needed
function perk.guard(normal, grip) return perk.has("GravityGrip") and grip or normal end
-- seconds for a full refill on an island (Soft Landing / Star Rest / Updraft Heart)
function perk.refill() return 3.5 / (1 + (tonumber(attr("T_StaminaRecover")) or 0)) / (perk.has("UpdraftHeart") and 2 or 1) end
-- flying sideways costs too, and in thin air it empties the bar in seconds
local function flatCost(dist, y)
	-- Slipstream: cheaper after 3 s of fast flight (a carried pet can slow us under the speed it asks for)
	local slip = tonumber(attr("T_Slipstream")) or 0
	if slip > 0 and carryCount() == 0 then
		local lead = C.Flight.Speed * (tonumber(wing().Speed) or 1) * 0.9 * ((C.SkyTree and tonumber(C.SkyTree.SlipSeconds) or 3) + 1)
		if dist > lead then dist = lead + (dist - lead) * (1 - slip) end
	end
	return dist * C.ThinAirAt(math.max(0, y)) * C.Stamina.HorizontalCostPerStud * (tonumber(wing().CostMult) or 1)
		* (1 - (tonumber(attr("T_CostForward")) or 0)) * (1 - (tonumber(attr("T_CostAll")) or 0)) * 1.1
end
local function islandList()
	if islands then return islands end
	islands = {}
	for _, tier in ipairs(C.World.Tiers) do
		for i = 1, tier.Count do
			local ok, p = pcall(C.IslandPosition, tier, i)
			if ok and typeof(p) == "Vector3" then islands[#islands + 1] = p end
		end
	end
	return islands
end
local function speeds()
	local w = wing()
	local flat = C.Flight.Speed * (tonumber(w.Speed) or 1)
	local down = C.Flight.DescendSpeed * (tonumber(w.Descend) or 1)
	local okD, dive = pcall(function() return FlightMod.DiveSpeed(flat) end)
	return flat * 0.9, C.Flight.ClimbSpeed * (tonumber(w.Climb) or 1) * 0.9, down * 0.9, math.max(down * 0.9, okD and (tonumber(dive) or 0) * 0.8 or 0)
end
local function downTime(y) local _, _, down, dive = speeds(); return math.max(0, y - 120) / dive + 120 / down + 4 end
local function tripTime(y0, y1, stops)
	local _, up = speeds()
	return (stops.t or math.max(0, y1 - y0) / up) + downTime(y1) + 10
end
-- Simulate one climb: press Sunburst from height h upward whenever a charge is ready. Up to the highest island ever
-- landed on (BestY) an active Sunburst makes climbing free, above it half price. Returns cost, r1, r2 at the top.
local SEG = 40
local function simClimb(y0, y1, r1, r2, h, cap, up, cd)
	local t, active, cost, y = 0, 0, 0, y0
	while y < y1 do
		local top = math.min(y + SEG, y1)
		if active <= 0 and y >= h then
			if r1 <= t then active, r1 = 14.5, t + cd elseif r2 <= t then active, r2 = 14.5, t + cd end
		end
		local c = climbCost(y, top)
		if active > 0 then c *= top <= cap and 0 or 0.5 end
		local dt = (top - y) / up
		cost += c; t += dt; active -= dt; y = top
	end
	return cost, math.max(0, r1 - t), math.max(0, r2 - t)
end
-- cheapest moment to start pressing: try every 200 studs of the climb
local legMemo, legKey = {}, nil
local function bestLeg(y0, y1, r1, r2, lim)
	y0, y1 = math.floor(y0 / SEG) * SEG, math.ceil(y1 / SEG) * SEG
	if not sunburst() then
		return climbCost(y0, y1), r1, r2, nil
	end
	local cap = tonumber(attr("BestY")) or 0
	local _, up = speeds()
	if y1 <= y0 then return 0, r1, r2, nil end
	if lim then
		local plain = climbCost(y0, y1)
		local dt = (y1 - y0) / up
		if plain <= lim * 0.6 then return plain, math.max(0, r1 - dt), math.max(0, r2 - dt), nil end -- cheap leg: keep the charges
		local free = math.max(y0, math.min(cap, y1))
		if climbCost(free, y1) * 0.5 > lim then return math.huge, r1, r2, nil end
	end
	local cd = abilityCooldown()
	local key = ("%d|%.1f|%.1f|%s"):format(cap, up, cd, ("%s|%s|%s"):format(tostring(wing().CostMult), tostring(attr("T_CostClimb")), tostring(attr("T_CostAll"))))
	if key ~= legKey then legKey, legMemo = key, {} end
	local id = ("%d|%d|%d|%d"):format(y0, y1, math.ceil(math.min(r1, 99) / 5), math.ceil(math.min(r2, 99) / 5))
	local m = legMemo[id]
	if not m then
		for h = y0, math.max(y0, y1 - SEG), 200 do
			local c, a, b = simClimb(y0, y1, r1, r2, h, cap, up, cd)
			if not m or c < m[1] then m = {c, a, b, h} end
		end
		legMemo[id] = m or {0, r1, r2, y0}
		m = legMemo[id]
	end
	return m[1], m[2], m[3], m[4]
end
-- ---- trip planner ----
local function startY()
	if FlightMod and type(FlightMod.Launch) == "function" then
		return math.max(GROUND, C.World.TrampolineTopY + (tonumber(attr("LaunchHeight")) or 0) - 30)
	end
	return GROUND
end
-- Surge wings press at PRESS of the bar (never earlier: a refill just before an island is wasted), in the plan and in the air.
local PRESS = 0.35
-- one climb with a full bar: returns bar left, r1, r2, seconds, burst height; nil = the bar would hit the floor
local function flyLeg(y0, y1, r1, r2, mx, side, floor, slow)
	local _, up = speeds()
	up *= slow
	local bar = 1 - side / mx
	if bar < floor then return nil end
	if y1 <= y0 then return bar, r1, r2, 3, nil end
	local refill, T = surge(), (y1 - y0) / up
	if not refill then
		local c, a, b, h = bestLeg(y0, y1, r1, r2, mx)
		bar -= c / mx
		if bar < floor then return nil end
		return bar, a, b, T, h
	end
	local cd, t, y = abilityCooldown(), 0, y0
	while y < y1 do
		local top = math.min(y + SEG, y1)
		bar -= climbCost(y, top) / mx
		t += (top - y) / up
		y = top
		if bar <= PRESS then
			if r1 <= t then bar += refill; r1 = t + cd elseif r2 <= t then bar += refill; r2 = t + cd end
		end
		if bar < floor then return nil end
	end
	return bar, math.max(0, r1 - T), math.max(0, r2 - T), T, nil
end
local tierRows = nil
local function tiers() -- islands grouped by height, lowest first
	if tierRows then return tierRows end
	local list = table.clone(islandList())
	table.sort(list, function(a, b) return a.Y < b.Y end)
	tierRows = {}
	for _, isle in ipairs(list) do
		local row = tierRows[#tierRows]
		if row and isle.Y - row[1].Y <= 45 then row[#row + 1] = isle else tierRows[#tierRows + 1] = {isle} end
	end
	return tierRows
end
local function flat(a, b) return Vector3.new(a.X - b.X, 0, a.Z - b.Z).Magnitude end
-- waiting choices on an island: go now / until one charge is back / until both are
local function waits(r1, r2, onIsle)
	local out = {{0, 0}}
	if not onIsle or not charged() then return out end
	local lo, hi = math.min(r1, r2), math.max(r1, r2)
	if lo > 0 and lo < 200 then out[#out + 1] = {lo, 1} end
	if hi > 0 and hi < 200 then out[#out + 1] = {hi, 2} end
	return out
end
-- every way up from y0: for each island height the few best (time, charge) arrivals
local ladderMemo = {}
local function ladder(y0, origin, onIsle, mx, floor, slow)
	local r1, r2 = charges()
	local key = ("%d|%s|%.4g|%.2f|%.2f|%d|%d|%s"):format(y0 // 20, tostring(origin), mx, floor, slow, math.min(r1, 999) // 3, math.min(r2, 999) // 3, tostring(wing().Name))
	local memo = ladderMemo[key]
	if memo and os.clock() - memo.at < 3 then return memo.nodes end
	local nodes = {{{t = 0, r1 = r1, r2 = r2, y = y0, pos = origin, isle = onIsle}}}
	for _, row in ipairs(tiers()) do
		if row[1].Y > y0 + 60 then
			local new = {}
			for _, node in ipairs(nodes) do
				for _, L in ipairs(node) do
					local isle, near = nil, math.huge
					for _, q in ipairs(row) do local d = flat(q, L.pos); if d < near then isle, near = q, d end end
					local side = flatCost(near, L.y + 60)
					for _, w in ipairs(waits(L.r1, L.r2, L.isle)) do
						local bar, a, b, T, h = flyLeg(L.y, isle.Y + 50, math.max(0, L.r1 - w[1]), math.max(0, L.r2 - w[1]), mx, side, floor, slow)
						if bar then
							-- the rest itself: descent to the ground of the island + refill (3 s for a full bar)
							local rest = 3 + (1 - bar) * perk.refill()
							local rush = tonumber(attr("T_AbilityRush")) or 0 -- landing takes seconds off the cooldown
							if a <= b then a -= rush else b -= rush end
							new[#new + 1] = {t = L.t + w[1] + T + rest, r1 = math.max(0, a - rest), r2 = math.max(0, b - rest),
								y = isle.Y, pos = isle, isle = true, from = L, wait = w[2], burst = h}
						end
					end
				end
			end
			table.sort(new, function(p, q) return p.t < q.t end)
			local keep = {}
			for _, n in ipairs(new) do
				local worse = false
				for _, q in ipairs(keep) do
					if q.t + math.min(q.r1, q.r2) <= n.t + math.min(n.r1, n.r2) + 1 and q.t + math.max(q.r1, q.r2) <= n.t + math.max(n.r1, n.r2) + 1 then worse = true break end
				end
				if not worse then keep[#keep + 1] = n end
				if #keep >= 5 then break end
			end
			if #keep > 0 then nodes[#nodes + 1] = keep end
		end
	end
	ladderMemo[key] = {at = os.clock(), nodes = nodes}
	local count = 0
	for k, m in pairs(ladderMemo) do count += 1; if os.clock() - m.at > 10 then ladderMemo[k] = nil end end
	return nodes
end
-- Best plan from y0 to y1: list of rest stops {pos, burst}, .first = charges to wait for before leaving the origin,
-- .t = seconds, .left = bar at the target. Trades time against arriving with a fuller bar (more pets per trip).
local function route(y0, y1, bar, at, origin, maxT)
	local _, mx = stamina()
	mx = bar or mx
	local holding = carryCount() > 0
	local floor, slow = holding and perk.guard(0.27, 0.15) or 0.1, 1
	if holding then
		local cs = tonumber(attr("CarryScale")) or 1
		local okC, m = pcall(C.CarrySpeedMult, cs)
		slow = okC and tonumber(m) or 1
	end
	local best, bestScore, bestW, bestH
	local start = origin or Vector3.new(0, y0, 0)
	for _, node in ipairs(ladder(y0, start, origin ~= nil, mx, floor, slow)) do
		for _, L in ipairs(node) do
			if L.y < y1 + 40 or L.from == nil then
				local side = (at and flatCost(flat(at, L.pos), L.y + 60) or 0) + flatCost(80, y1)
				for _, w in ipairs(waits(L.r1, L.r2, L.isle)) do
					local left, _, _, T, h = flyLeg(L.y, y1, math.max(0, L.r1 - w[1]), math.max(0, L.r2 - w[1]), mx, side, math.max(floor, perk.guard(0.22, 0.15)), slow)
					if left then
						local t = L.t + w[1] + T + (at and flat(at, L.pos) / (speeds()) * 0.5 or 0)
						local score = t + 80 * (1 - left)
						if t <= (maxT or 235) and (not bestScore or score < bestScore) then
							best, bestScore, bestW, bestH = L, score, w[2], h
							best.total, best.leftBar = t, left
						end
					end
				end
			end
		end
	end
	if not best then return nil end
	local stops = {t = best.total, left = best.leftBar, burst = bestH, first = 0}
	local need, L = bestW, best
	while L.from do
		table.insert(stops, 1, {pos = L.pos, burst = L.burst, wait = need})
		need, L = L.wait, L.from
	end
	stops.first = need
	return stops
end
-- stamina needed before y1 becomes reachable within one sky cycle
local function needFor(y1)
	local _, mx = stamina()
	local maxT = 265 - downTime(y1)
	if route(startY(), y1, mx, nil, nil, maxT) then return mx end
	local lo, hi = mx, mx
	for _ = 1, 30 do
		lo, hi = hi, hi * 1.3
		if route(startY(), y1, hi, nil, nil, maxT) then
			for _ = 1, 4 do
				local mid = (lo + hi) / 2
				if route(startY(), y1, mid, nil, nil, maxT) then hi = mid else lo = mid end
			end
			return hi
		end
		task.wait()
	end
	return nil
end
-- move at (or under) the wing's own speed until within `near` of goal(); returns true on arrival
function flyTo(goal, near, step, burst)
	local h = hrp()
	if not h then return false end
	local flat, up, down, dive = speeds()
	local pos = h.Position
	while alive() and e.flyOn and h.Parent do
		local dt = math.min(Run.Heartbeat:Wait(), 0.1)
		local g = goal()
		if not g then return false end
		if (g - pos).Magnitude <= near then return true end
		if exhausted() then return false end
		local holding = carryCount() > 0
		if pos.Y > 4600 and g.Y - pos.Y > -300 then
			local st, mx = stamina()
			if st < mx * (holding and perk.guard(0.25, 0.1) or 0.06) then
				if surge() and abilityLeft() <= 0 then useAbility() else vst.saved = os.clock() return false end
			end
		end
		local fv, dy = Vector3.new(g.X - pos.X, 0, g.Z - pos.Z), g.Y - pos.Y
		if dy > 20 and surge() then
			local st, mx = stamina()
			if st <= mx * PRESS then useAbility() end
		end
		if burst and pos.Y >= burst and dy > 20 and not abilityActive() then useAbility() end
		local speed = flat
		if sunburst() and abilityActive() then speed *= tonumber((ability()).SpeedMult) or 1 end
		local slow = 1
		local cs = tonumber(attr("CarryScale")) or 0
		if cs > 2 and carryCount() > 0 then local okC, m = pcall(C.CarrySpeedMult, cs); slow = okC and tonumber(m) or 1; speed *= slow end
		local mv = Vector3.zero
		-- going down: dive first, cross over where the air is thick and cheap
		if fv.Magnitude > 0.01 and not (dy < -300 and pos.Y > 4600) then mv = fv.Unit * math.min(fv.Magnitude, speed * dt) end
		local vy = math.clamp(dy, -(dy < -120 and dive or down) * dt, up * slow * dt)
		pos += mv + Vector3.new(0, vy, 0)
		h.CFrame = CFrame.new(pos)
		h.AssemblyLinearVelocity = (mv + Vector3.new(0, vy, 0)) / math.max(dt, 1 / 240)
		if step then step(pos) end
	end
	return false
end
local function landOn(isle, burst)
	local rp = RaycastParams.new()
	rp.FilterType = Enum.RaycastFilterType.Exclude
	rp.FilterDescendantsInstances = {plr.Character}
	local hit
	if not flyTo(function() return isle + Vector3.new(0, 50, 0) end, 6, nil, burst) then return false end
	hit = workspace:Raycast(isle + Vector3.new(0, 50, 0), Vector3.new(0, -140, 0), rp)
	local top = (hit and hit.Position or isle) + Vector3.new(0, 3, 0)
	if not flyTo(function() return top end, 1.5) then return false end
	local h, t0 = hrp(), os.clock()
	while alive() and e.flyOn and h and h.Parent and os.clock() - t0 < 12 do
		h.AssemblyLinearVelocity = Vector3.new(0, -4, 0)
		local st, mx = stamina()
		if st >= mx * 0.95 and os.clock() - t0 > 0.5 then return true end
		Run.Heartbeat:Wait()
	end
	return false
end
local function waitCharges(n)
	local h, t0 = hrp(), os.clock()
	while n > 0 and alive() and e.flyOn and h and h.Parent and os.clock() - t0 < 110 do
		local a, b = charges()
		local ready = (a <= 0 and 1 or 0) + (b <= 0 and 1 or 0)
		if ready >= n then break end
		vst.status = ("พักเกาะ รอสกิล %d/%d (อีก %d วิ)"):format(ready, n, math.ceil(n > 1 and math.max(a, b) or math.min(a, b)))
		h.AssemblyLinearVelocity = Vector3.new(0, -4, 0)
		Run.Heartbeat:Wait()
	end
end
-- fly the stops; after each landing plan again with the real bar, charges and position of the target
local function followStops(stops, getPos, label)
	while #stops > 0 do
		local stop = stops[1]
		vst.status = ("บินไป %s · พักเกาะสูง %d (เหลือ %d จุดพัก)"):format(label, stop.pos.Y, #stops)
		if not landOn(stop.pos, stop.burst) then return nil end
		local p = getPos()
		if not p then return nil end
		local _, mx = stamina()
		if carryCount() > 0 then
			local okD, dm = pcall(C.CarryDrainMult, tonumber(attr("CarryScale")) or 1)
			mx /= math.max(1, okD and tonumber(dm) or 1.5)
		end
		local _, left = skyClock()
		local plan = route(stop.pos.Y, p.Y, mx, p, stop.pos, left - downTime(p.Y) - 8)
		if not plan then return nil end
		waitCharges(plan.first)
		stops = plan
	end
	return stops
end
local function pickRare(fromY, bar, isle)
	local best, bestInc, bestStops
	local floorInc = flightFloor(carryCount())
	local phase, left = skyClock()
	if phase < 4 or left < 20 then return nil end -- fresh pets are still spawning / fog is close
	for _, inst in ipairs(PetsFolder:GetChildren()) do
		local A = inst:GetAttributes()
		if (RAR_ORDER[rarityOf(A)] or 0) >= GUARD_ORDER and A.State == "Wild" and (tonumber(A.CarrierUserId) or 0) == 0
			and ((tonumber(A.ReservedFor) or 0) == 0 or A.ReservedFor == plr.UserId)
			and (vst.skip[inst.Name] or 0) < os.clock() and incomeOf(A) > floorInc then
			local p, inc = petPos(A), incomeOf(A)
			if p and (not bestInc or inc > bestInc) then
				local stops
				if bar then 
					local h = hrp()
					local _, mx = stamina()
					local lvl = p.Y < fromY - 300 and p.Y + 300 or math.max(fromY, p.Y) -- lower targets: dive first, cross down there
					local need = climbCost(fromY, p.Y) * 1.2
						+ (h and flatCost(Vector3.new(p.X - h.Position.X, 0, p.Z - h.Position.Z).Magnitude + 60, lvl) or math.huge) * 1.2
					stops = bar - need >= mx * perk.guard(0.35, 0.18) and {} or nil
				else
					local lim, extra = nil, math.max(0, 65 - (os.clock() - lastWarp))
					if isle then -- on from a rest stop with pets in hand: they add drain, and the bar must stay above the guard
						local _, mx = stamina()
						local okD, dm = pcall(C.CarryDrainMult, tonumber(attr("CarryScale")) or 1)
						lim, extra = mx / math.max(1, okD and tonumber(dm) or 1.5), 12
					end
					if not isle then extra += 14 end -- glide to the trampoline + launch
					stops = route(fromY, p.Y, lim, p, isle, left - extra - downTime(p.Y) - 8)
				end
				if stops and bar and tripTime(fromY, p.Y, stops) > left then stops = nil end
				if stops then best, bestInc, bestStops = inst, inc, stops end
			end
		end
	end
	return best, bestStops, bestInc
end
-- next pet of the same trip: straight from here, or after a rest on the island below, whichever pays more
local function pickNext()
	local h = hrp()
	if not h then return nil end
	local st, mx = stamina()
	local a, as, ai = pickRare(h.Position.Y, st)
	local rest
	for _, isle in ipairs(islandList()) do
		if isle.Y < h.Position.Y + 5 and isle.Y > 4200 and (not rest or isle.Y > rest.Y + 40
			or (math.abs(isle.Y - rest.Y) <= 40 and (isle - h.Position).Magnitude < (rest - h.Position).Magnitude)) then
			if st - flatCost(Vector3.new(isle.X - h.Position.X, 0, isle.Z - h.Position.Z).Magnitude + 40, isle.Y + 300) * 1.3 >= mx * perk.guard(0.3, 0.15) then rest = isle end
		end
	end
	if rest then
		local b, bs, bi = pickRare(rest.Y, nil, rest)
		if b and (not a or bi > ai * 1.2) then
			table.insert(bs, 1, {pos = rest, wait = bs.first})
			return b, bs
		end
	end
	return a, as
end
local dream = {at = -99}
local function nextGoal()
	if os.clock() - dream.at < 15 then return dream.text end
	dream.at, dream.text = os.clock(), nil
	local low, lowY
	for _, inst in ipairs(PetsFolder:GetChildren()) do
		local A = inst:GetAttributes()
		if A.State == "Wild" and (RAR_ORDER[rarityOf(A)] or 0) >= GUARD_ORDER and incomeOf(A) > flightFloor() then
			local p = petPos(A)
			if p and (not lowY or p.Y < lowY) then low, lowY = A, p.Y end
		end
	end
	local need = low and needFor(lowY)
	if need then dream.text = ("เป้าถัดไป %s %s/วิ สูง %d ต้องมีแรง ~%s (มี %s)"):format(low.Species, short(incomeOf(low)), lowY, short(need), short(select(2, stamina()))) end
	return dream.text
end
-- the home trampoline throws you LaunchHeight studs up for free (3,004 in ~9 s at level 8, flying takes ~58 s)
local function launchOnce(toY)
	local h = hrp()
	if not h or not FlightMod or type(FlightMod.Launch) ~= "function" then return false end
	local top = C.World.TrampolineTopY
	local t0 = os.clock()
	if not flyTo(function() if os.clock() - t0 > 12 then return nil end return Vector3.new(0, top + 4, 0) end, 1) then return false end
	local full = tonumber(attr("LaunchHeight")) or 0
	local want = math.max(45, toY - top)
	local y0 = h.Position.Y
	local ok, res = pcall(FlightMod.Launch, 1, nil, want < full and want or nil)
	restoreCaps()
	if not ok or not res then return false end
	local peak, t1 = y0, os.clock()
	while alive() and e.flyOn and h.Parent and os.clock() - t1 < 20 do
		Run.Heartbeat:Wait()
		peak = math.max(peak, h.Position.Y)
		if h.Position.Y < peak - 400 then break end -- pulled back down
		if os.clock() - t1 > 1 and (h.AssemblyLinearVelocity.Y < 12 or h.Position.Y >= top + want) then break end
	end
	vst.launch = ("%d studs / %.1f วิ"):format(peak - y0, os.clock() - t1)
	return peak - y0 > 40, peak
end
-- a launch can end with the character back on the ground (seen once: 6,432 up, then down again); climbing 14,000 studs
-- from there takes three minutes, so launch again instead
local function launchUp(toY)
	for try = 1, 3 do
		local ok, peak = launchOnce(toY)
		if not ok then return false end
		task.wait(0.15)
		local t0 = os.clock()
		while alive() and not hrp() and os.clock() - t0 < 6 do task.wait(0.1) end
		local h = hrp()
		if h and h.Position.Y >= peak - 400 then return true end
		vst.fell = (vst.fell or 0) + 1
		push(vst.log, ("ดีดถึง %d แล้วโดนดึงกลับมาที่ %d · ดีดใหม่"):format(peak, h and h.Position.Y or 0))
		if not h or try == 3 or not e.flyOn then return false end
		if h.Position.Y > GROUND + 400 then return false end -- still up there: just fly on
		task.wait(1)
	end
	return false
end
local ust = {status = "ปิดอยู่", buys = 0, molts = 0, ascends = 0, log = {}}
-- Ascend = pay stamina + cash at the altar (7,700 studs); pets and bonuses stay. Pay only with 3.2B stamina to spare,
-- so the high islands stay in reach, and only while no pet is worth a flight.
local ASC_KEEP = 3.2e9
local ASC_SHARE = 0.1 -- the bonus is small (additive to the boost), so a level is only worth it at <= 10% of the stamina
local function ascendTarget(nx) return math.max(nx.Stamina + math.max(ASC_KEEP, C.Ascension.StaminaFloor or 0), nx.Stamina / ASC_SHARE) end
local function ascendCost()
	local lvl = math.floor(tonumber(attr("AscLevel")) or 0)
	local nx = C.AscendNext(lvl)
	if not nx then return nil, lvl, false end
	local ready = (tonumber(attr("StaminaStat")) or 0) >= ascendTarget(nx)
		and (tonumber(attr("Money")) or 0) >= nx.Cash
	return nx, lvl, ready
end
local function ascendTrip(onlyLevel)
	local nx, lvl, ready = ascendCost()
	if not nx or not ready or carryCount() > 0 or (onlyLevel and lvl + 1 ~= onlyLevel) then return false, "not ready" end
	local altar = C.Ascension.AltarPos
	local spot = Vector3.new(altar.X, altar.Y + 8, altar.Z)
	local stops = route(startY(), spot.Y, nil, spot)
	local _, left = skyClock()
	if not stops or tripTime(startY(), spot.Y, stops) + 10 > left then return false, "no time" end
	fire("Current", false)
	ust.status = "บินไปแท่นบูชา"
	vst.status = ust.status
	launchUp(stops[1] and stops[1].pos.Y + 40 or spot.Y - 20)
	stops = followStops(stops, function() return spot end, "แท่นบูชา")
	local ok = stops ~= nil
	local done, why = false, "ไปไม่ถึงแท่น"
	ok = ok and flyTo(function() return Vector3.new(spot.X, math.max(spot.Y, hrp().Position.Y), spot.Z) end, 4, nil, stops.burst)
	if ok then
		local h, t0 = hrp(), os.clock()
		while h and h.Parent and os.clock() - t0 < 1 do h.AssemblyLinearVelocity = Vector3.zero Run.Heartbeat:Wait() end
		nx, lvl, ready = ascendCost()
		if nx and ready and (not onlyLevel or lvl + 1 == onlyLevel) then
			local res, info = invoke("Ascend", "Ascend")
			local tw = os.clock()
			repeat task.wait(0.2) until (tonumber(attr("AscLevel")) or 0) > lvl or os.clock() - tw > 4
			done = (tonumber(attr("AscLevel")) or 0) > lvl
			why = done and "ok" or tostring(res) .. " " .. (type(info) == "table" and tostring(info.Reason or info.Error or "") or tostring(info))
		else
			why = "เงินหรือแรงไม่พอแล้ว"
		end
	end
	if done then ust.ascends += 1 end
	push(ust.log, done and ("Ascend → ระดับ %d"):format(lvl + 1) or "Ascend ไม่สำเร็จ: " .. why)
	ust.status = done and "Ascend แล้ว" or why
	vst.status = "บินกลับบ้าน"
	flyTo(function() return HOME end, 2)
	task.wait(1.5)
	return done, why
end
-- pets circle on a fixed path: aim at where the pet will be on arrival, a straight line instead of circling after it
local function petAhead(A, from)
	local p = petPos(A)
	if not p then return nil end
	local side, up, down, dive = speeds()
	local aim = p
	for _ = 1, 4 do
		local dy = aim.Y - from.Y
		local eta = Vector3.new(aim.X - from.X, 0, aim.Z - from.Z).Magnitude / side
		local climb = dy > 0 and dy / up or -dy / (dy < -120 and dive or down)
		eta = dy > 80 and eta + climb or math.max(eta, climb)
		if eta < 0.4 then return p end
		local ok, q = pcall(Util.PetPosition, A, serverNow() + math.min(eta, 200))
		if not ok or typeof(q) ~= "Vector3" then return p end
		aim = q
	end
	return aim
end
local function rareTrip()
	fire("Current", false)
	local strikes0 = tonumber((snap().Stats or {}).Strikes) or 0
	local inst, stops = pickRare(startY(), nil)
	if not inst then return end
	vst.trips += 1
	local gotNow = 0
	do
		local p0 = petPos(inst:GetAttributes())
		vst.status = "โดดแทรมโพลีนขึ้นไป"
		if p0 then
			local want = stops[1] and stops[1].pos.Y + 40 or p0.Y - 20
			launchUp(want)
			local h = hrp()
			if h and h.Position.Y < math.min(want, startY()) - 600 then inst, stops = pickRare(h.Position.Y, nil) end -- lower than planned: plan again from here
		end
	end
	while inst and alive() and e.flyOn do
		local name = tostring(inst:GetAttribute("Species"))
		local label = ("%s · %s · %s/วิ"):format(name, RAR_TH[rarityOf(inst:GetAttributes())] or "?", short(incomeOf(inst:GetAttributes())))
		stops = followStops(stops, function()
			if not inst.Parent or inst:GetAttribute("State") ~= "Wild" then return nil end
			return petPos(inst:GetAttributes())
		end, label)
		local ok = stops ~= nil
		if ok then
			vst.status = "บินไป " .. label
			local c0, tries, last = carryCount(), 0, 0
			local function goal()
				if not inst.Parent or inst:GetAttribute("State") ~= "Wild" then return nil end
				local h = hrp()
				local p = h and petAhead(inst:GetAttributes(), h.Position)
				if not p then return nil end
				-- cross sideways while still low, where the air costs little, then climb
				local side = Vector3.new(p.X - h.Position.X, 0, p.Z - h.Position.Z).Magnitude
				if side > 60 and p.Y - h.Position.Y > 80 then return Vector3.new(p.X, math.max(h.Position.Y, GROUND + 60), p.Z) end
				return p
			end
			local function late() local h = hrp(); local _, left = skyClock(); return h and left < downTime(h.Position.Y) + 4 end
			flyTo(function() if (tries > 0 and carryCount() > c0) or tries >= 3 or late() then return nil end return goal() end, 0.5, function(pos)
				local p = inst.Parent and petPos(inst:GetAttributes())
				if p and tries == 0 and (p - pos).Magnitude > 40 then c0 = math.max(c0, carryCount()) end -- picked up on the way, not the target
				if p and (p - pos).Magnitude <= 6 and os.clock() - last > 0.8 then
					last = os.clock(); tries += 1
					fire("Catch", inst.Name)
				end
			end, stops.burst)
			-- the game also catches by itself inside CatchRadius, so a catch can land with tries == 0
			local tw = os.clock()
			repeat task.wait(0.1) until carryCount() > c0 or os.clock() - tw > 1.5
			local gone = not inst.Parent or inst:GetAttribute("State") ~= "Wild"
			if carryCount() > c0 and (tries > 0 or gone) then
				vst.skip[inst.Name] = os.clock() + 120 -- its State attribute lags behind, never pick it twice
				vst.caught += 1
				gotNow += 1
				push(vst.log, "จับได้ " .. label)
			else
				vst.skip[inst.Name] = os.clock() + 120
				push(vst.log, (tries > 0 and "เซิร์ฟเวอร์ไม่ให้จับ " or (not inst.Parent or inst:GetAttribute("State") ~= "Wild") and "มีคนเอาไปก่อน " or late() and "เวลาไม่พอก่อนหมอกลง ถอยก่อน " or exhausted() and "แรงหมดกลางทาง " or vst.saved and os.clock() - vst.saved < 4 and "แรงใกล้หมด ถอยก่อนเพ็ทหลุด " or "ไปไม่ถึง ") .. label)
				if tries >= 3 then vst.blocked = os.clock() + 180 end
			end
		else
			vst.skip[inst.Name] = os.clock() + 120
		end
		if (tonumber((snap().Stats or {}).Strikes) or 0) > strikes0 then
			e.flyOn = false; sv()
			push(vst.log, "เซิร์ฟเวอร์เตือน ปิดโหมดนี้ให้แล้ว")
			break
		end
		if vst.blocked or exhausted() or carryCount() >= carryCap() then break end
		inst, stops = pickNext()
	end
	-- fly back down (no warp) and land at home
	vst.status = "บินกลับบ้าน"
	local t0, h = os.clock(), hrp()
	local had, slipped = carryCount(), exhausted() and not perk.has("GravityGrip")
	if h and e.flyOn then flyTo(function() return HOME end, 2) end
	h = hrp()
	while alive() and h and h.Parent and carryCount() > 0 and os.clock() - t0 < 300 do
		h.AssemblyLinearVelocity = Vector3.new(0, exhausted() and -60 or -8, 0)
		if h.Position.Y < GROUND + 12 then break end
		task.wait(0.2)
	end
	if exhausted() and not perk.has("GravityGrip") then slipped = true end
	if gotNow > 0 and (slipped or had < gotNow) then
		vst.lost = (vst.lost or 0) + math.max(1, gotNow - had)
		push(vst.log, ("⚠ แรงหมด เพ็ทหลุดมือ %d ตัว"):format(math.max(1, gotNow - had)))
	elseif had > 0 then
		vst.home = (vst.home or 0) + had
		push(vst.log, ("ถึงบ้านครบ %d ตัว"):format(had))
	end
	task.wait(1.5)
end
task.spawn(function()
	while alive() do
		if e.flyOn and hrp() then
			if vst.blocked and os.clock() > vst.blocked then vst.blocked = nil end
			if vst.blocked then
				vst.status = "พักก่อน เซิร์ฟเวอร์ไม่ให้จับ"
			elseif carryCount() > 0 then
				vst.status = "รอส่งเพ็ทที่ถืออยู่"
				if not e.farmOn then withBody("fly", bankHome) end
			elseif petTotal() >= bagCap() then
				vst.status = "กระเป๋าเต็ม"
			elseif not pickRare(startY(), nil) then
				local _, left = skyClock()
				vst.status = ("ฟ้ารีเซ็ตใน %d วิ · "):format(math.max(0, left) + C.SkyReset.FogSeconds) .. (nextGoal() or ("รอตัวเกิน %s/วิ"):format(short(flightFloor())))
			else
				withBody("fly", function()
					local st, mx = stamina()
					if st < mx * 0.9 then bankHome(true) end
					while alive() and e.flyOn and os.clock() - lastWarp < 65 do
						local rest = 65 - (os.clock() - lastWarp)
						vst.status = ("พักวาร์ปก่อนบิน %d วิ"):format(rest)
						if e.rideOn and rest > 6 and not riding() then ride() end
						task.wait(0.5)
					end
					if e.flyOn then rareTrip() end
				end)
			end
		else
			vst.status = "ปิดอยู่"
		end
		task.wait(1)
	end
end)

-- sky feathers: WILD PETS drop them when a flying character is within Feathers.SkyRange (50), worth more by rarity:
-- stay next to the rarest unguarded pet and touch every feather that falls
local kst = {status = "ปิดอยู่", got = 0}
task.spawn(function()
	while alive() do
		local idleFarm = not e.farmOn or pst.status:find("รอตัวใหม่") ~= nil
		if e.skyOn and warpAllowed() and idleFarm and hrp() and carryCount() == 0 then
			withBody("sky", function()
				local st, mx = stamina()
				if exhausted() or st < mx * 0.35 then kst.status = "กลับบ้านเติมแรง"; bankHome(true) end
				kst.status = "ลอยรอขนนก"
				local f0, t0 = tonumber(attr("Feathers")) or 0, os.clock()
				local host, rank
				for _, inst in ipairs(PetsFolder:GetChildren()) do
					local A = inst:GetAttributes()
					if wanted(A, true) then
						local p, o = petPos(A), RAR_ORDER[rarityOf(A)] or 0
						if p and p.Y > 80 and p.Y <= ceiling() and (not rank or o > rank) then host, rank = inst, o end
					end
				end
				if not host then kst.status = "ไม่มีเพ็ทให้ตาม" task.wait(1) return end
				kst.status = "ตาม " .. tostring(host:GetAttribute("Species"))
				while alive() and e.skyOn and not exhausted() and host.Parent and host:GetAttribute("State") == "Wild" and os.clock() - t0 < 12 do
					local p = petPos(host:GetAttributes())
					if not p then break end
					pin(p + Vector3.new(0, 4, 16), 0.15)
					sweepFeathers(90, "Sky")
				end
				kst.got += math.max(0, (tonumber(attr("Feathers")) or 0) - f0)
				if not e.skyOn then bankHome() end
			end)
			task.wait(0.1)
		else
			kst.status = e.skyOn and "เก็บระหว่างจับเพ็ท" or "ปิดอยู่"
			task.wait(0.5)
		end
	end
end)

-- feathers on their own (farm off): sweep the pens, then go back to where the character stood
task.spawn(function()
	while alive() do
		if e.featherOn and mover ~= "fly" and warpAllowed() and (not e.farmOn or carryCount() == 0) and hrp() then
			local n = 0
			for _, p in pairs(featherPiles()) do if p.Kind == "Pen" then n += 1 end end
			if n > 0 and os.clock() - fst.last >= (tonumber(e.featherEvery) or 20) then
				fst.status = ("เก็บขนนก %d กอง"):format(n)
				withBody("feather", function()
					local back = hrp().CFrame
					sweepFeathers(nil, "Pen")
					pin(back.Position, 0.1)
				end)
			else
				fst.status = n > 0 and ("รอรอบถัดไป · มี %d กอง"):format(n) or "ยังไม่มีขนนก"
			end
		else
			fst.status = "ปิดอยู่"
		end
		task.wait(1)
	end
end)

-- ------------------------------------------------------------------ claims
local cst = {status = "ปิดอยู่", claims = 0, log = {}, tIndex = 0, tFree = 0, tDaily = 0}
task.spawn(function()
	while alive() do
		if e.claimOn then
			cst.status = "เช็คของฟรี"
			pcall(function()
				local gifts = snap().Gifts or {}
				local claimed = gifts.Claimed or {}
				local play = tonumber(attr("GiftPlaytime")) or 0
				for i, g in ipairs(C.PlaytimeGifts or {}) do
					if not claimed[tostring(i)] and play >= (tonumber(g.Minutes) or 0) * 60 then
						local ok = invoke("ClaimGift", i)
						if ok then cst.claims += 1; push(cst.log, ("รับของขวัญเวลาเล่น #%d"):format(i)) end
						task.wait(0.5)
					end
				end
			end)
			pcall(function()
								local today = math.floor(serverNow() / 86400)
				if type(attr("DailyDay")) == "number" and attr("DailyDay") < today and os.clock() - cst.tDaily > 60 then
					cst.tDaily = os.clock()
					local ok = invoke("ClaimDaily")
					if ok then cst.claims += 1; push(cst.log, "รับรางวัลรายวัน") end
				end
			end)
			if os.clock() - cst.tIndex > 30 and (next(snap().IndexRewards or {}) or next(snap().ZoneRewards or {})) then
				cst.tIndex = os.clock()
				local got = invoke("IndexClaim", "All")
				local n = type(got) == "table" and #(got.Species or {}) + #(got.Zones or {}) or 0
				if n > 0 then cst.claims += n; push(cst.log, ("รับรางวัล Index %d ชิ้น"):format(n)) end
			end
			if (attr("FreePet") or "") ~= "" and os.clock() - cst.tFree > 90 then
				cst.tFree = os.clock()
				local ok, info = invoke("FreePet", "Check")
				if ok and type(info) == "table" and info.InGroup then
					local name = attr("FreePet")
					if invoke("FreePet", "Claim") then cst.claims += 1; push(cst.log, "รับเพ็ทฟรี " .. tostring(name)) end
					cst.free = nil
				else
					cst.free = ("เพ็ทฟรี %s รออยู่ · ต้องเข้ากลุ่ม %s ก่อน"):format(tostring(attr("FreePet")), tostring(C.FreePet and C.FreePet.GroupName or "ของเกม"))
				end
			end
			cst.status = "รอรอบถัดไป"
		else
			cst.status = "ปิดอยู่"
		end
		task.wait(10)
	end
end)

-- ------------------------------------------------------------------ christmas event
local xst = {deer = "ปิดอยู่", del = "ปิดอยู่", found = 0, delivered = 0, log = {}, skip = {}, retry = 0}
local function deerFound()
	local t, n = {}, 0
	for m in string.gmatch(attr("XmasRd") or "", "%d+") do if not t[tonumber(m)] then t[tonumber(m)] = true; n += 1 end end
	return t, n
end
local function xmasOpen()
	local ok, on = pcall(function()
		local st = C.XmasState()
		return st.Open and C.XmasGamesOn(workspace:GetServerTimeNow(), st.Games)
	end)
	return ok and on and true or false
end
local function counterPos()
	local w = workspace:FindFirstChild("GrowWingsWorld")
	local isl = w and w:FindFirstChild("Islands") and w.Islands:FindFirstChild("ChristmasIsland")
	local p = isl and isl:FindFirstChild("Point_Counter", true)
	return p and (p:IsA("Attachment") and p.WorldPosition or p.Position) or nil
end
task.spawn(function()
	while alive() do
		if e.deerOn then
			pcall(function()
				local have, n = deerFound()
				if n >= 9 then xst.deer = "ครบ 9/9 แล้ว" return end
				if not xmasOpen() then xst.deer = "อีเวนต์ยังไม่เปิด/จบแล้ว" return end
				local folder = RS:FindFirstChild("GrowWingsXmas") and RS.GrowWingsXmas:FindFirstChild("Reindeer")
				xst.deer = ("เจอแล้ว %d/9"):format(n)
				for i = 1, 9 do
					local spot = folder and folder:FindFirstChild("R" .. i)
					if spot and not have[i] and (xst.skip[i] or 0) < os.clock() and e.deerOn and carryCount() == 0 then
						withBody("deer", function()
							local back = hrp().CFrame
							pin(spot.Position + Vector3.new(0, 5, 0), 0.5)
							local ok, info = invoke("Xmas", "Reindeer", i)
							if ok then
								xst.found += 1
								push(xst.log, ("เจอกวางตัวที่ %d %s"):format(i, type(info) == "table" and tostring(info.Text or "") or ""))
							else
								xst.skip[i] = os.clock() + 60
								push(xst.log, ("กวาง %d: %s"):format(i, tostring(info)))
							end
							pin(back.Position, 0.1)
						end)
						task.wait(0.5)
					end
				end
			end)
		else
			xst.deer = "ปิดอยู่"
		end
		task.wait(3)
	end
end)
task.spawn(function()
	while alive() do
		if e.deliverOn and carryCount() == 0 and hrp() then
			pcall(function()
				local phase, x, y, z = string.match(attr("XmasDel") or "", "^(%d)|([^,]+),([^,]+),([^,]+)$")
				if phase then
					local to = phase == "1" and Vector3.new(tonumber(x), tonumber(y), tonumber(z)) or counterPos()
					if not to then return end
					xst.del = phase == "1" and "เอาพัสดุไปส่ง" or "กลับไปที่เคาน์เตอร์"
					local was = attr("XmasDel")
					withBody("deliver", function()
						local t0 = os.clock()
						repeat pin(to + Vector3.new(0, 4, 0), 0.3) until attr("XmasDel") ~= was or os.clock() - t0 > 3 or not e.deliverOn
					end)
					if attr("XmasDel") ~= was then
						if phase ~= "1" then xst.delivered += 1; push(xst.log, "ส่งพัสดุสำเร็จ") end
					else
						task.wait(10)
					end
				elseif not xmasOpen() then
					xst.del = "อีเวนต์ยังไม่เปิด/จบแล้ว"
				elseif os.clock() > xst.retry then
					local at = counterPos()
					if not at then return end
					withBody("deliver", function()
						local back = hrp().CFrame
						pin(at + Vector3.new(0, 4, 0), 0.5)
						local ok, why = invoke("Xmas", "Deliver")
						xst.retry = os.clock() + (ok and 5 or 60)
						xst.del = ok and "รับพัสดุแล้ว" or ("รอ: " .. tostring(why))
						if not ok then pin(back.Position, 0.1) end
					end)
				end
			end)
		elseif not e.deliverOn then
			xst.del = "ปิดอยู่"
		end
		task.wait(1)
	end
end)

-- ------------------------------------------------------------------ upgrades / sky tree / molt / ascend
local function upgCost(name)
	local ok, c = pcall(Util.UpgradeCost, name, tonumber(attr(UPG_ATTR[name] or "")) or 0)
	return ok and tonumber(c) or nil
end
task.spawn(function()
	while alive() do
		if e.upgOn then
			local money = tonumber(attr("Money")) or 0
			local keep = tonumber(e.upgKeep) or 0
			local bestName, bestCost
			for _, name in ipairs(e.upgList or {}) do
				local c = upgCost(name)
				local okL, lock = pcall(C.UpgradeLockZone, name, tonumber(attr(UPG_ATTR[name] or "")) or 0, tonumber(attr("BestY")) or 0)
				if okL and lock then c = nil end
				if c and (not bestCost or c < bestCost) then bestName, bestCost = name, c end
			end
			if bestName and money - bestCost >= keep then
				local ok, why = invoke("Upgrade", bestName)
				if ok then
					ust.buys += 1
					push(ust.log, ("อัป %s ($%s)"):format(UPG_TH[bestName] or bestName, short(bestCost)))
				else
					ust.status = "อัปไม่ได้: " .. tostring(why)
					task.wait(5)
				end
				task.wait(0.3)
			else
				ust.status = bestName and ("รอเงิน $%s สำหรับ %s"):format(short(bestCost), UPG_TH[bestName] or bestName) or (#(e.upgList or {}) == 0 and "ยังไม่ได้เลือกอัปเกรด" or "ที่เลือกเต็ม/ติดล็อกโซนแล้ว")
				task.wait(1)
			end
		else
			task.wait(1)
		end
	end
end)
-- Sky Tree: best value first. A node's gain is the relative improvement it gives (5% climb cost on top of 25% = 6.7%),
-- weighted by how much this script gets out of that stat; a node behind others is judged with the whole path to it.
local tst = {status = "ปิดอยู่", buys = 0}
function tst.gain(node)
	local v, have = tonumber(node.Value) or 0, tonumber(attr("T_" .. tostring(node.Stat))) or 0
	local st = node.Stat
	if st == "Carry" then return math.log((carryCap() + v) / carryCap()) end
	if st == "CostAll" or st == "CostClimb" or st == "CostForward" or st == "CostGlide" then
		local w = ({CostAll = 1.1, CostClimb = 1, CostForward = 0.15, CostGlide = 0.05})[st]
		return w * math.log(math.max(0.05, 1 - have) / math.max(0.05, 1 - have - v))
	end
	if st == "GravityGrip" or st == "Echo" then return 0.4 end
	if st == "SecondWind" or st == "UpdraftHeart" or st == "Homing" then return 0.12 end
	local w = ({Income = 1, CurrentPower = 0.6, Luck = 0.6, MutMagnet = 0.3, AbilityCD = 0.5, FeatherValue = 0.2, FeatherRate = 0.2,
		SkyFeather = 0.03, StaminaRecover = 0.05, OfflinePct = 0.1, NightShift = 0.2, GoldenFeathers = 0.2, GoldenPen = 0.3})[st]
	if w then return w * math.log((1 + have + v) / (1 + have)) end
	return 0.01 -- PvP, sight and other comfort nodes: last
end
-- returns the node to buy now, its price, and the node it is on the way to
local function treeNext()
	local T = C.SkyTree
	if not T then return nil end
	local own, up = {}, {}
	for m in string.gmatch(attr("TreeOwned") or "", "[^,]+") do own[m] = true end
	for n, a in pairs(UPG_ATTR) do up[n] = tonumber(attr(a)) or 0 end
	local bestY = tonumber(attr("BestY")) or 0
	local function price(node) return tonumber(T.Price(node, T.CreepFor(node, own))) end
	-- unowned nodes from here to the target, first one to buy first; nil = blocked (spine upgrade, zone lock, hidden)
	local function path(node, out, depth)
		if T.Owns(node, own, up) then return out end
		if depth > 12 or node.Kind == "Spine" or C.NodeHidden(node) or C.NodeLockZone(node, bestY) or not price(node) then return nil end
		if not T.CanReach(node, own, up) then
			for _, id in ipairs(node.Needs) do
				local sub = T.Nodes[id] and path(T.Nodes[id], node.AnyNeed and table.clone(out) or out, depth + 1)
				if node.AnyNeed then
					if sub then out = sub break end
				elseif not sub then
					return nil
				end
			end
		end
		out[#out + 1] = node
		return out
	end
	local best, goal, score
	for _, node in ipairs(T.List) do
		if node.Kind ~= "Start" and node.Kind ~= "Spine" and not T.Owns(node, own, up) then
			local way = path(node, {}, 0)
			if way and #way > 0 then
				local g, c = 0, 0
				for _, n in ipairs(way) do g += tst.gain(n); c += price(n) end
				if c > 0 and (not score or g / c > score) then best, goal, score = way[1], node, g / c end
			end
		end
	end
	return best, best and price(best), goal
end
-- money left alone: the user's own floor, plus the Ascend fee once the stamina for it is nearly there
function tst.keep()
	local keep = tonumber(e.upgKeep) or 0
	if e.ascOn then
		local nx = ascendCost()
		if nx and (tonumber(attr("StaminaStat")) or 0) >= ascendTarget(nx) * 0.85 then keep = math.max(keep, tonumber(nx.Cash) or 0) end
	end
	return keep
end
function tst.advice()
	if tst.advAt and os.clock() - tst.advAt < 5 then return tst.adv end
	tst.advAt = os.clock()
	local ok, node, cost, goal = pcall(treeNext)
	if not ok or not node then tst.adv = ok and "ซื้อครบแล้ว/ติดล็อก" or "คำนวณไม่ได้" return tst.adv end
	tst.adv = ("%s ($%s)%s%s"):format(tostring(node.Name), short(cost), goal ~= node and " → เพื่อไปถึง " .. tostring(goal.Name) or "",
		(tonumber(attr("Money")) or 0) - cost >= tst.keep() and " · เงินพอแล้ว" or "")
	return tst.adv
end
task.spawn(function()
	while alive() do
		if e.treeOn then
			local okT, node, cost = pcall(treeNext)
			if not okT then
				tst.status = "error: " .. tostring(node)
			elseif not node then
				tst.status = "ไม่มีช่องที่ซื้อได้ตอนนี้"
			elseif (tonumber(attr("Money")) or 0) - cost < tst.keep() then
				tst.status = ("รอเงิน $%s ซื้อ %s"):format(short(cost), tostring(node.Name or node.Id))
			else
				local ok, why = invoke("SkyTree", "Buy", node.Id)
				if ok then
					tst.buys += 1
					tst.advAt = nil
					push(ust.log, ("Sky Tree: %s ($%s)"):format(tostring(node.Name or node.Id), short(cost)))
				else
					tst.status = "ซื้อไม่ได้: " .. tostring(why)
					task.wait(5)
				end
			end
		else
			tst.status = "ปิดอยู่"
		end
		task.wait(1)
	end
end)
task.spawn(function()
	while alive() do
		if e.moltOn and carryCount() == 0 then
			pcall(function()
				local stage = tonumber(attr("Stage")) or 1
				if C.Stages and stage < #C.Stages then
					local cost = C.Stage(stage + 1).Cost
					if (tonumber(attr("Feathers")) or 0) >= cost and Feathers and Feathers.NestPosition then
						local nest = Feathers.NestPosition()
						if typeof(nest) == "Vector3" then
							withBody("molt", function()
								local back = hrp() and hrp().CFrame
								pin(nest + Vector3.new(0, 3, 4), 0.4)
								fire("Molt")
								local t0 = os.clock()
								repeat task.wait(0.2) until (tonumber(attr("Stage")) or 1) > stage or os.clock() - t0 > 12
								if (tonumber(attr("Stage")) or 1) > stage then
									ust.molts += 1
									push(ust.log, ("Molt → ขั้น %d (ใช้ขนนก %s)"):format(stage + 1, short(cost)))
								else
									push(ust.log, "Molt ไม่สำเร็จ จะลองใหม่")
								end
								if back and not e.farmOn then pin(back.Position, 0.1) end
							end)
						end
					end
				end
			end)
		end
		if e.ascOn and e.flyOn and carryCount() == 0 and os.clock() > (ust.ascRetry or 0) then
			local _, _, ready = ascendCost()
			if ready and not pickRare(startY(), nil) then
				ust.ascRetry = os.clock() + 20
				withBody("fly", function()
					local done, why = ascendTrip()
					if not done and why ~= "no time" and why ~= "not ready" then ust.ascRetry = os.clock() + 600 end
				end)
			end
		end
		task.wait(2)
	end
end)

-- ---------------------------------------------------------------- Anti-AFK
pcall(function()
	local VU = game:GetService("VirtualUser")
	conns[#conns + 1] = plr.Idled:Connect(function()
		if not e.antiAfk then return end
		pcall(function()
			VU:CaptureController()
			VU:ClickButton2(Vector2.new())
		end)
	end)
end)

-- ---------------------------------------------------------------------- UI
restoreCaps()
local okL, Lib = pcall(function()
	return loadstring(game:HttpGet("https://github.com/biggaboy212/Maclib/releases/latest/download/maclib.txt"))()
end)
if not okL or not Lib then warn("[GWS] MacLib failed: " .. tostring(Lib)) return end
if not alive() then return end
local Win = Lib:Window({Title = "Grow Wings!", Subtitle = "จับเพ็ท · ขนนก · อัปเกรด", DragStyle = 1, ShowUserInfo = true, AcrylicBlur = false})
getgenv().__GWSW = Win
local TG = Win:TabGroup()
local Tabs = {
	Farm = TG:Tab({Name = "จับเพ็ท", Image = "rbxassetid://10723407389"}),
	Feather = TG:Tab({Name = "ขนนก", Image = "rbxassetid://10709769841"}),
	Grow = TG:Tab({Name = "อัปเกรด/โต", Image = "rbxassetid://10723346959"}),
	Free = TG:Tab({Name = "ของฟรี", Image = "rbxassetid://10723434711"}),
	Settings = TG:Tab({Name = "Settings", Image = "rbxassetid://10734950309"}),
}
local function setText(lbl, txt) restoreCaps(); pcall(function() lbl:UpdateName(txt) end) end
local function picked(v)
	local out = {}
	for k, on in pairs(type(v) == "table" and v or {}) do
		local label = type(k) == "number" and on or (on and k)
		if type(label) == "string" then out[#out + 1] = label end
	end
	return out
end
local function preset(sec, name, values, fmt, current, flag, set)
	local opts, def = {}, nil
	for i, v in ipairs(values) do
		opts[i] = fmt(v)
		if v == current then def = i end
	end
	return sec:Dropdown({Name = name, Multi = false, Required = true, Options = opts, Default = def or 1, Callback = function(v)
		local i = table.find(opts, type(v) == "string" and v or picked(v)[1])
		if i then set(values[i]); sv() end
	end}, flag)
end

-- farm tab
local FL = Tabs.Farm:Section({Side = "Left"})
FL:Header({Text = "Auto จับเพ็ท"})
FL:Toggle({Name = "Auto จับเพ็ท + พากลับบ้าน", Default = e.farmOn, Callback = function(v) e.farmOn = v; sv() end}, "GWSFarm")
local rarOpts, rarOf = {}, {}
for _, r in ipairs(SAFE_RARS) do
	local lbl = ("%s (%s)"):format(r, RAR_TH[r] or r)
	rarOpts[#rarOpts + 1] = lbl
	rarOf[lbl] = r
end
local rarDef = {}
for _, r in ipairs(e.farmRars or {}) do
	for lbl, rr in pairs(rarOf) do if rr == r then rarDef[#rarDef + 1] = lbl end end
end
FL:Dropdown({Name = "└ จับระดับ", Multi = true, Required = false, Options = rarOpts, Default = rarDef, Callback = function(v)
	local out = {}
	for _, lbl in ipairs(picked(v)) do if rarOf[lbl] then out[#out + 1] = rarOf[lbl] end end
	e.farmRars = out; sv()
end}, "GWSFarmRars")
preset(FL, "└ เลือกตัวไหนก่อน", {"income", "new", "near"}, function(v) return v == "income" and "รายได้สูงสุดก่อน" or v == "new" and "ชนิดที่ยังไม่เคยจับก่อน (ได้แรงเพิ่ม)" or "ใกล้สุดก่อน" end, e.farmPick, "GWSFarmPick", function(v) e.farmPick = v end)
preset(FL, "└ ความสูงไม่เกิน", {0, 2500, 4000, 7000, 9000}, function(v) return v == 0 and "ไม่จำกัด" or (v .. " studs") end, tonumber(e.farmMaxY) or 0, "GWSFarmMaxY", function(v) e.farmMaxY = v end)
FL:Toggle({Name = "└ ระดับที่เลือกหมด ให้จับระดับอื่นแทน", Default = e.farmFallback, Callback = function(v) e.farmFallback = v; sv() end}, "GWSFallback")
FL:Toggle({Name = "└ จับเฉพาะตัวที่ทำเงินมากกว่าในคอก", Default = e.betterOnly, Callback = function(v) e.betterOnly = v; sv() end}, "GWSBetter")
FL:Header({Text = "Cosmic ขึ้นไป (บินจริง ไม่วาร์ป)"})
FL:Toggle({Name = "Auto บินไปจับ Cosmic+ ที่ทำเงินสุดที่บินถึง", Default = e.flyOn, Callback = function(v) e.flyOn = v; sv() end}, "GWSFly")
FL:Toggle({Name = "└ ใช้สกิลปีกอัตโนมัติ (คำนวณจังหวะ Sunburst / Aurora Surge ให้)", Default = e.abilOn, Callback = function(v) e.abilOn = v; sv() end}, "GWSAbil")
FL:Header({Text = "คอก"})
FL:Toggle({Name = "Auto เอาตัวที่ดีสุดลงคอก (Equip Best)", Default = e.penBest, Callback = function(v) e.penBest = v; sv() end}, "GWSPenBest")
FL:Label({Text = "ต่ำกว่า Cosmic: วาร์ปจับ\nCosmic ขึ้นไป: เซิร์ฟเวอร์เตะคนวาร์ป เลยบินด้วยความเร็วปีกและพักเติมแรงบนเกาะ"})
FL:Header({Text = "ฝึกแรง"})
FL:Toggle({Name = "Auto ขี่กระแสลมตอนว่าง (เพิ่มสตามิน่าถาวร)", Default = e.rideOn, Callback = function(v) e.rideOn = v; sv() end}, "GWSRide")
FL:Header({Text = "Rebirth ครั้งต่อไป"})
local rebirthLbl = FL:Label({Text = "-"})
local FR = Tabs.Farm:Section({Side = "Right"})
FR:Header({Text = "สถานะ"})
local farmLbl = FR:Label({Text = "-"})
local farmLogLbl = FR:Label({Text = "-"})

-- feather tab
local EL = Tabs.Feather:Section({Side = "Left"})
EL:Header({Text = "Auto เก็บขนนก"})
EL:Toggle({Name = "Auto เก็บขนนกที่คอก (วาร์ปเก็บทุกกอง)", Default = e.featherOn, Callback = function(v) e.featherOn = v; sv() end}, "GWSFeather")
preset(EL, "└ เก็บทุก (ตอนไม่ได้ฟาร์ม)", {10, 20, 60}, function(v) return v .. " วิ" end, tonumber(e.featherEvery) or 20, "GWSFeatherEvery", function(v) e.featherEvery = v end)
EL:Toggle({Name = "Auto เก็บขนนกบนฟ้า (ตามเพ็ทป่าระดับสูงสุด)", Default = e.skyOn, Callback = function(v) e.skyOn = v; sv() end}, "GWSSky")
EL:Button({Name = "เก็บตอนนี้", Callback = function()
	task.spawn(function()
		withBody("feather", function()
			local back = hrp() and hrp().CFrame
			sweepFeathers(nil, "Pen")
			if back and not e.farmOn then pin(back.Position, 0.1) end
		end)
	end)
end})
EL:Label({Text = "เซิร์ฟเวอร์ให้ขนนกเมื่อตัวอยู่ใกล้กอง ~9 studs\nเลยวาร์ปแวะทุกกองแป๊บเดียวแล้วกลับที่เดิม (ตอนฟาร์มจะเก็บตอนพาเพ็ทเข้าบ้าน)"})
local ER = Tabs.Feather:Section({Side = "Right"})
ER:Header({Text = "สถานะ"})
local featherLbl = ER:Label({Text = "-"})

-- grow tab
local UL = Tabs.Grow:Section({Side = "Left"})
UL:Header({Text = "Auto อัปเกรด (ใช้เงิน)"})
UL:Toggle({Name = "Auto อัปเกรด (ซื้ออันที่ถูกสุดก่อน)", Default = false, Callback = function(v) e.upgOn = v; sv() end}, "GWSUpg")
local upgOpts, upgOf = {}, {}
for _, n in ipairs(UPGRADES) do upgOpts[#upgOpts + 1] = UPG_TH[n] or n; upgOf[UPG_TH[n] or n] = n end
local upgDef = {}
for _, n in ipairs(e.upgList or {}) do upgDef[#upgDef + 1] = UPG_TH[n] or n end
UL:Dropdown({Name = "└ อัปอะไรบ้าง", Multi = true, Required = false, Options = upgOpts, Default = upgDef, Callback = function(v)
	local out = {}
	for _, lbl in ipairs(picked(v)) do if upgOf[lbl] then out[#out + 1] = upgOf[lbl] end end
	e.upgList = out; sv()
end}, "GWSUpgList")
preset(UL, "└ เก็บเงินไว้อย่างน้อย", {0, 1e6, 1e9, 1e12}, function(v) return v == 0 and "ไม่เก็บ" or ("$" .. short(v)) end, tonumber(e.upgKeep) or 0, "GWSUpgKeep", function(v) e.upgKeep = v end)
UL:Toggle({Name = "Auto Sky Tree (ซื้อช่องที่คุ้มสุดก่อน)", Default = false, Callback = function(v) e.treeOn = v; sv() end}, "GWSTree")
UL:Header({Text = "Molt / Ascend"})
UL:Toggle({Name = "Auto Molt (ใช้ขนนกโตขั้นถัดไป)", Default = false, Callback = function(v) e.moltOn = v; sv() end}, "GWSMolt")
UL:Toggle({Name = "Auto Ascend (บินไปแท่นบูชา จ่ายแรง+เงิน เฉพาะตอนคุ้ม เพ็ทอยู่ครบ ต้องเปิดโหมดบิน · จำค่าไว้)", Default = e.ascOn, Callback = function(v) e.ascOn = v; sv() end}, "GWSAsc")
UL:Label({Text = "หน้านี้ใช้เงิน/ขนนก เลยปิดเองทุกครั้งที่โหลดสคริปต์ (ยกเว้น Auto Ascend)"})
local UR = Tabs.Grow:Section({Side = "Right"})
UR:Header({Text = "สถานะ"})
local growLbl = UR:Label({Text = "-"})

-- free tab
local CL = Tabs.Free:Section({Side = "Left"})
CL:Header({Text = "Auto รับของฟรี"})
CL:Toggle({Name = "Auto รับ (ของขวัญเวลาเล่น · รายวัน · Index · เพ็ทฟรี)", Default = e.claimOn, Callback = function(v) e.claimOn = v; sv() end}, "GWSClaim")
CL:Header({Text = "อีเวนต์คริสต์มาส"})
CL:Toggle({Name = "Auto หากวางเรนเดียร์ (9 ตัว)", Default = e.deerOn, Callback = function(v) e.deerOn = v; sv() end}, "GWSDeer")
CL:Toggle({Name = "Auto ส่งพัสดุ", Default = e.deliverOn, Callback = function(v) e.deliverOn = v; sv() end}, "GWSDeliver")
local CR = Tabs.Free:Section({Side = "Right"})
CR:Header({Text = "สถานะ"})
local claimLbl = CR:Label({Text = "-"})

-- settings
local S = Tabs.Settings:Section({Side = "Left"})
S:Keybind({Name = "เปิด/ปิด UI", Blacklist = false, Default = Enum.KeyCode.RightShift,
	Callback = function() pcall(function() Win:SetState(not Win:GetState()) end) end}, "GWSToggleUI")
S:Toggle({Name = "Anti-AFK", Default = e.antiAfk, Callback = function(v) e.antiAfk = v; sv() end}, "GWSAntiAfk")
S:Label({Text = "ตั้งค่าเซฟที่: " .. SF})

-- live text
-- income per minute of a stat, from its rises only (payments and one-off jumps are ignored)
local gain = {}
task.spawn(function()
	local keys, last = {"StaminaStat", "Money", "Feathers"}, {}
	for _, k in ipairs(keys) do gain[k] = {} end
	while alive() do
		for _, k in ipairs(keys) do
			local v, l = tonumber(attr(k)), last[k]
			if v and l then
				local up = v - l
				if up < 0 or (k == "StaminaStat" and up > l * 0.05) then up = 0 end
				table.insert(gain[k], up)
				if #gain[k] > 60 then table.remove(gain[k], 1) end
			end
			last[k] = v
		end
		task.wait(5)
	end
end)
local function perMin(k)
	local t, sum = gain[k] or {}, 0
	if #t < 6 then return nil end
	for _, v in ipairs(t) do sum += v end
	return sum / (#t * 5) * 60
end
local function eta(k, target)
	local left = target - (tonumber(attr(k)) or 0)
	if left <= 0 then return 0, "ครบแล้ว" end
	local rate = perMin(k)
	if not rate then return math.huge, "กำลังวัดความเร็ว" end
	if rate <= 0 then return math.huge, "ยังไม่เพิ่มเลย" end
	local m = left / rate
	if m > 6000 then return m, "อีกนานกว่า 100 ชม." end
	return m, m >= 60 and ("อีก ~%d ชม. %d นาที"):format(m // 60, m % 60) or ("อีก ~%d นาที"):format(math.ceil(m))
end
local told = {}
local function rebirthText()
	local out = {}
	local nx, lvl = ascendCost()
	if nx then
		local target = ascendTarget(nx)
		local a, at = eta("StaminaStat", target)
		local b, bt = eta("Money", nx.Cash)
		local ready = a == 0 and b == 0
		out[#out + 1] = ready and ("✅ Ascend %d: ทำได้เลย คุ้มแล้ว"):format(lvl + 1)
			or ("⏳ Ascend %d: ยังไม่ควร · %s"):format(lvl + 1, a >= b and at or bt)
		out[#out + 1] = ("   แรง %s / %s (%s) · จ่ายจริง %s"):format(short(attr("StaminaStat")), short(target), at, short(nx.Stamina))
		out[#out + 1] = ("   เงิน $%s / $%s (%s)"):format(short(attr("Money")), short(nx.Cash), bt)
		if ready and told.asc ~= lvl then
			told.asc = lvl
			pcall(function() Win:Notify({Title = "Ascend ได้แล้ว", Description = ("ขั้น %d คุ้มที่จะทำแล้ว"):format(lvl + 1), Lifetime = 12}) end)
		end
	else
		out[#out + 1] = "Ascend: เต็มทุกขั้นแล้ว"
	end
	local stage = tonumber(attr("Stage")) or 1
	if C.Stages and stage < #C.Stages then
		local cost = C.Stage(stage + 1).Cost
		local a, at = eta("Feathers", cost)
		out[#out + 1] = (a == 0 and "✅ Molt %d: ทำได้เลย แรง +50%%" or "⏳ Molt %d: " .. at .. " · ได้แรง +50%%"):format(stage + 1)
		out[#out + 1] = ("   ขนนก %s / %s"):format(short(attr("Feathers")), short(cost))
		if a == 0 and told.molt ~= stage then
			told.molt = stage
			pcall(function() Win:Notify({Title = "Molt ได้แล้ว", Description = ("ขั้น %d พร้อมแล้ว"):format(stage + 1), Lifetime = 12}) end)
		end
	end
	return table.concat(out, "\n")
end
local function farmText()
	return table.concat({
		"วาร์ปจับ: " .. pst.status,
		("บินจับ Cosmic+: %s · ถึงบ้าน %d ตัว / %d เที่ยว · สกิล %d ครั้ง"):format(vst.status, vst.home or 0, vst.trips, vst.abil or 0),
		("จับได้ %d · พาเข้าบ้าน %d · จับพลาด %d · ถืออยู่ %d/%d"):format(pst.caught, pst.banked, pst.fails, carryCount(), carryCap()),
		("สตามิน่า %d%% · กลับเติม %d ครั้ง%s"):format(math.floor(stamina() / select(2, stamina()) * 100), pst.refills, pst.ceil < math.huge and (" · พักโซนสูงกว่า " .. math.floor(pst.ceil)) or ""),
		("ฝึกแรง: %s · แรงสูงสุด %s%s"):format(rst.status, short(select(2, stamina())), rst.base and os.clock() - rst.at > 20 and (" · +%s/นาที"):format(short((select(2, stamina()) - rst.base) / (os.clock() - rst.at) * 60)) or ""),
		("กระเป๋า %d/%s · จัดคอกไป %d ครั้ง"):format(petTotal(), tostring(snap().InventoryCap or "?"), penState.runs),
		("เงิน $%s · รายได้ %s"):format(short(attr("Money")), tostring(plr:FindFirstChild("leaderstats") and plr.leaderstats:FindFirstChild("Income") and plr.leaderstats.Income.Value or "-")),
	}, "\n")
end
local function featherText()
	local n = 0
	for _ in pairs(featherPiles()) do n += 1 end
	return table.concat({
		"คอก: " .. fst.status,
		("บนฟ้า: %s · ได้ %s"):format(kst.status, short(kst.got)),
		("ขนนก %s · กองที่รอ %d · เก็บไป %d รอบ · ได้ %s"):format(short(attr("Feathers")), n, fst.sweeps, short(fst.got)),
	}, "\n")
end
local function growText()
	local stage = tonumber(attr("Stage")) or 1
	local nextCost = "-"
	pcall(function() if C.Stages and stage < #C.Stages then nextCost = short(C.Stage(stage + 1).Cost) end end)
	local parts = {}
	for _, n in ipairs(UPGRADES) do parts[#parts + 1] = ("%s Lv%s ($%s)"):format(UPG_TH[n] or n, tostring(attr(UPG_ATTR[n] or "") or "?"), short(upgCost(n))) end
	local out = {
		"อัปเกรด: " .. ust.status,
		("Sky Tree: %s · ซื้อไป %d"):format(tst.status, tst.buys),
		"└ ช่องคุ้มสุดตอนนี้: " .. tst.advice(),
		table.concat(parts, "\n"),
		("ขั้น %d · Molt ถัดไปใช้ขนนก %s · Ascend ระดับ %s"):format(stage, nextCost, tostring(attr("AscLevel") or 0)),
		("ซื้อไป %d · Molt %d · Ascend %d"):format(ust.buys, ust.molts, ust.ascends),
	}
	for _, l in ipairs(ust.log) do out[#out + 1] = l end
	return table.concat(out, "\n")
end
local function claimText()
	local out = {"สถานะ: " .. cst.status, ("รับไป %d ครั้ง · เวลาเล่น %d นาที"):format(cst.claims, math.floor((tonumber(attr("GiftPlaytime")) or 0) / 60))}
	if cst.free then out[#out + 1] = cst.free end
	out[#out + 1] = "กวาง: " .. xst.deer
	out[#out + 1] = ("พัสดุ: %s · ส่งแล้ว %d"):format(xst.del, xst.delivered)
	for _, l in ipairs(cst.log) do out[#out + 1] = l end
	for _, l in ipairs(xst.log) do out[#out + 1] = l end
	return table.concat(out, "\n")
end
task.spawn(function()
	while alive() do
		pcall(function() setText(farmLbl, farmText()) end)
		pcall(function() setText(farmLogLbl, (#vst.log + #pst.log) > 0 and (table.concat(vst.log, "\n") .. "\n" .. table.concat(pst.log, "\n")) or "-") end)
		pcall(function() setText(featherLbl, featherText()) end)
		pcall(function() setText(growLbl, growText()) end)
		pcall(function() setText(rebirthLbl, rebirthText()) end)
		pcall(function() setText(claimLbl, claimText()) end)
		task.wait(0.5)
	end
end)

getgenv().__GWSd = {perk = perk, tst = tst, treeNext = treeNext, flatCost = flatCost, ladder = ladder, ride = ride, riding = riding, rebirthText = rebirthText, ascendCost = ascendCost, ascendOnce = function(level) return withBody("fly", function() return table.pack(ascendTrip(level)) end) end, startY = startY, rst = rst, needFor = needFor, route = route, charges = charges, bestLeg = bestLeg, nextGoal = nextGoal, vst = vst, pickRare = pickRare, pickNext = pickNext, weakestPen = weakestPen, pst = pst, fst = fst, kst = kst, cst = cst, xst = xst, ust = ust, tst = tst, pen = penState, treeNext = treeNext}
restoreCaps()
pcall(function() Tabs.Farm:Select() end)
pcall(function()
	Win.onUnloaded(function()
		for _, c in ipairs(conns) do pcall(function() c:Disconnect() end) end
		if getgenv().__GWS == G then getgenv().__GWS = G + 1 end
	end)
end)
task.spawn(function()
	while alive() do task.wait(1) end
	for _, c in ipairs(conns) do pcall(function() c:Disconnect() end) end
end)
