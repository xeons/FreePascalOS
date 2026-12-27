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
  The gamepad-vendor package's driver: Xbox 360 pads (wired, and the
  Wireless Receiver's pad links), Xbox One and Series pads and Sony's
  pads (DualShock 3 and 4, DualSense) on USB, in user mode. The
  kernel's build is Drivers.UsbGamepads (its gamepad-vendor half); both
  speak the same protocol units (kernel/drivers/gamepads:
  Drivers.GamepadProtocols and the per-protocol report units), so the
  reports are read, and the messages made, byte for byte alike.

  - At the start the protocol is chosen from the interface (class,
    subclass, protocol, then vendor and product), the device set up
    (its setup messages queued), and ReadsPosted interrupt IN reads
    posted; a pad that is there is published
    (DriverClassEventGamepadConnected).
  - Each report: the protocol reads it; a changed state is published
    (DriverClassEventGamepadState, with when the report came), a
    receiver's pad coming or going is published as connected or
    disconnected. Queued messages go one at a time, as the kernel's
    Gamepads thread sends them: on the interrupt OUT endpoint, or as
    SET_REPORT and GET_REPORT requests.
  - The class's writes: DriverControlGamepadRumble (a TAbiGamepadRumble)
    and DriverControlGamepadLights (a TAbiGamepadLights), queued as the
    protocol's messages and completed at once.
}
unit GamepadVendor.Driver;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  Driver.Objects,
  Driver.UsbBus,
  Driver.UsbClass,
  Drivers.GamepadMessages,
  Drivers.GamepadProtocols;

const
  ReadsPosted = 4;
  ReportReadBytes = 64;

type
  TGamepadVendorDriver = class(TUsbClassDriver)
  private
    FIn: TAbiGrantUsbEndpoint;
    FOut: TAbiGrantUsbEndpoint;
    FHasOut: Boolean;
    FDevice: TGamepadDevice;
    FReadsPosted: LongInt;
    FSending: Boolean;
    FConnected: Boolean;
    FReports: QWord;
    FMessagesSent: QWord;
    FMessagesFailed: QWord;
    procedure PostReads;
    procedure SendQueued;
    procedure PublishConnected;
    procedure PublishState(ReportTime: QWord);
    procedure PublishDisconnected;
    procedure TakeReport(const Data: TBytes; Length: LongWord; ReportTime: QWord);
  protected
    function ClassKind: LongWord; override;
    function StartUsb: LongInt; override;
    procedure UsbCompleted(const Completion: TUsbCompletion); override;
    procedure ClassRequest(const Request: TDriverRequest); override;
  public
    function Name: string; override;
    function Version: string; override;
    property Device: TGamepadDevice read FDevice;
    property Reports: QWord read FReports;
    property MessagesSent: QWord read FMessagesSent;
    property MessagesFailed: QWord read FMessagesFailed;
  end;

implementation

const
  TagRead = 1;
  TagMessage = 2;
  ClassRequestToInterface = $21;
  ClassRequestFromInterface = $A1;
  ReportTypeOutput = 2;
  ReportTypeFeature = 3;

function TGamepadVendorDriver.Name: string;
begin
  Result := 'gamepad-vendor';
end;

function TGamepadVendorDriver.Version: string;
begin
  Result := '1.0.0';
end;

function TGamepadVendorDriver.ClassKind: LongWord;
begin
  Result := DriverClassGamepad;
end;

function TGamepadVendorDriver.StartUsb: LongInt;
var
  Protocol: Word;
begin
  Protocol := GamepadProtocolForInterface(FUsbDescription.InterfaceClass, FUsbDescription.InterfaceSubclass,
    FUsbDescription.InterfaceProtocol, FUsbDescription.Vendor, FUsbDescription.Product);
  if (Protocol = 0) or (Protocol = GamepadProtocolHid) then
  begin
    Say('not an Xbox or PlayStation interface');
    Exit(ErrorNoDevice);
  end;
  if (Protocol = GamepadProtocolXboxOne) and (FUsbDescription.InterfaceNumber <> 0) then
    Exit(ErrorNoDevice);
  if not FindUsbEndpoint(FUsbDescription, UsbTransferInterrupt, True, FIn) then
  begin
    Say('the interface has no interrupt IN endpoint');
    Exit(ErrorNoDevice);
  end;
  FHasOut := FindUsbEndpoint(FUsbDescription, UsbTransferInterrupt, False, FOut);
  if not StartGamepadDevice(FDevice, Protocol, GamepadBusUsb, FUsbDescription.Vendor, FUsbDescription.Product,
     FUsbDescription.Release, nil, nil, 0) then
    Exit(ErrorNoDevice);
  Say(Format('game controller, %s%s', [StrPas(@FDevice.Name[0]),
    BoolToStr(FHasOut, '', ', no interrupt OUT endpoint')]));
  PostReads;
  if FDevice.PadPresent then
    PublishConnected;
  SendQueued;
  Result := ErrorNone;
end;

procedure TGamepadVendorDriver.PostReads;
var
  Length: LongWord;
begin
  Length := FIn.MaximumPacket;
  if (Length = 0) or (Length > ReportReadBytes) then
    Length := ReportReadBytes;
  while (FReadsPosted < ReadsPosted) and not FGone do
  begin
    if not Submit(UsbInterruptInTransfer(TagRead, FIn.Address, Length)) then
      Exit;
    Inc(FReadsPosted);
  end;
end;

procedure TGamepadVendorDriver.SendQueued;
var
  Message: TGamepadMessage;
  Data: TBytes;
  Sent: Boolean;
begin
  while not FSending and not FGone and TakeGamepadMessage(FDevice.Queue, Message) do
  begin
    SetLength(Data, Message.Length);
    if Message.Length > 0 then
      Move(Message.Data[0], Data[0], Message.Length);
    case Message.Transport of
      GamepadSendInterrupt:
        Sent := FHasOut and Submit(UsbInterruptOutTransfer(TagMessage, FOut.Address, Data));
      GamepadSendOutputReport:
        if FHasOut then
          Sent := Submit(UsbInterruptOutTransfer(TagMessage, FOut.Address, Data))
        else
          Sent := Submit(UsbControlTransfer(TagMessage, ClassRequestToInterface, UsbRequestSetReport,
            (ReportTypeOutput shl 8) or Message.ReportId, FUsbDescription.InterfaceNumber, Data, Message.Length));
      GamepadSendFeatureReport:
        Sent := Submit(UsbControlTransfer(TagMessage, ClassRequestToInterface, UsbRequestSetReport,
          (ReportTypeFeature shl 8) or Message.ReportId, FUsbDescription.InterfaceNumber, Data, Message.Length));
      GamepadGetFeatureReport:
        Sent := Submit(UsbControlTransfer(TagMessage, ClassRequestFromInterface, UsbRequestGetReport,
          (ReportTypeFeature shl 8) or Message.ReportId, FUsbDescription.InterfaceNumber, nil, Message.Length));
    else
      Sent := False;
    end;
    if Sent then
      FSending := True
    else
      Inc(FMessagesFailed);
  end;
end;

procedure TGamepadVendorDriver.PublishConnected;
var
  Event: TAbiDriverClassEvent;
begin
  Event := BlankClassEvent(DriverClassEventGamepadConnected);
  DescribeGamepadDevice(FDevice, Event.Gamepad);
  Event.State := FDevice.State;
  StrPLCopy(@Event.Name[0], StrPas(@FDevice.Name[0]), High(Event.Name));
  Publish(Event);
  FConnected := True;
end;

procedure TGamepadVendorDriver.PublishState(ReportTime: QWord);
var
  Event: TAbiDriverClassEvent;
begin
  Event := BlankClassEvent(DriverClassEventGamepadState);
  Event.ReportTime := ReportTime;
  Event.State := FDevice.State;
  Publish(Event);
end;

procedure TGamepadVendorDriver.PublishDisconnected;
begin
  Publish(BlankClassEvent(DriverClassEventGamepadDisconnected));
  FConnected := False;
end;

procedure TGamepadVendorDriver.TakeReport(const Data: TBytes; Length: LongWord; ReportTime: QWord);
var
  Outcomes: TGamepadReportOutcomes;
begin
  if Length = 0 then
    Exit;
  Inc(FReports);
  Outcomes := TakeGamepadReport(FDevice, @Data[0], Length);
  if GamepadPadLeft in Outcomes then
    PublishDisconnected;
  if GamepadPadArrived in Outcomes then
    PublishConnected
  else if (GamepadStateChanged in Outcomes) and FConnected then
    PublishState(ReportTime);
end;

procedure TGamepadVendorDriver.UsbCompleted(const Completion: TUsbCompletion);
begin
  case Completion.Tag of
    TagRead:
      begin
        Dec(FReadsPosted);
        if Completion.Status = ErrorNone then
          TakeReport(Completion.Data, Completion.Moved, Completion.ReportTime);
        if Completion.Status <> ErrorNoDevice then
          PostReads;
      end;
    TagMessage:
      begin
        FSending := False;
        if Completion.Status = ErrorNone then
          Inc(FMessagesSent)
        else
          Inc(FMessagesFailed);
      end;
  end;
  SendQueued;
end;

procedure TGamepadVendorDriver.ClassRequest(const Request: TDriverRequest);
var
  Rumble: TAbiGamepadRumble;
  Lights: TAbiGamepadLights;
begin
  if Request.Entry.Operation <> DriverRequestWrite then
  begin
    Complete(Request, ErrorUnsupported, 0);
    Exit;
  end;
  case Request.Entry.Code of
    DriverControlGamepadRumble:
      begin
        if Request.Entry.BufferLength < SizeOf(Rumble) then
        begin
          Complete(Request, ErrorInvalidArgument, 0);
          Exit;
        end;
        Move(Request.Data^, Rumble, SizeOf(Rumble));
        SetGamepadRumble(FDevice, Rumble);
      end;
    DriverControlGamepadLights:
      begin
        if Request.Entry.BufferLength < SizeOf(Lights) then
        begin
          Complete(Request, ErrorInvalidArgument, 0);
          Exit;
        end;
        Move(Request.Data^, Lights, SizeOf(Lights));
        SetGamepadLights(FDevice, Lights);
      end;
  else
    begin
      Complete(Request, ErrorUnsupported, 0);
      Exit;
    end;
  end;
  Complete(Request, ErrorNone, Request.Entry.BufferLength);
  SendQueued;
end;

end.
