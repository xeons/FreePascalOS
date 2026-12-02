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
}

{
  What an AMD GPU register is to the driver: a dword offset within its
  IP block relative to one of the block's base address segments (which
  IP discovery gives), and its fields' shifts and masks. The generated
  AmdGpu.Reg.* units (scripts/amd-registers.py) declare them; reading
  and writing is AmdGpu.Registers'. Pure, for the host tests.

  The field helpers are Linux's REG_GET_FIELD and REG_SET_FIELD
  (drivers/gpu/drm/amd/amdgpu/amdgpu.h).
}
unit AmdGpu.RegisterTypes;

{$mode objfpc}

interface

type
  TAmdRegister = record
    { Dwords from the segment's base. }
    Offset: LongWord;
    { Which of the block's base addresses. }
    Segment: Byte;
  end;

  TAmdRegisterField = record
    Shift: Byte;
    Mask: LongWord;
  end;

function GetRegisterField(Value: LongWord; const Field: TAmdRegisterField): LongWord;
function SetRegisterField(Value: LongWord; const Field: TAmdRegisterField; FieldValue: LongWord): LongWord;

implementation

function GetRegisterField(Value: LongWord; const Field: TAmdRegisterField): LongWord;
begin
  Result := (Value and Field.Mask) shr Field.Shift;
end;

function SetRegisterField(Value: LongWord; const Field: TAmdRegisterField; FieldValue: LongWord): LongWord;
begin
  Result := (Value and not Field.Mask) or ((FieldValue shl Field.Shift) and Field.Mask);
end;

end.
