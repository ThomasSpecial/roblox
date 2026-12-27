-- Grow a Planet (universe 10770100476, place 123467409844694) -- Auto Collect / Auto Develop / Auto Sky Event / free claims.
-- MacLib window, RightShift toggles it, settings persist (GrowAPlanet/state_<userId>.json). Every toggle starts OFF.
--
-- How the game works (read from its own code, 2026-12-27):
--   Remotes.Mote -> ("add", id, value, kind) one rock every 1.6 s, 10 at most; Collect:FireServer(id, false). Kind 1-3 = matter,
--     4 = comet (water), 5 = frozen (Christmas comet). There is no character, so distance does not exist.
--   Buy:FireServer(developmentId, "panel"). Economy.blocker says why something cannot be bought, Economy.rates gives income.
--   A development with setsEra opens the next era; some of those need a number of living species first.
--   Sky.OnClientEvent("start", uid, id, seconds, alreadyWatched) -> Sky:FireServer("watch", uid) pays 2 minutes of income.
--   Endgame:FireServer("claim", goalId) / ("seed" = pays stardust). Xmas:FireServer("claim", id) / ("present") / ("gift", userId) / ("seed").

if game.GameId ~= 10770100476 then return end
getgenv().__GAP = (getgenv().__GAP or 0) + 1
local G = getgenv().__GAP
local function alive() return getgenv().__GAP == G end
pcall(function() if getgenv().__GAPW then getgenv().__GAPW:Unload() end end)
for _, c in ipairs(getgenv().__GAPC or {}) do pcall(function() c:Disconnect() end) end
local conns = {}
getgenv().__GAPC = conns

local setIdentity = setthreadidentity or set_thread_identity or setidentity or setthreadcontext
local function restoreCaps() pcall(function() if setIdentity then setIdentity(8) end end) end

local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local HS = game:GetService("HttpService")
local plr = Players.LocalPlayer

local Remotes = RS:WaitForChild("Remotes")
local Shared = RS:WaitForChild("Shared")
local C = require(Shared.GameConfig)
local Economy = require(Shared.Economy)
local Life = require(Shared.Life)
local Archive = require(Shared.Archive)
local Season = require(Shared.Season)
local SkyEvents = require(Shared.SkyEvents)
local PlanetGen = require(Shared.PlanetGen)
local Client = plr:WaitForChild("PlayerScripts"):WaitForChild("Client")
local Link = require(Client:WaitForChild("Link"))
local Meteors = require(Client:WaitForChild("Meteors"))
local SkyShow = require(Client:WaitForChild("SkyShow"))
local Visits = require(Client:WaitForChild("Visits"))
local Galaxy = RS:WaitForChild("Galaxy")
restoreCaps()

-- ------------------------------------------------------------------ settings
local DIR = "GrowAPlanet"
local SF = ("%s/state_%d.json"):format(DIR, plr.UserId)
local DEFAULTS = {collect = false, buy = false, buyMode = "smart", keep = 0, sky = false, archive = false, seed = false,
	xmas = false, xmasGift = false, xmasSeed = false, help = false, antiAfk = false}
local e = {}
pcall(function() if isfile and isfile(SF) then local t = HS:JSONDecode(readfile(SF)); if type(t) == "table" then e = t end end end)
for k, v in pairs(DEFAULTS) do if e[k] == nil then e[k] = v end end
local function sv()
	pcall(function()
		if makefolder and not isfolder(DIR) then makefolder(DIR) end
		writefile(SF, HS:JSONEncode(e))
	end)
end

local RES = {matter = "Matter", water = "Water", bio = "Bioenergy", knowledge = "Knowledge", stardust = "Stardust"}
local st = {collected = 0, buys = 0, sky = 0, claims = 0, helped = 0, buyText = "ปิดอยู่", skyText = "รอเหตุการณ์", helpText = "ปิดอยู่",
	xmasText = "-", log = {}, start = os.clock()}
local function log(t)
	table.insert(st.log, 1, os.date("%H:%M:%S ") .. t)
	while #st.log > 10 do table.remove(st.log) end
end

-- ------------------------------------------------------------------ game state
local S, stateAt = nil, 0
for i = 1, 10 do -- the copy the game already keeps, so nothing has to be waited for
	local ok, v = pcall(debug.getupvalue, Link.onState, i)
	if ok and type(v) == "table" and v.matterRate ~= nil then S, stateAt = table.clone(v), os.clock() end
end
conns[#conns + 1] = Remotes.State.OnClientEvent:Connect(function(t)
	if type(t) ~= "table" then return end
	local new = table.clone(t)
	for k, v in pairs(S or {}) do if new[k] == nil then new[k] = v end end
	S, stateAt = new, os.clock()
end)
local function mine() return Galaxy:FindFirstChild(tostring(plr.UserId)) end
local function levels()
	local out, cfg = {}, mine()
	for k, v in pairs(cfg and cfg:GetAttributes() or {}) do
		local id = string.match(k, "^L_(.+)$")
		if id and type(v) == "number" then out[id] = v end
	end
	return out
end
local function era() local cfg = mine(); return cfg and tonumber(cfg:GetAttribute("Era")) or 0 end
local function species() return S and type(S.species) == "table" and S.species or {} end
local function rate(r) return S and tonumber(S[r .. "Rate"]) or 0 end
local function balance(r)
	if not S then return 0 end
	return (tonumber(S[r]) or 0) + rate(r) * math.min(os.clock() - stateAt, 5)
end
local fmt = Economy.format
local function clock(t)
	if t ~= t or t > 360000 then return "?" end
	t = math.max(0, math.ceil(t))
	if t < 60 then return t .. " วิ" end
	if t < 3600 then return ("%d นาที"):format(math.ceil(t / 60)) end
	return ("%.1f ชม."):format(t / 3600)
end

-- ------------------------------------------------------------------ meteorites
-- the game's own collect(): same request and the same falling animation as a tap
local rocks, gameCollect
for i = 1, 6 do
	local ok, v = pcall(debug.getupvalue, Meteors.collectNearest, i)
	if ok and type(v) == "table" then rocks = v elseif ok and type(v) == "function" then gameCollect = v end
end
local seen = {} -- fallback list when the game's own table cannot be read
conns[#conns + 1] = Remotes.Mote.OnClientEvent:Connect(function(what, id, value, kind)
	if what == "add" and type(id) == "number" then seen[id] = {id = id, value = value, kind = tonumber(kind) or 1}
	elseif what == "remove" and id ~= nil then seen[id] = nil end
end)
local function nextRock()
	local best
	for _, m in pairs(rocks or seen) do
		if not m.falling and (not best or m.kind > best.kind or (m.kind == best.kind and m.id < best.id)) then best = m end
	end
	return best
end
task.spawn(function()
	while alive() do
		local m = e.collect and nextRock()
		if m then
			local ok = rocks and gameCollect and pcall(gameCollect, m, false)
			restoreCaps()
			if not ok then m.falling = true; Remotes.Collect:FireServer(m.id, false) end
			seen[m.id] = nil
			st.collected += 1
			task.wait(0.1 + math.random() * 0.1)
		else
			task.wait(0.15)
		end
	end
end)

-- ------------------------------------------------------------------ developments
-- matter per second from rocks: one every 1.6 s, average rock ~1.5x the small one
local function rockIncome(lv) return e.collect and Economy.moteValue(lv) * 1.5 / C.MOTE_INTERVAL or 0 end
local function income(lv)
	local r = Economy.rates(lv, species())
	local base = Economy.rates(levels(), species())
	local mult = base.matter > 0 and rate("matter") > 0 and rate("matter") / base.matter or 1 -- friend/help/pass bonus
	for k, v in pairs(r) do if k ~= "stardust" and k ~= "growth" then r[k] = v * mult end end
	r.matter += rockIncome(lv) * (S and tonumber(S.bonus) or 1)
	return r
end
-- steps still needed for the next era, in buying order; short = species missing for the era development itself
local function eraPath(lv, eraNow, count)
	local target
	for _, d in ipairs(C.DEVELOPMENTS) do if d.setsEra and d.setsEra > eraNow and (not target or d.setsEra < target.setsEra) then target = d end end
	if not target then return nil end
	local have, steps = table.clone(lv), {}
	local function need(d, want, depth)
		if depth > 12 then return end
		if (have[d.id] or 0) >= want then return end
		for id, n in pairs(d.requires or {}) do need(C.DEVELOPMENT_BY_ID[id], n, depth + 1) end
		while (have[d.id] or 0) < want do
			steps[#steps + 1] = {dev = d, cost = Economy.cost(d, have[d.id] or 0)}
			have[d.id] = (have[d.id] or 0) + 1
		end
	end
	need(target, 1, 0)
	local short = math.max(0, (target.requiresSpecies or 0) - count)
	if short > 0 then steps[#steps] = nil end -- nothing to save for until the species are there
	return target, steps, short
end
-- returns dev to buy now (or nil), text for the panel
local function plan()
	if not S then return nil, "รอข้อมูลจากเกม" end
	local lv, now, count = levels(), era(), Life.count(species())
	local bal = {}
	for r in pairs(RES) do bal[r] = balance(r) * (1 - (tonumber(e.keep) or 0) / 100) end
	local open = {} -- everything that only lacks the price (or nothing)
	for _, d in ipairs(C.DEVELOPMENTS) do
		local why = Economy.blocker(d, lv, bal, now, count)
		if why == nil or why == "cost" then
			open[#open + 1] = {dev = d, cost = Economy.cost(d, lv[d.id] or 0), can = why == nil}
		end
	end
	if #open == 0 then return nil, "อัปครบทุกอย่างที่เปิดแล้ว" end
	table.sort(open, function(a, b) return a.cost < b.cost end)
	if e.buyMode == "cheap" then
		for _, o in ipairs(open) do if o.can and o.dev.maxLevel < 1000 then return o.dev, "ถูกสุดก่อน" end end
		for _, o in ipairs(open) do if o.can then return o.dev, "ถูกสุดก่อน" end end
		return nil, ("รอ %s (%s %s)"):format(open[1].dev.name, fmt(open[1].cost), RES[open[1].dev.resource])
	end
	local base = income(lv)
	local target, steps, short = eraPath(lv, now, count)
	local pathCost, pathFirst = {}, {}
	for _, s in ipairs(steps or {}) do
		local r = s.dev.resource
		pathCost[r] = (pathCost[r] or 0) + s.cost
		pathFirst[r] = pathFirst[r] or s.dev
	end
	local function gains(o)
		local up = table.clone(lv)
		up[o.dev.id] = (up[o.dev.id] or 0) + 1
		return income(up)
	end
	local function secs(cost, r) return math.max(0, cost - bal[r]) / math.max(base[r] or 0, 1e-9) end
	local wait, buy, why, saving
	-- resources the next era needs: an extra (even one we must first save for) wins if it brings the era closer
	for _, r in ipairs(C.RESOURCE_ORDER) do
		if pathCost[r] then
			local left = secs(pathCost[r], r)
			if not wait or left > wait.t then wait = {t = left, dev = pathFirst[r], r = r, cost = Economy.cost(pathFirst[r], lv[pathFirst[r].id] or 0)} end
			local best, bestT
			for _, o in ipairs(open) do
				if o.dev.resource == r and o.dev ~= pathFirst[r] then
					local new = gains(o)[r] or 0
					if new > (base[r] or 0) then
						local t = secs(o.cost, r) + math.max(0, pathCost[r] - math.max(0, bal[r] - o.cost)) / new
						if t < left * 0.98 and (not bestT or t < bestT) then best, bestT = o, t end
					end
				end
			end
			if best then
				if best.can and not buy then buy, why = best.dev, "ลงทุนก่อน ขึ้นยุคไวกว่า" end
				if not best.can then saving = saving or best end
			else
				for _, o in ipairs(open) do
					if o.can and o.dev == pathFirst[r] and not buy then buy, why = o.dev, "ทางไปยุค " .. target.setsEra end
				end
			end
		end
	end
	if buy then return buy, why end
	-- resources the next era does not need: feed the one that is holding it up, else cheapest first
	for _, r in ipairs(C.RESOURCE_ORDER) do
		if not pathCost[r] then
			local best, bestV
			if wait and wait.t > 3 then
				for _, o in ipairs(open) do
					if o.dev.resource == r then
						local g = (gains(o)[wait.r] or 0) - (base[wait.r] or 0)
						if g > 0 and secs(o.cost, r) < math.min(wait.t * 0.5, 120) then
							local v = g / (secs(o.cost, r) + 1)
							if not bestV or v > bestV then best, bestV = o, v end
						end
					end
				end
			end
			if best then
				if best.can then return best.dev, "เร่ง " .. RES[wait.r] end
				-- still saving for it: only buy what pays itself back before that
				for _, o in ipairs(open) do
					if o.can and o.dev.resource == r and o ~= best then
						local new = gains(o)[r] or 0
						if new > (base[r] or 0) and math.max(0, best.cost + o.cost - bal[r]) / new < secs(best.cost, r) * 0.98 then return o.dev, "ลงทุนก่อน" end
					end
				end
				saving = saving or best
			else
				for _, endless in ipairs({false, true}) do
					local any = false
					for _, o in ipairs(open) do
						if o.dev.resource == r and (o.dev.maxLevel >= 1000) == endless then
							any = true
							if o.can then return o.dev, "ไม่ขวางทางขึ้นยุค" end
						end
					end
					if any then break end
				end
			end
		end
	end
	if saving then wait = {t = wait and wait.t or 0, dev = saving.dev, r = saving.dev.resource, cost = saving.cost} end
	local out = {}
	if wait then out[#out + 1] = ("เก็บเงินซื้อ %s (%s/%s %s)"):format(wait.dev.name, fmt(bal[wait.r]), fmt(wait.cost), RES[wait.r]) end
	if target then
		out[#out + 1] = ("ยุคถัดไป %d · %s: %s"):format(target.setsEra, C.ERAS[target.setsEra].name,
			short > 0 and ("รอสิ่งมีชีวิตอีก %d ชนิด"):format(short) or wait and "อีก ~" .. clock(wait.t) or "พร้อมแล้ว")
	end
	return nil, #out > 0 and table.concat(out, "\n") or "รอเงิน"
end
local bad = {}
task.spawn(function()
	while alive() do
		local ok, dev, text = pcall(plan)
		if not ok then
			st.buyText = "คำนวณไม่ได้: " .. tostring(dev)
			task.wait(3)
		elseif not e.buy then
			st.buyText = "ปิดอยู่ · ถ้าเปิดจะ" .. (dev and ("ซื้อ " .. dev.name .. " (" .. text .. ")") or text)
			task.wait(1)
		elseif dev and (bad[dev.id] or 0) < os.clock() then
			local lv0, t0 = levels()[dev.id] or 0, os.clock()
			st.buyText = "ซื้อ " .. dev.name .. " · " .. text
			Remotes.Buy:FireServer(dev.id, "panel")
			repeat task.wait(0.1) until (levels()[dev.id] or 0) > lv0 or os.clock() - t0 > 3 or not alive()
			if (levels()[dev.id] or 0) > lv0 then
				st.buys += 1
				log(("ซื้อ %s Lv.%d"):format(dev.name, lv0 + 1))
				local a = stateAt
				repeat task.wait(0.05) until stateAt > a or os.clock() - t0 > 4 -- balance must be fresh before the next one
			else
				bad[dev.id] = os.clock() + 15
				log("เซิร์ฟเวอร์ไม่ให้ซื้อ " .. dev.name)
			end
		else
			st.buyText = dev and "พักช่องที่เซิร์ฟเวอร์ไม่ให้ซื้อ" or text
			task.wait(0.5)
		end
	end
end)

-- ------------------------------------------------------------------ sky events
local show = nil
local function watchShow()
	local s = show
	if not s or s.done or not e.sky or os.clock() > s.till then return end
	s.done = true
	task.delay(1.5 + math.random() * 1.5, function()
		if not alive() then return end
		if not e.sky then s.done = false return end
		Remotes.Sky:FireServer("watch", s.uid)
	end)
end
conns[#conns + 1] = Remotes.Sky.OnClientEvent:Connect(function(what, uid, id, seconds, watched)
	if what == "start" then
		show = {uid = uid, name = SkyEvents.BY_ID[id] and SkyEvents.BY_ID[id].name or tostring(id), till = os.clock() + (tonumber(seconds) or 30), done = watched == true}
		st.skyText = "กำลังมี " .. show.name
		watchShow()
	elseif what == "end" then
		st.skyText = "รอเหตุการณ์ถัดไป (ทุก 5-10 นาที)"
		show = nil
	elseif what == "paid" then
		st.sky += 1
		log("ได้รางวัล " .. (show and show.name or "เหตุการณ์บนฟ้า"))
	end
end)
for _, f in pairs(SkyShow) do -- an event that was already running when the script loaded
	if type(f) == "function" and not show then
		for i = 1, 15 do
			local ok, v = pcall(debug.getupvalue, f, i)
			if ok and type(v) == "table" and type(rawget(v, "uid")) == "number" and v.event and v.seconds then
				show = {uid = v.uid, name = v.event.name, till = os.clock() + math.max(0, v.seconds - (tonumber(v.clock) or 0)), done = v.claimed == true}
				st.skyText = "กำลังมี " .. tostring(show.name)
			end
		end
	end
end
restoreCaps()

-- ------------------------------------------------------------------ archive goals, life seeds, christmas
local tried = {}
local function once(key, gap)
	if (tried[key] or 0) > os.clock() then return false end
	tried[key] = os.clock() + gap
	return true
end
local function archiveContext()
	local cfg, lv, sp = mine(), levels(), species()
	local people = Life.peopleOf(sp)
	local look = PlanetGen.look({seed = cfg:GetAttribute("Seed") or 1, era = era(), levels = lv, life = cfg:GetAttribute("Life"), oxygen = cfg:GetAttribute("Oxygen")})
	local okC, cities = pcall(Archive.cities, look, lv, cfg:GetAttribute("Growth") or 0, people and people.family or nil)
	return Archive.context(lv, sp, okC and cities or 0, SkyEvents.total(S.sky))
end
task.spawn(function()
	while alive() do
		task.wait(3)
		if S and mine() and e.archive then
			pcall(function()
				local ctx, claimed = archiveContext(), type(S.claimed) == "table" and S.claimed or {}
				for _, goal in ipairs(C.ARCHIVE) do
					if e.archive and not claimed[goal.id] and Archive.done(goal, ctx) and once("a" .. goal.id, 120) then
						Remotes.Endgame:FireServer("claim", goal.id)
						task.wait(1)
						if type(S.claimed) == "table" and S.claimed[goal.id] then st.claims += 1; log("รับรางวัล: " .. goal.text) end
					end
				end
			end)
		end
		if S and e.seed and era() >= 13 then
			pcall(function()
				local cost = Economy.seedCost(Life.seedsPlanted(species()))
				if balance("stardust") >= cost and once("seed", 10) then
					local n = Life.count(species())
					Remotes.Endgame:FireServer("seed")
					task.wait(2)
					if Life.count(species()) > n then log("ปลูก Life Seed (" .. fmt(cost) .. " Stardust)") end
				end
			end)
		end
	end
end)
task.spawn(function()
	while alive() do
		task.wait(2)
		pcall(function()
			local x, now = S and S.xmas, Season.now()
			if not Season.live(now) then st.xmasText = "อีเวนต์จบแล้ว/ยังไม่เริ่ม" return end
			if era() < Season.COMET.ERA then st.xmasText = "ต้องถึงยุค 2 ก่อนถึงเล่นอีเวนต์ได้" return end
			x = type(x) == "table" and x or {}
			local found = type(x.found) == "table" and x.found or {}
			local n = 0
			for _ in pairs(found) do n += 1 end
			st.xmasText = ("Snowflakes %s · สัตว์หิมะ %d/12 · ดาวหาง %d"):format(fmt(tonumber(x.flakes) or 0), n, tonumber(x.comets) or 0)
			if e.xmas then
				if Season.feature("present", now) and now >= Season.GIFT and not x.gift and once("present", 120) then
					Remotes.Xmas:FireServer("present")
					log("เปิดของขวัญคริสต์มาส")
					task.wait(1)
				end
				for _, o in ipairs(Season.OBJECTIVES) do
					if not (type(x.done) == "table" and x.done[o.id]) and Season.stat(x, o.stat) >= o.n and once("x" .. o.id, 60) then
						Remotes.Xmas:FireServer("claim", o.id)
						st.claims += 1
						log("รับเป้าหมายคริสต์มาส: " .. o.text)
						task.wait(1)
					end
				end
			end
			if e.xmasGift and Season.feature("friendGift", now) and x.giftDay ~= now // 86400 and type(S.friends) == "table" then
				for _, id in ipairs(S.friends) do
					if Galaxy:FindFirstChild(tostring(id)) and once("gift", 300) then
						Remotes.Xmas:FireServer("gift", tostring(id))
						log("ส่งของขวัญให้เพื่อน")
						break
					end
				end
			end
			if e.xmasSeed and Season.feature("shop", now) and next(species()) then
				local nextId = Season.nextFor(mine():GetAttribute("Seed"), found)
				local w = nextId and Season.WINTER_BY_ID[nextId]
				local price = w and Season.SEED_PRICE[w.rarity]
				if price and (tonumber(x.flakes) or 0) >= price and once("xseed", 10) then
					Remotes.Xmas:FireServer("seed", nil)
					log(("ใช้ %d Snowflakes ละลาย %s"):format(price, w.name))
				end
			end
		end)
	end
end)

-- ------------------------------------------------------------------ help other worlds (the view flies there and back)
local vis = {done = {}, full = false}
conns[#conns + 1] = Remotes.Visit.OnClientEvent:Connect(function(what, key, a, b)
	if what == "go" then vis.at = key; vis.info = type(a) == "table" and a or {}
	elseif what == "home" then vis.at = nil
	elseif what == "admired" then vis.admired = key
	elseif what == "helped" then
		vis.helped = key
		if b == "full" then vis.full = true end
		if type(a) == "number" then st.helped += 1; log("ช่วยดาวเพื่อนบ้าน +" .. fmt(a) .. " Matter") end
	end
end)
local function waitFor(f, s) local t0 = os.clock(); repeat task.wait(0.1) until f() or os.clock() - t0 > s or not alive(); return f() end
task.spawn(function()
	while alive() do
		task.wait(2)
		if e.help and not vis.full then
			local target
			for _, cfg in ipairs(Galaxy:GetChildren()) do
				if cfg.Name ~= tostring(plr.UserId) and not vis.done[cfg.Name] then target = cfg.Name break end
			end
			if target and not vis.at then
				vis.done[target] = true
				st.helpText = "ไปเยี่ยม " .. tostring(Galaxy[target]:GetAttribute("OwnerName"))
				pcall(Visits.go, target)
				restoreCaps()
				if waitFor(function() return vis.at == target end, 6) then
					task.wait(1.5)
					if vis.info.helpFull then vis.full = true end
					if not vis.info.helped and not vis.full then
						Remotes.Visit:FireServer("help")
						waitFor(function() return vis.helped == target end, 4)
					end
					if not vis.info.admired then
						Remotes.Visit:FireServer("admire")
						waitFor(function() return vis.admired == target end, 3)
					end
					task.wait(0.5)
					pcall(Visits.home)
					vis.at = nil
					restoreCaps()
				end
				task.wait(3)
			else
				st.helpText = "ช่วยครบทุกดาวในห้องแล้ว รอคนใหม่เข้า"
			end
		else
			st.helpText = e.help and "ครบโควตาวันนี้แล้ว" or "ปิดอยู่"
		end
	end
end)

pcall(function()
	local VU = game:GetService("VirtualUser")
	conns[#conns + 1] = plr.Idled:Connect(function()
		if e.antiAfk then pcall(function() VU:CaptureController(); VU:ClickButton2(Vector2.new()) end) end
	end)
end)

-- ---------------------------------------------------------------------- UI
restoreCaps()
local okL, Lib = pcall(function()
	return loadstring(getgenv().__TS_MACLIB or game:HttpGet("https://github.com/biggaboy212/Maclib/releases/latest/download/maclib.txt"))()
end)
if not okL or not Lib then warn("[GAP] MacLib failed: " .. tostring(Lib)) return end
if not alive() then return end
local Win = Lib:Window({Title = "Grow a Planet", Subtitle = "เก็บอุกกาบาต · อัปดาว · ผ่านยุค", DragStyle = 1, ShowUserInfo = true, AcrylicBlur = false})
getgenv().__GAPW = Win
local TG = Win:TabGroup()
local Tabs = {
	Farm = TG:Tab({Name = "ฟาร์ม", Image = "rbxassetid://10723407389"}),
	Free = TG:Tab({Name = "ของฟรี", Image = "rbxassetid://10723434711"}),
	Settings = TG:Tab({Name = "Settings", Image = "rbxassetid://10734950309"}),
}
local function setText(lbl, txt) restoreCaps(); pcall(function() lbl:UpdateName(txt) end) end
local function toggle(sec, name, key, flag, after)
	sec:Toggle({Name = name, Default = e[key], Callback = function(v) e[key] = v; sv(); if after then after(v) end end}, flag)
end
local function preset(sec, name, values, label, key, flag)
	local opts, def = {}, 1
	for i, v in ipairs(values) do opts[i] = label(v); if v == e[key] then def = i end end
	sec:Dropdown({Name = name, Multi = false, Required = true, Options = opts, Default = def, Callback = function(v)
		if type(v) == "table" then for k, on in pairs(v) do v = type(k) == "number" and on or k break end end
		local i = table.find(opts, v)
		if i then e[key] = values[i]; sv() end
	end}, flag)
end

local L = Tabs.Farm:Section({Side = "Left"})
L:Header({Text = "เก็บของ"})
toggle(L, "Auto เก็บอุกกาบาต (ทุกก้อน รวมดาวหาง)", "collect", "GAPCollect")
toggle(L, "Auto ดูเหตุการณ์บนฟ้า (ได้รายได้ 2 นาที)", "sky", "GAPSky", function(v) if v then watchShow() end end)
L:Header({Text = "อัปเกรดดาว (ใช้ทรัพยากร)"})
toggle(L, "Auto อัปเกรดดาว", "buy", "GAPBuy")
preset(L, "└ วิธีเลือก", {"smart", "cheap"}, function(v) return v == "smart" and "ฉลาด: ผ่านยุคให้ไวสุด" or "ถูกสุดก่อน" end, "buyMode", "GAPBuyMode")
preset(L, "└ เก็บทรัพยากรไว้", {0, 10, 25, 50}, function(v) return v == 0 and "ไม่เก็บ" or v .. "%" end, "keep", "GAPKeep")
local R = Tabs.Farm:Section({Side = "Right"})
R:Header({Text = "สถานะ"})
local farmLbl = R:Label({Text = "-"})
R:Header({Text = "ล่าสุด"})
local logLbl = R:Label({Text = "-"})

local FL = Tabs.Free:Section({Side = "Left"})
FL:Header({Text = "รับรางวัล"})
toggle(FL, "Auto รับรางวัล Cosmic Archive (ได้ Stardust)", "archive", "GAPArchive")
toggle(FL, "Auto ช่วย + กดชอบดาวคนอื่น (จอจะบินไปมา)", "help", "GAPHelp")
FL:Header({Text = "คริสต์มาส"})
toggle(FL, "Auto รับเป้าหมาย + เปิดของขวัญ", "xmas", "GAPXmas")
toggle(FL, "Auto ส่งของขวัญให้เพื่อนในห้อง (วันละครั้ง)", "xmasGift", "GAPXmasGift")
FL:Header({Text = "ใช้ของ"})
toggle(FL, "Auto ใช้ Snowflakes ละลายสัตว์หิมะตัวถัดไป", "xmasSeed", "GAPXmasSeed")
toggle(FL, "Auto ปลูก Life Seed (ใช้ Stardust · ยุค 13)", "seed", "GAPSeed")
local FR = Tabs.Free:Section({Side = "Right"})
FR:Header({Text = "สถานะ"})
local freeLbl = FR:Label({Text = "-"})

local SS = Tabs.Settings:Section({Side = "Left"})
SS:Keybind({Name = "เปิด/ปิด UI", Blacklist = false, Default = Enum.KeyCode.RightShift,
	Callback = function() pcall(function() Win:SetState(not Win:GetState()) end) end}, "GAPToggleUI")
toggle(SS, "Anti-AFK", "antiAfk", "GAPAntiAfk")
SS:Label({Text = "ตั้งค่าเซฟที่: " .. SF})

local function farmText()
	if not S then return "รอข้อมูลจากเกม" end
	local out = {("ยุค %d · %s · สิ่งมีชีวิต %d ชนิด"):format(era(), C.ERAS[era()] and C.ERAS[era()].name or "?", Life.count(species()))}
	for _, r in ipairs(C.RESOURCE_ORDER) do
		if r == "matter" or balance(r) > 0 or rate(r) > 0 then out[#out + 1] = ("%s %s · +%s/วิ"):format(RES[r], fmt(balance(r)), rate(r) < 100 and ("%.1f"):format(rate(r)) or fmt(rate(r))) end
	end
	out[#out + 1] = ("เก็บอุกกาบาต %d ก้อน%s"):format(st.collected, e.collect and "" or " · ปิดอยู่")
	out[#out + 1] = ("ฟ้า: %s · ได้ %d ครั้ง%s"):format(st.skyText, st.sky, e.sky and "" or " · ปิดอยู่")
	out[#out + 1] = ("อัปเกรดไป %d ครั้ง"):format(st.buys)
	out[#out + 1] = st.buyText
	return table.concat(out, "\n")
end
task.spawn(function()
	while alive() do
		local ok, t = pcall(farmText)
		setText(farmLbl, ok and t or "error: " .. tostring(t))
		setText(logLbl, #st.log > 0 and table.concat(st.log, "\n") or "-")
		setText(freeLbl, table.concat({("รับรางวัลไป %d อย่าง"):format(st.claims), "ช่วยดาวอื่น: " .. st.helpText .. (" · %d ครั้ง"):format(st.helped), "คริสต์มาส: " .. st.xmasText}, "\n"))
		task.wait(0.5)
	end
end)
Tabs.Farm:Select()
getgenv().__GAPD = {e = e, st = st, plan = plan, eraPath = eraPath, levels = levels, income = income, balance = balance, nextRock = nextRock,
	ctx = archiveContext, state = function() return S end, src = {rocks = rocks ~= nil, collect = gameCollect ~= nil}, text = farmText}
