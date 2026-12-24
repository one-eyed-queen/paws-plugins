-- name: cardfarm
-- author: one-eyed-queen
-- version: 2026.12.24
-- desc: lists the games you can farm cards in and idles the one paws asks for

-- talks to paws through four files in SLSsteam's cache folder:
--   farm-cards.txt   appid<TAB>name, the games that have trading cards (written by paws)
--   farm-games.txt   appid<TAB>name, the ones of those this account owns (written here)
--   farm-now.txt     appid<TAB>minutes<TAB>heartbeat<TAB>name, the game to idle (written by paws)
--   farm-status.txt  what is being idled right now (written here)

CardFarm = CardFarm or { setup = false, last_tick = 0 }

if CardFarm.setup then
    return
end
CardFarm.setup = true

local STALE = 120 -- seconds without a paws heartbeat before the idle is dropped
local EVERY = 5 -- how often the request is looked at (seconds)

local function read_file(path)
    local f = io.open(path, "r")
    if not f then
        return nil
    end
    local text = f:read("*a")
    f:close()
    return text
end

local function write_file(path, text)
    local f = io.open(path, "w")
    if not f then
        return false
    end
    f:write(text)
    f:close()
    return true
end

local function exists(path)
    local f = io.open(path, "r")
    if f then
        f:close()
        return true
    end
    return false
end

local function config_dir()
    local appdata = os.getenv("APPDATA")
    if appdata then
        return appdata .. "\\SLSsteam"
    end
    local home = os.getenv("HOME")
    if not home then
        return nil
    end
    local xdg = os.getenv("XDG_CONFIG_HOME")
    if xdg and xdg ~= "" then
        return xdg .. "/SLSsteam"
    end
    return home .. "/.config/SLSsteam"
end

local function config_path()
    local directory = config_dir()
    if directory then
        local own = directory .. "/config.yaml"
        if exists(own) then
            return own
        end
    end
    local program_files = os.getenv("ProgramFiles(x86)") or os.getenv("ProgramFiles")
    if program_files then
        local port = program_files .. "\\Steam\\config\\hubcaptools\\config.yaml"
        if exists(port) then
            return port
        end
    end
    return directory and (directory .. "/config.yaml") or nil
end

local made_cache = false

local function cache_file(name)
    local directory = config_dir()
    if not directory then
        return nil
    end
    if not made_cache then -- once per lua load, not on every tick
        os.execute('mkdir -p "' .. directory:gsub("\\", "/") .. '/cache" 2>/dev/null')
        made_cache = true
    end
    return directory .. "/cache/" .. name
end

-- which of the games paws asks about are owned. SLSsteam answers from steam's real licenses, not its unlocks
local function answer_cards()
    local path = cache_file("farm-cards.txt")
    local asked = path and read_file(path)
    if not asked or asked == CardFarm.answered or not SLS.steamEngine then
        return
    end
    local user = SLS.steamEngine:getUser(0)
    if not user then
        return
    end
    local rows, total = {}, 0
    for appid, name in asked:gmatch("(%d+)\t([^\n]*)\n") do
        total = total + 1
        if user:isSubscribed(tonumber(appid)) then
            rows[#rows + 1] = appid .. "\t" .. name .. "\n"
        end
    end
    if #rows == 0 then
        return -- the licenses only arrive with the sign-in, so ask again on the next tick
    end
    if write_file(cache_file("farm-games.txt"), table.concat(rows)) then
        CardFarm.answered = asked
        log.info(string.format("[cardfarm] %d of %d games with cards are owned", #rows, total))
    end
end

local function current_idle(path)
    local text = read_file(path)
    if not text then
        return 0
    end
    local appid, inside = 0, false
    for line in (text .. "\n"):gmatch("(.-)\n") do
        if line:match("^IdleStatus:") then
            inside = true
        elseif inside and line:match("^%S") then
            break
        elseif inside then
            local id = line:match("^%s*AppId:%s*(%d+)")
            if id then
                appid = tonumber(id)
            end
        end
    end
    return appid
end

local function yaml_quote(text)
    return '"' .. tostring(text or ""):gsub("\\", "\\\\"):gsub('"', '\\"') .. '"'
end

local function set_idle(path, appid, title)
    local text = read_file(path)
    if not text then
        return false
    end
    local rows = { "  AppId: 0", '  Title: ""' } -- off, but still a complete node: an empty one is a parse error
    if appid and appid ~= 0 then
        rows = { "  AppId: " .. appid, "  Title: " .. yaml_quote(title) }
    end
    local out, inside, wrote = {}, false, false
    for line in (text .. "\n"):gmatch("(.-)\n") do
        if line:match("^IdleStatus:") then
            inside, wrote = true, true
            out[#out + 1] = "IdleStatus:"
            for _, row in ipairs(rows) do
                out[#out + 1] = row
            end
        elseif inside and line:match("^%S") then
            inside = false
            out[#out + 1] = line
        elseif not inside then
            out[#out + 1] = line
        end
    end
    if not wrote and #rows > 0 then
        out[#out + 1] = "IdleStatus:"
        for _, row in ipairs(rows) do
            out[#out + 1] = row
        end
    end
    return write_file(path, table.concat(out, "\n"))
end

local function read_request()
    local path = cache_file("farm-now.txt")
    local text = path and read_file(path)
    if not text or text == "" then
        return nil
    end
    local appid, beat, name = text:match("^(%d+)\t[%d%.]+\t(%d+)\t?([^\n]*)")
    if not appid then
        return nil
    end
    if os.time() - tonumber(beat) > STALE then
        return nil -- paws stopped sending heartbeats: it's gone
    end
    return tonumber(appid), name
end

local function reload_sls()
    if not exists("/tmp/SLSsteam.API") then
        log.warn("[cardfarm] IdleStatus written, but /tmp/SLSsteam.API isn't there: it applies at the next steam start")
        return false
    end
    local f = io.open("/tmp/SLSsteam.API", "a")
    if not f then
        return false
    end
    f:write("reloadlua\n")
    f:close()
    return true
end

local function tick()
    local now = os.time()
    if now - CardFarm.last_tick < EVERY then
        return
    end
    CardFarm.last_tick = now
    local ok, err = pcall(answer_cards)
    if not ok then
        log.warn("[cardfarm] couldn't check which games are owned: " .. tostring(err))
    end
    local path = config_path()
    if not path then
        return
    end
    local want, title = read_request()
    want = want or 0
    local have = current_idle(path)
    if have ~= want then
        -- remember what we just applied: after the reload the lua starts fresh, and if the
        -- config didn't take we must not ask for another reload in a loop
        local guard = cache_file("farm-applied.txt")
        local last = guard and read_file(guard) or ""
        local last_appid, last_at = last:match("^(%d+)\t(%d+)")
        local just_did = want ~= 0 and last_appid and tonumber(last_appid) == want and now - tonumber(last_at) < 30
        if just_did then
            log.warn("[cardfarm] IdleStatus didn't take (wanted " .. want .. ", has " .. have .. "), not reloading again")
        else
            if set_idle(path, want, title) then
                if guard then
                    write_file(guard, want .. "\t" .. now)
                end
                log.info("[cardfarm] IdleStatus " .. (want == 0 and "cleared" or ("set to " .. want)))
                reload_sls()
                have = want
            else
                log.warn("[cardfarm] couldn't write " .. path)
            end
        end
    end
    local status = cache_file("farm-status.txt")
    if status then
        write_file(status, string.format("appid\t%d\napplied\t%d\nupdated\t%d\n", want, have, now))
    end
end

SLS.registerCallback("SLSsteam::configLoaded", function()
    local ok, err = pcall(tick)
    if not ok then
        log.warn("[cardfarm] " .. tostring(err))
    end
end)

-- steam sends packets constantly, so this is the clock the request is checked on
SLS.registerCallback("Network::recvPkt", function()
    local ok, err = pcall(tick)
    if not ok then
        log.warn("[cardfarm] " .. tostring(err))
    end
end)
