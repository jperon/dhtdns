ffi = require "ffi"

ffi.cdef [[
struct in6_addr { unsigned char s6_addr[16]; };
struct sockaddr_in6 {
  unsigned short sin6_family;
  unsigned short sin6_port;
  unsigned int sin6_flowinfo;
  unsigned char sin6_addr[16];
  unsigned int sin6_scope_id;
};
int inet_pton(int af, const char *src, void *dst);
const char *inet_ntop(int af, const void *src, char *dst, unsigned int size);
]]

format_ipv6 = (hex32) ->
  return nil unless type(hex32) == "string" and #hex32 == 32 and hex32\match "^%x+$"
  bytes = ffi.new "unsigned char[16]"
  address = {}
  for i = 1, 8
    address[i] = hex32\sub((i - 1) * 4 + 1, i * 4)
  address = table.concat address, ":"
  pton = ffi.C.inet_pton 10, address, bytes
  return nil if pton ~= 1
  out = ffi.new "char[64]"
  return ffi.string out if ffi.C.inet_ntop(10, bytes, out, 64) ~= nil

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
