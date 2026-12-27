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
  A device tree slot's card power (Linux 7.3.7): the vmmc-supply
  regulator when it is a "regulator-fixed" with an enable GPIO
  (drivers/regulator/fixed.c, mmc_regulator_set_ocr), and the
  mmc-pwrseq when it is "mmc-pwrseq-simple"
  (drivers/mmc/core/pwrseq_simple.c).

  The fixed regulator: its "gpio" line, active high only with
  enable-active-high (gpiolib-of's quirk for regulator-fixed), driven
  inactive when found unless regulator-boot-on (fixed.c's GPIOD_OUT_LOW
  / _HIGH), enabled with the line active and startup-delay-us waited,
  disabled with it inactive, off-on-delay-us kept between an off and
  the next on. On the Pi 5 this is wl-on-reg: WL_ON, gio 28, 150 ms.

  The simple power sequence: its reset-gpios all asserted when found
  (GPIOD_OUT_HIGH) and before power on, deasserted after it with
  post-power-on-delay-ms, asserted at power off with power-off-delay-us;
  its "ext_clock" a fixed-clock, which runs by itself (any other clock
  is reported, not driven). The Pi 5's tree has none (its WL_ON is the
  regulator above); other boards' brcmfmac slots have one.

  The 32 kHz LPO clock brcmfmac's of.c takes ("clocks" named "lpo") is
  brcmfmac's (BroadcomWireless.Platform); the Pi 5 names none.
}
unit Drivers.Mmc.SlotPower;

{$mode objfpc}

interface

uses
  Io.GpioControllers,
  Drivers.Mmc.Host;

const
  MaximumResetLines = 4;

type
  PMmcSlotPower = ^TMmcSlotPower;
  TMmcSlotPower = record
    { vmmc-supply as a GPIO fixed regulator. }
    HasSupply: Boolean;
    SupplyNode: LongInt;
    SupplyName: PChar;
    SupplyLine: TGpioLine;
    StartupDelayMicroseconds: LongWord;
    OffOnDelayMicroseconds: LongWord;
    SupplyEnabled: Boolean;
    SupplyOffAt: QWord;
    { mmc-pwrseq-simple. }
    HasSequence: Boolean;
    SequenceNode: LongInt;
    ResetCount: Integer;
    ResetLines: array[0..MaximumResetLines - 1] of TGpioLine;
    PostPowerOnDelayMilliseconds: LongWord;
    PowerOffDelayMicroseconds: LongWord;
  end;

{ The slot's supply and power sequence from its tree node. False (and
  Missing, what for the log) if one is named whose GPIO controller has
  no driver yet: the slot should wait for it. }
function PrepareMmcSlotPower(HostTreeNode: LongInt; out Power: TMmcSlotPower; out Missing: PChar): Boolean;
{ The supply on (startup delay waited) or off; nothing without one. }
procedure SetMmcSlotSupply(Power: PMmcSlotPower; Enable: Boolean);
{ The power sequence's steps, for TMmcHost.PowerSequence (Context: the
  TMmcSlotPower). }
procedure RunMmcSlotPowerSequence(Context: Pointer; Step: TMmcPowerSequenceStep);

implementation

uses
  Runtime.Memory,
  Kernel.Clock,
  Kernel.Scheduler,
  DeviceTree.Blob,
  Firmware.DeviceTree,
  Io.PlatformDevices,
  Debug.Output;

function MicrosecondsAsMilliseconds(Microseconds: LongWord): LongWord;
begin
  Result := (Microseconds + 999) div 1000;
end;

procedure SetResetLines(Power: PMmcSlotPower; Asserted: Boolean);
var
  Index: Integer;
begin
  for Index := 0 to Power^.ResetCount - 1 do
    SetDeviceTreeGpioLine(Power^.ResetLines[Index], Asserted);
end;

function PrepareSupply(Tree: PDeviceTree; HostTreeNode: LongInt; var Power: TMmcSlotPower;
  out Missing: PChar): Boolean;
var
  Phandle: LongWord;
  Node: LongInt;
  Value: LongWord;
begin
  Result := True;
  Missing := nil;
  if not ReadCellProperty(Tree^, HostTreeNode, 'vmmc-supply', Phandle) then
    Exit;
  Node := FindNodeByPhandle(Tree^, Phandle);
  if (Node = NoNode) or not NodeIsCompatible(Tree^, Node, 'regulator-fixed') or not NodeIsEnabled(Tree^, Node) then
    Exit;
  if not NodeHasProperty(Tree^, Node, 'gpio') and not NodeHasProperty(Tree^, Node, 'gpios') then
    { Always on. }
    Exit;
  if not FindDeviceTreeGpioLine(Node, 'gpio', 0, Power.SupplyLine) and
     not FindDeviceTreeGpioLine(Node, 'gpios', 0, Power.SupplyLine) then
  begin
    Missing := 'the vmmc-supply regulator''s GPIO controller';
    Exit(False);
  end;
  { gpiolib-of: a fixed regulator's line is active high only with
    enable-active-high, whatever its flags say. }
  Power.SupplyLine.ActiveLow := not NodeHasProperty(Tree^, Node, 'enable-active-high');
  Power.HasSupply := True;
  Power.SupplyNode := Node;
  Power.SupplyName := ReadTextProperty(Tree^, Node, 'regulator-name');
  if ReadCellProperty(Tree^, Node, 'startup-delay-us', Value) then
    Power.StartupDelayMicroseconds := Value;
  if ReadCellProperty(Tree^, Node, 'off-on-delay-us', Value) then
    Power.OffOnDelayMicroseconds := Value;
  Power.SupplyEnabled := NodeHasProperty(Tree^, Node, 'regulator-boot-on');
  SetDeviceTreeGpioLine(Power.SupplyLine, Power.SupplyEnabled);
  Power.SupplyOffAt := UptimeMilliseconds;
end;

function PrepareSequence(Tree: PDeviceTree; HostTreeNode: LongInt; var Power: TMmcSlotPower;
  out Missing: PChar): Boolean;
var
  Phandle: LongWord;
  Node: LongInt;
  Value: LongWord;
  Line: TGpioLine;
  ClockPhandle: LongWord;
  ClockNode: LongInt;
begin
  Result := True;
  Missing := nil;
  if not ReadCellProperty(Tree^, HostTreeNode, 'mmc-pwrseq', Phandle) then
    Exit;
  Node := FindNodeByPhandle(Tree^, Phandle);
  if (Node = NoNode) or not NodeIsCompatible(Tree^, Node, 'mmc-pwrseq-simple') or not NodeIsEnabled(Tree^, Node) then
    Exit;
  Power.SequenceNode := Node;
  Power.ResetCount := 0;
  while (Power.ResetCount < MaximumResetLines) and
        FindDeviceTreeGpioLine(Node, 'reset-gpios', Power.ResetCount, Line) do
  begin
    Power.ResetLines[Power.ResetCount] := Line;
    Inc(Power.ResetCount);
  end;
  if (Power.ResetCount = 0) and NodeHasProperty(Tree^, Node, 'reset-gpios') then
  begin
    Missing := 'the mmc-pwrseq''s reset GPIO controller';
    Exit(False);
  end;
  if ReadCellProperty(Tree^, Node, 'post-power-on-delay-ms', Value) then
    Power.PostPowerOnDelayMilliseconds := Value;
  if ReadCellProperty(Tree^, Node, 'power-off-delay-us', Value) then
    Power.PowerOffDelayMicroseconds := Value;
  if ReadCellProperty(Tree^, Node, 'clocks', ClockPhandle) then
  begin
    ClockNode := FindNodeByPhandle(Tree^, ClockPhandle);
    if (ClockNode <> NoNode) and not NodeIsCompatible(Tree^, ClockNode, 'fixed-clock') then
    begin
      DebugBeginMessage;
      DebugWriteTag('mmc');
      DebugWriteLine('mmc-pwrseq-simple: its ext_clock is not a fixed clock: not driven here');
      DebugEndMessage;
    end;
  end;
  Power.HasSequence := True;
  { devm_gpiod_get_array(dev, "reset", GPIOD_OUT_HIGH). }
  SetResetLines(@Power, True);
end;

function PrepareMmcSlotPower(HostTreeNode: LongInt; out Power: TMmcSlotPower; out Missing: PChar): Boolean;
var
  Tree: PDeviceTree;
begin
  ZeroMemory(@Power, SizeOf(Power));
  Missing := nil;
  Result := True;
  Tree := SystemDeviceTree;
  if (Tree = nil) or (HostTreeNode = NoDeviceTreeNode) then
    Exit;
  Result := PrepareSupply(Tree, HostTreeNode, Power, Missing) and PrepareSequence(Tree, HostTreeNode, Power, Missing);
end;

procedure SetMmcSlotSupply(Power: PMmcSlotPower; Enable: Boolean);
var
  Waited: QWord;
begin
  if (Power = nil) or not Power^.HasSupply or (Power^.SupplyEnabled = Enable) then
    Exit;
  if Enable then
  begin
    { _regulator_do_enable: off-on-delay-us since the last off. }
    if Power^.OffOnDelayMicroseconds <> 0 then
    begin
      Waited := UptimeMilliseconds - Power^.SupplyOffAt;
      if Waited < MicrosecondsAsMilliseconds(Power^.OffOnDelayMicroseconds) then
        SleepMilliseconds(MicrosecondsAsMilliseconds(Power^.OffOnDelayMicroseconds) - Waited);
    end;
    SetDeviceTreeGpioLine(Power^.SupplyLine, True);
    if Power^.StartupDelayMicroseconds <> 0 then
      SleepMilliseconds(MicrosecondsAsMilliseconds(Power^.StartupDelayMicroseconds));
  end
  else
  begin
    SetDeviceTreeGpioLine(Power^.SupplyLine, False);
    Power^.SupplyOffAt := UptimeMilliseconds;
  end;
  Power^.SupplyEnabled := Enable;
end;

procedure RunMmcSlotPowerSequence(Context: Pointer; Step: TMmcPowerSequenceStep);
var
  Power: PMmcSlotPower;
begin
  Power := PMmcSlotPower(Context);
  if (Power = nil) or not Power^.HasSequence then
    Exit;
  case Step of
    MmcPowerSequencePrePowerOn:
      SetResetLines(Power, True);
    MmcPowerSequencePostPowerOn:
      begin
        SetResetLines(Power, False);
        if Power^.PostPowerOnDelayMilliseconds <> 0 then
          SleepMilliseconds(Power^.PostPowerOnDelayMilliseconds);
      end;
    MmcPowerSequencePowerOff:
      begin
        SetResetLines(Power, True);
        if Power^.PowerOffDelayMicroseconds <> 0 then
          SleepMilliseconds(MicrosecondsAsMilliseconds(Power^.PowerOffDelayMicroseconds));
      end;
  end;
end;

end.
