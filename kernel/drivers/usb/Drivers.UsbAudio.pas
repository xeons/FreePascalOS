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
  USB audio devices (audio class 1, 2 and 3, as Linux's snd-usb-audio):
  sound output and input.
  The driver is offered the audio control interface (Drivers.UsbInterfaces).
  Drivers.UsbAudioFunction reads the function as Linux does (its
  streaming interfaces, their settings' formats, rates, clocks and sync
  endpoints, the quirks of Drivers.UsbAudioQuirks); the driver claims
  the streaming interfaces and chooses a playback and a capture setting
  each (ours, not Linux's choice, which is the program's: 48 kHz first,
  then two channels, then 16 bits before 24, 32 and float). An output
  (Io.AudioOutput) and an input (Io.AudioInput, a headset's rank) are
  registered for them; the path's feature unit (Drivers.UsbAudioMixer)
  gives the volume and the gain.
  Starting a stream prepares its setting as Linux's
  snd_usb_endpoint_prepare (Drivers.UsbAudioFunction.PrepareAudioFormat:
  the setting, the pitch, the rate through the clock tree), powers a
  UAC3 power domain up and opens the endpoints:
  - playback's data endpoint takes packets the driver fills from the
    output's ring (16-bit stereo at 48 kHz), converted to the setting's
    channels and sample format (and its rate, through Io.AudioResampler,
    for a device without 48 kHz), each the frames
    Drivers.UsbAudioEndpoints paces: the nominal rate, the rate an
    explicit feedback endpoint (opened beside it) reports, or with
    implicit feedback the frames of the capture packets it follows;
  - capture's data endpoint fills packet buffers that are converted into
    the input's ring as they arrive.
  The packets queued and how often they interrupt come from Linux's URB
  sizing (data_ep_set_params). Stopping closes the endpoints and puts
  the interface back on its zero-bandwidth setting.
}
unit Drivers.UsbAudio;

{$mode objfpc}
{$pointermath on}

interface

{ Offers the driver to the USB core (before the controllers start). }
procedure RegisterUsbAudioDriver;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Memory.KernelHeap,
  Kernel.Mutex,
  Kernel.Scheduler,
  Io.Dma,
  Io.AudioOutput,
  Io.AudioInput,
  Io.AudioVolume,
  Io.AudioResampler,
  Drivers.UsbCore,
  Drivers.UsbIsochronous,
  Drivers.UsbDescriptors,
  Drivers.UsbInterfaces,
  Drivers.UsbAudioQuirks,
  Drivers.UsbAudioFunction,
  Drivers.UsbAudioEndpoints,
  Drivers.UsbAudioMixer,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.UsbMatching,
  Drivers.UsbTopology,
  Debug.Output;

const
  RequestSetInterface = 11;
  StandardToInterface = $01;
  RingBytes = AudioPeriodCount * AudioPeriodBytes;
  PacketPageBytes = 4096;
  MaximumPacketPages = 32;
  { Linux's SYNC_URBS of one packet each. }
  FeedbackPackets = UsbAudioSyncUrbs;
  ImplicitQueueSize = 256;
  { The output's ring and the input's: 16-bit stereo. }
  RingFrameBytes = 4;

type
  PRingSample = ^SmallInt;
  TAudioStream = record
    Present: Boolean;
    IsCapture: Boolean;
    Format: PUsbAudioFormat;
    Rate: LongWord;
    SampleFormat: LongWord;
    SampleBytes: Byte;
    Channels: Byte;
    FrameBytes: LongWord;
    LeftChannel: Integer;
    RightChannel: Integer;
    Pacing: TUsbAudioPacing;
    Limit: Integer;
    InterruptEvery: Integer;
    { The packets' buffers: slots of SlotBytes, none across a page. }
    SlotBytes: LongWord;
    SlotsPerPage: LongWord;
    SlotCount: LongWord;
    Pages: array[0..MaximumPacketPages - 1] of TDmaBuffer;
    PageCount: Integer;
    NextSlot: LongWord;
    { The endpoint is open and streaming; Wanted: its own user (the
      output or the input) started it. }
    Running: Boolean;
    Wanted: Boolean;
    Generation: LongWord;
    { Where in the ring (bytes), and the bytes played or captured. }
    RingOffset: LongWord;
    Counted: QWord;
    Resampling: Boolean;
    Resampler: TAudioResampler;
    Controls: TUsbAudioPathControls;
    HasControls: Boolean;
    { Explicit feedback. }
    FeedbackOpen: Boolean;
    FeedbackAddress: Byte;
    FeedbackPage: TDmaBuffer;
    FeedbackSlotBytes: LongWord;
    FeedbackNext: LongWord;
    { Implicit feedback: the capture packets' frames for playback. }
    Implicit: Boolean;
    ImplicitFrames: array[0..ImplicitQueueSize - 1] of Word;
    ImplicitHead: LongWord;
    ImplicitTail: LongWord;
    ImplicitSenderFrameBytes: LongWord;
  end;
  PAudioStream = ^TAudioStream;

  PUsbAudio = ^TUsbAudio;
  TUsbAudio = record
    Device: PUsbDevice;
    Audio: TUsbAudioFunction;
    Playback: TAudioStream;
    Capture: TAudioStream;
    Output: PAudioOutput;
    Input: PAudioInput;
    { Keeps the starts apart from the probe's assignment of Output and
      Input (a waiting stream may be started before the registration
      returned) and from each other (playback with implicit feedback
      runs the capture endpoint). }
    StartLock: TMutex;
    PlaybackPending: Boolean;
    CapturePending: Boolean;
  end;

{ --- The bus ---------------------------------------------------------------------- }

function BusRequest(Context: Pointer; RequestType, Request: Byte; Value, Index: Word; Data: Pointer;
  Length: Word): Boolean;
begin
  Result := UsbControlTransfer(PUsbAudio(Context)^.Device, RequestType, Request, Value, Index, Data, Length);
end;

function BusSetInterface(Context: Pointer; InterfaceNumber, Alternate: Byte): Boolean;
begin
  Result := UsbControlTransfer(PUsbAudio(Context)^.Device, StandardToInterface, RequestSetInterface, Alternate,
    InterfaceNumber, nil, 0);
end;

procedure BusSleep(Context: Pointer; Milliseconds: LongWord);
begin
  SleepMilliseconds(Milliseconds);
end;

{ --- Samples ---------------------------------------------------------------------- }

{ 32-bit float samples in integers alone (packets are converted at
  dispatch level, where the FPU is not the driver's): Sample / 32768 as
  an IEEE 754 single, and back. }
function FloatBitsOf(Sample: LongInt): LongWord;
var
  Magnitude: LongWord;
  Top: Integer;
begin
  if Sample = 0 then
    Exit(0);
  Result := 0;
  if Sample < 0 then
  begin
    Result := $80000000;
    Magnitude := LongWord(-Sample);
  end
  else
    Magnitude := LongWord(Sample);
  Top := 15;
  while (Magnitude shr Top) = 0 do
    Dec(Top);
  Result := Result or (LongWord(127 + Top - 15) shl 23) or ((Magnitude shl (23 - Top)) and $7FFFFF);
end;

function SampleOfFloatBits(Bits: LongWord): LongInt;
var
  Exponent: Integer;
begin
  Exponent := Integer((Bits shr 23) and $FF) - 127 + 15;
  if Exponent < 0 then
    Exit(0);
  if Exponent >= 15 then
    Result := 32767
  else
    Result := LongInt(($800000 or (Bits and $7FFFFF)) shr (23 - Exponent));
  if (Bits and $80000000) <> 0 then
    Result := -Result;
end;

function ReadSample(Data: PByte; SampleFormat: LongWord): LongInt;
begin
  case SampleFormat of
    AudioSampleS8: Result := LongInt(ShortInt(Data[0])) shl 8;
    AudioSampleU8: Result := (LongInt(Data[0]) - 128) shl 8;
    AudioSampleS16BigEndian: Result := SmallInt(Word(Data[1]) or (Word(Data[0]) shl 8));
    AudioSampleS24In3: Result := SmallInt(Word(Data[1]) or (Word(Data[2]) shl 8));
    AudioSampleS24In3BigEndian: Result := SmallInt(Word(Data[1]) or (Word(Data[0]) shl 8));
    AudioSampleS32: Result := SmallInt(Word(Data[2]) or (Word(Data[3]) shl 8));
    AudioSampleFloat: Result := SampleOfFloatBits(ReadLittle32(Data));
  else
    Result := SmallInt(Word(Data[0]) or (Word(Data[1]) shl 8));
  end;
end;

procedure WriteSample(Data: PByte; SampleFormat: LongWord; Sample: LongInt);
var
  Bits: LongWord;
begin
  if Sample > 32767 then
    Sample := 32767
  else if Sample < -32768 then
    Sample := -32768;
  case SampleFormat of
    AudioSampleS8: Data[0] := Byte(Sample shr 8);
    AudioSampleU8: Data[0] := Byte((Sample shr 8) + 128);
    AudioSampleS16BigEndian:
      begin
        Data[0] := Byte(Sample shr 8);
        Data[1] := Byte(Sample);
      end;
    AudioSampleS24In3:
      begin
        Data[0] := 0;
        Data[1] := Byte(Sample);
        Data[2] := Byte(Sample shr 8);
      end;
    AudioSampleS24In3BigEndian:
      begin
        Data[0] := Byte(Sample shr 8);
        Data[1] := Byte(Sample);
        Data[2] := 0;
      end;
    AudioSampleS32:
      begin
        Data[0] := 0;
        Data[1] := 0;
        Data[2] := Byte(Sample);
        Data[3] := Byte(Sample shr 8);
      end;
    AudioSampleFloat:
      begin
        Bits := FloatBitsOf(Sample);
        Data[0] := Byte(Bits);
        Data[1] := Byte(Bits shr 8);
        Data[2] := Byte(Bits shr 16);
        Data[3] := Byte(Bits shr 24);
      end;
  else
    begin
      Data[0] := Byte(Sample);
      Data[1] := Byte(Sample shr 8);
    end;
  end;
end;

{ A device frame from the ring's Left and Right. }
procedure WriteDeviceFrame(const Stream: TAudioStream; Data: PByte; Left, Right: LongInt);
var
  Channel: Integer;
begin
  ZeroMemory(Data, Stream.FrameBytes);
  if Stream.SampleFormat = AudioSampleU8 then
    for Channel := 0 to Stream.Channels - 1 do
      Data[Channel] := $80;
  if Stream.Channels = 1 then
  begin
    WriteSample(Data, Stream.SampleFormat, (Left + Right) div 2);
    Exit;
  end;
  if Stream.LeftChannel >= 0 then
    WriteSample(Data + Stream.LeftChannel * Stream.SampleBytes, Stream.SampleFormat, Left);
  if Stream.RightChannel >= 0 then
    WriteSample(Data + Stream.RightChannel * Stream.SampleBytes, Stream.SampleFormat, Right);
end;

procedure ReadDeviceFrame(const Stream: TAudioStream; Data: PByte; out Left, Right: LongInt);
begin
  if Stream.Channels = 1 then
  begin
    Left := ReadSample(Data, Stream.SampleFormat);
    Right := Left;
    Exit;
  end;
  Left := 0;
  Right := 0;
  if Stream.LeftChannel >= 0 then
    Left := ReadSample(Data + Stream.LeftChannel * Stream.SampleBytes, Stream.SampleFormat);
  if Stream.RightChannel >= 0 then
    Right := ReadSample(Data + Stream.RightChannel * Stream.SampleBytes, Stream.SampleFormat)
  else
    Right := Left;
end;

function SlotAddress(const Stream: TAudioStream; Slot: LongWord; out Physical, DeviceAddress: QWord): PByte;
var
  Page: LongWord;
  Offset: LongWord;
begin
  Page := Slot div Stream.SlotsPerPage;
  Offset := (Slot mod Stream.SlotsPerPage) * Stream.SlotBytes;
  Physical := Stream.Pages[Page].Physical + Offset;
  DeviceAddress := Stream.Pages[Page].DeviceAddress + Offset;
  Result := Stream.Pages[Page].Address + Offset;
end;

function PacketTag(const Stream: TAudioStream; Slot, Frames: LongWord): QWord;
begin
  Result := (QWord(Stream.Generation) shl 32) or (QWord(Slot and $FFFF) shl 16) or (Frames and $FFFF);
end;

{ --- Playback packets ---------------------------------------------------------------- }

procedure TakeRingFrame(Audio: PUsbAudio; out Left, Right: LongInt);
var
  Stream: PAudioStream;
  Sample: PRingSample;
begin
  Stream := @Audio^.Playback;
  Sample := PRingSample(Audio^.Output^.Periods[Stream^.RingOffset div AudioPeriodBytes] +
    Stream^.RingOffset mod AudioPeriodBytes);
  Left := Sample[0];
  Right := Sample[1];
  Stream^.RingOffset := (Stream^.RingOffset + RingFrameBytes) mod RingBytes;
end;

function PlaybackFrames(Stream: PAudioStream): LongWord;
begin
  if Stream^.Implicit and (Stream^.ImplicitHead <> Stream^.ImplicitTail) then
  begin
    Result := Stream^.ImplicitFrames[Stream^.ImplicitTail mod ImplicitQueueSize];
    Inc(Stream^.ImplicitTail);
    if Result > 0 then
      Exit;
  end;
  Result := NextAudioPacketFrames(Stream^.Pacing);
end;

function NextPlaybackPacket(Context: Pointer; out Packet: TIsochronousPacket): Boolean;
var
  Audio: PUsbAudio;
  Stream: PAudioStream;
  Frames: LongWord;
  Consumed: LongWord;
  Frame: LongWord;
  Data: PByte;
  Physical: QWord;
  DeviceAddress: QWord;
  Left: LongInt;
  Right: LongInt;
begin
  Audio := PUsbAudio(Context);
  Stream := @Audio^.Playback;
  ZeroMemory(@Packet, SizeOf(Packet));
  Frames := PlaybackFrames(Stream);
  if Frames * Stream^.FrameBytes > Stream^.SlotBytes then
    Frames := Stream^.SlotBytes div Stream^.FrameBytes;
  Data := SlotAddress(Stream^, Stream^.NextSlot, Physical, DeviceAddress);
  Consumed := 0;
  for Frame := 1 to Frames do
  begin
    if Stream^.Resampling then
    begin
      while ResamplerWantsFrame(Stream^.Resampler) do
      begin
        TakeRingFrame(Audio, Left, Right);
        ResamplerPutFrame(Stream^.Resampler, Left, Right, True);
        Inc(Consumed);
      end;
      ResamplerTakeFrame(Stream^.Resampler, Left, Right);
    end
    else
    begin
      TakeRingFrame(Audio, Left, Right);
      Inc(Consumed);
    end;
    WriteDeviceFrame(Stream^, Data, Left, Right);
    Data := Data + Stream^.FrameBytes;
  end;
  Packet.PieceCount := 1;
  Packet.Physical[0] := Physical;
  Packet.DeviceAddress[0] := DeviceAddress;
  Packet.Length[0] := Frames * Stream^.FrameBytes;
  Packet.Tag := PacketTag(Stream^, Stream^.NextSlot, Consumed);
  Stream^.NextSlot := (Stream^.NextSlot + 1) mod Stream^.SlotCount;
  Result := True;
end;

procedure PlaybackPacketDone(Context: Pointer; Tag: QWord; Status: TIsochronousPacketStatus; Length: LongWord);
var
  Audio: PUsbAudio;
  Stream: PAudioStream;
  PeriodBefore: QWord;
begin
  Audio := PUsbAudio(Context);
  Stream := @Audio^.Playback;
  { Packets of an earlier start do not count. A missed or failed one
    went by all the same: the ring moves on. }
  if (LongWord(Tag shr 32) <> Stream^.Generation) or (Status = IsochronousPacketStopped) or
     (Audio^.Output = nil) then
    Exit;
  PeriodBefore := Stream^.Counted div AudioPeriodBytes;
  Stream^.Counted := Stream^.Counted + (Tag and $FFFF) * RingFrameBytes;
  if Stream^.Counted div AudioPeriodBytes <> PeriodBefore then
    AudioPeriodsElapsed(Audio^.Output);
end;

{ --- Feedback packets ------------------------------------------------------------------ }

function NextFeedbackPacket(Context: Pointer; out Packet: TIsochronousPacket): Boolean;
var
  Stream: PAudioStream;
begin
  Stream := @PUsbAudio(Context)^.Playback;
  ZeroMemory(@Packet, SizeOf(Packet));
  Packet.PieceCount := 1;
  Packet.Physical[0] := Stream^.FeedbackPage.Physical + Stream^.FeedbackNext * Stream^.FeedbackSlotBytes;
  Packet.DeviceAddress[0] := Stream^.FeedbackPage.DeviceAddress + Stream^.FeedbackNext * Stream^.FeedbackSlotBytes;
  Packet.Length[0] := Stream^.FeedbackSlotBytes;
  Packet.Tag := (QWord(Stream^.Generation) shl 32) or Stream^.FeedbackNext;
  Stream^.FeedbackNext := (Stream^.FeedbackNext + 1) mod FeedbackPackets;
  Result := True;
end;

procedure FeedbackPacketDone(Context: Pointer; Tag: QWord; Status: TIsochronousPacketStatus; Length: LongWord);
var
  Stream: PAudioStream;
begin
  Stream := @PUsbAudio(Context)^.Playback;
  if (LongWord(Tag shr 32) <> Stream^.Generation) or (Status <> IsochronousPacketDone) then
    Exit;
  AudioFeedbackArrived(Stream^.Pacing, Stream^.FeedbackPage.Address + (Tag and $FFFF) * Stream^.FeedbackSlotBytes,
    Length);
end;

{ --- Capture packets ------------------------------------------------------------------- }

function NextCapturePacket(Context: Pointer; out Packet: TIsochronousPacket): Boolean;
var
  Stream: PAudioStream;
  Physical: QWord;
  DeviceAddress: QWord;
begin
  Stream := @PUsbAudio(Context)^.Capture;
  ZeroMemory(@Packet, SizeOf(Packet));
  SlotAddress(Stream^, Stream^.NextSlot, Physical, DeviceAddress);
  Packet.PieceCount := 1;
  Packet.Physical[0] := Physical;
  Packet.DeviceAddress[0] := DeviceAddress;
  Packet.Length[0] := Stream^.SlotBytes;
  Packet.Tag := PacketTag(Stream^, Stream^.NextSlot, 0);
  Stream^.NextSlot := (Stream^.NextSlot + 1) mod Stream^.SlotCount;
  Result := True;
end;

procedure PutRingFrame(Audio: PUsbAudio; Left, Right: LongInt);
var
  Stream: PAudioStream;
  Sample: PRingSample;
  PeriodBefore: QWord;
begin
  Stream := @Audio^.Capture;
  if Left > 32767 then
    Left := 32767
  else if Left < -32768 then
    Left := -32768;
  if Right > 32767 then
    Right := 32767
  else if Right < -32768 then
    Right := -32768;
  Sample := PRingSample(Audio^.Input^.Periods[Stream^.RingOffset div AudioPeriodBytes] +
    Stream^.RingOffset mod AudioPeriodBytes);
  Sample[0] := Left;
  Sample[1] := Right;
  Stream^.RingOffset := (Stream^.RingOffset + RingFrameBytes) mod RingBytes;
  PeriodBefore := Stream^.Counted div AudioPeriodBytes;
  Stream^.Counted := Stream^.Counted + RingFrameBytes;
  if Stream^.Counted div AudioPeriodBytes <> PeriodBefore then
    AudioInputPeriodsElapsed(Audio^.Input);
end;

procedure CapturePacketDone(Context: Pointer; Tag: QWord; Status: TIsochronousPacketStatus; Length: LongWord);
var
  Audio: PUsbAudio;
  Stream: PAudioStream;
  Playback: PAudioStream;
  Frames: LongWord;
  Frame: LongWord;
  Data: PByte;
  Physical: QWord;
  DeviceAddress: QWord;
  Left: LongInt;
  Right: LongInt;
begin
  Audio := PUsbAudio(Context);
  Stream := @Audio^.Capture;
  if (LongWord(Tag shr 32) <> Stream^.Generation) or (Status = IsochronousPacketStopped) then
    Exit;
  if Status <> IsochronousPacketDone then
    Length := 0;
  Frames := Length div Stream^.FrameBytes;
  { Implicit feedback: playback sends what came in. }
  Playback := @Audio^.Playback;
  if Playback^.Implicit and Playback^.Running and
     ((Frames > 0) or ((Audio^.Audio.QuirkFlags and UsbAudioQuirkSilenceOnEmptyFeedback) <> 0)) and
     (Playback^.ImplicitHead - Playback^.ImplicitTail < ImplicitQueueSize) then
  begin
    Playback^.ImplicitFrames[Playback^.ImplicitHead mod ImplicitQueueSize] :=
      ImplicitAudioPacketFrames(Playback^.Pacing, Length, Stream^.FrameBytes);
    Inc(Playback^.ImplicitHead);
  end;
  if not Stream^.Wanted or (Audio^.Input = nil) or (Frames = 0) then
    Exit;
  Data := SlotAddress(Stream^, LongWord(Tag shr 16) and $FFFF, Physical, DeviceAddress);
  for Frame := 1 to Frames do
  begin
    ReadDeviceFrame(Stream^, Data, Left, Right);
    Data := Data + Stream^.FrameBytes;
    if Stream^.Resampling then
    begin
      ResamplerPutFrame(Stream^.Resampler, Left, Right, True);
      while not ResamplerWantsFrame(Stream^.Resampler) do
      begin
        ResamplerTakeFrame(Stream^.Resampler, Left, Right);
        PutRingFrame(Audio, Left, Right);
      end;
    end
    else
      PutRingFrame(Audio, Left, Right);
  end;
end;

{ --- Choosing a setting ------------------------------------------------------------------ }

function SampleFormatOf(Formats: LongWord): LongWord;
const
  Preferred: array[0..8] of LongWord = (AudioSampleS16, AudioSampleS24In3, AudioSampleS32, AudioSampleFloat,
    AudioSampleS16BigEndian, AudioSampleS24In3BigEndian, AudioSampleS8, AudioSampleU8, 0);
var
  Index: Integer;
begin
  Result := 0;
  for Index := 0 to High(Preferred) - 1 do
    if (Formats and Preferred[Index]) <> 0 then
      Exit(Preferred[Index]);
end;

function SampleScore(SampleFormat: LongWord): Integer;
begin
  case SampleFormat of
    AudioSampleS16: Result := 40;
    AudioSampleS24In3: Result := 30;
    AudioSampleS32: Result := 20;
    AudioSampleFloat: Result := 10;
    0: Result := -1;
  else
    Result := 5;
  end;
end;

function BytesOf(SampleFormat: LongWord; Format: PUsbAudioFormat): Byte;
begin
  case SampleFormat of
    AudioSampleS8, AudioSampleU8: Result := 1;
    AudioSampleS16, AudioSampleS16BigEndian: Result := 2;
    AudioSampleS24In3, AudioSampleS24In3BigEndian: Result := 3;
  else
    Result := 4;
  end;
  if (Format^.SampleBytes > 0) and (Format^.SampleBytes <> Result) and (SampleFormat <> AudioSampleFloat) then
    Result := 0;
end;

{ The rate a format plays at: 48 kHz if it can, else the nearest. }
function RateFor(Format: PUsbAudioFormat): LongWord;
var
  Index: Integer;
  Distance: LongWord;
  Best: LongWord;
begin
  if AudioFormatHasRate(Format^, AudioOutputRate) then
    Exit(AudioOutputRate);
  if Format^.RateCount = 0 then
  begin
    if Format^.RateMinimum > AudioOutputRate then
      Exit(Format^.RateMinimum);
    Exit(Format^.RateMaximum);
  end;
  Result := 0;
  Best := High(LongWord);
  for Index := 0 to Format^.RateCount - 1 do
  begin
    if Format^.Rates[Index] > AudioOutputRate then
      Distance := Format^.Rates[Index] - AudioOutputRate
    else
      Distance := AudioOutputRate - Format^.Rates[Index];
    if Distance < Best then
    begin
      Best := Distance;
      Result := Format^.Rates[Index];
    end;
  end;
end;

function ChannelOf(Format: PUsbAudioFormat; Position: Byte; Fallback: Integer): Integer;
var
  Index: Integer;
begin
  if Format^.HasChannelMap then
    for Index := 0 to Format^.Channels - 1 do
      if (Index < MaximumChannelMap) and (Format^.ChannelMap[Index] = Position) then
        Exit(Index);
  if Fallback < Format^.Channels then
    Result := Fallback
  else
    Result := -1;
end;

function SetUpStream(Audio: PUsbAudio; var Stream: TAudioStream; Format: PUsbAudioFormat): Boolean;
var
  Speed: LongWord;
  UrbPackets: LongWord;
  UrbCount: LongWord;
  SyncInterval: Byte;
  SyncDescriptor: PByte;
begin
  Result := False;
  Stream.Format := Format;
  Stream.IsCapture := Format^.IsCapture;
  Stream.SampleFormat := SampleFormatOf(Format^.Formats);
  Stream.SampleBytes := BytesOf(Stream.SampleFormat, Format);
  Stream.Channels := Format^.Channels;
  if (Stream.SampleBytes = 0) or (Stream.Channels = 0) then
    Exit;
  Stream.FrameBytes := LongWord(Stream.SampleBytes) * Stream.Channels;
  Stream.Rate := RateFor(Format);
  if Stream.Rate = 0 then
    Exit;
  Stream.LeftChannel := ChannelOf(Format, ChannelFrontLeft, 0);
  Stream.RightChannel := ChannelOf(Format, ChannelFrontRight, 1);
  Speed := Audio^.Device^.Speed;
  Stream.Implicit := not Stream.IsCapture and Format^.ImplicitFeedback;
  if not SetUpAudioPacing(Stream.Pacing, (Speed <> UsbSpeedHigh) and not UsbSpeedIsSuper(Speed),
    Format^.DataInterval, Format^.MaximumPacketBytes,
    (Format^.Attributes and UsbAudioAttributeFillMaximum) <> 0, Stream.Rate, Stream.FrameBytes,
    not Stream.IsCapture and (Format^.SyncEndpoint <> 0) and not Format^.ImplicitFeedback) then
    Exit;
  SyncInterval := 0;
  if Stream.Pacing.HasFeedback then
  begin
    SyncDescriptor := Audio^.Audio.Configuration +
      Audio^.Audio.Alternates[Format^.AlternateIndex].Endpoints[Format^.SyncEndpointIndex].Offset;
    SyncInterval := AudioSyncInterval(Stream.Pacing.IsFullSpeed, SyncDescriptor);
    Stream.FeedbackAddress := Format^.SyncEndpoint;
    Stream.FeedbackSlotBytes := (ReadLittle16(SyncDescriptor + 4) and $7FF + 63) and not LongWord(63);
    Stream.Pacing.TenorQuirk := AudioTenorFeedback(Audio^.Audio.Id, ReadLittle16(SyncDescriptor + 4) and $7FF);
  end;
  AudioUrbShape(Stream.Pacing, Stream.IsCapture, Stream.Implicit, SyncInterval,
    AudioPeriodFrames * Stream.FrameBytes, AudioPeriodCount, UrbPackets, UrbCount);
  Stream.InterruptEvery := UrbPackets;
  Stream.Limit := UrbPackets * UrbCount;
  if Stream.Limit > MaximumIsochronousPackets then
    Stream.Limit := MaximumIsochronousPackets;
  if Stream.Limit < 2 * Stream.InterruptEvery then
    Stream.Limit := 2 * Stream.InterruptEvery;
  Stream.SlotBytes := (Stream.Pacing.CurrentPacketBytes + 63) and not LongWord(63);
  if (Stream.SlotBytes = 0) or (Stream.SlotBytes > PacketPageBytes) then
    Exit;
  Stream.SlotsPerPage := PacketPageBytes div Stream.SlotBytes;
  Stream.SlotCount := Stream.Limit + 1;
  if (Stream.SlotCount + Stream.SlotsPerPage - 1) div Stream.SlotsPerPage > MaximumPacketPages then
    Exit;
  Stream.Present := True;
  Result := True;
end;

{ The direction's best setting: 48 kHz, then two channels, then the
  sample format. }
procedure ChooseStream(Audio: PUsbAudio; IsCapture: Boolean; var Stream: TAudioStream);
var
  Index: Integer;
  Format: PUsbAudioFormat;
  Score: Integer;
  Best: Integer;
  BestScore: Integer;
begin
  Best := -1;
  BestScore := -1;
  for Index := 0 to Audio^.Audio.FormatCount - 1 do
  begin
    Format := @Audio^.Audio.Formats[Index];
    if Format^.IsCapture <> IsCapture then
      Continue;
    Score := SampleScore(SampleFormatOf(Format^.Formats));
    if Score < 0 then
      Continue;
    if AudioFormatHasRate(Format^, AudioOutputRate) then
      Score := Score + 1000;
    case Format^.Channels of
      2: Score := Score + 300;
      1: Score := Score + 100;
    else
      Score := Score + 200;
    end;
    if Score <= BestScore then
      Continue;
    { Tried in Stream itself (the record is large for a stack). }
    ZeroMemory(@Stream, SizeOf(Stream));
    if not SetUpStream(Audio, Stream, Format) then
      Continue;
    Best := Index;
    BestScore := Score;
  end;
  ZeroMemory(@Stream, SizeOf(Stream));
  if Best >= 0 then
    SetUpStream(Audio, Stream, @Audio^.Audio.Formats[Best]);
end;

{ --- Starting and stopping ------------------------------------------------------------- }

procedure FreeStreamPages(var Stream: TAudioStream);
var
  Index: Integer;
begin
  for Index := 0 to Stream.PageCount - 1 do
    FreeDmaBuffer(Stream.Pages[Index]);
  Stream.PageCount := 0;
  if Stream.FeedbackPage.Address <> nil then
    FreeDmaBuffer(Stream.FeedbackPage);
  ZeroMemory(@Stream.FeedbackPage, SizeOf(Stream.FeedbackPage));
end;

function AllocateStreamPages(Audio: PUsbAudio; var Stream: TAudioStream): Boolean;
var
  Needed: LongWord;
  Index: LongWord;
begin
  Result := True;
  if Stream.PageCount > 0 then
    Exit;
  Needed := (Stream.SlotCount + Stream.SlotsPerPage - 1) div Stream.SlotsPerPage;
  for Index := 1 to Needed do
  begin
    if not AllocateDmaBuffer(UsbDeviceDma(Audio^.Device)^, PacketPageBytes, DmaShared, Stream.Pages[Index - 1]) then
    begin
      FreeStreamPages(Stream);
      Exit(False);
    end;
    Stream.PageCount := Integer(Index);
  end;
  if Stream.Pacing.HasFeedback then
    if not AllocateDmaBuffer(UsbDeviceDma(Audio^.Device)^, PacketPageBytes, DmaShared, Stream.FeedbackPage) then
    begin
      FreeStreamPages(Stream);
      Exit(False);
    end;
end;

procedure ReportStream(Audio: PUsbAudio; const Stream: TAudioStream; What: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('audio');
  DebugWrite('USB audio on ');
  WriteUsbDeviceLocation(Audio^.Device);
  if Stream.IsCapture then
    DebugWrite(', capture: ')
  else
    DebugWrite(', playback: ');
  DebugWriteLine(What);
  DebugEndMessage;
end;

{ The stream's setting chosen and its endpoints opened and started.
  Under StartLock. }
function OpenStream(Audio: PUsbAudio; var Stream: TAudioStream): Boolean;
var
  Format: PUsbAudioFormat;
  Routines: TIsochronousRoutines;
  Feedback: TIsochronousRoutines;
  SyncDescriptor: PByte;
  Opened: Boolean;
begin
  Result := Stream.Running;
  if Result or not Stream.Present then
    Exit;
  Format := Stream.Format;
  if not AllocateStreamPages(Audio, Stream) then
  begin
    ReportStream(Audio, Stream, 'no memory for packets');
    Exit;
  end;
  SetAudioPowerDomain(Audio^.Audio, Format^.PowerDomain, Audio3PowerD0);
  if not PrepareAudioFormat(Audio^.Audio, Format^, Stream.Rate) then
    ReportStream(Audio, Stream, 'the device refused part of the setting''s set-up');
  Inc(Stream.Generation);
  Stream.NextSlot := 0;
  Stream.RingOffset := 0;
  Stream.Counted := 0;
  Stream.ImplicitHead := 0;
  Stream.ImplicitTail := 0;
  Stream.FeedbackNext := 0;
  Stream.Pacing.Frequency := Stream.Pacing.FrequencyNominal;
  Stream.Pacing.FrequencyShift := UsbAudioShiftUnknown;
  Stream.Pacing.Phase := 0;
  Stream.Pacing.SampleAccumulator := 0;
  Stream.Resampling := Stream.Rate <> AudioOutputRate;
  if Stream.Resampling then
    if Stream.IsCapture then
      ResetResampler(Stream.Resampler, Stream.Rate, AudioOutputRate)
    else
      ResetResampler(Stream.Resampler, AudioOutputRate, Stream.Rate);
  if Stream.IsCapture then
  begin
    Routines.NextPacket := @NextCapturePacket;
    Routines.PacketDone := @CapturePacketDone;
    Opened := UsbOpenIsochronousIn(Audio^.Device, Format^.Endpoint, Format^.RawMaximumPacket, Format^.Interval,
      Stream.Limit, Stream.InterruptEvery, Routines, Audio);
  end
  else
  begin
    Routines.NextPacket := @NextPlaybackPacket;
    Routines.PacketDone := @PlaybackPacketDone;
    Opened := UsbOpenIsochronousOut(Audio^.Device, Format^.Endpoint, Format^.RawMaximumPacket, Format^.Interval,
      Routines, Audio, Stream.Limit, Stream.InterruptEvery);
  end;
  if not Opened then
  begin
    ReportStream(Audio, Stream, 'the controller would not open the endpoint (bandwidth?)');
    Exit;
  end;
  Stream.FeedbackOpen := False;
  if Stream.Pacing.HasFeedback then
  begin
    SyncDescriptor := Audio^.Audio.Configuration +
      Audio^.Audio.Alternates[Format^.AlternateIndex].Endpoints[Format^.SyncEndpointIndex].Offset;
    Feedback.NextPacket := @NextFeedbackPacket;
    Feedback.PacketDone := @FeedbackPacketDone;
    Stream.FeedbackOpen := UsbOpenIsochronousIn(Audio^.Device, Stream.FeedbackAddress, ReadLittle16(SyncDescriptor + 4),
      SyncDescriptor[6], FeedbackPackets, 1, Feedback, Audio);
    if not Stream.FeedbackOpen then
    begin
      { Paced at the nominal rate instead. }
      ReportStream(Audio, Stream, 'the feedback endpoint would not open: nominal rate');
      Stream.Pacing.HasFeedback := False;
    end;
  end;
  Stream.Running := True;
  UsbStartIsochronousEndpoint(Audio^.Device, Format^.Endpoint);
  if Stream.FeedbackOpen then
    UsbStartIsochronousEndpoint(Audio^.Device, Stream.FeedbackAddress);
  Result := True;
end;

procedure CloseStream(Audio: PUsbAudio; var Stream: TAudioStream);
begin
  if not Stream.Running then
    Exit;
  Stream.Running := False;
  UsbStopIsochronousEndpoint(Audio^.Device, Stream.Format^.Endpoint);
  if Stream.FeedbackOpen then
    UsbStopIsochronousEndpoint(Audio^.Device, Stream.FeedbackAddress);
  UsbCloseIsochronousEndpoint(Audio^.Device, Stream.Format^.Endpoint);
  if Stream.FeedbackOpen then
    UsbCloseIsochronousEndpoint(Audio^.Device, Stream.FeedbackAddress);
  Stream.FeedbackOpen := False;
  Stream.Pacing.HasFeedback := Stream.FeedbackAddress <> 0;
  if (Audio^.Audio.QuirkFlags and UsbAudioQuirkInterfaceSkipClose) = 0 then
    SetAudioInterface(Audio^.Audio, Stream.Format^.InterfaceNumber, 0);
  SetAudioPowerDomain(Audio^.Audio, Stream.Format^.PowerDomain, Audio3PowerD1);
end;

{ Implicit feedback: whether the capture stream is playback's sender. }
function CaptureIsSender(Audio: PUsbAudio): Boolean;
begin
  Result := Audio^.Playback.Implicit and Audio^.Capture.Present and
    (Audio^.Capture.Format^.Endpoint = Audio^.Playback.Format^.SyncEndpoint) and
    (Audio^.Capture.Format^.InterfaceNumber = Audio^.Playback.Format^.SyncInterface);
end;

procedure StartPlaybackStream(Audio: PUsbAudio);
begin
  Audio^.Playback.Wanted := True;
  if CaptureIsSender(Audio) then
    OpenStream(Audio, Audio^.Capture);
  OpenStream(Audio, Audio^.Playback);
end;

procedure StopPlaybackStream(Audio: PUsbAudio);
begin
  Audio^.Playback.Wanted := False;
  CloseStream(Audio, Audio^.Playback);
  if CaptureIsSender(Audio) and not Audio^.Capture.Wanted then
    CloseStream(Audio, Audio^.Capture);
end;

procedure StartCaptureStream(Audio: PUsbAudio);
begin
  Audio^.Capture.Wanted := True;
  if Audio^.Capture.Running then
  begin
    { Running for playback's feedback: from the ring's start. }
    Audio^.Capture.RingOffset := 0;
    Audio^.Capture.Counted := 0;
    Exit;
  end;
  OpenStream(Audio, Audio^.Capture);
end;

procedure StopCaptureStream(Audio: PUsbAudio);
begin
  Audio^.Capture.Wanted := False;
  if CaptureIsSender(Audio) and Audio^.Playback.Running then
    Exit;
  CloseStream(Audio, Audio^.Capture);
end;

{ --- The framework's routines ------------------------------------------------------------ }

procedure StartPlaying(Context: Pointer);
var
  Audio: PUsbAudio;
begin
  Audio := PUsbAudio(Context);
  AcquireMutex(Audio^.StartLock);
  if Audio^.Output = nil then
    Audio^.PlaybackPending := True
  else
    StartPlaybackStream(Audio);
  ReleaseMutex(Audio^.StartLock);
end;

procedure StopPlaying(Context: Pointer);
var
  Audio: PUsbAudio;
begin
  Audio := PUsbAudio(Context);
  AcquireMutex(Audio^.StartLock);
  Audio^.PlaybackPending := False;
  StopPlaybackStream(Audio);
  ReleaseMutex(Audio^.StartLock);
end;

function PlayingPosition(Context: Pointer): LongWord;
begin
  Result := LongWord(PUsbAudio(Context)^.Playback.Counted mod RingBytes);
end;

procedure SetControls(Audio: PUsbAudio; var Stream: TAudioStream; Percent: LongWord; Linear: Boolean);
var
  Volume: ^TUsbAudioControl;
  Value: LongInt;
begin
  Volume := @Stream.Controls.Volume;
  if Volume^.Present then
  begin
    if Linear or (Volume^.DecibelMinimum = Volume^.DecibelMaximum) then
      Value := Volume^.Minimum + Int64(Volume^.Maximum - Volume^.Minimum) * Percent div 100
    else
      Value := AudioControlValueFor(Volume^, VolumeMillibels(Percent));
    if Percent = 0 then
      Value := Volume^.Minimum;
    SetAudioControl(Audio^.Audio, Volume^, Value);
  end;
  if Stream.Controls.Mute.Present then
    SetAudioControl(Audio^.Audio, Stream.Controls.Mute, Ord(Percent = 0));
end;

procedure SetVolume(Context: Pointer; Percent: LongWord);
var
  Audio: PUsbAudio;
begin
  Audio := PUsbAudio(Context);
  SetControls(Audio, Audio^.Playback, Percent,
    (Audio^.Audio.QuirkFlags and UsbAudioQuirkMixerPlaybackLinearVolume) <> 0);
end;

procedure StartCapturing(Context: Pointer);
var
  Audio: PUsbAudio;
begin
  Audio := PUsbAudio(Context);
  AcquireMutex(Audio^.StartLock);
  if Audio^.Input = nil then
    Audio^.CapturePending := True
  else
    StartCaptureStream(Audio);
  ReleaseMutex(Audio^.StartLock);
end;

procedure StopCapturing(Context: Pointer);
var
  Audio: PUsbAudio;
begin
  Audio := PUsbAudio(Context);
  AcquireMutex(Audio^.StartLock);
  Audio^.CapturePending := False;
  StopCaptureStream(Audio);
  ReleaseMutex(Audio^.StartLock);
end;

function CapturingPosition(Context: Pointer): LongWord;
begin
  Result := LongWord(PUsbAudio(Context)^.Capture.Counted mod RingBytes);
end;

procedure SetGain(Context: Pointer; Percent: LongWord);
var
  Audio: PUsbAudio;
begin
  Audio := PUsbAudio(Context);
  { The gain over the control's range, as a slider over ALSA's. }
  SetControls(Audio, Audio^.Capture, Percent, True);
end;

{ --- Taking a device --------------------------------------------------------------------- }

{ After waking from suspend to RAM the device is on its first settings:
  a running stream's set up again. }
procedure ResumeAudioDevice(Device: PUsbDevice; Context: Pointer);
var
  Audio: PUsbAudio;
begin
  Audio := PUsbAudio(Context);
  AcquireMutex(Audio^.StartLock);
  if Audio^.Capture.Running then
    PrepareAudioFormat(Audio^.Audio, Audio^.Capture.Format^, Audio^.Capture.Rate);
  if Audio^.Playback.Running then
    PrepareAudioFormat(Audio^.Audio, Audio^.Playback.Format^, Audio^.Playback.Rate);
  ReleaseMutex(Audio^.StartLock);
end;

procedure UnregisterStreams(Audio: PUsbAudio);
var
  Output: PAudioOutput;
  Input: PAudioInput;
begin
  AcquireMutex(Audio^.StartLock);
  Output := Audio^.Output;
  Input := Audio^.Input;
  ReleaseMutex(Audio^.StartLock);
  if Output <> nil then
    UnregisterAudioOutput(Output);
  if Input <> nil then
    DetachAudioInput(Input);
  AcquireMutex(Audio^.StartLock);
  Audio^.Output := nil;
  Audio^.Input := nil;
  CloseStream(Audio, Audio^.Playback);
  CloseStream(Audio, Audio^.Capture);
  ReleaseMutex(Audio^.StartLock);
end;

procedure FreeUsbAudioRecord(Audio: PUsbAudio);
begin
  FreeStreamPages(Audio^.Playback);
  FreeStreamPages(Audio^.Capture);
  FreeKernelMemory(Audio);
end;

{ Unplugged: the output and input go (their routines are not called
  after), then the record. }
procedure RemoveUsbAudio(Device: PUsbDevice; Context: Pointer);
begin
  UnregisterStreams(PUsbAudio(Context));
  FreeUsbAudioRecord(PUsbAudio(Context));
end;

procedure ReadQuirkFlags(Audio: PUsbAudio);
var
  Manufacturer: array[0..127] of Char;
  Product: array[0..127] of Char;
  HasManufacturer: Boolean;
  HasProduct: Boolean;
  Descriptor: PByte;
begin
  Descriptor := @Audio^.Device^.DeviceDescriptor[0];
  Audio^.Audio.Id := UsbAudioId(ReadLittle16(Descriptor + 8), ReadLittle16(Descriptor + 10));
  HasManufacturer := (Descriptor[14] <> 0) and UsbString(Audio^.Device, Descriptor[14], @Manufacturer[0],
    SizeOf(Manufacturer));
  HasProduct := (Descriptor[15] <> 0) and UsbString(Audio^.Device, Descriptor[15], @Product[0], SizeOf(Product));
  if not HasManufacturer then
    Manufacturer[0] := #0;
  if not HasProduct then
    Product[0] := #0;
  Audio^.Audio.QuirkFlags := UsbAudioQuirkFlags(Audio^.Audio.Id, @Manufacturer[0], @Product[0]);
end;

{ The streaming interfaces of the chosen settings claimed; a setting
  on one that cannot be claimed is dropped. }
procedure ClaimStreams(Audio: PUsbAudio);
begin
  if Audio^.Playback.Present then
    if not UsbClaimInterface(Audio^.Device, Audio^.Playback.Format^.InterfaceNumber) then
      Audio^.Playback.Present := False;
  if Audio^.Capture.Present then
    if (not Audio^.Playback.Present or
        (Audio^.Capture.Format^.InterfaceNumber <> Audio^.Playback.Format^.InterfaceNumber)) and
       not UsbClaimInterface(Audio^.Device, Audio^.Capture.Format^.InterfaceNumber) then
      Audio^.Capture.Present := False;
  { Implicit feedback from a sender that is not the capture stream (a
    vendor interface): paced at the nominal rate. }
  if Audio^.Playback.Present and Audio^.Playback.Implicit and not CaptureIsSender(Audio) then
    Audio^.Playback.Implicit := False;
end;

procedure ReportDevice(Audio: PUsbAudio);
  procedure WriteStream(const Stream: TAudioStream; Name: PChar);
  begin
    if not Stream.Present then
      Exit;
    DebugWrite(Name);
    DebugWriteDecimal(Stream.Channels);
    DebugWrite('ch ');
    DebugWriteDecimal(Stream.SampleBytes * 8);
    DebugWrite('-bit ');
    DebugWriteDecimal(Stream.Rate);
    DebugWrite(' Hz on endpoint ');
    DebugWriteHex(Stream.Format^.Endpoint, 2);
    if Stream.Pacing.HasFeedback then
      DebugWrite(' (explicit feedback)')
    else if Stream.Implicit then
      DebugWrite(' (implicit feedback)');
  end;
begin
  DebugBeginMessage;
  DebugWriteTag('audio');
  DebugWrite('USB audio class ');
  case Audio^.Audio.Protocol of
    UsbAudioVersion2: DebugWrite('2');
    UsbAudioVersion3: DebugWrite('3');
  else
    DebugWrite('1');
  end;
  DebugWrite(' on ');
  WriteUsbDeviceLocation(Audio^.Device);
  WriteStream(Audio^.Playback, ', playback ');
  WriteStream(Audio^.Capture, ', capture ');
  DebugWriteLine('');
  DebugEndMessage;
end;

function ProbeUsbAudio(Device: PUsbDevice; UsbInterface: PUsbInterfaceInfo): Boolean;
var
  Audio: PUsbAudio;
  Routines: TAudioDriverRoutines;
  InputRoutines: TAudioInputRoutines;
  Output: PAudioOutput;
  Input: PAudioInput;
begin
  Result := False;
  if (UsbInterface^.InterfaceClass <> UsbClassAudio) or (UsbInterface^.Subclass <> UsbSubclassAudioControl) then
    Exit;
  Audio := PUsbAudio(AllocateZeroedKernelMemory(SizeOf(TUsbAudio)));
  if Audio = nil then
    Exit;
  Audio^.Device := Device;
  InitializeMutex(Audio^.StartLock);
  Audio^.Audio.Bus.Context := Audio;
  Audio^.Audio.Bus.Request := @BusRequest;
  Audio^.Audio.Bus.SetInterface := @BusSetInterface;
  Audio^.Audio.Bus.Sleep := @BusSleep;
  Audio^.Audio.Speed := Device^.Speed;
  Audio^.Audio.AutoClock := True;
  ReadQuirkFlags(Audio);
  if not IndexAudioConfiguration(Audio^.Audio, Device^.Configuration, Device^.ConfigurationLength) or
     not ParseAudioFunction(Audio^.Audio, UsbInterface^.Number) then
  begin
    FreeKernelMemory(Audio);
    Exit;
  end;
  ChooseStream(Audio, False, Audio^.Playback);
  ChooseStream(Audio, True, Audio^.Capture);
  ClaimStreams(Audio);
  if not Audio^.Playback.Present and not Audio^.Capture.Present then
  begin
    FreeKernelMemory(Audio);
    Exit;
  end;
  Audio^.Playback.HasControls := Audio^.Playback.Present and
    FindAudioPathControls(Audio^.Audio, False, Audio^.Playback.Controls);
  Audio^.Capture.HasControls := Audio^.Capture.Present and
    FindAudioPathControls(Audio^.Audio, True, Audio^.Capture.Controls);
  UsbAddResumeHandler(Device, @ResumeAudioDevice, Audio);
  UsbAddRemovalHandler(Device, @RemoveUsbAudio, Audio);
  UsbSetInterfaceContext(Device, Audio);
  ReportDevice(Audio);

  if Audio^.Playback.Present then
  begin
    Routines.Start := @StartPlaying;
    Routines.Stop := @StopPlaying;
    Routines.Position := @PlayingPosition;
    if Audio^.Playback.HasControls then
      Routines.SetVolume := @SetVolume
    else
      Routines.SetVolume := nil;
    Routines.Kind := AudioOutputKindUsb;
    Routines.PeriodWritten := nil;
    { The driver copies from the ring: ordinary pages. }
    Output := RegisterAudioOutput(Routines, Audio, nil);
    AcquireMutex(Audio^.StartLock);
    Audio^.Output := Output;
    if (Output <> nil) and Audio^.PlaybackPending then
      StartPlaybackStream(Audio);
    Audio^.PlaybackPending := False;
    ReleaseMutex(Audio^.StartLock);
  end;
  if Audio^.Capture.Present then
  begin
    InputRoutines.Start := @StartCapturing;
    InputRoutines.Stop := @StopCapturing;
    InputRoutines.Position := @CapturingPosition;
    InputRoutines.SetGain := @SetGain;
    Input := RegisterAudioInput(InputRoutines, Audio, AudioInputRankHeadset, nil);
    AcquireMutex(Audio^.StartLock);
    Audio^.Input := Input;
    if (Input <> nil) and Audio^.CapturePending then
      StartCaptureStream(Audio);
    Audio^.CapturePending := False;
    ReleaseMutex(Audio^.StartLock);
  end;
  Result := True;
end;

{ The driver stops (docs/architecture/stop-and-start.md), as HD Audio's
  does: its streaming endpoints were closed (Drivers.UsbInterfaces), the
  output goes (its streams move to the default; the next output takes
  its place, /dev/audioN again) and the input is detached. }
function StopUsbAudio(Device: PUsbDevice; UsbInterface: PUsbInterfaceInfo; Context: Pointer;
  Reason: TDeviceStopReason): Boolean;
begin
  UnregisterStreams(PUsbAudio(Context));
  Result := True;
end;

procedure FreeUsbAudio(Device: PUsbDevice; Context: Pointer);
begin
  FreeUsbAudioRecord(PUsbAudio(Context));
end;

var
  AudioMatches: array[0..1] of TDeviceMatch;
  AudioDriver: TDriverDescription;

{ snd-usb-audio's generic entry: an audio control interface (its
  streaming interfaces are claimed with it). }
procedure RegisterUsbAudioDriver;
begin
  AudioMatches[0] := UsbInterfaceClassMatch(UsbClassAudio, UsbSubclassAudioControl, MatchAny, nil);
  AudioMatches[1] := EndOfMatches;
  RegisterUsbInterfaceDriver(AudioDriver, 'audio', @AudioMatches[0], @ProbeUsbAudio);
  SetUsbInterfaceDriverStop(AudioDriver, @StopUsbAudio, @FreeUsbAudio);
end;

end.
