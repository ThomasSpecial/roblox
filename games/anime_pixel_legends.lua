-- [UPD3] Anime Pixel Legends (placeId 127888232241302) -- Auto Summon + Auto Claim. Auto Summon: pick the banner, the luck tier, x1/x10/x50 and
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

getgenv().__APL = (getgenv().__APL or 0) + 1
local G = getgenv().__APL
pcall(function() if getgenv().__APLW then getgenv().__APLW:Unload() end end)
local function alive() return getgenv().__APL == G end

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

-- ------------------------------------------------------------------ settings
local SF = ("AnimePixel/state_%d.json"):format(plr.UserId)
local DEFAULTS = {on = false, banner = "standard", tier = "normal", size = 10, maxRolls = 0, keepGems = 0,
	stopOn = {}, stopNew = false, freeDaily = true, antiAfk = true, reconnect = true,
	claim = true, cDaily = true, cMission = true, cMilestone = true, cOffline = true, cGroup = true,
	openGuildBag = false, openWbBag = false}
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
	claims = 0, claimLog = {}, claimErr = "-", nextGroup = 0}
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
local function now() local ok, t = pcall(BannerUI.Now); return ok and t or Defs.ServerNow() end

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
	if stopUI then pcall(function() stopUI:UpdateState(false) end) end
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
				if cur == "gems" and have - cost < e.keepGems then
					return stop(("เพชรเหลือ %s (กันไว้ %s, ครั้งละ %s)"):format(short(have), short(e.keepGems), short(cost)))
				end
				if have < cost then return stop(("%s ไม่พอ (%s / %s)"):format(cur == "paidGems" and "Paid Gems" or "เพชร", short(have), short(cost))) end
				local count = pullCount(e.size)
				local banner = e.banner ~= "standard" and e.banner or nil
				local paid = e.size == "paid" or nil
				local tierId = (not paid and tierCfg(e.tier) and tierCfg(e.tier).cost) and e.tier or nil
				st.status = ("กำลังสุ่ม %s · %s · ครั้งที่ %d%s"):format(sizeOf(e.size).label, tierCfg(e.tier) and tierCfg(e.tier).name or "NORMAL",
					st.presses + 1, e.maxRolls > 0 and ("/" .. e.maxRolls) or "")
				local res, msg = invoke(count, banner, paid, tierId)
				if not res then
					if msg:lower():find("too fast", 1, true) then task.wait(0.05) return end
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

-- anti-AFK (Roblox kicks idle players after 20 min) + auto reconnect
local VirtualUser = game:GetService("VirtualUser")
local idleConn = plr.Idled:Connect(function()
	if not alive() or not e.antiAfk then return end
	pcall(function() VirtualUser:CaptureController(); VirtualUser:ClickButton2(Vector2.new()) end)
	st.wd = "anti-AFK · " .. os.date("%H:%M:%S")
end)
local GuiService = game:GetService("GuiService")
local TeleportService = game:GetService("TeleportService")
local rejoining = false
local errConn = GuiService.ErrorMessageChanged:Connect(function()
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
end)
task.spawn(function()
	while alive() do task.wait(1) end
	for _, c in ipairs({idleConn, errConn}) do pcall(function() c:Disconnect() end) end
end)

-- ---------------------------------------------------------------------- UI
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
	Settings = TG:Tab({Name = "Settings", Image = "rbxassetid://10734950309"}),
}
-- MacLib: a single-select Default is the option's INDEX (it compares Default == i), a multi-select Default is a list of labels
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
L:Dropdown({Name = "2. Luck (ระดับตู้)", Multi = false, Required = true, Options = tOpts, Default = table.find(tOpts, tDef) or 1,
	Callback = function(v) local id = tByLabel[firstPick(v)]; if id then e.tier = id; sv() end end}, "APLTier")

local sOpts, sByLabel = {}, {}
for _, s in ipairs(SIZES) do sOpts[#sOpts + 1] = s.label; sByLabel[s.label] = s.id end
L:Dropdown({Name = "3. สุ่มครั้งละ", Multi = false, Required = true, Options = sOpts, Default = table.find(sOpts, sizeOf(e.size).label) or 2,
	Callback = function(v) local id = sByLabel[firstPick(v)]; if id then e.size = id; sv() end end}, "APLSize")

-- Preset dropdowns, not Input/Slider: in this script MacLib's Input and Slider both throw "cannot access 'Instance'
-- (lacking capability Plugin)" while sizing themselves under Real, and the error aborted the rest of the window
-- (the Settings tab came up empty). Dropdowns/toggles/keybinds build fine.
local function presetDropdown(name, values, fmt, current, flag, set)
	local opts, byLabel, def = {}, {}, nil
	local list = table.clone(values)
	if not table.find(list, current) then list[#list + 1] = current; table.sort(list) end
	for i, v in ipairs(list) do
		local label = fmt(v)
		opts[i] = label
		byLabel[label] = v
		if v == current then def = i end
	end
	L:Dropdown({Name = name, Multi = false, Required = true, Options = opts, Default = def or 1,
		Callback = function(v) local n = byLabel[firstPick(v)]; if n then set(n); sv() end end}, flag)
end
presetDropdown("4. จำนวนครั้งที่กด", {0, 1, 3, 5, 10, 20, 30, 50, 100, 200, 500, 1000},
	function(v) return v == 0 and "ไม่จำกัด" or (tostring(v) .. " ครั้ง") end,
	e.maxRolls, "APLMax", function(n) e.maxRolls = n end)
presetDropdown("5. กันเพชรไว้อย่างน้อย", {0, 100000, 250000, 500000, 1000000, 2000000, 3000000, 5000000, 7500000, 10000000, 20000000},
	function(v)
		if v == 0 then return "ไม่กัน (ใช้หมด)" end
		return v >= 1e6 and (tostring(v / 1e6) .. "M เพชร") or (tostring(v / 1e3) .. "K เพชร")
	end,
	e.keepGems, "APLKeep", function(n) e.keepGems = n end)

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
CL:Header({Text = "เปิดถุง (ถุงเทรดได้ ปิดไว้ก่อน)"})
CL:Toggle({Name = "เปิดถุง Guild Boss เอง", Default = e.openGuildBag, Callback = function(v) e.openGuildBag = v; sv() end}, "APLGuildBag")
CL:Toggle({Name = "เปิดถุง World Boss เอง", Default = e.openWbBag, Callback = function(v) e.openWbBag = v; sv() end}, "APLWbBag")
CL:Button({Name = "เคลมตอนนี้เลย", Callback = function() task.spawn(function() pcall(claimOnce) end) end})

local CR = Tabs.Claim:Section({Side = "Right"})
CR:Header({Text = "สถานะ"})
local claimLbl = CR:Label({Text = "-"})
CR:Header({Text = "เคลมล่าสุด"})
local claimLogLbl = CR:Label({Text = "-"})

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
		pcall(function()
			local d = D()
			local cost, cur = costNow(d)
			local freeLeft = Defs.FreeLeft(d, now())
			stLbl:UpdateName(table.concat({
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
			rarLbl:UpdateName((#parts > 0 and table.concat(parts, " · ") or "ยังไม่ได้สุ่ม") .. ("\nตัวใหม่ %d"):format(st.newCount))
			noteLbl:UpdateName(#st.notable > 0 and table.concat(st.notable, "\n") or "-")
			wdLbl:UpdateName("ล่าสุด: " .. st.wd)
			pcall(function()
				local c = Meta.Claimable(d)
				local q = d.quest or {}
				local doneN = 0
				for _, m in ipairs(Meta.Missions) do if q.done and q.done[m.id] then doneN += 1 end end
				local left = 86400 - math.floor(Defs.ServerNow()) % 86400
				claimLbl:UpdateName(table.concat({
					("Daily: %s · ภารกิจ %d/%d%s · มีให้เคลม: %s"):format((d.daily or {}).claimed and "เคลมแล้ว" or (c.daily and "พร้อม" or "-"),
						doneN, #Meta.Missions, q.bonus and " (โบนัสแล้ว)" or "",
						(c.daily or c.missions or c.milestones or c.index) and "มี" or "ไม่มี"),
					("ภารกิจใหม่ในอีก %d:%02d · ถุง Guild %d · ถุง World Boss %d"):format(left // 3600, left % 3600 // 60,
						Pets.Eggs(d, "lootbag"), Pets.Eggs(d, "wbbag")),
					("กลุ่ม: %s"):format(d.groupGift and "เคลมแล้ว" or "ยังไม่ได้เคลม (ต้องเข้ากลุ่มเกมก่อน)"),
					("เคลมไปแล้ว %d ครั้ง · Error: %s"):format(st.claims, st.claimErr),
				}, "\n"))
				claimLogLbl:UpdateName(#st.claimLog > 0 and table.concat(st.claimLog, "\n") or "-")
			end)
		end)
		task.wait(0.5)
	end
end)

pcall(function()
	Win.onUnloaded(function() if getgenv().__APL == G then getgenv().__APL = G + 1 end end)
end)
