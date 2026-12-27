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
  The device manager back end's reader on the running system: an open
  of /dev/devices (Io.DevicesDevice in the kernel). The open's own event
  queue fills from the moment it is opened, so a program that keeps a
  reader keeps hearing of every change after its first reading.
}
unit Devices.ManagerKernel;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  Devices.ManagerReader;

type
  TKernelDeviceManagerReader = class(TDeviceManagerReader)
  private
    FHandle: Int64;
  public
    { Opens Path; Opened says whether it did (the kernel may have no
      device manager). }
    constructor Create(const Path: string);
    destructor Destroy; override;
    function Opened: Boolean;
    function Control(Code: QWord; var Data; Size: QWord): LongInt; override;
    function ReadQueuedEvents(out Events: TDeviceEventArray): LongInt; override;
    function WaitForEvents(Milliseconds: Int64): Boolean; override;
    function Rescan(BusNode: QWord; out Arrived: Int64): LongInt; override;
    function Name: string; override;
  end;

implementation

uses
  Sys.Kernel,
  Sys.Errors;

const
  { Events read at a time. }
  EventBatch = 32;
  { A queue drained in more batches than this is read again later. }
  MaximumBatches = 16;

constructor TKernelDeviceManagerReader.Create(const Path: string);
begin
  inherited Create;
  FHandle := KernelOpen(PChar(Path), OpenRead);
end;

destructor TKernelDeviceManagerReader.Destroy;
begin
  if FHandle >= 0 then
    KernelClose(FHandle);
  inherited Destroy;
end;

function TKernelDeviceManagerReader.Opened: Boolean;
begin
  Result := FHandle >= 0;
end;

function TKernelDeviceManagerReader.Name: string;
begin
  Result := 'the kernel (/dev/devices)';
end;

function TKernelDeviceManagerReader.Control(Code: QWord; var Data; Size: QWord): LongInt;
var
  Answer: Int64;
begin
  if FHandle < 0 then
    Exit(ErrorBadHandle);
  Answer := KernelControlHandleWithData(FHandle, Code, @Data, Size, ControlDataIn or ControlDataOut);
  if Answer < 0 then
    Result := ErrorCodeOf(Answer)
  else
    Result := ErrorNone;
end;

function TKernelDeviceManagerReader.ReadQueuedEvents(out Events: TDeviceEventArray): LongInt;
var
  Batch: array[0..EventBatch - 1] of TAbiDeviceEvent;
  Bytes: Int64;
  Count: Integer;
  Index: Integer;
  Batches: Integer;
begin
  Events := nil;
  if FHandle < 0 then
    Exit(ErrorBadHandle);
  Result := ErrorNone;
  Batches := 0;
  repeat
    Bytes := KernelRead(FHandle, @Batch[0], SizeOf(Batch));
    if Bytes < 0 then
    begin
      if ErrorCodeOf(Bytes) <> ErrorWouldBlock then
        Result := ErrorCodeOf(Bytes);
      Break;
    end;
    Count := Bytes div SizeOf(TAbiDeviceEvent);
    if Count = 0 then
      Break;
    SetLength(Events, Length(Events) + Count);
    for Index := 0 to Count - 1 do
      Events[Length(Events) - Count + Index] := Batch[Index];
    Inc(Batches);
  until (Count < EventBatch) or (Batches >= MaximumBatches);
end;

function TKernelDeviceManagerReader.WaitForEvents(Milliseconds: Int64): Boolean;
begin
  if FHandle < 0 then
    Exit(False);
  Result := KernelWaitForHandles(@FHandle, 1, Milliseconds, 0) = 0;
end;

function TKernelDeviceManagerReader.Rescan(BusNode: QWord; out Arrived: Int64): LongInt;
var
  Answer: Int64;
begin
  Arrived := 0;
  if FHandle < 0 then
    Exit(ErrorBadHandle);
  Answer := KernelControlHandle(FHandle, ControlDevicesRescan, BusNode);
  if Answer < 0 then
    Exit(ErrorCodeOf(Answer));
  Arrived := Answer;
  Result := ErrorNone;
end;

end.
