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
  A decoded PDF image (ISO 32000-1, 8.9): premultiplied $AARRGGBB
  pixels, row 0 at the top of the image (image space y = 1), and the
  smaller copies (mipmap levels) drawing makes when it shrinks an image
  a lot, built once on first need and kept with the image.
}
unit Pdf.ImageModel;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils;

type
  TImageLevel = record
    Width: LongInt;
    Height: LongInt;
    Pixels: array of LongWord;
  end;

  TPdfImage = class
  private
    FLevels: array of TImageLevel;
    FLevelLock: TRTLCriticalSection;
    procedure BuildLevels;
  public
    Width: LongInt;
    Height: LongInt;
    { Premultiplied $AARRGGBB, row 0 the top, Width * Height entries. }
    Pixels: array of LongWord;
    { An /ImageMask: Pixels hold only alpha; drawing paints the fill colour. }
    IsStencil: Boolean;
    Interpolate: Boolean;
    constructor Create(ImageWidth, ImageHeight: LongInt);
    destructor Destroy; override;
    { Level 0 is the image itself, each next one half the size (rounded
      up) by averaging 2 x 2 pixels, down to 1 x 1. }
    function LevelCount: LongInt;
    procedure GetLevel(Index: LongInt; out Level: TImageLevel);
  end;

implementation

constructor TPdfImage.Create(ImageWidth, ImageHeight: LongInt);
begin
  inherited Create;
  InitCriticalSection(FLevelLock);
  Width := ImageWidth;
  Height := ImageHeight;
  SetLength(Pixels, SizeInt(Width) * Height);
end;

destructor TPdfImage.Destroy;
begin
  DoneCriticalSection(FLevelLock);
  inherited Destroy;
end;

{ One level from the one above: each pixel the average of up to 2 x 2. }
procedure HalveLevel(const Source: TImageLevel; out Target: TImageLevel);
var
  X, Y, SourceX, SourceY, NextX, NextY: LongInt;
  First, Second, Third, Fourth: LongWord;

  function Average(Shift: LongInt): LongWord;
  begin
    Result := ((((First shr Shift) and $FF) + ((Second shr Shift) and $FF) + ((Third shr Shift) and $FF) +
      ((Fourth shr Shift) and $FF) + 2) shr 2) shl Shift;
  end;

begin
  Target.Width := (Source.Width + 1) div 2;
  Target.Height := (Source.Height + 1) div 2;
  Target.Pixels := nil;
  SetLength(Target.Pixels, SizeInt(Target.Width) * Target.Height);
  for Y := 0 to Target.Height - 1 do
  begin
    SourceY := 2 * Y;
    NextY := SourceY + 1;
    if NextY >= Source.Height then
      NextY := SourceY;
    for X := 0 to Target.Width - 1 do
    begin
      SourceX := 2 * X;
      NextX := SourceX + 1;
      if NextX >= Source.Width then
        NextX := SourceX;
      First := Source.Pixels[SizeInt(SourceY) * Source.Width + SourceX];
      Second := Source.Pixels[SizeInt(SourceY) * Source.Width + NextX];
      Third := Source.Pixels[SizeInt(NextY) * Source.Width + SourceX];
      Fourth := Source.Pixels[SizeInt(NextY) * Source.Width + NextX];
      Target.Pixels[SizeInt(Y) * Target.Width + X] := Average(24) or Average(16) or Average(8) or Average(0);
    end;
  end;
end;

procedure TPdfImage.BuildLevels;
var
  Count: LongInt;
begin
  SetLength(FLevels, 1);
  FLevels[0].Width := Width;
  FLevels[0].Height := Height;
  FLevels[0].Pixels := Pixels;
  Count := 1;
  while (FLevels[Count - 1].Width > 1) or (FLevels[Count - 1].Height > 1) do
  begin
    SetLength(FLevels, Count + 1);
    HalveLevel(FLevels[Count - 1], FLevels[Count]);
    Inc(Count);
  end;
end;

function TPdfImage.LevelCount: LongInt;
begin
  EnterCriticalSection(FLevelLock);
  try
    if Length(FLevels) = 0 then
      BuildLevels;
    Result := Length(FLevels);
  finally
    LeaveCriticalSection(FLevelLock);
  end;
end;

procedure TPdfImage.GetLevel(Index: LongInt; out Level: TImageLevel);
begin
  if Index <= 0 then
  begin
    Level.Width := Width;
    Level.Height := Height;
    Level.Pixels := Pixels;
    Exit;
  end;
  EnterCriticalSection(FLevelLock);
  try
    if Length(FLevels) = 0 then
      BuildLevels;
    if Index < 0 then
      Index := 0;
    if Index > High(FLevels) then
      Index := High(FLevels);
    Level := FLevels[Index];
  finally
    LeaveCriticalSection(FLevelLock);
  end;
end;

end.
