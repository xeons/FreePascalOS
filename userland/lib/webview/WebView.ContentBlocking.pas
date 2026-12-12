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
  Classes,
  Css.Stylesheets,
  Http.HeaderFields,
  Web.Fetch.Requests,
  Web.Fetch.BlockingHook,
  Web.Layout.Resources,
  ContentBlocking.RequestTypes,
  ContentBlocking.RequestDetails,
  ContentBlocking.Images,
  ContentBlocking.NetworkMatcher,
  ContentBlocking.SiteSwitches,
  ContentBlocking.Firewall,
  ContentBlocking.Events,
  ContentBlocking.CosmeticMatcher,
  ContentBlocking.Scriptlets,
  ContentBlocking.Resources;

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
    FCatalog: TResourceCatalog;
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
    { Until when (GetTickCount64) large media are let through, and the
      media let through then. }
    FLargeMediaAllowedUntil: QWord;
    FLargeMediaAllowed: array of string;
    procedure NoteTopPage(const Url: string);
    { The top-level page a request is made for (the dynamic rules'
      source). }
    function TabUrlLocked(Request: TFetchRequest; Kind: TRequestType; const DocumentUrl: string): string;
    function CspReportBlockedLocked(const Url, TabUrl, TabHostname: string; out Event: TBlockingEvent): Boolean;
    function TopPageOf(const Origin: string): string;
    function JudgeLocked(const Url, DocumentUrl, TabUrl, TabHostname: string; Kind: TRequestType;
      const Method: string; out Event: TBlockingEvent): Boolean;
    { The same as PageHasException, with the lock held. }
    function HasExceptionLocked(const DocumentUrl: string; Kind: TRequestType): Boolean;
    function DocumentExceptedLocked(const DocumentUrl: string): Boolean;
    function JudgeUrlLocked(const Url, DocumentUrl: string; Kind: TRequestType; const Method: string;
      out FilterText: string): Boolean;
    { Where a request goes instead: a redirect resource for a blocked
      one, or the URL "$urlskip", "$uritransform" or "$removeparam"
      make of an allowed one; '' when it stays as it is. }
    function RedirectionLocked(const Url: string; Kind: TRequestType; Blocked: Boolean;
      out FilterText: string): string;
    { Whether redirect and URL modifier filters apply after the verdict
      in Event: not on trusted or "$document" excepted pages, nor to what
      the policy blocked (uBO redirects only static blocks). Prepares
      FDetails for them. }
    function RedirectsApplyLocked(const Url, DocumentUrl: string; Kind: TRequestType; const Method: string;
      Blocked: Boolean; constref Event: TBlockingEvent): Boolean;
    { The page a request belongs to: itself for a document. }
    function RequestParts(Request: TFetchRequest; IsWebSocket: Boolean; out Url, DocumentUrl: string;
      out Kind: TRequestType): Boolean;
  public
    constructor Create;
    destructor Destroy; override;
    { Takes Image (nil: nothing is blocked). }
    procedure UseImage(Image: TFilterImage);
    function JudgeRequest(Request: TFetchRequest; IsWebSocket: Boolean; out RedirectUrl: string): TRequestVerdict;
      override;
    { "$header=", "$csp=", "$permissions=", "##^responseheader()", and
      the body filter for "$replace=" and HTML filters. }
    function JudgeResponse(Request: TFetchRequest; Headers: THttpHeaders; out BodyFilter: TResponseBodyFilter):
      TRequestVerdict; override;
    { Judges a request given by its parts (tests, popups). }
    function JudgeUrl(const Url, DocumentUrl: string; Kind: TRequestType; const Method: string;
      out FilterText: string): Boolean;
    { Whether an exception of Kind (RequestMainFrame for "$document",
      RequestGenericHide, RequestSpecificHide) applies to the page. }
    function PageHasException(const DocumentUrl: string; Kind: TRequestType): Boolean;
    { The extended filters of a page; False when none apply (blocking
      off, not http(s), a "$document" exception). NoSpecific: a
      "$specifichide" exception. }
    function PageFiltersFor(const DocumentUrl: string; out Filters: TPageFilters; out NoSpecific: Boolean): Boolean;
    { The same for a frame inside pages of AncestorHostnames (nearest
      first), which also bring their "ancestor>>##+js()" scriptlets. }
    function PageFiltersFor(const DocumentUrl: string; const AncestorHostnames: array of string;
      out Filters: TPageFilters; out NoSpecific: Boolean): Boolean;
    { Whether a new window or tab for Url, opened by the page at
      OpenerUrl (window.open, a target=_blank link), is blocked:
      "$popup" filters on Url, "$popunder" filters on the opener. }
    function JudgePopup(const Url, OpenerUrl: string): Boolean;
    { uBO's popunder test of an opener that went to OpenerUrl while its
      pop-up shows PopupUrl: a "$popunder" filter on the opener, or a
      "$popup" filter that names the opener's hostname (not a broad one,
      as uBO tells them). True: close the opener. }
    function JudgePopunder(const OpenerUrl, PopupUrl: string): Boolean;
    { The script running the page's scriptlets ('' for none). }
    function ScriptletCodeFor(constref Filters: TPageFilters; World: TScriptletWorld = ScriptletWorldMain): string;
    property Image: TFilterImage read FImage;
    property Enabled: Boolean read FEnabled write FEnabled;
    property BlockedCount: Int64 read FBlockedCount;
    property OnNotice: TBlockingNotice read FOnNotice write FOnNotice;
    { The user's policy, as the browser encodes it (TFirewallPolicy). }
    procedure UsePolicyText(const Text: string);
    { Reports an event to the sink (any thread). }
    procedure ReportEvent(constref Event: TBlockingEvent);
    { Reports a filter applied to the page (cosmetic, procedural,
      scriptlet). }
    procedure ReportApplied(Kind: TBlockingEventKind; const PageUrl, Filter: string);
    { The page is trusted (nothing is blocked on it). }
    function PageTrusted(const PageUrl: string): Boolean;
    { A per-site switch is on for the page (and it is not trusted). }
    function PageSwitchOn(const PageUrl: string; Switch: TSiteSwitch): Boolean;
    { A media or image response of ContentLength bytes (-1 unknown) on
      the page is refused by "no-large-media" (uBO's
      filterLargeMediaElement), for whoever sees response headers. }
    function LargeMediaBlocked(const PageUrl, Url: string; Kind: TRequestType; ContentLength: Int64): Boolean;
    { A placeholder was clicked: large media come through for a few
      seconds (and media then let through stay allowed). }
    procedure AllowLargeMediaBriefly;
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
    { The sites' own sheets by their text, shared by the documents and
      frames of a site (at most SharedSiteSheetLimit). }
    FSiteSheets: TStringList;
    function SiteSheet(const Css: string; out Shared: Boolean): TCssStyleSheet;
    procedure RetireSiteSheets;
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
  ContentBlocking.Modifiers,
  WebView.ProceduralHiding,
  WebView.BlockedElements,
  WebView.ContentBlocking.Responses;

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
    { uBO's csp_report, which its "ping" covers. }
    DestinationReport: Result := RequestPing;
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
  FCatalog.Free;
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
    FreeAndNil(FCatalog);
    FreeAndNil(FMatcher);
    FreeAndNil(FImage);
    FImage := Image;
    if FImage <> nil then
    begin
      FMatcher := TNetworkMatcher.Create(FImage);
      FCatalog := TResourceCatalog.Create(FImage);
    end;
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

procedure TContentBlocker.ReportApplied(Kind: TBlockingEventKind; const PageUrl, Filter: string);
begin
  if FEventSink <> nil then
    FEventSink.Report(AppliedFilterEvent(Kind, PageUrl, Filter));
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

function TContentBlocker.LargeMediaBlocked(const PageUrl, Url: string; Kind: TRequestType;
  ContentLength: Int64): Boolean;
var
  Event: TBlockingEvent;
  Limit: LongInt;
  Index: Integer;
begin
  Result := False;
  if not FEnabled or not ((Kind = RequestMedia) or (Kind = RequestImage)) then
    Exit;
  Event := NewEvent(Url, PageUrl, HostnameFromUrl(PageUrl), Kind);
  EnterCriticalSection(FLock);
  try
    if FPolicy.IsTrusted(PageUrl) or not FPolicy.SwitchOn(SwitchNoLargeMedia, Event.TabHostname) then
      Exit;
    { A placeholder was clicked just now: what comes lets through, and
      media stay allowed (seeking asks again). }
    if GetTickCount64 < FLargeMediaAllowedUntil then
    begin
      if Kind = RequestMedia then
      begin
        if Length(FLargeMediaAllowed) >= 64 then
          Delete(FLargeMediaAllowed, 0, 1);
        Insert(Url, FLargeMediaAllowed, Length(FLargeMediaAllowed));
      end;
      Exit;
    end;
    for Index := 0 to High(FLargeMediaAllowed) do
      if FLargeMediaAllowed[Index] = Url then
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

{ uBO's filterCSPReport: "no-csp-reports" for the report's own host. }
function TContentBlocker.CspReportBlockedLocked(const Url, TabUrl, TabHostname: string;
  out Event: TBlockingEvent): Boolean;
begin
  Event := NewEvent(Url, TabUrl, TabHostname, RequestPing);
  Result := not FPolicy.IsTrusted(TabUrl) and FPolicy.SwitchOn(SwitchNoCspReports, HostnameFromUrl(Url));
  if Result then
  begin
    Event.Source := SourceSiteSwitch;
    Event.Filter := FPolicy.RuleSet.Switches.LastRuleText;
    Event.Outcome := OutcomeBlocked;
  end;
end;

procedure TContentBlocker.AllowLargeMediaBriefly;
begin
  EnterCriticalSection(FLock);
  try
    { uBO's temporarilyAllowLargeMediaElement: five seconds. }
    FLargeMediaAllowedUntil := GetTickCount64 + 5000;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TContentBlocker.TabUrlLocked(Request: TFetchRequest; Kind: TRequestType; const DocumentUrl: string): string;
begin
  Result := DocumentUrl;
  if (Kind <> RequestMainFrame) and (Request.Client <> nil) and Request.Client.HasTopLevelOrigin and
     not Request.Client.TopLevelOrigin.Opaque then
    Result := TopPageOf(LowerCase(SerializeOrigin(Request.Client.TopLevelOrigin)));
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

function TContentBlocker.PageFiltersFor(const DocumentUrl: string; out Filters: TPageFilters;
  out NoSpecific: Boolean): Boolean;
begin
  Result := PageFiltersFor(DocumentUrl, [], Filters, NoSpecific);
end;

function TContentBlocker.PageFiltersFor(const DocumentUrl: string; const AncestorHostnames: array of string;
  out Filters: TPageFilters; out NoSpecific: Boolean): Boolean;
begin
  Filters := Default(TPageFilters);
  NoSpecific := False;
  Result := False;
  if not FEnabled or (FImage = nil) then
    Exit;
  if (Copy(DocumentUrl, 1, 7) <> 'http://') and (Copy(DocumentUrl, 1, 8) <> 'https://') then
    Exit;
  EnterCriticalSection(FLock);
  try
    if (FImage = nil) or DocumentExceptedLocked(DocumentUrl) or FPolicy.IsTrusted(DocumentUrl) then
      Exit;
    NoSpecific := HasExceptionLocked(DocumentUrl, RequestSpecificHide);
    FiltersForPage(FImage, HostnameFromUrl(DocumentUrl), AncestorHostnames, Filters);
    { "no-cosmetic-filtering" (uBO's getCosmeticFiltering) leaves the
      scriptlets and HTML filters. }
    if FPolicy.SwitchOn(SwitchNoCosmeticFiltering, HostnameFromUrl(DocumentUrl)) then
    begin
      Filters.Hide := nil;
      Filters.Styles := nil;
      Filters.Procedural := nil;
    end;
    Result := True;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TContentBlocker.JudgePopunder(const OpenerUrl, PopupUrl: string): Boolean;
var
  Event: TBlockingEvent;
  Hostname, FilterText: string;
begin
  Result := False;
  if not FEnabled then
    Exit;
  if (Copy(OpenerUrl, 1, 7) <> 'http://') and (Copy(OpenerUrl, 1, 8) <> 'https://') then
    Exit;
  Hostname := HostnameFromUrl(OpenerUrl);
  if Hostname = '' then
    Exit;
  Event := NewEvent(OpenerUrl, PopupUrl, HostnameFromUrl(PopupUrl), RequestPopunder);
  EnterCriticalSection(FLock);
  try
    if FPolicy.IsTrusted(OpenerUrl) or (FMatcher = nil) or DocumentExceptedLocked(OpenerUrl) then
      Exit;
    Result := JudgeUrlLocked(OpenerUrl, PopupUrl, RequestPopunder, 'GET', FilterText);
    if not Result then
    begin
      { The opener judged as the newly opened page: only a filter that
        touches its hostname counts. }
      if Copy(Hostname, 1, 4) = 'www.' then
        Delete(Hostname, 1, 4);
      Result := JudgeUrlLocked(OpenerUrl, PopupUrl, RequestPopup, 'GET', FilterText) and
        (Pos(Hostname, Copy(FilterText, 1, Pos('$', FilterText + '$') - 1)) > 0);
    end;
    if Result then
    begin
      Inc(FBlockedCount);
      Event.Source := SourceStaticFilter;
      Event.Filter := FilterText;
    end;
  finally
    LeaveCriticalSection(FLock);
  end;
  if Result then
  begin
    Event.Outcome := OutcomeBlocked;
    ReportEvent(Event);
  end;
  if Assigned(FOnNotice) then
    FOnNotice(OpenerUrl, PopupUrl, RequestPopunder, Result, Event.Filter);
end;

function TContentBlocker.JudgePopup(const Url, OpenerUrl: string): Boolean;
var
  Event: TBlockingEvent;
  Hostname, FilterText: string;
begin
  Result := False;
  if not FEnabled then
    Exit;
  if (Copy(Url, 1, 7) <> 'http://') and (Copy(Url, 1, 8) <> 'https://') then
    Exit;
  Hostname := HostnameFromUrl(OpenerUrl);
  Event := NewEvent(Url, OpenerUrl, Hostname, RequestPopup);
  EnterCriticalSection(FLock);
  try
    if (OpenerUrl <> '') and FPolicy.IsTrusted(OpenerUrl) then
      Exit;
    if FPolicy.SwitchOn(SwitchNoPopups, Hostname) then
    begin
      Event.Source := SourceSiteSwitch;
      Event.Filter := FPolicy.RuleSet.Switches.LastRuleText;
      Result := True;
    end
    else if (FMatcher <> nil) and ((OpenerUrl = '') or not DocumentExceptedLocked(OpenerUrl)) then
    begin
      Result := JudgeUrlLocked(Url, OpenerUrl, RequestPopup, 'GET', FilterText);
      if not Result and (OpenerUrl <> '') then
        Result := JudgeUrlLocked(OpenerUrl, Url, RequestPopunder, 'GET', FilterText);
      if FilterText <> '' then
      begin
        Event.Source := SourceStaticFilter;
        Event.Filter := FilterText;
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
  if Assigned(FOnNotice) then
    FOnNotice(Url, OpenerUrl, RequestPopup, Result, Event.Filter);
end;

function TContentBlocker.ScriptletCodeFor(constref Filters: TPageFilters; World: TScriptletWorld): string;
var
  Calls: TScriptletCalls;
  Index: Integer;
begin
  Result := '';
  if Length(Filters.Scriptlets) = 0 then
    Exit;
  SetLength(Calls, Length(Filters.Scriptlets));
  for Index := 0 to High(Calls) do
  begin
    Calls[Index].Body := Filters.Scriptlets[Index];
    Calls[Index].Trusted := (Index <= High(Filters.ScriptletsTrusted)) and Filters.ScriptletsTrusted[Index];
  end;
  EnterCriticalSection(FLock);
  try
    Result := AssembleScriptlets(FCatalog, Calls, World);
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TContentBlocker.JudgeUrlLocked(const Url, DocumentUrl: string; Kind: TRequestType; const Method: string;
  out FilterText: string): Boolean;
begin
  Result := False;
  FilterText := '';
  if FMatcher = nil then
    Exit;
  FDetails.Prepare(Url, DocumentUrl, Kind, Method);
  Result := FMatcher.MatchRequest(FDetails) = MatchBlock;
  if FMatcher.LastFound then
    FilterText := FMatcher.LastFilterText;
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

function TContentBlocker.RedirectsApplyLocked(const Url, DocumentUrl: string; Kind: TRequestType;
  const Method: string; Blocked: Boolean; constref Event: TBlockingEvent): Boolean;
begin
  if (FMatcher = nil) or (Event.Source = SourceTrustedSite) then
    Exit(False);
  if Blocked then
    Exit(Event.Source = SourceStaticFilter);
  if (Kind <> RequestMainFrame) and (DocumentUrl <> '') and DocumentExceptedLocked(DocumentUrl) then
    Exit(False);
  { An allow rule skipped the static filters: FDetails is another's. }
  if Event.Source <> SourceStaticFilter then
    FDetails.Prepare(Url, DocumentUrl, Kind, Method);
  Result := True;
end;

function TContentBlocker.RedirectionLocked(const Url: string; Kind: TRequestType; Blocked: Boolean;
  out FilterText: string): string;
var
  Directive: TModifierDirective;
  Resource: Integer;
  Current, Changed: string;
begin
  Result := '';
  FilterText := '';
  if Blocked then
  begin
    Resource := ChooseRedirect(FMatcher, FCatalog, FDetails, Directive);
    if Resource >= 0 then
    begin
      Result := FCatalog.DataUrl(Resource);
      FilterText := FImage.FilterText(Directive.Number);
    end;
    { "$urlskip=...-blocked" leads a blocked document on all the same. }
    if (Result = '') and (Kind in [RequestMainFrame, RequestSubFrame]) and
      SkipUrl(FMatcher, FDetails, Url, True, Changed) then
    begin
      Result := Changed;
      FilterText := '$urlskip';
    end;
    Exit;
  end;
  Current := Url;
  if (Kind in [RequestMainFrame, RequestSubFrame]) and SkipUrl(FMatcher, FDetails, Current, False, Changed) then
  begin
    FilterText := '$urlskip';
    Exit(Changed);
  end;
  if TransformUrl(FMatcher, FDetails, Current, Changed) then
  begin
    Current := Changed;
    FilterText := '$uritransform';
  end;
  if (Pos('?', Current) > 0) and FilterQuery(FMatcher, FDetails, Current, Changed) then
  begin
    Current := Changed;
    if FilterText <> '' then
      FilterText := FilterText + ' ';
    FilterText := FilterText + '$removeparam';
  end;
  if Current <> Url then
    Result := Current;
end;

function TContentBlocker.RequestParts(Request: TFetchRequest; IsWebSocket: Boolean; out Url, DocumentUrl: string;
  out Kind: TRequestType): Boolean;
var
  Scheme: string;
begin
  Url := '';
  DocumentUrl := '';
  Kind := RequestOther;
  Scheme := Request.CurrentUrl.Scheme;
  { Only what goes over the network is filtered. }
  if (Scheme <> 'http') and (Scheme <> 'https') and (Scheme <> 'ws') and (Scheme <> 'wss') then
    Exit(False);
  Kind := RequestTypeOfFetch(Request, IsWebSocket);
  Url := SerializeUrl(Request.CurrentUrl, True);
  if Kind = RequestMainFrame then
    DocumentUrl := Url
  else if (Request.Client <> nil) and Request.Client.HasCreationUrl then
    DocumentUrl := SerializeUrl(Request.Client.CreationUrl, True);
  Result := True;
end;

function TContentBlocker.JudgeRequest(Request: TFetchRequest; IsWebSocket: Boolean; out RedirectUrl: string): TRequestVerdict;
var
  Kind: TRequestType;
  Url, DocumentUrl, TabUrl, TabHostname, RedirectFilter: string;
  Event: TBlockingEvent;
  Blocked: Boolean;
begin
  RedirectUrl := '';
  Result := VerdictAllow;
  if not FEnabled then
    Exit;
  if not RequestParts(Request, IsWebSocket, Url, DocumentUrl, Kind) then
    Exit;
  EnterCriticalSection(FLock);
  try
    { The rules' source is the top-level page, not a frame's document. }
    TabUrl := TabUrlLocked(Request, Kind, DocumentUrl);
    TabHostname := HostnameFromUrl(TabUrl);
    if (Request.Destination = DestinationReport) and CspReportBlockedLocked(Url, TabUrl, TabHostname, Event) then
      Blocked := True
    else
      Blocked := JudgeLocked(Url, DocumentUrl, TabUrl, TabHostname, Kind, Request.Method, Event);
    if Blocked then
    begin
      Inc(FBlockedCount);
      Result := VerdictBlock;
    end;
    if not IsWebSocket and RedirectsApplyLocked(Url, DocumentUrl, Kind, Request.Method, Blocked, Event) then
      RedirectUrl := RedirectionLocked(Url, Kind, Blocked, RedirectFilter);
    if RedirectUrl <> '' then
    begin
      Result := VerdictRedirect;
      { A blocked request answered by a resource is redirected; an
        allowed one whose URL changed is modified. }
      if Blocked then
        Event.Outcome := OutcomeRedirected
      else
        Event.Outcome := OutcomeModified;
      if RedirectFilter <> '' then
        Event.Filter := RedirectFilter;
    end;
  finally
    LeaveCriticalSection(FLock);
  end;
  ReportEvent(Event);
  if Assigned(FOnNotice) then
    FOnNotice(Url, DocumentUrl, Kind, Result <> VerdictAllow, Event.Filter);
end;

function TContentBlocker.JudgeResponse(Request: TFetchRequest; Headers: THttpHeaders;
  out BodyFilter: TResponseBodyFilter): TRequestVerdict;
var
  Kind: TRequestType;
  Url, DocumentUrl, TabUrl, MimeType, Charset: string;
  Names, Values: array of string;
  Index: Integer;
  Filter: TBlockingBodyFilter;
  Replacements: TCosmeticStringList;
  Replacement: TRegexReplacement;
  Page: TPageFilters;
  IsDocument: Boolean;
  Policies: TCosmeticStringList;
  Applied: array of string;
  Event: TBlockingEvent;
begin
  BodyFilter := nil;
  Applied := nil;
  Event := Default(TBlockingEvent);
  Result := VerdictAllow;
  if not FEnabled then
    Exit;
  if not RequestParts(Request, False, Url, DocumentUrl, Kind) then
    Exit;
  { "no-large-media" (uBO's foilLargeMediaElement). }
  if Kind in [RequestImage, RequestMedia] then
  begin
    EnterCriticalSection(FLock);
    try
      TabUrl := TabUrlLocked(Request, Kind, DocumentUrl);
    finally
      LeaveCriticalSection(FLock);
    end;
    if LargeMediaBlocked(TabUrl, Url, Kind, StrToInt64Def(Trim(Headers.Value('content-length')), -1)) then
      Exit(VerdictLargeMedia);
  end;
  if FMatcher = nil then
    Exit;
  IsDocument := Kind in [RequestMainFrame, RequestSubFrame];
  SplitContentType(Headers.Value('content-type'), MimeType, Charset);
  Filter := nil;
  EnterCriticalSection(FLock);
  try
    if FMatcher = nil then
      Exit;
    if (DocumentUrl <> '') and (DocumentExceptedLocked(DocumentUrl) or FPolicy.IsTrusted(DocumentUrl)) then
      Exit;
    { A trusted tab's frames are left alone too (uBO: by the tab's URL). }
    TabUrl := TabUrlLocked(Request, Kind, DocumentUrl);
    if (TabUrl <> '') and FPolicy.IsTrusted(TabUrl) then
      Exit;
    FDetails.Prepare(Url, DocumentUrl, Kind, Request.Method);
    { "$header=": not for the page itself (uBO: filterOnHeaders). }
    if Kind <> RequestMainFrame then
    begin
      SetLength(Names, Headers.Count);
      SetLength(Values, Headers.Count);
      for Index := 0 to Headers.Count - 1 do
      begin
        Names[Index] := Headers[Index].Name;
        Values[Index] := Headers[Index].Value;
      end;
      if FMatcher.MatchHeaders(FDetails, Names, Values) = MatchBlock then
      begin
        Inc(FBlockedCount);
        Event := AppliedFilterEvent(EventRequest, DocumentUrl, FMatcher.LastFilterText, OutcomeBlocked);
        Event.Url := Url;
        Event.RequestType := Kind;
        Event.ThirdParty := FDetails.ThirdParty;
        Result := VerdictBlock;
        Exit;
      end;
    end;
    Filter := TBlockingBodyFilter.Create;
    if IsFilterableText(MimeType) then
    begin
      Replacements := ReplaceValues(FMatcher, FDetails);
      for Index := 0 to High(Replacements) do
        if ParseRegexReplacement(Replacements[Index], Replacement) then
        begin
          Filter.AddReplacement(Replacement);
          Insert('$replace=' + Replacements[Index], Applied, Length(Applied));
        end;
    end;
    if IsDocument then
    begin
      Policies := PolicyValues(FMatcher, FDetails, ModifierCsp);
      AddPolicyHeader(Headers, 'Content-Security-Policy', Policies);
      for Index := 0 to High(Policies) do
        Insert('$csp=' + Policies[Index], Applied, Length(Applied));
      Policies := PolicyValues(FMatcher, FDetails, ModifierPermissions);
      AddPolicyHeader(Headers, 'Permissions-Policy', Policies);
      for Index := 0 to High(Policies) do
        Insert('$permissions=' + Policies[Index], Applied, Length(Applied));
      FiltersForPage(FImage, HostnameFromUrl(Url), Page);
      if RemoveFilteredHeaders(Headers, Page.ResponseHeaders) then
        for Index := 0 to High(Page.ResponseHeaders) do
          Insert('##^responseheader(' + Page.ResponseHeaders[Index] + ')', Applied, Length(Applied));
      if (MimeType = 'text/html') or (MimeType = 'application/xhtml+xml') then
        for Index := 0 to High(Page.HtmlFilters) do
          Filter.AddHtmlSelector(Page.HtmlFilters[Index]);
    end;
  finally
    LeaveCriticalSection(FLock);
    if Event.Outcome = OutcomeBlocked then
      ReportEvent(Event);
  end;
  for Index := 0 to High(Applied) do
  begin
    Event := AppliedFilterEvent(EventResponseModifier, Url, Applied[Index], OutcomeModified);
    Event.RequestType := Kind;
    Event.DocumentUrl := DocumentUrl;
    ReportEvent(Event);
  end;
  if (Filter <> nil) and Filter.HasWork then
  begin
    Filter.Charset := Charset;
    Filter.PageUrl := Url;
    Filter.Sink := FEventSink;
    BodyFilter := Filter;
    { The body changes: its length, and (HTML filters) its encoding. }
    Headers.Remove('content-length');
    if Filter.HasHtmlSelectors then
      Headers.SetValue('content-type', MimeType + '; charset=utf-8');
  end
  else
    Filter.Free;
end;

destructor TCosmeticSheets.Destroy;
var
  Index: Integer;
begin
  RetireSiteSheets;
  FSiteSheets.Free;
  for Index := 0 to High(FRetired) do
    FRetired[Index].Free;
  FGeneric.Free;
  inherited Destroy;
end;

const
  SharedSiteSheetLimit = 64;

{ The parsed sheet for Css: one already made for another document of
  the site (Shared), else a new one, kept for the next while there is
  room (Shared), else the caller's. }
function TCosmeticSheets.SiteSheet(const Css: string; out Shared: Boolean): TCssStyleSheet;
var
  Index: Integer;
begin
  if FSiteSheets = nil then
  begin
    FSiteSheets := TStringList.Create;
    FSiteSheets.Sorted := True;
    FSiteSheets.CaseSensitive := True;
  end;
  if FSiteSheets.Find(Css, Index) then
  begin
    Shared := True;
    Exit(TCssStyleSheet(FSiteSheets.Objects[Index]));
  end;
  Result := ParseStyleSheet(Css, coUser);
  Shared := FSiteSheets.Count < SharedSiteSheetLimit;
  if Shared then
    FSiteSheets.AddObject(Css, Result);
end;

{ Documents may still hold them: kept until the process ends. }
procedure TCosmeticSheets.RetireSiteSheets;
var
  Index: Integer;
begin
  if FSiteSheets = nil then
    Exit;
  for Index := 0 to FSiteSheets.Count - 1 do
  begin
    SetLength(FRetired, Length(FRetired) + 1);
    FRetired[High(FRetired)] := TCssStyleSheet(FSiteSheets.Objects[Index]);
  end;
  FSiteSheets.Clear;
end;

procedure TCosmeticSheets.Reset;
begin
  FreeAndNil(FGeneric);
  RetireSiteSheets;
end;

procedure TCosmeticSheets.Forget;
begin
  if FGeneric <> nil then
  begin
    SetLength(FRetired, Length(FRetired) + 1);
    FRetired[High(FRetired)] := FGeneric;
    FGeneric := nil;
  end;
  RetireSiteSheets;
end;

procedure TCosmeticSheets.AddSheetsFor(Resources: TDocumentResources; const DocumentUrl: string);
var
  Blocker: TContentBlocker;
  Filters: TPageFilters;
  Hostname, Css: string;
  NoGeneric, NoSpecific, Shared: Boolean;
  Sheet: TCssStyleSheet;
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
  { Blocked images and frames collapse, held back media show a
    placeholder, on every page with sheets. }
  Css := BlockedElementsCss;
  if not NoSpecific then
    Css := Css + SpecificCss(Filters.Hide, Filters.Styles) + ProceduralHidingCss(Filters.Procedural);
  Sheet := SiteSheet(Css, Shared);
  Resources.AddUserStyleSheet(Sheet, Shared);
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
  StartBlockedElements;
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
  StartBlockedElements;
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
  StopBlockedElements;
  FreeAndNil(CosmeticSheets);
  FreeAndNil(ContentBlocker);
end;

end.
