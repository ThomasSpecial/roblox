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
	farmOn = false, farmRars = {"Legendary", "Mythic"}, farmPick = "income", farmMaxY = 7000,
	featherOn = false, featherEvery = 20,
	claimOn = false, upgOn = false, upgList = {}, upgKeep = 0,
	moltOn = false, ascOn = false, antiAfk = false,
}
local e = {}
pcall(function() if isfile and isfile(SF) then local t = HS:JSONDecode(readfile(SF)); if type(t) == "table" then e = t end end end)
for k, v in pairs(DEFAULTS) do if e[k] == nil then e[k] = v end end
e.upgOn, e.moltOn, e.ascOn = false, false, false -- spend cash / feathers or reset progress: never resume on load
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
local function incomeOf(A) local sp = speciesOf(A); return (sp and tonumber(sp.Income) or 0) * (tonumber(A.Size) or 1) end
local function snap() return Store.Snapshot or {} end

-- hold the character still at a spot for a moment (the server reads position on its own tick)
local function pin(pos, seconds)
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
local function sweepFeathers(maxDist)
	local h = hrp()
	if not h then return 0 end
	local stops = {}
	for _, p in pairs(featherPiles()) do
		if type(p) == "table" and typeof(p.Base) == "Vector3" and p.State ~= "Fly" then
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
-- teleporting up is charged as climbing (cost per stud x ThinAir, steep above ~2,500): learn how high one trip
-- from a full bar can go; an Exhausted trip lowers it, every clean catch nudges it back up
pst.ceil = math.max(1200, math.min(2800, tonumber(attr("BestY")) or 2800))
local function stamina() return tonumber(attr("Stamina")) or 0, math.max(tonumber(attr("MaxStamina")) or 1, 1) end
local function exhausted() return attr("FlightState") == "Exhausted" end
getgenv().__GWSp = pst
local function wanted(A)
	if A.State ~= "Wild" then return false end
	if (tonumber(A.OwnerUserId) or 0) ~= 0 and A.OwnerUserId ~= plr.UserId then return false end
	if (tonumber(A.CarrierUserId) or 0) ~= 0 then return false end
	if (tonumber(A.ReservedFor) or 0) ~= 0 and A.ReservedFor ~= plr.UserId and serverNow() < (tonumber(A.ReservedUntil) or 0) then return false end
	if (tonumber(A.TutorialOwner) or 0) ~= 0 and A.TutorialOwner ~= plr.UserId then return false end
	local r = rarityOf(A)
	local o = RAR_ORDER[r]
	if not o or o >= GUARD_ORDER then return false end -- the server guards these against teleport catches
	return setOf(e.farmRars)[r] == true
end
local function pickTarget()
	local h = hrp()
	if not h then return nil end
	local best, bestScore
	local now = os.clock()
	for _, inst in ipairs(PetsFolder:GetChildren()) do
		if (pst.skip[inst.Name] or 0) < now then
			local A = inst:GetAttributes()
			if wanted(A) then
				local p = petPos(A)
				if p and p.Y <= math.min(tonumber(e.farmMaxY) or 7000, pst.ceil) then
					local score = e.farmPick == "near" and -(p - h.Position).Magnitude or incomeOf(A)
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

task.spawn(function()
	while alive() do
		if e.farmOn and hrp() then
			local ok, err = pcall(function()
				local st, mx = stamina()
				if exhausted() or st < mx * 0.35 then
					pst.status = "สตามิน่าหมด กลับบ้านเติม"
					pst.refills += 1
					bankHome(true)
					if e.featherOn then sweepFeathers(400) end
					return
				end
				if carryCount() >= carryCap() then
					pst.status = "พาเพ็ทกลับบ้าน"
					bankHome(true)
					if e.featherOn then fst.status = "เก็บขนนกที่คอก"; sweepFeathers(400) end
					return
				end
				local inst = pickTarget()
				if not inst then
					pst.status = "ไม่มีเพ็ทระดับที่เลือก (หรือสูงเกินกำหนด)"
					if carryCount() > 0 then bankHome() end
					task.wait(1)
					return
				end
				local A = inst:GetAttributes()
				pst.target = ("%s · %s · รายได้ %s/วิ"):format(tostring(A.Species), RAR_TH[rarityOf(A)] or rarityOf(A), short(incomeOf(A)))
				pst.status = "จับ " .. pst.target
				local py = (petPos(A) or Vector3.zero).Y
				local got = grab(inst)
				if exhausted() then
					pst.ceil = math.max(800, math.min(pst.ceil, py) - 200)
					push(pst.log, ("หมดแรงที่สูง %d → เพดานใหม่ %d"):format(py, pst.ceil))
				elseif got then
					pst.ceil = math.min(tonumber(e.farmMaxY) or 7000, pst.ceil + 25)
				end
				if got then
					pst.caught += 1
					push(pst.log, "จับได้ " .. pst.target)
				else
					pst.fails += 1
					pst.skip[inst.Name] = os.clock() + 15
				end
			end)
			if not ok then pst.status = "error: " .. tostring(err) task.wait(1) end
			task.wait(0.05)
		else
			pst.status = "ปิดอยู่"
			task.wait(0.4)
		end
	end
end)

-- feathers on their own (farm off): sweep the pens, then go back to where the character stood
task.spawn(function()
	while alive() do
		if e.featherOn and not e.farmOn and hrp() then
			local n = 0
			for _ in pairs(featherPiles()) do n += 1 end
			if n > 0 and os.clock() - fst.last >= (tonumber(e.featherEvery) or 20) then
				fst.status = ("เก็บขนนก %d กอง"):format(n)
				local back = hrp().CFrame
				pcall(sweepFeathers)
				pin(back.Position, 0.1)
			else
				fst.status = n > 0 and ("รอรอบถัดไป · มี %d กอง"):format(n) or "ยังไม่มีขนนก"
			end
		elseif e.featherOn then
			fst.status = "เก็บระหว่างพาเพ็ทเข้าบ้าน"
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
				local d = snap().Daily or {}
				local today = math.floor(serverNow() / 86400)
				if (tonumber(d.Day) or 0) < today and os.clock() - cst.tDaily > 60 then
					cst.tDaily = os.clock()
					local ok = invoke("ClaimDaily")
					if ok then cst.claims += 1; push(cst.log, "รับรางวัลรายวัน") end
				end
			end)
			if os.clock() - cst.tIndex > 120 then
				cst.tIndex = os.clock()
				local ok = invoke("IndexClaim", "All")
				if type(ok) == "table" then cst.claims += 1; push(cst.log, "รับรางวัล Index") end
			end
			if os.clock() - cst.tFree > 90 then
				cst.tFree = os.clock()
				local can = invoke("FreePet", "Check")
				if can == true or (type(can) == "table" and (can.Ready or can.Can or can.Ok)) then
					local ok = invoke("FreePet", "Claim")
					if ok then cst.claims += 1; push(cst.log, "รับเพ็ทฟรี") end
				end
			end
			cst.status = "รอรอบถัดไป"
		else
			cst.status = "ปิดอยู่"
		end
		task.wait(10)
	end
end)

-- ------------------------------------------------------------------ upgrades / molt / ascend
local ust = {status = "ปิดอยู่", buys = 0, molts = 0, ascends = 0, log = {}}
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
				if c and (not bestCost or c < bestCost) then bestName, bestCost = name, c end
			end
			if bestName and money - bestCost >= keep then
				local ok, why = invoke("Upgrade", bestName)
				if ok then
					ust.buys += 1
					push(ust.log, ("อัป %s ($%s)"):format(UPG_TH[bestName] or bestName, short(bestCost)))
				else
					ust.status = "อัปไม่ได้: " .. tostring(why)
				end
				task.wait(0.3)
			else
				ust.status = bestName and ("รอเงิน $%s สำหรับ %s"):format(short(bestCost), UPG_TH[bestName] or bestName) or "ยังไม่ได้เลือกอัปเกรด"
				task.wait(1)
			end
		else
			task.wait(1)
		end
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
							local back = hrp() and hrp().CFrame
							pin(nest + Vector3.new(0, 3, 4), 0.3)
							fire("Molt")
							ust.molts += 1
							push(ust.log, ("Molt → ขั้น %d (ใช้ขนนก %s)"):format(stage + 1, short(cost)))
							task.wait(9)
							if back and not e.farmOn then pin(back.Position, 0.1) end
						end
					end
				end
			end)
		end
		if e.ascOn and carryCount() == 0 then
			pcall(function()
				local lvl = math.floor(tonumber(attr("AscLevel")) or 0)
				local nx = C.AscendNext(lvl)
				local floor = (C.Ascension and C.Ascension.StaminaFloor) or 0
				if nx and (tonumber(nx.Stamina) or 0) + floor <= (tonumber(attr("StaminaStat")) or 0)
					and (tonumber(nx.Cash) or 0) <= (tonumber(attr("Money")) or 0) then
					local ok = invoke("Ascend", "Ascend")
					if ok then ust.ascends += 1; push(ust.log, ("Ascend → ระดับ %d"):format(lvl + 1)) end
					task.wait(10)
				end
			end)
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
preset(FL, "└ เลือกตัวไหนก่อน", {"income", "near"}, function(v) return v == "income" and "รายได้สูงสุดก่อน" or "ใกล้สุดก่อน" end, e.farmPick, "GWSFarmPick", function(v) e.farmPick = v end)
preset(FL, "└ ความสูงไม่เกิน", {2500, 4000, 7000, 9000}, function(v) return v .. " studs" end, tonumber(e.farmMaxY) or 7000, "GWSFarmMaxY", function(v) e.farmMaxY = v end)
FL:Label({Text = ("วาร์ปไปจับแล้ววาร์ปกลับบ้านทันที (ไวสุด)\n%s ขึ้นไปเซิร์ฟเวอร์ตรวจวาร์ป (3 ครั้ง = เตะ) เลยไม่จับให้"):format(RARS[GUARD_ORDER] or "Cosmic")})
local FR = Tabs.Farm:Section({Side = "Right"})
FR:Header({Text = "สถานะ"})
local farmLbl = FR:Label({Text = "-"})
local farmLogLbl = FR:Label({Text = "-"})

-- feather tab
local EL = Tabs.Feather:Section({Side = "Left"})
EL:Header({Text = "Auto เก็บขนนก"})
EL:Toggle({Name = "Auto เก็บขนนกที่คอก (วาร์ปเก็บทุกกอง)", Default = e.featherOn, Callback = function(v) e.featherOn = v; sv() end}, "GWSFeather")
preset(EL, "└ เก็บทุก (ตอนไม่ได้ฟาร์ม)", {10, 20, 60}, function(v) return v .. " วิ" end, tonumber(e.featherEvery) or 20, "GWSFeatherEvery", function(v) e.featherEvery = v end)
EL:Button({Name = "เก็บตอนนี้", Callback = function()
	task.spawn(function()
		local back = hrp() and hrp().CFrame
		pcall(sweepFeathers)
		if back and not e.farmOn then pin(back.Position, 0.1) end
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
UL:Header({Text = "Molt / Ascend"})
UL:Toggle({Name = "Auto Molt (ใช้ขนนกโตขั้นถัดไป)", Default = false, Callback = function(v) e.moltOn = v; sv() end}, "GWSMolt")
UL:Toggle({Name = "Auto Ascend (รีเซ็ตความคืบหน้า แลกโบนัส)", Default = false, Callback = function(v) e.ascOn = v; sv() end}, "GWSAsc")
UL:Label({Text = "ทั้ง 3 อันใช้เงิน/ขนนก หรือรีเซ็ต เลยปิดเองทุกครั้งที่โหลดสคริปต์"})
local UR = Tabs.Grow:Section({Side = "Right"})
UR:Header({Text = "สถานะ"})
local growLbl = UR:Label({Text = "-"})

-- free tab
local CL = Tabs.Free:Section({Side = "Left"})
CL:Header({Text = "Auto รับของฟรี"})
CL:Toggle({Name = "Auto รับ (ของขวัญเวลาเล่น · รายวัน · Index · เพ็ทฟรี)", Default = e.claimOn, Callback = function(v) e.claimOn = v; sv() end}, "GWSClaim")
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
local function farmText()
	return table.concat({
		"สถานะ: " .. pst.status,
		("จับได้ %d · พาเข้าบ้าน %d · จับพลาด %d · ถืออยู่ %d/%d"):format(pst.caught, pst.banked, pst.fails, carryCount(), carryCap()),
		("สตามิน่า %d%% · เพดานที่บินไหว %d studs · กลับเติม %d ครั้ง"):format(math.floor(stamina() / select(2, stamina()) * 100), pst.ceil, pst.refills),
		("เงิน $%s · รายได้ %s"):format(short(attr("Money")), tostring(plr:FindFirstChild("leaderstats") and plr.leaderstats:FindFirstChild("Income") and plr.leaderstats.Income.Value or "-")),
	}, "\n")
end
local function featherText()
	local n = 0
	for _ in pairs(featherPiles()) do n += 1 end
	return table.concat({
		"สถานะ: " .. fst.status,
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
		table.concat(parts, "\n"),
		("ขั้น %d · Molt ถัดไปใช้ขนนก %s · Ascend ระดับ %s"):format(stage, nextCost, tostring(attr("AscLevel") or 0)),
		("ซื้อไป %d · Molt %d · Ascend %d"):format(ust.buys, ust.molts, ust.ascends),
	}
	for _, l in ipairs(ust.log) do out[#out + 1] = l end
	return table.concat(out, "\n")
end
local function claimText()
	local out = {"สถานะ: " .. cst.status, ("รับไป %d ครั้ง · เวลาเล่น %d นาที"):format(cst.claims, math.floor((tonumber(attr("GiftPlaytime")) or 0) / 60))}
	for _, l in ipairs(cst.log) do out[#out + 1] = l end
	return table.concat(out, "\n")
end
task.spawn(function()
	while alive() do
		pcall(function() setText(farmLbl, farmText()) end)
		pcall(function() setText(farmLogLbl, #pst.log > 0 and table.concat(pst.log, "\n") or "-") end)
		pcall(function() setText(featherLbl, featherText()) end)
		pcall(function() setText(growLbl, growText()) end)
		pcall(function() setText(claimLbl, claimText()) end)
		task.wait(0.5)
	end
end)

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
