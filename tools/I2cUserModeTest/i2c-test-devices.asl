/*
 * FreePascalOS
 * Copyright (C) 2026 Brandon Scott
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * The devices of make i2c-user-mode-driver-test (scripts/
 * test-i2c-user-mode-drivers.py), added to QEMU's q35 tables with
 * -acpitable: the GPIO simulator (FPOS0002, driver.test=gpio), the
 * i2ctest device (FPOS0001: QEMU's SMBus EEPROM at 50 on the ICH9
 * SMBus, \_SB.PCI0.SFB (QEMU's name for 00:1f.3), a GpioIo and a GpioInt line of the simulator,
 * methods of its own, a _DSM, power methods, a notification), and an
 * EEPROM for at24 (PRP0001, "atmel,24c02": QEMU's i2c-ddc at 58, the
 * display's EDID).
 */
DefinitionBlock ("", "SSDT", 2, "FPOS", "I2CTEST", 1)
{
    External (\_SB.PCI0.SFB, DeviceObj)

    Scope (\_SB)
    {
        Device (GSIM)
        {
            Name (_HID, "FPOS0002")
            Name (_UID, Zero)
            Method (_STA, 0, NotSerialized)
            {
                Return (0x0F)
            }
        }

        Device (TST0)
        {
            Name (_HID, "FPOS0001")
            Name (_UID, Zero)
            Name (PWST, Zero)
            Method (_STA, 0, NotSerialized)
            {
                Return (0x0F)
            }
            Name (_CRS, ResourceTemplate ()
            {
                I2cSerialBusV2 (0x0050, ControllerInitiated, 100000, AddressingMode7Bit, "\\_SB.PCI0.SFB",
                    0x00, ResourceConsumer, , Exclusive, )
                GpioIo (Exclusive, PullDown, 0x0000, 0x0000, IoRestrictionNone, "\\_SB.GSIM", 0x00,
                    ResourceConsumer, , ) { 0x0000 }
                GpioInt (Edge, ActiveHigh, Exclusive, PullDown, 0x0000, "\\_SB.GSIM", 0x00,
                    ResourceConsumer, , ) { 0x0001 }
            })
            Method (TSTM, 1, NotSerialized)
            {
                Return (Arg0 + 0x1000)
            }
            Method (SECR, 0, NotSerialized)
            {
                Return (0xDEAD)
            }
            Method (NTFY, 0, NotSerialized)
            {
                Notify (TST0, 0x80)
                Return (One)
            }
            Method (_PS0, 0, NotSerialized)
            {
                PWST = Zero
            }
            Method (_PS3, 0, NotSerialized)
            {
                PWST = 0x03
            }
            Method (_DSM, 4, Serialized)
            {
                If ((Arg0 == ToUUID ("6e3a2c91-5b1d-4f7a-9c2e-0f4b8d7a1c35")))
                {
                    If ((Arg2 == Zero))
                    {
                        Return (Buffer (One) { 0x07 })
                    }
                    If ((Arg2 == One))
                    {
                        Return (0x11)
                    }
                    If ((Arg2 == 0x02))
                    {
                        Return (0x22)
                    }
                }
                Return (Buffer (One) { 0x00 })
            }
        }

        Device (EEP0)
        {
            Name (_HID, "PRP0001")
            Name (_UID, Zero)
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
                I2cSerialBusV2 (0x0058, ControllerInitiated, 100000, AddressingMode7Bit, "\\_SB.PCI0.SFB",
                    0x00, ResourceConsumer, , Exclusive, )
            })
        }
    }
}
