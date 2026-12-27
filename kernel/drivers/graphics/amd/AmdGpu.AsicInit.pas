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
  Posting the GPU: the video BIOS's ASIC init through the AtomBIOS
  interpreter (AmdGpu.AtomInterpreter), as Linux 7.3.7's
  amdgpu_device_asic_init (amdgpu_device.c) runs it when
  amdgpu_device_need_post says the card is not posted (a laptop's
  discrete GPU the firmware left alone, or one back from power off):

  - GC 11 and later: the PSP's bootloader awaited
    (amdgpu_psp_wait_for_bootloader), then amdgpu_atomfirmware_asic_init
    with fb_reset: the boot engine and memory clocks from firmware_info
    v3.x into asic_init_parameters_v2_1 (engine flag b3NORMAL_ENGINE_INIT,
    memory flag 0), the ASIC_Init table only at format revision 2,
    content 1 or later;
  - before GC 11: amdgpu_atom_asic_init, the clocks at firmware_info's
    offsets 8 and 12 as the first two of 16 parameter dwords, neither 0;
  - the scratch the tables may use: amdgpu_atomfirmware_allocate_fb_
    scratch's size (vram_usagebyfirmware v2.1's driver part unless the
    block is the SR-IOV message reservation, else 20 KiB).

  Register accesses are the BAR's (dword indices); PLL and MC go nowhere,
  as amdgpu's cail_* routines. Passive level (the tables sleep).
}
unit AmdGpu.AsicInit;

{$mode objfpc}

interface

uses
  AmdGpu.Device;

{ Posts Gpu; False (logged) if it could not. }
function PostAmdGpu(Gpu: PAmdGpu): Boolean;
{ amdgpu_device_need_post through BIOS_SCRATCH_7 (True when unknown). }
function AmdGpuNeedsPost(Gpu: PAmdGpu): Boolean;

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  Kernel.Clock,
  Kernel.Scheduler,
  Debug.Output,
  AmdGpu.Log,
  AmdGpu.Discovery,
  AmdGpu.Registers,
  AmdGpu.AtomTables,
  AmdGpu.AtomInterpreter,
  AmdGpu.Psp;

const
  FirmwareInfoIndex = 4;
  AsicInitParameterDwords = 18;

function ReadRegister(Context: Pointer; Index: LongWord): LongWord;
begin
  Result := ReadRegisterDword(PAmdGpu(Context), Index);
end;

procedure WriteRegister(Context: Pointer; Index, Value: LongWord);
begin
  WriteRegisterDword(PAmdGpu(Context), Index, Value);
end;

procedure Delay(Context: Pointer; Microseconds: LongWord);
var
  Deadline: QWord;
begin
  if Microseconds >= 1000 then
  begin
    SleepMilliseconds(Microseconds div 1000);
    Exit;
  end;
  Deadline := ClockNanoseconds + QWord(Microseconds) * 1000;
  while ClockNanoseconds < Deadline do
    ;
end;

function Milliseconds(Context: Pointer): QWord;
begin
  Result := UptimeMilliseconds;
end;

procedure Message(Context: Pointer; Text: PChar; Value: LongWord);
begin
  AmdLogBegin(PAmdGpu(Context));
  DebugWrite('atombios: ');
  DebugWrite(Text);
  DebugWrite(' 0x');
  DebugWriteHex(Value, 1);
  DebugWriteLine('');
  AmdLogEnd;
end;

function ScratchBytesOf(Gpu: PAmdGpu): LongWord;
begin
  Result := AtomScratchBytes(Gpu^.Atom.HasVramUsage, Gpu^.Atom.Tables[AtomDataVramUsageByFirmware].ContentRevision,
    Gpu^.Atom.FirmwareRegionStartKib, Gpu^.Atom.DriverRegionKib);
end;

function AmdGpuNeedsPost(Gpu: PAmdGpu): Boolean;
var
  Scratch: LongWord;
begin
  Result := True;
  if not Gpu^.HasAtom or (Gpu^.Atom.BiosScratchStart = 0) then
    Exit;
  Scratch := ReadRegisterDword(Gpu, Gpu^.Atom.BiosScratchStart + 7);
  Result := (Scratch = AmdUnreachableValue) or ((Scratch and AtomScratch7AsicInitComplete) = 0);
end;

procedure SayResult(Gpu: PAmdGpu; Value: TAtomResult);
begin
  AmdLogBegin(Gpu);
  DebugWrite('ASIC init through the video BIOS: ');
  DebugWriteLine(AtomResultText(Value));
  AmdLogEnd;
end;

function PostAmdGpu(Gpu: PAmdGpu): Boolean;
var
  Context: PAtomContext;
  Parameters: array[0..AsicInitParameterDwords - 1] of LongWord;
  FormatRevision, ContentRevision: Byte;
  Size, Start: Word;
  Engine, Memory: LongWord;
  Value: TAtomResult;
  Count: LongInt;
begin
  Result := False;
  if (Gpu^.Bios = nil) or not Gpu^.HasAtom then
  begin
    AmdLog(Gpu, 'ASIC init: no video BIOS to run it from');
    Exit;
  end;
  Context := AllocateZeroedKernelMemory(SizeOf(TAtomContext));
  if Context = nil then
    Exit;
  if not ParseAtomContext(Context^, Gpu^.Bios, Gpu^.BiosBytes) then
  begin
    AmdLog(Gpu, 'ASIC init: the video BIOS is not an ATOM image');
    FreeKernelMemory(Context);
    Exit;
  end;
  Context^.Card.Context := Gpu;
  Context^.Card.ReadRegister := @ReadRegister;
  Context^.Card.WriteRegister := @WriteRegister;
  Context^.Card.Delay := @Delay;
  Context^.Card.Milliseconds := @Milliseconds;
  Context^.Card.Message := @Message;
  Context^.ScratchBytes := ScratchBytesOf(Gpu);
  Context^.Scratch := AllocateZeroedKernelMemory(Context^.ScratchBytes);
  if Context^.Scratch = nil then
  begin
    FreeKernelMemory(Context);
    Exit;
  end;
  ZeroMemory(@Parameters[0], SizeOf(Parameters));
  Value := AtomNoTable;
  Count := 0;
  Engine := Gpu^.Atom.BootEngineClock10Khz;
  Memory := Gpu^.Atom.BootMemoryClock10Khz;
  if AmdIpVersionBase(Gpu^.GcVersion) >= AmdIpVersion(11, 0, 0) then
  begin
    if not WaitForAmdPspBootloader(Gpu) then
      AmdLog(Gpu, 'ASIC init: the PSP bootloader did not say it is ready; going on as Linux does');
    if not AtomDataHeader(Context^, FirmwareInfoIndex, Size, FormatRevision, ContentRevision, Start) then
      AmdLog(Gpu, 'ASIC init: the video BIOS has no firmware_info')
    else if not AtomCommandHeader(Context^, AtomCommandAsicInit, FormatRevision, ContentRevision) or
       (FormatRevision <> 2) or (ContentRevision < 1) then
      AmdLog(Gpu, 'ASIC init: no ASIC_Init table of format 2.1 or later')
    else
      { fb_reset, as amdgpu_device_asic_init asks. }
      MakeAsicInitParameters(True, True, Engine, Memory, @Parameters[0], Count);
  end
  else if not MakeAsicInitParameters(False, True, Engine, Memory, @Parameters[0], Count) then
    AmdLog(Gpu, 'ASIC init: the firmware info gives no boot clocks');
  if Count > 0 then
  begin
    AmdLogBegin(Gpu);
    DebugWrite('ASIC init through the video BIOS: engine ');
    DebugWriteDecimal(Engine div 100);
    DebugWrite(' MHz, memory ');
    DebugWriteDecimal(Memory div 100);
    DebugWrite(' MHz, ');
    DebugWriteDecimal(Context^.ScratchBytes div 1024);
    DebugWriteLine(' KiB scratch');
    AmdLogEnd;
    Value := ExecuteAtomTable(Context^, AtomCommandAsicInit, @Parameters[0], Count);
    SayResult(Gpu, Value);
    Result := Value = AtomOk;
  end;
  FreeKernelMemory(Context^.Scratch);
  FreeKernelMemory(Context);
  if Result and not AmdGpuNeedsPost(Gpu) then
    Gpu^.AsicInitDone := True;
end;

end.
