-- Conquer a Kingdom! : Farm / Upgrade / Reward tabs in a MacLib window (RightShift). Everything starts OFF.
-- Walks like a player; the optional warp toggle jumps straight to the goal instead (no speed change). Never touches Robux prompts, never sells heroes.

if getgenv().__CKOFF then pcall(getgenv().__CKOFF) end

local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local PFS = game:GetService("PathfindingService")
local UIS = game:GetService("UserInputService")
local HS = game:GetService("HttpService")
local plr = Players.LocalPlayer

local Config = require(RS:WaitForChild("Config"))
local Remotes = require(RS:WaitForChild("Remotes"))
local Progress = require(RS.Shared.Progress)
local Might = require(RS.Shared.Might)
local HeroStats = require(RS.Shared.HeroStats)
local Station = require(RS.Shared.MutationStation)
local Ctrl = plr:WaitForChild("PlayerScripts"):WaitForChild("Controllers")
local Data = require(Ctrl:WaitForChild("DataClient"))
local Attack = require(Ctrl:WaitForChild("AttackInput"))
local Reach = require(RS.Shared.Reach)
local Dragons = require(RS.Shared.Dragons)
local State = RS:WaitForChild("GameState")

local alive, conns = true, {}
local RARITIES, RANK = nil, {}
local worthGoing, bestKingdom, nextTrip
local function on(sig, fn) conns[#conns + 1] = sig:Connect(fn) end

------------------------------------------------------------------ settings
local e = {
	cages = false, click = false, train = false, boss = false, dragon = false, kingdom = "Auto", rarity = "Common", mutation = "Any", better = true, bossAt = 100,
	upTraining = false, upCastle = false, upBarracks = false, upParty = false, upMutate = false, keep = 0,
	dailyHero = false, dailyEgg = false, index = false, freeMut = false, hatch = false, warp = false, eqHero = false, eqDragon = false, antiAfk = false,
}
for i = 1, 9 do e["k" .. i] = "Off" end -- lowest rarity to fetch from kingdom i while another one is the main one
local function upgrading() return e.upTraining or e.upCastle or e.upBarracks or e.upParty or e.upMutate end
local function wantDragon() return e.dragon end
local function busy() return e.cages or e.train or e.boss or wantDragon() or e.freeMut or upgrading() end
local FILE = "ConquerKingdom_" .. plr.UserId .. ".json"
pcall(function()
	for k, v in HS:JSONDecode(readfile(FILE)) do if type(e[k]) == type(v) then e[k] = v end end
end)
local function save() pcall(function() writefile(FILE, HS:JSONEncode(e)) end) end
local st = { text = "ปิดอยู่", freed = 0, log = {}, skip = {}, done = {}, scan = {}, bossWait = 0 }
local function say(t)
	table.insert(st.log, 1, os.date("%H:%M:%S ") .. t)
	st.log[13] = nil
end

------------------------------------------------------------------ helpers
local function body()
	local c = plr.Character
	local r, h = c and c:FindFirstChild("HumanoidRootPart"), c and c:FindFirstChildOfClass("Humanoid")
	if r and h and h.Health > 0 then return r, h end
end
local function flat(v) return Vector3.new(v.X, 0, v.Z) end
local function kingdom()
	local k = plr:GetAttribute("Kingdom")
	return k ~= "" and k or nil
end
local function covered() return plr:GetAttribute("TravelCoverUp") == true or plr:GetAttribute("TravelArrived") == false end
local function refreshIn()
	local at = tonumber(State:GetAttribute("RefreshAt"))
	return at and at - workspace:GetServerTimeNow() or 999
end
local handsAt = 0
on(UIS.InputBegan, function(i, gp)
	local k = i.KeyCode
	if not gp and (k == Enum.KeyCode.W or k == Enum.KeyCode.A or k == Enum.KeyCode.S or k == Enum.KeyCode.D) then handsAt = os.clock() end
end)
local function manual()
	for _, k in { Enum.KeyCode.W, Enum.KeyCode.A, Enum.KeyCode.S, Enum.KeyCode.D } do
		if UIS:IsKeyDown(k) then handsAt = os.clock() end
	end
	return os.clock() - handsAt < (st.rush and 2.5 or 8)
end

-- stop() is asked every step; walking ends early the moment it returns true
-- a spot that blocked us gets a costly block on the path map for a while, so the next route bends round it
local blocks = {}
local function block(pos, size, label, life)
	local b, m = Instance.new("Part"), Instance.new("PathfindingModifier")
	b.Anchored, b.CanCollide, b.CanQuery, b.CanTouch, b.Transparency = true, false, false, false, 1
	b.Size, b.Position = size, pos
	m.Label, m.Parent = label, b
	b.Parent = workspace
	blocks[b] = true
	if life then task.delay(life, function() blocks[b] = nil b:Destroy() end) end
	return b
end
-- straight line free of walls, ledges and the zones we route round
local function clear(a, b)
	local way = flat(b - a)
	if way.Magnitude < 0.5 then return true end
	if way.Magnitude > 200 then return false end
	if math.abs(b.Y + 3 - a.Y) > 2.5 then return false end
	local rp = RaycastParams.new()
	rp.FilterType, rp.RespectCanCollide = Enum.RaycastFilterType.Exclude, true
	rp.FilterDescendantsInstances = { plr.Character, workspace.Enemies }
	if workspace:Blockcast(CFrame.lookAlong(a, way), Vector3.new(4, 3.6, 1), way, rp) then return false end
	for d = 0, way.Magnitude, 4 do
		local at = a + way.Unit * d
		for z in blocks do
			local off = z.Position - at
			if math.abs(off.X) < z.Size.X / 2 and math.abs(off.Z) < z.Size.Z / 2 then return false end
		end
		if not workspace:Raycast(at, Vector3.new(0, -7, 0), rp) then return false end
	end
	return true
end
local pitMark
local function route(from, goal, avoidYard, ring)
	if not (pitMark and pitMark.Parent) and not kingdom() and workspace.Hub:FindFirstChild("Pit") then
		local c = workspace.Hub.Pit.Portal.Position
		pitMark = block(Vector3.new(c.X, 3, c.Z), Vector3.new(44, 14, 44), "CKPit")
		task.wait(0.2)
	end
	local function ask(a, radius, jump)
		local path = PFS:CreatePath({ AgentRadius = radius, AgentHeight = 6, AgentCanJump = jump, WaypointSpacing = 12,
			Costs = { CKBlock = 40, CKPit = 100, CKYard = avoidYard and 60 or 1 } })
		local ok = pcall(path.ComputeAsync, path, a, goal)
		return ok and path.Status == Enum.PathStatus.Success and path:GetWaypoints() or nil
	end
	local rp = RaycastParams.new()
	rp.FilterType = Enum.RaycastFilterType.Exclude
	rp.FilterDescendantsInstances = { plr.Character, workspace.Enemies, workspace.Cages }
	local function floor(at)
		local hit = workspace:Raycast(Vector3.new(at.X, from.Y + 6, at.Z), Vector3.new(0, -40, 0), rp)
		return hit and hit.Position.Y < from.Y + 3 and hit.Position or nil
	end
	-- the goal may be inside a cage, a wall or a guard: then the nearest open floor round it will do
	local aims = { floor(goal) or Vector3.new(goal.X, from.Y - 2, goal.Z) }
	local home = flat(from - goal)
	home = home.Magnitude > 1 and math.atan2(home.Z, home.X) or 0
	for _, ring in { 9, 14 } do
		for _, turn in { 0, 1, -1, 2, -2, 3, -3, 4 } do
			local a = home + turn * math.pi / 4
			aims[#aims + 1] = floor(goal + Vector3.new(math.cos(a), 0, math.sin(a)) * ring)
		end
	end
	local found
	for _, jump in { false, true } do
		for n, at in aims do
			if n > 1 and not ring then break end
			goal = at
			found = ask(from, 2.5, jump)
			if found then return found end
		end
	end
	goal = aims[1]
	found = ask(from, 1.5, true)
	if found then return found end
	-- standing on a prop: no route starts here, so start from the open floor beside it
	local spots = {}
	for a = 0, 7 do
		local to = from + Vector3.new(math.cos(a * math.pi / 4), 0, math.sin(a * math.pi / 4)) * 12
		local hit = workspace:Raycast(to + Vector3.new(0, 2, 0), Vector3.new(0, -12, 0))
		if hit then spots[#spots + 1] = hit.Position + Vector3.new(0, 3, 0) end
	end
	table.sort(spots, function(a, b) return flat(goal - a).Magnitude < flat(goal - b).Magnitude end)
	for _, to in spots do
		found = ask(to, 2, true)
		if found then table.insert(found, 1, {}) return found end
	end
	return flat(goal - from).Magnitude < 20 and { {}, { Position = goal } } or nil
end
local function leg(goal, near, stop, avoidYard)
	local r, h = body()
	if not r then return "end" end
	local points = route(r.Position, goal, avoidYard, near >= 12)
	if not points then st.noway = (st.noway or 0) + 1 task.wait(0.5) return "again" end
	local i, last, lastT, lookT, stuck = 2, r.Position, os.clock(), 0, 0
	while points[i] do
		r, h = body()
		if not r or not alive or not busy() or manual() or (stop and stop()) then return "end" end
		if avoidYard and plr:GetAttribute("Training") then return "end" end
		if flat(r.Position - last).Magnitude > 150 then return "again" end
		if flat(goal - r.Position).Magnitude <= near then
			if not avoidYard then h:MoveTo(r.Position) end
			return "there"
		end
		if os.clock() - lookT > 0.15 then
			lookT = os.clock()
			for n = math.min(i + 4, #points), i + 1, -1 do
				local hop = false
				for k = i, n do hop = hop or points[k].Action == Enum.PathWaypointAction.Jump end
				if not hop and clear(r.Position, points[n].Position) then i = n break end
			end
		end
		local p = points[i].Position
		if flat(p - r.Position).Magnitude < 3.5 then
			i += 1
			if points[i] and points[i].Action == Enum.PathWaypointAction.Jump then h.Jump = true end
		else
			h:MoveTo(p)
			if os.clock() - lastT > 0.35 then
				if flat(r.Position - last).Magnitude < 1.5 then
					stuck += 1
					h.Jump = true
					if stuck >= 2 then
						block(r.Position + flat(p - r.Position).Unit * 5, Vector3.new(8, 14, 8), "CKBlock", 60)
						st.stuck = (st.stuck or 0) + 1
						-- step aside to the open spot nearest the goal before asking for a new route
						local side, bestD
						for a = 0, 7 do
							local to = r.Position + Vector3.new(math.cos(a * math.pi / 4), 0, math.sin(a * math.pi / 4)) * 9
							local d = flat(goal - to).Magnitude
							if clear(r.Position, to - Vector3.new(0, 3, 0)) and (not bestD or d < bestD) then side, bestD = to, d end
						end
						local t = os.clock()
						while side and os.clock() - t < 0.6 and flat(side - r.Position).Magnitude > 2 do h:MoveTo(side) task.wait() end
						return "stuck"
					end
				else
					stuck = 0
				end
				last, lastT = r.Position, os.clock()
			end
			task.wait()
		end
	end
	return "again"
end
-- jump to open floor just inside the wanted distance; false = no safe spot known, so walk
local warpAt = 0
local feel = Instance.new("Part")
feel.Anchored, feel.CanCollide, feel.CanQuery, feel.CanTouch, feel.Transparency, feel.Size = true, false, false, false, 1, Vector3.new(3, 4.2, 3)
feel.Parent = workspace
local function warping() return not st.noWarp and e.warp end
local function warp(goal, near)
	local r = body()
	if not r or not warping() or flat(goal - r.Position).Magnitude < near + 6 then return false end
	local rp, op = RaycastParams.new(), OverlapParams.new()
	rp.FilterType, op.FilterType = Enum.RaycastFilterType.Exclude, Enum.RaycastFilterType.Exclude
	rp.FilterDescendantsInstances = { plr.Character, workspace.Enemies, workspace.Cages }
	op.FilterDescendantsInstances = { plr.Character, feel }
	op.RespectCanCollide = true
	local back = flat(r.Position - goal)
	local home = math.atan2(back.Z, back.X)
	for _, ring in { near * 0.8, near * 0.4, 0 } do
		for _, turn in { 0, 1, -1, 2, -2, 3, -3, 4 } do
			local a = home + turn * math.pi / 4
			local at = goal + Vector3.new(math.cos(a), 0, math.sin(a)) * ring
			local hit = workspace:Raycast(Vector3.new(at.X, r.Position.Y + 6, at.Z), Vector3.new(0, -14, 0), rp)
			if hit and math.abs(hit.Position.Y + 3 - r.Position.Y) < 4 then
				local to = hit.Position + Vector3.new(0, 3.1, 0)
				-- real surfaces, not bounding boxes: the castle walls' boxes cover the whole yard
				feel.Position = to + Vector3.new(0, 0.4, 0)
				if #workspace:GetPartsInPart(feel, op) == 0 then
					while os.clock() - warpAt < 0.4 do task.wait() end
					r = body()
					if not r then return false end
					local look = flat(goal - to)
					r.CFrame = look.Magnitude > 0.5 and CFrame.lookAlong(to, look) or CFrame.new(to)
					r.AssemblyLinearVelocity = Vector3.zero
					warpAt = os.clock()
					-- only the hub needs the pull-back check below
					task.wait(kingdom() and 0.05 or 0.25)
					r = body()
					-- three pull-backs in a row means the server minds: walk for the rest of this session
					if r and not kingdom() and not covered() and flat(r.Position - to).Magnitude > 25 then
						st.pulls = (st.pulls or 0) + 1
						if st.pulls >= 3 then
							st.noWarp = true
							say("วาร์ปแล้วโดนดึงกลับ 3 ครั้งติด เปลี่ยนเป็นเดิน")
						end
						return false
					end
					st.pulls = 0
					return true
				end
			end
		end
	end
	return false
end
local function walk(goal, near, stop, avoidYard)
	if not manual() and not (stop and stop()) then warp(goal, near) end
	for _ = 1, 8 do
		local r = leg(goal, near, stop, avoidYard)
		if r == "there" then return true elseif r == "end" then return false end
	end
	return false
end

local function castle()
	local p = workspace.Plots:FindFirstChild("Plot" .. tostring(plr:GetAttribute("Plot")))
	return p and p:FindFirstChild("Castle")
end

------------------------------------------------------------------ training
-- standing in the yard restarts training, so paths to anywhere else are made to go round it
local yardMark
local function markYard()
	local c = castle()
	local pad = c and c:FindFirstChild("TrainingYard") and c.TrainingYard:FindFirstChild("Collision") and c.TrainingYard.Collision:FindFirstChild("Pad")
	if not pad or (yardMark and yardMark.Parent and (yardMark.Position - pad.Position).Magnitude < 1) then return end
	if yardMark then blocks[yardMark] = nil yardMark:Destroy() end
	yardMark = block(pad.Position, Vector3.new(19, 14, 19), "CKYard")
	task.wait(0.3)
end
local function leaveTraining()
	if not plr:GetAttribute("Training") then return end
	for _, b in plr.PlayerGui:GetDescendants() do
		if b:IsA("GuiButton") and b.Visible and b.AbsoluteSize.X > 0 then
			local label = b:FindFirstChildWhichIsA("TextLabel", true)
			if (b:IsA("TextButton") and b.Text == "Leave") or (label and label.Text == "Leave") then
				for _, c in getconnections(b.Activated) do pcall(function() c:Fire() end) end
			end
		end
	end
	local t = os.clock()
	repeat task.wait(0.05) until not plr:GetAttribute("Training") or os.clock() - t > 2
	-- the game slides the king out of the yard for half a second; a warp during that slide is undone
	if warping() then task.wait(0.7) return end
	-- out through the opening between the two piers, clear of the sign, before any route is asked for
	local c = castle()
	local y = c and c.TrainingYard:FindFirstChild("Collision")
	local a, b = y and y:FindFirstChild("Pier0"), y and y:FindFirstChild("Pier1")
	if not (a and b) then task.wait(0.3) return end
	local door = (a.Position + b.Position) / 2
	local out = door + flat(door - y.Pad.Position).Unit * 11
	t = os.clock()
	while os.clock() - t < 1.5 and alive and not manual() do
		local r, h = body()
		if not r or flat(out - r.Position).Magnitude < 3 then break end
		h:MoveTo(out)
		task.wait()
	end
end
local function train()
	if plr:GetAttribute("Training") then st.text = (e.cages and not nextTrip() and "ฝึก Might (รอบนี้ไม่มีตัวที่เลือก)" or "ฝึก Might") return end
	local c = castle()
	local pad = c and c:FindFirstChild("TrainingYard") and c.TrainingYard:FindFirstChild("Collision") and c.TrainingYard.Collision:FindFirstChild("Pad")
	if not pad then return end
	local z = Config.Training.zone
	st.text = "ไปลานฝึก"
	walk(pad.CFrame:PointToWorldSpace(Vector3.new(z.x, 0, z.z)), 1.5, function() return plr:GetAttribute("Training") end)
end

------------------------------------------------------------------ travel
function bestKingdom()
	local best
	for _, k in Config.Kingdoms.order do
		if k ~= "K10" and Progress.kingdomOpen(Data.Get("conquered"), k) then
			if k == e.kingdom then return k end
			best = k
		end
	end
	return best
end
-- the wild dragon comes every half hour, together with a cage refresh, and only lands 60 s after it is called:
-- that minute goes to the wanted cages first, and the king leaves for the arena 15 s before it lands
local ARENA = Config.WildDragons.id
local DRAGON_LEAD = 15
local cagesLeft
local function dragonOn()
	local d = State:FindFirstChild("WildDragon")
	if not wantDragon() or not d or st.dragonDone == d:GetAttribute("FightAt") then return false end
	local phase = d:GetAttribute("Phase")
	if phase == "fight" then return true end
	if phase ~= "gather" then return false end
	local left = (d:GetAttribute("FightAt") or 0) - workspace:GetServerTimeNow()
	return kingdom() == ARENA or left <= DRAGON_LEAD or not cagesLeft(left)
end
-- a boss fight takes over a minute: none is started when the dragon would come in the middle of it
local function dragonSoon()
	local d = State:FindFirstChild("WildDragon")
	if not wantDragon() or not d then return false end
	local phase = d:GetAttribute("Phase")
	return phase == "gather" and st.dragonDone ~= d:GetAttribute("FightAt") or (d:GetAttribute("NextAt") or math.huge) - workspace:GetServerTimeNow() < 120
end
local function gateOf(k)
	for _, p in game:GetService("CollectionService"):GetTagged("KingdomPortal") do
		if p:GetAttribute("Kingdom") == k and p:IsDescendantOf(workspace) then return p end
	end
end
-- everybody starts from the city when the cages change: be at the gate already, not on the training pad
local function stage(k)
	local gate = gateOf(k)
	local r = body()
	if not gate or not r then return end
	st.text = "รอหน้าประตู กรงใหม่กำลังลง"
	local front = flat(workspace.Hub.Pit.Portal.Position - gate.Position).Unit
	local at = Vector3.new(gate.Position.X, 3, gate.Position.Z) + front * 14
	if flat(at - r.Position).Magnitude < 12 then return end
	markYard()
	leaveTraining()
	walk(at, 4, kingdom, true)
end
local function goTo(k)
	if kingdom() == k then return true end
	markYard()
	leaveTraining()
	local gate
	for _, p in game:GetService("CollectionService"):GetTagged("KingdomPortal") do
		if p:GetAttribute("Kingdom") == k and p:IsDescendantOf(workspace) then gate = p end
	end
	if k == ARENA then gate = workspace.Hub.TomePlaza.DragonGate:FindFirstChild("Portal") end
	if not gate then return false end
	st.text = "ไปประตู " .. Config.Kingdoms[k].displayName
	local arrived = function() return kingdom() ~= nil end
	local front = (flat(workspace.Hub.Pit.Portal.Position - gate.Position)).Unit
	for _ = 1, 4 do
		if walk(Vector3.new(gate.Position.X, 3, gate.Position.Z) + front * (warping() and 5 or 10), 3, arrived, true) or arrived() or manual() or not busy() then break end
		leaveTraining()
	end
	local t = os.clock()
	while not arrived() and os.clock() - t < 5 and alive and not manual() do
		local _, h = body()
		if h then h:MoveTo(Vector3.new(gate.Position.X, 3, gate.Position.Z) - front * 10) end
		task.wait(0.05)
	end
	if not arrived() then return false end
	t = os.clock()
	-- the last walk order still points at the city: drop it or the king wanders off on arrival
	local r0, h0 = body()
	if h0 then h0:MoveTo(r0.Position) end
	if k == ARENA then
		while covered() and os.clock() - t < 14 do task.wait(0.2) end
		return kingdom() == k
	end
	-- cages arrive one by one: go on once the number has held still for a moment
	local n, since = -1, os.clock()
	while os.clock() - t < 14 and (covered() or n <= 0 or os.clock() - since < 0.35) do
		local now = #workspace.Cages:GetChildren()
		if now ~= n then n, since = now, os.clock() end
		task.wait(0.05)
	end
	local top, name
	n = 0
	for _, c in workspace.Cages:GetChildren() do
		if tostring(c:GetAttribute("SpotKey")):match("^[^:]+") ~= k then continue end
		n += 1
		local h = Config.Heroes[c:GetAttribute("HeroType")]
		local rank = h and (RANK[h.rarity] or 0) or 0
		if not top or rank > top then top, name = rank, h and h.rarity end
	end
	if kingdom() == k and e.cages then say(("รอบนี้ %d กรง ดีสุด %s"):format(n, name or "-")) end
	return kingdom() == k
end
local function goHome()
	if kingdom() and not plr:GetAttribute("InBossFight") then
		st.text = "กลับปราสาท"
		Remotes.event("GoHome"):FireServer()
		local t = os.clock()
		repeat task.wait(0.05) until (not kingdom() and not covered()) or os.clock() - t > 8
		task.wait(0.2)
	end
end

------------------------------------------------------------------ cages
RARITIES = { "Common", "Uncommon", "Rare", "Epic", "Legendary", "Mythic", "Divine", "Primordial" }
for i, v in RARITIES do RANK[v] = i end
local MUTS = { "Any", "Silver", "Golden", "Prismatic", "Chosen", "Infernal" }
local MUTRANK = { None = 0, Silver = 1, Golden = 2, Infernal = 2, Prismatic = 3, Chosen = 4 }
local function mutOk(m)
	if e.mutation == "Any" or m == e.mutation then return true end
	return e.mutation ~= "Infernal" and (MUTRANK[m] or 0) >= MUTRANK[e.mutation]
end
local function cageValue(c)
	return HeroStats.income({ typeId = c:GetAttribute("HeroType"), mutationId = c:GetAttribute("Mutation") or "None" })
end
-- income of the weakest hero that still earns: anything at or under it would only sit idle
local function floorIncome()
	local all, army = {}, Data.Get("army") or {}
	for _, h in army do all[#all + 1] = HeroStats.income(h) end
	table.sort(all, function(a, b) return a > b end)
	return all[HeroStats.barracks(Data.Get("barracksLevel") or 1).slots] or -1
end
-- the game announces every Mythic or better (and every Chosen) cage to the whole server, except in K1
local rare = getgenv().__CKRARE or { since = workspace:GetServerTimeNow(), list = {} }
getgenv().__CKRARE = rare
-- lowest rarity wanted from kingdom k; nil = do not go there
local function wanted(k)
	local own = e[k:lower()]
	if own and own ~= "Off" then return own end
	return k == bestKingdom() and e.rarity or nil
end
local function rankOf(id) return Config.Heroes[id] and RANK[Config.Heroes[id].rarity] or 1 end
local function fits(id, mut, k)
	local low = wanted(k)
	return low and Config.Heroes[id] and rankOf(id) >= (RANK[low] or 1) and mutOk(mut)
end
on(Remotes.event("RareSpawn").OnClientEvent, function(items)
	for _, x in type(items) == "table" and items or {} do
		if type(x) == "table" and type(x[1]) == "string" and type(x[2]) == "string" then
			local mut = Config.Mutations[x[3]] and x[3] or "None"
			table.insert(rare.list, 1, { id = x[1], k = x[2], mut = mut, at = workspace:GetServerTimeNow() })
			rare.list[60] = nil
			if fits(x[1], mut, x[2]) then st.done[x[2]] = nil end
		end
	end
end)
local function good(id, mut, k)
	if not fits(id, mut, k) then return false end
	if not e.better then return true end
	return HeroStats.income({ typeId = id, mutationId = mut }) > floorIncome() or not (Data.Get("index") or {})[id .. ":" .. mut]
end
-- cages of every kingdom, known from anywhere. A cage is written down the moment the game streams it in
-- (it may stream out again a second later) and crossed off when the game says somebody opened it.
local function book(k)
	local at = State:GetAttribute("RefreshAt")
	local b = st.scan[k]
	if not b or b.round ~= at then
		b = { round = at, list = {}, asked = 0, askAt = 0, since = os.clock() }
		st.scan[k] = b
	end
	return b
end
local function note(c)
	local spot, id = tostring(c:GetAttribute("SpotKey")), c:GetAttribute("HeroType")
	local k, cycle = spot:match("^[^:]+"), tonumber(c:GetAttribute("Cycle"))
	local at = State:GetAttribute("RefreshAt")
	if not id or not k or not cycle or not at or cycle ~= math.floor(at / 300 + 0.01) - 1 then return end
	local b = book(k)
	if not b.list[spot] then b.list[spot] = { id = id, mut = c:GetAttribute("Mutation") or "None", key = spot .. tostring(cycle), pos = c:GetPivot().Position } end
end
local function noteAll() for _, c in workspace.Cages:GetChildren() do pcall(note, c) end end
on(workspace.Cages.ChildAdded, function(c)
	task.wait()
	pcall(note, c)
end)
on(Remotes.event("CageClaimed").OnClientEvent, function(_, _, _, _, pos)
	if typeof(pos) ~= "Vector3" then return end
	for _, b in st.scan do
		for _, x in b.list do if flat(x.pos - pos).Magnitude < 12 then x.gone = true end end
	end
end)
local FULL, SPOTS = 10, { { -120, -130 }, { -48, -196 }, { 48, -196 }, { 120, -130 }, { -158, -276 }, { 158, -276 }, { -67, -350 }, { 67, -350 }, { -146, -440 }, { 146, -440 } }
local function scan(k)
	local b, model = book(k), workspace.Kingdoms:FindFirstChild(k)
	if not model then return end
	b.asked += 1
	b.askAt = os.clock()
	local mid = model:GetPivot().Position
	for _, p in SPOTS do
		local at = Vector3.new(mid.X + p[1], 3, p[2] * mid.Z / -336)
		-- later requests push out earlier ones, so each look asks only for what is still missing
		local known
		for _, x in b.list do if flat(x.pos - at).Magnitude < 45 then known = true end end
		if not known then task.spawn(function() pcall(function() plr:RequestStreamAroundAsync(at, 2) end) end) end
	end
end
-- enough seen to decide: the full set, or five looks
local function settled(b)
	local n = 0
	for _ in b.list do n += 1 end
	return n >= FULL or (b.asked >= 5 and refreshIn() < 292 and os.clock() - b.askAt > 1)
end
task.spawn(function()
	while alive do
		pcall(function()
			if not Data.IsReady() then return end
			if os.clock() > (st.noteAt or 0) then st.noteAt = os.clock() + 1 noteAll() end
			if not e.cages or kingdom() or covered() then return end
			-- cages drop in one by one over the first seconds of a round
			if refreshIn() > 299.7 then return end
			for _, k in Config.Kingdoms.order do
				if k ~= "K0" and k ~= "K10" and wanted(k) and Progress.kingdomOpen(Data.Get("conquered"), k) then
					local b = book(k)
					if (b.asked < 5 or refreshIn() > 292) and not settled(b) and os.clock() - b.askAt > 0.6 then
						scan(k)
						task.wait(0.25)
					end
				end
			end
		end)
		task.wait(0.1)
	end
end)
-- false, or the highest rarity known to be there (the wanted minimum when the game has not announced anything)
function worthGoing(k)
	local low = wanted(k)
	if not low then return false end
	local seen = book(k)
	if next(seen.list) then
		local top
		for _, x in seen.list do
			if not x.gone and not st.skip[x.key] and good(x.id, x.mut, k) then top = math.max(top or 0, rankOf(x.id)) end
		end
		return top or false
	end
	if not settled(seen) then return false end
	-- nothing streamed in: fall back on the game's announcements
	local A = Config.Announce
	local start, top = (State:GetAttribute("RefreshAt") or 0) - 305, nil
	for _, x in rare.list do
		if x.at >= start and x.k == k and fits(x.id, x.mut, k) then top = math.max(top or 0, rankOf(x.id)) end
	end
	if top then return top end
	if A.skipKingdoms[k] or not ((RANK[low] or 1) >= RANK[A.alwaysFrom] or e.mutation == A.alwaysMutation) then return RANK[low] or 1 end
	return rare.since > start + 5 and (RANK[low] or 1)
end
-- which kingdom to visit now: the newest one first, always; then the stopovers, highest rarity first
function nextTrip()
	local main, best, top = bestKingdom(), nil, 0
	local function open(k) return k ~= "K0" and k ~= "K10" and st.done[k] ~= State:GetAttribute("RefreshAt") and Progress.kingdomOpen(Data.Get("conquered"), k) end
	if main and open(main) then
		if worthGoing(main) then return main end
		-- its cages are still dropping in: no stopover before they have been seen
		if wanted(main) and refreshIn() > 290 and not settled(book(main)) then return nil end
	end
	for _, k in Config.Kingdoms.order do
		if k ~= main and open(k) then
			local v = worthGoing(k)
			if v and v > top then best, top = k, v end
		end
	end
	return best
end
local function pickCage()
	local best, score
	local r = body()
	if not r then return end
	for _, c in workspace.Cages:GetChildren() do
		local id, mut = c:GetAttribute("HeroType"), c:GetAttribute("Mutation") or "None"
		local key = tostring(c:GetAttribute("SpotKey")) .. tostring(c:GetAttribute("Cycle"))
		-- cages of the neighbouring kingdoms are in the same folder
		local mine = tostring(c:GetAttribute("SpotKey")):match("^[^:]+") == kingdom()
		if mine and id and Config.Heroes[id] and not st.skip[key] then
			local v = cageValue(c)
			if good(id, mut, kingdom()) then
				-- higher rarity always first, then value for the walking time
				local rate = rankOf(id) * 1e6 + math.sqrt(v) / (flat(c:GetPivot().Position - r.Position).Magnitude / 32 + 6)
				if not score or rate > score then best, score = c, rate end
			end
		end
	end
	return best
end
-- is there still a wanted cage worth the time before the dragon lands?
local leftAt, leftIs = 0, false
function cagesLeft(left)
	if not e.cages then return false end
	if os.clock() - leftAt < 0.25 then return leftIs end
	leftAt, leftIs = os.clock(), false
	if kingdom() and pickCage() or nextTrip() then leftIs = true return true end
	-- the new cages are still dropping in: give the look a few seconds before deciding
	if left > 40 then
		-- the clock sits at zero for about 5 s before the new round counts; until then the list is last round's
		local turning = refreshIn() < 1 or refreshIn() > 294
		for _, k in Config.Kingdoms.order do
			if k ~= "K0" and k ~= "K10" and wanted(k) and Progress.kingdomOpen(Data.Get("conquered"), k) and (turning or not settled(book(k))) then leftIs = true end
		end
	end
	return leftIs
end
local function guardOf(c)
	local at, best, bd = c:GetPivot().Position, nil, 45
	for _, m in workspace.Enemies:GetChildren() do
		if m:GetAttribute("CageGuard") and not m:GetAttribute("Dying") and (m:GetAttribute("Health") or 0) > 0 then
			local d = flat(m:GetPivot().Position - at).Magnitude
			if d < bd then best, bd = m, d end
		end
	end
	return best
end
local function freePrompt(c)
	local p = c.Parent and c:FindFirstChild("FreeHero", true)
	local owner = p and p:GetAttribute("OwnerUserId")
	if p and p:IsA("ProximityPrompt") and p.Enabled and (owner == nil or owner == plr.UserId) then return p end
end
local function hit(m)
	local r, h = body()
	local b, box = m:FindFirstChild("Body"), nil
	if not r or not b then return end
	for _, x in m:GetDescendants() do if x:IsA("BasePart") and x:HasTag("EnemyHitbox") then box = x break end end
	local lands, gap = Reach.punchHits(r.CFrame, b, box or b, Config.Combat.punchReach - 1, Config.Combat.swingArcCos)
	if lands then
		h:MoveTo(r.Position)
		st.hitAt, st.focus = os.clock(), box or b
	elseif gap > 10 and warping() and warp(b.Position, math.max(b.Size.X, b.Size.Z) / 2 + 4) then
		return
	elseif gap > 24 then
		-- far away: take a proper route instead of pushing straight at it
		walk(b.Position, math.max(b.Size.X, b.Size.Z) / 2 + 12, function() return not b.Parent or dragonOn() end)
	else
		h:MoveTo(b.Position)
	end
end
-- the whole team attacks whatever the king hit last, and the game's own swing takes the nearest enemy:
-- with a boss among its minions that sends the team after the minions. Same swing, same rate, chosen target.
local struckAt = 0
local function strike(box)
	local r = body()
	if not r or not box or not box.Parent then return end
	local near, nd
	for _, x in game:GetService("CollectionService"):GetTagged("EnemyHitbox") do
		local b = x.Parent and x.Parent:FindFirstChild("Body")
		if b and x:IsA("BasePart") then
			local ok, d = Reach.punchHits(r.CFrame, b, x, Config.Combat.punchReach, Config.Combat.swingArcCos)
			if ok and (not nd or d < nd) then near, nd = x, d end
		end
	end
	if near == box or not box:HasTag("EnemyHitbox") then Attack._punch() return end
	if os.clock() - struckAt < 1 / Config.Combat.kingAttacksPerSecond then return end
	struckAt = os.clock()
	Remotes.event("KingAttack"):FireServer(box)
end
-- asked every frame, so each swing lands the moment the game's own limit (3 a second) lets it
on(game:GetService("RunService").Heartbeat, function()
	if os.clock() - (st.hitAt or 0) < 0.12 then strike(st.focus) return end
	if not e.click or plr:GetAttribute("InBossFight") then return end
	local r = body()
	if not r then return end
	for _, m in workspace.Enemies:GetChildren() do
		local b = m:FindFirstChild("Body")
		if b and (m:GetAttribute("Health") or 0) > 0 and Reach.punchHits(r.CFrame, b, b, Config.Combat.punchReach, Config.Combat.swingArcCos) then
			Attack._punch()
			return
		end
	end
end)
local function low()
	local _, h = body()
	return not h or h.Health / h.MaxHealth < 0.35
end
local function doCage(c)
	local id, mut = c:GetAttribute("HeroType"), c:GetAttribute("Mutation") or "None"
	local name = (mut ~= "None" and mut .. " " or "") .. Config.Heroes[id].displayName
	local key = tostring(c:GetAttribute("SpotKey")) .. tostring(c:GetAttribute("Cycle"))
	local had = plr:GetAttribute("HeroesFreed") or 0
	local cage = c:GetPivot().Position
	local quit = function() return not c.Parent or not kingdom() or refreshIn() < 4 or dragonOn() end
	st.text = "ไปช่วย " .. name
	local g = guardOf(c)
	-- with warp on, hit() jumps straight to the guard: no stop at the cage first
	if not (g and warping()) and not walk(cage, 16, quit) and not manual() then
		st.skip[key] = true
		say((c.Parent and "ไปไม่ถึง " or "กรงหายไปก่อนถึง ") .. name)
	end
	local t, seen, seenAt = os.clock(), nil, os.clock()
	while alive and e.cages and not manual() and not quit() and os.clock() - t < 120 do
		if low() then st.skip[key] = true say("เลือดน้อย ถอยจาก " .. name) goHome() return end
		if (plr:GetAttribute("HeroesFreed") or 0) > had then
			st.freed += 1
			say("ได้ " .. name)
			st.skip[key] = true
			return
		end
		local prompt = freePrompt(c)
		g = guardOf(c)
		if prompt then
			st.text = "เปิดกรง " .. name
			local r, h = body()
			if not r then task.wait(0.1) continue end
			if flat(r.Position - cage).Magnitude > 11 then if not warp(cage, 9) then h:MoveTo(cage) end
			else
				h:MoveTo(r.Position)
				pcall(fireproximityprompt, prompt)
				local asked = os.clock()
				repeat task.wait() until (plr:GetAttribute("HeroesFreed") or 0) > had or os.clock() - asked > 0.5
			end
		elseif g then
			local hp = g:GetAttribute("Health") or 0
			st.text = ("สู้ยาม %s %d%%"):format(name, hp / math.max(g:GetAttribute("MaxHealth") or 1, 1) * 100)
			if hp ~= seen then seen, seenAt = hp, os.clock() end
			if os.clock() - seenAt > 20 then st.skip[key] = true say("ตีไม่เข้า ข้าม " .. name) return end
			hit(g)
		else
			-- guard down: be at the cage before the prompt opens
			local r, h = body()
			if h and flat(r.Position - cage).Magnitude > 10 and not warp(cage, 9) then h:MoveTo(cage) end
			if os.clock() - seenAt > 25 then st.skip[key] = true say("ไม่เจอยามหรือปุ่มเปิดกรง " .. name) return end
		end
		task.wait(0.08)
	end
	if os.clock() - t >= 120 then st.skip[key] = true say("ช้าเกิน 2 นาที ข้าม " .. name) end
end

------------------------------------------------------------------ boss
-- how much of the boss the team should get through before it falls: 1 = enough to win.
-- share of the boss this team gets through; 3.3 is fitted on two full K6 fights that ended at 66% and 63% of 14.6M
local function chance(k)
	local b = Config.Bosses[Config.Kingdoms[k] and Config.Kingdoms[k].boss or ""]
	if not b or not b.bodyguard or not b.king then return 1 end
	local team = table.clone(Data.Get("party") or {})
	local legion = HeroStats.legion(team)
	local own = Data.Get("dragons") or {}
	for _, d in own.owned or {} do if table.find(own.equipped or {}, d.uid) then team[#team + 1] = d end end
	local sword = Config.Swords.list[(Data.Get("swords") or {}).equipped or 1]
	local dps, hp = 0, 0
	for _, h in team do
		local def = Config.Heroes[h.typeId] or Dragons.combatDef(h.typeId, h) or {}
		dps += HeroStats.damage(h, h, legion) / (def.attackInterval or 1)
		hp += HeroStats.health(h, h, legion)
	end
	dps = dps * Might.mult(Data.Get("might") or 0, Data.Get("conquered")) + (sword and sword.damage or 0) * Config.Combat.kingAttacksPerSecond
	local g, late = b.bodyguard, b.king.soul and b.king.soul.awakened
	local total = g.count * g.maxHealth + b.king.maxHealth + (late and late.maxHealth or 0)
	-- heroes land a bit over half of their paper damage; a refresh throws everybody out of the fight
	return 3.3 * dps * hp / (g.count * g.damage / g.attackInterval) / total, total / (dps * 0.55) + 20
end
local function chanceNow(k)
	if os.clock() > (st.oddsAt or 0) then
		local ok, v, secs = pcall(chance, k)
		st.odds, st.bossSecs, st.oddsAt = ok and v or 1, ok and secs or 90, os.clock() + 3
	end
	return st.odds
end
local function bossReady(k)
	local need = Might.limitOf(k)
	return e.boss and need and not table.find(Data.Get("conquered") or {}, k) and (Data.Get("might") or 0) >= need * e.bossAt / 100 and os.clock() > st.bossWait and chanceNow(k) >= math.max(0.9, (st.lostAt or 0) * 1.1) and refreshIn() > math.min(st.bossSecs, 270) and not dragonSoon()
end
-- eight ways to run: the open one that ends furthest from every enemy
local function retreat()
	local r, h = body()
	if not r then return end
	local best, score
	for a = 0, 7 do
		local to = r.Position + Vector3.new(math.cos(a * math.pi / 4), 0, math.sin(a * math.pi / 4)) * 18
		if clear(r.Position, to - Vector3.new(0, 3, 0)) then
			local d = math.huge
			for _, m in workspace.Enemies:GetChildren() do
				local b = m:FindFirstChild("Body")
				if b and (m:GetAttribute("Health") or 0) > 0 then d = math.min(d, flat(b.Position - to).Magnitude - b.Size.X / 2) end
			end
			if not score or d > score then best, score = to, d end
		end
	end
	if best then h:MoveTo(best) end
end
-- going() says whether the fight is still going
local function fight(label, going)
	local t, hide = os.clock(), false
	while alive and going() and os.clock() - t < 1200 do
		st.text = label
		local r, best, bd = body(), nil, nil
		if r and not manual() then
			-- the biggest enemy is the boss: stay on it, minions only when nothing bigger stands
			local big = 0
			for _, m in workspace.Enemies:GetChildren() do
				if not m:GetAttribute("CageGuard") and not m:GetAttribute("Dying") and (m:GetAttribute("Health") or 0) > 0 then
					local d, max = flat(m:GetPivot().Position - r.Position).Magnitude, m:GetAttribute("MaxHealth") or 0
					if d < 400 and (max > big or max == big and (not bd or d < bd)) then best, bd, big = m, d, max end
				end
			end
			local _, h = body()
			local hp = h and h.Health / h.MaxHealth or 0
			if hp < 0.5 then hide = true elseif hp > 0.85 then hide = false end
			if hide then
				st.text = label .. " (ถอยพักเลือด ฮีโร่ตีต่อ)"
				retreat()
				task.wait(0.15)
			elseif best then
				hit(best)
			end
		end
		task.wait(0.08)
	end
end
local function fightBoss(k)
	local state, left = State:FindFirstChild("Boss_" .. k), ""
	local from = State:GetAttribute("RefreshAt")
	fight("สู้บอส", function()
		if not (e.boss and plr:GetAttribute("InBossFight")) then return false end
		local stage, hp, max = state and state:GetAttribute("Stage"), state and state:GetAttribute("StageHealth") or 0, state and state:GetAttribute("StageMaxHealth") or 0
		if max > 0 and hp > 0 then left = ("%s เหลือ %d%%"):format(stage == "stage1" and "ยาม" or "บอส", math.ceil(hp / max * 100)) end
		return true
	end)
	local cut = State:GetAttribute("RefreshAt") ~= from or refreshIn() < 1
	task.wait(1)
	if not cut and alive and e.boss and not table.find(Data.Get("conquered") or {}, k) then st.lostAt = chanceNow(k) else st.lostAt = nil end
	say(table.find(Data.Get("conquered") or {}, k) and "ชนะบอส เปิดอาณาจักรใหม่" or "ยังไม่ชนะบอส " .. left .. (cut and " (กรงรีตัดจบ)" or ""))
end
local function doDragon()
	local d = State.WildDragon
	if kingdom() and kingdom() ~= ARENA then goHome() return end
	if not goTo(ARENA) then return end
	local at = d:GetAttribute("FightAt")
	local def = Config.Dragons.dragons[d:GetAttribute("TypeId") or ""]
	local name = def and def.displayName or "มังกร"
	local here = function() return wantDragon() and kingdom() == ARENA and d:GetAttribute("FightAt") == at end
	while alive and here() and not manual() and (d:GetAttribute("Phase") == "warn" or d:GetAttribute("Phase") == "gather") do
		st.text = ("รอ %s ลง %d วิ"):format(name, math.max(0, (at or 0) - workspace:GetServerTimeNow()))
		task.wait(0.3)
	end
	local fought = d:GetAttribute("Phase") == "fight"
	fight("สู้ " .. name, function() return here() and d:GetAttribute("Phase") == "fight" end)
	if fought and d:GetAttribute("Phase") ~= "fight" then
		st.dragonDone = at
		say("จบศึก " .. name)
		task.wait(5)
	end
end
local function doBoss(k)
	local f = workspace.Kingdoms[k]:FindFirstChild("Boss")
	local spot = f and f:FindFirstChild("Prompt")
	local prompt = spot and spot:FindFirstChildWhichIsA("ProximityPrompt", true)
	local state = State:FindFirstChild("Boss_" .. k)
	local stage = function() return state and state:GetAttribute("Stage") or "idle" end
	st.text = "ไปหาบอส"
	st.bossWait = os.clock() + 20
	if not prompt then say("หาปุ่มเริ่มบอสไม่เจอ") return end
	if not walk(spot.Position, 8) then return end
	-- one press can be lost right after a jump: press until the 10 s countdown shows, then wait for the fight
	local t, pressAt, from = os.clock(), 0, State:GetAttribute("RefreshAt")
	while alive and e.boss and not manual() and kingdom() == k and not plr:GetAttribute("InBossFight") and State:GetAttribute("RefreshAt") == from do
		if os.clock() - t > (stage() == "idle" and 8 or 25) then break end
		if stage() == "idle" and os.clock() - pressAt > 0.7 then
			pressAt = os.clock()
			local r, h = body()
			if r and flat(r.Position - spot.Position).Magnitude > 9 then h:MoveTo(spot.Position) end
			pcall(fireproximityprompt, prompt)
		end
		st.text = stage() == "countdown" and ("บอสเริ่มใน %d วิ"):format(math.max(0, (state:GetAttribute("StartsAt") or 0) - workspace:GetServerTimeNow())) or "กดเริ่มบอส"
		task.wait(0.1)
	end
	if plr:GetAttribute("InBossFight") then
		st.bossWait = os.clock() + 600
		fightBoss(k)
	else
		local r = body()
		say(("เริ่มบอสไม่ได้ (ปุ่ม%s ห่าง %d)"):format(prompt.Enabled and "เปิด" or "ปิด", r and flat(r.Position - spot.Position).Magnitude or -1))
		st.bossWait = os.clock() + 60
	end
end

------------------------------------------------------------------ upgrades (gold only)
local upgradeAt = 0
local function nextUpgrade()
	local U, gold, best = Config.Upgrades, (Data.Get("gold") or 0) - e.keep, nil
	local function add(kind, name, cost)
		if cost and cost <= gold and (not best or cost < best.cost) then best = { kind = kind, name = name, cost = cost } end
	end
	for kind, field in { barracks = "barracksLevel", training = "trainingLevel", castle = "castleLevel" } do
		local nxt = U[kind][(Data.Get(field) or 1) + 1]
		if e["up" .. kind:sub(1, 1):upper() .. kind:sub(2)] then add(kind, ({ barracks = "ค่ายทหาร", training = "ลานฝึก", castle = "ปราสาท" })[kind], nxt and nxt.cost) end
	end
	local slots = Data.Get("partySlots") or U.partySlots.start
	if e.upParty and slots < U.partySlots.max then add("party", "ช่องปาร์ตี้", U.partySlots.costs[slots + 1]) end
	if e.upMutate then
		-- the fighting party first (a mutation multiplies damage and health), then the ones earning gold
		local team = table.clone(HeroStats.sortByIncome(Data.Get("party") or {}))
		for i, h in HeroStats.sortByIncome(Data.Get("army") or {}) do
			if i <= HeroStats.barracks(Data.Get("barracksLevel") or 1).slots then team[#team + 1] = h end
		end
		for _, h in team do
			if Config.Heroes[h.typeId] and not Station.mutated(h) then
				local cost = Station.price("hero", h.typeId, Data.Get("conquered"))
				if cost and cost <= gold then
					if not best or cost < best.cost then best = { kind = "mutate", name = " Mutation ให้ " .. Config.Heroes[h.typeId].displayName, cost = cost, uid = h.uid } end
					break
				end
			end
		end
	end
	return best
end
local function useMage(action, uid, source)
	local mage = workspace.Hub.Markers:FindFirstChild("MutationMage")
	if not mage then return end
	markYard()
	leaveTraining()
	if not walk(mage:GetPivot().Position, 24, nil, true) then return end
	local now = workspace:GetServerTimeNow()
	local rolls = Station.state({ mutationStation = Data.Get("mutationStation"), premium = Data.Get("premium") }, now).rolls
	local ok, res = pcall(function() return Remotes.func("MutationRequest"):InvokeServer(action, "hero", uid, rolls, source) end)
	task.wait(0.5)
	return ok and type(res) == "table" and res.ok
end
-- the free daily reroll only goes to a Silver hero: Silver is the lowest, so it can never get worse
local function freeRollTarget()
	if not e.freeMut or os.clock() < (st.rollAt or 0) then return end
	local state = Station.state({ mutationStation = Data.Get("mutationStation"), premium = Data.Get("premium") }, workspace:GetServerTimeNow())
	if not state.freeReady then return end
	local all = table.clone(Data.Get("army") or {})
	for _, h in Data.Get("party") or {} do all[#all + 1] = h end
	for _, h in HeroStats.sortByIncome(all) do
		if h.mutationId == "Silver" and Config.Heroes[h.typeId] then return h end
	end
end
local function doUpgrade(u)
	st.text = "อัปเกรด" .. u.name
	upgradeAt = os.clock() + 8
	if u.kind == "mutate" then
		if useMage("mutate", u.uid) then say("ใส่" .. u.name .. "แล้ว") else upgradeAt = os.clock() + 60 end
		return
	end
	if u.kind == "barracks" or u.kind == "party" then
		pcall(function() Remotes.func("ArmyRequest"):InvokeServer(u.kind == "party" and "buyPartySlot" or "upgradeBarracks") end)
	else
		local c = castle()
		local p
		for _, x in c and c:GetDescendants() or {} do
			if x:IsA("ProximityPrompt") and x.Name == (u.kind == "training" and "TrainUpgrade" or "Upgrade") then p = x break end
		end
		if not p then return end
		markYard()
		leaveTraining()
		local at = p.Parent:IsA("Attachment") and p.Parent.WorldPosition or p.Parent:GetPivot().Position
		if walk(at, 8, nil, true) then pcall(fireproximityprompt, p) end
	end
	task.wait(1.5)
	local again = nextUpgrade()
	if not again or again.kind ~= u.kind or again.cost ~= u.cost then say("อัปเกรด" .. u.name .. "แล้ว") else upgradeAt = os.clock() + 60 end
end

------------------------------------------------------------------ brain
task.spawn(function()
	while alive do
		local ok, err = pcall(function()
			if not busy() then st.text = "ยังไม่ได้เปิดอะไร" return end
			if not Data.IsReady() or not body() or covered() then st.text = "รอโหลด" return end
			st.rush = e.cages and not kingdom() and nextTrip() ~= nil
			if manual() then st.text = "คุณบังคับอยู่ พักก่อน" return end
			local k, here = bestKingdom(), kingdom()
			if dragonOn() and (not plr:GetAttribute("InBossFight") or here == ARENA) then doDragon() return end
			if plr:GetAttribute("InBossFight") and here ~= ARENA then
				-- thrown out of the dragon arena the flag stays up for a moment: that is no castle boss
				if e.boss and here then fightBoss(here) end
				return
			end
			if not here and upgrading() and os.clock() > upgradeAt then
				local u = nextUpgrade()
				if u then doUpgrade(u) return end
			end
			local roll = not here and freeRollTarget()
			if roll then
				st.text, st.rollAt = "สุ่ม Mutation ฟรี", os.clock() + 300
				if useMage("reroll", roll.uid, "free") then say("สุ่ม Mutation ฟรีให้ " .. Config.Heroes[roll.typeId].displayName) end
				return
			end
			if here then
				if here == k and bossReady(k) then doBoss(k) return end
				local c = e.cages and refreshIn() > 15 and pickCage()
				if c then doCage(c) return end
				st.done[here] = State:GetAttribute("RefreshAt")
				goHome()
				return
			end
			local hunt = e.cages and refreshIn() > 20 and nextTrip()
			local trip = hunt or bossReady(k) and k
			if trip and not low() then
				if not goTo(trip) and not manual() then
					st.fail = (st.fail or 0) + 1
					if st.fail > 2 then st.fail, st.done[trip], st.bossWait = 0, State:GetAttribute("RefreshAt"), os.clock() + 300 end
				end
			elseif e.cages and (refreshIn() < 4 or refreshIn() > 293) and not low() then
				stage(k)
			elseif e.train then
				train()
			else
				st.text = e.cages and "รอบนี้ไม่มีตัวที่เลือก รอรอบใหม่" or "รอ"
			end
		end)
		if not ok then st.err = tostring(err) end
		task.wait(0.1)
	end
end)

task.spawn(function()
	while alive do
		if Data.IsReady() and os.clock() > (st.rewardAt or 0) then
			local function ask(key, label, name, arg)
				if not e[key] then return end
				st.rewardAt = os.clock() + 120
				local ok, r = pcall(function() return Remotes.func(name):InvokeServer(arg) end)
				if ok and type(r) == "table" and r.ok then say("รับ" .. label .. "แล้ว") end
				task.wait(1)
			end
			ask("index", "รางวัลสมุดสะสม", "IndexRequest", "claimAll")
			ask("dailyHero", "ฮีโร่ฟรี", "DailyPackRequest", "claim")
			ask("dailyHero", "ฮีโร่เวลาเล่น", "DailyPackRequest", "play")
			ask("dailyEgg", "ไข่ฟรี", "DailyEggRequest", "claim")
		end
		task.wait(1)
	end
end)

------------------------------------------------------------------ eggs and team
task.spawn(function()
	local seen = {}
	local function ask(name, what, arg)
		local ok, res = pcall(function() return Remotes.func(name):InvokeServer(what, arg) end)
		if ok and type(res) == "table" then
			if not res.ok and res.msg and seen[what] ~= res.msg then seen[what] = res.msg say(tostring(res.msg)) end
			return res.ok
		end
	end
	local function newest(list)
		local n = #list
		for _, h in list do n += (tonumber(h.uid) or 0) * 1000 end
		return n
	end
	while alive do
		pcall(function()
			if not Data.IsReady() or kingdom() then return end -- the team is locked while fighting
			local d = Data.Get("dragons") or {}
			if e.hatch then
				local now, waiting, used = workspace:GetServerTimeNow(), 0, 0
				for _, egg in table.clone(d.eggs or {}) do
					-- seat 0 = still waiting for a spot
					local seated = (tonumber(egg.seat) or 0) > 0
					if seated or egg.instant then
						if seated then used += 1 end
						if (egg.readyAt or math.huge) <= now or egg.instant then
							if ask("DragonRequest", "hatch", egg.uid) then
								if seated then used -= 1 end
								say("ฟักไข่ " .. tostring(egg.rarity) .. " แล้ว")
							end
							task.wait(1)
						end
					else
						waiting += 1
					end
				end
				for _ = 1, math.min(waiting, Dragons.eggSeats(d, Data.Get("premium")) - used) do
					if not ask("DragonRequest", "placeBest") then break end
					say("วางไข่ในช่องว่างแล้ว")
					task.wait(0.5)
				end
			end
			if e.eqHero then
				-- the slot count is part of it: a new slot changes nothing else, and it stayed empty
				local party, slots = Data.Get("party") or {}, Data.Get("partySlots") or 2
				local now = newest(Data.Get("army") or {}) .. "/" .. newest(party) .. "/" .. slots
				if seen.heroes ~= now and ask("ArmyRequest", "autoBest") then seen.heroes = now say("ใส่ฮีโร่ชุดเก่งสุดแล้ว") end
			end
			if e.eqDragon then
				d = Data.Get("dragons") or {}
				local now = newest(d.owned or {}) .. "/" .. tostring(d.dragonSlotsGold) .. "/" .. #(d.equipped or {})
				if seen.dragons ~= now and ask("DragonRequest", "equipBest") then seen.dragons = now say("ใส่มังกรตัวเก่งสุดแล้ว") end
			end
			if not e.eqHero then seen.heroes = nil end
			if not e.eqDragon then seen.dragons = nil end
		end)
		task.wait(3)
	end
end)

on(plr.Idled, function()
	if e.antiAfk then
		local vu = game:GetService("VirtualUser")
		vu:CaptureController()
		vu:ClickButton2(Vector2.new())
	end
end)

------------------------------------------------------------------ window
local Win
getgenv().__CKOFF = function()
	alive = false
	for _, c in conns do c:Disconnect() end
	for b in blocks do b:Destroy() end
	feel:Destroy()
	if Win then pcall(function() Win:Unload() end) end
end
getgenv().__CK = { e = e, st = st, pickCage = pickCage, floor = floorIncome, next = nextUpgrade, best = bestKingdom, route = route, body = body, goTo = goTo, goHome = goHome, worth = worthGoing, trip = nextTrip, dragonOn = dragonOn, cagesLeft = cagesLeft, scan = scan, wanted = wanted, chance = chance }

local okL, Lib = pcall(function()
	return loadstring(getgenv().__TS_MACLIB or game:HttpGet("https://github.com/biggaboy212/Maclib/releases/latest/download/maclib.txt"))()
end)
if not okL or not Lib then warn("[Conquer] MacLib failed: " .. tostring(Lib)) return end
Win = Lib:Window({ Title = "Conquer a Kingdom", Subtitle = "ช่วยฮีโร่ · ฝึก · สู้บอส", DragStyle = 1, ShowUserInfo = true, AcrylicBlur = false })
local TG = Win:TabGroup()
local Tabs = {
	Farm = TG:Tab({ Name = "Farm", Image = "rbxassetid://10723407389" }),
	Upgrade = TG:Tab({ Name = "Upgrade", Image = "rbxassetid://10723434711" }),
	Reward = TG:Tab({ Name = "Reward", Image = "rbxassetid://10734898355" }),
	Settings = TG:Tab({ Name = "Settings", Image = "rbxassetid://10734950309" }),
}
local function toggle(sec, name, key, after)
	sec:Toggle({ Name = name, Default = e[key], Callback = function(v) e[key] = v save() if after then after() end end }, "CK" .. key)
end
local function pick(sec, name, key, values, label)
	local opts, def = {}, 1
	for i, v in values do opts[i] = label and label(v) or tostring(v) if v == e[key] then def = i end end
	sec:Dropdown({ Name = name, Multi = false, Required = true, Options = opts, Default = def, Callback = function(v)
		if type(v) == "table" then for k, yes in v do v = type(k) == "number" and yes or k break end end
		local i = table.find(opts, v)
		if i then e[key] = values[i] st.done = {} save() end
	end }, "CK" .. key)
end
local function short(n)
	for _, u in { { 1e15, "Qa" }, { 1e12, "T" }, { 1e9, "B" }, { 1e6, "M" }, { 1e3, "K" } } do
		if n >= u[1] then return ("%.4g%s"):format(n / u[1], u[2]) end
	end
	return ("%d"):format(n)
end

local function retry() st.done, st.skip, st.bossWait = {}, {}, 0 end
local F = Tabs.Farm:Section({ Side = "Left" })
F:Header({ Text = "ช่วยฮีโร่" })
toggle(F, "Auto ช่วยฮีโร่จากกรง", "cages", retry)
toggle(F, "Auto คลิกตี (ไวสุดที่เกมให้)", "click")
toggle(F, "วาร์ปแทนเดิน (เสี่ยงโดนเตะกว่าเดิน)", "warp", function() st.noWarp, st.pulls = nil, 0 end)
local places = { "Auto" }
for _, k in Config.Kingdoms.order do if k ~= "K0" and k ~= "K10" then places[#places + 1] = k end end
pick(F, "ด่านหลัก", "kingdom", places, function(k) return k == "Auto" and "Auto (ไกลสุดที่เปิด)" or k:sub(2) .. ". " .. Config.Kingdoms[k].displayName end)
pick(F, "ด่านหลักเอาขั้นต่ำ", "rarity", RARITIES)
pick(F, "Mutation", "mutation", MUTS, function(m)
	return m == "Any" and "ทั้งหมด" or (m == "Chosen" or m == "Infernal") and "เฉพาะ " .. m or m .. " ขึ้นไป"
end)
toggle(F, "เอาเฉพาะตัวที่ดีกว่าที่มี หรือยังไม่เคยได้", "better", retry)
F:Header({ Text = "ฝึกและบอส" })
toggle(F, "Auto ฝึก Might ตอนว่าง", "train")
toggle(F, "Auto สู้บอส", "boss", retry)
toggle(F, "Auto ล่ามังกรป่า", "dragon")
pick(F, "เริ่มสู้บอสเมื่อ Might ถึง", "bossAt", { 50, 75, 100, 150 }, function(v) return v .. "% ของที่แนะนำ" end)
local F3 = Tabs.Farm:Section({ Side = "Left" })
F3:Header({ Text = "แวะด่านอื่น หลังเก็บด่านล่าสุดหมด (เลือกขั้นต่ำ)" })
for i = 9, 1, -1 do
	local have, list = {}, { "Off" }
	for _, id in Config.Kingdoms["K" .. i].heroPool do have[Config.Heroes[id].rarity] = true end
	for _, v in RARITIES do if have[v] then list[#list + 1] = v end end
	pick(F3, i .. ". " .. Config.Kingdoms["K" .. i].displayName, "k" .. i, list, function(v) return v == "Off" and "ไม่แวะ" or v .. (v == list[#list] and "" or " ขึ้นไป") end)
end
local F2 = Tabs.Farm:Section({ Side = "Right" })
F2:Header({ Text = "ตอนนี้" })
local farmLbl = F2:Label({ Text = "-" })
F2:Header({ Text = "ล่าสุด" })
local logLbl = F2:Label({ Text = "-" })

local U = Tabs.Upgrade:Section({ Side = "Left" })
U:Header({ Text = "อัปเกรดด้วยทอง" })
toggle(U, "ลานฝึก (ได้ Might ไวขึ้น)", "upTraining")
toggle(U, "ปราสาท (ได้ทองมากขึ้น)", "upCastle")
toggle(U, "ค่ายทหาร (ฮีโร่ทำเงินได้มากตัวขึ้น)", "upBarracks")
toggle(U, "ช่องปาร์ตี้ (พาฮีโร่ไปสู้เพิ่ม)", "upParty")
toggle(U, "ใส่ Mutation ให้ฮีโร่ที่ยังไม่มี (ตัวเก่งก่อน)", "upMutate")
pick(U, "เก็บทองไว้", "keep", { 0, 1e6, 1e7, 1e8, 1e9, 1e10, 1e12 }, function(v) return v == 0 and "ไม่เก็บ" or short(v) end)
local U2 = Tabs.Upgrade:Section({ Side = "Right" })
U2:Header({ Text = "ทีมและไข่" })
toggle(U2, "Auto Equip Best Heroes", "eqHero")
toggle(U2, "Auto Equip Best Dragon", "eqDragon")
toggle(U2, "Auto Hatch Egg (ฟัก + วางใบใหม่)", "hatch")
U2:Header({ Text = "ราคาขั้นถัดไป" })
local upLbl = U2:Label({ Text = "-" })

local function soon() st.rewardAt = 0 end
local R = Tabs.Reward:Section({ Side = "Left" })
R:Header({ Text = "รับของฟรี" })
toggle(R, "ฮีโร่ฟรี (รายวัน + เวลาเล่น)", "dailyHero", soon)
toggle(R, "ไข่มังกรฟรี", "dailyEgg", soon)
toggle(R, "รางวัลสมุดสะสม", "index", soon)
toggle(R, "สุ่ม Mutation ฟรีวันละครั้ง (เฉพาะตัว Silver)", "freeMut")

local S = Tabs.Settings:Section({ Side = "Left" })
S:Keybind({ Name = "เปิด/ปิด UI", Blacklist = false, Default = Enum.KeyCode.RightShift, Callback = function() pcall(function() Win:SetState(not Win:GetState()) end) end }, "CKToggleUI")
toggle(S, "Anti-AFK", "antiAfk")
S:Label({ Text = "กด WASD เมื่อไหร่ คุณได้คุมเองทันที ปล่อย 8 วินาทีแล้วทำต่อ" })

task.spawn(function()
	while alive do
		pcall(function()
			local k = bestKingdom()
			local need = k and Might.limitOf(k)
			local peek = ""
			for i = 9, 1, -1 do
				local x = st.scan["K" .. i]
				if x and x.round == State:GetAttribute("RefreshAt") and wanted("K" .. i) then
					local top, n = nil, 0
					for _, h in x.list do if h.gone then continue end n += 1 if not top or rankOf(h.id) > rankOf(top) then top = h.id end end
					peek ..= ("\nส่องด่าน %d: %d กรง ดีสุด %s"):format(i, n, top and Config.Heroes[top].rarity or "-")
				end
			end
			local wild = State:FindFirstChild("WildDragon")
			local left = wild and math.max(0, math.ceil((wild:GetAttribute("NextAt") or 0) - workspace:GetServerTimeNow())) or 0
			local phase = wild and wild:GetAttribute("Phase")
			local dragon = (phase == "gather" or phase == "fight") and "มาแล้ว!" or ("อีก %d:%02d นาที"):format(left // 60, left % 60)
			farmLbl:UpdateName(("%s\nอาณาจักร: %s\nMight %s / แนะนำ %s · แรงทีมสู้บอสได้ %s\nช่วยแล้ว %d ตัว · กรงรีใน %d วิ%s\nมังกรป่า: %s"):format(st.text,
				k and Config.Kingdoms[k].displayName or "-", short(Data.Get("might") or 0), need and short(need) or "-", need and ("~%d%%"):format(math.min(chanceNow(k) * 100, 999)) or "-", st.freed, math.max(0, refreshIn()), peek, dragon))
			logLbl:UpdateName(#st.log > 0 and table.concat(st.log, "\n") or "-")
			local C, out = Config.Upgrades, { "ทองที่มี " .. short(Data.Get("gold") or 0) }
			for _, x in { { "ลานฝึก", "training", "trainingLevel" }, { "ปราสาท", "castle", "castleLevel" }, { "ค่ายทหาร", "barracks", "barracksLevel" } } do
				local lv = Data.Get(x[3]) or 1
				out[#out + 1] = ("%s Lv %d: %s"):format(x[1], lv, C[x[2]][lv + 1] and short(C[x[2]][lv + 1].cost) or "เต็มแล้ว")
			end
			local p = Data.Get("partySlots") or 2
			out[#out + 1] = ("ช่องปาร์ตี้ %d: %s"):format(p, C.partySlots.costs[p + 1] and short(C.partySlots.costs[p + 1]) or "เต็มแล้ว")
			upLbl:UpdateName(table.concat(out, "\n"))
		end)
		task.wait(0.5)
	end
end)
Tabs.Farm:Select()
