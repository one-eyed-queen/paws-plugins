-- name: depotkeys
-- author: one-eyed-queen
-- version: 2026.12.24
-- desc: looks up missing depot keys in Sudama's key list, writes them to paws-freshen.yaml

DepotKeys = DepotKeys or {}
if DepotKeys.setup then return end
DepotKeys.setup = true

DepotKeys.url = "https://api.993499094.xyz/depotkeys.json"
DepotKeys.timeout = 30
local function configDir()
	local xdg = os.getenv("XDG_CONFIG_HOME")
	if xdg and xdg ~= "" then return xdg .. "/SLSsteam" end
	return (os.getenv("HOME") or "") .. "/.config/SLSsteam"
end
DepotKeys.output = configDir() .. "/paws-freshen.yaml"

local function isKey(value)
	return type(value) == "string" and #value == 64 and not value:find("[^0-9a-fA-F]")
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

DepotKeys.missing = function()
	local ok, depots = pcall(function() return SLS.config:getIntList("AdditionalDepots") end)
	if not ok or type(depots) ~= "table" then return {} end
	local keys, missing = readKeys(), {}
	for _, depot in ipairs(depots) do
		if not isKey(keys[depot]) then missing[#missing + 1] = depot end
	end
	table.sort(missing)
	return missing
end

DepotKeys.lookup = function(text, depots)
	local found = {}
	for _, depot in ipairs(depots) do
		local key = text:match('"' .. depot .. '"%s*:%s*"(%x+)"')
		if isKey(key) then found[#found + 1] = { depot, key:lower() } end
	end
	return found
end

local function save(found)
	local lines = { "DecryptionKeys:" }
	for _, pair in ipairs(found) do lines[#lines + 1] = "  " .. pair[1] .. ': "' .. pair[2] .. '"' end
	local file = io.open(DepotKeys.output, "w")
	if not file then return false end
	file:write(table.concat(lines, "\n") .. "\n")
	file:close()
	return true
end

DepotKeys.check = function()
	local missing = DepotKeys.missing()
	if #missing == 0 then return end
	local ok, text = pcall(curl.downloadString, DepotKeys.url, DepotKeys.timeout)
	if not ok or type(text) ~= "string" or #text < 2 then return end
	local found = DepotKeys.lookup(text, missing)
	if #found == 0 then
		log.notifyWarn("depotkeys: " .. #missing .. " depot key(s) missing, none of them in the list")
		return
	end
	if not save(found) then return end
	log.notify("depotkeys: " .. #found .. "/" .. #missing .. " missing key(s) found, saved to " .. DepotKeys.output)
end

SLS.registerCallback("SLSsteam::initialized", DepotKeys.check)
log.info("depotkeys: loaded")
