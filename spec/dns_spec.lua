require "moonscript"
package.moonpath = "lib/?.moon;" .. package.moonpath
local dns = require "lib.dns"
local crypto = require "lib.crypto"

local function u16(n) return string.char(math.floor(n / 256) % 256, n % 256) end
local function u32(n) return string.char(math.floor(n / 16777216) % 256, math.floor(n / 65536) % 256, math.floor(n / 256) % 256, n % 256) end
local function query(data)
  return string.char(0x12, 0x34) .. u16(0x0100) .. u16(1) .. u16(0) .. u16(0) .. u16(0) .. data
end
-- RR OPT : nom racine, type 41, class = taille UDP annoncée, TTL = version<<16
local function opt(size, version, doflag)
  return "\0" .. u16(41) .. u16(size) .. u32(version * 65536 + (doflag and 0x8000 or 0)) .. u16(0)
end
local function query_arcount(data, arcount)
  return string.char(0x12, 0x34) .. u16(0x0100) .. u16(1) .. u16(0) .. u16(0) .. u16(arcount) .. data
end
local function aaaa_answers(n)
  local answers = {}
  for i = 1, n do
    answers[i] = { name = "peron.y", type = 28, class = 1, ttl = 300,
      rdata = crypto.hex_decode("20010db80000000000000000000000" .. string.format("%02x", i)) }
  end
  return answers
end
-- Nombre de RR effectivement présents, lus après la question.
local function count_rr(response)
  local _, offset = dns.decode_name(response, 13)
  offset = offset + 4 -- après le nom, QTYPE et QCLASS
  local count = 0
  while offset <= #response do
    local _, next_offset2 = dns.decode_name(response, offset)
    count = count + 1
    local rdlength = string.byte(response, next_offset2 + 8) * 256 + string.byte(response, next_offset2 + 9)
    offset = next_offset2 + 10 + rdlength
  end
  return count
end

describe("dns", function()
  it("parse une question AAAA", function()
    local q = query(dns.encode_name("peron.y") .. u16(28) .. u16(1))
    local parsed, err = dns.parse_query(q)
    assert.is_nil(err)
    assert.are.equal(0x1234, parsed.id)
    assert.are.equal("peron.y", parsed.questions[1].name)
    assert.are.equal(28, parsed.questions[1].type)
  end)
  it("décode un pointeur de compression", function()
    local data = "\1\192\4" .. dns.encode_name("peron.y")
    local name, offset = dns.decode_name(data, 2)
    assert.are.equal("peron.y", name)
    assert.are.equal(4, offset)
  end)
  it("construit plusieurs réponses et NXDOMAIN", function()
    local q, err = dns.parse_query(query(dns.encode_name("peron.y") .. u16(28) .. u16(1)))
    assert.is_nil(err)
    local answer = { name = "peron.y", type = 28, class = 1, ttl = 300, rdata = crypto.hex_decode("20010db8000000000000000000000001") }
    local response = dns.build_response(q, { answer }, 3)
    local parsed_response = { id = string.byte(response, 1) * 256 + string.byte(response, 2) }
    assert.are.equal(0x1234, parsed_response.id)
    assert.are.equal(1, string.byte(response, 7) * 256 + string.byte(response, 8))
    assert.are.equal(3, string.byte(response, 4) % 16)
  end)

  it("lit l'OPT d'une requête EDNS", function()
    local q = query_arcount(dns.encode_name("peron.y") .. u16(28) .. u16(1) .. opt(4096, 0, true), 1)
    local parsed, err = dns.parse_query(q)
    assert.is_nil(err)
    assert.are.equal(4096, parsed.edns.size)
    assert.are.equal(0, parsed.edns.version)
    assert.is_true(parsed.edns["do"])
  end)
  it("lit une version EDNS non nulle et DO absent", function()
    local q = query_arcount(dns.encode_name("peron.y") .. u16(28) .. u16(1) .. opt(1232, 1, false), 1)
    local parsed = dns.parse_query(q)
    assert.are.equal(1, parsed.edns.version)
    assert.is_false(parsed.edns["do"])
  end)
  it("refuse deux OPT", function()
    local q = query_arcount(dns.encode_name("peron.y") .. u16(28) .. u16(1) .. opt(1232, 0, false) .. opt(1232, 0, false), 2)
    local parsed, err = dns.parse_query(q)
    assert.is_nil(parsed)
    assert.are.equal("dns: plusieurs OPT", err)
  end)
  it("pas d'edns sans OPT", function()
    local parsed = dns.parse_query(query(dns.encode_name("peron.y") .. u16(28) .. u16(1)))
    assert.is_nil(parsed.edns)
  end)

  it("ajoute un OPT en réponse d'une requête EDNS", function()
    local q = dns.parse_query(query_arcount(dns.encode_name("peron.y") .. u16(28) .. u16(1) .. opt(4096, 0, false), 1))
    local response = dns.build_response(q, aaaa_answers(1), 0)
    assert.are.equal(1, string.byte(response, 11) * 256 + string.byte(response, 12))
    local _, offset = dns.decode_name(response, 13)
    offset = offset + 4
    offset = offset + 9 + 10 + 16 -- nom "peron.y" (9), en-tête RR (10), rdata (16)
    assert.are.equal(0, string.byte(response, offset))
    assert.are.equal(41, string.byte(response, offset + 1) * 256 + string.byte(response, offset + 2))
    assert.are.equal(1232, string.byte(response, offset + 3) * 256 + string.byte(response, offset + 4))
  end)
  it("n'ajoute pas d'OPT sans EDNS", function()
    local q = dns.parse_query(query(dns.encode_name("peron.y") .. u16(28) .. u16(1)))
    local response = dns.build_response(q, aaaa_answers(1), 0)
    assert.are.equal(0, string.byte(response, 11) * 256 + string.byte(response, 12))
  end)

  it("tronque par RR entiers et pose TC sans EDNS", function()
    local q = dns.parse_query(query(dns.encode_name("peron.y") .. u16(28) .. u16(1)))
    local response = dns.build_response(q, aaaa_answers(40), 0)
    assert.is_true(#response <= 512)
    local flags = string.byte(response, 3) * 256 + string.byte(response, 4)
    assert.are.equal(1, math.floor(flags / 512) % 2)
    local ancount = string.byte(response, 7) * 256 + string.byte(response, 8)
    assert.is_true(ancount < 40)
    assert.are.equal(ancount, count_rr(response))
  end)
  it("limite à 1232 une requête EDNS annonçant 4096", function()
    local q = dns.parse_query(query_arcount(dns.encode_name("peron.y") .. u16(28) .. u16(1) .. opt(4096, 0, false), 1))
    local response = dns.build_response(q, aaaa_answers(40), 0)
    assert.is_true(#response <= 1232)
    local flags = string.byte(response, 3) * 256 + string.byte(response, 4)
    assert.are.equal(1, math.floor(flags / 512) % 2)
    local ancount = string.byte(response, 7) * 256 + string.byte(response, 8)
    assert.are.equal(ancount, count_rr(response) - 1)
  end)
  it("relève à 512 une taille EDNS annoncée trop petite", function()
    local q = dns.parse_query(query_arcount(dns.encode_name("peron.y") .. u16(28) .. u16(1) .. opt(200, 0, false), 1))
    local response = dns.build_response(q, aaaa_answers(20), 0)
    assert.is_true(#response <= 512)
    local flags = string.byte(response, 3) * 256 + string.byte(response, 4)
    assert.are.equal(1, math.floor(flags / 512) % 2)
  end)
  it("ne pose pas TC sur une petite réponse", function()
    local q = dns.parse_query(query_arcount(dns.encode_name("peron.y") .. u16(28) .. u16(1) .. opt(4096, 0, false), 1))
    local response = dns.build_response(q, aaaa_answers(1), 0)
    local flags = string.byte(response, 3) * 256 + string.byte(response, 4)
    assert.are.equal(0, math.floor(flags / 512) % 2)
    assert.are.equal(1, string.byte(response, 7) * 256 + string.byte(response, 8))
  end)
  it("porte l'ext-rcode dans l'OPT", function()
    local q = dns.parse_query(query_arcount(dns.encode_name("peron.y") .. u16(28) .. u16(1) .. opt(4096, 0, false), 1))
    local response = dns.build_response(q, {}, 16)
    assert.are.equal(0, string.byte(response, 4) % 16)
    local _, offset = dns.decode_name(response, 13)
    offset = offset + 4
    assert.are.equal(41, string.byte(response, offset + 1) * 256 + string.byte(response, offset + 2))
    assert.are.equal(1, string.byte(response, offset + 5))
  end)
end)
