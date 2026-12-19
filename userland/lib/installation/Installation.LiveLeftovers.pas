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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  What the installer image's live session changed, undone on the system
  it installs. The copy leaves out /etc/live-image and /var/cache/
  installer (Installation.SystemCopy) and the live user's home, and the
  live user goes with the live system's other people
  (Installation.UserAccount). Then:

    - the files the image replaced for its live session (the console
      service that offers setup, the account files with the live user)
      are put back as the installed system has them, from
      /var/cache/installer/system;
    - the desktop's startup programs (Desktop/StartupPrograms, which
      start the installer) are taken out of the system's settings.

  Nothing is done on a system that is not the installer image.
}
unit Installation.LiveLeftovers;

{$mode objfpc}
{$H+}

interface

uses
  Installation.Progress;

const
  StartupProgramsSetting = 'Desktop/StartupPrograms';

function UndoLiveSessionChanges(const TargetRoot: string; Reporter: TInstallationReporter): Boolean;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Configuration.Settings,
  Configuration.Locations,
  Installation.Files,
  Installation.LiveSystem;

function UndoLiveSessionChanges(const TargetRoot: string; Reporter: TInstallationReporter): Boolean;
var
  Store: TSettings;
  Error: LongInt;
begin
  Result := True;
  if not FileExists(LiveImageMarker) then
    Exit;
  if DirectoryExists(InstallerSystemFilesFolder) then
  begin
    Result := CopyFolderInto(InstallerSystemFilesFolder, TargetRoot, [], Reporter);
    if not Result then
      Exit;
    Reporter.Log('the files the live session replaced are back as installed systems have them');
  end;
  Store := OpenSystemSettingsOf(TargetRoot);
  try
    Store.Delete(StartupProgramsSetting, ScopeSystem);
    Error := Store.Flush;
  finally
    Store.Free;
  end;
  if Error <> ErrorNone then
  begin
    Reporter.Fail('cannot take the live session''s startup programs out (error ' + IntToStr(Error) + ')');
    Exit(False);
  end;
  Reporter.Log('the live session''s startup programs taken out');
end;

end.
