-- Codec JSON du projet (lib/json.lua), commun à tous les builds.
json = require "lib.json"
fs = require "lib.fs"

expired = (value, now) ->
  return true unless type(value) == "table"
  return value.ts + value.ttl < now if type(value.ts) == "number" and type(value.ttl) == "number"
  false

purge = (value, now) ->
  return true if expired value, now
  if value.kind == "set"
    entries = value.entries or {}
    active = false
    for _, entry in pairs entries
      unless expired entry, now
        active = true
        break
    if not active
      return true
    for id, entry in pairs entries
      value.entries[id] = nil if expired entry, now
  false

mkdir_p = (path) ->
  if not path or path == "" or path == "."
    return true
  if fs.exists path
    return true
  parent = path\match "^(.*)/[^/]+$"
  if parent and parent ~= path
    assert mkdir_p(parent), "impossible de créer le répertoire " .. parent
  return fs.mkdir path


new = (path) ->
  values = {}
  loaded = false
  -- `dirty` : vrai dès qu'un `put` ou un `delete` a modifié l'entrepôt depuis
  -- la dernière sauvegarde. Sans lui, le timer de dhtdns réécrivait
  -- store.json toutes les 30 s même sans changement.
  dirty = false
  -- Abonnés avertis de toute mutation : le résolveur y branche l'invalidation
  -- de son cache négatif (publication locale comprise).
  listeners = {}

  notify = (key) ->
    for _, listener in ipairs listeners
      listener key

  purge_all = ->
    now = os.time!
    for key, value in pairs values
      values[key] = nil if purge value, now

  get = (key) ->
    value = values[key]
    return nil unless value
    if purge value, os.time!
      values[key] = nil
      return nil
    value

  put = (key, value) ->
    values[key] = value
    dirty = true
    notify key
    value

  delete = (key) ->
    dirty = true if values[key] ~= nil
    values[key] = nil
    notify key

  all = ->
    purge_all!
    copy = {}
    for key, value in pairs values
      copy[key] = value
    copy

  save = ->
    return true unless path
    return true unless dirty
    -- Purger AVANT l'encodage : les entrées expirées ne doivent ni gonfler le
    -- JSON ni allonger le temps passé dans `json.encode`.
    purge_all!
    encoded = json.encode values
    return true unless encoded
    parent = path\match "^(.*)/[^/]*$"
    assert mkdir_p parent, "impossible de créer le répertoire " .. parent if parent and parent ~= ""
    tmp_path = path .. ".tmp"
    file, open_error = io.open tmp_path, "wb"
    assert file, "impossible d'ouvrir " .. tmp_path .. ": " .. tostring(open_error)
    write_ok, write_error = file\write encoded
    close_ok, close_error = file\close!
    assert write_ok, "impossible d'écrire " .. tmp_path .. ": " .. tostring(write_error)
    assert close_ok, "impossible de fermer " .. tmp_path .. ": " .. tostring(close_error)
    renamed, rename_error = os.rename tmp_path, path
    assert renamed, "impossible de renommer " .. tmp_path .. ": " .. tostring(rename_error)
    loaded = true
    dirty = false
    true

  load = ->
    if loaded or not path
      return true
    file = io.open path, "rb"
    return false unless file
    encoded = file\read "*a"
    file\close!
    decoded, _, decode_error = json.decode encoded
    if decode_error or type(decoded) ~= "table"
      error "store : fichier JSON invalide"
    values = decoded
    loaded = true
    purge_all!
    true

  subscribe = (listener) ->
    listeners[#listeners + 1] = listener if type(listener) == "function"

  {
    :get
    :put
    :delete
    :all
    :save
    :load
    :subscribe
  }

{ :new }
