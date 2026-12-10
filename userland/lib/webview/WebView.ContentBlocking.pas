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
  Web.Fetch.Requests,
  Web.Fetch.BlockingHook,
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
    property Enabled: Boolean read FEnabled write FEnabled;
    property BlockedCount: Int64 read FBlockedCount;
    property OnNotice: TBlockingNotice read FOnNotice write FOnNotice;
  end;

var
  ContentBlocker: TContentBlocker;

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
  Http.PublicSuffixes;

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
end;

procedure StopContentBlocking;
begin
  if ContentBlockingHook = ContentBlocker then
    ContentBlockingHook := nil;
  FreeAndNil(ContentBlocker);
end;

end.
