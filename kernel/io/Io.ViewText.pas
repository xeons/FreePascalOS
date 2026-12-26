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
  Text written into a fixed buffer for a driver's diagnostic views
  (Io.DiagnosticFiles, the equivalent of Linux's debugfs files), with
  the printf widths the reference's views use: "%-32s" is AddLeft(Text,
  32), "%15s" AddRight, "%-16llu" AddDecimalLeft, "0x%-16x"
  AddHexLeft. Text past the buffer is dropped and Truncated set; the
  buffer stays terminated. Plain Pascal (host tests use it).
}
unit Io.ViewText;

{$mode objfpc}
{$pointermath on}

interface

type
  TViewText = record
    Buffer: PChar;
    Capacity: PtrUInt;
    Length: PtrUInt;
    Truncated: Boolean;
  end;

procedure StartViewText(out View: TViewText; Buffer: PChar; Capacity: PtrUInt);
procedure AddViewText(var View: TViewText; Text: PChar);
procedure AddViewCharacter(var View: TViewText; Character: Char);
procedure AddViewLine(var View: TViewText; Text: PChar);
{ Text then spaces to Width (%-Ns). }
procedure AddViewLeft(var View: TViewText; Text: PChar; Width: LongWord);
{ Spaces then Text to Width (%Ns). }
procedure AddViewRight(var View: TViewText; Text: PChar; Width: LongWord);
procedure AddViewDecimal(var View: TViewText; Value: QWord);
procedure AddViewSigned(var View: TViewText; Value: Int64);
procedure AddViewDecimalLeft(var View: TViewText; Value: QWord; Width: LongWord);
procedure AddViewDecimalRight(var View: TViewText; Value: QWord; Width: LongWord);
{ Lower case hexadecimal without a prefix (%x), at least Digits digits. }
procedure AddViewHex(var View: TViewText; Value: QWord; Digits: LongWord = 1);
procedure AddViewHexLeft(var View: TViewText; Value: QWord; Width: LongWord);
{ Value as text (for widths). }
function FormatViewDecimal(Value: QWord; Text: PChar): PChar;
function FormatViewHex(Value: QWord; Digits: LongWord; Text: PChar): PChar;

implementation

function TextSize(Text: PChar): PtrUInt;
begin
  Result := 0;
  if Text = nil then
    Exit;
  while Text[Result] <> #0 do
    Inc(Result);
end;

procedure StartViewText(out View: TViewText; Buffer: PChar; Capacity: PtrUInt);
begin
  View.Buffer := Buffer;
  View.Capacity := Capacity;
  View.Length := 0;
  View.Truncated := False;
  if (Buffer <> nil) and (Capacity > 0) then
    Buffer[0] := #0;
end;

procedure AddViewCharacter(var View: TViewText; Character: Char);
begin
  if (View.Buffer = nil) or (View.Length + 1 >= View.Capacity) then
  begin
    View.Truncated := True;
    Exit;
  end;
  View.Buffer[View.Length] := Character;
  Inc(View.Length);
  View.Buffer[View.Length] := #0;
end;

procedure AddViewText(var View: TViewText; Text: PChar);
var
  Index: PtrUInt;
begin
  if Text = nil then
    Exit;
  Index := 0;
  while Text[Index] <> #0 do
  begin
    AddViewCharacter(View, Text[Index]);
    Inc(Index);
  end;
end;

procedure AddViewLine(var View: TViewText; Text: PChar);
begin
  AddViewText(View, Text);
  AddViewCharacter(View, #10);
end;

procedure AddSpaces(var View: TViewText; Count: PtrUInt);
begin
  while Count > 0 do
  begin
    AddViewCharacter(View, ' ');
    Dec(Count);
  end;
end;

procedure AddViewLeft(var View: TViewText; Text: PChar; Width: LongWord);
var
  Size: PtrUInt;
begin
  Size := TextSize(Text);
  AddViewText(View, Text);
  if Size < Width then
    AddSpaces(View, Width - Size);
end;

procedure AddViewRight(var View: TViewText; Text: PChar; Width: LongWord);
var
  Size: PtrUInt;
begin
  Size := TextSize(Text);
  if Size < Width then
    AddSpaces(View, Width - Size);
  AddViewText(View, Text);
end;

function FormatViewDecimal(Value: QWord; Text: PChar): PChar;
var
  Digits: array[0..23] of Char;
  Count: LongInt;
  Index: LongInt;
begin
  Count := 0;
  repeat
    Digits[Count] := Char(Ord('0') + Value mod 10);
    Value := Value div 10;
    Inc(Count);
  until Value = 0;
  for Index := 0 to Count - 1 do
    Text[Index] := Digits[Count - 1 - Index];
  Text[Count] := #0;
  Result := Text;
end;

function FormatViewHex(Value: QWord; Digits: LongWord; Text: PChar): PChar;
const
  HexDigits: array[0..15] of Char = '0123456789abcdef';
var
  Reversed: array[0..23] of Char;
  Count: LongInt;
  Index: LongInt;
begin
  if Digits > 16 then
    Digits := 16;
  Count := 0;
  repeat
    Reversed[Count] := HexDigits[Value and $F];
    Value := Value shr 4;
    Inc(Count);
  until (Value = 0) and (Count >= Digits);
  for Index := 0 to Count - 1 do
    Text[Index] := Reversed[Count - 1 - Index];
  Text[Count] := #0;
  Result := Text;
end;

procedure AddViewDecimal(var View: TViewText; Value: QWord);
var
  Text: array[0..23] of Char;
begin
  AddViewText(View, FormatViewDecimal(Value, @Text[0]));
end;

procedure AddViewSigned(var View: TViewText; Value: Int64);
begin
  if Value < 0 then
  begin
    AddViewCharacter(View, '-');
    AddViewDecimal(View, QWord(-(Value + 1)) + 1);
  end
  else
    AddViewDecimal(View, QWord(Value));
end;

procedure AddViewDecimalLeft(var View: TViewText; Value: QWord; Width: LongWord);
var
  Text: array[0..23] of Char;
begin
  AddViewLeft(View, FormatViewDecimal(Value, @Text[0]), Width);
end;

procedure AddViewDecimalRight(var View: TViewText; Value: QWord; Width: LongWord);
var
  Text: array[0..23] of Char;
begin
  AddViewRight(View, FormatViewDecimal(Value, @Text[0]), Width);
end;

procedure AddViewHex(var View: TViewText; Value: QWord; Digits: LongWord);
var
  Text: array[0..23] of Char;
begin
  AddViewText(View, FormatViewHex(Value, Digits, @Text[0]));
end;

procedure AddViewHexLeft(var View: TViewText; Value: QWord; Width: LongWord);
var
  Text: array[0..23] of Char;
begin
  AddViewLeft(View, FormatViewHex(Value, 1, @Text[0]), Width);
end;

end.
