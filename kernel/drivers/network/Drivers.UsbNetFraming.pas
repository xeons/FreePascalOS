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
  The parts of the USB network drivers (Linux's drivers/net/usb) that
  are rules on bytes: what usbnet.c, cdc_ether.c, rndis_host.c and
  cdc_ncm.c read from descriptors and put on or take off the wire.

    The interface settings (usbnet_get_endpoints): the first setting of
    an interface with a bulk IN and a bulk OUT endpoint, and its
    interrupt IN status endpoint.
    The CDC functional descriptors (cdc_parse_cdc_header): union,
    Ethernet networking, NCM, MBIM, MDLM, ACM.
    usbnet's transmit length rule (a zero length packet, or one pad
    byte, after a transfer that ends on a packet boundary).
    CDC Ethernet's packet filter and its MAC address string.
    RNDIS's messages (init, query, set, halt, keepalive) and replies,
    and its data packets (rndis_tx_fixup, rndis_rx_fixup).
    NCM's transfer blocks, NTB16 and NTB32: the device's parameters
    turned into the sizes cdc_ncm_setup chooses, a block built from
    frames (cdc_ncm_fill_tx_frame) and a block taken apart
    (cdc_ncm_rx_fixup).

  Plain Pascal with no kernel dependencies: the host test
  (tools/UsbDescriptorTest, make usb-descriptor-test) runs it on
  Linux's own byte sequences.
}
unit Drivers.UsbNetFraming;

{$mode objfpc}
{$pointermath on}

interface

const
  { driver_info flags (include/linux/usb/usbnet.h). }
  UsbNetFlagFramingNc = $0001;
  UsbNetFlagFramingGl = $0002;
  UsbNetFlagFramingZ = $0004;
  UsbNetFlagFramingRn = $0008;
  UsbNetFlagNoSetInterface = $0010;
  UsbNetFlagEther = $0020;
  UsbNetFlagFramingAx = $0040;
  UsbNetFlagWlan = $0080;
  UsbNetFlagAvoidUnlinkUrbs = $0100;
  UsbNetFlagSendZlp = $0200;
  UsbNetFlagWwan = $0400;
  UsbNetFlagLinkInterrupt = $0800;
  UsbNetFlagPointToPoint = $1000;
  UsbNetFlagMultiPacket = $2000;
  UsbNetFlagRxAssemble = $4000;
  UsbNetFlagNoArp = $8000;
  UsbNetFlagNoMaximumMtu = $10000;

  EthernetHeaderBytes = 14;
  EthernetPayloadBytes = 1500;

  { include/uapi/linux/usb/cdc.h. }
  CdcClassCommunications = $02;
  CdcClassData = $0A;
  CdcSubclassAcm = $02;
  CdcSubclassEthernet = $06;
  CdcSubclassMdlm = $0A;
  CdcSubclassNcm = $0D;
  CdcSubclassMbim = $0E;
  CdcProtocolNone = 0;
  CdcProtocolVendor = $FF;
  CdcHeaderType = $00;
  CdcAcmType = $02;
  CdcUnionType = $06;
  CdcEthernetType = $0F;
  CdcMdlmType = $12;
  CdcMdlmDetailType = $13;
  CdcNcmType = $1A;
  CdcMbimType = $1B;
  CdcMbimExtendedType = $1C;
  CdcDescriptorInterface = $24;
  CdcDescriptorEndpoint = $25;

  CdcSendEncapsulatedCommand = $00;
  CdcGetEncapsulatedResponse = $01;
  CdcSetEthernetMulticastFilters = $40;
  CdcSetEthernetPacketFilter = $43;
  CdcGetNtbParameters = $80;
  CdcSetNtbFormat = $84;
  CdcSetNtbInputSize = $86;
  CdcGetMaximumDatagramSize = $87;
  CdcSetMaximumDatagramSize = $88;
  CdcSetCrcMode = $8A;

  CdcPacketTypePromiscuous = $01;
  CdcPacketTypeAllMulticast = $02;
  CdcPacketTypeDirected = $04;
  CdcPacketTypeBroadcast = $08;
  CdcPacketTypeMulticast = $10;

  CdcNotifyNetworkConnection = $00;
  CdcNotifyResponseAvailable = $01;
  CdcNotifySpeedChange = $2A;
  CdcNotificationBytes = 8;
  CdcSpeedChangeBytes = 8;

  { RNDIS (include/linux/rndis.h, include/linux/usb/rndis_host.h). }
  RndisMessageCompletion = LongWord($80000000);
  RndisMessagePacket = $00000001;
  RndisMessageInit = $00000002;
  RndisMessageHalt = $00000003;
  RndisMessageQuery = $00000004;
  RndisMessageSet = $00000005;
  RndisMessageReset = $00000006;
  RndisMessageIndicate = $00000007;
  RndisMessageKeepalive = $00000008;
  RndisStatusSuccess = $00000000;
  RndisStatusMediaConnect = $4001000B;
  RndisStatusMediaDisconnect = $4001000C;
  RndisOidPhysicalMedium = $00010202;
  RndisOidCurrentPacketFilter = $0001010E;
  RndisOidPermanentAddress = $01010101;
  RndisPhysicalMediumUnspecified = 0;
  RndisPhysicalMediumWirelessLan = 1;
  RndisPacketTypeDirected = $01;
  RndisPacketTypeAllMulticast = $04;
  RndisPacketTypeBroadcast = $08;
  RndisPacketTypePromiscuous = $20;
  RndisDefaultFilter = RndisPacketTypeDirected or RndisPacketTypeBroadcast or RndisPacketTypeAllMulticast or
    RndisPacketTypePromiscuous;
  RndisControlBufferBytes = 1025;
  RndisControlTimeoutMilliseconds = 5000;
  { sizeof(struct rndis_data_hdr). }
  RndisDataHeaderBytes = 44;
  RndisInitBytes = 24;
  RndisQueryBytes = 28;
  RndisSetBytes = 28;
  RndisHaltBytes = 12;
  RndisKeepaliveReplyBytes = 16;
  { generic_rndis_bind's flags and driver_info data. }
  RndisFlagPhysicalNotWireless = 1;
  RndisFlagPhysicalWireless = 2;
  RndisDataPollStatus = 1;
  RndisDataDestinationFixup = 2;

  { NCM (include/linux/usb/cdc_ncm.h, include/uapi/linux/usb/cdc.h). }
  NcmNth16Signature = $484D434E;
  NcmNth32Signature = $686D636E;
  NcmNdp16NoCrcSignature = $304D434E;
  NcmNdp32NoCrcSignature = $306D636E;
  NcmNth16Bytes = 12;
  NcmNth32Bytes = 16;
  NcmNdp16Bytes = 8;
  NcmNdp32Bytes = 16;
  NcmDpe16Bytes = 4;
  NcmDpe32Bytes = 8;
  NcmNdp16LengthMinimum = $10;
  NcmNdp32LengthMinimum = $20;
  NcmParametersBytes = 28;
  NcmCapabilityEthernetFilter = $01;
  NcmCapabilityNetAddress = $02;
  NcmCapabilityEncapsulatedCommand = $04;
  NcmCapabilityMaximumDatagramSize = $08;
  NcmCapabilityCrcMode = $10;
  NcmCapabilityNtbInputSize = $20;
  NcmNtb16Supported = $01;
  NcmNtb32Supported = $02;
  NcmNtb16Format = 0;
  NcmNtb32Format = 1;
  NcmCrcNotAppended = 0;
  NcmAlignMinimum = 4;
  NcmNtbMinimumIn = 2048;
  NcmNtbMinimumOut = 2048;
  NcmNtbMaximumTx = 65536;
  NcmNtbMaximumRx = 65536;
  NcmNtbDefaultTx = 16384;
  NcmNtbDefaultRx = 16384;
  NcmMinimumDatagram = 1514;
  MbimMinimumDatagram = 2048;
  NcmMinimumTxPacket = 512;
  NcmMaximumDatagram = 8192;
  NcmDatagramsMaximum = 40;
  NcmFlagNdpToEnd = $02;
  MbimFlagAvoidAltsettingToggle = $04;
  NcmFlagPreferNtb32 = $08;
  NcmCommunicationsSettingNcm = 0;
  NcmCommunicationsSettingMbim = 1;
  NcmDataSettingNcm = 1;
  NcmDataSettingMbim = 2;

  MaximumScannedSettings = 8;

type
  TUsbNetEndpoint = record
    Present: Boolean;
    Address: Byte;
    Attributes: Byte;
    MaximumPacket: Word;
    Interval: Byte;
  end;

  { usbnet_get_endpoints' choice. }
  TUsbNetEndpoints = record
    Alternate: Byte;
    BulkIn: TUsbNetEndpoint;
    BulkOut: TUsbNetEndpoint;
    Status: TUsbNetEndpoint;
  end;

  { struct usb_cdc_parsed_header's descriptors, by what drivers use. }
  TCdcHeader = record
    HasUnion: Boolean;
    Master: Byte;
    Slave: Byte;
    HasEthernet: Boolean;
    MacStringIndex: Byte;
    MaximumSegment: Word;
    HasNcm: Boolean;
    NcmCapabilities: Byte;
    HasMbim: Boolean;
    MbimMaximumSegment: Word;
    MbimCapabilities: Byte;
    HasMbimExtended: Boolean;
    MbimMtu: Word;
    HasMdlm: Boolean;
    { The MDLM GUID is Motorola's/Ericsson's "mbm" one. }
    MdlmIsMbm: Boolean;
    HasMdlmDetail: Boolean;
    MdlmDetailLength: Byte;
    HasHeader: Boolean;
    HasAcm: Boolean;
    AcmCapabilities: Byte;
  end;

  { An interface setting as the configuration descriptor has it. }
  TUsbNetSetting = record
    Number: Byte;
    Alternate: Byte;
    InterfaceClass: Byte;
    Subclass: Byte;
    Protocol: Byte;
    EndpointCount: Byte;
    Endpoints: array[0..7] of TUsbNetEndpoint;
    { Its class-specific descriptors (between the interface descriptor
      and its first endpoint): the "extra" bytes. A setting past
      High(Endpoints) endpoints keeps the first ones. }
    ExtraOffset: LongWord;
    ExtraLength: LongWord;
    { And those after its endpoints (some devices put CDC descriptors
      there: cdc_ether's endpoint extra). }
    EndpointExtraOffset: LongWord;
    EndpointExtraLength: LongWord;
  end;

  PUsbNetSetting = ^TUsbNetSetting;

  TUsbNetFrameSink = procedure(Context: Pointer; Frame: PByte; Length: LongWord);

  { cdc_ncm_ctx's sizes and the device's parameters. }
  TNcmState = record
    IsNdp16: Boolean;
    IsMbim: Boolean;
    Flags: LongWord;
    FormatsSupported: Word;
    NtbInMaximum: LongWord;
    NtbOutMaximum: LongWord;
    RxMaximum: LongWord;
    TxMaximum: LongWord;
    TxRemainder: Word;
    TxModulus: Word;
    TxNdpModulus: Word;
    TxMaximumDatagrams: Word;
    MaximumNdpSize: LongWord;
    MaximumDatagramSize: LongWord;
    MinimumTxPacket: LongWord;
    RxSequence: Word;
    TxSequence: Word;
    { Frames a block's walk dropped as malformed. }
    RxErrors: LongWord;
  end;

  { One frame for an NCM block. }
  TNcmFrame = record
    Data: PByte;
    Length: LongWord;
  end;

function ReadLe16(Data: PByte): Word;
function ReadLe32(Data: PByte): LongWord;
procedure WriteLe16(Data: PByte; Value: Word);
procedure WriteLe32(Data: PByte; Value: LongWord);

{ The settings of interface Number in the configuration descriptor
  (Data, Length), in descriptor order; returns how many (at most
  MaximumScannedSettings). }
function ScanUsbNetSettings(Data: PByte; Length: LongWord; Number: Byte; out Settings: array of TUsbNetSetting): Integer;
{ The configuration's own extra descriptors (actconfig->extra): from
  after its 9 bytes to the first interface or association. }
procedure ConfigurationExtra(Data: PByte; Length: LongWord; out Offset, ExtraLength: LongWord);
{ usbnet_get_endpoints: the first setting with both bulk endpoints
  (and its first interrupt IN). }
function ChooseUsbNetEndpoints(const Settings: array of TUsbNetSetting; Count: Integer;
  out Endpoints: TUsbNetEndpoints): Boolean;
{ cdc_parse_cdc_header over Length bytes of class descriptors at Data. }
procedure ParseCdcHeader(Data: PByte; Length: LongWord; out Header: TCdcHeader);
{ usbnet_get_ethernet_addr's string: 12 hex digits (UTF-8 here) into
  Address. }
function ParseMacAddressText(Text: PChar; out Address: array of Byte): Boolean;
{ usbnet_cdc_update_filter's bits. }
function CdcPacketFilter(Promiscuous, AllMulticast: Boolean; MulticastCount: LongWord): Word;
{ usbnet_start_xmit's length rule: the bytes sent for a transfer of
  Length (a pad byte may follow), and whether a zero length packet
  follows it. }
function UsbNetTransmitLength(Length, MaximumPacket, Flags: LongWord; out SendZeroLength: Boolean): LongWord;
{ usbnet's rx_urb_size default and the RNDIS one (hard_mtu + maxpacket
  + 1, rounded down to the packet). }
function RndisReceiveSize(HardMtu, MaximumPacket: LongWord): LongWord;

{ RNDIS control messages into Buffer (RndisControlBufferBytes);
  their length. }
function BuildRndisInit(Buffer: PByte; RequestId, MaximumTransfer: LongWord): LongWord;
function BuildRndisQuery(Buffer: PByte; RequestId, Oid, InLength: LongWord): LongWord;
function BuildRndisSet(Buffer: PByte; RequestId, Oid: LongWord; Value: PByte; ValueLength: LongWord): LongWord;
function BuildRndisHalt(Buffer: PByte): LongWord;
function BuildRndisKeepaliveReply(Buffer: PByte; RequestId: LongWord): LongWord;
{ A reply of Length bytes to the request of type Request and id
  RequestId: 1 done, 0 not (another message: keep polling), -1 failed
  (its status). }
function CheckRndisReply(Buffer: PByte; Length, Request, RequestId: LongWord): Integer;
{ A query's reply (rndis_query): the answer's place in Buffer. }
function RndisQueryAnswer(Buffer: PByte; out Offset, AnswerLength: LongWord): Boolean;
{ rndis_tx_fixup: the 44-byte header for a frame of FrameLength. }
procedure BuildRndisDataHeader(Header: PByte; FrameLength: LongWord);
{ rndis_rx_fixup: every frame of a transfer to Sink; False if a message
  was malformed (what came before it was delivered). }
function TakeRndisPackets(Data: PByte; Length: LongWord; Sink: TUsbNetFrameSink; Context: Pointer): Boolean;

{ cdc_ncm_init from GET_NTB_PARAMETERS' 28 bytes and the driver's
  flags: NTB16 unless NTB32 is supported and preferred; the result is
  the format to set (SET_NTB_FORMAT) or -1 for none. }
function StartNcmState(var State: TNcmState; Parameters: PByte; Flags: LongWord; IsMbim: Boolean): Integer;
{ cdc_ncm_setup's sizes (cdc_ncm_update_rxtx_max with the defaults,
  cdc_ncm_fix_modulus): RxMaximum to ask the device for, TxMaximum,
  MinimumTxPacket; and the datagram size (cdc_ncm_set_dgram_size's
  clamp) from the descriptor's maximum. }
procedure SetUpNcmSizes(var State: TNcmState; MaximumPacket: LongWord; DescriptorMaximumDatagram: LongWord);
{ cdc_ncm_fill_tx_frame for Count frames: the block into Buffer
  (State.TxMaximum bytes), its length; Taken: how many frames went in
  (a frame too big for an empty block is dropped and counted taken). }
function BuildNcmBlock(var State: TNcmState; Buffer: PByte; const Frames: array of TNcmFrame; Count: Integer;
  MaximumPacket, DriverFlags: LongWord; out Taken: Integer): LongWord;
{ cdc_ncm_rx_fixup: every datagram of a block to Sink; False if the
  block's header was bad. }
function TakeNcmBlock(var State: TNcmState; Data: PByte; Length: LongWord; Sink: TUsbNetFrameSink;
  Context: Pointer): Boolean;

implementation

uses
  Runtime.Memory;

function ReadLe16(Data: PByte): Word;
begin
  Result := Data[0] or (Word(Data[1]) shl 8);
end;

function ReadLe32(Data: PByte): LongWord;
begin
  Result := Data[0] or (LongWord(Data[1]) shl 8) or (LongWord(Data[2]) shl 16) or (LongWord(Data[3]) shl 24);
end;

procedure WriteLe16(Data: PByte; Value: Word);
begin
  Data[0] := Byte(Value);
  Data[1] := Byte(Value shr 8);
end;

procedure WriteLe32(Data: PByte; Value: LongWord);
begin
  Data[0] := Byte(Value);
  Data[1] := Byte(Value shr 8);
  Data[2] := Byte(Value shr 16);
  Data[3] := Byte(Value shr 24);
end;

{ --- Descriptors ---------------------------------------------------------------- }

function ScanUsbNetSettings(Data: PByte; Length: LongWord; Number: Byte; out Settings: array of TUsbNetSetting): Integer;
var
  Position: LongWord;
  DescriptorLength, DescriptorType: Byte;
  Current: Integer;
  InEndpoints: Boolean;
begin
  Result := 0;
  Current := -1;
  InEndpoints := False;
  Position := 0;
  while Position + 2 <= Length do
  begin
    DescriptorLength := Data[Position];
    DescriptorType := Data[Position + 1];
    if (DescriptorLength < 2) or (Position + DescriptorLength > Length) then
      Break;
    if DescriptorType = 4 then
    begin
      Current := -1;
      InEndpoints := False;
      if (DescriptorLength >= 9) and (Data[Position + 2] = Number) and (Result <= High(Settings)) and
         (Result < MaximumScannedSettings) then
      begin
        Current := Result;
        Inc(Result);
        ZeroMemory(@Settings[Current], SizeOf(TUsbNetSetting));
        Settings[Current].Number := Number;
        Settings[Current].Alternate := Data[Position + 3];
        Settings[Current].InterfaceClass := Data[Position + 5];
        Settings[Current].Subclass := Data[Position + 6];
        Settings[Current].Protocol := Data[Position + 7];
        Settings[Current].ExtraOffset := Position + DescriptorLength;
      end;
    end
    else if DescriptorType = 11 then
    begin
      { An interface association: it ends the setting before it. }
      Current := -1;
    end
    else if Current >= 0 then
    begin
      if (DescriptorType = 5) and (DescriptorLength >= 7) then
      begin
        if not InEndpoints then
        begin
          Settings[Current].ExtraLength := Position - Settings[Current].ExtraOffset;
          InEndpoints := True;
        end;
        if Settings[Current].EndpointCount <= High(Settings[Current].Endpoints) then
          with Settings[Current].Endpoints[Settings[Current].EndpointCount] do
          begin
            Present := True;
            Address := Data[Position + 2];
            Attributes := Data[Position + 3];
            MaximumPacket := ReadLe16(@Data[Position + 4]);
            Interval := Data[Position + 6];
            Inc(Settings[Current].EndpointCount);
          end;
        if Settings[Current].EndpointCount = 1 then
          Settings[Current].EndpointExtraOffset := Position + DescriptorLength;
      end
      else if InEndpoints then
      begin
        { The first endpoint's extra: up to the next endpoint. }
        if Settings[Current].EndpointCount = 1 then
          Settings[Current].EndpointExtraLength := Position + DescriptorLength -
            Settings[Current].EndpointExtraOffset;
      end
      else
        Settings[Current].ExtraLength := Position + DescriptorLength - Settings[Current].ExtraOffset;
    end;
    Inc(Position, DescriptorLength);
  end;
end;

procedure ConfigurationExtra(Data: PByte; Length: LongWord; out Offset, ExtraLength: LongWord);
var
  Position: LongWord;
begin
  Offset := 9;
  ExtraLength := 0;
  if Length < 9 then
    Exit;
  Position := 9;
  while Position + 2 <= Length do
  begin
    if (Data[Position] < 2) or (Position + Data[Position] > Length) or (Data[Position + 1] = 4) or
       (Data[Position + 1] = 11) then
      Break;
    Inc(Position, Data[Position]);
  end;
  ExtraLength := Position - 9;
end;

function ChooseUsbNetEndpoints(const Settings: array of TUsbNetSetting; Count: Integer;
  out Endpoints: TUsbNetEndpoints): Boolean;
var
  Index, Endpoint: Integer;
  Kind: Byte;
  IsIn: Boolean;
begin
  ZeroMemory(@Endpoints, SizeOf(Endpoints));
  for Index := 0 to Count - 1 do
  begin
    ZeroMemory(@Endpoints, SizeOf(Endpoints));
    Endpoints.Alternate := Settings[Index].Alternate;
    for Endpoint := 0 to Settings[Index].EndpointCount - 1 do
    begin
      Kind := Settings[Index].Endpoints[Endpoint].Attributes and 3;
      IsIn := (Settings[Index].Endpoints[Endpoint].Address and $80) <> 0;
      case Kind of
        2:
          if IsIn then
          begin
            if not Endpoints.BulkIn.Present then
              Endpoints.BulkIn := Settings[Index].Endpoints[Endpoint];
          end
          else if not Endpoints.BulkOut.Present then
            Endpoints.BulkOut := Settings[Index].Endpoints[Endpoint];
        3:
          if IsIn and not Endpoints.Status.Present then
            Endpoints.Status := Settings[Index].Endpoints[Endpoint];
      end;
    end;
    if Endpoints.BulkIn.Present and Endpoints.BulkOut.Present then
      Exit(True);
  end;
  ZeroMemory(@Endpoints, SizeOf(Endpoints));
  Result := False;
end;

procedure ParseCdcHeader(Data: PByte; Length: LongWord; out Header: TCdcHeader);
const
  MbmGuid: array[0..15] of Byte = ($A3, $17, $A8, $8B, $04, $5E, $4F, $01, $A6, $07, $C0, $FF, $CB, $7E, $39, $2A);
var
  Position: LongWord;
  DescriptorLength: LongWord;
  Index: Integer;
  HasHeader: Boolean;

  { A duplicate that is not tolerated (-EINVAL): what is kept at the end
    is dropped. }
  procedure Refuse;
  begin
    Header.HasUnion := False;
    Header.HasEthernet := False;
    Header.HasMdlm := False;
    Header.MdlmIsMbm := False;
    Header.HasMdlmDetail := False;
  end;

begin
  ZeroMemory(@Header, SizeOf(Header));
  HasHeader := False;
  Position := 0;
  while Position < Length do
  begin
    DescriptorLength := Data[Position];
    if DescriptorLength = 0 then
    begin
      { A garbage byte, skipped. }
      Inc(Position);
      Continue;
    end;
    if (Length - Position < DescriptorLength) or (DescriptorLength < 3) then
      Break;
    if Data[Position + 1] = CdcDescriptorInterface then
      case Data[Position + 2] of
        CdcUnionType:
          if (DescriptorLength >= 5) and not Header.HasUnion then
          begin
            Header.HasUnion := True;
            Header.Master := Data[Position + 3];
            Header.Slave := Data[Position + 4];
          end;
        CdcHeaderType:
          if DescriptorLength = 5 then
          begin
            if HasHeader then
            begin
              Refuse;
              Exit;
            end;
            HasHeader := True;
            Header.HasHeader := True;
          end;
        CdcEthernetType:
          if DescriptorLength = 13 then
          begin
            if Header.HasEthernet then
            begin
              Refuse;
              Exit;
            end;
            Header.HasEthernet := True;
            Header.MacStringIndex := Data[Position + 3];
            Header.MaximumSegment := ReadLe16(@Data[Position + 8]);
          end;
        CdcNcmType:
          if DescriptorLength >= 6 then
          begin
            Header.HasNcm := True;
            Header.NcmCapabilities := Data[Position + 5];
          end;
        CdcMbimType:
          if DescriptorLength >= 12 then
          begin
            Header.HasMbim := True;
            Header.MbimMaximumSegment := ReadLe16(@Data[Position + 9]);
            Header.MbimCapabilities := Data[Position + 11];
          end;
        CdcMbimExtendedType:
          if DescriptorLength >= 8 then
          begin
            Header.HasMbimExtended := True;
            Header.MbimMtu := ReadLe16(@Data[Position + 6]);
          end;
        CdcMdlmType:
          if DescriptorLength >= 21 then
          begin
            if Header.HasMdlm then
            begin
              Refuse;
              Exit;
            end;
            Header.HasMdlm := True;
            Header.MdlmIsMbm := True;
            for Index := 0 to 15 do
              if Data[Position + 5 + LongWord(Index)] <> MbmGuid[Index] then
                Header.MdlmIsMbm := False;
          end;
        CdcMdlmDetailType:
          { sizeof(struct usb_cdc_mdlm_detail_desc): 4 bytes before its
            data. }
          if DescriptorLength >= 4 then
          begin
            if Header.HasMdlmDetail then
            begin
              Refuse;
              Exit;
            end;
            Header.HasMdlmDetail := True;
            Header.MdlmDetailLength := DescriptorLength;
          end;
        CdcAcmType:
          if DescriptorLength >= 4 then
          begin
            Header.HasAcm := True;
            Header.AcmCapabilities := Data[Position + 3];
          end;
      end;
    Inc(Position, DescriptorLength);
  end;
end;

function HexValue(Character: Char): Integer;
begin
  case Character of
    '0'..'9': Result := Ord(Character) - Ord('0');
    'a'..'f': Result := Ord(Character) - Ord('a') + 10;
    'A'..'F': Result := Ord(Character) - Ord('A') + 10;
  else
    Result := -1;
  end;
end;

function ParseMacAddressText(Text: PChar; out Address: array of Byte): Boolean;
var
  Index, High4, Low4: Integer;
begin
  Result := False;
  for Index := 0 to 11 do
    if Text[Index] = #0 then
      Exit;
  for Index := 0 to 5 do
  begin
    High4 := HexValue(Text[Index * 2]);
    Low4 := HexValue(Text[Index * 2 + 1]);
    if (High4 < 0) or (Low4 < 0) then
      Exit;
    Address[Index] := Byte(High4 * 16 + Low4);
  end;
  Result := True;
end;

function CdcPacketFilter(Promiscuous, AllMulticast: Boolean; MulticastCount: LongWord): Word;
begin
  Result := CdcPacketTypeDirected or CdcPacketTypeBroadcast;
  if Promiscuous then
    Result := Result or CdcPacketTypePromiscuous;
  if (MulticastCount <> 0) or AllMulticast then
    Result := Result or CdcPacketTypeAllMulticast;
end;

function UsbNetTransmitLength(Length, MaximumPacket, Flags: LongWord; out SendZeroLength: Boolean): LongWord;
begin
  Result := Length;
  SendZeroLength := False;
  if (MaximumPacket = 0) or ((Length mod MaximumPacket) <> 0) then
    Exit;
  if (Flags and UsbNetFlagSendZlp) <> 0 then
    SendZeroLength := True
  else if (Flags and UsbNetFlagMultiPacket) = 0 then
    Result := Length + 1;
end;

function RndisReceiveSize(HardMtu, MaximumPacket: LongWord): LongWord;
begin
  Result := (HardMtu + MaximumPacket + 1) and not (MaximumPacket - 1);
end;

{ --- RNDIS ------------------------------------------------------------------ }

function BuildRndisInit(Buffer: PByte; RequestId, MaximumTransfer: LongWord): LongWord;
begin
  ZeroMemory(Buffer, RndisInitBytes);
  WriteLe32(@Buffer[0], RndisMessageInit);
  WriteLe32(@Buffer[4], RndisInitBytes);
  WriteLe32(@Buffer[8], RequestId);
  WriteLe32(@Buffer[12], 1);
  WriteLe32(@Buffer[16], 0);
  WriteLe32(@Buffer[20], MaximumTransfer);
  Result := RndisInitBytes;
end;

function BuildRndisQuery(Buffer: PByte; RequestId, Oid, InLength: LongWord): LongWord;
begin
  ZeroMemory(Buffer, RndisQueryBytes + InLength);
  WriteLe32(@Buffer[0], RndisMessageQuery);
  WriteLe32(@Buffer[4], RndisQueryBytes + InLength);
  WriteLe32(@Buffer[8], RequestId);
  WriteLe32(@Buffer[12], Oid);
  WriteLe32(@Buffer[16], InLength);
  WriteLe32(@Buffer[20], 20);
  Result := RndisQueryBytes + InLength;
end;

function BuildRndisSet(Buffer: PByte; RequestId, Oid: LongWord; Value: PByte; ValueLength: LongWord): LongWord;
begin
  ZeroMemory(Buffer, RndisSetBytes);
  WriteLe32(@Buffer[0], RndisMessageSet);
  WriteLe32(@Buffer[4], RndisSetBytes + ValueLength);
  WriteLe32(@Buffer[8], RequestId);
  WriteLe32(@Buffer[12], Oid);
  WriteLe32(@Buffer[16], ValueLength);
  WriteLe32(@Buffer[20], RndisSetBytes - 8);
  CopyMemory(@Buffer[RndisSetBytes], Value, ValueLength);
  Result := RndisSetBytes + ValueLength;
end;

function BuildRndisHalt(Buffer: PByte): LongWord;
begin
  ZeroMemory(Buffer, RndisHaltBytes);
  WriteLe32(@Buffer[0], RndisMessageHalt);
  WriteLe32(@Buffer[4], RndisHaltBytes);
  Result := RndisHaltBytes;
end;

function BuildRndisKeepaliveReply(Buffer: PByte; RequestId: LongWord): LongWord;
begin
  WriteLe32(@Buffer[0], RndisMessageKeepalive or RndisMessageCompletion);
  WriteLe32(@Buffer[4], RndisKeepaliveReplyBytes);
  WriteLe32(@Buffer[8], RequestId);
  WriteLe32(@Buffer[12], RndisStatusSuccess);
  Result := RndisKeepaliveReplyBytes;
end;

function CheckRndisReply(Buffer: PByte; Length, Request, RequestId: LongWord): Integer;
var
  Expected: LongWord;
begin
  Result := 0;
  if Length < 8 then
    Exit;
  Expected := Request or RndisMessageCompletion;
  if ReadLe32(@Buffer[0]) <> Expected then
    Exit;
  if Length < 16 then
    Exit;
  if ReadLe32(@Buffer[8]) <> RequestId then
    Exit;
  if Expected = (RndisMessageReset or RndisMessageCompletion) then
    Exit(1);
  if ReadLe32(@Buffer[12]) = RndisStatusSuccess then
    Result := 1
  else
    Result := -1;
end;

function RndisQueryAnswer(Buffer: PByte; out Offset, AnswerLength: LongWord): Boolean;
var
  Place, Size: LongWord;
begin
  Place := ReadLe32(@Buffer[20]);
  Size := ReadLe32(@Buffer[16]);
  Result := (Place <= RndisControlBufferBytes - 8) and (Size <= RndisControlBufferBytes - 8 - Place);
  { The answer is counted from request_id (offset 8). }
  Offset := 8 + Place;
  AnswerLength := Size;
end;

procedure BuildRndisDataHeader(Header: PByte; FrameLength: LongWord);
begin
  ZeroMemory(Header, RndisDataHeaderBytes);
  WriteLe32(@Header[0], RndisMessagePacket);
  WriteLe32(@Header[4], RndisDataHeaderBytes + FrameLength);
  WriteLe32(@Header[8], RndisDataHeaderBytes - 8);
  WriteLe32(@Header[12], FrameLength);
end;

function TakeRndisPackets(Data: PByte; Length: LongWord; Sink: TUsbNetFrameSink; Context: Pointer): Boolean;
var
  MessageType, MessageLength, DataOffset, DataLength: LongWord;
  Remaining: LongWord;
  Position: LongWord;
begin
  Result := False;
  { The hard header: an Ethernet header and the RNDIS one. }
  if Length < EthernetHeaderBytes + RndisDataHeaderBytes then
    Exit;
  Position := 0;
  Remaining := Length;
  while Remaining <> 0 do
  begin
    if Remaining < 16 then
      Exit;
    MessageType := ReadLe32(@Data[Position]);
    MessageLength := ReadLe32(@Data[Position + 4]);
    DataOffset := ReadLe32(@Data[Position + 8]);
    DataLength := ReadLe32(@Data[Position + 12]);
    if (MessageType <> RndisMessagePacket) or (Remaining < MessageLength) or
       (QWord(DataOffset) + DataLength + 8 > MessageLength) then
      Exit;
    { skb_pull(8 + data_offset): what is left from the frame on. }
    if 8 + DataOffset > Remaining then
      Exit;
    { At most one packet left ((data_len - skb->len) <= sizeof *hdr,
      unsigned: the rest is exactly its frame). }
    if Remaining - (8 + DataOffset) = DataLength then
    begin
      Sink(Context, @Data[Position + 8 + DataOffset], DataLength);
      Exit(True);
    end;
    Sink(Context, @Data[Position + 8 + DataOffset], DataLength);
    { skb_pull(msg_len - sizeof hdr) after the first pull of 8 +
      data_offset: the next message is msg_len on from this one when
      data_offset is 36, as every sender puts it; a pull past the end
      fails. }
    Inc(Position, 8 + DataOffset);
    Dec(Remaining, 8 + DataOffset);
    if (MessageLength < RndisDataHeaderBytes) or (MessageLength - RndisDataHeaderBytes > Remaining) then
      Exit;
    Inc(Position, MessageLength - RndisDataHeaderBytes);
    Dec(Remaining, MessageLength - RndisDataHeaderBytes);
  end;
  Result := True;
end;

{ --- NCM -------------------------------------------------------------------- }

function StartNcmState(var State: TNcmState; Parameters: PByte; Flags: LongWord; IsMbim: Boolean): Integer;
begin
  ZeroMemory(@State, SizeOf(State));
  State.Flags := Flags;
  State.IsMbim := IsMbim;
  State.FormatsSupported := ReadLe16(@Parameters[2]);
  State.NtbInMaximum := ReadLe32(@Parameters[4]);
  State.NtbOutMaximum := ReadLe32(@Parameters[16]);
  State.IsNdp16 := True;
  Result := -1;
  if (State.FormatsSupported and NcmNtb32Supported) <> 0 then
  begin
    if (Flags and NcmFlagPreferNtb32) <> 0 then
    begin
      State.IsNdp16 := False;
      Result := NcmNtb32Format;
    end
    else
      Result := NcmNtb16Format;
  end;
  State.RxMaximum := State.NtbInMaximum;
  State.TxMaximum := State.NtbOutMaximum;
  State.TxRemainder := ReadLe16(@Parameters[22]);
  State.TxModulus := ReadLe16(@Parameters[20]);
  State.TxNdpModulus := ReadLe16(@Parameters[24]);
  State.TxMaximumDatagrams := ReadLe16(@Parameters[26]);
  if (State.TxMaximumDatagrams = 0) or (State.TxMaximumDatagrams > NcmDatagramsMaximum) then
    State.TxMaximumDatagrams := NcmDatagramsMaximum;
  if State.IsNdp16 then
    State.MaximumNdpSize := NcmNdp16Bytes + (LongWord(State.TxMaximumDatagrams) + 1) * NcmDpe16Bytes
  else
    State.MaximumNdpSize := NcmNdp32Bytes + (LongWord(State.TxMaximumDatagrams) + 1) * NcmDpe32Bytes;
end;

function Clamp(Value, Low, High: LongWord): LongWord;
begin
  Result := Value;
  if Result < Low then
    Result := Low;
  if Result > High then
    Result := High;
end;

function IsPowerOfTwo(Value: LongWord): Boolean;
begin
  Result := (Value <> 0) and ((Value and (Value - 1)) = 0);
end;

procedure SetUpNcmSizes(var State: TNcmState; MaximumPacket: LongWord; DescriptorMaximumDatagram: LongWord);
var
  DefaultRx, DefaultTx, Low, High, Value: LongWord;
  HeaderLength: LongWord;
begin
  { cdc_ncm_setup: the defaults, at most what the device takes. }
  DefaultRx := NcmNtbDefaultRx;
  if State.NtbInMaximum < DefaultRx then
    DefaultRx := State.NtbInMaximum;
  DefaultTx := NcmNtbDefaultTx;
  if State.NtbOutMaximum < DefaultTx then
    DefaultTx := State.NtbOutMaximum;
  { cdc_ncm_check_rx_max. }
  Low := NcmNtbMinimumIn;
  High := NcmNtbMaximumRx;
  if State.NtbInMaximum < High then
    High := State.NtbInMaximum;
  if High < Low then
    High := Low;
  State.RxMaximum := Clamp(DefaultRx, Low, High);
  { cdc_ncm_check_tx_max: the datagram size is not set yet (0). }
  if State.IsNdp16 then
    Low := State.MaximumDatagramSize + State.MaximumNdpSize + NcmNth16Bytes
  else
    Low := State.MaximumDatagramSize + State.MaximumNdpSize + NcmNth32Bytes;
  if State.NtbOutMaximum = 0 then
    High := NcmNtbMaximumTx
  else
    High := Clamp(State.NtbOutMaximum, NcmNtbMinimumOut, NcmNtbMaximumTx);
  if Low > High then
    Low := High;
  Value := Clamp(DefaultTx, Low, High);
  if (Value <> State.NtbOutMaximum) and (MaximumPacket <> 0) and ((Value mod MaximumPacket) = 0) then
    Inc(Value);
  State.TxMaximum := Value;
  { Never pad more than 3 full packets a transfer. }
  { clamp_t(u16, ...): the difference as 16 bits. }
  State.MinimumTxPacket := Clamp(Word(State.TxMaximum - 3 * MaximumPacket), NcmMinimumTxPacket, State.TxMaximum);
  { cdc_ncm_fix_modulus. }
  if (State.TxNdpModulus < NcmAlignMinimum) or not IsPowerOfTwo(State.TxNdpModulus) or
     (State.TxNdpModulus >= State.TxMaximum) then
    State.TxNdpModulus := NcmAlignMinimum;
  if (State.TxModulus < NcmAlignMinimum) or not IsPowerOfTwo(State.TxModulus) or
     (State.TxModulus >= State.TxMaximum) then
    State.TxModulus := NcmAlignMinimum;
  if State.TxRemainder >= State.TxModulus then
    State.TxRemainder := 0;
  if State.IsMbim then
    HeaderLength := 0
  else
    HeaderLength := EthernetHeaderBytes;
  State.TxRemainder := Word((LongWord(State.TxRemainder) - HeaderLength) and (LongWord(State.TxModulus) - 1));
  { cdc_ncm_set_dgram_size's clamp. }
  if State.IsMbim then
    Low := MbimMinimumDatagram
  else
    Low := NcmMinimumDatagram;
  State.MaximumDatagramSize := Clamp(DescriptorMaximumDatagram, Low, NcmMaximumDatagram);
end;

{ cdc_ncm_align_tail: zeros up to the next Modulus + Remainder, at most
  to Maximum. }
procedure AlignTail(Buffer: PByte; var Length: LongWord; Modulus, Remainder, Maximum: LongWord);
var
  Align: LongWord;
begin
  Align := ((Length + Modulus - 1) and not (Modulus - 1)) - Length + Remainder;
  if Length + Align > Maximum then
    Align := Maximum - Length;
  if Align <> 0 then
  begin
    ZeroMemory(@Buffer[Length], Align);
    Inc(Length, Align);
  end;
end;

function BuildNcmBlock(var State: TNcmState; Buffer: PByte; const Frames: array of TNcmFrame; Count: Integer;
  MaximumPacket, DriverFlags: LongWord; out Taken: Integer): LongWord;
var
  Length, NdpOffset, NdpLength, Index: LongWord;
  Frame: Integer;
  Size: LongWord;
  HeaderBytes, NdpBytes, EntryBytes: LongWord;
  Placed: Integer;
begin
  Size := State.TxMaximum;
  Taken := 0;
  Placed := 0;
  if State.IsNdp16 then
  begin
    HeaderBytes := NcmNth16Bytes;
    NdpBytes := NcmNdp16Bytes;
    EntryBytes := NcmDpe16Bytes;
  end
  else
  begin
    HeaderBytes := NcmNth32Bytes;
    NdpBytes := NcmNdp32Bytes;
    EntryBytes := NcmDpe32Bytes;
  end;
  ZeroMemory(Buffer, HeaderBytes);
  if State.IsNdp16 then
  begin
    WriteLe32(@Buffer[0], NcmNth16Signature);
    WriteLe16(@Buffer[4], NcmNth16Bytes);
    WriteLe16(@Buffer[6], State.TxSequence);
  end
  else
  begin
    WriteLe32(@Buffer[0], NcmNth32Signature);
    WriteLe16(@Buffer[4], NcmNth32Bytes);
    WriteLe16(@Buffer[6], State.TxSequence);
  end;
  Inc(State.TxSequence);
  Length := HeaderBytes;
  NdpOffset := 0;
  for Frame := 0 to Count - 1 do
  begin
    if Frame >= State.TxMaximumDatagrams then
      Break;
    { cdc_ncm_ndp: one NDP, made at the first frame. }
    if NdpOffset = 0 then
    begin
      AlignTail(Buffer, Length, State.TxNdpModulus, 0, Size);
      if Length + Frames[Frame].Length + State.TxModulus + State.TxRemainder + State.MaximumNdpSize > Size then
      begin
        if Placed = 0 then
          Taken := Frame + 1;
        Break;
      end;
      NdpOffset := Length;
      if State.IsNdp16 then
        WriteLe16(@Buffer[10], NdpOffset)
      else
        WriteLe32(@Buffer[12], NdpOffset);
      ZeroMemory(@Buffer[Length], State.MaximumNdpSize);
      Inc(Length, State.MaximumNdpSize);
      if State.IsNdp16 then
        WriteLe32(@Buffer[NdpOffset], NcmNdp16NoCrcSignature)
      else
        WriteLe32(@Buffer[NdpOffset], NcmNdp32NoCrcSignature);
      WriteLe16(@Buffer[NdpOffset + 4], NdpBytes + EntryBytes);
    end;
    AlignTail(Buffer, Length, State.TxModulus, State.TxRemainder, Size);
    if Length + Frames[Frame].Length > Size then
    begin
      if Placed = 0 then
      begin
        { Won't fit an empty block: dropped. }
        Taken := Frame + 1;
        Continue;
      end;
      Break;
    end;
    NdpLength := ReadLe16(@Buffer[NdpOffset + 4]);
    Index := (NdpLength - NdpBytes) div EntryBytes - 1;
    if State.IsNdp16 then
    begin
      WriteLe16(@Buffer[NdpOffset + NdpBytes + Index * EntryBytes], Length);
      WriteLe16(@Buffer[NdpOffset + NdpBytes + Index * EntryBytes + 2], Frames[Frame].Length);
    end
    else
    begin
      WriteLe32(@Buffer[NdpOffset + NdpBytes + Index * EntryBytes], Length);
      WriteLe32(@Buffer[NdpOffset + NdpBytes + Index * EntryBytes + 4], Frames[Frame].Length);
    end;
    WriteLe16(@Buffer[NdpOffset + 4], NdpLength + EntryBytes);
    CopyMemory(@Buffer[Length], Frames[Frame].Data, Frames[Frame].Length);
    Inc(Length, Frames[Frame].Length);
    Inc(Placed);
    Taken := Frame + 1;
    if Index >= NcmDatagramsMaximum then
      Break;
  end;
  if Placed = 0 then
    Exit(0);
  { Padded to the full size when longer than min_tx_pkt (a device's DMA
    likes full blocks), else a short packet forced. }
  if ((DriverFlags and UsbNetFlagSendZlp) = 0) and (Length > State.MinimumTxPacket) then
  begin
    ZeroMemory(@Buffer[Length], Size - Length);
    Length := Size;
  end
  else if (Length < Size) and (MaximumPacket <> 0) and ((Length mod MaximumPacket) = 0) then
  begin
    Buffer[Length] := 0;
    Inc(Length);
  end;
  if State.IsNdp16 then
    WriteLe16(@Buffer[8], Length)
  else
    WriteLe32(@Buffer[8], Length);
  Result := Length;
end;

function TakeNcmBlock(var State: TNcmState; Data: PByte; Length: LongWord; Sink: TUsbNetFrameSink;
  Context: Pointer): Boolean;
var
  NdpOffset: LongWord;
  BlockLength: LongWord;
  Sequence: Word;
  Frames, Frame: LongInt;
  Offset, FrameLength: LongWord;
  NdpLength: Word;
  Loops: Integer;
  Entry: LongWord;
begin
  Result := False;
  if State.IsNdp16 then
  begin
    if Length < NcmNth16Bytes + NcmNdp16Bytes then
      Exit;
    if ReadLe32(@Data[0]) <> NcmNth16Signature then
      Exit;
    BlockLength := ReadLe16(@Data[8]);
    Sequence := ReadLe16(@Data[6]);
    NdpOffset := ReadLe16(@Data[10]);
  end
  else
  begin
    if Length < NcmNth32Bytes + NcmNdp32Bytes then
      Exit;
    if ReadLe32(@Data[0]) <> NcmNth32Signature then
      Exit;
    BlockLength := ReadLe32(@Data[8]);
    Sequence := ReadLe16(@Data[6]);
    NdpOffset := ReadLe32(@Data[12]);
  end;
  if BlockLength > State.RxMaximum then
    Exit;
  State.RxSequence := Sequence;
  Loops := 50;
  repeat
    { cdc_ncm_rx_verify_ndp16/32. }
    if State.IsNdp16 then
    begin
      if QWord(NdpOffset) + NcmNdp16Bytes > Length then
        Exit;
      NdpLength := ReadLe16(@Data[NdpOffset + 4]);
      if NdpLength < NcmNdp16LengthMinimum then
        Exit;
      Frames := (NdpLength - NcmNdp16Bytes) div NcmDpe16Bytes - 1;
      if QWord(NdpOffset) + NcmNdp16Bytes + QWord(Frames) * NcmDpe16Bytes > Length then
        Exit;
    end
    else
    begin
      if QWord(NdpOffset) + NcmNdp32Bytes > Length then
        Exit;
      NdpLength := ReadLe16(@Data[NdpOffset + 4]);
      if NdpLength < NcmNdp32LengthMinimum then
        Exit;
      Frames := (NdpLength - NcmNdp32Bytes) div NcmDpe32Bytes - 1;
      if QWord(NdpOffset) + NcmNdp32Bytes + QWord(Frames) * NcmDpe32Bytes > Length then
        Exit;
    end;
    if (State.IsNdp16 and (ReadLe32(@Data[NdpOffset]) = NcmNdp16NoCrcSignature)) or
       (not State.IsNdp16 and (ReadLe32(@Data[NdpOffset]) = NcmNdp32NoCrcSignature)) then
      for Frame := 0 to Frames - 1 do
      begin
        if State.IsNdp16 then
        begin
          Entry := NdpOffset + NcmNdp16Bytes + LongWord(Frame) * NcmDpe16Bytes;
          Offset := ReadLe16(@Data[Entry]);
          FrameLength := ReadLe16(@Data[Entry + 2]);
        end
        else
        begin
          Entry := NdpOffset + NcmNdp32Bytes + LongWord(Frame) * NcmDpe32Bytes;
          Offset := ReadLe32(@Data[Entry]);
          FrameLength := ReadLe32(@Data[Entry + 4]);
        end;
        { All entries after the first null one are ignored. }
        if (Offset = 0) or (FrameLength = 0) then
          Break;
        if (Offset > Length) or (FrameLength > Length - Offset) or (FrameLength > State.RxMaximum) or
           (FrameLength < EthernetHeaderBytes) then
        begin
          Inc(State.RxErrors);
          Break;
        end;
        Sink(Context, @Data[Offset], FrameLength);
      end;
    if State.IsNdp16 then
      NdpOffset := ReadLe16(@Data[NdpOffset + 6])
    else
      NdpOffset := ReadLe32(@Data[NdpOffset + 8]);
    Dec(Loops);
  until (NdpOffset = 0) or (Loops < 0);
  Result := True;
end;

end.
