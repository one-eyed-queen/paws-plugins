-- name: nowplaying
-- author: one-eyed-queen
-- version: 2026.12.25
-- desc: writes the running game to cache/nowplaying.json, for a status bar or a website

-- {"appid": 440, "name": "Team Fortress 2", "started": 1798172807}, or {} when nothing runs.
-- games the obfuscator hides are left out

Events = Events or { handlers = {} }
if NowPlaying then return end
NowPlaying = {}

local function escape(text)
	return (text:gsub('[%c"\\]', function(char) return string.format("\\u%04x", char:byte()) end))
end

local function update()
	local latest
	for _, game in pairs(Events.games) do
		if not Events.isHidden(game.app) and (not latest or game.started > latest.started) then latest = game end
	end
	Events.write(Events.dir .. "/cache/nowplaying.json", latest and string.format(
		'{"appid": %d, "name": "%s", "started": %d}\n', latest.app, escape(latest.name), latest.started) or "{}\n")
end

NowPlaying.started = update
NowPlaying.stopped = update
-- a crash leaves the last game in the file
SLS.registerCallback("SLSsteam::configLoaded", function() if Events.ready then update() end end)

Events.handlers[#Events.handlers + 1] = NowPlaying
