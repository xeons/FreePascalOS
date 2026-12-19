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
  Pure: tested on the host.
}
unit Drivers.IntelContextImage;

{$mode objfpc}

interface

uses
  Drivers.IntelRingCommands;

const
  RegisterStateDwords = 1024;

type
  PRegisterState = ^TRegisterState;
  TRegisterState = array[0..RegisterStateDwords - 1] of LongWord;

{ Lays the register state out for an engine of EngineClass at EngineBase
  (everything else zero). }
procedure LayOutRegisterState(var State: TRegisterState; EngineClass: TIntelEngineClass; EngineBase: LongWord);
{ The first values: restore inhibited (a new context), the ring, the
  address space's PML4, the stop bit cleared. }
procedure InitializeRegisterState(var State: TRegisterState; RingAddress, RingBytes: LongWord; Pml4: QWord;
  RestoreInhibit: Boolean);
{ The render context's power clock state (RPCS): Gen12's one slice kept
  powered, as intel_sseu_make_rpcs asks. }
procedure SetRenderPowerClockState(var State: TRegisterState);
{ The ring's head and tail for a submission. }
procedure SetRingPointers(var State: TRegisterState; Head, Tail: LongWord);
{ The descriptor of a context whose state is at GGTT address
  StateAddress, with software id ContextId on the engine. }
function ContextDescriptor(StateAddress: LongWord; ContextId: LongWord; EngineClass: TIntelEngineClass;
  EngineInstance: LongWord): QWord;
{ Linux's hardware class number of an engine class. }
function HardwareClassOf(EngineClass: TIntelEngineClass): LongWord;
{ Whether a register state looks saved by the engine after a context
  ended at RingTail: an MI_LOAD_REGISTER_IMM first, RING_START's offset
  in place, RING_HEAD where the ring ends (Drivers.IntelDefaultImage). }
function SavedImageIsValid(State: PLongWord; EngineBase, RingTail: LongWord): Boolean;

implementation

uses
  Runtime.Memory,
  Drivers.IntelEngineRegisters;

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

procedure LayOut(var State: TRegisterState; const Table: array of Byte; EngineBase: LongWord);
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
    State[Position] := MiLoadRegisterImmediate(Count) or MiLriCsMmio;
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
    State[Position] := ContextImageEnd;
end;

procedure LayOutRegisterState(var State: TRegisterState; EngineClass: TIntelEngineClass; EngineBase: LongWord);
begin
  ZeroMemory(@State, SizeOf(State));
  if EngineClass = IntelRenderClass then
    LayOut(State, Gen12RenderOffsets, EngineBase)
  else
    LayOut(State, Gen12OtherOffsets, EngineBase);
end;

procedure InitializeRegisterState(var State: TRegisterState; RingAddress, RingBytes: LongWord; Pml4: QWord;
  RestoreInhibit: Boolean);
var
  Control: LongWord;
begin
  { Masked: synchronous switches inhibited, restore inhibit as asked. }
  Control := (ContextControlInhibitSyncSwitch shl 16) or ContextControlInhibitSyncSwitch or
    (ContextControlRestoreInhibit shl 16);
  if RestoreInhibit then
    Control := Control or ContextControlRestoreInhibit;
  State[ContextControl] := Control;
  State[ContextTimestamp] := 0;
  State[ContextBatchOffset + 1] := 0;
  State[ContextRingStart] := RingAddress;
  State[ContextRingHead] := 0;
  State[ContextRingTail] := 0;
  { RING_CTL: the size in pages minus one (bits 20:12), valid. }
  State[ContextRingControl] := (RingBytes - 4096) or RingValid;
  State[ContextPdp0High] := LongWord(Pml4 shr 32);
  State[ContextPdp0Low] := LongWord(Pml4);
  State[ContextMiMode + 1] := (State[ContextMiMode + 1] and not LongWord(StopRing)) or (StopRing shl 16);
end;

procedure SetRenderPowerClockState(var State: TRegisterState);
begin
  State[ContextRenderPowerClockState] := Gen12RenderPowerClockState;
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
