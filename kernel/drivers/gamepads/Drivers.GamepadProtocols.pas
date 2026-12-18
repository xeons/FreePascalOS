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
  One game controller as its protocol sees it, whatever carries its
  reports: what it is, the state its reports leave, the messages it is
  to be sent, and the rumble and lights asked of it.

  A transport (Drivers.UsbGamepads for USB, Drivers.VirtualGamepads for
  tests) starts the device (StartGamepadDevice: the protocol's setup
  messages are queued), hands it every report (TakeGamepadReport: says
  whether the state changed and, for a receiver's pad link, whether the
  pad came or went), sets rumble and lights when programs ask
  (SetGamepadRumble, SetGamepadLights: the messages are queued), and
  sends what is queued.

  Which protocol a USB interface speaks: GamepadProtocolForInterface.
  The Xbox pads by their interface's class, subclass and protocol (so
  third-party pads that speak them are found without a list of ids),
  Sony's pads by vendor and product, any other HID interface whose
  report descriptor has a joystick or game pad as a generic one.

  Plain Pascal with no kernel dependencies (tools/GamepadReportTest).
}
unit Drivers.GamepadProtocols;

{$mode objfpc}
{$pointermath on}

interface

uses
  Abi.SystemCalls,
  Drivers.GamepadMessages,
  Drivers.HidGamepadReports,
  Drivers.XboxOneReports;

const
  UsbClassVendorSpecific = $FF;
  UsbSubclassXbox360 = $5D;
  UsbProtocolXbox360Wired = $01;
  UsbProtocolXbox360Wireless = $81;
  UsbSubclassXboxOne = $47;
  UsbProtocolXboxOne = $D0;

type
  TGamepadReportOutcome = (
    GamepadStateChanged,
    { A receiver's pad link: a pad came, or went. }
    GamepadPadArrived,
    GamepadPadLeft);
  TGamepadReportOutcomes = set of TGamepadReportOutcome;

  PGamepadDevice = ^TGamepadDevice;
  TGamepadDevice = record
    Protocol: Word;
    Bus: LongWord;
    Vendor: Word;
    Product: Word;
    Version: Word;
    Name: array[0..GamepadNameLength - 1] of Char;
    { A pad is there to report (a receiver's link may have none). }
    PadPresent: Boolean;
    State: TAbiGamepadState;
    Queue: TGamepadMessageQueue;
    { What programs asked for. }
    Rumble: TAbiGamepadRumble;
    Player: LongInt;
    Red: Byte;
    Green: Byte;
    Blue: Byte;
    HasColor: Boolean;
    HidLayout: THidGamepadLayout;
    XboxOne: TXboxOneLink;
  end;

{ The protocol of a USB interface: by class, subclass and protocol, then
  (HID interfaces, class 03h) by vendor and product; 0 if none of the
  known ones. A HID interface's report descriptor decides whether it is
  a generic controller (GamepadProtocolHid: StartGamepadDevice fails if
  it is not). }
function GamepadProtocolForInterface(InterfaceClass, Subclass, Protocol: Byte; Vendor, Product: Word): Word;
{ Sets the device up for Protocol and queues its setup messages. A HID
  device's report descriptor is Descriptor; False if it describes no
  controller. Name may be nil (the protocol's own name is used). }
function StartGamepadDevice(var Device: TGamepadDevice; Protocol: Word; Bus: LongWord; Vendor, Product, Version: Word;
  Name: PChar; Descriptor: PByte; DescriptorLength: LongWord): Boolean;
{ The controller forgot everything (woken from suspend to RAM): its
  setup messages, rumble and lights are queued again. }
procedure RestartGamepadDevice(var Device: TGamepadDevice);
{ One report from the controller. }
function TakeGamepadReport(var Device: TGamepadDevice; Report: PByte; Length: LongWord): TGamepadReportOutcomes;
{ Queues what makes the controller show Rumble and its lights. }
procedure SetGamepadRumble(var Device: TGamepadDevice; const Rumble: TAbiGamepadRumble);
procedure SetGamepadLights(var Device: TGamepadDevice; const Lights: TAbiGamepadLights);
{ What the device is, for programs (Slot and Generation are left 0). }
procedure DescribeGamepadDevice(const Device: TGamepadDevice; out Description: TAbiGamepadDescription);

implementation

uses
  Runtime.Memory,
  Drivers.Xbox360Reports,
  Drivers.PlayStationReports;

const
  UsbClassHid = $03;
  VendorMicrosoft = $045E;
  ProductXboxSeries = $0B12;
  ProductDualSenseEdge = $0DF2;

function GamepadProtocolForInterface(InterfaceClass, Subclass, Protocol: Byte; Vendor, Product: Word): Word;
begin
  Result := 0;
  if InterfaceClass = UsbClassVendorSpecific then
  begin
    if (Subclass = UsbSubclassXbox360) and (Protocol = UsbProtocolXbox360Wired) then
      Result := GamepadProtocolXbox360
    else if (Subclass = UsbSubclassXbox360) and (Protocol = UsbProtocolXbox360Wireless) then
      Result := GamepadProtocolXbox360Wireless
    else if (Subclass = UsbSubclassXboxOne) and (Protocol = UsbProtocolXboxOne) then
      Result := GamepadProtocolXboxOne;
  end
  else if InterfaceClass = UsbClassHid then
  begin
    Result := PlayStationProtocolOf(Vendor, Product);
    if Result = 0 then
      Result := GamepadProtocolHid;
  end;
end;

procedure CopyName(var Device: TGamepadDevice; Name: PChar);
var
  Index: Integer;
begin
  Index := 0;
  while (Name[Index] <> #0) and (Index < GamepadNameLength - 1) do
  begin
    Device.Name[Index] := Name[Index];
    Inc(Index);
  end;
  Device.Name[Index] := #0;
end;

function ProtocolName(const Device: TGamepadDevice): PChar;
begin
  case Device.Protocol of
    GamepadProtocolXbox360: Result := 'Xbox 360 Controller';
    GamepadProtocolXbox360Wireless: Result := 'Xbox 360 Wireless Controller';
    GamepadProtocolXboxOne:
      if (Device.Vendor = VendorMicrosoft) and (Device.Product = ProductXboxSeries) then
        Result := 'Xbox Series X Controller'
      else
        Result := 'Xbox One Controller';
    GamepadProtocolDualShock3: Result := 'PS3 Controller';
    GamepadProtocolDualShock4: Result := 'PS4 Controller';
    GamepadProtocolDualSense:
      if Device.Product = ProductDualSenseEdge then
        Result := 'DualSense Edge Wireless Controller'
      else
        Result := 'DualSense Wireless Controller';
  else
    Result := 'USB Game Controller';
  end;
end;

{ The lights and rumble as asked, as the protocol's messages. }
procedure QueueOutput(var Device: TGamepadDevice; Purpose: TGamepadMessagePurpose);
var
  Red: Byte;
  Green: Byte;
  Blue: Byte;
begin
  if Device.HasColor then
  begin
    Red := Device.Red;
    Green := Device.Green;
    Blue := Device.Blue;
  end
  else
    PlayerColor(Device.Player, Red, Green, Blue);
  case Device.Protocol of
    GamepadProtocolXbox360:
      if Purpose = GamepadPurposeRumble then
        QueueXbox360Rumble(Device.Queue, Device.Rumble.LowFrequency, Device.Rumble.HighFrequency)
      else
        QueueXbox360Lights(Device.Queue, Device.Player);
    GamepadProtocolXbox360Wireless:
      if Device.PadPresent then
        if Purpose = GamepadPurposeRumble then
          QueueXbox360WirelessRumble(Device.Queue, Device.Rumble.LowFrequency, Device.Rumble.HighFrequency)
        else
          QueueXbox360WirelessLights(Device.Queue, Device.Player);
    GamepadProtocolXboxOne:
      if Purpose = GamepadPurposeRumble then
        QueueXboxOneRumble(Device.XboxOne, Device.Queue, Device.Rumble);
    GamepadProtocolDualShock3:
      QueueDualShock3Output(Device.Queue, Purpose, Device.Rumble, Device.Player);
    GamepadProtocolDualShock4:
      QueueDualShock4Output(Device.Queue, Purpose, Device.Rumble, Red, Green, Blue);
    GamepadProtocolDualSense:
      QueueDualSenseOutput(Device.Queue, Purpose, Device.Rumble, Red, Green, Blue, Device.Player);
  end;
end;

{ What the protocol sends before the controller reports. }
procedure QueueSetup(var Device: TGamepadDevice);
begin
  case Device.Protocol of
    GamepadProtocolXbox360Wireless:
      QueueXbox360WirelessPresenceQuery(Device.Queue);
    GamepadProtocolXboxOne:
      QueueXboxOneStart(Device.XboxOne, Device.Queue);
    GamepadProtocolDualShock3:
      QueueDualShock3Start(Device.Queue);
    GamepadProtocolDualSense:
      QueueDualSenseStart(Device.Queue);
  end;
end;

function StartGamepadDevice(var Device: TGamepadDevice; Protocol: Word; Bus: LongWord; Vendor, Product, Version: Word;
  Name: PChar; Descriptor: PByte; DescriptorLength: LongWord): Boolean;
begin
  ZeroMemory(@Device, SizeOf(Device));
  Device.Protocol := Protocol;
  Device.Bus := Bus;
  Device.Vendor := Vendor;
  Device.Product := Product;
  Device.Version := Version;
  Device.Player := -1;
  ClearGamepadState(Device.State);
  ClearGamepadMessages(Device.Queue);
  Device.PadPresent := Protocol <> GamepadProtocolXbox360Wireless;
  Result := True;
  case Protocol of
    GamepadProtocolHid:
      Result := (Descriptor <> nil) and ParseHidGamepadLayout(Descriptor, DescriptorLength, Device.HidLayout);
    GamepadProtocolXbox360, GamepadProtocolXboxOne:
      Device.State.BatteryState := GamepadBatteryWired;
    GamepadProtocolXbox360Wireless, GamepadProtocolDualShock3, GamepadProtocolDualShock4,
    GamepadProtocolDualSense: ;
  else
    Result := False;
  end;
  if Protocol = GamepadProtocolXboxOne then
    InitializeXboxOneLink(Device.XboxOne, Vendor, Product);
  if Result then
    QueueSetup(Device);
  if (Name <> nil) and (Name[0] <> #0) then
    CopyName(Device, Name)
  else
    CopyName(Device, ProtocolName(Device));
end;

procedure RestartGamepadDevice(var Device: TGamepadDevice);
begin
  ClearGamepadMessages(Device.Queue);
  if Device.Protocol = GamepadProtocolXboxOne then
    Device.XboxOne.InputSeen := False;
  QueueSetup(Device);
  QueueOutput(Device, GamepadPurposeLights);
  QueueOutput(Device, GamepadPurposeRumble);
end;

function StatesDiffer(const First, Second: TAbiGamepadState): Boolean;
begin
  Result := not MemoryIsEqual(@First, @Second, SizeOf(TAbiGamepadState));
end;

function TakeGamepadReport(var Device: TGamepadDevice; Report: PByte; Length: LongWord): TGamepadReportOutcomes;
var
  Before: TAbiGamepadState;
  Taken: Boolean;
  Present: Boolean;
begin
  Result := [];
  Before := Device.State;
  Taken := False;
  case Device.Protocol of
    GamepadProtocolHid:
      if IsHidGamepadReport(Device.HidLayout, Report, Length) then
      begin
        ReadHidGamepadReport(Device.HidLayout, Report, Length, Device.State);
        Taken := True;
      end;
    GamepadProtocolXbox360:
      Taken := ReadXbox360Report(Report, Length, Device.State);
    GamepadProtocolXbox360Wireless:
      case ReadXbox360WirelessReport(Report, Length, Device.State, Present) of
        Xbox360WirelessPadData, Xbox360WirelessBattery:
          Taken := Device.PadPresent;
        Xbox360WirelessPresence:
          if Present and not Device.PadPresent then
          begin
            Device.PadPresent := True;
            ClearGamepadState(Device.State);
            Include(Result, GamepadPadArrived);
            { Its player's lights come once it has a slot (the
              transport sets them). }
          end
          else if not Present and Device.PadPresent then
          begin
            Device.PadPresent := False;
            Device.Player := -1;
            ClearGamepadState(Device.State);
            Include(Result, GamepadPadLeft);
          end;
      end;
    GamepadProtocolXboxOne:
      Taken := ReadXboxOneMessage(Device.XboxOne, Report, Length, Device.State, Device.Queue) in
        [XboxOneInput, XboxOneGuide];
    GamepadProtocolDualShock3:
      Taken := ReadDualShock3Report(Report, Length, Device.State);
    GamepadProtocolDualShock4:
      Taken := ReadDualShock4Report(Report, Length, Device.State);
    GamepadProtocolDualSense:
      Taken := ReadDualSenseReport(Report, Length, Device.Product = ProductDualSenseEdge, Device.State);
  end;
  if not Taken then
    Exit;
  Inc(Device.State.ReportCount);
  Before.ReportCount := Device.State.ReportCount;
  if StatesDiffer(Before, Device.State) then
    Include(Result, GamepadStateChanged);
end;

procedure SetGamepadRumble(var Device: TGamepadDevice; const Rumble: TAbiGamepadRumble);
begin
  Device.Rumble := Rumble;
  QueueOutput(Device, GamepadPurposeRumble);
end;

procedure SetGamepadLights(var Device: TGamepadDevice; const Lights: TAbiGamepadLights);
begin
  if (Lights.Flags and GamepadLightsPlayer) <> 0 then
    Device.Player := Lights.Player;
  if (Lights.Flags and GamepadLightsColor) <> 0 then
  begin
    Device.Red := Lights.Red;
    Device.Green := Lights.Green;
    Device.Blue := Lights.Blue;
    Device.HasColor := True;
  end;
  QueueOutput(Device, GamepadPurposeLights);
end;

function FeaturesOf(const Device: TGamepadDevice): LongWord;
begin
  case Device.Protocol of
    GamepadProtocolXbox360:
      Result := GamepadFeatureRumble or GamepadFeaturePlayerLights;
    GamepadProtocolXbox360Wireless:
      Result := GamepadFeatureRumble or GamepadFeaturePlayerLights or GamepadFeatureBattery;
    GamepadProtocolXboxOne:
      Result := GamepadFeatureRumble or GamepadFeatureTriggerRumble;
    GamepadProtocolDualShock3:
      Result := GamepadFeatureRumble or GamepadFeaturePlayerLights or GamepadFeatureMotion;
    GamepadProtocolDualShock4:
      Result := GamepadFeatureRumble or GamepadFeatureLightColor or GamepadFeatureTouchpad or
        GamepadFeatureMotion or GamepadFeatureBattery;
    GamepadProtocolDualSense:
      Result := GamepadFeatureRumble or GamepadFeatureLightColor or GamepadFeaturePlayerLights or
        GamepadFeatureTouchpad or GamepadFeatureMotion or GamepadFeatureBattery;
  else
    Result := 0;
  end;
end;

procedure DescribeGamepadDevice(const Device: TGamepadDevice; out Description: TAbiGamepadDescription);
begin
  ZeroMemory(@Description, SizeOf(Description));
  Description.Connected := 1;
  Description.Bus := Device.Bus;
  Description.Vendor := Device.Vendor;
  Description.Product := Device.Product;
  Description.Version := Device.Version;
  Description.Protocol := Device.Protocol;
  Description.Player := Device.Player;
  Description.Features := FeaturesOf(Device);
  CopyMemory(@Description.Name[0], @Device.Name[0], GamepadNameLength);
  if Device.Protocol = GamepadProtocolHid then
  begin
    Description.Layout := GamepadLayoutRaw;
    Description.ButtonCount := Device.HidLayout.ButtonCount;
    Description.AxisCount := Device.HidLayout.AxisCount;
    Description.HatCount := Device.HidLayout.HatCount;
  end
  else
  begin
    Description.Layout := GamepadLayoutStandard;
    Description.ButtonCount := GamepadStandardButtons;
    Description.AxisCount := GamepadStandardAxes;
    if (Description.Features and GamepadFeatureTouchpad) <> 0 then
      Description.TouchCount := GamepadMaximumTouches;
  end;
end;

end.
