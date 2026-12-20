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
  The decisions the Intel Bluetooth setup takes, kept apart so the host
  tests check each against what Linux's btusb and btintel do (observed
  behaviour; none of their code):

  - which USB devices are driven and with which quirks (btusb's tables:
    the Intel ids with their flags, other Intel devices of the
    Bluetooth class left alone);
  - which setup a Read Version answer leads to (legacy ROM, legacy
    bootloader, TLV bootloader, or unsupported);
  - the fixed command parameters: Intel Reset to boot and to go back to
    the bootloader, the vendor event mask, the DSM reset payload, the
    MSFT extension's opcode;
  - which controllers get DSBR, PPAG and which SAR flavour, and the
    commands SAR and PPAG make of the ACPI tables' values;
  - the lengths a bootloader's vendor events must have.
}
unit IntelBluetooth.Rules;

{$mode objfpc}
{$pointermath on}

interface

const
  { btusb's driver_info flags that matter here. }
  IntelUsbCombined = $0001;
  IntelUsbNoWidebandSpeech = $0002;
  IntelUsbBrokenInitialCommandCredits = $0004;
  IntelUsbBrokenShutdownLed = $0008;
  { 8087:0A5A, the RAM bootloader: SET_INTERFACE(0, 0) first, no SCO. }
  IntelUsbBoot = $0010;
  IntelUsbBrokenIsochronous = $0020;

  IntelVendorId = $8087;

  { Intel commands. }
  OpIntelReset = $FC01;
  OpIntelReadVersion = $FC05;
  OpIntelSecureSend = $FC09;
  OpIntelDsbr = $FC0A;
  OpIntelReadBootParams = $FC0D;
  OpIntelExceptionInfo = $FC22;
  OpIntelSwRfkill = $FC3F;
  OpIntelSetDiagnostics = $FC43;
  OpIntelSetEventMask = $FC52;
  OpIntelReadOffloadUseCases = $FC86;
  OpIntelWriteDdc = $FC8B;
  OpIntelReadFseq = $FCB3;
  OpIntelPpag = $FE0B;
  OpIntelSarEnable = $FE25;
  OpMicrosoftExtension = $FC1E;

  { HCI_CMD_TIMEOUT and HCI_INIT_TIMEOUT. }
  IntelCommandTimeout = 2000;
  IntelInitTimeout = 10000;
  { btintel_download_wait and btintel_boot_wait. }
  IntelDownloadWait = 5000;
  IntelBootWait = 5000;
  { The pause after Intel Reset to the bootloader (USB). }
  IntelResetToBootloaderPause = 150;

  { Vendor event subevents in the bootloader and their lengths after
    the subevent byte. }
  IntelSubeventBootup = $02;
  IntelSubeventSecureSendResult = $06;
  IntelBootupLength = 6;
  IntelSecureSendResultLength = 4;

  { _DSM of the Bluetooth device: AA10F4E0-81AC-4233-ABF6-3B2AC50E28D9
    in the byte order _DSM takes. }
  IntelDsmFunctionWdisable2Delay = 1;
  IntelDsmFunctionResetMethod = 3;
  IntelDsmWdisable2DelayMilliseconds = 160;
  IntelBluetoothDomain = $12;

type
  TUsbBluetoothMatch = (UsbBluetoothNotMatched, UsbBluetoothIgnored, UsbBluetoothGeneric, UsbBluetoothIntel);

  TIntelSetupRoute = (IntelRouteUnsupported, IntelRouteLegacyRom, IntelRouteLegacyBootloader, IntelRouteTlv);

  TIntelSarKind = (IntelSarNone, IntelSarLegacy, IntelSarMutual);

  TIntelBootloaderEvent = (IntelEventOther, IntelEventBootup, IntelEventSecureSendResult);

  { BRDS's Bluetooth package as btintel_acpi_set_sar keeps it (the
    values cut to their field sizes). }
  TIntelSar = record
    Revision: Byte;
    BiosEnabled: LongWord;
    IncreasedPowerMode: LongWord;
    Chain2400A: Byte;
    BasicRate: Byte;
    Edr2: Byte;
    Edr3: Byte;
    Le: Byte;
    Le2M: Byte;
    LeLongRange: Byte;
  end;

  { One command SAR sends. }
  TIntelSarCommand = record
    Opcode: Word;
    Length: Byte;
    Parameters: array[0..7] of Byte;
  end;

  TIntelSarCommands = record
    Count: Integer;
    Commands: array[0..11] of TIntelSarCommand;
  end;

{ A vendor event (its parameters, subevent first) in the bootloader
  (btintel_recv_event): bootup with 6 bytes after the subevent, Secure
  Send result with 4 (Result its first); anything else is not one. }
function ClassifyIntelBootloaderEvent(Parameters: PByte; Length: LongWord; out Result_: Byte): TIntelBootloaderEvent;

{ How btusb treats a USB function: Vendor and Product of the device, its
  class triple and the interface's. Flags are the Intel flags above. }
function MatchUsbBluetooth(Vendor, Product: Word; DeviceClass, DeviceSubclass, DeviceProtocol, InterfaceClass,
  InterfaceSubclass, InterfaceProtocol: Byte; out Flags: LongWord): TUsbBluetoothMatch;

{ True if a Read Version (FC05h, parameter FFh) answer is the legacy
  record: ten bytes and platform 37h. }
function IsLegacyVersionAnswer(Reply: PByte; Length: LongWord): Boolean;
{ The setup for a legacy record's hardware variant. }
function IntelLegacyRoute(HardwareVariant: Byte): TIntelSetupRoute;
{ The setup for a TLV answer's platform and variant (11h-14h: the
  legacy bootloader setup after Read Version without parameter). }
function IntelTlvRoute(Platform, Variant: Byte): TIntelSetupRoute;
{ The MSFT extension's opcode for the variant, 0 if it has none. }
function IntelMicrosoftOpcode(Variant: Byte): Word;

{ Intel Reset that boots the downloaded firmware at BootAddress. }
procedure IntelBootResetParameters(BootAddress: LongWord; out Parameters: array of Byte);
{ Intel Reset that sends the controller back to its bootloader (the
  recovery from a failed download or boot). }
procedure IntelBootloaderResetParameters(out Parameters: array of Byte);
{ Intel Set Event Mask (FC52h). }
procedure IntelEventMask(Debug: Boolean; out Mask: array of Byte);
{ Intel Set Diagnostics (FC43h). }
procedure IntelDiagnosticsParameters(Enable: Boolean; out Parameters: array of Byte);

{ True if Intel DSBR (FC0Ah) is sent for this CNVi top register and
  image type (OnUsb: the transport is USB). }
function IntelDsbrApplies(CnviTop: LongWord; ImageType: Byte; OnUsb: Boolean): Boolean;
{ DSBR's two bytes from the UEFI variable's value (Linux never fills
  the value in: it is always 0). }
procedure IntelDsbrParameters(Value: LongWord; out Parameters: array of Byte);

{ True if PPAG is looked at for this CNVr top register. }
function IntelPpagApplies(CnvrTop: LongWord): Boolean;
{ PPAG's package (its second element's domain and mode): True with the
  four bytes of FE0Bh if it is to be sent. }
function IntelPpagCommand(Domain, Mode: QWord; out Parameters: array of Byte): Boolean;

{ Which SAR the CNVi and CNVr top registers take. }
function IntelSarKindOf(CnviTop, CnvrTop: LongWord): TIntelSarKind;
{ BRDS: its revision and the Bluetooth package's values (Count of
  them); False (nothing to send) if the package does not fit the
  revision or SAR is not enabled in the BIOS. }
function IntelSarFromPackage(Revision: QWord; Values: PQWord; Count: Integer; out Sar: TIntelSar): Boolean;
{ The commands SAR sends, in order (DDC writes, then FE25h for mutual
  SAR). }
procedure IntelSarCommands(Kind: TIntelSarKind; const Sar: TIntelSar; out Commands: TIntelSarCommands);

{ The DSM reset method's payload for the CNVi (byte 2: 0 WDISABLE2, 1
  VSEC); WantsDelay: the WDISABLE2 delay is set first. }
procedure IntelDsmResetPayload(CnviTop: LongWord; out Payload: array of Byte; out WantsDelay: Boolean);

implementation

uses
  Runtime.Memory;

const
  CnviBlazarI = $900;
  CnviBlazarIw = $901;
  CnviGaP = $910;
  CnviBlazarU = $930;
  CnviScP = $A00;
  CnvrFmP2 = $910;
  ImageIntermediateLoader = $02;
  ImageOperational = $03;
  SarRevisionLegacy = 0;
  SarRevisionIncreasedPower = 1;
  SarIncreasedPowerSupported = 0;

function ClassifyIntelBootloaderEvent(Parameters: PByte; Length: LongWord; out Result_: Byte): TIntelBootloaderEvent;
begin
  Result := IntelEventOther;
  Result_ := 0;
  if Length = 0 then
    Exit;
  if (Parameters[0] = IntelSubeventBootup) and (Length - 1 = IntelBootupLength) then
    Result := IntelEventBootup
  else if (Parameters[0] = IntelSubeventSecureSendResult) and (Length - 1 = IntelSecureSendResultLength) then
  begin
    Result_ := Parameters[1];
    Result := IntelEventSecureSendResult;
  end;
end;

function IntelIdFlags(Product: Word; out Flags: LongWord): Boolean;
begin
  Result := True;
  case Product of
    $0025, $0026, $0029, $0032, $0033, $0035, $0036, $0037, $0038, $0039, $0040, $0A2B, $0AAA:
      Flags := IntelUsbCombined;
    $07DC:
      Flags := IntelUsbCombined or IntelUsbNoWidebandSpeech or IntelUsbBrokenInitialCommandCredits or
        IntelUsbBrokenShutdownLed;
    $0A2A:
      Flags := IntelUsbCombined or IntelUsbNoWidebandSpeech or IntelUsbBrokenShutdownLed;
    $0AA7:
      Flags := IntelUsbCombined or IntelUsbBrokenShutdownLed;
  else
    Flags := 0;
    Result := False;
  end;
end;

function MatchUsbBluetooth(Vendor, Product: Word; DeviceClass, DeviceSubclass, DeviceProtocol, InterfaceClass,
  InterfaceSubclass, InterfaceProtocol: Byte; out Flags: LongWord): TUsbBluetoothMatch;
var
  DeviceIsBluetooth, InterfaceIsBluetooth: Boolean;
begin
  Flags := 0;
  { btusb_table: the RAM bootloader by its id, then the generic
    entries (the device's class, the interface's class). }
  if (Vendor = IntelVendorId) and (Product = $0A5A) then
  begin
    { Linux binds it as a raw device: no initialization, nothing of the
      stack; here it is left alone. }
    Flags := IntelUsbBoot or IntelUsbBrokenIsochronous;
    Exit(UsbBluetoothIgnored);
  end;
  DeviceIsBluetooth := (DeviceClass = $E0) and (DeviceSubclass = $01) and (DeviceProtocol = $01);
  InterfaceIsBluetooth := (InterfaceClass = $E0) and (InterfaceSubclass = $01) and (InterfaceProtocol = $01);
  if not DeviceIsBluetooth and not InterfaceIsBluetooth then
    Exit(UsbBluetoothNotMatched);
  { A generic match looks in the quirks table: the Intel ids first,
    then every other Intel device of the class is left alone. }
  if Vendor = IntelVendorId then
  begin
    if IntelIdFlags(Product, Flags) then
      Exit(UsbBluetoothIntel);
    { 8087:07DA is a CSR controller under Intel's id (btusb's CSR
      setup; driven here as it comes). }
    if Product = $07DA then
      Exit(UsbBluetoothGeneric);
    if InterfaceIsBluetooth then
      Exit(UsbBluetoothIgnored);
  end;
  Result := UsbBluetoothGeneric;
end;

function IsLegacyVersionAnswer(Reply: PByte; Length: LongWord): Boolean;
begin
  Result := (Length = 10) and (Reply[1] = $37);
end;

function IntelLegacyRoute(HardwareVariant: Byte): TIntelSetupRoute;
begin
  case HardwareVariant of
    $07, $08: Result := IntelRouteLegacyRom;
    $0B, $0C, $11..$14: Result := IntelRouteLegacyBootloader;
  else
    Result := IntelRouteUnsupported;
  end;
end;

function IntelTlvRoute(Platform, Variant: Byte): TIntelSetupRoute;
begin
  if Platform <> $37 then
    Exit(IntelRouteUnsupported);
  case Variant of
    $11..$14: Result := IntelRouteLegacyBootloader;
    $17, $18, $19, $1B, $1C, $1D, $1E, $1F, $22: Result := IntelRouteTlv;
  else
    Result := IntelRouteUnsupported;
  end;
end;

function IntelMicrosoftOpcode(Variant: Byte): Word;
begin
  case Variant of
    $11..$14, $17, $18, $19, $1B, $1C, $1D, $1E, $1F, $22: Result := OpMicrosoftExtension;
  else
    Result := 0;
  end;
end;

procedure WriteLongWord(var Parameters: array of Byte; Offset: Integer; Value: LongWord);
begin
  Parameters[Offset] := Byte(Value);
  Parameters[Offset + 1] := Byte(Value shr 8);
  Parameters[Offset + 2] := Byte(Value shr 16);
  Parameters[Offset + 3] := Byte(Value shr 24);
end;

procedure IntelBootResetParameters(BootAddress: LongWord; out Parameters: array of Byte);
begin
  { Reset type 0 (soft), patch enable 1, DDC reload 0, boot option 1
    (boot at the address). }
  Parameters[0] := $00;
  Parameters[1] := $01;
  Parameters[2] := $00;
  Parameters[3] := $01;
  WriteLongWord(Parameters, 4, BootAddress);
end;

procedure IntelBootloaderResetParameters(out Parameters: array of Byte);
begin
  Parameters[0] := $01;
  Parameters[1] := $01;
  Parameters[2] := $01;
  Parameters[3] := $00;
  WriteLongWord(Parameters, 4, 0);
end;

procedure IntelEventMask(Debug: Boolean; out Mask: array of Byte);
var
  Index: Integer;
begin
  for Index := 0 to 7 do
    Mask[Index] := 0;
  Mask[0] := $87;
  Mask[1] := $0C;
  if Debug then
    Mask[1] := Mask[1] or $62;
end;

procedure IntelDiagnosticsParameters(Enable: Boolean; out Parameters: array of Byte);
var
  Value: Byte;
begin
  if Enable then
    Value := $03
  else
    Value := $00;
  Parameters[0] := Value;
  Parameters[1] := Value;
  Parameters[2] := Value;
end;

function IntelDsbrApplies(CnviTop: LongWord; ImageType: Byte; OnUsb: Boolean): Boolean;
begin
  case CnviTop and $FFF of
    CnviBlazarI, CnviBlazarIw:
      Result := (ImageType = ImageIntermediateLoader) and (((CnviTop and $0F000000) shr 24) = $01);
    CnviGaP, CnviBlazarU:
      Result := (ImageType = ImageOperational) and OnUsb;
    CnviScP:
      Result := ImageType = ImageIntermediateLoader;
  else
    Result := False;
  end;
end;

procedure IntelDsbrParameters(Value: LongWord; out Parameters: array of Byte);
begin
  Parameters[0] := Value and 1;
  Parameters[1] := (Value shr 4) and $F;
end;

function IntelPpagApplies(CnvrTop: LongWord): Boolean;
begin
  case CnvrTop and $FFF of
    $504, $202, $201: Result := False;
  else
    Result := True;
  end;
end;

function IntelPpagCommand(Domain, Mode: QWord; out Parameters: array of Byte): Boolean;
var
  Flags: LongWord;
begin
  Result := False;
  WriteLongWord(Parameters, 0, 0);
  if LongWord(Domain) <> IntelBluetoothDomain then
    Exit;
  Flags := LongWord(Mode) and $03;
  if Flags = 0 then
    Exit;
  WriteLongWord(Parameters, 0, Flags);
  Result := True;
end;

function IntelSarKindOf(CnviTop, CnvrTop: LongWord): TIntelSarKind;
var
  Cnvi, Cnvr: LongWord;
begin
  Cnvi := CnviTop and $FFF;
  Cnvr := CnvrTop and $FFF;
  if (Cnvi < CnviBlazarI) and (Cnvr < CnvrFmP2) then
    Result := IntelSarLegacy
  else if (Cnvi = CnviGaP) or (Cnvr = CnvrFmP2) then
    Result := IntelSarMutual
  else
    Result := IntelSarNone;
end;

function IntelSarFromPackage(Revision: QWord; Values: PQWord; Count: Integer; out Sar: TIntelSar): Boolean;
var
  Cut: Byte;
begin
  ZeroMemory(@Sar, SizeOf(Sar));
  Result := False;
  { The revision as the u8 it is kept in. }
  Cut := Byte(Revision);
  if (Count = 0) or (Cut > SarRevisionIncreasedPower) then
    Exit;
  if (Cut = SarRevisionLegacy) and (Count = 8) then
  begin
    Sar.Revision := Cut;
    Sar.BiosEnabled := LongWord(Values[1]);
    Sar.BasicRate := Byte(Values[2]);
    Sar.Edr2 := Byte(Values[3]);
    Sar.Edr3 := Byte(Values[4]);
    Sar.Le := Byte(Values[5]);
    Sar.Le2M := Byte(Values[6]);
    Sar.LeLongRange := Byte(Values[7]);
  end
  else if (Cut = SarRevisionIncreasedPower) and (Count = 10) then
  begin
    Sar.Revision := Cut;
    Sar.BiosEnabled := LongWord(Values[1]);
    Sar.IncreasedPowerMode := LongWord(Values[2]);
    Sar.Chain2400A := Byte(Values[3]);
    Sar.BasicRate := Byte(Values[4]);
    Sar.Edr2 := Byte(Values[5]);
    Sar.Edr3 := Byte(Values[6]);
    Sar.Le := Byte(Values[7]);
    Sar.Le2M := Byte(Values[8]);
    Sar.LeLongRange := Byte(Values[9]);
  end
  else
    Exit;
  Result := Sar.BiosEnabled = 1;
end;

procedure AddDdc(var Commands: TIntelSarCommands; Id: Word; const Values: array of Byte);
var
  Command: ^TIntelSarCommand;
  Index: Integer;
begin
  Command := @Commands.Commands[Commands.Count];
  Inc(Commands.Count);
  Command^.Opcode := OpIntelWriteDdc;
  { DDC record: length (id and values), id, values. }
  Command^.Parameters[0] := 2 + Length(Values);
  Command^.Parameters[1] := Byte(Id);
  Command^.Parameters[2] := Byte(Id shr 8);
  for Index := 0 to High(Values) do
    Command^.Parameters[3 + Index] := Values[Index];
  Command^.Length := 3 + Length(Values);
end;

function Smallest(A, B, C: Byte): Byte;
begin
  Result := A;
  if B < Result then
    Result := B;
  if C < Result then
    Result := C;
end;

procedure IntelSarCommands(Kind: TIntelSarKind; const Sar: TIntelSar; out Commands: TIntelSarCommands);
var
  Increased: Boolean;
  Le: Byte;
begin
  ZeroMemory(@Commands, SizeOf(Commands));
  { Power values in 1/8 dBm steps become dBm for legacy SAR. }
  Le := Smallest(Sar.Le, Sar.LeLongRange, Sar.Le2M) shr 3;
  case Kind of
    IntelSarLegacy:
      begin
        AddDdc(Commands, $0131, [Sar.BasicRate shr 3]);
        AddDdc(Commands, $0132, [Sar.BasicRate shr 3]);
        AddDdc(Commands, $0133, [Le]);
        AddDdc(Commands, $0137, [Sar.BasicRate shr 3, Sar.Edr2 shr 3, Sar.Edr3 shr 3]);
        AddDdc(Commands, $0138, [Sar.BasicRate shr 3, Sar.Edr2 shr 3, Sar.Edr3 shr 3]);
        AddDdc(Commands, $013B, [Sar.BasicRate shr 3, Sar.Edr2 shr 3, Sar.Edr3 shr 3]);
        AddDdc(Commands, $013C, [Sar.BasicRate shr 3, Sar.Edr2 shr 3, Sar.Edr3 shr 3]);
      end;
    IntelSarMutual:
      begin
        Increased := (Sar.Revision = SarRevisionIncreasedPower) and
          (Sar.IncreasedPowerMode = SarIncreasedPowerSupported);
        AddDdc(Commands, $019E, [Ord(Increased)]);
        if Increased then
          AddDdc(Commands, $019F, [Sar.Chain2400A]);
        AddDdc(Commands, $01A0, [Sar.BasicRate]);
        AddDdc(Commands, $01A1, [Sar.Edr2]);
        AddDdc(Commands, $01A2, [Sar.Edr3]);
        AddDdc(Commands, $01A3, [Le]);
        Commands.Commands[Commands.Count].Opcode := OpIntelSarEnable;
        Commands.Commands[Commands.Count].Length := 1;
        Commands.Commands[Commands.Count].Parameters[0] := 1;
        Inc(Commands.Count);
      end;
  end;
end;

procedure IntelDsmResetPayload(CnviTop: LongWord; out Payload: array of Byte; out WantsDelay: Boolean);
begin
  Payload[0] := $01;
  Payload[1] := $00;
  Payload[3] := $00;
  if (CnviTop and $FFF) = CnviGaP then
  begin
    Payload[2] := 1;
    WantsDelay := False;
  end
  else
  begin
    Payload[2] := 0;
    WantsDelay := True;
  end;
end;

end.
