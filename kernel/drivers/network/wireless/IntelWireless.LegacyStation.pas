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

  Translated in part from Linux's iwlwifi driver
  (drivers/net/wireless/intel/iwlwifi), dual licensed GPL-2.0 OR
  BSD-3-Clause, used here under its BSD licence:

  Copyright (C) 2005-2014, 2018-2025 Intel Corporation
  Copyright (C) 2013-2015 Intel Mobile Communications GmbH
  Copyright (C) 2016-2017 Intel Deutschland GmbH
  All rights reserved.

  Redistribution and use in source and binary forms, with or without
  modification, are permitted provided that the following conditions
  are met:

   * Redistributions of source code must retain the above copyright
     notice, this list of conditions and the following disclaimer.
   * Redistributions in binary form must reproduce the above copyright
     notice, this list of conditions and the following disclaimer in
     the documentation and/or other materials provided with the
     distribution.
   * Neither the name Intel Corporation nor the names of its
     contributors may be used to endorse or promote products derived
     from this software without specific prior written permission.

  THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
  "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
  LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
  A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
  OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
  SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
  LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
  DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
  THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
  (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
  OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
}

{
  The station with firmware before the MLD interface (API 59-74), as
  iwlwifi's mvm drives it then: a MAC context (MAC_CONTEXT_CMD) bound to
  the PHY context (BINDING_CONTEXT_CMD), the access point's station
  (ADD_STA: added unassociated, modified with the association id, the
  channel width, MIMO and A-MPDU limits), the queues by SCD_QUEUE_CFG,
  keys by ADD_STA_KEY into the firmware's key slots; leaving removes the
  station, the binding, the MAC and the PHY context. The rest (session
  protection, rate scaling, power, scans) is shared with the MLD path in
  IntelWireless.Operation.

  Not done on this path: HE (the HE station context, STA_HE_CTXT_CMD) -
  associations use VHT at most; the IGTK in the firmware (MGMT_MCAST_KEY)
  - the 802.11 layer checks BIP itself.
}
unit IntelWireless.LegacyStation;

{$mode objfpc}
{$pointermath on}

interface

uses
  Wireless.Adapters,
  IntelWireless.ReceiveChecks,
  IntelWireless.Operation;

function LegacyJoin(Device: PIntelDevice; const Join: TWirelessJoin): Boolean;
function LegacyAssociated(Device: PIntelDevice; const Association: TWirelessAssociation): Boolean;
procedure LegacyLeave(Device: PIntelDevice);
function LegacySetKey(Device: PIntelDevice; const Key: TWirelessKey): Boolean;

implementation

uses
  Wireless.Definitions,
  IntelWireless.Bytes,
  IntelWireless.FirmwareFile,
  IntelWireless.Commands,
  IntelWireless.LegacyCommands,
  IntelWireless.Transport,
  Debug.Output;

procedure Say(Device: PIntelDevice; Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('iwlwifi');
  DebugWriteHex(Device^.Transport.Pci^.Bus, 2);
  DebugWrite(':');
  DebugWriteHex(Device^.Transport.Pci^.Device, 2);
  DebugWrite('.');
  DebugWriteDecimal(Device^.Transport.Pci^.FunctionNumber);
  DebugWrite(': ');
  DebugWrite(Text);
end;

procedure SayEnd;
begin
  DebugWriteLine('');
  DebugEndMessage;
end;

{ ADD_STA and ADD_STA_KEY answer with a status (ADD_STA_SUCCESS 1). }
function SendWithStatus(Device: PIntelDevice; Command: Byte; const Buffer: TCommandBuffer; Length: Integer;
  Name: PChar): Boolean;
var
  Status: LongWord;
begin
  Result := SendCommandBuffer(Device, GroupLong, Command, Buffer, Length);
  if not Result then
    Exit;
  Status := AddStationSuccess;
  if Device^.Transport.ResponseLength >= 4 then
    Status := GetLong(@Device^.Transport.Response[0], 0);
  Result := (Status and AddStationStatusMask) = AddStationSuccess;
  if not Result then
  begin
    Say(Device, Name);
    DebugWrite(' was refused, status 0x');
    DebugWriteHex(Status, 8);
    SayEnd;
  end;
end;

procedure FillMac(Device: PIntelDevice; out Mac: TLegacyMacParameters; Action: LongWord);
begin
  FillChar(Mac, SizeOf(Mac), 0);
  Mac.Action := Action;
  Mac.MacId := OurMacId;
  Move(Device^.Address[0], Mac.Address[0], 6);
  Move(Device^.Bssid[0], Mac.Bssid[0], 6);
  Mac.HasBssid := True;
  if Device^.Band = Band24Gigahertz then
    Mac.CckRates := $0F;
  Mac.OfdmRates := $15;
  Mac.ShortSlot := True;
end;

procedure FillStation(Device: PIntelDevice; out Station: TLegacyStationParameters; Modify: Boolean);
begin
  FillChar(Station, SizeOf(Station), 0);
  Station.Modify := Modify;
  Station.StationId := AccessPointStationId;
  Station.MacId := OurMacId;
  Move(Device^.Bssid[0], Station.Address[0], 6);
  Station.Streams := 1;
end;

function LegacyJoin(Device: PIntelDevice; const Join: TWirelessJoin): Boolean;
var
  Buffer: TCommandBuffer;
  Mac: TLegacyMacParameters;
  Station: TLegacyStationParameters;
  Action: LongWord;
begin
  Result := False;
  if Device^.PhyAdded then
    Action := ActionModify
  else
    Action := ActionAdd;
  if not SendPhyContext(Device, Action, Join.Frequency, 20, 0) then
    Exit;
  Device^.PhyAdded := True;
  FillMac(Device, Mac, ActionAdd);
  if Device^.MacAdded then
    Mac.Action := ActionModify;
  Mac.BeaconInterval := Join.BeaconInterval;
  Mac.DtimPeriod := Join.DtimPeriod;
  if not SendCommandBuffer(Device, GroupLong, CommandMacContext, Buffer, EncodeMacContext(@Buffer[0], Mac)) then
    Exit;
  Device^.MacAdded := True;
  if not Device^.BindingAdded then
  begin
    if not SendCommandBuffer(Device, GroupLong, CommandBindingContext, Buffer, EncodeBinding(@Buffer[0], ActionAdd,
      OurPhyId, OurMacId)) then
      Exit;
    Device^.BindingAdded := True;
  end;
  FillStation(Device, Station, False);
  if not SendWithStatus(Device, CommandAddStation, Buffer, EncodeAddStation(@Buffer[0], Station), 'ADD_STA') then
    Exit;
  ResetDuplicateState(Device^.Duplicates);
  Device^.StationAdded := True;
  Result := AddTransmitQueues(Device);
end;

{ The access point's A-MPDU limits from its HT (and VHT) capabilities:
  the largest A-MPDU as an exponent of 8 KiB, and the minimum MPDU start
  spacing (iwl_mvm_get_sta_ampdu_dens). }
procedure ReadAggregationLimits(Elements: PByte; Length: Integer; out Exponent, Density: LongWord);
var
  Position, ElementLength: Integer;
  Identifier: Byte;
  VhtExponent: LongWord;
begin
  Exponent := 3;
  Density := 0;
  VhtExponent := 0;
  Position := 0;
  while (Elements <> nil) and (Position + 2 <= Length) do
  begin
    Identifier := Elements[Position];
    ElementLength := Elements[Position + 1];
    if Position + 2 + ElementLength > Length then
      Break;
    if (Identifier = 45) and (ElementLength >= 3) then
    begin
      Exponent := Elements[Position + 4] and $03;
      Density := (Elements[Position + 4] shr 2) and $07;
    end
    else if (Identifier = 191) and (ElementLength >= 4) then
      VhtExponent := (GetLong(Elements, Position + 2) shr 23) and $07;
    Inc(Position, 2 + ElementLength);
  end;
  if VhtExponent > Exponent then
    Exponent := VhtExponent;
end;

function LegacyAssociated(Device: PIntelDevice; const Association: TWirelessAssociation): Boolean;
var
  Buffer: TCommandBuffer;
  Mac: TLegacyMacParameters;
  Station: TLegacyStationParameters;
begin
  Result := False;
  FillMac(Device, Mac, ActionModify);
  Mac.Associated := True;
  Mac.AssociationId := Association.AssociationId;
  Mac.BeaconInterval := Association.BeaconInterval;
  Mac.DtimPeriod := Association.DtimPeriod;
  Mac.Qos := Association.UseQos;
  Mac.Ht := Association.UseHt;
  Mac.ShortPreamble := (Association.Capability and $20) <> 0;
  Mac.ShortSlot := (Association.Capability and $400) <> 0;
  if not SendCommandBuffer(Device, GroupLong, CommandMacContext, Buffer, EncodeMacContext(@Buffer[0], Mac)) then
    Exit;
  FillStation(Device, Station, True);
  Station.AssociationId := Association.AssociationId;
  Station.Qos := Association.UseQos;
  if Association.UseHt or Association.UseVht then
  begin
    Station.ChannelWidth := Association.ChannelWidth;
    if Station.ChannelWidth < 20 then
      Station.ChannelWidth := 20;
    if Device^.TxChains = 3 then
      Station.Streams := 2;
    ReadAggregationLimits(Association.BssElements, Association.BssElementsLength, Station.AggregationSizeExponent,
      Station.MpduDensity);
  end;
  Result := SendWithStatus(Device, CommandAddStation, Buffer, EncodeAddStation(@Buffer[0], Station),
    'ADD_STA (associated)');
end;

procedure LegacyLeave(Device: PIntelDevice);
var
  Buffer: TCommandBuffer;
  Mac: TLegacyMacParameters;
begin
  if Device^.StationAdded then
    SendCommandBuffer(Device, GroupLong, CommandRemoveStation, Buffer,
      EncodeRemoveStation(@Buffer[0], AccessPointStationId));
  Device^.StationAdded := False;
  Device^.KeyOffsetsUsed := 0;
  if Device^.BindingAdded then
    SendCommandBuffer(Device, GroupLong, CommandBindingContext, Buffer, EncodeBinding(@Buffer[0], ActionRemove,
      OurPhyId, OurMacId));
  Device^.BindingAdded := False;
  if Device^.MacAdded then
  begin
    FillMac(Device, Mac, ActionRemove);
    SendCommandBuffer(Device, GroupLong, CommandMacContext, Buffer, EncodeMacContext(@Buffer[0], Mac));
  end;
  Device^.MacAdded := False;
  if Device^.PhyAdded then
    SendPhyContext(Device, ActionRemove, Device^.PhyFrequency, 20, 0);
  Device^.PhyAdded := False;
end;

function LegacySetKey(Device: PIntelDevice; const Key: TWirelessKey): Boolean;
var
  Buffer: TCommandBuffer;
  Offset: Integer;
begin
  { The management group key (BIP) is the 802.11 layer's to check here
    (the firmware would take it by MGMT_MCAST_KEY). }
  if Key.Kind >= 3 then
    Exit(True);
  { A slot per key: the pairwise key in 0, group key N in 1 + N, so a
    rekey takes the same slot again. }
  if Key.Kind = 1 then
    Offset := 0
  else
    Offset := 1 + Integer(Key.KeyIndex and 3);
  Result := SendWithStatus(Device, CommandAddStationKey, Buffer, EncodeAddStationKey(@Buffer[0],
    CommandVersion(Device^.Image^, GroupLong, CommandAddStationKey, 2), AccessPointStationId, Offset, Key.KeyIndex,
    Key.Cipher, Key.Kind <> 1, @Key.Key[0], Key.KeyLength, Key.ReceiveSequence), 'ADD_STA_KEY');
  if Result then
    Device^.KeyOffsetsUsed := Device^.KeyOffsetsUsed or (LongWord(1) shl Offset);
end;

end.
