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
  The firmware's location-aware regulatory (LAR, iwlwifi's mvm/nvm.c and
  mac80211.c: iwl_mvm_init_mcc, iwl_mvm_update_mcc,
  iwl_mvm_rx_chub_update_mcc). With LAR the firmware decides the country
  itself - from what it hears, the platform's WRDD, or "ZZ" (the world)
  - and answers MCC_UPDATE with the country it applied and the flags of
  every channel in its rules, which replace the NVM's channels. The
  driver asks at bring-up ("ZZ" with MCC_SOURCE_GET_CURRENT, which also
  tells the firmware that we take its updates; then the BIOS's country
  if the platform gives one), and again whenever the firmware announces
  a change (MCC_CHUB_UPDATE, from the worker). Each answer goes to the
  802.11 layer: the channels (UpdateWirelessCapabilities) and the
  country (WirelessRegulatoryHint).
}
unit IntelWireless.Regulatory;

{$mode objfpc}

interface

uses
  IntelWireless.Operation;

{ Asks the firmware for Country (from Source) and applies its answer.
  Passive level, the wireless lock held or during bring-up. }
function ApplyRegulatoryDomain(Device: PIntelDevice; Country0, Country1: Char; Source: Byte): Boolean;
{ At bring-up: the firmware's current country, then the BIOS's (WRDD)
  if the platform names one. }
procedure InitializeRegulatoryDomain(Device: PIntelDevice; BiosCountry0, BiosCountry1: Char);
{ MCC_CHUB_UPDATE, from the deferred routine. }
procedure NoteRegulatoryNotification(Device: PIntelDevice; Payload: PByte; Length: Integer);
{ The worker's part: asks for the country the notification named. }
procedure HandleRegulatoryNotification(Device: PIntelDevice);

implementation

uses
  Wireless.Devices,
  IntelWireless.Bytes,
  IntelWireless.FirmwareFile,
  IntelWireless.Commands,
  IntelWireless.Nvm,
  IntelWireless.Transport,
  IntelWireless.Worker,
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

function IsLetter(Value: Char): Boolean;
begin
  Result := ((Value >= 'A') and (Value <= 'Z')) or ((Value >= '0') and (Value <= '9'));
end;

function ApplyRegulatoryDomain(Device: PIntelDevice; Country0, Country1: Char; Source: Byte): Boolean;
var
  Buffer: TCommandBuffer;
  Response: TMccResponse;
  Valid: Integer;
begin
  Result := False;
  if not HasCapability(Device^.Image^, CapabilityLarSupport) then
    Exit;
  if not SendCommand(@Device^.Transport, GroupLong, CommandMccUpdate, @Buffer[0],
    EncodeMccUpdate(@Buffer[0], Country0, Country1, Source)) then
    Exit;
  if not ParseMccResponse(@Device^.Transport.Response[0], Device^.Transport.ResponseLength,
    NotificationVersion(Device^.Image^, GroupLong, CommandMccUpdate, 0),
    HasCapability(Device^.Image^, CapabilityMccUpdate11ax), Response) then
  begin
    Say(Device, 'the answer to MCC_UPDATE is malformed (');
    DebugWriteDecimal(Device^.Transport.ResponseLength);
    DebugWrite(' bytes)');
    SayEnd;
    Exit;
  end;
  if not IsLetter(Response.Country[0]) or not IsLetter(Response.Country[1]) then
  begin
    Response.Country[0] := 'Z';
    Response.Country[1] := 'Z';
  end;
  Device^.Country := Response.Country;
  Device^.CountrySource := Response.Source;
  Valid := -1;
  if Device^.LarEnabled and (Response.ChannelCount > 0) then
    Valid := ParseMccChannels(Response.Channels, Response.ChannelCount, Device^.SkuFlags, Device^.Options,
      Device^.Capabilities);
  Say(Device, 'regulatory domain from the firmware: "');
  DebugWriteCharacter(Response.Country[0]);
  DebugWriteCharacter(Response.Country[1]);
  DebugWrite('", source ');
  DebugWriteDecimal(Response.Source);
  DebugWrite(', status ');
  DebugWriteDecimal(Response.Status);
  if Valid >= 0 then
  begin
    DebugWrite(', channels ');
    DebugWriteDecimal(Device^.Capabilities.Bands[0].ChannelCount);
    DebugWrite(' + ');
    DebugWriteDecimal(Device^.Capabilities.Bands[1].ChannelCount);
    DebugWrite(' + ');
    DebugWriteDecimal(Device^.Capabilities.Bands[2].ChannelCount);
  end;
  SayEnd;
  if Device^.Wireless <> nil then
  begin
    if Valid > 0 then
      UpdateWirelessCapabilities(Device^.Wireless, Device^.Capabilities);
    WirelessRegulatoryHint(Device^.Wireless, Response.Country[0], Response.Country[1]);
  end;
  Result := True;
end;

procedure InitializeRegulatoryDomain(Device: PIntelDevice; BiosCountry0, BiosCountry1: Char);
var
  Source: Byte;
begin
  if not HasCapability(Device^.Image^, CapabilityLarSupport) then
    Exit;
  if HasCapability(Device^.Image^, CapabilityLarMultiMcc) then
    Source := MccSourceGetCurrent
  else
    Source := MccSourceOldFirmware;
  ApplyRegulatoryDomain(Device, 'Z', 'Z', Source);
  if HasCapability(Device^.Image^, CapabilityLarMultiMcc) and IsLetter(BiosCountry0) and
    IsLetter(BiosCountry1) then
    ApplyRegulatoryDomain(Device, BiosCountry0, BiosCountry1, MccSourceBios);
end;

procedure NoteRegulatoryNotification(Device: PIntelDevice; Payload: PByte; Length: Integer);
begin
  { iwl_mcc_chub_notif: mcc, source_id, reserved. }
  if Length < 4 then
    Exit;
  Device^.NotifiedCountry[0] := Char(Payload[1]);
  Device^.NotifiedCountry[1] := Char(Payload[0]);
  Device^.NotifiedSource := Payload[2];
  QueueIntelWork(Device, WorkRegulatory);
end;

procedure HandleRegulatoryNotification(Device: PIntelDevice);
begin
  { As iwlwifi: a country learnt over the air is not taken while
    associated (it would change the channels under the connection). }
  if Device^.StationAdded and (Device^.NotifiedSource = MccSourceWifi) then
    Exit;
  if (Device^.NotifiedCountry[0] = Device^.Country[0]) and (Device^.NotifiedCountry[1] = Device^.Country[1]) then
    Exit;
  ApplyRegulatoryDomain(Device, Device^.NotifiedCountry[0], Device^.NotifiedCountry[1], Device^.NotifiedSource);
end;

end.
