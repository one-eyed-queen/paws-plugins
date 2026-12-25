-- name: playlog
-- author: one-eyed-queen
-- version: 2026.12.25
-- desc: keeps your own history of what you played and for how long

-- one line per session in ~/.config/SLSsteam/playlog.tsv: start (unix time), seconds, appid, name

Events = Events or { handlers = {} }
if PlayLog then return end
PlayLog = {}

PlayLog.stopped = function(game)
	Events.write(Events.dir .. "/playlog.tsv", string.format("%d\t%d\t%s\t%s\n",
		game.started, os.time() - game.started, game.id, (game.name:gsub("%c", " "))), "ab")
end

Events.handlers[#Events.handlers + 1] = PlayLog
