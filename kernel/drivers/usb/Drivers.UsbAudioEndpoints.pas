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
  A USB audio stream's packets, as Linux 7.3.7's sound/usb/endpoint.c
  paces them:
  - the nominal rate in frames a packet, Q16.16 (get_usb_full_speed_rate
    for 1 ms frames, get_usb_high_speed_rate for 125 us microframes), the
    packets a second and the two packet sizes the remainder alternates
    between (snd_usb_endpoint_set_params);
  - the largest packet: the nominal rate plus half, rounded up to whole
    frames over the data interval, unless wMaxPacketSize (with its extra
    transactions) is smaller, which then caps the rate too; a fill-max
    endpoint always sends its largest (data_ep_set_params);
  - the next packet's frames: the remainder accumulated
    (next_packet_size) without a sync endpoint, the fed-back rate's
    phase (synced_next_packet_size) with one, or the frames of the
    capture packet it follows with implicit feedback;
  - the feedback itself (snd_usb_handle_sync_urb): 3 bytes (10.14 at
    full speed) or 4 (16.16 at high speed and above), its format found
    the first time by shifting it until it is near the nominal rate
    (+50% / -25%), the Tenor 8802 chips' +/- 1.0 jumps corrected, a
    value outside -12.5%..max dropped and the shift found again;
  - the sync endpoint's refresh interval (endpoint_set_syncinterval);
  - how many packets go in flight and how often they interrupt, from
    data_ep_set_params' URB sizing (capture and implicit feedback: at
    most 1 ms; playback: the period over URBs of MAX_PACKS(_HS),
    MAX_URBS 12 and MAX_QUEUE 18 ms).

  Plain Pascal: the host test (tools/UsbAudioTest) runs it.
}
unit Drivers.UsbAudioEndpoints;

{$mode objfpc}
{$pointermath on}

interface

const
  { card.h }
  UsbAudioMaximumPacks = 6;
  UsbAudioMaximumPacksHighSpeed = UsbAudioMaximumPacks * 8;
  UsbAudioMaximumUrbs = 12;
  UsbAudioSyncUrbs = 4;
  UsbAudioMaximumQueueMilliseconds = 18;
  { Linux's INT_MIN: the feedback format not known yet. }
  UsbAudioShiftUnknown = Low(LongInt);

type
  TUsbAudioPacing = record
    IsFullSpeed: Boolean;
    DataInterval: Byte;
    Rate: LongWord;
    FrameBytes: LongWord;
    { wMaxPacketSize's payload (maxpacksize) and what a packet holds at
      most (curpacksize), in bytes and frames. }
    MaximumPacketBytes: LongWord;
    CurrentPacketBytes: LongWord;
    MaximumFrames: LongWord;
    FillMaximum: Boolean;
    { Q16.16 frames a packet: nominal, largest, fed back. }
    FrequencyNominal: LongWord;
    FrequencyMaximum: LongWord;
    Frequency: LongWord;
    FrequencyShift: LongInt;
    Phase: LongWord;
    PacketsPerSecond: LongWord;
    SampleRemainder: LongWord;
    SampleAccumulator: LongWord;
    PacketSize: array[0..1] of LongWord;
    { An explicit feedback endpoint paces it (sync_source). }
    HasFeedback: Boolean;
    TenorQuirk: Boolean;
  end;

{ snd_usb_endpoint_set_params with data_ep_set_params' sizes. False if
  wMaxPacketSize is too small for the rate (as Linux's -EINVAL). }
function SetUpAudioPacing(out Pacing: TUsbAudioPacing; IsFullSpeed: Boolean; DataInterval: Byte;
  MaximumPacketBytes: LongWord; FillMaximum: Boolean; Rate, FrameBytes: LongWord; HasFeedback: Boolean): Boolean;
{ The next packet's frames (snd_usb_endpoint_next_packet_size, no limit). }
function NextAudioPacketFrames(var Pacing: TUsbAudioPacing): LongWord;
{ An implicit feedback packet's frames: the capture packet's (Length
  bytes of SenderFrameBytes frames), at most the endpoint's largest. }
function ImplicitAudioPacketFrames(const Pacing: TUsbAudioPacing; Length, SenderFrameBytes: LongWord): LongWord;
{ A feedback packet of Length bytes arrived. }
procedure AudioFeedbackArrived(var Pacing: TUsbAudioPacing; Data: PByte; Length: LongWord);
{ endpoint_set_syncinterval: the sync endpoint's interval exponent
  (bRefresh when the descriptor has it and it is 1..9). }
function AudioSyncInterval(IsFullSpeed: Boolean; Descriptor: PByte): Byte;
{ snd_usb_add_endpoint's Tenor quirk: the TEAC UD-H01 and T+A Dac8
  with 4-byte feedback. }
function AudioTenorFeedback(Id: LongWord; SyncMaximumPacket: Word): Boolean;
{ data_ep_set_params' URB sizing: the packets of one URB (it interrupts
  at its end) and how many URBs are kept queued, for a stream whose
  period is PeriodBytes (BufferPeriods periods in its ring). }
procedure AudioUrbShape(const Pacing: TUsbAudioPacing; IsCapture, ImplicitFeedback: Boolean;
  SyncInterval: Byte; PeriodBytes, BufferPeriods: LongWord; out UrbPackets, UrbCount: LongWord);

implementation

uses
  Runtime.Memory;

function FullSpeedRate(Rate: LongWord): LongWord;
begin
  Result := ((Rate shl 13) + 62) div 125;
end;

function HighSpeedRate(Rate: LongWord): LongWord;
begin
  Result := ((Rate shl 10) + 62) div 125;
end;

function SetUpAudioPacing(out Pacing: TUsbAudioPacing; IsFullSpeed: Boolean; DataInterval: Byte;
  MaximumPacketBytes: LongWord; FillMaximum: Boolean; Rate, FrameBytes: LongWord; HasFeedback: Boolean): Boolean;
var
  MaximumSize: LongWord;
begin
  ZeroMemory(@Pacing, SizeOf(Pacing));
  Pacing.IsFullSpeed := IsFullSpeed;
  Pacing.DataInterval := DataInterval;
  Pacing.Rate := Rate;
  Pacing.FrameBytes := FrameBytes;
  Pacing.MaximumPacketBytes := MaximumPacketBytes;
  Pacing.FillMaximum := FillMaximum;
  Pacing.HasFeedback := HasFeedback;
  if (FrameBytes = 0) or (Rate = 0) then
    Exit(False);
  if IsFullSpeed then
  begin
    Pacing.FrequencyNominal := FullSpeedRate(Rate);
    Pacing.PacketsPerSecond := 1000 shr DataInterval;
  end
  else
  begin
    Pacing.FrequencyNominal := HighSpeedRate(Rate);
    Pacing.PacketsPerSecond := 8000 shr DataInterval;
  end;
  Pacing.SampleRemainder := Rate mod Pacing.PacketsPerSecond;
  Pacing.PacketSize[0] := Rate div Pacing.PacketsPerSecond;
  Pacing.PacketSize[1] := (Rate + (Pacing.PacketsPerSecond - 1)) div Pacing.PacketsPerSecond;
  { Linux compares the frames with the bytes here. }
  if Pacing.PacketSize[1] > MaximumPacketBytes then
    Exit(False);
  Pacing.Frequency := Pacing.FrequencyNominal;
  Pacing.FrequencyShift := UsbAudioShiftUnknown;
  Pacing.Phase := 0;

  Pacing.FrequencyMaximum := Pacing.FrequencyNominal + (Pacing.FrequencyNominal shr 1);
  MaximumSize := (((Pacing.FrequencyMaximum shl DataInterval) + $FFFF) shr 16) * FrameBytes;
  if (MaximumPacketBytes <> 0) and (MaximumPacketBytes < MaximumSize) then
  begin
    MaximumSize := MaximumPacketBytes;
    Pacing.FrequencyMaximum := (MaximumSize div FrameBytes) shl (16 - DataInterval);
  end;
  if FillMaximum then
    Pacing.CurrentPacketBytes := MaximumPacketBytes
  else
    Pacing.CurrentPacketBytes := MaximumSize;

  Pacing.MaximumFrames := MaximumPacketBytes div FrameBytes;
  if Pacing.PacketSize[0] > Pacing.MaximumFrames then
    Pacing.PacketSize[0] := Pacing.MaximumFrames;
  if Pacing.PacketSize[1] > Pacing.MaximumFrames then
    Pacing.PacketSize[1] := Pacing.MaximumFrames;
  Result := True;
end;

function NextAudioPacketFrames(var Pacing: TUsbAudioPacing): LongWord;
var
  Phase: LongWord;
  Accumulator: LongWord;
begin
  if Pacing.FillMaximum then
    Exit(Pacing.MaximumFrames);
  if Pacing.HasFeedback then
  begin
    Phase := (Pacing.Phase and $FFFF) + (Pacing.Frequency shl Pacing.DataInterval);
    Result := Phase shr 16;
    if Result > Pacing.MaximumFrames then
      Result := Pacing.MaximumFrames;
    Pacing.Phase := Phase;
    Exit;
  end;
  Accumulator := Pacing.SampleAccumulator + Pacing.SampleRemainder;
  if Accumulator >= Pacing.PacketsPerSecond then
  begin
    Accumulator := Accumulator - Pacing.PacketsPerSecond;
    Result := Pacing.PacketSize[1];
  end
  else
    Result := Pacing.PacketSize[0];
  Pacing.SampleAccumulator := Accumulator;
end;

function ImplicitAudioPacketFrames(const Pacing: TUsbAudioPacing; Length, SenderFrameBytes: LongWord): LongWord;
begin
  if SenderFrameBytes = 0 then
    Exit(0);
  Result := Length div SenderFrameBytes;
  if Result > Pacing.MaximumFrames then
    Result := Pacing.MaximumFrames;
end;

procedure AudioFeedbackArrived(var Pacing: TUsbAudioPacing; Data: PByte; Length: LongWord);
var
  Value: LongWord;
  Shift: LongInt;
begin
  if Length < 3 then
    Exit;
  Value := Data[0] or (LongWord(Data[1]) shl 8) or (LongWord(Data[2]) shl 16);
  if Length >= 4 then
    Value := (Value or (LongWord(Data[3]) shl 24)) and $0FFFFFFF;
  if Value = 0 then
    Exit;
  if Pacing.TenorQuirk then
  begin
    { Tenor 8802: jumps of +/- 1.0 now and then. }
    if Value < Pacing.FrequencyNominal - $8000 then
      Value := Value + $F000
    else if Value > Pacing.FrequencyNominal + $8000 then
      Value := Value - $F000;
  end
  else if Pacing.FrequencyShift = UsbAudioShiftUnknown then
  begin
    Shift := 0;
    while Value < Pacing.FrequencyNominal - Pacing.FrequencyNominal div 4 do
    begin
      Value := Value shl 1;
      Inc(Shift);
    end;
    while Value > Pacing.FrequencyNominal + Pacing.FrequencyNominal div 2 do
    begin
      Value := Value shr 1;
      Dec(Shift);
    end;
    Pacing.FrequencyShift := Shift;
  end
  else if Pacing.FrequencyShift >= 0 then
    Value := Value shl Pacing.FrequencyShift
  else
    Value := Value shr (-Pacing.FrequencyShift);
  if (Value >= Pacing.FrequencyNominal - Pacing.FrequencyNominal div 8) and (Value <= Pacing.FrequencyMaximum) then
    Pacing.Frequency := Value
  else
    { Out of range: perhaps the shift is wrong; find it again. }
    Pacing.FrequencyShift := UsbAudioShiftUnknown;
end;

function AudioSyncInterval(IsFullSpeed: Boolean; Descriptor: PByte): Byte;
begin
  if (Descriptor[0] >= 9) and (Descriptor[7] >= 1) and (Descriptor[7] <= 9) then
    Result := Descriptor[7]
  else if IsFullSpeed then
    Result := 1
  else if (Descriptor[6] >= 1) and (Descriptor[6] <= 16) then
    Result := Descriptor[6] - 1
  else
    Result := 3;
end;

function AudioTenorFeedback(Id: LongWord; SyncMaximumPacket: Word): Boolean;
begin
  Result := ((Id = $06448038) or (Id = $18525034)) and (SyncMaximumPacket = 4);
end;

procedure AudioUrbShape(const Pacing: TUsbAudioPacing; IsCapture, ImplicitFeedback: Boolean;
  SyncInterval: Byte; PeriodBytes, BufferPeriods: LongWord; out UrbPackets, UrbCount: LongWord);
var
  PacketsPerMillisecond: LongWord;
  MaximumPacketsPerUrb: LongWord;
  MinimumSize: LongWord;
  PacketsPerPeriod: LongWord;
  UrbsPerPeriod: LongWord;
  MaximumUrbs: LongWord;
  MaximumSize: LongWord;
begin
  MaximumSize := Pacing.CurrentPacketBytes;
  if not Pacing.IsFullSpeed then
  begin
    PacketsPerMillisecond := 8 shr Pacing.DataInterval;
    MaximumPacketsPerUrb := UsbAudioMaximumPacksHighSpeed;
  end
  else
  begin
    PacketsPerMillisecond := 1;
    MaximumPacketsPerUrb := UsbAudioMaximumPacks;
  end;
  if Pacing.HasFeedback and not ImplicitFeedback then
    if MaximumPacketsPerUrb > (LongWord(1) shl SyncInterval) then
      MaximumPacketsPerUrb := LongWord(1) shl SyncInterval;
  MaximumPacketsPerUrb := MaximumPacketsPerUrb shr Pacing.DataInterval;
  if MaximumPacketsPerUrb < 1 then
    MaximumPacketsPerUrb := 1;
  if IsCapture or ImplicitFeedback then
  begin
    UrbPackets := MaximumPacketsPerUrb;
    if UrbPackets > PacketsPerMillisecond then
      UrbPackets := PacketsPerMillisecond;
    while (UrbPackets > 1) and (UrbPackets * MaximumSize >= PeriodBytes) do
      UrbPackets := UrbPackets shr 1;
    UrbCount := UsbAudioMaximumUrbs;
    Exit;
  end;
  MinimumSize := (Pacing.FrequencyNominal shr (16 - Pacing.DataInterval)) * Pacing.FrameBytes;
  if Pacing.HasFeedback then
    MinimumSize := MinimumSize - (MinimumSize shr 3);
  if MinimumSize < 1 then
    MinimumSize := 1;
  PacketsPerPeriod := (PeriodBytes + MinimumSize - 1) div MinimumSize;
  UrbsPerPeriod := (PacketsPerPeriod + MaximumPacketsPerUrb - 1) div MaximumPacketsPerUrb;
  UrbPackets := (PacketsPerPeriod + UrbsPerPeriod - 1) div UrbsPerPeriod;
  MaximumUrbs := UsbAudioMaximumQueueMilliseconds * PacketsPerMillisecond div UrbPackets;
  if MaximumUrbs > UsbAudioMaximumUrbs then
    MaximumUrbs := UsbAudioMaximumUrbs;
  UrbCount := UrbsPerPeriod * BufferPeriods;
  if UrbCount > MaximumUrbs then
    UrbCount := MaximumUrbs;
end;

end.
