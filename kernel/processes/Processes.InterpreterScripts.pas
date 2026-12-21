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
  Scripts run as programs: a file whose first line is "#!INTERPRETER
  [ARGUMENT]" runs as INTERPRETER, as on Linux and the BSDs (shell
  scripts, curl-config, git's hooks and helper scripts). Used by
  CallCreateProcess and by exec.

  The line ends at the first line feed and must fit in
  InterpreterLineCapacity bytes; spaces and tabs before the
  interpreter's path and around the argument are left out, and
  everything after the path is one argument (none when empty). The
  interpreter gets as its arguments its path as written, the argument,
  the script's path (absolute) and then the caller's arguments after the
  first. The interpreter may be a script itself, MaximumInterpreterDepth
  deep: a chain of A -> B -> C gives C's line's path and argument, then
  B's, then A's path, then the arguments. A script's set-user-ID and
  set-group-ID bits do nothing (the interpreter's own do, as for any
  program); the interpreter must be a program the caller may run.
}
unit Processes.InterpreterScripts;

{$mode objfpc}

interface

uses
  FileSystem.Files,
  Processes.Process,
  Processes.ProgramArguments;

const
  { The first line's bytes, "#!" and the line feed included (Linux's
    BINPRM_BUF_SIZE). }
  InterpreterLineCapacity = 256;
  MaximumInterpreterDepth = 4;

type
  { The interpreters a program turned out to need, outermost (the
    script's own line) first. }
  TInterpreterChain = record
    Depth: Integer;
    ScriptPath: array[0..ProcessPathCapacity - 1] of Char;
    Interpreters: array[0..MaximumInterpreterDepth - 1, 0..InterpreterLineCapacity - 1] of Char;
    Arguments: array[0..MaximumInterpreterDepth - 1, 0..InterpreterLineCapacity - 1] of Char;
    { The line of a program past the deepest level, only looked at. }
    SpareInterpreter, SpareArgument: array[0..InterpreterLineCapacity - 1] of Char;
  end;
  PInterpreterChain = ^TInterpreterChain;

{ Splits a first line (Line, Count bytes read from the file's start) into
  the interpreter's path and argument. False when the bytes are not a
  script's ("#!" missing); Error tells a script with a bad line
  (ErrorBadExecutable: no interpreter, or no line feed within
  InterpreterLineCapacity bytes of a longer file). Count less than the
  capacity is the whole file. }
function ParseInterpreterLine(Line: PChar; Count: PtrUInt; Interpreter, Argument: PChar;
  out Error: LongInt): Boolean;

{ When ProgramFile (opened and checked by OpenProgramFile for UserPath and
  KernelPath, Credentials as it left them) is a script, follows its
  interpreter lines: ProgramFile becomes the interpreter's file, opened
  and checked the same way from BaseCredentials (what the caller would
  run as before any set-user-ID change), UserPath (ProcessPathCapacity)
  and KernelPath (KernelPathCapacity) become its paths, Credentials and
  ImageUnreadable its own, and Chain (the caller's to free with
  FreeInterpreterChain) records what ApplyInterpreterChain puts in front
  of the arguments. Chain is nil for a program that is no script. On an
  error ProgramFile is closed and nil. }
function FollowInterpreterScripts(Caller: PProcess; UserPath, KernelPath: PChar;
  const BaseCredentials: TProcessCredentials; var Credentials: TProcessCredentials;
  var ProgramFile: POpenFile; var ImageUnreadable: Boolean; out Chain: PInterpreterChain): LongInt;

{ Arguments as the interpreter gets them (nothing changes for a nil
  Chain). }
function ApplyInterpreterChain(Chain: PInterpreterChain; var Arguments: TStringList): LongInt;

procedure FreeInterpreterChain(Chain: PInterpreterChain);

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Abi.SystemCalls,
  Memory.KernelHeap,
  FileSystem.Types,
  Processes.Paths;

function IsBlank(Character: Char): Boolean;
begin
  Result := (Character = ' ') or (Character = #9);
end;

function ParseInterpreterLine(Line: PChar; Count: PtrUInt; Interpreter, Argument: PChar;
  out Error: LongInt): Boolean;
var
  LineEnd, Position, PathStart, PathEnd, ArgumentStart, ArgumentEnd: PtrUInt;
begin
  Error := ErrorNone;
  Interpreter[0] := #0;
  Argument[0] := #0;
  if (Count < 2) or (Line[0] <> '#') or (Line[1] <> '!') then
    Exit(False);
  Result := True;
  LineEnd := 2;
  while (LineEnd < Count) and (Line[LineEnd] <> #10) do
    Inc(LineEnd);
  { A file longer than the line's room needs its line feed in it. }
  if (LineEnd = Count) and (Count >= InterpreterLineCapacity) then
  begin
    Error := ErrorBadExecutable;
    Exit;
  end;
  Position := 2;
  while (Position < LineEnd) and IsBlank(Line[Position]) do
    Inc(Position);
  PathStart := Position;
  while (Position < LineEnd) and not IsBlank(Line[Position]) and (Line[Position] <> #0) do
    Inc(Position);
  PathEnd := Position;
  if PathEnd = PathStart then
  begin
    Error := ErrorBadExecutable;
    Exit;
  end;
  while (Position < LineEnd) and IsBlank(Line[Position]) do
    Inc(Position);
  ArgumentStart := Position;
  ArgumentEnd := LineEnd;
  while (ArgumentEnd > ArgumentStart) and IsBlank(Line[ArgumentEnd - 1]) do
    Dec(ArgumentEnd);
  { Both fit: the line is shorter than InterpreterLineCapacity. }
  CopyMemory(Interpreter, @Line[PathStart], PathEnd - PathStart);
  Interpreter[PathEnd - PathStart] := #0;
  CopyMemory(Argument, @Line[ArgumentStart], ArgumentEnd - ArgumentStart);
  Argument[ArgumentEnd - ArgumentStart] := #0;
end;

procedure FreeInterpreterChain(Chain: PInterpreterChain);
begin
  if Chain <> nil then
    FreeKernelMemory(Chain);
end;

{ Reads the file's first line; True with the interpreter's path and
  argument when it is a script. }
function ReadInterpreterLine(ProgramFile: POpenFile; Interpreter, Argument: PChar; out IsScript: Boolean): LongInt;
var
  Line: array[0..InterpreterLineCapacity - 1] of Char;
  Count: QWord;
begin
  IsScript := False;
  if ReadFromFileAt(ProgramFile, 0, @Line[0], InterpreterLineCapacity, Count) <> StatusSuccess then
    Exit(ErrorIo);
  IsScript := ParseInterpreterLine(@Line[0], Count, Interpreter, Argument, Result);
end;

function FollowInterpreterScripts(Caller: PProcess; UserPath, KernelPath: PChar;
  const BaseCredentials: TProcessCredentials; var Credentials: TProcessCredentials;
  var ProgramFile: POpenFile; var ImageUnreadable: Boolean; out Chain: PInterpreterChain): LongInt;
var
  IsScript: Boolean;
  Level: Integer;
begin
  Chain := PInterpreterChain(AllocateZeroedKernelMemory(SizeOf(TInterpreterChain)));
  if Chain = nil then
    Result := ErrorOutOfMemory
  else
  begin
    Level := 0;
    repeat
      if Level = MaximumInterpreterDepth then
      begin
        { One more script than the chain holds? }
        Result := ReadInterpreterLine(ProgramFile, @Chain^.SpareInterpreter[0], @Chain^.SpareArgument[0],
          IsScript);
        if (Result = ErrorNone) and IsScript then
          Result := ErrorTooManyLinks;
        Break;
      end;
      Result := ReadInterpreterLine(ProgramFile, @Chain^.Interpreters[Level][0], @Chain^.Arguments[Level][0],
        IsScript);
      if (Result <> ErrorNone) or not IsScript then
        Break;
      if Level = 0 then
        CopyText(@Chain^.ScriptPath[0], UserPath, ProcessPathCapacity);
      Inc(Level);
      Chain^.Depth := Level;
      CloseFile(ProgramFile);
      ProgramFile := nil;
      Result := NormalizeUserPath(Caller, @Chain^.Interpreters[Level - 1][0], UserPath, ProcessPathCapacity);
      if Result = ErrorNone then
        Result := TranslateUserPath(Caller, UserPath, KernelPath, KernelPathCapacity);
      if Result = ErrorNone then
      begin
        { The script's own set-user-ID bits count for nothing. }
        Credentials := BaseCredentials;
        Result := OpenProgramFile(Caller, KernelPath, Credentials, ProgramFile, ImageUnreadable);
      end;
    until Result <> ErrorNone;
  end;
  if (Chain <> nil) and ((Result <> ErrorNone) or (Chain^.Depth = 0)) then
  begin
    FreeInterpreterChain(Chain);
    Chain := nil;
  end;
  if Result <> ErrorNone then
  begin
    CloseFile(ProgramFile);
    ProgramFile := nil;
  end;
end;

function ApplyInterpreterChain(Chain: PInterpreterChain; var Arguments: TStringList): LongInt;
var
  NewList: TStringList;
  Used, Length: PtrUInt;
  Slot, Level, Index, MaximumCount: Integer;

  function Add(Text: PChar): Boolean;
  begin
    Length := TextLength(Text) + 1;
    if Used + Length > MaximumArgumentBytes then
      Exit(False);
    CopyMemory(NewList.Storage + Used, Text, Length);
    NewList.Items[Slot] := NewList.Storage + Used;
    Inc(Used, Length);
    Inc(Slot);
    Result := True;
  end;

begin
  if Chain = nil then
    Exit(ErrorNone);
  MaximumCount := 2 * Chain^.Depth + 1 + Arguments.Count;
  NewList.Count := 0;
  NewList.Items := PPChar(AllocateZeroedKernelMemory((MaximumCount + 1) * SizeOf(PChar)));
  NewList.Storage := PChar(AllocateKernelMemory(MaximumArgumentBytes));
  if (NewList.Items = nil) or (NewList.Storage = nil) then
  begin
    FreeStringList(NewList);
    Exit(ErrorOutOfMemory);
  end;
  Used := 0;
  Slot := 0;
  Result := ErrorNameTooLong;
  { The innermost interpreter first: Interpreters[Depth - 1] is the one
    that runs. }
  for Level := Chain^.Depth - 1 downto 0 do
  begin
    if not Add(@Chain^.Interpreters[Level][0]) then
    begin
      FreeStringList(NewList);
      Exit;
    end;
    if (Chain^.Arguments[Level][0] <> #0) and not Add(@Chain^.Arguments[Level][0]) then
    begin
      FreeStringList(NewList);
      Exit;
    end;
  end;
  if not Add(@Chain^.ScriptPath[0]) then
  begin
    FreeStringList(NewList);
    Exit;
  end;
  Index := 1;
  while Index < Arguments.Count do
  begin
    if not Add(Arguments.Items[Index]) then
    begin
      FreeStringList(NewList);
      Exit;
    end;
    Inc(Index);
  end;
  NewList.Count := Slot;
  FreeStringList(Arguments);
  Arguments := NewList;
  Result := ErrorNone;
end;

end.
