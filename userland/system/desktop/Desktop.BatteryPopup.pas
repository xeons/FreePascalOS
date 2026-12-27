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
  What the battery icon opens: a pop-up above the taskbar with the
  batteries taken together - the level in large type beside the
  battery's picture and what it does ("Charging, 1 h 05 min until
  full", "2 h 30 min left") - then the power mode (Performance,
  Balanced, Power saver: the one in use chosen; a click changes it at
  once through the system settings service, which keeps it, as the
  Control Panel's Power page does: anyone may), each battery's figures
  (Desktop.BatteryDetails), the charge limit where the platform has one
  (a slider, anyone's to set as on the Laptop page: kept by the
  service when the pop-up closes) and a button to the Control Panel's
  Power page. The figures move on every two seconds while it is open;
  an empty battery slot is not shown.

  It says "battery-popup", "battery-popup-state TEXT", "battery-popup-
  battery N FIGURES" for each battery, "battery-power-mode NAME" when
  the mode changes, "battery-charge-limit N" when the limit is kept, and
  where its controls are ("place battery-mode-NAME X Y", "place
  battery-settings X Y", "place battery-charge-limit-N X Y").
}
unit Desktop.BatteryPopup;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Canvas,
  Abi.SystemCalls,
  Sys.Power,
  Sys.PowerSupplies,
  Controls.Base,
  Controls.Window,
  Controls.Popups,
  Controls.Buttons,
  Controls.Labels,
  Controls.Slider,
  Desktop.SegmentedChoice,
  Desktop.BatteryDetails;

type
  { The batteries' picture, large. }
  TBatteryGlyph = class(TControl)
  private
    FPicture: LongWord;
    procedure SetPicture(Value: LongWord);
  protected
    procedure Paint(var Canvas: TCanvas); override;
  public
    property Picture: LongWord read FPicture write SetPicture;
  end;

  TBatteryPopup = class(TPopupWindow)
  private
    FBatteries: TBatteryArray;
    FChargeLimit: LongWord;
    FGlyph: TBatteryGlyph;
    FPercent: TLabel;
    FState: TLabel;
    FModes: TSegmentedChoice;
    FDetails: array of TBatteryDetails;
    FLimitSlider: TSlider;
    FLimitValue: TLabel;
    FLoadedLimit: LongInt;
    FMessage: TLabel;
    FSettings: TButton;
    procedure ShowFigures;
    procedure ModeChanged(Sender: TControl);
    procedure LimitMoved(Sender: TControl);
    procedure SettingsClicked(Sender: TControl);
    procedure Closed(Sender: TControl);
  protected
    procedure TimerFired(TimerId: LongWord); override;
  public
    { Above the point (Left, Bottom) of the screen, logical units. }
    constructor CreateBatteryPopup(AOwner: TControlWindow; Left, Bottom: LongInt);
    procedure Open;
  end;

implementation

uses
  SysUtils,
  Drawing.Rectangles,
  Windowing.Connection,
  Sys.Processors,
  Sys.Platform,
  Sys.SystemSettings,
  Sys.BatteryFigures,
  Controls.Text,
  Controls.Panels,
  Desktop.SmallPictures,
  Desktop.PopupHeading,
  Desktop.Programs,
  Desktop.TaskbarPlace,
  Desktop.BatteryIndicator,
  Desktop.Report;

const
  PopupWidth = 360;
  Margin = 10;
  CaptionHeight = 22;
  GlyphSize = 44;
  PercentHeight = 30;
  LineHeight = 17;
  ModeHeight = 28;
  LimitHeight = 30;
  ButtonHeight = 24;
  ButtonWidth = 130;
  FiguresTimer = 1;
  FiguresMilliseconds = 2000;
  ModeCaptions: array[PowerProfilePerformance..PowerProfilePowerSaver] of string = ('Performance', 'Balanced',
    'Power saver');

{ --- The picture ---------------------------------------------------------- }

procedure TBatteryGlyph.SetPicture(Value: LongWord);
begin
  if Value = FPicture then
    Exit;
  FPicture := Value;
  Invalidate;
end;

procedure TBatteryGlyph.Paint(var Canvas: TCanvas);
begin
  DrawNotificationPicture(Canvas, FPicture, MakeRectangle(0, 0, RectangleWidth(PixelBounds),
    RectangleHeight(PixelBounds)));
end;

{ --- The pop-up ----------------------------------------------------------- }

function NewLabel(Parent: TControl; Left, Top, Width, Height: LongInt; const Text: string): TLabel;
begin
  Result := TLabel.Create(Parent);
  Result.ShowsMnemonic := False;
  Result.Text := Text;
  Result.SetBounds(Left, Top, Width, Height);
end;

{ The batteries in their slots (an empty slot is not shown). }
function PresentBatteries: TBatteryArray;
var
  All: TBatteryArray;
  Index: Integer;
begin
  Result := nil;
  All := ListClassBatteries;
  for Index := 0 to High(All) do
    if All[Index].Present <> 0 then
    begin
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := All[Index];
    end;
end;

{ Capitalized: "charging" as "Charging". }
function Sentence(const Text: string): string;
begin
  Result := Text;
  if Result <> '' then
    Result[1] := UpCase(Result[1]);
end;

constructor TBatteryPopup.CreateBatteryPopup(AOwner: TControlWindow; Left, Bottom: LongInt);
var
  Anchor, Top, Height, Index, Profile: LongInt;
  Frame: TPanel;
  Caption: TLabel;
  Font: TControlFont;
  Platform: TAbiPlatformState;
  HasLimit: Boolean;
begin
  FBatteries := PresentBatteries;
  HasLimit := (GetPlatformState(Platform) = 0) and ((Platform.Flags and PlatformHasChargeLimit) <> 0);
  FChargeLimit := 0;
  if HasLimit then
    FChargeLimit := Platform.ChargeLimitPercent;
  Height := Margin + CaptionHeight + 4 + GlyphSize + 10 + LineHeight + 2 + ModeHeight + 10 +
    Length(FBatteries) * (TBatteryDetails.Height + 6) + LineHeight + 4 + ButtonHeight + Margin;
  if HasLimit then
    Height := Height + LimitHeight + 4;
  Anchor := Left;
  PlaceNextToTaskbarAt(Anchor, Bottom, PopupWidth, Height, Left, Top);
  inherited CreatePopup(AOwner, Left, Top, PopupWidth, Height);
  Frame := TPanel.Create(Root);
  Frame.Edge := PanelRaised;
  Frame.Align := AlignClient;
  CreatePopupHeading(Root, 'Battery', PopupWidth, Margin, 18);
  Top := Margin + CaptionHeight + 4;
  FGlyph := TBatteryGlyph.Create(Root);
  FGlyph.SetBounds(Margin, Top, GlyphSize, GlyphSize);
  FPercent := NewLabel(Root, Margin + GlyphSize + 10, Top - 2, PopupWidth - 2 * Margin - GlyphSize - 10,
    PercentHeight, '');
  Font := FPercent.OwnFont;
  Font.PointTenths := 180;
  Font.Bold := True;
  FPercent.OwnFont := Font;
  FState := NewLabel(Root, Margin + GlyphSize + 10, Top + PercentHeight - 2, PopupWidth - 2 * Margin - GlyphSize - 10,
    LineHeight, '');
  Top := Top + GlyphSize + 10;
  Caption := NewLabel(Root, Margin, Top, PopupWidth - 2 * Margin, LineHeight, 'Power mode');
  Font := Caption.OwnFont;
  Font.Bold := True;
  Caption.OwnFont := Font;
  Top := Top + LineHeight + 2;
  FModes := TSegmentedChoice.Create(Root);
  for Profile := PowerProfilePerformance to PowerProfilePowerSaver do
    FModes.AddItem(ModeCaptions[Profile]);
  FModes.SetBounds(Margin, Top, PopupWidth - 2 * Margin, ModeHeight);
  Profile := GetPowerProfile;
  if (Profile < PowerProfilePerformance) or (Profile > PowerProfilePowerSaver) then
    Profile := PowerProfileBalanced;
  FModes.Chosen := Profile;
  FModes.OnChange := @ModeChanged;
  Top := Top + ModeHeight + 10;
  SetLength(FDetails, Length(FBatteries));
  for Index := 0 to High(FBatteries) do
  begin
    FDetails[Index] := TBatteryDetails.Create(Root, Index, Margin, Top, PopupWidth - 2 * Margin);
    Top := Top + TBatteryDetails.Height + 6;
  end;
  if HasLimit then
  begin
    NewLabel(Root, Margin, Top + 7, 84, LineHeight, 'Charge limit:');
    FLimitSlider := TSlider.Create(Root);
    FLimitSlider.SetBounds(Margin + 84, Top, PopupWidth - 2 * Margin - 84 - 44, LimitHeight);
    FLimitSlider.SetRange(PlatformChargeLimitMinimum, 100);
    FLoadedLimit := 100;
    if (FChargeLimit >= PlatformChargeLimitMinimum) and (FChargeLimit <= 100) then
      FLoadedLimit := FChargeLimit;
    FLimitSlider.Position := FLoadedLimit;
    FLimitSlider.OnChange := @LimitMoved;
    FLimitValue := NewLabel(Root, PopupWidth - Margin - 40, Top + 7, 40, LineHeight, '');
    FLimitValue.Alignment := AlignTextRight;
    LimitMoved(nil);
    Top := Top + LimitHeight + 4;
  end;
  FMessage := NewLabel(Root, Margin, Top, PopupWidth - 2 * Margin, LineHeight, '');
  FSettings := TButton.Create(Root);
  FSettings.Text := '&Power settings...';
  FSettings.SetBounds(PopupWidth - Margin - ButtonWidth, Height - Margin - ButtonHeight, ButtonWidth, ButtonHeight);
  FSettings.OnClick := @SettingsClicked;
  OnDismiss := @Closed;
  ShowFigures;
end;

procedure TBatteryPopup.ShowFigures;
var
  Summary: TBatterySummary;
  Index: Integer;
begin
  Summary := SummarizeBatteries(FBatteries, FChargeLimit);
  FGlyph.Picture := BatteryPictureOf(Summary);
  if Summary.Count = 0 then
  begin
    FPercent.Text := 'No battery';
    FState.Text := 'The computer runs on mains power.';
  end
  else
  begin
    FPercent.Text := BatteryPercentText(Summary.Percent);
    FState.Text := Sentence(BatteryStateWords(Summary));
  end;
  for Index := 0 to High(FDetails) do
    FDetails[Index].Show(FBatteries[Index]);
end;

procedure TBatteryPopup.TimerFired(TimerId: LongWord);
var
  Batteries: TBatteryArray;
begin
  if TimerId <> FiguresTimer then
  begin
    inherited TimerFired(TimerId);
    Exit;
  end;
  Batteries := PresentBatteries;
  { The rows are made for the batteries there were. }
  if Length(Batteries) <> Length(FBatteries) then
    Exit;
  FBatteries := Batteries;
  ShowFigures;
end;

procedure TBatteryPopup.ModeChanged(Sender: TControl);
var
  Request: TSystemSettingsRequest;
  Error: LongInt;
  Current: Int64;
begin
  Request := NewSystemSettingsRequest(SystemRequestSetPowerProfile);
  Request.Profile := LongWord(FModes.Chosen);
  Error := AskSystemSettings(Request);
  if Error = ErrorNone then
  begin
    FMessage.Text := '';
    Say('battery-power-mode ' + PowerProfileName(LongWord(FModes.Chosen)));
    Exit;
  end;
  FMessage.Text := Format('The power mode could not be changed (%d).', [Error]);
  Current := GetPowerProfile;
  if (Current >= PowerProfilePerformance) and (Current <= PowerProfilePowerSaver) then
    FModes.Chosen := Current;
  Say(Format('battery-power-mode-refused %d', [Error]));
end;

procedure TBatteryPopup.LimitMoved(Sender: TControl);
begin
  if FLimitSlider.Position >= 100 then
    FLimitValue.Text := 'none'
  else
    FLimitValue.Text := IntToStr(FLimitSlider.Position) + '%';
end;

procedure TBatteryPopup.SettingsClicked(Sender: TControl);
begin
  Dismiss;
  StartCommand('controlpanel', 'power', 'Control Panel');
end;

{ A moved charge limit is set and kept by the service (anyone may). }
procedure TBatteryPopup.Closed(Sender: TControl);
var
  Request: TSystemSettingsRequest;
begin
  StopTimer(FiguresTimer);
  if (FLimitSlider = nil) or (FLimitSlider.Position = FLoadedLimit) then
    Exit;
  Request := NewSystemSettingsRequest(SystemRequestSetChargeLimit);
  Request.PlatformValue := FLimitSlider.Position;
  if AskSystemSettings(Request) = ErrorNone then
  begin
    FLoadedLimit := FLimitSlider.Position;
    Say('battery-charge-limit ' + IntToStr(FLoadedLimit));
  end;
end;

procedure TBatteryPopup.Open;
var
  Index: Integer;
  Segment: TRectangle;
  Value: LongInt;
begin
  Popup;
  StartTimer(FiguresTimer, FiguresMilliseconds);
  Say('battery-popup');
  Say('battery-popup-state ' + FPercent.Text + ', ' + FState.Text);
  for Index := 0 to High(FDetails) do
    Say(Format('battery-popup-battery %d %s', [Index, FDetails[Index].Summary]));
  PrepareToReceive;
  for Index := 0 to FModes.ItemCount - 1 do
  begin
    Segment := FModes.SegmentBounds(Index);
    SayPlace('battery-mode-' + PowerProfileName(LongWord(Index)), Self,
      FModes.PixelBounds.Left + (Segment.Left + Segment.Right) div 2,
      FModes.PixelBounds.Top + (Segment.Top + Segment.Bottom) div 2);
  end;
  SayPlace('battery-settings', Self, (FSettings.PixelBounds.Left + FSettings.PixelBounds.Right) div 2,
    (FSettings.PixelBounds.Top + FSettings.PixelBounds.Bottom) div 2);
  if FLimitSlider <> nil then
  begin
    Value := PlatformChargeLimitMinimum;
    while Value <= 100 do
    begin
      SayPlace('battery-charge-limit-' + IntToStr(Value), Self, FLimitSlider.PixelBounds.Left +
        FLimitSlider.PixelOfValue(Value), FLimitSlider.PixelBounds.Top + Scaled(10));
      Value := Value + 10;
    end;
  end;
end;

end.
