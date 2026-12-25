-- name: obfuscator
-- author: one-eyed-queen
-- version: 2026.12.25.1
-- desc: blanks names, wallet, prices, region and adult games in the steam client, for streaming and screenshots

-- everything is hidden by default. to keep a group visible list it in SLSsteam's config.yaml:
--   ObfuscatorShow: [names, wallet, region, time, adult]
Obfuscator = Obfuscator or { setup = false }
if Obfuscator.setup then return end
Obfuscator.setup = true

local ffi = require("ffi")
if not ffi.abi("64bit") then log.notifyError("obfuscator: needs the 64-bit steam client"); return end

ffi.cdef[[
void* place_lua_hook(const int, const void*);
void* unpack_user_data(const void*);
int setenv(const char*, const char*, int);
int unsetenv(const char*);
void tzset(void);
int mkdir(const char*, unsigned int);
typedef uint8_t*(*SerializeLibrary_t)(void*, uint8_t*, void*);
typedef int(*CachedSize_t)(void*);
typedef bool(*GetDLCDataByIndex_t)(void*, uint32_t, uint32_t, uint32_t*, bool*, char*, int);
typedef const char*(*GetAchievementDisplayAttribute_t)(void*, uint64_t, const char*, const char*, bool);
]]

Obfuscator.show = {}
Obfuscator.adult = {} -- appid -> true
Obfuscator.library = {} -- the adult apps in the library, these get blank art
Obfuscator.jobs = {} -- achievement requests waiting for their reply
Obfuscator.warned = {}

local function warnOnce(text)
	if Obfuscator.warned[text] then return end
	Obfuscator.warned[text] = true
	log.notifyWarn("obfuscator: " .. text)
end

-- which protobuf fields to blank. field -> group name, or a nested message.
-- app/descriptors: the fields holding the appid and steam's content descriptors, adult: blanked for adult games only
local function set(...)
	local out = {}
	for _, id in ipairs({ ... }) do out[id] = true end
	return out
end

local price = { [8] = "wallet", [9] = "wallet", [15] = "wallet", [55] = "wallet", [46] = { [6] = "wallet" } }
local storeItem = {
	app = 9, descriptors = 20, adult = set(6, 7, 8, 24, 30, 50, 51, 57, 58, 60),
	[40] = price, [41] = price, [43] = price,
}
local familyGroup = { [1] = "names", [5] = "region" }
local achievements = { [1] = { adult = set(2, 3, 4, 5) }, [3] = { adult = set(2) } }
local tokenUse = { [2] = "region", [3] = "region", [4] = "region", [5] = "region", [6] = "region" }

local LIBRARY = {
	[1] = { app = 1, descriptors = 79, library = true, adult = set(2, 6, 14, 16, 17, 18, 27, 39, 42, 65, 66, 67) },
}

local MESSAGES = {
	[751] = { [8] = "names", [14] = "names", [16] = "region", [21] = "region" }, -- ClientLogOnResponse
	[766] = { [2] = { app = 3, [15] = "names", adult = set(3, 55, 56, 71) } }, -- ClientPersonaState
	[768] = { [1] = "names", [2] = "region", [15] = "names" }, -- ClientAccountInfo
	[5456] = { [1] = "names" }, -- ClientEmailAddrInfo
	[5528] = { [1] = "wallet", [2] = "wallet", [3] = "wallet", [4] = "wallet", [5] = "wallet", [6] = "wallet" }, -- ClientWalletInfoUpdate
	[5536] = { [4] = "names", [5] = "region", [6] = "region", [7] = "region" }, -- ClientFriendProfileInfoResponse
	[5587] = { [3] = { [3] = "names" } }, -- ClientPlayerNicknameList
}

local SERVICES = {
	["Player.GetNicknameList#1"] = { [1] = { [2] = "names" } },
	["PlayerClient.NotifyFriendNicknameChanged#1"] = { [2] = "names" },
	["Player.GetPlayerLinkDetails#1"] = { [1] = { [1] = { [10] = "names", [11] = "names" }, [2] = { [9] = "names" } } },
	["Player.GetOwnedGames#1"] = { [2] = { app = 1, descriptors = 18, adult = set(2, 3, 4, 5, 8, 9, 10, 11, 12, 13, 19, 20) } },
	["Player.GetGameAchievements#1"] = achievements,
	["Achievements.GetGameAchievements#1"] = achievements,
	["FamilyGroups.GetFamilyGroup#1"] = familyGroup,
	["FamilyGroups.GetFamilyGroupForUser#1"] = { [8] = familyGroup },
	["FamilyGroups.GetSharedLibraryApps#1"] = { [1] = { app = 1, descriptors = 15, adult = set(6, 7, 8, 9, 12, 13) } },
	["UserAccount.GetClientWalletDetails#1"] = {
		[1] = "wallet", [2] = "region", [3] = "region", [4] = "region", [5] = "wallet", [6] = "wallet", [7] = "wallet",
		[10] = "wallet", [11] = "wallet", [14] = "wallet", [15] = "wallet",
	},
	["StoreBrowse.GetItems#1"] = { [1] = storeItem },
	["StoreBrowse.GetPriceStops#1"] = { [1] = { [1] = "wallet" }, [2] = "wallet" },
	["Store.GetDiscoveryQueue#1"] = { [8] = storeItem },
	["Community.GetApps#1"] = { [1] = { app = 1, descriptors = 17, adult = set(2, 3, 10) } },
	["Authentication.EnumerateTokens#1"] = { [1] = { [9] = tokenUse, [10] = tokenUse } },
	["TwoFactor.AddAuthenticator#1"] = { [6] = "names", [11] = "names" },
}

-- ADULT_ONLY and GRATUITOUS_SEXUAL. 1 is plain nudity, half the big RPGs carry that one
local ADULT = { [3] = true, [4] = true }

local function varint(p, at, to)
	local value, scale = 0, 1
	for i = at, math.min(at + 10, to) - 1 do
		local byte = p[i]
		value = value + (byte % 128) * scale
		if byte < 128 then return value, i + 1 end
		scale = scale * 128
	end
end

-- calls visit(field, wire, start, dataStart, stop) for every field, false when the bytes aren't a clean message.
-- start..stop is the field without its tag, so for strings it includes the length
local function eachField(p, at, to, visit)
	while at < to do
		local tag, start = varint(p, at, to)
		if not tag or tag < 8 or tag > 0xFFFFFFFF then return false end
		local wire = tag % 8
		local data, stop = start, nil
		if wire == 0 then
			local _, after = varint(p, start, to)
			stop = after
		elseif wire == 1 then
			stop = start + 8
		elseif wire == 5 then
			stop = start + 4
		elseif wire == 2 then
			local length, after = varint(p, start, to)
			if not length then return false end
			data, stop = after, after + length
		end
		if not stop or stop > to then return false end
		visit((tag - wire) / 8, wire, start, data, stop)
		at = stop
	end
	return true
end

local function remember(app, inLibrary)
	Obfuscator.adult[app] = true
	if inLibrary and Obfuscator.library[app] == nil then Obfuscator.library[app] = "new" end
end

-- adds {wire, start, stop} for every field to blank. app is inherited from the request when the message has none
local function collect(p, at, to, rule, edits, app)
	local found, adult = {}, false
	local clean = eachField(p, at, to, function(id, wire, start, data, stop)
		if id == rule.app and wire == 0 then app = varint(p, start, stop) end
		if id == rule.descriptors then
			while data and data < stop do
				local value, after = varint(p, data, stop)
				if ADULT[value] then adult = true end
				data = after
			end
		elseif rule[id] or (rule.adult and rule.adult[id]) then
			found[#found + 1] = { id, wire, start, data, stop }
		end
	end)
	if not clean then return false end
	if adult and app then remember(app, rule.library) end
	adult = (adult or Obfuscator.adult[app or 0]) and not Obfuscator.show.adult

	for _, field in ipairs(found) do
		local id, wire, start, data, stop = unpack(field)
		local action = rule[id]
		if adult and rule.adult and rule.adult[id] then
			edits[#edits + 1] = { wire, start, stop }
		elseif type(action) == "table" then
			if wire ~= 2 or not collect(p, data, stop, action, edits, app) then return false end
		elseif action and not Obfuscator.show[action] then
			edits[#edits + 1] = { wire, start, stop }
		end
	end
	return true
end

-- a zero that takes exactly `size` bytes. readers accept the extra continuation bytes
local function writeZero(p, at, size)
	for i = at, at + size - 2 do p[i] = 0x80 end
	p[at + size - 1] = 0
end

-- the field keeps its size, so nothing after it moves and no length has to change.
-- a string becomes "" and the room left over turns into field 2047, which no steam message has
local function blank(p, wire, start, stop)
	local size = stop - start
	if wire == 0 then return writeZero(p, start, size) end
	if wire ~= 2 then return ffi.fill(p + start, size) end
	if size < 4 then return writeZero(p, start, size) end
	p[start], p[start + 1], p[start + 2] = 0, 0xFA, 0x7F
	if size - 4 < 128 then
		p[start + 3] = size - 4
		return ffi.fill(p + start + 4, size - 4)
	end
	local length = size - 8
	for i = 0, 3 do
		p[start + 3 + i] = 0x80 + length % 128
		length = math.floor(length / 128)
	end
	p[start + 7] = length
	ffi.fill(p + start + 8, size - 8)
end

-- all or nothing: the bytes are only touched once the whole message parsed
Obfuscator.scrub = function(p, at, to, rule, app)
	local edits = {}
	if not collect(p, at, to, rule, edits, app) then return false end
	for _, edit in ipairs(edits) do blank(p, edit[1], edit[2], edit[3]) end
	return true
end

-- blank art: steam prefers the pictures in userdata/<account>/config/grid over its own. a picture you set yourself
-- is kept next to it as .hidden and comes back when adult games are shown again

local EMPTY_PNG = "\137PNG\r\n\26\n\0\0\0\rIHDR\0\0\0\1\0\0\0\1\8\6\0\0\0\31\21\196\137"
	.. "\0\0\0\11IDATx\218c`\0\2\0\0\5\0\1\233\250\220\216\0\0\0\0IEND\174B`\130"

local function readFile(path)
	local file = io.open(path, "rb")
	if not file then return nil end
	local text = file:read("*a")
	file:close()
	return text
end

local function writeFile(path, text)
	local file = io.open(path, "wb")
	if not file then return false end
	local ok = file:write(text)
	return file:close() and ok ~= nil
end

local function configDir()
	local xdg = os.getenv("XDG_CONFIG_HOME")
	if xdg and xdg ~= "" then return xdg .. "/SLSsteam" end
	return (os.getenv("HOME") or "") .. "/.config/SLSsteam"
end

local LIST = configDir() .. "/cache/obfuscator-apps.txt"

local function gridDir()
	local config = (os.getenv("HOME") or "") .. "/.steam/steam/userdata/" .. Obfuscator.account .. "/config"
	ffi.C.mkdir(config .. "/grid", 493) -- 0755
	return config .. "/grid/"
end

local ART = { "p", "", "_hero", "_logo" }

local function hideArt(folder, app)
	for _, kind in ipairs(ART) do
		local path = folder .. app .. kind
		local png = readFile(path .. ".png")
		if png and png ~= EMPTY_PNG then os.rename(path .. ".png", path .. ".png.hidden") end
		os.rename(path .. ".jpg", path .. ".jpg.hidden")
		if png ~= EMPTY_PNG then writeFile(path .. ".png", EMPTY_PNG) end
	end
end

local function restoreArt(folder, app)
	for _, kind in ipairs(ART) do
		local path = folder .. app .. kind
		if readFile(path .. ".png") == EMPTY_PNG then
			os.remove(path .. ".png")
			os.rename(path .. ".png.hidden", path .. ".png")
			os.rename(path .. ".jpg.hidden", path .. ".jpg")
		end
	end
end

Obfuscator.syncArt = function()
	if not Obfuscator.account then return end
	local want = Obfuscator.show.adult and "shown" or "hidden"
	local folder, apps = nil, {}
	for app, state in pairs(Obfuscator.library) do
		if state ~= want then
			folder = folder or gridDir()
			if want == "hidden" then hideArt(folder, app) else restoreArt(folder, app) end
			Obfuscator.library[app] = want
		end
		apps[#apps + 1] = app
	end
	if folder then writeFile(LIST, table.concat(apps, "\n") .. "\n") end
end

for app in (readFile(LIST) or ""):gmatch("%d+") do remember(tonumber(app), true) end

local HEADER = { [1] = "steamId", [10] = "source", [11] = "target", [12] = "service" }

local function readPacket(pkt)
	if pkt.body == nil then return nil end
	local p = ffi.cast("uint8_t*", ffi.C.unpack_user_data(pkt.body))
	local size = tonumber(pkt.size)
	if p == nil or size < 8 then return nil end
	local words = ffi.cast("uint32_t*", p)
	local kind, body = words[0] % 0x80000000, 8 + words[1]
	if body > size then return nil end
	return p, kind, body, size
end

local function readHeader(p, body)
	local header = {}
	eachField(p, 8, body, function(id, _, _, data, stop)
		if HEADER[id] then header[HEADER[id]] = ffi.string(p + data, stop - data) end
	end)
	return header
end

Obfuscator.recvPkt = function(pkt)
	local p, kind, body, size = readPacket(pkt)
	if not p then return end
	local rule, app = MESSAGES[kind], nil
	if kind == 146 or kind == 147 then -- service notifications and replies
		local header = readHeader(p, body)
		rule = SERVICES[header.service]
		if header.target then
			app = Obfuscator.jobs[header.target]
			Obfuscator.jobs[header.target] = nil
		end
	elseif kind == 751 then
		local id = readHeader(p, body).steamId
		if id and #id == 8 then
			local account = ffi.cast("const uint32_t*", ffi.cast("const char*", id))[0]
			if account ~= 0 then Obfuscator.account = account end
		end
	end
	if rule and not Obfuscator.scrub(p, body, size, rule, app) then
		warnOnce("couldn't read a steam message, something may stay visible")
	end
	Obfuscator.syncArt()
end

-- the reply to an achievement request doesn't say which game it was for
Obfuscator.sendPkt = function(pkt)
	local p, kind, body, size = readPacket(pkt)
	if not p or kind ~= 151 then return end
	local header = readHeader(p, body)
	if SERVICES[header.service] ~= achievements or not header.source then return end
	eachField(p, body, size, function(id, wire, start, _, stop)
		if id == 1 and wire == 0 then Obfuscator.jobs[header.source] = varint(p, start, stop) % 0x1000000 end
	end)
end

local function withLock(action)
	local mutex = LuaMutex()
	local ok, err = pcall(action)
	mutex:unlock()
	if not ok then log.warn("obfuscator: " .. tostring(err)) end
end

local function hook(name, ctype, address, replacement)
	jit.off(replacement)
	Obfuscator[name] = { callback = ffi.cast(ctype, replacement), hook = LuaHook(name, address) }
	Obfuscator[name].original = ffi.cast(ctype, ffi.C.place_lua_hook(Obfuscator[name].hook.index, Obfuscator[name].callback))
end

-- the library reaches the ui as one CAppOverview_Change message, written by its _InternalSerialize
local function hookLibrary()
	local size = VFTableInfo_t("19CAppOverview_Change", "GetCachedSize", 10)
	local serialize = VFTableInfo_t("19CAppOverview_Change", "_InternalSerialize", 12)
	if not size:init() or not serialize:init() then return false end
	-- mov eax, [rdi+0x14]; ret. anything else means steam moved the table around
	if ffi.string(ffi.cast("const char*", size.ptr), 4) ~= "\139\71\20\195" then return false end
	local cachedSize = ffi.cast("CachedSize_t", size.ptr)

	hook("serializeLibrary", "SerializeLibrary_t", serialize.ptr, function(message, target, stream)
		local stop = target
		withLock(function()
			stop = Obfuscator.serializeLibrary.original(message, target, stream)
			local length = tonumber(stop - target)
			if length ~= cachedSize(message) or not Obfuscator.scrub(target, 0, length, LIBRARY) then
				warnOnce("couldn't read the library, adult games may stay visible")
			end
			Obfuscator.syncArt()
		end)
		return stop
	end)
	return true
end

local function hookDlc()
	local info = VFTableInfo_t("14IClientAppsMap", "BGetDLCDataByIndex")
	if not info:init() then return false end
	hook("getDlc", "GetDLCDataByIndex_t", info.ptr, function(apps, app, index, dlc, available, name, length)
		local found = false
		withLock(function()
			found = Obfuscator.getDlc.original(apps, app, index, dlc, available, name, length)
			if Obfuscator.adult[app] and not Obfuscator.show.adult and name ~= nil and length > 0 then name[0] = 0 end
		end)
		return found
	end)
	return true
end

local NOTHING = ffi.new("char[1]")

local function hookAchievements()
	local info = VFTableInfo_t("19IClientUserStatsMap", "GetAchievementDisplayAttribute")
	if not info:init() then return false end
	hook("getAchievement", "GetAchievementDisplayAttribute_t", info.ptr, function(stats, game, name, attribute, flag)
		local text = nil
		withLock(function()
			text = Obfuscator.getAchievement.original(stats, game, name, attribute, flag)
			if text ~= nil and Obfuscator.adult[tonumber(game % 0x1000000)] and not Obfuscator.show.adult then text = NOTHING end
		end)
		return text
	end)
	return true
end

Obfuscator.configLoaded = function()
	local show = {}
	local ok, groups = pcall(function() return SLS.config:getStringList("ObfuscatorShow") end)
	for _, group in ipairs(ok and type(groups) == "table" and groups or {}) do show[group:lower()] = true end
	-- obsmode, while OBS is closed. adult games stay hidden: their art needs a steam restart to change
	if Obfuscator.paused then show.names, show.wallet, show.region, show.time = true, true, true, true end
	Obfuscator.show = show
	-- the ui runs in processes steam starts later, they inherit this
	if not show.time then
		ffi.C.setenv("TZ", "UTC", 1)
	elseif Obfuscator.timezone then
		ffi.C.setenv("TZ", Obfuscator.timezone, 1)
	else
		ffi.C.unsetenv("TZ")
	end
	ffi.C.tzset()
	Obfuscator.syncArt()
end

Obfuscator.timezone = os.getenv("TZ")

if not hookLibrary() then warnOnce("this steam build isn't supported yet, adult games stay visible in the library") end
if not hookDlc() then warnOnce("DLC names of adult games stay visible") end
if not hookAchievements() then warnOnce("achievement names of adult games stay visible") end

SLS.registerCallback("SLSsteam::configLoaded", Obfuscator.configLoaded)
SLS.registerCallback("Network::recvPkt", Obfuscator.recvPkt)
SLS.registerCallback("Network::sendPkt", Obfuscator.sendPkt)
log.notify("obfuscator: loaded")
