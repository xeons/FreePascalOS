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
  What the camera test's parts share: checks (a failed one is printed
  and counted), descriptors written as hexadecimal text, and guarded
  buffers (bytes placed right before a page the process may not touch,
  so reading past them crashes the test).
}
unit CameraTestChecks;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils;

var
  Failures: Integer = 0;

procedure Check(Condition: Boolean; const What: string);
procedure CheckNumber(Actual, Expected: Int64; const What: string);
{ "09 04 00 ..." as bytes (spaces and line breaks ignored). }
function HexBytes(const Text: string): TBytes;
{ Length bytes copied from Source to the end of a page followed by an
  inaccessible one; valid until the next call. Length at most 4096. }
function GuardedCopy(Source: Pointer; Length: LongWord): PByte;

implementation

uses
  BaseUnix;

const
  GuardPageSize = 4096;

var
  GuardArea: PByte = nil;

procedure Check(Condition: Boolean; const What: string);
begin
  if not Condition then
  begin
    WriteLn('CAMERA TEST: failed: ', What);
    Inc(Failures);
  end;
end;

procedure CheckNumber(Actual, Expected: Int64; const What: string);
begin
  Check(Actual = Expected, What + ' is ' + IntToStr(Actual) + ', expected ' + IntToStr(Expected));
end;

function HexBytes(const Text: string): TBytes;
var
  Digits: string;
  Character: Char;
  Index: Integer;
begin
  Result := nil;
  Digits := '';
  for Character in Text do
    if Character in ['0'..'9', 'A'..'F', 'a'..'f'] then
      Digits := Digits + Character;
  SetLength(Result, Length(Digits) div 2);
  for Index := 0 to High(Result) do
    Result[Index] := StrToInt('$' + Copy(Digits, Index * 2 + 1, 2));
end;

procedure MapGuardArea;
begin
  GuardArea := PByte(Fpmmap(nil, 2 * GuardPageSize, PROT_READ or PROT_WRITE, MAP_PRIVATE or MAP_ANONYMOUS, -1, 0));
  if (GuardArea = nil) or (GuardArea = PByte(MAP_FAILED)) then
  begin
    WriteLn('CAMERA TEST: no guard pages');
    Halt(1);
  end;
  if Fpmprotect(GuardArea + GuardPageSize, GuardPageSize, PROT_NONE) <> 0 then
  begin
    WriteLn('CAMERA TEST: the guard page could not be protected');
    Halt(1);
  end;
end;

function GuardedCopy(Source: Pointer; Length: LongWord): PByte;
begin
  if GuardArea = nil then
    MapGuardArea;
  if Length > GuardPageSize then
    Length := GuardPageSize;
  Result := GuardArea + GuardPageSize - Length;
  if (Length > 0) and (Source <> nil) then
    Move(Source^, Result^, Length);
end;

end.
