-- [UPD] Build an AI (placeId 125668991074299) -- Auto Train + Auto Fix + Auto Build. MacLib window, RightShift toggles it,
-- settings persist (BuildAnAI/state_<userId>.json).
--
-- How the game works (read from its own code, 2026-12-13):
--   Compute (TF) comes from the GPUs of machines that are ON, plugged into power and into the router.
--   Machine rules (Shared.Core.Machine): RamGB >= sum of RamNeedGB else x0.5; fan Airflow >= Draw else x0.5;
--     PSU CapacityWatts >= Draw else it will not start.
--   Breakers: a circuit carries 1800 W (garage). Heat: the room sheds 1000 W, +1000 W with the garage door open
--     (Thermometer.CoolWatts); above that it heats up, slows from 30 C and shuts down at 45 C.
--   Income = serving TF (max Training.DemandCap) x PayPerTF x grade. Half the compute trains, half serves.
--
-- Server calls (RF/RE folders under Shared.RBXUtil.Net), reply = ok, code, text:
--   RF/TrainingIntent ("StartRun") ("PauseRun", bool)         RF/BreakerIntent (circuitId, on)
--   RF/PartIntent   ("Take", uid) ("PutDown", uid, cframe) ("Seat", uid, caseUid, path) ("OpenBox", uid)
--                   ("Power", caseUid) ("Recycle") = the held empty box goes in the bin
--   RF/PowerIntent  ("Take", endUid) ("Plug", endUid, hostId, portId) ("Unplug", endUid)
--   RF/ShopIntent   ("Buy", itemId, quantity) ("Sell", uid)   RF/ContractorIntent ("Order", jobId)
--   RF/PremisesIntent ("Buy", tier)                           RF/CrateIntent ("Daily", "Daily")
--   RF/RedeemCodeRF (code) -> {Success, Message}              RE/DoorIntent (doorModel)
--   Everything you touch must be within 8 studs of the character, so the bot walks to it.

getgenv().__BAI = (getgenv().__BAI or 0) + 1
local G = getgenv().__BAI
pcall(function() if getgenv().__BAIW then getgenv().__BAIW:Unload() end end)
local function alive() return getgenv().__BAI == G end

local setIdentity = setthreadidentity or set_thread_identity or setidentity or setthreadcontext
local function restoreCaps() pcall(function() if setIdentity then setIdentity(8) end end) end

local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local HS = game:GetService("HttpService")
local UIS = game:GetService("UserInputService")
local PFS = game:GetService("PathfindingService")
local plr = Players.LocalPlayer

local Core = RS:WaitForChild("Balancing"):WaitForChild("Core")
local Hardware = require(Core:WaitForChild("Hardware"))
local TrainingCfg = require(Core:WaitForChild("Training"))
local ShopCfg = require(Core:WaitForChild("Shop"))
local ContractorCfg = require(Core:WaitForChild("Contractor"))
local MovingCfg = require(Core:WaitForChild("Moving"))
local CodesCfg = require(Core:WaitForChild("Codes"))
local Handling = require(RS:WaitForChild("Shared"):WaitForChild("Core"):WaitForChild("Handling"))
local State = require(plr:WaitForChild("PlayerScripts"):WaitForChild("Client"):WaitForChild("StateManager"))
local NetFolder = RS.Shared:WaitForChild("RBXUtil"):WaitForChild("Net")

local PART = {}
for _, p in ipairs(Hardware.Parts) do PART[p.Id] = p end

-- ------------------------------------------------------------------ settings
local DIR = "BuildAnAI"
local SF = ("%s/state_%d.json"):format(DIR, plr.UserId)
local DEFAULTS = {train = true, fix = true, power = true, cool = true, daily = true,
	build = false, reserve = 0, newTower = true, contractor = false, move = false, sellOld = false, tidy = false,
	antiAfk = true, reconnect = true}
local e = {}
pcall(function() if isfile and isfile(SF) then local t = HS:JSONDecode(readfile(SF)); if type(t) == "table" then e = t end end end)
for k, v in pairs(DEFAULTS) do if e[k] == nil then e[k] = v end end
local function sv()
	pcall(function()
		if makefolder and not isfolder(DIR) then makefolder(DIR) end
		writefile(SF, HS:JSONEncode(e))
	end)
end

local st = {act = "กำลังเริ่ม", plan = "-", err = "-", wd = "-", log = {}, runs = 0, fixes = 0, powered = 0, bought = 0, spent = 0,
	fitted = 0, sold = 0, codes = "-", start = os.clock()}
local function log(t)
	table.insert(st.log, 1, os.date("%H:%M:%S ") .. t)
	while #st.log > 12 do table.remove(st.log) end
end
getgenv().__BAIDBG = {e = e, st = st}

-- ------------------------------------------------------------------ game access
local function D()
	local ok, d = pcall(function() return State.DataController:GetLocalData() end)
	if not ok or type(d) ~= "table" then return {} end
	return d.Data or d
end
local function cash() return tonumber((D().Economy or {}).Cash) or 0 end
local function money(n)
	n = tonumber(n) or 0
	if n >= 1e9 then return ("$%.2fB"):format(n / 1e9) end
	if n >= 1e6 then return ("$%.2fM"):format(n / 1e6) end
	if n >= 1e4 then return ("$%.1fK"):format(n / 1e3) end
	return ("$%d"):format(math.floor(n))
end
local function call(remote, ...)
	local r = NetFolder:FindFirstChild("RF/" .. remote)
	if not r then return false, "NoRemote", "ไม่พบคำสั่ง " .. remote end
	local ok, a, b, c = pcall(r.InvokeServer, r, ...)
	if not ok then return false, "Error", tostring(a) end
	if a ~= true then
		local verb = select(1, ...)
		st.err = ("%s %s: %s"):format(remote, tostring(verb), type(c) == "string" and c ~= "" and c or tostring(b))
	end
	return a == true, b, c
end

local function myLot()
	for _, folder in ipairs({workspace:FindFirstChild("Street"), workspace:FindFirstChild("Desert")}) do
		local lots = folder and folder:FindFirstChild("Lots")
		for _, l in ipairs(lots and lots:GetChildren() or {}) do
			if l:GetAttribute("OwnerUserId") == plr.UserId then return l end
		end
	end
end
local function rootOf(m)
	if not m then return end
	if m:IsA("BasePart") then return m end
	local r = m:FindFirstChild("Root")
	if r and r:IsA("BasePart") then return r end
	return m.PrimaryPart or m:FindFirstChildWhichIsA("BasePart", true)
end
local function hrp() local c = plr.Character; return c and c:FindFirstChild("HumanoidRootPart") end
local function hum() local c = plr.Character; return c and c:FindFirstChildOfClass("Humanoid") end

local function objects()
	local l = myLot()
	local o = l and l:FindFirstChild("Objects")
	return o and o:GetChildren() or {}
end
local function byUid(uid)
	local l = myLot()
	if not l then return end
	for _, n in ipairs({"Objects", "Cables"}) do
		local f = l:FindFirstChild(n)
		for _, d in ipairs(f and f:GetDescendants() or {}) do
			if d:IsA("Model") and d:GetAttribute("Uid") == uid then return d end
		end
	end
end
local function machines()
	local out = {}
	for _, o in ipairs(objects()) do
		if o:GetAttribute("HostKind") == "Machine" and o:GetAttribute("Owner") == plr.UserId then out[#out + 1] = o end
	end
	return out
end
local function building() local l = myLot(); return l and l:FindFirstChild("Building") end
local function panel() local b = building(); return b and b:FindFirstChild("Panel") end
local function thermometer() local b = building(); return b and b:FindFirstChild("Thermometer") end

-- The bot yields whenever the player is driving: movement keys in the last 3 s, or holding something the bot did not pick up.
local lastKey, botHeld = 0, nil
local KEYS = {Enum.KeyCode.W, Enum.KeyCode.A, Enum.KeyCode.S, Enum.KeyCode.D, Enum.KeyCode.Space}
task.spawn(function()
	while alive() do
		for _, k in ipairs(KEYS) do if UIS:IsKeyDown(k) and not UIS:GetFocusedTextBox() then lastKey = os.clock() end end
		task.wait(0.1)
	end
end)
local function heldModel()
	for _, o in ipairs(objects()) do
		if o:GetAttribute("State") == "Held" and o:GetAttribute("Holder") == plr.UserId then return o end
	end
	local l = myLot()
	local cf = l and l:FindFirstChild("Cables")
	for _, c in ipairs(cf and cf:GetChildren() or {}) do
		for _, en in ipairs(c:GetChildren()) do
			if en:GetAttribute("State") == "Held" and en:GetAttribute("Holder") == plr.UserId then return en end
		end
	end
end
local function userBusy()
	if os.clock() - lastKey < 3 then return "คุณกำลังเดินเอง" end
	local h = heldModel()
	if h and h:GetAttribute("Uid") ~= botHeld then return "คุณถือของอยู่" end
	local hu = hum()
	if not hu or hu.Health <= 0 then return "ตัวละครยังไม่เกิด" end
	if hu.SeatPart then return "คุณนั่งรถอยู่" end
end

-- ------------------------------------------------------------------ walking
local function flat(a, b) return (Vector3.new(a.X, 0, a.Z) - Vector3.new(b.X, 0, b.Z)).Magnitude end
local function walkTo(target, stop, limit)
	local h, r = hum(), hrp()
	if not h or not r then return false end
	local t0 = os.clock()
	h:MoveTo(target)
	local last, lastAt = r.Position, os.clock()
	while alive() and os.clock() - t0 < limit do
		if flat(r.Position, target) <= stop then return true end
		if userBusy() == "คุณกำลังเดินเอง" then return false, "user" end
		if os.clock() - lastAt > 0.6 then
			if flat(r.Position, last) < 0.5 then h.Jump = true; h:MoveTo(target) end
			last, lastAt = r.Position, os.clock()
		end
		task.wait()
	end
	return flat(r.Position, target) <= stop
end
local function openDoor(door)
	local re = NetFolder:FindFirstChild("RE/DoorIntent")
	if re and door and door:GetAttribute("Open") == false then
		re:FireServer(door)
		task.wait(1.2)
		return door:GetAttribute("Open") == true
	end
end
local goNear
local function doorsNear(pos)
	local b, out = building(), {}
	for _, d in ipairs(b and b:GetChildren() or {}) do
		if d:GetAttribute("Kind") == "Door" and d:GetAttribute("Open") == false and d:GetAttribute("Owner") == plr.UserId then out[#out + 1] = d end
	end
	table.sort(out, function(a, c) return flat(a:GetPivot().Position, pos) < flat(c:GetPivot().Position, pos) end)
	return out
end
function goNear(pos, dist, noDoors)
	dist = dist or 5
	for try = 1, 3 do
		local r = hrp()
		if not r then return false end
		if flat(r.Position, pos) <= dist and math.abs(r.Position.Y - pos.Y) < 7 then return true end
		local path = PFS:CreatePath({AgentRadius = 1.6, AgentHeight = 5, AgentCanJump = true, WaypointSpacing = 4})
		local ok = pcall(function() path:ComputeAsync(r.Position, pos) end)
		if ok and path.Status == Enum.PathStatus.Success then
			for i, wp in ipairs(path:GetWaypoints()) do
				if i > 1 then
					if flat(hrp() and hrp().Position or pos, pos) <= dist then break end
					if wp.Action == Enum.PathWaypointAction.Jump and hum() then hum().Jump = true end
					local arrived, why = walkTo(wp.Position, 1.6, 3)
					if why == "user" then return false, "user" end
					if not arrived then break end
				end
			end
		else
			-- no route: a closed door is the usual reason, otherwise the target sits inside furniture -> walk straight at it
			if not noDoors then
				local d = doorsNear(pos)[1]
				if d and flat(d:GetPivot().Position, pos) < 30 then
					local dp = d:GetPivot().Position
					if goNear(dp, 6, true) then openDoor(d) end
				end
			end
			local _, why = walkTo(pos, dist, 4)
			if why == "user" then return false, "user" end
		end
		local now = hrp()
		if now and flat(now.Position, pos) <= dist + (try == 3 and 2.5 or 0) then return true end
	end
	st.err = "เดินไปไม่ถึงของ"
	return false
end
local function goTo(m, dist)
	local r = rootOf(m)
	return r and goNear(r.Position, dist or 5)
end

-- ------------------------------------------------------------------ hands
local function waitFor(f, sec)
	local t0 = os.clock()
	while os.clock() - t0 < sec do
		local v = f()
		if v then return v end
		if not alive() then return end
		task.wait(0.1)
	end
end
local function remoteOf(m) return m:GetAttribute("Intent") or "PartIntent" end
local function take(m)
	if not goTo(m) then return false end
	local uid = m:GetAttribute("Uid")
	botHeld = uid
	local ok, code, text = call(remoteOf(m), "Take", uid)
	if not ok then botHeld = nil end
	task.wait(0.35)
	return ok, code, text
end
local function findRest(size, around, exclude, minR, maxR)
	local r = hrp()
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = exclude
	params.RespectCanCollide = true
	local best, bestD
	for radius = minR or 2, maxR or 7, 1 do
		for a = 0, 330, 30 do
			local p = around + Vector3.new(math.cos(math.rad(a)) * radius, 0, math.sin(math.rad(a)) * radius)
			local hit = workspace:Raycast(Vector3.new(p.X, r.Position.Y + 1, p.Z), Vector3.new(0, -7, 0), params)
			if hit and hit.Normal.Y > 0.99 then
				local ok, cf = pcall(Handling.Settle, CFrame.new(p.X, hit.Position.Y + size.Y / 2 + 0.02, p.Z), size, exclude)
				if ok and cf then
					local d = flat(cf.Position, around)
					if not best or d < bestD then best, bestD = cf, d end
				end
			end
		end
		if best then return best end
	end
end
local function putDown(m, cf)
	local uid = m:GetAttribute("Uid")
	local root = rootOf(m)
	if not cf then
		cf = findRest(root.Size, hrp().Position, {m, plr.Character})
		if not cf then st.err = "หาที่วางของไม่ได้"; return false end
	end
	local ok, code, text = call(remoteOf(m), "PutDown", uid, cf)
	if ok then botHeld = nil end
	task.wait(0.35)
	return ok, code, text
end
local function emptyHands()
	local h = heldModel()
	if h then return putDown(h) end
	botHeld = nil
	return true
end

-- ------------------------------------------------------------------ machine model (pure numbers, no side effects)
local function parse(m)
	local ok, t = pcall(function() return HS:JSONDecode(m:GetAttribute("MachineJson")) end)
	return ok and type(t) == "table" and t or nil
end
-- slots of a config {case = id, parts = {[path] = partId}}
local function slotDefs(cfg)
	local out = {}
	for _, s in ipairs((PART[cfg.case] or {}).Sockets or {}) do
		out[#out + 1] = {path = s.Id, kind = s.Kind, form = s.Form, after = s.After}
	end
	local board = cfg.parts.Board
	for _, s in ipairs(board and (PART[board] or {}).Sockets or {}) do
		out[#out + 1] = {path = "Board/" .. s.Id, kind = s.Kind, form = s.Form, after = s.After and "Board/" .. s.After}
	end
	return out
end
local function configOf(json)
	local cfg = {case = json.Case.Id, parts = {}, uid = {}}
	for id, item in pairs(json.Case.Sockets or {}) do
		cfg.parts[id], cfg.uid[id] = item.Id, item.Uid
		for sub, it in pairs(item.Sockets or {}) do cfg.parts[id .. "/" .. sub], cfg.uid[id .. "/" .. sub] = it.Id, it.Uid end
	end
	return cfg
end
local function clone(cfg) return {case = cfg.case, parts = table.clone(cfg.parts), uid = cfg.uid} end
local function sum(cfg)
	local case = PART[cfg.case] or {}
	local s = {draw = case.Watts or 0, cap = 0, ram = 0, need = 0, air = 0, tf = 0, gpus = 0, kinds = {}}
	for _, id in pairs(cfg.parts) do
		local p = PART[id] or {}
		s.draw += p.Watts or 0
		s.cap += p.CapacityWatts or 0
		s.ram += p.RamGB or 0
		s.need += p.RamNeedGB or 0
		s.air += p.Airflow or 0
		s.tf += p.Compute or 0
		if p.Kind then s.kinds[p.Kind] = (s.kinds[p.Kind] or 0) + 1 end
	end
	s.fanless = case.OpenAir or case.Liquid or case.Fanless or false
	local boots = s.cap >= s.draw and s.kinds.Motherboard and s.kinds.Cpu and s.kinds.Ram and s.kinds.Gpu and s.kinds.Storage
		and (case.Passive or s.kinds.Cooler) and (s.fanless or s.kinds.Fan)
	s.eff = boots and s.tf * (s.ram >= s.need and 1 or 0.5) * ((s.fanless or s.air >= s.draw) and 1 or 0.5) or 0
	return s
end

local TIERS = ShopCfg.PremisesOrder
local function tierIndex(t) return table.find(TIERS, t) or 1 end
local function myTier() return (D().Premises or {}).Tier or "Garage" end
local function unlocked(p)
	if p.Sold == false or p.Exclusive or p.Form == "Server" then return false end
	local u = p.Unlock or {}
	if u.Gen and ((D().Training or {}).Gen or 0) < u.Gen then return false end
	if u.Premises and tierIndex(myTier()) < tierIndex(u.Premises) then return false end
	return true
end
local stock = {}   -- partId -> spare pieces already on the lot (loose or boxed), refreshed before planning
local function refreshStock()
	stock = {}
	for _, o in ipairs(objects()) do
		local id = o:GetAttribute("PartId")
		if o:GetAttribute("Kind") == "Box" then id = o:GetAttribute("Open") ~= true and o:GetAttribute("Contains") or nil
		elseif o:GetAttribute("State") ~= "Loose" then id = nil end
		if id and PART[id] and PART[id].Kind ~= "Case" then stock[id] = (stock[id] or 0) + 1 end
	end
end
local function cheap(p) return (stock[p.Id] or 0) > 0 and 0 or p.Price end
-- buyable parts of a kind, spare ones already owned first, then by price
local function shopList(kind)
	local out = {}
	for _, p in ipairs(Hardware.Parts) do
		if p.Kind == kind and not p.Form and (unlocked(p) or (stock[p.Id] or 0) > 0) then out[#out + 1] = p end
	end
	table.sort(out, function(a, b)
		local x, y = cheap(a), cheap(b)
		if x ~= y then return x < y end
		return a.Price < b.Price
	end)
	return out
end
local function biggest(list, key)
	local best
	for _, p in ipairs(list) do if not best or (p[key] or 0) > (best[key] or 0) then best = p end end
	return best
end

-- Put `gpuId` into slot `path`, then repair everything the card needs (RAM, PSU, fans, missing boot parts).
-- Returns the finished config or nil when this case cannot carry it.
local function repair(cfg)
	for _ = 1, 24 do
		local s = sum(cfg)
		local defs = slotDefs(cfg)
		local changed = false
		local function emptySlot(kind)
			for _, d in ipairs(defs) do if d.kind == kind and not cfg.parts[d.path] then return d.path end end
		end
		for _, kind in ipairs({"Motherboard", "Cpu", "Cooler", "Storage"}) do
			local case = PART[cfg.case]
			if not changed and not s.kinds[kind] and not (kind == "Cooler" and case.Passive) then
				local slot, list = emptySlot(kind), shopList(kind)
				if slot and kind == "Motherboard" then
					local form
					for _, d in ipairs(defs) do if d.path == slot then form = d.form end end
					for _, p in ipairs(Hardware.Parts) do
						if p.Kind == "Motherboard" and p.Form == form and unlocked(p) then cfg.parts[slot] = p.Id; changed = true; break end
					end
				elseif slot and list[1] then cfg.parts[slot] = list[1].Id; changed = true end
				if not changed then return nil end
			end
		end
		if not changed and s.ram < math.max(s.need, 1) then
			local lack, slot, list = s.need - s.ram, emptySlot("Ram"), shopList("Ram")
			if slot then
				local pick
				for _, p in ipairs(list) do if p.RamGB >= lack then pick = p; break end end
				cfg.parts[slot] = (pick or biggest(list, "RamGB")).Id
				changed = true
			else
				local low, lowGB
				for _, d in ipairs(defs) do
					if d.kind == "Ram" then
						local gb = PART[cfg.parts[d.path]].RamGB
						if not low or gb < lowGB then low, lowGB = d.path, gb end
					end
				end
				for _, p in ipairs(list) do
					if low and p.RamGB >= lowGB + lack then cfg.parts[low] = p.Id; changed = true; break end
				end
				local top = biggest(list, "RamGB")
				if not changed and low and top.RamGB > lowGB then cfg.parts[low] = top.Id; changed = true end
				if not changed then return nil end
			end
		end
		if not changed and s.cap < s.draw then
			local list, slots = shopList("Psu"), {}
			for _, d in ipairs(defs) do if d.kind == "Psu" then slots[#slots + 1] = d.path end end
			table.sort(slots, function(a, b) return ((PART[cfg.parts[a]] or {}).CapacityWatts or 0) < ((PART[cfg.parts[b]] or {}).CapacityWatts or 0) end)
			local slot = slots[1]
			if not slot then return nil end
			local rest = s.cap - ((PART[cfg.parts[slot]] or {}).CapacityWatts or 0)
			local pick
			for _, p in ipairs(list) do if rest + p.CapacityWatts >= s.draw then pick = p; break end end
			if not pick then
				pick = biggest(list, "CapacityWatts")
				if not pick or cfg.parts[slot] == pick.Id then return nil end
			end
			cfg.parts[slot] = pick.Id
			changed = true
		end
		if not changed and not s.fanless and s.air < s.draw then
			local list, slot = shopList("Fan"), emptySlot("Fan")
			local best = biggest(list, "Airflow")
			if not slot then
				for _, d in ipairs(defs) do
					if d.kind == "Fan" and PART[cfg.parts[d.path]].Airflow < best.Airflow then slot = d.path; break end
				end
			end
			if not slot then return nil end
			cfg.parts[slot] = best.Id
			changed = true
		end
		if not changed then return cfg end
	end
end

-- ------------------------------------------------------------------ what the lot already has
local function looseParts()
	local out = {}   -- partId -> {models}
	for _, o in ipairs(objects()) do
		local id = o:GetAttribute("PartId")
		if PART[id] and o:GetAttribute("State") == "Loose" and PART[id].Kind ~= "Case" then
			out[id] = out[id] or {}
			table.insert(out[id], o)
		end
	end
	return out
end
local function boxesOf(id)
	local out = {}
	for _, o in ipairs(objects()) do
		if o:GetAttribute("Kind") == "Box" and o:GetAttribute("Open") ~= true and o:GetAttribute("Contains") == id then out[#out + 1] = o end
	end
	return out
end
local ordered = {}   -- itemId -> {time, ...} orders this script sent and has not seen arrive
local function onTheWay(id)
	local n = 0
	for _, o in pairs((D().Economy or {}).Orders or {}) do
		if type(o) == "table" and (o.Item == id or o.Id == id or o.ItemId == id) then n += tonumber(o.Quantity or o.Count) or 1 end
	end
	return n
end
local function price(id) return (PART[id] and PART[id].Price) or ShopCfg.Prices[id] or math.huge end

-- ------------------------------------------------------------------ power
local function circuitRoom(id)
	local p = panel()
	if not p or not id then return 0 end
	if p:GetAttribute(("Breaker%dOn"):format(id)) == false then return 0 end
	return (p:GetAttribute(("Breaker%dCapacity"):format(id)) or 0) * 0.97 - (p:GetAttribute(("Breaker%dWatts"):format(id)) or 0)
end
local function hostOf(att)
	local p = att.Parent
	while p and p ~= workspace do
		if p:GetAttribute("HostKind") then return p end
		p = p.Parent
	end
end
local function ports(portType, role)
	local out, l = {}, myLot()
	for _, n in ipairs({"Building", "Objects"}) do
		for _, d in ipairs(l and l:FindFirstChild(n) and l[n]:GetDescendants() or {}) do
			if d:IsA("Attachment") and d:GetAttribute("PortType") == portType and d:GetAttribute("PortRole") == role and d.Name:sub(1, 5) == "Port_" then
				local host = hostOf(d)
				if host and (host:GetAttribute("Owner") == plr.UserId) then
					out[#out + 1] = {att = d, host = host, hostId = host:GetAttribute("Uid") or host.Name, port = d.Name:sub(6),
						circuit = host:GetAttribute("Circuit"), kind = host:GetAttribute("HostKind"), used = d:GetAttribute("Plugged")}
				end
			end
		end
	end
	return out
end
local function freeSource(portType, near, maxDist, watts)
	local best, bestD
	for _, p in ipairs(ports(portType, "Source")) do
		if not p.used and p.kind ~= "Machine" and (portType == "Net" or circuitRoom(p.circuit) >= (watts or 0)) then
			local d = (p.att.WorldPosition - near).Magnitude
			if d <= maxDist and (not bestD or d < bestD) then best, bestD = p, d end
		end
	end
	return best
end
-- circuit a machine hangs on, through its power cable
local function circuitOf(m)
	local root = rootOf(m)
	for _, a in ipairs(root and root:GetChildren() or {}) do
		if a:IsA("Attachment") and a:GetAttribute("PortType") == "Power" and a:GetAttribute("Plugged") then
			local en = byUid(a:GetAttribute("Plugged"))
			for _, o in ipairs(en and en.Parent:GetChildren() or {}) do
				local host = o ~= en and o:GetAttribute("Port") and o:GetAttribute("Port"):match("^([^/]+)/")
				if host then
					for _, p in ipairs(ports("Power", "Source")) do if p.hostId == host then return p.circuit end end
				end
			end
		end
	end
end

-- ------------------------------------------------------------------ cables
local function cableEnds()
	local out, l = {}, myLot()
	local f = l and l:FindFirstChild("Cables")
	for _, c in ipairs(f and f:GetChildren() or {}) do
		local ends = {}
		for _, en in ipairs(c:GetChildren()) do if en:GetAttribute("Kind") == "Plug" then ends[#ends + 1] = en end end
		if #ends == 2 then
			out[#out + 1] = {model = c, type = c:GetAttribute("PortType"), length = c:GetAttribute("Length") or 12, a = ends[1], b = ends[2], id = c:GetAttribute("CableId")}
		end
	end
	return out
end
local function plugged(en) return en:GetAttribute("State") == "Plugged" end
local function plugInto(en, hostId, port, at)
	if plugged(en) then return true end
	if not emptyHands() then return false end
	local ok = take(en)
	if not ok then return false end
	if not goNear(at, 5) then putDown(en); return false end
	ok = call("PowerIntent", "Plug", en:GetAttribute("Uid"), hostId, port)
	if ok then botHeld = nil else putDown(en) end
	task.wait(0.4)
	return ok
end
-- what is missing to wire machine m: returns {end, hostId, port, pos} or {need = cableId} or nil when wired
local function wireStep(m)
	local root, uid = rootOf(m), m:GetAttribute("Uid")
	local json = parse(m)
	local watts = json and sum(configOf(json)).draw or 0
	for _, a in ipairs(root and root:GetChildren() or {}) do
		local ptype = a:IsA("Attachment") and a:GetAttribute("PortRole") == "Sink" and a:GetAttribute("PortType")
		if ptype == "Power" or ptype == "Net" then
			local port, plugUid = a.Name:sub(6), a:GetAttribute("Plugged")
			if plugUid then
				for _, c in ipairs(cableEnds()) do
					local mine = c.a:GetAttribute("Uid") == plugUid and c.a or (c.b:GetAttribute("Uid") == plugUid and c.b)
					if mine then
						local other = mine == c.a and c.b or c.a
						if not plugged(other) then
							local src = freeSource(ptype, a.WorldPosition, c.length - 0.5, watts)
							if not src then return {blocked = ptype == "Power" and "ไม่มีเต้ารับว่างที่ไฟพอ" or "ช่องเราเตอร์เต็ม"} end
							return {en = other, hostId = src.hostId, port = src.port, pos = src.att.WorldPosition}
						end
					end
				end
			else
				local loose
				for _, c in ipairs(cableEnds()) do
					if c.type == ptype then
						local sinkEnd = c.a:GetAttribute("Fits") == "Sink" and c.a or c.b:GetAttribute("Fits") == "Sink" and c.b
						if not sinkEnd then sinkEnd = not plugged(c.a) and c.a or c.b end
						local other = sinkEnd == c.a and c.b or c.a
						if not plugged(sinkEnd) and not tostring(other:GetAttribute("Port") or ""):match("^p%d") then
							local anchor = plugged(other) and rootOf(other)
							if anchor then
								-- a cord that popped out of this machine: its other end is still in the wall / router
								if (anchor.Position - a.WorldPosition).Magnitude <= c.length then
									return {en = sinkEnd, hostId = uid, port = port, pos = a.WorldPosition}
								end
							else loose = loose or sinkEnd end
						end
					end
				end
				if loose then return {en = loose, hostId = uid, port = port, pos = a.WorldPosition} end
				local base = ptype == "Power" and "PowerLead" or "NetLead"
				if freeSource(ptype, a.WorldPosition, 11, watts) then return {need = base} end
				if freeSource(ptype, a.WorldPosition, 22, watts) then return {need = base .. "Long"} end
				return {blocked = ptype == "Power" and "ไม่มีเต้ารับว่างที่ไฟพอ" or "ช่องเราเตอร์เต็ม"}
			end
		end
	end
end

-- ------------------------------------------------------------------ keep everything running
local trips = {}
local backoff = {}
local function ready(key) return (backoff[key] or 0) < os.clock() end
local function breakerStep()
	local p = panel()
	if not p then return end
	for id = 1, 40 do
		if p:GetAttribute(("Breaker%dOn"):format(id)) == false and ready("br" .. id) then
			local t = trips[id] or {}
			trips[id] = t
			if #t >= 3 and os.clock() - t[#t - 2] < 180 then
				backoff["br" .. id] = os.clock() + 300
				log(("เบรกเกอร์ %d ตัดซ้ำ 3 ครั้ง = ไฟเกิน หยุดสับ 5 นาที"):format(id))
				return
			end
			st.act = ("สับเบรกเกอร์ %d ขึ้น"):format(id)
			if not goTo(p, 5) then backoff["br" .. id] = os.clock() + 5; return true end
			local ok = call("BreakerIntent", id, true)
			task.wait(0.5)
			if ok then t[#t + 1] = os.clock(); st.fixes += 1; log("สับเบรกเกอร์ " .. id .. " ขึ้นแล้ว") else backoff["br" .. id] = os.clock() + 8 end
			return true
		end
	end
end
local function wiringFixStep(onlyPopped)
	for _, m in ipairs(machines()) do
		local key = "wire" .. m:GetAttribute("Uid")
		if ready(key) then
			local s = wireStep(m)
			if s and s.en then
				st.act = "เสียบสายที่หลุดกลับ"
				if plugInto(s.en, s.hostId, s.port, s.pos) then
					st.fixes += 1
					log(("เสียบสายเข้า %s แล้ว"):format(s.hostId:match("^p%d") and (m:GetAttribute("Title") or "เครื่อง") or s.hostId))
				else backoff[key] = os.clock() + 8 end
				return true
			end
			if not onlyPopped and s then return nil, s, m end
		end
	end
end
local function powerStep()
	for _, m in ipairs(machines()) do
		local uid = m:GetAttribute("Uid")
		if m:GetAttribute("Running") == false and (m:GetAttribute("Need") or "") == "" and ready("pw" .. uid) and not wireStep(m)
			and (m:GetAttribute("TempC") or 20) < 40 then
			local json = parse(m)
			local s = json and sum(configOf(json))
			if s and s.eff > 0 then
				local c = circuitOf(m)
				if c and circuitRoom(c) < s.draw then
					backoff["pw" .. uid] = os.clock() + 30
					log(("ไม่เปิด %s: วงจร %d ไฟไม่พอ (%d W)"):format(m:GetAttribute("Title") or uid, c, s.draw))
				else
					st.act = "เปิดเครื่อง " .. (m:GetAttribute("Title") or uid)
					if not goTo(m, 5) then backoff["pw" .. uid] = os.clock() + 5; return true end
					if m:GetAttribute("Running") == false then
						local ok = call("PartIntent", "Power", uid)
						task.wait(1)
						if ok then st.powered += 1; log(("เปิดเครื่องแล้ว (%g TF)"):format(s.eff)) end
					end
					backoff["pw" .. uid] = os.clock() + 12
					return true
				end
			end
		end
	end
end
local function coolStep()
	local t = thermometer()
	if not t or (t:GetAttribute("TempC") or 20) < 27 or not ready("cool") then return end
	for _, n in ipairs({"GarageDoor", "BalconyDoor", "DockDoor"}) do
		local b = building()
		local d = b and b:FindFirstChild(n)
		if d and d:GetAttribute("Open") == false then
			st.act = "ห้องร้อน เปิดประตูระบาย"
			backoff.cool = os.clock() + 20
			if goNear(d:GetPivot().Position, 6) then openDoor(d); log("ห้องร้อน → เปิดประตูระบายแล้ว") end
			return true
		end
	end
end

-- ------------------------------------------------------------------ Auto Build
local job   -- {title, uid (machine) | newCase, cfg (target), cost}
local removed = {}   -- uids this script took out of a machine: the only things Auto Sell may touch
local function diff(cur, want)
	local steps = {}
	for _, d in ipairs(slotDefs(want)) do
		if want.parts[d.path] and cur.parts[d.path] ~= want.parts[d.path] then
			steps[#steps + 1] = {path = d.path, part = want.parts[d.path], old = cur.parts[d.path]}
		end
	end
	return steps
end
local function costOf(steps, extra)
	local have, total = {}, 0
	local loose = looseParts()
	local function owned(id)
		if not have[id] then have[id] = #(loose[id] or {}) + #boxesOf(id) + onTheWay(id) end
		if have[id] > 0 then have[id] -= 1; return true end
	end
	for _, s in ipairs(steps) do if not owned(s.part) then total += price(s.part) end end
	for _, id in ipairs(extra or {}) do if not owned(id) then total += price(id) end end
	return total
end
local function coolRoom()
	local t = thermometer()
	if not t then return math.huge end
	local cool = t:GetAttribute("CoolWatts") or math.huge
	if myTier() == "Garage" then cool = math.max(cool, 2000) end
	return cool * 1.02 - (t:GetAttribute("HeatWatts") or 0)
end
local function candidates()
	local out, blocked = {}, nil
	refreshStock()
	local gpus = shopList("Gpu")
	local heatLeft = coolRoom()
	for _, m in ipairs(machines()) do
		local json = parse(m)
		local cur = json and configOf(json)
		if cur and PART[cur.case] and PART[cur.case].Form ~= "Server" then
			local now = sum(cur)
			local running = m:GetAttribute("Running") == true
			local c = circuitOf(m)
			for _, g in ipairs(gpus) do
				local slot, low
				for _, d in ipairs(slotDefs(cur)) do
					if d.kind == "Gpu" and not d.form then
						local tf = (PART[cur.parts[d.path]] or {}).Compute or 0
						if not low or tf < low then slot, low = d.path, tf end
					end
				end
				if (slot or not cur.parts.Board) and g.Compute > (low or 0) then
					local want = clone(cur)
					if not slot then want = repair(want); slot = "Board/Gpu1" end
					if want then want.parts[slot] = g.Id; want = repair(want) end
					if want then
						local s = sum(want)
						local add = s.draw - (running and now.draw or 0)
						local gain = s.eff - now.eff
						if gain > 0 then
							local steps = diff(cur, want)
							local cand = {title = ("ใส่ %s ใน %s"):format(g.Name, m:GetAttribute("Title") or "เครื่อง"), uid = m:GetAttribute("Uid"), cfg = want,
								steps = steps, cost = costOf(steps), gain = gain}
							if (c and circuitRoom(c) < add) then blocked = "วงจรไฟเต็ม"
							elseif heatLeft < add then blocked = "ห้องระบายความร้อนไม่พอ"
							else out[#out + 1] = cand end
						end
					end
				end
			end
			-- a machine that cannot start yet: finish it with what fits
			if now.eff <= 0 then
				local want = repair(clone(cur))
				if want and sum(want).eff > 0 then
					local steps = diff(cur, want)
					if #steps > 0 then
						out[#out + 1] = {title = "ซ่อม " .. (m:GetAttribute("Title") or "เครื่อง") .. " ให้เปิดติด", uid = m:GetAttribute("Uid"), cfg = want, steps = steps,
							cost = costOf(steps), gain = sum(want).eff}
					end
				end
			end
		end
	end
	if e.newTower then
		for _, caseId in ipairs({"CaseStarter", "CaseMid", "FrameHex"}) do
			if unlocked(PART[caseId]) then
				for _, g in ipairs(shopList("Gpu")) do
					for n = 1, 6 do
						local want = {case = caseId, parts = {}, uid = {}}
						if caseId == "CaseMid" then want.parts.Board = "BoardDuo" end
						want = repair(want)
						local placed = 0
						if want then
							for _, d in ipairs(slotDefs(want)) do
								if d.kind == "Gpu" and placed < n then want.parts[d.path] = g.Id; placed += 1 end
							end
							want = placed == n and repair(want) or nil
						end
						if want then
							local s = sum(want)
							local r = hrp()
							if s.eff > 0 then
								local src = r and freeSource("Power", r.Position, 200, s.draw)
								local net = r and freeSource("Net", r.Position, 200)
								if not src or not net then blocked = blocked or "ไม่มีเต้ารับว่างที่ไฟพอ"
								elseif heatLeft < s.draw then blocked = blocked or "ห้องระบายความร้อนไม่พอ"
								else
									local steps = diff({parts = {}}, want)
									out[#out + 1] = {title = ("สร้างเครื่องใหม่ %s + %s x%d"):format(PART[caseId].Name, g.Name, n), newCase = caseId, cfg = want, steps = steps,
										cost = costOf(steps, {caseId, "PowerLead", "NetLead"}), gain = s.eff}
								end
							end
						end
					end
				end
			end
		end
	end
	return out, blocked
end
local function choose()
	local list, blocked = candidates()
	if #list == 0 then return nil, blocked or "อัปเต็มแล้วสำหรับที่นี่" end
	for _, c in ipairs(list) do c.ratio = c.gain / math.max(c.cost, 1) end
	table.sort(list, function(a, b) return a.ratio > b.ratio end)
	local best = list[1]
	local have = cash() - e.reserve
	if best.cost <= have then return best end
	-- the best deal is out of reach: take a smaller one only if it pays itself back before the best one could be saved up
	local income = math.max(plr:GetAttribute("IncomePerMin") or 0, 1)
	local compute = math.max(plr:GetAttribute("SiteCompute") or 1, 1)
	local saveMin = (best.cost - have) / income
	for _, c in ipairs(list) do
		if c.cost <= have and c.cost / math.max(income * c.gain / compute, 0.01) < saveMin then return c end
	end
	return nil, ("เก็บเงินซื้อ: %s (%s) อีก ~%d นาที"):format(best.title, money(best.cost), math.ceil(saveMin))
end

local function buy(id, n)
	local total = price(id) * n
	if cash() - total < 0 then st.plan = "เงินไม่พอซื้อ " .. id; return false end
	local ok = call("ShopIntent", "Buy", id, n)
	if ok then
		st.bought += n
		st.spent += total
		ordered[id] = ordered[id] or {}
		for _ = 1, n do table.insert(ordered[id], os.clock()) end
		log(("สั่งซื้อ %s x%d (%s)"):format((PART[id] or {}).Name or id, n, money(total)))
	end
	task.wait(0.5)
	return ok
end
local function waiting(id)   -- orders of ours still on the road (the data row may lag a moment behind)
	local t = ordered[id] or {}
	for i = #t, 1, -1 do if os.clock() - t[i] > 100 then table.remove(t, i) end end
	return math.max(onTheWay(id), #t)
end
local function openBox(box)
	if not emptyHands() or not goTo(box, 5) then return false end
	st.act = "แกะกล่อง " .. tostring((PART[box:GetAttribute("Contains")] or {}).Name or box:GetAttribute("Contains"))
	local id = box:GetAttribute("Contains")
	local ok = call("PartIntent", "OpenBox", box:GetAttribute("Uid"))
	if ok and ordered[id] then table.remove(ordered[id], 1) end
	task.wait(0.8)
	return ok
end
-- returns "done" (step moved on), "wait" (delivery), or nil (failed)
local function fetch(id)
	local l = looseParts()[id]
	if l and l[1] then return l[1] end
	local b = boxesOf(id)[1]
	if b then openBox(b); return nil, "opened" end
	return nil, "wait"
end

local function orderMissing(j, cur, m)
	local need = {}
	local function want(id) need[id] = (need[id] or 0) + 1 end
	for _, s in ipairs(diff(cur, j.cfg)) do want(s.part) end
	if j.newCase and not m then want(j.newCase) end
	local loose = looseParts()
	for id, n in pairs(need) do
		local have = #(loose[id] or {}) + #boxesOf(id) + waiting(id)
		if have < n then
			if price(id) == math.huge or (PART[id] and PART[id].Sold == false) then return false end
			if not buy(id, n - have) then return false end
		end
	end
	return true
end
local function spotFor(size, exclude, watts)
	local r = hrp()
	local src = freeSource("Power", r.Position, 200, watts)
	if not src then return end
	local net = freeSource("Net", src.att.WorldPosition, 24)
	if not net then return end
	local a, b = src.att.WorldPosition, net.att.WorldPosition
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = exclude
	params.RespectCanCollide = true
	local best, bestScore
	for dx = -10, 10, 1 do
		for dz = -10, 10, 1 do
			local p = Vector3.new(a.X + dx, math.max(a.Y, b.Y) + 2.5, a.Z + dz)
			local hit = workspace:Raycast(p, Vector3.new(0, -9, 0), params)
			if hit and hit.Normal.Y > 0.99 and hit.Instance:IsDescendantOf(myLot()) then
				local c = CFrame.new(p.X, hit.Position.Y + size.Y / 2 + 0.02, p.Z)
				local da, db = (c.Position - a).Magnitude, (c.Position - b).Magnitude
				local score = da + db + (da > 10 and 50 or 0) + (db > 10 and 15 or 0)
				if da < 20 and db < 20 and (not bestScore or score < bestScore) then
					local ok, cf = pcall(Handling.Settle, c, size, exclude)
					if ok and cf then best, bestScore = cf, score end
				end
			end
		end
	end
	return best
end

local function runJob(j)
	local m
	if j.uid then m = byUid(j.uid) end
	if j.uid and not m then log("เครื่องของงานนี้หายไป ยกเลิกงาน"); job = nil; return end
	local cur
	if m then
		local json = parse(m)
		if not json then return end
		cur = configOf(json)
	else cur = {case = j.newCase, parts = {}, uid = {}} end
	st.plan = j.title .. " · " .. money(j.cost)

	if not orderMissing(j, cur, m) then
		j.fail = (j.fail or 0) + 1
		if j.fail > 5 then log("สั่งของไม่ผ่าน เลิกงานนี้: " .. st.err); job = nil end
		task.wait(2)
		return
	end
	-- the case of a new machine
	if not m then
		local before = {}
		for _, o in ipairs(machines()) do before[o] = true end
		local box = boxesOf(j.newCase)[1]
		if not box then st.act = "รอของมาส่ง"; return end
		if not openBox(box) then return end
		m = waitFor(function()
			for _, o in ipairs(objects()) do
				if not before[o] and o:GetAttribute("PartId") == j.newCase and o:GetAttribute("Kind") == "Case" and o:GetAttribute("State") == "Loose" then return o end
			end
		end, 4)
		if not m then log("แกะเคสแล้วหาเคสไม่เจอ"); job = nil; return end
		j.uid = m:GetAttribute("Uid")
		return
	end
	if j.newCase and not j.placed then
		st.act = "ยกเคสไปตั้งใกล้ปลั๊ก"
		local size = rootOf(m).Size
		local cf = spotFor(size, {m, plr.Character}, sum(j.cfg).draw)
		if not cf then log("หาที่ตั้งเคสไม่ได้ ตั้งไว้ที่เดิม"); j.placed = true; return end
		if flat(cf.Position, rootOf(m).Position) < 3 then j.placed = true; return end
		if emptyHands() and take(m) then
			if goNear(cf.Position, 6) and putDown(m, cf) then j.placed = true else putDown(m) end
		end
		j.placeTry = (j.placeTry or 0) + 1
		if j.placeTry >= 3 then j.placed = true end
		return
	end

	local steps = diff(cur, j.cfg)
	if #steps == 0 then
		log("เสร็จ: " .. j.title)
		job = nil
		return
	end
	local waitingFor
	for _, s in ipairs(steps) do
		local id, part = s.part, PART[s.part]
		local model, why = fetch(id)
		if why == "opened" then return end
		if model then
			-- a running machine is switched off before its power supply / board parts are swapped
			if s.old then
				st.act = "ถอด " .. (PART[s.old] or {}).Name
				if not emptyHands() then return end
				local old = byUid(cur.uid[s.path])
				if not old then return end
				local ok, code = take(old)
				if not ok then
					if m:GetAttribute("Running") == true and not j.powerCut then
						j.powerCut = true
						st.act = "ปิดเครื่องก่อนถอด"
						if goTo(m, 5) then call("PartIntent", "Power", j.uid); task.wait(1) end
						return
					end
					j.fail = (j.fail or 0) + 1
					if j.fail > 5 then log(("ถอด %s ไม่ได้ (%s) เลิกงานนี้"):format(s.old, tostring(code))); job = nil end
					task.wait(1)
					return
				end
				removed[old:GetAttribute("Uid")] = true
				putDown(old)
				return
			end
			st.act = "ใส่ " .. part.Name
			if not emptyHands() then return end
			if not take(model) then
				j.fail = (j.fail or 0) + 1
				if j.fail > 6 then log("หยิบ " .. part.Name .. " ไม่ได้ เลิกงานนี้: " .. st.err); job = nil end
				return
			end
			if not goTo(m, 5) then putDown(model); return end
			local ok, code = call("PartIntent", "Seat", model:GetAttribute("Uid"), j.uid, s.path)
			task.wait(0.4)
			if ok then
				botHeld = nil
				st.fitted += 1
				j.fail = 0
			else
				putDown(model)
				if m:GetAttribute("Running") == true and not j.powerCut then
					j.powerCut = true
					if goTo(m, 5) then call("PartIntent", "Power", j.uid); task.wait(1) end
				else
					j.fail = (j.fail or 0) + 1
					if j.fail > 5 then log(("ใส่ %s ไม่ได้ (%s) เลิกงานนี้"):format(part.Name, tostring(code))); job = nil end
				end
			end
			return
		else waitingFor = waitingFor or part.Name end
	end
	st.act = "รอส่ง " .. tostring(waitingFor)
end

local function tidyStep()
	local b = building()
	local bin = b and b:FindFirstChild("RecycleBin")
	if not bin then return end
	for _, o in ipairs(objects()) do
		if o:GetAttribute("Kind") == "Box" and o:GetAttribute("Open") == true and o:GetAttribute("State") == "Loose" and ready("box" .. o:GetAttribute("Uid")) then
			local empty = tostring(o:GetAttribute("Title")):lower():find("empty")
			if empty then
				st.act = "ทิ้งกล่องเปล่า"
				backoff["box" .. o:GetAttribute("Uid")] = os.clock() + 60
				if emptyHands() and take(o) then
					if goTo(bin, 5) and call("PartIntent", "Recycle") then botHeld = nil; task.wait(0.4) else putDown(o) end
				end
				return true
			end
		end
	end
end
local function sellStep()
	for uid in pairs(removed) do
		local m = byUid(uid)
		if not m then removed[uid] = nil
		elseif m:GetAttribute("State") == "Loose" and ready("sell" .. uid) then
			local title = m:GetAttribute("Title")
			local before = cash()
			local ok = call("ShopIntent", "Sell", uid)
			backoff["sell" .. uid] = os.clock() + 60
			if ok then removed[uid] = nil; st.sold += 1; task.wait(0.5); log(("ขาย %s +%s"):format(tostring(title), money(math.max(cash() - before, 0)))) end
			return true
		end
	end
end
local function contractorStep()
	if (plr:GetAttribute("ContractorJob") or "") ~= "" then return end
	local tier, have = myTier(), (D().Premises or {}).Upgrades or {}
	local function owned(id) return have[id] or table.find(have, id) end
	for _, id in ipairs(ContractorCfg.Order) do
		local jb = ContractorCfg.Jobs[id]
		if jb and jb.Premises == tier and not owned(id) then
			local ok = true
			for _, r in ipairs(jb.Requires or {}) do ok = ok and owned(r) end
			if ok and cash() - e.reserve >= jb.Price then
				st.act = "จ้างช่างไฟ: " .. jb.Name
				if call("ContractorIntent", "Order", id) then st.spent += jb.Price; log(("จ้างช่างไฟ %s (%s)"):format(jb.Name, money(jb.Price))) end
				backoff.contractor = os.clock() + (jb.Seconds or 60) + 10
				return true
			end
			if ok then return end
		end
	end
end
local function moveStep()
	local i = table.find(MovingCfg.Order, myTier())
	local nxt = i and MovingCfg.Order[i + 1]
	local p = nxt and MovingCfg.Prices[nxt]
	if p and cash() - e.reserve >= p and ready("move") then
		backoff.move = os.clock() + 60
		st.act = "ซื้อที่ใหม่: " .. nxt
		if call("PremisesIntent", "Buy", nxt) then st.spent += p; log("ย้ายไป " .. nxt .. " แล้ว"); job = nil end
		return true
	end
end

-- ------------------------------------------------------------------ loops
local planAt, idlePlan = 0, nil
local function tick()
	if not myLot() then st.act = "ยังไม่มีที่ดินในเซิร์ฟนี้ (รอโหลด)"; return end
	local why = userBusy()
	if why then st.act = "พักให้: " .. why; return end
	if not (e.build and job) then st.act = "ดูแลอยู่ ไม่มีอะไรต้องทำ" end
	if e.fix and breakerStep() then return end
	if e.fix or e.build then
		local did = wiringFixStep(true)
		if did then return end
	end
	if e.cool and coolStep() then return end
	if not job and (e.power or e.build) and powerStep() then return end
	if e.build then
		if job then runJob(job); return end
		-- finish wiring a machine that has no cable yet
		for _, m in ipairs(machines()) do
			local s = wireStep(m)
			local json = parse(m)
			if s and json and sum(configOf(json)).eff > 0 then
				if s.need then
					local box = boxesOf(s.need)[1]
					if box then openBox(box); return end
					if waiting(s.need) == 0 then buy(s.need, 1) end
					st.act = "รอส่งสาย " .. s.need
					return
				elseif s.blocked then st.plan = s.blocked end
			end
		end
		if e.sellOld and sellStep() then return end
		if e.move and moveStep() then return end
		if os.clock() > planAt then
			planAt = os.clock() + 4
			local c, note = choose()
			if c then
				job = c
				log(("เริ่ม: %s (%s, +%g TF)"):format(c.title, money(c.cost), c.gain))
				return
			end
			idlePlan = note
			if e.contractor and ready("contractor") and (note == "วงจรไฟเต็ม" or note == "ไม่มีเต้ารับว่างที่ไฟพอ") and contractorStep() then return end
		end
		st.plan = idlePlan or "-"
	else
		if job then job = nil end
		st.plan = "ปิดอยู่"
	end
	if e.tidy and tidyStep() then return end
end
getgenv().__BAIDBG.candidates = candidates
getgenv().__BAIDBG.choose = choose
getgenv().__BAIDBG.fn = {take = take, putDown = putDown, goTo = goTo, goNear = goNear, machines = machines, parse = parse, configOf = configOf, sum = sum,
	wireStep = wireStep, powerStep = powerStep, breakerStep = breakerStep, findRest = findRest, looseParts = looseParts, byUid = byUid, spotFor = spotFor,
	plugInto = plugInto, freeSource = freeSource, circuitOf = circuitOf, circuitRoom = circuitRoom, tidyStep = tidyStep, heldModel = heldModel,
	emptyHands = emptyHands, userBusy = userBusy, call = call, setJob = function(j) job = j end, job = function() return job end}
task.spawn(function()
	while alive() do
		local ok, err = pcall(tick)
		if not ok then st.err = tostring(err); task.wait(1) end
		task.wait(0.35)
	end
end)

local lastGen
task.spawn(function()
	while alive() do
		local ok, err = pcall(function()
			local t = D().Training
			if not t then return end
			if lastGen and t.Gen > lastGen then
				local g
				for _, x in ipairs(TrainingCfg.Generations) do if x.Gen == t.Gen then g = x end end
				log(("AI รุ่น %d เสร็จ: %s เกรด %s"):format(t.Gen, g and g.Name or "?", tostring(t.Grade)))
			end
			lastGen = t.Gen
			if e.train and ready("train") then
				local run = t.Run
				if run and run.Active then
					if run.Paused and not run.Trouble then
						if call("TrainingIntent", "PauseRun", false) then log("กดเทรนต่อให้แล้ว") end
						backoff.train = os.clock() + 10
					end
				elseif (plr:GetAttribute("SiteCompute") or 0) > 0 then
					local nextGen
					for _, g in ipairs(TrainingCfg.Generations) do if g.Gen == t.Gen + 1 then nextGen = g end end
					if nextGen and (not nextGen.NeedsPremises or tierIndex(myTier()) >= tierIndex(nextGen.NeedsPremises)) then
						if call("TrainingIntent", "StartRun") then st.runs += 1; log(("เริ่มเทรนรุ่น %d %s"):format(nextGen.Gen, nextGen.Name)) end
					end
					backoff.train = os.clock() + 10
				end
			end
			if e.daily and ready("daily") then
				local at = plr:GetAttribute("DailyCrateAt")
				if type(at) == "number" and workspace:GetServerTimeNow() >= at then
					backoff.daily = os.clock() + 120
					local r = NetFolder:FindFirstChild("RF/CrateIntent")
					local good, res = pcall(r.InvokeServer, r, "Daily", "Daily")
					log(good and type(res) == "table" and res.Ok and "เปิดกล่องรายวันฟรีแล้ว" or ("กล่องรายวันไม่ผ่าน: " .. tostring(type(res) == "table" and res.Code or res)))
				end
			end
		end)
		if not ok then st.err = tostring(err) end
		task.wait(1)
	end
end)

local function redeemAll()
	local r = NetFolder:FindFirstChild("RF/RedeemCodeRF")
	local used = D().RedeemedCodes or {}
	local lines = {}
	for code, def in pairs(CodesCfg.Definitions) do
		if def.Enabled and not used[code] then
			local ok, res = pcall(r.InvokeServer, r, code)
			lines[#lines + 1] = code .. ": " .. (ok and type(res) == "table" and tostring(res.Message) or "ไม่ผ่าน")
			st.codes = table.concat(lines, "\n")
			task.wait(1.5)
		end
	end
	if #lines == 0 then st.codes = "ใส่ครบทุกโค้ดแล้ว" end
end

-- ------------------------------------------------------------------ anti-AFK + reconnect
restoreCaps()
local VirtualUser = game:GetService("VirtualUser")
local GuiService = game:GetService("GuiService")
local TeleportService = game:GetService("TeleportService")
local idleConn, errConn, rejoining
pcall(function() idleConn = plr.Idled:Connect(function()
	if not alive() or not e.antiAfk then return end
	pcall(function() VirtualUser:CaptureController(); VirtualUser:ClickButton2(Vector2.new()) end)
	st.wd = "anti-AFK · " .. os.date("%H:%M:%S")
end) end)
pcall(function() errConn = GuiService.ErrorMessageChanged:Connect(function()
	task.defer(function()
		if rejoining or not e.reconnect or not alive() then return end
		local ok, code = pcall(function() return GuiService:GetErrorCode().Value end)
		if not ok or type(code) ~= "number" or code < 256 or code >= 512 or code == 273 or code == 274 then return end
		rejoining = true
		st.wd = ("หลุด (code %d) → เข้าเกมใหม่"):format(code)
		task.wait(5)
		for _ = 1, 20 do
			if not e.reconnect or not alive() then break end
			pcall(function() TeleportService:Teleport(game.PlaceId, plr) end)
			task.wait(15)
		end
		rejoining = false
	end)
end) end)
if not idleConn then st.wd = "Anti-AFK ใช้ไม่ได้ใน executor นี้" end
if not errConn then st.wd = st.wd .. " · Auto Reconnect ใช้ไม่ได้ใน executor นี้" end
task.spawn(function()
	while alive() do task.wait(1) end
	for _, c in ipairs({idleConn, errConn}) do if c then pcall(function() c:Disconnect() end) end end
end)

-- ---------------------------------------------------------------------- UI
restoreCaps()
local okL, Lib = pcall(function()
	local src = getgenv().__TS_MACLIB or game:HttpGet("https://github.com/biggaboy212/Maclib/releases/latest/download/maclib.txt")
	return loadstring(src)()
end)
if not okL or not Lib then warn("[BAI] MacLib failed: " .. tostring(Lib)) return end
if not alive() then return end
local Win = Lib:Window({Title = "Build an AI", Subtitle = "Auto Train + Build", DragStyle = 1, ShowUserInfo = true, AcrylicBlur = false})
getgenv().__BAIW = Win
local TG = Win:TabGroup()
local Tabs = {
	Main = TG:Tab({Name = "Main", Image = "rbxassetid://10723346959"}),
	Build = TG:Tab({Name = "Auto Build", Image = "rbxassetid://10709769841"}),
	Settings = TG:Tab({Name = "Settings", Image = "rbxassetid://10734950309"}),
}
local function setText(lbl, txt) restoreCaps(); lbl:UpdateName(txt) end
local function toggle(sec, name, key, flag) sec:Toggle({Name = name, Default = e[key], Callback = function(v) e[key] = v; sv() end}, flag) end

local ML = Tabs.Main:Section({Side = "Left"})
ML:Header({Text = "ดูแลให้วิ่งตลอด (ไม่ใช้เงิน)"})
toggle(ML, "Auto Train (เทรนรุ่นต่อไปเอง)", "train", "BAITrain")
toggle(ML, "Auto Fix (สายหลุด / ไฟตัด)", "fix", "BAIFix")
toggle(ML, "Auto Power On (เปิดเครื่อง)", "power", "BAIPower")
toggle(ML, "ห้องร้อน → เปิดประตู", "cool", "BAICool")
toggle(ML, "Auto กล่องรายวันฟรี", "daily", "BAIDaily")
ML:Button({Name = "ใส่โค้ดทั้งหมด", Callback = function() task.spawn(function() pcall(redeemAll) end) end})
ML:Label({Text = "โค้ดให้กล่อง GPU + บูสต์เงิน/เทรน 10-15 นาที (กดตอนจะเล่นยาว)\nบอทต้องเดินไปใกล้ของ · คุณกด WASD หรือถือของอยู่ = บอทหยุดให้ทันที"})
local codeLbl = ML:Label({Text = "-"})
local MR = Tabs.Main:Section({Side = "Right"})
MR:Header({Text = "สถานะ"})
local stLbl = MR:Label({Text = "-"})
MR:Header({Text = "ทำอะไรไปบ้าง"})
local logLbl = MR:Label({Text = "-"})

local BL = Tabs.Build:Section({Side = "Left"})
BL:Header({Text = "Auto Build (ใช้เงินในเกม)"})
toggle(BL, "Auto Build (ซื้อ + ประกอบ)", "build", "BAIBuild")
toggle(BL, "└ สร้างเครื่องใหม่ได้ด้วย", "newTower", "BAINew")
toggle(BL, "└ ไฟไม่พอ → จ้างช่างไฟ", "contractor", "BAIContractor")
toggle(BL, "└ ขายของเก่าที่ถอดออก", "sellOld", "BAISell")
toggle(BL, "└ เงินถึง → ย้ายที่ใหญ่ขึ้น", "move", "BAIMove")
toggle(BL, "ทิ้งกล่องเปล่าลงถังเอง", "tidy", "BAITidy")
do
	local vals, opts, byLabel, def = {0, 100, 300, 500, 1000, 5000, 10000, 50000, 250000, 1000000}, {}, {}, 1
	for i, v in ipairs(vals) do opts[i] = v == 0 and "ไม่กัน (ใช้หมด)" or money(v); byLabel[opts[i]] = v; if v == e.reserve then def = i end end
	restoreCaps()
	BL:Dropdown({Name = "กันเงินไว้อย่างน้อย", Multi = false, Required = true, Options = opts, Default = def, Callback = function(v)
		if type(v) == "table" then v = v[1] or next(v) end
		if byLabel[v] then e.reserve = byLabel[v]; sv() end
	end}, "BAIReserve")
end
BL:Label({Text = "ซื้อของ → แกะกล่อง → ประกอบ → เสียบสาย → เปิดเครื่อง · ของเก่าขายได้ครึ่งราคา\nเลือกซื้อชิ้นที่ได้แรงต่อเงินคุ้มสุด แล้วคิด RAM / พาวเวอร์ / พัดลมให้พอดีเอง\nไม่ซื้อเกินที่เบรกเกอร์กับความร้อนรับไหว · เงินยังไม่ถึงจะเก็บรอ\nรองรับโรงรถกับอพาร์ตเมนต์ (เคสตั้งพื้น / เฟรม 6 การ์ด)\nโกดังขึ้นไปใช้ตู้แร็ค ยังไม่ประกอบให้ แต่ Auto Train / Fix / Power ใช้ได้"})
local BR = Tabs.Build:Section({Side = "Right"})
BR:Header({Text = "แผน"})
local planLbl = BR:Label({Text = "-"})
BR:Header({Text = "เครื่องทั้งหมด"})
local rigLbl = BR:Label({Text = "-"})

local S = Tabs.Settings:Section({Side = "Left"})
S:Header({Text = "ทั่วไป"})
pcall(function() S:Keybind({Name = "ซ่อน / โชว์หน้าต่าง", Default = Enum.KeyCode.RightShift, onBinded = function(k) pcall(function() Win:SetKeybind(k) end) end}, "BAIKey") end)
toggle(S, "Anti-AFK (กันเตะ 20 นาที)", "antiAfk", "BAIAfk")
toggle(S, "Auto Reconnect", "reconnect", "BAIReconnect")
local wdLbl = S:Label({Text = "-"})
S:Label({Text = "ตั้งค่าเซฟที่: " .. SF})
pcall(function() Win:SetKeybind(Enum.KeyCode.RightShift) end)

local PHASE = {Cruise = "กำลังเทรน", Stretch = "โค้งสุดท้าย", Test = "กำลังสอบ", Idle = "ไม่ได้เทรน", Paused = "หยุดอยู่"}
task.spawn(function()
	while alive() do
		local ok, err = pcall(function()
			local d = D()
			local t, run = d.Training or {}, (d.Training or {}).Run or {}
			local th = thermometer()
			local pct = run.Active and run.Size and run.Done and run.Done / run.Size * 100
			local rigs, on, total = {}, 0, 0
			for _, m in ipairs(machines()) do
				total += 1
				local json = parse(m)
				local s = json and sum(configOf(json)) or {}
				local running = m:GetAttribute("Running") == true
				if running then on += 1 end
				local gl = {}
				if json then for _, id in pairs(configOf(json).parts) do if (PART[id] or {}).Kind == "Gpu" then gl[#gl + 1] = PART[id].Name end end end
				if #rigs < 10 then
					rigs[#rigs + 1] = ("%s %s · %g TF · %d W · %s"):format(running and "เปิด" or "ปิด", m:GetAttribute("Title") or "?", m:GetAttribute("ComputeTF") or 0,
						s.draw or 0, #gl > 0 and table.concat(gl, ", ") or "ไม่มีการ์ดจอ")
				end
			end
			local heat = th and ("%d°C · ร้อน %d / ระบายได้ %d W"):format(th:GetAttribute("TempC") or 0, th:GetAttribute("HeatWatts") or 0, th:GetAttribute("CoolWatts") or 0) or "-"
			setText(stLbl, table.concat({
				"ตอนนี้: " .. st.act,
				("เงิน %s · รายได้ %s/นาที · ค่าไฟ %s/นาที"):format(money(cash()), money(plr:GetAttribute("IncomePerMin")), money(plr:GetAttribute("BillPerMin"))),
				("AI รุ่น %s เกรด %s · %s%s"):format(tostring(t.Gen), tostring(t.Grade), run.Active and ("เทรนรุ่น %s"):format(tostring(run.Gen)) or "ไม่ได้เทรน",
					pct and (" %.1f%% (%s)"):format(pct, PHASE[plr:GetAttribute("TrainPhase")] or tostring(plr:GetAttribute("TrainPhase"))) or ""),
				("พลังรวม %s TF · เครื่องเปิด %d/%d"):format(tostring(plr:GetAttribute("SiteCompute") or 0), on, total),
				"ห้อง: " .. heat,
				("เริ่มเทรน %d · ซ่อม %d · เปิดเครื่อง %d"):format(st.runs, st.fixes, st.powered),
				"Error ล่าสุด: " .. st.err,
			}, "\n"))
			setText(logLbl, #st.log > 0 and table.concat(st.log, "\n") or "-")
			setText(planLbl, ("%s\nตอนนี้: %s\nซื้อไป %d ชิ้น · ใช้เงิน %s · ใส่ %d ชิ้น · ขาย %d"):format(e.build and st.plan or "ปิดอยู่", st.act, st.bought, money(st.spent), st.fitted, st.sold))
			setText(rigLbl, #rigs > 0 and table.concat(rigs, "\n") or "ยังไม่มีเครื่อง")
			setText(codeLbl, "โค้ด: " .. st.codes)
			setText(wdLbl, "ล่าสุด: " .. st.wd)
		end)
		if not ok then st.uiErr = tostring(err) end
		task.wait(0.5)
	end
end)

restoreCaps()
pcall(function() Tabs.Main:Select() end)
pcall(function()
	Win.onUnloaded(function() if getgenv().__BAI == G then getgenv().__BAI = G + 1 end end)
end)
