#!/usr/bin/env bash
# End-to-end proof for pure IPv4 networks / machines (no IPv6 capability at
# all): start two real `dhtdns` daemons on 127.0.0.1 with
# `address_family = "inet"`, have them publish peron.y / alice.y, then query
# each other's DNS listener over UDP and check that the A record is resolved
# through the DHT (the queried node fetches the record from its peer).
#
# Mirror of cosmo/two-nodes.sh, restricted to the IPv4 family: no IPv6 socket
# is opened anywhere, which is what a machine without IPv6 support requires.
#
# Usage: cosmo/two-nodes-ipv4.sh [PATH_TO_BINARY]
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
BIN="${1:-$root/result-static/bin/dhtdns}"
PY="${PYTHON:-python3}"

if [ ! -x "$BIN" ]; then
  echo "binaire introuvable : $BIN (construisez avec nix build .#static)" >&2
  exit 1
fi
command -v "$PY" >/dev/null 2>&1 || { echo "python3 requis pour la requête DNS" >&2; exit 1; }

work="$(mktemp -d /tmp/dhtdns-two-nodes-ipv4.XXXXXX)"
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
address_family = "inet"
address4 = "127.0.0.1"
listen = "127.0.0.1"
port = $port
state_dir = "$work/$name"
id_file = "$work/$name/node.id"

[group]
psk = "$psk"
peers = ["127.0.0.1:$peer"]

[dns]
listen = "127.0.0.1"
port = $dnsport
zone = "y"
ttl = 4

[host]
name = "$name"
EOF
}

make_config "$work/A.toml" peron 55454 58063 55455
make_config "$work/B.toml" alice 55455 58064 55454

echo "démarrage des deux daemons (A=peron:55454/dns58063, B=alice:55455/dns58064)"
"$BIN" run --config "$work/A.toml" > "$work/A.log" 2>&1 &
pids+=("$!")
"$BIN" run --config "$work/B.toml" > "$work/B.log" 2>&1 &
pids+=("$!")

query_with_retry() {
  local dnsport="$1" name="$2" attempt
  for attempt in $(seq 1 60); do
    if "$PY" "$root/cosmo/dns_query.py" 127.0.0.1 "$dnsport" "$name" 1 > "$work/answer.txt" 2>&1; then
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
echo "=== A (127.0.0.1:58063) résout alice.y publié par B ==="
query_with_retry 58063 alice.y || status=1
echo
echo "=== B (127.0.0.1:58064) résout peron.y publié par A ==="
query_with_retry 58064 peron.y || status=1
echo

if [ "$status" -eq 0 ]; then
  echo "two-nodes-ipv4: PASS"
else
  echo "two-nodes-ipv4: FAIL"
  echo "--- A.log ---"; cat "$work/A.log" || true
  echo "--- B.log ---"; cat "$work/B.log" || true
fi
exit "$status"
