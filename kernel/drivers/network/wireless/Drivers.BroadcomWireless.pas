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
  the event mask, the scan times, txbf), feature.c, and the station of
  cfg80211.c (BroadcomWireless.Station): escan with the stack's channels
  and SSIDs (each result handed up as a probe response made of the BSS
  info, as cfg80211_inform_bss_data does), the connect, the keys, power
  save, the firmware's connect events, and the CYW firmware's external
  SAE.

  The 802.11 layer drives it as a FullMAC adapter (its Connect,
  Disconnect and ExternalAuthenticationDone extensions, the
  WirelessConnectDone, WirelessRoamed, WirelessDisconnected and
  WirelessExternalAuthenticationRequested reports), as cfg80211 drives
  brcmfmac. The data path: the layer's 802.11 data frames become the
  802.3 frames the firmware takes (with their BCDC header and the QoS
  priority) and the firmware's 802.3 frames become 802.11 data frames
  from the access point; the firmware decrypted them.

  One thread per chip: the probe, the firmware download and bring-up,
  then the bus's DPC, woken by the in-band SDIO interrupt (or polled
  every 10 ms as the watchdog does), the control requests, and the
  event worker (fweh.c's): events are queued by the DPC and handled
  after it, so their handlers can send commands.

  fwsignal.c: Linux's default fcmode is BRCMF_FWS_FCMODE_NONE and SDIO
  does not ask for the queue (always_use_fws_queue is USB's), so
  brcmf_fws_attach only sets avoid_queueing: frames go straight to the
  bus and the received frames' signals (if any) are skipped by their
  BCDC data offset.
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
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.DeviceManager,
  Runtime.Atomic,
  Wireless.Definitions,
  Wireless.Adapters,
  Wireless.Devices,
  BroadcomWireless.Chip,
  BroadcomWireless.Firmware,
  BroadcomWireless.SdioBus,
  BroadcomWireless.Protocol,
  BroadcomWireless.Station;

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
  { The event worker's queue (fweh's event_q). }
  EventQueueCapacity = 32;
  MaximumEventBytes = 4096;
  MaximumWirelessDataBytes = 2048 + 64;
  HeldFrameCapacity = 4;
  { core.c's MAX_WAIT_FOR_8021X_TX. }
  EapolWaitMilliseconds = 950;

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
  TQueuedEvent = record
    Length: Integer;
    Bytes: array[0..MaximumEventBytes - 1] of Byte;
  end;
  TEventQueue = array[0..EventQueueCapacity - 1] of TQueuedEvent;
  PEventQueue = ^TEventQueue;

  THeldFrame = record
    Length: Integer;
    Bytes: array[0..MaximumWirelessDataBytes - 1] of Byte;
  end;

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
    { cfg80211.c's station. }
    Station: TBroadcomStation;
    { The events for the worker: the DPC adds, the chip's thread takes. }
    Events: PEventQueue;
    EventHead: LongWord;
    EventTail: LongWord;
    EventsDropped: LongWord;
    { The connection's channel, SSID, keys and held EAPOL. }
    Frequency: LongWord;
    SsidLength: Integer;
    Ssid: array[0..31] of Byte;
    PairwiseKeyInstalled: Boolean;
    GroupKeyInstalled: Boolean;
    Holding: Boolean;
    DeliverHeld: Boolean;
    HeldCount: Integer;
    Held: array[0..HeldFrameCapacity - 1] of THeldFrame;
    { The bus queue's tail after the last EAPOL frame (pend_8021x_cnt). }
    EapolPending: Boolean;
    LastEapolSlot: LongWord;
    ManagementCookie: LongWord;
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

{ --- Events and the data path ---------------------------------------------------------------------- }

{ cfg80211's brcmf_inform_single_bss: a probe response made of the BSS
  info for the wireless layer's BSS table. }
procedure InformBss(Device: PBroadcomDevice; Info: PByte; Length: LongWord);
var
  Frame: array[0..2047] of Byte;
  Chanspec: Word;
  Channel, IeOffset, IeLength: LongWord;
  FiveGigahertz: Boolean;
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
  DecodeChanspec(Device^.Station.IoType, Chanspec, Channel, FiveGigahertz);
  if Info[$58] <> 0 then
    Channel := Info[$58];
  ZeroMemory(@Frame, 36);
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
  Receive.Frequency := ChannelFrequency(Channel, FiveGigahertz);
  Receive.SignalDbm := SmallInt(GetLe16(Info + $4E));
  WirelessFrameReceived(Device^.Wireless, @Frame[0], Used, Receive);
end;

procedure HandleEscan(Device: PBroadcomDevice; const Event: TBroadcomEvent);
var
  Count, Index: LongWord;
  Info: PByte;
  Left, InfoLength: LongWord;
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

{ The event worker (fweh.c's brcmf_fweh_event_worker): on the chip's
  thread, outside the DPC, so handlers may send commands. }
procedure HandleEvent(Device: PBroadcomDevice; const Event: TBroadcomEvent);
begin
  if Event.Code = EventEscanResult then
    HandleEscan(Device, Event)
  else
    StationHandleEvent(@Device^.Station, Event);
end;

{ brcmf_fweh_process_event: the event copied for the worker (the DPC
  holds the bus; a handler's commands would wait for it). }
procedure QueueEvent(Device: PBroadcomDevice; Frame: PByte; Length: Integer);
var
  Slot: ^TQueuedEvent;
begin
  if (Length <= 0) or (Length > MaximumEventBytes) then
    Exit;
  if Device^.EventTail - Device^.EventHead >= EventQueueCapacity then
  begin
    Inc(Device^.EventsDropped);
    Exit;
  end;
  Slot := @Device^.Events^[Device^.EventTail mod EventQueueCapacity];
  Slot^.Length := Length;
  MoveMemory(@Slot^.Bytes[0], Frame, Length);
  FullMemoryBarrier;
  Inc(Device^.EventTail);
end;

procedure DeliverHeldFrames(Device: PBroadcomDevice); forward;

procedure DrainEvents(Device: PBroadcomDevice);
var
  Slot: ^TQueuedEvent;
  Event: TBroadcomEvent;
begin
  while Device^.EventHead <> Device^.EventTail do
  begin
    Slot := @Device^.Events^[Device^.EventHead mod EventQueueCapacity];
    if ParseEvent(@Slot^.Bytes[0], Slot^.Length, Event) then
      HandleEvent(Device, Event);
    FullMemoryBarrier;
    Inc(Device^.EventHead);
    if Device^.DeliverHeld then
    begin
      AcquireMutex(Device^.DpcLock);
      DeliverHeldFrames(Device);
      ReleaseMutex(Device^.DpcLock);
    end;
  end;
end;

function IsGroupAddress(Address: PByte): Boolean; inline;
begin
  Result := (Address[0] and 1) <> 0;
end;

{ brcmf_netif_rx: the 802.3 frame handed up as the 802.11 data frame
  the layer takes. }
procedure DeliverData(Device: PBroadcomDevice; Ethernet: PByte; Length: Integer);
var
  Frame: array[0..MaximumWirelessDataBytes - 1] of Byte;
  Used: Integer;
  Protected: Boolean;
  Receive: TWirelessReceiveInfo;
begin
  if (Device^.Wireless = nil) or (Length < 14) then
    Exit;
  if IsGroupAddress(Ethernet) then
    Protected := Device^.GroupKeyInstalled
  else
    Protected := Device^.PairwiseKeyInstalled;
  Used := EthernetToWireless(Ethernet, Length, @Device^.Station.Bssid[0], Protected, @Frame[0], SizeOf(Frame));
  if Used <= 0 then
    Exit;
  ZeroMemory(@Receive, SizeOf(Receive));
  Receive.Frequency := Device^.Frequency;
  { The firmware decrypted and checked it. }
  if Protected then
    Receive.Flags := ReceiveDecrypted or ReceiveReplayChecked;
  WirelessFrameReceived(Device^.Wireless, @Frame[0], Used, Receive);
end;

procedure DeliverHeldFrames(Device: PBroadcomDevice);
var
  Index: Integer;
begin
  Device^.DeliverHeld := False;
  Device^.Holding := False;
  for Index := 0 to Device^.HeldCount - 1 do
    DeliverData(Device, @Device^.Held[Index].Bytes[0], Device^.Held[Index].Length);
  Device^.HeldCount := 0;
end;

procedure ReceiveFromBus(Context: Pointer; Frame: PByte; Length: Integer; IsEvent: Boolean);
var
  Device: PBroadcomDevice;
  Offset, InterfaceIndex: Integer;
  Payload: PByte;
begin
  Device := PBroadcomDevice(Context);
  { brcmf_proto_bcdc_hdrpull with brcmf_fws_hdrpull: the BCDC header and
    the signals after it (no fwsignal: skipped). }
  Offset := PullBcdcHeader(Frame, Length, InterfaceIndex);
  if Offset < 0 then
    Exit;
  Payload := Frame + Offset;
  Dec(Length, Offset);
  { brcmf_rx_frame: events (ETH_P_LINK_CTL) go to fweh, whichever channel
    they came on; not to the stack. }
  if (Length >= 14) and (Payload[12] = EthernetTypeLinkControl shr 8) and
    (Payload[13] = EthernetTypeLinkControl and $FF) then
  begin
    QueueEvent(Device, Payload, Length);
    SignalEvent(Device^.Wake);
    Exit;
  end;
  if IsEvent or (InterfaceIndex <> 0) then
    Exit;
  { The EAPOL that comes right behind the association, before the
    firmware's SET_SSID event reached the layer: held until it has
    (WirelessConnectDone first, as a SoftMAC's association response is
    before its EAPOL). }
  if Device^.Holding then
  begin
    if Device^.HeldCount < HeldFrameCapacity then
    begin
      Device^.Held[Device^.HeldCount].Length := Length;
      MoveMemory(@Device^.Held[Device^.HeldCount].Bytes[0], Payload, Length);
      Inc(Device^.HeldCount);
    end;
    Exit;
  end;
  DeliverData(Device, Payload, Length);
end;

{ --- The station's reports (cfg80211's) ------------------------------------------------------------ }

procedure StationConnectDone(Context: Pointer; Status: Word; Bssid: PByte; Response: PByte; ResponseLength: Integer);
var
  Device: PBroadcomDevice;
  Address: TWirelessAddress;
begin
  Device := PBroadcomDevice(Context);
  MoveMemory(@Address[0], Bssid, 6);
  if Status = 0 then
    SayWith('connected', nil)
  else
    SayNumber('the firmware''s join failed, status ', Status);
  if Device^.Wireless <> nil then
    WirelessConnectDone(Device^.Wireless, Status, Address, Response, ResponseLength);
  { The frames held for it follow (dropped if it failed). }
  if Status <> 0 then
    Device^.HeldCount := 0;
  Device^.DeliverHeld := True;
end;

procedure StationRoamed(Context: Pointer; Bssid: PByte; Response: PByte; ResponseLength: Integer);
var
  Device: PBroadcomDevice;
  Address: TWirelessAddress;
begin
  Device := PBroadcomDevice(Context);
  MoveMemory(@Address[0], Bssid, 6);
  Device^.PairwiseKeyInstalled := False;
  Device^.GroupKeyInstalled := False;
  if Device^.Wireless <> nil then
    WirelessRoamed(Device^.Wireless, Address, Response, ResponseLength);
end;

procedure StationDisconnected(Context: Pointer; Reason: Word; LocallyGenerated: Boolean);
var
  Device: PBroadcomDevice;
begin
  Device := PBroadcomDevice(Context);
  SayNumber('the link went down, reason ', Reason);
  Device^.PairwiseKeyInstalled := False;
  Device^.GroupKeyInstalled := False;
  if Device^.Wireless <> nil then
    WirelessDisconnected(Device^.Wireless, Reason, LocallyGenerated);
end;

procedure StationExternalAuthentication(Context: Pointer; Bssid: PByte);
var
  Device: PBroadcomDevice;
  Address: TWirelessAddress;
begin
  Device := PBroadcomDevice(Context);
  MoveMemory(@Address[0], Bssid, 6);
  if Device^.Wireless <> nil then
    WirelessExternalAuthenticationRequested(Device^.Wireless, Address);
end;

procedure StationManagementFrame(Context: Pointer; Frame: PByte; Length: Integer; Frequency: LongWord);
var
  Device: PBroadcomDevice;
  Receive: TWirelessReceiveInfo;
begin
  Device := PBroadcomDevice(Context);
  if Device^.Wireless = nil then
    Exit;
  ZeroMemory(@Receive, SizeOf(Receive));
  Receive.Frequency := Frequency;
  WirelessFrameReceived(Device^.Wireless, Frame, Length, Receive);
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

const
  { The handlers cfg80211.c registers that this port has: LINK,
    DEAUTH_IND, DEAUTH, DISASSOC_IND, ASSOC_IND, REASSOC_IND, ROAM,
    MIC_ERROR, SET_SSID, IF, PSK_SUP, ESCAN_RESULT. }
  HandledEvents: array[0..11] of Byte = (EventLink, EventDeauthenticationIndication, EventDeauthentication,
    EventDisassociationIndication, EventAssociationIndication, EventReassociationIndication, EventRoam,
    EventMicError, EventSetSsid, EventInterface, EventPskSupplicant, EventEscanResult);
  CypressEvents: array[0..3] of Byte = (CypressEventExternalAuthenticationRequest,
    CypressEventExternalAuthenticationFrame, CypressEventManagementFrameStatus, CypressEventManagementFrameOffChannel);

{ brcmf_c_preinit_dcmds. }
function PreinitializeFirmware(Device: PBroadcomDevice; Clm: PByte; ClmSize: LongWord): Boolean;
var
  Buffer: array[0..DcmdSmallBytes - 1] of Byte;
  Mask: array[0..CypressEventMaskBytes - 1] of Byte;
  Extended: array[0..4 + CypressEventMaskBytes - 1] of Byte;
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
  SetDefaultJoinPreference(@Device^.Station);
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
  { brcmf_fweh_activate_events: the events with a handler (cfg80211.c's
    brcmf_register_event_handlers for the station, the CYW external
    SAE's) and IF; the CYW firmware's event_msgs_ext first
    (cyw/core.c). }
  ZeroMemory(@Mask, SizeOf(Mask));
  for Index := 0 to High(HandledEvents) do
    Mask[HandledEvents[Index] div 8] := Mask[HandledEvents[Index] div 8] or (1 shl (HandledEvents[Index] mod 8));
  if Device^.CypressFirmware then
    for Index := 0 to High(CypressEvents) do
      Mask[CypressEvents[Index] div 8] := Mask[CypressEvents[Index] div 8] or (1 shl (CypressEvents[Index] mod 8));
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

function FrequencyChannel(Frequency: LongWord; out FiveGigahertz: Boolean): LongWord;
begin
  FiveGigahertz := Frequency >= 5000;
  if Frequency = 2484 then
    Result := 14
  else if FiveGigahertz then
    Result := (Frequency - 5000) div 5
  else if Frequency > 2407 then
    Result := (Frequency - 2407) div 5
  else
    Result := 0;
end;

function StartScan(Context: Pointer; const Request: TWirelessScanRequest): Boolean;
var
  Device: PBroadcomDevice;
  Chanspecs: array[0..MaximumScanChannels - 1] of Word;
  Ssids: array[0..MaximumScanSsids - 1, 0..31] of Byte;
  SsidLengths: array[0..MaximumScanSsids - 1] of Integer;
  Count, SsidCount, Index: Integer;
  Channel: LongWord;
  FiveGigahertz: Boolean;
begin
  Device := PBroadcomDevice(Context);
  { brcmf_cfg80211_scan's request: the channels and SSIDs the stack
    gives (cfg80211 passes the wildcard SSID for an active scan). }
  Count := 0;
  for Index := 0 to Request.ChannelCount - 1 do
  begin
    Channel := FrequencyChannel(Request.Frequencies[Index], FiveGigahertz);
    if (Channel <> 0) and (Count < MaximumScanChannels) then
    begin
      Chanspecs[Count] := EncodeChanspec(Device^.Station.IoType, Channel, FiveGigahertz);
      Inc(Count);
    end;
  end;
  SsidCount := Request.SsidCount;
  if SsidCount > MaximumScanSsids then
    SsidCount := MaximumScanSsids;
  for Index := 0 to SsidCount - 1 do
  begin
    SsidLengths[Index] := Request.SsidLengths[Index];
    if SsidLengths[Index] > 32 then
      SsidLengths[Index] := 32;
    if SsidLengths[Index] > 0 then
      MoveMemory(@Ssids[Index][0], @Request.Ssids[Index][0], SsidLengths[Index]);
  end;
  { The layer's wildcard: a scan with no SSID is still active. }
  if SsidCount = 0 then
  begin
    SsidLengths[0] := 0;
    SsidCount := 1;
  end;
  Device^.Scanning := True;
  Result := StartEscan(@Device^.Station, @Chanspecs[0], Count, @Ssids[0][0], @SsidLengths[0], SsidCount) = 0;
  if not Result then
    Device^.Scanning := False;
end;

procedure StopScan(Context: Pointer);
var
  Device: PBroadcomDevice;
begin
  Device := PBroadcomDevice(Context);
  if not Device^.Scanning then
    Exit;
  Device^.Scanning := False;
  AbortEscan(@Device^.Station);
end;

function Join(Context: Pointer; const Request: TWirelessJoin): Boolean;
begin
  { The firmware joins (Connect). }
  Result := True;
end;

procedure Leave(Context: Pointer);
var
  Device: PBroadcomDevice;
begin
  Device := PBroadcomDevice(Context);
  Device^.Holding := False;
  Device^.HeldCount := 0;
  StationLinkDown(@Device^.Station);
end;

function Associated(Context: Pointer; const Association: TWirelessAssociation): Boolean;
var
  Device: PBroadcomDevice;
begin
  Device := PBroadcomDevice(Context);
  Device^.Frequency := Association.Frequency;
  Result := True;
end;

procedure PortAuthorized(Context: Pointer; Authorized: Boolean);
begin
  { Without the firmware supplicant the firmware has nothing to do. }
end;

{ brcmf_cyw_mgmt_tx for the service's SAE authentication frames;
  others are the firmware's own business. }
function TransmitManagement(Context: Pointer; Frame: PByte; Length: Integer): Boolean;
var
  Device: PBroadcomDevice;
  Deadline: QWord;
begin
  Device := PBroadcomDevice(Context);
  Result := False;
  if (Length < 24) or (Frame[0] <> $B0) or not Device^.CypressFirmware then
    Exit;
  Inc(Device^.ManagementCookie);
  if StationSendAuthenticationFrame(@Device^.Station, Frame, Length, 0, Device^.ManagementCookie) <> 0 then
  begin
    Say('the authentication frame was refused (mgmt_frame)');
    Exit;
  end;
  { MGMT_AUTH_FRAME_WAIT_TIME for the firmware's transmit status. }
  Deadline := UptimeMilliseconds + ManagementAuthenticationWaitMilliseconds;
  while not Device^.Station.ManagementTransmitDone and (UptimeMilliseconds < Deadline) and not Device^.Stopping do
  begin
    SignalEvent(Device^.Wake);
    SleepMilliseconds(2);
  end;
  Result := Device^.Station.ManagementAcknowledged;
  if not Device^.Station.ManagementTransmitDone then
    Say('TX Auth frame operation timed out');
  Device^.Station.ManagementTransmitting := False;
end;

{ brcmf_netdev_start_xmit: the 802.3 frame, its BCDC header, the bus's
  queue. Dispatch level: no waiting. }
function TransmitData(Context: Pointer; Frame: PByte; Length: Integer; Flags: LongWord): Boolean;
var
  Device: PBroadcomDevice;
  Packet: array[0..BcdcHeaderBytes + MaximumWirelessDataBytes - 1] of Byte;
  Used: Integer;
  Priority: Byte;
begin
  Device := PBroadcomDevice(Context);
  Used := WirelessToEthernet(Frame, Length, @Packet[BcdcHeaderBytes], SizeOf(Packet) - BcdcHeaderBytes, Priority);
  if Used <= 0 then
    Exit(Used = 0);
  PushBcdcHeader(@Packet[0], 0, Priority);
  Result := SdioBusSendData(@Device^.Bus, @Packet[0], BcdcHeaderBytes + Used, Priority);
  { pend_8021x_cnt: the keys wait for the EAPOL frames queued before
    them. }
  if Result and ((Flags and TransmitEapol) <> 0) then
  begin
    Device^.LastEapolSlot := Device^.Bus.TransmitTail;
    Device^.EapolPending := True;
  end;
end;

{ brcmf_netdev_wait_pend8021x (MAX_WAIT_FOR_8021X_TX). }
procedure WaitForPendingEapol(Device: PBroadcomDevice);
var
  Deadline: QWord;
begin
  if not Device^.EapolPending then
    Exit;
  Deadline := UptimeMilliseconds + EapolWaitMilliseconds;
  while (LongInt(Device^.Bus.TransmitHead - Device^.LastEapolSlot) < 0) and (UptimeMilliseconds < Deadline) and
    not Device^.Stopping do
  begin
    SignalEvent(Device^.Wake);
    SleepMilliseconds(1);
  end;
  if LongInt(Device^.Bus.TransmitHead - Device^.LastEapolSlot) < 0 then
    Say('Timed out waiting for no pending 802.1x packets');
  Device^.EapolPending := False;
end;

function SetKey(Context: Pointer; const Key: TWirelessKey): Boolean;
var
  Device: PBroadcomDevice;
  Pairwise: Boolean;
  Address: PByte;
  Error: LongInt;
begin
  Device := PBroadcomDevice(Context);
  WaitForPendingEapol(Device);
  Pairwise := Key.Kind = 1;
  Address := nil;
  if Pairwise then
    Address := @Key.Address[0];
  Error := StationAddKey(@Device^.Station, Key.KeyIndex, Pairwise, Address, Key.Cipher, @Key.Key[0], Key.KeyLength,
    @Key.ReceiveSequence[0]);
  Result := Error = 0;
  if not Result then
    SayNumber('wsec_key error ', Error)
  else if Pairwise then
    Device^.PairwiseKeyInstalled := True
  else if Key.Kind = 2 then
    Device^.GroupKeyInstalled := True;
end;

procedure RemoveKeys(Context: Pointer);
var
  Device: PBroadcomDevice;
  Index: Integer;
begin
  Device := PBroadcomDevice(Context);
  { __cfg80211_disconnected: del_key for every index. }
  for Index := 0 to MaximumDefaultKeys - 1 do
    StationDeleteKey(@Device^.Station, Index);
  Device^.PairwiseKeyInstalled := False;
  Device^.GroupKeyInstalled := False;
end;

function SetRadio(Context: Pointer; Enabled: Boolean): Boolean;
begin
  Result := True;
end;

procedure SetPowerSave(Context: Pointer; Enabled: Boolean);
var
  Device: PBroadcomDevice;
  Error: LongInt;
begin
  Device := PBroadcomDevice(Context);
  Error := StationSetPowerSave(@Device^.Station, Enabled);
  if Error <> 0 then
    SayNumber('power save: error ', Error);
end;

{ The FullMAC routines (cfg80211's connect, disconnect, external_auth). }
function Connect(Context: Pointer; const Parameters: TWirelessConnectParameters): Boolean;
var
  Device: PBroadcomDevice;
  Request: TStationConnectRequest;
  Error: LongInt;
begin
  Device := PBroadcomDevice(Context);
  ZeroMemory(@Request, SizeOf(Request));
  Request.SsidLength := Parameters.SsidLength;
  if Request.SsidLength > 32 then
    Request.SsidLength := 32;
  MoveMemory(@Request.Ssid[0], @Parameters.Ssid[0], Request.SsidLength);
  MoveMemory(@Request.Bssid[0], @Parameters.Bssid[0], 6);
  Request.HasBssid := True;
  Request.Channel := FrequencyChannel(Parameters.Frequency, Request.FiveGigahertz);
  { brcmf_set_auth_type: open, shared key, SAE, the rest automatic (the
    layer's algorithms are nl80211's). }
  case Parameters.Algorithm of
    WirelessAuthenticationOpen: Request.AuthenticationType := AuthenticationTypeOpen;
    WirelessAuthenticationSharedKey: Request.AuthenticationType := AuthenticationTypeSharedKey;
    WirelessAuthenticationSae: Request.AuthenticationType := AuthenticationTypeSae;
  else
    Request.AuthenticationType := AuthenticationTypeAutomatic;
  end;
  { The layer's AKM and cipher numbers are the RSN suite types, as the
    station's. }
  Request.Akm := Parameters.KeyManagement;
  Request.PairwiseCipher := Parameters.PairwiseCipher;
  Request.GroupCipher := Parameters.GroupCipher;
  Request.Privacy := Parameters.Privacy;
  Request.Elements := Parameters.Elements;
  Request.ElementsLength := Parameters.ElementsLength;
  Device^.SsidLength := Request.SsidLength;
  MoveMemory(@Device^.Ssid[0], @Request.Ssid[0], Request.SsidLength);
  Device^.Frequency := Parameters.Frequency;
  MoveMemory(@Device^.Station.Bssid[0], @Parameters.Bssid[0], 6);
  Device^.PairwiseKeyInstalled := False;
  Device^.GroupKeyInstalled := False;
  Device^.HeldCount := 0;
  Device^.Holding := True;
  Error := StationConnect(@Device^.Station, Request);
  Result := Error = 0;
  if not Result then
  begin
    Device^.Holding := False;
    SayNumber('the connect failed: error ', Error);
  end;
end;

procedure Disconnect(Context: Pointer; Reason: Word);
var
  Device: PBroadcomDevice;
begin
  Device := PBroadcomDevice(Context);
  Device^.Holding := False;
  Device^.HeldCount := 0;
  StationDisconnect(@Device^.Station, Reason);
end;

function ExternalAuthenticationDone(Context: Pointer; Status: Word; const Bssid: TWirelessAddress; Elements: PByte;
  ElementsLength: Integer): Boolean;
var
  Device: PBroadcomDevice;
  Pmkid: array[0..15] of Byte;
  Found: Boolean;
begin
  Device := PBroadcomDevice(Context);
  Found := (Elements <> nil) and FindPmkid(Elements, ElementsLength, @Pmkid[0]);
  if Found then
    Result := StationExternalAuthenticationDone(@Device^.Station, Status, @Bssid[0], @Device^.Ssid[0],
      Device^.SsidLength, @Pmkid[0]) = 0
  else
    Result := StationExternalAuthenticationDone(@Device^.Station, Status, @Bssid[0], @Device^.Ssid[0],
      Device^.SsidLength, nil) = 0;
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
  Extensions: TWirelessDriverExtensions;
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
  Capabilities.MaximumScanSsids := MaximumScanSsids;
  { The firmware checks replays, does BIP and watches the beacons
    (BRCMF_E_LINK, DEAUTH); it scans while associated. }
  Capabilities.Flags := CapabilityReportsBeaconLoss or CapabilityReplayCheckInHardware or
    CapabilityManagementProtectionInHardware or CapabilityBeaconProtectionInHardware or CapabilityScanWhileAssociated;
  if HasFeature(Device^.Station, FeatureMfp) then
    Capabilities.Flags := Capabilities.Flags or CapabilityProtectedManagement;
  { NL80211_FEATURE_SAE with BRCMF_FEAT_SAE_EXT (the CYW firmware's
    external SAE). }
  if Device^.CypressFirmware and HasFeature(Device^.Station, FeatureSaeExternal) then
    Capabilities.Flags := Capabilities.Flags or CapabilitySae;
  { brcmf_cipher_suites: WEP-40, WEP-104, TKIP, CCMP, and AES-CMAC with
    MFP. }
  Capabilities.Ciphers := (1 shl CipherWep40) or (1 shl CipherWep104) or (1 shl CipherTkip) or (1 shl CipherCcmp);
  if HasFeature(Device^.Station, FeatureMfp) then
    Capabilities.Ciphers := Capabilities.Ciphers or (1 shl CipherAesCmac);
  Index := 0;
  while (Index < SizeOf(Capabilities.FirmwareVersion) - 1) and (Device^.FirmwareVersion[Index] <> #0) do
  begin
    Capabilities.FirmwareVersion[Index] := Device^.FirmwareVersion[Index];
    Inc(Index);
  end;
  Device^.Wireless := RegisterWirelessAdapter(Routines, Device, Device^.Address, 'Broadcom FullMAC (brcmfmac)',
    Capabilities);
  if Device^.Wireless = nil then
    Exit;
  ZeroMemory(@Extensions, SizeOf(Extensions));
  Extensions.Connect := @Connect;
  Extensions.Disconnect := @Disconnect;
  Extensions.ExternalAuthenticationDone := @ExternalAuthenticationDone;
  SetWirelessDriverExtensions(Device^.Wireless, Extensions);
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
  Capabilities: array[0..95] of Char;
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
  { brcmf_feat_attach, brcmf_cfg80211_attach's io type, then
    brcmf_config_dongle as the interface comes up (cfg->pwr_save true,
    roaming on: brcmf_roamoff 0). }
  Device^.Station.Chip := Device^.Bus.Chip.Chip;
  AttachFeatures(@Device^.Station, @Capabilities[0], SizeOf(Capabilities));
  SayWith('features: ', @Capabilities[0]);
  if ReadIoType(@Device^.Station) <> 0 then
    Say('BRCMF_C_GET_VERSION error');
  Device^.Station.PowerSave := True;
  Device^.Station.RoamOff := False;
  MoveMemory(@Device^.Station.Address[0], @Device^.Address[0], 6);
  if ConfigureDongle(@Device^.Station) <> 0 then
    Say('the dongle''s configuration failed (power save, roaming or frame bursting)');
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
      DrainEvents(Device);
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
  Device^.Events := AllocateZeroedKernelMemory(SizeOf(TEventQueue));
  if Device^.Events = nil then
  begin
    FreeKernelMemory(Device);
    Exit;
  end;
  Device^.Station.Protocol := @Device^.Protocol;
  Device^.Station.CypressFirmware := Device^.CypressFirmware;
  Device^.Station.Hooks.Context := Device;
  Device^.Station.Hooks.ConnectDone := @StationConnectDone;
  Device^.Station.Hooks.Roamed := @StationRoamed;
  Device^.Station.Hooks.Disconnected := @StationDisconnected;
  Device^.Station.Hooks.ExternalAuthentication := @StationExternalAuthentication;
  Device^.Station.Hooks.ManagementFrame := @StationManagementFrame;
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
    FreeKernelMemory(Device^.Events);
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

var
  FunctionMatches: array[0..High(DeviceIds) + 1] of TDeviceMatch;
  FunctionDriver: TDriverDescription;

{ The SDIO function's sub-node (Drivers.Mmc.SdioBus): bound as
  brcmf_ops_sdio_probe is for each function. }
function StartFunctionNode(Node: PDeviceNode): TDeviceStartStatus;
begin
  if BindSdioFunctionNode(Node, @Driver) then
    Result := DeviceStartOk
  else
    Result := DeviceStartDeclined;
end;

function StopFunctionNode(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
begin
  UnbindSdioFunctionNode(Node);
  Result := True;
end;

procedure RemoveFunctionNode(Node: PDeviceNode);
begin
  UnbindSdioFunctionNode(Node);
end;

procedure RegisterBroadcomWirelessDriver;
begin
  Driver.Name := 'brcmfmac';
  Driver.Ids := @DeviceIds[0];
  Driver.Probe := @Probe;
  Driver.Remove := @Remove;
  { The functions of hosts without a device node; those with one are the
    device manager's (sdio: rules, so the module loads only for them). }
  RegisterSdioDriver(@Driver);
  SdioFunctionNodeMatches(@DeviceIds[0], @FunctionMatches[0], Length(FunctionMatches));
  RegisterBusDriver(FunctionDriver, DeviceBusSubFunction, 'brcmfmac', @FunctionMatches[0], DeviceServiceIoSystem,
    @StartFunctionNode);
  FunctionDriver.StopDevice := @StopFunctionNode;
  FunctionDriver.RemoveDevice := @RemoveFunctionNode;
end;

end.
