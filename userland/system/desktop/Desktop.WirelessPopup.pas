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
  What the Wi-Fi icon opens: a pop-up above the taskbar with the radio's
  switch, the networks found (one row each - the signal's bars, the
  name, whether it is secured and how, the one joined first and marked
  "Connected"), and below them what to do with the chosen network: its
  password (for a secured network not stored), "Connect automatically",
  and Connect or Disconnect; then a button to the Control Panel's
  Network page. Joining goes through the wireless service
  (Sys.WirelessService); the icon tells how it ends.

  It says "wireless-popup", "wireless-popup-row SSID SECURITY BARS" for
  each network, and where its controls are ("place wireless-connect X
  Y", "place wireless-password X Y", "place wireless-row-N X Y").
}
unit Desktop.WirelessPopup;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Canvas,
  Abi.SystemCalls,
  Sys.Wireless,
  Controls.Base,
  Controls.Window,
  Controls.Popups,
  Controls.Buttons,
  Controls.EditBox,
  Controls.Toggles,
  Controls.Labels;

type
  TWirelessPopup = class;

  TWirelessRow = class(TControl)
  private
    FPopup: TWirelessPopup;
    FIndex: Integer;
    FNetwork: TAbiWirelessNetwork;
    FConnected: Boolean;
    FChosen: Boolean;
  protected
    procedure Paint(var Canvas: TCanvas); override;
  public
    procedure PointerDown(X, Y: LongInt; Button: LongWord); override;
  end;

  TWirelessPopup = class(TPopupWindow)
  private
    FAdapter: LongInt;
    FNetworks: TWirelessNetworkArray;
    FRows: array of TWirelessRow;
    FChosen: Integer;
    FConnectedSsid: string;
    FRadio: TCheckBox;
    FPassword: TEditBox;
    { An enterprise network: the identity beside the password (EAP-PEAP
      with MS-CHAPv2; certificates are set in the Control Panel). }
    FIdentity: TEditBox;
    FEnterprise: Boolean;
    FActionTop: LongInt;
    { Several adapters: a button for each in the heading's row; choosing
      one opens the popup again on it. }
    FAdapterButtons: array of TButton;
    FAdapterIndexes: array of LongInt;
    FOwnerWindow: TControlWindow;
    FLeft, FBottom: LongInt;
    FAutomatic: TCheckBox;
    FConnect: TButton;
    FSettings: TButton;
    FMessage: TLabel;
    { The scan the popup asked for ends a few seconds after it opened:
      until the user starts choosing, the popup opens again with what
      was found (ListTimer, ListTicks). }
    FListTicks: Integer;
    FTouched: Boolean;
    procedure Choose(Index: Integer);
    procedure Reopen;
    procedure AdapterClicked(Sender: TControl);
    procedure ConnectClicked(Sender: TControl);
    procedure RadioClicked(Sender: TControl);
    procedure SettingsClicked(Sender: TControl);
    function NeedsPassword(const Network: TAbiWirelessNetwork): Boolean;
  protected
    procedure TimerFired(TimerId: LongWord); override;
  public
    constructor CreateWirelessPopup(AOwner: TControlWindow; Left, Bottom: LongInt);
    procedure Open;
  end;

implementation

uses
  SysUtils,
  Drawing.Colors,
  Drawing.Rectangles,
  Windowing.Connection,
  Configuration.NetworkStatus,
  Windowing.Protocol,
  Windowing.Theme,
  Controls.Text,
  Controls.Panels,
  Sys.WirelessService,
  Desktop.SmallPictures,
  Desktop.PopupHeading,
  Desktop.Programs,
  Desktop.TaskbarPlace,
  Desktop.Report;

var
  { The adapter last chosen in the popup (-1: the active one). }
  ChosenWirelessAdapter: LongInt = -1;
  { The popup opens again with a scan's results: no new scan then. }
  ReopeningWithResults: Boolean = False;

const
  PopupWidth = 300;
  Margin = 10;
  CaptionHeight = 22;
  RadioHeight = 22;
  RowHeight = 38;
  MaximumRows = 8;
  ListTimer = 1;
  ListTimerMilliseconds = 1000;
  { How long the popup waits for its scan's results (a scan of every
    band takes about 4 s). }
  ListTicksLimit = 12;
  PictureSize = 20;
  TextLeft = PictureSize + 10;
  LineHeight = 16;
  ActionHeight = 92;
  ButtonWidth = 100;
  ButtonHeight = 24;

function SecurityText(const Network: TAbiWirelessNetwork): string;
var
  Security: TWirelessSecurity;
begin
  Security := NetworkSecurity(Network);
  if Security in [SecurityOpen] then
    Result := 'Open'
  else
    Result := 'Secured, ' + SecurityName(Security);
  Result := Result + ' ' + EmDash + ' ' + BandName(Network.Band);
end;

{ --- A row --------------------------------------------------------------- }

procedure TWirelessRow.Paint(var Canvas: TCanvas);
var
  Width: LongInt;
  Heading, Detail: string;
  TextColor: TColor;
begin
  Width := RectangleWidth(PixelBounds);
  TextColor := Theme.FaceText;
  if FChosen then
  begin
    FillRectangle(Canvas, MakeRectangle(0, 0, Width, RectangleHeight(PixelBounds)), Theme.Selection);
    TextColor := Theme.SelectionText;
  end;
  if FChosen then
    DrawWirelessSignal(Canvas, SignalBars(FNetwork.SignalDbm), MakeRectangle(Scaled(4), Scaled(6), Scaled(PictureSize),
      Scaled(PictureSize)), ColorWhite, $FF9DB9E0)
  else
    DrawNotificationPicture(Canvas, NotificationPictureWirelessSignal0 + LongWord(SignalBars(FNetwork.SignalDbm)),
      MakeRectangle(Scaled(4), Scaled(6), Scaled(PictureSize), Scaled(PictureSize)));
  Heading := NetworkSsid(FNetwork);
  if Heading = '' then
    Heading := 'Hidden network';
  Detail := SecurityText(FNetwork);
  if FConnected then
    Detail := 'Connected, ' + StringReplace(Detail, 'Secured, ', '', []);
  DrawTextInBox(Canvas, ControlBoldFace, Heading, MakeRectangle(Scaled(TextLeft), Scaled(3), Width - Scaled(TextLeft),
    Scaled(LineHeight)), AlignTextLeft, TextColor);
  DrawTextInBox(Canvas, ControlFace, Detail, MakeRectangle(Scaled(TextLeft), Scaled(3 + LineHeight),
    Width - Scaled(TextLeft), Scaled(LineHeight)), AlignTextLeft, TextColor);
end;

procedure TWirelessRow.PointerDown(X, Y: LongInt; Button: LongWord);
begin
  FPopup.FTouched := True;
  FPopup.Choose(FIndex);
end;

{ --- The pop-up ----------------------------------------------------------- }

function TWirelessPopup.NeedsPassword(const Network: TAbiWirelessNetwork): Boolean;
var
  Request: TWirelessServiceRequest;
  Reply: TWirelessServiceReply;
  Index: Integer;
begin
  Result := NetworkSecurity(Network) in [SecurityWpa2Personal, SecurityWpa2Wpa3Personal, SecurityWpa3Personal,
    SecurityWpa2Enterprise, SecurityWpa3Enterprise];
  if not Result then
    Exit;
  Request := NewWirelessRequest(WirelessRequestListProfiles);
  if AskWirelessService(Request, Reply) <> 0 then
    Exit;
  for Index := 0 to Integer(Reply.ProfileCount) - 1 do
    if ProfileSsid(Reply.Profiles[Index]) = NetworkSsid(Network) then
      Exit(False);
end;

procedure TWirelessPopup.Choose(Index: Integer);
var
  Position: Integer;
  Connected: Boolean;
begin
  FChosen := Index;
  for Position := 0 to High(FRows) do
  begin
    FRows[Position].FChosen := Position = Index;
    FRows[Position].Invalidate;
  end;
  if (Index < 0) or (Index > High(FRows)) then
  begin
    FConnect.Enabled := False;
    FPassword.Enabled := False;
    FPassword.Visible := False;
    FIdentity.Visible := False;
    Exit;
  end;
  Connected := FRows[Index].FConnected;
  FConnect.Enabled := True;
  if Connected then
    FConnect.Text := '&Disconnect'
  else
    FConnect.Text := '&Connect';
  FPassword.Enabled := not Connected and NeedsPassword(FRows[Index].FNetwork);
  FPassword.Visible := FPassword.Enabled;
  FPassword.Placeholder := 'Password';
  FEnterprise := NetworkSecurity(FRows[Index].FNetwork) in [SecurityWpa2Enterprise, SecurityWpa3Enterprise];
  FIdentity.Visible := FPassword.Enabled and FEnterprise;
  if FIdentity.Visible then
    FPassword.SetBounds(Margin + (PopupWidth - 2 * Margin) div 2 + 3, FActionTop, (PopupWidth - 2 * Margin) div 2 - 3, 22)
  else
    FPassword.SetBounds(Margin, FActionTop, PopupWidth - 2 * Margin, 22);
  FMessage.Text := '';
  if FIdentity.Visible then
    FMessage.Text := 'PEAP; certificates: Network settings';
  Say('wireless-chosen ' + NetworkSsid(FRows[Index].FNetwork));
end;

procedure TWirelessPopup.ConnectClicked(Sender: TControl);
var
  Request: TWirelessServiceRequest;
  Reply: TWirelessServiceReply;
  Network: TAbiWirelessNetwork;
  Error: LongInt;
begin
  if (FChosen < 0) or (FChosen > High(FRows)) then
    Exit;
  Network := FRows[FChosen].FNetwork;
  if FRows[FChosen].FConnected then
  begin
    Request := NewWirelessRequest(WirelessRequestDisconnect);
    Request.AdapterIndex := FAdapter;
    AskWirelessService(Request, Reply);
    Say('wireless-disconnect ' + NetworkSsid(Network));
    Dismiss;
    Exit;
  end;
  if FPassword.Enabled and FEnterprise and (FIdentity.Text = '') then
  begin
    FMessage.Text := 'An enterprise network needs your identity.';
    Exit;
  end;
  if FPassword.Enabled and not FEnterprise and ((Length(FPassword.Text) < 8) or (Length(FPassword.Text) > 63)) then
  begin
    FMessage.Text := 'The password has 8 to 63 characters.';
    Exit;
  end;
  Request := NewWirelessRequest(WirelessRequestConnect);
  Request.AdapterIndex := FAdapter;
  SetWirelessRequestSsid(Request, NetworkSsid(Network));
  if FPassword.Enabled then
    SetWirelessRequestText(Request.Password, FPassword.Text);
  if FPassword.Enabled and FEnterprise then
  begin
    Request.Eap.Method := WirelessEapPeap;
    SetWirelessRequestText(Request.Eap.Identity, FIdentity.Text);
  end;
  if FAutomatic.Checked then
    Request.Flags := WirelessServiceAutoConnect;
  Error := AskWirelessService(Request, Reply);
  FPassword.Text := '';
  if Error <> 0 then
  begin
    FMessage.Text := 'The wireless service did not take it (' + IntToStr(Error) + ').';
    Exit;
  end;
  Say('wireless-connect ' + NetworkSsid(Network));
  Dismiss;
end;

procedure TWirelessPopup.RadioClicked(Sender: TControl);
var
  Request: TWirelessServiceRequest;
  Reply: TWirelessServiceReply;
begin
  Request := NewWirelessRequest(WirelessRequestSetRadio);
  Request.AdapterIndex := FAdapter;
  if FRadio.Checked then
    Request.Flags := WirelessServiceRadioOn;
  AskWirelessService(Request, Reply);
  Say('wireless-radio ' + BoolToStr(FRadio.Checked, 'on', 'off'));
  Dismiss;
end;

procedure TWirelessPopup.SettingsClicked(Sender: TControl);
begin
  Dismiss;
  StartCommand('controlpanel', 'network', 'Control Panel');
end;

{ The strongest access point of each network, the joined one first. }
procedure CollectNetworks(Adapter: LongInt; const ConnectedSsid: string; out Networks: TWirelessNetworkArray);
var
  All: TWirelessNetworkArray;
  Index, Other, Count: Integer;
  Found: Boolean;
  Swap: TAbiWirelessNetwork;
begin
  All := ListWirelessNetworks(Adapter);
  SetLength(Networks, 0);
  Count := 0;
  for Index := 0 to High(All) do
  begin
    if ((All[Index].Flags and WirelessNetworkFromNeighborReport) <> 0) or (All[Index].SsidLength = 0) then
      Continue;
    Found := False;
    for Other := 0 to Count - 1 do
      if NetworkSsid(Networks[Other]) = NetworkSsid(All[Index]) then
      begin
        Found := True;
        if All[Index].SignalDbm > Networks[Other].SignalDbm then
          Networks[Other] := All[Index];
      end;
    if not Found then
    begin
      SetLength(Networks, Count + 1);
      Networks[Count] := All[Index];
      Inc(Count);
    end;
  end;
  for Index := 0 to Count - 1 do
    for Other := Index + 1 to Count - 1 do
      if ((NetworkSsid(Networks[Other]) = ConnectedSsid) and (NetworkSsid(Networks[Index]) <> ConnectedSsid)) or
        ((NetworkSsid(Networks[Index]) <> ConnectedSsid) and (Networks[Other].SignalDbm > Networks[Index].SignalDbm)) then
      begin
        Swap := Networks[Index];
        Networks[Index] := Networks[Other];
        Networks[Other] := Swap;
      end;
  if Count > MaximumRows then
    SetLength(Networks, MaximumRows);
end;

constructor TWirelessPopup.CreateWirelessPopup(AOwner: TControlWindow; Left, Bottom: LongInt);
var
  Adapters: TWirelessAdapterArray;
  Status: TAbiWirelessStatus;
  Anchor, Top, Height, RowsHeight, Index, ActionTop: LongInt;
  Frame: TPanel;
  Empty: TLabel;
  RadioOn: Boolean;
  Chosen: Integer;
  ButtonLeft: LongInt;
begin
  Adapters := ListWirelessAdapters;
  FAdapter := 0;
  RadioOn := False;
  FConnectedSsid := '';
  FOwnerWindow := AOwner;
  FLeft := Left;
  FBottom := Bottom;
  Chosen := ActiveWirelessAdapter(Adapters);
  for Index := 0 to High(Adapters) do
    if LongInt(Adapters[Index].Index) = ChosenWirelessAdapter then
      Chosen := Index;
  if Length(Adapters) > 0 then
  begin
    FAdapter := Adapters[Chosen].Index;
    RadioOn := (Adapters[Chosen].Flags and WirelessAdapterRadioOn) <> 0;
    GetWirelessStatus(FAdapter, Status);
    if Status.State = WirelessStateConnected then
      FConnectedSsid := StatusSsid(Status);
    if RadioOn and not ReopeningWithResults and (Status.State in [WirelessStateIdle, WirelessStateConnected]) then
      RequestWirelessScan(FAdapter);
    ReopeningWithResults := False;
    CollectNetworks(FAdapter, FConnectedSsid, FNetworks);
  end;
  RowsHeight := Length(FNetworks) * RowHeight;
  if RowsHeight = 0 then
    RowsHeight := RowHeight;
  Height := Margin + CaptionHeight + RadioHeight + RowsHeight + ActionHeight + ButtonHeight + Margin;
  Anchor := Left;
  PlaceNextToTaskbarAt(Anchor, Bottom, PopupWidth, Height, Left, Top);
  inherited CreatePopup(AOwner, Left, Top, PopupWidth, Height);
  Frame := TPanel.Create(Root);
  Frame.Edge := PanelRaised;
  Frame.Align := AlignClient;
  CreatePopupHeading(Root, 'Wi-Fi', PopupWidth, Margin, 18);
  if Length(Adapters) > 1 then
  begin
    ButtonLeft := PopupWidth - Margin - Length(Adapters) * 56;
    SetLength(FAdapterButtons, Length(Adapters));
    SetLength(FAdapterIndexes, Length(Adapters));
    for Index := 0 to High(Adapters) do
    begin
      FAdapterButtons[Index] := TButton.Create(Root);
      FAdapterButtons[Index].Text := StrPas(@Adapters[Index].InterfaceName[0]);
      FAdapterButtons[Index].SetBounds(ButtonLeft + Index * 56, Margin - 2, 54, 20);
      FAdapterButtons[Index].Enabled := Index <> Chosen;
      FAdapterButtons[Index].OnClick := @AdapterClicked;
      FAdapterIndexes[Index] := Adapters[Index].Index;
    end;
  end;
  FRadio := TCheckBox.Create(Root);
  FRadio.Text := '&Wi-Fi on';
  FRadio.Checked := RadioOn;
  FRadio.Enabled := Length(Adapters) > 0;
  FRadio.SetBounds(Margin, Margin + CaptionHeight, PopupWidth - 2 * Margin, RadioHeight - 4);
  FRadio.OnClick := @RadioClicked;
  if Length(FNetworks) = 0 then
  begin
    Empty := TLabel.Create(Root);
    Empty.ShowsMnemonic := False;
    if Length(Adapters) = 0 then
      Empty.Text := 'No Wi-Fi adapter.'
    else if not RadioOn then
      Empty.Text := 'Wi-Fi is off.'
    else
      Empty.Text := 'Looking for networks...';
    Empty.SetBounds(Margin, Margin + CaptionHeight + RadioHeight, PopupWidth - 2 * Margin, 18);
  end;
  SetLength(FRows, Length(FNetworks));
  for Index := 0 to High(FNetworks) do
  begin
    FRows[Index] := TWirelessRow.Create(Root);
    FRows[Index].FPopup := Self;
    FRows[Index].FIndex := Index;
    FRows[Index].FNetwork := FNetworks[Index];
    FRows[Index].FConnected := (FConnectedSsid <> '') and (NetworkSsid(FNetworks[Index]) = FConnectedSsid);
    FRows[Index].SetBounds(Margin, Margin + CaptionHeight + RadioHeight + Index * RowHeight, PopupWidth - 2 * Margin,
      RowHeight - 2);
  end;
  ActionTop := Margin + CaptionHeight + RadioHeight + RowsHeight + 6;
  FPassword := TEditBox.Create(Root);
  FPassword.HidesText := True;
  FPassword.MaximumLength := 63;
  FPassword.SetBounds(Margin, ActionTop, PopupWidth - 2 * Margin, 22);
  FActionTop := ActionTop;
  FIdentity := TEditBox.Create(Root);
  FIdentity.MaximumLength := 120;
  FIdentity.Placeholder := 'Identity';
  FIdentity.SetBounds(Margin, ActionTop, (PopupWidth - 2 * Margin) div 2 - 3, 22);
  FIdentity.Visible := False;
  FAutomatic := TCheckBox.Create(Root);
  FAutomatic.Text := 'Connect &automatically';
  FAutomatic.Checked := True;
  FAutomatic.SetBounds(Margin, ActionTop + 28, PopupWidth - 2 * Margin - ButtonWidth - 6, 20);
  FConnect := TButton.Create(Root);
  FConnect.Text := '&Connect';
  FConnect.SetBounds(PopupWidth - Margin - ButtonWidth, ActionTop + 26, ButtonWidth, ButtonHeight);
  FConnect.OnClick := @ConnectClicked;
  FMessage := TLabel.Create(Root);
  FMessage.ShowsMnemonic := False;
  FMessage.Text := '';
  FMessage.SetBounds(Margin, ActionTop + 56, PopupWidth - 2 * Margin, 18);
  FSettings := TButton.Create(Root);
  FSettings.Text := '&Network settings...';
  FSettings.SetBounds(PopupWidth - Margin - 130, Height - Margin - ButtonHeight, 130, ButtonHeight);
  FSettings.OnClick := @SettingsClicked;
  FChosen := -1;
  if Length(FRows) > 0 then
    Choose(0)
  else
    Choose(-1);
end;

procedure TWirelessPopup.AdapterClicked(Sender: TControl);
var
  Index: Integer;
  ReopenOwner: TControlWindow;
  AtLeft, AtBottom: LongInt;
begin
  for Index := 0 to High(FAdapterButtons) do
    if Sender = FAdapterButtons[Index] then
    begin
      ChosenWirelessAdapter := FAdapterIndexes[Index];
      Say('wireless-adapter-chosen ' + FAdapterButtons[Index].Text);
      ReopenOwner := FOwnerWindow;
      AtLeft := FLeft;
      AtBottom := FBottom;
      Dismiss;
      TWirelessPopup.CreateWirelessPopup(ReopenOwner, AtLeft, AtBottom).Open;
      Exit;
    end;
end;

procedure TWirelessPopup.Reopen;
var
  ReopenOwner: TControlWindow;
  AtLeft, AtBottom: LongInt;
begin
  StopTimer(ListTimer);
  ReopenOwner := FOwnerWindow;
  AtLeft := FLeft;
  AtBottom := FBottom;
  Dismiss;
  ReopeningWithResults := True;
  TWirelessPopup.CreateWirelessPopup(ReopenOwner, AtLeft, AtBottom).Open;
end;

procedure TWirelessPopup.TimerFired(TimerId: LongWord);
var
  Status: TAbiWirelessStatus;
  Found: TWirelessNetworkArray;
begin
  if TimerId <> ListTimer then
  begin
    inherited TimerFired(TimerId);
    Exit;
  end;
  Inc(FListTicks);
  if FTouched or (FPassword.Text <> '') or (FListTicks > ListTicksLimit) then
  begin
    StopTimer(ListTimer);
    Exit;
  end;
  GetWirelessStatus(FAdapter, Status);
  if Status.State = WirelessStateScanning then
    Exit;
  CollectNetworks(FAdapter, FConnectedSsid, Found);
  { More networks than shown (the list only grows, so the popup opens
    again a few times at most). }
  if Length(Found) > Length(FNetworks) then
  begin
    Say('wireless-popup-refresh');
    Reopen;
  end;
end;

procedure TWirelessPopup.Open;
var
  Index: Integer;
begin
  Popup;
  if FRadio.Checked then
    StartTimer(ListTimer, ListTimerMilliseconds);
  Say('wireless-popup');
  for Index := 0 to High(FRows) do
    Say(Format('wireless-popup-row %s %s %d', [NetworkSsid(FRows[Index].FNetwork),
      StringReplace(SecurityName(NetworkSecurity(FRows[Index].FNetwork)), ' ', '_', [rfReplaceAll]),
      SignalBars(FRows[Index].FNetwork.SignalDbm)]));
  PrepareToReceive;
  SayPlace('wireless-connect', Self, (FConnect.PixelBounds.Left + FConnect.PixelBounds.Right) div 2,
    (FConnect.PixelBounds.Top + FConnect.PixelBounds.Bottom) div 2);
  SayPlace('wireless-password', Self, (FPassword.PixelBounds.Left + FPassword.PixelBounds.Right) div 2,
    (FPassword.PixelBounds.Top + FPassword.PixelBounds.Bottom) div 2);
  for Index := 0 to High(FRows) do
    SayPlace('wireless-row-' + IntToStr(Index), Self, (FRows[Index].PixelBounds.Left + FRows[Index].PixelBounds.Right)
      div 2, (FRows[Index].PixelBounds.Top + FRows[Index].PixelBounds.Bottom) div 2);
end;

end.
