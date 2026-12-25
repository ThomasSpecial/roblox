-- [🥊] Build a Muay Thai Gym (placeId 140386775252120, universe 10779741448)
-- Auto Roll (no 200-pull / idle stop), Auto Sign by rarity / tree tier with a fixed cash floor, Auto Plant,
-- Auto Break, Auto Vault, Auto Fight, Auto Loop Blue Gate. MacLib window, RightShift toggles it, settings persist (MuayThaiGym/state_<userId>.json).
--
-- How the game works (read from the client 2026-12-25, place version 1542):
--   ClientStore = PlayerScripts.Client.State.ClientStore: GetProfile() (Currencies.Baht, Inventory.BananaTrees,
--     Camp.VaultBaht, WaveProgress), GetLeverPreviews() = the 5 candidate slots {CandidateId, Rarity, BananaTierId,
--     SignCostBaht, DisplayName, SlotIndex, ...}.
--   Remotes.PullTryoutLever:FireServer() (free, server cooldown LeverOddsConfig.MinPullCooldownSeconds = 2.2 s,
--     must stand within MaxInteractDistanceStuds = 36 of CampPlot_N.TryoutLever.LeverBase).
--     Reply LeverPullResult {Success, Reason, Candidate, Candidates}. Reason "VisitorWouldLeave" = the roll would push
--     out an Epic+ candidate (PreciousMinRarity); firing again confirms it.
--   Remotes.SignLeverCandidate:FireServer(CandidateId) buys the candidate as a banana tree for SignCostBaht.
--   Remotes.RequestBananaTreeAction:FireServer("Plant", TreeId, nil, nil, slotIndex) / ("Break", ownedTreeId, baseTierId).
--     Planted trees: player attribute BananaPlantedTreesJson {Planted = {[id] = {BaseTierId, FinalTierId, ReadyAt, SlotIndex}}}.
--   Remotes.CollectCampVault:FireServer() -> ActionResult {Success, Reason = "VaultCollected"} (verified 2026-12-25).

getgenv().__MTG = (getgenv().__MTG or 0) + 1
local G = getgenv().__MTG
pcall(function() if getgenv().__MTGW then getgenv().__MTGW:Unload() end end)
local function alive() return getgenv().__MTG == G end

local setIdentity = setthreadidentity or set_thread_identity or setidentity or setthreadcontext
local function restoreCaps() pcall(function() if setIdentity then setIdentity(8) end end) end

local Players = game:GetService("Players")
local RS = game:GetService("ReplicatedStorage")
local HS = game:GetService("HttpService")
local plr = Players.LocalPlayer

local Client = plr:WaitForChild("PlayerScripts"):WaitForChild("Client")
local CS = require(Client:FindFirstChild("ClientStore", true))
local BIC = require(Client:FindFirstChild("BaseInteractionController", true))
local Patch = require(Client:FindFirstChild("BananaTreePatchController", true))
local FightPC = nil
pcall(function() FightPC = require(Client:FindFirstChild("FightPlaybackController", true)) end)
local NetClient = nil
pcall(function() NetClient = require(Client:FindFirstChild("NetworkClient", true)) end)
local Config = RS:WaitForChild("Shared"):WaitForChild("Config")
local LeverCfg = require(Config.LeverOddsConfig)
local TreeCfg = require(Config.BananaTreeConfig)
local Remotes = RS:WaitForChild("Remotes")
restoreCaps()

local RARITIES = LeverCfg.RarityOrder
local RAR_RANK = {}
for i, r in ipairs(RARITIES) do RAR_RANK[r] = i end
local TIERS = TreeCfg.CoreTierOrder
local TIER_RANK = {}
for i, t in ipairs(TreeCfg.TierOrder) do TIER_RANK[t] = i end
local PULL_CD = (tonumber(LeverCfg.MinPullCooldownSeconds) or 2.2) + 0.08
local LEVER_RANGE = (tonumber(LeverCfg.MaxInteractDistanceStuds) or 36) - 3
local MAX_TREES = tonumber(TreeCfg.MaxOwnedTrees) or 200

local RAR_TH = {Common = "ธรรมดา", Uncommon = "ไม่ธรรมดา", Rare = "แรร์", Epic = "เอพิค", Legend = "ตำนาน",
	Mythic = "มิธิค", Divine = "เทพ", Celestial = "สวรรค์", Transcendent = "เหนือชั้น", Eternal = "นิรันดร์"}

-- ------------------------------------------------------------------ settings
local SF = ("MuayThaiGym/state_%d.json"):format(plr.UserId)
local DEFAULTS = {
	rollOn = false, rollProtect = "", rollFar = false, rollProtectOneIn = 0,
	signOn = false, signRars = {}, signTiers = {}, signBoth = false, signKeepPct = 50, signMaxEach = 0,
	signOneIn = 0, signStopAfter = false,
	plantOn = false, plantTiers = {}, breakOn = false, breakTiers = {},
	vaultOn = false, vaultEvery = 30, antiAfk = false,
	fightOn = false, fightMode = "push", fightDelay = 3, fightRespectStop = true,
	gateOn = false, gateLevel = "board", gateOnLoss = "retry", gateDelay = 2,
}
local e = {}
pcall(function() if isfile and isfile(SF) then local t = HS:JSONDecode(readfile(SF)); if type(t) == "table" then e = t end end end)
for k, v in pairs(DEFAULTS) do if e[k] == nil then e[k] = v end end
e.signOn = false -- spends Baht: never resume on load
local function sv()
	pcall(function()
		if makefolder and not isfolder("MuayThaiGym") then makefolder("MuayThaiGym") end
		writefile(SF, HS:JSONEncode(e))
	end)
end

-- ------------------------------------------------------------------ helpers
local function short(n)
	n = tonumber(n) or 0
	local units = {"", "K", "M", "B", "T", "Qa", "Qi", "Sx", "Sp", "Oc", "No", "Dc"}
	local i = 1
	while math.abs(n) >= 1000 and i < #units do n = n / 1000; i += 1 end
	if i == 1 then return tostring(math.floor(n)) end
	return ("%.2f%s"):format(n, units[i])
end
local function profile() local ok, p = pcall(CS.GetProfile); return ok and p or nil end
local function baht() local p = profile(); return p and p.Currencies and tonumber(p.Currencies.Baht) or 0 end
local function hrp() local c = plr.Character; return c and c:FindFirstChild("HumanoidRootPart") end
local function lever()
	local ok, _, l = pcall(BIC.GetOwnedPlotAndLever)
	return ok and l or nil
end
local function leverDist()
	local l, h = lever(), hrp()
	if not (l and h) then return math.huge end
	return (l.Position - h.Position).Magnitude
end
local function fire(name, ...)
	local r = Remotes:FindFirstChild(name)
	if r then r:FireServer(...) return true end
	return false
end
local function setOf(list) local s = {} for _, v in ipairs(list or {}) do s[v] = true end return s end
local function rarTh(r) return (RAR_TH[r] or tostring(r)) end
-- "200B", "6M", "6,000,000", "1.5T", "1e12" -> number (0 = off)
local SUFFIX = {K = 1e3, M = 1e6, B = 1e9, T = 1e12, QA = 1e15, QI = 1e18}
local function parseAmount(txt)
	txt = tostring(txt or ""):upper():gsub("[,%s_]", "")
	if txt == "" then return 0 end
	local num, suf = txt:match("^([%d%.]+[E]?[%+%-]?%d*)(%a*)$")
	local n = tonumber(num or "")
	if not n then return nil end
	if suf ~= "" then
		if not SUFFIX[suf] then return nil end
		n *= SUFFIX[suf]
	end
	return math.max(0, n)
end
local function oneIn(c) return tonumber(c and c.ChanceOneIn) or 0 end

local function newLog() return {} end
local function push(log, line)
	table.insert(log, 1, os.date("%H:%M:%S ") .. line)
	while #log > 8 do table.remove(log) end
end

-- ------------------------------------------------------------------ state
local rst = {status = "ปิดอยู่", rolls = 0, confirms = 0, held = 0, lastPull = 0, visitorAt = 0, last = "-", log = newLog()}
local sst = {status = "ปิดอยู่", signs = 0, spent = 0, tries = {}, recent = {}, floor = nil, log = newLog(), err = "-"}
local tst = {status = "ปิดอยู่", plants = 0, breaks = 0, tried = {}, log = newLog()}
local vst = {status = "ปิดอยู่", collects = 0, got = 0, last = 0}
local gst = {status = "ปิดอยู่", active = false, startedAt = 0, endedAt = 0, lastFire = 0, wins = 0, losses = 0,
	medals = 0, down = 0, halt = false, denied = "-", level = nil, log = newLog()}
local fst = {status = "ปิดอยู่", starts = 0, stops = 0, idleSince = nil, last = 0, wasActive = false, fns = nil,
	why = "-", log = newLog()}
getgenv().__MTGDBG = {e = e, rst = rst, sst = sst, tst = tst, vst = vst, fst = fst, gst = gst}

-- ---------------------------------------------------------------- listeners
local conns = {}
local function on(name, fn)
	local r = Remotes:FindFirstChild(name)
	if r then conns[#conns + 1] = r.OnClientEvent:Connect(fn) end
end
on("LeverPullResult", function(res)
	if type(res) ~= "table" then return end
	if res.Success then
		rst.rolls += 1
		local c = res.Candidate
		if type(c) == "table" then
			rst.last = ("%s · %s · ต้น %s · %s฿"):format(tostring(c.DisplayName), rarTh(c.Rarity), tostring(c.BananaTierId), short(c.SignCostBaht))
			if RAR_RANK[c.Rarity] and RAR_RANK[c.Rarity] >= (RAR_RANK.Legend or 99) then push(rst.log, "ได้ " .. rst.last) end
		end
	elseif res.Reason == "VisitorWouldLeave" then
		rst.visitorAt = os.clock()
	end
end)
on("ActionResult", function(res)
	if type(res) ~= "table" then return end
	local reason = tostring(res.Reason or "")
	if reason == "VaultCollected" then vst.collects += 1 end
	if reason:find("Sign") or reason:find("Tree") or reason:find("Bag") then
		if not res.Success then sst.err = reason end
	end
end)
on("CurrencyDelta", function(d)
	if type(d) == "table" and tostring(d.Source):find("Vault") and d.DeltaCurrency == "Baht" then
		vst.got += tonumber(d.DeltaAmount) or 0
	end
end)

-- -------------------------------------------------------------- Auto Roll
-- One pull re-rolls every slot (Candidates has SlotLevel entries, TotalPulls += SlotLevel), so a confirmed pull
-- loses all 5 trees on the pedestal. Return the one worth stopping for, if any.
local signWanted -- set below, used by roll to avoid confirming away a tree the sign loop still wants
local function atRisk()
	local ok, prev = pcall(CS.GetLeverPreviews)
	if not ok or type(prev) ~= "table" then return nil end
	local protect = e.rollProtect ~= "" and RAR_RANK[e.rollProtect]
	local best
	for _, c in pairs(prev) do
		if type(c) == "table" then
			local keep = (protect and (RAR_RANK[c.Rarity] or 0) >= protect)
				or ((tonumber(e.rollProtectOneIn) or 0) > 0 and oneIn(c) >= e.rollProtectOneIn)
				or (signWanted and signWanted(c))
			if keep and (not best or (RAR_RANK[c.Rarity] or 0) > (RAR_RANK[best.Rarity] or 0)) then best = c end
		end
	end
	return best
end

task.spawn(function()
	while alive() do
		if e.rollOn then
			local d = leverDist()
			local now = os.clock()
			if d > LEVER_RANGE then
				rst.status = ("อยู่ไกลคันโยก %d studs (ต้องไม่เกิน %d) · กด 'เดินไปคันโยก'"):format(math.floor(math.min(d, 9999)), LEVER_RANGE)
			elseif now - rst.visitorAt < 1.5 and rst.visitorAt > rst.lastPull - 0.01 then
				-- the last pull was refused because an Epic+ tree would leave: confirm or hold
				local c = atRisk()
				if c then
					rst.status = ("หยุดรอ: ต้น %s (%s · 1 in %s · %s฿) จะหายถ้าสุ่มต่อ · ซื้อหรือปล่อยเอง"):format(
						tostring(c.DisplayName), rarTh(c.Rarity), short(oneIn(c)), short(c.SignCostBaht))
					rst.held += 1
					rst.visitorAt = now
				elseif now - rst.lastPull >= 0.25 then
					rst.lastPull = now
					rst.visitorAt = 0
					rst.confirms += 1
					fire("PullTryoutLever")
					rst.status = "สุ่มอยู่ (ยืนยันสุ่มทับ)"
				end
			elseif now - rst.lastPull >= PULL_CD then
				rst.lastPull = now
				fire("PullTryoutLever")
				rst.status = "สุ่มอยู่"
			end
		else
			rst.status = "ปิดอยู่"
		end
		task.wait(0.1)
	end
end)

-- -------------------------------------------------------------- Auto Sign
local function pendingSpend()
	local now, sum = os.clock(), 0
	for i = #sst.recent, 1, -1 do
		local r = sst.recent[i]
		if now - r[1] > 4 then table.remove(sst.recent, i) else sum += r[2] end
	end
	return sum
end
function sst.setFloor()
	sst.floor = baht() * math.clamp(tonumber(e.signKeepPct) or 0, 0, 99) / 100
end
local function matches(c)
	if type(c) ~= "table" then return false end
	local rs, ts = setOf(e.signRars), setOf(e.signTiers)
	local minOne = tonumber(e.signOneIn) or 0
	local hasR, hasT, hasO = next(rs) ~= nil, next(ts) ~= nil, minOne > 0
	if not hasR and not hasT and not hasO then return false end
	local okR, okT, okO = rs[c.Rarity] == true, ts[c.BananaTierId] == true, oneIn(c) >= minOne
	if e.signBoth then return (not hasR or okR) and (not hasT or okT) and (not hasO or okO) end
	return (hasR and okR) or (hasT and okT) or (hasO and okO)
end
signWanted = function(c) return e.signOn and matches(c) end
getgenv().__MTGDBG.matches, getgenv().__MTGDBG.parseAmount, getgenv().__MTGDBG.atRisk = matches, parseAmount, atRisk

task.spawn(function()
	while alive() do
		if e.signOn then
			if not sst.floor then sst.setFloor() end
			local p = profile()
			local bag = p and p.Inventory and p.Inventory.BananaTrees or {}
			local ok, prev = pcall(CS.GetLeverPreviews)
			local cash = baht() - pendingSpend()
			if #bag >= MAX_TREES then
				sst.status = ("กระเป๋าต้นไม้เต็ม (%d/%d) · ปลูกหรือลบก่อน"):format(#bag, MAX_TREES)
			elseif leverDist() > LEVER_RANGE then
				sst.status = "อยู่ไกลคันโยก (ต้องยืนใกล้คันโยกถึงจะซื้อได้)"
			elseif not (next(setOf(e.signRars)) or next(setOf(e.signTiers)) or (tonumber(e.signOneIn) or 0) > 0) then
				sst.status = "ยังไม่ได้เลือกแรร์ ชนิดต้น หรือ 1 in"
			else
				local waiting
				sst.status = "รอต้นที่ตรงเป้า"
				for _, c in pairs(ok and prev or {}) do
					if matches(c) and c.CandidateId then
						local cost = tonumber(c.SignCostBaht) or math.huge
						local t = sst.tries[c.CandidateId] or {n = 0, at = 0}
						local spare = cash - (sst.floor or 0)
						if e.signMaxEach > 0 and cost > e.signMaxEach then
							waiting = ("ข้าม %s: ราคา %s฿ เกินเพดานต่อต้น"):format(tostring(c.DisplayName), short(cost))
						elseif cost > spare then
							waiting = ("รอเงิน: %s (%s) ราคา %s฿ · ใช้ได้ %s฿"):format(tostring(c.DisplayName), rarTh(c.Rarity), short(cost), short(math.max(spare, 0)))
						elseif t.n < 3 and os.clock() - t.at > 2 then
							t.n += 1
							t.at = os.clock()
							sst.tries[c.CandidateId] = t
							table.insert(sst.recent, {os.clock(), cost})
							cash -= cost
							fire("SignLeverCandidate", c.CandidateId)
							if t.n == 1 then
								sst.signs += 1
								sst.spent += cost
								push(sst.log, ("ซื้อ %s · %s · 1 in %s · ต้น %s · %s฿"):format(tostring(c.DisplayName), rarTh(c.Rarity),
									short(oneIn(c)), tostring(c.BananaTierId), short(cost)))
								if e.signStopAfter then
									e.rollOn, e.signOn = false, false
									sv()
									push(sst.log, "ได้ตัวที่ตั้งไว้แล้ว: ปิด Auto Roll + Auto ซื้อ")
									if sst.onStop then task.spawn(sst.onStop) end
								end
							end
						end
					end
				end
				if waiting then sst.status = waiting end
			end
		else
			sst.status = "ปิดอยู่"
		end
		task.wait(0.25)
	end
end)

-- ------------------------------------------------------- Auto Plant / Break
local function patchSlots()
	local ok, f = pcall(debug.getupvalue, Patch.GetNearestPlantSpot, 1)
	if not ok or type(f) ~= "function" then return nil end
	for i = 1, 8 do
		local ok2, v = pcall(debug.getupvalue, f, i)
		if ok2 and type(v) == "table" then
			local _, first = next(v)
			if type(first) == "table" and first.WorldCFrame ~= nil and first.SlotIndex ~= nil then return v end
		end
	end
	return nil
end
local function planted()
	local ok, t = pcall(function() return HS:JSONDecode(plr:GetAttribute("BananaPlantedTreesJson") or "{}") end)
	return ok and type(t) == "table" and type(t.Planted) == "table" and t.Planted or {}
end
local function tierAllowed(list, tier)
	local s = setOf(list)
	return next(s) == nil or s[tier] == true
end

task.spawn(function()
	while alive() do
		local now = os.clock()
		local pl = planted()
		if e.plantOn then
			local slots = patchSlots()
			local used = {}
			for _, info in pairs(pl) do if info.SlotIndex then used[info.SlotIndex] = true end end
			local free = {}
			for _, s in pairs(slots or {}) do
				if s.SlotIndex and not used[s.SlotIndex] and not s.IsHatching and s.OwnedTreeId == nil
					and (s.Tree == nil or s.IsBroken) then
					free[#free + 1] = s.SlotIndex
				end
			end
			table.sort(free)
			local p = profile()
			local bag = {}
			for _, t in ipairs(p and p.Inventory and p.Inventory.BananaTrees or {}) do
				if t.TreeId and t.PlantedSlotIndex == nil and pl[t.TreeId] == nil and tierAllowed(e.plantTiers, t.TierId)
					and now - (tst.tried[t.TreeId] or 0) > 6 then
					bag[#bag + 1] = t
				end
			end
			table.sort(bag, function(a, b)
				local ta, tb = TIER_RANK[a.TierId] or 0, TIER_RANK[b.TierId] or 0
				if ta ~= tb then return ta > tb end
				return (RAR_RANK[a.Rarity] or 0) > (RAR_RANK[b.Rarity] or 0)
			end)
			if not slots then
				tst.status = "หาช่องปลูกไม่เจอ"
			elseif #free == 0 then
				tst.status = ("ช่องเต็ม · ในกระเป๋ารอปลูก %d ต้น"):format(#bag)
			elseif #bag == 0 then
				tst.status = ("ว่าง %d ช่อง · ไม่มีต้นที่ตรงตัวกรองในกระเป๋า"):format(#free)
			else
				local t, slot = bag[1], free[1]
				tst.tried[t.TreeId] = now
				fire("RequestBananaTreeAction", "Plant", t.TreeId, nil, nil, slot)
				tst.plants += 1
				push(tst.log, ("ปลูก %s (%s) ช่อง %d"):format(tostring(t.TierId), rarTh(t.Rarity), slot))
				tst.status = "กำลังปลูก"
			end
		end
		if e.breakOn then
			local st = workspace:GetServerTimeNow()
			local waitMin = math.huge
			for id, info in pairs(pl) do
				local ready = tonumber(info.ReadyAt) or math.huge
				local tier = info.BaseTierId or info.FinalTierId
				if tierAllowed(e.breakTiers, info.FinalTierId or tier) then
					if st >= ready then
						if now - (tst.tried["b" .. id] or 0) > 10 then
							tst.tried["b" .. id] = now
							fire("RequestBananaTreeAction", "Break", id, tier)
							tst.breaks += 1
							push(tst.log, ("เตะต้น %s ช่อง %s"):format(tostring(info.FinalTierId or tier), tostring(info.SlotIndex)))
						end
					else
						waitMin = math.min(waitMin, ready - st)
					end
				end
			end
			if not e.plantOn then
				tst.status = waitMin < math.huge and ("ต้นถัดไปสุกใน %d วิ"):format(math.ceil(waitMin)) or "ไม่มีต้นที่ตรงตัวกรองบนแปลง"
			end
		end
		if not e.plantOn and not e.breakOn then tst.status = "ปิดอยู่" end
		task.wait(1)
	end
end)

-- -------------------------------------------------------------- Auto Vault
task.spawn(function()
	while alive() do
		if e.vaultOn then
			local p = profile()
			local v = p and p.Camp and tonumber(p.Camp.VaultBaht) or 0
			local left = (tonumber(e.vaultEvery) or 30) - (os.clock() - vst.last)
			if left <= 0 and v > 0 then
				vst.last = os.clock()
				fire("CollectCampVault")
			end
			vst.status = ("ในตู้ %s฿ · เก็บรอบถัดไปใน %d วิ"):format(short(v), math.max(0, math.ceil(left)))
		else
			vst.status = "ปิดอยู่"
		end
		task.wait(1)
	end
end)

-- -------------------------------------------------------------- Auto Fight
-- Presses the game's own FIGHT (requestNextWaveFight) or farm (requestFarm) handler from UIController whenever the
-- game's auto wave has dropped, so HUD state, corner call and server auto-continue behave exactly like a real click.
local MODE_TH = {push = "ปุ่ม FIGHT (ดันเวฟถัดไป)", farm = "ฟาร์มเวฟเงินดี"}
local function fightFns()
	if fst.fns and fst.fns.push and fst.fns.farm then return fst.fns end
	local found = {}
	for _, fn in ipairs(getgc(false)) do
		if type(fn) == "function" and islclosure(fn) then
			local ok, name, src = pcall(debug.info, fn, "ns")
			if ok and type(src) == "string" and src:find("UIController", 1, true) then
				if name == "requestNextWaveFight" then found.push = fn elseif name == "requestFarm" then found.farm = fn end
			end
		end
	end
	fst.fns = found
	return found
end
local function autoWaveOn() local ok, v = pcall(CS.IsAutoWaveActive); return ok and v == true end
local function waveBusy()
	if autoWaveOn() then return true end
	local ok, w = pcall(CS.GetActiveWave)
	return ok and type(w) == "table" and not w.Finished
end
local function stoppedByPlayer()
	if not FightPC or not FightPC.IsStoppedByPlayer then return false end
	local ok, v = pcall(FightPC.IsStoppedByPlayer)
	return ok and v == true
end
local serverStopAt = 0
pcall(function()
	if NetClient and NetClient.OnAutoWaveStopped then
		conns[#conns + 1] = NetClient.OnAutoWaveStopped:Connect(function() serverStopAt = os.clock() end)
	end
end)

task.spawn(function()
	while alive() do
		local active = autoWaveOn()
		if active then fst.playerStopAt = nil end
		if fst.wasActive and not active then
			fst.stops += 1
			if stoppedByPlayer() then fst.playerStopAt = os.clock() end
			fst.why = stoppedByPlayer() and "คุณกดหยุดเอง"
				or (os.clock() - serverStopAt < 3 and "เซิร์ฟเวอร์สั่งหยุดออโต้")
				or "ออโต้เกมหลุดเอง (แพ้ / จบรอบ)"
			push(fst.log, "ออโต้เกมหยุด: " .. fst.why)
		end
		fst.wasActive = active
		if e.fightOn then
			if waveBusy() then
				fst.idleSince = nil
				fst.tries = 0
				fst.status = "กำลังสู้ (ออโต้ของเกมทำงานอยู่)"
			elseif e.fightRespectStop and fst.playerStopAt then
				fst.idleSince = nil
				fst.status = "คุณกดหยุดเองในเกม: รอจนกด FIGHT เองอีกครั้ง"
			else
				fst.idleSince = fst.idleSince or os.clock()
				local left = (tonumber(e.fightDelay) or 3) - (os.clock() - fst.idleSince)
				if left > 0 then
					fst.status = ("ออโต้หลุด: กดสู้ใหม่ใน %d วิ"):format(math.ceil(left))
				elseif os.clock() - fst.last >= ((fst.tries or 0) >= 3 and 15 or 4) then
					fst.last = os.clock()
					fst.tries = (fst.tries or 0) + 1
					local mode = e.fightMode == "farm" and "farm" or "push"
					local fn = fightFns()[mode]
					if fn then
						local ok, err = pcall(fn)
						restoreCaps()
						if ok then
							fst.starts += 1
							push(fst.log, "กด " .. MODE_TH[mode])
						else
							push(fst.log, "กดไม่ได้: " .. tostring(err):sub(1, 60))
						end
					else
						fst.status = "หาปุ่มสู้ของเกมไม่เจอ (เกมอัปเดต?)"
					end
				else
					fst.status = (fst.tries or 0) >= 3 and "กดแล้วเกมไม่เริ่มสู้ (ดูข้อความในเกม) ลองใหม่ทุก 15 วิ" or "กดแล้ว รอเกมเริ่มสู้"
				end
			end
		else
			fst.idleSince = nil
			fst.status = "ปิดอยู่"
		end
		task.wait(0.5)
	end
end)

-- ------------------------------------------------------- Auto Loop Blue Gate
-- Remotes.StartTier9GateBattle:FireServer(level 1..35) = the board's FIGHT button. Server refuses with
-- Tier9GateBattleEvent {Kind = "StartDenied", Reason = "TooFar"} unless you stand within GateMedalConfig.Reach (24)
-- of Workspace.BlueGateStations.BlueGateBoard (verified 2026-12-26). Battle ends with Kind = "End",
-- Outcome = Victory / Defeat / Cancelled, RewardMedals (crystals).
local GateCfg, GateMedalCfg = nil, nil
pcall(function() GateCfg = require(Config.Tier9GateCombatConfig) end)
pcall(function() GateMedalCfg = require(Config.GateMedalConfig) end)
local GATE_MAX = GateCfg and tonumber(GateCfg.MaxGateLevel) or 35
local GATE_REACH = (GateMedalCfg and tonumber(GateMedalCfg.Reach) or 24) - 3
local GATE_RETRIGGER = (GateCfg and tonumber(GateCfg.RetriggerCooldownSeconds) or 3.5) + 0.3
local GATE_TIMEOUT = (GateCfg and tonumber(GateCfg.SessionTimeoutSeconds) or 120) + 15
local function gateName(level)
	local ok, info = pcall(function() return GateCfg.GetGateLevel(level) end)
	if ok and type(info) == "table" and info.Rank then return ("%s Lv.%s"):format(tostring(info.Rank), tostring(info.RankLevel)) end
	return "ด่าน " .. tostring(level)
end
local function gateBoard()
	local st = workspace:FindFirstChild("BlueGateStations")
	local b = st and st:FindFirstChild("BlueGateBoard")
	return b and b:IsA("BasePart") and b or nil
end
local function gateDist()
	local b, h = gateBoard(), hrp()
	if not (b and h) then return math.huge end
	return (Vector2.new(b.Position.X, b.Position.Z) - Vector2.new(h.Position.X, h.Position.Z)).Magnitude
end
local boardRaidFn = nil
local function boardSelected()
	if not boardRaidFn then
		for _, fn in ipairs(getgc(false)) do
			if type(fn) == "function" and islclosure(fn) then
				local ok, name, src = pcall(debug.info, fn, "ns")
				if ok and name == "raid" and type(src) == "string" and src:find("GateWorldSigns", 1, true) then boardRaidFn = fn break end
			end
		end
	end
	if not boardRaidFn then return nil end
	local ok, v = pcall(debug.getupvalue, boardRaidFn, 10)
	v = ok and tonumber(v) or nil
	return (v and v >= 1 and v <= GATE_MAX) and v or nil
end
local function highestCleared()
	local p = profile()
	return p and p.GateProgress and tonumber(p.GateProgress.HighestClearedLevel) or nil
end
local function gateTarget()
	local base
	if e.gateLevel == "board" then base = boardSelected() or highestCleared()
	elseif e.gateLevel == "best" then base = highestCleared()
	else base = tonumber(e.gateLevel) end
	if not base or base < 1 then return nil end
	return math.clamp(math.floor(base) - gst.down, 1, GATE_MAX)
end
local function myPlot() local ok, v = pcall(CS.GetAssignedPlotIndex); return ok and v or nil end
on("Tier9GateBattleEvent", function(ev)
	if type(ev) ~= "table" then return end
	local mine = ev.PlotIndex == nil or ev.PlotIndex == myPlot() or ev.OwnerUserId == plr.UserId
	if ev.Kind == "StartDenied" then
		gst.denied = tostring(ev.Reason)
		if e.gateOn then push(gst.log, "เริ่มไม่ได้: " .. gst.denied) end
	elseif ev.Kind == "Start" and mine then
		gst.active, gst.startedAt = true, os.clock()
	elseif ev.Kind == "End" and mine then
		gst.active, gst.endedAt = false, os.clock()
		local lvl = gst.level and gateName(gst.level) or "?"
		if ev.Outcome == "Victory" then
			gst.wins += 1
			gst.medals += tonumber(ev.RewardMedals) or 0
			push(gst.log, ("ชนะ %s +%s คริสตัล"):format(lvl, tostring(ev.RewardMedals or 0)))
		elseif ev.Outcome == "Defeat" then
			gst.losses += 1
			push(gst.log, "แพ้ " .. lvl)
			if e.gateOn and e.gateOnLoss == "down" then
				gst.down += 1
			elseif e.gateOn and e.gateOnLoss == "stop" then
				gst.halt = true
			end
		else
			push(gst.log, ("จบ %s (%s)"):format(lvl, tostring(ev.Outcome)))
		end
	end
end)
task.spawn(function()
	while alive() do
		if gst.active and os.clock() - gst.startedAt > GATE_TIMEOUT then gst.active = false end
		if e.gateOn then
			local target = gateTarget()
			local d = gateDist()
			if gst.halt then
				gst.status = "หยุดเพราะแพ้ (ปิดแล้วเปิดใหม่เพื่อสู้ต่อ)"
			elseif gst.active then
				gst.status = ("กำลังสู้ %s"):format(gst.level and gateName(gst.level) or "")
			elseif not target then
				gst.status = "ยังไม่รู้ด่าน (เลือกด่านบนป้ายหรือในเมนู)"
			elseif d > GATE_REACH then
				gst.status = ("ต้องยืนใกล้ป้าย Blue Gate (ห่าง %s / ได้ไม่เกิน %d studs)"):format(d < math.huge and tostring(math.floor(d)) or "?", GATE_REACH)
			else
				local now = os.clock()
				local wait = math.max(GATE_RETRIGGER - (now - gst.lastFire), gst.endedAt + (tonumber(e.gateDelay) or 2) - now)
				if wait > 0 then
					gst.status = ("เริ่มรอบถัดไปใน %d วิ · %s"):format(math.ceil(wait), gateName(target))
				else
					gst.lastFire = os.clock()
					gst.level = target
					fire("StartTier9GateBattle", target)
					gst.status = "กดสู้ " .. gateName(target)
				end
			end
		else
			gst.status = "ปิดอยู่"
		end
		task.wait(0.25)
	end
end)

-- ---------------------------------------------------------------- Anti-AFK
pcall(function()
	local VU = game:GetService("VirtualUser")
	conns[#conns + 1] = plr.Idled:Connect(function()
		if not e.antiAfk then return end
		pcall(function()
			VU:CaptureController()
			VU:ClickButton2(Vector2.new())
		end)
	end)
end)

-- ---------------------------------------------------------------------- UI
restoreCaps()
local okL, Lib = pcall(function()
	return loadstring(game:HttpGet("https://github.com/biggaboy212/Maclib/releases/latest/download/maclib.txt"))()
end)
if not okL or not Lib then warn("[MTG] MacLib failed: " .. tostring(Lib)) return end
if not alive() then return end
local Win = Lib:Window({Title = "Build a Muay Thai Gym", Subtitle = "สุ่ม · ซื้อ · ต้นกล้วย", DragStyle = 1, ShowUserInfo = true, AcrylicBlur = false})
getgenv().__MTGW = Win
local TG = Win:TabGroup()
local Tabs = {
	Roll = TG:Tab({Name = "สุ่ม & ซื้อ", Image = "rbxassetid://10723346959"}),
	Tree = TG:Tab({Name = "ต้นกล้วย", Image = "rbxassetid://10723407389"}),
	Fight = TG:Tab({Name = "สู้ (Fight)", Image = "rbxassetid://10734975692"}),
	Gate = TG:Tab({Name = "Blue Gate", Image = "rbxassetid://10723434711"}),
	Farm = TG:Tab({Name = "เงิน", Image = "rbxassetid://10709769841"}),
	Settings = TG:Tab({Name = "Settings", Image = "rbxassetid://10734950309"}),
}
local function setText(lbl, txt) restoreCaps(); pcall(function() lbl:UpdateName(txt) end) end
local function picked(v)
	local out = {}
	for k, on in pairs(type(v) == "table" and v or {}) do
		local label = type(k) == "number" and on or (on and k)
		if type(label) == "string" then out[#out + 1] = label end
	end
	return out
end
local function sectionPreset(sec, name, values, fmt, current, flag, set)
	local opts, def = {}, nil
	for i, v in ipairs(values) do
		opts[i] = fmt(v)
		if v == current then def = i end
	end
	return sec:Dropdown({Name = name, Multi = false, Required = true, Options = opts, Default = def or 1, Callback = function(v)
		local i = table.find(opts, type(v) == "string" and v or picked(v)[1])
		if i then set(values[i]); sv() end
	end}, flag)
end

local rarOpts, rarOf = {}, {}
for _, r in ipairs(RARITIES) do
	local one = LeverCfg.RarityOneIn[r]
	local lbl = ("%s (%s)%s"):format(r, rarTh(r), (one and one > 0) and (" · 1/" .. short(one)) or "")
	rarOpts[#rarOpts + 1] = lbl
	rarOf[lbl] = r
end
local function rarLabels(list)
	local s, out = setOf(list), {}
	for _, lbl in ipairs(rarOpts) do if s[rarOf[lbl]] then out[#out + 1] = lbl end end
	return out
end
local function rarPicked(v)
	local out = {}
	for _, lbl in ipairs(picked(v)) do if rarOf[lbl] then out[#out + 1] = rarOf[lbl] end end
	return out
end
local function tierPicked(v)
	local out = {}
	for _, lbl in ipairs(picked(v)) do if table.find(TIERS, lbl) then out[#out + 1] = lbl end end
	return out
end
local function tierLabels(list)
	local out = {}
	for _, t in ipairs(list or {}) do if table.find(TIERS, t) then out[#out + 1] = t end end
	return out
end

-- ----------------------------------------------------------- tab: roll & sign
local RL = Tabs.Roll:Section({Side = "Left"})
RL:Header({Text = "Auto Roll (สุ่มฟรี)"})
local rollToggle = RL:Toggle({Name = "Auto Roll (สุ่มไม่หยุด ไม่จำกัด 200 ครั้ง)", Default = e.rollOn, Callback = function(v) e.rollOn = v; sv() end}, "MTGRoll")
local protOpts = {"ทิ้งได้หมด (เหมือน Auto ในเกม)"}
local protVals = {""}
for i, r in ipairs(RARITIES) do
	if i >= (RAR_RANK.Epic or 4) then
		protOpts[#protOpts + 1] = ("หยุดถ้าจะเสีย %s ขึ้นไป"):format(r)
		protVals[#protVals + 1] = r
	end
end
RL:Dropdown({Name = "ถ้าสุ่มแล้วต้นดีจะหาย", Multi = false, Required = true, Options = protOpts,
	Default = math.max(1, table.find(protVals, e.rollProtect) or 1), Callback = function(v)
		local i = table.find(protOpts, type(v) == "string" and v or picked(v)[1])
		if i then e.rollProtect = protVals[i]; sv() end
	end}, "MTGProtect")
local function oneInInput(sec, name, key, flag)
	local box
	box = sec:Input({Name = name, Placeholder = "เช่น 200B, 500B, 6M (ว่าง = ปิด)", AcceptedCharacters = "All", Callback = function(txt)
		local n = parseAmount(txt)
		if n == nil then
			restoreCaps()
			pcall(function() box:UpdateText(e[key] > 0 and short(e[key]) or "") end)
			return
		end
		e[key] = n
		sv()
	end}, flag)
	if e[key] > 0 then pcall(function() box:UpdateText(short(e[key])) end) end
	return box
end
oneInInput(RL, "หรือหยุดถ้ามีต้น 1 in ตั้งแต่", "rollProtectOneIn", "MTGProtectOneIn")
RL:Button({Name = "เดินไปคันโยก", Callback = function()
	local l, c = lever(), plr.Character
	local hum = c and c:FindFirstChildOfClass("Humanoid")
	if l and hum then hum:MoveTo(l.Position) end
end})

RL:Header({Text = "Auto ซื้อต้น (ใช้เงิน)"})
local signToggle
signToggle = RL:Toggle({Name = "Auto ซื้อต้นที่ตรงเป้า (ใช้ Baht)", Default = false, Callback = function(v)
	e.signOn = v
	if v then sst.setFloor(); sst.tries = {} end
	sv()
end}, "MTGSign")
sst.onStop = function()
	restoreCaps()
	pcall(function() rollToggle:UpdateState(false) end)
	pcall(function() signToggle:UpdateState(false) end)
end
RL:Dropdown({Name = "1. แรร์ที่จะซื้อ (เลือกได้หลายอัน)", Multi = true, Required = false, Options = rarOpts,
	Default = rarLabels(e.signRars), Callback = function(v) e.signRars = rarPicked(v); sv() end}, "MTGSignRars")
RL:Dropdown({Name = "2. หรือชนิดต้น (เลือกได้หลายอัน)", Multi = true, Required = false, Search = true, Options = TIERS,
	Default = tierLabels(e.signTiers), Callback = function(v) e.signTiers = tierPicked(v); sv() end}, "MTGSignTiers")
oneInInput(RL, "3. หรือ 1 in ตั้งแต่ (ตัวเลข RARITY ในเกม)", "signOneIn", "MTGSignOneIn")
RL:Toggle({Name = "└ ต้องตรงทุกข้อที่เลือก (แรร์ + ชนิดต้น + 1 in)", Default = e.signBoth, Callback = function(v) e.signBoth = v; sv() end}, "MTGSignBoth")
RL:Toggle({Name = "└ ซื้อได้ 1 ต้นแล้วหยุด (ปิด Auto Roll + Auto ซื้อ)", Default = e.signStopAfter, Callback = function(v)
	e.signStopAfter = v; sv()
end}, "MTGSignStop")
sectionPreset(RL, "4. กันเงินไว้ (ไม่เอามาซื้อ)", {0, 25, 50, 75, 90}, function(v) return v == 0 and "ไม่กัน" or (v .. "% ของเงินตอนเปิด") end,
	e.signKeepPct, "MTGKeep", function(v) e.signKeepPct = v; if e.signOn then sst.setFloor() end end)
sectionPreset(RL, "5. ราคาต่อต้นไม่เกิน", {0, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11},
	function(v) return v == 0 and "ไม่จำกัด" or (short(v) .. "฿") end, e.signMaxEach, "MTGMaxEach", function(v) e.signMaxEach = v end)
RL:Label({Text = "สุ่มต้องยืนห่างคันโยกไม่เกิน " .. LEVER_RANGE .. " studs (เกมเช็ค)\n"
	.. "ซื้อ: ดู 5 ช่องบนแท่น ตัวไหนตรงแรร์ ชนิดต้น หรือ 1 in ที่ตั้ง ซื้อทันที\n"
	.. "1 in = เลขใต้คำว่า RARITY ในเกม พิมพ์ได้แบบ 200B / 500B / 1.5T\n"
	.. "เส้นกันเงิน = % ของเงินตอนกดเปิด ไม่ลดตามเงินที่เหลือ\n"
	.. "สุ่ม 1 ครั้ง = เปลี่ยนต้นบนแท่นทั้ง 5 ช่อง\n"
	.. "ถ้าต้นที่ตั้งให้ซื้อยังซื้อไม่ได้ Auto Roll จะไม่สุ่มทับมัน\n"
	.. "ใช้ตัวนี้ให้ปิด Auto Roll ของเกม (คันโยกเกมสุ่มทับให้เอง)"})

local RR = Tabs.Roll:Section({Side = "Right"})
RR:Header({Text = "สถานะ"})
local rollLbl = RR:Label({Text = "-"})
RR:Header({Text = "5 ช่องบนแท่นตอนนี้"})
local prevLbl = RR:Label({Text = "-"})
RR:Header({Text = "ล่าสุด"})
local rollLogLbl = RR:Label({Text = "-"})

-- --------------------------------------------------------------- tab: trees
local TL = Tabs.Tree:Section({Side = "Left"})
TL:Header({Text = "Auto Plant"})
TL:Toggle({Name = "Auto ปลูกต้นจากกระเป๋าลงช่องว่าง", Default = e.plantOn, Callback = function(v) e.plantOn = v; sv() end}, "MTGPlant")
TL:Dropdown({Name = "└ ปลูกเฉพาะชนิด (ไม่เลือก = ทุกชนิด)", Multi = true, Required = false, Search = true, Options = TIERS,
	Default = tierLabels(e.plantTiers), Callback = function(v) e.plantTiers = tierPicked(v); sv() end}, "MTGPlantTiers")
TL:Header({Text = "Auto Break"})
TL:Toggle({Name = "Auto เตะต้นที่สุกแล้ว (ได้นักมวย)", Default = e.breakOn, Callback = function(v) e.breakOn = v; sv() end}, "MTGBreak")
TL:Dropdown({Name = "└ เตะเฉพาะชนิด (ไม่เลือก = ทุกชนิด)", Multi = true, Required = false, Search = true, Options = TIERS,
	Default = tierLabels(e.breakTiers), Callback = function(v) e.breakTiers = tierPicked(v); sv() end}, "MTGBreakTiers")
TL:Label({Text = "ปลูกต้นชนิดสูงสุดก่อน\nเตะผ่าน server ตรงๆ ไม่เล่นท่าเตะ ไม่โชว์ตอนฟักในจอ\nอยากดูตอนฟักต้นแพงเอง ให้ตัดชนิดนั้นออกจากตัวกรองเตะ"})
local TR = Tabs.Tree:Section({Side = "Right"})
TR:Header({Text = "แปลงต้นกล้วย"})
local treeLbl = TR:Label({Text = "-"})
TR:Header({Text = "ล่าสุด"})
local treeLogLbl = TR:Label({Text = "-"})

-- -------------------------------------------------------------- tab: fight
local GL = Tabs.Fight:Section({Side = "Left"})
GL:Header({Text = "Auto Fight"})
GL:Toggle({Name = "Auto Fight (ออโต้เกมหลุดเมื่อไหร่ กดสู้ใหม่ให้)", Default = e.fightOn, Callback = function(v)
	e.fightOn = v; fst.idleSince = nil; fst.tries = 0; fst.playerStopAt = nil; sv()
end}, "MTGFight")
local modeVals = {"push", "farm"}
sectionPreset(GL, "กดปุ่มไหน", modeVals, function(v) return MODE_TH[v] end, e.fightMode, "MTGFightMode", function(v) e.fightMode = v end)
sectionPreset(GL, "รอก่อนกดสู้ใหม่", {1, 3, 5, 10, 30}, function(v) return v .. " วิ" end, e.fightDelay, "MTGFightDelay",
	function(v) e.fightDelay = v end)
GL:Toggle({Name = "ถ้ากดหยุดเองในเกม (หลังเปิดตัวนี้) ไม่ต้องกดสู้ต่อ", Default = e.fightRespectStop, Callback = function(v)
	e.fightRespectStop = v; sv()
end}, "MTGFightStop")
GL:Button({Name = "กดสู้ตอนนี้", Callback = function()
	local mode = e.fightMode == "farm" and "farm" or "push"
	local fn = fightFns()[mode]
	if fn then pcall(fn); restoreCaps(); push(fst.log, "กด " .. MODE_TH[mode] .. " (กดเอง)") end
end})
GL:Label({Text = "ใช้ปุ่มสู้ของเกมเอง เหมือนคลิก FIGHT จริง\n"
	.. "ปุ่ม FIGHT = สู้เวฟถัดไป แพ้แล้วเกมจะฟาร์มต่อเอง\n"
	.. "ฟาร์ม = สู้เวฟที่เกมเสนอว่าได้เงินดีสุด\n"
	.. "ถ้าขึ้น 'กดแล้วเกมไม่เริ่มสู้' ให้ดูข้อความในเกม (เช่น ต้องเพิ่มพลังค่ายก่อน)"})
local GR = Tabs.Fight:Section({Side = "Right"})
GR:Header({Text = "สถานะ"})
local fightLbl = GR:Label({Text = "-"})
GR:Header({Text = "ล่าสุด"})
local fightLogLbl = GR:Label({Text = "-"})

-- ---------------------------------------------------------- tab: blue gate
local BL = Tabs.Gate:Section({Side = "Left"})
BL:Header({Text = "Auto Loop Blue Gate"})
BL:Toggle({Name = "Auto Loop (จบรอบแล้วกด FIGHT ให้ใหม่)", Default = e.gateOn, Callback = function(v)
	e.gateOn = v; gst.halt = false; gst.down = 0; sv()
end}, "MTGGate")
local lvlVals, lvlOpts = {"board", "best"}, {"ด่านที่เลือกบนป้าย", "ด่านสูงสุดที่ผ่านแล้ว"}
for L = 1, GATE_MAX do
	lvlVals[#lvlVals + 1] = L
	local rec = GateCfg and GateCfg.RecommendedPowerPerBoxer and tonumber(GateCfg.RecommendedPowerPerBoxer[L])
	lvlOpts[#lvlOpts + 1] = ("%s (ด่าน %d)%s"):format(gateName(L), L, rec and (" · แนะนำ " .. short(rec) .. "/ตัว") or "")
end
BL:Dropdown({Name = "ด่าน", Multi = false, Required = true, Search = true, Options = lvlOpts,
	Default = math.max(1, table.find(lvlVals, e.gateLevel) or table.find(lvlVals, tonumber(e.gateLevel)) or 1), Callback = function(v)
		local i = table.find(lvlOpts, type(v) == "string" and v or picked(v)[1])
		if i then e.gateLevel = lvlVals[i]; gst.down = 0; sv() end
	end}, "MTGGateLevel")
sectionPreset(BL, "ถ้าแพ้", {"retry", "down", "stop"}, function(v)
	return ({retry = "สู้ด่านเดิมต่อ", down = "ลดลง 1 ด่านแล้วสู้ต่อ", stop = "หยุด Auto Loop"})[v]
end, e.gateOnLoss, "MTGGateLoss", function(v) e.gateOnLoss = v end)
sectionPreset(BL, "รอหลังจบรอบ", {0, 2, 5, 10}, function(v) return v .. " วิ" end, e.gateDelay, "MTGGateDelay", function(v) e.gateDelay = v end)
BL:Button({Name = "เดินไปป้าย Blue Gate", Callback = function()
	local b, h, c = gateBoard(), hrp(), plr.Character
	local hum = c and c:FindFirstChildOfClass("Humanoid")
	if not (b and h and hum) then return end
	local flat = Vector3.new(h.Position.X - b.Position.X, 0, h.Position.Z - b.Position.Z)
	local dir = flat.Magnitude > 0.1 and flat.Unit or Vector3.new(0, 0, 1)
	hum:MoveTo(Vector3.new(b.Position.X, h.Position.Y, b.Position.Z) + dir * 10)
end})
BL:Label({Text = "ต้องยืนใกล้ป้าย Blue Gate ตลอด (เซิร์ฟเวอร์เช็คระยะ " .. (GATE_REACH + 3) .. " studs)\n"
	.. "ป้ายอยู่ไกลคันโยก ใช้คู่กับ Auto Roll ไม่ได้\n"
	.. "ต้องมีนักมวยบนแท่นก่อน เหมือนกดเอง\n"
	.. "ด่านที่เลือกบนป้าย = ช่องสีเหลืองที่คุณกดบนป้าย"})
local BR = Tabs.Gate:Section({Side = "Right"})
BR:Header({Text = "สถานะ"})
local gateLbl = BR:Label({Text = "-"})
BR:Header({Text = "ล่าสุด"})
local gateLogLbl = BR:Label({Text = "-"})

-- ------------------------------------------------------------- tab: money
local FL = Tabs.Farm:Section({Side = "Left"})
FL:Header({Text = "ตู้เงินค่าย (Vault)"})
FL:Toggle({Name = "Auto เก็บเงินตู้ค่าย", Default = e.vaultOn, Callback = function(v) e.vaultOn = v; sv() end}, "MTGVault")
sectionPreset(FL, "└ เก็บทุก", {15, 30, 60, 120, 300}, function(v) return v .. " วิ" end, e.vaultEvery, "MTGVaultEvery", function(v) e.vaultEvery = v end)
FL:Button({Name = "เก็บตอนนี้", Callback = function() vst.last = os.clock(); fire("CollectCampVault") end})
local FR = Tabs.Farm:Section({Side = "Right"})
FR:Header({Text = "สถานะ"})
local farmLbl = FR:Label({Text = "-"})

-- ----------------------------------------------------------- tab: settings
local S = Tabs.Settings:Section({Side = "Left"})
S:Keybind({Name = "เปิด/ปิด UI", Blacklist = false, Default = Enum.KeyCode.RightShift,
	Callback = function() pcall(function() Win:SetState(not Win:GetState()) end) end}, "MTGToggleUI")
S:Toggle({Name = "Anti-AFK (Roblox เตะคนยืนนิ่ง 20 นาที)", Default = e.antiAfk, Callback = function(v) e.antiAfk = v; sv() end}, "MTGAntiAfk")
S:Label({Text = "ตั้งค่าเซฟที่: " .. SF})

-- ------------------------------------------------------------------ live text
local function prevText()
	local ok, prev = pcall(CS.GetLeverPreviews)
	if not ok or type(prev) ~= "table" then return "-" end
	local rows = {}
	for _, c in pairs(prev) do if type(c) == "table" then rows[#rows + 1] = c end end
	table.sort(rows, function(a, b) return (a.SlotIndex or 0) < (b.SlotIndex or 0) end)
	local out = {}
	for _, c in ipairs(rows) do
		out[#out + 1] = ("%d. %s · %s · 1 in %s · ต้น %s x%s · %s฿%s"):format(c.SlotIndex or 0, tostring(c.DisplayName), rarTh(c.Rarity),
			short(oneIn(c)), tostring(c.BananaTierId), tostring(c.BananaSizeMultiplier or 1), short(c.SignCostBaht), matches(c) and "  ← ตรงเป้า" or "")
	end
	return #out > 0 and table.concat(out, "\n") or "-"
end
local function rollText()
	local d = leverDist()
	return table.concat({
		"สุ่ม: " .. rst.status,
		("สุ่มไป %d ครั้ง · ยืนยันสุ่มทับ %d · ห่างคันโยก %s studs"):format(rst.rolls, rst.confirms, d < math.huge and tostring(math.floor(d)) or "?"),
		"ล่าสุด: " .. rst.last,
		"ซื้อ: " .. sst.status,
		("ซื้อไป %d ต้น · ใช้ %s฿ · เงิน %s฿ · เส้นกันเงิน %s฿"):format(sst.signs, short(sst.spent), short(baht()),
			e.signOn and short(sst.floor or 0) or "-"),
		"Error: " .. sst.err,
	}, "\n")
end
local function treeText()
	local p = profile()
	local bag = p and p.Inventory and p.Inventory.BananaTrees or {}
	local pl = planted()
	local st = workspace:GetServerTimeNow()
	local rows = {}
	for id, info in pairs(pl) do rows[#rows + 1] = info end
	table.sort(rows, function(a, b) return (a.SlotIndex or 0) < (b.SlotIndex or 0) end)
	local out = {tst.status, ("ปลูกไป %d · เตะไป %d · ในกระเป๋า %d/%d"):format(tst.plants, tst.breaks, #bag, MAX_TREES)}
	for _, info in ipairs(rows) do
		local left = (tonumber(info.ReadyAt) or 0) - st
		out[#out + 1] = ("ช่อง %s: %s%s · %s"):format(tostring(info.SlotIndex), tostring(info.FinalTierId or info.BaseTierId),
			info.SizeMultiplier and (" x" .. tostring(info.SizeMultiplier)) or "", left <= 0 and "สุกแล้ว" or (math.ceil(left) .. " วิ"))
	end
	return table.concat(out, "\n")
end
local function farmText()
	local p = profile()
	local wp = p and p.WaveProgress or {}
	local auto = false
	pcall(function() auto = CS.IsAutoWaveActive() end)
	return table.concat({
		"ตู้: " .. vst.status,
		("เก็บไป %d ครั้ง · ได้ %s฿"):format(vst.collects, short(vst.got)),
		("Wave ในเกม: %s · สนาม %s · ดีสุด %s"):format(auto and "ฟาร์มอยู่" or "หยุด", tostring(wp.SelectedArena), tostring(wp.GlobalBestWave)),
	}, "\n")
end

local function gateText()
	local p = profile()
	local gp = p and p.GateProgress or {}
	local t = gateTarget()
	local d = gateDist()
	return table.concat({
		"Auto Loop: " .. gst.status,
		("ด่านที่จะสู้: %s%s"):format(t and (gateName(t) .. " (ด่าน " .. t .. ")") or "-", gst.down > 0 and (" · ลดลงมา " .. gst.down) or ""),
		("ผ่านสูงสุด: %s · คริสตัล %s"):format(highestCleared() and gateName(highestCleared()) or "-", tostring(gp.Medals or "-")),
		("ชนะ %d · แพ้ %d · ได้คริสตัล %d"):format(gst.wins, gst.losses, gst.medals),
		("ห่างป้าย %s studs · ปฏิเสธล่าสุด: %s"):format(d < math.huge and tostring(math.floor(d)) or "?", gst.denied),
	}, "\n")
end
local function fightText()
	local p = profile()
	local wp = p and p.WaveProgress or {}
	local arena = wp.SelectedArena
	local best = arena and wp.BestWaveByArena and wp.BestWaveByArena[arena]
	return table.concat({
		"Auto Fight: " .. fst.status,
		("ออโต้ของเกม: %s"):format(autoWaveOn() and "ทำงาน" or "หยุด"),
		("สนาม %s · ดีสุดในสนามนี้ %s · ดีสุดรวม %s"):format(tostring(arena), tostring(best or "-"), tostring(wp.GlobalBestWave)),
		("กดสู้ให้ %d ครั้ง · ออโต้เกมหยุด %d ครั้ง"):format(fst.starts, fst.stops),
		"หยุดล่าสุดเพราะ: " .. fst.why,
	}, "\n")
end

task.spawn(function()
	while alive() do
		pcall(function() setText(rollLbl, rollText()) end)
		pcall(function() setText(prevLbl, prevText()) end)
		pcall(function()
			local all = {}
			for _, l in ipairs(sst.log) do all[#all + 1] = l end
			for _, l in ipairs(rst.log) do all[#all + 1] = l end
			setText(rollLogLbl, #all > 0 and table.concat(all, "\n") or "-")
		end)
		pcall(function() setText(treeLbl, treeText()) end)
		pcall(function() setText(treeLogLbl, #tst.log > 0 and table.concat(tst.log, "\n") or "-") end)
		pcall(function() setText(farmLbl, farmText()) end)
		pcall(function() setText(fightLbl, fightText()) end)
		pcall(function() setText(fightLogLbl, #fst.log > 0 and table.concat(fst.log, "\n") or "-") end)
		pcall(function() setText(gateLbl, gateText()) end)
		pcall(function() setText(gateLogLbl, #gst.log > 0 and table.concat(gst.log, "\n") or "-") end)
		task.wait(0.5)
	end
end)

restoreCaps()
pcall(function() Tabs.Roll:Select() end)
pcall(function()
	Win.onUnloaded(function()
		for _, c in ipairs(conns) do pcall(function() c:Disconnect() end) end
		if getgenv().__MTG == G then getgenv().__MTG = G + 1 end
	end)
end)
task.spawn(function()
	while alive() do task.wait(1) end
	for _, c in ipairs(conns) do pcall(function() c:Disconnect() end) end
end)
