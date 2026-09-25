ffi = require "ffi"
native = _G.DHTDNS_EMBEDDED_LIBC

ffi.cdef [[
int access(const char *path, int mode);
int mkdir(const char *path, unsigned int mode);
int gethostname(char *name, size_t size);
]]

exists = (path) ->
  return false unless path and path ~= ""
  return native.access(ffi.string(path)) if native
  ffi.C.access(ffi.string(path), 0) == 0

mkdir = (path) ->
  return native.mkdir(ffi.string(path)) if native
  result = ffi.C.mkdir(ffi.string(path), 493)
  result == 0 or exists(path)

mkdir_p = (path) ->
  return true unless path and path ~= "" and path ~= "."
  return true if exists path
  parent = path\match "^(.*)/[^/]+$"
  if parent and parent ~= path
    assert mkdir_p(parent), "impossible de créer le répertoire " .. parent
  assert mkdir(path), "impossible de créer le répertoire " .. path

hostname = ->
  if native
    value = native.gethostname!
    return if value == "" then "dhtdns" else value
  buffer = ffi.new "char[256]"
  return "dhtdns" if ffi.C.gethostname(buffer, 256) ~= 0
  value = ffi.string buffer
  if value == "" then "dhtdns" else value

{ :exists, :mkdir, :mkdir_p, :hostname }
