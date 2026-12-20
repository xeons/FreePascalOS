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
  The Bluetooth page: Bluetooth on or off, visible to other devices or
  not, looking for devices, and the devices known (paired, found,
  connected: name, kind, state, signal) with Pair, Connect, Disconnect
  and Remove (an administrator's) for the one chosen. Pairing asks its
  questions in dialogs (SystemPanels.BluetoothPairing). Everything goes
  through the Bluetooth service (Sys.BluetoothService), asked again
  every second while the page is shown. Changes are made at once: the
  page is never modified.
}
unit ControlPanel.BluetoothPage;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Base,
  Controls.Window,
  Controls.Labels,
  Controls.Toggles,
  Controls.Buttons,
  Controls.ListView,
  Abi.SystemCalls,
  Sys.BluetoothService,
  ControlPanel.Pages;

type
  TBluetoothPage = class(TSettingsPage)
  private
    FPower: TCheckBox;
    FVisible: TCheckBox;
    FScan: TButton;
    FAdapterLine: TLabel;
    FList: TListView;
    FPair: TButton;
    FConnect: TButton;
    FDisconnect: TButton;
    FRemove: TButton;
    FStatusLine: TLabel;
    FReply: TBluetoothServiceReply;
    FServiceRuns: Boolean;
    FShownDevices: string;
    FAddresses: array of TAbiBluetoothAddress;
    FAddressTypes: array of Byte;
    FFilling: Boolean;
    FAsking: Boolean;
    FPairing: Boolean;
    FPairingName: string;
    FPairingSerial: LongWord;
    procedure Ask(Code, Value: LongWord);
    procedure AskForChosen(Code: LongWord; const Doing: string);
    procedure PowerClicked(Sender: TControl);
    procedure VisibleClicked(Sender: TControl);
    procedure ScanClicked(Sender: TControl);
    procedure PairClicked(Sender: TControl);
    procedure ConnectClicked(Sender: TControl);
    procedure DisconnectClicked(Sender: TControl);
    procedure RemoveClicked(Sender: TControl);
    procedure DeviceChosen(Sender: TControl);
    function Chosen: Integer;
    function ChosenName: string;
    procedure Refresh;
    procedure FillList;
    procedure ShowButtons;
    procedure FollowPairing;
  protected
    procedure LoadSettings; override;
  public
    constructor CreatePage(AParent: TControl; AWindow: TControlWindow; const ATitle: string); override;
    function PageName: string; override;
    procedure Tick; override;
    procedure TellPlaces; override;
  end;

implementation

uses
  SysUtils,
  Sys.Errors,
  Sys.Processes,
  SystemPanels.BluetoothPairing,
  ControlPanel.Report;

constructor TBluetoothPage.CreatePage(AParent: TControl; AWindow: TControlWindow; const ATitle: string);
var
  ButtonTop: LongInt;
begin
  inherited CreatePage(AParent, AWindow, ATitle);
  FPower := TCheckBox.Create(Self);
  FPower.Text := '&Bluetooth on';
  FPower.SetBounds(PageMargin, 26, 120, 20);
  FPower.OnClick := @PowerClicked;
  FVisible := TCheckBox.Create(Self);
  FVisible.Text := '&Visible to other devices';
  FVisible.SetBounds(PageMargin + 126, 26, 180, 20);
  FVisible.OnClick := @VisibleClicked;
  FScan := TButton.Create(Self);
  FScan.Text := '&Look for devices';
  FScan.SetBounds(PageWidth - PageMargin - 116, 24, 116, 24);
  FScan.Anchors := KeepTopRight;
  FScan.OnClick := @ScanClicked;
  FAdapterLine := TLabel.Create(Self);
  FAdapterLine.ShowsMnemonic := False;
  FAdapterLine.WordWrap := True;
  FAdapterLine.SetBounds(PageMargin, 52, PageWidth - 2 * PageMargin, 18);
  FAdapterLine.Anchors := StretchAcross;
  ButtonTop := PageHeight - PageMargin - 24 - 22;
  FList := TListView.Create(Self);
  FList.SetBounds(PageMargin, 74, PageWidth - 2 * PageMargin, ButtonTop - 6 - 74);
  FList.Anchors := StretchBoth;
  FList.AddColumn('Device', 150);
  FList.AddColumn('Kind', 90);
  FList.AddColumn('State', 110);
  FList.AddColumn('Signal', 60);
  FList.SpringColumn := 0;
  FList.OnChange := @DeviceChosen;
  FList.OnActivate := @ConnectClicked;
  FPair := TButton.Create(Self);
  FPair.Text := '&Pair';
  FPair.SetBounds(PageMargin, ButtonTop, 80, 24);
  FPair.Anchors := KeepBottomLeft;
  FPair.OnClick := @PairClicked;
  FConnect := TButton.Create(Self);
  FConnect.Text := '&Connect';
  FConnect.SetBounds(PageMargin + 86, ButtonTop, 80, 24);
  FConnect.Anchors := KeepBottomLeft;
  FConnect.OnClick := @ConnectClicked;
  FDisconnect := TButton.Create(Self);
  FDisconnect.Text := '&Disconnect';
  FDisconnect.SetBounds(PageMargin + 172, ButtonTop, 86, 24);
  FDisconnect.Anchors := KeepBottomLeft;
  FDisconnect.OnClick := @DisconnectClicked;
  FRemove := TButton.Create(Self);
  FRemove.Text := '&Remove';
  FRemove.SetBounds(PageWidth - PageMargin - 80, ButtonTop, 80, 24);
  FRemove.Anchors := KeepBottomRight;
  FRemove.OnClick := @RemoveClicked;
  FStatusLine := TLabel.Create(Self);
  FStatusLine.ShowsMnemonic := False;
  FStatusLine.WordWrap := True;
  FStatusLine.SetBounds(PageMargin, ButtonTop + 28, PageWidth - 2 * PageMargin, 18);
  FStatusLine.Anchors := StretchAcrossBottom;
  ReflowsWrappedChildren := True;
end;

function TBluetoothPage.PageName: string;
begin
  Result := 'bluetooth';
end;

procedure TBluetoothPage.LoadSettings;
begin
  Refresh;
end;

procedure TBluetoothPage.Tick;
begin
  if not FAsking then
    Refresh;
end;

function TBluetoothPage.Chosen: Integer;
begin
  Result := FList.ItemIndex;
  if (Result < 0) or (Result > High(FAddresses)) then
    Result := -1;
end;

function TBluetoothPage.ChosenName: string;
var
  Index: Integer;
begin
  Result := '';
  if Chosen < 0 then
    Exit;
  for Index := 0 to Integer(FReply.DeviceCount) - 1 do
    if SameAddress(FReply.Devices[Index].Address, FAddresses[Chosen]) then
      Exit(BluetoothDeviceName(FReply.Devices[Index]));
end;

procedure TBluetoothPage.Refresh;
var
  Request: TBluetoothServiceRequest;
  State: TAbiBluetoothState;
  Usable: Boolean;
begin
  Request := NewBluetoothRequest(BluetoothRequestStatus);
  FServiceRuns := AskBluetoothService(Request, FReply) = ErrorNone;
  State := FReply.State;
  Usable := FServiceRuns and (State.Present <> 0) and (State.Setup = BluetoothSetupReady);
  FFilling := True;
  FPower.Checked := Usable and (State.Powered <> 0);
  FVisible.Checked := Usable and (State.Discoverable <> 0);
  FFilling := False;
  FPower.Enabled := Usable;
  FVisible.Enabled := Usable and (State.Powered <> 0);
  FScan.Enabled := Usable and (State.Powered <> 0) and (State.Scanning = 0);
  if not FServiceRuns then
    FAdapterLine.Text := 'The Bluetooth service is not running.'
  else if State.Present = 0 then
    FAdapterLine.Text := 'This computer has no Bluetooth adapter.'
  else
    FAdapterLine.Text := Format('%s, %s: %s', [StrPas(@State.Adapter[0]), BluetoothAddressText(State.Address),
      BluetoothStateText(State)]);
  FillList;
  ShowButtons;
  FollowPairing;
end;

procedure TBluetoothPage.FillList;
var
  Signature, Signal: string;
  Index, Row: Integer;
  Device: TAbiBluetoothDevice;
  Kept: TAbiBluetoothAddress;
  HadChoice: Boolean;
begin
  Signature := '';
  for Index := 0 to Integer(FReply.DeviceCount) - 1 do
    with FReply.Devices[Index] do
      Signature := Signature + BluetoothAddressText(Address) + IntToStr(Flags) + StrPas(@Name[0]) + IntToStr(Rssi div 4) + ';';
  if Signature = FShownDevices then
    Exit;
  FShownDevices := Signature;
  HadChoice := Chosen >= 0;
  if HadChoice then
    Kept := FAddresses[Chosen];
  FFilling := True;
  FList.Clear;
  SetLength(FAddresses, FReply.DeviceCount);
  SetLength(FAddressTypes, FReply.DeviceCount);
  Row := -1;
  for Index := 0 to Integer(FReply.DeviceCount) - 1 do
  begin
    Device := FReply.Devices[Index];
    FAddresses[Index] := Device.Address;
    FAddressTypes[Index] := Device.AddressType;
    if Device.Rssi <> 0 then
      Signal := Format('%d dBm', [Device.Rssi])
    else
      Signal := '';
    FList.AddRow([BluetoothDeviceName(Device), BluetoothDeviceKind(Device), BluetoothDeviceStateText(Device), Signal]);
    if HadChoice and SameAddress(Kept, Device.Address) then
      Row := Index;
  end;
  if Row >= 0 then
    FList.ItemIndex := Row;
  FFilling := False;
  Say('bluetooth-page-devices ' + IntToStr(FReply.DeviceCount));
end;

procedure TBluetoothPage.ShowButtons;
var
  Index: Integer;
  Flags: LongWord;
  On: Boolean;
begin
  Flags := 0;
  Index := Chosen;
  if Index >= 0 then
    Flags := FReply.Devices[Index].Flags;
  On := FServiceRuns and (FReply.State.Powered <> 0) and (FReply.State.Setup = BluetoothSetupReady);
  FPair.Enabled := On and (Index >= 0) and ((Flags and BluetoothDevicePaired) = 0) and not FPairing;
  FConnect.Enabled := On and (Index >= 0) and ((Flags and BluetoothDevicePaired) <> 0) and
    ((Flags and BluetoothDeviceConnected) = 0);
  FDisconnect.Enabled := On and (Index >= 0) and ((Flags and BluetoothDeviceConnected) <> 0);
  FRemove.Enabled := FServiceRuns and (Index >= 0) and ((Flags and BluetoothDevicePaired) <> 0);
end;

{ A pairing started here: its questions, then how it ended. }
procedure TBluetoothPage.FollowPairing;
var
  Question: TBluetoothQuestion;
begin
  Question := FReply.Question;
  if (Question.Kind <> 0) and (Question.AskedBy = QWord(CurrentProcessId)) and not FAsking then
  begin
    FAsking := True;
    try
      AnswerBluetoothQuestion(Window, Question);
    finally
      FAsking := False;
    end;
  end;
  if FPairing and (FReply.PairingSerial <> FPairingSerial) then
  begin
    FPairing := False;
    if FReply.PairingStatus = 0 then
      FStatusLine.Text := 'Paired with ' + FPairingName + '.'
    else
      FStatusLine.Text := Format('Pairing with %s failed: %s.', [FPairingName, BluetoothStatusText(FReply.PairingStatus)]);
    Say('bluetooth-page-paired ' + IntToStr(FReply.PairingStatus));
    ShowButtons;
  end;
end;

procedure TBluetoothPage.Ask(Code, Value: LongWord);
var
  Request: TBluetoothServiceRequest;
  Reply: TBluetoothServiceReply;
  Error: LongInt;
begin
  Request := NewBluetoothRequest(Code);
  Request.Value := Value;
  Error := AskBluetoothService(Request, Reply);
  if Error <> ErrorNone then
    FStatusLine.Text := 'The Bluetooth service did not take it: ' + StrPas(ErrorMessage(Error)) + '.';
  Refresh;
end;

procedure TBluetoothPage.AskForChosen(Code: LongWord; const Doing: string);
var
  Request: TBluetoothServiceRequest;
  Reply: TBluetoothServiceReply;
  Error: LongInt;
begin
  if Chosen < 0 then
    Exit;
  Request := NewBluetoothRequest(Code);
  Request.Address := FAddresses[Chosen];
  Request.AddressType := FAddressTypes[Chosen];
  if Code = BluetoothRequestRemove then
    Error := SendBluetoothAsAdministrator(Window, Request, Reply)
  else
    Error := AskBluetoothService(Request, Reply);
  if Error = ErrorNone then
    FStatusLine.Text := Doing + ' ' + ChosenName + '...'
  else if Error = ErrorAccessDenied then
    FStatusLine.Text := 'Removing a device needs an administrator.'
  else if Error = ErrorBusy then
    FStatusLine.Text := 'Bluetooth is busy connecting another device; try again in a moment.'
  else if Error <> ErrorInterrupted then
    FStatusLine.Text := 'The Bluetooth service did not take it: ' + StrPas(ErrorMessage(Error)) + '.';
  if (Code = BluetoothRequestPair) and (Error = ErrorNone) then
  begin
    FPairing := True;
    FPairingName := ChosenName;
    FPairingSerial := Reply.PairingSerial;
  end;
  if (Code = BluetoothRequestRemove) and (Error = ErrorNone) then
    FStatusLine.Text := ChosenName + ' is removed.';
  Say('bluetooth-page-request ' + IntToStr(Code) + ' ' + IntToStr(Error));
  Refresh;
end;

procedure TBluetoothPage.PowerClicked(Sender: TControl);
begin
  if not FFilling then
    Ask(BluetoothRequestPower, Ord(FPower.Checked));
end;

procedure TBluetoothPage.VisibleClicked(Sender: TControl);
begin
  if not FFilling then
    Ask(BluetoothRequestDiscoverable, Ord(FVisible.Checked));
end;

procedure TBluetoothPage.ScanClicked(Sender: TControl);
begin
  FStatusLine.Text := 'Looking for devices: put them in pairing mode.';
  Ask(BluetoothRequestScan, 1);
end;

procedure TBluetoothPage.PairClicked(Sender: TControl);
begin
  AskForChosen(BluetoothRequestPair, 'Pairing with');
end;

procedure TBluetoothPage.ConnectClicked(Sender: TControl);
begin
  if FConnect.Enabled then
    AskForChosen(BluetoothRequestConnect, 'Connecting');
end;

procedure TBluetoothPage.DisconnectClicked(Sender: TControl);
begin
  AskForChosen(BluetoothRequestDisconnect, 'Disconnecting');
end;

procedure TBluetoothPage.RemoveClicked(Sender: TControl);
begin
  AskForChosen(BluetoothRequestRemove, 'Removing');
end;

procedure TBluetoothPage.DeviceChosen(Sender: TControl);
begin
  if not FFilling then
    ShowButtons;
end;

procedure TBluetoothPage.TellPlaces;
begin
  SayControlPlace('bluetooth-page-power', Window, FPower);
  SayControlPlace('bluetooth-page-scan', Window, FScan);
  SayControlPlace('bluetooth-page-list', Window, FList);
  SayControlPlace('bluetooth-page-pair', Window, FPair);
end;

end.
