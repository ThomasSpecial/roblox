-- Rob Rush (Looty Sands 106029229464386 / Looty Bay) -- ESP แยกตำรวจ / โจร / พลเรือน + แจ้งเตือนสัญญาณกันขโมย.
-- MacLib window, RightShift toggles it, settings persist (RobRush/esp_<userId>.json).
--
-- How the game marks people (verified 2026-12-06, ReplicatedStorage.RobRushCharacter.Roles (was RobRun*)):
--   Player attribute RRRole = "Police" | "Criminal" | "Civilian" (missing = Civilian). Roles.of(p) is just that.
--   Character attribute RRState = "Arrested" | "Hidden" | "Surrender" | "Knocked" ; RRCargo ~= nil = carrying cargo.
--   Player attributes RRDirtyCash (dirty cash, carried) / RRCash (bank) replicate for everyone.
--   Player attribute RRParty = party id (same id = my party). Parties cap at 3 (PartyClient max = 3), so "team" here =
--   party + Roblox friends (Player:IsFriendsWith, cached) + names picked in the UI -- green in ESP, skipped by
--   our own shots / punches.
--   The game's own distances are studs * 0.28 ("m"), so everything here is shown in those metres.
--
-- Alarms (PlayerScripts.AlarmClient / AlarmBoxFx):
--   LocalPlayer attribute RRAlarmAt = server time (workspace:GetServerTimeNow) the alarm goes off -> "ALARMS GO OFF IN".
--   RobRunCharacter.CharacterEvent OnClientEvent:
--     ("alarmwent")              my alarm went off -> "THE POLICE ARE COMING"
--     ("alarmcall", pos, place)  police only: an alarm rang at pos (place = store key)
--   Alarm boxes: BaseParts tagged "RRAlarmBox" (city only); attribute RRAlarmOffUntil present = box broken / off.
--
-- Death bags (a criminal died): workspace.RRDeathBags.DeathBag (MeshPart, RRDeathBag=true, RRBagUntil = despawn
--   server time). Two prompts, the game zeroes MaxActivationDistance for the wrong role (RoleClient.applyPrompt):
--     RRBagArrestAt.RRBagArrest  "Confiscate Bag"  RRForRole=Police, HoldDuration 6, range 6 studs
--     RRLootPromptAt.RRLootPrompt "Open Bag"       RRForRole=Civilian,Criminal, RRNeedCriminal, hold 0
--   Open -> server sends Inventory ("container", bag, ..., encoded) -> the window's "Take all" (0.6 s UI hold)
--   is Inventory:FireServer("takeall", bag).
-- Loot nodes (tag RRLootNode, e.g. RRInteract.heist.LootNode_BankGold_4.Hitbox): prompt RRLootPromptAt.RRLootPrompt
--   "Steal Gold" HoldDuration = RRHoldTime (bank gold 6.75 s, gold bar 1.5 s), range RRBaseDist 6 studs, Criminal only.
--   Node attrs: Node = bank_gold / lootobj_gold ..., RRLevels / RRLevel = steals left, RREmptyUntil = refill time.
--   Inventory OnClientEvent ("loot", {itemKeys}, cash, full) = what went into the bag; ("full") = bag full.
-- Cars (PlayerScripts.CarClient): driver "Get Out" = client prompt RRGetOut under Chassis.PromptAttachment ->
--   exitCar(): CarAction "door"(model,true), waits for the door attr >= 0.5 (<= 0.8 s) + a fixed 0.5 s, then
--   CarAction "exit"(model) and pins the HRP to CarSpots.beside(...) for 0.12 s; "clear"(model) at the end.
--   Above 30 km/h it sends ("exit", model, true) straight away. Passengers (F / RRGetOut on a seat) have no wait.
-- Shooting (PlayerScripts.CombatClient): the client raycasts and reports the hits itself --
--   RobRunWeapons.Combat:FireServer("shoot", origin, pos | {pos...}, hitInstance | {inst|false...}, carHit | {..})
--   carHit = {carModel, localPos, localDir} when the pellet went into a car (server resolves who sat inside).
--   Punches are ("punch", comboIndex) -- the server picks the target, nothing to filter on our side.
-- Cargo: workspace.RRCargo.Cargo_<key> Models (attr Cargo = bank_cash_bag / weapon_box / equip_common / suitcase_3 ...),
--   prompts "Take Cargo" / "Confiscate Cargo"; ObjectText is the display name ("Bank Money Bag").

getgenv().__RRESP = (getgenv().__RRESP or 0) + 1
local G = getgenv().__RRESP
pcall(function() if getgenv().__RRESPW then getgenv().__RRESPW:Unload() end end)
local function alive() return getgenv().__RRESP == G end
local function restoreCaps() pcall(function() if setthreadidentity then setthreadidentity(8) end end) end

local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
-- the game renamed its folders RobRun* -> RobRush* (2026-12-08); accept either so an old/new build never hangs
local function rrFolder(kind, timeout)
	local f = RS:FindFirstChild("RobRush" .. kind) or RS:FindFirstChild("RobRun" .. kind)
	if f then return f end
	local t0 = os.clock()
	repeat
		task.wait(0.25)
		f = RS:FindFirstChild("RobRush" .. kind) or RS:FindFirstChild("RobRun" .. kind)
	until f or os.clock() - t0 > (timeout or 30)
	return f
end
local HS = game:GetService("HttpService")
local CS = game:GetService("CollectionService")
local UIS = game:GetService("UserInputService")
local RunService = game:GetService("RunService")
local plr = Players.LocalPlayer

local M = 0.28   -- game metres per stud

-- ------------------------------------------------------------------ settings
local SF = ("RobRush/esp_%d.json"):format(plr.UserId)
local DEFAULTS = {
	v = 2,
	on = true, police = true, criminal = true, civilian = false,
	party = true, partyHide = false,
	outline = true, fill = false, names = true, info = true, hud = true,
	maxDist = 250,
	alarmOn = true, alarmSound = true, alarmBoxes = true, boxDist = 60,
	copNear = true, copDist = 30,
	bagAuto = true, bagInstant = true,
	stealAuto = false, stealInstant = true, stealWhat = "gold", stealWalk = false, stealWalkDist = 20, stealFast = true,
	launderAuto = false, launderTransfer = true, pickupCash = true,
	fastExit = true,
	teamFriends = true, teamList = {},
	noFriendlyFire = true,
	espDeathBag = true, espMoneyBag = true, espCargo = false, itemDist = 400,
	espCashDirty = false, espCashBank = false, espLoot = true,
	espHealth = false, espWeapon = false, espDist = false,
	espGold = true, goldHud = true,
	antiAfk = true, autoRejoin = true,
	vestAuto = false, vestAt = 30, vestPick = "best", vestWearEmpty = true, vestOutAlert = true, vestDeny = {}, vestHud = true,
}
local e = {}
pcall(function() if isfile and isfile(SF) then local t = HS:JSONDecode(readfile(SF)); if type(t) == "table" then e = t end end end)
if e.v ~= 2 then e.maxDist = nil; e.v = 2 end   -- v1 stored studs
for k, v in pairs(DEFAULTS) do if e[k] == nil then e[k] = v end end
local function sv()
	pcall(function()
		if makefolder and not isfolder("RobRush") then makefolder("RobRush") end
		writefile(SF, HS:JSONEncode(e))
	end)
end

-- ------------------------------------------------------------------ look
local COLORS = {
	Police = Color3.fromRGB(62, 170, 255),
	Criminal = Color3.fromRGB(255, 72, 72),
	Civilian = Color3.fromRGB(190, 190, 190),
	Party = Color3.fromRGB(90, 230, 130),
	Alarm = Color3.fromRGB(255, 170, 40),
	Off = Color3.fromRGB(150, 150, 150),
	DeathBag = Color3.fromRGB(255, 215, 70),
	Gold = Color3.fromRGB(255, 190, 40),
	MoneyBag = Color3.fromRGB(110, 235, 120),
	Cargo = Color3.fromRGB(200, 160, 255),
}
local ROLE_TH = {Police = "ตำรวจ", Criminal = "โจร", Civilian = "พลเรือน"}
local STATE_TH = {Arrested = "ถูกจับ", Hidden = "ซ่อนตัว", Surrender = "ยอมแพ้", Knocked = "ล้ม"}
local MAX_OUTLINES = 30

local function roleOf(p)
	local r = p:GetAttribute("RRRole")
	if r == "Police" or r == "Criminal" then return r end
	return "Civilian"
end
local function inMyParty(p)
	local mine = plr:GetAttribute("RRParty")
	return mine ~= nil and mine ~= "" and p:GetAttribute("RRParty") == mine
end
if type(e.teamList) ~= "table" then e.teamList = {} end
local friendCache = {}   -- userId -> true/false (IsFriendsWith yields, so it's looked up off the hot path)
local function lookupFriend(p)
	if p == plr or friendCache[p.UserId] ~= nil then return end
	friendCache[p.UserId] = false
	task.spawn(function()
		local ok, f = pcall(plr.IsFriendsWith, plr, p.UserId)
		friendCache[p.UserId] = ok and f == true
	end)
end
for _, p in ipairs(Players:GetPlayers()) do lookupFriend(p) end
local friendConn = Players.PlayerAdded:Connect(lookupFriend)
-- "party" / "friend" / "list" / nil
local function teamOf(p)
	if p == plr then return nil end
	if inMyParty(p) then return "party" end
	if e.teamList[p.Name:lower()] then return "list" end
	if e.teamFriends and friendCache[p.UserId] then return "friend" end
	return nil
end
local function hex(c) return ("#%02X%02X%02X"):format(c.R * 255, c.G * 255, c.B * 255) end
local function myPos()
	local root = plr.Character and plr.Character:FindFirstChild("HumanoidRootPart")
	return root and root.Position or workspace.CurrentCamera.CFrame.Position
end

restoreCaps()
-- gethui (Real, Wave...) > CoreGui > PlayerGui: weaker executors can't parent into CoreGui and would die here
local function parentGui(inst)
	local roots = {}
	if gethui then pcall(function() roots[#roots + 1] = gethui() end) end
	pcall(function() roots[#roots + 1] = game:GetService("CoreGui") end)
	roots[#roots + 1] = plr:WaitForChild("PlayerGui")
	for _, r in ipairs(roots) do
		if pcall(function() inst.Parent = r end) and inst.Parent == r then return r end
	end
end
local holder = Instance.new("Folder")
holder.Name = "RRESP_" .. G
parentGui(holder)

local screen = Instance.new("ScreenGui")
screen.Name = "RRESPHud_" .. G
screen.ResetOnSpawn = false
screen.IgnoreGuiInset = true
screen.DisplayOrder = 5
parentGui(screen)

-- counter pill, right under the compass (the game's own alarm banner sits at y=104)
local hud = Instance.new("TextLabel")
hud.AnchorPoint = Vector2.new(0.5, 0)
hud.Position = UDim2.new(0.5, 0, 0, 80)
hud.Size = UDim2.fromOffset(0, 22)
hud.AutomaticSize = Enum.AutomaticSize.X
hud.BackgroundColor3 = Color3.fromRGB(14, 14, 18)
hud.BackgroundTransparency = 0.35
hud.TextColor3 = Color3.new(1, 1, 1)
hud.Font = Enum.Font.GothamMedium
hud.TextSize = 13
hud.RichText = true
hud.Text = ""
hud.Parent = screen
do
	local pad = Instance.new("UIPadding")
	pad.PaddingLeft = UDim.new(0, 10)
	pad.PaddingRight = UDim.new(0, 10)
	pad.Parent = hud
	Instance.new("UICorner", hud).CornerRadius = UDim.new(0, 6)
end

-- gold timer panel (left edge, under the party list)
local goldHud = Instance.new("TextLabel")
goldHud.Position = UDim2.new(0, 12, 0, 330)
goldHud.Size = UDim2.fromOffset(0, 0)
goldHud.AutomaticSize = Enum.AutomaticSize.XY
goldHud.BackgroundColor3 = Color3.fromRGB(14, 14, 18)
goldHud.BackgroundTransparency = 0.3
goldHud.TextColor3 = Color3.new(1, 1, 1)
goldHud.Font = Enum.Font.GothamMedium
goldHud.TextSize = 13
goldHud.TextXAlignment = Enum.TextXAlignment.Left
goldHud.RichText = true
goldHud.LineHeight = 1.15
goldHud.Visible = false
goldHud.Text = ""
goldHud.Parent = screen
do
	local pad = Instance.new("UIPadding")
	pad.PaddingLeft = UDim.new(0, 10)
	pad.PaddingRight = UDim.new(0, 10)
	pad.PaddingTop = UDim.new(0, 6)
	pad.PaddingBottom = UDim.new(0, 6)
	pad.Parent = goldHud
	Instance.new("UICorner", goldHud).CornerRadius = UDim.new(0, 6)
	local bar = Instance.new("Frame")
	bar.Size = UDim2.new(0, 3, 1, 0)
	bar.Position = UDim2.fromOffset(-10, -6)
	bar.Size = UDim2.new(0, 3, 1, 12)
	bar.BorderSizePixel = 0
	bar.BackgroundColor3 = Color3.fromRGB(255, 190, 40)
	bar.Parent = goldHud
end

-- ------------------------------------------------------------------ toasts (right side, newest on top)
local toastBox = Instance.new("Frame")
toastBox.AnchorPoint = Vector2.new(1, 0)
toastBox.Position = UDim2.new(1, -16, 0, 170)
toastBox.Size = UDim2.fromOffset(270, 400)
toastBox.BackgroundTransparency = 1
toastBox.Parent = screen
do
	local list = Instance.new("UIListLayout")
	list.Padding = UDim.new(0, 6)
	list.SortOrder = Enum.SortOrder.LayoutOrder
	list.Parent = toastBox
end

local toasts = {}   -- key -> {frame, title, body, till}
local order = 0
local function toast(key, title, body, color, seconds)
	restoreCaps()
	local t = toasts[key]
	if not t then
		local f = Instance.new("Frame")
		f.Size = UDim2.new(1, 0, 0, 0)
		f.AutomaticSize = Enum.AutomaticSize.Y
		f.BackgroundColor3 = Color3.fromRGB(16, 16, 20)
		f.BackgroundTransparency = 0.15
		Instance.new("UICorner", f).CornerRadius = UDim.new(0, 6)
		local bar = Instance.new("Frame")
		bar.Size = UDim2.new(0, 3, 1, 0)
		bar.BorderSizePixel = 0
		bar.Parent = f
		local inner = Instance.new("Frame")
		inner.BackgroundTransparency = 1
		inner.Position = UDim2.fromOffset(12, 0)
		inner.Size = UDim2.new(1, -22, 0, 0)
		inner.AutomaticSize = Enum.AutomaticSize.Y
		inner.Parent = f
		local pad = Instance.new("UIPadding")
		pad.PaddingTop = UDim.new(0, 7)
		pad.PaddingBottom = UDim.new(0, 7)
		pad.Parent = inner
		local lay = Instance.new("UIListLayout")
		lay.Padding = UDim.new(0, 2)
		lay.SortOrder = Enum.SortOrder.LayoutOrder
		lay.Parent = inner
		local tl = Instance.new("TextLabel")
		tl.BackgroundTransparency = 1
		tl.Size = UDim2.new(1, 0, 0, 16)
		tl.Font = Enum.Font.GothamBold
		tl.TextSize = 13
		tl.TextXAlignment = Enum.TextXAlignment.Left
		tl.LayoutOrder = 1
		tl.Parent = inner
		local bl = Instance.new("TextLabel")
		bl.BackgroundTransparency = 1
		bl.Size = UDim2.new(1, 0, 0, 0)
		bl.AutomaticSize = Enum.AutomaticSize.Y
		bl.Font = Enum.Font.Gotham
		bl.TextSize = 12
		bl.TextWrapped = true
		bl.TextXAlignment = Enum.TextXAlignment.Left
		bl.TextColor3 = Color3.fromRGB(215, 215, 215)
		bl.LayoutOrder = 2
		bl.Parent = inner
		f.Parent = toastBox
		t = {frame = f, title = tl, body = bl, bar = bar}
		toasts[key] = t
	end
	order -= 1
	t.frame.LayoutOrder = order
	t.title.Text = title
	t.title.TextColor3 = color
	t.bar.BackgroundColor3 = color
	t.body.Text = body or ""
	t.body.Visible = body ~= nil and body ~= ""
	t.till = os.clock() + (seconds or 5)
end
getgenv().__RRESPDBG = {toast = toast, e = e, st = st}
local DBG = getgenv().__RRESPDBG
local function dropToast(key)
	local t = toasts[key]
	if t then toasts[key] = nil; pcall(function() t.frame:Destroy() end) end
end

local function beep(pitch)
	if not e.alarmSound then return end
	restoreCaps()
	local s = Instance.new("Sound")
	s.SoundId = "rbxasset://sounds/electronicpingshort.wav"
	s.Volume = 0.7
	s.PlaybackSpeed = pitch or 1
	s.Parent = screen
	s:Play()
	task.delay(3, function() pcall(function() s:Destroy() end) end)
end

-- ------------------------------------------------------------------ player marks
local marks = {}   -- player -> {hl, bb, name, info}

local function label(parent, font, size)
	local l = Instance.new("TextLabel")
	l.BackgroundTransparency = 1
	l.Font = font
	l.TextSize = size
	l.TextStrokeTransparency = 0.55
	l.TextStrokeColor3 = Color3.new(0, 0, 0)
	l.Parent = parent
	return l
end

local function newMark(p)
	local hl = Instance.new("Highlight")
	hl.Name = p.Name
	hl.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
	hl.OutlineTransparency = 0.15
	hl.FillTransparency = 1
	hl.Enabled = false
	hl.Parent = holder

	local bb = Instance.new("BillboardGui")
	bb.Name = p.Name
	bb.Size = UDim2.fromOffset(170, 90)
	bb.StudsOffsetWorldSpace = Vector3.new(0, 3.2, 0)
	bb.AlwaysOnTop = true
	bb.LightInfluence = 0
	bb.ResetOnSpawn = false
	bb.Enabled = false
	bb.Parent = holder

	local name = label(bb, Enum.Font.GothamBold, 13)
	name.Size = UDim2.new(1, 0, 0, 16)
	local info = label(bb, Enum.Font.Gotham, 11)
	info.Position = UDim2.fromOffset(0, 15)
	info.Size = UDim2.new(1, 0, 0, 13)
	info.TextColor3 = Color3.fromRGB(225, 225, 225)
	local money = label(bb, Enum.Font.GothamBold, 11)
	money.Position = UDim2.fromOffset(0, 28)
	money.Size = UDim2.new(1, 0, 0, 13)
	money.RichText = true
	money.Visible = false

	local health = label(bb, Enum.Font.Gotham, 11)
	health.Size = UDim2.new(1, 0, 0, 13)
	health.TextColor3 = Color3.fromRGB(100, 220, 80)
	health.Visible = false
	local weapon = label(bb, Enum.Font.Gotham, 11)
	weapon.Size = UDim2.new(1, 0, 0, 13)
	weapon.TextColor3 = Color3.fromRGB(220, 180, 100)
	weapon.Visible = false
	local distLbl = label(bb, Enum.Font.Gotham, 11)
	distLbl.Size = UDim2.new(1, 0, 0, 13)
	distLbl.TextColor3 = Color3.fromRGB(180, 180, 255)
	distLbl.Visible = false

	local m = {hl = hl, bb = bb, name = name, info = info, money = money, health = health, weapon = weapon, distLbl = distLbl}
	marks[p] = m
	return m
end
-- carried loot value: RRInv + RRPockets ("id*count" per slot), priced with the game's own Loot.sellPrice
-- (the "Price ~" shown in the inventory). Cash stacks and the player's own gear are left out.
local LootMod
pcall(function() LootMod = require(rrFolder("Character", 10):WaitForChild("Loot", 10)) end)
local lootCache = setmetatable({}, {__mode = "k"})
local function carriedLoot(p)
	local inv, pockets = p:GetAttribute("RRInv") or "", p:GetAttribute("RRPockets") or ""
	local c = lootCache[p]
	if c and c.inv == inv and c.pockets == pockets then return c.value, c.gold end
	local value, gold = 0, 0
	if LootMod then
		for item in (inv .. "," .. pockets .. ","):gmatch("([^,]*),") do
			local id, n = item:match("^([^*]+)%*?(%d*)$")
			if id and id ~= "" and id ~= "cash_1" then
				n = tonumber(n) or 1
				local def = LootMod.ITEMS[id]
				-- only stealable loot counts: own gear (vests, guns, ammo, plates, grenades, keys) isn't loot,
				-- and a vest's "*50" suffix is its armor left, not a stack count
				local gear = def and (def.group == "gear" or def.kind == "carkey" or def.kind == "tool")
				local ok, price = pcall(LootMod.sellPrice, id)
				if not gear and ok and type(price) == "number" then value += price * n end
				if id:find("gold") then gold += n end
			end
		end
	end
	lootCache[p] = {inv = inv, pockets = pockets, value = math.floor(value), gold = gold}
	return math.floor(value), gold
end
local function fmtMoney(n)   -- 134559 -> 134.559 (game style)
	local str = tostring(math.floor(n))
	local out = str:reverse():gsub("(%d%d%d)", "%1."):reverse()
	return (out:gsub("^%.", ""))
end
local function dropMark(p)
	local m = marks[p]
	if not m then return end
	marks[p] = nil
	pcall(function() m.hl:Destroy() end)
	pcall(function() m.bb:Destroy() end)
end
local leaveConn = Players.PlayerRemoving:Connect(dropMark)

local function wanted(p)
	if teamOf(p) then
		if e.partyHide then return false end
		return e.party and "Party" or false
	end
	local r = roleOf(p)
	if r == "Police" then return e.police and r end
	if r == "Criminal" then return e.criminal and r end
	return e.civilian and r
end

-- ------------------------------------------------------------------ alarm boxes
local boxes = {}   -- part -> BillboardGui
local function boxMark(part)
	local bb = Instance.new("BillboardGui")
	bb.Size = UDim2.fromOffset(120, 26)
	bb.AlwaysOnTop = true
	bb.LightInfluence = 0
	bb.Adornee = part
	bb.Enabled = false
	bb.Parent = holder
	local a = label(bb, Enum.Font.GothamBold, 11)
	a.Name = "A"
	a.Size = UDim2.new(1, 0, 0, 13)
	local b = label(bb, Enum.Font.Gotham, 10)
	b.Name = "B"
	b.Position = UDim2.fromOffset(0, 12)
	b.Size = UDim2.new(1, 0, 0, 12)
	b.TextColor3 = Color3.fromRGB(220, 220, 220)
	boxes[part] = bb
	return bb
end

-- ------------------------------------------------------------------ alarm state
local st = {alarmLog = {}, lastWent = 0, copSeen = {}, alarmAt = nil}
local function logAlarm(line)
	table.insert(st.alarmLog, 1, os.date("%H:%M:%S") .. "  " .. line)
	while #st.alarmLog > 6 do table.remove(st.alarmLog) end
end
local function prettyPlace(s)
	if type(s) ~= "string" or s == "" then return "" end
	return ((s:gsub("_", " ")):gsub("(%a)(%d)", "%1 %2")):gsub("^%l", string.upper)
end
local function alarmWent()
	if os.clock() - st.lastWent < 4 then return end
	st.lastWent = os.clock()
	dropToast("countdown")
	if not e.alarmOn then return end
	toast("went", "สัญญาณกันขโมยดังแล้ว!", "ตำรวจกำลังมา รีบออกจากจุดนี้", COLORS.Criminal, 7)
	beep(0.8); task.delay(0.3, beep, 1.05)
	logAlarm("สัญญาณดัง (ของเรา)")
end

local evConn
task.spawn(function()
	local CE = rrFolder("Character", 30)
	CE = CE and CE:WaitForChild("CharacterEvent", 30)
	if not CE or not alive() then return end
	restoreCaps()
	evConn = CE.OnClientEvent:Connect(function(kind, a2, a3)
		if not alive() then return end
		restoreCaps()
		if kind == "alarmwent" then
			alarmWent()
		elseif kind == "alarmcall" and typeof(a2) == "Vector3" then
			local where = prettyPlace(a3)
			local d = (a2 - myPos()).Magnitude * M
			logAlarm(("สัญญาณดังที่ %s (%dm)"):format(where ~= "" and where or "?", d // 1))
			if e.alarmOn then
				toast("call" .. tostring(os.clock()), "มีสัญญาณกันขโมยดัง", ("%s · ห่าง %dm"):format(where ~= "" and where or "ไม่ทราบที่", d // 1), COLORS.Alarm, 8)
				beep(1)
			end
		end
	end)
end)

-- ------------------------------------------------------------------ item marks (bags / cargo)
local items = {}   -- instance -> BillboardGui
local function itemMark(inst)
	local bb = Instance.new("BillboardGui")
	bb.Size = UDim2.fromOffset(140, 26)
	bb.StudsOffsetWorldSpace = Vector3.new(0, 1.6, 0)
	bb.AlwaysOnTop = true
	bb.LightInfluence = 0
	bb.Enabled = false
	bb.Parent = holder
	local a = label(bb, Enum.Font.GothamBold, 12)
	a.Name = "A"
	a.Size = UDim2.new(1, 0, 0, 14)
	local b = label(bb, Enum.Font.Gotham, 10)
	b.Name = "B"
	b.Position = UDim2.fromOffset(0, 13)
	b.Size = UDim2.new(1, 0, 0, 12)
	b.TextColor3 = Color3.fromRGB(225, 225, 225)
	items[inst] = bb
	return bb
end
local function cargoName(model)
	for _, pp in ipairs(model:GetDescendants()) do
		if pp:IsA("ProximityPrompt") and pp.ObjectText ~= "" then return pp.ObjectText end
	end
	return tostring(model:GetAttribute("Cargo") or model.Name)
end
local goldCache = {at = 0, list = {}}
local function itemTick(here)
	local seen = {}
	local function show(inst, adornee, title, sub, col, d)
		local bb = items[inst] or itemMark(inst)
		seen[inst] = true
		bb.Adornee = adornee
		bb.Enabled = true
		bb.A.Text = title
		bb.A.TextColor3 = col
		bb.B.Text = sub
		local fade = math.clamp((d - 30) / math.max(e.itemDist - 30, 1), 0, 1) * 0.4
		bb.A.TextTransparency = fade
		bb.B.TextTransparency = 0.1 + fade
	end
	local now = workspace:GetServerTimeNow()
	if e.on and e.espDeathBag then
		local f = workspace:FindFirstChild("RRDeathBags")
		for _, b in ipairs(f and f:GetChildren() or {}) do
			if b:IsA("BasePart") and b:GetAttribute("RRDeathBag") then
				local d = (b.Position - here).Magnitude * M
				if d <= e.itemDist then
					local left = (b:GetAttribute("RRBagUntil") or now) - now
					show(b, b, "กระเป๋าศพ", ("%dm · หายใน %d:%02d"):format(d // 1, math.max(left, 0) // 60, math.max(left, 0) % 60 // 1), COLORS.DeathBag, d)
				end
			end
		end
	end
	if e.on and (e.espMoneyBag or e.espCargo) then
		-- piles (the bank's stack of money bags) collapse into one "x5" label
		local list = {}
		local f = workspace:FindFirstChild("RRCargo")
		for _, c in ipairs(f and f:GetChildren() or {}) do
			local key = c:GetAttribute("Cargo")
			if key and c:IsA("Model") then
				local money = key == "bank_cash_bag" or tostring(key):find("cash") ~= nil
				if (money and e.espMoneyBag) or (not money and e.espCargo) then
					local pos = c:GetPivot().Position
					local d = (pos - here).Magnitude * M
					if d <= e.itemDist then
						local carried = false
						for _, p in ipairs(Players:GetPlayers()) do
							if p.Character and c:IsDescendantOf(p.Character) then carried = true break end
						end
						local kind = money and "money" or cargoName(c)
						local g
						for _, o in ipairs(list) do
							if o.kind == kind and o.carried == carried and (o.pos - pos).Magnitude < 15 then g = o break end
						end
						if g then
							g.n += 1
						else
							list[#list + 1] = {inst = c, kind = kind, pos = pos, money = money, d = d, carried = carried, n = 1}
						end
					end
				end
			end
		end
		for _, g in ipairs(list) do
			local c = g.inst
			local title = (g.money and "กระเป๋าเงิน" or cargoName(c)) .. (g.n > 1 and (" x%d"):format(g.n) or "")
			show(c, c.PrimaryPart or c:FindFirstChildWhichIsA("BasePart", true), title,
				("%dm%s"):format(g.d // 1, g.carried and " · มีคนถืออยู่" or ""),
				g.money and COLORS.MoneyBag or COLORS.Cargo, g.d)
		end
	end
	-- gold: Node attr bank_gold (vault piles, RRLevel/RRLevels steals left) / lootobj_gold (single bar).
	-- RREmptyUntil = server time the node refills.
	local goldInfo = {bank = 0, bankReady = 0, bankNext = nil, bar = 0, barReady = 0, barNext = nil, near = nil}
	if e.on and (e.espGold or e.goldHud) then
		if os.clock() - goldCache.at > 3 then   -- 500+ loot nodes in the city; rescan the gold ones every 3 s
			goldCache.at = os.clock()
			table.clear(goldCache.list)
			for _, n in ipairs(CS:GetTagged("RRLootNode")) do
				if tostring(n:GetAttribute("Node") or ""):find("gold") then goldCache.list[#goldCache.list + 1] = n end
			end
		end
		for _, n in ipairs(goldCache.list) do
			local kind = tostring(n:GetAttribute("Node") or "")
			if n.Parent and kind:find("gold") then
				local at = n:FindFirstChild("RRLootPromptAt")
				local pos = at and at:IsA("Attachment") and at.WorldPosition or (at and at:IsA("BasePart") and at.Position)
					or (n:IsA("BasePart") and n.Position) or (n:IsA("Model") and n:GetPivot().Position)
				local lvl, lvls = n:GetAttribute("RRLevel"), n:GetAttribute("RRLevels")
				local left = (n:GetAttribute("RREmptyUntil") or 0) - now
				local ready = (lvl ~= nil and lvl > 0) or left <= 0
				local bank = kind == "bank_gold"
				local k = bank and "bank" or "bar"
				goldInfo[k] += 1
				if ready then
					goldInfo[k .. "Ready"] += 1
				elseif not goldInfo[k .. "Next"] or left < goldInfo[k .. "Next"] then
					goldInfo[k .. "Next"] = left
				end
				if pos then
					local d = (pos - here).Magnitude * M
					if not goldInfo.near or d < goldInfo.near then goldInfo.near = d end
					if e.espGold and d <= e.itemDist then
						local title = ready and ((lvl and lvls) and ("ทอง %d/%d"):format(lvl > 0 and lvl or lvls, lvls) or "ทอง พร้อม")
							or ("ทอง %d:%02d"):format(left // 60, left % 60 // 1)
						show(n, at or n, title, ("%dm%s"):format(d // 1, ready and "" or " · รอเกิด"),
							ready and COLORS.Gold or COLORS.Off, d)
					end
				end
			end
		end
	end
	goldHud.Visible = e.on and e.goldHud and (goldInfo.bank + goldInfo.bar) > 0
	if goldHud.Visible then
		local function line(name, total, ready, nxt)
			if total == 0 then return nil end
			local t = ('<font color="#FFBE28"><b>%s</b></font>  พร้อม %d/%d'):format(name, ready, total)
			if nxt then
				t ..= ('  ·  กองถัดไป <b>%d:%02d</b>'):format(nxt // 60, nxt % 60 // 1)
			end
			return t
		end
		local lines = {}
		lines[#lines + 1] = line("ทองธนาคาร", goldInfo.bank, goldInfo.bankReady, goldInfo.bankNext)
		lines[#lines + 1] = line("ทองแท่ง", goldInfo.bar, goldInfo.barReady, goldInfo.barNext)
		if goldInfo.near then lines[#lines + 1] = ('<font color="#B4B4B4">ใกล้สุด %dm</font>'):format(goldInfo.near // 1) end
		goldHud.Text = table.concat(lines, "\n")
	end

	for inst, bb in pairs(items) do
		if not seen[inst] then
			if not inst.Parent then items[inst] = nil; pcall(function() bb:Destroy() end) else bb.Enabled = false end
		end
	end
end

-- ------------------------------------------------------------------ main tick
local counts = {Police = 0, Criminal = 0, Civilian = 0}
local nearest = {}

local function tick()
	counts.Police, counts.Criminal, counts.Civilian = 0, 0, 0
	nearest.Police, nearest.Criminal = nil, nil
	local here = myPos()
	local now = os.clock()

	local shown = {}
	for _, p in ipairs(Players:GetPlayers()) do
		if p ~= plr then
			local ch = p.Character
			local root = ch and ch:FindFirstChild("HumanoidRootPart")
			local r = roleOf(p)
			local dist = root and (root.Position - here).Magnitude * M
			local party = teamOf(p) ~= nil
			if dist then
				counts[r] += 1
				if (r == "Police" or r == "Criminal") and not party and (not nearest[r] or dist < nearest[r]) then
					nearest[r] = dist
				end
				-- police walking up on us
				if r == "Police" and not party and e.copNear and roleOf(plr) ~= "Police" then
					if dist <= e.copDist then
						if not st.copSeen[p] or now - st.copSeen[p] > 20 then
							toast("cop" .. p.UserId, "ตำรวจเข้าใกล้", ("%s · %dm"):format(p.DisplayName, dist // 1), COLORS.Police, 5)
							beep(1.3)
						end
						st.copSeen[p] = now
					end
				end
			end
			local kind = e.on and root and dist <= e.maxDist and wanted(p)
			if kind then
				shown[#shown + 1] = {p = p, ch = ch, root = root, dist = dist, kind = kind, role = r}
			elseif marks[p] then
				marks[p].hl.Enabled = false
				marks[p].bb.Enabled = false
			end
		end
	end
	table.sort(shown, function(a, b) return a.dist < b.dist end)

	for i, s in ipairs(shown) do
		local m = marks[s.p] or newMark(s.p)
		local col = COLORS[s.kind]
		m.hl.Adornee = s.ch
		m.hl.OutlineColor = col
		m.hl.FillColor = col
		m.hl.FillTransparency = e.fill and 0.8 or 1
		m.hl.Enabled = e.outline and i <= MAX_OUTLINES
		m.bb.Adornee = s.ch:FindFirstChild("Head") or s.root
		m.bb.Enabled = e.names or e.info or e.espCashDirty or e.espCashBank or e.espLoot or e.espHealth or e.espWeapon or e.espDist
		m.name.Visible = e.names
		m.name.Text = s.p.DisplayName
		m.name.TextColor3 = col
		m.info.Visible = e.info
		m.info.Position = UDim2.fromOffset(0, e.names and 15 or 0)
		if e.info then
			local tk = s.kind == "Party" and teamOf(s.p)
			local bits = {(tk == "party" and "ตี้ · " or tk and "ทีม · " or "") .. ROLE_TH[s.role], ("%dm"):format(s.dist // 1)}
			local stt = STATE_TH[s.ch:GetAttribute("RRState") or ""]
			if stt then bits[#bits + 1] = stt end
			if s.ch:GetAttribute("RRCargo") ~= nil then bits[#bits + 1] = "ถือของ" end
			m.info.Text = table.concat(bits, " · ")
		end
		local dirty, bank = tonumber(s.p:GetAttribute("RRDirtyCash")) or 0, tonumber(s.p:GetAttribute("RRCash")) or 0
		if not e.espCashDirty then dirty = 0 end
		if not e.espCashBank then bank = 0 end
		local loot, gold = 0, 0
		if e.espLoot then loot, gold = carriedLoot(s.p) end
		m.money.Visible = dirty > 0 or bank > 0 or loot > 0
		if m.money.Visible then
			local y = (e.names and 15 or 0) + (e.info and 13 or 0)
			m.money.Position = UDim2.fromOffset(0, y)
			local bits = {}
			if dirty > 0 then bits[#bits + 1] = ('<font color="#FFC83C">%s$</font>'):format(fmtMoney(dirty)) end
			if bank > 0 then bits[#bits + 1] = ('<font color="#F2F2F2">%s$</font>'):format(fmtMoney(bank)) end
			if loot > 0 then
				bits[#bits + 1] = ('<font color="#5AC8FF">%s$</font>'):format(fmtMoney(loot))
			end
			m.money.Text = table.concat(bits, "  ")
		end
		local fade = math.clamp((s.dist - 40) / math.max(e.maxDist - 40, 1), 0, 1) * 0.45
		m.name.TextTransparency = fade
		m.info.TextTransparency = 0.15 + fade
		m.money.TextTransparency = 0.1 + fade

		local extraY = (e.names and 15 or 0) + (e.info and 13 or 0) + (m.money.Visible and 13 or 0)
		m.health.Visible = e.espHealth
		if e.espHealth then
			local hum = s.ch:FindFirstChildOfClass("Humanoid")
			local hp = hum and math.floor(hum.Health) or 0
			local maxHp = hum and math.max(hum.MaxHealth, 1) or 100
			local pct = math.clamp(hp / maxHp, 0, 1)
			m.health.TextColor3 = Color3.fromRGB(math.floor((1-pct)*220), math.floor(pct*180+40), 60)
			m.health.Text = string.format("HP:%d/%d", hp, maxHp)
			m.health.Position = UDim2.fromOffset(0, extraY)
			m.health.TextTransparency = 0.1 + fade
			extraY += 13
		end
		m.weapon.Visible = e.espWeapon
		if e.espWeapon then
			local wep = s.ch:GetAttribute("Weapon") or ""
			local clean = (wep == "" or wep == "Fists") and "ไม่มีอาวุธ" or (wep:gsub("_(%d+)$",""):gsub("_"," "):sub(1,1):upper() .. wep:gsub("_(%d+)$",""):gsub("_"," "):sub(2))
			m.weapon.Text = clean
			m.weapon.Position = UDim2.fromOffset(0, extraY)
			m.weapon.TextTransparency = 0.1 + fade
			extraY += 13
		end
		m.distLbl.Visible = e.espDist
		if e.espDist then
			m.distLbl.Text = string.format("%dm", math.floor(s.dist))
			m.distLbl.Position = UDim2.fromOffset(0, extraY)
			m.distLbl.TextTransparency = 0.1 + fade
		end
	end
	for p in pairs(marks) do
		if p.Parent ~= Players then dropMark(p) end
	end
	for p, t in pairs(st.copSeen) do
		if p.Parent ~= Players or now - t > 60 then st.copSeen[p] = nil end
	end

	-- alarm boxes near me
	local seenBox = {}
	if e.alarmBoxes then
		for _, part in ipairs(CS:GetTagged("RRAlarmBox")) do
			if part:IsA("BasePart") and part:IsDescendantOf(workspace) then
				local d = (part.Position - here).Magnitude * M
				local bb = boxes[part] or boxMark(part)
				seenBox[part] = true
				bb.Enabled = d <= e.boxDist
				if bb.Enabled then
					local off = part:GetAttribute("RRAlarmOffUntil")
					bb.A.Text = off ~= nil and "กันขโมย (ปิดอยู่)" or "กันขโมย"
					bb.A.TextColor3 = off ~= nil and COLORS.Off or COLORS.Alarm
					local left = type(off) == "number" and off - workspace:GetServerTimeNow()
					bb.B.Text = ("%dm"):format(d // 1) .. ((left and left > 0) and (" · กลับมาใน %ds"):format(math.ceil(left)) or "")
				end
			end
		end
	end
	for part, bb in pairs(boxes) do
		if not seenBox[part] then
			if not part:IsDescendantOf(workspace) then boxes[part] = nil; pcall(function() bb:Destroy() end) else bb.Enabled = false end
		end
	end

	itemTick(here)

	-- my alarm countdown
	local at = plr:GetAttribute("RRAlarmAt")
	local left = type(at) == "number" and at - workspace:GetServerTimeNow() or nil
	if left and left > 0 then
		if st.alarmAt ~= at then
			st.alarmAt = at
			st.lastBeep = nil
			logAlarm(("เริ่มนับถอยหลัง %d วิ"):format(math.ceil(left)))
			if e.alarmOn then beep(0.9) end
		end
		local sec = math.ceil(left)
		if e.alarmOn then
			toast("countdown", ("สัญญาณกันขโมยจะดังใน %d วิ"):format(sec), "ทำให้เสร็จแล้วรีบออก หรือทำลายกล่องกันขโมยก่อน", COLORS.Alarm, 1)
			if sec <= 3 and st.lastBeep ~= sec then st.lastBeep = sec; beep(1.2) end
		end
	elseif st.alarmAt and left and left <= 0 and left > -2 then
		st.alarmAt = nil
		alarmWent()
	elseif st.alarmAt and not left then
		st.alarmAt = nil
		dropToast("countdown")
		logAlarm("นับถอยหลังถูกยกเลิก")
	end

	for key, t in pairs(toasts) do
		if now > t.till then dropToast(key) end
	end

	hud.Visible = e.on and e.hud
	if hud.Visible then
		local function near(r) return nearest[r] and (" (%dm)"):format(nearest[r] // 1) or "" end
		local txt = ('<font color="%s">ตำรวจ %d%s</font>   <font color="%s">โจร %d%s</font>   <font color="%s">พลเรือน %d</font>'):format(
			hex(COLORS.Police), counts.Police, near("Police"),
			hex(COLORS.Criminal), counts.Criminal, near("Criminal"),
			hex(COLORS.Civilian), counts.Civilian)
		if left and left > 0 then
			txt = txt .. ('   <font color="%s">กันขโมย %ds</font>'):format(hex(COLORS.Alarm), math.ceil(left))
		end
		hud.Text = txt
	end
end

task.spawn(function()
	while alive() do
		restoreCaps()
		local ok, err = pcall(tick)
		if not ok then warn("[RRESP] " .. tostring(err)) end
		task.wait(0.1)
	end
	for _, c in ipairs({leaveConn, evConn}) do if c then pcall(function() c:Disconnect() end) end end
	pcall(function() holder:Destroy() end)
	pcall(function() screen:Destroy() end)
end)

-- ------------------------------------------------------------------ auto death bags
local bag = {status = "-", done = 0, log = {}, tried = {}, opened = {}}
local function bagLog(line)
	table.insert(bag.log, 1, os.date("%H:%M:%S") .. "  " .. line)
	while #bag.log > 6 do table.remove(bag.log) end
end
local function promptFor(bagPart, role)
	for _, pp in ipairs(bagPart:GetDescendants()) do
		if pp:IsA("ProximityPrompt") and pp.Enabled then
			local roles = tostring(pp:GetAttribute("RRForRole") or "")
			local okRole = roles == "" or table.find(string.split(roles, ","), role) ~= nil
			if pp:GetAttribute("RRNeedCriminal") and role == "Police" then okRole = false end
			if okRole then return pp end
		end
	end
end
-- CombatClient listens on ProximityPromptService.PromptButtonHoldBegan/Ended (service-level)
-- to holster/draw the weapon, causing visible stutter every pickup.
-- Disable those connections before firing and re-enable after — no attribute touched, no cascade.
local _PPS = game:GetService("ProximityPromptService")
local function mutePromptHold()
	local bc = getconnections and pcall(getconnections, _PPS.PromptButtonHoldBegan) and getconnections(_PPS.PromptButtonHoldBegan) or {}
	local ec = getconnections and pcall(getconnections, _PPS.PromptButtonHoldEnded) and getconnections(_PPS.PromptButtonHoldEnded) or {}
	for _, c in bc do pcall(function() c:Disable() end) end
	for _, c in ec do pcall(function() c:Disable() end) end
	return bc, ec
end
local function unmutePromptHold(bc, ec)
	for _, c in bc do pcall(function() c:Enable() end) end
	for _, c in ec do pcall(function() c:Enable() end) end
end

-- since the 2026-12-08 update the game's RobRushScreens puts HoldDuration back to RRHoldTime the moment
-- anything changes it (prompts with RRNeedCriminal / RRNeedItem: bank gold, gold bars). Mute that listener
-- on prompts we patch, restore it when we let go.
local holdMuted = setmetatable({}, {__mode = "k"})
local function muteHoldReset(pp)
	if holdMuted[pp] or not getconnections then return end
	local ok, conns = pcall(getconnections, pp:GetPropertyChangedSignal("HoldDuration"))
	if not ok or type(conns) ~= "table" then return end
	for _, c in ipairs(conns) do pcall(function() c:Disable() end) end
	holdMuted[pp] = conns
end
local function unmuteHoldReset(pp)
	local conns = holdMuted[pp]
	if not conns then return end
	holdMuted[pp] = nil
	for _, c in ipairs(conns) do pcall(function() c:Enable() end) end
end

local function trigger(pp, instant)
	restoreCaps()
	-- the real hold lives in RRHoldTime; HoldDuration may still be 0 from an instant patch
	local hold = pp:GetAttribute("RRHoldTime") or pp.HoldDuration
	if not instant and hold > 0 and pp.HoldDuration ~= hold then pp.HoldDuration = hold end
	local bc, ec = mutePromptHold()
	if instant or hold <= 0 then
		local wasMuted = holdMuted[pp] ~= nil
		muteHoldReset(pp)
		pp.HoldDuration = 0
		local ok = pcall(fireproximityprompt, pp)
		-- a prompt kept instant for E-presses stays at 0; otherwise give the game its hold back
		if not wasMuted then pp.HoldDuration = hold; unmuteHoldReset(pp) end
		unmutePromptHold(bc, ec)
		if ok then return true end
		pcall(function() pp:InputHoldBegin(); pp:InputHoldEnd() end)
		return true
	end
	-- the game's own timing: hold for the full duration, let go if we walk off
	pcall(function() pp:InputHoldBegin() end)
	local t0 = os.clock()
	while os.clock() - t0 < hold + 0.15 and alive() do
		local root = plr.Character and plr.Character:FindFirstChild("HumanoidRootPart")
		local at = pp.Parent and pp.Parent:IsA("Attachment") and pp.Parent.WorldPosition
		if not root or not at or (root.Position - at).Magnitude > (pp:GetAttribute("RRBaseDist") or 6) + 1 then break end
		local h = plr.Character and plr.Character:FindFirstChildOfClass("Humanoid")
		if h and h.MoveDirection.Magnitude > 0.1 then break end   -- player wants to move: let go
		task.wait(0.05)
	end
	pcall(function() pp:InputHoldEnd() end)
	unmutePromptHold(bc, ec)
	return true
end

local bagEvConn
task.spawn(function()
	local inv = rrFolder("Character", 30)
	inv = inv and inv:WaitForChild("Inventory", 30)
	if not inv or not alive() then return end
	restoreCaps()
	bagEvConn = inv.OnClientEvent:Connect(function(kind, node, _, enc)
		if not alive() or kind ~= "container" or typeof(node) ~= "Instance" then return end
		if not (node:GetAttribute("RRDeathBag") and bag.opened[node] and os.clock() - bag.opened[node] < 5) then return end
		if type(enc) ~= "string" then return end
		bag.opened[node] = nil
		restoreCaps()
		pcall(function() inv:FireServer("takeall", node) end)
		bag.done += 1
		bagLog("เปิดกระเป๋า → เอาทั้งหมด")
	end)
end)

task.spawn(function()
	while alive() do
		task.wait(0.15)
		if not e.bagAuto then bag.status = "ปิดอยู่"; continue end
		local folder = workspace:FindFirstChild("RRDeathBags")
		local root = plr.Character and plr.Character:FindFirstChild("HumanoidRootPart")
		local hum = plr.Character and plr.Character:FindFirstChildOfClass("Humanoid")
		if not folder or not root or not hum or hum.Health <= 0 or plr.Character:GetAttribute("RRState") then
			bag.status = folder and "รอ (ตัวละครยังไม่พร้อม)" or "ไม่มีกระเป๋าในแมพนี้"
			continue
		end
		local role = roleOf(plr)
		local near, nearest
		for _, b in ipairs(folder:GetChildren()) do
			if b:IsA("BasePart") and b:GetAttribute("RRDeathBag") then
				local pp = promptFor(b, role)
				local at = pp and pp.Parent and pp.Parent:IsA("Attachment") and pp.Parent.WorldPosition or b.Position
				local d = (at - root.Position).Magnitude
				if not nearest or d < nearest then nearest = d end
				local reach = pp and (pp:GetAttribute("RRBaseDist") or pp.MaxActivationDistance) or 0
				if pp and reach > 0 and d <= reach - 0.3 and (not bag.tried[b] or os.clock() - bag.tried[b] > 2) then
					near = {b = b, pp = pp}
					break
				end
			end
		end
		if near then
			bag.tried[near.b] = os.clock()
			local police = near.pp.Name == "RRBagArrest"
			bag.status = police and "ยึดกระเป๋า" or "เปิดกระเป๋า"
			if not police then bag.opened[near.b] = os.clock() end
			trigger(near.pp, e.bagInstant)
			if police then
				task.wait(0.4)
				if not near.b.Parent then bag.done += 1; bagLog("ยึดกระเป๋าแล้ว") else bagLog("กดยึดแล้ว กระเป๋ายังอยู่ (เกมอาจไม่รับ)") end
			end
		else
			bag.status = nearest and ("กระเป๋าใกล้สุด %dm · เดินเข้าไปใกล้ ~2m แล้วเก็บเอง"):format(nearest * M // 1) or "ไม่มีกระเป๋าตอนนี้"
		end
		for b, t in pairs(bag.tried) do if not b.Parent or os.clock() - t > 30 then bag.tried[b] = nil end end
	end
	if bagEvConn then pcall(function() bagEvConn:Disconnect() end) end
end)

-- ------------------------------------------------------------------ instant / auto steal (loot nodes)
local steal = {status = "-", got = 0, log = {}, tried = {}, patched = {}, lastTry = nil, walk = {skip = {}},
	lastLoot = 0, lastFull = 0, instantFails = 0, holdOnly = false, retryAt = 0, busy = false}
-- If the server stops accepting a 0-second hold (game update), fall back to holding the prompt for its real
-- time (RRHoldTime) and leave the prompt's own hold alone so pressing E works normally again. Retry instant
-- every 5 minutes in case it comes back.
local function useInstant() return e.stealInstant and not steal.holdOnly end
local function checkInstant(t0, name)
	if os.clock() < (steal.checkUntil or 0) then return end   -- fast mode fires every 0.1 s; judge once per window
	steal.checkUntil = os.clock() + 1.5
	task.delay(1.4, function()
		if not alive() or steal.holdOnly then return end
		if steal.lastLoot >= t0 - 0.3 or steal.lastFull >= t0 - 0.3 then steal.instantFails = 0 return end
		steal.instantFails += 1
		if steal.instantFails >= 2 then
			steal.holdOnly = true
			steal.retryAt = os.clock() + 300
			if steal.say then steal.say("เกมไม่รับการกดไว (" .. name .. ") → เปลี่ยนเป็นกดค้างตามเวลาเกมอัตโนมัติ") end
		end
	end)
end
local function stealLog(line)
	table.insert(steal.log, 1, os.date("%H:%M:%S") .. "  " .. line)
	while #steal.log > 6 do table.remove(steal.log) end
end
steal.say = stealLog
local function isGold(node, pp)
	return tostring(node:GetAttribute("Node") or ""):lower():find("gold") ~= nil or pp.ObjectText:lower():find("gold") ~= nil
end
local function wantSteal(node, pp)
	if e.stealWhat == "all" then return true end
	return isGold(node, pp)
end
local function lootPrompts()
	local out = {}
	for _, node in ipairs(CS:GetTagged("RRLootNode")) do
		if node:IsDescendantOf(workspace) and not node:GetAttribute("RRDeathBag") then
			local at = node:FindFirstChild("RRLootPromptAt")
			local pp = at and at:FindFirstChild("RRLootPrompt")
			if pp and pp:IsA("ProximityPrompt") and (pp:GetAttribute("RRHoldTime") or pp.HoldDuration) > 0 then
				out[#out + 1] = {node = node, pp = pp, at = at}
			end
		end
	end
	return out
end
local function unpatchAll()
	for pp, hold in pairs(steal.patched) do
		if pp.Parent then pcall(function() pp.HoldDuration = hold end) end
		unmuteHoldReset(pp)
	end
	steal.patched = {}
end

-- E pressed by the player on a prompt we made instant: judge it like an auto take, so a server that no longer
-- accepts a 0-second hold flips us to real holds after 2 empty presses instead of leaving E dead
local manualConn = _PPS.PromptTriggered:Connect(function(pp)
	if not alive() or steal.patched[pp] == nil or not useInstant() then return end
	steal.lastTry = os.clock()
	checkInstant(steal.lastTry, pp.ObjectText)   -- windowed: our own fireproximityprompt lands here too, counted once
end)
task.spawn(function()
	while alive() do task.wait(1) end
	pcall(function() manualConn:Disconnect() end)
end)
local stealEvConn
task.spawn(function()
	local inv = rrFolder("Character", 30)
	inv = inv and inv:WaitForChild("Inventory", 30)
	if not inv or not alive() then return end
	restoreCaps()
	stealEvConn = inv.OnClientEvent:Connect(function(kind, keys, cash, full)
		if not alive() then return end
		if kind == "loot" then steal.lastLoot = os.clock(); steal.instantFails = 0 end
		if kind == "full" then steal.lastFull = os.clock(); steal.invAtFull = plr:GetAttribute("RRInv") end
		if kind == "loot" and steal.lastTry and os.clock() - steal.lastTry < 2 then
			steal.lastTry = nil
			steal.got += 1
			local n = type(keys) == "table" and #keys or 0
			stealLog(("ขโมยได้ %d ชิ้น%s%s"):format(n, (type(cash) == "number" and cash > 0) and (" + $" .. cash) or "", full and " · กระเป๋าเต็ม" or ""))
		elseif kind == "full" then
			steal.status = "กระเป๋าเต็ม"
			stealLog("กระเป๋าเต็ม")
		end
	end)
end)

task.spawn(function()
	while alive() do
		task.wait(0.15)
		local root = plr.Character and plr.Character:FindFirstChild("HumanoidRootPart")
		local hum = plr.Character and plr.Character:FindFirstChildOfClass("Humanoid")
		if steal.holdOnly and os.clock() > steal.retryAt then
			steal.holdOnly, steal.instantFails = false, 0
			stealLog("ลองกดไวอีกรอบ")
		end
		local list = (e.stealInstant or e.stealAuto) and lootPrompts() or {}
		-- instant: pressing E yourself steals at once (the prompt's hold is cut to 0 on this client only)
		for _, l in ipairs(list) do
			if useInstant() and wantSteal(l.node, l.pp) then
				if steal.patched[l.pp] == nil then steal.patched[l.pp] = l.pp:GetAttribute("RRHoldTime") or l.pp.HoldDuration end
				muteHoldReset(l.pp)
				if l.pp.HoldDuration ~= 0 then l.pp.HoldDuration = 0 end
			elseif steal.patched[l.pp] ~= nil then
				l.pp.HoldDuration = steal.patched[l.pp]
				unmuteHoldReset(l.pp)
				steal.patched[l.pp] = nil
			end
		end
		if not useInstant() and next(steal.patched) then unpatchAll() end

		if not e.stealAuto then
			steal.status = steal.holdOnly and "เกมไม่รับกดไว · กด E ค้างตามปกติ" or e.stealInstant and "Instant เปิด · กด E เองได้เลย" or "ปิดอยู่"
			continue
		end
		if not root or not hum or hum.Health <= 0 or plr.Character:GetAttribute("RRState") then steal.status = "รอ (ตัวละครยังไม่พร้อม)"; continue end
		-- loot prompts carry RRForRole = "Civilian,Criminal": civilians may steal too (the game flags them), police can't
		if roleOf(plr) == "Police" then steal.status = "ตำรวจขโมยไม่ได้"; continue end
		local best, bestD
		for _, l in ipairs(list) do
			if l.pp.Enabled and wantSteal(l.node, l.pp) then
				local d = (l.at.WorldPosition - root.Position).Magnitude
				if not bestD or d < bestD then best, bestD = l, d end
			end
		end
		if not best then steal.status = "ไม่มีของให้ขโมยในแมพตอนนี้"; continue end
		local reach = best.pp:GetAttribute("RRBaseDist") or 6
		if bestD > reach - 0.3 then
			-- The server checks distance (~6 studs), so "far" stealing = walk there by itself.
			-- Only when: toggle on, within the walk range, not in a seat, and the player isn't steering (WASD/arrows).
			local w = steal.walk
			local steering = false
			for _, k in ipairs({"W", "A", "S", "D", "Up", "Down", "Left", "Right", "Space"}) do
				if UIS:IsKeyDown(Enum.KeyCode[k]) then steering = true break end
			end
			local blocked = w.skip[best.node] and os.clock() < w.skip[best.node]
			if e.stealWalk and bestD * M <= e.stealWalkDist and not hum.SeatPart and not steering and not blocked then
				if w.node ~= best.node then w.node, w.since, w.bestD = best.node, os.clock(), bestD end
				if bestD < w.bestD - 0.5 then w.bestD, w.since = bestD, os.clock() end
				if os.clock() - w.since > 2.5 then   -- no progress for 2.5 s: wall / locked door in the way
					w.skip[best.node] = os.clock() + 15
					w.node = nil
					hum:Move(Vector3.zero)
					stealLog(("เดินไป %s ไม่ถึง (ติดอะไรอยู่) ข้ามไป 15 วิ"):format(best.pp.ObjectText))
				else
					hum:MoveTo(best.at.WorldPosition)
					steal.status = ("เดินไปเก็บ %s · %.1fm"):format(best.pp.ObjectText, bestD * M)
				end
			else
				if w.node then w.node = nil end
				steal.status = ("%s ใกล้สุด %.1fm · %s"):format(best.pp.ObjectText, bestD * M,
					e.stealWalk and (steering and "ปล่อยปุ่มเดิน สคริปต์จะเดินไปเอง" or blocked and "เดินไปไม่ถึง รออีกสักพัก" or ("ไกลกว่า %dm"):format(e.stealWalkDist)) or "เดินเข้าไปใกล้ ~1.5m")
			end
			continue
		end
		steal.walk.node = nil
		if e.stealFast and useInstant() then steal.status = "แย่ง " .. best.pp.ObjectText .. " (โหมดไว)"; continue end
		if steal.tried[best.node] and os.clock() - steal.tried[best.node] < 0.8 then continue end
		steal.tried[best.node] = os.clock()
		local inst = useInstant()
		-- bag full: the game answers "full" and keeps nothing -- don't keep re-trying (each hold freezes the
		-- character for a moment = jerky movement). Resume once the inventory changes.
		if steal.invAtFull ~= nil and steal.invAtFull == plr:GetAttribute("RRInv") then
			steal.status = "กระเป๋าเต็ม · หยุดขโมย (ทิ้ง/ขายของก่อน)"
			continue
		end
		steal.invAtFull = nil
		-- a real hold stops the character; only start one while standing still
		if not inst and (hum.MoveDirection.Magnitude > 0.1 or hum.SeatPart) then
			steal.status = "หยุดเดินข้างกอง แล้วจะกดค้างขโมยให้"
			continue
		end
		steal.status = (inst and "ขโมย " or "กดค้างขโมย ") .. best.pp.ObjectText
		steal.lastTry = os.clock()
		if inst then checkInstant(steal.lastTry, best.pp.ObjectText) end
		trigger(best.pp, inst)
		if not inst then steal.lastTry = os.clock() end
		task.delay(1.6, function()
			if steal.lastTry and os.clock() - steal.lastTry >= 1.5 then
				steal.lastTry = nil
				stealLog("กด " .. best.pp.ObjectText .. " แล้ว เกมไม่ให้ของ")
			end
		end)
		for n, t in pairs(steal.tried) do if not n.Parent or os.clock() - t > 30 then steal.tried[n] = nil end end
	end
	if stealEvConn then pcall(function() stealEvConn:Disconnect() end) end
	unpatchAll()
end)
-- fast mode: every frame, for wanted nodes already within reach --
--   * fires the moment the prompt is enabled (no 0.15 s poll, no 0.8 s per-node cooldown)
--   * at RREmptyUntil (server clock) it fires before the "enabled" replication arrives, then retries every
--     0.1 s for 1.5 s -- saves the one-way ping that the server's Enabled=true takes to reach us
--   * multi-level piles (bank gold 3/3) get re-fired right after each success
local fast = {list = {}, scan = 0, last = {}, pre = {}}
local fastConn = RunService.Heartbeat:Connect(function()
	if not alive() or not (e.stealAuto and e.stealFast) or not useInstant() then return end
	local ch = plr.Character
	local root = ch and ch:FindFirstChild("HumanoidRootPart")
	local hum = ch and ch:FindFirstChildOfClass("Humanoid")
	if not root or not hum or hum.Health <= 0 or ch:GetAttribute("RRState") or roleOf(plr) == "Police" then return end
	local clock = os.clock()
	if clock - fast.scan > 1 then
		fast.scan = clock
		table.clear(fast.list)
		for _, l in ipairs(lootPrompts()) do
			if wantSteal(l.node, l.pp) and (l.at.WorldPosition - root.Position).Magnitude < 40 then fast.list[#fast.list + 1] = l end
		end
	end
	local now = workspace:GetServerTimeNow()
	for _, l in ipairs(fast.list) do
		local pp, node = l.pp, l.node
		if pp.Parent and (l.at.WorldPosition - root.Position).Magnitude <= (pp:GetAttribute("RRBaseDist") or 6) - 0.2 then
			local refill = node:GetAttribute("RREmptyUntil")
			local early = not pp.Enabled and type(refill) == "number" and now >= refill - 0.05 and now < refill + 1.5
			if (pp.Enabled or early) and clock - (fast.last[node] or 0) >= 0.1 then
				fast.last[node] = clock
				local was = pp.Enabled
				if early then pp.Enabled = true end
				steal.lastTry = clock
				if not early then checkInstant(clock, pp.ObjectText) end
				trigger(pp, true)
				if early and pp.Enabled and not was then pp.Enabled = false end
			end
		end
	end
end)
task.spawn(function()
	while alive() do task.wait(1) end
	pcall(function() fastConn:Disconnect() end)
end)
DBG.steal, DBG.bag = steal, bag

-- ------------------------------------------------------------------ fast car exit (skip the door wait)
local car = {busy = false, last = "-"}
pcall(function()
	local f = rrFolder("Cars", 10)
	car.data = require(f:WaitForChild("CarData"))
	car.spots = require(f:WaitForChild("CarSpots"))
	car.kmh = require(f:WaitForChild("CarPhysics")).KMH or 1
	car.action = f:WaitForChild("CarAction")
end)
restoreCaps()
local function fastExit(model)
	if car.busy or not car.action then return end
	local ch = plr.Character
	local hum = ch and ch:FindFirstChildOfClass("Humanoid")
	local hrp = ch and ch:FindFirstChild("HumanoidRootPart")
	if not (hum and hrp and hum.SeatPart and hum.SeatPart.Name == "DriverSeat" and hum.SeatPart:IsDescendantOf(model)) then return end
	local data = car.data and car.data[model:GetAttribute("CarKey") or ""]
	local chassis = model:FindFirstChild("Chassis")
	local speed = chassis and (chassis.AssemblyLinearVelocity * Vector3.new(1, 0, 1)).Magnitude or 0
	if not data or speed > 30 * car.kmh then return end   -- fast: the game already jumps out at once
	car.busy = true
	local pivot = model:GetPivot()
	local spot
	pcall(function()
		local hrpSpot = data.DriverHRP
		spot = pivot:ToObjectSpace(car.spots.beside(model, data, hrpSpot, hrpSpot.Z, ch, hum.HipHeight + hrp.Size.Y / 2))
	end)
	restoreCaps()
	local t0 = os.clock()
	pcall(function()
		car.action:FireServer("door", model, true)
		car.action:FireServer("exit", model)
	end)
	while hum.SeatPart and os.clock() - t0 < 1 do RunService.Heartbeat:Wait() end
	if hum.SeatPart then
		car.last = "เกมไม่ให้ลงทันที (ใช้แบบปกติ)"
	else
		car.last = ("ลงรถใน %.2f วิ"):format(os.clock() - t0)
		if spot then
			local t1 = os.clock()
			while os.clock() - t1 < 0.15 do
				hrp.CFrame = (model.Parent and model:GetPivot() or pivot) * spot
				RunService.Heartbeat:Wait()
			end
		end
	end
	car.busy = false
end
local exitConn = game:GetService("ProximityPromptService").PromptTriggered:Connect(function(pp)
	if not alive() or not e.fastExit or pp.Name ~= "RRGetOut" then return end
	local at = pp.Parent
	local chassis = at and at.Name == "PromptAttachment" and at.Parent
	local model = chassis and chassis.Name == "Chassis" and chassis.Parent
	if model and model:IsA("Model") then task.spawn(fastExit, model) end
end)
task.spawn(function()
	while alive() do task.wait(1) end
	pcall(function() exitConn:Disconnect() end)
end)
DBG.car = car

-- ------------------------------------------------------------------ no friendly fire (our shots skip party mates)
-- One __namecall hook per client, installed once and kept across reloads; each load swaps in its own filter.
local ff = {blocked = 0}
local function partyMateOf(inst)
	if typeof(inst) ~= "Instance" then return nil end
	for _, p in ipairs(Players:GetPlayers()) do
		if p ~= plr and p.Character and inst:IsDescendantOf(p.Character) and teamOf(p) then return p end
	end
	return nil
end
local function carHasMate(hit)
	if type(hit) ~= "table" or typeof(hit[1]) ~= "Instance" then return false end
	for _, p in ipairs(Players:GetPlayers()) do
		local hum = p ~= plr and p.Character and p.Character:FindFirstChildOfClass("Humanoid")
		if hum and hum.SeatPart and hum.SeatPart:IsDescendantOf(hit[1]) and teamOf(p) then return true end
	end
	return false
end
-- Blanking the hit instance alone isn't enough (seen live: the mate still took damage) -- the server checks the
-- pellet's end point too. A pellet that hit a mate is cut short 3 studs before the mate and reported as a miss.
local function shortOf(origin, pos)
	if typeof(origin) ~= "Vector3" or typeof(pos) ~= "Vector3" then return pos end
	local d = pos - origin
	if d.Magnitude < 0.01 then return pos end
	return origin + d.Unit * math.max(d.Magnitude - 3, 0.5)
end
local function shootFilter(args)
	if not e.noFriendlyFire then return false end
	local origin = args[2]
	local changed = false
	if type(args[3]) == "table" then
		local poss, insts, cars = args[3], args[4], args[5]
		for i in pairs(poss) do
			local inst = type(insts) == "table" and insts[i]
			if partyMateOf(inst) or (type(cars) == "table" and carHasMate(cars[i])) then
				poss[i] = shortOf(origin, poss[i])
				if type(insts) == "table" then insts[i] = false end
				if type(cars) == "table" then cars[i] = false end
				changed = true
			end
		end
	elseif partyMateOf(args[4]) or carHasMate(args[5]) then
		args[3] = shortOf(origin, args[3])
		args[4], args[5] = nil, nil
		changed = true
	end
	if changed then ff.blocked += 1 end
	return changed
end
-- Punches carry no target ("punch", comboIndex); the server hits whoever is in front within reach (Fists 5.2 studs).
-- Drop the punch when the closest person in front of us is a party mate.
getgenv().__RRShootFilterGen = G
local function punchHitsMate()
	local root = plr.Character and plr.Character:FindFirstChild("HumanoidRootPart")
	if not root then return false end
	local look = root.CFrame.LookVector * Vector3.new(1, 0, 1)
	look = look.Magnitude > 0 and look.Unit or Vector3.new(0, 0, -1)
	local best, bestD
	for _, p in ipairs(Players:GetPlayers()) do
		local r = p ~= plr and p.Character and p.Character:FindFirstChild("HumanoidRootPart")
		if r then
			local off = r.Position - root.Position
			local flat = off * Vector3.new(1, 0, 1)
			if off.Magnitude <= 7.5 and math.abs(off.Y) < 5 and (flat.Magnitude < 1 or flat.Unit:Dot(look) > 0.2) then
				if not bestD or off.Magnitude < bestD then best, bestD = p, off.Magnitude end
			end
		end
	end
	return best ~= nil and partyMateOf(best.Character) ~= nil
end
getgenv().__RRShootFilter = function(args)
	if args[1] == "punch" then
		if e.noFriendlyFire and punchHitsMate() then ff.blocked += 1; return "drop" end
		return false
	end
	return shootFilter(args)
end
if not getgenv().__RRShootHook2 and hookmetamethod and getnamecallmethod then
	local Combat = rrFolder("Weapons", 10)
	Combat = Combat and Combat:WaitForChild("Combat", 10)
	if Combat then
		local old
		old = hookmetamethod(game, "__namecall", function(self, ...)
			if self == Combat and getnamecallmethod() == "FireServer" then
				local filter = getgenv().__RRShootFilter
				local kind = select(1, ...)
				if filter and (kind == "shoot" or kind == "punch") then
					local n = select("#", ...)
					local args = {...}
					local ok, res = pcall(filter, args)
					if ok and res == "drop" then return nil end
					if ok and res then return old(self, table.unpack(args, 1, math.max(n, 5))) end
				end
			end
			return old(self, ...)
		end)
		getgenv().__RRShootHook2 = true
		-- an older build's hook (v1) only knows "shoot" and calls the same filter -- harmless alongside this one
	end
end
task.spawn(function()
	while alive() do task.wait(1) end
	if getgenv().__RRShootFilterGen == G then getgenv().__RRShootFilter = nil end
end)
DBG.ff = ff

-- ------------------------------------------------------------------ deal cash pickup (after selling)
-- Selling to a trader ends with "Deal done - take your cash from the table": the money sits in a "Cash Pile"
-- (…MoneyExchange.CashPile / RRMarkers.CashPile) whose RRLootPrompt ("Take Cash", hold 0.75 s, reach 6 studs)
-- carries RRPileCash = cash left. Every take pays 10.000$ (Inventory event ("sold", 10000, -1)).
-- Fire it every 0.12 s while RRPileCash > 0. Out of reach, it tries a remote take once every 3 s and
-- remembers whether the server accepted it (pickup.remote = true / false).
local pickup = {got = 0, status = "-", last = 0, scan = 0, list = {}, remote = getgenv().__RRPileRemote, remoteAt = 0, busy = false,
	noPay = setmetatable({}, {__mode = "k"})}   -- pile -> os.clock() until which it is skipped (server paid nothing)
-- The city map has hundreds of thousands of parts: never walk it on a frame. One sliced scan in the background
-- (yields every 2000 instances), repeated every 90 s, plus DescendantAdded for piles that appear later.
local pileSet = {}
local function notePile(pp)
	if pp:IsA("ProximityPrompt") and pp.Name == "RRLootPrompt" and pp:GetAttribute("RRPileCash") ~= nil then pileSet[pp] = true end
end
local function pileList()
	local out = {}
	for pp in pairs(pileSet) do
		if pp.Parent then out[#out + 1] = pp else pileSet[pp] = nil end
	end
	return out
end
task.spawn(function()
	local map = workspace:WaitForChild("LootyMap", 60)
	if not map or not alive() then return end
	local addConn = map.DescendantAdded:Connect(function(d)
		if d.Name == "RRLootPrompt" then task.defer(function() if d.Parent then notePile(d) end end) end
	end)
	while alive() do
		-- breadth-first walk with GetChildren (a single GetDescendants on this map stalls the client)
		local queue, head, seen = {map}, 1, 0
		while head <= #queue and alive() do
			local inst = queue[head]
			queue[head] = false
			head += 1
			for _, c in ipairs(inst:GetChildren()) do
				if c.Name == "RRLootPrompt" then notePile(c) end
				if not c:IsA("BasePart") or #c:GetChildren() > 0 then queue[#queue + 1] = c end
				seen += 1
				if seen % 2000 == 0 then task.wait() end
			end
		end
		queue = nil
		for _ = 1, 90 do if not alive() then break end task.wait(1) end
	end
	pcall(function() addConn:Disconnect() end)
end)
local function cashSpace()
	local stack = 25000
	pcall(function() stack = require(rrFolder("Character").Loot).CASH_STACK or stack end)
	local space, slots = 0, 0
	for item in ((plr:GetAttribute("RRInv") or "") .. ","):gmatch("([^,]*),") do
		slots += 1
		if item == "" then
			space += stack
		elseif item:find("^cash_1") then
			space += math.max(stack - (tonumber(item:match("%*(%d+)")) or stack), 0)
		end
	end
	return space
end
pickup.cashSpace = cashSpace
local function ppPos(pp)
	local at = pp.Parent
	return at and (at:IsA("Attachment") and at.WorldPosition or at:IsA("BasePart") and at.Position) or nil
end
local function takePile(pp)
	if useInstant() then
		trigger(pp, true)
	elseif not pickup.busy then
		pickup.busy = true
		task.spawn(function() trigger(pp, false); pickup.busy = false end)
	end
end
local pickupConn = RunService.Heartbeat:Connect(function()
	if not alive() or not e.pickupCash then return end
	local ch = plr.Character
	local root = ch and ch:FindFirstChild("HumanoidRootPart")
	local hum = ch and ch:FindFirstChildOfClass("Humanoid")
	if not root or not hum or hum.Health <= 0 or ch:GetAttribute("RRState") then return end
	local clock = os.clock()
	if clock - pickup.scan > 5 or #pickup.list == 0 and clock - pickup.scan > 2 then
		pickup.scan = clock
		pickup.list = pileList()
	end
	local best, bestD
	for _, pp in ipairs(pickup.list) do
		local cash = tonumber(pp:GetAttribute("RRPileCash")) or 0
		local pos = pp.Parent and pp.Enabled and cash > 0 and (pickup.noPay[pp] or 0) < clock and ppPos(pp)
		if pos then
			local d = (pos - root.Position).Magnitude
			if not bestD or d < bestD then best, bestD = pp, d end
		end
	end
	if not best then
		pickup.status = "ไม่มีเงินรอเก็บ"
		return
	end
	local cash = tonumber(best:GetAttribute("RRPileCash")) or 0
	local reach = (best:GetAttribute("RRBaseDist") or 6) - 0.2
	local far = bestD > reach
	-- carry limit: cash sits in inventory slots as cash_1*n stacks of Loot CASH_STACK (25.000$); one take = 10.000$
	local space = cashSpace()
	if space < 10000 or clock < (pickup.fullUntil or 0) then
		pickup.status = ("กระเป๋าเต็ม (ใส่เงินได้อีก $%s) · หยุดโกย · เหลือบนโต๊ะ $%s"):format(fmtMoney(math.max(space, 0)), fmtMoney(cash))
		return
	end
	-- the cash pile keeps its own instant check (gold may need a real hold while this pile doesn't)
	if pickup.holdOnly and clock > pickup.retryAt then pickup.holdOnly, pickup.fails = false, 0 end
	local inst = e.stealInstant and not pickup.holdOnly
	-- any pile on a table is tried. One that pays nothing for 2.5 s (someone else's deal) is skipped for 5 min,
	-- so the holster/re-draw jerk of a dead take happens once per pile, not forever
	local ours = clock - (pickup.dealAt or -1e9) <= 900 or clock - (pickup.soldAt or -1e9) <= 60
	if (not far or (pickup.remote and bestD * M <= 60)) and inst then
		-- burst: one take per 10.000$ left (max 5) every 0.1 s; whatever the server pays, the pile attribute
		-- drops and the next burst re-sizes itself
		pickup.status = ("กำลังโกย%s%s · เหลือบนโต๊ะ $%s"):format(far and "จากไกล" or "", ours and "" or " (ลองกองนี้)", fmtMoney(cash))
		-- measured: the server pays one 10.000$ take every ~0.73 s however many are sent; one take every 0.4 s
		-- never leaves a gap
		if clock - pickup.last >= 0.4 then
			pickup.last = clock
			if pickup.firePile ~= best or (pickup.soldAt or 0) >= (pickup.firstFire or 0) then
				pickup.firePile, pickup.firstFire = best, clock
			end
			if clock - pickup.firstFire > 2.5 then
				pickup.noPay[best], pickup.firePile, pickup.firstFire = clock + 300, nil, nil
				pickup.skipped = (pickup.skipped or 0) + 1
				return
			end
			local was = best.MaxActivationDistance
			if far then best.MaxActivationDistance = math.huge end
			trigger(best, true)
			if far then best.MaxActivationDistance = was end
			if clock - (pickup.judgeAt or 0) > 1.2 then
				pickup.judgeAt = clock
				local pp, before = best, cash
				task.delay(1, function()
					if not alive() then return end
					local after = tonumber(pp:GetAttribute("RRPileCash")) or before
					if after < before or after == 0 then pickup.fails = 0 return end
					if clock < (pickup.fullUntil or 0) then return end
					pickup.fails = (pickup.fails or 0) + 1
					if pickup.fails >= 2 and not far then
						pickup.holdOnly, pickup.retryAt = true, os.clock() + 300
					end
				end)
			end
		end
	elseif not far then
		pickup.status = ("กำลังเก็บ (กดค้างตามเกม)%s · เหลือบนโต๊ะ $%s"):format(ours and "" or " (ลองกองนี้)", fmtMoney(cash))
		if clock - pickup.last >= 0.85 and not pickup.busy then
			pickup.last = clock
			if pickup.firePile ~= best or (pickup.soldAt or 0) >= (pickup.firstFire or 0) then
				pickup.firePile, pickup.firstFire = best, clock
			end
			if clock - pickup.firstFire > 4 then
				pickup.noPay[best], pickup.firePile, pickup.firstFire = clock + 300, nil, nil
				pickup.skipped = (pickup.skipped or 0) + 1
				return
			end
			pickup.busy = true
			task.spawn(function() trigger(best, false); pickup.busy = false end)
		end
	elseif bestD * M <= 60 and pickup.remote == nil and ours then   -- judge remote reach only on a pile that is surely ours
		pickup.status = ("เงินบนโต๊ะ $%s · ห่าง %dm · ลองเก็บจากไกล"):format(fmtMoney(cash), bestD * M // 1)
		if clock - pickup.remoteAt >= 3 then
			pickup.remoteAt = clock
			local probeAt = clock
			local before = cash
			local pp = best
			local was = pp.MaxActivationDistance
			pp.MaxActivationDistance = math.huge
			trigger(pp, true)
			pp.MaxActivationDistance = was
			task.delay(1.2, function()
				if pickup.remote == nil then
					-- judge by the payout event: the pile itself keeps growing while a sale is still running
					pickup.remote = (pickup.soldAt or 0) >= probeAt
					getgenv().__RRPileRemote = pickup.remote   -- survives reloads (not teleports)
				end
			end)
		end
	else
		pickup.status = ("เงินบนโต๊ะ $%s · ห่าง %dm · เดินเข้าไปใกล้ ~1.5m"):format(fmtMoney(cash), bestD * M // 1)
	end
end)
task.spawn(function()
	local inv = rrFolder("Character", 30)
	inv = inv and inv:WaitForChild("Inventory", 30)
	if not inv or not alive() then return end
	restoreCaps()
	local c = inv.OnClientEvent:Connect(function(kind, a2, a3)
		if alive() and kind == "sold" and a3 == -1 and type(a2) == "number" then pickup.got += a2; pickup.soldAt = os.clock() end
		if alive() and kind == "sold" and a3 ~= -1 then pickup.dealAt = os.clock(); table.clear(pickup.noPay) end
		if alive() and kind == "full" then pickup.fullUntil = os.clock() + 3 end
	end)
	while alive() do task.wait(1) end
	pcall(function() c:Disconnect() end)
	pcall(function() pickupConn:Disconnect() end)
end)
DBG.pickup = pickup

-- ------------------------------------------------------------------ money desk (launder dirty cash)
-- Home place only. ReplicatedStorage.LS_Home remote: "desk_load" (dirty cash -> desk), ("desk_start", bool),
-- "desk_transfer" (cleaned -> bank), ("desk_take", n). Player attr LSDesk = JSON {d = dirty in desk, c = cleaned,
-- on = running, t = os.time when the current run started}; rate = DESK_RATE * (1 + modBonus) per second.
local launder = {status = "-", log = {}, sent = {}, remoteOk = nil}
local function launderLog(line)
	table.insert(launder.log, 1, os.date("%H:%M:%S") .. "  " .. line)
	while #launder.log > 6 do table.remove(launder.log) end
end
local HS = game:GetService("HttpService")
local HomeData, LSHome
pcall(function()
	LSHome = RS:FindFirstChild("LS_Home")
	local hd = RS:FindFirstChild("LS_HomeData")
	HomeData = hd and require(hd)
end)
restoreCaps()
local function deskState()
	local ok, t = pcall(HS.JSONDecode, HS, plr:GetAttribute("LSDesk") or "")
	t = ok and type(t) == "table" and t or {}
	local tiers = HomeData and HomeData.TIERS or {}
	local tier = tiers[math.clamp(plr:GetAttribute("LSTier") or 1, 1, math.max(#tiers, 1))] or {}
	local rate = 60
	pcall(function() rate = HomeData.DESK_RATE * (1 + HomeData.modBonus(plr:GetAttribute("LSMods"), tier.slots)) end)
	rate *= tonumber(plr:GetAttribute("RRWashMul")) or 1   -- wash multiplier added in the 2026-12-08 update
	local d, c, on = tonumber(t.d) or 0, tonumber(t.c) or 0, t.on == true
	if on and d > 0 then
		local done = math.clamp(math.floor((os.time() - (tonumber(t.t) or os.time())) * rate), 0, d)
		d, c = d - done, c + done
	end
	return {dirty = d, clean = c, running = on and d > 0, rate = rate, cap = tier.desk or 0, raw = plr:GetAttribute("LSDesk")}
end
launder.deskState = deskState
local function deskSend(...)
	if not LSHome then return false end
	restoreCaps()
	return pcall(LSHome.FireServer, LSHome, ...)
end
launder.send = deskSend
-- did the server act on it? (LSDesk / cash attributes change within 2 s)
local function watchResult(what, before)
	task.delay(2, function()
		local changed = plr:GetAttribute("LSDesk") ~= before.raw or (plr:GetAttribute("RRDirtyCash") or 0) ~= before.pocket
			or (plr:GetAttribute("RRCash") or 0) ~= before.bank
		if changed then
			launder.remoteOk = true
		elseif launder.remoteOk == nil then
			launder.remoteOk = false
			launderLog(what .. " แล้วเกมไม่ตอบ · อาจต้องยืนใกล้โต๊ะฟอกเงิน")
		end
	end)
end
local function snapshot()
	return {raw = plr:GetAttribute("LSDesk"), pocket = plr:GetAttribute("RRDirtyCash") or 0, bank = plr:GetAttribute("RRCash") or 0}
end
function launder.step(manual)
	if not LSHome then launder.status = "โต๊ะฟอกเงินอยู่ที่บ้าน (Looty Sands) · ในเมืองใช้ไม่ได้"; return end
	local st = deskState()
	local pocket = plr:GetAttribute("RRDirtyCash") or 0
	local now = os.clock()
	local function can(key, gap) if now - (launder.sent[key] or 0) < gap then return false end launder.sent[key] = now return true end
	if pocket > 0 and st.dirty + st.clean < st.cap and can("load", 5) then
		local snap = snapshot()
		if deskSend("desk_load") then launderLog(("ใส่เงินสกปรก $%s เข้าโต๊ะ"):format(fmtMoney(pocket))) watchResult("ใส่เงิน", snap) end
		return
	end
	if st.dirty > 0 and not st.running and can("start", 5) then
		local snap = snapshot()
		if deskSend("desk_start", true) then launderLog("เริ่มฟอกเงิน") watchResult("เริ่มฟอก", snap) end
		return
	end
	if (e.launderTransfer or manual) and st.clean > 0 and (not st.running or manual or st.clean >= 50000) and can("transfer", 8) then
		local snap = snapshot()
		if deskSend("desk_transfer") then launderLog(("โอนเงินสะอาด $%s เข้าธนาคาร"):format(fmtMoney(st.clean))) watchResult("โอนเงิน", snap) end
	end
end
task.spawn(function()
	while alive() do
		local ok, err = pcall(function()
			local st = deskState()
			local pocket = plr:GetAttribute("RRDirtyCash") or 0
			local left = st.running and math.ceil(st.dirty / math.max(st.rate, 1)) or 0
			launder.status = ("ในโต๊ะ $%s · สะอาดรอโอน $%s\nเงินสกปรกในตัว $%s · ความเร็ว $%d/วิ%s"):format(
				fmtMoney(st.dirty), fmtMoney(st.clean), fmtMoney(pocket), st.rate // 1,
				st.running and ("\nกำลังฟอก · เสร็จใน %02d:%02d:%02d"):format(left // 3600, left // 60 % 60, left % 60)
					or (st.dirty > 0 and "\nหยุดอยู่" or ""))
			if not LSHome then launder.status = "โต๊ะฟอกเงินอยู่ที่บ้าน (Looty Sands) · ในเมืองใช้ไม่ได้" end
			if e.launderAuto then launder.step(false) end
		end)
		if not ok then launder.status = "error: " .. tostring(err) end
		task.wait(2)
	end
end)
DBG.launder = launder

-- ------------------------------------------------------------------ noclip (client-side collision off, own character only)
local noclip = {on = false, saved = {}}
local function noclipRestore()
	for part, was in pairs(noclip.saved) do
		if part.Parent then pcall(function() part.CanCollide = was end) end
	end
	noclip.saved = {}
end
local noclipConn = RunService.Stepped:Connect(function()
	if not alive() then return end
	if not noclip.on then
		if next(noclip.saved) then noclipRestore() end
		return
	end
	local ch = plr.Character
	if not ch then return end
	for _, part in ipairs(ch:GetDescendants()) do
		if part:IsA("BasePart") and part.CanCollide then
			if noclip.saved[part] == nil then noclip.saved[part] = true end
			part.CanCollide = false
		end
	end
end)
task.spawn(function()
	while alive() do task.wait(1) end
	pcall(function() noclipConn:Disconnect() end)
	noclipRestore()
end)

-- ------------------------------------------------------------------ auto vest swap
-- bag entries carry what is left of a used vest: "vest1_m1*7"; no suffix = never worn (full)
local VEST_IDS = {"vest1_m1", "vest2_m1", "vest3_m1", "vest4_m1", "vest5_m1"}
local VestLoot
pcall(function() VestLoot = require(rrFolder("Character").Loot) end)
local InvRemote = rrFolder("Character", 60):WaitForChild("Inventory", 30)
local vest = {swaps = 0, misses = 0, outWarned = false, log = {}}
local function vestItem(id) local it = VestLoot and VestLoot.ITEMS[id] return it and it.kind == "vest" and it or nil end
local function vestShort(id) local it = vestItem(id) return it and (it.name:gsub(" Body Armor", "")) or tostring(id) end
local function bagVests()
	local list, i = {}, 0
	for entry in (tostring(plr:GetAttribute("RRInv") or "") .. ","):gmatch("([^,]*),") do
		i += 1
		local id, n = entry:match("^([^%*]+)%*?(%d*)$")
		local it = id and vestItem(id)
		if it then
			-- since the 2026-12-08 update the suffix packs wear too: armorLeft + 1000 * timesWorn (3 = BROKEN)
			local packed = tonumber(n)
			local armor = packed and packed % 1000 or it.armor
			local wear = packed and math.clamp(packed // 1000, 0, 3) or 0
			list[#list + 1] = {slot = i, id = id, armor = armor, max = it.armor, wear = wear,
				eff = armor / (1 - (it.resist or 0)), price = it.price or 0}
		end
	end
	return list
end
local function wornVest()
	local w = plr:GetAttribute("RREq_vest")
	if type(w) ~= "string" or w == "" then return nil, 0, 0 end
	return w, plr:GetAttribute("RRArmor") or 0, plr:GetAttribute("RRArmorMax") or 0
end
local function usable(v) return not e.vestDeny[v.id] and (v.wear or 0) < 3 and v.armor > v.max * e.vestAt / 100 end
local function pickVest(cur)
	local best
	for _, v in ipairs(bagVests()) do
		if usable(v) and v.armor > cur then
			local better
			if not best then better = true
			elseif e.vestPick == "cheap" then better = v.price < best.price or (v.price == best.price and v.armor > best.armor)
			elseif e.vestPick == "worn" then better = v.armor < best.armor or (v.armor == best.armor and v.price < best.price)
			else better = v.eff > best.eff end
			if better then best = v end
		end
	end
	return best
end
-- a swap is "pending" from FireServer until the server answers (RREq_vest / RRInv change, ~1 ping). Not RRArmor:
-- a hit landing meanwhile would look like an answer and re-fire the same slot, which now holds the worn-out vest.
-- No answer in time -> fire again (re-picked from the current bag); after 6 misses back off 2 s.
local function vestStamp()
	return tostring(plr:GetAttribute("RREq_vest")) .. "|" .. tostring(plr:GetAttribute("RRArmorMax")) .. "|" .. tostring(plr:GetAttribute("RRInv"))
end
-- Looty Sands is the home base: vests get taken off to repair there, so never swap/wear anything at home
local AT_HOME = game.PlaceId == 106029229464386
local function vestCheck()
	if AT_HOME or not InvRemote or not alive() or not (e.vestAuto or e.vestWearEmpty) then return end
	local now = os.clock()
	if now < (vest.backoff or 0) then return end
	if vest.pending then
		if vestStamp() ~= vest.pending.stamp then
			vest.lastMs = (now - vest.pending.at) * 1000 // 1
			vest.pending = nil
			vest.misses = 0
		elseif now - vest.pending.at < math.max(0.45, plr:GetNetworkPing() * 2 + 0.15) then
			return
		else
			vest.pending = nil
			vest.misses = (vest.misses or 0) + 1
			if vest.misses >= 6 then
				vest.misses = 0
				vest.backoff = now + 2
				local h = plr.Character and plr.Character:FindFirstChildOfClass("Humanoid")
				table.insert(vest.log, 1, os.date("%H:%M:%S") .. (h and h.SeatPart and " ในรถ: เกมไม่ยอมให้ใส่ 6 ครั้ง รอ 2 วิ" or " เกมไม่ยอมให้ใส่ 6 ครั้ง (ล้ม/ตาย?) รอ 2 วิ"))
				if #vest.log > 6 then table.remove(vest.log) end
				return
			end
		end
	end
	local hum = plr.Character and plr.Character:FindFirstChildOfClass("Humanoid")
	if not hum or hum.Health <= 0 then return end
	local worn, cur, max = wornVest()
	local need
	if worn then need = e.vestAuto and max > 0 and cur <= max * e.vestAt / 100 else need = e.vestWearEmpty end
	if not need then return end
	local v = pickVest(worn and cur or 0)
	if not v then
		if e.vestOutAlert and not vest.outWarned then
			vest.outWarned = true
			toast("vestout", "เกราะในกระเป๋าหมดแล้ว", worn and ("ที่ใส่อยู่เหลือ %d/%d"):format(cur // 1, max) or "ไม่ได้ใส่เกราะอยู่", COLORS.Criminal, 6)
		end
		return
	end
	vest.outWarned = false
	vest.pending = {at = now, stamp = vestStamp()}
	InvRemote:FireServer("equip", v.slot)
	if (vest.misses or 0) > 0 then return end
	vest.swaps += 1
	local line = worn and ("%s %s %d → %s %d"):format(os.date("%H:%M:%S"), vestShort(worn), cur // 1, vestShort(v.id), v.armor)
		or ("%s ใส่ %s %d (ไม่ได้ใส่อยู่)"):format(os.date("%H:%M:%S"), vestShort(v.id), v.armor)
	if hum.SeatPart then line ..= " (ในรถ)" end
	table.insert(vest.log, 1, line)
	if #vest.log > 6 then table.remove(vest.log) end
	toast("vestswap", "สลับเกราะแล้ว", line:sub(10), COLORS.Party, 3)
end
local function vestStatus()
	local worn, cur, max = wornVest()
	local list, ok, sum = bagVests(), 0, 0
	for _, v in ipairs(list) do if usable(v) then ok += 1; sum += v.armor end end
	return ("ใส่อยู่: %s\nในกระเป๋า: %d ตัว · ใช้ได้ %d ตัว (รวม %d)\nสลับไปแล้ว %d ครั้ง · เซิร์ฟใส่ให้ใน %s · ping %dms%s"):format(
		worn and ("%s %d/%d"):format(vestShort(worn), cur // 1, max) or "ไม่ได้ใส่",
		#list, ok, sum, vest.swaps, vest.lastMs and (vest.lastMs .. "ms") or "-", plr:GetNetworkPing() * 1000 // 1, AT_HOME and " · พักที่บ้าน (Looty Sands) ไม่สลับ/ไม่ใส่ให้" or e.vestAuto and "" or " · สลับตอนใกล้พังปิดอยู่")
end
DBG.vest = {state = vest, bag = bagVests, pick = pickVest, status = vestStatus}

-- ------------------------------------------------------------------ armor numbers on bag vests (the game only labels the worn one)
-- Bag cells sit on a 6-wide grid of 76px steps, so a cell's offset gives its RRInv slot.
task.spawn(function()
	local tags, items = {}, nil
	local function newLabel(cell, name, anchor, pos, size)
		local t = Instance.new("TextLabel")
		t.Name = name
		t.BackgroundTransparency = 1
		t.AnchorPoint = anchor
		t.Position = pos
		t.Size = UDim2.fromOffset(70, size + 2)
		t.Font = Enum.Font.GothamBold
		t.TextSize = size
		t.TextStrokeTransparency = 0.3
		t.TextXAlignment = anchor.X == 1 and Enum.TextXAlignment.Right or Enum.TextXAlignment.Left
		t.ZIndex = 25
		t.Parent = cell
		tags[t] = true
		return t
	end
	while alive() do
		if not (items and items.Parent) then
			local g = plr.PlayerGui:FindFirstChild("RRInventory")
			items = g and g:FindFirstChild("InventoryItems", true)
		end
		if items then
			local bySlot = {}
			for _, v in ipairs(bagVests()) do bySlot[v.slot] = v end
			for _, cell in ipairs(items:GetChildren()) do
				if cell.Name == "KeyboardMouseInventoryCellsItem" then
					local slot = math.floor(cell.Position.Y.Offset / 76 + 0.5) * 6 + math.floor(cell.Position.X.Offset / 76 + 0.5) + 1
					local v = bySlot[slot]
					local num, wear = cell:FindFirstChild("RRVestNum"), cell:FindFirstChild("RRVestWear")
					if v then
						num = num or newLabel(cell, "RRVestNum", Vector2.new(1, 1), UDim2.new(1, -5, 1, -3), 16)
						wear = wear or newLabel(cell, "RRVestWear", Vector2.new(0, 0), UDim2.fromOffset(5, 3), 12)
						local frac = v.max > 0 and v.armor / v.max or 0
						num.Text = v.wear >= 3 and "BROKEN" or tostring(v.armor)
						num.TextColor3 = v.wear >= 3 and Color3.fromRGB(255, 80, 80)
							or frac >= 0.99 and Color3.fromRGB(255, 255, 255)
							or frac > 0.4 and Color3.fromRGB(255, 210, 90)
							or Color3.fromRGB(255, 110, 90)
						wear.Text = v.wear > 0 and v.wear < 3 and ("สึก %d/3"):format(v.wear) or ""
						wear.TextColor3 = Color3.fromRGB(255, 170, 70)
					else
						if num then tags[num] = nil; num:Destroy() end
						if wear then tags[wear] = nil; wear:Destroy() end
					end
				end
			end
		end
		task.wait(0.4)
	end
	for t in pairs(tags) do pcall(t.Destroy, t) end
end)

-- vest panel: left edge, sitting right on top of the gold panel
local vestHud = goldHud:Clone()
for _, c in ipairs(vestHud:GetChildren()) do if c:IsA("Frame") then c.BackgroundColor3 = Color3.fromRGB(90, 170, 255) end end
vestHud.Position = UDim2.new(0, 12, 0, 330)
vestHud.Visible = false
vestHud.Parent = screen
local function pctColor(p) return p > 0.6 and "#7CE38B" or p > 0.3 and "#FFD24A" or "#FF5A5A" end
local function refreshVestHud()
	if not alive() then return end
	local list = bagVests()
	local worn, cur, max = wornVest()
	vestHud.Visible = e.vestHud and e.vestAuto and (worn ~= nil or #list > 0)
	if not vestHud.Visible then return end
	local byId, okN, okSum, dead = {}, 0, 0, 0
	for _, v in ipairs(list) do
		if usable(v) then okN += 1; okSum += v.armor; byId[v.id] = (byId[v.id] or 0) + 1 else dead += 1 end
	end
	local parts = {}
	for i = #VEST_IDS, 1, -1 do
		local id = VEST_IDS[i]
		if byId[id] then parts[#parts + 1] = ("%s ×%d"):format(vestShort(id), byId[id]) end
	end
	local lines = {
		worn and ('<b>เกราะ</b>  %s <font color="%s">%d/%d</font>%s'):format(vestShort(worn), pctColor(max > 0 and cur / max or 0), cur // 1, max,
			(tonumber(plr:GetAttribute("RRWear_v")) or 0) > 0 and ('  <font color="#FFD24A">สึก %d/3</font>'):format(plr:GetAttribute("RRWear_v")) or "")
			or '<b>เกราะ</b>  <font color="#FF5A5A">ไม่ได้ใส่</font>',
		okN > 0 and ('สำรอง <font color="%s"><b>%d ตัว</b></font>  (รวม %d)'):format(okN <= 2 and "#FF5A5A" or okN <= 5 and "#FFD24A" or "#7CE38B", okN, okSum)
			or '<font color="#FF5A5A"><b>สำรองหมดแล้ว</b></font>',
	}
	if #parts > 0 then lines[#lines + 1] = '<font color="#B8B8C0">' .. table.concat(parts, " · ") .. "</font>" end
	if dead > 0 then lines[#lines + 1] = ('<font color="#7A7A85">ช้ำ/หมด %d ตัว</font>'):format(dead) end
	if AT_HOME then lines[#lines + 1] = '<font color="#FFD24A">ที่บ้าน: หยุดสลับ (ซ่อมได้)</font>' end
	vestHud.Text = table.concat(lines, "\n")
end
DBG.vest.hud = vestHud

-- left stack: the game's city minimap + party list (which slides under the minimap) come first, then vest, then gold
local function shownOnScreen(g, stop)
	while g and g ~= stop do
		if g:IsA("GuiObject") and not g.Visible then return false end
		g = g.Parent
	end
	return true
end
local function gameLeftBottom()
	local pg = plr:FindFirstChildOfClass("PlayerGui")
	if not pg then return 0 end
	local bottom = 0
	local mm = pg:FindFirstChild("RRCityMinimap")
	local btn = mm and mm.Enabled and mm:FindFirstChild("OpenCityMap")
	if btn and btn.Visible and btn.AbsoluteSize.Y > 0 then bottom = btn.AbsolutePosition.Y + btn.AbsoluteSize.Y end
	local party = pg:FindFirstChild("RRParty")
	local mem = party and party.Enabled and party:FindFirstChild("Members")
	if mem and mem.Visible then
		-- keep the whole party box free even while solo, so members joining never land under our panels
		bottom = math.max(bottom, mem.AbsolutePosition.Y + mem.AbsoluteSize.Y)
		for _, d in ipairs(mem:GetDescendants()) do
			if d:IsA("GuiObject") and d.AbsoluteSize.X > 0 and d.AbsoluteSize.Y > 0 and shownOnScreen(d, mem) then
				bottom = math.max(bottom, d.AbsolutePosition.Y + d.AbsoluteSize.Y)
			end
		end
	end
	return bottom
end
DBG.leftBottom = gameLeftBottom
task.spawn(function()
	while alive() do
		pcall(function()
			local y = math.max(gameLeftBottom() + 8, 60) - screen.AbsolutePosition.Y
			vestHud.Position = UDim2.fromOffset(12, y)
			if vestHud.Visible then y += vestHud.AbsoluteSize.Y + 6 end
			goldHud.Position = UDim2.fromOffset(12, y)
		end)
		task.wait(0.3)
	end
end)
do
	local function run() pcall(vestCheck) end
	local conns = {RunService.Heartbeat:Connect(run)}
	for _, a in ipairs({"RRArmor", "RRArmorMax", "RREq_vest", "RRInv"}) do
		conns[#conns + 1] = plr:GetAttributeChangedSignal(a):Connect(run)
		conns[#conns + 1] = plr:GetAttributeChangedSignal(a):Connect(function() pcall(refreshVestHud) end)
	end
	task.spawn(function()
		while alive() do pcall(refreshVestHud); task.wait(1) end
		pcall(function() vestHud:Destroy() end)
		for _, c in ipairs(conns) do pcall(function() c:Disconnect() end) end
	end)
end

-- ------------------------------------------------------------------ anti-AFK
-- afk_log.txt survives a kick, so the next session can see what happened before it
local AFK_LOG = "RobRush/afk_log.txt"
local afk = {pokes = 0, idled = 0, lastIdle = nil, fails = 0}
DBG.afk = afk
local function afkLog(line)
	pcall(function()
		if makefolder and not isfolder("RobRush") then makefolder("RobRush") end
		local row = os.date("%m-%d %H:%M:%S ") .. line .. "\n"
		if appendfile and isfile(AFK_LOG) then appendfile(AFK_LOG, row)
		else writefile(AFK_LOG, ((isfile(AFK_LOG) and readfile(AFK_LOG)) or "") .. row) end
	end)
end
afkLog(("load gen=%d place=%d job=%s antiAfk=%s rejoin=%s"):format(G, game.PlaceId, game.JobId:sub(1, 8), tostring(e.antiAfk), tostring(e.autoRejoin)))
local function pokeIdle()
	if not alive() or not e.antiAfk then return end
	afk.pokes += 1
	local ok, err = pcall(function()
		local VU = game:GetService("VirtualUser")
		local cf = workspace.CurrentCamera.CFrame
		VU:CaptureController()
		VU:Button2Down(Vector2.new(0, 0), cf)
		task.wait(0.2)
		VU:Button2Up(Vector2.new(0, 0), cf)
	end)
	if not ok then afk.fails += 1; afkLog("poke failed: " .. tostring(err)) end
end
local idleConn = plr.Idled:Connect(function(sec)
	if not alive() then return end
	afk.idled += 1
	afk.lastIdle = sec
	afkLog(("Idled fired (idle %ds) -> poke"):format(tonumber(sec) or -1))
	pokeIdle()
end)

-- auto reconnect: kicked / lost connection -> keep rejoining; the loader is queued so the script comes back too
local LOADER_URL = "https://raw.githubusercontent.com/ThomasSpecial/roblox/main/loader.lua"
local rejoining = false
-- a normal place hop (Looty Sands <-> city) also tears the client down with "DisconnectClientInitiated";
-- rejoining on that drags the player back to the place they just left
local teleporting = false
pcall(function()
	plr.OnTeleport:Connect(function(state)
		if state == Enum.TeleportState.Failed then
			teleporting = false
		else
			teleporting = true
		end
	end)
end)
local function rejoin(msg)
	if rejoining or not alive() or not e.autoRejoin then return end
	local low = tostring(msg or ""):lower()
	if teleporting or low:find("clientinitiated") or low:find("teleport") then
		afkLog("leaving via teleport (no rejoin): " .. tostring(msg))
		return
	end
	if low:find("banned") or low:find("cheating") or low:find("ban ") then
		afkLog("disconnected (BANNED, no rejoin): " .. tostring(msg))
		return
	end
	if low:find("same account") or low:find("different device") or low:find("another device") then
		afkLog("disconnected (other device, no rejoin): " .. tostring(msg))
		return
	end
	afkLog("disconnected: " .. tostring(msg) .. " -> rejoining")
	rejoining = true
	local qot = queue_on_teleport or queueonteleport or (syn and syn.queue_on_teleport)
	if qot then pcall(qot, ('loadstring(game:HttpGet("%s"))()'):format(LOADER_URL)) end
	local TPS = game:GetService("TeleportService")
	local place, job = game.PlaceId, game.JobId
	task.spawn(function()
		task.wait(3)
		local n = 0
		while e.autoRejoin and not teleporting do
			n += 1
			afkLog(("rejoin try %d"):format(n))
			pcall(function()
				if n <= 2 and job ~= "" then TPS:TeleportToPlaceInstance(place, job, plr) else TPS:Teleport(place, plr) end
			end)
			task.wait(n <= 5 and 10 or 30)
		end
		rejoining = false
	end)
end
pcall(function()
	game:GetService("GuiService").ErrorMessageChanged:Connect(function(msg)
		if msg ~= "" then rejoin(msg) end
	end)
end)
pcall(function()
	game:GetService("CoreGui").RobloxPromptGui.promptOverlay.ChildAdded:Connect(function(c)
		if c.Name == "ErrorPrompt" then task.wait(1); rejoin(game:GetService("GuiService"):GetErrorMessage()) end
	end)
end)
task.spawn(function()
	local n = 0
	while alive() do
		task.wait(60)
		pokeIdle()
		n += 1
		if n % 30 == 0 then afkLog(("alive · pokes %d · idled %d · fails %d"):format(afk.pokes, afk.idled, afk.fails)) end
	end
	pcall(function() idleConn:Disconnect() end)
end)

-- ---------------------------------------------------------------------- UI
restoreCaps()
local okL, Lib = pcall(function()
	return loadstring(game:HttpGet("https://github.com/biggaboy212/Maclib/releases/latest/download/maclib.txt"))()
end)
if not okL or not Lib then warn("[RRESP] MacLib failed: " .. tostring(Lib)) return end
if not alive() then return end
local Win = Lib:Window({Title = "Rob Rush", Subtitle = "ESP + แจ้งเตือน", DragStyle = 1, ShowUserInfo = true, AcrylicBlur = false})
getgenv().__RRESPW = Win
local TG = Win:TabGroup()
local Tabs = {
	ESP = TG:Tab({Name = "ESP", Image = "rbxassetid://10723346959"}),
	Alarm = TG:Tab({Name = "แจ้งเตือน", Image = "rbxassetid://10709769841"}),
	Auto = TG:Tab({Name = "Auto", Image = "rbxassetid://10723346959"}),
	Process = TG:Tab({Name = "Process", Image = "rbxassetid://10709769841"}),
	Vest = TG:Tab({Name = "เกราะ", Image = "rbxassetid://10734950309"}),
	Settings = TG:Tab({Name = "Settings", Image = "rbxassetid://10734950309"}),
}
local function setText(lbl, txt) restoreCaps(); lbl:UpdateName(txt) end

local L = Tabs.ESP:Section({Side = "Left"})
L:Header({Text = "แสดงใคร"})
L:Toggle({Name = "เปิด ESP", Default = e.on, Callback = function(v) e.on = v; sv() end}, "RRESPOn")
L:Toggle({Name = "ตำรวจ (ฟ้า)", Default = e.police, Callback = function(v) e.police = v; sv() end}, "RRESPPolice")
L:Toggle({Name = "โจร (แดง)", Default = e.criminal, Callback = function(v) e.criminal = v; sv() end}, "RRESPCriminal")
L:Toggle({Name = "พลเรือน (เทา)", Default = e.civilian, Callback = function(v) e.civilian = v; sv() end}, "RRESPCivilian")
L:Toggle({Name = "ทีม: ตี้ + เพื่อน (เขียว)", Default = e.party, Callback = function(v) e.party = v; sv() end}, "RRESPParty")
L:Toggle({Name = "ซ่อนทีมทั้งหมด", Default = e.partyHide, Callback = function(v) e.partyHide = v; sv() end}, "RRESPPartyHide")
L:Slider({Name = "ระยะแสดงสูงสุด (m)", Default = e.maxDist, Minimum = 20, Maximum = 2500, DisplayMethod = "Round", Precision = 0,
	Callback = function(v) e.maxDist = v; sv() end}, "RRESPDist")

local R = Tabs.ESP:Section({Side = "Right"})
R:Header({Text = "หน้าตา"})
R:Toggle({Name = "เส้นขอบตัว", Default = e.outline, Callback = function(v) e.outline = v; sv() end}, "RRESPOutline")
R:Toggle({Name = "ทึบสีจางๆ ทั้งตัว", Default = e.fill, Callback = function(v) e.fill = v; sv() end}, "RRESPFill")
R:Toggle({Name = "ชื่อ", Default = e.names, Callback = function(v) e.names = v; sv() end}, "RRESPNames")
R:Toggle({Name = "บทบาท · ระยะ · สถานะ", Default = e.info, Callback = function(v) e.info = v; sv() end}, "RRESPInfo")
R:Toggle({Name = "เงินสกปรก (เหลือง)", Default = e.espCashDirty, Callback = function(v) e.espCashDirty = v; sv() end}, "RRESPCashDirty")
R:Toggle({Name = "เงินสะอาด / ธนาคาร (ขาว)", Default = e.espCashBank, Callback = function(v) e.espCashBank = v; sv() end}, "RRESPCashBank")
R:Toggle({Name = "มูลค่าของในตัว (ฟ้า · ราคาขายของเกม)", Default = e.espLoot, Callback = function(v) e.espLoot = v; sv() end}, "RRESPLoot")
R:Toggle({Name = "เลือด (HP)", Default = e.espHealth, Callback = function(v) e.espHealth = v; sv() end}, "RRESPHealth")
R:Toggle({Name = "อาวุธ", Default = e.espWeapon, Callback = function(v) e.espWeapon = v; sv() end}, "RRESPWeapon")
R:Toggle({Name = "ระยะ (แยกบรรทัด)", Default = e.espDist, Callback = function(v) e.espDist = v; sv() end}, "RRESPDist")
R:Toggle({Name = "แถบนับคนใต้เข็มทิศ", Default = e.hud, Callback = function(v) e.hud = v; sv() end}, "RRESPHud")
R:Header({Text = "สิ่งของ"})
R:Toggle({Name = "ทอง: ป้ายเวลาเกิดที่กองทอง", Default = e.espGold, Callback = function(v) e.espGold = v; sv() end}, "RRESPGold")
R:Toggle({Name = "ทอง: กล่องเวลาเกิดบนจอ (ซ้าย)", Default = e.goldHud, Callback = function(v) e.goldHud = v; sv() end}, "RRESPGoldHud")
R:Toggle({Name = "กระเป๋าศพ (เหลือง · มีเวลาหาย)", Default = e.espDeathBag, Callback = function(v) e.espDeathBag = v; sv() end}, "RRESPDeathBag")
R:Toggle({Name = "กระเป๋าเงินธนาคาร (เขียว)", Default = e.espMoneyBag, Callback = function(v) e.espMoneyBag = v; sv() end}, "RRESPMoneyBag")
R:Toggle({Name = "Cargo อื่นๆ (ม่วง · กล่อง/กระเป๋าเดินทาง)", Default = e.espCargo, Callback = function(v) e.espCargo = v; sv() end}, "RRESPCargo")
R:Slider({Name = "ระยะแสดงสิ่งของ (m)", Default = e.itemDist, Minimum = 20, Maximum = 1000, DisplayMethod = "Round", Precision = 0,
	Callback = function(v) e.itemDist = v; sv() end}, "RRESPItemDist")
R:Header({Text = "ตอนนี้"})
local countLbl = R:Label({Text = "-"})

local AL = Tabs.Alarm:Section({Side = "Left"})
AL:Header({Text = "สัญญาณกันขโมย"})
AL:Toggle({Name = "แจ้งเตือนสัญญาณกันขโมย", Default = e.alarmOn, Callback = function(v) e.alarmOn = v; sv() end}, "RRAlarmOn")
AL:Toggle({Name = "เสียงเตือน", Default = e.alarmSound, Callback = function(v) e.alarmSound = v; sv() end}, "RRAlarmSound")
AL:Toggle({Name = "โชว์กล่องกันขโมยใกล้ตัว", Default = e.alarmBoxes, Callback = function(v) e.alarmBoxes = v; sv() end}, "RRAlarmBoxes")
AL:Slider({Name = "ระยะโชว์กล่องกันขโมย (m)", Default = e.boxDist, Minimum = 10, Maximum = 200, DisplayMethod = "Round", Precision = 0,
	Callback = function(v) e.boxDist = v; sv() end}, "RRAlarmBoxDist")
AL:Header({Text = "ตำรวจ"})
AL:Toggle({Name = "เตือนเมื่อตำรวจเข้าใกล้", Default = e.copNear, Callback = function(v) e.copNear = v; sv() end}, "RRCopNear")
AL:Slider({Name = "ระยะเตือนตำรวจ (m)", Default = e.copDist, Minimum = 5, Maximum = 150, DisplayMethod = "Round", Precision = 0,
	Callback = function(v) e.copDist = v; sv() end}, "RRCopDist")
AL:Button({Name = "ทดสอบแจ้งเตือน", Callback = function()
	toast("test", "สัญญาณกันขโมยจะดังใน 10 วิ", "ตัวอย่างแจ้งเตือน (ทดสอบ)", COLORS.Alarm, 4)
	beep(0.9)
end})

local AR = Tabs.Alarm:Section({Side = "Right"})
AR:Header({Text = "สถานะ"})
local alarmLbl = AR:Label({Text = "-"})
AR:Header({Text = "ล่าสุด"})
local alarmLogLbl = AR:Label({Text = "-"})

local BL = Tabs.Auto:Section({Side = "Left"})
BL:Header({Text = "กระเป๋าศพ (โจรตายแล้วหล่น)"})
BL:Toggle({Name = "Auto เก็บกระเป๋าเมื่อเดินถึง", Default = e.bagAuto, Callback = function(v) e.bagAuto = v; sv() end}, "RRBagAuto")
BL:Toggle({Name = "ทันที (ไม่ต้องกดค้าง 6 วิ)", Default = e.bagInstant, Callback = function(v) e.bagInstant = v; sv() end}, "RRBagInstant")
BL:Label({Text = "ตำรวจ = Confiscate (ยึด) · โจร = Open แล้ว Take all ให้เอง\nเก็บเฉพาะในระยะปุ่มของเกม (~2m) ไม่วาร์ป"})
BL:Header({Text = "ขโมยของ (โจร)"})
BL:Toggle({Name = "Instant Steal (กด E ได้ทันที ไม่ต้องค้าง)", Default = e.stealInstant, Callback = function(v) e.stealInstant = v; sv() end}, "RRStealInstant")
BL:Toggle({Name = "Auto Steal เมื่อเดินถึง", Default = e.stealAuto, Callback = function(v) e.stealAuto = v; sv() end}, "RRStealAuto")
BL:Toggle({Name = "โหมดไว (แย่งของ · กดทุกเฟรม + กดดักตอนเกิด)", Default = e.stealFast, Callback = function(v) e.stealFast = v; sv() end}, "RRStealFast")
BL:Toggle({Name = "เดินไปเก็บเองเมื่ออยู่ในระยะ (ต้องเปิด Auto Steal)", Default = e.stealWalk, Callback = function(v) e.stealWalk = v; sv() end}, "RRStealWalk")
BL:Slider({Name = "ระยะเดินไปเก็บ (m)", Default = e.stealWalkDist, Minimum = 3, Maximum = 60, DisplayMethod = "Round", Precision = 0,
	Callback = function(v) e.stealWalkDist = v; sv() end}, "RRStealWalkDist")
BL:Dropdown({Name = "ขโมยอะไร", Multi = false, Required = true, Options = {"ทองเท่านั้น", "ทุกอย่าง"},
	Default = e.stealWhat == "all" and 2 or 1,
	Callback = function(v)
		local pick = type(v) == "string" and v or (type(v) == "table" and (v[1] or next(v)))
		e.stealWhat = pick == "ทุกอย่าง" and "all" or "gold"; sv()
	end}, "RRStealWhat")
BL:Header({Text = "ทีม (ตี้ได้แค่ 3 คน → นับเพื่อนนอกตี้ด้วย)"})
BL:Toggle({Name = "นับเพื่อน Roblox เป็นทีม", Default = e.teamFriends, Callback = function(v) e.teamFriends = v; sv() end}, "RRTeamFriends")
local function otherNames()
	local t = {}
	for _, p in ipairs(Players:GetPlayers()) do if p ~= plr then t[#t + 1] = p.Name end end
	table.sort(t, function(a, b) return a:lower() < b:lower() end)
	return t
end
local function pickedNames(v)
	local out = {}
	for k, on in pairs(type(v) == "table" and v or {}) do
		local name = type(k) == "number" and on or (on and k)
		if type(name) == "string" then out[#out + 1] = name end
	end
	return out
end
local teamNamesNow = otherNames()
local teamDrop = BL:Dropdown({Name = "เพิ่มคนในเซิร์ฟเป็นทีม (ชื่อผู้ใช้)", Multi = true, Required = false, Options = teamNamesNow,
	Default = (function() local d = {} for _, n in ipairs(teamNamesNow) do if e.teamList[n:lower()] then d[#d + 1] = n end end return d end)(),
	Callback = function(v)
		local on = {}
		for _, n in ipairs(pickedNames(v)) do on[n:lower()] = true end
		-- only touch names that are in the list right now; picks of people who left stay saved
		for _, n in ipairs(teamNamesNow) do e.teamList[n:lower()] = on[n:lower()] or nil end
		sv()
	end}, "RRTeamList")
local function refreshTeamDrop()
	restoreCaps()
	pcall(function()
		teamNamesNow = otherNames()
		teamDrop:ClearOptions()
		teamDrop:InsertOptions(teamNamesNow)
		local sel = {}
		for _, n in ipairs(teamNamesNow) do if e.teamList[n:lower()] then sel[#sel + 1] = n end end
		teamDrop:UpdateSelection(sel)
	end)
end
local dropConns = {
	Players.PlayerAdded:Connect(function() task.wait(1); refreshTeamDrop() end),
	Players.PlayerRemoving:Connect(function() task.defer(refreshTeamDrop) end),
}
task.spawn(function()
	while alive() do task.wait(1) end
	for _, c in ipairs(dropConns) do pcall(function() c:Disconnect() end) end
	pcall(function() friendConn:Disconnect() end)
end)
BL:Toggle({Name = "ยิง/ต่อยทีมไม่โดน", Default = e.noFriendlyFire, Callback = function(v) e.noFriendlyFire = v; sv() end}, "RRNoFF")
BL:Label({Text = "ทีมเห็นกันเป็นสีเขียว · กระสุน/หมัดของเราที่โดนทีมจะไม่นับ\nทุกคนในทีมต้องรันสคริปต์นี้ด้วย ถึงจะเห็นกัน/ยิงกันไม่โดนทั้งสองฝั่ง · ระเบิดกันไม่ได้"})
BL:Header({Text = "การเคลื่อนที่"})
BL:Toggle({Name = "ลงรถไว (ไม่รอประตูเปิด)", Default = e.fastExit, Callback = function(v) e.fastExit = v; sv() end}, "RRFastExit")
local noclipToggle = BL:Toggle({Name = "วิ่งทะลุกำแพง (Noclip)", Default = false, Callback = function(v) noclip.on = v end}, "RRNoclip")
BL:Keybind({Name = "ปุ่มลัด Noclip", Blacklist = false, Default = Enum.KeyCode.N,
	Callback = function() pcall(function() noclipToggle:UpdateState(not noclip.on) end) end}, "RRNoclipKey")
BL:Label({Text = "เริ่มต้นปิดทุกครั้งที่โหลด · ระบบจับโกงของเกมอาจจับได้ ใช้แล้วเสี่ยงเอง"})
local BR = Tabs.Auto:Section({Side = "Right"})
BR:Header({Text = "สถานะ"})
local bagLbl = BR:Label({Text = "-"})
BR:Header({Text = "ล่าสุด"})
local bagLogLbl = BR:Label({Text = "-"})
BR:Header({Text = "ขโมยของ"})
local stealLbl = BR:Label({Text = "-"})
BR:Header({Text = "ขโมยล่าสุด"})
local stealLogLbl = BR:Label({Text = "-"})
BR:Header({Text = "รถ"})
local carLbl = BR:Label({Text = "-"})
BR:Header({Text = "ทีม"})
local ffLbl = BR:Label({Text = "-"})

local PL = Tabs.Process:Section({Side = "Left"})
PL:Header({Text = "เงินจากการขายของ"})
PL:Toggle({Name = "เก็บกองเงินบนโต๊ะอัตโนมัติ (ทุกกองที่เกมจ่าย)", Default = e.pickupCash, Callback = function(v) e.pickupCash = v; sv() end}, "RRPickupCash")
PL:Label({Text = "ขายของเสร็จ ยืนอยู่ที่โต๊ะ เงินทุกกองในระยะจะถูกเก็บทันที\nกองที่อยู่ไกลเกิน ~1.7m ต้องขยับเข้าไปใกล้ (เซิร์ฟเช็คระยะ)"})
PL:Header({Text = "ฟอกเงิน (โต๊ะที่บ้าน)"})
PL:Toggle({Name = "ฟอกเงินอัตโนมัติ (ใส่ → เริ่ม → โอน)", Default = e.launderAuto, Callback = function(v) e.launderAuto = v; sv() end}, "RRLaunderAuto")
PL:Toggle({Name = "โอนเงินสะอาดเข้าธนาคารเอง", Default = e.launderTransfer, Callback = function(v) e.launderTransfer = v; sv() end}, "RRLaunderTransfer")
PL:Button({Name = "ใส่เงินสกปรกเข้าโต๊ะ", Callback = function()
	local snap = snapshot()
	if deskSend("desk_load") then launderLog("กดใส่เงินเอง") watchResult("ใส่เงิน", snap) end
end})
PL:Button({Name = "เริ่ม / หยุด ฟอก", Callback = function()
	local snap = snapshot()
	local run = deskState().running
	if deskSend("desk_start", not run) then launderLog(run and "สั่งหยุดฟอก" or "สั่งเริ่มฟอก") watchResult("เริ่ม/หยุด", snap) end
end})
PL:Button({Name = "โอนเงินสะอาดเข้าธนาคารตอนนี้", Callback = function()
	local snap = snapshot()
	if deskSend("desk_transfer") then launderLog("กดโอนเงินเอง") watchResult("โอนเงิน", snap) end
end})
PL:Label({Text = "ใช้ได้ที่บ้าน (Looty Sands) · ไม่ต้องเดินไปเปิดหน้าต่างโต๊ะ\nโอนเงินอัตโนมัติเมื่อฟอกเสร็จ หรือเมื่อเงินสะอาดเกิน $50.000"})
local PR = Tabs.Process:Section({Side = "Right"})
PR:Header({Text = "เงินบนโต๊ะขายของ"})
local pickupLbl = PR:Label({Text = "-"})
PR:Header({Text = "สถานะโต๊ะฟอกเงิน"})
local launderLbl = PR:Label({Text = "-"})
PR:Header({Text = "บันทึก"})
local launderLogLbl = PR:Label({Text = "-"})

local VL = Tabs.Vest:Section({Side = "Left"})
VL:Header({Text = "สลับเกราะอัตโนมัติ"})
VL:Toggle({Name = "Auto สลับเกราะเมื่อใกล้พัง", Default = e.vestAuto, Callback = function(v) e.vestAuto = v; vest.outWarned = false; sv(); pcall(refreshVestHud) end}, "RRVestAuto")
VL:Slider({Name = "สลับเมื่อเกราะเหลือ ≤ (%)", Default = e.vestAt, Minimum = 0, Maximum = 99, DisplayMethod = "Round", Precision = 0,
	Callback = function(v) e.vestAt = v; sv() end}, "RRVestAt")
local VEST_PICK = {{"best", "ดีสุดก่อน (เกราะมากสุด)"}, {"cheap", "ถูกสุดก่อน (เก็บตัวแพงไว้)"}, {"worn", "ใช้ตัวช้ำก่อน (เหลือน้อยก่อน)"}}
VL:Dropdown({Name = "เลือกตัวไหนมาใส่", Multi = false, Required = true,
	Options = {VEST_PICK[1][2], VEST_PICK[2][2], VEST_PICK[3][2]},
	Default = e.vestPick == "cheap" and 2 or e.vestPick == "worn" and 3 or 1,
	Callback = function(v)
		local pick = type(v) == "string" and v or (type(v) == "table" and (v[1] or next(v)))
		for _, p in ipairs(VEST_PICK) do if p[2] == pick then e.vestPick = p[1] end end
		sv()
	end}, "RRVestPick")
local vestNames = {}
for _, id in ipairs(VEST_IDS) do local it = vestItem(id); vestNames[#vestNames + 1] = it and ("%s (%d)"):format(it.name, it.armor) or id end
VL:Dropdown({Name = "ใช้เกราะรุ่นไหนบ้าง", Multi = true, Required = false, Options = vestNames,
	Default = (function() local d = {} for i, id in ipairs(VEST_IDS) do if not e.vestDeny[id] then d[#d + 1] = vestNames[i] end end return d end)(),
	Callback = function(v)
		local on = {}
		for _, n in ipairs(pickedNames(v)) do on[n] = true end
		for i, id in ipairs(VEST_IDS) do e.vestDeny[id] = (not on[vestNames[i]]) or nil end
		sv()
	end}, "RRVestAllow")
VL:Toggle({Name = "ใส่ให้เองถ้าไม่ได้ใส่เกราะอยู่ (เกราะพัง/เกิดใหม่) · ทำงานแม้ปิดสลับ", Default = e.vestWearEmpty, Callback = function(v) e.vestWearEmpty = v; sv() end}, "RRVestWearEmpty")
VL:Toggle({Name = "แสดงแผงเกราะที่ขอบซ้าย (เฉพาะตอนเปิด Auto สลับ)", Default = e.vestHud, Callback = function(v) e.vestHud = v; sv(); pcall(refreshVestHud) end}, "RRVestHud")
VL:Toggle({Name = "แจ้งเตือนเมื่อเกราะในกระเป๋าหมด", Default = e.vestOutAlert, Callback = function(v) e.vestOutAlert = v; sv() end}, "RRVestOutAlert")
VL:Label({Text = "เกราะที่ถอดออกจะกลับเข้ากระเป๋าพร้อมค่าที่เหลือ\nตัวที่เหลือ ≤ % ที่ตั้งไว้จะไม่ถูกหยิบมาใส่อีก\nใส่ได้เฉพาะเกราะในกระเป๋า (ไม่ใช่ในตู้ที่บ้าน)"})
local VR = Tabs.Vest:Section({Side = "Right"})
VR:Header({Text = "สถานะ"})
local vestLbl = VR:Label({Text = "-"})
VR:Header({Text = "สลับล่าสุด"})
local vestLogLbl = VR:Label({Text = "-"})

local S = Tabs.Settings:Section({Side = "Left"})
S:Keybind({Name = "เปิด/ปิด UI", Blacklist = false, Default = Enum.KeyCode.RightShift,
	Callback = function() pcall(function() Win:SetState(not Win:GetState()) end) end}, "RRESPToggleUI")
S:Header({Text = "กันหลุด"})
S:Toggle({Name = "Anti-AFK (Roblox เตะคนยืนนิ่ง 20 นาที)", Default = e.antiAfk, Callback = function(v) e.antiAfk = v; sv() end}, "RRAntiAfk")
S:Toggle({Name = "Auto Reconnect (โดนเตะ/เน็ตหลุด → เข้าใหม่เรื่อยๆ)", Default = e.autoRejoin, Callback = function(v) e.autoRejoin = v; sv() end}, "RRAutoRejoin")
S:Header({Text = "สคริปต์"})
S:Button({Name = "ปิดสคริปต์ (ลบ ESP ทั้งหมด)", Callback = function() pcall(function() Win:Unload() end) end})
S:Label({Text = "ตั้งค่าเซฟที่: " .. SF})

pcall(function() Tabs.ESP:Select() end)

task.spawn(function()
	while alive() do
		pcall(function()
			local function near(r) return nearest[r] and ("ใกล้สุด %dm"):format(nearest[r] // 1) or "-" end
			setText(countLbl, ("ตำรวจ %d (%s)\nโจร %d (%s)\nพลเรือน %d\nฉันเป็น: %s"):format(
				counts.Police, near("Police"), counts.Criminal, near("Criminal"), counts.Civilian, ROLE_TH[roleOf(plr)]))
			local at = plr:GetAttribute("RRAlarmAt")
			local left = type(at) == "number" and at - workspace:GetServerTimeNow() or nil
			local active, off = 0, 0
			for _, part in ipairs(CS:GetTagged("RRAlarmBox")) do
				if part:GetAttribute("RRAlarmOffUntil") ~= nil then off += 1 else active += 1 end
			end
			setText(alarmLbl, ("นับถอยหลังของเรา: %s\nกล่องกันขโมยในแมพ: ทำงาน %d · ปิดอยู่ %d%s"):format(
				(left and left > 0) and ("อีก %d วิ"):format(math.ceil(left)) or "ไม่มี",
				active, off, (active + off == 0) and "\n(กล่องมีแค่ในเมือง Looty Bay)" or ""))
			setText(alarmLogLbl, #st.alarmLog > 0 and table.concat(st.alarmLog, "\n") or "-")
			setText(bagLbl, ("%s\nเก็บไปแล้ว %d ใบ · ฉันเป็น: %s"):format(bag.status, bag.done, ROLE_TH[roleOf(plr)]))
			setText(bagLogLbl, #bag.log > 0 and table.concat(bag.log, "\n") or "-")
			setText(stealLbl, ("%s\nขโมยสำเร็จ %d ครั้ง"):format(steal.status, steal.got))
			setText(stealLogLbl, #steal.log > 0 and table.concat(steal.log, "\n") or "-")
			setText(carLbl, "ลงรถล่าสุด: " .. car.last)
			setText(launderLbl, launder.status)
			setText(pickupLbl, pickup.status)
			setText(vestLbl, vestStatus())
			setText(vestLogLbl, #vest.log > 0 and table.concat(vest.log, "\n") or "-")
			setText(launderLogLbl, #launder.log > 0 and table.concat(launder.log, "\n") or "-")
			do
				local TAG = {party = "ตี้", friend = "เพื่อน Roblox", list = "เลือกเอง"}
				local mates = {}
				for _, p in ipairs(Players:GetPlayers()) do
					local t = teamOf(p)
					if t then mates[#mates + 1] = ("%s (%s)"):format(p.DisplayName, TAG[t]) end
				end
				setText(ffLbl, ("ทีมในเซิร์ฟนี้: %s\nกันกระสุน/หมัดโดนทีมไปแล้ว %d ครั้ง"):format(#mates > 0 and table.concat(mates, ", ") or "ไม่มี", ff.blocked))
			end
		end)
		task.wait(0.5)
	end
end)

pcall(function()
	Win.onUnloaded(function() if getgenv().__RRESP == G then getgenv().__RRESP = G + 1 end end)
end)
