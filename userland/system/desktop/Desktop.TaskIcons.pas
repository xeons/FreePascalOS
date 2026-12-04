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
  The icons of the other programs' windows, for their taskbar buttons.

  The display server tells the shell each window's icon version
  (Desktop.WindowList); when it is new the icon is asked for
  (Windowing.WindowIcons): a name of the icon theme is drawn from the
  theme's file at whatever size a button wants (Controls.IconTheme,
  which takes the file's entry of that size); a window's own pictures
  are asked for at both sizes the taskbar's buttons use (16 and 32
  units at the display scale: the server gives the program's picture
  nearest each), and drawn as they are at those sizes, else shrunk from
  the nearest larger one (made once for each size).
}
unit Desktop.TaskIcons;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Rectangles,
  Drawing.Canvas;

{ Asks for window WindowId's icon if Version is not the one known;
  True if what is known changed. }
function UpdateTaskIcon(WindowId, Version: LongWord): Boolean;
procedure ForgetTaskIcon(WindowId: LongWord);
{ How the icon is said in the shell's log: its theme name, "pictures",
  or "none". }
function TaskIconDescription(WindowId: LongWord): string;
{ Draws window WindowId's icon in Box (a square); False (and nothing
  drawn) if it has none. }
function DrawTaskIcon(const Canvas: TCanvas; WindowId: LongWord; const Box: TRectangle): Boolean;

implementation

uses
  SysUtils,
  Drawing.Colors,
  Image.Model,
  Image.Surfaces,
  Image.Resampling,
  Windowing.Protocol,
  Windowing.Connection,
  Windowing.WindowIcons,
  Controls.IconTheme,
  Controls.WindowIcons;

const
  { The sizes the pictures are asked for, logical units: a small and a
    large taskbar button's icon. }
  SmallIconLogicalSize = 16;
  LargeIconLogicalSize = 32;

type
  TTaskIcon = class
  public
    WindowId: LongWord;
    Version: LongWord;
    Flags: LongWord;
    Name: string;
    { The window's own pictures at the small and the large size, as the
      server made them; and the last other size made of them. }
    Picture: TImage;
    LargePicture: TImage;
    Sized: TImage;
    destructor Destroy; override;
  end;

var
  Icons: array of TTaskIcon;

destructor TTaskIcon.Destroy;
begin
  Picture.Free;
  LargePicture.Free;
  Sized.Free;
  inherited Destroy;
end;

function IndexOfIcon(WindowId: LongWord): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to High(Icons) do
    if Icons[Index].WindowId = WindowId then
      Exit(Index);
  Result := -1;
end;

function IconOf(WindowId: LongWord): TTaskIcon;
var
  Index: LongInt;
begin
  Index := IndexOfIcon(WindowId);
  if Index < 0 then
    Result := nil
  else
    Result := Icons[Index];
end;

procedure TakeDescription(Icon: TTaskIcon; const Described: TDescribedIcon);
begin
  FreeAndNil(Icon.Picture);
  FreeAndNil(Icon.LargePicture);
  FreeAndNil(Icon.Sized);
  Icon.Flags := Described.Flags;
  Icon.Name := Described.Name;
  if (Described.Flags and WindowIconPictures) <> 0 then
    Icon.Picture := ImageOfIconPicture(Described.Picture);
end;

function UpdateTaskIcon(WindowId, Version: LongWord): Boolean;
var
  Icon: TTaskIcon;
  Described: TDescribedIcon;
begin
  Icon := IconOf(WindowId);
  if (Icon <> nil) and (Icon.Version = Version) then
    Exit(False);
  if Icon = nil then
  begin
    Icon := TTaskIcon.Create;
    Icon.WindowId := WindowId;
    Insert(Icon, Icons, Length(Icons));
  end;
  Icon.Version := Version;
  if Version = 0 then
  begin
    Described := Default(TDescribedIcon);
    TakeDescription(Icon, Described);
    Exit(True);
  end;
  if DescribeWindowIcon(WindowId, Scaled(SmallIconLogicalSize), Described) then
  begin
    TakeDescription(Icon, Described);
    if ((Described.Flags and WindowIconPictures) <> 0) and
       DescribeWindowIcon(WindowId, Scaled(LargeIconLogicalSize), Described) and
       ((Described.Flags and WindowIconPictures) <> 0) then
      Icon.LargePicture := ImageOfIconPicture(Described.Picture);
  end
  else
    { Asked again with the next change. }
    Icon.Version := 0;
  Result := True;
end;

procedure ForgetTaskIcon(WindowId: LongWord);
var
  Index: LongInt;
begin
  Index := IndexOfIcon(WindowId);
  if Index < 0 then
    Exit;
  Icons[Index].Free;
  Delete(Icons, Index, 1);
end;

function TaskIconDescription(WindowId: LongWord): string;
var
  Icon: TTaskIcon;
begin
  Icon := IconOf(WindowId);
  if (Icon = nil) or (Icon.Flags = 0) then
    Result := 'none'
  else if (Icon.Flags and WindowIconNamed) <> 0 then
    Result := Icon.Name
  else
    Result := 'pictures';
end;

function IsSquareOf(Picture: TImage; Side: LongInt): Boolean;
begin
  Result := (Picture <> nil) and (Picture.Width = Side) and (Picture.Height = Side);
end;

{ Of First and Second (either may be nil), the smaller of those at
  least Side across, else the larger. }
function NearestPicture(First, Second: TImage; Side: LongInt): TImage;
begin
  if Second = nil then
    Exit(First);
  if First = nil then
    Exit(Second);
  if (First.Width >= Side) and ((Second.Width < Side) or (First.Width <= Second.Width)) then
    Exit(First);
  if Second.Width >= Side then
    Exit(Second);
  if First.Width >= Second.Width then
    Result := First
  else
    Result := Second;
end;

{ The window's pictures at Side x Side pixels: one the server gave of
  that size, else made from the nearest larger one. }
function PictureAt(Icon: TTaskIcon; Side: LongInt): TImage;
var
  Source: TImage;
begin
  Result := nil;
  if (Icon.Picture = nil) or (Side < 1) then
    Exit;
  if IsSquareOf(Icon.Picture, Side) then
    Exit(Icon.Picture);
  if IsSquareOf(Icon.LargePicture, Side) then
    Exit(Icon.LargePicture);
  Source := NearestPicture(Icon.Picture, Icon.LargePicture, Side);
  if not IsSquareOf(Icon.Sized, Side) then
  begin
    FreeAndNil(Icon.Sized);
    Icon.Sized := ResampleImage(Source, Side, Side, ResamplingMitchell);
  end;
  Result := Icon.Sized;
end;

function DrawTaskIcon(const Canvas: TCanvas; WindowId: LongWord; const Box: TRectangle): Boolean;
var
  Icon: TTaskIcon;
  Side: LongInt;
  Picture: TImage;
begin
  Result := False;
  Icon := IconOf(WindowId);
  if (Icon = nil) or (Icon.Flags = 0) then
    Exit;
  if (Icon.Flags and WindowIconNamed) <> 0 then
    Exit(DrawThemeIcon(Canvas, Icon.Name, Box));
  Side := RectangleWidth(Box);
  if RectangleHeight(Box) < Side then
    Side := RectangleHeight(Box);
  Picture := PictureAt(Icon, Side);
  if Picture = nil then
    Exit;
  DrawSurface(Canvas, ImageSurface(Picture), MakeRectangle(0, 0, Picture.Width, Picture.Height), Box.Left, Box.Top,
    True, AlphaOpaque);
  Result := True;
end;

end.
