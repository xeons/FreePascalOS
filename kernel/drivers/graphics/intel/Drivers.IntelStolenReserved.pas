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

  The reserved range follows Linux's drivers/gpu/drm/i915/gem/
  i915_gem_stolen.c (chv_get_stolen_reserved, init_reserved_stolen) and
  gt/intel_rc6.c (bxt_check_bios_rc6_setup) with the values of
  i915_reg.h:

  Copyright 2008-2012 Intel Corporation
  Copyright 2019 Intel Corporation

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
  The part of stolen memory the firmware keeps for itself on Gen9 LP
  (docs/architecture/intel-graphics-gen9.md, "The GT"), from
  GEN6_STOLEN_RESERVED as Cherryview, Broxton and Gemini Lake encode it,
  and whether the RC6 power context lies inside it. Pure: tested on the
  host.
}
unit Drivers.IntelStolenReserved;

{$mode objfpc}

interface

{ chv_get_stolen_reserved: the reserved part of stolen memory from
  GEN6_STOLEN_RESERVED (False: none). }
function DecodeGen9StolenReserved(Value: LongWord; out Base, Size: QWord): Boolean;
{ bxt_check_bios_rc6_setup's context check: the context base (a page
  assumed) inside the reserved range. }
function Gen9Rc6ContextPlaced(ContextBase: LongWord; ReservedBase, ReservedSize: QWord): Boolean;

implementation

const
  StolenReservedEnable = 1 shl 0;
  StolenReservedAddressMask = LongWord($FFF) shl 20;
  StolenReservedSizeShift = 7;
  StolenReservedSizeMask = $3;
  PageBytes = 4096;

function DecodeGen9StolenReserved(Value: LongWord; out Base, Size: QWord): Boolean;
begin
  Base := 0;
  Size := 0;
  Result := (Value and StolenReservedEnable) <> 0;
  if not Result then
    Exit;
  Base := Value and StolenReservedAddressMask;
  Size := QWord(1024 * 1024) shl ((Value shr StolenReservedSizeShift) and StolenReservedSizeMask);
end;

function Gen9Rc6ContextPlaced(ContextBase: LongWord; ReservedBase, ReservedSize: QWord): Boolean;
begin
  { resource end is start + size - 1. }
  Result := (ReservedSize <> 0) and (ContextBase >= ReservedBase) and
    (QWord(ContextBase) + PageBytes < ReservedBase + ReservedSize - 1);
end;

end.
