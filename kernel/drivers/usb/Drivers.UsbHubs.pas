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
  The USB hub class driver (USB 2.0 chapter 11, USB 3.2 chapter 10): the
  devices behind hubs, on any number of them in a chain up to USB's
  five.

  Taking a hub (an interface of class 09h): its hub descriptor is read
  (Drivers.UsbHubDescriptors: the USB 3 one from a SuperSpeed hub). A
  high speed hub that has a TT per port is switched to them (its
  interface's alternate setting 1), so full and low speed devices on
  different ports do not share one. The controller is told the device
  is a hub (UsbConfigureHub: its port count, TT think time, multiple
  TTs), a USB 3 hub its depth (SET_HUB_DEPTH: the route string's place
  it fills in for the devices behind it). Then its status change
  endpoint is read over and over (a bit per port whose status changed),
  every port's power switched on, and after the hub's power-on time
  every port looked at once.

  Looking at a port happens in the port watcher thread (Drivers.Xhci's
  RunPortWatcher, with the controller's port lock held), which a
  report of the status change endpoint wakes: CheckUsbHubTree takes a
  hub's changed ports, then goes down to the hubs behind it, so one
  pass from the root ports covers every tier. A port's status is read
  and its change bits cleared. A device whose port lost its connection,
  or saw a new one (unplugged and plugged in again in between), or was
  disabled by the hub (babble), is taken away. A port with a connection
  and no device has it set up once the connection is steady (unchanged
  for 100 ms, the debounce of USB 2.0 7.1.7.3): the port is reset (a
  warm reset for a USB 3 link that needs one), the device's speed read
  from the port, and the device enumerated by the xHCI driver
  (UsbEnumerateHubDevice: route string, root port, the translator of a
  low or full speed device behind a high speed hub). A device that
  fails is reset and tried again, three times in all (as Linux tries
  more than once); then it is not tried again until it is unplugged,
  and a device that failed while plugged in is taken away the same
  way.

  Taking a hub away takes the devices behind it away first, deepest
  first (TakeUsbHubDevicesAway, which Drivers.Xhci's UsbTakeDeviceAway
  calls). After waking from suspend to RAM the hub is set up again
  (Drivers.Xhci sets hubs up before the devices behind them): its slot
  fields, depth and port power; then each device behind it is reset on
  its port (ResetUsbHubPortAfterWaking) and set up again in place.

  Stopping the hub driver (docs/architecture/stop-and-start.md), as
  Linux's usb_hub_disconnect: the devices behind it are taken away (as
  an unplug: their drivers are told and their nodes go), its status
  pipe was closed by Drivers.UsbInterfaces, and its record is freed by
  its removal. A device behind it whose drivers stopped already (its
  controller's or its hub device's restart, which stop what is below
  them first) keeps its nodes for the device found again on the port
  (Drivers.UsbBus); the hub's first look at its ports after its start
  removes those not found again. A restart waits for that look (and the
  one at the hubs behind it) before it settles (AwaitHubPorts), so the
  devices found again claim what was held for them.

  Runtime power (docs/architecture/driver-framework-runtime-power.md,
  Drivers.UsbPower), as hub.c's: a hub device autosuspends by default
  (hub_probe's usb_enable_autosuspend, delay 0) unless
  HUB_QUIRK_DISABLE_AUTOSUSPEND names it; its interface needs remote
  wakeup. Its runtime suspend (hub_suspend) is refused while a device
  behind it is up; a Genesys hub (HUB_QUIRK_CHECK_PORT_AUTOSUSPEND) is
  not suspended with port changes pending; a USB 3 hub that wakes has
  its ports' remote wake mask set. Its resume (hub_activate's
  HUB_RESUME) looks at every port again. The port of a device behind
  it is suspended (PORT_SUSPEND, or LINK_STATE U3) and resumed as
  usb_port_suspend and usb_port_resume do; a device's remote wakeup
  (a suspend change, a USB 3 link back in U0) asks for its resume.

  Not done: a hub's own status (local power, over-current of the hub as
  a whole) is only cleared and logged; port power-off (Linux's port
  runtime power) and the USB 3 link power states U1 and U2 are not
  used; a SuperSpeedPlus hub's devices are taken as SuperSpeed (their
  port's extended status is not read).
}
unit Drivers.UsbHubs;

{$mode objfpc}

interface

uses
  Drivers.UsbCore;

procedure RegisterUsbHubDriver;
{ Looks at the changed ports of Device if it is a hub, and of every hub
  behind it. Port watcher thread, the controller's port lock held. }
procedure CheckUsbHubTree(Device: PUsbDevice);
{ Takes away every device behind the hub Device. }
procedure TakeUsbHubDevicesAway(Device: PUsbDevice);
{ The device was taken away by someone else (after waking): its hub
  forgets it, and looks at its port again. }
procedure ForgetUsbHubDevice(Device: PUsbDevice);
{ After waking: waits for a device on port Port of the hub Hub and
  resets the port; Speed is the device's. }
function ResetUsbHubPortAfterWaking(Hub: PUsbDevice; Port: LongWord; out Speed: LongWord): Boolean;
{ A line for each device behind the hub Device (none if it is no hub),
  and the hubs behind it. }
procedure WriteUsbHubSummary(Device: PUsbDevice);
{ Runtime power (Drivers.UsbPower): the port of Device, behind a hub,
  suspended (usb_port_suspend's request) or resumed (usb_port_resume up
  to check_port_resume_type: True if the device is still there,
  connected and enabled). Passive level. }
function SuspendUsbHubPort(Device: PUsbDevice): Boolean;
function ResumeUsbHubPort(Device: PUsbDevice): Boolean;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Runtime.Atomic,
  Memory.KernelHeap,
  Kernel.Scheduler,
  Drivers.UsbDescriptors,
  Drivers.UsbHubDescriptors,
  Drivers.UsbInterfaces,
  Drivers.UsbBus,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.UsbMatching,
  Drivers.UsbTopology,
  Drivers.UsbPower,
  Drivers.UsbQuirks,
  Drivers.UsbPowerRules,
  Io.RuntimePower,
  Io.RuntimePowerEngine,
  Debug.Output;

const
  { A new connection must stay for this long before the port is reset
    (looked at this often, for at most the last). }
  ConnectionStableMilliseconds = 100;
  ConnectionPollMilliseconds = 25;
  ConnectionDebounceMilliseconds = 1500;
  { A device that cannot be set up is tried this many times in all. }
  SetUpAttempts = 3;
  SetUpRetryMilliseconds = 100;
  { At least this long from switching the ports' power on until they are
    looked at (as long as the hub says, if longer). }
  MinimumPowerOnMilliseconds = 100;
  ResetPollMilliseconds = 10;
  ResetTimeoutMilliseconds = 500;
  WarmResetTimeoutMilliseconds = 1000;
  { After a reset, before the device is spoken to (TRSTRCY). }
  ResetRecoveryMilliseconds = 10;
  ReturnAfterWakingMilliseconds = 2000;
  RequestSetInterface = 11;
  RequestGetDescriptor = 6;

type
  PUsbHub = ^TUsbHub;
  TUsbHub = record
    Device: PUsbDevice;
    Description: TUsbHubDescription;
    IsSuperSpeed: Boolean;
    IsMultipleTranslator: Boolean;
    InterfaceNumber: Byte;
    { Ports whose status changed: bit N for port N, bit 0 the hub. The
      status change endpoint adds to it at dispatch level. }
    ChangedPorts: PtrUInt;
    Devices: array[1..MaximumHubPorts] of PUsbDevice;
    { The device on the port could not be set up: not tried again until
      it is unplugged. }
    PortFailed: array[1..MaximumHubPorts] of Boolean;
    { Every port was looked at once since the hub was taken (the nodes
      of devices it had before a stop and did not find again go then). }
    FirstPassDone: Boolean;
    { ... and so were those of the hubs behind it (AwaitHubPorts). }
    TreePassDone: Boolean;
    { Its interface's node; HUB_QUIRK_DISABLE_AUTOSUSPEND's hold on it
      (hub_probe's usb_autopm_get_interface_no_resume); the
      CHECK_PORT_AUTOSUSPEND quirk. }
    Node: PDeviceNode;
    HeldByQuirk: Boolean;
    CheckPortsBeforeSuspend: Boolean;
    { 1 while ports to look at hold its interface up (kick_hub_wq's
      usb_autopm_get_interface_no_resume, let go of after the pass). }
    KickHeld: PtrUInt;
  end;

function HubOf(Device: PUsbDevice): PUsbHub;
begin
  Result := PUsbHub(Device^.Hub);
end;

{ --- Requests ------------------------------------------------------------------- }

function GetPortStatus(Hub: PUsbHub; Port: LongWord; out PortStatus: TUsbHubPortStatus): Boolean;
var
  Data: array[0..3] of Byte;
begin
  Result := UsbControlTransfer(Hub^.Device, HubRequestTypePortIn, HubRequestGetStatus, 0, Port, @Data[0], 4);
  if Result then
    DecodeUsbHubPortStatus(@Data[0], PortStatus)
  else
  begin
    PortStatus.Status := 0;
    PortStatus.Change := 0;
  end;
end;

function SetPortFeature(Hub: PUsbHub; Port, Feature: LongWord): Boolean;
begin
  Result := UsbControlTransfer(Hub^.Device, HubRequestTypePortOut, HubRequestSetFeature, Feature, Port, nil, 0);
end;

function ClearPortFeature(Hub: PUsbHub; Port, Feature: LongWord): Boolean;
begin
  Result := UsbControlTransfer(Hub^.Device, HubRequestTypePortOut, HubRequestClearFeature, Feature, Port, nil, 0);
end;

{ Clears every change bit set in PortStatus. }
procedure ClearPortChanges(Hub: PUsbHub; Port: LongWord; const PortStatus: TUsbHubPortStatus);
var
  Features: TUsbHubChangeFeatures;
  Index: Integer;
begin
  UsbHubChangeFeaturesFor(PortStatus, Hub^.IsSuperSpeed, Features);
  for Index := 0 to Features.Count - 1 do
    ClearPortFeature(Hub, Port, Features.Features[Index]);
end;

procedure ReportPort(Hub: PUsbHub; Port: LongWord; What: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('usb');
  WriteUsbPortLocation(Hub^.Device, Port);
  DebugWriteLine(What);
  DebugEndMessage;
end;

procedure ReportHub(Device: PUsbDevice; What: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('usb');
  WriteUsbDeviceLocation(Device);
  DebugWriteLine(What);
  DebugEndMessage;
end;

{ Resets port Port (warm reset: a USB 3 port's BH reset) and waits for
  it to finish; True if the port is then enabled with a device, Speed
  its speed. }
function ResetPort(Hub: PUsbHub; Port: LongWord; Warm: Boolean; out Speed: LongWord): Boolean;
var
  PortStatus: TUsbHubPortStatus;
  Feature: LongWord;
  Waited: LongWord;
  Timeout: LongWord;
  Done: Word;
begin
  Speed := 0;
  Result := False;
  if Warm then
  begin
    Feature := PortFeatureWarmReset;
    Timeout := WarmResetTimeoutMilliseconds;
    Done := SuperSpeedHubPortWarmResetChange or HubPortResetChange;
  end
  else
  begin
    Feature := PortFeatureReset;
    Timeout := ResetTimeoutMilliseconds;
    Done := HubPortResetChange;
  end;
  if not SetPortFeature(Hub, Port, Feature) then
    Exit;
  Waited := 0;
  repeat
    SleepMilliseconds(ResetPollMilliseconds);
    Inc(Waited, ResetPollMilliseconds);
    if not GetPortStatus(Hub, Port, PortStatus) then
      Exit;
    if (PortStatus.Status and HubPortConnection) = 0 then
    begin
      ClearPortChanges(Hub, Port, PortStatus);
      Exit;
    end;
  until (((PortStatus.Change and Done) <> 0) and ((PortStatus.Status and HubPortReset) = 0)) or
    (Waited >= Timeout);
  { The connection change too: the reset is for the device connected
    now, so a change seen later is a new one. }
  ClearPortChanges(Hub, Port, PortStatus);
  if (PortStatus.Change and Done) = 0 then
    Exit;
  SleepMilliseconds(ResetRecoveryMilliseconds);
  if not GetPortStatus(Hub, Port, PortStatus) then
    Exit;
  Result := (PortStatus.Status and (HubPortConnection or HubPortEnable)) = (HubPortConnection or HubPortEnable);
  if Result then
    Speed := UsbHubPortSpeed(PortStatus, Hub^.IsSuperSpeed);
end;

{ Resets the port for its device: a USB 3 port whose link is stuck gets
  a warm reset, as does one a hot reset does not bring up. }
function ResetPortForDevice(Hub: PUsbHub; Port: LongWord; out Speed: LongWord): Boolean;
var
  PortStatus: TUsbHubPortStatus;
  Warm: Boolean;
begin
  Speed := 0;
  if not GetPortStatus(Hub, Port, PortStatus) then
    Exit(False);
  Warm := Hub^.IsSuperSpeed and UsbHubPortNeedsWarmReset(PortStatus);
  Result := ResetPort(Hub, Port, Warm, Speed);
  if not Result and Hub^.IsSuperSpeed and not Warm then
    Result := ResetPort(Hub, Port, True, Speed);
end;

{ Switches every port's power on and waits until it is good. }
procedure PowerPorts(Hub: PUsbHub);
var
  Port: LongWord;
  Wait: LongWord;
begin
  for Port := 1 to Hub^.Description.PortCount do
    SetPortFeature(Hub, Port, PortFeaturePower);
  Wait := Hub^.Description.PowerOnMilliseconds;
  if Wait < MinimumPowerOnMilliseconds then
    Wait := MinimumPowerOnMilliseconds;
  SleepMilliseconds(Wait);
end;

{ kick_hub_wq: ports to look at hold the hub's interface up, without a
  resume, until the watcher's pass over them (one hold at a time). Up
  to dispatch level. }
procedure KickHub(Hub: PUsbHub);
begin
  if (Hub^.Node <> nil) and (AtomicExchange(Hub^.KickHeld, 1) = 0) then
    HoldDevicePowerNoResume(Hub^.Node);
end;

{ Every port to be looked at. }
procedure MarkEveryPortChanged(Hub: PUsbHub);
begin
  AtomicOr(Hub^.ChangedPorts, ((PtrUInt(1) shl (Hub^.Description.PortCount + 1)) - 1) and not PtrUInt(1));
  KickHub(Hub);
end;

{ --- Ports ------------------------------------------------------------------------ }

{ Waits until the port's connection has stayed as it is for
  ConnectionStableMilliseconds (the debounce of USB 2.0 section 7.1.7.3,
  as Linux does it: looked at every ConnectionPollMilliseconds, its
  connection change cleared, at most ConnectionDebounceMilliseconds in
  all). True if it is then connected. }
function WaitForSteadyConnection(Hub: PUsbHub; Port: LongWord): Boolean;
var
  PortStatus: TUsbHubPortStatus;
  Waited: LongWord;
  Steady: LongWord;
  WasConnected: Boolean;
  IsConnected: Boolean;
begin
  Result := False;
  Waited := 0;
  Steady := 0;
  WasConnected := False;
  while Waited < ConnectionDebounceMilliseconds do
  begin
    if Hub^.Device^.IsGone or not GetPortStatus(Hub, Port, PortStatus) then
      Exit;
    IsConnected := (PortStatus.Status and HubPortConnection) <> 0;
    if (PortStatus.Change and HubPortConnectionChange) <> 0 then
      ClearPortFeature(Hub, Port, PortFeatureConnectionChange);
    if (IsConnected = WasConnected) and ((PortStatus.Change and HubPortConnectionChange) = 0) then
    begin
      if Steady >= ConnectionStableMilliseconds then
        Exit(IsConnected);
    end
    else
    begin
      Steady := 0;
      WasConnected := IsConnected;
    end;
    SleepMilliseconds(ConnectionPollMilliseconds);
    Inc(Waited, ConnectionPollMilliseconds);
    Inc(Steady, ConnectionPollMilliseconds);
  end;
end;

{ A port with a connection and no device: once the connection is
  steady, the port is reset and its device set up. A device that fails
  is tried again (reset and all) up to SetUpAttempts times, as Linux
  does: a device fresh from power on may not answer at first. }
procedure SetUpPortDevice(Hub: PUsbHub; Port: LongWord);
var
  Speed: LongWord;
  Attempt: Integer;
begin
  if not WaitForSteadyConnection(Hub, Port) then
    Exit;
  ReportPort(Hub, Port, ': device plugged in');
  for Attempt := 1 to SetUpAttempts do
  begin
    if Hub^.Device^.IsGone then
      Exit;
    if Attempt > 1 then
    begin
      ReportPort(Hub, Port, ': trying the device again');
      SleepMilliseconds(SetUpRetryMilliseconds);
    end;
    if not ResetPortForDevice(Hub, Port, Speed) then
      Continue;
    if not UsbChildSpeedFitsHub(Speed, Hub^.Device^.Speed) then
      Break;
    if UsbEnumerateHubDevice(Hub^.Device, Port, Speed, @Hub^.Devices[Port]) then
      Exit;
    Hub^.Devices[Port] := nil;
  end;
  Hub^.Devices[Port] := nil;
  Hub^.PortFailed[Port] := True;
  ReportPort(Hub, Port, ': the device could not be set up');
end;

procedure TakePortDeviceAway(Hub: PUsbHub; Port: LongWord; What: PChar);
begin
  if Hub^.Devices[Port] = nil then
    Exit;
  UsbTakeDeviceAway(Hub^.Devices[Port], What);
  Hub^.Devices[Port] := nil;
end;

{ hub_handle_remote_wakeup: a suspended device behind a USB 2 hub
  signaled resume (the port's suspend change), behind a USB 3 hub its
  link went back to U0. }
function IsRemoteWakeup(Hub: PUsbHub; Port: LongWord; const PortStatus: TUsbHubPortStatus): Boolean;
var
  Device: PUsbDevice;
begin
  Device := Hub^.Devices[Port];
  Result := False;
  if (Device = nil) or Device^.IsGone or not Device^.PortSuspended or (Device^.Node = nil) or
     ((PortStatus.Status and HubPortConnection) = 0) then
    Exit;
  if Hub^.IsSuperSpeed then
    Result := (((PortStatus.Change and SuperSpeedHubPortLinkStateChange) <> 0) or
      ((PortStatus.Change and HubPortSuspendChange) <> 0)) and
      (((PortStatus.Status shr SuperSpeedHubPortLinkStateShift) and SuperSpeedHubPortLinkStateMask) = SuperSpeedLinkU0)
  else
    Result := (PortStatus.Change and HubPortSuspendChange) <> 0;
end;

procedure CheckPort(Hub: PUsbHub; Port: LongWord);
var
  PortStatus: TUsbHubPortStatus;
  IsConnected: Boolean;
begin
  if not GetPortStatus(Hub, Port, PortStatus) then
    Exit;
  ClearPortChanges(Hub, Port, PortStatus);
  IsConnected := (PortStatus.Status and HubPortConnection) <> 0;
  if (PortStatus.Change and HubPortOverCurrentChange) <> 0 then
    ReportPort(Hub, Port, ': over-current');
  if IsRemoteWakeup(Hub, Port, PortStatus) then
  begin
    ReportPort(Hub, Port, ': remote wakeup');
    RequestDevicePowerResume(Hub^.Devices[Port]^.Node);
  end;
  if Hub^.Devices[Port] <> nil then
  begin
    if not IsConnected then
      TakePortDeviceAway(Hub, Port, ': device unplugged')
    else if (PortStatus.Change and HubPortConnectionChange) <> 0 then
      TakePortDeviceAway(Hub, Port, ': device unplugged and plugged in again')
    else if (PortStatus.Status and HubPortEnable) = 0 then
    begin
      TakePortDeviceAway(Hub, Port, ': its port was disabled, device taken away');
      Hub^.PortFailed[Port] := True;
    end;
  end;
  if not IsConnected or ((PortStatus.Change and HubPortConnectionChange) <> 0) then
    Hub^.PortFailed[Port] := False;
  if IsConnected and (Hub^.Devices[Port] = nil) and not Hub^.PortFailed[Port] then
    SetUpPortDevice(Hub, Port);
end;

{ The hub's own status: its change bits cleared and said. }
procedure CheckHubStatus(Hub: PUsbHub);
const
  HubLocalPowerChange = $0001;
  HubOverCurrentChange = $0002;
var
  Data: array[0..3] of Byte;
  Change: Word;
begin
  if not UsbControlTransfer(Hub^.Device, HubRequestTypeHubIn, HubRequestGetStatus, 0, 0, @Data[0], 4) then
    Exit;
  Change := Data[2] or (Word(Data[3]) shl 8);
  if (Change and HubLocalPowerChange) <> 0 then
    UsbControlTransfer(Hub^.Device, HubRequestTypeHubOut, HubRequestClearFeature, HubFeatureLocalPowerChange, 0,
      nil, 0);
  if (Change and HubOverCurrentChange) <> 0 then
  begin
    UsbControlTransfer(Hub^.Device, HubRequestTypeHubOut, HubRequestClearFeature, HubFeatureOverCurrentChange, 0,
      nil, 0);
    ReportHub(Hub^.Device, ': hub over-current');
  end;
end;

procedure CheckHubTreeHeld(Device: PUsbDevice); forward;

procedure CheckUsbHubTree(Device: PUsbDevice);
var
  Hub: PUsbHub;
  Kicked: Boolean;
begin
  if (Device = nil) or Device^.IsGone or (Device^.Hub = nil) then
    Exit;
  Hub := HubOf(Device);
  { A hub suspended at runtime is left alone (so is everything behind
    it, suspended before it): its remote wakeup resumes it, and its
    resume has every port looked at. One with ports to look at is asked
    to resume (hub_event's usb_autopm_get_interface, here not waited
    for: the caller holds the port lock) and looked at on the next pass.
    One that is up stays up meanwhile. }
  if (Device^.Node <> nil) and not HoldDevicePowerIfActive(Device^.Node) then
  begin
    if (Hub^.Node <> nil) and (AtomicLoad(Hub^.KickHeld) <> 0) then
      RequestDevicePowerResume(Hub^.Node);
    Exit;
  end;
  { The kick's hold is this pass's now; changes from here on take a new
    one. }
  Kicked := AtomicExchange(Hub^.KickHeld, 0) <> 0;
  CheckHubTreeHeld(Device);
  if Kicked then
    ReleaseDevicePower(Hub^.Node);
  if Device^.Node <> nil then
    ReleaseDevicePower(Device^.Node);
end;

procedure CheckHubTreeHeld(Device: PUsbDevice);
var
  Hub: PUsbHub;
  Changed: PtrUInt;
  Port: LongWord;
begin
  if (Device = nil) or Device^.IsGone or (Device^.Hub = nil) then
    Exit;
  Hub := HubOf(Device);
  Changed := AtomicExchange(Hub^.ChangedPorts, 0);
  if (Changed and 1) <> 0 then
    CheckHubStatus(Hub);
  for Port := 1 to Hub^.Description.PortCount do
  begin
    if Device^.IsGone then
      Exit;
    if (Changed and (PtrUInt(1) shl Port)) <> 0 then
      CheckPort(Hub, Port);
    { Failed while plugged in (a transfer that could not be taken off
      its endpoint): taken away here, where no lock of its class
      drivers is held, and left alone until unplugged. }
    if (Hub^.Devices[Port] <> nil) and Hub^.Devices[Port]^.IsGone then
    begin
      TakePortDeviceAway(Hub, Port, ': device failed, taken away');
      Hub^.PortFailed[Port] := True;
    end;
    { Asked to be set up afresh (UsbEnumerateDeviceAgain). }
    if (Hub^.Devices[Port] <> nil) and Hub^.Devices[Port]^.EnumerateAgain then
    begin
      TakePortDeviceAway(Hub, Port, ': device taken away to be set up again (a better driver wants it)');
      Hub^.PortFailed[Port] := False;
      SetUpPortDevice(Hub, Port);
    end;
  end;
  if not Hub^.FirstPassDone and ((Changed and not PtrUInt(1)) <> 0) then
  begin
    Hub^.FirstPassDone := True;
    if Device^.Node <> nil then
      RemoveDetachedUsbNodes(Device^.Node);
  end;
  for Port := 1 to Hub^.Description.PortCount do
    if Hub^.Devices[Port] <> nil then
      CheckUsbHubTree(Hub^.Devices[Port]);
  if Hub^.FirstPassDone and (Device^.Hub = Hub) then
    Hub^.TreePassDone := True;
end;

procedure TakeUsbHubDevicesAway(Device: PUsbDevice);
var
  Hub: PUsbHub;
  Port: LongWord;
begin
  Hub := HubOf(Device);
  if Hub = nil then
    Exit;
  for Port := 1 to Hub^.Description.PortCount do
    TakePortDeviceAway(Hub, Port, ': device taken away with its hub');
end;

procedure ForgetUsbHubDevice(Device: PUsbDevice);
var
  Hub: PUsbHub;
begin
  if (Device^.Parent = nil) or (Device^.Parent^.Hub = nil) then
    Exit;
  Hub := HubOf(Device^.Parent);
  if (Device^.ParentPort < 1) or (Device^.ParentPort > Hub^.Description.PortCount) or
     (Hub^.Devices[Device^.ParentPort] <> Device) then
    Exit;
  Hub^.Devices[Device^.ParentPort] := nil;
  AtomicOr(Hub^.ChangedPorts, PtrUInt(1) shl Device^.ParentPort);
  KickHub(Hub);
  UsbWakePortWatcher(Device^.Parent);
end;

function ResetUsbHubPortAfterWaking(Hub: PUsbDevice; Port: LongWord; out Speed: LongWord): Boolean;
var
  State: PUsbHub;
  PortStatus: TUsbHubPortStatus;
  Waited: LongWord;
begin
  Speed := 0;
  Result := False;
  if (Hub = nil) or Hub^.IsGone or (Hub^.Hub = nil) then
    Exit;
  State := HubOf(Hub);
  Waited := 0;
  while not GetPortStatus(State, Port, PortStatus) or ((PortStatus.Status and HubPortConnection) = 0) do
  begin
    if Waited >= ReturnAfterWakingMilliseconds then
      Exit;
    SleepMilliseconds(ResetPollMilliseconds);
    Inc(Waited, ResetPollMilliseconds);
  end;
  Result := ResetPortForDevice(State, Port, Speed);
end;

{ --- Taking a hub ----------------------------------------------------------------- }

procedure HandleStatusChange(Device: PUsbDevice; Data: PByte; Length: LongWord; Context: Pointer);
var
  Bits: PtrUInt;
begin
  if Length = 0 then
    Exit;
  Bits := Data[0];
  if Length > 1 then
    Bits := Bits or (PtrUInt(Data[1]) shl 8);
  AtomicOr(PUsbHub(Context)^.ChangedPorts, Bits);
  KickHub(PUsbHub(Context));
  UsbWakePortWatcher(Device);
end;

function ReadHubDescriptor(Hub: PUsbHub): Boolean;
var
  Data: array[0..UsbHubDescriptorMaximum - 1] of Byte;
  DescriptorType: Word;
  Length: Word;
begin
  FillMemory(@Data, SizeOf(Data), 0);
  if Hub^.IsSuperSpeed then
  begin
    DescriptorType := UsbDescriptorSuperSpeedHub;
    Length := UsbSuperSpeedHubDescriptorLength;
  end
  else
  begin
    DescriptorType := UsbDescriptorHub;
    Length := UsbHubDescriptorMaximum;
  end;
  Result := UsbControlTransfer(Hub^.Device, HubRequestTypeHubIn, RequestGetDescriptor, DescriptorType shl 8, 0,
      @Data[0], Length) and
    ParseUsbHubDescriptor(@Data[0], Length, Hub^.IsSuperSpeed, Hub^.Description);
end;

{ A high speed hub with a TT per port (device protocol 2) is switched to
  them: its interface's alternate setting 1. }
procedure SelectMultipleTranslators(Hub: PUsbHub; UsbInterface: PUsbInterfaceInfo);
const
  ProtocolMultipleTranslators = 2;
begin
  Hub^.IsMultipleTranslator := False;
  if (Hub^.Device^.Speed <> UsbSpeedHigh) or
     (Hub^.Device^.DeviceDescriptor[6] <> ProtocolMultipleTranslators) or (UsbInterface^.SettingCount < 2) then
    Exit;
  Hub^.IsMultipleTranslator := UsbControlTransfer(Hub^.Device, $01, RequestSetInterface, 1,
    UsbInterface^.Number, nil, 0);
end;

{ What the controller and a USB 3 hub are told before its ports are
  used, at first and after waking. }
function PrepareHub(Hub: PUsbHub): Boolean;
begin
  Result := UsbConfigureHub(Hub^.Device, Hub^.Description.PortCount, Hub^.Description.ThinkTime,
    Hub^.IsMultipleTranslator);
  if not Result then
  begin
    ReportHub(Hub^.Device, ': the controller did not take it as a hub');
    Exit;
  end;
  if Hub^.IsSuperSpeed then
  begin
    Result := UsbControlTransfer(Hub^.Device, HubRequestTypeHubOut, HubRequestSetHubDepth, Hub^.Device^.Depth, 0,
      nil, 0);
    if not Result then
      ReportHub(Hub^.Device, ': the hub did not take its depth');
  end;
end;

procedure ResumeHub(Device: PUsbDevice; Context: Pointer);
var
  Hub: PUsbHub;
  Interface0: PUsbInterfaceInfo;
begin
  Hub := PUsbHub(Context);
  if Hub^.IsMultipleTranslator then
  begin
    Interface0 := FindUsbInterface(Device^.Interfaces, Hub^.InterfaceNumber);
    if Interface0 <> nil then
      SelectMultipleTranslators(Hub, Interface0);
  end;
  if not PrepareHub(Hub) then
    Exit;
  PowerPorts(Hub);
  MarkEveryPortChanged(Hub);
end;

procedure ReportNewHub(Hub: PUsbHub);
begin
  DebugBeginMessage;
  DebugWriteTag('usb');
  WriteUsbDeviceLocation(Hub^.Device);
  DebugWrite(': hub, ');
  DebugWriteDecimal(Hub^.Description.PortCount);
  if Hub^.IsSuperSpeed then
    DebugWrite(' ports, USB 3')
  else
    DebugWrite(' ports, USB 2');
  if Hub^.Description.DeclaredPortCount > Hub^.Description.PortCount then
  begin
    DebugWrite(' (');
    DebugWriteDecimal(Hub^.Description.DeclaredPortCount);
    DebugWrite(' declared)');
  end;
  if Hub^.IsMultipleTranslator then
    DebugWrite(', a TT per port')
  else if Hub^.Device^.Speed = UsbSpeedHigh then
    DebugWrite(', one TT');
  if Hub^.Description.PowerSwitching = HubPowerSwitchingIndividual then
    DebugWrite(', power per port')
  else if Hub^.Description.PowerSwitching = HubPowerSwitchingGanged then
    DebugWrite(', ganged power');
  DebugWrite(', depth ');
  DebugWriteDecimal(Hub^.Device^.Depth);
  DebugWriteLine('');
  DebugEndMessage;
end;

{ hub_probe's runtime power: the hub device's delay 0 (unless
  negative) and its autosuspend on; the interface needs remote wakeup;
  the quirks. }
procedure SetUpHubRuntimePower(Hub: PUsbHub);
var
  Quirks: LongWord;
  Delay: LongInt;
begin
  Hub^.Node := Hub^.Device^.ProbingNode;
  Delay := UsbDevicePowerDelay(Hub^.Device);
  if (Hub^.Device^.Node <> nil) and (Delay >= 0) then
    SetDevicePowerDelay(Hub^.Device^.Node, UsbHubAutosuspendDelay(Delay));
  UsbEnableAutosuspend(Hub^.Device);
  UsbInterfaceNeedsRemoteWakeup(Hub^.Device, True);
  Quirks := UsbHubQuirks(UsbDeviceVendor(Hub^.Device), UsbDeviceProduct(Hub^.Device));
  Hub^.CheckPortsBeforeSuspend := (Quirks and UsbQuirkHubCheckPortAutosuspend) <> 0;
  if ((Quirks and UsbQuirkHubDisableAutosuspend) <> 0) and (Hub^.Node <> nil) then
  begin
    HoldDevicePowerNoResume(Hub^.Node);
    Hub^.HeldByQuirk := True;
  end;
end;

function ProbeUsbHub(Device: PUsbDevice; UsbInterface: PUsbInterfaceInfo): Boolean;
var
  Hub: PUsbHub;
  Endpoint: TUsbEndpointInfo;
begin
  Result := False;
  if (UsbInterface^.InterfaceClass <> UsbClassHub) or (Device^.Hub <> nil) then
    Exit;
  if Device^.Depth >= MaximumHubDepth then
  begin
    ReportHub(Device, ': hub too deep (five hubs in a chain at most): its ports are not used');
    Exit;
  end;
  if not FindUsbEndpoint(UsbInterface^, UsbTransferInterrupt, True, Endpoint) then
    Exit;
  Hub := PUsbHub(AllocateZeroedKernelMemory(SizeOf(TUsbHub)));
  if Hub = nil then
    Exit;
  Hub^.Device := Device;
  Hub^.InterfaceNumber := UsbInterface^.Number;
  Hub^.IsSuperSpeed := UsbSpeedIsSuper(Device^.Speed);
  if not ReadHubDescriptor(Hub) then
  begin
    ReportHub(Device, ': hub descriptor not read or not understood');
    FreeKernelMemory(Hub);
    Exit;
  end;
  SelectMultipleTranslators(Hub, UsbInterface);
  if not PrepareHub(Hub) then
  begin
    FreeKernelMemory(Hub);
    Exit;
  end;
  { The record is the device's from here on (kept with it, as the
    device's own record is: the controller's in the ledger). }
  Device^.Hub := Hub;
  if UsbControllerNode(Device) <> nil then
    SetKernelMemoryOwner(Hub, UsbControllerNode(Device)^.Id);
  if not UsbStartInterruptIn(Device, Endpoint.Address, Endpoint.MaximumPacket, Endpoint.Interval,
       @HandleStatusChange, Hub) then
  begin
    ReportHub(Device, ': its status change endpoint could not be read');
    Device^.Hub := nil;
    FreeKernelMemory(Hub);
    Exit;
  end;
  UsbAddResumeHandler(Device, @ResumeHub, Hub);
  UsbSetInterfaceContext(Device, Hub);
  SetUpHubRuntimePower(Hub);
  ReportNewHub(Hub);
  PowerPorts(Hub);
  MarkEveryPortChanged(Hub);
  Result := True;
end;

{ --- Runtime power ------------------------------------------------------------ }

function PortIsSuspended(Hub: PUsbHub; const PortStatus: TUsbHubPortStatus): Boolean;
begin
  if Hub^.IsSuperSpeed then
    Result := ((PortStatus.Status shr SuperSpeedHubPortLinkStateShift) and SuperSpeedHubPortLinkStateMask) =
      SuperSpeedLinkU3
  else
    Result := (PortStatus.Status and HubPortSuspend) <> 0;
end;

function SuspendUsbHubPort(Device: PUsbDevice): Boolean;
var
  Hub: PUsbHub;
begin
  Result := False;
  if (Device^.Parent = nil) or (Device^.Parent^.Hub = nil) then
    Exit;
  Hub := HubOf(Device^.Parent);
  { see 7.1.7.6 }
  if Hub^.IsSuperSpeed then
    Result := SetPortFeature(Hub, Device^.ParentPort or SuperSpeedLinkStateU3Index, PortFeatureLinkState)
  else
    Result := SetPortFeature(Hub, Device^.ParentPort, PortFeatureSuspend);
end;

function ResumeUsbHubPort(Device: PUsbDevice): Boolean;
var
  Hub: PUsbHub;
  Port: LongWord;
  PortStatus: TUsbHubPortStatus;
  Ok: Boolean;
begin
  Result := False;
  if (Device^.Parent = nil) or (Device^.Parent^.Hub = nil) then
    Exit;
  Hub := HubOf(Device^.Parent);
  Port := Device^.ParentPort;
  { Skip the initial Clear-Suspend step for a remote wakeup. }
  Ok := GetPortStatus(Hub, Port, PortStatus);
  if not Ok or PortIsSuspended(Hub, PortStatus) then
  begin
    { see 7.1.7.7 }
    if Hub^.IsSuperSpeed then
      Ok := SetPortFeature(Hub, Port or SuperSpeedLinkStateU0Index, PortFeatureLinkState)
    else
      Ok := ClearPortFeature(Hub, Port, PortFeatureSuspend);
    if not Ok then
      Exit;
    { drive resume for USB_RESUME_TIMEOUT msec }
    SleepMilliseconds(UsbResumeTimeoutMilliseconds);
    Ok := GetPortStatus(Hub, Port, PortStatus);
  end;
  { SuspendCleared: }
  if not Ok then
    Exit;
  if Hub^.IsSuperSpeed then
  begin
    if (PortStatus.Change and SuperSpeedHubPortLinkStateChange) <> 0 then
      ClearPortFeature(Hub, Port, PortFeatureLinkStateChange);
  end
  else if (PortStatus.Change and HubPortSuspendChange) <> 0 then
    ClearPortFeature(Hub, Port, PortFeatureSuspendChange);
  { TRSMRCY = 10 msec }
  SleepMilliseconds(UsbResumeRecoveryMilliseconds);
  { check_port_resume_type: still connected (no new connection) and
    enabled; an enable change cleared. }
  if (PortStatus.Change and HubPortEnableChange) <> 0 then
    ClearPortFeature(Hub, Port, PortFeatureEnableChange);
  Result := ((PortStatus.Status and HubPortConnection) <> 0) and ((PortStatus.Status and HubPortEnable) <> 0) and
    ((PortStatus.Change and HubPortConnectionChange) = 0) and not PortIsSuspended(Hub, PortStatus);
end;

{ hub_suspend, Node the hub's interface. }
function SuspendHubAtRuntime(Node: PDeviceNode): TRuntimePowerAnswer;
var
  Hub: PUsbHub;
  Device: PUsbDevice;
  Port: LongWord;
  Behind: PUsbDevice;
  PortStatus: TUsbHubPortStatus;
begin
  Hub := PUsbHub(Node^.DriverContext);
  if (Hub = nil) or (Hub^.Device = nil) then
    Exit(RuntimePowerDone);
  Device := Hub^.Device;
  { Children aren't suspended yet: not now. }
  for Port := 1 to Hub^.Description.PortCount do
  begin
    Behind := Hub^.Devices[Port];
    if (Behind <> nil) and not Behind^.IsGone and not Behind^.PortSuspended then
      Exit(RuntimePowerBusy);
  end;
  { check if there are changes pending on hub ports }
  if Device^.DoRemoteWakeup and Hub^.CheckPortsBeforeSuspend then
    for Port := 1 to Hub^.Description.PortCount do
      if GetPortStatus(Hub, Port, PortStatus) and (PortStatus.Change <> 0) then
        Exit(RuntimePowerBusy);
  { Enable hub to send remote wakeup for all ports. }
  if Hub^.IsSuperSpeed and Device^.DoRemoteWakeup then
    for Port := 1 to Hub^.Description.PortCount do
      SetPortFeature(Hub, Port or PortRemoteWakeOnConnect or PortRemoteWakeOnDisconnect or
        PortRemoteWakeOnOverCurrent, PortFeatureRemoteWakeMask);
  Result := RuntimePowerDone;
end;

{ hub_resume: hub_activate(HUB_RESUME) looks at every port. }
function ResumeHubAtRuntime(Node: PDeviceNode): TRuntimePowerAnswer;
var
  Hub: PUsbHub;
begin
  Hub := PUsbHub(Node^.DriverContext);
  if (Hub <> nil) and (Hub^.Device <> nil) and not Hub^.Device^.IsGone then
  begin
    MarkEveryPortChanged(Hub);
    UsbWakePortWatcher(Hub^.Device);
  end;
  Result := RuntimePowerDone;
end;

procedure WriteUsbHubSummary(Device: PUsbDevice);
var
  Hub: PUsbHub;
  Port: LongWord;
begin
  if Device^.Hub = nil then
    Exit;
  Hub := HubOf(Device);
  for Port := 1 to Hub^.Description.PortCount do
  begin
    if (Hub^.Devices[Port] = nil) and not Hub^.PortFailed[Port] then
      Continue;
    DebugBeginMessage;
    DebugWriteTag('usb');
    WriteUsbPortLocation(Device, Port);
    DebugWrite(':');
    if Hub^.Devices[Port] <> nil then
      WriteUsbDeviceIdentity(Hub^.Devices[Port])
    else
      DebugWrite(' its device could not be set up');
    DebugWriteLine('');
    DebugEndMessage;
    if Hub^.Devices[Port] <> nil then
      WriteUsbHubSummary(Hub^.Devices[Port]);
  end;
end;

{ --- Stopping ------------------------------------------------------------------- }

{ The device's drivers stopped already (its nodes are not started):
  taken away by a stop of what is above it, its nodes kept. }
function DriversStopped(Device: PUsbDevice): Boolean;
begin
  Result := (Device^.Node <> nil) and (Device^.Node^.State <> DeviceStateStarted) and
    (Device^.Node^.State <> DeviceStateStarting);
end;

{ Marks the devices behind the hub (and behind hubs behind it) whose
  drivers stopped. }
procedure MarkStoppedDevicesBehind(Hub: PUsbHub);
var
  Port: LongWord;
  Behind: PUsbDevice;
begin
  for Port := 1 to Hub^.Description.PortCount do
  begin
    Behind := Hub^.Devices[Port];
    if Behind = nil then
      Continue;
    if DriversStopped(Behind) then
      Behind^.KeepsNodes := True;
    if Behind^.Hub <> nil then
      MarkStoppedDevicesBehind(HubOf(Behind));
  end;
end;

{ Under the controller's port lock (Drivers.UsbInterfaces). }
function StopUsbHub(Device: PUsbDevice; UsbInterface: PUsbInterfaceInfo; Context: Pointer;
  Reason: TDeviceStopReason): Boolean;
var
  Hub: PUsbHub;
  Port: LongWord;
begin
  Result := True;
  Hub := PUsbHub(Context);
  if (Hub = nil) or (Device^.Hub <> Hub) then
    Exit;
  { hub_disconnect's usb_autopm_put_interface for the quirk's hold. }
  if Hub^.HeldByQuirk and (Hub^.Node <> nil) then
    ReleaseDevicePowerNoIdle(Hub^.Node);
  Hub^.HeldByQuirk := False;
  if (Hub^.Node <> nil) and (AtomicExchange(Hub^.KickHeld, 0) <> 0) then
    ReleaseDevicePowerNoIdle(Hub^.Node);
  MarkStoppedDevicesBehind(Hub);
  for Port := 1 to Hub^.Description.PortCount do
    TakePortDeviceAway(Hub, Port, ': device taken away (its hub''s driver stops)');
  Device^.Hub := nil;
end;

const
  HubPassWaitMilliseconds = 10000;
  HubPassPollMilliseconds = 10;

{ The hub's node started again in a restart: its first port pass (the
  port watcher's) is waited for, under no lock of the device manager's. }
procedure AwaitHubPorts(Node: PDeviceNode);
var
  Device: PUsbDevice;
  Waited: QWord;
  Done: Boolean;
begin
  Device := UsbDeviceOfNode(Node);
  if Device = nil then
    Exit;
  UsbWakePortWatcher(Device);
  Waited := 0;
  repeat
    UsbAcquirePortLock(Device);
    Done := Device^.IsTakenAway or (Device^.Hub = nil) or HubOf(Device)^.TreePassDone;
    UsbReleasePortLock(Device);
    if Done then
      Exit;
    SleepMilliseconds(HubPassPollMilliseconds);
    Inc(Waited, HubPassPollMilliseconds);
  until Waited >= HubPassWaitMilliseconds;
end;

procedure RemoveUsbHub(Device: PUsbDevice; Context: Pointer);
begin
  if Context <> nil then
    FreeKernelMemory(Context);
end;

var
  HubMatches: array[0..2] of TDeviceMatch;
  HubDriver: TDriverDescription;

{ Linux's hub_id_table without its quirk entries: a hub device, a hub
  interface. }
procedure RegisterUsbHubDriver;
begin
  HubMatches[0] := UsbDeviceClassMatch(UsbClassHub, MatchAny, MatchAny, nil);
  HubMatches[1] := UsbInterfaceClassMatch(UsbClassHub, MatchAny, MatchAny, nil);
  HubMatches[2] := EndOfMatches;
  RegisterUsbInterfaceDriver(HubDriver, 'hub', @HubMatches[0], @ProbeUsbHub);
  SetUsbInterfaceDriverStop(HubDriver, @StopUsbHub, @RemoveUsbHub);
  HubDriver.AwaitChildren := @AwaitHubPorts;
  { hub_driver's supports_autosuspend, suspend and resume. }
  HubDriver.Flags := HubDriver.Flags or DriverFlagUsbSupportsAutosuspend;
  HubDriver.RuntimeSuspend := @SuspendHubAtRuntime;
  HubDriver.RuntimeResume := @ResumeHubAtRuntime;
end;

end.
