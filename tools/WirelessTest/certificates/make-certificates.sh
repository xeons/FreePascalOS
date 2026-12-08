#!/usr/bin/env bash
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

#
# Makes the test certificates of WPA2/WPA3-Enterprise: the host test
# (make wireless-test) and wifisim's EAP server in QEMU. The keys are
# published here on purpose; nothing should trust these outside the
# tests. Needs OpenSSL 3.4 or later (-not_before, -not_after). Run from
# this directory; it overwrites every file.
#
#   ca            P-256 root, "FreePascalOS Wi-Fi Test CA"
#   radius        P-256 authentication server, DNS radius.example.test
#   alice         P-256 client certificate (EAP-TLS), CN alice@example.test
#   other-ca      a root nobody trusts, and impostor (radius.example.test)
#                 under it
#
set -euo pipefail
cd "$(dirname "$0")"

not_before=20260101000000Z
not_after=21251231235959Z

make_key() {
    openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:prime256v1 -out "$1.key"
}

# make_certificate NAME SUBJECT ISSUER EXTENSIONS... (issuer "self")
make_certificate() {
    local name="$1" subject="$2" issuer="$3"
    shift 3
    local extensions_file
    extensions_file=$(mktemp)
    printf '%s\n' "$@" > "$extensions_file"
    openssl req -new -key "$name.key" -subj "$subject" -out "$name.csr"
    if [[ "$issuer" == self ]]; then
        openssl x509 -req -in "$name.csr" -key "$name.key" -sha256 \
            -not_before "$not_before" -not_after "$not_after" \
            -extfile "$extensions_file" -set_serial "0x$(openssl rand -hex 8)" -out "$name.pem"
    else
        openssl x509 -req -in "$name.csr" -CA "$issuer.pem" -CAkey "$issuer.key" -sha256 \
            -not_before "$not_before" -not_after "$not_after" \
            -extfile "$extensions_file" -set_serial "0x$(openssl rand -hex 8)" -out "$name.pem"
    fi
    rm -f "$name.csr" "$extensions_file"
}

make_key ca
make_certificate ca "/O=FreePascalOS/CN=FreePascalOS Wi-Fi Test CA" self \
    "basicConstraints=critical,CA:TRUE" "keyUsage=critical,keyCertSign,cRLSign" "subjectKeyIdentifier=hash"

make_key radius
make_certificate radius "/O=FreePascalOS/CN=radius.example.test" ca \
    "basicConstraints=critical,CA:FALSE" "keyUsage=critical,digitalSignature" \
    "extendedKeyUsage=serverAuth" "subjectAltName=DNS:radius.example.test"

make_key alice
make_certificate alice "/O=FreePascalOS/CN=alice@example.test" ca \
    "basicConstraints=critical,CA:FALSE" "keyUsage=critical,digitalSignature" \
    "extendedKeyUsage=clientAuth" "subjectAltName=email:alice@example.test"

make_key other-ca
make_certificate other-ca "/O=Nobody/CN=Untrusted Wi-Fi CA" self \
    "basicConstraints=critical,CA:TRUE" "keyUsage=critical,keyCertSign"
make_key impostor
make_certificate impostor "/O=Nobody/CN=radius.example.test" other-ca \
    "basicConstraints=critical,CA:FALSE" "keyUsage=critical,digitalSignature" \
    "extendedKeyUsage=serverAuth" "subjectAltName=DNS:radius.example.test"
rm -f ./*.srl
