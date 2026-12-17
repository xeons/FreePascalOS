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
  What the file manager does for other programs (the desktop) without a
  window of its own, named by the first argument:

    files --open PATH            opens PATH as a double click in a
                                 window would: a program runs, a file
                                 opens with its type's program (Open
                                 with... when there is none)
    files --open-with PATH       asks which program opens PATH (Open
                                 with), then opens it with that one
    files --properties PATH      the properties dialog of PATH
    files --compress PATH...     compresses the paths into a ZIP file
                                 beside the first (named after it, or
                                 after its folder for several), with
                                 the progress dialog
    files --trash PATH...        moves the paths to the recycle bin
    files --delete PATH...       deletes the paths for good
    files --copy-to FOLDER PATH...
    files --move-to FOLDER PATH...
                                 copies or moves the paths into FOLDER
                                 (a name taken asks Replace, Skip or
                                 Keep both)

  The file dialogs ask for these (Controls.ShellCommands): they have
  asked the user already, so none of them asks again before starting.

  Each ends when it is done (its dialogs closed); a folder given to
  --open is shown in a window instead, as `files PATH` would.
}
unit FileManager.ShellVerbs;

{$mode objfpc}
{$H+}

interface

{ Whether the arguments name a verb; if so, carries it out (running a
  message loop while dialogs are up) and returns True. }
function RunShellVerb: Boolean;

implementation

uses
  SysUtils,
  Classes,
  Abi.SystemCalls,
  Sys.Files,
  Windowing.Windows,
  Configuration.ProgramInfo,
  Configuration.ProgramFolders,
  Controls.FileNames,
  FileManager.Items,
  FileManager.FolderReading,
  FileManager.Associations,
  FileManager.Handlers,
  FileManager.Launching,
  FileManager.OpenWithDialog,
  FileManager.PropertiesDialog,
  FileManager.OperationTypes,
  FileManager.OperationRunner,
  FileManager.ConflictNames,
  FileManager.UserLists,
  FileManager.Output;

type
  { Ends the program when the compressing is done. }
  TVerbRunner = class
  public
    procedure RunnerIdle(Sender: TObject);
  end;

procedure TVerbRunner.RunnerIdle(Sender: TObject);
begin
  QuitMessageLoop(0);
end;

function AbsolutePathOf(const Path: string): string;
var
  Current: string;
begin
  if (Path <> '') and (Path[1] = '/') then
    Exit(CleanPath(Path));
  if CurrentDirectoryPath(Current) <> ErrorNone then
    Current := '/';
  Result := CombinePath(Current, Path);
end;

procedure OpenWith(const Path: string; const Info: TProgramInfo);
begin
  if Info.FolderName = 'notepad' then
    OpenWithNotepad(Path, nil)
  else if Info.FolderName = 'imageviewer' then
    OpenWithImageViewer(Path, nil)
  else
    OpenWithProgram(ProgramExecutablePath(Info), Info.Name, Path, nil);
  AddToUserList(ListRecent, Path);
end;

procedure ChooseAndOpen(const Path: string);
var
  Info: TProgramInfo;
begin
  if ChooseProgram(Path, False, nil, Info) then
    OpenWith(Path, Info);
end;

procedure OpenPath(const Path: string);
var
  Item: TFolderItem;
  Info: TProgramInfo;
begin
  if DescribeItem(Path, Item) <> ErrorNone then
  begin
    Say('error cannot open ' + Path);
    Exit;
  end;
  case OpenActionFor(Path, Item) of
    OpenActionFolder:
      OpenNewWindow(Path);
    OpenActionProgram:
      RunProgramFile(Path, nil);
  else
    if DefaultHandlerFor(Path, Info) then
      OpenWith(Path, Info)
    else
      case OpenActionFor(Path, Item) of
        OpenActionNotepad: OpenWithNotepad(Path, nil);
        OpenActionImageViewer: OpenWithImageViewer(Path, nil);
      else
        begin
          Say('error no program for ' + Path);
          ChooseAndOpen(Path);
        end;
      end;
  end;
end;

{ The archive's path for Paths: NAME.zip beside the first, numbered when
  taken. }
function ArchivePathFor(Paths: TStrings): string;
var
  Number: LongInt;
  Folder: string;
  Name: string;
begin
  Folder := ParentFolderOf(Paths[0]);
  if Paths.Count = 1 then
    Name := ChangeFileExt(LastPartOf(Paths[0]), '')
  else
    Name := LastPartOf(Folder);
  if Name = '' then
    Name := 'Archive';
  Number := 1;
  Result := CombinePath(Folder, Name + '.zip');
  while PathExists(PChar(Result)) do
  begin
    Inc(Number);
    Result := CombinePath(Folder, NumberedName(Name + '.zip', False, Number));
  end;
end;

{ Runs Request with the progress dialog (and the questions a name
  taken or an error asks), ending when it is done. }
procedure RunOperation(const Request: TOperationRequest);
var
  Runner: TOperationRunner;
  Ender: TVerbRunner;
begin
  Ender := TVerbRunner.Create;
  Runner := TOperationRunner.Create(nil, 500);
  try
    Runner.OnIdle := @Ender.RunnerIdle;
    Runner.Start(Request);
    if Runner.Busy then
      RunMessageLoop;
  finally
    Runner.Free;
    Ender.Free;
  end;
end;

{ Kind done to Paths (from the first on), into TargetFolder. }
procedure RunOperationOn(Kind: TOperationKind; Paths: TStrings; First: LongInt; const TargetFolder: string);
var
  Request: TOperationRequest;
  Index: LongInt;
begin
  if Paths.Count <= First then
    Exit;
  Request := Default(TOperationRequest);
  Request.Kind := Kind;
  Request.TargetFolder := TargetFolder;
  SetLength(Request.Sources, Paths.Count - First);
  for Index := First to Paths.Count - 1 do
    Request.Sources[Index - First] := Paths[Index];
  Say(Format('%s %d items', [LowerCase(OperationVerb(Kind)), Paths.Count - First]));
  RunOperation(Request);
end;

procedure Compress(Paths: TStrings);
var
  Target: string;
begin
  if Paths.Count = 0 then
    Exit;
  Target := ArchivePathFor(Paths);
  Say('compressing ' + Target);
  RunOperationOn(OperationCompress, Paths, 0, Target);
end;

function RunShellVerb: Boolean;
var
  Verb: string;
  Paths: TStringList;
  Index: LongInt;
begin
  Result := False;
  if ParamCount < 2 then
    Exit;
  Verb := ParamStr(1);
  if (Verb <> '--open') and (Verb <> '--open-with') and (Verb <> '--properties') and (Verb <> '--compress') and
     (Verb <> '--trash') and (Verb <> '--delete') and (Verb <> '--copy-to') and (Verb <> '--move-to') then
    Exit;
  Result := True;
  Paths := TStringList.Create;
  try
    for Index := 2 to ParamCount do
      Paths.Add(AbsolutePathOf(ParamStr(Index)));
    if Verb = '--open' then
      OpenPath(Paths[0])
    else if Verb = '--open-with' then
      ChooseAndOpen(Paths[0])
    else if Verb = '--properties' then
      ShowItemProperties(Paths[0], nil)
    else if Verb = '--trash' then
      RunOperationOn(OperationTrash, Paths, 0, '')
    else if Verb = '--delete' then
      RunOperationOn(OperationDelete, Paths, 0, '')
    else if Verb = '--copy-to' then
      RunOperationOn(OperationCopy, Paths, 1, Paths[0])
    else if Verb = '--move-to' then
      RunOperationOn(OperationMove, Paths, 1, Paths[0])
    else
      Compress(Paths);
  finally
    Paths.Free;
  end;
end;

end.
