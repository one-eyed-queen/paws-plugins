-- name: savebackup
-- author: one-eyed-queen
-- version: 2026.12.25
-- desc: copies a game's saves when you quit it and keeps the last 10 copies

-- SaveBackup in config.yaml lists the save folder per appid. the copies are in ~/.config/SLSsteam/saves/<appid>/

Events = Events or { handlers = {} }
if SaveBackup then return end
SaveBackup = {}

-- skips the copy when nothing changed since the last one, so quitting often doesn't push out the older saves
local SCRIPT = [[
sleep 5
if [ ! -e "$1" ]; then notify-send savebackup "$3: there's nothing at $1"; exit; fi
mkdir -p "$2" && cd "$2" || exit
last=$(ls -1 *.tar.gz 2>/dev/null | tail -n 1)
if [ -n "$last" ] && [ -z "$(find "$1" -newer "$last" -print -quit)" ]; then exit; fi
if tar -czf new.part -C "$(dirname "$1")" "$(basename "$1")"; then
	mv new.part "$(date +%Y-%m-%d_%H-%M-%S).tar.gz"
	ls -1 *.tar.gz | head -n -10 | while read -r old; do rm -f "$old"; done
else
	rm -f new.part
	notify-send savebackup "couldn't back up the saves of $3"
fi
]]

SaveBackup.stopped = function(game)
	local folder = Events.settingByApp("SaveBackup")[game.app]
	if not folder then return end
	folder = folder:gsub("^~", function() return Events.home end):gsub("/+$", "")
	Events.run("sh", "-c", SCRIPT, "savebackup", folder, Events.dir .. "/saves/" .. game.id, game.name)
end

Events.handlers[#Events.handlers + 1] = SaveBackup
