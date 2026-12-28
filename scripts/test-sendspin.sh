#!/bin/bash
# test-sendspin.sh - runs sendspin.sh against stubbed system commands and a fake Music Assistant
#
# With REAL_PLAYER=1 the installed sendspin-cli is used for "umstellen" (output null),
# otherwise a stub answers. Changes nothing outside its temporary directory.

set -euo pipefail

SCRIPT=$(cd "$(dirname "$0")" && pwd)/sendspin.sh
T=$(mktemp -d)
trap 'kill $(cat "$T"/*.pid 2>/dev/null) 2>/dev/null || true; rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/etc/default" "$T/asound/Device" "$T/asound/card1" "$T/asound/card2"
export T ETC="$T/etc" ASOUND="$T/asound"

stub() { cat > "$T/bin/$1"; chmod +x "$T/bin/$1"; }
fail() { echo "NICHT OK: $*"; exit 1; }
has() { grep -qF -- "$2" "$1" || { cat "$1"; fail "\"$2\" fehlt in $1"; }; }

REAL=$(command -v sendspin-cli || true)
stub id <<<$'#!/bin/bash\necho 0'
stub dpkg <<<$'#!/bin/bash\necho armhf'
stub dpkg-query <<<$'#!/bin/bash\nprintf 1.0.0-1'
stub journalctl <<<$'#!/bin/bash\n[ ! -f "$T/player.log" ] || cat "$T/player.log"'
stub systemctl <<'STUB'
#!/bin/bash
echo "$*" >> "$T/systemctl.log"
# like the real one with a SysV service: enable and disable ignore --now
case "$*" in
	"start squeezelite") touch "$T/squeezelite.running" ;;
	"stop squeezelite") [ "${STUCK:-}" = 1 ] || rm -f "$T/squeezelite.running" ;;
	"is-active --quiet squeezelite") [ -f "$T/squeezelite.running" ]; exit ;;
esac
if [ "$*" = "restart sendspin-cli" ] && [ "${REAL_PLAYER:-}" = 1 ]; then
	"$REAL" --config "$ETC/sendspin-cli.conf" --control-socket "$T/control.sock" \
		--state-dir "$T" > "$T/player.log" 2>&1 &
	echo $! > "$T/player.pid"
fi
STUB
stub sendspin-cli <<'STUB'
#!/bin/bash
if [ "${REAL_PLAYER:-}" = 1 ]; then
	args=("$@")
	for i in "${!args[@]}"; do
		[ "${args[$i]}" != /run/sendspin-cli/control.sock ] || args[$i]=$T/control.sock
	done
	exec "$REAL" "${args[@]}"
fi
echo "$*" >> "$T/player-calls.log"
[ "$1" != status-kv ] || cat "$T/status"
STUB
export REAL PATH="$T/bin:$PATH"

cat > "$T/etc/default/squeezelite" <<'CONF'
SL_NAME="Test Box"
SL_SOUNDCARD="sysdefault:CARD=Device"
SB_EXTRA_ARGS="-a 80:4::1 -m aa:bb:cc:dd:ee:ff"
CONF
# the USB card of the first real box: 16 bit only. Its microphone must not matter.
cat > "$T/asound/Device/stream0" <<'CARD'
USB Audio Device at usb-20980000.usb-1.3, full speed : USB Audio

Playback:
  Status: Stop
  Interface 1
    Altset 1
    Format: S16_LE
    Channels: 2
    Rates: 48000, 44100

Capture:
  Status: Stop
  Interface 2
    Altset 1
    Format: S24_3LE
    Channels: 1
    Rates: 48000, 44100
CARD
sed 's/48000, //' "$T/asound/Device/stream0" > "$T/asound/card1/stream0"
sed 's/S16_LE/S24_3LE/' "$T/asound/Device/stream0" > "$T/asound/card2/stream0"
touch "$T/squeezelite.running"
cat > "$T/fake_ma.py" <<'PY'
import http.server, json, os
class Handler(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        ok = self.headers["Authorization"] == "Bearer secret" and body["command"] == "players/all"
        self.send_response(200 if ok else 401)
        self.end_headers()
        self.wfile.write(open(os.environ["T"] + "/players", "rb").read() if ok else b"")
    def log_message(self, *args):
        pass
server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
open(os.environ["T"] + "/port", "w").write(str(server.server_port))
server.serve_forever()
PY
python3 "$T/fake_ma.py" & echo $! > "$T/ma.pid"
for _ in $(seq 50); do [ -s "$T/port" ] && break; sleep 0.1; done
export no_proxy=127.0.0.1 NO_PROXY=127.0.0.1

SL=$T/etc/default/slimmer
cat > "$SL" <<CONF
# written by setup-pi.sh
MA_TOKEN="secret"
OPTIONS="--mahost 127.0.0.1 --maport $(cat "$T/port") --input all --volume 70 --encoding ISO-8859-2 --mac aa:bb:cc:dd:ee:ff"
CONF
chmod 600 "$SL"
cp -p "$SL" "$T/original"

run() { bash "$SCRIPT" "$@" > "$T/out" 2>&1; }
status() { printf 'version=1\nname=Test Box\nclient_id=abc\n%s\n' "$@" > "$T/status"; }

echo "umstellen"
status connected=0
if [ "${REAL_PLAYER:-}" = 1 ]; then export OUTPUT=null AUDIO_FORMAT=flac:48000:16:2; fi
run umstellen || { cat "$T/out"; fail umstellen; }
has "$T/etc/sendspin-cli.conf" "output = ${OUTPUT:-hw:CARD=Device,DEV=0}"
has "$T/etc/sendspin-cli.conf" "name = Test Box"
has "$T/etc/sendspin-cli.conf" "audio-format = flac:48000:16:2"
has "$T/systemctl.log" "disable squeezelite"
[ ! -f "$T/squeezelite.running" ] || fail "squeezelite laeuft noch"
has "$SL" "--volume 35 --encoding"
if [ "${REAL_PLAYER:-}" = 1 ]; then
	"$REAL" status-kv --control-socket "$T/control.sock" > "$T/real"
	has "$T/real" "name=Test Box"
	has "$T/real" "player_volume=35"
	for key in connected trust paired_servers pairing_code; do has "$T/real" "$key="; done
	kill "$(cat "$T/player.pid")"
	export REAL_PLAYER=0
	unset OUTPUT AUDIO_FORMAT
else
	has "$T/player-calls.log" "player-vol 35"
fi

echo "fertig ohne Kopplung bricht ab"
status $'connected=1\ntrust=unpaired'
! run fertig || fail "fertig ohne Kopplung"
has "$T/out" "Noch nicht gekoppelt"

echo "code"
status $'paired_servers=0\npairing_code=123456'
run code || fail code
has "$T/out" "Code: 123456"

status $'connected=1\ntrust=paired\npaired_servers=1'
echo "fertig, gleicher Player"
echo '[{"player_id":"aa:bb:cc:dd:ee:ff","name":"Anders","available":true},{"player_id":"x","name":"Test Box","available":true}]' > "$T/players"
run fertig || { cat "$T/out"; fail fertig; }
has "$SL" "--mac aa:bb:cc:dd:ee:ff\""

echo "fertig, zwei gleichnamige"
echo '[{"player_id":"x","name":"Test Box","available":true},{"player_id":"y","name":"Test Box","available":true}]' > "$T/players"
! run fertig || fail "fertig mit zwei Treffern"
has "$SL" "--mac aa:bb:cc:dd:ee:ff\""

echo "fertig, neue ID"
echo '[{"player_id":"aa:bb:cc:dd:ee:ff","name":"Test Box","available":false},{"player_id":"pl0123456789ab","name":"Test Box","available":true}]' > "$T/players"
run fertig || { cat "$T/out"; fail fertig; }
has "$SL" "--mac pl0123456789ab\""
! grep -q secret "$T/out" || fail "Token in der Ausgabe"

echo "zurueck"
run zurueck || { cat "$T/out"; fail zurueck; }
cmp "$SL" "$T/original" || fail "slimmer-Konfiguration nicht wiederhergestellt"
[ "$(stat -c %a "$SL")" = 600 ] || fail "Rechte veraendert"
has "$T/systemctl.log" "enable squeezelite"
[ -f "$T/squeezelite.running" ] || fail "squeezelite laeuft nicht wieder"

echo "umstellen scheitert, automatisch zurueck"
: > "$T/systemctl.log"
: > "$T/status"
! START_WAIT=2 run umstellen || fail "umstellen ohne laufenden Player"
cmp "$SL" "$T/original" || fail "nach Fehlschlag nicht wiederhergestellt"
has "$T/systemctl.log" "enable squeezelite"
[ -f "$T/squeezelite.running" ] || fail "squeezelite laeuft nicht wieder"

echo "squeezelite laesst sich nicht stoppen, automatisch zurueck"
: > "$T/systemctl.log"
status connected=0
! STUCK=1 run umstellen || fail "umstellen trotz laufendem squeezelite"
has "$T/out" "laesst sich nicht stoppen"
cmp "$SL" "$T/original" || fail "nach Fehlschlag nicht wiederhergestellt"
! grep -q "restart sendspin-cli" "$T/systemctl.log" || fail "Sendspin trotzdem gestartet"

echo "Format passend zur Karte"
format() { # format EXPECTED [ENV...]
	env "${@:2}" bash "$SCRIPT" umstellen > "$T/out" 2>&1 || { cat "$T/out"; fail "umstellen ${*:2}"; }
	[ "$(sed -n 's/^audio-format = //p' "$T/etc/sendspin-cli.conf")" = "$1" ] || fail "Format bei ${*:2}"
}
format flac:44100:16:2 OUTPUT=hw:1,0
format "" OUTPUT=hw:2,0
format "" OUTPUT=hw:3,0
format "" OUTPUT=null
format pcm:44100:16:2 AUDIO_FORMAT=pcm:44100:16:2
format flac:48000:16:2 OUTPUT=hw:CARD=Device,DEV=0

echo "alles ok"
