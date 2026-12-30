#!/usr/bin/env bash
# End-to-end test of PocketCore against real VNC servers running on Linux:
#   * TigerVNC Xvnc with VNC password auth (DES)         -> encodings ZRLE / Hextile / Raw, 32/16/8-bit
#   * x11vnc with no auth                                -> RFB 3.8 "None" path
# Keyboard injection is verified by typing a shell command into an xterm inside the
# remote session and checking that the command really executed on the server.
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH=$HOME/toolchains/swift-6.0.3-RELEASE-ubuntu24.04/usr/bin:$PATH
swift build -c release --product rfbprobe >/dev/null
PROBE=.build/release/rfbprobe
OUT=${OUT:-/tmp/pocket-it}
rm -rf "$OUT"; mkdir -p "$OUT"
PASS=0; FAIL=0
ok()   { echo "PASS: $*"; PASS=$((PASS+1)); }
bad()  { echo "FAIL: $*"; FAIL=$((FAIL+1)); }

cleanup() { pkill -f "[X]vnc :41" || true; pkill -f "[x]11vnc.*5942" || true; pkill -f "[X]vfb :42" || true; }
trap cleanup EXIT
cleanup

# --- TigerVNC with password -----------------------------------------------------------
echo "pocketpw" | vncpasswd -f > "$OUT/passwd"
chmod 600 "$OUT/passwd"
Xvnc :41 -geometry 1280x800 -depth 24 -rfbport 5941 -SecurityTypes VncAuth -PasswordFile "$OUT/passwd" \
     -localhost=0 >"$OUT/xvnc.log" 2>&1 &
sleep 2
DISPLAY=:41 xterm -geometry 100x30+0+0 -fa Monospace -fs 12 -e bash --norc >/dev/null 2>&1 &
sleep 2

for enc in zrle hextile raw; do
  if $PROBE 127.0.0.1 5941 --password pocketpw --encodings "$enc" --updates 1 --out "$OUT/tiger-$enc.ppm" >"$OUT/tiger-$enc.log" 2>&1 \
     && grep -q "\[result\] OK" "$OUT/tiger-$enc.log"; then
    ok "TigerVNC VncAuth + $enc ($(grep -o 'rects=[0-9]*' "$OUT/tiger-$enc.log" | tail -1))"
  else bad "TigerVNC $enc"; tail -5 "$OUT/tiger-$enc.log"; fi
done

for q in medium low; do
  if $PROBE 127.0.0.1 5941 --password pocketpw --quality "$q" --updates 1 --out "$OUT/tiger-$q.ppm" >"$OUT/tiger-$q.log" 2>&1 \
     && grep -q "\[result\] OK" "$OUT/tiger-$q.log"; then ok "TigerVNC quality=$q"; else bad "quality $q"; tail -5 "$OUT/tiger-$q.log"; fi
done

# Wrong password must be rejected by the server (proves the DES response is actually checked).
if $PROBE 127.0.0.1 5941 --password wrongpw --updates 1 >"$OUT/tiger-badpw.log" 2>&1; then
  bad "wrong password unexpectedly accepted"
else
  grep -q "Authentication failed" "$OUT/tiger-badpw.log" && ok "wrong password rejected ($(grep -o 'Authentication failed.*' "$OUT/tiger-badpw.log" | head -1))" || { bad "bad-password message"; cat "$OUT/tiger-badpw.log"; }
fi

# Keyboard + pointer injection: click into the xterm, type a command, verify its side effect.
rm -f /tmp/pocket_typed.txt
$PROBE 127.0.0.1 5941 --password pocketpw --updates 1 --click 200,200 \
       --type $'echo typed-through-rfb > /tmp/pocket_typed.txt\n' --out "$OUT/tiger-typed.ppm" >"$OUT/tiger-type.log" 2>&1 || true
sleep 1
if [[ "$(cat /tmp/pocket_typed.txt 2>/dev/null)" == "typed-through-rfb" ]]; then ok "keyboard injection executed a real command on the server"; else bad "keyboard injection"; cat "$OUT/tiger-type.log"; fi

# Pixel sanity: the framebuffer must not be uniformly black (xterm renders text).
python3 - "$OUT/tiger-zrle.ppm" "$OUT/tiger-raw.ppm" "$OUT/tiger-hextile.ppm" <<'EOF' && ok "decoded ZRLE/Hextile/Raw framebuffers are identical and non-empty" || bad "framebuffer comparison"
import sys
def load(p):
    d = open(p, "rb").read()
    parts = d.split(b"\n", 3)
    return parts[1], parts[3]
dims = set(); bodies = []
for p in sys.argv[1:]:
    dim, body = load(p); dims.add(dim); bodies.append(body)
assert len(dims) == 1, dims
distinct = len(set(bodies[0][i:i+3] for i in range(0, len(bodies[0]), 3*97)))
assert distinct > 1, "framebuffer is a single colour"
# The screen is static between captures (cursor excluded), so all decoders must agree byte-for-byte.
for b in bodies[1:]:
    diff = sum(1 for i in range(0, len(b), 3) if b[i:i+3] != bodies[0][i:i+3])
    assert diff == 0, f"{diff} pixels differ"
print(f"dims={dims.pop().decode()} sampled distinct colours={distinct}")
EOF

# --- x11vnc, no authentication -------------------------------------------------------
Xvfb :42 -screen 0 1024x768x24 >/dev/null 2>&1 &
sleep 1
DISPLAY=:42 xterm -geometry 80x20+50+50 >/dev/null 2>&1 &
x11vnc -display :42 -rfbport 5942 -nopw -forever -shared -quiet >"$OUT/x11vnc.log" 2>&1 &
sleep 2
if $PROBE 127.0.0.1 5942 --updates 1 --out "$OUT/x11vnc.ppm" >"$OUT/x11vnc-probe.log" 2>&1 && grep -q "\[result\] OK" "$OUT/x11vnc-probe.log"; then
  ok "x11vnc security None ($(grep '\[init\] server' "$OUT/x11vnc-probe.log" | head -1 | cut -c1-80))"
else bad "x11vnc"; tail -5 "$OUT/x11vnc-probe.log"; fi

# Clipboard: send ClientCutText, read back X selection / CUT_BUFFER0
if command -v xclip >/dev/null || command -v xprop >/dev/null; then
  $PROBE 127.0.0.1 5942 --updates 1 --clipboard "pocket-clip-123" >"$OUT/clip.log" 2>&1 || true
  sleep 1
  got=$(DISPLAY=:42 timeout 2 xclip -o -selection clipboard 2>/dev/null || true)
  [[ -z "$got" ]] && got=$(DISPLAY=:42 timeout 2 xclip -o -selection primary 2>/dev/null || true)
  [[ -z "$got" ]] && got=$(DISPLAY=:42 xprop -root CUT_BUFFER0 2>/dev/null | sed -n 's/.*= "\(.*\)"/\1/p' || true)
  [[ "$got" == "pocket-clip-123" ]] && ok "clipboard reached the server's X11 cut buffer / selection" || bad "clipboard (got '$got')"
fi

echo "----"
echo "integration: $PASS passed, $FAIL failed (artifacts in $OUT)"
[[ $FAIL -eq 0 ]]
