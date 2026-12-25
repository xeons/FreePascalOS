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
  virtio-rng in user mode (U5): Linux 7.3.7's drivers/char/hw_random/
  virtio-rng.c on the virtio PCI transport (Driver.VirtioPci). One
  queue (requestq, 0); each random number read of the relay
  (DriverControlRandomFill, Relay.RandomClass) becomes a device-writable
  buffer, one at a time as Linux's virtio_read has it (its data_avail),
  completed with the bytes the device wrote. Its interrupt is MSI-X
  entry 0 (or INTx with the ISR byte).
}
unit VirtioRng.Driver;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Classes,
  Abi.SystemCalls,
  PendingDriversAbi,
  Driver.Bus,
  Driver.PciBus,
  Driver.Objects,
  Driver.VirtioPci;

const
  RandomBufferBytes = 4096;

type
  TVirtioRngDriver = class(TDriver)
  private
    FPci: TPciFunctionBus;
    FDevice: TVirtioPciDevice;
    FQueue: TVirtqueue;
    FBuffer: TPciDmaBuffer;
    FInterrupt: TDeviceInterrupt;
    FWaiting: array of TDriverRequest;
    FInFlight: Boolean;
    FCurrent: TDriverRequest;
    FCancelled: Boolean;
    procedure SubmitNext;
    procedure TakeUsed;
  public
    { Requests answered (for the tests). }
    Filled: QWord;
    destructor Destroy; override;
    function Name: string; override;
    function Version: string; override;
    function AddDevice(DeviceBus: TDeviceBus; const Identifier: string; Generation: LongWord;
      const RestartRecord: TBytes): LongInt; override;
    function StartDevice(out Classes: TClassDeviceList): LongInt; override;
    procedure StopDevice(Reason: LongWord); override;
    procedure StartRequest(const Request: TDriverRequest); override;
    procedure Cancel(RequestId: QWord); override;
    procedure InterruptFired(Interrupt: TDeviceInterrupt; Count: QWord); override;
    function InterruptCount: LongInt; override;
    function InterruptAt(Index: LongInt): TDeviceInterrupt; override;
  end;

implementation

destructor TVirtioRngDriver.Destroy;
begin
  FDevice.Free;
  if (FBuffer <> nil) and (FPci <> nil) then
    FPci.FreeDma(FBuffer);
  inherited Destroy;
end;

function TVirtioRngDriver.Name: string;
begin
  Result := 'virtio-rng';
end;

function TVirtioRngDriver.Version: string;
begin
  Result := '1.0.0';
end;

function TVirtioRngDriver.AddDevice(DeviceBus: TDeviceBus; const Identifier: string; Generation: LongWord;
  const RestartRecord: TBytes): LongInt;
begin
  Result := inherited AddDevice(DeviceBus, Identifier, Generation, RestartRecord);
  if not (DeviceBus is TPciFunctionBus) then
    Exit(ErrorInvalidArgument);
  FPci := TPciFunctionBus(DeviceBus);
end;

function TVirtioRngDriver.StartDevice(out Classes: TClassDeviceList): LongInt;
var
  Status: LongInt;
begin
  Classes := Default(TClassDeviceList);
  try
    FDevice := TVirtioPciDevice.Create(FPci);
    FDevice.Open;
    FDevice.Reset;
    FDevice.AddStatus(VirtioStatusAcknowledge or VirtioStatusDriver);
    FDevice.NegotiateFeatures(0);
    FInterrupt := FDevice.ConnectInterrupt;
    FQueue := FDevice.SetUpQueue(0, 64);
    Status := FPci.AllocateDma(RandomBufferBytes, 0, FBuffer);
    if Status <> ErrorNone then
      raise EVirtio.CreateFmt('no DMA buffer (error %d)', [Status]);
    FDevice.DriverReady;
  except
    on Problem: Exception do
    begin
      WriteLn(StdErr, 'virtio-rng: ', Problem.Message);
      if FDevice <> nil then
        FDevice.AddStatus(VirtioStatusFailed);
      Exit(ErrorIo);
    end;
  end;
  Classes.Count := 1;
  Classes.Classes[0] := DriverClassRandom;
  Result := ErrorNone;
end;

procedure TVirtioRngDriver.StopDevice(Reason: LongWord);
begin
  if FDevice <> nil then
    try
      FDevice.Reset;
    except
      on EVirtio do ;
    end;
end;

procedure TVirtioRngDriver.SubmitNext;
var
  Segment: TVirtqSegment;
  Bytes: LongWord;
begin
  if FInFlight or (Length(FWaiting) = 0) then
    Exit;
  FCurrent := FWaiting[0];
  Delete(FWaiting, 0, 1);
  Bytes := FCurrent.Entry.BufferLength;
  if Bytes > RandomBufferBytes then
    Bytes := RandomBufferBytes;
  Segment.DeviceAddress := FBuffer.DeviceAddress;
  Segment.Length := Bytes;
  Segment.Writable := True;
  FCancelled := False;
  if FQueue.Add([Segment], 1) then
  begin
    FInFlight := True;
    FQueue.Kick;
  end
  else
    Complete(FCurrent, ErrorBusy, 0);
end;

procedure TVirtioRngDriver.TakeUsed;
var
  Token: PtrUInt;
  Written: LongWord;
begin
  while FQueue.TakeUsed(Token, Written) do
  begin
    if not FInFlight then
      Continue;
    FInFlight := False;
    if Written > FCurrent.Entry.BufferLength then
      Written := FCurrent.Entry.BufferLength;
    if Written > RandomBufferBytes then
      Written := RandomBufferBytes;
    if FCancelled then
      Complete(FCurrent, ErrorCanceled, 0)
    else
    begin
      Move(FBuffer.Address^, FCurrent.Data^, Written);
      Complete(FCurrent, ErrorNone, Written);
      Inc(Filled);
    end;
    { Random bytes are not kept where the device put them. }
    FillChar(FBuffer.Address^, Written, 0);
  end;
  SubmitNext;
end;

procedure TVirtioRngDriver.StartRequest(const Request: TDriverRequest);
begin
  if (Request.Entry.Operation <> DriverRequestRead) or (Request.Entry.Code <> DriverControlRandomFill) or
     (Request.Data = nil) or (Request.Entry.BufferLength = 0) then
  begin
    Complete(Request, ErrorInvalidArgument, 0);
    Exit;
  end;
  SetLength(FWaiting, Length(FWaiting) + 1);
  FWaiting[High(FWaiting)] := Request;
  SubmitNext;
end;

procedure TVirtioRngDriver.Cancel(RequestId: QWord);
var
  Index: LongInt;
begin
  for Index := 0 to High(FWaiting) do
    if FWaiting[Index].Entry.RequestId = RequestId then
    begin
      Complete(FWaiting[Index], ErrorCanceled, 0);
      Delete(FWaiting, Index, 1);
      Exit;
    end;
  if FInFlight and (FCurrent.Entry.RequestId = RequestId) then
    FCancelled := True;
end;

procedure TVirtioRngDriver.InterruptFired(Interrupt: TDeviceInterrupt; Count: QWord);
begin
  FDevice.TakeInterruptCause;
  TakeUsed;
  if not FDevice.UsesMsix then
    Interrupt.Acknowledge;
end;

function TVirtioRngDriver.InterruptCount: LongInt;
begin
  Result := Ord(FInterrupt <> nil);
end;

function TVirtioRngDriver.InterruptAt(Index: LongInt): TDeviceInterrupt;
begin
  Result := FInterrupt;
end;

end.
