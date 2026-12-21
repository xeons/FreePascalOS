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

(*
  webbrowse's traffic capture (--capture PATTERN FILE): the requests
  whose URL contains PATTERN, with their request headers and bodies and
  the start of their response bodies, written to FILE as one JSON array
  when the run ends. Bodies are base64. The records have the shape
  scripts/capture-traffic.py writes for Firefox, so the same analysis
  reads both:

    [{"t": ms, "tr": ms, "method": ..., "url": ..., "status": ...,
      "headers": {...}, "body": base64, "response": base64,
      "responseLength": bytes}, ...]
*)
unit WebBrowse.TrafficCapture;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Classes,
  Web.Fetch.Jobs,
  Web.Fetch.Responses;

type
  TCaptureClock = function: Double of object;

  TCapturedRequest = class
  public
    Id: QWord;
    Started, Responded: Double;
    Method, Url, Headers, Body: string;
    Status: Integer;
    Response: string;
    ResponseLength: Int64;
  end;

  TTrafficCapture = class
  private
    FPattern, FFileName: string;
    FClock: TCaptureClock;
    FRecords: TList;
    function Find(Job: TFetchJob): TCapturedRequest;
  public
    constructor Create(const Pattern, FileName: string; Clock: TCaptureClock);
    destructor Destroy; override;
    procedure Started(Job: TFetchJob);
    procedure Responded(Job: TFetchJob; Response: TFetchResponse);
    procedure BodyArrived(Job: TFetchJob; Data: Pointer; Count: PtrUInt);
    procedure Save;
  end;

const
  { Enough of each response for its headers and status messages, not
    the media that follows them. }
  CapturedResponseLimit = 256 * 1024;

implementation

uses
  base64,
  Url.Records,
  Web.Fetch.Requests;

function JsonString(const Text: string): string;
var
  Index: Integer;
  Character: Char;
begin
  Result := '"';
  for Index := 1 to Length(Text) do
  begin
    Character := Text[Index];
    case Character of
      '"': Result := Result + '\"';
      '\': Result := Result + '\\';
      #0..#31, #127..#255: Result := Result + '\u' + IntToHex(Ord(Character), 4);
    else
      Result := Result + Character;
    end;
  end;
  Result := Result + '"';
end;

constructor TTrafficCapture.Create(const Pattern, FileName: string; Clock: TCaptureClock);
begin
  inherited Create;
  FPattern := Pattern;
  FFileName := FileName;
  FClock := Clock;
  FRecords := TList.Create;
end;

destructor TTrafficCapture.Destroy;
var
  Index: Integer;
begin
  for Index := 0 to FRecords.Count - 1 do
    TCapturedRequest(FRecords[Index]).Free;
  FRecords.Free;
  inherited Destroy;
end;

function TTrafficCapture.Find(Job: TFetchJob): TCapturedRequest;
var
  Index: Integer;
begin
  for Index := FRecords.Count - 1 downto 0 do
    if TCapturedRequest(FRecords[Index]).Id = Job.Id then
      Exit(TCapturedRequest(FRecords[Index]));
  Result := nil;
end;

procedure TTrafficCapture.Started(Job: TFetchJob);
var
  Item: TCapturedRequest;
  Url, Headers, BodyText: string;
  Index: Integer;
begin
  Url := SerializeUrl(Job.Request.CurrentUrl);
  if Pos(FPattern, Url) = 0 then
    Exit;
  Item := TCapturedRequest.Create;
  Item.Id := Job.Id;
  Item.Started := FClock();
  Item.Responded := -1;
  Item.Method := Job.Request.Method;
  Item.Url := Url;
  Headers := '';
  for Index := 0 to Job.Request.Headers.Count - 1 do
  begin
    if Headers <> '' then
      Headers := Headers + ', ';
    Headers := Headers + JsonString(Job.Request.Headers[Index].Name) + ': ' +
      JsonString(Job.Request.Headers[Index].Value);
  end;
  Item.Headers := '{' + Headers + '}';
  BodyText := '';
  if Job.Request.HasBody and (Length(Job.Request.Body) > 0) then
  begin
    SetLength(BodyText, Length(Job.Request.Body));
    Move(Job.Request.Body[0], BodyText[1], Length(BodyText));
  end;
  Item.Body := EncodeStringBase64(BodyText);
  FRecords.Add(Item);
end;

procedure TTrafficCapture.Responded(Job: TFetchJob; Response: TFetchResponse);
var
  Item: TCapturedRequest;
begin
  Item := Find(Job);
  if Item = nil then
    Exit;
  Item.Responded := FClock();
  Item.Status := Response.Status;
end;

procedure TTrafficCapture.BodyArrived(Job: TFetchJob; Data: Pointer; Count: PtrUInt);
var
  Item: TCapturedRequest;
  Start, Kept: SizeInt;
begin
  Item := Find(Job);
  if Item = nil then
    Exit;
  Inc(Item.ResponseLength, Count);
  Start := Length(Item.Response);
  Kept := CapturedResponseLimit - Start;
  if Kept <= 0 then
    Exit;
  if SizeInt(Count) < Kept then
    Kept := Count;
  SetLength(Item.Response, Start + Kept);
  Move(Data^, Item.Response[Start + 1], Kept);
end;

procedure TTrafficCapture.Save;
var
  Output: Text;
  Index: Integer;
  Item: TCapturedRequest;
begin
  AssignFile(Output, FFileName);
  Rewrite(Output);
  WriteLn(Output, '[');
  for Index := 0 to FRecords.Count - 1 do
  begin
    Item := TCapturedRequest(FRecords[Index]);
    Write(Output, Format('{"t": %.0f, "tr": %.0f, "method": %s, "url": %s, "status": %d, "headers": %s, ',
      [Item.Started, Item.Responded, JsonString(Item.Method), JsonString(Item.Url), Item.Status, Item.Headers]));
    Write(Output, '"body": "', Item.Body, '", "response": "', EncodeStringBase64(Item.Response),
      '", "responseLength": ', Item.ResponseLength, '}');
    if Index < FRecords.Count - 1 then
      WriteLn(Output, ',')
    else
      WriteLn(Output);
  end;
  WriteLn(Output, ']');
  CloseFile(Output);
end;

end.
