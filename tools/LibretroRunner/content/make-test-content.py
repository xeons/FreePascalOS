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
Test programs for the emulator cores (scripts/test-libretro-cores.py),
made from source here rather than downloaded: each is a few
instructions of the system's processor, written out as machine code with
comments (the TIC-80's is a Lua program), that puts colours on the screen (and a tone in the speaker
where that is simple), and then loops. They need no firmware and carry
no one's code or data but this file's (no logos, no boot code).

    make-test-content.py FOLDER

writes atari2600.a26, atari7800.a78, pcengine.pce, snes.sfc,
genesis.md, wonderswan.ws, neogeopocket.ngc, dos.com, playstation.exe,
nintendods.nds, nintendo64.z64 and tic80.tic (a TIC-80 cart in Lua)
into FOLDER.
"""

import os
import struct
import sys


def little16(value):
    return struct.pack('<H', value & 0xffff)


def atari2600():
    """4 KiB at $F000: 262 lines a frame, the background colour changing
    every visible line (COLUBK), a tone on channel 0."""
    code = bytes([
        0x78, 0xd8, 0xa2, 0xff, 0x9a,          # sei; cld; ldx #$ff; txs
        0xa9, 0x04, 0x85, 0x15,                # AUDC0 = 4 (pure tone)
        0xa9, 0x0a, 0x85, 0x17,                # AUDF0 = 10
        0xa9, 0x08, 0x85, 0x19,                # AUDV0 = 8
        # frame ($F011):
        0xa9, 0x02, 0x85, 0x00,                # VSYNC on
        0x85, 0x02, 0x85, 0x02, 0x85, 0x02,    # three lines (WSYNC)
        0xa9, 0x00, 0x85, 0x00,                # VSYNC off
        0xa9, 0x02, 0x85, 0x01,                # VBLANK on
        0xa2, 0x25,                            # 37 lines
        0x85, 0x02, 0xca, 0xd0, 0xfb,          #   sta WSYNC; dex; bne
        0xa9, 0x00, 0x85, 0x01,                # VBLANK off
        0xa2, 0xc0,                            # 192 visible lines
        0x86, 0x09, 0x85, 0x02, 0xca, 0xd0, 0xf9,  # stx COLUBK; sta WSYNC; dex; bne
        0xa9, 0x02, 0x85, 0x01,                # VBLANK on
        0xa2, 0x1e,                            # 30 lines of overscan
        0x85, 0x02, 0xca, 0xd0, 0xfb,
        0x4c, 0x11, 0xf0,                      # jmp frame
    ])
    rom = bytearray(code.ljust(4096, b'\xff'))
    rom[0xffc:0x1000] = little16(0xf000) + little16(0xf000)
    return bytes(rom)


def atari7800():
    """A 128-byte header and 16 KiB at $C000: 7800 mode, MARIA reading a
    display list list of 16 empty zones (16 lines each), the background
    colour (BACKGRND) counting up as fast as the processor can, a tone on
    the TIA's channel 0."""
    display_list_list, display_list = 0xc100, 0xc200
    code = bytes([
        0x78, 0xd8, 0xa2, 0xff, 0x9a,          # sei; cld; ldx #$ff; txs
        0xa9, 0x07, 0x85, 0x01,                # INPTCTRL: lock in 7800 mode
        0xa9, 0x7f, 0x85, 0x3c,                # CTRL: DMA off while setting up
        0xa9, display_list_list >> 8, 0x85, 0x2c,    # DPPH
        0xa9, display_list_list & 0xff, 0x85, 0x30,  # DPPL
        0xa9, 0x04, 0x85, 0x15,                # AUDC0 = 4
        0xa9, 0x0a, 0x85, 0x17,                # AUDF0 = 10
        0xa9, 0x08, 0x85, 0x19,                # AUDV0 = 8
        0x24, 0x28, 0x10, 0xfc,                # wait for vertical blank (MSTAT)
        0xa9, 0x40, 0x85, 0x3c,                # CTRL: DMA on
        # loop ($C029):
        0xe6, 0x80, 0xa5, 0x80, 0x85, 0x20,    # inc $80; lda $80; sta BACKGRND
        0x4c, 0x29, 0xc0,                      # jmp loop
    ])
    rom = bytearray(code.ljust(16384, b'\xff'))
    for zone in range(16):                     # 16 lines, the empty display list
        offset = display_list_list - 0xc000 + zone * 3
        rom[offset:offset + 3] = bytes([0x0f, display_list >> 8, display_list & 0xff])
    rom[display_list - 0xc000:display_list - 0xc000 + 2] = b'\x00\x00'
    rom[0x3ffa:0x4000] = little16(0xc000) * 3
    header = bytearray(128)
    header[0] = 1
    header[1:17] = b'ATARI7800'.ljust(16, b'\x00')
    header[17:49] = b'FreePascalOS test'.ljust(32, b'\x00')
    header[49:53] = struct.pack('>I', len(rom))
    header[55] = 1                              # a joystick in port 1
    header[100:128] = b'ACTUAL CART DATA STARTS HERE'
    return bytes(header + rom)


def pc_engine():
    """32 KiB, the first 8 KiB bank at $E000: I/O and RAM mapped in, a
    square wave on the PSG's channel 0, and the background colour (the
    VCE's colours 0 and $100) counting up as fast as the processor can."""
    code = bytes([
        0x78, 0xd4, 0xd8,                      # sei; csh; cld
        0xa9, 0xff, 0x53, 0x01,                # lda #$ff; tam #1: I/O at $0000
        0xa9, 0xf8, 0x53, 0x02,                # lda #$f8; tam #2: RAM at $2000
        0xa2, 0xff, 0x9a,                      # ldx #$ff; txs
        0x9c, 0x00, 0x08,                      # PSG: channel 0
        0xa9, 0xff, 0x8d, 0x01, 0x08,          # main volume
        0xa9, 0xff, 0x8d, 0x05, 0x08,          # channel volume
        0x9c, 0x04, 0x08,                      # channel off, wave index 0
        0xa2, 0x10,                            # 16 samples high
        0xa9, 0x1f, 0x8d, 0x06, 0x08, 0xca, 0xd0, 0xf8,
        0xa2, 0x10,                            # 16 samples low
        0x9c, 0x06, 0x08, 0xca, 0xd0, 0xfa,
        0xa9, 0x80, 0x8d, 0x02, 0x08,          # frequency $080
        0x9c, 0x03, 0x08,
        0xa9, 0x9f, 0x8d, 0x04, 0x08,          # channel on, volume 31
        0xa2, 0x01,                            # ldx #1
        # loop:
        0x1a,                                  # inc a
        0x9c, 0x02, 0x04, 0x9c, 0x03, 0x04,    # colour 0
        0x8d, 0x04, 0x04, 0x8d, 0x05, 0x04,
        0x9c, 0x02, 0x04, 0x8e, 0x03, 0x04,    # colour $100
        0x8d, 0x04, 0x04, 0x8d, 0x05, 0x04,
        0x80, 0xe5,                            # bra loop
    ])
    rom = bytearray(code.ljust(32768, b'\xff'))
    rom[0x1ff6:0x2000] = little16(0xe000) * 5
    return bytes(rom)


def super_nes():
    """32 KiB LoROM: the backdrop (colour 0) red, and HDMA rewriting it
    every 4 lines from a table: 56 bands of colour."""
    table_address = 0x8100
    code = bytes([
        0x78, 0x18, 0xfb,                      # sei; clc; xce (native mode)
        0xa9, 0x80, 0x8d, 0x00, 0x21,          # forced blank
        0x9c, 0x21, 0x21,                      # CGRAM address 0
        0xa9, 0x1f, 0x8d, 0x22, 0x21,          # colour 0: red
        0xa9, 0x00, 0x8d, 0x22, 0x21,
        0xa9, 0x03, 0x8d, 0x00, 0x43,          # HDMA 0: mode 3 ($2121 twice, $2122 twice)
        0xa9, 0x21, 0x8d, 0x01, 0x43,
        0xa9, table_address & 0xff, 0x8d, 0x02, 0x43,
        0xa9, table_address >> 8, 0x8d, 0x03, 0x43,
        0xa9, 0x00, 0x8d, 0x04, 0x43,
        0xa9, 0x01, 0x8d, 0x0c, 0x42,          # HDMA channel 0 on
        0xa9, 0x0f, 0x8d, 0x00, 0x21,          # screen on, full brightness
        0x80, 0xfe,                            # bra *
        0x40,                                  # rti (the interrupt vectors)
    ])
    interrupt_return = 0x8000 + len(code) - 1
    rom = bytearray(code.ljust(table_address - 0x8000, b'\x00'))
    for band in range(56):
        red, green, blue = band % 32, (band * 3) % 32, 31 - band % 32
        color = red | green << 5 | blue << 10
        rom += bytes([4, 0, 0]) + little16(color)
    rom += b'\x00'
    rom = rom.ljust(32768, b'\x00')
    header = 0x7fc0
    rom[header:header + 21] = b'FREEPASCALOS TEST    '
    rom[header + 0x15] = 0x20                  # LoROM
    rom[header + 0x16] = 0x00                  # ROM only
    rom[header + 0x17] = 0x05                  # 32 KiB
    rom[header + 0x19] = 0x01                  # North America
    rom[header + 0x1c:header + 0x20] = b'\xff\xff\x00\x00'
    for vector in range(0x7fe4, 0x7ff0, 2):
        rom[vector:vector + 2] = little16(interrupt_return)
    for vector in range(0x7ff4, 0x8000, 2):
        rom[vector:vector + 2] = little16(interrupt_return)
    rom[0x7ffc:0x7ffe] = little16(0x8000)
    checksum = sum(rom) & 0xffff
    rom[header + 0x1c:header + 0x20] = little16(checksum ^ 0xffff) + little16(checksum)
    return bytes(rom)


def genesis():
    """128 KiB: the TMSS handshake, the VDP in mode 5 with the display
    on, the backdrop (colour 0) rewritten in a loop with a counter
    (stripes of colour), a tone on the PSG's channel 0."""
    big16 = lambda value: struct.pack('>H', value)
    big32 = lambda value: struct.pack('>I', value)
    code = b''.join([
        big16(0x1039), big32(0xa10001),        # move.b ($a10001).l,d0
        big16(0x0200), big16(0x000f),          # andi.b #$0f,d0
        big16(0x670a),                         # beq.s past the next
        big16(0x23fc), b'SEGA', big32(0xa14000),  # move.l #'SEGA',($a14000).l
        big16(0x41f9), big32(0xc00004),        # lea ($c00004).l,a0 (VDP control)
        big16(0x43f9), big32(0xc00000),        # lea ($c00000).l,a1 (VDP data)
        big16(0x30bc), big16(0x8004),          # register 0 = $04
        big16(0x30bc), big16(0x8144),          # register 1 = $44: display on, mode 5
        big16(0x30bc), big16(0x8700),          # register 7 = 0: backdrop colour 0
        big16(0x13fc), big16(0x008f), big32(0xc00011),  # PSG channel 0 period $08f
        big16(0x13fc), big16(0x0008), big32(0xc00011),
        big16(0x13fc), big16(0x0090), big32(0xc00011),  # channel 0 loudest
        big16(0x7200),                         # moveq #0,d1
        # loop:
        big16(0x20bc), big32(0xc0000000),      # move.l #$c0000000,(a0): CRAM 0
        big16(0x3281),                         # move.w d1,(a1)
        big16(0x5441),                         # addq.w #2,d1
        big16(0x60f4),                         # bra.s loop
    ])
    rom = bytearray(0x20000)
    rom[0:4] = big32(0x00fffe00)               # the stack
    rom[4:8] = big32(0x200)                    # the start
    for vector in range(8, 0x100, 4):
        rom[vector:vector + 4] = big32(0x200)
    rom[0x100:0x110] = b'SEGA MEGA DRIVE '
    rom[0x110:0x120] = b'(C)FPOS 2026.DEC'
    rom[0x120:0x150] = b'FREEPASCALOS TEST'.ljust(48)
    rom[0x150:0x180] = b'FREEPASCALOS TEST'.ljust(48)
    rom[0x180:0x18e] = b'GM 00000000-00'
    rom[0x190:0x1a0] = b'J'.ljust(16)
    rom[0x1a0:0x1a8] = big32(0) + big32(len(rom) - 1)
    rom[0x1a8:0x1b0] = big32(0xff0000) + big32(0xffffff)
    rom[0x1f0:0x200] = b'JUE'.ljust(16)
    rom[0x200:0x200 + len(code)] = code
    return bytes(rom)


def wonderswan():
    """64 KiB: the LCD on, a shade ramp in the palette, and the background
    colour cycling through it as fast as the processor can."""
    code = bytes([
        0xfa,                                  # cli
        0xb0, 0x40, 0xe6, 0x1c,                # shades 0 and 4
        0xb0, 0xc8, 0xe6, 0x1d,                # shades 8 and 12
        0xb0, 0x10, 0xe6, 0x20,                # palette 0: colours 0 and 1
        0xb0, 0x32, 0xe6, 0x21,                # palette 0: colours 2 and 3
        0xb0, 0x01, 0xe6, 0x14,                # LCD on
        0xb0, 0x00, 0xe6, 0x00,                # no layers
        # loop:
        0xfe, 0xc0,                            # inc al
        0x24, 0x03,                            # and al,3
        0xe6, 0x01,                            # out $01,al: background colour
        0xeb, 0xf8,                            # jmp loop
    ])
    rom = bytearray(code.ljust(0x10000, b'\xff'))
    footer = len(rom) - 16
    rom[footer:footer + 5] = bytes([0xea, 0x00, 0x00, 0x00, 0xf0])  # jmp far f000:0000
    rom[footer + 5:footer + 14] = bytes([0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x04, 0x00])
    rom[footer + 14:footer + 16] = little16(sum(rom[:footer + 14]))
    return bytes(rom)


def neo_geo_pocket():
    """A Neo Geo Pocket Color cartridge: the header, then code at
    $200040 that turns the background colour on (palette colour 0, red)
    and loops."""
    code = bytes([
        0xf1, 0xe0, 0x83, 0x02, 0x0f, 0x00,    # ld.w ($83e0),$000f: colour 0 red
        0xf1, 0x18, 0x81, 0x00, 0x80,          # ld.b ($8118),$80: background colour on
        0x68, 0xfe,                            # jr t,*
    ])
    header = bytearray(0x40)
    header[0:28] = b' LICENSED BY SNK CORPORATION'
    header[0x1c:0x20] = struct.pack('<I', 0x200040)
    header[0x23] = 0x10                         # colour
    header[0x24:0x30] = b'FPOS TEST   '
    return bytes((header + code).ljust(0x80000, b'\xff'))


def dos_program():
    """A DOS .COM program: VGA mode 13h, the screen filled with a pattern
    of all 256 colours, a tone from the PC speaker, then a loop."""
    return bytes([
        0xb8, 0x13, 0x00, 0xcd, 0x10,          # mov ax,13h; int 10h
        0xb8, 0x00, 0xa0, 0x8e, 0xc0,          # mov ax,0a000h; mov es,ax
        0x31, 0xff,                            # xor di,di
        0xb9, 0x00, 0xfa,                      # mov cx,64000
        0x89, 0xf8, 0x30, 0xe0, 0xaa,          # mov ax,di; xor al,ah; stosb
        0xe2, 0xf9,                            # loop
        0xb0, 0xb6, 0xe6, 0x43,                # PIT channel 2, square wave
        0xb8, 0xa9, 0x04, 0xe6, 0x42,          # 1193182 / 1193 = 1 kHz
        0x88, 0xe0, 0xe6, 0x42,
        0xe4, 0x61, 0x0c, 0x03, 0xe6, 0x61,    # speaker on
        0xeb, 0xfe,                            # jmp *
    ])


def playstation():
    """A PS-X EXE at $80010000: the GPU reset and its display set to
    320x240, four bands of colour filled in, then a loop."""
    def lui(register, value):
        return 0x3c000000 | register << 16 | value

    def ori(target, source, value):
        return 0x34000000 | source << 21 | target << 16 | value

    def store_word(register, offset, base):
        return 0xac000000 | base << 21 | register << 16 | offset

    t0, t1 = 8, 9
    gp0, gp1 = 0x1810, 0x1814
    commands = [
        (gp1, 0x00000000),                     # reset
        (gp1, 0x06c60260),                     # horizontal display range
        (gp1, 0x07040010),                     # vertical display range
        (gp1, 0x08000001),                     # 320x240, NTSC, 15-bit
        (gp1, 0x05000000),                     # display area at 0,0
        (gp1, 0x03000000),                     # display on
        (gp0, 0xe1000400),                     # drawing to the display allowed
        (gp0, 0xe3000000),                     # drawing area 0,0 -
        (gp0, 0xe403bd3f),                     #   319,239
        (gp0, 0xe5000000),                     # offset 0
    ]
    for band, color in enumerate((0x0000ff, 0x00ff00, 0xff0000, 0xffffff)):
        commands += [(gp0, 0x02000000 | color), (gp0, (band * 60) << 16), (gp0, 60 << 16 | 320)]
    words = [lui(t0, 0x1f80)]
    for port, value in commands:
        words += [lui(t1, value >> 16), ori(t1, t1, value & 0xffff), store_word(t1, port, t0)]
    words += [0x1000ffff, 0]                   # b *; nop
    text = b''.join(struct.pack('<I', word) for word in words)
    text = text.ljust((len(text) + 2047) // 2048 * 2048, b'\x00')
    header = bytearray(2048)
    header[0:8] = b'PS-X EXE'
    struct.pack_into('<IIII', header, 0x10, 0x80010000, 0, 0x80010000, len(text))
    struct.pack_into('<II', header, 0x30, 0x801fff00, 0)
    header[0x4c:0x4c + 49] = b'Sony Computer Entertainment Inc. for North America area'[:49]
    return bytes(header + text)


def nintendo_ds():
    """A cartridge started directly (no Nintendo logo or secure area: the
    emulator boots it without the BIOS's checks): the ARM9 turns on the
    top screen's 2D engine, shows VRAM bank A as a bitmap and fills it
    with a gradient; the ARM7 waits."""
    arm9_address, arm7_address = 0x02000000, 0x037f8000
    pool = [0x04000304, 0x8003, 0x04000240, 0x04000000, 0x00020000, 0x06800000]

    def load(register, index, at):
        # ldr rN, [pc, #offset] from the pool after the code
        offset = code_words * 4 + index * 4 - (at * 4 + 8)
        return 0xe59f0000 | (register << 12) | offset

    code_words = 18
    code = [
        load(0, 0, 0), load(1, 1, 1), 0xe1c010b0,    # POWCNT1 = LCDs, 2D engine A
        load(0, 2, 3), 0xe3a01080, 0xe5c01000,       # VRAMCNT_A = on, LCDC
        load(0, 3, 6), load(1, 4, 7), 0xe5801000,    # DISPCNT = VRAM display, bank A
        load(0, 5, 9), 0xe3a02000,                   # r0 = VRAM A, r2 = 0
        0xe1a03122, 0xe0c030b2,                      # loop: strh (r2 >> 2), [r0], #2
        0xe2822001, 0xe3520903,                      # r2 += 1; compare with 256 * 192
        0xba000000 | ((11 - 15 - 2) & 0xffffff),     # blt loop
        0xeafffffe, 0xeafffffe,                      # wait
    ]
    assert len(code) == code_words
    arm9 = b''.join(struct.pack('<I', word) for word in code + pool)
    arm7 = struct.pack('<I', 0xeafffffe)
    rom = bytearray(0x20000)
    rom[0x200:0x200 + len(arm9)] = arm9
    rom[0x400:0x400 + len(arm7)] = arm7
    rom[0:12] = b'FPOS TEST'.ljust(12, b'\x00')
    rom[12:16] = b'FPOS'
    rom[16:18] = b'00'
    rom[0x14] = 0                                   # 128 KiB
    struct.pack_into('<IIII', rom, 0x20, 0x200, arm9_address, arm9_address, len(arm9))
    struct.pack_into('<IIII', rom, 0x30, 0x400, arm7_address, arm7_address, len(arm7))
    struct.pack_into('<II', rom, 0x80, len(rom), 0x4000)
    struct.pack_into('<H', rom, 0x15c, 0xcf56)
    crc = 0xffff
    for byte in rom[:0x15e]:
        crc ^= byte
        for _ in range(8):
            crc = (crc >> 1) ^ 0xa001 if crc & 1 else crc >> 1
    struct.pack_into('<H', rom, 0x15e, crc)
    return bytes(rom)


def nintendo_64():
    """A Nintendo 64 cartridge. Its boot code (the part of a ROM the
    console runs first, from the RSP's data memory at $A4000040; none of
    the console's own is in it, emulators start any cartridge's) copies
    the program at $1000 into RDRAM at the header's entry point,
    $80000400, by the peripheral interface's DMA and jumps there, as a
    game's does. The program sets the video interface to 320x240 in
    16-bit colour from a framebuffer at $00100000, writes a display list
    into RDRAM and starts the RDP on it through the DP registers, which
    fills four bands of colour into that framebuffer; then a loop."""
    def lui(register, value):
        return 0x3c000000 | register << 16 | value

    def ori(target, source, value):
        return 0x34000000 | source << 21 | target << 16 | value

    def store_word(register, offset, base):
        return 0xac000000 | base << 21 | register << 16 | offset

    def store_all(base, address, values):
        """base = address's upper half; values (offset, word) stored."""
        words = [lui(base, address >> 16)]
        for offset, value in values:
            words += [lui(t1, value >> 16), ori(t1, t1, value & 0xffff), store_word(t1, offset, base)]
        return words

    t0, t1, t2 = 8, 9, 10
    framebuffer, display_list = 0x00100000, 0x00200000
    video = [
        (0x04, framebuffer),                   # origin
        (0x08, 320),                           # width
        (0x0c, 2),                             # interrupt at line 2
        (0x14, 0x03e52239),                    # burst (NTSC)
        (0x18, 0x0000020d),                    # 525 lines
        (0x1c, 0x00000c15),                    # line length
        (0x20, 0x0c150c15),                    # leap
        (0x24, 0x006c02ec),                    # horizontal video start and end
        (0x28, 0x002501ff),                    # vertical video start and end
        (0x2c, 0x000e0204),                    # vertical burst
        (0x30, 0x00000200),                    # x scale 320/640
        (0x34, 0x00000400),                    # y scale 240/240
        (0x00, 0x00003302),                    # 16-bit colour, pixels replicated: on
    ]
    commands = [
        (0x3f10013f, framebuffer),             # colour image: RGBA 16-bit, 320 wide
        (0x2d000000, 320 << 2 << 12 | 240 << 2),   # scissor 0,0 - 320,240
        (0x2f300000, 0x00000000),              # other modes: fill
    ]
    for band, color in enumerate((0xf801, 0x07c1, 0x003f, 0xffff)):   # red, green, blue, white
        top, bottom = band * 60, band * 60 + 59
        commands += [(0x27000000, 0),           # sync pipe
                     (0x37000000, color << 16 | color),
                     (0x36000000 | 319 << 2 << 12 | bottom << 2, top << 2)]
    commands += [(0x29000000, 0)]              # sync full
    command_words = [word for command in commands for word in command]
    words = store_all(t0, 0xa4400000, video)
    words += store_all(t2, 0xa0000000 | display_list, [(index * 4, word) for index, word in enumerate(command_words)])
    words += store_all(t0, 0xa4100000, [(0x0c, 0x00000001),            # DP: commands from RDRAM
                                         (0x00, display_list),
                                         (0x04, display_list + len(command_words) * 4)])
    words += [0x1000ffff, 0]                   # b *; nop
    program = b''.join(struct.pack('>I', word) for word in words)

    def load_word(register, offset, base):
        return 0x8c000000 | base << 21 | register << 16 | offset

    boot = store_all(t0, 0xa4600000, [(0x00, 0x00000400),      # PI: to RDRAM $400
                                      (0x04, 0x10001000),      # from the cartridge's $1000
                                      (0x0c, len(program) - 1)])  # the length - 1, DMA started
    boot += [load_word(t1, 0x10, t0),          # PI status
             0x30000000 | t1 << 21 | t1 << 16 | 3,   # andi t1, t1, 3 (DMA or I/O busy)
             0x14000000 | t1 << 21 | 0xfffd,  # bnez t1, back to the load
             0,
             lui(t0, 0x8000), ori(t0, t0, 0x0400),
             0x00000008 | t0 << 21,            # jr t0
             0]
    rom = bytearray(0x100000)
    struct.pack_into('>IIII', rom, 0, 0x80371240, 0x0000000f, 0x80000400, 0x0000144c)
    rom[0x20:0x34] = b'FREEPASCALOS TEST   '
    rom[0x3b:0x3f] = b'NFPE'                   # cartridge, game id FP, North America
    code = b''.join(struct.pack('>I', word) for word in boot)
    assert len(code) <= 0x1000 - 0x40
    rom[0x40:0x40 + len(code)] = code
    rom[0x1000:0x1000 + len(program)] = program
    return bytes(rom)


def tic80_cart():
    """A TIC-80 cart: its chunks (a byte of type and bank, two of size,
    one reserved) - the default palette and waveforms, then a Lua
    program that draws colour bars, a circle that grows and shrinks and
    a line of text each frame, and plays a note of sound effect 0."""
    code = (b'-- title: libretro-run test\n'
            b'-- script: lua\n'
            b't=0\n'
            b'function TIC()\n'
            b' if t==0 then sfx(0,"C-4",-1,0,15) end\n'
            b' cls(0)\n'
            b' for i=0,15 do rect(i*15,0,15,48,i) end\n'
            b' circ(120,84,12+t%16,12)\n'
            b' print("FreePascalOS",84,120,4)\n'
            b' if btn(4) then rect(0,128,240,8,6) end\n'
            b' t=t+1\n'
            b'end\n')
    def chunk(kind, data, bank=0):
        return bytes([kind | bank << 5]) + little16(len(data)) + b'\0' + data
    return chunk(17, b'') + chunk(5, code)


PROGRAMS = {
    'atari2600.a26': atari2600,
    'atari7800.a78': atari7800,
    'pcengine.pce': pc_engine,
    'snes.sfc': super_nes,
    'genesis.md': genesis,
    'wonderswan.ws': wonderswan,
    'neogeopocket.ngc': neo_geo_pocket,
    'dos.com': dos_program,
    'playstation.exe': playstation,
    'nintendods.nds': nintendo_ds,
    'nintendo64.z64': nintendo_64,
    'tic80.tic': tic80_cart,
}


def main():
    folder = sys.argv[1]
    os.makedirs(folder, exist_ok=True)
    for name, make in PROGRAMS.items():
        with open(os.path.join(folder, name), 'wb') as stream:
            stream.write(make())


if __name__ == '__main__':
    main()
