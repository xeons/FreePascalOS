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
  The keyboard layout's notification icon: shown while there are layouts
  to switch between (Keyboard/Layouts), as the active one's short name
  ("DE", "US"; the part after a '-': "CH" for de-ch) on a badge, its
  description in the tooltip ("Keyboard: German (de)"). A left click
  goes on to the next layout, as the switching keys do (the display
  server changes it, Windowing.KeyboardSettings). The kernel keeps the
  layouts; the icon looks at them every second (Refresh, from the
  taskbar's clock) and when the server says the switching keys moved
  (EventKeyboardSettings), so a change made anywhere shows.
}
unit Desktop.KeyboardIndicator;

{$mode objfpc}
{$H+}

interface

uses
  Desktop.NotificationArea;

type
  TKeyboardIndicator = class
  private
    FShown: Boolean;
    FShownLayout: string;
    FShownTooltip: string;
  public
    { Shows the icon as the layouts are now, if that changed. }
    procedure Refresh;
    { Goes on to the next layout. }
    procedure SwitchToNext;
  end;

{ True if Icon is this shell's keyboard icon. }
function IsKeyboardIcon(const Icon: TNotificationIcon): Boolean;
{ The badge's text for a layout name: "de" DE, "us-intl" IN. }
function LayoutBadgeText(const Name: string): string;

implementation

uses
  SysUtils,
  Drawing.Rectangles,
  Drawing.Colors,
  Drawing.Surfaces,
  Drawing.Canvas,
  Windowing.Theme,
  Windowing.WindowIcons,
  Windowing.Notifications,
  Windowing.KeyboardSettings,
  Controls.Text,
  Sys.Processes,
  Sys.Keyboard,
  Desktop.Report;

const
  KeyboardIconNumber = 4;
  BadgeSide = 16;

function IsKeyboardIcon(const Icon: TNotificationIcon): Boolean;
begin
  Result := (Icon.ProgramCode = KeyboardIconNumber) and (Int64(Icon.ProcessId) = CurrentProcessId);
end;

function LayoutBadgeText(const Name: string): string;
var
  Dash: Integer;
begin
  Dash := Pos('-', Name);
  if (Dash > 0) and (Dash < Length(Name)) then
    Result := UpperCase(Copy(Name, Dash + 1, 2))
  else
    Result := UpperCase(Copy(Name, 1, 2));
end;

{ The badge: the text in the tray's face colour on a square of its text
  colour, the corners cut. }
function BadgePicture(const Text: string): TIconPicture;
var
  Surface: TSurface;
  Canvas: TCanvas;
  Corner: Integer;
begin
  Result.Width := BadgeSide;
  Result.Height := BadgeSide;
  Result.Pixels := nil;
  SetLength(Result.Pixels, BadgeSide * BadgeSide);
  FillChar(Result.Pixels[0], Length(Result.Pixels) * SizeOf(LongWord), 0);
  Surface := SurfaceOnPixels(@Result.Pixels[0], BadgeSide, BadgeSide, BadgeSide * 4);
  BeginCanvas(Canvas, Surface);
  FillRectangle(Canvas, MakeRectangle(0, 1, BadgeSide, BadgeSide - 2), Theme.TrayText or $FF000000);
  DrawTextInBox(Canvas, ControlBoldFace, Text, MakeRectangle(0, 1, BadgeSide, BadgeSide - 2), AlignTextCenter,
    Theme.TrayFace or $FF000000);
  { Cut corners: a rounded look at this size. }
  for Corner := 0 to 3 do
    Result.Pixels[((Corner div 2) * (BadgeSide - 3) + 1) * BadgeSide + (Corner mod 2) * (BadgeSide - 1)] := 0;
end;

procedure TKeyboardIndicator.Refresh;
var
  Settings: TKeyboardSettings;
  Layouts: TStringArray;
  Tooltip: string;
  Description: TKeyboardLayoutDescription;
  Index: Integer;
begin
  if GetKeyboardSettings(Settings) < 0 then
    Exit;
  Layouts := SwitchListOf(Settings);
  if Length(Layouts) < 2 then
  begin
    if FShown then
      RemoveNotificationIcon(KeyboardIconNumber);
    FShown := False;
    FShownLayout := '';
    Exit;
  end;
  Tooltip := 'Keyboard: ' + Settings.Layout;
  Index := 0;
  while DescribeKeyboardLayout(Index, Description) do
  begin
    if Description.Name = Settings.Layout then
      Tooltip := Format('Keyboard: %s (%s)', [Description.Description, Description.Name]);
    Inc(Index);
  end;
  if FShown and (Settings.Layout = FShownLayout) and (Tooltip = FShownTooltip) then
    Exit;
  if not ShowNotificationIconPicture(KeyboardIconNumber, BadgePicture(LayoutBadgeText(Settings.Layout)), Tooltip) then
    Exit;
  FShown := True;
  FShownLayout := Settings.Layout;
  FShownTooltip := Tooltip;
  Say('keyboard-indicator ' + Settings.Layout);
end;

procedure TKeyboardIndicator.SwitchToNext;
var
  Settings: TKeyboardSettings;
  Applied: TKeyboardSettings;
  Layouts: TStringArray;
  Index: Integer;
begin
  if GetKeyboardSettings(Settings) < 0 then
    Exit;
  Layouts := SwitchListOf(Settings);
  if Length(Layouts) < 2 then
    Exit;
  for Index := 0 to High(Layouts) do
    if Layouts[Index] = Settings.Layout then
    begin
      Settings.Layout := Layouts[(Index + 1) mod Length(Layouts)];
      Break;
    end;
  Settings.Layouts := Layouts;
  if ChangeKeyboardSettings(Settings, Applied) then
    Say('keyboard-switched ' + Applied.Layout);
  Refresh;
end;

end.
