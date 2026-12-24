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

  The register state layout and its first values follow Linux's
  drivers/gpu/drm/i915/gt/intel_lrc.c (set_offsets, gen12_rcs_offsets,
  gen12_xcs_offsets, init_common_regs, init_ppgtt_regs, __reset_stop_ring,
  lrc_update_regs, lrc_descriptor):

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
  A Gen12 logical ring context's register state (docs/architecture/intel-graphics.md, "GT:
  memory, engines, submission"): the page after the per-process status
  page is a batch of MI_LOAD_REGISTER_IMM commands, each followed by
  (register, value) pairs, that the engine runs when it restores the
  context. The first time, the driver lays the commands out (Linux's
  compact tables) and gives the values the engine needs: context control
  (restore inhibited: the engine starts from its power-on state instead of
  loading an empty image), the ring's start, head, tail and control, the
  PML4 of the context's address space, RING_MI_MODE without STOP_RING.
  The engine writes the whole image back each time it switches away.

  Gen9's image (gen9_xcs_offsets, gen9_rcs_offsets) has the same first
  registers but RING_MI_MODE at dword 54h and RING_BB_OFFSET at 64h, no
  CS_MMIO bit in its commands, a context control that also clears the
  save inhibit and RS context bits, the render engine's indirect context
  batch (the workaround batch of Drivers.IntelGen9ContextBatch), and a
  descriptor without engine class and instance. Pure: tested on the host.
}
unit Drivers.IntelContextImage;

{$mode objfpc}

interface

uses
  Drivers.IntelRingCommands,
  Drivers.IntelEngineRegisters;

const
  RegisterStateDwords = 1024;

type
  PRegisterState = ^TRegisterState;
  TRegisterState = array[0..RegisterStateDwords - 1] of LongWord;

{ Lays the register state out for an engine of EngineClass at EngineBase
  (everything else zero). }
procedure LayOutRegisterState(var State: TRegisterState; EngineClass: TIntelEngineClass; EngineBase: LongWord;
  Gen9: Boolean = False);
{ The first values: restore inhibited (a new context), the ring, the
  address space's PML4, the stop bit cleared. }
procedure InitializeRegisterState(var State: TRegisterState; RingAddress, RingBytes: LongWord; Pml4: QWord;
  RestoreInhibit: Boolean; Gen9: Boolean = False);
{ The render context's power clock state (RPCS), as intel_sseu_make_rpcs
  asks: Gen12's one slice kept powered, or Gen9's value
  (Drivers.IntelGtTopology). }
procedure SetRenderPowerClockState(var State: TRegisterState; Value: LongWord = Gen12RenderPowerClockState);
{ Gen9's render engine: the indirect context batch at GGTT Address,
  Bytes long (a multiple of 64), run at the default offset
  (lrc_setup_indirect_ctx). }
procedure SetIndirectContextBatch(var State: TRegisterState; Address, Bytes: LongWord);
{ The ring's head and tail for a submission. }
procedure SetRingPointers(var State: TRegisterState; Head, Tail: LongWord);
{ The descriptor of a context whose state is at GGTT address
  StateAddress, with software id ContextId on the engine. }
function ContextDescriptor(StateAddress: LongWord; ContextId: LongWord; EngineClass: TIntelEngineClass;
  EngineInstance: LongWord): QWord;
{ Linux's hardware class number of an engine class. }
function HardwareClassOf(EngineClass: TIntelEngineClass): LongWord;
{ Gen9's descriptor (lrc_descriptor; the context id at bit 37 as
  __execlists_schedule_in gives it, no engine class or instance). }
function Gen9ContextDescriptor(StateAddress: LongWord; ContextId: LongWord): QWord;
{ Whether a register state looks saved by the engine after a context
  ended at RingTail: an MI_LOAD_REGISTER_IMM first, RING_START's offset
  in place, RING_HEAD where the ring ends (Drivers.IntelDefaultImage). }
function SavedImageIsValid(State: PLongWord; EngineBase, RingTail: LongWord): Boolean;

implementation

uses
  Runtime.Memory;

const
  NopBit = $80;
  PostedFlag = $40;
  CountMask = $3F;
  WideOffsetBit = $80;

  { Linux's tables: NOP(n) = 80h + n, LRI(count, POSTED) = 40h + count,
    REG(x) = x / 4, REG16(x) = 80h + x shr 9 then (x shr 2) and 7Fh. }
  Gen12OtherOffsets: array[0..37] of Byte = (
    $81, $4D, $81, $11, $0D, $0C, $0E, $0F, $5A, $50, $44, $70, $71, $72, $60, $81, $2D, $85, $49, $81, $6A,
    $81, $23, $81, $22, $81, $21, $81, $20, $81, $1F, $81, $1E, $81, $1D, $81, $1C, $00);

  Gen12RenderOffsets: array[0..140] of Byte = (
    $81, $4D, $81, $11, $0D, $0C, $0E, $0F, $5A, $50, $44, $70, $71, $72, $60, $81, $2D, $85, $49, $81, $6A,
    $81, $23, $81, $22, $81, $21, $81, $20, $81, $1F, $81, $1E, $81, $1D, $81, $1C, $43, $6C, $82, $6A, $82,
    $6B, $86, $01, $32, $8D, $73, $82, $62, $82, $62, $82, $62, $82, $62, $82, $62, $82, $62, $0A, $27, $30,
    $5E, $5F, $81, $56, $5C, $54, $55, $56, $82, $07, $83, $00, $83, $01, $83, $02, $83, $03, $83, $04, $83,
    $05, $83, $06, $83, $07, $83, $08, $83, $09, $83, $0A, $83, $0B, $83, $0C, $83, $0D, $83, $0E, $83, $0F,
    $83, $10, $83, $11, $83, $12, $83, $13, $83, $14, $83, $15, $83, $16, $83, $17, $83, $18, $83, $19, $83,
    $1A, $83, $1B, $83, $1C, $83, $1D, $83, $1E, $83, $1F, $1A, $21, $81, $00);

  Gen9OtherOffsets: array[0..121] of Byte = (
    $81, $4E, $81, $11, $0D, $0C, $0E, $0F, $5A, $50, $44, $47, $45, $46, $70, $71, $72, $83, $49, $81, $6A,
    $81, $23, $81, $22, $81, $21, $81, $20, $81, $1F, $81, $1E, $81, $1D, $81, $1C, $8D, $41, $81, $00, $8D,
    $6C, $0A, $27, $30, $5E, $5F, $81, $56, $5C, $54, $55, $56, $82, $07, $83, $00, $83, $01, $83, $02, $83,
    $03, $83, $04, $83, $05, $83, $06, $83, $07, $83, $08, $83, $09, $83, $0A, $83, $0B, $83, $0C, $83, $0D,
    $83, $0E, $83, $0F, $83, $10, $83, $11, $83, $12, $83, $13, $83, $14, $83, $15, $83, $16, $83, $17, $83,
    $18, $83, $19, $83, $1A, $83, $1B, $83, $1C, $83, $1D, $83, $1E, $83, $1F, $1A, $00);

  Gen9RenderOffsets: array[0..120] of Byte = (
    $81, $4E, $81, $11, $0D, $0C, $0E, $0F, $5A, $50, $44, $47, $45, $46, $70, $71, $72, $83, $49, $81, $6A,
    $81, $23, $81, $22, $81, $21, $81, $20, $81, $1F, $81, $1E, $81, $1D, $81, $1C, $8D, $01, $32, $8D, $6C,
    $0A, $27, $30, $5E, $5F, $81, $56, $5C, $54, $55, $56, $82, $07, $83, $00, $83, $01, $83, $02, $83, $03,
    $83, $04, $83, $05, $83, $06, $83, $07, $83, $08, $83, $09, $83, $0A, $83, $0B, $83, $0C, $83, $0D, $83,
    $0E, $83, $0F, $83, $10, $83, $11, $83, $12, $83, $13, $83, $14, $83, $15, $83, $16, $83, $17, $83, $18,
    $83, $19, $83, $1A, $83, $1B, $83, $1C, $83, $1D, $83, $1E, $83, $1F, $1A, $00);

procedure LayOut(var State: TRegisterState; const Table: array of Byte; EngineBase: LongWord; Gen9: Boolean);
var
  Position: LongWord;
  Index: LongInt;
  Count: LongWord;
  Flags: LongWord;
  Offset: LongWord;
  Value: Byte;
begin
  Position := 0;
  Index := 0;
  while (Index <= High(Table)) and (Table[Index] <> 0) do
  begin
    if (Table[Index] and NopBit) <> 0 then
    begin
      Inc(Position, Table[Index] and not NopBit);
      Inc(Index);
      Continue;
    end;
    Count := Table[Index] and CountMask;
    Flags := Table[Index] shr 6;
    Inc(Index);
    { set_offsets: MI_LRI_LRM_CS_MMIO from Gen11 on. }
    State[Position] := MiLoadRegisterImmediate(Count);
    if not Gen9 then
      State[Position] := State[Position] or MiLriCsMmio;
    if (Flags and 1) <> 0 then
      State[Position] := State[Position] or MiLriForcePosted;
    Inc(Position);
    while Count > 0 do
    begin
      Offset := 0;
      repeat
        Value := Table[Index];
        Inc(Index);
        Offset := (Offset shl 7) or (Value and not WideOffsetBit);
      until (Value and WideOffsetBit) = 0;
      State[Position] := EngineBase + (Offset shl 2);
      Inc(Position, 2);
      Dec(Count);
    end;
  end;
  { Closed as set_offsets closes an image it lays out itself. }
  if Position <= High(State) then
  begin
    { BIT(0) from Gen11 on. }
    if Gen9 then
      State[Position] := MiBatchBufferEnd
    else
      State[Position] := ContextImageEnd;
  end;
end;

procedure LayOutRegisterState(var State: TRegisterState; EngineClass: TIntelEngineClass; EngineBase: LongWord;
  Gen9: Boolean);
begin
  ZeroMemory(@State, SizeOf(State));
  if Gen9 and (EngineClass = IntelRenderClass) then
    LayOut(State, Gen9RenderOffsets, EngineBase, True)
  else if Gen9 then
    LayOut(State, Gen9OtherOffsets, EngineBase, True)
  else if EngineClass = IntelRenderClass then
    LayOut(State, Gen12RenderOffsets, EngineBase, False)
  else
    LayOut(State, Gen12OtherOffsets, EngineBase, False);
end;

procedure InitializeRegisterState(var State: TRegisterState; RingAddress, RingBytes: LongWord; Pml4: QWord;
  RestoreInhibit: Boolean; Gen9: Boolean);
var
  Control: LongWord;
  MiMode: LongWord;
  BatchOffset: LongWord;
begin
  { Masked: synchronous switches inhibited, restore inhibit as asked;
    below Gen11 the save inhibit and RS context bits cleared too. }
  Control := (ContextControlInhibitSyncSwitch shl 16) or ContextControlInhibitSyncSwitch or
    (ContextControlRestoreInhibit shl 16);
  if RestoreInhibit then
    Control := Control or ContextControlRestoreInhibit;
  if Gen9 then
    Control := Control or ((ContextControlSaveInhibit or ContextControlRsContextEnable) shl 16);
  MiMode := ContextMiMode;
  BatchOffset := ContextBatchOffset;
  if Gen9 then
  begin
    MiMode := Gen9ContextMiMode;
    BatchOffset := Gen9ContextBatchOffset;
  end;
  State[ContextControl] := Control;
  State[ContextTimestamp] := 0;
  State[BatchOffset + 1] := 0;
  State[ContextRingStart] := RingAddress;
  State[ContextRingHead] := 0;
  State[ContextRingTail] := 0;
  { RING_CTL: the size in pages minus one (bits 20:12), valid. }
  State[ContextRingControl] := (RingBytes - 4096) or RingValid;
  State[ContextPdp0High] := LongWord(Pml4 shr 32);
  State[ContextPdp0Low] := LongWord(Pml4);
  State[MiMode + 1] := (State[MiMode + 1] and not LongWord(StopRing)) or (StopRing shl 16);
end;

procedure SetRenderPowerClockState(var State: TRegisterState; Value: LongWord);
begin
  State[ContextRenderPowerClockState] := Value;
end;

procedure SetIndirectContextBatch(var State: TRegisterState; Address, Bytes: LongWord);
const
  CachelineBytes = 64;
begin
  State[Gen9ContextIndirectPointer + 1] := Address or (Bytes div CachelineBytes);
  State[Gen9ContextIndirectOffset + 1] := Gen9IndirectContextOffsetDefault shl 6;
end;

procedure SetRingPointers(var State: TRegisterState; Head, Tail: LongWord);
begin
  State[ContextRingHead] := Head;
  State[ContextRingTail] := Tail;
end;

function SavedImageIsValid(State: PLongWord; EngineBase, RingTail: LongWord): Boolean;
const
  RingHeadAddressMask = $001FFFFC;
  LriOpcodeMask = LongWord($FF800000);
begin
  Result := ((State[1] and LriOpcodeMask) = MiLoadRegisterImmediateOpcode) and
    (State[ContextRingStart - 1] = EngineBase + RingStart) and
    ((State[ContextRingHead] and RingHeadAddressMask) = (RingTail and RingHeadAddressMask));
end;

function HardwareClassOf(EngineClass: TIntelEngineClass): LongWord;
begin
  case EngineClass of
    IntelRenderClass: Result := 0;
    IntelVideoClass: Result := 1;
    IntelVideoEnhancementClass: Result := 2;
  else
    Result := 3;
  end;
end;

function Gen9ContextDescriptor(StateAddress: LongWord; ContextId: LongWord): QWord;
var
  Low: LongWord;
begin
  Low := (StateAddress and $FFFFF000) or (ContextLegacy64Bit shl ContextDescriptorAddressingShift) or
    ContextDescriptorValid or ContextDescriptorPrivilege;
  Result := (QWord((ContextId and $7FF) shl ContextIdShift) shl 32) or Low;
end;

function ContextDescriptor(StateAddress: LongWord; ContextId: LongWord; EngineClass: TIntelEngineClass;
  EngineInstance: LongWord): QWord;
var
  High: LongWord;
  Low: LongWord;
begin
  Low := (StateAddress and $FFFFF000) or (ContextLegacy64Bit shl ContextDescriptorAddressingShift) or
    ContextDescriptorValid or ContextDescriptorPrivilege;
  High := ((ContextId and $7FF) shl ContextIdShift) or ((EngineInstance and $3F) shl ContextEngineInstanceShift) or
    ((HardwareClassOf(EngineClass) and $7) shl ContextEngineClassShift);
  Result := (QWord(High) shl 32) or Low;
end;

end.
