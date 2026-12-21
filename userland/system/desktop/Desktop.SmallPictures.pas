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
  The taskbar's small pictures: the Start button's mark (a sunrise over
  a hill), the window shown on a task button, and the notification
  icons' pictures (information, a warning, a loudspeaker for the volume,
  crossed out when it is muted, an Ethernet socket for the wired
  network - dots of waiting while connecting, a warning sign without an
  address, grey with a red cross without a cable, grey without any
  adapter - the Wi-Fi fan, its bars the signal, the Bluetooth rune and
  the battery: a case filled to the tenth, a bolt across it while
  plugged in, red with a warning mark when low). The
  notification pictures are the icon theme's (status-sound-on,
  status-network-online...: Controls.IconTheme) when it has them, else
  drawn here with shapes on the design grid (Controls.PictureGrid),
  usually 16 logical units square; the picture numbers stay the
  protocol's. The battery is always drawn here (the theme's battery
  icons have five steps, not ten).
}
unit Desktop.SmallPictures;

{$mode objfpc}

interface

uses
  Drawing.Colors,
  Drawing.Rectangles,
  Drawing.Canvas;

procedure DrawStartMark(const Canvas: TCanvas; const Box: TRectangle);
{ The Start mark in one colour, for a button filled with the accent: a
  sun rising over the horizon with three rays above it. }
procedure DrawStartGlyph(const Canvas: TCanvas; const Box: TRectangle; Color: TColor);
procedure DrawTaskWindowMark(const Canvas: TCanvas; const Box: TRectangle);
{ Picture: NotificationPicture* (Windowing.Protocol); an unknown one is
  drawn as information. }
procedure DrawNotificationPicture(const Canvas: TCanvas; Picture: LongWord; const Box: TRectangle);
{ NotificationPictureBattery0 to NotificationPictureBatteryUnknown. }
function IsBatteryPicture(Picture: LongWord): Boolean;
{ The Wi-Fi fan with Bars (0-4) lit, in Lit and Unlit (on a selected
  row: white and a pale tint). }
procedure DrawWirelessSignal(const Canvas: TCanvas; Bars: Integer; const Box: TRectangle; Lit, Unlit: TColor);

implementation

uses
  SysUtils,
  Drawing.Rasterizer,
  Windowing.Protocol,
  Controls.PictureGrid,
  Controls.IconTheme;

const
  OutlineColor = $FF262A30;
  SunColor = $FFF5A623;
  HillColor = $FF2E7D5B;
  SkyColor = $FF2F6DB5;
  InformationColor = $FF2F6DB5;
  WarningColor = $FFF2C230;
  SpeakerColor = $FF4A5360;
  WaveColor = $FF2F6DB5;
  MutedColor = $FFC8323C;
  ScreenColor = $FF5B9BD5;
  ActivityColor = $FFF5A623;
  AbsentScreenColor = $FFB4B8BE;
  AbsentOutlineColor = $FF7A7E84;
  SocketColor = $FF1E232B;
  ContactColor = $FFF2C230;
  CaseColor = $FFF4F2EE;
  ChargeColor = $FF3DA35D;

procedure DrawStartMark(const Canvas: TCanvas; const Box: TRectangle);
var
  Grid: TPictureGrid;
begin
  Grid := GridFor(Box);
  DrawGridDisc(Canvas, Grid, 16, 16, 15, SkyColor);
  DrawGridDisc(Canvas, Grid, 16, 15, 7, SunColor);
  DrawGridPolygon(Canvas, Grid, [PrecisePoint(2.5, 21), PrecisePoint(9, 16.5), PrecisePoint(15, 19),
    PrecisePoint(22, 14.5), PrecisePoint(29.5, 20), PrecisePoint(27, 25.5), PrecisePoint(21, 29.5),
    PrecisePoint(11, 29.5), PrecisePoint(5, 25.5)], HillColor, ColorTransparent, 0);
  DrawGridRing(Canvas, Grid, 16, 16, 15, 1.6, OutlineColor);
end;

procedure DrawStartGlyph(const Canvas: TCanvas; const Box: TRectangle; Color: TColor);
const
  { The sun's half disc in points along its arc. }
  ArcSteps = 16;
  CenterX = 16;
  Horizon = 20;
  SunRadius = 8;
var
  Grid: TPictureGrid;
  Sun: array[0..ArcSteps] of TPrecisePoint;
  Step: LongInt;
  Angle: Double;
begin
  Grid := GridFor(Box);
  for Step := 0 to ArcSteps do
  begin
    Angle := Pi + Step * Pi / ArcSteps;
    Sun[Step] := PrecisePoint(CenterX + SunRadius * Cos(Angle), Horizon + SunRadius * Sin(Angle));
  end;
  DrawGridPolygon(Canvas, Grid, Sun, Color, ColorTransparent, 0);
  { The rays: up, and either side at an angle. }
  DrawGridLine(Canvas, Grid, 16, 3, 16, 7.5, 2.6, Color);
  DrawGridLine(Canvas, Grid, 5.5, 8, 8.5, 11, 2.6, Color);
  DrawGridLine(Canvas, Grid, 26.5, 8, 23.5, 11, 2.6, Color);
  { The horizon and a shorter line below it. }
  DrawGridLine(Canvas, Grid, 3, 23.5, 29, 23.5, 2.6, Color);
  DrawGridLine(Canvas, Grid, 9, 28, 23, 28, 2.6, Color);
end;

procedure DrawTaskWindowMark(const Canvas: TCanvas; const Box: TRectangle);
var
  Grid: TPictureGrid;
begin
  Grid := GridFor(Box);
  DrawRoundedBox(Canvas, Grid, 3, 5, 29, 27, 2, $FFF4F2EE, OutlineColor, 2);
  DrawRoundedBox(Canvas, Grid, 4, 6, 28, 12, 1, $FF1F4E79, ColorTransparent, 0);
end;

procedure DrawInformation(const Canvas: TCanvas; const Grid: TPictureGrid);
begin
  DrawGridDisc(Canvas, Grid, 16, 16, 14, InformationColor);
  DrawGridDisc(Canvas, Grid, 16, 9, 2.3, ColorWhite);
  DrawGridLine(Canvas, Grid, 16, 14, 16, 24, 4, ColorWhite);
end;

procedure DrawWarning(const Canvas: TCanvas; const Grid: TPictureGrid);
begin
  DrawGridPolygon(Canvas, Grid, [PrecisePoint(16, 2.5), PrecisePoint(30, 28.5), PrecisePoint(2, 28.5)],
    WarningColor, OutlineColor, 1.6);
  DrawGridLine(Canvas, Grid, 16, 11, 16, 19.5, 3.4, OutlineColor);
  DrawGridDisc(Canvas, Grid, 16, 24, 2, OutlineColor);
end;

procedure DrawVolume(const Canvas: TCanvas; const Grid: TPictureGrid);
begin
  DrawGridPolygon(Canvas, Grid, [PrecisePoint(3, 11), PrecisePoint(9, 11), PrecisePoint(16, 4),
    PrecisePoint(16, 28), PrecisePoint(9, 21), PrecisePoint(3, 21)], SpeakerColor, OutlineColor, 1.2);
  { The sound: two arcs, as short strokes bent round the speaker. }
  DrawGridLine(Canvas, Grid, 20, 11.5, 21.5, 16, 2.2, WaveColor);
  DrawGridLine(Canvas, Grid, 21.5, 16, 20, 20.5, 2.2, WaveColor);
  DrawGridLine(Canvas, Grid, 24, 7.5, 27, 16, 2.2, WaveColor);
  DrawGridLine(Canvas, Grid, 27, 16, 24, 24.5, 2.2, WaveColor);
end;

procedure DrawVolumeMuted(const Canvas: TCanvas; const Grid: TPictureGrid);
begin
  DrawGridPolygon(Canvas, Grid, [PrecisePoint(3, 11), PrecisePoint(9, 11), PrecisePoint(16, 4),
    PrecisePoint(16, 28), PrecisePoint(9, 21), PrecisePoint(3, 21)], SpeakerColor, OutlineColor, 1.2);
  { No sound: a red cross where the waves were. }
  DrawGridLine(Canvas, Grid, 20, 11, 29, 21, 2.6, MutedColor);
  DrawGridLine(Canvas, Grid, 29, 11, 20, 21, 2.6, MutedColor);
end;

{ An Ethernet socket seen from the front: a plate of Fill, the opening
  with its tab's notch below, four gold contacts along its top. }
procedure DrawSocket(const Canvas: TCanvas; const Grid: TPictureGrid; Fill, Outline: TColor);
var
  Contact: LongInt;
begin
  DrawRoundedBox(Canvas, Grid, 3, 3, 29, 29, 3, Fill, Outline, 1.6);
  DrawGridPolygon(Canvas, Grid, [PrecisePoint(7.5, 8), PrecisePoint(24.5, 8), PrecisePoint(24.5, 20),
    PrecisePoint(20, 20), PrecisePoint(20, 24.5), PrecisePoint(12, 24.5), PrecisePoint(12, 20),
    PrecisePoint(7.5, 20)], SocketColor, ColorTransparent, 0);
  for Contact := 0 to 3 do
    DrawGridLine(Canvas, Grid, 10.5 + Contact * 3.7, 9.5, 10.5 + Contact * 3.7, 13, 1.8, ContactColor);
end;

procedure DrawNetwork(const Canvas: TCanvas; const Grid: TPictureGrid);
begin
  DrawSocket(Canvas, Grid, ScreenColor, OutlineColor);
end;

procedure DrawNetworkConnecting(const Canvas: TCanvas; const Grid: TPictureGrid);
begin
  DrawSocket(Canvas, Grid, ScreenColor, OutlineColor);
  { Not linked yet: three dots of waiting in the free corner. }
  DrawGridDisc(Canvas, Grid, 22.5, 24, 1.7, ActivityColor);
  DrawGridDisc(Canvas, Grid, 26.5, 24, 1.7, ActivityColor);
  DrawGridDisc(Canvas, Grid, 30.3, 24, 1.7, ActivityColor);
end;

procedure DrawNetworkLimited(const Canvas: TCanvas; const Grid: TPictureGrid);
begin
  DrawSocket(Canvas, Grid, ScreenColor, OutlineColor);
  { A small warning sign in the corner: linked, but no address. }
  DrawGridPolygon(Canvas, Grid, [PrecisePoint(25, 16), PrecisePoint(31, 29.5), PrecisePoint(19, 29.5)], WarningColor,
    OutlineColor, 1.2);
  DrawGridLine(Canvas, Grid, 25, 20.5, 25, 25, 1.8, OutlineColor);
  DrawGridDisc(Canvas, Grid, 25, 27.3, 1.1, OutlineColor);
end;

procedure DrawNetworkNoLink(const Canvas: TCanvas; const Grid: TPictureGrid);
begin
  DrawSocket(Canvas, Grid, AbsentScreenColor, AbsentOutlineColor);
  { No cable: a red cross where nothing links them. }
  DrawGridLine(Canvas, Grid, 21, 18, 30, 28, 2.6, MutedColor);
  DrawGridLine(Canvas, Grid, 30, 18, 21, 28, 2.6, MutedColor);
end;

procedure DrawNetworkNone(const Canvas: TCanvas; const Grid: TPictureGrid);
begin
  DrawSocket(Canvas, Grid, AbsentScreenColor, AbsentOutlineColor);
end;

{ The Wi-Fi fan: a dot and three arcs above it, the first Bars of the
  four parts in Active, the rest in Idle. }
procedure DrawWirelessFan(const Canvas: TCanvas; const Grid: TPictureGrid; Bars: Integer; Active, Idle: TColor);
const
  Segments = 6;
var
  Arc, Step: Integer;
  Radius, Angle, NextAngle: Double;
  Color: TColor;
begin
  if Bars >= 1 then
    DrawGridDisc(Canvas, Grid, 16, 26, 2.6, Active)
  else
    DrawGridDisc(Canvas, Grid, 16, 26, 2.6, Idle);
  for Arc := 1 to 3 do
  begin
    Radius := 6.5 * Arc;
    if Bars > Arc then
      Color := Active
    else
      Color := Idle;
    for Step := 0 to Segments - 1 do
    begin
      Angle := Pi * (0.25 + 0.5 * Step / Segments);
      NextAngle := Pi * (0.25 + 0.5 * (Step + 1) / Segments);
      DrawGridLine(Canvas, Grid, 16 + Radius * Cos(Angle), 27 - Radius * Sin(Angle), 16 + Radius * Cos(NextAngle),
        27 - Radius * Sin(NextAngle), 2.8, Color);
    end;
  end;
end;

procedure DrawWireless(const Canvas: TCanvas; const Grid: TPictureGrid; Picture: LongWord);
begin
  case Picture of
    NotificationPictureWirelessOff:
      begin
        DrawWirelessFan(Canvas, Grid, 0, AbsentScreenColor, AbsentScreenColor);
        DrawGridLine(Canvas, Grid, 20, 18, 29, 28, 2.6, MutedColor);
        DrawGridLine(Canvas, Grid, 29, 18, 20, 28, 2.6, MutedColor);
      end;
    NotificationPictureWirelessConnecting:
      begin
        DrawWirelessFan(Canvas, Grid, 0, AbsentScreenColor, AbsentScreenColor);
        DrawGridDisc(Canvas, Grid, 22.5, 28, 1.7, ActivityColor);
        DrawGridDisc(Canvas, Grid, 26.5, 28, 1.7, ActivityColor);
        DrawGridDisc(Canvas, Grid, 30.3, 28, 1.7, ActivityColor);
      end;
  else
    DrawWirelessFan(Canvas, Grid, Picture - NotificationPictureWirelessSignal0, WaveColor, AbsentScreenColor);
  end;
end;

procedure DrawWirelessSignal(const Canvas: TCanvas; Bars: Integer; const Box: TRectangle; Lit, Unlit: TColor);
begin
  DrawWirelessFan(Canvas, GridFor(Box), Bars, Lit, Unlit);
end;

{ The Bluetooth rune: a stem with two arrowheads folded to its right. }
procedure DrawBluetoothRune(const Canvas: TCanvas; const Grid: TPictureGrid; Color: TColor);
begin
  DrawRoundedBox(Canvas, Grid, 8, 3, 24, 29, 7, Color, OutlineColor, 0.8);
  DrawGridLine(Canvas, Grid, 16, 7.5, 16, 24.5, 2.0, ColorWhite);
  DrawGridLine(Canvas, Grid, 16, 7.5, 20.5, 11.5, 2.0, ColorWhite);
  DrawGridLine(Canvas, Grid, 20.5, 11.5, 11.5, 20, 2.0, ColorWhite);
  DrawGridLine(Canvas, Grid, 16, 24.5, 20.5, 20.5, 2.0, ColorWhite);
  DrawGridLine(Canvas, Grid, 20.5, 20.5, 11.5, 12, 2.0, ColorWhite);
end;

procedure DrawBluetooth(const Canvas: TCanvas; const Grid: TPictureGrid; Picture: LongWord);
begin
  case Picture of
    NotificationPictureBluetoothOff:
      begin
        DrawBluetoothRune(Canvas, Grid, AbsentScreenColor);
        DrawGridLine(Canvas, Grid, 20, 20, 29, 29, 2.6, MutedColor);
        DrawGridLine(Canvas, Grid, 29, 20, 20, 29, 2.6, MutedColor);
      end;
    NotificationPictureBluetoothConnected:
      begin
        DrawBluetoothRune(Canvas, Grid, WaveColor);
        DrawGridDisc(Canvas, Grid, 4, 16, 2.2, WaveColor);
        DrawGridDisc(Canvas, Grid, 28, 16, 2.2, WaveColor);
      end;
  else
    DrawBluetoothRune(Canvas, Grid, WaveColor);
  end;
end;

{ The battery lying down, its terminal to the right: a light case
  filled from the left to Tenths (0-10; -1: not known, a grey case) in
  Level. }
procedure DrawBatteryCase(const Canvas: TCanvas; const Grid: TPictureGrid; Tenths: LongInt; Level: TColor);
const
  InsideLeft = 4.2;
  InsideRight = 25.3;
begin
  if Tenths < 0 then
    DrawRoundedBox(Canvas, Grid, 2, 9, 27, 24, 2.5, AbsentScreenColor, AbsentOutlineColor, 1.6)
  else
    DrawRoundedBox(Canvas, Grid, 2, 9, 27, 24, 2.5, CaseColor, OutlineColor, 1.6);
  DrawRoundedBox(Canvas, Grid, 27, 13, 30.5, 20, 1, OutlineColor, ColorTransparent, 0);
  if Tenths > 0 then
    DrawRoundedBox(Canvas, Grid, InsideLeft, 11.2, InsideLeft + (InsideRight - InsideLeft) * Tenths / 10, 21.8, 1,
      Level, ColorTransparent, 0);
end;

procedure DrawBattery(const Canvas: TCanvas; const Grid: TPictureGrid; Picture: LongWord);
var
  Tenths: LongInt;
  Level: TColor;
begin
  case Picture of
    NotificationPictureBatteryLow:
      begin
        { Nearly empty, red, with a warning mark in the empty part. }
        DrawBatteryCase(Canvas, Grid, 1, MutedColor);
        DrawGridLine(Canvas, Grid, 16, 11.5, 16, 18, 2.6, MutedColor);
        DrawGridDisc(Canvas, Grid, 16, 20.6, 1.4, MutedColor);
      end;
    NotificationPictureBatteryUnknown:
      DrawBatteryCase(Canvas, Grid, -1, ColorTransparent);
    NotificationPictureBatteryCharging0 .. NotificationPictureBatteryCharging10:
      begin
        DrawBatteryCase(Canvas, Grid, Picture - NotificationPictureBatteryCharging0, ChargeColor);
        { The bolt across the case. }
        DrawGridPolygon(Canvas, Grid, [PrecisePoint(18, 4), PrecisePoint(9.5, 17.5), PrecisePoint(14.5, 17.5),
          PrecisePoint(12.5, 29), PrecisePoint(21.5, 14.5), PrecisePoint(16.5, 14.5), PrecisePoint(19.5, 4)],
          ColorWhite, OutlineColor, 1.3);
      end;
  else
    begin
      Tenths := Picture - NotificationPictureBattery0;
      if Tenths <= 2 then
        Level := ActivityColor
      else
        Level := ChargeColor;
      DrawBatteryCase(Canvas, Grid, Tenths, Level);
    end;
  end;
end;

function IsBatteryPicture(Picture: LongWord): Boolean;
begin
  Result := (Picture >= NotificationPictureBattery0) and (Picture <= NotificationPictureBatteryUnknown);
end;

{ The theme's icon of a notification picture. }
function NotificationIconName(Picture: LongWord): string;
begin
  case Picture of
    NotificationPictureWarning: Result := 'action-warning';
    NotificationPictureVolume: Result := 'status-sound-on';
    NotificationPictureVolumeMuted: Result := 'status-sound-muted';
    NotificationPictureNetwork: Result := 'status-network-online';
    NotificationPictureNetworkConnecting: Result := 'status-network-connecting';
    NotificationPictureNetworkLimited: Result := 'status-network-limited';
    NotificationPictureNetworkNoLink: Result := 'status-network-no-link';
    NotificationPictureNetworkNone: Result := 'status-network-offline';
    NotificationPictureWirelessOff: Result := 'status-wireless-off';
    NotificationPictureWirelessConnecting: Result := 'status-wireless-connecting';
    NotificationPictureWirelessSignal0 .. NotificationPictureWirelessSignal4:
      Result := 'status-wireless-signal-' + IntToStr(Picture - NotificationPictureWirelessSignal0);
    NotificationPictureBluetoothOff: Result := 'status-bluetooth-off';
    NotificationPictureBluetoothOn: Result := 'status-bluetooth-on';
    NotificationPictureBluetoothConnected: Result := 'status-bluetooth-connected';
  else
    Result := 'action-info';
  end;
end;

procedure DrawNotificationPicture(const Canvas: TCanvas; Picture: LongWord; const Box: TRectangle);
var
  Grid: TPictureGrid;
begin
  { The battery's level is drawn to the tenth (the theme has five
    steps). }
  if not IsBatteryPicture(Picture) and DrawThemeIcon(Canvas, NotificationIconName(Picture), Box) then
    Exit;
  Grid := GridFor(Box);
  case Picture of
    NotificationPictureWarning:
      DrawWarning(Canvas, Grid);
    NotificationPictureVolume:
      DrawVolume(Canvas, Grid);
    NotificationPictureVolumeMuted:
      DrawVolumeMuted(Canvas, Grid);
    NotificationPictureNetwork:
      DrawNetwork(Canvas, Grid);
    NotificationPictureNetworkConnecting:
      DrawNetworkConnecting(Canvas, Grid);
    NotificationPictureNetworkLimited:
      DrawNetworkLimited(Canvas, Grid);
    NotificationPictureNetworkNoLink:
      DrawNetworkNoLink(Canvas, Grid);
    NotificationPictureNetworkNone:
      DrawNetworkNone(Canvas, Grid);
    NotificationPictureWirelessOff .. NotificationPictureWirelessSignal4:
      DrawWireless(Canvas, Grid, Picture);
    NotificationPictureBluetoothOff .. NotificationPictureBluetoothConnected:
      DrawBluetooth(Canvas, Grid, Picture);
    NotificationPictureBattery0 .. NotificationPictureBatteryUnknown:
      DrawBattery(Canvas, Grid, Picture);
  else
    DrawInformation(Canvas, Grid);
  end;
end;

end.
