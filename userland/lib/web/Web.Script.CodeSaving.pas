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
  Writing the code cache: a script that ran from a preparation with a
  code store (Web.Script.Preparations) has its code kept by the engine;
  a while after it ran - when the page has called the functions its
  start needs, so they are compiled and are kept too, as Firefox waits
  for a page's load before encoding its scripts' bytecode - the page's
  saver writes the code out to the store and lets it go. A script that
  ran from the cache is written again only when more of its functions
  were compiled since. A document that stops writes its scripts then,
  before its engine goes.
}
unit Web.Script.CodeSaving;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  Js.Engine,
  Web.Bindings.Context,
  Web.EventLoop,
  Web.EventLoop.Tasks,
  Web.Script.CodeCache;

var
  { From a script's run to its code being written (milliseconds). }
  ScriptCodeSaveDelay: Double = 5000;

type
  TScriptCodeSaver = class
  private
    FLoop: TEventLoop;
    FSaves: TList;
    FScheduled: Boolean;
    procedure Schedule;
    procedure Save(Index: Integer);
  public
    constructor Create(Loop: TEventLoop);
    destructor Destroy; override;
    { Engine (Context's) kept a script's code as Handle: write it to
      Store a while from now. UsedCache: it ran from the cache with
      CompiledCount functions compiled. }
    procedure Add(Context: TBindingContext; Engine: TJsEngine; Handle: Integer; Store: TScriptCodeStore;
      const Url, Digest: string; UsedCache: Boolean; CompiledCount: Integer);
    { Writes the saves that are due (the saver's task). }
    procedure SaveDue;
    { Writes the saves of Context and of its frames' windows now (it is
      stopping or going). }
    procedure SaveContext(Context: TBindingContext);
    { Writes every save now; the loop is going. }
    procedure Shutdown;
  end;

implementation

uses
  SysUtils;

type
  TScriptCodeSave = class
  public
    Context: TBindingContext;
    Engine: TJsEngine;
    Handle: Integer;
    Store: TScriptCodeStore;
    Url: string;
    Digest: string;
    UsedCache: Boolean;
    CompiledCount: Integer;
    Due: Double;
  end;

  TSaveTask = class(TWebTask)
  private
    FSaver: TScriptCodeSaver;
  public
    constructor Create(Saver: TScriptCodeSaver);
    procedure Run; override;
  end;

constructor TSaveTask.Create(Saver: TScriptCodeSaver);
begin
  inherited Create;
  FSaver := Saver;
  Source := TaskSourceTimer;
  Group := Saver;
end;

procedure TSaveTask.Run;
begin
  FSaver.FScheduled := False;
  FSaver.SaveDue;
end;

constructor TScriptCodeSaver.Create(Loop: TEventLoop);
begin
  inherited Create;
  FLoop := Loop;
  FSaves := TList.Create;
end;

destructor TScriptCodeSaver.Destroy;
begin
  Shutdown;
  FSaves.Free;
  inherited Destroy;
end;

procedure TScriptCodeSaver.Schedule;
var
  Index: Integer;
  Earliest: Double;
begin
  if FScheduled or (FLoop = nil) or (FSaves.Count = 0) then
    Exit;
  Earliest := TScriptCodeSave(FSaves[0]).Due;
  for Index := 1 to FSaves.Count - 1 do
    if TScriptCodeSave(FSaves[Index]).Due < Earliest then
      Earliest := TScriptCodeSave(FSaves[Index]).Due;
  FLoop.ScheduleTask(TSaveTask.Create(Self), Earliest - FLoop.Now);
  FScheduled := True;
end;

procedure TScriptCodeSaver.Add(Context: TBindingContext; Engine: TJsEngine; Handle: Integer; Store: TScriptCodeStore;
  const Url, Digest: string; UsedCache: Boolean; CompiledCount: Integer);
var
  Entry: TScriptCodeSave;
begin
  if (FLoop = nil) or (Store = nil) or (Digest = '') then
  begin
    Engine.ReleaseKeptScript(Handle);
    Exit;
  end;
  Entry := TScriptCodeSave.Create;
  Entry.Context := Context;
  Entry.Engine := Engine;
  Entry.Handle := Handle;
  Entry.Store := Store;
  Entry.Url := Url;
  Entry.Digest := Digest;
  Entry.UsedCache := UsedCache;
  Entry.CompiledCount := CompiledCount;
  Entry.Due := FLoop.Now + ScriptCodeSaveDelay;
  FSaves.Add(Entry);
  Schedule;
end;

procedure TScriptCodeSaver.Save(Index: Integer);
var
  Entry: TScriptCodeSave;
  Bytes: TBytes;
  Count: Integer;
begin
  Entry := TScriptCodeSave(FSaves[Index]);
  FSaves.Delete(Index);
  try
    if Entry.Engine.SerializeKeptScript(Entry.Handle, Bytes, Count) and
      not (Entry.UsedCache and (Count <= Entry.CompiledCount)) then
    begin
      Entry.Store.Store(Entry.Url, Entry.Digest, Bytes);
      InterLockedIncrement(ScriptCodeWrites);
    end;
  finally
    Entry.Engine.ReleaseKeptScript(Entry.Handle);
    Entry.Free;
  end;
end;

procedure TScriptCodeSaver.SaveDue;
var
  Index: Integer;
  Moment: Double;
begin
  if FLoop = nil then
    Exit;
  Moment := FLoop.Now;
  for Index := FSaves.Count - 1 downto 0 do
    if TScriptCodeSave(FSaves[Index]).Due <= Moment then
      Save(Index);
  Schedule;
end;

procedure TScriptCodeSaver.SaveContext(Context: TBindingContext);
var
  Index: Integer;
  Inside: TBindingContext;
begin
  for Index := FSaves.Count - 1 downto 0 do
  begin
    Inside := TScriptCodeSave(FSaves[Index]).Context;
    while (Inside <> nil) and (Inside <> Context) do
      Inside := Inside.ParentContext;
    if Inside <> nil then
      Save(Index);
  end;
end;

procedure TScriptCodeSaver.Shutdown;
begin
  while FSaves.Count > 0 do
    Save(FSaves.Count - 1);
  if FLoop <> nil then
    FLoop.DiscardTasks(Self);
  FScheduled := False;
  FLoop := nil;
end;

end.
