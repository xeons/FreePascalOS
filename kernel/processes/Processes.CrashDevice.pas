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
  /dev/crashes: the crash records (Processes.CrashRecords) for
  programs. Anyone may open it: each open reads the records made after
  it opened, one whole record per read (ErrorWouldBlock when there is
  none; the open's ready event is signaled while there is one), so the
  desktop and the log service each see every crash. A write is a
  report of the writer's own (its runtime's report of an unhandled
  exception) or, with a "Subject: PID" line, of a program it may
  control (the desktop's of one the user ended because it stopped
  responding), as "Key: value" lines; the kernel adds who it is about.
}
unit Processes.CrashDevice;

{$mode objfpc}

interface

procedure InitializeCrashDevice;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Debug.Output,
  Io.Manager,
  Processes.CrashRecords;

const
  EveryoneReadWrite = $1B6; { rw-rw-rw- }

function OpenCrashes(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Reader: PCrashReader;
begin
  Reader := OpenCrashReader;
  if Reader = nil then
    Exit(ErrorOutOfMemory);
  Request.OpenFile^.Context := Reader;
  Request.OpenFile^.ReadyEvent := @Reader^.Ready;
  Result := ErrorNone;
end;

function CloseCrashes(Device: PDeviceObject; var Request: TIoRequest): LongInt;
begin
  Request.OpenFile^.ReadyEvent := nil;
  CloseCrashReader(PCrashReader(Request.OpenFile^.Context));
  Request.OpenFile^.Context := nil;
  Result := ErrorNone;
end;

function ReadCrashes(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Length: QWord;
begin
  if (Request.Buffer = nil) or (Request.Length < 2) then
    Exit(ErrorInvalidArgument);
  if not TakeCrashRecord(PCrashReader(Request.OpenFile^.Context), PChar(Request.Buffer), Request.Length,
     Length) then
    Exit(ErrorWouldBlock);
  Request.Information := Int64(Length);
  Result := ErrorNone;
end;

function WriteCrashes(Device: PDeviceObject; var Request: TIoRequest): LongInt;
begin
  Result := SubmitCrashReport(PChar(Request.Buffer), Request.Length);
  if Result = ErrorNone then
    Request.Information := Int64(Request.Length);
end;

procedure InitializeCrashDevice;
var
  Dispatch: TDispatchTable;
  Driver: PDriverObject;
begin
  InitializeCrashRecords;
  FillMemory(@Dispatch, SizeOf(Dispatch), 0);
  Dispatch[IoFunctionOpen] := @OpenCrashes;
  Dispatch[IoFunctionClose] := @CloseCrashes;
  Dispatch[IoFunctionRead] := @ReadCrashes;
  Dispatch[IoFunctionWrite] := @WriteCrashes;
  Driver := CreateDriver('crashes', Dispatch);
  if (Driver = nil) or (CreateDevice(Driver, 'crashes', DeviceKindCharacter, EveryoneReadWrite, 0) = nil) then
  begin
    DebugBeginMessage;
    DebugWriteTag('crash');
    DebugWriteLine('could not create /dev/crashes');
    DebugEndMessage;
  end;
end;

end.
