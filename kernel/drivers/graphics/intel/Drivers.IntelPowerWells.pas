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
  The display's power wells while the driver keeps the firmware's mode
  (docs/architecture/intel-graphics.md, "Bring-up order"). Each well is on while anyone
  requests it: the firmware (PWR_WELL_CTL1 and the AUX and DDI firmware
  registers), the driver (CTL2 and its AUX and DDI twins) or a debugger.
  The firmware's requests may go away (its runtime services, the DMC),
  so the driver requests every well the firmware requested: the request
  bits (2N+1) of the firmware's register are set in the driver's, and
  the state bits (2N) are waited for. Nothing is turned off. Display C
  states (DC5, DC6) are left as the firmware set them, and turned off
  when it set any (they need the DMC and the driver's care).
}
unit Drivers.IntelPowerWells;

{$mode objfpc}

interface

uses
  Drivers.IntelGpuState;

{ Requests what the firmware requested; False (logged) if a well did not
  come on in time. }
function KeepFirmwarePowerWells(Gpu: PIntelGpu): Boolean;
{ The well that holds audio playback (Linux's POWER_DOMAIN_AUDIO_PLAYBACK:
  PW_3 on display 12, PW_2 on display 13) requested by the driver and
  on; False if it did not come on in time. Not logged (it waits). }
function RequestIntelAudioPowerWell(Gpu: PIntelGpu): Boolean;

implementation

uses
  Runtime.Text,
  Debug.Output,
  Drivers.IntelMmio,
  Drivers.IntelDisplayRegisters;

const
  RequestBits = LongWord($AAAAAAAA);
  WellWaitMicroseconds = 20000;

type
  TWellPair = record
    Name: PChar;
    Firmware: LongWord;
    Driver: LongWord;
  end;

const
  WellPairs: array[0..2] of TWellPair = (
    (Name: 'main'; Firmware: PowerWellFirmwareRequests; Driver: PowerWellDriverRequests),
    (Name: 'AUX'; Firmware: PowerWellAuxFirmwareRequests; Driver: PowerWellAuxDriverRequests),
    (Name: 'DDI'; Firmware: PowerWellDdiFirmwareRequests; Driver: PowerWellDdiDriverRequests));

procedure LogWells(const Pair: TWellPair; Firmware, Driver, After: LongWord);
var
  Number: TNumberText;
begin
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWrite('power wells (');
  DebugWrite(Pair.Name);
  DebugWrite('): firmware 0x');
  DebugWrite(FormatUnsigned(Firmware, 16, 8, Number));
  DebugWrite(', driver 0x');
  DebugWrite(FormatUnsigned(Driver, 16, 8, Number));
  DebugWrite(', now 0x');
  DebugWriteLine(FormatUnsigned(After, 16, 8, Number));
  DebugEndMessage;
end;

function KeepPair(Gpu: PIntelGpu; const Pair: TWellPair): Boolean;
var
  Firmware: LongWord;
  Driver: LongWord;
  Wanted: LongWord;
  States: LongWord;
begin
  Firmware := IntelRead32(Gpu^.Mmio, Pair.Firmware);
  Driver := IntelRead32(Gpu^.Mmio, Pair.Driver);
  Wanted := (Firmware or Driver) and RequestBits;
  Result := True;
  if (Driver and RequestBits) <> Wanted then
  begin
    IntelWrite32(Gpu^.Mmio, Pair.Driver, Driver or Wanted);
    { Each requested well's state bit is the bit below its request. }
    States := Wanted shr 1;
    Result := IntelSpinFor(Gpu^.Mmio, Pair.Driver, States, States, WellWaitMicroseconds);
  end;
  LogWells(Pair, Firmware, Driver, IntelRead32(Gpu^.Mmio, Pair.Driver));
end;

function RequestIntelAudioPowerWell(Gpu: PIntelGpu): Boolean;
var
  WellIndex: LongInt;
  Request: LongWord;
  State: LongWord;
  Driver: LongWord;
begin
  { ICL_PW_CTL_IDX_PW_2 is 1, PW_3 2: request bit 2n+1, state bit 2n. }
  if Gpu^.Facts.DisplayVersion >= 13 then
    WellIndex := 1
  else
    WellIndex := 2;
  Request := LongWord(1) shl (2 * WellIndex + 1);
  State := LongWord(1) shl (2 * WellIndex);
  Driver := IntelRead32(Gpu^.Mmio, PowerWellDriverRequests);
  if (Driver and Request) = 0 then
    IntelWrite32(Gpu^.Mmio, PowerWellDriverRequests, Driver or Request);
  Result := IntelSpinFor(Gpu^.Mmio, PowerWellDriverRequests, State, State, WellWaitMicroseconds);
end;

function KeepFirmwarePowerWells(Gpu: PIntelGpu): Boolean;
var
  Index: LongInt;
  DcStates: LongWord;
begin
  Result := True;
  for Index := Low(WellPairs) to High(WellPairs) do
    if not KeepPair(Gpu, WellPairs[Index]) then
    begin
      DebugBeginMessage;
      DebugWriteTag('intel');
      DebugWrite('a ');
      DebugWrite(WellPairs[Index].Name);
      DebugWriteLine(' power well did not report on in time');
      DebugEndMessage;
      Result := False;
    end;
  DcStates := IntelRead32(Gpu^.Mmio, DcStateEnable);
  if (DcStates and DcStateEnableMask) <> 0 then
  begin
    IntelWrite32(Gpu^.Mmio, DcStateEnable, DcStates and not LongWord(DcStateEnableMask));
    DebugBeginMessage;
    DebugWriteTag('intel');
    DebugWriteLine('display C states (DC5/DC6) the firmware allowed are turned off');
    DebugEndMessage;
  end;
end;

end.
