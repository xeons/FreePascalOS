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

  Translated in part from Linux's rtw88 driver
  (drivers/net/wireless/realtek/rtw88), dual licensed GPL-2.0 OR
  BSD-3-Clause, used here under its BSD licence:

  Copyright (c) 2018-2019 Realtek Corporation
  All rights reserved.

  Redistribution and use in source and binary forms, with or without
  modification, are permitted provided that the following conditions
  are met:

  1. Redistributions of source code must retain the above copyright
     notice, this list of conditions and the following disclaimer.
  2. Redistributions in binary form must reproduce the above copyright
     notice, this list of conditions and the following disclaimer in the
     documentation and/or other materials provided with the distribution.
  3. Neither the name of the copyright holder nor the names of its
     contributors may be used to endorse or promote products derived
     from this software without specific prior written permission.

  THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
  "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
  LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
  A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
  HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
  SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
  LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
  DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
  THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
  (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
  OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
}

{
  The station's reserved pages (rtw88's fw.c: rtw_add_rsvd_page_sta,
  rtw_build_rsvd_page, rtw_fw_download_rsvd_page, rtw_send_rsvd_page_h2c):
  the frames the firmware sends by itself in LPS - a PS-Poll, a QoS null
  (the BT null), a null - and the LPS PG DPK and info blocks, after a
  dummy first page, each with its TX descriptor
  (rtw_tx_rsvd_page_pkt_info_update), downloaded to the driver's pages
  at association; then the dummy alone again (its descriptor describes
  the whole download the first time), and the H2C with the pages.
}
unit RealtekWirelessAc.ReservedPages;

{$mode objfpc}
{$pointermath on}

interface

uses
  RealtekWirelessAc.Device;

{ BSS_CHANGED_ASSOC: rtw_fw_download_rsvd_page and rtw_send_rsvd_page_h2c.
  False if the download failed (the H2C is not sent then). }
function DownloadStationReservedPages(Device: PAcDevice): Boolean;

implementation

uses
  IntelWireless.Bytes,
  Memory.KernelHeap,
  RealtekWirelessAc.Registers,
  RealtekWirelessAc.Descriptors,
  RealtekWirelessAc.CommandLayouts,
  RealtekWirelessAc.Commands;

const
  PsPollBytes = 16;
  NullBytes = 24;
  QosNullBytes = 26;
  DummyBytes = 1;
  BufferBytes = ChipReservedDriverPages * TxPageSize;
  DescriptorBytes = ChipTransmitPacketDescriptorBytes;

procedure PutAddress(Frame: PByte; Offset: Integer; constref Address: array of Byte);
var
  Index: Integer;
begin
  for Index := 0 to 5 do
    Frame[Offset + Index] := Address[Index];
end;

{ ieee80211_pspoll_get, ieee80211_nullfunc_get (qos_ok false, then true:
  QoS null with the access point's WMM). Returns the frame's length. }
function BuildFrame(Device: PAcDevice; Kind: Byte; Frame: PByte): Integer;
begin
  case Kind of
    RsvdPsPoll:
      begin
        { IEEE80211_FTYPE_CTL | IEEE80211_STYPE_PSPOLL, the AID with the
          two top bits set, the BSSID, our address. }
        Frame[0] := $A4;
        Frame[1] := 0;
        Frame[2] := Device^.AssociationId and $FF;
        Frame[3] := ((Device^.AssociationId or $C000) shr 8) and $FF;
        PutAddress(Frame, 4, Device^.Bssid);
        PutAddress(Frame, 10, Device^.Address);
        Result := PsPollBytes;
      end;
    RsvdNull, RsvdQosNull:
      begin
        Frame[0] := $48;
        Frame[1] := $01;
        PutAddress(Frame, 4, Device^.Bssid);
        PutAddress(Frame, 10, Device^.Address);
        PutAddress(Frame, 16, Device^.Bssid);
        Result := NullBytes;
        if (Kind = RsvdQosNull) and Device^.Aggregation.PeerQos then
        begin
          Frame[0] := $C8;
          Frame[24] := 7;
          Frame[25] := 0;
          Result := QosNullBytes;
        end;
      end;
    RsvdLpsPgDpk:
      { rtw_lps_pg_dpk_get: no DPK on the 8821C, all zero. }
      Result := LpsPgDpkBytes;
    RsvdLpsPgInfo:
      Result := LpsPgInfoBytes;
  else
    Result := DummyBytes;
  end;
end;

{ rtw_lps_pg_info_get: tx_bu_page_count, the macid, the security CAM
  entries in use (rtw_sec_cam_pg_backup, at most 8), no patterns. }
procedure BuildPgInfo(Device: PAcDevice; Block: PByte);
var
  Entry, Count: Integer;
begin
  Block[0] := Device^.MacId;
  Count := 0;
  for Entry := 0 to 31 do
    if (Count < MaximumPgCamBackup) and ((Device^.SecurityCamUsed and (LongWord(1) shl Entry)) <> 0) then
    begin
      Block[8 + Count] := Entry;
      Inc(Count);
    end;
  Block[4] := Count;
  Block[5] := ChipReservedDriverPages;
end;

{ rtw_tx_rsvd_page_pkt_info_update: the lowest rate of the band
  (ignore_rate), MGMT queue select, the PS-Poll's NAV from its header,
  hardware sequence numbers for the others, the BT null mark. }
procedure FillDescriptor(Device: PAcDevice; Kind: Byte; Descriptor, Frame: PByte; Length: Integer);
var
  Info: TTransmitInfo;
begin
  FillChar(Info, SizeOf(Info), 0);
  Info.QueueSelect := TxDescQselMgmt;
  if Device^.Band = 0 then
  begin
    Info.RateId := RtwRateidB20m;
    Info.Rate := DescRate1m;
  end
  else
  begin
    Info.RateId := RtwRateidG;
    Info.Rate := DescRate6m;
  end;
  Info.UseRate := True;
  Info.DisableRateFallback := True;
  { is_multicast_ether_addr(hdr->addr1), on the PG blocks' bytes too. }
  Info.Broadcast := (Frame[4] and 1) <> 0;
  Info.PacketSize := Length;
  Info.Offset := DescriptorBytes;
  Info.LastSegment := True;
  if Kind = RsvdPsPoll then
    Info.NavUseHeader := True
  else
  begin
    Info.DisableQueueSelectSequence := True;
    Info.HardwareSequence := True;
    Info.HardwareSequenceSelect := 0;
  end;
  Info.BluetoothNull := Kind = RsvdQosNull;
  FillTransmitDescriptor(Descriptor, Info);
end;

function DownloadStationReservedPages(Device: PAcDevice): Boolean;
var
  Buffer, Packet: PByte;
  Lengths: array[0..StationReservedPackets - 1] of Integer;
  Bodies: array[0..StationReservedPackets - 1] of Integer;
  Layout: TReservedPageLayout;
  Command: TH2cCommand;
  Index: Integer;
  Dummy: Byte;
begin
  Result := False;
  Buffer := AllocateZeroedKernelMemory(BufferBytes * 2);
  if Buffer = nil then
    Exit;
  Packet := Buffer + BufferBytes;
  { The lengths as they go into the buffer: the dummy has no
    descriptor, the others theirs in front. }
  for Index := 0 to StationReservedPackets - 1 do
  begin
    Bodies[Index] := BuildFrame(Device, StationReservedTypes[Index], Packet);
    if Index = 0 then
      Lengths[Index] := Bodies[Index]
    else
      Lengths[Index] := Bodies[Index] + DescriptorBytes;
  end;
  if not LayoutReservedPages(Lengths, ChipReservedDriverPages, Layout) then
  begin
    SayLine(Device, 'rsvd page over size');
    FreeKernelMemory(Buffer);
    Exit;
  end;
  for Index := 1 to StationReservedPackets - 1 do
  begin
    FillChar(Packet^, BufferBytes, 0);
    BuildFrame(Device, StationReservedTypes[Index], Packet + DescriptorBytes);
    if StationReservedTypes[Index] = RsvdLpsPgInfo then
      BuildPgInfo(Device, Packet + DescriptorBytes);
    FillDescriptor(Device, StationReservedTypes[Index], Packet, Packet + DescriptorBytes, Bodies[Index]);
    Move(Packet^, Buffer[Layout.Offsets[Index]], Lengths[Index]);
  end;
  Result := WriteReservedPageData(Device, Device^.ReservedDriverAddress, Buffer, Layout.Size);
  { rtw_download_beacon: the first packet alone, for its descriptor. }
  Dummy := 0;
  if Result then
    Result := WriteReservedPageData(Device, Device^.ReservedDriverAddress, @Dummy, DummyBytes);
  FreeKernelMemory(Buffer);
  if not Result then
  begin
    SayLine(Device, 'failed to download drv rsvd page');
    Exit;
  end;
  { rtw_get_rsvd_page_location: no probe response for a station. }
  BuildReservedPageCommand(Command, 0, Layout.Pages[1], Layout.Pages[3], Layout.Pages[2]);
  SendCommand(Device, Command);
end;

end.
