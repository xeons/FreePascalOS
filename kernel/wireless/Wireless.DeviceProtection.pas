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
  What the 802.11 layer checks itself where the hardware does not
  (Wireless.Devices): the keys it keeps, the packet number (replay)
  checks, and the data path's counters and protection flags.
}
unit Wireless.DeviceProtection;

{$mode objfpc}
{$pointermath on}

interface

uses
  Abi.SystemCalls,
  Io.NetworkAdapters,
  Wireless.Definitions,
  Wireless.Adapters,
  Wireless.Devices;

{ Installs a key (the wireless lock held): the driver's SetKey, and
  what the layer keeps for its own checks - packet number counters
  reset or set from the RSC, IGTK and BIGTK for BIP in software. }
function InstallDeviceKey(Device: PWirelessDevice; const Key: TWirelessKey): Boolean;
{ Forgets the layer's keys and counters (the connection ended). }
procedure ClearDeviceKeys(Device: PWirelessDevice);
{ The packet number check of a received protected frame (data or
  management) where the hardware does not do it: False for a replay
  (counted). True when there is nothing the layer can check. }
function PassesReplayCheck(Device: PWirelessDevice; Frame: PByte; Length: Integer;
  const Info: TWirelessReceiveInfo): Boolean;
{ The layer's data path counters (WirelessGetStatistics). }
procedure GetLayerCounters(Device: PWirelessDevice; out Counters: TAbiWirelessLayerCounters);
{ The protection the device runs (WirelessProtection*). }
function DeviceProtectionFlags(Device: PWirelessDevice): LongWord;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Runtime.Atomic,
  Kernel.PriorityLevel,
  Kernel.SpinLock,
  Kernel.Clock,
  Wireless.EventQueues,
  Wireless.Replay,
  Wireless.Defragment,
  Wireless.ManagementProtection,
  Wireless.Frames,
  Wireless.MeshFrames,
  Wireless.DeviceTransmit,
  Wireless.DeviceReceive,
  Debug.Output;


function InstallDeviceKey(Device: PWirelessDevice; const Key: TWirelessKey): Boolean;
var
  PreviousLevel: TPriorityLevel;
  Flags: LongWord;
begin
  Flags := Device^.Capabilities.Flags;
  case Key.Kind of
    WirelessKeyPairwise:
      begin
        PreviousLevel := AcquireSpinLock(Device^.ReplayLock);
        ResetReplayCounters(Device^.PairwiseReplay);
        ReleaseSpinLock(Device^.ReplayLock, PreviousLevel);
        Result := Device^.Routines.SetKey(Device^.Context, Key);
        if Result then
          Device^.PairwiseKeyInstalled := True;
      end;
    WirelessKeyGroup:
      begin
        PreviousLevel := AcquireSpinLock(Device^.ReplayLock);
        SetGroupReplayCounter(Device^.GroupReplay, Key.KeyIndex, @Key.ReceiveSequence[0]);
        ReleaseSpinLock(Device^.ReplayLock, PreviousLevel);
        Result := Device^.Routines.SetKey(Device^.Context, Key);
        if Result then
          Device^.GroupKeyInstalled := True;
      end;
    WirelessKeyManagementGroup:
      begin
        Result := True;
        if (Flags and CapabilityManagementProtectionInHardware) = 0 then
          Result := InstallManagementKey(Device^.ManagementKeys, Key.KeyIndex, Key.Cipher, @Key.Key[0],
            Key.KeyLength, @Key.ReceiveSequence[0]);
        { The driver gets it too (firmware that uses it for its own
          frames); without the capability its refusal does not matter. }
        if not Device^.Routines.SetKey(Device^.Context, Key) and
          ((Flags and CapabilityManagementProtectionInHardware) <> 0) then
          Result := False;
      end;
    KeyKindBeaconGroup:
      begin
        if (Flags and CapabilityBeaconProtectionInHardware) <> 0 then
          Result := Device^.Routines.SetKey(Device^.Context, Key)
        else
          Result := InstallManagementKey(Device^.ManagementKeys, Key.KeyIndex, Key.Cipher, @Key.Key[0],
            Key.KeyLength, @Key.ReceiveSequence[0]);
        if Result then
          Device^.BeaconProtection := True;
      end;
  else
    Result := False;
  end;
  if Result then
    AtomicIncrement(Device^.KeyGeneration);
end;

procedure ClearDeviceKeys(Device: PWirelessDevice);
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Device^.ReplayLock);
  ResetReplayCounters(Device^.PairwiseReplay);
  ResetGroupReplayCounters(Device^.GroupReplay);
  ReleaseSpinLock(Device^.ReplayLock, PreviousLevel);
  Device^.PairwiseKeyInstalled := False;
  Device^.GroupKeyInstalled := False;
  AtomicIncrement(Device^.KeyGeneration);
  PreviousLevel := AcquireSpinLock(Device^.FragmentLock);
  ResetFragmentCache(Device^.Fragments^);
  ReleaseSpinLock(Device^.FragmentLock, PreviousLevel);
  ClearManagementKeys(Device^.ManagementKeys);
  Device^.BeaconProtection := False;
end;

function PassesReplayCheck(Device: PWirelessDevice; Frame: PByte; Length: Integer;
  const Info: TWirelessReceiveInfo): Boolean;
var
  HeaderLength, KeyIndex, Counter: Integer;
  Number: QWord;
  PreviousLevel: TPriorityLevel;
begin
  Result := True;
  if ((Device^.Capabilities.Flags and CapabilityReplayCheckInHardware) <> 0) or
    ((Info.Flags and (ReceiveSecurityHeaderPresent or ReceiveReplayChecked)) <> ReceiveSecurityHeaderPresent) or
    ((FrameFlags(Frame) and FrameFlagProtected) = 0) then
    Exit;
  HeaderLength := FrameHeaderLength(Frame, Length);
  if (HeaderLength = 0) or (Length < HeaderLength + CcmpHeaderBytes) then
    Exit(False);
  if not SecurityHeaderPacketNumber(Frame + HeaderLength, Number, KeyIndex) then
  begin
    AtomicIncrement(Device^.ReplaysDropped);
    Exit(False);
  end;
  { mac80211's security_idx (ieee80211_parse_qos, net/mac80211/rx.c):
    a QoS data frame's TID, 0 for other data (it shares TID 0's
    counter), a counter of their own for management frames; for the
    group keys too. The QoS control follows the addresses (an HT control
    comes after it). }
  if (Frame[0] and FrameTypeMask) = FrameTypeManagement then
    Counter := ReplayCounterManagement
  else if (Frame[0] and $80) <> 0 then
  begin
    if (Frame[1] and $03) = $03 then
      Counter := Frame[30] and $0F
    else
      Counter := Frame[24] and $0F;
  end
  else
    Counter := 0;
  PreviousLevel := AcquireSpinLock(Device^.ReplayLock);
  if AddressIsGroup(FrameAddress(Frame, 1)^) then
    Result := AcceptGroupPacketNumber(Device^.GroupReplay, KeyIndex, Counter, Number)
  else
    Result := AcceptPacketNumber(Device^.PairwiseReplay, Counter, Number,
      (Info.Flags and ReceiveAllowSamePacketNumber) <> 0);
  ReleaseSpinLock(Device^.ReplayLock, PreviousLevel);
  if not Result then
    AtomicIncrement(Device^.ReplaysDropped);
end;

procedure GetLayerCounters(Device: PWirelessDevice; out Counters: TAbiWirelessLayerCounters);
begin
  FillMemory(@Counters, SizeOf(Counters), 0);
  Counters.DataReceived := Device^.FramesReceived;
  Counters.EapolReceived := Device^.EapolReceived;
  Counters.DataNotFromAccessPoint := Device^.DataNotFromAccessPoint;
  Counters.DataBeforePort := Device^.DataBeforePort;
  Counters.DecryptFailures := Device^.DecryptFailures;
  Counters.ReplaysDropped := Device^.ReplaysDropped;
  Counters.DataUnparsed := Device^.DataUnparsed;
  Counters.DataUnprotected := Device^.DataUnprotected;
  Counters.EapolNotForUs := Device^.EapolNotForUs;
  Counters.FragmentsReassembled := Device^.FragmentsReassembled;
  Counters.FragmentsDropped := Device^.FragmentsDropped;
  Counters.UnicastSent := Device^.UnicastSent;
  Counters.GroupSent := Device^.GroupSent;
  Counters.SendRefused := Device^.SendRefused;
  Counters.SendDropped := Device^.SendDropped;
end;

function DeviceProtectionFlags(Device: PWirelessDevice): LongWord;
begin
  Result := 0;
  if Device^.ManagementProtection then
  begin
    Result := Result or WirelessProtectionManagementFrames;
    if (Device^.Capabilities.Flags and CapabilityManagementProtectionInHardware) = 0 then
      Result := Result or WirelessProtectionSoftwareBip;
  end;
  if Device^.BeaconProtection then
    Result := Result or WirelessProtectionBeacons;
  if (Device^.Capabilities.Flags and CapabilityReplayCheckInHardware) = 0 then
    Result := Result or WirelessProtectionSoftwareReplayCheck;
end;

end.
