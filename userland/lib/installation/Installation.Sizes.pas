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
  Sizes as people write them in an answers file or a size box: bytes,
  or a number with K, M, G or T (powers of 1024, an optional "iB" or
  "B" after it), or "max" for as much as there is; and back to text.
}
unit Installation.Sizes;

{$mode objfpc}
{$H+}

interface

{ False for anything else. "max" (and "rest") give 0, which plans read
  as the rest of the free space. }
function ParseSize(const Text: string; out Bytes: QWord): Boolean;
{ "256 MiB", "1.5 GiB", "512 bytes". }
function SizeToText(Bytes: QWord): string;

implementation

uses
  SysUtils;

function ParseSize(const Text: string; out Bytes: QWord): Boolean;
var
  Trimmed, Digits, UnitText: string;
  Position: Integer;
  Value: QWord;
  Shift: Integer;
begin
  Bytes := 0;
  Trimmed := LowerCase(Trim(Text));
  if (Trimmed = 'max') or (Trimmed = 'rest') then
    Exit(True);
  Position := 1;
  while (Position <= Length(Trimmed)) and (Trimmed[Position] in ['0'..'9']) do
    Inc(Position);
  Digits := Copy(Trimmed, 1, Position - 1);
  UnitText := Trim(Copy(Trimmed, Position, MaxInt));
  if (Digits = '') or not TryStrToQWord(Digits, Value) then
    Exit(False);
  if (UnitText = '') or (UnitText = 'b') then
    Shift := 0
  else
  begin
    case UnitText[1] of
      'k': Shift := 10;
      'm': Shift := 20;
      'g': Shift := 30;
      't': Shift := 40;
    else
      Exit(False);
    end;
    Delete(UnitText, 1, 1);
    if (UnitText <> '') and (UnitText <> 'b') and (UnitText <> 'ib') then
      Exit(False);
  end;
  if (Shift > 0) and (Value > (High(QWord) shr Shift)) then
    Exit(False);
  Bytes := Value shl Shift;
  Result := Bytes > 0;
end;

function SizeToText(Bytes: QWord): string;
const
  Units: array[1..4] of string = ('KiB', 'MiB', 'GiB', 'TiB');
var
  Level: Integer;
  Value: Double;
begin
  if Bytes < 1024 then
    Exit(IntToStr(Bytes) + ' bytes');
  Level := 0;
  Value := Bytes;
  while (Value >= 1024) and (Level < High(Units)) do
  begin
    Value := Value / 1024;
    Inc(Level);
  end;
  if (Value >= 100) or (Frac(Value) < 0.05) then
    Result := IntToStr(Round(Value)) + ' ' + Units[Level]
  else
    Result := FormatFloat('0.0', Value) + ' ' + Units[Level];
end;

end.
