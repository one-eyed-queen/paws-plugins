-- name: configguard
-- author: one-eyed-queen
-- version: 2026.12.24
-- desc: keeps a copy of AdditionalDepots and DecryptionKeys and warns when the config loses them

ConfigGuard = ConfigGuard or {}
if ConfigGuard.setup then return end
ConfigGuard.setup = true
ConfigGuard.warned = false

local function configDir()
	local xdg = os.getenv("XDG_CONFIG_HOME")
	if xdg and xdg ~= "" then return xdg .. "/SLSsteam" end
	return (os.getenv("HOME") or "") .. "/.config/SLSsteam"
end
ConfigGuard.copy = configDir() .. "/paws-keyguard.yaml"

local function readDepots()
	local ok, value = pcall(function() return SLS.config:getIntList("AdditionalDepots") end)
	return ok and type(value) == "table" and value or {}
end

local function readKeys()
	local result = {}
	local ok, node = pcall(function() return SLS.config:getNode("DecryptionKeys") end)
	if not ok or not node or not node.isDefined or not node.isMap then return result end
	for _, pair in pairs(node:asPairList()) do
		local okPair, depot, key = pcall(function() return pair[1]:asInt(), pair[2]:asString() end)
		if okPair then result[#result + 1] = { depot, key } end
	end
	table.sort(result, function(p, q) return p[1] < q[1] end)
	return result
end

local function render(list, keys)
	local lines = { "AdditionalDepots:" }
	local sorted = {}
	for i, depot in ipairs(list) do sorted[i] = depot end
	table.sort(sorted)
	for _, depot in ipairs(sorted) do lines[#lines + 1] = "  - " .. tostring(depot) end
	lines[#lines + 1] = ""
	lines[#lines + 1] = "DecryptionKeys:"
	for _, pair in ipairs(keys) do
		lines[#lines + 1] = "  " .. tostring(pair[1]) .. ': "' .. tostring(pair[2]) .. '"'
	end
	return table.concat(lines, "\n") .. "\n"
end

local function readCopy()
	local file = io.open(ConfigGuard.copy, "r")
	if not file then return nil end
	local text = file:read("*a")
	file:close()
	return text
end

local function countRows(text)
	local rows = 0
	for _ in (text or ""):gmatch("\n  [%-%d]") do rows = rows + 1 end
	return rows
end

ConfigGuard.check = function()
	local list, keys = readDepots(), readKeys()
	if #list > 0 or #keys > 0 then
		ConfigGuard.warned = false
		local text = render(list, keys)
		if text ~= readCopy() then
			local file = io.open(ConfigGuard.copy, "w")
			if file then
				file:write(text)
				file:close()
			else
				log.warn("configguard: couldn't write " .. ConfigGuard.copy)
			end
		end
		return
	end
	local rows = countRows(readCopy())
	if rows > 0 and not ConfigGuard.warned then
		ConfigGuard.warned = true
		log.notifyWarn("configguard: depots and keys are gone from the config. " .. rows .. " row(s) saved in " .. ConfigGuard.copy)
	end
end

SLS.registerCallback("SLSsteam::configLoaded", ConfigGuard.check)
log.info("configguard: loaded")
