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
  The disk question: which disk, then guided ("erase the disk") or
  manual partitioning. Manual partitioning is a small command loop over
  the plan's changes, the disk drawn again (as it will be:
  Installation.DiskPreview) after each:

    delete N                 create TYPE SIZE|max [NAME]
    resize N SIZE|max        format N ext4|fat32|exfat [LABEL]
    esp N    system N        mount N FOLDER
    new-table   undo   show   done
}
unit Setup.DiskQuestions;

{$mode objfpc}
{$H+}

interface

uses
  Installation.Plan;

{ Asks for the disk part of Plan (what is given already is the default). }
procedure AskDisk(var Plan: TInstallationPlan);
{ Prints the disk as the plan will leave it, and the plan's refusals. }
procedure ShowPlannedDisk(constref Plan: TInstallationPlan);

implementation

uses
  SysUtils,
  Installation.Choices,
  Installation.Sizes,
  Installation.DiskSurvey,
  Installation.DiskPreview,
  Setup.Questions,
  Setup.DiskListing;

procedure ShowPlannedDisk(constref Plan: TInstallationPlan);
var
  Survey: TDiskSurvey;
  Problems: TStringArray;
  Problem: string;
begin
  PreviewDiskPlan(Plan.Disk, Survey, Problems);
  Say('As it will be:');
  PrintDisk(Survey);
  for Problem in Problems do
    Say('  refused: ' + Problem);
end;

function DiskChoices(const Disks: TDiskSurveys): TChoices;
var
  Survey: TDiskSurvey;
begin
  Result := nil;
  for Survey in Disks do
    if not Survey.IsLiveSystemDisk then
    begin
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)].Code := Survey.Information.Name;
      Result[High(Result)].Name := SizeToText(Survey.Information.SizeInBytes) + ' ' + Survey.Information.Model;
    end;
end;

function ParseNumberWord(const Text: string; out Number: LongWord): Boolean;
begin
  Result := TryStrToDWord(Text, Number) and (Number > 0);
end;

{ One command of the loop; False with Problem when it cannot be taken. }
function TakeCommand(var Disk: TDiskPlan; const Words: TStringArray; out Problem: string): Boolean;
var
  Change: TPartitionChange;
  Number: LongWord;
  Choice: TFormatChoice;
  Command: string;
begin
  Result := False;
  Problem := '';
  Command := LowerCase(Words[0]);
  Change := Default(TPartitionChange);
  if (Command = 'delete') and (Length(Words) = 2) and ParseNumberWord(Words[1], Change.Number) then
  begin
    Change.Kind := ChangeDelete;
    AddPartitionChange(Disk, Change);
  end
  else if (Command = 'create') and (Length(Words) >= 3) and ParseSize(Words[2], Change.SizeInBytes) then
  begin
    Change.Kind := ChangeCreate;
    Change.TypeName := Words[1];
    if Length(Words) >= 4 then
      Change.Name := String.Join(' ', Copy(Words, 3, MaxInt));
    AddPartitionChange(Disk, Change);
  end
  else if (Command = 'resize') and (Length(Words) = 3) and ParseNumberWord(Words[1], Change.Number) and
          ParseSize(Words[2], Change.SizeInBytes) then
  begin
    Change.Kind := ChangeResize;
    AddPartitionChange(Disk, Change);
  end
  else if (Command = 'format') and (Length(Words) >= 3) and ParseNumberWord(Words[1], Number) and
          ParseFormatChoice(Words[2], Choice) then
  begin
    if Length(Words) >= 4 then
      AddPartitionFormat(Disk, Number, Choice, Words[3])
    else
      AddPartitionFormat(Disk, Number, Choice, '');
  end
  else if (Command = 'esp') and (Length(Words) = 2) and ParseNumberWord(Words[1], Number) then
    Disk.EspNumber := Number
  else if (Command = 'system') and (Length(Words) = 2) and ParseNumberWord(Words[1], Number) then
    Disk.SystemNumber := Number
  else if (Command = 'mount') and (Length(Words) = 3) and ParseNumberWord(Words[1], Number) then
    AddMountPoint(Disk, Number, Words[2], '')
  else if Command = 'new-table' then
  begin
    Disk.NewTable := True;
    Disk.Changes := nil;
  end
  else if Command = 'undo' then
  begin
    if Length(Disk.Changes) > 0 then
      SetLength(Disk.Changes, Length(Disk.Changes) - 1);
  end
  else
  begin
    Problem := 'not understood';
    Exit;
  end;
  Result := True;
end;

procedure EditManually(var Plan: TInstallationPlan);
var
  Line, Problem: string;
  Words: TStringArray;
begin
  Say('Manual partitioning: delete N, create TYPE SIZE|max [NAME], resize N SIZE|max,');
  Say('format N ext4|fat32|exfat [LABEL], esp N, system N, mount N FOLDER, new-table, undo, show, done.');
  Say('The system partition must be formatted ext4; types: efi, linux (partition types lists them).');
  ShowPlannedDisk(Plan);
  repeat
    Line := Ask('partitioning', 'done');
    Words := Line.Split([' ', #9], TStringSplitOptions.ExcludeEmpty);
    if (Length(Words) = 0) or (LowerCase(Words[0]) = 'done') then
      Break;
    if LowerCase(Words[0]) = 'show' then
      ShowPlannedDisk(Plan)
    else if TakeCommand(Plan.Disk, Words, Problem) then
      ShowPlannedDisk(Plan)
    else
      Say(Problem + ': ' + Line);
  until False;
end;

procedure AskDisk(var Plan: TInstallationPlan);
var
  Disks: TDiskSurveys;
  Choices: TChoices;
  Default, Mode: string;
begin
  SurveyDisks(Disks);
  Say('');
  Say('Disks:');
  PrintDisks(Disks);
  Choices := DiskChoices(Disks);
  if Length(Choices) = 0 then
  begin
    Say('There is no disk to install to.');
    Exit;
  end;
  Default := Plan.Disk.DiskName;
  if Default = '' then
    Default := Choices[0].Code;
  Plan.Disk.DiskName := AskChoice('Install to', Choices, Default);
  Mode := LowerCase(Ask('Partitioning: guided (erase the whole disk) or manual',
    DiskSetupModeName(Plan.Disk.Mode)));
  if Mode = 'manual' then
  begin
    Plan.Disk.Mode := DiskSetupManual;
    EditManually(Plan);
  end
  else
    Plan.Disk.Mode := DiskSetupGuided;
end;

end.
