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
  Which trigger mode and polarity a device's interrupt is programmed
  with.

  An extended interrupt descriptor (Interrupt (...), n) names a global
  system interrupt and says how it signals: taken as written.

  A legacy IRQ descriptor (IRQ (...), n: an ISA IRQ) is routed through
  the MADT: the global system interrupt its interrupt source override
  names, else the same number. Its trigger mode and polarity are the
  override's, else the ISA bus's (edge, active high), whatever the
  descriptor says, as Linux has always done (drivers/acpi/resource.c:
  only the MADT is trusted for legacy IRQs). Firmware is often careless
  with those descriptors' flags: AMD reference firmware's I2C, UART and
  GPIO controllers carry ISA IRQs, and following a descriptor where it
  differs from what Linux programs leaves the line in a state no driver
  of the hardware was ever tested in. One exception, Linux's too: IRQ 1
  (the PS/2 keyboard) keeps the descriptor's flags, as AMD Zen laptops
  have a level, active low keyboard line under an MADT that says
  otherwise.

  Plain Pascal (host tested by tools/TouchpadTest).
}
unit Firmware.LegacyIrqOverrides;

{$mode objfpc}

interface

type
  TInterruptProgramming = record
    GlobalInterrupt: LongWord;
    LevelTriggered: Boolean;
    ActiveLow: Boolean;
    { A legacy IRQ whose descriptor's flags were replaced by the MADT's
      (or the ISA defaults) because they differed. }
    DescriptorOverridden: Boolean;
  end;

const
  { The PS/2 keyboard's IRQ: its descriptor's flags are kept. }
  DescriptorTrustedIrq = 1;

{ Number, LevelTriggered, ActiveLow: as the descriptor says; IsIsaIrq: a
  legacy IRQ descriptor. Routed*: the MADT's routing of ISA IRQ Number
  (its override, else Number, edge, active high); ignored for extended
  descriptors. }
function ProgrammingOfInterrupt(Number: LongWord; LevelTriggered, ActiveLow, IsIsaIrq: Boolean;
  RoutedGlobalInterrupt: LongWord; RoutedLevelTriggered, RoutedActiveLow: Boolean): TInterruptProgramming;

implementation

function ProgrammingOfInterrupt(Number: LongWord; LevelTriggered, ActiveLow, IsIsaIrq: Boolean;
  RoutedGlobalInterrupt: LongWord; RoutedLevelTriggered, RoutedActiveLow: Boolean): TInterruptProgramming;
begin
  Result.GlobalInterrupt := Number;
  Result.LevelTriggered := LevelTriggered;
  Result.ActiveLow := ActiveLow;
  Result.DescriptorOverridden := False;
  if not IsIsaIrq then
    Exit;
  Result.GlobalInterrupt := RoutedGlobalInterrupt;
  if Number = DescriptorTrustedIrq then
    Exit;
  Result.LevelTriggered := RoutedLevelTriggered;
  Result.ActiveLow := RoutedActiveLow;
  Result.DescriptorOverridden := (LevelTriggered <> RoutedLevelTriggered) or (ActiveLow <> RoutedActiveLow);
end;

end.
