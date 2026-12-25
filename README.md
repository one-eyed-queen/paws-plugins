# paws-plugins

Lua plugins for [SLSsteam](https://github.com/AceSLS/SLSsteam), installed by [paws](https://github.com/one-eyed-queen/paws).

| Plugin | What it does |
|---|---|
| `download` | Downloads for `AdditionalDepots`. paws installs the build that fits your Steam client and keeps it up to date |
| `ticket` | Ownership ticket for apps whose own request fails |
| `depotkeys` | Looks up missing depot keys, writes them to `paws-freshen.yaml` |
| `configguard` | Keeps a copy of `AdditionalDepots` and `DecryptionKeys` in `paws-keyguard.yaml`, warns when the config loses them |
| `healthcheck` | Checks the download setup when Steam starts and when the config changes |
| `cardfarm` | Lists the games you can farm cards in and idles the one paws asks for |
| `obfuscator` | Blanks personal details and adult games in the client, for streaming and screenshots |
| `events` | Needed by the plugins below, tells them when a game starts or stops |
| `gamehooks` | Runs your own script when a game starts and stops |
| `lowmem` | Warns when memory is low as a game starts and names the three biggest programs |
| `nowplaying` | Writes the running game to `cache/nowplaying.json`, for a status bar or a website |
| `playlog` | Keeps a history of what you played and for how long in `playlog.tsv` |
| `savebackup` | Copies a game's saves when you quit it, keeps the last 10 |
| `downloaddone` | Tells you when a download finished, can put the PC to sleep after the last one |
| `breaktime` | Reminds you to take a break |
| `holdupdates` | Keeps the games you list on the version they have, for mods |
| `packetlog` | For plugin authors: logs the shape of Steam's messages, never their content |
| `obsmode` | Makes the obfuscator hide names, wallet, region and time only while OBS is open |

`download`, `obfuscator` and `obsmode` depend on the client (`x64/`, `x86/`), the rest are in `common/`. The plugins below `events` need it, and `obsmode` needs `obfuscator` too. paws installs those with them, by hand you add them yourself.

## Install

`paws plugins available` lists them, `paws plugins install <name>` installs one. In the TUI it's **Plugins > From collection**.

By hand: put the `.lua` in `~/.config/SLSsteam/plugins/`, set `Plugins: yes` in `config.yaml` and restart Steam.

## Game plugins

They run off Steam's own messages, so they do nothing while Steam is offline. All settings go in `config.yaml` and are optional, except the two lists:

```yaml
SaveBackup:            # savebackup: the save folder per appid
  322330: ~/.klei/DoNotStarveTogether
HoldUpdates: [322330]  # holdupdates
LowMemory: 1500        # lowmem: warn below this many MB
BreakHours: 2          # breaktime, 0 turns it off
DownloadDone: sleep    # downloaddone: sleep a minute after the last download
```

- `gamehooks` calls `~/.config/SLSsteam/gamehooks.sh` with `start` or `stop`, the appid and the name. It runs outside Steam's container, so `systemctl`, `hyprctl` and the like work:

  ```bash
  case $1 in
    start) hyprctl keyword animations:enabled 0 ;;
    stop)  hyprctl reload ;;
  esac
  ```
- `savebackup` puts the copies in `~/.config/SLSsteam/saves/<appid>/`. To restore one, close the game and unpack it next to the save folder.
- `holdupdates` can't stop an update Steam already knows about. Let the game update once, then list it. Online games may refuse to connect with an old version.
- `obsmode`: open OBS before Steam. What Steam loaded earlier stays visible until you restart it. Adult games are always hidden.

## obfuscator

64-bit client only. Hides everything below unless you list the group in `config.yaml`:

```yaml
ObfuscatorShow: [names, wallet]
```

| Group | Blanked |
|---|---|
| `names` | your display name, friends' names and nicknames, real names, family name, email, phone hint |
| `wallet` | balance, currency, prices the client itself shows |
| `region` | country, city and state, IP in the device list |
| `time` | Steam runs in UTC, so times don't give your timezone away. games started from Steam get UTC too |
| `adult` | games Steam marks as adult only or sexual: name, art, icon, DLC, achievements, playtime |

- Art changes at the next Steam start. Pictures you set yourself are kept as `.hidden` in Steam's `grid` folder.
- Before removing the plugin, set `ObfuscatorShow: [adult]` and start Steam once so the art comes back.
- It can't touch the store, community and account pages (those are websites), or your login name and SteamID (Steam needs them to sign in).

## Renamed plugins

`owl` and `oneeyeking` are now `download`, `clown` is `ticket`, `borr` is `depotkeys`, `anteiku` is `configguard`, `ccg` is `healthcheck`. Remove the old file if you install one by hand.

## Credits

- ciscosweater: the original 32-bit `download.lua` (MIT, see [LICENSE](LICENSE))
- niwia and the ASSella contributors: SpaceBunny, whose request handling the downloader's follows
