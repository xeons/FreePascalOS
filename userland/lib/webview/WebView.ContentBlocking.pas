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
  The content blocker in a process that loads pages: a filter image
  (libcontentblocking) mapped read-only, judging every request main fetch
  and WebSocket handshakes make (Web.Fetch.BlockingHook).

  The image is the user's (compiled by the browser from the lists chosen
  in its settings and "My filters") when there is one, else the one the
  system comes with: the default lists, compiled at build time. A request
  is judged as uBO would: its type from its destination, the document it
  is made for (a frame's request is the frame's parent's; a top-level
  document's is itself), first or third party by site.

  Before the filters, the user's policy (ContentBlocking.Firewall: trusted
  sites, per-site switches, dynamic rules) judges the request, with the
  top-level page's hostname as the rules' source. Every decision is
  reported to the event sink (the content process sends them to the
  browser's counts and logger); whoever applies other filters (cosmetic,
  scriptlets, HTML, responses) reports through ReportEvent too.

  Matching takes a lock: fetchers of several threads (pages, workers)
  share the matcher, whose regex cache is not thread safe; a request
  costs a few microseconds.
}
unit WebView.ContentBlocking;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Css.Stylesheets,
  Web.Fetch.Requests,
  Web.Fetch.BlockingHook,
  Web.Layout.Resources,
  ContentBlocking.RequestTypes,
  ContentBlocking.RequestDetails,
  ContentBlocking.Images,
  ContentBlocking.NetworkMatcher,
  ContentBlocking.SiteSwitches,
  ContentBlocking.Firewall,
  ContentBlocking.Events;

const
  { Under /lib, which sandboxed content processes may still read. }
  SystemFilterImageFile = '/lib/contentblocking/default-filters.image';

type
  { What was decided about one request (for the browser's counts and
    its logger). }
  TBlockingNotice = procedure(const Url, DocumentUrl: string; Kind: TRequestType; Blocked: Boolean;
    const FilterText: string) of object;

  TContentBlocker = class(TContentBlockingHook)
  private
    FLock: TRTLCriticalSection;
    FImage: TFilterImage;
    FMatcher: TNetworkMatcher;
    FDetails: TRequestDetails;
    FEnabled: Boolean;
    FBlockedCount: Int64;
    FOnNotice: TBlockingNotice;
    { The last document asked about, and whether a "$document" exception
      lets everything on it through. }
    FLastDocument: string;
    FLastDocumentExcepted: Boolean;
    FPolicy: TFirewallPolicy;
    FEventSink: TBlockingEventSink;
    { The last top-level page of each origin ("https://host" to its URL):
      trusted site directives may name paths. }
    FTopPages: array of record
      Origin, Url: string;
    end;
    procedure NoteTopPage(const Url: string);
    function TopPageOf(const Origin: string): string;
    function JudgeLocked(const Url, DocumentUrl, TabUrl, TabHostname: string; Kind: TRequestType;
      const Method: string; out Event: TBlockingEvent): Boolean;
    { The same as PageHasException, with the lock held. }
    function HasExceptionLocked(const DocumentUrl: string; Kind: TRequestType): Boolean;
    function DocumentExceptedLocked(const DocumentUrl: string): Boolean;
  public
    constructor Create;
    destructor Destroy; override;
    { Takes Image (nil: nothing is blocked). }
    procedure UseImage(Image: TFilterImage);
    function JudgeRequest(Request: TFetchRequest; IsWebSocket: Boolean; out RedirectUrl: string): TRequestVerdict;
      override;
    { Judges a request given by its parts (tests, popups). }
    function JudgeUrl(const Url, DocumentUrl: string; Kind: TRequestType; const Method: string;
      out FilterText: string): Boolean;
    { Whether an exception of Kind (RequestMainFrame for "$document",
      RequestGenericHide, RequestSpecificHide) applies to the page. }
    function PageHasException(const DocumentUrl: string; Kind: TRequestType): Boolean;
    property Image: TFilterImage read FImage;
    property Enabled: Boolean read FEnabled write FEnabled;
    property BlockedCount: Int64 read FBlockedCount;
    property OnNotice: TBlockingNotice read FOnNotice write FOnNotice;
    { The user's policy, as the browser encodes it (TFirewallPolicy). }
    procedure UsePolicyText(const Text: string);
    { Reports an event to the sink (any thread). }
    procedure ReportEvent(constref Event: TBlockingEvent);
    { The page is trusted (nothing is blocked on it). }
    function PageTrusted(const PageUrl: string): Boolean;
    { A per-site switch is on for the page (and it is not trusted). }
    function PageSwitchOn(const PageUrl: string; Switch: TSiteSwitch): Boolean;
    { window.open of TargetUrl from OpenerUrl is refused: "no-popups" or
      a "$popup" filter (reported as an event). }
    function PopupBlocked(const OpenerUrl, TargetUrl: string): Boolean;
    { A media or image response of ContentLength bytes (-1 unknown) on
      the page is refused by "no-large-media" (uBO's
      filterLargeMediaElement), for whoever sees response headers. }
    function LargeMediaBlocked(const PageUrl, Url: string; Kind: TRequestType; ContentLength: Int64): Boolean;
    { Told of every decision and applied filter (thread safe; not
      owned). }
    property EventSink: TBlockingEventSink read FEventSink write FEventSink;
  end;

  { Element hiding: a document gets the generic hiding sheet (parsed
    once, shared by every document, unless the page excepts some of its
    selectors) and a sheet of its site's own hiding and ":style()"
    filters, both at user origin. A page with a "$generichide" exception
    gets no generic sheet, one with "$document" or "$elemhide" neither. }
  TCosmeticSheets = class(TCosmeticSheetProvider)
  private
    FGeneric: TCssStyleSheet;
    FRetired: array of TCssStyleSheet;
  public
    destructor Destroy; override;
    procedure AddSheetsFor(Resources: TDocumentResources; const DocumentUrl: string); override;
    { Forgets the generic sheet (the image changed); documents that use
      it must be gone. }
    procedure Reset;
    { Lets go of the generic sheet without freeing it: documents made
      before keep theirs (it is kept until the process ends). }
    procedure Forget;
  end;

var
  ContentBlocker: TContentBlocker;
  CosmeticSheets: TCosmeticSheets;

{ Starts content blocking in this process with the image at FileName
  ('' : the user's when UserImageFile names one that is there, else the
  system's). Without any image it does nothing. }
procedure StartContentBlocking(const UserImageFile: string = '');
procedure StopContentBlocking;
{ Swaps in the image of an open file (a content process is sent the
  user's image when it is recompiled); False when it does not map. }
function UseFilterImageHandle(Handle: Int64): Boolean;
function UseFilterImageFile(const FileName: string): Boolean;

{ The request type uBO gives a fetch request. }
function RequestTypeOfFetch(Request: TFetchRequest; IsWebSocket: Boolean): TRequestType;

implementation

uses
  DateUtils,
  Url.Records,
  Url.Origins,
  Http.PublicSuffixes,
  Css.Parser,
  ContentBlocking.Hostnames,
  ContentBlocking.CosmeticMatcher;

function RequestTypeOfFetch(Request: TFetchRequest; IsWebSocket: Boolean): TRequestType;
begin
  if IsWebSocket then
    Exit(RequestWebSocket);
  case Request.Destination of
    DestinationDocument: Result := RequestMainFrame;
    DestinationIframe, DestinationFrame: Result := RequestSubFrame;
    DestinationScript, DestinationWorker: Result := RequestScript;
    DestinationStyle: Result := RequestStylesheet;
    DestinationImage: Result := RequestImage;
    DestinationFont: Result := RequestFont;
    DestinationAudio, DestinationVideo: Result := RequestMedia;
    DestinationObject: Result := RequestObject;
    DestinationEmpty:
      if Request.InitiatorType = 'beacon' then
        Result := RequestPing
      else if (Request.InitiatorType = 'fetch') or (Request.InitiatorType = 'xmlhttprequest') then
        Result := RequestXhr
      else
        Result := RequestOther;
  else
    Result := RequestOther;
  end;
end;

constructor TContentBlocker.Create;
begin
  inherited Create;
  InitCriticalSection(FLock);
  FDetails := Default(TRequestDetails);
  FEnabled := True;
  FPolicy := TFirewallPolicy.Create;
end;

destructor TContentBlocker.Destroy;
begin
  FMatcher.Free;
  FImage.Free;
  FPolicy.Free;
  DoneCriticalSection(FLock);
  inherited Destroy;
end;

procedure TContentBlocker.UseImage(Image: TFilterImage);
begin
  EnterCriticalSection(FLock);
  try
    FreeAndNil(FMatcher);
    FreeAndNil(FImage);
    FImage := Image;
    if FImage <> nil then
      FMatcher := TNetworkMatcher.Create(FImage);
    FDetails := Default(TRequestDetails);
    FLastDocument := '';
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TContentBlocker.HasExceptionLocked(const DocumentUrl: string; Kind: TRequestType): Boolean;
var
  Details: TRequestDetails;
begin
  if FMatcher = nil then
    Exit(False);
  Details := Default(TRequestDetails);
  Details.Prepare(DocumentUrl, DocumentUrl, Kind, 'GET');
  Result := FMatcher.MatchesException(Details);
end;

function TContentBlocker.DocumentExceptedLocked(const DocumentUrl: string): Boolean;
begin
  if DocumentUrl <> FLastDocument then
  begin
    FLastDocumentExcepted := HasExceptionLocked(DocumentUrl, RequestMainFrame);
    FLastDocument := DocumentUrl;
  end;
  Result := FLastDocumentExcepted;
end;

function TContentBlocker.PageHasException(const DocumentUrl: string; Kind: TRequestType): Boolean;
begin
  EnterCriticalSection(FLock);
  try
    Result := HasExceptionLocked(DocumentUrl, Kind);
  finally
    LeaveCriticalSection(FLock);
  end;
end;

procedure TContentBlocker.NoteTopPage(const Url: string);
var
  Origin: string;
  Index, Slash: Integer;
begin
  Slash := Pos('://', Url);
  if Slash = 0 then
    Exit;
  Index := Slash + 3;
  while (Index <= Length(Url)) and not (Url[Index] in ['/', '?', '#']) do
    Inc(Index);
  Origin := LowerCase(Copy(Url, 1, Index - 1));
  for Index := 0 to High(FTopPages) do
    if FTopPages[Index].Origin = Origin then
    begin
      FTopPages[Index].Url := Url;
      Exit;
    end;
  { A content process holds a few pages of one site. }
  if Length(FTopPages) >= 16 then
    Delete(FTopPages, 0, 1);
  SetLength(FTopPages, Length(FTopPages) + 1);
  FTopPages[High(FTopPages)].Origin := Origin;
  FTopPages[High(FTopPages)].Url := Url;
end;

function TContentBlocker.TopPageOf(const Origin: string): string;
var
  Index: Integer;
begin
  for Index := 0 to High(FTopPages) do
    if FTopPages[Index].Origin = Origin then
      Exit(FTopPages[Index].Url);
  Result := Origin + '/';
end;

procedure TContentBlocker.UsePolicyText(const Text: string);
begin
  EnterCriticalSection(FLock);
  try
    FPolicy.Decode(Text);
  finally
    LeaveCriticalSection(FLock);
  end;
end;

procedure TContentBlocker.ReportEvent(constref Event: TBlockingEvent);
begin
  if FEventSink <> nil then
    FEventSink.Report(Event);
end;

function TContentBlocker.PageTrusted(const PageUrl: string): Boolean;
begin
  EnterCriticalSection(FLock);
  try
    Result := FPolicy.IsTrusted(PageUrl);
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TContentBlocker.PageSwitchOn(const PageUrl: string; Switch: TSiteSwitch): Boolean;
begin
  if not FEnabled then
    Exit(False);
  EnterCriticalSection(FLock);
  try
    Result := not FPolicy.IsTrusted(PageUrl) and FPolicy.SwitchOn(Switch, HostnameFromUrl(PageUrl));
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function NewEvent(const Url, DocumentUrl, TabHostname: string; Kind: TRequestType): TBlockingEvent;
begin
  Result := Default(TBlockingEvent);
  Result.Kind := EventRequest;
  Result.RequestType := Kind;
  Result.Url := Url;
  Result.DocumentUrl := DocumentUrl;
  Result.TabHostname := TabHostname;
  Result.Time := DateTimeToUnix(Now, False) * 1000;
end;

function TContentBlocker.PopupBlocked(const OpenerUrl, TargetUrl: string): Boolean;
var
  Event: TBlockingEvent;
  Hostname: string;
begin
  Result := False;
  if not FEnabled then
    Exit;
  Hostname := HostnameFromUrl(OpenerUrl);
  Event := NewEvent(TargetUrl, OpenerUrl, Hostname, RequestPopup);
  EnterCriticalSection(FLock);
  try
    if FPolicy.IsTrusted(OpenerUrl) then
      Exit;
    if FPolicy.SwitchOn(SwitchNoPopups, Hostname) then
    begin
      Event.Source := SourceSiteSwitch;
      Event.Filter := FPolicy.RuleSet.Switches.LastRuleText;
      Result := True;
    end
    else if (FMatcher <> nil) and not DocumentExceptedLocked(OpenerUrl) then
    begin
      FDetails.Prepare(TargetUrl, OpenerUrl, RequestPopup, 'GET');
      Result := FMatcher.MatchRequest(FDetails) = MatchBlock;
      if Result then
      begin
        Event.Source := SourceStaticFilter;
        Event.Filter := FImage.Text(FImage.Filter(FMatcher.LastFilter)^.Raw);
      end;
    end;
    if Result then
      Inc(FBlockedCount);
  finally
    LeaveCriticalSection(FLock);
  end;
  if Result then
  begin
    Event.Outcome := OutcomeBlocked;
    ReportEvent(Event);
  end;
end;

function TContentBlocker.LargeMediaBlocked(const PageUrl, Url: string; Kind: TRequestType;
  ContentLength: Int64): Boolean;
var
  Event: TBlockingEvent;
  Limit: LongInt;
begin
  Result := False;
  if not FEnabled or not ((Kind = RequestMedia) or (Kind = RequestImage)) then
    Exit;
  Event := NewEvent(Url, PageUrl, HostnameFromUrl(PageUrl), Kind);
  EnterCriticalSection(FLock);
  try
    if FPolicy.IsTrusted(PageUrl) or not FPolicy.SwitchOn(SwitchNoLargeMedia, Event.TabHostname) then
      Exit;
    Event.Filter := FPolicy.RuleSet.Switches.LastRuleText;
    Limit := FPolicy.LargeMediaKilobytes;
    if ContentLength < 0 then
      Result := Limit = 0
    else
      Result := (ContentLength shr 10) >= Limit;
    if Result then
      Inc(FBlockedCount);
  finally
    LeaveCriticalSection(FLock);
  end;
  if Result then
  begin
    Event.Outcome := OutcomeBlocked;
    Event.Source := SourceSiteSwitch;
    ReportEvent(Event);
  end;
end;

{ uBO's filterRequest: the policy first, then the static filters. }
function TContentBlocker.JudgeLocked(const Url, DocumentUrl, TabUrl, TabHostname: string; Kind: TRequestType;
  const Method: string; out Event: TBlockingEvent): Boolean;
var
  RuleText: string;
begin
  Result := False;
  Event := NewEvent(Url, DocumentUrl, TabHostname, Kind);
  if Kind = RequestMainFrame then
    NoteTopPage(Url);
  case FPolicy.Judge(TabUrl, TabHostname, HostnameFromUrl(Url), Kind, RuleText) of
    FirewallTrusted:
      begin
        Event.Source := SourceTrustedSite;
        Exit;
      end;
    FirewallBlock:
      begin
        if Pos(': ', RuleText) > 0 then
          Event.Source := SourceSiteSwitch
        else
          Event.Source := SourceDynamicRule;
        Event.Filter := RuleText;
        Event.Outcome := OutcomeBlocked;
        Exit(True);
      end;
    FirewallAllow:
      begin
        Event.Source := SourceDynamicRule;
        Event.Filter := RuleText;
        Exit;
      end;
  end;
  if FMatcher = nil then
    Exit;
  { A "$document" exception lets everything on its page through. }
  if (Kind <> RequestMainFrame) and (DocumentUrl <> '') and DocumentExceptedLocked(DocumentUrl) then
    Exit;
  FDetails.Prepare(Url, DocumentUrl, Kind, Method);
  Result := FMatcher.MatchRequest(FDetails) = MatchBlock;
  Event.ThirdParty := FDetails.ThirdParty;
  if FMatcher.LastFound then
  begin
    Event.Source := SourceStaticFilter;
    Event.Filter := FImage.Text(FImage.Filter(FMatcher.LastFilter)^.Raw);
  end;
  if Result then
    Event.Outcome := OutcomeBlocked;
end;

function TContentBlocker.JudgeUrl(const Url, DocumentUrl: string; Kind: TRequestType; const Method: string;
  out FilterText: string): Boolean;
var
  Event: TBlockingEvent;
begin
  Result := False;
  FilterText := '';
  if not FEnabled then
    Exit;
  EnterCriticalSection(FLock);
  try
    Result := JudgeLocked(Url, DocumentUrl, DocumentUrl, HostnameFromUrl(DocumentUrl), Kind, Method, Event);
    FilterText := Event.Filter;
    if Result then
      Inc(FBlockedCount);
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TContentBlocker.JudgeRequest(Request: TFetchRequest; IsWebSocket: Boolean; out RedirectUrl: string): TRequestVerdict;
var
  Kind: TRequestType;
  Url, DocumentUrl, TabUrl, TabHostname: string;
  Scheme: string;
  Event: TBlockingEvent;
  Blocked: Boolean;
begin
  RedirectUrl := '';
  Result := VerdictAllow;
  if not FEnabled then
    Exit;
  Scheme := Request.CurrentUrl.Scheme;
  { Only what goes over the network is filtered. }
  if (Scheme <> 'http') and (Scheme <> 'https') and (Scheme <> 'ws') and (Scheme <> 'wss') then
    Exit;
  Kind := RequestTypeOfFetch(Request, IsWebSocket);
  Url := SerializeUrl(Request.CurrentUrl, True);
  if Kind = RequestMainFrame then
    DocumentUrl := Url
  else if (Request.Client <> nil) and Request.Client.HasCreationUrl then
    DocumentUrl := SerializeUrl(Request.Client.CreationUrl, True)
  else
    DocumentUrl := '';
  TabUrl := DocumentUrl;
  EnterCriticalSection(FLock);
  try
    { The rules' source is the top-level page, not a frame's document. }
    if (Kind <> RequestMainFrame) and (Request.Client <> nil) and Request.Client.HasTopLevelOrigin and
       not Request.Client.TopLevelOrigin.Opaque then
      TabUrl := TopPageOf(LowerCase(SerializeOrigin(Request.Client.TopLevelOrigin)));
    TabHostname := HostnameFromUrl(TabUrl);
    Blocked := JudgeLocked(Url, DocumentUrl, TabUrl, TabHostname, Kind, Request.Method, Event);
    if Blocked then
      Inc(FBlockedCount);
  finally
    LeaveCriticalSection(FLock);
  end;
  if Blocked then
    Result := VerdictBlock;
  ReportEvent(Event);
  if Assigned(FOnNotice) then
    FOnNotice(Url, DocumentUrl, Kind, Blocked, Event.Filter);
end;

destructor TCosmeticSheets.Destroy;
var
  Index: Integer;
begin
  for Index := 0 to High(FRetired) do
    FRetired[Index].Free;
  FGeneric.Free;
  inherited Destroy;
end;

procedure TCosmeticSheets.Reset;
begin
  FreeAndNil(FGeneric);
end;

procedure TCosmeticSheets.Forget;
begin
  if FGeneric <> nil then
  begin
    SetLength(FRetired, Length(FRetired) + 1);
    FRetired[High(FRetired)] := FGeneric;
    FGeneric := nil;
  end;
end;

procedure TCosmeticSheets.AddSheetsFor(Resources: TDocumentResources; const DocumentUrl: string);
var
  Blocker: TContentBlocker;
  Filters: TPageFilters;
  Hostname, Css: string;
  NoGeneric, NoSpecific: Boolean;
begin
  Blocker := ContentBlocker;
  if (Blocker = nil) or not Blocker.Enabled or (Blocker.Image = nil) then
    Exit;
  if (Copy(DocumentUrl, 1, 7) <> 'http://') and (Copy(DocumentUrl, 1, 8) <> 'https://') then
    Exit;
  if Blocker.PageHasException(DocumentUrl, RequestMainFrame) then
    Exit;
  { A trusted page, or one with cosmetic filtering switched off. }
  if Blocker.PageTrusted(DocumentUrl) or Blocker.PageSwitchOn(DocumentUrl, SwitchNoCosmeticFiltering) then
    Exit;
  NoGeneric := Blocker.PageHasException(DocumentUrl, RequestGenericHide);
  NoSpecific := Blocker.PageHasException(DocumentUrl, RequestSpecificHide);
  Hostname := HostnameFromUrl(DocumentUrl);
  EnterCriticalSection(Blocker.FLock);
  try
    FiltersForPage(Blocker.Image, Hostname, Filters);
    if not NoGeneric then
    begin
      if Length(Filters.GenericExceptions) > 0 then
        Resources.AddUserStyleSheet(ParseStyleSheet(GenericHidingCss(Blocker.Image, Filters.GenericExceptions),
          coUser))
      else
      begin
        if FGeneric = nil then
          FGeneric := ParseStyleSheet(GenericHidingCss(Blocker.Image, nil), coUser);
        Resources.AddUserStyleSheet(FGeneric, True);
      end;
    end;
  finally
    LeaveCriticalSection(Blocker.FLock);
  end;
  if not NoSpecific then
  begin
    Css := SpecificCss(Filters.Hide, Filters.Styles);
    if Css <> '' then
      Resources.AddUserStyleSheet(ParseStyleSheet(Css, coUser));
  end;
end;

{ The image changes for pages made from now on: the shared generic sheet
  is parsed again (documents holding the old one keep it). }
procedure SwapImage(Image: TFilterImage);
begin
  if ContentBlocker = nil then
  begin
    ContentBlocker := TContentBlocker.Create;
    ContentBlockingHook := ContentBlocker;
  end;
  ContentBlocker.UseImage(Image);
  if CosmeticSheets = nil then
  begin
    CosmeticSheets := TCosmeticSheets.Create;
    CosmeticSheetProvider := CosmeticSheets;
  end
  else
    CosmeticSheets.Forget;
end;

function UseFilterImageHandle(Handle: Int64): Boolean;
var
  Image: TFilterImage;
begin
  Image := TFilterImage.FromHandle(Handle);
  Result := Image <> nil;
  if Result then
    SwapImage(Image);
end;

function UseFilterImageFile(const FileName: string): Boolean;
var
  Image: TFilterImage;
begin
  Result := False;
  if not FileExists(FileName) then
    Exit;
  Image := TFilterImage.FromFile(FileName);
  Result := Image <> nil;
  if Result then
    SwapImage(Image);
end;

procedure StartContentBlocking(const UserImageFile: string);
var
  Image: TFilterImage;
begin
  Image := nil;
  if (UserImageFile <> '') and FileExists(UserImageFile) then
    Image := TFilterImage.FromFile(UserImageFile);
  if (Image = nil) and FileExists(SystemFilterImageFile) then
    Image := TFilterImage.FromFile(SystemFilterImageFile);
  if Image = nil then
    Exit;
  { Loads the public suffixes now (a sandboxed process cannot later). }
  RegistrableDomainOf('example.com');
  if ContentBlocker = nil then
    ContentBlocker := TContentBlocker.Create;
  ContentBlocker.UseImage(Image);
  ContentBlockingHook := ContentBlocker;
  if CosmeticSheets = nil then
    CosmeticSheets := TCosmeticSheets.Create;
  CosmeticSheetProvider := CosmeticSheets;
end;

procedure StopContentBlocking;
begin
  if CosmeticSheetProvider = CosmeticSheets then
    CosmeticSheetProvider := nil;
  if ContentBlockingHook = ContentBlocker then
    ContentBlockingHook := nil;
  FreeAndNil(CosmeticSheets);
  FreeAndNil(ContentBlocker);
end;

end.
