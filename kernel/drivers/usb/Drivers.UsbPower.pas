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
  USB selective suspend: the USB bus's runtime power routines
  (Io.RuntimePower), as Linux's drivers/usb/core/driver.c and hub.c
  (docs/architecture/driver-framework-runtime-power.md).

  A device's node takes part from the moment it is made (usb_new_device):
  set active, its delay usb.autosuspend's (CONFIG_USB_AUTOSUSPEND_DELAY,
  2 s; -1 never), enabled, and forbidden: no device autosuspends unless
  its policy is set to allow it (Linux's power/control "auto", here
  power.runtime.auto= or Device Manager), except a hub, whose driver
  allows it (hub_probe's usb_enable_autosuspend). The enumeration holds
  it until its interfaces were offered to their drivers.

  An interface's node has no routines of its own (pm_runtime_no_callbacks):
  bound to a driver it is set active, and enabled only if the driver
  supports autosuspend (DriverFlagUsbSupportsAutosuspend, Linux's
  supports_autosuspend); an interface bound to any other driver keeps its
  device up, as in Linux. An unbound interface is suspended.

  A device's runtime suspend (usb_runtime_suspend): autosuspend_check
  (Drivers.UsbPowerRules: an interface in use is busy, remote wakeup
  needed but not there refuses), then its interfaces' drivers' suspend
  routines last to first (usb_suspend_both), then the device itself
  (usb_port_suspend): its remote wakeup armed if an interface needs it
  (a device: SET_FEATURE(DEVICE_REMOTE_WAKEUP); SuperSpeed: interface 0's
  FUNCTION_SUSPEND with RW and LP), its interrupt pipes stopped, its port
  suspended (a root port to U3 by Drivers.Xhci, a hub port by
  Drivers.UsbHubs) and 10 ms for the device to get there. Any failure
  undoes what was done and answers busy, as Linux's -EBUSY.

  A device's runtime resume (usb_runtime_resume): its port resumed
  (resume signaling for USB_RESUME_TIMEOUT, then TRSMRCY; a remote
  wakeup's resume skips the first step), finish_port_resume (its status
  read, its remote wakeup disarmed), its pipes restarted, then its
  interfaces' drivers' resume routines first to last. A device that does
  not come back is set up afresh (hub_port_logical_disconnect: the port
  watcher takes it away and enumerates it again).

  Kept apart from Linux on purpose:
  - a device with USB_QUIRK_RESET_RESUME is never autosuspended (Linux
    resets it on resume, through usb_reset_and_verify_device, when every
    driver has a reset_resume routine); and a resume whose GET_STATUS
    fails sets the device up afresh rather than trying a reset resume;
  - the AMD remote wakeup quirk list (Yangtze and Taishan chipsets only)
    is not applied, and nor are LPM, LTM and port power-off;
  - a device that resumed after its controller lost its state (set up
    again in place by Drivers.Xhci) skips the port resume;
  - USB devices never stay suspended across system sleep (no
    direct_complete: Linux's usb_dev_prepare answers 0 too).
}
unit Drivers.UsbPower;

{$mode objfpc}

interface

uses
  Io.DeviceNodes,
  Drivers.UsbCore;

{ The USB bus's runtime power routines registered (at the USB drivers'
  registration, before any node is made). }
procedure RegisterUsbRuntimePower;
{ Drivers.UsbBus, for a device's node just made (Reused: one kept from
  before a stop, taken again) and before it is offered: it takes part,
  and is held until FinishUsbDevicePowerSetUp. }
procedure PrepareUsbDeviceNodePower(Device: PUsbDevice; Reused: Boolean);
{ ... an interface's node: no routines of its own. }
procedure PrepareUsbInterfaceNodePower(Node: PDeviceNode);
{ After its interfaces were offered (usb_new_device's
  pm_runtime_put_sync_autosuspend). }
procedure FinishUsbDevicePowerSetUp(Device: PUsbDevice);

{ usb_enable_autosuspend, usb_disable_autosuspend (the device's policy). }
procedure UsbEnableAutosuspend(Device: PUsbDevice);
procedure UsbDisableAutosuspend(Device: PUsbDevice);
{ From a probe: the interface being probed needs remote wakeup while the
  device is suspended (intf->needs_remote_wakeup). }
procedure UsbInterfaceNeedsRemoteWakeup(Device: PUsbDevice; Needs: Boolean);
{ The delay a device's node got: usb.autosuspend's, milliseconds. }
function UsbDevicePowerDelay(Device: PUsbDevice): LongInt;
function UsbDeviceVendor(Device: PUsbDevice): Word;
function UsbDeviceProduct(Device: PUsbDevice): Word;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Runtime.Text,
  Kernel.Options,
  Kernel.Scheduler,
  Io.RuntimePower,
  Io.RuntimePowerEngine,
  Drivers.UsbDescriptors,
  Drivers.UsbTopology,
  Drivers.UsbQuirks,
  Drivers.UsbPowerRules,
  Drivers.UsbHubs,
  Drivers.UsbBus,
  Debug.Output;

var
  AutosuspendDelay: LongInt = UsbAutosuspendDelaySeconds * 1000;

function UsbDeviceVendor(Device: PUsbDevice): Word;
begin
  Result := Device^.DeviceDescriptor[8] or (Word(Device^.DeviceDescriptor[9]) shl 8);
end;

function UsbDeviceProduct(Device: PUsbDevice): Word;
begin
  Result := Device^.DeviceDescriptor[10] or (Word(Device^.DeviceDescriptor[11]) shl 8);
end;

function UsbDevicePowerDelay(Device: PUsbDevice): LongInt;
begin
  Result := AutosuspendDelay;
end;

{ usbcore.autosuspend: seconds, -1 for never. }
procedure ReadAutosuspendOption;
var
  Text: array[0..15] of Char;
  Index: Integer;
  Seconds: LongInt;
  Negative: Boolean;
begin
  if not GetKernelOptionValue('usb.autosuspend', @Text[0], SizeOf(Text)) then
    Exit;
  Index := 0;
  Negative := Text[0] = '-';
  if Negative then
    Index := 1;
  Seconds := 0;
  if not (Text[Index] in ['0'..'9']) then
    Exit;
  while (Text[Index] in ['0'..'9']) and (Seconds < 1000000) do
  begin
    Seconds := Seconds * 10 + Ord(Text[Index]) - Ord('0');
    Inc(Index);
  end;
  if Negative then
    Seconds := -Seconds;
  AutosuspendDelay := UsbDeviceAutosuspendDelay(Seconds);
end;

{ The quirks of usb_detect_quirks and usb_detect_interface_quirks. }
function DeviceQuirks(Device: PUsbDevice): LongWord;
var
  Index: Integer;
  UsbInterface: PUsbInterfaceInfo;
begin
  Result := UsbDeviceQuirks(UsbDeviceVendor(Device), UsbDeviceProduct(Device), False);
  for Index := 0 to Device^.Interfaces.InterfaceCount - 1 do
  begin
    UsbInterface := @Device^.Interfaces.Interfaces[Index];
    Result := Result or UsbInterfaceQuirks(UsbDeviceVendor(Device), UsbInterface^.InterfaceClass,
      UsbInterface^.Subclass, UsbInterface^.Protocol);
  end;
end;

procedure PrepareUsbDeviceNodePower(Device: PUsbDevice; Reused: Boolean);
var
  Node: PDeviceNode;
  Rec: TRuntimePowerRecord;
begin
  Node := Device^.Node;
  if Node = nil then
    Exit;
  Device^.Quirks := DeviceQuirks(Device);
  ReadRuntimePowerRecord(Node, Rec);
  if not Reused or (Rec.DisableDepth > 0) then
  begin
    { usb_new_device: set active, held without a resume, the
      autosuspend delay used, enabled, and forbidden. }
    SetDevicePowerActive(Node);
    HoldDevicePowerNoResume(Node);
    SetDevicePowerDelay(Node, AutosuspendDelay);
    EnableDevicePower(Node);
    if not Reused then
      ForbidDevicePowerDown(Node);
  end
  else
    HoldDevicePowerNoResume(Node);
end;

procedure PrepareUsbInterfaceNodePower(Node: PDeviceNode);
begin
  { usb_set_configuration's pm_runtime_no_callbacks. }
  SetDevicePowerNoCallbacks(Node);
end;

procedure FinishUsbDevicePowerSetUp(Device: PUsbDevice);
begin
  if Device^.Node <> nil then
    ReleaseDevicePower(Device^.Node);
end;

procedure UsbEnableAutosuspend(Device: PUsbDevice);
begin
  if Device^.Node <> nil then
    AllowDevicePowerDown(Device^.Node);
end;

procedure UsbDisableAutosuspend(Device: PUsbDevice);
begin
  if Device^.Node <> nil then
    ForbidDevicePowerDown(Device^.Node);
end;

procedure UsbInterfaceNeedsRemoteWakeup(Device: PUsbDevice; Needs: Boolean);
var
  Index: LongInt;
begin
  if Device^.ProbingNode = nil then
    Exit;
  Index := Device^.ProbingNode^.BusIndex;
  if (Index >= 0) and (Index < MaximumUsbInterfaces) then
    Device^.InterfaceNeedsRemoteWakeup[Index] := Needs;
end;

{ --- The checks ------------------------------------------------------------- }

function IsInterfaceNode(Node: PDeviceNode): Boolean;
begin
  Result := Node^.Usb.IsInterface;
end;

{ autosuspend_check, DoRemoteWakeup its answer for the device. }
function CheckDevice(Device: PUsbDevice; out DoRemoteWakeup: Boolean): TUsbAutosuspendAnswer;
var
  Facts: TUsbAutosuspendDevice;
  States: array[0..MaximumUsbInterfaces - 1] of TUsbInterfacePowerState;
  Count: Integer;
  Index: Integer;
  Node: PDeviceNode;
  Rec: TRuntimePowerRecord;
  Attributes: Byte;
begin
  Facts.Gone := Device^.IsGone or Device^.IsTakenAway;
  Facts.Quirks := 0;
  if (Device^.Quirks and UsbQuirkResetResume) <> 0 then
    Facts.Quirks := UsbAutosuspendQuirkResetResume;
  Attributes := 0;
  if (Device^.Configuration <> nil) and (Device^.ConfigurationLength > 7) then
    Attributes := Device^.Configuration[7];
  Facts.CanWake := UsbDeviceCanWake(Attributes, Device^.Quirks, UsbQuirkIgnoreRemoteWakeup);
  { xHCI receives its root ports' wakeups (cant_recv_wakeups is a
    Renesas R-Car USB 2 host's). }
  Facts.OnRootPortWithoutWakeups := False;
  Facts.StreamsOpen := UsbDeviceStreamsOpen(Device);
  Count := Device^.Interfaces.InterfaceCount;
  if Count > MaximumUsbInterfaces then
    Count := MaximumUsbInterfaces;
  for Index := 0 to Count - 1 do
  begin
    States[Index].RuntimeEnabled := False;
    States[Index].UsageCount := 0;
    States[Index].NeedsRemoteWakeup := Device^.InterfaceNeedsRemoteWakeup[Index];
    { No reset_resume routines here: a RESET_RESUME device is not
      autosuspended (see above). }
    States[Index].DriverHasResetResume := False;
    Node := Device^.InterfaceNodes[Index];
    if Node = nil then
      Continue;
    ReadRuntimePowerRecord(Node, Rec);
    States[Index].RuntimeEnabled := Rec.DisableDepth = 0;
    States[Index].UsageCount := Rec.UsageCount;
  end;
  Result := CheckUsbAutosuspend(Facts, States, Count, DoRemoteWakeup);
end;

{ --- Suspend and resume -------------------------------------------------------- }

procedure ReportDevice(Device: PUsbDevice; What: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('usb');
  WriteUsbDeviceLocation(Device);
  DebugWriteLine(What);
  DebugEndMessage;
end;

function IsSuperSpeed(Device: PUsbDevice): Boolean;
begin
  Result := UsbSpeedIsSuper(Device^.Speed);
end;

function SendRemoteWakeRequest(Device: PUsbDevice; Enable: Boolean): Boolean;
var
  Request: TUsbRemoteWakeRequest;
begin
  UsbRemoteWakeRequest(IsSuperSpeed(Device), Enable, Request);
  Result := UsbControlTransfer(Device, Request.RequestType, Request.Request, Request.Value, Request.Index, nil, 0);
end;

function SuspendPort(Device: PUsbDevice): Boolean;
begin
  if Device^.Parent = nil then
    Result := UsbSuspendRootPort(Device)
  else
    Result := SuspendUsbHubPort(Device);
end;

function ResumePort(Device: PUsbDevice): Boolean;
begin
  if Device^.Parent = nil then
    Result := UsbResumeRootPort(Device)
  else
    Result := ResumeUsbHubPort(Device);
end;

{ usb_port_suspend for an autosuspend. }
function SuspendDevice(Device: PUsbDevice): Boolean;
begin
  if Device^.DoRemoteWakeup and not SendRemoteWakeRequest(Device, True) then
    { bail if autosuspend is requested }
    Exit(False);
  { usb_suspend_both's flush, before the link goes down here: the
    interrupt reads are stopped (Linux's drivers kill their URBs in
    their suspend routines). }
  UsbPauseDevicePipes(Device);
  if not SuspendPort(Device) then
  begin
    UsbResumeDevicePipes(Device);
    if Device^.DoRemoteWakeup then
      SendRemoteWakeRequest(Device, False);
    Exit(False);
  end;
  Device^.PortSuspended := True;
  { device has up to 10 msec to fully suspend }
  SleepMilliseconds(UsbSuspendSettleMilliseconds);
  Result := True;
end;

{ finish_port_resume after the port's resume: the device's status read
  and its remote wakeup disarmed if still armed. False if the status
  could not be read (the device did not come back). }
function FinishPortResume(Device: PUsbDevice): Boolean;
var
  Status: array[0..1] of Byte;
  Value: Word;
begin
  if not UsbControlTransfer(Device, $80 or UsbRecipientDevice, UsbRequestGetStatus, 0, 0, @Status[0], 2) then
    Exit(False);
  Value := Status[0] or (Word(Status[1]) shl 8);
  if IsSuperSpeed(Device) then
  begin
    if UsbControlTransfer(Device, $80 or UsbRecipientInterface, UsbRequestGetStatus, 0, 0, @Status[0], 2) then
    begin
      Value := Status[0] or (Word(Status[1]) shl 8);
      if UsbRemoteWakeStillArmed(True, Value) then
        SendRemoteWakeRequest(Device, False);
    end;
  end
  else if UsbRemoteWakeStillArmed(False, Value) then
    SendRemoteWakeRequest(Device, False);
  Result := True;
end;

{ The interfaces' drivers' resume routines, from Index down to 0 (a
  failed suspend's undoing) or all of them. }
procedure ResumeInterfaces(Device: PUsbDevice; Last: Integer);
var
  Index: Integer;
begin
  for Index := 0 to Last do
    if (Device^.InterfaceNodes[Index] <> nil) and (Device^.InterfaceNodes[Index]^.Driver <> nil) then
      CallDriverRuntimeResume(Device^.InterfaceNodes[Index]);
end;

function SuspendUsbDeviceNode(Node: PDeviceNode): TRuntimePowerAnswer;
var
  Device: PUsbDevice;
  DoRemoteWakeup: Boolean;
  Count: Integer;
  Index: Integer;
  Answer: TRuntimePowerAnswer;
  Failed: Boolean;
begin
  Device := UsbDeviceOfNode(Node);
  if (Device = nil) or Device^.IsGone or Device^.IsTakenAway then
    Exit(RuntimePowerDone);
  if CheckDevice(Device, DoRemoteWakeup) <> UsbAutosuspendAllowed then
    Exit(RuntimePowerBusy);
  Device^.DoRemoteWakeup := DoRemoteWakeup;
  { Suspend all the interfaces and then udev itself. }
  Count := Device^.Interfaces.InterfaceCount;
  if Count > MaximumUsbInterfaces then
    Count := MaximumUsbInterfaces;
  Failed := False;
  Index := Count - 1;
  while Index >= 0 do
  begin
    if (Device^.InterfaceNodes[Index] <> nil) and (Device^.InterfaceNodes[Index]^.Driver <> nil) then
    begin
      Answer := CallDriverRuntimeSuspend(Device^.InterfaceNodes[Index]);
      if Answer <> RuntimePowerDone then
      begin
        Failed := True;
        Break;
      end;
    end;
    Dec(Index);
  end;
  if not Failed and not SuspendDevice(Device) then
  begin
    Failed := True;
    Index := -1;
  end;
  if Failed then
  begin
    { If the suspend failed, resume interfaces that did get suspended. }
    for Index := Index + 1 to Count - 1 do
      if (Device^.InterfaceNodes[Index] <> nil) and (Device^.InterfaceNodes[Index]^.Driver <> nil) then
        CallDriverRuntimeResume(Device^.InterfaceNodes[Index]);
    Device^.DoRemoteWakeup := False;
    MarkDevicePowerBusy(Node);
    Exit(RuntimePowerBusy);
  end;
  Result := RuntimePowerDone;
end;

function ResumeUsbDeviceNode(Node: PDeviceNode): TRuntimePowerAnswer;
var
  Device: PUsbDevice;
  Count: Integer;
  Back: Boolean;
begin
  Device := UsbDeviceOfNode(Node);
  if (Device = nil) or Device^.IsGone or Device^.IsTakenAway then
    Exit(RuntimePowerDone);
  if Device^.ResetResumed then
  begin
    { Set up again by its controller's resume: its port is up. }
    Device^.ResetResumed := False;
    Back := True;
  end
  else if Device^.PortSuspended then
  begin
    Back := ResumePort(Device);
    Device^.PortSuspended := False;
    Back := Back and FinishPortResume(Device);
  end
  else
    Back := True;
  Device^.DoRemoteWakeup := False;
  if not Back then
  begin
    { hub_port_logical_disconnect: set up afresh. }
    ReportDevice(Device, ': did not come back from its runtime suspend; set up again');
    UsbResumeDevicePipes(Device);
    UsbEnumerateDeviceAgain(Device);
    Exit(RuntimePowerDone);
  end;
  UsbResumeDevicePipes(Device);
  { Resume the interfaces. }
  Count := Device^.Interfaces.InterfaceCount;
  if Count > MaximumUsbInterfaces then
    Count := MaximumUsbInterfaces;
  ResumeInterfaces(Device, Count - 1);
  MarkDevicePowerBusy(Node);
  Result := RuntimePowerDone;
end;

{ --- The bus's routines ------------------------------------------------------ }

function SuspendUsbNode(Node: PDeviceNode): TRuntimePowerAnswer;
begin
  if IsInterfaceNode(Node) then
    { No routines of its own (never called: no callbacks). }
    Exit(RuntimePowerDone);
  Result := SuspendUsbDeviceNode(Node);
end;

function ResumeUsbNode(Node: PDeviceNode): TRuntimePowerAnswer;
begin
  if IsInterfaceNode(Node) then
    Exit(RuntimePowerDone);
  Result := ResumeUsbDeviceNode(Node);
end;

{ usb_runtime_idle: suspended (with its delay) only if autosuspend_check
  allows it. }
function IdleUsbNode(Node: PDeviceNode): Boolean;
var
  Device: PUsbDevice;
  DoRemoteWakeup: Boolean;
begin
  if IsInterfaceNode(Node) then
    Exit(True);
  Device := UsbDeviceOfNode(Node);
  if Device = nil then
    Exit(False);
  Result := CheckDevice(Device, DoRemoteWakeup) = UsbAutosuspendAllowed;
end;

{ usb_probe_interface: probed interfaces are initially active, runtime
  power enabled only if the driver has autosuspend support, sensitive
  to their children's power states. }
procedure BeforeUsbStart(Node: PDeviceNode);
begin
  if not IsInterfaceNode(Node) or (Node^.Driver = nil) then
    Exit;
  SetDevicePowerActive(Node);
  SetDevicePowerIgnoresChildren(Node, False);
  if (Node^.Driver^.Flags and DriverFlagUsbSupportsAutosuspend) <> 0 then
    EnableDevicePower(Node);
end;

{ usb_unbind_interface (and a failed probe): disabled, suspended. }
procedure AfterUsbRemove(Node: PDeviceNode);
var
  Device: PUsbDevice;
begin
  if not IsInterfaceNode(Node) then
    Exit;
  Device := UsbDeviceOfNode(Node);
  if (Device <> nil) and (Node^.BusIndex >= 0) and (Node^.BusIndex < MaximumUsbInterfaces) then
    Device^.InterfaceNeedsRemoteWakeup[Node^.BusIndex] := False;
  SetDevicePowerSuspended(Node);
end;

function DescribeUsbNode(Node: PDeviceNode; Text: PChar; Capacity: PtrUInt): Boolean;
var
  Device: PUsbDevice;
begin
  Result := False;
  if IsInterfaceNode(Node) then
    Exit;
  Device := UsbDeviceOfNode(Node);
  if Device = nil then
    Exit;
  if Device^.PortSuspended then
  begin
    if Device^.DoRemoteWakeup then
      CopyText(Text, 'suspended, remote wakeup armed', Capacity)
    else
      CopyText(Text, 'suspended', Capacity);
  end
  else
    CopyText(Text, 'running', Capacity);
  Result := True;
end;

procedure RegisterUsbRuntimePower;
var
  Operations: TRuntimePowerBusOperations;
begin
  ReadAutosuspendOption;
  ZeroMemory(@Operations, SizeOf(Operations));
  Operations.Bus := DeviceBusUsb;
  Operations.BeforeStart := @BeforeUsbStart;
  Operations.AfterRemove := @AfterUsbRemove;
  Operations.Suspend := @SuspendUsbNode;
  Operations.Resume := @ResumeUsbNode;
  Operations.Idle := @IdleUsbNode;
  Operations.DescribeState := @DescribeUsbNode;
  Operations.NoDirectComplete := True;
  RegisterRuntimePowerBus(Operations);
end;

end.
