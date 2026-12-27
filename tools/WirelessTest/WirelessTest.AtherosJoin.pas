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
  A WPA2-PSK station's data path through ath10k after the 4-way
  handshake, the way the Acer's QCA9377 runs it, against Linux 7.3.7:
  the pairwise, group and TKIP keys and the pairwise key's removal
  (FillKeyParameters and BuildVdevInstallKey, byte for byte against
  ath10k_set_key and ath10k_wmi_tlv_op_gen_vdev_install_key compiled on
  the host, WirelessTest.AtherosJoinLinux.inc), the peer's authorize
  parameter; data frames out (PrepareNativeWifiData and
  BuildTransmitBuffer against ath10k_mac_tx_h_fill_cb, ath10k_tx_h_nwifi
  and ath10k_htt_tx_32: the frame the firmware gets, the 40-byte
  transmit buffer, the gather list); and CCMP frames in, unicast under
  the pairwise key and broadcast under the group key, with the receive
  descriptor the firmware writes for native wifi decap, through
  DescribeMpdu, BuildReceivedFrame and ReceiveFlagsOf (the driver's
  ath10k_htt_rx_h_mpdu) on both paths (in-order, the IV stripped and
  the Protected bit cleared as Linux does; RX_IND, the IV kept), then
  the 802.11 layer's rules (UnprotectedDataRefused, DataToEthernet) to
  the Ethernet frames the network stack gets.
}
unit WirelessTest.AtherosJoin;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

procedure TestAtherosJoin;

implementation

uses
  SysUtils,
  TestChecks,
  Wireless.Definitions,
  Wireless.Adapters,
  Wireless.Frames,
  AtherosWireless.WmiConstants,
  AtherosWireless.WmiCommands,
  AtherosWireless.WmiPeerCommands,
  AtherosWireless.HttMessages,
  AtherosWireless.ReceiveDescriptors;

{$I WirelessTest.AtherosLinux.inc}
{$I WirelessTest.AtherosJoinLinux.inc}

const
  OurAddress: TWirelessAddress = ($02, $11, $22, $33, $44, $55);
  AccessPoint: TWirelessAddress = ($00, $0C, $43, $26, $60, $00);
  Router: TWirelessAddress = ($00, $0C, $43, $26, $60, $01);
  Broadcast: TWirelessAddress = ($FF, $FF, $FF, $FF, $FF, $FF);
  KindPairwise = 1;
  KindGroup = 2;
  SuiteTkip = 2;
  SuiteCcmp = 4;
  { The Linux side's addresses (make-ath10k-join.py): the frame's DMA
    address, the transmit buffers, the msdu id and the HTT endpoint. }
  FrameBusAddress = $23450000;
  TransmitBuffersAddress = $30000000;
  MsduId = 3;
  HttEndpoint = 1;

procedure SameBytes(Actual: PByte; ActualLength: Integer; const Expected: array of Byte; const Name: string);
var
  Index, First: Integer;
begin
  First := -1;
  if ActualLength = Length(Expected) then
    for Index := 0 to ActualLength - 1 do
      if (First < 0) and (Actual[Index] <> Expected[Index]) then
        First := Index;
  if (ActualLength <> Length(Expected)) or (First >= 0) then
    WriteLn('     ', Name, ': ', ActualLength, ' bytes, Linux ', Length(Expected), ', first difference at ', First);
  Check((ActualLength = Length(Expected)) and (First < 0), Name);
end;

{ --- Keys ---------------------------------------------------------------------------- }

function MakeKey(Kind, Index, Cipher, KeyLength: LongWord; Seed: Byte): TWirelessKey;
var
  Position: Integer;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.Kind := Kind;
  Result.KeyIndex := Index;
  Result.Cipher := Cipher;
  Result.KeyLength := KeyLength;
  { The wireless service's pairwise key carries the access point's
    address; the driver gives the group key the BSSID. }
  if Kind = KindPairwise then
    Result.Address := AccessPoint;
  for Position := 0 to Integer(KeyLength) - 1 do
    Result.Key[Position] := Seed + Position;
end;

procedure SameKey(const Key: TWirelessKey; Disable: Boolean; const Expected: array of Byte; const Name: string);
var
  Parameters: TWmiKeyParameters;
  Buffer: array[0..255] of Byte;
  Length: Integer;
begin
  Check(FillKeyParameters(0, Key, TWmiAddress(AccessPoint), Disable, Parameters) = 0, Name + ': parameters');
  FillChar(Buffer, SizeOf(Buffer), $CC);
  Length := BuildVdevInstallKey(@Buffer[0], Parameters);
  SameBytes(@Buffer[0], Length, Expected, Name + ': WMI_VDEV_INSTALL_KEY as ath10k_set_key sends it');
end;

procedure TestKeys;
var
  Parameters: TWmiKeyParameters;
  Key: TWirelessKey;
begin
  Check((KeyPairwise = AthJoin_WMI_KEY_PAIRWISE) and (KeyGroup = AthJoin_WMI_KEY_GROUP), 'ath10k join: key flags');
  { The pairwise key (sta set): WMI_KEY_PAIRWISE, the access point's
    address, then its peer authorized with the pairwise key. }
  SameKey(MakeKey(KindPairwise, 0, SuiteCcmp, 16, $10), False, AthJoin_install_key_0, 'ath10k join: CCMP pairwise');
  Check((AthJoin_set_key_0_result = 0) and (AthJoin_set_key_0_peer_set_param = 1) and
    (AthJoin_set_key_0_peer_param_id = PeerAuthorize) and (AthJoin_set_key_0_peer_param_value = 1) and
    CompareMem(@AthJoin_set_key_0_peer_param_address[0], @AccessPoint[0], 6),
    'ath10k join: the pairwise key authorizes the access point''s peer (PeerAuthorize, 1)');
  Check(AthJoin_set_key_0_vdev_set_param = 0, 'ath10k join: no default key index for a station');
  { The group key (sta NULL on a station): WMI_KEY_GROUP and the BSSID,
    nothing else. }
  SameKey(MakeKey(KindGroup, 1, SuiteCcmp, 16, $40), False, AthJoin_install_key_1, 'ath10k join: CCMP group, index 1');
  SameKey(MakeKey(KindGroup, 2, SuiteCcmp, 16, $A0), False, AthJoin_install_key_4, 'ath10k join: CCMP group, index 2');
  Check((AthJoin_set_key_1_peer_set_param = 0) and (AthJoin_set_key_1_vdev_set_param = 0) and
    (AthJoin_set_key_4_peer_set_param = 0), 'ath10k join: a group key sets no parameter');
  SameKey(MakeKey(KindPairwise, 0, SuiteTkip, 32, $70), False, AthJoin_install_key_2,
    'ath10k join: TKIP pairwise (MIC lengths 8)');
  { DISABLE_KEY of the pairwise key: WMI_CIPHER_NONE, no key data. }
  SameKey(MakeKey(KindPairwise, 0, SuiteCcmp, 16, $10), True, AthJoin_install_key_3,
    'ath10k join: pairwise DISABLE_KEY');
  Check(AthJoin_set_key_3_peer_set_param = 0, 'ath10k join: removing a key authorizes nothing');
  Key := MakeKey(KindPairwise, 0, 6, 16, 0);
  Check(FillKeyParameters(0, Key, TWmiAddress(AccessPoint), False, Parameters) = -95,
    'ath10k join: BIP refused (mac80211 does it in software)');
end;

{ --- Data out ------------------------------------------------------------------------ }

procedure SameData(Index: Integer; Frame: PByte; FrameLength: Integer; Protect: Boolean;
  const LinuxFrame, LinuxBuffer: array of Byte; LinuxSg1Length, LinuxPrefetch: Integer; HasFrequency: Boolean;
  const Name: string);
var
  Copy: array[0..2047] of Byte;
  Length: Integer;
  NoEncrypt: Boolean;
  Tid: LongWord;
  Description: TTransmitDescription;
  Buffer: array[0..HttTransmitBufferBytes - 1] of Byte;
begin
  Move(Frame^, Copy[0], FrameLength);
  Length := PrepareNativeWifiData(@Copy[0], FrameLength, Protect, NoEncrypt, Tid);
  SameBytes(@Copy[0], Length, LinuxFrame, Name + ': the frame as ath10k_tx_h_nwifi leaves it');
  FillChar(Description, SizeOf(Description), 0);
  Description.Endpoint := HttEndpoint;
  Description.Mode := TransmitModeNativeWifi;
  Description.NoEncrypt := NoEncrypt;
  Description.VdevId := 0;
  Description.Tid := Tid;
  Description.FrameLength := Length;
  Description.MsduId := MsduId;
  Description.FrameAddress := FrameBusAddress;
  Description.BufferAddress := TransmitBuffersAddress + MsduId * HttTransmitBufferBytes;
  Description.PrefetchLength := PrefetchLength(Length);
  Description.HasFrequency := HasFrequency;
  BuildTransmitBuffer(@Buffer[0], Description);
  SameBytes(@Buffer[0], HttTransmitBufferBytes, LinuxBuffer, Name + ': ath10k_htt_txbuf_32 of TX_FRM');
  Check(HttTransmitBufferBytes = AthJoin_txbuf_size, Name + ': the transmit buffer is 40 bytes');
  Check(Description.PrefetchLength = LinuxSg1Length, Name + ': the gather list''s frame part is the prefetch');
  Check(HttPrefetchBytes = LinuxPrefetch, Name + ': htt->prefetch_len');
  Check((Description.BufferAddress + HttTransmitHeaderOffset = AthJoin_data_0_sg0_paddr) and
    (HttTransmitHeaderBytes = AthJoin_data_0_sg0_len) and (FrameBusAddress = AthJoin_data_0_sg1_paddr),
    Name + ': the gather list''s HTC part');
end;

procedure TestDataOut;
const
  { As the 802.11 layer hands them to TransmitData (EthernetToData):
    a QoS data frame to the DS with a DHCP discover, TID 0; EAPOL
    message 2 as TID 7 before the pairwise key; a non-QoS ARP. }
  QosData: array[0..69] of Byte = (
    $88, $01, $2C, $00, $00, $0C, $43, $26, $60, $00, $02, $11, $22, $33, $44, $55,
    $FF, $FF, $FF, $FF, $FF, $FF, $30, $01, $00, $00, $AA, $AA, $03, $00, $00, $00,
    $08, $00, $45, $00, $01, $48, $12, $34, $00, $00, $40, $11, $00, $00, $00, $00,
    $00, $00, $FF, $FF, $FF, $FF, $00, $44, $00, $43, $01, $34, $00, $00, $01, $01,
    $06, $00, $DE, $AD, $BE, $EF);
  Eapol: array[0..50] of Byte = (
    $88, $01, $2C, $00, $00, $0C, $43, $26, $60, $00, $02, $11, $22, $33, $44, $55,
    $00, $0C, $43, $26, $60, $00, $10, $00, $07, $00, $AA, $AA, $03, $00, $00, $00,
    $88, $8E, $02, $03, $00, $75, $02, $01, $0A, $00, $10, $00, $00, $00, $00, $00,
    $00, $00, $01);
  PlainData: array[0..39] of Byte = (
    $08, $01, $2C, $00, $00, $0C, $43, $26, $60, $00, $02, $11, $22, $33, $44, $55,
    $00, $0C, $43, $26, $60, $01, $40, $00, $AA, $AA, $03, $00, $00, $00, $08, $06,
    $00, $01, $08, $00, $06, $04, $00, $01);
begin
  Check((AthJoin_data_0_result = 0) and (AthJoin_data_1_result = 0) and (AthJoin_data_2_result = 0),
    'ath10k join: Linux sent the frames');
  { After the key: mac80211 sets the Protected bit (no CCMP header for
    ath10k's keys), ath10k encrypts in the firmware. }
  SameData(0, @QosData[0], Length(QosData), True, AthJoin_data_0_frame, AthJoin_data_0_txbuf, AthJoin_data_0_sg1_len,
    AthJoin_data_0_prefetch_len, True, 'ath10k join: protected QoS data');
  SameData(1, @Eapol[0], Length(Eapol), False, AthJoin_data_1_frame, AthJoin_data_1_txbuf, AthJoin_data_1_sg1_len,
    AthJoin_data_1_prefetch_len, True, 'ath10k join: EAPOL before the key (NO_ENCRYPT, TID 7)');
  SameData(2, @PlainData[0], Length(PlainData), True, AthJoin_data_2_frame, AthJoin_data_2_txbuf,
    AthJoin_data_2_sg1_len, AthJoin_data_2_prefetch_len, True, 'ath10k join: protected non-QoS data (TID 16)');
  SameData(3, @QosData[0], Length(QosData), True, AthJoin_data_3_frame, AthJoin_data_3_txbuf, AthJoin_data_3_sg1_len,
    AthJoin_data_3_prefetch_len, False, 'ath10k join: protected QoS data, HTT before 3.4 (32-bit peer id)');
end;

{ --- Data in ------------------------------------------------------------------------- }

var
  Delivered: array[0..2047] of Byte;
  DeliveredLength: Integer;
  DeliveredCount: Integer;

procedure TakeEthernet(Context: Pointer; Ethernet: PByte; Length: Integer);
begin
  Inc(DeliveredCount);
  if Length <= SizeOf(Delivered) then
  begin
    Move(Ethernet^, Delivered[0], Length);
    DeliveredLength := Length;
  end;
end;

procedure PutLe32At(Data: PByte; Value: LongWord);
begin
  Data[0] := Byte(Value);
  Data[1] := Byte(Value shr 8);
  Data[2] := Byte(Value shr 16);
  Data[3] := Byte(Value shr 24);
end;

const
  { A DHCP offer's first bytes after the LLC/SNAP header (IPv4). }
  Ipv4Payload: array[0..19] of Byte = ($45, $00, $01, $48, $00, $01, $00, $00, $40, $11, $00, $00, $C0, $A8,
    $01, $01, $FF, $FF, $FF, $FF);
  LlcIpv4: array[0..7] of Byte = ($AA, $AA, $03, $00, $00, $00, $08, $00);

{ The receive buffer the firmware fills for a CCMP QoS data frame from
  the DS to Destination, native wifi decap: the attention, MPDU start,
  MSDU start and end and rx_hdr_status as rx_desc.h has them, then the
  MSDU (the 3-address native wifi header, the LLC/SNAP header, the
  payload; no MIC, the hardware took it). Decrypted: the firmware's
  decrypt went well (else RX_ATTENTION_FLAGS_DECRYPT_ERR). }
function BuildReceiveBuffer(Buffer: PByte; const Destination: TWirelessAddress; KeyIndex: Byte;
  Decrypted, Encrypted: Boolean): Integer;
var
  Attention: LongWord;
  Header, Msdu: PByte;
  Position, Index: Integer;
begin
  FillChar(Buffer^, ReceiveBufferBytes, 0);
  Attention := AthValue_RX_ATTENTION_FLAGS_MSDU_DONE or AthValue_RX_ATTENTION_FLAGS_FIRST_MPDU or
    AthValue_RX_ATTENTION_FLAGS_LAST_MPDU;
  if (Destination[0] and 1) <> 0 then
    Attention := Attention or AthValue_RX_ATTENTION_FLAGS_MCAST_BCAST
  else
    Attention := Attention or AthValue_RX_ATTENTION_FLAGS_DIRECTED;
  if Encrypted and not Decrypted then
    Attention := Attention or AthValue_RX_ATTENTION_FLAGS_DECRYPT_ERR;
  PutLe32At(Buffer + AthAt_htt_rx_desc_v1_attention + AthAt_rx_attention_flags, Attention);
  if Encrypted then
    PutLe32At(Buffer + AthAt_htt_rx_desc_v1_mpdu_start + AthAt_rx_mpdu_start_info0,
      LongWord(AthValue_HTT_RX_MPDU_ENCRYPT_AES_CCM_WPA2) shl AthValue_RX_MPDU_START_INFO0_ENCRYPT_TYPE_LSB)
  else
    PutLe32At(Buffer + AthAt_htt_rx_desc_v1_mpdu_start + AthAt_rx_mpdu_start_info0,
      LongWord(AthValue_HTT_RX_MPDU_ENCRYPT_NONE) shl AthValue_RX_MPDU_START_INFO0_ENCRYPT_TYPE_LSB);
  PutLe32At(Buffer + AthAt_htt_rx_desc_v1_msdu_start + AthAt_rx_msdu_start_common_info0,
    24 + Length(LlcIpv4) + Length(Ipv4Payload));
  PutLe32At(Buffer + AthAt_htt_rx_desc_v1_msdu_start + AthAt_rx_msdu_start_common_info1,
    LongWord(AthValue_RX_MSDU_DECAP_NATIVE_WIFI) shl AthValue_RX_MSDU_START_INFO1_DECAP_FORMAT_LSB);
  PutLe32At(Buffer + AthAt_htt_rx_desc_v1_msdu_end + AthAt_rx_msdu_end_common_info0,
    AthValue_RX_MSDU_END_INFO0_FIRST_MSDU or AthValue_RX_MSDU_END_INFO0_LAST_MSDU);
  { rx_hdr_status: the header as received (QoS data, from the DS,
    Protected), padded to 4, then the CCMP header (PN 0x1234, the key
    id). }
  Header := Buffer + AthAt_htt_rx_desc_v1_rx_hdr_status;
  Header[0] := $88;
  Header[1] := $02;
  if Encrypted then
    Header[1] := $42;
  Move(Destination[0], Header[4], 6);
  Move(AccessPoint[0], Header[10], 6);
  Move(Router[0], Header[16], 6);
  Header[22] := $50;
  Header[24] := 0;
  if Encrypted then
  begin
    Header[28] := $34;
    Header[29] := $12;
    Header[31] := $20 or (KeyIndex shl 6);
  end;
  { The MSDU: native wifi's 3-address header without QoS, the LLC/SNAP
    header and the payload. }
  Msdu := Buffer + AthAt_htt_rx_desc_v1_msdu_payload;
  Msdu[0] := $08;
  Msdu[1] := $02;
  Move(Destination[0], Msdu[4], 6);
  Move(AccessPoint[0], Msdu[10], 6);
  Move(Router[0], Msdu[16], 6);
  Position := 24;
  for Index := 0 to High(LlcIpv4) do
    Msdu[Position + Index] := LlcIpv4[Index];
  Inc(Position, Length(LlcIpv4));
  for Index := 0 to High(Ipv4Payload) do
    Msdu[Position + Index] := Ipv4Payload[Index];
  Result := Position + Length(Ipv4Payload);
end;

{ What the station's 802.11 layer does with a data frame from the access
  point once the port is authorized and both keys are in
  (Wireless.DeviceReceive's ReceiveData and DeliverData, PN check
  aside): True when it hands the Ethernet frame on. }
function LayerDelivers(Frame: PByte; Length: Integer; const Info: TWirelessReceiveInfo): Boolean;
var
  SecurityHeader: Integer;
  Protected: Boolean;
begin
  Result := False;
  DeliveredCount := 0;
  DeliveredLength := 0;
  if (Info.Flags and ReceiveDecryptFailed) <> 0 then
    Exit;
  SecurityHeader := 0;
  Protected := (FrameFlags(Frame) and FrameFlagProtected) <> 0;
  if Protected then
  begin
    if (Info.Flags and ReceiveDecrypted) = 0 then
      Exit;
    if (Info.Flags and ReceiveSecurityHeaderPresent) <> 0 then
      SecurityHeader := CcmpHeaderBytes;
  end;
  if UnprotectedDataRefused(Protected, (Info.Flags and ReceiveDecrypted) <> 0, True) then
    Exit;
  Result := DataToEthernet(Frame, Length, SecurityHeader, 0, @Delivered[0], @TakeEthernet, nil) = 1;
end;

procedure ExpectEthernet(const Destination: TWirelessAddress; const Name: string);
var
  Expected: array of Byte;
  Index: Integer;
begin
  SetLength(Expected, 14 + Length(Ipv4Payload));
  Move(Destination[0], Expected[0], 6);
  Move(Router[0], Expected[6], 6);
  Expected[12] := $08;
  Expected[13] := $00;
  for Index := 0 to High(Ipv4Payload) do
    Expected[14 + Index] := Ipv4Payload[Index];
  SameBytes(@Delivered[0], DeliveredLength, Expected, Name);
end;

procedure TestReceive(const Destination: TWirelessAddress; KeyIndex: Byte; InOrder: Boolean; const Name: string);
var
  Buffer, Frame: PByte;
  MsduLength, FrameLength: LongWord;
  Mpdu: TAtherosMpdu;
  Info: TWirelessReceiveInfo;
  Expected: LongWord;
begin
  GetMem(Buffer, ReceiveBufferBytes);
  GetMem(Frame, MaximumReceivedFrame);
  try
    MsduLength := BuildReceiveBuffer(Buffer, Destination, KeyIndex, True, True);
    DescribeMpdu(Buffer, Buffer, not InOrder, False, Mpdu);
    Check(Mpdu.Decrypted and not Mpdu.FcsError and not Mpdu.Management and (Mpdu.EncryptType = EncryptCcmp),
      Name + ': ath10k_htt_rx_h_mpdu''s is_decrypted');
    Check(ValidAmsdu(Buffer), Name + ': ath10k_htt_rx_validate_amsdu');
    Check(BuildReceivedFrame(Mpdu, Buffer, Buffer + PayloadOffset, MsduLength, Frame, FrameLength),
      Name + ': ath10k_htt_rx_h_undecap_nwifi');
    FillChar(Info, SizeOf(Info), 0);
    Info.Flags := ReceiveFlagsOf(Mpdu, 0);
    if InOrder then
    begin
      { fill_crypt_header false: RX_FLAG_DECRYPTED, IV_STRIPPED,
        MMIC_STRIPPED, and the Protected bit cleared. }
      Expected := ReceiveDecrypted or ReceiveReplayChecked;
      Check((FrameLength = 26 + Length(LlcIpv4) + Length(Ipv4Payload)) and (Frame[1] = $02),
        Name + ': the original QoS header, the IV stripped, the Protected bit cleared');
    end
    else
    begin
      { fill_crypt_header: RX_FLAG_DECRYPTED, MIC_STRIPPED, ICV_STRIPPED,
        MMIC_STRIPPED; the CCMP header kept and the Protected bit. }
      Expected := ReceiveDecrypted or ReceiveSecurityHeaderPresent;
      Check((FrameLength = 26 + CcmpHeaderBytes + Length(LlcIpv4) + Length(Ipv4Payload)) and (Frame[1] = $42) and
        (Frame[26] = $34) and (Frame[29] = ($20 or (KeyIndex shl 6))),
        Name + ': the original QoS header and its CCMP header, Protected');
    end;
    Check(Info.Flags = Expected, Name + ': the receive flags (RX_FLAG_DECRYPTED ...)');
    Check(CompareMem(Frame + 4, @Destination[0], 6) and CompareMem(Frame + 10, @AccessPoint[0], 6) and
      CompareMem(Frame + 16, @Router[0], 6), Name + ': the addresses put back');
    Check(LayerDelivers(Frame, FrameLength, Info), Name + ': the 802.11 layer hands it to the stack');
    ExpectEthernet(Destination, Name + ': the Ethernet frame the stack gets');

    { The same frame the firmware could not decrypt: passed on as a
      decrypt failure, dropped. }
    MsduLength := BuildReceiveBuffer(Buffer, Destination, KeyIndex, False, True);
    DescribeMpdu(Buffer, Buffer, not InOrder, False, Mpdu);
    Check(not Mpdu.Decrypted and (ReceiveFlagsOf(Mpdu, 0) = ReceiveDecryptFailed),
      Name + ': a decrypt error is a decrypt failure');
    Check(BuildReceivedFrame(Mpdu, Buffer, Buffer + PayloadOffset, MsduLength, Frame, FrameLength) and
      (Frame[1] = $42), Name + ': undecrypted, the Protected bit stays');
    Info.Flags := ReceiveFlagsOf(Mpdu, 0);
    Check(not LayerDelivers(Frame, FrameLength, Info), Name + ': undecrypted, the layer drops it');

    { A frame sent without protection once there is a key: dropped
      (ieee80211_drop_unencrypted). }
    MsduLength := BuildReceiveBuffer(Buffer, Destination, KeyIndex, False, False);
    DescribeMpdu(Buffer, Buffer, not InOrder, False, Mpdu);
    Check(BuildReceivedFrame(Mpdu, Buffer, Buffer + PayloadOffset, MsduLength, Frame, FrameLength),
      Name + ': unprotected, undecapped');
    Info.Flags := ReceiveFlagsOf(Mpdu, 0);
    Check((Info.Flags = 0) and not LayerDelivers(Frame, FrameLength, Info),
      Name + ': unprotected with a key in place, the layer drops it');
  finally
    FreeMem(Frame);
    FreeMem(Buffer);
  end;
end;

procedure TestDataIn;
begin
  { ieee80211_drop_unencrypted's rule itself. }
  Check(not UnprotectedDataRefused(False, True, True), 'ath10k join: a hardware-decrypted frame without the ' +
    'Protected bit passes (RX_FLAG_DECRYPTED)');
  Check(UnprotectedDataRefused(False, False, True), 'ath10k join: an unprotected frame with a key is refused');
  Check(not UnprotectedDataRefused(False, False, False), 'ath10k join: an unprotected frame without a key passes');
  Check(not UnprotectedDataRefused(True, True, True), 'ath10k join: a protected frame passes');
  { The QCA9377 firmware reorders (WMI_SERVICE_RX_FULL_REORDER): its
    frames come by the in-order indication. }
  TestReceive(OurAddress, 0, True, 'ath10k join: in-order unicast under the pairwise key');
  TestReceive(Broadcast, 1, True, 'ath10k join: in-order broadcast under the group key');
  TestReceive(OurAddress, 0, False, 'ath10k join: RX_IND unicast under the pairwise key');
  TestReceive(Broadcast, 1, False, 'ath10k join: RX_IND broadcast under the group key');
end;

procedure TestAtherosJoin;
var
  Before: Integer;
begin
  Before := PassedChecks;
  TestKeys;
  TestDataOut;
  TestDataIn;
  WriteLn('ath10k join model: ', PassedChecks - Before, ' checks passed');
end;

end.
