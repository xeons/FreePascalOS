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
  The launcher's requests, through libhttp (HTTPS with the system's
  certificates, HTTP/2, connections kept for the next request to the
  same server). One TWebClient is used by one thread.

  A download goes to PATH.part, its SHA-1 worked out as it arrives, and
  becomes PATH only when the SHA-1 (and size) is what the version said:
  a file in the game folder is always whole and right.
}
unit McLauncher.Web;

{$mode objfpc}
{$H+}

interface

uses
  Http.Client;

type
  TWebAnswer = record
    { The HTTP status, 0 when there was no answer. }
    Status: Integer;
    Text: string;
    { Why there was no answer. }
    Problem: string;
  end;

  TWebClient = class
  private
    FClient: THttpClient;
    FCancel: THttpCancelToken;
    function Send(const Method, Url, Body, MediaType, Bearer: string): TWebAnswer;
  public
    constructor Create;
    destructor Destroy; override;
    function Get(const Url: string; const Bearer: string = ''): TWebAnswer;
    function PostForm(const Url, Body: string): TWebAnswer;
    function PostJson(const Url, Body: string): TWebAnswer;
    { Url into Path, checked against Sha1 and Size when given ('' and
      -1 when not); False and Problem when it could not be had. }
    function Download(const Url, Path, Sha1: string; Size: Int64; out Problem: string): Boolean;
    { Stops what is being fetched (from another thread). }
    procedure Cancel;
  end;

{ The SHA-1 of a file in hexadecimal ('' when it cannot be read). }
function FileSha1(const Path: string): string;

implementation

uses
  Classes,
  SysUtils,
  Crypto.Digests,
  Http.BodySinks,
  Http.Messages,
  Http.Observers,
  Http.RequestBodies,
  Http.Results,
  Http.SocketConnector;

const
  TimeoutMilliseconds = 30000;
  ReadBufferSize = 65536;

type
  { Writes what arrives to a stream, hashing it. }
  TDigestSink = class(THttpBodySink)
  private
    FStream: TStream;
    FDigest: TDigestContext;
  public
    constructor Create(Stream: TStream);
    function Write(Data: Pointer; Count: PtrUInt): Boolean; override;
    function Sha1: string;
  end;

constructor TDigestSink.Create(Stream: TStream);
begin
  inherited Create;
  FStream := Stream;
  BeginDigest(FDigest, DigestSha1);
end;

function TDigestSink.Write(Data: Pointer; Count: PtrUInt): Boolean;
begin
  FStream.WriteBuffer(Data^, Count);
  UpdateDigest(FDigest, Data, Count);
  Inc(FWritten, Count);
  Result := True;
end;

function TDigestSink.Sha1: string;
var
  Output: TDigestOutput;
begin
  FinishDigest(FDigest, Output);
  Result := LowerCase(HexText(@Output[0], DigestSize(DigestSha1)));
end;

function FileSha1(const Path: string): string;
var
  Input: TFileStream;
  Buffer: array of Byte;
  Count: LongInt;
  Context: TDigestContext;
  Output: TDigestOutput;
begin
  Result := '';
  Buffer := nil;
  SetLength(Buffer, ReadBufferSize);
  try
    Input := TFileStream.Create(Path, fmOpenRead or fmShareDenyNone);
  except
    Exit;
  end;
  try
    BeginDigest(Context, DigestSha1);
    repeat
      Count := Input.Read(Buffer[0], ReadBufferSize);
      if Count > 0 then
        UpdateDigest(Context, @Buffer[0], Count);
    until Count <= 0;
    FinishDigest(Context, Output);
    Result := LowerCase(HexText(@Output[0], DigestSize(DigestSha1)));
  finally
    Input.Free;
  end;
end;

constructor TWebClient.Create;
var
  Settings: THttpClientSettings;
begin
  inherited Create;
  Settings := DefaultClientSettings;
  Settings.AllowHttp3 := False;
  Settings.TimeoutMilliseconds := TimeoutMilliseconds;
  FClient := CreateSystemClient(Settings);
  FCancel := THttpCancelToken.Create;
end;

destructor TWebClient.Destroy;
begin
  FClient.Free;
  FCancel.Free;
  inherited Destroy;
end;

procedure TWebClient.Cancel;
begin
  FCancel.Cancel;
end;

function TWebClient.Send(const Method, Url, Body, MediaType, Bearer: string): TWebAnswer;
var
  Request: THttpRequest;
  Response: THttpResponse;
  Sink: THttpMemorySink;
  Outcome: THttpResult;
begin
  Result := Default(TWebAnswer);
  if not THttpRequest.FromText(Method, Url, Request) then
  begin
    Result.Problem := 'not a URL: ' + Url;
    Exit;
  end;
  Response := nil;
  Sink := THttpMemorySink.Create;
  try
    Request.Headers.SetValue('Accept', 'application/json');
    if Bearer <> '' then
      Request.Headers.SetValue('Authorization', 'Bearer ' + Bearer);
    if Method = 'POST' then
      Request.SetBody(THttpBytesBody.Create(Body, MediaType));
    Outcome := FClient.Fetch(Request, Sink, Response, nil, FCancel);
    if not HttpSucceeded(Outcome) or (Response = nil) then
      Result.Problem := Outcome.Text
    else
    begin
      Result.Status := Response.Status;
      Result.Text := Sink.Text;
    end;
  finally
    Response.Free;
    Sink.Free;
    Request.Free;
  end;
end;

function TWebClient.Get(const Url: string; const Bearer: string): TWebAnswer;
begin
  Result := Send('GET', Url, '', '', Bearer);
end;

function TWebClient.PostForm(const Url, Body: string): TWebAnswer;
begin
  Result := Send('POST', Url, Body, 'application/x-www-form-urlencoded', '');
end;

function TWebClient.PostJson(const Url, Body: string): TWebAnswer;
begin
  Result := Send('POST', Url, Body, 'application/json', '');
end;

function TWebClient.Download(const Url, Path, Sha1: string; Size: Int64; out Problem: string): Boolean;
var
  Request: THttpRequest;
  Response: THttpResponse;
  Output: TFileStream;
  Sink: TDigestSink;
  Outcome: THttpResult;
  PartPath: string;
  Got: string;
begin
  Result := False;
  Problem := '';
  if not THttpRequest.FromText('GET', Url, Request) then
  begin
    Problem := 'not a URL: ' + Url;
    Exit;
  end;
  ForceDirectories(ExtractFileDir(Path));
  PartPath := Path + '.part';
  Response := nil;
  Sink := nil;
  try
    Output := TFileStream.Create(PartPath, fmCreate);
  except
    on Error: Exception do
    begin
      Problem := PartPath + ': ' + Error.Message;
      Request.Free;
      Exit;
    end;
  end;
  try
    Sink := TDigestSink.Create(Output);
    Outcome := FClient.Fetch(Request, Sink, Response, nil, FCancel);
    if not HttpSucceeded(Outcome) or (Response = nil) then
      Problem := Outcome.Text
    else if Response.Status <> 200 then
      Problem := Format('the server answered %d', [Response.Status])
    else
    begin
      Got := Sink.Sha1;
      if (Size >= 0) and (Sink.Written <> Size) then
        Problem := Format('%d bytes came where %d were due', [Sink.Written, Size])
      else if (Sha1 <> '') and (Got <> LowerCase(Sha1)) then
        Problem := 'its SHA-1 is ' + Got + ', not ' + LowerCase(Sha1)
      else
        Result := True;
    end;
  finally
    Response.Free;
    Sink.Free;
    Output.Free;
    Request.Free;
  end;
  if Result then
  begin
    DeleteFile(Path);
    Result := RenameFile(PartPath, Path);
    if not Result then
      Problem := 'it could not be put in place';
  end;
  if not Result then
  begin
    DeleteFile(PartPath);
    Problem := Url + ': ' + Problem;
  end;
end;

end.
