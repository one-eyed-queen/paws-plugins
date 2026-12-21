-- name: cardfarm
-- author: paws
-- version: 2.0.0
-- desc: the owned-and-in-library list, and idles the game paws asks for through SLSsteam's IdleStatus

-- what it does
--   1. reads every steam library's appmanifest_<appid>.acf files (that's "in the library"), asks
--      SLSsteam which of those apps the account owns (CUser:isSubscribed: "owned"), and writes the
--      intersection to <config>/cache/farm-games.txt as "appid<TAB>name" lines. paws' Card Farmer
--      reads that file, so its list is exactly the games that can be farmed.
--   2. reads <config>/cache/farm-now.txt, written by paws while a farm runs:
--          appid<TAB>minutes<TAB>heartbeat
--      and puts that appid into IdleStatus in SLSsteam's config.yaml. SLSsteam injects IdleStatus as
--      the played game, which is what makes steam hand out card drops. It then asks SLSsteam to
--      reload (the "reloadlua" command in /tmp/SLSsteam.API) so the new IdleStatus takes effect.
--      An empty/missing request - or one whose heartbeat is older than 2 minutes, which means paws
--      is gone - clears IdleStatus again.
--   3. writes <config>/cache/farm-status.txt (appid / applied / updated) so paws can show the
--      idle status in its popup.

-- it never hooks anything: it edits one config key and writes a few files.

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

-- ---- the owned-and-in-library list ------------------------------------------------------------
local function steam_roots()
    local out, seen = {}, {}
    local function add(path)
        if path and not seen[path] and exists(path .. "/steamapps/libraryfolders.vdf") then
            seen[path] = true
            out[#out + 1] = path
        end
    end

    local home = os.getenv("HOME")
    if home then
        add(home .. "/.steam/steam")
        add(home .. "/.local/share/Steam")
        add(home .. "/.steam/root")
    end
    local program_files = os.getenv("ProgramFiles(x86)") or os.getenv("ProgramFiles")
    if program_files then
        add(program_files .. "\\Steam")
    end
    return out
end

local function library_paths()
    local out, seen = {}, {}
    local function add(path)
        if path and path ~= "" and not seen[path] then
            seen[path] = true
            out[#out + 1] = path
        end
    end

    for _, root in ipairs(steam_roots()) do
        add(root)
        local text = read_file(root .. "/steamapps/libraryfolders.vdf")
        if text then
            for path in text:gmatch('"path"%s+"([^"]+)"') do
                add(path:gsub("\\\\", "\\"))
            end
        end
    end
    return out
end

local function library_apps()
    local apps = {}
    for _, library in ipairs(library_paths()) do
        local folder = library .. "/steamapps"
        local listing = io.popen('ls "' .. folder .. '" 2>/dev/null')
        if listing then
            for entry in listing:lines() do
                local appid = entry:match("^appmanifest_(%d+)%.acf$")
                if appid then
                    local text = read_file(folder .. "/" .. entry)
                    local name = text and text:match('"name"%s+"([^"]*)"') or appid
                    apps[appid] = name
                end
            end
            listing:close()
        end
    end
    return apps
end

local function rebuild()
    local user = SLS.steamEngine:getUser(0)
    if not user then
        log.warn("[cardfarm] steam isn't ready yet, no user")
        return
    end
    local rows, names, total = {}, {}, 0
    for appid, name in pairs(library_apps()) do
        total = total + 1
        local ok, owned = pcall(function()
            return user:isSubscribed(tonumber(appid))
        end)
        if ok and owned then
            rows[#rows + 1] = appid .. "\t" .. name
            names[appid] = name
        end
    end
    table.sort(rows, function(a, b)
        return tonumber(a:match("^(%d+)")) < tonumber(b:match("^(%d+)"))
    end)
    CardFarm.names = names
    local path = cache_file("farm-games.txt")
    if not path then
        log.warn("[cardfarm] no config folder found")
        return
    end
    local body = "# cardfarm.lua: in your library AND owned by this account\n" .. table.concat(rows, "\n") .. "\n"
    if write_file(path, body) then
        log.info(string.format("[cardfarm] %d of %d library app(s) are owned - wrote %s", #rows, total, path))
    else
        log.warn("[cardfarm] couldn't write " .. path)
    end
end

-- ---- idling: IdleStatus, applied through SLSsteam ---------------------------------------------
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
    local appid, beat = text:match("^(%d+)\t[%d%.]+\t(%d+)")
    if not appid then
        return nil
    end
    if os.time() - tonumber(beat) > STALE then
        return nil -- paws stopped sending heartbeats: it's gone
    end
    return tonumber(appid)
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
    local path = config_path()
    if not path then
        return
    end
    local want = read_request() or 0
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
            local title = (CardFarm.names or {})[tostring(want)] or ""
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
    local ok, err = pcall(rebuild)
    if not ok then
        log.warn("[cardfarm] " .. tostring(err))
    end
    local ok2, err2 = pcall(tick)
    if not ok2 then
        log.warn("[cardfarm] " .. tostring(err2))
    end
end)

-- steam sends packets constantly, so this is the clock the request is checked on
SLS.registerCallback("Network::recvPkt", function()
    local ok, err = pcall(tick)
    if not ok then
        log.warn("[cardfarm] " .. tostring(err))
    end
end)
