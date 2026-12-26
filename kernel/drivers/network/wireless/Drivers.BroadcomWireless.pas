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
  brcmfmac over SDIO: the Broadcom and Cypress FullMAC chips (the
  Raspberry Pi 4's and 5's CYW43455), after Linux 7.3.7's
  brcmfmac/bcmsdh.c (the SDIO driver and its id table), sdio.c (the
  bus, BroadcomWireless.SdioBus), firmware.c and of.c (the files and
  the board type, BroadcomWireless.Firmware), common.c's
  brcmf_c_preinit_dcmds and core.c's brcmf_bus_started up to the
  interface (the MAC address, revision info, the CLM blob in 1400-byte
  chunks, the firmware and CLM versions, mpc, the join preference,
  the event mask, the scan times, txbf), and cfg80211.c's escan (the
  scan the stack asks for; each result handed up as a probe response
  made of the BSS info, as cfg80211_inform_bss_data does).

  One thread per chip: the probe, the firmware download and bring-up,
  then the bus's DPC, woken by the in-band SDIO interrupt (or polled
  every 10 ms as the watchdog does), and the control requests.

  Not yet ported (the Wi-Fi joins nothing yet): the connect of
  cfg80211.c (wpaie, wpa_auth, auth, wsec, join; the firmware's
  SET_SSID, LINK and PSK_SUP events), the keys (wsec_key), power save
  (BRCMF_C_SET_PM), the data path's 802.3 frames to and from the
  wireless layer's 802.11 ones, and the FullMAC connect in the
  wireless layer that these need.
}
unit Drivers.BroadcomWireless;

{$mode objfpc}

interface

procedure RegisterBroadcomWirelessDriver;

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  Kernel.Events,
  Kernel.Mutex,
  Kernel.Threads,
  Kernel.Clock,
  Kernel.Scheduler,
  Io.Firmware,
  Processes.Thread,
  Debug.Output,
  DeviceTree.Blob,
  Firmware.DeviceTree,
  Abi.SystemCalls,
  Drivers.Mmc.Host,
  Drivers.Mmc.Sdio,
  Drivers.Mmc.SdioBus,
  Wireless.Definitions,
  Wireless.Adapters,
  Wireless.Devices,
  BroadcomWireless.Chip,
  BroadcomWireless.Firmware,
  BroadcomWireless.SdioBus,
  BroadcomWireless.Protocol;

const
  WatchdogMilliseconds = 10;
  MaximumBoardBytes = 96;
  ClmChunkBytes = 1400;
  DownloadHandlerVersion = 1;
  DownloadFlagVersionShift = 12;
  DownloadBegin = $0002;
  DownloadEnd = $0004;
  DownloadTypeClm = 2;
  DefaultScanChannelTime = 40;
  DefaultScanUnassociatedTime = 40;
  JoinPreferenceRssiDelta = 4;
  JoinPreferenceRssi = 1;
  JoinPreferenceRssiBoost = 8;
  BandFiveGigahertz = 1;
  { cyw/fwil_types.h. }
  EventMessagesExtendedVersion = 1;
  EventMessagesExtendedSetMask = 3;
  EscanRequestVersion = 1;
  EscanActionStart = 1;
  EscanSyncId = $1234;
  BssTypeAny = 2;
  ScanTypeActive = 0;
  ChanspecChannelMask = $00FF;
  ChanspecBandMask = $C000;
  ChanspecBand5Gigahertz = $C000;

  { bcmsdh.c's brcmf_sdmmc_ids. }
  DeviceIds: array[0..24] of TSdioDeviceId = (
    (InterfaceClass: SdioAnyClass; Vendor: SdioVendorBroadcom; Device: SdioDevice43143; DriverData: 0),
    (InterfaceClass: SdioAnyClass; Vendor: SdioVendorBroadcom; Device: SdioDevice43241; DriverData: 0),
    (InterfaceClass: SdioAnyClass; Vendor: SdioVendorBroadcom; Device: SdioDevice4329; DriverData: 0),
    (InterfaceClass: SdioAnyClass; Vendor: SdioVendorBroadcom; Device: SdioDevice4330; DriverData: 0),
    (InterfaceClass: SdioAnyClass; Vendor: SdioVendorBroadcom; Device: SdioDevice4334; DriverData: 0),
    (InterfaceClass: SdioAnyClass; Vendor: SdioVendorBroadcom; Device: SdioDevice43340; DriverData: 0),
    (InterfaceClass: SdioAnyClass; Vendor: SdioVendorBroadcom; Device: SdioDevice43341; DriverData: 0),
    (InterfaceClass: SdioAnyClass; Vendor: SdioVendorBroadcom; Device: SdioDevice43362; DriverData: 0),
    (InterfaceClass: SdioAnyClass; Vendor: SdioVendorBroadcom; Device: SdioDevice43364; DriverData: 0),
    (InterfaceClass: SdioAnyClass; Vendor: SdioVendorBroadcom; Device: SdioDevice4335_4339; DriverData: 0),
    (InterfaceClass: SdioAnyClass; Vendor: SdioVendorBroadcom; Device: SdioDevice4339; DriverData: 0),
    (InterfaceClass: SdioAnyClass; Vendor: SdioVendorBroadcom; Device: SdioDevice43430; DriverData: 1),
    (InterfaceClass: SdioAnyClass; Vendor: SdioVendorBroadcom; Device: SdioDevice43439; DriverData: 0),
    (InterfaceClass: SdioAnyClass; Vendor: SdioVendorBroadcom; Device: SdioDevice4345; DriverData: 1),
    (InterfaceClass: SdioAnyClass; Vendor: SdioVendorBroadcom; Device: SdioDevice43455; DriverData: 1),
    (InterfaceClass: SdioAnyClass; Vendor: SdioVendorBroadcom; Device: SdioDevice4354; DriverData: 0),
    (InterfaceClass: SdioAnyClass; Vendor: SdioVendorBroadcom; Device: SdioDevice4356; DriverData: 0),
    (InterfaceClass: SdioAnyClass; Vendor: SdioVendorBroadcom; Device: SdioDevice4359; DriverData: 0),
    (InterfaceClass: SdioAnyClass; Vendor: SdioVendorBroadcom; Device: SdioDevice43751; DriverData: 0),
    (InterfaceClass: SdioAnyClass; Vendor: SdioVendorBroadcom; Device: SdioDevice43752; DriverData: 0),
    (InterfaceClass: SdioAnyClass; Vendor: SdioVendorBroadcom; Device: SdioDeviceCypress4373; DriverData: 1),
    (InterfaceClass: SdioAnyClass; Vendor: SdioVendorBroadcom; Device: SdioDeviceCypress43012; DriverData: 1),
    (InterfaceClass: SdioAnyClass; Vendor: SdioVendorBroadcom; Device: SdioDeviceCypress89359; DriverData: 1),
    (InterfaceClass: SdioAnyClass; Vendor: SdioVendorCypress; Device: SdioDeviceCypress43439Cypress; DriverData: 1),
    (InterfaceClass: 0; Vendor: 0; Device: 0; DriverData: 0));

type
  PBroadcomDevice = ^TBroadcomDevice;
  TBroadcomDevice = record
    Bus: TBroadcomSdioBus;
    Protocol: TBroadcomProtocol;
    Function2: PSdioFunction;
    TreeNode: LongInt;
    Wake: TEvent;
    FileArrived: TEvent;
    Stopping: Boolean;
    Running: Boolean;
    Ended: TEvent;
    Thread: PThread;
    Wireless: PWirelessDevice;
    Address: TWirelessAddress;
    HasPlatformAddress: Boolean;
    Board: array[0..MaximumBoardBytes - 1] of Char;
    Names: TBroadcomFirmwareNames;
    FileData: PByte;
    FileSize: QWord;
    FileIndex: LongInt;
    FirmwareVersion: array[0..31] of Char;
    Scanning: Boolean;
    { bcmsdh.c's fw_vend: the CYW firmware (cyw/core.c's event codes
      and event_msgs_ext). }
    CypressFirmware: Boolean;
    { One firmware command at a time (bcdc.c's callers hold the RTNL). }
    CommandLock: TMutex;
    { Whoever holds it runs the bus's DPC: the bus thread, or a command's
      wait when the bus thread is elsewhere. }
    DpcLock: TMutex;
  end;

var
  Driver: TSdioDriver;

procedure Say(Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('brcmfmac');
  DebugWriteLine(Text);
  DebugEndMessage;
end;

procedure SayWith(Text, Detail: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('brcmfmac');
  DebugWrite(Text);
  if Detail <> nil then
    DebugWrite(Detail);
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure SayNumber(Text: PChar; Value: Int64);
begin
  DebugBeginMessage;
  DebugWriteTag('brcmfmac');
  DebugWrite(Text);
  DebugWriteSignedDecimal(Value);
  DebugWriteLine('');
  DebugEndMessage;
end;

{ --- The bus's hooks ------------------------------------------------------------------------------- }

procedure WakeBusThread(Context: Pointer);
begin
  SignalEvent(PBroadcomDevice(Context)^.Wake);
end;

{ A control request's wait: the DPC run in place while no one else runs
  it (the preinit commands come from the bus thread, before its loop);
  otherwise the bus thread is woken and the flag polled. }
function WaitForBus(Context: Pointer; Flag: PBoolean; Wanted: Boolean; Milliseconds: LongWord): Boolean;
var
  Device: PBroadcomDevice;
  Deadline: QWord;
begin
  Device := PBroadcomDevice(Context);
  Deadline := UptimeMilliseconds + Milliseconds;
  while Flag^ <> Wanted do
  begin
    if UptimeMilliseconds > Deadline then
      Exit(False);
    if Device^.Running and TryAcquireMutex(Device^.DpcLock) then
    begin
      PollSdioBus(@Device^.Bus);
      RunSdioBusDpc(@Device^.Bus);
      ReleaseMutex(Device^.DpcLock);
      if Flag^ <> Wanted then
        SleepMilliseconds(1);
    end
    else
    begin
      SignalEvent(Device^.Wake);
      SleepMilliseconds(1);
    end;
  end;
  Result := True;
end;

function SendControl(Context: Pointer; Frame: PByte; Length: LongWord): LongInt;
begin
  Result := SdioBusSendControl(@PBroadcomDevice(Context)^.Bus, Frame, Length);
end;

function ReceiveControl(Context: Pointer; Buffer: PByte; Capacity: LongWord): LongInt;
begin
  Result := SdioBusReceiveControl(@PBroadcomDevice(Context)^.Bus, Buffer, Capacity);
end;

procedure LockCommands(Context: Pointer);
begin
  AcquireMutex(PBroadcomDevice(Context)^.CommandLock);
end;

procedure UnlockCommands(Context: Pointer);
begin
  ReleaseMutex(PBroadcomDevice(Context)^.CommandLock);
end;

function GetLe16(Bytes: PByte): Word; inline;
begin
  Result := Bytes[0] or (Word(Bytes[1]) shl 8);
end;

function GetLe32(Bytes: PByte): LongWord; inline;
begin
  Result := Bytes[0] or (LongWord(Bytes[1]) shl 8) or (LongWord(Bytes[2]) shl 16) or (LongWord(Bytes[3]) shl 24);
end;

procedure PutLe32(Bytes: PByte; Value: LongWord); inline;
begin
  Bytes[0] := Value and $FF;
  Bytes[1] := (Value shr 8) and $FF;
  Bytes[2] := (Value shr 16) and $FF;
  Bytes[3] := Value shr 24;
end;

{ cfg80211's brcmf_inform_single_bss: a probe response made of the BSS
  info for the wireless layer's BSS table. }
procedure InformBss(Device: PBroadcomDevice; Info: PByte; Length: LongWord);
var
  Frame: array[0..2047] of Byte;
  Chanspec: Word;
  Channel, Frequency, IeOffset, IeLength: LongWord;
  Receive: TWirelessReceiveInfo;
  Used: Integer;
begin
  if (Device^.Wireless = nil) or (Length < $80) then
    Exit;
  IeOffset := GetLe16(Info + $74);
  IeLength := GetLe32(Info + $78);
  if (IeOffset + IeLength > Length) or (IeLength + 36 > SizeOf(Frame)) then
    Exit;
  Chanspec := GetLe16(Info + $48);
  Channel := Info[$58];
  if Channel = 0 then
    Channel := Chanspec and ChanspecChannelMask;
  if (Chanspec and ChanspecBandMask) = ChanspecBand5Gigahertz then
    Frequency := 5000 + Channel * 5
  else if Channel = 14 then
    Frequency := 2484
  else
    Frequency := 2407 + Channel * 5;
  ZeroMemory(@Frame[0], 36);
  Frame[0] := $50;
  MoveMemory(@Frame[4], @Device^.Address[0], 6);
  MoveMemory(@Frame[10], @Info[8], 6);
  MoveMemory(@Frame[16], @Info[8], 6);
  Frame[32] := Info[$0E];
  Frame[33] := Info[$0F];
  Frame[34] := Info[$10];
  Frame[35] := Info[$11];
  MoveMemory(@Frame[36], @Info[IeOffset], IeLength);
  Used := 36 + Integer(IeLength);
  ZeroMemory(@Receive, SizeOf(Receive));
  Receive.Frequency := Frequency;
  Receive.SignalDbm := SmallInt(GetLe16(Info + $4E));
  WirelessFrameReceived(Device^.Wireless, @Frame[0], Used, Receive);
end;

procedure HandleEvent(Device: PBroadcomDevice; const Event: TBroadcomEvent);
var
  Count, Index: LongWord;
  Info: PByte;
  Left, InfoLength: LongWord;
begin
  case Event.Code of
    EventEscanResult:
      begin
        if Event.Status = EventStatusPartial then
        begin
          if Event.DataLength < $0C then
            Exit;
          Count := GetLe16(Event.Data + $0A);
          Info := Event.Data + $0C;
          Left := Event.DataLength - $0C;
          Index := 0;
          while (Index < Count) and (Left >= $80) do
          begin
            InfoLength := GetLe32(Info + 4);
            if (InfoLength < $80) or (InfoLength > Left) then
              Break;
            InformBss(Device, Info, InfoLength);
            Inc(Info, InfoLength);
            Dec(Left, InfoLength);
            Inc(Index);
          end;
        end
        else if Device^.Scanning then
        begin
          Device^.Scanning := False;
          if Device^.Wireless <> nil then
            WirelessScanFinished(Device^.Wireless, Event.Status <> EventStatusSuccess);
        end;
      end;
  end;
end;

procedure ReceiveFromBus(Context: Pointer; Frame: PByte; Length: Integer; IsEvent: Boolean);
var
  Device: PBroadcomDevice;
  Offset, InterfaceIndex: Integer;
  Event: TBroadcomEvent;
begin
  Device := PBroadcomDevice(Context);
  Offset := PullBcdcHeader(Frame, Length, InterfaceIndex);
  if Offset < 0 then
    Exit;
  if IsEvent and ParseEvent(Frame + Offset, Length - Offset, Event) then
    HandleEvent(Device, Event);
  { Data frames: the station's data path is not ported yet. }
end;

{ --- Firmware files -------------------------------------------------------------------------------- }

procedure FileChosen(Context: Pointer; Data: PByte; Size: QWord; NameIndex: LongInt);
var
  Device: PBroadcomDevice;
begin
  Device := PBroadcomDevice(Context);
  Device^.FileData := Data;
  Device^.FileSize := Size;
  Device^.FileIndex := NameIndex;
  SignalEvent(Device^.FileArrived);
end;

{ brcmf_fw_request_firmware: the board's name first, then the plain
  one. }
function FetchFile(Device: PBroadcomDevice; BoardName, Name: PChar; Optional: Boolean; out Data: PByte;
  out Size: QWord): Boolean;
var
  Names: array[0..1] of PChar;
  Count: LongInt;
  Flags: LongWord;
begin
  Data := nil;
  Size := 0;
  Count := 0;
  if (BoardName <> nil) and (BoardName^ <> #0) then
  begin
    Names[Count] := BoardName;
    Inc(Count);
  end;
  Names[Count] := Name;
  Inc(Count);
  Flags := 0;
  if Optional then
    Flags := FirmwareOptional;
  ResetEvent(Device^.FileArrived);
  Device^.FileData := nil;
  Device^.FileIndex := -1;
  RequestDeviceFirmware(nil, @Names[0], Count, Flags, @FileChosen, Device);
  while WaitForEventWithOptions(Device^.FileArrived, 100, False) <> WaitSignaled do
    if Device^.Stopping and (WithdrawFirmwareRequests(Device) > 0) then
      Exit(False);
  Data := Device^.FileData;
  Size := Device^.FileSize;
  Result := (Data <> nil) and (Device^.FileIndex >= 0);
  if Result then
    SayWith('loaded ', Names[Device^.FileIndex]);
end;

{ of.c: the board type and the platform's MAC address. }
procedure ReadPlatformSettings(Device: PBroadcomDevice);
var
  Tree: PDeviceTree;
  Prop: TDeviceTreeProperty;
  Text: PChar;
  Index: Integer;
  Zero: Boolean;
begin
  Device^.Board[0] := #0;
  Tree := SystemDeviceTree;
  if Tree = nil then
    Exit;
  Text := nil;
  if Device^.TreeNode >= 0 then
    Text := ReadTextProperty(Tree^, Device^.TreeNode, 'brcm,board-type');
  if (Text = nil) and FindProperty(Tree^, RootNode(Tree^), 'compatible', Prop) then
    Text := PropertyString(Prop, 0);
  MakeBoardType(Text, @Device^.Board[0], MaximumBoardBytes);
  if (Device^.TreeNode >= 0) and FindProperty(Tree^, Device^.TreeNode, 'local-mac-address', Prop) and
    (Prop.Length = 6) then
  begin
    { is_valid_ether_addr: not zero, not multicast. }
    Zero := True;
    for Index := 0 to 5 do
      if Prop.Value[Index] <> 0 then
        Zero := False;
    if not Zero and ((Prop.Value[0] and 1) = 0) then
    begin
      MoveMemory(@Device^.Address[0], Prop.Value, 6);
      Device^.HasPlatformAddress := True;
    end;
  end;
end;

{ --- Bring-up -------------------------------------------------------------------------------------- }

{ brcmf_c_download_blob for the CLM. }
function DownloadClm(Device: PBroadcomDevice; Data: PByte; Size: LongWord): LongInt;
var
  Chunk: array[0..12 + ClmChunkBytes - 1] of Byte;
  Flag: Word;
  Offset, Piece: LongWord;
  Status: LongInt;
begin
  Flag := DownloadBegin;
  Offset := 0;
  Result := 0;
  repeat
    if Size - Offset > ClmChunkBytes then
      Piece := ClmChunkBytes
    else
    begin
      Piece := Size - Offset;
      Flag := Flag or DownloadEnd;
    end;
    ZeroMemory(@Chunk, SizeOf(Chunk));
    Chunk[0] := (Flag or (DownloadHandlerVersion shl DownloadFlagVersionShift)) and $FF;
    Chunk[1] := (Flag or (DownloadHandlerVersion shl DownloadFlagVersionShift)) shr 8;
    Chunk[2] := DownloadTypeClm;
    Chunk[3] := 0;
    PutLe32(@Chunk[4], Piece);
    PutLe32(@Chunk[8], 0);
    MoveMemory(@Chunk[12], @Data[Offset], Piece);
    Result := SetVariable(@Device^.Protocol, 'clmload', @Chunk[0], 12 + Piece);
    Flag := Flag and not Word(DownloadBegin);
    Inc(Offset, Piece);
  until (Offset >= Size) or (Result <> 0);
  if Result <> 0 then
  begin
    if GetVariableInteger(@Device^.Protocol, 'clmload_status', Status) = 0 then
      SayNumber('clmload failed, clmload_status ', Status)
    else
      Say('clmload failed');
    Result := -5;
  end;
end;

{ brcmf_c_preinit_dcmds. }
function PreinitializeFirmware(Device: PBroadcomDevice; Clm: PByte; ClmSize: LongWord): Boolean;
var
  Buffer: array[0..DcmdSmallBytes - 1] of Byte;
  Mask: array[0..CypressEventMaskBytes - 1] of Byte;
  Extended: array[0..4 + CypressEventMaskBytes - 1] of Byte;
  Preference: array[0..7] of Byte;
  Index, Last: Integer;
  Value: LongInt;
begin
  Result := False;
  { brcmf_sdio_bus_preinit: txglomalign on SDIO core 12 and later. }
  if Device^.Bus.SdioCore^.Revision < 12 then
    Value := SetVariableInteger(@Device^.Protocol, 'bus:txglom', 0)
  else
    Value := SetVariableInteger(@Device^.Protocol, 'bus:txglomalign', BusAlignment);
  if Value < 0 then
  begin
    Say('the firmware did not answer bus:txglomalign (no control path)');
    Exit;
  end;
  if Device^.HasPlatformAddress then
  begin
    if SetVariable(@Device^.Protocol, 'cur_etheraddr', @Device^.Address[0], 6) <> 0 then
    begin
      Say('setting the MAC address failed');
      Exit;
    end;
  end
  else if GetVariable(@Device^.Protocol, 'cur_etheraddr', @Device^.Address[0], 6) <> 0 then
  begin
    Say('the firmware did not answer cur_etheraddr (no control path)');
    Exit;
  end;
  ZeroMemory(@Buffer, SizeOf(Buffer));
  QueryCommand(@Device^.Protocol, CommandGetRevisionInformation, @Buffer[0], $44);
  if (Clm <> nil) and (ClmSize > 0) then
  begin
    if DownloadClm(Device, Clm, ClmSize) <> 0 then
      Exit;
  end
  else
    Say('no clm_blob available, device may have limited channels available');
  ZeroMemory(@Buffer, SizeOf(Buffer));
  if GetVariable(@Device^.Protocol, 'ver', @Buffer[0], SizeOf(Buffer)) <> 0 then
  begin
    Say('retrieving the firmware version failed');
    Exit;
  end;
  Buffer[SizeOf(Buffer) - 1] := 0;
  { The version is the last word of the first line. }
  Last := -1;
  Index := 0;
  while (Index < SizeOf(Buffer)) and (Buffer[Index] <> 0) and (Buffer[Index] <> 10) do
  begin
    if Buffer[Index] = Ord(' ') then
      Last := Index;
    Inc(Index);
  end;
  Buffer[Index] := 0;
  SayWith('firmware: ', PChar(@Buffer[0]));
  if Last >= 0 then
  begin
    Index := 0;
    while (Index < SizeOf(Device^.FirmwareVersion) - 1) and (Buffer[Last + 1 + Index] <> 0) do
    begin
      Device^.FirmwareVersion[Index] := Char(Buffer[Last + 1 + Index]);
      Inc(Index);
    end;
    Device^.FirmwareVersion[Index] := #0;
  end;
  ZeroMemory(@Buffer, SizeOf(Buffer));
  if GetVariable(@Device^.Protocol, 'clmver', @Buffer[0], SizeOf(Buffer)) = 0 then
  begin
    Buffer[SizeOf(Buffer) - 1] := 0;
    for Index := 0 to SizeOf(Buffer) - 1 do
      if Buffer[Index] = 10 then
        Buffer[Index] := Ord(' ');
    SayWith('CLM: ', PChar(@Buffer[0]));
  end;
  if SetVariableInteger(@Device^.Protocol, 'mpc', 1) <> 0 then
    Exit;
  { brcmf_c_set_joinpref_default. }
  Preference[0] := JoinPreferenceRssiDelta;
  Preference[1] := 2;
  Preference[2] := JoinPreferenceRssiBoost;
  Preference[3] := BandFiveGigahertz;
  Preference[4] := JoinPreferenceRssi;
  Preference[5] := 2;
  Preference[6] := 0;
  Preference[7] := 0;
  if SetVariable(@Device^.Protocol, 'join_pref', @Preference[0], 8) <> 0 then
    Say('Set join_pref error');
  ZeroMemory(@Mask, SizeOf(Mask));
  if GetVariable(@Device^.Protocol, 'event_msgs', @Mask[0], SizeOf(Mask)) <> 0 then
    Exit;
  Mask[EventInterface div 8] := Mask[EventInterface div 8] or (1 shl (EventInterface mod 8));
  if SetVariable(@Device^.Protocol, 'event_msgs', @Mask[0], SizeOf(Mask)) <> 0 then
  begin
    Say('Set event_msgs error');
    Exit;
  end;
  if SetCommandInteger(@Device^.Protocol, CommandSetScanChannelTime, DefaultScanChannelTime) <> 0 then
    Exit;
  if SetCommandInteger(@Device^.Protocol, CommandSetScanUnassociatedTime, DefaultScanUnassociatedTime) <> 0 then
    Exit;
  SetVariableInteger(@Device^.Protocol, 'txbf', 1);
  { brcmf_fweh_activate_events: the events handled (escan for now) and
    IF; the CYW firmware's event_msgs_ext first (cyw/core.c). }
  ZeroMemory(@Mask, SizeOf(Mask));
  Mask[EventEscanResult div 8] := Mask[EventEscanResult div 8] or (1 shl (EventEscanResult mod 8));
  Mask[EventInterface div 8] := Mask[EventInterface div 8] or (1 shl (EventInterface mod 8));
  Value := -1;
  if Device^.CypressFirmware then
  begin
    Extended[0] := EventMessagesExtendedVersion;
    Extended[1] := EventMessagesExtendedSetMask;
    Extended[2] := SizeOf(Mask);
    Extended[3] := 0;
    MoveMemory(@Extended[4], @Mask[0], SizeOf(Mask));
    Value := SetVariable(@Device^.Protocol, 'event_msgs_ext', @Extended[0], SizeOf(Extended));
  end;
  if (Value <> 0) and (SetVariable(@Device^.Protocol, 'event_msgs', @Mask[0], SizeOf(Mask)) <> 0) then
    Say('Set event_msgs error');
  { brcmf_config_dongle: infrastructure mode, the interface up. }
  SetCommandInteger(@Device^.Protocol, CommandSetInfrastructure, 1);
  Value := 0;
  Result := SetCommand(@Device^.Protocol, CommandUp, @Value, 4) = 0;
end;

{ --- The wireless layer's routines ----------------------------------------------------------------- }

function StartScan(Context: Pointer; const Request: TWirelessScanRequest): Boolean;
var
  Device: PBroadcomDevice;
  Parameters: array[0..$54 - 1] of Byte;
  Length: Integer;
begin
  Device := PBroadcomDevice(Context);
  { brcmf_escan_prep with no channels (the firmware's own list). }
  ZeroMemory(@Parameters, SizeOf(Parameters));
  PutLe32(@Parameters[0], EscanRequestVersion);
  Parameters[4] := EscanActionStart;
  Parameters[6] := EscanSyncId and $FF;
  Parameters[7] := EscanSyncId shr 8;
  FillMemory(@Parameters[$2C], 6, $FF);
  Parameters[$32] := BssTypeAny;
  Parameters[$33] := ScanTypeActive;
  PutLe32(@Parameters[$34], $FFFFFFFF);
  PutLe32(@Parameters[$38], $FFFFFFFF);
  PutLe32(@Parameters[$3C], $FFFFFFFF);
  PutLe32(@Parameters[$40], $FFFFFFFF);
  PutLe32(@Parameters[$44], 0);
  if (Request.SsidCount > 0) and (Request.SsidLengths[0] > 0) then
  begin
    PutLe32(@Parameters[8], Request.SsidLengths[0]);
    MoveMemory(@Parameters[12], @Request.Ssids[0][0], Request.SsidLengths[0]);
  end;
  Length := $48;
  Device^.Scanning := True;
  Result := SetVariable(@Device^.Protocol, 'escan', @Parameters[0], Length) = 0;
  if not Result then
    Device^.Scanning := False;
end;

procedure StopScan(Context: Pointer);
begin
end;

function Join(Context: Pointer; const Request: TWirelessJoin): Boolean;
begin
  Say('joining is not ported yet (the FullMAC connect)');
  Result := False;
end;

procedure Leave(Context: Pointer);
begin
end;

function Associated(Context: Pointer; const Association: TWirelessAssociation): Boolean;
begin
  Result := False;
end;

procedure PortAuthorized(Context: Pointer; Authorized: Boolean);
begin
end;

function TransmitManagement(Context: Pointer; Frame: PByte; Length: Integer): Boolean;
begin
  Result := False;
end;

function TransmitData(Context: Pointer; Frame: PByte; Length: Integer; Flags: LongWord): Boolean;
begin
  Result := False;
end;

function SetKey(Context: Pointer; const Key: TWirelessKey): Boolean;
begin
  Result := False;
end;

procedure RemoveKeys(Context: Pointer);
begin
end;

function SetRadio(Context: Pointer; Enabled: Boolean): Boolean;
begin
  Result := True;
end;

procedure SetPowerSave(Context: Pointer; Enabled: Boolean);
begin
end;

procedure FillBand(var Band: TWirelessBand; First, Last, Step, Base: Integer; const Rates: array of Byte);
var
  Channel: Integer;
begin
  Band.ChannelCount := 0;
  Channel := First;
  while (Channel <= Last) and (Band.ChannelCount < MaximumBandChannels) do
  begin
    Band.Frequencies[Band.ChannelCount] := Base + Channel * 5;
    Inc(Band.ChannelCount);
    Inc(Channel, Step);
  end;
  Band.RateCount := Length(Rates);
  for Channel := 0 to High(Rates) do
    Band.Rates[Channel] := Rates[Channel];
end;

procedure RegisterAdapter(Device: PBroadcomDevice);
var
  Routines: TWirelessDriverRoutines;
  Capabilities: TWirelessCapabilities;
  Index: Integer;
begin
  ZeroMemory(@Routines, SizeOf(Routines));
  Routines.StartScan := @StartScan;
  Routines.StopScan := @StopScan;
  Routines.Join := @Join;
  Routines.Leave := @Leave;
  Routines.Associated := @Associated;
  Routines.PortAuthorized := @PortAuthorized;
  Routines.TransmitManagement := @TransmitManagement;
  Routines.TransmitData := @TransmitData;
  Routines.SetKey := @SetKey;
  Routines.RemoveKeys := @RemoveKeys;
  Routines.SetRadio := @SetRadio;
  Routines.SetPowerSave := @SetPowerSave;
  ZeroMemory(@Capabilities, SizeOf(Capabilities));
  FillBand(Capabilities.Bands[0], 1, 13, 1, 2407, [2, 4, 11, 22, 12, 18, 24, 36, 48, 72, 96, 108]);
  FillBand(Capabilities.Bands[1], 36, 64, 4, 5000, [12, 18, 24, 36, 48, 72, 96, 108]);
  Capabilities.MaximumScanSsids := 1;
  Index := 0;
  while (Index < SizeOf(Capabilities.FirmwareVersion) - 1) and (Device^.FirmwareVersion[Index] <> #0) do
  begin
    Capabilities.FirmwareVersion[Index] := Device^.FirmwareVersion[Index];
    Inc(Index);
  end;
  Device^.Wireless := RegisterWirelessAdapter(Routines, Device, Device^.Address, 'Broadcom FullMAC (brcmfmac)',
    Capabilities);
end;

{ --- The chip's thread ----------------------------------------------------------------------------- }

function BringUp(Device: PBroadcomDevice): Boolean;
var
  Code, Nvram, Clm: PByte;
  CodeSize, NvramSize, ClmSize: QWord;
  Stripped: PByte;
  StrippedSize: LongWord;
  Address: PByte;
  Error: LongInt;
begin
  Result := False;
  Error := ProbeSdioBus(@Device^.Bus, Device^.Function2);
  if Error <> 0 then
  begin
    SayWith('probe failed: ', Device^.Bus.Failure);
    Exit;
  end;
  DebugBeginMessage;
  DebugWriteTag('brcmfmac');
  DebugWrite('chip ');
  DebugWrite(@Device^.Bus.Chip.Name[0]);
  DebugWrite(', RAM ');
  DebugWriteHex(Device^.Bus.Chip.RamSize, 1);
  DebugWrite(' bytes at ');
  DebugWriteHex(Device^.Bus.Chip.RamBase, 1);
  DebugWrite(', ');
  DebugWriteDecimal(Device^.Bus.Chip.CoreCount);
  DebugWriteLine(' cores');
  DebugEndMessage;
  ReadPlatformSettings(Device);
  if not MakeSdioFirmwareNames(Device^.Bus.Chip.Chip, Device^.Bus.Chip.ChipRevision, @Device^.Board[0],
    Device^.Names) then
  begin
    SayWith('Unknown chip ', @Device^.Bus.Chip.Name[0]);
    Exit;
  end;
  SayWith('using ', @Device^.Names.Base[0]);
  if not FetchFile(Device, @Device^.Names.BoardCode[0], @Device^.Names.Code[0], False, Code, CodeSize) then
  begin
    SayWith('no firmware file: ', @Device^.Names.Code[0]);
    Exit;
  end;
  if not FetchFile(Device, @Device^.Names.BoardNvram[0], @Device^.Names.Nvram[0], False, Nvram, NvramSize) then
  begin
    SayWith('no NVRAM file: ', @Device^.Names.Nvram[0]);
    ReleaseFirmware(Code);
    Exit;
  end;
  FetchFile(Device, @Device^.Names.BoardClm[0], @Device^.Names.Clm[0], True, Clm, ClmSize);
  Stripped := AllocateKernelMemory(NvramSize + 128);
  Address := nil;
  if Device^.HasPlatformAddress then
    Address := @Device^.Address[0];
  StrippedSize := 0;
  if Stripped <> nil then
    StrippedSize := StripNvram(Nvram, NvramSize, Address, Stripped, NvramSize + 128);
  ReleaseFirmware(Nvram);
  if StrippedSize = 0 then
  begin
    Say('the NVRAM file has no entries');
    ReleaseFirmware(Code);
    if Clm <> nil then
      ReleaseFirmware(Clm);
    FreeKernelMemory(Stripped);
    Exit;
  end;
  Error := StartSdioBus(@Device^.Bus, Code, CodeSize, Stripped, StrippedSize);
  ReleaseFirmware(Code);
  FreeKernelMemory(Stripped);
  if Error <> 0 then
  begin
    SayWith('firmware bring-up failed: ', Device^.Bus.Failure);
    if Clm <> nil then
      ReleaseFirmware(Clm);
    Exit;
  end;
  Say('firmware running, function 2 ready');
  PreinitializeSdioBus(@Device^.Bus);
  Device^.Running := True;
  Result := PreinitializeFirmware(Device, Clm, ClmSize);
  if Clm <> nil then
    ReleaseFirmware(Clm);
  if not Result then
  begin
    Say('the firmware''s first commands failed');
    Exit;
  end;
  DebugBeginMessage;
  DebugWriteTag('brcmfmac');
  DebugWrite('address ');
  DebugWriteHex(Device^.Address[0], 2);
  DebugWrite(':');
  DebugWriteHex(Device^.Address[1], 2);
  DebugWrite(':');
  DebugWriteHex(Device^.Address[2], 2);
  DebugWrite(':');
  DebugWriteHex(Device^.Address[3], 2);
  DebugWrite(':');
  DebugWriteHex(Device^.Address[4], 2);
  DebugWrite(':');
  DebugWriteHex(Device^.Address[5], 2);
  DebugWriteLine('');
  DebugEndMessage;
  RegisterAdapter(Device);
end;

procedure RunChip(Context: Pointer);
var
  Device: PBroadcomDevice;
begin
  Device := PBroadcomDevice(Context);
  if BringUp(Device) then
    while not Device^.Stopping do
    begin
      WaitForEventWithOptions(Device^.Wake, WatchdogMilliseconds, False);
      if Device^.Stopping then
        Break;
      AcquireMutex(Device^.DpcLock);
      if not SdioHostHasInterrupt(Device^.Bus.Card^.Host) then
        PollSdioBus(@Device^.Bus);
      while Device^.Bus.DpcTriggered and not Device^.Stopping do
        RunSdioBusDpc(@Device^.Bus);
      ReleaseMutex(Device^.DpcLock);
    end;
  Device^.Running := False;
  SignalEvent(Device^.Ended);
end;

{ --- The SDIO driver ------------------------------------------------------------------------------- }

function Probe(Func: PSdioFunction; Id: PSdioDeviceId): Boolean;
var
  Device: PBroadcomDevice;
begin
  { Function 1 is taken and left alone; anything but 2 is not ours. }
  if Func^.Number = 1 then
    Exit(True);
  if Func^.Number <> 2 then
    Exit(False);
  Result := False;
  Device := AllocateZeroedKernelMemory(SizeOf(TBroadcomDevice));
  if Device = nil then
    Exit;
  Device^.Function2 := Func;
  Device^.CypressFirmware := Id^.DriverData = 1;
  { The DT node is function 1's (wifi@1). }
  Device^.TreeNode := Func^.Card^.Functions[1].TreeNode;
  Device^.Bus.Receive := @ReceiveFromBus;
  Device^.Bus.Wake := @WakeBusThread;
  Device^.Bus.Wait := @WaitForBus;
  Device^.Bus.UpperContext := Device;
  Device^.Protocol.Context := Device;
  Device^.Protocol.SendControl := @SendControl;
  Device^.Protocol.ReceiveControl := @ReceiveControl;
  Device^.Protocol.Lock := @LockCommands;
  Device^.Protocol.Unlock := @UnlockCommands;
  InitializeMutex(Device^.CommandLock);
  InitializeMutex(Device^.DpcLock);
  InitializeEvent(Device^.Wake, EventKindSynchronization, False);
  InitializeEvent(Device^.FileArrived, EventKindNotification, False);
  InitializeEvent(Device^.Ended, EventKindNotification, False);
  Func^.DriverContext := Device;
  Device^.Thread := CreateSystemThread(@RunChip, Device, 12, 'brcmfmac', True, 256 * 1024);
  if Device^.Thread = nil then
  begin
    Func^.DriverContext := nil;
    FreeKernelMemory(Device);
    Exit;
  end;
  Result := True;
end;

procedure Remove(Func: PSdioFunction);
var
  Device: PBroadcomDevice;
begin
  if Func^.Number <> 2 then
    Exit;
  Device := PBroadcomDevice(Func^.DriverContext);
  if Device = nil then
    Exit;
  Device^.Stopping := True;
  SignalEvent(Device^.Wake);
  WaitForEventWithOptions(Device^.Ended, 10000, False);
  if Device^.Bus.Card <> nil then
    StopSdioBus(@Device^.Bus);
  Func^.DriverContext := nil;
end;

procedure RegisterBroadcomWirelessDriver;
begin
  Driver.Name := 'brcmfmac';
  Driver.Ids := @DeviceIds[0];
  Driver.Probe := @Probe;
  Driver.Remove := @Remove;
  RegisterSdioDriver(@Driver);
end;

end.
