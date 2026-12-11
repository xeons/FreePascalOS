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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  A media resource fetched over the document's fetch layer for a
  player's threads (HTML Standard 4.8.11.5, "fetching the resource").

  TMediaResourceStream is a TStream whose reads wait for the bytes: a
  demuxer on the player's thread reads and seeks it as a file. The
  bytes arrive on the page thread from one fetch at a time, the first
  with "Range: bytes=0-" as browsers send. A read past what arrived
  asks the page thread (a posted task) for the bytes there: when the
  fetch in flight will not reach them soon, it is cancelled and a range
  request made from that offset (a server answering 200 instead gives
  the whole body again from the start). Bytes are kept in 64 KiB blocks
  under a budget: past it the blocks farthest behind the reader go. A
  fetch running more than ReadAheadLimit ahead of the reader is stopped
  (when the server takes ranges) and started again as the reader nears
  its end, so a long video is not downloaded whole while paused.

  TMediaBytesStream is a resource in memory (a Blob's bytes).
}
unit Web.Media.Resources;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  SysUtils,
  Web.Dom,
  Web.EventLoop,
  Web.Fetch.Requests,
  Web.Fetch.Responses,
  Web.Fetch.Jobs,
  Web.Loading.Contexts,
  Web.Media.Backend;

const
  MediaBlockSize = 65536;
  { What a resource keeps in memory at most. }
  MediaCacheBudget = 48 * 1024 * 1024;
  { How far a fetch may run ahead of the reader. }
  ReadAheadLimit = 24 * 1024 * 1024;
  { A stopped fetch starts again when the reader is this close. }
  ReadAheadResume = 8 * 1024 * 1024;
  { A read this far beyond the fetch's position waits for it. }
  ReadGapTolerance = 512 * 1024;

type
  TMediaByteRange = record
    StartOffset, EndOffset: Int64;
  end;
  TMediaByteRanges = array of TMediaByteRange;

  TMediaResourceStream = class;

  TMediaResourceConsumer = class(TFetchConsumer)
  public
    Owner: TMediaResourceStream;
    Job: TFetchJob;
    { Where this fetch's next byte goes (-1 until its response). }
    Position: Int64;
    RequestedFrom: Int64;
  protected
    procedure JobReleased(Job_: TFetchJob); override;
  public
    procedure ProcessResponse(Job_: TFetchJob; Response: TFetchResponse); override;
    procedure ProcessBody(Job_: TFetchJob; Data: Pointer; Count: PtrUInt); override;
    procedure ProcessEndOfBody(Job_: TFetchJob; Success: Boolean); override;
  end;

  TMediaResourceStream = class(TMediaInputStream)
  private
    FLock: TRTLCriticalSection;
    FDataArrived: PRTLEvent;
    { Page thread only. }
    FLoader: TLoadingContext;
    FLoop: TEventLoop;
    FElement: TElement;
    FDestination: TFetchDestination;
    FUrlText: string;
    FConsumer: TMediaResourceConsumer;
    { Cancelled consumers, freed outside their callbacks. }
    FDeadConsumers: TList;
    FRangesTaken: Boolean;
    FServicePending: Boolean;
    { Shared, under the lock. }
    FBlocks: array of PByte;
    FBlockBytes: Int64;
    FPresent: TMediaByteRanges;
    FTotalSize: Int64;
    FPosition: Int64;
    FReadPosition: Int64;
    FWantedOffset: Int64;
    FFetchPosition: Int64;
    FFetching: Boolean;
    FFetchEnded: Boolean;
    FAborted: Boolean;
    FFailed: Boolean;
    FFailure: string;
    FResponseTypeName: string;
    FContentType: string;
    FResponded: Boolean;
    FRequests: Integer;
    procedure StoreBytes(Offset: Int64; Data: PByte; Count: PtrUInt);
    procedure EvictBlocks;
    procedure ForgetBlock(Index: Int64);
    function PresentFrom(Offset: Int64): Int64;
    procedure AskForData(Offset: Int64);
    procedure ServiceTask(Data: TObject);
    procedure StartFetchAt(Offset: Int64);
    procedure CancelFetch;
    procedure FreeDeadConsumers;
    procedure ResponseArrived(Consumer: TMediaResourceConsumer; Response: TFetchResponse);
    procedure BodyArrived(Consumer: TMediaResourceConsumer; Data: Pointer; Count: PtrUInt);
    procedure BodyEnded(Consumer: TMediaResourceConsumer; Success: Boolean);
    procedure Fail(const Message: string);
  protected
    function GetSize: Int64; override;
  public
    { Page thread. Element's crossorigin and referrerpolicy apply. }
    constructor Create(Loader: TLoadingContext; const UrlText: string; Element: TElement;
      Destination: TFetchDestination);
    destructor Destroy; override;
    { Starts fetching from the start (page thread). False if the URL is
      not one the document may fetch. }
    function Start: Boolean;
    function Read(var Buffer; Count: Longint): Longint; override;
    { What is there from the position on (waits for at least a byte). }
    function ReadSome(var Buffer; Count: Longint): Longint;
    function Write(const Buffer; Count: Longint): Longint; override;
    function Seek(const Offset: Int64; Origin: TSeekOrigin): Int64; override;
    procedure Abort; override;
    function ContiguousBytes: Int64; override;
    function Complete: Boolean; override;
    function Failed(out Message: string): Boolean; override;
    { The byte ranges held (tests). }
    function PresentRanges: TMediaByteRanges;
    { 'basic', 'cors' or 'opaque' once the response came ('' before). }
    function ResponseTypeName: string;
    function ContentType: string;
    { Fetches started so far (tests: range requests). }
    property RequestCount: Integer read FRequests;
  end;

  TMediaBytesStream = class(TMediaInputStream)
  private
    FBytes: TBytes;
    FPosition: Int64;
  protected
    function GetSize: Int64; override;
  public
    constructor Create(const Bytes: TBytes);
    function Read(var Buffer; Count: Longint): Longint; override;
    function Write(const Buffer; Count: Longint): Longint; override;
    function Seek(const Offset: Int64; Origin: TSeekOrigin): Int64; override;
    procedure Abort; override;
    function ContiguousBytes: Int64; override;
    function Complete: Boolean; override;
    function Failed(out Message: string): Boolean; override;
  end;

{ Adds [StartOffset, EndOffset) to Ranges (kept sorted and joined). }
procedure AddByteRange(var Ranges: TMediaByteRanges; StartOffset, EndOffset: Int64);
{ Takes [StartOffset, EndOffset) out of Ranges. }
procedure RemoveByteRange(var Ranges: TMediaByteRanges; StartOffset, EndOffset: Int64);

implementation

uses
  Math,
  Url.Records,
  Url.Parser,
  Web.EventLoop.Tasks;

var
  { Streams alive (page thread): a posted service task finds its stream
    here or does nothing. }
  LiveStreams: TList;

procedure AddByteRange(var Ranges: TMediaByteRanges; StartOffset, EndOffset: Int64);
var
  Index, Count: Integer;
  Joined: TMediaByteRange;
  Result_: TMediaByteRanges;
  Placed: Boolean;
begin
  if EndOffset <= StartOffset then
    Exit;
  Joined.StartOffset := StartOffset;
  Joined.EndOffset := EndOffset;
  Result_ := nil;
  SetLength(Result_, Length(Ranges) + 1);
  Count := 0;
  Placed := False;
  for Index := 0 to High(Ranges) do
  begin
    if Ranges[Index].EndOffset < Joined.StartOffset then
    begin
      Result_[Count] := Ranges[Index];
      Inc(Count);
    end
    else if Ranges[Index].StartOffset > Joined.EndOffset then
    begin
      if not Placed then
      begin
        Result_[Count] := Joined;
        Inc(Count);
        Placed := True;
      end;
      Result_[Count] := Ranges[Index];
      Inc(Count);
    end
    else
    begin
      { Overlapping or touching: joined into the new range. }
      Joined.StartOffset := Min(Joined.StartOffset, Ranges[Index].StartOffset);
      Joined.EndOffset := Max(Joined.EndOffset, Ranges[Index].EndOffset);
    end;
  end;
  if not Placed then
  begin
    Result_[Count] := Joined;
    Inc(Count);
  end;
  SetLength(Result_, Count);
  Ranges := Result_;
end;

procedure RemoveByteRange(var Ranges: TMediaByteRanges; StartOffset, EndOffset: Int64);
var
  Index, Count: Integer;
  Result_: TMediaByteRanges;
begin
  Result_ := nil;
  SetLength(Result_, Length(Ranges) * 2);
  Count := 0;
  for Index := 0 to High(Ranges) do
  begin
    if (Ranges[Index].EndOffset <= StartOffset) or (Ranges[Index].StartOffset >= EndOffset) then
    begin
      Result_[Count] := Ranges[Index];
      Inc(Count);
      Continue;
    end;
    if Ranges[Index].StartOffset < StartOffset then
    begin
      Result_[Count].StartOffset := Ranges[Index].StartOffset;
      Result_[Count].EndOffset := StartOffset;
      Inc(Count);
    end;
    if Ranges[Index].EndOffset > EndOffset then
    begin
      Result_[Count].StartOffset := EndOffset;
      Result_[Count].EndOffset := Ranges[Index].EndOffset;
      Inc(Count);
    end;
  end;
  SetLength(Result_, Count);
  Ranges := Result_;
end;

{ "bytes 100-199/1000": the first offset and the total (-1 if "*"). }
function ParseContentRange(const Text: string; out FirstOffset, Total: Int64): Boolean;
var
  Value: string;
  Dash, Slash: Integer;
begin
  Result := False;
  FirstOffset := 0;
  Total := -1;
  Value := Trim(Text);
  if LowerCase(Copy(Value, 1, 6)) <> 'bytes ' then
    Exit;
  Delete(Value, 1, 6);
  Value := Trim(Value);
  Dash := Pos('-', Value);
  Slash := Pos('/', Value);
  if (Dash < 2) or (Slash < Dash) then
    Exit;
  FirstOffset := StrToInt64Def(Copy(Value, 1, Dash - 1), -1);
  if FirstOffset < 0 then
    Exit;
  Total := StrToInt64Def(Copy(Value, Slash + 1, MaxInt), -1);
  Result := True;
end;

{ TMediaResourceConsumer }

procedure TMediaResourceConsumer.JobReleased(Job_: TFetchJob);
begin
  if Job_ = Job then
    Job := nil;
end;

procedure TMediaResourceConsumer.ProcessResponse(Job_: TFetchJob; Response: TFetchResponse);
begin
  if (Owner <> nil) and (Owner.FConsumer = Self) then
    Owner.ResponseArrived(Self, Response);
end;

procedure TMediaResourceConsumer.ProcessBody(Job_: TFetchJob; Data: Pointer; Count: PtrUInt);
begin
  if (Owner <> nil) and (Owner.FConsumer = Self) then
    Owner.BodyArrived(Self, Data, Count);
end;

procedure TMediaResourceConsumer.ProcessEndOfBody(Job_: TFetchJob; Success: Boolean);
begin
  if (Owner <> nil) and (Owner.FConsumer = Self) then
    Owner.BodyEnded(Self, Success);
end;

{ TMediaResourceStream }

constructor TMediaResourceStream.Create(Loader: TLoadingContext; const UrlText: string; Element: TElement;
  Destination: TFetchDestination);
begin
  inherited Create;
  InitCriticalSection(FLock);
  FDataArrived := RTLEventCreate;
  FLoader := Loader;
  FLoop := Loader.Loop;
  FElement := Element;
  FDestination := Destination;
  FUrlText := UrlText;
  FTotalSize := -1;
  FWantedOffset := -1;
  FDeadConsumers := TList.Create;
  LiveStreams.Add(Self);
end;

destructor TMediaResourceStream.Destroy;
var
  Index: Integer;
begin
  LiveStreams.Remove(Self);
  Abort;
  CancelFetch;
  FreeDeadConsumers;
  FDeadConsumers.Free;
  for Index := 0 to High(FBlocks) do
    if FBlocks[Index] <> nil then
      FreeMem(FBlocks[Index]);
  RTLEventDestroy(FDataArrived);
  DoneCriticalSection(FLock);
  inherited Destroy;
end;

function TMediaResourceStream.Start: Boolean;
var
  Url: TUrlRecord;
begin
  Result := (FLoader <> nil) and FLoader.ResolveUrl(FUrlText, Url);
  if Result then
    StartFetchAt(0);
end;

procedure TMediaResourceStream.StartFetchAt(Offset: Int64);
var
  Url: TUrlRecord;
  Request: TFetchRequest;
begin
  CancelFetch;
  FreeDeadConsumers;
  if (FLoader = nil) or not FLoader.ResolveUrl(FUrlText, Url) then
  begin
    Fail('The URL cannot be fetched.');
    Exit;
  end;
  Request := FLoader.NewRequest(Url, FDestination, FetchModeNoCors, FetchCredentialsSameOrigin);
  if FElement <> nil then
  begin
    FLoader.ApplyCorsSettings(Request, FElement, FetchModeNoCors);
    FLoader.ApplyReferrerPolicyAttribute(Request, FElement);
  end;
  if FDestination = DestinationAudio then
    Request.InitiatorType := 'audio'
  else
    Request.InitiatorType := 'video';
  Request.Headers.Add('range', 'bytes=' + IntToStr(Offset) + '-');
  FConsumer := TMediaResourceConsumer.Create;
  FConsumer.Owner := Self;
  FConsumer.Position := -1;
  FConsumer.RequestedFrom := Offset;
  EnterCriticalSection(FLock);
  FFetching := True;
  FFetchEnded := False;
  FFetchPosition := Offset;
  Inc(FRequests);
  LeaveCriticalSection(FLock);
  FConsumer.Job := FLoader.Fetch(Request, FConsumer);
end;

procedure TMediaResourceStream.CancelFetch;
var
  Consumer: TMediaResourceConsumer;
begin
  Consumer := FConsumer;
  if Consumer = nil then
    Exit;
  FConsumer := nil;
  Consumer.Owner := nil;
  if Consumer.Job <> nil then
    Consumer.Job.Cancel;
  { Maybe inside the consumer's own callback: freed later (freeing it
    detaches it from its jobs). }
  FDeadConsumers.Add(Consumer);
  EnterCriticalSection(FLock);
  FFetching := False;
  LeaveCriticalSection(FLock);
end;

procedure TMediaResourceStream.FreeDeadConsumers;
var
  Index: Integer;
begin
  for Index := 0 to FDeadConsumers.Count - 1 do
    TObject(FDeadConsumers[Index]).Free;
  FDeadConsumers.Clear;
end;

procedure TMediaResourceStream.Fail(const Message: string);
begin
  EnterCriticalSection(FLock);
  if not FFailed then
  begin
    FFailed := True;
    FFailure := Message;
  end;
  FFetching := False;
  LeaveCriticalSection(FLock);
  RTLEventSetEvent(FDataArrived);
end;

procedure TMediaResourceStream.ResponseArrived(Consumer: TMediaResourceConsumer; Response: TFetchResponse);
var
  RangeText, LengthText: string;
  FirstOffset, Total, ContentLength: Int64;
begin
  if Response.IsNetworkError then
  begin
    Fail('A network error: ' + Response.ErrorText);
    CancelFetch;
    Exit;
  end;
  EnterCriticalSection(FLock);
  FResponseTypeName := Web.Fetch.Responses.ResponseTypeName(Response.ResponseType);
  FResponded := True;
  LeaveCriticalSection(FLock);
  FContentType := Response.Headers.Value('content-type');
  if (Response.Status = 416) and (Consumer.RequestedFrom > 0) then
  begin
    { Asked past the end: the reader gets the end of the resource. }
    EnterCriticalSection(FLock);
    if FTotalSize < 0 then
      FTotalSize := Consumer.RequestedFrom;
    FFetching := False;
    FFetchEnded := True;
    LeaveCriticalSection(FLock);
    CancelFetch;
    RTLEventSetEvent(FDataArrived);
    Exit;
  end;
  if (Response.Status < 200) or (Response.Status > 299) then
  begin
    Fail('The server answered ' + IntToStr(Response.Status) + '.');
    CancelFetch;
    Exit;
  end;
  LengthText := Response.Headers.Value('content-length');
  ContentLength := StrToInt64Def(Trim(LengthText), -1);
  if Response.Status = 206 then
  begin
    RangeText := Response.Headers.Value('content-range');
    if not ParseContentRange(RangeText, FirstOffset, Total) then
    begin
      FirstOffset := Consumer.RequestedFrom;
      Total := -1;
    end;
    FRangesTaken := True;
    Consumer.Position := FirstOffset;
    EnterCriticalSection(FLock);
    if Total >= 0 then
      FTotalSize := Total
    else if (ContentLength >= 0) and (FTotalSize < 0) then
      FTotalSize := FirstOffset + ContentLength;
    FFetchPosition := FirstOffset;
    LeaveCriticalSection(FLock);
  end
  else
  begin
    { The whole body from the start. }
    Consumer.Position := 0;
    EnterCriticalSection(FLock);
    if ContentLength >= 0 then
      FTotalSize := ContentLength;
    FFetchPosition := 0;
    LeaveCriticalSection(FLock);
  end;
  RTLEventSetEvent(FDataArrived);
end;

procedure TMediaResourceStream.BodyArrived(Consumer: TMediaResourceConsumer; Data: Pointer; Count: PtrUInt);
var
  Ahead: Int64;
begin
  if (Count = 0) or (Consumer.Position < 0) then
    Exit;
  EnterCriticalSection(FLock);
  StoreBytes(Consumer.Position, PByte(Data), Count);
  Inc(Consumer.Position, Count);
  FFetchPosition := Consumer.Position;
  if (FTotalSize >= 0) and (Consumer.Position > FTotalSize) then
    FTotalSize := Consumer.Position;
  EvictBlocks;
  Ahead := FFetchPosition - FReadPosition;
  LeaveCriticalSection(FLock);
  RTLEventSetEvent(FDataArrived);
  { Far enough ahead: stop until the reader comes near (ranges only, or
    the bytes would come again from the start). }
  if FRangesTaken and (Ahead > ReadAheadLimit) then
    CancelFetch;
end;

procedure TMediaResourceStream.BodyEnded(Consumer: TMediaResourceConsumer; Success: Boolean);
begin
  if not Success then
  begin
    { A body cut short: the reader asks again from where it ends. }
    CancelFetch;
    RTLEventSetEvent(FDataArrived);
    Exit;
  end;
  EnterCriticalSection(FLock);
  if (FTotalSize < 0) or (Consumer.Position > FTotalSize) or not FRangesTaken then
    if Consumer.Position >= 0 then
      FTotalSize := Consumer.Position;
  FFetchEnded := True;
  LeaveCriticalSection(FLock);
  CancelFetch;
  RTLEventSetEvent(FDataArrived);
end;

procedure TMediaResourceStream.StoreBytes(Offset: Int64; Data: PByte; Count: PtrUInt);
var
  Block, InBlock, Piece: Int64;
  Done: PtrUInt;
begin
  Done := 0;
  while Done < Count do
  begin
    Block := (Offset + Done) div MediaBlockSize;
    InBlock := (Offset + Done) mod MediaBlockSize;
    Piece := Min(Int64(Count - Done), MediaBlockSize - InBlock);
    if Block >= Length(FBlocks) then
      SetLength(FBlocks, Max(Block + 1, Length(FBlocks) * 2));
    if FBlocks[Block] = nil then
    begin
      FBlocks[Block] := GetMem(MediaBlockSize);
      Inc(FBlockBytes, MediaBlockSize);
    end;
    Move(Data[Done], FBlocks[Block][InBlock], Piece);
    Inc(Done, Piece);
  end;
  AddByteRange(FPresent, Offset, Offset + Int64(Count));
end;

procedure TMediaResourceStream.ForgetBlock(Index: Int64);
begin
  if (Index < 0) or (Index >= Length(FBlocks)) or (FBlocks[Index] = nil) then
    Exit;
  FreeMem(FBlocks[Index]);
  FBlocks[Index] := nil;
  Dec(FBlockBytes, MediaBlockSize);
  RemoveByteRange(FPresent, Index * MediaBlockSize, (Index + 1) * MediaBlockSize);
end;

{ Over budget: blocks go from the start up to a block before the reader,
  then from the end down to the fetch's position. The first blocks (the
  headers a demuxer may read again) stay. }
procedure TMediaResourceStream.EvictBlocks;
const
  KeptHeadBlocks = 4;
var
  Index, ReaderBlock, FetchBlock: Int64;
begin
  if FBlockBytes <= MediaCacheBudget then
    Exit;
  ReaderBlock := FReadPosition div MediaBlockSize;
  FetchBlock := FFetchPosition div MediaBlockSize;
  Index := KeptHeadBlocks;
  while (FBlockBytes > MediaCacheBudget) and (Index < ReaderBlock - 1) do
  begin
    ForgetBlock(Index);
    Inc(Index);
  end;
  Index := High(FBlocks);
  while (FBlockBytes > MediaCacheBudget) and (Index > FetchBlock + 1) and (Index > ReaderBlock + 1) do
  begin
    ForgetBlock(Index);
    Dec(Index);
  end;
end;

{ Bytes present from Offset on without a gap (lock held). }
function TMediaResourceStream.PresentFrom(Offset: Int64): Int64;
var
  Index: Integer;
begin
  Result := 0;
  for Index := 0 to High(FPresent) do
    if (FPresent[Index].StartOffset <= Offset) and (FPresent[Index].EndOffset > Offset) then
      Exit(FPresent[Index].EndOffset - Offset);
end;

{ Reader thread: the page thread is asked for the bytes at Offset. }
procedure TMediaResourceStream.AskForData(Offset: Int64);
var
  Post: Boolean;
begin
  EnterCriticalSection(FLock);
  FWantedOffset := Offset;
  Post := not FServicePending;
  FServicePending := True;
  LeaveCriticalSection(FLock);
  if Post and (FLoop <> nil) then
    FLoop.PostMethod(@ServiceTask, nil, TaskSourceNetworking, nil);
end;

{ Page thread: starts a fetch where the reader waits unless the one in
  flight is about to bring those bytes. }
procedure TMediaResourceStream.ServiceTask(Data: TObject);
var
  Wanted, FetchPosition, ReadPosition: Int64;
  Fetching, Ended: Boolean;
begin
  if LiveStreams.IndexOf(Self) < 0 then
    Exit;
  FreeDeadConsumers;
  EnterCriticalSection(FLock);
  FServicePending := False;
  Wanted := FWantedOffset;
  FWantedOffset := -1;
  FetchPosition := FFetchPosition;
  ReadPosition := FReadPosition;
  Fetching := FFetching and (FConsumer <> nil);
  Ended := FFailed or FAborted or ((FTotalSize >= 0) and (Wanted >= FTotalSize));
  if (Wanted >= 0) and not Ended and (PresentFrom(Wanted) > 0) then
    Wanted := -1;
  LeaveCriticalSection(FLock);
  if Ended then
    Exit;
  if Wanted >= 0 then
  begin
    if Fetching and (FConsumer.Position < 0) and (FConsumer.RequestedFrom <= Wanted) and
       (Wanted - FConsumer.RequestedFrom < ReadGapTolerance) then
      Exit;
    if Fetching and (FConsumer.Position >= 0) and (Wanted >= FetchPosition) and
       (Wanted - FetchPosition < ReadGapTolerance) then
      Exit;
    if not FRangesTaken and Fetching then
      { Without ranges the fetch in flight brings everything in order. }
      Exit;
    StartFetchAt(Wanted);
    Exit;
  end;
  { The reader nears the end of a fetch that stopped ahead of it. }
  if not Fetching and FRangesTaken and (FetchPosition - ReadPosition < ReadAheadResume) then
  begin
    EnterCriticalSection(FLock);
    Wanted := FReadPosition;
    while PresentFrom(Wanted) > 0 do
      Inc(Wanted, PresentFrom(Wanted));
    Ended := (FTotalSize >= 0) and (Wanted >= FTotalSize);
    LeaveCriticalSection(FLock);
    if not Ended then
      StartFetchAt(Wanted);
  end;
end;

function TMediaResourceStream.GetSize: Int64;
begin
  EnterCriticalSection(FLock);
  try
    { Not known yet: wait for the response. }
    while (FTotalSize < 0) and not FFetchEnded and not FFailed and not FAborted and not FResponded do
    begin
      LeaveCriticalSection(FLock);
      RTLEventWaitFor(FDataArrived, 50);
      EnterCriticalSection(FLock);
    end;
    if FTotalSize >= 0 then
      Result := FTotalSize
    else if FFetchEnded then
      Result := FFetchPosition
    else
      { A body of unknown length still arriving. }
      Result := High(Int64) div 2;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

{ Waits until Count bytes are there or the resource ends: the demuxers
  read like from a file. }
function TMediaResourceStream.Read(var Buffer; Count: Longint): Longint;
var
  Got: Longint;
begin
  Result := 0;
  while Result < Count do
  begin
    Got := ReadSome(PByte(@Buffer)[Result], Count - Result);
    if Got <= 0 then
      Break;
    Inc(Result, Got);
  end;
end;

function TMediaResourceStream.ReadSome(var Buffer; Count: Longint): Longint;
var
  Available, Block, InBlock, Piece: Int64;
  Done: Longint;
  Target: PByte;
  Asked, Resume: Boolean;
  LastAsk: QWord;
begin
  Result := 0;
  Resume := False;
  if Count <= 0 then
    Exit;
  Target := @Buffer;
  Asked := False;
  LastAsk := 0;
  EnterCriticalSection(FLock);
  try
    FReadPosition := FPosition;
    repeat
      if FAborted then
        raise EInOutError.Create('media resource aborted');
      if (FTotalSize >= 0) and (FPosition >= FTotalSize) then
        Exit(0);
      Available := PresentFrom(FPosition);
      if Available > 0 then
        Break;
      if FFailed then
        raise EInOutError.Create(FFailure);
      if FFetchEnded and (FTotalSize < 0) and (FPosition >= FFetchPosition) then
        Exit(0);
      { Ask (again every few seconds: a cancelled fetch, a stall). }
      if not Asked or (GetTickCount64 - LastAsk > 3000) then
      begin
        LeaveCriticalSection(FLock);
        AskForData(FPosition);
        EnterCriticalSection(FLock);
        Asked := True;
        LastAsk := GetTickCount64;
      end;
      LeaveCriticalSection(FLock);
      RTLEventWaitFor(FDataArrived, 100);
      EnterCriticalSection(FLock);
    until False;
    Done := 0;
    if Available > Count then
      Available := Count;
    while Done < Available do
    begin
      Block := (FPosition + Done) div MediaBlockSize;
      InBlock := (FPosition + Done) mod MediaBlockSize;
      Piece := Min(Int64(Available - Done), MediaBlockSize - InBlock);
      Move(FBlocks[Block][InBlock], Target[Done], Piece);
      Inc(Done, Piece);
    end;
    Inc(FPosition, Done);
    FReadPosition := FPosition;
    Result := Done;
    Resume := not FFetching and FRangesTaken and not FServicePending and
      (FFetchPosition - FReadPosition < ReadAheadResume) and
      not ((FTotalSize >= 0) and (FFetchPosition >= FTotalSize));
  finally
    LeaveCriticalSection(FLock);
  end;
  { Keep a stopped fetch going as the reader catches up. }
  if Resume then
    AskForData(-1);
end;

function TMediaResourceStream.Write(const Buffer; Count: Longint): Longint;
begin
  Result := 0;
  raise EStreamError.Create('a media resource is read only');
end;

function TMediaResourceStream.Seek(const Offset: Int64; Origin: TSeekOrigin): Int64;
var
  Target: Int64;
begin
  case Origin of
    soBeginning: Target := Offset;
    soCurrent: Target := FPosition + Offset;
  else
    Target := GetSize + Offset;
  end;
  if Target < 0 then
    Target := 0;
  EnterCriticalSection(FLock);
  FPosition := Target;
  LeaveCriticalSection(FLock);
  Result := Target;
end;

procedure TMediaResourceStream.Abort;
begin
  EnterCriticalSection(FLock);
  FAborted := True;
  LeaveCriticalSection(FLock);
  RTLEventSetEvent(FDataArrived);
end;

function TMediaResourceStream.ContiguousBytes: Int64;
begin
  EnterCriticalSection(FLock);
  if (Length(FPresent) > 0) and (FPresent[0].StartOffset = 0) then
    Result := FPresent[0].EndOffset
  else
    Result := 0;
  LeaveCriticalSection(FLock);
end;

function TMediaResourceStream.Complete: Boolean;
begin
  EnterCriticalSection(FLock);
  Result := (FTotalSize >= 0) and (Length(FPresent) = 1) and (FPresent[0].StartOffset = 0) and
    (FPresent[0].EndOffset >= FTotalSize);
  LeaveCriticalSection(FLock);
end;

function TMediaResourceStream.Failed(out Message: string): Boolean;
begin
  EnterCriticalSection(FLock);
  Result := FFailed;
  Message := FFailure;
  LeaveCriticalSection(FLock);
end;

function TMediaResourceStream.PresentRanges: TMediaByteRanges;
begin
  EnterCriticalSection(FLock);
  Result := Copy(FPresent);
  LeaveCriticalSection(FLock);
end;

function TMediaResourceStream.ResponseTypeName: string;
begin
  EnterCriticalSection(FLock);
  Result := FResponseTypeName;
  LeaveCriticalSection(FLock);
end;

function TMediaResourceStream.ContentType: string;
begin
  Result := FContentType;
end;

{ TMediaBytesStream }

constructor TMediaBytesStream.Create(const Bytes: TBytes);
begin
  inherited Create;
  FBytes := Bytes;
end;

function TMediaBytesStream.GetSize: Int64;
begin
  Result := Length(FBytes);
end;

function TMediaBytesStream.Read(var Buffer; Count: Longint): Longint;
begin
  Result := 0;
  if (Count <= 0) or (FPosition >= Length(FBytes)) then
    Exit;
  Result := Min(Int64(Count), Length(FBytes) - FPosition);
  Move(FBytes[FPosition], Buffer, Result);
  Inc(FPosition, Result);
end;

function TMediaBytesStream.Write(const Buffer; Count: Longint): Longint;
begin
  Result := 0;
  raise EStreamError.Create('a media resource is read only');
end;

function TMediaBytesStream.Seek(const Offset: Int64; Origin: TSeekOrigin): Int64;
begin
  case Origin of
    soBeginning: FPosition := Offset;
    soCurrent: Inc(FPosition, Offset);
  else
    FPosition := Length(FBytes) + Offset;
  end;
  if FPosition < 0 then
    FPosition := 0;
  Result := FPosition;
end;

procedure TMediaBytesStream.Abort;
begin
end;

function TMediaBytesStream.ContiguousBytes: Int64;
begin
  Result := Length(FBytes);
end;

function TMediaBytesStream.Complete: Boolean;
begin
  Result := True;
end;

function TMediaBytesStream.Failed(out Message: string): Boolean;
begin
  Message := '';
  Result := False;
end;

initialization
  LiveStreams := TList.Create;
finalization
  FreeAndNil(LiveStreams);
end.
