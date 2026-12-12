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
  Big classic scripts parsed on a thread of their own while the page
  thread goes on (Js.PreparedScripts), as Firefox compiles scripts off
  the main thread: when an external script's source has come, the page's
  executor starts a TScriptPreparation for it (Web.Loading.Scripts'
  PrepareClassicScript); the script waits, the page thread runs other
  tasks, and when the parse is done a task tells the scheduler the
  script is ready. Running it then compiles the tree that was made
  (TJsEngine.EvaluatePrepared).

  With a code cache (Web.Script.CodeCache's ScriptCodeStore), the
  thread first digests the text and looks the script up: on a hit it
  only decodes the text, and the engine makes the code from the kept
  bytes instead of compiling. Either way the engine keeps the code it
  ran, for Web.Script.CodeSaving to write out later.

  The thread touches only its own text and tree and posts one task to
  the page's loop. The preparation belongs to the pending script, and
  freeing it waits for its thread; the task finds it by number, so a
  script freed meanwhile is simply not found.
}
unit Web.Script.Preparations;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  Js.PreparedScripts,
  Web.EventLoop,
  Web.Loading.Scripts,
  Web.Script.CodeCache;

const
  { Smaller scripts parse in less time than a thread takes to start. }
  MinimumPreparedScriptLength = 48 * 1024;

type
  TScriptPreparation = class
  private
    FNumber: QWord;
    FScript: TPendingScript;
    FPrepared: TJsPreparedScript;
    FThread: TThread;
    FLoop: TEventLoop;
    FOnPrepared: TScriptPreparedEvent;
    FStore: TScriptCodeStore;
    FUrl: string;
    FDigest: string;
  public
    { Starts parsing Script's source; OnPrepared(Script) comes in a task
      of Loop when it is done. }
    constructor Create(Loop: TEventLoop; Script: TPendingScript; OnPrepared: TScriptPreparedEvent);
    destructor Destroy; override;
    property Prepared: TJsPreparedScript read FPrepared;
    { The code cache the script is kept in (nil: none), and its keys. }
    property Store: TScriptCodeStore read FStore;
    property Url: string read FUrl;
    property Digest: string read FDigest;
  end;

{ Starts a preparation for Script when it is worth one (kept in
  Script.Preparation); False when the script should run as it is. }
function StartScriptPreparation(Loop: TEventLoop; Script: TPendingScript; OnPrepared: TScriptPreparedEvent): Boolean;
{ The parsed script of a pending script, nil when it has none. }
function PreparedScriptOf(Script: TPendingScript): TJsPreparedScript;
{ The preparation of a pending script, nil when it has none. }
function PreparationOf(Script: TPendingScript): TScriptPreparation;

implementation

uses
  SysUtils,
  Url.Records,
  Web.EventLoop.Tasks;

const
  { The parser recurses per nesting level of the source. }
  PreparationStackSize = 16 * 1024 * 1024;

type
  TPreparationThread = class(TThread)
  private
    FPreparation: TScriptPreparation;
  protected
    procedure Execute; override;
  public
    constructor Create(Preparation: TScriptPreparation);
  end;

  TPreparationDone = class
  public
    Number: QWord;
  end;

  TPreparationNotifier = class
  public
    procedure Deliver(Data: TObject);
  end;

var
  { The live preparations, found by number (the pages' threads). }
  Preparations: TList;
  PreparationsLock: TRTLCriticalSection;
  NextNumber: QWord = 0;
  Notifier: TPreparationNotifier;

constructor TPreparationThread.Create(Preparation: TScriptPreparation);
begin
  FPreparation := Preparation;
  inherited Create(True, PreparationStackSize);
end;

procedure TPreparationThread.Execute;
var
  Done: TPreparationDone;
  Bytes: TBytes;
begin
  if FPreparation.FStore <> nil then
  begin
    FPreparation.FDigest := ScriptTextDigest(FPreparation.FPrepared.Utf8Source);
    if FPreparation.FStore.Lookup(FPreparation.FUrl, FPreparation.FDigest, Bytes) then
      FPreparation.FPrepared.CachedCode := Bytes;
  end;
  FPreparation.FPrepared.Prepare;
  Done := TPreparationDone.Create;
  Done.Number := FPreparation.FNumber;
  FPreparation.FLoop.PostMethod(@Notifier.Deliver, Done, TaskSourceNetworking, nil);
end;

procedure TPreparationNotifier.Deliver(Data: TObject);
var
  Number: QWord;
  Index: Integer;
  Found: TScriptPreparation;
begin
  Number := TPreparationDone(Data).Number;
  Found := nil;
  EnterCriticalSection(PreparationsLock);
  try
    for Index := 0 to Preparations.Count - 1 do
      if TScriptPreparation(Preparations[Index]).FNumber = Number then
        Found := TScriptPreparation(Preparations[Index]);
  finally
    LeaveCriticalSection(PreparationsLock);
  end;
  { Found belongs to this page thread's pages, so nothing frees it
    while it is told. }
  if (Found <> nil) and Assigned(Found.FOnPrepared) then
    Found.FOnPrepared(Found.FScript);
end;

constructor TScriptPreparation.Create(Loop: TEventLoop; Script: TPendingScript; OnPrepared: TScriptPreparedEvent);
begin
  inherited Create;
  FLoop := Loop;
  FScript := Script;
  FOnPrepared := OnPrepared;
  FPrepared := TJsPreparedScript.Create(Script.Source);
  FStore := ScriptCodeStore;
  if FStore <> nil then
  begin
    FUrl := SerializeUrl(Script.Url, True);
    FPrepared.KeepCode := True;
    FStore.Prefetch(FUrl);
  end;
  EnterCriticalSection(PreparationsLock);
  try
    Inc(NextNumber);
    FNumber := NextNumber;
    Preparations.Add(Self);
  finally
    LeaveCriticalSection(PreparationsLock);
  end;
  FThread := TPreparationThread.Create(Self);
  FThread.Start;
end;

destructor TScriptPreparation.Destroy;
begin
  EnterCriticalSection(PreparationsLock);
  try
    Preparations.Remove(Self);
  finally
    LeaveCriticalSection(PreparationsLock);
  end;
  if FThread <> nil then
  begin
    FThread.WaitFor;
    FThread.Free;
  end;
  FPrepared.Free;
  inherited Destroy;
end;

function StartScriptPreparation(Loop: TEventLoop; Script: TPendingScript; OnPrepared: TScriptPreparedEvent): Boolean;
begin
  Result := False;
  if (Loop = nil) or (Length(Script.Source) < MinimumPreparedScriptLength) or (Script.Preparation <> nil) then
    Exit;
  try
    Script.Preparation := TScriptPreparation.Create(Loop, Script, OnPrepared);
    Result := True;
  except
    { No thread to be had: the script is parsed when it runs. }
    FreeAndNil(Script.Preparation);
  end;
end;

function PreparedScriptOf(Script: TPendingScript): TJsPreparedScript;
begin
  Result := nil;
  if Script.Preparation is TScriptPreparation then
    Result := TScriptPreparation(Script.Preparation).Prepared;
end;

function PreparationOf(Script: TPendingScript): TScriptPreparation;
begin
  Result := nil;
  if Script.Preparation is TScriptPreparation then
    Result := TScriptPreparation(Script.Preparation);
end;

initialization
  InitCriticalSection(PreparationsLock);
  Preparations := TList.Create;
  Notifier := TPreparationNotifier.Create;
finalization
  Notifier.Free;
  Preparations.Free;
  DoneCriticalSection(PreparationsLock);
end.
