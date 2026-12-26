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
  The AMD display's audio ports for the display codec (its provider in
  Graphics.DisplayAudio), on every DCN the driver knows: 3.0.0, 3.0.2 and
  3.0.3 (Navi 2x), 3.1.4 (Phoenix, the Framework 16's integrated GPU),
  3.2.0 and 3.2.1 (Navi 3x, the Framework 16's RX 7700S) and 4.0.1
  (Navi 4x), each with its registers, counts and DisplayPort reference
  clock from AmdGpu.DisplayIoRegisters; another DCN gets no provider
  (said in the log).

  A port is a pipe the KMS device took over whose DIG runs DisplayPort
  SST to a monitor (not the eDP panel): the DIG back end that is on and
  whose front end takes the pipe's timing generator. Its azalia
  endpoint is the DIG's number, as DC's find_first_free_audio gives it
  when the endpoints match the stream encoders, and so is the codec's
  port (the ATI/AMD codec's pin 3 + 2n). HDMI from the DIG is not taken:
  its stream encoder's ACR setup is not written and the HDMI DDC engine
  is not driven yet.

  The ELD comes from the monitor's EDID over the DIG's AUX engine (the
  base block and the CTA extension). The poll looks at the HPD pin the
  DIG uses (DC_HPD_SENSE), or the sink answering on AUX when the DIG
  has no HPD pin (a USB-C port's hot plug comes over its PD controller);
  a monitor that goes takes the audio off, one that comes back has its
  EDID read again. AmdGpu.Audio is the register sequence.

  Linux's DC carries this notice (MIT):

  Copyright 2012-15 Advanced Micro Devices, Inc.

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
unit AmdGpu.AudioPorts;

{$mode objfpc}

interface

uses
  Abi.Graphics,
  Graphics.Types,
  AmdGpu.Device;

const
  MaximumAmdAudioPorts = 4;

type
  { A pipe the KMS device took over. }
  TAmdAudioPipe = record
    Pipe: LongInt;
    Connector: LongInt;
    { AmdGpu.Panel's sink on it, -1 if none. }
    Sink: LongInt;
    Mode: TDrmModeModeinfo;
  end;

{ Finds the ports among Pipes and registers the provider. }
procedure StartAmdDisplayAudio(Gpu: PAmdGpu; Device: PGraphicsDevice; const Pipes: array of TAmdAudioPipe);
{ The provider withdrawn (amdgpu_dm_audio_fini: the component unbound),
  its state freed; the codec's ports read as none until it is back. }
procedure StopAmdDisplayAudio(Gpu: PAmdGpu);

implementation

uses
  Runtime.Memory,
  Kernel.Mutex,
  Memory.KernelHeap,
  Debug.Output,
  Graphics.Eld,
  Graphics.DisplayAudio,
  AmdGpu.Discovery,
  AmdGpu.RegisterTypes,
  AmdGpu.Registers,
  AmdGpu.Log,
  AmdGpu.DisplayAux,
  AmdGpu.Audio,
  AmdGpu.DisplayIoRegisters;

const
  DigModeDisplayPort = 0;
  DigModeHdmi = 3;
  EdidBlockBytes = 128;

type
  TAmdAudioPort = record
    Pipe: TAmdAudioPipe;
    Dig: LongInt;
    HotPlug: LongInt;
    AuxEngine: LongInt;
    Present: Boolean;
    Eld: TEld;
    Enabled: Boolean;
  end;

  PAmdAudioState = ^TAmdAudioState;
  TAmdAudioState = record
    Gpu: PAmdGpu;
    Lock: TMutex;
    Count: LongInt;
    Ports: array[0..MaximumAmdAudioPorts - 1] of TAmdAudioPort;
    { The clock manager's DPREFCLK (AmdDpReferenceClockKhz). }
    DpReferenceClockKhz: LongWord;
    Initialized: Boolean;
  end;

{ --- Registers for AmdGpu.Audio ------------------------------------------------ }

function RegisterOf(Gpu: PAmdGpu; Register: TAmdAudioRegister; Instance: LongInt): TAmdRegister;
var
  Io: ^TAmdDisplayIoRegisters;
begin
  Io := @Gpu^.Dcn.Io;
  case Register of
    AmdAzEndpointIndex: Result := Io^.Endpoints[Instance].Index;
    AmdAzEndpointData: Result := Io^.Endpoints[Instance].Data;
    AmdAzSupportedSizeRates: Result := Io^.SupportedSizeRates;
    AmdAzPowerStates: Result := Io^.PowerStates;
    AmdAzStreamFormats: Result := Io^.StreamFormats;
    AmdDtoSource: Result := Io^.DtoSource;
    AmdDto0Phase: Result := Io^.Dto0Phase;
    AmdDto0Module: Result := Io^.Dto0Module;
    AmdDto1Phase: Result := Io^.Dto1Phase;
    AmdDto1Module: Result := Io^.Dto1Module;
    AmdAfmtControl: Result := Io^.Digs[Instance].AfmtControl;
    AmdDpSecControl: Result := Io^.Digs[Instance].DpSecControl;
    AmdDpSecAudioN: Result := Io^.Digs[Instance].DpSecAudioN;
    AmdDpSecTimestamp: Result := Io^.Digs[Instance].DpSecTimestamp;
    AmdAfmtAudioPacketControl: Result := Io^.Digs[Instance].AfmtAudioPacketControl;
    AmdAfmtAudioPacketControl2: Result := Io^.Digs[Instance].AfmtAudioPacketControl2;
    AmdAfmtInfoframeControl0: Result := Io^.Digs[Instance].AfmtInfoframeControl0;
    AmdAfmt60958Control0: Result := Io^.Digs[Instance].Afmt60958Control0;
    AmdAfmtAudioSourceControl: Result := Io^.Digs[Instance].AfmtAudioSourceControl;
  else
    Result := Io^.Digs[Instance].AfmtMemoryPower;
  end;
end;

function ReadRegister(Context: Pointer; Register: TAmdAudioRegister; Instance: LongInt): LongWord;
begin
  Result := ReadIpRegister(PAmdGpu(Context), AmdIpDcn, RegisterOf(PAmdGpu(Context), Register, Instance));
end;

procedure WriteRegister(Context: Pointer; Register: TAmdAudioRegister; Instance: LongInt; Value: LongWord);
begin
  WriteIpRegister(PAmdGpu(Context), AmdIpDcn, RegisterOf(PAmdGpu(Context), Register, Instance), Value);
end;

function RegistersOf(Gpu: PAmdGpu): TAmdAudioRegisters;
begin
  Result.Context := Gpu;
  Result.Read := @ReadRegister;
  Result.Write := @WriteRegister;
  Result.DtoSelectMask := Gpu^.Dcn.Io.DtoSelectMask;
  Result.AfmtPowerRoutines := Gpu^.Dcn.Io.AfmtPowerRoutines;
end;

function OutputOf(State: PAmdAudioState; constref Port: TAmdAudioPort): TAmdAudioOutput;
begin
  ZeroMemory(@Result, SizeOf(Result));
  Result.Endpoint := Port.Dig;
  Result.Encoder := Port.Dig;
  Result.TimingGenerator := Port.Pipe.Pipe;
  Result.Signal := AmdAudioDisplayPort;
  Result.PixelClock100Hz := Port.Pipe.Mode.Clock * 10;
  Result.HorizontalTotal := Port.Pipe.Mode.HTotal;
  Result.HorizontalActive := Port.Pipe.Mode.HDisplay;
  Result.VerticalActive := Port.Pipe.Mode.VDisplay;
  Result.Refresh := Port.Pipe.Mode.VRefresh;
  Result.BitsPerColour := 8;
  Result.DpReferenceClockKhz := State^.DpReferenceClockKhz;
end;

{ --- Finding the ports ------------------------------------------------------------ }

{ The clock manager's DPREFCLK at construction: its constant, or on
  DCN 3.2 and 4.0.1 the boot snapshot (the spread spectrum adjustment,
  dce_adjust_dp_ref_freq_for_ss, needs the video BIOS's table and is
  not made). }
function ReadDpReferenceClock(Gpu: PAmdGpu): LongWord;
var
  Io: ^TAmdDisplayIoRegisters;
  PllRequest: LongWord;
  DfsControl: LongWord;
begin
  Io := @Gpu^.Dcn.Io;
  PllRequest := 0;
  DfsControl := 0;
  if Io^.DpReferenceClock = AmdDpReferenceFromDfs then
  begin
    PllRequest := ReadRegisterDword(Gpu, Io^.ClockPllRequest);
    DfsControl := ReadRegisterDword(Gpu, Io^.ClockDpReferenceDivider);
    if (PllRequest = AmdUnreachableValue) or (DfsControl = AmdUnreachableValue) then
      Exit(Io^.DpReferenceClockKhz);
  end;
  Result := AmdDpReferenceClockKhz(Io^, PllRequest, DfsControl);
end;

function Field(Gpu: PAmdGpu; const Register: TAmdRegister; const RegisterField: TAmdRegisterField): LongWord;
begin
  Result := GetRegisterField(ReadIpRegister(Gpu, AmdIpDcn, Register), RegisterField);
end;

{ The DIG back end that is on and drives the front end taking Pipe's
  timing generator: the front end's number, -1 if none. BackEnd is the
  back end, Mode its DIG_MODE. }
function DigOfPipe(Gpu: PAmdGpu; Pipe: LongInt; out BackEnd: LongInt; out Mode: LongWord): LongInt;
var
  Io: ^TAmdDisplayIoRegisters;
  Candidate: LongInt;
  FrontEnd: LongInt;
  FrontEnds: LongWord;
begin
  Mode := 0;
  BackEnd := -1;
  Io := @Gpu^.Dcn.Io;
  for Candidate := 0 to Io^.DigCount - 1 do
  begin
    { dcn10_is_dig_enabled; DCN 4.1's also wants the back end's clock. }
    if (Field(Gpu, Io^.Digs[Candidate].BackEndEnableControl, Io^.BackEndEnable) = 0) or
       ((Io^.BackEndClockEnable.Mask <> 0) and
        (Field(Gpu, Io^.Digs[Candidate].BackEndModeControl, Io^.BackEndClockEnable) = 0)) then
      Continue;
    FrontEnds := Field(Gpu, Io^.Digs[Candidate].BackEndControl, Io^.BackEndFrontEnds);
    for FrontEnd := 0 to Io^.DigCount - 1 do
      if ((FrontEnds and (LongWord(1) shl FrontEnd)) <> 0) and
         (LongInt(Field(Gpu, Io^.Digs[FrontEnd].FrontEndControl, Io^.FrontEndSource)) = Pipe) then
      begin
        BackEnd := Candidate;
        Mode := Field(Gpu, Io^.Digs[Candidate].BackEndModeControl, Io^.BackEndMode);
        Exit(FrontEnd);
      end;
  end;
  Result := -1;
end;

function ReadPortEld(Gpu: PAmdGpu; constref Port: TAmdAudioPort; out Eld: TEld): Boolean;
var
  Edid: array[0..2 * EdidBlockBytes - 1] of Byte;
begin
  ZeroMemory(@Eld, SizeOf(Eld));
  if (Port.AuxEngine < 0) or not ReadAmdEdidOverAux(Gpu, Port.AuxEngine, 0, @Edid[0]) or
     (Edid[0] <> 0) or (Edid[1] <> $FF) or (Edid[126] = 0) or
     not ReadAmdEdidOverAux(Gpu, Port.AuxEngine, 1, @Edid[EdidBlockBytes]) then
    Exit(False);
  Result := BuildEld(@Edid[0], Length(Edid), True, Eld);
end;

function MonitorThere(Gpu: PAmdGpu; constref Port: TAmdAudioPort): Boolean;
var
  Revision: Byte;
  BackEnd: LongInt;
  Mode: LongWord;
begin
  if (Field(Gpu, Gpu^.Dcn.Pipes[Port.Pipe.Pipe].OtgControl, Gpu^.Dcn.OtgMasterEnable) = 0) or
     (DigOfPipe(Gpu, Port.Pipe.Pipe, BackEnd, Mode) <> Port.Dig) then
    Exit(False);
  if (Port.HotPlug >= 0) and (Port.HotPlug < Gpu^.Dcn.Io.DigCount) then
    Exit(Field(Gpu, Gpu^.Dcn.Io.Digs[Port.HotPlug].HotPlugStatus, Gpu^.Dcn.Io.HotPlugSense) <> 0);
  Result := (Port.AuxEngine >= 0) and ReadAmdDpcd(Gpu, Port.AuxEngine, 0, @Revision, 1);
end;

{ --- The provider's routines ---------------------------------------------------- }

function PortCount(Context: Pointer): LongInt;
begin
  Result := PAmdAudioState(Context)^.Count;
end;

function ReadPort(Context: Pointer; Index: LongInt; out Port: TDisplayAudioPort): Boolean;
var
  State: PAmdAudioState;
begin
  State := PAmdAudioState(Context);
  ZeroMemory(@Port, SizeOf(Port));
  if (Index < 0) or (Index >= State^.Count) then
    Exit(False);
  AcquireMutex(State^.Lock);
  Port.CodecPort := State^.Ports[Index].Dig;
  Port.Connector := State^.Ports[Index].Pipe.Connector;
  Port.IsDisplayPort := True;
  Port.Present := State^.Ports[Index].Present;
  Port.Eld := State^.Ports[Index].Eld;
  ReleaseMutex(State^.Lock);
  Result := True;
end;

function PowerUp(Context: Pointer): PChar;
var
  State: PAmdAudioState;
begin
  State := PAmdAudioState(Context);
  AcquireMutex(State^.Lock);
  if not State^.Initialized then
    AmdAudioHardwareInit(RegistersOf(State^.Gpu), 0);
  State^.Initialized := True;
  ReleaseMutex(State^.Lock);
  Result := nil;
end;

function EnablePort(Context: Pointer; Index: LongInt; Rate, Channels: LongWord): Boolean;
var
  State: PAmdAudioState;
  Port: ^TAmdAudioPort;
begin
  State := PAmdAudioState(Context);
  if (Index < 0) or (Index >= State^.Count) then
    Exit(False);
  AcquireMutex(State^.Lock);
  Port := @State^.Ports[Index];
  Result := State^.Initialized and Port^.Present;
  { The rate needs nothing more: DisplayPort's Maud/Naud are the
    hardware's (auto-calculated timestamps). }
  if Result and not Port^.Enabled then
  begin
    AmdAudioEnable(RegistersOf(State^.Gpu), OutputOf(State, Port^), Port^.Eld);
    Port^.Enabled := True;
  end;
  ReleaseMutex(State^.Lock);
end;

procedure DisablePortLocked(State: PAmdAudioState; Index: LongInt);
begin
  if not State^.Ports[Index].Enabled then
    Exit;
  AmdAudioDisable(RegistersOf(State^.Gpu), OutputOf(State, State^.Ports[Index]));
  State^.Ports[Index].Enabled := False;
end;

procedure DisablePort(Context: Pointer; Index: LongInt);
var
  State: PAmdAudioState;
begin
  State := PAmdAudioState(Context);
  if (Index < 0) or (Index >= State^.Count) then
    Exit;
  AcquireMutex(State^.Lock);
  DisablePortLocked(State, Index);
  ReleaseMutex(State^.Lock);
end;

function Poll(Context: Pointer): Boolean;
var
  State: PAmdAudioState;
  Index: LongInt;
  There: Boolean;
  Eld: TEld;
begin
  State := PAmdAudioState(Context);
  Result := False;
  AcquireMutex(State^.Lock);
  for Index := 0 to State^.Count - 1 do
  begin
    There := MonitorThere(State^.Gpu, State^.Ports[Index]);
    if There = State^.Ports[Index].Present then
      Continue;
    Result := True;
    if There then
    begin
      ReadPortEld(State^.Gpu, State^.Ports[Index], Eld);
      State^.Ports[Index].Eld := Eld;
    end
    else
    begin
      DisablePortLocked(State, Index);
      ZeroMemory(@State^.Ports[Index].Eld, SizeOf(TEld));
    end;
    State^.Ports[Index].Present := There;
  end;
  ReleaseMutex(State^.Lock);
end;

{ --- Starting ------------------------------------------------------------------------ }

procedure AddPort(State: PAmdAudioState; constref Pipe: TAmdAudioPipe);
var
  Gpu: PAmdGpu;
  Dig: LongInt;
  BackEnd: LongInt;
  Mode: LongWord;
  Port: ^TAmdAudioPort;
begin
  Gpu := State^.Gpu;
  if (State^.Count >= MaximumAmdAudioPorts) or
     ((Pipe.Sink >= 0) and Gpu^.Sinks[Pipe.Sink].IsEdp) then
    Exit;
  Dig := DigOfPipe(Gpu, Pipe.Pipe, BackEnd, Mode);
  if (Dig < 0) or (Dig >= Gpu^.Dcn.Io.AudioCount) then
    Exit;
  if Mode <> DigModeDisplayPort then
  begin
    AmdLogBegin(Gpu);
    DebugWrite('display audio: pipe ');
    DebugWriteDecimal(Pipe.Pipe);
    if Mode = DigModeHdmi then
      DebugWriteLine(' runs HDMI, whose audio (the ACR setup, the DDC engine) is not written yet')
    else
      DebugWriteLine(' runs neither DisplayPort SST nor HDMI: no audio');
    AmdLogEnd;
    Exit;
  end;
  Port := @State^.Ports[State^.Count];
  Port^.Pipe := Pipe;
  Port^.Dig := Dig;
  Port^.HotPlug := -1;
  Port^.AuxEngine := -1;
  if Pipe.Sink >= 0 then
    Port^.AuxEngine := Gpu^.Sinks[Pipe.Sink].AuxEngine;
  { The back end's HPD pin; the DIG count and over: none
    (dcn31_dio_link_encoder selects 5 for a USB4 port's). }
  Port^.HotPlug := LongInt(Field(Gpu, Gpu^.Dcn.Io.Digs[BackEnd].BackEndControl, Gpu^.Dcn.Io.BackEndHotPlug));
  Port^.Present := True;
  ReadPortEld(Gpu, Port^, Port^.Eld);
  Inc(State^.Count);
end;

procedure StartAmdDisplayAudio(Gpu: PAmdGpu; Device: PGraphicsDevice; const Pipes: array of TAmdAudioPipe);
var
  State: PAmdAudioState;
  Index: LongInt;
  Routines: TDisplayAudioRoutines;
begin
  if not Gpu^.HasDcn or not Gpu^.Dcn.HasIo then
  begin
    AmdLog(Gpu, 'display audio: this DCN''s audio registers are not listed; no HDMI/DP audio');
    Exit;
  end;
  State := PAmdAudioState(AllocateZeroedKernelMemory(SizeOf(TAmdAudioState)));
  if State = nil then
    Exit;
  State^.Gpu := Gpu;
  State^.DpReferenceClockKhz := ReadDpReferenceClock(Gpu);
  InitializeMutex(State^.Lock);
  for Index := 0 to High(Pipes) do
    AddPort(State, Pipes[Index]);
  Routines.PortCount := @PortCount;
  Routines.ReadPort := @ReadPort;
  Routines.PowerUp := @PowerUp;
  Routines.EnablePort := @EnablePort;
  Routines.DisablePort := @DisablePort;
  Routines.Poll := @Poll;
  Gpu^.Audio := State;
  RegisterDisplayAudioProvider(Gpu^.Pci, Device, DisplayAudioAmd, Routines, State);
  AmdLogBegin(Gpu);
  DebugWrite('display audio: ');
  DebugWriteDecimal(State^.Count);
  DebugWrite(' DisplayPort port(s)');
  for Index := 0 to State^.Count - 1 do
  begin
    DebugWrite(', pipe ');
    DebugWriteDecimal(State^.Ports[Index].Pipe.Pipe);
    DebugWrite(' on DIG ');
    DebugWriteDecimal(State^.Ports[Index].Dig);
    if State^.Ports[Index].Eld.Length > 0 then
    begin
      DebugWrite(' (ELD, ');
      DebugWriteDecimal(EldSadCount(State^.Ports[Index].Eld));
      DebugWrite(' formats)');
    end
    else
      DebugWrite(' (no audio in the EDID)');
  end;
  DebugWriteLine('');
  AmdLogEnd;
end;

procedure StopAmdDisplayAudio(Gpu: PAmdGpu);
begin
  if Gpu^.Audio = nil then
    Exit;
  UnregisterDisplayAudioProvider(Gpu^.Pci);
  FreeKernelMemory(Gpu^.Audio);
  Gpu^.Audio := nil;
end;

end.
