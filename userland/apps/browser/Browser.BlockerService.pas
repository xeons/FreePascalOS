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
  background page): My filters, the permanent and temporary dynamic
  rules and switches, the trusted sites and the settings, the filter
  lists through Browser.BlockerLists; and what each tab's page had
  blocked, and the logger's events.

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
  ContentBlocking.Events,
  ContentBlocking.DynamicRules,
  ContentBlocking.SiteSwitches,
  ContentBlocking.TrustedSites,
  ContentBlocking.Firewall,
  ContentBlocking.ListCatalogue,
  ContentBlocking.ListSchedule,
  Browser.BlockerStore,
  Browser.BlockerPages,
  Browser.BlockerLists;

type
  TBlockerChange = (ChangeCounts, ChangeLists, ChangeRules, ChangeSettings, ChangeEvents);
  TBlockerListener = procedure(Change: TBlockerChange) of object;

  TContentBlockingService = class
  private
    FLists: TBlockerLists;
    FPermanent: TRuleSet;
    FSession: TRuleSet;
    FTrusted: TTrustedSites;
    FMyFilters: string;
    FSettings: TBlockerSettings;
    FEnabled: Boolean;
    FPages: TBlockerPages;
    FListeners: array of TBlockerListener;
    FTotalSaved: Int64;
    { The request logger's events from every tab, oldest first. }
    FLog: TBlockingEvents;
    FLogCount: Integer;
    procedure AddToLog(constref Event: TBlockingEvent);
    procedure Notify(Change: TBlockerChange);
    procedure ListsChanged(Sender: TObject);
    { The lists' image for what My filters and the settings are now. }
    procedure EnsureImage;
    procedure LoadAll;
    procedure SavePermanentRules;
  public
    constructor Create;
    destructor Destroy; override;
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
    property Lists: TBlockerLists read FLists;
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

constructor TContentBlockingService.Create;
begin
  inherited Create;
  FLists := TBlockerLists.Create;
  FLists.OnChanged := @ListsChanged;
  FPermanent := TRuleSet.Create;
  FSession := TRuleSet.Create;
  FTrusted := TTrustedSites.Create;
  FPages := TBlockerPages.Create;
  FSettings := DefaultBlockerSettings;
  { Off until started (the blocker is turned off in the settings). }
  FEnabled := False;
end;

destructor TContentBlockingService.Destroy;
begin
  FLists.Free;
  FPages.Free;
  FTrusted.Free;
  FSession.Free;
  FPermanent.Free;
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
begin
  FLists.Load;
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

procedure TContentBlockingService.ListsChanged(Sender: TObject);
begin
  Notify(ChangeLists);
end;

procedure TContentBlockingService.EnsureImage;
begin
  FLists.UseSettings(FMyFilters, FSettings.TrustMyFilters, FSettings.AutoUpdate);
  FLists.EnsureImage;
end;


procedure TContentBlockingService.SavePermanentRules;
begin
  WriteBlockerFile(RulesFileName, FPermanent.ToText);
end;

procedure TContentBlockingService.Start(Enabled: Boolean);
begin
  FEnabled := Enabled;
  LoadAll;
  FLists.StartWorker;
  EnsureImage;
  { Content processes made without the blocker (it was turned on while
    the browser runs) get the image first, then the policy. }
  if FLists.ImageFile = '' then
    ContentProcesses.BroadcastFilterImage(SystemFiltersFolder + 'default-filters.image');
  ApplyPolicy;
  if FSettings.AutoUpdate then
    FLists.ScheduleUpdates(AutoUpdateDelayAfterLaunchSeconds);
end;

function TContentBlockingService.Started: Boolean;
begin
  Result := FLists.Started;
end;

procedure TContentBlockingService.Shutdown;
begin
  if FTotalSaved <> FSettings.TotalBlocked then
  begin
    SaveBlockerSettings(FSettings);
    FTotalSaved := FSettings.TotalBlocked;
  end;
  FLists.Stop;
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

















{ ---- My filters, My rules, trusted sites, settings ---- }

procedure TContentBlockingService.SetMyFilters(const Text: string);
begin
  if Text = FMyFilters then
    Exit;
  FMyFilters := Text;
  WriteBlockerFile(FiltersFileName, FMyFilters);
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
    EnsureImage
  else
    FLists.UseSettings(FMyFilters, FSettings.TrustMyFilters, FSettings.AutoUpdate);
  if FSettings.AutoUpdate and not FLists.UpdatesScheduled then
    FLists.ScheduleUpdates(AutoUpdatePeriodSeconds);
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
begin
  Backup := Default(TBlockerBackup);
  Backup.Settings := TStringArray.Create('show-badge: ' + BoolToStr(FSettings.ShowBadge, 'on', 'off'),
    'large-media-size: ' + IntToStr(FSettings.LargeMediaKilobytes),
    'trust-my-filters: ' + BoolToStr(FSettings.TrustMyFilters, 'on', 'off'),
    'auto-update: ' + BoolToStr(FSettings.AutoUpdate, 'on', 'off'));
  Backup.CustomLists := FLists.CustomListUrls;
  Backup.EnabledLists := FLists.EnabledListIds;
  Backup.MyFilters := FMyFilters;
  Backup.MyRules := FPermanent.ToText;
  Backup.TrustedSites := FTrusted.ToText;
  Result := EncodeBackup(Backup);
end;

function TContentBlockingService.ImportBackup(const Text: string): Boolean;
var
  Backup: TBlockerBackup;
  Value: TBlockerSettings;
begin
  Result := DecodeBackup(Text, Backup);
  if not Result then
    Exit;
  FLists.UseLists(Backup.CustomLists, Backup.EnabledLists);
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
  FLists.UpdateLists(False);
  EnsureImage;
  Notify(ChangeLists);
  Notify(ChangeRules);
end;

procedure TContentBlockingService.ResetAll;
var
  Total: Int64;
  Value: TBlockerSettings;
begin
  FLists.ResetLists;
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
  FLists.UpdateLists(False);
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



end.
