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
  section 5.4.8; the bits and the watcher's decisions are
  Drivers.XhciPortStatus'), powering them, waiting for their links,
  resetting them and telling their devices' speed.

  A controller has a root hub per protocol (Drivers.XhciProtocols): USB 2
  ports and USB 3 ports in their own ranges, one connector usually
  having one of each. They are brought up differently:

  - Power: a controller with port power control (HCCPARAMS1 bit 3) has
    every port's power off after its reset, and nothing connects until
    it is switched on (PORTSC's PP); then 20 ms until it is good (the
    root hub's power-on time).
  - A USB 3 port trains its link by itself once powered (Rx.Detect,
    Polling, then U0, enabled): that takes up to a few hundred
    milliseconds. At start the ports are given time to settle: until
    no port is polling or resetting and no connection has changed for
    100 ms (the USB debounce interval), up to two seconds; a device
    that comes later is plugged in as far as the port watcher knows.
  - A connection seen later is debounced on its own: it must stay the
    same for 100 ms (looked at every 25 ms; a connection change starts
    the count again), within two seconds.
  - Every device is reset before it is set up, as Linux does, also on
    a USB 3 port already enabled after training: a device the firmware
    used (the stick booted from) may still have the address and
    configuration the firmware gave it, and refuses another address
    until reset. A USB 2 port gets a port reset (PR, during which the
    device's speed is found: high speed chirp); a USB 3 port a hot reset
    (PR too), or a warm reset (WPR) if its link is stuck (SS.Inactive,
    compliance mode) or a hot reset did not bring it up. A reset is
    tried up to five times, a USB 3 port's warm after the first
    failure; the device gets 50 ms to recover from it (TRSTRCY is 10
    ms; Linux gives 50). The changes a reset causes (reset done, warm
    reset done, link state, connection, enable) are cleared, so the
    watcher sees only changes after it.

  PORTSC mixes bits of several kinds: writing 1 to a change bit (17-23)
  or to the enable bit clears it, the reset bits (PR, WPR) start a reset
  and read as 0 when done, the link state is only written with its
  strobe (LWS). Every write starts from the value read with those bits
  taken out (PortStatusNeutral), then adds the one wanted.

  The speed a port reports is a protocol speed ID, which the protocol
  capability maps to a speed (Drivers.XhciProtocols).
}
unit Drivers.XhciRootPorts;

{$mode objfpc}

interface

uses
  Drivers.XhciProtocols,
  Drivers.XhciPortStatus;

const
  PortRegisterBase = $400;
  PortRegisterStride = $10;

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
{ Suspend to idle: the port wakes the machine on a connect, a
  disconnect or an over-current (WCE, WDE, WOE) while the controller is
  halted, or no longer. }
procedure SetRootPortWake(const Ports: TXhciRootPorts; Port: LongWord; Wake: Boolean);
{ True for a port of the USB 3 root hub. }
function RootPortIsUsb3(const Ports: TXhciRootPorts; Port: LongWord): Boolean;
{ The speed (Drivers.UsbTopology) of the device on the port, 0 if none. }
function RootPortSpeed(const Ports: TXhciRootPorts; Port: LongWord): LongWord;
{ Switches on the power of every port that has none; returns how many
  were, after waiting until their power is good. }
function PowerRootPorts(const Ports: TXhciRootPorts): LongWord;
{ Switches the port's power on again (after an over-current went). }
procedure PowerRootPort(const Ports: TXhciRootPorts; Port: LongWord);
{ Gives devices time to connect and USB 3 links time to train: at least
  100 ms, then until no port is training or resetting and no connection
  changed for 100 ms, up to two seconds. }
procedure WaitForRootPortsToSettle(const Ports: TXhciRootPorts);
{ Waits until the port's connection has stayed the same for 100 ms (up
  to two seconds); True if it is then connected. }
function DebounceRootPort(const Ports: TXhciRootPorts; Port: LongWord): Boolean;
{ Resets the port for the device on it (Warm: a USB 3 port's reset is a
  warm one from the start). True if the port is then enabled with the
  device still connected, and the device had its recovery time. }
function ResetRootPort(const Ports: TXhciRootPorts; Port: LongWord; Warm: Boolean): Boolean;

implementation

uses
  Runtime.Memory,
  Runtime.Atomic,
  Kernel.Scheduler;

const
  PowerGoodMilliseconds = 20;
  AttachMilliseconds = 100;
  SettleMilliseconds = 2000;
  StableMilliseconds = 100;
  SettlePollMilliseconds = 10;
  DebouncePollMilliseconds = 25;
  DebounceMilliseconds = 2000;
  { How long a reset may take until its change bit says it is done
    (Linux: 800 ms). }
  ResetMilliseconds = 800;
  WarmResetMilliseconds = 1000;
  TrainingMilliseconds = 500;
  ResetTries = 5;
  { Reset recovery: TRSTRCY is 10 ms; some devices want more (Linux
    waits 50). }
  ResetRecoveryMilliseconds = 50;
  { The changes a reset causes. }
  ResetChanges = PortResetChange or PortWarmResetChange or PortLinkStateChange or PortConnectChange or
    PortEnableChange;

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

const
  PortWakeBits = (LongWord(1) shl 25) or (LongWord(1) shl 26) or (LongWord(1) shl 27);

procedure SetRootPortWake(const Ports: TXhciRootPorts; Port: LongWord; Wake: Boolean);
var
  Value: LongWord;
begin
  Value := PortStatusNeutral(RootPortStatus(Ports, Port)) and not PortWakeBits;
  if Wake then
    Value := Value or PortWakeBits;
  WritePort(Ports, Port, Value);
end;

procedure ClearRootPortChanges(const Ports: TXhciRootPorts; Port: LongWord; Status: LongWord);
begin
  if (Status and PortChangeBits) = 0 then
    Exit;
  { The rest from the port as it is now: Status may hold only the
    changes to clear, and writing a 0 to the power bit would switch the
    port off. }
  WritePort(Ports, Port, PortStatusNeutral(RootPortStatus(Ports, Port)) or (Status and PortChangeBits));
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
      WritePort(Ports, Port, PortStatusNeutral(Status) or PortPower);
      Inc(Result);
    end;
  end;
  if Result > 0 then
    SleepMilliseconds(PowerGoodMilliseconds);
end;

procedure PowerRootPort(const Ports: TXhciRootPorts; Port: LongWord);
begin
  WritePort(Ports, Port, PortStatusNeutral(RootPortStatus(Ports, Port)) or PortPower);
  SleepMilliseconds(PowerGoodMilliseconds);
end;

{ True while a port is still training its link or resetting. }
function PortIsSettling(const Ports: TXhciRootPorts; Port: LongWord; Status: LongWord): Boolean;
begin
  Result := ((Status and PortReset) <> 0) or
    ((RootPortLinkState(Status) = LinkStatePolling) and RootPortIsUsb3(Ports, Port));
end;

procedure WaitForRootPortsToSettle(const Ports: TXhciRootPorts);
var
  Waited: LongWord;
  Stable: LongWord;
  Port: LongWord;
  Status: LongWord;
  Settling: Boolean;
  { Each port's connection when last looked at (bit Port). }
  Connections: array[0..7] of LongWord;
  Bit: LongWord;
begin
  SleepMilliseconds(AttachMilliseconds);
  ZeroMemory(@Connections[0], SizeOf(Connections));
  for Port := 1 to Ports.PortCount do
    if (RootPortStatus(Ports, Port) and PortConnected) <> 0 then
      Connections[Port shr 5] := Connections[Port shr 5] or (LongWord(1) shl (Port and 31));
  Waited := 0;
  Stable := 0;
  repeat
    Settling := False;
    for Port := 1 to Ports.PortCount do
    begin
      Status := RootPortStatus(Ports, Port);
      Bit := LongWord(1) shl (Port and 31);
      if PortIsSettling(Ports, Port, Status) then
        Settling := True;
      if ((Status and PortConnected) <> 0) <> ((Connections[Port shr 5] and Bit) <> 0) then
      begin
        Connections[Port shr 5] := Connections[Port shr 5] xor Bit;
        Settling := True;
      end;
    end;
    if Settling then
      Stable := 0
    else
    begin
      { The attach wait counts as stable time the first round. }
      if Waited = 0 then
        Stable := StableMilliseconds;
      if Stable >= StableMilliseconds then
        Exit;
    end;
    SleepMilliseconds(SettlePollMilliseconds);
    Inc(Waited, SettlePollMilliseconds);
    Inc(Stable, SettlePollMilliseconds);
  until Waited >= SettleMilliseconds;
end;

function DebounceRootPort(const Ports: TXhciRootPorts; Port: LongWord): Boolean;
var
  Waited: LongWord;
  Stable: LongWord;
  Status: LongWord;
  WasConnected: Boolean;
begin
  Status := RootPortStatus(Ports, Port);
  WasConnected := (Status and PortConnected) <> 0;
  Waited := 0;
  Stable := 0;
  repeat
    SleepMilliseconds(DebouncePollMilliseconds);
    Inc(Waited, DebouncePollMilliseconds);
    Status := RootPortStatus(Ports, Port);
    if ((Status and PortConnectChange) <> 0) or (((Status and PortConnected) <> 0) <> WasConnected) then
    begin
      ClearRootPortChanges(Ports, Port, Status and PortConnectChange);
      WasConnected := (Status and PortConnected) <> 0;
      Stable := 0;
    end
    else
    begin
      Inc(Stable, DebouncePollMilliseconds);
      if Stable >= StableMilliseconds then
        Exit(WasConnected);
    end;
  until Waited >= DebounceMilliseconds;
  Result := False;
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

{ One reset (PR, or WPR if Warm): True once its change bits say it is
  done and the reset bits read 0 again. The changes it caused are
  cleared either way. }
function RunPortReset(const Ports: TXhciRootPorts; Port: LongWord; Warm: Boolean): Boolean;
var
  Waited: LongWord;
  Timeout: LongWord;
  Status: LongWord;
  Done: LongWord;
begin
  if Warm then
  begin
    WritePort(Ports, Port, PortStatusNeutral(RootPortStatus(Ports, Port)) or PortWarmReset);
    Timeout := WarmResetMilliseconds;
    Done := PortResetChange or PortWarmResetChange;
  end
  else
  begin
    WritePort(Ports, Port, PortStatusNeutral(RootPortStatus(Ports, Port)) or PortReset);
    Timeout := ResetMilliseconds;
    Done := PortResetChange;
  end;
  Waited := 0;
  Result := False;
  repeat
    SleepMilliseconds(1);
    Inc(Waited);
    Status := RootPortStatus(Ports, Port);
    if ((Status and Done) <> 0) and ((Status and (PortReset or PortWarmReset)) = 0) then
    begin
      Result := True;
      Break;
    end;
    { Unplugged meanwhile. }
    if (Status and PortConnected) = 0 then
      Break;
  until Waited >= Timeout;
  ClearRootPortChanges(Ports, Port, RootPortStatus(Ports, Port) and ResetChanges);
end;

function ResetRootPort(const Ports: TXhciRootPorts; Port: LongWord; Warm: Boolean): Boolean;
var
  Attempt: Integer;
  Status: LongWord;
  IsUsb3: Boolean;
begin
  Result := False;
  IsUsb3 := RootPortIsUsb3(Ports, Port);
  if not IsUsb3 then
    Warm := False;
  for Attempt := 1 to ResetTries do
  begin
    Status := RootPortStatus(Ports, Port);
    if (Status and PortConnected) = 0 then
      Exit;
    if IsUsb3 then
    begin
      if RootPortNeedsWarmReset(Status) then
        Warm := True
      else if not Warm and (RootPortLinkState(Status) = LinkStatePolling) then
        { Still training: a hot reset needs the link up. }
        WaitForPortBits(Ports, Port, PortEnabled, TrainingMilliseconds);
    end;
    if RunPortReset(Ports, Port, Warm) then
    begin
      { A USB 3 link comes up after its reset; a USB 2 port is enabled at
        once. }
      if IsUsb3 then
        WaitForPortBits(Ports, Port, PortEnabled, TrainingMilliseconds);
      Status := RootPortStatus(Ports, Port);
      if (Status and PortConnected) = 0 then
        Exit;
      if ((Status and PortEnabled) <> 0) and not (IsUsb3 and RootPortNeedsWarmReset(Status)) then
      begin
        ClearRootPortChanges(Ports, Port, Status and ResetChanges);
        SleepMilliseconds(ResetRecoveryMilliseconds);
        Exit(True);
      end;
    end;
    { Not enabled: a USB 3 port's next reset is a warm one. }
    if IsUsb3 then
      Warm := True;
  end;
end;

end.
