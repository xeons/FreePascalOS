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
  An xHCI root port's status and control register (PORTSC, xHCI 1.2
  section 5.4.8) read as values, and what the port watcher does with a
  port, kept apart from the hardware so the host test
  (tools/UsbDescriptorTest) can check it.

  The change bits (17-23) say what happened since they were last
  cleared: the connection (CSC), the port being disabled by an error
  (PEC), a warm reset done (WRC), over-current (OCC), a reset done
  (PRC), the link state (PLC) and a configuration error (CEC). The
  watcher clears them and decides from them and the port's state:
  - no connection: the device there, if any, is taken away (and a port
    whose device failed may be tried again);
  - a connection that changed while a device was there: the device is
    another one now (it was unplugged and plugged in again while the
    watcher was busy, or bounced): the old one is taken away and the
    port set up afresh, even if it had failed before;
  - a device whose port was disabled (by an error on the bus), or a USB
    3 link that fell into SS.Inactive or compliance mode (which only a
    warm reset leaves): the device is gone; it is taken away and set up
    again;
  - a connection with no device: it is set up, unless setting it up
    failed before (then it is left alone until it changes).
  The watcher's own resets clear the changes they cause, so a change
  seen later is the device's.

  Plain Pascal with no kernel dependencies.
}
unit Drivers.XhciPortStatus;

{$mode objfpc}

interface

const
  PortConnected = LongWord(1) shl 0;
  PortEnabled = LongWord(1) shl 1;
  PortOverCurrentActive = LongWord(1) shl 3;
  PortReset = LongWord(1) shl 4;
  PortLinkStateShift = 5;
  PortLinkStateMask = $F;
  PortPower = LongWord(1) shl 9;
  PortSpeedShift = 10;
  PortLinkWriteStrobe = LongWord(1) shl 16;
  PortConnectChange = LongWord(1) shl 17;
  PortEnableChange = LongWord(1) shl 18;
  PortWarmResetChange = LongWord(1) shl 19;
  PortOverCurrentChange = LongWord(1) shl 20;
  PortResetChange = LongWord(1) shl 21;
  PortLinkStateChange = LongWord(1) shl 22;
  PortConfigErrorChange = LongWord(1) shl 23;
  PortChangeBits = LongWord($00FE0000);
  PortWarmReset = LongWord(1) shl 31;

  LinkStateU0 = 0;
  LinkStateU3 = 3;
  LinkStateDisabled = 4;
  LinkStateRxDetect = 5;
  LinkStateInactive = 6;
  LinkStatePolling = 7;
  LinkStateRecovery = 8;
  LinkStateHotReset = 9;
  LinkStateCompliance = 10;
  { A USB 2 port's resume signaling (a device's remote wakeup), and the
    value written to start it (xHCI 4.15.2). }
  LinkStateResume = 15;

type
  TRootPortAction = (
    RootPortLeaveAlone,
    { Set up the device connected (no device there yet). }
    RootPortSetUp,
    { Take the device away (it was unplugged). }
    RootPortTakeAway,
    { Take the device away and set up what is connected now. }
    RootPortReplace,
    { The device failed while plugged in: take it away and leave the
      port alone until it is unplugged. }
    RootPortTakeFailedAway);

{ What a write starts from: the bits that keep their state when written
  back, without those that act when written (change bits, enable,
  resets, link state strobe). }
function PortStatusNeutral(Status: LongWord): LongWord;
function RootPortLinkState(Status: LongWord): LongWord;
function RootPortLinkStateName(State: LongWord): PChar;
{ A USB 3 port whose link only a warm reset brings back (SS.Inactive or
  compliance mode), with something connected or not. }
function RootPortNeedsWarmReset(Status: LongWord): Boolean;
{ What the watcher does with a port whose status (change bits as they
  were before being cleared) is Status. }
function DecideRootPortAction(Status: LongWord; IsUsb3, HasDevice, DeviceIsGone, SetUpFailed: Boolean): TRootPortAction;

implementation

function PortStatusNeutral(Status: LongWord): LongWord;
begin
  Result := Status and not (PortChangeBits or PortEnabled or PortReset or PortWarmReset or PortLinkWriteStrobe);
end;

function RootPortLinkState(Status: LongWord): LongWord;
begin
  Result := (Status shr PortLinkStateShift) and PortLinkStateMask;
end;

function RootPortLinkStateName(State: LongWord): PChar;
begin
  case State of
    0: Result := 'U0';
    1: Result := 'U1';
    2: Result := 'U2';
    3: Result := 'U3 (suspended)';
    4: Result := 'disabled';
    5: Result := 'Rx.Detect';
    6: Result := 'inactive';
    7: Result := 'polling';
    8: Result := 'recovery';
    9: Result := 'hot reset';
    10: Result := 'compliance';
    11: Result := 'test';
    15: Result := 'resume';
  else
    Result := 'reserved';
  end;
end;

function RootPortNeedsWarmReset(Status: LongWord): Boolean;
begin
  Result := RootPortLinkState(Status) in [LinkStateInactive, LinkStateCompliance];
end;

function DecideRootPortAction(Status: LongWord; IsUsb3, HasDevice, DeviceIsGone, SetUpFailed: Boolean): TRootPortAction;
var
  IsConnected: Boolean;
  ConnectionChanged: Boolean;
begin
  IsConnected := (Status and PortConnected) <> 0;
  ConnectionChanged := (Status and PortConnectChange) <> 0;
  if not IsConnected then
  begin
    if HasDevice then
      Exit(RootPortTakeAway);
    Exit(RootPortLeaveAlone);
  end;
  if HasDevice then
  begin
    if ConnectionChanged then
      Exit(RootPortReplace);
    if DeviceIsGone then
      Exit(RootPortTakeFailedAway);
    if ((Status and PortEnabled) = 0) or (IsUsb3 and RootPortNeedsWarmReset(Status)) then
      Exit(RootPortReplace);
    Exit(RootPortLeaveAlone);
  end;
  if ConnectionChanged or not SetUpFailed then
    Exit(RootPortSetUp);
  Result := RootPortLeaveAlone;
end;

end.
