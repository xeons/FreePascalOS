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
  Bytes and pictures programs give in sections: copied out (the program
  may close its section), with the length and sizes checked before
  anything is read. A picture is DataFormatBgra: its width and height
  (32 bits each, little endian), then its pixels a line after another
  (blue, green, red, alpha: a $AARRGGBB word each, straight alpha).
}
unit Server.PictureSections;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Drawing.Surfaces;

{ Length bytes of Section, at most Limit (False: none, or too many);
  the section is closed either way. }
function ReadSectionBytes(Section: Int64; Length, Limit: LongInt; out Data: TBytes): Boolean;
{ A picture of Data, each side 1 to MaximumSide; False if malformed. The
  surface is the caller's to free. }
function PictureFromBytes(const Data: TBytes; MaximumSide: LongInt; out Picture: TSurface): Boolean;
{ A copy of Source as DataFormatBgra's pixels in a new section (the
  caller sends and closes it); -1 if none could be made. }
function SectionOfPixels(const Source: TSurface): Int64;

implementation

uses
  Sys.Objects;

function ReadSectionBytes(Section: Int64; Length, Limit: LongInt; out Data: TBytes): Boolean;
var
  Bytes: Pointer;
begin
  Data := nil;
  Result := False;
  if Section < 0 then
    Exit;
  if (Length > 0) and (Length <= Limit) then
  begin
    Bytes := MapSection(Section, 0, QWord(Length));
    if Bytes <> nil then
    begin
      SetLength(Data, Length);
      Move(Bytes^, Data[0], Length);
      UnmapSection(Bytes);
      Result := True;
    end;
  end;
  CloseHandle(Section);
end;

function ReadLongWord(const Data: TBytes; Offset: LongInt): LongWord;
begin
  Result := LongWord(Data[Offset]) or (LongWord(Data[Offset + 1]) shl 8) or (LongWord(Data[Offset + 2]) shl 16) or
    (LongWord(Data[Offset + 3]) shl 24);
end;

function PictureFromBytes(const Data: TBytes; MaximumSide: LongInt; out Picture: TSurface): Boolean;
var
  Width: LongWord;
  Height: LongWord;
  Index: LongInt;
begin
  Result := False;
  FillChar(Picture, SizeOf(Picture), 0);
  if Length(Data) < 8 then
    Exit;
  Width := ReadLongWord(Data, 0);
  Height := ReadLongWord(Data, 4);
  if (Width < 1) or (Height < 1) or (Width > LongWord(MaximumSide)) or (Height > LongWord(MaximumSide)) or
     (QWord(Length(Data)) < 8 + QWord(Width) * Height * 4) then
    Exit;
  if not CreateSurface(Picture, Width, Height, 0) then
    Exit;
  for Index := 0 to LongInt(Width * Height) - 1 do
    SurfaceLine(Picture, Index div LongInt(Width))[Index mod LongInt(Width)] := ReadLongWord(Data, 8 + Index * 4);
  Result := True;
end;

function SectionOfPixels(const Source: TSurface): Int64;
var
  Bytes: PLongWord;
  Line: LongInt;
begin
  Result := -1;
  if (Source.Pixels = nil) or (Source.Width < 1) or (Source.Height < 1) then
    Exit;
  Result := CreateSection(QWord(Source.Width) * Source.Height * 4);
  if Result < 0 then
    Exit;
  Bytes := MapSection(Result, 0, QWord(Source.Width) * Source.Height * 4);
  if Bytes = nil then
  begin
    CloseHandle(Result);
    Exit(-1);
  end;
  for Line := 0 to Source.Height - 1 do
    Move(SurfaceLine(Source, Line)^, (Bytes + PtrInt(Line) * Source.Width)^, Source.Width * 4);
  UnmapSection(Bytes);
end;

end.
