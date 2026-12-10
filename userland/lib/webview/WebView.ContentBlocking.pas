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
  Http.HeaderFields,
  Web.Fetch.Requests,
  Web.Fetch.BlockingHook,
  Web.Layout.Resources,
  ContentBlocking.RequestTypes,
  ContentBlocking.RequestDetails,
  ContentBlocking.Images,
  ContentBlocking.NetworkMatcher,
  ContentBlocking.CosmeticMatcher,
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
    { The same as PageHasException, with the lock held. }
    function HasExceptionLocked(const DocumentUrl: string; Kind: TRequestType): Boolean;
    function DocumentExceptedLocked(const DocumentUrl: string): Boolean;
    function JudgeUrlLocked(const Url, DocumentUrl: string; Kind: TRequestType; const Method: string;
      out FilterText: string): Boolean;
    { Where a request goes instead: a redirect resource for a blocked
      one, or the URL "$urlskip", "$uritransform" or "$removeparam"
      make of an allowed one; '' when it stays as it is. }
    function RedirectionLocked(const Url: string; Kind: TRequestType; Blocked: Boolean): string;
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
    { Whether a new window or tab for Url, opened by the page at
      OpenerUrl (window.open, a target=_blank link), is blocked:
      "$popup" filters on Url, "$popunder" filters on the opener. }
    function JudgePopup(const Url, OpenerUrl: string): Boolean;
    { The script running the page's scriptlets ('' for none). }
    function ScriptletCodeFor(constref Filters: TPageFilters): string;
    property Image: TFilterImage read FImage;
    property Enabled: Boolean read FEnabled write FEnabled;
    property BlockedCount: Int64 read FBlockedCount;
    property OnNotice: TBlockingNotice read FOnNotice write FOnNotice;
  end;

  { Element hiding: a document gets the generic hiding sheet (parsed
    once, shared by every document, unless the page excepts some of its
    selectors) and a sheet of its site's own hiding and ":style()"
    filters, both at user origin. A page with a "$generichide" exception
    gets no generic sheet, one with "$document" or "$elemhide" neither. }
  TCosmeticSheets = class(TCosmeticSheetProvider)
  private
    FGeneric: TCssStyleSheet;
  public
    destructor Destroy; override;
    procedure AddSheetsFor(Resources: TDocumentResources; const DocumentUrl: string); override;
    { Forgets the generic sheet (the image changed); documents that use
      it must be gone. }
    procedure Reset;
  end;

var
  ContentBlocker: TContentBlocker;
  CosmeticSheets: TCosmeticSheets;

{ Starts content blocking in this process with the image at FileName
  ('' : the user's when UserImageFile names one that is there, else the
  system's). Without any image it does nothing. }
procedure StartContentBlocking(const UserImageFile: string = '');
procedure StopContentBlocking;

{ The request type uBO gives a fetch request. }
function RequestTypeOfFetch(Request: TFetchRequest; IsWebSocket: Boolean): TRequestType;

implementation

uses
  Url.Records,
  Http.PublicSuffixes,
  Css.Parser,
  ContentBlocking.Hostnames,
  ContentBlocking.Modifiers,
  ContentBlocking.Scriptlets,
  WebView.ProceduralHiding,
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
end;

destructor TContentBlocker.Destroy;
begin
  FCatalog.Free;
  FMatcher.Free;
  FImage.Free;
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

function TContentBlocker.PageFiltersFor(const DocumentUrl: string; out Filters: TPageFilters;
  out NoSpecific: Boolean): Boolean;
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
    if (FImage = nil) or DocumentExceptedLocked(DocumentUrl) then
      Exit;
    NoSpecific := HasExceptionLocked(DocumentUrl, RequestSpecificHide);
    FiltersForPage(FImage, HostnameFromUrl(DocumentUrl), Filters);
    Result := True;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TContentBlocker.JudgePopup(const Url, OpenerUrl: string): Boolean;
var
  FilterText: string;
begin
  Result := False;
  FilterText := '';
  if not FEnabled or (FMatcher = nil) then
    Exit;
  if (Copy(Url, 1, 7) <> 'http://') and (Copy(Url, 1, 8) <> 'https://') then
    Exit;
  EnterCriticalSection(FLock);
  try
    if (FMatcher = nil) or ((OpenerUrl <> '') and DocumentExceptedLocked(OpenerUrl)) then
      Exit;
    Result := JudgeUrlLocked(Url, OpenerUrl, RequestPopup, 'GET', FilterText);
    if not Result and (OpenerUrl <> '') then
      Result := JudgeUrlLocked(OpenerUrl, Url, RequestPopunder, 'GET', FilterText);
  finally
    LeaveCriticalSection(FLock);
  end;
  if Assigned(FOnNotice) then
    FOnNotice(Url, OpenerUrl, RequestPopup, Result, FilterText);
end;

function TContentBlocker.ScriptletCodeFor(constref Filters: TPageFilters): string;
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
    Result := AssembleScriptlets(FCatalog, Calls);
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
  if Result then
    Inc(FBlockedCount);
end;

function TContentBlocker.JudgeUrl(const Url, DocumentUrl: string; Kind: TRequestType; const Method: string;
  out FilterText: string): Boolean;
begin
  Result := False;
  FilterText := '';
  if not FEnabled or (FMatcher = nil) then
    Exit;
  EnterCriticalSection(FLock);
  try
    { A "$document" exception lets everything on its page through. }
    if (Kind <> RequestMainFrame) and (DocumentUrl <> '') and DocumentExceptedLocked(DocumentUrl) then
      Exit;
    Result := JudgeUrlLocked(Url, DocumentUrl, Kind, Method, FilterText);
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TContentBlocker.RedirectionLocked(const Url: string; Kind: TRequestType; Blocked: Boolean): string;
var
  Directive: TModifierDirective;
  Resource: Integer;
  Current, Changed: string;
begin
  Result := '';
  if Blocked then
  begin
    Resource := ChooseRedirect(FMatcher, FCatalog, FDetails, Directive);
    if Resource >= 0 then
      Result := FCatalog.DataUrl(Resource);
    { "$urlskip=...-blocked" leads a blocked document on all the same. }
    if (Result = '') and (Kind in [RequestMainFrame, RequestSubFrame]) and
      SkipUrl(FMatcher, FDetails, Url, True, Changed) then
      Result := Changed;
    Exit;
  end;
  Current := Url;
  if (Kind in [RequestMainFrame, RequestSubFrame]) and SkipUrl(FMatcher, FDetails, Current, False, Changed) then
    Exit(Changed);
  if TransformUrl(FMatcher, FDetails, Current, Changed) then
    Current := Changed;
  if (Pos('?', Current) > 0) and FilterQuery(FMatcher, FDetails, Current, Changed) then
    Current := Changed;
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
  Url, DocumentUrl, FilterText: string;
  Blocked: Boolean;
begin
  RedirectUrl := '';
  Result := VerdictAllow;
  if not FEnabled or (FMatcher = nil) then
    Exit;
  if not RequestParts(Request, IsWebSocket, Url, DocumentUrl, Kind) then
    Exit;
  FilterText := '';
  EnterCriticalSection(FLock);
  try
    if FMatcher = nil then
      Exit;
    { A "$document" exception lets everything on its page through. }
    if (Kind <> RequestMainFrame) and (DocumentUrl <> '') and DocumentExceptedLocked(DocumentUrl) then
      Exit;
    Blocked := JudgeUrlLocked(Url, DocumentUrl, Kind, Request.Method, FilterText);
    if Blocked then
      Result := VerdictBlock;
    if not IsWebSocket then
      RedirectUrl := RedirectionLocked(Url, Kind, Blocked);
    if RedirectUrl <> '' then
      Result := VerdictRedirect;
  finally
    LeaveCriticalSection(FLock);
  end;
  if Assigned(FOnNotice) then
    FOnNotice(Url, DocumentUrl, Kind, Result <> VerdictAllow, FilterText);
end;

function TContentBlocker.JudgeResponse(Request: TFetchRequest; Headers: THttpHeaders;
  out BodyFilter: TResponseBodyFilter): TRequestVerdict;
var
  Kind: TRequestType;
  Url, DocumentUrl, MimeType, Charset: string;
  Names, Values: array of string;
  Index: Integer;
  Filter: TBlockingBodyFilter;
  Replacements: TCosmeticStringList;
  Replacement: TRegexReplacement;
  Page: TPageFilters;
  IsDocument: Boolean;
begin
  BodyFilter := nil;
  Result := VerdictAllow;
  if not FEnabled or (FMatcher = nil) then
    Exit;
  if not RequestParts(Request, False, Url, DocumentUrl, Kind) then
    Exit;
  IsDocument := Kind in [RequestMainFrame, RequestSubFrame];
  SplitContentType(Headers.Value('content-type'), MimeType, Charset);
  Filter := nil;
  EnterCriticalSection(FLock);
  try
    if FMatcher = nil then
      Exit;
    if (DocumentUrl <> '') and DocumentExceptedLocked(DocumentUrl) then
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
        Exit(VerdictBlock);
      end;
    end;
    Filter := TBlockingBodyFilter.Create;
    if IsFilterableText(MimeType) then
    begin
      Replacements := ReplaceValues(FMatcher, FDetails);
      for Index := 0 to High(Replacements) do
        if ParseRegexReplacement(Replacements[Index], Replacement) then
          Filter.AddReplacement(Replacement);
    end;
    if IsDocument then
    begin
      AddPolicyHeader(Headers, 'Content-Security-Policy', PolicyValues(FMatcher, FDetails, ModifierCsp));
      AddPolicyHeader(Headers, 'Permissions-Policy', PolicyValues(FMatcher, FDetails, ModifierPermissions));
      FiltersForPage(FImage, HostnameFromUrl(Url), Page);
      RemoveFilteredHeaders(Headers, Page.ResponseHeaders);
      if (MimeType = 'text/html') or (MimeType = 'application/xhtml+xml') then
        for Index := 0 to High(Page.HtmlFilters) do
          Filter.AddHtmlSelector(Page.HtmlFilters[Index]);
    end;
  finally
    LeaveCriticalSection(FLock);
  end;
  if (Filter <> nil) and Filter.HasWork then
  begin
    Filter.Charset := Charset;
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
begin
  FGeneric.Free;
  inherited Destroy;
end;

procedure TCosmeticSheets.Reset;
begin
  FreeAndNil(FGeneric);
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
    Css := SpecificCss(Filters.Hide, Filters.Styles) + ProceduralHidingCss(Filters.Procedural);
    if Css <> '' then
      Resources.AddUserStyleSheet(ParseStyleSheet(Css, coUser));
  end;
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
