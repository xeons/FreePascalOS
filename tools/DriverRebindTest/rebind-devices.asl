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
 * unregister path).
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
    }
}
