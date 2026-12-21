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
  The Network page's Wi-Fi tab: the adapter's radio (on or off), the
  networks it found (name, signal, security, band and channel; the one
  joined marked), joining the chosen one (with its password and whether
  to join it by itself later), disconnecting, forgetting a stored
  network, and what the connection is: the access point, band, channel
  and width, security, link rate, signal and the address. Joining and
  storing go through the wireless service (Sys.WirelessService), the
  lists and the status come from the kernel (Sys.Wireless); refreshed
  every second by the page (Refresh), the list after each scan.
}
unit ControlPanel.WirelessTab;

{$mode objfpc}
{$H+}

interface

uses
  Windowing.Windows,
  Controls.Base,
  Controls.Window,
  Controls.Labels,
  Controls.EditBox,
  Controls.Toggles,
  Controls.Buttons,
  Controls.ListView,
  Controls.ComboBox,
  Drawing.Rectangles,
  Abi.SystemCalls,
  Sys.Wireless;

type
  TWirelessTab = class
  private
    FWindow: TControlWindow;
    FAdapter: LongInt;
    FRadio: TCheckBox;
    FScan: TButton;
    FList: TListView;
    FPassword: TEditBox;
    FAutomatic: TCheckBox;
    FConnect: TButton;
    FForget: TButton;
    FStatusLine: TLabel;
    FDetailLine: TLabel;
    { WPA2/WPA3-Enterprise: two rows shown above the password's for an
      enterprise network - the EAP method, identity, the server's name;
      the CA certificate, and for EAP-TLS the client certificate and
      key (files). }
    FEnterprise: array of TControl;
    FEapMethod: TComboBox;
    FIdentity: TEditBox;
    FServerName: TEditBox;
    FCaFile: TEditBox;
    FCertificateFile: TEditBox;
    FKeyFile: TEditBox;
    FListHeight: LongInt;
    FShowingEnterprise: Boolean;
    { Several adapters: which one the tab shows. }
    FAdapterChooser: TComboBox;
    FAdapterIndexes: array of LongInt;
    { The mobile hotspot (access point mode) on the adapter shown. }
    FHotspot: TCheckBox;
    FHotspotText: string;

    FNetworks: TWirelessNetworkArray;
    FShownState: LongWord;
    FTicks: Integer;
    FFilling: Boolean;
    procedure FillList;
    procedure RadioClicked(Sender: TControl);
    procedure ScanClicked(Sender: TControl);
    procedure ConnectClicked(Sender: TControl);
    procedure ForgetClicked(Sender: TControl);
    procedure NetworkChosen(Sender: TControl);
    function ChosenSsid: string;
    procedure ShowEnterprise(Show: Boolean);
    procedure AdapterChosen(Sender: TControl);
    procedure HotspotClicked(Sender: TControl);
    function AddEnterpriseLabel(Tab: TControl; const Text: string; Left, Top, Width: LongInt): TLabel;
    function AddEnterpriseEdit(Tab: TControl; Left, Top, Width: LongInt): TEditBox;
  public
    { Its controls on Tab, which was made Width x Height (logical
      units: its design size). }
    constructor Create(Tab: TControl; Window: TControlWindow; Width, Height: LongInt);
    procedure Refresh;
    procedure TellPlaces;
  end;

implementation

uses
  SysUtils,
  Sys.WirelessService,
  Configuration.NetworkStatus,
  ControlPanel.Report,
  ControlPanel.Pages;

const
  TabMargin = 8;

function Bars(SignalDbm: LongInt): string;
begin
  Result := Format('%d%%', [SignalPercent(SignalDbm)]);
end;

constructor TWirelessTab.Create(Tab: TControl; Window: TControlWindow; Width, Height: LongInt);
var
  Adapters: TWirelessAdapterArray;
  Caption: TLabel;
  RowTop: LongInt;
  Index: Integer;
begin
  { The password's row and the two lines of status along the bottom;
    the list of networks takes the rest. }
  RowTop := Height - 66;
  inherited Create;
  FWindow := Window;
  Adapters := ListWirelessAdapters;
  FAdapter := -1;
  if Length(Adapters) > 0 then
    FAdapter := Adapters[0].Index;
  FRadio := TCheckBox.Create(Tab);
  FRadio.Text := 'Wi-&Fi on';
  FRadio.SetBounds(TabMargin, 4, 140, 20);
  FRadio.Checked := (Length(Adapters) > 0) and ((Adapters[0].Flags and WirelessAdapterRadioOn) <> 0);
  FRadio.Enabled := FAdapter >= 0;
  FRadio.OnClick := @RadioClicked;
  if Length(Adapters) > 1 then
  begin
    FAdapterChooser := TComboBox.Create(Tab);
    SetLength(FAdapterIndexes, Length(Adapters));
    for Index := 0 to High(Adapters) do
    begin
      FAdapterChooser.Items.Add(StrPas(@Adapters[Index].InterfaceName[0]));
      FAdapterIndexes[Index] := Adapters[Index].Index;
    end;
    FAdapterChooser.ItemIndex := 0;
    FAdapterChooser.SetBounds(TabMargin + 146, 2, 90, 22);
    FAdapterChooser.OnChange := @AdapterChosen;
  end;
  FHotspot := TCheckBox.Create(Tab);
  FHotspot.Text := '&Hotspot';
  FHotspot.SetBounds(TabMargin + 242, 4, 90, 20);
  FHotspot.Enabled := (Length(Adapters) > 0) and ((Adapters[0].Flags and WirelessAdapterAccessPoint) <> 0);
  FHotspot.OnClick := @HotspotClicked;
  FScan := TButton.Create(Tab);
  FScan.Text := 'S&can';
  FScan.SetBounds(Width - TabMargin - 80, 2, 80, 22);
  FScan.Anchors := KeepTopRight;
  FScan.OnClick := @ScanClicked;
  FScan.Enabled := FAdapter >= 0;
  FList := TListView.Create(Tab);
  FList.SetBounds(TabMargin, 28, Width - 2 * TabMargin, RowTop - 6 - 28);
  FList.Anchors := StretchBoth;
  FList.AddColumn('Network', 128);
  FList.AddColumn('Signal', 50);
  FList.AddColumn('Security', 132);
  FList.AddColumn('Band', 84);
  FList.SpringColumn := 0;
  FList.OnChange := @NetworkChosen;
  Caption := TLabel.Create(Tab);
  Caption.Text := '&Password:';
  Caption.SetBounds(TabMargin, RowTop + 4, 66, 18);
  Caption.Anchors := KeepBottomLeft;
  FPassword := TEditBox.Create(Tab);
  FPassword.HidesText := True;
  FPassword.MaximumLength := 63;
  FPassword.SetBounds(TabMargin + 68, RowTop + 1, 112, 22);
  FPassword.Anchors := KeepBottomLeft;
  FAutomatic := TCheckBox.Create(Tab);
  FAutomatic.Text := 'A&uto';
  FAutomatic.Checked := True;
  FAutomatic.SetBounds(TabMargin + 186, RowTop + 2, 60, 20);
  FAutomatic.Anchors := KeepBottomLeft;
  FConnect := TButton.Create(Tab);
  FConnect.Text := 'C&onnect';
  FConnect.SetBounds(Width - TabMargin - 2 * 78 - 4, RowTop, 78, 24);
  FConnect.Anchors := KeepBottomRight;
  FConnect.OnClick := @ConnectClicked;
  FForget := TButton.Create(Tab);
  FForget.Text := 'For&get';
  FForget.SetBounds(Width - TabMargin - 78, RowTop, 78, 24);
  FForget.Anchors := KeepBottomRight;
  FForget.OnClick := @ForgetClicked;
  FListHeight := RowTop - 6 - 28;
  FEapMethod := TComboBox.Create(Tab);
  FEapMethod.Items.Add('PEAP');
  FEapMethod.Items.Add('TTLS');
  FEapMethod.Items.Add('TLS');
  FEapMethod.ItemIndex := 0;
  AddEnterpriseLabel(Tab, '&EAP:', TabMargin, RowTop - 54 + 4, 34);
  FEapMethod.SetBounds(TabMargin + 36, RowTop - 54 + 1, 68, 22);
  FEapMethod.Anchors := KeepBottomLeft;
  SetLength(FEnterprise, Length(FEnterprise) + 1);
  FEnterprise[High(FEnterprise)] := FEapMethod;
  AddEnterpriseLabel(Tab, '&Identity:', TabMargin + 110, RowTop - 54 + 4, 52);
  FIdentity := AddEnterpriseEdit(Tab, TabMargin + 164, RowTop - 54 + 1, 120);
  AddEnterpriseLabel(Tab, 'Ser&ver:', TabMargin + 290, RowTop - 54 + 4, 44);
  FServerName := AddEnterpriseEdit(Tab, TabMargin + 336, RowTop - 54 + 1, Width - 2 * TabMargin - 336);
  FServerName.Anchors := StretchAcrossBottom;
  AddEnterpriseLabel(Tab, 'C&A file:', TabMargin, RowTop - 27 + 4, 50);
  FCaFile := AddEnterpriseEdit(Tab, TabMargin + 52, RowTop - 27 + 1, 120);
  AddEnterpriseLabel(Tab, 'Cer&t:', TabMargin + 178, RowTop - 27 + 4, 32);
  FCertificateFile := AddEnterpriseEdit(Tab, TabMargin + 212, RowTop - 27 + 1, 110);
  AddEnterpriseLabel(Tab, '&Key:', TabMargin + 328, RowTop - 27 + 4, 28);
  FKeyFile := AddEnterpriseEdit(Tab, TabMargin + 358, RowTop - 27 + 1, Width - 2 * TabMargin - 358);
  FKeyFile.Anchors := StretchAcrossBottom;
  ShowEnterprise(False);
  FStatusLine := TLabel.Create(Tab);
  FStatusLine.ShowsMnemonic := False;
  FStatusLine.SetBounds(TabMargin, RowTop + 29, Width - 2 * TabMargin, 18);
  FStatusLine.Anchors := StretchAcrossBottom;
  FStatusLine.WordWrap := True;
  FDetailLine := TLabel.Create(Tab);
  FDetailLine.ShowsMnemonic := False;
  FDetailLine.SetBounds(TabMargin, RowTop + 47, Width - 2 * TabMargin, 18);
  FDetailLine.Anchors := StretchAcrossBottom;
  FDetailLine.WordWrap := True;
  { A long name or rate wraps upwards: the password's row moves up, the
    list gives up the height. }
  Tab.ReflowsWrappedChildren := True;
  FShownState := $FFFF;
  if FAdapter < 0 then
    FStatusLine.Text := 'This machine has no Wi-Fi adapter.'
  else
  begin
    FillList;
    Refresh;
  end;
end;

function TWirelessTab.AddEnterpriseLabel(Tab: TControl; const Text: string; Left, Top, Width: LongInt): TLabel;
begin
  Result := TLabel.Create(Tab);
  Result.Text := Text;
  Result.SetBounds(Left, Top, Width, 18);
  Result.Anchors := KeepBottomLeft;
  SetLength(FEnterprise, Length(FEnterprise) + 1);
  FEnterprise[High(FEnterprise)] := Result;
end;

function TWirelessTab.AddEnterpriseEdit(Tab: TControl; Left, Top, Width: LongInt): TEditBox;
begin
  Result := TEditBox.Create(Tab);
  Result.MaximumLength := 120;
  Result.SetBounds(Left, Top, Width, 22);
  Result.Anchors := KeepBottomLeft;
  SetLength(FEnterprise, Length(FEnterprise) + 1);
  FEnterprise[High(FEnterprise)] := Result;
end;

function InterfaceNameOf(Adapter: LongInt): string; forward;

procedure TWirelessTab.HotspotClicked(Sender: TControl);
const
  Letters = 'abcdefghjkmnpqrstuvwxyz23456789';
var
  Request: TWirelessServiceRequest;
  Reply: TWirelessServiceReply;
  Password, Name: string;
  Index: Integer;
  Error: LongInt;
begin
  Request := NewWirelessRequest(WirelessRequestHotspot);
  Request.AdapterIndex := FAdapter;
  if FHotspot.Checked then
  begin
    { A name from the adapter and a fresh password, shown below. }
    Name := 'FreePascalOS ' + InterfaceNameOf(FAdapter);
    Password := '';
    Randomize;
    for Index := 1 to 10 do
      Password := Password + Letters[1 + Random(Length(Letters))];
    Request.Flags := WirelessServiceHotspotOn;
    Request.Security := ProfileSecurityWpa3;
    SetWirelessRequestSsid(Request, Name);
    SetWirelessRequestText(Request.Password, Password);
    Error := AskWirelessService(Request, Reply);
    if Error <> 0 then
    begin
      FHotspot.Checked := False;
      FStatusLine.Text := 'The hotspot could not start (error ' + IntToStr(Error) + ').';
      Exit;
    end;
    FHotspotText := Format('Hotspot "%s" (WPA3), password %s', [Name, Password]);
    FStatusLine.Text := FHotspotText;
  end
  else
  begin
    AskWirelessService(Request, Reply);
    FHotspotText := '';
    FStatusLine.Text := 'The hotspot is off.';
  end;
  Say('wireless-tab-hotspot ' + BoolToStr(FHotspot.Checked, 'on', 'off'));
end;

procedure TWirelessTab.AdapterChosen(Sender: TControl);
var
  Status: TAbiWirelessStatus;
begin
  if (FAdapterChooser = nil) or (FAdapterChooser.ItemIndex < 0) then
    Exit;
  FAdapter := FAdapterIndexes[FAdapterChooser.ItemIndex];
  GetWirelessStatus(FAdapter, Status);
  FRadio.Checked := Status.State <> WirelessStateRadioOff;
  FShownState := $FFFF;
  FillList;
  Refresh;
  Say('wireless-tab-adapter ' + FAdapterChooser.Items[FAdapterChooser.ItemIndex]);
end;

procedure TWirelessTab.ShowEnterprise(Show: Boolean);
var
  Index: Integer;
  Box: TRectangle;
begin
  for Index := 0 to High(FEnterprise) do
    FEnterprise[Index].Visible := Show;
  if Show = FShowingEnterprise then
    Exit;
  FShowingEnterprise := Show;
  { The list gives the two rows' height. }
  Box := FList.Bounds;
  if Show then
    FList.SetBounds(Box.Left, Box.Top, Box.Right - Box.Left, Box.Bottom - Box.Top - 54)
  else
    FList.SetBounds(Box.Left, Box.Top, Box.Right - Box.Left, Box.Bottom - Box.Top + 54);
end;

function TWirelessTab.ChosenSsid: string;
begin
  Result := '';
  if (FList.ItemIndex >= 0) and (FList.ItemIndex <= High(FNetworks)) then
    Result := NetworkSsid(FNetworks[FList.ItemIndex]);
end;

procedure TWirelessTab.FillList;
var
  All: TWirelessNetworkArray;
  Index, Other, Count: Integer;
  Found: Boolean;
  Swap: TAbiWirelessNetwork;
  Chosen, Name: string;
begin
  Chosen := ChosenSsid;
  All := ListWirelessNetworks(FAdapter);
  SetLength(FNetworks, 0);
  Count := 0;
  for Index := 0 to High(All) do
  begin
    if ((All[Index].Flags and WirelessNetworkFromNeighborReport) <> 0) or (All[Index].SsidLength = 0) then
      Continue;
    Found := False;
    for Other := 0 to Count - 1 do
      if NetworkSsid(FNetworks[Other]) = NetworkSsid(All[Index]) then
      begin
        Found := True;
        if (All[Index].SignalDbm > FNetworks[Other].SignalDbm) or ((All[Index].Flags and WirelessNetworkCurrent) <> 0) then
          FNetworks[Other] := All[Index];
      end;
    if not Found then
    begin
      SetLength(FNetworks, Count + 1);
      FNetworks[Count] := All[Index];
      Inc(Count);
    end;
  end;
  for Index := 0 to Count - 1 do
    for Other := Index + 1 to Count - 1 do
      if FNetworks[Other].SignalDbm > FNetworks[Index].SignalDbm then
      begin
        Swap := FNetworks[Index];
        FNetworks[Index] := FNetworks[Other];
        FNetworks[Other] := Swap;
      end;
  FFilling := True;
  FList.Clear;
  for Index := 0 to Count - 1 do
  begin
    Name := NetworkSsid(FNetworks[Index]);
    if (FNetworks[Index].Flags and WirelessNetworkCurrent) <> 0 then
      Name := Name + ' (connected)';
    FList.AddRow([Name, Bars(FNetworks[Index].SignalDbm), SecurityName(NetworkSecurity(FNetworks[Index])),
      Format('%s, %d', [BandName(FNetworks[Index].Band), FNetworks[Index].Channel])]);
  end;
  for Index := 0 to Count - 1 do
    if NetworkSsid(FNetworks[Index]) = Chosen then
      FList.ItemIndex := Index;
  FFilling := False;
  Say('wireless-tab-networks ' + IntToStr(Count));
end;

procedure TWirelessTab.NetworkChosen(Sender: TControl);
var
  Security: TWirelessSecurity;
begin
  if FFilling or (FList.ItemIndex < 0) or (FList.ItemIndex > High(FNetworks)) then
    Exit;
  Security := NetworkSecurity(FNetworks[FList.ItemIndex]);
  FPassword.Enabled := Security in [SecurityWpa2Personal, SecurityWpa2Wpa3Personal, SecurityWpa3Personal,
    SecurityWpa2Enterprise, SecurityWpa3Enterprise];
  ShowEnterprise(Security in [SecurityWpa2Enterprise, SecurityWpa3Enterprise]);
  if (FNetworks[FList.ItemIndex].Flags and WirelessNetworkCurrent) <> 0 then
    FConnect.Text := '&Disconnect'
  else
    FConnect.Text := 'C&onnect';
end;

function InterfaceNameOf(Adapter: LongInt): string;
var
  Adapters: TWirelessAdapterArray;
  Index: Integer;
begin
  Result := 'wlan0';
  Adapters := ListWirelessAdapters;
  for Index := 0 to High(Adapters) do
    if LongInt(Adapters[Index].Index) = Adapter then
      Exit(StrPas(@Adapters[Index].InterfaceName[0]));
end;

function AddressOf(const Name: string): string;
var
  List: TInterfaceStatusList;
  Index: Integer;
begin
  Result := '';
  if ListInterfaceStatus(List) <> ErrorNone then
    Exit;
  for Index := 0 to High(List) do
    if List[Index].Name = Name then
      Exit(List[Index].Address);
end;

procedure TWirelessTab.Refresh;
var
  Status: TAbiWirelessStatus;
  Request: TWirelessServiceRequest;
  Reply: TWirelessServiceReply;
  Address: string;
begin
  if FAdapter < 0 then
    Exit;
  Inc(FTicks);
  GetWirelessStatus(FAdapter, Status);
  if (Status.State <> FShownState) or (FTicks mod 5 = 0) then
  begin
    if (FShownState = WirelessStateScanning) or (Status.State <> FShownState) then
      FillList;
    FShownState := Status.State;
  end;
  FRadio.Checked := Status.State <> WirelessStateRadioOff;
  if (Status.State <> WirelessStateAccessPoint) and FHotspot.Checked and (FHotspotText = '') then
    FHotspot.Checked := False;
  case Status.State of
    WirelessStateConnected:
      begin
        Address := AddressOf(InterfaceNameOf(FAdapter));
        FStatusLine.Text := Format('Connected to %s (%s), %s', [StatusSsid(Status), BssidText(Status.Bssid),
          KeyManagementName(Status.KeyManagement) + '/' + CipherName(Status.PairwiseCipher)]);
        FDetailLine.Text := Format('%s ch. %d (%d MHz), %s, %d dBm%s; country %s (%s)', [BandName(Status.Band),
          Status.Channel, Status.ChannelWidth, RateText(Status.TransmitRate), Status.SignalDbm,
          BoolToStr(Address <> '', ', ' + Address, ''), Status.Country[0] + Status.Country[1],
          CountrySourceText(Status.CountrySource)]);
      end;
    WirelessStateAccessPoint:
      begin
        FHotspot.Checked := True;
        if FHotspotText <> '' then
          FStatusLine.Text := FHotspotText
        else
          FStatusLine.Text := 'Hotspot "' + StatusSsid(Status) + '" is on.';
        FDetailLine.Text := Format('%s ch. %d, %s', [BandName(Status.Band), Status.Channel,
          KeyManagementName(Status.KeyManagement)]);
      end;
    WirelessStateRadioOff:
      begin
        FStatusLine.Text := 'Wi-Fi is off.';
        FDetailLine.Text := '';
      end;
    WirelessStateIdle, WirelessStateScanning:
      begin
        Request := NewWirelessRequest(WirelessRequestStatus);
        if (AskWirelessService(Request, Reply) = 0) and (Reply.Message[0] <> #0) then
          FStatusLine.Text := 'Not connected: ' + StrPas(@Reply.Message[0])
        else
          FStatusLine.Text := 'Not connected.';
        FDetailLine.Text := Format('Country %s (%s)', [Status.Country[0] + Status.Country[1],
          CountrySourceText(Status.CountrySource)]);
      end;
  else
    begin
      FStatusLine.Text := 'Connecting to ' + StatusSsid(Status) + ' (' + WirelessStateName(Status.State) + ')...';
      FDetailLine.Text := '';
    end;
  end;
end;

procedure TWirelessTab.RadioClicked(Sender: TControl);
var
  Request: TWirelessServiceRequest;
  Reply: TWirelessServiceReply;
begin
  Request := NewWirelessRequest(WirelessRequestSetRadio);
  Request.AdapterIndex := FAdapter;
  if FRadio.Checked then
    Request.Flags := WirelessServiceRadioOn;
  AskWirelessService(Request, Reply);
  Say('wireless-tab-radio ' + BoolToStr(FRadio.Checked, 'on', 'off'));
end;

procedure TWirelessTab.ScanClicked(Sender: TControl);
begin
  RequestWirelessScan(FAdapter);
  FStatusLine.Text := 'Scanning...';
end;

procedure TWirelessTab.ConnectClicked(Sender: TControl);
var
  Request: TWirelessServiceRequest;
  Reply: TWirelessServiceReply;
  Error: LongInt;
begin
  if ChosenSsid = '' then
    Exit;
  if (FNetworks[FList.ItemIndex].Flags and WirelessNetworkCurrent) <> 0 then
  begin
    Request := NewWirelessRequest(WirelessRequestDisconnect);
    Request.AdapterIndex := FAdapter;
    AskWirelessService(Request, Reply);
    Exit;
  end;
  if FPassword.Enabled and not FShowingEnterprise and (FPassword.Text <> '') and ((Length(FPassword.Text) < 8) or
    (Length(FPassword.Text) > 63)) then
  begin
    FStatusLine.Text := 'The password has 8 to 63 characters.';
    Exit;
  end;
  Request := NewWirelessRequest(WirelessRequestConnect);
  Request.AdapterIndex := FAdapter;
  SetWirelessRequestSsid(Request, ChosenSsid);
  if FPassword.Enabled then
    SetWirelessRequestText(Request.Password, FPassword.Text);
  if FAutomatic.Checked then
    Request.Flags := WirelessServiceAutoConnect;
  if FShowingEnterprise then
  begin
    if FIdentity.Text = '' then
    begin
      FStatusLine.Text := 'An enterprise network needs an identity (and a password, or a certificate for TLS).';
      Exit;
    end;
    Request.Eap.Method := WirelessEapPeap + LongWord(FEapMethod.ItemIndex);
    SetWirelessRequestText(Request.Eap.Identity, FIdentity.Text);
    SetWirelessRequestText(Request.Eap.ServerName, FServerName.Text);
    SetWirelessRequestText(Request.Eap.CaCertificate, FCaFile.Text);
    SetWirelessRequestText(Request.Eap.ClientCertificate, FCertificateFile.Text);
    SetWirelessRequestText(Request.Eap.PrivateKey, FKeyFile.Text);
  end;
  Error := AskWirelessService(Request, Reply);
  FPassword.Text := '';
  if Error <> 0 then
    FStatusLine.Text := 'The wireless service did not take it (error ' + IntToStr(Error) + ').'
  else
    FStatusLine.Text := 'Connecting to ' + ChosenSsid + '...';
  Say('wireless-tab-connect ' + ChosenSsid);
end;

procedure TWirelessTab.ForgetClicked(Sender: TControl);
var
  Request: TWirelessServiceRequest;
  Reply: TWirelessServiceReply;
  Error: LongInt;
begin
  if ChosenSsid = '' then
    Exit;
  Request := NewWirelessRequest(WirelessRequestForget);
  SetWirelessRequestSsid(Request, ChosenSsid);
  Error := AskWirelessService(Request, Reply);
  if Error = ErrorAccessDenied then
    FStatusLine.Text := 'Forgetting a network needs an administrator (wifi forget, as root).'
  else if Error <> 0 then
    FStatusLine.Text := ChosenSsid + ' is not stored.'
  else
    FStatusLine.Text := ChosenSsid + ' is forgotten.';
end;

procedure TWirelessTab.TellPlaces;
begin
  SayControlPlace('wireless-tab-radio', FWindow, FRadio);
  SayControlPlace('wireless-tab-list', FWindow, FList);
  SayControlPlace('wireless-tab-password', FWindow, FPassword);
  SayControlPlace('wireless-tab-connect', FWindow, FConnect);
  SayControlPlace('wireless-tab-identity', FWindow, FIdentity);
end;

end.
