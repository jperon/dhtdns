#!/usr/bin/env bash
# Banc de conformité TOML de dhtdns : toml-test 2.2.0 (nixpkgs#toml-test)
# contre le décodeur cosmo/toml-decoder.lua, qui enveloppe `lib/toml.moon`.
# `-toml=1.1` : c'est la version implémentée par tinytoml 1.0.0 (surensemble
# de TOML 1.0).
#
# Usage : cosmo/toml-test.sh [-v] [-vv] [motifs de cas toml-test …]
#   -v / -vv        lister aussi les tests réussis
#   autres args     transmis tels quels à `toml-test test` (par ex. -run=…)
#
# Les cas à ignorer se déclarent dans cosmo/toml-test.skip, un motif de nom
# de cas toml-test par ligne (« valid/float/inf-and-nan », jokers acceptés :
# * ? [abc] ). Lignes vides et lignes commençant par « # » : ignorées.

set -uo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
skip_file="$root/cosmo/toml-test.skip"

if [[ ! -f "$skip_file" ]]; then
  echo "toml-test.sh: $skip_file introuvable" >&2
  exit 2
fi

skip_list=()
while IFS= read -r line || [[ -n "$line" ]]; do
  line="${line#"${line%%[![:space:]]*}"}"   # trim gauche
  line="${line%"${line##*[![:space:]]}"}"   # trim droit
  [[ -z "$line" || "$line" == '#'* ]] && continue
  skip_list+=("-skip=$line")
done < "$skip_file"
skip_args="$(printf '%s\n' "${skip_list[@]+"${skip_list[@]}"}")"

# Un seul `nix develop` pour toute la campagne : le lanceur Lua 5.5 + moonscript
# doit être dans le PATH de chaque cas, pas seulement de toml-test. toml-test
# est un paquet nix distinct, résolu une fois et ajouté au PATH.
export DHTDNS_TOML_TEST_SKIP="$skip_args"
export DHTDNS_TOML_TEST_ROOT="$root"

# toml-test vient d'un autre paquet nix que le devShell : on résout son
# exécutable une fois, avant d'entrer dans `nix develop` (où `nix` n'est pas
# dans le PATH).
toml_bin="$(nix shell nixpkgs#toml-test -c which toml-test)" || {
  echo "toml-test.sh: toml-test introuvable via nix shell nixpkgs#toml-test" >&2
  exit 2
}
export DHTDNS_TOML_TEST_BIN="$toml_bin"

exec nix develop "$root" -c bash -c '
  set -uo pipefail
  cd "$DHTDNS_TOML_TEST_ROOT" || exit 2
  skip=()
  if [[ -n "$DHTDNS_TOML_TEST_SKIP" ]]; then
    mapfile -t skip <<< "$DHTDNS_TOML_TEST_SKIP"
  fi
  exec "$DHTDNS_TOML_TEST_BIN" test -toml=1.1 -color=never -timeout=60s \
    -decoder="lua cosmo/toml-decoder.lua" "$@" "${skip[@]+"${skip[@]}"}"
' _ "$@"
