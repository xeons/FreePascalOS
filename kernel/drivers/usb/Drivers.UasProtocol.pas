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
  USB Attached SCSI, the parts that need no hardware (Linux 7.3.7's
  uas.c, uas-detect.h, unusual_uas.h, include/linux/usb/uas.h,
  usb_usual.h and usb.c's usb_stor_adjust_quirks), so the host test
  (tools/UsbDescriptorTest) can check them against Linux's definitions:

  - the interface's UAS alternate setting (class 08h, subclass 06h,
    protocol 62h: uas_find_uas_alt_setting) and its four endpoints by
    their Pipe Usage descriptors (24h; pipe 1 command, 2 status, 3 data
    in, 4 data out: uas_find_endpoints), with each endpoint's streams
    from its SuperSpeed companion;
  - whether uas drives the device (uas_use_uas_driver): the ASMedia
    bridges told apart by bMaxPower, speed, the product string and the
    status endpoint's streams, Seagate's broken ATA pass-through, the
    HIKSEMI MD202, unusual_uas.h's 24 entries, the usb-storage.quirks=
    option's letters, a controller without streams on SuperSpeed;
  - the information units: COMMAND (tag, simple task attribute, the
    LUN as int_to_scsilun lays it out, the CDB with its additional
    length rounded to four bytes), SENSE (status, the sense data as
    long as both the IU and the transfer say: uas_sense), RESPONSE
    (uas_evaluate_response_iu's host bytes), READ READY, WRITE READY;
  - the queue depth: 32 tags on high speed, the streams on SuperSpeed,
    two kept back (can_queue = qdepth - 2);
  - what uas_sdev_configure makes of the flags for the disk.
}
unit Drivers.UasProtocol;

{$mode objfpc}
{$pointermath on}

interface

const
  { usb_usual.h's US_FL_* (u64 there). }
  UsFlagSingleLun = QWord($00000001);
  UsFlagNeedOverride = QWord($00000002);
  UsFlagScmMultTarg = QWord($00000004);
  UsFlagFixInquiry = QWord($00000008);
  UsFlagFixCapacity = QWord($00000010);
  UsFlagIgnoreResidue = QWord($00000020);
  UsFlagBulk32 = QWord($00000040);
  UsFlagNotLockable = QWord($00000080);
  UsFlagGoSlow = QWord($00000100);
  UsFlagNoWpDetect = QWord($00000200);
  UsFlagMaxSectors64 = QWord($00000400);
  UsFlagIgnoreDevice = QWord($00000800);
  UsFlagCapacityHeuristics = QWord($00001000);
  UsFlagMaxSectorsMin = QWord($00002000);
  UsFlagBulkIgnoreTag = QWord($00004000);
  UsFlagSaneSense = QWord($00008000);
  UsFlagCapacityOk = QWord($00010000);
  UsFlagBadSense = QWord($00020000);
  UsFlagNoReadDiscInfo = QWord($00040000);
  UsFlagNoReadCapacity16 = QWord($00080000);
  UsFlagInitialRead10 = QWord($00100000);
  UsFlagWriteCache = QWord($00200000);
  UsFlagNeedsCap16 = QWord($00400000);
  UsFlagIgnoreUas = QWord($00800000);
  UsFlagBrokenFua = QWord($01000000);
  UsFlagNoAta1x = QWord($02000000);
  UsFlagNoReportOpcodes = QWord($04000000);
  UsFlagMaxSectors240 = QWord($08000000);
  UsFlagNoReportLuns = QWord($10000000);
  UsFlagAlwaysSync = QWord($20000000);
  UsFlagNoSame = QWord($40000000);
  UsFlagSenseAfterSync = QWord($80000000);

  UsbClassMassStorageCode = $08;
  UsbSubclassScsiCode = $06;
  UsbProtocolBulkOnlyCode = $50;
  UsbProtocolUasCode = $62;
  UsbDescriptorPipeUsage = $24;
  UsbDescriptorSuperSpeedCompanion = $30;

  UasPipeCommand = 1;
  UasPipeStatus = 2;
  UasPipeDataIn = 3;
  UasPipeDataOut = 4;

  UasIuCommand = $01;
  UasIuStatus = $03;
  UasIuResponse = $04;
  UasIuTaskManagement = $05;
  UasIuReadReady = $06;
  UasIuWriteReady = $07;

  UasSimpleTag = 0;
  UasHeadTag = 1;
  UasOrderedTag = 2;
  UasAca = 4;

  UasResponseTmfComplete = $00;
  UasResponseInvalidInfoUnit = $02;
  UasResponseTmfNotSupported = $04;
  UasResponseTmfFailed = $05;
  UasResponseTmfSucceeded = $08;
  UasResponseIncorrectLun = $09;
  UasResponseOverlappedTag = $0A;

  { Linux's host bytes (DID_*). }
  HostByteOk = $00;
  HostByteNoConnect = $01;
  HostByteBadTarget = $04;
  HostByteError = $07;
  HostByteReset = $08;

  { MAX_CMNDS, and the tags of a high speed device (no streams). }
  UasMaximumCommands = 256;
  UasHighSpeedQueueDepth = 32;
  { sizeof(struct command_iu) and sizeof(struct sense_iu)
    (SCSI_SENSE_BUFFERSIZE 96). }
  UasCommandIuSize = 32;
  UasSenseBufferSize = 96;
  UasSenseIuSize = 16 + UasSenseBufferSize;
  UasResponseIuSize = 8;
  { shost->max_cmd_len. }
  UasMaximumCdbLength = 16 + 252;

  ScsiAta12 = $A1;
  ScsiAta16 = $85;

  { USB speeds as Drivers.UsbTopology counts them. }
  UasSpeedHigh = 3;
  UasSpeedSuper = 4;

type
  TUasEndpoint = record
    Address: Byte;
    MaximumPacket: Word;
    { usb_ss_max_streams of its companion (0 without one). }
    Streams: LongWord;
  end;

  TUasSetting = record
    InterfaceNumber: Byte;
    AlternateSetting: Byte;
    { By pipe: command, status, data in, data out. }
    Endpoints: array[0..3] of TUasEndpoint;
  end;

  { What uas_use_uas_driver looks at. }
  TUasDeviceFacts = record
    Vendor: Word;
    Product: Word;
    Release: Word;
    { The active configuration's bMaxPower. }
    MaximumPower: Byte;
    Speed: LongWord;
    Manufacturer: PChar;
    ProductName: PChar;
    { hcd->can_do_streams. }
    ControllerCanDoStreams: Boolean;
    { The usb-storage.quirks= option ('' when not given). }
    QuirksOption: PChar;
  end;

  TUasDecision = record
    Use: Boolean;
    Flags: QWord;
    { Why not, for the log (nil when Use). }
    Reason: PChar;
  end;

  { What uas_sdev_configure tells the disk (sd) of the flags. }
  TUasDiskSettings = record
    { lim->max_hw_sectors (0: no limit of its own). }
    MaximumSectors: LongWord;
    NoReportOpcodes: Boolean;
    BrokenFua: Boolean;
    SkipModePage3F: Boolean;
    SkipModePage8: Boolean;
    WriteCacheDefaultOn: Boolean;
    NoReadCapacity16: Boolean;
    NoWriteSame: Boolean;
    FixCapacity: Boolean;
    GuessCapacity: Boolean;
    ReadBeforeModeSense: Boolean;
    NoReportLuns: Boolean;
    { scsi_change_queue_depth(sdev, qdepth - 2). }
    QueueDepth: LongInt;
  end;

  TUasSense = record
    Status: Byte;
    Length: LongWord;
    { The IU's length and the transfer's disagreed (logged by Linux). }
    LengthDisagreed: Boolean;
  end;

{ The UAS setting of interface InterfaceNumber in the configuration
  descriptor Data (Length bytes) with its four pipes, on a device of
  Speed (SuperSpeed companions count from UasSpeedSuper); False if there
  is none (uas_find_uas_alt_setting, uas_find_endpoints). }
function FindUasSetting(Data: PByte; Length: LongWord; InterfaceNumber: Byte; Speed: LongWord;
  out Setting: TUasSetting): Boolean;
{ unusual_uas.h's flags for the device (0 if it is not listed). }
function UasUnusualDeviceFlags(Vendor, Product, Release: Word): QWord;
{ unusual_uas.h's entries (uas_usb_ids' first ones): Index from 0 to
  UasUnusualDeviceCount - 1. }
function UasUnusualDeviceCount: Integer;
procedure GetUasUnusualDevice(Index: Integer; out Vendor, Product, FirstRelease, LastRelease: Word);
{ usb_stor_adjust_quirks: the option's "VID:PID:letters" entries for
  the device replace the flags its letters can set. }
function AdjustUsbStorageQuirks(Option: PChar; Vendor, Product: Word; Flags: QWord): QWord;
{ uas_use_uas_driver, with Setting found (FindUasSetting) and
  TableFlags the matched id's driver_info. }
procedure DecideUasUse(constref Facts: TUasDeviceFacts; constref Setting: TUasSetting; TableFlags: QWord;
  out Decision: TUasDecision);
{ int_to_scsilun. }
procedure PutScsiLun(Lun: QWord; Destination: PByte);
{ A COMMAND IU in Destination (room for UasCommandIuSize + 252 bytes);
  returns its length (uas_alloc_cmd_urb). }
function BuildUasCommandIu(Destination: PByte; Tag: Word; Lun: QWord; Cdb: PByte; CdbLength: LongWord): LongWord;
{ The IU's id and tag (0 when it is shorter than four bytes). }
function UasIuId(Iu: PByte; Length: LongWord): Byte;
function UasIuTag(Iu: PByte; Length: LongWord): Word;
{ uas_sense: the SAM status and how much sense data to take. }
procedure ReadUasSense(Iu: PByte; Length: LongWord; out Sense: TUasSense);
{ uas_evaluate_response_iu: the host byte, and True for TMF succeeded. }
function EvaluateUasResponse(Iu: PByte; Length: LongWord; out HostByte: Byte): Boolean;
{ The queue depth uas_configure_endpoints gives: 32 below SuperSpeed,
  else the streams usb_alloc_streams gave. }
function UasQueueDepth(Speed: LongWord; Streams: LongInt): LongInt;
{ uas_sdev_configure. }
procedure UasDiskSettingsOf(Flags: QWord; QueueDepth: LongInt; out Settings: TUasDiskSettings);
{ usb_stor_sense_invalidCDB (18 bytes): what uas_queuecommand answers an
  ATA pass-through with on a US_FL_NO_ATA_1X device. }
procedure FillInvalidCdbSense(Destination: PByte);

implementation

type
  TUnusualUasDevice = record
    Vendor: Word;
    Product: Word;
    BcdLow: Word;
    BcdHigh: Word;
    Flags: QWord;
  end;

const
  { unusual_uas.h, in its order (USB_DEVICE_VER: vendor, product and
    bcdDevice from BcdLow to BcdHigh). }
  UnusualUasDevices: array[0..23] of TUnusualUasDevice = (
    (Vendor: $054C; Product: $087D; BcdLow: $0000; BcdHigh: $9999; Flags: UsFlagNoReportOpcodes){ Sony PSZ-HA* },
    (Vendor: $059F; Product: $105F; BcdLow: $0000; BcdHigh: $9999; Flags: UsFlagNoReportOpcodes or UsFlagNoSame){ LaCie 2Big Quadra USB3 },
    (Vendor: $059F; Product: $1061; BcdLow: $0000; BcdHigh: $9999; Flags: UsFlagNoReportOpcodes or UsFlagNoSame){ LaCie Rugged USB3-FW },
    (Vendor: $0781; Product: $55E8; BcdLow: $0000; BcdHigh: $9999; Flags: UsFlagIgnoreUas){ SanDisk  },
    (Vendor: $090C; Product: $2000; BcdLow: $0000; BcdHigh: $9999; Flags: UsFlagIgnoreUas){ Hiksemi External HDD },
    (Vendor: $0984; Product: $0301; BcdLow: $0128; BcdHigh: $0128; Flags: UsFlagIgnoreUas){ Apricorn  },
    (Vendor: $0B05; Product: $1932; BcdLow: $0000; BcdHigh: $9999; Flags: UsFlagIgnoreUas){ ASUS External HDD },
    (Vendor: $0BC2; Product: $331A; BcdLow: $0000; BcdHigh: $9999; Flags: UsFlagNoReportLuns){ Seagate Expansion Desk },
    (Vendor: $125F; Product: $A94A; BcdLow: $0160; BcdHigh: $0160; Flags: UsFlagNoAta1x){ ADATA Portable HDD CH94 },
    (Vendor: $13FD; Product: $3940; BcdLow: $0000; BcdHigh: $0309; Flags: UsFlagNoAta1x or UsFlagIgnoreResidue){ Initio Corporation INIC-3069 },
    (Vendor: $152D; Product: $0539; BcdLow: $0000; BcdHigh: $9999; Flags: UsFlagNoReportOpcodes){ JMicron JMS539 },
    (Vendor: $152D; Product: $0567; BcdLow: $0000; BcdHigh: $9999; Flags: UsFlagBrokenFua or UsFlagNoReportOpcodes){ JMicron JMS567 },
    (Vendor: $152D; Product: $0578; BcdLow: $0000; BcdHigh: $9999; Flags: UsFlagBrokenFua){ JMicron JMS567 },
    (Vendor: $152D; Product: $0583; BcdLow: $0000; BcdHigh: $9999; Flags: UsFlagNoReportOpcodes){ JMicron JMS583Gen 2 },
    (Vendor: $154B; Product: $F009; BcdLow: $0000; BcdHigh: $9999; Flags: UsFlagNoAta1x or UsFlagNoReportOpcodes){ PNY PNY ELITE PSSD },
    (Vendor: $154B; Product: $F00B; BcdLow: $0000; BcdHigh: $9999; Flags: UsFlagNoAta1x){ PNY Pro Elite SSD },
    (Vendor: $154B; Product: $F00D; BcdLow: $0000; BcdHigh: $9999; Flags: UsFlagNoAta1x){ PNY Pro Elite SSD },
    (Vendor: $17EF; Product: $3899; BcdLow: $0000; BcdHigh: $9999; Flags: UsFlagIgnoreUas){ Thinkplus External HDD },
    (Vendor: $2109; Product: $0711; BcdLow: $0000; BcdHigh: $9999; Flags: UsFlagNoAta1x){ VIA VL711 },
    (Vendor: $2537; Product: $1068; BcdLow: $0000; BcdHigh: $9999; Flags: UsFlagIgnoreUas){ Norelsys NS1068X },
    (Vendor: $357D; Product: $7788; BcdLow: $0000; BcdHigh: $9999; Flags: UsFlagNoReportOpcodes or UsFlagIgnoreUas){ JMicron JMS566 },
    (Vendor: $4971; Product: $1012; BcdLow: $0000; BcdHigh: $9999; Flags: UsFlagIgnoreUas){ Hitachi External HDD },
    (Vendor: $4971; Product: $8017; BcdLow: $0000; BcdHigh: $9999; Flags: UsFlagNoReportOpcodes){ SimpleTech External HDD },
    (Vendor: $4971; Product: $8024; BcdLow: $0000; BcdHigh: $9999; Flags: UsFlagAlwaysSync){ SimpleTech External HDD }
  );

  VendorAsmedia = $174C;
  VendorSeagate = $0BC2;
  VendorRealtek = $0BDA;

{ No runtime unit here (the host test builds it alone). }
procedure ZeroBytes(Destination: PByte; Count: LongInt);
var
  Index: LongInt;
begin
  for Index := 0 to Count - 1 do
    Destination[Index] := 0;
end;

function GetWord(Source: PByte): Word;
begin
  Result := Source[0] or (Word(Source[1]) shl 8);
end;

function GetBigEndianWord(Source: PByte): Word;
begin
  Result := (Word(Source[0]) shl 8) or Source[1];
end;

{ usb_ss_max_streams. }
function CompanionStreams(Attributes: Byte): LongWord;
var
  Exponent: LongWord;
begin
  Exponent := Attributes and $1F;
  if Exponent = 0 then
    Exit(0);
  { usb_parse_ss_endpoint_companion sets a bulk endpoint's above 16 to
    16. }
  if Exponent > 16 then
    Exponent := 16;
  Result := LongWord(1) shl Exponent;
end;

{ The four pipes of the setting whose interface descriptor is at Offset
  (uas_find_endpoints): each endpoint descriptor up to the next
  interface; its SuperSpeed companion is the descriptor right after it
  (usb_parse_ss_endpoint_companion), its pipe the first Pipe Usage
  descriptor before the next endpoint (a later endpoint of the same
  pipe wins). }
function ReadSettingPipes(Data: PByte; Length, Offset: LongWord; Speed: LongWord;
  var Setting: TUasSetting): Boolean;
var
  Position: LongWord;
  Size: Byte;
  Kind: Byte;
  InEndpoint: Boolean;
  FirstAfter: Boolean;
  PipeSeen: Boolean;
  Address: Byte;
  MaximumPacket: Word;
  Streams: LongWord;
  Pipe: Integer;
  Found: array[0..3] of Boolean;
  Index: Integer;

  procedure TakeEndpoint;
  begin
    if InEndpoint and (Pipe > 0) and (Pipe < 5) then
    begin
      Setting.Endpoints[Pipe - 1].Address := Address;
      Setting.Endpoints[Pipe - 1].MaximumPacket := MaximumPacket;
      Setting.Endpoints[Pipe - 1].Streams := Streams;
      Found[Pipe - 1] := True;
    end;
  end;

begin
  for Index := 0 to 3 do
    Found[Index] := False;
  InEndpoint := False;
  FirstAfter := False;
  PipeSeen := False;
  Address := 0;
  MaximumPacket := 0;
  Streams := 0;
  Pipe := 0;
  Position := Offset + Data[Offset];
  while Position + 2 <= Length do
  begin
    Size := Data[Position];
    Kind := Data[Position + 1];
    if (Size < 2) or (Position + Size > Length) or (Kind = 4) then
      Break;
    if Kind = 5 then
    begin
      TakeEndpoint;
      InEndpoint := Size >= 7;
      if InEndpoint then
      begin
        Address := Data[Position + 2];
        MaximumPacket := GetWord(@Data[Position + 4]);
      end;
      Streams := 0;
      Pipe := 0;
      PipeSeen := False;
      FirstAfter := True;
    end
    else if InEndpoint then
    begin
      if FirstAfter and (Kind = UsbDescriptorSuperSpeedCompanion) and (Size >= 4) and (Speed >= UasSpeedSuper) then
        Streams := CompanionStreams(Data[Position + 3]);
      FirstAfter := False;
      { uas_find_endpoints walks while three bytes are left. }
      if not PipeSeen and (Kind = UsbDescriptorPipeUsage) and (Size >= 3) then
      begin
        PipeSeen := True;
        Pipe := Data[Position + 2];
      end;
    end;
    Position := Position + Size;
  end;
  TakeEndpoint;
  Result := Found[0] and Found[1] and Found[2] and Found[3];
end;

function FindUasSetting(Data: PByte; Length: LongWord; InterfaceNumber: Byte; Speed: LongWord;
  out Setting: TUasSetting): Boolean;
var
  Position: LongWord;
  Size: Byte;
begin
  ZeroBytes(@Setting, SizeOf(Setting));
  Result := False;
  if (Data = nil) or (Length < 4) then
    Exit;
  Position := 0;
  while Position + 2 <= Length do
  begin
    Size := Data[Position];
    if (Size < 2) or (Position + Size > Length) then
      Exit;
    { uas_is_interface: the first setting of the interface that is UAS. }
    if (Data[Position + 1] = 4) and (Size >= 9) and (Data[Position + 2] = InterfaceNumber) and
       (Data[Position + 5] = UsbClassMassStorageCode) and (Data[Position + 6] = UsbSubclassScsiCode) and
       (Data[Position + 7] = UsbProtocolUasCode) then
    begin
      Setting.InterfaceNumber := InterfaceNumber;
      Setting.AlternateSetting := Data[Position + 3];
      Exit(ReadSettingPipes(Data, Length, Position, Speed, Setting));
    end;
    Position := Position + Size;
  end;
end;

function UasUnusualDeviceFlags(Vendor, Product, Release: Word): QWord;
var
  Index: Integer;
begin
  Result := 0;
  for Index := Low(UnusualUasDevices) to High(UnusualUasDevices) do
    if (UnusualUasDevices[Index].Vendor = Vendor) and (UnusualUasDevices[Index].Product = Product) and
       (Release >= UnusualUasDevices[Index].BcdLow) and (Release <= UnusualUasDevices[Index].BcdHigh) then
      Exit(UnusualUasDevices[Index].Flags);
end;

function UasUnusualDeviceCount: Integer;
begin
  Result := Length(UnusualUasDevices);
end;

procedure GetUasUnusualDevice(Index: Integer; out Vendor, Product, FirstRelease, LastRelease: Word);
begin
  Vendor := UnusualUasDevices[Index].Vendor;
  Product := UnusualUasDevices[Index].Product;
  FirstRelease := UnusualUasDevices[Index].BcdLow;
  LastRelease := UnusualUasDevices[Index].BcdHigh;
end;

{ simple_strtoul in base 16 from Text[Position]. }
function ReadHex(Text: PChar; var Position: LongWord): QWord;
var
  Digit: Integer;
begin
  Result := 0;
  while True do
  begin
    case Text[Position] of
      '0'..'9': Digit := Ord(Text[Position]) - Ord('0');
      'a'..'f': Digit := Ord(Text[Position]) - Ord('a') + 10;
      'A'..'F': Digit := Ord(Text[Position]) - Ord('A') + 10;
    else
      Exit;
    end;
    Result := Result * 16 + QWord(Digit);
    Inc(Position);
  end;
end;

function AdjustUsbStorageQuirks(Option: PChar; Vendor, Product: Word; Flags: QWord): QWord;
const
  Mask = UsFlagSaneSense or UsFlagBadSense or UsFlagFixCapacity or UsFlagIgnoreUas or
    UsFlagCapacityHeuristics or UsFlagIgnoreDevice or UsFlagNotLockable or UsFlagMaxSectors64 or
    UsFlagCapacityOk or UsFlagIgnoreResidue or UsFlagSingleLun or UsFlagNoWpDetect or
    UsFlagNoReadDiscInfo or UsFlagNoReadCapacity16 or UsFlagInitialRead10 or UsFlagWriteCache or
    UsFlagNoAta1x or UsFlagNoReportOpcodes or UsFlagMaxSectors240 or UsFlagNoReportLuns or
    UsFlagAlwaysSync or UsFlagNoSame;
var
  Position: LongWord;
  Found: Boolean;
  Collected: QWord;
  Letter: Char;
begin
  Result := Flags;
  if (Option = nil) or (Option[0] = #0) then
    Exit;
  Position := 0;
  Found := False;
  while Option[Position] <> #0 do
  begin
    { Each entry is VID:PID:flags. }
    if (ReadHex(Option, Position) = Vendor) and (Option[Position] = ':') then
    begin
      Inc(Position);
      if (ReadHex(Option, Position) = Product) and (Option[Position] = ':') then
      begin
        Found := True;
        Break;
      end;
    end;
    { The next entry. }
    while Option[Position] <> #0 do
    begin
      Inc(Position);
      if Option[Position - 1] = ',' then
        Break;
    end;
  end;
  if not Found then
    Exit;
  Collected := 0;
  Inc(Position);
  while (Option[Position] <> #0) and (Option[Position] <> ',') do
  begin
    Letter := Option[Position];
    if (Letter >= 'A') and (Letter <= 'Z') then
      Letter := Char(Ord(Letter) + 32);
    case Letter of
      'a': Collected := Collected or UsFlagSaneSense;
      'b': Collected := Collected or UsFlagBadSense;
      'c': Collected := Collected or UsFlagFixCapacity;
      'd': Collected := Collected or UsFlagNoReadDiscInfo;
      'e': Collected := Collected or UsFlagNoReadCapacity16;
      'f': Collected := Collected or UsFlagNoReportOpcodes;
      'g': Collected := Collected or UsFlagMaxSectors240;
      'h': Collected := Collected or UsFlagCapacityHeuristics;
      'i': Collected := Collected or UsFlagIgnoreDevice;
      'j': Collected := Collected or UsFlagNoReportLuns;
      'k': Collected := Collected or UsFlagNoSame;
      'l': Collected := Collected or UsFlagNotLockable;
      'm': Collected := Collected or UsFlagMaxSectors64;
      'n': Collected := Collected or UsFlagInitialRead10;
      'o': Collected := Collected or UsFlagCapacityOk;
      'p': Collected := Collected or UsFlagWriteCache;
      'r': Collected := Collected or UsFlagIgnoreResidue;
      's': Collected := Collected or UsFlagSingleLun;
      't': Collected := Collected or UsFlagNoAta1x;
      'u': Collected := Collected or UsFlagIgnoreUas;
      'w': Collected := Collected or UsFlagNoWpDetect;
      'y': Collected := Collected or UsFlagAlwaysSync;
    end;
    Inc(Position);
  end;
  Result := (Flags and not Mask) or Collected;
end;

function TextContains(Text, Part: PChar): Boolean;
var
  Start: Integer;
  Index: Integer;
begin
  Result := False;
  if (Text = nil) or (Part = nil) then
    Exit;
  Start := 0;
  while Text[Start] <> #0 do
  begin
    Index := 0;
    while (Part[Index] <> #0) and (Text[Start + Index] = Part[Index]) do
      Inc(Index);
    if Part[Index] = #0 then
      Exit(True);
    Inc(Start);
  end;
end;

function TextEquals(Text, Other: PChar): Boolean;
var
  Index: Integer;
begin
  if (Text = nil) or (Other = nil) then
    Exit(False);
  Index := 0;
  while (Text[Index] <> #0) and (Text[Index] = Other[Index]) do
    Inc(Index);
  Result := Text[Index] = Other[Index];
end;

procedure DecideUasUse(constref Facts: TUasDeviceFacts; constref Setting: TUasSetting; TableFlags: QWord;
  out Decision: TUasDecision);
var
  Flags: QWord;
begin
  Decision.Use := False;
  Decision.Reason := nil;
  Flags := TableFlags;
  { The ASMedia bridges share ids: an ASM1153 (and a broken ASMT135x)
    says bMaxPower 0, an ASM105x 36; over USB 3 an ASM1051 has 32
    streams on its status pipe, an ASM1053 16. }
  if (Facts.Vendor = VendorAsmedia) and ((Facts.Product = $5106) or (Facts.Product = $55AA)) then
  begin
    if Facts.MaximumPower = 0 then
    begin
      if TextContains(Facts.ProductName, 'ASMT135') then
        Flags := Flags or UsFlagIgnoreUas;
    end
    else if Facts.Speed < UasSpeedSuper then
      Flags := Flags or UsFlagIgnoreUas
    else if Setting.Endpoints[1].Streams = 32 then
      Flags := Flags or UsFlagIgnoreUas
    else
      Flags := Flags or UsFlagMaxSectors240;
  end;
  { Seagate's enclosures: broken ATA pass-through. }
  if Facts.Vendor = VendorSeagate then
    Flags := Flags or UsFlagNoAta1x;
  { HIKSEMI's MD202 (RTL9210). }
  if (Facts.Vendor = VendorRealtek) and (Facts.Product = $9210) and TextEquals(Facts.Manufacturer, 'HIKSEMI') and
     TextEquals(Facts.ProductName, 'MD202') then
    Flags := Flags or UsFlagIgnoreUas;
  Flags := AdjustUsbStorageQuirks(Facts.QuirksOption, Facts.Vendor, Facts.Product, Flags);
  Decision.Flags := Flags;
  if (Flags and UsFlagIgnoreUas) <> 0 then
  begin
    Decision.Reason := 'UAS is ignored for this device, using usb-storage instead';
    Exit;
  end;
  if (Facts.Speed >= UasSpeedSuper) and not Facts.ControllerCanDoStreams then
  begin
    Decision.Reason := 'the USB controller does not support streams, which are required by the UAS driver';
    Exit;
  end;
  Decision.Use := True;
end;

procedure PutScsiLun(Lun: QWord; Destination: PByte);
var
  Index: Integer;
begin
  for Index := 0 to 7 do
    Destination[Index] := 0;
  Index := 0;
  while Index < 8 do
  begin
    Destination[Index] := Byte(Lun shr 8);
    Destination[Index + 1] := Byte(Lun);
    Lun := Lun shr 16;
    Inc(Index, 2);
  end;
end;

function BuildUasCommandIu(Destination: PByte; Tag: Word; Lun: QWord; Cdb: PByte; CdbLength: LongWord): LongWord;
var
  Extra: LongWord;
  Index: LongInt;
begin
  { len = cmd_len - 16, at least 0, rounded up to 4. }
  Extra := 0;
  if CdbLength > 16 then
    Extra := CdbLength - 16;
  Extra := (Extra + 3) and not LongWord(3);
  Result := UasCommandIuSize + Extra;
  for Index := 0 to LongInt(Result) - 1 do
    Destination[Index] := 0;
  Destination[0] := UasIuCommand;
  Destination[2] := Byte(Tag shr 8);
  Destination[3] := Byte(Tag);
  Destination[4] := UasSimpleTag;
  Destination[6] := Byte(Extra);
  PutScsiLun(Lun, @Destination[8]);
  for Index := 0 to LongInt(CdbLength) - 1 do
    if Index < UasMaximumCdbLength then
      Destination[16 + Index] := Cdb[Index];
end;

function UasIuId(Iu: PByte; Length: LongWord): Byte;
begin
  if Length < 4 then
    Exit(0);
  Result := Iu[0];
end;

function UasIuTag(Iu: PByte; Length: LongWord): Word;
begin
  if Length < 4 then
    Exit(0);
  Result := GetBigEndianWord(@Iu[2]);
end;

procedure ReadUasSense(Iu: PByte; Length: LongWord; out Sense: TUasSense);
var
  Said: LongWord;
  Taken: LongInt;
begin
  Sense.Status := 0;
  Sense.Length := 0;
  Sense.LengthDisagreed := False;
  if Length > 6 then
    Sense.Status := Iu[6];
  if Length <= 16 then
    Exit;
  Said := GetBigEndianWord(@Iu[14]);
  if Said + 16 <> Length then
  begin
    { min(len + 16, actual_length) - 16, at least 0. }
    Sense.LengthDisagreed := True;
    Taken := LongInt(Said + 16);
    if LongInt(Length) < Taken then
      Taken := LongInt(Length);
    Taken := Taken - 16;
    if Taken < 0 then
      Taken := 0;
    Said := LongWord(Taken);
  end;
  if Said > UasSenseBufferSize then
    Said := UasSenseBufferSize;
  Sense.Length := Said;
end;

function EvaluateUasResponse(Iu: PByte; Length: LongWord; out HostByte: Byte): Boolean;
var
  Code: Byte;
begin
  Code := $FF;
  if Length >= UasResponseIuSize then
    Code := Iu[7];
  case Code of
    UasResponseIncorrectLun: HostByte := HostByteBadTarget;
    UasResponseTmfSucceeded: HostByte := HostByteOk;
    UasResponseTmfNotSupported: HostByte := HostByteBadTarget;
  else
    HostByte := HostByteError;
  end;
  Result := Code = UasResponseTmfSucceeded;
end;

function UasQueueDepth(Speed: LongWord; Streams: LongInt): LongInt;
begin
  if Speed < UasSpeedSuper then
    Exit(UasHighSpeedQueueDepth);
  Result := Streams;
end;

procedure UasDiskSettingsOf(Flags: QWord; QueueDepth: LongInt; out Settings: TUasDiskSettings);
begin
  ZeroBytes(@Settings, SizeOf(Settings));
  if (Flags and UsFlagMaxSectors64) <> 0 then
    Settings.MaximumSectors := 64
  else if (Flags and UsFlagMaxSectors240) <> 0 then
    Settings.MaximumSectors := 240;
  Settings.NoReportOpcodes := (Flags and UsFlagNoReportOpcodes) <> 0;
  Settings.BrokenFua := (Flags and UsFlagBrokenFua) <> 0;
  if (Flags and UsFlagAlwaysSync) <> 0 then
  begin
    Settings.SkipModePage3F := True;
    Settings.SkipModePage8 := True;
    Settings.WriteCacheDefaultOn := True;
  end;
  Settings.NoReadCapacity16 := (Flags and UsFlagNoReadCapacity16) <> 0;
  Settings.NoWriteSame := (Flags and UsFlagNoSame) <> 0;
  Settings.FixCapacity := (Flags and UsFlagFixCapacity) <> 0;
  Settings.GuessCapacity := (Flags and UsFlagCapacityHeuristics) <> 0;
  Settings.ReadBeforeModeSense := True;
  if (Flags and UsFlagNoWpDetect) <> 0 then
    Settings.SkipModePage3F := True;
  { uas_target_alloc. }
  Settings.NoReportLuns := (Flags and UsFlagNoReportLuns) <> 0;
  Settings.QueueDepth := QueueDepth - 2;
end;

procedure FillInvalidCdbSense(Destination: PByte);
var
  Index: Integer;
begin
  for Index := 0 to 17 do
    Destination[Index] := 0;
  Destination[0] := $70;
  Destination[2] := $05;
  Destination[7] := $0A;
  Destination[12] := $24;
end;

end.
