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
  MSI laptops' embedded controller (Linux 7.3.7's msi-ec): on a machine
  whose SMBIOS system vendor says "MICRO-STAR INT" or "Micro-Star
  International" (msi_dmi_table's DMI_MATCH: a part of the string), the
  EC's firmware version is read at A0h and looked up in msi-ec.c's
  table (Drivers.MsiEcConfigurations); with a configuration found, every
  battery gets charge_control_start_threshold and
  charge_control_end_threshold (msi-ec's battery hook: a power supply
  extension here), read from and written to the configuration's charge
  control byte. A version the table lacks is refused as Linux refuses
  it, the version in the log.

  The EC is the ACPI one (ec_read/ec_write: Io.AcpiEmbeddedController).
}
unit Drivers.MsiEc;

{$mode objfpc}

interface

{ The module's entry (io-system-started): looks for the machine. }
procedure StartMsiEc;

implementation

uses
  Abi.SystemCalls,
  Runtime.Text,
  Firmware.ReportTables,
  Firmware.SmbiosStrings,
  Io.AcpiEmbeddedController,
  Io.PowerSupplies,
  Io.PowerSupplyProperties,
  Drivers.MsiEcConfigurations,
  Debug.Output;

var
  Configuration: TMsiEcConfiguration;
  Extension: TPowerSupplyExtension;
  Started: Boolean;

function Contains(Text, Part: PChar): Boolean;
var
  Start: Integer;
  Index: Integer;
begin
  Start := 0;
  while Text[Start] <> #0 do
  begin
    Index := 0;
    while (Part[Index] <> #0) and (Text[Start + Index] = Part[Index]) do
      Inc(Index);
    if Part[Index] = #0 then
      Exit(True);
    Inc(Start);
  end;
  Result := False;
end;

function IsMsiMachine: Boolean;
var
  Header: TAbiSmbiosTables;
  Table: PByte;
  Vendor: array[0..63] of Char;
begin
  Result := False;
  Table := ReportedSmbiosTable(Header);
  if (Table = nil) or not FindSmbiosString(Table, Header.TableLength, SmbiosTypeSystem, SmbiosManufacturerField,
       @Vendor[0], SizeOf(Vendor)) then
    Exit;
  Result := Contains(@Vendor[0], 'MICRO-STAR INT') or Contains(@Vendor[0], 'Micro-Star International');
end;

function ReadEc(Address: LongInt; out Value: Byte): Boolean;
var
  Wide: QWord;
begin
  Value := 0;
  Result := (Address >= 0) and (Address <= $FF) and ReadEmbeddedControllerAddress(Address, 8, Wide);
  if Result then
    Value := Byte(Wide);
end;

{ ec_read_seq of the firmware version (12 bytes, zero-terminated). }
function ReadFirmwareVersion(Version: PChar): Boolean;
var
  Index: Integer;
  Value: Byte;
begin
  for Index := 0 to MsiEcFirmwareVersionLength do
    Version[Index] := #0;
  for Index := 0 to MsiEcFirmwareVersionLength - 1 do
  begin
    if not ReadEc(MsiEcFirmwareVersionAddress + Index, Value) then
      Exit(False);
    Version[Index] := Char(Value);
  end;
  Result := True;
end;

procedure ReadThresholds(Extension: PPowerSupplyExtension; var Values: TPowerSupplyValues);
var
  Value: Byte;
begin
  if not ReadEc(Configuration.ChargeControl.Address, Value) then
    Exit;
  SetPowerValue(Values, PowerChargeControlStartThreshold,
    MsiEcThresholdShown(Configuration.ChargeControl, Configuration.ChargeControl.OffsetStart, Value));
  SetPowerValue(Values, PowerChargeControlEndThreshold,
    MsiEcThresholdShown(Configuration.ChargeControl, Configuration.ChargeControl.OffsetEnd, Value));
end;

function SetThreshold(Extension: PPowerSupplyExtension; Prop: TPowerSupplyProperty; Value: Int64): LongInt;
var
  Offset: LongInt;
  Written: Byte;
begin
  case Prop of
    PowerChargeControlStartThreshold: Offset := Configuration.ChargeControl.OffsetStart;
    PowerChargeControlEndThreshold: Offset := Configuration.ChargeControl.OffsetEnd;
  else
    Exit(ErrorNotPermitted);
  end;
  if (Value < 0) or (Value > 255) or
     not MsiEcThresholdStored(Configuration.ChargeControl, Offset, LongInt(Value), Written) then
    Exit(ErrorInvalidArgument);
  if not WriteEmbeddedControllerAddress(Configuration.ChargeControl.Address, 8, Written) then
    Exit(ErrorIo);
  Result := ErrorNone;
end;

procedure StartMsiEc;
var
  Version: array[0..MsiEcFirmwareVersionLength] of Char;
  Index: Integer;
begin
  if Started or not IsMsiMachine then
    Exit;
  if not ReadFirmwareVersion(@Version[0]) then
  begin
    DebugWriteLine('[msi-ec] the embedded controller could not be read');
    Exit;
  end;
  case FindMsiEcConfiguration(@Version[0], Index) of
    MsiEcNoValidVersion:
      begin
        DebugWriteLine('[msi-ec] Unable to find a valid firmware version!');
        Exit;
      end;
    MsiEcUnsupportedVersion:
      begin
        DebugBeginMessage;
        DebugWrite('[msi-ec] Firmware version is not supported: ''');
        DebugWrite(@Version[0]);
        DebugWriteLine('''');
        DebugEndMessage;
        Exit;
      end;
  end;
  Configuration := MsiEcConfiguration(Index)^;
  Started := True;
  Extension.Name := 'msi-ec';
  Extension.Writable := [PowerChargeControlStartThreshold, PowerChargeControlEndThreshold];
  Extension.Read := @ReadThresholds;
  Extension.Setter := @SetThreshold;
  Extension.Context := nil;
  Extension.Accepts := nil;
  RegisterPowerSupplyExtension(@Extension);
  DebugBeginMessage;
  DebugWrite('[msi-ec] firmware ');
  DebugWrite(@Version[0]);
  DebugWrite(': configuration ');
  DebugWriteDecimal(QWord(Index));
  DebugWriteLine(', battery charge thresholds (charge_control_start_threshold, charge_control_end_threshold)');
  DebugEndMessage;
end;

end.
