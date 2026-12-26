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
  Bringing an Intel controller up, step by step as Linux's btintel does
  it for USB (btintel_setup_combined; observed behaviour, none of its
  code). The controller starts in its bootloader and its firmware is
  downloaded every time it gets power.

    1. HCI Reset first if the device has the broken initial command
       credits or the shutdown LED quirk; then Intel Read Version
       (FC05h, parameter FFh). Ten bytes with platform 37h is the
       legacy record (hardware variants 0Bh, 0Ch, 11h-14h: the legacy
       bootloader); anything else is TLV, whose platform must be 37h:
       variants 11h-14h read the legacy record again (FC05h without
       parameter) and take the legacy bootloader, 17h-22h the TLV one.
    2. TLV: the DSM reset method is told to the platform (_DSM), then
       the firmware is prepared: an operational image needs nothing
       (only its address checked); the bootloader with its file's build
       equal to the one it gave has it loaded already; else the file
       (intel/ibt-<cnvi>-<cnvr>.sfi, IntelBluetooth.Version) goes in
       Secure Send (IntelBluetooth.Download) and Intel Reset boots it.
       Read Version again; DSBR where the CNVi wants it; an
       intermediate loader is followed by the real firmware the same
       way. Then the device configuration (.ddc in Intel Write DDC,
       FC8Bh), the offload use cases (FC86h), SAR (BRDS) and PPAG from
       ACPI, Read Version once more, and the vendor event mask (FC52h).
       An operational image only gets the event mask. Then the
       firmware sequencer's status (FCB3h), for the log.
    3. Legacy: Read Boot Params in the bootloader, the same download
       and boot, the .ddc, Read Version, the event mask.

  Recovery: a failed download or boot sends the controller back to its
  bootloader (Intel Reset 01 01 01 00) and the setup fails; the next
  setup starts over. A command that times out (2 s) makes the transport
  reset the controller: ACPI's _PRR/_RST if the DSM reset method was
  set, otherwise a reset of the USB device (then the whole setup runs
  again).

  Closing the controller (turning Bluetooth off) sends HCI Reset, and
  Intel SW RF Kill (FC3Fh) on the devices with the LED quirk; a hardware
  error sends HCI Reset and reads the exception info (FC22h).

  The log tells each step:

    [bluetooth] Intel TyP (AX210): bootloader, CNVi 00400410 CNVr 00400410, variant 17, firmware intel/ibt-0041-0041.sfi
    [bluetooth] firmware file: boot address 100800h, firmware version 75-39.26
    [bluetooth] Waiting for firmware download to complete
    [bluetooth] Firmware loaded in 1630 ms
    [bluetooth] Waiting for device to boot
    [bluetooth] Device booted in 120 ms
    [bluetooth] Found Intel DDC parameters: intel/ibt-0041-0041.ddc (14 records)
}
unit IntelBluetooth.Setup;

{$mode objfpc}
{$pointermath on}

interface

uses
  Drivers.UsbCore,
  Bluetooth.Controller;

{ Makes the controller's setup Intel's: Flags are btusb's for the
  device (IntelBluetooth.Rules), Usb finds its ACPI node. }
procedure UseIntelSetup(Controller: PBluetoothController; Flags: LongWord; Usb: PUsbDevice);
{ hdev->reset's ACPI part: True if the platform reset the controller
  (then nothing else is done). }
function ResetIntelThroughAcpi(Controller: PBluetoothController): Boolean;

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  Kernel.Events,
  Bluetooth.Definitions,
  IntelBluetooth.Version,
  IntelBluetooth.Rules,
  IntelBluetooth.Download,
  IntelBluetooth.SecureSend,
  IntelBluetooth.Platform,
  Debug.Output;

type
  PIntelContext = ^TIntelContext;
  TIntelContext = record
    Setup: TIntelSetup;
    Usb: PUsbDevice;
    { Flags of the device that last until a TLV setup clears them. }
    BrokenInitialCredits: Boolean;
    BrokenShutdownLed: Boolean;
    NoWidebandSpeech: Boolean;
    AcpiLooked: Boolean;
  end;

function ContextOf(Controller: PBluetoothController): PIntelContext;
begin
  Result := PIntelContext(Controller^.VendorState);
end;

procedure HandleIntelEvent(Controller: PBluetoothController; Parameters: PByte; Length: LongWord);
var
  Context: PIntelContext;
begin
  Context := ContextOf(Controller);
  if Context <> nil then
    HandleIntelBootloaderEvent(@Context^.Setup, Parameters, Length);
end;

procedure WriteLine(Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('bluetooth');
  DebugWriteLine(Text);
  DebugEndMessage;
end;

function Fail(Controller: PBluetoothController; Text: PChar): Boolean;
begin
  SetControllerText(Controller^.Message, Text);
  DebugBeginMessage;
  DebugWriteTag('bluetooth');
  DebugWrite('Intel setup failed: ');
  DebugWriteLine(Text);
  DebugEndMessage;
  Result := False;
end;

procedure WriteTlvVersion(const Version: TIntelTlvVersion; Name: PChar);
var
  Variant: Byte;
begin
  Variant := IntelHardwareVariant(Version.CnviBt);
  DebugBeginMessage;
  DebugWriteTag('bluetooth');
  DebugWrite('Intel ');
  DebugWrite(IntelVariantName(Variant));
  case Version.ImageType of
    IntelImageBootloader: DebugWrite(': bootloader');
    IntelImageIntermediateLoader: DebugWrite(': intermediate loader');
    IntelImageOperational: DebugWrite(': firmware running');
  else
    DebugWrite(': image ');
    DebugWriteHex(Version.ImageType, 2);
  end;
  DebugWrite(', CNVi ');
  DebugWriteHex(Version.CnviTop, 8);
  DebugWrite(' CNVr ');
  DebugWriteHex(Version.CnvrTop, 8);
  DebugWrite(', variant ');
  DebugWriteHex(Variant, 2);
  if Version.ImageType = IntelImageOperational then
  begin
    DebugWrite(', build ');
    DebugWriteDecimal(Version.BuildNumber);
    DebugWrite(' (');
    DebugWriteHex(Version.Timestamp, 4);
    DebugWrite(')');
  end;
  if Name <> nil then
  begin
    DebugWrite(', firmware ');
    DebugWrite(Name);
  end;
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure WriteLegacyVersion(const Version: TIntelLegacyVersion);
begin
  DebugBeginMessage;
  DebugWriteTag('bluetooth');
  DebugWrite('Intel ');
  DebugWrite(IntelVariantName(Version.HardwareVariant));
  DebugWrite(': platform ');
  DebugWriteDecimal(Version.HardwarePlatform);
  DebugWrite(' variant ');
  DebugWriteDecimal(Version.HardwareVariant);
  DebugWrite(' revision ');
  DebugWriteDecimal(Version.HardwareRevision);
  if Version.FirmwareVariant = IntelLegacyFirmwareBootloader then
    DebugWriteLine(', bootloader')
  else
  begin
    DebugWrite(', firmware build ');
    DebugWriteDecimal(Version.BuildNumber);
    DebugWrite(' week ');
    DebugWriteDecimal(Version.BuildWeek);
    DebugWrite(' ');
    DebugWriteDecimal(2000 + Version.BuildYear);
    DebugWriteLine('');
  end;
  DebugEndMessage;
end;

{ btintel_check_bdaddr: Intel's default address means none is set. }
procedure CheckAddress(Controller: PBluetoothController);
const
  IntelDefault: array[0..5] of Byte = ($00, $8B, $9E, $19, $03, $00);
var
  Reply: array[0..15] of Byte;
  ReplyLength: LongWord;
begin
  if not IntelCommand(Controller, OpReadBdAddr, nil, 0, @Reply[0], SizeOf(Reply), ReplyLength, IntelInitTimeout) or
     (ReplyLength <> 7) then
    Exit;
  if MemoryIsEqual(@Reply[1], @IntelDefault[0], 6) then
  begin
    WriteLine('Found Intel default device address');
    Controller^.Quirks := Controller^.Quirks or BluetoothQuirkInvalidAddress;
  end;
end;

function AddressIsZero(const Address: array of Byte): Boolean;
var
  Index: Integer;
begin
  Result := True;
  for Index := 0 to 5 do
    if Address[Index] <> 0 then
      Exit(False);
end;

{ The device configuration: each record (length, id, value) in one
  Intel Write DDC, until one fails. A missing file is not an error. }
procedure LoadDeviceConfiguration(Controller: PBluetoothController; Context: PIntelContext);
var
  Data: PByte;
  Size: QWord;
  Offset, RecordLength, Count: LongWord;
  Reply: array[0..7] of Byte;
  ReplyLength: LongWord;
begin
  Data := LoadIntelFile(Controller, @Context^.Setup, Size);
  if Data = nil then
  begin
    DebugBeginMessage;
    DebugWriteTag('bluetooth');
    DebugWrite('Failed to load Intel DDC file ');
    DebugWriteLine(@Context^.Setup.FileName[0]);
    DebugEndMessage;
    Exit;
  end;
  Offset := 0;
  Count := 0;
  while Offset < Size do
  begin
    RecordLength := LongWord(Data[Offset]) + 1;
    { Linux reads on past the end of a cut short file; here it stops. }
    if Offset + RecordLength > Size then
      Break;
    if not IntelCommand(Controller, OpIntelWriteDdc, Data + Offset, RecordLength, @Reply[0], SizeOf(Reply),
      ReplyLength, IntelInitTimeout) then
    begin
      WriteLine('Failed to send Intel_Write_DDC');
      Break;
    end;
    Inc(Count);
    Inc(Offset, RecordLength);
  end;
  FreeKernelMemory(Data);
  DebugBeginMessage;
  DebugWriteTag('bluetooth');
  DebugWrite('Found Intel DDC parameters: ');
  DebugWrite(@Context^.Setup.FileName[0]);
  DebugWrite(' (');
  DebugWriteDecimal(Count);
  DebugWriteLine(' records)');
  DebugEndMessage;
end;

procedure SetEventMask(Controller: PBluetoothController);
var
  Mask: array[0..7] of Byte;
  Reply: array[0..7] of Byte;
  ReplyLength: LongWord;
begin
  IntelEventMask(False, Mask);
  if not IntelCommand(Controller, OpIntelSetEventMask, @Mask[0], 8, @Reply[0], SizeOf(Reply), ReplyLength,
    IntelCommandTimeout) then
    WriteLine('Setting Intel event mask failed');
end;

procedure ConfigureOffload(Controller: PBluetoothController);
var
  Reply: array[0..15] of Byte;
  ReplyLength: LongWord;
begin
  if not IntelCommand(Controller, OpIntelReadOffloadUseCases, nil, 0, @Reply[0], SizeOf(Reply), ReplyLength,
    IntelInitTimeout) or (ReplyLength < 9) then
    WriteLine('Reading offload use cases failed')
  else if (Reply[1] and $03) <> 0 then
    WriteLine('offload: the controller has codec offload use cases');
end;

function FindAcpiNode(Context: PIntelContext): Pointer;
begin
  if not Context^.AcpiLooked then
  begin
    Context^.AcpiLooked := True;
    Context^.Setup.AcpiNode := FindBluetoothAcpiNode(Context^.Usb);
    DebugBeginMessage;
    DebugWriteTag('bluetooth');
    if Context^.Setup.AcpiNode <> nil then
      DebugWriteLine('the USB port has an ACPI node')
    else
      DebugWriteLine('No support for bluetooth device in ACPI firmware');
    DebugEndMessage;
  end;
  Result := Context^.Setup.AcpiNode;
end;

procedure SetSar(Controller: PBluetoothController; Context: PIntelContext; const Version: TIntelTlvVersion);
var
  Brds: TIntelBrds;
  Sar: TIntelSar;
  Kind: TIntelSarKind;
  Commands: TIntelSarCommands;
  Index: Integer;
  Reply: array[0..7] of Byte;
  ReplyLength: LongWord;
begin
  if not ReadIntelBrds(FindAcpiNode(Context), Brds) then
    Exit;
  if not IntelSarFromPackage(Brds.Revision, @Brds.Values[0], Brds.Count, Sar) then
    Exit;
  Kind := IntelSarKindOf(Version.CnviTop, Version.CnvrTop);
  if Kind = IntelSarNone then
    Exit;
  IntelSarCommands(Kind, Sar, Commands);
  for Index := 0 to Commands.Count - 1 do
    if not IntelCommand(Controller, Commands.Commands[Index].Opcode, @Commands.Commands[Index].Parameters[0],
      Commands.Commands[Index].Length, @Reply[0], SizeOf(Reply), ReplyLength, IntelCommandTimeout) then
    begin
      WriteLine('Failed to send sar ddc');
      Exit;
    end;
  WriteLine('SAR limits from BRDS set');
end;

procedure SetPpag(Controller: PBluetoothController; Context: PIntelContext; const Version: TIntelTlvVersion);
var
  Domain, Mode: QWord;
  Parameters: array[0..3] of Byte;
  Reply: array[0..7] of Byte;
  ReplyLength: LongWord;
begin
  if not IntelPpagApplies(Version.CnvrTop) then
    Exit;
  if not ReadIntelPpag(FindAcpiNode(Context), Domain, Mode) then
    Exit;
  if not IntelPpagCommand(Domain, Mode, Parameters) then
    Exit;
  if not IntelCommand(Controller, OpIntelPpag, @Parameters[0], 4, @Reply[0], SizeOf(Reply), ReplyLength,
    IntelCommandTimeout) then
    WriteLine('Failed to send PPAG Enable')
  else
  begin
    DebugBeginMessage;
    DebugWriteTag('bluetooth');
    DebugWrite('PPAG-BT: Enabled (Mode ');
    DebugWriteDecimal(Parameters[0]);
    DebugWriteLine(')');
    DebugEndMessage;
  end;
end;

{ btintel_set_dsm_reset_method. }
procedure SetDsmResetMethod(Context: PIntelContext; const Version: TIntelTlvVersion);
var
  Node: Pointer;
  Payload: array[0..3] of Byte;
  WantsDelay: Boolean;
begin
  Node := FindAcpiNode(Context);
  if Node = nil then
    Exit;
  if not HasResetResource(Node) then
  begin
    WriteLine('No support for _PRR ACPI method');
    Exit;
  end;
  IntelDsmResetPayload(Version.CnviTop, Payload, WantsDelay);
  if WantsDelay then
  begin
    if not CheckIntelDsm(Node, QWord(1) shl IntelDsmFunctionWdisable2Delay) then
    begin
      WriteLine('No dsm support to set reset delay');
      Exit;
    end;
    if not CallIntelDsmInteger(Node, IntelDsmFunctionWdisable2Delay, IntelDsmWdisable2DelayMilliseconds) then
    begin
      WriteLine('Failed to call dsm to set reset delay');
      Exit;
    end;
  end;
  DebugBeginMessage;
  DebugWriteTag('bluetooth');
  DebugWrite('DSM reset method type: ');
  DebugWriteHex(Payload[2], 2);
  DebugWriteLine('');
  DebugEndMessage;
  { Linux checks the function number itself as the mask (bits 0 and 1). }
  if not CheckIntelDsm(Node, IntelDsmFunctionResetMethod) then
  begin
    WriteLine('No support for dsm to set reset method');
    Exit;
  end;
  if not CallIntelDsmBuffer(Node, IntelDsmFunctionResetMethod, @Payload[0], 4) then
  begin
    WriteLine('Failed to call dsm to set reset method');
    Exit;
  end;
  Context^.Setup.AcpiResetMethod := True;
end;

function ResetIntelThroughAcpi(Controller: PBluetoothController): Boolean;
var
  Context: PIntelContext;
begin
  Result := False;
  Context := ContextOf(Controller);
  if (Context = nil) or not Context^.Setup.AcpiResetMethod then
    Exit;
  if Context^.Setup.AcpiResetActive then
  begin
    WriteLine('acpi: last reset failed ? Not resetting again');
    Exit(True);
  end;
  Context^.Setup.AcpiResetActive := True;
  WriteLine('Initiating acpi reset method');
  Result := RunResetResource(Context^.Setup.AcpiNode);
end;

{ btintel_read_version_tlv: the answer is parsed but a parse error is
  not one of the command. }
function ReadTlvVersion(Controller: PBluetoothController; out Version: TIntelTlvVersion): Boolean;
var
  Reply: array[0..511] of Byte;
  ReplyLength: LongWord;
  Parameter: Byte;
begin
  Parameter := $FF;
  Result := IntelCommand(Controller, OpIntelReadVersion, @Parameter, 1, @Reply[0], SizeOf(Reply), ReplyLength,
    IntelCommandTimeout);
  if not Result then
  begin
    ZeroMemory(@Version, SizeOf(Version));
    WriteLine('Reading Intel version information failed');
    Exit;
  end;
  ParseIntelTlvVersion(@Reply[0], ReplyLength, Version);
end;

function TlvDownloadFacts(const Version: TIntelTlvVersion): TIntelDownloadFacts;
begin
  ZeroMemory(@Result, SizeOf(Result));
  Result.Kind := IntelDownloadTlv;
  Result.HardwareVariant := IntelHardwareVariant(Version.CnviBt);
  Result.SecureBootEngine := Version.SecureBootEngine;
  Result.CompareBuild := True;
  Result.BuildNumber := Version.MinimumBuildNumber;
  Result.BuildWeek := Version.MinimumBuildWeek;
  Result.BuildYear := Version.MinimumBuildYear;
  Result.IsOperational := Version.ImageType = IntelImageOperational;
end;

{ btintel_prepare_fw_download_tlv: True if the setup may go on. }
function PrepareTlvDownload(Controller: PBluetoothController; Context: PIntelContext;
  const Version: TIntelTlvVersion; var BootAddress: LongWord): Boolean;
var
  Setup: PIntelSetup;
  Data: PByte;
  Size: QWord;
begin
  Result := False;
  Setup := @Context^.Setup;
  if Version.ImageType = IntelImageOperational then
  begin
    SetIntelBootloader(Controller, Setup, False);
    CheckAddress(Controller);
  end
  else if AddressIsZero(Version.OtpAddress) then
  begin
    WriteLine('No device address configured');
    Controller^.Quirks := Controller^.Quirks or BluetoothQuirkInvalidAddress;
  end;
  if (Version.ImageType = IntelImageOperational) and (IntelHardwareVariant(Version.CnviBt) >= $1E) then
    IntelTlvLoaderName(Version, 'sfi', Setup^.FileName)
  else
    IntelTlvFirmwareName(Version, 'sfi', Setup^.FileName);
  WriteTlvVersion(Version, @Setup^.FileName[0]);
  SetControllerText(Controller^.Firmware, @Setup^.FileName[0]);
  SetSetupMessage(Controller, 'loading the firmware');
  Data := LoadIntelFile(Controller, Setup, Size);
  if Data = nil then
  begin
    if not Setup^.Bootloader then
    begin
      Setup^.FirmwareLoaded := True;
      Exit(True);
    end;
    Exit(Fail(Controller, 'the firmware file is not in /lib/firmware'));
  end;
  DebugBeginMessage;
  DebugWriteTag('bluetooth');
  DebugWrite('Found device firmware: ');
  DebugWriteLine(@Setup^.FileName[0]);
  DebugEndMessage;
  if Size < IntelRsaHeaderLength then
  begin
    FreeKernelMemory(Data);
    Exit(Fail(Controller, 'Invalid size of firmware file'));
  end;
  Result := DownloadIntelFirmware(Controller, Setup, Data, Size, TlvDownloadFacts(Version), BootAddress);
  FreeKernelMemory(Data);
  if not Result then
    Fail(Controller, 'the firmware could not be loaded');
end;

procedure SetDsbr(Controller: PBluetoothController; const Version: TIntelTlvVersion; out Ok: Boolean);
var
  Parameters: array[0..1] of Byte;
  Reply: array[0..7] of Byte;
  ReplyLength: LongWord;
begin
  Ok := True;
  if not IntelDsbrApplies(Version.CnviTop, Version.ImageType, True) then
    Exit;
  { Linux reads a UEFI variable for the value but never fills it in. }
  IntelDsbrParameters(0, Parameters);
  DebugBeginMessage;
  DebugWriteTag('bluetooth');
  DebugWrite('dsbr: enable: ');
  DebugWriteHex(Parameters[0], 2);
  DebugWrite(' value: ');
  DebugWriteHex(Parameters[1], 2);
  DebugWriteLine('');
  DebugEndMessage;
  Ok := IntelCommand(Controller, OpIntelDsbr, @Parameters[0], 2, @Reply[0], SizeOf(Reply), ReplyLength,
    IntelCommandTimeout);
  if not Ok then
    WriteLine('Failed to send dsbr command');
end;

procedure WriteFseq(Controller: PBluetoothController);
var
  Reply: array[0..127] of Byte;
  ReplyLength: LongWord;
begin
  if not IntelCommand(Controller, OpIntelReadFseq, nil, 0, @Reply[0], SizeOf(Reply), ReplyLength,
    IntelCommandTimeout) or (ReplyLength < 66) then
    Exit;
  DebugBeginMessage;
  DebugWriteTag('bluetooth');
  DebugWrite('Fseq status: ');
  DebugWriteHex(Reply[1], 2);
  if Reply[1] = 0 then
  begin
    DebugWrite(', executed ');
    DebugWriteDecimal(Reply[14]);
    DebugWrite('.');
    DebugWriteDecimal(Reply[15]);
    DebugWrite('.');
    DebugWriteDecimal(Reply[16]);
    DebugWrite('.');
    DebugWriteDecimal(Reply[17]);
    DebugWrite(', BT top ');
    DebugWriteDecimal(Reply[18]);
    DebugWrite('.');
    DebugWriteDecimal(Reply[19]);
    DebugWrite('.');
    DebugWriteDecimal(Reply[20]);
    DebugWrite('.');
    DebugWriteDecimal(Reply[21]);
  end;
  DebugWriteLine('');
  DebugEndMessage;
end;

{ btintel_bootloader_setup_tlv. }
function SetUpTlvBootloader(Controller: PBluetoothController; Context: PIntelContext;
  var Version: TIntelTlvVersion): Boolean;
var
  Setup: PIntelSetup;
  BootAddress: LongWord;
  Current: TIntelTlvVersion;
  Ok: Boolean;
begin
  Result := False;
  Setup := @Context^.Setup;
  BootAddress := 0;
  { Every flag cleared (the device's quirk flags too), then bootloader. }
  Setup^.Downloading := False;
  Setup^.FirmwareLoaded := False;
  Setup^.FirmwareFailed := False;
  Setup^.Booting := False;
  Setup^.AcpiResetActive := False;
  Context^.BrokenInitialCredits := False;
  Context^.BrokenShutdownLed := False;
  Context^.NoWidebandSpeech := False;
  SetIntelBootloader(Controller, Setup, True);
  if not PrepareTlvDownload(Controller, Context, Version, BootAddress) then
    Exit;
  if Version.ImageType <> IntelImageOperational then
  begin
    if not BootIntelFirmware(Controller, Setup, BootAddress) then
      Exit(Fail(Controller, 'the firmware did not boot'));
    if not ReadTlvVersion(Controller, Version) then
      Exit(Fail(Controller, 'the firmware did not answer Read Version'));
    SetDsbr(Controller, Version, Ok);
    if not Ok then
      Exit(Fail(Controller, 'DSBR failed'));
    if Version.ImageType = IntelImageIntermediateLoader then
    begin
      if not PrepareTlvDownload(Controller, Context, Version, BootAddress) then
        Exit;
      if not BootIntelFirmware(Controller, Setup, BootAddress) then
        Exit(Fail(Controller, 'the firmware did not boot'));
    end;
    SetIntelBootloader(Controller, Setup, False);
    SetSetupMessage(Controller, 'configuring the firmware');
    IntelTlvFirmwareName(Version, 'ddc', Setup^.FileName);
    LoadDeviceConfiguration(Controller, Context);
    ConfigureOffload(Controller);
    SetSar(Controller, Context, Version);
    SetPpag(Controller, Context, Version);
    if not ReadTlvVersion(Controller, Current) then
      Exit(Fail(Controller, 'the firmware did not answer Read Version'));
    WriteTlvVersion(Current, nil);
  end;
  SetEventMask(Controller);
  Result := True;
end;

{ btintel_bootloader_setup (legacy bootloaders, and 11h-14h). }
function SetUpLegacyBootloader(Controller: PBluetoothController; Context: PIntelContext;
  const Version: TIntelLegacyVersion): Boolean;
var
  Setup: PIntelSetup;
  Boot: TIntelBootParameters;
  Params: array[0..63] of Byte;
  ParamsLength: LongWord;
  BootAddress: LongWord;
  Data: PByte;
  Size: QWord;
  Facts: TIntelDownloadFacts;
  Current: TIntelLegacyVersion;
  Reply: array[0..63] of Byte;
  ReplyLength: LongWord;
  Named: Boolean;
begin
  Result := False;
  Setup := @Context^.Setup;
  BootAddress := 0;
  ZeroMemory(@Boot, SizeOf(Boot));
  SetIntelBootloader(Controller, Setup, True);
  { btintel_download_fw. }
  if Version.FirmwareVariant = IntelLegacyFirmwareOperational then
  begin
    SetIntelBootloader(Controller, Setup, False);
    CheckAddress(Controller);
    if (Version.HardwareVariant = $0B) or (Version.HardwareVariant = $0C) then
    begin
      SetEventMask(Controller);
      Exit(True);
    end;
  end
  else
  begin
    if not IntelCommand(Controller, OpIntelReadBootParams, nil, 0, @Params[0], SizeOf(Params), ParamsLength,
      IntelInitTimeout) or not ParseIntelBootParameters(@Params[0], ParamsLength, Boot) then
      Exit(Fail(Controller, 'Reading Intel boot parameters failed'));
    if Boot.LimitedCce <> 0 then
      Exit(Fail(Controller, 'Unsupported Intel firmware loading method'));
    if AddressIsZero(Boot.OtpAddress) then
    begin
      WriteLine('No device address configured');
      Controller^.Quirks := Controller^.Quirks or BluetoothQuirkInvalidAddress;
    end;
  end;
  Named := IntelLegacyFirmwareName(Version, Boot.DeviceRevision, 'sfi', Setup^.FileName);
  Data := nil;
  Size := 0;
  if Named then
  begin
    SetControllerText(Controller^.Firmware, @Setup^.FileName[0]);
    SetSetupMessage(Controller, 'loading the firmware');
    Data := LoadIntelFile(Controller, Setup, Size);
  end;
  if Data = nil then
  begin
    if not Setup^.Bootloader then
      Setup^.FirmwareLoaded := True
    else if not Named then
      Exit(Fail(Controller, 'Unsupported Intel firmware naming'))
    else
      Exit(Fail(Controller, 'the firmware file is not in /lib/firmware'));
  end
  else
  begin
    if Size < IntelRsaHeaderLength then
    begin
      FreeKernelMemory(Data);
      Exit(Fail(Controller, 'Invalid size of firmware file'));
    end;
    ZeroMemory(@Facts, SizeOf(Facts));
    Facts.Kind := IntelDownloadLegacy;
    Facts.HardwareVariant := Version.HardwareVariant;
    { SfP and WsP skip the build check. }
    Facts.CompareBuild := (Version.HardwareVariant <> $0B) and (Version.HardwareVariant <> $0C);
    Facts.BuildNumber := Version.BuildNumber;
    Facts.BuildWeek := Version.BuildWeek;
    Facts.BuildYear := Version.BuildYear;
    Facts.IsOperational := Version.FirmwareVariant = IntelLegacyFirmwareOperational;
    Result := DownloadIntelFirmware(Controller, Setup, Data, Size, Facts, BootAddress);
    FreeKernelMemory(Data);
    if not Result then
      Exit(Fail(Controller, 'the firmware could not be loaded'));
    Result := False;
  end;
  if Version.FirmwareVariant <> IntelLegacyFirmwareOperational then
  begin
    if not BootIntelFirmware(Controller, Setup, BootAddress) then
      Exit(Fail(Controller, 'the firmware did not boot'));
    SetIntelBootloader(Controller, Setup, False);
    SetSetupMessage(Controller, 'configuring the firmware');
    if IntelLegacyFirmwareName(Version, Boot.DeviceRevision, 'ddc', Setup^.FileName) then
      LoadDeviceConfiguration(Controller, Context)
    else
      WriteLine('Unsupported Intel firmware naming');
    if not IntelCommand(Controller, OpIntelReadVersion, nil, 0, @Reply[0], SizeOf(Reply), ReplyLength,
      IntelCommandTimeout) or not ParseLegacyIntelVersion(@Reply[0], ReplyLength, Current) then
      Exit(Fail(Controller, 'Reading Intel version information failed'));
    WriteLegacyVersion(Current);
  end;
  SetEventMask(Controller);
  Result := True;
end;

function SetUpIntelController(Controller: PBluetoothController): Boolean;
var
  Context: PIntelContext;
  Reply: array[0..511] of Byte;
  ReplyLength: LongWord;
  Parameter: Byte;
  Legacy: TIntelLegacyVersion;
  Version: TIntelTlvVersion;
  Variant: Byte;
begin
  Context := ContextOf(Controller);
  { What btusb's probe sets, again: a reset or a wake is a new probe. }
  Context^.BrokenInitialCredits := (Context^.Setup.UsbFlags and IntelUsbBrokenInitialCommandCredits) <> 0;
  Context^.BrokenShutdownLed := (Context^.Setup.UsbFlags and IntelUsbBrokenShutdownLed) <> 0;
  Context^.NoWidebandSpeech := (Context^.Setup.UsbFlags and IntelUsbNoWidebandSpeech) <> 0;
  Context^.Setup.Bootloader := False;
  Context^.Setup.AcpiResetMethod := False;
  Context^.Setup.AcpiResetActive := False;
  Controller^.Quirks := 0;
  Controller^.MicrosoftOpcode := 0;
  if Assigned(Controller^.Transport.SetBootloaderMode) then
    Controller^.Transport.SetBootloaderMode(Controller^.Transport.Context, False);
  if Context^.BrokenInitialCredits or Context^.BrokenShutdownLed then
    if not IntelCommand(Controller, OpReset, nil, 0, @Reply[0], SizeOf(Reply), ReplyLength, IntelInitTimeout) then
      Exit(Fail(Controller, 'sending initial HCI reset failed'));
  Parameter := $FF;
  if RunControllerCommand(Controller, OpIntelReadVersion, @Parameter, 1, @Reply[0], SizeOf(Reply), ReplyLength,
    IntelCommandTimeout) <> HciSuccess then
    Exit(Fail(Controller, 'Intel Read Version command failed'));
  Controller^.Quirks := Controller^.Quirks or BluetoothQuirkStrictDuplicateFilter or
    BluetoothQuirkSimultaneousDiscovery or BluetoothQuirkNonPersistentDiagnostics;
  if IsLegacyVersionAnswer(@Reply[0], ReplyLength) then
  begin
    if not ParseLegacyIntelVersion(@Reply[0], ReplyLength, Legacy) then
      Exit(Fail(Controller, 'Intel Read Version gave an answer that does not parse'));
    WriteLegacyVersion(Legacy);
    case IntelLegacyRoute(Legacy.HardwareVariant) of
      IntelRouteLegacyBootloader:
        begin
          Controller^.Quirks := Controller^.Quirks or BluetoothQuirkWidebandSpeech or BluetoothQuirkBrokenLeCoded;
          Controller^.MicrosoftOpcode := IntelMicrosoftOpcode(Legacy.HardwareVariant);
          Exit(SetUpLegacyBootloader(Controller, Context, Legacy));
        end;
      IntelRouteLegacyRom:
        Exit(Fail(Controller, 'Intel ROM controllers (Wilkins and Stone Peak) are not supported'));
    else
      Exit(Fail(Controller, 'Unsupported Intel hw variant'));
    end;
  end;
  if not ParseIntelTlvVersion(@Reply[0], ReplyLength, Version) then
    Exit(Fail(Controller, 'Failed to parse TLV version information'));
  Variant := IntelHardwareVariant(Version.CnviBt);
  case IntelTlvRoute(IntelHardwarePlatform(Version.CnviBt), Variant) of
    IntelRouteLegacyBootloader:
      begin
        if not IntelCommand(Controller, OpIntelReadVersion, nil, 0, @Reply[0], SizeOf(Reply), ReplyLength,
          IntelCommandTimeout) or (ReplyLength <> 10) or not ParseLegacyIntelVersion(@Reply[0], ReplyLength,
          Legacy) then
          Exit(Fail(Controller, 'Intel version event size mismatch'));
        Controller^.Quirks := Controller^.Quirks or BluetoothQuirkWidebandSpeech or BluetoothQuirkBrokenLeCoded;
        Controller^.MicrosoftOpcode := IntelMicrosoftOpcode(Legacy.HardwareVariant);
        Result := SetUpLegacyBootloader(Controller, Context, Legacy);
      end;
    IntelRouteTlv:
      begin
        Controller^.Quirks := Controller^.Quirks or BluetoothQuirkWidebandSpeech;
        Controller^.MicrosoftOpcode := IntelMicrosoftOpcode(Variant);
        SetDsmResetMethod(Context, Version);
        Result := SetUpTlvBootloader(Controller, Context, Version);
        if Result then
          WriteFseq(Controller);
      end;
  else
    if IntelHardwarePlatform(Version.CnviBt) <> $37 then
      Result := Fail(Controller, 'Unsupported Intel hardware platform')
    else
      Result := Fail(Controller, 'Unsupported Intel hardware variant');
  end;
end;

{ btintel_shutdown_combined. }
function ShutDownIntelController(Controller: PBluetoothController): Boolean;
var
  Context: PIntelContext;
  Reply: array[0..15] of Byte;
  ReplyLength: LongWord;
begin
  Context := ContextOf(Controller);
  if not IntelCommand(Controller, OpReset, nil, 0, @Reply[0], SizeOf(Reply), ReplyLength, IntelInitTimeout) then
  begin
    WriteLine('HCI reset during shutdown failed');
    Exit(False);
  end;
  if (Context <> nil) and Context^.BrokenShutdownLed then
    if not IntelCommand(Controller, OpIntelSwRfkill, nil, 0, @Reply[0], SizeOf(Reply), ReplyLength,
      IntelInitTimeout) then
    begin
      WriteLine('turning off Intel device LED failed');
      Exit(False);
    end;
  Result := True;
end;

{ btintel_hw_error. }
procedure HandleIntelHardwareError(Controller: PBluetoothController; Code: Byte);
var
  Reply: array[0..31] of Byte;
  ReplyLength: LongWord;
  Kind: Byte;
  Text: array[0..12] of Char;
  Index: Integer;
begin
  DebugBeginMessage;
  DebugWriteTag('bluetooth');
  DebugWrite('Hardware error ');
  DebugWriteHex(Code, 2);
  DebugWriteLine('');
  DebugEndMessage;
  if not IntelCommand(Controller, OpReset, nil, 0, @Reply[0], SizeOf(Reply), ReplyLength, IntelInitTimeout) then
  begin
    WriteLine('Reset after hardware error failed');
    Exit;
  end;
  Kind := 0;
  if not IntelCommand(Controller, OpIntelExceptionInfo, @Kind, 1, @Reply[0], SizeOf(Reply), ReplyLength,
    IntelInitTimeout) then
  begin
    WriteLine('Retrieving Intel exception info failed');
    Exit;
  end;
  if ReplyLength <> 13 then
  begin
    WriteLine('Exception info size mismatch');
    Exit;
  end;
  for Index := 0 to 11 do
    Text[Index] := Char(Reply[1 + Index]);
  Text[12] := #0;
  DebugBeginMessage;
  DebugWriteTag('bluetooth');
  DebugWrite('Exception info ');
  DebugWriteLine(@Text[0]);
  DebugEndMessage;
end;

procedure UseIntelSetup(Controller: PBluetoothController; Flags: LongWord; Usb: PUsbDevice);
var
  Context: PIntelContext;
begin
  Context := PIntelContext(AllocateZeroedKernelMemory(SizeOf(TIntelContext)));
  if Context = nil then
    Exit;
  InitializeEvent(Context^.Setup.FileArrived, EventKindNotification, False);
  Context^.Setup.UsbFlags := Flags;
  Context^.Usb := Usb;
  Controller^.VendorState := Context;
  Controller^.VendorSetup := @SetUpIntelController;
  Controller^.VendorEvent := @HandleIntelEvent;
  Controller^.VendorShutdown := @ShutDownIntelController;
  Controller^.VendorHardwareError := @HandleIntelHardwareError;
end;

end.
