-- [UPD] Finish The Word! (place 91704854174760)
-- Read from the game's own client code (2026-12-17):
--   The dictionary (bank / validator modules) lives on the server only. The client never sees the word list.
--   Round: remote "updateRound"(info, _, turnPlayer, _, _, _, _, textChannel, metadata)
--     info.RequiredLetter = prefix ("x", "ma", "ax"...), info.QuestionLabel, info.Choices on multiple-choice rounds.
--   Answer = TextChat message in channel FTW_<table>. Server replies "correct"(messageId) or "takeDamage".
--   Typing goes through PlayerGui.ScreenGui.AnswerTextBox (off-screen TextBox): its Text change fires the game's
--     "answerInputChanged" handler (sends keyStroke per letter); event "tryAnswer" sends the word.
--   The server also accepts names (rome, arsenal, inter, max) so the word pool is wider than a plain dictionary.
-- Helper: English word list (dwyl words_alpha, 370k) + common words (google 10k) + every word the server has accepted
--   at your table (saved). Shows the best words for the current prefix; click one to type it.

getgenv().__FTW = (getgenv().__FTW or 0) + 1
local G = getgenv().__FTW
pcall(function() if getgenv().__FTWW then getgenv().__FTWW:Unload() end end)
pcall(function() if getgenv().__FTWLOG then getgenv().__FTWLOG() end end)
getgenv().__FTWW = nil
getgenv().__FTWLOG = nil
local function alive() return getgenv().__FTW == G end

local setIdentity = setthreadidentity or set_thread_identity or setidentity or setthreadcontext
local function restoreCaps() pcall(function() if setIdentity then setIdentity(8) end end) end

local Players = game:GetService("Players")
local HS = game:GetService("HttpService")
local TextChatService = game:GetService("TextChatService")
local UIS = game:GetService("UserInputService")
local plr = Players.LocalPlayer
local ev = getrenv()._G.import("event")

-- ------------------------------------------------------------------ settings (every feature starts OFF)
local DIR = "FinishTheWord"
local SF = ("%s/state_%d.json"):format(DIR, plr.UserId)
local VF = DIR .. "/verified.json"
local DEFAULTS = {helper = false, sort = "short", count = 10, autoSend = false, typeDelay = 0.03}
local e = {}
pcall(function()
	if isfile(SF) then
		local t = HS:JSONDecode(readfile(SF))
		if type(t) == "table" then e = t end
	end
end)
for k, v in pairs(DEFAULTS) do if e[k] == nil then e[k] = v end end
local function ensureDir() pcall(function() if not isfolder(DIR) then makefolder(DIR) end end) end
local function sv() ensureDir(); pcall(writefile, SF, HS:JSONEncode(e)) end
sv()

-- words the server accepted / rejected at your table (shared by every account on this PC)
local verified = {accepted = {}, rejected = {}, other = {}}
local function loadVerified(path)
	pcall(function()
		if not isfile(path) then return end
		local d = HS:JSONDecode(readfile(path))
		for w, n in pairs(d.accepted or {}) do verified.accepted[w] = (verified.accepted[w] or 0) + n end
		for w, n in pairs(d.rejected or {}) do if not verified.accepted[w] then verified.rejected[w] = n end end
		for w, n in pairs(d.other or {}) do verified.other[w] = (verified.other[w] or 0) + n end
	end)
end
local hadVF = false
pcall(function() hadVF = isfile(VF) end)
loadVerified(VF)
if not hadVF then loadVerified("ftw_words.json") end   -- one-time import from the first logger run
local vDirty = true
local function norm(s) return (tostring(s or ""):lower():gsub("^%s+", ""):gsub("%s+$", "")) end

local st = {prefix = nil, myTurn = false, turnName = "-", choices = false, typed = "", channel = nil, meta = nil,
	used = {}, sent = 0, lastPick = "-", listInfo = "กำลังโหลดคลังคำ"}
-- words already answered in the current match (by anyone): kept across script reloads, cleared when a new match starts
local usedStore = getgenv().__FTWUSED
if type(usedStore) ~= "table" or type(usedStore.words) ~= "table" then usedStore = {table = nil, words = {}} end
getgenv().__FTWUSED = usedStore
st.used = usedStore.words
local function newMatch(tbl)
	usedStore.table = tbl
	usedStore.words = {}
	st.used = usedStore.words
end
if usedStore.table ~= plr:GetAttribute("InGame") then
	local prev = getgenv().__FTWDBG
	newMatch(plr:GetAttribute("InGame"))
	-- an older build kept the list only in memory: carry it over once
	if usedStore.table ~= nil and prev and prev.st and type(prev.st.used) == "table" and prev.st.used ~= usedStore.words then
		for w in pairs(prev.st.used) do usedStore.words[w] = true end
	end
end
getgenv().__FTWDBG = {e = e, st = st, verified = verified}

-- ------------------------------------------------------------------ word lists
local ALL_URL = "https://raw.githubusercontent.com/dwyl/english-words/master/words_alpha.txt"
local COMMON_URL = "https://raw.githubusercontent.com/first20hours/google-10000-english/master/google-10000-english-no-swears.txt"
local allText, commonRank = nil, {}
local function fetchList(url, cache)
	local txt
	pcall(function() if isfile(cache) then txt = readfile(cache) end end)
	if not txt or #txt < 1000 then
		local ok, body = pcall(game.HttpGet, game, url)
		if ok and type(body) == "string" and #body > 1000 then
			txt = body
			ensureDir()
			pcall(writefile, cache, body)
		end
	end
	return txt
end
task.spawn(function()
	local a = fetchList(ALL_URL, DIR .. "/words_alpha.txt")
	local c = fetchList(COMMON_URL, DIR .. "/common10k.txt")
	if a then allText = "\n" .. a:gsub("\r", ""):lower() .. "\n" end
	if c then
		local i = 0
		for w in c:gsub("\r", ""):lower():gmatch("[^\n]+") do
			i = i + 1
			if not commonRank[w] then commonRank[w] = i end
		end
	end
	st.listInfo = allText and ("คลังคำพร้อม (%d คำที่เกมเคยให้ผ่าน)"):format((function() local n = 0 for _ in pairs(verified.accepted) do n = n + 1 end return n end)())
		or "โหลดคลังคำไม่ได้ (ใช้แค่คำที่เกมเคยให้ผ่าน)"
end)

local prefixCache = {}
local function wordsFor(prefix)
	if prefixCache[prefix] then return prefixCache[prefix] end
	local out, seen = {}, {}
	if allText then
		local needle = "\n" .. prefix
		local pos = 1
		while true do
			local s = allText:find(needle, pos, true)
			if not s then break end
			local nl = allText:find("\n", s + 1, true)
			local w = allText:sub(s + 1, nl - 1)
			if w ~= "" and not seen[w] then seen[w] = true; out[#out + 1] = w end
			pos = nl
		end
		prefixCache[prefix] = out
	end
	return out, seen
end

local function isRoman(w)
	local u = w:upper()
	if not u:match("^[MDCLXVI]+$") then return false end
	local rest = u:gsub("^M*", "")
	local function eat(opts) for _, o in ipairs(opts) do if rest:sub(1, #o) == o then rest = rest:sub(#o + 1) return end end end
	eat({"CM", "CD", "DCCC", "DCC", "DC", "D", "CCC", "CC", "C"})
	eat({"XC", "XL", "LXXX", "LXX", "LX", "L", "XXX", "XX", "X"})
	eat({"IX", "IV", "VIII", "VII", "VI", "V", "III", "II", "I"})
	return rest == ""
end

-- junk the big list carries (roman numerals, vowel-less abbreviations) is hidden unless the game accepted it
local function junk(w)
	if verified.accepted[w] or commonRank[w] then return false end
	if not w:find("[aeiouy]") then return true end
	return isRoman(w)
end

local function score(w)
	local mode = e.sort
	local len = #w
	local s = 0
	if verified.accepted[w] then s = s - 100000 end
	local rank = commonRank[w]
	if mode == "short" then
		s = s + (rank and (rank / 100) or 200) + len * 8
		if len < 3 and not verified.accepted[w] then s = s + 400 end
	else
		local need = mode == "long10" and 10 or 8
		if len < need then s = s + 200000 end
		s = s + (rank and (rank / 100) or 200) + math.abs(len - need) * 6
	end
	return s
end

local function suggestions()
	local p = st.prefix
	if not p or p == "" then return {} end
	local filter = st.typed ~= "" and st.typed:sub(1, #p) == p and st.typed or p
	local pool, seen = {}, {}
	local base = wordsFor(p)
	for _, w in ipairs(base) do seen[w] = true end
	for w in pairs(verified.accepted) do
		if w:sub(1, #p) == p and not seen[w] and w:match("^%a+$") then pool[#pool + 1] = w end
	end
	for _, w in ipairs(base) do pool[#pool + 1] = w end
	local cand = {}
	for _, w in ipairs(pool) do
		if w:sub(1, #filter) == filter and not verified.rejected[w] and not st.used[w] and not junk(w) then
			cand[#cand + 1] = {w = w, s = score(w)}
		end
	end
	table.sort(cand, function(a, b) if a.s ~= b.s then return a.s < b.s end return a.w < b.w end)
	local out = {}
	for i = 1, math.min(#cand, e.count) do out[i] = cand[i].w end
	return out, #cand
end

getgenv().__FTWDBG.suggest = suggestions

-- ------------------------------------------------------------------ game hooks
local msgs, lastByChannel = {}, {}
local conns, evConns = {}, {}
local refresh   -- forward
local dirty = false   -- game-thread callbacks only flag; our own loop redraws (game threads cannot touch CoreGui)

local function mark(bucket, word)
	word = norm(word)
	if word == "" or not word:match("^%a+$") then return end
	verified[bucket][word] = (verified[bucket][word] or 0) + 1
	if bucket == "accepted" then verified.rejected[word] = nil end
	vDirty = true
end

table.insert(conns, TextChatService.MessageReceived:Connect(function(m)
	local ch = m.TextChannel
	if not ch or not ch.Name:find("^FTW_") then return end
	local rec = {text = m.Text, ch = ch, t = os.clock(), meta = m.Metadata}
	if m.MessageId then msgs[m.MessageId] = rec end
	lastByChannel[ch] = rec
	task.delay(30, function() if m.MessageId then msgs[m.MessageId] = nil end end)
end))

local function hook(name, fn)
	local ok, c = pcall(ev.remoteConnect, name, function(...)
		if alive() then pcall(fn, ...) end
	end)
	if ok and c then evConns[#evConns + 1] = c end
end

hook("updateRound", function(info, _, turnPlayer, _, _, _, _, channel, meta)
	local tbl = plr:GetAttribute("InGame")
	if tbl ~= nil and tbl ~= usedStore.table then newMatch(tbl) end
	st.channel, st.meta = channel, meta
	st.choices = type(info) == "table" and info.Choices ~= nil
	st.prefix = type(info) == "table" and info.RequiredLetter and norm(info.RequiredLetter) or nil
	st.myTurn = turnPlayer == plr
	st.turnName = typeof(turnPlayer) == "Instance" and turnPlayer.DisplayName or "-"
	st.typed = ""
	dirty = true
end)

-- every table's answers reach this client (spectating); a table's MatchDisplay gets AnswerMessageId when one is accepted.
-- Other tables can be other languages (Spanish players answered "estatuas"), and the server checks each player's own
-- language, so words from other tables only count when they are in the English list; the rest are kept apart.
local counted = {}
local function inEnglish(w)
	if commonRank[w] then return true end
	return allText ~= nil and allText:find("\n" .. w .. "\n", 1, true) ~= nil
end
local function acceptMsg(msgId, mine)
	if not msgId or counted[msgId] then return end
	local function take(r)
		if counted[msgId] then return end
		counted[msgId] = true
		task.delay(120, function() counted[msgId] = nil end)
		local w = norm(r.text)
		if w == "" or not w:match("^%a+$") then return end
		local ownTable = mine or (r.ch and r.ch.Name == "FTW_" .. tostring(plr:GetAttribute("InGame")))
		if ownTable then
			mark("accepted", w)
			st.used[w] = true
		elseif inEnglish(w) then
			mark("accepted", w)
			st.fromOthers = (st.fromOthers or 0) + 1
		else
			verified.other[w] = (verified.other[w] or 0) + 1
			vDirty = true
		end
	end
	if msgs[msgId] then take(msgs[msgId]) return end
	task.spawn(function()
		for _ = 1, 10 do
			task.wait(0.3)
			if msgs[msgId] then take(msgs[msgId]) return end
		end
	end)
end

hook("correct", function(msgId) acceptMsg(msgId, true) end)

do
	local CollectionService = game:GetService("CollectionService")
	local watched = {}
	local function watchBoard(b)
		if watched[b] then return end
		watched[b] = true
		table.insert(conns, b:GetAttributeChangedSignal("AnswerMessageId"):Connect(function()
			if alive() then acceptMsg(b:GetAttribute("AnswerMessageId"), false) end
		end))
	end
	for _, b in ipairs(CollectionService:GetTagged("GameBillboard")) do watchBoard(b) end
	table.insert(conns, CollectionService:GetInstanceAddedSignal("GameBillboard"):Connect(watchBoard))
end

hook("takeDamage", function()
	local rec = st.channel and lastByChannel[st.channel]
	if rec and os.clock() - rec.t < 4 and (not st.meta or rec.meta == st.meta) then
		local w = norm(rec.text)
		if not verified.accepted[w] then mark("rejected", w) end
	end
end)

hook("endGame", function()
	st.prefix = nil
	st.myTurn = false
	dirty = true
end)

pcall(function()
	evConns[#evConns + 1] = ev.connect("answerTextChanged", function(text)
		if not alive() then return end
		st.typed = norm(text)
		dirty = true
	end)
end)

table.insert(conns, plr:GetAttributeChangedSignal("InGame"):Connect(function()
	local tbl = plr:GetAttribute("InGame")
	if tbl ~= nil then newMatch(tbl) end   -- sat down at a table = a new match
end))

local function answerBox()
	local sg = plr.PlayerGui:FindFirstChild("ScreenGui")
	return sg and sg:FindFirstChild("AnswerTextBox")
end

local typing = false
local function typeWord(word)
	if typing then return end
	if not st.myTurn or st.choices then st.lastPick = "ยังไม่ถึงตาคุณ" return end
	local tb = answerBox()
	if not tb then st.lastPick = "หาช่องพิมพ์ไม่เจอ" return end
	typing = true
	local cur = norm(tb.Text)
	local start = (cur ~= "" and word:sub(1, #cur) == cur) and #cur or 0
	if start == 0 and tb.Text ~= "" then tb.Text = "" task.wait() end
	for i = start + 1, #word do
		if not st.myTurn then break end
		tb.Text = word:sub(1, i)
		if e.typeDelay > 0 then task.wait(e.typeDelay) end
	end
	typing = false
	st.lastPick = word
	if e.autoSend and st.myTurn and norm(tb.Text) == word then
		task.wait(0.05)
		pcall(ev.fire, "tryAnswer")
		st.sent = st.sent + 1
	end
end

-- save verified words every few seconds
task.spawn(function()
	while alive() do
		task.wait(3)
		if vDirty then
			vDirty = false
			ensureDir()
			pcall(writefile, VF, HS:JSONEncode(verified))
		end
	end
end)

-- ------------------------------------------------------------------ suggestion panel
local panelGui = Instance.new("ScreenGui")
panelGui.Name = "FTWHelper"
panelGui.ResetOnSpawn = false
panelGui.DisplayOrder = 50
panelGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
restoreCaps()
pcall(function() panelGui.Parent = gethui and gethui() or game:GetService("CoreGui") end)
if not panelGui.Parent then panelGui.Parent = plr.PlayerGui end

local panel = Instance.new("Frame")
panel.Name = "Panel"
panel.Size = UDim2.fromOffset(300, 64)
panel.Position = UDim2.new(1, -320, 0.32, 0)
panel.BackgroundColor3 = Color3.fromRGB(22, 24, 30)
panel.BackgroundTransparency = 0.08
panel.BorderSizePixel = 0
panel.Active = true
panel.Visible = false
panel.Parent = panelGui
Instance.new("UICorner", panel).CornerRadius = UDim.new(0, 10)
local stroke = Instance.new("UIStroke", panel)
stroke.Color = Color3.fromRGB(70, 76, 92)
stroke.Thickness = 1

local head = Instance.new("TextLabel")
head.BackgroundTransparency = 1
head.Position = UDim2.fromOffset(12, 6)
head.Size = UDim2.new(1, -24, 0, 22)
head.Font = Enum.Font.GothamBold
head.TextSize = 15
head.TextXAlignment = Enum.TextXAlignment.Left
head.TextColor3 = Color3.fromRGB(235, 238, 245)
head.Text = "ช่วยคิดคำ"
head.Parent = panel

local sub = Instance.new("TextLabel")
sub.BackgroundTransparency = 1
sub.Position = UDim2.fromOffset(12, 28)
sub.Size = UDim2.new(1, -24, 0, 16)
sub.Font = Enum.Font.Gotham
sub.TextSize = 12
sub.TextXAlignment = Enum.TextXAlignment.Left
sub.TextColor3 = Color3.fromRGB(150, 156, 170)
sub.Text = ""
sub.Parent = panel

local list = Instance.new("Frame")
list.BackgroundTransparency = 1
list.Position = UDim2.fromOffset(10, 50)
list.Size = UDim2.new(1, -20, 0, 0)
list.Parent = panel
local grid = Instance.new("UIGridLayout", list)
grid.CellSize = UDim2.new(0.5, -4, 0, 30)
grid.CellPadding = UDim2.fromOffset(8, 6)
grid.SortOrder = Enum.SortOrder.LayoutOrder

do -- drag by the header area
	local dragging, startPos, startMouse
	panel.InputBegan:Connect(function(i)
		if (i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch) and i.Position.Y - panel.AbsolutePosition.Y < 48 then
			dragging, startPos, startMouse = true, panel.Position, i.Position
		end
	end)
	table.insert(conns, UIS.InputChanged:Connect(function(i)
		if dragging and (i.UserInputType == Enum.UserInputType.MouseMovement or i.UserInputType == Enum.UserInputType.Touch) then
			local d = i.Position - startMouse
			panel.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + d.X, startPos.Y.Scale, startPos.Y.Offset + d.Y)
		end
	end))
	table.insert(conns, UIS.InputEnded:Connect(function(i)
		if i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch then dragging = false end
	end))
end

local buttons = {}
local function button(i)
	if buttons[i] then return buttons[i] end
	local b = Instance.new("TextButton")
	b.LayoutOrder = i
	b.AutoButtonColor = true
	b.BackgroundColor3 = Color3.fromRGB(38, 42, 52)
	b.BorderSizePixel = 0
	b.Font = Enum.Font.GothamMedium
	b.TextSize = 14
	b.TextTruncate = Enum.TextTruncate.AtEnd
	b.Parent = list
	Instance.new("UICorner", b).CornerRadius = UDim.new(0, 6)
	b.MouseButton1Click:Connect(function()
		local w = b:GetAttribute("Word")
		if w then task.spawn(typeWord, w) end
	end)
	buttons[i] = b
	return b
end

local lastKey
refresh = function()
	if not alive() then return end
	local show = e.helper and st.prefix ~= nil and not st.choices
	panel.Visible = e.helper and (show or plr:GetAttribute("InGame") ~= nil)
	if not panel.Visible then lastKey = nil return end
	if not show then
		head.Text = "ช่วยคิดคำ"
		sub.Text = st.choices and "รอบนี้เป็นแบบเลือกคำตอบ" or "รอรอบใหม่"
		for _, b in ipairs(buttons) do b.Visible = false end
		panel.Size = UDim2.fromOffset(300, 52)
		return
	end
	local words, total = suggestions()
	local key = table.concat(words, ",") .. tostring(st.myTurn) .. e.sort
	head.Text = ("ขึ้นต้น: %s  ·  %s"):format(st.prefix:upper(), st.myTurn and "ตาคุณ!" or ("ตา " .. st.turnName))
	head.TextColor3 = st.myTurn and Color3.fromRGB(120, 230, 140) or Color3.fromRGB(235, 238, 245)
	sub.Text = allText and ("%d คำที่ใช้ได้ · ✓ = เกมเคยให้ผ่าน · กดคำเพื่อพิมพ์%s"):format(total or 0, e.autoSend and "+ส่ง" or "")
		or st.listInfo
	if key == lastKey then return end
	lastKey = key
	for i, w in ipairs(words) do
		local b = button(i)
		local ok = verified.accepted[w] ~= nil
		b:SetAttribute("Word", w)
		b.Text = (ok and "✓ " or "") .. w .. ("  (%d)"):format(#w)
		b.TextColor3 = ok and Color3.fromRGB(120, 230, 140) or (commonRank[w] and Color3.fromRGB(235, 238, 245) or Color3.fromRGB(170, 176, 190))
		b.Visible = true
	end
	for i = #words + 1, #buttons do buttons[i].Visible = false end
	local rows = math.ceil(#words / 2)
	list.Size = UDim2.new(1, -20, 0, rows * 36)
	panel.Size = UDim2.fromOffset(300, 56 + rows * 36 + (rows > 0 and 4 or 0))
end

task.spawn(function()
	restoreCaps()
	local last = 0
	while alive() do
		if dirty or os.clock() - last >= 0.5 then
			dirty = false
			last = os.clock()
			pcall(refresh)
		end
		task.wait(0.05)
	end
end)

-- ------------------------------------------------------------------ teardown
task.spawn(function()
	while alive() do task.wait(1) end
	for _, c in ipairs(conns) do pcall(function() c:Disconnect() end) end
	for _, c in ipairs(evConns) do pcall(ev.disconnect, c) end
	pcall(function() panelGui:Destroy() end)
	pcall(writefile, VF, HS:JSONEncode(verified))
end)

-- ------------------------------------------------------------------ UI
restoreCaps()
local okL, Lib = pcall(function()
	local src = getgenv().__TS_MACLIB or game:HttpGet("https://github.com/biggaboy212/Maclib/releases/latest/download/maclib.txt")
	return loadstring(src)()
end)
if not okL or not Lib then warn("[FinishTheWord] MacLib failed: " .. tostring(Lib)) return end
if not alive() then return end
restoreCaps()
local Win = Lib:Window({Title = "Finish The Word", Subtitle = "ตัวช่วยคิดคำ", DragStyle = 1, ShowUserInfo = true, AcrylicBlur = false})
getgenv().__FTWW = Win
local TG = Win:TabGroup()
local Main = TG:Tab({Name = "ช่วยคิด", Image = "rbxassetid://10723346959"})
local Settings = TG:Tab({Name = "Settings", Image = "rbxassetid://10734950309"})
local function toggle(sec, name, key, flag)
	sec:Toggle({Name = name, Default = e[key], Callback = function(v) e[key] = v; sv(); lastKey = nil; dirty = true end}, flag)
end
local function dropdown(sec, name, key, flag, opts)
	local labels, byLabel, def = {}, {}, 1
	for i, o in ipairs(opts) do labels[i] = o[1]; byLabel[o[1]] = o[2]; if o[2] == e[key] then def = i end end
	restoreCaps()
	sec:Dropdown({Name = name, Multi = false, Required = true, Options = labels, Default = def, Callback = function(v)
		if type(v) == "table" then
			for k, on in pairs(v) do if type(k) == "number" and type(on) == "string" then v = on break elseif on == true then v = k break end end
		end
		if byLabel[v] ~= nil then e[key] = byLabel[v]; sv(); lastKey = nil; dirty = true end
	end}, flag)
end

local ML = Main:Section({Side = "Left"})
ML:Header({Text = "ตัวช่วยคิดคำ"})
toggle(ML, "เปิดตัวช่วยคิดคำ (โชว์คำแนะนำ)", "helper", "FTWHelper")
dropdown(ML, "เรียงคำแบบ", "sort", "FTWSort", {
	{"สั้น + คำทั่วไป (พิมพ์ไว)", "short"},
	{"ยาว 8 ตัวขึ้นไป (เควสรายวัน)", "long8"},
	{"ยาว 10 ตัวขึ้นไป (สัตว์เลี้ยง Lily)", "long10"},
})
dropdown(ML, "จำนวนคำที่โชว์", "count", "FTWCount", {{"10 คำ", 10}, {"6 คำ", 6}, {"16 คำ", 16}})
toggle(ML, "กดคำแล้วส่งเลย (ไม่ต้องกด Enter)", "autoSend", "FTWAutoSend")
dropdown(ML, "ความเร็วพิมพ์ตอนกดคำ", "typeDelay", "FTWDelay", {{"ไว (0.03 วิ/ตัว)", 0.03}, {"ทันที", 0}, {"เหมือนคน (0.08 วิ/ตัว)", 0.08}})
ML:Label({Text = "ตอนเปิด จะมีกล่องคำแนะนำทางขวาของจอ (ลากย้ายได้)\nกดคำเพื่อพิมพ์ลงช่องตอบ แล้วกด Enter เอง (หรือเปิด 'กดคำแล้วส่งเลย')\n✓ สีเขียว = คำที่เซิร์ฟเวอร์เคยให้ผ่านจริง (จดอัตโนมัติจากทุกคน ทุกโต๊ะ)\nคำที่เคยโดนตีกลับจะไม่โชว์ · คำที่ใช้ไปแล้วในเกมนี้จะไม่โชว์"})
local MR = Main:Section({Side = "Right"})
MR:Header({Text = "สถานะ"})
local stLbl = MR:Label({Text = "-"})

local S = Settings:Section({Side = "Left"})
S:Header({Text = "ทั่วไป"})
pcall(function() S:Keybind({Name = "ซ่อน / โชว์หน้าต่าง", Default = Enum.KeyCode.RightShift, onBinded = function(k) pcall(function() Win:SetKeybind(k) end) end}, "FTWKey") end)
S:Label({Text = "ตั้งค่าเซฟที่: " .. SF .. "\nคำที่เกมให้ผ่าน: " .. VF})
pcall(function() Win:SetKeybind(Enum.KeyCode.RightShift) end)
pcall(function() Main:Select() end)

task.spawn(function()
	while alive() do
		pcall(function()
			local na, nr = 0, 0
			for _ in pairs(verified.accepted) do na = na + 1 end
			for _ in pairs(verified.rejected) do nr = nr + 1 end
			stLbl:UpdateName(("ตัวช่วย: %s\n%s\n\nโต๊ะ: %s\nขึ้นต้น: %s · %s\nคำล่าสุดที่กด: %s\n\nเกมให้ผ่าน %d คำ · โดนตีกลับ %d คำ\nเก็บจากโต๊ะอื่นรอบนี้ %d คำ"):format(
				e.helper and "เปิดอยู่" or "ปิดอยู่", st.listInfo,
				plr:GetAttribute("InGame") and tostring(plr:GetAttribute("InGame")) or "ไม่ได้นั่งโต๊ะ",
				st.prefix and st.prefix:upper() or "-", st.myTurn and "ตาคุณ" or ("ตา " .. st.turnName),
				st.lastPick, na, nr, st.fromOthers or 0))
		end)
		task.wait(1)
	end
end)
