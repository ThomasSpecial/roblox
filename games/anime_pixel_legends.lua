-- [UPD3] Anime Pixel Legends (placeId 127888232241302) -- Auto Summon + Auto Claim + Secret/World Boss. Auto Summon: pick the banner, the luck tier, x1/x10/x50 and
-- how many times, with stop rules (rarity hit, new fighter, gems floor). MacLib window, RightShift toggles it,
-- settings persist (AnimePixel/state_<userId>.json).
--
-- How the game summons (verified 2026-12-06):
--   Net.Func("Roll"):InvokeServer(count, bannerId, paid, featured, tierId)
--     count    1 / 10 / 50 (Defs.BigPulls)          bannerId  nil = standard, else Defs.BannerById key (limited)
--     paid     nil = gems, true = PAID x10 (paidGems, Defs.PaidCost), "free" = daily free x10 (Defs.FreeLeft)
--     featured BannerUI.FeaturedNow() on standard (the Mythic of the hour), nil on a limited banner
--     tierId   Defs.SummonTiers id: "normal" (send nil) / "gold" / "diamond" -- the luck tier; paid/free send nil
--   -> {ok=true, results={{key, stars, refund, new, evo}, ...}} or {ok=false, msg=...}; "too fast" = wait the gap.
--   Cost = Defs.SummonCost(data, count, paid, Defs.Tier(tierId)); gap between rolls = Defs.SummonWait(count).
--   Calling the remote directly skips the reveal animation, the result still lands in the account.
--
-- Auto Claim (the same calls the Rewards / Daily / Index buttons make), driven by Meta.Claimable(data):
--   Net.Func("Claim"):InvokeServer("daily")              daily.day == Meta.Day() and not daily.claimed
--   Net.Func("Claim"):InvokeServer("mission", id)         Meta.Missions: quest.prog[stat] >= goal, not quest.done[id]
--   Net.Func("Claim"):InvokeServer("bonus")               every mission done, not quest.bonus
--   Net.Func("Claim"):InvokeServer("milestone", id)       Meta.Milestones (achievements + "index" collection rewards)
--   Net.Func("Claim"):InvokeServer("offline")             data.offline present (welcome-back gems)
--   Net.Func("Claim"):InvokeServer("group")               Defs.Group joined, not data.groupGift (paid gems)
--   Net.Func("Guild"):InvokeServer("openbag") / Net.Func("WorldBoss"):InvokeServer("openbag")
--                                                         Pets.Eggs(data, "lootbag" / "wbbag") > 0 (tradeable -> opt-in)
--
-- Bosses:
--   Secret boss: the server offers one mid-wave (SecretUI.OnEvent {op="offer", rec, wave|story, timeout}); FIGHT =
--     Net.Func("Secret"):InvokeServer("fight"), the wave is put on hold. rec is always your power x1.05 ("hard at any
--     level"); losing sends you to the lobby back at wave 1 (best wave kept) or out of the story stage.
--   World boss (Shared.WorldBoss): up for Stay=3600 s every Every=21600 s; WorldBoss.Up(Tavern.Now()).
--     Net.Func("WorldBoss"):InvokeServer("view") -> {up, dead, mine, top, nextIn}; ("fight") -> {ok} joins the fight.
--   Boss Rush (Shared.BossRush, Client.BossRushUI): Net.Func("Rush"):InvokeServer("start", rushId) when
--     BossRush.RestLeft(data.rushClearAt, ServerNow) == 0 (1 h rest only after a full clear). After each beast the
--     server sends RushWin {idx, of, gems, rec, lose, nextKey, timeout=45} -> ("continue") or ("quit") (bank the pile;
--     falling in the next fight keeps LoseKeep=50%). RushEnd {rush, result clear|quit|lose, reached, of} -> ("leave").
--     Menus.BagCheck only warns when the gear bag is near Meta.BagCap.
--   Duplicate fighters: data.dupes[key] = spare copies; Net.Func("Level"):InvokeServer("dupe", key) -> {ok, stars, left}
--     spends one for +1 grade (data.owned[key] = stars). The client mirrors the result into data itself.
--   Battle state arrives on Net.Event("Battle") ("state", {wave, raid|dg|story|rush|erush|gboss|arena|duel|secret...}).

getgenv().__APL = (getgenv().__APL or 0) + 1
local G = getgenv().__APL
pcall(function() if getgenv().__APLW then getgenv().__APLW:Unload() end end)
local function alive() return getgenv().__APL == G end

-- Under Real, a thread that calls into the game's own module functions (Net.Event, Defs.*, UI.Data ...) loses the
-- capabilities it needs to touch our GUI / connect protected signals ("cannot access 'Instance' (lacking capability
-- Plugin)") -- that's what broke MacLib Input/Slider and the window. setthreadidentity(8) restores them.
local setIdentity = setthreadidentity or set_thread_identity or setidentity or setthreadcontext   -- name differs per executor
local function restoreCaps() pcall(function() if setIdentity then setIdentity(8) end end) end

local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local HS = game:GetService("HttpService")
local plr = Players.LocalPlayer

local Net = require(RS:WaitForChild("Shared"):WaitForChild("Net"))
local Defs = require(RS.Shared.Defs)
local UI = require(RS:WaitForChild("Client"):WaitForChild("UI"))
local BannerUI = require(RS.Client.BannerUI)
local Meta = require(RS.Shared.Meta)
local Pets = require(RS.Shared.Pets)
local WorldBoss = require(RS.Shared.WorldBoss)
local Tavern = require(RS.Shared.Tavern)
local SecretUI = require(RS.Client.SecretUI)
local BossRush = require(RS.Shared.BossRush)
local BossRushUI = require(RS.Client.BossRushUI)
local RaidUI = require(RS.Client.RaidUI)
local RaidMod = require(RS.Shared.Raid)

-- ------------------------------------------------------------------ settings
local SF = ("AnimePixel/state_%d.json"):format(plr.UserId)
local DEFAULTS = {on = false, banner = "standard", tier = "normal", size = 10, maxRolls = 0, keepGems = 0,
	stopOn = {}, stopNew = false, freeDaily = true, antiAfk = true, reconnect = true,
	claim = true, cDaily = true, cMission = true, cMilestone = true, cOffline = true, cGroup = true,
	openGuildBag = false, openWbBag = false,
	secret = true, secretStory = true, worldBoss = true, rush = true, rushId = "bijuu", rushPolicy = "always", applyDupe = true, waitGems = true, raidDetour = true,
	detourFor = {"Boss Rush", "บอสโลก"}, raidRetBoss = "same", raidRetDiff = 0, raidJoinDelay = 60, raidSkipWait = true}
local e = {}
pcall(function() if isfile and isfile(SF) then local t = HS:JSONDecode(readfile(SF)); if type(t) == "table" then e = t end end end)
for k, v in pairs(DEFAULTS) do if e[k] == nil then e[k] = v end end
e.on = false   -- never resume spending gems on load; the user turns it on
local function sv()
	pcall(function()
		if makefolder and not isfolder("AnimePixel") then makefolder("AnimePixel") end
		writefile(SF, HS:JSONEncode(e))
	end)
end

local st = {status = "ปิดอยู่", presses = 0, pulls = 0, spent = 0, refund = 0, newCount = 0, free = 0,
	byRarity = {}, notable = {}, err = "-", wd = "-",
	claims = 0, claimLog = {}, claimErr = "-", nextGroup = 0,
	sbStatus = "-", sbFights = 0, sbWins = 0, sbLoses = 0, sbLog = {}, wbStatus = "-", wbFights = 0, mode = "-",
	rushStatus = "-", rushRuns = 0, rushClears = 0, rushGems = 0, rushLog = {}, detourStatus = "-", detourLog = {}, raidRuns = 0, raidWins = 0, raidSkips = 0,
	dupeApplied = 0, dupeLog = {}, dupeStatus = "-"}
getgenv().__APLDBG = {e = e, st = st}

-- ------------------------------------------------------------------ helpers
local function D() local ok, d = pcall(UI.Data); return ok and type(d) == "table" and d or {} end
local function short(n)
	n = tonumber(n) or 0
	local a = math.abs(n)
	if a >= 1e9 then return ("%.2fB"):format(n / 1e9) end
	if a >= 1e6 then return ("%.2fM"):format(n / 1e6) end
	if a >= 1e4 then return ("%.1fK"):format(n / 1e3) end
	return tostring(math.floor(n))
end
-- server clock: Defs.ServerNow was removed in a December game update (Shared.ServerClock.Now took over). Calling the
-- missing one threw on every tick, which silently stopped both Auto Raid and Auto Boss Rush.
local ServerClock
pcall(function() local m = RS.Shared:FindFirstChild("ServerClock"); ServerClock = m and require(m) end)
local function serverNow()
	for _, fn in ipairs({type(ServerClock) == "table" and ServerClock.Now or false, Defs.ServerNow or false}) do
		if fn then local ok, t = pcall(fn); if ok and tonumber(t) then return t end end
	end
	return workspace:GetServerTimeNow()
end
local function now() local ok, t = pcall(BannerUI.Now); return ok and tonumber(t) or serverNow() end

local RARITY_ORDER = {"Rare", "Epic", "Legendary", "Mythic", "Secret", "Divine"}
local function rarityName(key)
	local ok, r = pcall(Defs.RarityOf, key)
	return ok and r and tostring(r.name) or "?"
end
local function fighterName(key)
	local ok, f = pcall(Defs.Form, key, false)
	return ok and f and f.name or tostring(key)
end

local SIZES = {
	{id = 1, label = "x1"},
	{id = 10, label = "x10"},
	{id = 50, label = "x50"},
	{id = "paid", label = "PAID x10 (ใช้ Paid Gems)"},
}
local function sizeOf(id) for _, s in ipairs(SIZES) do if s.id == id then return s end end return SIZES[2] end
local function pullCount(size) return size == "paid" and 10 or size end

local function tierCfg(id) return Defs.TierById[id] end
local function tierLabel(t)
	if not t.cost then
		local ok, c = pcall(Defs.SummonCost, {}, 1)
		return ("%s (ราคาปกติ %s/ครั้ง)"):format(t.name, ok and short(c) or "100")
	end
	return ("%s (%s/ครั้ง · pity %s)"):format(t.name, short(t.cost), tostring(t.pity or "-"))
end

local function bannerLive(id)
	if id == "standard" then return true end
	local b = Defs.BannerById[id]
	return b ~= nil and Defs.BannerLive(b, now())
end
local function bannerOptions()
	local opts, byLabel, labelOf = {"Standard (ตู้ปกติ)"}, {["Standard (ตู้ปกติ)"] = "standard"}, {standard = "Standard (ตู้ปกติ)"}
	local ids = {}
	for id in pairs(Defs.BannerById) do ids[#ids + 1] = id end
	table.sort(ids)
	for _, id in ipairs(ids) do
		local b = Defs.BannerById[id]
		if Defs.BannerLive(b, now()) then   -- ended banners refuse every roll, so they aren't offered
			local label = ("%s (Limited)"):format(tostring(b.name or id))
			opts[#opts + 1] = label
			byLabel[label] = id
			labelOf[id] = label
		end
	end
	return opts, byLabel, labelOf
end

local function costNow(d)
	local size = e.size
	if size == "paid" then return Defs.SummonCost(d, 10, true), "paidGems" end
	return Defs.SummonCost(d, size, nil, Defs.Tier(e.tier)), "gems"
end

-- ------------------------------------------------------------------ roll
local stopUI   -- set once the toggle exists
local function stop(why)
	e.on = false
	st.status = "หยุด: " .. why
	sv()
	if stopUI then restoreCaps(); pcall(function() stopUI:UpdateState(false) end) end
end

local function record(results, paidWith)
	local hit
	for _, r in ipairs(type(results) == "table" and results or {}) do
		st.pulls += 1
		local rn = rarityName(r.key)
		st.byRarity[rn] = (st.byRarity[rn] or 0) + 1
		st.refund += tonumber(r.refund) or 0
		if r.new then st.newCount += 1 end
		local rank = table.find(RARITY_ORDER, rn) or 0
		if rank >= 3 or r.new then
			table.insert(st.notable, 1, ("%s %s [%s]%s"):format(os.date("%H:%M:%S"), fighterName(r.key), rn, r.new and " ใหม่!" or ""))
			while #st.notable > 10 do table.remove(st.notable) end
		end
		if table.find(e.stopOn, rn) then hit = hit or ("ได้ " .. rn .. ": " .. fighterName(r.key)) end
		if e.stopNew and r.new then hit = hit or ("ได้ตัวใหม่: " .. fighterName(r.key)) end
	end
	return hit
end

local lastSent = 0
local function invoke(count, banner, paid, tierId)
	local featured
	if banner == nil then local ok, f = pcall(BannerUI.FeaturedNow); featured = ok and f or nil end
	-- the server's own limiter (Defs.SummonTake, shared by every banner) allows one roll per 1 s, x50 per 2 s, timed
	-- from when it accepted the last one; send right at the gap and retry fast on "too fast" instead of padding
	local wait = Defs.SummonWait(count) + 0.03 - (os.clock() - lastSent)
	if wait > 0 then task.wait(wait) end
	local sentAt = os.clock()
	local ok, res = pcall(function()
		return Net.Func("Roll"):InvokeServer(count, banner, paid, featured, tierId)
	end)
	if not ok then return nil, tostring(res) end
	if type(res) ~= "table" then return nil, "ไม่มีคำตอบจากเซิร์ฟเวอร์" end
	if not res.ok then return nil, tostring(res.msg or "summon ไม่ผ่าน") end
	lastSent = sentAt   -- only an accepted roll restarts the server's gap
	return res
end

local function tryFree()
	if not e.freeDaily then return end
	local d = D()
	if Defs.FreeLeft(d, now()) > 0 then return end
	local banner = e.banner ~= "standard" and bannerLive(e.banner) and e.banner or nil
	local res, err = invoke(10, banner, "free", nil)
	if res then
		st.free += 1
		local hit = record(res.results)
		st.status = "เคลม Free x10 แล้ว"
		if hit and e.on then stop(hit) end
	else
		st.err = "Free x10: " .. err
	end
end

task.spawn(function()
	while alive() do
		pcall(tryFree)
		if e.on then
			local ok, err = pcall(function()
				if e.maxRolls > 0 and st.presses >= e.maxRolls then return stop(("ครบ %d ครั้งแล้ว"):format(e.maxRolls)) end
				if not bannerLive(e.banner) then return stop("ตู้ที่เลือกหมดเวลาแล้ว") end
				local d = D()
				local cost, cur = costNow(d)
				local have = tonumber(d[cur]) or 0
				local need = cost + (cur == "gems" and e.keepGems or 0)
				if have < need then
					local why = cur == "gems" and e.keepGems > 0
						and ("เพชรเหลือ %s (กันไว้ %s, ครั้งละ %s)"):format(short(have), short(e.keepGems), short(cost))
						or ("%s ไม่พอ (%s / %s)"):format(cur == "paidGems" and "Paid Gems" or "เพชร", short(have), short(cost))
					if not e.waitGems then return stop(why) end
					-- stay on: wait for gems to come back (waves, quests, bosses) and carry on by itself
					st.status = ("รอเพชร · %s · ขาดอีก %s"):format(why, short(need - have))
					task.wait(3)
					return
				end
				local count = pullCount(e.size)
				local banner = e.banner ~= "standard" and e.banner or nil
				local paid = e.size == "paid" or nil
				local tierId = (not paid and tierCfg(e.tier) and tierCfg(e.tier).cost) and e.tier or nil
				st.status = ("กำลังสุ่ม %s · %s · ครั้งที่ %d%s"):format(sizeOf(e.size).label, tierCfg(e.tier) and tierCfg(e.tier).name or "NORMAL",
					st.presses + 1, e.maxRolls > 0 and ("/" .. e.maxRolls) or "")
				local res, msg = invoke(count, banner, paid, tierId)
				if not res then
					if msg:lower():find("too fast", 1, true) then task.wait(0.05) return end
					if e.waitGems and (msg:lower():find("enough", 1, true) or msg:lower():find("gem", 1, true)) then
						st.err = msg
						st.status = "รอเพชร · เกมตอบ: " .. msg
						task.wait(3)
						return
					end
					st.err = msg
					return stop("เกมตอบ: " .. msg)
				end
				st.presses += 1
				st.spent += cost
				local hit = record(res.results)
				if hit then stop(hit) end
			end)
			if not ok then st.err = tostring(err); task.wait(2) end
			task.wait()
		else
			task.wait(1)
		end
	end
end)

-- ------------------------------------------------------------------ auto claim
local REWARD_NAMES = {gems = "เพชร", paid = "Paid Gems", ore = "แร่", xp = "XP", crestTokens = "Crest Token", eggs = "ไข่",
	scrolls = "Scroll", mythicTokens = "Mythic Token", reviveTokens = "Revive", giftTokens = "Gift Token", frags = "Frag"}
local function rewardText(r)
	if type(r) ~= "table" then return "" end
	local parts = {}
	for k, v in pairs(r) do
		if type(v) == "number" and k ~= "count" then
			parts[#parts + 1] = ("+%s %s"):format(short(v), REWARD_NAMES[k] or k)
		elseif type(v) == "table" then
			local n = 0
			for _, x in pairs(v) do n += tonumber(x) or 1 end
			if n > 0 then parts[#parts + 1] = ("+%s %s"):format(short(n), REWARD_NAMES[k] or k) end
		elseif type(v) == "string" then
			parts[#parts + 1] = ("%s %s"):format(REWARD_NAMES[k] or k, v)
		end
	end
	table.sort(parts)
	return table.concat(parts, " ")
end

local function claimCall(remote, label, ...)
	local args = table.pack(...)
	local ok, res = pcall(function() return Net.Func(remote):InvokeServer(table.unpack(args, 1, args.n)) end)
	if ok and type(res) == "table" and res.ok then
		st.claims += 1
		local txt = rewardText(res.reward)
		table.insert(st.claimLog, 1, ("%s %s %s"):format(os.date("%H:%M"), label, txt))
		while #st.claimLog > 8 do table.remove(st.claimLog) end
		return true, res
	end
	local msg = ok and type(res) == "table" and tostring(res.msg or "ไม่ผ่าน") or tostring(res)
	st.claimErr = ("%s: %s (%s)"):format(label, msg, os.date("%H:%M"))
	return false, res
end

local function claimOnce()
	local d = D()
	local c = Meta.Claimable(d)
	if e.cDaily and c.daily then claimCall("Claim", "รายวัน", "daily"); task.wait(0.4) end
	if e.cMission and c.missions then
		d = D()
		local quest = d.quest or {}
		if quest.day == Meta.Day() then
			local allDone = true
			for _, m in ipairs(Meta.Missions) do
				local done = quest.done and quest.done[m.id]
				if not done and m.goal <= ((quest.prog or {})[m.stat] or 0) then
					done = claimCall("Claim", "ภารกิจ " .. tostring(m.text or m.id), "mission", m.id)
					task.wait(0.4)
				end
				allDone = allDone and done == true
			end
			if allDone and not (D().quest or {}).bonus then claimCall("Claim", "โบนัสภารกิจครบ", "bonus"); task.wait(0.4) end
		end
	end
	if e.cMilestone and (c.milestones or c.index) then
		for _, m in ipairs(Meta.Milestones) do
			d = D()
			if not (d.ms and d.ms[m.id]) and m.goal <= Meta.MilestoneProgress(d, m) then
				claimCall("Claim", (m.sec == "index" and "Index " or "Achievement ") .. tostring(m.text or m.id), "milestone", m.id)
				task.wait(0.4)
			end
		end
	end
	d = D()
	if e.cOffline and d.offline then claimCall("Claim", "รางวัลออฟไลน์", "offline"); task.wait(0.4) end
	if e.cGroup and Defs.Group and Defs.Group.id ~= 0 and not d.groupGift and os.clock() >= st.nextGroup then
		-- the server refuses until the account is in the game's group; retry every 30 min, not every tick
		if not claimCall("Claim", "รางวัลกลุ่ม", "group") then st.nextGroup = os.clock() + 1800 end
		task.wait(0.4)
	end
	if e.openGuildBag then
		for _ = 1, 20 do
			if Pets.Eggs(D(), "lootbag") <= 0 then break end
			if not claimCall("Guild", "เปิดถุง Guild Boss", "openbag") then break end
			task.wait(0.6)
		end
	end
	if e.openWbBag then
		for _ = 1, 20 do
			if Pets.Eggs(D(), "wbbag") <= 0 then break end
			if not claimCall("WorldBoss", "เปิดถุง World Boss", "openbag") then break end
			task.wait(0.6)
		end
	end
end

task.spawn(function()
	task.wait(3)
	while alive() do
		if e.claim then
			local ok, err = pcall(claimOnce)
			if not ok then st.claimErr = tostring(err) end
		end
		for _ = 1, 20 do if not alive() then break end task.wait(1) end
	end
end)

-- ------------------------------------------------------------------ auto apply duplicates
local function bossLog(list, line)
	table.insert(list, 1, os.date("%H:%M ") .. line)
	while #list > 6 do table.remove(list) end
end
local dupeBlocked = {}   -- key -> os.clock() until which we skip it (server refused, e.g. max grade)
local function dupeName(key, d)
	local ok, f = pcall(function() return Defs.Form(key, (d.evo or {})[key] == true) end)
	return ok and type(f) == "table" and f.name or key
end
local function applyDupesOnce()
	local d = D()
	local keys = {}
	for key, n in pairs(d.dupes or {}) do
		if (tonumber(n) or 0) > 0 and os.clock() >= (dupeBlocked[key] or 0) then keys[#keys + 1] = key end
	end
	for _, key in ipairs(keys) do
		if not alive() or not e.applyDupe then return end
		local ok, res = pcall(function() return Net.Func("Level"):InvokeServer("dupe", key) end)
		if ok and type(res) == "table" and res.ok then
			-- same bookkeeping the game's own APPLY button does
			d.owned = d.owned or {}
			d.owned[key] = res.stars
			d.dupes = d.dupes or {}
			d.dupes[key] = (tonumber(res.left) or 0) > 0 and res.left or nil
			st.dupeApplied += 1
			bossLog(st.dupeLog, ("%s → +%s"):format(dupeName(key, d), tostring(res.stars)))
			st.dupeStatus = "ใส่ตัวซ้ำแล้ว"
			pcall(function() (UI.RefreshDetail or require(RS.Client.TeamUI).RefreshDetail)() end)   -- the open fighter page redraws (APPLY count / grade badge), like the real button
			task.wait(0.1)
		else
			dupeBlocked[key] = os.clock() + 600
			st.dupeStatus = ("%s ใส่ไม่ได้: %s"):format(dupeName(key, d), tostring(ok and type(res) == "table" and res.msg or res))
		end
	end
end
task.spawn(function()
	task.wait(3)
	while alive() do
		if e.applyDupe then
			local ok, err = pcall(applyDupesOnce)
			if not ok then st.dupeStatus = "Error: " .. tostring(err) end
		end
		task.wait(5)
	end
end)

-- ------------------------------------------------------------------ bosses
local SPECIAL_MODES = {"raid", "dg", "story", "rush", "erush", "gboss", "arena", "duel", "secret"}
local lastState, lastStateAt = nil, 0
local function modeOf(stt)
	if type(stt) ~= "table" then return "?" end
	for _, k in ipairs(SPECIAL_MODES) do if stt[k] then return k end end
	return "wave"
end

local lastOffer = 0
local function onSecretOffer(offer)
	if not e.secret or not alive() or type(offer) ~= "table" or offer.op ~= "offer" then return end
	if os.clock() - lastOffer < 5 then return end
	lastOffer = os.clock()
	if offer.story and not e.secretStory then
		st.sbStatus = "บอสลับมาตอนอยู่ใน Story → ข้าม (ตั้งไว้ไม่ตีใน Story)"
		return
	end
	task.delay(1.2, function()   -- let the game draw the offer first, like a player reading it
		if not e.secret or not alive() then return end
		local ok, res = pcall(function() return Net.Func("Secret"):InvokeServer("fight") end)
		if ok and type(res) == "table" and res.ok then
			st.sbFights += 1
			st.sbStatus = ("กำลังตีบอสลับ (แนะนำ %s)"):format(short(offer.rec))
			pcall(function() UI.CloseAll() end)
		else
			st.sbStatus = "กดตีบอสลับไม่ผ่าน: " .. tostring(ok and type(res) == "table" and res.msg or res)
		end
	end)
end

local function onSecretEnd(r)
	if type(r) ~= "table" then return end
	if r.win then
		st.sbWins += 1
		bossLog(st.sbLog, ("ชนะบอสลับ +%s เพชร%s"):format(short(r.gems), r.item and " + ได้สมบัติ!" or ""))
	else
		st.sbLoses += 1
		bossLog(st.sbLog, "แพ้บอสลับ → กลับ Wave " .. tostring(r.restart or "?"))
	end
	st.sbStatus = r.win and "ชนะล่าสุด" or "แพ้ล่าสุด"
end

-- wrap the game's own secret-boss handlers (they're looked up on the module table at call time). The untouched
-- originals are parked on the module table itself, which outlives our getgenv across re-injects and reloads, so a
-- reload never wraps a wrapper; on unload we put the originals back only if our wrapper is still the one installed.
if SecretUI.__aplOrigOnEvent == nil then SecretUI.__aplOrigOnEvent = SecretUI.OnEvent end
if SecretUI.__aplOrigOnEnd == nil then SecretUI.__aplOrigOnEnd = SecretUI.OnEnd end
local origOnEvent, origOnEnd = SecretUI.__aplOrigOnEvent, SecretUI.__aplOrigOnEnd
local function wrapOnEvent(a1, ...)
	local r = table.pack(origOnEvent(a1, ...))
	if alive() then task.spawn(onSecretOffer, a1) end
	return table.unpack(r, 1, r.n)
end
local function wrapOnEnd(a1, ...)
	local r = table.pack(origOnEnd(a1, ...))
	if alive() then pcall(onSecretEnd, a1) end
	return table.unpack(r, 1, r.n)
end
SecretUI.OnEvent, SecretUI.OnEnd = wrapOnEvent, wrapOnEnd

local battleConn
pcall(function() battleConn = Net.Event("Battle").OnClientEvent:Connect(function(kind, data)
	if kind == "state" and type(data) == "table" then
		lastState, lastStateAt = data, os.clock()
		st.mode = modeOf(data)
	end
end) end)

-- st.mode only changes on a Battle "state" push; after leaving a raid party the game can sit in the lobby without
-- one, so a stale "raid" with no party counts as the normal wave lobby.
-- so ask each mode's own UI module first (they all expose an "in fight" check); right after a reload st.mode is "-".
local IN_MODE = {}
for mode, spec in pairs({raid = {"RaidUI", "InRaid"}, dg = {"DungeonUI", "InFight"}, story = {"StoryUI", "InStory"},
	rush = {"BossRushUI", "InRush"}, erush = {"ElemRushUI", "InFight"}, arena = {"ArenaUI", "InArena"},
	duel = {"DuelUI", "InDuel"}, secret = {"SecretUI", "InFight"}, speed = {"SpeedUI", "InRun"}}) do
	local m = RS.Client:FindFirstChild(spec[1])
	local ok, mod = pcall(function() return m and require(m) end)
	if ok and type(mod) == "table" and type(mod[spec[2]]) == "function" then IN_MODE[mode] = mod[spec[2]] end
end
local function curMode()
	for mode, fn in pairs(IN_MODE) do
		local ok, v = pcall(fn)
		if ok and v then return mode end
	end
	if st.mode == "gboss" then return "gboss" end   -- world boss: no client-side check, trust the last state push
	return "wave"
end

-- one fight per spawn: d.wb = {dmg, e = WorldBoss.Epoch of the spawn that damage belongs to}
local function wbFoughtThisSpawn(now_)
	local ep = WorldBoss.Epoch(now_)
	local wb = D().wb
	return e.wbDoneEpoch == ep or (type(wb) == "table" and wb.e == ep and (tonumber(wb.dmg) or 0) > 0)
end
local function wbPending()
	if not e.worldBoss then return false end
	local now_ = Tavern.Now()
	return WorldBoss.Up(now_) and not wbFoughtThisSpawn(now_)
end

local wbBusyUntil, wbFightAt = 0, 0
local function worldBossTick()
	local now_ = Tavern.Now()
	if not WorldBoss.Up(now_) then
		local n = WorldBoss.NextIn(now_)
		st.wbStatus = ("ยังไม่เกิด · มาอีก %d:%02d:%02d"):format(n // 3600, n % 3600 // 60, n % 60)
		return
	end
	if curMode() == "gboss" then st.wbStatus = "กำลังตีบอสโลก"; return end
	if wbFoughtThisSpawn(now_) then
		local n = WorldBoss.NextIn(now_)
		st.wbStatus = ("ตีรอบนี้ไปแล้ว (ดาเมจ %s) · รอบหน้าอีก %d:%02d:%02d"):format(short((D().wb or {}).dmg),
			n // 3600, n % 3600 // 60, n % 60)
		return
	end
	if os.clock() < wbBusyUntil then return end
	local mode = curMode()
	if mode ~= "wave" and mode ~= "-" then
		st.wbStatus = "บอสโลกเกิดอยู่ · รอคุณออกจาก " .. mode .. " ก่อน"
		return
	end
	if os.clock() - wbFightAt < 20 then return end
	local ok, view = pcall(function() return Net.Func("WorldBoss"):InvokeServer("view") end)
	if not ok or type(view) ~= "table" or not view.ok then st.wbStatus = "ดูบอสโลกไม่ได้"; wbBusyUntil = os.clock() + 30; return end
	if view.dead then st.wbStatus = "บอสโลกตายแล้ว · รอรอบหน้า"; wbBusyUntil = os.clock() + 60; return end
	if not view.up then st.wbStatus = "บอสโลกไม่อยู่"; wbBusyUntil = os.clock() + 60; return end
	local ok2, res = pcall(function() return Net.Func("WorldBoss"):InvokeServer("fight") end)
	if ok2 and type(res) == "table" and res.ok then
		st.wbFights += 1
		e.wbDoneEpoch = WorldBoss.Epoch(now_)
		sv()
		wbFightAt = os.clock()
		wbBusyUntil = os.clock() + 25   -- give the fight time to start and the state to change
		st.wbStatus = "กำลังตีบอสโลก (1 รอบต่อการเกิด)"
		pcall(function() UI.CloseAll() end)
	else
		st.wbStatus = "เข้าตีบอสโลกไม่ได้: " .. tostring(ok2 and type(res) == "table" and res.msg or res)
		wbBusyUntil = os.clock() + 60
	end
end

task.spawn(function()
	task.wait(4)
	while alive() do
		if e.worldBoss then
			local ok, err = pcall(worldBossTick)
			if not ok then st.wbStatus = "Error: " .. tostring(err) end
		end
		task.wait(5)
	end
end)

-- ------------------------------------------------------------------ boss rush
local POLICIES = {
	{id = "always", label = "ไปต่อเสมอ (ทันที)"},
	{id = "rec", label = "ไปต่อถ้าพลังทีม ≥ แนะนำ ไม่งั้นเก็บเพชร"},
	{id = "rec70", label = "ไปต่อถ้าพลังทีม ≥ 70% ของแนะนำ"},
	{id = "quit", label = "เก็บเพชรทันทีหลังชนะตัวแรก"},
}
local function rushCall(...)
	local args = table.pack(...)
	local ok, res = pcall(function() return Net.Func("Rush"):InvokeServer(table.unpack(args, 1, args.n)) end)
	if ok and type(res) == "table" then return res end
	return {ok = false, msg = tostring(res)}
end
local rushBusyUntil, rushRetryAt, rushChoiceTok = 0, 0, 0

local function onRushWin(a)
	if not e.rush or type(a) ~= "table" then return end
	rushChoiceTok += 1
	local tok = rushChoiceTok
	local power = 0
	pcall(function() power = Meta.TeamPower(D()) end)
	local rec = tonumber(a.rec) or 0
	local go = e.rushPolicy == "always"
		or (e.rushPolicy == "rec" and power >= rec)
		or (e.rushPolicy == "rec70" and power >= rec * 0.7)
	if not a.nextKey then go = false end
	st.rushGems = tonumber(a.gems) or st.rushGems
	st.rushStatus = ("ชนะตัวที่ %s/%s · กองเพชร %s · ตัวถัดไปแนะนำ %s (เรา %s) → %s"):format(tostring(a.idx), tostring(a.of),
		short(a.gems), short(rec), short(power), go and "ไปต่อ" or "เก็บเพชร")
	task.spawn(function()   -- answer at once; the game's own auto only picks when its 45 s timer runs out
		for try = 1, 5 do
			if tok ~= rushChoiceTok or not alive() or not e.rush then return end
			local r = rushCall(go and "continue" or "quit")
			if r.ok then
				pcall(function() UI.CloseAll() end)
				return
			end
			st.rushStatus = ("เลือกไม่ผ่าน (ครั้งที่ %d): %s"):format(try, tostring(r.msg))
			task.wait(0.3)
		end
	end)
end

local function onRushEnd(a)
	if type(a) ~= "table" then return end
	rushChoiceTok += 1
	local res = a.result or "?"
	local txt = res == "clear" and "เคลียร์ครบ!" or res == "quit" and "เก็บเพชรออกมา" or "แพ้"
	bossLog(st.rushLog, ("Boss Rush %s · ชนะ %s/%s"):format(txt, tostring(a.reached or "?"), tostring(a.of or "?")))
	if res == "clear" then st.rushClears += 1 end
	if res ~= "clear" then rushRetryAt = os.clock() + 300 end   -- don't hammer a rush we just lost/banked
	st.rushStatus = "จบรอบ: " .. txt
	if not e.rush then return end
	task.delay(1, function()
		if not alive() then return end
		local r = rushCall("leave")
		if r.ok then pcall(function() UI.CloseAll() end) end
	end)
end

if BossRushUI.__aplOrigOnWin == nil then BossRushUI.__aplOrigOnWin = BossRushUI.OnWin end
if BossRushUI.__aplOrigOnEnd == nil then BossRushUI.__aplOrigOnEnd = BossRushUI.OnEnd end
local origRushWin, origRushEnd = BossRushUI.__aplOrigOnWin, BossRushUI.__aplOrigOnEnd
local function wrapRushWin(a1, ...)
	local r = table.pack(origRushWin(a1, ...))
	if alive() then pcall(onRushWin, a1) end
	return table.unpack(r, 1, r.n)
end
local function wrapRushEnd(a1, ...)
	local r = table.pack(origRushEnd(a1, ...))
	if alive() then pcall(onRushEnd, a1) end
	return table.unpack(r, 1, r.n)
end
BossRushUI.OnWin, BossRushUI.OnEnd = wrapRushWin, wrapRushEnd

local function bagFull(d)
	local gearN = 0
	for _ in pairs(d.gear or {}) do gearN += 1 end
	return gearN >= Meta.BagCap(d), gearN
end
local function rushReady()
	if not e.rush then return false end
	local d = D()
	return BossRush.RestLeft(d.rushClearAt, serverNow()) <= 0 and os.clock() >= rushRetryAt and not bagFull(d)
end

local function rushTick()
	local d = D()
	local rest = BossRush.RestLeft(d.rushClearAt, serverNow())
	if rest > 0 then
		local n = math.ceil(rest)
		st.rushStatus = ("บอสพักอยู่ · กลับมาอีก %d:%02d"):format(n // 60, n % 60)
		return
	end
	if curMode() == "rush" then return end
	if os.clock() < rushBusyUntil then return end
	if wbPending() then st.rushStatus = "Boss Rush พร้อม · ตีบอสโลกก่อน (อยู่แค่ 1 ชม.)"; return end
	if os.clock() < rushRetryAt then
		st.rushStatus = ("เพิ่งจบรอบ (ไม่ครบ) · เริ่มใหม่อีก %d วิ"):format(math.ceil(rushRetryAt - os.clock()))
		return
	end
	if curMode() ~= "wave" and curMode() ~= "-" then
		st.rushStatus = "Boss Rush พร้อม · รอคุณออกจาก " .. curMode() .. " ก่อน"
		return
	end
	local gearN = 0
	for _ in pairs(d.gear or {}) do gearN += 1 end
	if gearN >= Meta.BagCap(d) then
		st.rushStatus = ("กระเป๋าของเต็ม (%d/%d) · ไม่เริ่ม Boss Rush"):format(gearN, Meta.BagCap(d))
		rushBusyUntil = os.clock() + 60
		return
	end
	local r = rushCall("start", e.rushId)
	rushBusyUntil = os.clock() + 20
	if r.ok then
		st.rushRuns += 1
		st.rushStatus = "เริ่ม Boss Rush แล้ว"
		pcall(function() UI.CloseAll() end)
	else
		st.rushStatus = "เริ่มไม่ได้: " .. tostring(r.msg)
		rushBusyUntil = os.clock() + 60
	end
end

task.spawn(function()
	task.wait(6)
	while alive() do
		if e.rush then
			local ok, err = pcall(rushTick)
			if not ok then st.rushStatus = "Error: " .. tostring(err) end
		end
		task.wait(5)
	end
end)

-- ------------------------------------------------------------------ raid detour
-- Raid on AUTO restarts itself after every result, so the lobby never comes and Boss Rush / World Boss wait forever.
-- When either is ready: switch AUTO RAID off (same Setting the STOP AUTO button sends), let the running fight end,
-- BACK + LEAVE the party, let the rush/world-boss ticks above do their thing, then rebuild the same raid
-- (Net.Func("Raid") "create", diff, bossKey -> "start") and switch AUTO RAID back on.
local detour = {phase = "idle", at = 0, ended = 0}
-- the raid to come back to is saved, so a reload / rejoin mid-detour still returns to it
if type(e.raidResume) == "table" and e.raidResume.boss then
	detour.diff, detour.boss, detour.why = e.raidResume.diff, e.raidResume.boss, e.raidResume.why or "บอส"
	detour.phase, detour.at = "boss", os.clock()
end
local function raidCall(...)
	local args = table.pack(...)
	local ok, res = pcall(function() return Net.Func("Raid"):InvokeServer(table.unpack(args, 1, args.n)) end)
	if ok and type(res) == "table" then return res end
	return {ok = false, msg = tostring(res)}
end
-- same order as the game's own AUTO RAID button: predict it in PlayerData (older builds: write the field), then send
local function setRaidAuto(v)
	local ok = pcall(function()
		require(RS.Client.PlayerData).Predict(require(RS.Shared.Ops.Settings).SetRaidAuto, {isOn = v == true})
	end)
	if not ok then pcall(function() D().raidAuto = v end) end
	pcall(function() Net.Event("Setting"):FireServer("raidAuto", v) end)
end
local function detourSay(txt, log)
	st.detourStatus = txt
	if log then bossLog(st.detourLog, txt) end
end
local function inRaid() local ok, v = pcall(RaidUI.InRaid); return ok and v end
local function diffName(dv) local ok, n = pcall(function() return RaidMod.Diff(dv).name end); return ok and n or tostring(dv) end
local function raidParty() local ok, p = pcall(RaidUI.Party); return ok and type(p) == "table" and p or nil end
local function detourOn(name) return type(e.detourFor) == "table" and table.find(e.detourFor, name) ~= nil end
local function detourWhy()
	-- each check on its own: one that breaks after a game update must not take Auto Raid down with it
	local okW, w = pcall(function() return detourOn("บอสโลก") and wbPending() end)
	if okW and w then return "บอสโลก" end
	local okR, rr = pcall(function() return detourOn("Boss Rush") and rushReady() end)
	if okR and rr then return "Boss Rush" end
end
-- the raid to (re)build: picked boss/difficulty in the menu, else the room we left, else the last room we led
-- Raid.List = the bosses the game offers right now (rotates; Raid.Bosses still holds the old ones)
local function raidOpen(k) return k ~= nil and (type(RaidMod.List) ~= "table" or table.find(RaidMod.List, k) ~= nil) end
local function raidTarget(fromBoss, fromDiff)
	local last = type(e.lastRaid) == "table" and e.lastRaid or {}
	local boss = raidOpen(e.raidRetBoss) and e.raidRetBoss
		or raidOpen(fromBoss) and fromBoss
		or raidOpen(last.boss) and last.boss
		or type(RaidMod.List) == "table" and RaidMod.List[1] or nil
	local diff = (tonumber(e.raidRetDiff) or 0) > 0 and tonumber(e.raidRetDiff) or fromDiff or last.diff or 1
	return boss, diff
end
local function bossName(k) local b = k and RaidMod.Bosses[k]; return b and b.name or tostring(k) end

if RaidUI.__aplOrigOnEnd == nil then RaidUI.__aplOrigOnEnd = RaidUI.OnEnd end
local origRaidEnd = RaidUI.__aplOrigOnEnd
-- Get into a raid from the lobby: "create" then "start". A "start" that gets refused leaves us sitting in our own
-- room, where every further "create" answers "You are already in a party" -- so an existing room is started again
-- (or left, when it's for another boss), never created twice. Returns true, or false + the server's reason.
local function soloRoom(p)
	return p ~= nil and p.leader == plr.UserId and type(p.members) == "table" and #p.members == 1
end
local function openRaid(diff, boss, tries)
	local why = "?"
	for i = 1, tries or 4 do
		if not alive() then return false, "หยุดแล้ว" end
		if inRaid() then return true end
		local c = raidCall("create", diff, boss)
		local already = not c.ok and tostring(c.msg):lower():find("already in a party", 1, true) ~= nil
		if already then
			local p = raidParty()
			if p and not soloRoom(p) then return false, "อยู่ในห้องกับคนอื่น" end
			if i >= 3 or (p and (p.boss ~= boss or p.diff ~= diff)) then   -- wrong room, or it won't start: rebuild it
				raidCall("leave")
				task.wait(0.4)
				c = raidCall("create", diff, boss)
				already = false
			end
		end
		if c.ok or already then
			for _ = 1, 3 do
				local s = raidCall("start")
				if s.ok then
					local t0 = os.clock()
					while not inRaid() and os.clock() - t0 < 3 do task.wait(0.05) end
					if inRaid() then return true end
				else
					why = "กดเริ่มไม่ผ่าน: " .. tostring(s.msg)
				end
				task.wait(0.4)
				if inRaid() then return true end
			end
		else
			why = tostring(c.msg)
		end
		task.wait(0.5)
	end
	return false, why
end

-- AUTO RAID counts 5 s on the result before the next round, and "start" is refused meanwhile ("Already starting").
-- LEAVE + the same room again + START (the buttons, back to back) takes ~0.2 s. Only alone in the room: leaving as
-- the leader closes it for everyone else. Stays out of the way when a boss detour is due.
local function skipRaidWait(stuck)
	if not e.raidDetour or not (e.raidSkipWait or stuck) or detour.phase ~= "idle" or detour.skipping then return end
	local party = raidParty()
	if not soloRoom(party) or not party.boss then return end
	if D().raidAuto ~= true or detourWhy() then return end
	local diff, boss = party.diff, party.boss
	detour.skipping = true
	local okS, errS = pcall(function()
		if not raidCall("back").ok then return end   -- still in the room: the game's own countdown carries on
		local t0 = os.clock()
		while inRaid() and os.clock() - t0 < 1 do task.wait() end   -- the room closing reaches us a moment later
		local started, whyNot = openRaid(diff, boss)
		if started then
			st.raidSkips += 1
		else   -- left but couldn't get back in: the join loop keeps at it
			detourSay("ลงต่อทันทีไม่ผ่าน (" .. tostring(whyNot) .. ") → ลองเข้าใหม่", true)
			detour.diff, detour.boss, detour.why, detour.phase = diff, boss, "ลง Raid ต่อ", "resume"
		end
	end)
	detour.skipping = nil
	if not okS then st.detourStatus = "ข้ามเวลารอไม่ได้: " .. tostring(errS) end
end
local function wrapRaidEnd(a1, ...)
	local r = table.pack(origRaidEnd(a1, ...))
	if alive() and type(a1) == "table" then
		if os.clock() - detour.ended > 2 then   -- a late auto switch redraws the same result
			st.raidRuns += 1
			if a1.result == "win" then st.raidWins += 1 end
		end
		detour.ended = os.clock(); detour.autoIn = a1.autoIn
		if a1.autoIn then task.spawn(skipRaidWait) end
	end
	return table.unpack(r, 1, r.n)
end
RaidUI.OnEnd = wrapRaidEnd
-- a fight starting = the result screen is gone
if RaidUI.__aplOrigOnState == nil then RaidUI.__aplOrigOnState = RaidUI.OnState end
local origRaidState = RaidUI.__aplOrigOnState
local function wrapRaidState(...)
	if alive() then detour.ended = 0 end
	return origRaidState(...)
end
RaidUI.OnState = wrapRaidState

local function detourTick()
	local clock = os.clock()
	if detour.skipping then return end   -- between rooms for a moment, not in the lobby
	if detour.phase == "idle" then
		if not inRaid() then
			detour.inSince = nil
			local m = curMode()
			local okB, bossNext = pcall(function() return wbPending() or rushReady() end)
			if not e.raidDetour or m ~= "wave" or (okB and bossNext) then detour.lobbySince = nil; return end
			detour.lobbySince = detour.lobbySince or (detour.joinNow and clock - 1e6) or clock
			detour.joinNow = nil
			local room = raidParty()
			if room and not soloRoom(room) then
				detour.lobbySince = nil
				detourSay("อยู่ในห้อง Raid กับคนอื่น · รอหัวห้องกดเริ่ม")
				return
			end
			local left = (tonumber(e.raidJoinDelay) or 60) - (clock - detour.lobbySince)
			if left > 0 then detourSay(("อยู่ล็อบบี้ · ลง Raid เองอีก %d วิ"):format(math.ceil(left))); return end
			detour.lobbySince = nil
			detour.boss, detour.diff = nil, nil
			detour.why, detour.phase = "ลง Raid เอง", "resume"
			return
		end
		detour.lobbySince = nil
		local party = raidParty()
		if party and party.leader == plr.UserId and party.boss
			and (type(e.lastRaid) ~= "table" or e.lastRaid.boss ~= party.boss or e.lastRaid.diff ~= party.diff) then
			e.lastRaid = {boss = party.boss, diff = party.diff}
			sv()
		end
		if not e.raidDetour then detourSay("ลง Raid ตามปกติ (ปิดการพักไว้)"); return end
		if not party or party.leader ~= plr.UserId then detourSay("อยู่ใน Raid ของคนอื่น · ไม่พาออก"); return end
		local why = detourWhy()
		if not why then
			-- result still up long after its countdown: the next round never came
			if detour.ended > 0 and clock - detour.ended > 12 and D().raidAuto == true and soloRoom(party) then
				detourSay("หน้าสรุปค้าง → เปิดรอบใหม่เอง", true)
				detour.ended = 0
				skipRaidWait(true)
				return
			end
			detourSay("ลง Raid ตามปกติ")
			return
		end
		detour.diff, detour.boss = party.diff, party.boss
		detour.why, detour.phase, detour.at = why, "stopping", clock
		-- detour.ended stays as it is: > 0 = the result is on screen right now, so leave from it (AUTO off = no next round)
		e.raidResume = {diff = party.diff, boss = party.boss, why = why}
		sv()
		setRaidAuto(false)
		detourSay(("%s พร้อม → ปิด Auto Raid รอจบรอบนี้"):format(why), true)
	elseif detour.phase == "stopping" then
		if not inRaid() then detour.phase, detour.at = "boss", clock; return end
		if detour.ended > 0 and clock - detour.ended > 1.5 then
			if detour.autoIn then setRaidAuto(false) end   -- the result still counted down: press STOP AUTO again
			raidCall("back")
			task.wait(1)
			raidCall("leave")
			pcall(RaidUI.Exit)
			pcall(function() UI.CloseAll() end)
			detour.phase, detour.at = "leaving", clock
			detourSay("Raid จบรอบ → ออกจากห้อง Raid")
		else
			local party = raidParty()
			detourSay(("รอ Raid รอบนี้จบ (%s) แล้วไป %s"):format(tostring(party and party.state or "?"), detour.why))
		end
	elseif detour.phase == "leaving" then
		if not inRaid() then
			detour.phase, detour.at = "boss", clock
			detourSay("ออกจาก Raid แล้ว → ไป " .. detour.why, true)
		elseif clock - detour.at > 8 then
			raidCall("leave")
			pcall(RaidUI.Exit)
			detour.at = clock
		end
	elseif detour.phase == "boss" then
		local m = curMode()
		local busy = m == "rush" or m == "gboss"
		if busy then detour.at = clock; detourSay("กำลังตี " .. (m == "rush" and "Boss Rush" or "บอสโลก")); return end
		if detourWhy() then
			if clock - detour.at > 180 then   -- ready but nothing started for 3 min: don't strand the raid
				detourSay("รอเริ่มบอสนานเกิน 3 นาที → กลับ Raid", true)
				detour.phase = "resume"
			else
				detourSay("รอเริ่ม " .. tostring(detourWhy()))
			end
			return
		end
		if clock - detour.at > 8 then detour.phase = "resume" end
	elseif detour.phase == "resume" then
		if not e.raidDetour then   -- Auto Raid switched off meanwhile
			detour.phase = "idle"
			e.raidResume = nil
			sv()
			detourSay("ปิด Auto Raid อยู่")
			return
		end
		if inRaid() then
			detour.phase = "idle"
			e.raidResume = nil
			sv()
			setRaidAuto(true)
			return
		end
		local boss, diff = raidTarget(detour.boss, detour.diff)
		if not boss then
			detour.phase = "idle"
			e.raidResume = nil
			sv()
			detourSay("ไม่รู้ว่าจะลง Raid ห้องไหน · เลือกบอสในเมนู (กลับไปลง Raid)", true)
			return
		end
		local okIn, whyNot = openRaid(diff, boss, 2)
		if okIn then
			setRaidAuto(true)
			detour.phase = "idle"
			e.raidResume = nil
			sv()
			detourSay(("ลง Raid แล้ว (%s · %s)"):format(bossName(boss), diffName(diff)), true)
			pcall(function() UI.CloseAll() end)
		else
			detourSay("เข้า Raid ยังไม่ได้: " .. tostring(whyNot) .. " · ลองใหม่อีก 5 วิ")
			task.wait(5)
		end
	end
end

task.spawn(function()
	task.wait(8)
	while alive() do
		local ok, err = pcall(detourTick)
		if not ok then st.detourStatus = "Error: " .. tostring(err) end
		task.wait(1)
	end
end)

task.spawn(function()
	while alive() do task.wait(1) end
	if RaidUI.OnEnd == wrapRaidEnd then RaidUI.OnEnd = origRaidEnd end
	if RaidUI.OnState == wrapRaidState then RaidUI.OnState = origRaidState end
	if battleConn then pcall(function() battleConn:Disconnect() end) end
	if SecretUI.OnEvent == wrapOnEvent then SecretUI.OnEvent = origOnEvent end
	if SecretUI.OnEnd == wrapOnEnd then SecretUI.OnEnd = origOnEnd end
	if BossRushUI.OnWin == wrapRushWin then BossRushUI.OnWin = origRushWin end
	if BossRushUI.OnEnd == wrapRushEnd then BossRushUI.OnEnd = origRushEnd end
end)

-- anti-AFK (Roblox kicks idle players after 20 min) + auto reconnect
restoreCaps()
local VirtualUser = game:GetService("VirtualUser")
-- connections wrapped in pcall: some executor threads lack the capability to connect these signals, and an error
-- here used to abort the whole script before the window was built
local idleConn, errConn
pcall(function() idleConn = plr.Idled:Connect(function()
	if not alive() or not e.antiAfk then return end
	pcall(function() VirtualUser:CaptureController(); VirtualUser:ClickButton2(Vector2.new()) end)
	st.wd = "anti-AFK · " .. os.date("%H:%M:%S")
end) end)
-- The game has its own AFK rejoin (PlayerScripts.Client: Defs.Afk.rejoinAt = 1080 s with no UserInputService
-- input -> "YOU ARE AFK: REJOINING", a server hop every ~18.7 min). VirtualUser does not reach UserInputService;
-- a VirtualInputManager mouse move at the current cursor position does (verified: resets its last-input clock).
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
			if ok then st.wd = "anti-AFK (เมาส์) · " .. os.date("%H:%M:%S") end
		end
	end
end)
local GuiService = game:GetService("GuiService")
local TeleportService = game:GetService("TeleportService")
local rejoining = false
pcall(function() errConn = GuiService.ErrorMessageChanged:Connect(function()
	task.defer(function()
		if rejoining or not e.reconnect or not alive() then return end
		local ok, code = pcall(function() return GuiService:GetErrorCode().Value end)
		if not ok or type(code) ~= "number" or code < 256 or code >= 512 or code == 273 or code == 274 then return end
		rejoining = true
		st.wd = ("หลุด (code %d) → เข้าเกมใหม่ · %s"):format(code, os.date("%H:%M:%S"))
		task.wait(5)
		for _ = 1, 20 do
			if not e.reconnect or not alive() then break end
			pcall(function() TeleportService:Teleport(game.PlaceId, plr) end)
			task.wait(15)
		end
		rejoining = false
	end)
end) end)
if not idleConn then st.wd = "Anti-AFK ใช้ไม่ได้ใน executor นี้" end
if not errConn then st.wd = st.wd .. " · Auto Reconnect ใช้ไม่ได้ใน executor นี้" end
task.spawn(function()
	while alive() do task.wait(1) end
	for _, c in ipairs({idleConn, errConn}) do if c then pcall(function() c:Disconnect() end) end end
end)

-- ---------------------------------------------------------------------- UI
restoreCaps()
local okL, Lib = pcall(function()
	return loadstring(game:HttpGet("https://github.com/biggaboy212/Maclib/releases/latest/download/maclib.txt"))()
end)
if not okL or not Lib then warn("[APL] MacLib failed: " .. tostring(Lib)) return end
if not alive() then return end
local Win = Lib:Window({Title = "Anime Pixel Legends", Subtitle = "Auto Summon", DragStyle = 1, ShowUserInfo = true, AcrylicBlur = false})
getgenv().__APLW = Win
local TG = Win:TabGroup()
local Tabs = {
	Summon = TG:Tab({Name = "Summon", Image = "rbxassetid://10723346959"}),
	Claim = TG:Tab({Name = "Auto Claim", Image = "rbxassetid://10709769841"}),
	Boss = TG:Tab({Name = "Boss", Image = "rbxassetid://10723346959"}),
	Settings = TG:Tab({Name = "Settings", Image = "rbxassetid://10734950309"}),
}
-- MacLib: a single-select Default is the option's INDEX (it compares Default == i), a multi-select Default is a list of labels
local function setText(lbl, txt) restoreCaps(); lbl:UpdateName(txt) end
local function firstPick(v)
	if type(v) == "string" then return v end
	for k, on in pairs(type(v) == "table" and v or {}) do
		if type(k) == "number" and type(on) == "string" then return on end
		if on == true then return k end
	end
end
local function picked(v)
	local out = {}
	for k, on in pairs(type(v) == "table" and v or {}) do
		local label = type(k) == "number" and on or (on and k)
		if type(label) == "string" then out[#out + 1] = label end
	end
	return out
end

local L = Tabs.Summon:Section({Side = "Left"})
L:Header({Text = "Auto Summon"})
stopUI = L:Toggle({Name = "Auto Summon (เปิด = เริ่มสุ่มตามที่ตั้งไว้)", Default = false, Callback = function(v)
	if v and not e.on then
		st.presses = 0
		st.status = "เริ่มสุ่ม"
	elseif not v and e.on then
		st.status = "ปิดเอง"
	end
	e.on = v
	sv()
end}, "APLOn")
getgenv().__APLDBG.onToggle = stopUI

local bOpts, bByLabel, bLabelOf = bannerOptions()
restoreCaps()
if not bLabelOf[e.banner] then e.banner = "standard"; sv() end   -- the saved banner has ended since
L:Dropdown({Name = "1. ตู้ที่จะสุ่ม", Multi = false, Required = true, Options = bOpts,
	Default = table.find(bOpts, bLabelOf[e.banner]) or 1,
	Callback = function(v) local id = bByLabel[firstPick(v)]; if id then e.banner = id; sv() end end}, "APLBanner")

local tOpts, tByLabel, tDef = {}, {}, nil
for _, t in ipairs(Defs.SummonTiers) do
	local label = tierLabel(t)
	tOpts[#tOpts + 1] = label
	tByLabel[label] = t.id
	if t.id == e.tier then tDef = label end
end
restoreCaps()
L:Dropdown({Name = "2. Luck (ระดับตู้)", Multi = false, Required = true, Options = tOpts, Default = table.find(tOpts, tDef) or 1,
	Callback = function(v) local id = tByLabel[firstPick(v)]; if id then e.tier = id; sv() end end}, "APLTier")

local sOpts, sByLabel = {}, {}
for _, s in ipairs(SIZES) do sOpts[#sOpts + 1] = s.label; sByLabel[s.label] = s.id end
L:Dropdown({Name = "3. สุ่มครั้งละ", Multi = false, Required = true, Options = sOpts, Default = table.find(sOpts, sizeOf(e.size).label) or 2,
	Callback = function(v) local id = sByLabel[firstPick(v)]; if id then e.size = id; sv() end end}, "APLSize")

-- Preset dropdowns, not Input/Slider: in this script MacLib's Input and Slider both throw "cannot access 'Instance'
-- (lacking capability Plugin)" while sizing themselves under Real, and the error aborted the rest of the window
-- (the Settings tab came up empty). Dropdowns/toggles/keybinds build fine.
local function presetDropdownIn(sec, name, values, fmt, current, flag, set)
	local opts, byLabel, def = {}, {}, nil
	local list = table.clone(values)
	if not table.find(list, current) then list[#list + 1] = current; table.sort(list) end
	for i, v in ipairs(list) do
		local label = fmt(v)
		opts[i] = label
		byLabel[label] = v
		if v == current then def = i end
	end
	restoreCaps()
	sec:Dropdown({Name = name, Multi = false, Required = true, Options = opts, Default = def or 1,
		Callback = function(v) local n = byLabel[firstPick(v)]; if n then set(n); sv() end end}, flag)
end
local function presetDropdown(...) presetDropdownIn(L, ...) end
presetDropdown("4. จำนวนครั้งที่กด", {0, 1, 3, 5, 10, 20, 30, 50, 100, 200, 500, 1000},
	function(v) return v == 0 and "ไม่จำกัด" or (tostring(v) .. " ครั้ง") end,
	e.maxRolls, "APLMax", function(n) e.maxRolls = n end)
presetDropdown("5. กันเพชรไว้อย่างน้อย", {0, 100000, 250000, 500000, 1000000, 2000000, 3000000, 5000000, 7500000, 10000000, 20000000},
	function(v)
		if v == 0 then return "ไม่กัน (ใช้หมด)" end
		return v >= 1e6 and (tostring(v / 1e6) .. "M เพชร") or (tostring(v / 1e3) .. "K เพชร")
	end,
	e.keepGems, "APLKeep", function(n) e.keepGems = n end)
L:Toggle({Name = "เพชรไม่พอ → รอเพชรแล้วสุ่มต่อเอง (ไม่ปิด)", Default = e.waitGems, Callback = function(v) e.waitGems = v; sv() end}, "APLWaitGems")

L:Header({Text = "หยุดเองเมื่อ"})
local rDef = {}
for _, r in ipairs(e.stopOn) do rDef[#rDef + 1] = r end
L:Dropdown({Name = "ได้ระดับนี้ (เลือกได้หลายอัน)", Multi = true, Required = false, Options = {"Legendary", "Mythic", "Secret", "Divine"}, Default = rDef,
	Callback = function(v) e.stopOn = picked(v); sv() end}, "APLStopOn")
L:Toggle({Name = "ได้ตัวละครใหม่ที่ยังไม่มี", Default = e.stopNew, Callback = function(v) e.stopNew = v; sv() end}, "APLStopNew")

L:Header({Text = "ฟรี"})
L:Toggle({Name = "Auto Free x10 (เคลมสุ่มฟรีรายวันเอง)", Default = e.freeDaily, Callback = function(v) e.freeDaily = v; sv() end}, "APLFree")
L:Label({Text = "สุ่มตรงกับเซิร์ฟเวอร์ ไม่เล่นแอนิเมชัน · ตัวละครเข้าบัญชีทันที\nตัวซ้ำเกินเกรดสูงสุด เกมขายคืนเป็นเพชรเอง (เหมือนกดเอง)"})

local R = Tabs.Summon:Section({Side = "Right"})
R:Header({Text = "สถานะ"})
local stLbl = R:Label({Text = "-"})
R:Header({Text = "ได้อะไรบ้าง"})
local rarLbl = R:Label({Text = "-"})
R:Header({Text = "Legendary ขึ้นไป / ตัวใหม่ ล่าสุด"})
local noteLbl = R:Label({Text = "-"})
R:Button({Name = "ล้างสถิติ", Callback = function()
	st.pulls, st.spent, st.refund, st.newCount, st.free, st.presses = 0, 0, 0, 0, 0, 0
	st.byRarity, st.notable = {}, {}
end})

local CL = Tabs.Claim:Section({Side = "Left"})
CL:Header({Text = "Auto Claim (เช็กทุก 20 วิ)"})
CL:Toggle({Name = "Auto Claim (เปิด/ปิดทั้งหมด)", Default = e.claim, Callback = function(v) e.claim = v; sv() end}, "APLClaim")
CL:Toggle({Name = "รางวัลรายวัน (Daily)", Default = e.cDaily, Callback = function(v) e.cDaily = v; sv() end}, "APLcDaily")
CL:Toggle({Name = "ภารกิจรายวัน + โบนัสทำครบ", Default = e.cMission, Callback = function(v) e.cMission = v; sv() end}, "APLcMission")
CL:Toggle({Name = "Achievement + รางวัลสะสม Index", Default = e.cMilestone, Callback = function(v) e.cMilestone = v; sv() end}, "APLcMilestone")
CL:Toggle({Name = "รางวัลออฟไลน์ (เพชรตอนกลับมา)", Default = e.cOffline, Callback = function(v) e.cOffline = v; sv() end}, "APLcOffline")
CL:Toggle({Name = "รางวัลเข้ากลุ่ม (Paid Gems)", Default = e.cGroup, Callback = function(v) e.cGroup = v; sv() end}, "APLcGroup")
CL:Header({Text = "ตัวละครซ้ำ"})
CL:Toggle({Name = "Auto Apply ตัวซ้ำ (APPLY +1 Grade ให้ทุกตัวเอง)", Default = e.applyDupe, Callback = function(v) e.applyDupe = v; sv() end}, "APLApplyDupe")
CL:Header({Text = "เปิดถุง (ถุงเทรดได้ ปิดไว้ก่อน)"})
CL:Toggle({Name = "เปิดถุง Guild Boss เอง", Default = e.openGuildBag, Callback = function(v) e.openGuildBag = v; sv() end}, "APLGuildBag")
CL:Toggle({Name = "เปิดถุง World Boss เอง", Default = e.openWbBag, Callback = function(v) e.openWbBag = v; sv() end}, "APLWbBag")
CL:Button({Name = "เคลมตอนนี้เลย", Callback = function() task.spawn(function() pcall(claimOnce) end) end})

local CR = Tabs.Claim:Section({Side = "Right"})
CR:Header({Text = "สถานะ"})
local claimLbl = CR:Label({Text = "-"})
CR:Header({Text = "เคลมล่าสุด"})
local claimLogLbl = CR:Label({Text = "-"})
CR:Header({Text = "ตัวซ้ำ"})
local dupeLbl = CR:Label({Text = "-"})

local BL = Tabs.Boss:Section({Side = "Left"})
BL:Header({Text = "Secret Boss"})
BL:Toggle({Name = "Auto Fight Secret Boss (โผล่มา → กด FIGHT ให้เอง)", Default = e.secret, Callback = function(v) e.secret = v; sv() end}, "APLSecret")
BL:Toggle({Name = "└ ตีด้วยตอนอยู่ในด่าน Story", Default = e.secretStory, Callback = function(v) e.secretStory = v; sv() end}, "APLSecretStory")
BL:Label({Text = "บอสลับปรับพลังตามทีมเรา (แนะนำ = พลังเรา x1.05) ตีหนักทุกเลเวล\nแพ้ = กลับล็อบบี้เริ่ม Wave 1 ใหม่ (Best Wave ไม่หาย) · ใน Story แพ้ = หลุดออกจากด่าน\nชนะ = 500 เพชร + มีลุ้นของ Secret"})
BL:Header({Text = "World Boss"})
BL:Toggle({Name = "Auto World Boss (เกิด → เข้าไปตี 1 รอบต่อการเกิด)", Default = e.worldBoss, Callback = function(v) e.worldBoss = v; sv() end}, "APLWorldBoss")
BL:Label({Text = "บอสโลกเกิดทุก 6 ชม. อยู่ 1 ชม. · ตีรอบเดียวต่อการเกิด เก็บดาเมจรอบนั้นไว้\nถ้าอยู่ใน Dungeon / Story อยู่ จะรอให้ออกก่อน ไม่ดึงออกกลางทาง"})
BL:Header({Text = "Raid"})
BL:Toggle({Name = "Auto Raid (ลง Raid เอง + พักไปตีบอสแล้วกลับมา)", Default = e.raidDetour, Callback = function(v)
	if v and not e.raidDetour then detour.joinNow = true end   -- switched on in the lobby: go now, don't wait out the delay
	e.raidDetour = v; sv()
end}, "APLRaidDetour")
do
	local fDef = {}
	for _, n in ipairs(type(e.detourFor) == "table" and e.detourFor or {}) do fDef[#fDef + 1] = n end
	restoreCaps()
	BL:Dropdown({Name = "└ พักไปตี (เลือกได้หลายอัน)", Multi = true, Required = false, Options = {"Boss Rush", "บอสโลก"}, Default = fDef,
		Callback = function(v) e.detourFor = picked(v); sv() end}, "APLDetourFor")

	local bOpts, bKeyOf, bCur = {"ห้องเดิม (ห้องที่ลงอยู่)"}, {}, 1
	bKeyOf[bOpts[1]] = "same"
	for _, k in ipairs(type(RaidMod.List) == "table" and RaidMod.List or {}) do
		bOpts[#bOpts + 1] = bossName(k); bKeyOf[bossName(k)] = k
		if k == e.raidRetBoss then bCur = #bOpts end
	end
	restoreCaps()
	BL:Dropdown({Name = "└ กลับไปลง Raid บอส", Options = bOpts, Default = bCur, Callback = function(v)
		local k = bKeyOf[firstPick(v)]; if k then e.raidRetBoss = k; sv() end
	end}, "APLRaidRetBoss")

	local dOpts, dCur = {"ความยากเดิม"}, 1
	for i, d in ipairs(RaidMod.Diffs) do
		dOpts[#dOpts + 1] = tostring(type(d) == "table" and d.name or d)
		if i == tonumber(e.raidRetDiff) then dCur = i + 1 end
	end
	restoreCaps()
	BL:Dropdown({Name = "└ ความยาก", Options = dOpts, Default = dCur, Callback = function(v)
		local i = table.find(dOpts, firstPick(v)); if i then e.raidRetDiff = i - 1; sv() end
	end}, "APLRaidRetDiff")
end
BL:Toggle({Name = "└ จบรอบแล้วลงต่อทันที (ไม่รอนับ 5 วิ)", Default = e.raidSkipWait, Callback = function(v) e.raidSkipWait = v; sv() end}, "APLRaidSkipWait")
presetDropdownIn(BL, "└ หลุด/อยู่ล็อบบี้ → รอก่อนลงใหม่", {15, 30, 60, 120, 300, 600}, function(v)
	return v >= 60 and (tostring(v // 60) .. " นาที") or (tostring(v) .. " วิ")
end, e.raidJoinDelay, "APLRaidJoinDelay", function(n) e.raidJoinDelay = n end)
BL:Label({Text = "เปิดตอนอยู่ล็อบบี้ → สร้างห้อง Raid ตามที่เลือก + เปิด Auto ลงเลย\nบอสที่เลือกพร้อม → ปิด Auto Raid รอรอบนี้จบ\nออกไปตีบอส (บอสโลกก่อน) แล้วสร้างห้อง Raid ตามที่เลือก + เปิด Auto ให้\n\"ห้องเดิม\" = ห้องที่ลงอยู่ก่อนพัก (ถ้าไม่มี ใช้ห้องล่าสุดที่เราเป็นหัวห้อง)\nรายชื่อบอส = บอสที่เกมเปิดให้ลงตอนนี้ (หมุนเวียนตามอัปเดต)\nลงต่อทันที = ใช้ตอนลงคนเดียว · มีคนอื่นในห้องจะรอนับตามเกม (ออกแล้วห้องแตก)\nพาออกได้เฉพาะตอนเราเป็นหัวห้อง Raid · อยู่ Story / Dungeon / Boss Rush อยู่ จะรอให้จบก่อน"})
BL:Header({Text = "Boss Rush"})
BL:Toggle({Name = "Auto Boss Rush (พร้อม → กด START เอง)", Default = e.rush, Callback = function(v) e.rush = v; sv() end}, "APLRush")
do
	local rOpts, rIdOf, cur = {}, {}, 1
	for i, r in ipairs(BossRush.Rushes) do rOpts[i] = r.name; rIdOf[r.name] = r.id; if r.id == e.rushId then cur = i end end
	restoreCaps()
	BL:Dropdown({Name = "Rush ที่จะตี", Options = rOpts, Default = cur, Callback = function(v)
		local id = rIdOf[firstPick(v)]; if id then e.rushId = id; sv() end
	end}, "APLRushId")
	local pOpts, pIdOf, pcur = {}, {}, 1
	for i, p in ipairs(POLICIES) do pOpts[i] = p.label; pIdOf[p.label] = p.id; if p.id == e.rushPolicy then pcur = i end end
	restoreCaps()
	BL:Dropdown({Name = "ชนะแต่ละตัวแล้ว", Options = pOpts, Default = pcur, Callback = function(v)
		local id = pIdOf[firstPick(v)]; if id then e.rushPolicy = id; sv() end
	end}, "APLRushPolicy")
end
BL:Label({Text = "เคลียร์ครบ 10 ตัว = บอสพัก 1 ชม. (ได้ไข่ Beast) · เก็บเพชรออก = ได้เพชรครบ\nแพ้ = เหลือเพชร 50% ของกอง · ไม่ครบรอบ สคริปต์รอ 5 นาทีแล้วเริ่มใหม่\nไม่เริ่มถ้ากระเป๋าของเต็ม / คุณอยู่ในโหมดอื่นอยู่"})

local BR = Tabs.Boss:Section({Side = "Right"})
BR:Header({Text = "สถานะ"})
local bossLbl = BR:Label({Text = "-"})
BR:Header({Text = "บอสลับล่าสุด"})
local sbLogLbl = BR:Label({Text = "-"})
BR:Header({Text = "Boss Rush ล่าสุด"})
local rushLogLbl = BR:Label({Text = "-"})
BR:Header({Text = "Raid ↔ บอส ล่าสุด"})
local detourLogLbl = BR:Label({Text = "-"})

local S = Tabs.Settings:Section({Side = "Left"})
S:Keybind({Name = "เปิด/ปิด UI", Blacklist = false, Default = Enum.KeyCode.RightShift,
	Callback = function() pcall(function() Win:SetState(not Win:GetState()) end) end}, "APLToggleUI")
S:Header({Text = "กันหลุด"})
S:Toggle({Name = "Anti-AFK (Roblox เตะคนยืนนิ่ง 20 นาที)", Default = e.antiAfk, Callback = function(v) e.antiAfk = v; sv() end}, "APLAntiAfk")
S:Toggle({Name = "Auto Reconnect (หลุด / โดนเตะ → เข้าเกมใหม่เอง)", Default = e.reconnect, Callback = function(v) e.reconnect = v; sv() end}, "APLReconnect")
local wdLbl = S:Label({Text = "-"})
S:Label({Text = "ตั้งค่าเซฟที่: " .. SF})

task.spawn(function()
	while alive() do
		local okUi, errUi = pcall(function()
			local d = D()
			local cost, cur = costNow(d)
			local freeLeft = Defs.FreeLeft(d, now())
			setText(stLbl, table.concat({
				st.status,
				("เพชร %s · Paid Gems %s · ครั้งละ %s %s"):format(short(d.gems), short(d.paidGems), short(cost), cur == "paidGems" and "Paid Gems" or "เพชร"),
				("กดไป %d ครั้ง · สุ่มได้ %d ตัว · ใช้เพชร %s (ได้คืน %s)"):format(st.presses, st.pulls, short(st.spent), short(st.refund)),
				("Free x10: %s · เคลมไป %d"):format(freeLeft > 0 and ("อีก %d:%02d:%02d"):format(freeLeft // 3600, freeLeft % 3600 // 60, freeLeft % 60) or "พร้อมแล้ว", st.free),
				("Pity Mythic: %s · สุ่มรวมทั้งบัญชี %s"):format(tostring((d.pity or {}).mythic or "-"), short(d.rolls)),
				"Error: " .. st.err,
			}, "\n"))
			local parts = {}
			for _, rn in ipairs(RARITY_ORDER) do
				if (st.byRarity[rn] or 0) > 0 then parts[#parts + 1] = ("%s %d"):format(rn, st.byRarity[rn]) end
			end
			setText(rarLbl, (#parts > 0 and table.concat(parts, " · ") or "ยังไม่ได้สุ่ม") .. ("\nตัวใหม่ %d"):format(st.newCount))
			setText(noteLbl, #st.notable > 0 and table.concat(st.notable, "\n") or "-")
			setText(wdLbl, "ล่าสุด: " .. st.wd)
			pcall(function()
				local c = Meta.Claimable(d)
				local q = d.quest or {}
				local doneN = 0
				for _, m in ipairs(Meta.Missions) do if q.done and q.done[m.id] then doneN += 1 end end
				local left = 86400 - math.floor(serverNow()) % 86400
				setText(claimLbl, table.concat({
					("Daily: %s · ภารกิจ %d/%d%s · มีให้เคลม: %s"):format((d.daily or {}).claimed and "เคลมแล้ว" or (c.daily and "พร้อม" or "-"),
						doneN, #Meta.Missions, q.bonus and " (โบนัสแล้ว)" or "",
						(c.daily or c.missions or c.milestones or c.index) and "มี" or "ไม่มี"),
					("ภารกิจใหม่ในอีก %d:%02d · ถุง Guild %d · ถุง World Boss %d"):format(left // 3600, left % 3600 // 60,
						Pets.Eggs(d, "lootbag"), Pets.Eggs(d, "wbbag")),
					("กลุ่ม: %s"):format(d.groupGift and "เคลมแล้ว" or "ยังไม่ได้เคลม (ต้องเข้ากลุ่มเกมก่อน)"),
					("เคลมไปแล้ว %d ครั้ง · Error: %s"):format(st.claims, st.claimErr),
				}, "\n"))
				setText(claimLogLbl, #st.claimLog > 0 and table.concat(st.claimLog, "\n") or "-")
				local waiting = 0
				for _, n in pairs(d.dupes or {}) do waiting += tonumber(n) or 0 end
				setText(dupeLbl, ("รอใส่ %d ตัว · ใส่ไปแล้ว %d · %s"):format(waiting, st.dupeApplied, st.dupeStatus)
					.. (#st.dupeLog > 0 and "\n" .. table.concat(st.dupeLog, "\n") or ""))
			end)
			pcall(function()
				local wb = d.wb or {}
				setText(bossLbl, table.concat({
					"โหมดตอนนี้: " .. tostring(st.mode),
					("บอสลับ: %s"):format(st.sbStatus),
					("ตีไป %d · ชนะ %d · แพ้ %d (รวมทั้งบัญชีชนะ %s)"):format(st.sbFights, st.sbWins, st.sbLoses, tostring(d.secretWins or 0)),
					("Raid: %s"):format(st.detourStatus),
					("ลง Raid ไป %d รอบ · ชนะ %d · ลงต่อทันที %d"):format(st.raidRuns, st.raidWins, st.raidSkips),
					("บอสโลก: %s"):format(st.wbStatus),
					("เข้าตีไป %d ครั้ง · ดาเมจรอบนี้ %s · ถุงบอสโลก %d"):format(st.wbFights, short(wb.dmg), Pets.Eggs(d, "wbbag")),
					("Boss Rush: %s"):format(st.rushStatus),
					("เริ่มไป %d รอบ · เคลียร์ครบ %d · ไกลสุด %s/10"):format(st.rushRuns, st.rushClears, tostring((d.rush or {})[e.rushId] or 0)),
				}, "\n"))
				setText(sbLogLbl, #st.sbLog > 0 and table.concat(st.sbLog, "\n") or "-")
				setText(rushLogLbl, #st.rushLog > 0 and table.concat(st.rushLog, "\n") or "-")
				setText(detourLogLbl, #st.detourLog > 0 and table.concat(st.detourLog, "\n") or "-")
			end)
		end)
		st.uiErr = okUi and "-" or tostring(errUi)
		task.wait(0.5)
	end
end)

restoreCaps()
pcall(function() Tabs.Boss:Select() end)   -- otherwise the window opens on an empty page

pcall(function()
	Win.onUnloaded(function() if getgenv().__APL == G then getgenv().__APL = G + 1 end end)
end)
