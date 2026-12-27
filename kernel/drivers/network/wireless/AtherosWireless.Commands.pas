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
  The WMI commands the station sends, each as its ath10k_wmi_* wrapper
  (the command built into WmiBegin's buffer, sent by WmiSend), and the
  waits mac.c pairs them with: ath10k_vdev_setup_sync (5 s), the peer
  map waits (3 s), the peer delete response (5 s with SYNC_DELETE),
  ath10k_install_key's completion (3 s). Passive level under the
  configuration mutex.
}
unit AtherosWireless.Commands;

{$mode objfpc}
{$pointermath on}

interface

uses
  AtherosWireless.Types,
  AtherosWireless.WmiCommands,
  AtherosWireless.WmiPeerCommands;

const
  ErrorNotFound = -2;
  ErrorBusy = -16;
  ErrorInvalid = -22;
  ErrorNoBuffers = -105;
  ErrorNotSupported = -95;
  ErrorTimedOut = -110;
  ErrorShutDown = -108;
  VdevSetupMilliseconds = 5000;
  PeerMapMilliseconds = 3000;
  PeerDeleteMilliseconds = 5000;
  InstallKeyMilliseconds = 3000;

function SetPdevParameter(Device: PAtherosDevice; Parameter, Value: LongWord): Integer;
function SetVdevParameter(Device: PAtherosDevice; Parameter, Value: LongWord): Integer;
function SetPeerParameter(Device: PAtherosDevice; const Address: TWmiAddress; Parameter, Value: LongWord): Integer;
function SetStaPowerSaveParameter(Device: PAtherosDevice; Parameter, Value: LongWord): Integer;
function SetPowerSaveMode(Device: PAtherosDevice; Mode: LongWord): Integer;
function CreateVdev(Device: PAtherosDevice; VdevId: LongWord): Integer;
function DeleteVdev(Device: PAtherosDevice; VdevId: LongWord): Integer;
{ ath10k_vdev_start (and its setup sync). }
function StartVdev(Device: PAtherosDevice; const Channel: TWmiChannel): Integer;
{ ath10k_vdev_stop. }
function StopVdev(Device: PAtherosDevice): Integer;
function VdevUp(Device: PAtherosDevice): Integer;
function VdevDown(Device: PAtherosDevice): Integer;
{ ath10k_peer_create: the command, then the map (3 s). }
function CreatePeer(Device: PAtherosDevice; const Address: TWmiAddress): Integer;
{ ath10k_peer_delete. }
function DeletePeer(Device: PAtherosDevice; const Address: TWmiAddress): Integer;
{ ath10k_install_key (Key filled by the caller). }
function InstallKey(Device: PAtherosDevice; const Key: TWmiKeyParameters): Integer;
function SendWmm(Device: PAtherosDevice): Integer;
function SendPeerAssociation(Device: PAtherosDevice; const Association: TWmiPeerAssociation): Integer;
function SendStaUapsdAutoTrigger(Device: PAtherosDevice; AccessCategory, UserPriority: LongWord): Integer;

implementation

uses
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.Events,
  Kernel.Clock,
  AtherosWireless.WmiConstants,
  AtherosWireless.Wmi,
  AtherosWireless.HttEvents;

function SetPdevParameter(Device: PAtherosDevice; Parameter, Value: LongWord): Integer;
var
  Buffer: PByte;
begin
  Buffer := WmiBegin(Device);
  Result := WmiSend(Device, WmiPdevSetParameterCommand, BuildPdevSetParameter(Buffer, Parameter, Value));
end;

function SetVdevParameter(Device: PAtherosDevice; Parameter, Value: LongWord): Integer;
var
  Buffer: PByte;
begin
  Buffer := WmiBegin(Device);
  Result := WmiSend(Device, WmiVdevSetParameterCommand, BuildVdevSetParameter(Buffer, Device^.VdevId, Parameter,
    Value));
end;

function SetPeerParameter(Device: PAtherosDevice; const Address: TWmiAddress; Parameter, Value: LongWord): Integer;
var
  Buffer: PByte;
begin
  Buffer := WmiBegin(Device);
  Result := WmiSend(Device, WmiPeerSetParameterCommand, BuildPeerSetParameter(Buffer, Device^.VdevId, Address,
    Parameter, Value));
end;

function SetStaPowerSaveParameter(Device: PAtherosDevice; Parameter, Value: LongWord): Integer;
var
  Buffer: PByte;
begin
  Buffer := WmiBegin(Device);
  Result := WmiSend(Device, WmiStaPowerSaveParameterCommand, BuildStaPowerSaveParameter(Buffer, Device^.VdevId,
    Parameter, Value));
end;

function SetPowerSaveMode(Device: PAtherosDevice; Mode: LongWord): Integer;
var
  Buffer: PByte;
begin
  Buffer := WmiBegin(Device);
  Result := WmiSend(Device, WmiStaPowerSaveModeCommand, BuildStaPowerSaveMode(Buffer, Device^.VdevId, Mode));
end;

function CreateVdev(Device: PAtherosDevice; VdevId: LongWord): Integer;
var
  Buffer: PByte;
begin
  Buffer := WmiBegin(Device);
  Result := WmiSend(Device, WmiVdevCreateCommand, BuildVdevCreate(Buffer, VdevId, VdevTypeStation, VdevSubtypeNone,
    Device^.MacAddress));
end;

function DeleteVdev(Device: PAtherosDevice; VdevId: LongWord): Integer;
var
  Buffer: PByte;
begin
  Buffer := WmiBegin(Device);
  Result := WmiSend(Device, WmiVdevDeleteCommand, BuildVdevId(Buffer, TagVdevDelete, VdevId));
end;

{ ath10k_vdev_setup_sync. }
function WaitVdevSetup(Device: PAtherosDevice): Integer;
begin
  if Device^.Crashed then
    Exit(ErrorShutDown);
  if not WaitForSignal(Device^.VdevSetupDone, VdevSetupMilliseconds) then
    Exit(ErrorTimedOut);
  Result := Device^.VdevStartStatus;
end;

function StartVdev(Device: PAtherosDevice; const Channel: TWmiChannel): Integer;
var
  Buffer: PByte;
begin
  ResetEvent(Device^.VdevSetupDone);
  ResetEvent(Device^.VdevDeleteDone);
  Device^.VdevStartStatus := 0;
  Buffer := WmiBegin(Device);
  { The PMF flag stays off (mac.c never sets arg.pmf_enabled). }
  Result := WmiSend(Device, WmiVdevStartCommand, BuildVdevStart(Buffer, Device^.VdevId, Device^.BeaconInterval,
    Device^.DtimPeriod, False, Channel));
  if Result <> 0 then
  begin
    ReportNumber(Device, 'failed to start WMI vdev: ', Result);
    Exit;
  end;
  Result := WaitVdevSetup(Device);
  if Result <> 0 then
    ReportNumber(Device, 'failed to synchronize setup for vdev start: ', Result);
end;

function StopVdev(Device: PAtherosDevice): Integer;
var
  Buffer: PByte;
begin
  ResetEvent(Device^.VdevSetupDone);
  ResetEvent(Device^.VdevDeleteDone);
  Device^.VdevStartStatus := 0;
  Buffer := WmiBegin(Device);
  Result := WmiSend(Device, WmiVdevStopCommand, BuildVdevId(Buffer, TagVdevStop, Device^.VdevId));
  if Result <> 0 then
  begin
    ReportNumber(Device, 'failed to stop WMI vdev: ', Result);
    Exit;
  end;
  Result := WaitVdevSetup(Device);
  if Result <> 0 then
    ReportNumber(Device, 'failed to synchronize setup for vdev stop: ', Result);
end;

function VdevUp(Device: PAtherosDevice): Integer;
var
  Buffer: PByte;
begin
  Buffer := WmiBegin(Device);
  Result := WmiSend(Device, WmiVdevUpCommand, BuildVdevUp(Buffer, Device^.VdevId, Device^.AssociationId,
    Device^.Bssid));
end;

function VdevDown(Device: PAtherosDevice): Integer;
var
  Buffer: PByte;
begin
  Buffer := WmiBegin(Device);
  Result := WmiSend(Device, WmiVdevDownCommand, BuildVdevId(Buffer, TagVdevDown, Device^.VdevId));
end;

function PeerKnown(Device: PAtherosDevice; const Address: TWmiAddress): Boolean;
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Device^.PeerLock);
  Result := FindPeer(Device, Device^.VdevId, Address) >= 0;
  ReleaseSpinLock(Device^.PeerLock, PreviousLevel);
end;

{ ath10k_wait_for_peer_common: until the peer is (Mapped) or is no more
  in the map, 3 s. }
function WaitPeer(Device: PAtherosDevice; const Address: TWmiAddress; Mapped: Boolean): Integer;
var
  Deadline, Now: QWord;
begin
  Deadline := UptimeMilliseconds + PeerMapMilliseconds;
  repeat
    if (PeerKnown(Device, Address) = Mapped) or Device^.Crashed then
      Exit(0);
    Now := UptimeMilliseconds;
    if Now >= Deadline then
      Exit(ErrorTimedOut);
    WaitForSignal(Device^.PeerMapped, Deadline - Now);
  until False;
end;

function CreatePeer(Device: PAtherosDevice; const Address: TWmiAddress): Integer;
var
  Buffer: PByte;
begin
  Buffer := WmiBegin(Device);
  Result := WmiSend(Device, WmiPeerCreateCommand, BuildPeerCreate(Buffer, Device^.VdevId, Address, PeerTypeDefault));
  if Result <> 0 then
    Exit;
  Result := WaitPeer(Device, Address, True);
  if Result <> 0 then
  begin
    ReportNumber(Device, 'failed to wait for created wmi peer: ', Result);
    Exit;
  end;
  if not PeerKnown(Device, Address) then
  begin
    Report(Device, 'failed to find peer after creation');
    DeletePeer(Device, Address);
    Exit(ErrorNotFound);
  end;
end;

function DeletePeer(Device: PAtherosDevice; const Address: TWmiAddress): Integer;
var
  Buffer: PByte;
begin
  ResetEvent(Device^.PeerDeleteDone);
  Buffer := WmiBegin(Device);
  Result := WmiSend(Device, WmiPeerDeleteCommand, BuildPeerDelete(Buffer, Device^.VdevId, Address));
  if Result <> 0 then
    Exit;
  Result := WaitPeer(Device, Address, False);
  if Result <> 0 then
    Exit;
  if HasService(Device, ServiceSyncDeleteCommands) and
    not WaitForSignal(Device^.PeerDeleteDone, PeerDeleteMilliseconds) then
  begin
    Report(Device, 'Timeout in receiving peer delete response');
    Exit(ErrorTimedOut);
  end;
end;

function InstallKey(Device: PAtherosDevice; const Key: TWmiKeyParameters): Integer;
var
  Buffer: PByte;
begin
  ResetEvent(Device^.InstallKeyDone);
  Buffer := WmiBegin(Device);
  Result := WmiSend(Device, WmiVdevInstallKeyCommand, BuildVdevInstallKey(Buffer, Key));
  if Result <> 0 then
    Exit;
  if not WaitForSignal(Device^.InstallKeyDone, InstallKeyMilliseconds) then
    Result := ErrorTimedOut;
end;

function SendWmm(Device: PAtherosDevice): Integer;
var
  Buffer: PByte;
begin
  Buffer := WmiBegin(Device);
  Result := WmiSend(Device, WmiVdevSetWmmCommand, BuildVdevSetWmm(Buffer, Device^.VdevId, Device^.Wmm));
end;

function SendPeerAssociation(Device: PAtherosDevice; const Association: TWmiPeerAssociation): Integer;
var
  Buffer: PByte;
begin
  Buffer := WmiBegin(Device);
  Result := WmiSend(Device, WmiPeerAssociateCommand, BuildPeerAssociate(Buffer, Association));
end;

function SendStaUapsdAutoTrigger(Device: PAtherosDevice; AccessCategory, UserPriority: LongWord): Integer;
var
  Buffer: PByte;
begin
  Buffer := WmiBegin(Device);
  Result := WmiSend(Device, WmiStaUapsdAutoTriggerCommand, BuildStaUapsdAutoTrigger(Buffer, Device^.VdevId,
    Device^.Bssid, AccessCategory, UserPriority));
end;

end.
