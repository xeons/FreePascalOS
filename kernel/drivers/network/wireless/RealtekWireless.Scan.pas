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

  Translated in part from Linux's rtw89 driver
  (drivers/net/wireless/realtek/rtw89), dual licensed GPL-2.0 OR
  BSD-3-Clause, used here under its BSD licence:

  Copyright (c) 2019-2025 Realtek Corporation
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
  Scans run by the firmware (rtw89's hw_scan for the AX chips): the
  probe requests given to the firmware as offloaded packets, one per
  band and SSID (rtw89_hw_scan_update_probe_req, packet offload), the
  channel list in batches of 69 (rtw89_hw_scan_prep_chan_list_ax,
  rtw89_hw_scan_add_chan_ax, H2C_FUNC_ADD_SCANOFLD_CH), the scan started
  (H2C_FUNC_SCANOFLD) with the RX filter opened to every beacon and
  probe response; the firmware's reports (rtw89_mac_c2h_scanofld_rsp)
  say which channel it is on - the frequency received frames are
  reported at - and when a batch ends: the next batch, or the end, after
  which the operating channel is tuned again (rtw89_hw_scan_complete).
}
unit RealtekWireless.Scan;

{$mode objfpc}
{$pointermath on}

interface

uses
  Wireless.Adapters,
  RealtekWireless.Device,
  RealtekWireless.CommandLayouts;

{ Starts a scan (passive level, the wireless lock held). }
function StartFirmwareScan(Device: PRealtekDevice; const Request: TWirelessScanRequest): Boolean;
{ A scan offload report (C2H; dispatch level): True when the batch ended
  and the worker is to call ContinueFirmwareScan. }
function HandleScanReport(Device: PRealtekDevice; Payload: PByte; Length: Integer): Boolean;
{ After a batch ended (passive level): True while the scan goes on;
  False when it is over (the channel tuned back, packets deleted). }
function ContinueFirmwareScan(Device: PRealtekDevice): Boolean;
{ Stops a running scan (passive level). }
procedure StopFirmwareScan(Device: PRealtekDevice);
{ The frequency (MHz) the firmware is scanning now, 0 if none. }
function CurrentScanFrequency(Device: PRealtekDevice): LongWord;

implementation

uses
  Memory.KernelHeap,
  IntelWireless.Bytes,
  RealtekWireless.Descriptors,
  RealtekWireless.Models,
  RealtekWireless.ChannelPlan,
  RealtekWireless.Commands,
  RealtekWireless.Channel,
  RealtekWireless.MacInit,
  RealtekWireless.Station,
  Debug.Output;

const
  ChannelTime = 45;
  DfsChannelTime = 105;
  DwellTime = 20;
  NotifyAll = $1F;
  PacketOffloadAdd = 0;
  PacketOffloadDelete = 1;
  MaximumOffloadedPackets = 16;

type
  TRealtekScan = record
    Channels: array[0..MaximumScanChannels + 8] of TScanChannel;
    ChannelCount: Integer;
    NextChannel: Integer;
    Packets: array[0..MaximumOffloadedPackets - 1] of Byte;
    PacketCount: Integer;
    Running: Boolean;
    Aborted: Boolean;
    CurrentFrequency: LongWord;
    Connected: Boolean;
  end;
  PRealtekScan = ^TRealtekScan;

function ScanOf(Device: PRealtekDevice): PRealtekScan;
begin
  if Device^.ScanState = nil then
    Device^.ScanState := AllocateZeroedKernelMemory(SizeOf(TRealtekScan));
  Result := PRealtekScan(Device^.ScanState);
end;

const
  Rates2Ghz: array[0..11] of Byte = ($02, $04, $0B, $16, $0C, $12, $18, $24, $30, $48, $60, $6C);

{ ieee80211_probereq_get and the band's rates, then the layer's elements. }
function BuildProbeRequest(Device: PRealtekDevice; Buffer: PByte; Band: Byte; const Request: TWirelessScanRequest;
  SsidIndex: Integer): Integer;
var
  Position, Index, Length, First: Integer;
begin
  FillChar(Buffer^, 24, 0);
  Buffer[0] := $40;
  for Index := 0 to 5 do
  begin
    Buffer[4 + Index] := $FF;
    Buffer[10 + Index] := Device^.Address[Index];
    Buffer[16 + Index] := $FF;
  end;
  Position := 24;
  Buffer[Position] := 0;
  if SsidIndex >= 0 then
    Length := Request.SsidLengths[SsidIndex]
  else
    Length := 0;
  Buffer[Position + 1] := Length;
  for Index := 0 to Length - 1 do
    Buffer[Position + 2 + Index] := Byte(Request.Ssids[SsidIndex, Index]);
  Inc(Position, 2 + Length);
  if Band = RealtekBand2Ghz then
  begin
    { Supported rates (1-11, 6-18 basic... as mac80211 splits: eight
      rates, then the extended ones). }
    Buffer[Position] := 1;
    Buffer[Position + 1] := 8;
    for Index := 0 to 7 do
      Buffer[Position + 2 + Index] := Rates2Ghz[Index];
    Inc(Position, 10);
    Buffer[Position] := 50;
    Buffer[Position + 1] := 4;
    for Index := 0 to 3 do
      Buffer[Position + 2 + Index] := Rates2Ghz[8 + Index];
    Inc(Position, 6);
  end
  else
  begin
    First := 4;
    Buffer[Position] := 1;
    Buffer[Position + 1] := 8;
    for Index := 0 to 7 do
      Buffer[Position + 2 + Index] := Rates2Ghz[First + Index];
    Inc(Position, 10);
  end;
  if Request.ProbeElementsLength > 0 then
  begin
    Move(Request.ProbeElements[0], Buffer[Position], Request.ProbeElementsLength);
    Inc(Position, Request.ProbeElementsLength);
  end;
  Result := Position;
end;

function OffloadPacket(Device: PRealtekDevice; Id: Byte; Frame: PByte; Length: Integer): Boolean;
var
  Buffer: PByte;
begin
  Buffer := AllocateKernelMemory(Length + 4);
  if Buffer = nil then
    Exit(False);
  PutLong(Buffer, 0, PacketOffloadWord(Id, PacketOffloadAdd, Length));
  Move(Frame^, Buffer[4], Length);
  Result := SendH2c(Device, CategoryMac, ClassFirmwareOffload, FunctionPacketOffload, Buffer, Length + 4, True);
  FreeKernelMemory(Buffer);
end;

procedure DeletePackets(Device: PRealtekDevice; Scan: PRealtekScan);
var
  Index: Integer;
  Word0: LongWord;
begin
  for Index := 0 to Scan^.PacketCount - 1 do
  begin
    Word0 := PacketOffloadWord(Scan^.Packets[Index], PacketOffloadDelete, 0);
    SendH2c(Device, CategoryMac, ClassFirmwareOffload, FunctionPacketOffload, @Word0, 4, True);
  end;
  Scan^.PacketCount := 0;
end;

function SendBatch(Device: PRealtekDevice; Scan: PRealtekScan): Boolean;
var
  Buffer: PByte;
  Count, Length: Integer;
  Offload: TScanOffload;
  Words: array[0..6] of LongWord;
begin
  Result := False;
  Count := Scan^.ChannelCount - Scan^.NextChannel;
  if Count > ScanChannelsPerCommand then
    Count := ScanChannelsPerCommand;
  Buffer := AllocateKernelMemory(4 + Count * ScanChannelBytes);
  if Buffer = nil then
    Exit;
  Length := FillScanChannels(Buffer, Scan^.Channels, Scan^.NextChannel, Count);
  Result := SendH2c(Device, CategoryMac, ClassFirmwareOffload, FunctionAddScanChannels, Buffer, Length, True);
  FreeKernelMemory(Buffer);
  if not Result then
  begin
    SayLine(Device, 'scan: the firmware did not take the channel list');
    Exit;
  end;
  Inc(Scan^.NextChannel, Count);
  FillChar(Offload, SizeOf(Offload), 0);
  Offload.MacId := Device^.MacId;
  Offload.Port := Device^.Port;
  Offload.Enable := True;
  Offload.TargetChannelMode := Scan^.Connected;
  Offload.TargetBand := Device^.Channel.Band;
  Offload.TargetWidth := Device^.Channel.Width;
  Offload.TargetPrimary := Device^.Channel.PrimaryChannel;
  Offload.TargetCenter := Device^.Channel.Channel;
  FillScanOffload(@Words[0], Offload);
  Result := SendH2c(Device, CategoryMac, ClassFirmwareOffload, FunctionScanOffload, @Words[0], ScanOffloadBytes, True);
  if not Result then
    SayLine(Device, 'scan: the firmware did not start the scan');
end;

procedure AddOperatingChannel(Device: PRealtekDevice; Scan: PRealtekScan);
begin
  if Scan^.ChannelCount > High(Scan^.Channels) then
    Exit;
  FillChar(Scan^.Channels[Scan^.ChannelCount], SizeOf(TScanChannel), 0);
  with Scan^.Channels[Scan^.ChannelCount] do
  begin
    Period := ChannelTime;
    Center := Device^.Channel.Channel;
    Primary := Device^.Channel.PrimaryChannel;
    Band := Device^.Channel.Band;
    Width := Device^.Channel.Width;
    NotifyAction := NotifyAll;
    TransmitNull := True;
    FillChar(ProbeIds, SizeOf(ProbeIds), NoProbePacket);
  end;
  Inc(Scan^.ChannelCount);
end;

function StartFirmwareScan(Device: PRealtekDevice; const Request: TWirelessScanRequest): Boolean;
var
  Scan: PRealtekScan;
  Frame: array[0..511] of Byte;
  BandPackets: array[0..2, 0..MaximumScanSsids] of Byte;
  BandPacketCount: array[0..2] of Integer;
  Band, Number, Ssids, Index, Length, Probe, OffChannelTime: Integer;
  Channel, ChannelBand: Byte;
begin
  Result := False;
  Scan := ScanOf(Device);
  if (Scan = nil) or Scan^.Running then
    Exit;
  Scan^.Aborted := False;
  Scan^.Connected := Request.Associated and (Device^.NetType = NetTypeInfrastructure);
  DeletePackets(Device, Scan);
  { The probe requests: per band, one per SSID (the wildcard when none). }
  Ssids := Request.SsidCount;
  if Ssids > MaximumScanSsids then
    Ssids := MaximumScanSsids;
  for Band := 0 to 2 do
  begin
    BandPacketCount[Band] := 0;
    if Band = RealtekBand6Ghz then
      Continue;
    for Number := 0 to Ssids do
    begin
      if (Number = Ssids) and (Ssids > 0) then
        Break;
      if Scan^.PacketCount >= MaximumOffloadedPackets then
        Break;
      if Ssids = 0 then
        Length := BuildProbeRequest(Device, @Frame[0], Band, Request, -1)
      else
        Length := BuildProbeRequest(Device, @Frame[0], Band, Request, Number);
      Probe := Scan^.PacketCount + 1;
      if not OffloadPacket(Device, Probe, @Frame[0], Length) then
      begin
        SayLine(Device, 'scan: the firmware did not take a probe request');
        DeletePackets(Device, Scan);
        Exit;
      end;
      Scan^.Packets[Scan^.PacketCount] := Probe;
      Inc(Scan^.PacketCount);
      BandPackets[Band, BandPacketCount[Band]] := Probe;
      Inc(BandPacketCount[Band]);
    end;
  end;
  { The channel list (rtw89_hw_scan_prep_chan_list_ax). }
  Scan^.ChannelCount := 0;
  Scan^.NextChannel := 0;
  OffChannelTime := 0;
  for Index := 0 to Request.ChannelCount - 1 do
  begin
    if not RealtekChannelOf(Request.Frequencies[Index], Channel, ChannelBand) then
      Continue;
    if ChannelBand = RealtekBand6Ghz then
      Continue;
    if Scan^.Connected and (OffChannelTime + ChannelTime > 100) then
    begin
      AddOperatingChannel(Device, Scan);
      OffChannelTime := 0;
    end;
    if Scan^.ChannelCount > High(Scan^.Channels) then
      Break;
    FillChar(Scan^.Channels[Scan^.ChannelCount], SizeOf(TScanChannel), 0);
    with Scan^.Channels[Scan^.ChannelCount] do
    begin
      Period := ChannelTime;
      if Request.Passive[Index] and (Request.PassiveDwell <> 0) then
        Period := Request.PassiveDwell
      else if (not Request.Passive[Index]) and (Request.ActiveDwell <> 0) then
        Period := Request.ActiveDwell;
      Center := Channel;
      Primary := Channel;
      Band := ChannelBand;
      NotifyAction := NotifyAll;
      Transmit := True;
      PauseData := True;
      FillChar(ProbeIds, SizeOf(ProbeIds), NoProbePacket);
      ProbeCount := BandPacketCount[ChannelBand];
      for Number := 0 to ProbeCount - 1 do
        ProbeIds[Number] := BandPackets[ChannelBand, Number];
      if Request.Passive[Index] then
      begin
        Dfs := True;
        if Period < DfsChannelTime then
          Period := DfsChannelTime;
        Dwell := DwellTime;
      end;
      Inc(OffChannelTime, Period);
    end;
    Inc(Scan^.ChannelCount);
  end;
  if Scan^.ChannelCount = 0 then
  begin
    DeletePackets(Device, Scan);
    Exit;
  end;
  Device^.Scanning := True;
  SetReceiveFilter(Device, True);
  Scan^.Running := True;
  Scan^.CurrentFrequency := 0;
  Result := SendBatch(Device, Scan);
  if not Result then
  begin
    Scan^.Running := False;
    Device^.Scanning := False;
    SetReceiveFilter(Device, False);
    DeletePackets(Device, Scan);
  end;
end;

function HandleScanReport(Device: PRealtekDevice; Payload: PByte; Length: Integer): Boolean;
var
  Scan: PRealtekScan;
  Word2, Word5: LongWord;
  Reason, Channel, Band: Byte;
begin
  Result := False;
  Scan := PRealtekScan(Device^.ScanState);
  if (Scan = nil) or not Scan^.Running or (Length < 16) then
    Exit;
  { rtw89_c2h_scanofld after the C2H header: w2 primary channel 7:0,
    reason 19:16, status 23:20, period 31:24; w5 band 25:24. }
  Word2 := GetLong(Payload, 0);
  Word5 := GetLong(Payload, 12);
  Channel := Word2 and $FF;
  Reason := (Word2 shr 16) and $F;
  if Channel > 14 then
    Band := RealtekBand5Ghz
  else
    Band := RealtekBand2Ghz;
  if Device^.Model^.Chip = ChipRtl8852c then
    Band := (Word5 shr 24) and 3;
  case Reason of
    ScanNotifyEnterChannel, ScanNotifyEnterOperating:
      case Band of
        RealtekBand2Ghz:
          if Channel = 14 then
            Scan^.CurrentFrequency := 2484
          else
            Scan^.CurrentFrequency := 2407 + LongWord(Channel) * 5;
        RealtekBand5Ghz: Scan^.CurrentFrequency := 5000 + LongWord(Channel) * 5;
      else
        Scan^.CurrentFrequency := 5950 + LongWord(Channel) * 5;
      end;
    ScanNotifyLeaveChannel, ScanNotifyLeaveOperating:
      ;
    ScanNotifyEnd:
      Result := not Scan^.Aborted;
  end;
end;

procedure FinishScan(Device: PRealtekDevice; Scan: PRealtekScan);
begin
  Scan^.Running := False;
  Scan^.CurrentFrequency := 0;
  Device^.Scanning := False;
  SetReceiveFilter(Device, False);
  DeletePackets(Device, Scan);
  { rtw89_hw_scan_complete: the operating channel again. }
  if Device^.Channel.Valid then
    SetRealtekChannel(Device, Device^.Channel);
  if Device^.NetType = NetTypeInfrastructure then
    UpdatePort(Device);
end;

function ContinueFirmwareScan(Device: PRealtekDevice): Boolean;
var
  Scan: PRealtekScan;
begin
  Result := False;
  Scan := PRealtekScan(Device^.ScanState);
  if (Scan = nil) or not Scan^.Running then
    Exit;
  if (not Scan^.Aborted) and (Scan^.NextChannel < Scan^.ChannelCount) then
  begin
    Result := SendBatch(Device, Scan);
    if Result then
      Exit;
  end;
  FinishScan(Device, Scan);
end;

procedure StopFirmwareScan(Device: PRealtekDevice);
var
  Scan: PRealtekScan;
  Offload: TScanOffload;
  Words: array[0..6] of LongWord;
begin
  Scan := PRealtekScan(Device^.ScanState);
  if (Scan = nil) or not Scan^.Running then
    Exit;
  Scan^.Aborted := True;
  FillChar(Offload, SizeOf(Offload), 0);
  Offload.MacId := Device^.MacId;
  Offload.Port := Device^.Port;
  Offload.Enable := False;
  FillScanOffload(@Words[0], Offload);
  SendH2c(Device, CategoryMac, ClassFirmwareOffload, FunctionScanOffload, @Words[0], ScanOffloadBytes, True);
  FinishScan(Device, Scan);
end;

function CurrentScanFrequency(Device: PRealtekDevice): LongWord;
begin
  Result := 0;
  if (Device^.ScanState <> nil) and PRealtekScan(Device^.ScanState)^.Running then
    Result := PRealtekScan(Device^.ScanState)^.CurrentFrequency;
end;

end.
