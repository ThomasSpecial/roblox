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
	keepAuto = false, keepReplay = false, keepAfk = false, keepUlt = false, autoRebirth = false, noShake = false}
local e = {}
pcall(function() if isfile and isfile(SF) then local t = HS:JSONDecode(readfile(SF)); if type(t) == "table" then e = t end end end)
for k, v in pairs(DEFAULTS) do if e[k] == nil then e[k] = v end end
e.on = false   -- spends gems: never resume on load
e.sumOn = false   -- spends shards: never resume on load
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
	Dungeon = TG:Tab({Name = "ดัน / Rebirth", Image = "rbxassetid://10723407389"}),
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
		dst.rebirthStatus,
		("Auto Rebirth: %s · Rebirth ไป %d ครั้งรอบนี้"):format(e.autoRebirth and "เปิด" or "ปิด", dst.rebirths),
	}, "\n")
end

getgenv().__SAPDBG.dunText = dunText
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
		task.wait(0.5)
	end
end)

restoreCaps()
pcall(function() Tabs.Grade:Select() end)
pcall(function()
	Win.onUnloaded(function() if getgenv().__SAP == G then getgenv().__SAP = G + 1 end end)
end)
