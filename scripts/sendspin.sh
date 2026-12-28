#!/bin/bash
# sendspin.sh - switches a player made by setup-pi.sh from squeezelite to Sendspin and back
#
#   sudo bash sendspin.sh umstellen   install sendspin-cli, turn squeezelite off (it stays installed)
#   sudo bash sendspin.sh code        wait for the pairing code Music Assistant asks for
#   sudo bash sendspin.sh fertig      after pairing: check the player, point slimmer at it
#   sudo bash sendspin.sh status
#   sudo bash sendspin.sh zurueck     back to squeezelite
#
# Never asks anything. Can be preset through the environment:
#   OUTPUT        ALSA device (default: the card squeezelite used, as hw:CARD=...,DEV=0)
#   AUDIO_FORMAT  preferred format, codec:rate:depth:channels, e.g. flac:48000:16:2. Default: 16 bit
#                 if that is all a USB sound card can do, otherwise sendspin-cli decides.
#   BUFFER_MS     audio kept queued, default 250. Raise it if the sound stutters.
#   START_VOLUME  volume slimmer sets on startup, default 35. Below 100 % Sendspin is much
#                 louder than squeezelite, 35 is roughly squeezelite's 70.

set -euo pipefail

# v1.0.1 has no armv6 package
VERSION=1.0.0
SHA256=8e841ffef1d504bedf1e80bf7e5126b7dacaa92ff92e87845f0bd2d22507257e
URL=https://github.com/Sendspin/sendspin-cpp-cli/releases/download/v$VERSION/sendspin-cli-$VERSION-linux-armv6.deb

# ETC, ASOUND and START_WAIT (seconds for the player to come up) only differ in the test
ETC=${ETC:-/etc}
ASOUND=${ASOUND:-/proc/asound}
CONF=$ETC/sendspin-cli.conf
SLIMMER=$ETC/default/slimmer
BACKUP=$ETC/default/slimmer.vor-sendspin
SOCKET=/run/sendspin-cli/control.sock
BUFFER_MS=${BUFFER_MS:-250}
START_VOLUME=${START_VOLUME:-35}
START_WAIT=${START_WAIT:-60}

die() { echo "FEHLER: $*" >&2; exit 1; }

kv() { # kv KEY - one value out of the player's status, empty if it does not answer
	{ sendspin-cli status-kv --control-socket "$SOCKET" 2>/dev/null || true; } | sed -n "s/^$1=//p"
}

wait_for() { # wait_for SECONDS KEY - prints the value as soon as it is neither empty nor 0
	local end=$((SECONDS + $1)) value
	while [ $SECONDS -lt $end ]; do
		value=$(kv "$2")
		if [ -n "$value" ] && [ "$value" != 0 ]; then echo "$value"; return 0; fi
		sleep 1
	done
	return 1
}

slimmer_option() { # slimmer_option NAME - value of --NAME in slimmer's OPTIONS
	( . "$SLIMMER"; sed -nE "s/.*--$1[ =]([^ ]+).*/\1/p" <<<"${OPTIONS:-}" )
}

set_slimmer_option() { # set_slimmer_option NAME VALUE
	if [ -n "$(slimmer_option "$1")" ]; then
		sed -i -E "/^OPTIONS=/s|--$1[ =][^ \"]+|--$1 $2|" "$SLIMMER"
	else
		sed -i -E "/^OPTIONS=/s|\"[[:space:]]*\$| --$1 $2\"|" "$SLIMMER"
	fi
}

ma() { # ma COMMAND ARGS_JSON - the token goes through stdin, so it never shows up in ps
	local host port
	host=$(slimmer_option mahost)
	port=$(slimmer_option maport)
	( . "$SLIMMER"; printf 'header = "Authorization: Bearer %s"\n' "${MA_TOKEN:-}" ) |
		curl -fsS -m 30 -K - -H 'Content-Type: application/json' \
			-d "{\"command\":\"$1\",\"message_id\":\"1\",\"args\":$2}" "http://$host:${port:-8095}/api"
}

card_format() { # card_format OUTPUT - format to prefer if the USB card only takes 16 bit, else empty
	# sendspin-cli offers 24 bit even for such a card, and then discards the audio
	local card stream playback rate
	card=$(sed -nE 's/^[a-z]+:(CARD=)?([^,]+).*/\2/p' <<<"$1")
	[[ "$card" =~ ^[0-9]+$ ]] && card=card$card
	stream=$ASOUND/$card/stream0
	[ -n "$card" ] && [ -f "$stream" ] || return 0
	playback=$(sed -n '/^Playback:/,/^Capture:/p' "$stream")
	[ "$(sed -nE 's/^ *Format: *//p' <<<"$playback" | sort -u)" = S16_LE ] || return 0
	for rate in 48000 44100; do
		if grep -qE "^ *Rates:.*\b$rate\b" <<<"$playback"; then echo "flac:$rate:16:2"; return 0; fi
	done
}

umstellen() {
	[ "$(dpkg --print-architecture)" = armhf ] || die "Das Paket ist fuer 32 Bit (armhf), hier laeuft $(dpkg --print-architecture)."
	[ -f "$SLIMMER" ] || die "$SLIMMER fehlt, wurde die Box mit setup-pi.sh aufgesetzt?"
	[ -f "$ETC/default/squeezelite" ] || die "$ETC/default/squeezelite fehlt."

	local name card output format deb
	name=$(. "$ETC/default/squeezelite"; echo "${SL_NAME:-$(hostname)}")
	card=$(. "$ETC/default/squeezelite"; sed -nE 's/.*CARD=([^,]+).*/\1/p' <<<"${SL_SOUNDCARD:-}")
	output=${OUTPUT:-${card:+hw:CARD=$card,DEV=0}}
	[ -n "$output" ] || die "Keine Soundkarte in $ETC/default/squeezelite, bitte mitgeben: OUTPUT=hw:1,0"
	format=${AUDIO_FORMAT:-$(card_format "$output")}

	# everything slow or fragile happens while squeezelite is still playing
	if [ "$(dpkg-query -W -f '${Version}' sendspin-cli 2>/dev/null || true)" != "$VERSION-1" ]; then
		echo "==> sendspin-cli $VERSION installieren"
		deb=$(mktemp -d)
		curl -fsSL "$URL" -o "$deb/sendspin-cli.deb"
		echo "$SHA256  $deb/sendspin-cli.deb" | sha256sum -c --quiet - || die "Pruefsumme stimmt nicht."
		chmod 755 "$deb"
		apt-get -o DPkg::Lock::Timeout=600 update
		DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=600 install -y --no-install-recommends \
			avahi-daemon python3 "$deb/sendspin-cli.deb"
		apt-get clean
		rm -rf "$deb"
	fi
	sendspin-cli --version || die "sendspin-cli startet auf dieser CPU nicht."

	cat > "$CONF" <<CONF
# written by sendspin.sh
name = $name
output = $output
buffer-ms = $BUFFER_MS
control-socket = $SOCKET
${format:+audio-format = $format}
CONF

	echo "==> squeezelite aus, Sendspin ein"
	[ -f "$BACKUP" ] || cp -p "$SLIMMER" "$BACKUP"
	trap 'echo "Hat nicht geklappt, stelle auf squeezelite zurueck." >&2; trap - EXIT; zurueck; exit 1' EXIT
	# squeezelite is a SysV service, systemctl ignores --now for those
	systemctl disable squeezelite
	systemctl stop squeezelite
	! systemctl is-active --quiet squeezelite || die "squeezelite laesst sich nicht stoppen."
	systemctl enable --now avahi-daemon
	systemctl enable sendspin-cli
	systemctl restart sendspin-cli
	if ! wait_for "$START_WAIT" client_id >/dev/null; then
		journalctl -u sendspin-cli -n 20 --no-pager >&2 || true
		false
	fi
	# never start at full volume
	sendspin-cli player-vol "$START_VOLUME" --control-socket "$SOCKET"
	set_slimmer_option volume "$START_VOLUME"
	trap - EXIT

	echo
	echo "Sendspin laeuft als \"$name\" auf $output."
	echo "Weiter: sudo bash $0 code, dann in Music Assistant den Player \"$name\" koppeln."
	echo "Danach: sudo bash $0 fertig"
}

code() {
	[ "$(kv paired_servers)" != 1 ] || { echo "Schon gekoppelt, weiter mit: sudo bash $0 fertig"; return; }
	echo "Warte bis zu 10 Minuten. Jetzt in Music Assistant beim Player \"$(kv name)\" das Koppeln mit Code starten."
	local value
	value=$(wait_for 600 pairing_code) || die "Kein Code gekommen. Ist der Player in Music Assistant sichtbar?"
	echo "Code: $value"
}

fertig() {
	[ -f "$BACKUP" ] || die "Noch nicht umgestellt, zuerst: sudo bash $0 umstellen"
	wait_for 30 connected >/dev/null || die "Music Assistant ist nicht mit dem Player verbunden."
	[ "$(kv trust)" = paired ] || die "Noch nicht gekoppelt, zuerst: sudo bash $0 code"

	# Music Assistant recognises the box by its MAC address, so normally the player keeps its id.
	# If not, take the one available player with the same name.
	local old name new
	old=$(slimmer_option mac)
	name=$(kv name)
	new=$(ma players/all '{"return_unavailable":false}' | OLD="$old" NAME="$name" python3 -c '
import json, os, sys
players = [p for p in json.load(sys.stdin) if p.get("available")]
old, name = os.environ["OLD"].lower(), os.environ["NAME"].strip().lower()
hits = [p["player_id"] for p in players if old and p["player_id"].lower() == old]
hits = hits or [p["player_id"] for p in players if (p.get("name") or "").strip().lower() == name]
if len(hits) != 1:
    sys.exit("%d passende Player in Music Assistant" % len(hits))
print(hits[0])') || die "Player \"$name\" nicht eindeutig gefunden. Die ID steht in Music Assistant beim Player, eintragen in $SLIMMER bei --mac."
	[[ "$new" =~ ^[A-Za-z0-9_.:+/=-]+$ ]] || die "Unerwartete Player-ID: $new"

	if [ "$new" = "$old" ]; then
		echo "Player-ID unveraendert."
	else
		set_slimmer_option mac "$new"
		echo "slimmer steuert jetzt den Player $new."
	fi
	systemctl restart slimmer
	echo "Fertig. Jetzt Musik starten und Display, Drehregler und Tasten probieren."
}

status() {
	local unit
	for unit in squeezelite sendspin-cli slimmer; do
		echo "$unit: $(systemctl is-active "$unit" || true), $(systemctl is-enabled "$unit" 2>/dev/null || true)"
	done
	echo "CPU-Last: $(cut -d' ' -f1-3 /proc/loadavg)"
	sendspin-cli status --control-socket "$SOCKET" || true
}

zurueck() {
	echo "==> Sendspin aus, squeezelite ein"
	systemctl disable --now sendspin-cli || true
	if [ -f "$BACKUP" ]; then mv "$BACKUP" "$SLIMMER"; fi
	systemctl enable squeezelite
	systemctl start squeezelite
	systemctl restart slimmer
	echo "squeezelite laeuft wieder. sendspin-cli bleibt installiert, die Kopplung auch."
}

case "${1:-}" in
	umstellen | code | fertig | status | zurueck) ;;
	*) echo "Aufruf: sudo bash $0 umstellen|code|fertig|status|zurueck"; exit 1 ;;
esac
[ "$(id -u)" = 0 ] || die "Bitte mit sudo starten: sudo bash $0 $1"
"$1"
