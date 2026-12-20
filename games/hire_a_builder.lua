-- Hire a Builder! Construction Tycoon (place 103216309503071, universe 10768894927) - Llama Party House
-- Read from the game's own client code (2026-12-20, placeVersion 1983):
--   Plot:      workspace.Plots["Plot" .. player.PlotId]. Pickup pad = plot part {"MidPalletPickupZone",
--              "PalletPickupZone"}[plot.ConveyorLevel] (level 0 -> Map.SharedPickupZone). Drop pad = plot.DepositZone.
--   Grab:      Remotes.GrabBricks:FireServer("tap") while standing in a pickup pad (server caps 10 taps/s);
--              player attr Carrying, capacity = Config.carryCapacity(StrengthLevel, StrengthBoostTier).
--   Deposit:   standing in DepositZone drains Carrying. Config.Carry.travelCheck {speedSlack 1.6, margin 1 s}:
--              the server refuses the drop if you arrive sooner than dist / (WalkSpeed * 1.6) - 1 s after the
--              last grab, and does not re-check while you stand there. Grabbing has no travel check.
--              -> teleport grab, wait that long, teleport drop = 30 bricks per ~4.5 s (verified live, 3/3 drops).
--              firetouchinterest on DepositZone from afar does nothing.
--   Train:     Map.RoadGymN.{TreadmillN,BenchN}.StandPoint.TrainPrompt (reach 9) -> attr TrainingStation,
--              Remotes.TrainTap:FireServer() up to 5/s, Remotes.TrainLeave:FireServer(). Passive gain too.
--   Next:      plot attr AwaitingNext -> Remotes.StartNextBuilding:FireServer() (same as the arrow trigger).
--   Hire:      Remotes.PodiumBuy:FireServer(slot, false); offer attrs on plot OfferRarity/OfferPrice (slot 1),
--              OfferRarity2/OfferPrice2 ... ; server distance 24 from the podium.
--   Reroll:    Remotes.PodiumSpin:FireServer() next to plot.Recruiter - free (verified), result after ~2.6 s + 1 s cd.
--   Coins:     RewardChest OnClientEvent("open", cf, {{id, position, value, hat}}) on building finish ->
--              RewardChestCollect:FireServer(id) near the coin (server radius 30). "taken"/"gone" clear it.
--   Gifts:     Config.Christmas.gifts.spots {id, position}; Gifts:FireServer("claim", id) standing there
--              (claimRange 14; verified Gift1 +13,250). Found list = player attr GiftsFound.
--   Claims:    ClaimDaily:FireServer() when DailyNextAt passed; PlaytimeTruck:FireServer("claim", i) when
--              TruckPlayed + (now - TruckAt) >= steps[i].minutes*60 and TruckGot[i] == "0";
--              Contracts:FireServer("claim", i, id) when list[i].p >= n.

getgenv().__HAB = (getgenv().__HAB or 0) + 1
local G = getgenv().__HAB
pcall(function() if getgenv().__HABW then getgenv().__HABW:Unload() end end)
getgenv().__HABW = nil
local function alive() return getgenv().__HAB == G end

local setIdentity = setthreadidentity or set_thread_identity or setidentity or setthreadcontext
local function restoreCaps() pcall(function() if setIdentity then setIdentity(8) end end) end

local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local HS = game:GetService("HttpService")
local TS = game:GetService("TweenService")
local VirtualUser = game:GetService("VirtualUser")
local plr = Players.LocalPlayer

local Remotes = RS:WaitForChild("Remotes", 30)
local okC, Config = pcall(require, RS:WaitForChild("Shared", 30):WaitForChild("Config", 10))
restoreCaps()
if not (Remotes and okC and Config) then warn("[HireABuilder] game modules not ready") return end
local function R(n) return Remotes:FindFirstChild(n) end

local PICKUP_NAMES = {"MidPalletPickupZone", "PalletPickupZone"}
local SPEED_SLACK = (Config.Carry and Config.Carry.travelCheck and Config.Carry.travelCheck.speedSlack) or 1.6
local TRAVEL_MARGIN = (Config.Carry and Config.Carry.travelCheck and Config.Carry.travelCheck.marginSeconds) or 1
local TAP_GAP = 1 / math.max(1, (Config.Carry and Config.Carry.tapMaxPerSecond) or 10)
local TRAIN_GAP = 1 / math.max(1, (Config.Training and Config.Training.maxTapsPerSecond) or 5)
local PODIUM_MODELS = (Config.Podium and Config.Podium.slotModels) or {"RollPodium2", "RollPodium", "RollPodium3"}

local RARITIES = {}
for i, r in ipairs(Config.Rarities or {}) do RARITIES[i] = r.id end
local RANK = {}
for i, id in ipairs(RARITIES) do RANK[id] = i end

-- ------------------------------------------------------------------ settings
local DIR = "HireABuilder"
local SF = ("%s/state_%d.json"):format(DIR, plr.UserId)
local DEFAULTS = {farm = false, move = "teleport", tweenSpeed = 28, safety = 0,
	train = false, trainKind = "Strength", cycleMin = 5,
	nextBuilding = false, bestTeam = false, daily = false, truck = false, contracts = false,
	hire = false, hireMin = "Mythic", hireKeep = 0, reroll = false, coins = false, gifts = false, antiAfk = true,
	estate = false, estateMin = 1.5, estateDecline = false, gameRoll = true, autoPlace = false, autoPlaceRepack = false, wake = false}
local e = {}
pcall(function()
	if isfile and isfile(SF) then
		local t = HS:JSONDecode(readfile(SF))
		if type(t) == "table" then e = t end
	end
end)
for k, v in pairs(DEFAULTS) do if e[k] == nil then e[k] = v end end
local function sv()
	pcall(function()
		if makefolder and not isfolder(DIR) then makefolder(DIR) end
		writefile(SF, HS:JSONEncode(e))
	end)
end
sv()

local st = {act = "-", err = "-", trips = 0, bricks = 0, lastTrip = "-", cyc = "-", trainGain = 0,
	next = 0, daily = 0, truck = 0, contracts = 0, hires = 0, lastHire = "-", best = 0, afk = "-",
	rerolls = 0, offers = "-", coins = 0, coinCash = 0, gifts = 0, giftCash = 0,
	estateSold = 0, estateCash = 0, estateKept = 0, estateLast = "-",
	placed = 0, moved = 0, placeLast = "-", board = "-", woken = 0}
getgenv().__HABDBG = {e = e, st = st}

local function A(k, d) local v = plr:GetAttribute(k) if v == nil then return d end return v end
local function num(k) return tonumber(plr:GetAttribute(k)) or 0 end
local function now() return workspace:GetServerTimeNow() end
local function short(n)
	n = tonumber(n) or 0
	local s = {"", "K", "M", "B", "T", "Qa", "Qi"}
	local i = 1
	while math.abs(n) >= 1000 and i < #s do n = n / 1000; i = i + 1 end
	return (i == 1 and tostring(math.floor(n)) or ("%.2f"):format(n)) .. s[i]
end
local function json(k)
	local s = plr:GetAttribute(k)
	if type(s) ~= "string" or s == "" then return nil end
	local ok, t = pcall(HS.JSONDecode, HS, s)
	return ok and t or nil
end

local function plots() return workspace:FindFirstChild("Plots") end
local function plotById(id)
	local p = plots()
	return id ~= 0 and p and p:FindFirstChild("Plot" .. id) or nil
end
local function myPlot() return plotById(num("PlotId")) end
local function workPlot()
	local w = num("WorkPlotId")
	return (w ~= 0 and plotById(w)) or myPlot()
end

local function charParts()
	local ch = plr.Character
	local hrp = ch and ch:FindFirstChild("HumanoidRootPart")
	local hum = ch and ch:FindFirstChildOfClass("Humanoid")
	if not hrp or not hum or hum.Health <= 0 then return nil end
	return hrp, hum
end

local function capacity()
	local ok, c = pcall(Config.carryCapacity, math.clamp(math.floor(num("StrengthLevel")), 1, #Config.Strength), num("StrengthBoostTier"))
	return ok and tonumber(c) or 30
end
local function carrying() return num("Carrying") end

local function pickupZone()
	local p = workPlot()
	local lvl = p and tonumber(p:GetAttribute("ConveyorLevel")) or 0
	local name = PICKUP_NAMES[lvl]
	local z = name and p:FindFirstChild(name, true)
	if z and z:IsA("BasePart") then return z end
	local map = workspace:FindFirstChild("Map")
	z = map and map:FindFirstChild("SharedPickupZone", true)
	return z and z:IsA("BasePart") and z or nil
end
local function depositZone()
	local p = workPlot()
	local z = p and p:FindFirstChild("DepositZone", true)
	return z and z:IsA("BasePart") and z or nil
end

-- ------------------------------------------------------------------ movement
local userHold = 0
local inputConn = game:GetService("UserInputService").InputBegan:Connect(function(i, gp)
	if gp then return end
	local k = i.KeyCode
	if k == Enum.KeyCode.W or k == Enum.KeyCode.A or k == Enum.KeyCode.S or k == Enum.KeyCode.D or k == Enum.KeyCode.Space then
		userHold = os.clock() + 3
	end
end)
local function flat(a, b) return (Vector3.new(a.X, 0, a.Z) - Vector3.new(b.X, 0, b.Z)).Magnitude end

-- while TrainingStation is set the server anchors the root part at the machine and checks distances from
-- there (gift claims came back "far"), so anything that moves gets off the machine first
local trainingNow = false
local function leaveMachine()
	if A("TrainingStation", "") == "" then return end
	pcall(function() R("TrainLeave"):FireServer() end)
	local t0 = os.clock()
	while alive() and os.clock() - t0 < 3 do
		local hrp = charParts()
		if A("TrainingStation", "") == "" and not (hrp and hrp.Anchored) then
			-- the server anchors us on the machine, so we only get the character back a moment after it lets go;
			-- a teleport before that stays client-side and the server still sees us at the machine
			task.wait(0.35)
			break
		end
		task.wait(0.1)
	end
end

-- tween speed is capped under the server's own travel allowance (WalkSpeed * 1.6) so drops still count
local function goTo(pos)
	if not trainingNow then leaveMachine() end
	local hrp, hum = charParts()
	if not hrp then return false end
	local target = CFrame.new(pos + Vector3.new(0, 3, 0))
	if e.move == "tween" then
		local cap = hum.WalkSpeed * SPEED_SLACK * 0.95
		local spd = math.clamp(tonumber(e.tweenSpeed) or 28, 10, math.max(10, cap))
		local tw = TS:Create(hrp, TweenInfo.new((hrp.Position - target.Position).Magnitude / spd, Enum.EasingStyle.Linear), {CFrame = target})
		tw:Play()
		while alive() and tw.PlaybackState == Enum.PlaybackState.Playing do task.wait(0.05) end
		pcall(function() hrp.AssemblyLinearVelocity = Vector3.zero end)
	else
		hrp.CFrame = target
		pcall(function() hrp.AssemblyLinearVelocity = Vector3.zero end)
	end
	return true
end

-- ------------------------------------------------------------------ hire podium: reroll + buy
-- PodiumSpin is free (verified: 3 new offers, cash unchanged), server shows the result after spinSeconds and
-- allows the next one after rerollCooldown. Stand next to plot.Recruiter for it; buy next to the podium.
-- measured: spamming PodiumSpin every 0.15 s gives a new result every 3.92-3.96 s (the spin lands ~2.7 s after
-- it is accepted, then ~1.2 s cooldown); extra fires in between are ignored. A fixed timer kept firing a hair
-- early and lost whole cycles, so we watch the OfferSpin counters for the real result and fire again from
-- result + 1.1 s, retrying every 0.2 s.
local lastResult, lastSpinFire, spinSig = 0, 0, ""
local function readSpinSig()
	local p = plots() and plots():FindFirstChild("Plot" .. num("PlotId"))
	if not p then return "" end
	return tostring(p:GetAttribute("OfferSpin")) .. "/" .. tostring(p:GetAttribute("OfferSpin2")) .. "/" .. tostring(p:GetAttribute("OfferSpin3"))
end
task.spawn(function()
	spinSig = readSpinSig()
	while alive() do
		local sg = readSpinSig()
		if sg ~= spinSig then
			spinSig = sg
			lastResult = os.clock()
			if os.clock() - lastSpinFire < 6 then st.rerolls = st.rerolls + 1 end
		end
		task.wait(0.05)
	end
end)
local function canSpin()
	return os.clock() >= lastResult + 1.1 and os.clock() - lastSpinFire >= 0.2
end

local function offer(plot, slot)
	local sfx = slot == 1 and "" or tostring(slot)
	return plot:GetAttribute("OfferRarity" .. sfx), tonumber(plot:GetAttribute("OfferPrice" .. sfx))
end

local function offerList(plot)
	local out = {}
	local slots = math.clamp(tonumber(plot:GetAttribute("RollSlots")) or 1, 1, 3)
	for slot = 1, slots do
		local rar, price = offer(plot, slot)
		local sfx = slot == 1 and "" or tostring(slot)
		if rar and rar ~= "" then
			out[#out + 1] = {slot = slot, rar = rar, rank = RANK[rar] or 0, price = price or 0,
				locked = plot:GetAttribute("OfferLocked" .. sfx) == true}
		end
	end
	return out
end

local function atPodium(plot, slot)
	local pod = plot:FindFirstChild(PODIUM_MODELS[slot] or "")
	if not pod then return false end
	local hrp = charParts()
	local pp = pod:GetPivot().Position
	if hrp and flat(hrp.Position, pp + Vector3.new(0, 0, 6)) > 4 then goTo(pp + Vector3.new(0, 0, 6)) task.wait(0.5) end
	return true
end

-- ToggleRollLock:FireServer(slot) flips the freeze (verified); a second flip right after is ignored, so wait
local lastLock = 0
local function setLock(plot, o, want, far)
	local sfx = o.slot == 1 and "" or tostring(o.slot)
	if (plot:GetAttribute("OfferLocked" .. sfx) == true) == want then return true end
	if not far and not atPodium(plot, o.slot) then return false end
	for _ = 1, 3 do
		local gap = 0.7 - (os.clock() - lastLock)
		if gap > 0 then task.wait(gap) end
		pcall(function() R("ToggleRollLock"):FireServer(o.slot) end)
		lastLock = os.clock()
		local t0 = os.clock()
		while alive() and os.clock() - t0 < 1.2 and (plot:GetAttribute("OfferLocked" .. sfx) == true) ~= want do task.wait(0.05) end
		if (plot:GetAttribute("OfferLocked" .. sfx) == true) == want then return true end
	end
	return false
end

-- keep every target we can't buy yet frozen, best first. "acted" = changed a freeze, "hold" = a target sits on an
-- unfrozen slot with every freeze in use (rolling would throw it away), nil = free to roll
local function freezeStep(plot, list, goods, far)
	local limit = math.max(num("LockLimit"), 1)
	for _, o in ipairs(goods) do
		if not o.locked then
			local used, weakest = 0, nil
			for _, x in ipairs(list) do
				if x.locked then
					used = used + 1
					if not weakest or x.rank < weakest.rank or (x.rank == weakest.rank and x.price > weakest.price) then weakest = x end
				end
			end
			if used < limit then
				if setLock(plot, o, true, far) then st.locks = (st.locks or 0) + 1 return "acted" end
			elseif weakest and weakest.rank < o.rank then
				if setLock(plot, weakest, false, far) and setLock(plot, o, true, far) then st.locks = (st.locks or 0) + 1 return "acted" end
			end
			break
		end
	end
	for _, o in ipairs(goods) do
		if not o.locked then
			st.offers = st.offers .. (" · Freeze เต็ม (%d ช่อง) หยุดสุ่ม รอเงินซื้อ"):format(limit)
			return "hold"
		end
	end
	return nil
end

-- Game Pass auto roll (Remotes.AutoRoll): "toggle" true/false, "stopAt" rarity. Verified: it rolls ~every 3.2 s
-- server-side from anywhere (tested 105 studs away), stops by itself (AutoRollOn -> false) when any unfrozen slot
-- reaches stopAt, frozen slots are skipped and don't stop it, and ToggleRollLock also works from afar. So with the
-- pass the whole reroll loop runs without moving the character: training / bricks keep going.
local AR_STOPS = {}
for _, id in ipairs((Config.AutoRoll and Config.AutoRoll.stopRarities) or {}) do AR_STOPS[id] = true end
local function GAME_ROLL()
	return e.reroll and e.gameRoll ~= false and plr:GetAttribute("AutoRollPass") == true and R("AutoRoll") ~= nil
end
local arOwned, arLastFire = false, 0
-- the server ignores PodiumBuy while a podium is mid-spin (verified: with the game roll ON an affordable frozen
-- Inferno sat unbought for minutes, buys only slipped through in the short gap between spins). So with a target
-- we can pay for, the roll is switched off and the buy waits until the last spin has landed.
local arPrevOn, arOffAt = false, 0
local function affordableTarget(plot)
	if not e.hire then return nil end
	local minRank = RANK[e.hireMin] or 6
	local keep = (tonumber(e.hireKeep) or 0) * 1000
	for _, o in ipairs(offerList(plot)) do
		if o.rank >= minRank and o.price > 0 and num("Cash") - o.price >= keep then return o end
	end
	return nil
end
local function rollSettled()
	if plr:GetAttribute("AutoRollOn") == true then return false end
	return lastResult > arOffAt + 0.05 or os.clock() - arOffAt >= 3.3
end
local function arFire(...)
	if os.clock() - arLastFire < 0.6 then return false end
	arLastFire = os.clock()
	local args = table.pack(...)
	pcall(function() R("AutoRoll"):FireServer(table.unpack(args, 1, args.n)) end)
	return true
end
local function gameRollStep()
	local on = plr:GetAttribute("AutoRollOn") == true
	if arPrevOn and not on then arOffAt = os.clock() end
	arPrevOn = on
	if not GAME_ROLL() then
		if arOwned and on then arFire("toggle", false) end
		if not on then arOwned = false end
		return
	end
	local plot = myPlot()
	if not plot then return end
	local stopAt = AR_STOPS[e.hireMin] and e.hireMin or "Rare"
	if plr:GetAttribute("AutoRollStopAt") ~= stopAt then arFire("stopAt", stopAt) return end
	local minRank = RANK[e.hireMin] or 6
	local list, goods = offerList(plot), {}
	local names = {}
	for _, o in ipairs(list) do
		names[#names + 1] = o.rar .. (o.locked and "❄" or "")
		if o.rank >= minRank then goods[#goods + 1] = o end
	end
	table.sort(goods, function(x, y) if x.rank ~= y.rank then return x.rank > y.rank end return x.price < y.price end)
	st.offers = (#names > 0 and table.concat(names, ", ") or "-") .. " · Auto Roll เกม " .. (on and "ON" or "OFF")
	if goods[1] then st.offers = st.offers .. (" · ได้ %s $%s"):format(goods[1].rar, short(goods[1].price)) end
	local buy = affordableTarget(plot)
	if buy then
		st.offers = st.offers .. (" · หยุด Auto Roll ไปซื้อ %s"):format(buy.rar)
		if on then arFire("toggle", false) end
		return
	end
	local f = freezeStep(plot, list, goods, true)
	if f == "acted" then return end
	if f == "hold" then
		if on then arFire("toggle", false) end
		return
	end
	local open = 0
	for _, o in ipairs(list) do if not o.locked then open = open + 1 end end
	if #list > 0 and open == 0 then
		st.offers = st.offers .. " · ทุกช่อง Freeze อยู่"
		if on then arFire("toggle", false) end
		return
	end
	if not on and arFire("toggle", true) then arOwned = true end
end
task.spawn(function()
	while alive() do
		local ok, err = pcall(gameRollStep)
		if not ok then st.err = "AutoRoll: " .. tostring(err) end
		task.wait(0.3)
	end
end)

-- an offer at/above the target that we can pay for right now (lets training step off to buy it)
local function buyReady()
	local plot = myPlot()
	return plot ~= nil and affordableTarget(plot) ~= nil
end

-- returns true when it used the character this call
-- order: buy the best affordable target -> freeze an unaffordable target (swap out a weaker freeze if all
-- freezes are used) -> reroll the rest. Frozen slots survive the reroll, so the target waits for the cash.
local function podiumStep()
	if not (e.reroll or e.hire) then return false end
	local plot = myPlot()
	if not plot then return false end
	local minRank = RANK[e.hireMin] or 6
	local keep = (tonumber(e.hireKeep) or 0) * 1000
	local list = offerList(plot)
	local names, goods = {}, {}
	for _, o in ipairs(list) do
		names[#names + 1] = o.rar .. (o.locked and "❄" or "")
		if o.rank >= minRank then goods[#goods + 1] = o end
	end
	table.sort(goods, function(x, y) if x.rank ~= y.rank then return x.rank > y.rank end return x.price < y.price end)
	if not GAME_ROLL() then st.offers = #names > 0 and table.concat(names, ", ") or "-" end

	if e.hire then
		for _, o in ipairs(goods) do
			if o.price > 0 and num("Cash") - o.price >= keep then
				if not atPodium(plot, o.slot) then return false end
				if GAME_ROLL() then
					local t0 = os.clock()
					while alive() and not rollSettled() and os.clock() - t0 < 5 do
						st.act = "รอ Auto Roll หยุดหมุน แล้วซื้อ " .. o.rar
						task.wait(0.1)
					end
				end
				local cash0 = num("Cash")
				for _ = 1, 3 do
					pcall(function() R("PodiumBuy"):FireServer(o.slot, false) end)
					local t0 = os.clock()
					while alive() and os.clock() - t0 < 1.5 and num("Cash") >= cash0 do task.wait(0.1) end
					if num("Cash") < cash0 then break end
				end
				if num("Cash") < cash0 then
					st.hires = st.hires + 1
					st.lastHire = ("%s $%s · %s"):format(o.rar, short(o.price), os.date("%H:%M:%S"))
				end
				return true
			end
		end
	end

	local best = goods[1]
	if best and not GAME_ROLL() then
		st.offers = st.offers .. (e.hire and (" · รอเงินซื้อ %s $%s"):format(best.rar, short(best.price))
			or (" · ได้ %s แล้ว (Auto Hire ปิด กดซื้อเอง)"):format(best.rar))
	end
	if not e.reroll then return false end

	if GAME_ROLL() then return false end -- freezing + rolling run in gameRollStep, off the character

	local f = freezeStep(plot, list, goods, false)
	if f == "acted" then return true end
	if f == "hold" then return false end

	local open = 0
	for _, o in ipairs(list) do if not o.locked then open = open + 1 end end
	if #list > 0 and open == 0 then st.offers = st.offers .. " · ทุกช่อง Freeze อยู่" return false end
	if canSpin() and plr:GetAttribute("OfferCanReroll") ~= false then
		local rec = plot:FindFirstChild("Recruiter")
		if not rec then return false end
		local rp = rec:GetPivot().Position + Vector3.new(0, 0, 4)
		local hrp = charParts()
		if not hrp or flat(hrp.Position, rp) > 5 then goTo(rp) task.wait(0.3) end
		pcall(function() R("PodiumSpin"):FireServer() end)
		lastSpinFire = os.clock()
		return true
	end
	return false
end

-- ------------------------------------------------------------------ reward coins (building finished)
-- RewardChest:OnClientEvent("open", chestCFrame, {{id, position, value, hat}, ...}) when one of our buildings
-- finishes; RewardChestCollect:FireServer(id) picks one up (server radius 30, pickup after the spill).
-- "taken"/"gone" = picked up / expired, "refused" = too far.
local coinQ, coinAt = {}, 0
local chestConn = R("RewardChest") and R("RewardChest").OnClientEvent:Connect(function(kind, a2, a3)
	if kind == "open" and type(a3) == "table" then
		for _, c in ipairs(a3) do
			if type(c) == "table" and type(c.id) == "number" and typeof(c.position) == "Vector3" then
				coinQ[c.id] = {pos = c.position, value = tonumber(c.value) or 0, tries = 0}
			end
		end
		coinAt = os.clock() + ((Config.RewardChest and Config.RewardChest.buildupSeconds) or 3.6) + 1.2
	elseif (kind == "taken" or kind == "gone") and type(a2) == "number" then
		if kind == "taken" and coinQ[a2] then st.coins = st.coins + 1 end
		coinQ[a2] = nil
	elseif kind == "clear" then
		table.clear(coinQ)
	end
end)
-- the game's own client picks a coin up when the root is within 6 studs (flat) of it and fires the collect
-- itself, so walking the ChestCoin parts in workspace.RewardChestFx also clears coins whose "open" event we never
-- saw (script reloaded mid-spill) or whose remote collect was refused
local looseTries = setmetatable({}, {__mode = "k"})
local function looseCoins()
	local out = {}
	local f = workspace:FindFirstChild("RewardChestFx")
	if not f then return out end
	for _, c in ipairs(f:GetChildren()) do
		if c.Name == "ChestCoin" and (looseTries[c] or 0) < 3 then
			local ok, pos = pcall(function() return c:GetPivot().Position end)
			if ok then out[#out + 1] = {part = c, pos = pos} end
		end
	end
	return out
end
local function coinsPending()
	if not e.coins or os.clock() < coinAt then return false end
	return next(coinQ) ~= nil or #looseCoins() > 0
end
local function doCoins()
	leaveMachine() -- anchored on a machine = teleports never reach the server and every collect is "refused"
	pcall(function() R("RewardChestUnlock"):FireServer() end)
	local cash0 = num("Cash")
	local ids = {}
	for id in pairs(coinQ) do ids[#ids + 1] = id end
	table.sort(ids)
	for _, id in ipairs(ids) do
		local c = coinQ[id]
		if c and alive() then
			local hrp = charParts()
			if hrp and (hrp.Position - c.pos).Magnitude > 20 then goTo(c.pos) task.wait(0.35) end
			st.act = ("เก็บเหรียญ %d ชิ้น"):format(#ids)
			pcall(function() R("RewardChestCollect"):FireServer(id) end)
			c.tries = c.tries + 1
			if c.tries >= 4 then coinQ[id] = nil end
			task.wait(0.12)
		end
	end
	for _, c in ipairs(looseCoins()) do
		if not alive() then break end
		if c.part.Parent then
			looseTries[c.part] = (looseTries[c.part] or 0) + 1
			st.act = "เก็บเหรียญที่ตกอยู่"
			goTo(c.pos)
			local t0 = os.clock()
			while alive() and c.part.Parent and os.clock() - t0 < 0.5 do task.wait(0.05) end
		end
	end
	task.wait(0.6)
	st.coinCash = st.coinCash + math.max(0, num("Cash") - cash0)
end

-- ------------------------------------------------------------------ hidden gifts (Christmas event)
local GIFTS = Config.Christmas and Config.Christmas.gifts
local giftTries, giftReply = {}, {}
local giftConn = R("Gifts") and R("Gifts").OnClientEvent:Connect(function(kind, id)
	if type(id) == "string" then giftReply[id] = kind end
end)
local function giftFound(id)
	for s in tostring(A("GiftsFound", "")):gmatch("[^,]+") do if s == id then return true end end
	return false
end
local function nextGift()
	if not (e.gifts and GIFTS and GIFTS.spots and A("GiftsActive", false) == true) then return nil end
	if tonumber(GIFTS.endsAt) and now() > GIFTS.endsAt then return nil end
	for _, s in ipairs(GIFTS.spots) do
		if typeof(s.position) == "Vector3" and not giftFound(s.id) and (giftTries[s.id] or 0) < 3 then return s end
	end
	return nil
end
local function doGift(s)
	st.act = "เก็บกล่องของขวัญ " .. s.id
	giftTries[s.id] = (giftTries[s.id] or 0) + 1
	giftReply[s.id] = nil
	local cash0 = num("Cash")
	goTo(s.position)
	task.wait(0.8)
	pcall(function() R("Gifts"):FireServer("claim", s.id) end)
	local t0 = os.clock()
	while alive() and os.clock() - t0 < 2.5 and not giftFound(s.id) do task.wait(0.1) end
	if giftFound(s.id) then
		st.gifts = st.gifts + 1
		st.giftCash = st.giftCash + math.max(0, num("Cash") - cash0)
	end
end

-- ------------------------------------------------------------------ real estate agents
-- Agents in workspace.RealEstateAgents queue at the market; the front one (Phase "wait", OwnerUserId = us)
-- wants BuildingName. RealEstateRespond(VisitId, "open") rolls Multiplier (0.5-2.5) and Offer = Value * x once
-- per visit (re-open keeps the same roll, verified). Then "sell" or "keep".
local estateDone, estateTries, estateRetryAt = {}, {}, {}
local lastNotify = ""
pcall(function()
	R("Notify").OnClientEvent:Connect(function(msg) if type(msg) == "string" then lastNotify = msg:sub(1, 80) end end)
end)
local function myAgent()
	if not e.estate then return nil end
	local folder = workspace:FindFirstChild("RealEstateAgents")
	if not folder then return nil end
	for _, a in ipairs(folder:GetChildren()) do
		local vid = a:GetAttribute("VisitId")
		if type(vid) == "number" and not estateDone[vid] and (estateTries[vid] or 0) < 6
			and a:GetAttribute("OwnerUserId") == plr.UserId and a:GetAttribute("Phase") == "wait" and a:GetAttribute("Sold") ~= true
			and os.clock() >= (estateRetryAt[vid] or 0) then
			return a
		end
	end
	return nil
end
local function doEstate(a)
	local vid = a:GetAttribute("VisitId")
	local name = tostring(a:GetAttribute("BuildingName") or "?")
	local RE = R("RealEstateRespond")
	if not RE then st.err = "ไม่เจอรีโมต RealEstateRespond" estateDone[vid] = true return end
	st.act = "คุยกับนายหน้า: " .. name
	estateTries[vid] = (estateTries[vid] or 0) + 1
	estateRetryAt[vid] = os.clock() + 4
	-- sell / keep are distance-checked; "open" is not, so a teleport the server never saw (still anchored on a
	-- training machine) used to roll x fine and then lose the answer
	leaveMachine()
	local hrp0 = charParts()
	if A("TrainingStation", "") ~= "" or (hrp0 and hrp0.Anchored) then st.estateLast = name .. " · ยังลุกจากเครื่องไม่ได้ ลองใหม่" return end
	goTo(a:GetPivot().Position + Vector3.new(0, 0, 5))
	task.wait(0.4)
	if (tonumber(a:GetAttribute("Multiplier")) or 0) <= 0 then pcall(function() RE:FireServer(vid, "open") end) end
	local t0 = os.clock()
	while alive() and a.Parent and (tonumber(a:GetAttribute("Multiplier")) or 0) <= 0 and os.clock() - t0 < 3 do task.wait(0.1) end
	local m = tonumber(a:GetAttribute("Multiplier")) or 0
	if m <= 0 then return end
	local offer = tonumber(a:GetAttribute("Offer")) or 0
	local minX = tonumber(e.estateMin) or 1.5
	st.estateLast = ("%s x%.1f ($%s)"):format(name, m, short(offer))
	if m + 1e-6 >= minX then
		local cash0 = num("Cash")
		lastNotify = ""
		pcall(function() RE:FireServer(vid, "sell") end)
		local t1 = os.clock()
		while alive() and a.Parent and a:GetAttribute("Sold") ~= true and a:GetAttribute("Phase") == "wait" and os.clock() - t1 < 3 do task.wait(0.1) end
		-- cash alone is no proof (brick / showcase income lands all the time); the agent flips Sold and walks off
		if a:GetAttribute("Sold") == true or (a.Parent and a:GetAttribute("Phase") ~= "wait" and num("Cash") - cash0 >= offer * 0.9) then
			estateDone[vid] = true
			st.estateSold = st.estateSold + 1
			st.estateCash = st.estateCash + offer
			st.estateLast = st.estateLast .. " · ขายแล้ว"
		else
			st.estateLast = st.estateLast .. " · ขายไม่ผ่าน" .. (lastNotify ~= "" and (" (" .. lastNotify .. ")") or "") .. " ลองใหม่"
		end
	elseif e.estateDecline then
		pcall(function() RE:FireServer(vid, "keep") end)
		local t1 = os.clock()
		while alive() and a.Parent and a:GetAttribute("Phase") == "wait" and os.clock() - t1 < 3 do task.wait(0.1) end
		if a.Parent and a:GetAttribute("Phase") == "wait" then
			st.estateLast = st.estateLast .. " · กด KEEP ไม่ผ่าน ลองใหม่"
			return
		end
		estateDone[vid] = true
		st.estateKept = st.estateKept + 1
		st.estateLast = st.estateLast .. (" · ไม่ขาย (ต่ำกว่า x%.1f)"):format(minX)
	else
		estateDone[vid] = true
		st.estateLast = st.estateLast .. (" · ต่ำกว่า x%.1f ปล่อยรอไว้"):format(minX)
	end
end

-- ------------------------------------------------------------------ wake sleepy builders
-- Plot attr SleepingSlots lists napping workers; the game puts a "WakePrompt" on each one's head in
-- workspace.LocalWorkers (own plot only) whose Triggered fires Remotes.WakeBuilder(slot). The server wants us
-- within Config.Sleep.wakeDistance (16) of that worker and at most one wake per minInterval (0.3 s): a remote
-- fired from afar or faster is silently ignored (verified). Fresh naps start all the time (up to a third of the
-- team), each wake gives the builder wakeBoostMultiplier x speed for a few seconds.
local SLEEP = Config.Sleep or {}
local WAKE_GAP = (tonumber(SLEEP.minInterval) or 0.3) + 0.06
local wakeTries = setmetatable({}, {__mode = "k"})
local lastWake = 0
local function sleepyPrompts()
	if not e.wake then return {} end
	local plot = myPlot()
	if not plot or tostring(plot:GetAttribute("SleepingSlots") or "") == "" then return {} end
	local out = {}
	local lw = workspace:FindFirstChild("LocalWorkers")
	if not lw then return out end
	for _, d in ipairs(lw:GetDescendants()) do
		if d:IsA("ProximityPrompt") and d.Name == "WakePrompt" and d.Parent and d.Parent:IsA("BasePart") and (wakeTries[d] or 0) < 3 then
			out[#out + 1] = d
		end
	end
	return out
end
local function doWake(list)
	for _, pr in ipairs(list) do
		if not alive() then break end
		if pr.Parent then
			wakeTries[pr] = (wakeTries[pr] or 0) + 1
			st.act = ("ปลุกช่าง %d ตัว"):format(#list)
			goTo(pr.Parent.Position + Vector3.new(0, -1, 2))
			task.wait(0.15)
			local gap = WAKE_GAP - (os.clock() - lastWake)
			if gap > 0 then task.wait(gap) end
			if pr.Parent then
				if fireproximityprompt then pcall(fireproximityprompt, pr) end
				lastWake = os.clock()
			end
		end
	end
	-- the game destroys a worker's WakePrompt when its nap ends
	task.wait(0.6)
	for _, pr in ipairs(list) do if not pr.Parent then st.woken = st.woken + 1 end end
end

-- ------------------------------------------------------------------ market auto place
-- Market board = CityLayout.boardSize() (8x5) plus Config.marketExtraRows(MarketExpansions) rows at negative y.
-- Placed minis are plot.CityItems children (attrs Id/X/Y/Rot). Remotes.CityEdit:FireServer("place", id, x, y, rot)
-- and ("move", fromX, fromY, toX, toY, rot) work from anywhere (verified 27 studs off the board) and a move keeps
-- the mini's MiniSince (its value keeps appreciating). Every placed mini is +1% delivery cash (cap
-- showcaseBonusMax) and something real estate agents can buy, so the goal is "as many minis as fit".
local okL, CityLayout = pcall(require, RS.Shared:WaitForChild("CityLayout", 10))
local function idSet(attr)
	local out = {}
	for s in tostring(A(attr, "")):gmatch("[^,]+") do out[s] = true end
	return out
end
local function boardRange()
	local bx, by = CityLayout.boardSize()
	local extra = 0
	pcall(function() extra = Config.marketExtraRows(num("MarketExpansions")) or 0 end)
	return bx, by, extra
end
local function readBoard()
	local plot = myPlot()
	local folder = plot and plot:FindFirstChild("CityItems")
	local items = {}
	if not folder then return nil end
	for _, j in ipairs(folder:GetChildren()) do
		local id, x, y, r = j:GetAttribute("Id"), j:GetAttribute("X"), j:GetAttribute("Y"), j:GetAttribute("Rot")
		if type(id) == "string" and type(x) == "number" and type(y) == "number" and type(r) == "number" then
			items[#items + 1] = {id = id, x = x, y = y, rot = r}
		end
	end
	return items
end
local function occupancy(items, skip)
	local occ = {}
	for i, it in ipairs(items) do
		if not (skip and skip[i]) then
			local fx, fy = CityLayout.footprint(it.id, it.rot)
			for dx = 0, fx - 1 do for dy = 0, fy - 1 do occ[(it.x + dx) .. "," .. (it.y + dy)] = i end end
		end
	end
	return occ
end
local function fits(occ, id, x, y, rot, bx, by, extra, banned)
	local fx, fy = CityLayout.footprint(id, rot)
	if x < 0 or y < -extra or x + fx > bx or y + fy > by then return false end
	for dx = 0, fx - 1 do
		for dy = 0, fy - 1 do
			local k = (x + dx) .. "," .. (y + dy)
			if occ[k] or (banned and banned[k]) then return false end
		end
	end
	return true
end
local function mark(occ, id, x, y, rot, v)
	local fx, fy = CityLayout.footprint(id, rot)
	for dx = 0, fx - 1 do for dy = 0, fy - 1 do occ[(x + dx) .. "," .. (y + dy)] = v end end
end
-- keep big holes intact: count free 2x2 / 2x1 windows left, then prefer spots hugging walls and other minis
local function spotScore(occ, bx, by, extra)
	local quads, pairs_ = 0, 0
	for x = 0, bx - 1 do
		for y = -extra, by - 1 do
			local f = function(a, b) return a < bx and b < by and not occ[a .. "," .. b] end
			if f(x, y) then
				if f(x + 1, y) and f(x, y + 1) and f(x + 1, y + 1) then quads = quads + 1 end
				if f(x + 1, y) then pairs_ = pairs_ + 1 end
				if f(x, y + 1) then pairs_ = pairs_ + 1 end
			end
		end
	end
	return quads * 100 + pairs_
end
local function contact(occ, id, x, y, rot, bx, by, extra)
	local fx, fy = CityLayout.footprint(id, rot)
	local n = 0
	local function solid(a, b) return a < 0 or a >= bx or b < -extra or b >= by or occ[a .. "," .. b] ~= nil end
	for dx = 0, fx - 1 do
		if solid(x + dx, y - 1) then n = n + 1 end
		if solid(x + dx, y + fy) then n = n + 1 end
	end
	for dy = 0, fy - 1 do
		if solid(x - 1, y + dy) then n = n + 1 end
		if solid(x + fx, y + dy) then n = n + 1 end
	end
	return n
end
local function bestSpot(occ, id, bx, by, extra, banned)
	local best
	for rot = 0, 1 do
		local fx, fy = CityLayout.footprint(id, rot)
		if rot == 1 and fx == fy then break end
		for x = 0, bx - fx do
			for y = -extra, by - fy do
				if fits(occ, id, x, y, rot, bx, by, extra, banned) then
					mark(occ, id, x, y, rot, -1)
					local s = spotScore(occ, bx, by, extra) * 10 + contact(occ, id, x, y, rot, bx, by, extra)
					mark(occ, id, x, y, rot, nil)
					if not best or s > best.s then best = {x = x, y = y, rot = rot, s = s} end
				end
			end
		end
	end
	return best
end
local function waitBoard(pred, t)
	local t0 = os.clock()
	while alive() and os.clock() - t0 < (t or 2) do
		local items = readBoard()
		if items and pred(items) then return true end
		task.wait(0.1)
	end
	return false
end
local function itemAt(items, id) for _, it in ipairs(items) do if it.id == id then return it end end end
local function placeMini(id, s)
	pcall(function() R("CityEdit"):FireServer("place", id, s.x, s.y, s.rot) end)
	if waitBoard(function(items) return itemAt(items, id) ~= nil end, 2) then
		st.placed = st.placed + 1
		st.placeLast = ("วาง %s ที่ (%d,%d)"):format(CityLayout.getEntry(id) and CityLayout.getEntry(id).name or id, s.x, s.y)
		return true
	end
	st.placeLast = "วาง " .. id .. " ไม่ผ่าน (" .. (lastNotify ~= "" and lastNotify or "ไม่มีคำตอบ") .. ")"
	return false
end
local function moveMini(it, s)
	pcall(function() R("CityEdit"):FireServer("move", it.x, it.y, s.x, s.y, s.rot) end)
	local ok = waitBoard(function(items) local n = itemAt(items, it.id) return n and n.x == s.x and n.y == s.y end, 2)
	if ok then st.moved = st.moved + 1 end
	return ok
end
-- free a spot for `id` by moving the fewest small minis out of one window into holes elsewhere
local function planRepack(items, id, bx, by, extra)
	local occ = occupancy(items)
	local best
	for rot = 0, 1 do
		local fx, fy = CityLayout.footprint(id, rot)
		if rot == 1 and fx == fy then break end
		for x = 0, bx - fx do
			for y = -extra, by - fy do
				local window, hit, okW = {}, {}, true
				for dx = 0, fx - 1 do
					for dy = 0, fy - 1 do
						local k = (x + dx) .. "," .. (y + dy)
						window[k] = true
						if occ[k] then hit[occ[k]] = true end
					end
				end
				local movers = {}
				for i in pairs(hit) do movers[#movers + 1] = i end
				if #movers > 0 and (not best or #movers < #best.moves) then
					table.sort(movers, function(a, b)
						local ax, ay = CityLayout.footprint(items[a].id, 0)
						local bx2, by2 = CityLayout.footprint(items[b].id, 0)
						return ax * ay > bx2 * by2
					end)
					local skip = {}
					for _, i in ipairs(movers) do skip[i] = true end
					local occ2 = occupancy(items, skip)
					-- holes only (not cells the movers leave), so the moves can run one after another
					for k in pairs(occ) do if skip[occ[k]] then occ2[k] = "old" end end
					local moves = {}
					for _, i in ipairs(movers) do
						local s = bestSpot(occ2, items[i].id, bx, by, extra, window)
						if not s then okW = false break end
						mark(occ2, items[i].id, s.x, s.y, s.rot, i)
						moves[#moves + 1] = {item = items[i], to = s}
					end
					if okW then best = {x = x, y = y, rot = rot, moves = moves} end
				end
			end
		end
	end
	return best
end
local function autoPlaceStep()
	if not (e.autoPlace and okL and CityLayout and R("CityEdit")) then return end
	local items = readBoard()
	if not items then return end
	local bx, by, extra = boardRange()
	local done, sold = idSet("BuildingsDone"), idSet("MinisSold")
	local onBoard = {}
	for _, it in ipairs(items) do onBoard[it.id] = true end
	local avail = {}
	for _, en in ipairs(CityLayout.entries()) do
		if done[en.id] and not sold[en.id] and not onBoard[en.id] then avail[#avail + 1] = en end
	end
	local cells = bx * (by + extra)
	local usedCells = 0
	for _ in pairs(occupancy(items)) do usedCells = usedCells + 1 end
	st.board = ("%d ชิ้น · ใช้ %d/%d ช่อง · รอวาง %d"):format(#items, usedCells, cells, #avail)
	if #avail == 0 or #items >= ((Config.City and Config.City.maxItems) or 80) then return end
	-- priciest first (Config.getMiniValue = what an agent / sale is based on), later building breaks ties
	local worth = {}
	for _, en in ipairs(avail) do
		local ok, v = pcall(Config.getMiniValue, en.id)
		worth[en.id] = ok and tonumber(v) or en.index
	end
	table.sort(avail, function(a, b)
		if worth[a.id] ~= worth[b.id] then return worth[a.id] > worth[b.id] end
		return a.index > b.index
	end)
	local occ = occupancy(items)
	for _, en in ipairs(avail) do
		local s = bestSpot(occ, en.id, bx, by, extra)
		if s then
			if placeMini(en.id, s) then return true end
			return false
		end
	end
	if not e.autoPlaceRepack then
		st.placeLast = "ที่ว่างไม่พอ (เปิด 'ย้ายตึกเล็กเปิดที่' ช่วยได้)"
		return false
	end
	for _, en in ipairs(avail) do
		local plan = planRepack(items, en.id, bx, by, extra)
		if plan and #plan.moves <= 4 then
			st.placeLast = ("ย้าย %d ชิ้นเปิดที่ให้ %s"):format(#plan.moves, en.name or en.id)
			for _, m in ipairs(plan.moves) do
				if not moveMini(m.item, m.to) then st.placeLast = "ย้าย " .. m.item.id .. " ไม่ผ่าน" return false end
				task.wait(0.2)
			end
			return placeMini(en.id, plan)
		end
	end
	st.placeLast = "กระดานเต็ม จัดใหม่ก็ไม่พอ (ขยายตลาดเพิ่มแถวได้)"
	return false
end
task.spawn(function()
	while alive() do
		local ok, res = pcall(autoPlaceStep)
		if not ok then st.err = "AutoPlace: " .. tostring(res) end
		task.wait(res == true and 0.5 or 8)
	end
end)

-- ------------------------------------------------------------------ brick farm
local function inPad(z, pos)
	local ok, r = pcall(Config.inPickupZone, z, pos, 0)
	if ok then return r end
	return flat(z.Position, pos) <= math.min(z.Size.X, z.Size.Z) / 2
end

-- the server's travel clock starts when we land on the pickup pad (measured: drop OK at 3.30 s after landing,
-- refused at 3.15 s, for 121.7 studs at WalkSpeed 19.2 -> d / (ws * 1.6) - 1 = 2.96 + ~0.25 s latency).
-- Grabbing happens inside that window, so it costs nothing. pad self-tunes: +0.15 s per refusal, -0.03 s per
-- 4 clean drops in a row (floor 0.2 s).
local arriveAt, pad, cleanRun = 0, tonumber(getgenv().__HAB_PAD) or 0.3, 0
-- the server times the trip with the distance between where we really grabbed and where we really dropped, not
-- the zone centres (verified: same 2.75 s wait refused centre->centre, accepted edge->edge). Grabbing from outside
-- the pad only works now and then, so both spots sit 0.8 studs inside the edge: pad point nearest the deposit,
-- deposit point nearest that (121.7 -> ~109 studs here).
local function boxPoint(part, toward, grow)
	local lp = part.CFrame:PointToObjectSpace(toward)
	local hx, hz = part.Size.X / 2 + grow, part.Size.Z / 2 + grow
	local wp = part.CFrame:PointToWorldSpace(Vector3.new(math.clamp(lp.X, -hx, hx), 0, math.clamp(lp.Z, -hz, hz)))
	return Vector3.new(wp.X, part.Position.Y, wp.Z)
end
local function tripSpots(pz, dz)
	local a = boxPoint(pz, dz.Position, -0.8)
	return a, boxPoint(dz, a, -0.8)
end
local function grabFull(pz)
	local G = R("GrabBricks")
	if not G then st.err = "ไม่เจอรีโมต GrabBricks" return false end
	local hrp = charParts()
	if not hrp then return false end
	local dz = depositZone()
	local spot = dz and (tripSpots(pz, dz)) or pz.Position
	if flat(hrp.Position, spot) > 1.5 and not (dz == nil and inPad(pz, hrp.Position)) then goTo(spot) arriveAt = os.clock() end
	local cap = capacity()
	local t0, before = os.clock(), carrying()
	pcall(function() G:FireServer("hold") end)
	while alive() and e.farm and carrying() < cap and os.clock() - t0 < 6 do
		G:FireServer("tap")
		task.wait(TAP_GAP + 0.01)
	end
	pcall(function() G:FireServer("release") end)
	if carrying() <= before and carrying() == 0 then st.err = "กดหยิบแล้วไม่ได้อิฐ (อยู่นอกแท่น?)" return false end
	return carrying() > 0
end

local function dropAll(pz, dz)
	local hrp, hum = charParts()
	if not hrp then return false end
	local carried = carrying()
	if e.move ~= "tween" then
		local a, b = tripSpots(pz, dz)
		local need = flat(a, b) / (hum.WalkSpeed * SPEED_SLACK) - TRAVEL_MARGIN + pad + (tonumber(e.safety) or 0)
		local left = need - (os.clock() - arriveAt)
		if left > 0 then
			-- the server only times pad -> drop, so the wait is spent at the hire podium (reroll / buy)
			local tEnd = os.clock() + left
			while alive() and os.clock() < tEnd do
				pcall(podiumStep)
				st.act = ("ถืออิฐ %d · รอเวลาเดินทาง %.1f วิ"):format(carried, math.max(0, tEnd - os.clock()))
				task.wait(math.min(0.1, math.max(0, tEnd - os.clock())))
			end
		end
	end
	local refused = false
	st.act = ("ส่งอิฐ %d ก้อน"):format(carried)
	local _, dropAt = tripSpots(pz, dz)
	goTo(e.move == "tween" and dz.Position or dropAt)
	for attempt = 1, 3 do
		local t0 = os.clock()
		while alive() and carrying() > 0 and os.clock() - t0 < 1.2 do task.wait(0.05) end
		if carrying() == 0 then break end
		refused = true
		-- refused on entry (too early) -> step out, wait, step back in
		local back = dz.Position + (pz.Position - dz.Position).Unit * (math.max(dz.Size.X, dz.Size.Z) + 6)
		goTo(back) task.wait(1 + attempt * 0.5) goTo(dz.Position)
	end
	if refused then pad = math.min(pad + 0.15, 2) cleanRun = 0
	else
		cleanRun = cleanRun + 1
		if cleanRun >= 4 then pad = math.max(0.2, pad - 0.05) cleanRun = 0 end
	end
	st.pad = pad
	getgenv().__HAB_PAD = pad
	local done = carried - carrying()
	if done > 0 then
		st.trips = st.trips + 1
		st.tripT = os.clock() - (st.tripStart or os.clock())
		st.tripStart = os.clock()
		st.bricks = st.bricks + done
		st.lastTrip = ("+%d · %s"):format(done, os.date("%H:%M:%S"))
		return true
	end
	st.err = "เซิร์ฟไม่รับอิฐ (ลองเพิ่มเวลาเผื่อ)"
	return false
end

local function farmOnce()
	local pz, dz = pickupZone(), depositZone()
	if not (pz and dz) then st.err = "หาแท่นหยิบ/ส่งอิฐไม่เจอ" task.wait(2) return end
	leaveMachine()
	if carrying() < capacity() then
		st.act = "หยิบอิฐ"
		if not grabFull(pz) then task.wait(1) return end
	end
	dropAll(pz, dz)
end

-- ------------------------------------------------------------------ training
local function stations(kind)
	local out = {}
	local map = workspace:FindFirstChild("Map")
	if not map then return out end
	local pat = kind == "Speed" and "^Treadmill%d+$" or "^Bench%d+$"
	for _, d in ipairs(map:GetDescendants()) do
		if d:IsA("Model") and d.Name:match(pat) then
			local sp = d:FindFirstChild("StandPoint")
			local pr = sp and sp:FindFirstChild("TrainPrompt")
			if pr and pr:IsA("ProximityPrompt") then out[#out + 1] = {m = d, sp = sp, pr = pr} end
		end
	end
	local p = myPlot()
	local home = p and (p:FindFirstChild("PlayerSpawn") or p:FindFirstChild("DepositZone"))
	if home then table.sort(out, function(a, b) return flat(a.sp.Position, home.Position) < flat(b.sp.Position, home.Position) end) end
	return out
end

-- Strength tops out at Config.Strength[#] (carry 150), Speed at Config.Speed[#]; points past the last level do nothing
local function statMaxed(kind)
	local tbl = Config[kind]
	return type(tbl) == "table" and #tbl > 0 and num(kind .. "Level") >= #tbl
end
local function trainKindNow()
	if e.trainKind == "Alternate" then
		local sM, pM = statMaxed("Strength"), statMaxed("Speed")
		if sM and not pM then return "Speed" end
		if pM and not sM then return "Strength" end
		return (math.floor(os.time() / 120) % 2 == 0) and "Strength" or "Speed"
	end
	return e.trainKind
end

local function trainTick()
	local kind = trainKindNow()
	local cur = A("TrainingStation", "")
	local want = kind == "Speed" and "^Treadmill" or "^Bench"
	if cur ~= "" and not cur:match(want) then
		pcall(function() R("TrainLeave"):FireServer() end)
		task.wait(1.1)
		cur = ""
	end
	if cur == "" then
		for _, s in ipairs(stations(kind)) do
			local occ = tonumber(s.m:GetAttribute("OccupantUserId")) or 0
			if occ == 0 or occ == plr.UserId then
				st.act = ("ไปเครื่อง %s"):format(s.m.Name)
				goTo(s.sp.Position)
				task.wait(1.2)
				for _ = 1, 3 do
					pcall(fireproximityprompt, s.pr)
					local t0 = os.clock()
					while alive() and os.clock() - t0 < 1.5 and A("TrainingStation", "") == "" do task.wait(0.1) end
					if A("TrainingStation", "") ~= "" then break end
					goTo(s.sp.Position)
					task.wait(1)
				end
				if A("TrainingStation", "") ~= "" then break end
			end
		end
		if A("TrainingStation", "") == "" then st.err = "ขึ้นเครื่องเทรนไม่ได้ (เต็ม/ไกลไป)" task.wait(2) return end
	end
	local key = kind == "Speed" and "SpeedPoints" or "StrengthPoints"
	local before = num(key)
	st.act = ("เทรน %s ที่ %s"):format(kind == "Speed" and "Speed" or "Strength", A("TrainingStation", "?"))
	local T = R("TrainTap")
	local t0 = os.clock()
	while alive() and e.train and os.clock() - t0 < 3 and A("TrainingStation", "") ~= "" do
		if T then T:FireServer() end
		task.wait(TRAIN_GAP + 0.01)
	end
	st.trainGain = st.trainGain + math.max(0, num(key) - before)
end

-- ------------------------------------------------------------------ main work loop
-- both on -> alternate in blocks of cycleMin minutes: train first (stronger = more bricks per trip)
local blockStart, blockTrain = os.clock(), true
task.spawn(function()
	while alive() do
		local ok, err = pcall(function()
			if not charParts() or os.clock() < userHold or plr:GetAttribute("DataLoaded") ~= true then
				if os.clock() < userHold then st.act = "ผู้เล่นกำลังเดินเอง · พัก 3 วิ" end
				task.wait(0.5) return
			end
			local doTrain
			local trainUseless = e.train and (e.trainKind == "Alternate" and statMaxed("Strength") and statMaxed("Speed")
				or e.trainKind ~= "Alternate" and statMaxed(e.trainKind))
			if trainUseless then
				doTrain = false
				st.cyc = (e.trainKind == "Alternate" and "Strength + Speed" or e.trainKind) .. " เต็มแล้ว ไม่เทรน" .. (e.farm and " ส่งอิฐอย่างเดียว" or "")
			elseif e.farm and e.train then
				if os.clock() - blockStart >= math.max(1, tonumber(e.cycleMin) or 5) * 60 then
					blockStart = os.clock(); blockTrain = not blockTrain
				end
				doTrain = blockTrain
				st.cyc = ("%s อีก %d วิ"):format(blockTrain and "เทรน" or "ส่งอิฐ",
					math.max(0, math.floor((tonumber(e.cycleMin) or 5) * 60 - (os.clock() - blockStart))))
			else
				doTrain = e.train
				st.cyc = "-"
			end
			local gift, agent, sleepy = nextGift(), myAgent(), sleepyPrompts()
			trainingNow = doTrain and not coinsPending() and gift == nil and agent == nil and #sleepy == 0
			if coinsPending() then doCoins()
			elseif #sleepy > 0 then doWake(sleepy)
			elseif gift then doGift(gift)
			elseif agent then doEstate(agent)
			elseif doTrain and buyReady() then
				trainingNow = false
				st.act = "ลุกไปซื้อช่าง"
				podiumStep()
			elseif doTrain then trainTick()
			elseif e.farm then
				if e.move == "tween" then pcall(podiumStep) end
				farmOnce()
			elseif (e.reroll or e.hire) then
				st.act = "สุ่ม / จ้างช่าง"
				if not podiumStep() then task.wait(0.1) end
			else
				if st.act ~= "-" and A("TrainingStation", "") ~= "" then pcall(function() R("TrainLeave"):FireServer() end) end
				st.act = "-"
				task.wait(0.5)
			end
		end)
		if not ok then st.err = tostring(err) task.wait(1) end
	end
end)

-- ------------------------------------------------------------------ free claims / next building / hire
local function claimTruck()
	local got = tostring(A("TruckGot", ""))
	local steps = Config.PlaytimeTruck and Config.PlaytimeTruck.steps
	if not steps or got == "" then return end
	local played = num("TruckPlayed") + math.max(0, now() - num("TruckAt"))
	for i, s in ipairs(steps) do
		if got:sub(i, i) == "0" then
			if played >= (tonumber(s.minutes) or math.huge) * 60 then
				pcall(function() R("PlaytimeTruck"):FireServer("claim", i) end)
				st.truck = st.truck + 1
				task.wait(1)
			end
			return
		end
	end
end

local function claimContracts()
	local c = json("Contracts")
	if not c or type(c.list) ~= "table" then return end
	for i, q in ipairs(c.list) do
		if not q.c and (tonumber(q.p) or 0) >= (tonumber(q.n) or math.huge) then
			pcall(function() R("Contracts"):FireServer("claim", i, c.id) end)
			st.contracts = st.contracts + 1
			task.wait(0.8)
		end
	end
end

local lastTeam = ""
task.spawn(function()
	local lastClaim, lastNext = 0, 0
	while alive() do
		pcall(function()
			if e.nextBuilding and os.clock() - lastNext > 5 then
				local p = myPlot()
				if p and p:GetAttribute("AwaitingNext") == true and p:GetAttribute("Completing") ~= true then
					lastNext = os.clock()
					R("StartNextBuilding"):FireServer()
					st.next = st.next + 1
				end
			end
			if e.bestTeam then
				local b = tostring(A("Builders", ""))
				if b ~= lastTeam then
					lastTeam = b
					task.wait(2)
					R("AutoBestTeam"):FireServer()
					st.best = st.best + 1
				end
			end
			if os.clock() - lastClaim > 20 then
				lastClaim = os.clock()
				if e.daily and A("DailyEnabled", true) ~= false and num("DailyNextAt") > 0 and now() >= num("DailyNextAt") then
					R("ClaimDaily"):FireServer()
					st.daily = st.daily + 1
				end
				if e.truck then claimTruck() end
				if e.contracts then claimContracts() end
			end
		end)
		task.wait(1)
	end
end)

-- ------------------------------------------------------------------ anti-AFK
local idleConn = plr.Idled:Connect(function()
	if e.antiAfk and alive() then
		pcall(function() VirtualUser:CaptureController() VirtualUser:ClickButton2(Vector2.new()) end)
		st.afk = os.date("%H:%M:%S")
	end
end)
task.spawn(function()
	while alive() do task.wait(1) end
	for _, c in ipairs({idleConn, inputConn, chestConn, giftConn}) do if c then pcall(function() c:Disconnect() end) end end
	pcall(function() if A("TrainingStation", "") ~= "" then R("TrainLeave"):FireServer() end end)
end)

-- ------------------------------------------------------------------ UI
restoreCaps()
local okL, Lib = pcall(function()
	local src = getgenv().__TS_MACLIB or game:HttpGet("https://github.com/biggaboy212/Maclib/releases/latest/download/maclib.txt")
	return loadstring(src)()
end)
if not okL or not Lib then warn("[HireABuilder] MacLib failed: " .. tostring(Lib)) return end
if not alive() then return end
restoreCaps()
local Win = Lib:Window({Title = "Hire a Builder", Subtitle = "Instant Bricks + Train + Claims", DragStyle = 1, ShowUserInfo = true, AcrylicBlur = false})
getgenv().__HABW = Win
local TG = Win:TabGroup()
local Main = TG:Tab({Name = "Main", Image = "rbxassetid://10723346959"})
local Extra = TG:Tab({Name = "Claim / Hire", Image = "rbxassetid://10723346959"})
local Settings = TG:Tab({Name = "Settings", Image = "rbxassetid://10734950309"})
local function toggle(sec, name, key, flag)
	restoreCaps()
	sec:Toggle({Name = name, Default = e[key], Callback = function(v) e[key] = v; sv() end}, flag)
end
local function slider(sec, name, key, flag, mn, mx, suffix, prec)
	restoreCaps()
	sec:Slider({Name = name, Minimum = mn, Maximum = mx, Default = tonumber(e[key]) or mn, Precision = prec or 0,
		DisplayMethod = "Round", Suffix = suffix or "", Callback = function(v)
			e[key] = prec and prec > 0 and v or math.floor(v + 0.5); sv()
		end}, flag)
end
local function dropdown(sec, name, key, flag, opts)
	local labels, byLabel, def = {}, {}, 1
	for i, o in ipairs(opts) do labels[i] = o[1]; byLabel[o[1]] = o[2]; if o[2] == e[key] then def = i end end
	restoreCaps()
	sec:Dropdown({Name = name, Multi = false, Required = true, Options = labels, Default = def, Callback = function(v)
		if type(v) == "table" then v = v[1] or next(v) end
		if byLabel[v] ~= nil then e[key] = byLabel[v]; sv() end
	end}, flag)
end

local ML = Main:Section({Side = "Left"})
ML:Header({Text = "ส่งอิฐ"})
toggle(ML, "Auto Bricks (วาร์ปหยิบ → วาร์ปส่ง)", "farm", "HABFarm")
dropdown(ML, "วิธีไป", "move", "HABMove", {{"Teleport (วาร์ป + รอเวลาให้เซิร์ฟรับ)", "teleport"}, {"Tween (ลอยไป ความเร็วไม่เกินที่เซิร์ฟยอม)", "tween"}})
slider(ML, "เวลาเผื่อก่อนส่ง (วินาที)", "safety", "HABSafety", 0, 2, " วิ", 1)
ML:Label({Text = "เซิร์ฟจับเวลาเดินทางจากแท่นหยิบไปแท่นส่ง\nวาร์ปถึงเร็วเกิน = เซิร์ฟไม่รับอิฐ\nสคริปต์เลยหยิบเต็ม → รอเท่าเวลาขั้นต่ำ → วาร์ปไปส่ง\nส่งจากระยะไกลโดยไม่ไปถึงแท่น เซิร์ฟไม่รับ (ลองแล้ว)\nเวลาหยิบนับรวมในเวลารอแล้ว + ปรับเวลาเผื่อเองอัตโนมัติ\nอยากไวขึ้นอีก = เทรน Speed (เดินไว = รอสั้นลง)\nกด WASD = บอทหยุดให้ 3 วินาที"})
ML:Header({Text = "ฟิตเนส"})
toggle(ML, "Auto Train (วาร์ปขึ้นเครื่อง + กดรัว)", "train", "HABTrain")
dropdown(ML, "เทรนอะไร", "trainKind", "HABTrainKind", {{"Strength (แบกได้มากขึ้น)", "Strength"}, {"Speed (เดินไว = รอส่งสั้นลง)", "Speed"}, {"สลับทุก 2 นาที", "Alternate"}})
slider(ML, "เปิดทั้งคู่: สลับเทรน/ส่งอิฐ ทุก", "cycleMin", "HABCycle", 1, 30, " นาที")

local MR = Main:Section({Side = "Right"})
MR:Header({Text = "สถานะ"})
local stLbl = MR:Label({Text = "-"})

local XL = Extra:Section({Side = "Left"})
XL:Header({Text = "ของฟรี"})
toggle(XL, "Auto Claim Daily", "daily", "HABDaily")
toggle(XL, "Auto Claim Playtime Rewards (รถของขวัญ)", "truck", "HABTruck")
toggle(XL, "Auto Claim Contracts (ภารกิจ)", "contracts", "HABContracts")
toggle(XL, "Auto Collect เหรียญตอนตึกเสร็จ (วาร์ปเก็บทันที)", "coins", "HABCoins")
toggle(XL, "Auto กล่องของขวัญตามแมพ (วาร์ปเก็บทีละกล่อง)", "gifts", "HABGifts")
XL:Header({Text = "ตึก / ทีม"})
toggle(XL, "Auto Start Next Building (สร้างเสร็จเริ่มตึกใหม่)", "nextBuilding", "HABNext")
toggle(XL, "Auto ปลุกช่างที่หลับ (วาร์ปไปปลุกทันที)", "wake", "HABWake")
toggle(XL, "Auto Best Team (ได้ช่างใหม่ → จัดทีมดีสุด)", "bestTeam", "HABBest")
XL:Header({Text = "นายหน้าขอซื้อตึก (ขายตึกจริง)"})
toggle(XL, "Auto ขายตึกให้นายหน้า (วาร์ปไปคุย)", "estate", "HABEstate")
slider(XL, "ขายเมื่อได้ราคาอย่างน้อย x", "estateMin", "HABEstateMin", 0.5, 2.5, " x", 1)
toggle(XL, "ต่ำกว่า x ที่ตั้ง = กด KEEP ไล่ไป (คนใหม่มาเร็วขึ้น)", "estateDecline", "HABEstateDecline")
XL:Header({Text = "ตลาด (My Market)"})
toggle(XL, "Auto Place มินิลงตลาด (แพงก่อน)", "autoPlace", "HABAutoPlace")
toggle(XL, "ที่ไม่พอ = ย้ายตึกเล็กรวมช่องว่าง (สูงสุด 4 ชิ้น/ครั้ง)", "autoPlaceRepack", "HABAutoPlaceRepack")
XL:Label({Text = "วางทุกตึกที่ปลดล็อกแล้วยังไม่อยู่บนกระดาน (ไม่ต้องเปิดหน้าตลาด)\nวางตัวราคาสูงก่อน ตัวที่ไม่มีที่ค่อยวางทีหลัง\nเลือกจุดที่เหลือช่อง 2x2 ว่างไว้มากสุด ชิดขอบ/ชิดตึกอื่น\nการย้ายไม่รีเซ็ตมูลค่าตึก (ลองแล้ว)"})
XL:Label({Text = "เกมสุ่มตัวคูณ x0.5 - x2.5 ครั้งเดียวต่อนายหน้า 1 คน\nราคาที่ได้ = มูลค่าตึก × x (มูลค่าขึ้นเรื่อยๆ ตามเวลา)\nไม่เปิด KEEP = ต่ำกว่า x ปล่อยให้คุณตัดสินใจเอง"})
local XR = Extra:Section({Side = "Right"})
XR:Header({Text = "จ้างช่าง (ใช้เงิน)"})
toggle(XR, "Auto Reroll (สุ่มใหม่ฟรี จนกว่าจะได้ระดับที่ตั้ง)", "reroll", "HABReroll")
toggle(XR, "ใช้ Auto Roll ของเกม (ถ้ามี Game Pass)", "gameRoll", "HABGameRoll")
toggle(XR, "Auto Hire (ซื้อช่างบนแท่นเมื่อถึงระดับที่ตั้ง)", "hire", "HABHire")
local rOpts = {}
for i, id in ipairs(RARITIES) do if i >= 3 then rOpts[#rOpts + 1] = {id .. " ขึ้นไป", id} end end
dropdown(XR, "ระดับขั้นต่ำ", "hireMin", "HABHireMin", rOpts)
slider(XR, "เก็บเงินไว้อย่างน้อย (K)", "hireKeep", "HABHireKeep", 0, 100000, " K")
XR:Label({Text = "มี Game Pass Auto Roll + เปิดสวิตช์ด้านบน = ใช้ Auto Roll ของเกม\n  สุ่มทุก ~3.2 วิ ไม่ต้องวาร์ป เทรน/ส่งอิฐได้ต่อ\n  ปุ่ม STOP AT ในเกมจะถูกตั้งตามระดับขั้นต่ำด้านบน\n  เกมหยุดเมื่อเจอ → Freeze ให้ → เปิดสุ่มต่อเอง\nไม่มี Pass = Reroll ฟรีเอง ครั้งละ ~3.9 วิ\nเจอระดับที่ตั้ง:\n  · เงินพอ + เปิด Auto Hire = ซื้อเลย\n  · เงินไม่พอ = Freeze ตัวนั้นไว้ แล้วสุ่มช่องอื่นต่อ\n    เงินพอเมื่อไหร่ค่อยซื้อ\n  · Freeze เต็ม (เกมให้ 1 ช่อง) แล้วเจออีกตัว = หยุดสุ่ม\n    รอเงินซื้อก่อน ไม่ทิ้งตัวไหน (ตัวดีกว่าได้ช่อง Freeze)\nเปิด Auto Bricks ด้วย = สุ่มตอนรอเวลาส่งอิฐ ไม่เสียรอบ\nช่วง Auto Train ไม่สุ่ม (เซิร์ฟล็อกตัวไว้ที่เครื่อง)\n  แต่เงินพอซื้อเมื่อไหร่ จะลุกไปซื้อแล้วกลับมาเทรน\nAuto Hire ใช้เงินจริง"})

local S = Settings:Section({Side = "Left"})
S:Header({Text = "ทั่วไป"})
pcall(function() S:Keybind({Name = "ซ่อน / โชว์หน้าต่าง", Default = Enum.KeyCode.RightShift, onBinded = function(k) pcall(function() Win:SetKeybind(k) end) end}, "HABKey") end)
toggle(S, "Anti-AFK", "antiAfk", "HABAfk")
S:Label({Text = "ตั้งค่าเซฟที่: " .. SF})
pcall(function() Win:SetKeybind(Enum.KeyCode.RightShift) end)
pcall(function() Main:Select() end)

task.spawn(function()
	while alive() do
		pcall(function()
			restoreCaps()
			local p = myPlot()
			local bIdx = p and p:GetAttribute("BuildingIndex")
			local hrp, hum = charParts()
			local pz, dz = pickupZone(), depositZone()
			local need = (pz and dz and hum) and math.max(0, flat(pz.Position, dz.Position) / (hum.WalkSpeed * SPEED_SLACK) - TRAVEL_MARGIN) or 0
			stLbl:UpdateName(("กำลังทำ: %s\nรอบ: %s\n\nเงิน $%s · อิฐที่ถือ %d/%d\nตึก #%s · ส่งแล้ว %s%s\nเวลาขั้นต่ำต่อเที่ยว %.1f วิ · รอบจริง %s · เผื่ออัตโนมัติ %.2f วิ\n\nส่งอิฐ %d เที่ยว · %d ก้อน · ล่าสุด %s\nเทรนได้ +%s · Strength %s · Speed %s\nเริ่มตึกใหม่ %d · จัดทีม %d\nDaily %d · Playtime %d · Contracts %d\nแท่นจ้าง: %s\nสุ่ม %d · จ้าง %d · ล่าสุด %s\nเหรียญตึกเสร็จ %d (+$%s) · ของขวัญ %d (+$%s) · พบแล้ว %d/%s\nนายหน้า: ขาย %d (+$%s) · ไม่ขาย %d · ล่าสุด %s\nตลาด: %s · วาง %d · ย้าย %d · %s\nปลุกช่าง %d ตัว · หลับอยู่ %s\nAnti-AFK ล่าสุด %s%s"):format(
				st.act, st.cyc, short(num("Cash")), carrying(), capacity(),
				tostring(bIdx or "?"), p and short(p:GetAttribute("Delivered")) or "?",
				p and p:GetAttribute("AwaitingNext") == true and " (เสร็จแล้ว รอเริ่มตึกใหม่)" or "",
				need, st.tripT and ("%.1f วิ"):format(st.tripT) or "-", st.pad or 0.3, st.trips, st.bricks, st.lastTrip, short(st.trainGain), short(num("StrengthPoints")), short(num("SpeedPoints")),
				st.next, st.best, st.daily, st.truck, st.contracts, st.offers, st.rerolls, st.hires, st.lastHire,
				st.coins, short(st.coinCash), st.gifts, short(st.giftCash),
				#(tostring(A("GiftsFound", "")):split(",")) - (A("GiftsFound", "") == "" and 1 or 0), tostring(A("GiftsTotal", "?")),
				st.estateSold, short(st.estateCash), st.estateKept, st.estateLast,
				st.board, st.placed, st.moved, st.placeLast,
				st.woken, (p and tostring(p:GetAttribute("SleepingSlots") or "") ~= "" and tostring(#tostring(p:GetAttribute("SleepingSlots")):split(",")) or "0"), st.afk,
				st.err ~= "-" and ("\nผิดพลาด: " .. st.err) or ""))
		end)
		task.wait(1)
	end
end)
