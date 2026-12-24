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
  The Intel display's audio ports for the display codec (its provider in
  Graphics.DisplayAudio, Linux's i915 audio component).

  A port is a pipe the driver runs that drives HDMI or single-stream
  DisplayPort (eDP panels carry no audio, as in Linux). Its number for
  the codec is the DDI port (port A 0, the Type-C ports from 3), as
  Linux's pin_eld_notify names it. The monitor's EDID is read when the
  provider starts (over AUX for DisplayPort, GMBUS for HDMI, the base
  block and the CTA extension) and made into its ELD. Every second the
  codec's poll looks at the port's live hotplug state (the south
  display's SDEISR for the combo ports, the display engine's HPD ISR
  and SDEISR for the Type-C ones), when the firmware armed it; a port
  whose state was not live while its pipe ran falls back to the pipe
  itself and, for DisplayPort, the sink answering on AUX. A monitor
  that goes takes the port's audio off; one that comes back on a pipe
  still running has its EDID read again. Drivers.IntelAudio is the
  register sequence.
}
unit Drivers.IntelAudioPorts;

{$mode objfpc}

interface

uses
  Drivers.IntelGpuState;

{ Finds the ports and registers the provider (after the KMS objects). }
procedure StartIntelDisplayAudio(Gpu: PIntelGpu);

implementation

uses
  Abi.Graphics,
  Runtime.Memory,
  Kernel.Mutex,
  Kernel.Scheduler,
  Memory.KernelHeap,
  Debug.Output,
  Graphics.Eld,
  Graphics.DisplayAudio,
  Drivers.IntelPlatforms,
  Drivers.IntelMmio,
  Drivers.IntelDisplayRegisters,
  Drivers.IntelVbt,
  Drivers.IntelAux,
  Drivers.IntelGmbus,
  Drivers.IntelModeset,
  Drivers.IntelPowerWells,
  Drivers.IntelGen9Clocks,
  Drivers.IntelGen9Cdclk,
  Drivers.IntelAudio;

const
  SouthDisplayIsr = $C4000;
  Gen8DisplayPortIsr = $44440;
  Gen9HotplugDdiAShift = 3;
  { intel_audio_min_cdclk: twice the 96 MHz BCLK. }
  Gen9AudioMinimumCdclk = 2 * 96000;
  { Display WA #1144 (Broxton) and #1145 (Gemini Lake): DP audio at
    HBR2 (port clock 540000) or faster on four lanes; the rate read back
    from the link M/N may round a little under, hence the 0.1%. }
  Hbr2LinkRate = 540000 - 540;
  BroxtonDpAudioMinimumCdclk = 432000;
  GeminiLakeDpAudioMinimumCdclk = 316800;
  DisplayEngineHotplugIsr = $44470;
  FirstTypeCPort = 3;
  EdidBlockBytes = 128;
  VblankWaitMilliseconds = 50;

type
  TIntelAudioPort = record
    Pipe: LongInt;
    Port: LongInt;
    DisplayPort: Boolean;
    AuxIndex: LongInt;
    DdcPin: LongWord;
    Connector: LongInt;
    LiveTrusted: Boolean;
    Present: Boolean;
    Eld: TEld;
    Enabled: Boolean;
  end;

  PIntelAudioState = ^TIntelAudioState;
  TIntelAudioState = record
    Gpu: PIntelGpu;
    Lock: TMutex;
    Count: LongInt;
    Ports: array[0..MaximumIntelPipes - 1] of TIntelAudioPort;
    Frequency: LongWord;
    Powered: Boolean;
  end;

{ --- Registers for Drivers.IntelAudio ---------------------------------------------- }

function ReadRegister(Context: Pointer; Offset: LongWord): LongWord;
begin
  Result := IntelRead32(PIntelGpu(Context)^.Mmio, Offset);
end;

procedure WriteRegister(Context: Pointer; Offset, Value: LongWord);
begin
  IntelWrite32(PIntelGpu(Context)^.Mmio, Offset, Value);
end;

{ intel_crtc_wait_for_next_vblank: the pipe's frame counter moves (at
  most 50 ms). }
procedure WaitVblank(Context: Pointer; Transcoder: LongInt);
var
  Gpu: PIntelGpu;
  Start: LongWord;
  Waited: LongInt;
begin
  Gpu := PIntelGpu(Context);
  Start := IntelRead32(Gpu^.Mmio, PipeRegister(PipeFrameCount, Transcoder));
  for Waited := 1 to VblankWaitMilliseconds do
  begin
    SleepMilliseconds(1);
    if IntelRead32(Gpu^.Mmio, PipeRegister(PipeFrameCount, Transcoder)) <> Start then
      Exit;
  end;
end;

function RegistersOf(Gpu: PIntelGpu): TIntelAudioRegisters;
begin
  Result.Context := Gpu;
  Result.Read := @ReadRegister;
  Result.Write := @WriteRegister;
  Result.WaitVblank := @WaitVblank;
end;

{ --- Monitors ------------------------------------------------------------------------ }

{ The EDID's base block and its first extension (the CTA block with the
  audio data). }
function ReadPortEld(Gpu: PIntelGpu; constref Port: TIntelAudioPort; out Eld: TEld): Boolean;
var
  Edid: array[0..2 * EdidBlockBytes - 1] of Byte;
  Bytes: LongWord;
  Read: Boolean;
begin
  ZeroMemory(@Eld, SizeOf(Eld));
  if Port.DisplayPort then
    Read := (Port.AuxIndex >= 0) and ReadIntelEdidOverAux(Gpu, Port.AuxIndex, 0, @Edid[0])
  else
    Read := (Port.DdcPin <> 0) and ReadIntelEdidOverGmbus(Gpu, Port.DdcPin, 0, @Edid[0]);
  if not Read or (Edid[0] <> 0) or (Edid[1] <> $FF) or (Edid[126] = 0) then
    Exit(False);
  if Port.DisplayPort then
    Read := ReadIntelEdidOverAux(Gpu, Port.AuxIndex, 1, @Edid[EdidBlockBytes])
  else
    Read := ReadIntelEdidOverGmbus(Gpu, Port.DdcPin, 1, @Edid[EdidBlockBytes]);
  if not Read then
    Exit(False);
  Bytes := 2 * EdidBlockBytes;
  Result := BuildEld(@Edid[0], Bytes, Port.DisplayPort, Eld);
end;

{ The port's live hotplug state (Linux's icp_digital_port_connected and
  adlp_tc_phy_hpd_live_status). }
function LiveState(Gpu: PIntelGpu; Port: LongInt): Boolean;
var
  TypeC: LongInt;
begin
  { bxt_digital_port_connected: GEN8_DE_PORT_ISR's BXT_DE_PORT_HP_DDI
    bits (A 3, B 4, C 5); Gen9 LP has no south display. }
  if Gpu^.Facts.IsGen9LowPower then
    Exit((IntelRead32(Gpu^.Mmio, Gen8DisplayPortIsr) and (LongWord(1) shl (Gen9HotplugDdiAShift + Port))) <> 0);
  if Port < FirstTypeCPort then
    Exit((IntelRead32(Gpu^.Mmio, SouthDisplayIsr) and (LongWord(1) shl (16 + Port))) <> 0);
  TypeC := Port - FirstTypeCPort;
  Result := ((IntelRead32(Gpu^.Mmio, DisplayEngineHotplugIsr) and
    ((LongWord(1) shl (16 + TypeC)) or (LongWord(1) shl TypeC))) <> 0) or
    ((IntelRead32(Gpu^.Mmio, SouthDisplayIsr) and (LongWord(1) shl (24 + TypeC))) <> 0);
end;

function PipeRuns(Gpu: PIntelGpu; Pipe: LongInt): Boolean;
var
  Transcoder: LongInt;
begin
  Transcoder := Gpu^.Pipes[Pipe].Readout.Transcoder;
  Result := ((IntelRead32(Gpu^.Mmio, TranscoderRegister(TranscoderDdiFunctionControl, Transcoder)) and
    DdiFunctionEnable) <> 0) and
    ((IntelRead32(Gpu^.Mmio, PipeRegister(TranscoderConfiguration, Transcoder)) and TranscoderEnable) <> 0);
end;

{ Gen9 LP: CDCLK at least intel_audio_min_cdclk for the audio ports
  (twice the 96 MHz BCLK; for DisplayPort at HBR2 or faster on four
  lanes, Display WA #1145's 316.8 MHz on Gemini Lake and WA #1144's 432
  MHz on Broxton), raised by the CD2X divider on the first port's running
  pipe when the firmware left it lower (glk_force_audio_cdclk). nil when
  it is. }
function Gen9AudioCdclk(State: PIntelAudioState): PChar;
var
  Gpu: PIntelGpu;
  Pipe: LongInt;
  Index: LongInt;
  Minimum: LongWord;
  Readout: ^TIntelPipeReadout;
begin
  Gpu := State^.Gpu;
  Pipe := -1;
  Minimum := Gen9AudioMinimumCdclk;
  for Index := 0 to State^.Count - 1 do
  begin
    if Pipe < 0 then
      Pipe := State^.Ports[Index].Pipe;
    Readout := @Gpu^.Pipes[State^.Ports[Index].Pipe].Readout;
    if State^.Ports[Index].DisplayPort and (Readout^.LaneCount = 4) and
       (CurrentLinkRate(Gpu, State^.Ports[Index].Pipe, Readout^.Transcoder) >= Hbr2LinkRate) then
    begin
      if (Gpu^.Facts.DisplayVersion = 10) and (Minimum < GeminiLakeDpAudioMinimumCdclk) then
        Minimum := GeminiLakeDpAudioMinimumCdclk
      else if (Gpu^.Facts.DisplayVersion = 9) and (Minimum < BroxtonDpAudioMinimumCdclk) then
        Minimum := BroxtonDpAudioMinimumCdclk;
    end;
  end;
  Result := RaiseGen9Cdclk(Gpu, Minimum, Pipe);
end;

function MonitorThere(Gpu: PIntelGpu; constref Port: TIntelAudioPort): Boolean;
var
  Revision: Byte;
begin
  if not PipeRuns(Gpu, Port.Pipe) then
    Exit(False);
  if Port.LiveTrusted then
    Exit(LiveState(Gpu, Port.Port));
  if Port.DisplayPort then
    Exit((Port.AuxIndex >= 0) and ReadIntelDpcd(Gpu, Port.AuxIndex, 0, @Revision, 1));
  Result := True;
end;

function OutputOf(Gpu: PIntelGpu; constref Port: TIntelAudioPort): TIntelAudioOutput;
var
  Readout: ^TIntelPipeReadout;
begin
  Readout := @Gpu^.Pipes[Port.Pipe].Readout;
  Result.Transcoder := Readout^.Transcoder;
  Result.DisplayPort := Port.DisplayPort;
  Result.PixelClock := Readout^.Mode.Clock;
  Result.PipeBpp := Readout^.BitsPerColour * 3;
  if Result.PipeBpp = 0 then
    Result.PipeBpp := 24;
  if Port.DisplayPort then
    Result.PortClock := CurrentLinkRate(Gpu, Port.Pipe, Readout^.Transcoder)
  else
    Result.PortClock := LongWord(QWord(Readout^.Mode.Clock) * Result.PipeBpp div 24);
end;

{ --- The provider's routines ------------------------------------------------------------ }

function PortCount(Context: Pointer): LongInt;
begin
  Result := PIntelAudioState(Context)^.Count;
end;

function ReadPort(Context: Pointer; Index: LongInt; out Port: TDisplayAudioPort): Boolean;
var
  State: PIntelAudioState;
begin
  State := PIntelAudioState(Context);
  ZeroMemory(@Port, SizeOf(Port));
  if (Index < 0) or (Index >= State^.Count) then
    Exit(False);
  AcquireMutex(State^.Lock);
  Port.CodecPort := State^.Ports[Index].Port;
  Port.Connector := State^.Ports[Index].Connector;
  Port.IsDisplayPort := State^.Ports[Index].DisplayPort;
  Port.Present := State^.Ports[Index].Present;
  Port.Eld := State^.Ports[Index].Eld;
  ReleaseMutex(State^.Lock);
  Result := True;
end;

function PowerUp(Context: Pointer): PChar;
var
  State: PIntelAudioState;
  Gpu: PIntelGpu;
begin
  State := PIntelAudioState(Context);
  Gpu := State^.Gpu;
  Result := nil;
  AcquireMutex(State^.Lock);
  if not RequestIntelAudioPowerWell(Gpu) then
    Result := 'the display''s audio power well did not come on'
  else if Gpu^.Facts.IsGen9LowPower then
  begin
    Result := Gen9AudioCdclk(State);
    if Result = nil then
    begin
      IntelAudioPowerUp(RegistersOf(Gpu), Gpu^.Facts.DisplayVersion, State^.Frequency);
      State^.Powered := True;
    end;
  end
  else if CurrentCdclk(Gpu) < IntelAudioMinimumCdclk then
    Result := 'CDCLK is below twice the 96 MHz audio clock (changing it is not written yet)'
  else
  begin
    IntelAudioPowerUp(RegistersOf(Gpu), Gpu^.Facts.DisplayVersion, State^.Frequency);
    State^.Powered := True;
  end;
  ReleaseMutex(State^.Lock);
end;

function EnablePort(Context: Pointer; Index: LongInt; Rate, Channels: LongWord): Boolean;
var
  State: PIntelAudioState;
  Port: ^TIntelAudioPort;
begin
  State := PIntelAudioState(Context);
  if (Index < 0) or (Index >= State^.Count) then
    Exit(False);
  AcquireMutex(State^.Lock);
  Port := @State^.Ports[Index];
  Result := State^.Powered and Port^.Present;
  if Result then
  begin
    if not Port^.Enabled then
      IntelAudioEnable(RegistersOf(State^.Gpu), State^.Gpu^.Facts.DisplayVersion, OutputOf(State^.Gpu, Port^), Rate)
    else
      IntelAudioSyncRate(RegistersOf(State^.Gpu), State^.Gpu^.Facts.DisplayVersion, OutputOf(State^.Gpu, Port^),
        Rate);
    Port^.Enabled := True;
  end;
  ReleaseMutex(State^.Lock);
end;

procedure DisablePortLocked(State: PIntelAudioState; Index: LongInt);
begin
  if not State^.Ports[Index].Enabled then
    Exit;
  IntelAudioDisable(RegistersOf(State^.Gpu), OutputOf(State^.Gpu, State^.Ports[Index]));
  State^.Ports[Index].Enabled := False;
end;

procedure DisablePort(Context: Pointer; Index: LongInt);
var
  State: PIntelAudioState;
begin
  State := PIntelAudioState(Context);
  if (Index < 0) or (Index >= State^.Count) then
    Exit;
  AcquireMutex(State^.Lock);
  DisablePortLocked(State, Index);
  ReleaseMutex(State^.Lock);
end;

function Poll(Context: Pointer): Boolean;
var
  State: PIntelAudioState;
  Index: LongInt;
  There: Boolean;
  Eld: TEld;
begin
  State := PIntelAudioState(Context);
  Result := False;
  AcquireMutex(State^.Lock);
  for Index := 0 to State^.Count - 1 do
  begin
    There := MonitorThere(State^.Gpu, State^.Ports[Index]);
    if There = State^.Ports[Index].Present then
      Continue;
    Result := True;
    if not There then
    begin
      DisablePortLocked(State, Index);
      State^.Ports[Index].Present := False;
      ZeroMemory(@State^.Ports[Index].Eld, SizeOf(TEld));
    end
    else
    begin
      ReadPortEld(State^.Gpu, State^.Ports[Index], Eld);
      State^.Ports[Index].Eld := Eld;
      State^.Ports[Index].Present := True;
    end;
  end;
  ReleaseMutex(State^.Lock);
end;

{ --- Starting ----------------------------------------------------------------------- }

procedure AddPort(State: PIntelAudioState; Pipe: LongInt);
var
  Gpu: PIntelGpu;
  Readout: ^TIntelPipeReadout;
  Child: PIntelVbtChild;
  Port: ^TIntelAudioPort;
begin
  Gpu := State^.Gpu;
  Readout := @Gpu^.Pipes[Pipe].Readout;
  if not Readout^.Lit or (Readout^.Port < 0) or
     not (Readout^.DdiMode in [DdiModeHdmi, DdiModeDisplayPortSst]) then
    Exit;
  Child := FindVbtChildOfPort(Gpu^.Vbt, Readout^.Port);
  if ((Child <> nil) and Child^.IsEdp) or ((Child = nil) and (Readout^.Port = 0)) then
    Exit;
  Port := @State^.Ports[State^.Count];
  Port^.Pipe := Pipe;
  Port^.Port := Readout^.Port;
  Port^.DisplayPort := Readout^.DdiMode = DdiModeDisplayPortSst;
  Port^.Connector := Gpu^.Pipes[Pipe].Connector;
  Port^.AuxIndex := -1;
  Port^.DdcPin := 0;
  if Child <> nil then
  begin
    Port^.AuxIndex := AuxIndexOf(Gpu, Child^.AuxChannel);
    Port^.DdcPin := Child^.DdcPin;
  end;
  Port^.LiveTrusted := LiveState(Gpu, Port^.Port);
  Port^.Present := True;
  ReadPortEld(Gpu, Port^, Port^.Eld);
  Inc(State^.Count);
end;

procedure DescribePorts(State: PIntelAudioState);
var
  Index: LongInt;
begin
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWrite('display audio: ');
  DebugWriteDecimal(State^.Count);
  DebugWrite(' port(s)');
  for Index := 0 to State^.Count - 1 do
    with State^.Ports[Index] do
    begin
      DebugWrite(', pipe ');
      DebugWriteDecimal(Pipe);
      if DisplayPort then
        DebugWrite(' DisplayPort')
      else
        DebugWrite(' HDMI');
      DebugWrite(' on DDI ');
      DebugWriteDecimal(Port);
      if Eld.Length > 0 then
      begin
        DebugWrite(' (ELD, ');
        DebugWriteDecimal(EldSadCount(Eld));
        DebugWrite(' formats)');
      end
      else
        DebugWrite(' (no audio in the EDID)');
      if not LiveTrusted then
        DebugWrite(', hotplug state not armed');
    end;
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure StartIntelDisplayAudio(Gpu: PIntelGpu);
var
  State: PIntelAudioState;
  Pipe: LongInt;
  Routines: TDisplayAudioRoutines;
begin
  State := PIntelAudioState(AllocateZeroedKernelMemory(SizeOf(TIntelAudioState)));
  if State = nil then
    Exit;
  State^.Gpu := Gpu;
  InitializeMutex(State^.Lock);
  State^.Frequency := IntelAudioFrequencyFor(IntelRead32(Gpu^.Mmio, IntelAudioFrequencyControl),
    Gpu^.Facts.DisplayVersion, Gpu^.Facts.Platform = IntelPlatformTigerLake);
  for Pipe := 0 to MaximumIntelPipes - 1 do
    AddPort(State, Pipe);
  Routines.PortCount := @PortCount;
  Routines.ReadPort := @ReadPort;
  Routines.PowerUp := @PowerUp;
  Routines.EnablePort := @EnablePort;
  Routines.DisablePort := @DisablePort;
  Routines.Poll := @Poll;
  RegisterDisplayAudioProvider(Gpu^.Pci, @Gpu^.Graphics, DisplayAudioIntel, Routines, State);
  DescribePorts(State);
end;

end.
