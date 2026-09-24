crypto = require "lib.crypto"
json = require "dkjson"

magic = "DDNS"
version = "\1"
nonce_size = 12
tag_size = 16
max_clock_skew = 300
replay_capacity = 4096

new_session = (psk_bin) ->
  enc_key = crypto.hkdf_sha256 psk_bin, magic, "dhtdns/v1/enc", 32
  mac_key = crypto.hkdf_sha256 psk_bin, magic, "dhtdns/v1/mac", 32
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

  seal = (payload) ->
    payload.ts = payload.ts or os.time!
    plaintext = assert json.encode(payload)
    nonce = crypto.random_bytes nonce_size
    ciphertext = crypto.xor_bytes plaintext, crypto.keystream(enc_key, nonce, #plaintext)
    prefix = magic .. version .. nonce
    tag = crypto.hmac_sha256(mac_key, prefix .. ciphertext)\sub(1, tag_size)
    prefix .. ciphertext .. tag

  open = (frame) ->
    return nil, "trame tronquée" if type(frame) ~= "string" or #frame < 5 + nonce_size + tag_size
    return nil, "magic invalide" unless frame\sub(1, 4) == magic
    return nil, "version invalide" unless frame\sub(5, 5) == version

    prefix = frame\sub(1, 5 + nonce_size)
    nonce = frame\sub(6, 5 + nonce_size)
    ciphertext = frame\sub(6 + nonce_size, #frame - tag_size)
    received_tag = frame\sub(#frame - tag_size + 1)
    expected_tag = crypto.hmac_sha256(mac_key, prefix .. ciphertext)\sub(1, tag_size)
    return nil, "tag invalide" unless crypto.constant_time_eq received_tag, expected_tag
    return nil, "rejeu" if seen_nonces[nonce]

    plaintext = crypto.xor_bytes ciphertext, crypto.keystream(enc_key, nonce, #ciphertext)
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
