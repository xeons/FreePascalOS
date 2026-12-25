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
  The taskbar's notification area and what opens from it: the icons
  (Desktop.NotificationArea) with the shell's own volume, network,
  Wi-Fi, Bluetooth, battery and keyboard ones (Desktop.VolumeIndicator,
  Desktop.NetworkIndicator, Desktop.WirelessIndicator,
  Desktop.BluetoothIndicator, Desktop.BatteryIndicator,
  Desktop.KeyboardIndicator, looked at every second with the clock), the
  volume control, the list of network interfaces, the Wi-Fi networks,
  the Bluetooth devices and the battery's pop-up from those, the next
  keyboard layout from the keyboard's, a click on a program's icon passed to
  the program, the hidden icons (Desktop.NotificationOverflow) and the
  user's choices about them (Desktop.NotificationIconsDialog), the
  calendar from the clock (Desktop.CalendarFlyout) and the programs'
  notifications (Desktop.Balloons; none from a program whose icon the
  user hid entirely).
}
unit Desktop.TaskbarTray;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Drawing.Rectangles,
  Windowing.Protocol,
  Controls.Base,
  Controls.Window,
  Desktop.NotificationArea,
  Desktop.VolumeIndicator,
  Desktop.NetworkIndicator,
  Desktop.WirelessIndicator,
  Desktop.BluetoothIndicator,
  Desktop.BatteryIndicator,
  Desktop.KeyboardIndicator,
  Desktop.Balloons;

type
  TTrayEvent = procedure of object;

  TTaskbarTray = class
  private
    FOwner: TControlWindow;
    FArea: TNotificationArea;
    FVolumeIndicator: TVolumeIndicator;
    FNetworkIndicator: TNetworkIndicator;
    FWirelessIndicator: TWirelessIndicator;
    FBluetoothIndicator: TBluetoothIndicator;
    FBatteryIndicator: TBatteryIndicator;
    FKeyboardIndicator: TKeyboardIndicator;
    FBalloons: TBalloons;
    { The boot's driver notice (safe mode, last known good) was shown. }
    FBootNoticeShown: Boolean;
    FExtraClocks: TStringArray;
    FOnLayoutChanged: TTrayEvent;
    function ScreenPlaceOf(const AreaPixels: TRectangle): TRectangle;
    procedure IconClicked(Sender: TNotificationArea; Index: LongInt; Button: LongWord);
    procedure OverflowIconClicked(Index: LongInt; Button: LongWord);
    procedure ChevronClicked(Sender: TControl);
    procedure ClockClicked(Sender: TControl);
    procedure LayoutChanged;
  public
    constructor Create(Owner: TControlWindow; Parent: TControl);
    destructor Destroy; override;
    { Every second: the shell's own icons. }
    procedure Tick;
    procedure SetClock(const TimeText: string);
    { The keyboard's layouts changed (EventKeyboardSettings). }
    procedure KeyboardChanged;
    { Takes an EventNotificationIconChanged, an EventNotificationShown. }
    procedure IconChanged(const Message: TWindowMessage);
    procedure NotificationShown(const Message: TWindowMessage);
    procedure OpenOverflow;
    procedure CustomizeIcons;
    { The user's choices about the icons changed elsewhere. }
    procedure ReadVisibility;
    { Says where the icons, the chevron and the clock are. }
    procedure TellPlaces;
    property Area: TNotificationArea read FArea;
    { The calendar's extra clocks (Taskbar/ExtraClocks). }
    property ExtraClocks: TStringArray read FExtraClocks write FExtraClocks;
    { The area wants another size (an icon came or went, shown or hidden). }
    property OnLayoutChanged: TTrayEvent read FOnLayoutChanged write FOnLayoutChanged;
  end;

implementation

uses
  Abi.SystemCalls,
  Sys.Objects,
  Windowing.Connection,
  Windowing.Windows,
  Windowing.Shell,
  Desktop.TaskbarOptions,
  Desktop.ProgramIdentity,
  Desktop.CalendarFlyout,
  Desktop.NotificationOverflow,
  Desktop.NotificationIconsDialog,
  Desktop.VolumePopup,
  Desktop.NetworkPopup,
  Desktop.WirelessPopup,
  Desktop.BluetoothPopup,
  Desktop.BatteryPopup,
  Desktop.SmallPictures,
  Desktop.Report,
  Sys.DriverBootState;

constructor TTaskbarTray.Create(Owner: TControlWindow; Parent: TControl);
begin
  inherited Create;
  FOwner := Owner;
  FArea := TNotificationArea.Create(Parent);
  FArea.OnIconClicked := @IconClicked;
  FArea.OnClockClicked := @ClockClicked;
  FArea.OnChevronClicked := @ChevronClicked;
  FBalloons := TBalloons.Create(Owner);
  FVolumeIndicator := TVolumeIndicator.Create;
  FVolumeIndicator.Refresh;
  FNetworkIndicator := TNetworkIndicator.Create;
  FNetworkIndicator.Refresh;
  FWirelessIndicator := TWirelessIndicator.Create;
  FWirelessIndicator.Refresh;
  FBluetoothIndicator := TBluetoothIndicator.Create;
  FBluetoothIndicator.Refresh;
  FBatteryIndicator := TBatteryIndicator.Create;
  FBatteryIndicator.Refresh;
  FKeyboardIndicator := TKeyboardIndicator.Create;
  FKeyboardIndicator.Refresh;
end;

destructor TTaskbarTray.Destroy;
begin
  FBalloons.Free;
  FVolumeIndicator.Free;
  FNetworkIndicator.Free;
  FWirelessIndicator.Free;
  FBluetoothIndicator.Free;
  FBatteryIndicator.Free;
  FKeyboardIndicator.Free;
  inherited Destroy;
end;

procedure TTaskbarTray.LayoutChanged;
begin
  if Assigned(FOnLayoutChanged) then
    FOnLayoutChanged();
end;

{ A rectangle of the area's pixels on the screen, logical units. }
function TTaskbarTray.ScreenPlaceOf(const AreaPixels: TRectangle): TRectangle;
var
  Pixels: TRectangle;
begin
  FOwner.PrepareToReceive;
  Pixels := OffsetRectangle(AreaPixels, FArea.PixelBounds.Left, FArea.PixelBounds.Top);
  Result := MakeRectangle(FOwner.ScreenLeft + Unscaled(Pixels.Left), FOwner.ScreenTop + Unscaled(Pixels.Top),
    Unscaled(RectangleWidth(Pixels)), Unscaled(RectangleHeight(Pixels)));
end;

{ Once, at the first tick: safe mode, a driver last known good left out,
  drivers disabled for this boot (Sys.DriverBootState), as a balloon. }
procedure ShowBootNotice(Balloons: TBalloons);
var
  State: TDriverBootState;
  Balloon: TBalloon;
begin
  State := ReadDriverBootState;
  Balloon.Text := DriverBootNotice(State);
  if Balloon.Text = '' then
    Exit;
  Balloon.Number := 0;
  Balloon.Picture := NotificationPictureWarning;
  if State.SafeMode then
    Balloon.Title := 'Safe mode'
  else if State.LastKnownGood <> '' then
    Balloon.Title := 'A driver stopped the last start'
  else
    Balloon.Title := 'Drivers left out';
  Balloon.Text := Trim(Balloon.Text) + #10'Device Manager shows which devices are left without a driver.';
  Balloons.Add(Balloon);
end;

procedure TTaskbarTray.Tick;
begin
  if not FBootNoticeShown then
  begin
    FBootNoticeShown := True;
    ShowBootNotice(FBalloons);
  end;
  FVolumeIndicator.Refresh;
  FNetworkIndicator.Refresh;
  FWirelessIndicator.Refresh;
  FBluetoothIndicator.Refresh;
  FBatteryIndicator.Refresh;
  FKeyboardIndicator.Refresh;
end;

procedure TTaskbarTray.KeyboardChanged;
begin
  FKeyboardIndicator.Refresh;
end;

procedure TTaskbarTray.SetClock(const TimeText: string);
begin
  FArea.SetClock(TimeText);
end;

procedure TTaskbarTray.IconChanged(const Message: TWindowMessage);
begin
  FArea.TakeChange(Message, ProgramNameOfProcess(QWord(LongWord(Message.Width))));
  { The icon under the pointer may be another one now. }
  FOwner.Hints.Dismiss;
  LayoutChanged;
end;

procedure TTaskbarTray.NotificationShown(const Message: TWindowMessage);
var
  Index: LongInt;
  Copied: TWindowMessage;
  Section: Int64;
begin
  Index := FArea.IndexOfNumber(Message.Code);
  if (Index >= 0) and (FArea.Icons[Index].Visibility = IconHidden) then
  begin
    Copied := Message;
    Section := TakeMessageHandle(Copied);
    if Section >= 0 then
      CloseHandle(Section);
    AnswerNotification(LongWord(Message.Value), NotificationAnswerDismissed);
    Say('balloon-suppressed ' + FArea.Icons[Index].Key);
    Exit;
  end;
  FBalloons.TakeNotification(Message);
end;

procedure TTaskbarTray.IconClicked(Sender: TNotificationArea; Index: LongInt; Button: LongWord);
var
  Picture: LongWord;
  Icon: TRectangle;
  X: LongInt;
  Y: LongInt;
begin
  Picture := FArea.Icons[Index].Picture;
  Icon := FArea.IconBounds(Index);
  { A hidden one opens from the chevron. }
  if RectangleWidth(Icon) = 0 then
    Icon := FArea.ChevronBounds;
  Icon := ScreenPlaceOf(Icon);
  X := (Icon.Left + Icon.Right) div 2;
  Y := (Icon.Top + Icon.Bottom) div 2;
  if (Button = ButtonLeft) and (Picture in [NotificationPictureVolume, NotificationPictureVolumeMuted]) then
    TVolumePopup.CreateVolumePopup(FOwner, X, Y).Open
  else if (Button = ButtonLeft) and IsNetworkPicture(Picture) then
    TNetworkPopup.CreateNetworkPopup(FOwner, X, Y).Open
  else if (Button = ButtonLeft) and IsWirelessPicture(Picture) then
    TWirelessPopup.CreateWirelessPopup(FOwner, X, Y).Open
  else if (Button = ButtonLeft) and IsBluetoothPicture(Picture) then
    TBluetoothPopup.CreateBluetoothPopup(FOwner, X, Y).Open
  else if (Button = ButtonLeft) and IsBatteryPicture(Picture) then
    TBatteryPopup.CreateBatteryPopup(FOwner, X, Y).Open
  else if IsKeyboardIcon(FArea.Icons[Index]) then
  begin
    if Button = ButtonLeft then
      FKeyboardIndicator.SwitchToNext;
  end
  else
  begin
    { Another program's icon: the program hears of the click. }
    Say(Format('notification-clicked %u %u', [FArea.Icons[Index].Number, Button]));
    ClickNotificationIcon(FArea.Icons[Index].Number, Button);
  end;
end;

procedure TTaskbarTray.OverflowIconClicked(Index: LongInt; Button: LongWord);
begin
  if (Index >= 0) and (Index < FArea.IconCount) then
    IconClicked(FArea, Index, Button);
end;

procedure TTaskbarTray.ChevronClicked(Sender: TControl);
begin
  OpenOverflow;
end;

procedure TTaskbarTray.OpenOverflow;
var
  Overflow: TNotificationOverflow;
  Chevron: TRectangle;
begin
  Chevron := FArea.ChevronBounds;
  if RectangleWidth(Chevron) = 0 then
    Chevron := FArea.ClockBounds;
  Chevron := ScreenPlaceOf(Chevron);
  Overflow := TNotificationOverflow.CreateOverflow(FOwner, FArea, (Chevron.Left + Chevron.Right) div 2,
    (Chevron.Top + Chevron.Bottom) div 2);
  Overflow.OnIconClicked := @OverflowIconClicked;
  Overflow.OnCustomize := @CustomizeIcons;
  Overflow.Open;
end;

procedure TTaskbarTray.CustomizeIcons;
begin
  if EditNotificationIcons(FArea) then
    ReadVisibility;
end;

procedure TTaskbarTray.ReadVisibility;
begin
  FArea.ReadVisibility;
  LayoutChanged;
end;

procedure TTaskbarTray.ClockClicked(Sender: TControl);
var
  Clock: TRectangle;
begin
  Clock := ScreenPlaceOf(FArea.ClockBounds);
  TCalendarFlyout.CreateFlyout(FOwner, (Clock.Left + Clock.Right) div 2, (Clock.Top + Clock.Bottom) div 2,
    FExtraClocks).Open;
end;

procedure TTaskbarTray.TellPlaces;
var
  Index: LongInt;
  Bounds: TRectangle;
begin
  for Index := 0 to FArea.IconCount - 1 do
  begin
    Bounds := FArea.IconBounds(Index);
    if RectangleWidth(Bounds) = 0 then
      Continue;
    Bounds := OffsetRectangle(Bounds, FArea.PixelBounds.Left, FArea.PixelBounds.Top);
    SayPlace(Format('notification-%u', [FArea.Icons[Index].Number]), FOwner, (Bounds.Left + Bounds.Right) div 2,
      (Bounds.Top + Bounds.Bottom) div 2);
  end;
  if FArea.HasHiddenIcons then
  begin
    Bounds := OffsetRectangle(FArea.ChevronBounds, FArea.PixelBounds.Left, FArea.PixelBounds.Top);
    SayPlace('notification-chevron', FOwner, (Bounds.Left + Bounds.Right) div 2, (Bounds.Top + Bounds.Bottom) div 2);
  end;
  Bounds := OffsetRectangle(FArea.ClockBounds, FArea.PixelBounds.Left, FArea.PixelBounds.Top);
  SayPlace('clock', FOwner, (Bounds.Left + Bounds.Right) div 2, (Bounds.Top + Bounds.Bottom) div 2);
end;

end.
