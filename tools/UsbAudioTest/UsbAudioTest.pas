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
  make usb-audio-test: the USB audio driver's plain units
  (Drivers.UsbAudioFunction, Drivers.UsbAudioEndpoints,
  Drivers.UsbAudioMixer, Drivers.UsbAudioQuirks) against model devices
  built from the class specifications' descriptor layouts (audio-v2.h,
  audio-v3.h, audio.h) and answering their class requests as Linux
  7.3.7's sound/usb expects:
  - a UAC2 high speed interface: a clock selector over an internal and
    an external source, playback with explicit feedback (16 and 24 bit
    settings), capture, feature units;
  - the same with the selector on the invalid external source (the
    autoclock switch) and with the internal source refusing GET_RANGE;
  - a UAC2 playback interface with implicit feedback from the next
    interface (implicit.c's generic UAC2 rule);
  - a UAC3 BADD headset (fixed formats from wMaxPacketSize, power
    domains) and a full UAC3 function (the cluster descriptor through
    the high capability request);
  - a UAC1 full speed DAC (QEMU's usb-audio is one).
  Each checks the formats parsed, the clock chosen, the requests sent
  (rate set and read back, selector, pitch, set interface order), the
  packet sizes and feedback arithmetic of endpoint.c and the mixer's
  ranges.
}
program UsbAudioTest;

{$mode objfpc}
{$pointermath on}

uses
  SysUtils,
  Drivers.UsbTopology,
  Drivers.UsbAudioQuirks,
  Drivers.UsbAudioFunction,
  Drivers.UsbAudioEndpoints,
  Drivers.UsbAudioMixer;

var
  Failures: Integer = 0;
  Checks: Integer = 0;

procedure Check(Condition: Boolean; const What: string);
begin
  Inc(Checks);
  if not Condition then
  begin
    Inc(Failures);
    WriteLn('FAIL: ', What);
  end;
end;

procedure CheckNumber(Actual, Expected: Int64; const What: string);
begin
  Inc(Checks);
  if Actual <> Expected then
  begin
    Inc(Failures);
    WriteLn('FAIL: ', What, ': ', Actual, ', expected ', Expected);
  end;
end;

{ --- Descriptor building ------------------------------------------------------- }

var
  Bytes: array[0..4095] of Byte;
  ByteCount: Integer;

procedure Add(const Values: array of Byte);
var
  Index: Integer;
begin
  for Index := 0 to High(Values) do
  begin
    Bytes[ByteCount] := Values[Index];
    Inc(ByteCount);
  end;
end;

procedure StartConfiguration;
begin
  ByteCount := 0;
  Add([9, 2, 0, 0, 3, 1, 0, $80, 50]);
end;

procedure Interface_(Number, Alternate, Endpoints, InterfaceClass, Subclass, Protocol: Byte);
begin
  Add([9, 4, Number, Alternate, Endpoints, InterfaceClass, Subclass, Protocol, 0]);
end;

procedure Association(First, Count, Subclass, Protocol: Byte);
begin
  Add([8, $0B, First, Count, 1, Subclass, Protocol, 0]);
end;

procedure Endpoint(Address, Attributes: Byte; MaximumPacket: Word; Interval: Byte);
begin
  Add([7, 5, Address, Attributes, Byte(MaximumPacket), Byte(MaximumPacket shr 8), Interval]);
end;

{ --- The model device ----------------------------------------------------------- }

type
  TModelClock = record
    Id: Byte;
    Rate: LongWord;
    Valid: Byte;
    RangeFails: Boolean;
    Triplets: array[0..3, 0..2] of LongWord;
    TripletCount: Integer;
  end;

  TModel = record
    Clocks: array[0..3] of TModelClock;
    ClockCount: Integer;
    SelectorPin: Byte;
    SelectorId: Byte;
    { The control values of feature units (unit shl 8 or control). }
    VolumeMinimum: SmallInt;
    VolumeMaximum: SmallInt;
    VolumeResolution: SmallInt;
    VolumeCurrent: SmallInt;
    Cluster: array[0..63] of Byte;
    ClusterLength: Integer;
    PowerState: array[0..15] of Byte;
    PowerDomains: Boolean;
    EndpointRate: LongWord;
    Log: array[0..511] of string;
    LogCount: Integer;
    SetInterfaces: string;
    Slept: LongWord;
  end;

var
  Model: TModel;

procedure Log(const Text: string);
begin
  if Model.LogCount <= High(Model.Log) then
  begin
    Model.Log[Model.LogCount] := Text;
    Inc(Model.LogCount);
  end;
end;

function Logged(const Text: string): Integer;
var
  Index: Integer;
begin
  Result := 0;
  for Index := 0 to Model.LogCount - 1 do
    if Model.Log[Index] = Text then
      Inc(Result);
end;

function LoggedIndex(const Text: string): Integer;
var
  Index: Integer;
begin
  for Index := 0 to Model.LogCount - 1 do
    if Model.Log[Index] = Text then
      Exit(Index);
  Result := -1;
end;

function ClockOf(Id: Byte): Integer;
var
  Index: Integer;
begin
  for Index := 0 to Model.ClockCount - 1 do
    if Model.Clocks[Index].Id = Id then
      Exit(Index);
  Result := -1;
end;

procedure Put32(Data: PByte; Value: LongWord);
begin
  Data[0] := Byte(Value);
  Data[1] := Byte(Value shr 8);
  Data[2] := Byte(Value shr 16);
  Data[3] := Byte(Value shr 24);
end;

function ModelRequest(Context: Pointer; RequestType, Request: Byte; Value, Index: Word; Data: Pointer;
  Length: Word): Boolean;
var
  Bytes_: PByte;
  Entity: Byte;
  Control: Byte;
  Clock: Integer;
  Triplet: Integer;
  Size: Integer;
  Answer: SmallInt;
begin
  Bytes_ := PByte(Data);
  Entity := Index shr 8;
  Control := Value shr 8;
  Result := True;
  Log(Format('%.2x %.2x %.4x %.4x %d', [RequestType, Request, Value, Index, Length]));
  case RequestType of
    $A1:
      begin
        if Request = Audio3HighCapabilityDescriptor then
        begin
          if Model.ClusterLength = 0 then
            Exit(False);
          Size := Length;
          if Size > Model.ClusterLength then
            Size := Model.ClusterLength;
          Move(Model.Cluster[0], Bytes_^, Size);
          Exit;
        end;
        if Entity = Model.SelectorId then
        begin
          Bytes_[0] := Model.SelectorPin;
          Exit;
        end;
        Clock := ClockOf(Entity);
        if Clock >= 0 then
        begin
          if (Control = Audio2ClockSourceValid) and (Request = Audio2Current) then
            Bytes_[0] := Model.Clocks[Clock].Valid
          else if (Control = Audio2ClockSourceSampleRate) and (Request = Audio2Current) then
            Put32(Bytes_, Model.Clocks[Clock].Rate)
          else if (Control = Audio2ClockSourceSampleRate) and (Request = Audio2Range) then
          begin
            if Model.Clocks[Clock].RangeFails then
              Exit(False);
            Bytes_[0] := Model.Clocks[Clock].TripletCount;
            Bytes_[1] := 0;
            for Triplet := 0 to Model.Clocks[Clock].TripletCount - 1 do
              if 2 + 12 * Triplet + 12 <= Length then
              begin
                Put32(Bytes_ + 2 + 12 * Triplet, Model.Clocks[Clock].Triplets[Triplet, 0]);
                Put32(Bytes_ + 6 + 12 * Triplet, Model.Clocks[Clock].Triplets[Triplet, 1]);
                Put32(Bytes_ + 10 + 12 * Triplet, Model.Clocks[Clock].Triplets[Triplet, 2]);
              end;
          end
          else if Control = Audio3PowerDomainControl then
            Bytes_[0] := Model.PowerState[Entity and 15];
          Exit;
        end;
        if Model.PowerDomains and (Control = Audio3PowerDomainControl) and (Entity >= 10) then
        begin
          Bytes_[0] := Model.PowerState[Entity and 15];
          Exit;
        end;
        { Feature units. }
        if Control = FeatureVolume then
        begin
          if Request = Audio2Range then
          begin
            Bytes_[0] := 1;
            Bytes_[1] := 0;
            PSmallInt(Bytes_ + 2)^ := Model.VolumeMinimum;
            PSmallInt(Bytes_ + 4)^ := Model.VolumeMaximum;
            PSmallInt(Bytes_ + 6)^ := Model.VolumeResolution;
            Exit;
          end;
          case Request of
            AudioGetMinimum: Answer := Model.VolumeMinimum;
            AudioGetMaximum: Answer := Model.VolumeMaximum;
            AudioGetResolution: Answer := Model.VolumeResolution;
          else
            Answer := Model.VolumeCurrent;
          end;
          PSmallInt(Bytes_)^ := Answer;
          Exit;
        end;
        Bytes_[0] := 0;
      end;
    $21:
      begin
        if Entity = Model.SelectorId then
        begin
          Model.SelectorPin := Bytes_[0];
          Exit;
        end;
        Clock := ClockOf(Entity);
        if (Clock >= 0) and (Control = Audio2ClockSourceSampleRate) then
        begin
          Model.Clocks[Clock].Rate := PLongWord(Bytes_)^;
          Exit;
        end;
        if Model.PowerDomains and (Control = Audio3PowerDomainControl) and (Entity >= 10) then
        begin
          Model.PowerState[Entity and 15] := Bytes_[0];
          Exit;
        end;
        if Control = FeatureVolume then
        begin
          { Steps finer than 1 dB stick to whole dB (a resolution that
            lies: check_volume_control_res doubles it). }
          if Request = AudioSetResolution then
            Exit(False);
          Model.VolumeCurrent := PSmallInt(Bytes_)^ and not SmallInt($FF);
        end;
      end;
    $22:
      if (Request = AudioSetCurrent) and (Control = Audio2ClockSourceSampleRate) then
        Model.EndpointRate := Bytes_[0] or (LongWord(Bytes_[1]) shl 8) or (LongWord(Bytes_[2]) shl 16);
    $A2:
      begin
        Bytes_[0] := Byte(Model.EndpointRate);
        Bytes_[1] := Byte(Model.EndpointRate shr 8);
        Bytes_[2] := Byte(Model.EndpointRate shr 16);
      end;
  end;
end;

function ModelSetInterface(Context: Pointer; InterfaceNumber, Alternate: Byte): Boolean;
begin
  Model.SetInterfaces := Model.SetInterfaces + Format('%d/%d ', [InterfaceNumber, Alternate]);
  Log(Format('set %d %d', [InterfaceNumber, Alternate]));
  Result := True;
end;

procedure ModelSleep(Context: Pointer; Milliseconds: LongWord);
begin
  Model.Slept := Model.Slept + Milliseconds;
end;

procedure ResetModel;
begin
  Model := Default(TModel);
end;

procedure AddClock(Id: Byte; Rate: LongWord; Valid: Byte);
begin
  Model.Clocks[Model.ClockCount].Id := Id;
  Model.Clocks[Model.ClockCount].Rate := Rate;
  Model.Clocks[Model.ClockCount].Valid := Valid;
  Inc(Model.ClockCount);
end;

procedure AddTriplet(Id: Byte; Minimum, Maximum, Resolution: LongWord);
var
  Clock: Integer;
begin
  Clock := ClockOf(Id);
  Model.Clocks[Clock].Triplets[Model.Clocks[Clock].TripletCount, 0] := Minimum;
  Model.Clocks[Clock].Triplets[Model.Clocks[Clock].TripletCount, 1] := Maximum;
  Model.Clocks[Clock].Triplets[Model.Clocks[Clock].TripletCount, 2] := Resolution;
  Inc(Model.Clocks[Clock].TripletCount);
end;

var
  Audio: TUsbAudioFunction;

function OpenFunction(Speed: LongWord; Id: LongWord; ControlInterface: Byte): Boolean;
begin
  Audio := Default(TUsbAudioFunction);
  Bytes[2] := Byte(ByteCount);
  Bytes[3] := Byte(ByteCount shr 8);
  Audio.Bus.Request := @ModelRequest;
  Audio.Bus.SetInterface := @ModelSetInterface;
  Audio.Bus.Sleep := @ModelSleep;
  Audio.Speed := Speed;
  Audio.Id := Id;
  Audio.QuirkFlags := UsbAudioQuirkFlags(Id, nil, nil);
  Audio.AutoClock := True;
  Result := IndexAudioConfiguration(Audio, @Bytes[0], ByteCount) and ParseAudioFunction(Audio, ControlInterface);
end;

function FindFormat(InterfaceNumber, Alternate: Byte): PUsbAudioFormat;
var
  Index: Integer;
begin
  for Index := 0 to Audio.FormatCount - 1 do
    if (Audio.Formats[Index].InterfaceNumber = InterfaceNumber) and (Audio.Formats[Index].Alternate = Alternate) then
      Exit(@Audio.Formats[Index]);
  Result := nil;
end;

{ --- A UAC2 high speed interface --------------------------------------------------- }

procedure BuildVersion2Interface(Implicit: Boolean);
begin
  StartConfiguration;
  if Implicit then
    Association(0, 3, 0, UsbAudioVersion2)
  else
    Association(0, 3, 0, UsbAudioVersion2);
  Interface_(0, 0, 0, 1, 1, UsbAudioVersion2);
  { Header (bcdADC 2.00, category, wTotalLength filled by nobody: the
    parser does not need it). }
  Add([9, $24, 1, 0, 2, 8, 0, 0, 0]);
  { Clock source 10h: internal programmable, frequency read/write,
    validity read; 11h: external, both read only. }
  Add([8, $24, Audio2ClockSource, $10, 3, $07, 0, 0]);
  Add([8, $24, Audio2ClockSource, $11, 0, $05, 0, 0]);
  { Clock selector 12h over both, read/write. }
  Add([9, $24, Audio2ClockSelector, $12, 2, $10, $11, $03, 0]);
  { USB streaming in -> feature unit 2 (master mute and volume) ->
    speaker. }
  Add([17, $24, AudioInputTerminal, 1, $01, $01, 0, $12, 2, 3, 0, 0, 0, 0, 0, 0, 0]);
  Add([18, $24, AudioFeatureUnit, 2, 1, $0F, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]);
  Add([12, $24, AudioOutputTerminal, 3, $01, $03, 0, 2, $12, 0, 0, 0]);
  { Microphone -> feature unit 5 -> USB streaming out. }
  Add([17, $24, AudioInputTerminal, 4, $01, $02, 0, $12, 1, 0, 0, 0, 0, 0, 0, 0, 0]);
  Add([14, $24, AudioFeatureUnit, 5, 4, $0F, 0, 0, 0, 0, 0, 0, 0, 0]);
  Add([12, $24, AudioOutputTerminal, 6, $01, $01, 0, 5, $12, 0, 0, 0]);
  { Playback interface 1. }
  Interface_(1, 0, 0, 1, 2, UsbAudioVersion2);
  if Implicit then
  begin
    Interface_(1, 1, 1, 1, 2, UsbAudioVersion2);
    Add([16, $24, AudioStreamingGeneral, 1, 0, 1, 1, 0, 0, 0, 2, 3, 0, 0, 0, 0]);
    Add([6, $24, AudioFormatTypeDescriptor, 1, 4, 24]);
    Endpoint($01, $05, 104, 1);
    Add([8, $25, 1, 0, 0, 0, 0, 0]);
    { Capture interface 2 alternate 1: the implicit feedback sender. }
    Interface_(2, 0, 0, 1, 2, UsbAudioVersion2);
    Interface_(2, 1, 1, 1, 2, UsbAudioVersion2);
    Add([16, $24, AudioStreamingGeneral, 6, 0, 1, 1, 0, 0, 0, 2, 3, 0, 0, 0, 0]);
    Add([6, $24, AudioFormatTypeDescriptor, 1, 4, 24]);
    Endpoint($82, $25, 104, 1);
    Add([8, $25, 1, 0, 0, 0, 0, 0]);
    Exit;
  end;
  Interface_(1, 1, 2, 1, 2, UsbAudioVersion2);
  Add([16, $24, AudioStreamingGeneral, 1, 0, 1, 1, 0, 0, 0, 2, 3, 0, 0, 0, 0]);
  Add([6, $24, AudioFormatTypeDescriptor, 1, 2, 16]);
  Endpoint($01, $05, 72, 1);
  Add([8, $25, 1, 0, 0, 0, 0, 0]);
  Endpoint($81, $11, 4, 4);
  Interface_(1, 2, 2, 1, 2, UsbAudioVersion2);
  Add([16, $24, AudioStreamingGeneral, 1, 0, 1, 1, 0, 0, 0, 2, 3, 0, 0, 0, 0]);
  Add([6, $24, AudioFormatTypeDescriptor, 1, 4, 24]);
  Endpoint($01, $05, 104, 1);
  Add([8, $25, 1, 0, 0, 0, 0, 0]);
  Endpoint($81, $11, 4, 4);
  { Capture interface 2: mono 16-bit, asynchronous. }
  Interface_(2, 0, 0, 1, 2, UsbAudioVersion2);
  Interface_(2, 1, 1, 1, 2, UsbAudioVersion2);
  Add([16, $24, AudioStreamingGeneral, 6, 0, 1, 1, 0, 0, 0, 1, 4, 0, 0, 0, 0]);
  Add([6, $24, AudioFormatTypeDescriptor, 1, 2, 16]);
  Endpoint($82, $05, 32, 1);
  Add([8, $25, 1, 0, 0, 0, 0, 0]);
end;

procedure SetUpVersion2Model(SelectorPin: Byte);
begin
  ResetModel;
  AddClock($10, 44100, 1);
  AddTriplet($10, 44100, 44100, 0);
  AddTriplet($10, 48000, 96000, 48000);
  AddClock($11, 48000, 0);
  AddTriplet($11, 48000, 48000, 0);
  Model.SelectorId := $12;
  Model.SelectorPin := SelectorPin;
  Model.VolumeMinimum := -15360;
  Model.VolumeMaximum := 0;
  Model.VolumeResolution := 128;
  Model.VolumeCurrent := -2560;
end;

procedure TestVersion2Interface;
var
  Playback16: PUsbAudioFormat;
  Playback24: PUsbAudioFormat;
  Capture: PUsbAudioFormat;
  Pacing: TUsbAudioPacing;
  Frames: array[0..15] of LongWord;
  Index: Integer;
  Total: LongWord;
  Feedback: array[0..3] of Byte;
  Controls: TUsbAudioPathControls;
begin
  BuildVersion2Interface(False);
  SetUpVersion2Model(1);
  Check(OpenFunction(UsbSpeedHigh, $12345678, 0), 'UAC2: the function parses');
  CheckNumber(Audio.Protocol, UsbAudioVersion2, 'UAC2: the protocol');
  CheckNumber(Audio.StreamCount, 2, 'UAC2: two streaming interfaces from the association');
  CheckNumber(Audio.FormatCount, 3, 'UAC2: three settings');
  Playback16 := FindFormat(1, 1);
  Playback24 := FindFormat(1, 2);
  Capture := FindFormat(2, 1);
  Check((Playback16 <> nil) and (Playback24 <> nil) and (Capture <> nil), 'UAC2: each setting found');
  if (Playback16 = nil) or (Playback24 = nil) or (Capture = nil) then
    Exit;
  CheckNumber(Playback16^.Formats, AudioSampleS16, 'UAC2: 2-byte subslots are S16');
  CheckNumber(Playback24^.Formats, AudioSampleS32, 'UAC2: 4-byte subslots of 24 bits are S32 (as Linux)');
  CheckNumber(Playback24^.SampleBits, 24, 'UAC2: the 24-bit setting''s resolution');
  CheckNumber(Playback16^.Channels, 2, 'UAC2: the playback channels from the AS header');
  CheckNumber(Playback16^.Clock, $12, 'UAC2: the clock from the input terminal');
  CheckNumber(Playback16^.RateCount, 3, 'UAC2: the rates from GET_RANGE (44.1, 48, 96 kHz)');
  CheckNumber(Playback16^.Rates[0], 44100, 'UAC2: first rate');
  CheckNumber(Playback16^.Rates[1], 48000, 'UAC2: second rate (48000 + 48000 steps)');
  CheckNumber(Playback16^.Rates[2], 96000, 'UAC2: third rate');
  CheckNumber(Playback16^.RateMaximum, 96000, 'UAC2: the highest rate');
  CheckNumber(Playback16^.SyncEndpoint, $81, 'UAC2: the explicit feedback endpoint');
  Check(not Playback16^.ImplicitFeedback, 'UAC2: explicit, not implicit');
  CheckNumber(Playback16^.DataInterval, 0, 'UAC2: bInterval 1 at high speed is data interval 0');
  CheckNumber(Playback16^.MaximumPacketBytes, 72, 'UAC2: the payload');
  CheckNumber(Capture^.Channels, 1, 'UAC2: the capture channels');
  Check(Capture^.IsCapture, 'UAC2: capture is IN');
  CheckNumber(Capture^.SyncEndpoint, 0, 'UAC2: asynchronous capture has no sync endpoint');
  CheckNumber(Capture^.ChannelMap[0], 7, 'UAC2: capture channel config 4 is FC (SNDRV_CHMAP_FC)');
  CheckNumber(Playback16^.ChannelMap[0], ChannelFrontLeft, 'UAC2: channel config 3 is FL');
  CheckNumber(Playback16^.ChannelMap[1], ChannelFrontRight, 'UAC2: and FR');
  { The end of parsing: each setting set up with its highest rate. }
  CheckNumber(Model.Clocks[0].Rate, 96000, 'UAC2: the probe set the highest rate (init_sample_rate)');
  Check(Pos('1/0 1/1 ', Model.SetInterfaces) = 1, 'UAC2: alternate 0, then the setting (after the rate)');

  { Rate setting: 48 kHz. }
  Model.LogCount := 0;
  Model.SetInterfaces := '';
  Check(PrepareAudioFormat(Audio, Playback16^, 48000), 'UAC2: prepare at 48 kHz');
  CheckNumber(Model.Clocks[0].Rate, 48000, 'UAC2: the internal clock runs at 48 kHz');
  CheckNumber(Logged('21 01 0100 1000 4'), 1, 'UAC2: one SET_CUR of the sampling frequency on clock 10h');
  Check(Logged('A1 01 0200 1000 1') >= 1, 'UAC2: the clock''s validity read');
  CheckNumber(Model.SelectorPin, 1, 'UAC2: the selector stays on the internal clock');
  Check(LoggedIndex('21 01 0100 1000 4') < LoggedIndex('set 1 1'), 'UAC2: the rate before the setting');
  CheckNumber(Logged('set 1 0'), 1, 'UAC2: alternate 0 first');
  { Same rate again: not set (unless ALWAYS_SET_RATE). }
  Model.LogCount := 0;
  Check(SetAudioSampleRate(Audio, Playback16^, 48000) = 0, 'UAC2: the same rate again');
  CheckNumber(Logged('21 01 0100 1000 4'), 0, 'UAC2: the same rate is not set again');

  { The packets at high speed, 48 kHz, 4-byte stereo frames: 6 a
    microframe, Q16.16 6.0 nominal. }
  Check(SetUpAudioPacing(Pacing, False, 0, 72, False, 48000, 4, True), 'UAC2: pacing at 48 kHz');
  CheckNumber(Pacing.FrequencyNominal, 6 shl 16, 'UAC2: get_usb_high_speed_rate(48000)');
  CheckNumber(Pacing.FrequencyMaximum, 9 shl 16, 'UAC2: freqmax is nominal + 50%');
  CheckNumber(Pacing.CurrentPacketBytes, 36, 'UAC2: the largest packet (9 frames)');
  CheckNumber(Pacing.PacketsPerSecond, 8000, 'UAC2: microframes');
  for Index := 0 to 7 do
    Frames[Index] := NextAudioPacketFrames(Pacing);
  CheckNumber(Frames[0] + Frames[7], 12, 'UAC2: 6 frames a microframe before feedback');
  { Feedback: 16.16 in 4 bytes, the device runs 0.1% fast. }
  Put32(@Feedback[0], ((48048 shl 10) + 62) div 125 shl 0);
  AudioFeedbackArrived(Pacing, @Feedback[0], 4);
  CheckNumber(Pacing.FrequencyShift, 0, 'UAC2: a high speed 16.16 value needs no shift');
  CheckNumber(Pacing.Frequency, ((48048 shl 10) + 62) div 125, 'UAC2: the fed back rate taken');
  Total := 0;
  for Index := 1 to 8000 do
    Total := Total + NextAudioPacketFrames(Pacing);
  { 48048 Hz is 393609/65536 frames a microframe after rounding: 47.97
    frames short of 48048 over 8000 microframes. }
  CheckNumber(Total, 48047, 'UAC2: a second of packets at the fed back rate');
  { A value 10.14-shifted (some devices): the shift found. }
  Pacing.FrequencyShift := UsbAudioShiftUnknown;
  Put32(@Feedback[0], (6 shl 16) shr 2);
  AudioFeedbackArrived(Pacing, @Feedback[0], 4);
  CheckNumber(Pacing.FrequencyShift, 2, 'UAC2: feedback two bits low is shifted up');
  CheckNumber(Pacing.Frequency, 6 shl 16, 'UAC2: and taken');
  { Out of range: dropped, the shift looked for again. }
  Put32(@Feedback[0], ((20 shl 16) shr 2));
  AudioFeedbackArrived(Pacing, @Feedback[0], 4);
  CheckNumber(Pacing.Frequency, 6 shl 16, 'UAC2: an out of range value is dropped');
  CheckNumber(Pacing.FrequencyShift, UsbAudioShiftUnknown, 'UAC2: and the shift forgotten');
  CheckNumber(AudioSyncInterval(False, @Bytes[0] + Audio.Alternates[FindAudioAlternate(Audio, 1, 1)].Endpoints[1].Offset),
    3, 'UAC2: the feedback endpoint''s bInterval 4 is syncinterval 3');

  { The mixer: playback's feature unit 2 with master volume and mute. }
  Model.LogCount := 0;
  Check(FindAudioPathControls(Audio, False, Controls), 'UAC2: playback controls');
  CheckNumber(Controls.Volume.Unit_, 2, 'UAC2: the playback feature unit');
  CheckNumber(Controls.Volume.ChannelMask, 0, 'UAC2: on the master channel');
  Check(Controls.Mute.Present, 'UAC2: with mute');
  CheckNumber(Controls.SourceTerminalType, TerminalUsbStreaming, 'UAC2: the path starts at USB streaming');
  CheckNumber(Controls.Volume.Minimum, -15360, 'UAC2: volume minimum from RANGE');
  CheckNumber(Controls.Volume.Resolution, 256, 'UAC2: the resolution doubled until steps stick');
  CheckNumber(Controls.Volume.DecibelMinimum, -6000, 'UAC2: -60 dB');
  CheckNumber(Logged('A1 02 0200 0200 8'), 3, 'UAC2: RANGE (2 + 3 x 2 bytes) for max, min and res');
  CheckNumber(Model.VolumeCurrent, -2560, 'UAC2: the volume put back after the checks');
  CheckNumber(AudioControlValueFor(Controls.Volume, -1000), -2560, 'UAC2: -10 dB');
  Check(FindAudioPathControls(Audio, True, Controls), 'UAC2: capture controls');
  CheckNumber(Controls.Volume.Unit_, 5, 'UAC2: the capture feature unit');
  CheckNumber(Controls.SourceTerminalType, $0201, 'UAC2: from the microphone');
end;

procedure TestVersion2Autoclock;
var
  Playback: PUsbAudioFormat;
begin
  { The selector on the external source, which is not valid. }
  BuildVersion2Interface(False);
  SetUpVersion2Model(2);
  Check(OpenFunction(UsbSpeedHigh, $12345678, 0), 'autoclock: parses');
  Playback := FindFormat(1, 1);
  if Playback = nil then
    Exit;
  { Linux reads the rates through the current selector pin without
    validating: the external clock's single rate. }
  CheckNumber(Playback^.RateCount, 1, 'autoclock: the rates of the selected (external) clock');
  CheckNumber(Playback^.Rates[0], 48000, 'autoclock: 48 kHz');
  { The probe's rate setting validated and switched to the internal
    clock (find_others). }
  CheckNumber(Model.SelectorPin, 1, 'autoclock: the selector moved to the valid source');
  Model.LogCount := 0;
  Model.SelectorPin := 2;
  CheckNumber(FindAudioClockSource(Audio, Playback^, True), $10, 'autoclock: the valid source found');
  CheckNumber(Logged('21 01 0100 1200 1'), 1, 'autoclock: one selector SET_CUR');
  CheckNumber(Logged('A1 01 0100 1200 1'), 2, 'autoclock: the selector read, and read back');
  Audio.AutoClock := False;
  Model.SelectorPin := 2;
  CheckNumber(FindAudioClockSource(Audio, Playback^, True), -2, 'autoclock off: no valid clock');
  CheckNumber(Model.SelectorPin, 2, 'autoclock off: the selector stays');
  { SKIP_CLOCK_SELECTOR: the selector is not written back. }
  Audio.AutoClock := True;
  Audio.QuirkFlags := UsbAudioQuirkSkipClockSelector;
  Model.SelectorPin := 1;
  Model.LogCount := 0;
  CheckNumber(FindAudioClockSource(Audio, Playback^, False), $10, 'skip selector: the source');
  CheckNumber(Logged('21 01 0100 1200 1'), 0, 'skip selector: not written');
end;

procedure TestRangeFailure;
var
  Playback: PUsbAudioFormat;
begin
  BuildVersion2Interface(False);
  SetUpVersion2Model(1);
  Model.Clocks[0].RangeFails := True;
  Check(OpenFunction(UsbSpeedHigh, $12345678, 0), 'GET_RANGE refused: parses');
  CheckNumber(Audio.FormatCount, 0, 'GET_RANGE refused: every setting on the clock dropped');
  Playback := FindFormat(1, 1);
  Check(Playback = nil, 'GET_RANGE refused: no playback setting');
  { Line6 Helix: 48 kHz alone. }
  SetUpVersion2Model(1);
  Model.Clocks[0].RangeFails := True;
  Check(OpenFunction(UsbSpeedHigh, $0E414241, 0), 'Line6: parses');
  Playback := FindFormat(1, 1);
  Check((Playback <> nil) and (Playback^.RateCount = 1) and (Playback^.Rates[0] = 48000),
    'Line6: a fixed 48 kHz when GET_RANGE fails');
end;

procedure TestImplicitFeedback;
var
  Playback: PUsbAudioFormat;
  Pacing: TUsbAudioPacing;
begin
  BuildVersion2Interface(True);
  SetUpVersion2Model(1);
  Check(OpenFunction(UsbSpeedHigh, $12345678, 0), 'implicit: parses');
  Playback := FindFormat(1, 1);
  Check(Playback <> nil, 'implicit: playback found');
  if Playback = nil then
    Exit;
  Check(Playback^.ImplicitFeedback, 'implicit: the generic UAC2 rule (interface + 1)');
  CheckNumber(Playback^.SyncEndpoint, $82, 'implicit: the capture endpoint feeds back');
  CheckNumber(Playback^.SyncInterface, 2, 'implicit: interface 2');
  CheckNumber(Playback^.SyncAlternate, 1, 'implicit: alternate 1');
  SetUpAudioPacing(Pacing, False, 0, 104, False, 48000, 8, False);
  CheckNumber(ImplicitAudioPacketFrames(Pacing, 7 * 8, 8), 7, 'implicit: the capture packet''s frames');
  CheckNumber(ImplicitAudioPacketFrames(Pacing, 100 * 8, 8), 13, 'implicit: at most the largest packet');
  { SKIP_IMPLICIT_FB turns it off. }
  SetUpVersion2Model(1);
  Bytes[0] := Bytes[0];
  Audio := Default(TUsbAudioFunction);
  Audio.Bus.Request := @ModelRequest;
  Audio.Bus.SetInterface := @ModelSetInterface;
  Audio.Bus.Sleep := @ModelSleep;
  Audio.Speed := UsbSpeedHigh;
  Audio.AutoClock := True;
  Audio.QuirkFlags := UsbAudioQuirkSkipImplicitFeedback;
  Check(IndexAudioConfiguration(Audio, @Bytes[0], ByteCount) and ParseAudioFunction(Audio, 0), 'skip implicit: parses');
  Playback := FindFormat(1, 1);
  Check((Playback <> nil) and not Playback^.ImplicitFeedback, 'skip implicit: no implicit feedback');
end;

{ --- UAC3 ------------------------------------------------------------------------------ }

procedure TestBaddHeadset;
var
  Playback: PUsbAudioFormat;
  Capture: PUsbAudioFormat;
  Controls: TUsbAudioPathControls;
begin
  StartConfiguration;
  Association(0, 3, Audio3BaddHeadset, UsbAudioVersion3);
  Interface_(0, 0, 0, 1, 1, UsbAudioVersion3);
  Add([7, $24, 1, 0, 0, 0, 0]);
  Interface_(1, 0, 0, 1, 2, UsbAudioVersion3);
  Interface_(1, 1, 1, 1, 2, UsbAudioVersion3);
  Endpoint($01, $09, $00C0, 4);
  Interface_(2, 0, 0, 1, 2, UsbAudioVersion3);
  Interface_(2, 1, 1, 1, 2, UsbAudioVersion3);
  Endpoint($82, $05, $0060, 4);
  ResetModel;
  Model.VolumeMinimum := -12800;
  Model.VolumeMaximum := 0;
  Model.VolumeResolution := 256;
  Model.PowerState[10] := Audio3PowerD2;
  Model.PowerDomains := True;
  Check(OpenFunction(UsbSpeedHigh, $12340001, 0), 'BADD: parses');
  CheckNumber(Audio.BaddProfile, Audio3BaddHeadset, 'BADD: the headset profile');
  Playback := FindFormat(1, 1);
  Capture := FindFormat(2, 1);
  Check((Playback <> nil) and (Capture <> nil), 'BADD: both settings');
  if (Playback = nil) or (Capture = nil) then
    Exit;
  CheckNumber(Playback^.Channels, 2, 'BADD: stereo 16 from wMaxPacketSize C0h');
  CheckNumber(Playback^.Formats, AudioSampleS16, 'BADD: S16');
  CheckNumber(Capture^.Channels, 1, 'BADD: mono 16 from 60h');
  CheckNumber(Playback^.RateMinimum, 48000, 'BADD: 48 kHz');
  CheckNumber(Playback^.Clock, Audio3BaddClockSource, 'BADD: clock 9');
  CheckNumber(Playback^.PowerDomain.Id, 10, 'BADD: playback power domain 10');
  CheckNumber(Capture^.PowerDomain.Id, 11, 'BADD: capture power domain 11');
  CheckNumber(SetAudioSampleRate(Audio, Playback^, 44100), -2, 'BADD: only 48 kHz');
  Model.Slept := 0;
  Check(SetAudioPowerDomain(Audio, Playback^.PowerDomain, Audio3PowerD0), 'BADD: power domain to D0');
  CheckNumber(Model.PowerState[10], Audio3PowerD0, 'BADD: in D0');
  CheckNumber(Model.Slept, (6000 * 50 + 999) div 1000, 'BADD: the D2 to D0 recovery (0x1770 x 50 us)');
  Check(FindAudioPathControls(Audio, False, Controls), 'BADD: playback controls');
  CheckNumber(Controls.Volume.Unit_, 2, 'BADD: feature unit 2');
  CheckNumber(Controls.Volume.ChannelMask, 3, 'BADD: stereo volume channels');
  Check(FindAudioPathControls(Audio, True, Controls), 'BADD: capture controls');
  CheckNumber(Controls.Volume.Unit_, 5, 'BADD: feature unit 5');
  CheckNumber(Controls.Volume.ChannelMask, 1, 'BADD: mono');
end;

procedure TestFullVersion3;
var
  Playback: PUsbAudioFormat;
begin
  StartConfiguration;
  Association(0, 2, Audio3BaddFull, UsbAudioVersion3);
  Interface_(0, 0, 0, 1, 1, UsbAudioVersion3);
  Add([10, $24, 1, 0, 0, 0, 0, 0, 0, 0]);
  { Clock source 20h (UAC3: bmControls 32 bits, frequency read/write,
    validity read). }
  Add([12, $24, Audio3ClockSource, $20, 3, $07, 0, 0, 0, 0, 0, 0]);
  { Input terminal 1 (USB streaming), clock 20h; output terminal 3. }
  Add([20, $24, AudioInputTerminal, 1, $01, $01, 0, $20, 0, 0, 0, 0, $01, $10, 0, 0, 0, 0, 0, 0]);
  Add([19, $24, AudioOutputTerminal, 3, $01, $03, 0, 1, $20, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]);
  Interface_(1, 0, 0, 1, 2, UsbAudioVersion3);
  Interface_(1, 1, 1, 1, 2, UsbAudioVersion3);
  { AS header: terminal 1, cluster 1001h, bmFormats PCM, subslot 3,
    24 bits. }
  Add([23, $24, AudioStreamingGeneral, 1, 0, 0, 0, 0, $01, $10, 1, 0, 0, 0, 0, 0, 0, 0, 3, 24, 0, 0, 0]);
  Endpoint($01, $0D, 288, 1);
  Add([10, $25, 1, 0, 0, 0, 0, 0, 0, 0]);
  ResetModel;
  AddClock($20, 48000, 1);
  AddTriplet($20, 48000, 48000, 0);
  { The cluster: header (wLength 23, ID 1001h, 2 channels), then two
    channel information segments (front left, front right) and an end
    segment. }
  Model.ClusterLength := 23;
  Move(PByte(PChar(#23#0#$01#$10#0#0#2 + #6#0#$20#1#$02#0 + #6#0#$20#2#$03#0 + #3#0#$FF))^, Model.Cluster[0], 23);
  Check(OpenFunction(UsbSpeedHigh, $12340002, 0), 'UAC3: parses');
  Playback := FindFormat(1, 1);
  Check(Playback <> nil, 'UAC3: the setting');
  if Playback = nil then
    Exit;
  CheckNumber(Playback^.Channels, 2, 'UAC3: channels from the cluster descriptor');
  CheckNumber(Playback^.Formats, AudioSampleS24In3, 'UAC3: 3-byte subslots');
  CheckNumber(Playback^.ChannelMap[0], ChannelFrontLeft, 'UAC3: FL from the cluster segment');
  CheckNumber(Playback^.ChannelMap[1], ChannelFrontRight, 'UAC3: FR');
  CheckNumber(Playback^.Clock, $20, 'UAC3: the clock');
  Check(AudioFormatHasRate(Playback^, 48000), 'UAC3: 48 kHz from GET_RANGE');
  CheckNumber(Logged('A1 06 1001 0000 6'), 1, 'UAC3: the cluster header asked');
  CheckNumber(Logged('A1 06 1001 0000 23'), 1, 'UAC3: then the whole cluster');
end;

{ --- UAC1 ------------------------------------------------------------------------------- }

procedure TestVersion1;
var
  Playback: PUsbAudioFormat;
  Pacing: TUsbAudioPacing;
  Index: Integer;
  Total: LongWord;
  Count44: Integer;
  Feedback: array[0..2] of Byte;
  Controls: TUsbAudioPathControls;
begin
  StartConfiguration;
  Interface_(0, 0, 0, 1, 1, 0);
  Add([9, $24, 1, 0, 1, 0, 0, 1, 1]);
  Add([12, $24, AudioInputTerminal, 1, $01, $01, 0, 2, 3, 0, 0, 0]);
  Add([10, $24, AudioFeatureUnit, 2, 1, 1, $03, 0, 0, 0]);
  Add([9, $24, AudioOutputTerminal, 3, $01, $03, 0, 2, 0]);
  Interface_(1, 0, 0, 1, 2, 0);
  Interface_(1, 1, 1, 1, 2, 0);
  Add([7, $24, AudioStreamingGeneral, 1, 1, 1, 0]);
  Add([14, $24, AudioFormatTypeDescriptor, 1, 2, 2, 16, 2, $44, $AC, 0, $80, $BB, 0]);
  Add([9, 5, $01, $09, 196, 0, 1, 0, 0]);
  Add([7, $25, 1, 1, 0, 0, 0]);
  ResetModel;
  Model.VolumeMinimum := -12800;
  Model.VolumeMaximum := 0;
  Model.VolumeResolution := 256;
  Check(OpenFunction(UsbSpeedFull, $46F40001, 0), 'UAC1: parses');
  CheckNumber(Audio.Protocol, UsbAudioVersion1, 'UAC1: protocol 0');
  Playback := FindFormat(1, 1);
  Check(Playback <> nil, 'UAC1: the setting');
  if Playback = nil then
    Exit;
  CheckNumber(Playback^.RateCount, 2, 'UAC1: two rates');
  CheckNumber(Playback^.Rates[1], 48000, 'UAC1: 48 kHz');
  CheckNumber(Playback^.Channels, 2, 'UAC1: channels from the format type');
  CheckNumber(Playback^.Attributes, UsbAudioAttributeSampleRate, 'UAC1: the sampling frequency control');
  CheckNumber(Model.EndpointRate, 48000, 'UAC1: the probe set the highest rate on the endpoint');
  Model.LogCount := 0;
  Model.SetInterfaces := '';
  Check(PrepareAudioFormat(Audio, Playback^, 44100), 'UAC1: prepare at 44.1 kHz');
  CheckNumber(Model.EndpointRate, 44100, 'UAC1: the endpoint''s rate');
  Check(LoggedIndex('set 1 1') < LoggedIndex('22 01 0100 0001 3'), 'UAC1: the setting before the rate');
  CheckNumber(Logged('A2 81 0100 0001 3'), 1, 'UAC1: the rate read back');
  { Full speed 44.1 kHz: 44 frames, a 45th every tenth. }
  Check(SetUpAudioPacing(Pacing, True, 0, 196, False, 44100, 4, False), 'UAC1: pacing');
  CheckNumber(Pacing.FrequencyNominal, ((44100 shl 13) + 62) div 125, 'UAC1: get_usb_full_speed_rate');
  CheckNumber(Pacing.PacketSize[0], 44, 'UAC1: 44 frames');
  CheckNumber(Pacing.PacketSize[1], 45, 'UAC1: or 45');
  Total := 0;
  Count44 := 0;
  for Index := 1 to 1000 do
  begin
    if NextAudioPacketFrames(Pacing) = 44 then
      Inc(Count44);
    Total := Total + Pacing.PacketSize[0];
  end;
  CheckNumber(Count44, 900, 'UAC1: 900 packets of 44 a second');
  { Full speed feedback: 10.14 in 3 bytes, shifted up 2. }
  Pacing.HasFeedback := True;
  Total := (44100 shl 14) div 1000;
  Feedback[0] := Byte(Total);
  Feedback[1] := Byte(Total shr 8);
  Feedback[2] := Byte(Total shr 16);
  AudioFeedbackArrived(Pacing, @Feedback[0], 3);
  CheckNumber(Pacing.FrequencyShift, 2, 'UAC1: a 10.14 value shifted 2 up');
  CheckNumber(AudioSyncInterval(True, PByte(PChar(#9#5#$81#$11#3#0#1#5#0))), 5, 'UAC1: bRefresh 5');
  Check(FindAudioPathControls(Audio, False, Controls), 'UAC1: controls');
  CheckNumber(Controls.Volume.Unit_, 2, 'UAC1: feature unit 2');
  CheckNumber(Controls.Volume.DecibelMinimum, -5000, 'UAC1: -50 dB');
  CheckNumber(Logged('A1 84 0200 0200 2'), 2, 'UAC1: GET_RES before and after trying SET_RES');
end;

{ --- Endpoints ---------------------------------------------------------------------------- }

procedure TestEndpoints;
var
  Pacing: TUsbAudioPacing;
  UrbPackets: LongWord;
  UrbCount: LongWord;
begin
  { wMaxPacketSize below 1.5 x nominal caps the rate: 48 kHz stereo
    S32, 2 transactions of 52 bytes cannot hold 9 frames of 8. }
  Check(SetUpAudioPacing(Pacing, False, 0, 56, False, 48000, 8, True), 'cap: pacing');
  CheckNumber(Pacing.CurrentPacketBytes, 56, 'cap: maxsize capped at wMaxPacketSize');
  CheckNumber(Pacing.FrequencyMaximum, 7 shl 16, 'cap: freqmax from the frames that fit');
  { Data interval 3 (bInterval 4 at high speed): 1 ms packets. }
  Check(SetUpAudioPacing(Pacing, False, 3, 400, False, 48000, 4, False), 'interval: pacing');
  CheckNumber(Pacing.PacketsPerSecond, 1000, 'interval: 8000 >> 3');
  CheckNumber(NextAudioPacketFrames(Pacing), 48, 'interval: 48 frames a packet');
  { Fill max. }
  Check(SetUpAudioPacing(Pacing, True, 0, 200, True, 48000, 4, False), 'fill max: pacing');
  CheckNumber(NextAudioPacketFrames(Pacing), 50, 'fill max: always the largest');
  { Too small an endpoint for the rate. }
  Check(not SetUpAudioPacing(Pacing, True, 0, 40, False, 48000, 4, False), 'too small: refused');
  { URB sizing: high speed playback, 6 frames x 4 bytes, period 1024
    frames: 48 packets an URB at most, 18 ms queued. }
  SetUpAudioPacing(Pacing, False, 0, 72, False, 48000, 4, False);
  AudioUrbShape(Pacing, False, False, 0, 4096, 16, UrbPackets, UrbCount);
  CheckNumber(UrbPackets, 43, 'URB: packets per URB (171 a period in 4 URBs)');
  CheckNumber(UrbCount, 3, 'URB: 18 ms of URBs');
  AudioUrbShape(Pacing, True, False, 0, 4096, 16, UrbPackets, UrbCount);
  CheckNumber(UrbPackets, 8, 'URB: capture at most 1 ms an URB');
  CheckNumber(UrbCount, UsbAudioMaximumUrbs, 'URB: capture keeps 12');
  Check(AudioTenorFeedback($06448038, 4), 'Tenor quirk: TEAC UD-H01');
  Check(not AudioTenorFeedback($06448038, 3), 'Tenor quirk: only 4-byte feedback');
end;

{ --- Quirks ----------------------------------------------------------------------------- }

procedure TestQuirks;
begin
  CheckNumber(UsbAudioQuirkCount, 202, 'quirks: the table''s entries as Linux 7.3.7''s');
  Check((UsbAudioQuirkFlags($07FD0004, nil, nil) and UsbAudioQuirkGenericImplicitFeedback) = 0,
    'quirks: MOTU MicroBook has no generic implicit flag');
  CheckNumber(UsbAudioControlDelay(UsbAudioQuirkControlDelay), 20, 'quirks: CTL_MSG_DELAY 20 ms');
  CheckNumber(UsbAudioControlDelay(UsbAudioQuirkControlDelay1Ms), 1, 'quirks: 1 ms');
  CheckNumber(UsbAudioControlDelay(UsbAudioQuirkControlDelay5Ms), 5, 'quirks: 5 ms');
  Check(UsbAudioSkipsAlternate($194F010C, 1, 1), 'quirks: Studio 1810c skips alternate 1');
  Check(not UsbAudioSkipsAlternate($194F010C, 1, 2), 'quirks: and keeps 2');
end;

begin
  TestVersion2Interface;
  TestVersion2Autoclock;
  TestRangeFailure;
  TestImplicitFeedback;
  TestBaddHeadset;
  TestFullVersion3;
  TestVersion1;
  TestEndpoints;
  TestQuirks;
  if Failures > 0 then
  begin
    WriteLn('usb-audio-test: ', Failures, ' of ', Checks, ' checks failed');
    Halt(1);
  end;
  WriteLn('usb-audio-test: ', Checks, ' checks passed');
end.
