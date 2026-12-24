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

#
# Writes the DSDT the ACPI device test (AcpiDeviceTest.pas) walks: AML
# assembled by hand, laid out like the Raspberry Pi 4 UEFI firmware's
# tables in ACPI mode (a container with _CCA 0 and a _DMA window seen at
# bus address C0000000h, the mailbox, EMMC2 and GENET under it, the xHCI
# controller described by its registers above 4 GiB) plus a PCI root
# bridge, a device that is not present (with a child) and a _CRS that is
# a method. Then devices laid out like an AMD laptop's (the Framework
# Laptop 16): the GPIO controller (AMDI0030), a DesignWare I2C
# controller (AMDI0010) and below it a HID over I2C touchpad (PNP0C50)
# with its place on the bus, its GPIO interrupt and a _DSM.
#
#   make-table.py <output.aml>

import struct
import sys


def package_length(body_length):
    """The PkgLength encoding of a package whose body is body_length bytes
    (the encoding counts its own bytes too)."""
    for extra in range(4):
        total = body_length + 1 + extra
        if extra == 0 and total < 64:
            return bytes([total])
        if extra > 0 and total < (1 << (4 + 8 * extra)):
            encoded = [(extra << 6) | (total & 0xF)]
            remaining = total >> 4
            for _ in range(extra):
                encoded.append(remaining & 0xFF)
                remaining >>= 8
            return bytes(encoded)
    raise ValueError("package too long")


def name_segment(name):
    return name.ljust(4, "_").encode()


def name_string(path):
    """A name string: "\\_SB_", "\\_SB_.LPCB.EC0_" or a relative one."""
    prefix = b""
    if path.startswith("\\"):
        prefix = b"\\"
        path = path[1:]
    segments = [name_segment(part) for part in path.split(".")]
    if len(segments) == 1:
        return prefix + segments[0]
    if len(segments) == 2:
        return prefix + b"\x2E" + b"".join(segments)
    return prefix + b"\x2F" + bytes([len(segments)]) + b"".join(segments)


def integer(value):
    if value == 0:
        return b"\x00"
    if value == 1:
        return b"\x01"
    if value <= 0xFF:
        return b"\x0A" + struct.pack("<B", value)
    if value <= 0xFFFF:
        return b"\x0B" + struct.pack("<H", value)
    if value <= 0xFFFFFFFF:
        return b"\x0C" + struct.pack("<I", value)
    return b"\x0E" + struct.pack("<Q", value)


def string(text):
    return b"\x0D" + text.encode() + b"\x00"


def buffer(data):
    body = integer(len(data)) + data
    return b"\x11" + package_length(len(body)) + body


def package(*elements):
    body = bytes([len(elements)]) + b"".join(elements)
    return b"\x12" + package_length(len(body)) + body


def name(segment, value):
    return b"\x08" + name_segment(segment) + value


def scope(path, *terms):
    body = name_string(path) + b"".join(terms)
    return b"\x10" + package_length(len(body)) + body


def device(segment, *terms):
    body = name_segment(segment) + b"".join(terms)
    return b"\x5B\x82" + package_length(len(body)) + body


def thermal_zone(segment, *terms):
    body = name_segment(segment) + b"".join(terms)
    return b"\x5B\x85" + package_length(len(body)) + body


def power_resource(segment, system_level, order, *terms):
    body = name_segment(segment) + bytes([system_level]) + struct.pack("<H", order) + b"".join(terms)
    return b"\x5B\x84" + package_length(len(body)) + body


def processor(segment, number):
    body = name_segment(segment) + bytes([number]) + struct.pack("<I", 0) + bytes([0])
    return b"\x5B\x83" + package_length(len(body)) + body


def method_returning(segment, value):
    body = name_segment(segment) + b"\x00" + b"\xA4" + value
    return b"\x14" + package_length(len(body)) + body


def eisa_id(text):
    vendor = ((ord(text[0]) - 0x40) << 10) | ((ord(text[1]) - 0x40) << 5) | (ord(text[2]) - 0x40)
    product = int(text[3:], 16)
    value = ((vendor >> 8) & 0xFF) | ((vendor & 0xFF) << 8) | (((product >> 8) & 0xFF) << 16) | ((product & 0xFF) << 24)
    return integer(value)


def uuid(text):
    parts = text.split("-")
    data = struct.pack("<IHH", int(parts[0], 16), int(parts[1], 16), int(parts[2], 16))
    data += bytes.fromhex(parts[3] + parts[4])
    return buffer(data)


# --- Resource descriptors ---

def memory32_fixed(base, length):
    return b"\x86\x09\x00\x01" + struct.pack("<II", base, length)


def interrupts(numbers, level=True, active_low=False):
    flags = 0x01  # consumer
    if not level:
        flags |= 0x02
    if active_low:
        flags |= 0x04
    body = bytes([flags, len(numbers)]) + b"".join(struct.pack("<I", n) for n in numbers)
    return b"\x89" + struct.pack("<H", len(body)) + body


def qword_memory(minimum, maximum, translation, length, consumer=True):
    general = 0x0C | (1 if consumer else 0)
    body = bytes([0, general, 0x01]) + struct.pack("<QQQQQ", 0, minimum, maximum, translation, length)
    return b"\x8A" + struct.pack("<H", len(body)) + body


def dword_memory(minimum, maximum, length, consumer=True):
    general = 0x0C | (1 if consumer else 0)
    body = bytes([0, general, 0x01]) + struct.pack("<IIIII", 0, minimum, maximum, 0, length)
    return b"\x87" + struct.pack("<H", len(body)) + body


def io_ports(minimum, length):
    return b"\x47\x01" + struct.pack("<HHBB", minimum, minimum, 1, length)


def gpio_interrupt(pin, source, level=True, active_low=True, wake=True, debounce=0):
    """GpioInt as ACPI 6.5 table 6.56 lays it out (and iasl writes it):
    revision, a one-byte connection type, general flags (bit 0:
    consumer), interrupt flags, pin configuration, drive strength,
    debounce, then the offsets (from the descriptor's tag) of the pin
    table (23, right after this header), the name and the vendor data."""
    flags = (0 if level else 1) | ((1 if active_low else 0) << 1) | ((1 << 4) if wake else 0)
    source_bytes = source.encode() + b"\x00"
    pin_table = 23
    name_offset = pin_table + 2
    after = name_offset + len(source_bytes)
    body = bytes([1]) + struct.pack("<BHHBHH", 0, 1, flags, 1, 0, debounce)
    body += struct.pack("<HBHHH", pin_table, 0, name_offset, after, 0)
    body += struct.pack("<H", pin) + source_bytes
    assert len(body) + 3 == after
    return b"\x8C" + struct.pack("<H", len(body)) + body


def legacy_irq(number, level=False, active_low=False, shared=False):
    """The small IRQ descriptor (IRQ (Edge, ActiveHigh, Exclusive) {6})."""
    flags = (0 if level else 1) | (8 if active_low else 0) | (0x10 if shared else 0)
    return b"\x23" + struct.pack("<HB", 1 << number, flags)


def i2c_serial_bus(address, speed, source):
    source_bytes = source.encode() + b"\x00"
    body = bytes([2, 0, 1, 0x02]) + struct.pack("<HBH", 0, 1, 6) + struct.pack("<IH", speed, address)
    body += source_bytes
    return b"\x8E" + struct.pack("<H", len(body)) + body


def method_with_arguments(segment, argument_count, value):
    body = name_segment(segment) + bytes([argument_count]) + b"\xA4" + value
    return b"\x14" + package_length(len(body)) + body


def serialized_method(segment, *terms):
    body = name_segment(segment) + b"\x08" + b"".join(terms)
    return b"\x14" + package_length(len(body)) + body


def if_then(predicate, *terms):
    body = predicate + b"".join(terms)
    return b"\xA0" + package_length(len(body)) + body


def equal(left, right):
    return b"\x93" + left + right


def returning(value):
    return b"\xA4" + value


def concatenate_templates(first, second):
    """ConcatenateResTemplate (first, second), no target."""
    return b"\x84" + first + second + b"\x00"


def template(*descriptors):
    return buffer(b"".join(descriptors) + b"\x79\x00")


DEVICE_PROPERTIES = "daffd814-6eba-4d8c-8a91-bc9bbf4aa301"

body = scope(
    "\\_SB_",
    device(
        "GDV0",
        name("_HID", string("ACPI0004")),
        name("_UID", integer(0)),
        name("_CCA", integer(0)),
        name("_DMA", template(qword_memory(0xC0000000, 0xFFFFFFFF, 0xFFFFFFFF40000000, 0x40000000))),
        device(
            "RPIQ",
            name("_HID", string("BCM2849")),
            name("_CRS", template(memory32_fixed(0xFE00B880, 0x24), interrupts([0x61]))),
        ),
        device(
            "SDC3",
            name("_HID", string("BRCME88C")),
            name("_UID", integer(1)),
            method_returning("_CRS", template(memory32_fixed(0xFE340000, 0x100), interrupts([0x9E]))),
        ),
        device(
            "ETH0",
            name("_HID", string("BCM6E4E")),
            name("_CID", string("BCM6E4E")),
            name("_CRS", template(memory32_fixed(0xFD580000, 0x10000), interrupts([0xBD, 0xBE]))),
            name(
                "_DSD",
                package(
                    uuid(DEVICE_PROPERTIES),
                    package(
                        package(string("local-mac-address"), buffer(bytes([0xDC, 0xA6, 0x32, 0x01, 0x02, 0x03]))),
                        package(string("phy-mode"), string("rgmii-rxid")),
                        package(string("phy-address"), integer(1)),
                        package(string("byte-list"), package(integer(1), integer(2), integer(3))),
                    ),
                ),
            ),
        ),
        device(
            "GONE",
            name("_HID", string("TEST0001")),
            name("_STA", integer(0)),
            device("KIDS", name("_HID", string("TEST0002"))),
        ),
    ),
    device(
        "XHC0",
        name("_HID", eisa_id("PNP0D10")),
        name("_CID", package(eisa_id("PNP0D10"), string("XHCI0001"))),
        name("_UID", string("12")),
        name("_CCA", integer(1)),
        name("_CRS", template(qword_memory(0x600000000, 0x600000FFF, 0, 0x1000), interrupts([175]))),
    ),
    device(
        "PCI0",
        name("_HID", eisa_id("PNP0A08")),
        name("_CID", eisa_id("PNP0A03")),
        name("_SEG", integer(1)),
        name("_CRS", template(dword_memory(0x10000000, 0x3EFEFFFF, 0x2EFF0000, consumer=False), io_ports(0xCF8, 8))),
    ),
    device(
        "GPIO",
        name("_HID", string("AMDI0030")),
        name("_CID", string("AMDI0030")),
        name("_UID", integer(0)),
        name("_CRS", template(interrupts([7], level=True, active_low=True), memory32_fixed(0xFED81500, 0x400))),
    ),
    device(
        "I2CA",
        name("_HID", string("AMDI0010")),
        name("_UID", integer(0)),
        name("_CRS", template(interrupts([10], level=False), memory32_fixed(0xFEDC2000, 0x1000))),
        device(
            "TPAD",
            name("_HID", string("PIXA3854")),
            name("_CID", eisa_id("PNP0C50")),
            name("_CRS", template(i2c_serial_bus(0x2C, 400000, "\\_SB.I2CA"),
                                  gpio_interrupt(8, "\\_SB.GPIO", debounce=50))),
            method_with_arguments("_DSM", 4, integer(0x20)),
        ),
    ),
    # As AMD's reference firmware writes them: the controller's interrupt
    # a legacy IRQ descriptor, the touchpad's _CRS a method that builds
    # its template from parts, the GpioInt added only if a variable of
    # the namespace says so.
    name("TPOS", integer(0x60)),
    device(
        "I2CD",
        name("_HID", string("AMDI0010")),
        name("_UID", integer(3)),
        name("_CRS", template(legacy_irq(6), memory32_fixed(0xFEDC5000, 0x1000))),
        device(
            "TPD2",
            name("_HID", string("PIXA3854")),
            name("_CID", eisa_id("PNP0C50")),
            serialized_method(
                "_CRS",
                name("RBUF", template(i2c_serial_bus(0x2C, 400000, "\\_SB.I2CD"))),
                name("SBFG", template(gpio_interrupt(9, "\\_SB.GPIO"))),
                if_then(equal(name_segment("TPOS"), integer(0x60)),
                        returning(concatenate_templates(name_segment("RBUF"), name_segment("SBFG")))),
                returning(name_segment("RBUF")),
            ),
        ),
    ),
    # A Framework 16 like laptop's ACPI devices: the embedded controller
    # under the LPC bridge (a PCI function: _ADR), the battery whose _DEP
    # names it and the PEP device (which Linux leaves out), the PEP
    # device itself (AMD's id, PNP0D80 its _CID), a PRP0001 accelerometer
    # on the touchpad's bus, an AHCI device described by _CLS with a
    # power resource and a wake GPE, a thermal zone and a processor
    # object.
    power_resource("PRT0", 0, 0),
    device(
        "LPCB",
        name("_ADR", integer(0x001F0000)),
        device(
            "EC0_",
            name("_HID", eisa_id("PNP0C09")),
            name("_GPE", integer(0x0B)),
            name("_CRS", template(io_ports(0x62, 1), io_ports(0x66, 1))),
        ),
    ),
    device(
        "BAT1",
        name("_HID", eisa_id("PNP0C0A")),
        name("_UID", integer(1)),
        name("_DEP", package(name_string("\\_SB_.LPCB.EC0_"), name_string("\\_SB_.PEP_"))),
    ),
    device(
        "PEP_",
        name("_HID", string("AMDI0007")),
        name("_CID", eisa_id("PNP0D80")),
    ),
    device(
        "ACCL",
        name("_HID", string("PRP0001")),
        name("_CRS", template(i2c_serial_bus(0x19, 400000, "\\_SB.I2CA"))),
        name(
            "_DSD",
            package(
                uuid(DEVICE_PROPERTIES),
                package(
                    package(string("compatible"), string("st,lis3dh")),
                    package(string("wakeup-source"), integer(1)),
                ),
            ),
        ),
    ),
    device(
        "SATA",
        name("_HID", string("AMDI0600")),
        name("_ADR", integer(0x00080002)),
        name("_CLS", package(integer(1), integer(6), integer(1))),
        name("_PR0", package(name_string("\\_SB_.PRT0"))),
        name("_PRW", package(integer(0x0D), integer(3))),
    ),
    thermal_zone("TZ00", method_returning("_TMP", integer(3000))),
    processor("C000", 0),
)

header_length = 36
table = bytearray(b"DSDT" + struct.pack("<I", header_length + len(body)) + bytes([2, 0]) + b"FPOS  " +
                  b"DEVTEST " + struct.pack("<I", 1) + b"FPOS" + struct.pack("<I", 1) + body)
table[9] = (-sum(table)) & 0xFF
with open(sys.argv[1], "wb") as output:
    output.write(table)
