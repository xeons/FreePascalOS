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

  Detection follows Linux's drivers/gpu/drm/i915/display/intel_dp.c
  (intel_dp_detect, intel_edp_init_connector), intel_hdmi.c
  (intel_hdmi_detect, intel_hdmi_mode_valid), intel_hotplug.c and
  intel_bios.c's per-port VBT data:

  Copyright 2008-2022 Intel Corporation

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
  Hotplug follows Linux's drivers/gpu/drm/i915/display/intel_hotplug.c
  (intel_hpd_irq_handler, intel_hpd_irq_storm_detect and the storm's
  re-enable), intel_hotplug_irq.c (bxt_hpd_irq_handler,
  bxt_hpd_irq_setup) and intel_dp.c (intel_dp_hpd_pulse,
  intel_dp_short_pulse, the SST ESI read and acknowledgement,
  intel_dp_handle_link_service_irq, intel_dp_needs_link_retrain's link
  check):

  Copyright 2015 Intel Corporation
  Copyright 2008 Intel Corporation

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
  The hotplug thread of a Broxton or Gemini Lake display with
  intel.modeset=on (docs/architecture/intel-graphics-gen9.md, "Outputs
  and hotplug"). With the GPU's interrupt connected, the hotplug pins
  of the external outputs interrupt (GEN8_DE_PORT_IIR; the handler only
  notes the pins and their pulse lengths, Drivers.IntelGen8Interrupts)
  and the thread wakes for them: a long pulse, or any on HDMI, is a
  full detection; a short pulse on DP reads the sink's service vectors
  (intel_dp_short_pulse) and detects only when they ask. A pin that
  pulses too often (a storm) is polled for two minutes instead. Without
  the interrupt the live bits (GEN8_DE_PORT_ISR) are polled every
  250 ms. Changes go to the KMS state and the display emulation.
  Passive level.
}
unit Drivers.IntelGen9Hotplug;

{$mode objfpc}

interface

uses
  Drivers.IntelGpuState;

{ The hotplug thread, after the device is registered. }
procedure StartGen9Hotplug(Gpu: PIntelGpu);
{ intel_hpd_block_all for the suspend (a detection under way finishes
  first; the pulses wait), and after the resume the interrupt pins
  armed again and every line compared with what was seen before (the
  resume's intel_hpd_init and the hotplug poll). }
procedure BlockGen9Hotplug(Gpu: PIntelGpu);
procedure UnblockGen9Hotplug(Gpu: PIntelGpu);
implementation

uses
  Kernel.LedgerOwners,
  Runtime.Atomic,
  Kernel.Clock,
  Kernel.Events,
  Kernel.Mutex,
  Kernel.Scheduler,
  Kernel.Threads,
  Processes.Thread,
  Debug.Output,
  Graphics.DisplayEmulation,
  Drivers.IntelMmio,
  Drivers.IntelAux,
  Drivers.IntelDpTraining,
  Drivers.IntelGen8Interrupts,
  Drivers.IntelGen9State,
  Drivers.IntelGen9Outputs,
  Drivers.IntelHotplugPulses;

const
  Gen8DisplayPortIsr = $44440;
  Gen9HotplugDdiAShift = 3;
  HotplugPollMilliseconds = 250;
  { HPD_RETRY_DELAY. }
  RetryMilliseconds = 1000;
  PortNames: array[0..2] of PChar = ('A', 'B', 'C');
  KindNames: array[TGen9OutputKind] of PChar = ('none', 'eDP', 'DP', 'HDMI');

function LiveBit(Gpu: PIntelGpu; Port: LongInt): Boolean;
begin
  Result := (IntelRead32(Gpu^.Mmio, Gen8DisplayPortIsr) and (LongWord(1) shl (Gen9HotplugDdiAShift + Port))) <> 0;
end;

procedure LogChange(Gpu: PIntelGpu; Index: LongInt);
var
  Output: ^TIntelGen9Output;
begin
  Output := @Gpu^.Gen9.Outputs[Index];
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWrite('hotplug: ');
  DebugWrite(KindNames[Output^.Kind]);
  DebugWrite(' on port ');
  DebugWrite(PortNames[Output^.Port]);
  if Output^.Connected then
  begin
    DebugWrite(' connected');
    if Output^.HasDpcd then
    begin
      DebugWrite(', DPCD ');
      DebugWriteDecimal(Output^.Dpcd[0] shr 4);
      DebugWrite('.');
      DebugWriteDecimal(Output^.Dpcd[0] and $F);
      DebugWrite(' max ');
      DebugWriteDecimal(LongWord(Output^.Dpcd[1]) * 27000);
      DebugWrite(' kHz x');
      DebugWriteDecimal(Output^.Dpcd[2] and $1F);
    end;
    if Output^.HasEdid then
      DebugWriteLine(', EDID read')
    else
      DebugWriteLine(', no EDID');
  end
  else
    DebugWriteLine(' disconnected');
  DebugEndMessage;
end;

{ Detection; True when the output came or went. }
function HandleChange(Gpu: PIntelGpu; Index: LongInt): Boolean;
var
  Was: Boolean;
  Connector: LongInt;
begin
  Was := Gpu^.Gen9.Outputs[Index].Connected;
  AcquireMutex(Gpu^.Gen9.Lock);
  DetectGen9Output(Gpu, Index);
  ReleaseMutex(Gpu^.Gen9.Lock);
  Result := Was <> Gpu^.Gen9.Outputs[Index].Connected;
  if not Result then
    Exit;
  LogChange(Gpu, Index);
  Connector := Gpu^.Gen9.Outputs[Index].Connector;
  AcquireMutex(Gpu^.Graphics.Lock);
  PublishGen9Output(Gpu, Index);
  ReleaseMutex(Gpu^.Graphics.Lock);
  { The emulation lights a new monitor and darkens a gone one (its own
    commits, which take the device's Lock). }
  ChangeEmulatedConnector(@Gpu^.Graphics, Connector);
end;

{ The pins whose interrupt is on: the external outputs' not in a storm. }
function InterruptPins(Gpu: PIntelGpu): LongWord;
var
  Index: LongInt;
  Port: LongInt;
begin
  Result := 0;
  for Index := 0 to Gpu^.Gen9.OutputCount - 1 do
  begin
    Port := Gpu^.Gen9.Outputs[Index].Port;
    if (Gpu^.Gen9.Outputs[Index].Kind <> Gen9OutputEdp) and (Gpu^.Gen9.StormUntil[Port] = 0) then
      Result := Result or (LongWord(1) shl Port);
  end;
end;

procedure LogStorm(Gpu: PIntelGpu; Port: LongInt; Started: Boolean);
begin
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWrite('hotplug storm on port ');
  DebugWrite(PortNames[Port]);
  if Started then
    DebugWriteLine(': its interrupt off, polled for 2 minutes')
  else
    DebugWriteLine(' over: its interrupt back on');
  DebugEndMessage;
end;

procedure LogShortPulse(Gpu: PIntelGpu; Index: LongInt; const Esi: array of Byte; LinkBad: Boolean);
begin
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWrite('DP short pulse on port ');
  DebugWrite(PortNames[Gpu^.Gen9.Outputs[Index].Port]);
  DebugWrite(': ESI ');
  DebugWriteHex(Esi[0], 2);
  DebugWrite(' ');
  DebugWriteHex(Esi[1], 2);
  DebugWrite(' ');
  DebugWriteHex(Esi[3], 2);
  if LinkBad then
    DebugWriteLine(', the link lost its training (not retrained here)')
  else
    DebugWriteLine('');
  DebugEndMessage;
end;

{ intel_dp_short_pulse for SST: False when a full detection is needed. }
function HandleShortPulse(Gpu: PIntelGpu; Index: LongInt): Boolean;
var
  Output: ^TIntelGen9Output;
  Esi: array[0..3] of Byte;
  Status: array[0..DpcdLinkStatusBytes - 1] of Byte;
  Reprobe: Boolean;
  LinkBad: Boolean;
  Revision12: Boolean;
begin
  Result := False;
  Output := @Gpu^.Gen9.Outputs[Index];
  if not Output^.HasDpcd then
    Exit;
  Revision12 := Output^.Dpcd[0] >= DpcdRevision12;
  Esi[0] := 0;
  Esi[1] := 0;
  Esi[2] := 0;
  Esi[3] := 0;
  AcquireMutex(Gpu^.Gen9.Lock);
  { intel_dp_get_sink_irq_esi_sst. }
  if not ReadIntelDpcd(Gpu, Output^.AuxIndex, DpcdSinkCount, @Esi[0], 2) or
     (Revision12 and not ReadIntelDpcd(Gpu, Output^.AuxIndex, DpcdLinkServiceIrqVectorEsi0, @Esi[3], 1)) then
  begin
    ReleaseMutex(Gpu^.Gen9.Lock);
    Exit;
  end;
  DecodeDpShortPulse(Esi, Output^.SinkCount, Reprobe);
  { intel_dp_ack_sink_irq_esi_sst, when a vector bit is set. }
  if ((Esi[1] or (Esi[3] and not LinkStatusChanged)) <> 0) and
     (not WriteIntelDpcd(Gpu, Output^.AuxIndex, DpcdDeviceServiceIrqVector, @Esi[1], 1) or
      (Revision12 and not WriteIntelDpcd(Gpu, Output^.AuxIndex, DpcdLinkServiceIrqVectorEsi0, @Esi[3], 1))) then
  begin
    ReleaseMutex(Gpu^.Gen9.Lock);
    Exit;
  end;
  { intel_dp_check_link_state: a lit link whose lanes lost channel
    equalisation (intel_dp_link_ok) needs retraining; a failed read is
    no verdict. }
  LinkBad := False;
  if not Reprobe and Output^.Connected and (Output^.Pipe >= 0) and
     ReadIntelDpcd(Gpu, Output^.AuxIndex, DpcdLaneStatus, @Status[0], DpcdLinkStatusBytes) then
    LinkBad := not ChannelEqualized(Status, Output^.Lanes);
  ReleaseMutex(Gpu^.Gen9.Lock);
  LogShortPulse(Gpu, Index, Esi, LinkBad);
  Result := not Reprobe;
end;

{ The time a pulse's unchanged detection is retried (INTEL_HOTPLUG_RETRY,
  once, HPD_RETRY_DELAY later; 0: none). Thread only. }
var
  RetryAt: array[0..Gen9Ports - 1] of QWord;

procedure ServePin(Gpu: PIntelGpu; Index: LongInt; Long: Boolean; Now: QWord);
var
  Port: LongInt;
begin
  Port := Gpu^.Gen9.Outputs[Index].Port;
  if CountHotplugStorm(Gpu^.Gen9.StormCount[Port], Gpu^.Gen9.StormStart[Port], Now, Long) then
  begin
    { intel_hpd_irq_storm_switch: the pin polled until the re-enable. }
    Gpu^.Gen9.StormUntil[Port] := Now + QWord(StormReenableMilliseconds) * NanosecondsPerMillisecond;
    SetGen9HotplugInterrupts(Gpu, InterruptPins(Gpu));
    LogStorm(Gpu, Port, True);
    Exit;
  end;
  { intel_dp_hpd_pulse: a short pulse is the sink's; IRQ_NONE (a long
    one, or what it cannot settle) and HDMI go to detection. }
  if not Long and (Gpu^.Gen9.Outputs[Index].Kind = Gen9OutputDisplayPort) and HandleShortPulse(Gpu, Index) then
    Exit;
  { intel_ddi_hotplug: an unchanged state is retried once, a second
    later (the new pulse resets hotplug_retries). }
  RetryAt[Port] := 0;
  if not HandleChange(Gpu, Index) then
    RetryAt[Port] := Now + QWord(RetryMilliseconds) * NanosecondsPerMillisecond;
end;

procedure RunHotplug(Context: Pointer);
var
  Gpu: PIntelGpu;
  Index: LongInt;
  Port: LongInt;
  Pins: LongWord;
  Long: LongWord;
  Live: LongWord;
  Polled: Boolean;
  Now: QWord;
  Timeout: QWord;
  First: Boolean;
  Interrupting: Boolean;
begin
  Gpu := PIntelGpu(Context);
  First := True;
  repeat
    Polled := not Gpu^.Gen9.HotplugInterrupts;
    for Port := 0 to Gen9Ports - 1 do
      if Gpu^.Gen9.StormUntil[Port] <> 0 then
        Polled := True;
    if Polled or Gpu^.Gen9.HotplugBlocked then
      Timeout := HotplugPollMilliseconds
    else
      Timeout := InfiniteTimeout;
    Now := ClockNanoseconds;
    for Port := 0 to Gen9Ports - 1 do
      if (RetryAt[Port] <> 0) and not Gpu^.Gen9.HotplugBlocked then
        if RetryAt[Port] <= Now then
          Timeout := 0
        else if (RetryAt[Port] - Now) div NanosecondsPerMillisecond + 1 < Timeout then
          Timeout := (RetryAt[Port] - Now) div NanosecondsPerMillisecond + 1;
    WaitForEventWithOptions(Gpu^.Gen9.HotplugWakeup, Timeout, False);
    if Gpu^.ThreadsStopping then
      Break;
    if Gpu^.Gen9.HotplugBlocked then
      Continue;
    if Gpu^.Gen9.HotplugResync then
    begin
      Gpu^.Gen9.HotplugResync := False;
      First := True;
    end;
    Pins := LongWord(AtomicExchange(Gpu^.Gen9.PendingHotplugPins, 0));
    Long := LongWord(AtomicExchange(Gpu^.Gen9.PendingHotplugLong, 0));
    Now := ClockNanoseconds;
    { intel_hpd_irq_storm_reenable_work. }
    for Port := 0 to Gen9Ports - 1 do
      if (Gpu^.Gen9.StormUntil[Port] <> 0) and (Now >= Gpu^.Gen9.StormUntil[Port]) then
      begin
        Gpu^.Gen9.StormUntil[Port] := 0;
        Gpu^.Gen9.StormCount[Port] := 0;
        SetGen9HotplugInterrupts(Gpu, InterruptPins(Gpu));
        LogStorm(Gpu, Port, False);
      end;
    for Index := 0 to Gpu^.Gen9.OutputCount - 1 do
    begin
      if Gpu^.Gen9.Outputs[Index].Kind = Gen9OutputEdp then
        Continue;
      Port := Gpu^.Gen9.Outputs[Index].Port;
      Live := 0;
      if LiveBit(Gpu, Port) then
        Live := 1;
      Interrupting := Gpu^.Gen9.HotplugInterrupts and (Gpu^.Gen9.StormUntil[Port] = 0);
      if Interrupting and ((Pins and (LongWord(1) shl Port)) <> 0) then
        ServePin(Gpu, Index, (Long and (LongWord(1) shl Port)) <> 0, Now)
      else if (RetryAt[Port] <> 0) and (Now >= RetryAt[Port]) then
      begin
        RetryAt[Port] := 0;
        HandleChange(Gpu, Index);
      end
      else if (First or not Interrupting) and (Live <> ((Gpu^.Gen9.HotplugLive shr Index) and 1)) then
        HandleChange(Gpu, Index);
      Gpu^.Gen9.HotplugLive := (Gpu^.Gen9.HotplugLive and not (LongWord(1) shl Index)) or (Live shl Index);
    end;
    First := False;
  until Gpu^.ThreadsStopping;
  EnterLedgerOwner(LedgerOwnerKernel);
  SignalEvent(Gpu^.Gen9.HotplugEnded);
end;

procedure StartGen9Hotplug(Gpu: PIntelGpu);
var
  Index: LongInt;
begin
  if Gpu^.Gen9.HotplugThreadStarted then
    Exit;
  InitializeEvent(Gpu^.Gen9.HotplugWakeup, EventKindSynchronization, False);
  InitializeEvent(Gpu^.Gen9.HotplugEnded, EventKindNotification, False);
  Gpu^.Gen9.HotplugLive := 0;
  for Index := 0 to Gpu^.Gen9.OutputCount - 1 do
    if (Gpu^.Gen9.Outputs[Index].Kind <> Gen9OutputEdp) and Gpu^.Gen9.Outputs[Index].Connected then
      Gpu^.Gen9.HotplugLive := Gpu^.Gen9.HotplugLive or (LongWord(1) shl Index);
  Gpu^.Gen9.HotplugThreadStarted := CreateSystemThread(@RunHotplug, Gpu, DefaultThreadPriority, 'IntelHotplug',
    False) <> nil;
  if not Gpu^.Gen9.HotplugThreadStarted then
    Exit;
  { bxt_hpd_irq_setup. What changed before the interrupt was on is
    caught by the thread's first pass, which a signal starts. }
  if Gpu^.InterruptsConnected then
  begin
    SetGen9HotplugInterrupts(Gpu, InterruptPins(Gpu));
    Gpu^.Gen9.HotplugInterrupts := True;
  end;
  SignalEvent(Gpu^.Gen9.HotplugWakeup);
end;

procedure BlockGen9Hotplug(Gpu: PIntelGpu);
begin
  Gpu^.Gen9.HotplugBlocked := True;
  if not Gpu^.Gen9.HotplugThreadStarted then
    Exit;
  AcquireMutex(Gpu^.Gen9.Lock);
  ReleaseMutex(Gpu^.Gen9.Lock);
end;

procedure UnblockGen9Hotplug(Gpu: PIntelGpu);
begin
  Gpu^.Gen9.HotplugResync := True;
  Gpu^.Gen9.HotplugBlocked := False;
  if not Gpu^.Gen9.HotplugThreadStarted then
    Exit;
  if Gpu^.Gen9.HotplugInterrupts then
    SetGen9HotplugInterrupts(Gpu, InterruptPins(Gpu));
  SignalEvent(Gpu^.Gen9.HotplugWakeup);
end;

end.
