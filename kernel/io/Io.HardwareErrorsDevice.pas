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
  /dev/hardwareerrors: the hardware error records for programs
  (Abi.HardwareErrors.inc). Anyone may open it and read; injecting an
  error through the firmware's EINJ table is root's, and only with the
  kernel option einj=on (Firmware.ErrorInjection installs the injector).
}
unit Io.HardwareErrorsDevice;

{$mode objfpc}
{$pointermath on}

interface

uses
  Abi.SystemCalls;

type
  THardwareErrorInjector = function(var Injection: TAbiHardwareErrorInjection): LongInt;

procedure InitializeHardwareErrorsDevice;
procedure SetHardwareErrorInjector(Injector: THardwareErrorInjector);

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  Debug.Output,
  Io.Manager,
  Io.Requester,
  Io.HardwareErrorRecords;

const
  EveryoneReadWrite = $1B6; { rw-rw-rw- }

type
  THardwareErrorReader = record
    LastSequence: QWord;
  end;
  PHardwareErrorReader = ^THardwareErrorReader;

var
  InstalledInjector: THardwareErrorInjector = nil;

procedure SetHardwareErrorInjector(Injector: THardwareErrorInjector);
begin
  InstalledInjector := Injector;
end;

function OpenErrors(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Reader: PHardwareErrorReader;
begin
  Reader := PHardwareErrorReader(AllocateZeroedKernelMemory(SizeOf(THardwareErrorReader)));
  if Reader = nil then
    Exit(ErrorOutOfMemory);
  Reader^.LastSequence := NewestHardwareErrorSequence;
  Request.OpenFile^.Context := Reader;
  Result := ErrorNone;
end;

function CloseErrors(Device: PDeviceObject; var Request: TIoRequest): LongInt;
begin
  FreeKernelMemory(Request.OpenFile^.Context);
  Request.OpenFile^.Context := nil;
  Result := ErrorNone;
end;

function ReadErrors(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Reader: PHardwareErrorReader;
  Count: QWord;
  Records: PAbiHardwareErrorRecord;
begin
  if Request.Length < SizeOf(TAbiHardwareErrorRecord) then
    Exit(ErrorInvalidArgument);
  Reader := PHardwareErrorReader(Request.OpenFile^.Context);
  Records := PAbiHardwareErrorRecord(Request.Buffer);
  Count := 0;
  while (Count < Request.Length div SizeOf(TAbiHardwareErrorRecord)) and
        FindHardwareErrorRecord(Reader^.LastSequence, 0, Records[Count]) do
  begin
    Reader^.LastSequence := Records[Count].Sequence;
    Inc(Count);
  end;
  if Count = 0 then
    Exit(ErrorWouldBlock);
  Request.Information := Int64(Count) * SizeOf(TAbiHardwareErrorRecord);
  Result := ErrorNone;
end;

function RecordIs(constref Request: TIoRequest; Size: QWord): Boolean;
begin
  Result := (Request.Buffer <> nil) and (Request.Length = Size);
end;

function ReadRecord(var Query: TAbiHardwareErrorQuery): LongInt;
begin
  if FindHardwareErrorRecord(Query.AfterSequence, Query.NodeId, Query.Entry) then
    Result := ErrorNone
  else
    Result := ErrorNotFound;
end;

function Inject(var Injection: TAbiHardwareErrorInjection): LongInt;
begin
  if not RequesterIsAdministrator then
    Exit(ErrorNotPermitted);
  if not Assigned(InstalledInjector) then
    Exit(ErrorUnsupported);
  Result := InstalledInjector(Injection);
end;

function ControlErrors(Device: PDeviceObject; var Request: TIoRequest): LongInt;
begin
  Request.Information := 0;
  Result := ErrorNone;
  case Request.ControlCode of
    ControlHardwareErrorsGetSummary:
      if RecordIs(Request, SizeOf(TAbiHardwareErrorSummary)) then
        GetHardwareErrorSummary(PAbiHardwareErrorSummary(Request.Buffer)^)
      else
        Result := ErrorInvalidArgument;
    ControlHardwareErrorsReadRecord:
      if RecordIs(Request, SizeOf(TAbiHardwareErrorQuery)) then
        Result := ReadRecord(PAbiHardwareErrorQuery(Request.Buffer)^)
      else
        Result := ErrorInvalidArgument;
    ControlHardwareErrorsNodeCounts:
      if RecordIs(Request, SizeOf(TAbiHardwareErrorNodeCounts)) then
        GetNodeHardwareErrorCounts(PAbiHardwareErrorNodeCounts(Request.Buffer)^)
      else
        Result := ErrorInvalidArgument;
    ControlHardwareErrorsInject:
      if RecordIs(Request, SizeOf(TAbiHardwareErrorInjection)) then
        Result := Inject(PAbiHardwareErrorInjection(Request.Buffer)^)
      else
        Result := ErrorInvalidArgument;
  else
    Result := ErrorUnsupported;
  end;
end;

procedure InitializeHardwareErrorsDevice;
var
  Dispatch: TDispatchTable;
  Driver: PDriverObject;
begin
  FillMemory(@Dispatch, SizeOf(Dispatch), 0);
  Dispatch[IoFunctionOpen] := @OpenErrors;
  Dispatch[IoFunctionClose] := @CloseErrors;
  Dispatch[IoFunctionRead] := @ReadErrors;
  Dispatch[IoFunctionControl] := @ControlErrors;
  Driver := CreateDriver('hardwareerrors', Dispatch);
  if (Driver = nil) or (CreateDevice(Driver, 'hardwareerrors', DeviceKindCharacter, EveryoneReadWrite, 0) = nil) then
  begin
    DebugBeginMessage;
    DebugWriteTag('hardware');
    DebugWriteLine('could not create /dev/hardwareerrors');
    DebugEndMessage;
  end;
end;

end.
