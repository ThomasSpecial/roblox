-- [UPD] Pixel Rangers (place 81530008908818, universe 9408815683)
-- Read from the game's own client code (2026-12-16):
--   Lobby actions: RS.Game2D.Remotes.GameRequest:InvokeServer(name, ...) -> table {ok, err, ...}
--     StartWorldBoss(bossId) / StartInfinity(mapIndex) / StartStory(stageId) / LeaveBattle
--     WorldBossInfo -> {active, runs, clears, gemsToday, gemCap}; InfinityInfo -> {maps={index,name,unlocked,...}}
--     StageInfo -> {stages={id,name,unlocked,clears,extremeId,extremeOpen}, next}
--     LobbyProgress -> {daily={..}, missions={..}} each {id, ready, claimed}; ClaimAllLobbyRewards("daily"|"missions")
--     IndexClaimAll (Index "CLAIM ALL" button)
--   Battle: Remotes.BattleRequest:FireServer(code, ...) with Shared.Protocol.Request codes
--     Deploy=2 (slot), UpgradeMineral=3, SetAuto=5 (bool), SetSpeed=6 (n). Server rate limit 6/s.
--     Battle snapshot (BattleUI.snap): m minerals, mc cap, mu upgrade cost, cd[slot] cooldown, au auto, sp speed,
--     r = false while running, "Defeat"/... when over. BattleUI.info: cards[slot], costs[slot], autoLocked, stage.
--     AUTO is locked (info.autoLocked) until the player joins the game's group -> the script plays the cards itself.
--   The game's own start/show functions (Game2DClient locals) are used so the screen switches like a click.

getgenv().__PXR = (getgenv().__PXR or 0) + 1
local G = getgenv().__PXR
pcall(function() if getgenv().__PXRW then getgenv().__PXRW:Unload() end end)
getgenv().__PXRW = nil
local function alive() return getgenv().__PXR == G end

local setIdentity = setthreadidentity or set_thread_identity or setidentity or setthreadcontext
local function restoreCaps() pcall(function() if setIdentity then setIdentity(8) end end) end

local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local HS = game:GetService("HttpService")
local VirtualUser = game:GetService("VirtualUser")
local GuiService = game:GetService("GuiService")
local TeleportService = game:GetService("TeleportService")
local plr = Players.LocalPlayer

local G2 = RS:WaitForChild("Game2D", 30)
if not G2 then warn("[PixelRangers] Game2D not found") return end
local Remotes = G2:WaitForChild("Remotes")
local GameRequest = Remotes:WaitForChild("GameRequest")
local BattleRequest = Remotes:WaitForChild("BattleRequest")
local GameEvent = Remotes:WaitForChild("GameEvent")
local Protocol = require(G2.Shared.Protocol)
local Req = Protocol.Request
local Catalog do local ok, m = pcall(function() return require(G2.Config.ExpansionCatalog) end) Catalog = ok and m or nil end

-- ------------------------------------------------------------------ settings (every feature starts OFF)
local SF = ("PixelRangers/state_%d.json"):format(plr.UserId)
local DEFAULTS = {
	farm = false,
	boss = false, bosses = {}, bossUntil = "cap", bossLoseSkip = 3,
	fallback = "infinity", infMap = 0, story = "next", infStop = 1500, infBoss = false,
	speed = 0, autoPlay = true,
	quest = false, index = false,
	gate = false, gateKinds = "red",
	antiAfk = false, reconnect = false,
}
local e = {}
pcall(function()
	if isfile and isfile(SF) then
		local t = HS:JSONDecode(readfile(SF))
		if type(t) == "table" then e = t end
	end
end)
for k, v in pairs(DEFAULTS) do if e[k] == nil then e[k] = v end end
local function sv()
	pcall(function()
		if makefolder and not isfolder("PixelRangers") then makefolder("PixelRangers") end
		writefile(SF, HS:JSONEncode(e))
	end)
end
sv()

local st = {act = "-", err = "-", wd = "-", runs = 0, wins = 0, losses = 0, gems = 0, gold = 0, last = "-",
	bossRuns = 0, bossInfo = "-", quests = 0, questLast = "-", index = 0, indexLast = "-", deploys = 0, upgrades = 0}
local fn = {}
getgenv().__PXRDBG = {e = e, st = st, fn = fn}

local function short(n)
	n = tonumber(n) or 0
	local a = math.abs(n)
	for _, u in ipairs({{1e12, "T"}, {1e9, "B"}, {1e6, "M"}, {1e3, "K"}}) do
		if a >= u[1] then return (("%.2f%s"):format(n / u[1], u[2]):gsub("%.?0+([KMBT])", "%1")) end
	end
	return tostring(math.floor(n))
end

-- ------------------------------------------------------------------ the game's own client functions
-- Game2DClient keeps request/show/startStory/... as locals: find them once so a start looks exactly like a click
local gfn, battleUI = {}, nil
local function hookGame()
	if gfn.request and gfn.show and battleUI then return true end
	for _, f in ipairs(getgc(false)) do
		if type(f) == "function" and islclosure(f) then
			local ok, info = pcall(debug.getinfo, f)
			if ok and info and info.name and tostring(info.source):find("Game2DClient", 1, true) then gfn[info.name] = gfn[info.name] or f end
		end
	end
	for _, c in ipairs(getconnections(Remotes.BattleState.OnClientEvent)) do
		local f = c.Function
		if f then
			for i = 1, 30 do
				local ok, a, b = pcall(debug.getupvalue, f, i)
				if not ok then break end
				local v = b ~= nil and b or a
				if type(v) == "table" and rawget(v, "resultOverlay") ~= nil then battleUI = v end
			end
		end
	end
	return gfn.request ~= nil and gfn.show ~= nil and battleUI ~= nil
end
local function request(name, ...)
	if gfn.request then return gfn.request(name, ...) end
	local ok, r = pcall(GameRequest.InvokeServer, GameRequest, name, ...)
	return ok and r or {ok = false, err = "network"}
end
local function send(code, ...) pcall(function(...) BattleRequest:FireServer(code, ...) end, ...) end
local function screen()
	if not gfn.show then return "?" end
	local ok, v = pcall(debug.getupvalue, gfn.show, 1)
	return ok and v or "?"
end
local function inBattle()
	return screen() == "Battle" and battleUI and battleUI.info and battleUI.info.stage ~= nil
end
local function battleOver()
	local s = battleUI and battleUI.snap
	return (s and s.r) or (battleUI and battleUI.resultOverlay and battleUI.resultOverlay.Visible)
end
local function leaveBattle()
	request("LeaveBattle")
	if gfn.show then pcall(gfn.show, "Lobby") end
end
fn.hookGame, fn.request, fn.screen, fn.inBattle = hookGame, request, screen, inBattle

-- battle results (the game shows the same numbers in its result panel)
local lastReward
local rewardConn = GameEvent.OnClientEvent:Connect(function(kind, data)
	if not alive() or kind ~= "BattleReward" or type(data) ~= "table" then return end
	lastReward = data
end)

-- ------------------------------------------------------------------ data
local function bossList()
	local out = {}
	if Catalog and Catalog.Bosses then
		for i, b in ipairs(Catalog.Bosses) do out[#out + 1] = {id = b.id, name = ("Boss %02d · %s"):format(i, tostring(b.name))} end
	else
		for i = 1, 10 do out[i] = {id = "world-boss-" .. i, name = ("Boss %02d"):format(i)} end
	end
	return out
end
local function bossName(id)
	for _, b in ipairs(bossList()) do if b.id == id then return b.name end end
	return tostring(id)
end
local function wanted(id)
	for _, x in ipairs(type(e.bosses) == "table" and e.bosses or {}) do if x == id or x == bossName(id) then return true end end
	return false
end

-- ------------------------------------------------------------------ in-battle player (AUTO when the game allows it)
local lastSend, lastAutoTry = 0, 0
local function playTick()
	local ui = battleUI
	local s, info = ui and ui.snap, ui and ui.info
	if not (s and info) or s.r then return end
	if os.clock() - lastSend < 0.25 then return end   -- stay well under the server's 6 requests / s
	if e.speed and e.speed > 0 and info.allowSpeed and s.sp ~= e.speed then
		lastSend = os.clock(); send(Req.SetSpeed, e.speed) return
	end
	if not info.autoLocked then
		if not s.au and os.clock() - lastAutoTry > 2 then lastAutoTry = os.clock(); lastSend = os.clock(); send(Req.SetAuto, true) end
		return
	end
	if not e.autoPlay then return end
	-- AUTO is locked for this account: press the cards like a player would
	local m = tonumber(s.m) or 0
	local cheapest = math.huge
	for slot = 1, 6 do
		local card, cost = info.cards and info.cards[slot], info.costs and tonumber(info.costs[slot])
		if card and cost then
			cheapest = math.min(cheapest, cost)
			local cd = s.cd and tonumber(s.cd[slot]) or 0
			if cd <= 0 and m >= cost then
				lastSend = os.clock(); send(Req.Deploy, slot); st.deploys += 1
				return
			end
		end
	end
	-- nothing to play right now: raise the mineral level when it leaves enough for the cheapest card soon after
	local mu = tonumber(s.mu) or 0
	if mu > 0 and m >= mu and (m - mu >= cheapest or m >= (tonumber(s.mc) or math.huge) * 0.95 or cheapest == math.huge) then
		lastSend = os.clock(); send(Req.UpgradeMineral); st.upgrades += 1
	end
end
task.spawn(function()
	while alive() do
		pcall(function() if e.farm and inBattle() then playTick() end end)
		task.wait(0.05)
	end
end)

-- ------------------------------------------------------------------ choose what to fight
local bossLoss = {streak = 0, skipUntil = 0, boss = nil}
local bossCount = {}
local function bossTarget()
	if not e.boss then return nil, "ปิดตีบอสอยู่" end
	if os.clock() < bossLoss.skipUntil then return nil, ("แพ้บอสติดกัน → พักบอส %d วิ"):format(math.ceil(bossLoss.skipUntil - os.clock())) end
	local info = request("WorldBossInfo")
	if not (info and info.ok) then return nil, "อ่านข้อมูลบอสไม่ได้" end
	local id = info.active
	local runs = info.runs and info.runs[id] or 0
	st.bossInfo = ("ตอนนี้: %s · Runs %s · เพชรวันนี้ %s/%s"):format(bossName(id), tostring(runs), tostring(info.gemsToday or 0), tostring(info.gemCap or "?"))
	if not id then return nil, "ไม่มีบอสออก" end
	if not wanted(id) then return nil, bossName(id) .. " ไม่ได้เลือกไว้" end
	if e.bossUntil == "cap" and info.gemCap and (info.gemsToday or 0) >= info.gemCap then return nil, "เพชรบอสวันนี้ครบแล้ว" end
	local limit = tonumber(e.bossUntil)
	if limit and (bossCount[id] or 0) >= limit then return nil, ("ตี %s ครบ %d รอบแล้ว"):format(bossName(id), limit) end
	return id
end
local function infinityTarget()
	local info = request("InfinityInfo")
	local maps = info and info.maps
	if type(maps) ~= "table" then return nil, "อ่านข้อมูล Infinity ไม่ได้" end
	local pick = tonumber(e.infMap) or 0
	if pick > 0 then
		local m = maps[pick]
		if m and m.unlocked then return pick, m.name end
		return nil, ("Infinity แมพ %d ยังไม่ปลด"):format(pick)
	end
	local best
	for _, m in ipairs(maps) do if m.unlocked then best = m end end
	if best then return best.index, best.name end
	return nil, "ยังไม่ปลด Infinity"
end
-- Garden gates: request("GateInfo") -> {ok, cleared, gate = {kind = "blue"/"red", open, cycle, closesAt, nextAt, now}}.
-- A gate is open ~3 min every 20 min and pays one win per cycle (cleared = true after it). The garden's
-- ENTER GATE button calls the client's enterGate(kind) = request("EnterGate", kind).
local gateCache = {at = -100, info = nil}
local gateTries, gateFails = {}, {}
local function gateInfo(force)
	if force or os.clock() - gateCache.at > 8 then
		gateCache.at = os.clock()
		local r = request("GateInfo")
		if type(r) == "table" and r.ok ~= false then gateCache.info = r end
	end
	return gateCache.info
end
local function gateTarget()
	if not e.gate then return nil, "ปิดอยู่" end
	local r = gateInfo()
	local g = r and r.gate
	if type(g) ~= "table" then return nil, "อ่านข้อมูลประตูไม่ได้" end
	local now = tonumber(g.now) and (g.now + (os.clock() - gateCache.at)) or os.time()
	local name = g.kind == "red" and "Red Gate" or "Blue Gate"
	if not (g.open and now < (tonumber(g.closesAt) or 0)) then
		local wait = math.max(0, math.floor((tonumber(g.nextAt) or now) - now))
		st.gateInfo = ("ประตูถัดไปใน %d:%02d"):format(wait // 60, wait % 60)
		if wait <= 0 then gateCache.at = -100 end
		return nil, st.gateInfo, nil, wait
	end
	local left = math.max(0, math.floor((tonumber(g.closesAt) or now) - now))
	st.gateInfo = ("%s เปิดอยู่ · ปิดใน %d:%02d%s"):format(name, left // 60, left % 60, r.cleared and " · รอบนี้ชนะแล้ว" or "")
	if r.cleared then return nil, name .. " รอบนี้ชนะแล้ว" end
	if e.gateKinds == "red" and g.kind ~= "red" then return nil, name .. " ไม่ได้เลือกไว้" end
	if left < 20 then return nil, name .. " ใกล้ปิดแล้ว" end
	if (gateTries[g.cycle] or 0) >= 2 then return nil, name .. " แพ้ 2 ครั้งในรอบนี้แล้ว" end
	if (gateFails[g.cycle] or 0) >= 5 then return nil, name .. " เข้าไม่ได้ 5 ครั้งในรอบนี้" end
	return g.kind, name, g.cycle
end
fn.gateInfo, fn.gateTarget = gateInfo, gateTarget

-- The server only lets you in when your garden avatar stands at the portal ("Walk up to the gate first.").
-- The garden is server-driven: join with EnterSocialRoom, steer with SocialRoom:FireServer(direction Vector2)
-- like the arrow keys do, read our x/y from the room updates. In range = ((dx/48)^2 + (dy/17)^2 <= 9).
local SocialRoom = Remotes:WaitForChild("SocialRoom")
local GardenMap do local ok, m = pcall(function() return require(G2.Config.GardenMap) end) GardenMap = ok and m or nil end
-- The garden floor is GardenMap.streets (5 rectangles); gates sit on 8 spots all over it, so a straight line
-- toward a far spot runs into a corner. BFS over a 20-unit grid of GardenMap.canWalk, then follow it.
local function segmentClear(a, b)
	local d = b - a
	local n = math.max(1, math.ceil(d.Magnitude / 10))
	for i = 1, n do if not GardenMap.canWalk(a + d * (i / n)) then return false end end
	return true
end
local function gatePath(from, goal, isGoal)
	if not (GardenMap and GardenMap.canWalk) then return nil end
	local C = 20
	local W, H = math.floor((GardenMap.width or 3000) / C), math.floor((GardenMap.height or 2000) / C)
	local function key(i, j) return j * (W + 1) + i end
	local function pt(i, j) return Vector2.new(i * C, j * C) end
	local si, sj = math.floor(from.X / C + 0.5), math.floor(from.Y / C + 0.5)
	if not GardenMap.canWalk(pt(si, sj)) then   -- snap the start onto the nearest walkable cell
		local best, bd
		for di = -3, 3 do for dj = -3, 3 do
			if GardenMap.canWalk(pt(si + di, sj + dj)) and (not bd or di * di + dj * dj < bd) then best, bd = {si + di, sj + dj}, di * di + dj * dj end
		end end
		if not best then return nil end
		si, sj = best[1], best[2]
	end
	local prev, q, head = {[key(si, sj)] = false}, {{si, sj}}, 1
	local found
	while q[head] do
		local c = q[head]; head += 1
		if isGoal(pt(c[1], c[2])) then found = c break end
		for _, d in ipairs({{1, 0}, {-1, 0}, {0, 1}, {0, -1}, {1, 1}, {1, -1}, {-1, 1}, {-1, -1}}) do
			local i, j = c[1] + d[1], c[2] + d[2]
			local k = key(i, j)
			if i >= 0 and j >= 0 and i <= W and j <= H and prev[k] == nil and GardenMap.canWalk(pt(i, j))
				and (d[1] == 0 or d[2] == 0 or (GardenMap.canWalk(pt(c[1] + d[1], c[2])) and GardenMap.canWalk(pt(c[1], c[2] + d[2])))) then
				prev[k] = c
				q[#q + 1] = {i, j}
			end
		end
	end
	if not found then return nil end
	local path, c = {}, found
	while c do table.insert(path, 1, pt(c[1], c[2])); c = prev[key(c[1], c[2])] end
	return path
end
fn.gatePath = gatePath

local function walkToGate(kind, spot)
	local r = request("EnterSocialRoom")
	if not (type(r) == "table" and r.ok) then return false, "เข้าสวนไม่ได้" end
	local pos
	local function readRoom(room)
		if type(room) ~= "table" then return end
		for _, a in pairs(room) do
			if type(a) == "table" and tonumber(a.id) == plr.UserId and tonumber(a.x) and tonumber(a.y) then pos = Vector2.new(a.x, a.y) end
		end
	end
	readRoom(r.room)
	local conn = SocialRoom.OnClientEvent:Connect(function(room) readRoom(room) end)
	local target
	pcall(function()
		local name = kind == "red" and "RedPortal" or "BluePortal"
		local at = GardenMap.setGate(kind, spot, true)
		for _, p in pairs(GardenMap.portals) do if p.name == name then target = p.point end end
		target = target or (typeof(at) == "Vector2" and at)
	end)
	if not (target and pos) then conn:Disconnect() return false, "หาตำแหน่งประตูไม่เจอ" end
	local function nearAt(p, lim) local d = p - target return (d.X / 48) ^ 2 + (d.Y / 17) ^ 2 <= lim end
	local function near() return nearAt(pos, 6) end
	local gname = kind == "red" and "Red Gate" or "Blue Gate"
	local path, wp = gatePath(pos, target, function(p) return nearAt(p, 4) end), 1
	local t0, lastPos, lastMove, replans = os.clock(), pos, os.clock(), 0
	while alive() and not near() and os.clock() - t0 < 90 do
		-- follow the street path; skip waypoints already reached
		while path and path[wp] and ((path[wp] - pos).Magnitude < 22 or (path[wp + 1] and GardenMap and segmentClear(pos, path[wp + 1]))) and wp < #path do wp += 1 end
		local aim = path and path[wp] or target
		local dir = aim - pos
		dir = dir.Magnitude > 0 and dir.Unit or Vector2.zero
		if (pos - lastPos).Magnitude > 4 then lastPos, lastMove = pos, os.clock() end
		if os.clock() - lastMove > 1.5 and replans < 6 then   -- stuck: plan again from where the server says we are
			replans += 1
			path, wp, lastMove = gatePath(pos, target, function(p) return nearAt(p, 4) end), 1, os.clock()
		end
		st.act = ("เดินไป %s (%d)%s"):format(gname, math.floor((target - pos).Magnitude), path and "" or " · หาทางไม่เจอ เดินตรง")
		SocialRoom:FireServer(dir)
		task.wait(0.06)
	end
	SocialRoom:FireServer(Vector2.zero)
	conn:Disconnect()
	return near(), near() and "ถึงประตูแล้ว" or ("เดินไม่ถึง %s (เหลือ %d)"):format(gname, math.floor((target - pos).Magnitude))
end
fn.walkToGate = walkToGate

local storyLoss = {streak = 0, skipUntil = 0}
local function storyTarget()
	local info = request("StageInfo")
	local stages = info and info.stages
	if type(stages) ~= "table" then return nil, "อ่านข้อมูลด่านไม่ได้" end
	local function byId(id)
		for _, s in ipairs(stages) do
			if s.id == id then return s.unlocked ~= false and s or nil, s.name end
			if s.extremeId == id then return s.extremeOpen and s or nil, (s.name or id) .. " (Extreme)" end
		end
	end
	if e.story == "next" and os.clock() >= storyLoss.skipUntil then
		local s, nm = byId(info.next)
		if s then return info.next, nm end
	elseif e.story == "next" then
		local best
		for _, s in ipairs(stages) do if (tonumber(s.clears) or 0) > 0 then best = s end end
		if best then return best.id, best.name .. " (ด่านถัดไปยังตีไม่ผ่าน)" end
	elseif e.story ~= "top" then
		local s, nm = byId(e.story)
		if s then return e.story, nm end
		return nil, tostring(e.story) .. " ยังไม่ปลด"
	end
	local top
	for _, s in ipairs(stages) do if s.unlocked ~= false then top = s end end
	if top then return top.id, top.name end
	return nil, "ไม่มีด่านที่ปลด"
end

-- ------------------------------------------------------------------ one battle: start, play, wait, leave
local BATTLE_LIMIT = 900
local watch
local function fight(kind, target, label)
	lastReward = nil
	st.act = "เริ่ม " .. label
	local oldSnap = battleUI and battleUI.snap
	local ok, err = pcall(function()
		if kind == "gate" then
			local g = gateCache.info and gateCache.info.gate
			local ok2, why = walkToGate(target, g and g.spot)
			if not ok2 then error(why) end
			task.wait(0.3)
			if gfn.enterGate then
				if not gfn.enterGate(target) then error("เกมไม่ให้เข้าประตู") end
			else
				local r = request("EnterGate", target)
				if not (r and r.ok) then error(tostring(r and r.err or "EnterGate failed")) end
				if not r.countdown and gfn.show then gfn.show("Battle") end
			end
		elseif kind == "boss" then gfn.startWorldBoss(target)
		elseif kind == "infinity" then gfn.startInfinity(target)
		else gfn.startStory(target) end
	end)
	if not ok then st.err = os.date("%H:%M ") .. tostring(err) return false end
	-- the previous battle's snapshot (its result, its distance) stays until the new battle's first one arrives
	-- (every snapshot is a new table): only count this battle as started once a new one is in
	local function fresh()
		if not inBattle() then return false end
		local sn = battleUI.snap
		return sn ~= nil and sn ~= oldSnap and not sn.r and (tonumber(sn.t) or 0) < 30
			and not (battleUI.resultOverlay and battleUI.resultOverlay.Visible)
	end
	local t0 = os.clock()
	local startWait = kind == "gate" and 25 or 10   -- a gate can open with a short countdown first
	while alive() and os.clock() - t0 < startWait and not fresh() do task.wait(0.1) end
	if not fresh() then st.act = "เข้า " .. label .. " ไม่ได้ (ดูข้อความของเกม)"; return false end
	lastReward = nil
	return watch(kind, label)
end
fn.fight = fight
watch = function(kind, label)
	st.act = "กำลังสู้: " .. label
	local t0 = os.clock()
	local limit = kind == "infinity" and math.huge or BATTLE_LIMIT
	-- Infinity: leaving through the game's LOBBY button keeps the run's rewards ("Menu keeps the rewards"),
	-- so stop at the chosen distance and start a fresh run, or step out when a picked world boss is up
	local cut, nextBossCheck, nextGateCheck = nil, os.clock() + 15, os.clock() + 5
	while alive() and e.farm and inBattle() and not battleOver() and os.clock() - t0 < limit do
		-- a picked gate opened: step out of Infinity (rewards are kept) or a story stage and go fight it
		if e.gate and (kind == "infinity" or kind == "story" or kind == "boss") and os.clock() >= nextGateCheck then
			nextGateCheck = os.clock() + 5
			local gk, gname = gateTarget()
			if gk then cut = gname .. " เปิด → ไปตีประตู" break end
		end
		if kind == "infinity" then
			local mt = battleUI.snap and tonumber(battleUI.snap.mt) or 0
			local stop = tonumber(e.infStop) or 0
			st.act = ("กำลังสู้: %s · %d m%s"):format(label, mt, stop > 0 and (" / " .. stop .. " m") or "")
			if stop > 0 and mt >= stop then cut = ("ถึง %d m"):format(mt) break end
			if e.boss and e.infBoss and os.clock() >= nextBossCheck then
				nextBossCheck = os.clock() + 20
				local id = bossTarget()
				if id then cut = bossName(id) .. " ออกแล้ว → ไปตีบอส" break end
			end
		end
		task.wait(0.2)
	end
	if not alive() then return false end
	if not e.farm then st.act = "ปิด Auto Farm กลางการต่อสู้ (ปล่อยให้สู้ต่อเอง)"; return false end
	if cut then
		st.act = label .. ": " .. cut .. " → ออกเก็บรางวัล"
		leaveBattle()
	end
	local tr = os.clock()
	while alive() and not lastReward and os.clock() - tr < 3 do task.wait(0.1) end
	local r = lastReward or {}
	local won = (cut ~= nil and kind ~= "boss") or r.won == true or (battleUI and battleUI.snap and battleUI.snap.r == "Victory")
	st.runs += 1
	if won then st.wins += 1 else st.losses += 1 end
	st.gems += tonumber(r.gems) or 0
	st.gold += tonumber(r.gold) or 0
	local dist = kind == "infinity" and battleUI.snap and battleUI.snap.mt
	st.last = ("%s · %s · %s%s · +%s Gems +%s Gold"):format(os.date("%H:%M"), label, cut or (kind == "infinity" and "จบรอบ" or won and "ชนะ" or "แพ้"),
		dist and (" · " .. tostring(dist) .. " m") or "", short(r.gems), short(r.gold))
	if not cut then task.wait(0.8); leaveBattle() end
	task.wait(1.2)
	return true, won, cut
end

local function farmStep()
	if inBattle() then
		-- a battle the player started (or one left over): play it out, then carry on
		local info = battleUI.info
		if battleOver() then leaveBattle(); task.wait(1.2) return end
		lastReward = nil
		watch(info.infinity and "infinity" or "other", "ด่านที่เปิดไว้ก่อน (" .. tostring(info.stage) .. ")")
		return
	end
	if screen() ~= "Lobby" then st.act = "รอกลับ Lobby (" .. tostring(screen()) .. ")"; return end
	local gk, gname, gcycle, gwait = gateTarget()
	if gk then
		local done, won = fight("gate", gk, gname)
		if done then
			st.gateRuns = (st.gateRuns or 0) + 1
			if won then st.gateWins = (st.gateWins or 0) + 1 else gateTries[gcycle] = (gateTries[gcycle] or 0) + 1 end
		else
			gateFails[gcycle] = (gateFails[gcycle] or 0) + 1   -- could not walk in / enter: try again while it is open
		end
		gateInfo(true)
		request("LeaveSocialRoom")
		if gfn.show and screen() ~= "Lobby" and not inBattle() then pcall(gfn.show, "Lobby") end
		return
	end
	-- the gate opens in a moment: stay in the lobby instead of starting something it would have to cut
	if e.gate and gwait and gwait <= 25 then st.act = ("รอประตูเปิด (%d วิ)"):format(gwait); task.wait(1) return end
	local id, why = bossTarget()
	if id then
		local done, won, cut = fight("boss", id, bossName(id))
		if done and not cut then
			st.bossRuns += 1
			bossCount[id] = (bossCount[id] or 0) + 1
			if won then bossLoss.streak = 0
			else
				bossLoss.streak += 1
				local lim = tonumber(e.bossLoseSkip) or 0
				if lim > 0 and bossLoss.streak >= lim then bossLoss.streak = 0; bossLoss.skipUntil = os.clock() + 1800 end
			end
		end
		return
	end
	st.bossWhy = why
	if e.fallback == "infinity" then
		local map, nm = infinityTarget()
		if map then fight("infinity", map, "Infinity · " .. tostring(nm)) return end
		st.act = nm
	elseif e.fallback == "story" then
		local sid, nm = storyTarget()
		if sid then
			local done, won = fight("story", sid, tostring(nm or sid))
			if done and e.story == "next" and os.clock() >= storyLoss.skipUntil then
				if won then storyLoss.streak = 0
				else
					storyLoss.streak += 1
					if storyLoss.streak >= 3 then storyLoss.streak = 0; storyLoss.skipUntil = os.clock() + 1800 end
				end
			end
			return
		end
		st.act = nm
	else
		st.act = "ไม่มีบอสที่เลือก (" .. tostring(why) .. ") · ไม่ได้ตั้งให้ฟามอย่างอื่น"
	end
end

task.spawn(function()   -- farm
	while alive() do
		local ok, err = pcall(function()
			if not e.farm then st.act = "ปิด Auto Farm อยู่"; return end
			if not hookGame() then st.act = "รอเกมโหลด"; return end
			farmStep()
		end)
		if not ok then st.err = os.date("%H:%M ") .. tostring(err) end
		task.wait(0.3)
	end
end)

-- ------------------------------------------------------------------ claims
task.spawn(function()
	local nextQuest, nextIndex = 0, 0
	while alive() do
		pcall(function()
			if not (e.quest or e.index) or inBattle() then return end
			if e.quest and os.clock() >= nextQuest then
				nextQuest = os.clock() + 20
				local p = request("LobbyProgress")
				if type(p) == "table" then
					-- same as each CLAIM REWARD button: ClaimLobbyReward(kind, id); the Main tab is "missions" in the data
					local KINDS = {{"daily", {"daily"}, "Daily"}, {"missions", {"missions", "main"}, "Main"}, {"pass", {"pass"}, "Level"}}
					for _, k in ipairs(KINDS) do
						for _, q in ipairs(type(p[k[1]]) == "table" and p[k[1]] or {}) do
							if q.ready and not q.claimed and q.id then
								local done, why = false, nil
								for _, kind in ipairs(k[2]) do
									local r = request("ClaimLobbyReward", kind, q.id)
									if r and r.ok then done = true break end
									why = r and r.err
								end
								if done then
									st.quests += 1
									st.questLast = ("%s · %s: %s%s"):format(os.date("%H:%M"), k[3], tostring(q.title or q.id), (tonumber(q.gems) or 0) > 0 and (" +" .. q.gems .. " Gems") or "")
								else
									st.questLast = ("%s · เคลม %s ไม่ได้: %s"):format(os.date("%H:%M"), tostring(q.id), tostring(why))
								end
								task.wait(0.3)
							end
						end
					end
				end
			end
			if e.index and os.clock() >= nextIndex then
				nextIndex = os.clock() + 60
				local r = request("IndexClaimAll")
				local n = r and type(r.claimed) == "table" and #r.claimed or 0
				if r and r.ok and (n > 0 or (tonumber(r.gems) or 0) > 0) then
					st.index += n
					st.indexLast = ("%s · เคลม %d ตัว +%s Gems"):format(os.date("%H:%M"), n, short(r.gems))
				elseif r and r.err then
					st.indexLast = os.date("%H:%M") .. " · " .. tostring(r.err)
				end
			end
		end)
		task.wait(1)
	end
end)

-- ------------------------------------------------------------------ anti-AFK + reconnect
local idleConn, errConn
pcall(function() idleConn = plr.Idled:Connect(function()
	if not alive() or not e.antiAfk then return end
	pcall(function() VirtualUser:CaptureController(); VirtualUser:ClickButton2(Vector2.new()) end)
end) end)
local rejoining = false
pcall(function() errConn = GuiService.ErrorMessageChanged:Connect(function()
	task.wait(1)
	if rejoining or not e.reconnect or not alive() then return end
	local msg = ""
	pcall(function() msg = GuiService:GetErrorMessage() end)
	if msg == "" then return end
	if msg:lower():find("same account") then st.wd = "ไม่เข้าใหม่: บัญชีนี้ถูกเข้าจากที่อื่น"; return end
	rejoining = true
	st.wd = os.date("%H:%M ") .. "หลุด → กำลังเข้าเกมใหม่"
	task.spawn(function()
		while alive() and e.reconnect do
			pcall(function() TeleportService:Teleport(game.PlaceId, plr) end)
			task.wait(15)
		end
	end)
end) end)
task.spawn(function()
	while alive() do task.wait(1) end
	pcall(function() rewardConn:Disconnect() end)
	pcall(function() if idleConn then idleConn:Disconnect() end end)
	pcall(function() if errConn then errConn:Disconnect() end end)
end)

-- ------------------------------------------------------------------ UI
restoreCaps()
local okL, Lib = pcall(function()
	local src = getgenv().__TS_MACLIB or game:HttpGet("https://github.com/biggaboy212/Maclib/releases/latest/download/maclib.txt")
	return loadstring(src)()
end)
if not okL or not Lib then warn("[PixelRangers] MacLib failed: " .. tostring(Lib)) return end
if not alive() then return end
restoreCaps()
local Win = Lib:Window({Title = "Pixel Rangers", Subtitle = "Auto Boss + Infinity + Stage", DragStyle = 1, ShowUserInfo = true, AcrylicBlur = false})
getgenv().__PXRW = Win
-- the lobby's GARDEN door is a big TextButton right under where the window opens, and MacLib's background frames
-- don't sink input: a click on an empty part of the menu went through and walked the player into the Garden.
-- An invisible full-size button at the bottom of the window takes those clicks (its own buttons sit above it).
task.spawn(function()
	local roots = {game:GetService("CoreGui")}
	pcall(function() if gethui then table.insert(roots, 1, gethui()) end end)
	for _ = 1, 40 do
		for _, root in ipairs(roots) do
			for _, g in ipairs(root:GetChildren()) do
				if g:IsA("ScreenGui") then
					local mine = false
					for _, d in ipairs(g:GetDescendants()) do
						if d:IsA("TextLabel") and d.Text == "Pixel Rangers" then mine = true break end
					end
					local base = mine and g:FindFirstChild("Base", true)
					if base then
						local sinkBtn = Instance.new("TextButton")
						sinkBtn.Name = "ClickSink"
						sinkBtn.Text = ""
						sinkBtn.AutoButtonColor = false
						sinkBtn.BackgroundTransparency = 1
						sinkBtn.Size = UDim2.fromScale(1, 1)
						sinkBtn.ZIndex = 0
						sinkBtn.Parent = base
						base.Active = true
						return
					end
				end
			end
		end
		task.wait(0.25)
	end
end)
local TG = Win:TabGroup()
local Main = TG:Tab({Name = "Farm", Image = "rbxassetid://10723346959"})
local ClaimTab = TG:Tab({Name = "Claim", Image = "rbxassetid://10723346959"})
local Settings = TG:Tab({Name = "Settings", Image = "rbxassetid://10734950309"})
local function toggle(sec, name, key, flag)
	sec:Toggle({Name = name, Default = e[key], Callback = function(v) e[key] = v; sv() end}, flag)
end
local function dropdown(sec, name, key, flag, opts)   -- opts = {{label, value}, ...}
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
local function picked(v)
	local out = {}
	for k, on in pairs(type(v) == "table" and v or {}) do
		local label = type(k) == "number" and on or (on and k)
		if type(label) == "string" then out[#out + 1] = label end
	end
	return out
end

-- data for the dropdowns (read once at load; reopen the script after unlocking more)
hookGame()
local infOpts = {{"Auto: แมพสูงสุดที่ปลดแล้ว", 0}}
pcall(function()
	local info = request("InfinityInfo")
	for _, m in ipairs(info and info.maps or {}) do
		infOpts[#infOpts + 1] = {("%d · %s (%s)%s"):format(m.index, tostring(m.name), tostring(m.difficulty), m.unlocked and "" or " · ล็อก"), m.index}
	end
end)
local storyOpts = {{"Auto: ด่านถัดไปที่ยังไม่ผ่าน (แพ้ 3 ครั้ง → ด่านที่ผ่านแล้ว 30 นาที)", "next"}, {"Auto: ด่านสูงสุดที่ปลดแล้ว", "top"}}
pcall(function()
	local info = request("StageInfo")
	for _, s in ipairs(info and info.stages or {}) do
		storyOpts[#storyOpts + 1] = {("%s · %s%s"):format(tostring(s.id), tostring(s.name), s.unlocked == false and " · ล็อก" or ""), s.id}
	end
	for _, s in ipairs(info and info.stages or {}) do
		if s.extremeId then storyOpts[#storyOpts + 1] = {("%s · %s (Extreme)%s"):format(tostring(s.extremeId), tostring(s.name), s.extremeOpen and "" or " · ล็อก"), s.extremeId} end
	end
end)

local ML = Main:Section({Side = "Left"})
ML:Header({Text = "Auto Farm"})
toggle(ML, "Auto Farm", "farm", "PXRFarm")
ML:Header({Text = "World Boss"})
toggle(ML, "ตี World Boss", "boss", "PXRBoss")
do
	local labels, def = {}, {}
	for _, b in ipairs(bossList()) do
		labels[#labels + 1] = b.name
		if wanted(b.id) then def[#def + 1] = b.name end
	end
	restoreCaps()
	ML:Dropdown({Name = "บอสที่จะตี (เลือกได้หลายตัว)", Multi = true, Required = false, Options = labels, Default = def,
		Callback = function(v)
			local ids = {}
			for _, label in ipairs(picked(v)) do
				for _, b in ipairs(bossList()) do if b.name == label then ids[#ids + 1] = b.id end end
			end
			e.bosses = ids; sv()
		end}, "PXRBosses")
end
dropdown(ML, "ตีบอสจนกว่า", "bossUntil", "PXRBossUntil", {{"เพชรบอสวันนี้ครบ (700)", "cap"}, {"ตีไปเรื่อยๆ", "forever"}, {"ครบ 5 รอบ", 5}, {"ครบ 10 รอบ", 10}, {"ครบ 20 รอบ", 20}})
dropdown(ML, "แพ้บอสติดกัน → พัก 30 นาที", "bossLoseSkip", "PXRBossLose", {{"แพ้ 3 ครั้ง", 3}, {"แพ้ 1 ครั้ง", 1}, {"แพ้ 5 ครั้ง", 5}, {"ไม่พัก", 0}})
ML:Header({Text = "Garden Gate (ประตูแดง / ฟ้า)"})
toggle(ML, "ตีประตูตอนเปิด แล้วกลับลูปเดิม", "gate", "PXRGate")
dropdown(ML, "ประตูที่จะตี", "gateKinds", "PXRGateKinds", {{"Red Gate อย่างเดียว", "red"}, {"Red + Blue Gate", "both"}})
ML:Header({Text = "ตอนไม่มีบอสที่เลือก / ตีบอสเสร็จ"})
dropdown(ML, "ไปฟาม", "fallback", "PXRFallback", {{"Infinity", "infinity"}, {"Main Stage", "story"}, {"ไม่ฟาม (รอบอส)", "none"}})
dropdown(ML, "Infinity แมพ", "infMap", "PXRInf", infOpts)
restoreCaps()
ML:Input({Name = "Infinity: ถึงกี่เมตรแล้วออก + เริ่มรอบใหม่ (0 = สู้จนแพ้)", Placeholder = "1500", Default = tostring(e.infStop),
	AcceptedCharacters = "Numeric", CharacterLimit = 6, Callback = function(v)
		local n = tonumber(v)
		if n then e.infStop = math.max(0, math.floor(n)); sv() end
	end}, "PXRInfStop")
toggle(ML, "Infinity: บอสที่เลือกออก → ออกไปตีก่อนแล้วกลับมา", "infBoss", "PXRInfBoss")
dropdown(ML, "Main Stage ด่าน", "story", "PXRStory", storyOpts)
ML:Header({Text = "ในการต่อสู้"})
toggle(ML, "ลงตัวเองถ้า AUTO ของเกมล็อก", "autoPlay", "PXRAutoPlay")
dropdown(ML, "ความเร็วการต่อสู้", "speed", "PXRSpeed", {{"ไม่เปลี่ยน", 0}, {"x1", 1}, {"x2", 2}, {"x3", 3}})
ML:Label({Text = "บอสโลกออกทีละตัวแบบหมุนเวียน: ถ้าตัวที่ออกอยู่ตรงกับที่เลือก จะตีจนครบเงื่อนไข\nแล้วไปฟาม Infinity / Main Stage ต่อ พอบอสที่เลือกออกใหม่จะกลับมาตี\nAUTO ของเกมต้องเข้ากลุ่มก่อน ถ้ายังล็อก สคริปต์จะกดลงการ์ด + อัปแร่ให้เอง\nรายชื่อแมพ/ด่านอ่านตอนเปิดสคริปต์ ปลดใหม่แล้วเปิดสคริปต์ใหม่"})
local MR = Main:Section({Side = "Right"})
MR:Header({Text = "สถานะ"})
local stLbl = MR:Label({Text = "-"})

local CL = ClaimTab:Section({Side = "Left"})
CL:Header({Text = "Auto Claim"})
toggle(CL, "Auto Claim Quest (Daily + Main + รางวัลเลเวล)", "quest", "PXRQuest")
toggle(CL, "Auto Claim Index", "index", "PXRIndex")
CL:Label({Text = "เคลมเฉพาะอันที่ทำเสร็จแล้ว (เหมือนกด CLAIM ALL ในเกม)\nเช็กตอนอยู่ Lobby: เควสทุก 20 วิ · Index ทุก 60 วิ"})
local CR = ClaimTab:Section({Side = "Right"})
CR:Header({Text = "สถานะ"})
local clLbl = CR:Label({Text = "-"})

local S = Settings:Section({Side = "Left"})
S:Header({Text = "ทั่วไป"})
pcall(function() S:Keybind({Name = "ซ่อน / โชว์หน้าต่าง", Default = Enum.KeyCode.RightShift, onBinded = function(k) pcall(function() Win:SetKeybind(k) end) end}, "PXRKey") end)
toggle(S, "Anti-AFK (กันเตะ 20 นาที)", "antiAfk", "PXRAfk")
toggle(S, "Auto Reconnect", "reconnect", "PXRReconnect")
S:Label({Text = "ตั้งค่าเซฟที่: " .. SF})
pcall(function() Win:SetKeybind(Enum.KeyCode.RightShift) end)
pcall(function() Main:Select() end)

task.spawn(function()
	while alive() do
		pcall(function()
			restoreCaps()
			local ui = battleUI
			local s = ui and ui.snap
			local bat = inBattle() and s and ("แร่ %s/%s (Lv %s) · ลงไป %d ตัว · อัปแร่ %d ครั้ง%s"):format(tostring(s.m), tostring(s.mc), tostring(s.ml), st.deploys, st.upgrades,
				ui.info and ui.info.autoLocked and " · AUTO ล็อก (สคริปต์ลงเอง)" or " · ใช้ AUTO ของเกม") or "-"
			stLbl:UpdateName(("กำลังทำ: %s\nประตู: %s · ตีไป %d (ชนะ %d)\nบอส: %s%s\nการต่อสู้: %s\n\nสู้ไปแล้ว %d ครั้ง (ชนะ %d · แพ้ %d) · บอส %d ครั้ง\nได้ %s Gems · %s Gold\nล่าสุด: %s\nเชื่อมต่อ: %s%s"):format(
				st.act, e.gate and (st.gateInfo or "-") or "ปิดอยู่", st.gateRuns or 0, st.gateWins or 0, st.bossInfo, (st.bossWhy and not st.act:find("บอส", 1, true)) and ("\nไม่ตีบอสเพราะ: " .. st.bossWhy) or "", bat,
				st.runs, st.wins, st.losses, st.bossRuns, short(st.gems), short(st.gold), st.last, st.wd,
				st.err ~= "-" and ("\nผิดพลาด: " .. st.err) or ""))
			clLbl:UpdateName(("Quest: %s\nเคลมไปแล้ว %d อัน\nล่าสุด: %s\n\nIndex: %s\nเคลมไปแล้ว %d ตัว\nล่าสุด: %s"):format(
				e.quest and "เปิดอยู่" or "ปิดอยู่", st.quests, st.questLast, e.index and "เปิดอยู่" or "ปิดอยู่", st.index, st.indexLast))
		end)
		task.wait(1)
	end
end)
