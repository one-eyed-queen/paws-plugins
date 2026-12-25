-- name: lowmem
-- author: one-eyed-queen
-- version: 2026.12.25
-- desc: warns when memory is low as a game starts, and says what uses the most

Events = Events or { handlers = {} }
if LowMem then return end
LowMem = {}

local DEFAULT = 1500 -- MB, change it with LowMemory in config.yaml
local OWN = { steam = true, steamwebhelper = true }

LowMem.started = function()
	local free = tonumber((Events.read("/proc/meminfo") or ""):match("MemAvailable:%s*(%d+)"))
	if not free or free / 1024 >= (tonumber(Events.setting("LowMemory")) or DEFAULT) then return end
	local total, names = {}, {}
	for _, process in ipairs(Events.processes()) do
		if not OWN[process.name] then
			if not total[process.name] then names[#names + 1] = process.name end
			total[process.name] = (total[process.name] or 0) + process.memory
		end
	end
	table.sort(names, function(a, b) return total[a] > total[b] end)
	local top = {}
	for i = 1, math.min(#names, 3) do top[i] = string.format("%s %.1f GB", names[i], total[names[i]] / 1048576) end
	log.notifyWarn(string.format("%.1f GB of memory left. using the most: %s", free / 1048576, table.concat(top, ", ")))
end

Events.handlers[#Events.handlers + 1] = LowMem
