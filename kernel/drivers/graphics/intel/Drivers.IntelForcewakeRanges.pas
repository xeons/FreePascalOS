{
  FreePascalOS
  Copyright (C) 2026 Brandon Scott

  This program is free software: you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation, either version 3 of the License, or
  (at your option) any later version.

  This program is distributed in the hope that it will be useful,
  but WITHOUT ANY WARRANTY; without even the implied warranty of
  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
  GNU General Public License for more details.

  You should have received a copy of the GNU General Public License
  along with this program.  If not, see <https://www.gnu.org/licenses/>.

  The table is Linux's __gen12_fw_ranges from
  drivers/gpu/drm/i915/intel_uncore.c:

  Copyright 2013 Intel Corporation

  Permission is hereby granted, free of charge, to any person obtaining a
  copy of this software and associated documentation files (the "Software"),
  to deal in the Software without restriction, including without limitation
  the rights to use, copy, modify, merge, publish, distribute, sublicense,
  and/or sell copies of the Software, and to permit persons to whom the
  Software is furnished to do so, subject to the following conditions:

  The above copyright notice and this permission notice (including the next
  paragraph) shall be included in all copies or substantial portions of the
  Software.

  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL
  THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
  LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
  FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS
  IN THE SOFTWARE.
}

{
  Which forcewake domain a Gen12 register needs (docs/architecture/intel-graphics.md,
  "Power"): with RC6 on, a register of a sleeping domain reads as zero
  and drops writes, so an access outside the GT's busy time wakes the
  domains its offset lies in. Offsets above the table's end (the
  display, the interrupt registers at 190000h) and the "always on"
  ranges need none. Pure: tested on the host.
}
unit Drivers.IntelForcewakeRanges;

{$mode objfpc}

interface

const
  { Bits of a domain mask (the order of TIntelForcewakeDomain). }
  ForcewakeMaskRender = 1;
  ForcewakeMaskGt = 2;
  ForcewakeMaskVideo0 = 4;
  ForcewakeMaskVideo2 = 8;
  ForcewakeMaskVideoEnhancement0 = 16;

{ The domains (mask) register Offset needs; 0: none. }
function ForcewakeMaskOf(Offset: LongWord): LongWord;

implementation

type
  TForcewakeRange = record
    First: LongWord;
    Last: LongWord;
    Mask: Byte;
  end;

const
  R = ForcewakeMaskRender;
  G = ForcewakeMaskGt;
  V0 = ForcewakeMaskVideo0;
  V2 = ForcewakeMaskVideo2;
  E0 = ForcewakeMaskVideoEnhancement0;

  RangeCount = 43;
  Gen12Ranges: array[0..RangeCount - 1] of TForcewakeRange = (
    (First: $0; Last: $1FFF; Mask: 0),
    (First: $2000; Last: $26FF; Mask: R),
    (First: $2700; Last: $27FF; Mask: G),
    (First: $2800; Last: $2AFF; Mask: R),
    (First: $2B00; Last: $2FFF; Mask: G),
    (First: $3000; Last: $3FFF; Mask: R),
    (First: $4000; Last: $51FF; Mask: G),
    (First: $5200; Last: $7FFF; Mask: R),
    (First: $8000; Last: $813F; Mask: G),
    (First: $8140; Last: $815F; Mask: R),
    (First: $8160; Last: $81FF; Mask: 0),
    (First: $8200; Last: $82FF; Mask: G),
    (First: $8300; Last: $84FF; Mask: R),
    (First: $8500; Last: $94CF; Mask: G),
    (First: $94D0; Last: $955F; Mask: R),
    (First: $9560; Last: $97FF; Mask: 0),
    (First: $9800; Last: $AFFF; Mask: G),
    (First: $B000; Last: $B3FF; Mask: R),
    (First: $B400; Last: $CFFF; Mask: G),
    (First: $D000; Last: $D7FF; Mask: 0),
    (First: $D800; Last: $D8FF; Mask: R),
    (First: $D900; Last: $DBFF; Mask: G),
    (First: $DC00; Last: $EFFF; Mask: R),
    (First: $F000; Last: $147FF; Mask: G),
    (First: $14800; Last: $1FFFF; Mask: R),
    (First: $20000; Last: $20FFF; Mask: V0),
    (First: $21000; Last: $21FFF; Mask: V2),
    (First: $22000; Last: $23FFF; Mask: G),
    (First: $24000; Last: $2417F; Mask: 0),
    (First: $24180; Last: $249FF; Mask: G),
    (First: $24A00; Last: $251FF; Mask: R),
    (First: $25200; Last: $255FF; Mask: G),
    (First: $25600; Last: $2567F; Mask: V0),
    (First: $25680; Last: $259FF; Mask: V2),
    (First: $25A00; Last: $25A7F; Mask: V0),
    (First: $25A80; Last: $2FFFF; Mask: V2),
    (First: $30000; Last: $3FFFF; Mask: G),
    (First: $40000; Last: $1BFFFF; Mask: 0),
    (First: $1C0000; Last: $1C3FFF; Mask: V0),
    (First: $1C4000; Last: $1C7FFF; Mask: 0),
    (First: $1C8000; Last: $1CBFFF; Mask: E0),
    (First: $1CC000; Last: $1CFFFF; Mask: V0),
    (First: $1D0000; Last: $1D3FFF; Mask: V2));


function ForcewakeMaskOf(Offset: LongWord): LongWord;
var
  Low: LongInt;
  High: LongInt;
  Middle: LongInt;
begin
  Low := 0;
  High := RangeCount - 1;
  while Low <= High do
  begin
    Middle := (Low + High) div 2;
    if Offset < Gen12Ranges[Middle].First then
      High := Middle - 1
    else if Offset > Gen12Ranges[Middle].Last then
      Low := Middle + 1
    else
      Exit(Gen12Ranges[Middle].Mask);
  end;
  Result := 0;
end;

end.
