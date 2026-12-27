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
  btusb's Qualcomm ROME setup (Linux 7.3.7's btusb_main.c, BTUSB_QCA_ROME:
  QCA6174 and QCA9377 combo cards' Bluetooth, e.g. 04CA:3015 beside the
  Acer Spin's QCA9377 Wi-Fi). Before the standard initialization
  (btusb_setup_qca, btusb's setup_on_usb): the target version
  (QCA_GET_TARGET_VERSION), the ROM's entry in qca_devices_table, the
  patch status (QCA_CHECK_STATUS); without QCA_PATCH_UPDATED the
  rampatch qca/rampatch_usb_<rom>.bin, checked against the controller's
  versions; the version again; without QCA_SYSCFG_UPDATED the NVM
  qca/nvm_usb_<rom>[_gf][_<board>].bin. Each file goes down as
  btusb_setup_qca_download_fw sends it: its header by QCA_DFU_DOWNLOAD on
  endpoint 0, 20 ms, then the rest in 4 KiB packets on bulk OUT 02h.
  The quirks: wideband speech (BTUSB_WIDEBAND_SPEECH), simultaneous
  discovery, the enhanced synchronous connection setup broken (SCO uses
  the older command). Closing sends HCI Reset (btusb_shutdown_qca).
  The values are QualcommBluetooth.Rules'.

  Left out, with reasons: set_bdaddr (btusb_set_bdaddr_ath3012: no
  public address is ever set here), the bt_en GPIO reset of
  btusb_qca_reset (USB cards have none; the transport's USB reset is
  used), btusb_check_needs_reset_resume (two Dell desktops), and the
  WCN6855 memory dumps.
}
unit QualcommBluetooth.Setup;

{$mode objfpc}

interface

uses
  Drivers.UsbCore,
  Bluetooth.Controller;

{ btusb_probe's BTUSB_QCA_ROME part: the setup, shutdown and quirks. }
procedure UseQualcommSetup(Controller: PBluetoothController; Usb: PUsbDevice);

implementation

uses
  Runtime.Memory,
  Kernel.Events,
  Kernel.Scheduler,
  Io.Firmware,
  Bluetooth.Definitions,
  QualcommBluetooth.Rules,
  Debug.Output;

const
  RequestVendorIn = $C0;
  RequestVendorOut = $40;
  { HCI_INIT_TIMEOUT, for the shutdown's reset. }
  ResetTimeoutMilliseconds = 10000;

type
  TQualcommContext = record
    Usb: PUsbDevice;
    FileName: array[0..QcaFileNameBytes - 1] of Char;
    FileArrived: TEvent;
    FileDone: Boolean;
    FileData: PByte;
    FileSize: QWord;
    EventReady: Boolean;
  end;

var
  { One Bluetooth controller is driven at a time (Drivers.BluetoothUsb). }
  Context: TQualcommContext;
  { The download's packet: kmalloc(QCA_DFU_PACKET_LEN) in btusb, one
    here (one setup runs at a time, in the controller's thread). }
  Packet: array[0..QcaDfuPacketBytes - 1] of Byte;

procedure WriteLine(Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('bluetooth');
  DebugWriteLine(Text);
  DebugEndMessage;
end;

procedure WriteWithName(Text, Name: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('bluetooth');
  DebugWrite(Text);
  DebugWriteLine(Name);
  DebugEndMessage;
end;

{ btusb_qca_send_vendor_req: an IN vendor request of Size bytes. }
function VendorRequest(Request: Byte; Data: Pointer; Size: Word): Boolean;
begin
  Result := UsbControlTransfer(Context.Usb, RequestVendorIn, Request, 0, 0, Data, Size);
  if not Result then
    WriteLine('Failed to access otp area');
end;

function ReadTargetVersion(out Version: TQcaVersion): Boolean;
var
  Answer: array[0..QcaVersionBytes - 1] of Byte;
begin
  ZeroMemory(@Answer[0], SizeOf(Answer));
  Result := VendorRequest(QcaRequestGetTargetVersion, @Answer[0], SizeOf(Answer)) and
    DecodeQcaVersion(@Answer[0], SizeOf(Answer), Version);
end;

procedure FileArrived(Owner: Pointer; Data: PByte; Size: QWord);
begin
  Context.FileData := Data;
  Context.FileSize := Size;
  Context.FileDone := True;
  SignalEvent(Context.FileArrived);
end;

{ request_firmware for Context.FileName: nil if it is not there. }
function LoadFile(Controller: PBluetoothController; out Size: QWord): PByte;
begin
  Context.FileDone := False;
  Context.FileData := nil;
  Context.FileSize := 0;
  ResetEvent(Context.FileArrived);
  RequestFirmware(@Context.FileName[0], @FileArrived, @Context);
  while not Context.FileDone and not Controller^.Gone do
    WaitForEventWithOptions(Context.FileArrived, 1000, False);
  Size := Context.FileSize;
  Result := Context.FileData;
end;

{ btusb_setup_qca_download_fw. }
function DownloadFile(Data: PByte; Size: QWord; HeaderBytes: LongWord): Boolean;
var
  Sent, Count, Chunk: QWord;
  Transferred: LongWord;
begin
  Chunk := Size;
  if Chunk > HeaderBytes then
    Chunk := HeaderBytes;
  CopyMemory(@Packet[0], Data, Chunk);
  if not UsbControlTransfer(Context.Usb, RequestVendorOut, QcaRequestDfuDownload, 0, 0, @Packet[0], Word(Chunk)) then
  begin
    WriteLine('Failed to send headers');
    Exit(False);
  end;
  Sent := Chunk;
  Count := Size - Chunk;
  SleepMilliseconds(QcaHeaderToBodyPause);
  while Count > 0 do
  begin
    Chunk := Count;
    if Chunk > QcaDfuPacketBytes then
      Chunk := QcaDfuPacketBytes;
    CopyMemory(@Packet[0], @Data[Sent], Chunk);
    if UsbBulkTransfer(Context.Usb, QcaDfuBulkEndpoint, @Packet[0], LongWord(Chunk), Transferred,
      QcaDfuTimeoutMilliseconds) <> UsbTransferDone then
    begin
      DebugBeginMessage;
      DebugWriteTag('bluetooth');
      DebugWrite('Failed to send body at ');
      DebugWriteDecimal(Sent);
      DebugWrite(' of ');
      DebugWriteDecimal(Size);
      DebugWriteLine('');
      DebugEndMessage;
      Exit(False);
    end;
    if Transferred <> Chunk then
    begin
      WriteLine('Failed to get bulk buffer');
      Exit(False);
    end;
    Inc(Sent, Chunk);
    Dec(Count, Chunk);
  end;
  Result := True;
end;

{ btusb_setup_qca_load_rampatch. }
function LoadRampatch(Controller: PBluetoothController; constref Version: TQcaVersion;
  constref Info: TQcaDeviceInfo): Boolean;
var
  Data: PByte;
  Size: QWord;
  FileRom, FilePatch: LongWord;
  Check: TQcaRampatchCheck;
begin
  QcaRampatchName(Version, @Context.FileName[0]);
  SetControllerText(Controller^.Firmware, @Context.FileName[0]);
  SetSetupMessage(Controller, 'loading the firmware');
  Data := LoadFile(Controller, Size);
  if Data = nil then
  begin
    WriteWithName('failed to request rampatch file: ', @Context.FileName[0]);
    Exit(False);
  end;
  WriteWithName('using rampatch file: ', @Context.FileName[0]);
  Check := CheckQcaRampatch(Data, Size, Info, Version, FileRom, FilePatch);
  DebugBeginMessage;
  DebugWriteTag('bluetooth');
  DebugWrite('QCA: patch rome 0x');
  DebugWriteHex(FileRom, 1);
  DebugWrite(' build 0x');
  DebugWriteHex(FilePatch, 1);
  DebugWrite(', firmware rome 0x');
  DebugWriteHex(Version.RomVersion, 1);
  DebugWrite(' build 0x');
  DebugWriteHex(Version.PatchVersion, 1);
  DebugWriteLine('');
  DebugEndMessage;
  if Check <> QcaRampatchFits then
  begin
    WriteLine('rampatch file version did not match with firmware');
    ReleaseFirmware(Data);
    Exit(False);
  end;
  Result := DownloadFile(Data, Size, Info.RampatchHeader);
  ReleaseFirmware(Data);
end;

{ btusb_setup_qca_load_nvm. }
function LoadNvm(Controller: PBluetoothController; constref Version: TQcaVersion;
  constref Info: TQcaDeviceInfo): Boolean;
var
  Data: PByte;
  Size: QWord;
begin
  QcaNvmName(Version, @Context.FileName[0]);
  Data := LoadFile(Controller, Size);
  if Data = nil then
  begin
    WriteWithName('failed to request NVM file: ', @Context.FileName[0]);
    Exit(False);
  end;
  WriteWithName('using NVM file: ', @Context.FileName[0]);
  Result := DownloadFile(Data, Size, Info.NvmHeader);
  ReleaseFirmware(Data);
end;

{ btusb_setup_qca. }
function SetUpQualcommController(Controller: PBluetoothController): Boolean;
var
  Version: TQcaVersion;
  Info: TQcaDeviceInfo;
  Status: Byte;
begin
  Result := False;
  if not ReadTargetVersion(Version) then
    Exit;
  if not FindQcaDeviceInfo(Version.RomVersion, Info) then
  begin
    { Not in the table with a high ROM version: nothing to load. }
    if QcaNeedsNoPatch(Version.RomVersion) then
      Exit(True);
    DebugBeginMessage;
    DebugWriteTag('bluetooth');
    DebugWrite('don''t support firmware rome 0x');
    DebugWriteHex(Version.RomVersion, 1);
    DebugWriteLine('');
    DebugEndMessage;
    Exit;
  end;
  Status := 0;
  if not VendorRequest(QcaRequestCheckStatus, @Status, 1) then
    Exit;
  if (Status and QcaPatchUpdated) = 0 then
    if not LoadRampatch(Controller, Version, Info) then
      Exit;
  if not ReadTargetVersion(Version) then
    Exit;
  if (Status and QcaSyscfgUpdated) = 0 then
  begin
    if not LoadNvm(Controller, Version, Info) then
      Exit;
    if Info.RomVersion >= QcaResetAfterNvmFromRom then
      SleepMilliseconds(QcaResetWaitMilliseconds);
  end;
  SetSetupMessage(Controller, 'initializing the controller');
  Controller^.Quirks := Controller^.Quirks or BluetoothQuirkBrokenEnhancedSetupSync;
  Result := True;
end;

{ btusb_shutdown_qca: __hci_reset_sync. }
function ShutDownQualcommController(Controller: PBluetoothController): Boolean;
var
  Reply: array[0..15] of Byte;
  ReplyLength: LongWord;
begin
  Result := RunControllerCommand(Controller, OpReset, nil, 0, @Reply[0], SizeOf(Reply), ReplyLength,
    ResetTimeoutMilliseconds) = HciSuccess;
  if not Result then
    WriteLine('HCI reset during shutdown failed');
end;

procedure UseQualcommSetup(Controller: PBluetoothController; Usb: PUsbDevice);
begin
  if not Context.EventReady then
  begin
    InitializeEvent(Context.FileArrived, EventKindNotification, False);
    Context.EventReady := True;
  end;
  Context.Usb := Usb;
  Controller^.VendorSetup := @SetUpQualcommController;
  Controller^.VendorShutdown := @ShutDownQualcommController;
  Controller^.Quirks := Controller^.Quirks or BluetoothQuirkWidebandSpeech or BluetoothQuirkSimultaneousDiscovery;
end;

end.
