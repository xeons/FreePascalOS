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
  The boot log's lines about an Intel GPIO controller (Drivers.IntelGpio):
  what it is and where its communities are, and for each pad a driver
  connects, which pad of which group it is, who owns it, whether it is
  locked, and its configuration before and after. Everything written
  is read before the line begins (no register is read inside one).
}
unit Drivers.IntelGpioReports;

{$mode objfpc}

interface

uses
  Firmware.AcpiConnections,
  Io.PlatformDevices,
  Drivers.IntelGpioLayout,
  Drivers.IntelGpioPads;

procedure ReportIntelController(Device: PPlatformDevice; Soc: PIntelGpioSoc;
  constref Communities: TIntelCommunityWindows; InterruptConnected: Boolean);
procedure ReportControllerUnusable(Device: PPlatformDevice; Soc: PIntelGpioSoc; Why: PChar; Value: Int64);
procedure ReportUnknownGpio(Device: PPlatformDevice; GpioNumber: LongWord);
procedure ReportPadConnection(Soc: PIntelGpioSoc; constref Location: TIntelPadLocation;
  constref Before, After: TIntelPadState; constref Connection: TAcpiGpioConnection; Outcome: TIntelPadOutcome;
  InterruptConnected: Boolean);

implementation

uses
  Debug.Output;

procedure ReportIntelController(Device: PPlatformDevice; Soc: PIntelGpioSoc;
  constref Communities: TIntelCommunityWindows; InterruptConnected: Boolean);
var
  Community: Integer;
  Entry: PIntelCommunity;
begin
  DebugBeginMessage;
  DebugWriteTag('gpio');
  DebugWrite('Intel GPIO controller ');
  DebugWrite(@Device^.Path[0]);
  DebugWrite(' (');
  DebugWrite(@Device^.HardwareId[0]);
  DebugWrite(', ');
  DebugWrite(Soc^.Name);
  DebugWrite('): ');
  DebugWriteDecimal(Soc^.CommunityCount);
  DebugWrite(' communities, GPIO numbers 0-');
  DebugWriteDecimal(IntelGpioNumberLimit(Soc) - 1);
  DebugWrite(', interrupt ');
  if Device^.Resources.InterruptCount = 0 then
    DebugWriteLine('none (lines are polled)')
  else
  begin
    DebugWriteDecimal(PlatformInterruptNumber(Device, 0));
    if InterruptConnected then
      DebugWriteLine(' connected')
    else
      DebugWriteLine(' NOT connected (lines are polled)');
  end;
  for Community := 0 to Soc^.CommunityCount - 1 do
  begin
    Entry := IntelGpioCommunity(Soc, Community);
    DebugWriteTag('gpio');
    DebugWrite('  community ');
    DebugWriteDecimal(Community);
    DebugWrite(' at 0x');
    DebugWriteHex(Communities[Community].PhysicalStart, 1);
    DebugWrite(': pads ');
    DebugWriteDecimal(Entry^.FirstPad);
    DebugWrite('-');
    DebugWriteDecimal(Entry^.LastPad);
    DebugWrite(' in ');
    DebugWriteDecimal(Entry^.GroupCount);
    DebugWrite(' groups, revision 0x');
    DebugWriteHex(Communities[Community].Revision, 8);
    DebugWrite(', pad registers at 0x');
    DebugWriteHex(Communities[Community].PadBase, 1);
    DebugWrite(' every ');
    DebugWriteDecimal(Communities[Community].Stride);
    DebugWriteLine(' bytes');
  end;
  DebugEndMessage;
end;

procedure ReportControllerUnusable(Device: PPlatformDevice; Soc: PIntelGpioSoc; Why: PChar; Value: Int64);
begin
  DebugBeginMessage;
  DebugWriteTag('gpio');
  DebugWrite('Intel GPIO controller ');
  DebugWrite(@Device^.Path[0]);
  DebugWrite(' (');
  DebugWrite(Soc^.Name);
  DebugWrite('): NOT used: ');
  DebugWrite(Why);
  DebugWrite(' ');
  if Value < 0 then
    DebugWrite('-')
  else
    DebugWriteDecimal(Value);
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure ReportUnknownGpio(Device: PPlatformDevice; GpioNumber: LongWord);
begin
  DebugBeginMessage;
  DebugWriteTag('gpio');
  DebugWrite(@Device^.Path[0]);
  DebugWrite(': GPIO ');
  DebugWriteDecimal(GpioNumber);
  DebugWriteLine(' is in no group of the layout: refused');
  DebugEndMessage;
end;

function OutcomeText(Outcome: TIntelPadOutcome): PChar;
begin
  case Outcome of
    PadConnected: Result := 'connected';
    PadLockedOtherwise: Result := 'connected, but LOCKED by the firmware with another configuration (used as it is)';
    PadNotHostOwned: Result := 'REFUSED: another agent owns the pad (PAD_OWN)';
  else
    Result := 'REFUSED: the pad is in ACPI mode (HOSTSW_OWN clear: its interrupt status never sets)';
  end;
end;

procedure WritePadState(constref State: TIntelPadState);
begin
  DebugWrite('PADCFG0 0x');
  DebugWriteHex(State.Config0, 8);
  DebugWrite(' (mode ');
  DebugWriteDecimal(PadMode(State.Config0));
  DebugWrite(', ');
  DebugWrite(PadEventName(State.Config0));
  if (State.Config0 and PadReceiveInverted) <> 0 then
    DebugWrite(', inverted');
  if (State.Config0 and PadRoutesMask) <> 0 then
    DebugWrite(', routed directly');
  if PadLevel(State.Config0) then
    DebugWrite(', high)')
  else
    DebugWrite(', low)');
end;

procedure ReportPadConnection(Soc: PIntelGpioSoc; constref Location: TIntelPadLocation;
  constref Before, After: TIntelPadState; constref Connection: TAcpiGpioConnection; Outcome: TIntelPadOutcome;
  InterruptConnected: Boolean);
var
  Group: PIntelPadGroup;
begin
  Group := IntelGpioGroup(Soc, Location.Group);
  DebugBeginMessage;
  DebugWriteTag('gpio');
  DebugWrite('GPIO ');
  DebugWriteDecimal(LongWord(Location.GpioNumber));
  DebugWrite(' = ');
  DebugWrite(Group^.Name);
  DebugWriteDecimal(Location.BitInGroup);
  DebugWrite(' (pad ');
  DebugWriteDecimal(Location.Pad);
  DebugWrite(', community ');
  DebugWriteDecimal(Location.Community);
  DebugWrite(' pad ');
  DebugWriteDecimal(Location.PadInCommunity);
  DebugWrite('): ');
  if Connection.LevelTriggered then
    DebugWrite('level')
  else
    DebugWrite('edge');
  case Connection.Polarity of
    GpioActiveLow: DebugWrite(', active low');
    GpioActiveBoth: DebugWrite(', both edges');
  else
    DebugWrite(', active high');
  end;
  DebugWrite('; owner ');
  if Before.Owner = PadOwnerHost then
    DebugWrite('host')
  else
    DebugWriteDecimal(Before.Owner);
  if Before.DriverMode then
    DebugWrite(', GPIO driver mode')
  else
    DebugWrite(', ACPI mode');
  if Before.Locked then
    DebugWrite(', locked')
  else
    DebugWrite(', unlocked');
  if Before.TransmitLocked then
    DebugWrite(' (TX locked)');
  DebugWriteLine('');
  DebugWriteTag('gpio');
  DebugWrite('  ');
  WritePadState(Before);
  DebugWrite(' -> ');
  WritePadState(After);
  DebugWrite(', PADCFG1 0x');
  DebugWriteHex(After.Config1, 8);
  DebugWrite(': ');
  DebugWrite(OutcomeText(Outcome));
  if (Outcome in [PadConnected, PadLockedOtherwise]) and not InterruptConnected then
    DebugWrite(' (the controller has no interrupt: the line is polled)');
  DebugWriteLine('');
  DebugEndMessage;
end;

end.
