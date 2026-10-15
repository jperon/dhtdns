dhtmod = require "dhtmod"

format_ipv6 = (hex32) ->
  return nil unless type(hex32) == "string" and #hex32 == 32 and hex32\match "^%x+$"
  address = {}
  for i = 1, 8
    address[i] = hex32\sub((i - 1) * 4 + 1, i * 4)
  address = table.concat address, ":"
  raw = dhtmod.inet_pton 10, address
  return dhtmod.inet_ntop 10, raw if raw
  nil

format_ipv4 = (raw) ->
  return nil unless type(raw) == "string" and #raw == 4
  text = dhtmod.inet_ntop 2, raw
  text

parse_proc_if_inet6 = (content, if_name) ->
  for line in (content or "")\gmatch "[^\n]+"
    fields = {}
    for field in line\gmatch "%S+"
      fields[#fields + 1] = field
    continue unless #fields >= 6 and fields[6] == if_name and fields[4] == "00"
    return format_ipv6 fields[1]
  nil

own_ipv6 = (if_name = "tun0") ->
  file, err = io.open "/proc/net/if_inet6", "r"
  return nil unless file
  content = file\read "*a"
  file\close!
  parse_proc_if_inet6 content, if_name

-- Miroir de `own_ipv6` pour l'IPv4, sans /proc (aucun équivalent portable) :
-- pour chaque pair configuré (forme `ipv4:port`), un socket `inet` connecté
-- révèle l'adresse source locale ; le premier connect réussi gagne.
-- `local_addr_for` rend un endpoint « ipv4:port » : on n'en garde que
-- l'adresse, comme `own_ipv6` rend une adresse seule.
own_ipv4 = (peers) ->
  for _, peer in ipairs peers or {}
    ip, port = tostring(peer or "")\match "^(%d+%.%d+%.%d+%.%d+):(%d+)$"
    continue unless ip and port
    endpoint = dhtmod.local_addr_for "inet", ip, tonumber port
    continue unless endpoint
    addr = endpoint\match "^(%d+%.%d+%.%d+%.%d+):"
    return addr if addr
  -- Repli : aucun pair configuré — le cas d'un groupe DECOUVERT, dont c'est
  -- justement le principe. Un socket `inet` connecté vers une adresse publique
  -- (route par défaut, sur le LAN) révèle alors l'adresse source locale, sans
  -- envoyer un octet. Un `address4` explicite garde la priorité côté appelant.
  endpoint = dhtmod.local_addr_for "inet", "1.1.1.1", 53
  if endpoint
    addr = endpoint\match "^(%d+%.%d+%.%d+%.%d+):"
    return addr if addr
  nil

return {
  format_ipv6: format_ipv6
  format_ipv4: format_ipv4
  parse_proc_if_inet6: parse_proc_if_inet6
  own_ipv6: own_ipv6
  own_ipv4: own_ipv4
}
