#!/usr/bin/env python3
#
# FreePascalOS
# Copyright (C) 2026 Brandon Scott
#
# This program is free software: you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with this program.  If not, see <https://www.gnu.org/licenses/>.

"""Seeds for LibraryFuzz's protocols target (Fuzz.Protocols): each file
is a selector byte and a parser's input.

    make-protocol-seeds.py <output-directory> [tls-fixture-directory]

The TLS messages come from RFC 8448 (tools/TlsTest/TlsTest.Rfc8448.inc),
certificates and keys from the TLS test's fixtures, HPACK and QPACK
blocks from RFC 7541 and RFC 9204's examples, and the rest is written
here. SSH keys are made with ssh-keygen when the host has it."""

import base64
import os
import re
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))


def write(directory, name, selector, data):
    with open(os.path.join(directory, name + ".seed"), "wb") as handle:
        handle.write(bytes([selector]) + data)


def rfc8448_messages():
    path = os.path.join(HERE, "..", "TlsTest", "TlsTest.Rfc8448.inc")
    text = open(path).read()
    messages = {}
    for name, body in re.findall(r"(\w+): PChar =\s*((?:'[0-9a-f]*'\s*\+?\s*)+);", text):
        messages[name] = bytes.fromhex("".join(re.findall(r"'([0-9a-f]*)'", body)))
    return messages


def pem_blocks(text):
    for match in re.finditer(r"-----BEGIN ([A-Z ]+)-----(.*?)-----END \1-----", text, re.S):
        yield match.group(1), base64.b64decode("".join(match.group(2).split()))


def quic_varint(value):
    if value < 0x40:
        return bytes([value])
    if value < 0x4000:
        return (0x4000 | value).to_bytes(2, "big")
    if value < 0x40000000:
        return (0x80000000 | value).to_bytes(4, "big")
    return (0xC000000000000000 | value).to_bytes(8, "big")


def main():
    output = sys.argv[1]
    fixtures = sys.argv[2] if len(sys.argv) > 2 else None
    os.makedirs(output, exist_ok=True)

    messages = rfc8448_messages()
    write(output, "server-hello", 1, messages["ServerHelloMessage"][4:])
    write(output, "encrypted-extensions", 2, messages["EncryptedExtensionsMessage"][4:])
    write(output, "certificate", 3, messages["CertificateMessage"][4:])
    write(output, "certificate-verify", 3, messages["CertificateVerifyMessage"][4:])

    if fixtures and os.path.isdir(fixtures):
        for name in sorted(os.listdir(fixtures)):
            if not name.endswith((".pem", ".key")):
                continue
            text = open(os.path.join(fixtures, name), errors="replace").read()
            write(output, "pem-" + name, 12, text.encode())
            for index, (_, der) in enumerate(pem_blocks(text)):
                write(output, "der-%s-%d" % (name, index), 0, der)

    # RFC 7541 C.3 and C.4: requests without and with Huffman coding.
    write(output, "hpack-plain", 4, bytes.fromhex(
        "828684410f7777772e6578616d706c652e636f6d"))
    write(output, "hpack-huffman", 4, bytes.fromhex(
        "828684418cf1e3c2e5f23a6ba0ab90f4ff"))
    write(output, "hpack-response", 4, bytes.fromhex(
        "4882640258859aec3a4a4498d2ff6e919d29ad171863c78f0b97c8e9ae82ae43d3"))
    # RFC 9204 B.2: an encoder stream (capacity, two inserts) and a section.
    encoder = bytes.fromhex("3fbd01") + bytes.fromhex("c00f7777772e6578616d706c652e636f6dc10c2f73616d706c652f70617468")
    write(output, "qpack", 5, bytes([len(encoder) + 1]) + encoder + bytes.fromhex("0381 10 11".replace(" ", "")))
    write(output, "qpack-static", 5, bytes([0]) + bytes.fromhex("0000d1d7508b089d5c0b8170dc780f03"))

    frames = b"\x01"  # PING
    frames += b"\x02" + quic_varint(10) + quic_varint(0) + quic_varint(1) + quic_varint(3)  # ACK
    frames += b"\x06" + quic_varint(0) + quic_varint(5) + b"hello"  # CRYPTO
    frames += b"\x0f" + quic_varint(4) + quic_varint(8) + quic_varint(3) + b"abc"  # STREAM
    frames += b"\x18" + quic_varint(1) + quic_varint(0) + bytes([8]) + b"\x11" * 8 + b"\x22" * 16  # NEW_CONNECTION_ID
    frames += b"\x1c" + quic_varint(0x0a) + quic_varint(0) + quic_varint(4) + b"oops"  # CONNECTION_CLOSE
    write(output, "quic-frames", 6, frames)
    parameters = b""
    for identifier, value in ((0x04, 1 << 20), (0x05, 1 << 18), (0x08, 100), (0x01, 30000), (0x03, 1452)):
        encoded = quic_varint(value)
        parameters += quic_varint(identifier) + quic_varint(len(encoded)) + encoded
    parameters += quic_varint(0x00) + quic_varint(8) + b"\x33" * 8
    write(output, "quic-parameters", 6, parameters)
    long_header = bytes([0xc3]) + b"\x00\x00\x00\x01" + bytes([8]) + b"\x44" * 8 + bytes([8]) + b"\x55" * 8
    long_header += quic_varint(0) + quic_varint(20) + b"\x00" * 20
    write(output, "quic-initial", 6, long_header)

    write(output, "http1-chunked", 7, b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nTransfer-Encoding: chunked\r\n"
          b"Set-Cookie: a=b; Path=/\r\n\r\n5\r\nhello\r\n6;ext=1\r\n world\r\n0\r\nTrailer: x\r\n\r\n")
    write(output, "http1-length", 7, b"HTTP/1.0 301 Moved\r\nLocation: /x\r\nContent-Length: 3\r\n\r\nabc")

    websocket = bytes([0x81, 5]) + b"hello" + bytes([0x01, 3]) + b"abc" + bytes([0x80, 2]) + b"de"
    websocket += bytes([0x89, 0]) + bytes([0x82, 126]) + (130).to_bytes(2, "big") + b"x" * 130
    websocket += bytes([0x88, 4]) + (1000).to_bytes(2, "big") + b"ok"
    write(output, "websocket", 8, websocket)

    http3 = quic_varint(0x04) + quic_varint(4) + quic_varint(0x06) + quic_varint(100)  # SETTINGS
    http3 += quic_varint(0x01) + quic_varint(3) + b"\x00\x00\xd1"  # HEADERS
    http3 += quic_varint(0x00) + quic_varint(5) + b"hello"  # DATA
    write(output, "http3", 9, http3)

    for url in ("https://example.com/a/b?c=d#e", "../x/./y?z", "http://[::1]:80/", "file:///C:/dir/file",
                "https://xn--n3h.example/%E2%98%83", "//host/path", "data:text/plain,hi",
                "http://1.2.3.4.5/", "https://user@h\u00e9llo.com/\u00fc"):
        write(output, "url-%d" % abs(hash(url) % 100000), 11, url.encode())

    try:
        with tempfile.TemporaryDirectory() as scratch:
            for kind in ("ed25519", "ecdsa", "rsa"):
                key = os.path.join(scratch, kind)
                arguments = ["ssh-keygen", "-q", "-t", kind, "-N", "", "-f", key]
                if kind == "rsa":
                    arguments += ["-b", "1024"]
                subprocess.run(arguments, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                public = open(key + ".pub").read().split()
                write(output, "ssh-public-" + kind, 10, base64.b64decode(public[1]))
                write(output, "ssh-private-" + kind, 10, open(key, "rb").read())
            subprocess.run(["ssh-keygen", "-q", "-s", os.path.join(scratch, "ed25519"), "-I", "id", "-n", "user",
                            os.path.join(scratch, "ecdsa.pub")], check=True,
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            certificate = open(os.path.join(scratch, "ecdsa-cert.pub")).read().split()
            write(output, "ssh-certificate", 10, base64.b64decode(certificate[1]))
    except (OSError, subprocess.CalledProcessError):
        pass


if __name__ == "__main__":
    main()
