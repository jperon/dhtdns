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

parse_proc_if_inet6 = (content, if_name) ->
  for line in (content or "")\gmatch "[^\n]+"
    fields = {}
    for field in line\gmatch "%S+"
      fields[#fields + 1] = field
    continue unless #fields >= 6 and fields[6] == if_name and fields[4] == "00"
    return format_ipv6 fields[1]
  nil

own_yggdrasil_ipv6 = (if_name = "tun0") ->
  file, err = io.open "/proc/net/if_inet6", "r"
  return nil unless file
  content = file\read "*a"
  file\close!
  parse_proc_if_inet6 content, if_name

return {
  format_ipv6: format_ipv6
  parse_proc_if_inet6: parse_proc_if_inet6
  own_yggdrasil_ipv6: own_yggdrasil_ipv6
}
