-- Backend unique : dhtmod (Lua 5.5), la couche native C partagée par les
-- builds statiques zig et l'APE Cosmo.
dhtmod = require "dhtmod"

POLLIN = 1

parse_addr = (address) ->
  ip, port = address\match "^%[([^%]]+)%]:(%d+)$"
  return nil unless ip and port
  { ip: ip, port: tonumber port }

new_timers = (now_fn) ->
  timers = {}
  next_timer = 0

  api = {}
  api.add = (delay, callback) ->
    next_timer += 1
    timers[next_timer] = { deadline: now_fn! + delay, callback: callback }
    next_timer

  api.cancel = (id) ->
    timers[id] = nil if timers[id]

  api.pending = ->
    count = 0
    count += 1 for _ in pairs timers
    count

  api.timeout = (now_value) ->
    timeout = -1
    for _, timer in pairs timers
      remaining = timer.deadline - now_value
      return 0 if remaining <= 0
      ms = math.ceil remaining * 1000
      ms = 1 if ms < 1
      timeout = ms if timeout < 0 or ms < timeout
    timeout

  api.fire_due = (now_value) ->
    due = {}
    for id, timer in pairs timers
      due[#due + 1] = id if timer.deadline <= now_value
    for _, id in ipairs due
      timer = timers[id]
      if timer
        timers[id] = nil
        timer.callback!
  api

new_loop = ->
  fds = {}
  running = false
  timers = new_timers -> dhtmod.now!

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

  loop.add_timer = (delay, callback) => timers.add delay, callback
  loop.cancel_timer = (id) => timers.cancel id
  loop.pending_timers = => timers.pending!
  loop.add_fd = (fd, events, callback) => fds[fd] = { events: events, callback: callback }
  loop.remove_fd = (fd) => fds[fd] = nil
  loop.stop = => running = false
  loop.run = =>
    running = true
    while running
      now_value = dhtmod.now!
      timeout = timers.timeout now_value
      if timeout == 0
        timers.fire_due now_value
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

return { parse_addr: parse_addr, new_loop: new_loop }
