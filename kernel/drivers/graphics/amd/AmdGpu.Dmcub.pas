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
  DMCUB, the display's microcontroller (docs/architecture/
  amd-laptop-graphics.md, "Phoenix (RDNA3 integrated)"), as the firmware
  left it running: on DCN 3.1 the panel's power sequencing, its PWM
  backlight (through ABM) and PSR are DMCUB's, so the driver talks to
  it rather than to those registers. Its command ring (inbox 1) lies in
  the memory window CW4: DMCUB sees it at INBOX1_BASE_ADDRESS, the GPU
  at CW4's offset (an MC address in VRAM, here the carve-out), the
  processor through the carve-out. A command is 64 bytes, written at
  the ring's write pointer; the new pointer in INBOX1_WPTR starts it and
  DMCUB's read pointer catching up says it is done.

  Only a DMCUB that is enabled, says its firmware and mailbox are ready
  (DMCUB_SCRATCH0's boot status) and has a ring in the carve-out is
  used; loading DMCUB's firmware (through PSP 13.0.4) is not done yet.

  The ring and the commands follow Linux's drivers/gpu/drm/amd/display/
  dmub (dmub_srv.c, dmub_dcn31.c, inc/dmub_cmd.h) and dc/dce/
  dmub_abm_lcd.c (dmub_abm_set_backlight_level), which carry this
  notice:

  Copyright 2019 Advanced Micro Devices, Inc.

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
unit AmdGpu.Dmcub;

{$mode objfpc}
{$pointermath on}

interface

uses
  AmdGpu.Device,
  AmdGpu.DmcubCommands;

{ Finds a running DMCUB's command ring; False, logged, if there is none
  the driver can use. }
function OpenAmdDmcub(Gpu: PAmdGpu): Boolean;

{ Sends Command and waits (at most TimeoutMilliseconds) until DMCUB has
  taken it. }
function SendAmdDmcubCommand(Gpu: PAmdGpu; const Command: TDmcubCommand; TimeoutMilliseconds: LongWord): Boolean;

{ DM_DMUB_WAIT_TYPE_WAIT_WITH_REPLY: Command sent, DMCUB idle again, and
  the reply it wrote over the command's slot copied back
  (dmub_rb_get_return_data). }
function SendAmdDmcubCommandWithReply(Gpu: PAmdGpu; var Command: TDmcubCommand; TimeoutMilliseconds: LongWord): Boolean;

{ ABM's backlight: Level 0..65535 of the PWM's range (at once), for
  panel Panel (0: the first eDP). }
function SetAmdDmcubBacklight(Gpu: PAmdGpu; Level: Word; Panel: LongWord): Boolean;

{ The ring's mapping let go of (DMCUB itself is the firmware's and keeps
  running, as Linux's dm_dmub_hw_fini leaves a DMCUB it did not load). }
procedure CloseAmdDmcub(Gpu: PAmdGpu);

implementation

uses
  Kernel.Clock,
  Kernel.Scheduler,
  Memory.DeviceMapping,
  Debug.Output,
  AmdGpu.Discovery,
  AmdGpu.RegisterTypes,
  AmdGpu.Registers,
  AmdGpu.Log,
  AmdGpu.Reg.Dcn314;

const
  { dmub_fw_boot_status: the firmware runs, its mailbox is ready. }
  BootStatusFirmwareRunning = $01;
  BootStatusMailboxReady = $02;
  RingLargestBytes = 64 * 1024;

type
  TDmcubState = record
    Ring: PByte;
    RingBytes: LongWord;
    WritePointer: LongWord;
  end;
  PDmcubState = ^TDmcubState;

var
  { One integrated GPU a machine; the ring's mapping. }
  States: array[0..3] of TDmcubState;
  StateCount: LongInt;
  StateOwners: array[0..3] of PAmdGpu;

function StateOf(Gpu: PAmdGpu): PDmcubState;
var
  Index: LongInt;
begin
  for Index := 0 to StateCount - 1 do
    if StateOwners[Index] = Gpu then
      Exit(@States[Index]);
  Result := nil;
end;

function DmcubKnown(Gpu: PAmdGpu): Boolean;
begin
  Result := Gpu^.HasDcn and (Gpu^.DcnVersion = AmdIpVersion(3, 1, 4));
end;

function ReadDcn(Gpu: PAmdGpu; const Register: TAmdRegister): LongWord;
begin
  Result := ReadIpRegister(Gpu, AmdIpDcn, Register);
end;

function OpenAmdDmcub(Gpu: PAmdGpu): Boolean;
var
  Status, Base, Size, Top, WindowBase: LongWord;
  McAddress, Offset: QWord;
  State: PDmcubState;
  Ring: PByte;
begin
  Result := False;
  if StateOf(Gpu) <> nil then
    Exit(True);
  if not DmcubKnown(Gpu) or (StateCount > High(States)) then
    Exit;
  if GetRegisterField(ReadDcn(Gpu, RegDmcubCntl), FieldDmcubCntlDmcubEnable) = 0 then
  begin
    AmdLog(Gpu, 'DMCUB: not running (the firmware did not start it); its commands (ABM backlight, panel power, ' +
      'PSR) are not available');
    Exit;
  end;
  Status := ReadDcn(Gpu, RegDmcubScratch0);
  Base := ReadDcn(Gpu, RegDmcubInbox1BaseAddress);
  Size := ReadDcn(Gpu, RegDmcubInbox1Size);
  Top := ReadDcn(Gpu, RegDmcubRegion3Cw4TopAddress);
  WindowBase := ReadDcn(Gpu, RegDmcubRegion3Cw4BaseAddress);
  McAddress := (QWord(ReadDcn(Gpu, RegDmcubRegion3Cw4OffsetHigh)) shl 32) or ReadDcn(Gpu, RegDmcubRegion3Cw4Offset);
  AmdLogBegin(Gpu);
  DebugWrite('DMCUB: running, boot status 0x');
  DebugWriteHex(Status, 1);
  DebugWrite(', inbox 1 at 0x');
  DebugWriteHex(Base, 1);
  DebugWrite(' (');
  DebugWriteDecimal(Size);
  DebugWrite(' bytes), window 4 at 0x');
  DebugWriteHex(WindowBase, 1);
  DebugWrite(' = MC 0x');
  DebugWriteHex(McAddress, 1);
  DebugWriteLine('');
  AmdLogEnd;
  if ((Status and BootStatusFirmwareRunning) = 0) or ((Status and BootStatusMailboxReady) = 0) then
  begin
    AmdLog(Gpu, 'DMCUB: its mailbox is not ready; not used');
    Exit;
  end;
  if (GetRegisterField(Top, FieldDmcubRegion3Cw4TopAddressDmcubRegion3Cw4Enable) = 0) or (Base < WindowBase) or
     (Size = 0) or (Size > RingLargestBytes) or ((Size mod DmcubCommandBytes) <> 0) or
     (Base + Size - 1 > GetRegisterField(Top, FieldDmcubRegion3Cw4TopAddressDmcubRegion3Cw4TopAddress)) then
  begin
    AmdLog(Gpu, 'DMCUB: inbox 1 is not inside window 4; not used');
    Exit;
  end;
  McAddress := McAddress + (Base - WindowBase);
  if (McAddress < Gpu^.VramMcBase) or (McAddress + Size - 1 > Gpu^.VramMcTop) or (Gpu^.VramCpuPhysical = 0) then
  begin
    AmdLog(Gpu, 'DMCUB: inbox 1 is not in VRAM (the carve-out); not used');
    Exit;
  end;
  Offset := McAddress - Gpu^.VramMcBase;
  Ring := MapDeviceMemory(Gpu^.VramCpuPhysical + Offset, Size);
  if Ring = nil then
    Exit;
  State := @States[StateCount];
  StateOwners[StateCount] := Gpu;
  Inc(StateCount);
  State^.Ring := Ring;
  State^.RingBytes := Size;
  State^.WritePointer := ReadDcn(Gpu, RegDmcubInbox1Wptr) mod Size;
  AmdLog(Gpu, 'DMCUB: inbox 1 mapped; commands go to the firmware''s DMCUB');
  Result := True;
end;

function SendAmdDmcubCommand(Gpu: PAmdGpu; const Command: TDmcubCommand; TimeoutMilliseconds: LongWord): Boolean;
var
  State: PDmcubState;
  Next: LongWord;
  Deadline: QWord;
  Index: LongInt;
begin
  Result := False;
  State := StateOf(Gpu);
  if State = nil then
    Exit;
  Next := (State^.WritePointer + DmcubCommandBytes) mod State^.RingBytes;
  { dmub_rb_full: one slot is always left empty. }
  if Next = ReadDcn(Gpu, RegDmcubInbox1Rptr) mod State^.RingBytes then
    Exit;
  for Index := 0 to DmcubCommandBytes div 4 - 1 do
    PLongWord(State^.Ring + State^.WritePointer)[Index] := PLongWord(@Command[0])[Index];
  State^.WritePointer := Next;
  WriteIpRegister(Gpu, AmdIpDcn, RegDmcubInbox1Wptr, Next);
  Deadline := UptimeMilliseconds + TimeoutMilliseconds;
  repeat
    if ReadDcn(Gpu, RegDmcubInbox1Rptr) mod State^.RingBytes = Next then
      Exit(True);
    SleepMilliseconds(1);
  until UptimeMilliseconds > Deadline;
  AmdLog(Gpu, 'DMCUB: a command was not taken in time');
end;

function SendAmdDmcubCommandWithReply(Gpu: PAmdGpu; var Command: TDmcubCommand; TimeoutMilliseconds: LongWord): Boolean;
var
  State: PDmcubState;
  Slot: LongWord;
  Index: LongInt;
begin
  Result := False;
  State := StateOf(Gpu);
  if State = nil then
    Exit;
  Slot := State^.WritePointer;
  if not SendAmdDmcubCommand(Gpu, Command, TimeoutMilliseconds) then
    Exit;
  for Index := 0 to DmcubCommandBytes div 4 - 1 do
    PLongWord(@Command[0])[Index] := PLongWord(State^.Ring + Slot)[Index];
  Result := True;
end;

function SetAmdDmcubBacklight(Gpu: PAmdGpu; Level: Word; Panel: LongWord): Boolean;
var
  Command: TDmcubCommand;
begin
  MakeDmcubBacklightCommand(Command, Level, Panel);
  Result := SendAmdDmcubCommand(Gpu, Command, 100);
end;

procedure CloseAmdDmcub(Gpu: PAmdGpu);
var
  Index: LongInt;
begin
  for Index := 0 to StateCount - 1 do
    if StateOwners[Index] = Gpu then
    begin
      UnmapDeviceMemory(States[Index].Ring, States[Index].RingBytes);
      Dec(StateCount);
      States[Index] := States[StateCount];
      StateOwners[Index] := StateOwners[StateCount];
      StateOwners[StateCount] := nil;
      Exit;
    end;
end;

end.
