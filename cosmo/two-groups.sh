#!/usr/bin/env bash
# End-to-end proof for multi-group nodes: three `dhtdns run` daemons on ::1,
# each DHT port bound once (the mux shares a single socket) but serving a
# different set of `[[groups]]`:
#
#   A : groupes `x` (PSK1) et `z` (PSK2), aucun pair
#   B : groupe `x` seulement, pair A
#   C : groupe `z` seulement, pair A
#
# A is thus reached only by incoming requests, which is the point: it must be
# able to resolve and to publish in both groups at once, and the DNS listener
# must route each query to the resolver of the matching zone.
#
# Usage: cosmo/two-groups.sh [PATH_TO_dhtdns]
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
BIN="${1:-$root/dhtdns.com}"
PY="${PYTHON:-python3}"

if [ ! -x "$BIN" ]; then
  echo "binaire introuvable : $BIN (construisez avec cosmo/build.sh)" >&2
  exit 1
fi
command -v "$PY" >/dev/null 2>&1 || { echo "python3 requis pour la requête DNS" >&2; exit 1; }

work="$(mktemp -d /tmp/dhtdns-two-groups.XXXXXX)"
pids=()
cleanup() {
  for pid in "${pids[@]:-}"; do kill "$pid" 2>/dev/null || true; done
  wait 2>/dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT

psk1="$("$BIN" keygen)"
psk2="$("$BIN" keygen)"
if [ "${#psk1}" -ne 64 ] || [ "${#psk2}" -ne 64 ]; then
  echo "keygen n'a pas rendu 64 caractères hex" >&2
  exit 1
fi
if [ "$psk1" = "$psk2" ]; then
  echo "les deux PSK sont identiques" >&2
  exit 1
fi
echo "PSK générées : ${psk1:0:8}… (x) / ${psk2:0:8}… (z)"

# --- A : deux groupes, aucun pair -------------------------------------------
cat > "$work/A.toml" <<EOF
[node]
name = "a"
address = "::1"
listen = "::1"
port = 55360
state_dir = "$work/a"
id_file = "$work/a/node.id"
if_name = "tun0"

[[groups]]
zone = "x"
psk = "$psk1"
peers = []

[[groups]]
zone = "z"
psk = "$psk2"
peers = []

[dns]
listen = "::1"
port = 58060
ttl = 4

[host]
name = "a"
EOF

# --- B : groupe x, pair A ----------------------------------------------------
cat > "$work/B.toml" <<EOF
[node]
name = "b"
address = "::1"
listen = "::1"
port = 55361
state_dir = "$work/b"
id_file = "$work/b/node.id"
if_name = "tun0"

[[groups]]
zone = "x"
psk = "$psk1"
peers = ["[::1]:55360"]

[dns]
listen = "::1"
port = 58061
ttl = 4

[host]
name = "b"
EOF

# --- C : groupe z, pair A ----------------------------------------------------
cat > "$work/C.toml" <<EOF
[node]
name = "c"
address = "::1"
listen = "::1"
port = 55362
state_dir = "$work/c"
id_file = "$work/c/node.id"
if_name = "tun0"

[[groups]]
zone = "z"
psk = "$psk2"
peers = ["[::1]:55360"]

[dns]
listen = "::1"
port = 58062
ttl = 4

[host]
name = "c"
EOF

echo "démarrage des trois daemons (A=55360/dns58060, B=55361/dns58061, C=55362/dns58062)"
"$BIN" run -v --config "$work/A.toml" > "$work/A.log" 2>&1 &
pids+=("$!")
"$BIN" run --config "$work/B.toml" > "$work/B.log" 2>&1 &
pids+=("$!")
"$BIN" run --config "$work/C.toml" > "$work/C.log" 2>&1 &
pids+=("$!")

# rcode + nombre de réponses d'une requête, sans la condition d'AAAA de
# dns_query.py : sert aussi à prouver l'absence (NXDOMAIN attendu).
rcode_query() {
  "$PY" - "$root/cosmo/dns_query.py" ::1 "$1" "$2" <<'PYEOF'
import importlib.util, os, struct, sys
spec_path, host, port, name = sys.argv[1], sys.argv[2], int(sys.argv[3]), sys.argv[4]
spec = importlib.util.spec_from_file_location("dq", spec_path)
dq = importlib.util.module_from_spec(spec)
spec.loader.exec_module(dq)
data = dq.query(host, port, name, 28)
_, flags, _, an, _, _ = struct.unpack("!HHHHHH", data[:12])
print("query %s @ [%s]:%d -> rcode=%d answers=%d" % (name, host, port, flags & 0xF, an))
PYEOF
}

expect_answer() {
  local dnsport="$1" name="$2" attempt out
  for attempt in $(seq 1 60); do
    if out="$(rcode_query "$dnsport" "$name" 2>&1)"; then
      case "$out" in
        *"rcode=0 answers=0"*) sleep 0.5; continue ;;
        *"rcode=0"*) echo "$out"; return 0 ;;
      esac
    fi
    sleep 0.5
  done
  echo "${out:-pas de réponse}" >&2
  return 1
}

expect_nxdomain() {
  local dnsport="$1" name="$2" attempt out
  for attempt in $(seq 1 60); do
    out="$(rcode_query "$dnsport" "$name" 2>&1)" || true
    case "$out" in
      *"rcode=3 answers=0"*) echo "$out"; return 0 ;;
    esac
    sleep 0.5
  done
  echo "${out:-pas de réponse}" >&2
  return 1
}

status=0
echo
echo "=== lignes de groupe au démarrage de A (-v) ==="
grep -h "^groupe " "$work/A.log" || true
echo
echo "=== A ([::1]:58060) résout b.x (groupe x) et c.z (groupe z) ==="
expect_answer 58060 b.x || status=1
expect_answer 58060 c.z || status=1
echo
echo "=== B ([::1]:58061) résout b.x et a.x ==="
expect_answer 58061 b.x || status=1
expect_answer 58061 a.x || status=1
echo
echo "=== B : c.x ne résout pas (c n'est pas dans le groupe x) ==="
expect_nxdomain 58061 c.x || status=1
echo
echo "=== C ([::1]:58062) résout c.z et a.z ==="
expect_answer 58062 c.z || status=1
expect_answer 58062 a.z || status=1
echo

if [ "$status" -eq 0 ]; then
  echo "two-groups: PASS"
else
  echo "two-groups: FAIL"
  for n in A B C; do echo "--- $n.log ---"; cat "$work/$n.log" || true; done
fi
exit "$status"
