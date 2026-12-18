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
  Starting the game: java with the command line McLauncher.Arguments
  makes, in the game folder, in a process group of its own (as the
  desktop starts programs), its output and errors appended to
  launcher.log there (the start of each game marked, the access token
  never written).
}
unit McLauncher.Launching;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils;

{ Starts JavaPath with Arguments in GameFolder; the process handle
  (the caller's to close), or -1 and Problem. }
function StartGame(const JavaPath: string; const Arguments: TStringArray; const GameFolder, LogPath,
  ShownLine: string; out Problem: string): Int64;

implementation

uses
  Classes,
  Abi.SystemCalls,
  Sys.Files,
  Sys.Objects,
  Sys.Processes;

procedure MarkLog(const LogPath, ShownLine: string);
var
  Log: TFileStream;
  Text: string;
begin
  Text := LineEnding + '--- ' + FormatDateTime('yyyy-mm-dd hh:nn:ss', Now) + ' starting: ' + ShownLine +
    LineEnding;
  try
    if FileExists(LogPath) then
      Log := TFileStream.Create(LogPath, fmOpenReadWrite or fmShareDenyNone)
    else
      Log := TFileStream.Create(LogPath, fmCreate);
    try
      Log.Seek(0, soEnd);
      Log.WriteBuffer(Text[1], Length(Text));
    finally
      Log.Free;
    end;
  except
    { A log that cannot be written does not keep the game from starting. }
  end;
end;

function StartGame(const JavaPath: string; const Arguments: TStringArray; const GameFolder, LogPath,
  ShownLine: string; out Problem: string): Int64;
var
  Vector: array of PChar;
  Index: Integer;
  Options: TProcessOptions;
  Output: Int64;
begin
  Problem := '';
  if not FileExists(JavaPath) then
  begin
    Problem := JavaPath + ' is not there: the openjdk package is needed';
    Exit(-1);
  end;
  ForceDirectories(GameFolder);
  MarkLog(LogPath, ShownLine);
  Vector := nil;
  SetLength(Vector, Length(Arguments) + 2);
  Vector[0] := PChar(JavaPath);
  for Index := 0 to High(Arguments) do
    Vector[Index + 1] := PChar(Arguments[Index]);
  Vector[Length(Arguments) + 1] := nil;
  DefaultProcessOptions(Options);
  Options.WorkingDirectory := PChar(GameFolder);
  Options.GroupId := GroupNew;
  Output := OpenFile(PChar(LogPath), OpenWrite or OpenCreate or OpenAppend);
  if Output >= 0 then
  begin
    Options.OutputHandle := Output;
    Options.ErrorHandle := Output;
  end;
  Result := StartProgram(PChar(JavaPath), @Vector[0], Options);
  if Output >= 0 then
    CloseHandle(Output);
  if Result < 0 then
  begin
    Problem := Format('%s could not be started (error %d)', [JavaPath, Result]);
    Result := -1;
  end;
end;

end.
