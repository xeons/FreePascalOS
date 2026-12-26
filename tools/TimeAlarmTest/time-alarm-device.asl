/*
 * FreePascalOS
 * Copyright (C) 2026 Brandon Scott
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program.  If not, see <https://www.gnu.org/licenses/>.
 */

/*
 * An ACPI time and alarm device for scripts/test-time-alarm.py: AC and
 * DC wake and the real time (_GCP 7), a wake GPE, a clock that reads
 * 2031-05-17 12:34:56 until it is set, and every method saying what it
 * was given through the Debug object.
 */
DefinitionBlock ("", "SSDT", 2, "FPOS", "TADTEST", 1)
{
    Scope (\_SB)
    {
        Device (TAD0)
        {
            Name (_HID, "ACPI000E")
            Name (_PRW, Package () { 0x1A, 0x03 })
            Name (TIME, Buffer (16) { 0xEF, 0x07, 0x05, 0x11, 0x0C, 0x22, 0x38, 0x01,
                                      0x00, 0x00, 0xFF, 0x07, 0x00, 0x00, 0x00, 0x00 })
            Name (WAKE, 0)

            Method (_GCP, 0, NotSerialized)
            {
                Return (0x07)
            }

            Method (_GRT, 0, Serialized)
            {
                Return (TIME)
            }

            Method (_SRT, 1, Serialized)
            {
                CreateWordField (Arg0, 0, YEAR)
                Store (Concatenate ("tad _SRT year ", ToDecimalString (YEAR)), Debug)
                Store (Arg0, TIME)
                Return (0)
            }

            Method (_STV, 2, Serialized)
            {
                Store (Concatenate (Concatenate ("tad _STV ", ToDecimalString (Arg0)),
                                    Concatenate (" ", ToHexString (Arg1))), Debug)
                If (LNotEqual (Arg1, 0xFFFFFFFF))
                {
                    Store (2, WAKE)
                }
                Return (0)
            }

            Method (_GWS, 1, Serialized)
            {
                Store (Concatenate ("tad _GWS ", ToDecimalString (Arg0)), Debug)
                Return (WAKE)
            }

            Method (_CWS, 1, Serialized)
            {
                Store (Concatenate ("tad _CWS ", ToDecimalString (Arg0)), Debug)
                Store (0, WAKE)
                Return (0)
            }
        }
    }
}
