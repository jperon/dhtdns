#!/usr/bin/env python3
"""Minimal DNS-over-UDP client used by cosmo/two-nodes.sh.

Usage: dns_query.py HOST PORT NAME [TYPE]
Prints each answer as "type=.. ttl=.. rdata=<hex>" then
"RESULT PASS" (exit 0) if an AAAA record equal to ::1 is present.
"""
import socket
import struct
import sys


def build(name, qtype, qid=0x1234):
    message = struct.pack("!HHHHHH", qid, 0x0100, 1, 0, 0, 0)
    for label in name.split("."):
        message += bytes([len(label)]) + label.encode()
    return message + b"\x00" + struct.pack("!HH", qtype, 1)


def skip_name(data, offset):
    while True:
        length = data[offset]
        if length == 0:
            return offset + 1
        if length & 0xC0 == 0xC0:
            return offset + 2
        offset += length + 1


def parse(data):
    qd, an, _, _ = struct.unpack("!HHHH", data[4:12])
    offset = 12
    for _ in range(qd):
        offset = skip_name(data, offset) + 4
    answers = []
    for _ in range(an):
        offset = skip_name(data, offset)
        rtype, _, ttl, rdlen = struct.unpack("!HHIH", data[offset:offset + 10])
        offset += 10
        rdata = data[offset:offset + rdlen]
        offset += rdlen
        answers.append((rtype, ttl, rdata))
    return answers


def query(host, port, name, qtype, timeout=8):
    sock = socket.socket(socket.AF_INET6, socket.SOCK_DGRAM)
    sock.settimeout(timeout)
    sock.sendto(build(name, qtype), (host, port, 0, 0))
    data, _ = sock.recvfrom(4096)
    return data


def main():
    host, port, name = sys.argv[1], int(sys.argv[2]), sys.argv[3]
    qtype = int(sys.argv[4]) if len(sys.argv) > 4 else 28
    answers = parse(query(host, port, name, qtype))
    print("query %s (type %d) @ [%s]:%d -> %d answer(s)" % (name, qtype, host, port, len(answers)))
    expected = bytes(15) + b"\x01"
    ok = False
    for rtype, ttl, rdata in answers:
        print("  type=%d ttl=%d rdata=%s" % (rtype, ttl, rdata.hex()))
        if rtype == 28 and rdata == expected:
            ok = True
    print("RESULT", "PASS" if ok else "FAIL")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
