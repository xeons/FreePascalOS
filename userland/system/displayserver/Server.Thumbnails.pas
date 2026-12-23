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
  Window thumbnails: a window's client area shrunk to fit a box, for
  the shell's previews over its taskbar buttons, its window switcher
  and its overview of the desktops (RequestDescribeWindowThumbnail,
  answered by EventWindowThumbnail).

  The picture is made from the window's surface as its program last
  drew it, whatever covers the window or wherever it is (minimized, on
  another virtual desktop), so a preview shows what the window holds.
  Each picture pixel is the average of the surface pixels it covers (a
  box filter), its sides in the window's proportion; it travels in a
  section of its own, as a window icon's picture does. The shell asks
  again while it shows one, which keeps a preview live.
}
unit Server.Thumbnails;

{$mode objfpc}
{$H+}

interface

uses
  Windowing.Protocol,
  Server.Clients,
  Server.Windows;

{ Sends Client the thumbnail of Window (one it may list), at most
  MaximumWidth x MaximumHeight pixels. }
procedure DescribeThumbnail(Client: TClient; Window: TServerWindow; MaximumWidth, MaximumHeight: LongInt);

implementation

uses
  Abi.SystemCalls,
  Sys.Objects,
  Drawing.Surfaces,
  Server.WindowList,
  Server.SurfaceScaling;

const
  { The largest side asked for: a screen's worth. }
  LargestSide = 4096;

{ The size Width x Height takes to fit MaximumWidth x MaximumHeight in
  proportion (never larger than it is, never nothing). }
procedure FitSize(Width, Height, MaximumWidth, MaximumHeight: LongInt; out FitWidth, FitHeight: LongInt);
begin
  FitWidth := Width;
  FitHeight := Height;
  if FitWidth > MaximumWidth then
  begin
    FitHeight := Int64(FitHeight) * MaximumWidth div FitWidth;
    FitWidth := MaximumWidth;
  end;
  if FitHeight > MaximumHeight then
  begin
    FitWidth := Int64(FitWidth) * MaximumHeight div FitHeight;
    FitHeight := MaximumHeight;
  end;
  if FitWidth < 1 then
    FitWidth := 1;
  if FitHeight < 1 then
    FitHeight := 1;
end;

{ Shrinks Source into Target (Width x Height pixels, opaque), each pixel
  the average of the source pixels under it. }
procedure ShrinkInto(const Source: TSurface; Target: PLongWord; Width, Height: LongInt);
var
  X: LongInt;
  Y: LongInt;
  SourceX: LongInt;
  SourceY: LongInt;
  Left: LongInt;
  Right: LongInt;
  Top: LongInt;
  Bottom: LongInt;
  Pixel: LongWord;
  Red: QWord;
  Green: QWord;
  Blue: QWord;
  Count: QWord;
begin
  for Y := 0 to Height - 1 do
  begin
    Top := Int64(Y) * Source.Height div Height;
    Bottom := Int64(Y + 1) * Source.Height div Height;
    if Bottom <= Top then
      Bottom := Top + 1;
    for X := 0 to Width - 1 do
    begin
      Left := Int64(X) * Source.Width div Width;
      Right := Int64(X + 1) * Source.Width div Width;
      if Right <= Left then
        Right := Left + 1;
      Red := 0;
      Green := 0;
      Blue := 0;
      Count := 0;
      for SourceY := Top to Bottom - 1 do
        for SourceX := Left to Right - 1 do
        begin
          Pixel := Source.Pixels[SourceY * Source.Stride + SourceX];
          Inc(Red, (Pixel shr 16) and $FF);
          Inc(Green, (Pixel shr 8) and $FF);
          Inc(Blue, Pixel and $FF);
          Inc(Count);
        end;
      Target[Y * Width + X] := $FF000000 or ((Red div Count) shl 16) or ((Green div Count) shl 8) or (Blue div Count);
    end;
  end;
end;

procedure DescribeThumbnail(Client: TClient; Window: TServerWindow; MaximumWidth, MaximumHeight: LongInt);
var
  Reply: TWindowMessage;
  Width: LongInt;
  Height: LongInt;
  ByteCount: QWord;
  Section: Int64;
  Pixels: Pointer;
  Picture: TSurface;
begin
  if (Window = nil) or not MayListWindow(Client, Window) then
  begin
    Reply := NewMessage(EventWindowThumbnail, 0);
    SendToClient(Client, Reply);
    Exit;
  end;
  Reply := NewMessage(EventWindowThumbnail, Window.Id);
  { A scaled surface's picture is what the window shows. }
  Picture := ShownPicture(Window);
  if (Picture.Pixels = nil) or (MaximumWidth < 1) or (MaximumHeight < 1) then
  begin
    SendToClient(Client, Reply);
    Exit;
  end;
  if MaximumWidth > LargestSide then
    MaximumWidth := LargestSide;
  if MaximumHeight > LargestSide then
    MaximumHeight := LargestSide;
  FitSize(Picture.Width, Picture.Height, MaximumWidth, MaximumHeight, Width, Height);
  ByteCount := QWord(Width) * QWord(Height) * 4;
  Section := CreateSection(ByteCount);
  if Section < 0 then
  begin
    SendToClient(Client, Reply);
    Exit;
  end;
  Pixels := MapSection(Section, 0, ByteCount);
  if Pixels = nil then
  begin
    CloseHandle(Section);
    SendToClient(Client, Reply);
    Exit;
  end;
  ShrinkInto(Picture, PLongWord(Pixels), Width, Height);
  UnmapSection(Pixels);
  Reply.Width := Width;
  Reply.Height := Height;
  SendMessage(Client.Channel, @Reply, SizeOf(Reply), [Section]);
  CloseHandle(Section);
end;

end.
