-- Chop a Tree and Grow an Egg (place 86473586185495, universe 10774649708)
-- Read from the game's own client code (2026-12-18):
--   Chop:      EggGame.Remotes.TreeChop:FireServer(treeModel) once per Trees.HitCooldown (0.35 s), axe equipped,
--              within Trees.Reach (12) of the trunk. Trees = CollectionService "FruitTree", attrs State
--              ("Standing"/"Felled"), Health, MaxHealth, Zone, Fruit. Zones sit in a row along +X
--              (Lobby.TreeZones.ZoneN.Ground), zone N centre x = 189 + 56*(N-2), z 0, 124 wide.
--   Fruit:     a felled tree drops a Model into workspace.GroundFruits (attrs Fruit, Price, XP, DropFrom,
--              DropAt, OnlyFor = only that UserId sees/takes it). ProximityPrompt "Pick up" (0.5 s, 10 studs).
--              Carrying sets attr CarriedFruit; leaving the zones (x < ~91, past the ForestCurtain) turns it
--              into a Tool in the Backpack with Secured=true.
--   Travel:    Remotes.Travel:FireServer("Base"|"Trees") - only works outside the zones; "Trees" lands at x 82.
--   Train:     stand on Plot.Base.Training.TrainingSpot, axe equipped, Tool:Activate() per 0.35 s -> attr Force.
--              TrainUpgrade:FireServer() buys the next Config.Training.Levels entry with Wallet.Cash.
--   Egg:       Plot.Incubators.IncubatorN (OwnerUserId, EggInside) has ProximityPrompt "EggPrompt";
--              with a fruit Tool equipped it reads "Feed <fruit>" and triggering it feeds the egg.
--   Gifts:     Remotes.FreeGift:FireServer("claim"), Remotes.Daily:InvokeServer("claim"),
--              Remotes.EquipBestPets:FireServer().

getgenv().__CTGE = (getgenv().__CTGE or 0) + 1
local G = getgenv().__CTGE
pcall(function() if getgenv().__CTGEW then getgenv().__CTGEW:Unload() end end)
getgenv().__CTGEW = nil
local function alive() return getgenv().__CTGE == G end

local setIdentity = setthreadidentity or set_thread_identity or setidentity or setthreadcontext
local function restoreCaps() pcall(function() if setIdentity then setIdentity(8) end end) end

local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local HS = game:GetService("HttpService")
local CS = game:GetService("CollectionService")
local UIS = game:GetService("UserInputService")
local VirtualUser = game:GetService("VirtualUser")
local plr = Players.LocalPlayer

local EggGame = RS:WaitForChild("EggGame", 30)
local Remotes = EggGame:WaitForChild("Remotes", 30)
local function remote(n) return Remotes:WaitForChild(n, 10) end
local TreeChopR, TravelR, TrainUpR = remote("TreeChop"), remote("Travel"), remote("TrainUpgrade")
local FreeGiftR, DailyR, EquipBestR = remote("FreeGift"), remote("Daily"), remote("EquipBestPets")
local BatSwingR, BatHitR = remote("BatSwing"), remote("BatHit")
local function need(inst) local ok, m = pcall(require, inst) return ok and m or nil end
local Trees = need(EggGame:WaitForChild("Trees", 10))
local GConfig = need(EggGame:WaitForChild("Config", 10))
local SConfig = need(RS:WaitForChild("Shared", 10):WaitForChild("Config", 10))
restoreCaps()

local HIT_GAP = ((Trees and Trees.HitCooldown) or 0.35) + 0.02
local REACH = (Trees and Trees.Reach) or 12
local HOME_X = 80
local GIANT_FRUIT = SConfig and SConfig.GiantEgg and SConfig.GiantEgg.Fruit and SConfig.GiantEgg.Fruit.Name

-- ------------------------------------------------------------------ settings
local DIR = "ChopTreeEgg"
local SF = ("%s/state_%d.json"):format(DIR, plr.UserId)
local DEFAULTS = {chop = false, zone = 0, grabNear = false, feed = false, train = false, trainUp = false,
	gift = false, daily = false, equipBest = false, antiAfk = true, move = "walk", tweenSpeed = 60, walkSpeed = 0, aura = false, auraCarrier = true, auraChase = false}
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

local st = {bonks = 0, lastBonk = "-", act = "-", err = "-", felled = 0, picked = 0, secured = 0, stolen = 0, fed = 0, trains = 0, ups = 0,
	gifts = 0, zone = 0, tree = "-", lastFruit = "-", lastFeed = "-", lastUp = "-"}
getgenv().__CTGEDBG = {e = e, st = st}

local function num(n, d) return tonumber(plr:GetAttribute(n)) or d end
local function short(n)
	n = tonumber(n) or 0
	for _, u in ipairs({{1e33, "Dc"}, {1e30, "No"}, {1e27, "Oc"}, {1e24, "Sp"}, {1e21, "Sx"}, {1e18, "Qi"}, {1e15, "Qa"}, {1e12, "T"}, {1e9, "B"}, {1e6, "M"}, {1e3, "K"}}) do
		if n >= u[1] then return ("%.2f%s"):format(n / u[1], u[2]) end
	end
	return tostring(math.floor(n))
end
local function cash()
	local w = plr:FindFirstChild("Wallet")
	local c = w and w:FindFirstChild("Cash")
	return c and tonumber(c.Value) or 0
end

-- ------------------------------------------------------------------ character + player-busy
local function charParts()
	local ch = plr.Character
	local hum = ch and ch:FindFirstChildOfClass("Humanoid")
	local hrp = ch and ch:FindFirstChild("HumanoidRootPart")
	if hum and hrp and hum.Health > 0 then return ch, hum, hrp end
end
local lastUserMove = -math.huge
local KEYS = {[Enum.KeyCode.W] = true, [Enum.KeyCode.A] = true, [Enum.KeyCode.S] = true, [Enum.KeyCode.D] = true,
	[Enum.KeyCode.Up] = true, [Enum.KeyCode.Down] = true, [Enum.KeyCode.Left] = true, [Enum.KeyCode.Right] = true}
local inputConn = UIS.InputBegan:Connect(function(i, gp)
	if not gp and KEYS[i.KeyCode] then lastUserMove = os.clock() end
end)
local function userBusy()
	if os.clock() - lastUserMove < 3 then return true end
	for k in pairs(KEYS) do if UIS:IsKeyDown(k) then lastUserMove = os.clock() return true end end
	return false
end
local function anyFarm() return e.chop or e.train end

local function myPlot()
	local id = plr:GetAttribute("PlotId")
	local plots = workspace:FindFirstChild("Plots")
	return id and plots and plots:FindFirstChild("Plot" .. tostring(id))
end
local function zoneAt(pos)
	local tz = workspace:FindFirstChild("Lobby") and workspace.Lobby:FindFirstChild("TreeZones")
	if not tz then return nil end
	for _, z in ipairs(tz:GetChildren()) do
		local g = z:FindFirstChild("Ground")
		if g and g:IsA("BasePart") then
			local v = g.CFrame:PointToObjectSpace(pos)
			if math.abs(v.X) <= g.Size.X / 2 and math.abs(v.Z) <= g.Size.Z / 2 then return tonumber(z:GetAttribute("Zone")) end
		end
	end
	return nil
end
local function zoneX(z)
	local tz = workspace:FindFirstChild("Lobby") and workspace.Lobby:FindFirstChild("TreeZones")
	local zm = tz and tz:FindFirstChild("Zone" .. z)
	local g = zm and zm:FindFirstChild("Ground")
	if g then return g.Position.X end
	return z == 1 and 128 or (189 + 56 * (z - 2))
end

-- move with the picked mode (walk / tween / teleport); abort() returning true stops early
local TweenService = game:GetService("TweenService")
local function flatDist(a, b) return Vector3.new(a.X - b.X, 0, a.Z - b.Z).Magnitude end
local function tweenTo(target, close, timeout, abort)
	local _, hum, hrp = charParts()
	if not hrp then return false end
	local goal = Vector3.new(target.X, hrp.Position.Y, target.Z)
	local dist = (goal - hrp.Position).Magnitude
	if flatDist(goal, hrp.Position) <= (close or 4) then return true end
	local look = Vector3.new(goal.X - hrp.Position.X, 0, goal.Z - hrp.Position.Z)
	local cf = look.Magnitude > 0.1 and CFrame.lookAt(goal, goal + look.Unit) or CFrame.new(goal)
	local tw = TweenService:Create(hrp, TweenInfo.new(math.max(dist / (tonumber(e.tweenSpeed) or 60), 0.05), Enum.EasingStyle.Linear), {CFrame = cf})
	tw:Play()
	local t0 = os.clock()
	while alive() and tw.PlaybackState == Enum.PlaybackState.Playing do
		if (abort and abort()) or userBusy() or not charParts() or os.clock() - t0 > (timeout or 30) then tw:Cancel() return false end
		pcall(function() hrp.AssemblyLinearVelocity = Vector3.zero end)
		task.wait(0.05)
	end
	pcall(function() hum:MoveTo(hrp.Position) end)
	local _, _, h2 = charParts()
	return h2 ~= nil and flatDist(goal, h2.Position) <= (close or 4) + 1
end
local function teleportTo(target, close, abort)
	local _, hum, hrp = charParts()
	if not hrp then return false end
	if abort and abort() then return false end
	local goal = Vector3.new(target.X, hrp.Position.Y + 0.5, target.Z)
	local look = Vector3.new(goal.X - hrp.Position.X, 0, goal.Z - hrp.Position.Z)
	hrp.CFrame = look.Magnitude > 0.1 and CFrame.lookAt(goal, goal + look.Unit) or CFrame.new(goal)
	pcall(function() hrp.AssemblyLinearVelocity = Vector3.zero hum:MoveTo(goal) end)
	task.wait(0.15)
	local _, _, h2 = charParts()
	return h2 ~= nil and flatDist(goal, h2.Position) <= (close or 4) + 1
end
local function walkTo(target, close, timeout, abort)
	if e.move == "tween" then return tweenTo(target, close, timeout, abort) end
	if e.move == "teleport" then return teleportTo(target, close, abort) end
	local t0 = os.clock()
	local last, lastT, side = nil, os.clock(), 1
	while alive() and os.clock() - t0 < (timeout or 30) do
		if abort and abort() then return false end
		local _, hum, hrp = charParts()
		if not hum then return false end
		if userBusy() then return false end
		local flat = Vector3.new(target.X - hrp.Position.X, 0, target.Z - hrp.Position.Z)
		if flat.Magnitude <= (close or 4) then return true end
		hum:MoveTo(target)
		if not last or (hrp.Position - last).Magnitude > 2 then
			last, lastT = hrp.Position, os.clock()
		elseif os.clock() - lastT > 1.2 then
			hum.Jump = true
			local dodge = hrp.Position + Vector3.new(0, 0, 10 * side)
			side = -side
			hum:MoveTo(dodge)
			task.wait(0.6)
			last, lastT = hrp.Position, os.clock()
		end
		task.wait(0.15)
	end
	return false
end

local function travel(where)
	local _, hum, hrp = charParts()
	if not hum then return false end
	if zoneAt(hrp.Position) then return false end
	pcall(function() hum:UnequipTools() end)
	task.wait(0.2)
	local before = hrp.Position
	TravelR:FireServer(where)
	local t0 = os.clock()
	while os.clock() - t0 < 3 do
		task.wait(0.2)
		local _, _, h2 = charParts()
		if h2 and (h2.Position - before).Magnitude > 15 then return true end
	end
	return false
end

local function findTool(pred)
	local ch = plr.Character
	for _, c in ipairs(ch and ch:GetChildren() or {}) do if c:IsA("Tool") and pred(c) then return c end end
	for _, c in ipairs(plr.Backpack:GetChildren()) do if c:IsA("Tool") and pred(c) then return c end end
end
local function isBat(t) return CS:HasTag(t, "EggGameBat") or t.Name == "Bat" end
local function isAxe(t) return CS:HasTag(t, "EggGameAxe") or t.Name == "Axe" end
local function isFruit(t)
	local f = t:GetAttribute("Fruit")
	return type(f) == "string" and f ~= GIANT_FRUIT and t:GetAttribute("GiantEggId") == nil
end
local function equip(pred)
	local ch, hum = charParts()
	if not hum then return nil end
	local t = findTool(pred)
	if not t then return nil end
	if t.Parent ~= ch then pcall(function() hum:EquipTool(t) end) task.wait(0.3) end
	return t.Parent == ch and t or nil
end

local function firePrompt(pr)
	if fireproximityprompt then
		pcall(fireproximityprompt, pr)
	else
		pcall(function() pr:InputHoldBegin() task.wait(pr.HoldDuration + 0.1) pr:InputHoldEnd() end)
	end
end

-- ------------------------------------------------------------------ zone choice
local function effForce() return num("Force", 1) * num("AxeBonus", 1) * num("MountBonus", 1) end
local function maxZone() return (Trees and Trees.Zones and #Trees.Zones) or 25 end
local function zoneDef(z) return Trees and Trees.Zones and Trees.Zones[z] end
local function bestZone()
	if e.zone and e.zone > 0 then return e.zone end
	local f, best = effForce(), 1
	for z = 1, maxZone() do
		local ok, need = pcall(Trees.recommendedForce, z)
		if ok and tonumber(need) and f >= need then best = z end
	end
	return best
end

-- ------------------------------------------------------------------ fruit on the ground
local function fruitPrompt(m)
	local pr = m:FindFirstChildWhichIsA("ProximityPrompt", true)
	if pr and pr.Enabled then return pr end
end
local function takeable(m)
	if not m:IsA("Model") or not m.Parent then return false end
	local o = m:GetAttribute("OnlyFor")
	if o ~= nil and o ~= plr.UserId then return false end
	return fruitPrompt(m) ~= nil
end
local function groundFruits() local gf = workspace:FindFirstChild("GroundFruits") return gf and gf:GetChildren() or {} end

local function carrying() return plr:GetAttribute("CarriedFruit") ~= nil end

local function pickUp(m)
	st.act = "เก็บผล " .. tostring(m:GetAttribute("Fruit") or m.Name)
	local ok = walkTo(m:GetPivot().Position, 5, 12, function() return not m.Parent or carrying() end)
	if carrying() then return true end
	if not ok or not m.Parent then return false end
	local pr = fruitPrompt(m)
	if not pr then return false end
	firePrompt(pr)
	local t0 = os.clock()
	while os.clock() - t0 < 2 and not carrying() do task.wait(0.1) end
	if carrying() then
		st.picked += 1
		st.lastFruit = ("%s ($%s)"):format(tostring(plr:GetAttribute("CarriedFruit")), short(m:GetAttribute("Price")))
		return true
	end
	return false
end

local function bestFruitNear(pos, radius)
	local best, bv
	for _, m in ipairs(groundFruits()) do
		if takeable(m) then
			local d = (m:GetPivot().Position - pos).Magnitude
			if d <= radius then
				local v = (tonumber(m:GetAttribute("Price")) or 0) - d * 0.001
				if not bv or v > bv then best, bv = m, v end
			end
		end
	end
	return best
end

local function securedCount()
	local n = 0
	for _, c in ipairs(plr.Backpack:GetChildren()) do if c:IsA("Tool") and isFruit(c) then n += 1 end end
	local ch = plr.Character
	for _, c in ipairs(ch and ch:GetChildren() or {}) do if c:IsA("Tool") and isFruit(c) then n += 1 end end
	return n
end

local function runHome()
	local fruit = plr:GetAttribute("CarriedFruit")
	st.act = "วิ่งเอา " .. tostring(fruit) .. " กลับบ้าน"
	local before = securedCount()
	while alive() and carrying() and e.chop do
		local _, _, hrp = charParts()
		if not hrp then break end
		local goal = Vector3.new(HOME_X, hrp.Position.Y, math.clamp(hrp.Position.Z, -50, 50))
		walkTo(goal, 3, 90, function() return not carrying() end)
		if userBusy() then task.wait(0.5) end
	end
	task.wait(0.4)
	if not carrying() then
		if securedCount() > before then st.secured += 1 return true end
		st.stolen += 1
	end
	return false
end

-- ------------------------------------------------------------------ chopping
local function standingTrees(z)
	local out = {}
	for _, t in ipairs(CS:GetTagged("FruitTree")) do
		if t.Parent and t:GetAttribute("State") == "Standing" and tonumber(t:GetAttribute("Zone")) == z then out[#out + 1] = t end
	end
	return out
end
local function pickTree(z, hrp)
	local best, bv
	for _, t in ipairs(standingTrees(z)) do
		local hp = tonumber(t:GetAttribute("Health")) or math.huge
		local d = (t:GetPivot().Position - hrp.Position).Magnitude
		local v = hp / math.max(effForce(), 1) * HIT_GAP + d / 16
		if not bv or v < bv then best, bv = t, v end
	end
	return best
end

local function goToZone(z)
	local _, _, hrp = charParts()
	if not hrp then return false end
	if zoneAt(hrp.Position) == z then return true end
	if hrp.Position.X < -10 and not zoneAt(hrp.Position) then travel("Trees") end
	st.act = ("เดินไปโซน %d"):format(z)
	local x = zoneX(z)
	local _, _, h2 = charParts()
	if not h2 then return false end
	walkTo(Vector3.new(x, h2.Position.Y, math.clamp(h2.Position.Z, -40, 40)), 20, 120, function()
		local _, _, h3 = charParts()
		return not e.chop or (h3 and zoneAt(h3.Position) == z and #standingTrees(z) > 0)
	end)
	local _, _, h4 = charParts()
	return h4 and zoneAt(h4.Position) == z
end

local function chopTree(tree)
	local tp = tree:GetPivot().Position
	local r = tonumber(tree:GetAttribute("TrunkRadius")) or 2.5
	st.tree = ("%s (โซน %s)"):format(tostring(tree:GetAttribute("Fruit") or tree.Name), tostring(tree:GetAttribute("Zone")))
	st.act = "เดินไปต้น " .. st.tree
	local _, _, hrp = charParts()
	if not hrp then return false end
	local away = Vector3.new(hrp.Position.X - tp.X, 0, hrp.Position.Z - tp.Z)
	away = away.Magnitude > 0.1 and away.Unit or Vector3.new(-1, 0, 0)
	local stand = tp + away * (r + 4)
	if not walkTo(Vector3.new(stand.X, hrp.Position.Y, stand.Z), 2.5, 20, function() return tree:GetAttribute("State") ~= "Standing" end) then
		if tree:GetAttribute("State") ~= "Standing" then return false end
	end
	if not equip(isAxe) then st.err = "ไม่เจอขวาน" return false end
	st.act = "ฟัน " .. st.tree
	local t0 = os.clock()
	while alive() and e.chop and tree.Parent and tree:GetAttribute("State") == "Standing" and not carrying() do
		if userBusy() then return false end
		local _, _, h = charParts()
		if not h then return false end
		local flat = Vector3.new(tp.X - h.Position.X, 0, tp.Z - h.Position.Z).Magnitude - r
		if flat > REACH - 1 then
			walkTo(Vector3.new(stand.X, h.Position.Y, stand.Z), 2.5, 8)
		end
		if not equip(isAxe) then return false end
		TreeChopR:FireServer(tree)
		if os.clock() - t0 > 120 then return false end
		task.wait(HIT_GAP)
	end
	local felled = tree:GetAttribute("State") ~= "Standing"
	if felled and tree:GetAttribute("FelledBy") == plr.UserId then st.felled += 1 end
	return felled
end

-- ------------------------------------------------------------------ feeding
local function incubators()
	local plot = myPlot()
	local f = plot and plot:FindFirstChild("Incubators")
	local out = {}
	for _, i in ipairs(f and f:GetChildren() or {}) do
		if i:GetAttribute("OwnerUserId") == plr.UserId and i:GetAttribute("EggInside") == true then
			local pr = i:FindFirstChild("EggPrompt", true)
			if pr then out[#out + 1] = {inc = i, prompt = pr} end
		end
	end
	return out
end
local function promptPos(pr)
	local p = pr.Parent
	if p:IsA("Attachment") then return p.WorldPosition end
	if p:IsA("BasePart") then return p.Position end
	return p:GetPivot().Position
end
local function feedAll()
	if securedCount() == 0 then return end
	local list = incubators()
	if #list == 0 then st.lastFeed = "ไม่มีไข่ในตู้ฟัก" return end
	local _, _, hrp = charParts()
	if not hrp then return end
	if not myPlot() or (hrp.Position - list[1].inc:GetPivot().Position).Magnitude > 150 then
		travel("Base")
	end
	local k = 0
	while alive() and e.feed and securedCount() > 0 do
		k = k % #list + 1
		local it = list[k]
		local pos = promptPos(it.prompt)
		st.act = "ป้อนผลไม้ให้ไข่ " .. it.inc.Name
		if not walkTo(pos, 6, 20) then return end
		local tool = equip(isFruit)
		if not tool then return end
		local name = tool.Name
		local t0 = os.clock()
		while os.clock() - t0 < 2 and not (it.prompt.Enabled and it.prompt.ActionText:find("Feed")) do task.wait(0.1) end
		firePrompt(it.prompt)
		local t1 = os.clock()
		while os.clock() - t1 < 3 and tool.Parent and (tool.Parent == plr.Character or tool.Parent == plr.Backpack) do task.wait(0.1) end
		if tool.Parent == plr.Character or tool.Parent == plr.Backpack then
			st.lastFeed = "ป้อนไม่เข้า: " .. name
			return
		end
		st.fed += 1
		st.lastFeed = ("%s → %s (%s)"):format(name, it.inc.Name, tostring(it.inc:GetAttribute("EggTier") or "-"))
		task.wait(1.6)
	end
end

-- ------------------------------------------------------------------ training
local function trainOnce(seconds)
	local plot = myPlot()
	local spot = plot and plot:FindFirstChild("Base") and plot.Base:FindFirstChild("Training") and plot.Base.Training:FindFirstChild("TrainingSpot")
	if not spot then st.err = "ไม่เจอจุดเทรน" return end
	local _, _, hrp = charParts()
	if not hrp then return end
	if (hrp.Position - spot.Position).Magnitude > 150 then travel("Base") end
	st.act = "เดินไปจุดเทรน"
	local _, _, h = charParts()
	if not h then return end
	if not walkTo(Vector3.new(spot.Position.X, h.Position.Y, spot.Position.Z), 2, 25) then return end
	local axe = equip(isAxe)
	if not axe then st.err = "ไม่เจอขวาน" return end
	st.act = "เทรน Strength"
	local t0 = os.clock()
	while alive() and e.train and not e.chop and os.clock() - t0 < (seconds or 30) do
		if userBusy() then return end
		local a = equip(isAxe)
		if not a then return end
		pcall(function() a:Activate() end)
		st.trains += 1
		task.wait(HIT_GAP)
	end
end

-- ------------------------------------------------------------------ kill aura (the game's bat: 1 swing / s, 7 studs)
local BAT = (GConfig and GConfig.Bat) or {}
local BAT_RANGE = (tonumber(BAT.Range) or 7) + 1
local BAT_CD = (tonumber(BAT.Cooldown) or 1) + 0.05
local function auraTargets(pos, radius, carriersOnly)
	local out = {}
	for _, p in ipairs(Players:GetPlayers()) do
		if p ~= plr then
			local c = p.Character
			local h = c and c:FindFirstChildOfClass("Humanoid")
			local r = c and c:FindFirstChild("HumanoidRootPart")
			if h and r and h.Health > 0 and zoneAt(r.Position) and (not carriersOnly or p:GetAttribute("CarriedFruit") ~= nil) then
				local d = (r.Position - pos).Magnitude
				if d <= radius then out[#out + 1] = {plr = p, hrp = r, d = d} end
			end
		end
	end
	table.sort(out, function(a, b) return a.d < b.d end)
	return out
end
local lastSwing = 0
local function bonk(t)
	local ch, hum, hrp = charParts()
	if not hrp or os.clock() - lastSwing < BAT_CD then return false end
	local bat = findTool(isBat)
	if not bat then return false end
	local prev = ch:FindFirstChildOfClass("Tool")
	if bat.Parent ~= ch then pcall(function() hum:EquipTool(bat) end) task.wait(0.1) end
	if bat.Parent ~= ch then return false end
	local look = Vector3.new(t.hrp.Position.X - hrp.Position.X, 0, t.hrp.Position.Z - hrp.Position.Z)
	if look.Magnitude > 0.1 then hrp.CFrame = CFrame.lookAt(hrp.Position, hrp.Position + look.Unit) end
	lastSwing = os.clock()
	BatSwingR:FireServer()
	BatHitR:FireServer(t.plr)
	st.bonks += 1
	st.lastBonk = t.plr.Name .. (t.plr:GetAttribute("CarriedFruit") and (" (แบก " .. tostring(t.plr:GetAttribute("CarriedFruit")) .. ")") or "")
	task.wait(0.15)
	if prev and prev ~= bat and prev.Parent == plr.Backpack and isAxe(prev) then pcall(function() hum:EquipTool(prev) end) end
	return true
end
task.spawn(function()
	while alive() do
		if e.aura then
			pcall(function()
				local _, _, hrp = charParts()
				if hrp and zoneAt(hrp.Position) and not carrying() then
					local list = auraTargets(hrp.Position, BAT_RANGE, e.auraCarrier)
					if list[1] then bonk(list[1]) end
				end
			end)
			restoreCaps()
		end
		task.wait(0.1)
	end
end)
local function chaseCarrier(h)
	local list = auraTargets(h.Position, 50, true)
	local t = list[1]
	if not t then return false end
	st.act = "ไล่ตีคนแบก " .. tostring(t.plr:GetAttribute("CarriedFruit")) .. " (" .. t.plr.Name .. ")"
	local t0 = os.clock()
	while alive() and os.clock() - t0 < 8 and t.plr:GetAttribute("CarriedFruit") ~= nil and t.hrp.Parent and zoneAt(t.hrp.Position) do
		if userBusy() then return true end
		walkTo(t.hrp.Position, 4, 1)
		task.wait(0.05)
	end
	task.wait(0.6)
	local _, _, h2 = charParts()
	local m = h2 and bestFruitNear(h2.Position, 30)
	if m and pickUp(m) then runHome() end
	return true
end

-- ------------------------------------------------------------------ main loop
local function farmStep()
	local ch, hum, hrp = charParts()
	if not hrp then st.act = "รอเกิดใหม่" task.wait(1) return end
	if userBusy() then st.act = "คุณกำลังเดินเอง (หยุดรอ 3 วิ)" task.wait(0.5) return end

	if e.chop then
		if carrying() then runHome() return end
		if e.feed and securedCount() > 0 and not zoneAt(hrp.Position) then feedAll() return end
		local z = bestZone()
		st.zone = z
		if e.grabNear then
			local m = bestFruitNear(hrp.Position, 60)
			if m and pickUp(m) then runHome() return end
		end
		if not goToZone(z) then task.wait(0.5) return end
		local _, _, h = charParts()
		if not h then return end
		if e.aura and e.auraChase and chaseCarrier(h) then return end
		local tree = pickTree(z, h)
		if not tree then
			st.act = ("โซน %d ไม่มีต้นยืน รอต้นใหม่"):format(z)
			local m = bestFruitNear(h.Position, 80)
			if m and pickUp(m) then runHome() return end
			task.wait(1)
			return
		end
		local tp = tree:GetPivot().Position
		if chopTree(tree) then
			st.act = "รอผลไม้ตก"
			local t0 = os.clock()
			local fruit
			while os.clock() - t0 < 3 and not fruit do
				task.wait(0.25)
				local best, bd
				for _, m in ipairs(groundFruits()) do
					if takeable(m) then
						local df = m:GetAttribute("DropFrom")
						local d = (typeof(df) == "Vector3" and (df - tp).Magnitude) or (m:GetPivot().Position - tp).Magnitude
						if d < 25 and (not bd or d < bd) then best, bd = m, d end
					end
				end
				fruit = best
			end
			if fruit and pickUp(fruit) then runHome() end
		end
		return
	end

	if e.train then trainOnce(30) return end
end

task.spawn(function()
	while alive() do
		if anyFarm() then
			local ok, err = pcall(farmStep)
			restoreCaps()
			if not ok then st.err = tostring(err):sub(1, 140) task.wait(1) end
		else
			st.act = "ปิดอยู่"
			task.wait(0.5)
		end
		task.wait(0.05)
	end
end)

-- side jobs: training upgrade, gifts, equip best
task.spawn(function()
	local lastGift, lastDaily, lastEquip = 0, 0, 0
	while alive() do
		pcall(function()
			if e.trainUp and GConfig and GConfig.Training and GConfig.Training.Levels then
				local lv = num("TrainingLevel", 1)
				local nx = GConfig.Training.Levels[lv + 1]
				if nx and cash() >= (tonumber(nx.Price) or math.huge) then
					TrainUpR:FireServer()
					task.wait(1)
					if num("TrainingLevel", 1) > lv then
						st.ups += 1
						st.lastUp = ("Lv %d → %d ($%s)"):format(lv, num("TrainingLevel", 1), short(nx.Price))
					end
				end
			end
			if e.gift and os.clock() - lastGift > 60 and plr:GetAttribute("FreeGiftClaimed") ~= true then
				lastGift = os.clock()
				FreeGiftR:FireServer("claim")
			end
			if e.daily and os.clock() - lastDaily > 300 then
				lastDaily = os.clock()
				local ok, r = pcall(function() return DailyR:InvokeServer("claim") end)
				if ok and r then st.gifts += 1 end
			end
			if e.equipBest and os.clock() - lastEquip > 60 then
				lastEquip = os.clock()
				EquipBestR:FireServer()
			end
		end)
		restoreCaps()
		task.wait(2)
	end
end)

-- walk speed: only while a farm toggle is on, and the game's own speed comes back when it is off
local speedConn = game:GetService("RunService").Heartbeat:Connect(function()
	if not alive() then return end
	local ws = tonumber(e.walkSpeed) or 0
	if ws > 0 and anyFarm() then
		local _, hum = charParts()
		if hum and hum.WalkSpeed ~= ws then
			if not st.baseSpeed then st.baseSpeed = hum.WalkSpeed end
			hum.WalkSpeed = ws
		end
	elseif st.baseSpeed then
		local _, hum = charParts()
		if hum then hum.WalkSpeed = st.baseSpeed end
		st.baseSpeed = nil
	end
end)

local idleConn = plr.Idled:Connect(function()
	if e.antiAfk and alive() then
		pcall(function() VirtualUser:CaptureController() VirtualUser:ClickButton2(Vector2.new()) end)
	end
end)
task.spawn(function()
	while alive() do task.wait(1) end
	for _, c in ipairs({idleConn, inputConn, speedConn}) do if c then pcall(function() c:Disconnect() end) end end
end)

-- ------------------------------------------------------------------ UI
restoreCaps()
local okL, Lib = pcall(function()
	local src = getgenv().__TS_MACLIB or game:HttpGet("https://github.com/biggaboy212/Maclib/releases/latest/download/maclib.txt")
	return loadstring(src)()
end)
if not okL or not Lib then warn("[ChopTreeEgg] MacLib failed: " .. tostring(Lib)) return end
if not alive() then return end
restoreCaps()
local Win = Lib:Window({Title = "Chop a Tree & Grow an Egg", Subtitle = "Auto Chop + Feed + Train", DragStyle = 1, ShowUserInfo = true, AcrylicBlur = false})
getgenv().__CTGEW = Win
local TG = Win:TabGroup()
local Main = TG:Tab({Name = "Main", Image = "rbxassetid://10723346959"})
local Extra = TG:Tab({Name = "Extra", Image = "rbxassetid://10723346959"})
local Settings = TG:Tab({Name = "Settings", Image = "rbxassetid://10734950309"})
local function toggle(sec, name, key, flag)
	restoreCaps()
	sec:Toggle({Name = name, Default = e[key], Callback = function(v) e[key] = v; sv() end}, flag)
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
ML:Header({Text = "ฟันต้นไม้"})
toggle(ML, "Auto Chop (ฟัน → เก็บผล → วิ่งกลับบ้าน)", "chop", "CTGEChop")
do
	local opts = {{"Auto (โซนสูงสุดที่ Strength ถึง)", 0}}
	for z = 1, maxZone() do
		local d = zoneDef(z)
		local ok, need = pcall(Trees.recommendedForce, z)
		opts[#opts + 1] = {("โซน %d %s · ต้องการ %s"):format(z, d and d.Fruit or "", ok and short(need) or "?"), z}
	end
	dropdown(ML, "โซน", "zone", "CTGEZone", opts)
end
toggle(ML, "เก็บผลไม้ที่ตกอยู่แถวนี้ด้วย (แพงสุดในระยะ 60)", "grabNear", "CTGEGrab")
toggle(ML, "Auto Feed Egg (เอาผลที่ได้ไปป้อนไข่)", "feed", "CTGEFeed")
ML:Header({Text = "การเคลื่อนที่"})
dropdown(ML, "วิธีเดิน", "move", "CTGEMove", {{"Walk (เดินแบบผู้เล่น)", "walk"}, {"Tween (ลอยไปตามความเร็วที่ตั้ง)", "tween"}, {"Teleport (วาร์ปทันที)", "teleport"}})
restoreCaps()
ML:Slider({Name = "ความเร็ว Tween", Minimum = 20, Maximum = 300, Default = tonumber(e.tweenSpeed) or 60,
	Precision = 0, DisplayMethod = "Round", Suffix = " studs/s",
	Callback = function(v) e.tweenSpeed = math.floor(v + 0.5); sv() end}, "CTGETweenSpeed")
restoreCaps()
ML:Slider({Name = "ความเร็วเดิน (0 = ของเกม)", Minimum = 0, Maximum = 100, Default = tonumber(e.walkSpeed) or 0,
	Precision = 0, DisplayMethod = "Round", Suffix = "",
	Callback = function(v) e.walkSpeed = math.floor(v + 0.5); sv() end}, "CTGEWalkSpeed")
ML:Label({Text = "ฟันต้นที่เลือดเหลือน้อยสุดในโซนก่อน (คนอื่นตีไว้แล้ว)\nต้นล้ม → เก็บผล → เดินออกจากโซนจนผล Secured\nเปิด Feed: กลับบ้านไปป้อนไข่ทุกลูก แล้ววาร์ปกลับไปฟันต่อ\nผลไม้โดนตีหลุด = นับเป็นโดนขโมย แล้วไปฟันใหม่\nกด WASD = บอทหยุดให้ 3 วินาที"})
ML:Header({Text = "เทรน"})
toggle(ML, "Auto Train (ตีท่อนไม้ที่บ้าน ตอนไม่ได้ฟันต้นไม้)", "train", "CTGETrain")
toggle(ML, "Auto Upgrade Training (ใช้เงิน)", "trainUp", "CTGETrainUp")
local MR = Main:Section({Side = "Right"})
MR:Header({Text = "สถานะ"})
local stLbl = MR:Label({Text = "-"})

local EL = Extra:Section({Side = "Left"})
EL:Header({Text = "Kill Aura (ไม้ตีคน)"})
toggle(EL, "Kill Aura (ตีคนในระยะไม้ 7 studs)", "aura", "CTGEAura")
toggle(EL, "ตีเฉพาะคนที่แบกผลไม้อยู่", "auraCarrier", "CTGEAuraCarrier")
toggle(EL, "ไล่ตีคนแบกผลไม้แถวนี้ แล้วเก็บผลที่หลุด (ตอน Auto Chop)", "auraChase", "CTGEAuraChase")
EL:Label({Text = "ใช้ไม้ Bat ของเกม ตีได้วิละ 1 ครั้ง ระยะเท่าที่เกมให้\nตีเฉพาะในโซนต้นไม้ (ในล็อบบี้/บ้านตีไม่ได้)\nตอนเราแบกผลไม้อยู่จะไม่หยุดตี วิ่งกลับบ้านก่อน"})
EL:Header({Text = "ของฟรี"})
toggle(EL, "Auto Claim Free Gift", "gift", "CTGEGift")
toggle(EL, "Auto Claim Daily", "daily", "CTGEDaily")
EL:Header({Text = "Pet"})
toggle(EL, "Auto Equip Best Pets (ทุก 60 วิ)", "equipBest", "CTGEEquip")

local S = Settings:Section({Side = "Left"})
S:Header({Text = "ทั่วไป"})
pcall(function() S:Keybind({Name = "ซ่อน / โชว์หน้าต่าง", Default = Enum.KeyCode.RightShift, onBinded = function(k) pcall(function() Win:SetKeybind(k) end) end}, "CTGEKey") end)
toggle(S, "Anti-AFK", "antiAfk", "CTGEAfk")
S:Label({Text = "ตั้งค่าเซฟที่: " .. SF})
pcall(function() Win:SetKeybind(Enum.KeyCode.RightShift) end)
pcall(function() Main:Select() end)

task.spawn(function()
	while alive() do
		pcall(function()
			restoreCaps()
			local lv = num("TrainingLevel", 1)
			local nx = GConfig and GConfig.Training and GConfig.Training.Levels and GConfig.Training.Levels[lv + 1]
			stLbl:UpdateName(("กำลังทำ: %s\n\nStrength %s · เงิน $%s\nโซนเป้าหมาย %d · ต้นล่าสุด %s\nแบกอยู่: %s · ผลในกระเป๋า %d\n\nฟันล้ม %d · เก็บผล %d · Secured %d · โดนขโมย %d\nผลล่าสุด: %s\nป้อนไข่ %d · ล่าสุด: %s\nตีคน %d · ล่าสุด: %s\n\nเทรน %d ครั้ง · Training Lv %d%s\nอัปล่าสุด: %s%s"):format(
				st.act, short(num("Force", 0)), short(cash()), st.zone ~= 0 and st.zone or bestZone(), st.tree,
				tostring(plr:GetAttribute("CarriedFruit") or "-"), securedCount(),
				st.felled, st.picked, st.secured, st.stolen, st.lastFruit, st.fed, st.lastFeed, st.bonks, st.lastBonk,
				st.trains, lv, nx and (" (ถัดไป $" .. short(nx.Price) .. ")") or " (สูงสุด)", st.lastUp,
				st.err ~= "-" and ("\nผิดพลาด: " .. st.err) or ""))
		end)
		task.wait(1)
	end
end)
