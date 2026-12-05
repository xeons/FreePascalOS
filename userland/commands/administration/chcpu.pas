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
  chcpu - take processors offline and bring them back (root)

  chcpu -d LIST    takes the processors in LIST ("2-3,6") out of
                   scheduling: their threads, timed waits and timers go
                   to the others, and no new device interrupt goes there
  chcpu -e LIST    brings them back

  The boot processor (0) stays. CallSetProcessorOnline; lscpu shows
  which take threads.
}
program chcpu;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Errors,
  Sys.Processors,
  Util.CommandLine,
  Util.Messages,
  Sys.Streams;

const
  Usage = 'Usage: chcpu -d LIST | -e LIST'#10 +
    'Take processors offline (-d) or bring them back (-e); LIST like "2-3,6".'#10;

{ "2-3,6" into a mask. }
function ParseList(const Text: string; out Mask: TProcessorMask): Boolean;
var
  Parts: TStringArray;
  Part: string;
  Dash: Integer;
  Low, High, Number: Integer;
begin
  ClearProcessorMask(Mask);
  Result := Text <> '';
  Parts := Text.Split([',']);
  for Part in Parts do
  begin
    Dash := Pos('-', Part);
    if Dash = 0 then
    begin
      Result := Result and TryStrToInt(Part, Low);
      High := Low;
    end
    else
      Result := Result and TryStrToInt(Copy(Part, 1, Dash - 1), Low) and
        TryStrToInt(Copy(Part, Dash + 1, MaxInt), High);
    if not Result or (Low < 0) or (High < Low) or (High >= AbiMaximumProcessors) then
      Exit(False);
    for Number := Low to High do
      IncludeInMask(Mask, Number);
  end;
end;

var
  Mask: TProcessorMask;
  Online: Boolean;
  Index: Integer;
  Status: Int64;
  Failed: Boolean;
begin
  if (ParamCount <> 2) or ((ParamStr(1) <> '-d') and (ParamStr(1) <> '-e')) then
  begin
    PrintString(Usage);
    Halt(1);
  end;
  Online := ParamStr(1) = '-e';
  if not ParseList(ParamStr(2), Mask) then
    Fail(1, Format('not a list of processors: ''%s''', [ParamStr(2)]));
  Failed := False;
  for Index := 0 to AbiMaximumProcessors - 1 do
    if MaskHas(Mask, Index) then
    begin
      Status := SetProcessorOnline(Index, Online);
      if Status < 0 then
      begin
        PrintStringLine(Format('chcpu: processor %d: %s', [Index, StrPas(ErrorMessage(ErrorCodeOf(Status)))]));
        Failed := True;
      end
      else if Online then
        PrintStringLine(Format('processor %d enabled', [Index]))
      else
        PrintStringLine(Format('processor %d disabled', [Index]));
    end;
  if Failed then
    Halt(1);
end.
