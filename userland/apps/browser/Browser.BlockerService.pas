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
  The browser's content blocker, as the user controls it (uBO's
  background page): the filter lists chosen and their updates, My
  filters, the permanent and temporary dynamic rules and switches, the
  trusted sites and the settings; and what each tab's page had blocked.

  Whatever changes reaches the pages at once: the policy (temporary
  rules, switches, trusted sites, settings) goes to every content
  process and to the browser's own blocker; a change of lists or My
  filters compiles a new user image on the worker thread, written to a
  new file in the profile and handed to the content processes, which
  use it for pages made from then on. Per-site switches are saved as
  they are toggled; dynamic rules are temporary until committed (uBO's
  padlock), saved with the permanent ones.
}
unit Browser.BlockerService;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Classes,
  Windowing.Messages,
  Controls.Timers,
  ContentBlocking.Events,
  ContentBlocking.DynamicRules,
  ContentBlocking.SiteSwitches,
  ContentBlocking.TrustedSites,
  ContentBlocking.Firewall,
  ContentBlocking.ListCatalogue,
  ContentBlocking.ListSchedule,
  ContentBlocking.UserImages,
  ContentBlocking.FilterOrigins,
  Browser.BlockerStore,
  Browser.BlockerPages,
  Browser.BlockerWorker;

const
  { Posted by the worker with a finished job. }
  MessageBlockerJobDone = $0F31;

type
  TBlockerChange = (ChangeCounts, ChangeLists, ChangeRules, ChangeSettings, ChangeEvents);
  TBlockerListener = procedure(Change: TBlockerChange) of object;

  TContentBlockingService = class(TMessageReceiver)
  private
    FCatalogue: TFilterListCatalogue;
    FStates: TListStates;
    FPermanent: TRuleSet;
    FSession: TRuleSet;
    FTrusted: TTrustedSites;
    FMyFilters: string;
    FSettings: TBlockerSettings;
    FEnabled: Boolean;
    FPages: TBlockerPages;
    FWorker: TBlockerWorker;
    FTimer: TTimer;
    FListeners: array of TBlockerListener;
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
    FTotalSaved: Int64;
    { The request logger's events from every tab, oldest first. }
    FLog: TBlockingEvents;
    FLogCount: Integer;
    procedure AddToLog(constref Event: TBlockingEvent);
    procedure Notify(Change: TBlockerChange);
    procedure TimerFired(Sender: TTimer);
    procedure JobDone(Job: TBlockerJob);
    procedure DownloadNext;
    procedure CompileImage;
    procedure UseImage(const FileName, Signature: string);
    procedure LoadAll;
    procedure SaveLists;
    procedure SavePermanentRules;
    procedure CollectSources(out Sources: TUserListSources; out Files: TStringArray);
    function NeedsUserImage(const Sources: TUserListSources): Boolean;
    procedure EnsureImage;
    procedure ScheduleUpdates(DelaySeconds: LongInt);
    function SystemCopyFresh(const Id: string): Boolean;
  public
    constructor Create;
    destructor Destroy; override;
    procedure ReceiveMessage(var Message: TPostedMessage); override;
    { Loads everything, gives the pages the policy and the image, and
      starts the update schedule. }
    procedure Start(Enabled: Boolean);
    procedure Shutdown;
    function Started: Boolean;
    procedure AddListener(Listener: TBlockerListener);
    procedure RemoveListener(Listener: TBlockerListener);
    { The policy to every page (after any change of rules or settings). }
    procedure ApplyPolicy;

    { The blocker on or off for every page (Browser/BlockContent). }
    procedure SetEnabled(Value: Boolean);
    property Enabled: Boolean read FEnabled;

    { Pages. }
    procedure PageStarted(View: TObject);
    procedure ViewGone(View: TObject);
    procedure TakeEvents(View: TObject; const Text: string);
    function PageStats(View: TObject): TBlockerPageStats;
    function TotalBlocked: Int64;

    { The pop-up: the big switch (trust), the per-site switches (saved
      at once), the dynamic filtering cells (temporary). }
    function SiteTrusted(const Url: string): Boolean;
    procedure SetSiteTrusted(const Url: string; Trust: Boolean);
    function IsSwitchOn(Switch: TSiteSwitch; const Hostname: string): Boolean;
    procedure SetSwitch(Switch: TSiteSwitch; const Hostname: string; Value: Boolean);
    function CellAction(const Source, Destination, TypeName: string): TDynamicAction;
    { What decides for the cell (its own or a broader rule). }
    function EvaluatedAction(const Source, Destination, TypeName: string): TDynamicAction;
    procedure SetCell(const Source, Destination, TypeName: string; Action: TDynamicAction);
    function SiteHasTemporaryRules(const Hostname: string; const Destinations: array of string): Boolean;
    procedure CommitSite(const Hostname: string; const Destinations: array of string);
    procedure RevertSite(const Hostname: string; const Destinations: array of string);

    { The dashboard. }
    property Catalogue: TFilterListCatalogue read FCatalogue;
    property States: TListStates read FStates;
    procedure SetListEnabled(const Id: string; Value: Boolean);
    function AddCustomList(const Url: string): Boolean;
    procedure RemoveCustomList(const Id: string);
    { Downloads the lists that are due (Force: every list that is on). }
    procedure UpdateLists(Force: Boolean);
    function Updating: Boolean;
    property Status: string read FStatus;
    property MyFilters: string read FMyFilters;
    procedure SetMyFilters(const Text: string);
    { A filter from the picker, added to My filters. }
    procedure AddMyFilter(const Filter: string);
    property PermanentRules: TRuleSet read FPermanent;
    property SessionRules: TRuleSet read FSession;
    procedure SetSessionRulesText(const Text: string);
    procedure CommitAllRules;
    procedure RevertAllRules;
    property TrustedSites: TTrustedSites read FTrusted;
    procedure SetTrustedText(const Text: string);
    property Settings: TBlockerSettings read FSettings;
    procedure SetSettings(constref Value: TBlockerSettings);
    { The per-site defaults: the switches of "*". }
    function DefaultSwitch(Switch: TSiteSwitch): Boolean;
    procedure SetDefaultSwitch(Switch: TSiteSwitch; Value: Boolean);
    function ExportBackup: string;
    function ImportBackup(const Text: string): Boolean;
    { Everything back to how a new profile has it. }
    procedure ResetAll;

    { The logger: the events of every tab (at most LogLimit), and which
      list a filter came from. }
    function LogCount: Integer;
    function LogEvent(Index: Integer): TBlockingEvent;
    procedure ClearLog;
    function ListOfFilter(const Filter: string): string;
    function ListTitle(const Id: string): string;
  end;

{ The browser's one service (made when first asked). }
function BlockerService: TContentBlockingService;
procedure FreeBlockerService;

implementation

uses
  ContentBlocking.Hostnames,
  ContentBlocking.Backups,
  WebView.ContentBlocking,
  WebView.ContentProcesses;

const
  LogLimit = 5000;
  RulesFileName = 'my-rules.txt';
  { uBO's hostnameSwitchesDefault in its Firefox build: no CSP reports. }
  DefaultRules = 'no-csp-reports: * true' + LineEnding;
  FiltersFileName = 'my-filters.txt';
  TrustedFileName = 'trusted-sites.txt';
  StatesFileName = 'lists.state';
  CustomListsFileName = 'custom-lists.txt';
  SignatureFileName = 'image.signature';

var
  Service: TContentBlockingService = nil;

function BlockerService: TContentBlockingService;
begin
  if Service = nil then
    Service := TContentBlockingService.Create;
  Result := Service;
end;

procedure FreeBlockerService;
begin
  if Service <> nil then
    Service.Shutdown;
  FreeAndNil(Service);
end;

function UnixNow: Int64;
begin
  Result := Trunc((Now - UnixDateDelta) * SecsPerDay);
end;

constructor TContentBlockingService.Create;
begin
  inherited Create;
  FCatalogue := TFilterListCatalogue.Create;
  FStates := TListStates.Create;
  FPermanent := TRuleSet.Create;
  FSession := TRuleSet.Create;
  FTrusted := TTrustedSites.Create;
  FPages := TBlockerPages.Create;
  FQueue := TStringList.Create;
  FSettings := DefaultBlockerSettings;
  { Off until started (the blocker is turned off in the settings). }
  FEnabled := False;
  FTimer := TTimer.Create(Self);
  FTimer.Enabled := False;
  FTimer.OnTimer := @TimerFired;
end;

destructor TContentBlockingService.Destroy;
begin
  FTimer.Free;
  FWorker.Free;
  FOrigins.Free;
  FQueue.Free;
  FPages.Free;
  FTrusted.Free;
  FSession.Free;
  FPermanent.Free;
  FStates.Free;
  FCatalogue.Free;
  inherited Destroy;
end;

procedure TContentBlockingService.AddListener(Listener: TBlockerListener);
begin
  SetLength(FListeners, Length(FListeners) + 1);
  FListeners[High(FListeners)] := Listener;
end;

procedure TContentBlockingService.RemoveListener(Listener: TBlockerListener);
var
  Index, Last: Integer;
begin
  for Index := High(FListeners) downto 0 do
    if (TMethod(FListeners[Index]).Code = TMethod(Listener).Code) and
       (TMethod(FListeners[Index]).Data = TMethod(Listener).Data) then
    begin
      for Last := Index to High(FListeners) - 1 do
        FListeners[Last] := FListeners[Last + 1];
      SetLength(FListeners, Length(FListeners) - 1);
    end;
end;

procedure TContentBlockingService.Notify(Change: TBlockerChange);
var
  Index: Integer;
  Listeners: array of TBlockerListener;
begin
  { A listener may go while told. }
  Listeners := Copy(FListeners);
  for Index := 0 to High(Listeners) do
    Listeners[Index](Change);
end;

procedure TContentBlockingService.LoadAll;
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
  if FileExists(BlockerFolder + RulesFileName) then
    FPermanent.SetText(ReadBlockerFile(RulesFileName))
  else
    FPermanent.SetText(DefaultRules);
  FSession.Assign(FPermanent);
  FTrusted.SetText(ReadBlockerFile(TrustedFileName));
  FMyFilters := ReadBlockerFile(FiltersFileName);
  FSettings := LoadBlockerSettings;
  FTotalSaved := FSettings.TotalBlocked;
end;

procedure TContentBlockingService.SaveLists;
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

procedure TContentBlockingService.SavePermanentRules;
begin
  WriteBlockerFile(RulesFileName, FPermanent.ToText);
end;

procedure TContentBlockingService.Start(Enabled: Boolean);
begin
  FEnabled := Enabled;
  LoadAll;
  FWorker := TBlockerWorker.Create(Self, MessageBlockerJobDone);
  ApplyPolicy;
  EnsureImage;
  if FSettings.AutoUpdate then
    ScheduleUpdates(AutoUpdateDelayAfterLaunchSeconds);
end;

function TContentBlockingService.Started: Boolean;
begin
  Result := FWorker <> nil;
end;

procedure TContentBlockingService.Shutdown;
begin
  FTimer.Enabled := False;
  if FTotalSaved <> FSettings.TotalBlocked then
  begin
    SaveBlockerSettings(FSettings);
    FTotalSaved := FSettings.TotalBlocked;
  end;
  if FWorker <> nil then
    FWorker.Stop;
end;

procedure TContentBlockingService.ApplyPolicy;
var
  Policy: TFirewallPolicy;
  Text: string;
begin
  Policy := TFirewallPolicy.Create;
  try
    Policy.RuleSet.Assign(FSession);
    Policy.Trusted.Assign(FTrusted);
    Policy.LargeMediaKilobytes := FSettings.LargeMediaKilobytes;
    Policy.Enabled := FEnabled;
    Text := Policy.Encode;
  finally
    Policy.Free;
  end;
  ContentProcesses.BroadcastBlockingPolicy(Text);
  if ContentBlocker <> nil then
    ContentBlocker.UsePolicyText(Text);
end;

procedure TContentBlockingService.SetEnabled(Value: Boolean);
begin
  if FEnabled = Value then
    Exit;
  FEnabled := Value;
  ApplyPolicy;
  Notify(ChangeSettings);
end;

{ ---- pages ---- }

procedure TContentBlockingService.PageStarted(View: TObject);
var
  Stats: TBlockerPageStats;
begin
  Stats := FPages.Find(View, False);
  if Stats <> nil then
  begin
    Stats.Reset;
    Notify(ChangeCounts);
  end;
end;

procedure TContentBlockingService.ViewGone(View: TObject);
begin
  FPages.Remove(View);
end;

procedure TContentBlockingService.TakeEvents(View: TObject; const Text: string);
var
  Events: TBlockingEvents;
  Stats: TBlockerPageStats;
  Index: Integer;
begin
  Events := DecodeEvents(Text);
  if Length(Events) = 0 then
    Exit;
  Stats := FPages.Find(View, True);
  for Index := 0 to High(Events) do
  begin
    Stats.Take(Events[Index]);
    AddToLog(Events[Index]);
    if (Events[Index].Kind = EventRequest) and (Events[Index].Outcome = OutcomeBlocked) then
      Inc(FSettings.TotalBlocked);
  end;
  Notify(ChangeCounts);
  Notify(ChangeEvents);
end;

function TContentBlockingService.PageStats(View: TObject): TBlockerPageStats;
begin
  Result := FPages.Find(View, True);
end;

function TContentBlockingService.TotalBlocked: Int64;
begin
  Result := FSettings.TotalBlocked;
end;

{ ---- the pop-up ---- }

function TContentBlockingService.SiteTrusted(const Url: string): Boolean;
begin
  Result := FTrusted.IsTrusted(Url);
end;

procedure TContentBlockingService.SetSiteTrusted(const Url: string; Trust: Boolean);
begin
  if FTrusted.Toggle(Url, False, Trust) = 0 then
    Exit;
  WriteBlockerFile(TrustedFileName, FTrusted.ToText);
  ApplyPolicy;
  Notify(ChangeRules);
end;

function TContentBlockingService.IsSwitchOn(Switch: TSiteSwitch; const Hostname: string): Boolean;
begin
  Result := FSession.Switches.IsOn(Switch, Hostname);
end;

procedure TContentBlockingService.SetSwitch(Switch: TSiteSwitch; const Hostname: string; Value: Boolean);
begin
  { As uBO does: a switch toggled in the pop-up is saved at once. }
  if not FSession.Switches.Toggle(Switch, Hostname, Value) then
    Exit;
  FPermanent.Switches.Toggle(Switch, Hostname, Value);
  SavePermanentRules;
  ApplyPolicy;
  Notify(ChangeRules);
end;

function TContentBlockingService.CellAction(const Source, Destination, TypeName: string): TDynamicAction;
begin
  Result := FSession.Rules.EvaluateCell(Source, Destination, TypeName);
end;

function TContentBlockingService.EvaluatedAction(const Source, Destination, TypeName: string): TDynamicAction;
var
  RequestType: string;
begin
  { A destination-wide type cell is evaluated as uBO's popup does: the
    type's own name; a hostname row with "*". }
  if Destination = '*' then
    RequestType := TypeName
  else
    RequestType := '*';
  if Destination = '*' then
    Result := FSession.Rules.EvaluateCell(Source, '*', TypeName)
  else
    Result := FSession.Rules.Evaluate(Source, Destination, RequestType);
  if (Result = DynamicNone) and (Destination = '*') and (Source <> '*') then
    Result := FSession.Rules.EvaluateCell('*', '*', TypeName);
end;

procedure TContentBlockingService.SetCell(const Source, Destination, TypeName: string; Action: TDynamicAction);
begin
  if not FSession.Rules.SetCell(Source, Destination, TypeName, Action) then
    Exit;
  ApplyPolicy;
  Notify(ChangeRules);
end;

function TContentBlockingService.SiteHasTemporaryRules(const Hostname: string;
  const Destinations: array of string): Boolean;
begin
  Result := not FSession.Rules.HasSameRulesFor(FPermanent.Rules, Hostname, Destinations);
end;

procedure TContentBlockingService.CommitSite(const Hostname: string; const Destinations: array of string);
begin
  FPermanent.Rules.CopyRulesFor(FSession.Rules, Hostname, Destinations);
  SavePermanentRules;
  Notify(ChangeRules);
end;

procedure TContentBlockingService.RevertSite(const Hostname: string; const Destinations: array of string);
begin
  if FSession.Rules.CopyRulesFor(FPermanent.Rules, Hostname, Destinations) then
    ApplyPolicy;
  Notify(ChangeRules);
end;

{ ---- lists ---- }

procedure TContentBlockingService.SetListEnabled(const Id: string; Value: Boolean);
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
  Notify(ChangeLists);
end;

function TContentBlockingService.AddCustomList(const Url: string): Boolean;
begin
  Result := FCatalogue.AddCustom(Url, '');
  if not Result then
    Exit;
  FStates.SetEnabled(Trim(Url), False);
  SetListEnabled(Trim(Url), True);
end;

procedure TContentBlockingService.RemoveCustomList(const Id: string);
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
  Notify(ChangeLists);
end;

procedure TContentBlockingService.ScheduleUpdates(DelaySeconds: LongInt);
begin
  FTimer.Enabled := False;
  FTimer.Interval := DelaySeconds * 1000;
  FTimer.Enabled := True;
end;

procedure TContentBlockingService.TimerFired(Sender: TTimer);
begin
  FTimer.Enabled := False;
  if FDownloading <> '' then
    Exit;
  if FQueue.Count > 0 then
    DownloadNext
  else
    UpdateLists(False);
  if FSettings.AutoUpdate and (FQueue.Count = 0) and (FDownloading = '') then
    ScheduleUpdates(AutoUpdatePeriodSeconds);
end;

procedure TContentBlockingService.UpdateLists(Force: Boolean);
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
  Notify(ChangeLists);
end;

{ A list never downloaded whose copy in the system is still fresh (the
  system was built from it lately) is not due yet. }
function TContentBlockingService.SystemCopyFresh(const Id: string): Boolean;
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

function TContentBlockingService.Updating: Boolean;
begin
  Result := (FDownloading <> '') or (FQueue.Count > 0) or FCompiling;
end;

procedure TContentBlockingService.DownloadNext;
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

procedure TContentBlockingService.ReceiveMessage(var Message: TPostedMessage);
begin
  if Message.Code = MessageBlockerJobDone then
  begin
    JobDone(TBlockerJob(Message.Parameter1));
    Exit;
  end;
  inherited ReceiveMessage(Message);
end;

procedure TContentBlockingService.JobDone(Job: TBlockerJob);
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
            if FSettings.AutoUpdate then
              ScheduleUpdates(AutoUpdatePeriodSeconds);
          end;
          Notify(ChangeLists);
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
          Notify(ChangeLists);
        end;
    end;
  finally
    Job.Free;
  end;
end;

{ The lists to compile: each list that is on, from its download, else
  the system's copy. }
procedure TContentBlockingService.CollectSources(out Sources: TUserListSources; out Files: TStringArray);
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
function TContentBlockingService.NeedsUserImage(const Sources: TUserListSources): Boolean;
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

procedure TContentBlockingService.EnsureImage;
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
  Signature := UserImageSignature(Sources, FMyFilters, FSettings.TrustMyFilters);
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

procedure TContentBlockingService.CompileImage;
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
  Job.TrustMyFilters := FSettings.TrustMyFilters;
  Job.Signature := UserImageSignature(Job.Sources, FMyFilters, FSettings.TrustMyFilters);
  Inc(FImageNumber);
  Job.FileName := BlockerFolder + 'user-filters-' + IntToStr(UnixNow) + '-' + IntToStr(FImageNumber) + '.image';
  FCompiling := True;
  FStatus := 'Compiling the filters...';
  FWorker.Add(Job);
end;

{ A new image: a new file each time (content processes keep the old one
  mapped), the one before kept until the next, older ones removed. }
procedure TContentBlockingService.UseImage(const FileName, Signature: string);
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

{ ---- My filters, My rules, trusted sites, settings ---- }

procedure TContentBlockingService.SetMyFilters(const Text: string);
begin
  if Text = FMyFilters then
    Exit;
  FMyFilters := Text;
  WriteBlockerFile(FiltersFileName, FMyFilters);
  FreeAndNil(FOrigins);
  EnsureImage;
  Notify(ChangeLists);
end;

procedure TContentBlockingService.AddMyFilter(const Filter: string);
var
  Text: string;
begin
  Text := FMyFilters;
  if (Text <> '') and (Text[Length(Text)] <> #10) then
    Text := Text + #10;
  SetMyFilters(Text + Filter + #10);
end;

procedure TContentBlockingService.SetSessionRulesText(const Text: string);
begin
  FSession.SetText(Text);
  ApplyPolicy;
  Notify(ChangeRules);
end;

procedure TContentBlockingService.CommitAllRules;
begin
  FPermanent.Assign(FSession);
  SavePermanentRules;
  Notify(ChangeRules);
end;

procedure TContentBlockingService.RevertAllRules;
begin
  FSession.Assign(FPermanent);
  ApplyPolicy;
  Notify(ChangeRules);
end;

procedure TContentBlockingService.SetTrustedText(const Text: string);
begin
  FTrusted.SetText(Text);
  WriteBlockerFile(TrustedFileName, FTrusted.ToText);
  ApplyPolicy;
  Notify(ChangeRules);
end;

procedure TContentBlockingService.SetSettings(constref Value: TBlockerSettings);
var
  Recompile: Boolean;
begin
  Recompile := Value.TrustMyFilters <> FSettings.TrustMyFilters;
  FSettings := Value;
  SaveBlockerSettings(FSettings);
  FTotalSaved := FSettings.TotalBlocked;
  ApplyPolicy;
  if Recompile then
    EnsureImage;
  if FSettings.AutoUpdate and not FTimer.Enabled then
    ScheduleUpdates(AutoUpdatePeriodSeconds);
  Notify(ChangeSettings);
end;

function TContentBlockingService.DefaultSwitch(Switch: TSiteSwitch): Boolean;
begin
  Result := FPermanent.Switches.State(Switch, '*') = SwitchOn;
end;

procedure TContentBlockingService.SetDefaultSwitch(Switch: TSiteSwitch; Value: Boolean);
var
  State: TSwitchState;
begin
  if Value then
    State := SwitchOn
  else
    State := SwitchUnset;
  FPermanent.Switches.SetState(Switch, '*', State);
  FSession.Switches.SetState(Switch, '*', State);
  SavePermanentRules;
  ApplyPolicy;
  Notify(ChangeRules);
end;

function TContentBlockingService.ExportBackup: string;
var
  Backup: TBlockerBackup;
  Index: Integer;
begin
  Backup := Default(TBlockerBackup);
  Backup.Settings := TStringArray.Create('show-badge: ' + BoolToStr(FSettings.ShowBadge, 'on', 'off'),
    'large-media-size: ' + IntToStr(FSettings.LargeMediaKilobytes),
    'trust-my-filters: ' + BoolToStr(FSettings.TrustMyFilters, 'on', 'off'),
    'auto-update: ' + BoolToStr(FSettings.AutoUpdate, 'on', 'off'));
  for Index := 0 to FCatalogue.Count - 1 do
  begin
    if FCatalogue.Entry(Index).Custom then
    begin
      SetLength(Backup.CustomLists, Length(Backup.CustomLists) + 1);
      Backup.CustomLists[High(Backup.CustomLists)] := FCatalogue.Entry(Index).Url;
    end;
    if FStates.IsEnabled(FCatalogue.Entry(Index).Id) then
    begin
      SetLength(Backup.EnabledLists, Length(Backup.EnabledLists) + 1);
      Backup.EnabledLists[High(Backup.EnabledLists)] := FCatalogue.Entry(Index).Id;
    end;
  end;
  Backup.MyFilters := FMyFilters;
  Backup.MyRules := FPermanent.ToText;
  Backup.TrustedSites := FTrusted.ToText;
  Result := EncodeBackup(Backup);
end;

function TContentBlockingService.ImportBackup(const Text: string): Boolean;
var
  Backup: TBlockerBackup;
  Index, Item: Integer;
  Value: TBlockerSettings;
  Enable: Boolean;
begin
  Result := DecodeBackup(Text, Backup);
  if not Result then
    Exit;
  for Index := 0 to High(Backup.CustomLists) do
    FCatalogue.AddCustom(Backup.CustomLists[Index], '');
  for Index := 0 to FCatalogue.Count - 1 do
  begin
    Enable := False;
    for Item := 0 to High(Backup.EnabledLists) do
      if Backup.EnabledLists[Item] = FCatalogue.Entry(Index).Id then
        Enable := True;
    FStates.SetEnabled(FCatalogue.Entry(Index).Id, Enable);
  end;
  SaveLists;
  Value := FSettings;
  Value.ShowBadge := SettingValue(Backup.Settings, 'show-badge', 'on') = 'on';
  Value.LargeMediaKilobytes := StrToIntDef(SettingValue(Backup.Settings, 'large-media-size', ''),
    DefaultLargeMediaKilobytes);
  Value.TrustMyFilters := SettingValue(Backup.Settings, 'trust-my-filters', 'off') = 'on';
  Value.AutoUpdate := SettingValue(Backup.Settings, 'auto-update', 'on') = 'on';
  FPermanent.SetText(Backup.MyRules);
  FSession.Assign(FPermanent);
  SavePermanentRules;
  FTrusted.SetText(Backup.TrustedSites);
  WriteBlockerFile(TrustedFileName, FTrusted.ToText);
  FMyFilters := Backup.MyFilters;
  WriteBlockerFile(FiltersFileName, FMyFilters);
  SetSettings(Value);
  UpdateLists(False);
  EnsureImage;
  Notify(ChangeLists);
  Notify(ChangeRules);
end;

procedure TContentBlockingService.ResetAll;
var
  Index: Integer;
  Total: Int64;
  Value: TBlockerSettings;
begin
  for Index := FCatalogue.Count - 1 downto 0 do
    if FCatalogue.Entry(Index).Custom then
      FCatalogue.RemoveCustom(FCatalogue.Entry(Index).Id);
  for Index := 0 to FCatalogue.Count - 1 do
    FStates.SetEnabled(FCatalogue.Entry(Index).Id, FCatalogue.Entry(Index).OnByDefault);
  SaveLists;
  FPermanent.SetText(DefaultRules);
  FSession.Assign(FPermanent);
  SavePermanentRules;
  FTrusted.SetText(DefaultTrustedSites);
  WriteBlockerFile(TrustedFileName, FTrusted.ToText);
  FMyFilters := '';
  WriteBlockerFile(FiltersFileName, '');
  Total := FSettings.TotalBlocked;
  Value := DefaultBlockerSettings;
  Value.TotalBlocked := Total;
  SetSettings(Value);
  UpdateLists(False);
  EnsureImage;
  Notify(ChangeLists);
  Notify(ChangeRules);
end;

{ ---- the logger ---- }

procedure TContentBlockingService.AddToLog(constref Event: TBlockingEvent);
begin
  if FLogCount = LogLimit then
  begin
    FLog := Copy(FLog, LogLimit div 4, FLogCount - LogLimit div 4);
    FLogCount := Length(FLog);
  end;
  if FLogCount = Length(FLog) then
    SetLength(FLog, FLogCount * 2 + 64);
  FLog[FLogCount] := Event;
  Inc(FLogCount);
end;

function TContentBlockingService.LogCount: Integer;
begin
  Result := FLogCount;
end;

function TContentBlockingService.LogEvent(Index: Integer): TBlockingEvent;
begin
  Result := FLog[Index];
end;

procedure TContentBlockingService.ClearLog;
begin
  FLog := nil;
  FLogCount := 0;
  Notify(ChangeEvents);
end;

function TContentBlockingService.ListOfFilter(const Filter: string): string;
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

function TContentBlockingService.ListTitle(const Id: string): string;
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
