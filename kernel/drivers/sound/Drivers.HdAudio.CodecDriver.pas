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
  The analog HD Audio codec drivers, bound to a controller's codec
  sub-nodes (hd-audio.codec) as Linux binds its codec drivers by the
  codec's vendor id:

  - hda-codec-realtek: every Realtek codec (vendor 10ech), with its
    machine's fix-ups (Drivers.HdAudio.Fixups) and Linux's start-up
    for the codec (EAPD by verb, the headphone depop calibration:
    Drivers.HdAudio.RealtekInit), at start and after a resume;
  - hda-codec-generic: any other codec (the fallback, as Linux's
    generic parser).

  A codec with an output path (Drivers.HdAudio.Codecs) gets an audio
  output, one with an input path an audio input, each on a stream of
  the controller (Drivers.HdAudio.Bus). Both carry 16-bit stereo at
  48 kHz; the output's volume and the input's gain are their
  converters' amplifiers. The output plays on every analog output pin
  (speakers, headphones, line outs: Drivers.HdAudio.Automute), the
  input records from the microphone Drivers.HdAudio.InputChoice picks.
  The codec's jacks are properties of its node (jack.headphone =
  "plugged in"): read when it starts and, when a jack can detect
  presence, every second by the codec's thread (Linux's jack polling),
  a change posted as a property event. A change of the jacks runs, on
  that thread, what Linux's jack callbacks do: the input's microphone,
  a Realtek combo jack's headset mode (Drivers.HdAudio.HeadsetMode,
  when the machine's fix-up has it) and the automute of the speakers.

  The output and input belong to the codec's node: stopping the codec
  (or its controller, which stops the codec first) unregisters the
  output and holds the input with its readers; the next start takes it
  again.
}
unit Drivers.HdAudio.CodecDriver;

{$mode objfpc}
{$pointermath on}

interface

procedure RegisterHdAudioCodecDrivers;

implementation

uses
  Abi.SystemCalls,
  Io.PowerManagement,
  Memory.KernelHeap,
  Io.AudioOutput,
  Io.AudioInput,
  Io.AudioVolume,
  Io.SubFunctionMatching,
  Drivers.HdAudio.Verbs,
  Drivers.HdAudio.Codecs,
  Drivers.HdAudio.Jacks,
  Drivers.HdAudio.JackWatch,
  Drivers.HdAudio.Fixups,
  Drivers.HdAudio.Automute,
  Drivers.HdAudio.InputChoice,
  Drivers.HdAudio.HeadsetMode,
  Drivers.HdAudio.RealtekInit,
  Drivers.HdAudio.Bus,
  Kernel.Mutex,
  Kernel.Scheduler,
  Io.TextBuffers,
  Debug.Output,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.DeviceManager;

type
  PCodecDriver = ^TCodecDriver;

  PCodecDirection = ^TCodecDirection;
  TCodecDirection = record
    Codec: PCodecDriver;
    IsInput: Boolean;
    Path: TCodecPath;
    Stream: PHdAudioStreamHandle;
    Output: PAudioOutput;
    Input: PAudioInput;
  end;

  TCodecDriver = record
    Node: PDeviceNode;
    Bus: PHdAudioBus;
    Access: THdAudioCodecAccess;
    HasFixup: Boolean;
    Fixup: TCodecFixup;
    Playback: TCodecDirection;
    Capture: TCodecDirection;
    HasPlayback: Boolean;
    HasCapture: Boolean;
    Jacks: TJackWatch;
    { Guards the pins' state below and the amplifiers. }
    Lock: TMutex;
    Outputs: TCodecOutputs;
    Choice: TInputChoice;
    InputPin: LongWord;
    CaptureGainPercent: LongWord;
    HasHeadset: Boolean;
    Headset: TRealtekHeadset;
  end;

function OverridesOf(Codec: PCodecDriver): PPinOverrides;
begin
  if Codec^.HasFixup then
    Result := @Codec^.Fixup.Pins
  else
    Result := nil;
end;

{ --- The audio framework's routines ------------------------------------------ }

procedure StartDirection(Context: Pointer);
var
  Direction: PCodecDirection;
begin
  Direction := PCodecDirection(Context);
  if Direction^.Stream <> nil then
    Direction^.Codec^.Bus^.RunStream(Direction^.Codec^.Bus^.Controller, Direction^.Stream);
end;

procedure StopDirection(Context: Pointer);
var
  Direction: PCodecDirection;
begin
  Direction := PCodecDirection(Context);
  if Direction^.Stream <> nil then
    Direction^.Codec^.Bus^.HaltStream(Direction^.Codec^.Bus^.Controller, Direction^.Stream);
end;

function DirectionPosition(Context: Pointer): LongWord;
var
  Direction: PCodecDirection;
begin
  Direction := PCodecDirection(Context);
  if Direction^.Stream = nil then
    Exit(0);
  Result := Direction^.Codec^.Bus^.StreamPosition(Direction^.Stream);
end;

{ The output converter's amplifier at Percent's level on the volume
  curve (Io.AudioVolume: 100% its 0 dB step), muted at 0. }
function PlaybackGain(constref Path: TCodecPath; Percent: LongWord): LongWord;
begin
  if Percent = 0 then
    Result := AmplifierMute
  else
    Result := AmplifierStepFor(Percent, Path.AmplifierSteps, Path.AmplifierZeroStep, Path.AmplifierStepMillibels);
end;

{ The input converter's amplifier at Percent of its steps (muted at 0). }
function InputGain(constref Path: TCodecPath; Percent: LongWord): LongWord;
begin
  if Percent = 0 then
    Result := AmplifierMute
  else
    Result := Path.AmplifierSteps * Percent div 100;
end;

procedure SetPlaybackVolume(Context: Pointer; Percent: LongWord);
var
  Codec: PCodecDriver;
begin
  Codec := PCodecDirection(Context)^.Codec;
  AcquireMutex(Codec^.Lock);
  SetOutputsAmplifier(Codec^.Access, Codec^.Outputs, PlaybackGain(Codec^.Playback.Path, Percent));
  ReleaseMutex(Codec^.Lock);
end;

procedure ApplyCaptureGain(Codec: PCodecDriver);
begin
  CodecShortVerb(Codec^.Access, Codec^.Capture.Path.Converter, VerbSetAmplifier,
    AmplifierInput or AmplifierBothSides or (Codec^.Capture.Path.ConnectionIndex shl 8) or
    InputGain(Codec^.Capture.Path, Codec^.CaptureGainPercent));
end;

procedure SetCaptureGain(Context: Pointer; Percent: LongWord);
var
  Codec: PCodecDriver;
begin
  Codec := PCodecDirection(Context)^.Codec;
  AcquireMutex(Codec^.Lock);
  Codec^.CaptureGainPercent := Percent;
  ApplyCaptureGain(Codec);
  ReleaseMutex(Codec^.Lock);
end;

{ The controller's deferred call: periods of the stream are done. }
procedure DirectionElapsed(Context: Pointer);
var
  Direction: PCodecDirection;
  Output: PAudioOutput;
  Input: PAudioInput;
begin
  Direction := PCodecDirection(Context);
  if Direction^.IsInput then
  begin
    Input := Direction^.Input;
    if Input <> nil then
      AudioInputPeriodsElapsed(Input);
  end
  else
  begin
    Output := Direction^.Output;
    if Output <> nil then
      AudioPeriodsElapsed(Output);
  end;
end;

{ --- Outputs and inputs ---------------------------------------------------------- }

function StartPlayback(Codec: PCodecDriver): Boolean;
var
  Routines: TAudioDriverRoutines;
  Direction: PCodecDirection;
begin
  Result := False;
  Direction := @Codec^.Playback;
  Direction^.Codec := Codec;
  Direction^.IsInput := False;
  if not FindCodecOutputs(Codec^.Access, 0, OverridesOf(Codec), Codec^.Outputs) then
    Exit;
  Direction^.Path := Codec^.Outputs.Items[0].Path;
  if (Direction^.Path.SupportedRates and RateBit48000) = 0 then
    Exit;
  Routines.Start := @StartDirection;
  Routines.Stop := @StopDirection;
  Routines.Position := @DirectionPosition;
  Routines.SetVolume := @SetPlaybackVolume;
  Routines.Kind := AudioOutputKindHdAudio;
  Routines.PeriodWritten := nil;
  Direction^.Output := RegisterAudioOutput(Routines, Direction, Codec^.Bus^.Dma);
  if Direction^.Output = nil then
    Exit;
  Direction^.Stream := Codec^.Bus^.OpenStream(Codec^.Bus^.Controller, False, Direction^.Output^.PeriodsDeviceAddress,
    @DirectionElapsed, Direction);
  if Direction^.Stream = nil then
  begin
    UnregisterAudioOutput(Direction^.Output);
    Direction^.Output := nil;
    Exit;
  end;
  SetOutputsStream(Codec^.Access, Codec^.Outputs, Codec^.Bus^.StreamTag(Direction^.Stream));
  { For the equalizer's defaults made for a machine: the codec and the
    board (10EC0295h, F1110006h). }
  with Codec^.Node^.SubFunction do
    if HasCodecIdentity then
      SetAudioOutputHardwareId(Direction^.Output, (QWord(VendorId) shl 48) or (QWord(DeviceId) shl 32) or
        (QWord(SubsystemVendorId) shl 16) or SubsystemId);
  Result := True;
end;

function StartCapture(Codec: PCodecDriver): Boolean;
var
  Routines: TAudioInputRoutines;
  Direction: PCodecDirection;
begin
  Result := False;
  Direction := @Codec^.Capture;
  Direction^.Codec := Codec;
  Direction^.IsInput := True;
  if not FindInputPath(Codec^.Access, 0, OverridesOf(Codec), Direction^.Path) or
     ((Direction^.Path.SupportedRates and RateBit48000) = 0) then
    Exit;
  Routines.Start := @StartDirection;
  Routines.Stop := @StopDirection;
  Routines.Position := @DirectionPosition;
  Routines.SetGain := @SetCaptureGain;
  Direction^.Input := RegisterAudioInput(Routines, Direction, AudioInputRankCodec, Codec^.Bus^.Dma);
  if Direction^.Input = nil then
    Exit;
  Direction^.Stream := Codec^.Bus^.OpenStream(Codec^.Bus^.Controller, True, Direction^.Input^.PeriodsDeviceAddress,
    @DirectionElapsed, Direction);
  if Direction^.Stream = nil then
  begin
    DetachAudioInput(Direction^.Input);
    Direction^.Input := nil;
    Exit;
  end;
  SetConverterStream(Codec^.Access, Direction^.Path, Codec^.Bus^.StreamTag(Direction^.Stream));
  Codec^.InputPin := Direction^.Path.Pin;
  Codec^.CaptureGainPercent := 100;
  Result := True;
end;

{ --- The jacks' consequences ---------------------------------------------------- }

procedure CodecDelay(Milliseconds: LongWord);
begin
  SleepMilliseconds(Milliseconds);
end;

{ The input records from Pin now: its path set up (the old converter
  let go of the stream when the new one is another), the gain kept. }
procedure SwitchInput(Codec: PCodecDriver; Pin: LongWord);
var
  Path: TCodecPath;
  Tag: LongWord;
begin
  Tag := Codec^.Bus^.StreamTag(Codec^.Capture.Stream);
  if not FindInputPathTo(Codec^.Access, Pin, Tag, OverridesOf(Codec), Path) then
    Exit;
  if Path.Converter <> Codec^.Capture.Path.Converter then
    CodecVerb(Codec^.Access, Codec^.Capture.Path.Converter, VerbSetStream, 0);
  SetConverterStream(Codec^.Access, Path, Tag);
  Codec^.Capture.Path := Path;
  Codec^.InputPin := Pin;
  ApplyCaptureGain(Codec);
end;

function PinJackPresent(Codec: PCodecDriver; Pin: LongWord): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to Codec^.Jacks.Jacks.Count - 1 do
    if Codec^.Jacks.Jacks.Items[Index].Pin = Pin then
      Exit(Codec^.Jacks.Jacks.Items[Index].Detectable and
        (Codec^.Jacks.Jacks.Items[Index].Presence = JackPresent));
  Result := False;
end;

procedure PublishPins(Codec: PCodecDriver);
var
  Text: array[0..63] of Char;
  Index: LongInt;
begin
  if Codec^.HasPlayback and (Codec^.Outputs.AutomuteSpeaker or Codec^.Outputs.AutomuteLineOut) then
  begin
    Text[0] := #0;
    for Index := 0 to Codec^.Outputs.Count - 1 do
      if Codec^.Outputs.Items[Index].Muted then
      begin
        if Text[0] <> #0 then
          AppendText(@Text[0], SizeOf(Text), ', ');
        AppendText(@Text[0], SizeOf(Text), OutputRoleName(Codec^.Outputs.Items[Index].Role));
      end;
    if Text[0] = #0 then
      AppendText(@Text[0], SizeOf(Text), 'nothing muted')
    else
      AppendText(@Text[0], SizeOf(Text), ' muted');
    SetNodeTextProperty(Codec^.Node, 'automute', @Text[0]);
  end;
  if Codec^.HasCapture then
  begin
    Text[0] := #0;
    if Codec^.InputPin = Codec^.Choice.Internal then
      AppendText(@Text[0], SizeOf(Text), 'built-in microphone, pin ')
    else if Codec^.Choice.FollowsHeadphone and (Codec^.InputPin = Codec^.Choice.External) then
      AppendText(@Text[0], SizeOf(Text), 'headset microphone, pin ')
    else
      AppendText(@Text[0], SizeOf(Text), 'microphone, pin ');
    AppendHexText(@Text[0], SizeOf(Text), Codec^.InputPin, 2);
    SetNodeTextProperty(Codec^.Node, 'input', @Text[0]);
  end;
  if Codec^.HasHeadset then
  begin
    Text[0] := #0;
    AppendText(@Text[0], SizeOf(Text), HeadsetModeName(Codec^.Headset.Mode));
    if Codec^.Headset.Mode = HeadsetModeHeadset then
    begin
      AppendText(@Text[0], SizeOf(Text), ' (');
      AppendText(@Text[0], SizeOf(Text), HeadsetPlugName(Codec^.Headset.Plug));
      AppendText(@Text[0], SizeOf(Text), ')');
    end;
    SetNodeTextProperty(Codec^.Node, 'headset', @Text[0]);
  end;
end;

{ What Linux's jack callbacks do, in its order: the microphone
  (auto-mic or the capture source), the headset mode, the automute. }
{ Where the sound goes now, for the equalizer: headphones when they are
  in, else the speakers, else the line out (the first output pin's
  role on a codec without speakers). }
function SoundingRoute(constref Outputs: TCodecOutputs): LongWord;
var
  Index: LongInt;
  HasSpeaker: Boolean;
begin
  HasSpeaker := False;
  for Index := 0 to Outputs.Count - 1 do
    if Outputs.Items[Index].Role = OutputSpeaker then
      HasSpeaker := True;
  if Outputs.HeadphonePresent then
    Result := AudioRouteHeadphones
  else if HasSpeaker then
    Result := AudioRouteSpeaker
  else if (Outputs.Count > 0) and (Outputs.Items[0].Role = OutputHeadphone) then
    Result := AudioRouteHeadphones
  else
    Result := AudioRouteLineOut;
end;

procedure FollowJacks(Codec: PCodecDriver);
var
  Wanted: LongWord;
begin
  AcquireMutex(Codec^.Lock);
  if Codec^.HasPlayback then
    ReadOutputJacks(Codec^.Outputs, Codec^.Jacks.Jacks);
  if Codec^.HasCapture then
  begin
    Wanted := WantedInputPin(Codec^.Choice, PinJackPresent(Codec, Codec^.Choice.External),
      Codec^.Outputs.HeadphonePresent);
    if (Wanted <> 0) and (Wanted <> Codec^.InputPin) then
      SwitchInput(Codec, Wanted);
  end;
  if Codec^.HasHeadset then
    UpdateRealtekHeadset(Codec^.Access, Codec^.Headset, PinJackPresent(Codec, Codec^.Headset.HeadphonePin),
      Codec^.InputPin = Codec^.Headset.MicrophonePin);
  if Codec^.HasPlayback then
  begin
    UpdateAutomute(Codec^.Access, Codec^.Outputs);
    SetAudioOutputRoute(Codec^.Playback.Output, SoundingRoute(Codec^.Outputs));
  end;
  ReleaseMutex(Codec^.Lock);
  PublishPins(Codec);
end;

procedure CodecJackChanged(Context: Pointer; Jack: LongInt);
begin
  FollowJacks(PCodecDriver(Context));
end;

{ The headset mode, when the fix-up has it and the codec is one whose
  steps are known: on the first headphone pin and the headset
  microphone. }
procedure SetUpHeadset(Codec: PCodecDriver);
var
  Index: LongInt;
  HeadphonePin: LongWord;
begin
  Codec^.HasHeadset := False;
  if not Codec^.HasFixup or not Codec^.Fixup.HeadsetMode or
     not HasRealtekHeadsetMode(Codec^.Node^.SubFunction.DeviceId) or not Codec^.Choice.FollowsHeadphone then
    Exit;
  HeadphonePin := 0;
  for Index := 0 to Codec^.Outputs.Count - 1 do
    if (HeadphonePin = 0) and (Codec^.Outputs.Items[Index].Role = OutputHeadphone) then
      HeadphonePin := Codec^.Outputs.Items[Index].Path.Pin;
  if HeadphonePin = 0 then
    Exit;
  SetUpRealtekHeadset(Codec^.Headset, HeadphonePin, Codec^.Choice.External, @CodecDelay);
  Codec^.HasHeadset := True;
end;

{ --- Starting, waking, stopping ------------------------------------------------- }

procedure DescribeCodec(Codec: PCodecDriver);
begin
  DebugBeginMessage;
  DebugWriteTag('audio');
  DebugWrite(@Codec^.Node^.Location[0]);
  DebugWrite(': ');
  DebugWrite(@Codec^.Node^.Name[0]);
  if Codec^.HasPlayback then
    with Codec^.Playback.Path do
    begin
      DebugWrite(', converter ');
      DebugWriteDecimal(Converter);
      DebugWrite(' to pin ');
      DebugWriteDecimal(Pin);
      { The volume's range: 0 dB at the zero step. }
      DebugWrite(', volume ');
      DebugWriteDecimal(AmplifierSteps + 1);
      DebugWrite(' steps of ');
      DebugWriteDecimal(AmplifierStepMillibels);
      DebugWrite(' mB, 0 dB at ');
      DebugWriteDecimal(AmplifierZeroStep);
    end;
  if Codec^.HasPlayback and (Codec^.Outputs.Count > 1) then
  begin
    DebugWrite(', ');
    DebugWriteDecimal(Codec^.Outputs.Count);
    DebugWrite(' output pins');
    if Codec^.Outputs.AutomuteSpeaker then
      DebugWrite(' (speaker automute)');
  end;
  if Codec^.HasCapture then
  begin
    DebugWrite(', input from pin ');
    DebugWriteDecimal(Codec^.Capture.Path.Pin);
  end;
  if Codec^.HasHeadset then
    DebugWrite(', headset mode');
  DebugWrite(', ');
  DebugWriteDecimal(Codec^.Jacks.Jacks.Count);
  DebugWrite(' jacks (');
  DebugWriteDecimal(DetectableJackCount(Codec^.Jacks.Jacks));
  DebugWrite(' detecting)');
  if Codec^.HasFixup then
  begin
    DebugWrite(', fix-up ');
    DebugWrite(Codec^.Fixup.Name);
  end;
  DebugWriteLine('');
  DebugEndMessage;
end;

{ Waking reset the codec (the controller's handler, registered before,
  reset the link): the fix-up, the Realtek start-up and the paths
  again. }
{ The first pin the board calls a headphone jack (Linux's
  alc_get_hp_pin), 0 if none. }
function BoardHeadphonePin(Codec: PCodecDriver): LongWord;
var
  Group, Nodes, Node, Configuration: LongWord;
  Index: LongInt;
begin
  Result := 0;
  Group := AudioFunctionGroup(Codec^.Access);
  if Group = 0 then
    Exit;
  Nodes := CodecParameter(Codec^.Access, Group, ParameterNodeCount);
  for Index := 0 to LongInt(SubordinateCount(Nodes)) - 1 do
  begin
    Node := FirstSubordinate(Nodes) + LongWord(Index);
    if WidgetType(Codec^.Access, Node) <> WidgetTypePin then
      Continue;
    Configuration := EffectivePinConfiguration(Codec^.Access, Node, OverridesOf(Codec));
    if (((Configuration shr 20) and $F) = DeviceHeadphones) and (((Configuration shr 30) and 3) <> PortNone) then
      Exit(Node);
  end;
end;

{ Linux's start-up for a Realtek codec, before the paths. }
procedure StartRealtek(Codec: PCodecDriver);
begin
  if Codec^.Node^.SubFunction.HasCodecIdentity and (Codec^.Node^.SubFunction.VendorId = $10EC) then
    StartRealtekCodec(Codec^.Access, Codec^.Node^.SubFunction.DeviceId, BoardHeadphonePin(Codec), @CodecDelay);
end;

procedure ResumeCodec(Context: Pointer);
var
  Codec: PCodecDriver;
begin
  Codec := PCodecDriver(Context);
  AcquireMutex(Codec^.Lock);
  if Codec^.HasFixup then
    ApplyCodecFixup(Codec^.Access, Codec^.Fixup);
  StartRealtek(Codec);
  if Codec^.HasPlayback and FindCodecOutputs(Codec^.Access, 0, OverridesOf(Codec), Codec^.Outputs) then
    SetOutputsStream(Codec^.Access, Codec^.Outputs, Codec^.Bus^.StreamTag(Codec^.Playback.Stream));
  if Codec^.HasCapture and FindInputPathTo(Codec^.Access, Codec^.InputPin, 0, OverridesOf(Codec),
     Codec^.Capture.Path) then
    SetConverterStream(Codec^.Access, Codec^.Capture.Path, Codec^.Bus^.StreamTag(Codec^.Capture.Stream));
  if Codec^.HasHeadset then
    ForgetRealtekHeadset(Codec^.Headset);
  ReleaseMutex(Codec^.Lock);
  FollowJacks(Codec);
end;

procedure QuietCodec(Codec: PCodecDriver);
begin
  if Codec^.Playback.Output <> nil then
    UnregisterAudioOutput(Codec^.Playback.Output);
  Codec^.Playback.Output := nil;
  if Codec^.Capture.Input <> nil then
    DetachAudioInput(Codec^.Capture.Input);
  Codec^.Capture.Input := nil;
  if Codec^.Playback.Stream <> nil then
    Codec^.Bus^.CloseStream(Codec^.Bus^.Controller, Codec^.Playback.Stream);
  Codec^.Playback.Stream := nil;
  if Codec^.Capture.Stream <> nil then
    Codec^.Bus^.CloseStream(Codec^.Bus^.Controller, Codec^.Capture.Stream);
  Codec^.Capture.Stream := nil;
end;

function StartCodec(Node: PDeviceNode): TDeviceStartStatus;
var
  Codec: PCodecDriver;
  Bus: PHdAudioBus;
begin
  Bus := HdAudioBusOf(Node);
  if Bus = nil then
  begin
    SetNodeReason(Node, 'its controller is not running');
    Exit(DeviceStartFailed);
  end;
  Codec := PCodecDriver(AllocateZeroedKernelMemory(SizeOf(TCodecDriver)));
  if Codec = nil then
    Exit(DeviceStartFailed);
  Codec^.Node := Node;
  Codec^.Bus := Bus;
  Codec^.Access := Bus^.Access;
  InitializeMutex(Codec^.Lock);
  Codec^.HasFixup := FindCodecFixup(Node^.SubFunction, Codec^.Fixup);
  if Codec^.HasFixup then
  begin
    ApplyCodecFixup(Codec^.Access, Codec^.Fixup);
    SetNodeTextProperty(Node, 'fixup', Codec^.Fixup.Name);
  end;
  StartRealtek(Codec);
  Codec^.HasPlayback := StartPlayback(Codec);
  Codec^.HasCapture := StartCapture(Codec);
  if not Codec^.HasPlayback and not Codec^.HasCapture then
  begin
    QuietCodec(Codec);
    FreeKernelMemory(Codec);
    SetNodeReason(Node, 'no analog output or input path at 48 kHz');
    Exit(DeviceStartFailed);
  end;
  Node^.DriverContext := Codec;
  FindInputChoice(Codec^.Access, OverridesOf(Codec), Codec^.HasFixup and Codec^.Fixup.HeadsetMode, Codec^.Choice);
  SetUpHeadset(Codec);
  StartJackWatch(Codec^.Jacks, Node, Codec^.Access, OverridesOf(Codec), @CodecJackChanged, Codec);
  FollowJacks(Codec);
  RegisterPowerHandler('HD Audio codec', PowerStageDevices, nil, @ResumeCodec, Codec);
  DescribeCodec(Codec);
  Result := DeviceStartOk;
end;

{ The output goes (its streams move to the default; the next start's
  output takes its place), the input is held with its readers, the
  streams are closed and the jack thread ends. }
function StopCodec(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Codec: PCodecDriver;
begin
  Codec := PCodecDriver(Node^.DriverContext);
  if not StopJackWatch(Codec^.Jacks) then
    Exit(False);
  QuietCodec(Codec);
  Result := True;
end;

procedure RemoveCodec(Node: PDeviceNode);
begin
  FreeKernelMemory(Node^.DriverContext);
  Node^.DriverContext := nil;
end;

var
  GenericMatches: array[0..1] of TDeviceMatch;
  RealtekMatches: array[0..1] of TDeviceMatch;
  GenericDescription: TDriverDescription;
  RealtekDescription: TDriverDescription;

procedure RegisterCodecDriver(var Description: TDriverDescription; Name: PChar; Matches: PDeviceMatch);
begin
  RegisterBusDriver(Description, DeviceBusSubFunction, Name, Matches, DeviceServiceIoSystem, @StartCodec);
  Description.StopDevice := @StopCodec;
  Description.RemoveDevice := @RemoveCodec;
end;

procedure RegisterHdAudioCodecDrivers;
begin
  GenericMatches[0] := SubFunctionNameMatch(DeviceBusSubFunction, HdAudioCodecFunction, DeviceRankGenericFallback, nil);
  GenericMatches[1] := EndOfMatches;
  RegisterCodecDriver(GenericDescription, 'hda-codec-generic', @GenericMatches[0]);
  RealtekMatches[0] := HdAudioVendorMatch($10EC, nil);
  RealtekMatches[1] := EndOfMatches;
  RegisterCodecDriver(RealtekDescription, 'hda-codec-realtek', @RealtekMatches[0]);
end;

end.
