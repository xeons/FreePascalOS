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
  Graphics.DisplayAudio), on DCN 3.1.4 (Phoenix, the Framework 16's
  integrated GPU): the register lists of the other DCNs do not have the
  audio registers yet, and those GPUs get no provider (said in the log).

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
  AmdGpu.Reg.Dcn314;

const
  DigCount = 5;
  EndpointCount = 8;
  DigModeDisplayPort = 0;
  DigModeHdmi = 3;
  EdidBlockBytes = 128;
  { dcn314_clk_mgr's DPREFCLK (the spread spectrum adjustment, which
    needs the video BIOS's table, is not made). }
  DpReferenceClockKhz = 600000;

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
    Initialized: Boolean;
  end;

{ --- Registers for AmdGpu.Audio ------------------------------------------------ }

function RegisterOf(Register: TAmdAudioRegister; Instance: LongInt): TAmdRegister;
begin
  case Register of
    AmdAzEndpointIndex: Result := RegAzf0endpointAzaliaF0CodecEndpointIndex[Instance];
    AmdAzEndpointData: Result := RegAzf0endpointAzaliaF0CodecEndpointData[Instance];
    AmdAzSupportedSizeRates: Result := RegAzaliaF0CodecFunctionParameterSupportedSizeRates;
    AmdAzPowerStates: Result := RegAzaliaF0CodecFunctionParameterPowerStates;
    AmdAzStreamFormats: Result := RegAzaliaF0CodecFunctionParameterStreamFormats;
    AmdDtoSource: Result := RegDccgAudioDtoSource;
    AmdDto0Phase: Result := RegDccgAudioDto0Phase;
    AmdDto0Module: Result := RegDccgAudioDto0Module;
    AmdDto1Phase: Result := RegDccgAudioDto1Phase;
    AmdDto1Module: Result := RegDccgAudioDto1Module;
    AmdAfmtControl: Result := RegDigAfmtCntl[Instance];
    AmdDpSecControl: Result := RegDpDpSecCntl[Instance];
    AmdDpSecAudioN: Result := RegDpDpSecAudN[Instance];
    AmdDpSecTimestamp: Result := RegDpDpSecTimestamp[Instance];
    AmdAfmtAudioPacketControl: Result := RegAfmtAfmtAudioPacketControl[Instance];
    AmdAfmtAudioPacketControl2: Result := RegAfmtAfmtAudioPacketControl2[Instance];
    AmdAfmtInfoframeControl0: Result := RegAfmtAfmtInfoframeControl0[Instance];
    AmdAfmt60958Control0: Result := RegAfmtAfmt609580[Instance];
    AmdAfmtAudioSourceControl: Result := RegAfmtAfmtAudioSrcControl[Instance];
  else
    Result := RegAfmtAfmtMemPwr[Instance];
  end;
end;

function ReadRegister(Context: Pointer; Register: TAmdAudioRegister; Instance: LongInt): LongWord;
begin
  Result := ReadIpRegister(PAmdGpu(Context), AmdIpDcn, RegisterOf(Register, Instance));
end;

procedure WriteRegister(Context: Pointer; Register: TAmdAudioRegister; Instance: LongInt; Value: LongWord);
begin
  WriteIpRegister(PAmdGpu(Context), AmdIpDcn, RegisterOf(Register, Instance), Value);
end;

function RegistersOf(Gpu: PAmdGpu): TAmdAudioRegisters;
begin
  Result.Context := Gpu;
  Result.Read := @ReadRegister;
  Result.Write := @WriteRegister;
end;

function OutputOf(constref Port: TAmdAudioPort): TAmdAudioOutput;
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
  Result.DpReferenceClockKhz := DpReferenceClockKhz;
end;

{ --- Finding the ports ------------------------------------------------------------ }

function Field(Gpu: PAmdGpu; const Register: TAmdRegister; const RegisterField: TAmdRegisterField): LongWord;
begin
  Result := GetRegisterField(ReadIpRegister(Gpu, AmdIpDcn, Register), RegisterField);
end;

{ The DIG back end that is on and drives the front end taking Pipe's
  timing generator: the front end's number, -1 if none. BackEnd is the
  back end, Mode its DIG_MODE. }
function DigOfPipe(Gpu: PAmdGpu; Pipe: LongInt; out BackEnd: LongInt; out Mode: LongWord): LongInt;
var
  Candidate: LongInt;
  FrontEnd: LongInt;
  FrontEnds: LongWord;
begin
  Mode := 0;
  BackEnd := -1;
  for Candidate := 0 to DigCount - 1 do
  begin
    if Field(Gpu, RegDigDigBeEnCntl[Candidate], FieldDigDigBeEnCntlDigEnable) = 0 then
      Continue;
    FrontEnds := Field(Gpu, RegDigDigBeCntl[Candidate], FieldDigDigBeCntlDigFeSourceSelect);
    for FrontEnd := 0 to DigCount - 1 do
      if ((FrontEnds and (LongWord(1) shl FrontEnd)) <> 0) and
         (LongInt(Field(Gpu, RegDigDigFeCntl[FrontEnd], FieldDigDigFeCntlDigSourceSelect)) = Pipe) then
      begin
        BackEnd := Candidate;
        Mode := Field(Gpu, RegDigDigBeCntl[Candidate], FieldDigDigBeCntlDigMode);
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
  if (Port.HotPlug >= 0) and (Port.HotPlug < DigCount) then
    Exit(Field(Gpu, RegHpdDcHpdIntStatus[Port.HotPlug], FieldHpdDcHpdIntStatusDcHpdSense) <> 0);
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
    AmdAudioEnable(RegistersOf(State^.Gpu), OutputOf(Port^), Port^.Eld);
    Port^.Enabled := True;
  end;
  ReleaseMutex(State^.Lock);
end;

procedure DisablePortLocked(State: PAmdAudioState; Index: LongInt);
begin
  if not State^.Ports[Index].Enabled then
    Exit;
  AmdAudioDisable(RegistersOf(State^.Gpu), OutputOf(State^.Ports[Index]));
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
  if (Dig < 0) or (Dig >= EndpointCount) then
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
  { The back end's HPD pin; 5 and over: none (dcn31_dio_link_encoder
    selects 5 for a USB4 port's). }
  Port^.HotPlug := LongInt(Field(Gpu, RegDigDigBeCntl[BackEnd], FieldDigDigBeCntlDigHpdSelect));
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
  if not Gpu^.HasDcn or (AmdIpVersionBase(Gpu^.DcnVersion) <> AmdIpVersion(3, 1, 4)) then
  begin
    AmdLog(Gpu, 'display audio: only DCN 3.1.4''s audio registers are listed; no HDMI/DP audio');
    Exit;
  end;
  State := PAmdAudioState(AllocateZeroedKernelMemory(SizeOf(TAmdAudioState)));
  if State = nil then
    Exit;
  State^.Gpu := Gpu;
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
