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
  What the desktop does to files, and undoing and redoing it (Ctrl+Z,
  Ctrl+Y, the menu's Undo and Redo; the history is libcoreutils'
  Util.FileUndo, the file manager's too): new folders and files, renames,
  moves, copies and shortcuts (symbolic links) into a folder, moves to
  the recycle bin (Util.Trash) and back, deleting for good and emptying
  the recycle bin. A name already taken gets a number ("New folder
  (2)"). Failures are told in a message box and in the log.
}
unit Desktop.FileActions;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  Util.FileUndo;

type
  TDesktopFileActions = class
  private
    FHistory: TUndoHistory;
    procedure CarryOut(const Steps: TPlanSteps; Redoing: Boolean);
    procedure Failed(const What, Path: string; Error: LongInt);
  public
    constructor Create;
    destructor Destroy; override;
    { Makes a folder or an empty file named Name (numbered if taken) in
      Folder: its path, '' if it failed. }
    function NewFolder(const Folder, Name: string): string;
    function NewFile(const Folder, Name, Contents: string): string;
    { A copy of Template named Name in Folder. }
    function NewFromTemplate(const Folder, Name, Template: string): string;
    { Path renamed to NewName (in its folder): the new path, '' if not. }
    function Rename(const Path, NewName: string): string;
    { Into Folder; the new paths are added to Made (when given). }
    procedure MoveInto(Paths: TStrings; const Folder: string; Made: TStrings = nil);
    procedure CopyInto(Paths: TStrings; const Folder: string; Made: TStrings = nil);
    procedure LinkInto(Paths: TStrings; const Folder: string; Made: TStrings = nil);
    procedure Trash(Paths: TStrings);
    procedure DeleteForGood(Paths: TStrings);
    procedure EmptyTrash;
    function CanUndo: Boolean;
    function CanRedo: Boolean;
    { "Undo rename", "Redo move" (only when Can*). }
    function UndoText: string;
    function RedoText: string;
    procedure Undo;
    procedure Redo;
  end;

{ Name, or "Name (2)" and on (before a file's extension) when Folder
  has it already. }
function FreeNameIn(const Folder, Name: string; IsFolder: Boolean): string;
{ The name of a shortcut to Path. }
function ShortcutNameFor(const Path: string): string;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Files,
  Util.Trash,
  Util.FileTree,
  Util.Messages,
  Controls.FileNames,
  Controls.MessageBoxes,
  Desktop.Report;

function NumberedName(const Name: string; IsFolder: Boolean; Number: LongInt): string;
var
  Extension: string;
begin
  Extension := '';
  if not IsFolder then
    Extension := ExtractFileExt(Name);
  if (Extension = Name) then
    Extension := '';
  Result := Copy(Name, 1, Length(Name) - Length(Extension)) + ' (' + IntToStr(Number) + ')' + Extension;
end;

function FreeNameIn(const Folder, Name: string; IsFolder: Boolean): string;
var
  Number: LongInt;
begin
  Result := Name;
  Number := 1;
  while PathExists(PChar(CombinePath(Folder, Result))) do
  begin
    Inc(Number);
    Result := NumberedName(Name, IsFolder, Number);
  end;
end;

function ShortcutNameFor(const Path: string): string;
begin
  Result := LastPartOf(Path);
  if Result = '' then
    Result := 'Root';
  Result := Result + ' - Shortcut';
end;

constructor TDesktopFileActions.Create;
begin
  inherited Create;
  FHistory := TUndoHistory.Create;
end;

destructor TDesktopFileActions.Destroy;
begin
  FHistory.Free;
  inherited Destroy;
end;

procedure TDesktopFileActions.Failed(const What, Path: string; Error: LongInt);
begin
  Say('error ' + What + ' ' + Path);
  ShowMessageBox('Desktop', 'Could not ' + What + ' ' + LastPartOf(Path) + ':'#10 + ErrorText(Error), MessageOk,
    SignError);
end;

function TDesktopFileActions.NewFolder(const Folder, Name: string): string;
var
  Error: LongInt;
begin
  Result := CombinePath(Folder, FreeNameIn(Folder, Name, True));
  Error := CreateDirectory(PChar(Result));
  if Error <> ErrorNone then
  begin
    Failed('make', Result, Error);
    Exit('');
  end;
  FHistory.Push(MakeEntry(UndoNewFolder, [''], [Result]));
  Say('new-folder ' + LastPartOf(Result));
end;

function WriteTextTo(const Path, Contents: string): LongInt;
var
  Handle: Int64;
begin
  Handle := OpenFile(PChar(Path), OpenWrite or OpenCreate or OpenExclusive);
  if Handle < 0 then
    Exit(LongInt(-Handle));
  Result := ErrorNone;
  if Contents <> '' then
    Result := WriteAll(Handle, @Contents[1], Length(Contents));
  CloseFile(Handle);
end;

function TDesktopFileActions.NewFile(const Folder, Name, Contents: string): string;
var
  Error: LongInt;
begin
  Result := CombinePath(Folder, FreeNameIn(Folder, Name, False));
  Error := WriteTextTo(Result, Contents);
  if Error <> ErrorNone then
  begin
    Failed('make', Result, Error);
    Exit('');
  end;
  FHistory.Push(MakeEntry(UndoNewFile, [''], [Result]));
  Say('new-file ' + LastPartOf(Result));
end;

function TDesktopFileActions.NewFromTemplate(const Folder, Name, Template: string): string;
var
  Options: TCopyOptions;
begin
  Result := CombinePath(Folder, FreeNameIn(Folder, Name, False));
  Options := Default(TCopyOptions);
  Options.Recursive := True;
  if not CopyPath(Template, Result, Options) then
  begin
    Failed('make', Result, ErrorIo);
    Exit('');
  end;
  FHistory.Push(MakeEntry(UndoCopy, [Template], [Result]));
  Say('new-file ' + LastPartOf(Result));
end;

function TDesktopFileActions.Rename(const Path, NewName: string): string;
var
  Error: LongInt;
begin
  Result := '';
  if (NewName = '') or (Pos('/', NewName) > 0) or (NewName = '.') or (NewName = '..') then
  begin
    ShowMessageBox('Rename', 'A name cannot be empty or hold a slash.', MessageOk, SignError);
    Exit;
  end;
  if NewName = LastPartOf(Path) then
    Exit(Path);
  Result := CombinePath(ParentFolderOf(Path), NewName);
  if PathExists(PChar(Result)) then
  begin
    ShowMessageBox('Rename', 'There is already an item named ' + NewName + ' here.', MessageOk, SignError);
    Exit('');
  end;
  Error := RenamePath(PChar(Path), PChar(Result));
  if Error <> ErrorNone then
  begin
    Failed('rename', Path, Error);
    Exit('');
  end;
  FHistory.Push(MakeEntry(UndoRename, [Path], [Result]));
  Say('renamed ' + LastPartOf(Path) + ' ' + NewName);
end;

function SameVolume(const First, Second: string): Boolean;
var
  A: TFileInformation;
  B: TFileInformation;
begin
  Result := (GetLinkInformation(PChar(First), A) = ErrorNone) and (GetFileInformation(PChar(Second), B) = ErrorNone)
    and (A.VolumeNumber = B.VolumeNumber);
end;

procedure TDesktopFileActions.MoveInto(Paths: TStrings; const Folder: string; Made: TStrings);
var
  Index: LongInt;
  Sources: array of string;
  Targets: array of string;
  Target: string;
  Error: LongInt;
  Options: TCopyOptions;
begin
  Sources := nil;
  Targets := nil;
  Options := Default(TCopyOptions);
  Options.Recursive := True;
  Options.KeepLinks := True;
  Options.PreserveAttributes := True;
  for Index := 0 to Paths.Count - 1 do
  begin
    if ParentFolderOf(Paths[Index]) = Folder then
      Continue;
    Target := CombinePath(Folder, FreeNameIn(Folder, LastPartOf(Paths[Index]), IsDirectory(PChar(Paths[Index]))));
    if SameVolume(Paths[Index], Folder) then
    begin
      Error := RenamePath(PChar(Paths[Index]), PChar(Target));
      if Error <> ErrorNone then
      begin
        Failed('move', Paths[Index], Error);
        Continue;
      end;
    end
    else if not CopyPath(Paths[Index], Target, Options) or not RemoveTree(Paths[Index]) then
    begin
      Failed('move', Paths[Index], ErrorIo);
      Continue;
    end;
    Insert(Paths[Index], Sources, Length(Sources));
    Insert(Target, Targets, Length(Targets));
    if Made <> nil then
      Made.Add(Target);
  end;
  if Length(Sources) = 0 then
    Exit;
  FHistory.Push(MakeEntry(UndoMove, Sources, Targets));
  Say('moved ' + IntToStr(Length(Sources)));
end;

procedure TDesktopFileActions.CopyInto(Paths: TStrings; const Folder: string; Made: TStrings);
var
  Index: LongInt;
  Sources: array of string;
  Targets: array of string;
  Target: string;
  Options: TCopyOptions;
begin
  Sources := nil;
  Targets := nil;
  Options := Default(TCopyOptions);
  Options.Recursive := True;
  Options.KeepLinks := True;
  Options.PreserveAttributes := True;
  for Index := 0 to Paths.Count - 1 do
  begin
    Target := CombinePath(Folder, FreeNameIn(Folder, LastPartOf(Paths[Index]), IsDirectory(PChar(Paths[Index]))));
    if not CopyPath(Paths[Index], Target, Options) then
    begin
      Failed('copy', Paths[Index], ErrorIo);
      Continue;
    end;
    Insert(Paths[Index], Sources, Length(Sources));
    Insert(Target, Targets, Length(Targets));
    if Made <> nil then
      Made.Add(Target);
  end;
  if Length(Sources) = 0 then
    Exit;
  FHistory.Push(MakeEntry(UndoCopy, Sources, Targets));
  Say('copied ' + IntToStr(Length(Sources)));
end;

procedure TDesktopFileActions.LinkInto(Paths: TStrings; const Folder: string; Made: TStrings);
var
  Index: LongInt;
  Sources: array of string;
  Targets: array of string;
  Target: string;
  Error: LongInt;
begin
  Sources := nil;
  Targets := nil;
  for Index := 0 to Paths.Count - 1 do
  begin
    Target := CombinePath(Folder, FreeNameIn(Folder, ShortcutNameFor(Paths[Index]), True));
    Error := CreateSymbolicLink(PChar(Paths[Index]), PChar(Target));
    if Error <> ErrorNone then
    begin
      Failed('make a shortcut to', Paths[Index], Error);
      Continue;
    end;
    Insert(Paths[Index], Sources, Length(Sources));
    Insert(Target, Targets, Length(Targets));
    if Made <> nil then
      Made.Add(Target);
  end;
  if Length(Sources) = 0 then
    Exit;
  { Undone as a new file is: the shortcut goes to the recycle bin. }
  FHistory.Push(MakeEntry(UndoCopy, Sources, Targets));
  Say('linked ' + IntToStr(Length(Sources)));
end;

procedure TDesktopFileActions.Trash(Paths: TStrings);
var
  Index: LongInt;
  Item: TTrashItem;
  Error: LongInt;
  Sources: array of string;
  Targets: array of string;
begin
  Sources := nil;
  Targets := nil;
  for Index := 0 to Paths.Count - 1 do
  begin
    Error := MoveToTrash(Paths[Index], Item);
    if Error <> ErrorNone then
    begin
      Failed('move to the recycle bin', Paths[Index], Error);
      Continue;
    end;
    Insert(Paths[Index], Sources, Length(Sources));
    Insert(TrashItemPath(Item), Targets, Length(Targets));
  end;
  if Length(Sources) = 0 then
    Exit;
  FHistory.Push(MakeEntry(UndoTrash, Sources, Targets));
  Say('trashed ' + IntToStr(Length(Sources)));
end;

procedure TDesktopFileActions.DeleteForGood(Paths: TStrings);
var
  Index: LongInt;
  Count: LongInt;
begin
  Count := 0;
  for Index := 0 to Paths.Count - 1 do
    if RemoveTree(Paths[Index]) then
      Inc(Count)
    else
      Failed('delete', Paths[Index], ErrorIo);
  Say('deleted ' + IntToStr(Count));
end;

procedure TDesktopFileActions.EmptyTrash;
var
  Items: TTrashItems;
  Index: LongInt;
begin
  Items := ListTrash;
  for Index := 0 to High(Items) do
    if RemoveTree(TrashItemPath(Items[Index])) then
      ForgetTrashItem(Items[Index]);
  Say('emptied-trash ' + IntToStr(Length(Items)));
end;

function TDesktopFileActions.CanUndo: Boolean;
begin
  Result := FHistory.CanUndo;
end;

function TDesktopFileActions.CanRedo: Boolean;
begin
  Result := FHistory.CanRedo;
end;

function TDesktopFileActions.UndoText: string;
begin
  Result := EntryDescription(FHistory.NextUndo, True);
end;

function TDesktopFileActions.RedoText: string;
begin
  Result := EntryDescription(FHistory.NextRedo, False);
end;

procedure TDesktopFileActions.CarryOut(const Steps: TPlanSteps; Redoing: Boolean);
var
  Index: LongInt;
  Error: LongInt;
  Item: TTrashItem;
  Options: TCopyOptions;
  Entry: TUndoEntry;
  NewTargets: array of string;
  Sources: array of string;
begin
  Options := Default(TCopyOptions);
  Options.Recursive := True;
  Options.KeepLinks := True;
  NewTargets := nil;
  Sources := nil;
  for Index := 0 to High(Steps) do
    case Steps[Index].Kind of
      StepRename, StepMove:
        begin
          Error := RenamePath(PChar(Steps[Index].Source), PChar(Steps[Index].Target));
          if (Error <> ErrorNone) and not (CopyPath(Steps[Index].Source, Steps[Index].Target, Options) and
             RemoveTree(Steps[Index].Source)) then
            Say('error undo ' + Steps[Index].Source);
        end;
      StepCopy:
        if not CopyPath(Steps[Index].Source, Steps[Index].Target, Options) then
          Say('error redo copy ' + Steps[Index].Source);
      StepCreateFolder:
        CreateDirectory(PChar(Steps[Index].Source));
      StepCreateFile:
        WriteTextTo(Steps[Index].Source, '');
      StepTrash:
        if MoveToTrash(Steps[Index].Source, Item) = ErrorNone then
        begin
          Insert(Steps[Index].Source, Sources, Length(Sources));
          Insert(TrashItemPath(Item), NewTargets, Length(NewTargets));
        end;
      StepRestore:
        if TrashItemAt(Steps[Index].Source, Item) then
          RestoreFromTrash(Item, Steps[Index].Target);
    end;
  { A move to the recycle bin done again gets new names there. }
  if Redoing and (Length(Sources) > 0) and (FHistory.NextUndo.Kind = UndoTrash) then
  begin
    Entry := MakeEntry(UndoTrash, Sources, NewTargets);
    FHistory.ReplaceLastDone(Entry);
  end;
end;

procedure TDesktopFileActions.Undo;
var
  Entry: TUndoEntry;
begin
  if not FHistory.CanUndo then
    Exit;
  Entry := FHistory.Undo;
  Say(LowerCase(EntryDescription(Entry, True)));
  CarryOut(PlanFor(Entry, True), False);
end;

procedure TDesktopFileActions.Redo;
var
  Entry: TUndoEntry;
begin
  if not FHistory.CanRedo then
    Exit;
  Entry := FHistory.Redo;
  Say(LowerCase(EntryDescription(Entry, False)));
  CarryOut(PlanFor(Entry, False), True);
end;

end.
