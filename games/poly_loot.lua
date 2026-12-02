-- [DRAGON] Poly Loot (placeId 124032631078772) -- mob / boss auto farm: target lock, orbit / behind / hit & run,
-- telegraph dodge, auto attack, auto skill, low-HP retreat. Move mode Walk / Tween / Teleport.
-- MacLib window, RightShift toggles it, settings persist (PolyLoot/state_<userId>.json).
--
-- How the game works (verified 2026-11-25 on Chekkadeiz / FrostV):
--   Mobs: workspace.Animal_Live.{Aggressors, Passives}; models named by GUID, attributes Animal, Tier
--     (Tiny/Small/Med/Large/Boss), Health, MaxHealth, Damage, AttackType. Model pivot = where it stands.
--   Attack: Weapon_Engine.Remotes.WeaponAttack:FireServer(step 1..3) per swing, FireServer(0) when the combo ends.
--     The server does the hitbox from the character's position/facing -> stand close and face the target.
--   Skills: Ability_Engine.Remotes.AbilityFired:FireServer(seq, name, targetPos); the server only accepts equipped
--     skills (player attributes AbilitySlot1..3) off cooldown; AbilityCastResult(seq, name, ok, reason, cd) answers.
--   Loot is granted on kill (the drops on the floor are visual only) -> nothing to pick up.
--   Mob attacks show "AttackBoxTelegraph" parts (CollectionService tag) before they land -> leave the box.
--   Anti-cheat: Movement_Client.MovementPathReporter streams the root position to the server every 0.2 s.
--     Short hops (< ~45 studs) passed; tweening 28-45 studs/s through town was snapped back 110-160 studs and
--     then reset to spawn; 60 studs/s killed the character. Walk (Humanoid:Move every frame + Pathfinding) is the default.

getgenv().__PLOOT = (getgenv().__PLOOT or 0) + 1
local G = getgenv().__PLOOT
pcall(function() if getgenv().__PLOOTW then getgenv().__PLOOTW:Unload() end end)
local function alive() return getgenv().__PLOOT == G end

local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local HS = game:GetService("HttpService")
local CS = game:GetService("CollectionService")
local RunService = game:GetService("RunService")
local PFS = game:GetService("PathfindingService")
local plr = Players.LocalPlayer

local ATTACK_GAME = "ท่าฟันของเกม (Tool:Activate)"
local ATTACK_REMOTE = "ยิง remote ตรง (ไม่มีท่า)"
local WeaponAttack = RS:WaitForChild("Weapon_Engine"):WaitForChild("Remotes"):WaitForChild("WeaponAttack")
local AbilityRemotes = RS:WaitForChild("Ability_Engine"):WaitForChild("Remotes")
local AbilityFired = AbilityRemotes:WaitForChild("AbilityFired")
local AbilityCastResult = AbilityRemotes:WaitForChild("AbilityCastResult")
local AnimalLive = workspace:WaitForChild("Animal_Live")

-- ------------------------------------------------------------------ settings
local SF = ("PolyLoot/state_%d.json"):format(plr.UserId)
local DEFAULTS = {
	farm = false, mobs = {}, bossOnly = false, passives = false, radius = 400,
	bossHunt = false, bossPick = {}, bossRange = 500, bossSeen = {}, bossSafe = true,
	autoBuy = false, buyPick = {}, buyEqRar = {}, buyKeep = 20000, buyTrip = true, merchantPos = nil,
	targetMode = "คุ้มที่สุด (ฟาร์มไวสุด)", pattern = "วนรอบตัว (Orbit)", moveMode = "Walk",
	tweenSpeed = 22, tpMax = 40, standDist = 5, orbitRadius = 7, orbitSpeed = 1.6,
	attack = true, swing = 0.55, attackMode = "ท่าฟันของเกม (Tool:Activate)", reach = 11, dodge = true, dodgeMargin = 3,
	skill = true, skillMode = "ใช้ทันทีที่คูลดาวน์หมด", healAt = 60,
	retreat = true, retreatAt = 35, resumeAt = 80, antiAfk = true, equip = true,
	loot = true, lootAlways = false, lootRadius = 80,
	sell = false, sellRar = {}, dismantle = false, disRar = {}, invEvery = 20, disMin = 3, disWhenFull = true, bagFree = 3,
	useAnchor = true, anchor = nil, anchorR = 150,
	speedOn = false, speedMult = 1.2,
	watchdog = true, wdTravel = 60, wdKill = 240, autoRejoin = true, wdReset = true,
	usePotion = true, useFood = true, healItemAt = 45, healItemGap = 6, deathLog = {},
	autoStats = false, statW = {Damage = 0, Health = 0, Defense = 0},
	claimQuest = true, claimIndex = true, claimPlaytime = true, claimDaily = true,
	stayInHeal = true, healMargin = 4,
	smart = true, smartDanger = 15, smartRange = 14, aura = true, learn = {},
}
local e = {}
pcall(function() if isfile and isfile(SF) then local t = HS:JSONDecode(readfile(SF)); if type(t) == "table" then e = t end end end)
for k, v in pairs(DEFAULTS) do if e[k] == nil then e[k] = v end end
if type(e.mobs) ~= "table" then e.mobs = {} end
if type(e.sellRar) ~= "table" then e.sellRar = {} end
if type(e.disRar) ~= "table" then e.disRar = {} end
if type(e.learn) ~= "table" then e.learn = {} end
if type(e.statW) ~= "table" then e.statW = {Damage = 0, Health = 0, Defense = 0} end
local function sv()
	pcall(function()
		if makefolder and not isfolder("PolyLoot") then makefolder("PolyLoot") end
		writefile(SF, HS:JSONEncode(e))
	end)
end

local st = {status = "ปิดอยู่", target = nil, kills = 0, skills = 0, dodges = 0, snaps = 0, loots = 0, last = {}, weapon = nil}
getgenv().__PLDBG = st   -- debug handle (status / current target)
local function log(s)
	table.insert(st.last, 1, os.date("%H:%M:%S") .. " " .. s)
	while #st.last > 8 do table.remove(st.last) end
end

-- ------------------------------------------------------------------ character
local function char()
	local c = plr.Character
	local hrp = c and c:FindFirstChild("HumanoidRootPart")
	local hum = c and c:FindFirstChildOfClass("Humanoid")
	if hrp and hum and hum.Health > 0 then return c, hrp, hum end
end
local function hpPct()
	local _, _, hum = char()
	return hum and hum.MaxHealth > 0 and hum.Health / hum.MaxHealth * 100 or 0
end
local function flat(v) return Vector3.new(v.X, 0, v.Z) end

-- keep the weapon in hand (the server swings whatever tool is equipped)
-- weapon tools carry WeaponId / InventorySerial attributes; food and potions don't. The old check took "holding any
-- tool" as armed, so an Apple left in hand after eating stayed there and the farm never swung again.
-- pickaxes are weapon tools too, but a 7-damage Wooden Pickaxe left in hand by Auto Gather is not what we fight with
local function isWeaponTool(t)
	return t ~= nil and t:IsA("Tool") and t:GetAttribute("WeaponId") ~= nil and not t.Name:find("Pickaxe") and t:GetAttribute("FishingRod") == nil
end
local busyUntil = 0     -- the farm loop doesn't swing / re-equip while we eat
local function ensureWeapon()
	local c, _, hum = char()
	if not c then return false end
	local held = c:FindFirstChildOfClass("Tool")
	if isWeaponTool(held) then
		st.weapon, st.weaponSerial = held.Name, held:GetAttribute("InventorySerial") or st.weaponSerial
		if st.fixHeld then st.fixHeld() end
		return true
	end
	if not e.equip or os.clock() < busyUntil then return false end
	local bp = plr:FindFirstChildOfClass("Backpack")
	local tool
	for _, t in ipairs(bp and bp:GetChildren() or {}) do
		if isWeaponTool(t) and (not st.weapon or t.Name == st.weapon) then tool = t break end
	end
	if tool then
		pcall(function() hum:EquipTool(tool) end)
		task.wait(0.3)
	elseif os.clock() - (st.reequipAt or 0) > 1.5 then
		-- the item in hand replaced the weapon tool: ask the server for the weapon back (same as the hotbar)
		st.reequipAt = os.clock()
		local w = st.weaponSerial
		pcall(function()
			local d = require(plr.PlayerScripts.Data_Client.PlayerData):WaitFor().Data
			local inv = d.Inventory and d.Inventory.Weapons or {}
			w = w or (d.Equipped and d.Equipped.Weapon)
			-- last equipped = a pickaxe (Auto Gather): fight with the strongest real weapon instead
			if not w or not inv[w] or tostring(inv[w].Id):find("Pickaxe") then
				local WD = require(RS.Weapon_Engine.Modules.WeaponDefs)
				local bv
				for serial, it in pairs(inv) do
					local def = WD[it.Id]
					if def and def.Type ~= "Pickaxe" and (not bv or (tonumber(def.Damage) or 0) > bv) then w, bv = serial, tonumber(def.Damage) or 0 end
				end
			end
		end)
		if w then pcall(function() RS.Inventory_Engine.Remotes.EquipRequest:FireServer(w) end) task.wait(0.4) end
	end
	return isWeaponTool(c:FindFirstChildOfClass("Tool"))
end
-- A weapon in OUR hand isn't enough: the server swings with what IT thinks we hold (PlayerData Equipped.Held).
-- After a map warp the weapon came back by a client-side EquipTool, Held stayed = Map, and every swing was ignored
-- (Rex / Skullcrab / Owl / even Cobras at full HP, 20+ min) until the character died. Weapon in hand + Held = some
-- non-weapon item (and we're not eating / mid-warp) -> put that item away the server way. Checked every second by
-- a loop in the farm section, and before swings.
st.fixHeld = function(force)
	if not force and (os.clock() < busyUntil or st.warping or os.clock() - (st.heldCheckAt or 0) < 1) then return end
	st.heldCheckAt = os.clock()
	local c = plr.Character
	local tool = c and c:FindFirstChildOfClass("Tool")
	if not isWeaponTool(tool) then return end
	pcall(function()
		local d = require(plr.PlayerScripts.Data_Client.PlayerData):WaitFor().Data
		local h = d.Equipped and d.Equipped.Held
		if h and not (d.Inventory and d.Inventory.Weapons and d.Inventory.Weapons[h]) then
			RS.Inventory_Engine.Remotes.UnequipRequest:FireServer(h)
			if os.clock() - (st.heldLogAt or 0) > 10 then
				st.heldLogAt = os.clock()
				log("เซิร์ฟเวอร์ยังคิดว่าถือของอื่น (แผนที่) อยู่ → เก็บเข้าตัว ไม่งั้นฟันไม่เข้า")
			end
		end
		-- the server's damage for our hits is the player attribute _EquippedWeaponDamage (set by ITS equip). A warp /
		-- client-side re-draw cleared it: swings "landed" but bosses took 0 (Rex 1.8B, Skullcrab, Owl stayed at full HP
		-- for an hour; only abilities still killed mobs). EquipRequest(weapon) puts it straight back (nil -> 1.04M)
		if plr:GetAttribute("_EquippedWeaponDamage") == nil and os.clock() - (st.dmgFixAt or 0) > 2 then
			st.dmgFixAt = os.clock()
			local w = tool:GetAttribute("InventorySerial") or (d.Equipped and d.Equipped.Weapon)
			if w then
				RS.Inventory_Engine.Remotes.EquipRequest:FireServer(w)
				if os.clock() - (st.dmgLogAt or 0) > 10 then
					st.dmgLogAt = os.clock()
					log("เซิร์ฟเวอร์ลืมดาเมจอาวุธ (_EquippedWeaponDamage) → ใส่อาวุธใหม่ผ่านเซิร์ฟเวอร์")
				end
			end
		end
	end)
end

-- ------------------------------------------------------------------ mobs
local function mobAlive(m)
	return m and m.Parent and (tonumber(m:GetAttribute("Health")) or 0) > 0
end
-- where the SERVER has the mob: the motion attributes (_MoveStartPos/_MoveTargetPos/_MoveStartTime/_MoveSpeed/_State),
-- same as the weapon Hitbox module. The client model can lag far behind (Skullcrab's model stood 12.6 studs from its
-- real spot, Cursed Owl leaps at speed 80): we faced and swung at the model and never landed a hit on a boss
local mobPos
do
	local MS
	pcall(function() MS = require(RS:WaitForChild("Animal_Engine"):WaitForChild("MotionSnapshot")) end)
	mobPos = function(m)
		if MS then
			local ok, p = pcall(MS.ReadPosition, m)
			if ok and typeof(p) == "Vector3" then return p end
		end
		return m:GetPivot().Position
	end
	st.mobCF = function(m)
		if MS then
			local ok, cf = pcall(MS.ReadCFrame, m)
			if ok and typeof(cf) == "CFrame" then return cf end
		end
		return m:GetPivot()
	end
end
local function mobKinds()
	local seen, list = {}, {}
	for _, f in ipairs({"Aggressors", "Passives"}) do
		local folder = AnimalLive:FindFirstChild(f)
		if folder then
			for _, m in ipairs(folder:GetChildren()) do
				local a = m:GetAttribute("Animal")
				if a and not seen[a] then seen[a] = true; list[#list + 1] = a end
			end
		end
	end
	for a in pairs(e.mobs) do if not seen[a] then list[#list + 1] = a end end
	table.sort(list)
	return list
end
local function wanted(m)
	if not mobAlive(m) then return false end
	if st.tw then
		if st.tw.kind ~= "vd" then return m:GetAttribute("_TowerRun") == st.tw.run end
		local dr = m:GetAttribute("_DungeonRun")
		if dr ~= nil then return dr == st.tw.run end
		local hc = plr.Character
		local hh = hc and hc:FindFirstChild("HumanoidRootPart")
		if not hh then return false end
		local p = mobPos(m)
		local boss = m:GetAttribute("Tier") == "Boss"
		return flat(p - hh.Position).Magnitude < (boss and 400 or 260) and math.abs(p.Y - hh.Position.Y) < (boss and 90 or 40)
	end
	if e.bossOnly and m:GetAttribute("Tier") ~= "Boss" then return false end
	local any = next(e.mobs) ~= nil
	if any and not e.mobs[m:GetAttribute("Animal") or ""] then return false end
	-- a mob standing in Ignarok's Rift (st.rift, see the rift watcher): fighting it = 5 s inside = pulled into the arena
	if st.rift and m:GetAttribute("Tier") ~= "Boss" then
		local ok, p = pcall(function() return m:GetPivot().Position end)
		if ok and ((p - st.rift) * Vector3.new(1, 0, 1)).Magnitude < 45 then return false end
	end
	return true
end
-- farm spot: only mobs within anchorR of it count, and after a death / respawn we walk back to it
local function anchorPos()
	if st.tw then return nil end
	local a = e.useAnchor and e.anchor
	return type(a) == "table" and tonumber(a[1]) and Vector3.new(a[1], a[2], a[3]) or nil
end
local function setAnchor(pos)
	e.anchor = pos and {math.floor(pos.X * 10) / 10, math.floor(pos.Y * 10) / 10, math.floor(pos.Z * 10) / 10} or nil
	sv()
end
-- "fastest farm" targeting: value of going for mob X = XP per second (each mob's _RolledXP attribute) of the short route X -> nearest neighbour
-- -> ... (up to 4 mobs, hops < 45 studs), time = run time (distance / run speed) + kill time (HP / our measured DPS).
-- One lone mob far away loses to two mobs standing together in the other direction.
local SMART_TARGET = "คุ้มที่สุด (ฟาร์มไวสุด)"
local dpsStat = {dmg = 0, time = 0, t = nil, h = 0, at = 0}
local function myDps() return (dpsStat.dmg + 1200 * 8) / (dpsStat.time + 8) end   -- 1200/s prior, ~8 s weight
local function runSpeed() return 20 * ((e.speedOn and e.speedMult) or 1) * 0.85 end  -- 0.85: paths aren't straight
local function mobHp(m) return tonumber(m:GetAttribute("Health")) or 0 end
local function mobXp(m) return tonumber(m:GetAttribute("_RolledXP")) or 1 end
-- a kill takes at least one swing (~0.6 s) even when the hit one-shots it
local function killTime(m, dps) return math.max(mobHp(m) / dps, 0.6) end
-- mobs we couldn't damage (on a ledge above us / behind rock): ignored for a while
local skipUntil = setmetatable({}, {__mode = "k"})
local NEAR_R = 90     -- picked mobs this close always count, farm spot or not
local CLOSE_R = 35    -- a picked mob this close is fought before anything farther (smart mode included)
local function candidates_(hrp)
	local anchor = anchorPos()
	local list = {}
	local folders = {AnimalLive:FindFirstChild("Aggressors")}
	if e.passives or st.tw then folders[#folders + 1] = AnimalLive:FindFirstChild("Passives") end
	local radius = st.tw and 400 or e.radius
	for _, folder in ipairs(folders) do
		for _, m in ipairs(folder and folder:GetChildren() or {}) do
			if wanted(m) and not ((skipUntil[m] or 0) > os.clock()) then
				local mp = mobPos(m)
				local d = (mp - hrp.Position).Magnitude
				-- with a farm spot: mobs around the spot, plus any picked mob near us (don't run past one standing
				-- 70 studs away to the spot circle). Moths spread 180+ studs from the spot: with 50 here half of them
				-- were ignored and the bot walked away from them.
				if (anchor and (flat(mp - anchor).Magnitude <= e.anchorR or (d <= NEAR_R and math.abs(mp.Y - hrp.Position.Y) < 20)))
					or (not anchor and d <= radius) then
					list[#list + 1] = {m = m, p = mp, d = d}
				end
			end
		end
	end
	return list
end
local function routeValue(fromPos, first, pool)
	local speed, dps = runSpeed(), myDps()
	local used = {[first.m] = true}
	local pos = first.p
	local time = flat(pos - fromPos).Magnitude / speed + killTime(first.m, dps)
	local n = mobXp(first.m)
	for _ = 1, 3 do
		local nb, nd
		for _, c in ipairs(pool) do
			if not used[c.m] then
				local d = flat(c.p - pos).Magnitude
				if d < 45 and (not nd or d < nd) then nb, nd = c, d end
			end
		end
		if not nb then break end
		used[nb.m] = true
		time += nd / speed + killTime(nb.m, dps)
		n += mobXp(nb.m)
		pos = nb.p
	end
	return n / math.max(time, 0.1)
end
local function pickTarget(hrp)
	local list = candidates_(hrp)
	if st.tw then
		local best, bs
		for _, a in ipairs(list) do
			local n = 0
			for _, b in ipairs(list) do if b ~= a and flat(b.p - a.p).Magnitude < 14 then n += 1 end end
			local sc = (tonumber(plr:GetAttribute("VDGreed")) or 0) >= 2 and (a.d + n * 6) or (a.d - n * 6)
			if not bs or sc < bs then best, bs = a.m, sc end
		end
		return best
	end
	if e.targetMode == SMART_TARGET then
		table.sort(list, function(a, b) return a.d < b.d end)
		local pool = {}
		for i = 1, math.min(#list, 25) do pool[i] = list[i] end
		-- a mob right next to us goes first: the XP/s route math liked a wounded mob 150 studs away (kill time looks
		-- tiny) and the bot walked past Moths standing beside it. Only the close ones compete then.
		local closeOnly = pool[1] and pool[1].d <= CLOSE_R
		local best, bestV
		for _, c in ipairs(pool) do
			if not closeOnly or c.d <= CLOSE_R * 1.7 then
				local v = routeValue(hrp.Position, c, pool)
				if not bestV or v > bestV then best, bestV = c.m, v end
			end
		end
		return best, bestV, pool
	end
	local best, bestScore
	for _, c in ipairs(list) do
		local hp = mobHp(c.m)
		local score = (e.targetMode == "เลือดน้อยสุด" and hp) or (e.targetMode == "เลือดมากสุด" and -hp) or c.d
		if not bestScore or score < bestScore then best, bestScore = c.m, score end
	end
	return best
end

local bossTargetScan
-- boss hunt: a picked boss (Tier = Boss) alive within bossRange of us or of the farm spot takes over from the normal
-- target until it dies; then the farm goes back to its mobs / spot. Every boss seen is remembered for the picker.
local function bossTarget(hrp)
	if not e.bossHunt or st.tw then st.bossLock = nil return nil end
	-- keep the boss we already went for: re-deciding every tick at the edge of bossRange flipped boss <-> gathering
	local lk = st.bossLock
	if lk and mobAlive(lk) and e.bossPick[tostring(lk:GetAttribute("Animal") or "?")] then
		local ok, p = pcall(function() return mobPos(lk) end)
		if ok and (p - hrp.Position).Magnitude <= e.bossRange + 250 then return lk end
	end
	st.bossLock = nil
	local best = bossTargetScan(hrp)
	st.bossLock = best
	return best
end
bossTargetScan = function(hrp)
	local anchor = anchorPos()
	local best, bd
	for _, f in ipairs({"Aggressors", "Passives"}) do
		local folder = AnimalLive:FindFirstChild(f)
		for _, m in ipairs(folder and folder:GetChildren() or {}) do
			if m:GetAttribute("Tier") == "Boss" and mobAlive(m) then
				local kind = tostring(m:GetAttribute("Animal") or "?")
				if not e.bossSeen[kind] then e.bossSeen[kind] = true; sv() end
				-- only the bosses picked by name: TripleCobra has ~1.4M HP, "any boss" would park us on it
				local _, _, hum = char()
				-- one hit of it kills us (TripleCobra hits ~13k): walking there only feeds the death loop
				local lethal = e.bossSafe and hum and (tonumber(m:GetAttribute("Damage")) or 0) >= hum.MaxHealth * 0.9
				if lethal and e.bossPick[kind] and st.bossSkip ~= kind then
					st.bossSkip = kind
					log(("ข้ามบอส %s: ตีทีละ %s แต่เลือดเต็มเรา %d (ปิด 'ข้ามบอสที่ตีทีเดียวตาย' ถ้าจะไปจริง)"):format(kind,
						tostring(m:GetAttribute("Damage")), hum.MaxHealth))
				end
				if e.bossPick[kind] and not lethal and not ((skipUntil[m] or 0) > os.clock()) then
					local ok, p = pcall(function() return mobPos(m) end)
					if ok then
						local d = (p - hrp.Position).Magnitude
						local da = anchor and flat(p - anchor).Magnitude or d
						if math.min(d, da) <= e.bossRange and (not bd or d < bd) then best, bd = m, d end
					end
				end
			end
		end
	end
	return best
end
local function bossKinds()
	local seen, list = {}, {}
	for k in pairs(e.bossSeen) do seen[k] = true end
	for k in pairs(e.bossPick) do seen[k] = true end
	-- every boss the game defines (Animal_Engine.Config), not only the ones streamed in near us so far
	pcall(function()
		local AC = require(RS.Animal_Engine.Config)
		for _, n in ipairs(AC.AnimalNames()) do
			local d = AC.Get(n)
			if type(d) == "table" and d.Tier == "Boss" then seen[n] = true end
		end
	end)
	for _, f in ipairs({"Aggressors", "Passives"}) do
		local folder = AnimalLive:FindFirstChild(f)
		for _, m in ipairs(folder and folder:GetChildren() or {}) do
			if m:GetAttribute("Tier") == "Boss" and m:GetAttribute("Animal") then seen[m:GetAttribute("Animal")] = true end
		end
	end
	for k in pairs(seen) do list[#list + 1] = k end
	table.sort(list)
	return list
end

-- ------------------------------------------------------------------ movement
-- tween/teleport goals are applied on Heartbeat; walk = Humanoid:Move(dir) every frame, like holding W: the game's
-- Movement_Client.Animate reads Humanoid.MoveDirection, which MoveTo() leaves at zero (legs slid without stepping)
local mover = {goal = nil, mode = nil, walk = nil}
-- the PlayerModule's ControlModule calls Humanoid:Move(zero) every frame while no key is held -> switch it off while
-- the script walks, give it back when farming stops
local Controls
pcall(function() Controls = require(plr.PlayerScripts:WaitForChild("PlayerModule", 5)):GetControls() end)
local controlsOff = false
-- a respawn brings the ControlModule back (it zeroes Humanoid:Move every frame) -> disable it again next walk
plr.CharacterAdded:Connect(function() controlsOff = false end)
local controlsAt = 0
local faceGoal, faceUntil   -- smooth facing target (see face / the walk render step)
-- Manual override: any movement key / left stick / touch stick = the player takes over, the bot stops steering until
-- 4 s after the last input. (Before, Walk mode switched the ControlModule off and the player's keys did nothing.)
local manualUntil = 0
local manualInput, manual, setControls
do
	local UIS = game:GetService("UserInputService")
	-- WASD only: the arrow keys also turn the camera, and checking them paused the bot every time the player looked
	-- around ("ยืนนิ่ง"). A real move by any input still shows up in the ControlModule's move vector below.
	local MOVE_KEYS = {Enum.KeyCode.W, Enum.KeyCode.A, Enum.KeyCode.S, Enum.KeyCode.D}
	manualInput = function()
		if UIS:GetFocusedTextBox() then return false end
		local okV, mv = pcall(function() return Controls and Controls:GetMoveVector() end)
		if okV and typeof(mv) == "Vector3" and mv.Magnitude > 0.1 then st.manualWhy = "move" return true end
		for _, k in ipairs(MOVE_KEYS) do if UIS:IsKeyDown(k) then st.manualWhy = k.Name return true end end
		for _, gp in ipairs(UIS:GetConnectedGamepads()) do
			for _, s in ipairs(UIS:GetGamepadState(gp)) do
				if s.KeyCode == Enum.KeyCode.Thumbstick1 and s.Position.Magnitude > 0.35 then st.manualWhy = "stick" return true end
			end
		end
		return false
	end
	manual = function() return os.clock() < manualUntil end
	local function mountedNow()
		local c = plr.Character
		return c ~= nil and c:GetAttribute("Mounted") == true
	end
	local function ctlEnabled()
		local ok, v = pcall(function() return Controls.activeController == nil or Controls.activeController.enabled ~= false end)
		return not ok or v
	end
	-- The ControlModule is never switched off any more (that was the "ขาแข็ง": keys dead while the bot walked, and
	-- stuck dead after a respawn / rejoin / old copy unloading). Our walking runs in a render step bound right AFTER the
	-- ControlModule's own step, so our Humanoid:Move wins the frame while the player's keys stay live.
	-- setControls(...) is kept for helper scripts; any call only repairs a ControlModule something else left off.
	setControls = function(_)
		if not Controls or os.clock() - controlsAt < 0.5 then return end
		controlsAt = os.clock()
		if controlsOff or (not ctlEnabled() and not mountedNow()) then
			controlsOff = false
			pcall(function() Controls:Enable() end)
		end
	end
end
-- [NAV BEGIN] generated from polyloot_nav.lua by sync_plnav.py -- edit that file, not this block
local Nav = (function()
-- Poly Loot NavMap: multi-layer grid (the cave runs under the mountains, bridges over rivers), scanned tile by tile
-- (StreamingEnabled: each tile is streamed in first), A* + string-pull. Saved to PolyLoot/nav/<name>.json.
-- Cell = 3 studs. A column holds up to 8 standable floors (top-down raycasts that keep going below every hit).
-- Each floor stores 8 "blocked" bits, one per neighbour direction (waist-height rays both ways, headroom for jumps).
local Nav = {}
do
	local HS = game:GetService("HttpService")
	local Players = game:GetService("Players")
	local DIR = "PolyLoot/nav/"
	local CELL = 3
	local MAXL = 8
	local WALK_UP = 2.0    -- climb without jumping between orthogonal cells (ramps sample ~2 per cell)
	local JUMP_UP = 5.5    -- ledge we can jump onto (JumpPower 50 clears ~7)
	local DROP = 12        -- max drop we walk off
	local HEAD = 5         -- clear space a floor needs above it
	local TILE = 64        -- columns per scan tile side (192 studs)
	Nav.SCAN_V = 3   -- maps saved by an older scanner are ignored (rescan); v3: bounds cover the jungle / dark forest
	Nav.maps = {}
	-- town + fields + cave + jungle (TripleCobra -305,-1418) + dark forest; v2 stopped at x -160 and bosses past it
	-- fell back to Roblox Pathfinding
	Nav.BOUNDS = {x0 = -620, z0 = -2380, x1 = 1200, z1 = 500, top = 420, bot = 30}

	-- direction n (1..8) <-> bit 2^(n-1)
	local DIRS = {{1, 0}, {0, 1}, {-1, 0}, {0, -1}, {1, 1}, {-1, 1}, {-1, -1}, {1, -1}}
	local DIRN = {}
	for n, d in ipairs(DIRS) do DIRN[d[1] * 3 + d[2]] = n end

	local function decode(d)
		local hts, wall = {}, {}
		for l = 1, MAXL do hts[l], wall[l] = {}, {} end
		local k = 0
		for col in (d.cols .. ","):gmatch("([^,]*),") do
			k += 1
			if col ~= "" then
				local l = 0
				for h, w in col:gmatch("(%-?%d+):(%x%x)") do
					l += 1
					hts[l][k] = tonumber(h) / 10 + d.base
					wall[l][k] = tonumber(w, 16)
				end
			end
		end
		local m = {name = d.name, cell = d.cell, x0 = d.x0, z0 = d.z0, w = d.w, h = d.h, base = d.base, top = d.top or 420,
			bot = d.bot or 30, hts = hts, wall = wall, bad = {}, edge = {}, nodes = d.nodes, scanned = d.scanned, tiles = {},
			tx = math.ceil(d.w / TILE), tz = math.ceil(d.h / TILE)}
		if type(d.tiles) == "string" and #d.tiles == m.tx * m.tz then
			for t = 1, #d.tiles do m.tiles[t] = d.tiles:sub(t, t) end
		else
			-- older file: a tile with any floor counts as scanned, an empty one as unknown
			for k = 1, d.w * d.h do
				if hts[1][k] then
					local i, j = (k - 1) % d.w, (k - 1) // d.w
					m.tiles[(j // TILE) * m.tx + i // TILE + 1] = "1"
				end
			end
		end
		return m
	end

	function Nav.load(name)
		if Nav.maps[name] then return Nav.maps[name] end
		local path = DIR .. name .. ".json"
		if not (isfile and isfile(path)) then return nil end
		local ok, d = pcall(function() return HS:JSONDecode(readfile(path)) end)
		if not ok or type(d) ~= "table" or not d.cols or (d.v or 1) < Nav.SCAN_V then return nil end
		local m = decode(d)
		Nav.maps[name] = m
		return m
	end

	-- has the scan tile under p been scanned (not still "0" = never loaded)?
	function Nav.tileReady(m, p)
		local i = math.floor((p.X - m.x0) / CELL + 0.5)
		local j = math.floor((p.Z - m.z0) / CELL + 0.5)
		if i < 0 or j < 0 or i >= m.w or j >= m.h then return false end
		local t = (j // TILE) * m.tx + i // TILE + 1
		return (m.tiles[t] or "0") ~= "0"
	end

	function Nav.inside(m, p)
		local i = math.floor((p.X - m.x0) / CELL + 0.5)
		local j = math.floor((p.Z - m.z0) / CELL + 0.5)
		return i >= 0 and j >= 0 and i < m.w and j < m.h
	end

	-- floor of column k nearest to y within [y - DROP, y + up] (the same rule the scanner used for wall bits)
	local function layerTo(m, k, y, up)
		local best, bd
		for l = 1, MAXL do
			local h = m.hts[l][k]
			if not h then break end
			local dh = h - y
			if dh <= up and dh >= -(m.relax or DROP) and (not bd or math.abs(dh) < bd) then best, bd = l, math.abs(dh) end
		end
		return best
	end

	-- hazards (lava pools, Lava_Engine.Zones.Surfaces(): touching one throws you and burns every 0.5 s; the scan saw
	-- them as plain floor and trips to Rex walked straight through). Nav.hazards = {{cf = CFrame, half = Vector3}},
	-- filled by the main script; a floor inside one is never stepped ONTO (stepping out of one is fine)
	Nav.hazards = {}
	local function hazardAt(m, k2, l2, ni, nj)
		if #Nav.hazards == 0 then return false end
		m.hz = m.hz or {}
		local key = k2 * MAXL + l2
		local v = m.hz[key]
		if v == nil then
			v = false
			local p = Vector3.new(m.x0 + ni * CELL, m.hts[l2][k2], m.z0 + nj * CELL)
			for _, h in ipairs(Nav.hazards) do
				if h.r then
					local c = h.cf.Position
					if Vector2.new(p.X - c.X, p.Z - c.Z).Magnitude <= h.r and math.abs(p.Y - c.Y) <= h.half.Y then v = true break end
				else
					local lp = h.cf:PointToObjectSpace(p)
					if math.abs(lp.X) <= h.half.X and math.abs(lp.Z) <= h.half.Z and math.abs(lp.Y) <= h.half.Y then v = true break end
				end
			end
			m.hz[key] = v
		end
		return v
	end

	-- legal step from floor (i,j,l) in direction (di,dj)? -> neighbour layer, isJump
	local step
	step = function(m, i, j, l, di, dj, walkOnly)
		local ni, nj = i + di, j + dj
		if ni < 0 or nj < 0 or ni >= m.w or nj >= m.h then return nil end
		local k = j * m.w + i + 1
		local y = m.hts[l][k]
		if not y then return nil end
		local diag = di ~= 0 and dj ~= 0
		local k2 = nj * m.w + ni + 1
		local l2 = layerTo(m, k2, y, diag and WALK_UP * 1.42 or JUMP_UP)
		if not l2 then return nil end
		if hazardAt(m, k2, l2, ni, nj) then return nil end
		local n = DIRN[di * 3 + dj]
		local farDrop = m.relax and m.hts[l2][k2] - y < -DROP
		if not farDrop and bit32.band(m.wall[l][k] or 0, bit32.lshift(1, n - 1)) ~= 0 then return nil end
		local bt = m.bad[((k - 1) * MAXL + l - 1) * 8 + n]
		if bt and (bt == true or os.clock() - bt < 300) then return nil end   -- "bad" marks expire after 5 min
		local dh = m.hts[l2][k2] - y
		if walkOnly and dh > WALK_UP then return nil end
		if diag then
			-- no corner cutting: both orthogonal legs must be walkable
			local la = step(m, i, j, l, di, 0, true)
			if not la or not step(m, i + di, j, la, 0, dj, true) then return nil end
			local lb = step(m, i, j, l, 0, dj, true)
			if not lb or not step(m, i, j + dj, lb, di, 0, true) then return nil end
		end
		return l2, dh > WALK_UP, dh < -DROP and -dh or nil
	end
	Nav.step = step

	local function isEdge(m, i, j, l)
		local key = ((j * m.w + i) * MAXL + l)
		local v = m.edge[key]
		if v == nil then
			v = false
			for n = 1, 4 do
				if not step(m, i, j, l, DIRS[n][1], DIRS[n][2]) then v = true break end
			end
			m.edge[key] = v
		end
		return v
	end

	function Nav.worldOf(m, i, j, l)
		return Vector3.new(m.x0 + i * CELL, m.hts[l][j * m.w + i + 1] + 3, m.z0 + j * CELL)
	end

	-- nearest standable floor to a world point (root-part height, or a mob pivot) within r cells
	function Nav.snap(m, p, r, loose)
		local ci = math.floor((p.X - m.x0) / CELL + 0.5)
		local cj = math.floor((p.Z - m.z0) / CELL + 0.5)
		local best, bi, bj, bl = math.huge
		for dj = -r, r do
			for di = -r, r do
				local i, j = ci + di, cj + dj
				if i >= 0 and j >= 0 and i < m.w and j < m.h then
					local k = j * m.w + i + 1
					for l = 1, MAXL do
						local h = m.hts[l][k]
						if not h then break end
						local dy = h + 3 - p.Y
						if (dy > -14 and dy < 7) or (loose and dy > -45 and dy < 30) then
							local d = di * di + dj * dj + dy * dy * 0.3
							if d < best then
								local enter = false
								for n = 1, 4 do
									if step(m, i, j, l, DIRS[n][1], DIRS[n][2]) then enter = true break end
								end
								if enter then best, bi, bj, bl = d, i, j, l end
							end
						end
					end
				end
			end
		end
		return bi, bj, bl
	end

	-- A* over floors; partial = route to the reachable floor closest to the goal when it can't be reached.
	-- yieldFn() is called every 4000 expansions (long trips explore 100k+ floors).
	function Nav.astar(m, si, sj, sl, gi, gj, gl, partial, yieldFn)
		local W = m.w
		local function id(i, j, l) return (j * W + i) * MAXL + l - 1 end
		local start, goal = id(si, sj, sl), id(gi, gj, gl)
		if start == goal then return {{si, sj, sl}} end
		local g, came, closed = {[start] = 0}, {}, {}
		local heap, hn = {{0, start}}, 1
		local function push(f, nd)
			hn += 1
			heap[hn] = {f, nd}
			local c = hn
			while c > 1 do
				local p = c // 2
				if heap[p][1] <= heap[c][1] then break end
				heap[p], heap[c] = heap[c], heap[p]
				c = p
			end
		end
		local function pop()
			local top = heap[1]
			heap[1] = heap[hn]
			heap[hn] = nil
			hn -= 1
			local c = 1
			while true do
				local a, b, s = c * 2, c * 2 + 1, c
				if a <= hn and heap[a][1] < heap[s][1] then s = a end
				if b <= hn and heap[b][1] < heap[s][1] then s = b end
				if s == c then break end
				heap[s], heap[c] = heap[c], heap[s]
				c = s
			end
			return top
		end
		local function hcost(i, j)
			local dx, dz = math.abs(i - gi), math.abs(j - gj)
			return math.max(dx, dz) + 0.414 * math.min(dx, dz)
		end
		local function build(last)
			local out, nd = {}, last
			while nd do
				local l = nd % MAXL + 1
				local c = nd // MAXL
				table.insert(out, 1, {c % W, c // W, l})
				nd = came[nd]
			end
			return out
		end
		local it, bestN, bestH = 0, start, hcost(si, sj)
		while hn > 0 do
			it += 1
			if it > 400000 then break end
			if yieldFn and it % 4000 == 0 then yieldFn() end
			local cur = pop()[2]
			if cur == goal then return build(goal) end
			if not closed[cur] then
				closed[cur] = true
				local cl = cur % MAXL + 1
				local cc = cur // MAXL
				local ci, cj = cc % W, cc // W
				local hc = hcost(ci, cj)
				if hc < bestH then bestN, bestH = cur, hc end
				for n = 1, 8 do
					local d = DIRS[n]
					local l2, jump, fall = step(m, ci, cj, cl, d[1], d[2])
					if l2 then
						local ni, nj = ci + d[1], cj + d[2]
						local nb = id(ni, nj, l2)
						if not closed[nb] then
							local cost = n > 4 and 1.414 or 1
							if jump then cost += 3 end
							if fall then cost += 2 + fall / 3 end
							if isEdge(m, ni, nj, l2) then cost += 1.5 end
							local ng = g[cur] + cost
							if not g[nb] or ng < g[nb] then
								g[nb] = ng
								came[nb] = cur
								push(ng + hcost(ni, nj), nb)
							end
						end
					end
				end
			end
		end
		if partial and bestN ~= start then return build(bestN), true end
		return nil
	end

	-- straight walk from floor a to floor b: every supercover step walkable, no cliff-lip / wall-side floors
	local function lineOk(m, a, b)
		local i, j, l = a[1], a[2], a[3]
		local dx, dz = b[1] - i, b[2] - j
		local sx, sz = dx > 0 and 1 or -1, dz > 0 and 1 or -1
		local nx, nz = math.abs(dx), math.abs(dz)
		local ix, iz = 0, 0
		while ix < nx or iz < nz do
			local t1 = nx == 0 and math.huge or (0.5 + ix) / nx
			local t2 = nz == 0 and math.huge or (0.5 + iz) / nz
			local di, dj = 0, 0
			if math.abs(t1 - t2) < 1e-9 then
				di, dj = sx, sz
				ix += 1
				iz += 1
			elseif t1 < t2 then
				di = sx
				ix += 1
			else
				dj = sz
				iz += 1
			end
			local l2 = step(m, i, j, l, di, dj, true)
			if not l2 then return false end
			i, j, l = i + di, j + dj, l2
			if isEdge(m, i, j, l) and not (i == b[1] and j == b[2]) then return false end
		end
		return l == b[3]
	end

	function Nav.smooth(m, cells)
		if #cells <= 2 then return cells end
		local out = {cells[1]}
		local a = 1
		while a < #cells do
			local b = math.min(#cells, a + 40)   -- cap the look-ahead: long lines are costly and rarely valid
			while b > a + 1 and not lineOk(m, cells[a], cells[b]) do b -= 1 end
			out[#out + 1] = cells[b]
			a = b
		end
		return out
	end

	-- from / to world points -> {{pos = Vector3, jump = bool}, ...} (first = where we stand) or nil, reason
	function Nav.plan(m, from, to, partial, yieldFn)
		local si, sj, sl = Nav.snap(m, from, 3)
		if not si then si, sj, sl = Nav.snap(m, from, 8) end
		if not si then return nil, "start-off-map" end
		local gi, gj, gl = Nav.snap(m, to, 6)
		-- a goal that isn't standing ground itself (a gather centre in mid-air, a boss on a ledge): nearest floor
		-- within ~60 studs instead of giving the trip to Roblox Pathfinding
		if not gi then gi, gj, gl = Nav.snap(m, to, 20, true) end
		if not gi then return nil, "goal-off-map" end
		local cells, part = Nav.astar(m, si, sj, sl, gi, gj, gl, partial, yieldFn)
		if not cells then return nil, "no-path" end
		local pts, prevY = {}, nil
		for _, c in ipairs(Nav.smooth(m, cells)) do
			local p = Nav.worldOf(m, c[1], c[2], c[3])
			pts[#pts + 1] = {pos = p, jump = prevY ~= nil and p.Y - prevY > WALK_UP}
			prevY = p.Y
		end
		return pts, part and "partial" or nil
	end

	-- the step from p toward q failed in the real world: forbid it for this session
	function Nav.markBad(m, p, q)
		local i, j, l = Nav.snap(m, p, 1)
		if not i then return end
		local qi = math.floor((q.X - m.x0) / CELL + 0.5)
		local qj = math.floor((q.Z - m.z0) / CELL + 0.5)
		local di, dj = math.clamp(qi - i, -1, 1), math.clamp(qj - j, -1, 1)
		local n = DIRN[di * 3 + dj]
		if not n or (di == 0 and dj == 0) then return end
		m.bad[((j * m.w + i) * MAXL + l - 1) * 8 + n] = os.clock()
		m.edge = {}
	end
	-- forget every "bad" mark (a plan that finds no path at all while marks exist: they cut a real route)
	function Nav.clearBad(m)
		local had = next(m.bad) ~= nil
		m.bad = {}
		m.edge = {}
		return had
	end

	-- ---------------------------------------------------------------- scanner
	local DYNAMIC = {"Animal_Live", "Companion_Live", "AbilityEffects", "RuntimeMounts", "Animal_LocalDebris",
		"WorldBits", "_EmoteFX_Local", "Camera", "Animal_SpawnPoints", "Knight_SpawnPoints", "AudioZones"}
	local function rayParams()
		local ex = {}
		for _, n in ipairs(DYNAMIC) do
			local f = workspace:FindFirstChild(n)
			if f then ex[#ex + 1] = f end
		end
		for _, p in ipairs(Players:GetPlayers()) do if p.Character then ex[#ex + 1] = p.Character end end
		local rp = RaycastParams.new()
		rp.FilterType = Enum.RaycastFilterType.Exclude
		rp.FilterDescendantsInstances = ex
		rp.RespectCanCollide = true
		return rp
	end

	local function newMap(name, B)
		local x0 = math.floor(B.x0 / CELL) * CELL
		local z0 = math.floor(B.z0 / CELL) * CELL
		local W = math.floor((B.x1 - x0) / CELL) + 1
		local H = math.floor((B.z1 - z0) / CELL) + 1
		local m = {name = name, cell = CELL, x0 = x0, z0 = z0, w = W, h = H, base = math.floor(B.bot) - 10,
			top = B.top, bot = B.bot, hts = {}, wall = {}, bad = {}, edge = {}, nodes = 0, tiles = {},
			tx = math.ceil(W / TILE), tz = math.ceil(H / TILE)}
		for l = 1, MAXL do m.hts[l], m.wall[l] = {}, {} end
		return m
	end

	function Nav.save(m)
		local cols, nodes = table.create(m.w * m.h), 0
		for k = 1, m.w * m.h do
			local parts = {}
			for l = 1, MAXL do
				local y = m.hts[l][k]
				if not y then break end
				nodes += 1
				parts[#parts + 1] = ("%d:%02x"):format(math.floor((y - m.base) * 10 + 0.5), m.wall[l][k] or 255)
			end
			cols[k] = table.concat(parts, "|")
		end
		local tiles = table.create(m.tx * m.tz)
		for t = 1, m.tx * m.tz do tiles[t] = m.tiles[t] or "0" end
		m.nodes, m.scanned = nodes, os.time()
		local data = {v = Nav.SCAN_V, name = m.name, cell = CELL, x0 = m.x0, z0 = m.z0, w = m.w, h = m.h, base = m.base,
			top = m.top, bot = m.bot, cols = table.concat(cols, ","), tiles = table.concat(tiles), nodes = nodes,
			scanned = m.scanned, placeVersion = game.PlaceVersion}
		if makefolder then
			if not isfolder("PolyLoot") then makefolder("PolyLoot") end
			if not isfolder("PolyLoot/nav") then makefolder("PolyLoot/nav") end
		end
		writefile(DIR .. m.name .. ".json", HS:JSONEncode(data))
	end

	-- tile states: "1" scanned with floors, "2" scanned while standing next to it and empty (void / sea),
	-- "0" unknown: it wasn't streamed in when we looked (StreamingEnabled) -> filled later when we pass by
	function Nav.tileCounts(m)
		local c = {["0"] = 0, ["1"] = 0, ["2"] = 0}
		for t = 1, m.tx * m.tz do
			local v = m.tiles[t] or "0"
			c[v] = (c[v] or 0) + 1
		end
		return c
	end
	local function tileCentre(m, t)
		local tx, tz = (t - 1) % m.tx, (t - 1) // m.tx
		local i0, j0 = tx * TILE, tz * TILE
		local i1, j1 = math.min(m.w - 1, i0 + TILE - 1), math.min(m.h - 1, j0 + TILE - 1)
		return m.x0 + (i0 + i1) / 2 * CELL, m.z0 + (j0 + j1) / 2 * CELL, i0, j0, i1, j1
	end

	-- collidable parts the game made unqueryable would be invisible to rays: flip them on while scanning
	local function flipOn()
		local flipped = {}
		for _, d in ipairs(workspace:GetDescendants()) do
			if d:IsA("BasePart") and d.CanCollide and not d.CanQuery then
				d.CanQuery = true
				flipped[#flipped + 1] = d
			end
		end
		return function()
			for _, d in ipairs(flipped) do pcall(function() d.CanQuery = false end) end
		end
	end

	-- scan one tile into the map from what is streamed in right now. near = we stand next to it (an empty result
	-- is real); returns true when the tile was written
	local function scanTile(m, t, rp, near, yieldFn)
		local W, H = m.w, m.h
		local _, _, i0, j0, i1, j1 = tileCentre(m, t)
		local top, bot, base = m.top or 420, m.bot or 30, m.base
		local fresh = {}
		local found = 0
		local function floorsAt(i, j)
			local x, z = m.x0 + i * CELL, m.z0 + j * CELL
			local list = {}
			local y0, prevY = top, nil
			for _ = 1, 20 do
				local r = workspace:Raycast(Vector3.new(x, y0, z), Vector3.new(0, bot - y0, 0), rp)
				if not r then break end
				local y = r.Position.Y
				local standable = r.Normal.Y >= 0.55
				if standable then
					if not prevY then
						standable = not workspace:Raycast(Vector3.new(x, y + 0.2, z), Vector3.new(0, HEAD, 0), rp)
					else
						-- a surface lies above (the one we came down through). From open space the up-ray hits its
						-- underside; from inside a solid (overlapping / embedded parts) the ray starts inside and hits
						-- nothing -> that "floor" is buried. v2: such buried floors made routes through rock.
						local up = workspace:Raycast(Vector3.new(x, y + 0.2, z), Vector3.new(0, prevY - y + 0.5, 0), rp)
						standable = up ~= nil and up.Position.Y - y >= HEAD
					end
				end
				prevY = y
				if standable then
					list[#list + 1] = math.floor((y - base) * 10 + 0.5) / 10 + base
					if #list >= MAXL then break end
				end
				-- keep going below this surface (a ray starting inside the part passes out of it)
				y0 = y - 0.3
				if y0 <= bot then break end
			end
			return list
		end
		for j = j0, j1 do
			for i = i0, i1 do
				local list = floorsAt(i, j)
				fresh[j * W + i + 1] = list
				if #list > 0 then found += 1 end
			end
			if yieldFn and j % 8 == 0 then yieldFn() end
		end
		if found == 0 and not near then return false end
		for k, list in pairs(fresh) do
			for l = 1, MAXL do m.hts[l][k], m.wall[l][k] = list[l], nil end
		end

		local function wallsAt(i, j)
			local k = j * W + i + 1
			local x, z = m.x0 + i * CELL, m.z0 + j * CELL
			for l = 1, MAXL do
				local y = m.hts[l][k]
				if not y then break end
				local bits = 0
				for n = 1, 8 do
					local d = DIRS[n]
					local ni, nj = i + d[1], j + d[2]
					local blockedDir = true
					if ni >= 0 and nj >= 0 and ni < W and nj < H then
						local k2 = nj * W + ni + 1
						local diag = n > 4
						-- same neighbour rule as layerTo()
						local best, bd
						for l2 = 1, MAXL do
							local h = m.hts[l2][k2]
							if not h then break end
							local dh = h - y
							if dh <= (diag and WALK_UP * 1.42 or JUMP_UP) and dh >= -DROP and (not bd or math.abs(dh) < bd) then
								best, bd = h, math.abs(dh)
							end
						end
						if best then
							local wy = math.max(y, best) + 2.2
							local a = Vector3.new(x, wy, z)
							local b = Vector3.new(m.x0 + ni * CELL, wy, m.z0 + nj * CELL)
							blockedDir = workspace:Raycast(a, b - a, rp) ~= nil or workspace:Raycast(b, a - b, rp) ~= nil
							if not blockedDir and best - y > WALK_UP then
								-- jumping up needs room above our head for the whole arc
								blockedDir = workspace:Raycast(Vector3.new(x, y + 0.2, z), Vector3.new(0, best - y + HEAD, 0), rp) ~= nil
							end
						end
					end
					if blockedDir then bits += bit32.lshift(1, n - 1) end
				end
				m.wall[l][k] = bits
			end
		end
		-- walls of the tile and of the ring around it (the neighbours' edge columns now see our fresh floors)
		for j = math.max(0, j0 - 1), math.min(H - 1, j1 + 1) do
			for i = math.max(0, i0 - 1), math.min(W - 1, i1 + 1) do wallsAt(i, j) end
			if yieldFn and j % 4 == 0 then yieldFn() end
		end
		m.tiles[t] = found > 0 and "1" or "2"
		m.edge = {}
		return true
	end

	-- full pass: every tile (or only the unknown ones with opts.missingOnly), streaming each in first when we can.
	-- Keeps what an earlier scan found for tiles that aren't streamed in now.
	-- opts: name, bounds, onStatus(text), yieldFn(), alive(), missingOnly
	function Nav.scan(opts)
		opts = opts or {}
		local name = opts.name or "main"
		local say = opts.onStatus or function() end
		local yieldFn = opts.yieldFn or function() task.wait() end
		local plr = Players.LocalPlayer
		local m = Nav.maps[name] or Nav.load(name) or newMap(name, opts.bounds or Nav.BOUNDS)
		local t0 = os.clock()
		local streamStuck = false
		local restore = flipOn()
		local total = m.tx * m.tz
		local ok, err = pcall(function()
			for t = 1, total do
				if not (opts.missingOnly and m.tiles[t] ~= nil and m.tiles[t] ~= "0") then
					local cx, cz = tileCentre(m, t)
					-- tiles near us are already streamed in; a request that times out once means the queue is stuck
					-- (one request never returned and blocked the rest: the scan hung at 120/160) -> from then on we
					-- scan what is loaded and leave the rest to fillNear()
					local me = plr.Character and plr.Character:FindFirstChild("HumanoidRootPart")
					local dist = me and Vector2.new(me.Position.X - cx, me.Position.Z - cz).Magnitude or math.huge
					if dist > 450 and not streamStuck then
						local streamed = false
						task.spawn(function()
							pcall(function() plr:RequestStreamAroundAsync(Vector3.new(cx, 150, cz), 6) end)
							streamed = true
						end)
						local ts = os.clock()
						while not streamed and os.clock() - ts < 8 do task.wait(0.1) end
						if not streamed then
							-- the request is stuck and blocks the queue: give it time to come back, then keep streaming
							-- (giving up at once left 73/288 tiles of the whole-island map unscanned)
							say(("สแกนพื้น %d/%d · รอโหลดพื้นที่"):format(t, total))
							local ts2 = os.clock()
							while not streamed and os.clock() - ts2 < 30 do task.wait(0.2) end
							if not streamed then streamStuck = true end
						end
					end
					if opts.alive and not opts.alive() then error("cancelled") end
					say(("สแกนพื้น %d/%d"):format(t, total))
					scanTile(m, t, rayParams(), dist < 250, yieldFn)
				end
			end
		end)
		restore()
		if not ok then return nil, tostring(err) end
		Nav.save(m)
		Nav.maps[name] = m
		local c = Nav.tileCounts(m)
		return m, ("%dx%d · %d จุดยืน · ครบ %d/%d ส่วน (ยังขาด %d) · %d วิ"):format(m.w, m.h, m.nodes, c["1"] + c["2"], total,
			c["0"], math.floor(os.clock() - t0))
	end

	-- fill unknown tiles around a point (call it every few seconds while playing); returns how many were written
	function Nav.fillNear(m, pos, maxTiles, yieldFn)
		local list = {}
		for t = 1, m.tx * m.tz do
			if (m.tiles[t] or "0") == "0" then
				local cx, cz = tileCentre(m, t)
				local d = Vector2.new(pos.X - cx, pos.Z - cz).Magnitude
				if d < 420 then list[#list + 1] = {t, d} end
			end
		end
		if #list == 0 then return 0 end
		table.sort(list, function(a, b) return a[2] < b[2] end)
		local restore = flipOn()
		local n = 0
		local ok = pcall(function()
			local rp = rayParams()
			for i = 1, math.min(#list, maxTiles or 2) do
				if scanTile(m, list[i][1], rp, list[i][2] < 250, yieldFn) then n += 1 end
			end
		end)
		restore()
		return ok and n or 0
	end

	-- a tile scanned while its real ground wasn't streamed in keeps only what lay below it (Dark Forest: the map had a
	-- flat 89.8 under the forest floor at 103.6 -> "start-off-map", the bot hopped in place). Spot-check the scanned
	-- tiles near us once per session: real top floor clearly higher than the stored one -> back to "0", fillNear redoes it.
	-- Only "higher" counts: a hit we miss now (unqueryable part, streamed out) never makes a tile stale.
	function Nav.verifyNear(m, pos, maxTiles)
		m.checked = m.checked or {}
		local list = {}
		for t = 1, m.tx * m.tz do
			if m.tiles[t] == "1" and not m.checked[t] then
				local cx, cz = tileCentre(m, t)
				local d = Vector2.new(pos.X - cx, pos.Z - cz).Magnitude
				if d < 300 then list[#list + 1] = {t, d} end
			end
		end
		if #list == 0 then return 0 end
		table.sort(list, function(a, b) return a[2] < b[2] end)
		local rp = rayParams()
		local top, bot = m.top or 420, m.bot or 30
		local function liveTop(x, z)
			local y0 = top
			for _ = 1, 12 do
				local r = workspace:Raycast(Vector3.new(x, y0, z), Vector3.new(0, bot - y0, 0), rp)
				if not r then return nil end
				local y = r.Position.Y
				if r.Normal.Y >= 0.55 and not workspace:Raycast(Vector3.new(x, y + 0.2, z), Vector3.new(0, HEAD, 0), rp) then
					return y
				end
				y0 = y - 0.3
				if y0 <= bot then return nil end
			end
		end
		local stale = 0
		for n = 1, math.min(#list, maxTiles or 3) do
			local t = list[n][1]
			m.checked[t] = true
			local _, _, i0, j0, i1, j1 = tileCentre(m, t)
			local bad, seen = 0, 0
			for j = j0 + 4, j1, 10 do
				for i = i0 + 4, i1, 10 do
					local y = liveTop(m.x0 + i * CELL, m.z0 + j * CELL)
					if y then
						seen += 1
						local h = m.hts[1][j * m.w + i + 1]
						if not h or y > h + 2 then bad += 1 end
					end
				end
			end
			if bad >= 4 and bad >= seen * 0.1 then
				m.tiles[t] = "0"
				stale += 1
			end
		end
		return stale
	end
end
return Nav
end)()
-- [NAV END]
-- lava pools for the NavMap (Nav.hazards): the game's own list of lava surfaces. In its OWN thread: calling the
-- game's Lava Zones module from the main chunk left that thread without executor rights, and the UI library failed
-- right after ("cloneref got nil") -> warp / boss trips / boss signs never loaded for 25 min
task.spawn(function()
	pcall(function()
		local LZ = require(RS:WaitForChild("Lava_Engine", 10):WaitForChild("Zones", 10))
		local list = {}
		for _, p in ipairs(LZ.Surfaces() or {}) do
			if typeof(p) == "Instance" and p:IsA("BasePart") and p.Size.X < 1000 then
				list[#list + 1] = {cf = p.CFrame, half = p.Size / 2 + Vector3.new(3, 4, 3)}
			end
		end
		for _, h in ipairs(list) do table.insert(Nav.hazards, h) end
		for _, m in pairs(Nav.maps) do m.hz = nil end   -- plans made before this cached "no lava"
		st.navHazards = #Nav.hazards
	end)
end)
local path = {goal = nil, wps = nil, i = 0, at = 0, nav = false}
-- NavMap regions: "main" (town, grass, cave, jungle, dark forest) only reached z -2380, so the Volcano (Pyrolisk farm,
-- Inferno Rex) and the Beach (Skullcrab) fell back to Roblox Pathfinding and got stuck all the time. Each region has
-- its own map file; the one we stand in is navMap. A region without a file is scanned once in the background.
local NAVR = {
	regions = {
		-- the whole island in two big maps (200-stud overlap at x 1100..1300): no seams through the jungle / volcano
		-- pass any more. The older partial maps below only answer for spots these don't cover.
		{name = "west", bounds = {x0 = -950, z0 = -3800, x1 = 1300, z1 = 700, top = 420, bot = 30}},
		{name = "east", bounds = {x0 = 1100, z0 = -3800, x1 = 3550, z1 = 700, top = 420, bot = 30}},
		{name = "main"},
		-- reaches up to Jungle Village: the only way up the volcano is a pass around x 300-390 that the first
		-- (z <= -2300) map cut off, so plans ended against the mountain wall at (11, -2366)
		{name = "volcano2", bounds = {x0 = -800, z0 = -3650, x1 = 1000, z1 = -1900, top = 420, bot = 30}},
		{name = "beach", bounds = {x0 = 1850, z0 = -3350, x1 = 3550, z1 = -1250, top = 420, bot = 30}},
		-- the Savanna world (Savanna Town 23972, -7; Iron Kraal gate 24514, 525): without a map the walk to the gate ran
		-- straight into the canyon wall at (24633, 191, 451) and stayed there
		{name = "savanna", bounds = {x0 = 23300, z0 = -900, x1 = 25300, z1 = 1300, top = 520, bot = 30}},
	},
	tried = {},
}
local navMap = nil
local function inB(b, p) return p.X >= b.x0 and p.X <= b.x1 and p.Z >= b.z0 and p.Z <= b.z1 end
-- region for a position; with a goal: the region that holds both, else the one that gets us closest to the goal
-- (regions overlap ~80 studs, so walking to the edge of one puts us inside the next)
function NAVR.at(p, goal)
	local best, bd
	for _, r in ipairs(NAVR.regions) do
		local b = r.bounds or Nav.BOUNDS
		if inB(b, p) then
			if not goal then return r end
			if inB(b, goal) then return r end
			local cx = math.clamp(goal.X, b.x0, b.x1)
			local cz = math.clamp(goal.Z, b.z0, b.z1)
			local d = Vector2.new(goal.X - cx, goal.Z - cz).Magnitude
			if not bd or d < bd then best, bd = r, d end
		end
	end
	return best
end
function NAVR.scan(r, onStatus)
	if st.navScanning or not alive() then return end
	st.navScanning = true
	local m2, info = Nav.scan({name = r.name, bounds = r.bounds, alive = alive, onStatus = onStatus or function(t) st.navWhy = t end})
	if m2 and alive() then
		Nav.maps[r.name] = m2
		local _, hrp = char()
		if hrp and NAVR.at(hrp.Position) == r then navMap = m2; path.wps = nil end
	end
	log(m2 and ("สแกน NavMap %s เสร็จ: %s"):format(r.name, tostring(info)) or ("สแกน NavMap %s ไม่สำเร็จ: %s"):format(r.name, tostring(info)))
	st.navScanning = false
end
-- rescan a region from outside (debug / when the map went stale)
st.navScanRegion = function(name)
	for _, r in ipairs(NAVR.regions) do
		if r.name == name then task.spawn(NAVR.scan, r) return true end
	end
	return false
end
-- scan several regions one after the other (background)
st.navScanAll = function(names, fillOnly)
	task.spawn(function()
		for _, n in ipairs(names) do
			for _, r in ipairs(NAVR.regions) do
				if r.name == n then
					while st.navScanning and alive() do task.wait(1) end
					if not alive() then return end
					NAVR.tried[n] = true
					if not (fillOnly and (Nav.maps[n] or Nav.load(n))) then NAVR.scan(r) end
					-- then re-scan only the parts that are still missing (far tiles whose streaming timed out), while
					-- that keeps finding more
					local last = math.huge
					for pass = 1, 4 do
						local m = Nav.maps[n]
						if not (m and alive()) then break end
						local miss = Nav.tileCounts(m)["0"] or 0
						if miss == 0 or miss >= last then break end
						last = miss
						st.navScanning = true
						local m2, info = Nav.scan({name = n, bounds = r.bounds, missingOnly = true, alive = alive,
							onStatus = function(t) st.navWhy = ("[%s เติมรอบ %d] %s"):format(n, pass, t) end})
						st.navScanning = false
						log(("NavMap %s เติมส่วนที่ขาด รอบ %d: %s"):format(n, pass, tostring(info)))
						if m2 then Nav.maps[n] = m2 end
					end
				end
			end
		end
	end)
end
function NAVR.load(r)
	local m = Nav.maps[r.name]
	if not m and not NAVR.tried[r.name] then
		NAVR.tried[r.name] = true
		local ok, mm = pcall(Nav.load, r.name)
		if ok and mm then m = mm end
	end
	return m
end
local function getNav(goal)
	local _, hrp = char()
	if not hrp then return navMap end
	local p = hrp.Position
	-- 1) the first map (whole-island maps come first) that has REALLY scanned the ground under us and under the
	--    goal: the big maps still miss the volcano centre / Dark Forest (too heavy to stream from afar), the
	--    smaller maps scanned while standing there have them
	local pick, pickR
	for _, r in ipairs(NAVR.regions) do
		local b = r.bounds or Nav.BOUNDS
		if inB(b, p) and (not goal or inB(b, goal)) then
			local m = NAVR.load(r)
			if m and Nav.tileReady(m, p) and (not goal or Nav.tileReady(m, goal)) then pick, pickR = m, r break end
		end
	end
	-- 2) else the region rule (holds both / closest edge toward the goal), scanning it if it has no file yet
	if not pick then
		local r = NAVR.at(p, goal)
		if not r then navMap = nil return nil end   -- outside every map: Pathfinding
		local m = NAVR.load(r)
		if not m and not st.navScanning then
			task.spawn(function()
				task.wait(5)
				log(("NavMap: ยังไม่มีแผนที่พื้นที่ %s → สแกนเบื้องหลัง"):format(r.name))
				NAVR.scan(r)
			end)
		end
		if not m then
			for _, r2 in ipairs(NAVR.regions) do
				local b = r2.bounds or Nav.BOUNDS
				if r2 ~= r and inB(b, p) then
					local m2 = NAVR.load(r2)
					if m2 then m, r = m2, r2 break end
				end
			end
		end
		pick, pickR = m, r
	end
	if pick ~= navMap then path.wps = nil end
	navMap = pick
	st.navRegion = pickR and pickR.name
	return pick
end
-- StreamingEnabled: parts of the map far from us weren't loaded during the scan. Every 8 s the unknown tiles within
-- ~400 studs (streamed in now) are scanned into the map; the file is re-saved at most once a minute.
task.spawn(function()
	local dirty, lastSave = 0, os.clock()
	while alive() do
		task.wait(8)
		local m = getNav()
		local _, hrp = char()
		if m and hrp and not st.navScanning then
			local okV, stale = pcall(Nav.verifyNear, m, hrp.Position, 3)
			if okV and stale > 0 then
				st.navStale = (st.navStale or 0) + stale
				log(("NavMap: พื้นในแผนที่ไม่ตรงของจริง %d ส่วน -> สแกนใหม่"):format(stale))
			end
			local n = Nav.fillNear(m, hrp.Position, 2, function() task.wait() end)
			for _, big in ipairs({"west", "east"}) do
				local bm = Nav.maps[big]
				if bm and bm ~= m and Nav.inside(bm, hrp.Position) then
					local nb = Nav.fillNear(bm, hrp.Position, 2, function() task.wait() end)
					if nb > 0 then
						st.navFilled = (st.navFilled or 0) + nb
						st.bigDirty = (st.bigDirty or 0) + nb
						if os.clock() - (st.bigSaveAt or 0) > 60 then st.bigSaveAt = os.clock(); pcall(Nav.save, bm); st.bigDirty = 0 end
					end
				end
			end
			if n > 0 then
				dirty += n
				st.navFilled = (st.navFilled or 0) + n
			end
			if dirty > 0 and os.clock() - lastSave > 60 then
				pcall(Nav.save, m)
				dirty, lastSave = 0, os.clock()
			end
		end
	end
end)
local lastPosSkip = false   -- our own unstuck hop: don't count it as a server snap-back

-- stuck watch: progress is sampled every 0.8 s while walking
local stuck = {at = 0, pos = nil, n = 0}
local unstick   -- defined below (forward-declared for walkTo / followRoute)
local wallParams = RaycastParams.new()
wallParams.FilterType = Enum.RaycastFilterType.Exclude
-- a fat sweep at knee, waist and head height: a single thin ray slipped between fence rails and walked us into them
local function blocked(c, from, to)
	wallParams.FilterDescendantsInstances = {c, AnimalLive}
	local dir = flat(to - from)
	if dir.Magnitude < 1 then return false end
	local hum = c:FindFirstChildOfClass("Humanoid")
	local hrp = c:FindFirstChild("HumanoidRootPart")
	local feetY = from.Y - (hrp and hrp.Size.Y / 2 or 1) - (hum and hum.HipHeight or 2)
	for _, y in ipairs({feetY + 1.3, from.Y, from.Y + 1.5}) do
		local o = Vector3.new(from.X, y, from.Z)
		local ok, hit = pcall(function() return workspace:Spherecast(o, 1.1, dir, wallParams) end)
		if ok and hit and hit.Normal.Y < 0.7 then return true end
	end
	return false
end
-- is there floor (no more than 6 studs below our feet) under point p? Orbit / dodge / short straight walks
-- stepped off the Cobra plateau into a 24-stud pit nobody can climb out of
local groundParams = RaycastParams.new()
groundParams.FilterType = Enum.RaycastFilterType.Exclude
local function groundOk(c, feetY, p)
	groundParams.FilterDescendantsInstances = {c, AnimalLive}
	local r = workspace:Raycast(Vector3.new(p.X, feetY + 4, p.Z), Vector3.new(0, -10.5, 0), groundParams)
	return r ~= nil
end
local function groundAlong(c, from, to, feetY)
	local d = flat(to - from)
	local n = math.floor(d.Magnitude / 3)
	for k = 1, n do
		if not groundOk(c, feetY, from + d * (k / math.max(n, 1))) then return false end
	end
	return groundOk(c, feetY, to)
end
local function feetOf(hrp, hum)
	return hrp.Position.Y - hrp.Size.Y / 2 - (hum and hum.HipHeight or 2)
end
local function computePath(hrp, goal)
	path.goal, path.at, path.wps, path.i, path.nav = goal, os.clock(), nil, 2, false
	local m = getNav(goal)
	-- goal in another region: plan to the point of this map closest to it (the overlap), the next region takes over
	local navGoal = goal
	if m and not Nav.inside(m, goal) then
		local c = m.cell or 3
		navGoal = Vector3.new(math.clamp(goal.X, m.x0 + 2 * c, m.x0 + (m.w - 3) * c), goal.Y, math.clamp(goal.Z, m.z0 + 2 * c, m.z0 + (m.h - 3) * c))
	end
	if m and Nav.inside(m, hrp.Position) and Nav.inside(m, navGoal) then
		local ok, pts, why = pcall(Nav.plan, m, hrp.Position, navGoal, true, function() task.wait() end)
		-- no route at all while unstick "bad" marks exist: they piled up and cut a real path -> forget them, retry once
		if ok and not pts and why == "no-path" and Nav.clearBad and Nav.clearBad(m) then
			log("NavMap: หาทางไม่เจอ → ล้างทางที่จำว่าตันแล้วหาใหม่")
			ok, pts, why = pcall(Nav.plan, m, hrp.Position, navGoal, true, function() task.wait() end)
		end
		-- stranded: the route ends about as far from the goal as we already are (a ledge / hilltop whose every way down
		-- is a little over DROP) -> once per 20 s, plan again letting us drop down up to 30 studs
		if ok and pts and why == "partial" and #pts >= 1 and os.clock() - (m.relaxAt or 0) > 20 then
			local dNow = flat(navGoal - hrp.Position).Magnitude
			local dEnd = flat(navGoal - pts[#pts].pos).Magnitude
			if dEnd > 60 and dNow - dEnd < math.max(40, dNow * 0.25) then
				m.relaxAt = os.clock()
				m.relax, m.edge = 30, {}
				local ok2, pts2, why2 = pcall(Nav.plan, m, hrp.Position, navGoal, true, function() task.wait() end)
				m.relax, m.edge = nil, {}
				if ok2 and pts2 and #pts2 >= 2 and dNow - flat(navGoal - pts2[#pts2].pos).Magnitude > dNow - dEnd + 40 then
					log(("NavMap: ติดอยู่บนเนิน/ขอบสูง (ทางลงสูงเกิน %d stud ทุกทาง) → ยอมกระโดดลงสูงสุด 30 stud"):format(12))
					pts, why = pts2, why2 or "drop"
				end
			end
		end
		if ok and pts and #pts >= 2 then
			local wps = {}
			for _, q in ipairs(pts) do
				wps[#wps + 1] = {Position = q.pos, Action = q.jump and Enum.PathWaypointAction.Jump or Enum.PathWaypointAction.Walk}
			end
			path.wps, path.nav = wps, true
			path.goal, path.at = goal, os.clock()
			st.navPlans = (st.navPlans or 0) + 1
			st.navWhy = why or "ok"
			return true
		end
		st.navWhy = ok and tostring(pts == nil and why or "short") or ("error " .. tostring(pts))
	end
	for _, cfg in ipairs({
		{AgentRadius = 2, AgentHeight = 5.5, AgentCanJump = true, AgentCanClimb = true, WaypointSpacing = 4},
		{AgentRadius = 1, AgentHeight = 5, AgentCanJump = true, AgentCanClimb = true, WaypointSpacing = 3},
	}) do
		local p = PFS:CreatePath(cfg)
		local ok = pcall(function() p:ComputeAsync(hrp.Position, goal) end)
		if ok and p.Status == Enum.PathStatus.Success then path.wps = p:GetWaypoints() return true end
	end
	return false
end
unstick = function(hrp, hum, target, repath)
	local now = os.clock()
	local td = flat(target - hrp.Position).Magnitude
	if stuck.target and (stuck.target - target).Magnitude > 2 then
		-- reached / switched waypoint since the last check = progress
		stuck.n, stuck.td, stuck.target, stuck.at = 0, td, target, now
		return
	end
	if not stuck.td or now - stuck.at > 1 then
		if stuck.td and td > 2.5 and stuck.td - td < 1 and hum.MoveDirection.Magnitude > 0.5
			and hum.FloorMaterial ~= Enum.Material.Air then
			stuck.n += 1
			st.stuck = (st.stuck or 0) + 1
			hum.Jump = true
			stuck.pathOnly = now + 5
			if stuck.n <= 2 then
				repath()
			else
				local dir = flat(target - hrp.Position)
				dir = dir.Magnitude > 0.1 and dir.Unit or hrp.CFrame.LookVector
				hrp.CFrame = CFrame.new(hrp.Position + dir * math.min(4, td)) * (hrp.CFrame - hrp.Position)
				lastPosSkip = true
				if stuck.n >= 5 then stuck.n = 0; repath() end
			end
		elseif stuck.td and stuck.td - td >= 1 then
			stuck.n = 0
		end
		stuck.td, stuck.target, stuck.at = td, target, now
	end
end
local function walkTo(hrp, hum, goal)
	local c = hrp.Parent
	-- straight line when nothing is in the way, else Pathfinding (recomputed only when the goal moves or we get stuck);
	-- after getting stuck the straight line is not trusted for a few seconds
	local direct = os.clock() > (stuck.pathOnly or 0) and flat(goal - hrp.Position).Magnitude < 30 and not blocked(c, hrp.Position, goal)
		and math.abs(goal.Y - hrp.Position.Y) < 6 and groundAlong(c, hrp.Position, goal, feetOf(hrp, hum))
	if direct then
		path.wps = nil
	elseif not path.wps or (path.goal - goal).Magnitude > math.max(8, flat(goal - hrp.Position).Magnitude * 0.15) then
		-- a far, moving target (boss) is re-planned only when it moved a fair share of the distance: re-planning a
		-- 400-stud route every few studs it walked made us stop and turn constantly
		computePath(hrp, goal)
	end
	local target = goal
	if not direct and path.wps then
		-- riding (~70 studs/s) a 2.5-stud "reached" circle is overshot every tick -> the mount swung back and forth
		-- around one waypoint. Mounted: reached at 12 studs, and jump to the furthest waypoint already that close
		local mounted = hrp.Parent and hrp.Parent:GetAttribute("Mounted") == true
		local reachR = mounted and 12 or 2.5
		if mounted then
			for j = math.min(#path.wps, path.i + 6), path.i + 1, -1 do
				if flat(path.wps[j].Position - hrp.Position).Magnitude < reachR then path.i = j break end
			end
		end
		local w = path.wps[path.i]
		while w and flat(w.Position - hrp.Position).Magnitude < reachR do
			path.i += 1
			w = path.wps[path.i]
		end
		if w then
			if w.Action == Enum.PathWaypointAction.Jump or w.Position.Y > hrp.Position.Y + 1.5 then hum.Jump = true end
			target = w.Position
		else
			path.wps = nil
		end
	end
	mover.walk = target

	-- unstuck, judged by progress toward the CURRENT waypoint (a long path winds sideways, so distance to the final
	-- goal often doesn't shrink while we walk it fine): 1) jump + Pathfinding only 2) thinner-agent path
	-- 3+) short flat hop toward the waypoint (hops under ~10 studs pass the server's position check)
	local now = os.clock()
	unstick(hrp, hum, target, function()
		if path.nav and navMap then Nav.markBad(navMap, hrp.Position, target) end
		computePath(hrp, goal)
	end)
end

-- recorded route: our own footsteps from where a long trip started (normally the respawn in town) to the farm spot,
-- saved to PolyLoot/route_<uid>.json the first time we arrive; later trips follow it instead of Pathfinding
local ROUTE_FILE = ("PolyLoot/route_%d.json"):format(plr.UserId)
local trail = {}          -- recent footsteps (grounded, >= 4 studs apart)
local backtrack = {i = nil, stop = 1, untilT = 0}   -- watchdog: walk our footsteps backwards
local route = nil         -- {anchor = {x,y,z}, pts = {{x,y,z}, ...}}
local routeI = nil
local tripStart = nil     -- trail index where the current far-away trip began
pcall(function()
	if isfile and isfile(ROUTE_FILE) then
		local t = HS:JSONDecode(readfile(ROUTE_FILE))
		if type(t) == "table" and type(t.pts) == "table" and #t.pts >= 2 then route = t end
	end
end)
local function routeFor(anchor)
	if not (route and anchor and route.anchor) then return nil end
	local a = Vector3.new(route.anchor[1], route.anchor[2], route.anchor[3])
	return (a - anchor).Magnitude < 15 and route or nil
end
local function trailTick(hrp, hum)
	if hum.FloorMaterial == Enum.Material.Air then return end
	local last = trail[#trail]
	local p = hrp.Position
	if not last or (p - Vector3.new(last[1], last[2], last[3])).Magnitude >= 4 then
		if last and (p - Vector3.new(last[1], last[2], last[3])).Magnitude > 30 then
			-- a teleport / respawn: start a fresh trail
			table.clear(trail)
			tripStart = nil
		end
		trail[#trail + 1] = {math.floor(p.X * 10) / 10, math.floor(p.Y * 10) / 10, math.floor(p.Z * 10) / 10}
		if #trail > 600 then
			table.remove(trail, 1)
			if tripStart then tripStart = math.max(1, tripStart - 1) end
		end
	end
	local anchor = anchorPos()
	if not anchor then return end
	local da = flat(p - anchor).Magnitude
	if da > e.anchorR + 150 then
		tripStart = tripStart or #trail
	elseif tripStart and da < 20 then
		local pts = {}
		for i = tripStart, #trail do pts[#pts + 1] = trail[i] end
		if #pts >= 10 then
			route = {anchor = {anchor.X, anchor.Y, anchor.Z}, pts = pts}
			pcall(function()
				if makefolder and not isfolder("PolyLoot") then makefolder("PolyLoot") end
				writefile(ROUTE_FILE, HS:JSONEncode(route))
			end)
			log(("บันทึกเส้นทางมาจุดฟาร์มแล้ว (%d จุด)"):format(#pts))
		end
		tripStart = nil
	end
end
-- walk the recorded route from the point nearest to us; false = not usable from here
local function followRoute(hrp, hum)
	local r = routeFor(anchorPos())
	if not r then return false end
	local p = hrp.Position
	if not routeI then
		local best, bd
		for i, q in ipairs(r.pts) do
			local d = (Vector3.new(q[1], q[2], q[3]) - p).Magnitude
			if not bd or d < bd then best, bd = i, d end
		end
		if not best or bd > 40 then return false end
		routeI = best
	end
	local q = r.pts[routeI]
	local reachR = hrp.Parent and hrp.Parent:GetAttribute("Mounted") == true and 12 or 3   -- riding overshoots 3 studs
	while q and flat(Vector3.new(q[1], q[2], q[3]) - p).Magnitude < reachR do
		routeI += 1
		q = r.pts[routeI]
	end
	if not q then routeI = nil return false end
	local target = Vector3.new(q[1], q[2], q[3])
	if target.Y > p.Y + 1.5 then hum.Jump = true end
	mover.walk = target
	unstick(hrp, hum, target, function() routeI = nil end)
	st.route = ("%d/%d"):format(routeI, #r.pts)
	return true
end

-- one call per tick: send the character toward goal with the selected mode
-- AreaHeal drops a field where you stand when it's cast (Radius 18, 7.5 s, heals only inside) -> while it lasts,
-- every move except a dodge is pulled back inside it
local healZone = nil   -- {c = Vector3, untilT = os.clock(), r = studs}
local function inHealZone() return healZone and os.clock() < healZone.untilT and e.stayInHeal end
local function clampHeal(goal)
	if not inHealZone() then return goal end
	local off = flat(goal - healZone.c)
	local r = math.max(healZone.r - e.healMargin, 2)
	if off.Magnitude <= r then return goal end
	local p = healZone.c + off.Unit * r
	return Vector3.new(p.X, goal.Y, p.Z)
end
local function moveTo(goal, free)
	local c, hrp, hum = char()
	if not hrp then return end
	if not free then goal = clampHeal(goal) end
	st.travelGoal = goal
	-- far trip: the game's World Map warp first (st.tryWarp, defined with the Movement tab), then walk the rest
	if e.moveMode == "Walk" and st.tryWarp and st.tryWarp(goal) then return end

	-- short repositioning (combat): the spot must have floor under it, else hold position
	if e.moveMode == "Walk" and flat(goal - hrp.Position).Magnitude < 20 and not groundOk(c, feetOf(hrp, hum), goal) then
		mover.walk = nil
		return
	end
	if e.moveMode == "Walk" then
		mover.goal = nil
		setControls(false)
		-- far from the farm spot and heading back into it: use the recorded route when there is one
		local a = anchorPos()
		local navHere = getNav() and Nav.inside(navMap, hrp.Position)
		if not navHere and a and flat(hrp.Position - a).Magnitude > e.anchorR + 40 and flat(goal - a).Magnitude < e.anchorR + 40 then
			if followRoute(hrp, hum) then return end
		else
			routeI = nil
		end
		walkTo(hrp, hum, goal)
	elseif e.moveMode == "Teleport" and (goal - hrp.Position).Magnitude <= e.tpMax then
		mover.goal, mover.mode, mover.walk = goal, "tp", nil
	else
		-- Tween, or Teleport beyond tpMax (glides at the tween speed instead of one long jump)
		mover.goal, mover.mode, mover.walk = goal, "tween", nil
	end
end
local function stopMove()
	mover.goal, mover.walk = nil, nil
	path.wps = nil
	local _, _, hum = char()
	if hum then hum:Move(Vector3.zero) end
end
-- for helper scripts (quest runners): walk with the same navmap / unstick logic as the farm
st.api = {moveTo = moveTo, stopMove = stopMove, char = char, setControls = setControls}
st.api.plan = function(a, b) local m = getNav() if not m then return nil, "no-map" end return Nav.plan(m, a, b, true) end

local lookAt = nil   -- position the character keeps facing while farming
local rp = RaycastParams.new()
rp.FilterType = Enum.RaycastFilterType.Exclude
local lastPos
-- walking: after the ControlModule's render step (Input priority) so its Move(zero) doesn't cancel ours
faceUntil = 0
-- unique name per load: the old copy unloads AFTER the new one started and its UnbindFromRenderStep("PolyLootWalk")
-- removed the NEW walk step -> the bot "walked" (status said so) without moving at all
st.walkStep = "PolyLootWalk_" .. HS:GenerateGUID(false)
RunService:BindToRenderStep(st.walkStep, Enum.RenderPriority.Character.Value + 5, function(dt)
	if not alive() then return end
	pcall(function()
		local _, hrp, hum = char()
		if not hrp then return end
		if faceGoal and os.clock() < faceUntil and not manual() then
			if hum.AutoRotate then hum.AutoRotate = false end
			local want = flat(faceGoal - hrp.Position)
			local cur = flat(hrp.CFrame.LookVector)
			if want.Magnitude > 0.5 and cur.Magnitude > 0.1 and cur.Unit:Dot(want.Unit) < 0.999 then
				local look = cur.Unit:Lerp(want.Unit, math.min(1, dt * 14))
				if look.Magnitude > 0.05 then hrp.CFrame = CFrame.lookAt(hrp.Position, hrp.Position + look) end
			end
		elseif faceGoal then
			faceGoal = nil
			if not hum.AutoRotate then hum.AutoRotate = true end
		end
	end)
	if manual() or not mover.walk then return end
	local c, hrp, hum = char()
	if not hrp then return end
	if mover.walk then
		local d = flat(mover.walk - hrp.Position)
		-- riding: the mount reads ControlModule:GetMoveVector() (MountLocomotion), not Humanoid:Move -> steer it there
		if c:GetAttribute("Mounted") == true then
			if st.dismount then st.dismount() end
			return
		end
		if d.Magnitude > 0.8 then
			local dir = d.Unit
			hum:Move(dir)
			-- a ledge / rock in front that is lower than the head -> jump it
			if hum.FloorMaterial ~= Enum.Material.Air and os.clock() - (mover.jumpAt or 0) > 0.45 then
				rp.FilterDescendantsInstances = {c, AnimalLive}
				local feet = hrp.Position - Vector3.new(0, hrp.Size.Y / 2 + hum.HipHeight - 0.8, 0)
				local low = workspace:Raycast(feet, dir * 3, rp)
				if low and low.Normal.Y < 0.6 then
					local high = workspace:Raycast(hrp.Position + Vector3.new(0, 2.5, 0), dir * 3.5, rp)
					if not high then hum.Jump = true; mover.jumpAt = os.clock() end
				end
			end
		else
			hum:Move(Vector3.zero)
		end
	end
end)
local hbConn = RunService.Heartbeat:Connect(function(dt)
	if not alive() then return end
	local c, hrp, hum = char()
	if not hrp then lastPos = nil return end
	-- snap-back counter (the server pulled us somewhere we did not go)
	if lastPos and (hrp.Position - lastPos).Magnitude > 20 and not (mover.goal and mover.mode == "tp") and not lastPosSkip then
		st.snaps += 1
	end
	if not lastPosSkip then pcall(trailTick, hrp, hum) end
	lastPosSkip = false
	if manualInput() then
		if not manual() then
			st.manualAt = os.clock()
			st.manualN = (st.manualN or 0) + 1
		end
		manualUntil = os.clock() + 4
		mover.walk, mover.goal = nil, nil
		setControls(true)
		if not hum.AutoRotate then hum.AutoRotate = true end
	end
	if manual() then
		mover.walk, mover.goal = nil, nil
		lastPos = hrp.Position
		return
	end
	do
		-- boost only while travelling: with 1.5x on, swings next to a frog did 0 damage (the server doesn't trust our
		-- position at that speed); same frog, normal speed, standing still: one swing = 77k
		-- (not inside the tower / dungeon: 1.8x there got us pulled back by the server 4 times in 100 s)
		local want = ((e.farm or st.bossActive or st.defend) and not st.tw and e.speedOn and e.speedMult ~= 1 and os.clock() > (st.fightUntil or 0)) and e.speedMult or nil
		-- escaping a slam: the game's swing slow (_WSMultC_WeaponSwing 0.5 -> WalkSpeed 10) kept us inside the circle.
		-- Cancel it only, so we run at the normal 20, never faster than a player can
		if (e.farm or st.bossActive or st.defend) and os.clock() < (st.evadeUntil or 0) then
			local sw = tonumber(hum:GetAttribute("_WSMultC_WeaponSwing")) or 1
			want = sw > 0 and sw < 1 and math.min(1 / sw, 2) or nil
		end
		if hum:GetAttribute("_WSMultC_PolyLoot") ~= want then hum:SetAttribute("_WSMultC_PolyLoot", want) end
	end
	if mover.goal then
		local goal = mover.goal
		if mover.mode == "tp" then
			hrp.CFrame = CFrame.new(goal) * (hrp.CFrame - hrp.Position)
			hrp.AssemblyLinearVelocity = Vector3.zero
			mover.goal = nil
		else
			local delta = goal - hrp.Position
			if flat(delta).Magnitude < 1 then
				mover.goal = nil
			else
				local stepLen = math.min(flat(delta).Magnitude, e.tweenSpeed * dt)
				local np = hrp.Position + flat(delta).Unit * stepLen
				-- stay on the ground so the reported path looks like running, not flying
				rp.FilterDescendantsInstances = {c, AnimalLive}
				local hit = workspace:Raycast(np + Vector3.new(0, 6, 0), Vector3.new(0, -30, 0), rp)
				local y = hit and (hit.Position.Y + hum.HipHeight + hrp.Size.Y / 2) or np.Y + math.clamp(delta.Y, -stepLen, stepLen)
				hrp.CFrame = CFrame.new(Vector3.new(np.X, y, np.Z)) * (hrp.CFrame - hrp.Position)
				hrp.AssemblyLinearVelocity = flat(delta).Unit * e.tweenSpeed
			end
		end
	end
	lastPos = hrp.Position
end)

-- ------------------------------------------------------------------ dodge
-- the mob that owns a telegraph = the aggressor standing nearest to it; its Damage attribute is the hit we'd take
local function telegraphDamage(p)
	local best, bd
	local folder = AnimalLive:FindFirstChild("Aggressors")
	for _, m in ipairs(folder and folder:GetChildren() or {}) do
		local ok, pos = pcall(function() return mobPos(m) end)
		if ok then
			local d = (pos - p.Position).Magnitude
			if d < 20 and (not bd or d < bd) then best, bd = m, d end
		end
	end
	return best and tonumber(best:GetAttribute("Damage"))
end
-- returns a safe point outside the first telegraph box the character stands in, or nil.
-- Weak hits (< smartDanger % of our current HP) aren't worth dodging: stepping out stops our swings, and a pack of
-- wolves kept us dodging for minutes (9.8k dodges, no kills). Our own hit knocks the mob back and cancels its attack.
local function dodgePoint(hrp, hum)
	for _, p in ipairs(CS:GetTagged("AttackBoxTelegraph")) do
		if p:IsA("BasePart") and p.Parent then
			local lp = p.CFrame:PointToObjectSpace(hrp.Position)
			local hx, hz = p.Size.X / 2 + e.dodgeMargin, p.Size.Z / 2 + e.dodgeMargin
			local dmg = hum and telegraphDamage(p)
			local weak = dmg and hum.Health > 0 and dmg < hum.Health * e.smartDanger / 100
			if not weak and math.abs(lp.X) < hx and math.abs(lp.Z) < hz and math.abs(lp.Y) < p.Size.Y / 2 + 8 then
				-- leave through the nearest side
				local outs = {
					{hx - lp.X, Vector3.new(hx + 2, lp.Y, lp.Z)},
					{hx + lp.X, Vector3.new(-hx - 2, lp.Y, lp.Z)},
					{hz - lp.Z, Vector3.new(lp.X, lp.Y, hz + 2)},
					{hz + lp.Z, Vector3.new(lp.X, lp.Y, -hz - 2)},
				}
				table.sort(outs, function(a, b) return a[1] < b[1] end)
				local w = p.CFrame:PointToWorldSpace(outs[1][2])
				return Vector3.new(w.X, hrp.Position.Y, w.Z)
			end
		end
	end
end

-- ------------------------------------------------------------------ skills
local skillCd = {}   -- name -> os.clock() when ready
local seq = math.random(100000, 900000)
local AbilityData
pcall(function() AbilityData = require(RS.Ability_Engine.Data.AbilityData) end)
local castPos = {}   -- name -> where we stood when we fired it (the heal field's centre)
AbilityCastResult.OnClientEvent:Connect(function(_, name, ok, reason, cd)
	if type(name) ~= "string" then return end
	local left = tonumber(cd) or 0
	skillCd[name] = os.clock() + math.max(left, ok and 1 or 2)
	if ok then
		st.skills += 1
		log("ใช้สกิล " .. name)
		local def = AbilityData and AbilityData[name]
		if name == "AreaHeal" and castPos[name] then
			healZone = {c = castPos[name], untilT = os.clock() + (def and def.Duration or 7.5) - 0.2, r = def and def.Radius or 18}
		end
	end
end)
local function equippedSkills()
	local list = {}
	for i = 1, 3 do
		local s = plr:GetAttribute("AbilitySlot" .. i)
		if type(s) == "string" and s ~= "" then list[#list + 1] = s end
	end
	return list
end
local HEALS = {AreaHeal = true, QuickHeal = true}
local function useSkills(targetPos)
	local inst = st.tw and e.instSkill
	if not (e.skill or inst) then return end
	-- AoE skills (meteor showers, cannon) land where they're aimed: the middle of the pack around the target
	if inst and targetPos then
		local sum, n = Vector3.zero, 0
		for _, f in ipairs({"Aggressors", "Passives"}) do
			local folder = AnimalLive:FindFirstChild(f)
			for _, m in ipairs(folder and folder:GetChildren() or {}) do
				if wanted(m) then
					local mp = mobPos(m)
					if flat(mp - targetPos).Magnitude < 18 then sum += mp; n += 1 end
				end
			end
		end
		if n > 0 then targetPos = sum / n end
	end
	local _, hrp = char()
	if not hrp then return end
	for _, name in ipairs(equippedSkills()) do
		if os.clock() >= (skillCd[name] or 0) then
			local isHeal = HEALS[name]
			local instant = e.skillMode == "ใช้ทันทีที่คูลดาวน์หมด" and e.skill
			local go = instant or (isHeal and hpPct() <= e.healAt) or (not isHeal and targetPos)
			if isHeal and not instant and hpPct() > e.healAt then go = false end
			if go then
				seq = seq % 2147483647 + 1
				skillCd[name] = os.clock() + 2   -- until the server answers
				castPos[name] = hrp.Position
				-- heals go without a position, exactly like the game's own button (AreaHeal.GetTargetPosition = nil)
				pcall(function() AbilityFired:FireServer(seq, name, (not isHeal) and (targetPos or hrp.Position) or nil) end)
			end
		end
	end
end

-- ------------------------------------------------------------------ loot
-- item drops (weapons / armor / bones / food) are workspace.WorldBits.<id>.<part>.ProximityPrompt "Pick Up";
-- XP and coins are granted on kill and only fly to you visually
local lootTried = {}   -- prompt -> {n, at}
local function nextDrop(hrp)
	local wb = workspace:FindFirstChild("WorldBits")
	if not wb then return end
	local best, bd
	for _, d in ipairs(wb:GetChildren()) do
		local pr = d:FindFirstChildWhichIsA("ProximityPrompt", true)
		-- the game keeps these prompts Enabled = false (DropPromptLock) but firing them still picks up;
		-- wbFast lists the user ids the drop belongs to
		local owners = d:GetAttribute("wbFast")
		local mine = type(owners) ~= "string" or owners == "" or owners:find("," .. plr.UserId .. ",", 1, true) ~= nil
		if pr and mine and pr.ActionText == "Pick Up" then
			local t = lootTried[pr]
			if not (t and (t.n >= 6 or os.clock() - t.at < 1.5)) then
				local part = pr.Parent
				local pos = part:IsA("BasePart") and part.Position or (part:IsA("Attachment") and part.WorldPosition)
				if pos then
					local dist = (pos - hrp.Position).Magnitude
					if dist <= e.lootRadius and (not bd or dist < bd) then best, bd = {pr = pr, pos = pos}, dist end
				end
			end
		end
	end
	return best, bd
end
-- one step of looting; returns true while busy with a drop
local function lootStep(hrp)
	if not e.loot then return false end
	local drop, dist = nextDrop(hrp)
	if not drop then return false end
	local reach = math.max(drop.pr.MaxActivationDistance - 2, 3)
	if dist > reach then
		moveTo(drop.pos)
		st.status = ("ไปเก็บ %s · %.0f stud"):format(drop.pr.ObjectText, dist)
		return true
	end
	local t = lootTried[drop.pr] or {n = 0, at = 0}
	t.n += 1
	t.at = os.clock()
	lootTried[drop.pr] = t
	pcall(function()
		drop.pr.HoldDuration = 0
		if fireproximityprompt then fireproximityprompt(drop.pr) else drop.pr:InputHoldBegin(); task.wait(); drop.pr:InputHoldEnd() end
	end)
	if t.n == 1 then st.loots += 1; log("เก็บ " .. drop.pr.ObjectText) end
	st.status = "เก็บของ " .. drop.pr.ObjectText
	return true
end

-- ------------------------------------------------------------------ auto sell / dismantle by rarity
-- Inventory lives in PlayerData.Data.Inventory.{Weapons, Armors}[serial] = {Id, Count, Locked, Favorited, Source};
-- rarity = ItemRegistry[Id].Rarity. SellRequest:FireServer({[serial] = count}); DismantleRequest:FireServer({serials})
-- (one rarity per batch, max 50 -- the game's own dismantle deck refuses mixed rarities).
local RARITIES = {"Common", "Rare", "Epic", "Legendary", "Godly", "Secret", "Unknown"}
local ItemRegistry, PlayerDataMod
pcall(function() ItemRegistry = require(RS.Inventory_Engine.Modules.ItemRegistry) end)
local SecretSource
-- bag = Weapons + Armors slots; cap = InvLimits.GetCap(data) (50 + boosts)
local InvLimits
pcall(function() InvLimits = require(RS.Inventory_Engine.Modules.InvLimits) end)
local function bagState(d)
	if not (InvLimits and d) then return 0, 50 end
	local okU, used = pcall(InvLimits.CountSlots, d)
	local okC, cap = pcall(InvLimits.GetCap, d)
	return okU and used or 0, okC and cap or 50
end
pcall(function() SecretSource = require(RS.Inventory_Engine.Modules.SecretSource) end)
pcall(function() PlayerDataMod = require(plr.PlayerScripts:WaitForChild("Data_Client"):WaitForChild("PlayerData")) end)
local SellRequest = RS:WaitForChild("Inventory_Engine"):WaitForChild("Remotes"):WaitForChild("SellRequest")
local DismantleRequest = RS:WaitForChild("Crafting_Engine"):WaitForChild("Remotes"):WaitForChild("DismantleRequest")
SellRequest.OnClientEvent:Connect(function(ok, n, msg)
	if ok then st.sold = (st.sold or 0) + (tonumber(n) or 0); log(("ขายแล้ว %s"):format(tostring(n)))
	else log("ขายไม่ได้: " .. tostring(msg or n)) end
end)
DismantleRequest.OnClientEvent:Connect(function(ok, info, msg)
	if ok and type(info) == "table" then st.dismantled = (st.dismantled or 0) + (tonumber(info.Items) or 1); log(("ย่อยแล้ว %s ชิ้น"):format(tostring(info.Items or 1)))
	else log("ย่อยไม่ได้: " .. tostring(msg or info)) end
end)

local function invData()
	local ok, d = pcall(function() return PlayerDataMod:WaitFor().Data end)
	return ok and d or nil
end
-- every serial we may touch: unlocked, not favourite, not worn / held, not a starter weapon
local function candidates()
	local d = invData()
	if not d or not ItemRegistry then return {} end
	local worn = {}
	for _, serial in pairs(d.Equipped or {}) do worn[serial] = true end
	local out = {}
	-- Secret (scaling) gear copies the best plain item of the same kind / armor slot in the bag; removing that
	-- source zeroes the Secret item (that's how the Lightning Dragon helmet + chestplate lost their stats).
	-- SecretSource.Check(data, serial, alreadyRemoved) is the game's own guard -> skip every source.
	local removing = {}
	local function isSource(serial)
		if not SecretSource then return true end   -- can't tell -> don't touch anything
		local ok, r = pcall(SecretSource.Check, d, serial, removing)
		return not ok or r ~= nil
	end
	for _, cat in ipairs({"Weapons", "Armors"}) do
		for serial, it in pairs((d.Inventory or {})[cat] or {}) do
			local reg = ItemRegistry[it.Id]
			local upgraded = type(it.Meta) == "table" and (tonumber(it.Meta.UpgradeLevel) or 0) > 0
			if type(it) == "table" and reg and not it.Locked and not it.Favorited and not upgraded and not worn[serial]
				and it.Source ~= "Starter" and not isSource(serial) then
				removing[serial] = true
				out[#out + 1] = {serial = serial, id = it.Id, count = it.Count or 1, rarity = reg.Rarity or "Unknown"}
			end
		end
	end
	return out
end
-- dismantling is refused away from a crafting table ("Head back to the crafting bench to do that."): tables are
-- models tagged CraftingStation, the game's UI opens within 11 studs
-- farm spot follows the picked mobs: when none of them lives within anchorR of the spot but some are loaded
-- elsewhere, the spot moves to the middle of the nearest group of them (picked Frog + Crocodile while standing
-- on the Cobra spot: they were 290-340 studs off, the farm just waited). With no spot yet: here.
local lastFit = 0
local function fitAnchor()
	if not e.useAnchor then return end
	lastFit = os.clock()
	local _, hrp = char()
	if not hrp then return end
	local a = anchorPos()
	if not a then setAnchor(hrp.Position); log("ตั้งจุดฟาร์มตรงนี้") return end
	local pts = {}
	for _, f in ipairs({"Aggressors", "Passives"}) do
		local folder = AnimalLive:FindFirstChild(f)
		for _, m in ipairs(folder and folder:GetChildren() or {}) do
			if wanted(m) and (f == "Aggressors" or e.passives) then
				local ok, p = pcall(function() return mobPos(m) end)
				if ok then
					if flat(p - a).Magnitude <= e.anchorR then return end   -- spot still has picked mobs
					pts[#pts + 1] = p
				end
			end
		end
	end
	if #pts == 0 then return end
	local near, nd
	for _, p in ipairs(pts) do
		local d = (p - hrp.Position).Magnitude
		if not nd or d < nd then near, nd = p, d end
	end
	local sum, n = Vector3.zero, 0
	for _, p in ipairs(pts) do
		if flat(p - near).Magnitude <= math.max(60, e.anchorR * 0.8) then sum += p; n += 1 end
	end
	local c = sum / n
	setAnchor(c)
	log(("มอนที่เลือกไม่อยู่แถวจุดฟาร์มเดิม → ย้ายจุดฟาร์มไปกลางกลุ่ม (%d ตัว, ห่าง %.0f stud)"):format(n, flat(c - hrp.Position).Magnitude))
end
local trip = {active = false, at = 0, kind = nil}
local noProg = {t = nil, hp = 0, at = 0}
local healAvailable = function() return false end   -- set by the heal-item section (defined after the farm loop)
local shopTripPos = function() return nil end   -- set by the auto-buy section (defined after the farm loop)
local shopTripBuy = function() end
local function nearestStation(pos)
	local best, bd
	for _, m in ipairs(CS:GetTagged("CraftingStation")) do
		local ok, p = pcall(function() return m:GetPivot().Position end)
		if ok then
			local d = (p - pos).Magnitude
			if not bd or d < bd then best, bd = p, d end
		end
	end
	return best, bd
end
local function toDismantle()
	local byR, n = {}, 0
	for _, c in ipairs(candidates()) do
		if e.disRar[c.rarity] then byR[c.rarity] = byR[c.rarity] or {}; table.insert(byR[c.rarity], c.serial); n += 1 end
	end
	return byR, n
end
local function dismantleNow()
	local byR = toDismantle()
	for _, serials in pairs(byR) do
		for i = 1, #serials, 50 do
			local batch = {}
			for j = i, math.min(i + 49, #serials) do batch[#batch + 1] = serials[j] end
			pcall(function() DismantleRequest:FireServer(batch) end)
			task.wait(1.5)
		end
	end
end
local function invPass(manual)
	local list = candidates()
	-- dismantle wins when a rarity is ticked in both lists
	if e.dismantle or manual then
		local _, n = toDismantle()
		if n > 0 then
			local _, hrp = char()
			local _, d = nearestStation(hrp and hrp.Position or Vector3.zero)
			if d and d <= 10 then
				dismantleNow()
			elseif not trip.active and not st.towerSrv and (manual or n >= math.min(e.disMin, select(2, bagState(invData())) or e.disMin) or (e.disWhenFull and (function()
				local used, cap = bagState(invData())
				return used >= cap - e.bagFree
			end)())) then
				trip.active, trip.at, trip.kind = true, os.clock(), "craft"
				log(("ของรอย่อย %d ชิ้น → ไปโต๊ะคราฟ"):format(n))
			end
		end
	end
	if e.sell then
		local sell, n = {}, 0
		for _, c in ipairs(list) do
			if e.sellRar[c.rarity] and not (e.dismantle and e.disRar[c.rarity]) then sell[c.serial] = c.count; n += 1 end
		end
		if n > 0 then pcall(function() SellRequest:FireServer(sell) end) end
	end
end
st.invPass = invPass   -- debug handle
st.setAnchor = function(pos) setAnchor(pos) end
st.cfg = e
task.spawn(function()
	while alive() do
		if e.sell or e.dismantle then pcall(invPass) end
		for _ = 1, math.max(5, e.invEvery) do if not alive() then break end task.wait(1) end
	end
end)

-- ------------------------------------------------------------------ auto buy (Merchant)
-- The coin shop: Data.Merchant.Slots = {{Key, Remaining}} (5 daily offers + unlocked extra slots, restock every 12 h,
-- NextRestockAt). Merchant_Engine.Remotes.PurchaseRequest:FireServer(key) buys one; the server answers
-- (ok, ?, reason) and refuses "not-at-merchant" unless we stand by a "MerchantStation"-tagged model (UI opens at 11).
-- MerchantConfig.Get(key) -> {ItemId, Price}; weapons / armour offers are keyed "EQ_<item>".
local MerchantConfig
pcall(function() MerchantConfig = require(RS.Merchant_Engine.MerchantConfig) end)
local PurchaseRequest = RS:WaitForChild("Merchant_Engine"):WaitForChild("Remotes"):WaitForChild("PurchaseRequest")
local buyReply = nil
PurchaseRequest.OnClientEvent:Connect(function(ok, _, reason) buyReply = {ok = ok, reason = reason} end)
local BUY_REASON = {coins = "เหรียญไม่พอ", ["not-at-merchant"] = "ไม่ได้ยืนที่ร้าน", ["inventory-full"] = "กระเป๋าเต็ม",
	["out-of-stock"] = "ของหมด", ["not-offered"] = "วันนี้ไม่มีขาย"}
local buyBlockUntil = 0
-- the station only exists while streamed in -> remember where it was
local function merchantPos(from)
	local best, bd
	for _, m in ipairs(CS:GetTagged("MerchantStation")) do
		local ok, p = pcall(function() return m:IsA("Model") and m:GetPivot().Position or m.Position end)
		if ok then
			local d = from and (p - from).Magnitude or 0
			if not bd or d < bd then best, bd = p, d end
		end
	end
	if best then
		local cur = e.merchantPos
		if not cur or (Vector3.new(cur[1], cur[2], cur[3]) - best).Magnitude > 3 then
			e.merchantPos = {math.floor(best.X * 10) / 10, math.floor(best.Y * 10) / 10, math.floor(best.Z * 10) / 10}
			sv()
			log("จำตำแหน่งร้าน Merchant แล้ว")
		end
		return best
	end
	local a = e.merchantPos
	return a and Vector3.new(a[1], a[2], a[3]) or nil
end
-- offers we want and can afford (keeping buyKeep coins)
local function shopWants(d)
	local out = {}
	if not (MerchantConfig and d and d.Merchant) then return out end
	local coins = tonumber(d.Coins) or 0
	for _, slot in ipairs(d.Merchant.Slots or {}) do
		local left = tonumber(slot.Remaining) or 0
		local ent = left > 0 and MerchantConfig.Get(slot.Key)
		if ent then
			local want
			if MerchantConfig.IsEquipment(ent) then
				local def = ItemRegistry and ItemRegistry[ent.ItemId]
				want = def and e.buyEqRar[def.Rarity or "Common"]
			else
				want = e.buyPick[ent.ItemId]
			end
			local price = tonumber(ent.Price) or 0
			if want and coins - price >= e.buyKeep then
				out[#out + 1] = {key = slot.Key, id = ent.ItemId, price = price, left = left}
			end
		end
	end
	return out, coins
end
local function buyNow()
	local bought = 0
	for _, o in ipairs((shopWants(invData()))) do
		for _ = 1, o.left do
			local d = invData()
			if not d or (tonumber(d.Coins) or 0) - o.price < e.buyKeep then break end
			buyReply = nil
			pcall(function() PurchaseRequest:FireServer(o.key) end)
			local t0 = os.clock()
			while not buyReply and os.clock() - t0 < 4 do task.wait(0.1) end
			if not (buyReply and buyReply.ok) then
				local why = buyReply and tostring(buyReply.reason) or "ไม่ตอบ"
				log(("ซื้อ %s ไม่ได้: %s"):format(o.id, BUY_REASON[why] or why))
				if why ~= "out-of-stock" then buyBlockUntil = os.clock() + 300 return bought end
				break
			end
			bought += 1
			st.bought = (st.bought or 0) + 1
			log(("ซื้อ %s (%d เหรียญ)"):format(o.id, o.price))
			task.wait(0.4)
		end
	end
	return bought
end
st.buyNow = buyNow   -- debug handle
shopTripPos = function(from) return merchantPos(from) end
shopTripBuy = function() buyNow() end
-- every 20 s: something worth buying -> buy if we stand at the shop, else (farming) walk there
task.spawn(function()
	while alive() do
		for _ = 1, 20 do if not alive() then return end task.wait(1) end
		if e.autoBuy and not trip.active and os.clock() > buyBlockUntil then
			pcall(function()
				local wants = shopWants(invData())
				if #wants == 0 then return end
				local _, hrp = char()
				if not hrp then return end
				local pos = merchantPos(hrp.Position)
				if pos and (pos - hrp.Position).Magnitude <= 10 then
					buyNow()
				elseif pos and e.farm and e.buyTrip and not st.towerSrv then
					trip.active, trip.at, trip.kind = true, os.clock(), "shop"
					log(("ร้านมีของที่ตั้งไว้ %d อย่าง → เดินไปซื้อ"):format(#wants))
				elseif not pos then
					st.shopNote = "ยังไม่รู้ว่าร้านอยู่ไหน: เดินผ่านร้านในเมืองสักครั้ง สคริปต์จะจำเอง"
				end
			end)
		end
	end
end)
-- remember the shop the moment it streams in
CS:GetInstanceAddedSignal("MerchantStation"):Connect(function()
	task.wait(1)
	local _, hrp = char()
	pcall(merchantPos, hrp and hrp.Position)
end)
task.spawn(function() local _, hrp = char() pcall(merchantPos, hrp and hrp.Position) end)

-- ------------------------------------------------------------------ auto stats
-- Free points = Data.StatPoints + Data.BankedPoints (Upgrades_Client); spent with
-- Stats_Engine.Remotes.AllocateUpgrade:FireServer(stat, amount), stat = "Damage" | "Health" | "Defense";
-- current levels in Data.Upgrades. A re-stat costs money, so nothing is spent unless the user gave the stat a weight.
local STATS = {"Damage", "Health", "Defense"}
local AllocateUpgrade = RS:WaitForChild("Stats_Engine"):WaitForChild("Remotes"):WaitForChild("AllocateUpgrade")
local function freePoints(d) return (tonumber(d.StatPoints) or 0) + (tonumber(d.BankedPoints) or 0) end
-- the stat furthest below its share of the weights gets the next point
local function nextStat(d)
	local total = 0
	for _, s in ipairs(STATS) do total += e.statW[s] or 0 end
	if total <= 0 then return nil end
	local best, bestGap
	for _, s in ipairs(STATS) do
		local w = e.statW[s] or 0
		if w > 0 then
			local have = tonumber((d.Upgrades or {})[s]) or 0
			local gap = have / w
			if not bestGap or gap < bestGap then best, bestGap = s, gap end
		end
	end
	return best
end
task.spawn(function()
	while alive() do
		if e.autoStats then
			pcall(function()
				local d = invData()
				if not d then return end
				local pts = freePoints(d)
				if pts > 0 then
					local s = nextStat(d)
					if s then
						AllocateUpgrade:FireServer(s, 1)
						st.statsSpent = (st.statsSpent or 0) + 1
						log(("อัป %s +1 (เหลือ %d แต้ม)"):format(s, pts - 1))
					end
				end
			end)
		end
		task.wait(e.autoStats and 0.6 or 2)
	end
end)

-- ------------------------------------------------------------------ auto claim
-- Quests: Quest_Engine.Remotes.Claim:FireServer(questId) (the Quests window's Claim button); ids come from
--   Data.Quests.Daily.Slots, Achievements.Progress and Story.Active; Daily/Achievements .Completed = already claimed.
-- Index: Index_Engine.Remotes.ClaimReward:InvokeServer(category, key) for entries not yet "Claimed".
-- Playtime: Reward_Engine.Remotes.ClaimPlaytime:InvokeServer(tier); Data.Rewards.Playtime.Claimed[tier].
-- Daily login: Reward_Engine.Remotes.ClaimDaily:InvokeServer() once Data.Rewards.Daily.NextDailyAt has passed.
local QuestClaim = RS:WaitForChild("Quest_Engine"):WaitForChild("Remotes"):WaitForChild("Claim")
local IndexClaim = RS:WaitForChild("Index_Engine"):WaitForChild("Remotes"):WaitForChild("ClaimReward")
local RewardRemotes = RS:WaitForChild("Reward_Engine"):WaitForChild("Remotes")
local ClaimPlaytime = RewardRemotes:WaitForChild("ClaimPlaytime")
local ClaimDaily = RewardRemotes:WaitForChild("ClaimDaily")
local questTried = {}   -- id -> os.clock() of the last attempt (unfinished quests are refused; retry slowly)
-- quest rewards arrive as ShowRewardPopup(rewards, claimId) and are only granted on ConfirmReward(claimId), which the
-- game sends when the popup is closed -> confirm it ourselves so an AFK farm doesn't leave rewards hanging
local confirmed = {}
pcall(function()
	RewardRemotes:WaitForChild("ShowRewardPopup").OnClientEvent:Connect(function(_, claimId)
		if not claimId or not e.claimQuest then return end
		task.delay(2, function()
			if confirmed[claimId] or not alive() then return end
			confirmed[claimId] = true
			pcall(function() RewardRemotes.ConfirmReward:FireServer(claimId) end)
			st.claims = (st.claims or 0) + 1
			log("รับรางวัลเควส")
		end)
	end)
end)
local function claimPass()
	local d = invData()
	if not d then return end
	if e.claimQuest then
		local q = d.Quests or {}
		local ids = {}
		local daily = q.Daily or {}
		for _, id in pairs(daily.Slots or {}) do if not (daily.Completed or {})[id] then ids[#ids + 1] = id end end
		local ach = q.Achievements or {}
		for id in pairs(ach.Progress or {}) do if not (ach.Completed or {})[id] then ids[#ids + 1] = id end end
		for id in pairs((q.Story or {}).Active or {}) do ids[#ids + 1] = id end
		for _, id in ipairs(ids) do
			if os.clock() - (questTried[id] or -1e9) > 120 then
				questTried[id] = os.clock()
				pcall(function() QuestClaim:FireServer(id) end)
				task.wait(0.25)
			end
		end
	end
	if e.claimIndex then
		for cat, t in pairs(d.Index or {}) do
			if type(t) == "table" then
				for key, state in pairs(t) do
					if state ~= "Claimed" then
						local ok, r = pcall(function() return IndexClaim:InvokeServer(cat, key) end)
						if ok and r then st.claims = (st.claims or 0) + 1; log("รับ Index " .. tostring(key)) end
						task.wait(0.3)
					end
				end
			end
		end
	end
	local rw = d.Rewards or {}
	if e.claimPlaytime then
		local claimed = ((rw.Playtime or {}).Claimed) or {}
		for tier = 1, 12 do
			if not claimed[tier] and not claimed[tostring(tier)] then
				local ok, r = pcall(function() return ClaimPlaytime:InvokeServer(tier) end)
				if ok and r and (r == true or (type(r) == "table" and r.ok ~= false and r.success ~= false)) then
					st.claims = (st.claims or 0) + 1; log("รับ Playtime ขั้น " .. tier)
				end
				break   -- tiers unlock in order: only the next one can be ready
			end
		end
	end
	if e.claimDaily then
		local dl = rw.Daily or {}
		local now = os.time()
		if (tonumber(dl.Available) or 0) > 0 or (tonumber(dl.NextDailyAt) and now >= dl.NextDailyAt) then
			local ok, r = pcall(function() return ClaimDaily:InvokeServer() end)
			if ok and r then st.claims = (st.claims or 0) + 1; log("รับ Daily") end
		end
	end
end
task.spawn(function()
	task.wait(3)
	while alive() do
		if e.claimQuest or e.claimIndex or e.claimPlaytime or e.claimDaily then pcall(claimPass) end
		for _ = 1, 30 do if not alive() then break end task.wait(1) end
	end
end)

-- ------------------------------------------------------------------ smart combat
-- Each mob runs _State IDLE -> CHASE -> ATTACK (telegraph appears, the hit lands ~0.8 s later) -> ...; our swings put
-- it in KNOCKBACK, which cancels the attack. So light hitters are simply out-traded, heavy ones are side-stepped:
-- every attack start near us is timed, every HP loss is pinned on the attack that caused it, and per mob type we keep
-- {attacks, hits, damage, windup}. When a mob that hits "too hard" (>= smartDanger % of current HP) starts an
-- attack within smartRange, we step out until its windup is over, then go back in.
local learn = e.learn
local mobState = {}    -- model -> {state, attackAt}
local recent = {}      -- attacks of the last 2 s: {name, at}
local function L(name)
	learn[name] = learn[name] or {att = 0, hits = 0, dmg = 0, wind = 0, windN = 0}
	return learn[name]
end
local function windupOf(name)
	local l = learn[name]
	if l and l.windN >= 2 then return math.clamp(l.wind / l.windN, 0.3, 2.5) end
	return 0.85
end
local function hitOf(m)
	local l = learn[m:GetAttribute("Animal") or "?"]
	if l and l.hits >= 2 then return l.dmg / l.hits end
	return tonumber(m:GetAttribute("Damage")) or 0
end
task.spawn(function()
	local lastSave = os.clock()
	while alive() do
		local _, hrp = char()
		local folder = AnimalLive:FindFirstChild("Aggressors")
		if hrp and folder then
			local now = os.clock()
			for _, m in ipairs(folder:GetChildren()) do
				local stt = m:GetAttribute("_State")
				local rec = mobState[m]
				if stt == "ATTACK" or rec then
					local ok, pos = pcall(function() return mobPos(m) end)
					if ok and (pos - hrp.Position).Magnitude < 45 then
						if not rec then rec = {}; mobState[m] = rec end
						if stt ~= rec.state then
							if stt == "ATTACK" then
								rec.attackAt = now
								local name = m:GetAttribute("Animal") or "?"
								L(name).att += 1
								table.insert(recent, {name = name, at = now})
							end
							rec.state = stt
						end
					end
				end
			end
			for m in pairs(mobState) do if not m.Parent then mobState[m] = nil end end
			while recent[1] and now - recent[1].at > 2 do table.remove(recent, 1) end
		end
		if os.clock() - lastSave > 30 then lastSave = os.clock(); sv() end
		task.wait(0.05)
	end
end)
-- HP loss -> the most recent attack that started 0.2-1.8 s before it
local function bindHurt(c)
	local hum = c:WaitForChild("Humanoid", 10)
	if not hum then return end
	local last = hum.Health
	hum.HealthChanged:Connect(function(h)
		if h < last and alive() then
			local now, best = os.clock(), nil
			for i = #recent, 1, -1 do
				local a = recent[i]
				if now - a.at >= 0.2 and now - a.at <= 1.8 then best = a break end
			end
			if best then
				local l = L(best.name)
				l.hits += 1
				l.dmg += last - h
				l.wind += now - best.at
				l.windN += 1
				best.at = -1e9   -- one hit per attack
			end
		end
		last = h
	end)
end
if plr.Character then task.spawn(bindHurt, plr.Character) end
plr.CharacterAdded:Connect(bindHurt)
-- point to step to while a dangerous attack winds up, or nil
-- how far a mob's hit reaches (Animal_Engine.Config): Haunted Tree Slam = 12-stud root eruption around it
local AnimalCfg
pcall(function() AnimalCfg = require(RS.Animal_Engine.Config) end)
local hitRadCache, areaCache = {}, {}
-- radius of an area attack (slam / impale / skyfall circle), 0 for plain melee
local function areaRadius(name)
	if areaCache[name] == nil then
		local r = 0
		pcall(function()
			local d = AnimalCfg.Get(name)
			r = math.max(tonumber(d.SlamRadius) or 0, tonumber(d.ImpaleRadius) or 0, tonumber(d.SkyfallRadius) or 0)
		end)
		areaCache[name] = r
	end
	return areaCache[name]
end
local function hitRadius(name)
	if hitRadCache[name] == nil then
		local r = 0
		pcall(function()
			local d = AnimalCfg.Get(name)
			r = math.max(tonumber(d.SlamRadius) or 0, tonumber(d.AttackRange) or 0, tonumber(d.ImpaleRadius) or 0,
				tonumber(d.SkyfallRadius) or 0)
		end)
		hitRadCache[name] = r
	end
	return hitRadCache[name]
end
local function smartEvade(hrp, hum)
	if not e.smart then return nil end
	local now = os.clock()
	-- every attack about to land on us is summed: one Haunted Tree slam (~5.7k) is under 15 % of our HP, but a pack of
	-- 3-4 trees slams together for 11k+ -> judged one by one, none was "dangerous" and we stood in all of them
	local total, need, push, worst, worstDmg = 0, 0, Vector3.zero, nil, 0
	for m, rec in pairs(mobState) do
		-- the attack START counts, not the current state: our swing puts the mob in KNOCKBACK 0.1 s later, but a Slam
		-- already wound up still lands ~0.6 s after it began. Requiring state == ATTACK ended the evade early and we
		-- walked back into the roots.
		if rec.attackAt and m.Parent then
			local name = m:GetAttribute("Animal") or "?"
			if now - rec.attackAt < windupOf(name) + 0.15 then
				local mp = mobPos(m)
				local d = flat(mp - hrp.Position).Magnitude
				local safeR = math.max(e.smartRange, hitRadius(name) + 4)
				if d < safeR then
					local dmg = hitOf(m)
					total += dmg
					need = math.max(need, safeR - d)
					local away = flat(hrp.Position - mp)
					away = away.Magnitude > 0.1 and away.Unit or -hrp.CFrame.LookVector
					push += away * dmg
					if dmg > worstDmg then worst, worstDmg = name, dmg end
				end
			end
		end
	end
	-- also anything >= 8 % of max HP: at full HP the "% of current HP" rule let 5.7k slams (9 % of 61k) through every time
	if total > 0 and total >= math.min(hum.Health * e.smartDanger / 100, hum.MaxHealth * 0.08) then
		local dir = flat(push)
		dir = dir.Magnitude > 0.1 and dir.Unit or -hrp.CFrame.LookVector
		local p = hrp.Position + dir * (need + 3)
		return Vector3.new(p.X, hrp.Position.Y, p.Z), worst, total
	end
end
do
	local function v3(v) return typeof(v) == "Vector3" and v or nil end
	local function segDist(p, a, b)
		local ab = flat(b - a)
		local ap = flat(p - a)
		local l2 = ab:Dot(ab)
		local t = l2 > 0.01 and math.clamp(ap:Dot(ab) / l2, 0, 1) or 0
		return (ap - ab * t).Magnitude
	end
	-- one active skill marker -> {kind, test(pos) -> inside?, away(pos) -> escape point}
	local HITS = {EFoxSnap = true, BPhxRake = true, MSerpSnap = true, EFoxImpact = true, EFoxListen = true, BPhxSnatch = true,
		MSerpSide = true, MSerpFuse = true, Lane = true, EFoxTrick = true, BPhxStrafe = true}
	local function shapeOf(v)
		if not (v:IsA("BasePart") and v.Parent) then return nil end
		if not HITS[v:GetAttribute("CobraVFXKind") or ""] or (v:GetAttribute("Ended") or "") ~= "" then return nil end
		local now = workspace:GetServerTimeNow()
		local s0 = tonumber(v:GetAttribute("StartedAt")) or now
		local hit = tonumber(v:GetAttribute("HitAt")) or tonumber(v:GetAttribute("SlamAt")) or tonumber(v:GetAttribute("FlingAt"))
			or (tonumber(v:GetAttribute("GoAt")) and tonumber(v:GetAttribute("GoAt")) + (tonumber(v:GetAttribute("Duration")) or 0.5))
			or s0 + (tonumber(v:GetAttribute("Windup")) or tonumber(v:GetAttribute("Hit")) or tonumber(v:GetAttribute("Land"))
				or tonumber(v:GetAttribute("Off")) or 1.0)
		if now > hit + 0.3 or now < hit - 0.7 then return nil end   -- only while it is about to land
		local o = v.Position
		local W = tonumber(v:GetAttribute("Width"))
		local R = tonumber(v:GetAttribute("Radius"))
		local fac = v3(v:GetAttribute("Facing"))
		local a, b = v3(v:GetAttribute("Start")) or v3(v:GetAttribute("From")), v3(v:GetAttribute("End")) or v3(v:GetAttribute("To"))
		local path = v:GetAttribute("Path")
		if v.Size.X > 1 or v.Size.Z > 1 then   -- a real telegraph part (Lane)
			local cf, hs = v.CFrame, v.Size / 2
			return function(p)
				local lp = cf:PointToObjectSpace(p)
				return math.abs(lp.X) < hs.X + 2.5 and math.abs(lp.Z) < hs.Z + 2.5
			end
		elseif R then
			local c = v3(v:GetAttribute("Center")) or o
			return function(p) return flat(p - c).Magnitude < R + 3 end
		elseif W and fac and tonumber(v:GetAttribute("Length")) then
			local L = tonumber(v:GetAttribute("Length"))
			local f = flat(fac)
			f = f.Magnitude > 0.01 and f.Unit or Vector3.new(0, 0, -1)
			return function(p)
				local rel = flat(p - o)
				local along = rel:Dot(f)
				return along > -3 and along < L + 3 and (rel - f * along).Magnitude < W / 2 + 2.5
			end
		elseif a and b then
			local hw = (W or 8) / 2 + 2.5
			return function(p) return segDist(p, a, b) < hw end
		elseif type(path) == "string" then
			local pts = {}
			local nums = {}
			for n in path:gmatch("[-%d%.]+") do nums[#nums + 1] = tonumber(n) end
			for i = 1, #nums - 2, 3 do pts[#pts + 1] = Vector3.new(nums[i], nums[i + 1], nums[i + 2]) end
			local hw = (W or 8) / 2 + 2.5
			return function(p)
				for i = 1, #pts - 1 do if segDist(p, pts[i], pts[i + 1]) < hw then return true end end
				return #pts == 1 and flat(p - pts[1]).Magnitude < hw
			end
		elseif v3(v:GetAttribute("Center")) then
			local c = v:GetAttribute("Center")
			return function(p) return flat(p - c).Magnitude < 11 end
		end
		return nil
	end
	local cache = {at = 0, list = {}}
	st.skillShapes = function()
		if os.clock() - cache.at < 0.05 then return cache.list end
		cache.at = os.clock()
		local list = {}
		for _, v in ipairs(CS:GetTagged("CobraAttackVisual")) do
			local ok, f = pcall(shapeOf, v)
			if ok and f then list[#list + 1] = f end
		end
		cache.list = list
		return list
	end
	st.skillDanger = function(pos)
		for _, f in ipairs(st.skillShapes()) do if f(pos) then return true end end
		return false
	end
	-- inside a skill area: the nearest spot (rings of 8-40 studs around us) that no active skill covers
	st.skillEscape = function(hrp)
		if not st.skillDanger(hrp.Position) then return nil end
		for _, r in ipairs({8, 14, 22, 32, 42}) do
			for i = 0, 11 do
				local a = i * math.pi / 6
				local p = hrp.Position + Vector3.new(math.cos(a) * r, 0, math.sin(a) * r)
				if not st.dangerAt(p) then return p end
			end
		end
		return nil
	end
	st.dangerAt = function(pos)
		if st.dragonDanger and st.dragonDanger(pos) then return true end
		if st.skillDanger(pos) then return true end
		local now = os.clock()
		for m, rec in pairs(mobState) do
			if rec.attackAt and m.Parent then
				local name = m:GetAttribute("Animal") or "?"
				if now - rec.attackAt < windupOf(name) + 0.15 then
					local safeR = math.max(e.smartRange, hitRadius(name) + 4)
					if flat(mobPos(m) - pos).Magnitude < safeR then return true end
				end
			end
		end
		for _, p in ipairs(CS:GetTagged("AttackBoxTelegraph")) do
			if p:IsA("BasePart") and p.Parent then
				local lp = p.CFrame:PointToObjectSpace(pos)
				if math.abs(lp.X) < p.Size.X / 2 + e.dodgeMargin and math.abs(lp.Z) < p.Size.Z / 2 + e.dodgeMargin
					and math.abs(lp.Y) < p.Size.Y / 2 + 8 then return true end
			end
		end
		return false
	end
end
local function learnText()
	local rows = {}
	for name, l in pairs(learn) do
		if l.att > 0 then
			rows[#rows + 1] = ("%s: ตี %d · โดน %d%s%s"):format(name, l.att, l.hits,
				l.hits > 0 and (" · เฉลี่ย %d"):format(l.dmg / l.hits) or "",
				l.windN > 0 and (" · ง้าง %.2fs"):format(l.wind / l.windN) or "")
		end
	end
	table.sort(rows)
	return #rows > 0 and table.concat(rows, "\n") or "ยังไม่มีข้อมูล (เรียนรู้ระหว่างฟาร์ม)"
end

-- ------------------------------------------------------------------ farm loop
local combo, swingAt, swinging = 0, 0, false
local function endCombo()
	-- the game's weapon client closes its own combo; only the raw-remote mode has to send 0
	if swinging and e.attackMode ~= ATTACK_GAME then pcall(function() WeaponAttack:FireServer(0) end) end
	swinging, combo = false, 0
end
-- turn toward the target only when we're clearly off (rotating every frame froze the walk animation)
local function swingNow(c)
	st.combatAt = os.clock()   -- the map warp refuses for COMBAT_LOCK (8 s) after a fight
	if e.attackMode == ATTACK_GAME then
		local tool = c:FindFirstChildOfClass("Tool")
		if tool then pcall(function() tool:Activate() end) end
		swinging = true
	elseif os.clock() >= swingAt then
		combo = combo % 3 + 1
		swinging = true
		swingAt = os.clock() + e.swing
		pcall(function() WeaponAttack:FireServer(combo) end)
	end
end
-- Facing: the old 10 Hz CFrame snap fought Humanoid.AutoRotate (which turns us toward where we walk) -> the body
-- flicked back and forth while circling a mob ("กระตุก"). Now AutoRotate is off while we face something and the turn
-- is eased every frame in the walk render step; only a big turn right before a swing still snaps (hitbox is in front).
local function face(hrp, pos)
	local dir = flat(pos - hrp.Position)
	if dir.Magnitude < 0.5 then return end
	faceGoal, faceUntil = pos, os.clock() + 0.4
	if hrp.CFrame.LookVector:Dot(dir.Unit) < 0.3 then
		hrp.CFrame = CFrame.lookAt(hrp.Position, hrp.Position + dir)
	end
end
-- Kill Aura: any aggressor inside weapon reach gets swung at (the server's hitbox needs us next to it, so a real
-- long-range aura is impossible)
local function aura(c, hrp)
	if not (e.aura and e.attack) or os.clock() < busyUntil then return false end
	-- riding past: drawing the weapon would throw us off the mount (5 re-mounts in 30 s on the way back)
	if c:GetAttribute("Mounted") == true then return false end
	local folder = AnimalLive:FindFirstChild("Aggressors")
	for _, m in ipairs(folder and folder:GetChildren() or {}) do
		if mobAlive(m) then
			local ok, pos = pcall(function() return mobPos(m) end)
			if ok and flat(pos - hrp.Position).Magnitude <= e.reach and math.abs(pos.Y - hrp.Position.Y) < 12 then
				st.fightUntil = os.clock() + 2
				if ensureWeapon() then face(hrp, pos); swingNow(c) end
				return true
			end
		end
	end
	return false
end
local orbitAng = 0
local retreating = false
local lockStart = 0

task.spawn(function()
	while alive() do
		local dt = 0.1
		local ok, err = pcall(function()
			local farmOn = e.farm or st.tw ~= nil
			if manual() then
				backtrack.i = nil
				if st.target or path.wps then st.target = nil; lookAt = nil; endCombo(); path.wps = nil end
				setControls(true)
				local _, _, hum = char()
				if hum and not hum.AutoRotate then hum.AutoRotate = true end
				st.status = ("คุณบังคับเดินเอง · บอทพัก (ต่อเองใน %.0f วิหลังปล่อยปุ่ม)"):format(math.max(0, manualUntil - os.clock()))
				return
			end
			if backtrack.i and os.clock() < backtrack.untilT then
				local c, hrp, hum = char()
				if not hrp then backtrack.i = nil return end
				local q = trail[backtrack.i]
				while q and flat(Vector3.new(q[1], q[2], q[3]) - hrp.Position).Magnitude < 3 and backtrack.i > backtrack.stop do
					backtrack.i -= 1
					q = trail[backtrack.i]
				end
				if not q or backtrack.i <= backtrack.stop then backtrack.i = nil; path.wps = nil return end
				setControls(false)
				mover.goal = nil
				mover.walk = Vector3.new(q[1], q[2], q[3])
				st.status = ("Watchdog: เดินย้อนรอยเท้า (%d)"):format(backtrack.i - backtrack.stop)
				return
			end
			backtrack.i = nil
			if trip.active then
				local _, hrp = char()
				if not hrp then return end
				local shop = trip.kind == "shop"
				local pos, d
				if shop then
					pos = shopTripPos(hrp.Position)
					d = pos and (pos - hrp.Position).Magnitude
				else
					pos, d = nearestStation(hrp.Position)
				end
				-- the shop is in town, far from most farm spots: allow a longer walk
				if not pos or os.clock() - trip.at > (shop and 300 or 120) then
					trip.active = false
					log(shop and "ไปร้านไม่ถึง (หมดเวลา)" or "ไปโต๊ะคราฟไม่ถึง (หมดเวลา)")
				elseif d > 8 then
					endCombo(); lookAt = nil
					moveTo(pos)
					st.status = (shop and "เดินไปร้าน Merchant เพื่อซื้อของ · %.0f stud" or "เดินไปโต๊ะคราฟเพื่อย่อย · %.0f stud"):format(d)
					return
				else
					stopMove()
					if shop then
						st.status = "ซื้อของที่ร้าน Merchant"
						shopTripBuy()
					else
						st.status = "ย่อยของที่โต๊ะคราฟ"
						dismantleNow()
					end
					trip.active = false
					return
				end
			end
			-- Auto Tower: walk to the door / start the next floor, or hold still between floors (see the Tower tab)
			if st.towerLobby and st.towerLobby() then return end
			if st.dungeonLobby and st.dungeonLobby() then return end
			if st.harpoonStep and st.harpoonStep() then return end
			-- Auto Boss on its own (Auto Farm off): fight only a picked boss that is up in range, otherwise hands off
			local bossOnly = not farmOn and e.bossHunt and next(e.bossPick) ~= nil
			local bossNow
			if bossOnly and (not st.extBusy or st.extBusy == "gather") then
				local _, bh = char()
				bossNow = bh and bossTarget(bh)
				local trip = not bossNow and bh and st.bossTrip and st.bossTrip(bh)
				if trip then
					st.bossActive = true
					st.target, lookAt = nil, nil
					endCombo()
					st.tripMove(trip)
					st.status = ("Auto Boss: ไปหา %s (ป้ายบอกว่าเกิดแล้ว) · %.0f stud"):format(trip.kind, trip.d)
					return
				end
			end
			-- Auto Gather: a mob came at us while gathering -> fight it here (st.defend), gathering waits
			local defend = (e.gather or e.fishAuto or e.dungeonAuto or e.towerAuto) and not farmOn and st.defend and mobAlive(st.defend) and st.defend or nil
			if defend then st.blocker = defend; if st.target ~= defend then st.target = defend end end
			local holding = st.lootHold and os.clock() < st.lootHold.untilT   -- boss loot pick-up (also Auto Boss alone)
			if not farmOn and not bossNow and not defend and not holding then
				-- a helper script (quest runner) is driving the character through st.api: hands off
				if st.extBusy then st.status = st.extStatus or "สคริปต์เควสกำลังทำงาน"; return end
				-- Auto Boss alone and nothing up: wait at the boss's spawn like a player would. Waiting where the last one
				-- died left us 100-160 studs off behind the Savanna rocks, and every other Ancient Elephant spawn the walk
				-- there got stuck (backtrack / warp to Savanna Town, 20-35 s late) -> make that walk in the quiet time
				if bossOnly then
					local _, hw = char()
					local spot, wk, wd
					if hw and st.bossWaitSpot then spot, wk, wd = st.bossWaitSpot(hw) end
					if spot then
						st.bossActive = false
						if st.target then st.target = nil; lookAt = nil; endCombo() end
						if (e.lootAlways or e.loot) and lootStep(hw) then return end
						moveTo(spot)
						st.status = ("Auto Boss: ไปรอที่จุดเกิด %s · %.0f stud"):format(tostring(wk), wd or 0)
						return
					end
				end
				st.bossActive = false
				if bossOnly and st.target and not mobAlive(st.target) then
					st.kills += 1
					log(("ฆ่าบอส %s (รวม %d)"):format(tostring(st.target:GetAttribute("Animal")), st.kills))
				end
				if st.target then st.target = nil; lookAt = nil; endCombo(); stopMove() end
				-- check the real ControlModule state, not just our flag: a respawn / rejoin / older copy of the script can
				-- leave it disabled while controlsOff says false -> the player can't walk ("ขาแข็ง")
				if not ((e.lootAlways or (bossOnly and e.loot)) and mover.walk) then
					if controlsOff then mover.walk = nil end
					setControls(true)
				end
				local _, hrp, hum = char()
				if hum and not hum.AutoRotate then hum.AutoRotate = true end
				if bossOnly then
					local names = {}
					for k in pairs(e.bossPick) do names[#names + 1] = k end
					table.sort(names)
					st.status = ("Auto Boss: รอบอสเกิด (%s · ระยะ %d)"):format(table.concat(names, ", "), e.bossRange)
				else
					st.status = "ปิดอยู่"
				end
				if hrp and (e.lootAlways or (bossOnly and e.loot)) then lootStep(hrp) end
				return
			end
			local c, hrp, hum = char()
			if not c then st.status = "รอตัวละครเกิด"; st.target = nil; endCombo() return end
			-- thousands of studs from the farm spot = another area (dungeon, tower, event island): don't try to ride
			-- back across the map (we tried a 9,800-stud trip while the player was in a dungeon)
			do
				local a0 = anchorPos()
				if e.farm and a0 and flat(a0 - hrp.Position).Magnitude > 3000 then
					if st.target then st.target = nil; lookAt = nil; endCombo() end
					stopMove()
					st.status = ("อยู่คนละพื้นที่กับจุดฟาร์ม (ห่าง %.0f stud) · พักไว้ กลับเข้าพื้นที่แล้วจะฟาร์มต่อเอง"):format(flat(a0 - hrp.Position).Magnitude)
					return
				end
			end

			-- target: keep the locked one until it dies / leaves range (lock mode never switches early)
			local t = st.target
			if t and not mobAlive(t) then
				st.kills += 1
				log(("ฆ่า %s (รวม %d)"):format(tostring(t:GetAttribute("Animal")), st.kills))
				-- a boss drops its loot only after its death animation: stay and pick it all up before warping off
				if t:GetAttribute("Tier") == "Boss" and not st.tw then
					local dd = 3
					pcall(function() dd = tonumber(AnimalCfg.BOSS_DEATH_DURATION) or 3 end)
					local okP, p = pcall(mobPos, t)
					st.lootHold = {untilT = os.clock() + dd + 4, at = okP and p or hrp.Position}
				end
				t = nil
				st.target = nil
			end
			local lh = st.lootHold
			if lh and os.clock() < lh.untilT then
				endCombo(); lookAt = nil
				if lootStep(hrp) then
					lh.untilT = math.max(lh.untilT, os.clock() + 1.5)   -- still finding drops: keep going
					return
				end
				if flat(lh.at - hrp.Position).Magnitude > 12 then moveTo(lh.at, true) else stopMove() end
				st.status = ("รอของบอสดรอป · %.0f วิ"):format(lh.untilT - os.clock())
				return
			end
			st.lootHold = nil
			local anchor = anchorPos()
			-- inside / next to Ignarok's Rift: step out before its 5 s join timer pulls us into the Demon Lord arena
			if st.rift then
				local v = flat(hrp.Position - st.rift)
				if v.Magnitude < 29 then
					local dir = v.Magnitude > 1 and v.Unit or Vector3.new(1, 0, 0)
					endCombo(); lookAt = nil
					moveTo(st.rift + dir * 60)
					st.status = ("ออกจากประตู Ignarok's Rift (%.0f stud) ไม่ให้ถูกดูดเข้าสนามบอส"):format(v.Magnitude)
					return
				end
			end
			local boss = bossTarget(hrp)
			-- a mob standing on us (st.blocker) is finished first, the boss waits: swapping between them every tick
			-- (Spider <-> Gargoyle) meant hitting neither
			if boss and st.blocker and st.blocker ~= boss and mobAlive(st.blocker)
				and flat(mobPos(st.blocker) - hrp.Position).Magnitude < e.reach + 12 then
				boss = nil
				t = st.blocker
			end
			st.bossActive = boss ~= nil
			if not boss and not (t and t == st.blocker and mobAlive(t)) and st.bossTrip then
				local trip = st.bossTrip(hrp)
				if trip then
					st.bossActive = true
					st.target, lookAt = nil, nil
					endCombo()
					st.tripMove(trip)
					st.status = ("ไปหาบอส %s (ป้ายบอกว่าเกิดแล้ว) · %.0f stud"):format(trip.kind, trip.d)
					return
				end
			end
			if boss then
				if t ~= boss then
					t = boss
					lockStart = os.clock()
					log(("บอสเกิด → ไปตี %s (HP %s)"):format(tostring(boss:GetAttribute("Animal")), tostring(boss:GetAttribute("Health"))))
				end
			else
			if t and e.targetMode ~= "ล็อกตัวเดิมจนตาย" then
				-- out of the spot circle AND not near us (a mob near us counts as a candidate, see NEAR_R)
				if anchor and flat(mobPos(t) - anchor).Magnitude > e.anchorR + 30
					and (mobPos(t) - hrp.Position).Magnitude > NEAR_R + 20 then t = nil
				elseif not anchor and (mobPos(t) - hrp.Position).Magnitude > (st.tw and 400 or e.radius) + 50 then t = nil end
			end
			if st.blocker and not mobAlive(st.blocker) then st.blocker = nil end
			if t and e.targetMode ~= "ล็อกตัวเดิมจนตาย" and not wanted(t) and t ~= st.blocker then t = nil end
			-- non-lock modes re-check twice a second: a mob that (re)spawned closer / weaker takes over,
			-- with a margin so two similar mobs don't flip-flop
			-- a mob we already hurt is finished first: our hits knock it back out of reach, and re-evaluating then
			-- swapped a half-dead Cobra (177k/300k) for a full one 100 studs away, back and forth
			local committed = t and mobAlive(t) and mobHp(t) < (tonumber(t:GetAttribute("MaxHealth")) or math.huge) * 0.97
				and flat(mobPos(t) - hrp.Position).Magnitude < 45
			if t and not committed and t ~= st.blocker and e.targetMode ~= "ล็อกตัวเดิมจนตาย" and os.clock() - (st.reevalAt or 0) > 0.5 then
				st.reevalAt = os.clock()
				local cand, candV, pool = pickTarget(hrp)
				if cand and cand ~= t then
					local better
					if e.targetMode == SMART_TARGET then
						-- don't drop the mob we're already hitting; otherwise switch when the new route is clearly better
						local dt = flat(mobPos(t) - hrp.Position).Magnitude
						if dt > e.reach + 2 then
							local curV = routeValue(hrp.Position, {m = t, p = mobPos(t)}, pool or {})
							local dc = flat(mobPos(cand) - hrp.Position).Magnitude
							-- walking to a far one while a picked mob stands right here: take the close one
							better = (candV and candV > curV * 1.3) or (dc <= CLOSE_R and dt > CLOSE_R * 2)
						end
					elseif e.targetMode == "เลือดน้อยสุด" then
						better = (tonumber(cand:GetAttribute("Health")) or 0) < (tonumber(t:GetAttribute("Health")) or 0) * 0.8
					elseif e.targetMode == "เลือดมากสุด" then
						better = (tonumber(cand:GetAttribute("Health")) or 0) > (tonumber(t:GetAttribute("Health")) or 0) * 1.25
					else
						local dt = flat(mobPos(t) - hrp.Position).Magnitude
						local dc = flat(mobPos(cand) - hrp.Position).Magnitude
						better = dc + 6 < dt and dc < dt * 0.8
					end
					if better then
						t = cand
						lockStart = os.clock()
						log(("สลับไป %s (ใกล้/ดีกว่า)"):format(tostring(cand:GetAttribute("Animal"))))
					end
				end
			end
			end -- boss
			if not t and farmOn then
				t = pickTarget(hrp)
				if t then lockStart = os.clock(); log(("ล็อก %s/%s HP %s"):format(tostring(t:GetAttribute("Animal")), tostring(t:GetAttribute("Tier")), tostring(t:GetAttribute("Health")))) end
			end
			st.target = t
			if not t then
				endCombo(); lookAt = nil
				if not farmOn then stopMove(); return end
				if st.tw then
					if not aura(c, hrp) then endCombo() end
					if (tonumber(plr:GetAttribute("TowerEnemies")) or 0) == 0 and lootStep(hrp) then return end
					local ws = st.towerWaitSpot and st.towerWaitSpot(hrp)
					local vdk = st.tw.kind == "vd"
					if ws and flat(ws - hrp.Position).Magnitude > 8 then
						local gr = st.towerT and st.towerT.greed
						local inRoom = vdk and (plr:GetAttribute("DungeonState") == "fight" or (gr and gr.at == ws))
							and math.abs(ws.Y - hrp.Position.Y) < 12 and flat(ws - hrp.Position).Magnitude < 160
						if not (inRoom and st.hopTo and st.hopTo(Vector3.new(ws.X, hrp.Position.Y, ws.Z), ws, false)) then
							moveTo(ws)   -- between rooms: walked (teleporting down the stairs got us pulled back)
						end
						st.status = vdk and ("Dungeon: ไปห้องถัดไป (ห้อง %s) · %.0f stud"):format(tostring(plr:GetAttribute("DungeonRoom")), flat(ws - hrp.Position).Magnitude)
							or "Tower: ไปรอตรงจุดเกิดมอน (wave ถัดไป)"
					else
						stopMove()
						st.status = vdk and ("Dungeon: รอ (ห้อง %s · %s)"):format(tostring(plr:GetAttribute("DungeonRoom")), tostring(plr:GetAttribute("DungeonState")))
							or "Tower: รอ wave ถัดไป"
					end
					return
				end
				if anchor and flat(anchor - hrp.Position).Magnitude > 12 then
					-- nothing to hit near the farm spot from here (e.g. just respawned in town): walk back
					if not aura(c, hrp) then endCombo() end
					moveTo(anchor)
					st.status = ("กลับจุดฟาร์ม · %.0f stud"):format(flat(anchor - hrp.Position).Magnitude)
				else
					stopMove()
					st.status = anchor and ("รอมอนเกิดรอบจุดฟาร์ม (รัศมี %d)"):format(e.anchorR) or ("ไม่มีมอนที่เลือกในระยะ %d"):format(e.radius)
					if anchor and os.clock() - lastFit > 5 then fitAnchor() end
				end
				return
			end
			local tp = mobPos(t)
			local dist = flat(tp - hrp.Position).Magnitude
			-- tower / dungeon: teleport next to the target (lock) instead of running up to it (st.towerHop)
			if st.tw and st.towerHop and st.towerHop(c, hrp, t, tp, dist) then return end
			-- a mob on a ledge 20 studs up but 9 across is NOT in reach: we stood under the cliff swinging at rock
			if dist < 30 then st.fightUntil = os.clock() + 2 end
			local dy = math.abs(tp.Y - hrp.Position.Y)
			if dy > (st.tw and 14 or 8) then dist = math.max(dist, math.max(e.standDist, e.orbitRadius) + 9 + dy) end
			-- low HP: never walk into a NEW fight. Burst mode doesn't retreat, so at 8 % we walked into the next Pyrolisk
			-- and at 5 % into TripleCobra (2 deaths in 3 min). Regen is ~1 %/s out of combat -> rest out of aggro range
			-- until resumeAt. A mob we're already hitting (hurt + in reach) gets finished.
			if e.retreat and not st.tw then
				local hp = math.floor(hpPct())
				-- aggressors that can reach us: each species' own max(AttackRange, AggroRadius) + 20 (Pyrolisk 66, TripleCobra /
				-- Skullcrab 280 -- we rested 82 studs from TripleCobra and it shot us dead) + the last spot none of them covers
				local away, n = Vector3.zero, 0
				do
					local safe = true
					st.threatR = st.threatR or {}
					local folder = AnimalLive:FindFirstChild("Aggressors")
					for _, m in ipairs(folder and folder:GetChildren() or {}) do
						if mobAlive(m) then
							local kind = tostring(m:GetAttribute("Animal"))
							local R = st.threatR[kind]
							if not R then
								R = 66
								pcall(function()
									local cfg = AnimalCfg.Get(kind)
									R = math.max(66, (tonumber(cfg.AttackRange) or 0) + 20, (tonumber(cfg.AggroRadius) or 0) + 20)
								end)
								st.threatR[kind] = R
							end
							local v = flat(hrp.Position - mobPos(m))
							if v.Magnitude < R then
								safe = false
								if v.Magnitude > 0.1 then away += v.Unit * ((R - v.Magnitude) / R); n += 1 end
							end
						end
					end
					-- (never inside the farm circle: a lull between Pyrolisks there is not a safe place to come back to)
					if safe and hum.FloorMaterial ~= Enum.Material.Air and not (anchor and flat(hrp.Position - anchor).Magnitude < e.anchorR + 60) then
						st.safeSpot = hrp.Position
					end
				end
				if hp >= e.resumeAt then
					st.resting = nil
				elseif st.resting and os.clock() - st.resting > 90 then
					st.resting, st.restOff = nil, os.clock() + 60   -- no regen for some reason: don't stand here forever
				elseif hp <= e.retreatAt and not st.resting and os.clock() > (st.restOff or 0) then
					st.resting = os.clock()
					log(("เลือดเหลือ %d%% → พักรอเลือด %d%% ก่อนตีตัวต่อไป"):format(hp, e.resumeAt))
				end
				if st.resting and not ((e.usePotion or e.useFood) and healAvailable()) then
					local hurt = mobHp(t) < (tonumber(t:GetAttribute("MaxHealth")) or math.huge) * 0.97
					-- one swing kills it and it's on us: a Pyrolisk chases at 1.6x our speed and shot us from 25 % to 0
					-- while we "rested" away from it (10:45) -> hit it instead of running
					local oneHit = mobHp(t) <= (e.bigHit or 0) * 0.9 and flat(tp - hrp.Position).Magnitude <= e.reach + 6
					if not ((hurt and flat(tp - hrp.Position).Magnitude <= e.reach + 4) or oneHit) then
						endCombo(); lookAt = nil
						-- don't let the progress watchdogs count the rest as "stuck" (they'd skip the boss for 2 min)
						st.tprog, st.travelProg, noProg.t = nil, nil, nil
						-- back to the last spot out of every aggressor's reach (stepping straight away pinned us on a wall at
						-- 1 % while a Pyrolisk kept hitting); nav walks the way we came. Already there and still chased ->
						-- step away from them
						-- The goal is FIXED for a few seconds: "30 studs away from here", recomputed every tick, moved with us
						-- and the bot stood still at 26 % -> 10 % under a Pyrolisk 15 studs off (death). No progress for
						-- 2 s (wall / cliff) -> turn the escape direction 70 degrees and try again
						local sp = st.safeSpot
						local rg = st.restGoal
						if rg and (hrp.Position - rg.from).Magnitude > 4 then rg.from, rg.at = hrp.Position, os.clock() end
						if n > 0 and (not rg or os.clock() > rg.untilT or flat(rg.p - hrp.Position).Magnitude < 6 or os.clock() - rg.at > 2) then
							local goal
							-- inside the farm circle the "away from the nearest" step only zig-zagged between Pyrolisks
							-- (4 always within 40 studs, death at 06:48): leave the spawn circle instead, anchorR + 120
							-- (Pyrolisk leash 110) out from the farm spot on our side of it
							-- Still chased once out there (a Pyrolisk followed us north to 1 %) -> keep going 60 further out,
							-- never back in: the old fallback "safe spot" lay inside the farm and walked us back into the pack
							local ap = anchor and flat(hrp.Position - anchor)
							if ap and ap.Magnitude < e.anchorR + 400 then
								local dir = ap.Magnitude > 1 and ap.Unit or (away.Magnitude > 0.1 and away.Unit or Vector3.new(1, 0, 0))
								if rg and rg.out and os.clock() - rg.at > 2 then
									rg.turn = (rg.turn or 0) + 1
									dir = CFrame.Angles(0, math.rad(50 * rg.turn * (rg.turn % 2 == 0 and 1 or -1)), 0):VectorToWorldSpace(dir)
								end
								goal = anchor + dir * math.max(ap.Magnitude + 60, e.anchorR + 120)
								goal = Vector3.new(goal.X, hrp.Position.Y, goal.Z)
							elseif sp and (sp - hrp.Position).Magnitude > 8 and (sp - hrp.Position).Magnitude < 600 and not (rg and rg.p == sp) then
								goal = sp
							elseif away.Magnitude > 0.1 then
								local dir = away.Unit
								if rg and os.clock() - rg.at > 2 then
									rg.turn = (rg.turn or 0) + 1
									dir = CFrame.Angles(0, math.rad(70 * rg.turn * (rg.turn % 2 == 0 and 1 or -1)), 0):VectorToWorldSpace(dir)
								end
								goal = hrp.Position + dir * 60
							end
							local out = ap and ap.Magnitude < e.anchorR + 400
							st.restGoal = goal and {p = goal, untilT = os.clock() + (out and 20 or 6), from = hrp.Position, at = os.clock(), turn = rg and rg.turn, out = out} or nil
							rg = st.restGoal
						end
						if inHealZone() then
							moveTo(healZone.c)
						elseif n > 0 and rg then
							moveTo(rg.p)
						else
							st.restGoal = nil
							stopMove()
						end
						st.status = ("พักรอเลือด %d%% → %d%% (ไม่เข้าตีตอนเลือดน้อย)"):format(hp, e.resumeAt)
						return
					end
				end
			end
			-- in reach but its HP doesn't move for 8 s -> we can't actually hit it: skip it for 45 s
			do
				local h = mobHp(t)
				-- close by (flat < 40) but no damage: 8 s when "in reach", 20 s while still trying to climb to it
				-- ...but only 5 s when it is hitting US meanwhile: on a ledge 12 studs above a Pyrolisk we tanked five
				-- 20k hits (91 % -> 43 %) in 10 s without one of ours landing
				if noProg.t ~= t or h < noProg.hp - 1 or flat(tp - hrp.Position).Magnitude > 40 then
					noProg.t, noProg.hp, noProg.at, noProg.me = t, h, os.clock(), hum.Health
				elseif os.clock() - noProg.at > (dist <= e.reach + 2 and 8 or 20)
					or (os.clock() - noProg.at > 5 and (noProg.me or 0) - hum.Health >= hum.MaxHealth * 0.12) then
					skipUntil[t] = os.clock() + (st.tw and 6 or 45)
					log(("ตี %s ไม่เข้า (อยู่บนที่สูง/หลังหิน) → ข้ามไปตัวอื่น 45 วิ"):format(tostring(t:GetAttribute("Animal"))))
					st.target, noProg.t = nil, nil
					endCombo()
					return
				end
			end
			do
				local now, h = os.clock(), mobHp(t)
				if dpsStat.t == t then
					if dist <= e.reach + 1 then
						dpsStat.time += math.min(now - dpsStat.at, 0.5)
						if h < dpsStat.h then
							dpsStat.dmg += dpsStat.h - h
							-- biggest single drop we've seen (saved): tells how few swings a mob needs
							if dpsStat.h - h > (e.bigHit or 0) then e.bigHit = dpsStat.h - h; sv() end
						end
					end
				else
					dpsStat.t = t
				end
				dpsStat.h, dpsStat.at = h, now
				st.dps = myDps()
			end

			-- burst: a mob we kill in a couple of swings is not worth backing off from. Retreating / side-stepping a Pyrolisk
			-- (ranged 46, every hit lethal) only handed it free shots while ours never landed
			local burst = mobHp(t) <= math.max((st.dps or 0) * 3, (e.bigHit or 0) * 2.5)
			-- a long-range attacker (Inferno Rex: 260 studs) can't be outrun: backing off only stops our own hits
			if not burst then
				pcall(function()
					local cfg = AnimalCfg.Get(tostring(t:GetAttribute("Animal")))
					if (tonumber(cfg.AttackRange) or 0) >= 60 then burst = true end
				end)
			end
			st.burst = burst
			-- low HP: back off and let AreaHeal / regen work
			if burst then
				retreating = false
			elseif e.retreat then
				-- retreat only when there's nothing worth eating: ranged mobs (Cobra spit) hit us while we wait anyway
				if hpPct() <= e.retreatAt and not ((e.usePotion or e.useFood) and healAvailable()) then retreating = true end
				if retreating and (e.usePotion or e.useFood) and healAvailable() and hpPct() > e.retreatAt then retreating = false end
				if retreating and hpPct() >= e.resumeAt then retreating = false end
			else
				retreating = false
			end
			useSkills(tp)
			if retreating then
				endCombo(); lookAt = nil
				local away = flat(hrp.Position - tp)
				away = away.Magnitude > 0.1 and away.Unit or Vector3.new(1, 0, 0)
				if inHealZone() then
					moveTo(healZone.c)
				else
					moveTo(tp + away * 45)
				end
				st.status = ("ถอยเลือดต่ำ %d%% → รอ %d%%"):format(hpPct(), e.resumeAt)
				return
			end

			-- Inferno Dragon: standing in its current attack's area -> teleport to another side / out of it; while the
			-- attack is still coming, don't walk back in (hold, the lock teleports back once it has landed)
			if st.tw and st.zoneEscape then
				local zp, zn = st.zoneEscape(hrp)
				if zp then
					endCombo()
					local how = e.tpDodge and st.instDodge and st.instDodge(hrp, t, tp, zp)
					if not how then moveTo(zp, true) end
					st.status = ("หลบท่าบอส %s · %s"):format(tostring(zn), how == "side" and "วาร์ปไปอีกมุม" or how == "switch" and "วาร์ปไปตัวอื่น"
						or how and "วาร์ปออกนอกวง" or "วิ่งออก")
					return
				elseif st.zoneActive and st.zoneActive() and dist > e.reach then
					local dir = flat(hrp.Position - tp)
					dir = dir.Magnitude > 0.1 and dir.Unit or Vector3.new(1, 0, 0)
					if st.dangerAt(tp + dir * 4) then
						stopMove()
						if not aura(c, hrp) then endCombo() end
						st.status = "รอท่าบอสลงก่อนค่อยเข้าไปตี"
						return
					end
				end
			end
			if st.tw and (tonumber(plr:GetAttribute("VDGreed")) or 0) >= 2 and os.clock() - (st.packOutAt or 0) > 2.5 then
				local near = {}
				for _, m in ipairs(AnimalLive.Aggressors:GetChildren()) do
					if wanted(m) then
						local mp = mobPos(m)
						if flat(mp - hrp.Position).Magnitude < 9 then near[#near + 1] = mp end
					end
				end
				if #near >= 3 then
					local all = {}
					for _, m in ipairs(AnimalLive.Aggressors:GetChildren()) do if wanted(m) then all[#all + 1] = mobPos(m) end end
					local best, bs
					for i = 0, 11 do
						local a = i * math.pi / 6
						local p = hrp.Position + Vector3.new(math.cos(a), 0, math.sin(a)) * 24
						local sc = 0
						for _, mp in ipairs(all) do sc += 1 / math.max(flat(mp - p).Magnitude, 3) end
						if not st.dangerAt(p) and (not bs or sc < bs) then best, bs = p, sc end
					end
					if best and st.hopTo and st.hopTo(best, nil, true) then
						st.packOutAt = os.clock()
						st.target = nil
						endCombo()
						st.status = ("โดนรุม %d ตัว → วาร์ปออกข้างที่มอนน้อย"):format(#near)
						return
					end
				end
			end
			if st.tw and hpPct() < 25 then
				local sum, n = Vector3.zero, 0
				for _, m in ipairs(AnimalLive.Aggressors:GetChildren()) do
					if wanted(m) then
						local mp = mobPos(m)
						if flat(mp - hrp.Position).Magnitude < 35 then sum += mp; n += 1 end
					end
				end
				if n > 0 then
					local away = flat(hrp.Position - sum / n)
					away = away.Magnitude > 0.5 and away.Unit or -flat(hrp.CFrame.LookVector).Unit
					local goal = hrp.Position + away * 36
					endCombo()
					if not (st.hopTo and st.hopTo(goal, nil, true)) then moveTo(goal, true) end
					st.status = ("เลือดวิกฤต %d%% → ออกจากฝูงก่อน"):format(hpPct())
					return
				end
			end
			if st.tw and e.smart and st.skillEscape then
				local sp = st.skillEscape(hrp)
				if sp then
					endCombo()
					local how = e.tpDodge and st.instDodge and st.instDodge(hrp, t, tp, sp)
					if not how then moveTo(sp, true) end
					st.evades = (st.evades or 0) + 1
					st.status = ("หลบสกิลมอน · %s"):format(how == "switch" and "วาร์ปไปล็อกตัวอื่น" or how == "side" and "วาร์ปไปอีกมุม"
						or how and "วาร์ปออก" or "วิ่งออก")
					return
				end
			end
			-- smart evade (heavy hitter winding up) > telegraph dodge > drops > fight
			local ev, evName, evDmg
			if not burst then ev, evName, evDmg = smartEvade(hrp, hum) end
			if ev then
				st.evades = (st.evades or 0) + 1
				st.evadeUntil = os.clock() + 0.3
				endCombo()
				local how = st.tw and e.tpDodge and st.instDodge and st.instDodge(hrp, t, tp, ev)
				if not how then moveTo(ev, true) end
				st.status = ("%s %s (ตีแรง ~%d)"):format(how == "switch" and "วาร์ปหลบไปล็อกตัวอื่น ·" or how == "side" and "วาร์ปหลบไปอีกมุม ·"
					or how and "วาร์ปหลบ" or "ถอยหลบ", tostring(evName), evDmg or 0)
				return
			end
			local dp = e.dodge and not burst and dodgePoint(hrp, hum)
			if not dp and not st.tw and lootStep(hrp) then
				lookAt = nil
				if not aura(c, hrp) then endCombo() end
				return
			end
			if dp then
				st.dodges += 1
				if not (st.tw and e.tpDodge and st.instDodge and st.instDodge(hrp, t, tp, dp)) then moveTo(dp, true) end
				lookAt = tp
				st.status = "หลบท่า"
			elseif dist > math.max(e.standDist, e.orbitRadius) + 8 then
				-- an aggressor standing on us while we walk elsewhere: it blocks the way (we pushed into a Chupacabra
				-- for 12 s, 45 unstick tries, walking to a Specter 265 studs off) and hits our back -> fight it first
				local blk, bd
				-- only when it really holds us up: on foot and no progress for 1.5 s. Riding / flying past a Gorilla
				-- next to the path is not "blocked" (we dropped off the dragon twice to hit one)
				local tpg = st.travelProg
				if not tpg or (hrp.Position - tpg.p).Magnitude > 4 then tpg = {p = hrp.Position, t = os.clock()}; st.travelProg = tpg end
				local heldUp = os.clock() - tpg.t > 1.5 and c:GetAttribute("Mounted") ~= true
				local folder = heldUp and AnimalLive:FindFirstChild("Aggressors")
				for _, m in ipairs(folder and folder:GetChildren() or {}) do
					if m ~= t and mobAlive(m) then
						local mp = mobPos(m)
						-- distance to its body, not its centre: a Med/Large mob is 6-10 studs wide
						local ok, sz = pcall(function() return m:GetExtentsSize() end)
						local rad = ok and math.min(math.max(sz.X, sz.Z) / 2, 12) or 2
						local d = flat(mp - hrp.Position).Magnitude - rad
						local lethal = (tonumber(m:GetAttribute("Damage")) or 0) >= hum.MaxHealth * 0.9
						if d <= e.reach + 2 and math.abs(mp.Y - hrp.Position.Y) < 10 and not lethal and (not bd or d < bd) then blk, bd = m, d end
					end
				end
				if blk then
					st.blocker = blk
					st.target = blk
					lockStart = os.clock()
					log(("%s ขวางทาง/ประชิดตัว → ตีก่อนแล้วค่อยไปต่อ"):format(tostring(blk:GetAttribute("Animal"))))
					return
				end
				lookAt = nil
				-- no real progress toward this target for 25 s (wedged in a rock crevice next to TripleCobra's
				-- plateau for minutes): skip it for 2 min, walk our footsteps back out
				local tpr = st.tprog
				if not tpr or tpr.t ~= t or dist < tpr.best - 10 or (tpr.p and (hrp.Position - tpr.p).Magnitude > 40) then
					st.tprog = {t = t, best = math.min(dist, tpr and tpr.t == t and tpr.best or math.huge), at = os.clock(), p = hrp.Position}
				elseif os.clock() - tpr.at > 25 and st.tw then
					st.tprog = nil
					path.wps = nil
					if e.towerTp and st.hopTo then pcall(st.hopTo, tp) end
					log(("ไปหา %s ไม่คืบหน้า 25 วิ (ในดันเจี้ยน/หอคอย) → หาทางใหม่ + วาร์ปสั้นเข้าหา ไม่ข้าม"):format(tostring(t:GetAttribute("Animal"))))
				elseif os.clock() - tpr.at > 25 then
					st.tprog = nil
					skipUntil[t] = os.clock() + 120
					local kind = tostring(t:GetAttribute("Animal"))
					if t:GetAttribute("Tier") == "Boss" then
						st.bossLock = nil
						if st.tripFail then st.tripFail(kind, 120) end
					end
					backtrack.i = #trail
					backtrack.stop = math.max(1, #trail - 25)
					backtrack.untilT = os.clock() + 15
					path.wps = nil
					log(("ไปหา %s ไม่คืบหน้า 25 วิ → ข้าม 2 นาที แล้วถอยออกตามรอยเท้า"):format(kind))
					st.target = nil
					return
				end
				if not aura(c, hrp) then endCombo() end
				moveTo(e.moveMode == "Walk" and tp or Vector3.new(tp.X, hrp.Position.Y, tp.Z))
				st.status = ("เดินทางไปหา %s · %.0f stud (%s)"):format(tostring(t:GetAttribute("Animal")), dist, e.moveMode)
				return
			else
				lookAt = tp
				local pattern = e.pattern
				-- small mobs (Frog / Tiny / Small): circling turned our back to them and they hopped under our feet;
				-- the swing's hitbox is in front of us -> stand ~4.5 studs off, face it, no orbit
				local tier = t:GetAttribute("Tier")
				local fd = flat(hrp.Position - tp).Magnitude
				if st.tw then
					if fd > e.reach - 1 then moveTo(Vector3.new(tp.X, hrp.Position.Y, tp.Z), true) else stopMove() end
				elseif tier == "Tiny" or tier == "Small" then
					if fd < 3.5 then
						local away = flat(hrp.Position - tp)
						away = away.Magnitude > 0.1 and away.Unit or -hrp.CFrame.LookVector
						moveTo(tp + away * 4.5, true)
					elseif fd > e.reach - 1 then
						moveTo(Vector3.new(tp.X, hrp.Position.Y, tp.Z), true)
					else
						stopMove()
					end
				elseif pattern == "วนรอบตัว (Orbit)" then
					local cur = math.atan2(hrp.Position.Z - tp.Z, hrp.Position.X - tp.X)
					orbitAng = cur + e.orbitSpeed * 0.6
					-- area slams (Haunted Tree: 12-stud circle around it, lands 0.62 s after the wind-up, we swing at
					-- WalkSpeed 10): from 7 studs we only got to ~13 before it landed and took every slam. Fight at the
					-- edge of our reach instead -> a few steps clear it.
					local r = e.orbitRadius
					local area = areaRadius(t:GetAttribute("Animal") or "?")
					if area > r then r = math.max(r, math.min(e.reach - 1.5, area - 2)) end
					local goal = tp + Vector3.new(math.cos(orbitAng), 0, math.sin(orbitAng)) * r
					moveTo(Vector3.new(goal.X, hrp.Position.Y, goal.Z))
				elseif pattern == "ตีแล้วถอย (Hit & Run)" then
					local phase = (os.clock() - lockStart) % 3
					local away = flat(hrp.Position - tp)
					away = away.Magnitude > 0.1 and away.Unit or Vector3.new(1, 0, 0)
					local r = phase < 2 and e.standDist or e.standDist + 10
					moveTo(tp + away * r)
				else -- ยืนหลังมอน (Behind)
					local look = st.mobCF(t).LookVector
					local goal = tp - flat(look).Unit * e.standDist
					if flat(goal - hrp.Position).Magnitude > 1.5 then moveTo(Vector3.new(goal.X, hrp.Position.Y, goal.Z)) end
				end
				st.status = ("ตี %s/%s · HP %s/%s · ระยะ %.0f"):format(tostring(t:GetAttribute("Animal")), tostring(t:GetAttribute("Tier")),
					tostring(t:GetAttribute("Health")), tostring(t:GetAttribute("MaxHealth")), dist)
			end

			-- attack when in reach (the hitbox is the server's; reach ~ stand distance + a few studs)
			if os.clock() < busyUntil then
				-- eating / drinking: hands are busy
			elseif e.attack and dist <= e.reach and ensureWeapon() then
				-- Tool:Activate() runs the game's own swing: animation, combo 1-2-3 and its timing
				face(hrp, tp)
				swingNow(c)
			elseif aura(c, hrp) then
				-- something else is in reach while we close in on the target
			elseif swinging and os.clock() >= swingAt then
				endCombo()
			end
		end)
		if not ok then st.status = "error: " .. tostring(err) end
		task.wait(dt)
	end
	endCombo()
	mover.goal = nil
	pcall(function() local _, _, hum = char(); if hum then hum.AutoRotate = true end end)
end)

-- ------------------------------------------------------------------ heal items (potions / food)
-- Consumables are used like the hotbar does: EquipRequest(serial) puts the item in hand, Tool:Activate() eats /
-- drinks it, EquipRequest(weaponSerial) puts the weapon back (verified: Apple 76 -> 75, sword back in hand).
local InvRemotes = RS.Inventory_Engine.Remotes
local HEAL_ORDER = {"HealthPotion2", "HealthPotion", "GoldenApple", "Cake", "JungleCookies", "BananaBread", "Banana",
	"Coconut", "Milk", "Bandage", "Apple"}
local FOODS = {GoldenApple = true, Cake = true, JungleCookies = true, BananaBread = true, Banana = true, Coconut = true,
	Milk = true, Apple = true, Bandage = true}
local lastHeal = 0
local regenUntil = 0
-- how much an item really heals (Consumable_Engine.ConsumableDefs): HealthPotion = 50 HP flat, Apple = 30 HP,
-- GoldenApple = 50 % of max HP + 5 %/s regeneration for 60 s. With ~6k max HP the flat ones are worthless: the old
-- fixed order drank 50-HP potions over and over while a Cobra spat on us.
local ConsDefs
pcall(function() ConsDefs = require(RS.Consumable_Engine.ConsumableDefs) end)
local function healValue(id, maxHp)
	local def = ConsDefs and ConsDefs[id]
	if type(def) ~= "table" then return 0, 0 end
	local v, regen = 0, 0
	for _, fx in ipairs(def) do
		if fx.type == "heal" then
			v += tonumber(fx.amount) or 0
		elseif fx.type == "healPercent" then
			v += (tonumber(fx.percent) or 0) * maxHp
		elseif fx.type == "applyEffect" and fx.effect == "Regeneration" and type(fx.params) == "table" then
			local per = (tonumber(fx.params.pctPerTick) or 0) * maxHp / (tonumber(fx.params.tickInterval) or 1)
			v += per * math.min(tonumber(fx.duration) or 0, 15)   -- count the first 15 s of regen
			regen = tonumber(fx.duration) or 0
		end
	end
	return v, regen
end
-- best item we have that heals at least 10 % of max HP
local function healItem(d)
	local _, _, hum = char()
	local maxHp = hum and hum.MaxHealth or 100
	local cons = (d.Inventory or {}).Consumables or {}
	local best, bestId, bestV, bestRegen
	for serial, it in pairs(cons) do
		local id = it.Id
		if (tonumber(it.Count) or 0) > 0 and ((FOODS[id] and e.useFood) or (not FOODS[id] and e.usePotion)) then
			local v, regen = healValue(id, maxHp)
			if v >= maxHp * 0.1 and (not bestV or v > bestV) then best, bestId, bestV, bestRegen = serial, id, v, regen end
		end
	end
	return best, bestId, bestRegen
end
healAvailable = function()
	local d = invData()
	return d ~= nil and healItem(d) ~= nil
end
local function useHeal()
	local d = invData()
	local c, _, hum = char()
	if not (d and c) then return end
	local serial, id, regen = healItem(d)
	if not serial then return end
	busyUntil = os.clock() + 2.5
	lastHeal = os.clock()
	local before = (d.Inventory.Consumables[serial] or {}).Count
	local hp0 = hum and hum.Health or 0
	-- remember the weapon BEFORE the food goes in hand (Equipped changes once it's held)
	local held0 = c:FindFirstChildOfClass("Tool")
	local w = (isWeaponTool(held0) and held0:GetAttribute("InventorySerial")) or st.weaponSerial or (d.Equipped and d.Equipped.Weapon)
	pcall(function() InvRemotes.EquipRequest:FireServer(serial) end)
	for _ = 1, 10 do
		task.wait(0.1)
		local held = c:FindFirstChildOfClass("Tool")
		if held and not isWeaponTool(held) then pcall(function() held:Activate() end) break end
	end
	-- weapon back the moment it's eaten (count dropped / HP jumped), not after a fixed 2 s
	local t0 = os.clock()
	while os.clock() - t0 < 1.6 do
		task.wait(0.1)
		local it = (invData() or d).Inventory.Consumables[serial]
		if not it or it.Count ~= before or (hum and hum.Health > hp0 + 20) then break end
	end
	-- weapon back, and make sure it really is in hand (retry, then the backpack route in ensureWeapon)
	for _ = 1, 3 do
		if w then pcall(function() InvRemotes.EquipRequest:FireServer(w) end) end
		local t1 = os.clock()
		while os.clock() - t1 < 0.8 and not isWeaponTool(c:FindFirstChildOfClass("Tool")) do task.wait(0.1) end
		if isWeaponTool(c:FindFirstChildOfClass("Tool")) then break end
	end
	-- the whole regeneration (GoldenApple: 60 s): eating again after 30 s threw half of it away
	if (regen or 0) > 0 then regenUntil = os.clock() + regen end
	busyUntil = 0
	if not isWeaponTool(c:FindFirstChildOfClass("Tool")) then pcall(ensureWeapon) end
	st.heals = (st.heals or 0) + 1
	log(("กิน %s (เลือด %d%%)"):format(id, hpPct()))
end
task.spawn(function()
	while alive() do
		task.wait(0.25)
		-- while a regeneration item works, eat again only in an emergency
		-- in a tower / dungeon: the Dungeon tab's slider as set ("too many golden apples" (user): a hidden 70 % at Greed 2+
		-- overrode the 60 % they picked, ~70 apples an hour)
		local at = st.tw and (tonumber(e.instHealAt) or 60) or e.healItemAt
		if (e.farm or st.bossActive or st.defend or st.tw) and (e.usePotion or e.useFood) and hpPct() > 0 and hpPct() <= at
			and os.clock() - lastHeal > e.healItemGap and (os.clock() > regenUntil or hpPct() <= (st.tw and 35 or 25)) then
			pcall(useHeal)
		end
	end
end)

-- wedged in a get-up / fall state: an Iron Kraal run sat 20+ min on a broken pillar (Crossing.PillarBroken) in
-- GettingUp with zero velocity while the walker kept pushing MoveDirection; one jump freed it. No watchdog runs inside
-- dungeons, so nothing else would have.
task.spawn(function()
	local since
	while alive() do
		task.wait(1)
		pcall(function()
			local _, hrp, hum = char()
			if not (hrp and hum) or hum.Health <= 0 or manual() then since = nil return end
			local s = hum:GetState()
			local wedged = s == Enum.HumanoidStateType.GettingUp or s == Enum.HumanoidStateType.FallingDown
				or s == Enum.HumanoidStateType.Ragdoll
			if wedged and hrp.AssemblyLinearVelocity.Magnitude < 1 then
				since = since or os.clock()
				if os.clock() - since > 4 then
					since = nil
					hum:ChangeState(Enum.HumanoidStateType.Jumping)
					hum.Jump = true
					if os.clock() - (st.wedgeLogAt or 0) > 30 then
						st.wedgeLogAt = os.clock()
						log(("ตัวละครค้างท่า %s ไม่ขยับ → กระโดดให้หลุด"):format(s.Name))
					end
				end
			else
				since = nil
			end
		end)
	end
end)

-- death log: what we were fighting, who was around, who landed the last hit
local function bindDeath(c)
	st.spawnAt = os.clock()
	local hum = c:WaitForChild("Humanoid", 10)
	if not hum then return end
	hum.Died:Connect(function()
		if not alive() then return end
		local hrp = c:FindFirstChild("HumanoidRootPart")
		local around = {}
		for m, rec in pairs(mobState) do
			if m.Parent and hrp then
				local ok, pos = pcall(function() return mobPos(m) end)
				if ok and (pos - hrp.Position).Magnitude < 25 then
					around[#around + 1] = ("%s(%s)"):format(tostring(m:GetAttribute("Animal")), tostring(rec.state))
				end
			end
		end
		local lastBy = recent[#recent] and recent[#recent].name or "?"
		st.deaths = (st.deaths or 0) + 1
		local line = ("ตาย: เป้า %s · รอบตัว %s · โดนล่าสุดจาก %s"):format(st.target and tostring(st.target:GetAttribute("Animal")) or "-",
			#around > 0 and table.concat(around, ",") or "-", lastBy)
		log(line)
		e.deathLog = e.deathLog or {}
		table.insert(e.deathLog, 1, os.date("%m-%d %H:%M ") .. line)
		while #e.deathLog > 20 do table.remove(e.deathLog) end
		sv()
	end)
end
if plr.Character then task.spawn(bindDeath, plr.Character) end
plr.CharacterAdded:Connect(bindDeath)

-- ------------------------------------------------------------------ watchdog (unattended / overnight)
-- 1) heading back to the farm spot but the distance hasn't shrunk 15 studs in wdTravel s -> reset the character
--    (respawn in town, from where Pathfinding / the recorded route reaches the spot)
-- 2) a target exists but nothing died for wdKill s -> reset
-- 3) kicked / disconnected -> rejoin this place; the loader is queued to run again after the teleport
local LOADER_URL = "https://raw.githubusercontent.com/ThomasSpecial/roblox/main/loader.lua"
local wd = {best = nil, at = os.clock(), kills = 0, killAt = os.clock(), grace = 0, tries = 0}
local function resetChar(why)
	local _, _, hum = char()
	if not hum then return end
	st.resets = (st.resets or 0) + 1
	log("Watchdog รีเซ็ตตัวละคร: " .. why)
	wd.grace = os.clock() + 25
	wd.best, wd.at, wd.killAt = nil, os.clock(), os.clock()
	routeI = nil
	path.wps = nil
	pcall(function() hum.Health = 0 end)
end
task.spawn(function()
	while alive() do
		task.wait(5)
		pcall(function()
			local now = os.clock()
			if st.kills ~= wd.kills then wd.kills, wd.killAt = st.kills, now end
			-- resting at low HP, dead, or just respawned is not "stuck": those minutes counted as "no kill for 240 s" and
			-- the watchdog reset a character 20 s after it respawned (instant death at full HP, 10:46)
			local _, _, wdHum = char()
			if st.resting or not wdHum or wdHum.Health <= 0 or now - (st.spawnAt or 0) < 30 then
				wd.best, wd.at, wd.killAt = nil, now, now
				return
			end
			if not (e.farm and e.watchdog) or now < wd.grace or trip.active or st.bossActive or manual() or st.towerSrv or st.towerTrip then
				wd.best, wd.at = nil, now
				if not e.farm then wd.killAt = now end
				return
			end
			local _, hrp = char()
			if not hrp then wd.at, wd.killAt = now, now return end
			local a = anchorPos()
			if a then
				local d = flat(hrp.Position - a).Magnitude
				if d > e.anchorR + 40 then
					if not wd.best or d < wd.best - 15 then wd.best, wd.at, wd.tries = d, now, 0 end
					if now - wd.at > e.wdTravel then
						wd.tries = (wd.tries or 0) + 1
						if wd.tries <= 2 or not e.wdReset then
							-- walk back the way we came (~100 studs of our own footsteps), then Pathfinding again
							backtrack.i = #trail
							backtrack.stop = math.max(1, #trail - 25)
							backtrack.untilT = now + 20
							path.wps, routeI = nil, nil
							st.backtracks = (st.backtracks or 0) + 1
							log(("Watchdog: ติด → เดินย้อนรอยเท้า (ครั้งที่ %d)"):format(wd.tries))
							wd.at = now
						else
							resetChar(("เดินย้อนแล้วยังติด (ห่าง %.0f)"):format(d))
						end
						return
					end
				else
					wd.best, wd.at, wd.tries = nil, now, 0
				end
			end
			if st.target and now - wd.killAt > e.wdKill and e.wdReset then resetChar(("ไม่ได้ฆ่ามอนเลย %d วิ"):format(e.wdKill)) return end
			-- trapped: near the spot, nothing killed for 30 s, and the navmap's walkable area around us doesn't
			-- reach the spot while we stand well below it (fell into a pit) -> twice in a row = reset now
			if a and navMap and e.wdReset and now - wd.killAt > 30 and flat(hrp.Position - a).Magnitude < e.anchorR + 40
				and hrp.Position.Y < a.Y - 8 then
				local ok, pts = pcall(Nav.plan, navMap, hrp.Position, a, true, function() task.wait() end)
				local endP = ok and pts and pts[#pts].pos
				if endP and flat(endP - a).Magnitude > 30 and endP.Y < a.Y - 8 then
					wd.trapped = (wd.trapped or 0) + 1
					if wd.trapped >= 2 then
						wd.trapped = 0
						resetChar("ตกหลุม เดินกลับขึ้นจุดฟาร์มไม่ได้")
						return
					end
				else
					wd.trapped = 0
				end
			end
			st.wd = ("ฆ่าล่าสุด %d วิก่อน%s"):format(now - wd.killAt, wd.best and (" · ระยะกลับ %.0f (คืบล่าสุด %d วิก่อน)"):format(wd.best, now - wd.at) or "")
		end)
	end
end)
pcall(function()
	game:GetService("GuiService").ErrorMessageChanged:Connect(function(msg)
		if not (alive() and e.autoRejoin) or msg == "" then return end
		local low = tostring(msg):lower()
		if low:find("same account") or low:find("different device") or low:find("another device") then
			log("หลุดเพราะบัญชีนี้เข้าเกมจากที่อื่น → ไม่เข้าใหม่ (กันเตะกันไปมา)")
			return
		end
		log("หลุดจากเกม: " .. tostring(msg) .. " → เข้าใหม่")
		local qot = queue_on_teleport or queueonteleport or (syn and syn.queue_on_teleport)
		if qot then pcall(qot, ('loadstring(game:HttpGet("%s"))()'):format(LOADER_URL)) end
		task.wait(5)
		for _ = 1, 20 do
			pcall(function() game:GetService("TeleportService"):Teleport(game.PlaceId, plr) end)
			task.wait(15)
		end
	end)
end)

-- reward screen ("NEW LOOT!" / "Click Anywhere To Continue"): while it is up the game sets UIWorldClear, and the
-- weapon client's canAttack() refuses every swing -> an AFK farm stood next to mobs for minutes until the watchdog
-- reset it (217 resets in one night). Close it like a player would: click the footer (not a card, which would flip it).
do
	local RewardScreenMod
	pcall(function() RewardScreenMod = require(RS.Reward_Engine.Modules.RewardScreen) end)
	local VIM = game:GetService("VirtualInputManager")
	local shownAt
	task.spawn(function()
		while alive() do
			task.wait(0.5)
			pcall(function()
				local gui = plr.PlayerGui:FindFirstChild("RewardScreen")
				local up = gui and gui.Enabled and (not RewardScreenMod or RewardScreenMod.IsActive())
				if not up then shownAt = nil return end
				shownAt = shownAt or os.clock()
				-- the screen ignores clicks until its reveal has played (~1-2 s)
				-- Auto Gather too: a "+125 XP Rare" card stayed up 2+ min on the volcano ledge, every pickaxe swing was
				-- refused (Uranium 1800 -> 1800, "re-equip" did nothing)
				-- Auto Dungeon / Auto Boss too (farm + gather off): the 00:00 Daily claim's card stayed up through a boss trip,
				-- Skullcrab took 80 s instead of ~25 and a Gorilla at the gate was "unhittable" for 2 min
				if not (e.farm or st.tw or st.towerSrv or e.gather or e.dungeonAuto or e.towerAuto or e.bossHunt
					or st.bossActive or st.defend) or os.clock() - shownAt < 2 then return end
				-- the tap the fishing bot uses (verified), then a click on the footer
				local hit = gui:FindFirstChild("Hit")
				if hit and getconnections then
					local tap = {UserInputType = Enum.UserInputType.Touch, Position = Vector3.new(8, 8, 0), KeyCode = Enum.KeyCode.Unknown}
					for _, cn in ipairs(getconnections(hit.InputBegan)) do
						if cn.Function then pcall(cn.Function, tap) end
					end
					task.wait(0.3)
					if not (gui.Enabled and (not RewardScreenMod or RewardScreenMod.IsActive())) then
						st.popups = (st.popups or 0) + 1
						shownAt = nil
						return
					end
				end
				local foot = gui:FindFirstChild("Main") and gui.Main:FindFirstChild("Footer")
				local cam = workspace.CurrentCamera
				local p = foot and (foot.AbsolutePosition + foot.AbsoluteSize / 2)
					or Vector2.new(cam.ViewportSize.X / 2, cam.ViewportSize.Y * 0.95)
				local inset = game:GetService("GuiService"):GetGuiInset()
				VIM:SendMouseButtonEvent(p.X + inset.X, p.Y + inset.Y, 0, true, game, 0)
				task.wait(0.05)
				VIM:SendMouseButtonEvent(p.X + inset.X, p.Y + inset.Y, 0, false, game, 0)
				st.popups = (st.popups or 0) + 1
				shownAt = os.clock() - 1   -- retry in ~1 s if it is still up
			end)
		end
	end)
end

-- anti-AFK
local idleConn = plr.Idled:Connect(function()
	if not e.antiAfk then return end
	pcall(function()
		local VU = game:GetService("VirtualUser")
		VU:CaptureController()
		VU:ClickButton2(Vector2.new())
	end)
end)

-- ---------------------------------------------------------------------- UI
local okL, Lib = pcall(function()
	return loadstring(game:HttpGet("https://github.com/biggaboy212/Maclib/releases/latest/download/maclib.txt"))()
end)
if not okL or not Lib then warn("[PolyLoot] MacLib failed: " .. tostring(Lib)) return end
if not alive() then return end
local Win = Lib:Window({Title = "Poly Loot", Subtitle = "Auto Farm", DragStyle = 1, ShowUserInfo = true, AcrylicBlur = false})
getgenv().__PLOOTW = Win
local TG = Win:TabGroup()
local TARGET_OPTS = {SMART_TARGET, "ใกล้สุด", "เลือดน้อยสุด", "เลือดมากสุด", "ล็อกตัวเดิมจนตาย"}
local MOVE_OPTS = {"Walk", "Tween", "Teleport"}
local PATTERN_OPTS = {"วนรอบตัว (Orbit)", "ยืนหลังมอน (Behind)", "ตีแล้วถอย (Hit & Run)"}
local SKILL_OPTS = {"ใช้ทันทีที่คูลดาวน์หมด", "สกิลฮีลใช้ตอนเลือดต่ำ"}
local function idx(opts, v) return table.find(opts, v) or 1 end
local FarmTab = TG:Tab({Name = "Farm", Image = "rbxassetid://10723346959"})

local L = FarmTab:Section({Side = "Left"})
L:Header({Text = "Auto Farm"})
L:Toggle({Name = "Auto Farm (ล็อกมอน · เดินไปตี)", Default = e.farm, Callback = function(v)
	e.farm = v
	if v then fitAnchor() end
	sv()
end}, "PLFarm")
L:Toggle({Name = "Auto Attack", Default = e.attack, Callback = function(v) e.attack = v; sv() end}, "PLAttack")
L:Toggle({Name = "Kill Aura (ฟันทุกตัวที่อยู่ในระยะ แม้ตอนเดิน/เก็บของ)", Default = e.aura, Callback = function(v) e.aura = v; sv() end}, "PLAura")
L:Dropdown({Name = "วิธีโจมตี", Multi = false, Required = true, Options = {ATTACK_GAME, ATTACK_REMOTE},
	Default = e.attackMode == ATTACK_REMOTE and 2 or 1, Callback = function(v) e.attackMode = v; sv() end}, "PLAtkMode")
L:Slider({Name = "ระยะเริ่มฟัน (stud)", Default = e.reach, Minimum = 4, Maximum = 20, DisplayMethod = "Round", Precision = 0,
	Callback = function(v) e.reach = v; sv() end}, "PLReach")
L:Slider({Name = "ความถี่การฟัน (วินาที/ครั้ง)", Default = e.swing, Minimum = 0.2, Maximum = 1.2, DisplayMethod = "Round", Precision = 2,
	Callback = function(v) e.swing = v; sv() end}, "PLSwing")
L:Label({Text = "ความถี่ใช้กับโหมดยิง remote · ท่าฟันของเกมใช้จังหวะของเกมเอง"})
L:Header({Text = "เก็บของ"})
L:Toggle({Name = "Instant Loot (เก็บของที่ดรอป · ไม่ต้องกดค้าง)", Default = e.loot, Callback = function(v) e.loot = v; sv() end}, "PLLoot")
L:Toggle({Name = "└ เก็บแม้ปิด Auto Farm", Default = e.lootAlways, Callback = function(v) e.lootAlways = v; sv() end}, "PLLootAlways")
L:Slider({Name = "└ ระยะเก็บของ (stud)", Default = e.lootRadius, Minimum = 10, Maximum = 300, DisplayMethod = "Round", Precision = 0,
	Callback = function(v) e.lootRadius = v; sv() end}, "PLLootR")

L:Header({Text = "เลือกมอน"})
local mobDrop = L:Dropdown({Name = "มอนที่จะฟาร์ม (ไม่เลือก = ทุกตัว)", Multi = true, Required = false, Options = mobKinds(),
	Default = (function() local d = {} for k in pairs(e.mobs) do d[#d + 1] = k end return d end)(),
	Callback = function(v)
		local m = {}
		if type(v) == "table" then
			for k, on in pairs(v) do
				if type(k) == "string" and on == true then m[k] = true elseif type(on) == "string" then m[on] = true end
			end
		end
		e.mobs = m; sv()
		if e.farm then fitAnchor() end
	end}, "PLMobs")
L:Button({Name = "รีเฟรชรายชื่อมอน", Callback = function()
	pcall(function() mobDrop:ClearOptions(); mobDrop:InsertOptions(mobKinds()) end)
end})
L:Toggle({Name = "เฉพาะบอส (Tier = Boss)", Default = e.bossOnly, Callback = function(v) e.bossOnly = v; sv() end}, "PLBoss")
L:Toggle({Name = "รวมสัตว์ไม่โจมตี (Passives)", Default = e.passives, Callback = function(v) e.passives = v; sv() end}, "PLPassive")
L:Slider({Name = "ระยะค้นหา (stud)", Default = e.radius, Minimum = 50, Maximum = 2000, DisplayMethod = "Round", Precision = 0,
	Callback = function(v) e.radius = v; sv() end}, "PLRadius")
L:Header({Text = "จุดฟาร์ม (ตายแล้วกลับมาที่เดิม)"})
L:Toggle({Name = "ฟาร์มเฉพาะรอบจุดฟาร์ม", Default = e.useAnchor, Callback = function(v) e.useAnchor = v; sv() end}, "PLAnchorOn")
L:Slider({Name = "└ รัศมีรอบจุดฟาร์ม (stud)", Default = e.anchorR, Minimum = 30, Maximum = 600, DisplayMethod = "Round", Precision = 0,
	Callback = function(v) e.anchorR = v; sv() end}, "PLAnchorR")
L:Button({Name = "ตั้งจุดฟาร์ม = ตรงที่ยืนอยู่", Callback = function()
	local _, hrp = char()
	if hrp then setAnchor(hrp.Position); log("ตั้งจุดฟาร์มตรงนี้") end
end})
L:Button({Name = "ลบเส้นทางที่บันทึกไว้ (ให้บันทึกใหม่)", Callback = function()
	route, routeI = nil, nil
	pcall(function() if delfile and isfile(ROUTE_FILE) then delfile(ROUTE_FILE) end end)
	log("ลบเส้นทางแล้ว")
end})
L:Button({Name = "ล้างจุดฟาร์ม (กลับไปใช้ระยะค้นหารอบตัว)", Callback = function() setAnchor(nil); log("ล้างจุดฟาร์มแล้ว") end})
L:Dropdown({Name = "การล็อกเป้า", Multi = false, Required = true, Options = TARGET_OPTS,
	Default = idx(TARGET_OPTS, e.targetMode), Callback = function(v) e.targetMode = v; sv() end}, "PLTarget")

local Rt = FarmTab:Section({Side = "Right"})
Rt:Header({Text = "สถานะ"})
local stLbl = Rt:Label({Text = "-"})
-- Smart still learns every mob's hits in the background (e.learn); the table itself isn't shown any more
Rt:Header({Text = "ล่าสุด"})
local logLbl = Rt:Label({Text = "-"})

local BossTab = TG:Tab({Name = "Boss", Image = "rbxassetid://10723346959"})
local B = BossTab:Section({Side = "Left"})
B:Header({Text = "ล่าบอส"})
B:Toggle({Name = "Auto Boss (เปิดคู่ Auto Farm = ตีบอสก่อนแล้วฟาร์มต่อ · เปิดอย่างเดียว = ตีแต่บอส)", Default = e.bossHunt, Callback = function(v) e.bossHunt = v; sv() end}, "PLBossHunt")
local bossDrop = B:Dropdown({Name = "└ บอสที่จะไปตี (ต้องเลือกชื่อ)", Multi = true, Required = false, Search = true, Options = bossKinds(),
	Default = (function() local d = {} for k in pairs(e.bossPick) do d[#d + 1] = k end return d end)(),
	Callback = function(v)
		local m = {}
		if type(v) == "table" then
			for k, on in pairs(v) do
				if type(k) == "string" and on == true then m[k] = true elseif type(on) == "string" then m[on] = true end
			end
		end
		e.bossPick = m; sv()
	end}, "PLBossPick")
B:Button({Name = "รีเฟรชรายชื่อบอส", Callback = function()
	pcall(function() bossDrop:ClearOptions(); bossDrop:InsertOptions(bossKinds()) end)
end})
B:Slider({Name = "└ ไปตีบอสที่อยู่ไม่เกิน (stud จากตัว/จุดฟาร์ม)", Default = e.bossRange, Minimum = 50, Maximum = 2000, DisplayMethod = "Round", Precision = 0,
	Callback = function(v) e.bossRange = v; sv() end}, "PLBossRange")
B:Slider({Name = "└ ป้ายบอกว่าบอสเกิด → ขี่ไปหาไกลสุด (stud)", Default = e.bossTrip or 1500, Minimum = 300, Maximum = 4000, DisplayMethod = "Round", Precision = 0,
	Callback = function(v) e.bossTrip = v; sv() end}, "PLBossTrip")
B:Toggle({Name = "└ ข้ามบอสที่ตีทีเดียวตาย (ดาเมจ ≥ 90% เลือดเต็ม)", Default = e.bossSafe, Callback = function(v) e.bossSafe = v; sv() end}, "PLBossSafe")
B:Label({Text = "บอสตีแรง (Spider ~1,000/ที) · เปิด Smart หลบท่า + ถอยเลือดต่ำไว้\nTripleCobra เลือด ~1.4 ล้าน อย่าเลือกถ้าตีไม่ไหว"})
local BR = BossTab:Section({Side = "Right"})
BR:Header({Text = "เวลาเกิดบอส"})
local bossLbl = BR:Label({Text = "-"})
local function pickSet(v)
	local m = {}
	if type(v) == "table" then
		for k, on in pairs(v) do
			if type(k) == "string" and on == true then m[k] = true elseif type(on) == "string" then m[on] = true end
		end
	end
	return m
end
-- Boss signs (tag "BossSign": attrs Boss, BossAlive, BossRespawnAt = server epoch) only exist while streamed in, so
-- every time we see one we remember it (e.bossTimes, saved). A boss model alive near us = up right now. A boss we saw
-- alive and then lost without a sign telling us more -> predicted from its RespawnSeconds (Animal_Engine.Config).
if type(e.bossTimes) ~= "table" then e.bossTimes = {} end
local bossLive = {}   -- kind -> {m = model, seen = os.clock()}
if e.bossHud == nil then e.bossHud = true end
if type(e.bossHudShow) ~= "table" then e.bossHudShow = {} end   -- empty = every boss
-- on-screen box right above the game's coin counter (HUD.Holder.LeftList.YourCoins), follows it when the HUD rescales
local HUD_NAME = "PolyLootBossHud"
local hudGui, hudText
pcall(function()
	-- gethui() here is CoreGui.RobloxGui, itself a ScreenGui: a ScreenGui inside it never renders
	local root = (gethui and gethui()) or game:GetService("CoreGui")
	if root:IsA("ScreenGui") then root = root.Parent end
	local old = root:FindFirstChild(HUD_NAME)
	if old then old:Destroy() end
	hudGui = Instance.new("ScreenGui")
	hudGui.Name = HUD_NAME
	hudGui.ResetOnSpawn = false
	hudGui.IgnoreGuiInset = true
	hudGui.DisplayOrder = 5
	local f = Instance.new("Frame")
	f.Name = "Box"
	f.AnchorPoint = Vector2.new(0, 1)
	f.AutomaticSize = Enum.AutomaticSize.Y
	f.BackgroundColor3 = Color3.fromRGB(20, 20, 28)
	f.BackgroundTransparency = 0.35
	f.BorderSizePixel = 0
	f.Visible = false
	f.Parent = hudGui
	Instance.new("UICorner", f).CornerRadius = UDim.new(0, 8)
	local pad = Instance.new("UIPadding", f)
	pad.PaddingLeft, pad.PaddingRight = UDim.new(0, 10), UDim.new(0, 10)
	pad.PaddingTop, pad.PaddingBottom = UDim.new(0, 6), UDim.new(0, 6)
	hudText = Instance.new("TextLabel")
	hudText.BackgroundTransparency = 1
	hudText.Size = UDim2.new(1, 0, 0, 0)
	hudText.AutomaticSize = Enum.AutomaticSize.Y
	hudText.Font = Enum.Font.GothamBold
	hudText.TextSize = 16
	hudText.TextColor3 = Color3.new(1, 1, 1)
	hudText.TextStrokeTransparency = 0.5
	hudText.TextXAlignment = Enum.TextXAlignment.Left
	hudText.TextYAlignment = Enum.TextYAlignment.Top
	hudText.TextWrapped = true
	hudText.RichText = true
	hudText.Parent = f
	hudGui.Parent = root
end)
local function bossHud(text)
	if not hudGui then return end
	local f = hudGui.Box
	if not text then f.Visible = false return end
	hudText.Text = '<font color="#FFB347">⏱ เวลาเกิดบอส</font>\n' .. text
	local coins
	pcall(function() coins = plr.PlayerGui.HUD.Holder.LeftList.YourCoins end)
	if coins and coins.AbsoluteSize.X > 0 then
		-- AbsolutePosition is measured from below the top bar (any ScreenGui); our Position (IgnoreGuiInset) from the
		-- very top of the screen -> add the bar height
		local dy = game:GetService("GuiService"):GetGuiInset().Y
		f.Size = UDim2.fromOffset(math.max(coins.AbsoluteSize.X, 200), 0)
		f.Position = UDim2.fromOffset(coins.AbsolutePosition.X, coins.AbsolutePosition.Y + dy - 6)
	else
		f.Size = UDim2.fromOffset(240, 0)
		f.Position = UDim2.new(0, 18, 0, 220)
	end
	f.Visible = true
end
local function fmtLeft(s)
	s = math.max(0, math.floor(s))
	if s >= 3600 then return ("%d:%02d:%02d"):format(s // 3600, s % 3600 // 60, s % 60) end
	return ("%d:%02d"):format(s // 60, s % 60)
end
task.spawn(function()
	local lastSave = 0
	while alive() do
		local okLoop, errLoop = pcall(function()
			local now = workspace:GetServerTimeNow()
			local changed = false
			-- straight from the server / player attributes: st.towerSrvNow only exists once the Tower section has loaded,
			-- and the first passes after joining a dungeon server wiped the timers again
			local inInst = workspace:GetAttribute("DungeonServer") ~= nil or plr:GetAttribute("VDRun") ~= nil
				or plr:GetAttribute("SDRun") ~= nil or plr:GetAttribute("TowerRun") ~= nil or plr:GetAttribute("TowerState") ~= nil
				or (st.towerSrvNow and st.towerSrvNow())
			for _, s in ipairs(inInst and {} or CS:GetTagged("BossSign")) do
				local kind = s:GetAttribute("Boss")
				if type(kind) == "string" then
					local at = tonumber(s:GetAttribute("BossRespawnAt")) or 0
					local up = s:GetAttribute("BossAlive") == true
					local old = e.bossTimes[kind]
					local sp
					pcall(function() sp = s:IsA("Model") and s:GetPivot().Position or s.Position end)
					local pos = sp and {math.floor(sp.X), math.floor(sp.Y), math.floor(sp.Z)} or (old and old.pos)
					if not old or old.at ~= at or old.alive ~= up then
						e.bossTimes[kind] = {at = at, alive = up, seen = now, src = "sign", pos = pos}
						changed = true
					else
						old.seen = now
						if pos and not old.pos then old.pos = pos; changed = true end
					end
				end
			end
			-- the World Map knows every boss everywhere: Map_Engine.Landmarks = Vector3Values (position) with Boss=true,
			-- BossAlive, BossRespawnAt (server epoch); Id = the boss name without spaces ("InfernoRex")
			pcall(function()
				if inInst then return end
				local lm = RS.Map_Engine:FindFirstChild("Landmarks")
				if not lm then return end
				if not st.bossIdMap then
					st.bossIdMap = {}
					pcall(function()
						for _, n in ipairs(AnimalCfg.AnimalNames()) do
							local d = AnimalCfg.Get(n)
							if type(d) == "table" and d.Tier == "Boss" then st.bossIdMap[(n:gsub("%s", ""))] = n end
						end
					end)
				end
				for _, v in ipairs(lm:GetChildren()) do
					-- a landmark of another world carries no state here (BossAlive / BossRespawnAt nil: seen from the Savanna for
					-- every main-island boss) -> it says nothing, don't turn it into "dead, time unknown"
					if v:GetAttribute("Boss") == true and v:IsA("Vector3Value")
						and (v:GetAttribute("BossAlive") ~= nil or v:GetAttribute("BossRespawnAt") ~= nil) then
						local id = tostring(v:GetAttribute("Id") or v.Name:gsub("_%d+$", ""))
						local kind = st.bossIdMap[id] or st.bossIdMap[(tostring(v:GetAttribute("Name") or ""):gsub("%s", ""))]
						if kind then
							local at = tonumber(v:GetAttribute("BossRespawnAt")) or 0
							local up = v:GetAttribute("BossAlive") == true
							local p = v.Value
							local pos = {math.floor(p.X), math.floor(p.Y), math.floor(p.Z)}
							local old = e.bossTimes[kind]
							if not old or old.at ~= at or old.alive ~= up then
								e.bossTimes[kind] = {at = at, alive = up, seen = now, src = "map", pos = pos}
								changed = true
							else
								old.seen = now
								if not old.pos then old.pos = pos; changed = true end
							end
						end
					end
				end
			end)
			-- live boss models in range of streaming
			local liveNow = {}
			for _, f in ipairs({"Aggressors", "Passives"}) do
				local folder = AnimalLive:FindFirstChild(f)
				for _, m in ipairs(folder and folder:GetChildren() or {}) do
					if m:GetAttribute("Tier") == "Boss" and mobAlive(m) then
						local kind = tostring(m:GetAttribute("Animal") or "?")
						liveNow[kind] = m
						local okP, bp = pcall(function() return mobPos(m) end)
						bossLive[kind] = {m = m, seen = os.clock(), pos = okP and bp or (bossLive[kind] and bossLive[kind].pos)}
					end
				end
			end
			for kind, rec in pairs(bossLive) do
				if not liveNow[kind] and (not rec.m.Parent or not mobAlive(rec.m)) then
					-- a boss died near us (whoever landed the last hit, even while the player was steering): stay and pick
					-- up its loot before Auto Boss / Gather move on (TripleCobra's drops were left on the ground)
					local _, hrpL = char()
					if rec.pos and hrpL and (rec.pos - hrpL.Position).Magnitude < 150 and (e.bossHunt or e.farm) then
						local dd = 3
						pcall(function() dd = tonumber(AnimalCfg.BOSS_DEATH_DURATION) or 3 end)
						if not (st.lootHold and os.clock() < st.lootHold.untilT) then
							st.lootHold = {untilT = os.clock() + dd + 5, at = rec.pos}
							log(("%s ตาย → รอเก็บของบอส"):format(kind))
						end
					end
					-- it died (or despawned) in front of us: no sign around -> predict from its respawn time
					local bt = e.bossTimes[kind]
					if not bt or bt.src ~= "sign" or (now - (bt.seen or 0)) > 5 then
						local rs = 0
						pcall(function() rs = tonumber(AnimalCfg.Get(kind).RespawnSeconds) or 0 end)
						if rs > 0 then e.bossTimes[kind] = {at = now + rs, alive = false, seen = now, src = "kill"}; changed = true end
					end
					bossLive[kind] = nil
				elseif not liveNow[kind] then
					bossLive[kind] = nil   -- streamed out, still alive somewhere: keep what the sign said
				end
			end
			if changed and os.clock() - lastSave > 20 then lastSave = os.clock(); sv() end

			-- one line per boss: picked ones first, then everything we know about
			local _, hrp = char()
			local names, seenN = {}, {}
			local function add(k) if not seenN[k] then seenN[k] = true; names[#names + 1] = k end end
			local picked = {}
			for k in pairs(e.bossPick) do picked[#picked + 1] = k end
			table.sort(picked)
			for _, k in ipairs(picked) do add(k) end
			local rest = {}
			for k in pairs(e.bossTimes) do rest[#rest + 1] = k end
			for k in pairs(liveNow) do rest[#rest + 1] = k end
			table.sort(rest)
			for _, k in ipairs(rest) do add(k) end
			local lines, hud = {}, {}
			for _, k in ipairs(names) do
			local okK, errK = pcall(function()
				local m, bt = liveNow[k], e.bossTimes[k]
				local mark = e.bossPick[k] and "★ " or ""
				local txt, short, col
				if m then
					local d = hrp and (mobPos(m) - hrp.Position).Magnitude
					txt = ("เกิดแล้ว! HP %s · ห่าง %s stud"):format(tostring(math.floor(mobHp(m))), d and ("%.0f"):format(d) or "?")
					short, col = ("เกิดแล้ว! %s stud"):format(d and ("%.0f"):format(d) or "?"), "#6CFF7A"
				elseif bt and bt.alive then
					txt = ("เกิดแล้ว (ป้ายบอก%s)"):format(now - (bt.seen or now) > 5 and (" เมื่อ " .. fmtLeft(now - bt.seen) .. " ก่อน") or "")
					short, col = "เกิดแล้ว!", "#6CFF7A"
				elseif bt and bt.at > now then
					txt = ("เกิดในอีก %s%s"):format(fmtLeft(bt.at - now), bt.src == "kill" and " (คาดจากเวลาที่ตาย)" or "")
					short, col = fmtLeft(bt.at - now) .. (bt.src == "kill" and " ~" or ""), bt.at - now < 60 and "#FFD84A" or "#FFFFFF"
				elseif bt and bt.at > 0 then
					txt = ("น่าจะเกิดแล้ว (ถึงเวลาเมื่อ %s ก่อน)"):format(fmtLeft(now - bt.at))
					short, col = "น่าจะเกิดแล้ว", "#FFD84A"
				else
					txt = "ยังไม่รู้เวลา (ต้องเคยเห็นป้ายบอส/เห็นมันตาย)"
					short, col = "?", "#9A9A9A"
				end
				lines[#lines + 1] = ("%s%s: %s"):format(mark, k, txt)
				local show = (next(e.bossHudShow) == nil or e.bossHudShow[k]) and not (e.bossHudHideUnknown and short == "?")
				if show then hud[#hud + 1] = ('%s%s  <font color="%s">%s</font>'):format(mark, k, col, short) end
			end)
			if not okK then st.hudErr = ("%s %s: %s"):format(os.date("%H:%M:%S"), tostring(k), tostring(errK)) end
			end
			pcall(function() bossHud(e.bossHud and #hud > 0 and table.concat(hud, "\n") or nil) end)
			pcall(function() bossLbl:UpdateName(#lines > 0 and table.concat(lines, "\n") or "ยังไม่มีข้อมูล · เดินผ่านป้ายบอสครั้งเดียวก็จำเวลาได้") end)
		end)
		if not okLoop then st.hudErr = ("%s loop: %s"):format(os.date("%H:%M:%S"), tostring(errLoop)) end
		task.wait(1)
	end
end)
BR:Header({Text = "แสดงบนจอ (เหนือช่องเหรียญ)"})
BR:Toggle({Name = "แสดงเวลาเกิดบอสบนจอ", Default = e.bossHud, Callback = function(v) e.bossHud = v; sv() end}, "PLBossHud")
local function hudOpts()
	local o, seen = {}, {}
	for _, k in ipairs(bossKinds()) do if not seen[k] then seen[k] = true; o[#o + 1] = k end end
	for k in pairs(e.bossTimes) do if not seen[k] then seen[k] = true; o[#o + 1] = k end end
	table.sort(o)
	return o
end
local hudDrop = BR:Dropdown({Name = "└ บอสที่แสดง (ไม่เลือก = ทุกตัว)", Multi = true, Required = false, Search = true, Options = hudOpts(),
	Default = (function() local d = {} for k in pairs(e.bossHudShow) do d[#d + 1] = k end return d end)(),
	Callback = function(v) e.bossHudShow = pickSet(v); sv() end}, "PLBossHudShow")
BR:Button({Name = "└ รีเฟรชรายชื่อ", Callback = function()
	pcall(function() hudDrop:ClearOptions(); hudDrop:InsertOptions(hudOpts()) end)
end})
BR:Toggle({Name = "└ ซ่อนบอสที่ยังไม่รู้เวลา (?)", Default = e.bossHudHideUnknown == true, Callback = function(v) e.bossHudHideUnknown = v; sv() end}, "PLBossHudHideUnk")

-- ------------------------------------------------------------------ Auto Gather (tab "Gather")
-- Chops picked trees / mines picked ores around a gather spot with the best axe / pickaxe in the bag, picks up our own
-- drops (WorldBits, wbFast lists the owners), fights back a mob that comes at us, and gives the weapon back after.
-- Runs while Auto Farm is OFF (farm has the character otherwise). Auto Boss still wins: a picked boss in range pauses it.
-- Drives the character the same way the quest runner did: st.extBusy = "gather" hands the main loop off.
-- (a function, not a do-block: the main chunk is at Luau's 200-local register limit, a function gets its own)
;(function()
	local TC, MC, WDefs
	pcall(function() TC = require(RS.TreeChop_Engine.Config) end)
	pcall(function() MC = require(RS.Mining_Engine.Config) end)
	pcall(function() WDefs = require(RS.Weapon_Engine.Modules.WeaponDefs) end)
	if type(e.gatherTrees) ~= "table" then e.gatherTrees = {} end
	if type(e.gatherOres) ~= "table" then e.gatherOres = {} end
	if type(e.gatherR) ~= "number" then e.gatherR = 200 end
	if e.gatherPick == nil then e.gatherPick = true end
	if e.gatherDefend == nil then e.gatherDefend = false end
	if e.gatherFar == nil then e.gatherFar = true end
	if e.gatherReroll == nil then e.gatherReroll = true end
	if type(e.gatherPrio) ~= "table" then e.gatherPrio = {} end
	if type(e.craftGoals) ~= "table" then e.craftGoals = {} end
	if type(e.gatherFarMax) ~= "number" then e.gatherFarMax = 400 end
	if e.gatherTp == nil then e.gatherTp = true end
	local myTag = "," .. plr.UserId .. ","
	local bad = setmetatable({}, {__mode = "k"})
	local badPlace = setmetatable({}, {__mode = "k"})
	local G = {status = "ปิดอยู่", fells = 0, mined = 0, picked = 0, saved = nil}

	local function center()
		local c = e.gatherAt
		if type(c) == "table" and c[1] then return Vector3.new(c[1], c[2], c[3]) end
		local _, hrp = char()
		return hrp and hrp.Position
	end
	local function setCenter(p) e.gatherAt = {math.floor(p.X), math.floor(p.Y), math.floor(p.Z)}; sv() end
	local function holding() local c = plr.Character return c and c:FindFirstChildOfClass("Tool") end
	local function say(s) G.status = s; st.extStatus = "Auto Gather: " .. s end
	local RwMod
	pcall(function() RwMod = require(RS.Reward_Engine.Modules.RewardScreen) end)
	local function popupUp()
		local ok, a = pcall(function() return RwMod and RwMod.IsActive() end)
		return ok and a == true
	end

	-- best tool of a kind in the bag: axe (Axe / GreatAxe / TwinbladeAxe, one GreatAxe swing = 2 chops) or pickaxe
	local function bestTool(kind)
		local d = invData()
		local best, bv
		for serial, it in pairs(d and d.Inventory and d.Inventory.Weapons or {}) do
			local w = WDefs and WDefs[it.Id]
			local ty = w and w.Type
			local ok = ty and ((kind == "axe" and TC and TC.IsAxeType(ty)) or (kind == "pick" and ty == "Pickaxe"))
			if ok then
				local v = (tonumber(w.Damage) or 0) + (ty == "GreatAxe" and 1e9 or 0)
				if not bv or v > bv then best, bv = {serial = serial, id = it.Id}, v end
			end
		end
		return best
	end
	local function equipTool(t)
		local h = holding()
		if h and h.Name == t.id then return true end
		-- remember the fighting weapon once: ensureWeapon() would otherwise adopt the axe as "the" weapon.
		-- Unknown (fresh load while a tool was in hand) -> the strongest non-pickaxe weapon in the bag
		if not G.saved then
			local wName, wSerial = st.weapon, st.weaponSerial
			if not wSerial or (wName and wName:find("Pickaxe")) then
				local d = invData()
				local bv
				for serial, it in pairs(d and d.Inventory and d.Inventory.Weapons or {}) do
					local w = WDefs and WDefs[it.Id]
					if w and w.Type ~= "Pickaxe" and (not bv or (tonumber(w.Damage) or 0) > bv) then
						wName, wSerial, bv = it.Id, serial, tonumber(w.Damage) or 0
					end
				end
			end
			G.saved = {weapon = wName, serial = wSerial}
		end
		pcall(function() InvRemotes.EquipRequest:FireServer(t.serial) end)
		for _ = 1, 15 do
			task.wait(0.1)
			h = holding()
			if h and h.Name == t.id then return true end
		end
		return false
	end
	-- pickaxe in OUR hand and in the server's: Equipped.Weapon = it, no other item "held", weapon damage known
	local handAt = 0
	local function handOk(t)
		local h = holding()
		if not h or h.Name ~= t.id then
			if not equipTool(t) then return false end
			handAt = 0
		end
		if os.clock() - handAt > 1 then
			handAt = os.clock()
			local d = invData()
			local eq = d and d.Equipped
			if eq then
				if eq.Held and eq.Held ~= t.serial then
					pcall(function() InvRemotes.UnequipRequest:FireServer(eq.Held) end)
					task.wait(0.3)
				end
				if (eq.Weapon ~= t.serial or plr:GetAttribute("_EquippedWeaponDamage") == nil) and os.clock() - (G.reEquipAt or 0) > 4 then
					G.reEquipAt = os.clock()
					pcall(function() InvRemotes.EquipRequest:FireServer(t.serial) end)
					task.wait(0.4)
				end
			end
		end
		local h2 = holding()
		return h2 ~= nil and h2.Name == t.id
	end
	local function giveBack()
		local s = G.saved
		if not s then return end
		G.saved = nil
		if not s.serial then return end
		st.weapon, st.weaponSerial = s.weapon, s.serial
		pcall(function() InvRemotes.EquipRequest:FireServer(s.serial) end)
	end

	-- a mob on us -> the main loop fights it (st.defend), we wait
	local function threat()
		if not e.gatherDefend then return nil end
		local _, hrp, hum = char()
		if not hrp then return nil end
		local best, bd
		local folder = AnimalLive:FindFirstChild("Aggressors")
		for _, m in ipairs(folder and folder:GetChildren() or {}) do
			if mobAlive(m) then
				local mp = mobPos(m)
				local ok, sz = pcall(function() return m:GetExtentsSize() end)
				local rad = ok and math.min(math.max(sz.X, sz.Z) / 2, 12) or 2
				local d = flat(mp - hrp.Position).Magnitude - rad
				local lethal = (tonumber(m:GetAttribute("Damage")) or 0) >= hum.MaxHealth * 0.9
				if d <= e.reach + 4 and math.abs(mp.Y - hrp.Position.Y) < 10 and not lethal and (not bd or d < bd) then best, bd = m, d end
			end
		end
		return best
	end
	local function paused()
		return not alive() or not e.gather or e.farm or st.bossActive or manual() or (st.defend and mobAlive(st.defend))
	end
	local function interrupted()
		if paused() then
			if st.bossActive or e.farm or (st.defend and mobAlive(st.defend)) then giveBack() end
			return true
		end
		local m = threat()
		if m then
			giveBack()
			st.defend, st.blocker, st.target = m, m, m
			st.extBusy = nil
			log(("Gather: %s เข้ามาตี → สู้ก่อน"):format(tostring(m:GetAttribute("Animal"))))
			return true
		end
		return false
	end

	local hopRpG = RaycastParams.new()
	hopRpG.FilterType = Enum.RaycastFilterType.Exclude
	local hopLog = {}
	G.tpFails, G.tpOffUntil, G.hops = 0, 0, 0
	-- one straight-line hop toward pos within the server's budget; "hop" / "wait" (budget) / "fail"
	local function hopToward(pos)
		local c, hrp = char()
		if not hrp then return "fail" end
		local now = os.clock()
		local used = 0
		for i = #hopLog, 1, -1 do
			if now - hopLog[i].t > 1.05 then table.remove(hopLog, i) else used += hopLog[i].d end
		end
		local v = flat(pos - hrp.Position)
		local fd = v.Magnitude
		local stepLen = math.min(fd, 26 - used)
		if stepLen < math.min(4, fd) then return "wait" end
		local frac = fd > 0.01 and stepLen / fd or 1
		local dest = fd > 0.01 and (hrp.Position + v.Unit * stepLen) or hrp.Position
		local ty = hrp.Position.Y + (pos.Y - hrp.Position.Y) * frac
		local ex = {c, AnimalLive}
		local wb = workspace:FindFirstChild("WorldBits")
		if wb then ex[#ex + 1] = wb end
		hopRpG.FilterDescendantsInstances = ex
		local hit
		for _, top in ipairs({ty + 5, math.max(hrp.Position.Y, ty) + 8}) do
			local h = workspace:Raycast(Vector3.new(dest.X, top, dest.Z), Vector3.new(0, -(top - math.min(hrp.Position.Y, ty) + 14), 0), hopRpG)
			if h and math.abs(h.Position.Y - ty) < 12 then hit = h break end
		end
		if not hit then return "fail" end
		local land = Vector3.new(dest.X, hit.Position.Y + 3, dest.Z)
		local d3 = (land - hrp.Position).Magnitude
		if d3 > 28 then return used > 0 and "wait" or "fail" end
		local seg = land - hrp.Position
		if seg.Magnitude > 1 then
			local wall = workspace:Raycast(hrp.Position + Vector3.new(0, 1, 0), seg, hopRpG)
			if wall and (wall.Position - hrp.Position).Magnitude < seg.Magnitude - 2 then return "fail" end
		end
		stopMove()
		local look = fd > 0.5 and (land + v.Unit) or (land + hrp.CFrame.LookVector)
		c:PivotTo(CFrame.lookAt(land, Vector3.new(look.X, land.Y, look.Z)))
		hopLog[#hopLog + 1] = {t = now, d = d3}
		G.hops += 1
		-- pulled back by the server? (it snaps us to where it thinks we are within ~0.5 s; seen at the next check too)
		task.wait(0.2)
		local _, h2 = char()
		if h2 and (h2.Position - land).Magnitude > 9 then
			G.tpFails += 1
			if G.tpFails >= 3 then
				G.tpOffUntil = os.clock() + 60
				G.tpFails = 0
				log("Gather: เซิร์ฟดึงตัวกลับหลังวาร์ป 3 ครั้งติด → เดินแทน 60 วิ")
			end
			return "fail"
		end
		G.tpFails = 0
		return "hop"
	end
	-- teleport travel: hops until within tol; false = use walking for this one
	local function tpTravel(pos, tol, timeout)
		local t0 = os.clock()
		local best, stale = math.huge, 0
		while os.clock() - t0 < timeout do
			if interrupted() then return false end
			local _, hrp = char()
			if not hrp then return false end
			if flat(pos - hrp.Position).Magnitude <= tol and math.abs(hrp.Position.Y - pos.Y) < 8 then return true end
			-- not getting closer (wrong floor / roof / wall in the way) for 3 hops -> walk this one
			local d3 = (pos - hrp.Position).Magnitude
			if d3 < best - 2 then best, stale = d3, 0 else stale += 1 end
			if stale >= 3 then return false end
			local r = hopToward(pos)
			if r == "wait" then stale = math.max(0, stale - 1) end
			if r == "fail" then
				local _, h0 = char()
				local mid = h0 and (h0.Position + (pos - h0.Position) * 0.5)
				if not mid or (pos - h0.Position).Magnitude < 6 or hopToward(mid) ~= "hop" then return false end
			end
			if r == "wait" then task.wait(0.1) end
		end
		return false
	end
	local function hopRoom(d3)
		local now, used, oldest = os.clock(), 0, nil
		for i = #hopLog, 1, -1 do
			if now - hopLog[i].t > 1.05 then table.remove(hopLog, i) else used += hopLog[i].d; oldest = math.min(oldest or now, hopLog[i].t) end
		end
		if used + d3 <= 26 then return 0 end
		return math.max(0.05, (oldest or now) + 1.07 - now)
	end
	-- one hop onto the floor at/under wp (a rock step above us)
	G.cdbg = {}
	st.gatherG = G
	local function cdbg(t)
		local _, h = char()
		table.insert(G.cdbg, ("%s %s @%s"):format(os.date("%H:%M:%S"), t, h and ("%.0f,%.0f,%.0f"):format(h.Position.X, h.Position.Y, h.Position.Z) or "-"))
		if #G.cdbg > 60 then table.remove(G.cdbg, 1) end
	end
	local function climbStep(wp)
		local c, hrp = char()
		if not hrp then return false end
		hopRpG.FilterDescendantsInstances = {c, AnimalLive}
		local hit = workspace:Raycast(wp + Vector3.new(0, 6, 0), Vector3.new(0, -14, 0), hopRpG)
		if not hit then cdbg(("climb %.0f,%.0f,%.0f: no floor"):format(wp.X, wp.Y, wp.Z)) return false end
		local land = hit.Position + Vector3.new(0, 3, 0)
		local d3 = (land - hrp.Position).Magnitude
		if d3 > 26 then cdbg(("climb %.0f,%.0f,%.0f: too far %.0f"):format(wp.X, wp.Y, wp.Z, d3)) return false end
		for _ = 1, 25 do
			local w = hopRoom(d3)
			if w == 0 then break end
			task.wait(w)
		end
		local _, h1 = char()
		if not h1 then return false end
		local up = Vector3.new(h1.Position.X, land.Y + 1, h1.Position.Z)
		local blockA = workspace:Raycast(h1.Position, up - h1.Position, hopRpG)
		local blockB = workspace:Raycast(up, land - up, hopRpG)
		if blockA or blockB then
			local seg = land - h1.Position
			local direct = workspace:Raycast(h1.Position + Vector3.new(0, 1, 0), seg, hopRpG)
			if direct and (direct.Position - h1.Position).Magnitude < seg.Magnitude - 2 then
				cdbg(("climb %.0f,%.0f,%.0f: wall %s"):format(land.X, land.Y, land.Z, direct.Instance.Name))
				return false
			end
		end
		stopMove()
		local fwd = flat(land - h1.Position)
		fwd = fwd.Magnitude > 0.1 and fwd.Unit or h1.CFrame.LookVector
		c:PivotTo(CFrame.lookAt(land, land + Vector3.new(fwd.X, 0, fwd.Z)))
		hopLog[#hopLog + 1] = {t = os.clock(), d = d3}
		G.hops += 1
		task.wait(0.3)
		local _, h2 = char()
		local okL = h2 ~= nil and (h2.Position - land).Magnitude < 9
		cdbg(("climb -> %.0f,%.0f,%.0f %s"):format(land.X, land.Y, land.Z, okL and "ok" or "PULLED BACK"))
		return okL
	end
	local function walk(pos, tol, timeout)
		local t0, lastD, lastT = os.clock(), math.huge, os.clock()
		local movedAt, movedPos, tpTries = os.clock(), nil, 0
		while true do
			if interrupted() then stopMove() return false end
			local _, hrp = char()
			if not hrp then task.wait(0.5) else
				local d = flat(pos - hrp.Position).Magnitude
				local dy = math.abs(hrp.Position.Y - pos.Y)
				if d <= tol and dy < 8 then stopMove() return true end
				if os.clock() - t0 > timeout then stopMove() return false end
				local d3 = (hrp.Position - pos).Magnitude
				if d3 < lastD - 1 then lastD, lastT = d3, os.clock() end
				if not movedPos or (hrp.Position - movedPos).Magnitude > 2 then movedPos, movedAt = hrp.Position, os.clock() end
				-- stuck on foot -> hop past it (Teleport on), then keep walking
				if e.gatherTp and tpTries < 2 and os.clock() > G.tpOffUntil
					and (os.clock() - movedAt > 2 or os.clock() - lastT > 8) then
					tpTries += 1
					stopMove()
					if tpTravel(pos, tol, 15) then stopMove() return true end
					lastD, lastT, movedPos, movedAt = math.huge, os.clock(), nil, os.clock()
				end
				if os.clock() - lastT > (d > 60 and 25 or 12) then stopMove() return false end
				moveTo(pos, d < 20 and dy < 6)
				task.wait(0.15)
			end
		end
	end

	-- follow a route (list of Vector3, ours first): short rises are hopped, the rest walked / hopped by walk()
	local HSg = game:GetService("HttpService")
	local CLIMB_FILE = "PolyLoot/gather_climb.json"
	local trails = {}
	pcall(function()
		if isfile and isfile(CLIMB_FILE) then
			for k, list in pairs(HSg:JSONDecode(readfile(CLIMB_FILE))) do
				local t = {}
				for _, q in ipairs(list) do t[#t + 1] = Vector3.new(q[1], q[2], q[3]) end
				trails[k] = t
			end
		end
	end)
	local function saveTrails()
		pcall(function()
			local out = {}
			for k, t in pairs(trails) do
				local l = {}
				for _, q in ipairs(t) do l[#l + 1] = {math.floor(q.X * 10) / 10, math.floor(q.Y * 10) / 10, math.floor(q.Z * 10) / 10} end
				out[k] = l
			end
			writefile(CLIMB_FILE, HSg:JSONEncode(out))
		end)
	end
	local function followRoute2(route, label, trail)
		local _, hrp = char()
		if not hrp then return false end
		local i, bd = 1, math.huge
		for k, q in ipairs(route) do
			local d = (q - hrp.Position).Magnitude
			if d < bd then i, bd = k, d end
		end
		local t0, fails = os.clock(), 0
		while i <= #route and os.clock() - t0 < 300 do
			if interrupted() then stopMove() return false end
			local _, h = char()
			if not h then return false end
			local wp = route[i]
			local fd = flat(wp - h.Position).Magnitude
			local rise = wp.Y - h.Position.Y
			if fd < 3.5 and math.abs(rise) < 4.5 then
				i += 1
				fails = 0
			else
				say(("%s · จุด %d/%d"):format(label, i, #route))
				local ok
				if rise > 6.5 and fd < 22 then
					ok = climbStep(wp)
				elseif rise > 6.5 then
					ok = tpTravel(wp, 3, 20)
					if ok then stopMove() end
				else
					ok = walk(wp, 3, math.clamp(fd / 8 + 8, 10, 45))
					if not ok and not interrupted() then
						local _, h3 = char()
						if h3 and (wp - h3.Position).Magnitude < 26 then ok = climbStep(wp) end
					end
				end
				if ok then
					i += 1
					fails = 0
					local _, hp = char()
					if trail and hp and (#trail == 0 or (trail[#trail] - hp.Position).Magnitude > 2) then trail[#trail + 1] = hp.Position end
				else
					fails += 1
					cdbg(("leg %d -> %.0f,%.0f,%.0f fail %d (fd %.0f rise %.0f)"):format(i, wp.X, wp.Y, wp.Z, fails, fd, rise))
					if fails >= 4 then return false, wp end
					task.wait(0.3)
				end
			end
		end
		return i > #route
	end
	task.spawn(function()
		local buf, away, lastKey = {}, false, nil
		local downRp = RaycastParams.new()
		downRp.FilterType = Enum.RaycastFilterType.Exclude
		while alive() do
			task.wait(0.3)
			local c, hrp, hum = char()
			local a = e.gatherAt
			if hrp and hum and e.gather and type(a) == "table" and a[1] then
				local at = Vector3.new(a[1], a[2], a[3])
				local key = ("%d,%d,%d"):format(at.X, at.Y, at.Z)
				if key ~= lastKey then buf, away, lastKey = {}, false, key end
				local pos = hrp.Position
				local isAway = flat(pos - at).Magnitude > e.gatherR + 30 or math.abs(pos.Y - at.Y) > 60
				if isAway then
					if not away then buf = {} end
					away = true
					-- only where we stand (not mid-jump); riding: ground within 9 studs under us
					local grounded = hum.FloorMaterial ~= Enum.Material.Air
					if not grounded and c:GetAttribute("Mounted") == true then
						downRp.FilterDescendantsInstances = {c, AnimalLive}
						grounded = workspace:Raycast(pos, Vector3.new(0, -9, 0), downRp) ~= nil
					end
					local lastP = buf[#buf]
					if grounded and (not lastP or flat(lastP - pos).Magnitude > 8 or math.abs(lastP.Y - pos.Y) > 3) then
						if lastP and (lastP - pos).Magnitude > 150 then buf = {} end   -- warped / respawned: start over
						buf[#buf + 1] = pos
						if #buf > 500 then table.remove(buf, 1) end
					end
				elseif away then
					away = false
					buf[#buf + 1] = pos
					local lo = math.huge
					for _, q in ipairs(buf) do lo = math.min(lo, q.Y) end
					-- only a real climb is worth keeping (the ground part is planned fine): from the last time we
					-- were down at the bottom
					if #buf >= 4 and at.Y - lo > 40 then
						local start = 1
						for k = #buf, 1, -1 do if buf[k].Y <= lo + 6 then start = k break end end
						local t = {}
						for k = start, #buf do t[#t + 1] = buf[k] end
						if #t >= 4 then
							trails[key] = t
							saveTrails()
							log(("Gather: จำทางขึ้นจุดเก็บจากที่เดินขึ้นมาจริงแล้ว (%d จุด)"):format(#t))
						end
					end
					buf = {}
				end
			end
		end
	end)
	local function travelBack(at)
		local _, hrp = char()
		if not hrp then return false end
		-- far: the World Map warp first (mining = combat: wait out the lock)
		if (at - hrp.Position).Magnitude > 600 and st.tryWarp then
			local t0 = os.clock()
			while os.clock() - t0 < 12 and not interrupted() do
				stopMove()
				local ok, r2 = pcall(st.tryWarp, at)
				if ok and r2 then break end
				say("ไกลจากจุดเก็บ → รอวาร์ปกลับ")
				task.wait(1)
			end
			task.wait(1)
			_, hrp = char()
			if not hrp then return false end
		end
		local m = getNav(at)
		local y = function() task.wait() end
		local key = ("%d,%d,%d"):format(at.X, at.Y, at.Z)
		-- a climb that worked before: get to its start on the ground, then the same legs
		local known = trails[key]
		if known and #known > 1 and m then
			local _, h0 = char()
			local near = false
			for _, q in ipairs(known) do if (q - h0.Position).Magnitude < 60 then near = true break end end
			if not near then
				local okP, pts = pcall(Nav.plan, m, h0.Position, known[1], false, y)
				if okP and pts then
					local r0 = {}
					for _, q in ipairs(pts) do r0[#r0 + 1] = q.pos end
					near = followRoute2(r0, "ไปจุดเริ่มปีน (ทางที่จำไว้)")
				end
			end
			if near then
				log(("Gather: กลับจุดเก็บตามทางปีนที่จำไว้ (%d จุด)"):format(#known))
				local r1 = table.clone(known)
				r1[#r1 + 1] = at
				if followRoute2(r1, "ปีนกลับจุดเก็บ (ทางที่จำไว้)") then return true end
				-- the remembered way broke (game update / something in the way): forget it, plan again
				if interrupted() then return false end
				trails[key] = nil
				saveTrails()
				log("Gather: ทางปีนที่จำไว้ใช้ไม่ได้แล้ว → วางแผนใหม่")
				_, hrp = char()
				if not hrp then return false end
			end
		end
		if m then
			local ok, pts = pcall(Nav.plan, m, hrp.Position, at, false, y)
			if ok and pts then
				local route = {}
				for _, q in ipairs(pts) do route[#route + 1] = q.pos end
				route[#route + 1] = at
				return followRoute2(route, "เดินกลับจุดเก็บ")
			end
			-- no way up in the map: the spot's way down, backwards
			local cl = G.climb
			local near = false
			if cl and cl.key == key then
				for _, q in ipairs(cl.route) do if (q - hrp.Position).Magnitude < 80 then near = true break end end
			end
			if not near then
				say("หาทางปีนกลับจุดเก็บ (วางแผนจากจุดเก็บลงมาหาเรา)")
				local ok2, down = pcall(Nav.plan, m, at, hrp.Position, false, y)
				if ok2 and down then
					local route = {}
					for k = #down, 1, -1 do route[#route + 1] = down[k].pos end
					route[#route + 1] = at
					cl = {key = key, route = route}
					G.climb = cl
					near = true
				end
			end
			if near and cl then
				log(("Gather: กลับจุดเก็บด้วยการปีนย้อนทางลง (%d จุด)"):format(#cl.route))
				local trail = {}
				local okR, failAt = followRoute2(cl.route, "ปีนกลับจุดเก็บ", trail)
				if okR and #trail > 3 then
					trails[key] = trail
					saveTrails()
					log(("Gather: จำทางปีนขึ้นจุดเก็บแล้ว (%d จุด) ครั้งหน้าใช้ทางนี้"):format(#trail))
				end
				if not okR then
					G.climb = nil
					if failAt then
						-- that step doesn't go in the real world: keep the next plan off it (and its neighbours)
						for dx = -1, 1 do
							for dz = -1, 1 do
								local c0 = failAt + Vector3.new(dx * 3, 0, dz * 3)
								for _, d in ipairs({{1, 0}, {-1, 0}, {0, 1}, {0, -1}, {1, 1}, {-1, 1}, {1, -1}, {-1, -1}}) do
									pcall(Nav.markBad, m, c0, c0 + Vector3.new(d[1] * 3, 0, d[2] * 3))
								end
							end
						end
						log(("Gather: ปีนขั้น %.0f,%.0f,%.0f ไม่ผ่าน → วางแผนทางอื่น"):format(failAt.X, failAt.Y, failAt.Z))
					end
				end
				return okR
			end
		end
		return walk(at, 6, 90)
	end

	-- our own drops around a spot
	local quickPick
	local PICK_REACH = 6   -- the drop prompt's MaxActivationDistance is 8.6; the server ignores fires from further
	local pickFails = setmetatable({}, {__mode = "k"})   -- drop -> fires that didn't take while standing next to it
	local function ownDrops(at, radius)
		local wb = workspace:FindFirstChild("WorldBits")
		local out = {}
		for _, m in ipairs(wb and wb:GetChildren() or {}) do
			local fast = m:GetAttribute("wbFast")
			if m:GetAttribute("wbId") and (pickFails[m] or 0) < 3 and (type(fast) ~= "string" or fast == "" or fast:find(myTag, 1, true)) then
				local ok, p = pcall(function() return m:GetPivot().Position end)
				if ok and (p - at).Magnitude <= radius then out[#out + 1] = {m = m, p = p} end
			end
		end
		return out
	end
	-- fire one drop's prompt and wait for the server to take it
	local function firePick(m)
		local pr = m:FindFirstChildWhichIsA("ProximityPrompt", true)
		if not pr then pickFails[m] = 3 return false end
		pcall(function() pr.HoldDuration = 0; fireproximityprompt(pr) end)
		for _ = 1, 8 do
			if not m.Parent then G.picked += 1 return true end
			task.wait(0.1)
		end
		pickFails[m] = (pickFails[m] or 0) + 1
		return false
	end
	local function pickup(at, radius)
		if not e.gatherPick then return end
		for _ = 1, 40 do
			if interrupted() then return end
			local _, hrp = char()
			if not hrp then return end
			local best, bd
			for _, r in ipairs(ownDrops(at, radius)) do
				local d = (r.p - hrp.Position).Magnitude
				if not bd or d < bd then best, bd = r, d end
			end
			if not best then return end
			-- still bouncing out of the ore: let it land first
			for _ = 1, 10 do
				if best.m:GetAttribute("ServerDropResting") ~= false then break end
				task.wait(0.15)
			end
			if not best.m.Parent then G.picked += 1 else
				local ok, p = pcall(function() return best.m:GetPivot().Position end)
				p = ok and p or best.p
				say(("เก็บของที่ดรอป · %s"):format(tostring(best.m:GetAttribute("wbId"))))
				if (p - hrp.Position).Magnitude > PICK_REACH and not walk(p, 2.5, 12) then
					pickFails[best.m] = (pickFails[best.m] or 0) + 1
				else
					firePick(best.m)
				end
			end
		end
	end

	-- right after a break: whatever already lies within reach in one go, then walk to the ones that bounced further
	function quickPick(at)
		if not e.gatherPick then return end
		local _, hrp = char()
		if not hrp then return end
		-- the drops pop out a moment after the ore breaks
		local t0 = os.clock()
		while #ownDrops(at, 22) == 0 and os.clock() - t0 < 1.2 do task.wait(0.1) end
		local near = ownDrops(hrp.Position, PICK_REACH)
		for _, r in ipairs(near) do
			local pr = r.m:FindFirstChildWhichIsA("ProximityPrompt", true)
			if pr then pcall(function() pr.HoldDuration = 0; fireproximityprompt(pr) end) end
		end
		if #near > 0 then task.wait(0.3) end
		for _, r in ipairs(near) do if not r.m.Parent then G.picked += 1 end end
		pickup(at, 22)
	end
	local function treeKind(t) return t:GetAttribute("ChopKind") or t.Name end
	local function trunkPos(t)
		local tr
		pcall(function() tr = TC.TrunkOf(t) end)
		return tr and tr.Position or t:GetPivot().Position
	end
	local function oreKind(o) return o:GetAttribute("OreType") or o:GetAttribute("Ore") or o.Name end
	local function oreHp(n) return tonumber(MC and MC.ORE_SPECS[n] and MC.ORE_SPECS[n].Health) or 0 end
	-- nearest picked tree / ore inside the gather circle (height counts double: a ledge above costs a detour)
	local sightRp = RaycastParams.new()
	sightRp.FilterType = Enum.RaycastFilterType.Exclude
	-- rock between us and it? (an ore hidden behind a wall is a walk around, not a hop)
	local function blocked(hrp, p, node)
		local c = plr.Character
		local ex = {c, AnimalLive, node}
		local wb = workspace:FindFirstChild("WorldBits")
		if wb then ex[#ex + 1] = wb end
		sightRp.FilterDescendantsInstances = ex
		local from = hrp.Position + Vector3.new(0, 1, 0)
		local to = p + Vector3.new(0, 1.5, 0)
		local hit = workspace:Raycast(from, to - from, sightRp)
		return hit ~= nil and (hit.Position - to).Magnitude > 3
	end
	local function nextNode(at, anywhere)
		local _, hrp = char()
		if not hrp then return nil end
		local R = anywhere and math.huge or e.gatherR
		local best, bd, kind
		if next(e.gatherTrees) and TC then
			for _, t in ipairs(CS:GetTagged("ChoppableTree")) do
				if e.gatherTrees[treeKind(t)] and not bad[t] and not CS:HasTag(t, "NoChopTree") and not t:GetAttribute("ChopInTown")
					and not t:GetAttribute("_Felled") then
					local p = trunkPos(t)
					if flat(p - at).Magnitude <= R then
						local d = flat(p - hrp.Position).Magnitude + math.abs(p.Y - hrp.Position.Y) * 2
						if not bd or d < bd then best, bd, kind = t, d, "tree" end
					end
				end
			end
		end
		if next(e.gatherOres) and MC then
			for _, o in ipairs(CS:GetTagged(MC.TAG)) do
				if e.gatherOres[oreKind(o)] and not bad[o] and not o:GetAttribute(MC.BROKEN_ATTR) then
					local ok, p = pcall(function() return o:GetPivot().Position end)
					if ok and flat(p - at).Magnitude <= R then
						local d = flat(p - hrp.Position).Magnitude + math.abs(p.Y - hrp.Position.Y) * 2
						if e.gatherPrio[oreKind(o)] then d = d * 0.25 end   -- "go first" ore (Crystal: only 5 % of cave spawns)
						if blocked(hrp, p, o) then d = d + 150 end
						if not bd or d < bd then best, bd, kind = o, d, "ore" end
					end
				end
			end
		end
		-- the game's spawn places know which ore stands where even before it streams in (a big cave: half of it was
		-- out of sight and its Crystals never got picked) -> walk to a "go first" ore we can't see yet
		if next(e.gatherPrio) and not (best and kind == "ore" and e.gatherPrio[oreKind(best)]) then
			local sf = workspace:FindFirstChild("OreSpawnPlaces")
			for _, pl in ipairs(sf and sf:GetChildren() or {}) do
				local ao = pl:IsA("BasePart") and pl:GetAttribute("ActiveOre")
				if ao and e.gatherPrio[ao] and os.clock() > (badPlace[pl] or 0) then
					local p = pl.Position
					if flat(p - at).Magnitude <= R then
						local d = (flat(p - hrp.Position).Magnitude + math.abs(p.Y - hrp.Position.Y) * 2) * 0.25
						if not bd or d < bd then best, bd, kind = pl, d, "place" end
					end
				end
			end
		end
		return best, kind
	end

	-- nothing picked is up: the cheapest ore of ANY kind in the circle (Coal 21 HP, Iron 40): breaking it makes that
	-- spawn place roll a new ore (a Crystal 5 % of the time). Waiting never rolls anything
	local function rerollOre(at)
		if not MC then return nil end
		local _, hrp = char()
		if not hrp then return nil end
		local best, bs
		for _, o in ipairs(CS:GetTagged(MC.TAG)) do
			if not bad[o] and not o:GetAttribute(MC.BROKEN_ATTR) then
				local ok, p = pcall(function() return o:GetPivot().Position end)
				if ok and flat(p - at).Magnitude <= e.gatherR then
					local hp = tonumber(o:GetAttribute("Health")) or oreHp(oreKind(o))
					local score = flat(p - hrp.Position).Magnitude + hp * 0.3
					if not bs or score < bs then best, bs = o, score end
				end
			end
		end
		return best
	end

	-- picked ores / trees inside the circle that are broken / felled right now (they come back: Iron in 14 s)
	local function regrowing(at)
		local n = 0
		if next(e.gatherOres) and MC then
			for _, o in ipairs(CS:GetTagged(MC.TAG)) do
				if e.gatherOres[oreKind(o)] and o:GetAttribute(MC.BROKEN_ATTR) then
					local ok, p = pcall(function() return o:GetPivot().Position end)
					if ok and flat(p - at).Magnitude <= e.gatherR then n += 1 end
				end
			end
		end
		if next(e.gatherTrees) and TC then
			for _, t in ipairs(CS:GetTagged("ChoppableTree")) do
				if e.gatherTrees[treeKind(t)] and t:GetAttribute("_Felled") and flat(trunkPos(t) - at).Magnitude <= e.gatherR then n += 1 end
			end
		end
		return n
	end
	-- nothing here: the richest group of picked nodes within gatherFarMax of us (count within 60 studs, minus distance)
	local function bestCluster()
		local _, hrp = char()
		if not hrp then return nil end
		local pts = {}
		if next(e.gatherOres) and MC then
			for _, o in ipairs(CS:GetTagged(MC.TAG)) do
				if e.gatherOres[oreKind(o)] and not bad[o] and not o:GetAttribute(MC.BROKEN_ATTR) then
					local ok, p = pcall(function() return o:GetPivot().Position end)
					if ok then pts[#pts + 1] = {n = o, p = p, k = "ore"} end
				end
			end
		end
		if next(e.gatherTrees) and TC then
			for _, t in ipairs(CS:GetTagged("ChoppableTree")) do
				if e.gatherTrees[treeKind(t)] and not bad[t] and not t:GetAttribute("_Felled") and not CS:HasTag(t, "NoChopTree")
					and not t:GetAttribute("ChopInTown") then
					pts[#pts + 1] = {n = t, p = trunkPos(t), k = "tree"}
				end
			end
		end
		local best, bs, bn
		for _, a in ipairs(pts) do
			local d = flat(a.p - hrp.Position).Magnitude
			if d <= e.gatherFarMax then
				local cnt = 0
				for _, b in ipairs(pts) do if flat(b.p - a.p).Magnitude <= 60 then cnt += 1 end end
				local score = cnt * 120 - d
				if not bs or score > bs then best, bs, bn = a, score, cnt end
			end
		end
		return best, bn
	end

	local function chop(t)
		local tool = bestTool("axe")
		if not tool then say("ไม่มีขวานในกระเป๋า (Basic Axe ดรอปจาก Sheep)"); task.wait(2) return end
		local p = trunkPos(t)
		local _, hrp = char()
		local away = flat(hrp.Position - p)
		away = away.Magnitude > 0.1 and away.Unit or Vector3.new(1, 0, 0)
		local g = p + away * 3.6
		say(("เดินไปตัด %s"):format(treeKind(t)))
		-- the trunk centre is ~11 studs up a tall pine: stand at our own height
		if not walk(Vector3.new(g.X, hrp.Position.Y, g.Z), 2.5, 60) then
			if not paused() and not (st.defend and mobAlive(st.defend)) then bad[t] = true end
			return
		end
		if not handOk(tool) then return end
		local before, t0 = t:GetAttribute("_ChopsLeft"), os.clock()
		say(("ตัด %s ด้วย %s"):format(treeKind(t), tool.id))
		while not t:GetAttribute("_Felled") and t.Parent and os.clock() - t0 < 12 do
			if interrupted() then return end
			local _, h = char()
			if h and flat(p - h.Position).Magnitude > 12 then return end
			if h then face(h, p) end
			if not handOk(tool) then return end
			local held = holding()
			pcall(function() held:Activate() end)
			task.wait(0.35)
		end
		if not t:GetAttribute("_Felled") then
			if t:GetAttribute("_ChopsLeft") == before then bad[t] = true end
			return
		end
		G.fells += 1
		task.wait(1.6)   -- logs / fruit pop out and roll along the fallen trunk
		pickup(p, 45)
	end

	local function mine(o)
		local tool = bestTool("pick")
		if not tool then say("ไม่มีอีเต้อในกระเป๋า (คราฟ Wooden Pickaxe: ไม้ 25 ที่ถ้ำคราฟ)"); task.wait(2) return end
		local op = o:GetPivot().Position
		local _, hrp = char()
		-- 1) walk up to the ore. 2) only THEN take the game's miner stance (MiningStanceCFrame): it only nudges from
		-- where we stand (asked from 90 studs away it answered "right here" -> mine/walk loop forever).
		-- The client counts a swing only when the ore surface is within CLIENT_MINE_DISTANCE (3.15) of MiningOrigin.
		local cp0 = MC.ClosestPoint(o, hrp.Position)
		local away = flat(hrp.Position - cp0)
		away = away.Magnitude > 0.1 and away.Unit or Vector3.new(1, 0, 0)
		say(("เดินไปขุด %s"):format(oreKind(o)))
		if not walk(cp0 + away * 2.2, 1.6, 60) then
			if not paused() and not (st.defend and mobAlive(st.defend)) then bad[o] = true end
			return
		end
		local _, hrp2 = char()
		if not hrp2 then return end
		local okS, cf = pcall(MC.MiningStanceCFrame, o, hrp2)
		if not okS or typeof(cf) ~= "CFrame" then cf = hrp2.CFrame end
		local function surf()
			local _, hh = char()
			if not hh then return math.huge end
			local org = MC.MiningOrigin(hh.Position)
			return (MC.ClosestPoint(o, org) - org).Magnitude
		end
		local function settle()
			local c2, hh = char()
			if not hh then return end
			local ok2, cf2 = pcall(MC.MiningStanceCFrame, o, hh)
			if ok2 and typeof(cf2) == "CFrame" then
				cf = cf2
				-- last step onto the stance: a hop of a few studs passes the server's movement check
				if surf() > 2.9 and (cf.Position - hh.Position).Magnitude < 6 then pcall(function() c2:PivotTo(cf) end) end
			end
		end
		if not handOk(tool) then say("ถืออีเต้อไม่ได้ → ลองใหม่"); task.wait(0.5) return end
		settle()   -- once: a PivotTo every swing (old loop) restarted the swing before it landed
		local h0, t0 = o:GetAttribute("Health"), os.clock()
		local lastHp, lastHit, nudged = h0, os.clock(), false
		say(("ขุด %s ด้วย %s"):format(oreKind(o), tool.id))
		while o.Parent and not o:GetAttribute(MC.BROKEN_ATTR) and os.clock() - t0 < 180 do
			if interrupted() then return end
			local sd = surf()
			if sd > 8 then return end   -- something pulled us away (boss / player): don't swing at air
			local c3, h, hm = char()
			if not h then return end
			local contact = MC.ClosestPoint(o, MC.MiningOrigin(h.Position))
			if sd > 3.05 then
				-- a little short of the client's 3.15 reach: step in, no teleport
				local dir = flat(contact - h.Position)
				if dir.Magnitude > 0.1 then moveTo(h.Position + dir.Unit * math.min(sd - 2.2, 2), true) end
				task.wait(0.25)
				stopMove()
			end
			-- face the ore straight away (snap like the quest runner that mined 14 iron), smooth step keeps it
			local want = flat(contact - h.Position)
			if want.Magnitude > 0.1 then
				if h.CFrame.LookVector:Dot(want.Unit) < 0.95 then h.CFrame = CFrame.lookAt(h.Position, h.Position + want) end
				face(h, contact)
			end
			if popupUp() then
				lastHit = os.clock()
				say("รอปิดหน้ารางวัล (กดตีไม่ได้ตอนหน้านี้ขึ้น)")
				task.wait(0.5)
				continue
			end
			-- never Activate() anything but the pickaxe (the dragon summon item would call the mount)
			if not handOk(tool) then return end
			local held = holding()
			pcall(function() held:Activate() end)
			task.wait(0.35)
			local hp = o:GetAttribute("Health")
			if hp ~= lastHp then
				lastHp, lastHit = hp, os.clock()
				say(("ขุด %s ด้วย %s · เลือด %s/%s"):format(oreKind(o), tool.id, tostring(hp), tostring(h0)))
			end
			if os.clock() - lastHit > 5 then
				if nudged then break end
				-- 5 s without a dent: re-approach from the game's stance once more
				nudged, lastHit = true, os.clock()
				settle()
			end
		end
		if o.Parent and not o:GetAttribute(MC.BROKEN_ATTR) then
			if o:GetAttribute("Health") == h0 then G.noDent = (G.noDent or 0) + 1 end
			if (G.noDent or 0) >= 2 then
				-- two ores in a row without a dent: re-draw the pickaxe the server way before blaming the ores
				G.noDent = 0
				local d = invData()
				local hs = d and d.Equipped and d.Equipped.Held
				if hs then pcall(function() InvRemotes.UnequipRequest:FireServer(hs) end) task.wait(0.3) end
				pcall(function() InvRemotes.EquipRequest:FireServer(tool.serial) end)
				task.wait(0.5)
				handAt = 0
				log(("Gather: ขุดไม่เข้า 2 ก้อนติด → ใส่อีเต้อใหม่ผ่านเซิร์ฟเวอร์ (held=%s)"):format(tostring(hs)))
			elseif o:GetAttribute("Health") == h0 or os.clock() - lastHit > 5 then
				bad[o] = true
			end
			log(("Gather: ขุด %s ไม่เข้า (เลือด %s → %s)"):format(oreKind(o), tostring(h0), tostring(o:GetAttribute("Health"))))
			return
		end
		G.noDent = 0
		G.mined += 1
		task.wait(0.3)
		quickPick(op)
	end

	-- ---------------- auto craft: picked recipes are crafted at the nearest crafting station once we can afford them
	local CC
	pcall(function() CC = require(RS.Crafting_Engine.CraftingConfig) end)
	local function have(id)
		local d = invData()
		local n = 0
		for _, cat in pairs(d and d.Inventory or {}) do
			if type(cat) == "table" then
				for _, it in pairs(cat) do
					if type(it) == "table" and it.Id == id then n += tonumber(it.Count) or 1 end
				end
			end
		end
		return n
	end
	G.have = have
	local function affordable(rid)
		local r = CC and CC.Recipes[rid]
		if not r then return false end
		for id, n in pairs(r.Cost or {}) do if have(id) < n then return false end end
		return true
	end
	local function station()
		local _, hrp = char()
		local best, bd
		local lm = RS.Map_Engine:FindFirstChild("Landmarks")
		for _, v in ipairs(lm and lm:GetChildren() or {}) do
			if v:IsA("Vector3Value") and v:GetAttribute("Id") == "Crafting" and hrp then
				local d = (v.Value - hrp.Position).Magnitude
				if not bd or d < bd then best, bd = v.Value, d end
			end
		end
		return best
	end
	local CraftRemote
	pcall(function() CraftRemote = RS.Crafting_Engine.Remotes.CraftRequest end)
	local function craftStep()
		if not (CC and CraftRemote) then return false end
		for rid in pairs(e.craftGoals) do
			local r = CC.Recipes[rid]
			if not r then e.craftGoals[rid] = nil; sv()
			elseif have(r.Output) > 0 then
				e.craftGoals[rid] = nil; sv()
				log(("คราฟ: มี %s อยู่แล้ว → เอาออกจากรายการ"):format(r.Output))
			elseif affordable(rid) then
				local pos = station()
				if not pos then return false end
				if os.clock() < (G.craftOffUntil or 0) then return false end
				local _, hrp = char()
				if hrp and (pos - hrp.Position).Magnitude > 9 then
					say(("ของครบ → ไปโต๊ะคราฟ (%s)"):format(r.Output))
					if (pos - hrp.Position).Magnitude > 150 then
						local warped = false
						local tw0 = os.clock()
						while st.tryWarp and os.clock() - tw0 < 12 and not interrupted() do
							stopMove()
							local ok, r2 = pcall(st.tryWarp, pos)
							if ok and r2 then warped = true break end
							say(("ของครบ → รอวาร์ปไปโต๊ะคราฟ (%s)"):format(r.Output))
							task.wait(1)
						end
						local _, h2 = char()
						if not warped or not h2 or (pos - h2.Position).Magnitude > 150 then
							G.craftOffUntil = os.clock() + 300
							log(("Gather: วาร์ปไปโต๊ะคราฟไม่ได้ (%s) → ขุดต่อ แล้วลองใหม่ใน 5 นาที"):format(r.Output))
							return false
						end
					end
					if not walk(pos, 5, 120) then
						G.craftFails = (G.craftFails or 0) + 1
						if G.craftFails >= 2 then
							G.craftFails, G.craftOffUntil = 0, os.clock() + 300
							log(("Gather: ไปโต๊ะคราฟไม่ถึง 2 รอบ (%s) → กลับไปขุดก่อน 5 นาที"):format(r.Output))
						end
					else
						G.craftFails = 0
					end
					return true
				end
				local before = have(r.Output)
				pcall(function() CraftRemote:FireServer(rid) end)
				for _ = 1, 20 do
					task.wait(0.2)
					if have(r.Output) > before then break end
				end
				if have(r.Output) > before then
					log(("คราฟ %s สำเร็จ!"):format(r.Output))
					e.craftGoals[rid] = nil; sv()
				else
					log(("คราฟ %s ไม่สำเร็จ (ลองใหม่ทีหลัง)"):format(r.Output))
					task.wait(5)
				end
				return true
			end
		end
		return false
	end

	local lastSweep, wasOn = 0, false
	local function release() if st.extBusy == "gather" then st.extBusy = nil end end
	local function step()
		if not e.gather then
			if wasOn then wasOn = false; if st.extBusy == "gather" then st.extBusy = nil; stopMove() end; giveBack() end
			G.status = "ปิดอยู่"
			return
		end
		wasOn = true
		if st.defend and not mobAlive(st.defend) then st.defend = nil end
		-- whenever something else takes over, hand the fighting weapon back first (we fought King Chicken with a pickaxe)
		if e.farm then release(); giveBack(); G.status = "พัก: Auto Farm เปิดอยู่ (ปิด Auto Farm ก่อน ถึงจะเก็บของ)" return end
		if st.bossActive or manual() or st.defend then
			release()
			giveBack()
			G.status = st.bossActive and "พัก: ไปตีบอสก่อน" or st.defend and "พัก: สู้มอนที่เข้ามาตี" or "พัก: คุณบังคับเดินเอง"
			return
		end
		if not next(e.gatherTrees) and not next(e.gatherOres) then release(); G.status = "ยังไม่ได้เลือกต้นไม้หรือแร่" return end
		if st.extBusy and st.extBusy ~= "gather" then G.status = "พัก: สคริปต์อื่นกำลังคุมตัวละคร" return end
		st.extBusy = "gather"
		local at = center()
		if not at or interrupted() then return end
		if next(e.craftGoals) and craftStep() then return end
		if os.clock() - lastSweep > 15 then
			lastSweep = os.clock()
			local _, hrp = char()
			if hrp then pickup(hrp.Position, 60) end
		end
		do
			local _, hrp = char()
			if hrp and e.gatherAt and (flat(hrp.Position - at).Magnitude > e.gatherR + 30 or math.abs(hrp.Position.Y - at.Y) > 60)
				and os.clock() > (G.backOffUntil or 0) then
				local d0 = (hrp.Position - at).Magnitude
				if travelBack(at) then
					G.backFails = 0
					log(("Gather: กลับถึงจุดเก็บแล้ว (จากระยะ %.0f stud)"):format(d0))
				elseif not interrupted() then
					G.backFails = (G.backFails or 0) + 1
					log(("Gather: กลับจุดเก็บไม่ถึง (ครั้งที่ %d · ห่าง %.0f stud)"):format(G.backFails, d0))
					if G.backFails >= 3 then G.backFails, G.backOffUntil = 0, os.clock() + 30 end
				end
				return
			end
		end
		local node, kind = nextNode(at)
		if not node and e.gatherReroll and next(e.gatherOres) then
			local o = rerollOre(at)
			if o then
				say(("ยังไม่มี %s เกิด → ขุด %s ให้จุดเกิดสุ่มใหม่"):format(
					(function() local t = {} for k in pairs(e.gatherPrio) do t[#t + 1] = k end if #t == 0 then for k in pairs(e.gatherOres) do t[#t + 1] = k end end return table.concat(t, "/") end)(),
					oreKind(o)))
				mine(o)
				return
			end
		end
		if not node then
			-- broken ones in the circle come back soon: wait here instead of walking off
			local back = regrowing(at)
			if back > 0 then
				local _, hrp = char()
				if hrp and flat(hrp.Position - at).Magnitude > e.gatherR then walk(at, 8, 60) else stopMove() end
				say(("ในรัศมีหมดชั่วคราว · รอเกิดใหม่ %d ก้อน/ต้น"):format(back))
				task.wait(1)
				return
			end
			if e.gatherFar then
				local cl, cnt = bestCluster()
				if cl then
					setCenter(cl.p)
					log(("Gather: ในรัศมีไม่มีเลย → ย้ายไปจุดที่มี %d ก้อน/ต้น (ห่าง %.0f stud)"):format(cnt, flat(cl.p - at).Magnitude))
					node, kind = cl.n, cl.k
				end
			end
		end
		if not node then
			local _, hrp = char()
			if hrp and flat(hrp.Position - at).Magnitude > 15 then
				say(("ไม่มีของให้เก็บใกล้ตัว · เดินกลับจุดเก็บ (%.0f stud)"):format(flat(hrp.Position - at).Magnitude))
				walk(at, 6, 90)
			else
				stopMove()
				say(("ไม่มีของที่เลือกในรัศมี %d และในระยะย้ายจุด %d stud · รออยู่ที่นี่"):format(e.gatherR, e.gatherFarMax))
				task.wait(1)
			end
			return
		end
		if kind == "place" then
			say(("ไปหา %s ที่เกิดอยู่ (ยังมองไม่เห็น) · %.0f stud"):format(tostring(node:GetAttribute("ActiveOre")),
				(function() local _, h = char() return h and flat(node.Position - h.Position).Magnitude or 0 end)()))
			local _, h = char()
			-- close enough to stream it in: the next pass sees the real ore and mines it
			if h and flat(node.Position - h.Position).Magnitude < 25 then badPlace[node] = os.clock() + 20 return end
			if not walk(node.Position, 20, 90) then badPlace[node] = os.clock() + 60 end
			return
		end
		if kind == "tree" then chop(node) else mine(node) end
	end
	task.spawn(function()
		while alive() do
			local ok, err = pcall(step)
			if not ok then log("Gather error: " .. tostring(err)); task.wait(2) end
			task.wait(0.15)
		end
		pcall(giveBack)
		release()
	end)

	-- ---------------- UI
	local GatherTab = TG:Tab({Name = "Gather", Image = "rbxassetid://10723346959"})
	local GL = GatherTab:Section({Side = "Left"})
	GL:Header({Text = "Auto Gathering"})
	GL:Toggle({Name = "Auto Gather (ตัดไม้ · ขุดแร่ · เก็บของที่ดรอป)", Default = e.gather == true, Callback = function(v)
		e.gather = v
		-- turning it on = gather around where you stand now
		if v then
			local _, hrp = char()
			if hrp then setCenter(hrp.Position) end
		end
		sv()
	end}, "PLGather")
	GL:Label({Text = "ทำงานตอนปิด Auto Farm · เปิด Auto Boss คู่ได้ (บอสเกิด = ไปตีก่อน แล้วกลับมาเก็บต่อ)"})
	local treeOpts = {}
	for n in pairs(TC and TC.CHOPPABLE_NAMES or {}) do treeOpts[#treeOpts + 1] = n end
	table.sort(treeOpts)
	GL:Dropdown({Name = "ต้นไม้ที่จะตัด", Multi = true, Required = false, Options = treeOpts,
		Default = (function() local d = {} for k in pairs(e.gatherTrees) do d[#d + 1] = k end return d end)(),
		Callback = function(v) e.gatherTrees = pickSet(v); sv() end}, "PLGatherTrees")
	GL:Label({Text = "Pine / Tall Pine = Wood · Jungle tree = Jungle Wood · Banana tree = Jungle Wood + กล้วย · Palm Tree = มะพร้าว"})
	-- The game has no "minimum pickaxe" rule: any pickaxe hits any ore, damage vs the ore's HP decides how many swings.
	-- Each option shows the ore's HP and the cheapest pickaxe that breaks it in <= 15 swings (~5 s).
	local picks = {}
	for n, w in pairs(WDefs or {}) do
		if type(w) == "table" and w.Type == "Pickaxe" then picks[#picks + 1] = {name = n, dmg = tonumber(w.Damage) or 1} end
	end
	table.sort(picks, function(a, b) return a.dmg < b.dmg end)
	local function suggest(n)
		local hp = oreHp(n)
		for _, pk in ipairs(picks) do
			if math.ceil(hp / pk.dmg) <= 15 then return pk end
		end
		return picks[#picks]
	end
	local oreOpts, optKey = {}, {}
	local names = {}
	for n in pairs(MC and MC.ORE_SPECS or {}) do names[#names + 1] = n end
	table.sort(names, function(a, b)
		if oreHp(a) ~= oreHp(b) then return oreHp(a) < oreHp(b) end
		return a < b
	end)
	for _, n in ipairs(names) do
		local pk = suggest(n)
		local lab = ("%s · HP %d · %s+"):format(n, oreHp(n), pk and (pk.name:gsub(" Pickaxe", "")) or "?")
		oreOpts[#oreOpts + 1] = lab
		optKey[lab] = n
		optKey[n] = lab
	end
	GL:Dropdown({Name = "แร่ที่จะขุด (HP แร่ · อีเต้อขั้นต่ำที่แนะนำ)", Multi = true, Required = false, Search = true, Options = oreOpts,
		Default = (function() local d = {} for k in pairs(e.gatherOres) do d[#d + 1] = optKey[k] or k end return d end)(),
		Callback = function(v)
			local m = {}
			for lab in pairs(pickSet(v)) do m[optKey[lab] or lab] = true end
			e.gatherOres = m; sv()
		end}, "PLGatherOres")
	GL:Label({Text = "อีเต้อทุกอันขุดได้ทุกแร่ ต่างกันที่จำนวนที\nดาเมจ: Wooden 7 · Iron 12 · Gold 20 · Diamond 30 · Obsidian 45 · Uranium 60 · Titanium 80\n\"ขั้นต่ำแนะนำ\" = อันถูกสุดที่ขุดแตกภายใน 15 ที"})
	GL:Dropdown({Name = "แร่ที่ไปขุดก่อน (เจอเมื่อไหร่ไปก่อน)", Multi = true, Required = false, Search = true, Options = names,
		Default = (function() local d = {} for k in pairs(e.gatherPrio) do d[#d + 1] = k end return d end)(),
		Callback = function(v) e.gatherPrio = pickSet(v); sv() end}, "PLGatherPrio")
	local recipeOpts, recipeKey = {}, {}
	pcall(function()
		for rid, r in pairs(require(RS.Crafting_Engine.CraftingConfig).Recipes) do
			local cost = {}
			for id, n in pairs(r.Cost or {}) do cost[#cost + 1] = ("%s %d"):format(id, n) end
			table.sort(cost)
			local lab = ("%s ← %s"):format(tostring(r.Output), table.concat(cost, " + "))
			recipeOpts[#recipeOpts + 1] = lab
			recipeKey[lab] = rid
			recipeKey[rid] = lab
		end
		table.sort(recipeOpts)
	end)
	GL:Dropdown({Name = "คราฟอัตโนมัติเมื่อของครบ (ไปโต๊ะคราฟเอง)", Multi = true, Required = false, Search = true, Options = recipeOpts,
		Default = (function() local d = {} for k in pairs(e.craftGoals) do d[#d + 1] = recipeKey[k] or k end return d end)(),
		Callback = function(v)
			local m = {}
			for lab in pairs(pickSet(v)) do if recipeKey[lab] then m[recipeKey[lab]] = true end end
			e.craftGoals = m; sv()
		end}, "PLCraftGoals")
	GL:Slider({Name = "รัศมีรอบจุดเก็บ (stud)", Default = e.gatherR, Minimum = 30, Maximum = 600, DisplayMethod = "Round", Precision = 0,
		Callback = function(v) e.gatherR = v; sv() end}, "PLGatherR")
	GL:Button({Name = "ตั้งจุดเก็บ = ตรงที่ยืนอยู่", Callback = function()
		local _, hrp = char()
		if hrp then setCenter(hrp.Position); log("ตั้งจุดเก็บของตรงนี้") end
	end})
	GL:Toggle({Name = "ในรัศมีไม่มีเลย → ย้ายไปจุดที่มีเยอะสุด (ถ้าแค่หมดชั่วคราว = รอเกิด)", Default = e.gatherFar, Callback = function(v) e.gatherFar = v; sv() end}, "PLGatherFar")
	GL:Slider({Name = "└ ย้ายจุดได้ไกลสุด (stud)", Default = e.gatherFarMax, Minimum = 100, Maximum = 1500, DisplayMethod = "Round", Precision = 0,
		Callback = function(v) e.gatherFarMax = v; sv() end}, "PLGatherFarMax")
	GL:Toggle({Name = "ระหว่างรอแร่ที่เลือก ขุดแร่ก้อนเล็กให้จุดเกิดสุ่มใหม่", Default = e.gatherReroll, Callback = function(v) e.gatherReroll = v; sv() end}, "PLGatherReroll")
	GL:Toggle({Name = "เก็บของที่ดรอป (ไม้ · แร่ · ผลไม้)", Default = e.gatherPick, Callback = function(v) e.gatherPick = v; sv() end}, "PLGatherPick")
	GL:Toggle({Name = "Teleport ไปหาแร่/ต้นไม้ (วาร์ปตรงทีละ ≤26 stud ตามที่เซิร์ฟยอม · โดนดึงกลับ = เดินแทน)", Default = e.gatherTp, Callback = function(v) e.gatherTp = v; sv() end}, "PLGatherTp")
	GL:Toggle({Name = "สู้กลับมอนที่เข้ามาตีระหว่างเก็บ", Default = e.gatherDefend, Callback = function(v) e.gatherDefend = v; sv() end}, "PLGatherDefend")

	local GR = GatherTab:Section({Side = "Right"})
	GR:Header({Text = "สถานะ"})
	local gLbl = GR:Label({Text = "-"})
	GR:Header({Text = "เครื่องมือที่จะใช้"})
	local tLbl = GR:Label({Text = "-"})
	task.spawn(function()
		while alive() do
			pcall(function()
				local at = e.gatherAt
				-- what the picked recipes still need
				local need = {}
				if CC then
					local sum = {}
					for rid in pairs(e.craftGoals) do
						local r = CC.Recipes[rid]
						for id, n in pairs(r and r.Cost or {}) do sum[id] = (sum[id] or 0) + n end
					end
					for id, n in pairs(sum) do need[#need + 1] = ("%s %d/%d"):format(id, have(id), n) end
					table.sort(need)
				end
				gLbl:UpdateName(("%s\nตัดไป %d ต้น · ขุดไป %d ก้อน · เก็บของ %d ชิ้น\nจุดเก็บ: %s · รัศมี %d%s"):format(G.status, G.fells, G.mined, G.picked,
					type(at) == "table" and ("%d, %d, %d"):format(at[1], at[2], at[3]) or "ยังไม่ตั้ง (ใช้ตรงที่ยืนตอนเปิด)", e.gatherR,
					#need > 0 and ("\nของที่ต้องใช้คราฟ: " .. table.concat(need, " · ")) or ""))
				local ax, pk = bestTool("axe"), bestTool("pick")
				local hits = {}
				local dmg = pk and WDefs and WDefs[pk.id] and tonumber(WDefs[pk.id].Damage)
				if dmg and dmg > 0 then
					local sel = {}
					for n in pairs(e.gatherOres) do sel[#sel + 1] = n end
					table.sort(sel, function(a, b) return oreHp(a) < oreHp(b) end)
					for _, n in ipairs(sel) do hits[#hits + 1] = ("%s %d ที"):format(n, math.ceil(oreHp(n) / dmg)) end
				end
				tLbl:UpdateName(("ขวาน: %s\nอีเต้อ: %s%s\n(เลือกอันที่แรงสุดในกระเป๋าเอง · เสร็จแล้วคืนอาวุธเดิมให้)"):format(ax and ax.id or "ไม่มี",
					pk and pk.id or "ไม่มี", #hits > 0 and ("\nต่อก้อน (ก่อนอัปแรงก์): " .. table.concat(hits, " · ")) or ""))
			end)
			task.wait(1)
		end
	end)
end)()

-- ------------------------------------------------------------------ Auto Tower (Competition Tower, DockTown)
-- How the game runs it (read from Tower_Client + tested on floors 1-2, 2026-11-27):
--  * Tower_Engine.Remotes.Act:InvokeServer("start", best + 1) next to the door (TowerPrompt on the TeleportPad,
--    DockTown) -> Push "trip" -> TeleportService to a private server of the SAME place: cp_boot / the loader run
--    this script again there, the config file carries e.towerAuto over.
--  * In there: player attrs TowerRun (id per floor) / TowerState (intro, fight, won, lost) / TowerFloor / TowerWave /
--    TowerWaves / TowerEnemies / TowerEndsAt (server epoch, 180 s per floor). The floor's mobs are ordinary
--    Animal_Live mobs (Aggressors AND Passives) with _TowerRun = TowerRun -> st.tw switches the farm loop over to them.
--  * Act("ready") skips the 10 s intro countdown.
--  * Floor over: Dungeons_Engine.Remotes.Result ("state", {key = "Tower", state = "open", outcome = "victory" /
--    "defeat", session}) -> Choice:FireServer("again", session) = NEXT FLOOR after a win / the same floor again after
--    a loss, "home" = back to the door in a public server.
;(function()
	local TE = RS:FindFirstChild("Tower_Engine")
	local Act = TE and TE:FindFirstChild("Remotes") and TE.Remotes:FindFirstChild("Act")
	if not Act then return end
	local Choice, Result
	pcall(function() Choice = RS.Dungeons_Engine.Remotes.Choice; Result = RS.Dungeons_Engine.Remotes.Result end)
	if e.towerAuto == nil then e.towerAuto = false end
	if type(e.towerStop) ~= "number" then e.towerStop = 0 end     -- 0 = climb as high as we can
	if type(e.towerTries) ~= "number" then e.towerTries = 3 end   -- losses in a row on one floor before going home
	if type(e.towerRest) ~= "number" then e.towerRest = 30 end    -- minutes before trying that floor again
	if e.towerClaim == nil then e.towerClaim = true end
	if e.towerTp == nil then e.towerTp = true end
	if e.dungeonAuto == nil then e.dungeonAuto = false end
	if e.dungeonAgain == nil then e.dungeonAgain = true end
	if e.tpDodge == nil then e.tpDodge = true end
	if e.dungeonGreed == nil then e.dungeonGreed = true end
	if type(e.dungeonGreedMax) ~= "number" then e.dungeonGreedMax = 1 end
	if e.dungeonGreedSafe == nil then e.dungeonGreedSafe = true end
	if e.dungeonHarpoon == nil then e.dungeonHarpoon = true end
	if e.instSkill == nil then e.instSkill = true end
	if type(e.instHealAt) ~= "number" then e.instHealAt = 60 end
	-- where the player stood when "start" worked (the prompt itself sits 7 studs further in, at 1314, 192.75, -84)
	local DOOR = Vector3.new(1307.5, 186.3, -85)
	local function towerNow() return plr:GetAttribute("TowerRun") ~= nil or plr:GetAttribute("TowerState") ~= nil end
	local SAVANNA_PLACE = 100269907687811
	local DG_PROFILES = {
		Savanna = {key = "Savanna", name = "Iron Kraal", engine = "SavannaDungeon_Engine", chain = "SavannaDungeon_Chain",
			markers = "SD_Markers", minLevel = 340, seal = Vector3.new(24513.9, 213.5, 525),
			gate = function() return workspace.Worlds.Savanna.IronKraalGate end,
			sealPart = function(g) return g:FindFirstChild("Seal") end},
		Volcano = {key = "Volcano", name = "Dragon's Hoard", engine = "VolcanoDungeon_Engine", chain = "VolcanoDungeon_Chain",
			markers = "VD_Markers", minLevel = 300, seal = Vector3.new(195.2, 168.8, -3672.7),
			gate = function() return workspace.Volcano.Assets.DungeonEntrance.DragonSeal end,
			sealPart = function(g) return g:FindFirstChild("Seal") end},
	}
	-- by the dungeon's engine in ReplicatedStorage: the gate models stream out when we're far away (Worlds.Savanna sits
	-- at x 24000 - checked from the volcano it "wasn't there" and the auto pick fell back to Dragon's Hoard)
	local function hasDG(key)
		if key == "Savanna" then
			return game.PlaceId == SAVANNA_PLACE or RS:FindFirstChild("SavannaDungeon_Engine") ~= nil
		end
		return game.PlaceId ~= SAVANNA_PLACE and RS:FindFirstChild("VolcanoDungeon_Engine") ~= nil
	end
	if type(e.dungeonPick) ~= "string" then e.dungeonPick = "auto" end
	local function pickDG()
		local pk = e.dungeonPick
		if (pk == "Volcano" or pk == "Savanna") and hasDG(pk) then return pk end
		return hasDG("Savanna") and "Savanna" or "Volcano"
	end
	local DG = {}
	local function applyDG(key)
		if DG.key == key then return end
		table.clear(DG)
		for k, v in pairs(DG_PROFILES[key]) do DG[k] = v end
	end
	applyDG(pickDG())
	st.dungeonProfile = DG
	local function dungeonRun() return plr:GetAttribute("VDRun") or plr:GetAttribute("SDRun") end
	local function srvNow() return towerNow() or dungeonRun() ~= nil or workspace:GetAttribute("DungeonServer") ~= nil end
	st.towerSrvNow = srvNow
	st.towerSrv = srvNow() or nil
	local T = {state = nil, stateAt = -1e9, startAt = -1e9, res = nil, sent = {}, readyRun = nil, endedAt = nil}
	st.towerT = T
	local function ask(...)
		local ok, r = pcall(Act.InvokeServer, Act, ...)
		if ok and type(r) == "table" then return r end
		return {ok = false, why = ok and tostring(r) or "error"}
	end
	-- cached Act("state") ({best, bestEver, level, minLevel, over, ...}); refreshed in the background so the farm loop
	-- never waits on the server
	local function towerState(force)
		if (force or os.clock() - T.stateAt > 30) and not T.asking then
			T.stateAt, T.asking = os.clock(), true
			task.spawn(function()
				local r = ask("state")
				if r.ok and type(r.state) == "table" then T.state = r.state end
				T.asking = false
			end)
		end
		return T.state
	end
	local function paused() return (tonumber(e.towerPause) or 0) > os.time() end
	local function claimPass()
		if not e.towerClaim then return end
		task.spawn(function()
			local r = ask("claimAll")
			if r.ok then log("Tower: รับรางวัล Tower Pass แล้ว") end
		end)
	end
	if Result then
		Result.OnClientEvent:Connect(function(kind, d)
			if not alive() or type(d) ~= "table" then return end
			if kind == "state" and d.key == "Tower" and d.state == "open" and d.session then
				if not (T.res and T.res.session == d.session) then
					T.res = {session = d.session, outcome = d.outcome, at = os.clock(), floor = tonumber(plr:GetAttribute("TowerFloor")) or 0}
				end
			elseif kind == "state" and (d.key == "Volcano" or d.key == "Savanna") and d.state == "open" and d.session then
				if not (T.vres and T.vres.session == d.session) then
					T.vres = {session = d.session, outcome = d.outcome, at = os.clock()}
					log(("Dungeon: จบรอบ (%s)"):format(tostring(d.outcome)))
				end
			elseif kind == "close" and T.res and d.session == T.res.session then
				T.res = nil
			elseif kind == "close" and T.vres and d.session == T.vres.session then
				T.vres = nil
			end
		end)
	end
	-- after a floor: next floor, the same floor again, or home (and rest) -- decided once per session, re-sent until
	-- the game closes the result
	local function decide(r)
		local floor = r.floor
		if r.outcome == "victory" then
			e.towerFail = nil
			if floor % 5 == 0 then claimPass() end
			if e.towerStop > 0 and floor >= e.towerStop then
				log(("Tower: ผ่านชั้น %d ถึงชั้นที่ตั้งไว้แล้ว → กลับเมือง"):format(floor))
				return "home"
			end
			log(("Tower: ผ่านชั้น %d → ชั้นต่อไป"):format(floor))
			return "again"
		end
		local f = e.towerFail
		if type(f) ~= "table" or f.floor ~= floor then f = {floor = floor, n = 0} end
		f.n += 1
		e.towerFail = f
		if f.n >= e.towerTries then
			e.towerPause = os.time() + e.towerRest * 60
			log(("Tower: แพ้ชั้น %d ติดกัน %d ครั้ง → กลับเมือง พัก %d นาทีแล้วค่อยลองใหม่"):format(floor, f.n, e.towerRest))
			return "home"
		end
		log(("Tower: แพ้ชั้น %d (ครั้งที่ %d/%d) → ลองใหม่"):format(floor, f.n, e.towerTries))
		return "again"
	end
	task.spawn(function()
		while alive() do
			task.wait(0.2)
			pcall(function()
				local run = plr:GetAttribute("TowerRun")
				local ts = plr:GetAttribute("TowerState")
				applyDG(plr:GetAttribute("VDRun") and "Volcano" or plr:GetAttribute("SDRun") and "Savanna" or pickDG())
				st.towerSrv = srvNow() or nil
				local fighting = e.towerAuto and run and (ts == "intro" or ts == "fight")
				if fighting then
					if not st.tw or st.tw.run ~= run then
						st.tw = {run = run, floor = tonumber(plr:GetAttribute("TowerFloor")) or 0, at = os.clock()}
						st.target, st.blocker, st.bossLock = nil, nil, nil
						path.wps = nil
						T.res, T.endedAt = nil, nil
						log(("Tower: เริ่มชั้น %d"):format(st.tw.floor))
					end
					-- skip the 10 s countdown once the script is up in the new run
					if ts == "intro" and T.readyRun ~= run and os.clock() - st.tw.at > 0.3 then
						T.readyRun = run
						task.spawn(ask, "ready")
					end
				elseif e.dungeonAuto and dungeonRun() ~= nil then
					local vd = dungeonRun()
					if not st.tw or st.tw.run ~= vd then
						st.tw = {run = vd, kind = "vd", floor = 0, at = os.clock()}
						T.runDeaths0, T.lastRoomMin, T.roomMinHp = st.deaths or 0, 100, 100
						st.target, st.blocker, st.bossLock = nil, nil, nil
						path.wps = nil
						log(("Dungeon: อยู่ใน %s แล้ว"):format(DG.name))
					end
				elseif st.tw then
					st.tw = nil
					st.target = nil
				end
				if st.tw and st.tw.kind == "vd" then T.roomMinHp = math.min(T.roomMinHp or 100, hpPct()) end
				local vr = T.vres
				if e.dungeonAuto and vr and os.clock() - vr.at > 4 then
					local sent = T.sent[vr.session]
					if not sent or os.clock() - sent.at > 6 then
						local choice = sent and sent.choice
						if not choice then
							choice = e.dungeonAgain and "again" or "home"
							local bk = choice == "again" and st.bossDue and st.bossDue()
							local unk = choice == "again" and not bk and st.bossUnknown and st.bossUnknown()
							if bk then
								choice = "home"
								log(("Dungeon: จบรอบ · บอส %s เกิดอยู่ → ออกไปตีบอสก่อน แล้วค่อยกลับมาลงดัน"):format(bk))
							elseif unk then
								choice = "home"
								e.bossUnknownAt = os.time()
								sv()
								log(("Dungeon: จบรอบ · ไม่รู้เวลาเกิดบอส %s → ออกไปเช็คบอสก่อน แล้วค่อยกลับมาลงดัน"):format(unk))
							end
						end
						T.sent[vr.session] = {choice = choice, at = os.clock()}
						if not sent then log(("Dungeon: %s"):format(choice == "again" and "ลงรอบใหม่" or "กลับโลกปกติ")) end
						pcall(function() Choice:FireServer(choice, vr.session) end)
					end
				end
				if (e.towerAuto and (st.towerSrv or st.towerTrip)) or (e.dungeonAuto and (st.towerSrv or st.dungeonTrip)) then
					st.extBusy = "tower"
				elseif st.extBusy == "tower" then
					st.extBusy = nil
				end
				if not (e.towerAuto and run and (ts == "won" or ts == "lost")) then T.endedAt = nil return end
				T.endedAt = T.endedAt or os.clock()
				local r = T.res
				if r then
					if os.clock() - r.at < 0.4 then return end
					if os.clock() - (T.lootAt or -1e9) < 0.8 and os.clock() - r.at < 8 then return end
					local sent = T.sent[r.session]
					if sent and os.clock() - sent.at < 6 then return end
					local choice = sent and sent.choice or decide(r)
					T.sent[r.session] = {choice = choice, at = os.clock()}
					if not sent then sv(); towerState(true) end
					pcall(function() Choice:FireServer(choice, r.session) end)
				elseif os.clock() - T.endedAt > 8 and not T.lateBusy then
					-- the result came before this copy of the script loaded (reload / teleport timing): its session id
					-- "<run>_<n>" (n = results so far in this server) is still in the game's result view
					T.lateBusy = true
					task.spawn(function()
						local session
						pcall(function()
							local pre = run .. "_"
							for _, v in ipairs(getgc(true)) do
								if type(v) == "table" then
									local ss = rawget(v, "session")
									if type(ss) == "string" and ss:sub(1, #pre) == pre and ss:sub(#pre + 1):match("^%d+$") then session = ss break end
								end
							end
						end)
						local outcome = ts == "won" and "victory" or "defeat"
						if session then
							T.res = {session = session, outcome = outcome, at = 0, floor = tonumber(plr:GetAttribute("TowerFloor")) or 0}
						else
							local key = "late:" .. run
							local sent = T.sent[key]
							local choice = sent and sent.choice or decide({outcome = outcome, floor = tonumber(plr:GetAttribute("TowerFloor")) or 0})
							if not sent then T.sent[key] = {choice = choice, at = os.clock()}; sv() end
							for i = 1, 40 do
								if plr:GetAttribute("TowerRun") ~= run or not alive() then break end
								pcall(function() Choice:FireServer(choice, run .. "_" .. i) end)
								task.wait(0.6)
							end
						end
						T.lateBusy = false
						T.endedAt = os.clock()
					end)
				end
			end)
		end
	end)
	-- where the next wave appears: centre of the Mob<n> spawn parts of the arena we're in (Long Hall: 90 studs from the
	-- entrance, walking there after every wave started cost ~5 s a wave)
	st.towerWaitSpot = function(hrp)
		if st.tw and st.tw.kind == "vd" then return st.dungeonGoal and st.dungeonGoal(hrp) end
		local run = st.tw and st.tw.run
		if not run then return nil end
		if T.spotRun == run then return T.spot end
		if os.clock() - (T.spotAt or 0) < 1 then return nil end
		T.spotAt = os.clock()
		local best, bd
		local folder = workspace:FindFirstChild("TowerRuns")
		for _, a in ipairs(folder and folder:GetChildren() or {}) do
			local ok, p = pcall(function() return a:GetPivot().Position end)
			if ok and (not bd or (p - hrp.Position).Magnitude < bd) then best, bd = a, (p - hrp.Position).Magnitude end
		end
		if best and bd < 400 then
			local sum, n = Vector3.zero, 0
			for _, d in ipairs(best:GetDescendants()) do
				if d:IsA("BasePart") and d.Name:match("^Mob%d+$") then sum += d.Position; n += 1 end
			end
			if n > 0 then T.spotRun, T.spot = run, sum / n end
		end
		return T.spot
	end
	-- Short hop to the target (PivotTo, 14-45 studs, only inside the tower). Tested floor 51: six hops of 18-39 studs
	-- ~3.5 s apart, no server snap-back (_ServerMovementRebaseline unchanged), every mob died 2.5 s later = hits land.
	-- One every 1.2 s got us rebaselined (pulled back + ~3 s distrust) on floor 56 -> T.hopGap (3 s). If the server
	-- rebaselines us right after a hop anyway, the rest of that floor is walked.
	local hopRp = RaycastParams.new()
	hopRp.FilterType = Enum.RaycastFilterType.Exclude
	st.towerHop = function(c, hrp, t, tp, dist)
		if not (e.towerTp and st.tw) or os.clock() < (T.hopOffUntil or 0) then return false end
		local now = os.clock()
		local hc = T.hopCheck
		if hc and now > hc.at then
			T.hopCheck = nil
			if c:GetAttribute("_ServerMovementRebaseline") ~= hc.rb then
				T.hopOffUntil = os.clock() + 8
				T.snaps = (T.snaps or 0) + 1
				log("เซิร์ฟดึงตัวกลับหลังวาร์ป → พักวาร์ป 8 วิ")
				return false
			end
		end
		if dist < e.reach - 0.5 or dist > 120 or math.abs(tp.Y - hrp.Position.Y) > 14 then return false end
		local dir = flat(hrp.Position - tp)
		dir = dir.Magnitude > 0.1 and dir.Unit or Vector3.new(1, 0, 0)
		do
			local sum, n = Vector3.zero, 0
			for _, m in ipairs(AnimalLive.Aggressors:GetChildren()) do
				if m ~= t and wanted(m) then
					local mp = mobPos(m)
					if flat(mp - tp).Magnitude < 12 then sum += mp; n += 1 end
				end
			end
			local away = n > 0 and flat(tp - sum / n)
			if away and away.Magnitude > 1 then dir = away.Unit end
		end
		local dest = Vector3.new(tp.X, hrp.Position.Y, tp.Z) + dir * 4
		if st.dangerAt and st.dangerAt(dest) then
			local base = math.atan2(dir.Z, dir.X)
			for _, off in ipairs({180, 90, -90, 135, -135, 45, -45}) do
				local a = base + math.rad(off)
				local sp = Vector3.new(tp.X + math.cos(a) * 4, hrp.Position.Y, tp.Z + math.sin(a) * 4)
				if not st.dangerAt(sp) then dest = sp break end
			end
			-- the boss is mid-attack and every side is in it: wait for it to land (zone hold in the farm loop)
			if st.dragonDanger and st.dragonDanger(dest) then return false end
		end
		return st.hopTo(dest, tp, false)
	end
	-- one teleport, paid from the hop budget (dodges may overdraw a little). Floor must be under the spot.
	st.hopTo = function(dest, look, urgent)
		local c, hrp = char()
		if not hrp then return false end
		local now = os.clock()
		T.budget = math.min(T.budMax or 72, (T.budget or 72) + (now - (T.budAt or now)) * (T.budRate or 30))
		T.budAt = now
		local d = flat(dest - hrp.Position).Magnitude
		if d > 28 then
			dest = hrp.Position + flat(dest - hrp.Position).Unit * 28
			d = 28
		end
		T.recent = T.recent or {}
		local used = 0
		for i = #T.recent, 1, -1 do
			if now - T.recent[i].t > 1.0 then table.remove(T.recent, i) else used += T.recent[i].d end
		end
		local left = 30 - used
		if urgent and d > left and left >= 8 then
			dest = hrp.Position + flat(dest - hrp.Position).Unit * left
			d = left
		end
		if d > left or now - (T.hopAt or 0) < (urgent and 0.25 or 0.7) or T.budget - d < (urgent and -15 or 0) then return false end
		hopRp.FilterDescendantsInstances = {c, AnimalLive}
		local hit = workspace:Raycast(Vector3.new(dest.X, hrp.Position.Y + 4, dest.Z), Vector3.new(0, -16, 0), hopRp)
		if not hit then return false end
		local land = Vector3.new(dest.X, hit.Position.Y + 3, dest.Z)
		T.budget -= d
		T.hopAt = now
		table.insert(T.recent, {t = now, d = d})
		T.hopCheck = {at = now + 1, rb = c:GetAttribute("_ServerMovementRebaseline")}
		T.hops = (T.hops or 0) + 1
		stopMove()
		local lk = look and Vector3.new(look.X, land.Y, look.Z) or (land + hrp.CFrame.LookVector)
		if flat(lk - land).Magnitude < 0.5 then lk = land + hrp.CFrame.LookVector end
		c:PivotTo(CFrame.lookAt(land, lk))
		return true
	end
	-- teleport dodge: 1) lock another of our mobs whose side is safe, 2) another side of this mob (behind first),
	-- 3) the plain escape point. Returns "switch" / "side" / "out" or false.
	st.instDodge = function(hrp, t, tp, fallback)
		local danger = st.dangerAt or function() return false end
		local best, bd, bspot
		for _, f in ipairs({"Aggressors", "Passives"}) do
			local folder = AnimalLive:FindFirstChild(f)
			for _, m in ipairs(folder and folder:GetChildren() or {}) do
				if m ~= t and wanted(m) then
					local mp = mobPos(m)
					local d = flat(mp - hrp.Position).Magnitude
					if d < 45 and math.abs(mp.Y - hrp.Position.Y) < 8 then
						local dir = flat(hrp.Position - mp)
						dir = dir.Magnitude > 0.1 and dir.Unit or Vector3.new(1, 0, 0)
						local spot = Vector3.new(mp.X, hrp.Position.Y, mp.Z) + dir * 4
						if not danger(spot) and (not bd or d < bd) then best, bd, bspot = m, d, spot end
					end
				end
			end
		end
		if best and st.hopTo(bspot, mobPos(best), true) then
			st.target = best
			return "switch"
		end
		if t and tp then
			local cur = flat(hrp.Position - tp)
			local base = cur.Magnitude > 0.1 and math.atan2(cur.Z, cur.X) or 0
			for _, r in ipairs({4.5, 8}) do
				for _, off in ipairs({180, 135, -135, 90, -90}) do
					local a = base + math.rad(off)
					local spot = Vector3.new(tp.X + math.cos(a) * r, hrp.Position.Y, tp.Z + math.sin(a) * r)
					if not danger(spot) and st.hopTo(spot, tp, true) then return "side" end
				end
			end
		end
		if fallback then
			local v = flat(fallback - hrp.Position)
			local fb = v.Magnitude > 58 and (hrp.Position + v.Unit * 58) or fallback
			if st.hopTo(fb, tp, true) then return "out" end
		end
		return false
	end
	-- instant teleport to a spot (dodges inside the tower / dungeon): needs floor under it, max 60 studs. Counts as a
	-- hop for the spacing rule (hops < 3 s apart got us rebaselined = pulled back into the attack)
	st.tpTo = function(pos, look)
		local c, hrp = char()
		if not hrp or flat(pos - hrp.Position).Magnitude > 60 then return false end
		if os.clock() - (T.hopAt or 0) < 0.8 then return false end
		hopRp.FilterDescendantsInstances = {c, AnimalLive}
		local dest = Vector3.new(pos.X, hrp.Position.Y, pos.Z)
		if not workspace:Raycast(dest + Vector3.new(0, 4, 0), Vector3.new(0, -14, 0), hopRp) then return false end
		T.hopAt = os.clock()
		T.tps = (T.tps or 0) + 1
		stopMove()
		local lk = look and Vector3.new(look.X, dest.Y, look.Z) or (dest + hrp.CFrame.LookVector)
		if flat(lk - dest).Magnitude < 0.5 then lk = dest + hrp.CFrame.LookVector end
		c:PivotTo(CFrame.lookAt(dest, lk))
		return true
	end
	-- Dragon's Hoard gate (Volcano): stand on the seal (DragonSeal.Seal, 22x22 at 195, 169, -3673) -> it gathers the
	-- party for 15 s (GateState "gathering", GateEndsAt, GateCount/GateMax 4), the doors open and the server sends us
	-- to a dungeon server (player attr VDRun). Level 300+.
	local SEAL = Vector3.new(195.2, 168.8, -3672.7)
	-- inside: rooms are folders workspace.VolcanoDungeon_Chain.Chain_<n>.<NN_name> (attr VDIndex) laid out along +X,
	-- stairs between them; player attr DungeonRoom = the room we're on. Nothing to hit -> walk to the next room's
	-- VD_Markers.Arrival1 (the game says "Down the stairs" and waits for us there)
	local function roomCentre(r)
		local p
		pcall(function()
			local sh = r:FindFirstChild("Shell")
			local tf = sh and sh:FindFirstChild("Top_flag")
			if tf then p = tf.Position return end
			local mk = r:FindFirstChild("VD_Markers") or r:FindFirstChild("SD_Markers")
			local sum, n = Vector3.zero, 0
			for _, d in ipairs(mk and mk:GetChildren() or {}) do
				if d:IsA("BasePart") and d.Name:match("^Spawn") then sum += d.Position; n += 1 end
			end
			if n > 0 then p = sum / n return end
			local fl = r:FindFirstChild("Floor")
			if fl then p = fl:GetPivot().Position return end
			local b = mk and (mk:FindFirstChild("Boss") or mk:FindFirstChild("Arrival1"))
			if b then p = b.Position end
		end)
		return p
	end
	st.dungeonGoal = function(hrp)
		local room = tonumber(plr:GetAttribute("DungeonRoom")) or 1
		local state = plr:GetAttribute("DungeonState")
		if state == "fight" and T.waveSpot and T.waveRoom == room then return T.waveSpot end
		-- a Greed stand woke up after the clear: take it before moving on
		local g = T.greed
		if g and (g.room ~= room or os.clock() - (g.since or 0) > 25) then
			if g.room == room then log("Dungeon: ไปแท่นความโลภไม่ถึงใน 25 วิ → ข้าม") end
			T.greed, g = nil, nil
		end
		local safe = not e.dungeonGreedSafe or ((T.lastRoomMin or 100) >= 50 and (st.deaths or 0) == (T.runDeaths0 or 0))
		if e.dungeonGreed and g and state ~= "fight" and g.tries < 4 and (tonumber(plr:GetAttribute("VDGreed")) or 0) < e.dungeonGreedMax and safe then
			if flat(g.at - hrp.Position).Magnitude <= 9 then
				if os.clock() - g.tryAt > 2.5 then
					g.tryAt, g.tries = os.clock(), g.tries + 1
					pcall(function() RS.VolcanoDungeon_Engine.Remotes.Request:FireServer("greed") end)
				end
				return nil
			end
			return g.at
		end
		local want = state == "fight" and room or room + 1
		local chain = workspace:FindFirstChild(DG.chain) or workspace:FindFirstChild("VolcanoDungeon_Chain")
		local best, bd
		for _, ch in ipairs(chain and chain:GetChildren() or {}) do
			for _, r in ipairs(ch:GetChildren()) do
				-- room number: VDIndex / SDIndex attr, else the "NN_" in the folder name
				local idx = r:GetAttribute("VDIndex") or r:GetAttribute("SDIndex") or r:GetAttribute("RoomIndex")
					or tonumber(tostring(r.Name):match("^(%d+)_"))
				if idx == want then
					local c = roomCentre(r)
					local d = c and (c - hrp.Position).Magnitude
					if d and (not bd or d < bd) then best, bd = c, d end
				end
			end
		end
		return best
	end
	-- wave spawn spots (Scene "wave" {spots, room}) -> wait where they rise; cleared -> forget
	for _, engName in ipairs({"VolcanoDungeon_Engine", "SavannaDungeon_Engine"}) do pcall(function()
		RS[engName].Remotes.Scene.OnClientEvent:Connect(function(kind, d)
			if not alive() or type(d) ~= "table" then return end
			if kind == "wave" and type(d.spots) == "table" then
				local sum, n = Vector3.zero, 0
				for _, v in pairs(d.spots) do if typeof(v) == "Vector3" then sum += v; n += 1 end end
				if n > 0 then T.waveSpot, T.waveRoom = sum / n, tonumber(d.room) end
			elseif kind == "cleared" or kind == "room" then
				T.waveSpot = nil
			end
			if kind == "room" then T.roomMinHp = 100 elseif kind == "cleared" then T.lastRoomMin = T.roomMinHp or 100 end
			if (kind == "cleared" or kind == "stand") and d.stand ~= false and not d.taken and (d.at or d.model) then
				local at = typeof(d.at) == "Vector3" and d.at or (typeof(d.at) == "CFrame" and d.at.Position)
				if not at and typeof(d.model) == "Instance" then pcall(function() at = d.model:GetPivot().Position end) end
				if at and (kind == "stand" or d.stand) then
					T.greed = {at = at, room = tonumber(d.room) or tonumber(plr:GetAttribute("DungeonRoom")), tries = 0, tryAt = 0, since = os.clock()}
				end
			elseif kind == "stand" and d.taken then
				T.greed = nil
			elseif kind == "greed" then
				T.greed = nil
				log(("Dungeon: เก็บความโลภแล้ว (Greed %s)"):format(tostring(plr:GetAttribute("VDGreed"))))
			end
		end)
	end) end
	st.dungeonLobby = function()
		if not e.dungeonAuto then st.dungeonTrip = nil return false end
		if srvNow() then return false end
		if st.lootHold and os.clock() < st.lootHold.untilT then st.dungeonTrip = nil return false end
		-- "home" after a run lands us on the gate's seal, and the gate pulls everyone within SealRadius 11 into a new run
		-- once its ReturnGrace 10 s + GatherSeconds 15 are up. Boss trips normally warp away in ~20 s; a warp refused for
		-- combat (02:53, a Molten Bull at the gate) left us standing there and we were pulled in without fighting Skullcrab.
		-- So with a boss due: walk off the seal first, then let the boss trip / gate defence take over
		do
			local _, hs = char()
			if hs and e.bossHunt and next(e.bossPick) ~= nil then
				local sealAt = DG.seal
				pcall(function() sealAt = DG.sealPart(DG.gate()).Position end)
				if flat(sealAt - hs.Position).Magnitude < 16 and math.abs(sealAt.Y - hs.Position.Y) < 14
					and (bossTarget(hs) or (st.bossTrip and st.bossTrip(hs))) then
					local away = flat(hs.Position - sealAt)
					away = away.Magnitude > 1 and away.Unit or Vector3.new(1, 0, 0)
					moveTo(sealAt + away * 24)
					st.dungeonTrip = nil
					st.status = "Auto Dungeon: บอสเกิดอยู่ → ลงจากแท่นประตูก่อน ไม่ให้ประตูดึงเข้าดัน"
					if os.clock() - (T.offSealLogAt or 0) > 30 then
						T.offSealLogAt = os.clock()
						log("Dungeon: ยืนบนแท่นประตูแต่บอสเกิดอยู่ → ลงจากแท่นก่อน ไม่ให้ประตูดึงเข้าดัน")
					end
					return true
				end
			end
		end
		do
			local _, hd = char()
			if hd and os.clock() - (st.hurtAt or 0) < 4 and not (st.defend and mobAlive(st.defend)) then
				local best, bd
				local folder = AnimalLive:FindFirstChild("Aggressors")
				for _, m in ipairs(folder and folder:GetChildren() or {}) do
					if mobAlive(m) then
						local okp, pm = pcall(mobPos, m)
						local d = okp and (pm - hd.Position).Magnitude
						if d and d < 30 and (not bd or d < bd) then best, bd = m, d end
					end
				end
				if best then
					st.defend, T.defendAt = best, os.clock()
					log(("Dungeon: โดน %s ตีระหว่างไปประตู → ตีมันก่อน"):format(tostring(best:GetAttribute("Animal"))))
				end
			end
			if st.defend and mobAlive(st.defend) and os.clock() - (T.defendAt or 0) < 25 then
				st.dungeonTrip = nil
				st.status = ("Auto Dungeon: ตี %s ที่เข้ามาตีก่อน แล้วค่อยไปแท่นประตู"):format(tostring(st.defend:GetAttribute("Animal")))
				return false
			end
			if st.defend and T.defendAt then st.defend, T.defendAt = nil, nil end
		end
		do
			local _, hb = char()
			if hb and e.bossHunt and next(e.bossPick) ~= nil and (bossTarget(hb) or (st.bossTrip and st.bossTrip(hb))) then
				if not T.bossFirst then
					T.bossFirst = true
					log("Dungeon: บอสที่เลือกเกิดอยู่ → ไปตีบอสก่อน แล้วค่อยกลับมาลงดัน")
				end
				st.dungeonTrip = nil
				return false
			end
			T.bossFirst = nil
		end
		if (tonumber(plr:GetAttribute("Level")) or 0) < DG.minLevel then return false end
		local _, hrp = char()
		if not hrp then return false end
		local gate, seal = nil, DG.seal
		pcall(function() gate = DG.gate(); seal = DG.sealPart(gate).Position end)
		st.dungeonTrip = true
		st.target, lookAt = nil, nil
		st.bossActive = false
		endCombo()
		local d = flat(seal - hrp.Position).Magnitude
		-- the Iron Kraal gate sits on a ledge ~10 studs above the canyon path (202 -> 213 at 24546, 483): the map has no
		-- walkable way up and the walker paced below it. Close to the gate, below its level and not getting closer for
		-- 4 s -> hop up toward the seal (up first, then across; <= 26 studs a hop, like the gather climb)
		if d > 6 and d < 90 then
			if not T.gateProg or d < T.gateProg.best - 3 then T.gateProg = {best = d, at = os.clock()} end
			if hrp.Position.Y < seal.Y - 4 and os.clock() - T.gateProg.at > 4 and os.clock() - (T.gateHopAt or 0) > 1.2 then
				T.gateHopAt = os.clock()
				local c = plr.Character
				local v = flat(seal - hrp.Position)
				local dest = hrp.Position + v.Unit * math.min(v.Magnitude, 22)
				local rpG = RaycastParams.new()
				rpG.FilterType = Enum.RaycastFilterType.Exclude
				rpG.FilterDescendantsInstances = {c, AnimalLive}
				local hit = workspace:Raycast(Vector3.new(dest.X, seal.Y + 10, dest.Z), Vector3.new(0, -40, 0), rpG)
				local land = hit and hit.Position + Vector3.new(0, 3, 0)
				if land and land.Y > hrp.Position.Y + 2 and (land - hrp.Position).Magnitude <= 26 then
					local up = Vector3.new(hrp.Position.X, land.Y + 1, hrp.Position.Z)
					if not workspace:Raycast(hrp.Position, up - hrp.Position, rpG) and not workspace:Raycast(up, land - up, rpG) then
						stopMove()
						c:PivotTo(CFrame.lookAt(land, land + v.Unit))
						T.gateProg = {best = flat(seal - land).Magnitude, at = os.clock()}
						log(("Auto Dungeon: ขึ้นขั้นหน้าประตู %s (วาร์ปกระโดด %.0f stud)"):format(DG.name, land.Y - hrp.Position.Y))
						return true
					end
				end
			end
		else
			T.gateProg = nil
		end
		if d > 6 then
			if st.tripMove then st.tripMove({pos = seal, kind = "Dungeon", d = d}) else moveTo(seal) end
			st.status = ("Auto Dungeon: ไปแท่นประตู %s · %.0f stud"):format(DG.name, d)
			return true
		end
		stopMove()
		local gs = gate and gate:GetAttribute("GateState") or "?"
		local ends = gate and tonumber(gate:GetAttribute("GateEndsAt"))
		st.status = gs == "gathering" and ends and ("Auto Dungeon: ยืนบนแท่น · ประตูเปิดใน %d วิ (%s/%s คน)"):format(math.max(0, ends - workspace:GetServerTimeNow()),
			tostring(gate:GetAttribute("GateCount")), tostring(gate:GetAttribute("GateMax"))) or ("Auto Dungeon: ยืนบนแท่น · ประตู %s"):format(gs)
		return true
	end
	-- Inferno Dragon (Dragon's Hoard boss): it flies up (_DragAir) and ~14 s later starts a long inhale with a flight plan
	-- (_DragRun "R1;t0,t1,tEnd,centre,r,alt,...") -> the 4 harpoon towers light up (Tower<n>.Lit) for ~12 s. Not shot
	-- down = LongBreath for ~100k. So: as soon as it is airborne walk to the nearest tower's Plate, man it (prompt
	-- "Man Harpoon", server sets GunnerId), then fire through the game's own gun (HarpoonGun._Gun / _fire) with the
	-- lead from HarpoonMath (Center at the bolt's arrival time), only when HarpoonMath.Fly says the bolt hits.
	local HG, HM, HMeta, HBody
	local function hgLoad()
		if HG and HM and HBody then return true end
		pcall(function()
			HG = require(plr.PlayerScripts.VolcanoDungeon_Client.HarpoonGun)
			HM = require(RS.InfernoDragon_Engine.HarpoonMath)
			HMeta = require(RS.InfernoDragon_Engine.Meta)
			HBody = HM.Body(HMeta, (HMeta.TemplateScale or 0.65) / 0.65)
		end)
		return HG ~= nil and HM ~= nil and HBody ~= nil
	end
	local function harpoonShot(run)
		if not hgLoad() then return false end
		local g = HG._Gun and HG._Gun()
		if not (g and g.T and g.T.restFrame) or g.ending or g.done then return false end
		local now = workspace:GetServerTimeNow()
		if now < math.max(g.localReady or 0, tonumber(g.T.model:GetAttribute("ReadyAt")) or 0) - 0.05 then return false end
		local okP, plan = pcall(HM.Decode, run)
		if not okP or not plan then return false end
		local cfg = HMeta.HarpoonGun or {}
		local from = g.T.restFrame.Position
		local speed = cfg.BoltSpeed or 260
		local okC, c = pcall(HM.Center, plan, now, HBody)
		if not okC or typeof(c) ~= "Vector3" then return false end
		local fl = (c - from).Magnitude / speed
		for _ = 1, 8 do
			c = HM.Center(plan, now + fl, HBody)
			fl = (c - from).Magnitude / speed
		end
		local dir = (c - from).Unit
		local okF, res = pcall(HM.Fly, plan, {from = from, dir = dir, speed = speed, t = now, range = cfg.BoltRange or 460},
			HBody, cfg.BoltRadius or 2.5, plan.tEnd, g.wall)
		if okF and type(res) == "table" and res.hit == false then return false end
		g.dir = dir
		HG._fire()
		T.harpoons = (T.harpoons or 0) + 1
		return true
	end
	st.harpoonStep = function()
		if not (st.tw and st.tw.kind == "vd" and e.dungeonHarpoon) then return false end
		local drag
		for _, m in ipairs(AnimalLive.Aggressors:GetChildren()) do
			if m:GetAttribute("Animal") == "Inferno Dragon" and mobAlive(m) and wanted(m) then drag = m break end
		end
		if not drag then return false end
		local run = drag:GetAttribute("_DragRun")
		local planOn = type(run) == "string" and run ~= ""
		if drag:GetAttribute("_DragAir") ~= true and not planOn then return false end
		local _, hrp = char()
		if not hrp then return false end
		local zp = st.zoneEscape and st.zoneEscape(hrp)
		if zp then
			if not (e.tpDodge and st.hopTo(zp, nil, true)) then moveTo(zp, true) end
			st.status = "หลบท่ามังกรระหว่างไปป้อมฉมวก"
			return true
		end
		local room
		pcall(function() room = drag.DungeonRoom.Value end)
		local best, bd, bi
		for i = 1, 4 do
			local tw = room and room:FindFirstChild("Tower" .. i)
			local plate = tw and tw:FindFirstChild("Plate", true)
			if plate and not tw:GetAttribute("Spent") then
				local gid = tonumber(tw:GetAttribute("GunnerId")) or 0
				if gid == 0 or gid == plr.UserId then
					local d = gid == plr.UserId and -1 or flat(plate.Position - hrp.Position).Magnitude
					if not bd or d < bd then best, bd, bi = tw, d, i end
				end
			end
		end
		if not best then return false end
		st.target, lookAt = nil, nil
		endCombo()
		local plate = best:FindFirstChild("Plate", true)
		if (tonumber(best:GetAttribute("GunnerId")) or 0) ~= plr.UserId then
			local d = flat(plate.Position - hrp.Position).Magnitude
			if d > 4 then
				moveTo(Vector3.new(plate.Position.X, plate.Position.Y + 3, plate.Position.Z))
				st.status = ("Dungeon: มังกรบิน → ไปป้อมฉมวก %d · %.0f stud"):format(bi, d)
				return true
			end
			stopMove()
			local pr = best:FindFirstChildWhichIsA("ProximityPrompt", true)
			if best:GetAttribute("Lit") == true and pr and os.clock() - (T.manAt or 0) > 1 then
				T.manAt = os.clock()
				pcall(function()
					pr.HoldDuration = 0
					if fireproximityprompt then fireproximityprompt(pr) else pr:InputHoldBegin(); task.wait(); pr:InputHoldEnd() end
				end)
			end
			st.status = best:GetAttribute("Lit") == true and ("Dungeon: ขึ้นป้อมฉมวก %d"):format(bi) or ("Dungeon: รอป้อมฉมวก %d ติดไฟ"):format(bi)
			return true
		end
		stopMove()
		if planOn then pcall(harpoonShot, run) end
		st.status = ("Dungeon: ยิงฉมวกใส่มังกร (ยิงไป %d)"):format(T.harpoons or 0)
		return true
	end
	local DZ = {
		TailHammer = {t = 1.35, k = "rear"},
		BellySlam = {t = 1.25, k = "round", r = 28},
		HookL = {t = 1.25, k = "round", r = 30},
		HookR = {t = 1.25, k = "round", r = 30},
		WingClap = {t = 2.6, k = "round", r = 58},
		Smash = {t = 3.1, k = "round", r = 80},
		MawSnap = {t = 1.5, k = "front", len = 40},
		Breath = {t = 4.4, k = "front", len = 170},
		LongBreath = {t = 4, k = "front", len = 190},
		Spit = {t = 1.3, k = "front", len = 140},
		Swallow = {t = 4.8, k = "front", len = 70},
		Pounce = {t = 1.8, k = "aim", r = 28},
		Dive = {t = 1.6, k = "aim", r = 24},
	}
	local function dragonZone()
		local now = workspace:GetServerTimeNow()
		for _, m in ipairs(AnimalLive.Aggressors:GetChildren()) do
			if m:GetAttribute("Animal") == "Inferno Dragon" and mobAlive(m) and wanted(m) then
				local clip = m:GetAttribute("_DragClip")
				local z = DZ[clip or ""]
				if z and now < (tonumber(m:GetAttribute("_DragClipAt")) or 0) + z.t + 0.4 then
					local aim = m:GetAttribute("_DragAimAt")
					return {z = z, cf = st.mobCF(m), aim = typeof(aim) == "Vector3" and aim or nil, name = clip}
				end
			end
		end
	end
	local function inZone(dz, pos)
		local z = dz.z
		if z.k == "round" then return flat(pos - dz.cf.Position).Magnitude < z.r end
		if z.k == "aim" then return flat(pos - (dz.aim or dz.cf.Position)).Magnitude < z.r end
		local lp = dz.cf:PointToObjectSpace(pos)
		if z.k == "rear" then return lp.Z > 4 and lp.Z < 75 and math.abs(lp.X) < 22 end
		-- front: along the line to the aim point when it has one (the breath follows its target), else straight ahead
		if dz.aim then
			local head = dz.cf.Position
			local ax = flat(dz.aim - head)
			if ax.Magnitude > 1 then
				local u = ax.Unit
				local rel = flat(pos - head)
				local along = rel:Dot(u)
				return along > -6 and along < z.len and (rel - u * along).Magnitude < 24
			end
		end
		return lp.Z < 6 and lp.Z > -z.len and math.abs(lp.X) < 24
	end
	st.zoneActive = function() return dragonZone() ~= nil end
	st.dragonDanger = function(pos)
		local dz = dragonZone()
		return dz ~= nil and inZone(dz, pos)
	end
	st.zoneEscape = function(hrp)
		local dz = dragonZone()
		if not (dz and inZone(dz, hrp.Position)) then return nil end
		local c = dz.z.k == "aim" and (dz.aim or dz.cf.Position) or dz.cf.Position
		local look, right = flat(dz.cf.LookVector), flat(dz.cf.RightVector)
		look = look.Magnitude > 0.1 and look.Unit or Vector3.new(0, 0, -1)
		right = right.Magnitude > 0.1 and right.Unit or Vector3.new(1, 0, 0)
		local out
		if dz.z.k == "round" or dz.z.k == "aim" then
			local v = flat(hrp.Position - c)
			v = v.Magnitude > 0.5 and v.Unit or -look
			out = c + v * (dz.z.r + 6)
		elseif dz.z.k == "rear" then
			out = dz.cf.Position + right * 30 + look * 10
		else
			out = dz.cf.Position - look * 14 + right * 12
		end
		return Vector3.new(out.X, hrp.Position.Y, out.Z), dz.name
	end
	-- main-loop hook. true = the tower has the character this tick
	st.towerLobby = function()
		if not e.towerAuto then st.towerTrip = nil return false end
		if st.lootHold and os.clock() < st.lootHold.untilT and not srvNow() then st.towerTrip = nil return false end
		local _, hrp = char()
		st.towerSrv = srvNow() or nil
		if st.towerSrv then
			if st.tw or not towerNow() then return false end   -- a floor is on (the farm loop fights it) / a dungeon
			st.target, lookAt = nil, nil
			endCombo()
			local r = T.res
			-- the last wave's drops stay in this arena: pick them up before the next floor moves us
			if r and r.outcome == "victory" and hrp and lootStep(hrp) then T.lootAt = os.clock() return true end
			stopMove()
			st.status = r and ("Auto Tower: ชั้น %d %s · กำลังไปต่อ"):format(r.floor, r.outcome == "victory" and "ผ่าน" or "ไม่ผ่าน")
				or "Auto Tower: รอเริ่มชั้นถัดไป"
			return true
		end
		st.towerTrip = nil
		if paused() or not hrp then return false end
		local s = towerState()
		-- no state yet (first second after a load): don't guess floor 1 = a replay without rewards
		if not s or s.over or (s.level and s.minLevel and s.level < s.minLevel) then return false end
		local best = tonumber(s.best) or 0
		if e.towerStop > 0 and best >= e.towerStop then return false end
		st.towerTrip = true
		st.target, lookAt = nil, nil
		st.bossActive = false
		endCombo()
		local d = flat(DOOR - hrp.Position).Magnitude
		if d > 6 then
			if st.tripMove then st.tripMove({pos = DOOR, kind = "Tower", d = d}) else moveTo(DOOR) end
			st.status = ("Auto Tower: ไปประตู Tower (DockTown) · %.0f stud"):format(d)
			return true
		end
		stopMove()
		if os.clock() - T.startAt > 20 then
			T.startAt = os.clock()
			local floor = best + 1
			task.spawn(function()
				local r = ask("start", floor)
				if r.ok then
					log(("Tower: เข้าชั้น %d"):format(floor))
				else
					log(("Tower: เข้าไม่ได้ (%s) → ลองใหม่ใน 20 วิ"):format(tostring(r.why)))
					T.stateAt = -1e9
				end
			end)
		end
		st.status = ("Auto Tower: เข้า Tower ชั้น %d · รอเกมพาเข้า"):format(best + 1)
		return true
	end
	claimPass()
	towerState(true)

	local TwTab = TG:Tab({Name = "Tower", Image = "rbxassetid://10723346959"})
	local TL = TwTab:Section({Side = "Left"})
	TL:Header({Text = "Competition Tower (DockTown)"})
	TL:Toggle({Name = "Auto Tower (เดินไปประตูเอง · ไต่ชั้นต่อไปเรื่อยๆ)", Default = e.towerAuto, Callback = function(v)
		e.towerAuto = v
		if v then e.towerPause, e.towerFail = nil, nil end
		sv()
	end}, "PLTowerAuto")
	TL:Slider({Name = "└ หยุดที่ชั้น (0 = ไต่จนกว่าจะไม่ไหว)", Default = e.towerStop, Minimum = 0, Maximum = 300, DisplayMethod = "Round", Precision = 0,
		Callback = function(v) e.towerStop = v; sv() end}, "PLTowerStop")
	TL:Slider({Name = "└ แพ้ชั้นเดิมติดกันกี่ครั้ง → กลับเมือง", Default = e.towerTries, Minimum = 1, Maximum = 10, DisplayMethod = "Round", Precision = 0,
		Callback = function(v) e.towerTries = v; sv() end}, "PLTowerTries")
	TL:Slider({Name = "└ กลับเมืองแล้วพักกี่นาทีก่อนลองใหม่", Default = e.towerRest, Minimum = 5, Maximum = 240, DisplayMethod = "Round", Precision = 0,
		Callback = function(v) e.towerRest = v; sv() end}, "PLTowerRest")
	TL:Toggle({Name = "└ วาร์ปสั้นเข้าหามอน (≤ 45 stud · เฉพาะในหอคอย)", Default = e.towerTp, Callback = function(v) e.towerTp = v; sv() end}, "PLTowerTp")
	TL:Toggle({Name = "└ รับรางวัล Tower Pass (ช่องฟรี) อัตโนมัติ", Default = e.towerClaim, Callback = function(v) e.towerClaim = v; sv() end}, "PLTowerClaim")
	TL:Label({Text = "เปิดแล้ว Tower มาก่อน Farm/Boss: ระหว่างพัก (แพ้ติด) บอทกลับไปฟาร์ม/ตีบอสตามที่ตั้งไว้\nในหอคอยใช้ระบบตี/หลบ/กินยาเดียวกับ Farm แต่ไม่ถอยพักเลือด (ชั้นละ 180 วิ)\nชั้นที่ผ่านแล้วเล่นซ้ำไม่ได้ของ → เริ่มที่ชั้นสูงสุด + 1 เสมอ"})
	local DgTab = TG:Tab({Name = "Dungeon", Image = "rbxassetid://10723346959"})
	local DL = DgTab:Section({Side = "Left"})
	DL:Header({Text = "Auto Dungeon"})
	local DG_OPTS = {"อัตโนมัติ (ตามเซิร์ฟที่อยู่)", "Dragon's Hoard (ประตู Volcano · เลเวล 300+)", "Iron Kraal (ประตู Savanna · เลเวล 340+ · บอส Steel Rhino)"}
	local DG_KEYS = {"auto", "Volcano", "Savanna"}
	DL:Dropdown({Name = "ดันเจี้ยนที่จะลง", Multi = false, Required = true, Options = DG_OPTS,
		Default = table.find(DG_KEYS, e.dungeonPick) or 1,
		Callback = function(v)
			local k = DG_KEYS[table.find(DG_OPTS, v) or 1]
			e.dungeonPick = k
			sv()
			if k ~= "auto" and not hasDG(k) then log(("Dungeon: เซิร์ฟนี้ไม่มี %s → ใช้ %s แทน"):format(DG_PROFILES[k].name, DG_PROFILES[pickDG()].name)) end
		end}, "PLDungeonPick")
	DL:Toggle({Name = "Auto Dungeon (ไปยืนแท่นประตูเอง · ตีทุกห้อง + บอส)", Default = e.dungeonAuto, Callback = function(v) e.dungeonAuto = v; sv() end}, "PLDungeonAuto")
	DL:Label({Text = "เปิด Auto Boss คู่กัน: จบรอบแล้วมีบอสที่เลือกเกิดอยู่ → ออกไปตีบอสก่อน แล้วค่อยกลับมาลงดันต่อ"})
	DL:Toggle({Name = "└ จบรอบแล้วลงรอบใหม่ต่อเลย (ปิด = กลับโลกปกติ)", Default = e.dungeonAgain, Callback = function(v) e.dungeonAgain = v; sv() end}, "PLDungeonAgain")
	DL:Toggle({Name = "└ เก็บความโลภ (Greed) ที่แท่นหลังเคลียร์ห้อง (+25% ดวง · มอนแรงขึ้น)", Default = e.dungeonGreed, Callback = function(v) e.dungeonGreed = v; sv() end}, "PLDungeonGreed")
	DL:Slider({Name = "└ เก็บความโลภไม่เกิน (ชั้น) · แต่ละชั้นเกราะเราเหลือ 10%", Default = e.dungeonGreedMax, Minimum = 1, Maximum = 4, DisplayMethod = "Round", Precision = 0,
		Callback = function(v) e.dungeonGreedMax = v; sv() end}, "PLDungeonGreedMax")
	DL:Toggle({Name = "└ เก็บเพิ่มเฉพาะตอนไหว (ห้องที่เพิ่งเคลียร์เลือด ≥ 50% และรอบนี้ยังไม่ตาย)", Default = e.dungeonGreedSafe, Callback = function(v) e.dungeonGreedSafe = v; sv() end}, "PLDungeonGreedSafe")
	DL:Toggle({Name = "└ บอสมังกรบิน → ไปขึ้นป้อมยิงฉมวกเอง (ยิงลงมาแล้วตีฟรี)", Default = e.dungeonHarpoon, Callback = function(v) e.dungeonHarpoon = v; sv() end}, "PLDungeonHarpoon")
	DL:Slider({Name = "กินของฟื้นเลือดเมื่อเลือดต่ำกว่า % (ในหอคอย + ดันเจี้ยน)", Default = e.instHealAt, Minimum = 30, Maximum = 90, DisplayMethod = "Round", Precision = 0,
		Callback = function(v) e.instHealAt = v; sv() end}, "PLInstHealAt")
	DL:Toggle({Name = "ใช้สกิลโจมตีทันทีที่คูลดาวน์หมด (ในหอคอย + ดันเจี้ยน · เล็งกลางกลุ่มมอน)", Default = e.instSkill, Callback = function(v) e.instSkill = v; sv() end}, "PLInstSkill")
	DL:Toggle({Name = "วาร์ปหลบท่ามอน/บอส (ในหอคอย + ดันเจี้ยน)", Default = e.tpDodge, Callback = function(v) e.tpDodge = v; sv() end}, "PLTpDodge")
	DL:Toggle({Name = "วาร์ปสั้นเข้าหามอน (ในหอคอย + ดันเจี้ยน)", Default = e.towerTp, Callback = function(v) e.towerTp = v; sv() end}, "PLDungeonTp")
	local DR = DgTab:Section({Side = "Right"})
	DR:Header({Text = "สถานะ Dungeon"})
	local dgLbl = DR:Label({Text = "-"})
	task.spawn(function()
		while alive() do
			pcall(function()
				local vd = dungeonRun()
				dgLbl:UpdateName(("%s\nวาร์ปหลบ %d ครั้ง · วาร์ปเข้าหา %d ครั้ง"):format(
					vd and ("ในดันเจี้ยน %s (run %s)"):format(tostring(DG.name), tostring(vd)) or (e.dungeonAuto and ("อยู่ข้างนอก · จะไปแท่นประตู %s"):format(tostring(DG.name)) or "Auto Dungeon ปิดอยู่"),
					T.tps or 0, T.hops or 0))
			end)
			task.wait(1)
		end
	end)
	local TRs = TwTab:Section({Side = "Right"})
	TRs:Header({Text = "สถานะ Tower"})
	local twLbl = TRs:Label({Text = "-"})
	task.spawn(function()
		while alive() do
			pcall(function()
				local s = T.state
				local lines = {}
				if st.towerSrv then
					local ends = tonumber(plr:GetAttribute("TowerEndsAt"))
					lines[#lines + 1] = ("ในหอคอย · ชั้น %s · %s"):format(tostring(plr:GetAttribute("TowerFloor") or "?"), tostring(plr:GetAttribute("TowerState") or "?"))
					lines[#lines + 1] = ("Wave %s/%s · มอนเหลือ %s%s"):format(tostring(plr:GetAttribute("TowerWave") or 0), tostring(plr:GetAttribute("TowerWaves") or "?"),
						tostring(plr:GetAttribute("TowerEnemies") or 0), ends and (" · เวลาเหลือ %d วิ"):format(math.max(0, ends - workspace:GetServerTimeNow())) or "")
				else
					lines[#lines + 1] = e.towerAuto and (paused() and os.date("พัก Auto Tower ถึง %H:%M", e.towerPause) or "อยู่ข้างนอก · จะไปประตูเอง") or "Auto Tower ปิดอยู่"
				end
				if s then
					lines[#lines + 1] = ("ชั้นสูงสุด %d (ซีซั่นนี้) · เคยถึง %d · %s"):format(tonumber(s.best) or 0, tonumber(s.bestEver) or 0, tostring(s.seasonName or ""))
				end
				if (T.hops or 0) > 0 then lines[#lines + 1] = ("วาร์ปเข้าหามอนไป %d ครั้ง%s"):format(T.hops, os.clock() < (T.hopOffUntil or 0) and " (พักวาร์ป: โดนดึงกลับ)" or "") end
				local f = e.towerFail
				if type(f) == "table" then lines[#lines + 1] = ("แพ้ชั้น %d ติดกัน %d/%d ครั้ง"):format(f.floor or 0, f.n or 0, e.towerTries) end
				twLbl:UpdateName(table.concat(lines, "\n"))
			end)
			task.wait(1)
		end
	end)
end)()

-- ------------------------------------------------------------------ Auto Fishing (Fishing_Engine)
-- Verified 2026-11-28 at the Beach Town pier: Remotes.Request "Cast"(nonce, dir, power, rodTipWorldPos, perfect) ->
-- Event "Cast" {nonce, ok, sid, pool, why} -> "Nibble" -> "Bite" {sid, window} -> Request "Hook"(sid) -> "Hooked"
-- {sid, spec, seed} -> Request "Done"(sid, "caught", toggles) -> "Result" {ok, fish, rarity, perfect, xp}. The fight is
-- deterministic (Minigame.New(spec, seed)); the server re-runs it with our toggles (Minigame.Replay), so we solve it
-- with the game's own Minigame.Bot at full skill, check it with Replay, and send Done after the fight's real length.
-- Bait: Request "Bait"(id); Lucky Charm: Request "Charm". Quests: Data.Fishing.Quests.Slots[i] {Id, Have, Need} ->
-- Remotes.QuestClaim(i), only at the fishing post (tag RodShopStation, range ~10).
;(function()
	local FE = RS:FindFirstChild("Fishing_Engine")
	local FR = FE and FE:FindFirstChild("Remotes")
	if not (FR and FR:FindFirstChild("Request")) then return end
	local MG, Wt, Arc, FCfg, Rods, Sup
	pcall(function()
		MG = require(FE.Minigame); Wt = require(FE.Waters); Arc = require(FE.Arc); FCfg = require(FE.Config)
		Rods = require(FE.Rods); Sup = require(FE.Supplies)
	end)
	if not (MG and Wt and Arc and FCfg and Rods) then return end
	if e.fishAuto == nil then e.fishAuto = false end
	if e.fishClaim == nil then e.fishClaim = true end
	if e.fishCharm == nil then e.fishCharm = false end
	if type(e.fishBait) ~= "string" then e.fishBait = "" end    -- "" = the best bait we own (picked one runs out -> best)
	if type(e.fishRod) ~= "string" then e.fishRod = "" end      -- "" = the best rod we own (picked one missing -> best)
	if e.fishTrade == nil then e.fishTrade = true end            -- trade with the Fish Trader when a deal is payable
	if e.fishTradeMats == nil then e.fishTradeMats = true end    -- deals with a wood / ore line too
	if type(e.fishTradePick) ~= "table" then e.fishTradePick = {} end   -- reward keys; empty = every reward
	if e.fishSellQuest == nil then e.fishSellQuest = true end    -- "Sell N fish" / "Earn X coins selling fish" quests
	if type(e.fishPoolSpots) ~= "table" then e.fishPoolSpots = {} end   -- shore spot found per water (quest mode)
	local F = {nonce = 70000 + math.random(1, 9999), state = "idle", at = 0, catches = 0, perfect = 0, status = "ปิดอยู่",
		last = "-", claimAt = {}, dirBad = 0, tradeWait = {}, trades = 0, sellWait = {}}
	st.fishF = F
	local CS2 = game:GetService("CollectionService")
	local function fishData()
		local d = invData()
		return d and d.Fishing
	end
	local function owned(id)
		local d = invData()
		local n = 0
		for _, cat in pairs(d and d.Inventory or {}) do
			for _, it in pairs(type(cat) == "table" and cat or {}) do
				if type(it) == "table" and it.Id == id then n += tonumber(it.Count) or 1 end
			end
		end
		return n
	end
	local function rodSerial(lava)
		local d = invData()
		local best, bk, bs, pick, ps
		for serial, it in pairs(d and d.Inventory and d.Inventory.Materials or {}) do
			local ok, def = pcall(Rods.Get, it.Id)
			if ok and type(def) == "table" then
				if e.fishRod ~= "" and it.Id == e.fishRod and (def.LavaOnly == true) == (lava == true) then pick, ps = it.Id, serial end
				if (def.LavaOnly == true) == (lava == true) then
					local k = (tonumber(def.Tier) or 0) * 10 + (tonumber(def.Luck) or 1)
					if not bk or k > bk then best, bk, bs = it.Id, k, serial end
				end
			end
		end
		if ps then return ps, pick end
		return bs, best
	end
	local function rodOnBar(serial)
		local d = invData()
		local hb = d and d.Hotbar
		if type(hb) ~= "table" then return end
		local mats = d.Inventory and d.Inventory.Materials or {}
		local rodSlot, free
		for i = 1, 9 do
			local sr = hb[i] or hb[tostring(i)]
			if sr == serial then return end
			if sr == nil or sr == "" then
				free = free or i
			else
				local it = mats[sr]
				local ok, def = pcall(Rods.Get, it and it.Id)
				if it and ok and type(def) == "table" then rodSlot = rodSlot or i end
			end
		end
		local slot = rodSlot or free
		if not slot then return end
		pcall(function() InvRemotes.HotbarBindSlotRequest:FireServer(serial, slot) end)
		local it = mats[serial]
		log(("Fishing: ใส่ %s ลงช่อง %d ของ Hotbar (ช่องเต็ม หยิบคันที่ไม่อยู่ใน Hotbar ไม่ได้)"):format(tostring(it and it.Id or serial), slot))
		task.wait(0.6)
	end
	-- the picked bait while we have it, else the luckiest bait we own
	local function baitToUse()
		if e.fishBait ~= "" and owned(e.fishBait) > 0 then return e.fishBait end
		local best, bl
		pcall(function()
			for _, id in ipairs(Sup.BaitIds()) do
				local l = tonumber((Sup.Items[id] or {}).Luck) or 1
				if owned(id) > 0 and (not bl or l > bl) then best, bl = id, l end
			end
		end)
		return best
	end
	-- Fish Trader (Trader_Engine.FishTraderConfig): offers live in Data.FishTrader {Reputation, Cycle, NextRestockAt,
	-- Offers[i]{Key, Id, Amount, Tier, Remaining, Inputs}}. A trade is FishTradeRequest:FireServer(offer.Key) while on
	-- his pad (OPEN_RANGE 6); the reply is OnClientEvent(ok, result, reason, key). He only counts items that are not
	-- locked and not starred, same as below.
	local TC, TRR, fishIn = nil, nil, {}
	pcall(function()
		local TE = game:GetService("ReplicatedStorage"):FindFirstChild("Trader_Engine")
		TC = require(TE.FishTraderConfig)
		TRR = TE.Remotes:FindFirstChild(TC.REMOTE_NAME or "FishTradeRequest")
		for _, inp in ipairs(TC.Inputs or {}) do if inp.Group == "Fish" then fishIn[inp.Id] = true end end
	end)
	F.TC = TC
	if TRR then
		TRR.OnClientEvent:Connect(function(ok, res, why, key)
			if alive() then F.tradeReply = {ok = ok, why = why, key = key} end
		end)
	end
	local function usable(id)
		local d = invData()
		local n = 0
		for _, cat in pairs(d and d.Inventory or {}) do
			for _, it in pairs(type(cat) == "table" and cat or {}) do
				if type(it) == "table" and it.Id == id and not it.Locked and not it.Favorited and it.Source ~= "Starter" then
					n += tonumber(it.Count) or 1
				end
			end
		end
		return n
	end
	local function traderData()
		local d = invData()
		local ft = TC and d and d[TC.PROFILE_KEY or "FishTrader"]
		return type(ft) == "table" and ft or nil
	end
	local function traderPad()
		for _, pd in ipairs(CS2:GetTagged(TC and TC.STATION_TAG or "FishTraderStation")) do
			local ok, p = pcall(function() return pd:IsA("Model") and pd:GetPivot().Position or pd.Position end)
			if ok then return p end
		end
	end
	-- the first offer in stock, unlocked for our tier, picked in the tab, payable without coins / starred / locked items
	local function tradeReady()
		if not (TC and TRR) then return end
		local ft = traderData()
		if not (ft and type(ft.Offers) == "table") then return end
		local okT, tier = pcall(TC.TierFor, tonumber(ft.Reputation) or 0)
		if not okT then return end
		for _, o in pairs(ft.Offers) do
			local wk = tostring(ft.Cycle) .. ":" .. tostring(type(o) == "table" and o.Key)
			if type(o) == "table" and o.Key and (tonumber(o.Remaining) or 0) > 0 and tier >= math.max(1, math.floor(tonumber(o.Tier) or 1))
				and (next(e.fishTradePick) == nil or e.fishTradePick[o.Key]) and os.clock() > (F.tradeWait[wk] or 0) then
				local okI, ins = pcall(TC.EffectiveInputs, o, tier)
				local can = okI and type(ins) == "table" and #ins > 0
				for _, inp in ipairs(can and ins or {}) do
					if inp.Id == TC.COIN_ID or (not e.fishTradeMats and not fishIn[inp.Id]) or usable(inp.Id) < (tonumber(inp.N) or math.huge) then
						can = false
						break
					end
				end
				if can then return o, wk end
			end
		end
	end
	local QB
	pcall(function() QB = require(FE.QuestBoard) end)
	-- cheapest fish first (unlocked, unstarred); fish an in-stock Fish Trader deal asks for are kept for a second pass
	local function sellPlan(left, coinsMode)
		local d = invData()
		local list, reserve = {}, {}
		if e.fishTrade and TC then
			local ft = traderData()
			for _, o in pairs(ft and ft.Offers or {}) do
				if type(o) == "table" and (tonumber(o.Remaining) or 0) > 0 then
					for _, inp in ipairs(type(o.Inputs) == "table" and o.Inputs or {}) do
						if inp.Id then reserve[inp.Id] = math.max(reserve[inp.Id] or 0, tonumber(inp.N) or 0) end
					end
				end
			end
		end
		for serial, it in pairs(d and d.Inventory and d.Inventory.Materials or {}) do
			local row = type(it) == "table" and ItemRegistry and ItemRegistry[it.Id]
			if row and row.IsFish and not it.Locked and not it.Favorited and (tonumber(row.SellPrice) or 0) > 0 then
				list[#list + 1] = {serial = serial, id = it.Id, n = tonumber(it.Count) or 1, price = tonumber(row.SellPrice)}
			end
		end
		table.sort(list, function(a, b) return a.price < b.price end)
		local resLeft = {}
		for id, n in pairs(reserve) do resLeft[id] = n end
		for _, f in ipairs(list) do
			local r = math.min(f.n, resLeft[f.id] or 0)
			resLeft[f.id] = (resLeft[f.id] or 0) - r
			f.free, f.kept = f.n - r, r
		end
		local batch, cnt, coins = {}, 0, 0
		local function met() return (coinsMode and coins or cnt) >= left end
		for pass = 1, 2 do
			for _, f in ipairs(list) do
				if met() then break end
				local avail = pass == 1 and f.free or f.kept
				if avail > 0 then
					local want = coinsMode and math.ceil((left - coins) / f.price) or (left - cnt)
					local k = math.min(avail, want)
					batch[f.serial] = (batch[f.serial] or 0) + k
					cnt += k
					coins += k * f.price
				end
			end
			if met() then break end
		end
		return batch, cnt, coins, met()
	end
	F.sellPlan = sellPlan
	pcall(function() if st.weapon and Rods.Get(st.weapon) then st.weapon, st.weaponSerial = nil, nil end end)
	-- Auto Boss on (Auto Farm off) + a picked boss up in range / its sign says up within the trip range: same test the
	-- main loop's Auto Boss uses, so fishing hands the character over exactly when Auto Boss would go
	local function bossWanted(hrp)
		if e.farm or not e.bossHunt or next(e.bossPick) == nil or st.tw then return false end
		local ok, b = pcall(bossTarget, hrp)
		if ok and b then return true end
		local ok2, t = pcall(function() return st.bossTrip and st.bossTrip(hrp) end)
		return ok2 and t ~= nil
	end
	-- the sword back in hand the server way (the rod is what's held while fishing)
	local function drawSword()
		local d = invData()
		local w = d and d.Equipped and d.Equipped.Weapon
		if w and d.Equipped.Held ~= w then pcall(function() InvRemotes.EquipRequest:FireServer(w) end) end
		st.weapon, st.weaponSerial = nil, w
	end
	F.bossCheck = bossWanted
	-- an aggressive mob at arm's length (same test as Auto Gather's), not one that kills in a hit
	local function threatNear(hrp)
		local _, _, hum = char()
		if not (hrp and hum) then return nil end
		local best, bd
		local folder = AnimalLive:FindFirstChild("Aggressors")
		for _, m in ipairs(folder and folder:GetChildren() or {}) do
			if mobAlive(m) and m:GetAttribute("Tier") ~= "Boss" and not (F.ignoreMob and (F.ignoreMob[m] or 0) > os.clock()) then
				local mp = mobPos(m)
				local ok, sz = pcall(function() return m:GetExtentsSize() end)
				local rad = ok and math.min(math.max(sz.X, sz.Z) / 2, 12) or 2
				local d = flat(mp - hrp.Position).Magnitude - rad
				local lethal = (tonumber(m:GetAttribute("Damage")) or 0) >= hum.MaxHealth * 0.9
				if d <= (e.reach or 8) + 4 and math.abs(mp.Y - hrp.Position.Y) < 10 and not lethal and (not bd or d < bd) then best, bd = m, d end
			end
		end
		return best
	end
	F.threatNear = threatNear
	-- a mob came at us: land a fish already on the line, put the line away, sword out, the main loop kills it; in
	-- quest mode that water's edge is remembered as unsafe and we move to another one
	local function defendBreak(hrp)
		if st.defend and mobAlive(st.defend) then
			local hpNow = tonumber(st.defend:GetAttribute("Health")) or 0
			if F.defMob ~= st.defend or F.defHp ~= hpNow then F.defMob, F.defHp, F.defAt = st.defend, hpNow, os.clock() end
			if os.clock() - F.defAt < 12 then
				if st.extBusy == "fish" then st.extBusy = nil end
				F.status = ("สู้ %s ที่เข้ามาตีก่อน"):format(tostring(st.defend:GetAttribute("Animal")))
				return true
			end
			F.ignoreMob = F.ignoreMob or {}
			F.ignoreMob[st.defend] = os.clock() + 120
			log(("Fishing: ตี %s ไม่เข้า 12 วิ → ปล่อยมัน%s"):format(tostring(st.defend:GetAttribute("Animal")),
				type(e.fishSpot) == "table" and " แล้วตกต่อ" or " แล้วย้ายไปริมน้ำที่ห่างมอน"))
			st.defend, st.blocker, st.target = nil, nil, nil
		end
		if st.defend then st.defend = nil end
		if F.fought then
			F.fought = false
			if type(e.fishSpot) ~= "table" and hrp then
				F.avoid = F.avoid or {}
				table.insert(F.avoid, {p = hrp.Position, r = 45})
				local sp = F.pool and e.fishPoolSpots[F.pool]
				if type(sp) == "table" and flat(Vector3.new(sp[1], 0, sp[3]) - hrp.Position).Magnitude < 45 then e.fishPoolSpots[F.pool] = nil; sv() end
				log("Fishing: โดนมอนตีตรงนี้ → ย้ายไปริมน้ำที่ห่างมอน")
			end
		end
		if not hrp then return false end
		local m = threatNear(hrp)
		if not m then return false end
		local fs = plr:GetAttribute("_FishingState") or "idle"
		if fs == "bite" or fs == "hooking" or fs == "fight" or fs == "resolve" then return false end
		if fs == "wait" then
			local ctl = F.CTL
			if ctl and ctl.press then pcall(ctl.press) end
			F.status = "มอนเข้ามา → ม้วนสายเก็บ"
			return true
		end
		st.defend, st.blocker, st.target = m, m, m
		if st.extBusy == "fish" then st.extBusy = nil end
		stopMove()
		drawSword()
		F.fought = true
		log(("Fishing: %s เข้ามาตี → ถือดาบสู้ก่อน"):format(tostring(m:GetAttribute("Animal"))))
		return true
	end
	-- true = fishing stays out of the way this tick (boss first, then back to the spot)
	local function bossBreak(hrp)
		local fs = plr:GetAttribute("_FishingState") or "idle"
		local up = hrp and bossWanted(hrp)
		local looting = st.lootHold and os.clock() < st.lootHold.untilT
		if not F.bossAway then
			if not up then return false end
			-- a fish already biting / on the line is landed first; a line just in the water is reeled in
			if fs == "bite" or fs == "hooking" or fs == "fight" or fs == "resolve" or fs == "catch" then return false end
			if fs == "wait" then local ctl = F.CTL; if ctl and ctl.press then pcall(ctl.press) end F.status = "บอสเกิด → ม้วนสายเก็บ" return true end
			if fs ~= "idle" and fs ~= "off" then F.status = "บอสเกิด → รอเก็บเบ็ด" return true end
			F.bossAway, F.bossSeen = true, os.clock()
			if st.extBusy == "fish" then st.extBusy = nil end
			stopMove()
			drawSword()
			log("Fishing: บอสเกิด → ถือดาบไปตีบอสก่อน แล้วค่อยกลับมาตก")
		end
		if up or st.bossActive or looting then F.bossSeen = os.clock() end
		-- the boss is done (and its loot picked up): a few seconds of grace, then back to fishing
		if os.clock() - F.bossSeen < 4 then
			if st.extBusy == "fish" then st.extBusy = nil end
			local c = plr.Character
			local held = c and c:FindFirstChildOfClass("Tool")
			if held and held:GetAttribute("FishingRod") and os.clock() - (F.swordAt or 0) > 2 then F.swordAt = os.clock(); drawSword() end
			F.status = st.bossActive and "พัก: กำลังตีบอส" or looting and "พัก: เก็บของบอส" or "พัก: ไปหาบอส"
			return true
		end
		F.bossAway = false
		log("Fishing: จบบอสแล้ว → กลับไปตกปลาต่อ")
		return false
	end
	local function post()
		for _, s in ipairs(CS2:GetTagged("RodShopStation")) do
			local ok, p = pcall(function() return s:IsA("Model") and s:GetPivot().Position or s.Position end)
			if ok then return p end
		end
		return Vector3.new(2897, 129, -2606)   -- Beach Town tackle shop
	end
	local hopRp2 = RaycastParams.new()
	hopRp2.FilterType = Enum.RaycastFilterType.Exclude
	-- walk there; stuck 2.5 s (the low wall between the shop and the pier) -> a short hop over it
	local function goTo(pos, near, timeout)
		local t0, lastP, lastAt = os.clock(), nil, os.clock()
		while alive() and e.fishAuto and os.clock() - t0 < (timeout or 45) do
			local c, hrp = char()
			if not hrp then return false end
			if flat(pos - hrp.Position).Magnitude <= near then stopMove() return true end
			if F.bossCheck and os.clock() - (F.bcAt or 0) > 1 then
				F.bcAt = os.clock()
				if F.bossCheck(hrp) or (F.threatNear and F.threatNear(hrp)) then stopMove() return false end
			end
			moveTo(pos)
			if not lastP or (hrp.Position - lastP).Magnitude > 2 then
				lastP, lastAt = hrp.Position, os.clock()
			elseif os.clock() - lastAt > 2.5 then
				local dir = flat(pos - hrp.Position).Unit
				local dest = hrp.Position + dir * math.min(14, flat(pos - hrp.Position).Magnitude)
				hopRp2.FilterDescendantsInstances = {c}
				local hit = workspace:Raycast(dest + Vector3.new(0, 12, 0), Vector3.new(0, -40, 0), hopRp2)
				if hit then c:PivotTo(CFrame.lookAt(hit.Position + Vector3.new(0, 3, 0), hit.Position + Vector3.new(0, 3, 0) + dir)) end
				lastAt = os.clock()
			end
			task.wait(0.2)
		end
		stopMove()
		return false
	end
	-- far away: map warp toward it first (30 s cooldown, only when it saves the walk), then walk
	local function travel(pos, near, timeout)
		local t0, limit = os.clock(), timeout or 60
		while alive() and e.fishAuto and os.clock() - t0 < limit do
			local _, hrp = char()
			if not hrp then return false end
			local d = flat(pos - hrp.Position).Magnitude
			if d <= near then return true end
			local far = d > (e.warpMin or 500)
			if far and st.tryWarp and os.clock() - (F.warpAt or 0) > 4 then
				F.warpAt = os.clock()
				if st.tryWarp(pos) then task.wait(2.5) end
			end
			if goTo(pos, near, far and 10 or math.max(1, limit - (os.clock() - t0))) then return true end
			local _, h2 = char()
			-- goTo gave up for a boss / a mob on us: hand back to the step (it fights / goes to the boss)
			if not h2 or (F.bossCheck and F.bossCheck(h2)) or (F.threatNear and F.threatNear(h2)) then return false end
		end
		return false
	end
	-- the module's original Step, kept across reloads (each copy of the script wraps it once)
	local rawStep = getgenv().__PLMGStep or MG.Step
	getgenv().__PLMGStep = rawStep
	local function solve(spec, seed)
		F.solving = true
		for attempt = 1, 8 do
			local sim = MG.New(spec, seed)
			local bot = MG.Bot(1, Random.new(attempt * 7919 + seed % 1000))
			local toggles, holding = {}, false
			local maxSteps = math.ceil(spec.maxTime / spec.step) + 1
			while not sim.done and sim.step < maxSteps do
				local want = bot(sim) and true or false
				if want ~= holding then toggles[#toggles + 1] = sim.step; holding = want end
				rawStep(sim, holding)
			end
			local outcome, steps, perfect = MG.Replay(spec, seed, toggles)
			if outcome == "caught" and (perfect or attempt >= 4) then F.solving = false return toggles, steps, perfect end
		end
		F.solving = false
	end
	-- The game's own fishing controller (Fishing_Client.Controller) does the visible part: cast animation, line, bobber,
	-- fight bar, catch card. We drive it like a player: onPress (charge / hook / close the card), throw (release), and
	-- during the fight its input table answers "space" from our solved plan (the step the fight is at comes from the
	-- module's Step), so the toggles it records and sends with Done are exactly the solved, perfect ones.
	local CTL = {}
	F.CTL = CTL
	local function findCtl()
		if CTL.press and CTL.throw and CTL.input then return true end
		for _, v in ipairs(getgc(true)) do
			if type(v) == "function" then
				local ok, src = pcall(debug.info, v, "s")
				if ok and type(src) == "string" and src:find("Fishing_Client%.Controller") then
					local n = debug.info(v, "n")
					if n == "onPress" then CTL.press = v elseif n == "throw" then CTL.throw = v end
				end
			elseif type(v) == "table" and rawget(v, "padA") ~= nil and rawget(v, "mouse") ~= nil and rawget(v, "pad") ~= nil then
				CTL.input = v
			end
		end
		return CTL.press ~= nil and CTL.throw ~= nil and CTL.input ~= nil
	end
	local function sameSpec(a, b)
		return type(a) == "table" and type(b) == "table" and a.gain == b.gain and a.start == b.start and a.zone == b.zone and a.speed == b.speed
	end
	MG.Step = function(sim, holding)
		if not F.solving and F.planSpec and sameSpec(sim.spec, F.planSpec) then F.sim = sim end
		return rawStep(sim, holding)
	end
	local function hookInput()
		local t = CTL.input
		if not t or CTL.hooked == t then return end
		CTL.hooked = t
		local userSpace = rawget(t, "space")
		if userSpace == nil then userSpace = false end
		rawset(t, "space", nil)
		setmetatable(t, {
			__index = function(_, k)
				if k ~= "space" then return nil end
				local plan = F.plan
				if plan and e.fishAuto and plr:GetAttribute("_FishingState") == "fight" then
					local stp = F.sim and F.sim.step or 0
					local n = 0
					for _, ti in ipairs(plan) do if ti <= stp then n += 1 else break end end
					return n % 2 == 1
				end
				return userSpace
			end,
			__newindex = function(tt, k, v)
				if k == "space" then userSpace = v else rawset(tt, k, v) end
			end,
		})
	end
	FR.Event.OnClientEvent:Connect(function(kind, d)
		if not alive() or type(d) ~= "table" then return end
		if kind == "Cast" then
			if d.ok then F.why = nil else F.why = tostring(d.why) end
		elseif kind == "Hooked" and e.fishAuto then
			-- solved right here, before the controller's first fight frame
			F.sim, F.planSpec = nil, d.spec
			F.plan = solve(d.spec, d.seed)
		elseif kind == "Result" then
			F.plan, F.planSpec, F.sim = nil, nil, nil
			if d.ok then
				F.catches += 1
				if d.perfect then F.perfect += 1 end
				F.last = ("%s (%s%s%s)"):format(tostring(d.fish), tostring(d.rarity), d.giant and " · ยักษ์" or "", d.perfect and " · perfect" or "")
			else
				F.why = tostring(d.why)
				log("ตกปลาไม่ได้: " .. F.why)
			end
		elseif kind == "Cancel" then
			F.state = "idle"
		end
	end)
	-- a direction from the rod tip that lands in water (the spot's own direction first)
	local function poolOf(land)
		local ok, p = pcall(Wt.PoolFor, land.inst, land.at, "Grasslands")
		return ok and p or nil
	end
	local function castDir(hrp, origin, rodId, wantPool)
		local def = Rods.Get(rodId) or {}
		local maxCast = def.MaxCast or 55
		local D = Arc.Distance(1, FCfg.Cast.MIN_DISTANCE, maxCast)
		local sp = type(e.fishSpot) == "table" and e.fishSpot or F.spotT
		local base = type(sp) == "table" and sp[4] and Vector3.new(sp[4], 0, sp[5]) or flat(hrp.CFrame.LookVector)
		base = base.Magnitude > 0.1 and base.Unit or Vector3.new(1, 0, 0)
		local start = math.atan2(base.Z, base.X)
		for i = 0, 15 do
			local a = start + (i % 2 == 0 and 1 or -1) * math.ceil(i / 2) * math.pi / 8
			local dir = Vector3.new(math.cos(a), 0, math.sin(a))
			local o = hrp.Position + Vector3.new(-dir.Z, 0, dir.X) * 2.5 - dir * 0.9 + Vector3.new(0, 4.5, 0)
			local ok, land = pcall(Wt.FindLanding, o, dir, D, FCfg.Cast, FCfg.Arc, maxCast, Arc, def)
			if ok and land and (not wantPool or poolOf(land) == wantPool) then return dir end
		end
	end
	local function traderNear(pos)
		for _, pd in ipairs(CS2:GetTagged("FishTraderStation")) do
			local ok, p = pcall(function() return pd:IsA("Model") and pd:GetPivot().Position or pd.Position end)
			if ok and flat(p - pos).Magnitude < 10 then return p end
		end
	end
	local function offTrader(pos, rodId)
		local pad = traderNear(pos)
		if not pad then return pos end
		local c = plr.Character
		hopRp2.FilterDescendantsInstances = {c}
		for _, r in ipairs({13, 17, 22}) do
			for i = 0, 11 do
				local a = i * math.pi / 6
				local q = pad + Vector3.new(math.cos(a) * r, 0, math.sin(a) * r)
				local hit = workspace:Raycast(Vector3.new(q.X, pos.Y + 8, q.Z), Vector3.new(0, -16, 0), hopRp2)
				if hit and hit.Instance.Name ~= "waterpart" and not traderNear(hit.Position) then
					local stand = hit.Position + Vector3.new(0, 3, 0)
					local _, hrp = char()
					if hrp and castDir({Position = stand, CFrame = hrp.CFrame}, stand + Vector3.new(0, 1.5, 0), rodId) then return stand end
				end
			end
		end
		return pos
	end
	F.offTrader = offTrader
	local RewardScr
	pcall(function() RewardScr = require(game:GetService("ReplicatedStorage").Reward_Engine.Modules.RewardScreen) end)
	local function closeRewards()
		local ok, active = pcall(function() return RewardScr and RewardScr.IsActive() end)
		if not (ok and active) then return false end
		if os.clock() - (F.rwAt or 0) >= 0.6 then
			F.rwAt = os.clock()
			local scr = plr.PlayerGui:FindFirstChild("RewardScreen")
			local hit = scr and scr:FindFirstChild("Hit")
			local tap = {UserInputType = Enum.UserInputType.Touch, Position = Vector3.new(8, 8, 0), KeyCode = Enum.KeyCode.Unknown}
			if hit and getconnections then
				for _, cn in ipairs(getconnections(hit.InputBegan)) do
					if cn.Function then pcall(cn.Function, tap) else pcall(function() cn:Fire(tap) end) end
				end
			end
		end
		F.status = "ปิดหน้ารางวัล (NEW LOOT)"
		st.extStatus = "Auto Fishing: " .. F.status
		return true
	end
	F.closeRewards = closeRewards
	local UWC, BUI
	pcall(function()
		local mods = game:GetService("ReplicatedStorage").UI_Engine.Modules
		UWC = require(mods.UIWorldClear)
		BUI = require(mods.BlockingUI)
	end)
	F.lastInput = 0
	pcall(function()
		game:GetService("UserInputService").InputBegan:Connect(function(io)
			local t = io.UserInputType
			if t == Enum.UserInputType.Keyboard or t == Enum.UserInputType.MouseButton1 or t == Enum.UserInputType.MouseButton2
				or t == Enum.UserInputType.Touch then F.lastInput = os.clock() end
		end)
	end)
	local function closeMenus()
		if not (UWC and BUI) then return false end
		local ok, open = pcall(BUI.IsPanelOpen)
		if not (ok and open) then F.panelAt = nil return false end
		F.panelAt = F.panelAt or os.clock()
		if os.clock() - F.panelAt < 4 or os.clock() - F.lastInput < 45 then
			F.status = "มีหน้าต่างเมนูเปิดอยู่ (เกมไม่ให้โยนเบ็ด) → รอปิด"
			return true
		end
		pcall(UWC.ClosePanels)
		task.wait(0.4)
		local ok2, still = pcall(BUI.IsPanelOpen)
		if ok2 and still then
			for _, name in ipairs({"Settings", "Quests", "Inventory", "Index", "Rewards", "UpgradesStats", "PickAStat", "Shop",
				"Anime Egg Shop", "CraftingUI", "UpgradeEquipment", "Merchant", "GoldMine", "Store", "AbilitiesMenu", "Enchanting",
				"Bank", "Trader", "HalloweenMerchant", "HalloweeenQuests", "HalloweenDaily", "CandyMerchant", "BakingUI", "Profile",
				"InventoryInspect", "Updates&Inbox", "WeeklySpentReward", "ClanSeasonReward", "Combine", "QuickSwitch", "EmoteWheel",
				"PartyMenu", "Clans", "Challenges", "WorldMap", "FishIndex", "RodShop", "TackleShop", "Tower"}) do
				local g = plr.PlayerGui:FindFirstChild(name)
				if g and g:IsA("ScreenGui") and g.Enabled then g.Enabled = false end
			end
		end
		F.panelAt = nil
		log("Fishing: ปิดหน้าต่างเมนูที่ค้างอยู่ (เปิดไว้แล้วโยนเบ็ดไม่ได้)")
		return true
	end
	local FC
	pcall(function() FC = require(FE.FishCatalog) end)
	local POOL_TH = {Grasslands = "Grasslands", Cave = "ถ้ำ (Cave)", Jungle = "ป่า (Jungle)", DarkForest = "Dark Forest", Beach = "ชายหาด (Beach)",
		Volcano = "บ่อลาวา (Volcano)"}
	F.badPool = {}
	-- where each water is, before it streams in: the waterfall sound parts (always loaded, Waters.PoolFor names
	-- their water), else the middle of the area's biggest zone; the beach = the pier
	local anchorCache
	local function anchors()
		if anchorCache then return anchorCache end
		local a = {Beach = {Vector3.new(3065, 125, -2606)}}
		pcall(function()
			for _, p in ipairs(workspace.AudioZones.AmbientSoundParts:GetChildren()) do
				if p:IsA("BasePart") and p.Name == "Waterfall" then
					local ok, pool = pcall(Wt.PoolFor, p, p.Position, "?")
					if ok and POOL_TH[pool] and pool ~= "Beach" then a[pool] = a[pool] or {}; table.insert(a[pool], p.Position) end
				end
			end
		end)
		pcall(function()
			local lava = workspace:FindFirstChild("Volcano") and workspace.Volcano:FindFirstChild("Lava")
			local pts = {}
			for _, m in ipairs(lava and lava:GetChildren() or {}) do
				for _, j in ipairs(m:GetChildren()) do
					if j.Name == "Vert.008" and j:IsA("BasePart") then pts[#pts + 1] = j.Position end
				end
			end
			a.Volcano = #pts > 0 and pts or {Vector3.new(240, 149, -3160)}
		end)
		pcall(function()
			local AC = require(RS.Area_Engine.AreaConfig)
			local az = workspace:FindFirstChild("AudioZones")
			for area, pool in pairs({DarkForest = "DarkForest", Volcano = "Volcano"}) do
				if not a[pool] then
					local best, bs
					for _, zn in ipairs(AC.Areas[area] and AC.Areas[area].zones or {}) do
						local f = az and az:FindFirstChild(zn)
						for _, z in ipairs(f and f:GetChildren() or {}) do
							if z:IsA("BasePart") and (not bs or z.Size.X * z.Size.Z > bs) then
								best, bs = Vector3.new(z.Position.X, 125, z.Position.Z), z.Size.X * z.Size.Z
							end
						end
					end
					if best then a[pool] = {best} end
				end
			end
		end)
		anchorCache = a
		return a
	end
	local function nearestAnchor(pool, from)
		local best, bd
		for _, p in ipairs(anchors()[pool] or {}) do
			local d = flat(p - from).Magnitude
			if not bd or d < bd then best, bd = p, d end
		end
		return best, bd
	end
	-- the water the open quests need most (pool catches / a species / new species); nil = no particular water
	local function questPool(hrp)
		local fd = fishData()
		local slots = fd and fd.Quests and fd.Quests.Slots
		if not (QB and type(slots) == "table") then return nil end
		local journal = type(fd.Journal) == "table" and fd.Journal or {}
		local score = {}
		for _, q in pairs(slots) do
			local okD, def = pcall(QB.Def, type(q) == "table" and q.Id)
			if okD and type(def) == "table" and (tonumber(q.Have) or 0) < (tonumber(q.Need) or 0) then
				local pools = {}
				if (def.Kind == "Catch" or def.Kind == "Species") and type(def.Pool) == "string" then
					pools[1] = def.Pool
				elseif def.Kind == "New" and FC then
					for _, a in ipairs(FC.AREAS or {}) do
						for _, r in ipairs(FC.Pool(a.Pool) or {}) do
							if r.id and not journal[r.id] then pools[#pools + 1] = a.Pool break end
						end
					end
				end
				for _, pl in ipairs(pools) do
					local usable = anchors()[pl] and os.clock() > (F.badPool[pl] or 0) and (pl ~= "Volcano" or rodSerial(true) ~= nil)
					if usable then score[pl] = (score[pl] or 0) + 1 end
				end
			end
		end
		local best, bs, bd
		for pl, n in pairs(score) do
			local _, d = nearestAnchor(pl, hrp.Position)
			d = d or math.huge
			if not bs or n > bs or (n == bs and d < bd) then best, bs, bd = pl, n, d end
		end
		return best
	end
	-- can this open quest move while we fish this water?
	local function questHere(id, pool)
		local okD, def = pcall(QB.Def, id)
		if not (okD and type(def) == "table") then return false end
		local k = def.Kind
		if k == "Catch" then return def.Pool == nil or def.Pool == pool end
		if k == "Species" then return def.Pool == pool end
		if k == "Rarity" or k == "Perfect" or k == "Giant" or k == "Treasure" then return true end
		if k == "New" and FC then
			local fd = fishData()
			local journal = fd and type(fd.Journal) == "table" and fd.Journal or {}
			for _, r in ipairs(FC.Pool(pool) or {}) do
				if r.id and not journal[r.id] then return true end
			end
		end
		return false
	end
	local function autoBait()
		local fd = fishData()
		local slots = fd and fd.Quests and fd.Quests.Slots
		local wantRare, wantCommon
		if QB and type(slots) == "table" then
			local journal = type(fd.Journal) == "table" and fd.Journal or {}
			for _, q in pairs(slots) do
				if type(q) == "table" and (tonumber(q.Have) or 0) < (tonumber(q.Need) or 0) and (not F.pool or questHere(q.Id, F.pool)) then
					local okD, def = pcall(QB.Def, q.Id)
					if okD and type(def) == "table" then
						if def.Kind == "Rarity" then
							wantRare = wantRare or q.Id
						elseif def.Kind == "Species" and FC and FC.Fish[def.Filter] then
							if FC.Fish[def.Filter].Rarity == "Common" then wantCommon = wantCommon or q.Id else wantRare = wantRare or q.Id end
						elseif def.Kind == "New" and FC and F.pool then
							local anyC, anyR = false, false
							for _, r in ipairs(FC.Pool(F.pool) or {}) do
								if r.id and not journal[r.id] then if r.rarity == "Common" then anyC = true else anyR = true end end
							end
							if anyC then wantCommon = wantCommon or q.Id elseif anyR then wantRare = wantRare or q.Id end
						end
					end
				end
			end
		end
		local list = {}
		pcall(function()
			for _, id in ipairs(Sup.BaitIds()) do
				if owned(id) > 0 then
					local it = Sup.Items[id] or {}
					list[#list + 1] = {id = id, luck = tonumber(it.Luck) or 1, lure = tonumber(it.Lure) or 1}
				end
			end
		end)
		if #list == 0 then return nil end
		table.sort(list, function(a, b) return a.luck == b.luck and a.lure < b.lure or a.luck < b.luck end)
		local pick, why
		if wantCommon and wantRare then
			pick, why = list[math.max(1, math.ceil(#list / 2))], ("%s ต้องปลาธรรมดา + %s ต้องปลาหายาก → เหยื่อกลาง"):format(wantCommon, wantRare)
		elseif wantCommon then
			pick, why = list[1], ("%s ต้องปลาธรรมดา (เหยื่อดวงสูงทำให้ปลาธรรมดาขึ้นน้อยลง)"):format(wantCommon)
		elseif wantRare then
			pick, why = list[#list], ("%s ต้องปลาหายาก"):format(wantRare)
		else
			pick, why = list[#list], "ไม่มีเควสต้องการความหายากเฉพาะ → ดวงสูงสุด (EXP มากกว่า)"
		end
		if F.autoBaitId ~= pick.id then
			F.autoBaitId = pick.id
			log(("Fishing: เปลี่ยนเหยื่อ → %s (%s)"):format(tostring((Sup.Items[pick.id] or {}).Display or pick.id), why))
		end
		return pick.id
	end
	-- where aggressive mobs are / come back to: live ones in Animal_Live.Aggressors + Animal_SpawnPoints of their kinds
	local SAFE = 70
	local function dangerPts()
		local pts, kinds = {}, {}
		local ag = AnimalLive:FindFirstChild("Aggressors")
		for _, m in ipairs(ag and ag:GetChildren() or {}) do
			local k = m:GetAttribute("Animal")
			if k then kinds[k] = true end
			if mobAlive(m) then pts[#pts + 1] = mobPos(m) end
		end
		local sp = workspace:FindFirstChild("Animal_SpawnPoints")
		for _, p in ipairs(sp and sp:GetChildren() or {}) do
			if p:IsA("BasePart") and kinds[p:GetAttribute("Animal")] then pts[#pts + 1] = p.Position end
		end
		return pts
	end
	local function clearance(pos, pts)
		local best = math.huge
		for _, q in ipairs(pts) do
			local d = flat(q - pos).Magnitude
			if d < best then best = d end
		end
		return best
	end
	F.clearance = function(pos) return clearance(pos, dangerPts()) end
	local function onLava(g, inst)
		local lv = workspace:FindFirstChild("Volcano") and workspace.Volcano:FindFirstChild("Lava")
		if inst and lv and inst:IsDescendantOf(lv) then return true end
		for _, off in ipairs({Vector3.zero, Vector3.new(2, 0, 0), Vector3.new(-2, 0, 0), Vector3.new(0, 0, 2), Vector3.new(0, 0, -2)}) do
			local ok, hit = pcall(Wt.LavaAt, g + off, 2.5)
			if ok and hit == true then return true end
		end
		return false
	end
	-- a shore spot on that water near the anchor (it has to be streamed in): water points ring by ring, then dry
	-- ground 8-28 studs off them from where a cast lands in the same water; 70+ studs from aggressive mobs / their
	-- spawns first, then 40+, then the farthest there is
	local function scanShore(pool, around, rodId)
		local _, hrp = char()
		if not hrp then return nil end
		local minD = tonumber(FCfg.Cast and FCfg.Cast.MIN_DEPTH) or 1
		pcall(function() plr:RequestStreamAroundAsync(around, 5) end)
		local waters = {}
		for r = 0, 200, 9 do
			local n = math.max(1, math.floor(2 * math.pi * r / 9))
			for i = 0, n - 1 do
				local a = i / n * math.pi * 2
				local ok, wp, inst = pcall(Wt.OpenWaterAt, around.X + math.cos(a) * r, around.Z + math.sin(a) * r, around.Y + 80, minD)
				if ok and wp then
					local okP, pl = pcall(Wt.PoolFor, inst, wp, "Grasslands")
					if okP and pl == pool then waters[#waters + 1] = wp end
				end
			end
			if #waters >= 40 then break end
			task.wait()
		end
		table.sort(waters, function(x, y) return flat(x - hrp.Position).Magnitude < flat(y - hrp.Position).Magnitude end)
		-- dry ground next to the water, with its clearance from mobs
		local pts = dangerPts()
		local cands = {}
		for _, wp in ipairs(waters) do
			for _, dd in ipairs({8, 14, 20, 28}) do
				for i = 0, 11 do
					local a = i * math.pi / 6
					local x, z = wp.X + math.cos(a) * dd, wp.Z + math.sin(a) * dd
					local top = Vector3.new(x, wp.Y + 30, z)
					local okG, g, gInst = pcall(Wt.SolidRay, top, Vector3.new(0, -60, 0))
					local okW, wHit = pcall(Wt.WaterRay, top, Vector3.new(0, -60, 0))
					local dry = okG and g and not (okW and wHit and wHit.Y > g.Y - 0.5) and not (pool == "Volcano" and onLava(g, gInst))
					local bad = false
					for _, b in ipairs(F.avoid or {}) do if dry and flat(b.p - g).Magnitude < b.r then bad = true end end
					if dry and not bad and g.Y > wp.Y - 2 and g.Y < wp.Y + 25 then
						cands[#cands + 1] = {g = g, wp = wp, safe = clearance(g, pts)}
					end
				end
			end
		end
		local tested, tries = {}, 0
		for _, need in ipairs({SAFE, 40}) do
			for idx, cd in ipairs(cands) do
				if cd.safe >= need and not tested[idx] then
					tested[idx] = true
					tries += 1
					local stand = cd.g + Vector3.new(0, 3, 0)
					local fake = {Position = stand, CFrame = CFrame.lookAt(stand, Vector3.new(cd.wp.X, stand.Y, cd.wp.Z))}
					local dir = castDir(fake, stand + Vector3.new(0, 4.5, 0), rodId, pool)
					if dir then return {stand.X, stand.Y, stand.Z, dir.X, dir.Z}, cd.safe end
					if tries >= 160 then break end
					if tries % 15 == 0 then task.wait() end
				end
			end
		end
		-- nothing that far from mobs: the farthest spot that works
		table.sort(cands, function(x, y) return x.safe > y.safe end)
		for idx, cd in ipairs(cands) do
			if idx > 40 then break end
			local stand = cd.g + Vector3.new(0, 3, 0)
			local fake = {Position = stand, CFrame = CFrame.lookAt(stand, Vector3.new(cd.wp.X, stand.Y, cd.wp.Z))}
			local dir = castDir(fake, stand + Vector3.new(0, 4.5, 0), rodId, pool)
			if dir then return {stand.X, stand.Y, stand.Z, dir.X, dir.Z}, cd.safe end
			if idx % 10 == 0 then task.wait() end
		end
	end
	-- no spot set in the tab: the quests pick the water (none needs one = the beach); water of that kind in reach
	-- right here = fish here. Returns the spot table, or nil when this tick was spent travelling / scanning.
	local function questSpot(hrp)
		local pool = questPool(hrp)
		if not pool then
			local bd
			for pl, sp in pairs(e.fishPoolSpots) do
				local dd = type(sp) == "table" and flat(Vector3.new(sp[1], 0, sp[3]) - hrp.Position).Magnitude
				if dd and dd < 150 and (not bd or dd < bd) and POOL_TH[pl] and os.clock() > (F.badPool[pl] or 0)
					and (pl ~= "Volcano" or rodSerial(true) ~= nil) then
					pool, bd = pl, dd
				end
			end
			pool = pool or "Beach"
		end
		F.pool = pool
		local _, rid = rodSerial(pool == "Volcano")
		if not rid then F.status = "ไม่มีคันเบ็ดสำหรับ " .. (POOL_TH[pool] or pool) return nil end
		local known = e.fishPoolSpots[pool]
		if type(known) == "table" and pool == "Volcano" and F.lavaOk ~= known then
			local top = Vector3.new(known[1], known[2] + 10, known[3])
			local okG, g, gInst = pcall(Wt.SolidRay, top, Vector3.new(0, -30, 0))
			if okG and g and onLava(g, gInst) then
				e.fishPoolSpots[pool] = nil
				sv()
				log("Fishing: จุดตกลาวาที่จำไว้ยืนบนลาวา (โดนไฟ) → ลืมแล้วหาจุดใหม่")
				known = nil
			elseif okG and g then
				F.lavaOk = known
			end
		end
		if type(known) == "table" then return known end
		local held = hrp.Parent and hrp.Parent:FindFirstChildOfClass("Tool")
		local tipNow = held and held:GetAttribute("FishingRod") and held:FindFirstChild("RodTip", true)
		local originNow = tipNow and (tipNow:IsA("Attachment") and tipNow.WorldPosition or tipNow.Position) or hrp.Position + Vector3.new(0, 4.5, 0)
		local dirHere = castDir(hrp, originNow, rid, pool)
		local inAvoid = false
		for _, b in ipairs(F.avoid or {}) do if flat(b.p - hrp.Position).Magnitude < b.r then inAvoid = true end end
		local hereLava = false
		if pool == "Volcano" then
			local okG, g, gInst = pcall(Wt.SolidRay, hrp.Position + Vector3.new(0, 2, 0), Vector3.new(0, -14, 0))
			hereLava = okG and g ~= nil and onLava(g, gInst)
		end
		if dirHere and not inAvoid and not hereLava and clearance(hrp.Position, dangerPts()) >= SAFE then
			local here = {hrp.Position.X, hrp.Position.Y, hrp.Position.Z, dirHere.X, dirHere.Z}
			e.fishPoolSpots[pool] = here
			sv()
			log(("Fishing: ริมน้ำ %s ตรงนี้ใช้ได้ (ห่างมอน) → จำเป็นจุดตกของน้ำนี้"):format(POOL_TH[pool] or pool))
			return here
		end
		local an, d = nearestAnchor(pool, hrp.Position)
		if not an then F.badPool[pool] = os.clock() + 600 return nil end
		local found, safe
		if d > 150 then
			if d < 400 and os.clock() - (F.scanAt or 0) > 20 then
				F.scanAt = os.clock()
				found, safe = scanShore(pool, hrp.Position, rid)
				if found and safe < SAFE then found = nil end   -- keep going: the anchor side may have a safer edge
			end
			if not found then
				F.status = ("ไปตกที่ %s (ตามเควส)"):format(POOL_TH[pool] or pool)
				st.extStatus = "Auto Fishing: " .. F.status
				travel(an, 140, 90)
				return nil
			end
		else
			F.status = "หาริมน้ำ " .. (POOL_TH[pool] or pool)
			st.extStatus = "Auto Fishing: " .. F.status
			found, safe = scanShore(pool, Vector3.new(an.X, math.min(an.Y, hrp.Position.Y + 40), an.Z), rid)
			if not found then found, safe = scanShore(pool, hrp.Position, rid) end
		end
		if not found then
			F.badN = F.badN or {}
			F.badN[pool] = (F.badN[pool] or 0) + 1
			local mins = math.min(180, 10 * 2 ^ (F.badN[pool] - 1))
			F.badPool[pool] = os.clock() + mins * 60
			log(("Fishing: หาริมน้ำ %s ที่โยนลงได้ไม่เจอ → ข้ามน้ำนี้ %d นาที"):format(POOL_TH[pool] or pool, mins))
			return nil
		end
		e.fishPoolSpots[pool] = found
		sv()
		log(("Fishing: เจอริมน้ำ %s ที่ %.0f, %.0f (ห่างมอน %s stud) → ตกตามเควส"):format(POOL_TH[pool] or pool, found[1], found[3],
			safe and safe < math.huge and ("%.0f"):format(safe) or "ไม่มีมอน"))
		return found
	end
	local function step()
		if not e.fishAuto then
			if st.extBusy == "fish" then st.extBusy = nil; stopMove() end
			F.status = "ปิดอยู่"
			return
		end
		if e.farm or e.towerAuto or e.dungeonAuto or st.tw or st.towerSrv then
			if st.extBusy == "fish" then st.extBusy = nil end
			F.status = "พัก: ปิด Auto Farm / Tower / Dungeon ก่อนถึงจะตกปลา"
			return
		end
		local c, hrp = char()
		if closeRewards() then return end
		if bossBreak(hrp) then return end
		if defendBreak(hrp) then return end
		st.extBusy = "fish"
		st.extStatus = "Auto Fishing: " .. F.status
		if not hrp then F.status = "รอตัวละครเกิด" return end
		if not findCtl() then F.status = "หาระบบตกปลาของเกมไม่เจอ (ถือคันเบ็ดค้างไว้สักครู่)" return end
		hookInput()
		local fs = plr:GetAttribute("_FishingState") or "idle"
		if fs ~= F.lastFs then F.lastFs, F.fsAt = fs, os.clock() end
		if fs == "bite" then
			task.wait(0.1)
			pcall(CTL.press)
			F.status = "ปลากิน → เกี่ยว!"
			return
		elseif fs == "catch" then
			if os.clock() - F.fsAt > 1.2 then pcall(CTL.press) end
			F.status = "ได้ปลา!"
			return
		elseif fs ~= "idle" and fs ~= "off" then
			F.status = ({charge = "ง้างคัน", throw = "โยนเบ็ด", fly = "โยนเบ็ด", wait = "รอปลากิน", hooking = "เกี่ยวเบ็ด", fight = "ดึงปลา (perfect)",
				resolve = "ดึงปลา", reel = "ม้วนสาย"})[fs] or fs
			return
		end
		local fd = fishData()
		-- finished quests -> the fishing post
		if e.fishClaim and fd and fd.Quests and type(fd.Quests.Slots) == "table" then
			F.doneSince = F.doneSince or {}
			local done, ids, busyHere, oldest = {}, {}, false, math.huge
			for i, q in pairs(fd.Quests.Slots) do
				if type(q) == "table" then
					if (tonumber(q.Have) or 0) >= (tonumber(q.Need) or math.huge) then
						F.doneSince[q.Id] = F.doneSince[q.Id] or os.clock()
						oldest = math.min(oldest, F.doneSince[q.Id])
						if os.clock() - (F.claimAt[i] or 0) > 20 then done[#done + 1] = {i = i, id = q.Id}; ids[#ids + 1] = tostring(q.Id) end
					elseif F.pool and questHere(q.Id, F.pool) then
						busyHere = true
					end
				end
			end
			local quest = type(e.fishSpot) ~= "table" and F.pool
			local nearPost = hrp and flat(post() - hrp.Position).Magnitude < 250
			if #done > 0 and (not quest or nearPost or #done >= 2 or not busyHere or os.clock() - oldest > 480) then
				for _, dn in ipairs(done) do F.claimAt[dn.i] = os.clock() end
				F.status = ("เควสเสร็จ (%s) → ไปเคลมที่ร้าน"):format(table.concat(ids, ", "))
				st.extStatus = "Auto Fishing: " .. F.status
				if travel(post(), 7, 90) then
					for _, dn in ipairs(done) do
						pcall(function() FR.QuestClaim:FireServer(dn.i) end)
						task.wait(1.5)
						F.doneSince[dn.id] = nil
						log(("Fishing: เคลมเควส %s"):format(tostring(dn.id)))
					end
				end
				return
			elseif #done > 0 and F.heldNote ~= ids[1] then
				F.heldNote = ids[1]
				log(("Fishing: เควส %s เสร็จ → ยังทำเควสอื่นที่ %s ได้ เก็บไว้เคลมทีเดียว (ไม่เดินไปร้านทุกเควส)"):format(ids[1], POOL_TH[F.pool] or F.pool))
			end
		end
		-- sell quests (QuestBoard kinds Sell = fish count, SellCoins = coins from fish): sell the cheapest fish until the
		-- quest is just met, only once we hold enough for it (never the whole bag); the claim step above turns it in
		if e.fishSellQuest and QB and fd and fd.Quests and type(fd.Quests.Slots) == "table" then
			for _, q in pairs(fd.Quests.Slots) do
				local okD, def = pcall(QB.Def, type(q) == "table" and q.Id)
				local left = okD and type(def) == "table" and (tonumber(q.Need) or 0) - (tonumber(q.Have) or 0) or 0
				if left > 0 and (def.Kind == "Sell" or def.Kind == "SellCoins") and os.clock() > (F.sellWait[q.Id] or 0) then
					local batch, n, coins, enough = sellPlan(left, def.Kind == "SellCoins")
					if enough and n > 0 then
						F.sellWait[q.Id] = os.clock() + 8
						F.status = ("เควส %s: ขายปลา %d ตัว (~%d เหรียญ)"):format(tostring(q.Id), n, coins)
						st.extStatus = "Auto Fishing: " .. F.status
						pcall(function() SellRequest:FireServer(batch) end)
						log(("Fishing: เควส %s → ขายปลาถูกสุด %d ตัว ได้ ~%d เหรียญ (ต้องการ %d%s)"):format(tostring(q.Id), n, coins, left,
							def.Kind == "SellCoins" and " เหรียญ" or " ตัว"))
						task.wait(1.5)
						return
					end
					-- not enough fish yet: keep fishing, look again in a minute
					F.sellWait[q.Id] = os.clock() + 60
				end
			end
		end
		-- a Fish Trader deal we can pay -> onto his pad, trade, back to the spot next tick
		if e.fishTrade then
			local o, wk = tradeReady()
			local pad = o and traderPad()
			if o and pad and flat(pad - hrp.Position).Magnitude < 300 then
				F.tradeWait[wk] = os.clock() + 60
				local what = ("%s x%s"):format(tostring(o.Key), tostring(o.Amount))
				F.status = "Fish Trader: ไปแลก " .. what
				st.extStatus = "Auto Fishing: " .. F.status
				if goTo(pad, 2.5, 45) then
					task.wait(0.6)
					local ft0 = traderData()
					local rep0 = tonumber(ft0 and ft0.Reputation) or 0
					F.tradeReply = nil
					pcall(function() TRR:FireServer(o.Key) end)
					local t0 = os.clock()
					while not F.tradeReply and os.clock() - t0 < 6 do task.wait(0.1) end
					local r = F.tradeReply
					if r and r.ok then
						task.wait(0.5)
						local ft1 = traderData()
						F.trades += 1
						F.tradeWait[wk] = os.clock() + 2
						log(("Fish Trader: แลก %s สำเร็จ (rep %d → %d)"):format(what, rep0, tonumber(ft1 and ft1.Reputation) or rep0))
					else
						local why = r and tostring(r.why) or "ไม่มีคำตอบ"
						pcall(function() why = why .. " · " .. tostring(TC.ReasonText(r.why)) end)
						F.tradeWait[wk] = os.clock() + 600
						log("Fish Trader: แลกไม่ผ่าน " .. what .. " (" .. why .. ")")
					end
				end
				return
			end
		end
		-- the spot: set in the tab; none set = the quests pick the water
		local spotT
		if type(e.fishSpot) == "table" then
			F.pool = nil
			spotT = e.fishSpot
		else
			spotT = questSpot(hrp)
			if not spotT then return end
		end
		F.spotT = spotT
		local spot = Vector3.new(spotT[1], spotT[2], spotT[3])
		if type(e.fishSpot) == "table" and traderNear(spot) then
			local _, rid = rodSerial()
			local moved = offTrader(spot, rid)
			if moved ~= spot then
				e.fishSpot = {moved.X, moved.Y, moved.Z, e.fishSpot[4], e.fishSpot[5]}
				sv()
				log("Fishing: จุดตกปลาทับแท่น Fish Trader → ย้ายออกมา")
				return
			end
		end
		if flat(spot - hrp.Position).Magnitude > 5 then
			F.status = F.pool and ("เดินไปริมน้ำ " .. (POOL_TH[F.pool] or F.pool)) or "เดินไปจุดตกปลา"
			st.extStatus = "Auto Fishing: " .. F.status
			local _, hNow = char()
			if not travel(spot, 4, 60) and F.pool and spotT == e.fishPoolSpots[F.pool] and hNow
				and flat(spot - (select(2, char()) or hNow).Position).Magnitude < 120 then
				-- a shore spot we never reach: forget it, find another next time
				F.miss = (F.miss or 0) + 1
				if F.miss >= 3 then
					F.miss = 0
					F.avoid = F.avoid or {}
					table.insert(F.avoid, {p = spot, r = 40})
					e.fishPoolSpots[F.pool] = nil
					sv()
					F.unreach = F.unreach or {}
					F.unreach[F.pool] = (F.unreach[F.pool] or 0) + 1
					if F.unreach[F.pool] >= 2 then
						F.unreach[F.pool] = 0
						F.badN = F.badN or {}
						F.badN[F.pool] = (F.badN[F.pool] or 0) + 1
						local mins = math.min(180, 10 * 2 ^ (F.badN[F.pool] - 1))
						F.badPool[F.pool] = os.clock() + mins * 60
						log(("Fishing: เดินไปริมน้ำ %s ไม่ถึง 2 จุดแล้ว → ข้ามน้ำนี้ %d นาที"):format(POOL_TH[F.pool] or F.pool, mins))
					else
						log("Fishing: เดินไปริมน้ำนี้ไม่ถึง → หาจุดใหม่")
					end
				end
			end
			return
		end
		F.miss = 0
		stopMove()
		-- rod in hand
		local serial, rodId = rodSerial(F.pool == "Volcano")
		if not serial then F.status = "ไม่มีคันเบ็ด" return end
		local tool = c:FindFirstChildOfClass("Tool")
		if not (tool and tool:GetAttribute("FishingRod") == rodId) then
			rodOnBar(serial)
			pcall(function() InvRemotes.EquipRequest:FireServer(serial) end)
			F.status = "หยิบคันเบ็ด " .. rodId
			task.wait(1)
			return
		end
		-- bait / charm
		local bait = (e.fishBait == "" and autoBait()) or baitToUse()
		if bait and fd and fd.Bait ~= bait and os.clock() - (F.baitAt or 0) > 5 then
			F.baitAt = os.clock()
			pcall(function() FR.Request:FireServer("Bait", bait) end)
		end
		if e.fishCharm and fd and (tonumber(fd.LuckUntil) or 0) < workspace:GetServerTimeNow() and owned("LuckyCharm") > 0
			and os.clock() - (F.charmAt or 0) > 30 then
			F.charmAt = os.clock()
			local cs
			for sr, it in pairs((invData() or {}).Inventory and invData().Inventory.Materials or {}) do if it.Id == "LuckyCharm" then cs = sr end end
			if cs then
				F.status = "ใช้ Lucky Charm"
				pcall(function() InvRemotes.EquipRequest:FireServer(cs) end)
				local t0 = os.clock()
				while os.clock() - t0 < 2 do
					local held = c:FindFirstChildOfClass("Tool")
					if held and not held:GetAttribute("FishingRod") then break end
					task.wait(0.1)
				end
				pcall(function() FR.Request:FireServer("Charm") end)
				task.wait(0.8)
				pcall(function() InvRemotes.EquipRequest:FireServer(serial) end)
				task.wait(0.8)
				local fd2 = fishData()
				log((fd2 and (tonumber(fd2.LuckUntil) or 0) > workspace:GetServerTimeNow()) and "Fishing: ใช้ Lucky Charm (ดวง x1.5 · 10 นาที)"
					or "Fishing: ใช้ Lucky Charm ไม่ผ่าน")
				return
			end
		end
		if closeMenus() then return end
		-- cast like a player: press, hold until the power bar is full (the perfect window), aim at the water, release
		local tip = tool:FindFirstChild("RodTip", true)
		local origin = tip and (tip:IsA("Attachment") and tip.WorldPosition or tip.Position) or (hrp.Position + Vector3.new(0, 4.5, 0))
		local dir = castDir(hrp, origin, rodId, F.pool)
		if not dir then
			if F.pool and spotT == e.fishPoolSpots[F.pool] then
				e.fishPoolSpots[F.pool] = nil
				sv()
				log("Fishing: จุดริมน้ำนี้โยนไม่ลงน้ำที่ต้องการ → หาจุดใหม่")
				return
			end
			if type(e.fishSpot) ~= "table" then
				F.avoid = F.avoid or {}
				table.insert(F.avoid, {p = hrp.Position, r = 10})
				if F.pool and e.fishPoolSpots[F.pool] then e.fishPoolSpots[F.pool] = nil; sv() end
				log("Fishing: ตรงนี้โยนไม่ถึงน้ำ → หาจุดใหม่")
				return
			end
			F.status = "หาน้ำไม่เจอจากจุดนี้ (ตั้งจุดใหม่ริมน้ำ หันหน้าเข้าหาน้ำ)"
			return
		end
		c:PivotTo(CFrame.lookAt(hrp.Position, hrp.Position + dir))
		task.wait(0.1)
		F.status = "ง้างคัน"
		pcall(CTL.press)
		if plr:GetAttribute("_FishingState") ~= "charge" then return end
		local fill = tonumber(plr:GetAttribute("_FishFillTime")) or (FCfg.Cast.POWER_FILL or 0.8)
		task.wait(fill + 0.12)
		local cam = workspace.CurrentCamera
		if cam then
			local cp = cam.CFrame.Position
			cam.CFrame = CFrame.lookAt(cp, cp + dir + Vector3.new(0, -0.2, 0))
		end
		if plr:GetAttribute("_FishingState") == "charge" then pcall(CTL.throw) end
		F.status = "โยนเบ็ด"
	end
	task.spawn(function()
		while alive() do
			task.wait(0.25)
			local ok, err = pcall(step)
			if not ok then F.status = "error: " .. tostring(err) end
		end
	end)

	local FiTab = TG:Tab({Name = "Fishing", Image = "rbxassetid://10723346959"})
	local FL = FiTab:Section({Side = "Left"})
	FL:Header({Text = "ตกปลาอัตโนมัติ"})
	FL:Toggle({Name = "Auto Fishing (โยน · เกี่ยว · ดึงแบบ Perfect · ตกตรงที่ยืนถ้ามีน้ำ)", Default = e.fishAuto, Callback = function(v)
		e.fishAuto = v
		if not v then F.state = "idle" end
		if v then
			log(type(e.fishSpot) == "table" and "Fishing: ตกที่จุดที่ตั้งไว้" or "Fishing: ไม่ได้ตั้งจุด → ตกตามเควส (ไม่มีเควสที่ต้องไปน้ำอื่น = ชายหาด)")
		end
		sv()
	end}, "PLFishAuto")
	FL:Button({Name = "ตั้งจุดตกปลา = ตรงที่ยืน (ยืนริมน้ำ หันหน้าเข้าหาน้ำ)", Callback = function()
		local _, hrp = char()
		if not hrp then return end
		local lv = flat(hrp.CFrame.LookVector)
		local _, rid = rodSerial()
		local at = offTrader(hrp.Position, rid)
		e.fishSpot = {at.X, at.Y, at.Z, lv.X, lv.Z}
		sv()
		log(("Fishing: ตั้งจุดตกปลาที่ %.0f, %.0f, %.0f%s"):format(at.X, at.Y, at.Z, at ~= hrp.Position and " (ขยับออกจากแท่น Trader)" or ""))
	end})
	FL:Button({Name = "ล้างจุดตกปลา → ตกตามเควสเอง (ไปน้ำที่เควสต้องการ)", Callback = function()
		e.fishSpot = nil
		F.here, F.spotT = nil, nil
		sv()
		log("Fishing: ล้างจุดตกปลาแล้ว → ตกตามเควส")
	end})
	local baitOpts, baitKey = {"อัตโนมัติ ตามเควส (ต้องปลาหายาก → ดวงสูง · ต้องปลาธรรมดา → Worm)"}, {}
	pcall(function()
		for _, id in ipairs(Sup.BaitIds()) do
			local it = Sup.Items[id] or {}
			local lab = ("%s · %s"):format(tostring(it.Display or id), tostring(it.Effect or ""))
			baitOpts[#baitOpts + 1] = lab
			baitKey[lab] = id
			baitKey[id] = lab
		end
	end)
	FL:Dropdown({Name = "เหยื่อ", Multi = false, Required = true, Options = baitOpts,
		Default = table.find(baitOpts, baitKey[e.fishBait]) or 1,
		Callback = function(v) e.fishBait = baitKey[v] or ""; sv() end}, "PLFishBait")
	local rodOpts, rodKey = {"ดีที่สุดที่มี (อัตโนมัติ)"}, {}
	pcall(function()
		local list = {}
		for id, def in pairs(Rods.Rods or {}) do list[#list + 1] = {id = id, luck = tonumber(def.Luck) or 1, name = def.Display or id, lava = def.LavaOnly} end
		table.sort(list, function(a, b) return a.luck < b.luck end)
		for _, r in ipairs(list) do
			local lab = ("%s · ดวง x%.2f%s"):format(tostring(r.name), r.luck, r.lava and " · ลาวาเท่านั้น" or "")
			rodOpts[#rodOpts + 1] = lab
			rodKey[lab] = r.id
			rodKey[r.id] = lab
		end
	end)
	FL:Dropdown({Name = "คันเบ็ด", Multi = false, Required = true, Options = rodOpts,
		Default = table.find(rodOpts, rodKey[e.fishRod]) or 1,
		Callback = function(v) e.fishRod = rodKey[v] or ""; sv() end}, "PLFishRod")
	FL:Toggle({Name = "Auto Claim Quest ตกปลา (เดินไปเคลมที่ร้านแล้วกลับมาตกต่อ)", Default = e.fishClaim, Callback = function(v) e.fishClaim = v; sv() end}, "PLFishClaim")
	FL:Toggle({Name = "└ ทำเควสขายปลา (ขายปลาถูกสุดแค่พอดีเป้า แล้วเคลม)", Default = e.fishSellQuest, Callback = function(v) e.fishSellQuest = v; sv() end}, "PLFishSellQ")
	FL:Toggle({Name = "ใช้ Lucky Charm อัตโนมัติ (ดวง x1.5 · 10 นาที/อัน)", Default = e.fishCharm, Callback = function(v) e.fishCharm = v; sv() end}, "PLFishCharm")
	FL:Header({Text = "Fish Trader"})
	FL:Toggle({Name = "Auto แลกของกับ Fish Trader (เก็บเวล Trader)", Default = e.fishTrade, Callback = function(v) e.fishTrade = v; sv() end}, "PLFishTrade")
	FL:Toggle({Name = "└ ดีลที่ขอไม้/แร่ด้วย ก็แลก", Default = e.fishTradeMats, Callback = function(v) e.fishTradeMats = v; sv() end}, "PLFishTradeMats")
	local tradeOpts, tradeKey = {}, {}
	pcall(function()
		local list = {}
		for k, o in pairs(TC.Outputs or {}) do list[#list + 1] = {k = k, o = o} end
		table.sort(list, function(a, b) return (a.o.Tier or 1) == (b.o.Tier or 1) and a.k < b.k or (a.o.Tier or 1) < (b.o.Tier or 1) end)
		for _, r in ipairs(list) do
			local lab = ("%s x%d (tier %d)"):format(tostring(r.o.Id or r.k), tonumber(r.o.Amount) or 1, tonumber(r.o.Tier) or 1)
			tradeOpts[#tradeOpts + 1] = lab
			tradeKey[lab] = r.k
			tradeKey[r.k] = lab
		end
	end)
	FL:Dropdown({Name = "└ ของที่จะแลก (ไม่เลือก = ทุกอย่าง)", Multi = true, Required = false, Options = tradeOpts,
		Default = (function() local d = {} for k in pairs(e.fishTradePick) do if tradeKey[k] then d[#d + 1] = tradeKey[k] end end return d end)(),
		Callback = function(v)
			local m = {}
			if type(v) == "table" then
				for k, on in pairs(v) do
					local lab = (type(k) == "string" and on == true) and k or (type(on) == "string" and on) or nil
					if lab and tradeKey[lab] then m[tradeKey[lab]] = true end
				end
			end
			e.fishTradePick = m
			sv()
		end}, "PLFishTradePick")
	FL:Label({Text = "แลกเฉพาะตอนจ่ายได้ครบ · ไม่ใช้ของที่ล็อก/ติดดาว · ไม่ใช้เหรียญ\nเดินไปแท่น Trader แลกแล้วกลับมาตกต่อ"})
	FL:Label({Text = "ปิด Auto Farm / Tower / Dungeon ก่อนเปิดตกปลา\nจุดตกปลาจำไว้: ตาย/หลุดแล้วเดินกลับมาเอง"})
	local FRs = FiTab:Section({Side = "Right"})
	FRs:Header({Text = "สถานะตกปลา"})
	local fLbl = FRs:Label({Text = "-"})
	F.modeText = function()
		if type(e.fishSpot) == "table" then return "จุด: ตั้งเอง" end
		return "จุด: ตามเควส → " .. (POOL_TH[F.pool or "Beach"] or tostring(F.pool))
	end
	task.spawn(function()
		while alive() do
			pcall(function()
				local fd = fishData() or {}
				local qs = {}
				for i, q in pairs(type(fd.Quests) == "table" and type(fd.Quests.Slots) == "table" and fd.Quests.Slots or {}) do
					if type(q) == "table" then qs[#qs + 1] = ("%d) %s %s/%s"):format(i, tostring(q.Id), tostring(q.Have), tostring(q.Need)) end
				end
				table.sort(qs)
				local _, rodId = rodSerial()
				local tl = ""
				pcall(function()
					local ft = traderData()
					local rp = tonumber(ft.Reputation) or 0
					local tier = TC.TierFor(rp)
					local left = 0
					for _, o in pairs(ft.Offers or {}) do left += tonumber(o.Remaining) or 0 end
					local nxt = (TC.TIERS[tier + 1] or {}).Rep
					local mins = math.max(0, math.floor(((tonumber(ft.NextRestockAt) or 0) - workspace:GetServerTimeNow()) / 60))
					tl = ("\nFish Trader: %s · rep %d%s · แลกแล้ว %d · ดีลเหลือ %d · รีสต็อก %d นาที"):format(tostring(TC.TIERS[tier].Name), rp,
						nxt and ("/" .. nxt) or "", F.trades, left, mins)
				end)
				fLbl:UpdateName((F.modeText() .. "\n%s\nจับได้ %d ตัว (perfect %d) · ล่าสุด %s\nคัน %s · เหยื่อ %s (เหลือ %d)%s%s\nเควส:\n%s"):format(F.status, F.catches, F.perfect, F.last,
					tostring(rodId), tostring(fd.Bait), fd.Bait and owned(fd.Bait) or 0, F.why and ("\nล่าสุดที่ไม่ผ่าน: " .. F.why) or "", tl,
					#qs > 0 and table.concat(qs, "\n") or "-"))
			end)
			task.wait(1)
		end
	end)
end)()

-- ------------------------------------------------------------------ no mounts
-- The bot never rides (user: walk / run only). If the character ends up on a mount (the player got on), the walk
-- step gets off by drawing the fighting weapon (the game drops you off the mount).
;(function()
	local lastOff = 0
	st.dismount = function()
		if os.clock() - lastOff < 1.5 then return end
		lastOff = os.clock()
		local w = st.weaponSerial
		pcall(function() w = w or invData().Equipped.Weapon end)
		if w then pcall(function() InvRemotes.EquipRequest:FireServer(w) end) end
	end
	-- Ignarok's Rift (DemonLord_Engine.Config.Rift): every 20 min a rift opens for 10 min at a random mob spawn in the
	-- volcano (radius 26); a Level 300+ player 5 s inside is pulled into the Demon Lord arena (-6500, 400, 4500). The
	-- farm walked into one at 08:32 and died there. Its visuals live in workspace._DemonLordRiftLocal -> st.rift
	-- (centre), a NavMap hazard while open, wanted() ignores mobs in it and the main loop steps out of it
	task.spawn(function()
		local lastKey
		while alive() do
			task.wait(1)
			local p
			pcall(function()
				local folder = workspace:FindFirstChild("_DemonLordRiftLocal")
				local sum, n = Vector3.zero, 0
				for _, d in ipairs(folder and folder:GetDescendants() or {}) do
					if d:IsA("BasePart") and d.Size.Magnitude < 200 and d.Position.Magnitude < 20000 then sum += d.Position; n += 1 end
				end
				if n > 0 then p = sum / n end
			end)
			-- the arena itself is not a rift: ignore anything over there
			if p and (p - Vector3.new(-6500, 400, 4500)).Magnitude < 1500 then p = nil end
			st.rift = p
			local key = p and ("%d,%d"):format(p.X // 20, p.Z // 20) or "none"
			if key ~= lastKey then
				lastKey = key
				for i = #Nav.hazards, 1, -1 do if Nav.hazards[i].rift then table.remove(Nav.hazards, i) end end
				if p then table.insert(Nav.hazards, {cf = CFrame.new(p), half = Vector3.new(30, 80, 30), r = 30, rift = true}) end
				for _, m in pairs(Nav.maps) do m.hz = nil end
				path.wps = nil
				if p then log(("ประตู Ignarok's Rift เปิดที่ %.0f, %.0f → ไม่เข้าใกล้"):format(p.X, p.Z)) end
			end
		end
	end)
	-- the server-side hand check (st.fixHeld) every second, not only right before a swing: after a warp the Map stayed
	-- "held" for 15 s while we walked up to Skullcrab, and the first swings there were wasted
	task.spawn(function()
		while alive() do
			task.wait(1)
			if st.fixHeld then st.fixHeld() end
		end
	end)
end)()

-- ------------------------------------------------------------------ boss trips
-- A boss far away isn't streamed in (no model to target), but its sign was seen saying "alive" (e.bossTimes[kind] with
-- the sign position). Picked + alive + within bossTrip studs -> ride there; once close the model streams in and
-- bossTarget() takes over. Nothing there 25 s after arriving (someone killed it) -> forget that sign for 3 min.
;(function()
	if type(e.bossTrip) ~= "number" then e.bossTrip = 1500 end
	local AC
	pcall(function() AC = require(RS.Animal_Engine.Config) end)
	local near, failed = {}, {}
	st.tripFail = function(kind, secs) failed[kind] = os.clock() + (secs or 120) end
	-- ride toward a boss sign; no progress for 30 s: 1st time walk our footsteps back, 2nd time warp to the town
	-- nearest the boss and start over from there, 3rd time give that boss up for 3 min
	local prog = {}
	st.tripMove = function(trip)
		local now = os.clock()
		local pr = prog[trip.kind]
		local _, hh = char()
		local here = hh and hh.Position or Vector3.zero
		-- progress = actually travelling (40+ studs since the last check), not the straight distance: the way up the
		-- volcano first goes east, away from Inferno Rex, and the old rule backed us off at the foot of the pass
		if not pr or trip.d < pr.best - 15 or (pr.p and (here - pr.p).Magnitude > 40) then
			prog[trip.kind] = {best = math.min(trip.d, pr and pr.best or math.huge), at = now, n = pr and pr.n or 0, p = here}
		elseif now - pr.at > 30 then
			pr.n += 1
			pr.at, pr.best, pr.p = now, trip.d, here
			if pr.n == 1 then
				backtrack.i = #trail
				backtrack.stop = math.max(1, #trail - 25)
				backtrack.untilT = now + 15
				path.wps = nil
				log(("ไปหา %s ไม่คืบหน้า → ถอยตามรอยเท้า"):format(trip.kind))
			elseif pr.n >= 2 and pr.n <= 5 then
				-- warp to the town nearest the boss and start over; in combat the warp is refused -> just wait and
				-- try again on the next round instead of giving the boss up (we dropped Inferno Rex that way)
				if st.tryWarp and st.tryWarp(trip.pos, true) then
					pr.n = 0
					log(("ไปหา %s ติด → วาร์ปไปเมืองที่ใกล้บอสแล้วเริ่มใหม่"):format(trip.kind))
				else
					pr.at = now - 20   -- re-check in ~10 s
					log(("ไปหา %s ติด → รอวาร์ป (ยังติดสถานะต่อสู้)"):format(trip.kind))
				end
			else
				prog[trip.kind] = nil
				failed[trip.kind] = now + 180
				log(("ไปหา %s ไม่ถึง → ข้ามบอสนี้ 3 นาที"):format(trip.kind))
				return
			end
		end
		moveTo(trip.pos)
	end
	st.bossDue = function()
		if not e.bossHunt then return nil end
		for kind in pairs(e.bossPick) do
			local bt = e.bossTimes and e.bossTimes[kind]
			local due = bt and (bt.alive or ((tonumber(bt.at) or 0) > 0 and bt.at <= workspace:GetServerTimeNow()))
			if due and type(bt.pos) == "table" and os.clock() > (failed[kind] or 0) then
				local lethal = false
				if e.bossSafe and AC then
					pcall(function()
						local _, _, hum = char()
						lethal = (tonumber(AC.Get(kind).Damage) or 0) >= (hum and hum.MaxHealth or 1) * 0.9
					end)
				end
				local pp = Vector3.new(bt.pos[1], bt.pos[2], bt.pos[3])
				if not lethal and (st.warpReach and st.warpReach(pp) or math.huge) <= e.bossTrip then return kind end
			end
		end
		return nil
	end
	st.bossUnknown = function()
		if not e.bossHunt then return nil end
		-- going out of a Savanna dungeon lands in the Savanna, whose map knows nothing about main-island bosses
		local wk = workspace:GetAttribute("World")
		if wk ~= nil and wk ~= "Main" then return nil end
		if os.time() - (tonumber(e.bossUnknownAt) or 0) < 1800 then return nil end
		for kind in pairs(e.bossPick) do
			local bt = e.bossTimes and e.bossTimes[kind]
			if not bt or (not bt.alive and (tonumber(bt.at) or 0) <= 0) then return kind end
		end
		return nil
	end
	-- Auto Boss alone, nothing up: the spot to wait at = next to the sign of the picked boss that respawns first, if it is
	-- within bossRange (same area). nil once we are within 20 studs of it.
	st.bossWaitSpot = function(hrp)
		if not e.bossHunt or st.tw then return nil end
		local best, bestAt, bestKind
		for kind in pairs(e.bossPick) do
			local bt = e.bossTimes and e.bossTimes[kind]
			if bt and type(bt.pos) == "table" and not bt.alive then
				local p = Vector3.new(bt.pos[1], bt.pos[2], bt.pos[3])
				local at = tonumber(bt.at) or math.huge
				if flat(p - hrp.Position).Magnitude <= (tonumber(e.bossRange) or 500) and (not bestAt or at < bestAt) then
					best, bestAt, bestKind = p, at, kind
				end
			end
		end
		if not best then return nil end
		local v = flat(hrp.Position - best)
		if v.Magnitude <= 20 then return nil end
		return best + v.Unit * 15, bestKind, v.Magnitude
	end
	st.bossTrip = function(hrp)
		-- also from the Savanna world: the warp to a main-island town is a far-world teleport (st.tryWarp)
		if not e.bossHunt or st.tw then return nil end
		local best
		for kind in pairs(e.bossPick) do
			local bt = e.bossTimes and e.bossTimes[kind]
			-- alive by the sign, or its respawn time has passed (the far sign may not have updated yet): go and look
			local due = bt and (bt.alive or ((tonumber(bt.at) or 0) > 0 and bt.at <= workspace:GetServerTimeNow()))
			if due and type(bt.pos) == "table" and os.clock() > (failed[kind] or 0) then
				local lethal = false
				if e.bossSafe and AC then
					pcall(function()
						local _, _, hum = char()
						lethal = (tonumber(AC.Get(kind).Damage) or 0) >= (hum and hum.MaxHealth or 1) * 0.9
					end)
				end
				local p = Vector3.new(bt.pos[1], bt.pos[2], bt.pos[3])
				local d = flat(p - hrp.Position).Magnitude
				-- reachable = ride straight, or warp to the nearest town and ride from there (whichever is shorter)
				local dEff = math.min(d, st.warpReach and st.warpReach(p) or math.huge)
				if not lethal and dEff <= e.bossTrip then
					if d < 100 then
						near[kind] = near[kind] or os.clock()
						if os.clock() - near[kind] > 25 then
							failed[kind], near[kind] = os.clock() + 180, nil
							bt.alive = false
							if (tonumber(bt.at) or 0) <= workspace:GetServerTimeNow() then bt.at = workspace:GetServerTimeNow() + 180 end
							log(("ไปถึงป้าย %s แล้วไม่เจอบอส (คนอื่นตีไปแล้ว?) → ข้าม 3 นาที"):format(kind))
						elseif not best or d < best.d then
							best = {pos = p, kind = kind, d = d}
						end
					else
						near[kind] = nil
						if not best or d < best.d then best = {pos = p, kind = kind, d = d} end
					end
				end
			end
		end
		return best
	end
end)()

-- ------------------------------------------------------------------ World Map warp
-- Map_Engine: Travel:FireServer(destId) while HOLDING the Map tool (else TravelResult {ok=false, reason="nomap"}),
-- "here" = closer than MIN_TRIP. Only discovered destinations (player attr MapDiscovered), cooldown in MapTravelReadyAt
-- (server epoch). A long walk (> warpMin studs) whose goal is much nearer a destination than we are -> warp there.
;(function()
	local MapC, MapR
	pcall(function() MapC = require(RS.Map_Engine.Config); MapR = RS.Map_Engine.Remotes end)
	if not (MapC and MapR) then return end
	if e.warpOn == nil then e.warpOn = true end
	if type(e.warpMin) ~= "number" then e.warpMin = 500 end
	local lastTry, quietUntil, lastRes = 0, 0, nil
	pcall(function()
		MapR.TravelResult.OnClientEvent:Connect(function(a) lastRes = a end)
	end)
	local ItemReg
	pcall(function() ItemReg = require(RS.Inventory_Engine.Modules.ItemRegistry) end)
	local function travelStone()
		local def = ItemReg and ItemReg.Map
		return type(def) == "table" and not def.Equippable
	end
	local NAMES = {}
	for id, d in pairs(MapC.Destinations or {}) do NAMES[id] = d.name or id end
	-- how far `goal` is from the nearest discovered warp point (boss trips count warp + ride, not a straight ride)
	st.warpReach = function(goal)
		if not e.warpOn then return math.huge end
		local disc = {}
		for id in tostring(plr:GetAttribute(MapC.DISCOVERED_ATTR) or ""):gmatch("[^,%s]+") do disc[id] = true end
		local best = math.huge
		for id, dest in pairs(MapC.Destinations or {}) do
			if disc[id] and typeof(dest.pos) == "Vector3" then best = math.min(best, flat(dest.pos - goal).Magnitude) end
		end
		return best
	end
	-- taking damage counts as combat too
	local function hookHurt(c)
		local hum = c:WaitForChild("Humanoid", 10)
		if not hum then return end
		local last = hum.Health
		hum.HealthChanged:Connect(function(h)
			if h < last - 1 then st.combatAt = os.clock(); st.hurtAt = os.clock() end
			last = h
		end)
	end
	if plr.Character then task.spawn(hookHurt, plr.Character) end
	plr.CharacterAdded:Connect(hookHurt)
	local LOCK = (tonumber(MapC.COMBAT_LOCK) or 8) + 0.7
	st.tryWarp = function(goal, force)
		if not e.warpOn or manual() or (st.towerSrvNow and st.towerSrvNow()) then return false end
		-- in combat: no warp yet (the trip keeps riding away meanwhile; riding never swings)
		if os.clock() - (st.combatAt or 0) < LOCK then st.warpWaiting = true return false end
		st.warpWaiting = nil
		local now = os.clock()
		if not force and (now - lastTry < 4 or now < quietUntil) then return false end
		local c, hrp, hum = char()
		if not hrp or hum.Health <= 0 then return false end
		local d = flat(goal - hrp.Position).Magnitude
		if d < e.warpMin and not force then return false end
		if (tonumber(plr:GetAttribute(MapC.READY_ATTR)) or 0) > workspace:GetServerTimeNow() then return false end
		-- the Map is an inventory item (Materials "Map"); it's only a Tool in the Backpack while it sits on the hotbar
		local map = plr.Backpack:FindFirstChild("Map") or c:FindFirstChild("Map")
		local mapSerial
		if not map then
			local d = invData()
			for serial, it in pairs(d and d.Inventory and d.Inventory.Materials or {}) do
				if type(it) == "table" and it.Id == "Map" then mapSerial = serial break end
			end
			if not mapSerial then quietUntil = now + 60 return false end
		end
		local disc = {}
		for id in tostring(plr:GetAttribute(MapC.DISCOVERED_ATTR) or ""):gmatch("[^,%s]+") do disc[id] = true end
		local best, bd
		for id, dest in pairs(MapC.Destinations or {}) do
			-- not back to the town we just warped to: riding out of Jungle Village toward the volcano pass first goes
			-- away from Rex, and we warped straight back again and again
			local recent = st.warpedTo and st.warpedTo.id == id and os.clock() - st.warpedTo.at < 120
			if disc[id] and not recent and typeof(dest.pos) == "Vector3" and flat(dest.pos - hrp.Position).Magnitude > (MapC.MIN_TRIP or 45) + 5 then
				local dd = flat(dest.pos - goal).Magnitude
				-- only worth it when it cuts the walk a lot
				-- warps are free (30 s cooldown): worth it once they save 150 studs (riding around cliffs costs more)
				if (force or dd < d - 150) and (not bd or dd < bd) then best, bd = id, dd end
			end
		end
		if not best then quietUntil = now + 15 return false end
		lastTry = now
		stopMove()
		-- riding blocks the warp (the first try from the dragon did nothing and cost a 30 s retry): get off first
		if c:GetAttribute("Mounted") == true and st.dismount then
			st.dismount()
			for _ = 1, 15 do
				task.wait(0.1)
				if c:GetAttribute("Mounted") ~= true then break end
			end
			task.wait(0.3)
		end
		-- a refused warp (combat / no answer) puts this back, so the same town is tried again, not the next-best one
		local prevTo = st.warpedTo
		local far = false
		pcall(function() far = MapC.IsFarStop(best) == true end)
		if far then
			local voy = RS:FindFirstChild("Voyage_Engine") and RS.Voyage_Engine:FindFirstChild("Remotes") and RS.Voyage_Engine.Remotes:FindFirstChild("Voyage")
			if not voy then quietUntil = now + 60 return false end
			st.warpedTo = {id = best, at = os.clock()}
			log(("วาร์ปข้ามโลก → %s (เดินเองไกล %.0f stud)"):format(NAMES[best], d))
			st.status = ("วาร์ปข้ามโลกไป %s"):format(NAMES[best])
			pcall(function() voy:FireServer("Teleport", best) end)
			-- the other world is another server: this copy of the script ends with the teleport
			local p0 = hrp.Position
			local t0 = os.clock()
			while os.clock() - t0 < 12 and alive() do
				task.wait(0.5)
				local _, h = char()
				if h and (h.Position - p0).Magnitude > 200 then return true end
			end
			log(("วาร์ปข้ามโลกไป %s ไม่สำเร็จ"):format(NAMES[best]))
			st.warpedTo = prevTo
			quietUntil = os.clock() + 30
			return false
		end
		if travelStone() then
			local p0 = hrp.Position
			st.warpedTo = {id = best, at = os.clock()}
			log(("วาร์ปด้วย Travel Stone → %s (เดินเองไกล %.0f stud · จากจุดวาร์ปเหลือ %.0f)"):format(NAMES[best], d, bd))
			st.status = ("วาร์ปไป %s"):format(NAMES[best])
			local moved = false
			pcall(function() MapR.MapOpen:FireServer(true) end)
			task.wait(0.5)
			lastRes = nil
			pcall(function() MapR.Travel:FireServer(best) end)
			local t0 = os.clock()
			while os.clock() - t0 < 7 do
				task.wait(0.25)
				if type(lastRes) == "table" and lastRes.ok == false then break end
				local _, h = char()
				if h and (h.Position - p0).Magnitude > 100 then moved = true; task.wait(1.2) break end
			end
			pcall(function() MapR.MapOpen:FireServer(false) end)
			if not moved then
				local why = type(lastRes) == "table" and tostring(lastRes.reason) or "ไม่มีคำตอบ"
				log(("วาร์ปไม่สำเร็จ (%s)"):format(why))
				st.warpedTo = prevTo
				if why == "combat" then st.combatAt = os.clock() else quietUntil = os.clock() + 30 end
				return false
			end
			return true
		end
		local held = c:FindFirstChildOfClass("Tool")
		st.warping = true   -- st.fixHeld must not put the Map away while we're about to use it
		if map then
			if held ~= map then pcall(function() hum:EquipTool(map) end) end
		else
			pcall(function() InvRemotes.EquipRequest:FireServer(mapSerial) end)
			for _ = 1, 15 do
				task.wait(0.1)
				map = c:FindFirstChild("Map")
				if map then break end
			end
			if not map then st.warping = nil quietUntil = os.clock() + 30 return false end
		end
		local p0 = hrp.Position
		st.warpedTo = {id = best, at = os.clock()}
		log(("วาร์ปด้วยแผนที่ → %s (เดินเองไกล %.0f stud · จากจุดวาร์ปเหลือ %.0f)"):format(NAMES[best], d, bd))
		st.status = ("วาร์ปไป %s"):format(NAMES[best])
		local moved = false
		-- "nomap": the server hadn't seen the Map in hand yet (a fixed 0.4 s wait, or something re-drew the weapon) and
		-- the trip fell back to a 2000-stud walk -> wait until it's really held, and on "nomap" re-equip + try once more
		for attempt = 1, 2 do
			if map.Parent ~= c then pcall(function() hum:EquipTool(map) end) end
			for _ = 1, 15 do
				if map.Parent == c then break end
				task.wait(0.1)
			end
			task.wait(attempt == 1 and 0.35 or 0.8)
			lastRes = nil
			pcall(function() MapR.Travel:FireServer(best) end)
			local t0 = os.clock()
			while os.clock() - t0 < 7 do
				task.wait(0.25)
				if type(lastRes) == "table" and lastRes.ok == false then break end
				local _, h = char()
				if h and (h.Position - p0).Magnitude > 100 then moved = true; task.wait(1.2) break end
			end
			if moved or not (type(lastRes) == "table" and lastRes.reason == "nomap") then break end
		end
		-- put the Map away the SERVER way first: re-drawing the weapon with only a client-side EquipTool left the server's
		-- Equipped.Held = Map, and no swing counted again until we died. Then the weapon back in hand
		-- (the travel's own character lock can still refuse this right after arriving: st.fixHeld's 1 s loop retries)
		st.warping = nil
		local ms = (map and map.Parent and map:GetAttribute("InventorySerial")) or mapSerial
		if ms then pcall(function() InvRemotes.UnequipRequest:FireServer(ms) end) task.wait(0.3) end
		if held and held ~= map and held.Parent then pcall(function() hum:EquipTool(held) end)
		else
			-- the weapon left the Backpack when the Map was equipped from the inventory: ask for it back
			local w = st.weaponSerial
			pcall(function() w = w or invData().Equipped.Weapon end)
			if w then pcall(function() InvRemotes.EquipRequest:FireServer(w) end) else pcall(function() hum:UnequipTools() end) end
		end
		if not moved then
			local why = type(lastRes) == "table" and tostring(lastRes.reason) or "ไม่มีคำตอบ"
			log(("วาร์ปไม่สำเร็จ (%s)"):format(why))
			st.warpedTo = prevTo
			if why == "combat" then st.combatAt = os.clock() else quietUntil = os.clock() + 30 end
			return false
		end
		return true
	end
end)()

local MoveTab = TG:Tab({Name = "Movement", Image = "rbxassetid://10723346959"})
local M = MoveTab:Section({Side = "Left"})
M:Header({Text = "การเคลื่อนที่"})
M:Dropdown({Name = "วิธีเดินทาง", Multi = false, Required = true, Options = MOVE_OPTS,
	Default = idx(MOVE_OPTS, e.moveMode), Callback = function(v) e.moveMode = v; stopMove(); sv() end}, "PLMove")
M:Toggle({Name = "วาร์ปด้วยแผนที่ (World Map) ถ้าต้องเดินไกล", Default = e.warpOn ~= false, Callback = function(v) e.warpOn = v; sv() end}, "PLWarpOn")
M:Slider({Name = "└ ไกลเกินกี่ stud ถึงวาร์ป", Default = e.warpMin or 500, Minimum = 200, Maximum = 2000, DisplayMethod = "Round", Precision = 0,
	Callback = function(v) e.warpMin = v; sv() end}, "PLWarpMin")
M:Label({Text = "ต้องมีไอเท็ม Map ในกระเป๋า · วาร์ปได้เฉพาะจุดที่เคยไปถึงแล้ว (Spawn / Jungle / Beach Town / Tower / Gold Mine)\nคูลดาวน์ 30 วิ · วาร์ปเฉพาะตอนที่จุดวาร์ปใกล้เป้ากว่าตัวเราเกิน 300 stud"})
M:Toggle({Name = "ปรับความเร็ววิ่งตอนฟาร์ม", Default = e.speedOn, Callback = function(v) e.speedOn = v; sv() end}, "PLSpeedOn")
M:Slider({Name = "└ ความเร็ว x เท่า (1.0 = ปกติ 20)", Default = e.speedMult, Minimum = 1, Maximum = 2, DisplayMethod = "Round", Precision = 2,
	Callback = function(v) e.speedMult = v; sv() end}, "PLSpeedMult")
M:Label({Text = "ใช้ระบบความเร็วของเกมเอง (ฟันแล้วช้าลงเหมือนเดิม)\nเซิร์ฟเวอร์เช็กความเร็ว: เกิน ~1.3 เท่า (26) อาจโดนดึงกลับ\nดูตัวเลข 'โดนดึงกลับ' ในหน้า Farm ถ้าขึ้น = ลดลง"})
M:Slider({Name = "ความเร็ว Tween (stud/วินาที)", Default = e.tweenSpeed, Minimum = 10, Maximum = 120, DisplayMethod = "Round", Precision = 0,
	Callback = function(v) e.tweenSpeed = v; sv() end}, "PLTweenSpeed")
M:Slider({Name = "Teleport ไกลสุดต่อครั้ง (stud)", Default = e.tpMax, Minimum = 10, Maximum = 2000, DisplayMethod = "Round", Precision = 0,
	Callback = function(v) e.tpMax = v; sv() end}, "PLTpMax")
M:Header({Text = "NavMap (แผนที่ทางเดิน)"})
local navLbl = M:Label({Text = "-"})
local function navText()
	local m = getNav()
	if not m then return ("NavMap: พื้นที่นี้ (%s) ยังไม่มี → ใช้ Pathfinding ของ Roblox ระหว่างสแกน"):format(tostring(st.navRegion or "นอกแผนที่")) end
	local c = Nav.tileCounts(m)
	return ("NavMap [" .. tostring(st.navRegion) .. "]: %dx%d ช่อง · %d จุดยืน · ครบ %d/%d ส่วน (เติมระหว่างเล่นแล้ว %d)\nวางเส้นทางไปแล้ว %d ครั้ง (%s)"):format(
		m.w, m.h, m.nodes or 0, c["1"] + c["2"], m.tx * m.tz, st.navFilled or 0, st.navPlans or 0, tostring(st.navWhy or "-"))
end
pcall(function() navLbl:UpdateName(navText()) end)
task.spawn(function()
	while alive() do
		task.wait(2)
		pcall(function() navLbl:UpdateName(navText()) end)
	end
end)
M:Button({Name = "สแกน NavMap ทั้งเกาะใหม่ (west + east · ~5-6 นาที เบื้องหลัง)", Callback = function()
	st.navScanAll({"west", "east"})
end})
M:Button({Name = "สแกน NavMap ใหม่ (เฉพาะพื้นที่ที่ยืนอยู่)", Callback = function()
	local _, hrp = char()
	local r = hrp and NAVR.at(hrp.Position)
	if not r then log("ตรงนี้อยู่นอกทุกพื้นที่ของ NavMap") return end
	task.spawn(function() NAVR.scan(r, function(t) pcall(function() navLbl:UpdateName(t) end) end) end)
end})
M:Label({Text = "Walk = เดินจริง (Pathfinding) ปลอดภัยสุด\nTween/Teleport: เกมมีกันโกงเช็กตำแหน่งทุก 0.2 วิ\n· Tween 28+ ทะลุตึกโดนดึงกลับ · 60 ตัวละครตาย\n· Teleport เกินระยะที่ตั้งจะ Tween แทน\nตัวเลข 'โดนดึงกลับ' ในสถานะขึ้น = ลดความเร็ว"})

local P = MoveTab:Section({Side = "Right"})
P:Header({Text = "รูปแบบการฟาร์ม"})
P:Dropdown({Name = "รูปแบบ", Multi = false, Required = true, Options = PATTERN_OPTS,
	Default = idx(PATTERN_OPTS, e.pattern), Callback = function(v) e.pattern = v; sv() end}, "PLPattern")
P:Slider({Name = "ระยะยืนตี (stud)", Default = e.standDist, Minimum = 2, Maximum = 12, DisplayMethod = "Round", Precision = 1,
	Callback = function(v) e.standDist = v; sv() end}, "PLStand")
P:Slider({Name = "รัศมีวนรอบ (stud)", Default = e.orbitRadius, Minimum = 3, Maximum = 15, DisplayMethod = "Round", Precision = 1,
	Callback = function(v) e.orbitRadius = v; sv() end}, "PLOrbitR")
P:Slider({Name = "ความเร็ววนรอบ", Default = e.orbitSpeed, Minimum = 0.3, Maximum = 4, DisplayMethod = "Round", Precision = 1,
	Callback = function(v) e.orbitSpeed = v; sv() end}, "PLOrbitS")
P:Header({Text = "หลบดาเมจ"})
P:Toggle({Name = "Smart: ถอยเฉพาะมอนที่ตีแรง (เรียนรู้จังหวะแต่ละตัว)", Default = e.smart, Callback = function(v) e.smart = v; sv() end}, "PLSmart")
P:Slider({Name = "└ ตีแรง = โดนทีละ ≥ % ของเลือดตอนนั้น", Default = e.smartDanger, Minimum = 3, Maximum = 60, DisplayMethod = "Round", Precision = 0,
	Callback = function(v) e.smartDanger = v; sv() end}, "PLSmartDanger")
P:Slider({Name = "└ ระยะถอยออกจากมอน (stud)", Default = e.smartRange, Minimum = 8, Maximum = 30, DisplayMethod = "Round", Precision = 0,
	Callback = function(v) e.smartRange = v; sv() end}, "PLSmartRange")
P:Toggle({Name = "หลบวงเตือนท่ามอน (AttackBoxTelegraph)", Default = e.dodge, Callback = function(v) e.dodge = v; sv() end}, "PLDodge")
P:Slider({Name = "ระยะเผื่อตอนหลบ (stud)", Default = e.dodgeMargin, Minimum = 0, Maximum = 10, DisplayMethod = "Round", Precision = 1,
	Callback = function(v) e.dodgeMargin = v; sv() end}, "PLDodgeM")
P:Toggle({Name = "ถอยเมื่อเลือดต่ำ", Default = e.retreat, Callback = function(v) e.retreat = v; sv() end}, "PLRetreat")
P:Slider({Name = "└ ถอยเมื่อเลือด ≤ %", Default = e.retreatAt, Minimum = 5, Maximum = 90, DisplayMethod = "Round", Precision = 0,
	Callback = function(v) e.retreatAt = v; sv() end}, "PLRetreatAt")
P:Slider({Name = "└ กลับไปตีเมื่อเลือด ≥ %", Default = e.resumeAt, Minimum = 20, Maximum = 100, DisplayMethod = "Round", Precision = 0,
	Callback = function(v) e.resumeAt = v; sv() end}, "PLResumeAt")

local SkTab = TG:Tab({Name = "Skills", Image = "rbxassetid://10723346959"})
local K = SkTab:Section({Side = "Left"})
K:Header({Text = "Auto Use Skill"})
K:Toggle({Name = "Auto Use Skill (สกิลที่ใส่ไว้)", Default = e.skill, Callback = function(v) e.skill = v; sv() end}, "PLSkill")
K:Dropdown({Name = "โหมดสกิล", Multi = false, Required = true, Options = SKILL_OPTS,
	Default = idx(SKILL_OPTS, e.skillMode), Callback = function(v) e.skillMode = v; sv() end}, "PLSkillMode")
K:Slider({Name = "└ ฮีลเมื่อเลือด ≤ %", Default = e.healAt, Minimum = 10, Maximum = 95, DisplayMethod = "Round", Precision = 0,
	Callback = function(v) e.healAt = v; sv() end}, "PLHealAt")
K:Label({Text = "เซิร์ฟเวอร์ยอมเฉพาะสกิลที่ใส่ในช่อง + คูลดาวน์หมด\nเปลี่ยนสกิลในเกมแล้วสคริปต์ใช้ตามเอง"})
K:Header({Text = "กินยา / ของกินเมื่อเลือดต่ำ"})
K:Toggle({Name = "ใช้ยา (HealthPotion)", Default = e.usePotion, Callback = function(v) e.usePotion = v; sv() end}, "PLUsePot")
K:Toggle({Name = "ใช้ของกิน (GoldenApple / Apple / ...)", Default = e.useFood, Callback = function(v) e.useFood = v; sv() end}, "PLUseFood")
K:Slider({Name = "└ กินเมื่อเลือด ≤ %", Default = e.healItemAt, Minimum = 10, Maximum = 90, DisplayMethod = "Round", Precision = 0,
	Callback = function(v) e.healItemAt = v; sv() end}, "PLHealItemAt")
K:Slider({Name = "└ เว้นระหว่างกิน (วิ)", Default = e.healItemGap, Minimum = 2, Maximum = 30, DisplayMethod = "Round", Precision = 0,
	Callback = function(v) e.healItemGap = v; sv() end}, "PLHealItemGap")
K:Toggle({Name = "อยู่ในวง AreaHeal จนวงหมด (7.5 วิ)", Default = e.stayInHeal, Callback = function(v) e.stayInHeal = v; sv() end}, "PLStayHeal")
K:Slider({Name = "└ เว้นจากขอบวง (stud)", Default = e.healMargin, Minimum = 0, Maximum = 12, DisplayMethod = "Round", Precision = 0,
	Callback = function(v) e.healMargin = v; sv() end}, "PLHealMargin")
local K2 = SkTab:Section({Side = "Right"})
K2:Header({Text = "สกิลที่ใส่อยู่"})
local skLbl = K2:Label({Text = "-"})

local function multiSet(v)
	local m = {}
	if type(v) == "table" then
		for k, on in pairs(v) do
			if type(k) == "string" and on == true then m[k] = true elseif type(on) == "string" then m[on] = true end
		end
	end
	return m
end
local function picked(set) local d = {} for k in pairs(set) do d[#d + 1] = k end return d end
local InvTab = TG:Tab({Name = "Inventory", Image = "rbxassetid://10723346959"})
local IL = InvTab:Section({Side = "Left"})
IL:Header({Text = "Auto Sell ตาม Rarity"})
IL:Toggle({Name = "Auto Sell", Default = e.sell, Callback = function(v) e.sell = v; sv() end}, "PLSell")
IL:Dropdown({Name = "Rarity ที่จะขาย", Multi = true, Required = false, Options = RARITIES, Default = picked(e.sellRar),
	Callback = function(v) e.sellRar = multiSet(v); sv() end}, "PLSellRar")
IL:Header({Text = "Auto ย่อย (Dismantle) ตาม Rarity"})
IL:Toggle({Name = "Auto ย่อย", Default = e.dismantle, Callback = function(v) e.dismantle = v; sv() end}, "PLDis")
IL:Dropdown({Name = "Rarity ที่จะย่อย", Multi = true, Required = false, Options = RARITIES, Default = picked(e.disRar),
	Callback = function(v) e.disRar = multiSet(v); sv() end}, "PLDisRar")
IL:Slider({Name = "เช็กกระเป๋าทุก (วินาที)", Default = e.invEvery, Minimum = 5, Maximum = 120, DisplayMethod = "Round", Precision = 0,
	Callback = function(v) e.invEvery = v; sv() end}, "PLInvEvery")
-- max = the bag's real capacity (InvLimits.GetCap, grows with bag upgrades), not a fixed 50
local disMinSl = IL:Slider({Name = "└ ย่อยเมื่อของรอย่อย ≥ (ชิ้น)", Default = e.disMin, Minimum = 1,
	Maximum = math.max(select(2, bagState(invData())) or 50, 1), DisplayMethod = "Round", Precision = 0,
	Callback = function(v) e.disMin = v; sv() end}, "PLDisMin")
task.spawn(function()
	while alive() do
		pcall(function()
			local d = invData()
			if not d then return end
			local _, cap = bagState(d)
			if cap and cap > 0 and disMinSl.Settings.Maximum ~= cap then
				disMinSl.Settings.Maximum = cap
				if e.disMin > cap then e.disMin = cap; sv() end
				disMinSl:UpdateValue(e.disMin)
			end
		end)
		task.wait(10)
	end
end)
IL:Toggle({Name = "└ หรือไปย่อยเมื่อกระเป๋าใกล้เต็ม", Default = e.disWhenFull, Callback = function(v) e.disWhenFull = v; sv() end}, "PLDisFull")
IL:Slider({Name = "    ใกล้เต็ม = เหลือช่องว่าง ≤", Default = e.bagFree, Minimum = 0, Maximum = 20, DisplayMethod = "Round", Precision = 0,
	Callback = function(v) e.bagFree = v; sv() end}, "PLBagFree")
IL:Button({Name = "ขาย / ย่อยตอนนี้เลย (ตามที่ติ๊ก)", Callback = function() task.spawn(function() pcall(invPass, true) end) end})
IL:Label({Text = "เฉพาะอาวุธ + เกราะ · ไม่แตะของ Locked / ติดดาว (Favorite) / อัปเกรดแล้ว / ที่ใส่อยู่ / อาวุธเริ่มต้น\nย่อยได้เฉพาะที่โต๊ะคราฟ: ของครบจำนวนแล้วเดินไปโต๊ะใกล้สุดเอง ย่อยเสร็จกลับมาฟาร์ม\nติ๊ก Rarity เดียวกันทั้ง 2 ฝั่ง = ย่อย (ไม่ขาย)"})
local IR2 = InvTab:Section({Side = "Right"})
IR2:Header({Text = "กระเป๋า (ของที่ขาย/ย่อยได้)"})
local invLbl = IR2:Label({Text = "-"})
IR2:Header({Text = "Auto Buy (ร้าน Merchant)"})
local BUY_ITEMS = {}
pcall(function()
	local seen = {}
	for _, ent in pairs(MerchantConfig.Pool) do
		if ent.ItemId and not seen[ent.ItemId] then seen[ent.ItemId] = true; BUY_ITEMS[#BUY_ITEMS + 1] = ent.ItemId end
	end
	table.sort(BUY_ITEMS)
end)
IR2:Toggle({Name = "Auto Buy", Default = e.autoBuy, Callback = function(v) e.autoBuy = v; sv() end}, "PLBuy")
IR2:Dropdown({Name = "ของที่จะซื้อ", Multi = true, Required = false, Search = true, Options = BUY_ITEMS, Default = picked(e.buyPick),
	Callback = function(v) e.buyPick = multiSet(v); sv() end}, "PLBuyPick")
IR2:Dropdown({Name = "อาวุธ/เกราะที่ร้านขาย (ตาม Rarity)", Multi = true, Required = false, Options = {"Epic", "Legendary", "Godly"},
	Default = picked(e.buyEqRar), Callback = function(v) e.buyEqRar = multiSet(v); sv() end}, "PLBuyEq")
IR2:Slider({Name = "เก็บเหรียญไว้อย่างน้อย", Default = e.buyKeep, Minimum = 0, Maximum = 500000, DisplayMethod = "Round", Precision = 0,
	Callback = function(v) e.buyKeep = v; sv() end}, "PLBuyKeep")
IR2:Toggle({Name = "└ ตอนฟาร์ม: เดินไปร้านเองเมื่อมีของที่ตั้งไว้", Default = e.buyTrip, Callback = function(v) e.buyTrip = v; sv() end}, "PLBuyTrip")
local shopLbl = IR2:Label({Text = "-"})
IR2:Button({Name = "ซื้อตอนนี้เลย (ต้องยืนที่ร้าน)", Callback = function() task.spawn(function() pcall(buyNow) end) end})
task.spawn(function()
	while alive() do
		pcall(function()
			local d = invData()
			local m = d and d.Merchant
			local lines = {}
			if m and MerchantConfig then
				for _, slot in ipairs(m.Slots or {}) do
					local ent = MerchantConfig.Get(slot.Key)
					lines[#lines + 1] = ("%s %s · %s เหรียญ · เหลือ %s"):format(tonumber(slot.Remaining) and slot.Remaining > 0 and "•" or "×",
						tostring(ent and ent.ItemId or slot.Key), tostring(ent and ent.Price or "?"), tostring(slot.Remaining))
				end
				local left = math.max(0, (tonumber(m.NextRestockAt) or 0) - os.time())
				lines[#lines + 1] = ("เหรียญ %s · รีสต็อกใน %d ชม. %d น. · ซื้อไปแล้ว %d"):format(tostring(d.Coins), left // 3600, left % 3600 // 60, st.bought or 0)
			end
			local _, hrp = char()
			local pos = merchantPos(hrp and hrp.Position)
			lines[#lines + 1] = pos and ("ร้านอยู่ห่าง %.0f stud"):format(hrp and (pos - hrp.Position).Magnitude or 0)
				or "ยังไม่รู้ตำแหน่งร้าน: เดินผ่านร้านในเมืองสักครั้ง สคริปต์จะจำเอง"
			shopLbl:UpdateName(table.concat(lines, "\n"))
		end)
		task.wait(3)
	end
end)

local StTab = TG:Tab({Name = "Stats", Image = "rbxassetid://10723346959"})
local SL = StTab:Section({Side = "Left"})
SL:Header({Text = "Auto Stats (ปิดไว้ก่อน)"})
SL:Toggle({Name = "Auto Stats (ลงแต้มที่ว่างอยู่)", Default = e.autoStats, Callback = function(v) e.autoStats = v; sv() end}, "PLStats")
SL:Label({Text = "ตั้งสัดส่วนของแต่ละสเตตัส · 0 = ไม่ลงเลย\nเช่น Damage 2 / Health 1 = ลง Damage 2 แต้มต่อ Health 1 แต้ม\nทั้งหมดเป็น 0 = ไม่ลงอะไร (รีสเตตัสเสียเงิน)"})
for _, s in ipairs(STATS) do
	SL:Slider({Name = s, Default = e.statW[s] or 0, Minimum = 0, Maximum = 10, DisplayMethod = "Round", Precision = 0,
		Callback = function(v) e.statW[s] = v; sv() end}, "PLStatW_" .. s)
end
local SR = StTab:Section({Side = "Right"})
SR:Header({Text = "สเตตัสตอนนี้"})
local statLbl = SR:Label({Text = "-"})

local RwTab = TG:Tab({Name = "Rewards", Image = "rbxassetid://10723346959"})
local RL = RwTab:Section({Side = "Left"})
RL:Header({Text = "Auto Claim (เช็กทุก 30 วิ)"})
RL:Toggle({Name = "Auto Claim Quest (Daily / Achievement / Story)", Default = e.claimQuest, Callback = function(v) e.claimQuest = v; sv() end}, "PLCQuest")
RL:Toggle({Name = "Auto Claim Index", Default = e.claimIndex, Callback = function(v) e.claimIndex = v; sv() end}, "PLCIndex")
RL:Toggle({Name = "Auto Claim Playtime", Default = e.claimPlaytime, Callback = function(v) e.claimPlaytime = v; sv() end}, "PLCPlay")
RL:Toggle({Name = "Auto Claim Daily", Default = e.claimDaily, Callback = function(v) e.claimDaily = v; sv() end}, "PLCDaily")
RL:Button({Name = "เคลมตอนนี้เลย", Callback = function() task.spawn(function() pcall(claimPass) end) end})
local RR = RwTab:Section({Side = "Right"})
RR:Header({Text = "สถานะรางวัล"})
local rwLbl = RR:Label({Text = "-"})

local SetTab = TG:Tab({Name = "Settings", Image = "rbxassetid://10734950309"})
local SS = SetTab:Section({Side = "Left"})
SS:Keybind({Name = "เปิด/ปิด UI", Blacklist = false, Default = Enum.KeyCode.RightShift,
	Callback = function() pcall(function() Win:SetState(not Win:GetState()) end) end}, "PLToggleUI")
SS:Header({Text = "Watchdog (ปล่อยทิ้งไว้ข้ามคืน)"})
SS:Toggle({Name = "Watchdog: ติดนาน → รีเซ็ตตัวละคร", Default = e.watchdog, Callback = function(v) e.watchdog = v; sv() end}, "PLWd")
SS:Slider({Name = "└ เดินกลับจุดฟาร์มไม่คืบ (วิ)", Default = e.wdTravel, Minimum = 20, Maximum = 300, DisplayMethod = "Round", Precision = 0,
	Callback = function(v) e.wdTravel = v; sv() end}, "PLWdTravel")
SS:Slider({Name = "└ ไม่ได้ฆ่ามอนเลย (วิ)", Default = e.wdKill, Minimum = 60, Maximum = 900, DisplayMethod = "Round", Precision = 0,
	Callback = function(v) e.wdKill = v; sv() end}, "PLWdKill")
SS:Toggle({Name = "└ ทางสุดท้าย: รีเซ็ตตัวละคร (ตาย 1 ครั้ง)", Default = e.wdReset, Callback = function(v) e.wdReset = v; sv() end}, "PLWdReset")
SS:Label({Text = "ติด → เดินย้อนรอยเท้า 2 รอบก่อน · ยังติดอยู่ค่อยรีเซ็ต (ถ้าเปิดไว้)"})
SS:Toggle({Name = "หลุดเกม → เข้าใหม่อัตโนมัติ", Default = e.autoRejoin, Callback = function(v) e.autoRejoin = v; sv() end}, "PLRejoin")
SS:Toggle({Name = "ถืออาวุธให้อัตโนมัติ", Default = e.equip, Callback = function(v) e.equip = v; sv() end}, "PLEquip")
SS:Toggle({Name = "Anti-AFK", Default = e.antiAfk, Callback = function(v) e.antiAfk = v; sv() end}, "PLAntiAfk")
SS:Label({Text = "God Mode / Inf Damage ทำไม่ได้: ดาเมจคิดฝั่งเซิร์ฟเวอร์\nXP / เหรียญเข้าตัวตอนมอนตายเอง · ของชิ้นใช้ Instant Loot\nตั้งค่าเซฟที่: " .. SF})

task.spawn(function()
	while alive() do
		pcall(function()
			local _, _, hum = char()
			stLbl:UpdateName(table.concat({
				st.status,
				(function()
					local a = anchorPos()
					local _, hrp = char()
					local r = routeFor(a)
					return a and ("จุดฟาร์ม %.0f,%.0f,%.0f · ห่าง %.0f stud · เส้นทาง: %s"):format(a.X, a.Y, a.Z, hrp and flat(a - hrp.Position).Magnitude or 0,
						r and (#r.pts .. " จุด" .. (routeI and (" (เดินอยู่ " .. tostring(st.route) .. ")") or "")) or "ยังไม่มี (บันทึกตอนเดินมาถึงครั้งแรก)")
						or "จุดฟาร์ม: ไม่ได้ตั้ง (ใช้ระยะค้นหารอบตัว)"
				end)(),
				("ดาเมจเรา ~%d/วิ (วัดจากที่ตีจริง)"):format(st.dps or 1200),
				("เลือดเรา %s · โหมด %s · %s"):format(hum and ("%d/%d"):format(hum.Health, hum.MaxHealth) or "-", e.moveMode, e.pattern),
				("ฆ่า %d · เก็บของ %d · สกิล %d · หลบ %d · ถอย Smart %d · โดนดึงกลับ %d"):format(st.kills, st.loots, st.skills, st.dodges, st.evades or 0, st.snaps),
				"อาวุธ: " .. tostring(st.weapon or "-"),
				("Watchdog: %s · ย้อนรอย %d · รีเซ็ต %d"):format(tostring(st.wd or "-"), st.backtracks or 0, st.resets or 0),
				("ตาย %d · กินยา/ของกิน %d%s"):format(st.deaths or 0, st.heals or 0, (e.deathLog or {})[1] and ("\nตายล่าสุด " .. e.deathLog[1]) or ""),
			}, "\n"))
			logLbl:UpdateName(#st.last > 0 and table.concat(st.last, "\n") or "-")
			local sk = {}
			for _, name in ipairs(equippedSkills()) do
				local left = (skillCd[name] or 0) - os.clock()
				sk[#sk + 1] = ("%s · %s"):format(name, left > 0 and ("คูลดาวน์ %.0f วิ"):format(left) or "พร้อม")
			end
			skLbl:UpdateName(#sk > 0 and table.concat(sk, "\n") or "ไม่มีสกิลในช่อง")
			local d = invData()
			if d then
				local rw = d.Rewards or {}
				local pt, dl = rw.Playtime or {}, rw.Daily or {}
				local nClaimed = 0
				for _ in pairs(pt.Claimed or {}) do nClaimed += 1 end
				local left = (tonumber(dl.NextDailyAt) or 0) - os.time()
				rwLbl:UpdateName(("Playtime: รับแล้ว %d ขั้น · เล่นมา %d นาที\nDaily: streak %s · %s\nเคลมรอบนี้ %d"):format(nClaimed,
					math.floor((tonumber(pt.Accrued) or 0) / 60), tostring(dl.Streak or 0),
					left > 0 and ("รอบหน้าอีก %dชม %dนาที"):format(left // 3600, (left % 3600) // 60) or "พร้อมรับ", st.claims or 0))
				local up = d.Upgrades or {}
				statLbl:UpdateName(("Damage %d · Health %d · Defense %d\nแต้มว่าง %d · เลเวล %s\nลงไปรอบนี้ %d แต้ม"):format(tonumber(up.Damage) or 0,
					tonumber(up.Health) or 0, tonumber(up.Defense) or 0, freePoints(d), tostring(d.Level), st.statsSpent or 0))
			end
			if os.clock() % 3 < 0.5 then
				local cnt = {}
				for _, c in ipairs(candidates()) do cnt[c.rarity] = (cnt[c.rarity] or 0) + 1 end
				local lines = {}
				for _, r in ipairs(RARITIES) do
					if cnt[r] then
						lines[#lines + 1] = ("%s: %d%s"):format(r, cnt[r], (e.dismantle and e.disRar[r]) and " → ย่อย" or (e.sell and e.sellRar[r]) and " → ขาย" or "")
					end
				end
				local used, cap = bagState(d)
				lines[#lines + 1] = ("กระเป๋า %d/%d ช่อง"):format(used, cap)
				lines[#lines + 1] = ("รอบนี้ ขาย %d · ย่อย %d"):format(st.sold or 0, st.dismantled or 0)
				invLbl:UpdateName(table.concat(lines, "\n"))
			end
		end)
		task.wait(0.5)
	end
end)

task.spawn(function()
	while alive() do task.wait(1) end
	pcall(function() hbConn:Disconnect() end)
	pcall(function() RunService:UnbindFromRenderStep(st.walkStep) end)
	pcall(function() idleConn:Disconnect() end)
	mover.walk = nil
	setControls(true)
	pcall(function() local _, _, hum = char(); if hum then hum:SetAttribute("_WSMultC_PolyLoot", nil) end end)
	pcall(function() local _, _, hum = char(); if hum then hum.AutoRotate = true; hum:Move(Vector3.zero) end end)
	pcall(function() if hudGui then hudGui:Destroy() end end)
end)
pcall(function()
	Win.onUnloaded(function() if getgenv().__PLOOT == G then getgenv().__PLOOT = G + 1 end end)
end)
pcall(function() local c = plr.Character; local t = c and c:FindFirstChildOfClass("Tool"); if t then st.weapon = t.Name end end)
FarmTab:Select()
