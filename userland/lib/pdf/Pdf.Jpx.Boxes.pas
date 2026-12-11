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
  The JP2 file format's boxes (T.800 Annex I): finds the contiguous
  codestream box and reads what the header box says about colour, the
  enumerated colour space (sRGB, greyscale, sYCC, CMYK), the palette and
  the component mapping that applies it, and the channel definitions
  that mark opacity. Resolution, bit depth and other boxes are skipped.
  Data that does not start with the JP2 signature is taken as a bare
  codestream.
}
unit Pdf.Jpx.Boxes;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils;

const
  JpxColourSpaceCmyk = 12;
  JpxColourSpaceSrgb = 16;
  JpxColourSpaceGrey = 17;
  JpxColourSpaceSycc = 18;

type
  TJpxPalette = record
    EntryCount: LongInt;
    ColumnCount: LongInt;
    Precisions: array of LongInt;
    Signed: array of Boolean;
    { EntryCount * ColumnCount values, entry by entry. }
    Values: array of Int64;
  end;

  TJpxChannelMapping = record
    Component: LongInt;
    UsesPalette: Boolean;
    PaletteColumn: LongInt;
  end;

  TJpxChannelDefinition = record
    Channel: LongInt;
    ChannelType: LongInt;
    Association: LongInt;
  end;

  TJpxFileInfo = record
    IsJp2: Boolean;
    CodestreamOffset: SizeInt;
    CodestreamLength: SizeInt;
    { 0 when absent or given by an ICC profile. }
    EnumeratedColourSpace: LongInt;
    HasColourSpecification: Boolean;
    HasPalette: Boolean;
    Palette: TJpxPalette;
    Mappings: array of TJpxChannelMapping;
    Definitions: array of TJpxChannelDefinition;
  end;

{ False if the data is neither a JP2 file with a codestream nor a bare
  codestream. }
function ReadJpxFile(const Data: TBytes; out Info: TJpxFileInfo): Boolean;

implementation

const
  BoxSignature = $6A502020;
  BoxHeader = $6A703268;
  BoxColour = $636F6C72;
  BoxPalette = $70636C72;
  BoxMapping = $636D6170;
  BoxDefinition = $63646566;
  BoxCodestream = $6A703263;

function BigEndian(const Data: TBytes; Position: SizeInt; Count: LongInt): Int64;
var
  Index: LongInt;
begin
  Result := 0;
  for Index := 0 to Count - 1 do
    Result := (Result shl 8) or Data[Position + Index];
end;

{ Reads the box header at Position: its type, where its contents start and
  where it ends. }
function ReadBox(const Data: TBytes; Position, Finish: SizeInt; out BoxType: LongWord;
  out ContentStart, BoxEnd: SizeInt): Boolean;
var
  BoxLength: Int64;
begin
  Result := False;
  if Position + 8 > Finish then
    Exit;
  BoxLength := BigEndian(Data, Position, 4);
  BoxType := BigEndian(Data, Position + 4, 4);
  ContentStart := Position + 8;
  if BoxLength = 1 then
  begin
    if Position + 16 > Finish then
      Exit;
    BoxLength := BigEndian(Data, Position + 8, 8);
    ContentStart := Position + 16;
    if (BoxLength < 16) or (BoxLength > Finish - Position) then
      Exit;
  end
  else if BoxLength = 0 then
    BoxLength := Finish - Position
  else if (BoxLength < 8) or (BoxLength > Finish - Position) then
  begin
    { A box running past the end: keep what is there. }
    if BoxLength < 8 then
      Exit;
    BoxLength := Finish - Position;
  end;
  BoxEnd := Position + BoxLength;
  Result := True;
end;

procedure ReadPalette(const Data: TBytes; Start, Finish: SizeInt; var Info: TJpxFileInfo);
var
  Entry, Column, Bytes, Position, Value: LongInt;
  Sample: Int64;
begin
  if Start + 3 > Finish then
    Exit;
  Info.Palette.EntryCount := BigEndian(Data, Start, 2);
  Info.Palette.ColumnCount := Data[Start + 2];
  if (Info.Palette.EntryCount < 1) or (Info.Palette.EntryCount > 1024) or (Info.Palette.ColumnCount < 1) then
    Exit;
  if Start + 3 + Info.Palette.ColumnCount > Finish then
    Exit;
  SetLength(Info.Palette.Precisions, Info.Palette.ColumnCount);
  SetLength(Info.Palette.Signed, Info.Palette.ColumnCount);
  for Column := 0 to Info.Palette.ColumnCount - 1 do
  begin
    Value := Data[Start + 3 + Column];
    Info.Palette.Precisions[Column] := (Value and $7F) + 1;
    Info.Palette.Signed[Column] := (Value and $80) <> 0;
    if Info.Palette.Precisions[Column] > 38 then
      Exit;
  end;
  SetLength(Info.Palette.Values, Info.Palette.EntryCount * Info.Palette.ColumnCount);
  Position := Start + 3 + Info.Palette.ColumnCount;
  for Entry := 0 to Info.Palette.EntryCount - 1 do
    for Column := 0 to Info.Palette.ColumnCount - 1 do
    begin
      Bytes := (Info.Palette.Precisions[Column] + 7) div 8;
      if Position + Bytes > Finish then
        Exit;
      Sample := BigEndian(Data, Position, Bytes);
      Inc(Position, Bytes);
      Info.Palette.Values[Entry * Info.Palette.ColumnCount + Column] := Sample;
    end;
  Info.HasPalette := True;
end;

procedure ReadHeaderBox(const Data: TBytes; Start, Finish: SizeInt; var Info: TJpxFileInfo);
var
  Position, ContentStart, BoxEnd: SizeInt;
  BoxType: LongWord;
  Count, Index: LongInt;
begin
  Position := Start;
  while ReadBox(Data, Position, Finish, BoxType, ContentStart, BoxEnd) do
  begin
    case BoxType of
      BoxColour:
        if not Info.HasColourSpecification and (ContentStart + 3 <= BoxEnd) then
        begin
          Info.HasColourSpecification := True;
          if (Data[ContentStart] = 1) and (ContentStart + 7 <= BoxEnd) and
            (BigEndian(Data, ContentStart + 3, 4) <= 255) then
            Info.EnumeratedColourSpace := BigEndian(Data, ContentStart + 3, 4);
        end;
      BoxPalette:
        ReadPalette(Data, ContentStart, BoxEnd, Info);
      BoxMapping:
        begin
          Count := (BoxEnd - ContentStart) div 4;
          SetLength(Info.Mappings, Count);
          for Index := 0 to Count - 1 do
          begin
            Info.Mappings[Index].Component := BigEndian(Data, ContentStart + Index * 4, 2);
            Info.Mappings[Index].UsesPalette := Data[ContentStart + Index * 4 + 2] = 1;
            Info.Mappings[Index].PaletteColumn := Data[ContentStart + Index * 4 + 3];
          end;
        end;
      BoxDefinition:
        if ContentStart + 2 <= BoxEnd then
        begin
          Count := BigEndian(Data, ContentStart, 2);
          if Count > (BoxEnd - ContentStart - 2) div 6 then
            Count := (BoxEnd - ContentStart - 2) div 6;
          SetLength(Info.Definitions, Count);
          for Index := 0 to Count - 1 do
          begin
            Info.Definitions[Index].Channel := BigEndian(Data, ContentStart + 2 + Index * 6, 2);
            Info.Definitions[Index].ChannelType := BigEndian(Data, ContentStart + 4 + Index * 6, 2);
            Info.Definitions[Index].Association := BigEndian(Data, ContentStart + 6 + Index * 6, 2);
          end;
        end;
    end;
    Position := BoxEnd;
  end;
end;

function ReadJpxFile(const Data: TBytes; out Info: TJpxFileInfo): Boolean;
var
  Position, ContentStart, BoxEnd, Finish: SizeInt;
  BoxType: LongWord;
begin
  Result := False;
  Info := Default(TJpxFileInfo);
  Finish := Length(Data);
  if (Finish >= 2) and (Data[0] = $FF) and (Data[1] = $4F) then
  begin
    Info.CodestreamOffset := 0;
    Info.CodestreamLength := Finish;
    Exit(True);
  end;
  if (Finish < 12) or (BigEndian(Data, 0, 4) <> 12) or (BigEndian(Data, 4, 4) <> BoxSignature) then
    Exit;
  Info.IsJp2 := True;
  Position := 0;
  while ReadBox(Data, Position, Finish, BoxType, ContentStart, BoxEnd) do
  begin
    if BoxType = BoxHeader then
      ReadHeaderBox(Data, ContentStart, BoxEnd, Info)
    else if BoxType = BoxCodestream then
    begin
      Info.CodestreamOffset := ContentStart;
      Info.CodestreamLength := BoxEnd - ContentStart;
      Exit(True);
    end;
    Position := BoxEnd;
  end;
end;

end.
