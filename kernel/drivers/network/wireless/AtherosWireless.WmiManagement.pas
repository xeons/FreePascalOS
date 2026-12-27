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
  Management frames over WMI (wmi-tlv.c, mac.c), for firmware that
  wants them there (ATH10K_FW_FEATURE_HAS_WMI_MGMT_TX or
  WMI_SERVICE_MGMT_TX_WMI): ath10k_mac_tx_h_get_txpath's choice, the TLV
  MGMT_TX_SEND command (by reference: the frame stays in DMA memory, the
  command carries its first 64 bytes; ath10k_wmi_tlv_op_gen_mgmt_tx_send)
  and the completion events (single and bundled). TLV firmware has no
  copying MGMT_TX command ("not implemented; HTT is used"), so without
  ATH10K_FW_FEATURE_MGMT_TX_BY_REF such firmware gets none, as in Linux.
  Pure: the host test checks it.
}
unit AtherosWireless.WmiManagement;

{$mode objfpc}
{$pointermath on}

interface

const
  WmiManagementTransmitSendCommand = $7008;
  TagManagementTransmitCommand = $1A6;
  TagManagementTransmitBundle = $228;
  { WMI_TLV_MGMT_TX_FRAME_MAX_LEN, IEEE80211_CCMP_MIC_LEN. }
  ManagementFrameCopyBytes = 64;
  ManagementMicBytes = 8;
  MaximumBundleReports = 64;

type
  TWmiManagementCompletions = record
    Count: Integer;
    DescriptorIds: array[0..MaximumBundleReports - 1] of LongWord;
    Statuses: array[0..MaximumBundleReports - 1] of LongWord;
  end;

{ ath10k_mac_tx_h_get_txpath for a management frame: WMI or HTT. }
function ManagementOverWmi(HasWmiManagementFeature, HasManagementServiceBit: Boolean): Boolean;
{ ath10k_wmi_tlv_op_gen_mgmt_tx_send: FrameLength already counts the
  MIC room a protected robust frame gets. The command's length. }
function BuildManagementTransmitSend(Buffer: PByte; VdevId, DescriptorId: LongWord; FrameAddress: QWord;
  Frame: PByte; FrameLength: LongWord): Integer;
{ ath10k_wmi_tlv_op_pull_mgmt_tx_compl_ev (one report) and
  _bundle_compl_ev; False: -EPROTO. }
function ParseManagementCompletion(Data: PByte; Length: Integer; out Completions: TWmiManagementCompletions): Boolean;
function ParseManagementBundle(Data: PByte; Length: Integer; out Completions: TWmiManagementCompletions): Boolean;

implementation

uses
  AtherosWireless.Bytes,
  AtherosWireless.WmiConstants,
  AtherosWireless.WmiCommands;

const
  TlvHeaderBytes = 4;

function ReadLe32(Data: PByte): LongWord; inline;
begin
  Result := LongWord(Data[0]) or (LongWord(Data[1]) shl 8) or (LongWord(Data[2]) shl 16) or
    (LongWord(Data[3]) shl 24);
end;

procedure PutLe32(Data: PByte; Value: LongWord); inline;
begin
  Data[0] := Value and $FF;
  Data[1] := (Value shr 8) and $FF;
  Data[2] := (Value shr 16) and $FF;
  Data[3] := Value shr 24;
end;

function ManagementOverWmi(HasWmiManagementFeature, HasManagementServiceBit: Boolean): Boolean;
begin
  Result := HasWmiManagementFeature or HasManagementServiceBit;
end;

function BuildManagementTransmitSend(Buffer: PByte; VdevId, DescriptorId: LongWord; FrameAddress: QWord;
  Frame: PByte; FrameLength: LongWord): Integer;
var
  Command, Bytes: PByte;
  CopyLength: LongWord;
begin
  Result := 0;
  CopyLength := FrameLength;
  if CopyLength > ManagementFrameCopyBytes then
    CopyLength := ManagementFrameCopyBytes;
  CopyLength := (CopyLength + 3) and not LongWord(3);
  { struct wmi_tlv_mgmt_tx_cmd: vdev_id, desc_id, chanfreq, le64 paddr,
    frame_len, buf_len (packed, 28 bytes). }
  Command := StartStructure(Buffer, Result, TagManagementTransmitCommand, 28);
  PutLe32(Command, VdevId);
  PutLe32(Command + 4, DescriptorId);
  PutLe32(Command + 8, 0);
  PutLe32(Command + 12, LongWord(FrameAddress));
  PutLe32(Command + 16, LongWord(FrameAddress shr 32));
  PutLe32(Command + 20, FrameLength);
  PutLe32(Command + 24, CopyLength);
  Bytes := StartStructure(Buffer, Result, TagArrayByte, CopyLength);
  if CopyLength > FrameLength then
    Move(Frame^, Bytes^, FrameLength)
  else
    Move(Frame^, Bytes^, CopyLength);
end;

function ParseManagementCompletion(Data: PByte; Length: Integer; out Completions: TWmiManagementCompletions): Boolean;
var
  Position, TlvLength: Integer;
begin
  FillChar(Completions, SizeOf(Completions), 0);
  Result := False;
  Position := 0;
  while Position + TlvHeaderBytes <= Length do
  begin
    { struct wmi_tlv: length, then tag. }
    TlvLength := Data[Position] or (Integer(Data[Position + 1]) shl 8);
    if Position + TlvHeaderBytes + TlvLength > Length then
      Exit;
    { struct wmi_tlv_mgmt_tx_compl_ev: desc_id, status, pdev_id, ppdu_id,
      ack_rssi. }
    if ((Data[Position + 2] or (Word(Data[Position + 3]) shl 8)) = TagManagementTransmitCompletion) and
      (TlvLength >= 8) then
    begin
      Completions.Count := 1;
      Completions.DescriptorIds[0] := ReadLe32(Data + Position + TlvHeaderBytes);
      Completions.Statuses[0] := ReadLe32(Data + Position + TlvHeaderBytes + 4);
      Exit(True);
    end;
    Inc(Position, TlvHeaderBytes + TlvLength);
  end;
end;

function ParseManagementBundle(Data: PByte; Length: Integer; out Completions: TWmiManagementCompletions): Boolean;
var
  Position, TlvLength, Index: Integer;
  Tag: Word;
  Reports: LongWord;
  HaveReports: Boolean;
  Ids, Statuses: PByte;
  IdsLength, StatusesLength: Integer;
begin
  FillChar(Completions, SizeOf(Completions), 0);
  Result := False;
  HaveReports := False;
  Reports := 0;
  Ids := nil;
  Statuses := nil;
  IdsLength := 0;
  StatusesLength := 0;
  Position := 0;
  while Position + TlvHeaderBytes <= Length do
  begin
    { struct wmi_tlv: length, then tag. }
    TlvLength := Data[Position] or (Integer(Data[Position + 1]) shl 8);
    Tag := Data[Position + 2] or (Word(Data[Position + 3]) shl 8);
    if Position + TlvHeaderBytes + TlvLength > Length then
      Exit;
    if (Tag = TagManagementTransmitBundle) and (TlvLength >= 4) then
    begin
      HaveReports := True;
      Reports := ReadLe32(Data + Position + TlvHeaderBytes);
    end
    else if Tag = TagArrayUint32 then
    begin
      { The first array the descriptor ids, the second the statuses
        (then the PPDU ids and acknowledgement signals). }
      if Ids = nil then
      begin
        Ids := Data + Position + TlvHeaderBytes;
        IdsLength := TlvLength;
      end
      else if Statuses = nil then
      begin
        Statuses := Data + Position + TlvHeaderBytes;
        StatusesLength := TlvLength;
      end;
    end;
    Inc(Position, TlvHeaderBytes + TlvLength);
  end;
  if not HaveReports or (Ids = nil) or (Statuses = nil) then
    Exit;
  if Reports > MaximumBundleReports then
    Reports := MaximumBundleReports;
  for Index := 0 to Integer(Reports) - 1 do
  begin
    if ((Index + 1) * 4 > IdsLength) or ((Index + 1) * 4 > StatusesLength) then
      Break;
    Completions.DescriptorIds[Index] := ReadLe32(Ids + Index * 4);
    Completions.Statuses[Index] := ReadLe32(Statuses + Index * 4);
    Completions.Count := Index + 1;
  end;
  Result := True;
end;

end.
