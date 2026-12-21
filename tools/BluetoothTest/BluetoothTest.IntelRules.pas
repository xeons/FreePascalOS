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

{ The Intel setup's decisions against Linux's btusb and btintel rules,
  for the two controllers the project runs on: the Framework 16's AX210
  (8087:0032, TLV, variant 17h, CNVi/CNVr 0410h) and the MSI GE76's
  AX201 (8087:0026, TLV, variant 19h, CNVi 0400h, CNVr 01000504h). The
  expected values are written from Linux's rules, not from our code. }
unit BluetoothTest.IntelRules;

{$mode objfpc}
{$H+}

interface

procedure TestIntelRules(const FirmwareDirectory: string);

implementation

uses
  SysUtils,
  Classes,
  TestChecks,
  IntelBluetooth.Rules,
  IntelBluetooth.Version,
  IntelBluetooth.SecureSend;

procedure AddItem(var Reply: TByteArray; ItemType: Byte; const Hex: string);
var
  Value: TByteArray;
  Start: Integer;
begin
  Value := HexToBytes(Hex);
  Start := Length(Reply);
  SetLength(Reply, Start + 2 + Length(Value));
  Reply[Start] := ItemType;
  Reply[Start + 1] := Length(Value);
  if Length(Value) > 0 then
    Move(Value[0], Reply[Start + 2], Length(Value));
end;

{ A bootloader's answer with little-endian registers and the minimum
  build items (1Dh week and year, 1Fh number). }
function Answer(const CnviTop, CnvrTop, CnviBt: string; Image: Byte; const MinimumWeekYear, MinimumNumber: string;
  const FirmwareId: string): TByteArray;
begin
  Result := nil;
  SetLength(Result, 1);
  Result[0] := 0;
  AddItem(Result, $10, CnviTop);
  AddItem(Result, $11, CnvrTop);
  AddItem(Result, $12, CnviBt);
  AddItem(Result, $1C, IntToHex(Image, 2));
  AddItem(Result, $1D, MinimumWeekYear);
  AddItem(Result, $1F, MinimumNumber);
  AddItem(Result, $2F, '01');
  AddItem(Result, $30, '112233445566');
  if FirmwareId <> '' then
    AddItem(Result, $50, FirmwareId);
end;

function NameOf(const Name: TIntelFirmwareName): string;
begin
  Result := StrPas(@Name[0]);
end;

procedure TestUsbTable;
var
  Flags: LongWord;
begin
  Check((MatchUsbBluetooth($8087, $0032, $E0, $01, $01, $E0, $01, $01, Flags) = UsbBluetoothIntel) and
    (Flags = IntelUsbCombined), 'AX210 8087:0032: Intel combined setup, no other flag');
  Check((MatchUsbBluetooth($8087, $0026, $E0, $01, $01, $E0, $01, $01, Flags) = UsbBluetoothIntel) and
    (Flags = IntelUsbCombined), 'AX201 8087:0026: Intel combined setup, no other flag');
  Check((MatchUsbBluetooth($8087, $0026, 0, 0, 0, $E0, $01, $01, Flags) = UsbBluetoothIntel),
    'matched by the interface class alone too');
  Check((MatchUsbBluetooth($8087, $07DC, $E0, $01, $01, $E0, $01, $01, Flags) = UsbBluetoothIntel) and
    (Flags = IntelUsbCombined or IntelUsbNoWidebandSpeech or IntelUsbBrokenInitialCommandCredits or
    IntelUsbBrokenShutdownLed), '8087:07DC: no WBS, broken initial credits, broken shutdown LED');
  Check((MatchUsbBluetooth($8087, $0A2A, $E0, $01, $01, $E0, $01, $01, Flags) = UsbBluetoothIntel) and
    (Flags = IntelUsbCombined or IntelUsbNoWidebandSpeech or IntelUsbBrokenShutdownLed), '8087:0A2A flags');
  Check((MatchUsbBluetooth($8087, $0AA7, $E0, $01, $01, $E0, $01, $01, Flags) = UsbBluetoothIntel) and
    (Flags = IntelUsbCombined or IntelUsbBrokenShutdownLed), '8087:0AA7 flags');
  Check((MatchUsbBluetooth($8087, $0037, $E0, $01, $01, $E0, $01, $01, Flags) = UsbBluetoothIntel) and
    (MatchUsbBluetooth($8087, $0040, $E0, $01, $01, $E0, $01, $01, Flags) = UsbBluetoothIntel),
    '8087:0037 and 0040 are in the table');
  Check(MatchUsbBluetooth($8087, $0099, $E0, $01, $01, $E0, $01, $01, Flags) = UsbBluetoothIgnored,
    'an Intel Bluetooth interface not in the table is left alone');
  Check(MatchUsbBluetooth($8087, $07DA, $E0, $01, $01, $E0, $01, $01, Flags) = UsbBluetoothGeneric,
    '8087:07DA (CSR) is not an Intel setup');
  Check(MatchUsbBluetooth($0BDA, $8771, $E0, $01, $01, $E0, $01, $01, Flags) = UsbBluetoothGeneric,
    'another vendor of the class: generic');
  Check(MatchUsbBluetooth($8087, $0032, $EF, $02, $01, $FF, $01, $01, Flags) = UsbBluetoothNotMatched,
    'not of the class: not matched');
end;

procedure TestRouting;
var
  Reply: TByteArray;
begin
  Reply := HexToBytes('00371000060401' + '0a1400');
  Check(IsLegacyVersionAnswer(@Reply[0], Length(Reply)), 'ten bytes, platform 37h: the legacy record');
  Reply := HexToBytes('00361000060401' + '0a1400');
  Check(not IsLegacyVersionAnswer(@Reply[0], Length(Reply)), 'platform 36h: parsed as TLV');
  Check(IntelTlvRoute($37, $17) = IntelRouteTlv, 'AX210 (17h): TLV bootloader setup');
  Check(IntelTlvRoute($37, $19) = IntelRouteTlv, 'AX201 TLV (19h): TLV bootloader setup');
  Check(IntelTlvRoute($37, $13) = IntelRouteLegacyBootloader, 'HrP (13h) in TLV: the legacy bootloader setup');
  Check((IntelTlvRoute($37, $1A) = IntelRouteUnsupported) and (IntelTlvRoute($37, $15) = IntelRouteUnsupported),
    'variants 15h and 1Ah: unsupported');
  Check(IntelTlvRoute($36, $17) = IntelRouteUnsupported, 'platform other than 37h: unsupported');
  Check((IntelLegacyRoute($07) = IntelRouteLegacyRom) and (IntelLegacyRoute($0B) = IntelRouteLegacyBootloader) and
    (IntelLegacyRoute($0C) = IntelRouteLegacyBootloader) and (IntelLegacyRoute($10) = IntelRouteUnsupported),
    'legacy record routes');
  Check((IntelMicrosoftOpcode($17) = $FC1E) and (IntelMicrosoftOpcode($19) = $FC1E) and
    (IntelMicrosoftOpcode($0B) = 0), 'MSFT extension opcode FC1Eh from 11h on');
end;

procedure TestFixedParameters;
var
  Parameters: array[0..7] of Byte;
  Outcome: Byte;
  Event: TByteArray;
begin
  IntelBootResetParameters($00100800, Parameters);
  CheckBytes(@Parameters[0], 8, '0001000100081000', 'Intel Reset to boot at 100800h');
  IntelBootloaderResetParameters(Parameters);
  CheckBytes(@Parameters[0], 8, '0101010000000000', 'Intel Reset back to the bootloader');
  IntelEventMask(False, Parameters);
  CheckBytes(@Parameters[0], 8, '870c000000000000', 'Intel event mask');
  IntelEventMask(True, Parameters);
  CheckBytes(@Parameters[0], 8, '876e000000000000', 'Intel event mask with debug events');
  IntelDiagnosticsParameters(True, Parameters);
  CheckBytes(@Parameters[0], 3, '030303', 'Intel Set Diagnostics on');
  Check((IntelCommandTimeout = 2000) and (IntelInitTimeout = 10000) and (IntelDownloadWait = 5000) and
    (IntelBootWait = 5000) and (IntelResetToBootloaderPause = 150), 'time-outs: 2 s, 10 s, 5 s, 5 s, 150 ms');
  Event := HexToBytes('02' + '000000000000');
  Check(ClassifyIntelBootloaderEvent(@Event[0], Length(Event), Outcome) = IntelEventBootup, 'bootup: 6 bytes');
  Event := HexToBytes('02' + '0000000000');
  Check(ClassifyIntelBootloaderEvent(@Event[0], Length(Event), Outcome) = IntelEventOther,
    'bootup of another length is not one');
  Event := HexToBytes('06' + '01000000');
  Check((ClassifyIntelBootloaderEvent(@Event[0], Length(Event), Outcome) = IntelEventSecureSendResult) and
    (Outcome = 1), 'Secure Send result: 4 bytes, its result');
end;

procedure TestPlatformRules;
var
  Parameters: array[0..7] of Byte;
  Payload: array[0..3] of Byte;
  WantsDelay: Boolean;
  Values: array[0..9] of QWord;
  Sar: TIntelSar;
  Commands: TIntelSarCommands;
  Index: Integer;
  Text: string;
begin
  { DSBR. }
  Check(not IntelDsbrApplies($00000410, IntelImageOperational, True), 'AX210: no DSBR');
  Check(not IntelDsbrApplies($00000400, IntelImageOperational, True), 'AX201: no DSBR');
  Check(IntelDsbrApplies($00000910, IntelImageOperational, True) and
    not IntelDsbrApplies($00000910, IntelImageOperational, False), 'GaP: DSBR on USB in its firmware');
  Check(IntelDsbrApplies($01000900, IntelImageIntermediateLoader, True) and
    not IntelDsbrApplies($02000900, IntelImageIntermediateLoader, True), 'BlazarI: DSBR in the loader of step 1');
  IntelDsbrParameters(0, Parameters);
  CheckBytes(@Parameters[0], 2, '0000', 'DSBR: Linux never fills the value in');
  { PPAG. }
  Check(not IntelPpagApplies($01000504), 'AX201 (CNVr HrP2 504h): no PPAG');
  Check(IntelPpagApplies($00000410), 'AX210: PPAG looked at');
  Check(IntelPpagCommand($12, $07, Parameters), 'PPAG: Bluetooth domain, mode 7');
  CheckBytes(@Parameters[0], 4, '03000000', 'PPAG: the mode cut to two bits');
  Check(not IntelPpagCommand($12, $04, Parameters) and not IntelPpagCommand($07, $01, Parameters),
    'PPAG: mode 0 or another domain sends nothing');
  { DSM reset method. }
  IntelDsmResetPayload($00000410, Payload, WantsDelay);
  Check(WantsDelay, 'AX210: WDISABLE2 with the 160 ms delay first');
  CheckBytes(@Payload[0], 4, '01000000', 'AX210 reset method payload');
  IntelDsmResetPayload($00000910, Payload, WantsDelay);
  Check(not WantsDelay, 'GaP: VSEC, no delay');
  CheckBytes(@Payload[0], 4, '01000100', 'GaP reset method payload');
  { SAR. }
  Check((IntelSarKindOf($00000410, $00000410) = IntelSarLegacy) and
    (IntelSarKindOf($00000400, $01000504) = IntelSarLegacy), 'AX210 and AX201: legacy SAR');
  Check((IntelSarKindOf($00000910, $00000910) = IntelSarMutual) and
    (IntelSarKindOf($00000900, $00000410) = IntelSarNone), 'GaP mutual, BlazarI none');
  Values[0] := $12; Values[1] := 1; Values[2] := 80; Values[3] := 72; Values[4] := 64; Values[5] := 96;
  Values[6] := 88; Values[7] := 104;
  Check(IntelSarFromPackage(0, @Values[0], 8, Sar), 'BRDS revision 0 with 8 values');
  IntelSarCommands(IntelSarLegacy, Sar, Commands);
  Text := '';
  for Index := 0 to Commands.Count - 1 do
    Text := Text + IntToHex(Commands.Commands[Index].Opcode, 4) + ':' +
      LowerCase(BytesToHex(@Commands.Commands[Index].Parameters[0], Commands.Commands[Index].Length)) + ' ';
  Check(Trim(Text) = 'FC8B:0331010a FC8B:0332010a FC8B:0333010b FC8B:0537010a0908 FC8B:0538010a0908 ' +
    'FC8B:053b010a0908 FC8B:053c010a0908', 'legacy SAR DDC records: ' + Text);
  Values[1] := 0;
  Check(not IntelSarFromPackage(0, @Values[0], 8, Sar), 'SAR off in the BIOS: nothing');
  Check(not IntelSarFromPackage(0, @Values[0], 10, Sar), 'revision 0 needs 8 values');
  Values[1] := 1; Values[2] := 0; Values[3] := 20; Values[4] := 80; Values[5] := 72; Values[6] := 64;
  Values[7] := 96; Values[8] := 88; Values[9] := 104;
  Check(IntelSarFromPackage(1, @Values[0], 10, Sar), 'BRDS revision 1 with 10 values');
  IntelSarCommands(IntelSarMutual, Sar, Commands);
  Text := '';
  for Index := 0 to Commands.Count - 1 do
    Text := Text + IntToHex(Commands.Commands[Index].Opcode, 4) + ':' +
      LowerCase(BytesToHex(@Commands.Commands[Index].Parameters[0], Commands.Commands[Index].Length)) + ' ';
  Check(Trim(Text) = 'FC8B:039e0101 FC8B:039f0114 FC8B:03a00150 FC8B:03a10148 FC8B:03a20140 FC8B:03a3010b FE25:01',
    'mutual SAR with increased power: ' + Text);
end;

procedure TestNamesAndBuilds(const FirmwareDirectory: string);
var
  Reply, Data: TByteArray;
  Version: TIntelTlvVersion;
  Name: TIntelFirmwareName;
  Plan: TIntelFirmwarePlan;
  Stream: TFileStream;
  Path: string;
begin
  { AX210 bootloader, minimum build 75 week 39 of 2026: the file's. }
  Reply := Answer('10040000', '10040000', '00021700', IntelImageBootloader, '2700', '00000000', '');
  Check(ParseIntelTlvVersion(@Reply[0], Length(Reply), Version), 'AX210 answer parses');
  IntelTlvFirmwareName(Version, 'sfi', Name);
  Check(NameOf(Name) = 'intel/ibt-0041-0041.sfi', 'AX210 firmware: ' + NameOf(Name));
  { AX201 0026. }
  Reply := Answer('00040000', '04050001', '00021900', IntelImageBootloader, '0000', '00000000', '');
  Check(ParseIntelTlvVersion(@Reply[0], Length(Reply), Version), 'AX201 answer parses');
  IntelTlvFirmwareName(Version, 'sfi', Name);
  Check(NameOf(Name) = 'intel/ibt-0040-4150.sfi', 'AX201 firmware: ' + NameOf(Name));
  IntelTlvFirmwareName(Version, 'ddc', Name);
  Check(NameOf(Name) = 'intel/ibt-0040-4150.ddc', 'AX201 DDC: ' + NameOf(Name));
  { From 1Eh on: the loader in the bootloader, the firmware id after. }
  Reply := Answer('00090000', '10090000', '00021E00', IntelImageBootloader, '0000', '00000000', '61626300');
  ParseIntelTlvVersion(@Reply[0], Length(Reply), Version);
  IntelTlvFirmwareName(Version, 'sfi', Name);
  Check(NameOf(Name) = 'intel/ibt-0090-0091-iml.sfi', 'variant 1Eh bootloader: the loader: ' + NameOf(Name));
  Reply := Answer('00090000', '10090000', '00021E00', IntelImageIntermediateLoader, '0000', '00000000', '61626300');
  ParseIntelTlvVersion(@Reply[0], Length(Reply), Version);
  IntelTlvFirmwareName(Version, 'sfi', Name);
  Check(NameOf(Name) = 'intel/ibt-0090-0091-abc.sfi', 'variant 1Eh with a firmware id: ' + NameOf(Name));
  { The minimum build: 1Dh gives week and year, 1Fh the number. }
  Reply := Answer('10040000', '10040000', '00021700', IntelImageBootloader, '271a', '4b000000', '');
  ParseIntelTlvVersion(@Reply[0], Length(Reply), Version);
  Check((Version.MinimumBuildNumber = 75) and (Version.MinimumBuildWeek = 39) and (Version.MinimumBuildYear = 26),
    'minimum build 75-39.26 from items 1Dh and 1Fh');
  if FirmwareDirectory = '' then
    Exit;
  Path := IncludeTrailingPathDelimiter(FirmwareDirectory) + 'intel/ibt-0041-0041.sfi';
  if not FileExists(Path) then
    Exit;
  Stream := TFileStream.Create(Path, fmOpenRead);
  try
    SetLength(Data, Stream.Size);
    Stream.ReadBuffer(Data[0], Stream.Size);
  finally
    Stream.Free;
  end;
  Check(FindIntelBootParameters(@Data[0], Length(Data), Plan), 'AX210 file: Write Boot Params from byte 0');
  Check(IntelFirmwareAlreadyRunning(Plan, Version.MinimumBuildNumber, Version.MinimumBuildWeek,
    Version.MinimumBuildYear), 'a bootloader whose minimum build is the file''s has it loaded already');
  Check(not IntelFirmwareAlreadyRunning(Plan, 74, 39, 26), 'another build is downloaded');
end;

procedure TestIntelRules(const FirmwareDirectory: string);
begin
  TestUsbTable;
  TestRouting;
  TestFixedParameters;
  TestPlatformRules;
  TestNamesAndBuilds(FirmwareDirectory);
end;

end.
