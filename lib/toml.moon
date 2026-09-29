-- lib/toml — fine enveloppe autour de `lib.tinytoml` (tinytoml 1.0.0,
-- vendoré tel quel sous lib/tinytoml.lua, licence MIT). L'analyseur maison
-- d'avant n'était pas conforme à TOML (`#` dans une chaîne, chaînes
-- littérales et multi-lignes, clés entre guillemets, tableaux…) : tinytoml
-- l'est.
--
-- tinytoml 1.0.0 implémente TOML **1.1.0** (`TOML_VERSION` en tête de
-- lib/tinytoml.lua), surensemble de 1.0 : `-toml=1.1` à toml-test 2.2.0.
-- La conformité est mesurée par `cosmo/toml-test.sh` (0 échec, 2 cas
-- ignorés documentés dans cosmo/toml-test.skip) et par
-- `cosmo/toml-test-eof.sh` (0 écart, cf. la correction de fin de fichier
-- ci-dessous).
--
-- Choix de représentation (valeurs par défaut de tinytoml, option
-- `parse_datetime_as = "string"`) :
--   * dates et heures (offset, local, date seule, heure seule) : la chaîne
--     source telle quelle, déjà validée RFC 3339 — jamais un os.time ;
--   * entiers, flottants, `inf`/`nan` : nombres Lua (Lua 5.5 distingue les
--     entiers des flottants) ; hexadécimal, octal, binaire et `0x`/`0o`/`0b`
--     avec séparateurs `_` sont acceptés ;
--   * un tableau TOML `[]` et une table `{}` rendent tous deux des tables
--     Lua ; un tableau vide `[]` rend `{}` (indistinguable d'une table vide,
--     limitation connue et documentée par tinytoml).
--
-- L'interface publique est inchangée : `require "lib.toml"` rend la fonction
-- `parse(text)` qui rend la table du document, et lève une erreur dont le
-- message commence par "toml: " (message d'origine de tinytoml après ce
-- préfixe) sur un document invalide.

tinytoml = require "lib.tinytoml"

parse = (text) ->
  -- Bogue de tinytoml non couvert par toml-test : une clé nue en fin de
  -- fichier SANS saut de ligne final est acceptée (`printf x`, `a = 1\nx`,
  -- `[t]\nx` rendent tous rc=0), alors que le même document suivi de "\n" est
  -- refusé. Ajouter le saut de ligne manquant ne change jamais la valeur d'un
  -- document valide (un saut de ligne final est un espace blanc insignifiant)
  -- et laisse invalides les documents qui l'étaient. Le "\r" final est exclu :
  -- un retour chariot nu est justement invalide (tout \r doit être suivi de
  -- \n), et c'est ce qui rend `invalid/control/bare-cr` invalide — l'ajouter
  -- rendrait ce document valide à tort.
  if text\match "[^\r\n]$" then text ..= "\n"
  ok, result = pcall(tinytoml.parse, text, load_from_string: true)
  unless ok
    -- tinytoml signale l'appelant (`chemin:ligne:`) avant son message ; on
    -- retire ce préfixe de position pour que le message commence par "toml: ".
    error(("toml: " .. (tostring result\gsub("^.-:%d+: ", "", 1))), 0)
  result

parse
