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
  USB network devices (Linux's drivers/net/usb/usbnet.c): what every
  USB Ethernet driver shares, its minidrivers (cdc_ether, rndis_host,
  cdc_ncm, ax88179_178a, ...) giving a driver_info (TUsbNetInfo) of
  their bind, framing and status routines, as usbnet's.

  A device found (UsbNetProbe, usbnet_probe): the minidriver's bind
  finds its endpoints (or usbnet_get_endpoints does), sets its address
  and sizes; the adapter is registered with the network class
  (Drivers.NetworkCards, eth0 ...) and opened at once (usbnet_open:
  reset, check_connect, the status endpoint read).

  Receiving: the bulk IN endpoint is read over and over
  (UsbStartBulkIn) in transfers of rx_urb_size; each goes to the
  minidriver's rx_fixup (a transfer may hold several frames: RNDIS,
  NCM), or is one frame. Below the hard header length it counts as a
  length error, as rx_complete does.

  Sending: frames are copied into a queue (the network class's Transmit
  must not wait), and the device's thread sends them on the bulk OUT
  endpoint with the minidriver's tx_fixup, usbnet_start_xmit's rule
  after it (a transfer ending on a packet boundary gets a zero length
  packet with FLAG_SEND_ZLP, else one pad byte unless the framing
  carries many frames). The queue is the transmit batch for a framing
  that packs frames (NCM): what waits goes into one block.

  The status endpoint's reports go to the minidriver's status routine;
  link changes (usbnet_link_change), a halted OUT endpoint, link resets
  and receive mode changes are the thread's (usbnet_deferred_kevent).

  Stopping (the interface driver's stop, docs/architecture/
  stop-and-start.md): the USB core closed the endpoints; the thread ends
  and the minidriver's unbind runs; the adapter is the network class's
  (held, given back on the next start).
}
unit Drivers.UsbNet;

{$mode objfpc}
{$pointermath on}

interface

uses
  Kernel.SpinLock,
  Kernel.Events,
  Io.DeviceNodes,
  Io.DeviceMatching,
  Io.NetworkAdapters,
  Drivers.NetworkCards,
  Drivers.UsbDescriptors,
  Drivers.UsbCore,
  Drivers.UsbNetFraming;

const
  UsbNetQueueSlots = 32;
  UsbNetSlotBytes = MaximumFrameBytes + 4;
  UsbNetDataWords = 8;

  { usbnet's dev->flags events. }
  UsbNetEventTxHalt = $01;
  UsbNetEventRxHalt = $02;
  UsbNetEventLinkReset = $04;
  UsbNetEventLinkChange = $08;
  UsbNetEventSetRxMode = $10;
  UsbNetEventCarrierOn = $20;
  UsbNetEventStatusSplit = $40;
  { The multicast addresses kept for a minidriver's hash filter. }
  UsbNetMaximumMulticast = 64;

type
  PUsbNet = ^TUsbNet;

  TUsbNetFrame = TNcmFrame;

  { struct driver_info. Every routine may be nil. }
  PUsbNetInfo = ^TUsbNetInfo;
  TUsbNetInfo = record
    Description: PChar;
    Flags: LongWord;
    Data: LongWord;
    { The device found: endpoints, address, sizes. False: not ours. }
    Bind: function(Net: PUsbNet): Boolean;
    Unbind: procedure(Net: PUsbNet);
    Reset: function(Net: PUsbNet): Boolean;
    { False: can't open (no peer). }
    CheckConnect: function(Net: PUsbNet): Boolean;
    { A status endpoint report, at dispatch level. }
    Status: procedure(Net: PUsbNet; Data: PByte; Length: LongWord);
    LinkReset: function(Net: PUsbNet): Boolean;
    { A received transfer, at dispatch level: its frames to
      UsbNetReceive. False: a framing error. }
    RxFixup: function(Net: PUsbNet; Data: PByte; Length: LongWord): Boolean;
    { Count queued frames into Buffer (Capacity bytes) as one transfer;
      its length (0: nothing to send) and how many frames it took. }
    TxFixup: function(Net: PUsbNet; const Frames: array of TUsbNetFrame; Count: Integer; Buffer: PByte;
      Capacity: LongWord; out Taken: Integer): LongWord;
    { The receive filter changed (the device's thread). }
    SetRxMode: procedure(Net: PUsbNet);
    { usbnet_stop's info->stop: before the unbind, the device there. }
    Stop: procedure(Net: PUsbNet);
  end;

  { cdc_ether's struct cdc_state. }
  TUsbNetCdcState = record
    Header: TCdcHeader;
    ControlNumber: Byte;
    DataNumber: Byte;
    HasData: Boolean;
  end;

  TUsbNetSlot = record
    Length: LongWord;
    Bytes: array[0..UsbNetSlotBytes - 1] of Byte;
  end;

  TUsbNet = record
    Usb: PUsbDevice;
    Info: PUsbNetInfo;
    { The interface probed (dev->intf). }
    UsbInterface: PUsbInterfaceInfo;
    Node: PDeviceNode;
    Endpoints: TUsbNetEndpoints;
    { The status endpoint the minidriver chose (dev->status). }
    Status: TUsbNetEndpoint;
    HardHeaderLength: LongWord;
    HardMtu: LongWord;
    Mtu: LongWord;
    RxUrbSize: LongWord;
    MaximumPacket: LongWord;
    Address: TEthernetAddress;
    Card: TNetworkCard;
    Cdc: TUsbNetCdcState;
    { The minidriver's own (dev->data[]). }
    Data: array[0..UsbNetDataWords - 1] of PtrUInt;
    Lock: TSpinLock;
    Slots: array[0..UsbNetQueueSlots - 1] of TUsbNetSlot;
    QueueHead: Integer;
    QueueCount: Integer;
    TransmitRefused: Boolean;
    TxBuffer: PByte;
    Events: PtrUInt;
    Wake: TEvent;
    Ended: TEvent;
    Stopping: Boolean;
    ThreadDone: Boolean;
    Opened: Boolean;
    Registered: Boolean;
    { The receive filter the network class asked for. }
    Promiscuous: Boolean;
    AllMulticast: Boolean;
    MulticastCount: LongWord;
    { The first UsbNetMaximumMulticast addresses (under Lock). }
    MulticastAddresses: array[0..UsbNetMaximumMulticast - 1] of TEthernetAddress;
    RxSpeed: LongWord;
    TxSpeed: LongWord;
    RequestId: LongWord;
    Name: array[0..15] of Char;
  end;

{ usbnet_init: the address a device without one of its own starts
  with (node_id, random), made once. }
procedure RegisterUsbNet;
{ usbnet_probe for the interface being offered, with the match's
  driver_info (nil: blacklisted, declined). }
function UsbNetProbe(Usb: PUsbDevice; UsbInterface: PUsbInterfaceInfo; Info: PUsbNetInfo; DriverName: PChar): Boolean;
{ The first match of Table for this interface (usb_match_id). }
function UsbNetMatch(Usb: PUsbDevice; UsbInterface: PUsbInterfaceInfo; Table: PDeviceMatch): PDeviceMatch;
{ The interface driver's stop and removal (SetUsbInterfaceDriverStop);
  an unplug's removal handler is UsbNetRemove (both). }
function UsbNetStop(Usb: PUsbDevice; UsbInterface: PUsbInterfaceInfo; Context: Pointer;
  Reason: TDeviceStopReason): Boolean;
procedure UsbNetFree(Usb: PUsbDevice; Context: Pointer);
procedure UsbNetRemove(Usb: PUsbDevice; Context: Pointer);

{ For minidrivers. }
{ A frame received (usbnet_skb_return), at dispatch level or below. }
procedure UsbNetReceive(Net: PUsbNet; Frame: PByte; Length: LongWord);
{ usbnet_link_change. }
procedure UsbNetLinkChange(Net: PUsbNet; Link, NeedReset: Boolean);
{ usbnet_defer_kevent. }
procedure UsbNetDeferEvent(Net: PUsbNet; Event: LongWord);
{ Takes Event's bit if set (test_and_clear_bit). }
function UsbNetTakeEvent(Net: PUsbNet; Event: LongWord): Boolean;
function UsbNetCarrierOk(Net: PUsbNet): Boolean;
{ The link speeds a status report gave (bits a second). }
procedure UsbNetSetSpeeds(Net: PUsbNet; RxBits, TxBits: LongWord);
{ usbnet_read_cmd / usbnet_write_cmd: a control request; the bytes read
  (-1 failed) / whether it went. }
function UsbNetReadCommand(Net: PUsbNet; Request, RequestType: Byte; Value, Index: Word; Buffer: Pointer;
  Size: Word): LongInt;
function UsbNetWriteCommand(Net: PUsbNet; Request, RequestType: Byte; Value, Index: Word; Buffer: Pointer;
  Size: Word): Boolean;
{ usbnet_get_endpoints over interface Number's settings (and its
  SET_INTERFACE). }
function UsbNetGetEndpoints(Net: PUsbNet; Number: Byte): Boolean;
{ usbnet_get_ethernet_addr: the MAC address from string StringIndex. }
function UsbNetGetEthernetAddress(Net: PUsbNet; StringIndex: Byte): Boolean;
{ The interface settings of Number (ScanUsbNetSettings over the
  configuration). }
function UsbNetSettings(Net: PUsbNet; Number: Byte; out Settings: array of TUsbNetSetting): Integer;
{ usbnet_generic_cdc_bind, usbnet_ether_cdc_bind (with the filter),
  usbnet_cdc_bind (with the address), usbnet_cdc_update_filter,
  usbnet_cdc_status (cdc_ether.c, shared by rndis_host and the
  others). }
function UsbNetGenericCdcBind(Net: PUsbNet): Boolean;
procedure UsbNetCdcUpdateFilter(Net: PUsbNet);
function UsbNetEtherCdcBind(Net: PUsbNet): Boolean;
function UsbNetCdcBind(Net: PUsbNet): Boolean;
procedure UsbNetCdcStatus(Net: PUsbNet; Data: PByte; Length: LongWord);
{ eth_hw_addr_random. }
procedure UsbNetRandomAddress(Net: PUsbNet);
{ The interface number of the interface probed. }
function UsbNetInterfaceNumber(Net: PUsbNet): Byte;
{ A line in the log: "[usbnet] Port 1-2: What". }
procedure UsbNetWrite(Net: PUsbNet; What: PChar);
procedure UsbNetWriteNumber(Net: PUsbNet; What: PChar; Number: QWord);

implementation

uses
  Runtime.Memory,
  Runtime.Atomic,
  Kernel.PriorityLevel,
  Memory.KernelHeap,
  Kernel.Random,
  Kernel.Scheduler,
  Kernel.LedgerOwners,
  Processes.Thread,
  Io.UsbMatching,
  Drivers.UsbTopology,
  Drivers.UsbInterfaces,
  Debug.Output;

const
  RequestTypeClassInterface = $21;
  RequestTypeClassInterfaceIn = $A1;
  StandardToInterface = $01;
  RequestSetInterface = 11;
  ThreadPriority = 12;
  ThreadEndMilliseconds = 8000;
  { usbnet's control timeouts (USB_CTRL_GET_TIMEOUT). }
  TransmitTimeoutMilliseconds = 5000;

var
  NodeId: TEthernetAddress;

procedure RegisterUsbNet;
begin
  FillRandom(@NodeId[0], EthernetAddressLength);
  NodeId[0] := (NodeId[0] and $FE) or $02;
end;

procedure UsbNetWrite(Net: PUsbNet; What: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('usbnet');
  WriteUsbDeviceLocation(Net^.Usb);
  DebugWrite(': ');
  DebugWriteLine(What);
  DebugEndMessage;
end;

procedure UsbNetWriteNumber(Net: PUsbNet; What: PChar; Number: QWord);
begin
  DebugBeginMessage;
  DebugWriteTag('usbnet');
  WriteUsbDeviceLocation(Net^.Usb);
  DebugWrite(': ');
  DebugWrite(What);
  DebugWriteDecimal(Number);
  DebugWriteLine('');
  DebugEndMessage;
end;

function UsbNetInterfaceNumber(Net: PUsbNet): Byte;
begin
  Result := Net^.UsbInterface^.Number;
end;

{ --- Events ------------------------------------------------------------------- }

{ Clears Bits; what was set before. }
function ClearEventBits(Net: PUsbNet; Bits: PtrUInt): PtrUInt;
var
  Seen: PtrUInt;
begin
  repeat
    Result := AtomicLoad(Net^.Events);
    Seen := AtomicCompareExchange(Net^.Events, Result and not Bits, Result);
  until Seen = Result;
end;

procedure UsbNetDeferEvent(Net: PUsbNet; Event: LongWord);
begin
  AtomicOr(Net^.Events, Event);
  SignalEvent(Net^.Wake);
end;

function UsbNetTakeEvent(Net: PUsbNet; Event: LongWord): Boolean;
var
  Before: LongWord;
begin
  Before := LongWord(ClearEventBits(Net, Event));
  Result := (Before and Event) <> 0;
end;

function UsbNetCarrierOk(Net: PUsbNet): Boolean;
begin
  Result := Net^.Card.Link.IsUp;
end;

procedure SetCarrier(Net: PUsbNet; IsUp: Boolean);
var
  Link: TNetworkLinkState;
begin
  Link := Net^.Card.Link;
  Link.IsUp := IsUp;
  if Net^.Registered then
    UpdateNetworkCardLink(@Net^.Card, Link)
  else
    Net^.Card.Link := Link;
end;

procedure UsbNetLinkChange(Net: PUsbNet; Link, NeedReset: Boolean);
begin
  if Link and not NeedReset then
    AtomicOr(Net^.Events, UsbNetEventCarrierOn)
  else
  begin
    ClearEventBits(Net, UsbNetEventCarrierOn);
    SetCarrier(Net, False);
  end;
  if NeedReset and Link then
    UsbNetDeferEvent(Net, UsbNetEventLinkReset)
  else
    UsbNetDeferEvent(Net, UsbNetEventLinkChange);
end;

procedure UsbNetSetSpeeds(Net: PUsbNet; RxBits, TxBits: LongWord);
begin
  Net^.RxSpeed := RxBits;
  Net^.TxSpeed := TxBits;
  { The card's speed: the downlink's. }
  Net^.Card.Link.SpeedMegabits := RxBits div 1000000;
end;

{ __handle_link_change: the carrier on if it was asked for (reading
  goes on either way: the bulk IN pipe is not unlinked). }
procedure HandleLinkChange(Net: PUsbNet);
begin
  if not Net^.Opened then
    Exit;
  if UsbNetTakeEvent(Net, UsbNetEventCarrierOn) then
    SetCarrier(Net, True);
  ClearEventBits(Net, UsbNetEventLinkChange);
end;

{ --- Control requests ---------------------------------------------------------- }

function UsbNetReadCommand(Net: PUsbNet; Request, RequestType: Byte; Value, Index: Word; Buffer: Pointer;
  Size: Word): LongInt;
begin
  if UsbControlTransfer(Net^.Usb, RequestType or $80, Request, Value, Index, Buffer, Size) then
    Result := Size
  else
    Result := -1;
end;

function UsbNetWriteCommand(Net: PUsbNet; Request, RequestType: Byte; Value, Index: Word; Buffer: Pointer;
  Size: Word): Boolean;
begin
  Result := UsbControlTransfer(Net^.Usb, RequestType and $7F, Request, Value, Index, Buffer, Size);
end;

function UsbNetSettings(Net: PUsbNet; Number: Byte; out Settings: array of TUsbNetSetting): Integer;
begin
  Result := ScanUsbNetSettings(Net^.Usb^.Configuration, Net^.Usb^.ConfigurationLength, Number, Settings);
end;

function UsbNetGetEndpoints(Net: PUsbNet; Number: Byte): Boolean;
var
  Settings: array[0..MaximumScannedSettings - 1] of TUsbNetSetting;
  Count: Integer;
begin
  Count := UsbNetSettings(Net, Number, Settings);
  Result := ChooseUsbNetEndpoints(Settings, Count, Net^.Endpoints);
  if not Result then
    Exit;
  if (Net^.Endpoints.Alternate <> 0) or ((Net^.Info^.Flags and UsbNetFlagNoSetInterface) = 0) then
    if not UsbControlTransfer(Net^.Usb, StandardToInterface, RequestSetInterface, Net^.Endpoints.Alternate, Number,
      nil, 0) then
      Exit(False);
  Net^.Status := Net^.Endpoints.Status;
end;

procedure UsbNetRandomAddress(Net: PUsbNet);
begin
  FillRandom(@Net^.Address[0], EthernetAddressLength);
  { Unicast, locally administered (eth_random_addr). }
  Net^.Address[0] := (Net^.Address[0] and $FE) or $02;
end;

function UsbNetGetEthernetAddress(Net: PUsbNet; StringIndex: Byte): Boolean;
var
  Text: array[0..63] of Char;
  Length: Integer;
  Address: array[0..5] of Byte;
begin
  Result := False;
  if (StringIndex = 0) or not UsbString(Net^.Usb, StringIndex, @Text[0], SizeOf(Text)) then
    Exit;
  Length := 0;
  while Text[Length] <> #0 do
    Inc(Length);
  { usb_string's 12 characters, hex2bin. }
  if (Length <> 12) or not ParseMacAddressText(@Text[0], Address) then
    Exit;
  CopyMemory(@Net^.Address[0], @Address[0], 6);
  Result := True;
end;

{ --- CDC (cdc_ether.c) ---------------------------------------------------------- }

function IsRndisInterface(Setting: PUsbNetSetting): Boolean;
begin
  Result := (Setting^.InterfaceClass = CdcClassCommunications) and (Setting^.Subclass = 2) and
    (Setting^.Protocol = $FF);
end;

function IsActiveSyncInterface(Setting: PUsbNetSetting): Boolean;
begin
  Result := (Setting^.InterfaceClass = $EF) and (Setting^.Subclass = 1) and (Setting^.Protocol = 1);
end;

function IsWirelessRndisInterface(Setting: PUsbNetSetting): Boolean;
begin
  Result := (Setting^.InterfaceClass = $E0) and (Setting^.Subclass = 1) and (Setting^.Protocol = 3);
end;

function IsNovatelRndisInterface(Setting: PUsbNetSetting): Boolean;
begin
  Result := (Setting^.InterfaceClass = $EF) and (Setting^.Subclass = 4) and (Setting^.Protocol = 1);
end;

function UsbNetGenericCdcBind(Net: PUsbNet): Boolean;
var
  Settings: array[0..MaximumScannedSettings - 1] of TUsbNetSetting;
  Count: Integer;
  Current: PUsbNetSetting;
  Data: PByte;
  Offset, Length: LongWord;
  Rndis, AndroidQuirk: Boolean;
  Control, Slave: PUsbInterfaceInfo;
  ControlSettings: array[0..MaximumScannedSettings - 1] of TUsbNetSetting;
  ControlCount: Integer;
  Endpoint: TUsbNetEndpoint;
  Header: TCdcHeader;
begin
  Result := False;
  Data := Net^.Usb^.Configuration;
  Count := UsbNetSettings(Net, UsbNetInterfaceNumber(Net), Settings);
  if Count = 0 then
    Exit;
  { cur_altsetting: setting 0. }
  Current := @Settings[0];
  Offset := Current^.ExtraOffset;
  Length := Current^.ExtraLength;
  if Length = 0 then
  begin
    ConfigurationExtra(Data, Net^.Usb^.ConfigurationLength, Offset, Length);
    if Length = 0 then
    begin
      Offset := Current^.EndpointExtraOffset;
      Length := Current^.EndpointExtraLength;
    end;
  end;
  Rndis := IsRndisInterface(Current) or IsActiveSyncInterface(Current) or IsWirelessRndisInterface(Current) or
    IsNovatelRndisInterface(Current);
  ZeroMemory(@Net^.Cdc, SizeOf(Net^.Cdc));
  Net^.Cdc.ControlNumber := UsbNetInterfaceNumber(Net);
  Net^.Cdc.DataNumber := UsbNetInterfaceNumber(Net);
  if Length <> 0 then
    ParseCdcHeader(@Data[Offset], Length, Header)
  else
    ZeroMemory(@Header, SizeOf(Header));
  Net^.Cdc.Header := Header;
  AndroidQuirk := False;
  if Header.HasUnion then
  begin
    Control := FindUsbInterface(Net^.Usb^.Interfaces, Header.Master);
    Slave := FindUsbInterface(Net^.Usb^.Interfaces, Header.Slave);
    if (Control = nil) or (Slave = nil) then
    begin
      if not Rndis then
      begin
        UsbNetWrite(Net, 'bad CDC descriptors');
        Exit;
      end;
      AndroidQuirk := True;
    end
    else
    begin
      Net^.Cdc.ControlNumber := Header.Master;
      Net^.Cdc.DataNumber := Header.Slave;
      if Header.Master <> UsbNetInterfaceNumber(Net) then
      begin
        if Header.Slave = UsbNetInterfaceNumber(Net) then
        begin
          Net^.Cdc.DataNumber := Header.Master;
          Net^.Cdc.ControlNumber := UsbNetInterfaceNumber(Net);
        end
        else
        begin
          UsbNetWrite(Net, 'bogus CDC Union');
          Exit;
        end;
      end;
      if Net^.Cdc.ControlNumber <> Net^.Cdc.DataNumber then
      begin
        Slave := FindUsbInterface(Net^.Usb^.Interfaces, Net^.Cdc.DataNumber);
        if Slave^.InterfaceClass <> CdcClassData then
        begin
          UsbNetWriteNumber(Net, 'slave class ', Slave^.InterfaceClass);
          Exit;
        end;
      end;
    end;
  end
  else if not Rndis then
  begin
    UsbNetWrite(Net, 'No union descriptors');
    Exit;
  end;
  if Rndis and IsRndisInterface(Current) and Header.HasAcm and (Header.AcmCapabilities <> 0) then
  begin
    UsbNetWriteNumber(Net, 'ACM capabilities, not really RNDIS? ', Header.AcmCapabilities);
    Exit;
  end;
  if Header.HasEthernet and (Header.MaximumSegment <> 0) then
    Net^.HardMtu := Header.MaximumSegment;
  if Header.HasMdlm and not Header.MdlmIsMbm then
  begin
    UsbNetWrite(Net, 'GUID doesn''t match');
    Exit;
  end;
  if Header.HasMdlmDetail and (Header.MdlmDetailLength < 5) then
  begin
    UsbNetWrite(Net, 'Descriptor too short');
    Exit;
  end;
  if Rndis and (not Header.HasUnion or AndroidQuirk) then
  begin
    { Hard-wired interfaces 0 and 1. }
    if (FindUsbInterface(Net^.Usb^.Interfaces, 0) = nil) or (FindUsbInterface(Net^.Usb^.Interfaces, 1) = nil) or
       (UsbNetInterfaceNumber(Net) <> 0) then
    begin
      UsbNetWrite(Net, 'rndis: master #0 slave #1 missing');
      Exit;
    end;
    Net^.Cdc.ControlNumber := 0;
    Net^.Cdc.DataNumber := 1;
  end
  else if not Header.HasHeader or (not Rndis and not Header.HasEthernet) then
  begin
    UsbNetWrite(Net, 'missing cdc descriptor');
    Exit;
  end;
  if Net^.Cdc.DataNumber <> Net^.Cdc.ControlNumber then
  begin
    if not UsbClaimInterface(Net^.Usb, Net^.Cdc.DataNumber) then
    begin
      UsbNetWrite(Net, 'Second interface unclaimable');
      Exit;
    end;
    Net^.Cdc.HasData := True;
  end;
  if not UsbNetGetEndpoints(Net, Net^.Cdc.DataNumber) then
  begin
    UsbNetWrite(Net, 'Mandatory endpoints missing');
    Exit;
  end;
  if Net^.Cdc.DataNumber <> Net^.Cdc.ControlNumber then
    ZeroMemory(@Net^.Status, SizeOf(Net^.Status));
  { The control interface's single endpoint: its notifications. }
  ControlCount := UsbNetSettings(Net, Net^.Cdc.ControlNumber, ControlSettings);
  if (ControlCount > 0) and (ControlSettings[0].EndpointCount = 1) then
  begin
    Endpoint := ControlSettings[0].Endpoints[0];
    if ((Endpoint.Attributes and 3) = UsbTransferInterrupt) and ((Endpoint.Address and $80) <> 0) and
       (Endpoint.MaximumPacket >= CdcNotificationBytes) and (Endpoint.Interval <> 0) then
      Net^.Status := Endpoint
    else
      UsbNetWrite(Net, 'bad notification endpoint');
  end;
  if Rndis and not Net^.Status.Present then
  begin
    UsbNetWrite(Net, 'missing RNDIS status endpoint');
    Exit;
  end;
  Result := True;
end;

procedure UsbNetCdcUpdateFilter(Net: PUsbNet);
begin
  UsbControlTransfer(Net^.Usb, RequestTypeClassInterface, CdcSetEthernetPacketFilter,
    CdcPacketFilter(Net^.Promiscuous, Net^.AllMulticast, Net^.MulticastCount), UsbNetInterfaceNumber(Net), nil, 0);
end;

function UsbNetEtherCdcBind(Net: PUsbNet): Boolean;
begin
  Result := UsbNetGenericCdcBind(Net);
  if Result then
    UsbNetCdcUpdateFilter(Net);
end;

function UsbNetCdcBind(Net: PUsbNet): Boolean;
begin
  Result := UsbNetEtherCdcBind(Net);
  if not Result then
    Exit;
  Result := UsbNetGetEthernetAddress(Net, Net^.Cdc.Header.MacStringIndex);
  if not Result then
    UsbNetWriteNumber(Net, 'bad MAC string fetch, string ', Net^.Cdc.Header.MacStringIndex);
end;

procedure UsbNetCdcStatus(Net: PUsbNet; Data: PByte; Length: LongWord);
begin
  if Length < CdcNotificationBytes then
    Exit;
  { SPEED_CHANGE can get split into two 8-byte packets. }
  if UsbNetTakeEvent(Net, UsbNetEventStatusSplit) then
  begin
    UsbNetSetSpeeds(Net, ReadLe32(@Data[4]), ReadLe32(@Data[0]));
    Exit;
  end;
  case Data[1] of
    CdcNotifyNetworkConnection:
      if UsbNetCarrierOk(Net) <> (ReadLe16(@Data[2]) <> 0) then
        UsbNetLinkChange(Net, ReadLe16(@Data[2]) <> 0, False);
    CdcNotifySpeedChange:
      if Length <> CdcNotificationBytes + CdcSpeedChangeBytes then
        AtomicOr(Net^.Events, UsbNetEventStatusSplit)
      else
        { speed_change: tx_speed from the first word, rx_speed the
          second. }
        UsbNetSetSpeeds(Net, ReadLe32(@Data[12]), ReadLe32(@Data[8]));
  end;
end;

{ --- Receiving ------------------------------------------------------------------ }

procedure UsbNetReceive(Net: PUsbNet; Frame: PByte; Length: LongWord);
begin
  if Net^.Stopping or (Length = 0) then
    Exit;
  if Length > MaximumFrameBytes then
  begin
    Inc(Net^.Card.Statistics.ReceiveErrors);
    Exit;
  end;
  Inc(Net^.Card.Statistics.FramesReceived);
  Inc(Net^.Card.Statistics.BytesReceived, Length);
  NetworkFrameReceived(Net^.Card.Adapter, Frame, Length);
end;

{ rx_complete and rx_process. }
procedure HandleBulkIn(Device: PUsbDevice; Data: PByte; Length: LongWord; Context: Pointer);
var
  Net: PUsbNet;
begin
  Net := PUsbNet(Context);
  if Net^.Stopping or not Net^.Registered then
    Exit;
  if Length < Net^.HardHeaderLength then
  begin
    Inc(Net^.Card.Statistics.ReceiveErrors);
    Exit;
  end;
  if Net^.Info^.RxFixup <> nil then
  begin
    if not Net^.Info^.RxFixup(Net, Data, Length) then
      Inc(Net^.Card.Statistics.ReceiveErrors);
    Exit;
  end;
  if Length < EthernetHeaderBytes then
  begin
    Inc(Net^.Card.Statistics.ReceiveErrors);
    Exit;
  end;
  UsbNetReceive(Net, Data, Length);
end;

procedure HandleStatus(Device: PUsbDevice; Data: PByte; Length: LongWord; Context: Pointer);
var
  Net: PUsbNet;
begin
  Net := PUsbNet(Context);
  if Net^.Stopping then
    Exit;
  if Net^.Info^.Status <> nil then
    Net^.Info^.Status(Net, Data, Length);
end;

{ --- Sending -------------------------------------------------------------------- }

function TransmitFrame(Context: Pointer; Frame: PByte; Length: LongWord): Boolean;
var
  Net: PUsbNet;
  PreviousLevel: TPriorityLevel;
  Slot: Integer;
begin
  Net := PUsbNet(Context);
  Result := False;
  if Net^.Stopping or (Length > UsbNetSlotBytes) then
    Exit(Net^.Stopping);
  PreviousLevel := AcquireSpinLock(Net^.Lock);
  if Net^.QueueCount = UsbNetQueueSlots then
    Net^.TransmitRefused := True
  else
  begin
    Slot := (Net^.QueueHead + Net^.QueueCount) mod UsbNetQueueSlots;
    Net^.Slots[Slot].Length := Length;
    CopyMemory(@Net^.Slots[Slot].Bytes[0], Frame, Length);
    Inc(Net^.QueueCount);
    Result := True;
  end;
  ReleaseSpinLock(Net^.Lock, PreviousLevel);
  if Result then
    SignalEvent(Net^.Wake);
end;

function LinkIsUp(Context: Pointer): Boolean;
begin
  Result := PUsbNet(Context)^.Card.Link.IsUp;
end;

{ ndo_set_rx_mode: the thread sends it (the network lock is held here). }
procedure SetMulticastFilter(Context: Pointer; Addresses: PEthernetAddress; Count: LongWord; AllMulticast: Boolean);
var
  Net: PUsbNet;
  Index: LongWord;
  PreviousLevel: TPriorityLevel;
begin
  Net := PUsbNet(Context);
  PreviousLevel := AcquireSpinLock(Net^.Lock);
  Net^.MulticastCount := Count;
  Net^.AllMulticast := AllMulticast;
  Index := 0;
  while (Index < Count) and (Index < UsbNetMaximumMulticast) do
  begin
    Net^.MulticastAddresses[Index] := Addresses[Index];
    Inc(Index);
  end;
  ReleaseSpinLock(Net^.Lock, PreviousLevel);
  UsbNetDeferEvent(Net, UsbNetEventSetRxMode);
end;

{ The default framing: one frame a transfer. }
function PlainTxFixup(Net: PUsbNet; const Frames: array of TUsbNetFrame; Count: Integer; Buffer: PByte;
  Capacity: LongWord; out Taken: Integer): LongWord;
begin
  Taken := 1;
  Result := Frames[0].Length;
  if Result > Capacity then
    Exit(0);
  CopyMemory(Buffer, Frames[0].Data, Result);
end;

{ The frames waiting, sent: as many as the framing takes a transfer. }
procedure SendQueued(Net: PUsbNet);
var
  Frames: array[0..UsbNetQueueSlots - 1] of TUsbNetFrame;
  Count, Index, Taken: Integer;
  Length, Sent, Transferred: LongWord;
  PreviousLevel: TPriorityLevel;
  ZeroLength, Refused: Boolean;
  Status: TUsbTransferStatus;
begin
  while not Net^.Stopping do
  begin
    PreviousLevel := AcquireSpinLock(Net^.Lock);
    Count := Net^.QueueCount;
    ReleaseSpinLock(Net^.Lock, PreviousLevel);
    if Count = 0 then
      Exit;
    { The slots up to Count stay put: Transmit only adds past them. }
    for Index := 0 to Count - 1 do
    begin
      Frames[Index].Data := @Net^.Slots[(Net^.QueueHead + Index) mod UsbNetQueueSlots].Bytes[0];
      Frames[Index].Length := Net^.Slots[(Net^.QueueHead + Index) mod UsbNetQueueSlots].Length;
    end;
    if Net^.Info^.TxFixup <> nil then
      Length := Net^.Info^.TxFixup(Net, Frames, Count, Net^.TxBuffer, UsbMaximumTransfer, Taken)
    else
      Length := PlainTxFixup(Net, Frames, Count, Net^.TxBuffer, UsbMaximumTransfer, Taken);
    if Taken < 1 then
      Taken := 1;
    if Taken > Count then
      Taken := Count;
    if Length <> 0 then
    begin
      Sent := UsbNetTransmitLength(Length, Net^.MaximumPacket, Net^.Info^.Flags, ZeroLength);
      if Sent > Length then
        Net^.TxBuffer[Length] := 0;
      Status := UsbBulkTransfer(Net^.Usb, Net^.Endpoints.BulkOut.Address, Net^.TxBuffer, Sent, Transferred,
        TransmitTimeoutMilliseconds);
      if (Status = UsbTransferDone) and ZeroLength then
        Status := UsbBulkTransfer(Net^.Usb, Net^.Endpoints.BulkOut.Address, Net^.TxBuffer, 0, Transferred,
          TransmitTimeoutMilliseconds);
      if Status = UsbTransferDone then
      begin
        Inc(Net^.Card.Statistics.FramesTransmitted, Taken);
        Inc(Net^.Card.Statistics.BytesTransmitted, Length);
      end
      else
      begin
        Inc(Net^.Card.Statistics.TransmitErrors, Taken);
        if Status = UsbTransferStalled then
          AtomicOr(Net^.Events, UsbNetEventTxHalt);
      end;
    end
    else
      Inc(Net^.Card.Statistics.TransmitErrors, Taken);
    PreviousLevel := AcquireSpinLock(Net^.Lock);
    Net^.QueueHead := (Net^.QueueHead + Taken) mod UsbNetQueueSlots;
    Dec(Net^.QueueCount, Taken);
    Refused := Net^.TransmitRefused;
    Net^.TransmitRefused := False;
    ReleaseSpinLock(Net^.Lock, PreviousLevel);
    if Refused and Net^.Registered then
      NetworkTransmitReady(Net^.Card.Adapter);
    if (Net^.Events and UsbNetEventTxHalt) <> 0 then
      Exit;
  end;
end;

{ usbnet_deferred_kevent, and the queue. }
procedure RunDevice(Context: Pointer);
var
  Net: PUsbNet;
begin
  Net := PUsbNet(Context);
  while not Net^.Stopping do
  begin
    WaitForEventWithOptions(Net^.Wake, InfiniteTimeout, False);
    if Net^.Stopping then
      Break;
    if (Net^.Events and UsbNetEventTxHalt) <> 0 then
    begin
      if UsbClearEndpointHalt(Net^.Usb, Net^.Endpoints.BulkOut.Address) then
        ClearEventBits(Net, UsbNetEventTxHalt)
      else
      begin
        UsbNetWrite(Net, 'can''t clear tx halt');
        { Given up: what waits is dropped. }
        ClearEventBits(Net, UsbNetEventTxHalt);
      end;
    end;
    if UsbNetTakeEvent(Net, UsbNetEventLinkReset) then
    begin
      if (Net^.Info^.LinkReset <> nil) and not Net^.Info^.LinkReset(Net) then
        UsbNetWrite(Net, 'link reset failed');
      HandleLinkChange(Net);
    end;
    if (Net^.Events and UsbNetEventLinkChange) <> 0 then
      HandleLinkChange(Net);
    if UsbNetTakeEvent(Net, UsbNetEventSetRxMode) then
      if Net^.Info^.SetRxMode <> nil then
        Net^.Info^.SetRxMode(Net);
    SendQueued(Net);
  end;
  Net^.ThreadDone := True;
  SignalEvent(Net^.Ended);
end;

{ --- Probe and stop ---------------------------------------------------------------- }

function UsbNetMatch(Usb: PUsbDevice; UsbInterface: PUsbInterfaceInfo; Table: PDeviceMatch): PDeviceMatch;
var
  Identity: TUsbIdentity;
begin
  ZeroMemory(@Identity, SizeOf(Identity));
  Identity.VendorId := Usb^.DeviceDescriptor[8] or (Word(Usb^.DeviceDescriptor[9]) shl 8);
  Identity.ProductId := Usb^.DeviceDescriptor[10] or (Word(Usb^.DeviceDescriptor[11]) shl 8);
  Identity.BcdDevice := Usb^.DeviceDescriptor[12] or (Word(Usb^.DeviceDescriptor[13]) shl 8);
  Identity.DeviceClass := Usb^.DeviceDescriptor[4];
  Identity.DeviceSubclass := Usb^.DeviceDescriptor[5];
  Identity.DeviceProtocol := Usb^.DeviceDescriptor[6];
  Identity.IsInterface := True;
  Identity.InterfaceClass := UsbInterface^.InterfaceClass;
  Identity.InterfaceSubclass := UsbInterface^.Subclass;
  Identity.InterfaceProtocol := UsbInterface^.Protocol;
  Identity.InterfaceNumber := UsbInterface^.Number;
  Result := FirstUsbMatch(Table, Identity);
end;

function FramingName(Flags: LongWord): PChar;
begin
  if (Flags and UsbNetFlagFramingNc) <> 0 then
    Result := 'NetChip'
  else if (Flags and UsbNetFlagFramingGl) <> 0 then
    Result := 'GeneSys'
  else if (Flags and UsbNetFlagFramingZ) <> 0 then
    Result := 'Zaurus'
  else if (Flags and UsbNetFlagFramingRn) <> 0 then
    Result := 'RNDIS'
  else if (Flags and UsbNetFlagFramingAx) <> 0 then
    Result := 'ASIX'
  else
    Result := 'simple';
end;

procedure WriteRegistered(Net: PUsbNet; DriverName: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('usbnet');
  WriteUsbDeviceLocation(Net^.Usb);
  DebugWrite(': register ''');
  DebugWrite(DriverName);
  DebugWrite(''', ');
  DebugWrite(Net^.Info^.Description);
  DebugWrite(', ');
  DebugWriteEthernetAddress(Net^.Address);
  DebugWrite(', mtu ');
  DebugWriteDecimal(Net^.Mtu);
  DebugWrite(', rx ');
  DebugWriteDecimal(Net^.RxUrbSize);
  DebugWrite(' bytes, ');
  DebugWrite(FramingName(Net^.Info^.Flags));
  DebugWriteLine(' framing');
  DebugEndMessage;
end;

procedure FreeNet(Net: PUsbNet);
begin
  if Net^.TxBuffer <> nil then
    FreeKernelMemory(Net^.TxBuffer);
  FreeKernelMemory(Net);
end;

{ usbnet_open's part after the adapter is there. }
function OpenNet(Net: PUsbNet): Boolean;
var
  Interval: Byte;
begin
  Result := False;
  if (Net^.Info^.Reset <> nil) and not Net^.Info^.Reset(Net) then
  begin
    UsbNetWrite(Net, 'open reset fail');
    Exit;
  end;
  if (Net^.Info^.CheckConnect <> nil) and not Net^.Info^.CheckConnect(Net) then
  begin
    UsbNetWrite(Net, 'can''t open');
    Exit;
  end;
  if Net^.Status.Present then
  begin
    { init_status: at least 7 (high speed) or 3 as the period. }
    Interval := Net^.Status.Interval;
    if Net^.Usb^.Speed = UsbSpeedHigh then
    begin
      if Interval < 7 then
        Interval := 7;
    end
    else if Interval < 3 then
      Interval := 3;
    if not UsbStartInterruptIn(Net^.Usb, Net^.Status.Address, Net^.Status.MaximumPacket, Interval, @HandleStatus,
      Net) then
    begin
      UsbNetWrite(Net, 'intr submit failed');
      Exit;
    end;
  end;
  Net^.Opened := True;
  if not UsbStartBulkIn(Net^.Usb, Net^.Endpoints.BulkIn.Address, Net^.Endpoints.BulkIn.MaximumPacket,
    Net^.RxUrbSize, @HandleBulkIn, Net) then
  begin
    UsbNetWrite(Net, 'the bulk IN endpoint could not be started');
    Exit;
  end;
  Result := True;
end;

function UsbNetProbe(Usb: PUsbDevice; UsbInterface: PUsbInterfaceInfo; Info: PUsbNetInfo; DriverName: PChar): Boolean;
var
  Net: PUsbNet;
  Routines: TNetworkDriverRoutines;
  Bound: Boolean;
begin
  Result := False;
  if Info = nil then
    { blacklisted by the driver's table. }
    Exit;
  Net := PUsbNet(AllocateZeroedKernelMemory(SizeOf(TUsbNet)));
  if Net = nil then
    Exit;
  Net^.TxBuffer := PByte(AllocateKernelMemory(UsbMaximumTransfer + 1));
  if Net^.TxBuffer = nil then
  begin
    FreeNet(Net);
    Exit;
  end;
  Net^.Usb := Usb;
  Net^.Info := Info;
  Net^.UsbInterface := UsbInterface;
  Net^.Node := Usb^.ProbingNode;
  InitializeSpinLock(Net^.Lock);
  InitializeEvent(Net^.Wake, EventKindSynchronization, False);
  InitializeEvent(Net^.Ended, EventKindNotification, False);
  Net^.HardHeaderLength := EthernetHeaderBytes;
  Net^.Mtu := EthernetPayloadBytes;
  Net^.HardMtu := Net^.Mtu + Net^.HardHeaderLength;
  { The address until bind gives one: usbnet's node_id. }
  Net^.Address := NodeId;
  Net^.Card.Link.IsUp := True;
  Net^.Card.Link.FullDuplex := True;
  Net^.Card.InterruptDescription := 'USB';
  if Info^.Bind <> nil then
  begin
    Bound := Info^.Bind(Net);
    if Bound and (Net^.Mtu > Net^.HardMtu - Net^.HardHeaderLength) then
      Net^.Mtu := Net^.HardMtu - Net^.HardHeaderLength;
  end
  else
  begin
    Bound := UsbNetGetEndpoints(Net, UsbInterface^.Number);
    if not Bound then
      UsbNetWrite(Net, 'no bulk endpoints');
  end;
  if not Bound then
  begin
    FreeNet(Net);
    Exit;
  end;
  if Net^.RxUrbSize = 0 then
    Net^.RxUrbSize := Net^.HardMtu;
  if Net^.RxUrbSize > UsbMaximumTransfer then
    Net^.RxUrbSize := UsbMaximumTransfer;
  Net^.MaximumPacket := Net^.Endpoints.BulkOut.MaximumPacket and $7FF;
  if Net^.MaximumPacket = 0 then
  begin
    UsbNetWrite(Net, 'dev->maxpacket can''t be 0');
    if Info^.Unbind <> nil then
      Info^.Unbind(Net);
    FreeNet(Net);
    Exit;
  end;
  if not EthernetAddressIsUsable(Net^.Address) then
    UsbNetRandomAddress(Net);
  if not UsbOpenBulkOut(Usb, Net^.Endpoints.BulkOut.Address, Net^.Endpoints.BulkOut.MaximumPacket) then
  begin
    UsbNetWrite(Net, 'the bulk OUT endpoint could not be opened');
    if Info^.Unbind <> nil then
      Info^.Unbind(Net);
    FreeNet(Net);
    Exit;
  end;
  if (Info^.Flags and UsbNetFlagLinkInterrupt) <> 0 then
    Net^.Card.Link.IsUp := False;
  ZeroMemory(@Routines, SizeOf(Routines));
  Routines.Transmit := @TransmitFrame;
  Routines.LinkUp := @LinkIsUp;
  Routines.Kind := NetworkAdapterKindEthernet;
  Routines.SetMulticastFilter := @SetMulticastFilter;
  if CreateSystemThread(@RunDevice, Net, ThreadPriority, 'UsbNet', False) = nil then
  begin
    if Info^.Unbind <> nil then
      Info^.Unbind(Net);
    FreeNet(Net);
    Exit;
  end;
  if not AddNetworkCard(@Net^.Card, Routines, Net, Net^.Address, Info^.Description) then
  begin
    Net^.Stopping := True;
    SignalEvent(Net^.Wake);
    WaitForEventWithOptions(Net^.Ended, ThreadEndMilliseconds, False);
    if Info^.Unbind <> nil then
      Info^.Unbind(Net);
    if Net^.ThreadDone then
      FreeNet(Net)
    else
      SetKernelMemoryOwner(Net, LedgerOwnerKernel);
    Exit;
  end;
  Net^.Registered := True;
  WriteRegistered(Net, DriverName);
  if not OpenNet(Net) then
    UsbNetWrite(Net, 'not opened');
  UsbAddRemovalHandler(Usb, @UsbNetRemove, Net);
  UsbSetInterfaceContext(Usb, Net);
  Result := True;
end;

function UsbNetStop(Usb: PUsbDevice; UsbInterface: PUsbInterfaceInfo; Context: Pointer;
  Reason: TDeviceStopReason): Boolean;
var
  Net: PUsbNet;
begin
  Net := PUsbNet(Context);
  Result := True;
  if Net^.Stopping then
    Exit;
  Net^.Stopping := True;
  SignalEvent(Net^.Wake);
  WaitForEventWithOptions(Net^.Ended, ThreadEndMilliseconds, False);
  if (Net^.Info^.Stop <> nil) and Net^.Opened and not Usb^.IsGone then
    Net^.Info^.Stop(Net);
  { usbnet_disconnect's unbind runs for an unplugged device too: the
    minidriver lets go of what it holds (its requests then fail). }
  if Net^.Info^.Unbind <> nil then
    Net^.Info^.Unbind(Net);
  if Net^.Registered then
  begin
    RemoveNetworkCard(@Net^.Card);
    Net^.Registered := False;
  end;
end;

procedure UsbNetRemove(Usb: PUsbDevice; Context: Pointer);
begin
  UsbNetStop(Usb, nil, Context, DeviceStopUnbind);
  UsbNetFree(Usb, Context);
end;

{ Freed once the thread ended; else (stuck) it stays, the kernel's. }
procedure UsbNetFree(Usb: PUsbDevice; Context: Pointer);
var
  Net: PUsbNet;
begin
  Net := PUsbNet(Context);
  if Net^.ThreadDone then
    FreeNet(Net)
  else
    SetKernelMemoryOwner(Net, LedgerOwnerKernel);
end;

end.
