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
  The profiles the service runs (as bluetoothd runs them over the
  kernel's sockets), on the kernel's channels:

  - listeners: SDP (PSM 1, our records), AVDTP (PSM 25: a headset's
    signalling, then its media channel), AVCTP (PSM 23: AVRCP), the
    fixed ATT channel of LE links, RFCOMM server channel 1 (the
    hands-free gateway);
  - a Connected event: an LE link gets its GATT client (HOGP, the
    battery); a classic audio device the user connected gets AVDTP
    (as initiator) and the hands-free (or headset) unit found by SDP;
  - the kernel's questions: a HID descriptor wanted (SDP, then
    ControlBluetoothLoadHidDescriptor, kept with the bonds), the voice
    wanted and its state (the hands-free gateway), the media wanted
    (AVDTP Start or Suspend).

  Each long-lived channel is kept (ControlL2capKeep, ControlRfcommKeep)
  with a tag naming its role. When the service starts it attaches the
  kept ones (ListKept): a stream the kernel goes on playing after a
  crash is taken back, its configuration from ControlL2capGetA2dp.
  Classic HID never passes here: the kernel's HID host keeps it.
}
unit BluetoothService.Profiles;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  PendingBluetoothAbi;

type
  TDeviceControl = function(Code: LongWord; Data: Pointer; Size: QWord; Direction: LongWord): LongInt;
  TDeviceHandle = function: Int64;
  TProfileSay = procedure(const Text: string);
  THandleList = array of Int64;

procedure StartProfiles(Control: TDeviceControl; Handle: TDeviceHandle; Log: TProfileSay);
procedure StopProfiles;
{ The adapter came up: the records' features and the stored HID
  descriptors. }
procedure ProfilesAdapterReady;
procedure ProfilesEvent(const Event: TAbiBluetoothEvent);
{ The handles to wait on (channels, listeners, HID devices). }
function ProfileHandles: THandleList;
{ Reads what came on every channel and moves each profile on. }
procedure ServiceProfiles;

implementation

uses
  Classes,
  Sys.Kernel,
  Sys.Errors,
  Bluetooth.SdpElements,
  Bluetooth.SdpServer,
  Bluetooth.HandsFreeAt,
  BluetoothService.Links,
  BluetoothService.Channels,
  BluetoothService.Bonds,
  BluetoothService.Sdp,
  BluetoothService.Avdtp,
  BluetoothService.Avrcp,
  BluetoothService.HandsFree,
  BluetoothService.Gatt;

const
  AvdtpPsm = 25;
  HandsFreeServerChannel = 1;
  { Keep tags. }
  TagAvdtp = $41564454;
  TagMedia = $4D454449;
  TagAvctp = $41564354;
  TagHandsFree = $48465020;
  TagHeadset = $48535020;
  { An unanswered connection or query is given up after this. }
  OpenTimeout = 15000;

type
  PBytes = ^TBytes;
  TSdpPurpose = (SdpForHid, SdpForHandsFree, SdpForHeadset);

  TPeer = class
  public
    Address: TAbiBluetoothAddress;
    AddressType: Byte;
    Name: string;
    SdpChannel: TKernelL2capChannel;
    Sdp: TSdpClient;
    SdpPurpose: TSdpPurpose;
    SdpOpened: Boolean;
    Signalling: TKernelL2capChannel;
    SignallingOpened: Boolean;
    Source: TAvdtpSource;
    Media: TKernelL2capChannel;
    MediaOpened: Boolean;
    Control: TKernelL2capChannel;
    Avrcp: TAvrcpTarget;
    AvrcpHid: TUserHidDevice;
    Rfcomm: TKernelRfcommChannel;
    RfcommOpened: Boolean;
    Gateway: THandsFreeGateway;
    Att: TKernelL2capChannel;
    Gatt: TGattClient;
    GattHid: TUserHidDevice;
    StartedAt: QWord;
    destructor Destroy; override;
    procedure OpenMedia;
    procedure MediaReady(const Configuration: TAbiA2dpConfiguration);
    procedure StreamingChanged(Streaming: Boolean);
    procedure SdpDone(Client: TSdpClient; Found: Boolean);
    procedure Bind(Flags, Codec: LongWord);
    procedure ConnectVoice(Flags, Codec: LongWord);
    procedure DisconnectVoice;
    procedure BatteryChanged(Level: Byte);
    function IsEmpty: Boolean;
  end;

var
  DeviceCall: TDeviceControl;
  DeviceHandle: TDeviceHandle;
  Say: TProfileSay;
  Peers: TList;
  SdpListener, AvdtpListener, AvctpListener, AttListener: TKernelL2capChannel;
  RfcommListener: TKernelRfcommChannel;
  { Incoming SDP channels being served (closed by the asker). }
  SdpServed: TList;
  WidebandSpeech: Boolean;

function SameAddressAs(const A, B: TAbiBluetoothAddress): Boolean;
begin
  Result := CompareMem(@A, @B, SizeOf(A));
end;

function AddressText(const Address: TAbiBluetoothAddress): string;
var
  Index: Integer;
begin
  Result := '';
  for Index := High(Address) downto 0 do
  begin
    Result := Result + IntToHex(Address[Index], 2);
    if Index > 0 then
      Result := Result + ':';
  end;
end;

function FindPeer(const Address: TAbiBluetoothAddress): TPeer;
var
  Index: Integer;
begin
  for Index := 0 to Peers.Count - 1 do
    if SameAddressAs(TPeer(Peers[Index]).Address, Address) then
      Exit(TPeer(Peers[Index]));
  Result := nil;
end;

function PeerFor(const Address: TAbiBluetoothAddress; AddressType: Byte): TPeer;
begin
  Result := FindPeer(Address);
  if Result <> nil then
    Exit;
  Result := TPeer.Create;
  Result.Address := Address;
  Result.AddressType := AddressType;
  Result.StartedAt := GetTickCount64;
  Peers.Add(Result);
end;

procedure FreeAndNilChannel(var Channel: TKernelL2capChannel);
begin
  FreeAndNil(Channel);
end;

{ --- The peer's callbacks ------------------------------------------------- }

destructor TPeer.Destroy;
begin
  FreeAndNil(Sdp);
  FreeAndNil(SdpChannel);
  FreeAndNil(Source);
  FreeAndNil(Signalling);
  FreeAndNil(Media);
  FreeAndNil(Avrcp);
  FreeAndNil(AvrcpHid);
  FreeAndNil(Control);
  FreeAndNil(Gateway);
  FreeAndNil(Rfcomm);
  FreeAndNil(Gatt);
  FreeAndNil(GattHid);
  FreeAndNil(Att);
  inherited Destroy;
end;

function TPeer.IsEmpty: Boolean;
begin
  Result := (SdpChannel = nil) and (Signalling = nil) and (Media = nil) and (Control = nil) and (Rfcomm = nil) and
    (Att = nil);
end;

procedure TPeer.OpenMedia;
begin
  { The initiator of Open opens the media transport (AVDTP 6.11). }
  FreeAndNil(Media);
  Media := TKernelL2capChannel.Create;
  MediaOpened := False;
  if Media.Connect(Address, AddressType, AvdtpPsm, 0, L2capModeBasic, L2capSecurityMedium) <> ErrorNone then
  begin
    Say('A2DP: the media channel could not be opened');
    FreeAndNil(Media);
  end;
end;

procedure TPeer.MediaReady(const Configuration: TAbiA2dpConfiguration);
var
  Status: LongInt;
begin
  if Media = nil then
    Exit;
  Status := Media.HandToA2dp(Configuration);
  if Status = ErrorNone then
    Say(Format('A2DP %s: SBC %d Hz, %d blocks, %d subbands, bitpool %d, handed to the kernel',
      [AddressText(Address), Configuration.SamplingFrequency, Configuration.Blocks, Configuration.Subbands,
      Configuration.Bitpool]))
  else
    Say(Format('A2DP %s: the kernel did not take the media channel (%d)', [AddressText(Address), Status]));
end;

procedure TPeer.StreamingChanged(Streaming: Boolean);
begin
  if Media <> nil then
    Media.SetStreaming(Streaming);
  if Avrcp <> nil then
    Avrcp.SetPlaying(Streaming);
end;

procedure TPeer.Bind(Flags, Codec: LongWord);
var
  Voice: TAbiBluetoothVoice;
begin
  FillChar(Voice, SizeOf(Voice), 0);
  Voice.Address := Address;
  Voice.AddressType := AddressType;
  Voice.Flags := Flags;
  Voice.Codec := Codec;
  DeviceCall(ControlBluetoothBindVoice, @Voice, SizeOf(Voice), ControlDataIn);
end;

procedure TPeer.ConnectVoice(Flags, Codec: LongWord);
var
  Voice: TAbiBluetoothVoice;
begin
  FillChar(Voice, SizeOf(Voice), 0);
  Voice.Address := Address;
  Voice.AddressType := AddressType;
  Voice.Flags := Flags;
  Voice.Codec := Codec;
  DeviceCall(ControlBluetoothBindVoice, @Voice, SizeOf(Voice), ControlDataIn);
  DeviceCall(ControlBluetoothConnectVoice, @Voice, SizeOf(Voice), ControlDataIn);
end;

procedure TPeer.DisconnectVoice;
var
  Voice: TAbiBluetoothVoice;
begin
  FillChar(Voice, SizeOf(Voice), 0);
  Voice.Address := Address;
  Voice.AddressType := AddressType;
  DeviceCall(ControlBluetoothDisconnectVoice, @Voice, SizeOf(Voice), ControlDataIn);
end;

procedure TPeer.BatteryChanged(Level: Byte);
begin
  Say(Format('%s: battery %d%%', [AddressText(Address), Level]));
end;

procedure StartGateway(Peer: TPeer; Headset: Boolean);
begin
  FreeAndNil(Peer.Gateway);
  Peer.Gateway := THandsFreeGateway.Create(Peer.Rfcomm, Headset, WidebandSpeech);
  Peer.Gateway.OnBind := @Peer.Bind;
  Peer.Gateway.OnConnectVoice := @Peer.ConnectVoice;
  Peer.Gateway.OnDisconnectVoice := @Peer.DisconnectVoice;
end;

procedure GiveHidDescriptor(const HidRecord: THidRecord);
var
  Request: ^TAbiBluetoothHidDescriptor;
begin
  New(Request);
  try
    FillChar(Request^, SizeOf(Request^), 0);
    Request^.Address := HidRecord.Address;
    Request^.AddressType := HidRecord.AddressType;
    Request^.Length := Length(HidRecord.Descriptor);
    Request^.Vendor := HidRecord.Vendor;
    Request^.Product := HidRecord.Product;
    Request^.Version := HidRecord.Version;
    Request^.Country := HidRecord.Country;
    if Length(HidRecord.Descriptor) > 0 then
      Move(HidRecord.Descriptor[0], Request^.Data[0], Length(HidRecord.Descriptor));
    DeviceCall(ControlBluetoothLoadHidDescriptor, Request, SizeOf(Request^), ControlDataIn);
  finally
    Dispose(Request);
  end;
end;

procedure TPeer.SdpDone(Client: TSdpClient; Found: Boolean);
var
  Descriptor: TBytes;
  HidRecord: THidRecord;
  ServerChannel: Byte;
  Features: Word;
begin
  case SdpPurpose of
    SdpForHid:
      if Found and Client.HidDescriptor(Descriptor) then
      begin
        FillChar(HidRecord, SizeOf(HidRecord), 0);
        HidRecord.Address := Address;
        HidRecord.AddressType := AddressType;
        HidRecord.Descriptor := Descriptor;
        StoreHidRecord(HidRecord);
        GiveHidDescriptor(HidRecord);
        Say(Format('HID %s: report descriptor of %d bytes from SDP', [AddressText(Address), Length(Descriptor)]));
      end
      else
        Say(Format('HID %s: no report descriptor in its SDP record', [AddressText(Address)]));
    SdpForHandsFree, SdpForHeadset:
      if Found and Client.RfcommChannel(ServerChannel, Features) then
      begin
        FreeAndNil(Rfcomm);
        Rfcomm := TKernelRfcommChannel.Create;
        RfcommOpened := False;
        if Rfcomm.Connect(Address, AddressType, ServerChannel) = ErrorNone then
        begin
          if SdpPurpose = SdpForHandsFree then
            Rfcomm.Keep(TagHandsFree)
          else
            Rfcomm.Keep(TagHeadset);
          StartGateway(Self, SdpPurpose = SdpForHeadset);
        end
        else
          FreeAndNil(Rfcomm);
      end
      else if SdpPurpose = SdpForHandsFree then
      begin
        { No hands-free unit: a headset (HSP) then. }
        SdpPurpose := SdpForHeadset;
        FreeAndNil(Sdp);
        Sdp := TSdpClient.Create(SdpChannel, UuidHeadset, $0000, $FFFF);
        Sdp.OnDone := @SdpDone;
        Sdp.Opened;
        Exit;
      end;
  end;
  { The SDP channel is done with (closed when the client is freed on
    the next round). }
  if SdpChannel <> nil then
    SdpChannel.Disconnect;
end;

procedure StartSdpQuery(Peer: TPeer; Purpose: TSdpPurpose);
var
  Uuid, First, Last: Word;
begin
  if Peer.SdpChannel <> nil then
    Exit;
  Peer.SdpPurpose := Purpose;
  Peer.SdpChannel := TKernelL2capChannel.Create;
  Peer.SdpOpened := False;
  if Peer.SdpChannel.Connect(Peer.Address, Peer.AddressType, SdpPsm, 0, L2capModeBasic, L2capSecuritySdp) <>
     ErrorNone then
  begin
    FreeAndNil(Peer.SdpChannel);
    Exit;
  end;
  if Purpose = SdpForHid then
  begin
    Uuid := UuidHumanInterface;
    First := AttributeHidDescriptorList;
    Last := AttributeHidDescriptorList;
  end
  else
  begin
    Uuid := UuidHandsFree;
    First := $0000;
    Last := $FFFF;
  end;
  Peer.Sdp := TSdpClient.Create(Peer.SdpChannel, Uuid, First, Last);
  Peer.Sdp.OnDone := @Peer.SdpDone;
end;

procedure StartSource(Peer: TPeer; Channel: TKernelL2capChannel);
begin
  FreeAndNil(Peer.Source);
  Peer.Signalling := Channel;
  Peer.Signalling.Keep(TagAvdtp);
  Peer.Source := TAvdtpSource.Create(Channel);
  Peer.Source.OnOpenMedia := @Peer.OpenMedia;
  Peer.Source.OnMediaReady := @Peer.MediaReady;
  Peer.Source.OnStreaming := @Peer.StreamingChanged;
end;

procedure StartAvrcp(Peer: TPeer; Channel: TKernelL2capChannel);
begin
  FreeAndNil(Peer.Avrcp);
  FreeAndNil(Peer.Control);
  Peer.Control := Channel;
  Peer.Control.Keep(TagAvctp);
  if Peer.AvrcpHid = nil then
    Peer.AvrcpHid := TUserHidDevice.Create;
  Peer.Avrcp := TAvrcpTarget.Create(Channel, Peer.AvrcpHid);
end;

procedure StartGatt(Peer: TPeer; Channel: TKernelL2capChannel);
begin
  FreeAndNil(Peer.Gatt);
  Peer.Att := Channel;
  if Peer.GattHid = nil then
    Peer.GattHid := TUserHidDevice.Create;
  Peer.Gatt := TGattClient.Create(Channel, Peer.GattHid, Peer.Name);
  Peer.Gatt.OnBattery := @Peer.BatteryChanged;
  Peer.Gatt.Start;
end;

{ --- Start and recovery ---------------------------------------------------- }

function Listen(Psm, Cid: Word; Mode: Byte; Security: LongWord; const What: string): TKernelL2capChannel;
begin
  Result := TKernelL2capChannel.Create;
  if Result.Listen(Psm, Cid, Mode, Security) <> ErrorNone then
  begin
    Say('could not listen for ' + What);
    FreeAndNil(Result);
  end;
end;

procedure RecoverKept;
var
  L2capList: TAbiL2capList;
  RfcommList: TAbiRfcommList;
  Index: Integer;
  Entry: TAbiL2capEntry;
  Channel: TKernelL2capChannel;
  Rfcomm: TKernelRfcommChannel;
  Peer: TPeer;
  Agreed: TAbiA2dpConfiguration;
  Taken: Integer;
begin
  Taken := 0;
  if ListKeptL2cap(L2capList) then
  begin
    { The signalling first, so the media finds its stream. }
    for Index := 0 to Integer(L2capList.Count) - 1 do
    begin
      Entry := L2capList.Entries[Index];
      if (Entry.Tag <> TagAvdtp) and (Entry.Tag <> TagAvctp) then
        Continue;
      Channel := TKernelL2capChannel.Create;
      if Channel.Attach(Entry.Id) <> ErrorNone then
      begin
        Channel.Free;
        Continue;
      end;
      Peer := PeerFor(Entry.Address, Entry.AddressType);
      Peer.SignallingOpened := True;
      if Entry.Tag = TagAvdtp then
        StartSource(Peer, Channel)
      else
        StartAvrcp(Peer, Channel);
      Inc(Taken);
    end;
    for Index := 0 to Integer(L2capList.Count) - 1 do
    begin
      Entry := L2capList.Entries[Index];
      if (Entry.Flags and L2capEntryHandedOff) = 0 then
        Continue;
      Peer := FindPeer(Entry.Address);
      Channel := TKernelL2capChannel.Create;
      if (Peer = nil) or (Peer.Source = nil) or (Channel.Attach(Entry.Id) <> ErrorNone) or
         (Channel.GetA2dp(Agreed) <> ErrorNone) then
      begin
        { A stream whose signalling went: it stays the kernel's until
          the link goes. }
        Channel.Free;
        Continue;
      end;
      Peer.Media := Channel;
      Peer.MediaOpened := True;
      Peer.Source.Restore(Agreed);
      Say(Format('A2DP %s: the stream taken back after a restart (%s)', [AddressText(Entry.Address),
        BoolToStr(Agreed.Streaming <> 0, 'streaming', 'suspended')]));
      Inc(Taken);
    end;
  end;
  if ListKeptRfcomm(RfcommList) then
    for Index := 0 to Integer(RfcommList.Count) - 1 do
    begin
      if (RfcommList.Entries[Index].Tag <> TagHandsFree) and (RfcommList.Entries[Index].Tag <> TagHeadset) then
        Continue;
      Rfcomm := TKernelRfcommChannel.Create;
      if Rfcomm.Attach(RfcommList.Entries[Index].Id) <> ErrorNone then
      begin
        Rfcomm.Free;
        Continue;
      end;
      Peer := PeerFor(RfcommList.Entries[Index].Address, RfcommList.Entries[Index].AddressType);
      Peer.Rfcomm := Rfcomm;
      Peer.RfcommOpened := True;
      StartGateway(Peer, RfcommList.Entries[Index].Tag = TagHeadset);
      { The service level connection was up: bound again, CVSD until
        the next codec negotiation. }
      Peer.Gateway.At.ServiceLevelUp := True;
      Peer.Gateway.At.SelectedCodec := CodecCvsd;
      Peer.Gateway.Opened;
      Inc(Taken);
    end;
  if Taken > 0 then
    Say(Format('%d channels taken back from before the restart', [Taken]));
end;

procedure StartProfiles(Control: TDeviceControl; Handle: TDeviceHandle; Log: TProfileSay);
begin
  DeviceCall := Control;
  DeviceHandle := Handle;
  Say := Log;
  Peers := TList.Create;
  SdpServed := TList.Create;
  SdpListener := Listen(SdpPsm, 0, L2capModeBasic, L2capSecuritySdp, 'SDP');
  AvdtpListener := Listen(AvdtpPsm, 0, L2capModeBasic, L2capSecurityMedium, 'AVDTP');
  AvctpListener := Listen(AvctpPsm, 0, L2capModeBasic, L2capSecurityMedium, 'AVCTP');
  AttListener := Listen(0, L2capCidAttribute, L2capModeBasic, L2capSecurityLow, 'ATT');
  RfcommListener := TKernelRfcommChannel.Create;
  if RfcommListener.Listen(HandsFreeServerChannel) <> ErrorNone then
  begin
    Say('could not listen on RFCOMM channel 1 (hands-free gateway)');
    FreeAndNil(RfcommListener);
  end;
  RecoverKept;
end;

procedure StopProfiles;
var
  Index: Integer;
begin
  if Peers = nil then
    Exit;
  for Index := 0 to Peers.Count - 1 do
    TPeer(Peers[Index]).Free;
  FreeAndNil(Peers);
  for Index := 0 to SdpServed.Count - 1 do
    TKernelL2capChannel(SdpServed[Index]).Free;
  FreeAndNil(SdpServed);
  FreeAndNil(SdpListener);
  FreeAndNil(AvdtpListener);
  FreeAndNil(AvctpListener);
  FreeAndNil(AttListener);
  FreeAndNil(RfcommListener);
end;

procedure ProfilesAdapterReady;
var
  Codecs: Int64;
  Index: Integer;
begin
  { The kernel answers with the codec bits in Information, the call's
    result. }
  Codecs := -1;
  if DeviceHandle() >= 0 then
    Codecs := KernelControlHandle(DeviceHandle(), ControlBluetoothGetVoiceCodecs, 0);
  WidebandSpeech := (Codecs > 0) and ((Codecs and BluetoothVoiceCodecMsbc) <> 0);
  if WidebandSpeech then
    SetSdpGatewayFeatures(GatewayFeatureWidebandSpeech)
  else
    SetSdpGatewayFeatures(0);
  for Index := 0 to High(HidRecords) do
    GiveHidDescriptor(HidRecords[Index]);
end;

{ --- Events ----------------------------------------------------------------- }

procedure ProfilesEvent(const Event: TAbiBluetoothEvent);
var
  Peer: TPeer;
  Channel: TKernelL2capChannel;
  IsLe: Boolean;
begin
  case Event.Kind of
    BluetoothEventConnected:
      begin
        if Event.Status <> 0 then
          Exit;
        IsLe := Event.AddressType <> BluetoothAddressBrEdr;
        Peer := PeerFor(Event.Address, Event.AddressType);
        Peer.Name := StrPas(@Event.Text[0]);
        if IsLe then
        begin
          { Every secured LE link: its GATT client (a bonded mouse at
            boot too, as bluetoothd's device_attach_att). }
          if Peer.Att = nil then
          begin
            Channel := TKernelL2capChannel.Create;
            if Channel.Connect(Event.Address, Event.AddressType, 0, L2capCidAttribute, L2capModeBasic,
              L2capSecurityLow) = ErrorNone then
              StartGatt(Peer, Channel)
            else
              Channel.Free;
          end;
        end
        else if ((Event.Flags and BluetoothEventUserInitiated) <> 0) and
          ((Event.Value and BluetoothDeviceIsAudio) <> 0) then
        begin
          { The user connected headphones or a headset: A2DP first, the
            hands-free unit by SDP. }
          if Peer.Signalling = nil then
          begin
            Channel := TKernelL2capChannel.Create;
            if Channel.Connect(Event.Address, Event.AddressType, AvdtpPsm, 0, L2capModeBasic,
              L2capSecurityMedium) = ErrorNone then
            begin
              StartSource(Peer, Channel);
              Peer.SignallingOpened := False;
            end
            else
              Channel.Free;
          end;
          if Peer.Rfcomm = nil then
            StartSdpQuery(Peer, SdpForHandsFree);
        end;
      end;
    BluetoothEventDisconnected:
      begin
        Peer := FindPeer(Event.Address);
        if Peer <> nil then
        begin
          Peers.Remove(Peer);
          Peer.Free;
        end;
      end;
    BluetoothEventHidDescriptorWanted:
      begin
        Peer := PeerFor(Event.Address, Event.AddressType);
        if FindHidRecord(Event.Address) >= 0 then
          GiveHidDescriptor(HidRecords[FindHidRecord(Event.Address)])
        else
          StartSdpQuery(Peer, SdpForHid);
      end;
    BluetoothEventVoiceWanted:
      begin
        Peer := FindPeer(Event.Address);
        if (Peer <> nil) and (Peer.Gateway <> nil) then
          Peer.Gateway.WantVoice(Event.Value <> 0);
      end;
    BluetoothEventVoiceState:
      begin
        Peer := FindPeer(Event.Address);
        if (Peer <> nil) and (Peer.Gateway <> nil) then
          Peer.Gateway.VoiceState(Event.Status, Event.Value);
      end;
    BluetoothEventMediaWanted:
      begin
        Peer := FindPeer(Event.Address);
        if (Peer <> nil) and (Peer.Source <> nil) then
          Peer.Source.WantStreaming(Event.Value <> 0, GetTickCount64);
      end;
  end;
end;

{ --- Polling ---------------------------------------------------------------- }

function ProfileHandles: THandleList;
var
  Count: Integer;

  procedure Add(Handle: Int64);
  begin
    if Handle < 0 then
      Exit;
    if Count >= Length(Result) then
      SetLength(Result, Count + 16);
    Result[Count] := Handle;
    Inc(Count);
  end;

  procedure AddL2cap(Channel: TKernelL2capChannel);
  begin
    if Channel <> nil then
      Add(Channel.Handle);
  end;

var
  Index: Integer;
  Peer: TPeer;
begin
  Result := nil;
  Count := 0;
  if Peers = nil then
    Exit;
  AddL2cap(SdpListener);
  AddL2cap(AvdtpListener);
  AddL2cap(AvctpListener);
  AddL2cap(AttListener);
  if RfcommListener <> nil then
    Add(RfcommListener.Handle);
  for Index := 0 to SdpServed.Count - 1 do
    AddL2cap(TKernelL2capChannel(SdpServed[Index]));
  for Index := 0 to Peers.Count - 1 do
  begin
    Peer := TPeer(Peers[Index]);
    AddL2cap(Peer.SdpChannel);
    AddL2cap(Peer.Signalling);
    AddL2cap(Peer.Media);
    AddL2cap(Peer.Control);
    AddL2cap(Peer.Att);
    if Peer.Rfcomm <> nil then
      Add(Peer.Rfcomm.Handle);
    if Peer.GattHid <> nil then
      Add(Peer.GattHid.Handle);
  end;
  SetLength(Result, Count);
end;

procedure TakeIncoming;
var
  Entry: TAbiL2capEntry;
  RfcommEntry: TAbiRfcommEntry;
  Channel: TKernelL2capChannel;
  Rfcomm: TKernelRfcommChannel;
  Peer: TPeer;
begin
  if SdpListener <> nil then
    while SdpListener.NextIncoming(Entry) do
    begin
      Channel := TKernelL2capChannel.Create;
      if Channel.Attach(Entry.Id) = ErrorNone then
        SdpServed.Add(Channel)
      else
        Channel.Free;
    end;
  if AvdtpListener <> nil then
    while AvdtpListener.NextIncoming(Entry) do
    begin
      Channel := TKernelL2capChannel.Create;
      if Channel.Attach(Entry.Id) <> ErrorNone then
      begin
        Channel.Free;
        Continue;
      end;
      Peer := PeerFor(Entry.Address, Entry.AddressType);
      if (Peer.Source <> nil) and Peer.Source.WaitsForMedia and (Peer.Media = nil) then
      begin
        { The second channel after Open: the media transport. }
        Peer.Media := Channel;
        Peer.MediaOpened := True;
        Peer.Source.MediaOpened;
      end
      else
      begin
        FreeAndNil(Peer.Source);
        FreeAndNil(Peer.Signalling);
        StartSource(Peer, Channel);
        Peer.SignallingOpened := True;
      end;
    end;
  if AvctpListener <> nil then
    while AvctpListener.NextIncoming(Entry) do
    begin
      Channel := TKernelL2capChannel.Create;
      if Channel.Attach(Entry.Id) <> ErrorNone then
      begin
        Channel.Free;
        Continue;
      end;
      StartAvrcp(PeerFor(Entry.Address, Entry.AddressType), Channel);
    end;
  if AttListener <> nil then
    while AttListener.NextIncoming(Entry) do
    begin
      Peer := PeerFor(Entry.Address, Entry.AddressType);
      Channel := TKernelL2capChannel.Create;
      if (Peer.Att <> nil) or (Channel.Attach(Entry.Id) <> ErrorNone) then
      begin
        Channel.Free;
        Continue;
      end;
      StartGatt(Peer, Channel);
    end;
  if RfcommListener <> nil then
    while RfcommListener.NextIncoming(RfcommEntry) do
    begin
      Rfcomm := TKernelRfcommChannel.Create;
      if Rfcomm.Attach(RfcommEntry.Id) <> ErrorNone then
      begin
        Rfcomm.Free;
        Continue;
      end;
      Peer := PeerFor(RfcommEntry.Address, RfcommEntry.AddressType);
      FreeAndNil(Peer.Gateway);
      FreeAndNil(Peer.Rfcomm);
      Peer.Rfcomm := Rfcomm;
      Peer.Rfcomm.Keep(TagHandsFree);
      Peer.RfcommOpened := True;
      StartGateway(Peer, False);
    end;
end;

{ Reads every SDU waiting on Channel; False once it closed. }
function Pump(Channel: TKernelL2capChannel; out Frames: TList): Boolean;
var
  Data: TBytes;
  Count: LongInt;
  Copy: ^TBytes;
begin
  Frames := TList.Create;
  Channel.Refresh;
  repeat
    Count := Channel.Receive(Data);
    if Count > 0 then
    begin
      New(Copy);
      Copy^ := Data;
      Frames.Add(Copy);
    end;
  until Count <= 0;
  Result := not Channel.IsClosed;
end;

procedure FreeFrames(Frames: TList);
var
  Index: Integer;
begin
  for Index := 0 to Frames.Count - 1 do
    Dispose(PBytes(Frames[Index]));
  Frames.Free;
end;

type
  TFrameHandler = procedure(Data: PByte; Length: LongWord) of object;

function PumpInto(Channel: TKernelL2capChannel; Handler: TFrameHandler): Boolean;
var
  Frames: TList;
  Index: Integer;
  Frame: PBytes;
begin
  Result := Pump(Channel, Frames);
  for Index := 0 to Frames.Count - 1 do
  begin
    Frame := PBytes(Frames[Index]);
    if Length(Frame^) > 0 then
      Handler(@Frame^[0], Length(Frame^));
  end;
  FreeFrames(Frames);
end;

procedure ServeSdp;
var
  Index: Integer;
  Channel: TKernelL2capChannel;
  Frames: TList;
  Frame: PBytes;
  Answer: TBytes;
  Open: Boolean;
  FrameIndex: Integer;
begin
  for Index := SdpServed.Count - 1 downto 0 do
  begin
    Channel := TKernelL2capChannel(SdpServed[Index]);
    Open := Pump(Channel, Frames);
    for FrameIndex := 0 to Frames.Count - 1 do
    begin
      Frame := PBytes(Frames[FrameIndex]);
      if Length(Frame^) = 0 then
        Continue;
      Answer := AnswerSdp(@Frame^[0], Length(Frame^), Channel.SendMtu);
      if Length(Answer) > 0 then
        Channel.SendBytes(Answer);
    end;
    FreeFrames(Frames);
    if not Open then
    begin
      Channel.Free;
      SdpServed.Delete(Index);
    end;
  end;
end;

procedure AvdtpReceived(Peer: TPeer; Data: PByte; Length: LongWord);
begin
  Peer.Source.Received(Data, Length, GetTickCount64);
end;

type
  { Binds a peer's AVDTP source to the frame handler's shape. }
  TSourceAdapter = class
    Peer: TPeer;
    procedure Received(Data: PByte; Length: LongWord);
  end;

procedure TSourceAdapter.Received(Data: PByte; Length: LongWord);
begin
  AvdtpReceived(Peer, Data, Length);
end;

procedure ServicePeer(Peer: TPeer);
var
  Adapter: TSourceAdapter;
  ReportType: Byte;
  Report: TBytes;
  Data: TBytes;
  Count: LongInt;
  Event: TAbiUserHidEvent;
  Now: QWord;
begin
  Now := GetTickCount64;
  { SDP queries. }
  if Peer.SdpChannel <> nil then
  begin
    Peer.SdpChannel.Refresh;
    if Peer.SdpChannel.IsOpen and not Peer.SdpOpened then
    begin
      Peer.SdpOpened := True;
      if Peer.Sdp <> nil then
        Peer.Sdp.Opened;
    end;
    if (Peer.Sdp <> nil) and not PumpInto(Peer.SdpChannel, @Peer.Sdp.Received) then
    begin
      Peer.Sdp.Closed;
      FreeAndNil(Peer.Sdp);
      FreeAndNil(Peer.SdpChannel);
    end
    else if (Peer.Sdp <> nil) and Peer.Sdp.Finished then
    begin
      FreeAndNil(Peer.Sdp);
      FreeAndNil(Peer.SdpChannel);
    end;
  end;
  { AVDTP signalling: as initiator, Discover once it is open. }
  if (Peer.Signalling <> nil) and (Peer.Source <> nil) then
  begin
    Peer.Signalling.Refresh;
    if Peer.Signalling.IsOpen and not Peer.SignallingOpened then
    begin
      Peer.SignallingOpened := True;
      Peer.Source.Connect(Now);
    end;
    Adapter := TSourceAdapter.Create;
    Adapter.Peer := Peer;
    if not PumpInto(Peer.Signalling, @Adapter.Received) then
    begin
      Peer.Source.MediaClosed;
      FreeAndNil(Peer.Source);
      FreeAndNil(Peer.Signalling);
      FreeAndNil(Peer.Media);
    end
    else
      Peer.Source.Tick(Now);
    Adapter.Free;
  end;
  { The media channel we opened: handed off once open. }
  if (Peer.Media <> nil) and not Peer.MediaOpened then
  begin
    Peer.Media.Refresh;
    if Peer.Media.IsOpen then
    begin
      Peer.MediaOpened := True;
      if Peer.Source <> nil then
        Peer.Source.MediaOpened;
    end
    else if Peer.Media.IsClosed then
      FreeAndNil(Peer.Media);
  end
  else if Peer.Media <> nil then
  begin
    Peer.Media.Refresh;
    if Peer.Media.IsClosed then
    begin
      if Peer.Source <> nil then
        Peer.Source.MediaClosed;
      FreeAndNil(Peer.Media);
    end;
  end;
  { AVRCP. }
  if (Peer.Control <> nil) and (Peer.Avrcp <> nil) then
    if not PumpInto(Peer.Control, @Peer.Avrcp.Received) then
    begin
      FreeAndNil(Peer.Avrcp);
      FreeAndNil(Peer.Control);
    end;
  { The hands-free gateway. }
  if Peer.Rfcomm <> nil then
  begin
    Peer.Rfcomm.Refresh;
    if Peer.Rfcomm.IsOpen and not Peer.RfcommOpened then
    begin
      Peer.RfcommOpened := True;
      if Peer.Gateway <> nil then
        Peer.Gateway.Opened;
    end;
    repeat
      Count := Peer.Rfcomm.Receive(Data);
      if (Count > 0) and (Peer.Gateway <> nil) then
        Peer.Gateway.Received(@Data[0], Count);
    until Count <= 0;
    if Peer.Rfcomm.IsClosed then
    begin
      if Peer.Gateway <> nil then
        Peer.Bind(0, 0);
      FreeAndNil(Peer.Gateway);
      FreeAndNil(Peer.Rfcomm);
    end;
  end;
  { GATT, and the HID device's output reports and start. }
  if (Peer.Att <> nil) and (Peer.Gatt <> nil) then
    if not PumpInto(Peer.Att, @Peer.Gatt.Received) then
    begin
      FreeAndNil(Peer.Gatt);
      FreeAndNil(Peer.GattHid);
      FreeAndNil(Peer.Att);
    end;
  if (Peer.GattHid <> nil) and (Peer.GattHid.Handle > 0) and (Peer.Gatt <> nil) then
    while KernelRead(Peer.GattHid.Handle, @Event, SizeOf(Event)) = SizeOf(Event) do
      case Event.Kind of
        UserHidEventStart:
          Peer.Gatt.HidStarted(LongWord(PQWord(@Event.Data[0])^));
        UserHidEventOutput:
          begin
            ReportType := Event.ReportType;
            SetLength(Report, Event.Size);
            if Event.Size > 0 then
              Move(Event.Data[0], Report[0], Event.Size);
            Peer.Gatt.SendReport(ReportType, Report);
          end;
      end;
end;

procedure ServiceProfiles;
var
  Index: Integer;
  Peer: TPeer;
begin
  if Peers = nil then
    Exit;
  TakeIncoming;
  ServeSdp;
  for Index := Peers.Count - 1 downto 0 do
  begin
    Peer := TPeer(Peers[Index]);
    ServicePeer(Peer);
    if Peer.IsEmpty and (GetTickCount64 > Peer.StartedAt + OpenTimeout) then
    begin
      Peers.Delete(Index);
      Peer.Free;
    end;
  end;
end;

end.
