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
  The content blocker's slow work, on a thread of its own: downloading a
  filter list through libhttp (the profile's network context, so the
  proxy and the HTTP cache apply), with the "!#include" files of its own
  host put in place as uBO does, and compiling the user's image. Each
  job's outcome is posted to the receiver given (its Data a TBlockerJob,
  the receiver's to free).
}
unit Browser.BlockerWorker;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Classes,
  Windowing.Messages,
  ContentBlocking.UserImages;

type
  TBlockerJobKind = (JobDownload, JobCompile);

  TBlockerJob = class
  public
    Kind: TBlockerJobKind;
    { A download: the list, its address, the file to write. }
    ListId: string;
    Url: string;
    FileName: string;
    { A compile: the lists (their files in Sources' Text until read), My
      filters, and where the image goes. }
    SourceFiles: array of string;
    Sources: TUserListSources;
    MyFilters: string;
    TrustMyFilters: Boolean;
    Signature: string;
    { The outcome. }
    Succeeded: Boolean;
    Error: string;
    Content: string;
    FilterCount: Integer;
    Milliseconds: Int64;
  end;

  TBlockerWorker = class(TThread)
  private
    FLock: TRTLCriticalSection;
    FWake: PRTLEvent;
    FJobs: TList;
    FReceiver: TMessageReceiver;
    FCode: LongWord;
    function NextJob: TBlockerJob;
    procedure Download(Job: TBlockerJob);
    procedure Compile(Job: TBlockerJob);
  protected
    procedure Execute; override;
  public
    constructor Create(Receiver: TMessageReceiver; Code: LongWord);
    destructor Destroy; override;
    { Takes Job. }
    procedure Add(Job: TBlockerJob);
    function Busy: Boolean;
    procedure Stop;
  end;

{ Puts the "!#include" files of the list's own host in their place
  (Fetch gives a file's text, '' when it cannot be had). }
type
  TFetchText = function(const Url: string; out Text: string; out Error: string): Boolean of object;

function ResolveIncludes(const Url, Text: string; Fetch: TFetchText; Depth: Integer = 0): string;

implementation

uses
  Url.Records,
  Url.Parser,
  Http.Client,
  Http.Results,
  WebView.Network;

const
  MaximumIncludeDepth = 3;

type
  TFetcher = class
  public
    function Fetch(const Url: string; out Text: string; out Error: string): Boolean;
  end;

function TFetcher.Fetch(const Url: string; out Text: string; out Error: string): Boolean;
var
  Status: Integer;
  Outcome: THttpResult;
begin
  Text := '';
  Error := '';
  try
    Outcome := SharedNetworkContext.Client.Get(Url, Text, Status);
  except
    on E: Exception do
    begin
      Error := E.Message;
      Exit(False);
    end;
  end;
  if not HttpSucceeded(Outcome) then
  begin
    Error := Outcome.Text;
    if Error = '' then
      Error := 'the download failed';
    Exit(False);
  end;
  if (Status < 200) or (Status > 299) then
  begin
    Error := 'HTTP ' + IntToStr(Status);
    Exit(False);
  end;
  Result := True;
end;

function HostOf(const Url: string): string;
var
  Parsed: TUrlRecord;
begin
  Result := '';
  if ParseUrl(Url, Parsed) then
    Result := SerializeHost(Parsed.Host);
end;

function ResolveIncludes(const Url, Text: string; Fetch: TFetchText; Depth: Integer): string;
var
  Lines: TStringList;
  Index: Integer;
  Line, Name, Included, IncludedText, Error: string;
  Base, Target: TUrlRecord;
begin
  if Pos('!#include ', Text) = 0 then
    Exit(Text);
  Result := '';
  Lines := TStringList.Create;
  try
    Lines.Text := Text;
    ParseUrl(Url, Base);
    for Index := 0 to Lines.Count - 1 do
    begin
      Line := Lines[Index];
      if Copy(Line, 1, 10) <> '!#include ' then
      begin
        Result := Result + Line + #10;
        Continue;
      end;
      Name := Trim(Copy(Line, 11, Length(Line)));
      { Only files of the list's own host, as uBO allows. }
      if (Depth >= MaximumIncludeDepth) or not ParseUrl(Name, Base, Target) or
         (SerializeHost(Target.Host) <> HostOf(Url)) then
        Continue;
      Included := SerializeUrl(Target);
      if Fetch(Included, IncludedText, Error) then
        Result := Result + ResolveIncludes(Included, IncludedText, Fetch, Depth + 1) + #10;
    end;
  finally
    Lines.Free;
  end;
end;

constructor TBlockerWorker.Create(Receiver: TMessageReceiver; Code: LongWord);
begin
  FReceiver := Receiver;
  FCode := Code;
  InitCriticalSection(FLock);
  FWake := RTLEventCreate;
  FJobs := TList.Create;
  FreeOnTerminate := False;
  inherited Create(False);
end;

destructor TBlockerWorker.Destroy;
var
  Index: Integer;
begin
  Stop;
  WaitFor;
  for Index := 0 to FJobs.Count - 1 do
    TBlockerJob(FJobs[Index]).Free;
  FJobs.Free;
  RTLEventDestroy(FWake);
  DoneCriticalSection(FLock);
  inherited Destroy;
end;

procedure TBlockerWorker.Stop;
begin
  Terminate;
  RTLEventSetEvent(FWake);
end;

procedure TBlockerWorker.Add(Job: TBlockerJob);
begin
  EnterCriticalSection(FLock);
  try
    FJobs.Add(Job);
  finally
    LeaveCriticalSection(FLock);
  end;
  RTLEventSetEvent(FWake);
end;

function TBlockerWorker.Busy: Boolean;
begin
  EnterCriticalSection(FLock);
  try
    Result := FJobs.Count > 0;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TBlockerWorker.NextJob: TBlockerJob;
begin
  Result := nil;
  EnterCriticalSection(FLock);
  try
    if FJobs.Count > 0 then
    begin
      Result := TBlockerJob(FJobs[0]);
      FJobs.Delete(0);
    end;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

procedure TBlockerWorker.Download(Job: TBlockerJob);
var
  Fetcher: TFetcher;
  Text: string;
begin
  Fetcher := TFetcher.Create;
  try
    Job.Succeeded := Fetcher.Fetch(Job.Url, Text, Job.Error);
    if Job.Succeeded then
    begin
      Text := ResolveIncludes(Job.Url, Text, @Fetcher.Fetch);
      { An empty answer or a web page is no list. }
      if (Trim(Text) = '') or (Pos('<html', LowerCase(Copy(Text, 1, 512))) > 0) then
      begin
        Job.Succeeded := False;
        Job.Error := 'not a filter list';
      end
      else
        Job.Content := Text;
    end;
  finally
    Fetcher.Free;
  end;
end;

function ReadWholeFile(const FileName: string): string;
var
  Stream: TFileStream;
begin
  Result := '';
  try
    Stream := TFileStream.Create(FileName, fmOpenRead or fmShareDenyNone);
    try
      SetLength(Result, Stream.Size);
      if Length(Result) > 0 then
        Stream.ReadBuffer(Result[1], Length(Result));
    finally
      Stream.Free;
    end;
  except
    on Exception do
      Result := '';
  end;
end;

procedure TBlockerWorker.Compile(Job: TBlockerJob);
var
  Index: Integer;
  Started: QWord;
  Compiled: TUserImageResult;
  Stream: TFileStream;
begin
  Started := GetTickCount64;
  for Index := 0 to High(Job.Sources) do
    if Index <= High(Job.SourceFiles) then
      Job.Sources[Index].Text := ReadWholeFile(Job.SourceFiles[Index]);
  try
    Compiled := CompileUserImage(Job.Sources, Job.MyFilters, Job.TrustMyFilters);
    { The texts are not needed past here. }
    for Index := 0 to High(Job.Sources) do
      Job.Sources[Index].Text := '';
    Stream := TFileStream.Create(Job.FileName, fmCreate);
    try
      if Length(Compiled.Bytes) > 0 then
        Stream.WriteBuffer(Compiled.Bytes[0], Length(Compiled.Bytes));
    finally
      Stream.Free;
    end;
    Job.FilterCount := Compiled.Statistics.NetworkFilters + Compiled.Statistics.CosmeticFilters;
    Job.Succeeded := True;
  except
    on Error: Exception do
    begin
      Job.Succeeded := False;
      Job.Error := Error.Message;
    end;
  end;
  Job.Milliseconds := GetTickCount64 - Started;
end;

procedure TBlockerWorker.Execute;
var
  Job: TBlockerJob;
begin
  while not Terminated do
  begin
    Job := NextJob;
    if Job = nil then
    begin
      RTLEventWaitFor(FWake, 1000);
      RTLEventResetEvent(FWake);
      Continue;
    end;
    case Job.Kind of
      JobDownload: Download(Job);
      JobCompile: Compile(Job);
    end;
    if Terminated or not PostMessage(FReceiver, FCode, PtrInt(Job)) then
      Job.Free;
  end;
end;

end.
