#!/bin/sh
# Install Lively + its helpers into an LMS Debian container (manual install,
# until the plugin is published in a repository) and smoke-test the pipeline
# LMS will run, as the LMS service user. Safe to re-run to update.
#
# Run as root inside the LXC, from the repo root:
#   sh scripts/install-debian.sh [twitch_channel]
set -eu

CHANNEL="${1:-}"
LMS_USER=squeezeboxserver
PLUGIN_DIR=/usr/share/squeezeboxserver/Plugins/Lively
SL_VENV=/opt/streamlink

echo "== LMS"
dpkg -s lyrionmusicserver 2>/dev/null | grep -E '^(Package|Version)' \
	|| dpkg -s logitechmediaserver 2>/dev/null | grep -E '^(Package|Version)' \
	|| { echo "LMS .deb not found"; exit 1; }

echo "== ffmpeg + python venv"
apt-get update -qq
apt-get install -y -qq ffmpeg python3-venv curl >/dev/null

echo "== Streamlink (recent version in a venv; Debian's package lags behind)"
[ -x "$SL_VENV/bin/streamlink" ] || python3 -m venv "$SL_VENV"
"$SL_VENV/bin/pip" install -q --upgrade streamlink
ln -sf "$SL_VENV/bin/streamlink" /usr/local/bin/streamlink
streamlink --version

echo "== Plugin -> $PLUGIN_DIR"
rm -rf "$PLUGIN_DIR"
mkdir -p "$PLUGIN_DIR"
cp -r Lively/. "$PLUGIN_DIR/"
chown -R root:root "$PLUGIN_DIR"

if [ -z "$CHANNEL" ]; then
	# Pick the most-watched live channel so the test always has something to play.
	CHANNEL=$(curl -s https://gql.twitch.tv/gql -H 'Client-Id: kimne78kx3ncx6brgo4mv6wki5h1ko' \
		-d '{"query":"{ streams(first:1){ edges{ node{ broadcaster{ login } } } } }"}' \
		| sed -n 's/.*"login":"\([^"]*\)".*/\1/p')
fi
echo "== Pipe test as $LMS_USER on twitch.tv/$CHANNEL (10 s)"
OUT=$(mktemp /tmp/lively-XXXX.aac); chown "$LMS_USER" "$OUT"
START=$(date +%s)
su -s /bin/sh "$LMS_USER" -c "streamlink --stdout --twitch-low-latency --loglevel error \
	'https://www.twitch.tv/$CHANNEL' audio_only | ffmpeg -hide_banner -loglevel error -i - -vn -c:a copy -f adts -t 10 -y '$OUT'" || true
echo "took $(( $(date +%s) - START )) s, wrote $(stat -c %s "$OUT") bytes"
ffprobe -hide_banner "$OUT" 2>&1 | grep -E 'Duration|Stream' || echo "!! no audio"
rm -f "$OUT"

echo "== Restarting LMS"
systemctl restart lyrionmusicserver 2>/dev/null || systemctl restart logitechmediaserver
echo
echo "Next: open Settings > Plugins > Lively to add favourite channels, or play directly:"
echo "  curl -s http://localhost:9000/jsonrpc.js -d '{\"id\":1,\"method\":\"slim.request\",\"params\":[\"<player-mac>\",[\"playlist\",\"play\",\"twitch://$CHANNEL\"]]}'"
echo "Logs: grep -iE 'lively|transcod|Tokenized' /var/log/squeezeboxserver/server.log | tail -30"
