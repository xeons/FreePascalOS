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
  CallFirmwareVariable (Abi.FirmwareVariables.inc): reading, writing and
  listing UEFI variables for root, through the firmware's runtime
  services (Firmware.UefiRuntime). The name and data are copied into
  kernel memory for the call (the firmware sees only that) and the
  answers copied back; the firmware's status becomes an error code.
}
unit Processes.FirmwareVariableCalls;

{$mode objfpc}
{$pointermath on}

interface

function PerformFirmwareVariable(RequestAddress: QWord): Int64;

implementation

uses
  Runtime.Memory,
  Abi.SystemCalls,
  Memory.KernelHeap,
  Firmware.Arch.UefiCallTypes,
  Firmware.UefiRuntime,
  Processes.Process,
  Processes.Thread,
  Processes.Security,
  Processes.UserAccess;

function Failure(Error: LongInt): Int64;
begin
  Result := -Int64(Error);
end;

function ErrorOfStatus(Status: TUefiStatus): LongInt;
begin
  case Status of
    UefiSuccess: Result := ErrorNone;
    UefiNotFound: Result := ErrorNotFound;
    UefiBufferTooSmall: Result := ErrorOverflow;
    UefiWriteProtected: Result := ErrorReadOnly;
    UefiOutOfResources: Result := ErrorNoSpace;
    UefiDeviceError, UefiNotReady: Result := ErrorIo;
    UefiAccessDenied, UefiSecurityViolation: Result := ErrorAccessDenied;
    UefiUnsupported: Result := ErrorUnsupported;
  else
    Result := ErrorInvalidArgument;
  end;
end;

{ A name of NameSize bytes from the caller: UTF-16 ending in a zero. }
function FetchName(const Request: TAbiFirmwareVariableRequest; Capacity: QWord; out Name: PWideChar): LongInt;
begin
  Name := nil;
  if (Request.NameSize < 2) or ((Request.NameSize and 1) <> 0) or (Request.NameSize > Capacity) then
    Exit(ErrorInvalidArgument);
  Name := PWideChar(AllocateZeroedKernelMemory(Capacity));
  if Name = nil then
    Exit(ErrorOutOfMemory);
  Result := CopyFromUser(Name, Request.NameAddress, Request.NameSize);
  if (Result = ErrorNone) and (Name[Request.NameSize div 2 - 1] <> WideChar(0)) then
    Result := ErrorInvalidArgument;
  if Result <> ErrorNone then
  begin
    FreeKernelMemory(Name);
    Name := nil;
  end;
end;

function GetVariable(var Request: TAbiFirmwareVariableRequest): LongInt;
var
  Name: PWideChar;
  Data: Pointer;
  Size: QWord;
  Attributes: LongWord;
  Status: TUefiStatus;
begin
  Result := FetchName(Request, FirmwareVariableMaximumName, Name);
  if Result <> ErrorNone then
    Exit;
  Size := Request.DataSize;
  if Size > FirmwareVariableMaximumData then
    Size := FirmwareVariableMaximumData;
  Data := AllocateKernelMemory(Size + 1);
  if Data = nil then
  begin
    FreeKernelMemory(Name);
    Exit(ErrorOutOfMemory);
  end;
  Attributes := 0;
  Status := CallUefiGetVariable(Name, @Request.VendorGuid[0], @Attributes, Size, Data);
  Result := ErrorOfStatus(Status);
  Request.DataSize := Size;
  if Result = ErrorNone then
  begin
    Request.Attributes := Attributes;
    Result := CopyToUser(Request.DataAddress, Data, Size);
  end;
  FreeKernelMemory(Data);
  FreeKernelMemory(Name);
end;

function SetVariable(const Request: TAbiFirmwareVariableRequest): LongInt;
var
  Name: PWideChar;
  Data: Pointer;
begin
  if Request.DataSize > FirmwareVariableMaximumData then
    Exit(ErrorInvalidArgument);
  Result := FetchName(Request, FirmwareVariableMaximumName, Name);
  if Result <> ErrorNone then
    Exit;
  Data := AllocateKernelMemory(Request.DataSize + 1);
  if Data = nil then
  begin
    FreeKernelMemory(Name);
    Exit(ErrorOutOfMemory);
  end;
  Result := CopyFromUser(Data, Request.DataAddress, Request.DataSize);
  if Result = ErrorNone then
    Result := ErrorOfStatus(CallUefiSetVariable(Name, @Request.VendorGuid[0], Request.Attributes,
      Request.DataSize, Data));
  FreeKernelMemory(Data);
  FreeKernelMemory(Name);
end;

function NextVariable(var Request: TAbiFirmwareVariableRequest): LongInt;
var
  Name: PWideChar;
  Capacity, Size, Index: QWord;
begin
  Capacity := Request.NameSize;
  if (Capacity < 2) or ((Capacity and 1) <> 0) then
    Exit(ErrorInvalidArgument);
  if Capacity > FirmwareVariableMaximumName then
    Capacity := FirmwareVariableMaximumName;
  Name := PWideChar(AllocateZeroedKernelMemory(Capacity));
  if Name = nil then
    Exit(ErrorOutOfMemory);
  Result := CopyFromUser(Name, Request.NameAddress, Capacity);
  { The previous name must end inside the buffer. }
  if Result = ErrorNone then
  begin
    Result := ErrorInvalidArgument;
    for Index := 0 to Capacity div 2 - 1 do { unsigned-loop: Capacity >= 2 (checked above) }
      if Name[Index] = WideChar(0) then
      begin
        Result := ErrorNone;
        Break;
      end;
  end;
  if Result = ErrorNone then
  begin
    Size := Capacity;
    Result := ErrorOfStatus(CallUefiGetNextVariableName(Size, Name, @Request.VendorGuid[0]));
    Request.NameSize := Size;
    if Result = ErrorNone then
      Result := CopyToUser(Request.NameAddress, Name, Size);
  end;
  FreeKernelMemory(Name);
end;

function PerformFirmwareVariable(RequestAddress: QWord): Int64;
var
  Request: TAbiFirmwareVariableRequest;
  Error, CopyError: LongInt;
begin
  if CurrentProcess^.Credentials.EffectiveUserId <> RootUserId then
    Exit(Failure(ErrorNotPermitted));
  Error := CopyFromUser(@Request, RequestAddress, SizeOf(Request));
  if Error <> ErrorNone then
    Exit(Failure(Error));
  if not UefiRuntimeIsAvailable then
    Exit(Failure(ErrorUnsupported));
  case Request.Operation of
    FirmwareVariableGet: Error := GetVariable(Request);
    FirmwareVariableSet: Error := SetVariable(Request);
    FirmwareVariableNext: Error := NextVariable(Request);
  else
    Error := ErrorInvalidArgument;
  end;
  { The sizes (and on success the rest) go back, also with ErrorOverflow. }
  if (Error = ErrorNone) or (Error = ErrorOverflow) then
  begin
    CopyError := CopyToUser(RequestAddress, @Request, SizeOf(Request));
    if CopyError <> ErrorNone then
      Error := CopyError;
  end;
  if Error <> ErrorNone then
    Exit(Failure(Error));
  Result := 0;
end;

end.
