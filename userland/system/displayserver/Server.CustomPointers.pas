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
  Pointer shapes whose pictures programs give (RequestCreatePointerPicture):
  each is a shape number from PointerCustomFirst, used by the program's
  windows like any built-in shape (RequestSetPointerShape, pointer
  areas), drawn as given (no scaling: a program gives the size it wants
  for its display), its hotspot where the program said. A shape goes
  when its program asks (RequestDestroyPointerPicture) or ends; a window
  still naming it then shows the arrow.
}
unit Server.CustomPointers;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Surfaces,
  Server.Clients;

{ Whether Shape is a built-in shape or a custom one that exists. }
function IsKnownPointerShape(Shape: LongWord): Boolean;
{ A custom shape's picture and hotspot; False if Shape is none. }
function CustomPointerPicture(Shape: LongWord; out Picture: TSurface; out HotspotX, HotspotY: LongInt): Boolean;
{ RequestCreatePointerPicture (Section: closed here) and
  RequestDestroyPointerPicture. }
procedure CreatePointerPicture(Client: TClient; Section: Int64; Length, HotspotX, HotspotY: LongInt);
procedure DestroyPointerPicture(Client: TClient; Shape: LongWord);
procedure ForgetClientPointers(Client: TClient);
{ A number that changes whenever the custom Shape gets a new picture
  (for the device's cursor, Server.PointerPresenting). }
function CustomPointerKey(Shape: LongWord): LongWord;

implementation

uses
  SysUtils,
  Windowing.Protocol,
  Server.PictureSections;

type
  TCustomPointer = record
    Client: TClient;
    Picture: TSurface;
    HotspotX: LongInt;
    HotspotY: LongInt;
    Generation: LongWord;
  end;

var
  Pointers: array[0..MaximumPointerPictures - 1] of TCustomPointer;
  Generations: LongWord;

function CustomPointerKey(Shape: LongWord): LongWord;
begin
  Result := 0;
  if (Shape >= PointerCustomFirst) and (Shape < PointerCustomFirst + MaximumPointerPictures) then
    Result := Pointers[Shape - PointerCustomFirst].Generation;
end;

function IsKnownPointerShape(Shape: LongWord): Boolean;
begin
  if Shape < PointerShapeCount then
    Exit(True);
  Result := (Shape >= PointerCustomFirst) and (Shape < PointerCustomFirst + MaximumPointerPictures) and
    (Pointers[Shape - PointerCustomFirst].Client <> nil);
end;

function CustomPointerPicture(Shape: LongWord; out Picture: TSurface; out HotspotX, HotspotY: LongInt): Boolean;
begin
  Result := (Shape >= PointerCustomFirst) and IsKnownPointerShape(Shape);
  if not Result then
    Exit;
  Picture := Pointers[Shape - PointerCustomFirst].Picture;
  HotspotX := Pointers[Shape - PointerCustomFirst].HotspotX;
  HotspotY := Pointers[Shape - PointerCustomFirst].HotspotY;
end;

procedure Answer(Client: TClient; Shape: LongWord);
var
  Message: TWindowMessage;
begin
  Message := NewMessage(EventPointerPictureCreated, 0);
  Message.Code := Shape;
  SendToClient(Client, Message);
end;

procedure CreatePointerPicture(Client: TClient; Section: Int64; Length, HotspotX, HotspotY: LongInt);
var
  Data: TBytes;
  Picture: TSurface;
  Index: LongInt;
begin
  if not ReadSectionBytes(Section, Length, 8 + MaximumPointerPictureSide * MaximumPointerPictureSide * 4, Data) or
     not PictureFromBytes(Data, MaximumPointerPictureSide, Picture) then
  begin
    Answer(Client, 0);
    Exit;
  end;
  if (HotspotX < 0) or (HotspotX >= Picture.Width) then
    HotspotX := 0;
  if (HotspotY < 0) or (HotspotY >= Picture.Height) then
    HotspotY := 0;
  for Index := 0 to High(Pointers) do
    if Pointers[Index].Client = nil then
    begin
      Pointers[Index].Client := Client;
      Pointers[Index].Picture := Picture;
      Pointers[Index].HotspotX := HotspotX;
      Pointers[Index].HotspotY := HotspotY;
      Inc(Generations);
      Pointers[Index].Generation := Generations;
      Answer(Client, PointerCustomFirst + LongWord(Index));
      Exit;
    end;
  FreeSurface(Picture);
  Answer(Client, 0);
end;

procedure Forget(Index: LongInt);
begin
  FreeSurface(Pointers[Index].Picture);
  Pointers[Index].Client := nil;
end;

procedure DestroyPointerPicture(Client: TClient; Shape: LongWord);
begin
  if (Shape >= PointerCustomFirst) and IsKnownPointerShape(Shape) and
     (Pointers[Shape - PointerCustomFirst].Client = Client) then
    Forget(Shape - PointerCustomFirst);
end;

procedure ForgetClientPointers(Client: TClient);
var
  Index: LongInt;
begin
  for Index := 0 to High(Pointers) do
    if Pointers[Index].Client = Client then
      Forget(Index);
end;

end.
