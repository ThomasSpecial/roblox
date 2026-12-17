-- [NEW] Thai Letters Battle (place 126700219837221)
-- Read from the game's own client code (2026-12-18):
--   Remotes.Match (server -> client): {t="start", mode, seats} / {t="round", letters={"ว","น"}, n, rounds, startsAt, endsAt,
--     possible, example} / {t="found", word, points, tier} / {t="reject", word, reason} / {t="roundEnd", totals} / podium / abort
--   A word scores when it contains every given letter. 10 points per character (max 12 counted) + 20 if nobody else found it.
--   Sending: MatchScreen.sendWord(word) (= Remotes.MatchInput {t="word", text}). 4 submits per second max.
--   Request("check", word) -> {state="ok"/"unknown"} works any time. Request("solo", 1-3), "quick", "loginClaim", "gift".
-- Suggestions only (nothing is sent unless you click a word).
-- Helper: Thai word list (PyThaiNLP words_th, 62k words) + every word the server accepted / rejected (saved on this PC).

getgenv().__TLB = (getgenv().__TLB or 0) + 1
local G = getgenv().__TLB
pcall(function() if getgenv().__TLBW then getgenv().__TLBW:Unload() end end)
getgenv().__TLBW = nil
local function alive() return getgenv().__TLB == G end

local setIdentity = setthreadidentity or set_thread_identity or setidentity or setthreadcontext
local function restoreCaps() pcall(function() if setIdentity then setIdentity(8) end end) end

local Players = game:GetService("Players")
local HS = game:GetService("HttpService")
local UIS = game:GetService("UserInputService")
local RS = game:GetService("ReplicatedStorage")
local plr = Players.LocalPlayer
local Client = plr:WaitForChild("PlayerScripts"):WaitForChild("Client")
local State = require(Client:WaitForChild("State"))
local MatchScreen = require(Client:WaitForChild("MatchScreen"))
local ThaiText = require(RS.Shared.ThaiText)
local Remotes = RS:WaitForChild("Remotes")
local myKey = "u" .. plr.UserId
-- calling the game's own functions drops this thread to the game's rights (then it cannot touch our CoreGui panel),
-- so time comes straight from workspace and every game call is followed by restoreCaps()
local function now() return workspace:GetServerTimeNow() end

-- ------------------------------------------------------------------ settings (every feature starts OFF)
local DIR = "ThaiLettersBattle"
local SF = ("%s/state_%d.json"):format(DIR, plr.UserId)
local LF = DIR .. "/learned.json"
local WF = DIR .. "/words_th.txt"
local WURL = "https://raw.githubusercontent.com/PyThaiNLP/pythainlp/dev/pythainlp/corpus/words_th.txt"
local FF = DIR .. "/tnc_freq.txt"
local FURL = "https://raw.githubusercontent.com/PyThaiNLP/pythainlp/dev/pythainlp/corpus/tnc_freq.txt"
local DEFAULTS = {helper = false, order = "family", count = 20}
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

local learned = {ok = {}, bad = {}}
pcall(function()
	if isfile(LF) then
		local d = HS:JSONDecode(readfile(LF))
		learned.ok = d.ok or {}
		learned.bad = d.bad or {}
	end
end)
local lDirty = false
local function markOk(w) if w and w ~= "" then learned.ok[w] = (learned.ok[w] or 0) + 1; learned.bad[w] = nil; lDirty = true end end
local function markBad(w, why) if w and w ~= "" and not learned.ok[w] then learned.bad[w] = why or "unknown"; lDirty = true end end

-- ------------------------------------------------------------------ word list
local words = {}      -- cleaned Thai words
local wordSet = {}    -- word -> true (to tell real compounds: base + another word)
local freq = {}       -- word -> how often it shows up in Thai text (Thai National Corpus): common words first
local extra = {}      -- corpus words that are not in the dictionary list: shown only once the server says ok
local suffixes = {}   -- most common short words, tried after a base word (วัน + ดี, ทหาร + ไทย)
local st = {listInfo = "กำลังโหลดคำ", letters = nil, round = 0, rounds = 0, startsAt = 0, endsAt = 0, inMatch = false,
	sent = {}, checked = {}, verified = 0, gen = {}, pts = {}, tier = {}, found = 0, points = 0, rejected = 0, lastPick = "-", cands = {}, games = 0}
getgenv().__TLBDBG = {e = e, st = st, learned = learned}

local function isThai(w)
	for _, c in utf8.codes(w) do
		if c < 0x0E01 or c > 0x0E4E then return false end
	end
	return true
end

local function fetch(path, url)
	local txt
	pcall(function() if isfile(path) then txt = readfile(path) end end)
	if not txt or #txt < 100000 then
		local ok, r = pcall(function() return game:HttpGet(url) end)
		if ok and type(r) == "string" and #r > 100000 then
			txt = r
			ensureDir()
			pcall(writefile, path, r)
		end
	end
	return txt
end

task.spawn(function()
	local txt = fetch(WF, WURL)
	if not alive() then return end
	local seen, n = {}, 0
	for line in (txt or ""):gmatch("[^\r\n]+") do
		if not line:find("[%s%.%-]") and isThai(line) then
			local w = ThaiText.clean(line)
			local len = utf8.len(w) or 0
			if len >= 2 and len <= 30 and not seen[w] then
				seen[w] = true
				wordSet[w] = true
				n += 1
				words[n] = w
			end
		end
		if n % 4000 == 0 then task.wait() end
	end
	for w in pairs(learned.ok) do wordSet[w] = true; if not seen[w] then seen[w] = true; n += 1; words[n] = w end end
	st.listInfo = n > 0 and ("คลังคำ %d คำ"):format(n) or "โหลดคำไม่สำเร็จ (ต่อเน็ตไม่ได้?)"
	-- word frequency + extra corpus words
	local ftxt = fetch(FF, FURL)
	if not alive() then return end
	local nx, i = 0, 0
	local common = {}
	for w0, c in (ftxt or ""):gmatch("([^\t\r\n]+)\t(%d+)") do
		i += 1
		if i % 4000 == 0 then task.wait() end
		if isThai(w0) then
			local w = ThaiText.clean(w0)
			c = tonumber(c) or 0
			local len = utf8.len(w) or 0
			if len >= 2 and len <= 30 then
				freq[w] = math.max(freq[w] or 0, c)
				if not seen[w] and c >= 3 then
					seen[w] = true
					extra[w] = true
					nx += 1
					n += 1
					words[n] = w
				end
				if wordSet[w] and len <= 5 and c >= 300 then common[#common + 1] = w end
			end
		end
	end
	table.sort(common, function(a, b) return freq[a] > freq[b] end)
	for k = 1, math.min(#common, 400) do suffixes[k] = common[k] end
	st.listInfo = ("คลังคำ %d คำ (+%d คำจากคลังข้อความ)"):format(n, nx)
	if st.letters then st.needBuild = true end
end)

local function hasAll(w, letters)
	for _, l in ipairs(letters) do
		if not string.find(w, l, 1, true) then return false end
	end
	return true
end

-- candidates for the current letters: words the server accepted before first, then the word list
local function buildCands(letters)
	local known, rest = {}, {}
	for _, w in ipairs(words) do
		if not learned.bad[w] and hasAll(w, letters) then
			if learned.ok[w] then known[#known + 1] = w else rest[#rest + 1] = w end
		end
	end
	local function len(w) return utf8.len(w) or 0 end
	local function fq(w) return freq[w] or 0 end
	local function longSort(list)
		table.sort(list, function(a, b)
			local la, lb = len(a), len(b)
			local sa, sb = math.min(la, 12) * 100 - math.max(0, la - 12), math.min(lb, 12) * 100 - math.max(0, lb - 12)
			if sa ~= sb then return sa > sb end
			return fq(a) > fq(b)
		end)
	end
	local function shortSort(list)
		table.sort(list, function(a, b)
			local la, lb = len(a), len(b)
			if la ~= lb then return la < lb end
			return fq(a) > fq(b)
		end)
	end
	local function merged(sorter)
		local k, r = table.clone(known), table.clone(rest)
		sorter(k); sorter(r)
		local out = {}
		for _, w in ipairs(k) do out[#out + 1] = w end
		for _, w in ipairs(r) do out[#out + 1] = w end
		return out
	end
	local out
	st.gen = {}
	if e.order == "family" then
		-- word families: a short base that already has the letters + every word built on it
		-- (ทหาร -> ทหารบก, ทหารเรือ, ทหารไทย): one base gives many words that are quick to type
		local all = {}
		for _, w in ipairs(known) do all[#all + 1] = w end
		for _, w in ipairs(rest) do all[#all + 1] = w end
		table.sort(all)
		local fams = {}
		for i, b in ipairs(all) do
			local lb = len(b)
			if lb >= 2 and lb <= 7 then
				local ext = {}
				local j = i + 1
				while j <= #all and all[j]:sub(1, #b) == b do
					local tail = all[j]:sub(#b + 1)
					if wordSet[tail] and (utf8.len(tail) or 0) >= 2 then ext[#ext + 1] = all[j] end
					j += 1
				end
				if #ext > 1 then fams[#fams + 1] = {base = b, ext = ext} end
			end
		end
		-- common bases with big families first (วัน, ทหาร), odd dictionary words later
		for _, f in ipairs(fams) do
			f.score = #f.ext + math.log10(fq(f.base) + 1) * 4 - (extra[f.base] and 6 or 0)
		end
		table.sort(fams, function(a, b)
			if a.score ~= b.score then return a.score > b.score end
			return len(a.base) < len(b.base)
		end)
		local seen = {}
		out = {}
		local gen = {}
		local function add(w) if not seen[w] then seen[w] = true; out[#out + 1] = w end end
		for fi, f in ipairs(fams) do
			add(f.base)
			shortSort(f.ext)
			for _, w in ipairs(f.ext) do add(w) end
			-- the server's dictionary is much bigger than ours: try base + common word too (shown once it checks ok)
			if fi <= 10 then
				local tries = 0
				for _, sfx in ipairs(suffixes) do
					if tries >= 25 then break end
					local w = f.base .. sfx
					if not seen[w] and not learned.bad[w] and not wordSet[w] then
						tries += 1
						gen[w] = true
						add(w)
					end
				end
			end
		end
		st.gen = gen
		local leftover = merged(shortSort)
		for _, w in ipairs(leftover) do add(w) end
	elseif e.order == "short" then
		out = merged(shortSort)
	elseif e.order == "mix" then
		local L, S, seen = merged(longSort), merged(shortSort), {}
		out = {}
		for i = 1, math.max(#L, #S) do
			for _, w in ipairs({L[i], S[i]}) do
				if w and not seen[w] then seen[w] = true; out[#out + 1] = w end
			end
		end
	else
		out = merged(longSort)
	end
	return out, #known
end

-- ------------------------------------------------------------------ game messages
local dirty = false   -- callbacks only flag; our own loop redraws
local conns = {}
local function collectWords(t, depth)
	if depth > 4 or type(t) ~= "table" then return end
	for k, v in pairs(t) do
		if type(v) == "string" and (k == "word" or type(k) == "number") and #v >= 6 and isThai(v) then
			markOk(v)
		elseif type(v) == "table" then
			collectWords(v, depth + 1)
		end
	end
end

table.insert(conns, Remotes.Match.OnClientEvent:Connect(function(a)
	if not alive() or type(a) ~= "table" then return end
	local t = a.t
	if t == "start" then
		st.inMatch = true
		st.mode = a.mode
		st.games += 1
	elseif t == "round" then
		st.inMatch = true
		st.letters = type(a.letters) == "table" and a.letters or nil
		st.round, st.rounds = a.n or 0, a.rounds or 0
		st.startsAt, st.endsAt = a.startsAt or 0, a.endsAt or 0
		st.possible = a.possible
		st.sent = {}
		st.checked, st.verified = {}, 0
		st.pts, st.tier = {}, {}
		st.cands, st.nKnown = {}, 0
		st.needBuild = true
	elseif t == "found" then
		if a.word then markOk(a.word); st.sent[a.word] = true end
		if a.key == nil or a.key == myKey then
			st.found += 1
			st.points += tonumber(a.points) or 0
		end
	elseif t == "reject" then
		if a.word and a.reason ~= "slow" and a.reason ~= "stunned" then
			if a.reason == "unknown" or a.reason == "filtered" or a.reason == "short" then markBad(a.word, a.reason) end
			st.rejected += 1
		end
		if a.reason == "slow" and a.word then st.sent[a.word] = nil end
	elseif t == "roundEnd" then
		collectWords(a, 0)
		st.letters = nil
	elseif t == "podium" or t == "abort" then
		st.letters = nil
		st.inMatch = false
		st.lastEnd = os.clock()
	end
	dirty = true
end))

local function playing()
	local now = now()
	return st.letters ~= nil and now >= st.startsAt and now < st.endsAt - 0.2
end

local function send(w)
	if not playing() or st.sent[w] then return false end
	local ok, r = pcall(MatchScreen.sendWord, w)
	if not ok then
		pcall(State.send, {t = "word", text = w})
		r = true
	end
	restoreCaps()
	if r then
		st.sent[w] = true
		st.lastPick = w
	end
	return r
end

-- build the candidate list when a round starts
task.spawn(function()
	restoreCaps()
	while alive() do
		if st.needBuild and #words > 0 and st.letters then
			st.needBuild = false
			st.cands, st.nKnown = buildCands(st.letters)
			dirty = true
		end
		task.wait(0.1)
	end
end)

-- pre-check the best words with the server's own dictionary check (Request "check"), ~3 per second,
-- so the top of the list is words that will score for sure
local CHECK_GAP = 0.34
task.spawn(function()
	restoreCaps()
	while alive() do
		local did = false
		-- only while the round is live: before startsAt the server answers points = 0
		if e.helper and st.letters and #st.cands > 0 and now() >= st.startsAt and now() < st.endsAt - 0.5 then
			for _, w in ipairs(st.cands) do
				if not st.pts[w] and not learned.bad[w] and not st.checked[w] and not st.sent[w] then
					st.checked[w] = true
					local ok, r = pcall(State.request, "check", w)
					restoreCaps()
					local state = ok and type(r) == "table" and r.state or nil
					-- valid words come back as their rarity ("ok", "rare", ...) with the points they would score now
					if state == "unknown" or state == "filtered" or state == "short" or state == "notthai" or state == "toolong" then
						markBad(w, state)
					elseif state == "busy" or state == "checking" or state == nil then
						st.checked[w] = nil
					elseif state == "used" then
						st.sent[w] = true
					elseif state ~= "missing" and state ~= "empty" then
						markOk(w)
						st.verified += 1
						local pts = tonumber(r.points) or 0
						if pts > 0 then st.pts[w] = pts end
						st.tier[w] = tonumber(r.tier) or 1
					end
					dirty = true
					did = true
					break
				end
			end
		end
		task.wait(did and CHECK_GAP or 0.2)
	end
end)

-- save learned words now and then
task.spawn(function()
	while alive() do
		task.wait(10)
		if lDirty then
			lDirty = false
			ensureDir()
			pcall(writefile, LF, HS:JSONEncode(learned))
		end
	end
end)

-- ------------------------------------------------------------------ suggestion panel
local panelGui = Instance.new("ScreenGui")
panelGui.Name = "TLBHelper"
panelGui.ResetOnSpawn = false
panelGui.DisplayOrder = 50
restoreCaps()
pcall(function() panelGui.Parent = gethui and gethui() or game:GetService("CoreGui") end)
if not panelGui.Parent then panelGui.Parent = plr.PlayerGui end

local panel = Instance.new("Frame")
panel.Size = UDim2.fromOffset(300, 64)
panel.Position = UDim2.new(1, -320, 0.3, 0)
panel.BackgroundColor3 = Color3.fromRGB(22, 24, 30)
panel.BackgroundTransparency = 0.08
panel.BorderSizePixel = 0
panel.Active = true
panel.Visible = false
panel.Parent = panelGui
Instance.new("UICorner", panel).CornerRadius = UDim.new(0, 10)
Instance.new("UIStroke", panel).Color = Color3.fromRGB(70, 76, 92)

local function label(y, h, size, color, font)
	local l = Instance.new("TextLabel")
	l.BackgroundTransparency = 1
	l.Position = UDim2.fromOffset(12, y)
	l.Size = UDim2.new(1, -24, 0, h)
	l.Font = font
	l.TextSize = size
	l.TextXAlignment = Enum.TextXAlignment.Left
	l.TextColor3 = color
	l.Text = ""
	l.Parent = panel
	return l
end
local head = label(6, 22, 16, Color3.fromRGB(235, 238, 245), Enum.Font.GothamBold)
local sub = label(28, 16, 12, Color3.fromRGB(150, 156, 170), Enum.Font.Gotham)
head.Size = UDim2.new(1, -112, 0, 22)
local ORDER_NAME = {family = "ต่อยอด", best = "แต้มสูง", long = "ยาว", short = "สั้น", mix = "ผสม"}
local ORDER_NEXT = {family = "best", best = "short", short = "long", long = "mix", mix = "family"}
local modeBtn = Instance.new("TextButton")
modeBtn.Size = UDim2.fromOffset(92, 22)
modeBtn.Position = UDim2.new(1, -100, 0, 6)
modeBtn.BackgroundColor3 = Color3.fromRGB(60, 70, 96)
modeBtn.BorderSizePixel = 0
modeBtn.Font = Enum.Font.GothamBold
modeBtn.TextSize = 13
modeBtn.TextColor3 = Color3.fromRGB(235, 238, 245)
modeBtn.Text = "คำ: ยาว"
modeBtn.Parent = panel
Instance.new("UICorner", modeBtn).CornerRadius = UDim.new(0, 6)
modeBtn.MouseButton1Click:Connect(function()
	e.order = ORDER_NEXT[e.order] or "long"
	sv()
	st.needBuild = st.letters ~= nil
	dirty = true
end)

local list = Instance.new("ScrollingFrame")
list.BackgroundTransparency = 1
list.BorderSizePixel = 0
list.Position = UDim2.fromOffset(10, 50)
list.Size = UDim2.new(1, -20, 0, 0)
list.ScrollBarThickness = 4
list.ScrollingDirection = Enum.ScrollingDirection.Y
list.AutomaticCanvasSize = Enum.AutomaticSize.Y
list.CanvasSize = UDim2.new()
list.Parent = panel
local grid = Instance.new("UIGridLayout", list)
grid.CellSize = UDim2.new(0.5, -4, 0, 30)
grid.CellPadding = UDim2.fromOffset(8, 6)
grid.SortOrder = Enum.SortOrder.LayoutOrder

do -- drag by the header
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
	b.BackgroundColor3 = Color3.fromRGB(38, 42, 52)
	b.BorderSizePixel = 0
	b.Font = Enum.Font.GothamMedium
	b.TextSize = 15
	b.TextTruncate = Enum.TextTruncate.AtEnd
	b.Parent = list
	Instance.new("UICorner", b).CornerRadius = UDim.new(0, 6)
	b.MouseButton1Click:Connect(function()
		local w = b:GetAttribute("Word")
		if w then task.spawn(function() restoreCaps(); send(w); dirty = true end) end
	end)
	buttons[i] = b
	return b
end

for i = 1, 50 do button(i).Visible = false end   -- made up front, on the script's own thread

local function refresh()
	restoreCaps()
	modeBtn.Text = "คำ: " .. (ORDER_NAME[e.order] or "ยาว")
	panel.Visible = e.helper and (st.letters ~= nil or st.inMatch)
	if not panel.Visible then return end
	if not st.letters then
		head.Text = "ตัวช่วยหาคำ"
		sub.Text = "รอรอบใหม่ · " .. st.listInfo
		for _, b in ipairs(buttons) do b.Visible = false end
		list.Size = UDim2.new(1, -20, 0, 0)
		panel.Size = UDim2.fromOffset(300, 52)
		return
	end
	head.Text = ("ตัวอักษร: %s  ·  รอบ %d/%d"):format(table.concat(st.letters, " + "), st.round, st.rounds)
	local left = math.max(0, math.floor(st.endsAt - now()))
	sub.Text = ("%d วิ · เช็คผ่านแล้ว %d คำ · สีเขียว = ชัวร์ · กดคำเพื่อส่ง"):format(left, st.verified + (st.nKnown or 0))
	local pick = {}
	if e.order == "best" then
		local scored = {}
		for w, p in pairs(st.pts) do if not st.sent[w] then scored[#scored + 1] = w end end
		table.sort(scored, function(a, b) return st.pts[a] > st.pts[b] end)
		for _, w in ipairs(scored) do
			if #pick >= e.count then break end
			pick[#pick + 1] = w
		end
		for _, w in ipairs(st.cands) do
			if #pick >= e.count then break end
			if not st.pts[w] and not learned.bad[w] and not st.sent[w] and not extra[w] and not st.gen[w] then pick[#pick + 1] = w end
		end
	elseif e.order == "family" then
		for _, w in ipairs(st.cands) do
			if #pick >= e.count then break end
			local unsure = (st.gen[w] or extra[w]) and not learned.ok[w]
			if not learned.bad[w] and not st.sent[w] and not unsure then pick[#pick + 1] = w end
		end
	else
		for _, w in ipairs(st.cands) do
			if #pick >= e.count then break end
			if learned.ok[w] and not st.sent[w] then pick[#pick + 1] = w end
		end
		for _, w in ipairs(st.cands) do
			if #pick >= e.count then break end
			if not learned.ok[w] and not learned.bad[w] and not st.sent[w] and not extra[w] then pick[#pick + 1] = w end
		end
	end
	local shown = 0
	for _, w in ipairs(pick) do
		shown += 1
		local b = button(shown)
		b.Visible = true
		b:SetAttribute("Word", w)
		if st.pts[w] then
			b.Text = ("%s +%d"):format(w, st.pts[w])
		else
			b.Text = learned.ok[w] and ("%s · %d"):format(w, utf8.len(w) or 0) or ("%s ?"):format(w)
		end
		local tier = st.tier[w] or 0
		b.TextColor3 = tier >= 3 and Color3.fromRGB(255, 205, 90) or (learned.ok[w] and Color3.fromRGB(120, 230, 140) or Color3.fromRGB(150, 154, 166))
	end
	for i = shown + 1, #buttons do buttons[i].Visible = false end
	local rows = math.min(math.ceil(shown / 2), 10)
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
			local ok, err = pcall(refresh)
			if not ok then st.err = tostring(err) end
		end
		task.wait(0.05)
	end
end)

-- ------------------------------------------------------------------ teardown
task.spawn(function()
	while alive() do task.wait(1) end
	for _, c in ipairs(conns) do pcall(function() c:Disconnect() end) end
	pcall(function() panelGui:Destroy() end)
	pcall(writefile, LF, HS:JSONEncode(learned))
end)

-- ------------------------------------------------------------------ UI
restoreCaps()
local okL, Lib = pcall(function()
	local src = getgenv().__TS_MACLIB or game:HttpGet("https://github.com/biggaboy212/Maclib/releases/latest/download/maclib.txt")
	return loadstring(src)()
end)
if not okL or not Lib then warn("[ThaiLettersBattle] MacLib failed: " .. tostring(Lib)) return end
if not alive() then return end
restoreCaps()
local Win = Lib:Window({Title = "Thai Letters Battle", Subtitle = "ตัวช่วยหาคำ", DragStyle = 1, ShowUserInfo = true, AcrylicBlur = false})
getgenv().__TLBW = Win
local TG = Win:TabGroup()
local Main = TG:Tab({Name = "หาคำ", Image = "rbxassetid://10723346959"})
local Settings = TG:Tab({Name = "Settings", Image = "rbxassetid://10734950309"})
local function toggle(sec, name, key, flag)
	sec:Toggle({Name = name, Default = e[key], Callback = function(v) e[key] = v; sv(); dirty = true end}, flag)
end
local function dropdown(sec, name, key, flag, opts)
	local labels, byLabel, def = {}, {}, 1
	for i, o in ipairs(opts) do labels[i] = o[1]; byLabel[o[1]] = o[2]; if o[2] == e[key] then def = i end end
	restoreCaps()
	sec:Dropdown({Name = name, Multi = false, Required = true, Options = labels, Default = def, Callback = function(v)
		if type(v) == "table" then
			for k, on in pairs(v) do if type(k) == "number" and type(on) == "string" then v = on break elseif on == true then v = k break end end
		end
		if byLabel[v] ~= nil then
			e[key] = byLabel[v]; sv()
			if key == "order" then st.needBuild = st.letters ~= nil end
			dirty = true
		end
	end}, flag)
end

local ML = Main:Section({Side = "Left"})
ML:Header({Text = "ตัวช่วยหาคำ"})
toggle(ML, "เปิดกล่องแนะนำคำ (กดคำเพื่อส่ง)", "helper", "TLBHelper")
dropdown(ML, "เรียงคำแบบ", "order", "TLBOrder", {{"คำต่อยอด (ทหาร → ทหารบก ทหารเรือ)", "family"}, {"แต้มสูงสุด (เช็คกับเซิร์ฟเวอร์)", "best"}, {"สั้นก่อน (พิมพ์ไว)", "short"}, {"ยาวก่อน (คะแนนเยอะ)", "long"}, {"ผสม ยาว + สั้น", "mix"}})
dropdown(ML, "จำนวนคำที่โชว์", "count", "TLBCount", {{"20 คำ", 20}, {"12 คำ", 12}, {"8 คำ", 8}, {"30 คำ (เลื่อนดูได้)", 30}, {"50 คำ (เลื่อนดูได้)", 50}})
ML:Label({Text = "สีเขียว +แต้ม = เซิร์ฟเวอร์ยืนยันว่าผ่าน และบอกแต้มที่จะได้จริงตอนนี้\nสีทอง = คำแรร์ (แต้มคูณ)\nสีเทา ? = ยังไม่ได้เช็ค · กดคำเพื่อส่ง\nปุ่มบนกล่อง: ต่อยอด → แต้มสูง → สั้น → ยาว → ผสม"})

local MR = Main:Section({Side = "Right"})
MR:Header({Text = "สถานะ"})
local stLbl = MR:Label({Text = "-"})

local S = Settings:Section({Side = "Left"})
S:Header({Text = "ทั่วไป"})
pcall(function() S:Keybind({Name = "ซ่อน / โชว์หน้าต่าง", Default = Enum.KeyCode.RightShift, onBinded = function(k) pcall(function() Win:SetKeybind(k) end) end}, "TLBKey") end)
S:Label({Text = "ตั้งค่าเซฟที่: " .. SF .. "\nคำที่เรียนรู้: " .. LF})
pcall(function() Win:SetKeybind(Enum.KeyCode.RightShift) end)
pcall(function() Main:Select() end)

task.spawn(function()
	while alive() do
		pcall(function()
			local na, nb = 0, 0
			for _ in pairs(learned.ok) do na += 1 end
			for _ in pairs(learned.bad) do nb += 1 end
			stLbl:UpdateName(("%s\n\nตัวอักษร: %s\nรอบ: %d/%d\nส่งล่าสุด: %s\n\nได้คำ %d คำ · %d คะแนน · โดนตีกลับ %d\n\nคำที่เซิร์ฟเวอร์ให้ผ่าน %d · ไม่มีในพจนานุกรม %d"):format(
				st.listInfo, st.letters and table.concat(st.letters, " + ") or "-", st.round, st.rounds, st.lastPick,
				st.found, st.points, st.rejected, na, nb))
		end)
		task.wait(1)
	end
end)
