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

{ The checks' bookkeeping for tools/AmdGpuLogicTest, and little-endian
  writers for the binaries the tests build. }
unit AmdTestSupport;

{$mode objfpc}

interface

uses
  SysUtils;

var
  Checks: Integer = 0;
  Failures: Integer = 0;

procedure Check(Condition: Boolean; const What: string);
procedure CheckNumber(Actual, Expected: QWord; const What: string);

procedure Put16(Data: PByte; Offset: LongWord; Value: Word);
procedure Put32(Data: PByte; Offset: LongWord; Value: LongWord);
procedure Put64(Data: PByte; Offset: LongWord; Value: QWord);
procedure PutText(Data: PByte; Offset: LongWord; const Text: string);

{ The whole file at Path in Data; False if it is not there. }
function ReadWholeFile(const Path: string; out Data: TBytes): Boolean;

{ linux-firmware's folder, with a slash at the end: the test's argument,
  else ~/Downloads/sources/linux-firmware. }
function LinuxFirmwareDirectory: string;

implementation

uses
  Classes;

procedure Check(Condition: Boolean; const What: string);
begin
  Inc(Checks);
  if not Condition then
  begin
    WriteLn('AMDGPU LOGIC TEST: failed: ', What);
    Inc(Failures);
  end;
end;

procedure CheckNumber(Actual, Expected: QWord; const What: string);
begin
  Check(Actual = Expected, What + ' is $' + IntToHex(Actual, 1) + ', expected $' + IntToHex(Expected, 1));
end;

procedure Put16(Data: PByte; Offset: LongWord; Value: Word);
begin
  Data[Offset] := Value and $FF;
  Data[Offset + 1] := Value shr 8;
end;

procedure Put32(Data: PByte; Offset: LongWord; Value: LongWord);
begin
  Put16(Data, Offset, Value and $FFFF);
  Put16(Data, Offset + 2, Value shr 16);
end;

procedure Put64(Data: PByte; Offset: LongWord; Value: QWord);
begin
  Put32(Data, Offset, Value and $FFFFFFFF);
  Put32(Data, Offset + 4, Value shr 32);
end;

procedure PutText(Data: PByte; Offset: LongWord; const Text: string);
var
  Index: Integer;
begin
  for Index := 1 to Length(Text) do
    Data[Offset + LongWord(Index) - 1] := Ord(Text[Index]);
end;

function ReadWholeFile(const Path: string; out Data: TBytes): Boolean;
var
  Stream: TFileStream;
begin
  Data := nil;
  if not FileExists(Path) then
    Exit(False);
  Stream := TFileStream.Create(Path, fmOpenRead or fmShareDenyNone);
  try
    SetLength(Data, Stream.Size);
    if Stream.Size > 0 then
      Stream.ReadBuffer(Data[0], Stream.Size);
  finally
    Stream.Free;
  end;
  Result := True;
end;

function LinuxFirmwareDirectory: string;
begin
  if (ParamCount >= 1) and (ParamStr(1) <> '') then
    Result := IncludeTrailingPathDelimiter(ParamStr(1))
  else
    Result := GetEnvironmentVariable('HOME') + '/Downloads/sources/linux-firmware/';
end;

end.
