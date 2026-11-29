# Lively

A [Lyrion Music Server](https://lyrion.org/) (LMS) plugin that plays **livestreams as audio** on your players, from Twitch, YouTube Live, Kick and other sites Streamlink supports, using [Streamlink](https://streamlink.github.io/) and ffmpeg.

- Favourites list, with live/offline status, category/game, stream title and avatar
- "Play a channel or link…": a Twitch name, a YouTube `@handle`, or a twitch.tv, youtube.com, kick.com or other link
- Bandwidth-light: Twitch's `audio_only` stream, or the smallest video variant that still has full-quality audio on YouTube and Kick. AAC audio is passed through without re-encoding when the player supports it
- Optional Twitch OAuth token for ad-free playback (Turbo or subscriber accounts)

Requires LMS 9.0 or later. Tested on Debian (LMS `.deb` in a Proxmox LXC container).

## Install (Debian / Ubuntu)

### 1. Install the helpers

LMS runs as the `squeezeboxserver` user, so the helpers must be somewhere that user can run them. Debian's own `streamlink` package is often too old for Twitch, so install a current version in a venv:

```sh
apt install ffmpeg python3-venv
python3 -m venv /opt/streamlink
/opt/streamlink/bin/pip install --upgrade streamlink
ln -sf /opt/streamlink/bin/streamlink /usr/local/bin/streamlink
```

Twitch changes things now and then. When playback stops working, update Streamlink first:

```sh
/opt/streamlink/bin/pip install --upgrade streamlink
```

### 2. Install the plugin

In LMS, go to **Settings > Manage Plugins**. Under **Additional Repositories** at the bottom, add:

```
https://raw.githubusercontent.com/Gawkat/lively/main/repo.xml
```

Click **Apply**, find **Lively** in the list, tick it, click **Apply** again and restart LMS when asked.

*Manual install from a git checkout:* run `sh scripts/install-debian.sh` as root from the repo root. It installs the helpers as above, copies the plugin to `/usr/share/squeezeboxserver/Plugins/Lively`, runs a 10-second test as the LMS user and restarts LMS.

### 3. Set it up

Open **Settings > Manage Plugins > Lively > Settings**:

- **Favourites:** one per line. A Twitch channel name, a `twitch.tv/…`, `youtube.com/@…` or `kick.com/…` link, or any other link Streamlink supports.
- **Streamlink / ffmpeg path:** both should show *Found*. If not, enter the full path.
- **Low-latency mode:** on by default. Turn it off if playback stutters.
- **Twitch OAuth token:** optional (see below).

Then browse to **My Apps > Lively** on any player or in any LMS app.

## Ad-free playback (optional)

With the OAuth token of a Twitch account that has Turbo, or a subscription to the channel, Twitch serves the stream without ads. To get the token, sign in at twitch.tv, open the browser console (F12) and run:

```js
document.cookie.split("; ").find(c => c.startsWith("auth-token="))?.split("=")[1]
```

Paste the result into the plugin settings. The token is a login credential for your Twitch account. Lively keeps it out of the LMS log by passing it to Streamlink through a config file only the LMS user can read (`prefs/plugin/lively-streamlink.conf`, mode 0600). It's also saved in the plugin's preferences file (`prefs/plugin/lively.prefs`), which has the same permissions as LMS's other settings files, so anyone who can read those can read the token. You can remove it in the settings at any time.

The settings page asks Twitch whether the saved token still works each time you open it, and shows the account it belongs to, or that Twitch rejected it (tokens can expire or be revoked). LMS also logs a warning at startup if Twitch rejects the token.

Without a token, Streamlink skips the ad segments, so you get a short silence during ad breaks.

## Audio format per player

Lively offers three output formats, in this order:

| Format | Cost | When it's used |
|---|---|---|
| AAC | No re-encode (passthrough) | Players that decode AAC: Squeezebox Radio and Touch, Squeezelite, piCorePlayer |
| FLAC | Decoded to lossless | Players without AAC (Squeezebox 2/3/Classic, Boom, Transporter), and sync groups that include one |
| MP3 192k | Re-encoded | Fallback |

To force a format, disable the others under **Settings > Advanced > File Types**. The sources are `twl` (Twitch), `ytl` (YouTube), `kkl` (Kick) and `sll` (other links, FLAC or MP3 only).

## Troubleshooting

- **"The channel isn't live right now"** — it's offline. Twitch and Kick channels are checked through their APIs; YouTube by reading the channel's `/live` page.
- **A channel is always listed as live** — Lively couldn't check its status (the menu says so). Kick's API sits behind Cloudflare and is sometimes blocked from server IPs; playback still works.
- **Nothing plays, or the "no transcoder" error** — check that both helpers show *Found* in the settings.
- **See the exact command LMS runs** — set the `player.source` log category to *Info* (Settings > Advanced > Logging) and look for `Tokenized command` in the server log.
- **Plugin logs** — set the `plugin.lively` category to *Info* or *Debug*. On Debian the server log is at `/var/log/squeezeboxserver/server.log`.
- **Test the pipeline by hand, as the LMS user:**

  ```sh
  su -s /bin/sh squeezeboxserver -c "streamlink --stdout https://www.twitch.tv/<channel> audio_only | ffmpeg -i - -t 10 -c:a copy -f adts /tmp/test.aac"
  ```

## How it works

Each site has its own URI scheme (`twitch://`, `youtube://`, `kick://`, `streamlink://`) and content type (`twl`, `ytl`, `kkl`, `sll`). The plugin's `custom-convert.conf` tells LMS to produce that content type by running `streamlink --stdout <url> <stream> | ffmpeg …`, with a stream choice per site. LMS starts that pipeline when playback starts and kills it when playback stops. Channel info comes from Twitch's public GQL API, Kick's channel API and YouTube's channel page, with no API keys needed.

Links of unknown sites are always decoded to FLAC or MP3, since their audio codec isn't known in advance. Only `http(s)` links made of ordinary URL characters are accepted, because the link ends up in a shell command. See [CONTRIBUTING.md](CONTRIBUTING.md) for the design notes and how to work on the plugin.

## Licence

Copyright (C) 2026 Gawkat

Lively is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, either version 2 of the License, or (at your option) any later version. It is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See [LICENSE](LICENSE) for the full text.

Lively runs Streamlink (BSD 2-Clause) and ffmpeg as separate programs; it doesn't include or link either of them.
