-- [NEW] Snipe For Animals (place 134649509355224)
-- Read from the game's own client code (2026-12-17):
--   Shot: Remotes.HerdShoot:FireServer(herdId, luckySnipeOn, shotCounter). Animals = workspace.HerdView models (HerdId attr).
--     Server rules: stand on the shooting line (ScopeReach.lines()[1] = Spawn.Part, z~24) else HerdRefused "Line";
--     ScopeReach.canShoot(player, z) = in range; Herd.ShotCooldown 0.3 s (client waits +0.05).
--     HerdRefused reasons: Wait / Gone / Yours / Event / Line / Tutorial / Loading / Far.
--   A catch goes to the bag and the server equips it if a slot is free. EggAction("EquipBest") = the Pets menu button.
--   AFK station: workspace.AfkStations[UserId].Zone; standing in it sets attribute AfkTraining. Remotes.AfkLeave leaves.
--   AfkUpgrade:FireServer() / FarmUpgrade:FireServer() cost Money. GunShopBuy(id)/GunShopEquip(id) need the pad (20 studs).
--   OfflineEarnings("claim"), ClaimTrail(stageName) are free.
-- Shots go at the game's own cooldown and only at animals the game says are in range.

getgenv().__SFA = (getgenv().__SFA or 0) + 1
local G = getgenv().__SFA
pcall(function() if getgenv().__SFAW then getgenv().__SFAW:Unload() end end)
getgenv().__SFAW = nil
local function alive() return getgenv().__SFA == G end

local setIdentity = setthreadidentity or set_thread_identity or setidentity or setthreadcontext
local function restoreCaps() pcall(function() if setIdentity then setIdentity(8) end end) end

local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local HS = game:GetService("HttpService")
local CollectionService = game:GetService("CollectionService")
local VirtualUser = game:GetService("VirtualUser")
local plr = Players.LocalPlayer

local Shared = RS:WaitForChild("Shared")
local Remotes = RS:WaitForChild("Remotes")
local Herd = require(Shared:WaitForChild("Herd"))
local ScopeReach = require(Shared:WaitForChild("ScopeReach"))
local Eggs = require(Shared:WaitForChild("Eggs"))
local GunShop = require(Shared:WaitForChild("GunShop"))
local Farm = require(Shared:WaitForChild("Farm"))
local AfkStation = require(Shared:WaitForChild("AfkStation"))

local R = setmetatable({}, {__index = function(t, k) local v = Remotes:WaitForChild(k, 10) rawset(t, k, v) return v end})

-- ------------------------------------------------------------------ settings (every feature starts OFF)
local DIR = "SnipeForAnimals"
local SF = ("%s/state_%d.json"):format(DIR, plr.UserId)
local DEFAULTS = {
	snipe = false, target = "new", lucky = false, idle = "stay",
	equipBest = false,
	offline = false, trails = false,
	afkUpgrade = false, farmUpgrade = false, gunBuy = false,
	antiAfk = false, afkTap = false,
}
local e = {}
pcall(function()
	if isfile(SF) then
		local t = HS:JSONDecode(readfile(SF))
		if type(t) == "table" then e = t end
	end
end)
for k, v in pairs(DEFAULTS) do if e[k] == nil then e[k] = v end end
local function sv()
	pcall(function()
		if not isfolder(DIR) then makefolder(DIR) end
		writefile(SF, HS:JSONEncode(e))
	end)
end
sv()

local st = {act = "-", shots = 0, kills = 0, refused = 0, lastKill = "-", lastRefuse = "-", equip = 0, trails = 0,
	upgrades = 0, upLast = "-", guns = 0, gunLast = "-", offline = "-", err = "-"}
getgenv().__SFADBG = {e = e, st = st}

local function short(n)
	n = tonumber(n) or 0
	local u = {"", "K", "M", "B", "T", "Qa", "Qi", "Sx", "Sp", "Oc"}
	local i = 1
	while math.abs(n) >= 1000 and i < #u do n = n / 1000 i = i + 1 end
	return (i == 1 and tostring(math.floor(n)) or ("%.2f%s"):format(n, u[i]))
end
local function money() return tonumber(plr:GetAttribute("Money")) or 0 end

-- ------------------------------------------------------------------ position helpers
local function char()
	local c = plr.Character
	local hum = c and c:FindFirstChildOfClass("Humanoid")
	local root = c and c:FindFirstChild("HumanoidRootPart")
	if hum and root and hum.Health > 0 then return c, hum, root end
end

local function standAt(pos)
	local c, hum, root = char()
	if not c then return false end
	c:PivotTo(CFrame.new(pos + Vector3.new(0, hum.HipHeight + root.Size.Y / 2, 0)) * CFrame.Angles(0, math.pi, 0))
	return true
end

local function linePart()
	local ok, lines = pcall(ScopeReach.lines)
	return ok and lines and lines[1] or nil
end

local function onLine()
	local line = linePart()
	local c, _, root = char()
	if not (line and root) then return false end
	local rel = line.CFrame:PointToObjectSpace(root.Position)
	return math.abs(rel.X) <= line.Size.X / 2 - 2 and math.abs(rel.Z) <= line.Size.Z / 2 and rel.Y > -1 and rel.Y < 8
end

local function goLine()
	local line = linePart()
	local _, _, root = char()
	if not (line and root) then return false end
	local rel = line.CFrame:PointToObjectSpace(root.Position)
	local x = math.clamp(rel.X, -(line.Size.X / 2 - 6), line.Size.X / 2 - 6)
	local spot = line.CFrame:PointToWorldSpace(Vector3.new(x, line.Size.Y / 2, 0))
	return standAt(spot)
end

local function afkZone()
	local s = workspace:FindFirstChild("AfkStations")
	s = s and s:FindFirstChild(tostring(plr.UserId))
	return s and s:FindFirstChild("Zone")
end

local function leaveAfk()
	if not plr:GetAttribute("AfkTraining") then return end
	pcall(function() R.AfkLeave:FireServer() end)
	local t0 = os.clock()
	while plr:GetAttribute("AfkTraining") and os.clock() - t0 < 3 do task.wait(0.1) end
end

local function goAfk()
	if plr:GetAttribute("AfkTraining") then return true end
	local z = afkZone()
	if not z then return false end
	standAt(z:GetPivot().Position)
	local t0 = os.clock()
	while not plr:GetAttribute("AfkTraining") and os.clock() - t0 < 3 do task.wait(0.1) end
	return plr:GetAttribute("AfkTraining") == true
end

-- ------------------------------------------------------------------ targets
local skipUntil = {}   -- herdId -> time
local function unlockedSet()
	local s = {}
	for name in tostring(plr:GetAttribute("UnlockedAnimals") or ""):gmatch("[^,]+") do s[name] = true end
	return s
end

local function animalValue(name)
	local ok, stage = pcall(Eggs.stageOf, name)
	stage = ok and tonumber(stage) or nil
	return stage and tonumber(Eggs.StageCash[stage]) or 0
end

local function pickTarget()
	local view = workspace:FindFirstChild("HerdView")
	if not view then return nil end
	local have = e.target == "new" and unlockedSet() or nil
	local now = os.clock()
	local best, bestScore
	for _, m in ipairs(view:GetChildren()) do
		local id = m:GetAttribute("HerdId")
		if id and (skipUntil[id] or 0) < now and m.Parent then
			local okP, piv = pcall(m.GetPivot, m)
			local z = okP and piv.Position.Z
			local okS, can = pcall(ScopeReach.canShoot, plr, z)
			if z and okS and can then
				local score
				if e.target == "near" then
					score = -z
				else
					score = animalValue(m.Name) * 1000 + z
					if have and not have[m.Name] then score = score + 1e30 end
				end
				if not bestScore or score > bestScore then best, bestScore = m, score end
			end
		end
	end
	return best
end

-- ------------------------------------------------------------------ server replies
local lineRefusedAt = 0
local eventPauseUntil = 0
-- After each own catch the server locks shooting for the length of the catch cutscene (Herd.killLockFor,
-- 5-12 s by egg size). Shooting inside it only earns "Wait a moment!" toasts, so the loop waits it out.
local lockUntil, lockEnd = 0, -100
local pendingId, reply = nil, nil
-- the estimate below runs a little short on some catches; every "Wait" right after a lock ends stretches it
getgenv().__SFALOCKX = getgenv().__SFALOCKX or 0.6
local function killLock(scale, mutation, mystery)
	local ok, t = pcall(Herd.killLockFor, false, 0, false, tonumber(scale) or 1, mutation, mystery == true)
	return (ok and tonumber(t)) or 6
end
local conns = {}
table.insert(conns, R.HerdKill.OnClientEvent:Connect(function(herdId, userId, name, scale, mutation, mystery)
	if tonumber(userId) == plr.UserId then
		st.kills = st.kills + 1
		st.lastKill = tostring(name) .. (type(mutation) == "string" and (" (" .. mutation .. ")") or "")
		lockUntil = os.clock() + killLock(scale, mutation, mystery) + getgenv().__SFALOCKX
		lockEnd = lockUntil
		reply = "kill"
	end
	if herdId then skipUntil[herdId] = os.clock() + 30 end
	if herdId ~= nil and herdId == pendingId and not reply then reply = "gone" end
end))
table.insert(conns, R.HerdRefused.OnClientEvent:Connect(function(herdId, why)
	st.refused = st.refused + 1
	st.lastRefuse = tostring(why)
	if herdId then skipUntil[herdId] = os.clock() + (why == "Wait" and 1 or 8) end
	if why == "Line" then lineRefusedAt = os.clock() end
	if why == "Wait" then
		if os.clock() - lockEnd < 3 then getgenv().__SFALOCKX = math.min(getgenv().__SFALOCKX + 0.5, 5) end
		lockUntil = math.max(lockUntil, os.clock() + 0.8)
	end
	if why == "Event" then eventPauseUntil = os.clock() + 15 end
	reply = tostring(why)
end))

-- Point the game's own scope at the animal before the shot, so the view follows what is being shot.
local Scope
pcall(function() Scope = require(plr:WaitForChild("PlayerScripts"):WaitForChild("Client"):WaitForChild("Scope")) end)
local function aimAt(m)
	pcall(function()
		if not (Scope and Scope.isActive()) then return end
		local S = getupvalues(Scope.isActive)[1]
		if type(S) ~= "table" or not S.head or type(S.centerYaw) ~= "number" then return end
		local dir = (m:GetPivot().Position - S.head.Position).Unit
		local yaw = math.atan2(-dir.X, -dir.Z)
		while yaw - S.centerYaw > math.pi do yaw = yaw - 2 * math.pi end
		while yaw - S.centerYaw < -math.pi do yaw = yaw + 2 * math.pi end
		S.yaw = yaw
		S.pitch = math.asin(math.clamp(dir.Y, -1, 1))
	end)
end

-- ------------------------------------------------------------------ snipe loop
local shotGap = (tonumber(Herd.ShotCooldown) or 0.3) + 0.08
local counter = 1000
task.spawn(function()
	local wasSniping = false
	while alive() do
		local ok, err = pcall(function()
			if not e.snipe then
				if wasSniping then
					wasSniping = false
					if e.idle == "afk" then st.act = "กลับ AFK station" goAfk() end
				end
				st.act = plr:GetAttribute("AfkTraining") and "อยู่ AFK station" or "-"
				task.wait(0.5)
				return
			end
			if not wasSniping then st.snipeStart, st.snipeKills0 = os.clock(), st.kills end
			wasSniping = true
			if not char() then st.act = "รอเกิดใหม่" task.wait(1) return end
			if os.clock() < eventPauseUntil then st.act = "อีเวนต์ห้ามจับ รอ" task.wait(1) return end
			leaveAfk()
			if not onLine() or os.clock() - lineRefusedAt < 1 then
				st.act = "ไปที่เส้นยิง"
				goLine()
				lineRefusedAt = 0
				task.wait(0.6)
				return
			end
			if os.clock() < lockUntil then
				st.act = ("จับได้แล้ว รอเกมปลดล็อกปืน %.0f วิ"):format(lockUntil - os.clock())
				task.wait(0.2)
				return
			end
			local m = pickTarget()
			if not m then st.act = "รอสัตว์ในระยะ" task.wait(0.4) return end
			local id = m:GetAttribute("HerdId")
			st.act = ("เล็ง %s"):format(m.Name)
			aimAt(m)
			task.wait(0.15)
			if not m.Parent then return end
			counter = counter + 1
			pendingId, reply = id, nil
			R.HerdShoot:FireServer(id, e.lucky == true, counter)
			st.shots = st.shots + 1
			st.act = ("ยิง %s"):format(m.Name)
			skipUntil[id] = os.clock() + 2
			local t0 = os.clock()
			while not reply and os.clock() - t0 < 1.5 and alive() do task.wait(0.05) end
			pendingId = nil
			task.wait(math.max(0, shotGap - (os.clock() - t0)))
		end)
		if not ok then st.err = tostring(err) task.wait(1) end
	end
end)

-- ------------------------------------------------------------------ pets / claims / upgrades
task.spawn(function()
	local lastEquip, lastOffline, lastTrail, lastUp, lastGun = 0, 0, 0, 0, 0
	while alive() do
		local now = os.clock()
		if e.equipBest and now - lastEquip > 20 then
			lastEquip = now
			pcall(function() R.EggAction:FireServer("EquipBest") end)
			st.equip = st.equip + 1
		end
		if e.offline and now - lastOffline > 300 then
			lastOffline = now
			pcall(function() R.OfflineEarnings:FireServer("claim") end)
			st.offline = os.date("%H:%M")
		end
		if e.trails and now - lastTrail > 60 then
			lastTrail = now
			local claimed = {}
			for n in tostring(plr:GetAttribute("ClaimedTrails") or ""):gmatch("[^,]+") do claimed[n] = true end
			for _, s in ipairs(workspace:WaitForChild("Stages"):GetChildren()) do
				if s.Name:match("^Stage%d+$") and not claimed[s.Name] then
					pcall(function() R.ClaimTrail:FireServer(s.Name) end)
					task.wait(0.15)
				end
			end
			st.trails = st.trails + 1
		end
		if (e.afkUpgrade or e.farmUpgrade) and now - lastUp > 5 then
			lastUp = now
			if e.afkUpgrade then
				local lvl = tonumber(plr:GetAttribute(AfkStation.LevelAttribute or "AfkTargetLevel")) or 0
				local nxt = AfkStation.Levels[lvl + 1]
				if nxt and money() >= (tonumber(nxt.Price) or math.huge) then
					pcall(function() R.AfkUpgrade:FireServer() end)
					st.upgrades = st.upgrades + 1
					st.upLast = ("AFK station → %s (%s)"):format(tostring(nxt.Name), short(nxt.Price))
				end
			end
			if e.farmUpgrade then
				local lvl = tonumber(plr:GetAttribute("FarmLevel")) or 0
				local price = Farm.Prices[lvl + 1]
				if price and money() >= price then
					pcall(function() R.FarmUpgrade:FireServer() end)
					st.upgrades = st.upgrades + 1
					st.upLast = ("ฟาร์ม → Lv %d (%s)"):format(lvl + 1, short(price))
				end
			end
		end
		if e.gunBuy and now - lastGun > 10 then
			lastGun = now
			local owned = {}
			for n in tostring(plr:GetAttribute("OwnedGuns") or ""):gmatch("%d+") do owned[tonumber(n)] = true end
			local nextGun
			for _, g in ipairs(GunShop.Guns) do
				local id, price = tonumber(g[1]), tonumber(g[4])
				if id and price and not owned[id] then nextGun = {id = id, name = g[2], price = price} break end
			end
			local pad = CollectionService:GetTagged("GunShopPad")[1]
			if nextGun and pad and money() >= nextGun.price then
				local wasSnipe = e.snipe
				e.snipe = false   -- the snipe loop pauses while we walk to the shop
				task.wait(0.5)
				leaveAfk()
				local back = select(3, char())
				back = back and back.Position
				standAt(pad:IsA("BasePart") and pad.Position or pad:GetPivot().Position)
				task.wait(0.8)
				pcall(function() R.GunShopBuy:FireServer(nextGun.id) end)
				task.wait(1)
				pcall(function() R.GunShopEquip:FireServer(nextGun.id) end)
				task.wait(0.5)
				st.guns = st.guns + 1
				st.gunLast = ("%s (%s)"):format(tostring(nextGun.name), short(nextGun.price))
				if back then standAt(back) end
				e.snipe = wasSnipe
			end
		end
		task.wait(1)
	end
end)

-- Training tap: the AFK station pops a purple hand button (PlayerGui.AfkStation > Tap) every few seconds;
-- tapping it fires AfkBoost and doubles training speed briefly. Pressed through the button's own handler.
local function pressButton(btn)
	if firesignal then
		pcall(firesignal, btn.Activated)
	elseif getconnections then
		for _, c in ipairs(getconnections(btn.Activated)) do pcall(function() c:Fire() end) end
	end
end
local tapped = setmetatable({}, {__mode = "k"})
task.spawn(function()
	while alive() do
		if e.afkTap and plr:GetAttribute("AfkTraining") then
			local gui = plr:FindFirstChildOfClass("PlayerGui")
			gui = gui and gui:FindFirstChild("AfkStation")
			if gui then
				for _, tap in ipairs(gui:GetChildren()) do
					if tap.Name == "Tap" then
						for _, b in ipairs(tap:GetDescendants()) do
							if b:IsA("GuiButton") and b.Active and not tapped[b] then
								tapped[b] = true
								task.delay(0.2 + math.random() * 0.3, function()
									if b.Parent and alive() and e.afkTap then
										pressButton(b)
										st.taps = (st.taps or 0) + 1
									end
								end)
							end
						end
					end
				end
			end
		end
		task.wait(0.15)
	end
end)

local idleConn
task.spawn(function()
	while alive() do
		if e.antiAfk and not idleConn then
			idleConn = plr.Idled:Connect(function()
				pcall(function() VirtualUser:CaptureController() VirtualUser:ClickButton2(Vector2.new()) end)
			end)
		elseif not e.antiAfk and idleConn then
			idleConn:Disconnect() idleConn = nil
		end
		task.wait(1)
	end
	for _, c in ipairs(conns) do pcall(function() c:Disconnect() end) end
	pcall(function() if idleConn then idleConn:Disconnect() end end)
end)

-- ------------------------------------------------------------------ UI
restoreCaps()
local okL, Lib = pcall(function()
	local src = getgenv().__TS_MACLIB or game:HttpGet("https://github.com/biggaboy212/Maclib/releases/latest/download/maclib.txt")
	return loadstring(src)()
end)
if not okL or not Lib then warn("[SnipeForAnimals] MacLib failed: " .. tostring(Lib)) return end
if not alive() then return end
restoreCaps()
local Win = Lib:Window({Title = "Snipe For Animals", Subtitle = "Auto Snipe + Pets + Upgrades", DragStyle = 1, ShowUserInfo = true, AcrylicBlur = false})
getgenv().__SFAW = Win
local TG = Win:TabGroup()
local Main = TG:Tab({Name = "Farm", Image = "rbxassetid://10723346959"})
local Up = TG:Tab({Name = "Upgrade", Image = "rbxassetid://10723346959"})
local Settings = TG:Tab({Name = "Settings", Image = "rbxassetid://10734950309"})
local function toggle(sec, name, key, flag)
	sec:Toggle({Name = name, Default = e[key], Callback = function(v) e[key] = v; sv() end}, flag)
end
local function dropdown(sec, name, key, flag, opts)
	local labels, byLabel, def = {}, {}, 1
	for i, o in ipairs(opts) do labels[i] = o[1]; byLabel[o[1]] = o[2]; if o[2] == e[key] then def = i end end
	restoreCaps()
	sec:Dropdown({Name = name, Multi = false, Required = true, Options = labels, Default = def, Callback = function(v)
		if type(v) == "table" then
			for k, on in pairs(v) do if type(k) == "number" and type(on) == "string" then v = on break elseif on == true then v = k break end end
		end
		if byLabel[v] ~= nil then e[key] = byLabel[v]; sv() end
	end}, flag)
end

local ML = Main:Section({Side = "Left"})
ML:Header({Text = "Auto Snipe"})
toggle(ML, "Auto Snipe (ยืนที่เส้นแล้วยิงสัตว์ในระยะ)", "snipe", "SFASnipe")
dropdown(ML, "ยิงตัวไหนก่อน", "target", "SFATarget", {
	{"ตัวที่ยังไม่มีใน Index ก่อน → แพงสุด", "new"},
	{"แพงสุด (ด่านไกล)", "value"},
	{"ใกล้สุด", "near"},
})
dropdown(ML, "ตอนปิด Auto Snipe", "idle", "SFAIdle", {{"ยืนอยู่ที่เดิม", "stay"}, {"กลับเข้า AFK station (ฝึก Range)", "afk"}})
toggle(ML, "ใช้ Lucky Snipe ตอนยิง (ใช้ของที่มี)", "lucky", "SFALucky")
ML:Header({Text = "AFK station (ฝึก Range)"})
toggle(ML, "Auto กดปุ่มมือตอน train (x2 ความเร็ว)", "afkTap", "SFATap")
ML:Header({Text = "สัตว์"})
toggle(ML, "Auto Equip Best (ใส่สัตว์ที่ดีสุดลงฟาร์ม ทุก 20 วิ)", "equipBest", "SFAEquip")
ML:Header({Text = "เคลมฟรี"})
toggle(ML, "Auto Claim Offline Earnings", "offline", "SFAOffline")
toggle(ML, "Auto Claim Trail (รางวัล Index แต่ละด่าน)", "trails", "SFATrails")
ML:Label({Text = "ยิงตามคูลดาวน์ของเกม (0.3 วิ) เฉพาะตัวที่เกมบอกว่าอยู่ในระยะ\nตอนยิงต้องออกจาก AFK station มายืนที่เส้นยิง (เกมบังคับ)\nAFK station = ฝึก Range ให้ยิงได้ไกลขึ้น · Auto Snipe = จับสัตว์มาหาเงิน"})
local MR = Main:Section({Side = "Right"})
MR:Header({Text = "สถานะ"})
local stLbl = MR:Label({Text = "-"})

local UL = Up:Section({Side = "Left"})
UL:Header({Text = "ใช้เงินในเกม (ปิดไว้ทั้งหมด)"})
toggle(UL, "Auto อัป AFK station (เงินพอแล้วอัป)", "afkUpgrade", "SFAAfkUp")
toggle(UL, "Auto อัปฟาร์ม (เพิ่มช่องใส่สัตว์)", "farmUpgrade", "SFAFarmUp")
toggle(UL, "Auto ซื้อปืนถัดไป + ใส่ (วาร์ปไปร้านแล้วกลับ)", "gunBuy", "SFAGun")
UL:Label({Text = "ใช้เงิน Money ในเกมเท่านั้น ไม่แตะ Robux"})
local UR = Up:Section({Side = "Right"})
UR:Header({Text = "สถานะ"})
local upLbl = UR:Label({Text = "-"})

local S = Settings:Section({Side = "Left"})
S:Header({Text = "ทั่วไป"})
pcall(function() S:Keybind({Name = "ซ่อน / โชว์หน้าต่าง", Default = Enum.KeyCode.RightShift, onBinded = function(k) pcall(function() Win:SetKeybind(k) end) end}, "SFAKey") end)
toggle(S, "Anti-AFK (กันเตะ 20 นาที)", "antiAfk", "SFAAfk")
S:Label({Text = "ตั้งค่าเซฟที่: " .. SF})
pcall(function() Win:SetKeybind(Enum.KeyCode.RightShift) end)
pcall(function() Main:Select() end)

task.spawn(function()
	while alive() do
		pcall(function()
			stLbl:UpdateName(("กำลังทำ: %s\n\nยิงไป %d นัด · จับได้ %d ตัว (%s ตัว/นาที)\nล่าสุด: %s\nโดนปฏิเสธ %d ครั้ง (ล่าสุด: %s)\n\nกดปุ่มมือตอน train: %d ครั้ง\nEquip Best: %d ครั้ง · Trail: %d รอบ · Offline: %s\nเงิน: %s%s"):format(
				st.act, st.shots, st.kills,
				(e.snipe and st.snipeStart and os.clock() - st.snipeStart > 20) and ("%.1f"):format((st.kills - st.snipeKills0) / ((os.clock() - st.snipeStart) / 60)) or "-",
				st.lastKill, st.refused, st.lastRefuse, st.taps or 0, st.equip, st.trails, st.offline,
				short(money()), st.err ~= "-" and ("\nผิดพลาด: " .. st.err) or ""))
			local lvl = tonumber(plr:GetAttribute("AfkTargetLevel")) or 0
			local nxt = AfkStation.Levels[lvl + 1]
			local flv = tonumber(plr:GetAttribute("FarmLevel")) or 0
			upLbl:UpdateName(("เงิน: %s\nAFK station Lv %d → ถัดไป %s\nฟาร์ม Lv %d → ถัดไป %s\n\nอัปไปแล้ว %d ครั้ง · ล่าสุด: %s\nซื้อปืน %d กระบอก · ล่าสุด: %s"):format(
				short(money()), lvl, nxt and short(nxt.Price) or "สุดแล้ว", flv, Farm.Prices[flv + 1] and short(Farm.Prices[flv + 1]) or "สุดแล้ว",
				st.upgrades, st.upLast, st.guns, st.gunLast))
		end)
		task.wait(1)
	end
end)
