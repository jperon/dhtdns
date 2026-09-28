-- Persistance de la table de routage DHT (contacts appris) entre deux
-- redémarrages. Format : { "v": 1, "contacts": [ { "id", "addr" } ] }.
-- Ni `load` ni `save` ne lèvent : un peers.json corrompu ou un disque en
-- lecture seule ne doivent jamais empêcher le démarrage du démon.
json = require "lib.json"

valid_id = (id) ->
  type(id) == "string" and #id == 40 and (id\match "^[0-9a-f]+$") ~= nil

valid_addr = (addr) ->
  type(addr) == "string" and addr ~= ""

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
  for _, entry in ipairs entries
    continue unless type(entry) == "table"
    continue unless (valid_id entry.id) and (valid_addr entry.addr)
    contacts[#contacts + 1] = { id: entry.id, addr: entry.addr }
  contacts

save = (path, contacts) ->
  return false unless path and path ~= ""
  list = {}
  for _, contact in ipairs(contacts or {})
    continue unless type(contact) == "table"
    continue unless (valid_id contact.id) and (valid_addr contact.addr)
    list[#list + 1] = { id: contact.id, addr: contact.addr }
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

{
  :load
  :save
}
