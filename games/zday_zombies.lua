-- [🎅] Operation Z-Day: Zombies (HQ place 137591092988284, missions place 83114359505103, universe 10774046818)
-- Gym (auto click / auto rebirth), Auto Shoot (lock nearest zombie inside the gun's own range, game fire rate),
-- Auto upgrade pick, Auto Replay / Continue, Auto start mission, Auto claim daily + challenges. MacLib, RightShift.
--
-- How the game works (read from the client 2026-12-26, v104):
--   Gym: remote Gym. Character attribute "Curling" = standing on a weight station. Gym:FireServer("Click") while
--     curling, client caps it at Strength.Clicks (6) per rolling second. Gym:FireServer("Rebirth") when
--     StrengthLevel >= RebirthAt and Strength.canRebirth(Rebirths). The client fires Gym "Rejoin" after
--     Strength.AfkRejoin (1080 s) without input: Gym.update upvalue #19 holds the last-input clock.
--   Shooting: WeaponController.fireOnce aims with CameraController.aimCFrame. CameraController.face(dir, pitch)
--     sets the yaw/pitch the camera builds aimCFrame from. WeaponController.autoFire = true makes the game's own
--     fire loop shoot at the gun's own rate (that's what the phone aim assist flips). ZombieRenderer.targets(t) lists
--     live zombie records {id, position, body.parts.Head, cfg, thrall}; ZombieRenderer.identify(part) -> record.
--   Upgrades.choose(key): pick from the open cache (state = upvalue 1 of choose: {id, choices, only, armed}),
--     choices[key] = {name, rarity, rerollable}. Rarity order in Config.Upgrades.Rarities (Common 1 .. Legendary 4).
--   Mission end: results screen button "Replay" -> Remotes.Replay:FireServer(). Rest screen -> Remotes.Continue.
--   Start: Remotes.Play:FireServer("Solo"|"Queue", missionKey, difficulty) (Gauntlet = difficulty 1).
--   Rewards: Remotes.Rewards:FireServer("Claim") when attr DailyReady; ("Quest", kind, index) for attr Challenges
--     entries [id, progress, done, claimed] of kinds Daily / Weekly / Vault.

getgenv().__ZDZ = (getgenv().__ZDZ or 0) + 1
local G = getgenv().__ZDZ
pcall(function() if getgenv().__ZDZW then getgenv().__ZDZW:Unload() end end)
local function alive() return getgenv().__ZDZ == G end

local setIdentity = setthreadidentity or set_thread_identity or setidentity or setthreadcontext
local function restoreCaps() pcall(function() if setIdentity then setIdentity(8) end end) end

local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local HS = game:GetService("HttpService")
local RunService = game:GetService("RunService")
local plr = Players.LocalPlayer

local HQ_PLACE, MISSION_PLACE = 137591092988284, 83114359505103
local Client = plr:WaitForChild("PlayerScripts"):WaitForChild("Client")
local Remotes = RS:WaitForChild("Remotes")
local Config = RS:WaitForChild("Shared"):WaitForChild("Config")
local function req(name)
	local m = Client:WaitForChild(name, 20)
	if not m then return nil end
	local ok, r = pcall(require, m)
	return ok and r or nil
end
local CC = req("CameraController")
local WC = req("WeaponController")
local ZR = req("ZombieRenderer")
local Upg = req("Upgrades")
local Gym = req("Gym")
local StrengthCfg = require(Config.Strength)
local UpgCfg = require(Config.Upgrades)
local Missions = require(Config.Missions)
local Difficulty = require(Config.Difficulty)
restoreCaps()

local inHQ = game.PlaceId == HQ_PLACE
local inMission = game.PlaceId == MISSION_PLACE
-- raids muster AND play on the HQ place: once ZY_RaidStage leaves "Muster" this server is a mission
local function refreshWhere()
	local st = workspace:GetAttribute("ZY_RaidStage")
	local raidLive = game.PlaceId == HQ_PLACE and st ~= nil and st ~= "Muster"
	inMission = game.PlaceId == MISSION_PLACE or raidLive
	inHQ = game.PlaceId == HQ_PLACE and not raidLive
end
refreshWhere()
workspace:GetAttributeChangedSignal("ZY_RaidStage"):Connect(refreshWhere)

-- ------------------------------------------------------------------ settings
local SF = ("ZDayZombies/state_%d.json"):format(plr.UserId)
local DEFAULTS = {
	gymClick = false, gymRebirth = false, gymShake = false, gymRush = false,
	shootOn = false, aimPart = "Head", shootRange = 300, shootBoss = true,
	reloadOn = false, reloadEarly = false, useQ = false, useE = false, useG = false,
	pickOn = false, replayOn = false, continueOn = false, presentOn = false, supplyOn = false,
	allOn = false, objOn = false, cacheOn = false, objMove = "Walk",
	chaseOn = false, chaseRadius = 90, pickMove = "Walk", aimTurn = 300,
	startOn = false, startMission = "Oilfield", startDiff = 1, startMode = "Solo",
	raidStart = false, raidLeave = false, raidJoin = false, raidDiff = 4, raidPick = "Event",
	raidHop = false, raidMin = 10, raidHopWait = 30,
	claimOn = false, antiAfk = false, dodgeOn = false, dodgeSprint = true, dodgeMelee = true, autoRelock = true,
}
local e = {}
pcall(function() if isfile and isfile(SF) then local t = HS:JSONDecode(readfile(SF)); if type(t) == "table" then e = t end end end)
for k, v in pairs(DEFAULTS) do if e[k] == nil then e[k] = v end end
local function sv()
	pcall(function()
		if makefolder and not isfolder("ZDayZombies") then makefolder("ZDayZombies") end
		writefile(SF, HS:JSONEncode(e))
	end)
end

local conns = {}
-- Alt is the game's FREE MOUSE key, so Alt+Tab (or alt-tabbing back) leaves CameraController.unlocked on, and the
-- WeaponController refuses to fire and drops ADS while the mouse is free. Track window focus so the shooter can
-- re-lock it when the toggle came from leaving / returning to the window (a deliberate Alt inside the game stays).
local winFocus = {lost = false, backAt = 0, moved = os.clock()}
pcall(function()
	local UIS0 = game:GetService("UserInputService")
	conns[#conns + 1] = UIS0.InputChanged:Connect(function(i)
		if i.UserInputType == Enum.UserInputType.MouseMovement then winFocus.moved = os.clock() end
	end)
	conns[#conns + 1] = UIS0.WindowFocusReleased:Connect(function() winFocus.lost = true end)
	conns[#conns + 1] = UIS0.WindowFocused:Connect(function() winFocus.lost = false; winFocus.backAt = os.clock() end)
end)
-- master switch: "do everything in a mission" turns every mission feature on without touching the per-feature saves
local function allOn(k) return e[k] or (e.allOn and inMission) end
local function fire(name, ...)
	local r = Remotes:FindFirstChild(name)
	if r then r:FireServer(...) return true end
	return false
end
local function push(log, line)
	table.insert(log, 1, os.date("%H:%M:%S ") .. line)
	while #log > 8 do table.remove(log) end
end
local function char() return plr.Character end
local function hum() local c = char(); return c and c:FindFirstChildOfClass("Humanoid") end
local function attr(n) return plr:GetAttribute(n) end
local function shown(gui)
	if not gui or not gui:IsA("GuiObject") or not gui.Visible then return false end
	local p = gui.Parent
	while p and not p:IsA("ScreenGui") do
		if p:IsA("GuiObject") and not p.Visible then return false end
		p = p.Parent
	end
	return p == nil or p.Enabled
end

local gst = {clicks = 0, rebirths = 0, lastReb = 0, status = "ปิดอยู่", log = {}}
local ast = {status = "ปิดอยู่", target = nil, dist = 0, setFire = false, locks = 0, skip = {}}
local mst = {picks = 0, replays = 0, continues = 0, starts = 0, lastStart = 0, lastReplay = 0, lastCont = 0, log = {}}
local rst = {claims = 0, tried = {}, log = {}}
getgenv().__ZDZDBG = {e = e, gst = gst, ast = ast, mst = mst, rst = rst}

-- ------------------------------------------------------------------ gym
local function strengthLevel() return attr("StrengthLevel") or 0 end
local function rebirthAt() return attr("RebirthAt") or StrengthCfg.First or 10 end
local function canRebirth()
	local ok, r = pcall(StrengthCfg.canRebirth, attr("Rebirths") or 0)
	return strengthLevel() >= rebirthAt() and ok and r
end
local function curling() local c = char(); return c and c:GetAttribute("Curling") == true end

-- the game's own click handler (Gym.onInput): it fires the same "Click" remote but also feeds the click meter
-- (the white bar turns yellow) and its local rate window, so going through it looks exactly like a real click
local gymInput
local function findGymInput()
	if gymInput then return gymInput end
	if not getgc then return nil end
	for _, f in ipairs(getgc(false)) do
		if type(f) == "function" and islclosure(f) and debug.info(f, "n") == "onInput" and tostring(debug.info(f, "s")):find("Gym") then
			gymInput = f
			break
		end
	end
	return gymInput
end
local FAKE_CLICK = {UserInputType = Enum.UserInputType.MouseButton1, KeyCode = Enum.KeyCode.Unknown}
local function gymClick()
	local f = findGymInput()
	if f and pcall(f, FAKE_CLICK, false) then return end
	fire("Gym", "Click")
end

task.spawn(function()
	-- the server counts at most Strength.Clicks per rolling second (measured: 15/s gave the same curls as 5.5/s),
	-- so fill that window exactly like the game's own click handler and no more
	local cap = tonumber(StrengthCfg.Clicks) or 6
	local stamps = {}
	while alive() do
		if e.gymClick and curling() then
			gst.status = "กำลังกดฝึก (" .. cap .. " ครั้ง/วิ เต็มลิมิตเกม)"
			local now = os.clock()
			while stamps[1] and now - stamps[1] > 1.03 do table.remove(stamps, 1) end
			if #stamps < cap then
				stamps[#stamps + 1] = now
				gymClick()
				gst.clicks += 1
				task.wait()
			else
				task.wait(math.max(0, 1.03 - (now - stamps[1])))
			end
		else
			gst.status = e.gymClick and "รอยืนบนที่ยกเวท" or "ปิดอยู่"
			task.wait(0.3)
		end
	end
end)

-- strength stops counting once the level hits RebirthAt ("STRENGTH MAXED"), so every second spent there is lost:
-- rebirth the moment it opens, then wait only until the Rebirths attribute moves (not a fixed cooldown)
task.spawn(function()
	while alive() do
		if e.gymRebirth and canRebirth() and os.clock() - gst.lastReb > 0.6 then
			local before = attr("Rebirths") or 0
			gst.lastReb = os.clock()
			fire("Gym", "Rebirth")
			local t0 = os.clock()
			while alive() and (attr("Rebirths") or 0) == before and os.clock() - t0 < 2.5 do task.wait() end
			if (attr("Rebirths") or 0) ~= before then
				gst.rebirths += 1
				push(gst.log, ("Rebirth %d (ใช้ %.2f วิ)"):format(attr("Rebirths") or 0, os.clock() - t0))
			end
		end
		task.wait(0.05)
	end
end)

-- protein / energy shakes (drop in missions): drink when the gym boost of that kind has run out
local GymBoostsCfg = nil
pcall(function() GymBoostsCfg = require(Config.GymBoosts) end)
task.spawn(function()
	while alive() do
		if e.gymShake and GymBoostsCfg and curling() then
			pcall(function()
				local fit = HS:JSONDecode(attr("Fit") or "{}")
				local shakes = type(fit.Shakes) == "table" and fit.Shakes or {}
				local now = workspace:GetServerTimeNow()
				for _, kind in ipairs(GymBoostsCfg.ShakeOrder or {}) do
					local have = tonumber(shakes[kind]) or 0
					local okL, left = pcall(GymBoostsCfg.shakeLeft, plr, kind, now)
					if have > 0 and (not okL or (tonumber(left) or 0) <= 0) and os.clock() - (gst["drank" .. kind] or 0) > 10 then
						gst["drank" .. kind] = os.clock()
						fire("FreeBoosts", "Drink", kind)
						push(gst.log, "ดื่ม " .. kind)
					end
				end
			end)
		end
		task.wait(2)
	end
end)

-- STRENGTH RUSH: +10x strength for 10 minutes, free once an hour for members of the game's group. "ClaimRush" is
-- the free claim only (the paid one goes through a Robux prompt this script never opens). Claimed while curling, so
-- the ten minutes are never spent standing around.
local RobuxCfg = nil
pcall(function() RobuxCfg = require(Config.Robux) end)
local function rushState()
	if not (RobuxCfg and RobuxCfg.rushLeft and RobuxCfg.freeIn) then return nil end
	local okO, on = pcall(RobuxCfg.rushOn)
	if okO and not on then return nil end
	local okL, left = pcall(RobuxCfg.rushLeft, plr)
	local okF, wait = pcall(RobuxCfg.freeIn, plr)
	if not (okL and okF) then return nil end
	return tonumber(left) or 0, tonumber(wait) or 0
end
local function rushText()
	local left, wait = rushState()
	if not left then return "ไม่เปิดในเซิร์ฟนี้" end
	if left > 0 then return ("กำลังทำงาน เหลือ %d:%02d"):format(left // 60, left % 60) end
	if wait > 0 then return ("รับฟรีได้ในอีก %d:%02d"):format(wait // 60, wait % 60) end
	if attr("InGroup") == false then return "ต้องเข้ากลุ่มของเกมก่อนถึงรับได้" end
	return curling() and "พร้อมรับ" or "พร้อมรับ (รอเริ่มยกเวท)"
end
task.spawn(function()
	while alive() do
		if e.gymRush and curling() and attr("InGroup") ~= false then
			local left, wait = rushState()
			if left and left <= 0 and wait <= 0 and os.clock() - (gst.rushAt or -99) > 30 then
				gst.rushAt = os.clock()
				fire("Robux", "ClaimRush")
				local t0 = os.clock()
				while alive() and (rushState() or 0) <= 0 and os.clock() - t0 < 5 do task.wait(0.1) end
				if (rushState() or 0) > 0 then
					gst.rushes = (gst.rushes or 0) + 1
					push(gst.log, "รับ Strength Rush +10x แล้ว")
				end
			end
		end
		task.wait(1)
	end
end)

-- keeps the gym's own "AFK -> rejoin" timer fresh (Gym.update upvalue 19 = last input clock)
local function touchGymClock()
	if not Gym or not Gym.update then return end
	pcall(function()
		local v = debug.getupvalue(Gym.update, 19)
		if type(v) == "number" and v <= os.clock() + 1 then debug.setupvalue(Gym.update, 19, os.clock()) end
	end)
end

-- ------------------------------------------------------------------ auto shoot
local rayParams = RaycastParams.new()
rayParams.FilterType = Enum.RaycastFilterType.Exclude
rayParams.CollisionGroup = "Bullets"
local recs = {}

local function weaponRange()
	local ok, w = pcall(WC.weapon)
	if not ok or type(w) ~= "table" then return nil, nil end
	return tonumber(w.Range) or 300, w
end
local function canShoot()
	if not (CC and WC and ZR) then return false end
	if CC.lobby or CC.free or CC.scene ~= nil or CC.photo or CC.picking then return false end
	if WC.blocked or WC.readying or WC.sheathed then return false end
	local okA, able = pcall(WC.able)
	if okA and not able then return false end
	local h = hum()
	return h and h.Health > 0
end
-- candidate points per zombie, preferred first: half-hidden zombies (head behind a rock, legs behind a wall)
-- still get shot through whichever part is in sight
-- radius of the real head part (0.72-0.88 on raid zombies; the old 0.55 guess sent a fifth of the shots to the chest)
local function headRadius(r)
	local hd = r.body and r.body.parts and r.body.parts.Head
	if hd then return math.min(hd.Size.X, hd.Size.Y) * 0.5 end
	return 0.55 * (tonumber(r.cfg and r.cfg.HeadScale) or 1) * (tonumber(r.cfg and r.cfg.Scale) or 1)
end
local function aimPoints(r, dist)
	local parts = r.body and r.body.parts
	local scale = r.cfg and r.cfg.Scale or 1
	local head = parts and parts.Head and parts.Head.Position or (r.position + Vector3.new(0, 3.2 * scale, 0))
	local chest = r.position + Vector3.new(0, 2 * scale, 0)
	local low = r.position + Vector3.new(0, 0.8 * scale, 0)
	-- a headshot is only x1.3 (HeadMul) and a miss is x0, so go for the head only when the gun's current spread
	-- fits inside this zombie's head at this range (radius from its HeadScale); otherwise center mass
	r._headPt = head
	local headR = headRadius(r)
	local sp = math.rad(math.max(ast.spread or 0.3, 0.15))
	if e.aimPart == "Head" and (dist or 0) <= 220 and math.tan(sp) * (dist or 0) <= headR * 1.3 then return {head, chest, low} end
	return {chest, head, low}
end
-- a shot is fine if the first thing it meets is any hostile zombie (the one in front takes the round instead)
local function clearShot(from, point)
	local hit = workspace:Raycast(from, point - from, rayParams)
	if not hit then return true end
	local ok, rec = pcall(ZR.identify, hit.Instance)
	return ok and rec ~= nil and not rec.thrall
end

-- accuracy: the game's spread is (Hip + walking + airborne + per-shot bloom) * 0.5 * (1 - 0.3*crouch) * (1 - ADS).
-- Hold ADS (right mouse) while a target is locked, fire only while the scatter at that range fits the target
-- (otherwise let the bloom recover for up to 0.35 s), and lead moving zombies by the bullet's travel time.
local WeaponsCfg = (function() local ok, m = pcall(require, Config.Weapons) return ok and m or nil end)()
local AimVIM = game:GetService("VirtualInputManager")
local spreadFn
local function findSpreadFn()
	if spreadFn or not (WC and WC.update) then return spreadFn end
	local seen = {}
	local function scan(f, depth)
		if depth > 3 or seen[f] or spreadFn then return end
		seen[f] = true
		for _, v in pairs(debug.getupvalues(f)) do
			if type(v) == "function" and islclosure(v) then
				if debug.info(v, "n") == "currentSpread" then spreadFn = v return end
				scan(v, depth + 1)
			end
		end
	end
	pcall(scan, WC.update, 0)
	return spreadFn
end
-- ADS = WeaponController's onInputBegan upvalue 10 (u119, set by the Aim bind). Set it directly: a simulated right
-- click lands on whatever UI covers the screen center (this window) and the game ignores gameProcessed input.
local adsFn
local function findADS()
	if adsFn then return adsFn end
	for _, c in ipairs(getconnections and getconnections(game:GetService("UserInputService").InputBegan) or {}) do
		local f = c.Function
		if f and islclosure(f) and debug.info(f, "n") == "onInputBegan" then
			local ok, v = pcall(debug.getupvalue, f, 10)
			local ok3, b = pcall(debug.getupvalue, f, 3)
			if ok and type(v) == "boolean" and ok3 and type(b) == "table" and b.word then adsFn = f break end
		end
	end
	return adsFn
end
local function setADS(on, force)
	if not on and not ast.ads then return end
	local f = findADS()
	if f then
		if force or ast.ads ~= on or debug.getupvalue(f, 10) ~= on then pcall(debug.setupvalue, f, 10, on) end
		ast.ads = on
		return
	end
	if ast.ads == on and not force then return end
	ast.ads = on
	local vp = workspace.CurrentCamera.ViewportSize
	pcall(AimVIM.SendMouseButtonEvent, AimVIM, vp.X * 0.5, vp.Y * 0.5, 1, on, game, 0)
end
local lastPos = {}
local function leadPoint(r, p, from, dt)
	local prev = lastPos[r.id]
	local now = os.clock()
	lastPos[r.id] = {pos = r.position, t = now, vel = prev and prev.vel or Vector3.zero}
	if prev and now - prev.t > 1e-3 and now - prev.t < 0.5 then
		local v = (r.position - prev.pos) / (now - prev.t)
		if v.Magnitude < 80 then lastPos[r.id].vel = prev.vel:Lerp(v, 0.35) end
	end
	local speed = 0
	local okW, w = pcall(WC.weapon)
	if WeaponsCfg and okW and type(w) == "table" then
		local okS, sp = pcall(WeaponsCfg.bulletSpeed, w)
		speed = okS and tonumber(sp) or 0
	end
	if speed <= 0 or getgenv().__ZDZnoLead then return p end
	local t = (p - from).Magnitude / speed
	return p + lastPos[r.id].vel * math.min(t, 1.5)
end

local function releaseFire()
	if ast.setFire and WC then WC.autoFire = false end
	ast.setFire = false
	ast.target = nil
	setADS(false)
end

local function aimStep()
	if not allOn("shootOn") or not canShoot() then
		ast.status = allOn("shootOn") and "รอ (ไม่อยู่ในภารกิจ / ถือปืนไม่ได้)" or "ปิดอยู่"
		releaseFire()
		return
	end
	local range = weaponRange()
	if not range then releaseFire() return end
	local from = CC.aimCFrame.Position
	local fx = workspace:FindFirstChild("ZY_Effects")
	rayParams.FilterDescendantsInstances = {workspace.CurrentCamera, fx, char()}
	local okT = pcall(ZR.targets, recs)
	if not okT then releaseFire() return end
	local cands = {}
	for _, r in ipairs(recs) do
		if r.position and not r.thrall and (e.shootBoss or not (r.cfg and r.cfg.Boss)) then
			local d = (r.position - from).Magnitude
			if d > 1 and d <= range + 4 and (ast.skip[r.id] or 0) < os.clock() then cands[#cands + 1] = {r = r, d = d} end
		end
	end
	-- a sniper lasering us goes first
	if ast.lanceTips then
		for _, c in ipairs(cands) do
			for _, l in ipairs(ast.lanceTips) do
				if (c.r.position - l.pos).Magnitude <= 9 then c.p = c.d * 0.05 break end
			end
		end
	end
	-- order by how cheap the shot is: degrees of turn from where the gun points now (turning is the time when
	-- nothing fires), plus distance (small target, damage falloff past 150 studs). Threats jump the queue: a
	-- lancer aiming at us, or anything inside 15 studs.
	local okLk, lookNow = pcall(function() return CC.aimCFrame.LookVector end)
	for _, c in ipairs(cands) do
		local sc = c.r.cfg and tonumber(c.r.cfg.Scale) or 1
		local tp = c.r.position + Vector3.new(0, 2 * sc, 0)
		local turn = okLk and math.deg(math.acos(math.clamp(lookNow:Dot((tp - from).Unit), -1, 1))) or 0
		c.a = turn
		-- ~1 degree of turn costs about as much as 4 studs inside 120; far zombies are small (shots wait for the
		-- crosshair to sit on a sliver) and take falloff damage, so distance past 120 counts heavily
		c.s = turn + c.d * 0.25 + math.max(0, c.d - 120) * 0.6
		if getgenv().__ZDZnearPick then c.s = c.d end
		if c.p then c.s = -2000 + c.p elseif c.d < 15 then c.s = -1000 + c.d end
	end
	table.sort(cands, function(a, b) return a.s < b.s end)
	local best, bestD, bestP
	if ast.target then
		for _, c in ipairs(cands) do
			if c.r.id == ast.target then
				for _, p in ipairs(aimPoints(c.r, c.d)) do
					if (p - from).Magnitude <= range and clearShot(from, p) then best, bestD, bestP = c.r, c.d, p break end
				end
				break
			end
		end
		-- stay on the current target until it dies; leave it only for a threat (lancer / inside 15 studs)
		local first = cands[1]
		if best and first and first.r.id ~= best.id and (first.p or (first.d < 15 and bestD >= 15)) then best = nil end
	end
	for i = 1, best and 0 or math.min(#cands, 25) do
		local c = cands[i]
		for _, p in ipairs(aimPoints(c.r, c.d)) do
			if (p - from).Magnitude <= range and clearShot(from, p) then
				best, bestD, bestP = c.r, c.d, p
				break
			end
		end
		if best then break end
	end
	ast.inRange, ast.hidden = #cands, best and 0 or #cands
	if not best then
		ast.status = #cands > 0 and ("ซอมบี้ในระยะ %d ตัว แต่ถูกบัง (หิน/กำแพง)"):format(#cands) or ("ไม่มีซอมบี้ในระยะ %d"):format(range)
		releaseFire()
		return
	end
	if ast.target ~= best.id then
		ast.locks += 1
		-- human pacing (the server logs AIM): a reaction delay before the first shot on a new target, and a
		-- small personal offset inside the body instead of the exact same point every time
		-- react only when the new target is well off the crosshair (a player fires straight away at one already in it)
		local okL, lk = pcall(function() return CC.aimCFrame.LookVector end)
		local off = okL and math.deg(math.acos(math.clamp(lk:Dot((bestP - from).Unit), -1, 1))) or 90
		ast.lockAt = os.clock()
		ast.react = off < 8 and 0 or (0.1 + math.random() * 0.1)
		ast.off, ast.offNext, ast.prevTY = nil, 0, nil
	end
	ast.target, ast.dist = best.id, bestD
	ast.headShot = e.aimPart == "Head" and best._headPt ~= nil and (bestP - best._headPt).Magnitude < 0.05
	bestP = leadPoint(best, bestP, from)
	local now0 = os.clock()
	if now0 >= (ast.offNext or 0) then
		local sc = best.cfg and tonumber(best.cfg.Scale) or 1
		local function g() return (math.random() + math.random() + math.random() - 1.5) * 0.25 end
		ast.offGoal = Vector3.new(g(), g() * 0.8, g()) * sc * (ast.headShot and 0.35 or 1)
		ast.offNext = now0 + 0.4 + math.random() * 0.5
	end
	ast.off = (ast.off or Vector3.zero):Lerp(ast.offGoal or Vector3.zero, math.clamp((ast.dt or 1 / 60) * 6, 0, 1))
	bestP = bestP + ast.off
	local dir = (bestP - from).Unit
	-- CC.face sets the over-the-shoulder CAMERA angle, but bullets leave along CC.aimCFrame (from the character), so
	-- the two differ by ~1 degree of parallax. Closed loop: read where the gun really points (aimCFrame, updated by
	-- the camera each frame), add the yaw/pitch error onto the camera angles. Turn speed is capped (server logs AIM).
	local look = CC.aimCFrame.LookVector
	local ang = math.acos(math.clamp(look:Dot(dir), -1, 1))
	local dtA = math.clamp(ast.dt or 1 / 60, 0, 0.1)
	local maxA = math.rad(math.clamp(tonumber(e.aimTurn) or 260, 120, 360)) * dtA
	local function yawOf(v) return math.atan2(-v.X, -v.Z) end
	local function pitchOf(v) return math.asin(math.clamp(v.Y, -1, 1)) end
	local dy = yawOf(dir) - yawOf(look)
	dy = (dy + math.pi) % (2 * math.pi) - math.pi
	local dp = pitchOf(dir) - pitchOf(look)
	-- follow the target's own angular motion (feed-forward, so a walking zombie doesn't leave the aim lagging
	-- behind) and ease the remaining error out at ~18x per second; the total turn stays under the cap
	local tY, tP = yawOf(dir), pitchOf(dir)
	local ffY, ffP = 0, 0
	if ast.prevTY then
		ffY = (tY - ast.prevTY + math.pi) % (2 * math.pi) - math.pi
		ffP = tP - ast.prevTP
		if math.abs(ffY) > math.rad(8) or math.abs(ffP) > math.rad(8) then ffY, ffP = 0, 0 end
	end
	ast.prevTY, ast.prevTP = tY, tP
	local kE = ang < math.rad(0.15) and 1 or math.clamp(18 * dtA, 0, 1)
	local sy, sp = ffY + dy * kE, ffP + dp * kE
	local mag = math.sqrt(sy * sy + sp * sp)
	if mag > maxA and mag > 1e-6 then sy, sp = sy * maxA / mag, sp * maxA / mag end
	local okA, cy, cp = pcall(CC.angles)
	if not okA or type(cy) ~= "number" then cy, cp = yawOf(look), pitchOf(look) end
	local ny = cy + sy
	local np = math.clamp((cp or 0) + sp, -1.45, 1.45)
	local camDir = Vector3.new(-math.sin(ny) * math.cos(np), math.sin(np), -math.cos(ny) * math.cos(np))
	pcall(CC.face, camDir, np)
	ast.aimErr = math.deg(ang)
	setADS(not ast.noADS)
	-- fire only when the gun's real direction (last frame's aimCFrame) sits on the target: the allowed error is
	-- the angle the head / body covers at this range
	local scale = best.cfg and tonumber(best.cfg.Scale) or 1
	local headShot = ast.headShot
	local hitR = headShot and headRadius(best) * 0.85 or 1.5 * scale
	local onTarget = ang <= math.max(math.atan(hitR / math.max(bestD, 1)), math.rad(0.3))
	local fireOk = true
	local sf = findSpreadFn()
	if sf then
		local okSp, sp = pcall(sf)
		if okSp and tonumber(sp) then
			ast.spread = sp
			local now = os.clock()
			if sp > 0.4 then
				ast.wideSince = ast.wideSince or now
				if now - ast.wideSince > 0.5 and (ast.adsRetry or 0) < now and not ast.noADS then
					ast.adsRetry = now + 0.8
					setADS(true, true)
				end
			else
				ast.wideSince = nil
			end
			local tol = hitR
			local scatter = math.tan(math.rad(sp)) * bestD
			local now = os.clock()
			if scatter <= tol or (ast.burstUntil or 0) > now then
				ast.holdSince = nil
			else
				ast.holdSince = ast.holdSince or now
				fireOk = now - ast.holdSince > 0.2
				if fireOk then ast.burstUntil, ast.holdSince = now + 0.3, nil end
			end
		end
	end
	local nowF = os.clock()
	local reacted = nowF - (ast.lockAt or 0) >= (ast.react or 0.25)
	if WC.autoFire and onTarget and fireOk and reacted then
		ast.burstStart = ast.burstStart or nowF
		if nowF - ast.burstStart > (ast.burstLen or 1.6) then
			ast.pauseUntil = nowF + 0.08 + math.random() * 0.12
			ast.burstStart, ast.burstLen = nil, 2.5 + math.random() * 2
		end
	elseif not WC.autoFire then
		ast.burstStart = nil
	end
	if (ast.pauseUntil or 0) > nowF then fireOk = false end
	local aimedOn = onTarget
	if not reacted then onTarget = false end
	-- also a deliberate Alt: once the mouse has sat still for 4 s (menu closed / player away) lock it again
	if CC.unlocked and not CC.picking and not CC.free and (winFocus.lost or os.clock() - winFocus.backAt < 1
		or (e.autoRelock ~= false and os.clock() - winFocus.moved > 4)) then
		CC.unlocked = false
		ast.relocks = (ast.relocks or 0) + 1
	end
	WC.autoFire = onTarget and fireOk
	ast.why = not onTarget and "aim" or (not fireOk and "spread" or "fire")
	-- the gun can't come onto this one (camera line blocked next to the shoulder, target behind a ledge): if the
	-- error stops shrinking for 0.35 s, skip it for 2 s and take the next zombie
	if not aimedOn then
		local now = os.clock()
		if ast.stallId ~= best.id or ang < (ast.stallBest or math.huge) - math.rad(0.15) then
			ast.stallId, ast.stallBest, ast.stallAt = best.id, ang, now
		elseif now - ast.stallAt > 0.35 then
			ast.skip[best.id] = now + 2
			ast.stallId = nil
			ast.target = nil
		end
	else
		ast.stallId = nil
	end
	ast.setFire = true
	ast.status = ("ยิง %s ห่าง %d studs · เล็งคลาด %.1f° · กระจาย %.1f°"):format(tostring(best.cfg and best.cfg.Name or best.kind or "ซอมบี้"), math.floor(bestD), ast.aimErr or 0, ast.spread or 0)
	if CC.unlocked then ast.status = "⚠ เมาส์ว่าง (Alt) เกมไม่ให้ยิง · ปล่อยเมาส์นิ่ง 4 วิจะล็อกกลับเอง หรือกด Alt\n" .. ast.status end
end
pcall(function() RunService:UnbindFromRenderStep("ZDZ_Aim" .. G) end)
RunService:BindToRenderStep("ZDZ_Aim" .. G, Enum.RenderPriority.Camera.Value - 2, function(dt)
	if not alive() then return end
	ast.dt = dt
	if (ast.gcAt or 0) < os.clock() then
		ast.gcAt = os.clock() + 5
		for id, v in pairs(lastPos) do if os.clock() - v.t > 3 then lastPos[id] = nil end end
		for id, t in pairs(ast.skip) do if t < os.clock() then ast.skip[id] = nil end end
	end
	local ok, err = pcall(aimStep)
	if not ok then ast.status = "error: " .. tostring(err); releaseFire() end
end)

-- ------------------------------------------------------------------ reload / abilities
-- the game never reloads on its own (empty mag + autoFire just dry-fires). WeaponController.update keeps
-- startReload and the ammo table (per gun: {mag, reserve}) as upvalues; startReload has its own guards.
local wcUp = {}
local function wcLookup()
	if wcUp.reload and wcUp.ammo then return true end
	if not (WC and WC.update) then return false end
	for i, v in pairs(debug.getupvalues(WC.update)) do
		if type(v) == "function" and debug.info(v, "n") == "startReload" then wcUp.reload = v end
		if type(v) == "table" and not wcUp.ammo then
			for _, w in pairs(v) do
				if type(w) == "table" and w.mag ~= nil then wcUp.ammo = v break end
			end
		end
	end
	return wcUp.reload ~= nil and wcUp.ammo ~= nil
end
local function curAmmo()
	local ok, w = pcall(WC.weapon)
	if not ok or type(w) ~= "table" or not wcLookup() then return nil end
	local slot = wcUp.ammo[w.Model] or wcUp.ammo[w.Id] or wcUp.ammo[w.Name]
	return slot, w
end
local rlst = {reloads = 0, last = 0, abil = {Ability = 0, Ultimate = 0, Gadget = 0}, used = {Ability = 0, Ultimate = 0, Gadget = 0}}
getgenv().__ZDZDBG.rlst = rlst

local VIM = game:GetService("VirtualInputManager")
local BindsC = req("Binds")
-- Binds.word gives display names ("SHIFT", "CTRL", "Q"); Enum.KeyCode["SHIFT"] throws, so map + pcall
local WORD_KEY = {SHIFT = "LeftShift", ["LEFT SHIFT"] = "LeftShift", CTRL = "LeftControl", CONTROL = "LeftControl",
	ALT = "LeftAlt", SPACE = "Space", TAB = "Tab", ENTER = "Return", CAPS = "CapsLock", ["CAPS LOCK"] = "CapsLock"}
local function keyFor(id, fallback)
	local word = BindsC and select(2, pcall(BindsC.word, id))
	if type(word) == "string" then
		local name = WORD_KEY[string.upper(word)] or word
		local ok, kc = pcall(function() return Enum.KeyCode[name] end)
		if ok and kc then return kc end
		ok, kc = pcall(function() return Enum.KeyCode[name:sub(1, 1) .. name:sub(2):lower()] end)
		if ok and kc then return kc end
	end
	return fallback
end
local function pressAction(id)
	local kc = keyFor(id)
	if not kc then return false end
	VIM:SendKeyEvent(true, kc, false, game)
	task.wait(0.05)
	VIM:SendKeyEvent(false, kc, false, game)
	return true
end
local AbilCfg = (function() local ok, m = pcall(require, Config.Abilities) return ok and m or nil end)()
local function abilityReady(id)
	if id == "Ability" then
		local r = tonumber(attr("AbilityQReady")) or 0
		return r <= workspace:GetServerTimeNow()
	elseif id == "Ultimate" then
		-- each ultimate has its own price (Death Ray 110): pressing at 100 did nothing
		local def = AbilCfg and AbilCfg[tostring(attr("AbilityE"))]
		return (tonumber(attr("AbilityCharge")) or 0) >= (def and tonumber(def.Charge) or 100)
	elseif id == "Gadget" then
		return (tonumber(attr("GadgetCharges")) or 0) > 0
	end
	return false
end

task.spawn(function()
	while alive() do
		if allOn("reloadOn") and canShoot() then
			pcall(function()
				local slot, w = curAmmo()
				if not slot then return end
				local mag, size = tonumber(slot.mag) or 0, tonumber(w.MagSize) or 0
				local empty = mag <= 0
				local topUp = e.reloadEarly and ast.target == nil and size > 0 and mag < size
				if (empty or topUp) and (tonumber(slot.reserve) or 1) > 0 and os.clock() - rlst.last > 0.4 then
					rlst.last = os.clock()
					wcUp.reload()
					rlst.reloads += 1
				end
			end)
			restoreCaps()
		end
		if ast.target and canShoot() then
			for _, id in ipairs({"Ability", "Ultimate", "Gadget"}) do
				local on = (id == "Ability" and allOn("useQ")) or (id == "Ultimate" and allOn("useE")) or (id == "Gadget" and allOn("useG"))
				if on and abilityReady(id) and os.clock() - rlst.abil[id] > 2 then
					rlst.abil[id] = os.clock()
					if pressAction(id) then rlst.used[id] += 1 end
				end
			end
		end
		task.wait(0.1)
	end
end)

-- ------------------------------------------------------------------ map pickups
-- presents (workspace.ZY_Presents) have no remote: the server marks them in attribute "Taken" (comma list of
-- UserIds) once your character is within ~5 studs (measured 2026-12-26: 8 studs no, 5 studs yes; a hop onto it
-- registers in ~0.3 s). Each player takes each present once. Supply crates (ZY_Supply) use a ProximityPrompt.
local pst = {got = 0, supply = 0, fails = 0, log = {}}
local groundBusy = 0
local moveReq = {}   -- moveReq.goal: a pickup the mover loop should walk to first
local hst = {}       -- hst.chase / hst.pack: densest zombie pack to walk toward
getgenv().__ZDZDBG.pst = pst
local function takenByMe(m)
	return string.find("," .. tostring(m:GetAttribute("Taken") or "") .. ",", "," .. plr.UserId .. ",", 1, true) ~= nil
end
-- walk mode: hand the target to the mover loop, wait until done / gone / timeout
local function walkTo(pos, done, timeout)
	moveReq.goal = pos
	local t0, ok = os.clock(), false
	while alive() and os.clock() - t0 < (timeout or 15) do
		if done() then ok = true break end
		local h = hum()
		if not h or h.Health <= 0 then break end
		task.wait(0.1)
	end
	moveReq.goal = nil
	return ok
end
local function pickupNear(pos)
	local root = char() and char():FindFirstChild("HumanoidRootPart")
	return root and (pos - root.Position).Magnitude <= 120
end
local function hopTo(pos, done, timeout)
	local c = char()
	local root = c and c:FindFirstChild("HumanoidRootPart")
	local h = hum()
	if not root or not h or h.Health <= 0 then return false end
	local home = root.CFrame
	groundBusy += 1
	root.CFrame = CFrame.new(pos + Vector3.new(0, 2.5, 0))
	local t0, ok = os.clock(), false
	while os.clock() - t0 < (timeout or 1.2) do
		if done() then ok = true break end
		task.wait()
	end
	if root.Parent then
		root.CFrame = home
		root.AssemblyLinearVelocity = Vector3.zero
	end
	groundBusy -= 1
	return ok
end
task.spawn(function()
	while alive() do
		local h = hum()
		if (allOn("presentOn") or allOn("supplyOn")) and h and h.Health > 0 and not (CC and (CC.lobby or CC.picking)) then
			local now = workspace:GetServerTimeNow()
			local f = allOn("presentOn") and workspace:FindFirstChild("ZY_Presents")
			for _, m in ipairs(f and f:GetChildren() or {}) do
				if not alive() or not allOn("presentOn") then break end
				if m:IsA("Model") and not takenByMe(m) and (tonumber(m:GetAttribute("Land")) or 0) <= now then
					local pos, ok = m:GetPivot().Position, nil
					if e.pickMove == "Hop" then
						ok = hopTo(pos, function() return takenByMe(m) or not m.Parent end)
					elseif pickupNear(pos) then
						ok = walkTo(pos, function() return takenByMe(m) or not m.Parent end, 15)
					end
					if ok then
						pst.got += 1
					elseif ok == false then
						pst.fails += 1
					end
					task.wait(0.15)
				end
			end
			local s = allOn("supplyOn") and workspace:FindFirstChild("ZY_Supply")
			for _, box in ipairs(s and s:GetChildren() or {}) do
				if not alive() or not allOn("supplyOn") then break end
				local pp = box:FindFirstChildWhichIsA("ProximityPrompt", true)
				if pp and pp.Enabled and not takenByMe(box) and fireproximityprompt then
					local part = pp.Parent:IsA("BasePart") and pp.Parent or box:FindFirstChildWhichIsA("BasePart", true)
					if part then
						local function grabbed()
							local root = char() and char():FindFirstChild("HumanoidRootPart")
							if root and (part.Position - root.Position).Magnitude <= (pp.MaxActivationDistance or 10) - 1 then
								pcall(fireproximityprompt, pp)
							end
							return takenByMe(box) or not pp.Enabled or not box.Parent
						end
						local ok = false
						if e.pickMove == "Hop" then
							ok = hopTo(part.Position, grabbed, 2)
						elseif pickupNear(part.Position) then
							ok = walkTo(part.Position, grabbed, 15)
						end
						if ok then pst.supply += 1; push(pst.log, "เก็บ Supply") end
						task.wait(0.15)
					end
				end
			end
		end
		task.wait(0.4)
	end
end)

-- ------------------------------------------------------------------ objective follower
-- the server publishes the current objective on workspace attributes: ZY_Objective (text), ZY_ObjectivePos
-- (Vector3), ZY_Phase. Plant / samples / console / upgrade caches are ProximityPrompts (hold 0.4-3 s).
local PFS = game:GetService("PathfindingService")
-- ------------------------------------------------------------------ dodge
-- every boss / spitter attack registers itself in the Danger module's list ({kind, position, radius, due, ends}):
-- stomps (Blast), shockwaves (Quake), beams, acid pools, spit landing spots, storms. When the character stands in
-- one, walk (sprinting) to the nearest reachable spot outside every active danger. Walking only, no warps.
local dodge = {active = false, n = 0, kind = "-"}
getgenv().__ZDZDBG.dodge = dodge
local DangerM = req("Danger")
local dangerList
local function getDangerList()
	if dangerList then return dangerList end
	if DangerM and DangerM.add then
		for _, v in pairs(debug.getupvalues(DangerM.add)) do
			if type(v) == "table" then dangerList = v break end
		end
	end
	return dangerList
end
local dodgeParams = RaycastParams.new()
dodgeParams.FilterType = Enum.RaycastFilterType.Exclude
local DIRS = {}
for i = 0, 15 do local a = i * math.pi / 8 DIRS[#DIRS + 1] = Vector3.new(math.cos(a), 0, math.sin(a)) end
local STEPS = {7, 11, 16, 22, 30, 40, 52, 66}
local function flatDist(a, b) return Vector3.new(a.X - b.X, 0, a.Z - b.Z).Magnitude end
local function activeDangers()
	local list = getDangerList()
	local out, now = {}, os.clock()
	local lances = {}
	for _, it in ipairs(list or {}) do
		local pos = it.position
		if typeof(pos) == "Instance" then pos = pos:IsA("Attachment") and pos.WorldPosition or (pos:IsA("BasePart") and pos.Position) end
		-- Lance = a sniper zombie lasering this player: position is its tip, radius is just the distance to us
		if it.kind == "Lance" and typeof(pos) == "Vector3" and (it.ends or 0) > now then
			lances[#lances + 1] = {pos = pos, due = it.due, kind = "Lance"}
		end
		-- circles wider than 45 studs (Lance charges register 120-150) can't be walked out of and would drag the
		-- character across the map; skip them
		if typeof(pos) == "Vector3" and tonumber(it.radius) and it.radius <= 45 and (it.ends or 0) > now then
			if it.kind ~= "Lance" then out[#out + 1] = {pos = pos, r = it.radius, due = it.due, kind = it.kind} end
		end
	end
	ast.lanceTips = #lances > 0 and lances or nil
	return out, lances
end
local function safeSpot(p, ds, margin)
	for _, d in ipairs(ds) do
		if flatDist(p, d.pos) <= d.r + margin and math.abs(p.Y - d.pos.Y) <= d.r + 6 then return false end
	end
	return true
end
local function pickEscape(root, ds, toward)
	local me = root.Position
	dodgeParams.FilterDescendantsInstances = {char(), workspace.CurrentCamera, workspace:FindFirstChild("ZY_Effects"), workspace:FindFirstChild("ZY_Zombies")}
	for _, dist in ipairs(STEPS) do
		local best, bestScore
		for _, dir in ipairs(DIRS) do
			local cand = me + dir * dist
			if safeSpot(cand, ds, 5) then
				local wall = workspace:Raycast(me + Vector3.new(0, 1, 0), dir * dist, dodgeParams)
				local floor = not wall and workspace:Raycast(cand + Vector3.new(0, 4, 0), Vector3.new(0, -14, 0), dodgeParams)
				if floor then
					local score = toward and -dir:Dot(Vector3.new(toward.X - me.X, 0, toward.Z - me.Z).Unit) or 0
					if not bestScore or score < bestScore then best, bestScore = floor.Position, score end
				end
			end
		end
		if best then return best end
	end
	return nil
end
local function setSprint(on)
	if dodge.sprint == on then return end
	dodge.sprint = on
	local kc = keyFor("Sprint", Enum.KeyCode.LeftShift)
	if kc then pcall(VIM.SendKeyEvent, VIM, on, kc, false, game) end
end
-- melee zombies: every zombie's config carries its swing reach (AttackRange) and body Radius; a zombie inside
-- that reach is a circle to step out of, the same as a skill warning (chargers / sprinters get extra room)
local mrecs = {}
local function meleeThreats(me)
	local out = {}
	table.clear(mrecs)
	if not pcall(ZR.targets, mrecs) then return out end
	-- hurt: keep more room (a downed player fires nothing until someone revives them)
	local hm = hum()
	local hp = hm and hm.MaxHealth > 0 and hm.Health / hm.MaxHealth or 1
	local room = hp < 0.5 and (0.5 - hp) * 28 or 0
	for _, r in ipairs(mrecs) do
		local c = r.cfg
		if r.position and not r.thrall and type(c) == "table" then
			local reach = (tonumber(c.AttackRange) or 5) + (tonumber(c.Radius) or 2) + 3
			local fast = c.Sprinter or c.Ram or (tonumber(r.speed) or 0) >= 14
			if fast then reach += 4 end
			reach += room
			if flatDist(me, r.position) <= reach + 6 and math.abs(me.Y - r.position.Y) <= 14 then
				out[#out + 1] = {pos = r.position, r = reach, kind = "Melee:" .. tostring(c.Name), melee = true, fast = fast and true or false}
			end
		end
	end
	return out
end
local function dodgeTick()
	local h = hum()
	local root = char() and char():FindFirstChild("HumanoidRootPart")
	local cur = dodge.cur
	if cur and root and (not cur.d.due or os.clock() >= cur.d.due) then
		cur.rec.out = flatDist(root.Position, cur.d.pos) > cur.d.r
		cur.rec.dist = math.floor(flatDist(root.Position, cur.d.pos))
		dodge.cur = nil
	end
	local was = dodge.active
	dodge.active = false
	if allOn("dodgeOn") and h and root and h.Health > 0 then
		local ds, lances = activeDangers()
		if e.dodgeMelee ~= false then
			for _, m in ipairs(meleeThreats(root.Position)) do ds[#ds + 1] = m end
		end
		local inside
		for _, d in ipairs(ds) do
			if flatDist(root.Position, d.pos) <= d.r + 4 and math.abs(root.Position.Y - d.pos.Y) <= d.r + 6 then inside = d break end
		end
		if inside then
			dodge.active = true
			if not was then
				dodge.n += 1; dodge.kind = tostring(inside.kind)
				local rec = {kind = dodge.kind, r = inside.r, left = inside.due and (inside.due - os.clock()) or -1}
				dodge.log = dodge.log or {}
				table.insert(dodge.log, 1, rec)
				if #dodge.log > 20 then table.remove(dodge.log) end
				dodge.cur = {rec = rec, d = inside}
			end
			local goal = workspace:GetAttribute("ZY_ObjectivePos")
			local spot = (dodge.spot and safeSpot(dodge.spot, ds, 4)) and dodge.spot or pickEscape(root, ds, typeof(goal) == "Vector3" and goal or nil)
			dodge.spot = spot
			if spot then
				h:MoveTo(spot)
			else
				local away = Vector3.new(root.Position.X - inside.pos.X, 0, root.Position.Z - inside.pos.Z)
				h:MoveTo(root.Position + (away.Magnitude > 0.1 and away.Unit or Vector3.new(1, 0, 0)) * 20)
			end
			-- a walker can be out-walked while still aiming down sights; sprint only for skills and fast zombies
			local wantSprint = e.dodgeSprint and (not inside.melee or inside.fast)
			if wantSprint then setSprint(true) elseif dodge.sprint then setSprint(false) end
			ast.noADS = wantSprint and true or nil
		end
		-- sniper lance about to fire (it locks the spot just before the shot): sidestep 10 studs across the line
		if not inside then
			local now = os.clock()
			for _, l in ipairs(lances) do
				if l.due and l.due - now <= 0.9 and l.due - now > -0.15 then
					local me = root.Position
					local line = Vector3.new(me.X - l.pos.X, 0, me.Z - l.pos.Z)
					if line.Magnitude > 1 then
						if not dodge.sideDir or dodge.sideFor ~= l.due then
							local perp = Vector3.new(-line.Z, 0, line.X).Unit
							dodgeParams.FilterDescendantsInstances = {char(), workspace.CurrentCamera, workspace:FindFirstChild("ZY_Effects"), workspace:FindFirstChild("ZY_Zombies")}
							local pick
							for _, sgn in ipairs({1, -1}) do
								local dir = perp * sgn
								local wall = workspace:Raycast(me + Vector3.new(0, 1, 0), dir * 10, dodgeParams)
								local floor = not wall and workspace:Raycast(me + dir * 10 + Vector3.new(0, 4, 0), Vector3.new(0, -14, 0), dodgeParams)
								if floor and safeSpot(me + dir * 10, ds, 3) then pick = dir break end
							end
							dodge.sideDir, dodge.sideFor = pick or perp, l.due
							dodge.n += 1; dodge.kind = "Lance"
							dodge.log = dodge.log or {}
							table.insert(dodge.log, 1, {kind = "Lance", r = 0, left = l.due - now})
							if #dodge.log > 20 then table.remove(dodge.log) end
						end
						dodge.active = true
						h:MoveTo(me + dodge.sideDir * 10)
						if e.dodgeSprint then setSprint(true) end
						ast.noADS = e.dodgeSprint and true or nil
					end
					break
				end
			end
		end
	end
	if not dodge.active then
		ast.noADS = nil
		dodge.spot = nil
		if dodge.sprint then setSprint(false) end
		if was then dodge.justEnded = true end
	end
end
task.spawn(function()
	while alive() do
		local ok, err = pcall(dodgeTick)
		if not ok then
			dodge.active, dodge.err = false, tostring(err)
			ast.noADS = nil
		end
		task.wait(0.05)
	end
	dodge.active = false
	pcall(setSprint, false)
end)

local ost = {status = "ปิดอยู่", prompts = 0, caches = 0, path = nil, wp = 0, goal = nil, lastCalc = 0, lastProg = 0,
	bestD = math.huge, log = {}}
getgenv().__ZDZDBG.ost = ost
getgenv().__ZDZDBG.rushText = rushText
-- local note of big hits and the zombie events just before them (debug handle only, nothing leaves the game)
local hitLog, evRing = {}, {}
getgenv().__ZDZDBG.hitLog = hitLog
do
	local rem = game:GetService("ReplicatedStorage"):FindFirstChild("Remotes")
	local ze = rem and rem:FindFirstChild("ZombieEvent")
	if ze then
		conns[#conns + 1] = ze.OnClientEvent:Connect(function(id, key, a, b)
			local ok, z = pcall(ZR.find, id)
			local me = char() and char():FindFirstChild("HumanoidRootPart")
			local function where(v) return typeof(v) == "Vector3" and me and ("@" .. math.floor((v - me.Position).Magnitude)) or tostring(v):sub(1, 14) end
			table.insert(evRing, 1, {t = os.clock(), s = ("%s %s %s %s %s"):format(tostring(key), ok and z and z.cfg and z.cfg.Name or "?", ok and z and where(z.position) or "?", where(a), where(b))})
			evRing[31] = nil
		end)
	end
	local lastHp
	conns[#conns + 1] = game:GetService("RunService").Heartbeat:Connect(function()
		local h = hum()
		if not h then lastHp = nil return end
		if lastHp and lastHp - h.Health >= 15 then
			local near, now = {}, os.clock()
			for _, x in ipairs(evRing) do if now - x.t < 3 and #near < 8 then near[#near + 1] = ("-%.1fs %s"):format(now - x.t, x.s) end end
			table.insert(hitLog, 1, {dmg = math.floor(lastHp - h.Health), hp = math.floor(h.Health), dodge = dodge.active and dodge.kind or false, near = near})
			hitLog[41] = nil
		end
		lastHp = h.Health
	end)
end
local function holdPrompt(pp)
	if not pp.Enabled then return false end
	local okH = pcall(function()
		pp:InputHoldBegin()
		task.wait((pp.HoldDuration or 0) + 0.12)
		pp:InputHoldEnd()
	end)
	if not okH and fireproximityprompt then pcall(fireproximityprompt, pp) end
	return true
end
local function promptPos(pp)
	local p = pp.Parent
	if p and p:IsA("BasePart") then return p.Position end
	if p and p:IsA("Attachment") then return p.WorldPosition end
	local m = pp:FindFirstAncestorWhichIsA("Model")
	return m and m:GetPivot().Position
end
local SKIP_PROMPT = {UNLOCK = true, BUY = true, PURCHASE = true}
local promptSet = {}
for _, d in ipairs(workspace:GetDescendants()) do if d:IsA("ProximityPrompt") then promptSet[d] = true end end
conns[#conns + 1] = workspace.DescendantAdded:Connect(function(d) if d:IsA("ProximityPrompt") then promptSet[d] = true end end)
conns[#conns + 1] = workspace.DescendantRemoving:Connect(function(d) promptSet[d] = nil end)
local function usePromptsNear(origin, radius, onlyCache)
	local used = 0
	for pp in pairs(promptSet) do
		if dodge.active then break end
		if pp.Parent and pp.Enabled and not SKIP_PROMPT[string.upper(pp.ActionText or "")] then
			local isCache = tostring(pp.ObjectText):lower():find("cache") ~= nil
			if not onlyCache or isCache then
				local pos = promptPos(pp)
				if pos and (pos - origin).Magnitude <= radius then
					local root = char() and char():FindFirstChild("HumanoidRootPart")
					if root and (pos - root.Position).Magnitude > (pp.MaxActivationDistance or 10) - 1 then
						local h = hum()
						if h then h:MoveTo(pos) end
						local t0 = os.clock()
						while os.clock() - t0 < 4 and root.Parent and (pos - root.Position).Magnitude > (pp.MaxActivationDistance or 10) - 2 do task.wait(0.1) end
					end
					if holdPrompt(pp) then
						used += 1
						if isCache then ost.caches += 1 else ost.prompts += 1 end
						push(ost.log, ("กด %s · %s"):format(tostring(pp.ActionText), tostring(pp.ObjectText)))
					end
				end
			end
		end
	end
	return used
end

local function walkStep(goal)
	local root = char() and char():FindFirstChild("HumanoidRootPart")
	local h = hum()
	if not root or not h or h.Health <= 0 then return end
	local d = (goal - root.Position).Magnitude
	local now = os.clock()
	if d < ost.bestD - 1.5 then ost.bestD, ost.lastProg = d, now end
	local stuck = now - ost.lastProg > 2.5
	if not ost.path or not ost.goal or (ost.goal - goal).Magnitude > 8 or now - ost.lastCalc > 4 or stuck then
		ost.goal, ost.lastCalc = goal, now
		if stuck then ost.lastProg, ost.bestD = now, d; h.Jump = true end
		local path = PFS:CreatePath({AgentRadius = 2, AgentHeight = 5, AgentCanJump = true, WaypointSpacing = 6})
		local ok = pcall(function() path:ComputeAsync(root.Position, goal) end)
		if ok and path.Status == Enum.PathStatus.Success then
			ost.path, ost.wp = path:GetWaypoints(), 2
		else
			ost.path, ost.wp = nil, 0
		end
	end
	local w = ost.path and ost.path[ost.wp]
	if not w then h:MoveTo(goal) return end
	if (Vector3.new(w.Position.X, root.Position.Y, w.Position.Z) - root.Position).Magnitude < 3.5 then
		ost.wp += 1
		w = ost.path[ost.wp]
		if not w then h:MoveTo(goal) return end
	end
	if w.Action == Enum.PathWaypointAction.Jump then h.Jump = true end
	h:MoveTo(w.Position)
end

task.spawn(function()
	while alive() do
		local h = hum()
		if dodge.justEnded then dodge.justEnded = false; ost.path = nil end
		if inMission and h and h.Health > 0 and not (CC and CC.picking) and not dodge.active then
			if allOn("cacheOn") then
				local root = char() and char():FindFirstChild("HumanoidRootPart")
				if root then pcall(usePromptsNear, root.Position, 45, true) end
			end
			if allOn("objOn") then
				local goal = workspace:GetAttribute("ZY_ObjectivePos")
				local root = char() and char():FindFirstChild("HumanoidRootPart")
				if typeof(goal) == "Vector3" and root then
					local d = (goal - root.Position).Magnitude
					ost.status = ("%s · %d m · %s"):format(tostring(workspace:GetAttribute("ZY_Objective") or "-"), math.floor(d),
						tostring(workspace:GetAttribute("ZY_Phase") or "-"))
					if moveReq.goal or hst.chase then
						-- the pickup walker / pack chase below owns the legs this tick
					elseif d > 9 then
						pcall(walkStep, goal)
					else
						ost.path = nil
						pcall(usePromptsNear, goal, 18, false)
					end
				else
					ost.status = "ไม่มีเป้าหมายตอนนี้"
				end
			else
				ost.status = "ปิดอยู่"
			end
			local root = char() and char():FindFirstChild("HumanoidRootPart")
			if root and moveReq.goal then
				pcall(walkStep, moveReq.goal)
			elseif root and hst.chase then
				if (hst.chase - root.Position).Magnitude > 28 then pcall(walkStep, hst.chase) else ost.path = nil; h:MoveTo(root.Position) end
			end
		end
		task.wait(0.1)
	end
end)

-- ------------------------------------------------------------------ pack chase
-- the server anti-cheat logs SPEED / NO-CLIP / FLYING / AIM (flag -> pull back -> kick -> ban). Hover got this
-- account kicked, so every movement here is plain Humanoid walking at the game's own speed.
getgenv().__ZDZDBG.hst = hst
-- pack chase (walking): walk to about 28 studs from the densest pack near the objective so it's in range and in
-- sight; when no zombies are left near the objective, the follower goes back to the objective.
-- Chase radius around the objective: 30 studs while a zone must be held, 90 otherwise, none while boarding the evac.
local function chaseRadius()
	local phase = tostring(workspace:GetAttribute("ZY_Phase") or "")
	local text = tostring(workspace:GetAttribute("ZY_Objective") or ""):upper()
	if phase == "Board" or phase == "Over" or text:find("EVAC") or text:find("BIRD") and not text:find("HOLD") then return 0 end
	if phase == "Hold" or text:find("HOLD") or text:find("DEFEND") or text:find("PROTECT") then return 30 end
	return tonumber(e.chaseRadius) or 90
end
local packRecs = {}
task.spawn(function()
	while alive() do
		hst.chase, hst.pack = nil, 0
		local root = char() and char():FindFirstChild("HumanoidRootPart")
		if e.chaseOn and inMission and root and ZR and not moveReq.goal then
			local goal = workspace:GetAttribute("ZY_ObjectivePos")
			local center = (typeof(goal) == "Vector3" and allOn("objOn")) and goal or root.Position
			local radius = (typeof(goal) == "Vector3" and allOn("objOn")) and chaseRadius() or 120
			if radius > 0 and pcall(ZR.targets, packRecs) then
				local pts = {}
				for _, r in ipairs(packRecs) do
					if r.position and not r.thrall and (Vector3.new(r.position.X - center.X, 0, r.position.Z - center.Z)).Magnitude <= radius then
						pts[#pts + 1] = r.position
					end
				end
				local bestN, bestP, bestD = 0, nil, math.huge
				for i = 1, #pts do
					local n = 0
					for j = 1, #pts do
						if (pts[i] - pts[j]).Magnitude <= 20 then n += 1 end
					end
					local d = (pts[i] - root.Position).Magnitude
					if n > bestN or (n == bestN and d < bestD) then bestN, bestP, bestD = n, pts[i], d end
				end
				local now = os.clock()
				if bestP and bestN >= 3 and now >= (hst.coolUntil or 0) then
					hst.since = hst.since or now
					if now - hst.since > 25 then
						hst.since, hst.coolUntil = nil, now + 15
					else
						hst.chase, hst.pack = bestP, bestN
					end
				else
					hst.since = nil
				end
			end
		end
		task.wait(0.25)
	end
end)

-- ------------------------------------------------------------------ upgrades
local RAR_RANK = {}
for k, v in pairs(UpgCfg.Rarities or {}) do RAR_RANK[k] = tonumber(type(v) == "table" and (v.Order or v.Rank) or nil) end
for i, k in ipairs(UpgCfg.RarityOrder or {}) do RAR_RANK[k] = RAR_RANK[k] or i end
local lastPickId
-- between cards of the same rarity: ~80% of our rounds land on heads, so DEADSHOT beats plain damage; then staying up
local CARD_PREF = {Headshot = 9, Damage = 8, FireRate = 8, Armor = 7, LastStand = 7, Vitality = 6, Leech = 6, Execute = 6, Reload = 5, Pierce = 5, Magazine = 4, Explosive = 4}
task.spawn(function()
	while alive() do
		if allOn("pickOn") and Upg and Upg.choose then
			pcall(function()
				local s = debug.getupvalue(Upg.choose, 1)
				if type(s) ~= "table" or s.chosen or type(s.choices) ~= "table" then return end
				if os.clock() < (tonumber(s.armed) or 0) then return end
				local key = s.only
				if key == nil then
					local bestR = -1
					for k, c in pairs(s.choices) do
						local r = type(c) == "table" and (RAR_RANK[c[2]] or 0) + (CARD_PREF[c[1]] or 0) * 0.05 or 0
						if r > bestR then bestR, key = r, k end
					end
				end
				if key ~= nil and s.id ~= lastPickId then
					lastPickId = s.id
					Upg.choose(key)
					local c = s.choices[key]
					mst.picks += 1
					push(mst.log, ("เลือกอัปเกรด %s (%s)"):format(tostring(type(c) == "table" and c[1] or key), tostring(type(c) == "table" and c[2] or "?")))
				end
			end)
			restoreCaps()
		end
		task.wait(0.2)
	end
end)

-- ------------------------------------------------------------------ replay / continue / start
local function findButton(guiName, btnName)
	local pg = plr:FindFirstChild("PlayerGui")
	local g = pg and pg:FindFirstChild(guiName)
	if not g then return nil end
	for _, d in ipairs(g:GetDescendants()) do
		if d.Name == btnName and d:IsA("GuiButton") and shown(d) then return d end
	end
	return nil
end
task.spawn(function()
	while alive() do
		-- raid loop: results screen -> Leave (a raid Replay needs the others to vote and usually stalls), HQ -> Join the
		-- raid queue again, muster room -> Start as soon as the room opens (the server only lets it through when allowed)
		local resultsUp = inMission and findButton("ZY_Mission", "Replay") ~= nil
		if e.raidLeave and resultsUp and os.clock() - (mst.lastLeave or 0) > 6 then
			mst.lastLeave = os.clock()
			fire("Leave")
			mst.leaves = (mst.leaves or 0) + 1
			push(mst.log, "ออกจากภารกิจ (Leave) เพื่อเข้าเรดใหม่")
		end
		local stage = workspace:GetAttribute("ZY_RaidStage")
		-- room too empty: give it raidHopWait seconds to fill, then Leave (the re-queue finds another room)
		local ops = workspace:GetAttribute("ZY_RaidOps") or #Players:GetPlayers()
		local counting = workspace:GetAttribute("ZY_RaidStarts") ~= nil
		if stage == "Muster" then
			mst.musterAt = mst.musterAt or os.clock()
		else
			mst.musterAt = nil
		end
		local minOps = tonumber(e.raidMin) or 10
		if e.raidHop and stage == "Muster" and not counting and ops < minOps and mst.musterAt
			and os.clock() - mst.musterAt > (tonumber(e.raidHopWait) or 30) and os.clock() - (mst.lastHop or 0) > 8 then
			mst.lastHop = os.clock()
			fire("Leave")
			mst.hops = (mst.hops or 0) + 1
			push(mst.log, ("ห้องมี %d คน (ต่ำกว่า %d) ออกหาห้องใหม่"):format(ops, minOps))
		end
		-- muster rooms show up on either place (HQ or the missions place); with the room-hop on, start only a full-enough room
		if e.raidStart and stage == "Muster" and not counting and not (e.raidHop and ops < minOps) then
			local opens = workspace:GetAttribute("ZY_RaidOpens")
			if opens and opens <= workspace:GetServerTimeNow() and os.clock() - (mst.lastRaidStart or 0) > 3 then
				mst.lastRaidStart = os.clock()
				fire("Raid", "Start")
				mst.raidStarts = (mst.raidStarts or 0) + 1
				push(mst.log, ("กด START เรด (%d/%d คน)"):format(workspace:GetAttribute("ZY_RaidOps") or 0, workspace:GetAttribute("ZY_RaidNeed") or 0))
			end
		end
		if e.raidJoin and inHQ and stage == nil and not curling() and os.clock() - (mst.lastJoin or 0) > 20 then
			mst.lastJoin = os.clock()
			local pick = nil
			if e.raidPick == "Event" then
				pcall(function()
					local Rot = require(game:GetService("ReplicatedStorage").Shared.Rotation)
					pick = Rot.eventRaids()[1]
				end)
			end
			local diff = tonumber(e.raidDiff) or 1
			fire("Raid", "Join", diff, pick)
			mst.joins = (mst.joins or 0) + 1
			push(mst.log, ("เข้าคิวเรด %s · %s"):format(tostring(pick or "ปกติ"), tostring(Difficulty.Levels[diff] and Difficulty.Levels[diff].Name or diff)))
		end
		if allOn("replayOn") and not e.raidLeave and inMission and os.clock() - mst.lastReplay > 4 and findButton("ZY_Mission", "Replay") then
			mst.lastReplay = os.clock()
			fire("Replay")
			mst.replays += 1
			push(mst.log, "กด Replay")
		end
		if allOn("continueOn") and os.clock() - mst.lastCont > 3 then
			local b = findButton("ZY_Rest", "Continue")
			if b then
				mst.lastCont = os.clock()
				fire("Continue")
				mst.continues += 1
				push(mst.log, "กด Continue")
			end
		end
		if e.startOn and not e.raidJoin and inHQ and stage == nil and os.clock() - mst.lastStart > 25 and not curling() then
			local m = Missions[e.startMission]
			if type(m) == "table" then
				mst.lastStart = os.clock()
				local diff = m.Trials and 1 or (tonumber(e.startDiff) or 1)
				fire("Play", e.startMode == "Queue" and "Queue" or "Solo", e.startMission, diff)
				mst.starts += 1
				push(mst.log, ("เริ่ม %s (%s)"):format(tostring(m.Name), tostring(Difficulty.Levels[diff] and Difficulty.Levels[diff].Name or diff)))
			end
		end
		task.wait(0.5)
	end
end)

-- ------------------------------------------------------------------ rewards
local KINDS = {"Daily", "Weekly", "Vault"}
task.spawn(function()
	while alive() do
		if e.claimOn then
			if attr("DailyReady") and os.clock() - (rst.tried.daily or 0) > 15 then
				rst.tried.daily = os.clock()
				fire("Rewards", "Claim")
				rst.claims += 1
				push(rst.log, "รับรางวัลรายวัน")
			end
			local ok, ch = pcall(HS.JSONDecode, HS, attr("Challenges") or "")
			if ok and type(ch) == "table" then
				for _, kind in ipairs(KINDS) do
					for i, q in ipairs(type(ch[kind]) == "table" and ch[kind] or {}) do
						local key = kind .. i .. ":" .. tostring(q[1])
						if type(q) == "table" and q[3] == true and q[4] ~= true and os.clock() - (rst.tried[key] or 0) > 15 then
							rst.tried[key] = os.clock()
							fire("Rewards", "Quest", kind, i)
							rst.claims += 1
							push(rst.log, ("รับเควส %s #%d"):format(kind, i))
						end
					end
				end
			end
		end
		task.wait(2)
	end
end)

-- ------------------------------------------------------------------ anti afk
conns[#conns + 1] = plr.Idled:Connect(function()
	if not e.antiAfk then return end
	pcall(function()
		local VU = game:GetService("VirtualUser")
		VU:CaptureController()
		VU:ClickButton2(Vector2.new())
	end)
end)
task.spawn(function()
	while alive() do
		if e.antiAfk then touchGymClock() end
		task.wait(20)
	end
end)

-- ---------------------------------------------------------------------- UI
restoreCaps()
local okL, Lib = pcall(function()
	return loadstring(game:HttpGet("https://github.com/biggaboy212/Maclib/releases/latest/download/maclib.txt"))()
end)
if not okL or not Lib then warn("[ZDZ] MacLib failed: " .. tostring(Lib)) return end
if not alive() then return end
local Win = Lib:Window({Title = "Operation Z-Day: Zombies", Subtitle = "ยิม · ยิง · ภารกิจ", DragStyle = 1, ShowUserInfo = true, AcrylicBlur = false})
getgenv().__ZDZW = Win
local TG = Win:TabGroup()
local Tabs = {
	Gym = TG:Tab({Name = "ยิม", Image = "rbxassetid://10734975692"}),
	Shoot = TG:Tab({Name = "ยิง", Image = "rbxassetid://10723434711"}),
	Mission = TG:Tab({Name = "ภารกิจ", Image = "rbxassetid://10723407389"}),
	Reward = TG:Tab({Name = "รางวัล", Image = "rbxassetid://10709769841"}),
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

-- gym
local GL = Tabs.Gym:Section({Side = "Left"})
GL:Header({Text = "ฝึก Strength (1 Strength = ดาเมจ +1%)"})
GL:Toggle({Name = "Auto Click ฝึก (แทน Auto Clicker 149 R$)", Default = e.gymClick, Callback = function(v) e.gymClick = v; sv() end}, "ZDZGymClick")
GL:Toggle({Name = "Auto Rebirth เมื่อถึงเลเวล (แทน 199 R$)", Default = e.gymRebirth, Callback = function(v) e.gymRebirth = v; sv() end}, "ZDZGymReb")
GL:Toggle({Name = "Auto ดื่ม Protein / Energy Shake ตอนฝึก (ใช้ของ)", Default = e.gymShake, Callback = function(v) e.gymShake = v; sv() end}, "ZDZGymShake")
GL:Toggle({Name = "Auto รับ Strength Rush +10x ฟรีทุกชั่วโมง (ตอนฝึก)", Default = e.gymRush, Callback = function(v) e.gymRush = v; sv() end}, "ZDZGymRush")
GL:Label({Text = "ต้องยืนบนที่ยกเวทเอง (ขึ้น CLICK TO TRAIN FASTER!)\nกด " .. tostring(StrengthCfg.Clicks or 6) .. " ครั้ง/วิ เท่าที่เกมรับได้\nRebirth รีเซ็ต Strength แต่ได้ +3 Skill Point และฝึกได้ไวขึ้น"})
local GR = Tabs.Gym:Section({Side = "Right"})
GR:Header({Text = "สถานะ"})
local gymLbl = GR:Label({Text = "-"})

-- shoot
local SL = Tabs.Shoot:Section({Side = "Left"})
SL:Header({Text = "Auto Shoot"})
SL:Toggle({Name = "Auto Shoot (หันเล็งซอมบี้ใกล้สุด + ยิงเอง)", Default = e.shootOn, Callback = function(v) e.shootOn = v; sv() end}, "ZDZShoot")
preset(SL, "เล็งที่", {"Head", "Body"}, function(v) return v == "Head" and "หัว (Headshot)" or "ลำตัว" end, e.aimPart, "ZDZAimPart", function(v) e.aimPart = v end)
preset(SL, "ความเร็วหันเล็ง (ช้า = เหมือนคน ปลอดภัยกว่า)", {200, 300, 360}, function(v) return v .. "°/วิ" end, math.clamp(tonumber(e.aimTurn) or 300, 200, 360), "ZDZAimTurn", function(v) e.aimTurn = v end)
SL:Toggle({Name = "ล็อกเมาส์กลับเองเมื่อเมาส์นิ่ง 4 วิ (เกมห้ามยิงตอน FREE MOUSE/Alt)", Default = e.autoRelock ~= false, Callback = function(v) e.autoRelock = v; sv() end}, "ZDZAutoRelock")
SL:Toggle({Name = "ยิงบอสด้วย", Default = e.shootBoss, Callback = function(v) e.shootBoss = v; sv() end}, "ZDZBoss")
SL:Header({Text = "กระสุน & สกิล"})
SL:Toggle({Name = "Auto Reload (แม็กหมดรีโหลดเอง)", Default = e.reloadOn, Callback = function(v) e.reloadOn = v; sv() end}, "ZDZReload")
SL:Toggle({Name = "└ เติมแม็กตอนว่าง (ไม่มีเป้า)", Default = e.reloadEarly, Callback = function(v) e.reloadEarly = v; sv() end}, "ZDZReloadEarly")
SL:Toggle({Name = "Auto ใช้สกิล Q เมื่อพร้อม", Default = e.useQ, Callback = function(v) e.useQ = v; sv() end}, "ZDZUseQ")
SL:Toggle({Name = "Auto ใช้ Ultimate E เมื่อเต็ม", Default = e.useE, Callback = function(v) e.useE = v; sv() end}, "ZDZUseE")
SL:Toggle({Name = "Auto ใช้ Gadget G เมื่อมีชาร์จ", Default = e.useG, Callback = function(v) e.useG = v; sv() end}, "ZDZUseG")
SL:Label({Text = "สกิลกดเฉพาะตอนล็อกเป้าอยู่ จะพุ่งไปทางซอมบี้ที่เล็ง"})
SL:Label({Text = "ยิงตามจังหวะปืนของเกม ไม่ยิงรัว · ยิงเฉพาะตัวที่มองเห็นและอยู่ในระยะปืน\nเล็งแบบคน: หน่วง 0.1-0.2 วิเฉพาะตอนเป้าใหม่อยู่นอกศูนย์ หันตามเป้าที่เดินได้ทัน ไม่หันเร็วเกินคน\nยิงชุดยาว 2.5-4.5 วิ พักสั้นมาก (เกมมี anti-cheat ตรวจ AIM เคยโดนแบน 1 ชม.)"})
local SR = Tabs.Shoot:Section({Side = "Right"})
SR:Header({Text = "สถานะ"})
local shootLbl = SR:Label({Text = "-"})

-- mission
local ML = Tabs.Mission:Section({Side = "Left"})
ML:Header({Text = "โหมด AFK ภารกิจ"})
ML:Toggle({Name = "⭐ ลงภารกิจแล้วทำทุกอย่างให้ (เปิดทุกอัน)", Default = e.allOn, Callback = function(v) e.allOn = v; sv() end}, "ZDZAll")
ML:Label({Text = "เปิดอันนี้อันเดียว = ยิง + รีโหลด + Q/E/G + เดินไปเป้าหมาย + กด F ที่เป้าหมาย\n+ หลบสกิลบอส + เปิดกล่องอัปเกรด + เลือกการ์ด + เก็บกล่อง/Supply + Replay\n(ทำงานเฉพาะในเซิร์ฟภารกิจ ปุ่มย่อยข้างล่างไม่ต้องเปิด)"})
ML:Toggle({Name = "Auto เดินไปเป้าหมาย + กด F ที่เป้าหมาย", Default = e.objOn, Callback = function(v) e.objOn = v; sv() end}, "ZDZObj")
ML:Toggle({Name = "Auto หลบสกิลบอส / กรด / วงระเบิด", Default = e.dodgeOn, Callback = function(v) e.dodgeOn = v; sv() end}, "ZDZDodge")
ML:Toggle({Name = "└ ถอยหนีซอมบี้ที่เข้ามาตีระยะประชิด", Default = e.dodgeMelee ~= false, Callback = function(v) e.dodgeMelee = v; sv() end}, "ZDZDodgeMelee")
ML:Toggle({Name = "└ วิ่ง (Sprint) ตอนหลบ", Default = e.dodgeSprint, Callback = function(v) e.dodgeSprint = v; sv() end}, "ZDZDodgeSprint")
ML:Label({Text = "อ่านวงเตือนของเกมเอง (กระทืบ, คลื่นกระแทก, ลำแสง, บ่อกรด, ก้อนที่ตัวพ่นปามา)\nยืนอยู่ในวงเมื่อไหร่ เดินออกไปจุดที่ใกล้สุดที่ปลอดภัยและไม่มีกำแพงขวาง"})
ML:Toggle({Name = "Auto เดินไล่ฝูงซอมบี้ (หมดแล้วกลับไปเป้าหมาย)", Default = e.chaseOn, Callback = function(v) e.chaseOn = v; sv() end}, "ZDZChase")
preset(ML, "└ ไล่ห่างจากเป้าหมายไม่เกิน", {40, 60, 90, 150}, function(v) return v .. " studs" end, e.chaseRadius, "ZDZChaseR", function(v) e.chaseRadius = v end)
ML:Label({Text = "เดินไปให้ฝูงที่ใหญ่สุดอยู่ห่าง ~28 studs แล้วยืนยิง · ตอนเฝ้าจุด (HOLD) ไล่แค่ 30 studs รอบจุด\nเดินด้วยความเร็วปกติของเกม ไม่วาร์ป/ไม่ลอย (เกมมี anti-cheat เตะ SPEED/FLY/NOCLIP)"})
ML:Toggle({Name = "Auto เปิดกล่องอัปเกรด (Upgrade cache) ใกล้ตัว", Default = e.cacheOn, Callback = function(v) e.cacheOn = v; sv() end}, "ZDZCache")
ML:Header({Text = "ในภารกิจ"})
ML:Toggle({Name = "Auto เลือกการ์ดอัปเกรด (แรร์สุด)", Default = e.pickOn, Callback = function(v) e.pickOn = v; sv() end}, "ZDZPick")
ML:Toggle({Name = "Auto Replay เมื่อจบภารกิจ", Default = e.replayOn, Callback = function(v) e.replayOn = v; sv() end}, "ZDZReplay")
ML:Toggle({Name = "Auto Continue (ช่วงพักระหว่างชั้น)", Default = e.continueOn, Callback = function(v) e.continueOn = v; sv() end}, "ZDZCont")
ML:Toggle({Name = "Auto เก็บกล่องของขวัญ", Default = e.presentOn, Callback = function(v) e.presentOn = v; sv() end}, "ZDZPresent")
ML:Toggle({Name = "Auto เก็บ Supply", Default = e.supplyOn, Callback = function(v) e.supplyOn = v; sv() end}, "ZDZSupply")
preset(ML, "└ วิธีเก็บ", {"Walk", "Hop"}, function(v) return v == "Walk" and "เดินไปเก็บ (ในระยะ 120 studs)" or "วาร์ปไป-กลับ (เสี่ยงโดนเตะ SPEED)" end, e.pickMove, "ZDZPickMove", function(v) e.pickMove = v end)
ML:Label({Text = "กล่องไม่มีปุ่มเก็บ เซิร์ฟเวอร์เช็คว่าตัวอยู่ใกล้ไม่เกิน ~5 studs\nเลยวาร์ปไปแตะ ~0.3 วิ แล้ววาร์ปกลับที่เดิม"})
ML:Header({Text = "เริ่มภารกิจจาก HQ"})
ML:Toggle({Name = "Auto เริ่มภารกิจ (ตอนอยู่ HQ)", Default = e.startOn, Callback = function(v) e.startOn = v; sv() end}, "ZDZStart")
local mKeys = {}
for k, m in pairs(Missions) do
	if type(m) == "table" and not m.Off and not m.Tutorial and not m.Test and not m.Raid and not m.GuildOnly then mKeys[#mKeys + 1] = k end
end
table.sort(mKeys, function(a, b) return tostring(Missions[a].Name) < tostring(Missions[b].Name) end)
preset(ML, "ภารกิจ", mKeys, function(k)
	local m = Missions[k]
	return ("%s · %s%s"):format(tostring(m.Name), tostring(m.Kind), m.MinLevel and (" · Lv " .. m.MinLevel) or "")
end, e.startMission, "ZDZMission", function(v) e.startMission = v end)
local diffs = {}
for i = 1, 8 do if Difficulty.Levels[i] then diffs[#diffs + 1] = i end end
preset(ML, "ความยาก", diffs, function(i) local d = Difficulty.Levels[i]; return d.Name .. (d.MinLevel and (" (Lv " .. d.MinLevel .. ")") or "") end,
	e.startDiff, "ZDZDiff", function(v) e.startDiff = v end)
preset(ML, "โหมด", {"Solo", "Queue"}, function(v) return v == "Solo" and "Solo (เล่นคนเดียว)" or "Queue (หาทีม)" end, e.startMode, "ZDZMode", function(v) e.startMode = v end)
ML:Label({Text = "Wave Defense (DEADWELL / IRONGATE) ยืนเฝ้าจุดเดียว เหมาะเปิด Auto Shoot ทิ้งไว้\nภารกิจอื่นต้องเดินทำเป้าหมายเอง\nภารกิจอยู่อีกเซิร์ฟ ต้องให้ loader รันสคริปต์ตอนย้ายเซิร์ฟ"})
ML:Header({Text = "เรด (Raid)"})
ML:Toggle({Name = "Auto Start Raid (กด START ทันทีที่ห้องเปิดให้กด)", Default = e.raidStart, Callback = function(v) e.raidStart = v; sv() end}, "ZDZRaidStart")
ML:Toggle({Name = "ห้องคนน้อย → ออกหาห้องใหม่", Default = e.raidHop, Callback = function(v) e.raidHop = v; sv() end}, "ZDZRaidHop")
preset(ML, "└ คนขั้นต่ำ", {4, 6, 8, 10}, function(v) return v .. " คน" end, tonumber(e.raidMin) or 10, "ZDZRaidMin", function(v) e.raidMin = v end)
preset(ML, "└ รอให้คนเข้าก่อนออก", {15, 30, 60}, function(v) return v .. " วิ" end, tonumber(e.raidHopWait) or 30, "ZDZRaidHopWait", function(v) e.raidHopWait = v end)
ML:Toggle({Name = "จบแล้ว Leave (ไม่กด Replay)", Default = e.raidLeave, Callback = function(v) e.raidLeave = v; sv() end}, "ZDZRaidLeave")
ML:Toggle({Name = "Auto เข้าคิวเรดใหม่ (ตอนอยู่ HQ)", Default = e.raidJoin, Callback = function(v) e.raidJoin = v; sv() end}, "ZDZRaidJoin")
preset(ML, "└ เรด", {"Event", "Normal"}, function(v) return v == "Event" and "เรดอีเวนต์ (ตอนนี้ NorthPole)" or "เรดปกติ (ตามรอบ)" end, e.raidPick, "ZDZRaidPick", function(v) e.raidPick = v end)
local rdiffs = {}
for i = 1, 8 do if Difficulty.Levels[i] then rdiffs[#rdiffs + 1] = i end end
preset(ML, "└ ความยากเรด", rdiffs, function(i) local d = Difficulty.Levels[i]; return d.Name .. (d.MinLevel and (" (Lv " .. d.MinLevel .. ")") or "") end,
	e.raidDiff, "ZDZRaidDiff", function(v) e.raidDiff = v end)
ML:Label({Text = "วนเรด: จบ → Leave → กลับ HQ → เข้าคิวเรดใหม่ → ห้องเปิด → START\nห้องเรดรอคนครบ 10 ถึงเริ่มเอง ถ้าเปิด Auto Start จะกดเริ่มเลยเมื่อปุ่มกดได้"})
local MR = Tabs.Mission:Section({Side = "Right"})
MR:Header({Text = "สถานะ"})
local missionLbl = MR:Label({Text = "-"})

-- rewards
local RL = Tabs.Reward:Section({Side = "Left"})
RL:Toggle({Name = "Auto รับรางวัลรายวัน + เควส (Daily / Weekly / Vault)", Default = e.claimOn, Callback = function(v) e.claimOn = v; sv() end}, "ZDZClaim")
local RR = Tabs.Reward:Section({Side = "Right"})
local rewardLbl = RR:Label({Text = "-"})

-- settings
local S = Tabs.Settings:Section({Side = "Left"})
S:Keybind({Name = "เปิด/ปิด UI", Blacklist = false, Default = Enum.KeyCode.RightShift,
	Callback = function() pcall(function() Win:SetState(not Win:GetState()) end) end}, "ZDZToggleUI")
S:Toggle({Name = "Anti-AFK (กันโดนเตะ + กันเกมรีจอยตอนยืนฝึกนาน)", Default = e.antiAfk, Callback = function(v) e.antiAfk = v; sv() end}, "ZDZAfk")
S:Label({Text = "ตั้งค่าเซฟที่: " .. SF})

-- ------------------------------------------------------------------ live text
local function gymText()
	return table.concat({
		"Auto Click: " .. gst.status,
		("Strength Lv %d / Rebirth ที่ Lv %d · Rebirth แล้ว %d"):format(strengthLevel(), rebirthAt(), attr("Rebirths") or 0),
		("Strength %s · Skill Point ว่าง %s"):format(tostring(attr("Strength") or 0), tostring(attr("SkillPoints") or 0)),
		("กดไป %d ครั้ง · Rebirth ให้ %d ครั้ง%s"):format(gst.clicks, gst.rebirths, canRebirth() and " · Rebirth ได้แล้ว" or ""),
		#gst.log > 0 and table.concat(gst.log, "\n") or "",
	}, "\n")
end
local function shootText()
	local range, w = weaponRange()
	return table.concat({
		"Auto Shoot: " .. ast.status,
		("ปืน: %s · ระยะปืน %s"):format(tostring(w and (w.Name or w.Id) or "-"), tostring(range or "-")),
		("ล็อกเป้าไป %d ตัว · ซอมบี้ในแมพ %d"):format(ast.locks, #recs),
		(function()
			local slot = curAmmo()
			return ("กระสุน %s / สำรอง %s · รีโหลดให้ %d ครั้ง"):format(slot and tostring(slot.mag) or "-", slot and tostring(slot.reserve) or "-", rlst.reloads)
		end)(),
		("ใช้ Q %d · E %d (ชาร์จ %s%%) · G %d (เหลือ %s)"):format(rlst.used.Ability, rlst.used.Ultimate, tostring(attr("AbilityCharge") or 0),
			rlst.used.Gadget, tostring(attr("GadgetCharges") or 0)),
	}, "\n")
end
local function missionText()
	return table.concat({
		"อยู่ที่: " .. (inHQ and "HQ (ล็อบบี้)" or inMission and "ภารกิจ" or tostring(game.PlaceId)) .. (e.allOn and " · โหมด AFK เปิด" or ""),
		"เป้าหมาย: " .. ost.status,
		("หลบ: %s · หลบไปแล้ว %d ครั้ง (ล่าสุด %s)"):format(dodge.active and "กำลังหลบ" or "-", dodge.n, dodge.kind),
		"ไล่ฝูง: " .. (hst.chase and ("ฝูง %d ตัว"):format(hst.pack or 0) or ((hst.coolUntil or 0) > os.clock() and "พัก กลับไปเป้าหมาย" or "-")),
		("กด F ที่เป้าหมาย %d · เปิดกล่องอัปเกรด %d"):format(ost.prompts, ost.caches),
		#ost.log > 0 and table.concat(ost.log, "\n", 1, math.min(#ost.log, 3)) or "",
		("เลือกอัปเกรด %d · Replay %d · Continue %d · เริ่มภารกิจ %d\nเรด: เข้าคิว %d · START %d · Leave %d · เปลี่ยนห้อง %d"):format(mst.picks, mst.replays, mst.continues, mst.starts, mst.joins or 0, mst.raidStarts or 0, mst.leaves or 0, mst.hops or 0),
		("เก็บกล่อง %d (พลาด %d) · Supply %d · กล่องในแมพ %d"):format(pst.got, pst.fails, pst.supply,
			(function() local f = workspace:FindFirstChild("ZY_Presents"); return f and #f:GetChildren() or 0 end)()),
		#mst.log > 0 and table.concat(mst.log, "\n") or "-",
	}, "\n")
end
local function rewardText()
	return ("รับไป %d ครั้ง · รายวันพร้อม: %s\n%s"):format(rst.claims, attr("DailyReady") and "ใช่" or "ไม่",
		#rst.log > 0 and table.concat(rst.log, "\n") or "-")
end
task.spawn(function()
	while alive() do
		pcall(function() setText(gymLbl, gymText() .. "\nStrength Rush: " .. rushText()) end)
		pcall(function() setText(shootLbl, shootText()) end)
		pcall(function() setText(missionLbl, missionText()) end)
		pcall(function() setText(rewardLbl, rewardText()) end)
		task.wait(0.5)
	end
end)

restoreCaps()
pcall(function() (inMission and Tabs.Shoot or Tabs.Gym):Select() end)
local function cleanup()
	pcall(function() RunService:UnbindFromRenderStep("ZDZ_Aim" .. G) end)
	releaseFire()
	pcall(setSprint, false)
	for _, c in ipairs(conns) do pcall(function() c:Disconnect() end) end
end
pcall(function()
	Win.onUnloaded(function()
		cleanup()
		if getgenv().__ZDZ == G then getgenv().__ZDZ = G + 1 end
	end)
end)
task.spawn(function()
	while alive() do task.wait(1) end
	cleanup()
end)
