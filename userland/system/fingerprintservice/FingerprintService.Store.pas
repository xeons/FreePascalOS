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
  Who enrolled which template (docs/architecture/
  driver-framework-user-mode-u3.md, "Fingerprints"): one file a user in
  /etc/fingerprints (the user database's area), the folder and its
  files root's alone (rwx------, rw-------), so only the service reads
  them. A line a finger: "finger:template-hex:user-id", the template
  the reader made and the user id stored with it on the reader. The
  prints themselves never leave the reader.
}
unit FingerprintService.Store;

{$mode objfpc}{$H+}

interface

uses
  SysUtils;

const
  FingerprintFolder = '/etc/fingerprints';

type
  TEnrolledFinger = record
    Finger: LongInt;
    TemplateHex: string;
    UserId: string;
  end;
  TEnrolledFingers = array of TEnrolledFinger;

function ReadFingers(const UserName: string): TEnrolledFingers;
function WriteFingers(const UserName: string; const Fingers: TEnrolledFingers): LongInt;
function FindFinger(const Fingers: TEnrolledFingers; Finger: LongInt): LongInt;
function FindTemplate(const Fingers: TEnrolledFingers; const TemplateHex: string): LongInt;
{ A user name that is safe as a file name. }
function UsableUserName(const UserName: string): Boolean;

implementation

uses
  Abi.SystemCalls,
  Sys.Files,
  Util.AccountFiles;

const
  FolderMode = $1C0;

function UsableUserName(const UserName: string): Boolean;
var
  Index: LongInt;
begin
  Result := (UserName <> '') and (Length(UserName) <= 32) and (UserName[1] <> '.');
  for Index := 1 to Length(UserName) do
    if not (UserName[Index] in ['a'..'z', 'A'..'Z', '0'..'9', '_', '-', '.']) then
      Exit(False);
end;

function UserPath(const UserName: string): string;
begin
  Result := FingerprintFolder + '/' + UserName;
end;

function ReadFingers(const UserName: string): TEnrolledFingers;
var
  Lines: TAccountLines;
  Fields: TAccountFields;
  Index: LongInt;
  Entry: TEnrolledFinger;
begin
  Result := nil;
  if not UsableUserName(UserName) or (ReadAccountFile(UserPath(UserName), Lines) <> ErrorNone) then
    Exit;
  for Index := 0 to High(Lines) do
  begin
    Fields := SplitAccountLine(Lines[Index]);
    if Length(Fields) < 3 then
      Continue;
    Entry.Finger := StrToIntDef(Fields[0], 0);
    Entry.TemplateHex := Fields[1];
    Entry.UserId := Fields[2];
    if Entry.Finger > 0 then
      Insert(Entry, Result, Length(Result));
  end;
end;

function WriteFingers(const UserName: string; const Fingers: TEnrolledFingers): LongInt;
var
  Lines: TAccountLines;
  Index: LongInt;
begin
  if not UsableUserName(UserName) then
    Exit(ErrorInvalidArgument);
  CreateDirectory(PChar(FingerprintFolder));
  ChangeMode(PChar(FingerprintFolder), FolderMode);
  if Length(Fingers) = 0 then
  begin
    RemovePath(PChar(UserPath(UserName)));
    Exit(ErrorNone);
  end;
  Lines := nil;
  for Index := 0 to High(Fingers) do
    AppendAccountLine(Lines, Format('%d:%s:%s', [Fingers[Index].Finger, Fingers[Index].TemplateHex,
      Fingers[Index].UserId]));
  Result := WriteAccountFile(UserPath(UserName), Lines, ShadowFileMode);
end;

function FindFinger(const Fingers: TEnrolledFingers; Finger: LongInt): LongInt;
begin
  for Result := 0 to High(Fingers) do
    if Fingers[Result].Finger = Finger then
      Exit;
  Result := -1;
end;

function FindTemplate(const Fingers: TEnrolledFingers; const TemplateHex: string): LongInt;
begin
  for Result := 0 to High(Fingers) do
    if SameText(Fingers[Result].TemplateHex, TemplateHex) then
      Exit;
  Result := -1;
end;

end.
