#!/usr/bin/env python3
"""Sends one DNS query with the DO bit and prints "RCODE ad=0|1".

Usage: dns-query.py <server|https-url> <name> <type> [class]   (type A or TXT, class IN or CH)
"""
import secrets
import socket
import struct
import subprocess
import sys

TYPES = {"A": 1, "TXT": 16}
CLASSES = {"IN": 1, "CH": 3}
RCODES = {0: "NOERROR", 1: "FORMERR", 2: "SERVFAIL", 3: "NXDOMAIN", 4: "NOTIMP", 5: "REFUSED"}


def build(qid: int, name: str, qtype: str, qclass: str) -> bytes:
    # RD set; one question and one OPT record that sets DO and a 1232-byte buffer
    header = struct.pack("!HHHHHH", qid, 0x0100, 1, 0, 0, 1)
    qname = b"".join(bytes([len(p)]) + p.encode("ascii") for p in name.rstrip(".").split(".")) + b"\0"
    question = qname + struct.pack("!HH", TYPES[qtype], CLASSES[qclass])
    opt = b"\0" + struct.pack("!HHIH", 41, 1232, 0x8000, 0)
    return header + question + opt


def result(data: bytes, qid: int) -> str | None:
    if len(data) < 12:
        return None
    rid, flags = struct.unpack("!HH", data[:4])
    if rid != qid:
        return None
    rcode = RCODES.get(flags & 0xF, str(flags & 0xF))
    return f"{rcode} ad={1 if flags & 0x20 else 0}"


def udp(server: str, packet: bytes, qid: int) -> str:
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        sock.settimeout(5)
        for _ in range(6):
            sock.sendto(packet, (server, 53))
            try:
                data, _ = sock.recvfrom(4096)
            except socket.timeout:
                continue
            got = result(data, qid)
            if got:
                return got
    return "TIMEOUT ad=0"


def doh(url: str, packet: bytes, qid: int) -> str:
    # Unbound serves DoH over HTTP/2 only, so curl sends the RFC 8484 POST; the test certificate
    # is self-signed
    for _ in range(6):
        out = subprocess.run(
            ["curl", "-sS", "--insecure", "--http2", "--max-time", "5",
             "-H", "content-type: application/dns-message", "-H", "accept: application/dns-message",
             "--data-binary", "@-", url],
            input=packet, capture_output=True, check=False)
        got = result(out.stdout, qid) if out.returncode == 0 else None
        if got:
            return got
    return "TIMEOUT ad=0"


if __name__ == "__main__":
    if len(sys.argv) not in (4, 5):
        sys.exit(__doc__)
    server, name, qtype = sys.argv[1:4]
    qclass = sys.argv[4] if len(sys.argv) == 5 else "IN"
    https = server.startswith("https://")
    # RFC 8484 asks DoH clients for ID 0
    qid = 0 if https else secrets.randbelow(65536)
    packet = build(qid, name, qtype, qclass)
    print(doh(server, packet, qid) if https else udp(server, packet, qid))
