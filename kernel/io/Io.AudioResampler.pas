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
  Sample rate conversion of a stereo stream: band-limited interpolation
  (J. O. Smith's resampling with a windowed-sinc filter, as speex and
  PipeWire do in their way).

  Each output frame lies somewhere between two input frames (Position,
  in input frames with a 32-bit fraction). It is the sum of the input
  frames within ResamplerZeroCrossings frames of it on either side, each
  weighted by the low-pass filter's value at its distance: the
  prototype filter of Io.AudioResamplerTable.inc, read between its
  entries by linear interpolation. Raising the rate the filter cuts at
  the input's Nyquist frequency (a little below: 92%); lowering it, the
  filter is stretched to the output's (more input frames, each weighted
  less), so nothing above it folds back. From 44.1 kHz the response is
  flat within 0.05 dB to 18 kHz; linear interpolation, used before, lost
  3.4 dB at 15 kHz and let the images through.

  Equal rates need no filter: an output frame is the input frame,
  bit-exact.

  The input frames wait in a ring (History) as long as a filter reaches
  back; the caller feeds frames while ResamplerWantsFrame says so, real
  ones from the stream or, once it ran dry, silence while the last real
  frames' filter tail is still coming out (ResamplerHasSoundLeft).

  Integer arithmetic only (the kernel uses no floating point): samples
  are 32-bit, the filter Q24, sums 64-bit. No kernel units: the host
  test (tools/AudioResamplerTest) runs it as it is.
}
unit Io.AudioResampler;

{$mode objfpc}

interface

{$i Io.AudioResamplerTable.inc}

const
  { Input frames kept: more than a filter spans at the largest rate
    ratio (24 a side x 192/48 x 2). }
  ResamplerHistoryFrames = 256;

type
  TResamplerFrame = array[0..1] of LongInt;

  TAudioResampler = record
    { Input frames an output frame, 32.32. }
    Step: QWord;
    { Input frames the filter reaches either side (0: equal rates). }
    HalfWidth: LongWord;
    { The filter table's entries (16.16) an input frame, and the scale of
      the taps (Q16: below 1 when lowering the rate). }
    TableStep: QWord;
    TapScale: LongWord;
    { Frames put in the ring, and how many of them were real (the rest
      silence after the stream ran dry). }
    Written: QWord;
    RealWritten: QWord;
    { Where the next output frame lies, in input frames (32.32). }
    Position: QWord;
    History: array[0..ResamplerHistoryFrames - 1] of TResamplerFrame;
  end;

{ Converts from InputRate to OutputRate (both above 0), from silence. }
procedure ResetResampler(var Resampler: TAudioResampler; InputRate, OutputRate: LongWord);
{ The next output frame needs another input frame. }
function ResamplerWantsFrame(const Resampler: TAudioResampler): Boolean;
{ Puts an input frame in; Real False for silence after the end. }
procedure ResamplerPutFrame(var Resampler: TAudioResampler; Left, Right: LongInt; Real: Boolean);
{ The next output frame still holds something of a real input frame. }
function ResamplerHasSoundLeft(const Resampler: TAudioResampler): Boolean;
{ The next output frame (when ResamplerWantsFrame is False). }
procedure ResamplerTakeFrame(var Resampler: TAudioResampler; out Left, Right: LongInt);

implementation

const
  HistoryMask = ResamplerHistoryFrames - 1;
  { The table's end in its 16.16 units. }
  TableEnd = QWord(ResamplerZeroCrossings * ResamplerResolution) shl 16;
  { Frame counts are brought back by whole rings once past this (the
    32.32 position would wrap after 2^32 frames, a day at 48 kHz). }
  RebaseFrames = QWord(1) shl 24;

procedure ResetResampler(var Resampler: TAudioResampler; InputRate, OutputRate: LongWord);
var
  Slot: Integer;
begin
  for Slot := 0 to ResamplerHistoryFrames - 1 do
  begin
    Resampler.History[Slot][0] := 0;
    Resampler.History[Slot][1] := 0;
  end;
  Resampler.Written := 0;
  Resampler.RealWritten := 0;
  Resampler.Position := 0;
  Resampler.TableStep := 0;
  Resampler.TapScale := 0;
  Resampler.Step := (QWord(InputRate) shl 32) div OutputRate;
  if InputRate = OutputRate then
    Resampler.HalfWidth := 0
  else if InputRate < OutputRate then
  begin
    Resampler.HalfWidth := ResamplerZeroCrossings;
    Resampler.TableStep := QWord(ResamplerResolution) shl 16;
    Resampler.TapScale := 65536;
  end
  else
  begin
    { The filter stretched to the output's Nyquist frequency. }
    Resampler.HalfWidth := (ResamplerZeroCrossings * InputRate + OutputRate - 1) div OutputRate;
    Resampler.TableStep := (QWord(ResamplerResolution) shl 16) * OutputRate div InputRate;
    Resampler.TapScale := LongWord((QWord(OutputRate) shl 16) div InputRate);
  end;
end;

function ResamplerWantsFrame(const Resampler: TAudioResampler): Boolean;
begin
  Result := Resampler.Written <= (Resampler.Position shr 32) + Resampler.HalfWidth;
end;

procedure ResamplerPutFrame(var Resampler: TAudioResampler; Left, Right: LongInt; Real: Boolean);
var
  Slot: LongWord;
begin
  Slot := LongWord(Resampler.Written and HistoryMask);
  Resampler.History[Slot][0] := Left;
  Resampler.History[Slot][1] := Right;
  Inc(Resampler.Written);
  if Real then
    Resampler.RealWritten := Resampler.Written;
end;

function ResamplerHasSoundLeft(const Resampler: TAudioResampler): Boolean;
begin
  Result := (Resampler.RealWritten > 0) and
    ((Resampler.Position shr 32) < Resampler.RealWritten + Resampler.HalfWidth);
end;

{ The filter at TablePosition (16.16 entries), scaled. }
function Tap(const Resampler: TAudioResampler; TablePosition: QWord): Int64; inline;
var
  Index: LongWord;
  Weight: Int64;
begin
  Index := LongWord(TablePosition shr 16);
  Weight := Int64(TablePosition and $FFFF);
  Result := ResamplerTable[Index] +
    (Int64(ResamplerTable[Index + 1]) - ResamplerTable[Index]) * Weight div 65536;
  Result := Result * Resampler.TapScale div 65536;
end;

procedure ResamplerTakeFrame(var Resampler: TAudioResampler; out Left, Right: LongInt);
var
  Whole: QWord;
  Fraction: QWord;
  TablePosition: QWord;
  Index: Integer;
  Slot: LongWord;
  Weight: Int64;
  LeftSum: Int64;
  RightSum: Int64;
begin
  Whole := Resampler.Position shr 32;
  if Resampler.HalfWidth = 0 then
  begin
    Slot := LongWord(Whole and HistoryMask);
    Left := Resampler.History[Slot][0];
    Right := Resampler.History[Slot][1];
  end
  else
  begin
    Fraction := Resampler.Position and $FFFFFFFF;
    LeftSum := 0;
    RightSum := 0;
    { The frames at and before the position: distances Fraction, 1 +
      Fraction, ... (the ring's slots before the first frame are
      silence). }
    TablePosition := (Fraction * Resampler.TableStep) shr 32;
    for Index := 0 to Integer(Resampler.HalfWidth) - 1 do
    begin
      if TablePosition >= TableEnd then
        Break;
      Weight := Tap(Resampler, TablePosition);
      Slot := LongWord((Whole + ResamplerHistoryFrames - QWord(Index)) and HistoryMask);
      LeftSum := LeftSum + Resampler.History[Slot][0] * Weight;
      RightSum := RightSum + Resampler.History[Slot][1] * Weight;
      TablePosition := TablePosition + Resampler.TableStep;
    end;
    { The frames after it: distances 1 - Fraction, 2 - Fraction, ... }
    TablePosition := ((QWord(1) shl 32 - Fraction) * Resampler.TableStep) shr 32;
    for Index := 1 to Integer(Resampler.HalfWidth) do
    begin
      if TablePosition >= TableEnd then
        Break;
      Weight := Tap(Resampler, TablePosition);
      Slot := LongWord((Whole + QWord(Index)) and HistoryMask);
      LeftSum := LeftSum + Resampler.History[Slot][0] * Weight;
      RightSum := RightSum + Resampler.History[Slot][1] * Weight;
      TablePosition := TablePosition + Resampler.TableStep;
    end;
    { Q24 taps (towards zero: the error is below the 32-bit sample's
      last bit). }
    LeftSum := LeftSum div (1 shl 24);
    RightSum := RightSum div (1 shl 24);
    if LeftSum > High(LongInt) then
      LeftSum := High(LongInt)
    else if LeftSum < Low(LongInt) then
      LeftSum := Low(LongInt);
    if RightSum > High(LongInt) then
      RightSum := High(LongInt)
    else if RightSum < Low(LongInt) then
      RightSum := Low(LongInt);
    Left := LongInt(LeftSum);
    Right := LongInt(RightSum);
  end;
  Resampler.Position := Resampler.Position + Resampler.Step;
  { Whole rings off every count: the slots stay where they are. }
  if (Resampler.Position shr 32) >= 2 * RebaseFrames then
  begin
    Resampler.Position := Resampler.Position - (RebaseFrames shl 32);
    Resampler.Written := Resampler.Written - RebaseFrames;
    if Resampler.RealWritten >= RebaseFrames then
      Resampler.RealWritten := Resampler.RealWritten - RebaseFrames
    else
      Resampler.RealWritten := 0;
  end;
end;

end.
