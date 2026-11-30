#!/usr/bin/env python3
"""Loopback-only SIP registrar for simulator qualification; no real accounts."""
import hashlib
import re
import socket

REALM = "qualification.local"
NONCE = "linphone-simulator-qualification"
USER = "qualification"
PASSWORD = "local-test-only"

def md5(s):
    return hashlib.md5(s.encode()).hexdigest()

with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
    sock.bind(("127.0.0.1", 15060))
    print("SIP registrar ready on 127.0.0.1:15060", flush=True)
    while True:
        packet, peer = sock.recvfrom(65535)
        lines = packet.decode("utf-8", errors="replace").split("\r\n")
        if not lines[0].startswith("REGISTER "):
            continue
        headers = {}
        for line in lines[1:]:
            if ":" in line:
                key, value = line.split(":", 1)
                headers.setdefault(key.lower().strip(), []).append(value.strip())
        def first(key):
            return headers.get(key, [""])[0]
        if not all(first(k) for k in ("via", "from", "to", "call-id", "cseq")):
            continue
        auth = first("authorization")
        fields = {}
        for match in re.finditer(r'(\w+)\s*=\s*(?:"([^"]*)"|([^,\s]+))', auth):
            fields[match[1].lower()] = match[2] if match[2] is not None else match[3]
        valid = False
        if fields.get("username") == USER and fields.get("realm") == REALM and fields.get("nonce") == NONCE:
            ha1 = md5(f"{USER}:{REALM}:{PASSWORD}")
            ha2 = md5("REGISTER:" + fields.get("uri", ""))
            if fields.get("qop"):
                expected = md5(f'{ha1}:{NONCE}:{fields.get("nc","")}:{fields.get("cnonce","")}:{fields["qop"]}:{ha2}')
            else:
                expected = md5(f"{ha1}:{NONCE}:{ha2}")
            valid = expected == fields.get("response")
        status = "200 OK" if valid else "401 Unauthorized"
        to = first("to")
        if ";tag=" not in to:
            to += ";tag=qualification"
        response = [f"SIP/2.0 {status}"]
        response += ["Via: " + via for via in headers["via"]]
        response += ["From: " + first("from"), "To: " + to,
                     "Call-ID: " + first("call-id"), "CSeq: " + first("cseq")]
        if valid:
            response += ["Contact: " + x for x in headers.get("contact", [])]
            response += ["Expires: " + (first("expires") or "3600")]
        else:
            response += [f'WWW-Authenticate: Digest realm="{REALM}", nonce="{NONCE}", algorithm=MD5, qop="auth"']
        response += ["Content-Length: 0", "", ""]
        sock.sendto("\r\n".join(response).encode(), peer)
        print(f"REGISTER -> {status}", flush=True)
