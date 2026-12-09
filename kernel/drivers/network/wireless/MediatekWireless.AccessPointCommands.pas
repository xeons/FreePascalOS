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

  Translated in part from Linux's mt76 driver
  (drivers/net/wireless/mediatek/mt76), licensed BSD-3-Clause-Clear:

  The Clear BSD License

  Copyright (c) 2020-2025 MediaTek Inc.
  All rights reserved.

  Redistribution and use in source and binary forms, with or without
  modification, are permitted (subject to the limitations in the
  disclaimer below) provided that the following conditions are met:

   * Redistributions of source code must retain the above copyright
     notice, this list of conditions and the following disclaimer.

   * Redistributions in binary form must reproduce the above copyright
     notice, this list of conditions and the following disclaimer in the
     documentation and/or other materials provided with the distribution.

   * Neither the name of MediaTek Inc. nor the names of its contributors
     may be used to endorse or promote products derived from this
     software without specific prior written permission.

  NO EXPRESS OR IMPLIED LICENSES TO ANY PARTY'S PATENT RIGHTS ARE GRANTED
  BY THIS LICENSE. THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND
  CONTRIBUTORS "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING,
  BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND
  FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE
  COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT,
  INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT
  NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF
  USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON
  ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
  (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF
  THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
}

{
  The access point's commands on the MT7921 family that the station
  does not use: the beacon offload (mt7921/mcu.c
  mt7921_mcu_uni_add_beacon_offload: UNI_BSS_INFO_BCN_CONTENT with the
  beacon behind its TXD, the TIM's position) and the reading of a
  client's capabilities from its association request.

  Pure: the host test checks them against mt76's layouts.
}
unit MediatekWireless.AccessPointCommands;

{$mode objfpc}
{$pointermath on}

interface

uses
  MediatekWireless.MacDescriptors,
  MediatekWireless.Commands;

const
  BeaconContentBytes = 2 + 2 + 2 + 2 + 2 + 1 + 1 + 2 + 512;
  BeaconRequestBytes = 4 + BeaconContentBytes;
  MaximumOffloadedBeacon = 512 - TxdBytes;

{ The beacon offload request; 0 when the beacon is too long. Txd: the
  beacon's descriptor (Description.Beacon set). }
function BuildBeaconOffload(Buffer: PByte; BssIndex: Byte; Enable: Boolean; Beacon: PByte; Length: Integer;
  TimOffset: Integer; const Description: TTransmitDescription): Integer;
{ A client's HT, VHT and HE capabilities from its association request's
  elements into its station record (what both sides do). }
procedure ReadClientCapabilities(Elements: PByte; Length: Integer; const OwnHtMcs: array of Byte;
  var Station: TStationRecordParameters);

implementation

uses
  IntelWireless.Bytes,
  MediatekWireless.Messages,
  MediatekWireless.HighEfficiency;

const
  UniBssInfoBeaconContent = 7;

function BuildBeaconOffload(Buffer: PByte; BssIndex: Byte; Enable: Boolean; Beacon: PByte; Length: Integer;
  TimOffset: Integer; const Description: TTransmitDescription): Integer;
var
  Tlv: PByte;
  Descriptor: array[0..TxdBytes + TxpBytes - 1] of Byte;
begin
  Result := 0;
  if (Length <= 0) or (Length > MaximumOffloadedBeacon) then
    Exit;
  FillChar(Buffer^, BeaconRequestBytes, 0);
  Buffer[0] := BssIndex;
  Tlv := Buffer + 4;
  PutWord(Tlv, 0, UniBssInfoBeaconContent);
  PutWord(Tlv, 2, BeaconContentBytes);
  if TimOffset > 0 then
    PutWord(Tlv, 4, TxdBytes + TimOffset);
  Tlv[10] := Ord(Enable);
  Tlv[11] := 0;
  PutWord(Tlv, 12, TxdBytes + Length);
  WriteTransmitDescriptor(@Descriptor[0], Beacon, Length, Description, 0, 0);
  Move(Descriptor[0], Tlv[14], TxdBytes);
  Move(Beacon^, Tlv[14 + TxdBytes], Length);
  Result := BeaconRequestBytes;
end;

function FindElement(Elements: PByte; Length: Integer; Id: Byte; out Body: PByte; out BodyLength: Integer): Boolean;
var
  Offset: Integer;
begin
  Offset := 0;
  if Elements <> nil then
    while Offset + 2 <= Length do
    begin
      if Offset + 2 + Elements[Offset + 1] > Length then
        Break;
      if Elements[Offset] = Id then
      begin
        Body := Elements + Offset + 2;
        BodyLength := Elements[Offset + 1];
        Exit(True);
      end;
      Inc(Offset, 2 + Elements[Offset + 1]);
    end;
  Body := nil;
  BodyLength := 0;
  Result := False;
end;

procedure ReadClientCapabilities(Elements: PByte; Length: Integer; const OwnHtMcs: array of Byte;
  var Station: TStationRecordParameters);
var
  Body: PByte;
  BodyLength, Index: Integer;
  Peer: THeCapabilities;
begin
  if Station.UseHt and FindElement(Elements, Length, 45, Body, BodyLength) and (BodyLength >= 26) then
  begin
    Station.HtCapability := GetWord(Body, 0);
    Station.HtAmpduParameters := Body[2];
    for Index := 0 to 9 do
      if Index <= High(OwnHtMcs) then
        Station.HtMcs[Index] := Body[3 + Index] and OwnHtMcs[Index];
  end
  else
    Station.UseHt := False;
  if Station.UseHt and Station.UseVht and FindElement(Elements, Length, 191, Body, BodyLength) and
    (BodyLength >= 12) then
  begin
    Station.VhtCapability := GetLong(Body, 0);
    Station.VhtRxMcsMap := GetWord(Body, 4);
    Station.VhtTxMcsMap := GetWord(Body, 8);
    if (Station.VhtRxMcsMap and $000C) <> $000C then
      Station.ReceiveStreams := 2;
  end
  else
    Station.UseVht := False;
  if Station.UseHe and FindExtensionElement(Elements, Length, ExtensionHeCapabilities, Body, BodyLength) and
    ParseHeCapabilities(Body, BodyLength, Peer) then
    Station.He := Peer
  else
    Station.UseHe := False;
end;

end.
