-- name: events
-- author: one-eyed-queen
-- version: 2026.12.25
-- desc: needed by the game plugins: tells them when a game starts or stops

-- a plugin adds a table to Events.handlers with any of these functions:
--   started(game), stopped(game)        game = { id, app, name, started }, app is 0 for non-steam games
--   tick(now)                           every few seconds
--   received(message), sent(message)    { p, kind, body, size }, the content is p[body] to p[size - 1]
-- it all runs off steam's own messages, so nothing here fires while steam is offline

Events = Events or { handlers = {} }
if Events.ready then return end
Events.ready = true
Events.games = {}

local ffi = require("ffi")

ffi.cdef[[
void* unpack_user_data(const void*);
struct EventsDirent { uint64_t ino; int64_t off; uint16_t length; uint8_t type; char name[256]; };
void* opendir(const char*);
struct EventsDirent* readdir64(void*);
int closedir(void*);
]]

local EVERY = 5 -- seconds between ticks
local GAMES_PLAYED = { [715] = true, [742] = true, [5410] = true }
local lastTick, warned = 0, {}

local xdg = os.getenv("XDG_CONFIG_HOME")
Events.home = os.getenv("HOME") or ""
Events.dir = (xdg and xdg ~= "" and xdg or Events.home .. "/.config") .. "/SLSsteam"

local function fire(event, ...)
	for _, handler in ipairs(Events.handlers) do
		if handler[event] then
			local ok, err = pcall(handler[event], ...)
			err = tostring(err)
			if not ok and not warned[err] then
				warned[err] = true
				log.warn("events: " .. err)
			end
		end
	end
end

Events.read = function(path)
	local file = io.open(path, "rb")
	if not file then return nil end
	local text = file:read("*a")
	file:close()
	return text
end

Events.write = function(path, text, mode)
	local file = io.open(path, mode or "wb")
	if not file then return false end
	file:write(text)
	file:close()
	return true
end

-- a config value as text. asking through getNode keeps SLSsteam from reporting the key as missing
Events.setting = function(name)
	local ok, value = pcall(function()
		local node = SLS.config:getNode(name)
		return node.isDefined and node.isScalar and node:asString() or nil
	end)
	return ok and value or nil
end

-- `Name: { 440: text }` as { [440] = "text" }
Events.settingByApp = function(name)
	local out = {}
	pcall(function()
		local node = SLS.config:getNode(name)
		if not node.isDefined or not node.isMap then return end
		for _, pair in pairs(node:asPairList()) do out[pair[1]:asInt()] = pair[2]:asString() end
	end)
	return out
end

-- the game's name, nil when steam has no info on the app
Events.nameOf = function(app)
	local ok, name = pcall(function()
		return SLS.steamEngine:getUser(0):getClientApps():getAppData(app, "common/name"):match("^[^%z]*")
	end)
	return ok and name ~= "" and name or nil
end

-- true for games the obfuscator keeps off the screen
Events.isHidden = function(app)
	return Obfuscator ~= nil and Obfuscator.adult[app] == true and not Obfuscator.show.adult
end

local function quote(text)
	return "'" .. tostring(text):gsub("'", "'\\''") .. "'"
end

-- runs a command in the background. steam lives in a container without most of the system's programs, its launcher
-- service starts things outside of it. LD_AUDIT would load SLSsteam into every one of them
Events.run = function(...)
	local words = { "env", "-u", "LD_AUDIT" }
	for _, word in ipairs({ ... }) do words[#words + 1] = quote(word) end
	local command = table.concat(words, " ")
	os.execute("if [ -d /run/pressure-vessel ]; then steam-runtime-launch-client --alongside-steam -- "
		.. command .. "; else " .. command .. "; fi >/dev/null 2>&1 &")
end

-- { { name, memory } } for every program, memory in KB
Events.processes = function()
	local out, folder = {}, ffi.C.opendir("/proc")
	if folder == nil then return out end
	while true do
		local entry = ffi.C.readdir64(folder)
		if entry == nil then break end
		local pid = ffi.string(entry.name):match("^%d+$")
		-- chromium and electron join their arguments with spaces
		local command = pid and Events.read("/proc/" .. pid .. "/cmdline")
		local name = command and command:match("^[^%z]*"):gsub(" %-.*", ""):match("([^/]*)$"):match("^[^ ]*")
		if name and name ~= "" then
			local status = Events.read("/proc/" .. pid .. "/status") or ""
			out[#out + 1] = { name = name, memory = tonumber(status:match("RssAnon:%s*(%d+)")) or 0 }
		end
	end
	ffi.C.closedir(folder)
	return out
end

Events.varint = function(p, i, stop)
	local value, scale = 0, 1
	for i = i, math.min(i + 10, stop) - 1 do
		local byte = p[i]
		value = value + (byte % 128) * scale
		if byte < 128 then return value, i + 1 end
		scale = scale * 128
	end
end

-- calls visit(field, wire, tagStart, start, stop) for every field of a protobuf message, false when it isn't a clean
-- one. start..stop is the value, without the length for strings and nested messages
Events.eachField = function(p, at, to, visit)
	while at < to do
		local tag, start = Events.varint(p, at, to)
		if not tag or tag < 8 or tag > 0xFFFFFFFF then return false end
		local wire, stop = tag % 8, nil
		if wire == 0 then
			local _, after = Events.varint(p, start, to)
			stop = after
		elseif wire == 1 then
			stop = start + 8
		elseif wire == 5 then
			stop = start + 4
		elseif wire == 2 then
			local length, after = Events.varint(p, start, to)
			if not length then return false end
			start, stop = after, after + length
		end
		if not stop or stop > to then return false end
		visit((tag - wire) / 8, wire, at, start, stop)
		at = stop
	end
	return true
end

local function readPacket(pkt)
	if pkt.body == nil then return nil end
	local p = ffi.cast("uint8_t*", ffi.C.unpack_user_data(pkt.body))
	local size = tonumber(pkt.size)
	if p == nil or size < 8 then return nil end
	local words = ffi.cast("uint32_t*", p)
	local body = 8 + words[1]
	if words[0] < 0x80000000 or body > size then return nil end
	return { p = p, kind = words[0] % 0x80000000, body = body, size = size }
end

local function describe(key, title)
	local app = key:byte(4) == 2 and 0 or key:byte(1) + key:byte(2) * 256 + key:byte(3) * 65536
	local id = tostring(ffi.cast("const uint64_t*", ffi.cast("const char*", key))[0]):match("%d+")
	local name = title ~= "" and title or Events.nameOf(app) or "app " .. id
	return { id = app > 0 and tostring(app) or id, app = app, name = name, started = os.time() }
end

-- steam sends the full list of running games every time it changes
local function gamesPlayed(message)
	local p, running = message.p, {}
	local clean = Events.eachField(p, message.body, message.size, function(field, wire, _, start, stop)
		if field ~= 1 or wire ~= 2 then return end
		local key, title = nil, ""
		Events.eachField(p, start, stop, function(id, kind, _, from, to)
			if id == 2 and kind == 1 then key = ffi.string(p + from, 8) end
			if id == 7 and kind == 2 then title = ffi.string(p + from, to - from) end
		end)
		if key and key ~= ("\0"):rep(8) then running[key] = title end
	end)
	if not clean then return end
	for key, game in pairs(Events.games) do
		if not running[key] then
			Events.games[key] = nil
			fire("stopped", game)
		end
	end
	for key, title in pairs(running) do
		if not Events.games[key] then
			Events.games[key] = describe(key, title)
			fire("started", Events.games[key])
		end
	end
end

local function tick()
	local now = os.time()
	if now - lastTick < EVERY then return end
	lastTick = now
	fire("tick", now)
end

SLS.registerCallback("Network::recvPkt", function(pkt)
	local message = readPacket(pkt)
	if message then fire("received", message) end
	tick()
end)

SLS.registerCallback("Network::sendPkt", function(pkt)
	local message = readPacket(pkt)
	if message then
		if GAMES_PLAYED[message.kind] then gamesPlayed(message) end
		fire("sent", message)
	end
	tick()
end)
