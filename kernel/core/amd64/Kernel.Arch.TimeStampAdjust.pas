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
  Keeping the processors' time stamp counters in step through
  IA32_TSC_ADJUST (MSR 3Bh, CPUID 7 EBX bit 1), as Linux's
  tsc_store_and_check_tsc_adjust and tsc_verify_tsc_adjust
  (arch/x86/kernel/tsc_sync.c) do. The kernel's clock reads the
  counter of whichever processor it runs on, so every processor's
  must agree; firmware may leave a processor's adjustment different
  (a firmware bug, which Linux reports as such).

  The boot processor's adjustment is set to 0 where it is not (Linux
  does the same unless the platform resets its sockets apart), before
  the clock starts. Every other processor, at start-up and when woken
  from suspend to RAM, takes the boot processor's value where its own
  differs. One package is assumed (every machine this runs on): Linux
  compares within a package and leaves a hot-plugged package alone.

  Linux also measures the counters against each other where there is
  no TSC_ADJUST (check_tsc_warp); that is not done here yet.
}
unit Kernel.Arch.TimeStampAdjust;

{$mode objfpc}

interface

{ On the boot processor, before the clock starts. }
procedure SettleBootTimeStampAdjust;

{ On every other processor as it starts, before its clock does, and
  on any processor woken from suspend to RAM. Quiet: True if its value
  was changed (BootValue is what it had). }
function MatchTimeStampAdjust(out BootValue: Int64): Boolean;

{ The same, writing what was changed to the log (start-up only). }
procedure MatchAndReportTimeStampAdjust(ProcessorIndex: LongWord);

implementation

uses
  Kernel.Arch.Cpu,
  Debug.Output;

const
  MsrTimeStampAdjust = $3B;
  ExtendedFeaturesLeaf = 7;
  TimeStampAdjustBit = LongWord(1) shl 1;

var
  Supported: Boolean = False;
  Checked: Boolean = False;
  { What every processor's adjustment should be. }
  Reference: Int64 = 0;

function AdjustIsSupported: Boolean;
var
  Registers: TCpuidResult;
begin
  if not Checked then
  begin
    ExecuteCpuid(0, 0, Registers);
    if Registers.Eax >= ExtendedFeaturesLeaf then
    begin
      ExecuteCpuid(ExtendedFeaturesLeaf, 0, Registers);
      Supported := (Registers.Ebx and TimeStampAdjustBit) <> 0;
    end;
    Checked := True;
  end;
  Result := Supported;
end;

procedure SettleBootTimeStampAdjust;
var
  BootValue: Int64;
begin
  if not AdjustIsSupported then
    Exit;
  BootValue := Int64(ReadModelSpecificRegister(MsrTimeStampAdjust));
  Reference := 0;
  if BootValue = 0 then
    Exit;
  WriteModelSpecificRegister(MsrTimeStampAdjust, 0);
  DebugBeginMessage;
  DebugWriteTag('clock');
  DebugWrite('firmware bug: the boot processor''s TSC_ADJUST was ');
  DebugWriteSignedDecimal(BootValue);
  DebugWriteLine(', set to 0');
  DebugEndMessage;
end;

function MatchTimeStampAdjust(out BootValue: Int64): Boolean;
begin
  BootValue := 0;
  if not AdjustIsSupported then
    Exit(False);
  BootValue := Int64(ReadModelSpecificRegister(MsrTimeStampAdjust));
  Result := BootValue <> Reference;
  if Result then
    WriteModelSpecificRegister(MsrTimeStampAdjust, QWord(Reference));
end;

procedure MatchAndReportTimeStampAdjust(ProcessorIndex: LongWord);
var
  BootValue: Int64;
begin
  if not MatchTimeStampAdjust(BootValue) then
    Exit;
  DebugBeginMessage;
  DebugWriteTag('clock');
  DebugWrite('firmware bug: processor ');
  DebugWriteDecimal(ProcessorIndex);
  DebugWrite('''s TSC_ADJUST was ');
  DebugWriteSignedDecimal(BootValue);
  DebugWrite(', set to the boot processor''s ');
  DebugWriteSignedDecimal(Reference);
  DebugWriteLine('');
  DebugEndMessage;
end;

end.
