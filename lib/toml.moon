-- lib/toml — fine enveloppe autour de `lib.tinytoml` (tinytoml 1.0.0,
-- vendoré tel quel sous lib/tinytoml.lua, licence MIT). L'analyseur maison
-- d'avant n'était pas conforme à TOML 1.0 (`#` dans une chaîne, chaînes
-- littérales et multi-lignes, clés entre guillemets, tableaux…) : tinytoml
-- l'est et passe toml-test.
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
  ok, result = pcall(tinytoml.parse, text, load_from_string: true)
  unless ok
    -- tinytoml signale l'appelant (`chemin:ligne:`) avant son message ; on
    -- retire ce préfixe de position pour que le message commence par "toml: ".
    error(("toml: " .. (tostring result\gsub("^.-:%d+: ", "", 1))), 0)
  result

parse
