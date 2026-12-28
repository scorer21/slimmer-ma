#!/bin/bash
# test-sendspin.sh - runs sendspin.sh against stubbed system commands and a fake Music Assistant
#
# With REAL_PLAYER=1 the installed sendspin-cli is used for "umstellen" (output null),
# otherwise a stub answers. Changes nothing outside its temporary directory.

set -euo pipefail

SCRIPT=$(cd "$(dirname "$0")" && pwd)/sendspin.sh
T=$(mktemp -d)
trap 'kill $(cat "$T"/*.pid 2>/dev/null) 2>/dev/null || true; rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/etc/default"
export T ETC="$T/etc"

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
if [ "${REAL_PLAYER:-}" = 1 ]; then export OUTPUT=null; fi
run umstellen || { cat "$T/out"; fail umstellen; }
has "$T/etc/sendspin-cli.conf" "output = ${OUTPUT:-hw:CARD=Device,DEV=0}"
has "$T/etc/sendspin-cli.conf" "name = Test Box"
has "$T/systemctl.log" "disable --now squeezelite"
has "$SL" "--volume 35 --encoding"
if [ "${REAL_PLAYER:-}" = 1 ]; then
	"$REAL" status-kv --control-socket "$T/control.sock" > "$T/real"
	has "$T/real" "name=Test Box"
	has "$T/real" "player_volume=35"
	for key in connected trust paired_servers pairing_code; do has "$T/real" "$key="; done
	kill "$(cat "$T/player.pid")"
	export REAL_PLAYER=0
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
has "$T/systemctl.log" "enable --now squeezelite"

echo "umstellen scheitert, automatisch zurueck"
: > "$T/systemctl.log"
: > "$T/status"
! START_WAIT=2 run umstellen || fail "umstellen ohne laufenden Player"
cmp "$SL" "$T/original" || fail "nach Fehlschlag nicht wiederhergestellt"
has "$T/systemctl.log" "enable --now squeezelite"

echo "alles ok"
