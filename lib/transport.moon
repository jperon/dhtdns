-- Backend : dhtmod (Cosmo), libc embarquée (`native`, binaire statique LuaJIT)
-- ou ffi direct sous LuaJIT.
ffi_ok, ffi = pcall require, "ffi"
dhtmod = require "dhtmod" unless ffi_ok
native = _G.DHTDNS_EMBEDDED_LIBC
if ffi_ok
  pcall ffi.cdef, [[struct pollfd { int fd; short events; short revents; }; struct timespec { long tv_sec; long tv_nsec; };]]
  pcall ffi.cdef, [[struct sockaddr_in6 { unsigned short sin6_family; unsigned short sin6_port; unsigned int sin6_flowinfo; unsigned char sin6_addr[16]; unsigned int sin6_scope_id; };]]
  ffi.cdef [[
int socket(int, int, int); int setsockopt(int, int, int, const void *, unsigned int);
int bind(int, const struct sockaddr_in6 *, unsigned int); int fcntl(int, int, ...);
int poll(struct pollfd *, unsigned long, int); int getsockname(int, struct sockaddr_in6 *, unsigned int *);
int recvfrom(int, void *, unsigned int, int, struct sockaddr_in6 *, unsigned int *);
long sendto(int, const void *, unsigned int, int, const struct sockaddr_in6 *, unsigned int);
int close(int); int clock_gettime(int, struct timespec *); int inet_pton(int, const char *, void *);
const char *inet_ntop(int, const void *, char *, unsigned int);
unsigned short htons(unsigned short); unsigned short ntohs(unsigned short);
]]
AF_INET6, SOCK_DGRAM = 10, 2
SOL_SOCKET, SO_REUSEADDR = 1, 2
POLLIN = 1
F_SETFL, O_NONBLOCK = 4, 0x800
CLOCK_MONOTONIC, EINTR = 1, 4

parse_addr = (address) ->
  ip, port = address\match "^%[([^%]]+)%]:(%d+)$"
  return nil unless ip and port
  { ip: ip, port: tonumber port }

now = ->
  ts = ffi.new "struct timespec[1]"
  ffi.C.clock_gettime CLOCK_MONOTONIC, ts
  tonumber(ts[0].tv_sec) + tonumber(ts[0].tv_nsec) / 1000000000

make_sockaddr = (ip, port) ->
  address = ffi.new "struct sockaddr_in6[1]"
  address[0].sin6_family = AF_INET6
  address[0].sin6_port = ffi.C.htons tonumber port
  raw = ffi.new "unsigned char[16]"
  assert ffi.C.inet_pton(AF_INET6, ip, raw) == 1
  for i = 0, 15
    address[0].sin6_addr[i] = raw[i]
  address

new_native_loop = ->
  fds, timers = {}, {}
  next_timer = 0
  running = false
  now = -> native.clock!

  local_addr = (handle) ->
    native.socket_local handle.fd

  loop = {}
  loop.add_udp = (ip, port, callback) =>
    fd, err = native.socket_open ip, port
    assert fd, err
    handle = { fd: fd }
    fds[fd] = { events: POLLIN, callback: ->
      data, source = native.socket_recv fd
      callback data, source if data
    }
    handle.local_addr = -> local_addr handle
    handle

  loop.sendto = (handle, data, address) =>
    result, err = native.socket_send handle.fd, data, address
    assert result, err
    result

  loop.add_timer = (delay, callback) =>
    next_timer += 1
    timers[next_timer] = { deadline: now() + delay, callback: callback, active: true }
    next_timer

  loop.cancel_timer = (id) => timers[id].active = false if timers[id]
  loop.add_fd = (fd, events, callback) => fds[fd] = { events: events, callback: callback }
  loop.remove_fd = (fd) => fds[fd] = nil
  loop.stop = => running = false
  loop.run = =>
    running = true
    while running
      now_value = now()
      timeout = -1
      for _, timer in pairs timers
        continue unless timer.active
        remaining = timer.deadline - now_value
        if remaining <= 0
          timeout = 0
          break
        ms = math.ceil(remaining * 1000)
        ms = 1 if ms < 1
        if timeout < 0 or ms < timeout
          timeout = ms
      if timeout == 0
        due = {}
        for id, timer in pairs timers
          due[#due + 1] = id if timer.active and timer.deadline <= now_value
        for _, id in ipairs due
          timer = timers[id]
          timer.active = false
          timer.callback! if timer
      else
        items = {}
        for fd, entry in pairs fds
          items[#items + 1] = { fd, entry.events }
        ready, poll_error = native.poll #items, items, timeout
        assert ready, poll_error
        for fd in *ready
          entry = fds[fd]
          entry.callback! if entry
    true
  loop

new_dhtmod_loop = ->
  fds, timers = {}, {}
  next_timer = 0
  running = false

  loop = {}
  loop.add_udp = (ip, port, callback) =>
    fd, err = dhtmod.socket_udp!
    assert fd, err
    ok, bind_err = dhtmod.bind fd, ip, port
    assert ok, bind_err
    handle = { fd: fd }
    fds[fd] = { events: POLLIN, callback: ->
      data, source = dhtmod.recvfrom fd
      callback data, source if data
    }
    handle.local_addr = -> dhtmod.local_addr fd
    handle

  loop.sendto = (handle, data, address) =>
    target = parse_addr address
    error "adresse invalide" unless target
    result, err = dhtmod.sendto handle.fd, data, target.ip, target.port
    assert result, err
    result

  loop.add_timer = (delay, callback) =>
    next_timer += 1
    timers[next_timer] = { deadline: dhtmod.now! + delay, callback: callback, active: true }
    next_timer

  loop.cancel_timer = (id) => timers[id].active = false if timers[id]
  loop.add_fd = (fd, events, callback) => fds[fd] = { events: events, callback: callback }
  loop.remove_fd = (fd) => fds[fd] = nil
  loop.stop = => running = false
  loop.run = =>
    running = true
    while running
      now_value = dhtmod.now!
      timeout = -1
      for _, timer in pairs timers
        continue unless timer.active
        remaining = timer.deadline - now_value
        if remaining <= 0
          timeout = 0
          break
        ms = math.ceil remaining * 1000
        ms = 1 if ms < 1
        if timeout < 0 or ms < timeout
          timeout = ms
      if timeout == 0
        due = {}
        for id, timer in pairs timers
          due[#due + 1] = id if timer.active and timer.deadline <= now_value
        for _, id in ipairs due
          timer = timers[id]
          timer.active = false
          timer.callback! if timer
        continue
      items = {}
      for fd in pairs fds
        items[#items + 1] = fd
      if #items > 0 or timeout != -1
        ready, poll_error = dhtmod.poll items, timeout
        assert ready, poll_error
        for _, fd in ipairs ready
          entry = fds[fd]
          entry.callback! if entry
    true
  loop

new_ffi_loop = ->
  fds, timers = {}, {}
  next_timer = 0
  running = false
  recv_buf = ffi.new "unsigned char[65536]"

  local_addr = (handle) ->
    address = ffi.new "struct sockaddr_in6[1]"
    length = ffi.new "unsigned int[1]"
    length[0] = ffi.sizeof "struct sockaddr_in6"
    assert ffi.C.getsockname(handle.fd, address, length) == 0
    host = ffi.new "char[64]"
    ffi.C.inet_ntop AF_INET6, address[0].sin6_addr, host, 64
    "[" .. ffi.string(host) .. "]:" .. tostring(tonumber(ffi.C.ntohs(address[0].sin6_port)))

  loop = {}
  loop.add_udp = (ip, port, callback) =>
    fd = ffi.C.socket AF_INET6, SOCK_DGRAM, 0
    assert fd >= 0, "socket UDP impossible"
    one = ffi.new "int[1]"
    one[0] = 1
    assert ffi.C.setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, one, 4) == 0
    assert ffi.C.fcntl(fd, F_SETFL, O_NONBLOCK) ~= -1
    address = make_sockaddr ip, port
    assert ffi.C.bind(fd, address, ffi.sizeof("struct sockaddr_in6")) == 0
    handle = { fd: fd }
    fds[fd] = { events: POLLIN, callback: ->
      source = ffi.new "struct sockaddr_in6[1]"
      source_len = ffi.new "unsigned int[1]"
      source_len[0] = ffi.sizeof "struct sockaddr_in6"
      count = ffi.C.recvfrom(fd, recv_buf, 65536, 0, source, source_len)
      if count > 0
        host = ffi.new "char[64]"
        ffi.C.inet_ntop AF_INET6, source[0].sin6_addr, host, 64
        source_text = "[" .. ffi.string(host) .. "]:" .. tostring(tonumber(ffi.C.ntohs(source[0].sin6_port)))
        callback ffi.string(ffi.cast("void *", recv_buf), count), source_text
    }
    handle.local_addr = -> local_addr handle
    handle

  loop.sendto = (handle, data, address) =>
    target = parse_addr address
    error "adresse invalide" unless target
    sockaddr = make_sockaddr target.ip, target.port
    bytes = ffi.string(data, #data)
    ffi.C.sendto(handle.fd, bytes, #bytes, 0, sockaddr, ffi.sizeof("struct sockaddr_in6"))

  loop.add_timer = (delay, callback) =>
    next_timer += 1
    timers[next_timer] = { deadline: now() + delay, callback: callback, active: true }
    next_timer

  loop.cancel_timer = (id) => timers[id].active = false if timers[id]
  loop.add_fd = (fd, events, callback) => fds[fd] = { events: events, callback: callback }
  loop.remove_fd = (fd) => fds[fd] = nil
  loop.stop = => running = false
  loop.run = =>
    running = true
    while running
      now_value = now()
      timeout = -1
      for _, timer in pairs timers
        continue unless timer.active
        remaining = timer.deadline - now_value
        if remaining <= 0
          timeout = 0
          break
        ms = math.ceil(remaining * 1000)
        ms = 1 if ms < 1
        if timeout < 0 or ms < timeout
          timeout = ms
      if timeout == 0
        due = {}
        for id, timer in pairs timers
          due[#due + 1] = id if timer.active and timer.deadline <= now_value
        for _, id in ipairs due
          timer = timers[id]
          timer.active = false
          timer.callback! if timer
        continue
      items = {}
      for fd, entry in pairs fds
        items[#items + 1] = { fd, entry.events, 0 }
      pollfds = ffi.new "struct pollfd[1024]"
      for i, item in ipairs items
        pollfds[i - 1].fd = item[1]
        pollfds[i - 1].events = item[2]
      result = ffi.C.poll pollfds, #items, timeout
      if result < 0 and ffi.errno() ~= EINTR
        error "poll a échoué"
      if result > 0
        for i in ipairs items
          fds[items[i][1]].callback! if pollfds[i - 1].revents ~= 0
    true
  loop

new_loop = ->
  return new_dhtmod_loop! if dhtmod
  return new_native_loop! if native
  new_ffi_loop!

backend = if dhtmod then "dhtmod" elseif native then "native" else "ffi"

return { parse_addr: parse_addr, new_loop: new_loop, backend: backend }
