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
  What the Bluetooth icon opens: a pop-up above the taskbar with the
  switch, the devices (paired first, then those a scan found; one row
  each: the name, what it is and its state, connected ones marked),
  and below them what to do with the chosen device - Pair, Connect or
  Disconnect (a double click on a row does it too) - then "Look for
  devices" ("Stop looking" while a scan runs) and a button to the
  Control Panel's Bluetooth page. Pairing's questions are asked by the
  icon (Desktop.BluetoothIndicator), which also tells how the pairing
  ended.

  While it is open it asks the service every second: a device that
  connects or disconnects shows at once in its row; a device found or
  forgotten opens it again with the new list until the user starts
  choosing (then the rows that are there change in place). Turning
  Bluetooth on or off opens it again with the devices (or none).

  It says "bluetooth-popup", "bluetooth-popup-row NAME STATE" for each
  device, and where its controls are ("place bluetooth-action X Y",
  "place bluetooth-row-N X Y").
}
unit Desktop.BluetoothPopup;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Canvas,
  Abi.SystemCalls,
  Sys.BluetoothService,
  Controls.Base,
  Controls.Window,
  Controls.Popups,
  Controls.Buttons,
  Controls.Toggles,
  Controls.Labels;

type
  TBluetoothPopup = class;

  TBluetoothRow = class(TControl)
  private
    FPopup: TBluetoothPopup;
    FIndex: Integer;
    FDevice: TAbiBluetoothDevice;
    FChosen: Boolean;
  protected
    procedure Paint(var Canvas: TCanvas); override;
    procedure DoubleClick(X, Y: LongInt; Button: LongWord); override;
  public
    procedure PointerDown(X, Y: LongInt; Button: LongWord); override;
  end;

  TBluetoothPopup = class(TPopupWindow)
  private
    FReply: TBluetoothServiceReply;
    FDevices: array of TAbiBluetoothDevice;
    FRows: array of TBluetoothRow;
    FChosen: Integer;
    FPower: TCheckBox;
    FAction: TButton;
    FScan: TButton;
    FSettings: TButton;
    FMessage: TLabel;
    FOwnerWindow: TControlWindow;
    FLeft, FBottom: LongInt;
    FTouched: Boolean;
    FScanning: Boolean;
    procedure Choose(Index: Integer);
    procedure ShowScanning(Scanning: Boolean);
    procedure TakeDevices(const Reply: TBluetoothServiceReply);
    procedure Reopen;
    procedure PowerClicked(Sender: TControl);
    procedure ActionClicked(Sender: TControl);
    procedure ScanClicked(Sender: TControl);
    procedure SettingsClicked(Sender: TControl);
  protected
    procedure TimerFired(TimerId: LongWord); override;
  public
    constructor CreateBluetoothPopup(AOwner: TControlWindow; Left, Bottom: LongInt);
    procedure Open;
  end;

implementation

uses
  SysUtils,
  Drawing.Colors,
  Drawing.Rectangles,
  Windowing.Connection,
  Windowing.Protocol,
  Windowing.Theme,
  Controls.Text,
  Controls.Panels,
  Sys.Errors,
  Desktop.SmallPictures,
  Desktop.PopupHeading,
  Desktop.Programs,
  Desktop.TaskbarPlace,
  Desktop.BluetoothIndicator,
  Desktop.Report;

const
  PopupWidth = 300;
  Margin = 10;
  CaptionHeight = 22;
  SwitchHeight = 22;
  RowHeight = 38;
  MaximumRows = 8;
  ListTimer = 1;
  ListTimerMilliseconds = 1000;
  PictureSize = 20;
  TextLeft = PictureSize + 10;
  LineHeight = 16;
  ActionHeight = 56;
  ButtonWidth = 100;
  ButtonHeight = 24;
  EmDash = #$E2#$80#$94;

{ --- A row --------------------------------------------------------------- }

procedure TBluetoothRow.Paint(var Canvas: TCanvas);
var
  Width: LongInt;
  TextColor: TColor;
  Picture: LongWord;
begin
  Width := RectangleWidth(PixelBounds);
  TextColor := Theme.FaceText;
  if FChosen then
  begin
    FillRectangle(Canvas, MakeRectangle(0, 0, Width, RectangleHeight(PixelBounds)), Theme.Selection);
    TextColor := Theme.SelectionText;
  end;
  if (FDevice.Flags and BluetoothDeviceConnected) <> 0 then
    Picture := NotificationPictureBluetoothConnected
  else if (FDevice.Flags and BluetoothDevicePaired) <> 0 then
    Picture := NotificationPictureBluetoothOn
  else
    Picture := NotificationPictureBluetoothOff;
  DrawNotificationPicture(Canvas, Picture, MakeRectangle(Scaled(4), Scaled(6), Scaled(PictureSize),
    Scaled(PictureSize)));
  DrawTextInBox(Canvas, ControlBoldFace, BluetoothDeviceName(FDevice), MakeRectangle(Scaled(TextLeft), Scaled(3),
    Width - Scaled(TextLeft), Scaled(LineHeight)), AlignTextLeft, TextColor);
  DrawTextInBox(Canvas, ControlFace, BluetoothDeviceKind(FDevice) + ' ' + EmDash + ' ' +
    BluetoothDeviceStateText(FDevice), MakeRectangle(Scaled(TextLeft), Scaled(3 + LineHeight),
    Width - Scaled(TextLeft), Scaled(LineHeight)), AlignTextLeft, TextColor);
end;

procedure TBluetoothRow.PointerDown(X, Y: LongInt; Button: LongWord);
begin
  FPopup.FTouched := True;
  FPopup.Choose(FIndex);
end;

procedure TBluetoothRow.DoubleClick(X, Y: LongInt; Button: LongWord);
begin
  if Button <> ButtonLeft then
    Exit;
  FPopup.Choose(FIndex);
  FPopup.ActionClicked(Self);
end;

{ --- The pop-up ----------------------------------------------------------- }

{ Connected, then paired, then found (strongest first). }
function RankOf(const Device: TAbiBluetoothDevice): Integer;
begin
  if (Device.Flags and BluetoothDeviceConnected) <> 0 then
    Result := 0
  else if (Device.Flags and BluetoothDevicePaired) <> 0 then
    Result := 1
  else
    Result := 2;
end;

procedure CollectDevices(const Reply: TBluetoothServiceReply; out Devices: array of TAbiBluetoothDevice;
  out Count: Integer);
var
  Index, Other: Integer;
  Swap: TAbiBluetoothDevice;
  All: array of TAbiBluetoothDevice;
begin
  All := nil;
  SetLength(All, Reply.DeviceCount);
  for Index := 0 to Integer(Reply.DeviceCount) - 1 do
    All[Index] := Reply.Devices[Index];
  for Index := 0 to High(All) do
    for Other := Index + 1 to High(All) do
      if (RankOf(All[Other]) < RankOf(All[Index])) or ((RankOf(All[Other]) = RankOf(All[Index])) and
        (All[Other].Rssi <> 0) and ((All[Index].Rssi = 0) or (All[Other].Rssi > All[Index].Rssi))) then
      begin
        Swap := All[Index];
        All[Index] := All[Other];
        All[Other] := Swap;
      end;
  Count := Length(All);
  if Count > Length(Devices) then
    Count := Length(Devices);
  for Index := 0 to Count - 1 do
    Devices[Index] := All[Index];
end;

constructor TBluetoothPopup.CreateBluetoothPopup(AOwner: TControlWindow; Left, Bottom: LongInt);
var
  Request: TBluetoothServiceRequest;
  Anchor, Top, Height, RowsHeight, Index, ActionTop, Count: LongInt;
  Frame: TPanel;
  Empty: TLabel;
  Usable, PoweredOn: Boolean;
  Found: array[0..MaximumRows - 1] of TAbiBluetoothDevice;
begin
  FOwnerWindow := AOwner;
  FLeft := Left;
  FBottom := Bottom;
  Request := NewBluetoothRequest(BluetoothRequestStatus);
  Usable := (AskBluetoothService(Request, FReply) = ErrorNone) and (FReply.State.Present <> 0) and
    (FReply.State.Setup = BluetoothSetupReady);
  PoweredOn := Usable and (FReply.State.Powered <> 0);
  Count := 0;
  if PoweredOn then
    CollectDevices(FReply, Found, Count);
  SetLength(FDevices, Count);
  for Index := 0 to Count - 1 do
    FDevices[Index] := Found[Index];
  RowsHeight := Count * RowHeight;
  if RowsHeight = 0 then
    RowsHeight := RowHeight;
  Height := Margin + CaptionHeight + SwitchHeight + RowsHeight + ActionHeight + ButtonHeight + Margin;
  Anchor := Left;
  PlaceNextToTaskbarAt(Anchor, Bottom, PopupWidth, Height, Left, Top);
  inherited CreatePopup(AOwner, Left, Top, PopupWidth, Height);
  Frame := TPanel.Create(Root);
  Frame.Edge := PanelRaised;
  Frame.Align := AlignClient;
  CreatePopupHeading(Root, 'Bluetooth', PopupWidth, Margin, 18);
  FPower := TCheckBox.Create(Root);
  FPower.Text := '&Bluetooth on';
  FPower.Checked := PoweredOn;
  FPower.Enabled := Usable;
  FPower.SetBounds(Margin, Margin + CaptionHeight, PopupWidth - 2 * Margin, SwitchHeight - 4);
  FPower.OnClick := @PowerClicked;
  if Count = 0 then
  begin
    Empty := TLabel.Create(Root);
    Empty.ShowsMnemonic := False;
    if not Usable then
      Empty.Text := 'Bluetooth: ' + BluetoothStateText(FReply.State) + '.'
    else if not PoweredOn then
      Empty.Text := 'Bluetooth is off.'
    else if FReply.State.Scanning <> 0 then
      Empty.Text := 'Looking for devices...'
    else
      Empty.Text := 'No devices yet: Look for devices.';
    Empty.SetBounds(Margin, Margin + CaptionHeight + SwitchHeight, PopupWidth - 2 * Margin, 18);
  end;
  SetLength(FRows, Count);
  for Index := 0 to Count - 1 do
  begin
    FRows[Index] := TBluetoothRow.Create(Root);
    FRows[Index].FPopup := Self;
    FRows[Index].FIndex := Index;
    FRows[Index].FDevice := FDevices[Index];
    FRows[Index].SetBounds(Margin, Margin + CaptionHeight + SwitchHeight + Index * RowHeight, PopupWidth - 2 * Margin,
      RowHeight - 2);
  end;
  ActionTop := Margin + CaptionHeight + SwitchHeight + RowsHeight + 6;
  FScan := TButton.Create(Root);
  FScan.SetBounds(Margin, ActionTop, 120, ButtonHeight);
  FScan.Enabled := PoweredOn;
  FScan.OnClick := @ScanClicked;
  ShowScanning(PoweredOn and (FReply.State.Scanning <> 0));
  FAction := TButton.Create(Root);
  FAction.Text := '&Connect';
  FAction.SetBounds(PopupWidth - Margin - ButtonWidth, ActionTop, ButtonWidth, ButtonHeight);
  FAction.OnClick := @ActionClicked;
  FMessage := TLabel.Create(Root);
  FMessage.ShowsMnemonic := False;
  FMessage.Text := '';
  FMessage.SetBounds(Margin, ActionTop + 30, PopupWidth - 2 * Margin, 18);
  FSettings := TButton.Create(Root);
  FSettings.Text := 'Bluetooth &settings...';
  FSettings.SetBounds(PopupWidth - Margin - 140, Height - Margin - ButtonHeight, 140, ButtonHeight);
  FSettings.OnClick := @SettingsClicked;
  FChosen := -1;
  if Count > 0 then
    Choose(0)
  else
    Choose(-1);
end;

procedure TBluetoothPopup.Choose(Index: Integer);
var
  Position: Integer;
  Flags: LongWord;
begin
  FChosen := Index;
  for Position := 0 to High(FRows) do
  begin
    FRows[Position].FChosen := Position = Index;
    FRows[Position].Invalidate;
  end;
  if (Index < 0) or (Index > High(FRows)) then
  begin
    FAction.Enabled := False;
    Exit;
  end;
  Flags := FDevices[Index].Flags;
  FAction.Enabled := True;
  if (Flags and BluetoothDeviceConnected) <> 0 then
    FAction.Text := '&Disconnect'
  else if (Flags and BluetoothDevicePaired) <> 0 then
    FAction.Text := '&Connect'
  else
    FAction.Text := '&Pair';
  FMessage.Text := '';
  Say('bluetooth-chosen ' + BluetoothDeviceName(FDevices[Index]));
end;

procedure TBluetoothPopup.ActionClicked(Sender: TControl);
var
  Request: TBluetoothServiceRequest;
  Reply: TBluetoothServiceReply;
  Device: TAbiBluetoothDevice;
  Error: LongInt;
  Serial: LongWord;
begin
  if (FChosen < 0) or (FChosen > High(FDevices)) then
    Exit;
  Device := FDevices[FChosen];
  if (Device.Flags and BluetoothDeviceConnected) <> 0 then
    Request := NewBluetoothRequest(BluetoothRequestDisconnect)
  else if (Device.Flags and BluetoothDevicePaired) <> 0 then
    Request := NewBluetoothRequest(BluetoothRequestConnect)
  else
    Request := NewBluetoothRequest(BluetoothRequestPair);
  Request.Address := Device.Address;
  Request.AddressType := Device.AddressType;
  Serial := FReply.PairingSerial;
  Error := AskBluetoothService(Request, Reply);
  if Error = ErrorBusy then
  begin
    FMessage.Text := 'Bluetooth is busy with another device.';
    Exit;
  end;
  if Error <> ErrorNone then
  begin
    FMessage.Text := 'The Bluetooth service did not take it (' + IntToStr(Error) + ').';
    Exit;
  end;
  if Request.Code = BluetoothRequestPair then
    FollowBluetoothPairing(Device.Address, BluetoothDeviceName(Device), Serial);
  Say(Format('bluetooth-action %d %s', [Request.Code, BluetoothDeviceName(Device)]));
  Dismiss;
end;

{ Turned on or off: open again with the devices there are now (the
  same pop-up while the switch takes). }
procedure TBluetoothPopup.PowerClicked(Sender: TControl);
var
  Request: TBluetoothServiceRequest;
  Reply: TBluetoothServiceReply;
begin
  Request := NewBluetoothRequest(BluetoothRequestPower);
  Request.Value := Ord(FPower.Checked);
  if AskBluetoothService(Request, Reply) <> ErrorNone then
  begin
    FMessage.Text := 'Bluetooth could not be turned ' + BoolToStr(FPower.Checked, 'on.', 'off.');
    FPower.Checked := not FPower.Checked;
    Exit;
  end;
  Say('bluetooth-power ' + BoolToStr(FPower.Checked, 'on', 'off'));
  FTouched := False;
  Reopen;
end;

procedure TBluetoothPopup.ShowScanning(Scanning: Boolean);
begin
  FScanning := Scanning;
  if Scanning then
    FScan.Text := 'Stop &looking'
  else
    FScan.Text := '&Look for devices';
end;

procedure TBluetoothPopup.ScanClicked(Sender: TControl);
var
  Request: TBluetoothServiceRequest;
  Reply: TBluetoothServiceReply;
begin
  Request := NewBluetoothRequest(BluetoothRequestScan);
  Request.Value := Ord(not FScanning);
  if AskBluetoothService(Request, Reply) = ErrorNone then
  begin
    ShowScanning(not FScanning);
    if FScanning then
    begin
      FMessage.Text := 'Looking for devices: put them in pairing mode.';
      { What is found shows as it comes. }
      FTouched := False;
    end
    else
      FMessage.Text := '';
  end;
  Say('bluetooth-scan ' + BoolToStr(FScanning, 'on', 'off'));
end;

procedure TBluetoothPopup.SettingsClicked(Sender: TControl);
begin
  Dismiss;
  StartCommand('controlpanel', 'bluetooth', 'Control Panel');
end;

procedure TBluetoothPopup.Reopen;
var
  ReopenOwner: TControlWindow;
  AtLeft, AtBottom: LongInt;
begin
  StopTimer(ListTimer);
  ReopenOwner := FOwnerWindow;
  AtLeft := FLeft;
  AtBottom := FBottom;
  Dismiss;
  TBluetoothPopup.CreateBluetoothPopup(ReopenOwner, AtLeft, AtBottom).Open;
end;

{ The index of the row of the device at Address, -1 if none. }
function RowOfAddress(const Devices: array of TAbiBluetoothDevice; const Address: TAbiBluetoothAddress): Integer;
var
  Index: Integer;
begin
  Result := -1;
  for Index := 0 to High(Devices) do
    if SameAddress(Devices[Index].Address, Address) then
      Exit(Index);
end;

{ The devices as the service has them now: the rows change in place
  while they are the same devices (or the user is choosing); else the
  pop-up opens again with the new list. }
procedure TBluetoothPopup.TakeDevices(const Reply: TBluetoothServiceReply);
var
  Found: array[0..MaximumRows - 1] of TAbiBluetoothDevice;
  Count, Index, Row: Integer;
  Same, PoweredOn: Boolean;
begin
  PoweredOn := (Reply.State.Present <> 0) and (Reply.State.Setup = BluetoothSetupReady) and
    (Reply.State.Powered <> 0);
  if PoweredOn <> FPower.Checked then
  begin
    if not FTouched then
      Reopen;
    Exit;
  end;
  if not PoweredOn then
    Exit;
  CollectDevices(Reply, Found, Count);
  Same := Count = Length(FDevices);
  for Index := 0 to Count - 1 do
    if Same and (RowOfAddress(FDevices, Found[Index].Address) < 0) then
      Same := False;
  if not Same and not FTouched then
  begin
    Say('bluetooth-popup-refresh');
    Reopen;
    Exit;
  end;
  for Index := 0 to Count - 1 do
  begin
    Row := RowOfAddress(FDevices, Found[Index].Address);
    if (Row < 0) or ((Found[Index].Flags = FDevices[Row].Flags) and
      (BluetoothDeviceName(Found[Index]) = BluetoothDeviceName(FDevices[Row]))) then
      Continue;
    FDevices[Row] := Found[Index];
    FRows[Row].FDevice := Found[Index];
    FRows[Row].Invalidate;
    if Row = FChosen then
      Choose(Row);
    Say(Format('bluetooth-popup-row-changed %s %s', [StringReplace(BluetoothDeviceName(Found[Index]), ' ', '_',
      [rfReplaceAll]), StringReplace(BluetoothDeviceStateText(Found[Index]), ' ', '_', [rfReplaceAll])]));
  end;
end;

procedure TBluetoothPopup.TimerFired(TimerId: LongWord);
var
  Request: TBluetoothServiceRequest;
  Reply: TBluetoothServiceReply;
begin
  if TimerId <> ListTimer then
  begin
    inherited TimerFired(TimerId);
    Exit;
  end;
  Request := NewBluetoothRequest(BluetoothRequestStatus);
  if AskBluetoothService(Request, Reply) <> ErrorNone then
    Exit;
  if FScanning <> (Reply.State.Scanning <> 0) then
  begin
    ShowScanning(Reply.State.Scanning <> 0);
    if not FScanning then
      FMessage.Text := '';
  end;
  TakeDevices(Reply);
end;

procedure TBluetoothPopup.Open;
var
  Index: Integer;
begin
  Popup;
  StartTimer(ListTimer, ListTimerMilliseconds);
  Say('bluetooth-popup');
  for Index := 0 to High(FRows) do
    Say(Format('bluetooth-popup-row %s %s', [StringReplace(BluetoothDeviceName(FDevices[Index]), ' ', '_',
      [rfReplaceAll]), StringReplace(BluetoothDeviceStateText(FDevices[Index]), ' ', '_', [rfReplaceAll])]));
  PrepareToReceive;
  SayPlace('bluetooth-action', Self, (FAction.PixelBounds.Left + FAction.PixelBounds.Right) div 2,
    (FAction.PixelBounds.Top + FAction.PixelBounds.Bottom) div 2);
  for Index := 0 to High(FRows) do
    SayPlace('bluetooth-row-' + IntToStr(Index), Self, (FRows[Index].PixelBounds.Left + FRows[Index].PixelBounds.Right)
      div 2, (FRows[Index].PixelBounds.Top + FRows[Index].PixelBounds.Bottom) div 2);
end;

end.
