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
  cros-ec-typec on the Framework's embedded controller (Linux's
  drivers/platform/chrome/cros_ec_typec.c, which reads EC_CMD_TYPEC_
  STATUS; here the same facts from the commands the USB-C ports driver
  already reads each round, EC_CMD_USB_PD_POWER_INFO, EC_CMD_USB_PD_
  CONTROL version 2 and EC_CMD_USB_PD_MUX_INFO): a Type-C port class
  device per port on the usbpd cell's node, its partner while
  something is attached, the cable when the controller found one, and
  the DisplayPort and Thunderbolt modes the mux is in.

  Roles: the power role from the control answer's role bits (as
  cros_typec_set_port_params does from the power role), the data role
  likewise, VCONN from its bit, dual roles from the dual bits; the
  orientation from the mux's polarity; an accessory from the CC state;
  USB4 and USB 3 from the mux; the contract from the power info.
}
unit Drivers.ChromeEcTypec;

{$mode objfpc}

interface

uses
  Io.DeviceNodes,
  Drivers.ChromeEcPowerDelivery;

procedure AttachChromeEcTypec(Node: PDeviceNode);
procedure DetachChromeEcTypec;
{ A port's round (Drivers.FrameworkUsbPorts): HasInfo, HasControl and
  HasMux say which answers there were. }
procedure UpdateChromeEcTypec(Port: LongWord; HasInfo: Boolean; constref Info: TEcPdPowerInfo; HasControl: Boolean;
  constref Control: TEcPdControl; HasMux: Boolean; Mux: Byte);

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Io.TypecStates,
  Io.TypecConnectors;

const
  MaximumPorts = 8;
  { USB_PD_CTRL_ACTIVE_CABLE. }
  ControlActiveCable = $01;

var
  CellNode: PDeviceNode;
  Ports: array[0..MaximumPorts - 1] of PTypecPort;

procedure AttachChromeEcTypec(Node: PDeviceNode);
begin
  CellNode := Node;
end;

procedure DetachChromeEcTypec;
var
  Index: LongInt;
begin
  for Index := 0 to MaximumPorts - 1 do
    if Ports[Index] <> nil then
    begin
      UnregisterTypecPort(Ports[Index]);
      Ports[Index] := nil;
    end;
  CellNode := nil;
end;

procedure UpdateChromeEcTypec(Port: LongWord; HasInfo: Boolean; constref Info: TEcPdPowerInfo; HasControl: Boolean;
  constref Control: TEcPdControl; HasMux: Boolean; Mux: Byte);
var
  State: TTypecPortState;
begin
  if (CellNode = nil) or (Port >= MaximumPorts) then
    Exit;
  if Ports[Port] = nil then
    Ports[Port] := RegisterTypecPort(CellNode, Port);
  if Ports[Port] = nil then
    Exit;
  ZeroMemory(@State, SizeOf(State));
  if HasInfo and (Info.Role <> PdPowerDisconnected) then
  begin
    State.Connected := True;
    State.PowerSource := Info.Role = PdPowerSource;
    State.VoltageMillivolts := Info.VoltageNow;
    State.CurrentMilliamps := Info.CurrentLimit;
    State.MaximumMilliwatts := Info.MaximumPower div 1000;
  end;
  if HasControl then
  begin
    if (Control.Enabled and PdControlConnected) <> 0 then
      State.Connected := True;
    State.PdCapable := (Control.Enabled and PdControlPdCapable) <> 0;
    State.PowerSource := (Control.Role and PdControlRolePowerSource) <> 0;
    State.DataHost := (Control.Role and PdControlRoleDataHost) <> 0;
    State.VconnSource := (Control.Role and PdControlRoleVconn) <> 0;
    State.DualPower := (Control.Role and PdControlRoleDualPower) <> 0;
    State.DualData := (Control.Role and PdControlRoleDualData) <> 0;
    CopyText(@State.StateName[0], @Control.StateName[0], SizeOf(State.StateName));
    if Control.HasVersion2 then
    begin
      case Control.CcState of
        PdCcAudioAccessory: State.Accessory := TypecAccessoryAudio;
        PdCcDebugAccessory, PdCcSourceDebugAccessory: State.Accessory := TypecAccessoryDebug;
      end;
      State.CablePresent := Control.CableSpeed <> 0;
      State.CableActive := (Control.ControlFlags and ControlActiveCable) <> 0;
      State.CableSpeed := Control.CableSpeed;
      State.CableGeneration := Control.CableGeneration;
    end;
  end
  else
  begin
    { The power role only: a port without the control answer. }
    State.DualPower := HasInfo and (Info.DualRole <> PdDualRoleNone);
  end;
  State.UsbMode := TypecUsbMode2;
  if HasMux and State.Connected then
  begin
    if (Mux and PdMuxPolarityInverted) <> 0 then
      State.Orientation := TypecOrientationReverse
    else
      State.Orientation := TypecOrientationNormal;
    if (Mux and PdMuxUsb4Enabled) <> 0 then
      State.UsbMode := TypecUsbMode4
    else if (Mux and PdMuxUsbEnabled) <> 0 then
      State.UsbMode := TypecUsbMode3;
    if (Mux and PdMuxDisplayPortEnabled) <> 0 then
    begin
      State.ModeSvids[State.ModeCount] := TypecSvidDisplayPort;
      State.ModeNumbers[State.ModeCount] := 1;
      State.ModeActive[State.ModeCount] := True;
      Inc(State.ModeCount);
    end;
    if (Mux and PdMuxThunderboltEnabled) <> 0 then
    begin
      State.ModeSvids[State.ModeCount] := TypecSvidThunderbolt;
      State.ModeNumbers[State.ModeCount] := 1;
      State.ModeActive[State.ModeCount] := True;
      Inc(State.ModeCount);
    end;
  end;
  UpdateTypecPort(Ports[Port], State);
end;

end.
