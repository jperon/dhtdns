dhtmod = require "dhtmod"

exists = (path) ->
  return false unless path and path ~= ""
  dhtmod.access(path, 0) == 0

mkdir = (path) ->
  result = dhtmod.mkdir path
  result == 0 or exists path

mkdir_p = (path) ->
  return true unless path and path ~= "" and path ~= "."
  return true if exists path
  parent = path\match "^(.*)/[^/]+$"
  if parent and parent ~= path
    assert mkdir_p(parent), "impossible de créer le répertoire " .. parent
  assert mkdir(path), "impossible de créer le répertoire " .. path

hostname = ->
  value = dhtmod.gethostname!
  return if value == "" then "dhtdns" else value

{ :exists, :mkdir, :mkdir_p, :hostname }
