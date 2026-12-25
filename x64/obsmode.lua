-- name: obsmode
-- author: one-eyed-queen
-- version: 2026.12.25
-- desc: names, wallet, region and time only get hidden while OBS is open

-- start OBS before steam. what steam loaded before OBS was open stays visible until steam restarts, so it says so.
-- once hidden it stays hidden until steam restarts, and adult games are always hidden

Events = Events or { handlers = {} }
if ObsMode then return end
ObsMode = {}

if not Obfuscator or not Events.ready then
	log.notifyWarn("obsmode needs the obfuscator and events plugins")
	return
end

local EVERY = 10 -- seconds
local checked = 0

local function obsRunning()
	for _, process in ipairs(Events.processes()) do
		if process.name == "obs" then return true end
	end
	return false
end

Obfuscator.paused = not obsRunning()

ObsMode.tick = function(now)
	if not Obfuscator.paused or now - checked < EVERY then return end
	checked = now
	if not obsRunning() then return end
	Obfuscator.paused = false
	Obfuscator.configLoaded()
	log.notifyWarn("OBS is open. restart steam before you go live, it still shows what it loaded earlier")
end

Events.handlers[#Events.handlers + 1] = ObsMode
