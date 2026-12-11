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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  The JPEG 2000 inverse discrete wavelet transforms (T.800 Annex F): the
  reversible 5/3 filter in integer lifting steps and the irreversible 9/7
  filter in floating point, one decomposition level at a time, rows then
  columns, with the periodic symmetric extension at the edges and the
  parity of each resolution's first sample deciding which samples are
  low-pass. Lines are lifted a few at a time through a padded buffer so
  the column pass reads memory row by row.
}
unit Pdf.Jpx.Wavelet;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  Pdf.Jpx.Types;

{ Data holds the tile-component's coefficients, Stride values per row,
  each resolution's bands in the usual corners. }
procedure InverseWaveletInteger(Data: PLongInt; Stride: LongInt; const Resolutions: array of TJpxResolution);
procedure InverseWaveletFloat(Data: PSingle; Stride: LongInt; const Resolutions: array of TJpxResolution);

implementation

const
  Padding = 4;
  GroupSize = 8;
  Alpha = -1.586134342059924;
  Beta = -0.052980118572961;
  Gamma = 0.882911075530934;
  Delta = 0.443506852043971;
  ScaleK = 1.230174104914001;

{ Where sample Index of an n-sample line comes from under symmetric
  extension. }
function MirrorIndex(Index, Count: LongInt): LongInt; inline;
var
  Period: LongInt;
begin
  Period := 2 * (Count - 1);
  Result := Index mod Period;
  if Result < 0 then
    Inc(Result, Period);
  if Result >= Count then
    Result := Period - Result;
end;

{ Integer lines. Buffer points at sample 0; Padding samples lie before. }

procedure ExtendInteger(Buffer: PLongInt; Count, Group: LongInt);
var
  Step, Source, Lane: LongInt;
begin
  for Step := 1 to Padding do
  begin
    Source := MirrorIndex(-Step, Count);
    for Lane := 0 to Group - 1 do
      Buffer[-Step * GroupSize + Lane] := Buffer[Source * GroupSize + Lane];
    Source := MirrorIndex(Count - 1 + Step, Count);
    for Lane := 0 to Group - 1 do
      Buffer[(Count - 1 + Step) * GroupSize + Lane] := Buffer[Source * GroupSize + Lane];
  end;
end;

procedure LiftInteger(Buffer: PLongInt; Count, Parity, Group: LongInt);
var
  Index, Lane: LongInt;
  Line, Before, After: PLongInt;
begin
  if Count = 1 then
  begin
    if Parity = 1 then
      for Lane := 0 to Group - 1 do
        Buffer[Lane] := Buffer[Lane] div 2;
    Exit;
  end;
  ExtendInteger(Buffer, Count, Group);
  { Even (low-pass) samples: X(2n) = Y(2n) - floor((Y(2n-1) + Y(2n+1) + 2) / 4). }
  Index := -1;
  if ((Parity + Index) and 1) <> 0 then
    Inc(Index);
  while Index <= Count do
  begin
    Line := Buffer + Index * GroupSize;
    Before := Line - GroupSize;
    After := Line + GroupSize;
    for Lane := 0 to Group - 1 do
      Line[Lane] := Line[Lane] - SarLongint(Before[Lane] + After[Lane] + 2, 2);
    Inc(Index, 2);
  end;
  { Odd samples: X(2n+1) = Y(2n+1) + floor((X(2n) + X(2n+2)) / 2). }
  Index := 0;
  if ((Parity + Index) and 1) = 0 then
    Inc(Index);
  while Index < Count do
  begin
    Line := Buffer + Index * GroupSize;
    Before := Line - GroupSize;
    After := Line + GroupSize;
    for Lane := 0 to Group - 1 do
      Line[Lane] := Line[Lane] + SarLongint(Before[Lane] + After[Lane], 1);
    Inc(Index, 2);
  end;
end;

procedure ExtendFloat(Buffer: PSingle; Count, Group: LongInt);
var
  Step, Source, Lane: LongInt;
begin
  for Step := 1 to Padding do
  begin
    Source := MirrorIndex(-Step, Count);
    for Lane := 0 to Group - 1 do
      Buffer[-Step * GroupSize + Lane] := Buffer[Source * GroupSize + Lane];
    Source := MirrorIndex(Count - 1 + Step, Count);
    for Lane := 0 to Group - 1 do
      Buffer[(Count - 1 + Step) * GroupSize + Lane] := Buffer[Source * GroupSize + Lane];
  end;
end;

procedure LiftFloatStep(Buffer: PSingle; First, Last, Group: LongInt; Factor: Single);
var
  Index, Lane: LongInt;
  Line, Before, After: PSingle;
begin
  Index := First;
  while Index <= Last do
  begin
    Line := Buffer + Index * GroupSize;
    Before := Line - GroupSize;
    After := Line + GroupSize;
    for Lane := 0 to Group - 1 do
      Line[Lane] := Line[Lane] - Factor * (Before[Lane] + After[Lane]);
    Inc(Index, 2);
  end;
end;

procedure LiftFloat(Buffer: PSingle; Count, Parity, Group: LongInt);
var
  Index, Lane, FirstEven, FirstOdd: LongInt;
  Line: PSingle;
  Factor: Single;
begin
  if Count = 1 then
  begin
    if Parity = 1 then
      for Lane := 0 to Group - 1 do
        Buffer[Lane] := Buffer[Lane] / 2;
    Exit;
  end;
  ExtendFloat(Buffer, Count, Group);
  { Scale: low-pass by K, high-pass by 1/K. }
  for Index := -Padding to Count + Padding - 1 do
  begin
    Line := Buffer + Index * GroupSize;
    if ((Parity + Index) and 1) = 0 then
      Factor := ScaleK
    else
      Factor := 1 / ScaleK;
    for Lane := 0 to Group - 1 do
      Line[Lane] := Line[Lane] * Factor;
  end;
  { FirstEven: the first low-pass index at or after -3. }
  FirstEven := -3;
  if ((Parity + FirstEven) and 1) <> 0 then
    Inc(FirstEven);
  FirstOdd := -2;
  if ((Parity + FirstOdd) and 1) = 0 then
    Inc(FirstOdd);
  LiftFloatStep(Buffer, FirstEven, Count + 2, Group, Delta);
  LiftFloatStep(Buffer, FirstOdd, Count + 1, Group, Gamma);
  if FirstEven < -1 then
    Inc(FirstEven, 2);
  LiftFloatStep(Buffer, FirstEven, Count, Group, Beta);
  if FirstOdd < 0 then
    Inc(FirstOdd, 2);
  LiftFloatStep(Buffer, FirstOdd, Count - 1, Group, Alpha);
end;

{ Which stored sample interleaved position Index takes: low-pass ones from
  the first LowCount, high-pass ones after them. }
function SourceIndex(Index, Parity, LowCount: LongInt): LongInt; inline;
begin
  if ((Parity + Index) and 1) = 0 then
    Result := Index shr 1
  else
    Result := LowCount + (Index shr 1);
end;

procedure InverseWaveletInteger(Data: PLongInt; Stride: LongInt; const Resolutions: array of TJpxResolution);
var
  Level, Width, Height, LowWidth, LowHeight, ParityX, ParityY, MaxCount: LongInt;
  First, Group, Index, Lane: LongInt;
  Storage: array of LongInt;
  Buffer: PLongInt;
begin
  MaxCount := 1;
  for Level := 0 to High(Resolutions) do
  begin
    if Resolutions[Level].X1 - Resolutions[Level].X0 > MaxCount then
      MaxCount := Resolutions[Level].X1 - Resolutions[Level].X0;
    if Resolutions[Level].Y1 - Resolutions[Level].Y0 > MaxCount then
      MaxCount := Resolutions[Level].Y1 - Resolutions[Level].Y0;
  end;
  SetLength(Storage, (MaxCount + 2 * Padding) * GroupSize);
  Buffer := @Storage[Padding * GroupSize];
  for Level := 1 to High(Resolutions) do
  begin
    Width := Resolutions[Level].X1 - Resolutions[Level].X0;
    Height := Resolutions[Level].Y1 - Resolutions[Level].Y0;
    LowWidth := Resolutions[Level - 1].X1 - Resolutions[Level - 1].X0;
    LowHeight := Resolutions[Level - 1].Y1 - Resolutions[Level - 1].Y0;
    ParityX := Resolutions[Level].X0 and 1;
    ParityY := Resolutions[Level].Y0 and 1;
    if (Width <= 0) or (Height <= 0) then
      Continue;
    { Rows. }
    First := 0;
    while First < Height do
    begin
      Group := Height - First;
      if Group > GroupSize then
        Group := GroupSize;
      for Index := 0 to Width - 1 do
        for Lane := 0 to Group - 1 do
          Buffer[Index * GroupSize + Lane] :=
            Data[(First + Lane) * Stride + SourceIndex(Index, ParityX, LowWidth)];
      LiftInteger(Buffer, Width, ParityX, Group);
      for Lane := 0 to Group - 1 do
        for Index := 0 to Width - 1 do
          Data[(First + Lane) * Stride + Index] := Buffer[Index * GroupSize + Lane];
      Inc(First, GroupSize);
    end;
    { Columns. }
    First := 0;
    while First < Width do
    begin
      Group := Width - First;
      if Group > GroupSize then
        Group := GroupSize;
      for Index := 0 to Height - 1 do
        Move(Data[SourceIndex(Index, ParityY, LowHeight) * Stride + First], Buffer[Index * GroupSize],
          Group * SizeOf(LongInt));
      LiftInteger(Buffer, Height, ParityY, Group);
      for Index := 0 to Height - 1 do
        Move(Buffer[Index * GroupSize], Data[Index * Stride + First], Group * SizeOf(LongInt));
      Inc(First, GroupSize);
    end;
  end;
end;

procedure InverseWaveletFloat(Data: PSingle; Stride: LongInt; const Resolutions: array of TJpxResolution);
var
  Level, Width, Height, LowWidth, LowHeight, ParityX, ParityY, MaxCount: LongInt;
  First, Group, Index, Lane: LongInt;
  Storage: array of Single;
  Buffer: PSingle;
begin
  MaxCount := 1;
  for Level := 0 to High(Resolutions) do
  begin
    if Resolutions[Level].X1 - Resolutions[Level].X0 > MaxCount then
      MaxCount := Resolutions[Level].X1 - Resolutions[Level].X0;
    if Resolutions[Level].Y1 - Resolutions[Level].Y0 > MaxCount then
      MaxCount := Resolutions[Level].Y1 - Resolutions[Level].Y0;
  end;
  SetLength(Storage, (MaxCount + 2 * Padding) * GroupSize);
  Buffer := @Storage[Padding * GroupSize];
  for Level := 1 to High(Resolutions) do
  begin
    Width := Resolutions[Level].X1 - Resolutions[Level].X0;
    Height := Resolutions[Level].Y1 - Resolutions[Level].Y0;
    LowWidth := Resolutions[Level - 1].X1 - Resolutions[Level - 1].X0;
    LowHeight := Resolutions[Level - 1].Y1 - Resolutions[Level - 1].Y0;
    ParityX := Resolutions[Level].X0 and 1;
    ParityY := Resolutions[Level].Y0 and 1;
    if (Width <= 0) or (Height <= 0) then
      Continue;
    First := 0;
    while First < Height do
    begin
      Group := Height - First;
      if Group > GroupSize then
        Group := GroupSize;
      for Index := 0 to Width - 1 do
        for Lane := 0 to Group - 1 do
          Buffer[Index * GroupSize + Lane] :=
            Data[(First + Lane) * Stride + SourceIndex(Index, ParityX, LowWidth)];
      LiftFloat(Buffer, Width, ParityX, Group);
      for Lane := 0 to Group - 1 do
        for Index := 0 to Width - 1 do
          Data[(First + Lane) * Stride + Index] := Buffer[Index * GroupSize + Lane];
      Inc(First, GroupSize);
    end;
    First := 0;
    while First < Width do
    begin
      Group := Width - First;
      if Group > GroupSize then
        Group := GroupSize;
      for Index := 0 to Height - 1 do
        Move(Data[SourceIndex(Index, ParityY, LowHeight) * Stride + First], Buffer[Index * GroupSize],
          Group * SizeOf(Single));
      LiftFloat(Buffer, Height, ParityY, Group);
      for Index := 0 to Height - 1 do
        Move(Buffer[Index * GroupSize], Data[Index * Stride + First], Group * SizeOf(Single));
      Inc(First, GroupSize);
    end;
  end;
end;

end.
