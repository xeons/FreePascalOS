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
  A wireless adapter's driver going away (a driver's stop: restart,
  rebind, unbind; docs/architecture/stop-and-start.md), in the order of
  mac80211's ieee80211_unregister_hw (net/mac80211/main.c, Linux 7.3.7):
  the interfaces taken down first, which for cfg80211 is the access
  point stopped and the station disconnected with
  WLAN_REASON_DEAUTH_LEAVING (cfg80211_leave), a scan aborted; then the
  frames queued for the thread purged (skb_queue_purge); then the wiphy
  unregistered, its radio switch with it (wiphy_unregister's
  rfkill_unregister).

  The layer's record of the adapter stays (its number, its wlanN, the BSS
  table, the options): the next registration by the same node takes it
  back (RegisterWirelessAdapter). From here until then the driver is
  never called: its routines are replaced by ones that do nothing
  (refused), under the wireless lock for the thread's calls and under
  the transmit lock for the data path's, and its callbacks are ignored.
}
unit Wireless.AdapterRemoval;

{$mode objfpc}

interface

uses
  Wireless.Devices,
  Wireless.DeviceProtection;

{ For a driver's stop, at passive level without the wireless lock: after
  it the driver's routines are never called for Device and its callbacks
  for it are ignored, so the driver may then stop its hardware and free
  its context. }
procedure UnregisterWirelessAdapter(Device: PWirelessDevice);

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Kernel.SpinLock,
  Kernel.Mutex,
  Kernel.PriorityLevel,
  Kernel.Scheduler,
  Io.RadioSwitches,
  Network.ChangeWatchers,
  Wireless.Definitions,
  Wireless.Adapters,
  Wireless.EventQueues,
  Wireless.Scanning,
  Wireless.Connection,
  Wireless.AccessPoint,
  Debug.Output;

{ --- The routines of an adapter with no driver ------------------------------- }

function RefuseScan(Context: Pointer; const Request: TWirelessScanRequest): Boolean;
begin
  Result := False;
end;

procedure IgnoreCall(Context: Pointer);
begin
end;

function RefuseJoin(Context: Pointer; const Join: TWirelessJoin): Boolean;
begin
  Result := False;
end;

function RefuseAssociation(Context: Pointer; const Association: TWirelessAssociation): Boolean;
begin
  Result := False;
end;

procedure IgnorePort(Context: Pointer; Authorized: Boolean);
begin
end;

function RefuseManagement(Context: Pointer; Frame: PByte; Length: Integer): Boolean;
begin
  Result := False;
end;

{ Data is dropped, not refused: the stack must not wait for a driver that
  is gone. }
function DropData(Context: Pointer; Frame: PByte; Length: Integer; Flags: LongWord): Boolean;
begin
  Result := True;
end;

function RefuseKey(Context: Pointer; const Key: TWirelessKey): Boolean;
begin
  Result := False;
end;

function RefuseRadio(Context: Pointer; Enabled: Boolean): Boolean;
begin
  Result := False;
end;

procedure IgnorePowerSave(Context: Pointer; Enabled: Boolean);
begin
end;

procedure DetachedRoutines(out Routines: TWirelessDriverRoutines);
begin
  FillMemory(@Routines, SizeOf(Routines), 0);
  Routines.StartScan := @RefuseScan;
  Routines.StopScan := @IgnoreCall;
  Routines.Join := @RefuseJoin;
  Routines.Leave := @IgnoreCall;
  Routines.Associated := @RefuseAssociation;
  Routines.PortAuthorized := @IgnorePort;
  Routines.TransmitManagement := @RefuseManagement;
  Routines.TransmitData := @DropData;
  Routines.SetKey := @RefuseKey;
  Routines.RemoveKeys := @IgnoreCall;
  Routines.SetRadio := @RefuseRadio;
  Routines.SetPowerSave := @IgnorePowerSave;
end;

{ --- Unregistering -------------------------------------------------------------- }

procedure Say(Device: PWirelessDevice; Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('wireless');
  if Device^.Adapter <> nil then
    DebugWrite(@Device^.Adapter^.Name[0]);
  DebugWrite(': ');
  DebugWriteLine(Text);
  DebugEndMessage;
end;

{ ieee80211_remove_interfaces as cfg80211 sees it (the wireless lock
  held): the access point stopped, the station's connection ended with
  our deauthentication (reason 3, leaving), the scan aborted. }
procedure TakeInterfaceDown(Device: PWirelessDevice);
begin
  if Device^.ApActive then
    StopDeviceAccessPoint(Device);
  if Device^.Phase <> PhaseIdle then
    DisconnectDevice(Device, ReasonLeaving);
  if Device^.ScanRunning then
  begin
    Device^.Routines.StopScan(Device^.Context);
    EndDeviceScan(Device, True);
  end;
  Device^.Phase := PhaseIdle;
  Device^.HasTarget := False;
  ClearDeviceKeys(Device);
end;

{ skb_queue_purge of the frames the driver gave and the thread has not
  taken yet. }
procedure PurgeQueuedFrames(Device: PWirelessDevice);
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Device^.QueueLock);
  Device^.QueueFirst := 0;
  Device^.QueueCount := 0;
  ReleaseSpinLock(Device^.QueueLock, PreviousLevel);
end;

{ The driver let go: no routine of its own is called after this. The
  transmit lock fences the data path (TransmitData is called under it);
  the thread's calls are under the wireless lock, which is held. }
procedure LetDriverGo(Device: PWirelessDevice);
var
  Routines: TWirelessDriverRoutines;
  TransmitLevel: TPriorityLevel;
begin
  DetachedRoutines(Routines);
  TransmitLevel := AcquireSpinLock(Device^.TransmitLock);
  Device^.Detached := True;
  Device^.Routines := Routines;
  Device^.Context := nil;
  FillMemory(@Device^.Extensions, SizeOf(Device^.Extensions), 0);
  Device^.CaptureRoutine := nil;
  Device^.DataOpen := False;
  Device^.PortAuthorized := False;
  Device^.ApActive := False;
  ReleaseSpinLock(Device^.TransmitLock, TransmitLevel);
  Device^.Pending := 0;
end;

procedure UnregisterWirelessAdapter(Device: PWirelessDevice);
var
  Event: TWirelessEventHeader;
  Switch: PRadioSwitch;
begin
  if Device = nil then
    Exit;
  AcquireMutex(WirelessLock);
  if Device^.Detached then
  begin
    ReleaseMutex(WirelessLock);
    Exit;
  end;
  TakeInterfaceDown(Device);
  PurgeQueuedFrames(Device);
  LetDriverGo(Device);
  Switch := PRadioSwitch(Device^.RadioSwitch);
  Device^.RadioSwitch := nil;
  Device^.RadioSwitchTried := False;
  FillMemory(@Event, WirelessEventHeaderBytes, 0);
  Event.Kind := WirelessEventRadioChanged;
  Event.AdapterIndex := Device^.Index;
  Event.Flags := WirelessAdapterFlags(Device);
  PostEvent(Device^.Events, Event, nil, 0);
  ReleaseMutex(WirelessLock);
  { Outside the wireless lock: a soft block's setter takes it under the
    radio switches' change lock. }
  UnregisterRadioSwitch(Switch);
  { The calls made without the lock that began before the detach. }
  while Device^.UnlockedCalls <> 0 do
    SleepMilliseconds(1);
  NoteNetworkChange;
  Say(Device, 'its driver is gone (the adapter waits for one)');
end;

end.
