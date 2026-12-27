/*
 * FreePascalOS
 * Copyright (C) 2026 Brandon Scott
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * make runtime-power-test's devices (scripts/test-runtime-power.py),
 * added to QEMU's q35 tables with -acpitable: the companion of the root
 * port at 00:1c.0 with one power resource for D0 and D3hot (so the port
 * goes to D3cold when it suspends), the companion of the qemu-xhci at
 * 00:10.0 (_PS0 and _PS3: QEMU's xHCI has no power management
 * capability, so without one it could not leave D0 and would be held up
 * for good, as xhci-pci's probe does), a device that stays in D0 (no
 * driver takes it), and an LPS0 device (PNP0D80) whose Intel _DSM lists
 * two device constraints, the port and that device in D3hot or deeper,
 * for the standby constraint check: the first met, the second not.
 */
DefinitionBlock ("", "SSDT", 2, "FPOS", "RTPM", 1)
{
    External (\_SB.PCI0, DeviceObj)

    Scope (\_SB)
    {
        Name (PONC, Zero)
        Name (POFC, Zero)

        PowerResource (RPPR, 0, 0)
        {
            Name (PSTA, One)
            Method (_STA, 0, NotSerialized)
            {
                Return (PSTA)
            }
            Method (_ON, 0, NotSerialized)
            {
                PSTA = One
                PONC++
            }
            Method (_OFF, 0, NotSerialized)
            {
                PSTA = Zero
                POFC++
            }
        }

        Device (RPDZ)
        {
            Name (_HID, "FPOS0D00")
            Name (_UID, One)
            Method (_STA, 0, NotSerialized)
            {
                Return (0x0F)
            }
            Method (_PS0, 0, NotSerialized)
            {
            }
            Method (_PS3, 0, NotSerialized)
            {
            }
        }

        Device (LPS0)
        {
            Name (_HID, "PNP0D80")
            Name (_UID, One)
            Method (_STA, 0, NotSerialized)
            {
                Return (0x0F)
            }
            Method (_DSM, 4, Serialized)
            {
                If ((Arg0 == ToUUID ("c4eb40a0-6cd2-11e2-bcfd-0800200c9a66")))
                {
                    If ((Arg2 == Zero))
                    {
                        Return (Buffer (One) { 0x03 })
                    }
                    If ((Arg2 == One))
                    {
                        Return (Package (0x02)
                        {
                            Package (0x03)
                            {
                                "\\_SB.PCI0.RPT9",
                                One,
                                Package (0x02)
                                {
                                    Zero,
                                    Package (0x02) { Zero, 0x03 }
                                }
                            },
                            Package (0x03)
                            {
                                "\\_SB.RPDZ",
                                One,
                                Package (0x02)
                                {
                                    Zero,
                                    Package (0x02) { Zero, 0x03 }
                                }
                            }
                        })
                    }
                }
                Return (Buffer (One) { 0x00 })
            }
        }
    }

    Scope (\_SB.PCI0)
    {
        Device (RPT9)
        {
            Name (_ADR, 0x001C0000)
            Name (_PR0, Package (One) { RPPR })
            Name (_PR3, Package (One) { RPPR })
            Method (_PS0, 0, NotSerialized)
            {
            }
            Method (_PS3, 0, NotSerialized)
            {
            }
        }

        Device (XHC9)
        {
            Name (_ADR, 0x00100000)
            Method (_PS0, 0, NotSerialized)
            {
            }
            Method (_PS3, 0, NotSerialized)
            {
            }
        }
    }
}
