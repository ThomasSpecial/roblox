-- [⏳] Steal an Anime Pack (placeId 133151378618377) -- Auto Grade with a multi-select target list + a gem calculator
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
	keepGems = 0, maxPerChar = 0, antiAfk = true, lockDone = true, locked = {}}
local e = {}
pcall(function() if isfile and isfile(SF) then local t = HS:JSONDecode(readfile(SF)); if type(t) == "table" then e = t end end end)
for k, v in pairs(DEFAULTS) do if e[k] == nil then e[k] = v end end
e.on = false   -- spends gems: never resume on load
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

-- ---------------------------------------------------------------------- UI
restoreCaps()
local okL, Lib = pcall(function()
	return loadstring(game:HttpGet("https://github.com/biggaboy212/Maclib/releases/latest/download/maclib.txt"))()
end)
if not okL or not Lib then warn("[SAP] MacLib failed: " .. tostring(Lib)) return end
if not alive() then return end
local Win = Lib:Window({Title = "Steal an Anime Pack", Subtitle = "Auto Grade", DragStyle = 1, ShowUserInfo = true, AcrylicBlur = false})
getgenv().__SAPW = Win
local TG = Win:TabGroup()
local Tabs = {
	Grade = TG:Tab({Name = "Auto Grade", Image = "rbxassetid://10723346959"}),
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
local gradeOpts, gradeOf = {}, {}
for _, g in ipairs(ORDER) do
	local d = GradeConfig.Grades[g]
	local lbl = ("%s · x%s Income"):format(gradeLabel(g), tostring(d and d.Income or "?"))
	gradeOpts[#gradeOpts + 1] = lbl
	gradeOf[lbl] = g
end
local function gradeLabelsFor(list)
	local out = {}
	for _, lbl in ipairs(gradeOpts) do if table.find(list, gradeOf[lbl]) then out[#out + 1] = lbl end end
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
		for _, lbl in ipairs(picked(v)) do if gradeOf[lbl] then list[#list + 1] = gradeOf[lbl] end end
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
		task.wait(0.5)
	end
end)

restoreCaps()
pcall(function() Tabs.Grade:Select() end)
pcall(function()
	Win.onUnloaded(function() if getgenv().__SAP == G then getgenv().__SAP = G + 1 end end)
end)
