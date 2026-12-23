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
    machine's fix-ups (Drivers.HdAudio.Fixups);
  - hda-codec-generic: any other codec (the fallback, as Linux's
    generic parser).

  A codec with an output path (Drivers.HdAudio.Codecs) gets an audio
  output, one with an input path an audio input, each on a stream of
  the controller (Drivers.HdAudio.Bus). Both carry 16-bit stereo at
  48 kHz; the output's volume and the input's gain are their
  converters' amplifiers. The codec's jacks are properties of its node
  (jack.headphone = "plugged in"): read when it starts and, when a jack
  can detect presence, every second by the codec's thread (Linux's jack
  polling), a change posted as a property event.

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
  Drivers.HdAudio.Bus,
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
  Direction: PCodecDirection;
begin
  Direction := PCodecDirection(Context);
  CodecShortVerb(Direction^.Codec^.Access, Direction^.Path.Converter, VerbSetAmplifier,
    AmplifierOutput or AmplifierBothSides or PlaybackGain(Direction^.Path, Percent));
end;

procedure SetCaptureGain(Context: Pointer; Percent: LongWord);
var
  Direction: PCodecDirection;
begin
  Direction := PCodecDirection(Context);
  CodecShortVerb(Direction^.Codec^.Access, Direction^.Path.Converter, VerbSetAmplifier,
    AmplifierInput or AmplifierBothSides or (Direction^.Path.ConnectionIndex shl 8) or
    InputGain(Direction^.Path, Percent));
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
  if not FindOutputPath(Codec^.Access, 0, OverridesOf(Codec), Direction^.Path) or
     ((Direction^.Path.SupportedRates and RateBit48000) = 0) then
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
  SetConverterStream(Codec^.Access, Direction^.Path, Codec^.Bus^.StreamTag(Direction^.Stream));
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
  Direction^.Input := RegisterAudioInput(Routines, Direction, Codec^.Bus^.Dma);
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
  Result := True;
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
  if Codec^.HasCapture then
  begin
    DebugWrite(', input from pin ');
    DebugWriteDecimal(Codec^.Capture.Path.Pin);
  end;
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
  reset the link): the fix-up and the paths again. }
procedure ResumeCodec(Context: Pointer);
var
  Codec: PCodecDriver;
begin
  Codec := PCodecDriver(Context);
  if Codec^.HasFixup then
    ApplyCodecFixup(Codec^.Access, Codec^.Fixup);
  if Codec^.HasPlayback and FindOutputPath(Codec^.Access, 0, OverridesOf(Codec), Codec^.Playback.Path) then
    SetConverterStream(Codec^.Access, Codec^.Playback.Path, Codec^.Bus^.StreamTag(Codec^.Playback.Stream));
  if Codec^.HasCapture and FindInputPath(Codec^.Access, 0, OverridesOf(Codec), Codec^.Capture.Path) then
    SetConverterStream(Codec^.Access, Codec^.Capture.Path, Codec^.Bus^.StreamTag(Codec^.Capture.Stream));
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
  Codec^.HasFixup := FindCodecFixup(Node^.SubFunction, Codec^.Fixup);
  if Codec^.HasFixup then
  begin
    ApplyCodecFixup(Codec^.Access, Codec^.Fixup);
    SetNodeTextProperty(Node, 'fixup', Codec^.Fixup.Name);
  end;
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
  StartJackWatch(Codec^.Jacks, Node, Codec^.Access, OverridesOf(Codec), nil, nil);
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
