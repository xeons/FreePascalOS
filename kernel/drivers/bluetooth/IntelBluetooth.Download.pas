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
  The Intel setup's state and its download and boot steps, as Linux's
  btintel does them (observed behaviour; none of its code):

  - the flags: bootloader, downloading, firmware loaded, firmware
    failed, booting (the bootloader's vendor events clear downloading
    and booting; they only count in bootloader mode);
  - the download (btintel_download_fw_tlv, btintel_download_firmware):
    first the file is walked for Intel Write Boot Params; its build
    equal to the one the controller gave means the firmware is loaded
    already (nothing sent, the boot address kept); an operational image
    otherwise is an error; then the headers and the payload in Secure
    Send commands, and a wait of 5 s for the bootloader's result;
  - the recovery: a failed send or a download that timed out, an Intel
    Reset that failed or a boot that timed out sends the controller back
    to its bootloader (Intel Reset 01 01 01 00, then 150 ms) and the
    setup fails;
  - the boot: Intel Reset 00 01 00 01 with the boot address (in the
    bootloader the transport answers it itself), then a wait of 5 s for
    the bootup event.
}
unit IntelBluetooth.Download;

{$mode objfpc}
{$pointermath on}

interface

uses
  Kernel.Events,
  Bluetooth.Controller,
  IntelBluetooth.Version;

type
  PIntelSetup = ^TIntelSetup;
  TIntelSetup = record
    { btusb's Intel flags of the device (IntelBluetooth.Rules). }
    UsbFlags: LongWord;
    { btintel's flags. }
    Bootloader: Boolean;
    Downloading: Boolean;
    FirmwareLoaded: Boolean;
    FirmwareFailed: Boolean;
    Booting: Boolean;
    { What the waits wait for: downloading or booting cleared. }
    DownloadDone: Boolean;
    BootDone: Boolean;
    { The controller's ACPI node, and the reset method _DSM was told of. }
    AcpiNode: Pointer;
    AcpiResetMethod: Boolean;
    AcpiResetActive: Boolean;
    { The file asked for. }
    FileName: TIntelFirmwareName;
    FileArrived: TEvent;
    FileData: PByte;
    FileSize: QWord;
    FileDone: Boolean;
  end;

{ Runs an Intel or standard command; True if it was answered with
  status 0 (__hci_cmd_sync). }
function IntelCommand(Controller: PBluetoothController; Opcode: Word; Parameters: PByte; Length: LongWord;
  Reply: PByte; Capacity: LongWord; out ReplyLength: LongWord; Timeout: QWord): Boolean;
procedure SetIntelBootloader(Controller: PBluetoothController; Setup: PIntelSetup; Enabled: Boolean);
{ Loads /lib/firmware/Setup^.FileName (waiting for the system volume);
  nil if there is no such file. }
function LoadIntelFile(Controller: PBluetoothController; Setup: PIntelSetup; out Size: QWord): PByte;
{ Intel Reset to the bootloader, then 150 ms. }
procedure ResetIntelToBootloader(Controller: PBluetoothController);
{ A bootloader's vendor event (subevent first). }
procedure HandleIntelBootloaderEvent(Setup: PIntelSetup; Parameters: PByte; Length: LongWord);

type
  TIntelDownloadKind = (IntelDownloadTlv, IntelDownloadLegacy);

  { What the download needs to know of the controller. }
  TIntelDownloadFacts = record
    Kind: TIntelDownloadKind;
    HardwareVariant: Byte;
    SecureBootEngine: Byte;
    { The build to compare the file's with (the minimum build in TLV,
      the running build in the legacy record); CompareBuild False for
      SfP and WsP. }
    CompareBuild: Boolean;
    BuildNumber, BuildWeek, BuildYear: Byte;
    IsOperational: Boolean;
  end;

{ Sends the file (already loaded, at least 644 bytes) and waits for the
  bootloader's result. True if the firmware is loaded (sent, or there
  already); BootAddress from its Write Boot Params (left as it was
  without one). }
function DownloadIntelFirmware(Controller: PBluetoothController; Setup: PIntelSetup; Data: PByte; Size: LongWord;
  const Facts: TIntelDownloadFacts; var BootAddress: LongWord): Boolean;
{ Boots the firmware at BootAddress and waits for it. }
function BootIntelFirmware(Controller: PBluetoothController; Setup: PIntelSetup; BootAddress: LongWord): Boolean;

implementation

uses
  Runtime.Memory,
  Kernel.Clock,
  Kernel.Scheduler,
  Io.Firmware,
  Bluetooth.Definitions,
  IntelBluetooth.Rules,
  IntelBluetooth.SecureSend,
  Debug.Output;

function IntelCommand(Controller: PBluetoothController; Opcode: Word; Parameters: PByte; Length: LongWord;
  Reply: PByte; Capacity: LongWord; out ReplyLength: LongWord; Timeout: QWord): Boolean;
begin
  Result := (RunControllerCommand(Controller, Opcode, Parameters, Length, Reply, Capacity, ReplyLength, Timeout) =
    HciSuccess) and (ReplyLength > 0);
end;

procedure SetIntelBootloader(Controller: PBluetoothController; Setup: PIntelSetup; Enabled: Boolean);
begin
  Setup^.Bootloader := Enabled;
  if Assigned(Controller^.Transport.SetBootloaderMode) then
    Controller^.Transport.SetBootloaderMode(Controller^.Transport.Context, Enabled);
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

function LoadIntelFile(Controller: PBluetoothController; Setup: PIntelSetup; out Size: QWord): PByte;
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

procedure WriteLine(Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('bluetooth');
  DebugWriteLine(Text);
  DebugEndMessage;
end;

procedure ResetIntelToBootloader(Controller: PBluetoothController);
var
  Parameters: array[0..7] of Byte;
  Reply: array[0..7] of Byte;
  ReplyLength: LongWord;
begin
  IntelBootloaderResetParameters(Parameters);
  if not IntelCommand(Controller, OpIntelReset, @Parameters[0], 8, @Reply[0], SizeOf(Reply), ReplyLength,
    IntelInitTimeout) then
  begin
    WriteLine('FW download error recovery failed');
    Exit;
  end;
  WriteLine('Intel reset sent to retry FW download');
  SleepMilliseconds(IntelResetToBootloaderPause);
end;

procedure HandleIntelBootloaderEvent(Setup: PIntelSetup; Parameters: PByte; Length: LongWord);
var
  Outcome: Byte;
begin
  if (Setup = nil) or not Setup^.Bootloader then
    Exit;
  case ClassifyIntelBootloaderEvent(Parameters, Length, Outcome) of
    IntelEventBootup:
      if Setup^.Booting then
      begin
        Setup^.Booting := False;
        Setup^.BootDone := True;
      end;
    IntelEventSecureSendResult:
      begin
        if Outcome <> 0 then
          Setup^.FirmwareFailed := True;
        { Downloading is cleared whether or not the wait has begun
          (then the wait finds it clear). }
        if Setup^.Downloading then
        begin
          Setup^.Downloading := False;
          Setup^.DownloadDone := True;
        end;
      end;
  end;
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
    if not IntelCommand(Controller, OpIntelSecureSend, @Parameters[0], Chunk + 1, @Reply[0], SizeOf(Reply),
      ReplyLength, IntelInitTimeout) then
      Exit;
    Inc(Data, Chunk);
    Dec(Length, Chunk);
  end;
  Result := True;
end;

procedure WriteBuild(Text: PChar; const Plan: TIntelFirmwarePlan);
begin
  DebugBeginMessage;
  DebugWriteTag('bluetooth');
  DebugWrite(Text);
  DebugWrite(': boot address ');
  DebugWriteHex(Plan.BootAddress, 1);
  DebugWrite('h, firmware version ');
  DebugWriteDecimal(Plan.BuildNumber);
  DebugWrite('-');
  DebugWriteDecimal(Plan.BuildWeek);
  DebugWrite('.');
  DebugWriteDecimal(Plan.BuildYear);
  DebugWriteLine('');
  DebugEndMessage;
end;

{ Sends the planned fragments; False if a Secure Send failed or the
  payload runs past the end. }
function SendPlan(Controller: PBluetoothController; const Plan: TIntelFirmwarePlan; Data: PByte;
  Size: LongWord): Boolean;
var
  Cursor: TIntelSendCursor;
  Fragment: TIntelFragment;
  Failed: Boolean;
begin
  Result := False;
  StartIntelSend(Cursor);
  while NextIntelFragment(Plan, Data, Size, Cursor, Fragment, Failed) do
    if not SendSecure(Controller, Fragment.FragmentType, Data + Fragment.Offset, Fragment.Length) then
    begin
      WriteLine('Failed to send firmware data');
      Exit;
    end;
  Result := not Failed;
end;

function DownloadIntelFirmware(Controller: PBluetoothController; Setup: PIntelSetup; Data: PByte; Size: LongWord;
  const Facts: TIntelDownloadFacts; var BootAddress: LongWord): Boolean;
var
  Found, Plan: TIntelFirmwarePlan;
  Reason: PChar;
  Started: QWord;
begin
  Result := False;
  Started := UptimeMilliseconds;
  Setup^.Downloading := True;
  Setup^.DownloadDone := False;
  { The build check comes first, on the whole file. }
  if Facts.CompareBuild and FindIntelBootParameters(Data, Size, Found) then
  begin
    BootAddress := Found.BootAddress;
    WriteBuild('firmware file', Found);
    if IntelFirmwareAlreadyRunning(Found, Facts.BuildNumber, Facts.BuildWeek, Facts.BuildYear) then
    begin
      WriteLine('Firmware already loaded');
      Setup^.FirmwareLoaded := True;
      Exit(True);
    end;
  end;
  if Facts.IsOperational then
  begin
    { A different build than the one running: back to the bootloader,
      so the next setup downloads it. }
    WriteLine('the running firmware is not the file''s build');
    ResetIntelToBootloader(Controller);
    Exit;
  end;
  if Facts.Kind = IntelDownloadLegacy then
    PlanLegacyIntelFirmware(Data, Size, Plan)
  else if not PlanIntelFirmware(Data, Size, Facts.HardwareVariant, Facts.SecureBootEngine, Plan, Reason) then
  begin
    DebugBeginMessage;
    DebugWriteTag('bluetooth');
    DebugWrite('firmware file refused: ');
    DebugWriteLine(Reason);
    DebugEndMessage;
    ResetIntelToBootloader(Controller);
    Exit;
  end;
  if not SendPlan(Controller, Plan, Data, Size) then
  begin
    ResetIntelToBootloader(Controller);
    Exit;
  end;
  { btintel_download_wait. }
  Setup^.FirmwareLoaded := True;
  WriteLine('Waiting for firmware download to complete');
  if not WaitForSetupFlag(Controller, Setup^.DownloadDone, IntelDownloadWait) then
  begin
    WriteLine('Firmware loading timeout');
    ResetIntelToBootloader(Controller);
    Exit;
  end;
  if Setup^.FirmwareFailed then
  begin
    WriteLine('Firmware loading failed');
    Exit;
  end;
  DebugBeginMessage;
  DebugWriteTag('bluetooth');
  DebugWrite('Firmware loaded in ');
  DebugWriteDecimal(UptimeMilliseconds - Started);
  DebugWriteLine(' ms');
  DebugEndMessage;
  Result := True;
end;

function BootIntelFirmware(Controller: PBluetoothController; Setup: PIntelSetup; BootAddress: LongWord): Boolean;
var
  Parameters: array[0..7] of Byte;
  Reply: array[0..7] of Byte;
  ReplyLength: LongWord;
  Started: QWord;
begin
  Result := False;
  Started := UptimeMilliseconds;
  Setup^.Booting := True;
  Setup^.BootDone := False;
  IntelBootResetParameters(BootAddress, Parameters);
  if not IntelCommand(Controller, OpIntelReset, @Parameters[0], 8, @Reply[0], SizeOf(Reply), ReplyLength,
    IntelInitTimeout) then
  begin
    WriteLine('Intel Soft Reset failed');
    ResetIntelToBootloader(Controller);
    Exit;
  end;
  WriteLine('Waiting for device to boot');
  if not WaitForSetupFlag(Controller, Setup^.BootDone, IntelBootWait) then
  begin
    WriteLine('Device boot timeout');
    ResetIntelToBootloader(Controller);
    Exit;
  end;
  DebugBeginMessage;
  DebugWriteTag('bluetooth');
  DebugWrite('Device booted in ');
  DebugWriteDecimal(UptimeMilliseconds - Started);
  DebugWriteLine(' ms');
  DebugEndMessage;
  { The firmware takes one command after booting. }
  Controller^.CommandCredits := 1;
  Result := True;
end;

end.
