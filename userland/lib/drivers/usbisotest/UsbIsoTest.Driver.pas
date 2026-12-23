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
  The usbisotest package's driver (a test driver: taken only with
  driver.test=usb): QEMU's USB audio device, its audio control interface
  and the streaming interface the grant claims with it, for isochronous
  OUT transfers through the bus ring on a real xHCI.

  At the start it reads the configuration descriptor and:
  - asks for a setting the streaming interface has not (the policy
    refuses it: "usbisotest: setting N refused (error E)");
  - opens the stream pool (before selecting a setting with isochronous
    endpoints: the relay opens them into it), selects setting 1
    ("usbisotest: setting 1 selected", the endpoint) and sends TransfersWanted transfers of
    PacketsEach packets (one a frame at full speed), TransfersInFlight
    at a time, a tone in them; then one more it cancels;
  - selects setting 0 and logs what came back: "usbisotest: isochronous
    OUT: P packets, M missed, F failed, B bytes in T ms, frames ok|not
    in order; cancel: error E", then "usbisotest: done".
  Its class device (the test class) answers DriverControlUsbTestCounters
  with the packets sent.
}
unit UsbIsoTest.Driver;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  Driver.Objects,
  Driver.UsbBus,
  Driver.UsbClass,
  Drivers.UsbFunctionInterfaces;

type
  TUsbIsoTestDriver = class(TUsbClassDriver)
  private
    FConfiguration: TBytes;
    FStreaming: Byte;
    FEndpoint: TUsbSettingEndpoint;
    FPacketBytes: LongWord;
    FSubmitted: LongInt;
    FFinished: LongInt;
    FPackets: QWord;
    FMissed: QWord;
    FFailed: QWord;
    FBytes: QWord;
    FStarted: QWord;
    FLastFrame: LongInt;
    FFramesInOrder: Boolean;
    FCancelId: QWord;
    FCancelStatus: LongInt;
    FElapsed: QWord;
    procedure ConfigurationRead(const Completion: TUsbCompletion);
    procedure SettingSelected(const Completion: TUsbCompletion);
    procedure SubmitNext;
    procedure TransferDone(const Completion: TUsbCompletion);
  protected
    function ClassKind: LongWord; override;
    function StartUsb: LongInt; override;
    procedure UsbCompleted(const Completion: TUsbCompletion); override;
    procedure ClassRequest(const Request: TDriverRequest); override;
  public
    function Name: string; override;
    function Version: string; override;
  end;

implementation

const
  DriverControlUsbTestCounters = 1;
  TransfersWanted = 64;
  TransfersInFlight = 4;
  PacketsEach = 32;
  PoolBytes = 65536;
  TagConfiguration = 1;
  TagNoSuchSetting = 2;
  TagSettingOne = 3;
  TagSettingZero = 4;
  TagCancelled = 5;
  TagTransfer = 16;
  UsbDescriptorConfiguration = 2;

function TUsbIsoTestDriver.Name: string;
begin
  Result := 'usbisotest';
end;

function TUsbIsoTestDriver.Version: string;
begin
  Result := '1.0.0';
end;

function TUsbIsoTestDriver.ClassKind: LongWord;
begin
  Result := DriverClassTest;
end;

function TUsbIsoTestDriver.StartUsb: LongInt;
begin
  if FUsbDescription.ClaimedCount = 0 then
  begin
    Say('the grant claims no streaming interface');
    Exit(ErrorNoDevice);
  end;
  FStreaming := FUsbDescription.Claimed[0];
  FLastFrame := -1;
  FFramesInOrder := True;
  Submit(UsbControlTransfer(TagConfiguration, UsbDirectionIn, UsbRequestGetDescriptor,
    UsbDescriptorConfiguration shl 8, 0, nil, UsbMaximumTransfer));
  Result := ErrorNone;
end;

procedure TUsbIsoTestDriver.ConfigurationRead(const Completion: TUsbCompletion);
var
  Endpoints: TUsbSettingEndpoints;
  Settings: Integer;
begin
  if (Completion.Status <> ErrorNone) or (Length(Completion.Data) = 0) then
  begin
    WriteLn(StdErr, 'usbisotest: the configuration descriptor failed (error ', Completion.Status, ')');
    Exit;
  end;
  FConfiguration := Copy(Completion.Data);
  Settings := CountUsbSettings(@FConfiguration[0], Length(FConfiguration), FStreaming);
  if not FindUsbSettingEndpoints(@FConfiguration[0], Length(FConfiguration), FStreaming, 1, Endpoints) or
     (Endpoints.Count = 0) or ((Endpoints.Endpoints[0].Attributes and 3) <> UsbTransferIsochronous) then
  begin
    WriteLn(StdErr, 'usbisotest: interface ', FStreaming, ' setting 1 has no isochronous endpoint');
    Exit;
  end;
  FEndpoint := Endpoints.Endpoints[0];
  FPacketBytes := FEndpoint.RawMaximumPacket and $7FF;
  WriteLn(StdErr, 'usbisotest: streaming interface ', FStreaming, ', ', Settings, ' settings, endpoint ',
    IntToHex(FEndpoint.Address, 2), ' packets of ', FPacketBytes, ' bytes');
  { The pool first: the relay opens the setting's endpoints into it. }
  if FUsb.OpenStreamPool(PoolBytes) <> ErrorNone then
  begin
    WriteLn(StdErr, 'usbisotest: no stream pool');
    Exit;
  end;
  { One the interface has not: the policy refuses it. }
  Submit(UsbSetInterfaceTransfer(TagNoSuchSetting, FStreaming, Settings));
  Submit(UsbSetInterfaceTransfer(TagSettingOne, FStreaming, 1));
end;

procedure TUsbIsoTestDriver.SettingSelected(const Completion: TUsbCompletion);
var
  Index: LongInt;
  Pool: PByte;
begin
  if Completion.Status <> ErrorNone then
  begin
    WriteLn(StdErr, 'usbisotest: setting 1 refused (error ', Completion.Status, ')');
    Exit;
  end;
  WriteLn(StdErr, 'usbisotest: setting 1 selected');
  { A square tone, 16-bit stereo. }
  Pool := FUsb.StreamPool;
  for Index := 0 to PoolBytes div 2 - 1 do
    if (Index div 48) mod 2 = 0 then
      PWord(Pool)[Index] := $1000
    else
      PWord(Pool)[Index] := $F000;
  FStarted := Now;
  for Index := 1 to TransfersInFlight do
    SubmitNext;
end;

procedure TUsbIsoTestDriver.SubmitNext;
var
  Packets: array[0..PacketsEach - 1] of TAbiUsbIsochronousPacket;
  Index: LongInt;
  Slot: LongInt;
begin
  Slot := FSubmitted mod TransfersInFlight;
  for Index := 0 to PacketsEach - 1 do
  begin
    Packets[Index] := Default(TAbiUsbIsochronousPacket);
    Packets[Index].Offset := LongWord(Slot * PacketsEach + Index) * FPacketBytes;
    Packets[Index].Length := FPacketBytes;
  end;
  Inc(FSubmitted);
  Submit(UsbIsochronousTransfer(TagTransfer, DriverUsbIsochronousOut, FEndpoint.Address, Packets));
end;

procedure TUsbIsoTestDriver.TransferDone(const Completion: TUsbCompletion);
var
  Index: LongInt;
  Frame: LongInt;
  Transfer: TUsbTransfer;
  Packets: array[0..PacketsEach - 1] of TAbiUsbIsochronousPacket;
begin
  Inc(FFinished);
  for Index := 0 to High(Completion.Packets) do
  begin
    Inc(FPackets);
    case Completion.Packets[Index].Status of
      ErrorNone: Inc(FBytes, Completion.Packets[Index].Actual);
      DriverUsbPacketMissed: Inc(FMissed);
    else
      Inc(FFailed);
    end;
  end;
  if Length(Completion.Packets) > 0 then
  begin
    Frame := Completion.Packets[High(Completion.Packets)].Frame;
    { 11 bits of frame number: a step back over 1024 frames is a wrap. }
    if (FLastFrame >= 0) and (Frame < FLastFrame) and (FLastFrame - Frame < 1024) then
      FFramesInOrder := False;
    FLastFrame := Frame;
  end;
  if Completion.Status <> ErrorNone then
    WriteLn(StdErr, 'usbisotest: transfer ', FFinished, ' ended with error ', Completion.Status);
  if Completion.Status = ErrorNoDevice then
    Exit;
  if FSubmitted < TransfersWanted then
    SubmitNext
  else if FFinished = TransfersWanted then
  begin
    FElapsed := Now - FStarted;
    { One more, cancelled at once. }
    for Index := 0 to PacketsEach - 1 do
    begin
      Packets[Index] := Default(TAbiUsbIsochronousPacket);
      Packets[Index].Offset := LongWord(Index) * FPacketBytes;
      Packets[Index].Length := FPacketBytes;
    end;
    Transfer := UsbIsochronousTransfer(TagCancelled, DriverUsbIsochronousOut, FEndpoint.Address, Packets);
    if FUsb.Submit(Transfer, FCancelId) = ErrorNone then
      FUsb.CancelTransfer(FCancelId)
    else
      Submit(UsbSetInterfaceTransfer(TagSettingZero, FStreaming, 0));
  end;
end;

procedure TUsbIsoTestDriver.UsbCompleted(const Completion: TUsbCompletion);
begin
  case Completion.Tag of
    TagConfiguration: ConfigurationRead(Completion);
    TagNoSuchSetting:
      if Completion.Status = ErrorNone then
        WriteLn(StdErr, 'usbisotest: a setting the interface has not was allowed')
      else
        WriteLn(StdErr, 'usbisotest: setting refused (error ', Completion.Status, ')');
    TagSettingOne: SettingSelected(Completion);
    TagTransfer: TransferDone(Completion);
    TagCancelled:
      begin
        FCancelStatus := Completion.Status;
        Submit(UsbSetInterfaceTransfer(TagSettingZero, FStreaming, 0));
      end;
    TagSettingZero:
      begin
        WriteLn(StdErr, Format('usbisotest: isochronous OUT: %d packets, %d missed, %d failed, %d bytes in %d ms, ' +
          'frames %s; cancel: error %d; setting 0: error %d', [FPackets, FMissed, FFailed, FBytes, FElapsed,
          BoolToStr(FFramesInOrder, 'in order', 'not in order'), FCancelStatus, Completion.Status]));
        WriteLn(StdErr, 'usbisotest: done');
      end;
  end;
end;

procedure TUsbIsoTestDriver.ClassRequest(const Request: TDriverRequest);
begin
  if (Request.Entry.Operation = DriverRequestControl) and (Request.Entry.Code = DriverControlUsbTestCounters) then
    Complete(Request, ErrorNone, Int64(FPackets))
  else
    Complete(Request, ErrorUnsupported, 0);
end;

end.
