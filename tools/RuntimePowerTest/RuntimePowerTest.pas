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
  Runtime power's state machine (kernel/io/Io.RuntimePowerEngine.pas)
  over a simulated tree (migration phase 4a,
  docs/architecture/driver-framework-runtime-power.md): idle delays,
  a parent kept on by its children, suppliers held by consumers, the
  policy switch (allowed and forbidden), deferred resumes, busy and
  failing routines, latency constraints, use count underflows, devices
  whose runtime power is off and parents that ignore their children,
  each checked against what Linux's drivers/base/power/runtime.c does
  in the same case. The simulation is one thread with a clock: queued
  requests and due timers run when the test lets time pass.

  Also USB selective suspend's rules (kernel/drivers/usb/
  Drivers.UsbPowerRules.pas, Drivers.UsbQuirks.pas) against Linux's
  driver.c autosuspend_check, message.c's remote wakeup requests,
  hub.c's delays, quirks.c's lists and xhci-pci.c's defaults.
}
program RuntimePowerTest;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Io.RuntimePowerEngine,
  Drivers.UsbPowerRules,
  Drivers.UsbQuirks;

const
  MaximumDevices = 16;

type
  TSimulatedDevice = record
    Name: string;
    Rec: TRuntimePowerRecord;
    Suppliers: array[0..3] of Integer;
    SupplierCount: Integer;
    IdleAnswer: Boolean;
    SuspendAnswer: TRuntimePowerAnswer;
    ResumeAnswer: TRuntimePowerAnswer;
    { Asks for its own resume from inside its suspend routine. }
    ResumeDuringSuspend: Boolean;
    Suspends: Integer;
    Resumes: Integer;
  end;

var
  Devices: array[0..MaximumDevices - 1] of TSimulatedDevice;
  DeviceCount: Integer;
  Clock: QWord;
  Locked: Boolean;
  Queue: array[0..255] of PRuntimePowerRecord;
  QueueCount: Integer;
  Journal: string;
  Underflows: Integer;
  Failures: Integer;
  Passed: Integer;
  FailedChecks: Integer;
  Env: TRuntimePowerEnvironment;

procedure Check(Condition: Boolean; const What: string);
begin
  if Condition then
    Inc(Passed)
  else
  begin
    Inc(FailedChecks);
    WriteLn('FAIL: ', What);
  end;
end;

function IndexOf(Rec: PRuntimePowerRecord): Integer;
begin
  Result := PtrInt(Rec^.Context);
end;

function SimNow(Context: Pointer): QWord;
begin
  Result := Clock;
end;

procedure SimLock(Context: Pointer);
begin
  if Locked then
    raise Exception.Create('lock taken twice');
  Locked := True;
end;

procedure SimUnlock(Context: Pointer);
begin
  if not Locked then
    raise Exception.Create('lock released twice');
  Locked := False;
end;

function SimIdle(Context: Pointer; Rec: PRuntimePowerRecord): Boolean;
begin
  if Locked then
    raise Exception.Create('idle routine with the lock held');
  Result := Devices[IndexOf(Rec)].IdleAnswer;
end;

function SimSuspend(Context: Pointer; Rec: PRuntimePowerRecord): TRuntimePowerAnswer;
var
  Index: Integer;
begin
  if Locked then
    raise Exception.Create('suspend routine with the lock held');
  Index := IndexOf(Rec);
  Journal := Journal + 'S:' + Devices[Index].Name + ' ';
  Inc(Devices[Index].Suspends);
  if Devices[Index].ResumeDuringSuspend then
  begin
    Devices[Index].ResumeDuringSuspend := False;
    SimLock(nil);
    { pm_runtime_get: a count and an asynchronous resume. }
    RuntimeResumeEntry(@Env, Rec, RuntimePowerGetPut or RuntimePowerAsync);
    SimUnlock(nil);
  end;
  Result := Devices[Index].SuspendAnswer;
end;

function SimResume(Context: Pointer; Rec: PRuntimePowerRecord): TRuntimePowerAnswer;
var
  Index: Integer;
begin
  if Locked then
    raise Exception.Create('resume routine with the lock held');
  Index := IndexOf(Rec);
  Journal := Journal + 'R:' + Devices[Index].Name + ' ';
  Inc(Devices[Index].Resumes);
  Result := Devices[Index].ResumeAnswer;
end;

procedure SimQueue(Context: Pointer; Rec: PRuntimePowerRecord);
begin
  Queue[QueueCount] := Rec;
  Inc(QueueCount);
end;

procedure SimTimerChanged(Context: Pointer; Rec: PRuntimePowerRecord);
begin
end;

function SimSupplierCount(Context: Pointer; Rec: PRuntimePowerRecord): LongInt;
begin
  Result := Devices[IndexOf(Rec)].SupplierCount;
end;

function SimSupplierAt(Context: Pointer; Rec: PRuntimePowerRecord; Index: LongInt): PRuntimePowerRecord;
begin
  Result := @Devices[Devices[IndexOf(Rec)].Suppliers[Index]].Rec;
end;

procedure SimNote(Context: Pointer; Rec: PRuntimePowerRecord; What: TRuntimePowerNote);
begin
  case What of
    RuntimePowerNoteUnderflow: Inc(Underflows);
    RuntimePowerNoteSuspendFailed, RuntimePowerNoteResumeFailed: Inc(Failures);
  else
  end;
end;

procedure Reset;
begin
  DeviceCount := 0;
  Clock := 1000;
  Locked := False;
  QueueCount := 0;
  Journal := '';
  Underflows := 0;
  Failures := 0;
end;

{ A device below Parent (-1: none), set active and enabled, allowed,
  with the delay used. }
function AddDevice(const Name: string; Parent: Integer; Delay: LongInt): Integer;
var
  ParentRec: PRuntimePowerRecord;
begin
  Result := DeviceCount;
  Inc(DeviceCount);
  ParentRec := nil;
  if Parent >= 0 then
    ParentRec := @Devices[Parent].Rec;
  Devices[Result].Name := Name;
  Devices[Result].SupplierCount := 0;
  Devices[Result].IdleAnswer := True;
  Devices[Result].SuspendAnswer := RuntimePowerDone;
  Devices[Result].ResumeAnswer := RuntimePowerDone;
  Devices[Result].ResumeDuringSuspend := False;
  Devices[Result].Suspends := 0;
  Devices[Result].Resumes := 0;
  InitializeRuntimePowerRecord(Devices[Result].Rec, ParentRec, Pointer(PtrInt(Result)));
  SimLock(nil);
  SetRuntimePowerStatus(@Env, @Devices[Result].Rec, RuntimePowerActive);
  Devices[Result].Rec.UseDelay := True;
  Devices[Result].Rec.DelayMilliseconds := Delay;
  Devices[Result].Rec.LastBusy := Clock;
  EnableRuntimePowerRecord(@Env, @Devices[Result].Rec);
  SimUnlock(nil);
end;

{ Runs what is queued and what timers are due, at the current time. }
procedure RunQueued;
var
  Rec: PRuntimePowerRecord;
  Index: Integer;
  Rounds: Integer;
begin
  Rounds := 0;
  repeat
    Inc(Rounds);
    if Rounds > 1000 then
      raise Exception.Create('the queue never settles');
    SimLock(nil);
    for Index := 0 to DeviceCount - 1 do
      if (Devices[Index].Rec.TimerExpires <> 0) and (Devices[Index].Rec.TimerExpires <= Clock) then
        RuntimePowerTimerDue(@Env, @Devices[Index].Rec);
    if QueueCount = 0 then
    begin
      SimUnlock(nil);
      Break;
    end;
    Rec := Queue[0];
    for Index := 1 to QueueCount - 1 do
      Queue[Index - 1] := Queue[Index];
    Dec(QueueCount);
    RunRuntimePowerRequest(@Env, Rec);
    SimUnlock(nil);
  until False;
end;

procedure Pass(Milliseconds: QWord);
begin
  Inc(Clock, Milliseconds);
  RunQueued;
end;

{ HoldDevicePower as the kernel side does it: the count up, the resume
  carried out by the thread (here: at once). }
procedure Hold(Index: Integer);
begin
  SimLock(nil);
  RuntimeResumeEntry(@Env, @Devices[Index].Rec, RuntimePowerGetPut or RuntimePowerAsync);
  SimUnlock(nil);
  RunQueued;
end;

{ ReleaseDevicePower: busy now, the count down, an autosuspend. }
procedure Release(Index: Integer);
begin
  SimLock(nil);
  MarkRuntimePowerBusy(@Env, @Devices[Index].Rec);
  RuntimeSuspendEntry(@Env, @Devices[Index].Rec, RuntimePowerGetPut or RuntimePowerAsync or RuntimePowerAuto);
  SimUnlock(nil);
  RunQueued;
end;

function StatusOf(Index: Integer): TRuntimePowerStatus;
begin
  Result := Devices[Index].Rec.Status;
end;

procedure TestIdleDelay;
var
  Device: Integer;
begin
  Reset;
  Device := AddDevice('gpu', -1, 500);
  Hold(Device);
  Release(Device);
  Check(StatusOf(Device) = RuntimePowerActive, 'idle delay: still up right after the release');
  Check(Devices[Device].Rec.TimerExpires = 1500, 'idle delay: the timer is the release plus the delay');
  Pass(499);
  Check(StatusOf(Device) = RuntimePowerActive, 'idle delay: up before the delay ends');
  Pass(1);
  Check(StatusOf(Device) = RuntimePowerSuspended, 'idle delay: suspended when it ends');
  Check(Devices[Device].Suspends = 1, 'idle delay: one suspend routine');
  Hold(Device);
  Check(StatusOf(Device) = RuntimePowerActive, 'idle delay: resumed on use');
  Check(Devices[Device].Resumes = 1, 'idle delay: one resume routine');
  { Busy again before the delay ends: the timer moves. }
  Release(Device);
  Pass(300);
  Hold(Device);
  Release(Device);
  Pass(300);
  Check(StatusOf(Device) = RuntimePowerActive, 'idle delay: use within the delay keeps it up');
  Pass(200);
  Check(StatusOf(Device) = RuntimePowerSuspended, 'idle delay: the delay counts from the last use');
end;

procedure TestParentKeptOn;
var
  Bridge: Integer;
  Child: Integer;
begin
  Reset;
  Bridge := AddDevice('port', -1, 0);
  Child := AddDevice('function', Bridge, 100);
  Check(Devices[Bridge].Rec.ActiveChildren = 1, 'parent: an active child is counted');
  Pass(10);
  Check(StatusOf(Bridge) = RuntimePowerActive, 'parent: kept on by its active child');
  Check(CheckRuntimeSuspend(Devices[Bridge].Rec) = RuntimePowerCheckChildrenActive,
    'parent: the check names the children');
  Hold(Child);
  Release(Child);
  Pass(100);
  Check(StatusOf(Child) = RuntimePowerSuspended, 'parent: the child suspends after its delay');
  Check(StatusOf(Bridge) = RuntimePowerSuspended, 'parent: then the parent (no delay of its own)');
  Check(Journal = 'S:function S:port ', 'parent: the child suspends before the parent (' + Journal + ')');
  Journal := '';
  Hold(Child);
  Check((StatusOf(Bridge) = RuntimePowerActive) and (StatusOf(Child) = RuntimePowerActive),
    'parent: the child''s resume resumes the parent');
  Check(Journal = 'R:port R:function ', 'parent: the parent resumes first (' + Journal + ')');
  Check(Devices[Bridge].Rec.UsageCount = 0, 'parent: the parent''s extra count is given back');
  { A parent that ignores its children suspends under an active one. }
  Devices[Bridge].Rec.IgnoreChildren := True;
  SimLock(nil);
  RuntimeIdle(@Env, @Devices[Bridge].Rec, RuntimePowerAsync);
  SimUnlock(nil);
  Pass(1);
  Check(StatusOf(Bridge) = RuntimePowerSuspended, 'ignore children: the parent suspends under an active child');
  Check(StatusOf(Child) = RuntimePowerActive, 'ignore children: the child stays up');
end;

procedure TestDisabledChild;
var
  Controller: Integer;
  Client: Integer;
begin
  Reset;
  Controller := AddDevice('i2c', -1, 1000);
  { A device whose runtime power is never set up (an I2C client without
    its own): suspended and off, so not counted (Linux's default). }
  Client := DeviceCount;
  Inc(DeviceCount);
  Devices[Client].Name := 'touchpad';
  InitializeRuntimePowerRecord(Devices[Client].Rec, @Devices[Controller].Rec, Pointer(PtrInt(Client)));
  Check(Devices[Controller].Rec.ActiveChildren = 0, 'disabled child: not counted');
  Hold(Controller);
  Release(Controller);
  Pass(1000);
  Check(StatusOf(Controller) = RuntimePowerSuspended, 'disabled child: the controller suspends after its delay');
end;

procedure TestPolicy;
var
  Device: Integer;
begin
  Reset;
  Device := AddDevice('usb', -1, 2000);
  { usb_disable_autosuspend: forbidden ("on"). }
  SimLock(nil);
  ForbidRuntimePowerRecord(@Env, @Devices[Device].Rec);
  SimUnlock(nil);
  RunQueued;
  Pass(5000);
  Check(StatusOf(Device) = RuntimePowerActive, 'policy: a forbidden device stays up');
  Check(Devices[Device].Rec.UsageCount = 1, 'policy: forbidding holds a count');
  SimLock(nil);
  AllowRuntimePowerRecord(@Env, @Devices[Device].Rec);
  SimUnlock(nil);
  RunQueued;
  { Forbidding resumed it (marking it busy then, at 1000): allowed long
    after, it suspends at once. }
  Check(StatusOf(Device) = RuntimePowerSuspended, 'policy: allowed long after its last use, it suspends');
  SimLock(nil);
  ForbidRuntimePowerRecord(@Env, @Devices[Device].Rec);
  SimUnlock(nil);
  RunQueued;
  Check(StatusOf(Device) = RuntimePowerActive, 'policy: forbidding a suspended device resumes it');
  { A negative delay prevents suspends as forbidding does. }
  SimLock(nil);
  AllowRuntimePowerRecord(@Env, @Devices[Device].Rec);
  SetRuntimePowerDelay(@Env, @Devices[Device].Rec, -1);
  SimUnlock(nil);
  Pass(10000);
  Check(StatusOf(Device) = RuntimePowerActive, 'policy: a negative delay keeps it up');
  SimLock(nil);
  SetRuntimePowerDelay(@Env, @Devices[Device].Rec, 100);
  SimUnlock(nil);
  RunQueued;
  Check(StatusOf(Device) = RuntimePowerSuspended, 'policy: a delay set again lets it suspend');
end;

procedure TestSuppliers;
var
  Gpio: Integer;
  Touchpad: Integer;
begin
  Reset;
  Gpio := AddDevice('gpio', -1, 0);
  Touchpad := AddDevice('touchpad', -1, 200);
  { The link made after both were active: SetStatus holds suppliers;
    here the consumer resumes once to take its hold. }
  Devices[Touchpad].Suppliers[0] := Gpio;
  Devices[Touchpad].SupplierCount := 1;
  Hold(Touchpad);
  Release(Touchpad);
  Pass(200);
  Check(StatusOf(Touchpad) = RuntimePowerSuspended, 'suppliers: the consumer suspends');
  Check(StatusOf(Gpio) = RuntimePowerSuspended, 'suppliers: then its supplier');
  Hold(Touchpad);
  Check(StatusOf(Gpio) = RuntimePowerActive, 'suppliers: the consumer''s resume resumes the supplier');
  Check(Devices[Gpio].Rec.UsageCount = 1, 'suppliers: the consumer holds the supplier');
  Check((Devices[Touchpad].Rec.SupplierHeld and 1) <> 0, 'suppliers: the link is marked held');
  Release(Touchpad);
  Pass(200);
  Check(Devices[Gpio].Rec.UsageCount = 0, 'suppliers: the hold goes with the consumer''s suspend');
  Check(StatusOf(Gpio) = RuntimePowerSuspended, 'suppliers: and the supplier suspends again');
end;

procedure TestDeferredResume;
var
  Device: Integer;
begin
  Reset;
  Device := AddDevice('hid', -1, 0);
  Devices[Device].ResumeDuringSuspend := True;
  SimLock(nil);
  RuntimeIdle(@Env, @Devices[Device].Rec, RuntimePowerAsync);
  SimUnlock(nil);
  RunQueued;
  Check(StatusOf(Device) = RuntimePowerActive, 'deferred resume: a resume asked during the suspend is carried out');
  Check((Devices[Device].Suspends = 1) and (Devices[Device].Resumes = 1), 'deferred resume: one suspend, one resume');
  Check(Devices[Device].Rec.UsageCount = 1, 'deferred resume: the routine''s count holds it');
end;

procedure TestBusyAndFailing;
var
  Device: Integer;
begin
  Reset;
  Device := AddDevice('nic', -1, 100);
  Devices[Device].SuspendAnswer := RuntimePowerBusy;
  Hold(Device);
  Release(Device);
  Pass(100);
  Check(StatusOf(Device) = RuntimePowerActive, 'busy: a busy suspend leaves it up');
  Check(not Devices[Device].Rec.Failed, 'busy: and is no error');
  Devices[Device].SuspendAnswer := RuntimePowerDone;
  Hold(Device);
  Release(Device);
  Pass(100);
  Check(StatusOf(Device) = RuntimePowerSuspended, 'busy: the next idle delay suspends it');
  Devices[Device].ResumeAnswer := RuntimePowerFailed;
  Hold(Device);
  Check(StatusOf(Device) = RuntimePowerSuspended, 'failing: a failed resume leaves it suspended');
  Check(Devices[Device].Rec.Failed and (Failures = 1), 'failing: the failure is kept and noted');
  Devices[Device].ResumeAnswer := RuntimePowerDone;
  SimLock(nil);
  RuntimeResume(@Env, @Devices[Device].Rec, 0);
  SimUnlock(nil);
  Check(StatusOf(Device) = RuntimePowerSuspended, 'failing: no step until the failure is cleared');
  { Recovery: runtime power off, the status set again. }
  SimLock(nil);
  DisableRuntimePowerRecord(@Env, @Devices[Device].Rec, False);
  Check(SetRuntimePowerStatus(@Env, @Devices[Device].Rec, RuntimePowerActive), 'failing: the status can be set again');
  EnableRuntimePowerRecord(@Env, @Devices[Device].Rec);
  SimUnlock(nil);
  Check(not Devices[Device].Rec.Failed and (StatusOf(Device) = RuntimePowerActive), 'failing: cleared and active');
end;

procedure TestLatencyAndUnderflow;
var
  Device: Integer;
begin
  Reset;
  Device := AddDevice('audio', -1, 0);
  Devices[Device].Rec.ResumeLatencyMicroseconds := 0;
  SimLock(nil);
  RuntimeIdle(@Env, @Devices[Device].Rec, RuntimePowerAsync);
  SimUnlock(nil);
  RunQueued;
  Check(StatusOf(Device) = RuntimePowerActive, 'latency: a zero resume latency forbids suspending');
  Check(CheckRuntimeSuspend(Devices[Device].Rec) = RuntimePowerCheckLatency, 'latency: the check names it');
  Devices[Device].Rec.ResumeLatencyMicroseconds := 5000;
  SimLock(nil);
  RuntimeIdle(@Env, @Devices[Device].Rec, RuntimePowerAsync);
  SimUnlock(nil);
  RunQueued;
  Check(StatusOf(Device) = RuntimePowerSuspended, 'latency: a looser constraint allows it');
  Release(Device);
  Check((Underflows = 1) and (Devices[Device].Rec.UsageCount = 0), 'underflow: noted and the count kept at 0');
end;

procedure TestDisabledResume;
var
  Device: Integer;
begin
  Reset;
  Device := AddDevice('disk', -1, 0);
  SimLock(nil);
  DisableRuntimePowerRecord(@Env, @Devices[Device].Rec, True);
  Check(RuntimeResume(@Env, @Devices[Device].Rec, 0) = 1, 'disabled: an active device answers 1');
  Check(CheckRuntimeSuspend(Devices[Device].Rec) = RuntimePowerCheckDisabled, 'disabled: no suspend');
  EnableRuntimePowerRecord(@Env, @Devices[Device].Rec);
  EnableRuntimePowerRecord(@Env, @Devices[Device].Rec);
  Check(Devices[Device].Rec.DisableDepth = 0, 'enable: an unbalanced enable does nothing');
  SimUnlock(nil);
end;

procedure TestUsbRules;
var
  Device: TUsbAutosuspendDevice;
  Interfaces: array[0..1] of TUsbInterfacePowerState;
  Wake: Boolean;
  Request: TUsbRemoteWakeRequest;
begin
  FillChar(Device, SizeOf(Device), 0);
  FillChar(Interfaces, SizeOf(Interfaces), 0);
  Device.CanWake := True;
  { An unbound (disabled) interface does not count, even in use. }
  Interfaces[0].UsageCount := 1;
  Check(CheckUsbAutosuspend(Device, Interfaces, 1, Wake) = UsbAutosuspendAllowed,
    'usb: a disabled interface is skipped');
  Interfaces[0].RuntimeEnabled := True;
  Check(CheckUsbAutosuspend(Device, Interfaces, 1, Wake) = UsbAutosuspendBusy, 'usb: an interface in use is busy');
  Interfaces[0].UsageCount := 0;
  Interfaces[1].RuntimeEnabled := True;
  Interfaces[1].NeedsRemoteWakeup := True;
  Check((CheckUsbAutosuspend(Device, Interfaces, 2, Wake) = UsbAutosuspendAllowed) and Wake,
    'usb: remote wakeup asked of a device that can wake');
  Device.CanWake := False;
  Check(CheckUsbAutosuspend(Device, Interfaces, 2, Wake) = UsbAutosuspendNotSupported,
    'usb: remote wakeup needed but not there');
  Device.CanWake := True;
  Device.Quirks := UsbAutosuspendQuirkResetResume;
  Interfaces[1].NeedsRemoteWakeup := False;
  Check(CheckUsbAutosuspend(Device, Interfaces, 2, Wake) = UsbAutosuspendNotSupported,
    'usb: RESET_RESUME without a reset_resume routine');
  Interfaces[0].DriverHasResetResume := True;
  Interfaces[1].DriverHasResetResume := True;
  Check(CheckUsbAutosuspend(Device, Interfaces, 2, Wake) = UsbAutosuspendAllowed,
    'usb: RESET_RESUME with reset_resume routines and no wakeup');
  Device.Quirks := 0;
  Device.StreamsOpen := True;
  Check(CheckUsbAutosuspend(Device, Interfaces, 2, Wake) = UsbAutosuspendBusy, 'usb: an open stream is busy');
  Device.StreamsOpen := False;
  Device.Gone := True;
  Check(CheckUsbAutosuspend(Device, Interfaces, 2, Wake) = UsbAutosuspendGone, 'usb: a gone device');

  UsbRemoteWakeRequest(False, True, Request);
  Check((Request.RequestType = 0) and (Request.Request = 3) and (Request.Value = 1) and (Request.Index = 0),
    'usb: SET_FEATURE(DEVICE_REMOTE_WAKEUP)');
  UsbRemoteWakeRequest(False, False, Request);
  Check((Request.Request = 1) and (Request.Value = 1), 'usb: CLEAR_FEATURE(DEVICE_REMOTE_WAKEUP)');
  UsbRemoteWakeRequest(True, True, Request);
  Check((Request.RequestType = 1) and (Request.Request = 3) and (Request.Value = 0) and (Request.Index = $0300),
    'usb: SuperSpeed FUNCTION_SUSPEND with RW and LP');
  UsbRemoteWakeRequest(True, False, Request);
  Check((Request.Request = 3) and (Request.Index = 0), 'usb: SuperSpeed FUNCTION_SUSPEND without them');
  Check(UsbDeviceCanWake($A0, 0, UsbQuirkIgnoreRemoteWakeup), 'usb: bmAttributes remote wakeup');
  Check(not UsbDeviceCanWake($80, 0, UsbQuirkIgnoreRemoteWakeup), 'usb: no remote wakeup attribute');
  Check(not UsbDeviceCanWake($A0, UsbQuirkIgnoreRemoteWakeup, UsbQuirkIgnoreRemoteWakeup),
    'usb: IGNORE_REMOTE_WAKEUP');
  Check(UsbRemoteWakeStillArmed(False, 2) and not UsbRemoteWakeStillArmed(False, 1),
    'usb: a device''s remote wakeup status bit');
  Check(UsbRemoteWakeStillArmed(True, 1) and UsbRemoteWakeStillArmed(True, 2) and
    not UsbRemoteWakeStillArmed(True, 4), 'usb: an interface''s function remote wake bits');
  Check((UsbDeviceAutosuspendDelay(UsbAutosuspendDelaySeconds) = 2000) and (UsbDeviceAutosuspendDelay(-1) = -1),
    'usb: usbcore.autosuspend 2 s, -1 never');
  Check((UsbHubAutosuspendDelay(2000) = 0) and (UsbHubAutosuspendDelay(-1) = -1), 'usb: a hub''s delay 0');

  Check(UsbDeviceQuirks($046D, $0825, False) and UsbQuirkResetResume <> 0, 'usb quirks: Logitech webcam C270');
  Check(UsbDeviceQuirks($0C45, $7056, False) and UsbQuirkIgnoreRemoteWakeup <> 0,
    'usb quirks: Sonix keyboard ignores remote wakeup');
  Check(UsbDeviceQuirks($1234, $5678, False) = 0, 'usb quirks: an unknown device has none');
  Check(UsbInterfaceQuirks($046D, UsbClassVideo, 1, 0) and UsbQuirkResetResume <> 0,
    'usb quirks: a Logitech UVC interface');
  Check(UsbHubQuirks($0424, $5534) and UsbQuirkHubDisableAutosuspend <> 0, 'usb quirks: SMSC 5534B hub');
  Check(UsbHubQuirks($05E3, $0610) and UsbQuirkHubCheckPortAutosuspend <> 0, 'usb quirks: a Genesys Logic hub');

  Check(XhciRuntimePowerAllowedByDefault($8086, $9A13, $0110), 'xhci: Tiger Lake allowed by default');
  Check(XhciRuntimePowerAllowedByDefault($1022, $43F7, $0110), 'xhci: AMD 43F7 allowed by default');
  Check(XhciRuntimePowerAllowedByDefault($1B36, $000D, $0120), 'xhci: HCI 1.2 allowed by default');
  Check(not XhciRuntimePowerAllowedByDefault($1B36, $000D, $0100), 'xhci: QEMU''s (HCI 1.0) not');
  Check(XhciSuspendQuirks($1022, $15E0, 0) = XhciQuirkSuspendDelay or XhciQuirkSnpsBrokenSuspend,
    'xhci: AMD 15E0 suspend delay and broken suspend');
  Check(XhciSuspendQuirks($1106, $3483, 0) = XhciQuirkResetOnResume, 'xhci: VIA reset on resume');
  Check((XhciSuspendQuirks($1B73, $1000, 4) and XhciQuirkSlowSuspend <> 0) and
    (XhciSuspendQuirks($1B73, $1000, 3) and XhciQuirkSlowSuspend = 0), 'xhci: Fresco Logic PDK revision 4 slow');
end;

begin
  Env.Context := nil;
  Env.Now := @SimNow;
  Env.Lock := @SimLock;
  Env.Unlock := @SimUnlock;
  Env.RunIdle := @SimIdle;
  Env.RunSuspend := @SimSuspend;
  Env.RunResume := @SimResume;
  Env.QueueRequest := @SimQueue;
  Env.TimerChanged := @SimTimerChanged;
  Env.SupplierCount := @SimSupplierCount;
  Env.SupplierAt := @SimSupplierAt;
  Env.Note := @SimNote;
  Passed := 0;
  FailedChecks := 0;
  TestIdleDelay;
  TestParentKeptOn;
  TestDisabledChild;
  TestPolicy;
  TestSuppliers;
  TestDeferredResume;
  TestBusyAndFailing;
  TestLatencyAndUnderflow;
  TestDisabledResume;
  TestUsbRules;
  WriteLn('runtime power: ', Passed, ' checks passed, ', FailedChecks, ' failed');
  if FailedChecks > 0 then
    Halt(1);
end.
