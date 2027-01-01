-- Multi-game loader -- one link, dispatches by game.PlaceId.
-- Add new games by pushing their script under games/ and adding an entry below.
--
-- Safe to put in an executor's autoexec folder:
--   * autoexec fires before the game has loaded -- PlaceId is still 0 and there is no
--     LocalPlayer yet, which is why friends saw "it doesn't auto execute". We wait.
--   * re-queues itself with queue_on_teleport, so it runs again after a rejoin /
--     server hop / the scripts' own Auto Reconnect (executors don't re-run autoexec
--     on an in-process teleport).
--   * autoexec + the queued copy + a manual execute can all fire in the same server:
--     only the first one loads the game script. Executing it by hand again a minute
--     later reloads our own scripts (closed the window / it came up broken).
--     Force a reload any time with getgenv().TS_RELOAD = true before executing.
--   * says what it's doing on screen: waiting, loaded, or why it couldn't load.
local LOADER_URL = "https://raw.githubusercontent.com/ThomasSpecial/roblox/main/loader.lua"
local genv = (getgenv and getgenv()) or _G

-- small on-screen note (Roblox's own notification). SetCore isn't registered for the first moments of a join, and
-- not every executor may call it, so: retry a little, never error.
local function say(text, secs)
    print("[Loader] " .. text)
    task.spawn(function()
        for _ = 1, 20 do
            local ok = pcall(function()
                game:GetService("StarterGui"):SetCore("SendNotification", {Title = "Script Loader", Text = text, Duration = secs or 5})
            end)
            if ok then return end
            task.wait(0.5)
        end
    end)
end

-- one run per DataModel. Compared against `game` itself, not a plain flag: some
-- executors keep getgenv across a teleport, and a flag would then block the new server.
local queuedRun = genv.__TS_QUEUED == true   -- set by the queue_on_teleport copy below
genv.__TS_QUEUED = nil
if genv.__TS_LOADER_GAME == game and not genv.TS_RELOAD then
    local doneAt = genv.__TS_LOADED_AT
    if queuedRun or not doneAt or not genv.__TS_OWN or os.clock() - doneAt < 60 then
        warn("[Loader] already running in this server -- skipped (set getgenv().TS_RELOAD = true to force)")
        if not queuedRun and doneAt and os.clock() - doneAt >= 5 then
            say("สคริปต์ทำงานอยู่แล้ว · ถ้าไม่เห็นหน้าต่าง รอ 1 นาทีแล้วกดรันอีกครั้ง")
        end
        return
    end
    say("โหลดสคริปต์ใหม่อีกครั้ง")
end
genv.__TS_LOADER_GAME = game
genv.__TS_LOADED_AT = nil
genv.TS_RELOAD = nil

-- run again after the next teleport (once per server; the guard above stops doubles).
-- A script_key set by the user's own autoexec (Luarmor games) is carried along locally.
local qot = queue_on_teleport or queueonteleport or (syn and syn.queue_on_teleport)
    or (fluxus and fluxus.queue_on_teleport)
if qot then
    local carry = ""
    if type(genv.script_key) == "string" then
        carry = ("getgenv().script_key = %q\n"):format(genv.script_key)
    end
    pcall(qot, carry .. ([[
local ok, src
for _ = 1, 6 do
    ok, src = pcall(game.HttpGet, game, %q .. "?t=" .. os.time())
    if ok and type(src) == "string" and #src > 100 then break end
    task.wait(5)
end
if ok and src then local f = loadstring(src) if f then if getgenv then getgenv().__TS_QUEUED = true end f() end end
]]):format(LOADER_URL))
end

-- wait for the game: PlaceId, LocalPlayer and the character all come late in autoexec
if not game:IsLoaded() then game.Loaded:Wait() end
while game.PlaceId == 0 do task.wait(0.2) end

local PLACE_SCRIPTS = {
    [107653945083776] = "https://raw.githubusercontent.com/ThomasSpecial/roblox/main/games/roll_anime.lua", -- Roll Anime to Fight!
    [108307565942574] = "https://raw.githubusercontent.com/ThomasSpecial/roblox/main/games/full_rng.lua",   -- [NOW!!] RNG Heroes
    [133188236593503] = "https://raw.githubusercontent.com/ThomasSpecial/roblox/main/games/magic_loot.lua", -- Magic Loot[Beta]
    -- Third-party build, not ours -- points straight at the upstream repo rather
    -- than a copy under games/, so it tracks whatever they publish.
    [99108783264633]  = "https://raw.githubusercontent.com/kaisenlmao/loader/refs/heads/main/chiyo.lua",   -- [UPD] Build a base RNG
    -- Ouroboros ships its own loader that dispatches on game.CreatorId across 135
    -- games, so this entry hands off to a second dispatcher rather than to a
    -- script. Verified live: CreatorId 180466034 resolves to growchickenfighter.lua.
    [94640181989498]  = "https://raw.githubusercontent.com/joustingmatch/Ouroboros/main/loader.lua",       -- Grow a Chicken Fighter
    [124216119978534]  = "https://raw.githubusercontent.com/joustingmatch/Ouroboros/main/loader.lua",       -- Ride A Pet
    -- Ouroboros also covers this place, so registering ours here is a choice, not
    -- a gap being filled -- whichever URL sits on this line is the one that loads.
    [90086669327265]  = "https://raw.githubusercontent.com/ThomasSpecial/roblox/main/games/cutgrass.lua",  -- +1 Cut Grass Adventure
    [105954652742326] = "https://raw.githubusercontent.com/ThomasSpecial/roblox/main/games/mutant_plants.lua", -- Mutant Plants: Base Defense[World Boss]
    -- Not ours -- hands off to Ouroboros' CreatorId dispatcher, same as the Grow a
    -- Chicken Fighter entry above.
    [74729868188364]  = "https://raw.githubusercontent.com/joustingmatch/Ouroboros/main/loader.lua",       -- Fish an Anime RNG
    [78490532994307]  = "https://raw.githubusercontent.com/joustingmatch/Ouroboros/main/loader.lua",       -- Build An Ant Empire
    -- Dungeon Lootr is a multi-place universe: 106484206883664 is the RELEASE
    -- lobby, 132285059959516 is the [Gameplay] sub-place you get teleported into.
    -- Both need the entry -- a direct join into a gameplay server never touches
    -- the lobby. Luarmor loader: needs getgenv().script_key set BEFORE this runs;
    -- the autoexec does that locally so the key never lands in this public repo.
    [106484206883664] = "https://api.luarmor.net/files/v4/loaders/68c9fa895f076506ac0b47e12868d124.lua",   -- Dungeon Lootr [RELEASE] (Luarmor)
    [132285059959516] = "https://api.luarmor.net/files/v4/loaders/68c9fa895f076506ac0b47e12868d124.lua",   -- Dungeon Lootr [Gameplay] (Luarmor)
    [70640255604878]  = "https://raw.githubusercontent.com/ThomasSpecial/roblox/main/games/pull_an_egg.lua",      -- Pull An Egg
    [87075726814250]  = "https://raw.githubusercontent.com/ThomasSpecial/roblox/main/games/defend_your_town.lua", -- Defend Your Town
    [80519520593681]  = "https://raw.githubusercontent.com/ThomasSpecial/roblox/main/games/tapborne_heroes.lua",  -- Tapborne Heroes
    [99388466709359]  = "https://raw.githubusercontent.com/ThomasSpecial/roblox/main/games/soul_hero.lua",        -- [IDLE] Soul Hero
    -- Ours (MacLib), ported from the third-party "2K" gist build after reading
    -- it end to end -- same Knit remotes, our theme, our config file.
    [88047783411976]  = "https://raw.githubusercontent.com/ThomasSpecial/roblox/main/games/open_sea.lua",         -- Open Sea For Animals
    [117483759937632] = "https://raw.githubusercontent.com/ThomasSpecial/roblox/main/games/hunting_together.lua", -- ⚔️ [DUNGEON] Hunting Together RPG
    [79389059854988]  = "https://raw.githubusercontent.com/ThomasSpecial/roblox/main/games/my_anime_mine.lua",    -- ⛏️ My Anime Mine
    [108419873026523] = "https://raw.githubusercontent.com/ThomasSpecial/roblox/main/games/revolver_arena.lua",   -- [RANKED] Revolver Arena
    [125866884667103] = "https://raw.githubusercontent.com/ThomasSpecial/roblox/main/games/sushi.lua",            -- Sell a Million Sushi
    [88452215181406]  = "https://raw.githubusercontent.com/ThomasSpecial/roblox/main/games/pet_hunt_party.lua",   -- [🎉RELEASE] Pet Hunt Party 🐾 RPG
    [79496881832552]  = "https://raw.githubusercontent.com/ThomasSpecial/roblox/main/games/run_a_farm.lua",       -- [UPD] Run A Farm!
    [89695026030574]  = "https://raw.githubusercontent.com/ThomasSpecial/roblox/main/games/summon_pet_army.lua",  -- Summon a Pet Army
    [74183246285569]  = "https://raw.githubusercontent.com/ThomasSpecial/roblox/main/games/steal_a_superpower.lua", -- [⚡] Steal a Superpower!
    [82739382053686]  = "https://raw.githubusercontent.com/ThomasSpecial/roblox/main/games/steal_a_superpower.lua", -- Steal a Superpower! World 2 (same universe, same script)
    [110819569262490] = "https://raw.githubusercontent.com/ThomasSpecial/roblox/main/games/steal_a_superpower.lua", -- Steal a Superpower! World 3
    [138764196978213] = "https://raw.githubusercontent.com/ThomasSpecial/roblox/main/games/steal_a_superpower.lua", -- Steal a Superpower! World 4
    [116750055341696] = "https://raw.githubusercontent.com/ThomasSpecial/roblox/main/games/amulet_street.lua",      -- ถนนพระเครื่อง (Amulet Street)
    [119101118479978] = "https://raw.githubusercontent.com/ThomasSpecial/roblox/main/games/depth_incremental.lua",  -- [CLANS] Depth Incremental
    [124032631078772] = "https://raw.githubusercontent.com/ThomasSpecial/roblox/main/games/poly_loot.lua",          -- [DRAGON] Poly Loot
    [100269907687811] = "https://raw.githubusercontent.com/ThomasSpecial/roblox/main/games/poly_loot.lua",          -- Poly Loot: Savanna world + Iron Kraal dungeon servers
    -- Battle Royale universe: the match server and the Killstreak mode share one script
    [108448382032231] = "https://raw.githubusercontent.com/ThomasSpecial/roblox/main/games/battle_royale.lua",   -- Battle Royale (chest + player ESP)
    [104856666707760] = "https://raw.githubusercontent.com/ThomasSpecial/roblox/main/games/battle_royale.lua",   -- Killstreak Battle Royale
    [127888232241302] = "https://raw.githubusercontent.com/ThomasSpecial/roblox/main/games/anime_pixel_legends.lua", -- [UPD3] Anime Pixel Legends (Auto Summon)
    -- Rob Rush universe: home (Looty Sands) and the city (Looty Bay) share one script
    [106029229464386] = "https://raw.githubusercontent.com/ThomasSpecial/roblox/main/games/rob_rush.lua",      -- Rob Rush: Looty Sands (home)
    [134478737307892] = "https://raw.githubusercontent.com/ThomasSpecial/roblox/main/games/rob_rush.lua",      -- Rob Rush: Looty Bay (city)
    [85664262792712]  = "https://raw.githubusercontent.com/ThomasSpecial/roblox/main/games/bow_forge.lua",     -- +1 Bow Forge
    [125668991074299] = "https://raw.githubusercontent.com/ThomasSpecial/roblox/main/games/build_an_ai.lua",   -- [UPD] Build an AI
    [120731410233153] = "https://raw.githubusercontent.com/ThomasSpecial/roblox/main/games/assassin_leveling.lua", -- +1 Assassin Leveling
    [81530008908818]  = "https://raw.githubusercontent.com/ThomasSpecial/roblox/main/games/pixel_rangers.lua",     -- [UPD] Pixel Rangers
    [91704854174760]  = "https://raw.githubusercontent.com/ThomasSpecial/roblox/main/games/finish_the_word.lua",   -- [NEW] Finish The Word (word helper)
    [134649509355224] = "https://raw.githubusercontent.com/ThomasSpecial/roblox/main/games/snipe_for_animals.lua", -- [NEW] Snipe For Animals
    [126700219837221] = "https://raw.githubusercontent.com/ThomasSpecial/roblox/main/games/thai_letters_battle.lua", -- [NEW] Thai Letters Battle (word helper)
    [86473586185495] = "https://akkiwi.com/h", -- Chop a Tree and Grow an Egg (VoidHub by AKkiwi, third-party)
    [82057374485703]  = "https://raw.githubusercontent.com/ThomasSpecial/roblox/main/games/pull_a_potato.lua",   -- [UPD] Pull a Potato
    [103216309503071] = "https://raw.githubusercontent.com/ThomasSpecial/roblox/main/games/hire_a_builder.lua",   -- [NEW] Hire a Builder! Construction Tycoon
    [133151378618377] = "https://raw.githubusercontent.com/ThomasSpecial/roblox/main/games/steal_anime_pack.lua", -- [⏳] Steal an Anime Pack (Grade / Summon / Rebirth)
    [95246865696948] = "https://raw.githubusercontent.com/ThomasSpecial/roblox/main/games/steal_anime_pack.lua", -- [⏳] Steal an Anime Pack dungeon (AUTO / REPLAY / AFK keepers)
}

-- whole games (every place of the universe, incl. dungeon / event places added later), matched by game.GameId
local GAME_SCRIPTS = {
    [10701622575] = "https://raw.githubusercontent.com/ThomasSpecial/roblox/main/games/steal_anime_pack.lua", -- [⏳] Steal an Anime Pack (lobby + every dungeon)
    [10774046818] = "https://raw.githubusercontent.com/ThomasSpecial/roblox/main/games/zday_zombies.lua",     -- [🎅] Operation Z-Day: Zombies (HQ gym + every mission server)
    [10779741448] = "https://raw.githubusercontent.com/ThomasSpecial/roblox/main/games/muay_thai_gym.lua",    -- [NEW] Build a Muay Thai Gym (Roll / Sign / Trees / Vault)
    [10775233577] = "https://raw.githubusercontent.com/ThomasSpecial/roblox/main/games/grow_wings.lua",       -- [NEW] Grow Wings! (Catch / Feathers / Upgrade / Free)
    [10770100476] = "https://raw.githubusercontent.com/ThomasSpecial/roblox/main/games/grow_a_planet.lua",    -- Grow a Planet (Collect / Develop / Sky events / Free)
    [10795589964] = "https://raw.githubusercontent.com/ThomasSpecial/roblox/main/games/can_you_survive.lua",  -- [RELEASE] CAN YOU SURVIVE ? (Battle / Lobby / Fly / Warp)
    [10778775425] = "https://raw.githubusercontent.com/ThomasSpecial/roblox/main/games/conquer_a_kingdom.lua",  -- [RELEASE] Conquer a Kingdom! (Farm / Upgrade / Reward)
}

-- a game with no script: do nothing at all -- no waiting, no notification, nothing touched.
-- (the teleport queue above stays: a hop from here into a registered place still loads.)
local gt0 = os.clock()
while game.GameId == 0 and os.clock() - gt0 < 5 do task.wait(0.2) end
local url = PLACE_SCRIPTS[game.PlaceId] or GAME_SCRIPTS[game.GameId]
if not url then
    genv.__TS_LOADER_GAME = nil
    print(("[Loader] no script for PlaceId %d -- idle"):format(game.PlaceId))
    return
end

local Players = game:GetService("Players")
while not Players.LocalPlayer do task.wait(0.2) end
local plr = Players.LocalPlayer
-- games that never give anyone a character: waiting for one was 30 s of nothing on screen
local NO_CHARACTER = {
    [127888232241302] = true,   -- Anime Pixel Legends
    [123467409844694] = true,   -- Grow a Planet
    [81530008908818]  = true,   -- [UPD] Pixel Rangers (2D game, no character)
}
say("กำลังโหลดสคริปต์ รอสักครู่", 6)
if not plr.Character and not NO_CHARACTER[game.PlaceId] then
    local t0 = os.clock()
    while not plr.Character and os.clock() - t0 < 30 do task.wait(0.25) end
end
task.wait(2)   -- let the game's own client scripts finish their setup

-- retry: right after joining, HttpGet can fail once or twice
-- "?t=": Roblox keeps serving the first copy of a URL for as long as the game stays open, so without it a
-- rejoin or re-run would go on loading an old (maybe broken) build. Only for our own files.
local fetched, body
for attempt = 1, 6 do
    local fresh = url:find("ThomasSpecial/roblox", 1, true) and ("?t=" .. os.time()) or ""
    fetched, body = pcall(game.HttpGet, game, url .. fresh)
    if fetched and type(body) == "string" and #body > 0 then break end
    if attempt < 6 then task.wait(5) end
end
if not fetched then
    genv.__TS_LOADER_GAME = nil   -- failed: let a manual re-execute try again
    say("ดาวน์โหลดสคริปต์ไม่ได้ · เช็กเน็ต/VPN แล้วกดรันใหม่", 20)
    error("[Loader] Failed to fetch script for PlaceId " .. game.PlaceId .. ": " .. tostring(body))
end

-- Our scripts fetch their window library (MacLib) from a GitHub release. That download sits on another host than the
-- scripts themselves, and when it fails the script ends without a window. So fetch it here, with retries and a copy
-- in this repo as the second source, and hand it to the script.
local MAC_URL = "https://github.com/biggaboy212/Maclib/releases/latest/download/maclib.txt"
local MAC_MIRROR = "https://raw.githubusercontent.com/ThomasSpecial/roblox/main/lib/maclib.txt"
local needsWindow, gotWindow = body:find(MAC_URL, 1, true) ~= nil, false
if needsWindow and getgenv then
    for _, src in ipairs({MAC_URL, MAC_MIRROR, MAC_URL, MAC_MIRROR}) do
        local okM, txt = pcall(game.HttpGet, game, src)
        if okM and type(txt) == "string" and #txt > 50000 and loadstring(txt) then
            genv.__TS_MACLIB, gotWindow = txt, true
            break
        end
        task.wait(1)
    end
    if gotWindow then
        local call = 'game:HttpGet("' .. MAC_URL .. '")'
        local at, to = body:find(call, 1, true)
        if at then
            body = body:sub(1, at - 1) .. "(getgenv().__TS_MACLIB or " .. call .. ")" .. body:sub(to + 1)
        end
    end
end

local compiled, err = loadstring(body)
if not compiled then
    genv.__TS_LOADER_GAME = nil
    say("ไฟล์สคริปต์ที่โหลดมาไม่สมบูรณ์ · กดรันใหม่อีกครั้ง", 20)
    error("[Loader] Failed to compile script for PlaceId " .. game.PlaceId .. ": " .. tostring(err))
end

local ran, runErr = pcall(compiled)
if not ran then
    genv.__TS_LOADER_GAME = nil
    local why = tostring(runErr)
    if why:lower():find("require", 1, true) or why:find("getgenv", 1, true) then
        say("Executor นี้น่าจะไม่รองรับเกมนี้ (ใช้ require ไม่ได้)\n" .. why:sub(1, 120), 25)
    else
        say("สคริปต์เปิดไม่ขึ้น ส่งข้อความนี้ให้คนทำ:\n" .. why:sub(1, 150), 25)
    end
    error("[Loader] Script error for PlaceId " .. game.PlaceId .. ": " .. tostring(runErr))
end
genv.__TS_LOADED_AT = os.clock()
genv.__TS_OWN = url:find("ThomasSpecial/roblox", 1, true) ~= nil
if needsWindow and getgenv and not gotWindow then
    genv.__TS_LOADER_GAME = nil   -- no window: the next execute may try again
    say("โหลดหน้าต่างเมนูไม่ได้ (GitHub เข้าไม่ถึง) · เปลี่ยนเน็ต/VPN แล้วกดรันใหม่", 20)
else
    say("โหลดสคริปต์เสร็จแล้ว" .. (body:find("KeyCode.RightShift", 1, true) and " · Shift ขวา = เปิด/ปิดหน้าต่าง" or ""), 6)
end
