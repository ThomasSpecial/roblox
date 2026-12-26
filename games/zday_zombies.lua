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

-- ------------------------------------------------------------------ settings
local SF = ("ZDayZombies/state_%d.json"):format(plr.UserId)
local DEFAULTS = {
	gymClick = false, gymRebirth = false, gymShake = false,
	shootOn = false, aimPart = "Head", shootRange = 300, shootBoss = true,
	reloadOn = false, reloadEarly = false, useQ = false, useE = false, useG = false,
	pickOn = false, replayOn = false, continueOn = false, presentOn = false, supplyOn = false,
	allOn = false, objOn = false, cacheOn = false, objMove = "Walk",
	hoverOn = false, hoverHeight = 15, hoverMode = "Route",
	startOn = false, startMission = "Oilfield", startDiff = 1, startMode = "Solo",
	claimOn = false, antiAfk = false,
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
local ast = {status = "ปิดอยู่", target = nil, dist = 0, setFire = false, locks = 0}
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
				fire("Gym", "Click")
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
	return math.min(tonumber(w.Range) or 300, 300), w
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
local function aimPoints(r)
	local parts = r.body and r.body.parts
	local scale = r.cfg and r.cfg.Scale or 1
	local head = parts and parts.Head and parts.Head.Position or (r.position + Vector3.new(0, 3.2 * scale, 0))
	local chest = r.position + Vector3.new(0, 2 * scale, 0)
	local low = r.position + Vector3.new(0, 0.8 * scale, 0)
	if e.aimPart == "Head" then return {head, chest, low} end
	return {chest, head, low}
end
-- a shot is fine if the first thing it meets is any hostile zombie (the one in front takes the round instead)
local function clearShot(from, point)
	local hit = workspace:Raycast(from, point - from, rayParams)
	if not hit then return true end
	local ok, rec = pcall(ZR.identify, hit.Instance)
	return ok and rec ~= nil and not rec.thrall
end

local function releaseFire()
	if ast.setFire and WC then WC.autoFire = false end
	ast.setFire = false
	ast.target = nil
end

local function aimStep()
	if not allOn("shootOn") or not canShoot() then
		ast.status = allOn("shootOn") and "รอ (ไม่อยู่ในภารกิจ / ถือปืนไม่ได้)" or "ปิดอยู่"
		releaseFire()
		return
	end
	local range = weaponRange()
	if not range then releaseFire() return end
	range = math.min(range, tonumber(e.shootRange) or 300)
	local from = CC.aimCFrame.Position
	local fx = workspace:FindFirstChild("ZY_Effects")
	rayParams.FilterDescendantsInstances = {workspace.CurrentCamera, fx, char()}
	local okT = pcall(ZR.targets, recs)
	if not okT then releaseFire() return end
	local cands = {}
	for _, r in ipairs(recs) do
		if r.position and not r.thrall and (e.shootBoss or not (r.cfg and r.cfg.Boss)) then
			local d = (r.position - from).Magnitude
			if d > 1 and d <= range + 4 then cands[#cands + 1] = {r = r, d = d} end
		end
	end
	table.sort(cands, function(a, b) return a.d < b.d end)
	local best, bestD, bestP
	for i = 1, math.min(#cands, 25) do
		local c = cands[i]
		for _, p in ipairs(aimPoints(c.r)) do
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
	if ast.target ~= best.id then ast.locks += 1 end
	ast.target, ast.dist = best.id, bestD
	local dir = (bestP - from).Unit
	pcall(CC.face, dir, math.asin(math.clamp(dir.Y, -1, 1)))
	WC.autoFire = true
	ast.setFire = true
	ast.status = ("ยิง %s ห่าง %d studs"):format(tostring(best.cfg and best.cfg.Name or best.kind or "ซอมบี้"), math.floor(bestD))
end
pcall(function() RunService:UnbindFromRenderStep("ZDZ_Aim" .. G) end)
RunService:BindToRenderStep("ZDZ_Aim" .. G, Enum.RenderPriority.Camera.Value - 2, function()
	if not alive() then return end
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
local function pressAction(id)
	local word = BindsC and select(2, pcall(BindsC.word, id))
	local kc = type(word) == "string" and Enum.KeyCode[word]
	if not kc then return false end
	VIM:SendKeyEvent(true, kc, false, game)
	task.wait(0.05)
	VIM:SendKeyEvent(false, kc, false, game)
	return true
end
local function abilityReady(id)
	if id == "Ability" then
		local r = tonumber(attr("AbilityQReady")) or 0
		return r <= workspace:GetServerTimeNow()
	elseif id == "Ultimate" then
		return (tonumber(attr("AbilityCharge")) or 0) >= 100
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
local groundBusy = 0   -- >0 while a hop / prompt press needs the character on the ground (hover pauses)
getgenv().__ZDZDBG.pst = pst
local function takenByMe(m)
	return string.find("," .. tostring(m:GetAttribute("Taken") or "") .. ",", "," .. plr.UserId .. ",", 1, true) ~= nil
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
					local ok = hopTo(m:GetPivot().Position, function() return takenByMe(m) or not m.Parent end)
					if ok then
						pst.got += 1
					else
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
						local ok = hopTo(part.Position, function()
							pcall(fireproximityprompt, pp)
							return takenByMe(box) or not pp.Enabled or not box.Parent
						end, 2)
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
local ost = {status = "ปิดอยู่", prompts = 0, caches = 0, path = nil, wp = 0, goal = nil, lastCalc = 0, lastProg = 0,
	bestD = math.huge, log = {}}
getgenv().__ZDZDBG.ost = ost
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
		if pp.Parent and pp.Enabled and not SKIP_PROMPT[string.upper(pp.ActionText or "")] then
			local isCache = tostring(pp.ObjectText):lower():find("cache") ~= nil
			if not onlyCache or isCache then
				local pos = promptPos(pp)
				if pos and (pos - origin).Magnitude <= radius then
					local root = char() and char():FindFirstChild("HumanoidRootPart")
					groundBusy += 1
					if root and e.hoverOn then
						root.CFrame = CFrame.new(pos + Vector3.new(0, 3, 0))
						root.AssemblyLinearVelocity = Vector3.zero
						task.wait(0.1)
					elseif root and (pos - root.Position).Magnitude > (pp.MaxActivationDistance or 10) - 1 then
						local h = hum()
						if h then h:MoveTo(pos) end
						local t0 = os.clock()
						while os.clock() - t0 < 4 and root.Parent and (pos - root.Position).Magnitude > (pp.MaxActivationDistance or 10) - 2 do task.wait(0.1) end
					end
					local okHold = holdPrompt(pp)
					groundBusy -= 1
					if okHold then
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
	if e.hoverOn then
		local flat = Vector3.new(goal.X - root.Position.X, 0, goal.Z - root.Position.Z)
		if flat.Magnitude > 0.5 then
			root.CFrame = root.CFrame + flat.Unit * math.min(flat.Magnitude, 25)
			root.AssemblyLinearVelocity = Vector3.zero
		end
		return
	end
	if e.objMove == "Teleport" then
		local step = math.min(d, 40)
		root.CFrame = CFrame.new(root.Position + (goal - root.Position).Unit * step + Vector3.new(0, 1, 0))
		root.AssemblyLinearVelocity = Vector3.zero
		return
	end
	local now = os.clock()
	if d < ost.bestD - 1.5 then ost.bestD, ost.lastProg = d, now end
	local stuck = now - ost.lastProg > 2.5
	if not ost.path or ost.goal ~= goal or now - ost.lastCalc > 4 or stuck then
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
		if inMission and h and h.Health > 0 and not (CC and CC.picking) then
			if allOn("cacheOn") then
				local root = char() and char():FindFirstChild("HumanoidRootPart")
				if root then pcall(usePromptsNear, root.Position, 45, true) end
			end
			if allOn("objOn") then
				local goal = workspace:GetAttribute("ZY_ObjectivePos")
				local root = char() and char():FindFirstChild("HumanoidRootPart")
				if typeof(goal) == "Vector3" and root then
					local d = (goal - root.Position).Magnitude
					if e.hoverOn then d = Vector3.new(goal.X - root.Position.X, 0, goal.Z - root.Position.Z).Magnitude end
					ost.status = ("%s · %d m · %s"):format(tostring(workspace:GetAttribute("ZY_Objective") or "-"), math.floor(d),
						tostring(workspace:GetAttribute("ZY_Phase") or "-"))
					if d > 9 then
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
		end
		task.wait(e.objMove == "Teleport" and 0.15 or 0.1)
	end
end)

-- ------------------------------------------------------------------ hover above the horde
-- keeps the character a fixed height above the ground under it (or above the nearest zombie), so walkers and
-- runners can't reach. Spitters' acid, jumpers and bosses still land hits. Pauses while a hop / prompt needs the ground.
local hst = {status = "ปิดอยู่"}
getgenv().__ZDZDBG.hst = hst
local downParams = RaycastParams.new()
downParams.FilterType = Enum.RaycastFilterType.Exclude
-- floor under the character (cast from the character, not from the sky, so indoors it finds the floor, not the
-- roof) and the room left above it, so the hover never pushes into a ceiling
local function groundBelow(x, y, z)
	local zf = workspace:FindFirstChild("ZY_Zombies")
	downParams.FilterDescendantsInstances = {char(), workspace.CurrentCamera, workspace:FindFirstChild("ZY_Effects"), zf}
	local hit = workspace:Raycast(Vector3.new(x, y + 1, z), Vector3.new(0, -400, 0), downParams)
	if not hit then return nil, nil end
	local gy = hit.Position.Y
	local up = workspace:Raycast(Vector3.new(x, gy + 3, z), Vector3.new(0, 60, 0), downParams)
	return gy, up and (up.Position.Y - gy) or math.huge
end
local hoverConn = RunService.Heartbeat:Connect(function()
	if not alive() then return end
	if not (e.hoverOn and inMission) then hst.status = "ปิดอยู่" return end
	if groundBusy > 0 or (CC and CC.picking) then hst.status = "ลงพื้นชั่วคราว" return end
	local c = char()
	local root = c and c:FindFirstChild("HumanoidRootPart")
	local h = hum()
	if not root or not h or h.Health <= 0 then return end
	local x, z = root.Position.X, root.Position.Z
	if e.hoverMode == "Zombie" and not allOn("objOn") then
		local best, bd
		pcall(ZR.targets, recs)
		for _, r in ipairs(recs) do
			if r.position and not r.thrall then
				local dd = (Vector3.new(r.position.X, 0, r.position.Z) - Vector3.new(x, 0, z)).Magnitude
				if dd < 120 and (not bd or dd < bd) then best, bd = r, dd end
			end
		end
		if best then
			local step = math.min(bd, 3)
			local dir = Vector3.new(best.position.X - x, 0, best.position.Z - z)
			if dir.Magnitude > 0.1 then x, z = x + dir.Unit.X * step, z + dir.Unit.Z * step end
		end
	end
	local want = tonumber(e.hoverHeight) or 15
	local gy, room = groundBelow(x, root.Position.Y, z)
	if not gy then return end
	local lift = math.min(want, (room or math.huge) - 4)
	if lift < 5 then hst.status = "เพดานต่ำ เดินบนพื้น" return end
	local ty = gy + lift
	root.CFrame = CFrame.new(x, ty, z) * (root.CFrame - root.CFrame.Position)
	root.AssemblyLinearVelocity = Vector3.zero
	hst.status = ("ลอยสูง %d studs เหนือพื้น"):format(math.floor(ty - gy))
end)
conns[#conns + 1] = hoverConn

-- ------------------------------------------------------------------ upgrades
local RAR_RANK = {}
for k, v in pairs(UpgCfg.Rarities or {}) do RAR_RANK[k] = tonumber(type(v) == "table" and (v.Order or v.Rank) or nil) end
for i, k in ipairs(UpgCfg.RarityOrder or {}) do RAR_RANK[k] = RAR_RANK[k] or i end
local lastPickId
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
						local r = type(c) == "table" and (RAR_RANK[c[2]] or 0) or 0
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
		if allOn("replayOn") and inMission and os.clock() - mst.lastReplay > 4 and findButton("ZY_Mission", "Replay") then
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
		if e.startOn and inHQ and os.clock() - mst.lastStart > 25 and not curling() then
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
GL:Label({Text = "ต้องยืนบนที่ยกเวทเอง (ขึ้น CLICK TO TRAIN FASTER!)\nกด " .. tostring(StrengthCfg.Clicks or 6) .. " ครั้ง/วิ เท่าที่เกมรับได้\nRebirth รีเซ็ต Strength แต่ได้ +3 Skill Point และฝึกได้ไวขึ้น"})
local GR = Tabs.Gym:Section({Side = "Right"})
GR:Header({Text = "สถานะ"})
local gymLbl = GR:Label({Text = "-"})

-- shoot
local SL = Tabs.Shoot:Section({Side = "Left"})
SL:Header({Text = "Auto Shoot"})
SL:Toggle({Name = "Auto Shoot (หันเล็งซอมบี้ใกล้สุด + ยิงเอง)", Default = e.shootOn, Callback = function(v) e.shootOn = v; sv() end}, "ZDZShoot")
preset(SL, "เล็งที่", {"Head", "Body"}, function(v) return v == "Head" and "หัว (Headshot)" or "ลำตัว" end, e.aimPart, "ZDZAimPart", function(v) e.aimPart = v end)
preset(SL, "ระยะสูงสุด (ไม่เกินระยะปืน)", {60, 100, 150, 200, 300}, function(v) return v .. " studs" end, e.shootRange, "ZDZRange", function(v) e.shootRange = v end)
SL:Toggle({Name = "ยิงบอสด้วย", Default = e.shootBoss, Callback = function(v) e.shootBoss = v; sv() end}, "ZDZBoss")
SL:Header({Text = "กระสุน & สกิล"})
SL:Toggle({Name = "Auto Reload (แม็กหมดรีโหลดเอง)", Default = e.reloadOn, Callback = function(v) e.reloadOn = v; sv() end}, "ZDZReload")
SL:Toggle({Name = "└ เติมแม็กตอนว่าง (ไม่มีเป้า)", Default = e.reloadEarly, Callback = function(v) e.reloadEarly = v; sv() end}, "ZDZReloadEarly")
SL:Toggle({Name = "Auto ใช้สกิล Q เมื่อพร้อม", Default = e.useQ, Callback = function(v) e.useQ = v; sv() end}, "ZDZUseQ")
SL:Toggle({Name = "Auto ใช้ Ultimate E เมื่อเต็ม", Default = e.useE, Callback = function(v) e.useE = v; sv() end}, "ZDZUseE")
SL:Toggle({Name = "Auto ใช้ Gadget G เมื่อมีชาร์จ", Default = e.useG, Callback = function(v) e.useG = v; sv() end}, "ZDZUseG")
SL:Label({Text = "สกิลกดเฉพาะตอนล็อกเป้าอยู่ จะพุ่งไปทางซอมบี้ที่เล็ง"})
SL:Label({Text = "ยิงตามจังหวะปืนของเกม ไม่ยิงรัว\nยิงเฉพาะตัวที่มองเห็น (ไม่ทะลุกำแพง) และอยู่ในระยะปืน\nเดิน/ทำภารกิจเองได้ปกติ กล้องจะหันตามเป้า"})
local SR = Tabs.Shoot:Section({Side = "Right"})
SR:Header({Text = "สถานะ"})
local shootLbl = SR:Label({Text = "-"})

-- mission
local ML = Tabs.Mission:Section({Side = "Left"})
ML:Header({Text = "โหมด AFK ภารกิจ"})
ML:Toggle({Name = "⭐ ลงภารกิจแล้วทำทุกอย่างให้ (เปิดทุกอัน)", Default = e.allOn, Callback = function(v) e.allOn = v; sv() end}, "ZDZAll")
ML:Label({Text = "เปิดอันนี้อันเดียว = ยิง + รีโหลด + Q/E/G + เดินไปเป้าหมาย + กด F ที่เป้าหมาย\n+ เปิดกล่องอัปเกรด + เลือกการ์ด + เก็บกล่อง/Supply + Replay\n(ทำงานเฉพาะในเซิร์ฟภารกิจ ปุ่มย่อยข้างล่างไม่ต้องเปิด)"})
ML:Toggle({Name = "Auto เดินไปเป้าหมาย + กด F ที่เป้าหมาย", Default = e.objOn, Callback = function(v) e.objOn = v; sv() end}, "ZDZObj")
preset(ML, "วิธีไปเป้าหมาย", {"Walk", "Teleport"}, function(v) return v == "Walk" and "เดิน (หาทางเอง)" or "วาร์ปทีละ 40 studs" end, e.objMove, "ZDZObjMove", function(v) e.objMove = v end)
ML:Toggle({Name = "ลอยเหนือฝูงซอมบี้ (มือตีไม่ถึง)", Default = e.hoverOn, Callback = function(v) e.hoverOn = v; sv() end}, "ZDZHover")
preset(ML, "└ ความสูง", {8, 12, 15, 20, 30}, function(v) return v .. " studs" end, e.hoverHeight, "ZDZHoverH", function(v) e.hoverHeight = v end)
preset(ML, "└ ลอยตรงไหน", {"Route", "Zombie"}, function(v) return v == "Route" and "ตามทางไปเป้าหมาย" or "บนหัวซอมบี้ใกล้สุด (ตอนปิดเดินไปเป้าหมาย)" end,
	e.hoverMode, "ZDZHoverMode", function(v) e.hoverMode = v end)
ML:Label({Text = "ตัวที่พ่นกรด/กระโดด/บอส ยังโดนได้ · ลงพื้นเองตอนกด F / เก็บกล่อง\nเกมมี CheatLog: ลอยนานๆ เสี่ยงกว่าเดิน"})
ML:Toggle({Name = "Auto เปิดกล่องอัปเกรด (Upgrade cache) ใกล้ตัว", Default = e.cacheOn, Callback = function(v) e.cacheOn = v; sv() end}, "ZDZCache")
ML:Header({Text = "ในภารกิจ"})
ML:Toggle({Name = "Auto เลือกการ์ดอัปเกรด (แรร์สุด)", Default = e.pickOn, Callback = function(v) e.pickOn = v; sv() end}, "ZDZPick")
ML:Toggle({Name = "Auto Replay เมื่อจบภารกิจ", Default = e.replayOn, Callback = function(v) e.replayOn = v; sv() end}, "ZDZReplay")
ML:Toggle({Name = "Auto Continue (ช่วงพักระหว่างชั้น)", Default = e.continueOn, Callback = function(v) e.continueOn = v; sv() end}, "ZDZCont")
ML:Toggle({Name = "Auto เก็บกล่องของขวัญทั้งแมพ (วาร์ปไป-กลับ)", Default = e.presentOn, Callback = function(v) e.presentOn = v; sv() end}, "ZDZPresent")
ML:Toggle({Name = "Auto เก็บ Supply (วาร์ปไป-กลับ)", Default = e.supplyOn, Callback = function(v) e.supplyOn = v; sv() end}, "ZDZSupply")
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
		"ลอย: " .. hst.status,
		("กด F ที่เป้าหมาย %d · เปิดกล่องอัปเกรด %d"):format(ost.prompts, ost.caches),
		#ost.log > 0 and table.concat(ost.log, "\n", 1, math.min(#ost.log, 3)) or "",
		("เลือกอัปเกรด %d · Replay %d · Continue %d · เริ่มภารกิจ %d"):format(mst.picks, mst.replays, mst.continues, mst.starts),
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
		pcall(function() setText(gymLbl, gymText()) end)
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
