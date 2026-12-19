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
  The end: the system is installed (and how the computer starts it: the
  firmware's new boot entry, or the disk's removable media path) or
  the installation failed (the log is in the window before, and in
  the file it was written to). Restart Now restarts the computer.
  After a first boot's setup: the system is set up, and Log In ends the
  installer, so the session manager shows the login window.
}
unit Installer.FinishPage;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Base,
  Controls.Labels,
  Controls.Buttons,
  Installer.Pages,
  Installer.Worker;

type
  TFinishPage = class(TInstallerPage)
  private
    FMessage: TLabel;
    FRestart: TButton;
    procedure RestartClicked(Sender: TControl);
    procedure LogInClicked(Sender: TControl);
  public
    procedure Build;
    procedure ShowOutcome(constref State: TInstallerState);
    function Title: string; override;
    function Name: string; override;
    function AllowsNext: Boolean; override;
    function AllowsBack: Boolean; override;
    procedure TellPlaces; override;
  end;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Objects,
  Sys.Processes,
  Util.Commands,
  Windowing.Windows,
  Installer.Output;

procedure TFinishPage.Build;
begin
  FMessage := TLabel.Create(Self);
  FMessage.ShowsMnemonic := False;
  FMessage.WordWrap := True;
  PlaceNext(FMessage, 2 * FieldWidth, 120);
  FRestart := TButton.Create(Self);
  FRestart.Text := '&Restart Now';
  PlaceNext(FRestart, 140, FieldHeight + 4);
  if FPlan^.IsFirstBoot then
  begin
    FRestart.Text := '&Log In';
    FRestart.OnClick := @LogInClicked;
  end
  else
    FRestart.OnClick := @RestartClicked;
end;

procedure TFinishPage.LogInClicked(Sender: TControl);
begin
  Say('exit');
  QuitMessageLoop(0);
end;

procedure TFinishPage.ShowOutcome(constref State: TInstallerState);
var
  Message: string;
begin
  if FPlan^.IsFirstBoot then
  begin
    if State.Succeeded then
      Message := 'The system is set up. Log in as ' + FPlan^.User.Name + '.'
    else
      Message := 'The setup did not complete. The log on the page before says why; it is asked again at the ' +
        'next start.';
  end
  else if State.Succeeded then
  begin
    Message := 'FreePascalOS is installed on ' + FPlan^.Disk.DiskName + '.' + LineEnding + LineEnding;
    if State.Outcome.BootEntryNumber >= 0 then
      Message := Message + 'The computer starts it from the boot entry "' + FPlan^.BootDescription + '" (Boot' +
        IntToHex(State.Outcome.BootEntryNumber, 4) + '), first in its boot order.'
    else
      Message := Message + 'Choose the disk in the computer''s boot menu to start it.';
    Message := Message + LineEnding + LineEnding + 'Remove the installation medium and restart.';
  end
  else
    Message := 'The installation did not complete. The log on the page before says why; it is also kept in ' +
      FPlan^.LogPath + '.';
  FMessage.Text := Message;
  FRestart.Visible := State.Succeeded;
end;

procedure TFinishPage.RestartClicked(Sender: TControl);
var
  FullPath: string;
  Arguments: TTextVector;
  Options: TProcessOptions;
  Process: Int64;
begin
  Say('restart');
  if not FindProgramPath('reboot', FullPath) then
    Exit;
  Arguments := TextVector(['reboot']);
  DefaultProcessOptions(Options);
  Process := StartProgram(PChar(FullPath), @Arguments[0], Options);
  if Process >= 0 then
    CloseHandle(Process);
end;

procedure TFinishPage.TellPlaces;
begin
  TellMiddle(FWindow, 'finish', FRestart);
end;

function TFinishPage.Title: string;
begin
  Result := 'Finished';
end;

function TFinishPage.Name: string;
begin
  Result := 'finish';
end;

function TFinishPage.AllowsNext: Boolean;
begin
  Result := False;
end;

function TFinishPage.AllowsBack: Boolean;
begin
  Result := False;
end;

end.
