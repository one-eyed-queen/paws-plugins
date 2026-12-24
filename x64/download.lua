-- name: download
-- author: ciscosweater, one-eyed-queen
-- version: 2026.12.24-x64
-- desc: downloads for AdditionalDepots, on the 64-bit steam client

Downloader = Downloader or {}
Downloader.resetConfig = function() Downloader.configDepots = {}; Downloader.depotKeys = {} end
Downloader.resetConfig()
if Downloader.setup then return end
Downloader.setup = true

local ffi = require("ffi")
local function loadTier0()
	local besideClient, mapped, maps
	maps = io.open("/proc/self/maps", "r")
	if maps then
		for line in maps:lines() do
			if not besideClient then
				local client = line:match("(/%S*steamclient%.so)")
				if client then
					local folder = client:match("^(.*)/")
					if folder then besideClient = folder .. "/libtier0_s.so" end
				end
			end
			if not mapped then mapped = line:match("(/%S*libtier0_s%.so)") end
		end
		maps:close()
	end
	for _, path in ipairs({ besideClient, mapped }) do
		if path then
			local ok, lib = pcall(ffi.load, path)
			if ok then return lib end
		end
	end
	for _, path in ipairs({ "libtier0_s.so", "tier0_s" }) do
		local ok, lib = pcall(ffi.load, path)
		if ok then return lib end
	end
	error("no tier0")
end
if not ffi.abi("64bit") then log.notifyError("download: wrong arch"); return end
local ok, tier0 = pcall(loadTier0)
if not ok then log.notifyError("download: " .. tostring(tier0)); return end

ffi.cdef[[
int snprintf(char*, size_t, const char*, ...);
unsigned long long strtoull(const char*, char*, int);
void* Plat_Alloc(int);
void Plat_Free(void*);
void* place_lua_hook(const int, const void*);
typedef struct { uint32_t* mem; uint32_t alloc; uint32_t grow; uint32_t size; } DepotVector_t;
typedef struct { uint32_t id; uint8_t pad[0x54]; DepotVector_t depots; } PackageInfo_t;
typedef PackageInfo_t*(*GetPackage_t)(void*, uint32_t, uint64_t);
typedef int(*GetBinary_t)(void*, uint32_t, const char*, int8_t*, uint32_t);
typedef bool(*GetManifestRequestCode_t)(void*, uint32_t, uint32_t, uint64_t, const char*, uint64_t*);
]]

local steamclient = memhlp.getModule("steamclient.so")
local getPackageAddr = memhlp.getJmpTarget(memhlp.patternScan("E8 ? ? ? ? 83 78 18 03 0F 84", steamclient))
local getManifestRequestCodeAddr = memhlp.getJmpTarget(memhlp.patternScan("E8 ? ? ? ? 83 F8 01 0F 85 ? ? ? ? 31 F6 48 89 DF", steamclient))
local configStoreMap = VFTableInfo_t("21IClientConfigStoreMap", "GetBinary")
if not configStoreMap:init() then log.notifyError("download: no map"); return end
local configStore = VFTableInfo_t("12CConfigStore", "GetBinary", configStoreMap.index)
if not configStore:init() then log.notifyError("download: no store"); return end

Downloader.package = nil
Downloader.depotsPending = false
Downloader.originalDepots = {}
Downloader.originalsSaved = false
Downloader.providers = {
	{ name = "wudrm", url = "https://gmrc.wudrm.com/manifest/" },
	{ name = "rescue", url = "https://rapid-thunder-fba1wirecutter.7ucking.workers.dev/rescue/" },
}
Downloader.requestTimeout = 4
Downloader.totalTimeout = 8
Downloader.cacheSeconds = 300
Downloader.retrySeconds = 30
Downloader.cacheLimit = 500
Downloader.codes = {}
Downloader.retryAfter = {}
Downloader.providerState = {}

Downloader.withLock = function(label, fallback, action)
	local ok, mutex = pcall(LuaMutex)
	if not ok then return type(fallback) == "function" and fallback() or fallback end
	local done, value = pcall(action, mutex)
	if not done then value = type(fallback) == "function" and fallback() or fallback end
	pcall(function() mutex:unlock() end)
	return value
end

Downloader.mergedDepots = function()
	local result, seen = {}, {}
	for _, list in ipairs({ Downloader.originalDepots, Downloader.configDepots }) do
		for _, id in ipairs(list) do
			if type(id) == "number" and id > 0 and id == math.floor(id) and not seen[id] then
				seen[id] = true
				result[#result + 1] = id
			end
		end
	end
	return result
end

Downloader.applyDepots = function()
	local package = Downloader.package
	if package == nil or package.id ~= 0 then return end
	local vector = package.depots
	if vector == nil or vector.mem == nil then return end
	local memory = vector.mem
	local count = tonumber(vector.size) or 0
	local growth = vector.grow
	if count < 0 or count > 0x10000 or (tonumber(vector.alloc) or 0) < count then return end
	if not Downloader.originalsSaved then
		for i = 0, count - 1 do Downloader.originalDepots[#Downloader.originalDepots + 1] = memory[i] end
		Downloader.originalsSaved = true
	end
	local merged = Downloader.mergedDepots()
	if #merged < 1 then return end
	local same = #merged == count
	if same then
		for i = 0, count - 1 do
			if memory[i] ~= merged[i + 1] then same = false; break end
		end
	end
	if same then return end
	local replacement = ffi.cast("uint32_t*", tier0.Plat_Alloc(4 * #merged))
	if replacement == nil then return end
	for i = 0, #merged - 1 do replacement[i] = merged[i + 1] end
	vector.mem = replacement
	vector.size = #merged
	vector.alloc = vector.size
	vector.grow = growth
	tier0.Plat_Free(memory)
end

Downloader.onGetPackage = ffi.cast("GetPackage_t", function(cache, id, mask)
	local result = nil
	return Downloader.withLock("P", function() return result end, function()
		result = Downloader.getPackage(cache, id, mask)
		if id ~= 0 or result == nil then return result end
		if Downloader.package ~= nil and Downloader.package ~= result then
			Downloader.package, Downloader.originalDepots, Downloader.originalsSaved = nil, {}, false
		end
		if not Downloader.depotsPending then return result end
		if Downloader.package == nil then Downloader.package = result end
		Downloader.applyDepots()
		Downloader.depotsPending = false
		return result
	end)
end)

Downloader.keyToBytes = function(depot, key)
	if #key ~= 64 then return nil end
	local bytes = {}
	for i = 1, 64, 2 do
		local n = tonumber(key:sub(i, i + 1), 16)
		if n == nil then return nil end
		bytes[#bytes + 1] = n
	end
	return bytes
end

Downloader.onGetBinary = ffi.cast("GetBinary_t", function(store, bank, name, out, size)
	local count = 0
	return Downloader.withLock("B", function() return count end, function()
		count = Downloader.getBinary(store, bank, name, out, size)
		local hit = ffi.string(name):match("%d+\\DecryptionKey")
		if hit == nil then return count end
		local key = Downloader.depotKeys[tonumber(hit:match("%d+"))]
		if key == nil then return count end
		local bytes = Downloader.keyToBytes(0, key)
		if bytes == nil then return count end
		for i = 0, #bytes - 1 do out[i] = bytes[i + 1] end
		return #bytes
	end)
end)

Downloader.u64ToString = function(value)
	local buf = ffi.new("char[24]")
	ffi.C.snprintf(buf, 24, "%llu", ffi.cast("uint64_t", value))
	return ffi.string(buf)
end

Downloader.parseCode = function(raw, manifest)
	if raw == nil then return nil end
	local trimmed = tostring(raw):gsub("^%s+", ""):gsub("%s+$", "")
	if #trimmed >= 2 and trimmed:sub(1, 1) == '"' and trimmed:sub(-1) == '"' then trimmed = trimmed:sub(2, -2) end
	if not trimmed:match("^%d+$") or trimmed:match("^0+$") then return nil end
	local digits = trimmed:gsub("^0+", "")
	if #digits < 8 or #trimmed > 20 then return nil end
	if manifest ~= nil and digits == tostring(manifest):gsub("^0+", "") then return nil end
	local value = ffi.C.strtoull(trimmed, ffi.cast("char*", 0), 10)
	if Downloader.u64ToString(value) ~= digits then return nil end
	return digits
end

Downloader.clearCaches = function() Downloader.codes, Downloader.retryAfter, Downloader.providerState = {}, {}, {} end

Downloader.pruneCaches = function()
	local now = os.time()
	for key, value in pairs(Downloader.codes) do
		if type(value) ~= "table" or now - (value.t or 0) >= Downloader.cacheSeconds then Downloader.codes[key] = nil end
	end
	for key, value in pairs(Downloader.retryAfter) do if value <= now then Downloader.retryAfter[key] = nil end end
	local count = 0
	for _ in pairs(Downloader.codes) do count = count + 1 end
	if count > Downloader.cacheLimit then Downloader.codes = {} end
end

Downloader.coolingDown = function(name)
	local state = Downloader.providerState[name]
	if state == nil then return false end
	if state.e <= os.time() then Downloader.providerState[name] = nil; return false end
	return true
end

Downloader.noteFailure = function(name, reason)
	local now = os.time()
	local state = Downloader.providerState[name] or { c = 0, e = 0 }
	state.c = state.c + 1
	if state.c >= 3 then state.e = now + Downloader.retrySeconds; state.c = 0 end
	Downloader.providerState[name] = state
end

Downloader.askProvider = function(provider, manifest, timeout)
	if Downloader.coolingDown(provider.name) then return nil, "cold" end
	local url = tostring(provider.url):gsub("/+$", "") .. "/" .. manifest
	local ok, raw = pcall(curl.downloadString, url, timeout)
	if not ok then Downloader.noteFailure(provider.name, "err"); return nil, "err" end
	local code = Downloader.parseCode(raw, manifest)
	if code == nil then
		local reason = "bad"
		if raw == nil or raw == "" then reason = "empty" end
		Downloader.noteFailure(provider.name, reason)
		return nil, reason
	end
	Downloader.providerState[provider.name] = nil
	return code, "ok"
end

Downloader.requestCode = function(id)
	if id == nil then return nil end
	local manifest = Downloader.u64ToString(id)
	if manifest == "0" then return nil end
	Downloader.pruneCaches()
	local now = os.time()
	local hit = Downloader.codes[manifest]
	if hit ~= nil and now - (hit.t or 0) < Downloader.cacheSeconds then
		return ffi.C.strtoull(hit.v, ffi.cast("char*", 0), 10)
	end
	local untilTime = Downloader.retryAfter[manifest]
	if untilTime ~= nil and untilTime > now then return nil end
	local deadline = now + Downloader.totalTimeout
	local notes = {}
	for _, provider in ipairs(Downloader.providers) do
		local left = deadline - os.time()
		if left < 1 then
			notes[#notes + 1] = provider.name .. "=none"
		else
			local timeout = math.max(1, math.min(provider.timeout or Downloader.requestTimeout, left))
			local code, reason = Downloader.askProvider(provider, manifest, timeout)
			notes[#notes + 1] = provider.name .. "=" .. reason
			if code ~= nil then
				Downloader.codes[manifest] = { v = code, t = os.time() }
				Downloader.retryAfter[manifest] = nil
				return ffi.C.strtoull(code, ffi.cast("char*", 0), 10)
			end
		end
	end
	Downloader.retryAfter[manifest] = os.time() + Downloader.retrySeconds
	return nil
end

Downloader.onGetManifestRequestCode = ffi.cast("GetManifestRequestCode_t", function(a, app, depot, manifest, branch, out)
	local ok = false
	return Downloader.withLock("M", function() return ok end, function()
		ok = Downloader.getManifestRequestCode(a, app, depot, manifest, branch, out)
		if out[0] ~= ffi.cast("uint64_t", 0) then return ok end
		local code = Downloader.requestCode(manifest)
		if code == nil then return ok end
		out[0] = code
		return true
	end)
end)

Downloader.getPackageHook = LuaHook("GetPackage", getPackageAddr)
Downloader.getPackage = ffi.cast("GetPackage_t", ffi.C.place_lua_hook(Downloader.getPackageHook.index, Downloader.onGetPackage))
Downloader.getBinaryHook = LuaHook("GetBinary", configStore.ptr)
Downloader.getBinary = ffi.cast("GetBinary_t", ffi.C.place_lua_hook(Downloader.getBinaryHook.index, Downloader.onGetBinary))
Downloader.getManifestRequestCodeHook = LuaHook("GetManifestRequestCode", getManifestRequestCodeAddr)
Downloader.getManifestRequestCode = ffi.cast("GetManifestRequestCode_t", ffi.C.place_lua_hook(Downloader.getManifestRequestCodeHook.index, Downloader.onGetManifestRequestCode))

Downloader.configLoaded = function()
	Downloader.resetConfig()
	Downloader.configDepots = SLS.config:getIntList("AdditionalDepots")
	Downloader.depotsPending = true
	local node = SLS.config:getNode("DecryptionKeys")
	if not node.isDefined then return end
	for _, pair in pairs(node:asPairList()) do
		Downloader.depotKeys[pair[1]:asInt()] = pair[2]:asString()
	end
end

Downloader.luaReload = function() Downloader.resetConfig(); Downloader.clearCaches(); Downloader.applyDepots() end
SLS.registerCallback("SLSsteam::configLoaded", Downloader.configLoaded)
SLS.registerCallback("SLSsteam::luaReload", Downloader.luaReload)
Downloader.ready = true
log.notify("download: loaded")
