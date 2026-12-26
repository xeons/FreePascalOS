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
  virtio-input in user mode (U5): Linux 7.3.7's drivers/virtio/
  virtio_input.c on the virtio PCI transport (Driver.VirtioPci), user
  mode only. The device's configuration is read as virtinput_probe
  reads it (select and subsel at 0 and 1, the size at 2, the union at
  8: its name, the EV_KEY, EV_REL and EV_ABS bitmaps, ABS_X's and
  ABS_Y's ranges); its event queue (0) is kept full of 64 eight-byte
  buffers (virtio_input_event: type, code, value, little endian), each
  given back once read as virtinput_recv_events does.

  The events of an EV_SYN frame go up as one input report through the
  relay (DriverControlInputEvent, Relay.InputClass); the first report
  publishes what the device has. Reports wait (at most MaximumWaiting)
  while no read is posted.

  The status queue (1) takes the keyboard's lock lights to the device,
  as virtinput_status: a device whose EV_LED bitmap has LED_NUML,
  LED_CAPSL or LED_SCROLLL is published with DriverInputLights, and the
  relay's DriverControlInputLights (1.6) becomes one status event
  (EV_LED, the light's code, 0 or 1) for each light the device has
  whose state differs from the last sent, as the input core passes only
  changed lights to a device (input_handle_event, the device's led
  bits starting clear); no EV_SYN goes, as SYN_REPORT is not passed to
  the device. Each event is an eight-byte buffer the device reads; one
  given back is free again (virtinput_recv_status); with none free the
  event is lost, as virtinput_send_status's failure loses it.
}
unit VirtioInput.Driver;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Classes,
  Abi.SystemCalls,
  Driver.Bus,
  Driver.PciBus,
  Driver.Objects,
  Driver.VirtioPci;

const
  VirtioInputSelect = 0;
  VirtioInputSubselect = 1;
  VirtioInputSize = 2;
  VirtioInputUnion = 8;
  VirtioInputConfigIdName = $01;
  VirtioInputConfigEventBits = $11;
  VirtioInputConfigAbsoluteInfo = $12;
  EventSync = 0;
  EventKey = 1;
  EventRelative = 2;
  EventAbsolute = 3;
  EventLight = $11;
  { LED_NUML, LED_CAPSL, LED_SCROLLL; LED_CNT. }
  LightNumLock = 0;
  LightCapsLock = 1;
  LightScrollLock = 2;
  LightCount = 16;
  StatusBuffers = 16;
  SyncReport = 0;
  SyncDropped = 3;
  EventBuffers = 64;
  EventBytes = 8;
  MaximumWaiting = 64;

type
  TVirtioInputDriver = class(TDriver)
  private
    FPci: TPciFunctionBus;
    FDevice: TVirtioPciDevice;
    FQueue: TVirtqueue;
    FEvents: TPciDmaBuffer;
    FStatusQueue: TVirtqueue;
    FStatus: TPciDmaBuffer;
    FStatusFree: array[0..StatusBuffers - 1] of Boolean;
    { The lights the device has (EV_LED bits) and their state last sent
      (input_dev's led bits). }
    FLights: Word;
    FLightsShown: Word;
    FInterrupt: TDeviceInterrupt;
    FReads: array of TDriverRequest;
    FWaiting: array of TAbiDriverInputReport;
    FFrame: TAbiDriverInputReport;
    FPublished: TAbiDriverInputReport;
    FPublishSent: Boolean;
    function SelectConfig(Select, Subselect: Byte): Byte;
    function ConfigBit(Select, Subselect: Byte; Bit: LongWord): Boolean;
    function ConfigAny(Select, Subselect: Byte; First, Last: LongWord): Boolean;
    procedure Describe;
    procedure GiveBuffer(Index: LongWord);
    procedure Send(const Report: TAbiDriverInputReport);
    procedure Answer;
    procedure TakeEvent(Kind, Code: Word; Value: LongInt);
    procedure ReclaimStatus;
    function SendStatus(Kind, Code: Word; Value: LongInt): Boolean;
    procedure SetLights(Wanted: LongWord);
  public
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

{$include PendingDriversAbi.inc}

destructor TVirtioInputDriver.Destroy;
begin
  FDevice.Free;
  if (FEvents <> nil) and (FPci <> nil) then
    FPci.FreeDma(FEvents);
  if (FStatus <> nil) and (FPci <> nil) then
    FPci.FreeDma(FStatus);
  inherited Destroy;
end;

function TVirtioInputDriver.Name: string;
begin
  Result := 'virtio-input';
end;

function TVirtioInputDriver.Version: string;
begin
  Result := '1.0.0';
end;

function TVirtioInputDriver.AddDevice(DeviceBus: TDeviceBus; const Identifier: string; Generation: LongWord;
  const RestartRecord: TBytes): LongInt;
begin
  Result := inherited AddDevice(DeviceBus, Identifier, Generation, RestartRecord);
  if not (DeviceBus is TPciFunctionBus) then
    Exit(ErrorInvalidArgument);
  FPci := TPciFunctionBus(DeviceBus);
end;

{ virtinput_cfg_select: the size of what Select/Subselect names. }
function TVirtioInputDriver.SelectConfig(Select, Subselect: Byte): Byte;
begin
  FDevice.SetConfig8(VirtioInputSelect, Select);
  FDevice.SetConfig8(VirtioInputSubselect, Subselect);
  Result := FDevice.Config8(VirtioInputSize);
end;

function TVirtioInputDriver.ConfigBit(Select, Subselect: Byte; Bit: LongWord): Boolean;
var
  Size: Byte;
begin
  Size := SelectConfig(Select, Subselect);
  if Bit div 8 >= Size then
    Exit(False);
  Result := (FDevice.Config8(VirtioInputUnion + Bit div 8) and (1 shl (Bit mod 8))) <> 0;
end;

function TVirtioInputDriver.ConfigAny(Select, Subselect: Byte; First, Last: LongWord): Boolean;
var
  Size: Byte;
  Bit: LongWord;
  Bits: TBytes;
begin
  Result := False;
  Size := SelectConfig(Select, Subselect);
  if Size = 0 then
    Exit;
  Bits := FDevice.ConfigBytes(VirtioInputUnion, Size);
  for Bit := First to Last do
    if (Bit div 8 < LongWord(Length(Bits))) and ((Bits[Bit div 8] and (1 shl (Bit mod 8))) <> 0) then
      Exit(True);
end;

procedure TVirtioInputDriver.Describe;
var
  Size: Byte;
  Text: TBytes;
  Capabilities: LongWord;
  Code: LongInt;

  procedure ReadAxis(Code: Byte; var Axis: TAbiDriverInputAxis);
  begin
    if SelectConfig(VirtioInputConfigAbsoluteInfo, Code) >= 8 then
    begin
      Axis.Minimum := LongInt(FDevice.Config32(VirtioInputUnion));
      Axis.Maximum := LongInt(FDevice.Config32(VirtioInputUnion + 4));
    end;
  end;

begin
  FPublished := Default(TAbiDriverInputReport);
  FPublished.Size := SizeOf(TAbiDriverInputReport);
  FPublished.Kind := DriverInputPublished;
  Size := SelectConfig(VirtioInputConfigIdName, 0);
  if Size > DriverInputNameLength - 1 then
    Size := DriverInputNameLength - 1;
  if Size > 0 then
  begin
    Text := FDevice.ConfigBytes(VirtioInputUnion, Size);
    Move(Text[0], FPublished.Name[0], Length(Text));
  end
  else
    StrPLCopy(@FPublished.Name[0], 'virtio input device', DriverInputNameLength - 1);
  Capabilities := 0;
  { Keys: KEY_ESC (1) to KEY_MICMUTE (248); buttons: BTN_MISC ($100)
    to BTN_GEAR_UP ($151). }
  if ConfigAny(VirtioInputConfigEventBits, EventKey, 1, 248) then
    Capabilities := Capabilities or DriverInputKeys;
  if ConfigAny(VirtioInputConfigEventBits, EventKey, $110, $117) or
     ConfigBit(VirtioInputConfigEventBits, EventKey, $14A) then
    Capabilities := Capabilities or DriverInputButtons;
  if ConfigBit(VirtioInputConfigEventBits, EventRelative, 0) then
    Capabilities := Capabilities or DriverInputRelative;
  if ConfigBit(VirtioInputConfigEventBits, EventRelative, 8) or
     ConfigBit(VirtioInputConfigEventBits, EventRelative, 6) then
    Capabilities := Capabilities or DriverInputWheel;
  if ConfigBit(VirtioInputConfigEventBits, EventAbsolute, 0) then
  begin
    Capabilities := Capabilities or DriverInputAbsolute;
    ReadAxis(0, FPublished.AxisX);
    ReadAxis(1, FPublished.AxisY);
  end;
  { virtinput_cfg_bits(EV_LED, ledbit, LED_CNT). }
  FLights := 0;
  for Code := 0 to LightCount - 1 do
    if ConfigBit(VirtioInputConfigEventBits, EventLight, LongWord(Code)) then
      FLights := FLights or (1 shl Code);
  if (FLights and ((1 shl LightNumLock) or (1 shl LightCapsLock) or (1 shl LightScrollLock))) <> 0 then
    Capabilities := Capabilities or DriverInputLights;
  FPublished.Capabilities := Capabilities;
  WriteLn(StdErr, 'virtio-input: "', StrPas(@FPublished.Name[0]), '", capabilities $',
    IntToHex(Capabilities, 2));
end;

procedure TVirtioInputDriver.GiveBuffer(Index: LongWord);
var
  Segment: TVirtqSegment;
begin
  Segment.DeviceAddress := FEvents.DeviceAddress + Index * EventBytes;
  Segment.Length := EventBytes;
  Segment.Writable := True;
  FQueue.Add([Segment], Index);
end;

function TVirtioInputDriver.StartDevice(out Classes: TClassDeviceList): LongInt;
var
  Status: LongInt;
  Index: LongInt;
  Count: LongInt;
begin
  Classes := Default(TClassDeviceList);
  try
    FDevice := TVirtioPciDevice.Create(FPci);
    FDevice.Open;
    FDevice.Reset;
    FDevice.AddStatus(VirtioStatusAcknowledge or VirtioStatusDriver);
    FDevice.NegotiateFeatures(0);
    FInterrupt := FDevice.ConnectInterrupt;
    FQueue := FDevice.SetUpQueue(0, EventBuffers);
    { virtinput_init_vqs: the events and the status queue. }
    FStatusQueue := FDevice.SetUpQueue(1, StatusBuffers);
    Status := FPci.AllocateDma(EventBuffers * EventBytes, 0, FEvents);
    if Status <> ErrorNone then
      raise EVirtio.CreateFmt('no DMA buffer (error %d)', [Status]);
    Status := FPci.AllocateDma(StatusBuffers * EventBytes, 0, FStatus);
    if Status <> ErrorNone then
      raise EVirtio.CreateFmt('no DMA buffer (error %d)', [Status]);
    for Index := 0 to StatusBuffers - 1 do
      FStatusFree[Index] := True;
    FLightsShown := 0;
    Describe;
    FDevice.DriverReady;
    { virtinput_fill_evt: as many buffers as the queue takes. }
    Count := FQueue.Size;
    if Count > EventBuffers then
      Count := EventBuffers;
    for Index := 0 to Count - 1 do
      GiveBuffer(LongWord(Index));
    FQueue.Kick;
  except
    on Problem: Exception do
    begin
      WriteLn(StdErr, 'virtio-input: ', Problem.Message);
      if FDevice <> nil then
        FDevice.AddStatus(VirtioStatusFailed);
      Exit(ErrorIo);
    end;
  end;
  FFrame := Default(TAbiDriverInputReport);
  Send(FPublished);
  Classes.Count := 1;
  Classes.Classes[0] := DriverClassInput;
  Result := ErrorNone;
end;

procedure TVirtioInputDriver.StopDevice(Reason: LongWord);
begin
  if FDevice <> nil then
    try
      FDevice.Reset;
    except
      on EVirtio do ;
    end;
end;

procedure TVirtioInputDriver.Answer;
var
  Bytes: LongWord;
begin
  while (Length(FReads) > 0) and (Length(FWaiting) > 0) do
  begin
    Bytes := SizeOf(TAbiDriverInputReport);
    if Bytes > FReads[0].Entry.BufferLength then
      Bytes := FReads[0].Entry.BufferLength;
    Move(FWaiting[0], FReads[0].Data^, Bytes);
    Complete(FReads[0], ErrorNone, Bytes);
    Delete(FReads, 0, 1);
    Delete(FWaiting, 0, 1);
  end;
end;

procedure TVirtioInputDriver.Send(const Report: TAbiDriverInputReport);
begin
  if Report.Kind = DriverInputPublished then
    FPublishSent := True;
  { The oldest frame goes when too many wait (keys held are let go by
    the relay at a restart, not here). }
  if Length(FWaiting) >= MaximumWaiting then
    Delete(FWaiting, 0, 1);
  SetLength(FWaiting, Length(FWaiting) + 1);
  FWaiting[High(FWaiting)] := Report;
  Answer;
end;

procedure TVirtioInputDriver.TakeEvent(Kind, Code: Word; Value: LongInt);
begin
  case Kind of
    EventSync:
      begin
        if Code = SyncDropped then
          FFrame.Count := 0
        else if (Code = SyncReport) and (FFrame.Count > 0) then
        begin
          FFrame.Size := SizeOf(TAbiDriverInputReport);
          FFrame.Kind := DriverInputEvents;
          FFrame.ReportTime := GetTickCount64;
          Send(FFrame);
          FFrame := Default(TAbiDriverInputReport);
        end;
      end;
    EventKey, EventRelative, EventAbsolute:
      begin
        if FFrame.Count >= DriverInputMaximumEvents then
        begin
          { A frame longer than a report: sent in pieces. }
          FFrame.Size := SizeOf(TAbiDriverInputReport);
          FFrame.Kind := DriverInputEvents;
          Send(FFrame);
          FFrame := Default(TAbiDriverInputReport);
        end;
        FFrame.Events[FFrame.Count].Kind := Kind;
        FFrame.Events[FFrame.Count].Code := Code;
        FFrame.Events[FFrame.Count].Value := Value;
        Inc(FFrame.Count);
      end;
  end;
end;

{ virtinput_recv_status: the status buffers the device read, free. }
procedure TVirtioInputDriver.ReclaimStatus;
var
  Token: PtrUInt;
  Written: LongWord;
begin
  if FStatusQueue = nil then
    Exit;
  while FStatusQueue.TakeUsed(Token, Written) do
    if Token < StatusBuffers then
      FStatusFree[Token] := True;
end;

{ virtinput_send_status: one event to the device; False if it was lost
  (no buffer free). }
function TVirtioInputDriver.SendStatus(Kind, Code: Word; Value: LongInt): Boolean;
var
  Index: LongInt;
  Event: PByte;
  Segment: TVirtqSegment;
begin
  Result := False;
  ReclaimStatus;
  for Index := 0 to StatusBuffers - 1 do
    if FStatusFree[Index] then
    begin
      Event := FStatus.Address + LongWord(Index) * EventBytes;
      PWord(Event)^ := NtoLE(Kind);
      PWord(Event + 2)^ := NtoLE(Code);
      PLongInt(Event + 4)^ := NtoLE(Value);
      Segment.DeviceAddress := FStatus.DeviceAddress + LongWord(Index) * EventBytes;
      Segment.Length := EventBytes;
      Segment.Writable := False;
      if not FStatusQueue.Add([Segment], PtrUInt(Index)) then
        Exit;
      FStatusFree[Index] := False;
      FStatusQueue.Kick;
      Exit(True);
    end;
end;

{ The relay's lock lights (DriverInputLight* bits, Linux's LED codes):
  the lights the device has that changed, as the input core passes
  them on. }
procedure TVirtioInputDriver.SetLights(Wanted: LongWord);
var
  Code: LongInt;
  Bit: Word;
begin
  for Code := LightNumLock to LightScrollLock do
  begin
    Bit := 1 shl Code;
    if ((FLights and Bit) = 0) or (((Wanted and Bit) <> 0) = ((FLightsShown and Bit) <> 0)) then
      Continue;
    FLightsShown := FLightsShown xor Bit;
    if not SendStatus(EventLight, Code, Ord((Wanted and Bit) <> 0)) then
      WriteLn(StdErr, 'virtio-input: no status buffer free, a light''s change lost');
  end;
end;

procedure TVirtioInputDriver.StartRequest(const Request: TDriverRequest);
begin
  if (Request.Entry.Operation = DriverRequestControl) and (Request.Entry.Code = DriverControlInputLights) then
  begin
    if FStatusQueue = nil then
    begin
      Complete(Request, ErrorNoDevice, 0);
      Exit;
    end;
    SetLights(LongWord(Request.Entry.Value));
    Complete(Request, ErrorNone, 0);
    Exit;
  end;
  if (Request.Entry.Operation <> DriverRequestRead) or (Request.Entry.Code <> DriverControlInputEvent) or
     (Request.Data = nil) or (Request.Entry.BufferLength < 8) then
  begin
    Complete(Request, ErrorInvalidArgument, 0);
    Exit;
  end;
  SetLength(FReads, Length(FReads) + 1);
  FReads[High(FReads)] := Request;
  Answer;
end;

procedure TVirtioInputDriver.Cancel(RequestId: QWord);
var
  Index: LongInt;
begin
  for Index := 0 to High(FReads) do
    if FReads[Index].Entry.RequestId = RequestId then
    begin
      Complete(FReads[Index], ErrorCanceled, 0);
      Delete(FReads, Index, 1);
      Exit;
    end;
end;

procedure TVirtioInputDriver.InterruptFired(Interrupt: TDeviceInterrupt; Count: QWord);
var
  Token: PtrUInt;
  Written: LongWord;
  Event: PByte;
  Taken: Boolean;
begin
  FDevice.TakeInterruptCause;
  Taken := False;
  while FQueue.TakeUsed(Token, Written) do
  begin
    if Token < EventBuffers then
    begin
      Event := FEvents.Address + Token * EventBytes;
      if Written >= EventBytes then
        TakeEvent(PWord(Event)^, PWord(Event + 2)^, PLongInt(Event + 4)^);
      GiveBuffer(LongWord(Token));
      Taken := True;
    end;
  end;
  if Taken then
    FQueue.Kick;
  ReclaimStatus;
  if not FDevice.UsesMsix then
    Interrupt.Acknowledge;
end;

function TVirtioInputDriver.InterruptCount: LongInt;
begin
  Result := Ord(FInterrupt <> nil);
end;

function TVirtioInputDriver.InterruptAt(Index: LongInt): TDeviceInterrupt;
begin
  Result := FInterrupt;
end;

end.
