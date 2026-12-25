-- name: holdupdates
-- author: one-eyed-queen
-- version: 2026.12.25
-- desc: keeps the games you list on the version they have, for mods

-- `HoldUpdates: [440, 620]` in config.yaml. steam learns about a new version from two messages, the held games get
-- taken out of both. an update steam already knows about still installs, so let the game update once before listing it

Events = Events or { handlers = {} }
if HoldUpdates then return end
HoldUpdates = { held = {} }

-- message -> its list of apps, both start an entry with the appid in field 1
local LISTS = { [8902] = 5, [8904] = 1 } -- ClientPICSChangesSinceResponse, ClientPICSProductInfoResponse
local UNUSED = 15 * 8 + 2 -- a field neither message has, so steam skips the entry

HoldUpdates.received = function(message)
	local list = LISTS[message.kind]
	if not list or not next(HoldUpdates.held) then return end
	local p, entries = message.p, {}
	local clean = Events.eachField(p, message.body, message.size, function(field, wire, tagStart, start, stop)
		if field ~= list or wire ~= 2 then return end
		Events.eachField(p, start, stop, function(id, kind, _, from, to)
			if id == 1 and kind == 0 then entries[tagStart] = Events.varint(p, from, to) end
		end)
	end)
	if not clean then return end
	for tagStart, app in pairs(entries) do
		-- without any info on the app steam couldn't even start it, so the first one gets through
		if HoldUpdates.held[app] and Events.nameOf(app) then
			p[tagStart] = UNUSED
			log.info("holdupdates: kept news about " .. app .. " from steam")
		end
	end
end

SLS.registerCallback("SLSsteam::configLoaded", function()
	local ok, apps = pcall(function()
		return SLS.config:getNode("HoldUpdates").isDefined and SLS.config:getIntList("HoldUpdates") or {}
	end)
	HoldUpdates.held = {}
	for _, app in ipairs(ok and apps or {}) do HoldUpdates.held[app] = true end
end)

Events.handlers[#Events.handlers + 1] = HoldUpdates
