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
  Identifiers of this very machine replaced by placeholders, for
  reports that leave the machine: serial numbers ("serial-1"),
  hardware addresses ("address-1"), unique IDs and user names in paths
  ("/home/user-1"). The same value always gets the same placeholder in
  one report, so two devices that share a serial still show it; a
  report made with --include-identifiers keeps the values.
}
unit Devices.Placeholders;

{$mode objfpc}{$H+}

interface

uses
  Classes,
  SysUtils,
  StrUtils;

type
  TPlaceholders = class
  private
    FValues: TStringList;
    FCounts: TStringList;
  public
    constructor Create;
    destructor Destroy; override;
    { The placeholder for Value ("serial-2"); '' stays ''. }
    function Replace(const Kind, Value: string): string;
    { Line with the identifiers it holds replaced: hardware addresses,
      user names in /home paths, and what follows "serial" (an EDID's or
      a PCI Express serial number line). }
    function ScrubLine(const Line: string): string;
    procedure ScrubLines(Lines: TStrings);
  end;

{ Is Text six hexadecimal byte pairs with colons or dashes
  ("8c:16:45:aa:bb:cc")? }
function IsHardwareAddress(const Text: string): Boolean;

implementation

constructor TPlaceholders.Create;
begin
  inherited Create;
  FValues := TStringList.Create;
  FCounts := TStringList.Create;
end;

destructor TPlaceholders.Destroy;
begin
  FCounts.Free;
  FValues.Free;
  inherited Destroy;
end;

function TPlaceholders.Replace(const Kind, Value: string): string;
var
  Index: Integer;
  Count: Integer;
begin
  if Value = '' then
    Exit('');
  Index := FValues.IndexOfName(Kind + '|' + Value);
  if Index >= 0 then
    Exit(FValues.ValueFromIndex[Index]);
  Index := FCounts.IndexOfName(Kind);
  if Index >= 0 then
  begin
    Count := StrToInt(FCounts.ValueFromIndex[Index]) + 1;
    FCounts.ValueFromIndex[Index] := IntToStr(Count);
  end
  else
  begin
    Count := 1;
    FCounts.Add(Kind + '=1');
  end;
  Result := Kind + '-' + IntToStr(Count);
  FValues.Add(Kind + '|' + Value + '=' + Result);
end;

function IsHexDigit(Character: Char): Boolean;
begin
  Result := Character in ['0'..'9', 'a'..'f', 'A'..'F'];
end;

function IsHardwareAddress(const Text: string): Boolean;
var
  Index: Integer;
begin
  Result := False;
  if Length(Text) <> 17 then
    Exit;
  for Index := 1 to 17 do
    if (Index mod 3) = 0 then
    begin
      if not (Text[Index] in [':', '-']) or (Text[Index] <> Text[3]) then
        Exit;
    end
    else if not IsHexDigit(Text[Index]) then
      Exit;
  Result := True;
end;

function TPlaceholders.ScrubLine(const Line: string): string;
var
  Position: Integer;
  Finish: Integer;
  Lower: string;
  Serial: Integer;
  Value: string;
begin
  Result := Line;
  { Hardware addresses anywhere in the line. }
  Position := 1;
  while Position + 16 <= Length(Result) do
  begin
    if IsHardwareAddress(Copy(Result, Position, 17)) and
       ((Position = 1) or not IsHexDigit(Result[Position - 1])) and
       ((Position + 17 > Length(Result)) or not IsHexDigit(Result[Position + 17])) then
    begin
      Value := Replace('address', LowerCase(Copy(Result, Position, 17)));
      Result := Copy(Result, 1, Position - 1) + Value + Copy(Result, Position + 17, MaxInt);
      Inc(Position, Length(Value));
    end
    else
      Inc(Position);
  end;
  { User names in home folders. }
  Position := PosEx('/home/', Result, 1);
  while Position > 0 do
  begin
    Finish := Position + 6;
    while (Finish <= Length(Result)) and not (Result[Finish] in ['/', ' ', '"', '''', #9]) do
      Inc(Finish);
    Value := Copy(Result, Position + 6, Finish - Position - 6);
    if (Value <> '') and (Copy(Value, 1, 5) <> 'user-') then
    begin
      Value := Replace('user', Value);
      Result := Copy(Result, 1, Position + 5) + Value + Copy(Result, Finish, MaxInt);
    end;
    Position := PosEx('/home/', Result, Position + 6 + Length(Value));
  end;
  { What follows "serial" up to the end of the field. }
  Lower := LowerCase(Result);
  Serial := Pos('serial', Lower);
  if (Serial > 0) and (Pos('serial bus', Lower) = 0) and (Pos('serial port', Lower) = 0) and
     (Pos('serial-', Lower) = 0) then
  begin
    Position := Serial + 6;
    while (Position <= Length(Result)) and not (Result[Position] in [':', ' ']) do
      Inc(Position);
    if (Position <= Length(Result)) and (Result[Position] = ' ') and (Position < Length(Result)) and
       (Copy(Lower, Position, 8) = ' number ') then
      Inc(Position, 7);
    while (Position <= Length(Result)) and (Result[Position] in [':', ' ', '=']) do
      Inc(Position);
    Finish := Position;
    while (Finish <= Length(Result)) and not (Result[Finish] in [',', ';', ')', #9]) do
      Inc(Finish);
    Value := Trim(Copy(Result, Position, Finish - Position));
    if (Value <> '') and (Value <> '0') and (Copy(Value, 1, 3) <> 'has') and (Copy(Value, 1, 4) <> 'none') then
      Result := Copy(Result, 1, Position - 1) + Replace('serial', Value) + Copy(Result, Finish, MaxInt);
  end;
end;

procedure TPlaceholders.ScrubLines(Lines: TStrings);
var
  Index: Integer;
begin
  for Index := 0 to Lines.Count - 1 do
    Lines[Index] := ScrubLine(Lines[Index]);
end;

end.
