-- Pull a Potato (place 82057374485703, universe 10775666172) - ErEr Games
-- Read from the game's own client code (2026-12-20):
--   Grow field: 16 slots (Plot.Field.AreaN.PlacingGrid.Slot_N attachments). Each holds a ProximityPrompt
--               tagged "PotatoPullPrompt" (attrs OwnerPlayerId, SlotId, LuckMultiplier, Pulling, Reserved),
--               hold 0.5 s, reach 12 (+6 server tolerance). Triggering it = the game's own pull flow
--               (PotatoPullController plays the reveal and fires FinishPotatoPull itself).
--   Grow laser: ClientModules.GrowLaserRoll.StartUpgradeRoll({priority=-10, autoRoll=true}) - same call the
--               game's AUTO button makes. Price = player attr GrowLaserPrice (< 0 = field maxed, pull to continue).
--   Cash:       slots store cash (Data.Plot[Floor][Slot].Stored). Plot.AllCollect.Zone = walk-in collect pad
--               (touch from afar does nothing - you must stand in it).
--   Upgrades:   RemoteBank.UpgradeItem:FireServer(floor, slot); price = ItemUtils.GetAllUpgradeData(item).Price
--   Rebirth:    RemoteBank.PerformRebirth:FireServer(); cost = RebirthUtils.GetNextCost(Data)
--   Quests:     RemoteBank.ClaimQuestReward:InvokeServer(period, task, Data.Quests[period].Start) -> {Success, Reward}
--   Place best: RemoteBank.PlaceBestPotatoes:InvokeServer()
--   Daily:      RemoteBank.ClaimReward:FireServer("Daily" .. visit)
--   AFK:        game's AntiAFKController rejoins (TeleportService) after 1140 s idle -> keep input alive.
--   Tower:      player attr TowerRunId is set while inside a tower run -> the bot never moves then.

getgenv().__PAP = (getgenv().__PAP or 0) + 1
local G = getgenv().__PAP
pcall(function() if getgenv().__PAPW then getgenv().__PAPW:Unload() end end)
getgenv().__PAPW = nil
local function alive() return getgenv().__PAP == G end

local setIdentity = setthreadidentity or set_thread_identity or setidentity or setthreadcontext
local function restoreCaps() pcall(function() if setIdentity then setIdentity(8) end end) end

local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local HS = game:GetService("HttpService")
local CS = game:GetService("CollectionService")
local TS = game:GetService("TweenService")
local VirtualUser = game:GetService("VirtualUser")
local plr = Players.LocalPlayer

local function need(inst) local ok, m = pcall(require, inst) return ok and m or nil end
local Shared = RS:WaitForChild("Shared", 30)
local RB = need(RS:WaitForChild("RemoteBank", 30))
local Config = need(Shared:WaitForChild("Config", 10))
local ItemUtils = need(Shared.Modules:WaitForChild("ItemUtils", 10))
local RebirthUtils = need(Shared.Modules:WaitForChild("RebirthUtils", 10))
local DailyUtils = need(Shared.Modules:WaitForChild("DailyRewardUtils", 10))
local CM = plr:WaitForChild("PlayerScripts"):WaitForChild("ClientModules", 30)
local DA = need(CM:WaitForChild("DataAggregation", 10))
local GLR = need(CM:WaitForChild("GrowLaserRoll", 10))
local Replica = DA and DA.WaitForReplica()
restoreCaps()
if not (RB and Config and Replica) then warn("[PullAPotato] game modules not ready") return end

local PROMPT_TAG = (Config.GrowField and Config.GrowField.PromptTag) or "PotatoPullPrompt"
local REACH = 8

-- ------------------------------------------------------------------ settings
local DIR = "PullAPotato"
local SF = ("%s/state_%d.json"):format(DIR, plr.UserId)
local DEFAULTS = {pull = false, pullMaxed = true, pullStage = 0, roll = false, rollKeep = 0,
	collect = false, collectMin = 5, placeBest = false, upSlots = false, upKeep = 0, rebirth = false,
	quests = false, daily = false, antiAfk = true, move = "walk", tweenSpeed = 60, rollFast = true}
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

local st = {act = "-", err = "-", pulls = 0, lastPull = "-", rolls = 0, collects = 0, lastCollect = "-",
	ups = 0, lastUp = "-", rebirths = 0, quests = 0, lastQuest = "-", placed = 0, daily = 0, afk = "-"}
getgenv().__PAPDBG = {e = e, st = st}

local function D() return Replica.Data end
local function cash() return tonumber(D().Cash) or 0 end
local function short(n)
	n = tonumber(n) or 0
	local s = {"", "K", "M", "B", "T", "Qa", "Qi", "Sx", "Sp", "Oc", "No", "Dc"}
	local i = 1
	while math.abs(n) >= 1000 and i < #s do n = n / 1000; i = i + 1 end
	return (i == 1 and tostring(math.floor(n)) or ("%.2f"):format(n)) .. s[i]
end
local function luckExp(l) l = tonumber(l) or 1 if l <= 1 then return 0 end return math.floor(math.log(l, 2) + 0.5) end
local function inTower() local r = plr:GetAttribute("TowerRunId") return r ~= nil and r ~= "" end
local function laserPrice() return tonumber(plr:GetAttribute("GrowLaserPrice")) end

local function myPlot()
	local c = plr:GetAttribute("PlotContainerName")
	local m = plr:GetAttribute("PlotModelName") or ("Plot_" .. plr.UserId)
	local map = workspace:FindFirstChild("Map")
	if not map then return nil end
	local cont = c and map:FindFirstChild(c)
	return (cont and cont:FindFirstChild(m)) or map:FindFirstChild(m, true)
end

local function charParts()
	local ch = plr.Character
	local hrp = ch and ch:FindFirstChild("HumanoidRootPart")
	local hum = ch and ch:FindFirstChildOfClass("Humanoid")
	if hum and hum.Health <= 0 then return nil end
	return hrp, hum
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

local function moveTo(pos, near, timeout)
	near = near or REACH
	local hrp, hum = charParts()
	if not hrp then return false end
	if flat(hrp.Position, pos) <= near then return true end
	if e.move == "teleport" then
		hrp.CFrame = CFrame.new(pos + Vector3.new(0, 3, 0))
		task.wait(0.3)
		return true
	elseif e.move == "tween" then
		local dist = (hrp.Position - pos).Magnitude
		local tw = TS:Create(hrp, TweenInfo.new(dist / math.max(10, tonumber(e.tweenSpeed) or 60), Enum.EasingStyle.Linear),
			{CFrame = CFrame.new(pos + Vector3.new(0, 3, 0))})
		tw:Play()
		while alive() and tw.PlaybackState == Enum.PlaybackState.Playing do
			if inTower() then tw:Cancel() return false end
			task.wait(0.1)
		end
		return flat(hrp.Position, pos) <= near + 2
	end
	local t0, lastPos, stuckT = os.clock(), hrp.Position, os.clock()
	while alive() and os.clock() - t0 < (timeout or 30) do
		hrp, hum = charParts()
		if not hrp or inTower() then return false end
		if os.clock() < userHold then task.wait(0.3) t0 = t0 + 0.3 else
			if flat(hrp.Position, pos) <= near then return true end
			hum:MoveTo(pos)
			if (hrp.Position - lastPos).Magnitude > 1.5 then lastPos = hrp.Position stuckT = os.clock()
			elseif os.clock() - stuckT > 1.5 then hum.Jump = true stuckT = os.clock() end
			task.wait(0.25)
		end
	end
	return false
end

-- ------------------------------------------------------------------ pull
local function myPrompts()
	local out = {}
	for _, p in ipairs(CS:GetTagged(PROMPT_TAG)) do
		if p:IsA("ProximityPrompt") and p:GetAttribute("OwnerPlayerId") == plr.UserId and p.Parent then
			out[#out + 1] = p
		end
	end
	table.sort(out, function(a, b) return (tonumber(a:GetAttribute("LuckMultiplier")) or 0) > (tonumber(b:GetAttribute("LuckMultiplier")) or 0) end)
	return out
end
local function promptPos(p)
	local par = p.Parent
	if par:IsA("Attachment") then return par.WorldPosition end
	if par:IsA("BasePart") then return par.Position end
	if par:IsA("Model") then return par:GetPivot().Position end
	return nil
end
local function pullable(p) return p.Enabled and p:GetAttribute("Pulling") ~= true and p:GetAttribute("Reserved") ~= true end

local function pickPull()
	local price = laserPrice()
	local maxed = price ~= nil and price < 0
	local minExp = tonumber(e.pullStage) or 0
	for _, p in ipairs(myPrompts()) do
		if pullable(p) then
			local x = luckExp(p:GetAttribute("LuckMultiplier"))
			if (e.pullMaxed and maxed) or (minExp > 0 and x >= minExp) then return p, x, maxed end
		end
	end
	return nil
end

local function doPull(p, x)
	local pos = promptPos(p)
	if not pos then return false end
	st.act = ("เดินไปดึง %s (x2^%d)"):format(tostring(p:GetAttribute("SlotId") or "?"), x)
	if not moveTo(pos, REACH, 25) then st.err = "เดินไปแปลงไม่ถึง" return false end
	if not pullable(p) then return false end
	st.act = ("ดึงมันฝรั่ง %s (x2^%d)"):format(tostring(p:GetAttribute("SlotId") or "?"), x)
	local before = tonumber(D().TotalPotatoPulls) or 0
	fireproximityprompt(p)
	local t0 = os.clock()
	while alive() and os.clock() - t0 < 4 do
		if plr:GetAttribute("PotatoPullPresenting") == true or (tonumber(D().TotalPotatoPulls) or 0) > before then break end
		task.wait(0.1)
	end
	t0 = os.clock()
	while alive() and os.clock() - t0 < 25 and plr:GetAttribute("PotatoPullPresenting") == true do task.wait(0.2) end
	local ok = (tonumber(D().TotalPotatoPulls) or 0) > before
	if ok then
		st.pulls = st.pulls + 1
		st.lastPull = ("%s x2^%d · %s"):format(tostring(p:GetAttribute("SlotId") or "?"), x, os.date("%H:%M:%S"))
	else
		st.err = "กดดึงแล้วเกมไม่นับ (ไกลไป/ติดคูลดาวน์)"
	end
	task.wait(0.4)
	return ok
end

-- ------------------------------------------------------------------ collect
local lastCollect = 0
local function collectZone()
	local plot = myPlot()
	local ac = plot and plot:FindFirstChild("AllCollect")
	return ac and (ac:FindFirstChild("Zone") or ac:FindFirstChild("CollectTouch"))
end
local function storedTotal()
	local s = 0
	for _, fl in pairs(D().Plot or {}) do for _, sl in pairs(fl) do s = s + (tonumber(sl.Stored) or 0) end end
	return s
end
local function doCollect()
	local z = collectZone()
	if not z then st.err = "หาแท่น Collect All ไม่เจอ" return false end
	local stored = storedTotal()
	st.act = ("เดินไปเก็บเงิน $%s"):format(short(stored))
	local before = cash()
	if not moveTo(z.Position, 2.5, 40) then st.err = "เดินไปแท่นเก็บเงินไม่ถึง" return false end
	local t0 = os.clock()
	while alive() and os.clock() - t0 < 3 and cash() <= before do task.wait(0.2) end
	lastCollect = os.clock()
	if cash() > before then
		st.collects = st.collects + 1
		st.lastCollect = ("+$%s · %s"):format(short(cash() - before), os.date("%H:%M:%S"))
	end
	return true
end

-- ------------------------------------------------------------------ spend / claim helpers
-- fast roll: the server decides the result in StartGrowLaser and only holds the ack until its own
-- finalizeDelay; the long laser animation is client-side, so skipping it just means calling the same
-- two remotes without playing it. The field models on our own screen don't animate in this mode.
local acked = {}
local ackConn = RB.GrowLaserFinalizeAck and RB.GrowLaserFinalizeAck.OnClientEvent:Connect(function(id) acked[id] = os.clock() end)
local MIN_ROLL = (Config.GrowLaser and Config.GrowLaser.MinimumRollTime) or 0.49
local fastBusy = false
local function fastRoll()
	if fastBusy or (GLR and GLR.IsRolling()) then return false, "Busy" end
	fastBusy = true
	local ok, r = pcall(function() return RB.StartGrowLaser:InvokeServer(false, true) end)
	if not ok or type(r) ~= "table" or r.success ~= true then
		fastBusy = false
		return false, ok and type(r) == "table" and tostring(r.error or r.message) or tostring(r)
	end
	local id, t0 = r.upgradeId, os.clock()
	task.wait(MIN_ROLL + 0.02)
	pcall(function() RB.FinalizeGrowLaser:FireServer(id) end)
	local limit = math.max(0, tonumber(r.finalizeDelay) or 0) + 5
	while alive() and not acked[id] and os.clock() - t0 < limit do task.wait(0.03) end
	local got = acked[id] ~= nil
	acked[id] = nil
	st.rollTime = os.clock() - t0
	fastBusy = false
	return got, got and "ok" or "ไม่ได้ ack จากเซิร์ฟ"
end

local function tryRoll()
	local price = laserPrice()
	if not price or price < 0 then return end
	if cash() - price < (tonumber(e.rollKeep) or 0) * 1e9 then return end
	if e.rollFast then
		local ok, why = fastRoll()
		if ok then st.rolls = st.rolls + 1 elseif why ~= "Busy" then st.err = "Roll: " .. tostring(why) task.wait(1) end
		return
	end
	if not GLR or GLR.IsRolling() then return end
	local ok = pcall(GLR.StartUpgradeRoll, {priority = -10, autoRoll = true})
	restoreCaps()
	if ok then st.rolls = st.rolls + 1 end
end

local function cheapestUpgrade()
	if not ItemUtils then return nil end
	local best
	for floor, slots in pairs(D().Plot or {}) do
		for slot, s in pairs(slots) do
			if s.Item and ItemUtils.GetType(s.Item) == "Potato" then
				local ok, u = pcall(ItemUtils.GetAllUpgradeData, s.Item)
				if ok and u and u.Price and (not best or u.Price < best.price) then
					best = {floor = floor, slot = slot, price = u.Price, lv = u.CurrentLevel, nx = u.NextLevel}
				end
			end
		end
	end
	return best
end
local function tryUpgrade()
	local b = cheapestUpgrade()
	if not b then return end
	if cash() - b.price < (tonumber(e.upKeep) or 0) * 1e9 then return end
	pcall(function() RB.UpgradeItem:FireServer(b.floor, b.slot) end)
	st.ups = st.ups + 1
	st.lastUp = ("%s/%s Lv%s→%s $%s"):format(b.floor, b.slot, tostring(b.lv), tostring(b.nx), short(b.price))
end

local function tryRebirth()
	if not RebirthUtils then return end
	local ok, cost = pcall(RebirthUtils.GetNextCost, D())
	if ok and cost and cash() >= cost then
		pcall(function() RB.PerformRebirth:FireServer() end)
		st.rebirths = st.rebirths + 1
		task.wait(2)
	end
end

local function claimQuests()
	local Q = Config.Quests
	if not Q then return end
	for period, pd in pairs(Q.Periods or {}) do
		local qd = D().Quests and D().Quests[period]
		if qd then
			for name, def in pairs(pd.Tasks or {}) do
				if not qd.Claimed[name] and (tonumber(qd.Progress[name]) or 0) >= (tonumber(def.Requirement) or math.huge) then
					local ok, r = pcall(function() return RB.ClaimQuestReward:InvokeServer(period, name, qd.Start) end)
					if ok and type(r) == "table" and r.Success then
						st.quests = st.quests + 1
						st.lastQuest = ("%s/%s +%s Tix"):format(period, name, tostring(r.Reward))
					end
					task.wait(0.5)
				end
			end
		end
	end
end

local function claimDaily()
	if not DailyUtils then return end
	local ok, visit = pcall(DailyUtils.GetVisitState, D(), workspace:GetServerTimeNow())
	visit = ok and tonumber(visit)
	local claimed = D().RewardsClaimed or {}
	if visit and visit >= 1 then
		for i = 1, visit do
			if not claimed["Daily" .. i] then
				pcall(function() RB.ClaimReward:FireServer("Daily" .. i) end)
				st.daily = st.daily + 1
				task.wait(0.5)
			end
		end
	end
end

-- ------------------------------------------------------------------ loops
local function anyMove() return e.pull or e.collect end

task.spawn(function() -- pull + collect (these walk)
	while alive() do
		local did = false
		if anyMove() and not inTower() and os.clock() >= userHold then
			if e.pull then
				local p, x = pickPull()
				if p then did = doPull(p, x) or did end
			end
			if not did and e.collect and os.clock() - lastCollect >= math.max(1, tonumber(e.collectMin) or 5) * 60 then
				doCollect()
				did = true
			end
		end
		if not did then
			if inTower() and anyMove() then st.act = "อยู่ใน Tower · รอให้จบก่อน"
			elseif anyMove() then
				local price = laserPrice()
				st.act = (e.pull and price and price < 0) and "แปลงเต็ม · รอดึง" or "รอ"
			else st.act = "-" end
			task.wait(1)
		end
	end
end)

-- the server runs one laser roll per player at a time (a second Start answers "Busy"), so the game's AUTO
-- button and ours can't add up; while our Auto Roll is on the game's button is switched off through its
-- own click handler (firesignal is a no-op in Real) and switched back on when ours goes off.
local function autoBtn()
	local ok, b = pcall(function() return plr.PlayerGui.MainUI.Bottom.AutoRoll end)
	return ok and b or nil
end
local function gameAutoOn()
	local b = autoBtn()
	local m = b and b:FindFirstChild("Mode")
	return m ~= nil and m.Text == "ON"
end
local function clickGameAuto()
	local b = autoBtn()
	if not b or not getconnections then return end
	for _, c in ipairs(getconnections(b.Activated)) do
		if c.Function then pcall(c.Function) end
	end
	restoreCaps()
end
st.gameAutoPaused = false
task.spawn(function() -- roll (no movement needed)
	while alive() do
		if e.roll then
			if gameAutoOn() then clickGameAuto() st.gameAutoPaused = true end
			pcall(tryRoll)
		elseif st.gameAutoPaused then
			if not gameAutoOn() then clickGameAuto() end
			st.gameAutoPaused = false
		end
		task.wait(e.rollFast and 0.05 or 0.3)
	end
	if st.gameAutoPaused and not gameAutoOn() then clickGameAuto() end
end)

task.spawn(function() -- upgrades / rebirth / claims
	local lastPlace, lastClaim = 0, 0
	while alive() do
		if e.upSlots then pcall(tryUpgrade) end
		if e.rebirth then pcall(tryRebirth) end
		if e.placeBest and os.clock() - lastPlace > 60 then
			lastPlace = os.clock()
			local ok, r = pcall(function() return RB.PlaceBestPotatoes:InvokeServer() end)
			if ok then st.placed = st.placed + 1 end
		end
		if os.clock() - lastClaim > 30 then
			lastClaim = os.clock()
			if e.quests then pcall(claimQuests) end
			if e.daily then pcall(claimDaily) end
		end
		task.wait(1.5)
	end
end)

-- anti-AFK: the game's own controller rejoins after 1140 s idle; VirtualUser alone does not reset the idle
-- clock everywhere, so a tiny mouse move goes through VirtualInputManager every minute as well.
local idleConn = plr.Idled:Connect(function()
	if e.antiAfk and alive() then
		pcall(function() VirtualUser:CaptureController() VirtualUser:ClickButton2(Vector2.new()) end)
	end
end)
task.spawn(function()
	local VIM = game:GetService("VirtualInputManager")
	local UIS = game:GetService("UserInputService")
	while alive() do
		task.wait(60)
		if e.antiAfk and alive() then
			local ok = pcall(function()
				local m = UIS:GetMouseLocation()
				VIM:SendMouseMoveEvent(m.X, m.Y, game)
			end)
			if ok then st.afk = os.date("%H:%M:%S") end
		end
	end
end)
task.spawn(function()
	while alive() do task.wait(1) end
	for _, c in ipairs({idleConn, inputConn, ackConn}) do if c then pcall(function() c:Disconnect() end) end end
end)

-- ------------------------------------------------------------------ UI
restoreCaps()
local okL, Lib = pcall(function()
	local src = getgenv().__TS_MACLIB or game:HttpGet("https://github.com/biggaboy212/Maclib/releases/latest/download/maclib.txt")
	return loadstring(src)()
end)
if not okL or not Lib then warn("[PullAPotato] MacLib failed: " .. tostring(Lib)) return end
if not alive() then return end
restoreCaps()
local Win = Lib:Window({Title = "Pull a Potato", Subtitle = "Auto Pull + Roll + Collect", DragStyle = 1, ShowUserInfo = true, AcrylicBlur = false})
getgenv().__PAPW = Win
local TG = Win:TabGroup()
local Main = TG:Tab({Name = "Main", Image = "rbxassetid://10723346959"})
local Up = TG:Tab({Name = "Upgrade", Image = "rbxassetid://10723346959"})
local Settings = TG:Tab({Name = "Settings", Image = "rbxassetid://10734950309"})
local function toggle(sec, name, key, flag)
	restoreCaps()
	sec:Toggle({Name = name, Default = e[key], Callback = function(v) e[key] = v; sv() end}, flag)
end
local function slider(sec, name, key, flag, mn, mx, suffix)
	restoreCaps()
	sec:Slider({Name = name, Minimum = mn, Maximum = mx, Default = tonumber(e[key]) or mn, Precision = 0,
		DisplayMethod = "Round", Suffix = suffix or "", Callback = function(v) e[key] = math.floor(v + 0.5); sv() end}, flag)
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
ML:Header({Text = "ดึงมันฝรั่ง"})
toggle(ML, "Auto Pull (เดินไปดึงในแปลงตัวเอง)", "pull", "PAPPull")
toggle(ML, "ดึงเมื่อแปลงเต็ม (เกมขึ้น Grow field maxed)", "pullMaxed", "PAPPullMaxed")
slider(ML, "ดึงช่องที่โชคถึง x2^N ด้วย (0 = ปิด)", "pullStage", "PAPPullStage", 0, 54, "")
ML:Label({Text = "ดึงช่องที่โชคสูงสุดก่อนเสมอ\nเดินไปที่ช่อง แล้วกด Pull ให้เหมือนกดเอง\nอยู่ใน Tower = บอทไม่ขยับ รอให้จบก่อน\nกด WASD = บอทหยุดให้ 3 วินาที"})
ML:Header({Text = "ยิงเลเซอร์ (ใช้เงิน)"})
toggle(ML, "Auto Roll (ยิงเลเซอร์เพิ่มโชคในแปลง)", "roll", "PAPRoll")
toggle(ML, "ข้ามอนิเมชัน (ยิงไวสุดเท่าที่เซิร์ฟให้)", "rollFast", "PAPRollFast")
slider(ML, "เก็บเงินไว้อย่างน้อย (B)", "rollKeep", "PAPRollKeep", 0, 1000, " B")
ML:Label({Text = "เปิดอันนี้ = ปุ่ม AUTO ของเกมปิดให้เอง (เซิร์ฟยิงได้ทีละนัด)\nปิดอันนี้ = ปุ่ม AUTO ของเกมกลับมาเปิดเหมือนเดิม\nไม่ดับเองตอนแปลงเต็ม ดึงเสร็จก็ยิงต่อ\nข้ามอนิเมชัน: ผลเหมือนเดิม แต่โมเดลในแปลงบนจอเราไม่ขยับ\n(ค่าโชคจริงดูได้ในช่องสถานะ)\nปิดข้ามอนิเมชัน = ใช้ระบบยิงของเกมเอง มีอนิเมชันครบ"})
ML:Header({Text = "เก็บเงิน"})
toggle(ML, "Auto Collect (เดินไปแท่น Collect All)", "collect", "PAPCollect")
slider(ML, "เก็บทุก (นาที)", "collectMin", "PAPCollectMin", 1, 30, " นาที")
ML:Header({Text = "การเคลื่อนที่"})
dropdown(ML, "วิธีเดิน", "move", "PAPMove", {{"Walk (เดินแบบผู้เล่น)", "walk"}, {"Tween (ลอยไปตามความเร็วที่ตั้ง)", "tween"}, {"Teleport (วาร์ปทันที)", "teleport"}})
slider(ML, "ความเร็ว Tween", "tweenSpeed", "PAPTweenSpeed", 20, 300, " studs/s")

local MR = Main:Section({Side = "Right"})
MR:Header({Text = "สถานะ"})
local stLbl = MR:Label({Text = "-"})

local UL = Up:Section({Side = "Left"})
UL:Header({Text = "อัปเกรด (ใช้เงิน)"})
toggle(UL, "Auto Upgrade มันฝรั่งในแปลง (ถูกสุดก่อน)", "upSlots", "PAPUpSlots")
slider(UL, "เก็บเงินไว้อย่างน้อย (B)", "upKeep", "PAPUpKeep", 0, 1000, " B")
toggle(UL, "Auto Place Best (วางตัวดีสุดทุก 60 วิ)", "placeBest", "PAPPlaceBest")
UL:Header({Text = "Rebirth (รีเซ็ตเงิน)"})
toggle(UL, "Auto Rebirth (เมื่อเงินถึง)", "rebirth", "PAPRebirth")
local UR = Up:Section({Side = "Right"})
UR:Header({Text = "ของฟรี"})
toggle(UR, "Auto Claim Quest (Daily/Weekly ได้ Tix)", "quests", "PAPQuests")
toggle(UR, "Auto Claim Daily Reward", "daily", "PAPDaily")

local S = Settings:Section({Side = "Left"})
S:Header({Text = "ทั่วไป"})
pcall(function() S:Keybind({Name = "ซ่อน / โชว์หน้าต่าง", Default = Enum.KeyCode.RightShift, onBinded = function(k) pcall(function() Win:SetKeybind(k) end) end}, "PAPKey") end)
toggle(S, "Anti-AFK (กันเกมรีจอยตอน AFK 19 นาที)", "antiAfk", "PAPAfk")
S:Label({Text = "ตั้งค่าเซฟที่: " .. SF})
pcall(function() Win:SetKeybind(Enum.KeyCode.RightShift) end)
pcall(function() Main:Select() end)

task.spawn(function()
	while alive() do
		pcall(function()
			restoreCaps()
			local d = D()
			local price = laserPrice()
			local top, filled = 0, 0
			for _, p in ipairs(myPrompts()) do
				filled = filled + 1
				top = math.max(top, luckExp(p:GetAttribute("LuckMultiplier")))
			end
			local okR, rcost = pcall(RebirthUtils.GetNextCost, d)
			local up = cheapestUpgrade()
			stLbl:UpdateName(("กำลังทำ: %s\n\nเงิน $%s · รายได้ $%s/วิ\nเงินค้างในแปลง $%s\nเลเซอร์: %s\nแปลง %d ช่อง · โชคสูงสุด x2^%d\n\nดึง %d ครั้ง · ล่าสุด %s\nยิงเลเซอร์ %d%s · เก็บเงิน %d (%s)\nอัปเกรด %d · %s%s\nRebirth %d (ต่อไป $%s) · ตอนนี้ %s\nQuest %d · %s · Tix %s\nAnti-AFK ล่าสุด %s%s"):format(
				st.act, short(d.Cash), short(d.CashPerSec), short(storedTotal()),
				price == nil and "-" or (price < 0 and "แปลงเต็ม ต้องดึง" or ("$" .. short(price) .. " ต่อครั้ง")),
				filled, top, st.pulls, st.lastPull, st.rolls,
				st.rollTime and (" (%.2f วิ/ครั้ง)"):format(st.rollTime) or "", st.collects, st.lastCollect,
				st.ups, st.lastUp, up and (" · ถัดไป $" .. short(up.price)) or "",
				st.rebirths, okR and short(rcost) or "?", tostring(d.Rebirths), st.quests, st.lastQuest, short(d.Tix),
				st.afk, st.err ~= "-" and ("\nผิดพลาด: " .. st.err) or ""))
		end)
		task.wait(1)
	end
end)
