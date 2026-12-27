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
  The GT's boot self tests (docs/architecture/intel-graphics.md, "Bring-up order", step 8),
  run before an engine's scheduler starts so that a failure is seen in
  the log before any program submits:

    store-dword   every engine: MI_STORE_DATA_IMM through the GGTT into
                  its status page, then the breadcrumb and its user
                  interrupt (the engine runs, the interrupt comes);
    blit          the copy engine: XY_COLOR_BLT fills a page in the
                  kernel's PPGTT, XY_SRC_COPY_BLT copies it to another,
                  both read back (the PPGTT, the blitter, MI_FLUSH_DW);
    render batch  the render engine: a batch in the PPGTT started with
                  MI_BATCH_BUFFER_START holding a PIPE_CONTROL with a
                  post-sync write and an MI_STORE_DATA_IMM, both read
                  back (what every execbuffer job does).

  Every result is one log line ("[intel] bcs0: blit self test passed in
  N us" or what was read instead, with the engine's registers and the
  GT's fault register). intel.selftest=off leaves the blit and render
  tests out; the store-dword test still gates each engine.
}
unit Drivers.IntelSelfTests;

{$mode objfpc}

interface

uses
  Drivers.IntelGpuState,
  Drivers.IntelEngineTypes,
  Drivers.IntelPpgtt;

{ The store-dword test of a started engine (its kernel context made on
  the way); False (logged, the engine reset) if it failed. }
function TestIntelEngineStoreDword(Gpu: PIntelGpu; Engine: PIntelEngine; Ppgtt: PIntelPpgtt): Boolean;
{ The blit test on the copy engine (store-dword passed). }
function TestIntelBlit(Gpu: PIntelGpu; Engine: PIntelEngine; Ppgtt: PIntelPpgtt): Boolean;
{ The render batch test on the render engine (store-dword passed). }
function TestIntelRenderBatch(Gpu: PIntelGpu; Engine: PIntelEngine; Ppgtt: PIntelPpgtt): Boolean;
{ Logs and clears a GT page fault if one is recorded; True if there was
  one. }
function CheckIntelGtFaults(Gpu: PIntelGpu; When: PChar): Boolean;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Kernel.Clock,
  Debug.Output,
  Graphics.Fences,
  Drivers.IntelRegisters,
  Drivers.IntelMmio,
  Drivers.IntelGttEntries,
  Drivers.IntelCacheRules,
  Drivers.IntelEngineRegisters,
  Drivers.IntelRingCommands,
  Drivers.IntelEngines,
  Drivers.IntelExeclists,
  Drivers.IntelEngineReset,
  Drivers.IntelGgttObjects,
  Drivers.IntelHardwareContexts,
  Drivers.IntelCacheFlush,
  Drivers.IntelGen8RingCommands,
  Drivers.IntelGen9RenderState;

const
  StoreDwordValue = LongWord($C0FFEE01);
  BlitColor = LongWord($5A17C0DE);
  PostSyncValue = LongWord($B0A710AD);
  StoreValue = LongWord($5EED0001);
  WaitMilliseconds = 1000;
  { Where the test pages are mapped in the kernel's PPGTT (far from 0, so
    a stray zero address cannot hit them). }
  TestAreaAddress = QWord($100000000);
  TestPages = 4;
  { Page 0: the render test's results; 1: the blit's source; 2: the
    render batch; 3: the blit's destination. }
  ResultsPage = 0;
  SourcePage = 1;
  BatchPage = 2;
  DestinationPage = 3;
  PostSyncOffset = 0;
  StoreOffset = $40;
  PixelsPerRow = GttPageSize div 4;

procedure WriteEngineTag(Engine: PIntelEngine);
begin
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWrite(Engine^.Name);
  DebugWrite(': ');
end;

function CheckIntelGtFaults(Gpu: PIntelGpu; When: PChar): Boolean;
var
  Fault: LongWord;
  Data0: LongWord;
  Data1: LongWord;
  FaultRegister: LongWord;
  Data0Register: LongWord;
  Data1Register: LongWord;
begin
  FaultRegister := Gen12RingFault;
  Data0Register := Gen12FaultTlbData0;
  Data1Register := Gen12FaultTlbData1;
  if Gpu^.Facts.GraphicsVersion < 12 then
  begin
    FaultRegister := Gen8RingFault;
    Data0Register := Gen8FaultTlbData0;
    Data1Register := Gen8FaultTlbData1;
  end;
  Fault := IntelRead32(Gpu^.Mmio, FaultRegister);
  Result := (Fault and RingFaultValid) <> 0;
  if not Result then
    Exit;
  Data0 := IntelRead32(Gpu^.Mmio, Data0Register);
  Data1 := IntelRead32(Gpu^.Mmio, Data1Register);
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWrite('GT page fault ');
  DebugWrite(When);
  DebugWrite(': FAULT_REG=0x');
  DebugWriteHex(Fault, 8);
  DebugWrite(' address 0x');
  DebugWriteHex((QWord(Data1 and $F) shl 44) or (QWord(Data0) shl 12), 12);
  DebugWrite(' (');
  if (Data1 and (1 shl 4)) <> 0 then
    DebugWrite('GGTT')
  else
    DebugWrite('PPGTT');
  DebugWrite(', engine id 0x');
  DebugWriteHex((Fault shr 12) and $1F, 2);
  DebugWrite(', source 0x');
  DebugWriteHex((Fault shr 3) and $FF, 2);
  DebugWrite(', type ');
  DebugWriteDecimal((Fault shr 1) and 3);
  DebugWriteLine(')');
  DebugEndMessage;
  IntelWrite32(Gpu^.Mmio, FaultRegister, Fault and not LongWord(RingFaultValid));
end;

{ Submits Count dwords on the engine's kernel context and waits a second
  for the breadcrumb; True if it came. Microseconds: how long it took. }
function SubmitAndWait(Gpu: PIntelGpu; Engine: PIntelEngine; Commands: PLongWord; Count: LongWord;
  out Microseconds: QWord): Boolean;
var
  Fence: PGraphicsFence;
  Status: LongInt;
  Started: QWord;
begin
  Result := False;
  Microseconds := 0;
  Started := ClockNanoseconds;
  Fence := SubmitToIntelEngine(Gpu, Engine^.KernelContext, Commands, Count);
  if Fence = nil then
  begin
    LogIntelEngineState(Gpu, Engine, 'a self test could not be submitted');
    Exit;
  end;
  Status := WaitForFence(Fence, ClockNanoseconds + QWord(WaitMilliseconds) * 1000000, False);
  if (Status <> ErrorNone) and (ContextCompletedSeqno(Engine^.KernelContext) = Engine^.KernelContext^.Seqno) then
  begin
    { The breadcrumb is there but no interrupt came: say so, and retire
      the job by hand. }
    WriteEngineTag(Engine);
    DebugWriteLine('the self test''s breadcrumb arrived but its user interrupt never came');
    DebugEndMessage;
    PollIntelEngine(Engine);
    Status := WaitForFence(Fence, ClockNanoseconds, False);
  end;
  DereferenceFence(Fence);
  Microseconds := (ClockNanoseconds - Started) div 1000;
  Result := Status = ErrorNone;
end;

procedure LogPassed(Engine: PIntelEngine; What: PChar; Microseconds: QWord);
begin
  WriteEngineTag(Engine);
  DebugWrite(What);
  DebugWrite(' self test passed in ');
  DebugWriteDecimal(Microseconds);
  DebugWriteLine(' us');
  DebugEndMessage;
end;

procedure LogValue(Name: PChar; Actual, Expected: LongWord);
begin
  DebugWrite(' ');
  DebugWrite(Name);
  DebugWrite(' 0x');
  DebugWriteHex(Actual, 8);
  if Actual = Expected then
    DebugWrite(' (good)')
  else
  begin
    DebugWrite(' (expected 0x');
    DebugWriteHex(Expected, 8);
    DebugWrite(')');
  end;
end;

{ __engines_record_defaults on Gen9's render engine: the golden render
  state run in the kernel context's first job (after its context
  workarounds, before the store), so the default image holds it. False
  (and nothing emitted) if there is no room for it. }
function EmitGen9RenderState(Gpu: PIntelGpu; var Writer: TRingWriter; out Batch: TIntelGgttObject): Boolean;
var
  State: TGen9RenderState;
begin
  Result := CreateGgttObject(Gpu, Gen9RenderStateBytes, Batch);
  if not Result then
    Exit;
  Result := BuildGen9RenderState(GgttObjectAddress(Batch), Batch.Address, Gpu^.Topology.HasPooledEu, State);
  if not Result then
  begin
    FreeGgttObject(Gpu, Batch);
    Exit;
  end;
  FlushCacheRange(GgttObjectAddress(Batch), Gen9RenderStateBytes);
  EmitGen8SecureBatchStart(Writer, Batch.Address + State.BatchOffset);
  if State.AuxiliaryBytes > 8 then
    EmitGen8SecureBatchStart(Writer, Batch.Address + State.AuxiliaryOffset);
end;

function TestIntelEngineStoreDword(Gpu: PIntelGpu; Engine: PIntelEngine; Ppgtt: PIntelPpgtt): Boolean;
var
  Commands: array[0..31] of LongWord;
  Writer: TRingWriter;
  Microseconds: QWord;
  Finished: Boolean;
  Stored: LongWord;
  RenderState: TIntelGgttObject;
  RenderStateEmitted: Boolean;
begin
  Result := False;
  Engine^.KernelContext := CreateHardwareContext(Gpu, Engine, Ppgtt);
  if Engine^.KernelContext = nil then
    Exit;
  GgttObjectAddress(Engine^.StatusPage)[StatusPageSelfTestOffset div 4] := 0;
  BeginRingWriter(Writer, @Commands[0], Length(Commands));
  Writer.Gen9 := Engine^.Gen9;
  RenderStateEmitted := False;
  if Engine^.Gen9 and (Engine^.EngineClass = IntelRenderClass) then
  begin
    RenderStateEmitted := EmitGen9RenderState(Gpu, Writer, RenderState);
    if not RenderStateEmitted then
    begin
      WriteEngineTag(Engine);
      DebugWriteLine('no room for the golden render state: contexts start without it');
      DebugEndMessage;
    end;
  end;
  EmitStoreDword(Writer, Engine^.StatusPage.Address + StatusPageSelfTestOffset, StoreDwordValue);
  Finished := SubmitAndWait(Gpu, Engine, @Commands[0], Writer.Count, Microseconds);
  { Done with it once the job finished (left in place if it did not). }
  if RenderStateEmitted and Finished then
    FreeGgttObject(Gpu, RenderState);
  Stored := GgttObjectAddress(Engine^.StatusPage)[StatusPageSelfTestOffset div 4];
  Result := Finished and (Stored = StoreDwordValue);
  if not Result then
  begin
    WriteEngineTag(Engine);
    DebugWrite('store-dword self test FAILED:');
    if not Finished then
      DebugWrite(' no breadcrumb in a second;');
    LogValue('stored', Stored, StoreDwordValue);
    DebugWriteLine('');
    DebugEndMessage;
    LogIntelEngineState(Gpu, Engine, 'after the failed self test');
    CheckIntelGtFaults(Gpu, 'after the store-dword test');
    ResetIntelEngine(Gpu, Engine);
    Exit;
  end;
  WriteEngineTag(Engine);
  DebugWrite('started with execlists, store-dword self test passed in ');
  DebugWriteDecimal(Microseconds);
  if RenderStateEmitted then
    DebugWriteLine(' us (with the golden render state)')
  else
    DebugWriteLine(' us');
  DebugEndMessage;
end;

{ The test pages: made, zeroed and mapped into the kernel's PPGTT. }
function PrepareTestArea(Gpu: PIntelGpu; Ppgtt: PIntelPpgtt; out Area: TIntelGgttObject): Boolean;
begin
  Result := CreateGgttObject(Gpu, TestPages * GttPageSize, Area);
  if not Result then
    Exit;
  ZeroMemory(GgttObjectAddress(Area), TestPages * GttPageSize);
  { Cached (snooped without an LLC): the processor reads the results. }
  Result := MapPpgttPages(Ppgtt, TestAreaAddress, Area.Pages, TestPages,
    IntelPatIndexOfLevel(Gpu^.CachePlatform, IntelCacheLlc), False);
  if not Result then
    FreeGgttObject(Gpu, Area);
end;

procedure ReleaseTestArea(Gpu: PIntelGpu; Ppgtt: PIntelPpgtt; var Area: TIntelGgttObject);
begin
  UnmapPpgttPages(Ppgtt, TestAreaAddress, TestPages);
  FreeGgttObject(Gpu, Area);
end;

function PageOf(const Area: TIntelGgttObject; Page: LongWord): PLongWord;
begin
  Result := GgttObjectAddress(Area) + Page * (GttPageSize div 4);
end;

function PageAddress(Page: LongWord): QWord;
begin
  Result := TestAreaAddress + QWord(Page) * GttPageSize;
end;

{ The first dword of Page that is not Value, -1 if all are. }
function FirstDifference(Page: PLongWord; Value: LongWord): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to PixelsPerRow - 1 do
    if Page[Index] <> Value then
      Exit(Index);
  Result := -1;
end;

procedure LogNoArea(Engine: PIntelEngine; What: PChar);
begin
  WriteEngineTag(Engine);
  DebugWrite(What);
  DebugWriteLine(' self test skipped: no memory for its pages');
  DebugEndMessage;
end;

function TestIntelBlit(Gpu: PIntelGpu; Engine: PIntelEngine; Ppgtt: PIntelPpgtt): Boolean;
var
  Area: TIntelGgttObject;
  Commands: array[0..MaximumJobDwords - 1] of LongWord;
  Writer: TRingWriter;
  Microseconds: QWord;
  Finished: Boolean;
  SourceDifference: LongInt;
  DestinationDifference: LongInt;
begin
  Result := False;
  if not PrepareTestArea(Gpu, Ppgtt, Area) then
  begin
    LogNoArea(Engine, 'blit');
    Exit;
  end;
  BeginRingWriter(Writer, @Commands[0], Length(Commands));
  Writer.Gen9 := Engine^.Gen9;
  EmitInvalidate(Writer, Engine^.EngineClass, Engine^.AuxRegister);
  EmitColorBlit(Writer, PageAddress(SourcePage), GttPageSize, PixelsPerRow, 1, BlitColor);
  EmitFlush(Writer);
  EmitSourceCopyBlit(Writer, PageAddress(DestinationPage), PageAddress(SourcePage), GttPageSize, PixelsPerRow, 1);
  Finished := not Writer.Overflowed and SubmitAndWait(Gpu, Engine, @Commands[0], Writer.Count, Microseconds);
  SourceDifference := FirstDifference(PageOf(Area, SourcePage), BlitColor);
  DestinationDifference := FirstDifference(PageOf(Area, DestinationPage), BlitColor);
  Result := Finished and (SourceDifference < 0) and (DestinationDifference < 0);
  if Result then
    LogPassed(Engine, 'blit (XY_COLOR_BLT, XY_SRC_COPY_BLT in the PPGTT)', Microseconds)
  else
  begin
    WriteEngineTag(Engine);
    DebugWrite('blit self test FAILED:');
    if not Finished then
      DebugWrite(' no breadcrumb in a second;');
    if SourceDifference >= 0 then
    begin
      DebugWrite(' fill: dword ');
      DebugWriteDecimal(SourceDifference);
      LogValue('is', PageOf(Area, SourcePage)[SourceDifference], BlitColor);
    end;
    if DestinationDifference >= 0 then
    begin
      DebugWrite(' copy: dword ');
      DebugWriteDecimal(DestinationDifference);
      LogValue('is', PageOf(Area, DestinationPage)[DestinationDifference], BlitColor);
    end;
    DebugWriteLine('');
    DebugEndMessage;
    LogIntelEngineState(Gpu, Engine, 'after the failed blit test');
  end;
  CheckIntelGtFaults(Gpu, 'after the blit test');
  { A breadcrumb that never came leaves the job on the engine: reset it
    before its pages go. }
  if not Finished then
    ResetIntelEngine(Gpu, Engine);
  ReleaseTestArea(Gpu, Ppgtt, Area);
end;

function TestIntelRenderBatch(Gpu: PIntelGpu; Engine: PIntelEngine; Ppgtt: PIntelPpgtt): Boolean;
var
  Area: TIntelGgttObject;
  Batch: TRingWriter;
  Commands: array[0..MaximumJobDwords - 1] of LongWord;
  Writer: TRingWriter;
  Microseconds: QWord;
  Finished: Boolean;
  PostSync: LongWord;
  Stored: LongWord;
begin
  Result := False;
  if not PrepareTestArea(Gpu, Ppgtt, Area) then
  begin
    LogNoArea(Engine, 'render batch');
    Exit;
  end;
  BeginRingWriter(Batch, PageOf(Area, BatchPage), GttPageSize div 4);
  EmitPipeControlWrite(Batch, PageAddress(ResultsPage) + PostSyncOffset, PostSyncValue);
  EmitStoreDwordPpgtt(Batch, PageAddress(ResultsPage) + StoreOffset, StoreValue);
  EmitDword(Batch, MiBatchBufferEnd);
  EmitDword(Batch, MiNoop);
  BeginRingWriter(Writer, @Commands[0], Length(Commands));
  Writer.Gen9 := Engine^.Gen9;
  EmitInvalidate(Writer, Engine^.EngineClass, Engine^.AuxRegister);
  EmitBatchStart(Writer, PageAddress(BatchPage));
  Finished := not Writer.Overflowed and SubmitAndWait(Gpu, Engine, @Commands[0], Writer.Count, Microseconds);
  PostSync := PageOf(Area, ResultsPage)[PostSyncOffset div 4];
  Stored := PageOf(Area, ResultsPage)[StoreOffset div 4];
  Result := Finished and (PostSync = PostSyncValue) and (Stored = StoreValue);
  if Result then
    LogPassed(Engine, 'render batch (PIPE_CONTROL post-sync, MI_STORE_DATA_IMM in the PPGTT)', Microseconds)
  else
  begin
    WriteEngineTag(Engine);
    DebugWrite('render batch self test FAILED:');
    if not Finished then
      DebugWrite(' no breadcrumb in a second;');
    LogValue('post-sync', PostSync, PostSyncValue);
    LogValue('store', Stored, StoreValue);
    DebugWriteLine('');
    DebugEndMessage;
    LogIntelEngineState(Gpu, Engine, 'after the failed render batch test');
  end;
  CheckIntelGtFaults(Gpu, 'after the render batch test');
  if not Finished then
    ResetIntelEngine(Gpu, Engine);
  ReleaseTestArea(Gpu, Ppgtt, Area);
end;

end.
