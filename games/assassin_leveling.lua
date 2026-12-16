-- +1 Assassin Leveling (place 120731410233153, universe 10767824942)
-- Read from the game's own client code (2026-12-16):
--   Rebirth:   Remotes.Rebirth:FireServer() once attr Nivel >= Balance.rebirthMeta(Rebirths)     (RebirthPanel)
--   Click:     Remotes.Click:FireServer() per mouse click (DanzaCliente); the server counts ~5/s
--              (measured: 5/s and 20/s gave the exact same Strength), idle pay comes from standing in a zone.
--   Zones:     Shared.Areas.LISTA, open = Areas.abierta(plr, def, Rebirths); stand on Areas.suelo(def);
--              the game's BucleZona fires ZonaEntro by itself while you stand there.
--   Win runs:  stages are arenas in a line (CollectionService tag "ArenaPieza", attrs Stage/Pieza:
--              puerta / arena / bloqueo / salida). Walk into the arena -> mobs spawn (client side) -> the
--              game's own auto combat kills them -> attr CarreraMax = stage -> walk on. Standing on a stage's
--              WinPad (Model with WinValue+Stage, part WinPadHitbox/Touch) pays WinValue and the server sends
--              you back to the lobby (game's WinPadLocal fires WinPadToque itself). x2 pads are gamepass.
--   Daggers:   workspace.PADS.Pads[*] attr Index, Led.Equipar.Prompt (ProximityPrompt, 9 studs).
--              Only Armas.siguiente(plr) can be bought, price Armas.precio(i) in Wins. Equip = same prompt.
--   Worlds:    Shared.Mundos.get(w) = {primero, ultimo}; travel = Remotes.Mundo:FireServer("viajar", w) for
--              w <= attr MundoMax (PanelMundo); attr Mundo = current; Mundos.losaSpawn(w) = hub spawn.
--   Eggs:      Remotes.Huevo_Abrir:InvokeServer(egg, 1|3) -> {pet=..} / {varios={..}} / {error="wins"|"lleno"|
--              "tickets"|"mundo"|...}. Answers from anywhere (no need to stand at the egg). Huevo_Revelar
--              OnClientEvent plays the hatch scene. Prices are HuevoGui.Logic's table (copied below).
--   Fuse:      Remotes.Pets_Fusionar:InvokeServer(model, level) -> true | false,"faltan"; needs
--              PetData.FUSION[level] (4) copies; levels 0 -> 1 VOID -> 2 RAINBOW. Inventory =
--              PetsPropios.leer(plr) JSON [{m=model, s=false|1|2}], equipped = attr EquippedPetsJSON.
--   Server clears: the client fires Arena.Remotos.Limpio(stage, true) per cleared stage, in order; the server
--              records attr LimpioHasta and only pays pads <= LimpioHasta. CarreraMax is client-side only.
--              If one Limpio is refused (we had already left the arena) the chain stops and no pad pays.
--   Mob specials: warning part (circle = Cylinder, lane = box, Transparency 0.62) in workspace._AvisosMobs;
--              the hit is checked the moment the warning disappears (radius + 0.8), not when it appears.

getgenv().__PLA1 = (getgenv().__PLA1 or 0) + 1
local G = getgenv().__PLA1
pcall(function() if getgenv().__PLA1W then getgenv().__PLA1W:Unload() end end)
getgenv().__PLA1W = nil
local function alive() return getgenv().__PLA1 == G end

local setIdentity = setthreadidentity or set_thread_identity or setidentity or setthreadcontext
local function restoreCaps() pcall(function() if setIdentity then setIdentity(8) end end) end

local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local HS = game:GetService("HttpService")
local CS = game:GetService("CollectionService")
local UIS = game:GetService("UserInputService")
local TweenService = game:GetService("TweenService")
local RunService = game:GetService("RunService")
local GuiService = game:GetService("GuiService")
local TeleportService = game:GetService("TeleportService")
local VirtualUser = game:GetService("VirtualUser")
local plr = Players.LocalPlayer

local Remotes = RS:WaitForChild("Remotes")
local Rebirth = Remotes:WaitForChild("Rebirth", 30)
local Click = Remotes:WaitForChild("Click", 30)
local Shared = RS:WaitForChild("Shared")
local function need(name) local ok, m = pcall(function() return require(Shared:WaitForChild(name, 30)) end) return ok and m or nil end
local Balance, Areas, Armas, Mundos = need("Balance"), need("Areas"), need("Armas"), need("Mundos")
local Huevos, PetsPropios = need("Huevos"), need("PetsPropios")
local PetData do local ok, m = pcall(function() return require(RS:WaitForChild("PetData", 30)) end) PetData = ok and m or nil end
local MundoR = Remotes:WaitForChild("Mundo", 10)
local EggR, RevealR, FuseR = Remotes:WaitForChild("Huevo_Abrir", 10), Remotes:FindFirstChild("Huevo_Revelar"), Remotes:WaitForChild("Pets_Fusionar", 10)
local EquipR = Remotes:FindFirstChild("Pets_SetEquipped")
local Pases do local ok, m = pcall(function() return require(RS:WaitForChild("Shared"):WaitForChild("Pases", 10)) end) Pases = ok and m or nil end
local WinPadR = RS:FindFirstChild("Arena") and RS.Arena:FindFirstChild("Remotos") and RS.Arena.Remotos:FindFirstChild("WinPadToque")
-- the Upgrades (skill tree) menu: the game closes it every time HP drops, so the farm pauses while it is open
local function menuOpen()
	local g = plr:FindFirstChild("PlayerGui") and plr.PlayerGui:FindFirstChild("SkillTreeGui")
	return g ~= nil and g.Enabled
end

-- ------------------------------------------------------------------ settings
local SF = ("AssassinLeveling/state_%d.json"):format(plr.UserId)
local DEFAULTS = {rebirth = true, click = true, farm = false, mode = "win", move = "walk", buySword = false, hpLeave = 0.7, clickRate = 0, skill = true, dodge = true, kite = false,
	world = 0, eggAuto = false, egg = "best", eggAmount = 3, eggKeepSword = true, hideHatch = true, fuseAuto = false, petEquip = false,
	antiAfk = true, reconnect = true}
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
		if makefolder and not isfolder("AssassinLeveling") then makefolder("AssassinLeveling") end
		writefile(SF, HS:JSONEncode(e))
	end)
end
sv()

local st = {rebirths = 0, last = "-", err = "-", wd = "-", act = "-", runs = 0, wins = 0, best = 0, bought = "-", lastRun = "-",
	deaths = 0, retreats = 0, skills = 0, dodges = 0, kites = 0, hits = 0, fighting = false, arena = nil, cashing = false,
	eggs = 0, lastEgg = "-", egg = "-", fused = 0, lastFuse = "-", fuse = "-", equipped = 0, lastEquip = "-", equip = "-"}
local fn = {}
getgenv().__PLA1DBG = {e = e, st = st, fn = fn}

-- the game's attack dash can fling the character past the arena wall onto a Win pad: the pad pays only the
-- stages done so far and ends the run. While a run is going, hold back the game's pad touches; cashIn lifts it.
if WinPadR and hookmetamethod and getnamecallmethod then
	local old
	old = hookmetamethod(game, "__namecall", newcclosure(function(self, ...)
		if self == WinPadR and getnamecallmethod() == "FireServer" and st.inRun and not st.cashing and alive() and e.farm then
			st.padBlocked = (st.padBlocked or 0) + 1
			return
		end
		return old(self, ...)
	end))
end

local function num(name, def) return tonumber(plr:GetAttribute(name)) or def end
local function short(n)
	n = tonumber(n) or 0
	for _, u in ipairs({{1e24, "Sp"}, {1e21, "Sx"}, {1e18, "Qi"}, {1e15, "Qa"}, {1e12, "T"}, {1e9, "B"}, {1e6, "M"}, {1e3, "K"}}) do
		if n >= u[1] then return ("%.2f%s"):format(n / u[1], u[2]) end
	end
	return tostring(math.floor(n))
end
local function meta()
	local m
	if Balance and Balance.rebirthMeta then pcall(function() m = Balance.rebirthMeta(num("Rebirths", 0)) end) end
	return tonumber(m) or num("RebirthMeta", math.huge)
end

-- ------------------------------------------------------------------ character + player-busy
local function charParts()
	local ch = plr.Character
	local hum = ch and ch:FindFirstChildOfClass("Humanoid")
	local hrp = ch and ch:FindFirstChild("HumanoidRootPart")
	if hum and hrp and hum.Health > 0 then return ch, hum, hrp end
end
local lastUserMove = -math.huge
local KEYS = {[Enum.KeyCode.W] = true, [Enum.KeyCode.A] = true, [Enum.KeyCode.S] = true, [Enum.KeyCode.D] = true,
	[Enum.KeyCode.Up] = true, [Enum.KeyCode.Down] = true, [Enum.KeyCode.Left] = true, [Enum.KeyCode.Right] = true}
local inputConn = UIS.InputBegan:Connect(function(i, gp)
	if not gp and KEYS[i.KeyCode] then lastUserMove = os.clock() end
end)
local function userBusy()
	if os.clock() - lastUserMove < 3 then return true end
	for k in pairs(KEYS) do if UIS:IsKeyDown(k) then lastUserMove = os.clock() return true end end
	return false
end

-- ------------------------------------------------------------------ movement (walk / tween / teleport)
local MOVE_SPEED = {tween = 70}
local function flat(v) return Vector3.new(v.X, 0, v.Z) end
-- moves to `pos` (Y is ignored for walk); returns true when within `radius`
-- `accept(position)` (optional): landing anywhere it returns true counts (e.g. anywhere inside an arena)
local function moveTo(pos, radius, timeout, accept)
	radius = radius or 4
	local _, hum, hrp = charParts()
	if not hum then return false end
	local mode = e.move
	if mode == "teleport" then
		-- the game's attack dash can overwrite the CFrame for a moment: check we landed, retry a few times
		local function landed(r)
			return (flat(r.Position) - flat(pos)).Magnitude <= radius + 3 or (accept ~= nil and accept(r.Position))
		end
		for try = 1, 15 do
			local _, _, r = charParts()
			if not r then return false end
			plr.Character:PivotTo(CFrame.new(pos.X, pos.Y + 3, pos.Z) * (r.CFrame - r.Position))
			r.AssemblyLinearVelocity = Vector3.zero
			local t0 = os.clock()
			repeat RunService.Heartbeat:Wait() until os.clock() - t0 >= 0.08 or not landed(r)
			if landed(r) then return true end
			st.tpRetry = (st.tpRetry or 0) + 1
			task.wait(0.05)
		end
		return false
	elseif mode == "tween" then
		local target = CFrame.new(pos.X, math.max(pos.Y + 3, hrp.Position.Y), pos.Z) * (hrp.CFrame - hrp.Position)
		local dist = (hrp.Position - target.Position).Magnitude
		local tw = TweenService:Create(hrp, TweenInfo.new(math.max(0.05, dist / MOVE_SPEED.tween), Enum.EasingStyle.Linear), {CFrame = target})
		tw:Play()
		local t0 = os.clock()
		while alive() and e.farm and tw.PlaybackState == Enum.PlaybackState.Playing do
			if userBusy() or not charParts() then tw:Cancel() return false end
			if os.clock() - t0 > (timeout or 30) then tw:Cancel() return false end
			task.wait(0.05)
		end
		pcall(function() hrp.AssemblyLinearVelocity = Vector3.zero end)
		return (flat(hrp.Position) - flat(pos)).Magnitude <= radius + 2
	end
	-- walk: re-issue MoveTo (it gives up after 8 s), stop if the player takes over
	local t0, lastIssue = os.clock(), 0
	while alive() and e.farm do
		local _, h2, r2 = charParts()
		if not h2 then return false end
		if (flat(r2.Position) - flat(pos)).Magnitude <= radius then return true end
		if userBusy() then return false end
		if os.clock() - t0 > (timeout or 30) then return false end
		if os.clock() - lastIssue > 2 then lastIssue = os.clock(); h2:MoveTo(Vector3.new(pos.X, r2.Position.Y, pos.Z)) end
		task.wait(0.1)
	end
	return false
end
fn.moveTo = moveTo

-- ------------------------------------------------------------------ world map
local function worldInfo()
	local w = num("Mundo", 1)
	local d
	if Mundos then pcall(function() d = Mundos.get(w) end) end
	return w, d
end
-- stage -> {arena=Part, bloqueo=Part, salida=Part, puerta=Part}
local function stagePieces()
	local t = {}
	for _, x in ipairs(CS:GetTagged("ArenaPieza")) do
		local s, p = x:GetAttribute("Stage"), x:GetAttribute("Pieza")
		if s and p and x:IsA("BasePart") and x:IsDescendantOf(workspace) then
			t[s] = t[s] or {}
			t[s][p] = x
		end
	end
	return t
end
local function winPad(stage)
	for _, m in ipairs(workspace:GetDescendants()) do
		if m:IsA("Model") and m:GetAttribute("Stage") == stage and m:GetAttribute("WinValue") ~= nil
			and not m.Name:lower():find("x2winpad", 1, true) then
			local hb = m:FindFirstChild("WinPadHitbox", true) or m:FindFirstChild("Touch", true)
			return m, hb
		end
	end
end
fn.stagePieces, fn.winPad = stagePieces, winPad
local function lobbySpawn(w)
	local sp
	if Mundos and Mundos.losaSpawn then pcall(function() sp = Mundos.losaSpawn(w) end) end
	if not (sp and sp:IsA("BasePart")) then sp = workspace:FindFirstChild("_SpawnMundo" .. w) end
	if sp and sp:IsA("BasePart") then return sp end
end

-- ------------------------------------------------------------------ Strength mode: best open zone
local function bestZone()
	if not Areas or not Areas.LISTA then return nil end
	local best
	for _, d in ipairs(Areas.LISTA) do
		local ok, open = pcall(Areas.abierta, plr, d, num("Rebirths", 0))
		local floor = ok and open and Areas.suelo(d)
		if floor and (not best or (d.mult or 0) > (best.mult or 0)) then best = d end
	end
	return best
end
fn.bestZone = bestZone
local function strengthStep()
	local z = bestZone()
	if not z then st.act = "หาโซนเทรนไม่เจอ"; return end
	local floor = Areas.suelo(z)
	local _, _, hrp = charParts()
	if not hrp then return end
	local here
	pcall(function() here = Areas.zonaDe(hrp.Position) end)
	if here == z then st.act = "ยืนเทรนที่โซน " .. tostring(z.nombre); return end
	st.act = "เดินไปโซน " .. tostring(z.nombre)
	moveTo(floor.Position, 2, 40)
end

-- ------------------------------------------------------------------ Win mode: run as far as possible, cash in
local STAGE_LIMIT = 25      -- seconds a stage may take before the run is cashed in
local slow = {stage = nil, n = 0}
-- The game heals you (Curar) each time you step into a new arena, so damage only counts inside one stage.
-- danger = first stage where HP fell under the line (or we died): runs stop before it and cash in there.
-- It is forgotten after a rebirth, a new dagger, or 20 minutes, so the bot tries deeper again once stronger.
local danger = {stage = math.huge, at = 0, rb = -1, arma = -1}
local function dangerLimit()
	if os.clock() - danger.at > 1200 or danger.rb ~= num("Rebirths", 0) or danger.arma ~= num("ArmaPad", 1) then
		danger.stage = math.huge
	end
	return danger.stage
end
local function markDanger(s, why)
	st.dangerWhy = ("%s ด่าน %d: %s"):format(os.date("%H:%M"), s, why or "?")
	if s < danger.stage or dangerLimit() == math.huge then danger.stage = s end
	danger.at, danger.rb, danger.arma = os.clock(), num("Rebirths", 0), num("ArmaPad", 1)
end
fn.danger = danger

-- ------------------------------------------------------------------ worlds
-- Auto = the highest unlocked world whose first stage is still below the danger line, so a world the
-- character cannot clear yet drops back to the one before (and is tried again once the danger memory resets).
local travelFail = {}
local function worldDef(w) local d; if Mundos then pcall(function() d = Mundos.get(w) end) end return d end
local function targetWorld()
	local cur, maxW = num("Mundo", 1), num("MundoMax", 1)
	local pick = tonumber(e.world) or 0
	if pick > 0 then
		pick = math.min(pick, maxW)
		if os.clock() - (travelFail[pick] or -1e9) < 300 then return cur end
		return pick
	end
	local lim = dangerLimit()
	for w = maxW, 1, -1 do
		local d = worldDef(w)
		if d and d.primero < lim and os.clock() - (travelFail[w] or -1e9) > 300 then return w end
	end
	return cur
end
local function worldStep()
	if not (MundoR and Mundos) then return false end
	local want, cur = targetWorld(), num("Mundo", 1)
	if want == cur then return false end
	st.act = ("ย้ายไป World %d"):format(want)
	pcall(function() MundoR:FireServer("viajar", want) end)
	local t0 = os.clock()
	while alive() and os.clock() - t0 < 12 and num("Mundo", 1) ~= want do task.wait(0.25) end
	if num("Mundo", 1) ~= want then
		travelFail[want] = os.clock()
		st.act = ("ย้ายไป World %d ไม่ได้ (ลองใหม่ใน 5 นาที)"):format(want)
		return false
	end
	task.wait(2.5)   -- let the new world stream in
	return true
end
fn.targetWorld, fn.worldStep = targetWorld, worldStep

-- cash in at the pad of the furthest cleared stage (pads sit in the tunnel after each arena).
-- If a pad does not pay (touch missed), step on it again, then fall back to the pad before.
local function cashIn(cleared, first)
	local ok = num("LimpioHasta", 0)
	if ok < first then
		-- the server counted nothing this run: pads will not pay. Back to the lobby resets the run.
		st.act = "เซิร์ฟไม่นับรอบนี้ → กลับ lobby เริ่มใหม่"
		local sp = lobbySpawn(num("Mundo", 1))
		if sp and e.move ~= "walk" then
			pcall(function() plr:RequestStreamAroundAsync(sp.Position, 5) end)
			moveTo(sp.Position, 8, 60)
		else
			local _, hum = charParts()
			if hum then hum.Health = 0 end
		end
		task.wait(3)
		return
	end
	cleared = math.min(cleared, ok)
	st.cashing = true
	local found = false
	for s = cleared, first, -1 do
		if not alive() then break end
		local _, hb = winPad(s)
		if hb then
			found = true
			local w0 = num("Wins", 0)
			st.act = ("เหยียบแท่น Win ด่าน %d"):format(s)
			local pc = stagePieces()[s]
			if e.move == "walk" and pc and pc.salida then moveTo(Vector3.new(pc.salida.Position.X, 0, pc.salida.Position.Z), 4, 30) end
			for try = 1, 3 do
				if not charParts() then break end
				moveTo(hb.Position, 2, 20)
				local t0 = os.clock()
				while alive() and os.clock() - t0 < 6 and num("Wins", 0) <= w0 do task.wait(0.05) end
				if num("Wins", 0) > w0 then break end
				local _, _, hrp = charParts()
				if hrp and firetouchinterest then
					pcall(function() firetouchinterest(hrp, hb, 0); task.wait(0.1); firetouchinterest(hrp, hb, 1) end)
				end
				st.act = ("เหยียบแท่น Win ด่าน %d (ลองใหม่ %d)"):format(s, try)
			end
			local got = num("Wins", 0) - w0
			if got > 0 then
				st.runs += 1
				st.wins += got
				st.best = math.max(st.best, s)
				st.lastRun = ("%s · ถึงด่าน %d · +%s Win"):format(os.date("%H:%M"), s, short(got))
				-- the server sends us back to the lobby (Reinicio): go as soon as it has
				local tl = os.clock()
				while alive() and os.clock() - tl < 1.5 and plr:GetAttribute("EnLobby") ~= true do task.wait(0.03) end
				task.wait(0.2)
				st.cashing = false
				return
			end
		end
	end
	st.act = found and "แท่น Win ไม่จ่าย" or "ไม่เจอแท่น Win"
	st.cashing = false
end

local function winRun()
	local _, wd = worldInfo()
	local first = wd and wd.primero or 1
	local last = math.min(wd and wd.ultimo or first, dangerLimit() - 1)
	if last < first then last = first end   -- never sit idle: the first stage is always tried (retreat keeps it safe)
	local pieces = stagePieces()
	local cm = num("CarreraMax", 0)
	if cm >= first and num("LimpioHasta", 0) < cm then
		-- the screen says more stages are done than the server counted: give the re-send a moment,
		-- then cash what was counted (or restart from the lobby if nothing was)
		local tc = os.clock()
		while alive() and num("LimpioHasta", 0) < cm and os.clock() - tc < 3 do task.wait(0.2) end
		if num("LimpioHasta", 0) < cm then cashIn(cm, first) return end
	end
	local cleared = (cm >= first and cm <= (wd and wd.ultimo or cm)) and cm or first - 1
	local startAt = math.max(first, cleared + 1)
	if not (pieces[startAt] and pieces[startAt].arena) then
		-- far from the start (the game only streams nearby stages): head back to this world's spawn
		local spawn = lobbySpawn(num("Mundo", 1))
		if spawn then
			st.act = "ด่านแรกอยู่ไกลเกิน → กลับจุดเกิด"
			pcall(function() plr:RequestStreamAroundAsync(spawn.Position, 5) end)
			moveTo(spawn.Position, 6, 90)
			return
		end
		-- walking back would hit the closed stage gates: do what a player does, press Reset (respawn in the lobby)
		if e.move == "walk" then
			local _, hum = charParts()
			st.act = "ด่านแรกอยู่ไกลเกิน → รีเซ็ตตัวละครกลับ lobby"
			if hum then hum.Health = 0 end
			task.wait(6)
			return
		end
		-- tween / teleport pass the gates: go back to the lowest loaded stage, the earlier ones load as we go
		local low
		for k, v in pairs(pieces) do if k >= first and k < startAt and (v.puerta or v.arena) and (not low or k < low) then low = k end end
		if not low then st.act = "ไม่เจอด่านของโลกนี้"; return end
		local target = (pieces[low].puerta or pieces[low].arena).Position
		st.act = ("ด่านแรกอยู่ไกลเกิน → เดินย้อนไปด่าน %d"):format(low)
		moveTo(target - Vector3.new(6, 0, 0), 6, 60)
		return
	end
	-- the game ended the run under us (arena lost / sent back to the lobby).
	-- EnLobby stays true for a moment after a teleport into the arena: it only counts once the game
	-- has seen us inside (EnLobby false) during this stage, otherwise every fresh run looked "lost".
	local function lost(seenIn)
		if seenIn and plr:GetAttribute("EnLobby") == true then return true end
		return cleared >= first and num("LimpioHasta", 0) < cleared
	end
	for s = math.max(first, cleared + 1), last do
		if not (alive() and e.farm and e.mode == "win") or userBusy() then return end
		if menuOpen() then st.act = "เปิดเมนู Upgrades อยู่ → เก็บ Win แล้วพัก"; break end
		local pc = stagePieces()[s]
		if not (pc and pc.arena) then break end   -- not streamed in / end of the line
		if not charParts() then return end
		-- the pieces are thin walls along +X: the fighting floor is between the door and the blocker
		local box
		do
			local x1 = pc.puerta and pc.puerta.Position.X or pc.arena.Position.X - 35
			local x2 = pc.bloqueo and pc.bloqueo.Position.X or pc.arena.Position.X + 35
			local hz = (pc.bloqueo or pc.puerta or pc.arena).Size.Z / 2
			box = {minX = math.min(x1, x2), maxX = math.max(x1, x2), minZ = pc.arena.Position.Z - hz, maxZ = pc.arena.Position.Z + hz}
		end
		local function inBox(p, m)
			m = m or 0
			return p.X > box.minX - m and p.X < box.maxX + m and p.Z > box.minZ - m and p.Z < box.maxZ + m
		end
		st.inRun = true
		st.act = ("ด่าน %d: เดินเข้าอารีนา"):format(s)
		-- walk has to go through the door; tween / teleport go straight to the floor (landing anywhere on it counts)
		if e.move == "walk" and pc.puerta then moveTo(pc.puerta.Position, 4, 30) end
		if not moveTo(pc.arena.Position, 5, 30, e.move ~= "walk" and function(p) return inBox(p, -3) end or nil) then
			if not charParts() then st.deaths += 1; markDanger(s, "ตายระหว่างเดิน") end
			return
		end
		st.act = ("ด่าน %d: กำลังสู้"):format(s)
		st.arena = box
		st.fighting = true
		local t0, hurt, out0, paused = os.clock(), false, nil, false
		local lastHp, seenIn, minHp = nil, false, 1
		while alive() and num("CarreraMax", 0) < s and os.clock() - t0 < STAGE_LIMIT do
			local _, hum, hrp = charParts()
			if not hum then st.fighting = false; st.deaths += 1; markDanger(s, "ตาย"); return end
			if userBusy() then st.fighting = false; return end
			if plr:GetAttribute("EnLobby") ~= true then seenIn = true end
			minHp = math.min(minHp, hum.Health / math.max(hum.MaxHealth, 1))
			if lost(seenIn) then
				st.fighting = false
				-- only a run that ended while we were actually getting hurt says the stage is too strong;
				-- a reset at full HP (server reset, pad touch, lag) just starts a new run
				if minHp < 0.5 then
					st.deaths += 1
					markDanger(s, "แพ้ด่าน (เกมส่งกลับ lobby)")
					st.act = ("ด่าน %d: แพ้ด่าน → เริ่มรอบใหม่"):format(s)
				else
					st.resets = (st.resets or 0) + 1
					st.act = ("ด่าน %d: เกมรีเซ็ตรอบ (เลือดยังเต็ม) → เริ่มรอบใหม่"):format(s)
				end
				return
			end
			if menuOpen() then paused = true break end
			if lastHp and hum.Health < lastHp - 0.5 and os.clock() - t0 > 0.4 then st.hits += 1 end
			lastHp = hum.Health
			-- the arena heal lands a moment after stepping in: only read HP after that
			if os.clock() - t0 > 0.4 and hum.Health < hum.MaxHealth * (e.hpLeave or 0.7) then hurt = true break end
			-- flung out of the arena (dash / overwritten teleport) for a while: step back in
			local av = workspace:FindFirstChild("_AvisosMobs")
			if inBox(hrp.Position, 8) or (av and #av:GetChildren() > 0) then out0 = nil
			elseif not out0 then out0 = os.clock()
			elseif os.clock() - out0 > 1.5 then
				out0 = nil
				moveTo(pc.arena.Position, 5, 10, e.move ~= "walk" and function(p) return inBox(p, -3) end or nil)
			end
			task.wait(0.03)
		end
		st.fighting = false
		if paused then st.act = ("ด่าน %d: เปิดเมนู Upgrades → เก็บ Win แล้วพัก"):format(s) break end
		if hurt then
			st.retreats += 1
			markDanger(s, "เลือดต่ำกว่าที่ตั้ง")
			st.act = ("ด่าน %d: เลือดลด → ถอยไปเก็บ Win ด่าน %d"):format(s, s - 1)
			break
		end
		if num("CarreraMax", 0) < s then
			-- one slow stage can be a mob stuck in a wall: only remember it after it happens twice in a row
			slow.n = (slow.stage == s) and slow.n + 1 or 1
			slow.stage = s
			if slow.n >= 2 then markDanger(s, "ตีไม่ทัน 2 รอบติด") end
			st.act = ("ด่าน %d: ตีไม่ทัน %d วิ → เก็บ Win"):format(s, STAGE_LIMIT)
			break
		end
		if slow.stage == s then slow.stage, slow.n = nil, 0 end
		-- stay in the arena until the server has counted this stage (the client re-sends it every second)
		local tc = os.clock()
		while alive() and num("LimpioHasta", 0) < s and os.clock() - tc < 5 and charParts() do task.wait(0.03) end
		if num("LimpioHasta", 0) < s then
			st.act = ("ด่าน %d: เซิร์ฟไม่นับ → เก็บ Win ที่นับแล้ว"):format(s)
			break
		end
		cleared = s
		if s < last then
			local nxt = stagePieces()[s + 1]
			if not (nxt and nxt.arena) then break end
			if e.move == "walk" and pc.salida then moveTo(pc.salida.Position, 4, 30) end
		end
	end
	st.inRun = false
	if cleared < first or not charParts() then return end
	cashIn(cleared, first)
end
fn.winRun = winRun

-- ------------------------------------------------------------------ Auto buy Sword (dagger pads)
local function swordPad(i)
	local pads = workspace:FindFirstChild("PADS") and workspace.PADS:FindFirstChild("Pads")
	if not pads then return end
	for _, v in ipairs(pads:GetChildren()) do
		if v:GetAttribute("Index") == i then
			local led = v:FindFirstChild("Led")
			local pr = led and led:FindFirstChild("Equipar") and led.Equipar:FindFirstChild("Prompt")
			if led and pr then return led, pr end
		end
	end
end
local function pressPad(i)
	local led, pr = swordPad(i)
	if not led then return false end
	if not moveTo(led.Position, 5, 40) then return false end
	local had, pad0 = Armas and Armas.tiene(plr, i), num("ArmaPad", 1)
	local ok = pcall(fireproximityprompt, pr)
	-- done as soon as the dagger is owned and worn (max 1.2 s)
	local t0 = os.clock()
	while alive() and os.clock() - t0 < 1.2 do
		if num("ArmaPad", 1) == i or (num("ArmaPad", 1) ~= pad0) or (not had and Armas and Armas.tiene(plr, i)) then break end
		task.wait(0.05)
	end
	task.wait(0.1)
	return ok
end
-- returns true if it did something (bought or equipped)
local function swordStep()
	if not (e.buySword and Armas and fireproximityprompt) then return false end
	local nx = Armas.siguiente(plr)
	-- best owned dagger not equipped (e.g. bought by hand) -> equip it
	local owned = (nx or (Armas.N + 1)) - 1
	if owned > 1 and num("ArmaPad", 1) < owned and swordPad(owned) then
		st.act = ("ใส่ดาบ %d"):format(owned)
		pressPad(owned)
		return true
	end
	if not nx then return false end
	local price = Armas.precio(nx) or math.huge
	if num("Wins", 0) < price or not swordPad(nx) then return false end
	st.act = ("ซื้อดาบ %d (%s Win)"):format(nx, short(price))
	pressPad(nx)
	if Armas.tiene(plr, nx) then
		st.bought = ("%s · ดาบ %d (%s Win)"):format(os.date("%H:%M"), nx, short(price))
		if num("ArmaPad", 1) ~= nx then pressPad(nx) end
	end
	return true
end
fn.swordStep = swordStep

-- ------------------------------------------------------------------ loops
task.spawn(function()   -- rebirth
	local sentFor, sentAt = -1, 0
	while alive() do
		local ok, err = pcall(function()
			if not (e.rebirth and Rebirth) then return end
			local rb, lv = num("Rebirths", 0), num("Nivel", 0)
			if lv < meta() then return end
			if sentFor == rb and os.clock() - sentAt < 8 then return end
			sentFor, sentAt = rb, os.clock()
			Rebirth:FireServer()
			task.delay(4, function()
				if num("Rebirths", 0) > rb then
					st.rebirths += 1
					st.last = ("%s · Rebirth %d → %d"):format(os.date("%H:%M"), rb, num("Rebirths", 0))
				end
			end)
		end)
		if not ok then st.err = os.date("%H:%M ") .. tostring(err) end
		task.wait(0.5)
	end
end)

-- click: measured over 8 s (idle pay removed): 5/s +3.8T, 10/s +8.8T, 20/s +13.9T, every frame (~160/s) +14.5T.
-- One send per frame is the fastest a client can go; clickRate 0 = every frame.
task.spawn(function()
	while alive() do
		if e.click and Click and charParts() then pcall(function() Click:FireServer() end) end
		local rate = tonumber(e.clickRate) or 0
		if rate > 0 then task.wait(1 / rate) else RunService.Heartbeat:Wait() end
	end
end)

-- ------------------------------------------------------------------ Auto Skill + dodge (only while fighting an arena)
-- Special (key E, DanzaCliente.usarEspecial): needs an "Enemigo" within 20 studs, cooldown until attr
-- EspecialListoEn (os.clock based); while it plays the game sets Intocable = no mob can hit you.
-- Mob specials draw their warning (circle = Cylinder part, lane = box) in workspace._AvisosMobs first.
-- Measured: ~99% of the hits are plain melee, mob specials are rare, so dodging mostly saves the big ones.
local VIM = game:GetService("VirtualInputManager")
local function pressE()
	pcall(function()
		VIM:SendKeyEvent(true, Enum.KeyCode.E, false, game)
		task.wait(0.05)
		VIM:SendKeyEvent(false, Enum.KeyCode.E, false, game)
	end)
end
local function skillReady()
	return os.clock() >= (tonumber(plr:GetAttribute("EspecialListoEn")) or 0)
end
local function enemyNear(hrp, range)
	for _, m in ipairs(CS:GetTagged("Enemigo")) do
		local h = m:FindFirstChildOfClass("Humanoid")
		local r = m:FindFirstChild("HumanoidRootPart") or (m:IsA("Model") and m.PrimaryPart)
		if h and r and h.Health > 0 and (flat(r.Position) - flat(hrp.Position)).Magnitude <= range then return true end
	end
	return false
end
-- the big translucent part of each warning (the fill part is 0.3, the after-shock studs start at 0)
local function mainWarnings()
	local out, folder = {}, workspace:FindFirstChild("_AvisosMobs")
	if not folder then return out end
	for _, w in ipairs(folder:GetChildren()) do
		if w:IsA("BasePart") and math.abs(w.Transparency - 0.62) < 0.06 then out[#out + 1] = w end
	end
	return out
end
local function insideArena(p)
	local a = st.arena
	if not a then return true end
	return p.X > a.minX + 3 and p.X < a.maxX - 3 and p.Z > a.minZ + 3 and p.Z < a.maxZ - 3
end
-- is `pos` inside warning `w` (+margin)? -> a safe point outside it, preferring one inside the arena
local function threat(w, pos, margin)
	if w.Shape == Enum.PartType.Cylinder then
		local r = math.max(w.Size.Y, w.Size.Z) / 2
		local d = flat(pos) - flat(w.Position)
		if d.Magnitude >= r + margin then return nil end
		local base = d.Magnitude > 0.1 and d.Unit or Vector3.new(1, 0, 0)
		local c = Vector3.new(w.Position.X, pos.Y, w.Position.Z)
		local fallback
		for _, ang in ipairs({0, 45, -45, 90, -90, 135, -135, 180}) do
			local p = c + CFrame.Angles(0, math.rad(ang), 0):VectorToWorldSpace(base) * (r + 5)
			if insideArena(p) then return p end
			fallback = fallback or p
		end
		return fallback
	end
	local lp = w.CFrame:PointToObjectSpace(pos)
	if not (math.abs(lp.X) < w.Size.X / 2 + margin and math.abs(lp.Z) < w.Size.Z / 2 + margin) then return nil end
	local cands
	if w.Size.X <= w.Size.Z then   -- lane: leave across its short side
		local sgn = lp.X >= 0 and 1 or -1
		cands = {Vector3.new(sgn * (w.Size.X / 2 + 4), lp.Y, lp.Z), Vector3.new(-sgn * (w.Size.X / 2 + 4), lp.Y, lp.Z)}
	else
		local sgn = lp.Z >= 0 and 1 or -1
		cands = {Vector3.new(lp.X, lp.Y, sgn * (w.Size.Z / 2 + 4)), Vector3.new(lp.X, lp.Y, -sgn * (w.Size.Z / 2 + 4))}
	end
	local fallback
	for _, c in ipairs(cands) do
		local p = w.CFrame:PointToWorldSpace(c)
		p = Vector3.new(p.X, pos.Y, p.Z)
		if insideArena(p) then return p end
		fallback = fallback or p
	end
	return fallback
end
local function inWarning(hrp, margin)
	for _, w in ipairs(mainWarnings()) do
		local p = threat(w, hrp.Position, margin or 2)
		if p then return p, w end
	end
end
fn.inWarning = inWarning
-- count real specials: the game moves EspecialListoEn forward each time one finishes
plr:GetAttributeChangedSignal("EspecialListoEn"):Connect(function() if alive() and st.fighting then st.skills += 1 end end)
-- melee dodge: the game's mob AI (Arena.Cliente.IA, registry = upvalue of IA.cuantos) sets enCombo while a
-- mob winds up its combo; each swing only lands if we are within def.alcance + 1.5 of it at the impact frame
-- (and inside the arena zone). So: when a mob near us starts a combo, step out of its reach until it ends.
local mobReg
local function getMobReg()
	if mobReg then return mobReg end
	pcall(function()
		local IA = require(RS.Arena.Cliente.IA)
		local r = debug.getupvalue(IA.cuantos, 1)
		if type(r) == "table" then mobReg = r end
	end)
	return mobReg
end
local function mobKite(hrp, margin)
	local reg = getMobReg()
	if not reg then return nil end
	local pos = hrp.Position
	local mobs, threatened = {}, false
	for m in pairs(reg) do
		local r = type(m) == "table" and m.raiz
		if r and r.Parent and m.humanoid and m.humanoid.Health > 0 then
			local reach = ((type(m.def) == "table" and tonumber(m.def.alcance)) or 5) + 1.5
			mobs[#mobs + 1] = {p = r.Position, reach = reach, combo = m.enCombo == true}
			if m.enCombo and (flat(pos) - flat(r.Position)).Magnitude < reach + margin then threatened = true end
		end
	end
	if not threatened then return nil end
	-- 12 directions x 2 distances: keep the most room from swinging mobs (idle ones count less), stay on the floor
	local best, bestScore
	for i = 0, 11 do
		local dir = Vector3.new(math.cos(i * math.pi / 6), 0, math.sin(i * math.pi / 6))
		for _, dist in ipairs({10, 16}) do
			local p = pos + dir * dist
			local score = math.huge
			for _, m in ipairs(mobs) do
				local gap = (flat(p) - flat(m.p)).Magnitude - m.reach
				score = math.min(score, m.combo and gap or gap + 4)
			end
			if not insideArena(p) then score -= 6 end
			if not bestScore or score > bestScore then best, bestScore = p, score end
		end
	end
	return best
end
fn.mobKite = mobKite
local function stepTo(hum, hrp, p)
	if e.move == "walk" then hum:MoveTo(p) return end
	hrp.AssemblyLinearVelocity = Vector3.zero
	plr.Character:PivotTo(CFrame.new(p) * (hrp.CFrame - hrp.Position))
end
task.spawn(function()
	while alive() do
		pcall(function()
			if not (e.farm and e.mode == "win" and st.fighting) then return end
			local _, hum, hrp = charParts()
			if not hrp or userBusy() then return end
			local escape, w = nil, nil
			if e.dodge then escape, w = inWarning(hrp, 2) end
			if escape then
				st.dodges += 1
				-- walking is slow: also burn the special if it is up (it makes us untouchable)
				if e.skill and skillReady() and enemyNear(hrp, 20) and (e.move == "walk" or not insideArena(escape)) then pressE() end
				-- stay out until the warning is gone: the hit is decided the moment it disappears,
				-- and the game's auto combat keeps pulling us back toward the mob
				local t0 = os.clock()
				while alive() and w.Parent and st.fighting and os.clock() - t0 < 4 do
					local _, h2, r2 = charParts()
					if not r2 then break end
					local p = inWarning(r2, 2.5)
					if p then stepTo(h2, r2, p) end
					RunService.Heartbeat:Wait()
				end
				return
			end
			if e.kite and mobKite(hrp, 6) then
				st.kites += 1
				-- several mobs swinging at once: the special makes us untouchable, cheaper than running
				if e.skill and skillReady() and enemyNear(hrp, 20) then pressE() end
				local t0 = os.clock()
				while alive() and st.fighting and os.clock() - t0 < 2.5 do
					local _, h2, r2 = charParts()
					if not r2 then break end
					local p = mobKite(r2, 3)
					if not p then break end
					stepTo(h2, r2, p)
					RunService.Heartbeat:Wait()
				end
				return
			end
			if e.skill and skillReady() and enemyNear(hrp, 20) then pressE(); task.wait(0.3) end
		end)
		task.wait(0.03)
	end
end)

-- ------------------------------------------------------------------ Auto Open Egg + Auto Fuse
local EGG_PRICE = {   -- Wins per egg (HuevoGui.Logic); robux eggs are left out
	["normal egg"] = 25, ["shock egg"] = 2500, ["dune egg"] = 500000, ["tomb egg"] = 15000000,
	["bamboo egg"] = 400000000, ["oni egg"] = 5000000000, ["grave egg"] = 100000000000, ["crypt egg"] = 2000000000000,
	["snow egg"] = 10000000000000, ["glacier egg"] = 200000000000000, ["beach egg"] = 900000000000000,
	["reef egg"] = 1.8e16, ["ash egg"] = 8.1e16, ["magma egg"] = 1.62e18, ["cloud egg"] = 7.3e18,
	["storm egg"] = 1.46e20, ["harbor egg"] = 6.6e20, ["cannon egg"] = 1.32e22,
}
local function eggWorld(n) return Huevos and Huevos.MUNDO and Huevos.MUNDO[n] or 1 end
local function eggTickets(n) return Huevos and Huevos.TICKETS and Huevos.TICKETS[n] end
local function eggName(n) local v = n; if Huevos and Huevos.visible then pcall(function() v = Huevos.visible(n) end) end return v end
local function eggList()
	local t = {}
	for _, n in ipairs(Huevos and Huevos.HUEVOS or {}) do
		if not (Huevos.ROBUX and Huevos.ROBUX[n]) and (EGG_PRICE[n] or eggTickets(n)) then t[#t + 1] = n end
	end
	return t
end
local function pickEgg()
	if e.egg ~= "best" then return e.egg end
	local maxW, best = num("MundoMax", 1), nil
	for _, n in ipairs(eggList()) do
		if EGG_PRICE[n] and eggWorld(n) <= maxW and (not best or EGG_PRICE[n] > EGG_PRICE[best]) then best = n end
	end
	return best
end
local function nextSwordPrice()
	if not (e.buySword and e.eggKeepSword and Armas) then return 0 end
	local p = 0
	pcall(function() local nx = Armas.siguiente(plr); if nx then p = Armas.precio(nx) or 0 end end)
	return p
end
local function petLabel(x)
	if type(x) == "table" then return tostring(x.m or x.pet or x.nombre or x.model or "?") end
	return tostring(x)
end

local fuseSkip, fuseNext = {}, 0
local function fuseStep()
	if not (e.fuseAuto and FuseR and PetsPropios and PetData) then return false end
	local okR, raw = pcall(PetsPropios.leer, plr)
	if not okR or type(raw) ~= "string" then return false end
	local okD, list = pcall(function() return HS:JSONDecode(raw) end)
	if not okD or type(list) ~= "table" then return false end
	local equipped = {}
	pcall(function()
		for _, x in ipairs(HS:JSONDecode(plr:GetAttribute("EquippedPetsJSON") or "[]")) do
			local k = tostring(x.m) .. "|" .. tostring(PetData.nivel(x.s))
			equipped[k] = (equipped[k] or 0) + 1
		end
	end)
	local groups = {}
	for _, v in ipairs(list) do
		if type(v) == "table" and v.m and PetData.fusionable(v.m) then
			local lv = PetData.nivel(v.s)
			if PetData.FUSION[lv] then
				local k = v.m .. "|" .. lv
				groups[k] = groups[k] or {m = v.m, lv = lv, n = 0}
				groups[k].n += 1
			end
		end
	end
	for k, g in pairs(groups) do
		local needN = PetData.FUSION[g.lv]
		if g.n - (equipped[k] or 0) >= needN and os.clock() - (fuseSkip[k] or -1e9) > 60 and os.clock() >= fuseNext then
			local ok, res, extra = pcall(function() return FuseR:InvokeServer(g.m, g.lv) end)
			if ok and res == true then
				st.fused += 1
				local tier = PetData.NIVELES and PetData.NIVELES[g.lv + 1] and PetData.NIVELES[g.lv + 1].nombre or ("ขั้น " .. (g.lv + 1))
				st.lastFuse = ("%s · %s x%d → %s"):format(os.date("%H:%M"), g.m, needN, tier)
				st.fuse = "รวมร่างแล้ว"
				st.equipDirty = true
				return true
			end
			local why = tostring(ok and (extra or res) or res)
			if why == "rapido" or (ok and res == nil) then
				fuseNext = os.clock() + 0.35   -- server says too fast: try again in a moment
				st.fuse = "รอคูลดาวน์เซิร์ฟ"
				return false
			end
			fuseSkip[k] = os.clock()
			st.fuse = ("รวม %s ไม่ได้: %s"):format(g.m, why)
		end
	end
	if st.fuse == "-" or st.fuse == "รวมร่างแล้ว" then st.fuse = "ไม่มีชุดที่ครบ 4 ตัว" end
	return false
end
fn.fuseStep = fuseStep

local eggPause, eggOne = 0, false
local function eggStep()
	if not (e.eggAuto and EggR) or os.clock() < eggPause then return false end
	local egg = pickEgg()
	if not egg then st.egg = "ไม่มีไข่ที่เปิดได้"; return false end
	local price = EGG_PRICE[egg]
	local n = eggOne and 1 or ((tonumber(e.eggAmount) or 1) >= 3 and 3 or 1)
	if price then
		local can = num("Wins", 0) - nextSwordPrice()
		if can < price * n then n = 1 end
		if can < price then
			st.egg = ("รอ Win: %s ใบละ %s%s"):format(eggName(egg), short(price), nextSwordPrice() > 0 and " (เก็บไว้ซื้อดาบก่อน)" or "")
			return false
		end
	end
	local ok, r = pcall(function() return EggR:InvokeServer(egg, n) end)
	if ok and r == nil then eggPause = os.clock() + 0.25; return false end   -- server cooldown: answers nothing
	if not ok or type(r) ~= "table" then st.egg = "เปิดไม่ได้: " .. tostring(r); eggPause = os.clock() + 2; return false end
	if r.error then
		local er = tostring(r.error)
		if er == "lleno" then
			st.egg = "ช่องสัตว์เต็ม" .. (e.fuseAuto and " → รวมร่างก่อน" or " (เปิด Auto Fuse หรือลบสัตว์เอง)")
			if not (e.fuseAuto and fuseStep()) then eggPause = os.clock() + 30 end
		elseif er == "wins" then st.egg = ("Win ไม่พอ (ขาด %s)"):format(short(r.falta)); eggPause = os.clock() + 3
		elseif er == "tickets" then st.egg = ("ตั๋วไม่พอ (ขาด %s)"):format(tostring(r.falta)); eggPause = os.clock() + 60
		elseif er == "mundo" then st.egg = "ยังไม่ปลด World ของไข่นี้"; eggPause = os.clock() + 60
		elseif n > 1 then eggOne = true; st.egg = "เปิด x3 ไม่ได้ → เปิดทีละใบ"
		else st.egg = "เปิดไม่ได้: " .. er; eggPause = os.clock() + 5 end
		return false
	end
	local got = {}
	if type(r.varios) == "table" then for _, x in ipairs(r.varios) do got[#got + 1] = petLabel(x) end
	elseif r.pet then got[1] = petLabel(r.pet) end
	st.eggs += math.max(#got, 1)
	st.lastEgg = ("%s · %s x%d → %s"):format(os.date("%H:%M"), eggName(egg), n, table.concat(got, ", "))
	st.egg = "กำลังเปิด " .. eggName(egg)
	st.equipDirty = true
	return true
end
fn.eggStep, fn.pickEgg = eggStep, pickEgg

-- Auto Equip Best: the same pick as the inventory's EQUIP BEST button (highest PetData.stats().potencia,
-- up to Pases.equipMax), sent through Pets_SetEquipped only when it is stronger than what is worn now
local equipNext = 0
local function petPower(m, lv)
	local ok, r = pcall(PetData.stats, m, lv)
	return ok and type(r) == "table" and tonumber(r.potencia) or 0
end
local function equipBestStep()
	if not (e.petEquip and EquipR and PetsPropios and PetData and Pases) or os.clock() < equipNext then return false end
	local okR, raw = pcall(PetsPropios.leer, plr)
	if not okR or type(raw) ~= "string" or raw == "" then return false end
	local okD, list = pcall(function() return HS:JSONDecode(raw) end)
	if not okD or type(list) ~= "table" then return false end
	local okM, maxN = pcall(Pases.equipMax, plr)
	maxN = okM and tonumber(maxN) or 0
	if maxN <= 0 then return false end
	local all = {}
	for _, v in ipairs(list) do
		if type(v) == "table" and type(v.m) == "string" then
			local lv = PetData.nivel(v.s)
			all[#all + 1] = {model = v.m, shiny = lv, p = petPower(v.m, lv)}
		end
	end
	table.sort(all, function(a, b) return a.p > b.p end)
	local want, wantP = {}, 0
	for i = 1, math.min(maxN, #all) do
		want[i] = {model = all[i].model, shiny = all[i].shiny}
		wantP += all[i].p
	end
	local curP, curN = 0, 0
	pcall(function()
		for _, x in ipairs(HS:JSONDecode(plr:GetAttribute("EquippedPetsJSON") or "[]")) do
			curP += petPower(x.m, PetData.nivel(x.s))
			curN += 1
		end
	end)
	if #want == 0 or (wantP <= curP * 1.0001 and curN >= #want) then
		st.equip = ("ใส่ตัวแรงสุดอยู่แล้ว (%d/%d · x%s)"):format(curN, maxN, short(curP))
		return false
	end
	equipNext = os.clock() + 1
	local ok = pcall(function() EquipR:FireServer(want) end)
	if ok then
		st.equipped += 1
		st.lastEquip = ("%s · x%s → x%s"):format(os.date("%H:%M"), short(curP), short(wantP))
	end
	return ok
end
fn.equipBestStep = equipBestStep

-- hide the hatch scene: switch off the game's own Huevo_Revelar listeners while Auto Open Egg runs
local muted = {}
local function muteHatch(on)
	if not (RevealR and getconnections) then return end
	if on then
		for _, c in ipairs(getconnections(RevealR.OnClientEvent)) do
			if not muted[c] then pcall(function() c:Disable() end); muted[c] = true end
		end
	else
		for c in pairs(muted) do pcall(function() c:Enable() end) end
		table.clear(muted)
	end
end
task.spawn(function()
	while alive() do
		local ok, err = pcall(function()
			muteHatch(e.eggAuto and e.hideHatch)
			if st.cashing then return end   -- the pad payout is read from Wins, don't spend under it
			eggStep()
			if e.fuseAuto then fuseStep() end
			equipBestStep()
		end)
		if not ok then st.err = os.date("%H:%M ") .. tostring(err) end
		task.wait(0.05)
	end
	muteHatch(false)
end)

task.spawn(function()   -- farm
	while alive() do
		local ok, err = pcall(function()
			if not e.farm then st.act = "ปิด Auto Farm อยู่"; return end
			if userBusy() then st.act = "พักให้: คุณกำลังเดินเอง"; return end
			if not charParts() then st.act = "รอเกิดใหม่"; return end
			if menuOpen() then st.act = "พักให้: เปิดเมนู Upgrades อยู่ (เกมปิดเมนูเองทุกครั้งที่โดนตี)"; return end
			if swordStep() then return end
			if e.mode == "win" then
				if worldStep() then return end
				winRun()
			else
				strengthStep()
			end
		end)
		st.inRun = false
		if not ok then st.err = os.date("%H:%M ") .. tostring(err) end
		task.wait(0.1)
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
	for _, c in ipairs({idleConn, errConn, inputConn}) do if c then pcall(function() c:Disconnect() end) end end
end)

-- ------------------------------------------------------------------ UI
restoreCaps()
local okL, Lib = pcall(function()
	local src = getgenv().__TS_MACLIB or game:HttpGet("https://github.com/biggaboy212/Maclib/releases/latest/download/maclib.txt")
	return loadstring(src)()
end)
if not okL or not Lib then warn("[AssassinLeveling] MacLib failed: " .. tostring(Lib)) return end
if not alive() then return end
restoreCaps()
local Win = Lib:Window({Title = "+1 Assassin Leveling", Subtitle = "Auto Farm + Rebirth", DragStyle = 1, ShowUserInfo = true, AcrylicBlur = false})
getgenv().__PLA1W = Win
local TG = Win:TabGroup()
local Main = TG:Tab({Name = "Main", Image = "rbxassetid://10723346959"})
local EggTab = TG:Tab({Name = "Egg", Image = "rbxassetid://10723346959"})
local Settings = TG:Tab({Name = "Settings", Image = "rbxassetid://10734950309"})
local function toggle(sec, name, key, flag)
	sec:Toggle({Name = name, Default = e[key], Callback = function(v) e[key] = v; sv() end}, flag)
end
local function dropdown(sec, name, key, flag, opts)   -- opts = {{label, value}, ...}
	local labels, byLabel, def = {}, {}, 1
	for i, o in ipairs(opts) do labels[i] = o[1]; byLabel[o[1]] = o[2]; if o[2] == e[key] then def = i end end
	restoreCaps()
	sec:Dropdown({Name = name, Multi = false, Required = true, Options = labels, Default = def, Callback = function(v)
		if type(v) == "table" then v = v[1] or next(v) end
		if byLabel[v] ~= nil then e[key] = byLabel[v]; sv() end
	end}, flag)
end

local ML = Main:Section({Side = "Left"})
ML:Header({Text = "Farm"})
toggle(ML, "Auto Farm", "farm", "PLA1Farm")
dropdown(ML, "ฟาร์มแบบ", "mode", "PLA1Mode", {{"Win (วิ่งด่าน)", "win"}, {"Strength (ยืนโซนเทรน)", "strength"}})
do
	local opts = {{"Auto (World สูงสุดที่ผ่านด่านแรกได้)", 0}}
	local n = Mundos and Mundos.LISTA and #Mundos.LISTA or 9
	for w = 1, n do
		local d = worldDef(w)
		opts[#opts + 1] = {("World %d%s"):format(w, d and d.nombre and d.nombre ~= ("WORLD " .. w) and (" " .. d.nombre) or ""), w}
	end
	dropdown(ML, "Win: World", "world", "PLA1World", opts)
end
dropdown(ML, "วิธีเดิน", "move", "PLA1Move", {{"Walk", "walk"}, {"Tween", "tween"}, {"Teleport", "teleport"}})
dropdown(ML, "Win: ถอยเมื่อเลือดต่ำกว่า", "hpLeave", "PLA1Hp", {{"90% (แทบไม่โดนเลย)", 0.9}, {"70%", 0.7}, {"50%", 0.5}, {"30%", 0.3}, {"20% (เสี่ยงตาย)", 0.2}, {"10% (ตายบ่อย มอนตีแรงกว่า 10%)", 0.1}})
toggle(ML, "Auto Skill (ปุ่ม E ระหว่างสู้)", "skill", "PLA1Skill")
toggle(ML, "หลบสกิลมอน (วงเตือนใต้ตัว)", "dodge", "PLA1Dodge")
toggle(ML, "ถอยหลบตอนมอนง้างตี (โดนน้อยลง ตีช้าลงนิด)", "kite", "PLA1Kite")
toggle(ML, "Auto Click", "click", "PLA1Click")
dropdown(ML, "ความเร็วคลิก", "clickRate", "PLA1ClickRate", {{"เร็วสุด (ทุกเฟรม)", 0}, {"40 ครั้ง/วิ", 40}, {"20 ครั้ง/วิ", 20}})
toggle(ML, "Auto buy Sword (ใช้ Win)", "buySword", "PLA1Sword")
ML:Label({Text = "Win: วิ่งไกลสุดที่ตีไหว แล้วเหยียบแท่น Win ของด่านไกลสุด\nWorld Auto: ไป World สูงสุดที่ปลดแล้ว ถ้าด่านแรกตีไม่ไหวจะถอยกลับ World ก่อนหน้า\nเลือดต่ำกว่าที่ตั้ง → ถอยไปเก็บ Win ด่านก่อน แล้วจำด่านนั้นไว้ไม่เข้าอีก\n(ลองใหม่หลัง Rebirth / ดาบใหม่ / 20 นาที)\nStrength: ยืนโซนเทรนที่คูณสูงสุดที่เปิดแล้ว\nAuto buy Sword: Win พอ → ไปซื้อดาบถัดไป ใส่ แล้วฟาร์มต่อ\nคุณกด WASD = บอทหยุดให้ 3 วินาที"})
ML:Header({Text = "Rebirth"})
toggle(ML, "Auto Rebirth", "rebirth", "PLA1Rebirth")
local MR = Main:Section({Side = "Right"})
MR:Header({Text = "สถานะ"})
local stLbl = MR:Label({Text = "-"})

local EL = EggTab:Section({Side = "Left"})
EL:Header({Text = "Auto Open Egg"})
toggle(EL, "Auto Open Egg (ใช้ Win)", "eggAuto", "PLA1Egg")
do
	local opts = {{"Auto: ไข่แพงสุดของ World ที่ปลดแล้ว", "best"}}
	for _, n in ipairs(eggList()) do
		local t = eggTickets(n)
		local cost = EGG_PRICE[n] and (short(EGG_PRICE[n]) .. " Win") or (t and (tostring(t.tickets) .. " ตั๋ว") or "?")
		local w = eggWorld(n)
		opts[#opts + 1] = {("%s · %s · %s"):format(eggName(n), w > 0 and ("W" .. w) or "อีเวนต์", cost), n}
	end
	dropdown(EL, "ไข่", "egg", "PLA1EggPick", opts)
end
dropdown(EL, "เปิดครั้งละ", "eggAmount", "PLA1EggN", {{"x3", 3}, {"x1", 1}})
toggle(EL, "ไม่ต้องโชว์ฉากเปิดไข่", "hideHatch", "PLA1Hatch")
toggle(EL, "เก็บ Win ไว้ซื้อดาบก่อน (ตอนเปิด Auto buy Sword)", "eggKeepSword", "PLA1EggSword")
EL:Header({Text = "Auto Fuse"})
toggle(EL, "Auto Fuse (4 ตัวเหมือนกัน → ขั้นถัดไป)", "fuseAuto", "PLA1Fuse")
EL:Header({Text = "Auto Equip Best Pet"})
toggle(EL, "Auto Equip Best Pet (ใส่ตัวแรงสุดเอง)", "petEquip", "PLA1PetEquip")
EL:Label({Text = "เปิดไข่จากตรงไหนก็ได้ ไม่ต้องเดินไปที่ไข่\nช่องสัตว์เต็ม + เปิด Auto Fuse → รวมร่างก่อนแล้วเปิดต่อ\nFuse: ปกติ → VOID → RAINBOW, ไม่นับตัวที่ใส่อยู่\nเปิดไข่ / Fuse ใช้ของ เลยปิดไว้เป็นค่าเริ่มต้น\nEquip Best: เลือกแบบเดียวกับปุ่ม EQUIP BEST ของเกม เปลี่ยนเฉพาะตอนมีตัวที่แรงกว่า"})
local ER = EggTab:Section({Side = "Right"})
ER:Header({Text = "สถานะ"})
local eggLbl = ER:Label({Text = "-"})

local S = Settings:Section({Side = "Left"})
S:Header({Text = "ทั่วไป"})
pcall(function() S:Keybind({Name = "ซ่อน / โชว์หน้าต่าง", Default = Enum.KeyCode.RightShift, onBinded = function(k) pcall(function() Win:SetKeybind(k) end) end}, "PLA1Key") end)
toggle(S, "Anti-AFK (กันเตะ 20 นาที)", "antiAfk", "PLA1Afk")
toggle(S, "Auto Reconnect", "reconnect", "PLA1Reconnect")
S:Label({Text = "ตั้งค่าเซฟที่: " .. SF})
pcall(function() Win:SetKeybind(Enum.KeyCode.RightShift) end)
pcall(function() Main:Select() end)

task.spawn(function()
	while alive() do
		pcall(function()
			local nx = Armas and Armas.siguiente(plr)
			local sword = nx and ("ดาบที่ใส่ %d · ถัดไป %d ราคา %s Win"):format(num("ArmaPad", 1), nx, short(Armas.precio(nx)))
				or ("ดาบที่ใส่ %d · ซื้อครบแล้ว"):format(num("ArmaPad", 1))
			restoreCaps()
			stLbl:UpdateName(("กำลังทำ: %s\nWorld %d (เป้าหมาย %d)\n\nLevel %d / %d · Rebirth %d\nWin %s · Strength %s\n%s\n\nวิ่งไปแล้ว %d รอบ · ได้ %s Win · ไกลสุดด่าน %d\nถอยเพราะเลือดลด %d · ตาย %d · ด่านอันตราย %s%s\nใช้สกิล %d · หลบสกิล %d · ถอยหลบมอน %d · โดนตี %d\nรอบล่าสุด: %s\nRebirth ล่าสุด: %s\nซื้อดาบล่าสุด: %s\nเชื่อมต่อ: %s%s"):format(
				st.act, num("Mundo", 1), targetWorld(), num("Nivel", 0), meta(), num("Rebirths", 0), short(num("Wins", 0)), short(num("Fuerza", 0)), sword,
				st.runs, short(st.wins), st.best, st.retreats, st.deaths, danger.stage == math.huge and "-" or tostring(danger.stage), (danger.stage ~= math.huge and st.dangerWhy) and (" (" .. st.dangerWhy .. ")") or "", st.skills, st.dodges, st.kites, st.hits, st.lastRun, st.last, st.bought, st.wd,
				st.err ~= "-" and ("\nผิดพลาด: " .. st.err) or ""))
			local pk = pickEgg()
			eggLbl:UpdateName(("ไข่: %s\nไข่ที่เลือก: %s\nเปิดไปแล้ว %d ตัว\nล่าสุด: %s\n\nFuse: %s\nรวมร่างไปแล้ว %d ครั้ง\nล่าสุด: %s\n\nEquip Best: %s\nเปลี่ยนชุดไปแล้ว %d ครั้ง\nล่าสุด: %s\n\nWorld ตอนนี้ %d · ปลดถึง %d"):format(
				e.eggAuto and st.egg or "ปิดอยู่", pk and eggName(pk) or "-", st.eggs, st.lastEgg,
				e.fuseAuto and st.fuse or "ปิดอยู่", st.fused, st.lastFuse,
				e.petEquip and st.equip or "ปิดอยู่", st.equipped, st.lastEquip, num("Mundo", 1), num("MundoMax", 1)))
		end)
		task.wait(1)
	end
end)
