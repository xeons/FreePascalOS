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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  The chips of Linux 7.3.7's rtsx_pci_ids and rtsx_pci_init_chip's
  init_params switch: which chip file sets a device id up. An id not
  in the table is set up as the RTS5209, as Linux's default.
}
unit RtsxPci.Chips;

{$mode objfpc}{$H+}

interface

uses
  RtsxPci.Pcr;

const
  { rtsx_pci_ids: vendor 0x10EC, base class 0xFF (PCI_CLASS_OTHERS). }
  RtsxPciDeviceIds: array[0..13] of Word = (
    $5209, $5229, $5289, $5227, $522A, $5249, $5287, $5286, $524A, $525A, $5260, $5261, $5228, $5264);
  RtsxPciClassOthers = $FF;

{ The init_params of DeviceId. }
function RtsxInitParamsOf(DeviceId: Word): TRtsxInitParams;
{ Whether DeviceId is in rtsx_pci_ids. }
function RtsxPciDeviceKnown(DeviceId: Word): Boolean;

implementation

uses
  RtsxPci.Rts5209,
  RtsxPci.Rts5229,
  RtsxPci.Rtl8411,
  RtsxPci.Rts5227,
  RtsxPci.Rts5249,
  RtsxPci.Rts5260,
  RtsxPci.Rts5261,
  RtsxPci.Rts5228,
  RtsxPci.Rts5264;

function RtsxInitParamsOf(DeviceId: Word): TRtsxInitParams;
begin
  case DeviceId of
    $5229:
      Result := @Rts5229InitParams;
    $5289:
      Result := @Rtl8411InitParams;
    $5227:
      Result := @Rts5227InitParams;
    $522A:
      Result := @Rts522aInitParams;
    $5249:
      Result := @Rts5249InitParams;
    $524A:
      Result := @Rts524aInitParams;
    $525A:
      Result := @Rts525aInitParams;
    $5287:
      Result := @Rtl8411bInitParams;
    $5286:
      Result := @Rtl8402InitParams;
    $5260:
      Result := @Rts5260InitParams;
    $5261:
      Result := @Rts5261InitParams;
    $5228:
      Result := @Rts5228InitParams;
    $5264:
      Result := @Rts5264InitParams;
  else
    { default: and case 0x5209. }
    Result := @Rts5209InitParams;
  end;
end;

function RtsxPciDeviceKnown(DeviceId: Word): Boolean;
var
  Index: LongInt;
begin
  for Index := Low(RtsxPciDeviceIds) to High(RtsxPciDeviceIds) do
    if RtsxPciDeviceIds[Index] = DeviceId then
      Exit(True);
  Result := False;
end;

end.
