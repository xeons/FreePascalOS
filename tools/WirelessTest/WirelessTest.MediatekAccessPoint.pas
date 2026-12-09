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
  The MediaTek driver as an access point: the beacon offload against
  mt7921_mcu_uni_add_beacon_offload's layout (the beacon's TXD on the
  beacon queue, the TIM's position, the length), and a client's
  capabilities read from its association request.
}
unit WirelessTest.MediatekAccessPoint;

{$mode objfpc}{$H+}
{$pointermath on}

interface

procedure TestMediatekAccessPoint;

implementation

uses
  SysUtils,
  TestChecks,
  MediatekWireless.Messages,
  MediatekWireless.Commands,
  MediatekWireless.MacDescriptors,
  MediatekWireless.AccessPointCommands;

{$i WirelessTest.MediatekLayouts.inc}

var
  Buffer: array[0..1023] of Byte;

procedure TestBeacon;
var
  Beacon: array[0..99] of Byte;
  Description: TTransmitDescription;
  Length, Index, Pkt: Integer;
  Txd0: LongWord;
begin
  for Index := 0 to High(Beacon) do
    Beacon[Index] := Index;
  Beacon[0] := $80;
  Beacon[1] := 0;
  for Index := 4 to 9 do
    Beacon[Index] := $FF;
  FillChar(Description, SizeOf(Description), 0);
  Description.Beacon := True;
  Description.AntennaMask := 3;
  FillChar(Buffer, SizeOf(Buffer), 0);
  Length := BuildBeaconOffload(@Buffer[0], 0, True, @Beacon[0], SizeOf(Beacon), 60, Description);
  Check(Length = MtkSize_mt7921_mcu_uni_add_beacon_offload_req, 'the beacon offload request''s length');
  Check((GetWord(@Buffer[0], MtkAt_mt7921_mcu_uni_add_beacon_offload_req_beacon_tlv) = 7) and
    (GetWord(@Buffer[0], MtkAt_mt7921_mcu_uni_add_beacon_offload_req_beacon_tlv + 2) =
    MtkSize_mt7921_mcu_uni_add_beacon_offload_req - 4), 'UNI_BSS_INFO_BCN_CONTENT');
  Check(GetWord(@Buffer[0], MtkAt_mt7921_mcu_uni_add_beacon_offload_req_beacon_tlv_tim_ie_pos) = TxdBytes + 60,
    'the TIM''s position counts the TXD');
  Check((Buffer[MtkAt_mt7921_mcu_uni_add_beacon_offload_req_beacon_tlv_enable] = 1) and
    (Buffer[MtkAt_mt7921_mcu_uni_add_beacon_offload_req_beacon_tlv_type] = 0) and
    (GetWord(@Buffer[0], MtkAt_mt7921_mcu_uni_add_beacon_offload_req_beacon_tlv_pkt_len) = TxdBytes + 100),
    'enabled, the legacy format (TXD and frame), its length');
  Pkt := MtkAt_mt7921_mcu_uni_add_beacon_offload_req_beacon_tlv_pkt;
  Txd0 := GetLong(@Buffer[0], Pkt);
  Check(((Txd0 shr 25) = $12) and (((Txd0 shr 23) and 3) = 3) and ((Txd0 and $FFFF) = TxdBytes + 100),
    'the beacon''s TXD: MT_LMAC_BCN0, MT_TX_TYPE_FW, its bytes');
  Check(((GetLong(@Buffer[0], Pkt + 12) shr 11) and $1F) = $1F, 'a beacon''s remaining transmit count');
  Check(CompareMem(@Buffer[Pkt + TxdBytes], @Beacon[0], SizeOf(Beacon)), 'the beacon follows its TXD');
  Check(BuildBeaconOffload(@Buffer[0], 0, True, @Buffer[0], MaximumOffloadedBeacon + 1, 0, Description) = 0,
    'a beacon too long for the offload is refused');
end;

procedure TestClient;
const
  { HT capabilities (LDPC, 40 MHz; MCS 0-15), VHT (MCS maps for 2
    streams), HE (an extension element). }
  Elements: array[0..67] of Byte = (45, 26, $63, $00, $17, $FF, $FF, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0,
    191, 12, $B2, $01, $80, $03, $FA, $FF, 0, 0, $FA, $FF, 0, 0,
    255, 22, 35, $01, 0, 0, 0, 0, 0, $04, $20, 0, 0, 0, 0, 0, 0, 0, 0, 0, $FA, $FF, $FA, $FF, 0, 0);
var
  Station: TStationRecordParameters;
  Own: array[0..9] of Byte;
begin
  FillChar(Station, SizeOf(Station), 0);
  FillChar(Own, SizeOf(Own), 0);
  Own[0] := $FF;
  Station.UseHt := True;
  Station.UseVht := True;
  Station.UseHe := True;
  Station.ReceiveStreams := 1;
  ReadClientCapabilities(@Elements[0], SizeOf(Elements), Own, Station);
  Check(Station.UseHt and (Station.HtCapability = $0063) and (Station.HtAmpduParameters = $17) and
    (Station.HtMcs[0] = $FF) and (Station.HtMcs[1] = 0), 'the client''s HT capabilities, MCS limited by ours');
  Check(Station.UseVht and (Station.VhtCapability = $038001B2) and (Station.VhtRxMcsMap = $FFFA) and
    (Station.ReceiveStreams = 2), 'its VHT capabilities and streams');
  Check(Station.UseHe and (Station.He.PhyCapabilities[0] = $04) and (Station.He.ReceiveMcs80 = $FFFA),
    'its HE capabilities');
  FillChar(Station, SizeOf(Station), 0);
  Station.UseHt := True;
  Station.UseVht := True;
  ReadClientCapabilities(@Elements[0], 28, Own, Station);
  Check(Station.UseHt and not Station.UseVht, 'no VHT element: no VHT');
end;

procedure TestMediatekAccessPoint;
begin
  TestBeacon;
  TestClient;
end;

end.
