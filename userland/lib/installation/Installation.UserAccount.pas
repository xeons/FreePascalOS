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
  The new system's accounts. The files copied are the live system's, so
  its own people (every account from id 1000 below nobody's, the live
  session's "user" among them) go first; then the plan's user is added
  as useradd adds one (Util.AccountChanges: the next free id from 1000,
  a group of their own, /home/NAME theirs, "wheel" for an
  administrator) and root gets the plan's root password, or none that
  logs in (the administrators administer: the system settings service
  asks for one of their passwords).

  At the first boot of a preinstalled system (Plan.IsFirstBoot) the
  accounts are the system's own: nobody is removed, and root's password
  changes only when the plan gives one.
}
unit Installation.UserAccount;

{$mode objfpc}
{$H+}

interface

uses
  Installation.Plan,
  Installation.Progress;

function CreateUserAccount(constref Plan: TInstallationPlan; const TargetRoot: string;
  Reporter: TInstallationReporter): Boolean;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Errors,
  Util.Accounts,
  Util.AccountFiles,
  Util.AccountChanges;

const
  RootName = 'root';

function ErrorText(Error: LongInt): string;
begin
  Result := string(ErrorMessage(Error));
end;

{ The names of the accounts people log in with (ids FirstUserId up to
  nobody's). }
function PeopleOf(const TargetRoot: string): TStringArray;
var
  Lines: TAccountLines;
  Fields: TAccountFields;
  Index: Integer;
  Id: LongInt;
begin
  Result := nil;
  if ReadAccountFile(TargetRoot + PasswordFilePath, Lines) <> ErrorNone then
    Exit;
  for Index := 0 to High(Lines) do
  begin
    Fields := SplitAccountLine(Lines[Index]);
    if (Length(Fields) >= 3) and TryStrToInt(Fields[2], Id) and (Id >= FirstUserId) and (Id < NobodyId) then
    begin
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := Fields[0];
    end;
  end;
end;

function CreateUserAccount(constref Plan: TInstallationPlan; const TargetRoot: string;
  Reporter: TInstallationReporter): Boolean;
var
  Name: string;
  Error: LongInt;
begin
  Result := False;
  if not Plan.IsFirstBoot then
    for Name in PeopleOf(TargetRoot) do
    begin
      Error := RemoveUserIn(TargetRoot, Name, True);
      if Error <> ErrorNone then
      begin
        Reporter.Fail('cannot remove the live system''s user ' + Name + ': ' + ErrorText(Error));
        Exit;
      end;
      Reporter.Log('the live system''s user ' + Name + ' left out');
    end;
  Error := AddUserIn(TargetRoot, Plan.User.Name, Plan.User.FullName, PChar(Plan.User.Password),
    Plan.User.IsAdministrator);
  if Error <> ErrorNone then
  begin
    Reporter.Fail('cannot add the user ' + Plan.User.Name + ': ' + ErrorText(Error));
    Exit;
  end;
  if Plan.User.IsAdministrator then
    Reporter.LogFormat('user %s added, an administrator, home %s/%s', [Plan.User.Name, HomeFolderRoot,
      Plan.User.Name])
  else
    Reporter.LogFormat('user %s added, home %s/%s', [Plan.User.Name, HomeFolderRoot, Plan.User.Name]);
  if Plan.RootPassword <> '' then
  begin
    Error := ChangePasswordIn(TargetRoot, RootName, PChar(Plan.RootPassword));
    Reporter.Log('root''s password set');
  end
  else if not Plan.IsFirstBoot then
  begin
    Error := DisablePasswordIn(TargetRoot, RootName);
    Reporter.Log('root has no password that logs in');
  end;
  if Error <> ErrorNone then
  begin
    Reporter.Fail('cannot change root''s password: ' + ErrorText(Error));
    Exit;
  end;
  Result := True;
end;

end.
