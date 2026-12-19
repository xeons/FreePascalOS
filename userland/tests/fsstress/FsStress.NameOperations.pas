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
  The workers' operations on names: rename within and across folders,
  hard links and unlinking one name, symbolic links, making and
  removing folders. A name is reserved in its folder before it is made
  (so a folder is only removed when the model knows it empty, and rmdir
  must then work). Running out of space must leave things as they were:
  the old name there, the new one not.
}
unit FsStress.NameOperations;

{$mode objfpc}{$H+}

interface

uses
  FsStress.Content,
  FsStress.Model,
  FsStress.Context;

procedure RenameModelFile(Context: TStressContext; var Random: TStressRandom; ModelFile: TModelFile);
procedure AddHardLink(Context: TStressContext; var Random: TStressRandom; ModelFile: TModelFile);
procedure RemoveOneName(Context: TStressContext; var Random: TStressRandom; ModelFile: TModelFile);
procedure MakeSymbolicLink(Context: TStressContext; var Random: TStressRandom);
procedure RemoveSymbolicLink(Context: TStressContext; var Random: TStressRandom);
procedure MakeFolder(Context: TStressContext; var Random: TStressRandom);
procedure RemoveFolder(Context: TStressContext; var Random: TStressRandom);

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Files,
  FsStress.Report,
  FsStress.FileOperations;

{ How deep the workers' folders go below a fixed one. }
const
  MaximumFolderDepth = 3;

var
  { Numbers for links and folders (unique in the process). }
  NextNameNumber: LongInt = 0;

function NewNumber: LongInt;
begin
  Result := InterlockedIncrement(NextNameNumber);
end;

{ After a call that ran out of space: OldPath (if any) is there, NewPath
  is not. }
procedure ExpectUnchanged(Context: TStressContext; const What, OldPath, NewPath: string);
var
  Information: TFileInformation;
begin
  Context.CountNoSpace;
  if (OldPath <> '') and (GetLinkInformation(PChar(OldPath), Information) <> ErrorNone) then
    ReportFailure(What + ' ran out of space and took ' + OldPath + ' away');
  if GetLinkInformation(PChar(NewPath), Information) = ErrorNone then
    ReportFailure(What + ' ran out of space but left ' + NewPath);
end;

procedure RenameModelFile(Context: TStressContext; var Random: TStressRandom; ModelFile: TModelFile);
var
  NameNumber, Error: LongInt;
  OldName, NewName, OldPath, NewPath, Folder: string;
begin
  NameNumber := LongInt(RandomBelow(Random, Length(ModelFile.Names)));
  OldName := ModelFile.Names[NameNumber];
  { Half within its folder, half to another. }
  if RandomChance(Random, 50) then
    Folder := ParentOf(OldName)
  else
    Folder := Context.Model.RandomFolder(Random);
  NewName := NewFileName(Random, Folder, ModelFile.Id, 'f');
  if not Context.Model.ReserveName(NewName) then
    Exit;
  BeforeChange(Context, ModelFile);
  OldPath := FullPathOf(Context, OldName);
  NewPath := FullPathOf(Context, NewName);
  Error := RenamePath(PChar(OldPath), PChar(NewPath));
  if Error = ErrorNone then
  begin
    Context.Model.ReleaseName(OldName);
    ModelFile.Names[NameNumber] := NewName;
    Context.Count(OperationRename);
    Exit;
  end;
  Context.Model.ReleaseName(NewName);
  if Error = ErrorNoSpace then
    ExpectUnchanged(Context, 'renaming ' + OldPath, OldPath, NewPath)
  else
    ReportFailure('renaming ' + OldPath + ' to ' + NewPath + ': ' + ErrorText(Error));
end;

procedure AddHardLink(Context: TStressContext; var Random: TStressRandom; ModelFile: TModelFile);
var
  NewName, NewPath: string;
  Error: LongInt;
begin
  if not Context.Target.HasHardLinks or (Length(ModelFile.Names) >= 4) then
    Exit;
  NewName := NewFileName(Random, Context.Model.RandomFolder(Random), ModelFile.Id, 'h');
  if not Context.Model.ReserveName(NewName) then
    Exit;
  BeforeChange(Context, ModelFile);
  NewPath := FullPathOf(Context, NewName);
  Error := CreateHardLink(PChar(FullPathOf(Context, ModelFile.Names[0])), PChar(NewPath));
  if Error = ErrorNone then
  begin
    SetLength(ModelFile.Names, Length(ModelFile.Names) + 1);
    ModelFile.Names[High(ModelFile.Names)] := NewName;
    Context.Count(OperationHardLink);
    Exit;
  end;
  Context.Model.ReleaseName(NewName);
  if Error = ErrorNoSpace then
    ExpectUnchanged(Context, 'linking ' + NewPath, '', NewPath)
  else
    ReportFailure('a hard link ' + NewPath + ' to ' + ModelFile.Names[0] + ': ' + ErrorText(Error));
end;

procedure RemoveOneName(Context: TStressContext; var Random: TStressRandom; ModelFile: TModelFile);
var
  NameNumber, Error: LongInt;
  Name: string;
begin
  if Length(ModelFile.Names) < 2 then
    Exit;
  NameNumber := LongInt(RandomBelow(Random, Length(ModelFile.Names)));
  Name := ModelFile.Names[NameNumber];
  BeforeChange(Context, ModelFile);
  Error := RemovePath(PChar(FullPathOf(Context, Name)));
  if Error <> ErrorNone then
  begin
    ReportFailure(FullPathOf(Context, Name) + ': unlinking it: ' + ErrorText(Error));
    Exit;
  end;
  Context.Model.ReleaseName(Name);
  ModelFile.Names[NameNumber] := ModelFile.Names[High(ModelFile.Names)];
  SetLength(ModelFile.Names, Length(ModelFile.Names) - 1);
  Context.Count(OperationUnlinkName);
end;

procedure MakeSymbolicLink(Context: TStressContext; var Random: TStressRandom);
var
  Name, Path, LinkTarget: string;
  Error: LongInt;
begin
  if not Context.Target.HasSymbolicLinks or (Context.Model.Links.Count >= Context.MaximumFiles div 2) then
    Exit;
  Name := JoinPath(Context.Model.RandomFolder(Random), Format('l%d-%d', [Context.Model.ProcessIndex, NewNumber]));
  { A target that may or may not exist: links are text. }
  case RandomBelow(Random, 3) of
    0: LinkTarget := '../d' + IntToStr(RandomBelow(Random, 4)) + '/f' + IntToHex(NextRandom(Random), 1);
    1: LinkTarget := 'nowhere-' + IntToStr(RandomBelow(Random, 100000));
  else
    LinkTarget := '/fss/' + StringOfChar('x', 1 + RandomBelow(Random, 200));
  end;
  if not Context.Model.ReserveName(Name) then
    Exit;
  Path := FullPathOf(Context, Name);
  Error := CreateSymbolicLink(PChar(LinkTarget), PChar(Path));
  if Error = ErrorNone then
  begin
    Context.Model.AddLink(Name, LinkTarget);
    Context.Count(OperationSymbolicLink);
    Exit;
  end;
  Context.Model.ReleaseName(Name);
  if Error = ErrorNoSpace then
    ExpectUnchanged(Context, 'a symbolic link', '', Path)
  else
    ReportFailure(Path + ': making a symbolic link: ' + ErrorText(Error));
end;

procedure RemoveSymbolicLink(Context: TStressContext; var Random: TStressRandom);
var
  Link: TModelLink;
  Error: LongInt;
begin
  Link := Context.Model.TakeRandomLink(Random);
  if Link = nil then
    Exit;
  Error := RemovePath(PChar(FullPathOf(Context, Link.Name)));
  if Error <> ErrorNone then
  begin
    ReportFailure(FullPathOf(Context, Link.Name) + ': removing the symbolic link: ' + ErrorText(Error));
    Context.Model.Lock;
    Context.Model.Links.Add(Link);
    Context.Model.Unlock;
    Exit;
  end;
  Context.Model.ReleaseName(Link.Name);
  Link.Free;
  Context.Count(OperationRemoveLink);
end;

function FolderDepth(const Path: string): LongInt;
var
  Index: LongInt;
begin
  Result := 0;
  for Index := 1 to Length(Path) do
    if Path[Index] = '/' then
      Inc(Result);
end;

procedure MakeFolder(Context: TStressContext; var Random: TStressRandom);
var
  Parent, Name, Path: string;
  Error: LongInt;
begin
  if Context.Model.Folders.Count > 40 then
    Exit;
  Parent := Context.Model.RandomFolder(Random);
  if FolderDepth(Parent) >= MaximumFolderDepth then
    Exit;
  Name := JoinPath(Parent, Format('s%d-%d', [Context.Model.ProcessIndex, NewNumber]));
  if not Context.Model.ReserveName(Name) then
    Exit;
  Path := FullPathOf(Context, Name);
  Error := CreateDirectory(PChar(Path));
  if Error = ErrorNone then
  begin
    Context.Model.AddFolder(Name, True);
    Context.Count(OperationMakeFolder);
    Exit;
  end;
  Context.Model.ReleaseName(Name);
  if Error = ErrorNoSpace then
    ExpectUnchanged(Context, 'making a folder', '', Path)
  else
    ReportFailure(Path + ': making the folder: ' + ErrorText(Error));
end;

procedure RemoveFolder(Context: TStressContext; var Random: TStressRandom);
var
  Name: string;
  Error: LongInt;
begin
  Name := Context.Model.RandomFolder(Random, True);
  if (Name = '') or not Context.Model.BeginFolderRemoval(Name) then
    Exit;
  Error := RemovePath(PChar(FullPathOf(Context, Name)));
  Context.Model.EndFolderRemoval(Name, Error = ErrorNone);
  if Error = ErrorNone then
    Context.Count(OperationRemoveFolder)
  else
    ReportFailure(FullPathOf(Context, Name) + ': removing the empty folder: ' + ErrorText(Error));
end;

end.
