#!/usr/bin/env python3
"""Sends one DNS query over UDP with the DO bit and prints the result as "RCODE ad=0|1".

Usage: dns-query.py <server> <name> <type> [class]   (type A or TXT, class IN or CH)
"""
import secrets
import socket
import struct
import sys

TYPES = {"A": 1, "TXT": 16}
CLASSES = {"IN": 1, "CH": 3}
RCODES = {0: "NOERROR", 1: "FORMERR", 2: "SERVFAIL", 3: "NXDOMAIN", 4: "NOTIMP", 5: "REFUSED"}


def query(server: str, name: str, qtype: str, qclass: str) -> str:
    qid = secrets.randbelow(65536)
    # RD set; one question and one OPT record that sets DO and a 1232-byte buffer
    header = struct.pack("!HHHHHH", qid, 0x0100, 1, 0, 0, 1)
    qname = b"".join(bytes([len(p)]) + p.encode("ascii") for p in name.rstrip(".").split(".")) + b"\0"
    question = qname + struct.pack("!HH", TYPES[qtype], CLASSES[qclass])
    opt = b"\0" + struct.pack("!HHIH", 41, 1232, 0x8000, 0)
    packet = header + question + opt
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        sock.settimeout(5)
        for _ in range(6):
            sock.sendto(packet, (server, 53))
            try:
                data, _ = sock.recvfrom(4096)
            except socket.timeout:
                continue
            rid, flags = struct.unpack("!HH", data[:4])
            if rid != qid:
                continue
            rcode = RCODES.get(flags & 0xF, str(flags & 0xF))
            return f"{rcode} ad={1 if flags & 0x20 else 0}"
    return "TIMEOUT ad=0"


if __name__ == "__main__":
    if len(sys.argv) not in (4, 5):
        sys.exit(__doc__)
    print(query(sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4] if len(sys.argv) == 5 else "IN"))
