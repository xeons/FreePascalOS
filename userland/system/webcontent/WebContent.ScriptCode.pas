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
  The content process's code cache (Web.Script.CodeCache): compiled
  scripts are kept in memory for the process's next loads, and asked of
  the browser process, which keeps them in the profile across runs (the
  sandbox writes no files).

  A preparation (Web.Script.Preparations) calls Prefetch on the page's
  thread when it starts: a script not in memory is asked for at once
  (IpcScriptCodeLoad), and the answer (IpcScriptCodeEntry) comes to the
  page's thread like any message (Deliver). The preparation's thread
  digests the text meanwhile, then waits for the answer a while
  (Lookup) and takes the bytes only when the entry is whole, of this
  engine build, of this URL and of this very text (DecodeCodeEntry): the
  browser's answer is no more trusted than the disk it came from. What
  is stored goes to memory and to the browser (IpcScriptCodeSave).
}
unit WebContent.ScriptCode;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Classes,
  WebIpc.Messages,
  WebContent.Connection,
  Web.Script.CodeCache;

type
  TContentScriptCodeStore = class(TScriptCodeStore)
  private
    FConnection: TContentConnection;
    FMemory: TMemoryScriptCodeStore;
    FLock: TRTLCriticalSection;
    FPending: TList;
    FNextNumber: QWord;
  public
    constructor Create(Connection: TContentConnection; Budget: Int64);
    destructor Destroy; override;
    procedure Prefetch(const Url: string); override;
    function Lookup(const Url, Digest: string; out Bytes: TBytes): Boolean; override;
    procedure Store(const Url, Digest: string; const Bytes: TBytes); override;
    procedure Clear; override;
    { An IpcScriptCodeEntry (the page's thread; Message stays the
      caller's). }
    procedure Deliver(Message: TIpcMessage);
  end;

implementation

uses
  WebIpc.Wire,
  WebIpc.NetworkMessages;

const
  { How long a preparation waits for the browser's answer before it
    parses the script itself. }
  AnswerWait = 2000;

type
  TPendingLookup = class
  public
    Number: QWord;
    Url: string;
    Answered: Boolean;
    Entry: TBytes;
    Signal: PRTLEvent;
    constructor Create;
    destructor Destroy; override;
  end;

constructor TPendingLookup.Create;
begin
  inherited Create;
  Signal := RTLEventCreate;
end;

destructor TPendingLookup.Destroy;
begin
  RTLEventDestroy(Signal);
  inherited Destroy;
end;

constructor TContentScriptCodeStore.Create(Connection: TContentConnection; Budget: Int64);
begin
  inherited Create;
  FConnection := Connection;
  FMemory := TMemoryScriptCodeStore.Create(Budget);
  InitCriticalSection(FLock);
  FPending := TList.Create;
end;

destructor TContentScriptCodeStore.Destroy;
var
  Index: Integer;
begin
  for Index := 0 to FPending.Count - 1 do
    TPendingLookup(FPending[Index]).Free;
  FPending.Free;
  DoneCriticalSection(FLock);
  FMemory.Free;
  inherited Destroy;
end;

procedure TContentScriptCodeStore.Prefetch(const Url: string);
var
  Pending: TPendingLookup;
  Index: Integer;
  Number: QWord;
begin
  if FMemory.Holds(Url) then
    Exit;
  EnterCriticalSection(FLock);
  try
    for Index := 0 to FPending.Count - 1 do
      if TPendingLookup(FPending[Index]).Url = Url then
        Exit;
    Pending := TPendingLookup.Create;
    Inc(FNextNumber);
    Pending.Number := FNextNumber;
    Number := FNextNumber;
    Pending.Url := Url;
    FPending.Add(Pending);
  finally
    LeaveCriticalSection(FLock);
  end;
  FConnection.Send(IpcScriptCodeLoad, 0, EncodeScriptCodeRequest(Number, Url));
end;

procedure TContentScriptCodeStore.Deliver(Message: TIpcMessage);
var
  Number: QWord;
  Entry: TBytes;
  Index: Integer;
  Pending: TPendingLookup;
begin
  try
    DecodeScriptCodeEntry(Message.Payload, Number, Entry);
  except
    on EIpcMalformed do
      Exit;
  end;
  EnterCriticalSection(FLock);
  try
    for Index := 0 to FPending.Count - 1 do
    begin
      Pending := TPendingLookup(FPending[Index]);
      if (Pending.Number = Number) and not Pending.Answered then
      begin
        Pending.Entry := Entry;
        Pending.Answered := True;
        RTLEventSetEvent(Pending.Signal);
        Break;
      end;
    end;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TContentScriptCodeStore.Lookup(const Url, Digest: string; out Bytes: TBytes): Boolean;
var
  Pending: TPendingLookup;
  Index: Integer;
  Entry: TBytes;
begin
  Result := FMemory.Lookup(Url, Digest, Bytes);
  Pending := nil;
  EnterCriticalSection(FLock);
  try
    for Index := 0 to FPending.Count - 1 do
      if TPendingLookup(FPending[Index]).Url = Url then
        Pending := TPendingLookup(FPending[Index]);
  finally
    LeaveCriticalSection(FLock);
  end;
  if Pending = nil then
    Exit;
  { The answer is waited for only when memory had nothing: Deliver
    signals it under the lock while the lookup is in the list. }
  if not Result then
    RTLEventWaitFor(Pending.Signal, AnswerWait);
  EnterCriticalSection(FLock);
  try
    FPending.Remove(Pending);
    Entry := Pending.Entry;
  finally
    LeaveCriticalSection(FLock);
  end;
  Pending.Free;
  if Result then
    Exit;
  Result := DecodeCodeEntry(Entry, Url, Digest, Bytes);
  if Result then
    FMemory.Store(Url, Digest, Bytes);
end;

procedure TContentScriptCodeStore.Store(const Url, Digest: string; const Bytes: TBytes);
begin
  FMemory.Store(Url, Digest, Bytes);
  FConnection.Send(IpcScriptCodeSave, 0, EncodeScriptCodeSave(Url, Digest, Bytes));
end;

procedure TContentScriptCodeStore.Clear;
begin
  FMemory.Clear;
end;

end.
