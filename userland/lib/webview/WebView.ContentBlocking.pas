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
  Web.Fetch.Requests,
  Web.Fetch.BlockingHook,
  Web.Layout.Resources,
  ContentBlocking.RequestTypes,
  ContentBlocking.RequestDetails,
  ContentBlocking.Images,
  ContentBlocking.NetworkMatcher;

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
end;

destructor TContentBlocker.Destroy;
begin
  FMatcher.Free;
  FImage.Free;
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

function TContentBlocker.JudgeUrl(const Url, DocumentUrl: string; Kind: TRequestType; const Method: string;
  out FilterText: string): Boolean;
begin
  Result := False;
  FilterText := '';
  if not FEnabled or (FMatcher = nil) then
    Exit;
  EnterCriticalSection(FLock);
  try
    if FMatcher = nil then
      Exit;
    { A "$document" exception lets everything on its page through. }
    if (Kind <> RequestMainFrame) and (DocumentUrl <> '') and DocumentExceptedLocked(DocumentUrl) then
      Exit;
    FDetails.Prepare(Url, DocumentUrl, Kind, Method);
    Result := FMatcher.MatchRequest(FDetails) = MatchBlock;
    if FMatcher.LastFound then
      FilterText := FImage.Text(FImage.Filter(FMatcher.LastFilter)^.Raw);
    if Result then
      Inc(FBlockedCount);
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TContentBlocker.JudgeRequest(Request: TFetchRequest; IsWebSocket: Boolean; out RedirectUrl: string): TRequestVerdict;
var
  Kind: TRequestType;
  Url, DocumentUrl, FilterText: string;
  Scheme: string;
begin
  RedirectUrl := '';
  Result := VerdictAllow;
  if not FEnabled or (FMatcher = nil) then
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
  if JudgeUrl(Url, DocumentUrl, Kind, Request.Method, FilterText) then
    Result := VerdictBlock;
  if Assigned(FOnNotice) then
    FOnNotice(Url, DocumentUrl, Kind, Result = VerdictBlock, FilterText);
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
    Css := SpecificCss(Filters.Hide, Filters.Styles);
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
