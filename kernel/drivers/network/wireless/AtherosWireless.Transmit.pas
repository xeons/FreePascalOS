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

  Translated in part from Linux's ath10k driver
  (drivers/net/wireless/ath/ath10k), licensed ISC:

  Copyright (c) 2005-2011 Atheros Communications Inc.
  Copyright (c) 2011-2017 Qualcomm Atheros, Inc.
  Copyright (c) 2018-2019, The Linux Foundation. All rights reserved.
  Copyright (c) Qualcomm Technologies, Inc. and/or its subsidiaries.

  Permission to use, copy, modify, and/or distribute this software for any
  purpose with or without fee is hereby granted, provided that the above
  copyright notice and this permission notice appear in all copies.

  THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES
  WITH REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF
  MERCHANTABILITY AND FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR
  ANY SPECIAL, DIRECT, INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES
  WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN
  ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF
  OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.
}

{
  Frames out and keys in. A frame goes as ath10k_mac_op_tx hands it to
  HTT (htt 3.x: management frames on the HTT path too, TID 17, unless
  the firmware wants them over WMI, AtherosWireless.WmiManagement): data in
  native wifi mode (ath10k_tx_h_nwifi: the QoS control dropped, its TID
  kept), protected management frames with the CCMP header mac80211
  inserts for IEEE80211_KEY_FLAG_GENERATE_IV_MGMT and the 8 bytes of MIC
  room ath10k_htt_tx adds. Keys as ath10k_set_key installs them
  (ath10k_install_key, the peer authorized after the pairwise key).
}
unit AtherosWireless.Transmit;

{$mode objfpc}
{$pointermath on}

interface

uses
  Wireless.Adapters,
  AtherosWireless.Types;

function AtherosTransmitManagement(Context: Pointer; Frame: PByte; Length: Integer): Boolean;
function AtherosTransmitData(Context: Pointer; Frame: PByte; Length: Integer; Flags: LongWord): Boolean;
function AtherosSetKey(Context: Pointer; const Key: TWirelessKey): Boolean;
procedure AtherosRemoveKeys(Context: Pointer);

implementation

uses
  AtherosWireless.Bytes,
  Kernel.Mutex,
  Kernel.Random,
  Wireless.Definitions,
  AtherosWireless.WmiConstants,
  AtherosWireless.WmiCommands,
  AtherosWireless.WmiPeerCommands,
  AtherosWireless.HttMessages,
  AtherosWireless.HttTransmit,
  AtherosWireless.FirmwareFile,
  AtherosWireless.Wmi,
  AtherosWireless.WmiManagement,
  AtherosWireless.Commands;

const
  ErrorNoSpace = -28;
  CcmpHeaderBytes = 8;
  CcmpMicBytes = 8;
  ManagementHeaderBytes = 24;
  MaximumManagementFrame = 2304;
  CipherSuiteTkip = 2;
  CipherSuiteCcmp = 4;
  KeyKindPairwise = 1;
  KeyKindGroup = 2;
  KeyKindManagementGroup = 3;
  FrameControlProtected = $40;
  QosDataSubtype = $80;
  TypeMask = $0C;
  TypeData = $08;
  { Public (4), HT (7), ... : the action categories that are not robust. }
  NonRobustCategories = [4, 7, 11, 15, 20, 21, 22, 127];

function IsRobustManagement(Frame: PByte; Length: Integer): Boolean;
begin
  case Frame[0] and FrameSubtypeMask of
    FrameDisassociation, FrameDeauthentication:
      Result := True;
    FrameAction:
      Result := (Length > ManagementHeaderBytes) and not ((Frame[ManagementHeaderBytes] and $7F) in NonRobustCategories);
  else
    Result := False;
  end;
end;

{ ath10k_mgmt_over_wmi_tx_work for one frame: by reference from a
  transmit slot (ath10k_wmi_mgmt_tx_send), the MIC room a protected
  robust frame needs added; without MGMT_TX_BY_REF TLV firmware has no
  command (ath10k_wmi_mgmt_tx's -EOPNOTSUPP). }
function TransmitManagementOverWmi(Device: PAtherosDevice; Frame: PByte; Length: Integer): Boolean;
var
  Slot, Status: Integer;
  Buffer, Command: PByte;
  BusAddress: LongWord;
begin
  Result := False;
  if not HasFeature(Device^.Firmware, FeatureManagementTransmitByReference) then
  begin
    ReportNumber(Device, 'failed to transmit management frame via WMI: ', ErrorNotSupported);
    Exit;
  end;
  Slot := ClaimManagementSlot(Device, Buffer, BusAddress);
  if Slot < 0 then
  begin
    { idr_alloc's -ENOSPC past mgmt_max_num_pending_tx. }
    ReportNumber(Device, 'failed to transmit management frame by ref via WMI: ', ErrorNoSpace);
    Exit;
  end;
  Move(Frame^, Buffer^, Length);
  if ((Frame[1] and FrameControlProtected) <> 0) and ((Frame[0] and FrameSubtypeMask) in
    [FrameAction, FrameDeauthentication, FrameDisassociation]) then
  begin
    FillChar(Buffer[Length], ManagementMicBytes, 0);
    Inc(Length, ManagementMicBytes);
  end;
  Command := WmiBegin(Device);
  Status := WmiSend(Device, WmiManagementTransmitSendCommand, BuildManagementTransmitSend(Command, Device^.VdevId,
    Slot, BusAddress, Buffer, Length));
  if Status <> 0 then
  begin
    ReportNumber(Device, 'failed to transmit management frame by ref via WMI: ', Status);
    CompleteTransmit(Device, Slot, False);
    Exit;
  end;
  Inc(Device^.TransmitFrames);
  Result := True;
end;

{ ath10k_mac_tx_h_get_txpath, then the path: WMI, HTT 3.x's TX_FRM in
  management mode, or older HTT's MGMT_TX. A frame without the
  protected bit goes with NO_ENCRYPT (ath10k_tx_h_use_hwcrypto false:
  ATH10K_SKB_F_NO_HWCRYPT). }
function SendManagement(Device: PAtherosDevice; Frame: PByte; Length: Integer; Tail: Integer): Boolean;
begin
  if ManagementOverWmi(HasFeature(Device^.Firmware, FeatureHasWmiManagementTransmit),
    HasService(Device, ServiceManagementTransmitWmi)) then
    Result := TransmitManagementOverWmi(Device, Frame, Length)
  else if Device^.HttMajor >= 3 then
    Result := HttTransmitFrame(Device, Frame, Length, TransmitModeManagement,
      (Frame[1] and FrameControlProtected) = 0, TidManagement, Tail)
  else
    Result := HttTransmitManagement(Device, Frame, Length, Tail);
end;

function AtherosTransmitManagement(Context: Pointer; Frame: PByte; Length: Integer): Boolean;
var
  Device: PAtherosDevice;
  Copy: array[0..MaximumManagementFrame + CcmpHeaderBytes - 1] of Byte;
  Number: QWord;
  Header: PByte;
begin
  Device := PAtherosDevice(Context);
  Result := False;
  if not Device^.Running or Device^.Crashed or (Length < ManagementHeaderBytes) or
    (Length > MaximumManagementFrame) then
    Exit;
  if Device^.TransmitPaused <> 0 then
    Exit;
  if Device^.UseManagementProtection and Device^.PairwiseKey and ((Frame[4] and 1) = 0) and
    IsRobustManagement(Frame, Length) then
  begin
    { ccmp_encrypt_skb with a hardware key: the header moved up, the PN
      (mac80211's per-key counter) in the CCMP header. }
    Inc(Device^.ManagementPacketNumber);
    Number := Device^.ManagementPacketNumber;
    Move(Frame^, Copy[0], ManagementHeaderBytes);
    Copy[1] := Copy[1] or FrameControlProtected;
    Header := @Copy[ManagementHeaderBytes];
    Header[0] := Byte(Number);
    Header[1] := Byte(Number shr 8);
    Header[2] := 0;
    Header[3] := $20 or Byte(Device^.PairwiseKeyIndex shl 6);
    Header[4] := Byte(Number shr 16);
    Header[5] := Byte(Number shr 24);
    Header[6] := Byte(Number shr 32);
    Header[7] := Byte(Number shr 40);
    Move(Frame[ManagementHeaderBytes], Copy[ManagementHeaderBytes + CcmpHeaderBytes], Length - ManagementHeaderBytes);
    Result := SendManagement(Device, @Copy[0], Length + CcmpHeaderBytes, CcmpMicBytes);
  end
  else
    Result := SendManagement(Device, Frame, Length, 0);
end;

function AtherosTransmitData(Context: Pointer; Frame: PByte; Length: Integer; Flags: LongWord): Boolean;
var
  Device: PAtherosDevice;
  Copy: array[0..MaximumManagementFrame - 1] of Byte;
  HeaderLength: Integer;
  Tid: LongWord;
  NoEncrypt: Boolean;
begin
  Device := PAtherosDevice(Context);
  Result := False;
  if not Device^.Running or Device^.Crashed or (Length < 24) or (Length > MaximumManagementFrame) then
    Exit;
  if Device^.TransmitPaused <> 0 then
    Exit;
  Move(Frame^, Copy[0], Length);
  if Device^.PairwiseKey and ((Flags and TransmitNoEncryption) = 0) then
    Copy[1] := Copy[1] or FrameControlProtected;
  { ath10k_mac_tx_h_fill_cb: a frame that is not protected goes with
    NO_ENCRYPT. }
  NoEncrypt := (Copy[1] and FrameControlProtected) = 0;
  Tid := TidNonQosMulticast;
  if ((Copy[0] and TypeMask) = TypeData) and ((Copy[0] and QosDataSubtype) <> 0) then
  begin
    { ath10k_tx_h_nwifi: the QoS control (after the 24- or 30-byte header)
      dropped; a QoS null function goes as a plain one, without QoS. }
    HeaderLength := 24;
    if (Copy[1] and 3) = 3 then
      HeaderLength := 30;
    if Length < HeaderLength + 2 then
      Exit;
    if (Copy[0] and $F0) <> $C0 then
      Tid := Copy[HeaderLength] and $0F;
    Move(Copy[HeaderLength + 2], Copy[HeaderLength], Length - HeaderLength - 2);
    Dec(Length, 2);
    Copy[0] := Copy[0] and not QosDataSubtype;
  end;
  Result := HttTransmitFrame(Device, @Copy[0], Length, TransmitModeNativeWifi, NoEncrypt, Tid, 0);
end;

{ The slot of Key in Device^.Keys: 0 the pairwise key, 1 to 4 the
  group keys by index. }
function KeySlot(const Key: TWirelessKey): Integer;
begin
  if Key.Kind = KeyKindPairwise then
    Result := 0
  else
    Result := 1 + Integer(Key.KeyIndex and 3);
end;

{ ath10k_send_key and ath10k_install_key; Disable: DISABLE_KEY. }
function SendKey(Device: PAtherosDevice; const Key: TWirelessKey; Disable: Boolean): Integer;
var
  Parameters: TWmiKeyParameters;
begin
  FillChar(Parameters, SizeOf(Parameters), 0);
  Parameters.VdevId := Device^.VdevId;
  Parameters.KeyIndex := Key.KeyIndex;
  Parameters.KeyLength := Key.KeyLength;
  if Key.Kind = KeyKindPairwise then
  begin
    Parameters.KeyFlags := KeyPairwise;
    Move(Key.Address, Parameters.Address, 6);
  end
  else
  begin
    Parameters.KeyFlags := KeyGroup;
    Parameters.Address := Device^.Bssid;
  end;
  case Key.Cipher of
    CipherSuiteCcmp:
      Parameters.Cipher := CipherAesCcm;
    CipherSuiteTkip:
      begin
        Parameters.Cipher := CipherTkip;
        Parameters.TransmitMicLength := 8;
        Parameters.ReceiveMicLength := 8;
      end;
  else
    Exit(ErrorNotSupported);
  end;
  Parameters.HasKey := True;
  if Key.KeyLength > SizeOf(Parameters.Key) then
    Exit(ErrorInvalid);
  Move(Key.Key[0], Parameters.Key[0], Key.KeyLength);
  if Disable then
    if Key.Kind = KeyKindPairwise then
    begin
      Parameters.Cipher := CipherNone;
      Parameters.HasKey := False;
    end
    else
      { Not all firmware removes group keys well: a junk key replaces it. }
      FillRandom(@Parameters.Key[0], Key.KeyLength);
  Result := InstallKey(Device, Parameters);
end;

function AtherosSetKey(Context: Pointer; const Key: TWirelessKey): Boolean;
var
  Device: PAtherosDevice;
  Status, Slot: Integer;
begin
  Device := PAtherosDevice(Context);
  { BIP is mac80211's in software (ath10k_set_key returns 1). }
  if Key.Kind = KeyKindManagementGroup then
    Exit(True);
  Result := False;
  if not Device^.Running or not (Key.Kind in [KeyKindPairwise, KeyKindGroup]) or (Key.KeyIndex > MaximumKeyIndex) then
    Exit;
  AcquireMutex(Device^.ConfigurationMutex);
  if not Device^.BssPeer then
    Status := ErrorNotSupported
  else
    Status := SendKey(Device, Key, False);
  if Status = 0 then
  begin
    Slot := KeySlot(Key);
    Device^.Keys[Slot] := Key;
    Device^.KeyInstalled[Slot] := True;
    if Key.Kind = KeyKindPairwise then
    begin
      Device^.PairwiseKey := True;
      Device^.PairwiseCipher := Key.Cipher;
      Device^.PairwiseKeyIndex := Key.KeyIndex;
      { mac80211's tx_pn of a new key starts again. }
      Device^.ManagementPacketNumber := 0;
      SetPeerParameter(Device, TWmiAddress(Key.Address), PeerAuthorize, 1);
    end;
  end
  else
    ReportNumber(Device, 'failed to install key for vdev: ', Status);
  ReleaseMutex(Device^.ConfigurationMutex);
  Result := Status = 0;
end;

{ What mac80211 does before the access point's peer goes: the station's
  pairwise key DISABLE_KEY (ieee80211_free_sta_keys, then
  IEEE80211_STA_NOTEXIST). The group keys go after the peer
  (wpa_supplicant's del_key), when ath10k_set_key finds no peer and
  sends nothing; the peer's deletion takes them from the firmware. }
procedure AtherosRemoveKeys(Context: Pointer);
var
  Device: PAtherosDevice;
  Slot, Status: Integer;
begin
  Device := PAtherosDevice(Context);
  AcquireMutex(Device^.ConfigurationMutex);
  for Slot := 0 to MaximumKeySlots - 1 do
    if Device^.KeyInstalled[Slot] then
    begin
      Device^.KeyInstalled[Slot] := False;
      if Device^.BssPeer and (Device^.Keys[Slot].Kind = KeyKindPairwise) then
      begin
        Status := SendKey(Device, Device^.Keys[Slot], True);
        if Status <> 0 then
          ReportNumber(Device, 'failed to install key for vdev: ', Status);
      end;
    end;
  Device^.PairwiseKey := False;
  ReleaseMutex(Device^.ConfigurationMutex);
end;

end.
