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
  Requests that carry bytes to the display server in a section (a
  pointer's picture, a notification icon's, a window's shape), and
  pictures read back from the sections the server answers with.

  A picture travels as DataFormatBgra: its width and height (32 bits
  each, little endian), then its pixels ($AARRGGBB words, straight
  alpha) a line after another.
}
unit Windowing.SectionRequests;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Windowing.Protocol,
  Windowing.WindowIcons;

{ Sends Message with Data in a new section (Message.Width set to its
  length); False if no section could be made or there is no server. }
function SendRequestWithBytes(var Message: TWindowMessage; const Data: TBytes): Boolean;
{ Picture as DataFormatBgra's bytes (nil if it is empty). }
function EncodeBgraPicture(const Picture: TIconPicture): TBytes;
{ Width x Height pixels out of Section (closed here). }
function ReadPictureSection(Section: Int64; Width, Height: LongInt): TIconPicture;

implementation

uses
  Abi.SystemCalls,
  Sys.Objects,
  Windowing.Connection;

function SendRequestWithBytes(var Message: TWindowMessage; const Data: TBytes): Boolean;
var
  Section: Int64;
  Bytes: Pointer;
begin
  Result := False;
  if not IsConnected or (Length(Data) = 0) then
    Exit;
  Section := CreateSection(Length(Data));
  if Section < 0 then
    Exit;
  Bytes := MapSection(Section, 0, Length(Data));
  if Bytes = nil then
  begin
    CloseHandle(Section);
    Exit;
  end;
  Move(Data[0], Bytes^, Length(Data));
  UnmapSection(Bytes);
  Message.Width := Length(Data);
  { The server takes a reference of its own. }
  SendRequest(Message, Section);
  CloseHandle(Section);
  Result := True;
end;

procedure PutLongWord(var Data: TBytes; Offset: LongInt; Value: LongWord);
begin
  Data[Offset] := Byte(Value and $FF);
  Data[Offset + 1] := Byte((Value shr 8) and $FF);
  Data[Offset + 2] := Byte((Value shr 16) and $FF);
  Data[Offset + 3] := Byte((Value shr 24) and $FF);
end;

function EncodeBgraPicture(const Picture: TIconPicture): TBytes;
var
  Index: LongInt;
begin
  Result := nil;
  if (Picture.Width < 1) or (Picture.Height < 1) or (Length(Picture.Pixels) < Picture.Width * Picture.Height) then
    Exit;
  SetLength(Result, 8 + Picture.Width * Picture.Height * 4);
  PutLongWord(Result, 0, Picture.Width);
  PutLongWord(Result, 4, Picture.Height);
  for Index := 0 to Picture.Width * Picture.Height - 1 do
    PutLongWord(Result, 8 + Index * 4, Picture.Pixels[Index]);
end;

function ReadPictureSection(Section: Int64; Width, Height: LongInt): TIconPicture;
var
  Bytes: Pointer;
begin
  Result.Width := 0;
  Result.Height := 0;
  Result.Pixels := nil;
  if Section < 0 then
    Exit;
  if (Width > 0) and (Height > 0) and (Width <= 4096) and (Height <= 4096) then
  begin
    Bytes := MapSection(Section, 0, QWord(Width) * Height * 4);
    if Bytes <> nil then
    begin
      Result.Width := Width;
      Result.Height := Height;
      SetLength(Result.Pixels, Width * Height);
      Move(Bytes^, Result.Pixels[0], Width * Height * 4);
      UnmapSection(Bytes);
    end;
  end;
  CloseHandle(Section);
end;

end.
