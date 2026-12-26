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
  The UEFI runtime services the kernel calls, as AArch64 firmware has
  them: the AAPCS64 calling convention, the kernel's own; UINTN 64
  bits.
}
unit Firmware.Arch.UefiCallTypes;

{$mode objfpc}

interface

type
  TUefiStatus = QWord;

  TUefiGetVariable = function(Name: PWideChar; Vendor: Pointer; Attributes: PLongWord; DataSize: PQWord;
    Data: Pointer): TUefiStatus;
  TUefiGetNextVariableName = function(NameSize: PQWord; Name: PWideChar; Vendor: Pointer): TUefiStatus;
  TUefiSetVariable = function(Name: PWideChar; Vendor: Pointer; Attributes: LongWord; DataSize: QWord;
    Data: Pointer): TUefiStatus;
  TUefiResetSystem = procedure(ResetType: LongWord; Status: TUefiStatus; DataSize: QWord; Data: Pointer);
  TUefiUpdateCapsule = function(CapsuleHeaders: PPointer; CapsuleCount: QWord; ScatterGatherList: QWord): TUefiStatus;
  TUefiQueryCapsuleCapabilities = function(CapsuleHeaders: PPointer; CapsuleCount: QWord; MaximumCapsuleSize: PQWord;
    ResetType: PLongWord): TUefiStatus;

implementation

end.
