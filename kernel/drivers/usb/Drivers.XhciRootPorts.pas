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
  An xHCI controller's root ports: their PORTSC registers (xHCI 1.2
  section 5.4.8), powering them, waiting for their links, resetting
  them and telling their devices' speed.

  A controller has a root hub per protocol (Drivers.XhciProtocols): USB 2
  ports and USB 3 ports in their own ranges, one connector usually
  having one of each. They are brought up differently:

  - Power: a controller with port power control (HCCPARAMS1 bit 3) has
    every port's power off after its reset, and nothing connects until
    it is switched on (PORTSC's PP); then 20 ms until it is good (the
    root hub's power-on time).
  - A USB 3 port trains its link by itself once powered (Rx.Detect,
    Polling, then U0, enabled): that takes up to a few hundred
    milliseconds, so the ports are given time to settle (while any is
    still polling or resetting, up to a second) before they are looked
    at. A USB 3 port with a device is enabled without a reset; one whose
    link is stuck (inactive, compliance mode, or connected but not
    enabled after training) gets a warm reset (WPR).
  - A USB 2 port is enabled by a port reset (PR), during which the
    device's speed is found (high speed chirp).

  PORTSC mixes bits of several kinds: writing 1 to a change bit (17-23)
  or to the enable bit clears it, the reset bits (PR, WPR) start a reset
  and read as 0 when done, the link state is only written with its
  strobe (LWS). Every write starts from the value read with those bits
  taken out (Neutral), then adds the one wanted.

  The speed a port reports is a protocol speed ID, which the protocol
  capability maps to a speed (Drivers.XhciProtocols).
}
unit Drivers.XhciRootPorts;

{$mode objfpc}

interface

uses
  Drivers.XhciProtocols;

const
  PortRegisterBase = $400;
  PortRegisterStride = $10;

  PortConnected = LongWord(1) shl 0;
  PortEnabled = LongWord(1) shl 1;
  PortOverCurrentActive = LongWord(1) shl 3;
  PortReset = LongWord(1) shl 4;
  PortLinkStateShift = 5;
  PortLinkStateMask = $F;
  PortPower = LongWord(1) shl 9;
  PortSpeedShift = 10;
  PortLinkWriteStrobe = LongWord(1) shl 16;
  PortChangeBits = LongWord($00FE0000);
  PortWarmResetChange = LongWord(1) shl 19;
  PortResetChange = LongWord(1) shl 21;
  PortWarmReset = LongWord(1) shl 31;

  LinkStateU0 = 0;
  LinkStateDisabled = 4;
  LinkStateRxDetect = 5;
  LinkStateInactive = 6;
  LinkStatePolling = 7;
  LinkStateCompliance = 10;

type
  TXhciRootPorts = record
    Operational: PByte;
    PortCount: LongWord;
    Protocols: TXhciProtocolTable;
  end;

function RootPortOffset(Port: LongWord): LongWord;
function RootPortStatus(const Ports: TXhciRootPorts; Port: LongWord): LongWord;
{ Clears the change bits set in Status (the port's status, or only the
  changes to clear). }
procedure ClearRootPortChanges(const Ports: TXhciRootPorts; Port: LongWord; Status: LongWord);
function RootPortLinkState(Status: LongWord): LongWord;
function RootPortLinkStateName(State: LongWord): PChar;
{ True for a port of the USB 3 root hub. }
function RootPortIsUsb3(const Ports: TXhciRootPorts; Port: LongWord): Boolean;
{ The speed (Drivers.UsbTopology) of the device on the port, 0 if none. }
function RootPortSpeed(const Ports: TXhciRootPorts; Port: LongWord): LongWord;
{ Switches on the power of every port that has none; returns how many
  were, after waiting until their power is good. }
function PowerRootPorts(const Ports: TXhciRootPorts): LongWord;
{ Gives devices time to connect and USB 3 links time to train: at least
  100 ms, then while a port is still polling or resetting, up to a
  second. }
procedure WaitForRootPortsToSettle(const Ports: TXhciRootPorts);
{ Makes the port with a device enabled: a USB 2 port is reset, a USB 3
  port waited for (and warm reset if its link is stuck). True if it is
  then enabled. }
function ResetRootPort(const Ports: TXhciRootPorts; Port: LongWord): Boolean;

implementation

uses
  Runtime.Atomic,
  Kernel.Scheduler;

const
  PowerGoodMilliseconds = 20;
  AttachMilliseconds = 100;
  SettleMilliseconds = 1000;
  PollMilliseconds = 10;
  ResetMilliseconds = 500;
  WarmResetMilliseconds = 1000;
  TrainingMilliseconds = 500;
  { Reset recovery (TRSTRCY is 10 ms; some devices want more). }
  ResetRecoveryMilliseconds = 20;

function RootPortOffset(Port: LongWord): LongWord;
begin
  Result := PortRegisterBase + (Port - 1) * PortRegisterStride;
end;

function RootPortStatus(const Ports: TXhciRootPorts; Port: LongWord): LongWord;
begin
  Result := PLongWord(Ports.Operational + RootPortOffset(Port))^;
  FullMemoryBarrier;
end;

procedure WritePort(const Ports: TXhciRootPorts; Port: LongWord; Value: LongWord);
begin
  FullMemoryBarrier;
  PLongWord(Ports.Operational + RootPortOffset(Port))^ := Value;
end;

{ What a write starts from: the bits that keep their state when written
  back, without those that act when written (change bits, enable,
  resets, link state strobe). }
function Neutral(Status: LongWord): LongWord;
begin
  Result := Status and not (PortChangeBits or PortEnabled or PortReset or PortWarmReset or PortLinkWriteStrobe);
end;

procedure ClearRootPortChanges(const Ports: TXhciRootPorts; Port: LongWord; Status: LongWord);
begin
  if (Status and PortChangeBits) = 0 then
    Exit;
  { The rest from the port as it is now: Status may hold only the
    changes to clear, and writing a 0 to the power bit would switch the
    port off. }
  WritePort(Ports, Port, Neutral(RootPortStatus(Ports, Port)) or (Status and PortChangeBits));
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

function RootPortIsUsb3(const Ports: TXhciRootPorts; Port: LongWord): Boolean;
var
  Revision: LongWord;
begin
  Revision := XhciPortMajorRevision(Ports.Protocols, Port);
  if Revision <> 0 then
    Exit(Revision >= 3);
  { No protocol capability names it: its device's speed says. }
  Result := ((RootPortStatus(Ports, Port) shr PortSpeedShift) and $F) >= 4;
end;

function RootPortSpeed(const Ports: TXhciRootPorts; Port: LongWord): LongWord;
begin
  Result := XhciPortSpeed(Ports.Protocols, Port, (RootPortStatus(Ports, Port) shr PortSpeedShift) and $F);
end;

function PowerRootPorts(const Ports: TXhciRootPorts): LongWord;
var
  Port: LongWord;
  Status: LongWord;
begin
  Result := 0;
  for Port := 1 to Ports.PortCount do
  begin
    Status := RootPortStatus(Ports, Port);
    if (Status and PortPower) = 0 then
    begin
      WritePort(Ports, Port, Neutral(Status) or PortPower);
      Inc(Result);
    end;
  end;
  if Result > 0 then
    SleepMilliseconds(PowerGoodMilliseconds);
end;

{ True while a port is still training its link or resetting. }
function PortIsSettling(const Ports: TXhciRootPorts; Port: LongWord): Boolean;
var
  Status: LongWord;
begin
  Status := RootPortStatus(Ports, Port);
  Result := ((Status and PortReset) <> 0) or
    ((RootPortLinkState(Status) = LinkStatePolling) and RootPortIsUsb3(Ports, Port));
end;

procedure WaitForRootPortsToSettle(const Ports: TXhciRootPorts);
var
  Waited: LongWord;
  Port: LongWord;
  Settling: Boolean;
begin
  SleepMilliseconds(AttachMilliseconds);
  Waited := 0;
  repeat
    Settling := False;
    for Port := 1 to Ports.PortCount do
      if PortIsSettling(Ports, Port) then
        Settling := True;
    if not Settling then
      Exit;
    SleepMilliseconds(PollMilliseconds);
    Inc(Waited, PollMilliseconds);
  until Waited >= SettleMilliseconds;
end;

{ Waits until Mask's bits are all set in the port's status, or
  Milliseconds passed. }
function WaitForPortBits(const Ports: TXhciRootPorts; Port: LongWord; Mask: LongWord;
  Milliseconds: LongWord): Boolean;
var
  Waited: LongWord;
begin
  Waited := 0;
  while (RootPortStatus(Ports, Port) and Mask) <> Mask do
  begin
    if Waited >= Milliseconds then
      Exit(False);
    SleepMilliseconds(1);
    Inc(Waited);
  end;
  Result := True;
end;

{ A USB 2 port reset: PR, until the reset change says it is done. }
function HotReset(const Ports: TXhciRootPorts; Port: LongWord): Boolean;
begin
  WritePort(Ports, Port, Neutral(RootPortStatus(Ports, Port)) or PortReset);
  Result := WaitForPortBits(Ports, Port, PortResetChange, ResetMilliseconds);
  ClearRootPortChanges(Ports, Port, RootPortStatus(Ports, Port) and (PortResetChange or PortWarmResetChange));
  if Result then
    SleepMilliseconds(ResetRecoveryMilliseconds);
end;

{ A USB 3 warm reset: WPR, until the reset changes say it is done, then
  the link trains again. }
function WarmReset(const Ports: TXhciRootPorts; Port: LongWord): Boolean;
var
  Waited: LongWord;
  Status: LongWord;
begin
  WritePort(Ports, Port, Neutral(RootPortStatus(Ports, Port)) or PortWarmReset);
  Waited := 0;
  repeat
    Status := RootPortStatus(Ports, Port);
    if (Status and (PortResetChange or PortWarmResetChange)) <> 0 then
      Break;
    SleepMilliseconds(1);
    Inc(Waited);
  until Waited >= WarmResetMilliseconds;
  ClearRootPortChanges(Ports, Port, Status and (PortResetChange or PortWarmResetChange));
  Result := WaitForPortBits(Ports, Port, PortEnabled, TrainingMilliseconds);
end;

function ResetRootPort(const Ports: TXhciRootPorts; Port: LongWord): Boolean;
var
  Status: LongWord;
  LinkState: LongWord;
begin
  Status := RootPortStatus(Ports, Port);
  if (Status and PortConnected) = 0 then
    Exit(False);
  if (Status and PortEnabled) <> 0 then
    Exit(True);
  if not RootPortIsUsb3(Ports, Port) then
  begin
    Result := HotReset(Ports, Port) and ((RootPortStatus(Ports, Port) and PortEnabled) <> 0);
    Exit;
  end;
  { A USB 3 link still training ends enabled by itself. }
  if RootPortLinkState(Status) = LinkStatePolling then
    if WaitForPortBits(Ports, Port, PortEnabled, TrainingMilliseconds) then
      Exit(True);
  Status := RootPortStatus(Ports, Port);
  LinkState := RootPortLinkState(Status);
  if (Status and PortEnabled) <> 0 then
    Exit(True);
  { Stuck (inactive, compliance mode, or connected without the link
    coming up): a warm reset. }
  Result := ((Status and PortConnected) <> 0) or (LinkState = LinkStateInactive) or
    (LinkState = LinkStateCompliance);
  if Result then
    Result := WarmReset(Ports, Port);
end;

end.
