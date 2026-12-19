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
  Report descriptors of precision touchpads for the touchpad host test,
  put together item by item the way the precision touchpad protocol's
  sample descriptors are laid out:

    ParallelDescriptor  a mouse collection (report 1) for the legacy
                        mode, then the Touch Pad collection (report 4)
                        with five fingers in one report (confidence, tip,
                        a 3-bit contact id, 16-bit X 0-3200 over 110 mm
                        and Y 0-2000 over 69 mm in centimetres with
                        exponent -2), scan time, contact count and
                        button 1; feature report 2 (contact count
                        maximum and pad type in four bits each), report
                        5 (a 256-byte vendor blob); then the Device
                        Configuration collection: input mode (feature 3)
                        and surface and button switches (feature 6);
    HybridDescriptor    laid out like PixArt's (the Framework Laptop 16's
                        093A:0274): two fingers a report in the touch
                        pad's report 3, X 0-1279 and Y 0-799 in inches
                        with exponent -3 (4.4 by 2.75 inches), width and
                        height, contact count maximum 5 (feature 9),
                        input mode feature 10, latency mode.
}
unit TouchpadDescriptors;

{$mode objfpc}

interface

type
  TByteList = array of Byte;

function ParallelDescriptor: TByteList;
function HybridDescriptor: TByteList;

implementation

var
  Building: TByteList;

procedure Put(const Bytes: array of Byte);
var
  Index: Integer;
  Start: Integer;
begin
  Start := Length(Building);
  SetLength(Building, Start + Length(Bytes));
  for Index := 0 to High(Bytes) do
    Building[Start + Index] := Bytes[Index];
end;

{ A short item with a 2-byte value. }
procedure PutWord(Prefix: Byte; Value: Word);
begin
  Put([Prefix or 2, Byte(Value), Byte(Value shr 8)]);
end;

procedure MouseCollection;
begin
  Put([$05, $01, $09, $02, $A1, $01, $85, $01, $09, $01, $A1, $00,
    $05, $09, $19, $01, $29, $02, $15, $00, $25, $01, $75, $01, $95, $02, $81, $02,
    $95, $06, $81, $03,
    $05, $01, $09, $30, $09, $31, $15, $81, $25, $7F, $75, $08, $95, $02, $81, $06,
    $C0, $C0]);
end;

{ One finger's logical collection; the X and Y maxima and units given. }
procedure Finger(LogicalX, PhysicalX, LogicalY, PhysicalY: Word; UnitCode, Exponent: Byte; WithSize: Boolean);
begin
  Put([$05, $0D, $09, $22, $A1, $02]);
  Put([$15, $00, $25, $01, $09, $47, $09, $42, $95, $02, $75, $01, $81, $02]);
  Put([$95, $01, $75, $03, $25, $05, $09, $51, $81, $02]);
  Put([$75, $01, $95, $03, $81, $03]);
  Put([$05, $01, $15, $00, $75, $10, $55, Exponent, $65, UnitCode, $35, $00]);
  PutWord($24, LogicalX);
  PutWord($44, PhysicalX);
  Put([$09, $30, $95, $01, $81, $02]);
  PutWord($24, LogicalY);
  PutWord($44, PhysicalY);
  Put([$09, $31, $81, $02]);
  if WithSize then
  begin
    { Width and height: logical 0-127 over the same unit, 8 bits. }
    Put([$05, $0D, $15, $00, $25, $7F, $35, $00, $45, $7F, $75, $08, $95, $01, $09, $48, $81, $02,
      $09, $49, $81, $02]);
  end;
  Put([$C0]);
end;

procedure ReportTail(WithButton: Boolean);
begin
  { Scan time: 16 bits in 100 us steps. }
  Put([$05, $0D, $55, $0C, $66, $01, $10, $47, $FF, $FF, $00, $00, $27, $FF, $FF, $00, $00,
    $75, $10, $95, $01, $09, $56, $81, $02]);
  { Contact count. }
  Put([$09, $54, $15, $00, $25, $7F, $95, $01, $75, $08, $81, $02]);
  if WithButton then
    Put([$05, $09, $09, $01, $15, $00, $25, $01, $75, $01, $95, $01, $81, $02, $95, $07, $81, $03]);
end;

function ParallelDescriptor: TByteList;
var
  Index: Integer;
begin
  Building := nil;
  MouseCollection;
  Put([$05, $0D, $09, $05, $A1, $01, $85, $04]);
  for Index := 1 to 5 do
    Finger(3200, 1100, 2000, 690, $11, $0E, False);
  ReportTail(True);
  { Feature 2: contact count maximum, pad type. }
  Put([$05, $0D, $85, $02, $09, $55, $09, $59, $75, $04, $95, $02, $25, $0F, $B1, $02]);
  { Feature 5: the certification blob. }
  Put([$06, $00, $FF, $85, $05, $09, $C5, $15, $00, $26, $FF, $00, $75, $08, $96, $00, $01, $B1, $02]);
  Put([$C0]);
  { Device configuration. }
  Put([$05, $0D, $09, $0E, $A1, $01, $85, $03, $09, $22, $A1, $02, $09, $52, $15, $00, $25, $0A, $75, $08,
    $95, $01, $B1, $02, $C0,
    $09, $22, $A1, $00, $85, $06, $09, $57, $09, $58, $75, $01, $95, $02, $25, $01, $B1, $02,
    $95, $06, $B1, $03, $C0, $C0]);
  Result := Building;
end;

function HybridDescriptor: TByteList;
begin
  Building := nil;
  Put([$05, $0D, $09, $05, $A1, $01, $85, $03]);
  Finger(1279, 4400, 799, 2750, $13, $0D, True);
  Finger(1279, 4400, 799, 2750, $13, $0D, True);
  ReportTail(True);
  { Feature 9: contact count maximum; latency mode in feature 11. }
  Put([$05, $0D, $85, $09, $09, $55, $15, $00, $25, $05, $75, $08, $95, $01, $B1, $02]);
  Put([$85, $0B, $09, $60, $25, $01, $75, $01, $95, $01, $B1, $02, $95, $07, $B1, $03]);
  Put([$C0]);
  Put([$05, $0D, $09, $0E, $A1, $01, $85, $0A, $09, $23, $A1, $02, $09, $52, $15, $00, $25, $0A, $75, $08,
    $95, $01, $B1, $02, $C0, $C0]);
  Result := Building;
end;

end.
