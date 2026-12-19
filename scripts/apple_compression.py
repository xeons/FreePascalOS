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

"""Files compressed the way the Mac compresses them (decmpfs), for the
HFS+ and APFS test image tools: the com.apple.decmpfs attribute and,
for the kinds that keep their data there, the resource fork.

    zlib-inline, zlib-rsrc      zlib (Python's zlib)
    lzvn-inline, lzvn-rsrc      LZVN, from the small greedy encoder here
    lzfse-rsrc                  LZFSE: LZVN blocks in an LZFSE stream,
                                or for LZFSE_SAMPLE_TEXT the stream the
                                reference encoder made of it (finite
                                state entropy coded, bvx2)
    raw-inline, raw-rsrc        stored

The LZVN encoder only uses literals, matches with a 16-bit distance and
match extensions, which every LZVN decoder reads.
"""

import base64
import struct
import zlib

CHUNK = 65536
KINDS = {
    "zlib-inline": 3, "zlib-rsrc": 4, "lzvn-inline": 7, "lzvn-rsrc": 8,
    "raw-inline": 9, "raw-rsrc": 10, "lzfse-rsrc": 12,
}


def lzfse_sample_text():
    """The text LZFSE_SAMPLE holds (52885 bytes)."""
    return "".join("Line %d of the LZFSE sample: %s\n" % (i, "abcdefghij"[i % 10] * (i % 7 + 1))
                   for i in range(1500)).encode()


LZFSE_SAMPLE = (
    "YnZ4MpXOAACEAPAEALoLUJAajj3PvxIwrwAAAD8IEAQvgioCAAAioPbwRgB8AiACAMCr8BEAAADfAfAZ4CEAVwsiVQABAIBD"
    "AAAOAQAAAAB4DwAAAIC/4H/4C96D9+A9+Aveg7/gLzgEAICDAwAOAeAAAA4A4B+4v/8D/oHDgz/gD/gHODg4ODiAgwMAAAAA"
    "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAACktYLGlNhdVG7pv8dWvS+fT+aKErOEq/nq7ntEVf3G/lyvasc+"
    "q0AIPQABe8TjjwuQvsjnefq9u/mB5L6JqMJ76qiHNBTn+1+TSiQAAAAAAAAAAAAA4EpAW4YfyKV/jhAjvcw7hcCbyvCrKri6"
    "Bq0ZQiC7Rrgz5EgvAk0j8FIZflUFV9egdYYQyK5/jhAjvcw7hcAbAhXxqi4YuQetGUIgu/45Qoz0Mu8pBF4qw6+q4OoatGYI"
    "gez6zxFipJd5pxB4qQy/qoJr16A1Qwhk1z9HiJFe5p0RVYClPhypC66uQWuGEMiuf44QU3qZdwqBl8rwqyq4UhBCbQYfyJZ/"
    "jhAjvcw7hcBLZfitKri6Bq0ZQiC7/jlCjIwuM+x0AhC14VdVcHUNWjOEQHb95wgx0su8Uwi8VIZfEmQGV/egKMMIZNc/R4iR"
    "XuadQuBNZfhVFVxdg9YMIZBdI9wZcqUXgaYReKkMv6qCq2vQOkMIZNc/R4iRXuadQuANgYp4VReM3IPWKxUiyO8PEmKlF3lP"
    "IfBSGX5VBVfXoDVDCGLZ9XOEWOlF3ikEXirDr6rg2jVozRAC2fXPEWKkl3lnRBVgqA9H6oKra9CaIQSy658jxJBe5p1C4KUy"
    "/KoKrhSEUJPBB7LlnyPESC/zTiHwUhl+qQqurkFrhhDIrn+OECOjywwznQBEbfhVFVxdg9YMIZBd+zlCjPQy7xQCL5XhlwSZ"
    "wcU9KMowAtn1zxFipJd5pxB4URl+VQVX16A1QwhktwJ3hhzpRaBpBF4qw6+q4OoatMoQAtn1zxFipJd5pxB4Q6AiXtQFI/eg"
    "NUMIZNc/R4iRXuY1hcBLZfhVFVxdg9YMIZBd+zlCjPQy7xQCL5XhV1Vw5Rq0ZgiB7PrnCDHSy7wzogow1IcjdcHVNWjNEALZ"
    "9c8RYkgv804h8FIZflUFVwpCqKlPPoJ8/SAhVnqRdwqBl8rwS1VwdQ1a3VOIIL8/SIg9T1dHXk0nAFEbP1UFV9egNUMIZNd+"
    "jhAjvcw7hcBLZfglQWZwcQ+KMoxAdv1zhBjpZd4pBF5Uhl9VwdU1aM0QAtl9/p2hRnoRaBqBl8rwqyq4ugatMoRAdv1zhBjp"
    "Zd4pBN4QqIgXdcHIPWjNEALZ9c8RYqSXeU0h8FIZflUFV9egNUMIZNd+jhAjvcw7hcBLZfhVFVy5Bq0ZQiC7/jlCjPQyr4Co"
    "Agz14UhdcHUNWjOEQHb9c4QY0su8Uwi8VIZfVcGVghBqMvhAtvxzhBjpZd4pBF4qwy9VwdU1aM0QAtn1zxFi2nOZYaYTgKgN"
    "v6qCq2vQmiEEsms/R4iRXuadQuClMvySIDO4uAdFGUYgu/45Qoz0Mu8UAi8qw6+q4OoatGYIgewm/s5QI70INI3AS2X4VRVc"
    "XYNWjClEkN8fJMRKL/JOIfAWJqriVyqCk3vYmCEEsuufI8RIL/OaQuClMvyqCq6uQWuGEMiu/RwhRnqZdwqBl8rwqyq4cg1a"
    "M4RAdv1zhBjpZV7eUAUY6sORuuDqGrRmCIHs+ucIMaSXeacQeKkMv6qCKwUh1GTwgWz55wgx0su8Uwi8VIZfqoKra9CaIQSy"
    "658jxJzmMsNMJwBRG35VBVfXoDVDCGTXfo4QI73MO4XAS2X4nV82+LgGRRlGILv+OUKM9DLvFAIvKsOvquDqGrRmCIHsDv3O"
    "UCO9CDSNwEtl+FUVXF2DVhlCILv+OUKM9DLvFAIv91TiR1Uwcg9aM4RAdv1zhBjpZV5TCLxUhl9VwdU1aM0QAtm1nyPESC/z"
    "TiHwUhl+VQVXrkFrhhDIrn+OECO9zGsXqgBDfThSF1xdg1aVFCLI7w8SYkkv8k4h8FIZflUF15EkMvQqAxDIUn+OECO9zDuF"
    "wEtl+KUquLoGrRJCILv+OUJMWC4zzHQCELXhV1VwdQ1aF4RAdu3nCDHSy7xTCLxUht/WZYOPa1BEYASy658jxEgv804h8KIy"
    "/KoKrq5Ba/8IZLXfdoYa6UWgaQReKsOvquDqGrSyH4Gs+scIMdLLvFMIvJZTiR9Vwcg9aH0fgaz6xwgx0su8phB4qQy/qoKr"
    "a9CKPgJZtR8jxEgv804h8FIZflUFV65Ba/gIZNU/RoiRXuaFCVWAoT4cqQuurkGr9ghk1T9GiCG9zDuFwEtl+FUVXJ+LUDN9"
    "A3myjxFipJd5pxB4qQy/VAVX16CVeQSy6hsjxGzkMsNMJwBNG35VBVfXoLV4BLJqMEaIYV7mZULgZTL8ni0bfFyDIt8TOLCa"
    "YoSo4kXeIgTeIsMvqeD6NGhVA5ZSt2Yy9LTuuwT6RX6AjjYQsUUastaOEFVCjAjzXeD+IH9Zy0gfgQpF8pBRO0JUCTEizHeB"
    "6wf5AzraQMQWaciqHSGqCDEizHeB+4P8AR1tIGILaciqHSGqhBgR5rvAPQhVngjIYAUTG6Qhq3aEqBJiRBjfBe4P8gd0tIGI"
    "Ldgi0qj2BugUYmSI7wL3B/kDOtqAiC3SkFU7QlQJMSLMIJcBSr+JI/DRAiK2SENW7QhRRYgRYb4L3B/kD+ho4xo29og0INae"
    "EBVCjAjzXeD+IH+AjjYQsUUasmpHiCpb25lp5LsA/EV+gI42ELFFGrLUjhBVQowI813g/iB/WctIH4EKRfKQUTtCVAkxIsx3"
    "gesH+QM62kDEFmnIqh0hqggxIsx3gfuD/AEdbSBiC2nIqh2hgyohRob5LvEOQpXbiQEZbWBigzRk1Y4QVUKMCOu7wP1B/oCO"
    "NhCxBVtEGtXeAJ1CjAzxXeD+IH9ARxsQsUUasmpHiCohRoQZ5DJA6TdxBD5aQMQWaciqHSGqCDEizHeB+4P8AR1tXMPGHpEG"
    "xNoTokKIEWG+C9wf5A/Q0QYitkhDVu0IUWVrOzONfBeAv8gP0NEGIrZIQ5baEaJKiBFhvgvcH+QvaxnpI1ChSB4yakeIKiFG"
    "hPkucP0gf0BHG4jYIg1ZtSNEFSFGhPkucH+QP6CjDURsIQ1ZtSNElRAjwnwXuAehyhMBGaxgYoM0ZNWOEFVCjAjju8D9Qf6A"
    "jjYQsQVbRBrV3gCdQowM8V3g/iB/QEcbELFFGrJqR4gqIUaEGeQyQOk3cQQ+WkDEFmnIqh2hjCohRob5LvF+kD+go41r2Dj3"
    "GGlIqj0hKoQYEea7wP1B/gIdbSBiizRk1Y4QVba2M9PIdwH4i/wAHW0gYos0ZKkdIaqEGBHmu8D9Qf6ylpE+AhWK5CGjdoSo"
    "EmJEmO8C1w/yB3S0gYgt0pBVO0JUEWJEmO8C9wf5AzraQMQW0pBVO0JUCTEizHeBexCqPBGQwQomNkhDVu0IUSXEiDC+C9wf"
    "5A/oaAMRW7BFpFHtDdApxMgQ3wXuD/IHdLQBEVukIat2hKgSYkSYQS4DlH4TR+CjBURskYas2hGiihAjwnwXuD/IH9DRxjVs"
    "7BFpQKw9ISqEGBHmu8D9Qf4AHW0gYos0ZNWOEFW2tjPTyHcB+Iv8AB1tIGKLNGSpHSGqhBgR5rvA/UH+spaRPgIViuQho3aE"
    "GqqEGBnmu8T7Qf6AjjYQsZU0ZNWO0EGVECPDfJd4P8gf0NEGIraShqzaEaJKiBFhvgvcg1DliYAMVjCxQRqyakeIKiFGhPFd"
    "4P4gf0BHG4jYgi0ijWpvgE4hRob4LnB/kD+gow2I2CINWbUjRJUQI8IMchmg9Js4Ah8tIGKLNGTVjhBVhBgR5rvA/UH+gI42"
    "rmFjj0gDYu0JUSHEiDDfBe4P8gfoaAMRW6Qhq3aEqLK1nZlGvgvAX+QH6GgDEVukIUvtCFElxIgw3wXuD/KXtYz0EahQJA8Z"
    "tSNElRAjwnwXuH6QP6CjDURskYas2hGiihAjwnwXuD/IH9DRBiK2kIas2hGiSogRYb4L3INQ5YmADFYwsUEasmpHiCohRoTx"
    "XeD+IH9ARxuI2IItIo1qbyCgU4iRIb5LvB/kD+hoAxFbSUNW7QgdVAkxMswgl/mAsd/kCfhoARFbpCGrdoSoMsSIMN8F7g/y"
    "B3S0cQ0be0QaEGtPiAohRoT5LnB/kD9ARxuI2CINWbUjRJWt7cw08l0A/iI/QEcbiNgiDVlqR4gqIUaE+S5wf5C/rGWkj0CF"
    "InnIqB0hqoQYEea7wPWD/AEdbSBiizRk1Y4QVYQYEea7wP1B/oCONhCxhTRk1Y4QVUKMCPNd4B6EKk8EZLCCiQ3SkFU7QlQJ"
    "MSKM7wL3B/kDOtpAxBZsEWlUewN0CjEyxHeB+4P8AR1tQMQWaciqHSGqhBgRZpDLAKXfxBH4aAERW6Qhq3aEqCLEiDDfBe4P"
    "8gd0tHENG3tEGhBrT4gKIUaE+S5wf5A/QEcbiNgiDVm1I0SVre3MNPJdAP4iP0BHG4jYIg1ZakcooEqIkWG+S7wf5C9rGXn6"
    "GKhYIg8ZtSNElRAjwnwXuH+QP6CjDURskYas2hGiihAjwnwXuD/IH9DRBiK2kIas2hGiSogRYb4L3INQ5YmADFYwsUEasmpH"
    "iCohRoTxXeD+IH9ARxuI2IItIo1qb4BOIUaG+C5wf5A/oKMNiNgiDVm1I0SVECPCDHIZoPSbOAIfLSBiizRk1Y4QVYQYEea7"
    "wP1B/oCONq5hY49IA2LtCVEhxIgw3wXuD/IH6GgDEVukIat2hKjas52ZRr4LwF/kB+hoAxFbpCFL7QhRJcSIMN8F7g/yl7WM"
    "9BGoUCQPGbUjRJUQI8J8F7h+kD+gow1EbJGGrNoRoooQI8J8F7g/yB/Q0QYitpCGrNoRokqIEWG+C9yDUOWJgAxWMLFBGrJq"
    "R2iiSoiRYb5LvB/kD+hoAxFbYYso0FjtDdElxMgQ3wXuD/IHdLQFEVukIat2hKgSYkRYPy4DlH4TR+CjBURskYas2hGiihAj"
    "wnwXuD/IH9DRxjVs7BFpQKw9ISqEGBHmu8D9Qf4AHW0gYos0ZNWOEFVmW5FXvgrAX+QH6GgDEVukIUvtCFElxIgw3wXuD/KX"
    "tYz0EahQJA8ZtSNElRAjwnwXuH6QP6CjDURskYas2hGiihAjwnwXuD/IH9DRBiK2kIas2hGiSogRYb4LXGZQ5YmADFYwsUEa"
    "smpHiCohRoTxXeD+IH9ARxuI2IItIo1qb4BOIUaG+C5wf5A/oKMNiNgiDVm1I0SVECPCbnEZoPSbOAIfLSBiizRk1Y4QVYQY"
    "Eea7wP1B/oCONq5hY49IA2LtCR1UCDEyzHeJ94P8AR1tIGIraciqHaGDKrOtHPKYrxLoF/kBOtpAxBZpyFo7QlQJMSLMd4H7"
    "g/xBLSN9BCoUyUNG7QhRJcSIMN8Frh/kD+hoAxFbpCGrdoSoIsSIMN8F7g/yB3S0gYgtpCGrdoSoEmJEmO8C9wcp/wjoYAUR"
    "G6Qhq3aEqBJiRFjfBe4P8gd0tIGILdgi0qj2BugUYmSI7wL3B/kDOtqAiC3SkFU7QlQJMSLMdyHj0g/iC3S0gIgt0pBVO0JU"
    "GWJEmO8C9wf5AzraQoaNPSINiLUnRIUQI8J8F7g/yB+gow1EbJGGrNoRospsK/LKVwH4i/wAHW0gYos0ZKkdIaqEGBHmu8D9"
    "Qf4UlpE+AhWK5CGjdoSoEmJEmO8C1w/yB3S0gYgt0pBVO0JUEWJEmO8C9wf5AzraQMQW0pBVO0IHVUKMDPNd4v0gtx8HOtpA"
    "xAZpyJIdIaqEGBHWd4H7g/wBHW0gYuu0iDRavQE6hRgZ4rvA/UH+gI42IGKLNGSRjhBVQowI813IuPSD+AIdLSBiizRkdY4Q"
    "VYYYEea7wP1B/oCONhBRbhFpwLQcISqEGBHmu8D9Qf4CHW0gYos0ZD2OEFUYW5FXvgrAX+QH6GgDEVukIQviCFElxIgw3wXu"
    "D/IHdJRtBCI0SUNG4AhRJcSIMN8F7h/kD+hoAxFbpCFLb4SoIsSIMN8F7g/yB3S0gYgtpCFrboSoEmJEmO8C9wcp/wjoYAUR"
    "G6Qhi22EqNJhRFjfBe4P8gd0tIGIrbAi0qjsBuhkYWQI7wKXB/njOdqAiC3SkOU1QlR5MCKsdiHjUg3iW3O0eIit0JBFBs5j"
    "RUgyznWJ54L8uRxtF+LM4prhSiHg8dBAkiBUXXy1krCKxVCVhcBUzWCpEOB4aCDJAYSpLn9aSVjFYqjKQmBKM1hqCBA8NJAk"
    "CFUXX60krGIxnFVlIbKkGSwVAjYPDSQJQtXFVysJq1gMVVkITNUMlgoBjocGkgSh6uKrlYRVLIaqLASmagZLhQDHQwNJglB1"
    "8dVKYrMqFmNNFgJTmsFSIeD00ECSIFRdfLWSsIrFUJWFwFTNQFiqEDh4ZCBJEKouvlpJWMViqMpCYKpmsFQIcDw0kCQIVRfP"
    "V60kbWIxVGUhMKUZLBUCZg/580gQqiy+WklYxWKoykKYmUozXCkEPB6yNeL0ZPHUScKqE0NVFgJTNYOlQoDjIflx2CAsYbhO"
    "pwz0CalDAZuaEriyCpbKAkIsqRoHaooQBqj0pgCTQxK4s1hPeeBn1IMedhn1oAcdjLiGQeBBv1HQMAgs6DYKGgaBA71GPeih"
    "p1EPeuBn1IMedhmFDmJ2eCQ="
)


def lzvn_encode(data):
    """LZVN stream of DATA (ending with the end-of-stream opcode)."""
    out = bytearray()
    literals = bytearray()

    def flush_literals(keep):
        # Literals before a match: up to 3 travel with the match opcode.
        nonlocal literals
        while len(literals) > keep:
            count = min(len(literals) - keep, 271)
            if count >= 16:
                out.extend((0xE0, count - 16))
            else:
                out.append(0xE0 | count)
            out.extend(literals[:count])
            literals = literals[count:]

    table = {}
    position = 0
    size = len(data)
    while position < size:
        best_length = 0
        best_distance = 0
        if position + 3 <= size:
            key = bytes(data[position:position + 3])
            candidate = table.get(key)
            table[key] = position
            if candidate is not None and 0 < position - candidate < 0xFFFF:
                length = 0
                while (position + length < size and data[candidate + length] == data[position + length]
                       and length < 4096):
                    length += 1
                if length >= 3:
                    best_length = length
                    best_distance = position - candidate
        if best_length < 3:
            literals.append(data[position])
            position += 1
            continue
        flush_literals(3)
        # The longest first match each literal count leaves an opcode
        # for (the other rows are other opcodes).
        first = min(best_length, (10, 8, 6, 4)[len(literals)])
        # lrg_d: LLMMM111, then the distance (16 bits, little-endian).
        out.append((len(literals) << 6) | ((first - 3) << 3) | 7)
        out.extend(struct.pack("<H", best_distance))
        out.extend(literals)
        literals = bytearray()
        rest = best_length - first
        while rest > 0:
            # Match extensions at the same distance: sml_m and lrg_m.
            if rest >= 16:
                piece = min(rest, 271)
                out.extend((0xF0, piece - 16))
            else:
                piece = rest
                out.append(0xF0 | piece)
            rest -= piece
        for skipped in range(position + 1, min(position + best_length, size - 2)):
            table[bytes(data[skipped:skipped + 3])] = skipped
        position += best_length
    flush_literals(0)
    out.extend(b"\x06" + bytes(7))
    return bytes(out)


def lzfse_encode(data):
    """An LZFSE stream: the reference stream for the sample text, else
    LZVN blocks (bvxn)."""
    if data == lzfse_sample_text():
        return base64.b64decode("".join(LZFSE_SAMPLE))
    payload = lzvn_encode(data)
    return b"bvxn" + struct.pack("<II", len(data), len(payload)) + payload + b"bvx$"


def compress_chunk(kind, chunk):
    """One chunk (or the whole of an inline kind) of KIND; stored with the
    kind's marker when compressing does not pay."""
    if kind.startswith("zlib"):
        packed = zlib.compress(chunk, 9)
        marker = b"\xff"
    elif kind.startswith("lzvn"):
        packed = lzvn_encode(chunk)
        marker = b"\x06"
    elif kind.startswith("lzfse"):
        packed = lzfse_encode(chunk)
        marker = b"\xff"
    else:
        return b"\xcc" + chunk
    if len(packed) >= len(chunk) + 1:
        return marker + chunk
    return packed


def compress_file(kind, data):
    """(decmpfs attribute value, resource fork or None) of DATA as KIND."""
    header = struct.pack("<4sIQ", b"fpmc", KINDS[kind], len(data))
    if kind.endswith("-inline"):
        return header + compress_chunk(kind, data), None
    chunks = [compress_chunk(kind, data[i:i + CHUNK]) for i in range(0, len(data), CHUNK)]
    if kind in ("zlib-rsrc", "raw-rsrc"):
        # A Resource Manager fork holding one 'cmpf' resource.
        table = bytearray(struct.pack("<I", len(chunks)))
        offset = 4 + 8 * len(chunks)
        for chunk in chunks:
            table += struct.pack("<II", offset, len(chunk))
            offset += len(chunk)
        resource = bytes(table) + b"".join(chunks)
        data_length = 4 + len(resource)
        map_offset = 0x100 + data_length
        fork = bytearray(struct.pack(">IIII", 0x100, map_offset, data_length, 50))
        fork += bytes(0x100 - len(fork))
        fork += struct.pack(">I", len(resource)) + resource
        resource_map = bytearray(50)
        struct.pack_into(">IIII", resource_map, 0, 0x100, map_offset, data_length, 50)
        struct.pack_into(">HHH", resource_map, 24, 28, 50, 0)
        struct.pack_into(">IHH", resource_map, 30, 0x636D7066, 0, 10)
        struct.pack_into(">HHI", resource_map, 38, 1, 0xFFFF, 0)
        fork += resource_map
        return header, bytes(fork)
    offsets = []
    position = 4 * (len(chunks) + 1)
    for chunk in chunks:
        offsets.append(position)
        position += len(chunk)
    offsets.append(position)
    return header, struct.pack("<%dI" % len(offsets), *offsets) + b"".join(chunks)
