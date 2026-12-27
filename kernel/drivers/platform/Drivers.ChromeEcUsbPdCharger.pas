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
  The cros-usbpd-charger cell's supplies (Linux's drivers/power/supply/
  cros_usbpd-charger.c over Io.PowerSupplies): each USB-C port the
  Framework embedded controller manages is a USB supply named
  CROS_USBPD_CHARGER<port> on the cell's node, made when the cell's
  driver starts and taken away when it stops (the class keeps them
  across a restart).

  Each port's EC_CMD_USB_PD_POWER_INFO answer (read by
  Drivers.FrameworkUsbPorts every few seconds) becomes its values as
  Linux's charger driver has them: online while the port sinks power,
  status charging only while it sinks and charges, the most current and
  voltage and the voltage now in micro-units, and the USB type from the
  charger's kind (PD, or PD_DRP when the partner can take both roles;
  C, DCP, CDP, SDP; BrickID for proprietary ones; Unknown, with no
  maxima, while the controller is still finding out).
}
unit Drivers.ChromeEcUsbPdCharger;

{$mode objfpc}

interface

uses
  Io.DeviceNodes,
  Io.PowerSupplyProperties,
  Drivers.ChromeEcPowerDelivery;

{ cros_usbpd_charger_get_power_info's values for one answer. }
procedure UsbPdChargerValues(constref Info: TEcPdPowerInfo; out Values: TPowerSupplyValues);
{ The cell's driver started on Node, or stopped: each port that
  answered has its supply while the cell runs. }
procedure AttachUsbPdChargers(Node: PDeviceNode);
procedure DetachUsbPdChargers;
{ A port's new answer (Drivers.FrameworkUsbPorts' poll). }
procedure UpdateUsbPdCharger(Port: LongWord; constref Info: TEcPdPowerInfo);

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Io.TextBuffers,
  Io.PowerSupplies;

const
  MaximumPorts = 8;

var
  Supplies: array[0..MaximumPorts - 1] of PPowerSupply;
  Last: array[0..MaximumPorts - 1] of TEcPdPowerInfo;
  HasLast: array[0..MaximumPorts - 1] of Boolean;
  CellNode: PDeviceNode = nil;

function UsbTypeOf(constref Info: TEcPdPowerInfo): LongInt;
begin
  case Info.ChargerType of
    PdChargerBc12Sdp, PdChargerVbus: Result := PowerSupplyUsbSdp;
    PdChargerNone:
      if (Info.Role = PdPowerSource) and (Info.DualRole <> PdDualRoleNone) then
        Result := PowerSupplyUsbPdDrp
      else
        Result := PowerSupplyUsbSdp;
    PdChargerOther, PdChargerProprietary: Result := PowerSupplyUsbBrickId;
    PdChargerTypeC: Result := PowerSupplyUsbC;
    PdChargerBc12Dcp: Result := PowerSupplyUsbDcp;
    PdChargerBc12Cdp: Result := PowerSupplyUsbCdp;
    PdChargerPd:
      if Info.DualRole <> PdDualRoleNone then
        Result := PowerSupplyUsbPdDrp
      else
        Result := PowerSupplyUsbPd;
    PdChargerUnknown: Result := PowerSupplyUsbUnknown;
  else
    Result := PowerSupplyUsbSdp;
  end;
end;

procedure UsbPdChargerValues(constref Info: TEcPdPowerInfo; out Values: TPowerSupplyValues);
var
  Online: LongInt;
  Status: LongInt;
  VoltageMaximum: Int64;
  CurrentMaximum: Int64;
begin
  ClearPowerSupplyValues(Values);
  case Info.Role of
    PdPowerSink:
      begin
        Online := 1;
        Status := PowerSupplyStatusCharging;
      end;
    PdPowerSinkNotCharging:
      begin
        Online := 1;
        Status := PowerSupplyStatusNotCharging;
      end;
  else
    begin
      Online := 0;
      Status := PowerSupplyStatusNotCharging;
    end;
  end;
  VoltageMaximum := Info.VoltageMaximum;
  CurrentMaximum := Info.CurrentMaximum;
  if Info.ChargerType = PdChargerUnknown then
  begin
    VoltageMaximum := 0;
    CurrentMaximum := 0;
  end;
  SetPowerValue(Values, PowerOnline, Online);
  SetPowerValue(Values, PowerStatus, Status);
  SetPowerValue(Values, PowerCurrentMax, CurrentMaximum * 1000);
  SetPowerValue(Values, PowerVoltageMaxDesign, VoltageMaximum * 1000);
  SetPowerValue(Values, PowerVoltageNow, Int64(Info.VoltageNow) * 1000);
  SetPowerValue(Values, PowerUsbType, UsbTypeOf(Info));
end;

procedure RegisterPort(Port: LongWord);
var
  Name: array[0..31] of Char;
  Description: TPowerSupplyDescription;
begin
  Name[0] := #0;
  AppendText(@Name[0], SizeOf(Name), 'CROS_USBPD_CHARGER');
  AppendDecimalText(@Name[0], SizeOf(Name), Port);
  ZeroMemory(@Description, SizeOf(Description));
  Description.Name := @Name[0];
  Description.SupplyType := PowerSupplyTypeUsb;
  Supplies[Port] := RegisterPowerSupply(CellNode, Description);
end;

procedure UpdatePort(Port: LongWord);
var
  Values: TPowerSupplyValues;
begin
  if Supplies[Port] = nil then
    RegisterPort(Port);
  UsbPdChargerValues(Last[Port], Values);
  UpdatePowerSupply(Supplies[Port], Values);
end;

procedure AttachUsbPdChargers(Node: PDeviceNode);
var
  Port: LongWord;
begin
  if CellNode <> nil then
    DetachUsbPdChargers;
  CellNode := Node;
  { The ports the controller answered for so far; the others as they
    answer. }
  for Port := 0 to MaximumPorts - 1 do
    if HasLast[Port] then
      UpdatePort(Port);
end;

procedure DetachUsbPdChargers;
var
  Port: LongInt;
begin
  CellNode := nil;
  for Port := 0 to MaximumPorts - 1 do
    if Supplies[Port] <> nil then
    begin
      UnregisterPowerSupply(Supplies[Port]);
      Supplies[Port] := nil;
    end;
end;

procedure UpdateUsbPdCharger(Port: LongWord; constref Info: TEcPdPowerInfo);
begin
  if Port >= MaximumPorts then
    Exit;
  Last[Port] := Info;
  HasLast[Port] := True;
  if CellNode <> nil then
    UpdatePort(Port);
end;

end.
