/*
 * FreePascalOS
 * Copyright (C) 2026 Brandon Scott
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * The devices of the I2C test's third boot (scripts/
 * test-i2c-user-mode-drivers.py, "several addresses"), on QEMU's SMBus
 * EEPROMs of the q35 ICH9 SMBus (\_SB.PCI0.SFB, 256 bytes at each of
 * 50-57): an atmel,24c04 at 56 (it takes 56 and 57: at24's dummy
 * client, the second bank of 256 bytes), an atmel,24c02 at 54, and an
 * atmel,24c04 at 53 whose second address is the 24c02's (refused busy,
 * as Linux's i2c_new_dummy_device is).
 */
DefinitionBlock ("", "SSDT", 2, "FPOS", "I2CADDRS", 1)
{
    External (\_SB.PCI0.SFB, DeviceObj)

    Scope (\_SB)
    {
        Device (EEP4)
        {
            Name (_HID, "PRP0001")
            Name (_UID, One)
            Method (_STA, 0, NotSerialized)
            {
                Return (0x0F)
            }
            Name (_DSD, Package ()
            {
                ToUUID ("daffd814-6eba-4d8c-8a91-bc9bbf4aa301"),
                Package ()
                {
                    Package () { "compatible", "atmel,24c04" }
                }
            })
            Name (_CRS, ResourceTemplate ()
            {
                I2cSerialBusV2 (0x0056, ControllerInitiated, 100000, AddressingMode7Bit, "\\_SB.PCI0.SFB",
                    0x00, ResourceConsumer, , Exclusive, )
            })
        }

        Device (EEP2)
        {
            Name (_HID, "PRP0001")
            Name (_UID, 0x02)
            Method (_STA, 0, NotSerialized)
            {
                Return (0x0F)
            }
            Name (_DSD, Package ()
            {
                ToUUID ("daffd814-6eba-4d8c-8a91-bc9bbf4aa301"),
                Package ()
                {
                    Package () { "compatible", "atmel,24c02" }
                }
            })
            Name (_CRS, ResourceTemplate ()
            {
                I2cSerialBusV2 (0x0054, ControllerInitiated, 100000, AddressingMode7Bit, "\\_SB.PCI0.SFB",
                    0x00, ResourceConsumer, , Exclusive, )
            })
        }

        Device (EEP3)
        {
            Name (_HID, "PRP0001")
            Name (_UID, 0x03)
            Method (_STA, 0, NotSerialized)
            {
                Return (0x0F)
            }
            Name (_DSD, Package ()
            {
                ToUUID ("daffd814-6eba-4d8c-8a91-bc9bbf4aa301"),
                Package ()
                {
                    Package () { "compatible", "atmel,24c04" }
                }
            })
            Name (_CRS, ResourceTemplate ()
            {
                I2cSerialBusV2 (0x0053, ControllerInitiated, 100000, AddressingMode7Bit, "\\_SB.PCI0.SFB",
                    0x00, ResourceConsumer, , Exclusive, )
            })
        }
    }
}
