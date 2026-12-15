-- +1 Assassin Leveling (place 120731410233153, universe 10767824942)
-- v1: Auto Rebirth only (+ anti-AFK / reconnect so it keeps going unattended).
-- From the game's own RebirthPanel: the button fires Remotes.Rebirth:FireServer() with no
-- arguments once attribute Nivel >= Balance.rebirthMeta(Rebirths) (also exposed as RebirthMeta).
-- Levels keep rising on their own (the game's AutoClick), so this only has to press the button.

getgenv().__PLA1 = (getgenv().__PLA1 or 0) + 1   -- also stops the loops of the old v0 build
local G = getgenv().__PLA1
pcall(function() if getgenv().__PLA1W then getgenv().__PLA1W:Unload() end end)
getgenv().__PLA1W = nil
local function alive() return getgenv().__PLA1 == G end

local setIdentity = setthreadidentity or set_thread_identity or setidentity or setthreadcontext
local function restoreCaps() pcall(function() if setIdentity then setIdentity(8) end end) end

local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local HS = game:GetService("HttpService")
local GuiService = game:GetService("GuiService")
local TeleportService = game:GetService("TeleportService")
local VirtualUser = game:GetService("VirtualUser")
local plr = Players.LocalPlayer

local Rebirth = RS:WaitForChild("Remotes"):WaitForChild("Rebirth", 30)
local Balance
pcall(function() Balance = require(RS:WaitForChild("Shared"):WaitForChild("Balance", 30)) end)

-- ------------------------------------------------------------------ settings
local SF = ("AssassinLeveling/state_%d.json"):format(plr.UserId)
local DEFAULTS = {rebirth = true, antiAfk = true, reconnect = true}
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

local st = {rebirths = 0, last = "-", err = "-", wd = "-"}
getgenv().__PLA1DBG = {e = e, st = st}

local function num(name, def) return tonumber(plr:GetAttribute(name)) or def end
local function meta()
	local rb = num("Rebirths", 0)
	local m
	if Balance and Balance.rebirthMeta then pcall(function() m = Balance.rebirthMeta(rb) end) end
	return tonumber(m) or num("RebirthMeta", math.huge)
end

-- ------------------------------------------------------------------ auto rebirth
task.spawn(function()
	local sentFor = -1   -- Rebirths value we already pressed for (one press per rebirth)
	local sentAt = 0
	while alive() do
		local ok, err = pcall(function()
			if not (e.rebirth and Rebirth) then return end
			local rb, lv, need = num("Rebirths", 0), num("Nivel", 0), meta()
			if lv < need then return end
			-- pressed but the server hasn't answered: wait 8 s before pressing again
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
	-- another device logged in on this account: going back in would kick that one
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
	for _, c in ipairs({idleConn, errConn}) do if c then pcall(function() c:Disconnect() end) end end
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
local Win = Lib:Window({Title = "+1 Assassin Leveling", Subtitle = "Auto Rebirth", DragStyle = 1, ShowUserInfo = true, AcrylicBlur = false})
getgenv().__PLA1W = Win
local TG = Win:TabGroup()
local Main = TG:Tab({Name = "Main", Image = "rbxassetid://10723346959"})
local Settings = TG:Tab({Name = "Settings", Image = "rbxassetid://10734950309"})
local function toggle(sec, name, key, flag)
	sec:Toggle({Name = name, Default = e[key], Callback = function(v) e[key] = v; sv() end}, flag)
end

local ML = Main:Section({Side = "Left"})
ML:Header({Text = "Rebirth"})
toggle(ML, "Auto Rebirth", "rebirth", "PLA1Rebirth")
ML:Label({Text = "เลเวลถึงเป้า → กด Rebirth ให้เอง (เหมือนกดปุ่มในเกม)\nเลเวลขึ้นเองจาก Auto Click ของเกมอยู่แล้ว"})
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
			local lv, need = num("Nivel", 0), meta()
			restoreCaps()
			stLbl:UpdateName(("Level %d / %d · Rebirth %d\nกด Rebirth ไปแล้ว %d ครั้ง\nล่าสุด: %s\nเชื่อมต่อ: %s%s"):format(
				lv, need, num("Rebirths", 0), st.rebirths, st.last, st.wd,
				st.err ~= "-" and ("\nผิดพลาด: " .. st.err) or ""))
		end)
		task.wait(1)
	end
end)
