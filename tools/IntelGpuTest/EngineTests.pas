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
  The engines' pure parts: the logical ring context's register state laid
  out from Linux's compact tables (the registers at the dwords Linux's
  CTX_* indices name), its first values, the context descriptor, and
  the commands of a job (even dword counts, the batch start's address,
  the breadcrumb's seqno and GGTT address, the context workarounds).
}
unit EngineTests;

{$mode objfpc}

interface

procedure RunEngineTests;

implementation

uses
  SysUtils,
  Drivers.IntelEngineRegisters,
  Drivers.IntelRingCommands,
  Drivers.IntelContextImage,
  Drivers.IntelWorkaroundCommands,
  IntelTestSupport;

procedure CheckLayout(EngineClass: TIntelEngineClass; Base: LongWord; const Name: string);
var
  State: TRegisterState;
begin
  LayOutRegisterState(State, EngineClass, Base);
  CheckNumber(State[1], MiLoadRegisterImmediate(13) or MiLriForcePosted or MiLriCsMmio, Name + ': the first LRI');
  CheckNumber(State[ContextControl - 1], Base + $244, Name + ': CONTEXT_CONTROL');
  CheckNumber(State[ContextRingHead - 1], Base + $34, Name + ': RING_HEAD');
  CheckNumber(State[ContextRingTail - 1], Base + $30, Name + ': RING_TAIL');
  CheckNumber(State[ContextRingStart - 1], Base + $38, Name + ': RING_START');
  CheckNumber(State[ContextRingControl - 1], Base + $3C, Name + ': RING_CTL');
  CheckNumber(State[ContextBatchState - 1], Base + $110, Name + ': BB_STATE');
  CheckNumber(State[ContextTimestamp - 1], Base + $3A8, Name + ': CTX_TIMESTAMP');
  CheckNumber(State[ContextPdp0High - 1], Base + $274, Name + ': PDP0_UDW');
  CheckNumber(State[ContextPdp0Low - 1], Base + $270, Name + ': PDP0_LDW');
end;

procedure RunEngineTests;
var
  State: TRegisterState;
  Descriptor: QWord;
  Buffer: array[0..127] of LongWord;
  Writer: TRingWriter;
  Index: LongInt;
  Found: Boolean;
begin
  CheckLayout(IntelRenderClass, RenderEngineBase, 'rcs0');
  CheckLayout(IntelCopyClass, CopyEngineBase, 'bcs0');
  LayOutRegisterState(State, IntelRenderClass, RenderEngineBase);
  CheckNumber(State[ContextMiMode], RenderEngineBase + $9C, 'rcs0: RING_MI_MODE at Gen12''s dword 60h');
  CheckNumber(State[ContextBatchOffset], RenderEngineBase + $158, 'rcs0: RING_BB_OFFSET at dword 70h');
  InitializeRegisterState(State, $12345000, 32768, QWord($ABCDE000) or (QWord($12) shl 32), True);
  CheckNumber(State[ContextRingStart], $12345000, 'the ring''s start');
  CheckNumber(State[ContextRingControl], (32768 - 4096) or 1, 'the ring''s control: size and valid');
  CheckNumber(State[ContextPdp0Low], $ABCDE000, 'the PML4''s low half');
  CheckNumber(State[ContextPdp0High], $12, 'the PML4''s high half');
  CheckNumber(State[ContextControl], $00090009, 'restore inhibited, synchronous switches inhibited');
  CheckNumber(State[ContextMiMode + 1] shr 16, StopRing, 'STOP_RING cleared (masked)');
  InitializeRegisterState(State, $12345000, 32768, 0, False);
  CheckNumber(State[ContextControl], $00090008, 'a restored context');
  Descriptor := ContextDescriptor($00456000, 5, IntelRenderClass, 0);
  CheckNumber(LongWord(Descriptor), $00456000 or $119, 'the descriptor''s low half (valid, privileged, 64-bit legacy)');
  CheckNumber(Descriptor shr 37, 5, 'the descriptor''s context id');
  Descriptor := ContextDescriptor($00456000, 7, IntelCopyClass, 0);
  CheckNumber(Descriptor shr 61, 3, 'the copy engine''s class in the descriptor');
  { A render job. }
  BeginRingWriter(Writer, @Buffer[0], Length(Buffer));
  EmitInvalidate(Writer, IntelRenderClass, Gen12RenderAuxInvalidate);
  CheckNumber(Writer.Count, 16, 'the render invalidation with the AUX table''s');
  EmitBatchStart(Writer, QWord($0000000123456000));
  CheckNumber(Writer.Count, 22, 'the batch start');
  CheckNumber(Buffer[17], MiBatchBufferStartGen8 or MiBatchBufferPpgtt, 'MI_BATCH_BUFFER_START in the PPGTT');
  CheckNumber(Buffer[18], $23456000, 'the batch''s low address');
  CheckNumber(Buffer[19], $1, 'the batch''s high address');
  EmitBreadcrumb(Writer, IntelRenderClass, $00800200, 77);
  CheckNumber(Writer.Count, 38, 'the render breadcrumb');
  CheckNumber(Buffer[30], $00800200, 'the breadcrumb''s GGTT address');
  CheckNumber(Buffer[32], 77, 'the breadcrumb''s seqno');
  CheckNumber(Buffer[34], MiUserInterrupt, 'the user interrupt');
  Check(not Writer.Overflowed, 'no overflow');
  BeginRingWriter(Writer, @Buffer[0], Length(Buffer));
  EmitInvalidate(Writer, IntelCopyClass, Gen12CopyAuxInvalidate);
  EmitBreadcrumb(Writer, IntelCopyClass, $00800200, 9);
  CheckNumber(Writer.Count, 14 + 12, 'a copy job''s commands');
  CheckNumber(Buffer[14 + 5], $00800200 or MiFlushDwUseGtt, 'the copy breadcrumb''s address');
  BeginRingWriter(Writer, @Buffer[0], 4);
  EmitBreadcrumb(Writer, IntelRenderClass, 0, 0);
  Check(Writer.Overflowed and (Writer.Count = 4), 'a full writer stops');
  BeginRingWriter(Writer, @Buffer[0], Length(Buffer));
  EmitContextWorkarounds(Writer, IntelRenderClass);
  CheckNumber(Writer.Count and 1, 0, 'the context workarounds are an even number of dwords');
  Found := False;
  for Index := 0 to LongInt(Writer.Count) - 2 do
    if (Buffer[Index] = $6604) and (Buffer[Index + 1] = $E0040000) then
      Found := True;
  Check(Found, 'FF_MODE2''s timers among the context workarounds');
  BeginRingWriter(Writer, @Buffer[0], Length(Buffer));
  EmitContextWorkarounds(Writer, IntelCopyClass);
  CheckNumber(Writer.Count, 0, 'no context workarounds for the copy engine');
end;

end.
