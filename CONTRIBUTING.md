# Contributing to Lively

Notes for working on the plugin: how it fits together, the LMS behaviour it depends on, and how to test and release it. For installing and using it, see the [README](README.md).

Lively targets LMS 9.x on Debian (the official `.deb`). That's where every change is tested. Windows mostly works for quick iteration, but Windows-only problems don't block a release.

## How it works

LMS can't play HLS livestreams reliably by itself, so Lively doesn't fetch the streams at all. It hands the work to LMS's transcoding framework:

```
menu item ──► twitch://<channel>   (one URI scheme per site)
                 │
         ProtocolHandler: content type "twl" (one per site)
                 │
         custom-convert.conf rule  twl → aac / flc / mp3
                 │
         [lively-streamlink] --stdout https://www.twitch.tv/<channel> audio_only
                 │  MPEG-TS
         [lively-ffmpeg] -i - → ADTS-AAC (copied, no re-encode), FLAC or MP3
                 │
         LMS ──► player
```

- **R-mode rules.** Each rule is marked `# R`: the command reads `$URL$` itself, and LMS opens no socket. On Linux, LMS runs the command through `/bin/sh` (`FileHandle->new("cmd |")` in `Slim::Player::Song`), so the pipe works without a wrapper script. LMS starts the pipeline when playback starts and kills it when playback stops, so Lively doesn't manage processes.
- **Plugin rule files.** LMS loads `custom-convert.conf` and `custom-types.conf` from every enabled plugin's directory. The content types in `custom-types.conf` are pseudo types: nothing decodes them, and they exist only so each site's rules can carry their own stream selection.
- **Rule order.** The first enabled rule a player supports wins. AAC passthrough comes first where the source is known to be AAC, then FLAC, then MP3. Unknown sites get no AAC rule, because their codec isn't known.
- **Plugin-owned binary names.** Rules call `[lively-streamlink]` and `[lively-ffmpeg]`, not `[streamlink]` and `[ffmpeg]`. `Helpers.pm` maps those names to real paths by setting `%Slim::Player::TranscodingHelper::binaries`: the settings path first, then `findbin`, then `/opt/streamlink/bin`, `/usr/local/bin` and `/usr/bin`. A custom ffmpeg path therefore never changes the ffmpeg that LMS or other plugins use. When a helper isn't found, its entry is removed, and LMS disables the rules instead of failing at play time.
- **User options in rules.** Rules read `${plugin.lively.streamlinkArgs}$` and `${plugin.lively.logDir}$`, which LMS fills from plugin prefs. LMS caches these values in the same `%binaries` hash, so after changing such a pref, delete its `plugin.lively.<key>` entry. `Helpers->refreshArgs` and `Playback->init` do this.
- **Other approaches considered.** A pure-Perl HLS client would be a lot of work and would break whenever Twitch changes its playlists or ads; Streamlink already handles both. `streamlink --player-external-http` would give LMS a plain HTTP URL, but Lively would then have to start, track and stop a server for every stream. `--stream-url` playlist URLs expire, and ffmpeg handles Twitch ad breaks poorly, so Streamlink always does the fetching (`--stdout`).

## Code layout

```
Lively/
├── install.xml            plugin manifest (version, minVersion 9.0, icon, settings page)
├── Plugin.pm              prefs, migrations, handler registration, the menu
├── ProtocolHandler.pm     one handler for all schemes: content type, live check, now-playing
├── Playback.pm            "Connecting...", failure detection and messages
├── Helpers.pm             finds streamlink/ffmpeg, builds the Streamlink options, writes the token config
├── Settings.pm            settings page (async: waits for the Twitch token check)
├── Sites.pm               site registry; turns typed input into a URI
├── Site/Base.pm           site interface and shared info cache
├── Site/Twitch.pm, YouTube.pm, Kick.pm, Generic.pm
├── Twitch/API.pm          batched GQL lookups
├── Twitch/Token.pm        OAuth token check
├── custom-convert.conf    the transcoding rules
├── custom-types.conf      one pseudo content type per site
├── strings.txt            UI strings (English only so far)
└── HTML/EN/plugins/Lively/  settings template and icon
scripts/
├── install-debian.sh      installs helpers + plugin on Debian, runs a pipe test, restarts LMS
├── build_release.py       builds the release zip and rewrites repo.xml
└── make_icon.py           renders the icon (stdlib only)
```

## Security: user input ends up in a shell command

`$URL$` is pasted into a `/bin/sh` command between double quotes, and LMS escapes only `$`, `"` and backticks, not backslashes. A backslash before a quote would let input break out of the string. So:

- Every site validates its ids with a strict pattern in `parseId`. `parseId` runs on every play, not only when the input is typed, so URIs queued directly over the CLI or JSON-RPC are checked too.
- `streamUrl` is built only from validated ids.
- Generic links must be `http://` or `https://`, at most 500 characters, and use only a conservative set of URL characters: no backslashes, quotes, `$`, backticks, `' ( ) * !` or whitespace (`$SAFE_URL` in `Site/Generic.pm`).
- `parseInput` may be lenient about what people type (a missing scheme, `Https://`, URL-encoded input), but its result always goes through the same strict check.
- The log directory goes into the rules the same way, so `Playback->init` refuses a path containing `"`, `$`, backticks or backslashes.

Keep these rules for any new site or option that reaches a convert rule.

## Adding a site

1. Create `Site/<Name>.pm` subclassing `Site/Base.pm`. Implement `scheme`, `name`, `contentType`, `parseInput`, `parseId` and `streamUrl`. Add `fetchInfo` for live status and metadata, `webUrl` if the display link differs from the stream URL, and `getInfos` if the site can look up several channels in one request.
2. Register it in `@SITES` in `Sites.pm`, before `Generic`, which must stay last.
3. Add its content type to `custom-types.conf`, and rules for it to `custom-convert.conf`.
4. Measure the stream variants (below) to choose the stream selection, and add an AAC rule only if the audio is AAC.

Info hashes have the shape `{ live, missing, displayName, avatar, title, category }`. Pass `undef` when the lookup itself failed: the menu then shows the channel as possibly live and lets the user try to play it.

### Measured stream variants

Measured with Streamlink 8.6.3. Re-measure when a site changes its encoding.

| Site | `audio_only`? | Audio per variant | Selection used |
|---|---|---|---|
| Twitch | yes | AAC-LC 160k, 48 kHz | `audio_only` |
| YouTube Live | no | 144p/240p: AAC 48k. 360p and up: AAC 128k, 44.1 kHz | `360p,480p,720p,best` |
| Kick | no | 160p: AAC 50k. 360p: 66k. 480p and up: AAC 160k, 48 kHz | `480p,720p,720p60,best` |
| Other sites | unknown | unknown codec | `audio_only,audio_mp4a,audio_opus,audio,480p,720p,best`, FLAC/MP3 only |

To check a variant's audio:

```sh
streamlink --stdout <url> <variant> | ffprobe -hide_banner -i -
```

### Metadata sources

None of these needs an API key.

- **Twitch:** the public GQL endpoint `https://gql.twitch.tv/gql` with the web player's client ID (`kimne78kx3ncx6brgo4mv6wki5h1ko`). One `users(logins:)` query covers up to 100 channels; channels that don't exist come back as `null`. Results are cached for 60 s. If Twitch locks this down, the fallback is the Helix API with a user-supplied client ID and secret. Keep all of this inside `Twitch/API.pm`.
- **YouTube:** no key-free API, so Lively reads the channel's `/@handle/live` page (1–2 MB, cached 120 s). The `SOCS=CAI` cookie skips the EU consent page. The channel is live if the canonical link is `/watch?v=…` and the page contains `"isLiveNow":true`. Offline channels have the channel page as canonical; missing channels return 404. This is page scraping, and it will break when YouTube changes its markup.
- **Kick:** `https://kick.com/api/v2/channels/<slug>` (404 for missing channels). It sits behind Cloudflare and is sometimes blocked from server IPs. Lookups then fail, and channels show as possibly live but still play.
- **Twitch OAuth token check:** `GET https://id.twitch.tv/oauth2/validate` with `Authorization: OAuth <token>` returns the login, or 401 for a dead token. Only a 401 counts as rejected.

## LMS behaviour worth knowing

Each of these took debugging to find:

- **The classic web UI turns dots into spaces in search text** (`Slim/Web/XMLBrowser.pm`, bug 17373), so `twitch.tv/x` arrives as `twitch tv/x`. `Sites->fromInput` turns single spaces back into dots when the input contains `/` or `@`. That's safe because real links and handles never contain spaces.
- **Clients only re-read now-playing after a `newmetadata` notification.** Any change to what `getMetadataFor` returns (connecting, failed, cleared) must send `Slim::Control::Request::notifyFromArray($client, ['newmetadata'])`, or clients keep the old title.
- **`showBriefly` popups don't reach the LMS web UI or Squeezer (Android).** LMS forwards them only to clients subscribed to `displaystatus`. Anything the user must see goes into now-playing; Lively shows "Connecting..." and "Couldn't play: <reason>" in the title.
- **A stream that never starts ends with `playlist stop`.** When Streamlink fails, LMS gets zero bytes and stops, and `Playback.pm` catches that event. `playlist newsong` fires when audio actually starts. A watchdog also stops a pending start on a fatal Streamlink line or after 45 s, in case LMS doesn't notice.
- **Streamlink errors:** fatal errors are printed as `error: …` at the start of a line. Lines like `[stream.hls][error] …` are recoverable and are ignored. Each rule sends Streamlink's stderr to `<cachedir>/lively/streamlink-<client id>.log`, with `:` and `.` replaced by `-` as LMS does for `$CLIENTID$`.
- **Settings pages:** `beforeRender` runs after the prefs are saved and before the template renders, so refresh derived state there. A handler can render asynchronously by returning nothing and later calling `$callback->($client, $params, $class->SUPER::handler($client, $params), @args)`.
- **Secrets and the log:** at Info level, `player.source` logs the full transcoder command. That's why the OAuth token goes into a 0600 Streamlink config file (`prefs/plugin/lively-streamlink.conf`, passed with `--config`) and never onto the command line.

## Things to recheck

- **`%Slim::Player::TranscodingHelper::binaries`** is a package global, not a documented API. If LMS renames it, playback fails with "no transcoder". Check it on each LMS major release.
- **`minVersion` 9.0:** pref placeholders in convert rules are confirmed in the LMS 9.2 source, but untested on 9.0 and 9.1.
- **Twitch's GQL client ID** and anti-bot measures, and **YouTube's page markup**.
- **Ad breaks:** Streamlink 8 filters Twitch ad segments by default (`--twitch-disable-ads` is deprecated), which leaves a short silence. Check that players don't drop out during it.
- **Windows:** LMS uses a different pipeline there (`Pipeline` plus socketwrapper). Pipes in rules and helper processes being killed on skip are both untested.

## Testing

There's no automated test suite yet. Unit tests for the site parsers and `Twitch/API.pm` (with `prove`, against saved responses) would be a good addition.

Before a release, test on a Debian LMS with Squeezelite or a hardware player:

- Twitch, YouTube and Kick channels: live, offline and nonexistent
- a generic link Streamlink supports, and one it doesn't (it should end in "Couldn't play: …")
- "Play a channel or link…", typing in both the web UI and a phone app; then "Add to Lively favourites"
- favourites in the settings textarea, with invalid lines reported
- switching quickly between channels, and stopping while "Connecting..." is shown
- a wrong helper path (it falls back to auto-detection)
- the low-latency toggle (`ps -ef | grep [s]treamlink` shows `--twitch-low-latency` only when it's on)
- an OAuth token: a real one shows the account name, and a made-up one shows as rejected
- a player without AAC (FLAC is used) and a sync group

To test changes on the LXC from a checkout, run `sh scripts/install-debian.sh` as root, then watch `/var/log/squeezeboxserver/server.log` with the `plugin.lively` log category at *Info* or *Debug*.

## Releasing

1. Bump `<version>` in `Lively/install.xml`.
2. Run `python scripts/build_release.py`. It writes `dist/Lively-<version>.zip` (with `install.xml` and `LICENSE` at the root, and fixed timestamps so rebuilds are byte-identical) and rewrites `repo.xml` with the version, download URL and SHA-1.
3. Create a GitHub release `v<version>` and attach that exact zip. LMS checks the SHA-1, so don't rebuild it after updating `repo.xml`.
4. Push `repo.xml` to `main`. LMS installs update from `https://raw.githubusercontent.com/Gawkat/lively/main/repo.xml`.

## Ideas

- Search, followed channels and top streams per category (Twitch Helix with OAuth)
- Translations of `strings.txt`
- Automated tests (see Testing)
