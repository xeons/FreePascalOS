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
  The Devices and drivers page: what the Device Manager is for, and
  buttons that open it - on the devices by type, on the ones that need
  attention (no driver took them), or on the resources they use; and
  the one driver setting of the next boots, last known good
  (driver.last-known-good=on in the boot volume's options file, written
  through the system settings service as an administrator): a driver
  module that was starting when the machine stopped (a hang, a crash, a
  power cut) is left out of the next boot, once. The page says how this
  boot started: safe mode, a driver left out, drivers disabled for it
  (Sys.DriverBootState).
}
unit ControlPanel.DevicesPage;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Base,
  Controls.Window,
  Controls.Labels,
  Controls.Buttons,
  Controls.Toggles,
  ControlPanel.Pages;

type
  TDevicesPage = class(TSettingsPage)
  private
    FOpenButton: TButton;
    FAttentionButton: TButton;
    FResourcesButton: TButton;
    FLastKnownGood: TCheckBox;
    FLastKnownGoodNote: TLabel;
    FThisBoot: TLabel;
    FLoadedLastKnownGood: Boolean;
    FBootFile: string;
    procedure OpenClicked(Sender: TControl);
    procedure AttentionClicked(Sender: TControl);
    procedure ResourcesClicked(Sender: TControl);
    procedure OpenDeviceManager(const Arguments: array of string);
  protected
    procedure LoadSettings; override;
  public
    constructor CreatePage(AParent: TControl; AWindow: TControlWindow; const ATitle: string); override;
    function PageName: string; override;
    function Apply: Boolean; override;
    procedure TellPlaces; override;
  end;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Objects,
  Sys.Processes,
  Sys.KernelOptions,
  Sys.SystemSettings,
  Sys.DriverBootState,
  Util.BootOptions,
  Controls.MessageBoxes,
  SystemPanels.Administrator,
  ControlPanel.Report;

const
  DeviceManagerCommand = 'devicemanager';
  ButtonWidth = 220;
  ButtonHeight = 26;

constructor TDevicesPage.CreatePage(AParent: TControl; AWindow: TControlWindow; const ATitle: string);
var
  Words: TLabel;
begin
  inherited CreatePage(AParent, AWindow, ATitle);
  Words := TLabel.Create(Self);
  Words.Text := 'The Device Manager shows every device in the computer: what it is, how it is connected ' +
    '(PCI, USB, the firmware''s devices, I2C), which driver took it, and the memory, ports and interrupts it uses.';
  Words.WordWrap := True;
  Words.SetBounds(PageMargin, 30, PageWidth - 2 * PageMargin, 54);
  Words.Anchors := StretchAcross;
  FOpenButton := TButton.Create(Self);
  FOpenButton.Text := '&Open Device Manager';
  FOpenButton.Hint := 'The devices by type';
  FOpenButton.SetBounds(PageMargin, 96, ButtonWidth, ButtonHeight);
  FOpenButton.OnClick := @OpenClicked;
  FAttentionButton := TButton.Create(Self);
  FAttentionButton.Text := 'Devices without a &driver';
  FAttentionButton.Hint := 'Only the devices no driver took: what this system does not support yet';
  FAttentionButton.SetBounds(PageMargin, 130, ButtonWidth, ButtonHeight);
  FAttentionButton.OnClick := @AttentionClicked;
  FResourcesButton := TButton.Create(Self);
  FResourcesButton.Text := '&Resources and interrupts';
  FResourcesButton.Hint := 'Memory ranges, I/O ports, interrupts with their counts, and who uses each';
  FResourcesButton.SetBounds(PageMargin, 164, ButtonWidth, ButtonHeight);
  FResourcesButton.OnClick := @ResourcesClicked;
  Words := TLabel.Create(Self);
  Words.Text := 'devices on the command line shows the same (devices tree, devices show, devices report).';
  Words.WordWrap := True;
  Words.SetBounds(PageMargin, 206, PageWidth - 2 * PageMargin, 36);
  Words.Anchors := StretchAcross;
  FLastKnownGood := TCheckBox.Create(Self);
  FLastKnownGood.Text := '&Leave out a driver that stopped the last start (last known good)';
  FLastKnownGood.Hint := 'driver.last-known-good=on: once, for the next boot only';
  FLastKnownGood.SetBounds(PageMargin, 250, PageWidth - 2 * PageMargin, 20);
  FLastKnownGood.Anchors := StretchAcross;
  FLastKnownGood.OnChange := @ControlChanged;
  FLastKnownGoodNote := TLabel.Create(Self);
  FLastKnownGoodNote.WordWrap := True;
  FLastKnownGoodNote.SetBounds(PageMargin + 20, 274, PageWidth - 2 * PageMargin - 20, 36);
  FLastKnownGoodNote.Anchors := StretchAcross;
  FThisBoot := TLabel.Create(Self);
  FThisBoot.WordWrap := True;
  FThisBoot.ShowsMnemonic := False;
  FThisBoot.SetBounds(PageMargin, 316, PageWidth - 2 * PageMargin, 72);
  FThisBoot.Anchors := StretchAcross;
end;

function TDevicesPage.PageName: string;
begin
  Result := 'devices';
end;

procedure TDevicesPage.LoadSettings;
var
  Value: string;
  State: TDriverBootState;
  Notice: string;
begin
  FBootFile := BootOptionsFile;
  State := ReadDriverBootState;
  if FBootFile <> '' then
    FLoadedLastKnownGood := ReadBootOption(LastKnownGoodOption, Value) and
      ((Value = 'on') or (Value = '1') or (Value = 'yes'))
  else
    FLoadedLastKnownGood := State.LastKnownGoodSetting;
  FLastKnownGood.Checked := FLoadedLastKnownGood;
  FLastKnownGood.Enabled := FBootFile <> '';
  if FBootFile <> '' then
    FLastKnownGoodNote.Text := 'A module being started when the machine hung, crashed or lost power is named in ' +
      'the next boot''s log; with this on it is also left out of that boot. Kept in ' + FBootFile + '.'
  else
    FLastKnownGoodNote.Text := 'No boot volume to write to (a network boot?): set driver.last-known-good=on ' +
      'in options.txt where the machine boots from.';
  Notice := DriverBootNotice(State);
  if Notice = '' then
    FThisBoot.Text := 'This boot started every driver its devices asked for.'
  else
    FThisBoot.Text := 'This boot: ' + StringReplace(Trim(Notice), #10, ' ', [rfReplaceAll]);
end;

function TDevicesPage.Apply: Boolean;
var
  Request: TSystemSettingsRequest;
  Error: LongInt;
  Word: string;
begin
  Result := True;
  if FLastKnownGood.Checked <> FLoadedLastKnownGood then
  begin
    if FLastKnownGood.Checked then
      Word := LastKnownGoodOption + '=on'
    else
      Word := LastKnownGoodOption + '=';
    Request := NewSystemSettingsRequest(SystemRequestSetBootOption);
    SetRequestText(Request.Text, Word);
    Error := SendAsAdministrator(Window, Request);
    if Error <> ErrorNone then
    begin
      if Error <> ErrorInterrupted then
        ShowMessageBox('Devices and drivers', 'Last known good could not be kept.'#10 + RefusalText(Error), MessageOk,
          SignError, Window);
      Exit(False);
    end;
    FLoadedLastKnownGood := FLastKnownGood.Checked;
    Say('applied ' + Word);
  end;
  inherited Apply;
end;

procedure TDevicesPage.OpenDeviceManager(const Arguments: array of string);
var
  ProgramPath: string;
  Words: array of string;
  Vector: array of PChar;
  Options: TProcessOptions;
  Process: Int64;
  Index: LongInt;
begin
  Process := -1;
  if FindProgramPath(DeviceManagerCommand, ProgramPath) then
  begin
    Words := nil;
    SetLength(Words, Length(Arguments) + 1);
    Words[0] := DeviceManagerCommand;
    for Index := 0 to High(Arguments) do
      Words[Index + 1] := Arguments[Index];
    Vector := nil;
    SetLength(Vector, Length(Words) + 1);
    for Index := 0 to High(Words) do
      Vector[Index] := PChar(Words[Index]);
    Vector[High(Vector)] := nil;
    DefaultProcessOptions(Options);
    Options.GroupId := GroupNew;
    Process := StartProgram(PChar(ProgramPath), @Vector[0], Options);
  end;
  if Process >= 0 then
  begin
    CloseHandle(Process);
    Say('started devicemanager');
  end
  else
    ShowMessageBox('Devices and drivers', 'The Device Manager could not be started.', MessageOk, SignError, Window);
end;

procedure TDevicesPage.OpenClicked(Sender: TControl);
begin
  OpenDeviceManager([]);
end;

procedure TDevicesPage.AttentionClicked(Sender: TControl);
begin
  OpenDeviceManager(['--attention']);
end;

procedure TDevicesPage.ResourcesClicked(Sender: TControl);
begin
  OpenDeviceManager(['--view', 'resource']);
end;

procedure TDevicesPage.TellPlaces;
begin
  SayControlPlace('devices-open', Window, FOpenButton);
  SayControlPlace('devices-attention', Window, FAttentionButton);
  SayControlPlace('devices-resources', Window, FResourcesButton);
  SayControlPlace('devices-last-known-good', Window, FLastKnownGood);
end;

end.
