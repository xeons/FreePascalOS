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
  Intel's SD host _DSM (Linux's sdhci-pci-core.c, intel_dsm_init and
  intel_start_signal_voltage_switch): the slot's ACPI device may have a
  _DSM with GUID F6C13EA5-65CD-461F-AB7A-29F7E8D5BD61, revision 0, whose
  function 0 is the mask of the functions it has (a buffer, at most 4
  bytes); after the controller's signalling switched, function 3 (to
  1.8 V) or 4 (to 3.3 V) is called where the mask has it - the board's
  way to switch the IO lines' supply. What it returns is not looked at,
  as in Linux.
}
unit Drivers.Sdhci.IntelDsm;

{$mode objfpc}

interface

uses
  Drivers.Sdhci.Host;

{ Finds the slot's ACPI device (Segment, Bus, Device, FunctionNumber)
  and its _DSM's functions into Host^.AcpiNode and DsmFunctions. }
procedure FindIntelDsm(Host: PSdhciHost; Segment: Word; Bus, Device, FunctionNumber: Byte);
{ INTEL_DSM_V18_SWITCH or _V33_SWITCH after the switch, if it has it. }
procedure NotifyIntelSignalVoltage(Host: PSdhciHost; Signal180: Boolean);
{ pci_pm_init's platform_pci_set_power_state(D0) for a function already
  in D0 (acpi_device_set_power from an unknown state): the function's
  ACPI companion's _PS0, if it has one. True if one ran. Apollo Lake's
  eMMC companion (\_SB.PCI0.SDHA) clears its power gating enables there
  (DPGE, I3EN, the PMC's gating bits), which the firmware leaves set. }
function RunSlotCompanionPowerOn(Segment: Word; Bus, Device, FunctionNumber: Byte): Boolean;

implementation

uses
  Firmware.AmlValues,
  Firmware.AmlNamespace,
  Firmware.AmlInterpreter,
  Io.AcpiNamespace,
  Io.AcpiPciDevices;

const
  { intel_dsm_guid as guid_t lays it out. }
  IntelSdhciDsmGuid: array[0..15] of Byte = ($A5, $3E, $C1, $F6, $CD, $65, $1F, $46, $AB, $7A, $29, $F7, $E8,
    $D5, $BD, $61);
  DsmFunctions = 0;
  DsmVoltage18Switch = 3;
  DsmVoltage33Switch = 4;

{ __intel_dsm: a buffer's first (up to) 4 bytes, little-endian. The
  interpreter locked by the caller. }
function EvaluateIntelDsm(Node: PAmlNode; Func: Integer; out Number: LongWord): Boolean;
var
  Method: PAmlNode;
  Arguments: array[0..3] of TAmlValue;
  Value: TAmlValue;
  Data: PByte;
  Index, Length: Integer;
begin
  Result := False;
  Number := 0;
  Method := FindChild(Node, SegmentOf('_DSM'));
  if Method = nil then
    Exit;
  Arguments[0] := MakeBufferFrom(@IntelSdhciDsmGuid[0], SizeOf(IntelSdhciDsmGuid));
  Arguments[1] := MakeInteger(0);
  Arguments[2] := MakeInteger(QWord(Func));
  Arguments[3] := MakePackage(0);
  if EvaluateNode(Method, @Arguments[0], 4, Value) then
  begin
    { acpi_evaluate_dsm_typed: a buffer of at least one byte. }
    if (Value.Kind = AmlBuffer) and (ValueLength(Value) >= 1) then
    begin
      Data := ValueData(Value);
      Length := ValueLength(Value);
      if Length > 4 then
        Length := 4;
      for Index := Length - 1 downto 0 do
        Number := (Number shl 8) or Data[Index];
      Result := True;
    end;
    ReleaseValue(Value);
  end;
  for Index := 0 to 3 do
    ReleaseValue(Arguments[Index]);
end;

procedure FindIntelDsm(Host: PSdhciHost; Segment: Word; Bus, Device, FunctionNumber: Byte);
var
  Node: PAmlNode;
  Mask: LongWord;
begin
  Host^.AcpiNode := nil;
  Host^.DsmFunctions := 0;
  Node := FindPciDeviceNode(Segment, Bus, Device, FunctionNumber);
  if Node = nil then
    Exit;
  LockAmlInterpreter;
  if EvaluateIntelDsm(Node, DsmFunctions, Mask) then
  begin
    Host^.AcpiNode := Node;
    Host^.DsmFunctions := Mask;
  end;
  UnlockAmlInterpreter;
end;

function RunSlotCompanionPowerOn(Segment: Word; Bus, Device, FunctionNumber: Byte): Boolean;
var
  Node, Method: PAmlNode;
  Value: TAmlValue;
begin
  Result := False;
  if not AcpiNamespaceIsLoaded then
    Exit;
  Node := FindPciDeviceNode(Segment, Bus, Device, FunctionNumber);
  if Node = nil then
    Exit;
  LockAmlInterpreter;
  Method := FindChild(Node, SegmentOf('_PS0'));
  if (Method <> nil) and EvaluateNode(Method, nil, 0, Value) then
  begin
    ReleaseValue(Value);
    Result := True;
  end;
  UnlockAmlInterpreter;
end;

procedure NotifyIntelSignalVoltage(Host: PSdhciHost; Signal180: Boolean);
var
  Func: Integer;
  Ignored: LongWord;
begin
  if Host^.AcpiNode = nil then
    Exit;
  if Signal180 then
    Func := DsmVoltage18Switch
  else
    Func := DsmVoltage33Switch;
  if (Host^.DsmFunctions and (LongWord(1) shl Func)) = 0 then
    Exit;
  LockAmlInterpreter;
  EvaluateIntelDsm(PAmlNode(Host^.AcpiNode), Func, Ignored);
  UnlockAmlInterpreter;
end;

end.
