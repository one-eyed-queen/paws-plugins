-- name: healthcheck
-- author: one-eyed-queen
-- version: 2026.12.24
-- desc: checks the download setup when steam starts and when the config changes

HealthCheck = HealthCheck or {}
if HealthCheck.setup then return end
HealthCheck.setup = true
HealthCheck.last = nil
HealthCheck.started = false

local function readInts(name)
	local ok, value = pcall(function() return SLS.config:getIntList(name) end)
	return ok and type(value) == "table" and value or {}
end

local function readString(name, default)
	local ok, value = pcall(function() return SLS.config:getString(name, default) end)
	return string.lower(tostring(ok and value or default))
end

local function readKeys()
	local result = {}
	local ok, node = pcall(function() return SLS.config:getNode("DecryptionKeys") end)
	if not ok or not node or not node.isDefined or not node.isMap then return result end
	for _, pair in pairs(node:asPairList()) do
		local okPair, depot, key = pcall(function() return pair[1]:asInt(), pair[2]:asString() end)
		if okPair then result[depot] = key end
	end
	return result
end

local function isKey(value)
	return type(value) == "string" and #value == 64 and not value:find("[^0-9a-fA-F]")
end

local function few(items)
	table.sort(items)
	local shown = {}
	for i = 1, math.min(#items, 6) do shown[i] = tostring(items[i]) end
	return table.concat(shown, ", ") .. (#items > 6 and ", ..." or "")
end

HealthCheck.problems = function()
	local result = {}
	local depots, keys = readInts("AdditionalDepots"), readKeys()
	local missing = {}
	for _, depot in ipairs(depots) do
		if not isKey(keys[depot]) then missing[#missing + 1] = depot end
	end
	if #missing > 0 then result[#result + 1] = #missing .. " depot(s) without a key: " .. few(missing) end
	local bad = {}
	for depot, key in pairs(keys) do if not isKey(key) then bad[#bad + 1] = depot end end
	if #bad > 0 then result[#result + 1] = #bad .. " malformed key(s): " .. few(bad) end
	local downloads = Downloader ~= nil and Downloader.ready == true
	if #depots > 0 and not downloads then result[#result + 1] = "AdditionalDepots is set but the download plugin isn't running" end
	local disableUpdates = readString("DisableUpdates", "yes")
	if downloads and (disableUpdates == "yes" or disableUpdates == "true" or disableUpdates == "on" or disableUpdates == "1") then
		result[#result + 1] = "DisableUpdates is on, downloads will show 0 B"
	end
	return result, #depots
end

HealthCheck.report = function(when)
	local problems, depots = HealthCheck.problems()
	local summary = table.concat(problems, "\n")
	if #problems == 0 then
		log.info("healthcheck: ok " .. depots .. " depot(s) " .. when)
	else
		for _, problem in ipairs(problems) do log.warn("healthcheck: " .. problem) end
	end
	if summary ~= HealthCheck.last then
		if #problems > 0 then log.notifyWarn("healthcheck:\n" .. summary)
		elseif HealthCheck.last ~= nil then log.notify("healthcheck: ok again") end
		HealthCheck.last = summary
	end
end

SLS.registerCallback("SLSsteam::initialized", function()
	HealthCheck.started = true
	HealthCheck.report("at start")
end)

SLS.registerCallback("SLSsteam::configLoaded", function()
	if HealthCheck.started then HealthCheck.report("after a config change") end
end)

log.info("healthcheck: loaded")
