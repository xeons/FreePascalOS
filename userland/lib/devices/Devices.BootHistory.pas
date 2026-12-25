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
  The boots the driver service keeps (the design's remembered devices
  and the timeline of earlier boots): /var/lib/drivers/boots holds one
  folder a boot, boot-NNNNNN, the last KeptBoots (10) of them; an older
  one is removed when a new boot's is made.

  A boot's folder:

    boot.txt     "number N", "start NANOSECONDS" (the wall clock less
                 the time since start: the log service's way to tell a
                 new boot from the service started again), "started
                 YYYY-MM-DD HH:MM:SS", "devices N", "events N", "saved
                 A|B"
    A/, B/       a recording of /dev/devices (Devices.ManagerReader's
                 RecordDeviceManager: the nodes with every part, the
                 drivers, the timeline, the class devices), written in
                 turn: a new one goes in the folder "saved" does not
                 name, and boot.txt names it once it is whole, so a
                 machine that stops while writing keeps the last whole
                 one

  The driver service writes its boot's when it starts and again when
  the device manager's generation or timeline changed (at most every
  few seconds). Readers lay the earlier boots over the running
  system's tree (AddEarlierBoots): each device of an earlier boot that
  is not here now becomes a remembered node (not connected, greyed,
  under Hidden devices) saying when it was last seen and which driver
  it had; their events go to Tree.EarlierEvents with their boot's
  number. "forget" (devices forget) adds the device to the folder's
  file "forgotten", which leaves it out from then on.
}
unit Devices.BootHistory;

{$mode objfpc}{$H+}

interface

uses
  Classes,
  Devices.Model,
  Devices.ManagerReader;

const
  DefaultBootHistoryFolder = '/var/lib/drivers/boots';
  KeptBoots = 10;
  BootRecordFileName = 'boot.txt';
  ForgottenFileName = 'forgotten';
  { Two starts this close are the same boot. }
  SameBootSlackNanoseconds = 5000000000;

{ The boots kept under Root, newest first (by number). }
function ListBootRecords(const Root: string): TDeviceBootInfos;
{ This boot's record (StartNanoseconds: the wall clock less the time
  since start): the one whose start is that close, else a new one after
  the newest, the oldest beyond KeptBoots removed. False if Root
  cannot be written. }
function OpenBootRecord(const Root: string; StartNanoseconds: Int64; const StartedText: string;
  out Boot: TDeviceBootInfo): Boolean;
{ Writes the device manager as it is now into Boot's folder. }
function SaveBootRecord(Reader: TDeviceManagerReader; var Boot: TDeviceBootInfo): Boolean;
{ The recording folder of a boot's last whole save ('' if none). }
function BootRecordingFolder(constref Boot: TDeviceBootInfo): string;
{ Lays the boots under Root other than the one started at
  CurrentStartNanoseconds over Tree: remembered devices and earlier
  events. Returns how many devices it added. }
function AddEarlierBoots(Tree: TDeviceTree; const Root: string; CurrentStartNanoseconds: Int64): Integer;
{ Leaves NodeId out of the earlier boots from now on. }
function ForgetRememberedDevice(const Root, NodeId: string): Boolean;
function ForgottenDevices(const Root: string): TStringList;

{ Folder and everything in it removed (the tests start from none). }
procedure RemoveTree(const Folder: string);

implementation

uses
  SysUtils,
  Devices.ManagerNodes;

function BootFolderName(Number: Integer): string;
begin
  Result := Format('boot-%.6d', [Number]);
end;

function ReadBootFile(const Folder: string; out Boot: TDeviceBootInfo): Boolean;
var
  Lines: TStringList;
  Index: Integer;
  Key, Value: string;
  Space: Integer;
begin
  Boot := Default(TDeviceBootInfo);
  Boot.Folder := IncludeTrailingPathDelimiter(Folder);
  Result := False;
  if not FileExists(Boot.Folder + BootRecordFileName) then
    Exit;
  Lines := TStringList.Create;
  try
    try
      Lines.LoadFromFile(Boot.Folder + BootRecordFileName);
    except
      on EStreamError do
        Exit;
    end;
    for Index := 0 to Lines.Count - 1 do
    begin
      Space := Pos(' ', Lines[Index]);
      if Space = 0 then
        Continue;
      Key := Copy(Lines[Index], 1, Space - 1);
      Value := Copy(Lines[Index], Space + 1, Length(Lines[Index]));
      if Key = 'number' then
        Boot.Number := StrToIntDef(Value, 0)
      else if Key = 'start' then
        Boot.StartNanoseconds := StrToInt64Def(Value, 0)
      else if Key = 'started' then
        Boot.Started := Value
      else if Key = 'devices' then
        Boot.DeviceCount := StrToIntDef(Value, 0)
      else if Key = 'events' then
        Boot.EventCount := StrToIntDef(Value, 0)
      else if Key = 'saved' then
        Boot.Saved := Value;
    end;
    Result := Boot.Number > 0;
  finally
    Lines.Free;
  end;
end;

function WriteBootFile(constref Boot: TDeviceBootInfo): Boolean;
var
  Lines: TStringList;
begin
  Lines := TStringList.Create;
  try
    Lines.Add('number ' + IntToStr(Boot.Number));
    Lines.Add('start ' + IntToStr(Boot.StartNanoseconds));
    Lines.Add('started ' + Boot.Started);
    Lines.Add('devices ' + IntToStr(Boot.DeviceCount));
    Lines.Add('events ' + IntToStr(Boot.EventCount));
    if Boot.Saved <> '' then
      Lines.Add('saved ' + Boot.Saved);
    try
      Lines.SaveToFile(Boot.Folder + BootRecordFileName + '.new');
      if FileExists(Boot.Folder + BootRecordFileName) then
        DeleteFile(Boot.Folder + BootRecordFileName);
      Result := RenameFile(Boot.Folder + BootRecordFileName + '.new', Boot.Folder + BootRecordFileName);
    except
      on EStreamError do
        Result := False;
    end;
  finally
    Lines.Free;
  end;
end;

function ListBootRecords(const Root: string): TDeviceBootInfos;
var
  Search: TSearchRec;
  Boot: TDeviceBootInfo;
  Index, Place: Integer;
begin
  Result := nil;
  if FindFirst(IncludeTrailingPathDelimiter(Root) + 'boot-*', faDirectory, Search) = 0 then
  begin
    repeat
      if ((Search.Attr and faDirectory) <> 0) and
         ReadBootFile(IncludeTrailingPathDelimiter(Root) + Search.Name, Boot) then
      begin
        Place := Length(Result);
        for Index := 0 to High(Result) do
          if Result[Index].Number < Boot.Number then
          begin
            Place := Index;
            Break;
          end;
        Insert(Boot, Result, Place);
      end;
    until FindNext(Search) <> 0;
    FindClose(Search);
  end;
end;

procedure RemoveTree(const Folder: string);
var
  Search: TSearchRec;
  Path: string;
begin
  Path := IncludeTrailingPathDelimiter(Folder);
  if FindFirst(Path + '*', faAnyFile or faDirectory, Search) = 0 then
  begin
    repeat
      if (Search.Name = '.') or (Search.Name = '..') then
        Continue;
      if (Search.Attr and faDirectory) <> 0 then
        RemoveTree(Path + Search.Name)
      else
        DeleteFile(Path + Search.Name);
    until FindNext(Search) <> 0;
    FindClose(Search);
  end;
  RemoveDir(ExcludeTrailingPathDelimiter(Path));
end;

function OpenBootRecord(const Root: string; StartNanoseconds: Int64; const StartedText: string;
  out Boot: TDeviceBootInfo): Boolean;
var
  Boots: TDeviceBootInfos;
  Index: Integer;
begin
  Boot := Default(TDeviceBootInfo);
  ForceDirectories(Root);
  Boots := ListBootRecords(Root);
  for Index := 0 to High(Boots) do
    if Abs(Boots[Index].StartNanoseconds - StartNanoseconds) <= SameBootSlackNanoseconds then
    begin
      Boot := Boots[Index];
      Exit(True);
    end;
  if Length(Boots) > 0 then
    Boot.Number := Boots[0].Number + 1
  else
    Boot.Number := 1;
  Boot.StartNanoseconds := StartNanoseconds;
  Boot.Started := StartedText;
  Boot.Folder := IncludeTrailingPathDelimiter(IncludeTrailingPathDelimiter(Root) + BootFolderName(Boot.Number));
  if not ForceDirectories(Boot.Folder) then
    Exit(False);
  Result := WriteBootFile(Boot);
  { The oldest beyond KeptBoots (this one counts). }
  for Index := KeptBoots - 1 to High(Boots) do
    RemoveTree(Boots[Index].Folder);
end;

function BootRecordingFolder(constref Boot: TDeviceBootInfo): string;
begin
  if Boot.Saved = '' then
    Result := ''
  else
    Result := IncludeTrailingPathDelimiter(Boot.Folder + Boot.Saved) + DeviceManagerFolderName;
end;

function SaveBootRecord(Reader: TDeviceManagerReader; var Boot: TDeviceBootInfo): Boolean;
var
  Next: string;
  Tree: TDeviceTree;
  Recorded: TRecordedDeviceManagerReader;
  Index: Integer;
  Devices: Integer;
begin
  if Boot.Saved = 'A' then
    Next := 'B'
  else
    Next := 'A';
  RemoveTree(Boot.Folder + Next);
  if RecordDeviceManager(Reader, Boot.Folder + Next) = 0 then
    Exit(False);
  { Its counts, read back from what was written. }
  Tree := TDeviceTree.Create;
  Recorded := TRecordedDeviceManagerReader.Create(IncludeTrailingPathDelimiter(Boot.Folder + Next) +
    DeviceManagerFolderName);
  try
    if MergeDeviceManagerNodes(Tree, Recorded) then
    begin
      Devices := 0;
      for Index := 0 to Tree.Count - 1 do
        if (Tree[Index].KernelId <> 0) and not Tree[Index].Remembered then
          Inc(Devices);
      Boot.DeviceCount := Devices;
      Boot.EventCount := Tree.EventCount;
    end;
  finally
    Recorded.Free;
    Tree.Free;
  end;
  Boot.Saved := Next;
  Result := WriteBootFile(Boot);
end;

function ForgottenDevices(const Root: string): TStringList;
begin
  Result := TStringList.Create;
  Result.Sorted := True;
  Result.Duplicates := dupIgnore;
  if FileExists(IncludeTrailingPathDelimiter(Root) + ForgottenFileName) then
    try
      Result.LoadFromFile(IncludeTrailingPathDelimiter(Root) + ForgottenFileName);
    except
      on EStreamError do
        Result.Clear;
    end;
end;

function ForgetRememberedDevice(const Root, NodeId: string): Boolean;
var
  Forgotten: TStringList;
begin
  Forgotten := ForgottenDevices(Root);
  try
    Forgotten.Add(NodeId);
    try
      ForceDirectories(Root);
      Forgotten.SaveToFile(IncludeTrailingPathDelimiter(Root) + ForgottenFileName);
      Result := True;
    except
      on EStreamError do
        Result := False;
    end;
  finally
    Forgotten.Free;
  end;
end;

function BootTitleText(constref Boot: TDeviceBootInfo): string;
begin
  Result := Format('boot %d', [Boot.Number]);
  if Boot.Started <> '' then
    Result := Result + ' (' + Boot.Started + ')';
end;

{ A remembered copy of an earlier boot's Node. }
function RememberedCopy(Node: TDeviceNode; constref Boot: TDeviceBootInfo): TDeviceNode;
begin
  Result := TDeviceNode.Create(Node.Id, Node.Bus);
  Result.ParentId := Node.ParentId;
  Result.Groups := Node.Groups;
  Result.Name := Node.Name;
  Result.NameSource := Node.NameSource;
  Result.Location := Node.Location;
  Result.Identifiers.Assign(Node.Identifiers);
  Result.Driver := Node.Driver;
  Result.DriverMode := Node.DriverMode;
  Result.KernelName := Node.KernelName;
  Result.BindingRule := Node.BindingRule;
  Result.BindingRank := Node.BindingRank;
  Result.IsPart := Node.IsPart;
  Result.Status := StatusGone;
  Result.Remembered := True;
  Result.IsHidden := True;
  Result.StatusText := 'not connected: last seen in ' + BootTitleText(Boot);
  if Node.Driver <> '' then
    Result.StatusText := Result.StatusText + '; its driver was ' + Node.Driver;
  Result.AddProperty('Last seen', BootTitleText(Boot));
  Result.AddProperty('Last seen boot', IntToStr(Boot.Number));
  if Node.Status <> StatusGone then
    Result.AddProperty('State then', StatusName(Node.Status));
end;

function AddEarlierBoots(Tree: TDeviceTree; const Root: string; CurrentStartNanoseconds: Int64): Integer;
var
  Boots: TDeviceBootInfos;
  BootIndex, Index: Integer;
  Earlier: TDeviceTree;
  Recorded: TRecordedDeviceManagerReader;
  Node: TDeviceNode;
  Event, Copy: TDeviceEvent;
  Folder: string;
  Forgotten: TStringList;
  Added: Boolean;
begin
  Result := 0;
  Boots := ListBootRecords(Root);
  Forgotten := ForgottenDevices(Root);
  Added := False;
  try
    for BootIndex := 0 to High(Boots) do
    begin
      if Abs(Boots[BootIndex].StartNanoseconds - CurrentStartNanoseconds) <= SameBootSlackNanoseconds then
      begin
        Tree.BootNumber := Boots[BootIndex].Number;
        Continue;
      end;
      Insert(Boots[BootIndex], Tree.EarlierBoots, Length(Tree.EarlierBoots));
      Folder := BootRecordingFolder(Boots[BootIndex]);
      if Folder = '' then
        Continue;
      Earlier := TDeviceTree.Create;
      Recorded := TRecordedDeviceManagerReader.Create(Folder);
      try
        if not MergeDeviceManagerNodes(Earlier, Recorded) then
          Continue;
        for Index := 0 to Earlier.Count - 1 do
        begin
          Node := Earlier[Index];
          if (Node.KernelId = 0) or (Node = Earlier.Root) or (Node.Bus = BusGroup) or
             (Tree.Find(Node.Id) <> nil) or (Forgotten.IndexOf(Node.Id) >= 0) then
            Continue;
          Tree.Add(RememberedCopy(Node, Boots[BootIndex]));
          Added := True;
          Inc(Result);
        end;
        for Index := 0 to Earlier.EventCount - 1 do
        begin
          Event := Earlier.Event(Index);
          if Forgotten.IndexOf(Event.NodeId) >= 0 then
            Continue;
          Copy := TDeviceEvent.Create;
          Copy.Sequence := Event.Sequence;
          Copy.Time := Event.Time;
          Copy.NodeId := Event.NodeId;
          Copy.KernelNodeId := Event.KernelNodeId;
          Copy.Kind := Event.Kind;
          Copy.Status := Event.Status;
          Copy.StatusCode := Event.StatusCode;
          Copy.Driver := Event.Driver;
          Copy.Text := Event.Text;
          Copy.Boot := Boots[BootIndex].Number;
          Tree.EarlierEvents.Add(Copy);
        end;
      finally
        Recorded.Free;
        Earlier.Free;
      end;
    end;
  finally
    Forgotten.Free;
  end;
  if Added then
    Tree.Link;
end;

end.
