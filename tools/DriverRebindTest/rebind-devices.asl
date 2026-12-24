/*
 * FreePascalOS
 * Copyright (C) 2026 Brandon Scott
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * The devices of make driver-rebind-qemu-test's wireless and platform
 * parts (scripts/test-driver-rebind.py), added to QEMU's q35 tables with
 * -acpitable: the simulated radio's node (FPOS0003, the wireless layer's
 * unregister path); for the platform part, the GPIO simulator (FPOS0002,
 * with driver.test=gpio), an ACPI 1.0 fan (PNP0C0B) and Intel's virtual
 * buttons (INT33D6).
 */
DefinitionBlock ("", "SSDT", 2, "FPOS", "REBIND", 1)
{
    Scope (\_SB)
    {
        Device (SRAD)
        {
            Name (_HID, "FPOS0003")
            Name (_UID, One)
            Method (_STA, 0, NotSerialized)
            {
                Return (0x0F)
            }
        }

        Device (GSIM)
        {
            Name (_HID, "FPOS0002")
            Name (_UID, One)
            Method (_STA, 0, NotSerialized)
            {
                Return (0x0F)
            }
        }

        Device (FAN0)
        {
            Name (_HID, EisaId ("PNP0C0B"))
            Name (_UID, One)
            Name (FPWR, One)
            Method (_STA, 0, NotSerialized)
            {
                Return (0x0F)
            }
            Method (_PS0, 0, NotSerialized)
            {
                FPWR = One
            }
            Method (_PS3, 0, NotSerialized)
            {
                FPWR = Zero
            }
            Method (_PSC, 0, NotSerialized)
            {
                If (FPWR)
                {
                    Return (Zero)
                }
                Return (0x03)
            }
        }

        Device (VBTN)
        {
            Name (_HID, "INT33D6")
            Name (_UID, One)
            Method (_STA, 0, NotSerialized)
            {
                Return (0x0F)
            }
            Method (VBDL, 0, NotSerialized)
            {
            }
        }
    }
}
