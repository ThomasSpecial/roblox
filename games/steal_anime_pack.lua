-- [⏳] Steal an Anime Pack (placeId 133151378618377, dungeon 95246865696948) -- Auto Grade with a multi-select target
-- list + a gem calculator, Auto Summon, dungeon toggle keepers (AUTO / AUTO REPLAY / AFK / AUTO ULT), Auto Rebirth.
-- (average cost, 50% / 90% odds, pity guarantee). MacLib window, RightShift toggles it, settings persist
-- (StealAnimePack/state_<userId>.json).
--
-- How the game grades (read from the client 2026-12-22, place version 5369):
--   Shared.Configs.GradeConfig: RollCost 100 Gems (PlayerData "Gems"), RateLimit 0.15 s, Order D .. Sigma (16 grades),
--     Grades[g].Chance (base %), Grades[g].Income (multiplier). Luck multiplies every chance from "A" up and the
--     surplus is taken from the bottom (GradeUtil.GetChances(luck)).
--   Luck = PotionUtil.GetMultiplier(plr, "GradesLuck") * AdminBoostUtil.Get("GradeLuck") * RobuxShopConfig.GetGradesPassBoosts(plr)
--   Remotes.Get("Grades", "Roll"):Invoke(characterId) -> {Success, Grade, Pity, PityHit, PityGrade, Divine} or
--     {Success=false, Reason = "NoGems" | "RateLimited" | "Trading" | "Missing" ...}. A roll REPLACES the grade
--     (best of GradeSlots rolls when that game pass is owned), so an auto roll has to stop the moment it lands a target.
--   Pity is per character: record.GradePity (rolls so far) and record.GradePityLevel (ladder step). The ladder:
--     step 0 Z+ at 500 rolls, step 1 God at 1000, step 2 Infinity at 2000, step 3+ Omega at 3000.
--   Characters: PlayerData.Get("Inventory").Packs.Backpack / .Placed, PacksConfig.IsCharacter(record),
--     record.OpeningCommittedAt == nil, CharacterConfig.Get(record.CharacterName).

getgenv().__SAP = (getgenv().__SAP or 0) + 1
local G = getgenv().__SAP
pcall(function() if getgenv().__SAPW then getgenv().__SAPW:Unload() end end)
local function alive() return getgenv().__SAP == G end

-- Under Real a thread that has called into the game's modules can lose the capability to touch our GUI.
local setIdentity = setthreadidentity or set_thread_identity or setidentity or setthreadcontext
local function restoreCaps() pcall(function() if setIdentity then setIdentity(8) end end) end

local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local HS = game:GetService("HttpService")
local plr = Players.LocalPlayer

local Shared = RS:WaitForChild("Shared")
local GradeConfig = require(Shared.Configs.GradeConfig)
local CharacterConfig = require(Shared.Configs.CharacterConfig)
local PacksConfig = require(Shared.Configs.PacksConfig)
local RobuxShopConfig = require(Shared.Configs.RobuxShopConfig)
local GradeUtil = require(Shared.Utilities.GradeUtil)
local MutationUtil = require(Shared.Utilities.MutationUtil)
local PlayerData = require(Shared.Modules.DataReceiver.PlayerData)
local Remotes = require(Shared.Modules.Remotes)
local PotionUtil, AdminBoostUtil
pcall(function() PotionUtil = require(Shared.Utilities.PotionUtil) end)
pcall(function() AdminBoostUtil = require(Shared.Utilities.AdminBoostUtil) end)

local ORDER = GradeConfig.Order
local RANK = {}
for i, g in ipairs(ORDER) do RANK[g] = i end
local COST = tonumber(GradeConfig.RollCost) or 100
-- Fastest safe pace: one roll in flight at a time (a second roll sent before the first answers would overwrite a
-- target the first one just landed), and the next one leaves the moment both the reply is back and the server's
-- RateLimit has passed since the last send. The gap starts at the limit, grows on "RateLimited", shrinks back.
local GAP_MIN = math.max(tonumber(GradeConfig.RateLimit) or 0.15, 0.05) + 0.005
local gap, lastSend, cleanRun = GAP_MIN, 0, 0

-- ------------------------------------------------------------------ settings
local SF = ("StealAnimePack/state_%d.json"):format(plr.UserId)
local DEFAULTS = {on = false, chars = {}, allPlaced = false, targets = {}, orBetter = true,
	keepGems = 0, maxPerChar = 0, antiAfk = true, lockDone = true, locked = {},
	sumOn = false, sumBanner = "Starfall", sumTier = "Normal", sumBatch = 0, sumPaid = false, sumUnits = {},
	sumRarity = "", sumFeatWait = false, sumFeat = {}, sumKeep = 0, sumMax = 0,
	keepAuto = false, keepReplay = false, keepAfk = false, keepUlt = false, autoRebirth = false, noShake = false,
	autoSkip = false, fastReplay = false,
	raidAttack = false, raidSkills = false, raidUlt = false, raidChests = false, raidClash = false,
	potOn = false, potTypes = {}, potRefill = 30,
	ushOn = false, ushRars = {}, ushPay = "Seal", ushPer = 1,
	alertOn = false, alertLuck = 1000000, alertRars = {}, alertNames = {}, alertSound = true, alertEsp = true,
	batOn = false, batWhere = "any", batSkipFriends = true,
	luckOn = false, luckKeepPct = 50, luckMaxLevel = 0}
local e = {}
pcall(function() if isfile and isfile(SF) then local t = HS:JSONDecode(readfile(SF)); if type(t) == "table" then e = t end end end)
for k, v in pairs(DEFAULTS) do if e[k] == nil then e[k] = v end end
e.on = false   -- spends gems: never resume on load
e.sumOn = false   -- spends shards: never resume on load
e.potOn = false   -- uses up potions: never resume on load
e.ushOn = false   -- spends Golden Seals / Essence: never resume on load
e.luckOn = false  -- spends cash: never resume on load
local function sv()
	pcall(function()
		if makefolder and not isfolder("StealAnimePack") then makefolder("StealAnimePack") end
		writefile(SF, HS:JSONEncode(e))
	end)
end

local st = {status = "ปิดอยู่", rolls = 0, spent = 0, done = 0, pityHits = 0, log = {}, err = "-",
	cur = nil, curRolls = 0, perChar = {}, known = {}}
getgenv().__SAPDBG = {e = e, st = st}

-- ------------------------------------------------------------------ helpers
local function short(n)
	n = tonumber(n) or 0
	local a = math.abs(n)
	if a >= 1e15 then
		local units = {"Qa", "Qi", "Sx", "Sp", "Oc", "No", "Dc"}
		local i = math.min(#units, math.floor(math.log10(a) / 3) - 4)
		local unit = units[i]
		if not unit then return ("%.2e"):format(n) end
		return ("%.2f%s"):format(n / 10 ^ (3 * (i + 4)), unit)
	end
	if a >= 1e12 then return ("%.2fT"):format(n / 1e12) end
	if a >= 1e9 then return ("%.2fB"):format(n / 1e9) end
	if a >= 1e6 then return ("%.2fM"):format(n / 1e6) end
	if a >= 1e4 then return ("%.1fK"):format(n / 1e3) end
	return tostring(math.floor(n + 0.5))
end
local function comma(n)
	local s = tostring(math.floor((tonumber(n) or 0) + 0.5))
	local out = s:reverse():gsub("(%d%d%d)", "%1,"):reverse()
	return (out:gsub("^,", ""))
end
local function pct(p)
	p = p * 100
	if p >= 1 then return ("%.2f%%"):format(p) end
	if p >= 0.01 then return ("%.4f%%"):format(p) end
	return ("%.6f%%"):format(p)
end
local function pushLog(line)
	table.insert(st.log, 1, os.date("%H:%M:%S ") .. line)
	while #st.log > 12 do table.remove(st.log) end
end

local function gems() return math.max(0, math.floor(tonumber((PlayerData.Get(GradeConfig.DataName))) or 0)) end
local function slots()
	local n = tonumber(PlayerData.Get(GradeConfig.Slots and GradeConfig.Slots.DataName or "GradeSlots"))
		or tonumber(plr:GetAttribute(GradeConfig.Slots and GradeConfig.Slots.Attribute or "GradeSlots")) or 1
	return math.clamp(math.floor(n), 1, 10)
end
local function luckNow()
	local pot, adm = 1, 1
	pcall(function() pot = tonumber(PotionUtil.GetMultiplier(plr, GradeConfig.LuckKind)) or 1 end)
	pcall(function() adm = tonumber(AdminBoostUtil.Get("GradeLuck")) or 1 end)
	local pass, speed = 1, 1
	pcall(function() pass, speed = RobuxShopConfig.GetGradesPassBoosts(plr) end)
	pass, speed = tonumber(pass) or 1, tonumber(speed) or 1
	return math.max(1, pot * adm * pass), pot, adm, pass
end

local function isChar(r)
	return type(r) == "table" and PacksConfig.IsCharacter(r) and r.OpeningCommittedAt == nil
		and type(r.CharacterName) == "string" and CharacterConfig.Get(r.CharacterName) ~= nil
end
local function packs()
	local inv = PlayerData.Get("Inventory")
	return type(inv) == "table" and inv.Packs or {}
end
local function findRecord(id)
	local p = packs()
	for _, where in ipairs({"Placed", "Backpack"}) do
		for _, r in pairs(p[where] or {}) do
			if type(r) == "table" and r.Id == id then return isChar(r) and r or nil, where end
		end
	end
end
local function nameOf(r)
	local ok, n = pcall(MutationUtil.FormatName, r.Mutation, CharacterConfig.GetDisplayName(r.CharacterName), r.Mutation2)
	return ok and n or tostring(r.CharacterName)
end
local function incomeOf(r)
	local ok, v = pcall(CharacterConfig.Income, r)
	return ok and tonumber(v) or 0
end
local function gradeLabel(g)
	if not g then return "ไม่มีเกรด" end
	local d = GradeConfig.Grades[g]
	return d and d.Text ~= g and ("%s (%s)"):format(g, d.Text) or g
end

-- target grades the user ticked; with "or better" every grade at or above the lowest tick counts
local function targetSet()
	local set, low = {}, nil
	for _, g in ipairs(e.targets) do
		if RANK[g] then set[g] = true; if not low or RANK[g] < RANK[low] then low = g end end
	end
	if e.orBetter and low then
		for i = RANK[low], #ORDER do set[ORDER[i]] = true end
	end
	return set, low
end
-- The server's answer to the last roll is the truth. PlayerData trails it by up to several hundred rolls while
-- rolling fast (measured 2026-12-22: still replaying old grades a minute after the last roll), so a character
-- that just landed its target can show an old grade for a while. Never decide from PlayerData alone.
local function gradeOf(r)
	return st.known[r.Id] or e.locked[r.Id] or r.Grade
end
local function satisfied(r, set)
	local g = gradeOf(r)
	return g ~= nil and set[g] == true
end

-- characters the auto roll works on: the ticked ones, plus every placed one when that toggle is on
local function workList()
	local ids, seen = {}, {}
	for _, id in ipairs(e.chars) do if not seen[id] then seen[id] = true; ids[#ids + 1] = id end end
	if e.allPlaced then
		for _, r in pairs(packs().Placed or {}) do
			if isChar(r) and not seen[r.Id] then seen[r.Id] = true; ids[#ids + 1] = r.Id end
		end
	end
	return ids
end

-- ------------------------------------------------------------------ the maths
-- per-roll chance of landing any grade in `set` (best of `slots` draws)
local function hitChance(set, L, n)
	local ch = GradeUtil.GetChances(L)
	local total, hit = 0, 0
	for _, g in ipairs(ORDER) do
		local c = tonumber(ch[g]) or 0
		total += c
		if set[g] then hit += c end
	end
	if total <= 0 then return 0 end
	local p = hit / total
	return 1 - (1 - p) ^ (n or 1)
end

-- rolls until the pity ladder hands out a grade in `set` (worst case: nothing lands on its own first)
local function guaranteeRolls(r, set)
	local ladder = GradeConfig.Pity and GradeConfig.Pity.Ladder
	if not ladder or #ladder == 0 then return nil end
	local level = math.floor(tonumber(r and r.GradePityLevel) or 0)
	local idx = math.clamp(level + 1, 1, #ladder)
	local done = math.max(0, math.floor(tonumber(r and r.GradePity) or 0))
	local rolls = math.max(1, (ladder[idx].Spins or 0) - done)
	if set[ladder[idx].Grade] then return rolls, ladder[idx].Grade end
	for j = idx + 1, #ladder do
		rolls += ladder[j].Spins or 0
		if set[ladder[j].Grade] then return rolls, ladder[j].Grade end
	end
	return nil
end

local function expectedRolls(p, cap)
	if p <= 0 then return cap end
	if not cap then return 1 / p end
	return (1 - (1 - p) ^ cap) / p
end
local function rollsFor(q, p, cap)
	if p <= 0 then return cap end
	if p >= 1 then return 1 end
	local n = math.ceil(math.log(1 - q) / math.log(1 - p))
	return cap and math.min(n, cap) or n
end

-- ------------------------------------------------------------------ auto grade
local rollRemote = Remotes.Get(GradeConfig.Remote.Namespace, GradeConfig.Remote.Roll)
local toggleUI

local function stopAuto(why)
	e.on = false
	st.status = why
	st.cur = nil
	pcall(function() restoreCaps(); if toggleUI then toggleUI:UpdateState(false) end end)
end

-- One roller at a time. Remotes.Get caches the wrapper object, so the game's Grades screen calls the very same
-- table: shadowing its Invoke blocks the game's own rolls (manual and its AUTO) while ours runs, and on characters
-- we have locked after landing a target. Our own rolls call the original method and never go through the guard.
-- 2026-12-22: the game's AUTO kept rolling after the script had landed Infinity and rolled it away.
local rawInvoke = getmetatable(rollRemote) and getmetatable(rollRemote).Invoke or rollRemote.Invoke
GradeConfig.Messages.SAPScriptRolling = "สคริปต์ Auto Grade สุ่มอยู่ · ปิดในสคริปต์ก่อนถึงจะกดสุ่มในเกมได้"
GradeConfig.Messages.SAPLocked = "ตัวนี้ล็อกไว้ (ได้เกรดเป้าแล้ว) · ปลดล็อกในสคริปต์ก่อน"
GradeConfig.Messages.SAPInList = "ตัวนี้อยู่ในรายการ Auto Grade ของสคริปต์ · เอาออกจากรายการก่อนถึงจะสุ่มในเกมได้"
-- the Grades screen's AUTO keeps calling rollOnce until its flag (first upvalue of autoRoll) goes false
local gameAutoFn
local function stopGameAuto()
	pcall(function()
		if not gameAutoFn then
			for _, f in ipairs(getgc(false)) do
				if type(f) == "function" and islclosure(f) and debug.info(f, "n") == "autoRoll"
					and tostring(debug.info(f, "s")):find("UI.Modules.Grades", 1, true) then gameAutoFn = f; break end
			end
		end
		if gameAutoFn and debug.getupvalue(gameAutoFn, 1) == true then debug.setupvalue(gameAutoFn, 1, false) end
	end)
end
local function inList(id)
	for _, x in ipairs(e.chars) do if x == id then return true end end
	return false
end
local guard
guard = function(self, id, ...)
	if alive() then
		local why
		if e.on then why = "SAPScriptRolling"
		elseif type(id) == "string" and e.lockDone and e.locked[id] then why = "SAPLocked"
		elseif type(id) == "string" and inList(id) then why = "SAPInList" end
		if why then
			st.blocked = (st.blocked or 0) + 1
			task.defer(stopGameAuto)
			return {Success = false, Reason = why}
		end
	end
	local res = rawInvoke(self, id, ...)
	if type(res) == "table" and res.Success and type(id) == "string" then st.known[id] = res.Grade end
	return res
end
rawset(rollRemote, "Invoke", guard)
task.spawn(function()
	while alive() do task.wait(1) end
	-- only take our own guard out: a newer copy of the script may already have put its guard in
	if rawget(rollRemote, "Invoke") == guard then pcall(function() rawset(rollRemote, "Invoke", nil) end) end
end)

-- After a load the script has no roll replies of its own yet, and PlayerData may still be replaying a backlog of
-- older rolls. Before the first roll of a session, wait until Inventory updates have been quiet for 3 s.
local lastInvSync, synced = os.clock(), false
local syncConn = Remotes.Get("Replication", "SyncPlayer"):Connect(function(a)
	if type(a) == "table" and a.key == "Inventory" then lastInvSync = os.clock() end
end)
task.spawn(function()
	while alive() do task.wait(1) end
	pcall(function() syncConn:Disconnect() end)
end)

local rateWin = {}   -- send times of the last rolls, for the rolls/sec readout
local function rollOnce(r)
	local waitFor = lastSend + gap - os.clock()
	if waitFor > 0 then task.wait(waitFor) end
	lastSend = os.clock()
	local ok, res = pcall(rawInvoke, rollRemote, r.Id)
	table.insert(rateWin, lastSend)
	while #rateWin > 0 and lastSend - rateWin[1] > 5 do table.remove(rateWin, 1) end
	if ok and type(res) == "table" and res.Success then
		cleanRun += 1
		if cleanRun >= 10 then cleanRun = 0; gap = math.max(GAP_MIN, gap - 0.005) end
	elseif ok and type(res) == "table" and res.Reason == "RateLimited" then
		cleanRun = 0
		gap = math.min(gap + 0.02, 0.5)
		st.rateLimited = (st.rateLimited or 0) + 1
	end
	if ok and type(res) == "table" and res.Success then
		st.rolls += 1
		st.spent += COST
		st.curRolls += 1
		st.perChar[r.Id] = (st.perChar[r.Id] or 0) + COST
		-- same local mirror the game's own Grades screen does; PlayerData catches up from the server
		r.Grade = res.Grade
		st.known[r.Id] = res.Grade
		if type(res.Pity) == "number" then r.GradePity = res.Pity > 0 and res.Pity or nil end
		if res.PityHit then
			st.pityHits += 1
			r.GradePityLevel = math.floor(tonumber(r.GradePityLevel) or 0) + 1
			pushLog(("%s: PITY → %s"):format(nameOf(r), gradeLabel(res.Grade)))
		elseif RANK[res.Grade] and RANK[res.Grade] >= (RANK["S+"] or 7) then
			pushLog(("%s: ได้ %s"):format(nameOf(r), gradeLabel(res.Grade)))
		end
		return true
	end
	local reason = ok and type(res) == "table" and res.Reason or (not ok and tostring(res)) or "Failed"
	return false, tostring(reason)
end

getgenv().__SAPDBG.pick = function()   -- dry run of the target choice, no roll
	local set = targetSet()
	for _, id in ipairs(workList()) do
		local r = findRecord(id)
		if r and not satisfied(r, set) then return nameOf(r), gradeOf(r) end
	end
end
task.spawn(function()
	while alive() do
		if not e.on then task.wait(0.3) continue end
		if not synced then
			local quiet = os.clock() - lastInvSync
			if quiet < 3 then
				st.status = ("รอข้อมูลเกมตามทันก่อนเริ่ม (เงียบมา %.1f/3 วิ) กันสุ่มทับเกรดที่ได้ไปแล้ว"):format(quiet)
				task.wait(0.3)
				continue
			end
			synced = true
		end
		local set, low = targetSet()
		if not low then stopAuto("ยังไม่ได้เลือกเกรดที่ต้องการ"); continue end
		local ids = workList()
		if #ids == 0 then stopAuto("ยังไม่ได้เลือกตัวละคร"); continue end

		local target
		for _, id in ipairs(ids) do
			local r = findRecord(id)
			local capHit = e.maxPerChar > 0 and (st.perChar[id] or 0) >= e.maxPerChar
			if r and not satisfied(r, set) and not capHit then target = r; break end
		end
		if not target then
			stopAuto(("เสร็จแล้ว: ทุกตัวได้เกรดที่เลือก%s"):format(e.maxPerChar > 0 and " (หรือใช้เพชรครบเพดานต่อตัว)" or ""))
			pushLog("เสร็จหมดแล้ว")
			continue
		end

		if st.cur ~= target.Id then
			st.cur = target.Id; st.curRolls = 0
			-- a locked character only comes back here when the user moved the target above what it holds
			if e.locked[target.Id] and not st.known[target.Id] then
				pushLog(("%s มี %s (ล็อกไว้) แต่ไม่อยู่ในเป้าใหม่ → สุ่มต่อ"):format(nameOf(target), gradeLabel(e.locked[target.Id])))
			end
		end
		if gems() - COST < e.keepGems then
			st.status = ("รอเพชร: เหลือ %s · กันไว้ %s"):format(short(gems()), short(e.keepGems))
			task.wait(2)
			continue
		end

		st.status = ("กำลังสุ่ม %s (ตอนนี้ %s)"):format(nameOf(target), gradeLabel(gradeOf(target)))
		local ok, why = rollOnce(target)
		if ok then
			if satisfied(target, set) then
				st.done += 1
				if e.lockDone then e.locked[target.Id] = gradeOf(target); sv() end
				pushLog(("%s ได้ %s แล้ว · ใช้ %d ครั้ง (%s เพชร)"):format(nameOf(target), gradeLabel(gradeOf(target)),
					st.curRolls, short(st.curRolls * COST)))
				pushLog("หน้าเกมอาจโชว์เกรดเก่าอีกพักนึง (ข้อมูลเกมตามไม่ทัน) อย่ากดสุ่มซ้ำ")
				st.cur = nil
			end
		elseif why == "RateLimited" then
			-- rollOnce already widened the gap; the next call waits it out
		elseif why == "NoGems" then
			st.status = "เพชรหมด"
			task.wait(3)
		elseif why == "Trading" then
			st.status = "เทรดอยู่ สุ่มเกรดไม่ได้"
			task.wait(3)
		elseif why == "Missing" then
			pushLog(("%s หายไปแล้ว (ขาย/โดนขโมย) ข้าม"):format(nameOf(target)))
			for i = #e.chars, 1, -1 do if e.chars[i] == target.Id then table.remove(e.chars, i) end end
			sv()
		else
			st.err = why
			task.wait(1)
		end
	end
end)

-- ------------------------------------------------------------------ anti-afk
local idleConn
pcall(function()
	local VU = game:GetService("VirtualUser")
	idleConn = plr.Idled:Connect(function()
		if not e.antiAfk then return end
		pcall(function() VU:CaptureController(); VU:ClickButton2(Vector2.new()) end)
	end)
end)
task.spawn(function()
	while alive() do task.wait(1) end
	if idleConn then pcall(function() idleConn:Disconnect() end) end
end)


-- ================================================================== auto summon
-- Shared.Configs.SummonConfig: Banners {Starfall (StarShard, tiers Normal 5 / Gold 15 / Diamond 40 per summon),
-- Eclipse (Essence, x1 1 / x10 5 / x50 20, featured unit rotates every Rotation.Seconds)}; Paid = UniversalShard /
-- GoldenSeal, x10 only. Remotes Summon.Roll:Invoke({Count, Tier, Banner, Paid}) -> {Success, Units = {{Unit, Rarity,
-- Divine}}, State, SoldCount, SoldCash} or {Success=false, Message}. RateLimit 0.6 s. Summon.State:Invoke() is read-only.
local SummonConfig = require(Shared.Configs.SummonConfig)
local sumRoll = Remotes.Get(SummonConfig.Remote.Namespace, SummonConfig.Remote.Roll)
local sumStateRemote = Remotes.Get(SummonConfig.Remote.Namespace, SummonConfig.Remote.State)
local SUM_GAP = (tonumber(SummonConfig.RateLimit) or 0.6) + 0.05
local sst = {status = "ปิดอยู่", rolls = 0, spent = {}, log = {}, got = {}, state = {}, err = "-"}
getgenv().__SAPDBG.sst = sst

local function sumLog(line)
	table.insert(sst.log, 1, os.date("%H:%M:%S ") .. line)
	while #sst.log > 12 do table.remove(sst.log) end
end
local function bannerT() return SummonConfig.GetBanner(e.sumBanner) or SummonConfig.Banners[1] end
local function refreshSumState()
	local ok, res = pcall(function() return sumStateRemote:Invoke() end)
	if ok and type(res) == "table" then sst.state = res end
end
local function haveCur(cur)
	local a = plr:GetAttribute(cur .. "Count")
	if a ~= nil then return math.max(0, math.floor(tonumber(a) or 0)) end
	local s = sst.state
	local v = cur == SummonConfig.Currency and s.Shards or cur == SummonConfig.Paid.Currency and s.Universal
		or cur == "Essence" and s.Essence or cur == "GoldenSeal" and s.Seals or 0
	return math.max(0, math.floor(tonumber(v) or 0))
end
local function curName(cur)
	return (SummonConfig.ShardNames and SummonConfig.ShardNames[cur]) or (cur == "GoldenSeal" and "Golden Seal") or cur
end
local function tierOf() return bannerT().NoTiers and SummonConfig.Tiers[1].Id or e.sumTier end
local function featuredNow()
	local ok, f = pcall(SummonConfig.GetFeatured, bannerT())
	if not ok or f == nil then return nil end
	return type(f) == "table" and f[1] or f
end
local function featuredLeft()
	local r = bannerT().Rotation
	if not r or not r.Seconds then return nil end
	return r.Seconds - ((os.time() - (r.Start or 0)) % r.Seconds)
end
-- the largest pull that is affordable and fits what is left of the summon cap
local function pickCount(remaining)
	local counts = e.sumPaid and SummonConfig.Paid.Counts or SummonConfig.Counts
	local best
	for _, n in ipairs(counts) do
		if (e.sumBatch == 0 or n == e.sumBatch) and (not remaining or n <= remaining) then
			local cur, amt = SummonConfig.GetCost(bannerT(), tierOf(), n, e.sumPaid or nil)
			if cur and haveCur(cur) - (tonumber(amt) or math.huge) >= (e.sumPaid and 0 or e.sumKeep) then
				if not best or n > best.n then best = {n = n, cur = cur, amt = amt} end
			end
		end
	end
	return best
end
local function sumStop(why)
	e.sumOn = false
	sst.status = why
	sst.reason = why
	pcall(function() restoreCaps(); if sst.toggle then sst.toggle:UpdateState(false) end end)
end
local function hitsTarget(u)
	if type(u) ~= "table" then return false end
	if table.find(e.sumUnits, u.Unit) then return true end
	if e.sumRarity ~= "" then
		local ok, have = pcall(SummonConfig.RankOf, u.Rarity)
		local ok2, want = pcall(SummonConfig.RankOf, e.sumRarity)
		if ok and ok2 and tonumber(have) and tonumber(want) and have >= want then return true end
	end
	return false
end

task.spawn(function()
	local done, lastSend = 0, 0
	while alive() do
		if not e.sumOn then done = 0; task.wait(0.3) continue end
		if e.sumFeatWait and bannerT().Rotation then
			local f = featuredNow()
			if not (f and table.find(e.sumFeat, f)) then
				sst.status = ("รอ Featured ที่เลือก · ตอนนี้ %s · เปลี่ยนในอีก %s วิ"):format(tostring(f), tostring(featuredLeft()))
				task.wait(1)
				continue
			end
		end
		local remaining = e.sumMax > 0 and (e.sumMax - done) or nil
		if remaining and remaining <= 0 then sumStop(("ครบ %d ครั้งที่ตั้งไว้แล้ว"):format(e.sumMax)); sumLog("ครบจำนวนที่ตั้งไว้"); continue end
		if not next(sst.state) then refreshSumState() end
		local pick = pickCount(remaining)
		if not pick then
			local cur = SummonConfig.GetCost(bannerT(), tierOf(), 1, e.sumPaid or nil)
			sumStop(("%s ไม่พอ (มี %s · กันไว้ %s)"):format(curName(cur), comma(haveCur(cur)), comma(e.sumPaid and 0 or e.sumKeep)))
			sumLog("หยุด: เงินสุ่มไม่พอ")
			continue
		end
		local waitFor = lastSend + SUM_GAP - os.clock()
		if waitFor > 0 then task.wait(waitFor) end
		if not e.sumOn then continue end
		sst.status = ("กำลังสุ่ม %s x%d (%s %s)"):format(bannerT().Title or e.sumBanner, pick.n, comma(pick.amt), curName(pick.cur))
		lastSend = os.clock()
		local ok, res = pcall(function()
			return sumRoll:Invoke({Count = pick.n, Tier = tierOf(), Banner = bannerT().Id, Paid = e.sumPaid or nil})
		end)
		if ok and type(res) == "table" and res.Success then
			if type(res.State) == "table" then sst.state = res.State end
			done += pick.n
			sst.rolls += pick.n
			sst.spent[pick.cur] = (sst.spent[pick.cur] or 0) + (tonumber(pick.amt) or 0)
			local hit
			for _, u in ipairs(type(res.Units) == "table" and res.Units or {}) do
				local rar = tostring(u.Rarity)
				sst.got[rar] = (sst.got[rar] or 0) + 1
				local okR, rank = pcall(SummonConfig.RankOf, u.Rarity)
				if (okR and tonumber(rank) and rank >= 3) or u.Divine then
					sumLog(("ได้ %s (%s)%s"):format(CharacterConfig.GetDisplayName(u.Unit) or tostring(u.Unit), rar, u.Divine and " ✦" or ""))
				end
				if not hit and hitsTarget(u) then hit = u end
			end
			if hit then
				sumStop(("ได้ %s (%s) แล้ว · หยุด"):format(CharacterConfig.GetDisplayName(hit.Unit) or tostring(hit.Unit), tostring(hit.Rarity)))
				sumLog(("เป้าแตก: %s (%s) หลังสุ่ม %d ครั้ง"):format(CharacterConfig.GetDisplayName(hit.Unit) or tostring(hit.Unit), tostring(hit.Rarity), done))
			end
		else
			local msg = ok and type(res) == "table" and tostring(res.Message or "Failed") or tostring(res)
			if msg == SummonConfig.Messages.RateLimited then
				task.wait(0.5)
			elseif msg == SummonConfig.Messages.Trading then
				sst.status = "เทรดอยู่ สุ่มไม่ได้"
				task.wait(3)
			else
				sst.err = msg
				refreshSumState()
				if msg:find("Not enough") then sumStop("หยุด: " .. msg) else task.wait(1) end
			end
		end
	end
end)
task.spawn(function()   -- the game updates shard counts on attributes; Essence / Seals / pity come from Summon.State
	while alive() do
		refreshSumState()
		for _ = 1, 20 do if not alive() then break end task.wait(1) end
	end
end)

-- ================================================================== dungeon keepers + auto rebirth
-- The dungeon (place 95246865696948) keeps its toggles as player attributes DungeonAfk / DungeonAutoReplay /
-- DungeonAutoUlt, set through Remotes "Towers" SetAfk / SetAutoReplay / SetAutoUlt (bool). The fight AUTO lives on the
-- HUD (DungeonHud.Bottom.Controls.Auto, "AUTO: ON/OFF"); pressing it through its Activated connection runs the game's
-- own toggle, so the HUD and server stay in step (checked live 2026-12-22: OFF -> ON both ways).
local dst = {fixed = {}, last = {}, rebirthStatus = "-", rebirths = 0, log = {}}
getgenv().__SAPDBG.dst = dst
local function dLog(line)
	table.insert(dst.log, 1, os.date("%H:%M:%S ") .. line)
	while #dst.log > 8 do table.remove(dst.log) end
end
local function keepAttr(flag, attr, remoteName, label)
	if not e[flag] then return end
	if plr:GetAttribute(attr) == true then return end
	-- outside a dungeon the attribute does not exist: nothing to keep on (was firing the remote every 4 s in the lobby)
	if plr:GetAttribute(attr) == nil and not plr.PlayerGui:FindFirstChild("DungeonHud") then return end
	if os.clock() - (dst.last[attr] or 0) < 4 then return end
	dst.last[attr] = os.clock()
	pcall(function() Remotes.Get("Towers", remoteName):Fire(true) end)
	dst.fixed[label] = (dst.fixed[label] or 0) + 1
	dLog(label .. " ปิดอยู่ → เปิดกลับ")
end
local function hudAuto()
	local hud = plr:FindFirstChildOfClass("PlayerGui") and plr.PlayerGui:FindFirstChild("DungeonHud")
	local btn = hud and hud.Enabled and hud:FindFirstChild("Bottom") and hud.Bottom:FindFirstChild("Controls")
		and hud.Bottom.Controls:FindFirstChild("Auto")
	local txt = btn and btn.Visible and btn:FindFirstChild("Text")
	return btn, txt and txt.Text
end
task.spawn(function()
	while alive() do
		pcall(function()
			keepAttr("keepAfk", "DungeonAfk", "SetAfk", "AFK")
			keepAttr("keepReplay", "DungeonAutoReplay", "SetAutoReplay", "AUTO REPLAY")
			keepAttr("keepUlt", "DungeonAutoUlt", "SetAutoUlt", "AUTO ULT")
			if e.keepAuto then
				local btn, txt = hudAuto()
				if btn and txt and txt:upper():find("OFF") and os.clock() - (dst.last.auto or 0) > 4 then
					dst.last.auto = os.clock()
					local fired = false
					pcall(function() for _, c in ipairs(getconnections(btn.Activated)) do c:Fire(); fired = true end end)
					if not fired then pcall(function() Remotes.Get("Towers", "SetAuto"):Fire(true) end) end
					dst.fixed.AUTO = (dst.fixed.AUTO or 0) + 1
					dLog("AUTO ปิดอยู่ → เปิดกลับ")
				end
			end
		end)
		task.wait(1)
	end
end)

-- Instant Skip / Replay. Every cinematic in this game (UpdateCinematic, AdminAbuseCinematic, the Christmas intro)
-- puts its SKIP button on a "BarBottom" bar and listens on Skip.Activated; the join loading screen has its own
-- GameLoadingScreen.Loading.Skip (hidden for the first 5 s). Firing those Activated connections is the same as the
-- click, so the button does not have to be visible yet. Only these named spots: other "Skip" buttons in this game
-- (treadmill skip, growth skip) are Robux / item purchases. Replay: the end panel DungeonHud.Defeat holds
-- Replay / Next / Leave (UI.Helpers.PadNav); any Dungeon/Raid/Tower screen with a shown "Replay" button counts.
local qst = {skips = 0, replays = 0, lastReplay = 0, cand = setmetatable({}, {__mode = "k"})}
getgenv().__SAPDBG.qst = qst
local function shown(g)
	local o = g
	while o and o ~= plr.PlayerGui do
		if o:IsA("GuiObject") and not o.Visible then return false end
		if o:IsA("LayerCollector") and not o.Enabled then return false end
		o = o.Parent
	end
	return o == plr.PlayerGui
end
local function isSkipBtn(d)
	if not (d:IsA("GuiButton") and d.Name == "Skip") then return false end
	if d.Parent and d.Parent.Name == "BarBottom" then return true end
	-- raid (Infinite Train): films play in MugenCinematic, the dungeon/raid intro in DungeonIntro; Skip = a vote
	-- (Towers SkipFilm), guarded by the game so repeat presses do nothing
	local sg = d:FindFirstAncestorWhichIsA("LayerCollector")
	if sg and (sg.Name == "MugenCinematic" or sg.Name == "DungeonIntro") then return true end
	local l = d.Parent and d.Parent.Parent
	return d.Parent and d.Parent.Name == "Loading" and l and l.Name == "GameLoadingScreen"
end
local function isReplayBtn(d)
	if not (d:IsA("GuiButton") and d.Name == "Replay") then return false end
	local sg = d:FindFirstAncestorWhichIsA("LayerCollector")
	local n = sg and sg.Name:lower() or ""
	return n:find("dungeon") or n:find("raid") or n:find("tower")
end
local function fireBtn(b)
	local n = 0
	pcall(function() for _, c in ipairs(getconnections(b.Activated)) do c:Fire(); n += 1 end end)
	if n == 0 then pcall(function() for _, c in ipairs(getconnections(b.MouseButton1Click)) do c:Fire(); n += 1 end end) end
	return n
end
local function watchGui(d)
	if isSkipBtn(d) then qst.cand[d] = {kind = "skip", at = 0}
	elseif isReplayBtn(d) then qst.cand[d] = {kind = "replay", at = 0} end
end
pcall(function()
	for _, d in ipairs(plr.PlayerGui:GetDescendants()) do watchGui(d) end
	local qConn
	qConn = plr.PlayerGui.DescendantAdded:Connect(function(d)
		if not alive() then qConn:Disconnect() return end
		watchGui(d)
	end)
end)
task.spawn(function()
	while alive() do
		if e.autoSkip or e.fastReplay then
			local now = os.clock()
			for b, st in pairs(qst.cand) do
				if not b.Parent then qst.cand[b] = nil
				elseif st.kind == "skip" and e.autoSkip then
					-- fire once the game has hooked the button; again only if it is still up 3 s later
					if now - st.at > 3 and b.Parent and shown(b.Parent) and (st.at == 0 or b.Visible) and fireBtn(b) > 0 then
						st.at = now
						qst.skips += 1
						dLog("กด SKIP ให้ (" .. (b.Parent and b.Parent.Name or "?") .. ")")
					end
				elseif st.kind == "replay" and e.fastReplay and shown(b)
					and now - (st.at or 0) > (b:FindFirstAncestor("RaidEnd") and 0.25 or 1.5) then
					-- RaidEnd ignores presses until its panel is Ready and once Voted, so keep pressing until it closes
					st.at = now
					if fireBtn(b) > 0 and now - qst.lastReplay > 3 then
						qst.replays += 1
						dLog("กด REPLAY ให้ทันที (" .. (b:FindFirstAncestorWhichIsA("LayerCollector") or b).Name .. ")")
					end
					qst.lastReplay = now
				end
			end
		end
		task.wait(0.05)
	end
end)

-- Still screen: the dungeon shakes the camera on hits/explosions through ClientFX.Shake, which only moves the camera
-- while the game setting "CameraShake" is not false (Shared.Data.SettingsConfig, default true). Flip the game's own
-- setting through Settings.Update (same call the settings menu makes) and keep the client cache in step.
local SettingsUtils
pcall(function() SettingsUtils = require(Shared.Utilities.SettingsUtils) end)
task.spawn(function()
	local lastFix = 0
	while alive() do
		if e.noShake and SettingsUtils and SettingsUtils.Get("CameraShake") ~= false and os.clock() - lastFix > 5 then
			lastFix = os.clock()
			pcall(function() Remotes.Get("Settings", "Update"):Invoke({Id = "CameraShake", Value = false}) end)
			pcall(function() SettingsUtils.SetCache("CameraShake", false) end)
			dLog("Camera Shake ของเกม → ปิด")
		end
		task.wait(1)
	end
end)

-- The raid's own "Skip Cinematics" (setting RaidSkipFilms): with it on the game votes skip by itself the moment a
-- film starts. Auto Skip turns it on and gives it back when switched off (only if it was ours).
task.spawn(function()
	local mine = false
	while alive() do
		if SettingsUtils then
			local cur = SettingsUtils.Get("RaidSkipFilms")
			local want = e.autoSkip and true or (mine and false or nil)
			if want ~= nil and cur ~= nil and cur ~= want then
				pcall(function() Remotes.Get("Settings", "Update"):Invoke({Id = "RaidSkipFilms", Value = want}) end)
				pcall(function() SettingsUtils.SetCache("RaidSkipFilms", want) end)
				mine = want
				dLog("Skip Cinematics ของ Raid → " .. (want and "เปิด" or "ปิด"))
			elseif not e.autoSkip then
				mine = false
			end
		end
		task.wait(1)
	end
end)

-- ================================================================== raid (Infinite Train) weapon + chests
-- Weapon: Controllers.RaidWeapon.Use(slot) is what the panel buttons / Z X C keys call - 0 = basic hit (game cooldown
-- Basic.Cooldown, lunges at the nearest enemy), 1/2 = skills (own cooldowns; RaidHud.Weapon.SkillN.Time label is
-- visible while cooling down), 3 = weapon ULT (needs player attribute RaidUlt >= 100). Only while
-- RaidHud.WeaponPanel.Shown() (hidden during films). Chests: workspace.RaidChestsFolder parts carry a ProximityPrompt
-- "RaidChestPrompt" (attr RaidChest = index, Hold 0); its Triggered fires Towers.RaidChest(index). The server checks
-- reach (RaidChestConfig.Reach 17 + ReachSlack 8), so only chests already within reach are opened - no walking.
local rdst = {log = {}, uses = {[0] = 0, 0, 0, 0}, chests = 0, last = {}, asked = setmetatable({}, {__mode = "k"}),
	tries = setmetatable({}, {__mode = "k"}), farSaid = setmetatable({}, {__mode = "k"})}
pcall(function() rdst.chestCfg = require(Shared.Configs.RaidChestConfig) end)
function rdst.chestInfo(pr)
	local name = tostring(pr.ObjectText):gsub(" Chest$", "")
	for _, c in pairs(rdst.chestCfg and rdst.chestCfg.Chests or {}) do
		if c.Name == name then return c end
	end
	return nil
end
getgenv().__SAPDBG.rdst = rdst
function rdst.add(line)
	table.insert(rdst.log, 1, os.date("%H:%M:%S ") .. line)
	while #rdst.log > 8 do table.remove(rdst.log) end
end
function rdst.mods()
	if rdst.RW and rdst.WP then return true end
	local C = plr:FindFirstChild("PlayerScripts") and plr.PlayerScripts:FindFirstChild("Client")
		and plr.PlayerScripts.Client:FindFirstChild("Controllers")
	local rw = C and C:FindFirstChild("RaidWeapon")
	local wp = C and C:FindFirstChild("RaidHud") and C.RaidHud:FindFirstChild("WeaponPanel")
	if rw and wp then pcall(function() rdst.RW = require(rw); rdst.WP = require(wp) end) end
	restoreCaps()
	return rdst.RW ~= nil and rdst.WP ~= nil
end
function rdst.skillReady(i)
	local hud = plr.PlayerGui:FindFirstChild("RaidHud")
	local w = hud and hud.Enabled and hud:FindFirstChild("Weapon")
	local b = w and w:FindFirstChild("Skill" .. i)
	if not (b and b.Visible) then return false end
	local t = b:FindFirstChild("Time")
	return not (t and t.Visible)
end
-- Boss film "CLICK! CLICK! CLICK!" (Akaza clash, MugenTrain.BossFilms): the film's own InputBegan handler fires
-- Towers.Weapon {Slot = 5} per click while film.Pushing. The live film table is the 1st upvalue of BossFilms.ClashEnd
-- (nil when no clash), so we read film.Pushing exactly instead of guessing from the label.
rdst.clashes, rdst.clashClicks = 0, 0
function rdst.clashFilm()
	if not rdst.BF then
		local C = plr:FindFirstChild("PlayerScripts") and plr.PlayerScripts:FindFirstChild("Client")
			and plr.PlayerScripts.Client:FindFirstChild("Controllers")
		local mt = C and C:FindFirstChild("MugenTrain")
		local bf = mt and mt:FindFirstChild("BossFilms")
		if bf then pcall(function() rdst.BF = require(bf) end) end
		restoreCaps()
		if not rdst.BF then return nil end
	end
	local ok, ups = pcall(debug.getupvalues, rdst.BF.ClashEnd)
	local film = ok and type(ups) == "table" and ups[1]
	return type(film) == "table" and film or nil
end
function rdst.use(slot)
	local ok = pcall(rdst.RW.Use, slot)
	restoreCaps()
	if ok then rdst.uses[slot] += 1 end
	return ok
end
pcall(function()
	local evConn
	evConn = Remotes.Get("Towers", "Event"):Connect(function(a)
		if not alive() then pcall(function() evConn:Disconnect() end) return end
		if type(a) ~= "table" then return end
		if a.Kind == "RaidChests" and type(a.Chests) == "table" then
			local best, bestRank, bestLuck = nil, -1, -1
			for i, c in ipairs(a.Chests) do
				local info
				for _, x in pairs(rdst.chestCfg and rdst.chestCfg.Chests or {}) do if x.Name == c.Name then info = x end end
				local rank, luck = info and info.Rank or 0, info and info.ShownLuck or 0
				if rank > bestRank or rank == bestRank and luck > bestLuck then best, bestRank, bestLuck = i, rank, luck end
			end
			if best then
				rdst.row = {index = best, name = tostring(a.Chests[best].Name), rank = bestRank, count = #a.Chests,
					at = os.clock(), nextTry = 0, tries = 0}
			end
		elseif a.Kind == "RaidChestOpened" and rdst.row and not rdst.row.opened then
			local row = rdst.row
			row.opened = true
			if e.raidChests and row.tries > 0 then
				rdst.chests += 1
				rdst.add(("เปิด %s (rank %d จาก %d กล่อง) ใน %.1f วิ%s"):format(tostring(a.Name or row.name), row.rank, row.count,
					os.clock() - row.at, a.Index == row.index and "" or (" · เกมเปิดกล่อง #" .. tostring(a.Index))))
			end
		elseif a.Kind == "RaidChestsEnd" then
			rdst.row = nil
		end
	end)
end)
task.spawn(function()
	local lastFilm
	while alive() do
		local film = e.raidClash and rdst.clashFilm()
		if film and film.Pushing then
			if film ~= lastFilm then
				lastFilm = film
				rdst.clashes += 1
				rdst.add("CLICK! CLICK! โผล่ เริ่มกดให้")
			end
			pcall(function() Remotes.Get("Towers", "Weapon"):Fire({DX = 0, DZ = 1, Target = 0, Slot = 5}) end)
			pcall(function()   -- same feedback the real click gives
				film.Kick = 1
				if film.Pop then film.Pop.Scale = 1.25; game:GetService("TweenService"):Create(film.Pop, TweenInfo.new(0.12), {Scale = 1}):Play() end
			end)
			rdst.clashClicks += 1
			task.wait(1 / 12)   -- 12 clicks/s = a fast human clicker
		else
			if lastFilm and lastFilm.Ended then
				rdst.add("CLICK! จบ: " .. (lastFilm.Won and "ชนะ" or "แพ้"))
				lastFilm = nil
			end
			task.wait(0.1)
		end
	end
end)
task.spawn(function()
	local reach
	pcall(function() reach = require(Shared.Configs.RaidChestConfig).Reach end)
	reach = (tonumber(reach) or 17) + 5
	while alive() do
		pcall(function()
			local now = os.clock()
			if (e.raidAttack or e.raidSkills or e.raidUlt) and rdst.mods() and rdst.WP.Shown() then
				if e.raidUlt and (tonumber(plr:GetAttribute("RaidUlt")) or 0) >= 100 and now - (rdst.last[3] or 0) > 1 then
					rdst.last[3] = now
					if rdst.use(3) then rdst.add("ULT อาวุธ (C)") end
				end
				if e.raidSkills then
					for i = 1, 2 do
						if rdst.skillReady(i) and now - (rdst.last[i] or 0) > 0.5 then
							rdst.last[i] = now
							rdst.use(i)
						end
					end
				end
				if e.raidAttack then rdst.use(0) end
			end
			-- The row arrives whole in the Towers Event "RaidChests" (Chests[i] = {Name, X, Z}). Measured 2026-12-26: asking
			-- for ANY chest makes the server open the whole row in order #1, #2, #3 (~1.5 s apart, first ~3.5 s after the
			-- row lands - asking earlier does not make it sooner). Ask for the top rank anyway, every 0.3 s until
			-- "RaidChestOpened".
			local row = rdst.row
			if e.raidChests and row and not row.opened and now >= row.nextTry and row.tries < 30 then
				row.nextTry = now + 0.3
				row.tries += 1
				pcall(function() Remotes.Get("Towers", "RaidChest"):Fire(row.index) end)
				if row.tries == 30 then rdst.add("กล่อง " .. row.name .. " เปิดไม่ได้ (น่าจะไกลเกิน) เดินไปกดเอง") end
			end
		end)
		task.wait(0.1)
	end
end)

-- ================================================================== Auto Buy Unit (DungeonShop rotation)
-- The 6-slot unit rotation (DungeonShopConfig.Rotation, Period 43200 s) shares one stock across ALL servers:
-- sold count = ServerData "ExclusiveStock"[RotationStockKey(name, cycle)], total = RotationStock(name).
-- The shop's own Pay module can pay without Robux: Monetization.BuyWithSeal(ProductId) = 1 Golden Seal a unit,
-- Monetization.BuyWithEssence({ProductId, Expected = cost}) = ceil(RobuxPrice / Essence.Robux) Essence, Essence.Count
-- buys a day. This never prompts a Robux purchase.
local ust = {log = {}, bought = 0, done = {}, wait = {}, price = {}, cost = {}, payWait = {}}
getgenv().__SAPDBG.ust = ust
pcall(function()
	ust.DS = require(Shared.Configs.DungeonShopConfig)
	ust.SD = require(Shared.Modules.DataReceiver.ServerData)
end)
restoreCaps()
ust.rars = {"???", "Absolute", "Immortal", "Supreme", "Divinity", "Above All"}
function ust.add(line)
	table.insert(ust.log, 1, os.date("%H:%M:%S ") .. line)
	while #ust.log > 8 do table.remove(ust.log) end
end
function ust.slots(cycleOffset)
	local DS = ust.DS
	if not DS then return {}, 0, 0 end
	local now = workspace:GetServerTimeNow()
	local cyc = DS.RotationCycle(now) + (cycleOffset or 0)
	local sold = ust.SD and ust.SD.Get(DS.ExclusiveStock.DataKey)
	local out = {}
	for i, name in ipairs(DS.GetRotation(cyc) or {}) do
		local key = DS.RotationStockKey(name, cyc)
		local total = tonumber(DS.RotationStock(name)) or 0
		local soldN = type(sold) == "table" and tonumber(sold[key])
		local okR, rar = pcall(DS.RotationRarity, name)
		local offer = DS.Offers[name]
		out[i] = {name = name, rar = okR and tostring(rar) or "?", key = key, total = total,
			left = soldN and math.max(0, total - soldN) or nil, pid = offer and offer.ProductId}
	end
	return out, cyc, DS.RotationEndsAt(cyc) - now
end
function ust.essenceCost(pid)
	if ust.cost[pid] then return ust.cost[pid] end
	local DS = ust.DS
	local spin = DS.SpinEssence and DS.SpinEssence[pid]
	if spin then return spin end
	local price = ust.price[pid]
	return price and math.max(1, math.ceil(price / DS.Essence.Robux)) or nil
end
function ust.fetchPrices(list)
	for _, u in ipairs(list) do
		if u.pid and ust.price[u.pid] == nil then
			ust.price[u.pid] = false
			task.spawn(function()
				local ok, info = pcall(function()
					return game:GetService("MarketplaceService"):GetProductInfo(u.pid, Enum.InfoType.Product)
				end)
				ust.price[u.pid] = ok and info and tonumber(info.PriceInRobux) or nil
			end)
		end
	end
end
function ust.buy(u)
	local pay = e.ushPay
	local res
	if pay == "Essence" then
		local cost = ust.essenceCost(u.pid)
		if not cost then return end
		if (tonumber(plr:GetAttribute("EssenceCount")) or 0) < cost then
			ust.payWait[pay] = os.clock() + 30
			ust.add(("Essence ไม่พอซื้อ %s (ต้องใช้ %d)"):format(u.name, cost))
			return
		end
		local ok, r = pcall(function()
			return Remotes.Get("Monetization", "BuyWithEssence"):Invoke({ProductId = u.pid, Expected = cost})
		end)
		res = ok and type(r) == "table" and r or {}
	else
		if (tonumber(plr:GetAttribute("GoldenSealCount")) or 0) < 1 then
			ust.payWait[pay] = os.clock() + 30
			ust.add("Golden Seal หมด (ดรอปจากดันชั้น 80 ขึ้นไป)")
			return
		end
		local ok, r = pcall(function() return Remotes.Get("Monetization", "BuyWithSeal"):Invoke(u.pid) end)
		res = ok and type(r) == "table" and r or {}
	end
	restoreCaps()
	if res.Success then
		ust.done[u.key] = (ust.done[u.key] or 0) + 1
		ust.bought += 1
		ust.add(("ซื้อได้ %s (%s) ด้วย %s"):format(u.name, u.rar, pay == "Essence" and "Essence" or "Golden Seal"))
		return
	end
	local why, left = res.Reason, tonumber(res.Left) or 0
	if why == "Price" and type(res.Cost) == "number" then
		ust.cost[u.pid] = res.Cost   -- server's real price: retry at once
	elseif why == "NotEnough" then
		ust.payWait[pay] = os.clock() + 30
		ust.add(("%s ไม่พอซื้อ %s"):format(pay == "Essence" and "Essence" or "Golden Seal", u.name))
	elseif why == "DailyLimit" or why == "Cooldown" then
		ust.payWait[pay] = os.clock() + math.max(30, left)
		ust.add(("Essence ซื้อครบโควต้าแล้ว รออีก %d นาที"):format(math.ceil(left / 60)))
	elseif why ~= "Busy" then
		ust.wait[u.key] = os.clock() + 3
		ust.add(("ซื้อ %s ไม่ผ่าน: %s"):format(u.name, tostring(why or "ไม่มีคำตอบ")))
	end
end
task.spawn(function()
	while alive() do
		local nap = 0.25
		pcall(function()
			if not (e.ushOn and ust.DS) then return end
			local list, _, endsIn = ust.slots()
			ust.fetchPrices(list)
			if endsIn < 5 then nap = 0.05 end   -- a new rotation: be first on the fresh stock
			if os.clock() < (ust.payWait[e.ushPay] or 0) then return end
			for _, u in ipairs(list) do
				if u.pid and table.find(e.ushRars, u.rar) and (u.left == nil or u.left > 0)
					and (ust.done[u.key] or 0) < e.ushPer and os.clock() >= (ust.wait[u.key] or 0) then
					ust.buy(u)
					if os.clock() < (ust.payWait[e.ushPay] or 0) then break end
				end
			end
		end)
		task.wait(nap)
	end
end)

-- ================================================================== Auto Use Potion
-- A potion is an item with ItemConfig.Potion = boost type (Luck/Cash/Speed/Mutation/GradesLuck/DungeonGems/
-- DungeonDrops/DungeonSpeed), Multiplier, Minutes. Active boost = player attrs <Type>PotionEndsAt (server time) +
-- <Type>PotionMultiplier; owned = player attr <ItemId>Count. Backpack uses one through Items.UseAmount {Id, Amount}.
-- Refill a picked type when its time left drops under the threshold, best multiplier first, never one weaker than
-- the boost still running.
local pst = {log = {}, used = 0, next = {}, list = {}, types = {}}
getgenv().__SAPDBG.pst = pst
pst.names = {Luck = "Luck", Cash = "Cash (เงิน)", Speed = "Speed", Mutation = "Mutation", GradesLuck = "Grade Spell (เกรด)",
	DungeonGems = "Gems ในดัน", DungeonDrops = "Drops ในดัน", DungeonSpeed = "Speed ในดัน"}
pcall(function()
	local IC = require(Shared.Configs.ItemConfig)
	local seen = {}
	for _, cfg in pairs(IC.Items or IC) do
		if type(cfg) == "table" and type(cfg.Potion) == "string" and cfg.Id then
			pst.list[#pst.list + 1] = cfg
			if not seen[cfg.Potion] then seen[cfg.Potion] = true; pst.types[#pst.types + 1] = cfg.Potion end
		end
	end
	table.sort(pst.types)
end)
function pst.add(line)
	table.insert(pst.log, 1, os.date("%H:%M:%S ") .. line)
	while #pst.log > 8 do table.remove(pst.log) end
end
function pst.left(t)
	local ends = plr:GetAttribute(t .. "PotionEndsAt")
	return type(ends) == "number" and math.max(0, ends - workspace:GetServerTimeNow()) or 0
end
function pst.pick(t)
	local cur = pst.left(t) > 0 and (tonumber(plr:GetAttribute(t .. "PotionMultiplier")) or 1) or 0
	local best, own = nil, 0
	for _, cfg in ipairs(pst.list) do
		if cfg.Potion == t then
			local n = tonumber(plr:GetAttribute(cfg.Id .. "Count")) or 0
			own += n
			local m = tonumber(cfg.Multiplier) or 1
			if n > 0 and m >= cur and (not best or m > (tonumber(best.Multiplier) or 1)
				or m == (tonumber(best.Multiplier) or 1) and (tonumber(cfg.Minutes) or 0) > (tonumber(best.Minutes) or 0)) then
				best = cfg
			end
		end
	end
	return best, own
end
task.spawn(function()
	while alive() do
		if e.potOn then
			for _, t in ipairs(e.potTypes) do
				if pst.left(t) <= (tonumber(e.potRefill) or 30) and os.clock() >= (pst.next[t] or 0) then
					local cfg = pst.pick(t)
					if cfg then
						pst.next[t] = os.clock() + 5
						local ok, res = pcall(function() return Remotes.Get("Items", "UseAmount"):Invoke({Id = cfg.Id, Amount = 1}) end)
						restoreCaps()
						if ok and type(res) == "table" and res.Success then
							pst.used += 1
							pst.add(("ใช้ %s x%s %s นาที"):format(pst.names[t] or t, tostring(cfg.Multiplier), tostring(cfg.Minutes)))
						else
							pst.next[t] = os.clock() + 30
							pst.add(("ใช้ %s ไม่ได้: %s"):format(pst.names[t] or t,
								tostring(ok and type(res) == "table" and (res.Message or res.Reason or res.Error) or res)))
						end
					end
				end
			end
		end
		task.wait(1)
	end
end)

local RebirthConfig, RebirthUtil
pcall(function() RebirthConfig = require(Shared.Configs.RebirthConfig) end)
pcall(function() RebirthUtil = require(Shared.Utilities.RebirthUtil) end)
local function rebirthProgress()
	if not (RebirthConfig and RebirthUtil) then return nil end
	local count = tonumber(PlayerData.Get(RebirthConfig.DataKey or "Rebirths")) or tonumber(plr:GetAttribute("Rebirths")) or 0
	local speed = tonumber(PlayerData.Get("Speed")) or 0
	local okN, need = pcall(RebirthUtil.GetRequirement, count)
	return speed, okN and tonumber(need) or math.huge, count
end
task.spawn(function()
	local lastTry = 0
	while alive() do
		local speed, need, count = rebirthProgress()
		if speed then
			dst.rebirthStatus = ("Rebirth %d · Speed %s / %s (%.1f%%)"):format(count, short(speed), short(need), math.min(100, speed / need * 100))
			if e.autoRebirth and speed >= need and os.clock() - lastTry > (tonumber(RebirthConfig.RateLimit) or 2) + 1 then
				lastTry = os.clock()
				local ok, res = pcall(function()
					return Remotes.Get(RebirthConfig.Remote.Namespace, RebirthConfig.Remote.Request):Invoke()
				end)
				if ok and type(res) == "table" and res.Success then
					dst.rebirths += 1
					dLog(("Rebirth สำเร็จ → %d"):format(count + 1))
				else
					dLog("Rebirth ไม่ผ่าน: " .. tostring(ok and type(res) == "table" and (res.Message or res.Reason) or res))
				end
			end
		else
			dst.rebirthStatus = "เกมนี้ไม่มีระบบ Rebirth ให้อ่าน"
		end
		task.wait(1)
	end
end)

-- Opening Luck board (LuckMachineConfig, "Hatch Luck" in code): level = player attribute HatchLuckLevel, price per level
-- LuckMachineConfig.GetPrice(level), bought with Cash through Remotes LuckMachine.Upgrade:Invoke("One"|"Max") - the
-- same calls as the board's two buttons. "Max" buys up to MaxPerPurchase (1000) levels with ALL cash, so it is only
-- sent when that whole batch also fits inside the part of cash the user allows; otherwise single levels.
local LuckMachineConfig
pcall(function() LuckMachineConfig = require(Shared.Configs.LuckMachineConfig) end)
local lst = {status = "ปิดอยู่", ups = 0, levels = 0, spent = 0, err = "-", recent = {}}
getgenv().__SAPDBG.lst = lst
local function luckRemoteReady()
	local f = game:GetService("ReplicatedStorage"):FindFirstChild("Remotes")
	return LuckMachineConfig and f and f:FindFirstChild(LuckMachineConfig.Remote.Namespace) ~= nil
end
-- Reserve = a fixed cash floor, taken when Auto is switched on (or the % is changed): floor = cash * keep%.
-- (A % of *current* cash re-checked before every press is no floor at all: each press may spend 1% of what is left,
-- which drained 3.5e35 -> 9e31 in seconds on 2026-12-24.) PlayerData Cash refreshes about once a second while
-- presses go out ~8/s, so every press sent in the last 2.5 s is subtracted from it again before checking the floor.
local function luckCash()
	local cash = tonumber(PlayerData.Get("Cash")) or 0
	local now, pending = os.clock(), 0
	for i = #lst.recent, 1, -1 do
		local r = lst.recent[i]
		if now - r[1] > 2.5 then table.remove(lst.recent, i) else pending += r[2] end
	end
	return cash - pending, cash
end
function lst.setFloor()
	local cash = tonumber(PlayerData.Get("Cash")) or 0
	lst.floor = cash * math.clamp(tonumber(e.luckKeepPct) or 0, 0, 99) / 100
end
local function luckPlan()
	local lv = LuckMachineConfig.NormalizeLevel(plr:GetAttribute(LuckMachineConfig.Attribute))
	if lst.lastLevel and lv < lst.lastLevel - 20000 then lst.lastLevel = nil end   -- level was reset
	if lst.lastLevel and lst.lastLevel > lv then lv = lst.lastLevel end
	if not lst.floor then lst.setFloor() end
	local est = luckCash()
	local spare = est - lst.floor
	local price = LuckMachineConfig.GetPrice(lv)
	local cap = tonumber(e.luckMaxLevel) or 0
	if cap > 0 and lv >= cap then return nil, lv, price, ("ถึงเลเวลที่ตั้งไว้แล้ว (%s)"):format(comma(cap)) end
	if price > spare then
		return nil, lv, price, ("รอเงิน: เลเวลถัดไป %s · เกินเงินที่กันไว้ %s"):format(short(price), short(math.max(0, spare)))
	end
	-- Max only when a FULL batch (MaxPerPurchase levels) fits above the floor: the server spends with the real cash,
	-- so a partial batch could buy more than planned, a full batch never can
	local nFit, costFit = LuckMachineConfig.GetMaxPurchase(lv, spare)
	if nFit >= LuckMachineConfig.MaxPerPurchase and (cap <= 0 or lv + nFit <= cap) then
		return "Max", lv, price, nil, nFit, costFit
	end
	return "One", lv, price, nil, 1, price
end
task.spawn(function()
	-- Fastest the server allows: it answers in ~60 ms and only refuses ("BUSY") requests closer than RateLimitSeconds
	-- (0.12 s) to the previous one (measured 2026-12-24), so requests go out on that clock without waiting for the
	-- reply. Each reply carries the new Level, which keeps the budget check ahead of the lagging attribute.
	local minGap = (tonumber(LuckMachineConfig and LuckMachineConfig.RateLimitSeconds) or 0.12) + 0.001
	lst.gap = minGap + 0.01   -- self-tunes: BUSY widens it, clean replies narrow it back toward the limit
	local nextFire, holdUntil, inflight = 0, 0, 0
	while alive() do
		if not e.luckOn then
			lst.status = "ปิดอยู่"
			task.wait(0.5)
		elseif not luckRemoteReady() then
			lst.status = "ไม่มีบอร์ด Opening Luck ในแมพนี้ (อยู่ที่ฐานในล็อบบี้)"
			task.wait(1)
		else
			local now = os.clock()
			if now >= nextFire and now >= holdUntil and inflight < 4 then
				local ok, err = pcall(function()
					local mode, lv, price, why, n, cost = luckPlan()
					if not mode then lst.status = why holdUntil = now + 1 return end
					nextFire = now + lst.gap
					table.insert(lst.recent, {now, cost})
					inflight += 1
					task.spawn(function()
						local okI, res = pcall(function()
							return Remotes.Get(LuckMachineConfig.Remote.Namespace, LuckMachineConfig.Remote.Upgrade):Invoke(mode)
						end)
						inflight -= 1
						if okI and type(res) == "table" and res.Success then
							local newLv = tonumber(res.Level) or (lv + n)
							local got = math.max(0, newLv - (lst.lastLevel or lv))
							lst.lastLevel = math.max(lst.lastLevel or 0, newLv)
							lst.ups += 1
							lst.gap = math.max(minGap, lst.gap - 0.0005)
							lst.levels += got
							lst.spent += cost
							lst.status = ("อัปแล้ว → %s (Luck %s) · ยิง %s ครั้ง/วิ"):format(comma(lst.lastLevel),
								LuckMachineConfig.FormatLuck(LuckMachineConfig.GetDisplayLuck(lst.lastLevel)), ("%.1f"):format(1 / lst.gap))
						elseif okI and type(res) == "table" and tostring(res.Message or res.Reason or res.Error) == "BUSY" then
							lst.busy = (lst.busy or 0) + 1
							lst.gap = math.min(0.25, lst.gap + 0.004)
						else
							lst.err = tostring(okI and type(res) == "table" and (res.Message or res.Reason or res.Error) or res)
							lst.status = "เกมไม่ให้อัป: " .. lst.err
							dLog("Opening Luck ไม่ผ่าน: " .. lst.err)
							holdUntil = os.clock() + 3
						end
					end)
				end)
				if not ok then lst.err = tostring(err); lst.status = "Error: " .. lst.err; holdUntil = now + 3 end
			end
			task.wait()
		end
	end
end)
local function luckText()
	if not LuckMachineConfig then return "เกมไม่มีระบบ Opening Luck" end
	local lv = LuckMachineConfig.NormalizeLevel(plr:GetAttribute(LuckMachineConfig.Attribute))
	return table.concat({
		("Opening Luck: เลเวล %s · Luck %s · ราคาเลเวลถัดไป %s"):format(comma(lv),
			LuckMachineConfig.FormatLuck(LuckMachineConfig.GetDisplayLuck(lv)), short(LuckMachineConfig.GetPrice(lv))),
		("Auto Upgrade Luck: %s · %s"):format(e.luckOn and "เปิด" or "ปิด", lst.status),
		("เงิน %s · เส้นกันเงิน %s (%d%%)"):format(short(tonumber(PlayerData.Get("Cash")) or 0), lst.floor and short(lst.floor) or "-", e.luckKeepPct),
		("รอบนี้: อัป %s เลเวล · ใช้เงิน %s"):format(comma(lst.levels), short(lst.spent)),
	}, "\n")
end
getgenv().__SAPDBG.luckText = luckText


-- ================================================================== good-card alerts
-- Packs lying on the map carry the CollectionService tag PacksConfig.SpawnedPackTag; the model is named after the pack
-- and PacksConfig.GetDisplayLuck(PacksConfig.Get(name)) is exactly the "x2187" the game's PackLuck billboard shows
-- (checked against every pack on the map 2026-12-23). Rarity = CharacterConfig.Get(name).Rarity, order RarityRank.
local PacksConfig_ = PacksConfig
local CS = game:GetService("CollectionService")
local RunService = game:GetService("RunService")
local ServerData
pcall(function() ServerData = require(Shared.Modules.DataReceiver.ServerData) end)
local ast = {log = {}, known = {}, shown = 0, live = {}, trip = nil}
getgenv().__SAPDBG.ast = ast

local function packInfo(m)
	local name = m.Name
	local cfg = PacksConfig_.Get(name)
	if not cfg then return nil end
	local okL, luck = pcall(PacksConfig_.GetDisplayLuck, cfg)
	local c = CharacterConfig.Get(name)
	local rar = (c and c.Rarity) or m:GetAttribute("Rarity") or "?"
	local stage = "-"
	local a = m.Parent
	while a and a ~= workspace do
		if a.Name:match("^Stage%d+$") then stage = a.Name break end
		a = a.Parent
	end
	return {name = name, luck = okL and tonumber(luck) or 0, rarity = tostring(rar), stage = stage}
end
local function alertMatch(info)
	if e.alertLuck > 0 and info.luck >= e.alertLuck then return true end
	if table.find(e.alertRars, info.rarity) then return true end
	if table.find(e.alertNames, info.name) then return true end
	return false
end
local function aLog(line)
	table.insert(ast.log, 1, os.date("%H:%M:%S ") .. line)
	while #ast.log > 12 do table.remove(ast.log) end
end
local function myRoot()
	local ch = plr.Character
	return ch and ch:FindFirstChild("HumanoidRootPart"), ch and ch:FindFirstChildOfClass("Humanoid")
end
local function packPos(m)
	local ok, p = pcall(function() return m:GetPivot().Position end)
	return ok and p or nil
end

-- ------------------------------------------------- walk there, steal, walk home
-- The game only applies the Speed stat while Humanoid.MoveDirection is non-zero (SpeedController.setWalking), and
-- Humanoid:MoveTo leaves MoveDirection at 0 -> 16 studs/s. So the trip steers with
-- Humanoid:Move(dir) every frame, exactly like holding W. Base -> stages is one corridor along +X through the gap at
-- x 1217, z -443..-292; plots sit at x 1100 on the same z band.
local GATE = Vector3.new(1235, 0, -364)
local BASE_LANE = Vector3.new(1160, 0, -364)
local function myPlot()
	-- ServerData "Plots" maps plot name -> owner UserId; the PlotOwnerUserId attribute sits on a child, not the folder
	local plots = workspace:WaitForChild("Plots")
	local map = ServerData and ServerData.Get("Plots")
	if type(map) == "table" then
		for name, uid in pairs(map) do
			if tonumber(uid) == plr.UserId then
				local p = plots:FindFirstChild(tostring(name))
				if p and p:FindFirstChild("Primary") then return p end
			end
		end
	end
	for _, p in ipairs(plots:GetChildren()) do
		for _, c in ipairs({p, p:FindFirstChild("Primary"), p:FindFirstChild("PlotModel")}) do
			if c and tonumber(c:GetAttribute("PlotOwnerUserId")) == plr.UserId and p:FindFirstChild("Primary") then return p end
		end
	end
end
local function carrying()
	local s = ServerData and ServerData.Get("Stealing")
	return type(s) == "table" and s[tostring(plr.UserId)] ~= nil
end
-- steering: the game's ControlModule calls its moveFunction every frame with the keyboard vector (zero when idle).
-- A second Humanoid:Move from us flips MoveDirection 0 <-> dir each frame, which restarts SpeedController's
-- acceleration delay so the Speed stat never kicks in (stuck at 16). So while a trip runs we hand our direction to
-- that same moveFunction call -- one Move per frame, exactly like holding W (verified: WalkSpeed jumps to the stat).
local steerDir = nil
local ControlModule
pcall(function() ControlModule = require(game:GetService("StarterPlayer").PlayerModule.ControlModule) end)
-- the true original survives reloads in getgenv, so a reload never wraps an older copy's hook
local origMove = ControlModule and (getgenv().__SAPOrigMove or ControlModule.moveFunction)
local steerHook
if origMove then
	getgenv().__SAPOrigMove = origMove
	steerHook = function(p, v, rel)
		if steerDir then return origMove(p, steerDir, false) end
		return origMove(p, v, rel)
	end
	ControlModule.moveFunction = steerHook
end
local steerConn = (not origMove) and RunService.RenderStepped:Connect(function()   -- fallback: 16 studs/s
	if not steerDir then return end
	local _, hum = myRoot()
	if hum then hum:Move(steerDir, false) end
end)
task.spawn(function()
	while alive() do task.wait(1) end
	steerDir = nil
	if steerHook and ControlModule.moveFunction == steerHook then ControlModule.moveFunction = origMove end
	if steerConn then pcall(function() steerConn:Disconnect() end) end
end)
-- stage guards: every stage has an Enemy patrolling an EnemyWalkArea strip that spans the whole corridor (z -433..-295);
-- it runs at you and a hit ragdolls you for 2 s with 110 studs/s knockback (PacksConfig.EnemyAttack). A player dodges
-- by crossing each strip on the side of the corridor away from the guard, so the trip does the same.
local LANE_NEAR, LANE_FAR = -308, -420   -- corridor edges with a little margin (centre -364)
local function guardStrips()
	local list = {}
	for _, st in ipairs(workspace.Game.Packs:GetChildren()) do
		local area = st:FindFirstChild("EnemyWalkArea")
		if area and area:IsA("BasePart") and area.Position.Y > -500 then
			local guards = {}
			for _, c in ipairs(st:GetChildren()) do if c.Name == "Enemy" and c:IsA("Model") then guards[#guards + 1] = c end end
			list[#list + 1] = {x = area.Position.X, half = area.Size.X / 2, guards = guards}
		end
	end
	return list
end
local function dodgePoint(root, tp, strips)
	local x, dirX = root.Position.X, (tp.X >= root.Position.X) and 1 or -1
	local best, bestAhead
	for _, s in ipairs(strips) do
		local nearEdge, farEdge = s.x - dirX * s.half, s.x + dirX * s.half
		local ahead = (nearEdge - x) * dirX
		local farAhead = (farEdge - x) * dirX
		local targetPast = (tp.X - farEdge) * dirX > 0
		-- strip still in front (or we are inside it) and the target lies beyond it
		if farAhead > 0 and ahead < 140 and targetPast and (not bestAhead or ahead < bestAhead) then best, bestAhead = s, ahead end
	end
	if not best then return nil end
	local gz = -364
	for _, g in ipairs(best.guards) do
		local ok, gp = pcall(function() return g:GetPivot().Position end)
		if ok then gz = gp.Z break end
	end
	local lane = gz > -364 and LANE_FAR or LANE_NEAR
	return Vector3.new(best.x + dirX * (best.half + 18), 0, lane)
end
local function ragdolled(hum)
	local ch = hum.Parent
	return hum.WalkSpeed <= 0 or hum.PlatformStand or (ch and ch:GetAttribute("Ragdolled"))
end
local function walkTo(target, stopDist, trip, waypoint)
	local root, hum = myRoot()
	if not root or not hum then return false, "ไม่มีตัวละคร" end
	trip.fullSpeed = math.max(trip.fullSpeed or 0, hum.WalkSpeed)
	if hum.WalkSpeed > 0 and hum.WalkSpeed < trip.fullSpeed then hum.WalkSpeed = trip.fullSpeed end   -- undo our own braking
	local lastPos, lastMove, jumps, moved = root.Position, os.clock(), 0, false
	local t0 = os.clock()
	local strips = guardStrips()
	local function stop(ok, why)
		steerDir = nil
		return ok, why
	end
	while true do
		if trip.cancel then return stop(false, "ยกเลิก") end
		root, hum = myRoot()
		if not root or not hum or hum.Health <= 0 then return stop(false, "ตัวละครตาย") end
		local tp
		if type(target) == "function" then tp = target() else tp = target end
		if not tp then return stop(false, "การ์ดหายไปแล้ว") end
		local flat = Vector3.new(tp.X - root.Position.X, 0, tp.Z - root.Position.Z)
		local dist = flat.Magnitude
		if dist <= stopDist then break end
		if ragdolled(hum) then   -- knocked down: nothing to steer until the game gives the legs back
			trip.hit = (trip.hit or 0) + (trip.down and 0 or 1)
			trip.down = true
			lastMove = os.clock()
			steerDir = Vector3.zero
		else
			trip.down = false
			local aim = dodgePoint(root, tp, strips)
			if aim then
				local d = Vector3.new(aim.X - root.Position.X, 0, aim.Z - root.Position.Z)
				steerDir = d.Magnitude > 1 and d.Unit or flat.Unit
			elseif waypoint then
				steerDir = flat.Unit
				if hum.WalkSpeed > 0 then trip.fullSpeed = math.max(trip.fullSpeed, hum.WalkSpeed) end
			else
				if hum.WalkSpeed > 0 then trip.fullSpeed = math.max(trip.fullSpeed, hum.WalkSpeed) end
				-- at 372 studs/s the humanoid cannot turn tight and orbits the point; near it, walk slower (only ever
				-- lower than the game's speed -- SpeedController sets it back on the next start)
				steerDir = flat.Unit
				local want = math.clamp(dist * 2.5, 24, 372)
				if hum.WalkSpeed > want then hum.WalkSpeed = want end
			end
			if (root.Position - lastPos).Magnitude > 2 then
				lastPos, lastMove, moved = root.Position, os.clock(), true
			elseif not moved and os.clock() - t0 > 2 then
				return stop(false, "ตัวละครขยับไม่ได้ (ปิดหน้าต่างในเกมก่อน)")
			elseif os.clock() - lastMove > 0.8 then   -- blocked by a ledge: hop like a player would
				hum.Jump = true
				jumps += 1
				lastMove = os.clock()
				if jumps > 12 then return stop(false, "ติดสิ่งกีดขวาง") end
			end
		end
		if os.clock() - t0 > 150 then return stop(false, "ใช้เวลานานเกิน") end
		task.wait()
	end
	return stop(true)
end
local function holdPrompt(prompt, trip)
	restoreCaps()
	local ok = pcall(function() prompt:InputHoldBegin() end)
	if not ok then return false end
	local t0 = os.clock()
	while os.clock() - t0 < prompt.HoldDuration + 0.25 do
		if trip.cancel then pcall(function() prompt:InputHoldEnd() end) return false end
		task.wait(0.05)
	end
	pcall(function() prompt:InputHoldEnd() end)
	return true
end
local function collect(m, info)
	if ast.trip then return end
	local trip = {name = info.name, step = "กำลังวิ่งไป", cancel = false}
	ast.trip = trip
	local function finish(msg)
		local _, h = myRoot()
		if h then pcall(function() h:Move(Vector3.zero, false) end) end
		aLog(("%s: %s"):format(info.name, msg))
		ast.trip = nil
	end
	task.spawn(function()
		local root = myRoot()
		if not root then return finish("ไม่มีตัวละคร") end
		if root.Position.X < GATE.X - 5 then
			walkTo(BASE_LANE, 12, trip, true)
			local ok, why = walkTo(GATE, 12, trip, true)
			if not ok then return finish(why) end
		end
		local ok, why = walkTo(function() return m.Parent and packPos(m) end, 5, trip)
		if not ok then return finish(why) end
		local prompt = m:FindFirstChild("StealPrompt", true)
		if not prompt or not prompt.Enabled then return finish("เก็บไม่ได้ (มีคนเอาไปแล้ว)") end
		trip.step = "กำลังเก็บ"
		local r2 = myRoot()
		local pp = packPos(m)
		if r2 and pp and math.abs(pp.Y - r2.Position.Y) > 12 then return finish("การ์ดอยู่สูง/ต่ำเกินไป ไปไม่ถึง") end
		local got = false
		for _ = 1, 3 do
			if not holdPrompt(prompt, trip) then break end
			local t1 = os.clock()
			repeat task.wait(0.1) until carrying() or not m.Parent or os.clock() - t1 > 1.5
			if carrying() then got = true break end
			if trip.cancel or not m.Parent then break end
			walkTo(function() return m.Parent and packPos(m) end, 3, trip)
		end
		if not got then return finish(trip.cancel and "ยกเลิก" or "เก็บไม่สำเร็จ") end
		trip.step = "ถือการ์ด กำลังกลับฐาน"
		local plot = myPlot()
		if not plot then return finish("หาฐานตัวเองไม่เจอ") end
		ok, why = walkTo(GATE, 12, trip, true)
		if ok then ok, why = walkTo(BASE_LANE, 12, trip, true) end
		if ok then ok, why = walkTo(Vector3.new(plot.Primary.Position.X + 15, 0, plot.Primary.Position.Z), 4, trip) end
		if not ok then return finish("กลับฐานไม่ถึง: " .. tostring(why)) end
		local t2 = os.clock()
		repeat task.wait(0.2) until not carrying() or os.clock() - t2 > 4
		if carrying() then
			walkTo(Vector3.new(plot.Primary.Position.X, 0, plot.Primary.Position.Z), 3, trip)
			t2 = os.clock()
			repeat task.wait(0.2) until not carrying() or os.clock() - t2 > 4
		end
		finish(carrying() and "ถึงฐานแล้ว แต่ยังถือการ์ดอยู่ (ฐานเต็ม?)" or ("เก็บเข้าฐานแล้ว · x" .. comma(info.luck)))
	end)
end
ast.collect = collect
ast.walkTo = walkTo
ast.steer = function() return steerDir end
ast.cancel = function() if ast.trip then ast.trip.cancel = true end end

-- ------------------------------------------------- map highlights
local alertGui = Instance.new("ScreenGui")
alertGui.Name = "SAPAlerts"
alertGui.ResetOnSpawn = false
alertGui.DisplayOrder = 2147483000   -- above the menu window
alertGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
restoreCaps()   -- requiring game modules above can leave this thread without the rights CoreGui needs
if not pcall(function() alertGui.Parent = gethui and gethui() or game:GetService("CoreGui") end) or not alertGui.Parent then
	alertGui.Parent = plr:WaitForChild("PlayerGui")
end
local espFolder = Instance.new("Folder")
espFolder.Name = "SAPAlertEsp"
espFolder.Parent = alertGui

local RANK_COL = {
	{18, Color3.fromRGB(255, 90, 210)}, {13, Color3.fromRGB(255, 95, 95)}, {10, Color3.fromRGB(255, 195, 70)},
	{7, Color3.fromRGB(190, 130, 255)}, {1, Color3.fromRGB(130, 205, 255)},
}
local function rarColor(rar)
	local r = tonumber(PacksConfig_.RarityRank and PacksConfig_.RarityRank[rar]) or 1
	for _, x in ipairs(RANK_COL) do if r >= x[1] then return x[2] end end
	return Color3.new(1, 1, 1)
end
local function clearEsp(m)
	local parts = ast.live[m]
	if parts then for _, p in ipairs(parts) do pcall(function() p:Destroy() end) end end
	ast.live[m] = nil
end
local function addEsp(m, info)
	if not e.alertEsp or ast.live[m] then return end
	restoreCaps()
	local col = rarColor(info.rarity)
	local h = Instance.new("Highlight")
	h.Adornee = m
	h.FillColor = col
	h.OutlineColor = col
	h.FillTransparency = 0.6
	h.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
	h.Parent = espFolder
	local bb = Instance.new("BillboardGui")
	bb.Adornee = m.PrimaryPart or m:FindFirstChildWhichIsA("BasePart", true)
	bb.AlwaysOnTop = true
	bb.Size = UDim2.new(0, 200, 0, 36)
	bb.StudsOffsetWorldSpace = Vector3.new(0, 6, 0)
	bb.Parent = espFolder
	local tx = Instance.new("TextLabel")
	tx.BackgroundTransparency = 1
	tx.Size = UDim2.fromScale(1, 1)
	tx.Font = Enum.Font.GothamBlack
	tx.TextScaled = true
	tx.TextColor3 = col
	tx.TextStrokeTransparency = 0.3
	tx.Text = ("%s\nx%s"):format(info.name, comma(info.luck))
	tx.Parent = bb
	ast.live[m] = {h, bb}
end

-- current matches, refreshed by the panel; a pack seen for the first time while alerts are on rings once
local function scanMatches()
	local list = {}
	if not e.alertOn then return list end
	local root = myRoot()
	for _, m in ipairs(CS:GetTagged(PacksConfig_.SpawnedPackTag)) do
		if m:IsA("Model") and m.Parent and not m:FindFirstChildOfClass("Humanoid") then
			local info = packInfo(m)
			if info and alertMatch(info) then
				local prompt = m:FindFirstChild("StealPrompt", true)
				local p = packPos(m)
				-- Stage16/Stage17 are the day/night faces of Hell's Paradise; the inactive face is parked at y -2932
				if (not prompt or prompt.Enabled) and p and p.Y > -500 then
					info.model = m
					info.dist = (root and p) and (p - root.Position).Magnitude or 0
					list[#list + 1] = info
				end
			end
		end
	end
	table.sort(list, function(a, b) return a.luck > b.luck end)
	return list
end
ast.scanMatches = scanMatches
ast.rescan = function()
	for m in pairs(ast.live) do clearEsp(m) end
	ast.known = {}
	ast.primed = false
end

-- ================================================================== auto bat (hit players who come close)
-- Uses the game's own swing: equip the Bat tool, face the target, Tool:Activate(). ToolController's Activated handler
-- then plays the swing, picks targets with its own reach check (BatConfig.ClientReachStuds 11, height 7, facing 0.2)
-- and fires Bat.Swing. So nothing is hit that a player standing there could not hit; the server keeps its 0.6 s cooldown.
local BatConfig
pcall(function() BatConfig = require(Shared.Configs.BatConfig) end)
local bst = {status = "ปิดอยู่", swings = 0, log = {}, last = 0, restoreTool = nil, lastSeen = 0}
getgenv().__SAPDBG.bst = bst
local function bLog(line)
	table.insert(bst.log, 1, os.date("%H:%M:%S ") .. line)
	while #bst.log > 10 do table.remove(bst.log) end
end
local function inMyBase(pos)
	local plot = myPlot()
	if not plot then return false end
	local p, s = plot.Primary.Position, plot.Primary.Size
	return math.abs(pos.X - p.X) <= s.X / 2 + 8 and math.abs(pos.Z - p.Z) <= s.Z / 2 + 8
end
local friendOf = {}   -- IsFriendsWith is a web call: ask once per player
local function isFriend(other)
	local v = friendOf[other.UserId]
	if v == nil then
		friendOf[other.UserId] = false
		task.spawn(function()
			local ok, r = pcall(function() return plr:IsFriendsWith(other.UserId) end)
			friendOf[other.UserId] = ok and r or false
		end)
		return false
	end
	return v
end
local function batTarget(root)
	local reach = (BatConfig and BatConfig.ClientReachStuds or 11) - 0.5
	local height = BatConfig and BatConfig.ClientReachHeight or 7
	local best, bestD
	for _, other in ipairs(Players:GetPlayers()) do
		if other ~= plr and not (e.batSkipFriends and isFriend(other)) then
			local ch = other.Character
			local hrp = ch and ch:FindFirstChild("HumanoidRootPart")
			local hum = ch and ch:FindFirstChildOfClass("Humanoid")
			if hrp and hum and hum.Health > 0 and not ch:GetAttribute("Ragdolled") then
				local d = hrp.Position - root.Position
				local flat = Vector3.new(d.X, 0, d.Z).Magnitude
				if flat <= reach and math.abs(d.Y) <= height and (e.batWhere ~= "base" or inMyBase(hrp.Position)) then
					if not bestD or flat < bestD then best, bestD = other, flat end
				end
			end
		end
	end
	return best, bestD
end
bst.target = function() local r = myRoot() if r then return batTarget(r) end end   -- dry run, no swing
task.spawn(function()
	while alive() do
		local root, hum = myRoot()
		local ch = plr.Character
		if not e.batOn then
			bst.status = "ปิดอยู่"
		elseif not root or not hum or hum.Health <= 0 then
			bst.status = "รอตัวละคร"
		elseif ast.trip then
			bst.status = "พักไว้ระหว่างวิ่งเก็บการ์ด"
		else
			local target, dist = batTarget(root)
			local bat = ch:FindFirstChild("Bat") or plr.Backpack:FindFirstChild("Bat")
			if not bat then
				bst.status = "ไม่มีไม้ตี (Bat)"
			elseif target then
				bst.lastSeen = os.clock()
				bst.status = ("ตี %s (%.0f studs)"):format(target.DisplayName, dist)
				if os.clock() - bst.last >= (BatConfig and BatConfig.SwingCooldownSeconds or 0.8) + 0.05 then
					if bat.Parent ~= ch then
						local held = ch:FindFirstChildOfClass("Tool")
						if held and bst.restoreTool == nil then bst.restoreTool = held end
						if bst.restoreTool == nil then bst.restoreTool = false end
						pcall(function() hum:EquipTool(bat) end)
						task.wait(0.1)
					end
					local thrp = target.Character and target.Character:FindFirstChild("HumanoidRootPart")
					if thrp and bat.Parent == ch then
						root.CFrame = CFrame.lookAt(root.Position, Vector3.new(thrp.Position.X, root.Position.Y, thrp.Position.Z))
						restoreCaps()
						pcall(function() bat:Activate() end)
						bst.last = os.clock()
						bst.swings += 1
						if bst.lastName ~= target.Name then bLog("ตี " .. target.DisplayName) end
						bst.lastName = target.Name
					end
				end
			else
				bst.status = "เฝ้าอยู่ ไม่มีใครเข้าใกล้"
				bst.lastName = nil
				-- nobody near for 2 s: give back whatever the player was holding
				if bst.restoreTool ~= nil and os.clock() - bst.lastSeen > 2 then
					local prev = bst.restoreTool
					bst.restoreTool = nil
					pcall(function()
						if prev and prev.Parent == plr.Backpack then hum:EquipTool(prev)
						elseif prev == false and bat.Parent == ch then hum:UnequipTools() end
					end)
				end
			end
		end
		task.wait(0.1)
	end
end)

-- ---------------------------------------------------------------------- UI
restoreCaps()
local okL, Lib = pcall(function()
	return loadstring(game:HttpGet("https://github.com/biggaboy212/Maclib/releases/latest/download/maclib.txt"))()
end)
if not okL or not Lib then warn("[SAP] MacLib failed: " .. tostring(Lib)) return end
if not alive() then return end
local Win = Lib:Window({Title = "Steal an Anime Pack", Subtitle = "Grade · Summon · ดัน", DragStyle = 1, ShowUserInfo = true, AcrylicBlur = false})
getgenv().__SAPW = Win
local TG = Win:TabGroup()
local Tabs = {
	Grade = TG:Tab({Name = "Auto Grade", Image = "rbxassetid://10723346959"}),
	Summon = TG:Tab({Name = "Auto Summon", Image = "rbxassetid://10709769841"}),
	Dungeon = TG:Tab({Name = "ดัน / Rebirth / Luck", Image = "rbxassetid://10723407389"}),
	Raid = TG:Tab({Name = "Raid", Image = "rbxassetid://10734975486"}),
	Potion = TG:Tab({Name = "Potion", Image = "rbxassetid://10709769841"}),
	ShopUnit = TG:Tab({Name = "Shop Unit", Image = "rbxassetid://10734952273"}),
	Alerts = TG:Tab({Name = "แจ้งการ์ด", Image = "rbxassetid://10723356507"}),
	Bat = TG:Tab({Name = "Auto ตี", Image = "rbxassetid://10734975486"}),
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

-- grade options: "Z+ · x18" style labels, mapped back to the grade id
local gradeOpts, gradeIdOf = {}, {}
for _, g in ipairs(ORDER) do
	local d = GradeConfig.Grades[g]
	local lbl = ("%s · x%s Income"):format(gradeLabel(g), tostring(d and d.Income or "?"))
	gradeOpts[#gradeOpts + 1] = lbl
	gradeIdOf[lbl] = g
end
local function gradeLabelsFor(list)
	local out = {}
	for _, lbl in ipairs(gradeOpts) do if table.find(list, gradeIdOf[lbl]) then out[#out + 1] = lbl end end
	return out
end

-- character options: every placed one + the 60 best earners in the backpack; label = name · where · short id
local charOpts, charOf, labelOf = {}, {}, {}
local function buildCharOptions()
	charOpts, charOf, labelOf = {}, {}, {}
	local p = packs()
	local rows = {}
	for _, where in ipairs({"Placed", "Backpack"}) do
		for _, r in pairs(p[where] or {}) do
			if isChar(r) then rows[#rows + 1] = {r = r, where = where, inc = incomeOf(r)} end
		end
	end
	table.sort(rows, function(a, b)
		if a.where ~= b.where then return a.where == "Placed" end
		return a.inc > b.inc
	end)
	local backpackShown = 0
	local wanted = {}
	for _, id in ipairs(e.chars) do wanted[id] = true end
	for _, row in ipairs(rows) do
		local show = row.where == "Placed" or wanted[row.r.Id] or backpackShown < 60
		if show then
			if row.where == "Backpack" then backpackShown += 1 end
			local lbl = ("%s · %s · %s"):format(nameOf(row.r), row.where == "Placed" and "ในฐาน" or "กระเป๋า", tostring(row.r.Id):sub(1, 6))
			charOpts[#charOpts + 1] = lbl
			charOf[lbl] = row.r.Id
			labelOf[row.r.Id] = lbl
		end
	end
end
buildCharOptions()
local function charLabelsFor(ids)
	local out = {}
	for _, id in ipairs(ids) do if labelOf[id] then out[#out + 1] = labelOf[id] end end
	return out
end

local L = Tabs.Grade:Section({Side = "Left"})
L:Header({Text = "Auto Grade"})
toggleUI = L:Toggle({Name = "Auto Grade (เปิด = เริ่มสุ่มเกรด ใช้ Gems)", Default = false, Callback = function(v)
	e.on = v
	if v then
		st.status = "เริ่มแล้ว"
		pushLog("เริ่ม Auto Grade")
	else
		st.status = "ปิดอยู่"
		st.cur = nil
	end
end}, "SAPOn")
getgenv().__SAPDBG.toggle = toggleUI

local charDD
charDD = L:Dropdown({Name = "1. ตัวละครที่จะสุ่ม (เลือกได้หลายตัว)", Multi = true, Required = false, Search = true,
	Options = charOpts, Default = charLabelsFor(e.chars), Callback = function(v)
		local ids = {}
		for _, lbl in ipairs(picked(v)) do if charOf[lbl] then ids[#ids + 1] = charOf[lbl] end end
		e.chars = ids
		sv()
	end}, "SAPChars")
L:Button({Name = "รีเฟรชรายชื่อตัวละคร", Callback = function()
	buildCharOptions()
	restoreCaps()
	pcall(function()
		charDD:ClearOptions()
		charDD:InsertOptions(charOpts)
		charDD:UpdateSelection(charLabelsFor(e.chars))
	end)
end})
L:Toggle({Name = "└ รวมทุกตัวที่วางในฐานด้วย", Default = e.allPlaced, Callback = function(v) e.allPlaced = v; sv() end}, "SAPAllPlaced")

L:Dropdown({Name = "2. เกรดที่ต้องการ (เลือกได้หลายอัน)", Multi = true, Required = false, Options = gradeOpts,
	Default = gradeLabelsFor(e.targets), Callback = function(v)
		local list = {}
		for _, lbl in ipairs(picked(v)) do if gradeIdOf[lbl] then list[#list + 1] = gradeIdOf[lbl] end end
		e.targets = list
		sv()
	end}, "SAPTargets")
L:Toggle({Name = "└ ได้เกรดสูงกว่าที่เลือกก็หยุด", Default = e.orBetter, Callback = function(v) e.orBetter = v; sv() end}, "SAPOrBetter")
L:Toggle({Name = "ล็อกตัวที่ได้เป้าแล้ว (กันปุ่ม/Auto ในเกมสุ่มทับ)", Default = e.lockDone, Callback = function(v) e.lockDone = v; sv() end}, "SAPLockDone")
L:Button({Name = "ปลดล็อกทุกตัว", Callback = function() e.locked = {}; sv(); pushLog("ปลดล็อกทุกตัวแล้ว") end})

local function presetDropdown(name, values, fmt, current, flag, set)
	local opts, def = {}, nil
	for i, v in ipairs(values) do
		opts[i] = fmt(v)
		if v == current then def = i end
	end
	L:Dropdown({Name = name, Multi = false, Required = true, Options = opts, Default = def or 1, Callback = function(v)
		local i = table.find(opts, type(v) == "string" and v or picked(v)[1])
		if i then set(values[i]); sv() end
	end}, flag)
end
presetDropdown("3. กันเพชรไว้อย่างน้อย", {0, 10000, 50000, 100000, 500000, 1000000, 5000000, 10000000},
	function(v) return v == 0 and "ไม่กัน" or comma(v) .. " เพชร" end, e.keepGems, "SAPKeep", function(v) e.keepGems = v end)
presetDropdown("4. ใช้เพชรต่อตัวไม่เกิน", {0, 10000, 50000, 100000, 200000, 300000, 650000, 1000000},
	function(v) return v == 0 and "ไม่จำกัด" or comma(v) .. " เพชร" end, e.maxPerChar, "SAPMaxPer", function(v) e.maxPerChar = v end)
L:Label({Text = "สุ่มทีละตัวตามลำดับ ตัวไหนได้เกรดที่เลือกแล้วข้ามไปตัวถัดไป\nสุ่มใหม่ = เกรดเดิมถูกแทนที่ (เกมเป็นแบบนี้) เลยหยุดทันทีที่ได้\nสุ่มตรงกับเซิร์ฟเวอร์ ไม่ต้องเปิดหน้า Grades ไม่เล่นแอนิเมชัน\nความเร็วสูงสุดที่เกมยอม (ทุก 0.15 วิ) ยิงทีละครั้ง ไม่ให้ทับเกรดที่เพิ่งได้\nตัวที่อยู่ในรายการ/ล็อกไว้ ปุ่มสุ่มและ Auto ในหน้า Grades ของเกมจะกดไม่ได้ (Auto เกมถูกสั่งหยุด)\nระหว่างสคริปต์สุ่ม หน้าเกมสุ่มตัวไหนไม่ได้เลย\nหน้าเกมโชว์เกรดช้ากว่าจริง ดูเกรดจริงในหน้าต่างนี้\nเพดานต่อตัวนับเฉพาะรอบที่สคริปต์รันอยู่"})

local R = Tabs.Grade:Section({Side = "Right"})
R:Header({Text = "สถานะ"})
local stLbl = R:Label({Text = "-"})
R:Header({Text = "คำนวณเพชร"})
local calcLbl = R:Label({Text = "-"})
R:Header({Text = "การันตี (Pity) ต่อตัว"})
local ladderLbl = R:Label({Text = "-"})
R:Header({Text = "ล่าสุด"})
local logLbl = R:Label({Text = "-"})
R:Button({Name = "ล้างสถิติ", Callback = function()
	st.rolls, st.spent, st.done, st.pityHits, st.log, st.perChar, st.err = 0, 0, 0, 0, {}, {}, "-"
end})


-- ---------------------------------------------------------------- Auto Summon tab
local function sectionPreset(sec, name, values, fmt, current, flag, set)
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
-- unit options for the picked banner, rarest first: "Naruto And Sasuke · Above All · 0.00015%"
local unitOpts, unitOf = {}, {}
local function buildUnitOptions()
	unitOpts, unitOf = {}, {}
	local rows = {}
	for name, odds in pairs(bannerT().Units or {}) do rows[#rows + 1] = {name = name, odds = tonumber(odds) or 0} end
	table.sort(rows, function(a, b) return a.odds < b.odds end)
	for _, r in ipairs(rows) do
		local okR, rar = pcall(SummonConfig.RarityOf, r.name)
		local lbl = ("%s · %s · %s%%"):format(CharacterConfig.GetDisplayName(r.name) or r.name, okR and tostring(rar) or "?", tostring(r.odds))
		unitOpts[#unitOpts + 1] = lbl
		unitOf[lbl] = r.name
	end
end
buildUnitOptions()
local function unitLabelsFor(names)
	local out = {}
	for _, lbl in ipairs(unitOpts) do if table.find(names, unitOf[lbl]) then out[#out + 1] = lbl end end
	return out
end
local featOpts = {}
for _, b in ipairs(SummonConfig.Banners) do
	for _, f in ipairs(b.Featured or {}) do if b.Rotation and not table.find(featOpts, f) then featOpts[#featOpts + 1] = f end end
end

local SL = Tabs.Summon:Section({Side = "Left"})
SL:Header({Text = "Auto Summon"})
sst.toggle = SL:Toggle({Name = "Auto Summon (เปิด = เริ่มสุ่ม ใช้ Shard/Essence)", Default = false, Callback = function(v)
	e.sumOn = v
	if v then
		sst.reason = nil
		sst.status = "เริ่มแล้ว"
		sumLog(("เริ่ม Auto Summon · %s · %s"):format(e.sumBatch == 0 and "อัตโนมัติ" or ("x" .. e.sumBatch),
			(#e.sumUnits > 0 or e.sumRarity ~= "") and "หยุดเมื่อได้เป้า" or "ไม่มีเป้า: สุ่มจนเงินหมด/ครบจำนวน"))
	else
		sst.status = sst.reason and ("หยุดแล้ว: " .. sst.reason) or "ปิดอยู่"
		sst.reason = nil
	end
end}, "SAPSumOn")
local bannerIds, bannerLbl = {}, {}
for _, b in ipairs(SummonConfig.Banners) do
	bannerIds[#bannerIds + 1] = b.Id
	bannerLbl[b.Id] = ("%s (%s)"):format(b.Title or b.Id, curName(b.Currency or SummonConfig.Currency))
end
local unitDD
sectionPreset(SL, "1. ตู้ (Banner)", bannerIds, function(id) return bannerLbl[id] end, e.sumBanner, "SAPSumBanner", function(v)
	e.sumBanner = v
	buildUnitOptions()
	restoreCaps()
	pcall(function()
		unitDD:ClearOptions()
		unitDD:InsertOptions(unitOpts)
		unitDD:UpdateSelection(unitLabelsFor(e.sumUnits))
	end)
end)
local tierIds = {}
for _, t in ipairs(SummonConfig.Tiers) do tierIds[#tierIds + 1] = t.Id end
sectionPreset(SL, "2. ระดับ (Starfall เท่านั้น)", tierIds, function(id)
	local t = SummonConfig.GetTier(id) or {}
	return ("%s · %s Shard/ครั้ง · Pity x%s"):format(t.Text or id, tostring(t.Cost), tostring(t.Pity))
end, e.sumTier, "SAPSumTier", function(v) e.sumTier = v end)
sectionPreset(SL, "3. สุ่มครั้งละ", {0, 1, 10, 50}, function(n) return n == 0 and "อัตโนมัติ (มากสุดที่พอจ่าย)" or ("x" .. n) end,
	e.sumBatch, "SAPSumBatch", function(v) e.sumBatch = v end)
unitDD = SL:Dropdown({Name = "4. หยุดเมื่อได้ตัวนี้ (เลือกได้หลายตัว)", Multi = true, Required = false, Search = true,
	Options = unitOpts, Default = unitLabelsFor(e.sumUnits), Callback = function(v)
		local names = {}
		for _, lbl in ipairs(picked(v)) do if unitOf[lbl] then names[#names + 1] = unitOf[lbl] end end
		-- keep picks from the other banner: the list only shows this one
		for _, n in ipairs(e.sumUnits) do
			local shown = false
			for _, lbl in ipairs(unitOpts) do if unitOf[lbl] == n then shown = true end end
			if not shown and not table.find(names, n) then names[#names + 1] = n end
		end
		e.sumUnits = names
		sv()
	end}, "SAPSumUnits")
local rarList = {""}
for _, r in ipairs(SummonConfig.Rarities) do rarList[#rarList + 1] = r end
sectionPreset(SL, "5. หรือหยุดเมื่อได้แรร์ตั้งแต่", rarList, function(r) return r == "" and "ไม่ใช้" or (r .. " ขึ้นไป") end,
	e.sumRarity, "SAPSumRarity", function(v) e.sumRarity = v end)
sectionPreset(SL, "6. กันเงินสุ่มไว้อย่างน้อย", {0, 50, 100, 250, 500, 1000, 2500, 5000},
	function(v) return v == 0 and "ไม่กัน" or comma(v) end, e.sumKeep, "SAPSumKeep", function(v) e.sumKeep = v end)
sectionPreset(SL, "7. สุ่มไม่เกิน (ต่อรอบที่เปิด)", {0, 10, 50, 100, 200, 500, 1000, 5000},
	function(v) return v == 0 and "ไม่จำกัด" or (comma(v) .. " ครั้ง") end, e.sumMax, "SAPSumMax", function(v) e.sumMax = v end)
SL:Toggle({Name = "ใช้ Paid (Universal Shard / Golden Seal · x10 เท่านั้น)", Default = e.sumPaid,
	Callback = function(v) e.sumPaid = v; sv() end}, "SAPSumPaid")
SL:Toggle({Name = "Eclipse: สุ่มเฉพาะตอน Featured เป็นตัวที่เลือก", Default = e.sumFeatWait,
	Callback = function(v) e.sumFeatWait = v; sv() end}, "SAPSumFeatWait")
SL:Dropdown({Name = "└ Featured ที่รอ", Multi = true, Required = false, Search = true, Options = featOpts,
	Default = (function() local o = {} for _, f in ipairs(e.sumFeat) do if table.find(featOpts, f) then o[#o + 1] = f end end return o end)(),
	Callback = function(v) e.sumFeat = picked(v); sv() end}, "SAPSumFeat")
SL:Label({Text = "สุ่มตรงกับเซิร์ฟเวอร์ ไม่เปิดหน้า Summon ไม่เล่นแอนิเมชัน (เกมจำกัด 1 ครั้ง/0.6 วิ)\nเลือกตัว/แรร์ไว้ = ได้เมื่อไหร่หยุดเอง · ไม่เลือก = สุ่มจนเงินถึงที่กันไว้หรือครบจำนวน\nเงินไม่พอ/ครบจำนวน = หยุดเอง · Auto Sell ของเกมยังทำงานตามที่ตั้งในเกม"})

local SR = Tabs.Summon:Section({Side = "Right"})
SR:Header({Text = "สถานะ"})
local sumStLbl = SR:Label({Text = "-"})
SR:Header({Text = "ล่าสุด"})
local sumLogLbl = SR:Label({Text = "-"})
SR:Button({Name = "ล้างสถิติ", Callback = function() sst.rolls, sst.spent, sst.got, sst.log, sst.err = 0, {}, {}, {}, "-" end})

local function sumText()
	local b = bannerT()
	local cur = SummonConfig.GetCost(b, tierOf(), 1, e.sumPaid or nil)
	local lines = {
		sst.status,
		("ตู้ %s · ระดับ %s · %s: %s"):format(b.Title or b.Id, b.NoTiers and "-" or tierOf(), curName(cur), comma(haveCur(cur))),
	}
	local pity = b.Pity or SummonConfig.Pity
	local pts = sst.state.Pities and tonumber(sst.state.Pities[b.Id])
	if pity and pts then
		lines[#lines + 1] = ("Pity %s / %s → การันตี %s"):format(comma(pts), comma(pity.Points), tostring(pity.Rarity))
	end
	local f = featuredNow()
	if f and b.Rotation then
		local left = featuredLeft() or 0
		lines[#lines + 1] = ("Featured ตอนนี้: %s · เปลี่ยนในอีก %d:%02d"):format(f, math.floor(left / 60), left % 60)
	end
	local spent = {}
	for c, n in pairs(sst.spent) do spent[#spent + 1] = comma(n) .. " " .. curName(c) end
	lines[#lines + 1] = ("สุ่มไป %s ครั้ง · ใช้ %s"):format(comma(sst.rolls), #spent > 0 and table.concat(spent, ", ") or "0")
	local got = {}
	for _, r in ipairs(SummonConfig.Rarities) do if sst.got[r] then got[#got + 1] = r .. " " .. sst.got[r] end end
	if #got > 0 then lines[#lines + 1] = "ได้: " .. table.concat(got, " · ") end
	lines[#lines + 1] = "Error: " .. sst.err
	return table.concat(lines, "\n")
end

getgenv().__SAPDBG.sumText = sumText
-- ------------------------------------------------------------ dungeon / rebirth tab
local DL = Tabs.Dungeon:Section({Side = "Left"})
DL:Header({Text = "ดัน: เปิดค้างไว้ (ปิดเองเมื่อไหร่ เปิดกลับให้)"})
DL:Toggle({Name = "AUTO (สู้เอง)", Default = e.keepAuto, Callback = function(v) e.keepAuto = v; sv() end}, "SAPKeepAuto")
DL:Toggle({Name = "AUTO REPLAY", Default = e.keepReplay, Callback = function(v) e.keepReplay = v; sv() end}, "SAPKeepReplay")
DL:Toggle({Name = "AFK", Default = e.keepAfk, Callback = function(v) e.keepAfk = v; sv() end}, "SAPKeepAfk")
DL:Toggle({Name = "AUTO ULT", Default = e.keepUlt, Callback = function(v) e.keepUlt = v; sv() end}, "SAPKeepUlt")
DL:Label({Text = "เช็กทุก 1 วิ เจออันไหน OFF กดเปิดให้แบบเดียวกับกดปุ่มเอง\nใช้ในดัน (ปุ่ม AUTO อยู่ในหน้าดันเท่านั้น)"})
DL:Label({Text = "Auto Skip / Auto Replay ทันที ย้ายไปแท็บ Raid (ใช้ได้ทั้งดันและ Raid)"})
DL:Header({Text = "จอนิ่ง"})
DL:Toggle({Name = "ปิดจอสั่น (Camera Shake ของเกม)", Default = e.noShake, Callback = function(v)
	e.noShake = v
	sv()
	if not v and SettingsUtils then   -- give the game its shake back
		pcall(function() Remotes.Get("Settings", "Update"):Invoke({Id = "CameraShake", Value = true}) end)
		pcall(function() SettingsUtils.SetCache("CameraShake", true) end)
	end
end}, "SAPNoShake")
DL:Label({Text = "ใช้ตัวเลือกในเกมเอง (Settings → Camera Shake) · คัตซีน Ult ปิดอยู่แล้วในเกม (No Cutscenes)"})
DL:Header({Text = "Auto Rebirth"})
DL:Toggle({Name = "Auto Rebirth (Speed ถึงเมื่อไหร่ Rebirth ทันที)", Default = e.autoRebirth,
	Callback = function(v) e.autoRebirth = v; sv() end}, "SAPAutoRebirth")
DL:Label({Text = "Rebirth ใช้ Speed ตามที่เกมกำหนด (ไม่ใช้ Gems/เงิน)\nเกมจะรีเซ็ตตามกติกา Rebirth ของเกม"})
DL:Header({Text = "Auto Upgrade Opening Luck"})
lst.toggle = DL:Toggle({Name = "Auto Upgrade Opening Luck (ใช้เงิน)", Default = false,
	Callback = function(v) e.luckOn = v; if v then lst.setFloor() end; sv() end}, "SAPLuckOn")
sectionPreset(DL, "กันเงินไว้ (ไม่เอามาอัป)", {0, 25, 50, 75, 90, 99},
	function(v) return v == 0 and "ไม่กัน (ใช้หมด)" or v .. "% ของเงินที่มี" end, e.luckKeepPct, "SAPLuckKeep",
	function(v) e.luckKeepPct = v; lst.setFloor() end)
sectionPreset(DL, "หยุดที่เลเวล", {0, 1500000, 2000000, 3000000, 5000000, 10000000},
	function(v) return v == 0 and "ไม่จำกัด" or comma(v) end, e.luckMaxLevel, "SAPLuckMax",
	function(v) e.luckMaxLevel = v end)
DL:Label({Text = "กดปุ่มบนบอร์ด Opening Luck ที่ฐานให้ (เหมือนกดเอง ไม่ต้องเดินไป)\nกันเงิน = เส้นเงินขั้นต่ำ จำค่าตอนกดเปิด (เงินตอนนั้น x %) ไม่ใช้ต่ำกว่าเส้นนี้\nเหนือเส้นพอซื้อ 1000 เลเวล → Max · ไม่พอ → ทีละเลเวล · ไม่กัน = Max ด้วยเงินทั้งหมด\nเปิดใหม่ทุกครั้งที่รันสคริปต์ (ไม่เปิดเองตอนโหลด)"})

local DR = Tabs.Dungeon:Section({Side = "Right"})
DR:Header({Text = "สถานะ"})
local dunLbl = DR:Label({Text = "-"})
DR:Header({Text = "ล่าสุด"})
local dunLogLbl = DR:Label({Text = "-"})

local function dunText()
	local _, autoTxt = hudAuto()
	local function onoff(attr) local v = plr:GetAttribute(attr) return v == true and "ON" or v == false and "OFF" or "-" end
	local fixed = {}
	for k, n in pairs(dst.fixed) do fixed[#fixed + 1] = k .. " " .. n end
	return table.concat({
		("AUTO: %s · AUTO REPLAY: %s · AFK: %s · AUTO ULT: %s"):format(autoTxt and (autoTxt:upper():find("ON") and "ON" or "OFF") or "-",
			onoff("DungeonAutoReplay"), onoff("DungeonAfk"), onoff("DungeonAutoUlt")),
		"เปิดกลับให้แล้ว: " .. (#fixed > 0 and table.concat(fixed, " · ") or "ยังไม่มี"),
		("Camera Shake ของเกม: %s · No Cutscenes: %s"):format(
			SettingsUtils and (SettingsUtils.Get("CameraShake") == false and "ปิด" or "เปิด") or "-",
			SettingsUtils and (SettingsUtils.Get("DungeonNoCutscenes") == true and "เปิด" or "ปิด") or "-"),
		("Auto Skip: %s (กดไป %d) · Auto Replay ทันที: %s (กดไป %d)"):format(e.autoSkip and "เปิด" or "ปิด", qst.skips,
			e.fastReplay and "เปิด" or "ปิด", qst.replays),
		"Skip Cinematics ของ Raid: " .. (SettingsUtils and tostring(SettingsUtils.Get("RaidSkipFilms")) or "-"),
		dst.rebirthStatus,
		("Auto Rebirth: %s · Rebirth ไป %d ครั้งรอบนี้"):format(e.autoRebirth and "เปิด" or "ปิด", dst.rebirths),
		luckText(),
	}, "\n")
end

getgenv().__SAPDBG.dunText = dunText
-- ------------------------------------------------------------ raid tab
local RL = Tabs.Raid:Section({Side = "Left"})
RL:Header({Text = "ทันที (ดัน + Raid)"})
RL:Toggle({Name = "Auto Skip (คัตซีน Raid / ดัน / หน้าโหลด)", Default = e.autoSkip, Callback = function(v) e.autoSkip = v; sv() end}, "SAPAutoSkip")
RL:Toggle({Name = "Auto Replay ทันที", Default = e.fastReplay, Callback = function(v) e.fastReplay = v; sv() end}, "SAPFastReplay")
RL:Label({Text = "Skip: เปิด Skip Cinematics ของเกมให้ + กดโหวต SKIP ทันทีที่คัตซีนโผล่\nReplay: หน้าจบขึ้นปุ๊บกด Replay ปั๊บ ไม่รอ AUTO REPLAY IN\nไม่แตะปุ่ม Skip ที่เป็นของซื้อ (Robux / ไอเทม)"})
RL:Header({Text = "อาวุธ Raid (ปุ่ม Z / X / C)"})
RL:Toggle({Name = "Auto ULT อาวุธ (C) เต็ม 100% ใช้ทันที", Default = e.raidUlt, Callback = function(v) e.raidUlt = v; sv() end}, "SAPRaidUlt")
RL:Toggle({Name = "Auto สกิล Z + X (คูลดาวน์หมดใช้ทันที)", Default = e.raidSkills, Callback = function(v) e.raidSkills = v; sv() end}, "SAPRaidSkills")
RL:Toggle({Name = "Auto ตีปกติ (เหมือนกดค้าง)", Default = e.raidAttack, Callback = function(v) e.raidAttack = v; sv() end}, "SAPRaidAttack")
RL:Label({Text = "กดผ่านปุ่มอาวุธของเกมเอง คูลดาวน์ตามเกม\nตีปกติจะพุ่งเข้าหาศัตรูตัวใกล้สุดเหมือนกดเอง\nทำงานเฉพาะตอนแผงอาวุธขึ้น (ไม่กดระหว่างคัตซีน)"})
RL:Header({Text = "CLICK! CLICK! CLICK! (ดันกับบอส)"})
RL:Toggle({Name = "Auto CLICK! ตอนดันกับบอส", Default = e.raidClash, Callback = function(v) e.raidClash = v; sv() end}, "SAPRaidClash")
RL:Label({Text = "หลอดชมพู/ขาวตอนบอสพุ่งมาชน กดให้เอง 12 ครั้ง/วิ (เท่าคนกดรัว)\nกดเฉพาะตอนเกมเปิดให้กด ไม่ต้องคลิกเมาส์เอง"})
RL:Header({Text = "กล่อง Raid"})
RL:Toggle({Name = "Auto เปิดกล่อง Raid", Default = e.raidChests, Callback = function(v) e.raidChests = v; sv() end}, "SAPRaidChests")
RL:Label({Text = "กดเปิดให้ทันทีที่แถวกล่องโผล่ แล้วเกมจะเปิดครบทุกกล่องในแถวไล่ทีละใบ\nไม่เดินไปหากล่อง"})
local RR = Tabs.Raid:Section({Side = "Right"})
RR:Header({Text = "สถานะ"})
rdst.lbl = RR:Label({Text = "-"})
RR:Header({Text = "ล่าสุด"})
rdst.logLbl = RR:Label({Text = "-"})
function rdst.text()
	local inRaid = plr.PlayerGui:FindFirstChild("RaidHud") ~= nil
	return table.concat({
		inRaid and ("ULT อาวุธ: %d%% · แผงอาวุธ: %s"):format(tonumber(plr:GetAttribute("RaidUlt")) or 0,
			(rdst.WP and select(2, pcall(rdst.WP.Shown))) and "ขึ้น" or "ไม่ขึ้น") or "ไม่ได้อยู่ใน Raid",
		("กดไป: ตี %d · Z %d · X %d · C %d · กล่อง %d"):format(rdst.uses[0], rdst.uses[1], rdst.uses[2], rdst.uses[3], rdst.chests),
		("CLICK! ดันบอส: %d รอบ · กดไป %d ครั้ง"):format(rdst.clashes, rdst.clashClicks),
		("Skip กดไป %d · Replay กดไป %d · Skip Cinematics ของ Raid: %s"):format(qst.skips, qst.replays,
			SettingsUtils and tostring(SettingsUtils.Get("RaidSkipFilms")) or "-"),
	}, "\n")
end

-- ------------------------------------------------------------ potion tab
local PL = Tabs.Potion:Section({Side = "Left"})
PL:Header({Text = "Auto Use Potion"})
pst.toggle = PL:Toggle({Name = "Auto Use Potion (ใช้ไอเทม)", Default = false, Callback = function(v) e.potOn = v; sv() end}, "SAPPotOn")
pst.opts, pst.optType = {}, {}
for _, t in ipairs(pst.types) do
	local lbl = pst.names[t] or t
	pst.opts[#pst.opts + 1] = lbl
	pst.optType[lbl] = t
end
PL:Dropdown({Name = "1. ชนิดที่จะใช้ (เลือกได้หลายอัน)", Multi = true, Required = false, Options = pst.opts,
	Default = (function() local o = {} for _, t in ipairs(e.potTypes) do o[#o + 1] = pst.names[t] or t end return o end)(),
	Callback = function(v)
		local out = {}
		for _, lbl in ipairs(picked(v)) do if pst.optType[lbl] then out[#out + 1] = pst.optType[lbl] end end
		e.potTypes = out
		sv()
	end}, "SAPPotTypes")
sectionPreset(PL, "2. ใช้ตอนเวลาเหลือไม่ถึง", {0, 10, 30, 60, 300},
	function(v) return v == 0 and "หมดแล้วค่อยใช้" or (v .. " วิ") end, e.potRefill, "SAPPotRefill",
	function(v) e.potRefill = v end)
PL:Label({Text = "ใช้ทีละขวด ตัวที่คูณสูงสุดก่อน (เท่ากันเอาตัวที่นานกว่า)\nไม่ใช้ขวดที่คูณน้อยกว่าตัวที่ยังทำงานอยู่\nPotion ในดัน (Gems / Drops / Speed ในดัน) เกมอาจให้ใช้แค่ในดัน\nเปิดใหม่ทุกครั้งที่รันสคริปต์ (ไม่เปิดเองตอนโหลด)"})
local PR = Tabs.Potion:Section({Side = "Right"})
PR:Header({Text = "สถานะ"})
pst.lbl = PR:Label({Text = "-"})
PR:Header({Text = "ล่าสุด"})
pst.logLbl = PR:Label({Text = "-"})
function pst.text()
	local lines = {("Auto Use Potion: %s · ใช้ไป %d ขวด"):format(e.potOn and "เปิด" or "ปิด", pst.used)}
	for _, t in ipairs(pst.types) do
		local left = pst.left(t)
		local best, own = pst.pick(t)
		local mark = table.find(e.potTypes, t) and "● " or "○ "
		local timeTxt = left <= 0 and "หมด" or left >= 86400 and ("%.1f วัน"):format(left / 86400)
			or left >= 3600 and ("%.1f ชม."):format(left / 3600) or ("%d นาที"):format(math.floor(left / 60))
		lines[#lines + 1] = ("%s%s: %s x%s · มี %s ขวด%s"):format(mark, pst.names[t] or t, timeTxt,
			left > 0 and tostring(plr:GetAttribute(t .. "PotionMultiplier") or 1) or "-", comma(own),
			best and (" · ต่อไป x" .. tostring(best.Multiplier) .. " " .. tostring(best.Minutes) .. "น.") or "")
	end
	return table.concat(lines, "\n")
end
getgenv().__SAPDBG.potText = pst.text

-- ------------------------------------------------------------ shop unit tab
local UL = Tabs.ShopUnit:Section({Side = "Left"})
UL:Header({Text = "Auto Buy Unit (ตู้ Unit ของในเกม)"})
ust.toggle = UL:Toggle({Name = "Auto Buy Unit", Default = false, Callback = function(v) e.ushOn = v; sv() end}, "SAPUshOn")
UL:Dropdown({Name = "1. Rarity ที่จะซื้อ (เลือกได้หลายอัน)", Multi = true, Required = false, Options = ust.rars,
	Default = e.ushRars, Callback = function(v) e.ushRars = picked(v); sv() end}, "SAPUshRars")
sectionPreset(UL, "2. จ่ายด้วย", {"Seal", "Essence"},
	function(v) return v == "Seal" and "Golden Seal (1 อัน/ตัว)" or "Essence (วันละ 2 ครั้ง)" end, e.ushPay, "SAPUshPay",
	function(v) e.ushPay = v end)
sectionPreset(UL, "3. ซื้อตัวละกี่ครั้งต่อรอบตู้", {1, 2, 3, 5, 10}, function(n) return n .. " ครั้ง" end, e.ushPer, "SAPUshPer",
	function(v) e.ushPer = v end)
UL:Label({Text = "ไม่ใช้ Robux เด็ดขาด จ่ายด้วย Golden Seal หรือ Essence เหมือนปุ่มสลับในตู้\nสต็อกใช้ร่วมกันทุกเซิร์ฟ ตู้เปลี่ยนทุก 12 ชม. ช่วงใกล้เปลี่ยนเช็คถี่ 0.05 วิ\nเปิดใหม่ทุกครั้งที่รันสคริปต์ (ไม่เปิดเองตอนโหลด)"})
local UR = Tabs.ShopUnit:Section({Side = "Right"})
UR:Header({Text = "ตู้รอบนี้"})
ust.lbl = UR:Label({Text = "-"})
UR:Header({Text = "ล่าสุด"})
ust.logLbl = UR:Label({Text = "-"})
function ust.text()
	if not ust.DS then return "โหลดข้อมูลตู้ไม่ได้" end
	local list, _, endsIn = ust.slots()
	ust.fetchPrices(list)
	local nxt = ust.slots(1)
	local lines = {("เปลี่ยนตู้ในอีก %d ชม. %d นาที · Golden Seal %s · Essence %s"):format(endsIn // 3600, endsIn % 3600 // 60,
		comma(tonumber(plr:GetAttribute("GoldenSealCount")) or 0), comma(tonumber(plr:GetAttribute("EssenceCount")) or 0))}
	for i, u in ipairs(list) do
		local cost = u.pid and ust.essenceCost(u.pid)
		lines[#lines + 1] = ("%s%d. %s · %s · %s%s"):format(table.find(e.ushRars, u.rar) and "● " or "○ ", i, u.name, u.rar,
			u.left == nil and "สต็อก ?" or u.left == 0 and "หมดแล้ว" or ("เหลือ %s/%s"):format(comma(u.left), comma(u.total)),
			cost and (" · Essence " .. cost) or "")
	end
	local names = {}
	for _, u in ipairs(nxt) do names[#names + 1] = u.name .. " (" .. u.rar .. ")" end
	lines[#lines + 1] = "รอบหน้า: " .. table.concat(names, ", ")
	lines[#lines + 1] = ("Auto Buy Unit: %s · ซื้อไป %d ตัว"):format(e.ushOn and "เปิด" or "ปิด", ust.bought)
	return table.concat(lines, "\n")
end


local alertLbl, alertText, batLbl, batText
local uiOk, uiErr = pcall(function()
-- ------------------------------------------------------------ good-card alerts tab + on-screen panel
local rarNames = {}
for r in pairs(PacksConfig_.RarityRank or {}) do rarNames[#rarNames + 1] = r end
table.sort(rarNames, function(a, b) return (PacksConfig_.RarityRank[a] or 0) < (PacksConfig_.RarityRank[b] or 0) end)
local packNameOpts, packNameOf = {}, {}
do
	local rows = {}
	for name, cfg in pairs(PacksConfig_.Packs or {}) do
		local okL, luck = pcall(PacksConfig_.GetDisplayLuck, cfg)
		local c = CharacterConfig.Get(name)
		rows[#rows + 1] = {name = name, luck = okL and tonumber(luck) or 0, rar = c and c.Rarity or "?"}
	end
	table.sort(rows, function(a, b) return a.luck > b.luck end)
	for _, r in ipairs(rows) do
		local lbl = ("%s · %s · x%s"):format(r.name, r.rar, comma(r.luck))
		packNameOpts[#packNameOpts + 1] = lbl
		packNameOf[lbl] = r.name
	end
end

restoreCaps()
local AL = Tabs.Alerts:Section({Side = "Left"})
AL:Header({Text = "แจ้งการ์ดดีบนจอ"})
AL:Toggle({Name = "เปิดแจ้งเตือน", Default = e.alertOn, Callback = function(v) e.alertOn = v; sv(); ast.rescan() end}, "SAPAlertOn")
sectionPreset(AL, "1. Luck ตั้งแต่", {0, 1000, 5000, 10000, 25000, 50000, 100000, 250000, 500000, 1000000, 10000000},
	function(v) return v == 0 and "ไม่ใช้ Luck" or ("x" .. comma(v) .. " ขึ้นไป") end, e.alertLuck, "SAPAlertLuck",
	function(v) e.alertLuck = v; ast.rescan() end)
AL:Dropdown({Name = "2. หรือแรร์ (เลือกได้หลายอัน)", Multi = true, Required = false, Options = rarNames,
	Default = (function() local o = {} for _, r in ipairs(e.alertRars) do if table.find(rarNames, r) then o[#o + 1] = r end end return o end)(),
	Callback = function(v) e.alertRars = picked(v); sv(); ast.rescan() end}, "SAPAlertRars")
AL:Dropdown({Name = "3. หรือการ์ดตัวนี้ (ค้นหาได้)", Multi = true, Required = false, Search = true, Options = packNameOpts,
	Default = (function() local o = {} for _, lbl in ipairs(packNameOpts) do if table.find(e.alertNames, packNameOf[lbl]) then o[#o + 1] = lbl end end return o end)(),
	Callback = function(v)
		local names = {}
		for _, lbl in ipairs(picked(v)) do if packNameOf[lbl] then names[#names + 1] = packNameOf[lbl] end end
		e.alertNames = names
		sv()
		ast.rescan()
	end}, "SAPAlertNames")
AL:Toggle({Name = "เสียงเตือนตอนมีตัวใหม่", Default = e.alertSound, Callback = function(v) e.alertSound = v; sv() end}, "SAPAlertSound")
AL:Toggle({Name = "ไฮไลต์การ์ดบนแมพ", Default = e.alertEsp, Callback = function(v) e.alertEsp = v; sv(); ast.rescan() end}, "SAPAlertEsp")
AL:Label({Text = "เข้าข้อไหนก็ขึ้น (Luck หรือ แรร์ หรือ ชื่อ) · Luck = เลข x บนป้ายการ์ด\nกล่องบนจอค้างไว้ตลอดจนการ์ดหาย · ลากย้ายได้ · ปุ่ม \"เก็บ\" = วิ่งไปขโมยแล้ววิ่งกลับฐาน"})

local AR = Tabs.Alerts:Section({Side = "Right"})
AR:Header({Text = "ประวัติ"})
alertLbl = AR:Label({Text = "-"})
AR:Button({Name = "ล้างประวัติ", Callback = function() ast.log = {} end})

-- on-screen panel: header + up to 6 rows (name · luck / rarity · stage · distance / [เก็บ]); hidden when alerts are off
restoreCaps()
local PANEL_W, ROW_H, MAX_ROWS = 290, 44, 6
local THAI_FONT = "rbxassetid://12187365364"   -- the menu's font: Gotham has no Thai glyphs
local function thaiFont(obj, weight) pcall(function() obj.FontFace = Font.new(THAI_FONT, weight or Enum.FontWeight.Bold) end) end
local panel = Instance.new("Frame")
panel.Name = "Panel"
panel.AnchorPoint = Vector2.new(1, 0)
panel.Position = UDim2.new(1, -12, 0, 60)
panel.Size = UDim2.new(0, PANEL_W, 0, 30)
panel.BackgroundColor3 = Color3.fromRGB(16, 16, 22)
panel.BackgroundTransparency = 0.12
panel.Active = true
panel.Visible = false
panel.Parent = alertGui
Instance.new("UICorner", panel).CornerRadius = UDim.new(0, 8)
local pStroke = Instance.new("UIStroke", panel)
pStroke.Color = Color3.fromRGB(70, 70, 90)
pStroke.Thickness = 1
local function mkText(parent, size, pos, font, col, align)
	local t = Instance.new("TextLabel")
	t.BackgroundTransparency = 1
	t.Size = size
	t.Position = pos
	t.Font = font
	t.TextSize = 14
	t.TextColor3 = col
	t.TextXAlignment = align or Enum.TextXAlignment.Left
	t.TextTruncate = Enum.TextTruncate.AtEnd
	thaiFont(t, font == Enum.Font.Gotham and Enum.FontWeight.Regular or Enum.FontWeight.Bold)
	t.Parent = parent
	return t
end
local head = mkText(panel, UDim2.new(1, -44, 0, 30), UDim2.new(0, 10, 0, 0), Enum.Font.GothamBold, Color3.fromRGB(235, 235, 245))
local minBtn = Instance.new("TextButton")
minBtn.Size = UDim2.new(0, 28, 0, 22)
minBtn.Position = UDim2.new(1, -34, 0, 4)
minBtn.BackgroundColor3 = Color3.fromRGB(40, 40, 52)
minBtn.TextColor3 = Color3.new(1, 1, 1)
minBtn.Font = Enum.Font.GothamBold
minBtn.TextSize = 14
minBtn.Text = "–"
minBtn.Parent = panel
Instance.new("UICorner", minBtn).CornerRadius = UDim.new(0, 6)
local collapsed = false
minBtn.MouseButton1Click:Connect(function() collapsed = not collapsed; minBtn.Text = collapsed and "+" or "–" end)
do   -- drag by the header
	local UIS = game:GetService("UserInputService")
	local dragging, dragStart, startPos
	panel.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			if input.Position.Y - panel.AbsolutePosition.Y <= 30 then
				dragging, dragStart, startPos = true, input.Position, panel.Position
			end
		end
	end)
	UIS.InputChanged:Connect(function(input)
		if dragging and (input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch) then
			local d = input.Position - dragStart
			panel.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + d.X, startPos.Y.Scale, startPos.Y.Offset + d.Y)
		end
	end)
	UIS.InputEnded:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then dragging = false end
	end)
end
local rows = {}
for i = 1, MAX_ROWS do
	local r = Instance.new("Frame")
	r.BackgroundColor3 = Color3.fromRGB(28, 28, 38)
	r.BackgroundTransparency = 0.1
	r.Size = UDim2.new(1, -12, 0, ROW_H - 4)
	r.Position = UDim2.new(0, 6, 0, 30 + (i - 1) * ROW_H)
	r.Visible = false
	r.Parent = panel
	Instance.new("UICorner", r).CornerRadius = UDim.new(0, 6)
	local bar = Instance.new("Frame")
	bar.BorderSizePixel = 0
	bar.Size = UDim2.new(0, 3, 1, -10)
	bar.Position = UDim2.new(0, 4, 0, 5)
	bar.Parent = r
	local l1 = mkText(r, UDim2.new(1, -86, 0, 20), UDim2.new(0, 12, 0, 2), Enum.Font.GothamBold, Color3.new(1, 1, 1))
	local l2 = mkText(r, UDim2.new(1, -86, 0, 16), UDim2.new(0, 12, 0, 21), Enum.Font.Gotham, Color3.fromRGB(175, 175, 190))
	l2.TextSize = 12
	local b = Instance.new("TextButton")
	b.Size = UDim2.new(0, 62, 0, 28)
	b.Position = UDim2.new(1, -68, 0.5, -14)
	b.BackgroundColor3 = Color3.fromRGB(46, 160, 90)
	b.TextColor3 = Color3.new(1, 1, 1)
	b.Font = Enum.Font.GothamBold
	b.TextSize = 13
	b.Text = "เก็บ"
	thaiFont(b)
	b.Parent = r
	Instance.new("UICorner", b).CornerRadius = UDim.new(0, 6)
	local row = {frame = r, bar = bar, l1 = l1, l2 = l2, btn = b, info = nil}
	b.MouseButton1Click:Connect(function()
		if ast.trip then ast.cancel() return end
		if row.info and row.info.model and row.info.model.Parent then collect(row.info.model, row.info) end
	end)
	rows[i] = row
end
local status = mkText(panel, UDim2.new(1, -20, 0, 20), UDim2.new(0, 10, 0, 0), Enum.Font.GothamMedium, Color3.fromRGB(255, 220, 120))
status.TextSize = 12

local lastSound = 0
local function ring()
	if not e.alertSound or os.clock() - lastSound < 1 then return end
	lastSound = os.clock()
	pcall(function()
		local snd = Instance.new("Sound")
		snd.SoundId = "rbxasset://sounds/electronicpingshort.wav"
		snd.Volume = 1
		snd.Parent = alertGui
		snd:Play()
		game:GetService("Debris"):AddItem(snd, 3)
	end)
end
local lastMatches = {}
local function refreshPanel()
	if not e.alertOn then
		panel.Visible = false
		for m in pairs(ast.live) do clearEsp(m) end
		lastMatches = {}
		return
	end
	local list = scanMatches()
	lastMatches = list
	local present = {}
	local fresh = 0
	for _, info in ipairs(list) do
		present[info.model] = true
		addEsp(info.model, info)
		if not ast.known[info.model] then
			ast.known[info.model] = true
			if ast.primed then
				fresh += 1
				ast.shown += 1
				aLog(("เจอ %s · %s · x%s · %s"):format(info.name, info.rarity, comma(info.luck), info.stage))
			end
		end
	end
	ast.primed = true   -- what was already there when alerts were switched on shows, but does not ring
	if fresh > 0 then ring() end
	for m in pairs(ast.live) do if not present[m] then clearEsp(m) end end
	for m in pairs(ast.known) do if not present[m] then ast.known[m] = nil end end

	restoreCaps()
	panel.Visible = true
	head.Text = ("★ การ์ดดี %d ใบ%s"):format(#list, #list > MAX_ROWS and (" (โชว์ " .. MAX_ROWS .. ")") or "")
	local shownRows = collapsed and 0 or math.min(#list, MAX_ROWS)
	for i, row in ipairs(rows) do
		local info = list[i]
		if i <= shownRows and info then
			row.info = info
			row.frame.Visible = true
			local col = rarColor(info.rarity)
			row.bar.BackgroundColor3 = col
			row.l1.TextColor3 = col
			row.l1.Text = ("%s  x%s"):format(info.name, comma(info.luck))
			row.l2.Text = ("%s · %s · %s studs"):format(info.rarity, info.stage, comma(info.dist))
			local busy = ast.trip ~= nil
			row.btn.Text = busy and "หยุด" or "เก็บ"
			row.btn.BackgroundColor3 = busy and Color3.fromRGB(190, 70, 70) or Color3.fromRGB(46, 160, 90)
		else
			row.info = nil
			row.frame.Visible = false
		end
	end
	local h = 30 + shownRows * ROW_H
	if ast.trip then
		status.Visible = true
		status.Position = UDim2.new(0, 10, 0, h)
		status.Text = ("%s: %s"):format(ast.trip.name, ast.trip.step)
		h += 22
	elseif #list == 0 and not collapsed then
		status.Visible = true
		status.Position = UDim2.new(0, 10, 0, h)
		status.Text = "ยังไม่มีการ์ดที่เข้าเงื่อนไขบนแมพ"
		h += 22
	else
		status.Visible = false
	end
	panel.Size = UDim2.new(0, PANEL_W, 0, h + 4)
end
task.spawn(function()
	-- real time: redraw the moment a pack lands or goes, and 4x a second for distances / trip status
	local dirty = true
	local c1 = CS:GetInstanceAddedSignal(PacksConfig_.SpawnedPackTag):Connect(function() dirty = true end)
	local c2 = CS:GetInstanceRemovedSignal(PacksConfig_.SpawnedPackTag):Connect(function() dirty = true end)
	local last = 0
	while alive() do
		if dirty or os.clock() - last >= 0.25 then
			dirty = false
			last = os.clock()
			restoreCaps()
			pcall(refreshPanel)
		end
		task.wait(0.05)
	end
	pcall(function() c1:Disconnect(); c2:Disconnect() end)
	if ast.trip then ast.trip.cancel = true end
	task.wait(0.2)
	pcall(function() alertGui:Destroy() end)
end)

alertText = function()
	local lines = {
		("แจ้งเตือน: %s · เงื่อนไข: %s%s%s"):format(e.alertOn and "เปิด" or "ปิด",
			e.alertLuck > 0 and ("Luck x" .. comma(e.alertLuck) .. "+") or "-",
			#e.alertRars > 0 and (" · แรร์ " .. #e.alertRars .. " อัน") or "",
			#e.alertNames > 0 and (" · ชื่อ " .. #e.alertNames .. " ตัว") or ""),
		("บนแมพตอนนี้ %d ใบ · แจ้งตัวใหม่ไป %d ครั้ง"):format(#lastMatches, ast.shown),
		#ast.log > 0 and table.concat(ast.log, "\n") or "-",
	}
	return table.concat(lines, "\n")
end
getgenv().__SAPDBG.alertText = alertText

-- ------------------------------------------------------------ auto bat tab
restoreCaps()
local BL = Tabs.Bat:Section({Side = "Left"})
BL:Header({Text = "Auto ตี (ไม้ตีของเกม)"})
BL:Toggle({Name = "ตีคนที่เข้าใกล้อัตโนมัติ", Default = e.batOn, Callback = function(v) e.batOn = v; sv() end}, "SAPBatOn")
sectionPreset(BL, "ตีที่ไหน", {"any", "base"}, function(v) return v == "base" and "เฉพาะคนที่เข้ามาในฐานเรา" or "ทุกที่" end,
	e.batWhere, "SAPBatWhere", function(v) e.batWhere = v end)
BL:Toggle({Name = "ไม่ตีเพื่อน (Roblox friends)", Default = e.batSkipFriends, Callback = function(v) e.batSkipFriends = v; sv() end}, "SAPBatFriends")
BL:Label({Text = "ระยะตามเกม: 11 studs · ตีทุก 0.8 วิ (เท่ากดเอง)\nถือของอื่นอยู่ จะสลับเป็นไม้ตีตอนมีคนเข้าใกล้ แล้วสลับกลับให้เมื่อไม่มีใครใน 2 วิ\nพักเองระหว่างปุ่ม \"เก็บ\" กำลังวิ่ง"})
local BR = Tabs.Bat:Section({Side = "Right"})
BR:Header({Text = "สถานะ"})
batLbl = BR:Label({Text = "-"})
batText = function()
	return ("%s\nตีไปแล้ว %d ครั้ง\n%s"):format(bst.status, bst.swings, #bst.log > 0 and table.concat(bst.log, "\n") or "-")
end
getgenv().__SAPDBG.batText = batText
end)
if not uiOk then warn("[SAP] card-alert / Auto Bat UI failed: " .. tostring(uiErr)) end
restoreCaps()


local S = Tabs.Settings:Section({Side = "Left"})
S:Keybind({Name = "เปิด/ปิด UI", Blacklist = false, Default = Enum.KeyCode.RightShift,
	Callback = function() pcall(function() Win:SetState(not Win:GetState()) end) end}, "SAPToggleUI")
S:Toggle({Name = "Anti-AFK (Roblox เตะคนยืนนิ่ง 20 นาที)", Default = e.antiAfk, Callback = function(v) e.antiAfk = v; sv() end}, "SAPAntiAfk")
S:Label({Text = "ตั้งค่าเซฟที่: " .. SF})

-- ------------------------------------------------------------------ live text
local function calcText()
	local set, low = targetSet()
	local L_, pot, adm, pass = luckNow()
	local n = slots()
	local g = gems()
	local lines = {
		("Luck x%s (ยา x%s · แอดมิน x%s · พาส x%s) · สุ่มครั้งละ %d ช่อง · %d เพชร/ครั้ง"):format(
			tostring(L_), tostring(pot), tostring(adm), tostring(pass), n, COST),
		("เพชรตอนนี้ %s = สุ่มได้ %s ครั้ง"):format(comma(g), comma(math.floor(g / COST))),
	}
	if not low then
		lines[#lines + 1] = "เลือกเกรดที่ต้องการก่อน แล้วจะคำนวณให้"
		return table.concat(lines, "\n")
	end
	local p = hitChance(set, L_, n)
	local names = {}
	for _, gr in ipairs(ORDER) do if set[gr] then names[#names + 1] = gr end end
	lines[#lines + 1] = ("เป้า: %s%s"):format(e.orBetter and (low .. " ขึ้นไป") or table.concat(names, ", "), "")
	lines[#lines + 1] = ("โอกาสต่อครั้ง %s (ประมาณ 1 ใน %s ครั้ง)"):format(pct(p), p > 0 and comma(1 / p) or "∞")

	-- per character: the first unfinished one in the work list, else the first ticked one
	local ids = workList()
	local rec
	for _, id in ipairs(ids) do
		local r = findRecord(id)
		if r and not satisfied(r, set) then rec = r; break end
	end
	if not rec and ids[1] then rec = findRecord(ids[1]) end
	local cap, capGrade = guaranteeRolls(rec, set)
	local avg = expectedRolls(p, cap)
	local half, ninety = rollsFor(0.5, p, cap), rollsFor(0.9, p, cap)
	lines[#lines + 1] = ("เฉลี่ยใช้ %s ครั้ง ≈ %s เพชร"):format(comma(avg), comma(avg * COST))
	lines[#lines + 1] = ("โอกาส 50%% ภายใน %s ครั้ง (%s เพชร) · 90%% ภายใน %s ครั้ง (%s เพชร)"):format(
		comma(half or 0), comma((half or 0) * COST), comma(ninety or 0), comma((ninety or 0) * COST))
	if cap then
		lines[#lines + 1] = ("การันตีได้แน่: %s ครั้ง = %s เพชร (Pity ให้ %s)%s"):format(comma(cap), comma(cap * COST),
			gradeLabel(capGrade), rec and (" · ตัว " .. nameOf(rec)) or " · ตัวที่ยังไม่เคยสุ่ม")
	else
		lines[#lines + 1] = "ไม่มีการันตี: Pity สูงสุดแค่ Omega (Dragon / Emperor / Demon / Sigma ต้องลุ้นเอง)"
	end

	-- everything still to do in the list, worst case through pity
	local left, worst, avgAll, noCap = 0, 0, 0, false
	for _, id in ipairs(ids) do
		local r = findRecord(id)
		if r and not satisfied(r, set) then
			left += 1
			local c = guaranteeRolls(r, set)
			if c then worst += c else noCap = true end
			avgAll += expectedRolls(p, c)
		end
	end
	if left > 1 then
		lines[#lines + 1] = ("ทั้งลิสต์ (%d ตัวที่ยังไม่ได้): เฉลี่ย %s เพชร · การันตีรวม %s"):format(left, comma(avgAll * COST),
			noCap and "ไม่มี (มีเป้าเกินที่ Pity ให้)" or (comma(worst * COST) .. " เพชร"))
	end
	return table.concat(lines, "\n")
end

local function ladderText()
	local ladder = GradeConfig.Pity and GradeConfig.Pity.Ladder or {}
	local lines = {}
	local sum = 0
	for i, step in ipairs(ladder) do
		sum += step.Spins or 0
		lines[#lines + 1] = ("ขั้น %d: %s ใน %s ครั้ง = %s เพชร (สะสมจากศูนย์ %s เพชร)"):format(i, gradeLabel(step.Grade),
			comma(step.Spins), comma((step.Spins or 0) * COST), comma(sum * COST))
	end
	lines[#lines + 1] = "หลังขั้น 4 วน Omega ทุก 3,000 ครั้ง · Pity นับแยกทีละตัว"
	local shown = 0
	for _, id in ipairs(workList()) do
		local r = findRecord(id)
		if r then
			local lvl = math.floor(tonumber(r.GradePityLevel) or 0)
			local idx = math.clamp(lvl + 1, 1, math.max(#ladder, 1))
			local step = ladder[idx]
			if step then
				lines[#lines + 1] = ("• %s [%s]: Pity %d/%d → %s"):format(nameOf(r), gradeLabel(gradeOf(r)),
					math.floor(tonumber(r.GradePity) or 0), step.Spins, gradeLabel(step.Grade))
				shown += 1
			end
		end
		if shown >= 8 then lines[#lines + 1] = "• (ตัดที่ 8 ตัว)"; break end
	end
	return table.concat(lines, "\n")
end

task.spawn(function()
	while alive() do
		pcall(function()
			local curName = "-"
			if st.cur then local r = findRecord(st.cur); if r then curName = ("%s [%s] · รอบนี้ %d ครั้ง"):format(nameOf(r), gradeLabel(gradeOf(r)), st.curRolls) end end
			setText(stLbl, table.concat({
				st.status,
				"ตัวปัจจุบัน: " .. curName,
				("สุ่มไป %s ครั้ง · ใช้ %s เพชร · ได้ตามเป้า %d ตัว · Pity แตก %d"):format(comma(st.rolls), comma(st.spent), st.done, st.pityHits),
				("ความเร็ว %.1f ครั้ง/วิ · เว้น %.3f วิ (เกมจำกัด %.2f) · โดนช้าลง %d · ping %d ms"):format(
					(e.on and #rateWin > 1) and (#rateWin - 1) / math.max(rateWin[#rateWin] - rateWin[1], 0.001) or 0,
					gap, GAP_MIN - 0.005, st.rateLimited or 0, math.floor((plr:GetNetworkPing() or 0) * 1000)),
				(function()
					local n = 0
					for _ in pairs(e.locked) do n += 1 end
					return ("ล็อกไว้ %d ตัว · กันการสุ่มจากหน้าเกมไป %d ครั้ง"):format(n, st.blocked or 0)
				end)(),
				"Error: " .. st.err,
			}, "\n"))
		end)
		pcall(function() setText(calcLbl, calcText()) end)
		pcall(function() setText(ladderLbl, ladderText()) end)
		pcall(function() setText(logLbl, #st.log > 0 and table.concat(st.log, "\n") or "-") end)
		pcall(function() setText(sumStLbl, sumText()) end)
		pcall(function() setText(sumLogLbl, #sst.log > 0 and table.concat(sst.log, "\n") or "-") end)
		pcall(function() setText(dunLbl, dunText()) end)
		pcall(function() setText(dunLogLbl, #dst.log > 0 and table.concat(dst.log, "\n") or "-") end)
		pcall(function() setText(rdst.lbl, rdst.text()) end)
		pcall(function() setText(rdst.logLbl, #rdst.log > 0 and table.concat(rdst.log, "\n") or "-") end)
		pcall(function() setText(pst.lbl, pst.text()) end)
		pcall(function() setText(pst.logLbl, #pst.log > 0 and table.concat(pst.log, "\n") or "-") end)
		pcall(function() setText(ust.lbl, ust.text()) end)
		pcall(function() setText(ust.logLbl, #ust.log > 0 and table.concat(ust.log, "\n") or "-") end)
		pcall(function() setText(alertLbl, alertText()) end)
		pcall(function() setText(batLbl, batText()) end)
		task.wait(0.5)
	end
end)

restoreCaps()
pcall(function() Tabs.Grade:Select() end)
pcall(function()
	Win.onUnloaded(function() if getgenv().__SAP == G then getgenv().__SAP = G + 1 end end)
end)
