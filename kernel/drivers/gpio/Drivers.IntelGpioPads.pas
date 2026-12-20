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
  An Intel PCH GPIO pad's configuration (PADCFG0) as an interrupt line,
  the bits as Intel's pin controllers have them (Linux's pinctrl-intel
  and the BSDs name the same):

    bits 26-25  RXEVCFG: what raises the pad's GPI_IS: 0 level, 1 edge,
                2 nothing, 3 both edges
    bit 23      RXINV: the input inverted first (an active-low line
                then reads as asserted when low; a falling edge becomes
                a rising one)
    bits 20-17  routes to the I/O APIC, SCI, SMI and NMI directly (all
                cleared: the line goes through GPI_IS and the
                controller's own interrupt)
    bits 13-10  PMODE: 0 the pad is a GPIO, else a native function
    bit 9       GPIORXDIS: the input buffer off
    bit 8       GPIOTXDIS: the output buffer off
    bit 1       GPIORXSTATE: the pad's level (before RXINV)
    bit 0       GPIOTXSTATE

  An interrupt pad is a GPIO with its input on and output off, the event
  as the GpioInt says (level or edge; both edges if it asks for both),
  inverted when the line is active low.

  Plain Pascal, host tested (tools/IntelTouchpadTest).
}
unit Drivers.IntelGpioPads;

{$mode objfpc}

interface

const
  PadConfig0 = $0;
  PadConfig1 = $4;

  PadEventMask = $06000000;
  PadEventLevel = $00000000;
  PadEventEdge = $02000000;
  PadEventNone = $04000000;
  PadEventBothEdges = $06000000;
  PadReceiveInverted = $00800000;
  PadRouteIoApic = $00100000;
  PadRouteSci = $00080000;
  PadRouteSmi = $00040000;
  PadRouteNmi = $00020000;
  PadRoutesMask = PadRouteIoApic or PadRouteSci or PadRouteSmi or PadRouteNmi;
  PadModeMask = $00003C00;
  PadModeShift = 10;
  PadReceiveDisabled = $00000200;
  PadTransmitDisabled = $00000100;
  PadReceiveState = $00000002;
  PadTransmitState = $00000001;

  { PADCFG1: the termination (pull) bits 13-10. }
  PadTerminationMask = $00003C00;
  PadTerminationShift = 10;

  { PAD_OWN: four bits a pad, 0 the host. }
  PadOwnerMask = $F;
  PadOwnerHost = 0;

type
  { A pad's registers as read. }
  TIntelPadState = record
    Config0: LongWord;
    Config1: LongWord;
    { PAD_OWN's four bits: PadOwnerHost or another agent. }
    Owner: LongWord;
    { HOSTSW_OWN: the GPIO driver's (else ACPI's). }
    DriverMode: Boolean;
    Locked: Boolean;
    TransmitLocked: Boolean;
  end;

  TIntelPadOutcome = (
    PadConnected,
    { Locked by the firmware with another configuration: used as it is. }
    PadLockedOtherwise,
    { Another agent's (the management engine's, ...): refused. }
    PadNotHostOwned,
    { ACPI owns it: its interrupt status never sets; refused. }
    PadInAcpiMode);

{ PADCFG0 Current made an interrupt line: a GPIO with its input on and
  output off, no direct routes, the event and inversion for the line. }
function InterruptPadConfig(Current: LongWord; LevelTriggered, ActiveLow, BothEdges: Boolean): LongWord;
{ The configuration already does what InterruptPadConfig would make it
  (for a locked pad, which cannot be changed). }
function PadConfigServesInterrupt(Current: LongWord; LevelTriggered, ActiveLow, BothEdges: Boolean): Boolean;
function PadMode(Config0: LongWord): LongWord;
function PadEventName(Config0: LongWord): PChar;
function PadLevel(Config0: LongWord): Boolean;
{ The four ownership bits of the pad at Shift in its PAD_OWN register. }
function PadOwner(Ownership, Shift: LongWord): LongWord;
{ The pad's bit in its group's registers (HOSTSW_OWN, GPI_IS, GPI_IE,
  PADCFGLOCK). }
function GroupBit(BitInGroup: LongWord): LongWord;

implementation

function InterruptPadConfig(Current: LongWord; LevelTriggered, ActiveLow, BothEdges: Boolean): LongWord;
begin
  Result := Current and not (PadModeMask or PadRoutesMask or PadReceiveDisabled or PadEventMask or
    PadReceiveInverted);
  Result := Result or PadTransmitDisabled;
  if BothEdges then
    Result := Result or PadEventBothEdges
  else
  begin
    if LevelTriggered then
      Result := Result or PadEventLevel
    else
      Result := Result or PadEventEdge;
    if ActiveLow then
      Result := Result or PadReceiveInverted;
  end;
end;

function PadConfigServesInterrupt(Current: LongWord; LevelTriggered, ActiveLow, BothEdges: Boolean): Boolean;
const
  Relevant = PadModeMask or PadRoutesMask or PadReceiveDisabled or PadEventMask or PadReceiveInverted;
begin
  Result := (Current and Relevant) =
    (InterruptPadConfig(Current, LevelTriggered, ActiveLow, BothEdges) and Relevant);
end;

function PadMode(Config0: LongWord): LongWord;
begin
  Result := (Config0 and PadModeMask) shr PadModeShift;
end;

function PadEventName(Config0: LongWord): PChar;
begin
  case Config0 and PadEventMask of
    PadEventLevel: Result := 'level';
    PadEventEdge: Result := 'edge';
    PadEventNone: Result := 'no event';
  else
    Result := 'both edges';
  end;
end;

function PadLevel(Config0: LongWord): Boolean;
begin
  Result := (Config0 and PadReceiveState) <> 0;
end;

function PadOwner(Ownership, Shift: LongWord): LongWord;
begin
  Result := (Ownership shr Shift) and PadOwnerMask;
end;

function GroupBit(BitInGroup: LongWord): LongWord;
begin
  Result := LongWord(1) shl BitInGroup;
end;

end.
