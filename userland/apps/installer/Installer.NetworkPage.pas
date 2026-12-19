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
  The network, optional: needed only for packages the medium does not
  carry. The page shows each interface with its state and addresses
  (refreshed every two seconds) and opens the Control Panel's Network
  page - the system's own network settings, wired and wireless - for
  changes.
}
unit Installer.NetworkPage;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Base,
  Controls.Buttons,
  Controls.ListBox,
  Controls.Timers,
  Installer.Pages;

type
  TNetworkPage = class(TInstallerPage)
  private
    FList: TListBox;
    FSettingsButton: TButton;
    FTimer: TTimer;
    procedure ListInterfaces;
    procedure SettingsClicked(Sender: TControl);
    procedure TimerTicked(Sender: TTimer);
  public
    procedure Build;
    destructor Destroy; override;
    function Title: string; override;
    function Name: string; override;
    procedure Enter; override;
    function Leave(out Problem: string): Boolean; override;
  end;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Objects,
  Sys.Processes,
  Sys.NetworkInterfaces,
  Sys.AddressText,
  Util.Commands,
  Controls.MessageBoxes,
  Installer.Output;

const
  RefreshMilliseconds = 2000;

procedure TNetworkPage.Build;
begin
  AddText('A network connection is optional: the system and the packages this medium carries install without ' +
    'one. Connect to add packages from the repositories.');
  AddCaption('Network connections:');
  FList := TListBox.Create(Self);
  PlaceNext(FList, 2 * FieldWidth - 80, 140);
  FSettingsButton := TButton.Create(Self);
  FSettingsButton.Text := '&Network Settings...';
  PlaceNext(FSettingsButton, 160, FieldHeight + 4);
  FSettingsButton.OnClick := @SettingsClicked;
  FTimer := TTimer.Create(FWindow);
  FTimer.Interval := RefreshMilliseconds;
  FTimer.OnTimer := @TimerTicked;
end;

destructor TNetworkPage.Destroy;
begin
  FTimer.Free;
  inherited Destroy;
end;

function TNetworkPage.Title: string;
begin
  Result := 'Network';
end;

function TNetworkPage.Name: string;
begin
  Result := 'network';
end;

procedure TNetworkPage.ListInterfaces;
var
  Interfaces: TNetworkInterfaceList;
  Index, AddressIndex: Integer;
  Line, State: string;
  Adapter: PAbiNetworkInterface;
begin
  FList.Items.Clear;
  if ListNetworkInterfaces(Interfaces) <> 0 then
    Interfaces := nil;
  for Index := 0 to High(Interfaces) do
  begin
    Adapter := @Interfaces[Index];
    if Adapter^.Flags and InterfaceFlagLoopback <> 0 then
      Continue;
    if Adapter^.Flags and InterfaceFlagRunning <> 0 then
      State := 'connected'
    else if Adapter^.Flags and InterfaceFlagUp <> 0 then
      State := 'no link'
    else
      State := 'off';
    Line := string(PChar(@Adapter^.Name[0])) + '  ' + State;
    for AddressIndex := 0 to Integer(Adapter^.AddressCount) - 1 do
      Line := Line + '  ' + InterfaceAddressToText(Adapter^.Addresses[AddressIndex]);
    FList.Items.Add(Line);
  end;
  if FList.Items.Count = 0 then
    FList.Items.Add('No network adapter was found.');
end;

procedure TNetworkPage.SettingsClicked(Sender: TControl);
var
  FullPath: string;
  Arguments: TTextVector;
  Options: TProcessOptions;
  Process: Int64;
begin
  Process := -1;
  if FindProgramPath('controlpanel', FullPath) then
  begin
    Arguments := TextVector(['controlpanel', 'network']);
    DefaultProcessOptions(Options);
    Options.GroupId := GroupNew;
    Process := StartProgram(PChar(FullPath), @Arguments[0], Options);
  end;
  if Process >= 0 then
  begin
    CloseHandle(Process);
    Say('started controlpanel network');
  end
  else
    ShowMessageBox('Install FreePascalOS', 'The network settings could not be opened.', MessageOk, SignError,
      FWindow);
end;

procedure TNetworkPage.TimerTicked(Sender: TTimer);
begin
  if Visible then
    ListInterfaces;
end;

procedure TNetworkPage.Enter;
begin
  ListInterfaces;
  FTimer.Start;
end;

function TNetworkPage.Leave(out Problem: string): Boolean;
begin
  FTimer.Stop;
  Result := inherited Leave(Problem);
end;

end.
