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
  The AMD GPU's security processor, the PSP (docs/architecture/amd-graphics.md, "Firmware:
  the PSP loads it"), stage 4 of the bring-up: unless its secure OS
  already runs (C2PMSG_81 not zero), the bootloader is given the secure
  OS file's parts one by one (PSP 11: KDB, SPL, system driver, SOS; PSP
  13 adds the SoC, interface, debug, RAS and SPDM drivers, PSP 14 the
  SoC, interface, debug and RAS drivers and the key manager - each takes
  those its file has), each copied into a 1 MiB buffer in VRAM whose
  address (in MiB) goes to C2PMSG_36 and whose kind to C2PMSG_35; then
  the kernel-mode ring is created (4 KiB of 64-byte frames in VRAM:
  C2PMSG_69/70/71, then the command in C2PMSG_64), commands are 1 KiB
  buffers in VRAM named by a frame, the write pointer in C2PMSG_67, answered through a fence word
  the PSP writes; the table of contents is loaded (it says how large the
  trusted memory region must be), the TMR set up, and the SMU's
  firmware loaded (first, as Linux does on these chips). The other
  firmware (RLC, CP, SDMA, MES, IMU, DMCUB) is loaded by the stages that
  start those blocks. Every handshake has a timeout and a log line.

  Two things Linux does here are not done yet, and the log says so if
  they matter: two-stage memory training (psp_v11_0_memory_training,
  when the PSP's runtime database asks for it) and the firmware
  reservation update of some PSP 14 firmware.

  Translated from Linux's drivers/gpu/drm/amd/amdgpu/amdgpu_psp.c
  (psp_hw_start, psp_ring_init, psp_ring_cmd_submit, psp_cmd_submit_buf,
  psp_load_toc, psp_tmr_init, psp_tmr_load, psp_prep_tmr_cmd_buf,
  psp_execute_ip_fw_load, psp_load_smu_fw, psp_copy_fw,
  psp_early_init's flags, psp_check_pmfw_centralized_cstate_management),
  psp_v11_0.c, psp_v13_0.c and psp_v14_0.c (the bootloader, ring_create,
  the write pointer) and psp_gfx_if.h (the command, response and frame
  layouts), which carry this notice:

  Copyright 2016 Advanced Micro Devices, Inc.

  Permission is hereby granted, free of charge, to any person obtaining a
  copy of this software and associated documentation files (the "Software"),
  to deal in the Software without restriction, including without limitation
  the rights to use, copy, modify, merge, publish, distribute, sublicense,
  and/or sell copies of the Software, and to permit persons to whom the
  Software is furnished to do so, subject to the following conditions:

  The above copyright notice and this permission notice shall be included in
  all copies or substantial portions of the Software.

  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL
  THE COPYRIGHT HOLDER(S) OR AUTHOR(S) BE LIABLE FOR ANY CLAIM, DAMAGES OR
  OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE,
  ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR
  OTHER DEALINGS IN THE SOFTWARE.
}
unit AmdGpu.Psp;

{$mode objfpc}

interface

uses
  AmdGpu.Device,
  AmdGpu.FirmwareLoad;

{ Stage 4. False (logged) when the PSP did not come up; nothing after it
  runs then. }
function StartAmdPsp(Gpu: PAmdGpu): Boolean;

{ Gives the PSP firmware of PSP firmware type FirmwareType (psp_gfx_if.h's
  GFX_FW_TYPE_*) to load: its code, copied into VRAM. }
function LoadFirmwareThroughPsp(Gpu: PAmdGpu; const FirmwareFile: TAmdFirmwareFile; FirmwareType: LongWord;
  What: PChar): Boolean;

{ psp_hw_fini for what stage 4 did: the kernel-mode ring destroyed
  (psp_v13_0_ring_stop's GFX_CTRL_CMD_ID_DESTROY_RINGS); the TMR, in
  VRAM the driver no longer uses, is only let go of (psp_tmr_terminate
  frees its buffer object). The secure OS keeps running. }
{ amdgpu_psp_wait_for_bootloader, before the video BIOS's ASIC init
  (amdgpu_device_asic_init on GC 11 and later). }
function WaitForAmdPspBootloader(Gpu: PAmdGpu): Boolean;
procedure StopAmdPsp(Gpu: PAmdGpu);
{ What the PSP's state took from the heap: the secure OS's file and
  the state. }
procedure FreeAmdPsp(Gpu: PAmdGpu);

const
  PspFirmwareTypeCpMe = 1;
  PspFirmwareTypeCpPfp = 2;
  PspFirmwareTypeCpCe = 3;
  PspFirmwareTypeCpMec = 4;
  PspFirmwareTypeRlcG = 8;
  PspFirmwareTypeSdma0 = 9;
  PspFirmwareTypeSmu = 18;
  PspFirmwareTypeDmub = 51;

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  Kernel.Clock,
  Kernel.Scheduler,
  Debug.Output,
  AmdGpu.ChipFamilies,
  AmdGpu.Discovery,
  AmdGpu.FirmwareNames,
  AmdGpu.RegisterTypes,
  AmdGpu.Registers,
  AmdGpu.FirmwareFiles,
  AmdGpu.VramWindow,
  AmdGpu.Common,
  AmdGpu.Log,
  AmdGpu.Reg.Mp110,
  AmdGpu.Reg.Mp1302,
  AmdGpu.Reg.Mp1402;

const
  OneMegabyte = $100000;
  PspCommandBytes = $1000;
  PspFenceBytes = $1000;
  PspRingBytes = $1000;
  PspFrameBytes = 64;
  { PSP_TMR_SIZE and PSP_TMR_ALIGNMENT. }
  DefaultTmrBytes = $400000;
  TmrAlignment = $100000;

  { The bootloader's commands (enum psp_bootloader_cmd). }
  BootloaderLoadSystemDriver = $10000;
  BootloaderLoadSecureOs = $20000;
  BootloaderLoadKeyDatabase = $80000;
  BootloaderLoadSocDriver = $B0000;
  BootloaderLoadDebugDriver = $C0000;
  BootloaderLoadInterfaceDriver = $D0000;
  BootloaderLoadRasDriver = $E0000;
  BootloaderLoadKeyManagerDriver = $F0000;
  BootloaderLoadSplTable = $10000000;
  BootloaderLoadSpdmDriver = $20000000;

  BootloaderReady = $80000000;
  { The ring's mailbox: ready, and the answer's flag and status. }
  MailboxResponse = $80000000;
  MailboxMask = $8000FFFF;
  RingTypeKernelMode = 2;
  { psp_gfx_if.h's GFX_CTRL_CMD_ID_DESTROY_RINGS. }
  ControlDestroyRings = $00030000;
  { psp_v13_0_ring_stop's mdelay(20) after the command. }
  RingStopDelayMilliseconds = 20;

  { psp_gfx_cmd_id. }
  CommandSetupTmr = $05;
  CommandLoadIpFirmware = $06;
  CommandLoadToc = $20;

  { Dword places in the 1 KiB command buffer (psp_gfx_cmd_resp): the
    command id, the command's union, the response's status, firmware
    address and TMR size. }
  CommandIdWord = 2;
  CommandUnionWord = 7;
  ResponseStatusWord = 216;
  ResponseTmrSizeWord = 220;

  { psp_wait_for's 100 ms, tried this many times for the bootloader. }
  WaitMilliseconds = 100;
  CommandTimeoutMilliseconds = 2000;

type
  TPspRegisters = record
    Bootloader: TAmdRegister;     { C2PMSG_35 }
    BootloaderArgument: TAmdRegister; { C2PMSG_36 }
    Control: TAmdRegister;        { C2PMSG_64 }
    WritePointer: TAmdRegister;   { C2PMSG_67 }
    RingLow: TAmdRegister;        { C2PMSG_69 }
    RingHigh: TAmdRegister;       { C2PMSG_70 }
    RingSize: TAmdRegister;       { C2PMSG_71 }
    SignOfLife: TAmdRegister;     { C2PMSG_81 }
  end;

  PPspState = ^TPspState;
  TPspState = record
    Registers: TPspRegisters;
    BootloaderMask: LongWord;
    BootloaderTries: LongInt;
    { The parts this PSP's bootloader takes (its psp_funcs'
      bootloader_load_* routines), when the file has them. }
    BootloaderParts: set of TPspPart;
    { psp_v13_0_bootloader_load_spl gives the bootloader the KDB's bytes
      with the SPL command; Linux does so on every PSP 13, and so does
      this driver. }
    SplFromKeyDatabase: Boolean;
    { psp_early_init's flags for the chip. }
    AutoloadSupported: Boolean;
    BootTimeTmr: Boolean;
    PmfwCentralized: Boolean;
    SosFile: TAmdFirmwareFile;
    Sos: TPspSosFile;
    PrivateBuffer: TAmdVramPiece;
    CommandBuffer: TAmdVramPiece;
    FenceBuffer: TAmdVramPiece;
    Ring: TAmdVramPiece;
    Tmr: TAmdVramPiece;
    FenceValue: LongWord;
    RingCreated: Boolean;
  end;

function StateOf(Gpu: PAmdGpu): PPspState;
begin
  Result := PPspState(Gpu^.Psp);
end;

procedure ChooseRegisters(Gpu: PAmdGpu; State: PPspState);
var
  Mp0: LongWord;
begin
  Mp0 := AmdIpVersionBase(Gpu^.Mp0Version);
  if Gpu^.Generation = AmdGenerationNavi2x then
  begin
    State^.Registers.Bootloader := AmdGpu.Reg.Mp110.RegMp0SmnC2pmsg35;
    State^.Registers.BootloaderArgument := AmdGpu.Reg.Mp110.RegMp0SmnC2pmsg36;
    State^.Registers.Control := AmdGpu.Reg.Mp110.RegMp0SmnC2pmsg64;
    State^.Registers.WritePointer := AmdGpu.Reg.Mp110.RegMp0SmnC2pmsg67;
    State^.Registers.RingLow := AmdGpu.Reg.Mp110.RegMp0SmnC2pmsg69;
    State^.Registers.RingHigh := AmdGpu.Reg.Mp110.RegMp0SmnC2pmsg70;
    State^.Registers.RingSize := AmdGpu.Reg.Mp110.RegMp0SmnC2pmsg71;
    State^.Registers.SignOfLife := AmdGpu.Reg.Mp110.RegMp0SmnC2pmsg81;
    State^.BootloaderMask := $8000FFFF;
    State^.BootloaderTries := 20;
    State^.BootloaderParts := [PspPartKeyDatabase, PspPartSpl, PspPartSystemDriver];
    { MP0 11.0.x: autoload, no boot-time TMR, the SMU firmware loaded
      between the TMR's allocation and its setup. }
    State^.AutoloadSupported := True;
    State^.BootTimeTmr := False;
    State^.PmfwCentralized := True;
  end
  else if Gpu^.Generation = AmdGenerationNavi3x then
  begin
    State^.Registers.Bootloader := AmdGpu.Reg.Mp1302.RegMp0SmnC2pmsg35;
    State^.Registers.BootloaderArgument := AmdGpu.Reg.Mp1302.RegMp0SmnC2pmsg36;
    State^.Registers.Control := AmdGpu.Reg.Mp1302.RegMp0SmnC2pmsg64;
    State^.Registers.WritePointer := AmdGpu.Reg.Mp1302.RegMp0SmnC2pmsg67;
    State^.Registers.RingLow := AmdGpu.Reg.Mp1302.RegMp0SmnC2pmsg69;
    State^.Registers.RingHigh := AmdGpu.Reg.Mp1302.RegMp0SmnC2pmsg70;
    State^.Registers.RingSize := AmdGpu.Reg.Mp1302.RegMp0SmnC2pmsg71;
    State^.Registers.SignOfLife := AmdGpu.Reg.Mp1302.RegMp0SmnC2pmsg81;
    { psp_v13_0_wait_for_bootloader: C2PMSG_35 exactly 0x80000000, ten
      tries. }
    State^.BootloaderMask := $FFFFFFFF;
    State^.BootloaderTries := 10;
    State^.BootloaderParts := [PspPartKeyDatabase, PspPartSpl, PspPartSystemDriver, PspPartSocDriver,
      PspPartInterfaceDriver, PspPartDebugDriver, PspPartRasDriver, PspPartSpdmDriver];
    State^.SplFromKeyDatabase := True;
    { MP0 13.0.0, 13.0.7, 13.0.10: autoload, no boot-time TMR; the SMU
      firmware between the TMR's allocation and its setup on 13.0.0 and
      13.0.7 (DF C-states managed by the SMU), after the setup on 13.0.10. }
    State^.AutoloadSupported := True;
    State^.BootTimeTmr := False;
    State^.PmfwCentralized := (Mp0 = AmdIpVersion(13, 0, 0)) or (Mp0 = AmdIpVersion(13, 0, 7));
  end
  else
  begin
    State^.Registers.Bootloader := AmdGpu.Reg.Mp1402.RegMpaspSmnC2pmsg35;
    State^.Registers.BootloaderArgument := AmdGpu.Reg.Mp1402.RegMpaspSmnC2pmsg36;
    State^.Registers.Control := AmdGpu.Reg.Mp1402.RegMpaspSmnC2pmsg64;
    State^.Registers.WritePointer := AmdGpu.Reg.Mp1402.RegMpaspSmnC2pmsg67;
    State^.Registers.RingLow := AmdGpu.Reg.Mp1402.RegMpaspSmnC2pmsg69;
    State^.Registers.RingHigh := AmdGpu.Reg.Mp1402.RegMpaspSmnC2pmsg70;
    State^.Registers.RingSize := AmdGpu.Reg.Mp1402.RegMpaspSmnC2pmsg71;
    State^.Registers.SignOfLife := AmdGpu.Reg.Mp1402.RegMpaspSmnC2pmsg81;
    State^.BootloaderMask := $80000000;
    State^.BootloaderTries := 10;
    State^.BootloaderParts := [PspPartKeyDatabase, PspPartSpl, PspPartSystemDriver, PspPartSocDriver,
      PspPartInterfaceDriver, PspPartDebugDriver, PspPartRasDriver, PspPartKeyManagerDriver];
    { MP0 14.0.3: autoload and a boot-time TMR (the TMR is not set up by
      the driver), the SMU firmware first of the rest. }
    State^.AutoloadSupported := True;
    State^.BootTimeTmr := True;
    State^.PmfwCentralized := False;
  end;
end;

function SecureOsIsAlive(Gpu: PAmdGpu): Boolean;
begin
  Result := ReadIpRegister(Gpu, AmdIpMp0, StateOf(Gpu)^.Registers.SignOfLife) <> 0;
end;

function WaitForBootloaderOf(Gpu: PAmdGpu; State: PPspState): Boolean;
var
  Try_: LongInt;
begin
  for Try_ := 1 to State^.BootloaderTries do
  begin
    { Quietly but the last time. }
    if (ReadIpRegister(Gpu, AmdIpMp0, State^.Registers.Bootloader) and State^.BootloaderMask) = BootloaderReady then
      Exit(True);
    if Try_ < State^.BootloaderTries then
      SleepMilliseconds(WaitMilliseconds)
    else
      Exit(WaitForIpRegister(Gpu, AmdIpMp0, State^.Registers.Bootloader, State^.BootloaderMask, BootloaderReady,
        WaitMilliseconds, 'the PSP bootloader to be ready (C2PMSG_35 bit 31)'));
  end;
  Result := False;
end;

function WaitForBootloader(Gpu: PAmdGpu): Boolean;
begin
  Result := WaitForBootloaderOf(Gpu, StateOf(Gpu));
end;

function WaitForAmdPspBootloader(Gpu: PAmdGpu): Boolean;
var
  State: ^TPspState;
begin
  State := AllocateZeroedKernelMemory(SizeOf(TPspState));
  if State = nil then
    Exit(False);
  ChooseRegisters(Gpu, State);
  Result := WaitForBootloaderOf(Gpu, State);
  FreeKernelMemory(State);
end;

{ psp_copy_fw: into the 1 MiB private buffer, the rest zero. }
function CopyToPrivateBuffer(Gpu: PAmdGpu; Data: PByte; Bytes: LongWord): Boolean;
var
  State: PPspState;
begin
  State := StateOf(Gpu);
  if (Bytes = 0) or (Bytes > OneMegabyte) then
  begin
    AmdLog(Gpu, 'a PSP firmware part is empty or larger than 1 MiB');
    Exit(False);
  end;
  ZeroMemory(State^.PrivateBuffer.Cpu, OneMegabyte);
  CopyMemory(State^.PrivateBuffer.Cpu, Data, Bytes);
  FlushAmdHostDataPath(Gpu);
  Result := True;
end;

procedure LogPart(Gpu: PAmdGpu; Part: TPspPart; Text: PChar);
begin
  AmdLogBegin(Gpu);
  DebugWrite('PSP: ');
  DebugWrite(Text);
  DebugWrite(' ');
  DebugWrite(PspPartName(Part));
  DebugWrite(' (version 0x');
  DebugWriteHex(StateOf(Gpu)^.Sos.Parts[Part].Version, 1);
  DebugWrite(', ');
  DebugWriteDecimal(StateOf(Gpu)^.Sos.Parts[Part].Size);
  DebugWriteLine(' bytes)');
  AmdLogEnd;
end;

{ psp_v11_0_bootloader_load_component (and v13's and v14's): one part to
  the bootloader. Parts the file does not have, or this PSP does not
  take, are skipped. }
function LoadBootloaderPart(Gpu: PAmdGpu; Part: TPspPart; Command: LongWord): Boolean;
var
  State: PPspState;
  Place: TPspPartPlace;
begin
  State := StateOf(Gpu);
  Place := State^.Sos.Parts[Part];
  if not Place.Present or not (Part in State^.BootloaderParts) then
    Exit(True);
  if (Part = PspPartSpl) and State^.SplFromKeyDatabase then
  begin
    if not State^.Sos.Parts[PspPartKeyDatabase].Present then
      Exit(True);
    Place := State^.Sos.Parts[PspPartKeyDatabase];
    if not SecureOsIsAlive(Gpu) then
      AmdLog(Gpu, 'PSP: the SPL command gets the KDB''s bytes, as Linux''s psp_v13_0 gives them');
  end;
  if SecureOsIsAlive(Gpu) then
    Exit(True);
  LogPart(Gpu, Part, 'giving the bootloader the');
  if not WaitForBootloader(Gpu) or not CopyToPrivateBuffer(Gpu, State^.SosFile.Data + Place.Offset, Place.Size) then
    Exit(False);
  WriteIpRegister(Gpu, AmdIpMp0, State^.Registers.BootloaderArgument, LongWord(State^.PrivateBuffer.McAddress shr 20));
  WriteIpRegister(Gpu, AmdIpMp0, State^.Registers.Bootloader, Command);
  Result := WaitForBootloader(Gpu);
end;

{ psp_v11_0_bootloader_load_sos: the SOS, then its sign of life
  changes. }
function LoadSecureOs(Gpu: PAmdGpu): Boolean;
var
  State: PPspState;
  Place: TPspPartPlace;
  Before: LongWord;
  Deadline: QWord;
begin
  State := StateOf(Gpu);
  Place := State^.Sos.Parts[PspPartSos];
  if SecureOsIsAlive(Gpu) then
    Exit(True);
  LogPart(Gpu, PspPartSos, 'giving the bootloader the');
  if not WaitForBootloader(Gpu) or not CopyToPrivateBuffer(Gpu, State^.SosFile.Data + Place.Offset, Place.Size) then
    Exit(False);
  WriteIpRegister(Gpu, AmdIpMp0, State^.Registers.BootloaderArgument, LongWord(State^.PrivateBuffer.McAddress shr 20));
  WriteIpRegister(Gpu, AmdIpMp0, State^.Registers.Bootloader, BootloaderLoadSecureOs);
  { "There might be handshake issue with hardware which needs delay". }
  SleepMilliseconds(20);
  Before := ReadIpRegister(Gpu, AmdIpMp0, State^.Registers.SignOfLife);
  Deadline := UptimeMilliseconds + CommandTimeoutMilliseconds;
  while ReadIpRegister(Gpu, AmdIpMp0, State^.Registers.SignOfLife) = Before do
  begin
    if UptimeMilliseconds > Deadline then
    begin
      AmdLogHex(Gpu, 'PSP: the SOS gave no sign of life in 2 s; C2PMSG_81 stays ', Before);
      Exit(False);
    end;
    SleepMilliseconds(1);
  end;
  Result := True;
end;

function RunBootloader(Gpu: PAmdGpu): Boolean;
begin
  if SecureOsIsAlive(Gpu) then
  begin
    AmdLogHex(Gpu, 'PSP: the secure OS already runs; C2PMSG_81 = ',
      ReadIpRegister(Gpu, AmdIpMp0, StateOf(Gpu)^.Registers.SignOfLife));
    Exit(True);
  end;
  AmdLog(Gpu, 'PSP: the secure OS is not running; two-stage memory training is not done by this driver');
  Result := LoadBootloaderPart(Gpu, PspPartKeyDatabase, BootloaderLoadKeyDatabase) and
    LoadBootloaderPart(Gpu, PspPartSpl, BootloaderLoadSplTable) and
    LoadBootloaderPart(Gpu, PspPartSystemDriver, BootloaderLoadSystemDriver) and
    LoadBootloaderPart(Gpu, PspPartSocDriver, BootloaderLoadSocDriver) and
    LoadBootloaderPart(Gpu, PspPartInterfaceDriver, BootloaderLoadInterfaceDriver) and
    LoadBootloaderPart(Gpu, PspPartDebugDriver, BootloaderLoadDebugDriver) and
    LoadBootloaderPart(Gpu, PspPartRasDriver, BootloaderLoadRasDriver) and
    LoadBootloaderPart(Gpu, PspPartKeyManagerDriver, BootloaderLoadKeyManagerDriver) and
    LoadBootloaderPart(Gpu, PspPartSpdmDriver, BootloaderLoadSpdmDriver) and
    LoadSecureOs(Gpu);
  if Result then
    AmdLogHex(Gpu, 'PSP: the secure OS runs; C2PMSG_81 = ',
      ReadIpRegister(Gpu, AmdIpMp0, StateOf(Gpu)^.Registers.SignOfLife));
end;

{ psp_v11_0_ring_create (bare metal). }
function CreateRing(Gpu: PAmdGpu): Boolean;
var
  State: PPspState;
begin
  State := StateOf(Gpu);
  Result := False;
  if not WaitForIpRegister(Gpu, AmdIpMp0, State^.Registers.Control, MailboxMask, MailboxResponse,
    CommandTimeoutMilliseconds, 'the secure OS to be ready for its ring (C2PMSG_64)') then
    Exit;
  WriteIpRegister(Gpu, AmdIpMp0, State^.Registers.RingLow, LongWord(State^.Ring.McAddress));
  WriteIpRegister(Gpu, AmdIpMp0, State^.Registers.RingHigh, LongWord(State^.Ring.McAddress shr 32));
  WriteIpRegister(Gpu, AmdIpMp0, State^.Registers.RingSize, PspRingBytes);
  WriteIpRegister(Gpu, AmdIpMp0, State^.Registers.Control, LongWord(RingTypeKernelMode) shl 16);
  SleepMilliseconds(20);
  Result := WaitForIpRegister(Gpu, AmdIpMp0, State^.Registers.Control, MailboxMask, MailboxResponse,
    CommandTimeoutMilliseconds, 'the PSP to take its ring (C2PMSG_64)');
  State^.RingCreated := Result;
  if Result then
    AmdLogHex(Gpu, 'PSP: kernel-mode ring created at MC 0x', State^.Ring.McAddress);
end;

{ psp_ring_cmd_submit and psp_cmd_submit_buf: Command (1 KiB) is copied
  into the command buffer, a frame names it and the fence, the write
  pointer moves; then the fence word is polled. The response is copied
  back into Command. }
function SubmitCommand(Gpu: PAmdGpu; Command: PLongWord; What: PChar): Boolean;
var
  State: PPspState;
  WritePointer: LongWord;
  Frame: PLongWord;
  RingDwords: LongWord;
  Deadline: QWord;
  Fence: PLongWord;
begin
  Result := False;
  State := StateOf(Gpu);
  ZeroMemory(State^.CommandBuffer.Cpu, PspCommandBytes);
  CopyMemory(State^.CommandBuffer.Cpu, Command, 1024);
  Inc(State^.FenceValue);
  RingDwords := PspRingBytes div 4;
  WritePointer := ReadIpRegister(Gpu, AmdIpMp0, State^.Registers.WritePointer);
  if WritePointer mod RingDwords = 0 then
    Frame := PLongWord(State^.Ring.Cpu)
  else
    Frame := PLongWord(State^.Ring.Cpu + (WritePointer mod RingDwords) * 4);
  ZeroMemory(Frame, PspFrameBytes);
  Frame[0] := LongWord(State^.CommandBuffer.McAddress);
  Frame[1] := LongWord(State^.CommandBuffer.McAddress shr 32);
  Frame[3] := LongWord(State^.FenceBuffer.McAddress);
  Frame[4] := LongWord(State^.FenceBuffer.McAddress shr 32);
  Frame[5] := State^.FenceValue;
  FlushAmdHostDataPath(Gpu);
  WritePointer := (WritePointer + PspFrameBytes div 4) mod RingDwords;
  WriteIpRegister(Gpu, AmdIpMp0, State^.Registers.WritePointer, WritePointer);
  Fence := PLongWord(State^.FenceBuffer.Cpu);
  Deadline := UptimeMilliseconds + CommandTimeoutMilliseconds;
  InvalidateAmdHostDataPath(Gpu);
  while Fence^ <> State^.FenceValue do
  begin
    if UptimeMilliseconds > Deadline then
    begin
      AmdLogBegin(Gpu);
      DebugWrite('PSP: no answer in 2 s to ');
      DebugWrite(What);
      DebugWrite(' (fence 0x');
      DebugWriteHex(Fence^, 1);
      DebugWrite(', wanted 0x');
      DebugWriteHex(State^.FenceValue, 1);
      DebugWriteLine(')');
      AmdLogEnd;
      Exit;
    end;
    SleepMilliseconds(1);
    InvalidateAmdHostDataPath(Gpu);
  end;
  CopyMemory(Command, State^.CommandBuffer.Cpu, 1024);
  if Command[ResponseStatusWord] <> 0 then
  begin
    { Linux only warns: some firmware leaves a status that is not 0. }
    AmdLogBegin(Gpu);
    DebugWrite('PSP: ');
    DebugWrite(What);
    DebugWrite(' answered with status 0x');
    DebugWriteHex(Command[ResponseStatusWord], 1);
    DebugWriteLine('');
    AmdLogEnd;
  end;
  Result := True;
end;

function NewCommand(Id: LongWord): PLongWord;
begin
  Result := AllocateZeroedKernelMemory(1024);
  if Result <> nil then
    Result[CommandIdWord] := Id;
end;

{ psp_load_toc: the table of contents tells the TMR's size. }
function LoadTableOfContents(Gpu: PAmdGpu; out TmrBytes: LongWord): Boolean;
var
  State: PPspState;
  Place: TPspPartPlace;
  Command: PLongWord;
begin
  State := StateOf(Gpu);
  TmrBytes := DefaultTmrBytes;
  Place := State^.Sos.Parts[PspPartTableOfContents];
  if not Place.Present then
    Exit(True);
  Result := False;
  if not CopyToPrivateBuffer(Gpu, State^.SosFile.Data + Place.Offset, Place.Size) then
    Exit;
  Command := NewCommand(CommandLoadToc);
  if Command = nil then
    Exit;
  Command[CommandUnionWord] := LongWord(State^.PrivateBuffer.McAddress);
  Command[CommandUnionWord + 1] := LongWord(State^.PrivateBuffer.McAddress shr 32);
  Command[CommandUnionWord + 2] := Place.Size;
  Result := SubmitCommand(Gpu, Command, 'LOAD_TOC');
  if Result and (Command[ResponseTmrSizeWord] <> 0) then
    TmrBytes := Command[ResponseTmrSizeWord];
  FreeKernelMemory(Command);
end;

{ psp_tmr_init: the TMR's size from the TOC, naturally aligned. }
function AllocateTmr(Gpu: PAmdGpu): Boolean;
var
  TmrBytes: LongWord;
begin
  Result := LoadTableOfContents(Gpu, TmrBytes) and
    AllocateVramPiece(Gpu, TmrBytes, TmrAlignment, 'the PSP''s TMR', StateOf(Gpu)^.Tmr);
  if Result then
  begin
    AmdLogBegin(Gpu);
    DebugWrite('PSP: TMR of ');
    DebugWriteDecimal(TmrBytes div 1024);
    DebugWrite(' KiB at MC 0x');
    DebugWriteHex(StateOf(Gpu)^.Tmr.McAddress, 1);
    DebugWriteLine('');
    AmdLogEnd;
  end;
end;

{ psp_tmr_load (skipped with a boot-time TMR and autoload: PSP 14). }
function SetUpTmr(Gpu: PAmdGpu): Boolean;
var
  State: PPspState;
  Command: PLongWord;
  Physical: QWord;
begin
  State := StateOf(Gpu);
  if State^.BootTimeTmr and State^.AutoloadSupported then
    Exit(True);
  Command := NewCommand(CommandSetupTmr);
  if Command = nil then
    Exit(False);
  Physical := State^.Tmr.Offset + Gpu^.VramBaseOffset;
  Command[CommandUnionWord] := LongWord(State^.Tmr.McAddress);
  Command[CommandUnionWord + 1] := LongWord(State^.Tmr.McAddress shr 32);
  Command[CommandUnionWord + 2] := LongWord(State^.Tmr.Bytes);
  { tmr_flags: virt_phy_addr (both addresses given). }
  Command[CommandUnionWord + 3] := 2;
  Command[CommandUnionWord + 4] := LongWord(Physical);
  Command[CommandUnionWord + 5] := LongWord(Physical shr 32);
  Result := SubmitCommand(Gpu, Command, 'SETUP_TMR');
  FreeKernelMemory(Command);
end;

function LoadFirmwareThroughPsp(Gpu: PAmdGpu; const FirmwareFile: TAmdFirmwareFile; FirmwareType: LongWord;
  What: PChar): Boolean;
var
  Piece: TAmdVramPiece;
  Command: PLongWord;
begin
  Result := False;
  if Gpu^.Psp = nil then
    Exit;
  { Each firmware stays where it was copied: the PSP may read it again
    (on resume Linux gives the same buffers). }
  if not AllocateVramPiece(Gpu, FirmwareFile.Header.CodeBytes, 4096, What, Piece) then
    Exit;
  CopyMemory(Piece.Cpu, FirmwareFile.Data + FirmwareFile.Header.CodeOffset, FirmwareFile.Header.CodeBytes);
  FlushAmdHostDataPath(Gpu);
  Command := NewCommand(CommandLoadIpFirmware);
  if Command = nil then
    Exit;
  Command[CommandUnionWord] := LongWord(Piece.McAddress);
  Command[CommandUnionWord + 1] := LongWord(Piece.McAddress shr 32);
  Command[CommandUnionWord + 2] := FirmwareFile.Header.CodeBytes;
  Command[CommandUnionWord + 3] := FirmwareType;
  Result := SubmitCommand(Gpu, Command, What);
  FreeKernelMemory(Command);
  if Result then
  begin
    AmdLogBegin(Gpu);
    DebugWrite('PSP: loaded ');
    DebugWriteLine(What);
    AmdLogEnd;
  end;
end;

function LoadSmuFirmware(Gpu: PAmdGpu): Boolean;
var
  FirmwareFile: TAmdFirmwareFile;
begin
  Result := LoadAmdFirmware(Gpu, AmdFirmwareSmu, FirmwareFile) and
    LoadFirmwareThroughPsp(Gpu, FirmwareFile, PspFirmwareTypeSmu, 'the SMU firmware');
  ReleaseAmdFirmware(FirmwareFile);
end;

function AllocateBuffers(Gpu: PAmdGpu): Boolean;
var
  State: PPspState;
begin
  State := StateOf(Gpu);
  Result := AllocateVramPiece(Gpu, OneMegabyte, OneMegabyte, 'the PSP''s firmware buffer', State^.PrivateBuffer) and
    AllocateVramPiece(Gpu, PspCommandBytes, 4096, 'the PSP''s command buffer', State^.CommandBuffer) and
    AllocateVramPiece(Gpu, PspFenceBytes, 4096, 'the PSP''s fence', State^.FenceBuffer) and
    AllocateVramPiece(Gpu, PspRingBytes, 4096, 'the PSP''s ring', State^.Ring);
end;

function LoadSecureOsFile(Gpu: PAmdGpu): Boolean;
var
  State: PPspState;
  Parsed: TAmdFirmwareResult;
begin
  State := StateOf(Gpu);
  Result := False;
  if not LoadAmdFirmware(Gpu, AmdFirmwareSecureOs, State^.SosFile) then
    Exit;
  Parsed := ParsePspSosFile(State^.SosFile.Data, State^.SosFile.Bytes, State^.Sos);
  if Parsed <> FirmwareParsed then
  begin
    AmdLogBegin(Gpu);
    DebugWrite('PSP: the secure OS file is refused: ');
    DebugWriteLine(AmdFirmwareResultText(Parsed));
    AmdLogEnd;
    Exit;
  end;
  Result := True;
end;

function StartAmdPsp(Gpu: PAmdGpu): Boolean;
var
  State: PPspState;
begin
  Result := False;
  State := AllocateZeroedKernelMemory(SizeOf(TPspState));
  if State = nil then
    Exit;
  Gpu^.Psp := State;
  ChooseRegisters(Gpu, State);
  AmdLogBegin(Gpu);
  DebugWrite('PSP ');
  AmdWriteIpVersion(Gpu^.Mp0Version);
  if State^.BootTimeTmr then
    DebugWrite(': the firmware set the TMR up at boot')
  else
    DebugWrite(': the driver sets the TMR up');
  if State^.PmfwCentralized then
    DebugWriteLine(', the SMU firmware goes before the TMR''s setup')
  else
    DebugWriteLine(', the SMU firmware goes after the TMR''s setup');
  AmdLogEnd;
  if not OpenVramWindow(Gpu) or not AllocateBuffers(Gpu) or not LoadSecureOsFile(Gpu) then
    Exit;
  AmdAnnounceStep(Gpu, 'PSP: bootloader');
  if not RunBootloader(Gpu) then
    Exit;
  AmdAnnounceStep(Gpu, 'PSP: creating the kernel-mode ring');
  if not CreateRing(Gpu) then
    Exit;
  AmdAnnounceStep(Gpu, 'PSP: table of contents and trusted memory region');
  if not AllocateTmr(Gpu) then
    Exit;
  if State^.PmfwCentralized then
  begin
    AmdAnnounceStep(Gpu, 'PSP: the SMU firmware, before the TMR is set up');
    if not LoadSmuFirmware(Gpu) then
      Exit;
  end;
  if not SetUpTmr(Gpu) then
    Exit;
  if not State^.PmfwCentralized then
  begin
    AmdAnnounceStep(Gpu, 'PSP: the SMU firmware');
    if not LoadSmuFirmware(Gpu) then
      Exit;
  end;
  AmdLog(Gpu, 'PSP: up; the secure OS runs and the SMU firmware is loaded');
  Result := True;
end;

procedure StopAmdPsp(Gpu: PAmdGpu);
var
  State: PPspState;
begin
  State := StateOf(Gpu);
  if (State = nil) or not State^.RingCreated then
    Exit;
  WriteIpRegister(Gpu, AmdIpMp0, State^.Registers.Control, ControlDestroyRings);
  SleepMilliseconds(RingStopDelayMilliseconds);
  if WaitForIpRegister(Gpu, AmdIpMp0, State^.Registers.Control, MailboxMask, MailboxResponse,
    CommandTimeoutMilliseconds, 'the PSP to destroy its ring (C2PMSG_64)') then
    AmdLog(Gpu, 'PSP: kernel-mode ring destroyed');
  State^.RingCreated := False;
end;

procedure FreeAmdPsp(Gpu: PAmdGpu);
var
  State: PPspState;
begin
  State := StateOf(Gpu);
  if State = nil then
    Exit;
  ReleaseAmdFirmware(State^.SosFile);
  FreeKernelMemory(State);
  Gpu^.Psp := nil;
end;

end.
