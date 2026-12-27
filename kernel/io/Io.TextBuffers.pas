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
  Text appended to fixed buffers: the device manager's identifiers,
  locations and reasons ("pci:v8086d2922", "0000:00:1f.2"). Each call
  adds to the zero-terminated text already in Buffer, never past
  Capacity - 1 characters, and keeps it terminated. Plain Pascal (the
  device matching test runs it on the build machine).
}
unit Io.TextBuffers;

{$mode objfpc}
{$pointermath on}

interface

procedure AppendText(Buffer: PChar; Capacity: PtrUInt; Text: PChar);
{ Digits hexadecimal digits at least, capitals. }
procedure AppendHexText(Buffer: PChar; Capacity: PtrUInt; Value: QWord; Digits: LongWord);
procedure AppendDecimalText(Buffer: PChar; Capacity: PtrUInt; Value: QWord);

implementation

uses
  Runtime.Text;

procedure AppendText(Buffer: PChar; Capacity: PtrUInt; Text: PChar);
var
  Length: PtrUInt;
  Index: PtrUInt;
begin
  if (Buffer = nil) or (Capacity = 0) or (Text = nil) then
    Exit;
  Length := TextLength(Buffer);
  Index := 0;
  while (Length + 1 < Capacity) and (Text[Index] <> #0) do
  begin
    Buffer[Length] := Text[Index];
    Inc(Length);
    Inc(Index);
  end;
  Buffer[Length] := #0;
end;

procedure AppendHexText(Buffer: PChar; Capacity: PtrUInt; Value: QWord; Digits: LongWord);
var
  Number: TNumberText;
begin
  AppendText(Buffer, Capacity, FormatHexadecimal(Value, Digits, Number));
end;

procedure AppendDecimalText(Buffer: PChar; Capacity: PtrUInt; Value: QWord);
var
  Number: TNumberText;
begin
  AppendText(Buffer, Capacity, FormatDecimal(Value, Number));
end;

end.
