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

  The behaviour follows uBlock Origin (https://github.com/gorhill/uBlock),
  Copyright (C) 2014-present Raymond Hill, under the GNU General Public
  License version 3.
}

{
  The filter lists of the browser's content blocker (uBO's assets and
  their updates): the catalogue and which lists are on, lists added by
  address, the download schedule, and the user's filter image, compiled
  on the worker thread from the lists in use and My filters and handed
  to every content process and to the browser's own blocker.
}
unit Browser.BlockerLists;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Classes,
  Windowing.Messages,
  Controls.Timers,
  ContentBlocking.ListCatalogue,
  ContentBlocking.ListSchedule,
  ContentBlocking.UserImages,
  ContentBlocking.FilterOrigins,
  Browser.BlockerStore,
  Browser.BlockerWorker;

const
  { Posted by the worker with a finished job. }
  MessageBlockerJobDone = $0F31;

type
  TBlockerLists = class(TMessageReceiver)
  private
    FCatalogue: TFilterListCatalogue;
    FStates: TListStates;
    FWorker: TBlockerWorker;
    FTimer: TTimer;
    FOnChanged: TNotifyEvent;
    FMyFilters: string;
    FTrustMyFilters: Boolean;
    FAutoUpdate: Boolean;
    { Lists waiting for a download, and the one going. }
    FQueue: TStringList;
    FDownloading: string;
    FDownloadedAny: Boolean;
    FAutomatic: Boolean;
    FCompiling: Boolean;
    FCompileAgain: Boolean;
    FImageFile: string;
    FImageNumber: LongInt;
    FStatus: string;
    FOrigins: TFilterOriginIndex;
    procedure Changed;
    procedure TimerFired(Sender: TTimer);
    procedure JobDone(Job: TBlockerJob);
    procedure DownloadNext;
    procedure CompileImage;
    procedure UseImage(const FileName, Signature: string);
    procedure CollectSources(out Sources: TUserListSources; out Files: TStringArray);
    function NeedsUserImage(const Sources: TUserListSources): Boolean;
    function SystemCopyFresh(const Id: string): Boolean;
  public
    constructor Create;
    destructor Destroy; override;
    procedure ReceiveMessage(var Message: TPostedMessage); override;
    { The catalogue, the lists added by address and the lists' states
      from the profile. }
    procedure Load;
    procedure SaveLists;
    procedure StartWorker;
    procedure Stop;
    function Started: Boolean;
    { What the image is compiled with (set before EnsureImage). }
    procedure UseSettings(const MyFilters: string; TrustMyFilters, AutoUpdate: Boolean);
    { The image the lists and My filters call for: the system's, the
      last session's or a new one (compiled on the worker thread). }
    procedure EnsureImage;
    { The user's image file ('' : the system's is used). }
    property ImageFile: string read FImageFile;
    property Catalogue: TFilterListCatalogue read FCatalogue;
    property States: TListStates read FStates;
    procedure SetListEnabled(const Id: string; Value: Boolean);
    function AddCustomList(const Url: string): Boolean;
    procedure RemoveCustomList(const Id: string);
    { Exactly these lists on; custom ones added first (a backup). }
    procedure UseLists(const CustomUrls, EnabledIds: array of string);
    { The catalogue's defaults, no lists added by address. }
    procedure ResetLists;
    function CustomListUrls: TStringArray;
    function EnabledListIds: TStringArray;
    { Downloads the lists that are due (Force: every list that is on). }
    procedure UpdateLists(Force: Boolean);
    procedure ScheduleUpdates(DelaySeconds: LongInt);
    function UpdatesScheduled: Boolean;
    function Updating: Boolean;
    property Status: string read FStatus;
    { Which list a filter came from (MyFiltersListName for My filters),
      and a list's title. }
    function ListOfFilter(const Filter: string): string;
    function ListTitle(const Id: string): string;
    { Told when the lists, their states or the status change. }
    property OnChanged: TNotifyEvent read FOnChanged write FOnChanged;
  end;

implementation

uses
  WebView.ContentBlocking,
  WebView.ContentProcesses;

const
  StatesFileName = 'lists.state';
  CustomListsFileName = 'custom-lists.txt';
  SignatureFileName = 'image.signature';

function UnixNow: Int64;
begin
  Result := Trunc((Now - UnixDateDelta) * SecsPerDay);
end;

constructor TBlockerLists.Create;
begin
  inherited Create;
  FCatalogue := TFilterListCatalogue.Create;
  FStates := TListStates.Create;
  FQueue := TStringList.Create;
  FAutoUpdate := True;
  FTimer := TTimer.Create(Self);
  FTimer.Enabled := False;
  FTimer.OnTimer := @TimerFired;
end;

destructor TBlockerLists.Destroy;
begin
  FTimer.Free;
  FWorker.Free;
  FOrigins.Free;
  FQueue.Free;
  FStates.Free;
  FCatalogue.Free;
  inherited Destroy;
end;

procedure TBlockerLists.Changed;
begin
  if Assigned(FOnChanged) then
    FOnChanged(Self);
end;

procedure TBlockerLists.Load;
var
  Index: Integer;
  Customs: TStringList;
begin
  if not FCatalogue.LoadFile(SystemCatalogueFile) then
    FCatalogue.LoadText('');
  Customs := TStringList.Create;
  try
    Customs.Text := ReadBlockerFile(CustomListsFileName);
    for Index := 0 to Customs.Count - 1 do
      if Trim(Customs[Index]) <> '' then
        FCatalogue.AddCustom(Trim(Customs[Index]), '');
  finally
    Customs.Free;
  end;
  FStates.LoadText(ReadBlockerFile(StatesFileName));
  FStates.AddDefaults(FCatalogue);
end;

procedure TBlockerLists.StartWorker;
begin
  if FWorker = nil then
    FWorker := TBlockerWorker.Create(Self, MessageBlockerJobDone);
end;

procedure TBlockerLists.Stop;
begin
  FTimer.Enabled := False;
  if FWorker <> nil then
    FWorker.Stop;
end;

function TBlockerLists.Started: Boolean;
begin
  Result := FWorker <> nil;
end;

procedure TBlockerLists.UseSettings(const MyFilters: string; TrustMyFilters, AutoUpdate: Boolean);
begin
  if MyFilters <> FMyFilters then
    FreeAndNil(FOrigins);
  FMyFilters := MyFilters;
  FTrustMyFilters := TrustMyFilters;
  FAutoUpdate := AutoUpdate;
end;

function TBlockerLists.UpdatesScheduled: Boolean;
begin
  Result := FTimer.Enabled;
end;

procedure TBlockerLists.UseLists(const CustomUrls, EnabledIds: array of string);
var
  Index, Item: Integer;
  Enable: Boolean;
begin
  for Index := 0 to High(CustomUrls) do
    FCatalogue.AddCustom(CustomUrls[Index], '');
  for Index := 0 to FCatalogue.Count - 1 do
  begin
    Enable := False;
    for Item := 0 to High(EnabledIds) do
      if EnabledIds[Item] = FCatalogue.Entry(Index).Id then
        Enable := True;
    FStates.SetEnabled(FCatalogue.Entry(Index).Id, Enable);
  end;
  SaveLists;
end;

procedure TBlockerLists.ResetLists;
var
  Index: Integer;
begin
  for Index := FCatalogue.Count - 1 downto 0 do
    if FCatalogue.Entry(Index).Custom then
      FCatalogue.RemoveCustom(FCatalogue.Entry(Index).Id);
  for Index := 0 to FCatalogue.Count - 1 do
    FStates.SetEnabled(FCatalogue.Entry(Index).Id, FCatalogue.Entry(Index).OnByDefault);
  SaveLists;
end;

function TBlockerLists.CustomListUrls: TStringArray;
var
  Index: Integer;
begin
  Result := nil;
  for Index := 0 to FCatalogue.Count - 1 do
    if FCatalogue.Entry(Index).Custom then
      Insert(FCatalogue.Entry(Index).Url, Result, Length(Result));
end;

function TBlockerLists.EnabledListIds: TStringArray;
var
  Index: Integer;
begin
  Result := nil;
  for Index := 0 to FCatalogue.Count - 1 do
    if FStates.IsEnabled(FCatalogue.Entry(Index).Id) then
      Insert(FCatalogue.Entry(Index).Id, Result, Length(Result));
end;

procedure TBlockerLists.SetListEnabled(const Id: string; Value: Boolean);
var
  State: TListState;
begin
  if FStates.IsEnabled(Id) = Value then
    Exit;
  FStates.SetEnabled(Id, Value);
  SaveLists;
  State := FStates.Find(Id);
  { A list turned on that the browser does not have yet is fetched. }
  if Value and (State.WriteTime <= 0) and not FileExists(ListCacheFile(Id)) and (SystemListFile(Id) = '') then
  begin
    if FQueue.IndexOf(Id) < 0 then
      FQueue.Add(Id);
    FAutomatic := False;
    DownloadNext;
  end
  else
    EnsureImage;
  Changed;
end;

function TBlockerLists.AddCustomList(const Url: string): Boolean;
begin
  Result := FCatalogue.AddCustom(Url, '');
  if not Result then
    Exit;
  FStates.SetEnabled(Trim(Url), False);
  SetListEnabled(Trim(Url), True);
end;

procedure TBlockerLists.RemoveCustomList(const Id: string);
var
  Index: Integer;
begin
  Index := FCatalogue.IndexOf(Id);
  if (Index < 0) or not FCatalogue.Entry(Index).Custom then
    Exit;
  FCatalogue.RemoveCustom(Id);
  FStates.Remove(Id);
  if FileExists(ListCacheFile(Id)) then
    DeleteFile(ListCacheFile(Id));
  SaveLists;
  EnsureImage;
  Changed;
end;

procedure TBlockerLists.ScheduleUpdates(DelaySeconds: LongInt);
begin
  FTimer.Enabled := False;
  FTimer.Interval := DelaySeconds * 1000;
  FTimer.Enabled := True;
end;

procedure TBlockerLists.TimerFired(Sender: TTimer);
begin
  FTimer.Enabled := False;
  if FDownloading <> '' then
    Exit;
  if FQueue.Count > 0 then
    DownloadNext
  else
    UpdateLists(False);
  if FAutoUpdate and (FQueue.Count = 0) and (FDownloading = '') then
    ScheduleUpdates(AutoUpdatePeriodSeconds);
end;

procedure TBlockerLists.UpdateLists(Force: Boolean);
var
  Due: TStringArray;
  Index: Integer;
begin
  Due := DueLists(FCatalogue, FStates, UnixNow, Force);
  for Index := 0 to High(Due) do
    if (FQueue.IndexOf(Due[Index]) < 0) and (Due[Index] <> FDownloading) and
       (Force or not SystemCopyFresh(Due[Index])) then
      FQueue.Add(Due[Index]);
  FAutomatic := not Force;
  if FQueue.Count > 0 then
    DownloadNext;
  Changed;
end;

{ A list never downloaded whose copy in the system is still fresh (the
  system was built from it lately) is not due yet. }
function TBlockerLists.SystemCopyFresh(const Id: string): Boolean;
var
  FileName: string;
  Index, Days: Integer;
  Age: LongInt;
begin
  Result := False;
  if FStates.Find(Id).WriteTime > 0 then
    Exit;
  FileName := SystemListFile(Id);
  if FileName = '' then
    Exit;
  Age := FileAge(FileName);
  if Age < 0 then
    Exit;
  Days := 4;
  Index := FCatalogue.IndexOf(Id);
  if (Index >= 0) and (FCatalogue.Entry(Index).UpdateDays > 0) then
    Days := FCatalogue.Entry(Index).UpdateDays;
  Result := Now - FileDateToDateTime(Age) < Days;
end;

function TBlockerLists.Updating: Boolean;
begin
  Result := (FDownloading <> '') or (FQueue.Count > 0) or FCompiling;
end;

procedure TBlockerLists.DownloadNext;
var
  Job: TBlockerJob;
  Index: Integer;
begin
  if (FDownloading <> '') or (FQueue.Count = 0) or (FWorker = nil) then
    Exit;
  FDownloading := FQueue[0];
  FQueue.Delete(0);
  Index := FCatalogue.IndexOf(FDownloading);
  if Index < 0 then
  begin
    FDownloading := '';
    DownloadNext;
    Exit;
  end;
  Job := TBlockerJob.Create;
  Job.Kind := JobDownload;
  Job.ListId := FDownloading;
  Job.Url := FCatalogue.Entry(Index).Url;
  FStatus := 'Updating ' + FCatalogue.Entry(Index).Title + '...';
  FWorker.Add(Job);
end;

procedure TBlockerLists.ReceiveMessage(var Message: TPostedMessage);
begin
  if Message.Code = MessageBlockerJobDone then
  begin
    JobDone(TBlockerJob(Message.Parameter1));
    Exit;
  end;
  inherited ReceiveMessage(Message);
end;

procedure TBlockerLists.JobDone(Job: TBlockerJob);
var
  State: TListState;
begin
  try
    case Job.Kind of
      JobDownload:
        begin
          FDownloading := '';
          State := FStates.Find(Job.ListId);
          if Job.Succeeded then
          begin
            WriteTextFile(ListCacheFile(Job.ListId), Job.Content);
            NoteDownloaded(State, Job.Content, UnixNow);
            FDownloadedAny := True;
            FreeAndNil(FOrigins);
          end
          else
            State.LastError := Job.Error;
          FStates.Store(State);
          SaveLists;
          if FQueue.Count > 0 then
          begin
            { On its own the browser is gentle with the servers. }
            if FAutomatic then
            begin
              FStatus := 'Lists are being updated (one every two minutes).';
              ScheduleUpdates(AutoUpdateFetchDelaySeconds);
            end
            else
              DownloadNext;
          end
          else
          begin
            FStatus := '';
            if FDownloadedAny then
            begin
              FDownloadedAny := False;
              EnsureImage;
            end;
            if FAutoUpdate then
              ScheduleUpdates(AutoUpdatePeriodSeconds);
          end;
          Changed;
        end;
      JobCompile:
        begin
          FCompiling := False;
          if Job.Succeeded then
          begin
            UseImage(Job.FileName, Job.Signature);
            FStatus := '';
          end
          else
            FStatus := 'The filters could not be compiled: ' + Job.Error;
          if FCompileAgain then
          begin
            FCompileAgain := False;
            EnsureImage;
          end;
          Changed;
        end;
    end;
  finally
    Job.Free;
  end;
end;

{ The lists to compile: each list that is on, from its download, else
  the system's copy. }
procedure TBlockerLists.CollectSources(out Sources: TUserListSources; out Files: TStringArray);
var
  Index, Count: Integer;
  Id, FileName: string;
  WriteTime: Int64;
begin
  Sources := nil;
  Files := nil;
  Count := 0;
  for Index := 0 to FCatalogue.Count - 1 do
  begin
    Id := FCatalogue.Entry(Index).Id;
    if not FStates.IsEnabled(Id) then
      Continue;
    FileName := ListCacheFile(Id);
    WriteTime := FStates.Find(Id).WriteTime;
    if not FileExists(FileName) then
    begin
      FileName := SystemListFile(Id);
      WriteTime := 0;
    end;
    if FileName = '' then
      Continue;
    SetLength(Sources, Count + 1);
    SetLength(Files, Count + 1);
    Sources[Count].Id := Id;
    Sources[Count].WriteTime := WriteTime;
    Files[Count] := FileName;
    Inc(Count);
  end;
end;

{ The system's image serves while the lists are exactly the bundled
  default ones, as the system has them, and there are no own filters. }
function TBlockerLists.NeedsUserImage(const Sources: TUserListSources): Boolean;
var
  Index, Found: Integer;
  Entry: TFilterListEntry;
begin
  if Trim(FMyFilters) <> '' then
    Exit(True);
  for Index := 0 to High(Sources) do
    if Sources[Index].WriteTime <> 0 then
      Exit(True);
  Found := 0;
  for Index := 0 to FCatalogue.Count - 1 do
  begin
    Entry := FCatalogue.Entry(Index);
    if FStates.IsEnabled(Entry.Id) <> (Entry.OnByDefault and (SystemListFile(Entry.Id) <> '')) then
    begin
      { A default list the system cannot carry (Peter Lowe's) that is on
        but not downloaded yet changes nothing. }
      if FStates.IsEnabled(Entry.Id) and (SystemListFile(Entry.Id) = '') and
         not FileExists(ListCacheFile(Entry.Id)) then
        Continue;
      Exit(True);
    end;
    if FStates.IsEnabled(Entry.Id) then
      Inc(Found);
  end;
  Result := Found = 0;
end;

procedure TBlockerLists.EnsureImage;
var
  Sources: TUserListSources;
  Files: TStringArray;
  Signature: string;
  Saved: TStringArray;
begin
  CollectSources(Sources, Files);
  if not NeedsUserImage(Sources) then
  begin
    if FImageFile <> '' then
      UseImage('', '');
    Exit;
  end;
  Signature := UserImageSignature(Sources, FMyFilters, FTrustMyFilters);
  { The image of the last session serves while nothing changed. }
  Saved := ReadBlockerFile(SignatureFileName).Split([#10]);
  if (Length(Saved) >= 2) and (Saved[0] = Signature) and (Saved[1] <> '') and FileExists(Saved[1]) then
  begin
    if FImageFile <> Saved[1] then
      UseImage(Saved[1], Signature);
    Exit;
  end;
  if FCompiling then
  begin
    FCompileAgain := True;
    Exit;
  end;
  CompileImage;
end;

procedure TBlockerLists.CompileImage;
var
  Job: TBlockerJob;
  Files: TStringArray;
begin
  if FWorker = nil then
    Exit;
  Job := TBlockerJob.Create;
  Job.Kind := JobCompile;
  CollectSources(Job.Sources, Files);
  Job.SourceFiles := Files;
  Job.MyFilters := FMyFilters;
  Job.TrustMyFilters := FTrustMyFilters;
  Job.Signature := UserImageSignature(Job.Sources, FMyFilters, FTrustMyFilters);
  Inc(FImageNumber);
  Job.FileName := BlockerFolder + 'user-filters-' + IntToStr(UnixNow) + '-' + IntToStr(FImageNumber) + '.image';
  FCompiling := True;
  FStatus := 'Compiling the filters...';
  FWorker.Add(Job);
end;

{ A new image: a new file each time (content processes keep the old one
  mapped), the one before kept until the next, older ones removed. }
procedure TBlockerLists.UseImage(const FileName, Signature: string);
var
  Search: TSearchRec;
  Folder, Previous: string;
begin
  Previous := FImageFile;
  FImageFile := FileName;
  WriteBlockerFile(SignatureFileName, Signature + #10 + FileName + #10);
  if FileName = '' then
    ContentProcesses.BroadcastFilterImage(SystemFiltersFolder + 'default-filters.image')
  else
    ContentProcesses.BroadcastFilterImage(FileName);
  if FileName = '' then
    UseFilterImageFile(SystemFiltersFolder + 'default-filters.image')
  else
    UseFilterImageFile(FileName);
  Folder := BlockerFolder;
  if FindFirst(Folder + 'user-filters-*.image', faAnyFile, Search) = 0 then
  begin
    repeat
      if (Folder + Search.Name <> FileName) and (Folder + Search.Name <> Previous) then
        DeleteFile(Folder + Search.Name);
    until FindNext(Search) <> 0;
    FindClose(Search);
  end;
end;

procedure TBlockerLists.SaveLists;
var
  Index: Integer;
  Customs: string;
begin
  WriteBlockerFile(StatesFileName, FStates.ToText);
  Customs := '';
  for Index := 0 to FCatalogue.Count - 1 do
    if FCatalogue.Entry(Index).Custom then
      Customs := Customs + FCatalogue.Entry(Index).Url + #10;
  WriteBlockerFile(CustomListsFileName, Customs);
end;

function TBlockerLists.ListOfFilter(const Filter: string): string;
var
  Sources: TUserListSources;
  Files: TStringArray;
  Index: Integer;
begin
  if Filter = '' then
    Exit('');
  if FOrigins = nil then
  begin
    FOrigins := TFilterOriginIndex.Create;
    CollectSources(Sources, Files);
    for Index := 0 to High(Files) do
      FOrigins.AddList(Sources[Index].Id, ReadTextFile(Files[Index]));
    FOrigins.AddList(MyFiltersListName, FMyFilters);
  end;
  Result := FOrigins.ListOf(Filter);
end;

function TBlockerLists.ListTitle(const Id: string): string;
var
  Index: Integer;
begin
  if Id = MyFiltersListName then
    Exit('My filters');
  Index := FCatalogue.IndexOf(Id);
  if Index >= 0 then
    Result := FCatalogue.Entry(Index).Title
  else
    Result := Id;
end;

end.
