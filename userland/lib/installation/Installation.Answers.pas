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
  An answers file: a whole installation plan as text, so that setup
  runs unattended (tests, many machines alike). One answer a line,
  KEY = VALUE; blank lines and lines starting with # are ignored. The
  lines that change partitions (delete, create, resize) are done in
  the order they come.

    disk = disk2                   the disk installed to
    partitioning = guided          guided (erase the disk) or manual
    esp-size = 256M                guided: the EFI system partition
    system-size = max              guided: the system partition
    new-table = no                 manual: a new, empty GPT first
    delete = 3                     manual: delete partition 3
    create = efi, 256M, EFI System manual: TYPE, SIZE or max[, NAME]
    resize = 2, 4G                 manual: NUMBER, SIZE or max
    format = 2, ext4, FPOSROOT     manual: NUMBER, ext4|fat32|exfat[, LABEL]
    esp = 1                        manual: the EFI system partition
    system = 2                     manual: the system partition
    mount = 3, /data, nosuid       manual: NUMBER, FOLDER[, OPTIONS]
    language = en                  region = US
    timezone = Europe/Berlin       keyboard = de,us (typed with de)
    hostname = workstation         network = dhcp (or none)
    user = ada                     user-full-name = Ada Lovelace
    user-password = secret         user-administrator = yes
    user-autologin = no            root-password = (empty: disabled)
    packages = name, name          from the live system's cache or the
                                   repositories
    boot-entry = yes               boot-description = FreePascalOS
    kernel-options = quiet         more options for the new system
    log = /tmp/setup.log           the log, besides the screen

  The answers given replace the defaults (Installation.Plan); the rest
  are asked (setup) or left as they are.
}
unit Installation.Answers;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Installation.Plan;

type
  { Which answers a file gave, so that a front end asks for the rest. }
  TAnsweredItem = (AnsweredDisk, AnsweredPartitioning, AnsweredLanguage, AnsweredRegion, AnsweredTimeZone,
    AnsweredKeyboard, AnsweredHostName, AnsweredNetwork, AnsweredUser, AnsweredUserPassword,
    AnsweredRootPassword, AnsweredPackages);
  TAnsweredItems = set of TAnsweredItem;

{ Applies the answers in Text to Plan; Problems are "line N: why" for
  every line that could not be taken. }
procedure ApplyAnswers(const Text: string; var Plan: TInstallationPlan; out Answered: TAnsweredItems;
  out Problems: TStringArray);
{ The same from a file; False (with a problem) if it cannot be read. }
function ApplyAnswersFile(const Path: string; var Plan: TInstallationPlan; out Answered: TAnsweredItems;
  out Problems: TStringArray): Boolean;
{ yes/no, true/false, on/off, 1/0. }
function ParseYesNo(const Text: string; out Value: Boolean): Boolean;

implementation

uses
  Classes,
  Installation.Sizes;

function ParseYesNo(const Text: string; out Value: Boolean): Boolean;
var
  Lowered: string;
begin
  Lowered := LowerCase(Trim(Text));
  Result := True;
  if (Lowered = 'yes') or (Lowered = 'true') or (Lowered = 'on') or (Lowered = '1') then
    Value := True
  else if (Lowered = 'no') or (Lowered = 'false') or (Lowered = 'off') or (Lowered = '0') then
    Value := False
  else
    Result := False;
end;

{ The comma separated fields of Value, trimmed. }
function Fields(const Value: string): TStringArray;
var
  Index: Integer;
begin
  Result := Value.Split([',']);
  for Index := 0 to High(Result) do
    Result[Index] := Trim(Result[Index]);
end;

function ParseNumber(const Text: string; out Number: LongWord): Boolean;
begin
  Result := TryStrToDWord(Trim(Text), Number) and (Number > 0);
end;

type
  TAnswerReader = record
    Plan: ^TInstallationPlan;
    Answered: TAnsweredItems;
    Problem: string;
  end;

function ReadPartitionChange(var Reader: TAnswerReader; const Key, Value: string): Boolean;
var
  Parts: TStringArray;
  Change: TPartitionChange;
  Number: LongWord;
  Item: string;
begin
  Result := True;
  Parts := Fields(Value);
  Change := Default(TPartitionChange);
  if Key = 'delete' then
  begin
    for Item in Parts do
    begin
      if not ParseNumber(Item, Number) then
      begin
        Reader.Problem := 'not a partition number: ' + Item;
        Exit;
      end;
      Change.Kind := ChangeDelete;
      Change.Number := Number;
      AddPartitionChange(Reader.Plan^.Disk, Change);
    end;
  end
  else if Key = 'create' then
  begin
    if (Length(Parts) < 2) or (Parts[0] = '') or not ParseSize(Parts[1], Change.SizeInBytes) then
    begin
      Reader.Problem := 'create needs TYPE, SIZE[, NAME]';
      Exit;
    end;
    Change.Kind := ChangeCreate;
    Change.TypeName := Parts[0];
    if Length(Parts) >= 3 then
      Change.Name := Parts[2];
    AddPartitionChange(Reader.Plan^.Disk, Change);
  end
  else if Key = 'resize' then
  begin
    if (Length(Parts) <> 2) or not ParseNumber(Parts[0], Change.Number) or
       not ParseSize(Parts[1], Change.SizeInBytes) then
    begin
      Reader.Problem := 'resize needs NUMBER, SIZE';
      Exit;
    end;
    Change.Kind := ChangeResize;
    AddPartitionChange(Reader.Plan^.Disk, Change);
  end
  else
    Result := False;
end;

function ReadDiskAnswer(var Reader: TAnswerReader; const Key, Value: string): Boolean;
var
  Parts: TStringArray;
  Number: LongWord;
  Choice: TFormatChoice;
  Folder, Options, VolumeLabel: string;
  Flag: Boolean;
begin
  Result := True;
  with Reader.Plan^ do
    if Key = 'disk' then
    begin
      Disk.DiskName := Value;
      Include(Reader.Answered, AnsweredDisk);
    end
    else if Key = 'partitioning' then
    begin
      if LowerCase(Value) = 'guided' then
        Disk.Mode := DiskSetupGuided
      else if LowerCase(Value) = 'manual' then
        Disk.Mode := DiskSetupManual
      else
        Reader.Problem := 'partitioning is guided or manual';
      Include(Reader.Answered, AnsweredPartitioning);
    end
    else if Key = 'esp-size' then
    begin
      if not ParseSize(Value, Disk.EspBytes) or (Disk.EspBytes = 0) then
        Reader.Problem := 'not a size: ' + Value;
    end
    else if Key = 'system-size' then
    begin
      if not ParseSize(Value, Disk.SystemBytes) then
        Reader.Problem := 'not a size: ' + Value;
    end
    else if Key = 'new-table' then
    begin
      if ParseYesNo(Value, Flag) then
        Disk.NewTable := Flag
      else
        Reader.Problem := 'new-table is yes or no';
    end
    else if (Key = 'esp') or (Key = 'system') then
    begin
      if not ParseNumber(Value, Number) then
        Reader.Problem := 'not a partition number: ' + Value
      else if Key = 'esp' then
        Disk.EspNumber := Number
      else
        Disk.SystemNumber := Number;
    end
    else if Key = 'format' then
    begin
      Parts := Fields(Value);
      if (Length(Parts) < 2) or not ParseNumber(Parts[0], Number) or not ParseFormatChoice(Parts[1], Choice) then
        Reader.Problem := 'format needs NUMBER, ext4|fat32|exfat[, LABEL]'
      else
      begin
        VolumeLabel := '';
        if Length(Parts) >= 3 then
          VolumeLabel := Parts[2];
        AddPartitionFormat(Disk, Number, Choice, VolumeLabel);
      end;
    end
    else if Key = 'mount' then
    begin
      Parts := Fields(Value);
      if (Length(Parts) < 2) or not ParseNumber(Parts[0], Number) then
        Reader.Problem := 'mount needs NUMBER, FOLDER[, OPTIONS]'
      else
      begin
        Folder := Parts[1];
        Options := '';
        if Length(Parts) >= 3 then
          Options := String.Join(',', Copy(Parts, 2, MaxInt));
        AddMountPoint(Disk, Number, Folder, Options);
      end;
    end
    else
      Result := ReadPartitionChange(Reader, Key, Value);
end;

function ReadSystemAnswer(var Reader: TAnswerReader; const Key, Value: string): Boolean;
var
  Flag: Boolean;
  Item: string;
begin
  Result := True;
  with Reader.Plan^ do
    if Key = 'language' then
    begin
      Settings.Language := Value;
      Include(Reader.Answered, AnsweredLanguage);
    end
    else if Key = 'region' then
    begin
      Settings.Region := UpperCase(Value);
      Include(Reader.Answered, AnsweredRegion);
    end
    else if Key = 'timezone' then
    begin
      Settings.TimeZone := Value;
      Include(Reader.Answered, AnsweredTimeZone);
    end
    else if Key = 'keyboard' then
    begin
      Settings.KeyboardLayout := Value;
      Include(Reader.Answered, AnsweredKeyboard);
    end
    else if Key = 'hostname' then
    begin
      Settings.HostName := Value;
      Include(Reader.Answered, AnsweredHostName);
    end
    else if Key = 'network' then
    begin
      Settings.Network := LowerCase(Value);
      Include(Reader.Answered, AnsweredNetwork);
    end
    else if Key = 'user' then
    begin
      User.Name := Value;
      Include(Reader.Answered, AnsweredUser);
    end
    else if Key = 'user-full-name' then
      User.FullName := Value
    else if Key = 'user-password' then
    begin
      User.Password := Value;
      Include(Reader.Answered, AnsweredUserPassword);
    end
    else if (Key = 'user-administrator') or (Key = 'user-autologin') or (Key = 'boot-entry') then
    begin
      if not ParseYesNo(Value, Flag) then
        Reader.Problem := Key + ' is yes or no'
      else if Key = 'user-administrator' then
        User.IsAdministrator := Flag
      else if Key = 'user-autologin' then
        User.LogsInAutomatically := Flag
      else
        MakeBootEntry := Flag;
    end
    else if Key = 'root-password' then
    begin
      RootPassword := Value;
      Include(Reader.Answered, AnsweredRootPassword);
    end
    else if Key = 'packages' then
    begin
      for Item in Fields(Value) do
        if Item <> '' then
          AddPackage(Reader.Plan^, Item);
      Include(Reader.Answered, AnsweredPackages);
    end
    else if Key = 'boot-description' then
      BootDescription := Value
    else if Key = 'kernel-options' then
      ExtraKernelOptions := Trim(ExtraKernelOptions + ' ' + Value)
    else if Key = 'log' then
      LogPath := Value
    else
      Result := False;
end;

procedure ApplyAnswers(const Text: string; var Plan: TInstallationPlan; out Answered: TAnsweredItems;
  out Problems: TStringArray);
var
  Lines: TStringList;
  Index, Separator: Integer;
  Line, Key, Value: string;
  Reader: TAnswerReader;
begin
  Problems := nil;
  Reader.Plan := @Plan;
  Reader.Answered := [];
  Lines := TStringList.Create;
  try
    Lines.Text := Text;
    for Index := 0 to Lines.Count - 1 do
    begin
      Line := Trim(Lines[Index]);
      if (Line = '') or (Line[1] = '#') then
        Continue;
      Separator := Pos('=', Line);
      if Separator = 0 then
      begin
        SetLength(Problems, Length(Problems) + 1);
        Problems[High(Problems)] := Format('line %d: no "=" in "%s"', [Index + 1, Line]);
        Continue;
      end;
      Key := LowerCase(Trim(Copy(Line, 1, Separator - 1)));
      Value := Trim(Copy(Line, Separator + 1, MaxInt));
      Reader.Problem := '';
      if not ReadDiskAnswer(Reader, Key, Value) and not ReadSystemAnswer(Reader, Key, Value) then
        Reader.Problem := 'unknown answer "' + Key + '"';
      if Reader.Problem <> '' then
      begin
        SetLength(Problems, Length(Problems) + 1);
        Problems[High(Problems)] := Format('line %d: %s', [Index + 1, Reader.Problem]);
      end;
    end;
  finally
    Lines.Free;
  end;
  Answered := Reader.Answered;
end;

function ApplyAnswersFile(const Path: string; var Plan: TInstallationPlan; out Answered: TAnsweredItems;
  out Problems: TStringArray): Boolean;
var
  Lines: TStringList;
begin
  Answered := [];
  Problems := nil;
  Lines := TStringList.Create;
  try
    try
      Lines.LoadFromFile(Path);
    except
      on Error: Exception do
      begin
        SetLength(Problems, 1);
        Problems[0] := 'cannot read ' + Path + ': ' + Error.Message;
        Exit(False);
      end;
    end;
    ApplyAnswers(Lines.Text, Plan, Answered, Problems);
    Result := True;
  finally
    Lines.Free;
  end;
end;

end.
