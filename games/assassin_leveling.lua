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

-- ------------------------------------------------------------------ settings
local SF = ("AssassinLeveling/state_%d.json"):format(plr.UserId)
local DEFAULTS = {rebirth = true, click = true, farm = false, mode = "win", move = "walk", buySword = false, hpLeave = 0.7, clickRate = 0, skill = true, dodge = true,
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
	deaths = 0, retreats = 0, skills = 0, dodges = 0, fighting = false}
local fn = {}
getgenv().__PLA1DBG = {e = e, st = st, fn = fn}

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
local function moveTo(pos, radius, timeout)
	radius = radius or 4
	local _, hum, hrp = charParts()
	if not hum then return false end
	local mode = e.move
	if mode == "teleport" then
		plr.Character:PivotTo(CFrame.new(pos.X, pos.Y + 3, pos.Z) * (hrp.CFrame - hrp.Position))
		hrp.AssemblyLinearVelocity = Vector3.zero
		task.wait(0.15)
		return true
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
local function markDanger(s)
	if s < danger.stage or dangerLimit() == math.huge then danger.stage = s end
	danger.at, danger.rb, danger.arma = os.clock(), num("Rebirths", 0), num("ArmaPad", 1)
end
fn.danger = danger

-- cash in at the pad of the furthest cleared stage (pads sit in the tunnel after each arena)
local function cashIn(cleared, first)
	local pad, hb
	for s = cleared, first, -1 do
		pad, hb = winPad(s)
		if hb then cleared = s break end
	end
	if not hb then st.act = "ไม่เจอแท่น Win"; return end
	local w0 = num("Wins", 0)
	st.act = ("เหยียบแท่น Win ด่าน %d"):format(cleared)
	local pc = stagePieces()[cleared]
	if e.move == "walk" and pc and pc.salida then moveTo(Vector3.new(pc.salida.Position.X, 0, pc.salida.Position.Z), 4, 30) end
	moveTo(hb.Position, 2, 20)
	local t0 = os.clock()
	while alive() and os.clock() - t0 < 6 and num("Wins", 0) == w0 do task.wait(0.2) end
	local got = num("Wins", 0) - w0
	if got > 0 then
		st.runs += 1
		st.wins += got
		st.best = math.max(st.best, cleared)
		st.lastRun = ("%s · ถึงด่าน %d · +%s Win"):format(os.date("%H:%M"), cleared, short(got))
	end
	task.wait(1.5)   -- the server moves us back to the lobby
end

local function winRun()
	local _, wd = worldInfo()
	local first = wd and wd.primero or 1
	local last = math.min(wd and wd.ultimo or first, dangerLimit() - 1)
	local pieces = stagePieces()
	local cleared = (num("CarreraMax", 0) >= first) and num("CarreraMax", 0) or first - 1
	local startAt = math.max(first, cleared + 1)
	if not (pieces[startAt] and pieces[startAt].arena) then
		-- far from the start (the game only streams nearby stages): head back to this world's spawn
		local w = num("Mundo", 1)
		local spawn = workspace:FindFirstChild("_SpawnMundo" .. w)
		if spawn and spawn:IsA("BasePart") then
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
	for s = math.max(first, cleared + 1), last do
		if not (alive() and e.farm and e.mode == "win") or userBusy() then return end
		local pc = stagePieces()[s]
		if not (pc and pc.arena) then break end   -- not streamed in / end of the line
		if not charParts() then return end
		st.act = ("ด่าน %d: เดินเข้าอารีนา"):format(s)
		if pc.puerta then moveTo(pc.puerta.Position, 4, 30) end
		if not moveTo(pc.arena.Position, 5, 30) then
			if not charParts() then st.deaths += 1; markDanger(s) end
			return
		end
		st.act = ("ด่าน %d: กำลังสู้"):format(s)
		st.fighting = true
		local t0, hurt = os.clock(), false
		task.wait(0.4)   -- let the arena heal land before reading HP
		while alive() and num("CarreraMax", 0) < s and os.clock() - t0 < STAGE_LIMIT do
			local _, hum = charParts()
			if not hum then st.fighting = false; st.deaths += 1; markDanger(s); return end
			if userBusy() then st.fighting = false; return end
			if hum.Health < hum.MaxHealth * (e.hpLeave or 0.7) then hurt = true break end
			task.wait(0.1)
		end
		st.fighting = false
		if hurt then
			st.retreats += 1
			markDanger(s)
			st.act = ("ด่าน %d: เลือดลด → ถอยไปเก็บ Win ด่าน %d"):format(s, s - 1)
			break
		end
		if num("CarreraMax", 0) < s then st.act = ("ด่าน %d: ตีไม่ทัน %d วิ → เก็บ Win"):format(s, STAGE_LIMIT); markDanger(s); break end
		cleared = s
		local _, hum = charParts()
		if hum and hum.Health < hum.MaxHealth * (e.hpLeave or 0.7) then markDanger(s + 1) break end
		if s < last then
			local nxt = stagePieces()[s + 1]
			if not (nxt and nxt.arena) then break end
			if pc.salida then moveTo(pc.salida.Position, 4, 30) end
		end
	end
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
	local ok = pcall(fireproximityprompt, pr)
	task.wait(1.2)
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
		task.wait(1)
	end
end)

-- click: measured over 8 s (idle pay removed): 5/s +3.8T, 10/s +8.8T, 20/s +13.9T, every frame (~160/s) +14.5T.
-- One send per frame is the fastest a client can go; clickRate 0 = every frame.
local RunService = game:GetService("RunService")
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
-- warning part under us? returns a point just outside it
local function inWarning(hrp)
	local folder = workspace:FindFirstChild("_AvisosMobs")
	if not folder then return nil end
	local pos = hrp.Position
	for _, w in ipairs(folder:GetChildren()) do
		if w:IsA("BasePart") and w.Transparency < 0.95 then
			if w.Shape == Enum.PartType.Cylinder then
				local radius = math.max(w.Size.Y, w.Size.Z) / 2
				local d = flat(pos) - flat(w.Position)
				if radius > 1.5 and d.Magnitude < radius + 1.5 then
					local dir = d.Magnitude > 0.1 and d.Unit or Vector3.new(1, 0, 0)
					return Vector3.new(w.Position.X, pos.Y, w.Position.Z) + dir * (radius + 5)
				end
			else
				local lp = w.CFrame:PointToObjectSpace(pos)
				local hx, hz = w.Size.X / 2 + 1.5, w.Size.Z / 2 + 1.5
				if math.abs(lp.X) < hx and math.abs(lp.Z) < hz and (w.Size.X > 2 or w.Size.Z > 2) then
					-- step out across the short side of the lane
					local outLocal
					if w.Size.X < w.Size.Z then
						outLocal = Vector3.new((lp.X >= 0 and 1 or -1) * (hx + 4), lp.Y, lp.Z)
					else
						outLocal = Vector3.new(lp.X, lp.Y, (lp.Z >= 0 and 1 or -1) * (hz + 4))
					end
					local out = w.CFrame:PointToWorldSpace(outLocal)
					return Vector3.new(out.X, pos.Y, out.Z)
				end
			end
		end
	end
	return nil
end
fn.inWarning = inWarning
-- count real specials: the game moves EspecialListoEn forward each time one finishes
plr:GetAttributeChangedSignal("EspecialListoEn"):Connect(function() if alive() and st.fighting then st.skills += 1 end end)
task.spawn(function()
	while alive() do
		pcall(function()
			if not (e.farm and e.mode == "win" and st.fighting) then return end
			local _, hum, hrp = charParts()
			if not hrp or userBusy() then return end
			local escape = e.dodge and inWarning(hrp)
			if escape then
				if e.skill and skillReady() and enemyNear(hrp, 20) then
					pressE(); st.dodges += 1
				else
					st.dodges += 1
					if e.move == "walk" then hum:MoveTo(escape) else plr.Character:PivotTo(CFrame.new(escape) * (hrp.CFrame - hrp.Position)) end
					task.wait(0.35)
				end
				return
			end
			if e.skill and skillReady() and enemyNear(hrp, 20) then pressE(); task.wait(0.3) end
		end)
		task.wait(0.05)
	end
end)

task.spawn(function()   -- farm
	while alive() do
		local ok, err = pcall(function()
			if not e.farm then st.act = "ปิด Auto Farm อยู่"; return end
			if userBusy() then st.act = "พักให้: คุณกำลังเดินเอง"; return end
			if not charParts() then st.act = "รอเกิดใหม่"; return end
			if swordStep() then return end
			if e.mode == "win" then winRun() else strengthStep() end
		end)
		if not ok then st.err = os.date("%H:%M ") .. tostring(err) end
		task.wait(0.5)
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
dropdown(ML, "วิธีเดิน", "move", "PLA1Move", {{"Walk", "walk"}, {"Tween", "tween"}, {"Teleport", "teleport"}})
dropdown(ML, "Win: ถอยเมื่อเลือดต่ำกว่า", "hpLeave", "PLA1Hp", {{"90% (แทบไม่โดนเลย)", 0.9}, {"70%", 0.7}, {"50%", 0.5}, {"30%", 0.3}, {"20% (เสี่ยงตาย)", 0.2}, {"10% (ตายบ่อย มอนตีแรงกว่า 10%)", 0.1}})
toggle(ML, "Auto Skill (ปุ่ม E ระหว่างสู้)", "skill", "PLA1Skill")
toggle(ML, "หลบสกิลมอน (วงเตือนใต้ตัว)", "dodge", "PLA1Dodge")
toggle(ML, "Auto Click", "click", "PLA1Click")
dropdown(ML, "ความเร็วคลิก", "clickRate", "PLA1ClickRate", {{"เร็วสุด (ทุกเฟรม)", 0}, {"40 ครั้ง/วิ", 40}, {"20 ครั้ง/วิ", 20}})
toggle(ML, "Auto buy Sword (ใช้ Win)", "buySword", "PLA1Sword")
ML:Label({Text = "Win: วิ่งไกลสุดที่ตีไหว แล้วเหยียบแท่น Win ของด่านไกลสุด\nเลือดต่ำกว่าที่ตั้ง → ถอยไปเก็บ Win ด่านก่อน แล้วจำด่านนั้นไว้ไม่เข้าอีก\n(ลองใหม่หลัง Rebirth / ดาบใหม่ / 20 นาที)\nStrength: ยืนโซนเทรนที่คูณสูงสุดที่เปิดแล้ว\nAuto buy Sword: Win พอ → ไปซื้อดาบถัดไป ใส่ แล้วฟาร์มต่อ\nคุณกด WASD = บอทหยุดให้ 3 วินาที"})
ML:Header({Text = "Rebirth"})
toggle(ML, "Auto Rebirth", "rebirth", "PLA1Rebirth")
local MR = Main:Section({Side = "Right"})
MR:Header({Text = "สถานะ"})
local stLbl = MR:Label({Text = "-"})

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
			stLbl:UpdateName(("กำลังทำ: %s\n\nLevel %d / %d · Rebirth %d\nWin %s · Strength %s\n%s\n\nวิ่งไปแล้ว %d รอบ · ได้ %s Win · ไกลสุดด่าน %d\nถอยเพราะเลือดลด %d · ตาย %d · ด่านอันตราย %s\nใช้สกิล %d · หลบ %d\nรอบล่าสุด: %s\nRebirth ล่าสุด: %s\nซื้อดาบล่าสุด: %s\nเชื่อมต่อ: %s%s"):format(
				st.act, num("Nivel", 0), meta(), num("Rebirths", 0), short(num("Wins", 0)), short(num("Fuerza", 0)), sword,
				st.runs, short(st.wins), st.best, st.retreats, st.deaths, danger.stage == math.huge and "-" or tostring(danger.stage), st.skills, st.dodges, st.lastRun, st.last, st.bought, st.wd,
				st.err ~= "-" and ("\nผิดพลาด: " .. st.err) or ""))
		end)
		task.wait(1)
	end
end)
