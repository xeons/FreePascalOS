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
  @font-face faces declared but not loaded (CSS Fonts 4 section 4.8,
  "font load events": a face loads when text is laid out with it). The
  document's font loader declares each face of its sheets here
  (through the layout sink) with what starts its fetch; layout, when it
  picks a font for a font-family list (Web.Text.FontInstances), starts
  the declared faces of the first family that has some - the ones
  nearest the wanted weight and slant whose unicode-range covers the
  text (Latin text first; a character no loaded subset has starts the
  subset that covers it). A started face stays listed, marked, until
  its loader forgets it, so a nearer face on its way keeps a farther
  one from starting; its bytes reach the font library as before
  (FontLoaded) and layout runs again.

  The list is the process's, like the font library; the page thread
  alone uses it, but it is locked anyway.
}
unit Web.Text.LazyFaces;

{$mode objfpc}
{$H+}

interface

uses
  Web.Text.UnicodeRanges;

type
  TLazyFaceStart = procedure of object;

{ Family lowercase; Owner identifies the face (ForgetLazyFace). }
procedure DeclareLazyFace(const Family: string; Weight: Integer; Italic: Boolean;
  const Ranges: TUnicodeRangeArray; Owner: TObject; Start: TLazyFaceStart);
procedure ForgetLazyFace(Owner: TObject);
function HasLazyFaces(const Family: string): Boolean;
{ Starts the declared faces of Family wanted for CodePoint in Weight and
  Italic (CodePoint 0: Latin text, or the nearest face when no face
  covers Latin), unless the family's loaded face is as near
  (LoadedWeight, LoadedItalic; HasLoaded False when it has none). True
  when one started. }
function StartLazyFaces(const Family: string; Weight: Integer; Italic: Boolean; CodePoint: LongWord;
  HasLoaded: Boolean = False; LoadedWeight: Integer = 0; LoadedItalic: Boolean = False): Boolean;
function LazyFaceCount: Integer;

implementation

uses
  SysUtils;

type
  TLazyFace = record
    Family: string;
    Weight: Integer;
    Italic: Boolean;
    Ranges: TUnicodeRangeArray;
    Owner: TObject;
    Start: TLazyFaceStart;
    Started: Boolean;
  end;

var
  Faces: array of TLazyFace;
  FaceCount: Integer;
  Lock: TRTLCriticalSection;

procedure DeclareLazyFace(const Family: string; Weight: Integer; Italic: Boolean;
  const Ranges: TUnicodeRangeArray; Owner: TObject; Start: TLazyFaceStart);
begin
  EnterCriticalSection(Lock);
  try
    if FaceCount = Length(Faces) then
      SetLength(Faces, FaceCount * 2 + 8);
    Faces[FaceCount].Family := Family;
    Faces[FaceCount].Weight := Weight;
    Faces[FaceCount].Italic := Italic;
    Faces[FaceCount].Ranges := Ranges;
    Faces[FaceCount].Owner := Owner;
    Faces[FaceCount].Start := Start;
    Faces[FaceCount].Started := False;
    Inc(FaceCount);
  finally
    LeaveCriticalSection(Lock);
  end;
end;

procedure RemoveAt(Index: Integer);
begin
  Faces[Index] := Faces[FaceCount - 1];
  Faces[FaceCount - 1] := Default(TLazyFace);
  Dec(FaceCount);
end;

procedure ForgetLazyFace(Owner: TObject);
var
  Index: Integer;
begin
  EnterCriticalSection(Lock);
  try
    for Index := FaceCount - 1 downto 0 do
      if Faces[Index].Owner = Owner then
        RemoveAt(Index);
  finally
    LeaveCriticalSection(Lock);
  end;
end;

function HasLazyFaces(const Family: string): Boolean;
var
  Index: Integer;
begin
  Result := False;
  if FaceCount = 0 then
    Exit;
  EnterCriticalSection(Lock);
  try
    for Index := 0 to FaceCount - 1 do
      if (Faces[Index].Family = Family) and not Faces[Index].Started then
        Exit(True);
  finally
    LeaveCriticalSection(Lock);
  end;
end;

{ As the font library's matching: lighter faces first up to 500, heavier
  ones above, the slant above all. }
function Distance(constref Face: TLazyFace; Weight: Integer; Italic: Boolean): Integer;
begin
  Result := Abs(Face.Weight - Weight);
  if (Weight <= 500) and (Face.Weight > Weight) then
    Inc(Result, 50);
  if (Weight > 500) and (Face.Weight < Weight) then
    Inc(Result, 50);
  if Face.Italic <> Italic then
    Inc(Result, 1000);
end;

function StartLazyFaces(const Family: string; Weight: Integer; Italic: Boolean; CodePoint: LongWord;
  HasLoaded: Boolean; LoadedWeight: Integer; LoadedItalic: Boolean): Boolean;
var
  Loaded: TLazyFace;
  Index, Best, Count: Integer;
  Wanted: LongWord;
  Starts: array of TLazyFaceStart;
  AnyCovers: Boolean;
begin
  Result := False;
  if FaceCount = 0 then
    Exit;
  Starts := nil;
  Count := 0;
  EnterCriticalSection(Lock);
  try
    Wanted := CodePoint;
    if Wanted = 0 then
      Wanted := Ord('a');
    AnyCovers := False;
    for Index := 0 to FaceCount - 1 do
      if (Faces[Index].Family = Family) and RangesCover(Faces[Index].Ranges, Wanted) then
        AnyCovers := True;
    { Latin text in a family with no Latin subset: its nearest face. }
    if not AnyCovers and (CodePoint <> 0) then
      Exit;
    Best := MaxInt;
    for Index := 0 to FaceCount - 1 do
      if (Faces[Index].Family = Family) and (not AnyCovers or RangesCover(Faces[Index].Ranges, Wanted)) and
         (Distance(Faces[Index], Weight, Italic) < Best) then
        Best := Distance(Faces[Index], Weight, Italic);
    if HasLoaded then
    begin
      Loaded := Default(TLazyFace);
      Loaded.Weight := LoadedWeight;
      Loaded.Italic := LoadedItalic;
      if Distance(Loaded, Weight, Italic) <= Best then
        Exit;
    end;
    for Index := 0 to FaceCount - 1 do
      if (Faces[Index].Family = Family) and not Faces[Index].Started and
         (not AnyCovers or RangesCover(Faces[Index].Ranges, Wanted)) and
         (Distance(Faces[Index], Weight, Italic) = Best) then
      begin
        SetLength(Starts, Count + 1);
        Starts[Count] := Faces[Index].Start;
        Inc(Count);
        Faces[Index].Started := True;
      end;
  finally
    LeaveCriticalSection(Lock);
  end;
  for Index := 0 to Count - 1 do
    Starts[Index]();
  Result := Count > 0;
end;

function LazyFaceCount: Integer;
begin
  Result := FaceCount;
end;

initialization
  InitCriticalSection(Lock);
finalization
  Faces := nil;
  DoneCriticalSection(Lock);
end.
