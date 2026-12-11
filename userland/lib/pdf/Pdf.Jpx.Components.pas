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
  Turns decoded JPEG 2000 component planes into interleaved 8-bit
  samples: applies a JP2 palette through the component mapping, orders
  the channels as the channel definitions say (opacity last), scales
  each component's precision to 8 bits, brings subsampled components up
  to the full image size, converts sYCC to RGB when no component
  transform already did, and names the colour space.
}
unit Pdf.Jpx.Components;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils, Pdf.Jpx.Types, Pdf.Jpx.Boxes;

const
  JpxOutputUnknown = 0;
  JpxOutputGray = 1;
  JpxOutputRgb = 2;
  JpxOutputYcc = 3;
  JpxOutputCmyk = 4;

type
  TJpxOutput = record
    Width, Height, ComponentCount: LongInt;
    ColourSpace: LongInt;
    HasAlpha: Boolean;
    Samples: TBytes;
  end;

procedure BuildOutput(const Codestream: TJpxCodestream; const Planes: TJpxPlanes; const Info: TJpxFileInfo;
  ComponentTransformApplied: Boolean; out Output: TJpxOutput);

implementation

type
  { One output channel: which plane it reads and the byte each plane
    value becomes. }
  TChannel = record
    Plane: LongInt;
    Lookup: TBytes;
    IsOpacity: Boolean;
    Association: LongInt;
  end;

function ScaleToByte(Value: Int64; Precision: LongInt): Byte;
var
  Maximum: Int64;
begin
  Maximum := PowerOfTwo(Precision) - 1;
  if Value < 0 then
    Value := 0
  else if Value > Maximum then
    Value := Maximum;
  if Precision = 8 then
    Result := Value
  else if Precision > 8 then
    Result := Value shr (Precision - 8)
  else
    Result := (Value * 255 + Maximum div 2) div Maximum;
end;

type
  TDirectLookups = array[0..16] of TBytes;

{ Channels of the same precision share one table. }
procedure BuildDirectLookup(var Channel: TChannel; const Plane: TJpxPlane; var Lookups: TDirectLookups);
var
  Value: LongInt;
begin
  if Lookups[Plane.Precision] = nil then
  begin
    SetLength(Lookups[Plane.Precision], PowerOfTwo(Plane.Precision));
    for Value := 0 to High(Lookups[Plane.Precision]) do
      Lookups[Plane.Precision][Value] := ScaleToByte(Value, Plane.Precision);
  end;
  Channel.Lookup := Lookups[Plane.Precision];
end;

procedure BuildPaletteLookup(var Channel: TChannel; const Plane: TJpxPlane; const Palette: TJpxPalette;
  Column: LongInt);
var
  Value, Entry, Precision: LongInt;
  Sample: Int64;
begin
  { Indexes past the table take its last entry when samples are copied. }
  SetLength(Channel.Lookup, MinInt64(PowerOfTwo(Plane.Precision), Palette.EntryCount));
  Precision := Palette.Precisions[Column];
  for Value := 0 to High(Channel.Lookup) do
  begin
    Entry := Value;
    if Entry >= Palette.EntryCount then
      Entry := Palette.EntryCount - 1;
    Sample := Palette.Values[Entry * Palette.ColumnCount + Column];
    if Palette.Signed[Column] then
    begin
      { Sign-extend, then shift to unsigned. }
      if (Sample and PowerOfTwo(Precision - 1)) <> 0 then
        Sample := Sample - PowerOfTwo(Precision);
      Sample := Sample + PowerOfTwo(Precision - 1);
    end;
    Channel.Lookup[Value] := ScaleToByte(Sample, Precision);
  end;
end;

procedure MakeChannels(const Codestream: TJpxCodestream; const Planes: TJpxPlanes; const Info: TJpxFileInfo;
  out Channels: array of TChannel; out Count: LongInt);
var
  Index, Definition: LongInt;
  Usable: Boolean;
  Lookups: TDirectLookups;
begin
  Count := 0;
  Lookups := Default(TDirectLookups);
  Usable := Info.HasPalette and (Length(Info.Mappings) > 0);
  if Usable then
    for Index := 0 to High(Info.Mappings) do
      if (Info.Mappings[Index].Component >= Codestream.ComponentCount) or
        (Info.Mappings[Index].UsesPalette and (Info.Mappings[Index].PaletteColumn >= Info.Palette.ColumnCount)) then
        Usable := False;
  if Usable then
  begin
    Count := Length(Info.Mappings);
    if Count > Length(Channels) then
      Count := Length(Channels);
    for Index := 0 to Count - 1 do
    begin
      Channels[Index].Plane := Info.Mappings[Index].Component;
      if Info.Mappings[Index].UsesPalette then
        BuildPaletteLookup(Channels[Index], Planes[Channels[Index].Plane], Info.Palette,
          Info.Mappings[Index].PaletteColumn)
      else
        BuildDirectLookup(Channels[Index], Planes[Channels[Index].Plane], Lookups);
    end;
  end
  else
  begin
    Count := Codestream.ComponentCount;
    if Count > Length(Channels) then
      Count := Length(Channels);
    for Index := 0 to Count - 1 do
    begin
      Channels[Index].Plane := Index;
      BuildDirectLookup(Channels[Index], Planes[Index], Lookups);
    end;
  end;
  for Index := 0 to Count - 1 do
  begin
    Channels[Index].IsOpacity := False;
    Channels[Index].Association := Index + 1;
  end;
  for Definition := 0 to High(Info.Definitions) do
    with Info.Definitions[Definition] do
      if (Channel < Count) then
      begin
        Channels[Channel].IsOpacity := (ChannelType = 1) or (ChannelType = 2);
        if (ChannelType = 0) and (Association >= 1) and (Association <= Count) then
          Channels[Channel].Association := Association;
      end;
end;

{ Colour channels by association, then opacity. }
procedure OrderChannels(var Channels: array of TChannel; Count: LongInt);
var
  Index, Other: LongInt;
  Swap: TChannel;

  function Key(const Channel: TChannel): LongInt;
  begin
    Result := Channel.Association;
    if Channel.IsOpacity then
      Result := Result + 65536;
  end;

begin
  for Index := 1 to Count - 1 do
  begin
    Other := Index;
    while (Other > 0) and (Key(Channels[Other - 1]) > Key(Channels[Other])) do
    begin
      Swap := Channels[Other - 1];
      Channels[Other - 1] := Channels[Other];
      Channels[Other] := Swap;
      Dec(Other);
    end;
  end;
end;

procedure ConvertYccToRgb(var Output: TJpxOutput);
var
  Index, Count, Step: SizeInt;
  Luma, BlueDifference, RedDifference, Red, Green, Blue: LongInt;
begin
  Count := SizeInt(Output.Width) * Output.Height;
  Step := Output.ComponentCount;
  for Index := 0 to Count - 1 do
  begin
    Luma := Output.Samples[Index * Step];
    BlueDifference := Output.Samples[Index * Step + 1] - 128;
    RedDifference := Output.Samples[Index * Step + 2] - 128;
    { Fixed point, 16 fraction bits. }
    Red := Luma + SarLongint(91881 * RedDifference + 32768, 16);
    Green := Luma - SarLongint(22554 * BlueDifference + 46802 * RedDifference - 32768, 16);
    Blue := Luma + SarLongint(116130 * BlueDifference + 32768, 16);
    if Red < 0 then Red := 0 else if Red > 255 then Red := 255;
    if Green < 0 then Green := 0 else if Green > 255 then Green := 255;
    if Blue < 0 then Blue := 0 else if Blue > 255 then Blue := 255;
    Output.Samples[Index * Step] := Red;
    Output.Samples[Index * Step + 1] := Green;
    Output.Samples[Index * Step + 2] := Blue;
  end;
end;

procedure BuildOutput(const Codestream: TJpxCodestream; const Planes: TJpxPlanes; const Info: TJpxFileInfo;
  ComponentTransformApplied: Boolean; out Output: TJpxOutput);
var
  Channels: array of TChannel;
  Count, ColourCount, ChannelIndex, X, Y, PlaneX, PlaneY: LongInt;
  Columns: array of LongInt;
  Step: SizeInt;
  Target: PByte;
  Lookup: PByte;
  LookupLimit: LongInt;
  Row: PWord;
begin
  Output := Default(TJpxOutput);
  Output.Width := Codestream.ImageX1 - Codestream.ImageX0;
  Output.Height := Codestream.ImageY1 - Codestream.ImageY0;
  SetLength(Channels, Codestream.ComponentCount + 256);
  MakeChannels(Codestream, Planes, Info, Channels, Count);
  if Count = 0 then
    JpxFail('JPEG 2000 has no channels');
  if Int64(Output.Width) * Output.Height * Count > JpxMaxSamples then
    JpxFail('JPEG 2000 output too large');
  OrderChannels(Channels, Count);
  Output.ComponentCount := Count;
  Output.HasAlpha := Channels[Count - 1].IsOpacity;
  SetLength(Output.Samples, SizeInt(Output.Width) * Output.Height * Count);
  SetLength(Columns, Output.Width);
  Step := Count;
  for ChannelIndex := 0 to Count - 1 do
    with Planes[Channels[ChannelIndex].Plane] do
    begin
      Lookup := PByte(Channels[ChannelIndex].Lookup);
      LookupLimit := Length(Channels[ChannelIndex].Lookup) - 1;
      if (Width <= 0) or (Height <= 0) then
        Continue;
      for X := 0 to Output.Width - 1 do
      begin
        PlaneX := FloorDivide(Int64(Codestream.ImageX0) + X,
          Codestream.Components[Channels[ChannelIndex].Plane].HorizontalSeparation) - X0;
        if PlaneX < 0 then PlaneX := 0;
        if PlaneX >= Width then PlaneX := Width - 1;
        Columns[X] := PlaneX;
      end;
      for Y := 0 to Output.Height - 1 do
      begin
        PlaneY := FloorDivide(Int64(Codestream.ImageY0) + Y,
          Codestream.Components[Channels[ChannelIndex].Plane].VerticalSeparation) - Y0;
        if PlaneY < 0 then PlaneY := 0;
        if PlaneY >= Height then PlaneY := Height - 1;
        Row := @Samples[PlaneY * Width];
        Target := @Output.Samples[(SizeInt(Y) * Output.Width) * Step + ChannelIndex];
        for X := 0 to Output.Width - 1 do
        begin
          if Row[Columns[X]] <= LookupLimit then
            Target^ := Lookup[Row[Columns[X]]]
          else
            Target^ := Lookup[LookupLimit];
          Inc(Target, Step);
        end;
      end;
    end;
  { Colour space. }
  ColourCount := Count;
  if Output.HasAlpha then
    Dec(ColourCount);
  case Info.EnumeratedColourSpace of
    JpxColourSpaceSrgb: Output.ColourSpace := JpxOutputRgb;
    JpxColourSpaceGrey: Output.ColourSpace := JpxOutputGray;
    JpxColourSpaceCmyk: Output.ColourSpace := JpxOutputCmyk;
    JpxColourSpaceSycc:
      begin
        Output.ColourSpace := JpxOutputRgb;
        if not ComponentTransformApplied and (ColourCount >= 3) then
          ConvertYccToRgb(Output);
      end;
  else
    if ComponentTransformApplied then
      Output.ColourSpace := JpxOutputRgb
    else
      case ColourCount of
        1, 2: Output.ColourSpace := JpxOutputGray;
        3: Output.ColourSpace := JpxOutputRgb;
        4: Output.ColourSpace := JpxOutputCmyk;
      else
        Output.ColourSpace := JpxOutputUnknown;
      end;
  end;
  { A bare codestream of four components with a component transform is
    most likely RGB with opacity. }
  if not Info.IsJp2 and ComponentTransformApplied and (Count = 4) then
    Output.HasAlpha := True;
end;

end.
