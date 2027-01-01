-- CAN YOU SURVIVE ? (universe 10795589964, world 1 place 139816978666656) -- Auto Battle / Lobby / Fly-Noclip-Speed.
-- MacLib window, RightShift toggles it, settings persist (CanYouSurvive/state_<userId>.json). Every main toggle starts OFF.
--
-- How the game works (read from its own code, 2027-01-02):
--   Weapons fire on their own; the player only moves, faces (Kunai fly where the body faces), dashes, casts and picks blessings.
--   CombatRemotes.Snapshot = buffer, 10 bytes a foe: u16 id, i16 x/y/z (*50), u8 kind (CombatData.FoeOrder), u8 yaw.
--   Events.foe carries thrown stars; every ground warning sits in the list FoeFx.bossWarns reads (shape circle/line, t, time).
--   Status: start/stats/site/loot/offer/cast/gate/room/over. Choose:FireServer(index, offerId). Act: "Use" site, "Skill", "Awaken".
--   LobbyRemotes.Request:InvokeServer(action, arg) -> ok, result, state.

if game.GameId ~= 10795589964 then return end
getgenv().__CYS = (getgenv().__CYS or 0) + 1
local G = getgenv().__CYS
local function alive() return getgenv().__CYS == G end
pcall(function() if getgenv().__CYSW then getgenv().__CYSW:Unload() end end)
pcall(function() if getgenv().__CYSOFF then getgenv().__CYSOFF() end end)
for _, c in ipairs(getgenv().__CYSC or {}) do pcall(function() c:Disconnect() end) end
local conns = {}
getgenv().__CYSC = conns
local function on(sig, f) local c = sig:Connect(f); conns[#conns + 1] = c; return c end

local setIdentity = setthreadidentity or set_thread_identity or setidentity or setthreadcontext
local function restoreCaps() pcall(function() if setIdentity then setIdentity(8) end end) end

local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local HS = game:GetService("HttpService")
local Run = game:GetService("RunService")
local UIS = game:GetService("UserInputService")
local PFS = game:GetService("PathfindingService")
local plr = Players.LocalPlayer

local CR = RS:WaitForChild("CombatRemotes")
local Request = RS:WaitForChild("LobbyRemotes"):WaitForChild("Request")
local Changed = RS.LobbyRemotes:WaitForChild("Changed")
local CD = require(RS:WaitForChild("CombatData"))
local GD = require(RS:WaitForChild("GameData"))
local Trinkets = require(RS:WaitForChild("Trinkets"))
local Boxes = require(RS:WaitForChild("Boxes"))
local Forge = require(RS:WaitForChild("Forge"))
local FoeFx = require(RS:WaitForChild("FoeFx"))
local BossCue = require(RS:WaitForChild("BossCue"))
restoreCaps()

-- ------------------------------------------------------------------ settings
local DIR = "CanYouSurvive"
local SF = ("%s/state_%d.json"):format(DIR, plr.UserId)
local DEFAULTS = {auto = false, bless = false, cast = false, again = false,
	gems = true, chests = true, shrines = true, loot = true, boss = true, trial = false, revive = false, warp = false, hover = false, hoverH = 7,
	daily = false, boxes = false, equip = false, hatch = false, merge = false, forge = false,
	summon = false, keep = 1000, reroll = false, rerollTo = "Mythic", world = false,
	fly = false, flySpeed = 60, noclip = false, speed = false, speedVal = 32, antiAfk = false}
local e = {}
pcall(function() if isfile and isfile(SF) then local t = HS:JSONDecode(readfile(SF)); if type(t) == "table" then e = t end end end)
for k, v in pairs(DEFAULTS) do if e[k] == nil then e[k] = v end end
e.hoverH = math.max(e.hoverH, 7) -- measured: under 7 studs the pack still hits, 7 and up it never did
local function sv()
	pcall(function()
		if makefolder and not isfolder(DIR) then makefolder(DIR) end
		writefile(SF, HS:JSONEncode(e))
	end)
end

local st = {runs = 0, best = 0, goal = "-", log = {}, lobby = "-"}
local function log(t)
	table.insert(st.log, 1, os.date("%H:%M:%S ") .. t)
	while #st.log > 9 do table.remove(st.log) end
end

-- ------------------------------------------------------------------ character
local function body()
	local c = plr.Character
	local r, h = c and c:FindFirstChild("HumanoidRootPart"), c and c:FindFirstChildOfClass("Humanoid")
	if r and h and h.Health > 0 then return r, h, c end
end
local function inField() return plr:GetAttribute("InField") == true end
local function fighting()
	return inField() and not plr:GetAttribute("RunSummary") and not plr:GetAttribute("Down") and not plr:GetAttribute("Viewing")
end
local function flat(v) return Vector3.new(v.X, 0, v.Z) end

-- ------------------------------------------------------------------ battle state, straight from the server messages
local B = {foes = {}, gems = {}, loot = {}, sites = {}, stars = {}, dead = {}, clock = 0, clockAt = 0, level = 0, kills = 0, spirit = 0, awake = 0,
	skillAt = 0, skill2At = 0, inside = false, gate = false, sealed = false, offer = nil, captains = {}}
local function wipe()
	B.foes, B.gems, B.loot, B.stars, B.dead, B.captains, B.offer = {}, {}, {}, {}, {}, {}, nil
end
local function clock() return B.clock + (workspace:GetAttribute("BattlePaused") and 0 or math.min(os.clock() - B.clockAt, 3)) end

on(CR.Snapshot.OnClientEvent, function(buf)
	local now = os.clock()
	for i = 0, buffer.len(buf) - 10, 10 do
		local id = buffer.readu16(buf, i)
		if not (B.dead[id] and now - B.dead[id] < 3) then
			local p = Vector3.new(buffer.readi16(buf, i + 2) / 50, buffer.readi16(buf, i + 4) / 50 + 3, buffer.readi16(buf, i + 6) / 50)
			local f = B.foes[id]
			if not f then f = {}; B.foes[id] = f end
			f.p, f.seen, f.kind = p, now, CD.FoeOrder[buffer.readu8(buf, i + 8)]
		end
	end
end)
on(CR.Events.OnClientEvent, function(a)
	local now = os.clock()
	for _, j in ipairs(a.foe or {}) do
		if j[1] == "star" then B.stars[j[2]] = {p = j[3], d = j[4], s = j[5], t = now, life = tonumber(j[6]) or 2}
		elseif j[1] == "starEnd" then B.stars[j[2]] = nil
		elseif j[1] == "boom" then B.dead[j[2]] = now; B.foes[j[2]] = nil end
	end
	for _, id in ipairs(a.dead or {}) do B.dead[id] = now; B.foes[id] = nil end
	for _, g in ipairs(a.gem or {}) do B.gems[g[1]] = {p = Vector3.new(g[2], g[3], g[4]), v = g[5] or 1} end
	for _, g in ipairs(a.got or {}) do B.gems[g[1]] = nil end
end)
local function putSite(s)
	local def = CD.Sites[s.id]
	local old = B.sites[s.id] or {}
	B.sites[s.id] = {id = s.id, at = s.at or old.at, kind = def and def.kind or s.kind or old.kind, tier = s.tier or old.tier, done = s.done,
		ready = os.clock() + (tonumber(s.wait) or 0), tries = old.tries or 0, skip = old.skip}
end
local H = {}
function H.start(a)
	wipe()
	B.sites, B.inside, B.gate, B.sealed, B.clock, B.clockAt = {}, false, a.gate == true, a.sealed == true, a.clock or 0, os.clock()
	B.skillAt, B.skill2At, B.spirit, B.awake = 0, 0, 0, 0
	for _, s in ipairs(a.sites or {}) do putSite(s) end
	for _, g in ipairs(a.gems or {}) do B.gems[g[1]] = {p = Vector3.new(g[2], g[3], g[4]), v = g[5] or 1} end
	st.runs += 1
	log("เริ่มรอบใหม่")
end
function H.stats(a)
	B.clock, B.clockAt, B.level, B.kills = a.clock or B.clock, os.clock(), a.level or 0, a.kills or 0
	B.spirit, B.awake = a.spirit or 0, a.awake or 0
	if B.clock >= (CD.Gate and CD.Gate.time or math.huge) then B.gate = true end
	st.best = math.max(st.best, B.clock)
end
function H.site(a) putSite(a) end
function H.loot(a) if a.id and a.p then B.loot[a.id] = {p = a.p, at = os.clock()} end end
function H.looted(a) if a.id then B.loot[a.id] = nil end end
function H.cast(a) if a.two then B.skill2At = os.clock() + a.time else B.skillAt = os.clock() + a.time end end
function H.awake() B.skillAt, B.skill2At = 0, 0 end
function H.captain(a) B.captains[a.id] = a.hp and a.hp > 0 and a.hp or nil end
function H.fallen(a) log(("ล้ม Captain ได้ %s ryo"):format(tostring(a.ryo))) end
function H.gate() B.gate = true; log("ประตูบอสเปิดแล้ว") end
function H.sealed(a) B.sealed = a.on == true end
function H.room(a) B.inside = true; if a.ready then wipe(); log("เข้าห้องบอสแล้ว") end end
function H.boss(a) B.boss = a end
function H.slain() B.boss = nil; log("บอสล้มแล้ว") end
function H.offer(a) B.offer = a; B.offerAt = os.clock() end
function H.chosen() B.offer = nil end
function H.over(a)
	wipe()
	B.sites, B.inside, B.gate, B.boss = {}, false, false, nil
	log(("จบรอบ %d:%02d · ฆ่า %s · +%s ryo%s"):format((a.time or 0) // 60, (a.time or 0) % 60, tostring(a.kills), tostring(a.ryo), a.cleared and " · ชนะบอส" or ""))
end
on(CR.Status.OnClientEvent, function(a)
	local f = type(a) == "table" and H[a.kind]
	if f then local ok, err = pcall(f, a); if not ok then st.err = a.kind .. ": " .. tostring(err) end end
end)

-- loaded in the middle of a battle: take over the sites the game already knows
pcall(function()
	if not inField() then return end
	for _, c in ipairs(getconnections(CR.Status.OnClientEvent)) do
		local f = c.Function
		for _, u in pairs(f and debug.getupvalues(f) or {}) do
			if type(u) == "table" and type(rawget(u, "site")) == "function" then
				for _, t in pairs(debug.getupvalues(u.site)) do
					if type(t) == "table" then
						for id, v in pairs(t) do
							if type(v) == "table" and type(v.site) == "table" and v.site.at then
								B.sites[id] = {id = id, at = v.site.at, kind = v.site.kind, tier = v.tier, done = v.done, ready = 0, tries = 0}
							end
						end
					end
				end
			end
		end
	end
end)
restoreCaps()
local warns
do local ok, v = pcall(debug.getupvalue, FoeFx.bossWarns, 1); if ok and type(v) == "table" then warns = v end end

-- ------------------------------------------------------------------ steering: 24 directions + standing still, cheapest one wins
local DIRS = {}
for i = 0, 23 do local a = i / 24 * 2 * math.pi; DIRS[i + 1] = Vector3.new(math.cos(a), 0, math.sin(a)) end
local ray = RaycastParams.new()
ray.RespectCanCollide = true
local STEPS = {0.2, 0.45, 0.8, 1.3}

local nav = {dir = Vector3.zero, face = nil, cost = 0}
local function near(me, reach)
	local out, now = {}, os.clock()
	for id, f in pairs(B.foes) do
		if now - f.seen > 1.5 then B.foes[id] = nil
		elseif math.abs(f.p.Y - me.Y) < (reach > 60 and 25 or 9) then
			local d = flat(f.p - me).Magnitude
			if d < reach then out[#out + 1] = {p = f.p, d = d, kind = f.kind, def = CD.Foes[f.kind] or CD.Genin} end
		end
	end
	table.sort(out, function(a, b) return a.d < b.d end)
	return out
end
local function bossFoe()
	local b
	for _, f in pairs(B.foes) do
		local def = CD.Foes[f.kind]
		if def and def.heavy and f.kind ~= "Captain" and not string.find(f.kind, "Shade") then
			if not b or string.find(f.kind, "True") then b = f end
		end
	end
	return b
end

local function think(me, speed, goal, pull)
	local foes = near(me, 45)
	local now = os.clock()
	local ws = {}
	for _, w in ipairs(warns or {}) do
		if w.t < w.time + 0.1 and w.p and math.abs(w.p.Position.Y - me.Y) < 14 then
			ws[#ws + 1] = {w = w, left = math.max(0, w.time - w.t), c = w.p.CFrame}
		end
	end
	local stars = {}
	for id, s in pairs(B.stars) do
		local left = s.life - (now - s.t)
		if left <= 0 then B.stars[id] = nil else
			local p = s.p + s.d * s.s * (now - s.t)
			if flat(p - me).Magnitude < 45 then stars[#stars + 1] = {p = flat(p), v = flat(s.d * s.s), left = left} end
		end
	end
	ray.FilterDescendantsInstances = {plr.Character}
	local gdir = goal and flat(goal - me)
	gdir = gdir and gdir.Magnitude > 1 and gdir.Unit or nil
	local bestDir, bestCost, dashDir, dashCost = Vector3.zero, math.huge, nil, math.huge
	local stillThreat = 0
	for i = 0, #DIRS do
		local d = i == 0 and Vector3.zero or DIRS[i]
		local cost, free = 0, 60
		if i > 0 then
			local hit = workspace:Raycast(me, d * 16, ray)
			if hit and hit.Normal.Y < 0.5 then free = math.max(0, hit.Distance - 1.8) end
			local floor = workspace:Raycast(me + d * math.min(free, 6) + Vector3.new(0, 4, 0), Vector3.new(0, -22, 0), ray)
			if not floor then cost += 30 end
			if free < 4 then cost += (4 - free) * 2 elseif free < 12 then cost += (12 - free) * 0.06 end
		end
		local threat = 0
		for n = 1, math.min(#foes, 45) do
			local f = foes[n]
			local def = f.def
			local reach = math.max(def.reach, def.range and def.radius and def.damage == 0 and def.range or 0) + 1.5 + (def.wide or 0) * 0.5
			for k, t in ipairs(STEPS) do
				local p = me + d * math.min(speed * t, free)
				local gap = flat(p - f.p).Magnitude - def.speed * t * 0.85 - reach
				if gap < 9 then threat += math.min(3, math.exp(-gap / 2.6)) * (1.25 - k * 0.2) * (def.damage > 6 and 1.6 or 1) end
			end
		end
		local danger = 0
		for _, x in ipairs(ws) do
			local w = x.w
			local p = me + d * math.min(speed * math.max(x.left, 0.1), free)
			if w.shape == "circle" then
				local r = flat(p - x.c.Position).Magnitude
				if w.inner then
					if r > w.inner - 2 then danger += 7 + (r - w.inner) * 0.5 end
				elseif r < w.radius + 2 then danger += 7 + (w.radius + 2 - r) * 0.5 end
			elseif w.shape == "line" then
				local l = x.c:PointToObjectSpace(p)
				local side = w.width / 2 + 2.2 - math.abs(l.X)
				if side > 0 and l.Z < 3 and l.Z > -w.length - 3 then danger += 7 + side * 0.7 end
			end
		end
		for _, s in ipairs(stars) do
			local r, v = s.p - flat(me), s.v - d * speed
			local t = math.clamp(-r:Dot(v) / math.max(v:Dot(v), 0.01), 0, math.min(s.left, 1.1))
			local gap = (r + v * t).Magnitude
			if gap < 3.4 then danger += 4 + (3.4 - gap) end
		end
		if i == 0 then stillThreat = threat + danger end
		cost += threat + danger
		if gdir then cost -= d:Dot(gdir) * pull end
		if i > 0 then cost -= d:Dot(nav.dir) * 0.35 else cost += 0.25 end
		if cost < bestCost then bestDir, bestCost = d, cost end
		if i > 0 and free > 13 then
			local far, c = me + d * 16, 0
			for n = 1, math.min(#foes, 30) do local g = flat(far - foes[n].p).Magnitude; if g < 12 then c += (12 - g) * 0.2 end end
			c += danger
			if c < dashCost then dashDir, dashCost = d, c end
		end
	end
	nav.cost, nav.threat, nav.foes = bestCost, stillThreat, foes
	nav.dir, nav.dashDir, nav.dashCost = bestDir, dashDir, dashCost
end

-- the direction that puts the most enemies in front (Kunai and most skills go where the body faces)
local function bestFacing(me)
	local best, score = nil, 0
	for i, f in ipairs(nav.foes or {}) do
		if i > 14 then break end
		local to = flat(f.p - me)
		if to.Magnitude > 1 then
			local u, s = to.Unit, 0
			for n = 1, math.min(#nav.foes, 40) do
				local v = flat(nav.foes[n].p - me)
				local along = v:Dot(u)
				if along > 0 and (v - u * along).Magnitude < 2.5 + along * 0.12 then
					s += (nav.foes[n].def.heavy and 6 or 1) * (along < 14 and 1.6 or along < 30 and 1 or 0.5)
				end
			end
			if s > score then best, score = u, s end
		end
	end
	return best
end

-- ------------------------------------------------------------------ where to go
local path = {points = nil, i = 1, at = 0, goal = nil, busy = false}
local function route(me, goal)
	if flat(goal - me).Magnitude < 14 and math.abs(goal.Y - me.Y) < 5 then path.goal = nil; return goal end
	if not path.busy and (not path.goal or (path.goal - goal).Magnitude > 5 or os.clock() - path.at > 2.5) then
		path.busy = true
		if path.goal and (path.goal - goal).Magnitude > 5 then path.points = nil end
		path.goal, path.at = goal, os.clock()
		task.spawn(function()
			local p = PFS:CreatePath({AgentRadius = 2.5, AgentHeight = 5, AgentCanJump = true, WaypointSpacing = 5})
			local ok = pcall(function() p:ComputeAsync(me, goal) end)
			if ok and p.Status == Enum.PathStatus.Success then path.points, path.i = p:GetWaypoints(), 2
			else path.points = nil; path.failed = os.clock() end
			path.busy = false
		end)
	end
	local pts = path.points
	if not pts then return goal end
	local bi, bd = path.i, math.huge
	for i = path.i, math.min(#pts, path.i + 8) do
		local d = flat(pts[i].Position - me).Magnitude + math.abs(pts[i].Position.Y - me.Y) * 0.5
		if d < bd then bi, bd = i, d end
	end
	path.i = bd < 5 and math.min(bi + 1, #pts) or bi
	local w = pts[path.i]
	if w and w.Action == Enum.PathWaypointAction.Jump and flat(w.Position - me).Magnitude < 6 then nav.jump = true end
	return w and w.Position or goal
end

local function pickGoal(me, hum)
	local now, hp = os.clock(), hum.Health / hum.MaxHealth
	if B.inside then
		local b = bossFoe()
		if b then
			local d = flat(b.p - me)
			if d.Magnitude > 17 then return b.p, 1.6, "ตีบอส" elseif d.Magnitude < 10 then return me - d, 0.8, "ตีบอส" end
			return me + d:Cross(Vector3.yAxis), 0.6, "วนตีบอส"
		end
		return CD.Boss and CD.Boss.at, 0.6, "ห้องบอส"
	end
	if e.boss and B.gate and not B.sealed and CD.Gate and hp > 0.45 then return CD.Gate.at, 2.4, "ไปประตูบอส", true end
	local best, score, pull, text, far = nil, 0, 1, "ล่อมอน", false
	if e.loot then
		for id, l in pairs(B.loot) do
			if now - l.at > 120 then B.loot[id] = nil else
				local s = 90 / (flat(l.p - me).Magnitude + 20)
				if s > score then best, score, pull, text, far = l.p, s, 2, "เก็บกล่องอาวุธ", true end
			end
		end
	end
	for _, s in pairs(B.sites) do
		if s.at and not s.done and now >= s.ready and not (s.skip and now < s.skip) then
			local w = s.kind == "Chest" and e.chests and ((s.tier == "Wooden" and (hp < 0.6 and 80 or 38)) or 75)
				or s.kind == "Shrine" and e.shrines and 42 or s.kind == "Trial" and e.trial and hp > 0.8 and 50
			if w then
				local v = w / (flat(s.at - me).Magnitude + 25)
				if v > score then best, score, pull, text, far = s.at, v, 1.9, s.kind == "Chest" and "ไปเปิดหีบ" or s.kind == "Shrine" and "ไปศาลบัฟ" or "ไป Trial", true; B.site = s end
			end
		end
	end
	if e.gems then
		local gb, gs = nil, 0
		local list = {}
		for _, g in pairs(B.gems) do if e.warp or math.abs(g.p.Y - me.Y) < 8 then local d = flat(g.p - me).Magnitude; if d < (e.warp and 250 or 70) then list[#list + 1] = {g = g, d = d} end end end
		for _, x in ipairs(list) do
			local s = x.g.v
			for n = 1, #list, math.max(1, #list // 30) do if (list[n].g.p - x.g.p).Magnitude < 9 then s += list[n].g.v * 0.5 end end
			for n = 1, math.min(#(nav.foes or {}), 20) do if flat(nav.foes[n].p - x.g.p).Magnitude < 7 then s *= 0.8 end end
			s = s / (x.d + 8)
			if s > gs then gb, gs = x.g.p, s end
		end
		if gb and math.min(1.6, gs * 3) > score then return gb, 1.5, "เก็บเพชรวิญญาณ", e.warp end
	end
	if best then return best, pull, text, far end
	-- nothing to fetch: stay in weapon range of the closest pack, drift back from the edges
	local f = nav.foes and nav.foes[1]
	if f and f.d > 15 then return f.p, 0.9, "ล่อมอน" end
	if flat(me).Magnitude > 75 and me.Y < 8 then return Vector3.new(0, me.Y, 0), 0.5, "ล่อมอน" end
	return nil, 0, "ล่อมอน"
end

-- float mode: hang over the thickest pack, drop down only for things that must be touched
local function hoverThink(me, hum)
	local ground = me - Vector3.yAxis * math.min(e.hoverH, 10)
	nav.foes = near(ground, 130)
	local goal, _, text, far = pickGoal(ground, hum)
	local up = Vector3.yAxis
	if goal and (far or text == "เก็บเพชรวิญญาณ") then
		st.goal = text
		local low = (text == "เก็บเพชรวิญญาณ" or text == "เก็บกล่องอาวุธ") and 4 or text == "ไปประตูบอส" and 2 or 8
		return goal + up * low
	end
	local b = bossFoe()
	if b then st.goal = "ลอยตีบอส"; return b.p + up * e.hoverH end
	local best, score
	for i = 1, math.min(#nav.foes, 40) do
		local f, s = nav.foes[i], 0
		for n = 1, math.min(#nav.foes, 60) do if flat(nav.foes[n].p - f.p).Magnitude < 14 then s += nav.foes[n].def.heavy and 6 or 1 end end
		s = s / (1 + f.d / 60)
		if not score or s > score then best, score = f, s end
	end
	st.goal = "ลอยตีฝูงมอน"
	return best and best.p + up * e.hoverH or ground + up * e.hoverH
end

-- ------------------------------------------------------------------ inputs the game itself listens to
local function press(name)
	local a = RS:FindFirstChild("ActionInput")
	a = a and a:FindFirstChild(name)
	if not a then return false end
	local ok = pcall(function() a:Fire(true); task.delay(0.05, function() pcall(function() a:Fire(false) end) end) end)
	restoreCaps()
	return ok
end
local dashAt, skillTry, useAt, stuck = 0, 0, 0, {p = Vector3.zero, t = 0}
local function manual()
	if UIS:GetFocusedTextBox() then return false end
	for _, k in ipairs({"W", "A", "S", "D"}) do if UIS:IsKeyDown(Enum.KeyCode[k]) then return true end end
	return false
end
local function driving() return e.auto and not e.fly and fighting() and not plr:GetAttribute("Choosing") and not manual() end

task.spawn(function()
	while alive() do
		local ok, err = pcall(function()
			local r, h, c = body()
			nav.on = r ~= nil and driving() and not r.Anchored
			if not r or not fighting() then return end
			local me = r.Position
			if not nav.on or not e.hover then nav.hover = nil end
			if nav.on and e.hover then
				nav.hover = hoverThink(me, h)
				nav.dir = Vector3.zero
				nav.face = bestFacing(me)
			elseif nav.on then
				local goal, pull, text, far = pickGoal(me, h)
				st.goal = text
				if e.warp and goal and far and (goal - me).Magnitude > 14 and os.clock() > (nav.warpAt or 0) then
					nav.warpAt = os.clock() + 0.3
					local side = flat(me - goal)
					side = text ~= "ไปประตูบอส" and side.Magnitude > 1 and side.Unit * 4 or Vector3.zero
					r.CFrame = CFrame.new(goal + side + Vector3.new(0, 3.2, 0)) * r.CFrame.Rotation
					me = r.Position
				end
				local step = goal and far and route(me, goal) or goal
				think(me, h.WalkSpeed, step, pull or 0)
				nav.face = bestFacing(me)
				local now = os.clock()
				-- wedged against something: hop
				if nav.dir.Magnitude > 0 and now - stuck.t > 0.9 then
					if flat(me - stuck.p).Magnitude < 2.5 and stuck.t > 0 then
						nav.jump = true
						if B.site and far and now - (path.failed or 0) < 3 then B.site.skip = now + 25 end
					end
					stuck.p, stuck.t = me, now
				end
				if nav.jump or BossCue.say == "Jump now" then nav.jump = false; h.Jump = true end
				if nav.dashDir and now > dashAt and nav.cost > 3.2 and nav.dashCost < nav.cost * 0.6 then
					dashAt = now + CD.Dash.cooldown + 0.1
					nav.dir = nav.dashDir
					h:Move(nav.dashDir, false)
					task.delay(0.03, press, "Dash")
				end
			else
				nav.foes = near(me, 45)
			end
			if nav.on then
				-- chests, shrines, trial: in reach -> use
				local now = os.clock()
				if now > useAt then
					for _, s in pairs(B.sites) do
						local want = s.kind == "Chest" and e.chests or s.kind == "Shrine" and e.shrines or s.kind == "Trial" and e.trial and s == B.site
						if want and s.at and not s.done and now >= s.ready and flat(s.at - me).Magnitude <= CD.SiteReach and math.abs(s.at.Y - me.Y) < 11 then
							useAt = now + 0.45
							CR.Act:FireServer("Use", s.id)
							s.tries += 1
							if s.tries % 8 == 0 then s.skip = now + 30 end
							break
						end
					end
				end
			end
			if e.cast and not workspace:GetAttribute("BattlePaused") and not plr:GetAttribute("Choosing") then
				local now, close, big = os.clock(), 0, false
				for _, f in ipairs(nav.foes or {}) do
					if f.d < 24 then close += 1 end
					if f.def.heavy and f.d < 24 then big = true end
				end
				if now > skillTry and (close >= 6 or big) then
					if now >= B.skillAt and press("Skill") then skillTry = now + 0.5
					elseif now >= B.skill2At and c:GetAttribute("Hero2") and press("Skill2") then skillTry = now + 0.5 end
				end
				if B.spirit >= 1 and B.awake <= 0 and now > (B.wakeTry or 0) and (close >= 14 or big) then
					B.wakeTry = now + 1
					press("Awaken")
				end
			end
		end)
		if not ok then st.err = tostring(err) end
		task.wait(0.07)
	end
end)

-- PlayerModule writes its own Move every frame at Input priority; ours goes right after it
local BIND = "CYSMove" .. G
Run:BindToRenderStep(BIND, Enum.RenderPriority.Input.Value + 5, function()
	if not alive() then pcall(function() Run:UnbindFromRenderStep(BIND) end) return end
	local r, h = body()
	if nav.on and h and driving() then
		h:Move(nav.dir, false)
		h.AutoRotate = false
		nav.turned = h
		local want = nav.face or (nav.dir.Magnitude > 0 and nav.dir) or nil
		if want then
			local now = flat(r.CFrame.LookVector)
			now = now.Magnitude > 0.01 and now.Unit or want
			local a = math.atan2(now:Cross(want).Y, now:Dot(want))
			a = math.clamp(a, -0.28, 0.28)
			if math.abs(a) > 0.02 then r.CFrame = r.CFrame * CFrame.Angles(0, a, 0) end
		end
	elseif nav.turned then
		nav.turned.AutoRotate = true
		nav.turned = nil
	end
end)

-- ------------------------------------------------------------------ blessings
local WORTH = {haste = 10, damage = 10, size = 6, crit = 6, speed = 4, hp = 5, pull = 4,
	rain = 14, pierce = 9, bounce = 13, home = 14, twin = 13, crescent = 13, fork = 14, echo = 17, volley = 18, pin = 8, reap = 10, reel = 14,
	haze = 10, cluster = 15, ember = 11, frost = 9, bloom = 16, lantern = 14, shadow = 5, swift = 5, star = 2, quick = 9, great = 10, sip = 12, ward = 15, thorn = 6}
local function cardScore(c)
	local base = CD.BlessingById[c.id]
	local s = WORTH[c.id] or 8
	if base and base.amount and c.amount then s *= c.amount / base.amount end
	local _, h = body()
	local hp = h and h.Health / h.MaxHealth or 1
	if c.id == "hp" and hp < 0.5 then s *= 2 end
	if c.id == "pull" and B.level < 8 then s *= 1.6 end
	return s
end
task.spawn(function()
	while alive() do
		task.wait(0.15)
		local o = B.offer
		if e.bless and o and type(o.choices) == "table" and os.clock() - B.offerAt > 0.5 and os.clock() > (B.pickAt or 0) then
			local bi, bs
			for i, c in ipairs(o.choices) do local ok, s = pcall(cardScore, c); s = ok and s or 1; if not bs or s > bs then bi, bs = i, s end end
			if bi then
				B.pickAt = os.clock() + 1.2
				if B.lastOffer ~= o.id then B.lastOffer = o.id; log("เลือกพร: " .. tostring(o.choices[bi].name or o.choices[bi].id)) end
				CR.Choose:FireServer(bi, o.id)
			end
		end
	end
end)

-- ------------------------------------------------------------------ lobby
local S, busy = nil, false
on(Changed.OnClientEvent, function(a) if type(a) == "table" and a.profile then S = a end end)
local function call(action, arg)
	while busy and alive() do task.wait(0.05) end
	busy = true
	local ok, res, extra, state = pcall(function() return Request:InvokeServer(action, arg) end)
	busy = false
	if ok and type(state) == "table" and state.profile then S = state end
	if not ok then return false, res end
	return res, extra
end
task.spawn(function() local ok, _, s = pcall(function() return Request:InvokeServer("Get") end); if ok and type(s) == "table" then S = s end end)

local LEAN = {Kunai = 5, SmokeBomb = 4.5, Kusarigama = 4.2, Talisman = 3.6, Tanto = 3, Shuriken = 2.2}
local function weaponScore(w)
	local s = CD.strength(w.level, w.rarity) * (LEAN[w.kind] or 3)
	for _, o in ipairs(w.options or {}) do
		local per = ({edge = 1, haste = 1, size = 0.6, crit = 0.7, brutal = 0.15, ember = 0.4, frost = 0.2, mend = 3, fortune = 0.05})[o.id] or 0
		s *= 1 + o.value * per / 100
	end
	return s
end
local function trinketScore(t)
	local s = 0
	for id, v in pairs(Trinkets.stats(t)) do
		s += v * (({power = 1, haste = 1, crit = 0.9, size = 0.7, hp = 0.7, guard = 1, speed = 0.9, skill = 0.5, brutal = 0.25, brink = 0.2, mend = 2, xp = 0.6, pull = 0.25, ryo = 0.3, dash = 0.2})[id] or 0)
	end
	return s
end
local function same(a, b) return CD.Makes.same(a, b) and a.rarity == b.rarity end

local last = {}
local function every(k, s) if os.clock() - (last[k] or -1e9) < s then return false end; last[k] = os.clock(); return true end
-- one action per visit; true = something was done, come straight back
local function lobbyStep()
	local p = S.profile
	if e.daily and p.daily and p.daily.last < (S.today or 0) and every("daily", 60) then
		if call("Daily") then log("รับของขวัญรายวัน") end
		return true
	end
	if e.boxes then
		for _, b in ipairs(p.boxes) do
			if not Boxes.full(p, b.kind) and every("box" .. b.id, 30) then
				local ok, r = call("OpenBox", b.id)
				if ok then log("เปิดกล่องได้ " .. tostring(type(r) == "table" and (Trinkets.info(r.kind) or {}).name or "ของ")) end
				return true
			end
		end
	end
	if e.hatch and (p.eggs or 0) > 0 and every("hatch", 5) then
		local ok, r = call("Hatch")
		if ok then log("ฟักไข่ได้ " .. tostring(type(r) == "table" and (r.pet or r.id) or "เพ็ท")) end
		return true
	end
	if e.merge then
		for _, src in ipairs({p.bag, p.trinkets.items}) do
			local gear = src == p.bag
			for _, a in ipairs(src) do
				if CD.nextTier(a.rarity) and not a.lock then
					local feed = {}
					for _, b in ipairs(src) do
						local pair = gear and same(a, b) or not gear and Trinkets.pair(a, b)
						local blocked = gear and CD.guard(p, b) or not gear and Trinkets.guard(p, b)
						if b.id ~= a.id and pair and not blocked then feed[#feed + 1] = b end
					end
					local score = gear and weaponScore or trinketScore
					table.sort(feed, function(x, y) return score(x) < score(y) end)
					if #feed >= CD.MergeNeeds and score(a) >= score(feed[1]) and every("merge" .. a.id, 20) then
						local with = {}
						for i = 1, CD.MergeNeeds do with[i] = feed[i].id end
						local ok = call(gear and "Merge" or "Trinket", {act = "merge", id = a.id, level = a.level, rarity = a.rarity, plus = a.plus, with = with})
						if ok then log(("รวม %s เป็นขั้น %s"):format(a.kind, CD.nextTier(a.rarity))) end
						return true
					end
				end
			end
		end
	end
	if e.equip then
		local list = table.clone(p.bag)
		table.sort(list, function(a, b) return weaponScore(a) > weaponScore(b) end)
		local want = {}
		for _, w in ipairs(list) do
			if #want >= CD.WeaponSlots then break end
			local dup = false
			for _, x in ipairs(want) do dup = dup or x.kind == w.kind end
			if not dup then want[#want + 1] = w end
		end
		for _, w in ipairs(want) do
			if not table.find(p.carried, w.id) and every("equip" .. w.id, 60) then
				if call("Equip", w.id) then log(("ใส่ %s %s Lv%d"):format(w.rarity, w.kind, w.level)) end
				return true
			end
		end
		for _, slot in ipairs(Trinkets.Order) do
			local b
			for _, t in ipairs(p.trinkets.items) do if Trinkets.Kinds[t.kind].slot == slot and (not b or trinketScore(t) > trinketScore(b)) then b = t end end
			if b and p.trinkets.worn[slot] ~= b.id and trinketScore(b) > 0 and every("wear" .. b.id, 60) then
				if call("Trinket", {act = "wear", id = b.id}) then log("ใส่ " .. Trinkets.Kinds[b.kind].name) end
				return true
			end
		end
	end
	if e.forge then
		for _, kind in ipairs({"Hero", "Pet"}) do
			local own, defs = kind == "Hero" and p.owned or p.pets, kind == "Hero" and GD.Heroes or GD.Pets
			for id in pairs(own) do
				if defs[id] then
					local stage, copies = Forge.of(p, kind, id)
					if Forge.can(stage, copies) and every("forge" .. id .. stage, 30) then
						if call("Forge", {kind = kind, id = id, stage = stage}) then log(("เสริม %s เป็น +%d"):format(id, stage + 1)) end
						return true
					end
				end
			end
		end
	end
	if e.world then
		local n = (p.world or 1) + 1
		local need = GD.worldNeeds(p, n)
		local ok = #need > 0
		for _, x in ipairs(need) do ok = ok and x.have >= x.goal end
		if ok and every("world", 30) then
			if call("OpenWorld", n) then log("ปลดล็อก " .. GD.Worlds[n].name) end
			return true
		end
	end
	if e.reroll and p.scrolls > 0 and p.owned[p.selected] then
		local t = GD.TraitById[p.owned[p.selected].trait or ""]
		if not (t and GD.Rarity[t.rarity].order >= GD.Rarity[e.rerollTo].order) then
			if call("Reroll", p.selected) then
				local now = GD.TraitById[S.profile.owned[p.selected].trait or ""]
				log(("สุ่ม Trait %s ได้ %s"):format(p.selected, now and now.name or "?"))
			end
			return true
		end
	end
	if e.summon and p.ryo - GD.SummonCost >= e.keep then
		local n = p.ryo - GD.SummonCost * 10 >= e.keep and 10 or 1
		local ok, r = call("Summon", n)
		if ok then
			local got = {}
			for _, x in ipairs(type(r) == "table" and (r.results or r) or {}) do if type(x) == "table" and x.hero then got[#got + 1] = x.hero end end
			log(("สุ่มฮีโร่ %d ครั้ง%s"):format(n, #got > 0 and ": " .. table.concat(got, ", ") or ""))
		end
		return true
	end
	return false
end
local function closeSummary()
	if not plr:GetAttribute("RunSummary") then return end
	for _, g in ipairs(plr.PlayerGui:GetDescendants()) do if g.Name == "RunOver" and g:IsA("GuiObject") then g.Visible = false end end
	plr:SetAttribute("RunSummary", nil)
end
task.spawn(function()
	while alive() do
		task.wait(0.6)
		local ok, err = pcall(function()
			if plr:GetAttribute("Down") and os.clock() > (B.downTry or 0) then
				B.downTry = os.clock() + 2
				if e.revive and (plr:GetAttribute("Item_revive") or 0) > 0 then CR.Act:FireServer("Revive")
				elseif e.again then CR.Act:FireServer("GiveUp") end
			end
			if not S or inField() then st.lobby = inField() and "กำลังสู้" or "รอข้อมูล"; B.readyAt = nil; return end
			if lobbyStep() then B.readyAt = nil; st.lobby = "กำลังจัดของ"; return end
			st.lobby = "ว่าง"
			if e.again and body() and not plr:GetAttribute("Viewing") then
				B.readyAt = B.readyAt or os.clock() + 2
				if os.clock() >= B.readyAt then
					closeSummary()
					B.readyAt = os.clock() + 6
					st.lobby = "เข้าสนาม"
					local good, why = call("Depart")
					if not good then log("เข้าสนามไม่ได้: " .. tostring(why)) end
				end
			end
		end)
		if not ok then st.err = tostring(err) end
	end
end)

-- ------------------------------------------------------------------ fly / noclip / speed
local mv = {solid = {}}
local function flyOff()
	if mv.lv then mv.lv:Destroy(); mv.lv = nil end
	if mv.at then mv.at:Destroy(); mv.at = nil end
end
local function clipOff()
	for p in pairs(mv.solid) do pcall(function() p.CanCollide = true end) end
	table.clear(mv.solid)
end
local function speedOff()
	if mv.hum and mv.base then pcall(function() mv.hum.WalkSpeed = mv.base end) end
	mv.hum, mv.base, mv.set = nil, nil, nil
end
on(Run.Stepped, function()
	if not alive() or not e.noclip then return end
	local c = plr.Character
	if not c then return end
	for _, p in ipairs(c:GetDescendants()) do
		if p:IsA("BasePart") and p.CanCollide then mv.solid[p] = true; p.CanCollide = false end
	end
end)
on(Run.Heartbeat, function(dt)
	if not alive() then return end
	local r, h = body()
	if not r then return end
	if nav.hover and driving() then
		local d = nav.hover - r.Position
		local step = e.warp and d.Magnitude or math.min(d.Magnitude, 90 * dt)
		if d.Magnitude > 0.05 then r.CFrame = r.CFrame + d.Unit * step end
		r.AssemblyLinearVelocity = Vector3.zero
	end
	if e.speed then
		if mv.hum ~= h then mv.hum, mv.base, mv.set = h, h.WalkSpeed, nil end
		if h.WalkSpeed ~= mv.set then mv.base = h.WalkSpeed; mv.set = e.speedVal; h.WalkSpeed = e.speedVal
		elseif mv.set ~= e.speedVal then mv.set = e.speedVal; h.WalkSpeed = e.speedVal end
	end
	if e.fly then
		if not mv.lv or mv.lv.Parent ~= r then
			flyOff()
			mv.at = Instance.new("Attachment", r)
			mv.lv = Instance.new("LinearVelocity")
			mv.lv.Attachment0, mv.lv.MaxForce, mv.lv.RelativeTo = mv.at, math.huge, Enum.ActuatorRelativeTo.World
			mv.lv.Parent = r
		end
		local cam, v = workspace.CurrentCamera.CFrame, Vector3.zero
		if not UIS:GetFocusedTextBox() then
			local function k(n) return UIS:IsKeyDown(Enum.KeyCode[n]) and 1 or 0 end
			v = cam.LookVector * (k("W") - k("S")) + cam.RightVector * (k("D") - k("A")) + Vector3.yAxis * (k("Space") - k("LeftControl"))
			if v.Magnitude < 0.1 and h.MoveDirection.Magnitude > 0.1 then v = h.MoveDirection end
		end
		mv.lv.VectorVelocity = v.Magnitude > 0.1 and v.Unit * e.flySpeed or Vector3.zero
	end
end)
getgenv().__CYSOFF = function()
	flyOff(); clipOff(); speedOff()
	pcall(function() Run:UnbindFromRenderStep(BIND) end)
	if nav.turned then pcall(function() nav.turned.AutoRotate = true end) end
end
pcall(function()
	local VU = game:GetService("VirtualUser")
	on(plr.Idled, function() if e.antiAfk then pcall(function() VU:CaptureController(); VU:ClickButton2(Vector2.new()) end) end end)
end)

-- ---------------------------------------------------------------------- UI
restoreCaps()
local okL, Lib = pcall(function()
	return loadstring(getgenv().__TS_MACLIB or game:HttpGet("https://github.com/biggaboy212/Maclib/releases/latest/download/maclib.txt"))()
end)
if not okL or not Lib then warn("[CYS] MacLib failed: " .. tostring(Lib)) return end
if not alive() then return end
local Win = Lib:Window({Title = "Can You Survive", Subtitle = "สู้เอง · หลบเอง · จัดของเอง", DragStyle = 1, ShowUserInfo = true, AcrylicBlur = false})
getgenv().__CYSW = Win
local TG = Win:TabGroup()
local Tabs = {
	Fight = TG:Tab({Name = "สู้", Image = "rbxassetid://10723407389"}),
	Lobby = TG:Tab({Name = "ล็อบบี้", Image = "rbxassetid://10723434711"}),
	Move = TG:Tab({Name = "เคลื่อนที่", Image = "rbxassetid://10734898355"}),
	Settings = TG:Tab({Name = "Settings", Image = "rbxassetid://10734950309"}),
}
local function setText(lbl, txt) restoreCaps(); pcall(function() lbl:UpdateName(txt) end) end
local function toggle(sec, name, key, after)
	return sec:Toggle({Name = name, Default = e[key], Callback = function(v) e[key] = v; sv(); if after then after(v) end end}, "CYS" .. key)
end
local function preset(sec, name, values, label, key)
	local opts, def = {}, 1
	for i, v in ipairs(values) do opts[i] = label(v); if v == e[key] then def = i end end
	sec:Dropdown({Name = name, Multi = false, Required = true, Options = opts, Default = def, Callback = function(v)
		if type(v) == "table" then for k, yes in pairs(v) do v = type(k) == "number" and yes or k break end end
		local i = table.find(opts, v)
		if i then e[key] = values[i]; sv() end
	end}, "CYS" .. key)
end
local function slider(sec, name, key, lo, hi)
	sec:Slider({Name = name, Default = e[key], Minimum = lo, Maximum = hi, DisplayMethod = "Round", Precision = 0,
		Callback = function(v) e[key] = math.floor(v + 0.5); sv() end}, "CYS" .. key)
end

local L = Tabs.Fight:Section({Side = "Left"})
L:Header({Text = "สู้อัตโนมัติ"})
toggle(L, "Auto เดินสู้ + หลบ + หันหน้าใส่มอน", "auto")
toggle(L, "Auto ใช้สกิล + Awaken", "cast")
toggle(L, "Auto เลือกพร (ใบที่แรงสุด)", "bless")
toggle(L, "Auto เข้าสนามใหม่เมื่อจบรอบ", "again")
L:Header({Text = "โหมด OP (เสี่ยงกว่าเดินปกติ)"})
toggle(L, "ลอยตีเหนือฝูงมอน (ปลอดภัยแต่ช้า · โดนแค่สกิล)", "hover")
slider(L, "└ ความสูง", "hoverH", 7, 20)
toggle(L, "วาร์ปเก็บเร็ว: หีบ / กล่อง / เพชร / ประตูบอส", "warp")
L:Header({Text = "ระหว่างเดินให้ทำอะไรบ้าง"})
toggle(L, "เก็บเพชรวิญญาณ", "gems")
toggle(L, "เก็บกล่องอาวุธที่ตก", "loot")
toggle(L, "เปิดหีบ", "chests")
toggle(L, "ใช้ศาลบัฟ", "shrines")
toggle(L, "เข้าประตูไปตีบอส (นาที 7:00)", "boss")
toggle(L, "รับ Trial Blade (มอนถึกขึ้น ได้ Scroll 2)", "trial")
toggle(L, "ใช้ Second life ที่มีตอนล้ม (ไม่ซื้อ)", "revive")
local R = Tabs.Fight:Section({Side = "Right"})
R:Header({Text = "สถานะ"})
local fightLbl = R:Label({Text = "-"})
R:Header({Text = "ล่าสุด"})
local logLbl = R:Label({Text = "-"})

local LL = Tabs.Lobby:Section({Side = "Left"})
LL:Header({Text = "ของฟรี"})
toggle(LL, "Auto รับของขวัญรายวัน", "daily")
toggle(LL, "Auto เปิดกล่อง", "boxes")
toggle(LL, "Auto ฟักไข่", "hatch")
toggle(LL, "Auto ใส่อาวุธ + เครื่องประดับที่ดีสุด", "equip")
LL:Button({Name = "ใช้โค้ดทั้งหมด (HPNY, RELEASE, SURVIVE)", Callback = function()
	task.spawn(function()
		for _, c in ipairs({"HPNY", "RELEASE", "SURVIVE"}) do
			local ok, r = call("Code", c)
			log(("โค้ด %s: %s"):format(c, ok and "ได้แล้ว" or tostring(r or "ใช้ไม่ได้")))
			task.wait(0.6)
		end
	end)
end})
LL:Header({Text = "ใช้ของ (กดเปิดเอง)"})
toggle(LL, "Auto สุ่มฮีโร่ (100 ryo)", "summon")
preset(LL, "└ เก็บ ryo ไว้", {0, 1000, 3000, 8000, 20000}, function(v) return v == 0 and "ไม่เก็บ" or tostring(v) end, "keep")
toggle(LL, "Auto สุ่ม Trait ตัวที่ใช้อยู่ (1 Scroll)", "reroll")
preset(LL, "└ หยุดเมื่อได้", {"Rare", "Epic", "Mythic"}, function(v) return v .. (v == "Mythic" and " (Fox's Blessing)" or " ขึ้นไป") end, "rerollTo")
toggle(LL, "Auto เสริมฮีโร่ + เพ็ท ด้วยตัวซ้ำ", "forge")
toggle(LL, "Auto รวมอาวุธ + เครื่องประดับซ้ำ", "merge")
toggle(LL, "Auto ปลดล็อกโลกใหม่เมื่อครบเงื่อนไข", "world")
local LR = Tabs.Lobby:Section({Side = "Right"})
LR:Header({Text = "ของที่มี"})
local lobbyLbl = LR:Label({Text = "-"})

local ML = Tabs.Move:Section({Side = "Left"})
ML:Header({Text = "เคลื่อนที่"})
toggle(ML, "Fly (WASD · Space ขึ้น · Ctrl ลง)", "fly", function(v) if not v then flyOff() end end)
slider(ML, "└ ความเร็วบิน", "flySpeed", 16, 200)
toggle(ML, "Noclip (ทะลุกำแพง)", "noclip", function(v) if not v then clipOff() end end)
toggle(ML, "ปรับความเร็วเดิน", "speed", function(v) if not v then speedOff() end end)
slider(ML, "└ ความเร็วเดิน", "speedVal", 16, 120)
ML:Label({Text = "เสี่ยงโดนเตะกว่าโหมดเดินปกติ เปิดเท่าที่จำเป็น\nตอนเปิด Fly ระบบเดินสู้เองจะหยุด ให้คุณบังคับเอง"})

local SS = Tabs.Settings:Section({Side = "Left"})
SS:Keybind({Name = "เปิด/ปิด UI", Blacklist = false, Default = Enum.KeyCode.RightShift,
	Callback = function() pcall(function() Win:SetState(not Win:GetState()) end) end}, "CYSToggleUI")
toggle(SS, "Anti-AFK", "antiAfk")
SS:Label({Text = "กด WASD เมื่อไหร่ คุณได้คุมเองทันที ปล่อยแล้วสคริปต์เดินต่อ"})

local function fightText()
	if not inField() then return ("อยู่ล็อบบี้ · %s\nเล่นไป %d รอบ · อยู่นานสุด %d:%02d"):format(st.lobby, st.runs, st.best // 60, st.best % 60) end
	local _, h = body()
	local t = clock()
	local out = {("%d:%02d · Lv %d · ฆ่า %d"):format(t // 60, t % 60, B.level, B.kills),
		("HP %d/%d · มอนใกล้ตัว %d"):format(h and h.Health or 0, h and h.MaxHealth or 0, #(nav.foes or {}))}
	out[#out + 1] = e.auto and "ทำ: " .. (nav.on and st.goal or "คุณคุมอยู่") or "Auto เดินสู้ปิดอยู่"
	out[#out + 1] = ("Awaken %d%% · ประตูบอส%s"):format(math.min(1, B.spirit) * 100, B.gate and "เปิดแล้ว" or (" %d วิ"):format(math.max(0, (CD.Gate and CD.Gate.time or 0) - t)))
	return table.concat(out, "\n")
end
local function lobbyText()
	if not S then return "รอข้อมูล" end
	local p = S.profile
	local own = p.owned[p.selected] or {}
	local out = {("Ryo %d · Scroll %d · ไข่ %d"):format(p.ryo, p.scrolls, p.eggs or 0),
		("ฮีโร่ %s +%d · Trait %s"):format(p.selected, own.plus or 0, tostring(own.trait or "ไม่มี")),
		("อาวุธ %d/%d · กล่อง %d"):format(#p.bag, CD.Gear.bag, #p.boxes)}
	for _, x in ipairs(GD.worldNeeds(p, (p.world or 1) + 1)) do out[#out + 1] = ("โลกถัดไป: %s %d/%d"):format(x.name, x.have, x.goal) end
	return table.concat(out, "\n")
end
task.spawn(function()
	while alive() do
		local ok, t = pcall(fightText)
		setText(fightLbl, ok and t or "error: " .. tostring(t))
		ok, t = pcall(lobbyText)
		setText(lobbyLbl, ok and t or "error: " .. tostring(t))
		setText(logLbl, #st.log > 0 and table.concat(st.log, "\n") or "-")
		task.wait(0.4)
	end
end)
Tabs.Fight:Select()
getgenv().__CYSD = {slots = function() return B.gems, B.loot end, e = e, st = st, B = B, nav = nav, path = path, near = near, think = think, call = call, press = press, state = function() return S end,
	warns = warns, weaponScore = weaponScore, mv = mv, body = body}
