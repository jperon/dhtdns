-- Persistance de la table de routage DHT (contacts appris) entre deux
-- redémarrages. Format : { "v": 1, "contacts": [ { "id", "addr" } ] }.
-- Ni `load` ni `save` ne lèvent : un peers.json corrompu ou un disque en
-- lecture seule ne doivent jamais empêcher le démarrage du démon.
json = require "lib.json"

valid_id = (id) ->
  type(id) == "string" and #id == 40 and (id\match "^[0-9a-f]+$") ~= nil

valid_addr = (addr) ->
  type(addr) == "string" and addr ~= ""

-- Liste canonique : triée par identifiant puis adresse, pour qu'une table de
-- routage inchangée produise toujours la même empreinte (l'ordre des buckets
-- n'est pas stable d'un tick à l'autre).
normalize = (contacts) ->
  list = {}
  for _, contact in ipairs(contacts or {})
    continue unless type(contact) == "table"
    continue unless (valid_id contact.id) and (valid_addr contact.addr)
    list[#list + 1] = { id: contact.id, addr: contact.addr }
  table.sort list, (a, b) ->
    if a.id == b.id
      return a.addr < b.addr
    a.id < b.id
  list

fingerprint = (list) ->
  json.encode list

load = (path) ->
  contacts = {}
  return contacts unless path and path ~= ""
  file = io.open path, "rb"
  return contacts unless file
  encoded = file\read "*a"
  file\close!
  return contacts unless type(encoded) == "string" and encoded ~= ""
  decoded, _, decode_error = json.decode encoded
  return contacts if decode_error or type(decoded) ~= "table"
  entries = decoded.contacts
  return contacts unless type(entries) == "table"
  normalize entries

write = (path, list) ->
  encoded = json.encode { v: 1, contacts: list }
  return false unless encoded
  tmp_path = path .. ".tmp"
  file, open_error = io.open tmp_path, "wb"
  return false unless file
  write_ok = file\write encoded
  close_ok = file\close!
  return false unless write_ok and close_ok
  renamed = os.rename tmp_path, path
  return false unless renamed
  true

save = (path, contacts) ->
  return false unless path and path ~= ""
  write path, normalize contacts

-- État persistant : même garde `dirty` que `lib/store.moon`, pour que le tick
-- de dhtdns n'écrive plus peers.json toutes les 30 s quand la table de
-- routage n'a pas bougé. `update` compare l'empreinte de la liste à la
-- dernière sauvegarde ; seules les mutations réelles (ajout, retrait,
-- éviction, expiration, chargement initial différent) marquent l'état sale.
new = (path) ->
  last = nil
  loaded = false
  dirty = false
  pending = nil
  state = {}
  state.load = ->
    contacts = load path
    last = fingerprint contacts
    loaded = true
    dirty = false
    pending = nil
    contacts
  state.update = (contacts) ->
    list = normalize contacts
    sig = fingerprint list
    dirty = (not loaded) or sig ~= last
    pending = list if dirty
    state
  state.dirty = -> dirty
  state.save = ->
    return true unless path and path ~= ""
    return true unless dirty
    list = pending or {}
    return false unless write path, list
    last = fingerprint list
    loaded = true
    dirty = false
    pending = nil
    true
  state

{
  :load
  :save
  :new
}
