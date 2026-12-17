"""fscrypt (policy version 2) as Linux does it, for make-images.py: the
key derivation (HKDF-SHA512 from hashlib and hmac), AES-XTS for file
contents and AES-CTS-CBC for names. AES itself is not in Python's
standard library: it comes from the openssl command (its ECB and CBC
modes; XTS and the stealing are put together here)."""

import hashlib
import hmac
import subprocess

CONTEXT_KEY_IDENTIFIER = 1
CONTEXT_PER_FILE_KEY = 2


def aes(key, data, mode="ecb", iv=None, decrypt=False):
    command = ["openssl", "enc", f"-aes-{len(key) * 8}-{mode}", "-nopad", "-K", key.hex()]
    if iv is not None:
        command += ["-iv", iv.hex()]
    if decrypt:
        command.append("-d")
    return subprocess.run(command, input=bytes(data), capture_output=True, check=True).stdout


def xor(first, second):
    return bytes(a ^ b for a, b in zip(first, second))


def xts_tweaks(tweak_key, tweak, count):
    value = int.from_bytes(aes(tweak_key, tweak), "little")
    tweaks = []
    for _ in range(count):
        tweaks.append(value.to_bytes(16, "little"))
        value <<= 1
        if value >> 128:
            value = (value & ((1 << 128) - 1)) ^ 0x87
    return b"".join(tweaks)


def xts(key, tweak, data, decrypt=False):
    """AES-XTS of whole 16-byte blocks (KEY: data key then tweak key)."""
    assert len(data) % 16 == 0 and data
    half = len(key) // 2
    tweaks = xts_tweaks(key[half:], tweak, len(data) // 16)
    return xor(aes(key[:half], xor(data, tweaks), decrypt=decrypt), tweaks)


def cts_cbc_encrypt(key, iv, data):
    """CBC with ciphertext stealing, the last two blocks swapped (CS3)."""
    assert len(data) >= 16
    if len(data) == 16:
        return aes(key, data, "cbc", iv)
    tail = len(data) % 16 or 16
    padded = bytes(data) + bytes(-len(data) % 16)
    cipher = aes(key, padded, "cbc", iv)
    lead = cipher[:-32]
    return lead + cipher[-16:] + cipher[-32:-16][:tail]


def hkdf_extract(material):
    return hmac.new(bytes(64), material, hashlib.sha512).digest()


def hkdf_expand(prk, info, length):
    output, block, counter = b"", b"", 1
    while len(output) < length:
        block = hmac.new(prk, block + info + bytes([counter]), hashlib.sha512).digest()
        output += block
        counter += 1
    return output[:length]


def fscrypt_expand(prk, context, info, length):
    return hkdf_expand(prk, b"fscrypt\0" + bytes([context]) + info, length)


def key_identifier(master_key):
    return fscrypt_expand(hkdf_extract(master_key), CONTEXT_KEY_IDENTIFIER, b"", 16)


def file_keys(master_key, nonce):
    """The contents key (AES-256-XTS, 64 bytes) and the names key
    (AES-256-CTS, its first 32 bytes) of a file or folder."""
    key = fscrypt_expand(hkdf_extract(master_key), CONTEXT_PER_FILE_KEY, nonce, 64)
    return key, key[:32]


def padded_name(name, padding=32):
    length = max(len(name), 16)
    length = min((length + padding - 1) // padding * padding, 255)
    return name + bytes(length - len(name))


def encrypt_name(name_key, name, padding=32):
    return cts_cbc_encrypt(name_key, bytes(16), padded_name(name, padding))


def encrypt_block(contents_key, number, data):
    return xts(contents_key, number.to_bytes(16, "little"), data)


def context(master_key, nonce, padding_flags=3):
    """The 40-byte encryption context (version 2, AES-256-XTS, AES-256-CTS)."""
    return bytes([2, 1, 4, padding_flags, 0, 0, 0, 0]) + key_identifier(master_key) + nonce
