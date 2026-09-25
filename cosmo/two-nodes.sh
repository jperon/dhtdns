#!/usr/bin/env bash
# End-to-end proof for the APE: start two real `dhtdns.com run` daemons on
# ::1, have them publish peron.y / alice.y, then query each other's DNS
# listener over UDP and check that the AAAA record is resolved through the
# DHT (the queried node fetches the record from its peer).
#
# Usage: cosmo/two-nodes.sh [PATH_TO_dhtdns.com]
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
BIN="${1:-$root/dhtdns.com}"
PY="${PYTHON:-python3}"

if [ ! -x "$BIN" ]; then
  echo "binaire introuvable : $BIN (construisez avec cosmo/build.sh)" >&2
  exit 1
fi
command -v "$PY" >/dev/null 2>&1 || { echo "python3 requis pour la requête DNS" >&2; exit 1; }

work="$(mktemp -d /tmp/dhtdns-two-nodes.XXXXXX)"
pids=()
cleanup() {
  for pid in "${pids[@]:-}"; do kill "$pid" 2>/dev/null || true; done
  wait 2>/dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT

psk="$("$BIN" keygen)"
if [ "${#psk}" -ne 64 ]; then
  echo "keygen n'a pas rendu 64 caractères hex : '$psk'" >&2
  exit 1
fi
echo "PSK générée (64 hex) : ${psk:0:8}…"

make_config() {
  local path="$1" name="$2" port="$3" dnsport="$4" peer="$5"
  cat > "$path" <<EOF
[node]
name = "$name"
address = "::1"
listen = "::1"
port = $port
state_dir = "$work/$name"
id_file = "$work/$name/node.id"
if_name = "tun0"

[group]
psk = "$psk"
peers = ["[::1]:$peer"]

[dns]
listen = "::1"
port = $dnsport
zone = "y"
ttl = 4

[host]
name = "$name"
EOF
}

make_config "$work/A.toml" peron 55354 58053 55355
make_config "$work/B.toml" alice 55355 58054 55354

echo "démarrage des deux daemons (A=peron:55354/dns58053, B=alice:55355/dns58054)"
"$BIN" run --config "$work/A.toml" > "$work/A.log" 2>&1 &
pids+=("$!")
"$BIN" run --config "$work/B.toml" > "$work/B.log" 2>&1 &
pids+=("$!")

query_with_retry() {
  local dnsport="$1" name="$2" attempt
  for attempt in $(seq 1 60); do
    if "$PY" "$root/cosmo/dns_query.py" ::1 "$dnsport" "$name" > "$work/answer.txt" 2>&1; then
      cat "$work/answer.txt"
      return 0
    fi
    sleep 0.5
  done
  cat "$work/answer.txt" || true
  return 1
}

status=0
echo
echo "=== A ([::1]:58053) résout alice.y publié par B ==="
query_with_retry 58053 alice.y || status=1
echo
echo "=== B ([::1]:58054) résout peron.y publié par A ==="
query_with_retry 58054 peron.y || status=1
echo

if [ "$status" -eq 0 ]; then
  echo "two-nodes: PASS"
else
  echo "two-nodes: FAIL"
  echo "--- A.log ---"; cat "$work/A.log" || true
  echo "--- B.log ---"; cat "$work/B.log" || true
fi
exit "$status"
