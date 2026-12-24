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
  The i915 interface's refusals and fixed answers against Linux 7.3.7:
  i915_gem_check_execbuffer, SECURE and GEN7_SOL_RESET, eb_validate_vma,
  eb_add_vma's batch checks, gen8_canonical_addr (Drivers.IntelExecChecks)
  and i915_getparam's hardware-independent answers
  (Drivers.IntelFixedParameters).
}
unit UapiTests;

{$mode objfpc}

interface

procedure RunUapiTests;

implementation

uses
  Abi.SystemCalls,
  Abi.Graphics,
  Drivers.IntelExecChecks,
  Drivers.IntelFixedParameters,
  IntelTestSupport;

procedure EmptyRequest(out Request: TDrmI915GemExecbuffer2);
begin
  FillChar(Request, SizeOf(Request), 0);
  Request.BufferCount := 1;
  Request.Flags := I915ExecRender;
end;

procedure TestExecbufferChecks;
var
  Request: TDrmI915GemExecbuffer2;
begin
  EmptyRequest(Request);
  CheckNumber(CheckIntelExecbuffer(Request, 9), ErrorNone, 'execbuffer: a plain render request passes');
  EmptyRequest(Request);
  Request.Flags := Request.Flags or (QWord(1) shl 22);
  CheckNumber(CheckIntelExecbuffer(Request, 9), ErrorInvalidArgument, 'execbuffer: bit 22 is unknown');
  EmptyRequest(Request);
  Request.Flags := Request.Flags or (QWord(1) shl 40);
  CheckNumber(CheckIntelExecbuffer(Request, 9), ErrorInvalidArgument, 'execbuffer: a high bit is unknown');
  EmptyRequest(Request);
  Request.Flags := Request.Flags or (QWord(1) shl 6);
  CheckNumber(CheckIntelExecbuffer(Request, 9), ErrorInvalidArgument, 'execbuffer: I915_EXEC_CONSTANTS_MASK is illegal');
  EmptyRequest(Request);
  Request.Flags := Request.Flags or I915ExecResourceStreamer;
  CheckNumber(CheckIntelExecbuffer(Request, 9), ErrorInvalidArgument, 'execbuffer: RESOURCE_STREAMER is illegal');
  EmptyRequest(Request);
  Request.CliprectsPtr := $1000;
  CheckNumber(CheckIntelExecbuffer(Request, 9), ErrorInvalidArgument, 'execbuffer: a cliprects pointer without a fence array');
  Request.Flags := Request.Flags or I915ExecFenceArray;
  CheckNumber(CheckIntelExecbuffer(Request, 9), ErrorNone, 'execbuffer: the pointer is the fence array''s');
  EmptyRequest(Request);
  Request.Dr4 := $FFFFFFFF;
  CheckNumber(CheckIntelExecbuffer(Request, 9), ErrorNone, 'execbuffer: UXA''s DR4 garbage is fixed up');
  CheckNumber(Request.Dr4, 0, 'execbuffer: DR4 0xffffffff made 0');
  Request.Dr1 := 1;
  CheckNumber(CheckIntelExecbuffer(Request, 9), ErrorInvalidArgument, 'execbuffer: DR1 must be 0');
  EmptyRequest(Request);
  Request.BatchStartOffset := 4;
  CheckNumber(CheckIntelExecbuffer(Request, 9), ErrorInvalidArgument, 'execbuffer: batch start not 8-aligned');
  EmptyRequest(Request);
  Request.BatchLen := 12;
  CheckNumber(CheckIntelExecbuffer(Request, 9), ErrorInvalidArgument, 'execbuffer: batch length not 8-aligned');
  EmptyRequest(Request);
  Request.Flags := Request.Flags or I915ExecSecure;
  CheckNumber(CheckIntelExecbuffer(Request, 9), ErrorNotPermitted, 'execbuffer: SECURE on Gen9 is EPERM');
  CheckNumber(CheckIntelExecbuffer(Request, 12), ErrorNoDevice, 'execbuffer: SECURE from Gen11 is ENODEV');
  EmptyRequest(Request);
  Request.Flags := Request.Flags or I915ExecGen7SolReset;
  CheckNumber(CheckIntelExecbuffer(Request, 9), ErrorInvalidArgument, 'execbuffer: SOL reset is Gen7 only');
end;

procedure PinnedObject(Offset: QWord; out Entry: TDrmI915GemExecObject2);
begin
  FillChar(Entry, SizeOf(Entry), 0);
  Entry.Handle := 1;
  Entry.Offset := Offset;
  Entry.Flags := ExecObjectPinned or ExecObjectSupports48bAddress;
end;

procedure TestObjectChecks;
var
  Entry: TDrmI915GemExecObject2;
begin
  CheckNumber(IntelCanonicalAddress($0000800000000000), QWord($FFFF800000000000),
    'gen8_canonical_addr: bit 47 copied up');
  CheckNumber(IntelCanonicalAddress($00007FFFFFFFF000), $00007FFFFFFFF000, 'gen8_canonical_addr: low half kept');
  PinnedObject($100000, Entry);
  CheckNumber(CheckIntelExecObject(Entry, True), ErrorNone, 'exec object: a pinned page-aligned offset');
  PinnedObject($100800, Entry);
  CheckNumber(CheckIntelExecObject(Entry, True), ErrorInvalidArgument, 'exec object: a pinned offset off a page');
  PinnedObject($0000800000000000, Entry);
  CheckNumber(CheckIntelExecObject(Entry, True), ErrorInvalidArgument, 'exec object: a non-canonical high offset');
  PinnedObject(QWord($FFFF800000000000), Entry);
  CheckNumber(CheckIntelExecObject(Entry, True), ErrorNone, 'exec object: the canonical high offset');
  PinnedObject($0001000000000000, Entry);
  CheckNumber(CheckIntelExecObject(Entry, True), ErrorInvalidArgument, 'exec object: bits above 47 not a sign extension');
  PinnedObject($100000, Entry);
  Entry.Flags := Entry.Flags or $100;
  CheckNumber(CheckIntelExecObject(Entry, True), ErrorInvalidArgument, 'exec object: flag bit 8 is unknown');
  PinnedObject($100000, Entry);
  Entry.Flags := Entry.Flags or ExecObjectNeedsGtt;
  CheckNumber(CheckIntelExecObject(Entry, True), ErrorInvalidArgument, 'exec object: NEEDS_GTT with full PPGTT');
  PinnedObject($100000, Entry);
  Entry.Alignment := 3 * 4096;
  CheckNumber(CheckIntelExecObject(Entry, True), ErrorInvalidArgument, 'exec object: alignment not a power of two');
  Entry.Alignment := 65536;
  CheckNumber(CheckIntelExecObject(Entry, True), ErrorNone, 'exec object: a power-of-two alignment');
  PinnedObject($100000, Entry);
  Entry.Flags := Entry.Flags or ExecObjectPadToSize;
  Entry.Rsvd1 := 4100;
  CheckNumber(CheckIntelExecObject(Entry, True), ErrorInvalidArgument, 'exec object: pad_to_size off a page');
  Entry.Flags := Entry.Flags and not QWord(ExecObjectPadToSize);
  CheckNumber(CheckIntelExecObject(Entry, True), ErrorNone, 'exec object: rsvd1 unread without PAD_TO_SIZE');
end;

procedure TestBatchChecks;
var
  Request: TDrmI915GemExecbuffer2;
  Length: QWord;
begin
  EmptyRequest(Request);
  CheckNumber(CheckIntelBatch(Request, False, 8192, Length), ErrorNone, 'batch: length 0 is to the end');
  CheckNumber(Length, 8192, 'batch: the whole object');
  CheckNumber(CheckIntelBatch(Request, True, 8192, Length), ErrorInvalidArgument, 'batch: a written batch is refused');
  Request.BatchStartOffset := 8192;
  CheckNumber(CheckIntelBatch(Request, False, 8192, Length), ErrorInvalidArgument, 'batch: start at the end overflows');
  Request.BatchStartOffset := 4096;
  Request.BatchLen := 4096;
  CheckNumber(CheckIntelBatch(Request, False, 8192, Length), ErrorNone, 'batch: start and length fit');
  Request.BatchLen := 4104;
  CheckNumber(CheckIntelBatch(Request, False, 8192, Length), ErrorInvalidArgument, 'batch: length past the end');
end;

function Fixed(Parameter, Version: LongInt; Preemption: Boolean; out Value: LongInt): LongInt;
var
  Known: Boolean;
begin
  Result := IntelFixedParameter(Parameter, Version, Preemption, Value, Known);
  if not Known then
    Result := -1;
end;

procedure TestFixedParameters;
var
  Value: LongInt;
begin
  CheckNumber(Fixed(I915ParamMmapGttVersion, 9, True, Value), ErrorNone, 'getparam: MMAP_GTT_VERSION known');
  CheckNumber(Value, 5, 'getparam: i915_gem_mmap_gtt_version is 5');
  Fixed(I915ParamHasScheduler, 9, True, Value);
  CheckNumber(Value, $07, 'getparam: scheduler ENABLED|PRIORITY|PREEMPTION');
  Fixed(I915ParamHasScheduler, 9, False, Value);
  CheckNumber(Value, $03, 'getparam: scheduler without preemption');
  CheckNumber(Fixed(I915ParamHucStatus, 9, True, Value), ErrorUnsupported,
    'getparam: HUC_STATUS on Gen9 is EOPNOTSUPP (HuC disabled)');
  CheckNumber(Fixed(I915ParamPxpStatus, 9, True, Value), ErrorNoDevice, 'getparam: PXP_STATUS is ENODEV');
  CheckNumber(Fixed(I915ParamHasContextFreqHint, 9, True, Value), ErrorNone, 'getparam: CONTEXT_FREQ_HINT answers');
  CheckNumber(QWord(Int64(Value)), QWord(Int64(-22)), 'getparam: CONTEXT_FREQ_HINT is -EINVAL without GuC');
  CheckNumber(Fixed(I915ParamIrqActive, 9, True, Value), ErrorNoDevice, 'getparam: IRQ_ACTIVE is ENODEV');
  CheckNumber(Fixed(I915ParamHasExecConstants, 9, True, Value), ErrorNoDevice, 'getparam: HAS_EXEC_CONSTANTS is ENODEV');
  Fixed(I915ParamHasRelaxedDelta, 9, True, Value);
  CheckNumber(Value, 1, 'getparam: HAS_RELAXED_DELTA is 1');
  Fixed(I915ParamHasOverlay, 9, True, Value);
  CheckNumber(Value, 0, 'getparam: HAS_OVERLAY is 0');
  Fixed(I915ParamHasSecureBatches, 9, True, Value);
  CheckNumber(Value, 0, 'getparam: HAS_SECURE_BATCHES is 0 after Gen5');
  CheckNumber(Fixed(I915ParamChipsetId, 9, True, Value), QWord(Int64(-1)), 'getparam: CHIPSET_ID is the hardware''s');
end;

procedure RunUapiTests;
begin
  TestExecbufferChecks;
  TestObjectChecks;
  TestBatchChecks;
  TestFixedParameters;
end;

end.
