crypto = require "lib.crypto"
-- dkjson sous LuaJIT ; sous Cosmo, l'APE embarque cosmo/json.lua sous le nom
-- "json" (API encode/decode compatible, dont le 3e retour d'erreur).
json_ok, json = pcall require, "dkjson"
json = require "json" unless json_ok

magic = "DDNS"
version = "\1"
nonce_size = 24
mac_size = 16
max_clock_skew = 300
replay_capacity = 4096

new_session = (psk_bin) ->
  assert #psk_bin == 32, "PSK doit faire 32 octets"
  session_key = crypto.blake2b_keyed psk_bin, "dhtdns/v1/session", 32
  seen_nonces = {}
  nonce_order = {}
  next_nonce = 1

  remember = (nonce) ->
    if seen_nonces[nonce]
      return
    seen_nonces[nonce] = true
    nonce_order[next_nonce] = nonce
    if next_nonce > replay_capacity
      old_nonce = nonce_order[next_nonce - replay_capacity]
      seen_nonces[old_nonce] = nil
    next_nonce += 1

  seal = (payload) =>
    payload.ts = payload.ts or os.time!
    plaintext = assert json.encode(payload)
    nonce = crypto.random_bytes nonce_size
    ad = magic .. version
    ciphertext, mac = crypto.aead_lock session_key, nonce, ad, plaintext
    ad .. nonce .. ciphertext .. mac

  open = (frame) =>
    return nil, "trame tronquée" if type(frame) ~= "string" or #frame < 5 + nonce_size + mac_size
    return nil, "magic invalide" unless frame\sub(1, 4) == magic
    return nil, "version invalide" unless frame\sub(5, 5) == version

    ad = frame\sub(1, 5)
    nonce = frame\sub(6, 5 + nonce_size)
    ciphertext = frame\sub(6 + nonce_size, #frame - mac_size)
    received_mac = frame\sub(#frame - mac_size + 1)
    return nil, "rejeu" if seen_nonces[nonce]

    plaintext = crypto.aead_unlock session_key, nonce, ad, ciphertext, received_mac
    return nil, "mac invalide" unless plaintext
    payload, _, decode_error = json.decode plaintext
    return nil, "json invalide" if decode_error or type(payload) ~= "table"
    return nil, "horodatage" if type(payload.ts) ~= "number" or math.abs(os.time! - payload.ts) > max_clock_skew
    remember nonce
    payload, nil

  {
    seal: seal
    open: open
  }

{ :new_session }
