#!/usr/bin/env bash
# Vérification de fin de fichier du banc TOML : pour CHAQUE cas du corpus
# toml-test 2.2.0 (TOML 1.1, la version implémentée par tinytoml), on retire
# tous les sauts de ligne finaux du `.toml` et on réexécute
# cosmo/toml-decoder.lua dessus.
#
# Attendu :
#   * cas `invalid/…` : toujours rejeté (rc ≠ 0) ;
#   * cas `valid/…`   : accepté, et sortie JSON EXACTEMENT identique à celle
#     obtenue avec le fichier d'origine.
# C'est la contrepartie mesurée de la correction de `lib/toml.moon` (ajout
# d'un saut de ligne final), qui corrige un bogue de tinytoml : une clé nue
# en fin de fichier sans saut de ligne final y était acceptée.
#
# Cas particulier : un cas `invalid/…` dont l'invalidité tient PRÉCISÉMENT aux
# octets finaux devient naturellement valide une fois ces octets retirés — ce
# n'est pas un défaut de notre analyseur, et ces cas sont comptés à part, dans
# « invalidité portée par les caractères finaux », puis listés.
# (Mesuré : `invalid/control/bare-cr.toml` se termine par `…character\r\n\r` ;
# le CR nu est justement ce qui le rend invalide — « all \r must be followed by
# \n » — et le retirer rend un document vide valide.)
#
# Corpus : `toml-test copy -toml=1.1 <dir>` (toml-test 2.2.0). Le répertoire
# est temporaire et effacé en sortie ; rien n'est écrit dans le dépôt.
#
# Usage : cosmo/toml-test-eof.sh [-v]
#   -v   lister chaque cas en écart (défaut : ne lister que le résumé)

set -uo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
verbose=0
[[ "${1-}" == "-v" ]] && verbose=1

toml_bin="$(nix shell nixpkgs#toml-test -c which toml-test)" || {
  echo "toml-test-eof.sh: toml-test introuvable via nix shell nixpkgs#toml-test" >&2
  exit 2
}

corpus="$(mktemp -d)" || exit 2
trap 'rm -rf "$corpus"' EXIT
"$toml_bin" copy -toml=1.1 "$corpus" >/dev/null || {
  echo "toml-test-eof.sh: copie du corpus impossible" >&2
  exit 2
}

# Un seul `nix develop` : le lanceur Lua 5.5 + moonscript doit être dans le
# PATH de chaque invocation du décodeur.
export DHTDNS_TOML_TEST_ROOT="$root"
nix develop "$root" -c bash -c '
  set -uo pipefail
  cd "$DHTDNS_TOML_TEST_ROOT" || exit 2
  corpus="$1"; verbose="$2"
  n_valid=0; n_invalid=0; gaps=(); by_final=()

  # Retire tous les sauts de ligne finaux (\n et \r\n), comme le ferait un
  # éditeur mal configuré : le fichier doit rester sémantiquement identique.
  while IFS= read -r -d "" f; do
    rel="${f#"$corpus"/}"
    stripped="$corpus/.stripped"
    perl -0777 -pe "s/[\r\n]+\z//" "$f" > "$stripped"

    out_orig="$(lua cosmo/toml-decoder.lua < "$f" 2>/dev/null)"; rc_orig=$?
    out_eof="$(lua cosmo/toml-decoder.lua < "$stripped" 2>/dev/null)"; rc_eof=$?

    if [[ "$rel" == invalid/* ]]; then
      n_invalid=$((n_invalid + 1))
      if [[ $rc_orig -eq 0 ]]; then
        gaps+=("$rel : cas invalide accepté AVEC saut de ligne final (analyseur)")
      elif [[ $rc_eof -eq 0 ]]; then
        by_final+=("$rel")
      fi
    else
      n_valid=$((n_valid + 1))
      if [[ $rc_eof -ne 0 ]]; then
        gaps+=("$rel : rejeté sans saut de ligne final, attendu valide")
      elif [[ "$out_eof" != "$out_orig" ]]; then
        gaps+=("$rel : sortie JSON différente sans saut de ligne final")
      fi
      if [[ $rc_orig -ne 0 ]]; then
        gaps+=("$rel : cas valide rejeté AVEC saut de ligne final (analyseur)")
      fi
    fi
  done < <(find "$corpus" -name "*.toml" -print0 | sort -z)

  if (( verbose )); then
    for g in "${gaps[@]+"${gaps[@]}"}"; do echo "écart: $g" >&2; done
    for b in "${by_final[@]+"${by_final[@]}"}"; do
      echo "invalidité portée par les caractères finaux (attendu, hors écart): $b" >&2
    done
  fi
  echo "eof: $n_valid valides OK, $n_invalid invalides OK, ${#gaps[@]} écarts (invalidité portée par les caractères finaux : ${#by_final[@]})"
  (( ${#gaps[@]} == 0 ))
' _ "$corpus" "$verbose"
