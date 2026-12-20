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
  Bringing an Intel controller up: it starts in its bootloader and its
  firmware is downloaded every time it gets power (written from what
  Linux's Intel driver is observed to do; none of its code).

    1. Intel Read Version (FC05h, parameter FFh) says which bootloader
       and chip it is: the TLV answer of the AX201 (CNVi) and AX210
       generation, or the legacy record of older ones (then Intel Read
       Boot Params, FC0Dh, says more).
    2. The firmware file is named after it ("intel/ibt-0041-0041.sfi",
       IntelBluetooth.Version) and loaded from /lib/firmware. If the
       controller already runs its operational firmware (a warm
       restart), there is nothing to download.
    3. Secure Send (FC09h, on the bulk endpoint): the file's header,
       public key and signature, then its payload in four-aligned runs
       of whole commands (IntelBluetooth.SecureSend), at most 252 bytes
       a command. The bootloader checks it and says so in vendor event
       06h.
    4. Intel Reset (FC01h) boots the firmware at the address the file's
       Write Boot Params gave; vendor event 02h says it came up.
    5. The device configuration (.ddc: records of length, id and value)
       goes in Intel Write DDC (FC8Bh), Intel Set Event Mask (FC52h)
       lets its vendor events through, and Read Version again says
       which build runs.

  The log tells each step:

    [bluetooth] Intel TyP (AX210): bootloader, CNVi 0041 CNVr 0041, firmware intel/ibt-0041-0041.sfi
    [bluetooth] firmware intel/ibt-0041-0041.sfi: 713792 bytes, ECDSA, boot address 100800h, build 75-39.26
    [bluetooth] firmware downloaded in 1630 ms; booting
    [bluetooth] Intel firmware running: build 75-39.26, ...
}
unit IntelBluetooth.Setup;

{$mode objfpc}
{$pointermath on}

interface

uses
  Bluetooth.Controller;

{ Makes the controller's setup Intel's. }
procedure UseIntelSetup(Controller: PBluetoothController);

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  Kernel.Events,
  Kernel.Clock,
  Io.Firmware,
  Bluetooth.Definitions,
  Bluetooth.Packets,
  IntelBluetooth.Version,
  IntelBluetooth.SecureSend,
  Debug.Output;

const
  OpIntelReset = $FC01;
  OpIntelReadVersion = $FC05;
  OpIntelSecureSend = $FC09;
  OpIntelReadBootParams = $FC0D;
  OpIntelSetEventMask = $FC52;
  OpIntelWriteDdc = $FC8B;
  SubeventBootup = $02;
  SubeventSecureSendResult = $06;
  CommandTimeout = 2000;

type
  PIntelSetup = ^TIntelSetup;
  TIntelSetup = record
    { Vendor events seen. }
    Downloaded: Boolean;
    DownloadResult: Byte;
    BootedUp: Boolean;
    { The firmware file asked for. }
    FileName: TIntelFirmwareName;
    FileArrived: TEvent;
    FileData: PByte;
    FileSize: QWord;
    FileDone: Boolean;
  end;

procedure HandleIntelEvent(Controller: PBluetoothController; Parameters: PByte; Length: LongWord);
var
  Setup: PIntelSetup;
begin
  Setup := PIntelSetup(Controller^.VendorState);
  if (Setup = nil) or (Length = 0) then
    Exit;
  case Parameters[0] of
    SubeventSecureSendResult:
      begin
        if Length >= 2 then
          Setup^.DownloadResult := Parameters[1];
        Setup^.Downloaded := True;
      end;
    SubeventBootup:
      Setup^.BootedUp := True;
  end;
end;

procedure WriteStep(Text: PChar);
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

procedure FileArrived(Context: Pointer; Data: PByte; Size: QWord);
var
  Setup: PIntelSetup;
begin
  Setup := PIntelSetup(Context);
  Setup^.FileData := Data;
  Setup^.FileSize := Size;
  Setup^.FileDone := True;
  SignalEvent(Setup^.FileArrived);
end;

{ Loads /lib/firmware/Name (waiting for the system volume when it is
  not mounted yet); nil if there is no such file. }
function LoadFile(Controller: PBluetoothController; Setup: PIntelSetup; out Size: QWord): PByte;
begin
  Setup^.FileDone := False;
  Setup^.FileData := nil;
  Setup^.FileSize := 0;
  ResetEvent(Setup^.FileArrived);
  RequestFirmware(@Setup^.FileName[0], @FileArrived, Setup);
  while not Setup^.FileDone and not Controller^.Gone do
    WaitForEventWithOptions(Setup^.FileArrived, 1000, False);
  Size := Setup^.FileSize;
  Result := Setup^.FileData;
end;

function RunCommand(Controller: PBluetoothController; Opcode: Word; Parameters: PByte; Length: LongWord;
  Reply: PByte; Capacity: LongWord; out ReplyLength: LongWord): Byte;
begin
  Result := RunControllerCommand(Controller, Opcode, Parameters, Length, Reply, Capacity, ReplyLength,
    CommandTimeout);
end;

function SendSecure(Controller: PBluetoothController; FragmentType: Byte; Data: PByte; Length: LongWord): Boolean;
var
  Parameters: array[0..IntelSecureSendChunk] of Byte;
  Reply: array[0..7] of Byte;
  Chunk, ReplyLength: LongWord;
begin
  Result := False;
  while Length > 0 do
  begin
    Chunk := Length;
    if Chunk > IntelSecureSendChunk then
      Chunk := IntelSecureSendChunk;
    Parameters[0] := FragmentType;
    CopyMemory(@Parameters[1], Data, Chunk);
    if RunCommand(Controller, OpIntelSecureSend, @Parameters[0], Chunk + 1, @Reply[0], SizeOf(Reply),
      ReplyLength) <> HciSuccess then
      Exit;
    Inc(Data, Chunk);
    Dec(Length, Chunk);
  end;
  Result := True;
end;

procedure WriteBuild(Number, Week, Year: Byte);
begin
  DebugWriteDecimal(Number);
  DebugWrite('-');
  DebugWriteDecimal(Week);
  DebugWrite('.');
  DebugWriteDecimal(Year);
end;

{ Steps 3 and 4: downloads Data and boots it. }
function DownloadAndBoot(Controller: PBluetoothController; Setup: PIntelSetup; Data: PByte; Size: LongWord;
  Variant, Engine: Byte): Boolean;
var
  Plan: TIntelFirmwarePlan;
  Reason: PChar;
  Cursor: TIntelSendCursor;
  Fragment: TIntelFragment;
  Failed: Boolean;
  Started: QWord;
  Reset: array[0..7] of Byte;
begin
  Result := False;
  if not PlanIntelFirmware(Data, Size, Variant, Engine, Plan, Reason) then
    Exit(Fail(Controller, Reason));
  DebugBeginMessage;
  DebugWriteTag('bluetooth');
  DebugWrite('firmware ');
  DebugWrite(@Setup^.FileName[0]);
  DebugWrite(': ');
  DebugWriteDecimal(Size);
  if Plan.Engine = IntelSecureBootEcdsa then
    DebugWrite(' bytes, ECDSA, boot address ')
  else
    DebugWrite(' bytes, RSA, boot address ');
  DebugWriteHex(Plan.BootAddress, 1);
  DebugWrite('h, build ');
  WriteBuild(Plan.BuildNumber, Plan.BuildWeek, Plan.BuildYear);
  DebugWriteLine('');
  DebugEndMessage;
  Started := UptimeMilliseconds;
  Setup^.Downloaded := False;
  Setup^.BootedUp := False;
  if Assigned(Controller^.Transport.SetBootloaderMode) then
    Controller^.Transport.SetBootloaderMode(Controller^.Transport.Context, True);
  StartIntelSend(Cursor);
  while NextIntelFragment(Plan, Data, Size, Cursor, Fragment, Failed) do
    if not SendSecure(Controller, Fragment.FragmentType, Data + Fragment.Offset, Fragment.Length) then
      Exit(Fail(Controller, 'the bootloader refused a Secure Send command'));
  if Failed then
    Exit(Fail(Controller, 'the firmware file''s payload is cut short'));
  if not WaitForSetupFlag(Controller, Setup^.Downloaded, 5000) then
    Exit(Fail(Controller, 'the bootloader did not confirm the download'));
  if Setup^.DownloadResult <> 0 then
    Exit(Fail(Controller, 'the bootloader rejected the firmware (signature or version)'));
  DebugBeginMessage;
  DebugWriteTag('bluetooth');
  DebugWrite('firmware downloaded in ');
  DebugWriteDecimal(UptimeMilliseconds - Started);
  DebugWriteLine(' ms; booting');
  DebugEndMessage;
  { Intel Reset: no patch reset, boot the downloaded image at its
    address. Nothing answers it but the bootup event. }
  Reset[0] := $00;
  Reset[1] := $01;
  Reset[2] := $00;
  Reset[3] := $01;
  WriteLongWordAt(@Reset[4], Plan.BootAddress);
  if not SendControllerCommand(Controller, OpIntelReset, @Reset[0], 8) then
    Exit(Fail(Controller, 'Intel Reset could not be sent'));
  if not WaitForSetupFlag(Controller, Setup^.BootedUp, 5000) then
    Exit(Fail(Controller, 'the firmware did not come up after Intel Reset'));
  if Assigned(Controller^.Transport.SetBootloaderMode) then
    Controller^.Transport.SetBootloaderMode(Controller^.Transport.Context, False);
  Controller^.CommandCredits := 1;
  Result := True;
end;

{ Step 5: the DDC records, then the vendor event mask. A missing DDC
  file is not fatal (the firmware's defaults). }
procedure Configure(Controller: PBluetoothController; Setup: PIntelSetup);
var
  Data, Record_: PByte;
  Size: QWord;
  Offset: LongWord;
  Reply: array[0..7] of Byte;
  ReplyLength: LongWord;
  Mask: array[0..7] of Byte;
  Count: LongWord;
begin
  Data := LoadFile(Controller, Setup, Size);
  if Data <> nil then
  begin
    Offset := 0;
    Count := 0;
    while Offset + 3 <= Size do
    begin
      Record_ := Data + Offset;
      if (Record_[0] < 2) or (Offset + Record_[0] + 1 > Size) then
        Break;
      if RunCommand(Controller, OpIntelWriteDdc, Record_, Record_[0] + 1, @Reply[0], SizeOf(Reply),
        ReplyLength) <> HciSuccess then
        Break;
      Inc(Count);
      Inc(Offset, Record_[0] + 1);
    end;
    FreeKernelMemory(Data);
    DebugBeginMessage;
    DebugWriteTag('bluetooth');
    DebugWrite('device configuration ');
    DebugWrite(@Setup^.FileName[0]);
    DebugWrite(': ');
    DebugWriteDecimal(Count);
    DebugWriteLine(' records');
    DebugEndMessage;
  end
  else
  begin
    DebugBeginMessage;
    DebugWriteTag('bluetooth');
    DebugWrite('no ');
    DebugWrite(@Setup^.FileName[0]);
    DebugWriteLine(': the firmware''s own configuration');
    DebugEndMessage;
  end;
  ZeroMemory(@Mask, SizeOf(Mask));
  Mask[0] := $87;
  Mask[1] := $0C;
  RunCommand(Controller, OpIntelSetEventMask, @Mask[0], 8, @Reply[0], SizeOf(Reply), ReplyLength);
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
  DebugWrite(', firmware ');
  DebugWriteLine(Name);
  DebugEndMessage;
end;

function SetUpTlv(Controller: PBluetoothController; Setup: PIntelSetup; Reply: PByte; ReplyLength: LongWord): Boolean;
var
  Version: TIntelTlvVersion;
  Data: PByte;
  Size: QWord;
  Ok: Boolean;
  Again: array[0..511] of Byte;
  AgainLength: LongWord;
  Parameter: Byte;
begin
  if not ParseIntelTlvVersion(Reply, ReplyLength, Version) then
    Exit(Fail(Controller, 'Intel Read Version gave an answer that does not parse'));
  IntelTlvFirmwareName(Version, 'sfi', Setup^.FileName);
  WriteTlvVersion(Version, @Setup^.FileName[0]);
  SetControllerText(Controller^.Firmware, @Setup^.FileName[0]);
  if Version.ImageType = IntelImageBootloader then
  begin
    SetControllerText(Controller^.Message, 'loading the firmware');
    Data := LoadFile(Controller, Setup, Size);
    if Data = nil then
      Exit(Fail(Controller, 'the firmware file is not in /lib/firmware'));
    Ok := DownloadAndBoot(Controller, Setup, Data, Size, IntelHardwareVariant(Version.CnviBt),
      Version.SecureBootEngine);
    FreeKernelMemory(Data);
    if not Ok then
      Exit(False);
    Parameter := $FF;
    if (RunCommand(Controller, OpIntelReadVersion, @Parameter, 1, @Again[0], SizeOf(Again), AgainLength) <> 0) or
       not ParseIntelTlvVersion(@Again[0], AgainLength, Version) then
      Exit(Fail(Controller, 'the firmware did not answer Read Version'));
    if Version.ImageType <> IntelImageOperational then
      Exit(Fail(Controller, 'the controller wants an intermediate loader first (not supported)'));
  end
  else if Version.ImageType <> IntelImageOperational then
    Exit(Fail(Controller, 'the controller is in an intermediate loader (not supported)'));
  IntelTlvFirmwareName(Version, 'ddc', Setup^.FileName);
  Configure(Controller, Setup);
  DebugBeginMessage;
  DebugWriteTag('bluetooth');
  DebugWrite('Intel firmware running: build ');
  DebugWriteDecimal(Version.BuildNumber);
  DebugWrite(', timestamp ');
  DebugWriteDecimal(Version.Timestamp shr 8);
  DebugWrite('.');
  DebugWriteDecimal(Version.Timestamp and $FF);
  DebugWriteLine('');
  DebugEndMessage;
  Result := True;
end;

function SetUpLegacy(Controller: PBluetoothController; Setup: PIntelSetup; Reply: PByte; ReplyLength: LongWord): Boolean;
var
  Version: TIntelLegacyVersion;
  Boot: TIntelBootParameters;
  Params: array[0..63] of Byte;
  ParamsLength: LongWord;
  Data: PByte;
  Size: QWord;
  Ok: Boolean;
begin
  if not ParseLegacyIntelVersion(Reply, ReplyLength, Version) then
    Exit(Fail(Controller, 'Intel Read Version gave an answer that does not parse'));
  if not IntelLegacyFirmwareName(Version, 'sfi', Setup^.FileName) then
    Exit(Fail(Controller, 'this Intel controller has no known firmware naming'));
  DebugBeginMessage;
  DebugWriteTag('bluetooth');
  DebugWrite('Intel ');
  DebugWrite(IntelVariantName(Version.HardwareVariant));
  if Version.FirmwareVariant = IntelLegacyFirmwareBootloader then
    DebugWrite(': bootloader')
  else
    DebugWrite(': firmware running');
  DebugWrite(', revision ');
  DebugWriteDecimal(Version.HardwareRevision);
  DebugWrite(', firmware ');
  DebugWriteLine(@Setup^.FileName[0]);
  DebugEndMessage;
  SetControllerText(Controller^.Firmware, @Setup^.FileName[0]);
  if Version.FirmwareVariant = IntelLegacyFirmwareBootloader then
  begin
    if (RunCommand(Controller, OpIntelReadBootParams, nil, 0, @Params[0], SizeOf(Params), ParamsLength) <> 0) or
       not ParseIntelBootParameters(@Params[0], ParamsLength, Boot) then
      Exit(Fail(Controller, 'Intel Read Boot Params failed'));
    if Boot.LimitedCce <> 0 then
      Exit(Fail(Controller, 'the bootloader is in limited mode'));
    SetControllerText(Controller^.Message, 'loading the firmware');
    Data := LoadFile(Controller, Setup, Size);
    if Data = nil then
      Exit(Fail(Controller, 'the firmware file is not in /lib/firmware'));
    Ok := DownloadAndBoot(Controller, Setup, Data, Size, Version.HardwareVariant, 0);
    FreeKernelMemory(Data);
    if not Ok then
      Exit(False);
  end
  else if Version.FirmwareVariant <> IntelLegacyFirmwareOperational then
    Exit(Fail(Controller, 'the controller runs neither its bootloader nor its firmware'));
  IntelLegacyFirmwareName(Version, 'ddc', Setup^.FileName);
  Configure(Controller, Setup);
  WriteStep('Intel firmware running');
  Result := True;
end;

function SetUpIntelController(Controller: PBluetoothController): Boolean;
var
  Setup: PIntelSetup;
  Reply: array[0..511] of Byte;
  ReplyLength: LongWord;
  Parameter: Byte;
  Status: Byte;
begin
  Setup := PIntelSetup(Controller^.VendorState);
  if Setup = nil then
  begin
    Setup := PIntelSetup(AllocateZeroedKernelMemory(SizeOf(TIntelSetup)));
    if Setup = nil then
      Exit(Fail(Controller, 'out of memory'));
    InitializeEvent(Setup^.FileArrived, EventKindNotification, False);
    Controller^.VendorState := Setup;
  end;
  if Assigned(Controller^.Transport.SetBootloaderMode) then
    Controller^.Transport.SetBootloaderMode(Controller^.Transport.Context, False);
  Parameter := $FF;
  Status := RunCommand(Controller, OpIntelReadVersion, @Parameter, 1, @Reply[0], SizeOf(Reply), ReplyLength);
  if (Status <> HciSuccess) or (ReplyLength < 2) then
    Exit(Fail(Controller, 'Intel Read Version was not answered'));
  { The bootloader also answers events on the bulk endpoint. }
  if IsLegacyIntelVersion(@Reply[0], ReplyLength) then
    Result := SetUpLegacy(Controller, Setup, @Reply[0], ReplyLength)
  else
    Result := SetUpTlv(Controller, Setup, @Reply[0], ReplyLength);
end;

procedure UseIntelSetup(Controller: PBluetoothController);
begin
  Controller^.VendorSetup := @SetUpIntelController;
  Controller^.VendorEvent := @HandleIntelEvent;
end;

end.
