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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  Bluetooth (/dev/bluetooth, /dev/l2cap, /dev/rfcomm and /dev/uhid;
  kernel/bluetooth, the profiles in the Bluetooth service). Included at
  the end of Abi.SystemCalls.inc. The devices besides /dev/bluetooth
  and the requests for the profiles are described below, before their
  definitions; BluetoothAbiVersion counts their changes.

  /dev/bluetooth is root's alone (rw-------) and one open at a time:
  the Bluetooth service (/bin/bluetoothservice) holds it, and everyone
  else asks the service (Sys.BluetoothService). It drives the first
  Bluetooth controller.

  Reads return whole TAbiBluetoothEvent records and never wait (none
  ready: ErrorWouldBlock); the handle is ready while events wait.

  Requests (CallControlHandleWithData with the record named, or
  CallControlHandle with a number):

  - ControlBluetoothGetState: TAbiBluetoothState.
  - ControlBluetoothSetPower (number): 1 on, 0 off.
  - ControlBluetoothScan (number): seconds of inquiry and LE scanning
    (0 stops a scan).
  - ControlBluetoothSetDiscoverable (number): 1 lets other devices find
    and pair with this one (until 0, or the power goes off).
  - ControlBluetoothListDevices: TAbiBluetoothDeviceList, every device
    known (found by a scan, paired or connected).
  - ControlBluetoothPair, ...Connect, ...Disconnect, ...Remove:
    TAbiBluetoothAddressRequest. Pairing connects, authenticates and
    bonds; connecting brings up the device's profiles (HID, audio);
    removing disconnects and forgets its keys.
  - ControlBluetoothAnswer: TAbiBluetoothAnswer, the user's answer to
    a confirmation, passkey or PIN event.
  - ControlBluetoothLoadKey: TAbiBluetoothKey, a stored bond (the
    service gives every stored one after it opens the device).
}

const
  ControlBluetoothGetState = 700;
  ControlBluetoothSetPower = 701;
  ControlBluetoothScan = 702;
  ControlBluetoothSetDiscoverable = 703;
  ControlBluetoothListDevices = 704;
  ControlBluetoothPair = 705;
  ControlBluetoothConnect = 706;
  ControlBluetoothDisconnect = 707;
  ControlBluetoothRemove = 708;
  ControlBluetoothAnswer = 709;
  ControlBluetoothLoadKey = 710;

  BluetoothNameLength = 64;
  BluetoothMaximumDevices = 48;

  { Address types. }
  BluetoothAddressBrEdr = 0;
  BluetoothAddressLePublic = 1;
  BluetoothAddressLeRandom = 2;

  { TAbiBluetoothState.Setup: where bringing the controller up is.
    Firmware covers the whole setup (the vendor's firmware and the
    standard initialization; Message says which part is being done). }
  BluetoothSetupNone = 0;
  BluetoothSetupFirmware = 1;
  BluetoothSetupReady = 2;
  BluetoothSetupFailed = 3;

  { TAbiBluetoothDevice.Flags. }
  BluetoothDevicePaired = $0001;
  BluetoothDeviceConnected = $0002;
  { Seen by the latest scan. }
  BluetoothDeviceFound = $0004;
  BluetoothDeviceEncrypted = $0008;
  { Profiles running on the connection. }
  BluetoothDeviceHidActive = $0010;
  BluetoothDeviceAudioActive = $0020;
  { What the device is (class of device, appearance or services). }
  BluetoothDeviceIsHid = $0100;
  BluetoothDeviceIsAudio = $0200;
  BluetoothDeviceIsLowEnergy = $0400;
  BluetoothDeviceIsBrEdr = $0800;

  { TAbiBluetoothEvent.Kind. }
  BluetoothEventState = 1;
  BluetoothEventDeviceFound = 2;
  BluetoothEventScanFinished = 3;
  { Numeric comparison: Value is the six digits both sides show;
    Flags BluetoothEventJustWorks when there is no number (just works,
    the device asked). Answer yes or no. }
  BluetoothEventConfirm = 4;
  { Value is the passkey to type on the device (a keyboard), then
    Enter. Nothing to answer (No cancels). }
  BluetoothEventPasskeyDisplay = 5;
  { The device shows a passkey to type here: answer with Value. }
  BluetoothEventPasskeyRequest = 6;
  { A legacy device asks for a PIN: answer with Text. }
  BluetoothEventPinRequest = 7;
  { Pairing ended: Status 0 or the HCI/SMP failure code, Text why. }
  BluetoothEventPairingDone = 8;
  { A bond to store: Key. }
  BluetoothEventKeyCreated = 9;
  BluetoothEventConnected = 10;
  BluetoothEventDisconnected = 11;
  { The device's profile came up or went (Flags: what runs). }
  BluetoothEventProfiles = 12;

  BluetoothEventJustWorks = $0001;

  { TAbiBluetoothKey.Kinds. }
  BluetoothKeyLink = $0001;
  BluetoothKeyLongTerm = $0002;
  BluetoothKeyIdentity = $0004;

type
  TAbiBluetoothAddress = array[0..5] of Byte;

  TAbiBluetoothState = record
    { 1 if there is a controller. }
    Present: LongWord;
    Powered: LongWord;
    Scanning: LongWord;
    Discoverable: LongWord;
    Setup: LongWord;
    Address: TAbiBluetoothAddress;
    Reserved: Word;
    { HCI and LMP versions, the manufacturer (company id) and LMP
      subversion. }
    HciVersion: LongWord;
    Manufacturer: LongWord;
    LmpSubversion: LongWord;
    Name: array[0..BluetoothNameLength - 1] of Char;
    { The adapter ("Intel AX210 (8087:0032)") and its firmware file. }
    Adapter: array[0..63] of Char;
    Firmware: array[0..63] of Char;
    { Why the setup failed, or empty. }
    Message: array[0..95] of Char;
  end;
  PAbiBluetoothState = ^TAbiBluetoothState;

  TAbiBluetoothDevice = record
    Address: TAbiBluetoothAddress;
    AddressType: Byte;
    Reserved: Byte;
    Flags: LongWord;
    ClassOfDevice: LongWord;
    Appearance: Word;
    Reserved2: Word;
    { dBm of the last advertisement or inquiry answer; 0 unknown. }
    Rssi: LongInt;
    Name: array[0..BluetoothNameLength - 1] of Char;
  end;
  PAbiBluetoothDevice = ^TAbiBluetoothDevice;

  TAbiBluetoothDeviceList = record
    Count: LongWord;
    Reserved: LongWord;
    Devices: array[0..BluetoothMaximumDevices - 1] of TAbiBluetoothDevice;
  end;
  PAbiBluetoothDeviceList = ^TAbiBluetoothDeviceList;

  TAbiBluetoothAddressRequest = record
    Address: TAbiBluetoothAddress;
    AddressType: Byte;
    Reserved: Byte;
  end;
  PAbiBluetoothAddressRequest = ^TAbiBluetoothAddressRequest;

  TAbiBluetoothAnswer = record
    Address: TAbiBluetoothAddress;
    AddressType: Byte;
    { 1 yes (or the passkey/PIN given), 0 no. }
    Accept: Byte;
    Value: LongWord;
    Text: array[0..15] of Char;
  end;
  PAbiBluetoothAnswer = ^TAbiBluetoothAnswer;

  { A bond: BR/EDR link key, LE long term key (with its EDIV and Rand
    for legacy pairing) and identity resolving key. }
  TAbiBluetoothKey = record
    Address: TAbiBluetoothAddress;
    AddressType: Byte;
    LinkKeyType: Byte;
    Kinds: LongWord;
    LinkKey: array[0..15] of Byte;
    LongTermKey: array[0..15] of Byte;
    Rand: QWord;
    Ediv: Word;
    KeySize: Byte;
    { Bit 0 authenticated (MITM), bit 1 LE Secure Connections. }
    LongTermFlags: Byte;
    Reserved: LongWord;
    IdentityKey: array[0..15] of Byte;
    { What the device is, so it can be listed and reconnected. }
    ClassOfDevice: LongWord;
    Appearance: Word;
    Reserved2: Word;
    Name: array[0..BluetoothNameLength - 1] of Char;
  end;
  PAbiBluetoothKey = ^TAbiBluetoothKey;

  TAbiBluetoothEvent = record
    Kind: LongWord;
    Flags: LongWord;
    Address: TAbiBluetoothAddress;
    AddressType: Byte;
    Reserved: Byte;
    Status: LongWord;
    Value: LongWord;
    Text: array[0..BluetoothNameLength - 1] of Char;
    Key: TAbiBluetoothKey;
  end;
  PAbiBluetoothEvent = ^TAbiBluetoothEvent;

{
  The Bluetooth profiles in the Bluetooth service, as BlueZ's
  bluetoothd has them (docs/architecture/bluetooth.md, "Profiles in the
  service"): /dev/bluetooth's requests and events for them, /dev/l2cap,
  /dev/rfcomm and /dev/uhid.

  Version 1 was /dev/bluetooth alone (the whole stack in the kernel).
  Version 2: the profiles moved to the service: the L2CAP and RFCOMM
  channel devices, the user-mode HID device, the A2DP media hand-off,
  the voice link bound to the hands-free state, HID descriptors given
  to the kernel's HID host.

  --- /dev/bluetooth, new requests and events ---

  - ControlBluetoothLoadHidDescriptor: TAbiBluetoothHidDescriptor, a
    classic HID device's report descriptor (its SDP record's 0206h, as
    bluetoothd gives HIDPCONNADD's rd_data). The kernel's HID host
    (hidp) keeps it with the device and takes the device's control and
    interrupt channels by itself, so a bonded keyboard reconnects and
    types with the service down. The service gives every stored one
    after the bonds.
  - ControlBluetoothConnectHid: TAbiBluetoothAddressRequest: the HID
    host opens the device's channels (after its descriptor was given).
  - ControlBluetoothGetVoiceCodecs: the voice codecs the controller can
    carry (Information: BluetoothVoiceCodec* bits; mSBC needs
    transparent eSCO), for the hands-free record's features.
  - ControlBluetoothBindVoice: TAbiBluetoothVoice: the hands-free or
    headset unit on the device has its service level connection
    (Flags) and the codec chosen (+BCS); the kernel accepts the
    device's voice link with it and opens one when audio is wanted.
    Flags 0 unbinds.
  - ControlBluetoothConnectVoice, ...DisconnectVoice: TAbiBluetoothVoice:
    open (with Codec) or close the voice link now (the service has done
    the codec connection, or the headset's button asked).

  Events (TAbiBluetoothEvent.Kind):
  - BluetoothEventVoiceWanted: Value 1 when something starts recording
    from the hands-free input (audio wanted: the service does +BCS
    and ConnectVoice), 0 when it stops.
  - BluetoothEventVoiceState: the voice link to Address came up (Value
    the codec, Status 0), failed (Status the HCI reason) or went
    (Value 0).
  - BluetoothEventHidDescriptorWanted: a paired HID device opened its
    channels and the kernel has no descriptor for it: the service asks
    its SDP record and gives one (the channels wait 15 s).
  - BluetoothEventMediaWanted: the mixer started (Value 1) or stopped
    (Value 0) the Bluetooth output while a media channel is handed off:
    the service sends AVDTP Start or Suspend and says what happened
    with ControlL2capSetStreaming.

  --- /dev/l2cap: L2CAP channels (as Linux's l2cap_sock.c) ---

  Root's (rw-------), any number of opens; each open is one channel
  (SOCK_SEQPACKET: reads and writes are whole SDUs). Requests:

  - ControlL2capConnect: TAbiL2capConnect: open a channel to Psm (BR/EDR
    basic mode, or LE credit based with Mode L2capModeLeFlowControl), or
    bind the fixed ATT channel (Cid L2capCidAttribute) of an LE link that
    is up. Returns at once; the open becomes ready when it is open or
    refused (ControlL2capGetInfo says which).
  - ControlL2capListen: TAbiL2capListen: incoming channels to Psm (or,
    with Cid L2capCidAttribute, every LE link's ATT channel) are
    accepted and queued on this open; it is ready while one waits.
    PSMs the kernel serves itself (HID 11h and 13h) are refused.
  - ControlL2capNextIncoming: TAbiL2capEntry, the oldest waiting
    channel; ErrorWouldBlock if none. Take it by opening /dev/l2cap
    again and asking ControlL2capAttach with its Id (accept()'s new
    socket). One not taken in 10 s is closed.
  - ControlL2capAttach (number: an Id): this open takes a queued or a
    kept channel.
  - ControlL2capGetInfo: TAbiL2capInfo. Reading it also clears the
    change that made the open ready.
  - ControlL2capKeep (number: a tag, 0 for none): with a tag the channel
    outlives this open: when the open closes (the service ended or
    crashed) the channel stays up, frames that come are kept (up to
    L2capKeptFrames), and a restarted service finds it with
    ControlL2capListKept and takes it with ControlL2capAttach. The tag
    is the service's own (what the channel was for).
  - ControlL2capListKept: TAbiL2capList, the kept channels without an
    open, with their tags.
  - ControlL2capDisconnect: closes the channel (a kept one too).
  - ControlL2capHandToA2dp: TAbiA2dpConfiguration: the channel is an
    AVDTP media transport (opened after AVDTP Open): the kernel's A2DP
    source takes it with this SBC configuration and sends the mixer's
    sound on it, encoded there, so no period crosses into the service.
    The open keeps the stream's control: ControlL2capSetStreaming
    (number: 1 after Start was accepted, 0 after Suspend). A handed-off
    channel is kept whatever ControlL2capKeep said: when the open
    closes, the stream goes on playing; ControlL2capListKept lists it
    (L2capEntryHandedOff) and ControlL2capGetA2dp gives back its
    TAbiA2dpConfiguration and state after an Attach.

  Writes send one SDU (at most the info's SendMtu; ErrorWouldBlock while
  the queue is full or an LE channel has no credits). Reads return one
  SDU (Request.Length too short: ErrorInvalidArgument), 0 bytes once the
  channel closed, ErrorWouldBlock when nothing waits.

  --- /dev/rfcomm: RFCOMM channels (as Linux's rfcomm/sock.c) ---

  Root's, any number of opens; each open is one DLC (a byte stream,
  frames as they came). ControlRfcommConnect (TAbiRfcommConnect),
  ControlRfcommListen (TAbiRfcommConnect: Channel and Security),
  ControlRfcommNextIncoming (TAbiRfcommEntry), ControlRfcommAttach,
  ControlRfcommGetInfo (TAbiRfcommInfo), ControlRfcommKeep,
  ControlRfcommListKept (TAbiRfcommList) and ControlRfcommDisconnect as
  for L2CAP.

  --- /dev/uhid: user-mode HID devices (as Linux's uhid) ---

  Root's, any number of opens; each open is one HID device once
  created: ControlUserHidCreate (TAbiUserHidCreate, UHID_CREATE2) gives
  its report descriptor, and the kernel's HID core parses it as it does
  for USB and classic Bluetooth HID (keyboards, pointers, control keys,
  game controllers). Writes are input reports (UHID_INPUT2: the report
  id first when the descriptor uses ids). Reads return TAbiUserHidEvent
  (UHID_START once created, UHID_OUTPUT for an output or feature report
  the kernel sends: keyboard lights, rumble). Closing destroys the
  device (UHID_DESTROY): its keys and buttons are let go.
}

const
  BluetoothAbiVersion = 2;

  ControlBluetoothLoadHidDescriptor = 711;
  ControlBluetoothConnectHid = 712;
  ControlBluetoothGetVoiceCodecs = 713;
  ControlBluetoothBindVoice = 714;
  ControlBluetoothConnectVoice = 715;
  ControlBluetoothDisconnectVoice = 716;

  BluetoothEventVoiceWanted = 13;
  BluetoothEventVoiceState = 14;
  BluetoothEventHidDescriptorWanted = 15;
  BluetoothEventMediaWanted = 16;

  { TAbiBluetoothEvent.Flags of a Connected event: the user asked for
    this connection (the service connects the device's profiles). }
  BluetoothEventUserInitiated = $0002;

  { HID_MAX_DESCRIPTOR_SIZE. }
  BluetoothHidDescriptorMaximum = 4096;

  { The voice codecs (HFP's codec ids). }
  BluetoothVoiceCodecCvsd = 1;
  BluetoothVoiceCodecMsbc = 2;
  { TAbiBluetoothVoice.Flags. }
  BluetoothVoiceServiceLevel = $0001;
  BluetoothVoiceHeadset = $0002;

  ControlL2capConnect = 720;
  ControlL2capListen = 721;
  ControlL2capNextIncoming = 722;
  ControlL2capAttach = 723;
  ControlL2capGetInfo = 724;
  ControlL2capKeep = 725;
  ControlL2capListKept = 726;
  ControlL2capDisconnect = 727;
  ControlL2capHandToA2dp = 728;
  ControlL2capSetStreaming = 729;
  ControlL2capGetA2dp = 730;

  { Modes (Linux's L2CAP_MODE_*). }
  L2capModeBasic = $00;
  L2capModeLeFlowControl = $80;

  { Security levels (Linux's BT_SECURITY_*): SDP none at all, low none,
    medium encrypted, high encrypted with an authenticated (MITM) key. }
  L2capSecuritySdp = 0;
  L2capSecurityLow = 1;
  L2capSecurityMedium = 2;
  L2capSecurityHigh = 3;

  { The fixed ATT channel (L2CAP_CID_ATT). }
  L2capCidAttribute = $0004;

  { TAbiL2capInfo.State. }
  L2capStateNone = 0;
  L2capStateConnecting = 1;
  L2capStateOpen = 2;
  L2capStateListening = 3;
  L2capStateClosed = 4;

  { TAbiL2capEntry.Flags. }
  L2capEntryIncoming = $0001;
  L2capEntryKept = $0002;
  L2capEntryHandedOff = $0004;
  L2capEntryStreaming = $0008;

  L2capKeptFrames = 16;
  L2capMaximumEntries = 24;
  { The largest SDU either way (our MTU, Bluetooth.L2cap's LocalMtu). }
  L2capMaximumSdu = 1024;

  ControlRfcommConnect = 740;
  ControlRfcommListen = 741;
  ControlRfcommNextIncoming = 742;
  ControlRfcommAttach = 743;
  ControlRfcommGetInfo = 744;
  ControlRfcommKeep = 745;
  ControlRfcommListKept = 746;
  ControlRfcommDisconnect = 747;

  RfcommMaximumEntries = 8;

  ControlUserHidCreate = 760;

  { The dev_flags of a Start event (a QWord in Data, as struct
    uhid_start_req): the report types whose reports start with their
    id (UHID_DEV_NUMBERED_*_REPORTS). }
  UserHidNumberedFeatureReports = $1;
  UserHidNumberedOutputReports = $2;
  UserHidNumberedInputReports = $4;

  { TAbiUserHidEvent.Kind (Linux's enum uhid_event_type). }
  UserHidEventDestroy = 1;
  UserHidEventStart = 2;
  UserHidEventStop = 3;
  UserHidEventOpen = 4;
  UserHidEventClose = 5;
  UserHidEventOutput = 6;

  { Report types (enum uhid_report_type). }
  UserHidFeatureReport = 0;
  UserHidOutputReport = 1;
  UserHidInputReport = 2;

  { Buses (Linux's BUS_*). }
  UserHidBusUsb = $03;
  UserHidBusBluetooth = $05;

  { UHID_DATA_MAX. }
  UserHidDataMaximum = 4096;

type
  TAbiBluetoothHidDescriptor = record
    Address: TAbiBluetoothAddress;
    AddressType: Byte;
    Reserved: Byte;
    Length: LongWord;
    Vendor: Word;
    Product: Word;
    Version: Word;
    Country: Word;
    Data: array[0..BluetoothHidDescriptorMaximum - 1] of Byte;
  end;
  PAbiBluetoothHidDescriptor = ^TAbiBluetoothHidDescriptor;

  TAbiBluetoothVoice = record
    Address: TAbiBluetoothAddress;
    AddressType: Byte;
    Reserved: Byte;
    { BluetoothVoice* flags. }
    Flags: LongWord;
    { BluetoothVoiceCodec*. }
    Codec: LongWord;
    Reserved2: LongWord;
  end;
  PAbiBluetoothVoice = ^TAbiBluetoothVoice;

  TAbiL2capConnect = record
    Address: TAbiBluetoothAddress;
    AddressType: Byte;
    { L2capMode*. }
    Mode: Byte;
    Psm: Word;
    { A fixed channel (L2capCidAttribute), or 0. }
    Cid: Word;
    { L2capSecurity*. }
    Security: LongWord;
    { The largest SDU we take (0: L2capMaximumSdu). }
    ReceiveMtu: Word;
    Reserved: Word;
  end;
  PAbiL2capConnect = ^TAbiL2capConnect;

  TAbiL2capListen = record
    Psm: Word;
    Cid: Word;
    Mode: Byte;
    Reserved: Byte;
    ReceiveMtu: Word;
    Security: LongWord;
  end;
  PAbiL2capListen = ^TAbiL2capListen;

  TAbiL2capEntry = record
    Id: LongWord;
    { L2capEntry* flags. }
    Flags: LongWord;
    Address: TAbiBluetoothAddress;
    AddressType: Byte;
    Mode: Byte;
    Psm: Word;
    Cid: Word;
    { ControlL2capKeep's tag. }
    Tag: LongWord;
  end;
  PAbiL2capEntry = ^TAbiL2capEntry;

  TAbiL2capList = record
    Count: LongWord;
    Reserved: LongWord;
    Entries: array[0..L2capMaximumEntries - 1] of TAbiL2capEntry;
  end;
  PAbiL2capList = ^TAbiL2capList;

  TAbiL2capInfo = record
    { L2capState*. }
    State: LongWord;
    { Why it closed: 0, or the L2CAP result or HCI reason. }
    Status: LongWord;
    Address: TAbiBluetoothAddress;
    AddressType: Byte;
    Mode: Byte;
    Psm: Word;
    LocalCid: Word;
    RemoteCid: Word;
    SendMtu: Word;
    ReceiveMtu: Word;
    { LE credit based: the peer's MPS and the credits we may send. }
    RemoteMps: Word;
    SendCredits: Word;
    Reserved: Word;
    Security: LongWord;
    { L2capEntry* flags. }
    Flags: LongWord;
    Tag: LongWord;
  end;
  PAbiL2capInfo = ^TAbiL2capInfo;

  { The SBC configuration AVDTP agreed (A2DP 4.3), in values. }
  TAbiA2dpConfiguration = record
    { 48000 or 44100. }
    SamplingFrequency: LongWord;
    { 0 mono, 1 dual channel, 2 stereo, 3 joint stereo (the SBC frame's
      channel_mode). }
    ChannelMode: Byte;
    { 4, 8, 12 or 16. }
    Blocks: Byte;
    { 4 or 8. }
    Subbands: Byte;
    { 0 loudness, 1 SNR. }
    Allocation: Byte;
    MinimumBitpool: Byte;
    MaximumBitpool: Byte;
    { The bitpool to start at (at most MaximumBitpool). }
    Bitpool: Byte;
    { 1 streaming (set back by ControlL2capGetA2dp). }
    Streaming: Byte;
    { The stream end points (the service's, for after a restart). }
    LocalEndPoint: Byte;
    RemoteEndPoint: Byte;
    Reserved: Word;
    { Packets sent and dropped since the stream started (read back). }
    PacketsSent: LongWord;
    PacketsDropped: LongWord;
  end;
  PAbiA2dpConfiguration = ^TAbiA2dpConfiguration;

  TAbiRfcommConnect = record
    Address: TAbiBluetoothAddress;
    AddressType: Byte;
    { The server channel (1-30). }
    Channel: Byte;
    Security: LongWord;
  end;
  PAbiRfcommConnect = ^TAbiRfcommConnect;

  TAbiRfcommEntry = record
    Id: LongWord;
    Flags: LongWord;
    Address: TAbiBluetoothAddress;
    AddressType: Byte;
    Channel: Byte;
    Tag: LongWord;
  end;
  PAbiRfcommEntry = ^TAbiRfcommEntry;

  TAbiRfcommList = record
    Count: LongWord;
    Reserved: LongWord;
    Entries: array[0..RfcommMaximumEntries - 1] of TAbiRfcommEntry;
  end;
  PAbiRfcommList = ^TAbiRfcommList;

  TAbiRfcommInfo = record
    State: LongWord;
    Status: LongWord;
    Address: TAbiBluetoothAddress;
    AddressType: Byte;
    Channel: Byte;
    { The largest frame either way. }
    Mtu: Word;
    Reserved: Word;
    Flags: LongWord;
    Tag: LongWord;
  end;
  PAbiRfcommInfo = ^TAbiRfcommInfo;

  { UHID_CREATE2. }
  TAbiUserHidCreate = record
    Name: array[0..127] of Char;
    Physical: array[0..63] of Char;
    Unique: array[0..63] of Char;
    DescriptorLength: Word;
    { UserHidBus*. }
    Bus: Word;
    Vendor: LongWord;
    Product: LongWord;
    Version: LongWord;
    Country: LongWord;
    Descriptor: array[0..BluetoothHidDescriptorMaximum - 1] of Byte;
  end;
  PAbiUserHidCreate = ^TAbiUserHidCreate;

  TAbiUserHidEvent = record
    { UserHidEvent*. }
    Kind: LongWord;
    { UserHid*Report. }
    ReportType: Byte;
    Reserved: Byte;
    Size: Word;
    Data: array[0..UserHidDataMaximum - 1] of Byte;
  end;
  PAbiUserHidEvent = ^TAbiUserHidEvent;
