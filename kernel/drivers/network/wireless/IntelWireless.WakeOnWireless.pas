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
  Wake-on-WLAN through suspend to RAM (iwlwifi's mvm/d3.c, for the AX210
  family's unified image): with iwl.wowlan=on (or =magic, =disconnect)
  and a connection, suspending does not stop the firmware but leaves it
  watching the link - WOWLAN_PATTERNS (none), WOWLAN_CONFIGURATION with
  the wake reasons (a magic packet; the connection lost: beacons missed,
  the link changed), D3_CONFIG_CMD, then the transport's D3 handshake.
  The machine wakes through the card's PME if its ACPI wake source is
  enabled (the network wake sources are off until CallSetWakeSource
  turns them on: Io.AcpiWake).

  Waking: the D3 handshake back, the firmware's WOWLAN_INFO
  notification read for why it woke (logged), then the firmware is
  restarted and the connection joined again - iwlwifi resumes the
  connection in place, which needs the keys' counters and the GTK rekey
  offload (KEK/KCK) carried across; that is not done here. Without a
  connection, or if anything fails, suspend stops the firmware as
  before.
}
unit IntelWireless.WakeOnWireless;

{$mode objfpc}
{$pointermath on}

interface

uses
  IntelWireless.Operation;

{ Before suspend: True when the firmware was left armed (the caller then
  does not stop it). }
function ArmWakeOnWireless(Device: PIntelDevice): Boolean;
{ After resume, when it was armed: the wake reason logged; the caller
  restarts the firmware either way. }
procedure ReadWakeReason(Device: PIntelDevice);

implementation

uses
  IntelWireless.Bytes,
  IntelWireless.Commands,
  IntelWireless.StationValues,
  IntelWireless.Transport,
  Debug.Output;

const
  MinimumSleepMicroseconds = 10 * 1000 * 1000;
  WakeInfoMilliseconds = 1000;
  { iwl_wowlan_info_notif_v3's wakeup_reasons (gtk 2 x 72, igtk and
    bigtk, replay_ctr, pattern_number, reserved1, qos_seq_ctr: offset
    676, as the host test checks against iwlwifi's layout). }
  WakeInfoReasonsOffset = 676;
  WakeByMagicPacket = $01;
  WakeByPattern = $02;
  WakeByMissedBeacon = $04;
  WakeByDeauthentication = $08;
  WakeByGtkRekeyFailure = $10;
  WakeByRfKill = $80;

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

function ArmWakeOnWireless(Device: PIntelDevice): Boolean;
var
  Buffer: TCommandBuffer;
  Filter: LongWord;
  Power: TMacPowerValues;
begin
  Result := False;
  Device^.WakeArmed := False;
  if (Device^.WakeFilter = 0) or not Device^.Running or not Device^.StationAdded or not Device^.Associated then
    Exit;
  Filter := Device^.WakeFilter;
  { The power command as iwlwifi sends it in D3: the WoWLAN timeouts and
    skip-over-DTIM with power management. }
  BuildMacPower(Device^.PowerSaveAllowed, Device^.Authorized and Device^.PowerSave, True, Device^.DtimPeriod,
    Device^.BeaconInterval, Power);
  { No WOWLAN_PATTERNS: there are no wake patterns, and iwlwifi
    (iwl_mvm_send_patterns) sends none then. }
  if not SendCommand(@Device^.Transport, GroupLong, CommandWowlanConfiguration, @Buffer[0],
    EncodeWowlanConfiguration(@Buffer[0], Filter, AccessPointStationId, Device^.AssociatedHt)) or
    not SendCommand(@Device^.Transport, GroupLong, CommandMacPowerTable, @Buffer[0],
    EncodeMacPower(@Buffer[0], Power)) or
    not SendCommand(@Device^.Transport, GroupLong, CommandD3Configuration, @Buffer[0],
    EncodeD3Configuration(@Buffer[0], MinimumSleepMicroseconds)) then
  begin
    Say(Device, 'Wake-on-WLAN: the firmware refused its configuration; it is stopped instead');
    SayEnd;
    Exit;
  end;
  if not SuspendDeviceToD3(@Device^.Transport) then
  begin
    Say(Device, 'Wake-on-WLAN: the firmware did not confirm D3; it is stopped instead');
    SayEnd;
    Exit;
  end;
  Device^.WakeArmed := True;
  Say(Device, 'Wake-on-WLAN armed (');
  if (Filter and WowlanWakeOnMagicPacket) <> 0 then
    DebugWrite(' magic packet');
  if (Filter and WowlanWakeOnBeaconMiss) <> 0 then
    DebugWrite(' disconnection');
  DebugWrite(' )');
  SayEnd;
  Result := True;
end;

procedure ReadWakeReason(Device: PIntelDevice);
var
  Reasons: LongWord;
begin
  Device^.WakeArmed := False;
  ArmWait(@Device^.Transport, GroupProtocolOffload, CommandWowlanInfo);
  if not ResumeDeviceFromD3(@Device^.Transport) then
  begin
    Say(Device, 'Wake-on-WLAN: the firmware did not come back from D3');
    SayEnd;
    Exit;
  end;
  if not WaitArmed(@Device^.Transport, WakeInfoMilliseconds) or
    (Device^.Transport.ResponseLength < WakeInfoReasonsOffset + 4) then
  begin
    Say(Device, 'Wake-on-WLAN: no wake information from the firmware');
    SayEnd;
    Exit;
  end;
  Reasons := GetLong(@Device^.Transport.Response[0], WakeInfoReasonsOffset);
  Say(Device, 'woke the machine: 0x');
  DebugWriteHex(Reasons, 8);
  if Reasons = 0 then
    DebugWrite(' (not the network)');
  if (Reasons and WakeByMagicPacket) <> 0 then
    DebugWrite(' magic packet');
  if (Reasons and WakeByPattern) <> 0 then
    DebugWrite(' pattern');
  if (Reasons and WakeByMissedBeacon) <> 0 then
    DebugWrite(' beacons missed');
  if (Reasons and WakeByDeauthentication) <> 0 then
    DebugWrite(' sent away by the access point');
  if (Reasons and WakeByGtkRekeyFailure) <> 0 then
    DebugWrite(' group key rekey failed');
  if (Reasons and WakeByRfKill) <> 0 then
    DebugWrite(' radio switch');
  SayEnd;
end;

end.
