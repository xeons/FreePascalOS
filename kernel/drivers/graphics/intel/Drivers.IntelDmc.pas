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

  The loading sequence follows Linux's
  drivers/gpu/drm/i915/display/intel_dmc.c (gen9_set_dc_state_debugmask,
  disable_all_event_handlers, dmc_load_program, dmc_load_mmio,
  disable_dmc_evt and fixup_dmc_evt for the main DMC):

  Copyright 2014 Intel Corporation

  Permission is hereby granted, free of charge, to any person obtaining a
  copy of this software and associated documentation files (the "Software"),
  to deal in the Software without restriction, including without limitation
  the rights to use, copy, modify, merge, publish, distribute, sublicense,
  and/or sell copies of the Software, and to permit persons to whom the
  Software is furnished to do so, subject to the following conditions:

  The above copyright notice and this permission notice (including the next
  paragraph) shall be included in all copies or substantial portions of the
  Software.

  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL
  THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
  LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
  FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS
  IN THE SOFTWARE.
}

{
  Loading the display microcontroller's main program (docs/architecture/intel-graphics.md,
  "Bring-up order", step 4) with intel.dmc=on: the file (adlp_dmc.bin,
  else adlp_dmc_ver2_16.bin; tgl_dmc_ver2_12.bin; glk_dmc_ver1_04.bin,
  bxt_dmc_ver1_07.bin) parsed and checked
  (Drivers.IntelDmcFirmware), the DMC's event handlers turned off, its
  program written to its memory, its start-up MMIO writes made (Tiger
  Lake's flip queue and HRR events left off, as Linux does), the first
  dword read back. It only matters for the display C states, which stay
  off, so it is off by default until they come; the pipe DMCs are not
  loaded. The boot log is flushed first.
}
unit Drivers.IntelDmc;

{$mode objfpc}

interface

uses
  Drivers.IntelGpuState;

{ Loads the main DMC (logged either way); its program is kept for
  ReloadIntelDmc. }
procedure LoadIntelDmc(Gpu: PIntelGpu);
{ intel_dmc_load_program after the display core lost the DMC's memory
  (DC9, suspend): the kept program written again; Gpu^.DmcLoaded says
  whether it read back. Not logged (the display power lock is held). }
procedure ReloadIntelDmc(Gpu: PIntelGpu);

implementation

uses
  Memory.KernelHeap,
  Io.Firmware,
  Io.BootLogFile,
  Debug.Output,
  Drivers.IntelPlatforms,
  Drivers.IntelMmio,
  Drivers.IntelDmcFirmware;

const
  DcStateDebug = $45520;
  DcStateDebugMaskCores = $1;
  DcStateDebugMaskMemoryUp = $2;
  EventHandlers = 8;
  EventHandlerAddressFirst = $8F004;
  EventControlFirst = $8F034;
  EventControlEnable = LongWord($80000000);
  EventTypeEdge01 = 3 shl 16;
  EventIdMask = $FF00;
  EventIdShift = 8;
  EventFalse = $01;
  EventClockMillisecond = $BF;
  EventVblankDelayedA = $2E;
  EventVblankA = $32;
  BootLogFlushMilliseconds = 3000;

type
  TArrival = record
    Arrived: Boolean;
    Data: PByte;
    Size: QWord;
  end;
  PArrival = ^TArrival;

var
  KeptData: PByte;
  KeptFirmware: TIntelDmcProgram;

procedure Arrived(Context: Pointer; Data: PByte; Size: QWord);
var
  Arrival: PArrival;
begin
  Arrival := PArrival(Context);
  Arrival^.Data := Data;
  Arrival^.Size := Size;
  Arrival^.Arrived := True;
end;

procedure Log(What: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWriteLine(What);
  DebugEndMessage;
end;

{ The file Name read (the volumes are mounted by the time the displays
  start, so the answer comes at once); nil if it is not there. }
function ReadFirmware(Name: PChar; out Size: QWord): PByte;
var
  Arrival: PArrival;
begin
  Result := nil;
  Size := 0;
  if Name = nil then
    Exit;
  { On the heap: a late answer (no volume yet) lands here and is
    dropped. }
  Arrival := AllocateZeroedKernelMemory(SizeOf(TArrival));
  if Arrival = nil then
    Exit;
  RequestFirmware(Name, @Arrived, Arrival);
  if not Arrival^.Arrived then
  begin
    Log('the DMC file was not delivered at once (no system volume yet): not loaded');
    Exit;
  end;
  Result := Arrival^.Data;
  Size := Arrival^.Size;
  FreeKernelMemory(Arrival);
end;

function EventControlRegister(Address: LongWord): Boolean;
begin
  Result := (Address >= EventControlFirst) and (Address < EventControlFirst + EventHandlers * 4);
end;

{ The value a start-up write gets (Linux's dmc_mmiodata for the main DMC). }
function StartupValue(Gpu: PIntelGpu; Address, Value: LongWord): LongWord;
var
  EventId: LongWord;
begin
  Result := Value;
  if (Gpu^.Facts.Platform <> IntelPlatformTigerLake) or not EventControlRegister(Address) then
    Exit;
  EventId := (Value and EventIdMask) shr EventIdShift;
  { The HRR event (Tiger Lake's firmware names the undelayed vblank for
    it) and the flip queue's clock event stay off. }
  if (EventId = EventClockMillisecond) or (EventId = EventVblankDelayedA) or (EventId = EventVblankA) then
    Result := (Value and EventControlEnable) or EventTypeEdge01 or (EventFalse shl EventIdShift);
end;

procedure Load(Gpu: PIntelGpu; Data: PByte; const Firmware: TIntelDmcProgram);
var
  Index: Integer;
  Program_: PLongWord;
begin
  { disable_all_event_handlers: display 12 on (the Gen9 LP DMC's own
    MMIO writes set its handlers up). }
  if Gpu^.Facts.DisplayVersion >= 12 then
    for Index := 0 to EventHandlers - 1 do
    begin
      IntelWrite32(Gpu^.Mmio, EventControlFirst + Index * 4, EventTypeEdge01 or (EventFalse shl EventIdShift));
      IntelWrite32(Gpu^.Mmio, EventHandlerAddressFirst + Index * 4, 0);
    end;
  Program_ := PLongWord(Data + Firmware.ProgramOffset);
  for Index := 0 to Firmware.ProgramDwords - 1 do
    IntelWrite32(Gpu^.Mmio, Firmware.LoadAddress + Index * 4, Program_[Index]);
  for Index := 0 to Firmware.MmioCount - 1 do
    IntelWrite32(Gpu^.Mmio, Firmware.MmioAddresses[Index],
      StartupValue(Gpu, Firmware.MmioAddresses[Index], Firmware.MmioValues[Index]));
  Gpu^.DmcLoaded := IntelRead32(Gpu^.Mmio, Firmware.LoadAddress) = Program_[0];
  { intel_dmc_load_program: gen9_set_dc_state_debugmask once the
    programs are in. }
  IntelModify32(Gpu^.Mmio, DcStateDebug, DcStateDebugMaskCores or DcStateDebugMaskMemoryUp,
    DcStateDebugMaskCores or DcStateDebugMaskMemoryUp);
end;

function TryFile(Gpu: PIntelGpu; Name: PChar): Boolean;
var
  Data: PByte;
  Size: QWord;
  Firmware: TIntelDmcProgram;
begin
  Result := False;
  Data := ReadFirmware(Name, Size);
  if Data = nil then
    Exit;
  ParseDmcFirmware(Data, LongWord(Size), Firmware);
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWrite(Name);
  if not Firmware.Valid then
  begin
    DebugWrite(' refused: ');
    DebugWriteLine(Firmware.Refusal);
    DebugEndMessage;
    FreeKernelMemory(Data);
    Exit;
  end;
  { parse_dmc_fw_header: a payload above the platform's size is refused. }
  if QWord(Firmware.ProgramDwords) * 4 > Gpu^.Facts.DmcMaximumBytes then
  begin
    DebugWriteLine(' refused: its program is larger than the platform''s DMC memory');
    DebugEndMessage;
    FreeKernelMemory(Data);
    Exit;
  end;
  DebugWrite(': DMC ');
  DebugWriteDecimal(Firmware.Version shr 16);
  DebugWrite('.');
  DebugWriteDecimal(Firmware.Version and $FFFF);
  DebugWrite(', ');
  DebugWriteDecimal(Firmware.ProgramDwords);
  DebugWriteLine(' dwords; loading');
  DebugEndMessage;
  FlushBootLogFile(BootLogFlushMilliseconds);
  Load(Gpu, Data, Firmware);
  if Gpu^.DmcLoaded then
  begin
    KeptData := Data;
    KeptFirmware := Firmware;
  end
  else
    FreeKernelMemory(Data);
  if Gpu^.DmcLoaded and Gpu^.Facts.IsGen9LowPower then
    Log('the main DMC is loaded (DC5 when the display power wells are all off)')
  else if Gpu^.DmcLoaded then
    Log('the main DMC is loaded (display C states stay off)')
  else
    Log('the main DMC''s program did not read back: the DMC is not used');
  Result := True;
end;

procedure ReloadIntelDmc(Gpu: PIntelGpu);
begin
  if KeptData = nil then
    Exit;
  Load(Gpu, KeptData, KeptFirmware);
end;

procedure LoadIntelDmc(Gpu: PIntelGpu);
begin
  if not TryFile(Gpu, Gpu^.Facts.DmcFirmware) and not TryFile(Gpu, Gpu^.Facts.DmcFallbackFirmware) then
    Log('no DMC file could be loaded; the display works without it');
end;

end.
