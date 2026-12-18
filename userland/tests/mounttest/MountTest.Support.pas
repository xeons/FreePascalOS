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
  What the checks of mounttest share: where they work, the count of
  checks and failures, and small helpers for files and mounts.
}
unit MountTest.Support;

{$mode objfpc}
{$H+}

interface

const
  WorkDirectory = '/tmp/mounttest';
  MountPoint = '/tmp/mounttest/mem';

var
  Failures: Integer = 0;
  Checks: Integer = 0;

{ Notes a check and prints its line. }
procedure Check(const Name: string; Passed: Boolean);
function VolumeNumberOf(const Path: string): LongWord;
function WriteText(const Path, Text: string): Boolean;
{ What the file at Path holds (its first 256 bytes), '' if none. }
function ReadText(const Path: string): string;
{ Something is mounted at Path (as the caller's namespace has it). }
function IsMounted(const Path: string): Boolean;
{ The bind mount listed at Path: its root, or '' if none. }
function BindRootAt(const Path: string): string;
{ Runs Arguments (a program and its arguments) and gives its exit
  status (-1 if it did not start); NewNamespace starts it with a mount
  namespace of its own. }
function RunWith(const Arguments: array of string; NewNamespace: Boolean): LongInt;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Errors,
  Sys.Files,
  Sys.Mounts,
  Sys.Processes,
  Sys.Streams;

procedure Check(const Name: string; Passed: Boolean);
begin
  Inc(Checks);
  if Passed then
    PrintStringLine('mounttest: pass: ' + Name)
  else
  begin
    PrintStringLine('mounttest: FAIL: ' + Name);
    Inc(Failures);
  end;
  FlushStream(StandardOutput);
end;

function VolumeNumberOf(const Path: string): LongWord;
var
  Information: TFileInformation;
begin
  Result := 0;
  if GetFileInformation(PChar(Path), Information) = ErrorNone then
    Result := Information.VolumeNumber;
end;

function WriteText(const Path, Text: string): Boolean;
var
  Handle: Int64;
begin
  Handle := OpenFile(PChar(Path), OpenWrite or OpenCreate or OpenTruncate);
  if Handle < 0 then
    Exit(False);
  Result := (Text = '') or (WriteAll(Handle, PChar(Text), Length(Text)) = ErrorNone);
  CloseFile(Handle);
end;

function ReadText(const Path: string): string;
var
  Handle: Int64;
  Buffer: array[0..255] of Char;
  Count: Int64;
begin
  Result := '';
  Handle := OpenFile(PChar(Path), OpenRead);
  if Handle < 0 then
    Exit;
  Count := ReadFile(Handle, @Buffer[0], SizeOf(Buffer));
  if Count > 0 then
    SetString(Result, PChar(@Buffer[0]), Count);
  CloseFile(Handle);
end;

function IsMounted(const Path: string): Boolean;
var
  Index: Integer;
  Description: TMountDescription;
begin
  Index := 0;
  while GetMountDescription(Index, Description) do
  begin
    if Description.IsAtDirectory and (Description.MountPoint = Path) then
      Exit(True);
    Inc(Index);
  end;
  Result := False;
end;

function BindRootAt(const Path: string): string;
var
  Index: Integer;
  Description: TMountDescription;
begin
  Index := 0;
  while GetMountDescription(Index, Description) do
  begin
    if Description.IsBindMount and (Description.MountPoint = Path) then
      Exit(Description.Root);
    Inc(Index);
  end;
  Result := '';
end;

function RunWith(const Arguments: array of string; NewNamespace: Boolean): LongInt;
var
  Options: TProcessOptions;
  Pointers: array of PChar;
  Index: Integer;
  Handle: Int64;
begin
  Pointers := nil;
  SetLength(Pointers, Length(Arguments) + 1);
  for Index := 0 to High(Arguments) do
    Pointers[Index] := PChar(Arguments[Index]);
  Pointers[Length(Arguments)] := nil;
  DefaultProcessOptions(Options);
  Options.NewMountNamespace := NewNamespace;
  Handle := StartProgram(PChar(Arguments[0]), @Pointers[0], Options);
  if Handle < 0 then
    Exit(-1);
  Result := WaitForProgram(Handle);
end;

end.
