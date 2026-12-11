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
  What the Start menu's power button and its menu do: shut down,
  restart, sleep, lock and log off.

  Shut down, Restart and Log off ask first, in a message box, then ask
  the session manager (Windowing.Sessions), which logged the user in:
  logging off ends every program of the session and brings the login
  window back; shutting down and restarting stop every service in order,
  ask every program to end and write the disks out. Lock and Sleep act
  at once (Desktop.Locking: the session manager shows the lock screen,
  or suspends the computer, locking it first if the user wants it locked
  on resume). A desktop started by hand, with no session manager, ends
  itself to log off and calls the system's shutdown and suspend itself
  (only root may), and cannot lock.

  Switching users and hibernating are not offered: the system has
  neither.

  It says "asking shut down", "shut down cancelled", "shutting down"
  (and the same for restart and log off), "menu Lock" and "menu
  Suspend".
}
unit Desktop.PowerActions;

{$mode objfpc}
{$H+}

interface

uses
  Desktop.StartMenuOptions;

procedure CarryOutPowerAction(Action: TPowerAction);
{ The icon of the theme for an action. }
function PowerActionIcon(Action: TPowerAction): string;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Kernel,
  Sys.Errors,
  Windowing.Windows,
  Windowing.Sessions,
  Controls.Dialogs,
  Controls.MessageBoxes,
  Desktop.Locking,
  Desktop.Report;

function PowerActionIcon(Action: TPowerAction): string;
begin
  case Action of
    PowerRestart:
      Result := 'action-refresh';
    PowerSleep:
      Result := 'action-suspend';
    PowerLock:
      Result := 'action-lock';
    PowerLogOff:
      Result := 'action-log-off';
  else
    Result := 'action-shut-down';
  end;
end;

{ Asks first; True to go on. Name is said in the log (shut down). }
function Confirmed(const Name, Title, Question: string): Boolean;
begin
  Say('asking ' + Name);
  Result := ShowMessageBox(Title, Question, MessageYesNo, SignQuestion) = ResultYes;
  if not Result then
    Say(Name + ' cancelled');
end;

procedure TurnOff(Reboot: Boolean);
var
  Status: Int64;
  Title: string;
begin
  if Reboot then
  begin
    if not Confirmed('restart', 'Restart', 'Restart the computer now? Every program will be asked to end.') then
      Exit;
    Say('restarting');
    Title := 'Restart';
    if AskSessionManager(SessionRequestReboot) = ErrorNone then
      Exit;
    Status := KernelShutdown(ShutdownReboot);
  end
  else
  begin
    if not Confirmed('shut down', 'Shut down', 'Shut the computer down now? Every program will be asked to end.') then
      Exit;
    Say('shutting down');
    Title := 'Shut down';
    { The session manager runs as root; without one (a desktop started
      by hand) the shutdown is the desktop's own to ask for. }
    if AskSessionManager(SessionRequestPowerOff) = ErrorNone then
      Exit;
    Status := KernelShutdown(ShutdownPowerOff);
  end;
  if Status < 0 then
    ShowMessageBox(Title, 'The computer could not be turned off: ' + string(ErrorMessage(ErrorCodeOf(Status))) + '.',
      MessageOk, SignError);
end;

procedure LogOff;
begin
  if not Confirmed('log off', 'Log off', 'Log off now? Every program you started will be ended.') then
    Exit;
  Say('logging off');
  { The session manager ends the whole session, this desktop with it;
    without one, the desktop ends on its own. }
  if AskSessionManager(SessionRequestLogOff) <> ErrorNone then
    QuitMessageLoop(0);
end;

procedure CarryOutPowerAction(Action: TPowerAction);
begin
  case Action of
    PowerShutDown:
      TurnOff(False);
    PowerRestart:
      TurnOff(True);
    PowerSleep:
      begin
        Say('menu Suspend');
        SuspendComputer;
      end;
    PowerLock:
      begin
        Say('menu Lock');
        LockDesktop;
      end;
    PowerLogOff:
      LogOff;
  end;
end;

end.
