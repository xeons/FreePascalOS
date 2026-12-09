#!/usr/bin/env python3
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

"""
An independent model of SAE (IEEE 802.11-2020 12.4) in Python's own
integers, to make test vectors for groups 20 and 21 (P-384, P-521) and
SAE-EXT-KEY, which Annex J does not give: the Pascal code
(userland/lib/wireless/Wpa.Sae.pas) must agree. The model checks itself
first against Annex J.10 (group 19), then prints Pascal constants for
WirelessTest.Sae.pas.

    make-sae-vectors.py > /dev/null     (exits non-zero if J.10 fails)
"""
import hashlib
import hmac
import sys

CURVES = {
    19: dict(
        p=0xffffffff00000001000000000000000000000000ffffffffffffffffffffffff,
        n=0xffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551,
        b=0x5ac635d8aa3a93e7b3ebbd55769886bc651d06b0cc53b0f63bce3c3e27d2604b, z=-10),
    20: dict(
        p=int('fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffe'
              'ffffffff0000000000000000ffffffff', 16),
        n=int('ffffffffffffffffffffffffffffffffffffffffffffffffc7634d81f4372ddf'
              '581a0db248b0a77aecec196accc52973', 16),
        b=int('b3312fa7e23ee7e4988e056be3f82d19181d9c6efe8141120314088f5013875a'
              'c656398d8a2ed19d2a85c8edd3ec2aef', 16), z=-12),
    21: dict(
        p=2 ** 521 - 1,
        n=int('01ff' + 'fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffa'
              '51868783bf2f966b7fcc0148f709a5d03bb5c9b8899c47aebb6fb71e91386409', 16),
        b=int('0051' + '953eb9618e1c9a1f929a21a0b68540eea2da725b99b315f3b8b489918ef109e1'
              '56193951ec7e937b1652c0bd3bb1bf073573df883d2c34f1ef451fd46b503f00', 16), z=-4),
}


class Curve:
    def __init__(self, group):
        c = CURVES[group]
        self.group, self.p, self.n, self.b, self.z = group, c['p'], c['n'], c['b'], c['z']
        self.a = self.p - 3
        self.length = (self.p.bit_length() + 7) // 8
        self.bits = self.p.bit_length()

    def add(self, P, Q):
        if P is None:
            return Q
        if Q is None:
            return P
        p = self.p
        if P[0] == Q[0]:
            if (P[1] + Q[1]) % p == 0:
                return None
            slope = (3 * P[0] * P[0] + self.a) * pow(2 * P[1], -1, p) % p
        else:
            slope = (Q[1] - P[1]) * pow(Q[0] - P[0], -1, p) % p
        x = (slope * slope - P[0] - Q[0]) % p
        return (x, (slope * (P[0] - x) - P[1]) % p)

    def mul(self, k, P):
        R = None
        while k:
            if k & 1:
                R = self.add(R, P)
            P = self.add(P, P)
            k >>= 1
        return R

    def rhs(self, x):
        return (x ** 3 + self.a * x + self.b) % self.p

    def is_square(self, v):
        return v == 0 or pow(v, (self.p - 1) // 2, self.p) == 1

    def sqrt(self, v):
        return pow(v, (self.p + 1) // 4, self.p)

    def to_bytes(self, v):
        return v.to_bytes(self.length, 'big')


def hash_of(length):
    return {32: hashlib.sha256, 48: hashlib.sha384, 64: hashlib.sha512}[length]


def kdf(hash_length, key, label, context, bits):
    out = b''
    counter = 1
    while len(out) * 8 < bits:
        out += hmac.new(key, counter.to_bytes(2, 'little') + label.encode() + context + bits.to_bytes(2, 'little'),
                        hash_of(hash_length)).digest()
        counter += 1
    out = bytearray(out[:(bits + 7) // 8])
    if bits % 8:
        out[-1] &= (0xff << (8 - bits % 8)) & 0xff
    return bytes(out)


def hkdf_extract(hash_length, salt, key):
    return hmac.new(salt, key, hash_of(hash_length)).digest()


def hkdf_expand(hash_length, prk, info, length):
    out, block, counter = b'', b'', 1
    while len(out) < length:
        block = hmac.new(prk, block + info + bytes([counter]), hash_of(hash_length)).digest()
        out += block
        counter += 1
    return out[:length]


def ordered(a, b):
    return (a + b) if a > b else (b + a)


def prime_hash(curve):
    return 32 if curve.length <= 32 else 48 if curve.length <= 48 else 64


def hunting_and_pecking(curve, a1, a2, password):
    found = None
    for counter in range(1, 41):
        seed = hmac.new(ordered(a1, a2), password + bytes([counter]), hashlib.sha256).digest()
        value = kdf(32, seed, 'SAE Hunting and Pecking', curve.to_bytes(curve.p), curve.bits)
        x = int.from_bytes(value, 'big')
        if curve.bits % 8:
            x >>= 8 - curve.bits % 8
        if found is None and x < curve.p and curve.is_square(curve.rhs(x)):
            found = (x, seed[31] & 1)
    x, odd = found
    y = curve.sqrt(curve.rhs(x))
    if (y & 1) != odd:
        y = curve.p - y
    return (x, y)


def sswu(curve, u):
    p, a, b, z = curve.p, curve.a, curve.b, curve.z % curve.p
    t1 = z * u * u % p
    m = (t1 * t1 + t1) % p
    t = pow(m, p - 2, p)
    if m == 0:
        x1 = b * pow(z * a, p - 2, p) % p
    else:
        x1 = (-b) * pow(a, p - 2, p) * (1 + t) % p
    x2 = t1 * x1 % p
    if curve.is_square(curve.rhs(x1)):
        x, v = x1, curve.rhs(x1)
    else:
        x, v = x2, curve.rhs(x2)
    y = curve.sqrt(v)
    if (u & 1) != (y & 1):
        y = p - y
    return (x, y)


def derive_pt(curve, ssid, password, identifier=b''):
    h = prime_hash(curve)
    seed = hkdf_extract(h, ssid, password + identifier)
    length = curve.length + (curve.length + 1) // 2
    u1 = int.from_bytes(hkdf_expand(h, seed, b'SAE Hash to Element u1 P1', length), 'big') % curve.p
    u2 = int.from_bytes(hkdf_expand(h, seed, b'SAE Hash to Element u2 P2', length), 'big') % curve.p
    return curve.add(sswu(curve, u1), sswu(curve, u2))


def pwe_from_pt(curve, pt, a1, a2):
    h = prime_hash(curve)
    value = int.from_bytes(hkdf_extract(h, bytes(h), ordered(a1, a2)), 'big')
    return curve.mul(value % (curve.n - 1) + 1, pt)


def commit(curve, pwe, rand, mask):
    scalar = (rand + mask) % curve.n
    element = curve.mul(mask, pwe)
    element = (element[0], curve.p - element[1])
    return scalar, element


def keys(curve, pwe, rand, own, peer, h2e, extended):
    k = curve.mul(rand, curve.add(curve.mul(peer[0], pwe), peer[1]))[0]
    h = prime_hash(curve) if h2e else 32
    pmk_length = h if extended else 32
    keyseed = hkdf_extract(h, bytes(h), curve.to_bytes(k))
    value = ((own[0] + peer[0]) % curve.n).to_bytes((curve.n.bit_length() + 7) // 8, 'big')
    material = kdf(h, keyseed, 'SAE KCK and PMK', value, 8 * (h + pmk_length))
    return material[:h], material[h:h + pmk_length], value[:16]


def commit_bytes(curve, scalar, element):
    return curve.group.to_bytes(2, 'little') + curve.to_bytes(scalar) + curve.to_bytes(element[0]) + \
        curve.to_bytes(element[1])


def check_annex_j10():
    curve = Curve(19)
    a1, a2 = bytes.fromhex('4d3f2fffe387'), bytes.fromhex('a5d8aa958e3c')
    pwe = hunting_and_pecking(curve, a1, a2, b'mekmitasdigoat')
    rand = int('992465fd3daa3c60aa6565b7f62a2a7f2e12dd12f198faf4fbed89d7ff1ace94', 16)
    mask = int('9507a90f777a044d6a0830b91ea3d5dd70bece44e1acffb86983b5e1bf9fb322', 16)
    scalar, element = commit(curve, pwe, rand, mask)
    expected = ('13002e2c0f0db52440ad146d967114ce005ce1eab0aa2c2e5c2871b774f6c2575c65d5ad9e'
                '00829707aa36ba8b859738fc961d08243505f47c035376d7ac4bc8d7b95083bf43827d0fc31ed778dd3671fd21a46d1091d64b6f9a1e1272'
                '621325dbe1')
    ok = commit_bytes(curve, scalar, element).hex() == expected
    pt = derive_pt(curve, b'byteme', b'mekmitasdigoat', b'psk4internet')
    pwe2 = pwe_from_pt(curve, pt, bytes.fromhex('00095b66ec1e'), bytes.fromhex('000b6bd90246'))
    ok = ok and curve.to_bytes(pwe2[0]).hex() == 'c93049b9e64000f848201649e999f2b5c22dea69b5632c9df4d633b8aa1f6c1e'
    return ok


def vectors(group, h2e, extended):
    curve = Curve(group)
    station, access_point = bytes.fromhex('020000000100'), bytes.fromhex('020000000010')
    if h2e:
        pt = derive_pt(curve, b'home', b'correct horse')
        pwe = pwe_from_pt(curve, pt, station, access_point)
    else:
        pwe = hunting_and_pecking(curve, station, access_point, b'correct horse')
    order_length = (curve.n.bit_length() + 7) // 8
    rand = int.from_bytes(hashlib.sha512(b'rand%d' % group).digest() * 2, 'big') % curve.n
    mask = int.from_bytes(hashlib.sha512(b'mask%d' % group).digest() * 2, 'big') % curve.n
    peer_rand = int.from_bytes(hashlib.sha512(b'peer rand%d' % group).digest() * 2, 'big') % curve.n
    peer_mask = int.from_bytes(hashlib.sha512(b'peer mask%d' % group).digest() * 2, 'big') % curve.n
    own = commit(curve, pwe, rand, mask)
    peer = commit(curve, pwe, peer_rand, peer_mask)
    kck, pmk, pmkid = keys(curve, pwe, rand, own, peer, h2e, extended)
    return dict(rand=rand.to_bytes(order_length, 'big').hex(), mask=mask.to_bytes(order_length, 'big').hex(),
                commit=commit_bytes(curve, *own).hex(), peer=commit_bytes(curve, *peer).hex(),
                pwe=(curve.to_bytes(pwe[0]) + curve.to_bytes(pwe[1])).hex(), kck=kck.hex(), pmk=pmk.hex(),
                pmkid=pmkid.hex())


def pascal_string(text):
    parts = [text[i:i + 96] for i in range(0, len(text), 96)]
    return " +\n    ".join("'%s'" % part for part in parts)


if not check_annex_j10():
    print('the model does not match IEEE 802.11-2020 Annex J.10', file=sys.stderr)
    sys.exit(1)
for group, h2e, extended in ((20, False, False), (20, True, False), (21, False, False), (21, True, False),
                             (20, True, True), (21, True, True)):
    v = vectors(group, h2e, extended)
    name = 'Group%d%s%s' % (group, 'H2e' if h2e else 'Hnp', 'Ext' if extended else '')
    for key in ('rand', 'mask', 'commit', 'peer', 'pwe', 'kck', 'pmk', 'pmkid'):
        print('  %s%s =\n    %s;' % (name, key.capitalize(), pascal_string(v[key])))
