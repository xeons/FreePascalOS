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
  webbrowse --missing FILE: every property a page's scripts looked for on
  a platform object and did not find - a [[Get]] answering undefined or
  an `in` / undeclared global answering false on the window, a wrapper
  (navigator, document, an element ...) or an interface's prototype
  (Element.prototype) - with how often and the script place that first
  looked, and the errors the engine itself threw, written to FILE when
  the run ends. Ordinary script objects are left out: their misses are
  the page's own business. A list of the features a site probes and the
  engine lacks.

  webbrowse --reads FILE: the same for every property read on a platform
  object (the first read of each; reads an inline cache answers are not
  seen): what a site looks at, to compare with another browser.
}
unit WebBrowse.MissingProperties;

{$mode objfpc}
{$H+}

interface

procedure InstallMissingPropertyLog(const FileName: string);
procedure InstallPropertyReadLog(const FileName: string);
{ Writes the lists (sorted by name) to the files named at installation. }
procedure WriteMissingPropertyLog;

implementation

uses
  SysUtils,
  Classes,
  Js.Values,
  Js.Objects,
  Js.Functions,
  Js.Conversions,
  Js.Shapes,
  Js.Strings,
  Js.Runtime,
  Js.Engine,
  Js.Interpreter,
  Web.Bindings.Context,
  Web.Script.Context,
  Web.Script.PageScripting;

type
  { One property looked for: how often, and where first (the script and
    position of the innermost frame). }
  TMissingProperty = class
  public
    Count: Integer;
    FirstPlace: string;
  end;

  TMissingPropertyRecorder = class
  public
    Counts: TStringList;
    { Errors the engine threw, by kind and message. }
    Errors: TStringList;
    { Properties read, when asked for. }
    Reads: TStringList;
    FileName: string;
    ReadsFileName: string;
    constructor Create;
    destructor Destroy; override;
    procedure PropertyMissing(Realm: TJsRealm; Holder: TJsObject; Key: TJsValue);
    procedure PropertyRead(Realm: TJsRealm; Holder: TJsObject; Key: TJsValue);
    procedure EngineErrorThrown(Realm: TJsRealm; Kind: TJsErrorKind; const Message: string);
  end;

var
  Recorder: TMissingPropertyRecorder;
  PreviousContextStarted: TPageContextStartedHook;

{ The name a platform object goes by, or '' for a script's own object. }
function PlatformObjectName(Realm: TJsRealm; Holder: TJsObject): string;
var
  Slot: Integer;
  Flags: Byte;
  ConstructorValue: TJsValue;
  Chain: TJsObject;
begin
  { The window, or an object of its prototype chain (a lookup reaching
    the exotic named properties object goes on from there). }
  Chain := Realm.GlobalObject;
  while Chain <> nil do
  begin
    if Holder = Chain then
      Exit('window');
    Chain := Chain.Proto;
  end;
  if Holder is TJsHostObject then
  begin
    if TJsHostObject(Holder).HostClass <> nil then
      Exit(TJsHostObject(Holder).HostClass.Name);
    Exit('(host object)');
  end;
  { An interface's prototype: its own constructor is a native function
    (a script class's prototype has a script function there). }
  Holder.PrepareKey(Realm, Realm.ConstructorKey);
  Slot := Holder.Shape.Find(Realm.ConstructorKey, Flags);
  if (Slot < 0) or ((Flags and PropertyAccessor) <> 0) then
    Exit('');
  ConstructorValue := Holder.GetSlot(Slot);
  if not JsIsObject(ConstructorValue) or not (JsAsObject(ConstructorValue) is TJsNativeFunction) then
    Exit('');
  if Holder.Proto = nil then
    Exit('');
  JsAsObject(ConstructorValue).PrepareKey(Realm, Realm.Runtime.Intern('name'));
  Slot := JsAsObject(ConstructorValue).Shape.Find(Realm.Runtime.Intern('name'), Flags);
  if (Slot < 0) or ((Flags and PropertyAccessor) <> 0) or
    not JsIsString(JsAsObject(ConstructorValue).GetSlot(Slot)) then
    Exit('');
  Result := StringToUtf8(Realm.Heap, JsAsString(JsAsObject(ConstructorValue).GetSlot(Slot))) + '.prototype';
  if (Result = '.prototype') or (Result = 'Object.prototype') or (Result = 'Function.prototype') or
    (Result = 'Array.prototype') then
    Result := '';
end;

constructor TMissingPropertyRecorder.Create;
begin
  inherited Create;
  Counts := TStringList.Create;
  Counts.Sorted := True;
  Counts.Duplicates := dupIgnore;
  Errors := TStringList.Create;
  Errors.Sorted := True;
  Errors.Duplicates := dupIgnore;
  Reads := TStringList.Create;
  Reads.Sorted := True;
  Reads.Duplicates := dupIgnore;
end;

destructor TMissingPropertyRecorder.Destroy;
var
  Index: Integer;
begin
  for Index := 0 to Counts.Count - 1 do
    Counts.Objects[Index].Free;
  Counts.Free;
  for Index := 0 to Errors.Count - 1 do
    Errors.Objects[Index].Free;
  Errors.Free;
  for Index := 0 to Reads.Count - 1 do
    Reads.Objects[Index].Free;
  Reads.Free;
  inherited Destroy;
end;

{ The innermost script frame's place ("file:line:column"), '' outside
  script. }
function InnermostScriptPlace(Realm: TJsRealm): string;
var
  Trace: string;
  Start, Finish: Integer;
begin
  Result := '';
  if not (Realm is TJsInterpreterRealm) then
    Exit;
  Trace := TJsInterpreterRealm(Realm).StackTraceText;
  Start := Pos('    at ', Trace);
  if Start = 0 then
    Exit;
  Inc(Start, Length('    at '));
  Finish := Start;
  while (Finish <= Length(Trace)) and (Trace[Finish] <> #10) do
    Inc(Finish);
  Result := Copy(Trace, Start, Finish - Start);
end;

procedure RecordOccurrence(List: TStringList; const Entry: string; Realm: TJsRealm); forward;

{ Names the object and records Key on it in List, with both lookup
  observers off meanwhile (naming the object looks up properties). }
procedure RecordLookup(List: TStringList; Realm: TJsRealm; Holder: TJsObject; Key: TJsValue);
var
  Name: string;
  Missing, Read: TJsPropertyLookupObserver;
begin
  Missing := Realm.MissingPropertyObserver;
  Read := Realm.PropertyReadObserver;
  Realm.MissingPropertyObserver := nil;
  Realm.PropertyReadObserver := nil;
  try
    Name := PlatformObjectName(Realm, Holder);
    if Name <> '' then
      RecordOccurrence(List, Name + '.' + KeyToPascal(Realm, Key), Realm);
  finally
    Realm.MissingPropertyObserver := Missing;
    Realm.PropertyReadObserver := Read;
  end;
end;

procedure TMissingPropertyRecorder.PropertyMissing(Realm: TJsRealm; Holder: TJsObject; Key: TJsValue);
begin
  RecordLookup(Counts, Realm, Holder, Key);
end;

procedure TMissingPropertyRecorder.PropertyRead(Realm: TJsRealm; Holder: TJsObject; Key: TJsValue);
begin
  RecordLookup(Reads, Realm, Holder, Key);
end;

{ Recorded like a missing property: by text, with the first place. }
procedure RecordOccurrence(List: TStringList; const Entry: string; Realm: TJsRealm);
var
  Index: Integer;
  Missing: TMissingProperty;
begin
  Index := List.IndexOf(Entry);
  if Index < 0 then
  begin
    Missing := TMissingProperty.Create;
    Missing.FirstPlace := InnermostScriptPlace(Realm);
    Index := List.AddObject(Entry, Missing);
  end;
  Inc(TMissingProperty(List.Objects[Index]).Count);
end;

procedure TMissingPropertyRecorder.EngineErrorThrown(Realm: TJsRealm; Kind: TJsErrorKind; const Message: string);
const
  KindNames: array[TJsErrorKind] of string = ('Error', 'EvalError', 'RangeError', 'ReferenceError',
    'SyntaxError', 'TypeError', 'URIError', 'AggregateError', 'SuppressedError', 'InternalError');
begin
  RecordOccurrence(Errors, KindNames[Kind] + ': ' + Copy(Message, 1, 160), Realm);
end;

procedure ObserveContext(Context: TBindingContext);
begin
  if Assigned(PreviousContextStarted) then
    PreviousContextStarted(Context);
  if Context is TScriptContext then
  begin
    if Recorder.FileName <> '' then
    begin
      TScriptContext(Context).Engine.Realm.MissingPropertyObserver := @Recorder.PropertyMissing;
      TScriptContext(Context).Engine.Realm.EngineErrorObserver := @Recorder.EngineErrorThrown;
    end;
    if Recorder.ReadsFileName <> '' then
      TScriptContext(Context).Engine.Realm.PropertyReadObserver := @Recorder.PropertyRead;
  end;
end;

procedure InstallRecorder;
begin
  if Recorder <> nil then
    Exit;
  Recorder := TMissingPropertyRecorder.Create;
  PreviousContextStarted := PageContextStartedHook;
  PageContextStartedHook := @ObserveContext;
end;

procedure InstallMissingPropertyLog(const FileName: string);
begin
  InstallRecorder;
  Recorder.FileName := FileName;
end;

procedure InstallPropertyReadLog(const FileName: string);
begin
  InstallRecorder;
  Recorder.ReadsFileName := FileName;
end;

procedure WriteOccurrences(List: TStringList; Output: TStringList);
var
  Index: Integer;
begin
  for Index := 0 to List.Count - 1 do
    Output.Add(Format('%8d %s  (first at %s)', [TMissingProperty(List.Objects[Index]).Count, List[Index],
      TMissingProperty(List.Objects[Index]).FirstPlace]));
end;

procedure WriteMissingPropertyLog;
var
  Output: TStringList;
begin
  if Recorder = nil then
    Exit;
  Output := TStringList.Create;
  try
    if Recorder.FileName <> '' then
    begin
      WriteOccurrences(Recorder.Counts, Output);
      Output.Add('');
      Output.Add('errors the engine threw:');
      WriteOccurrences(Recorder.Errors, Output);
      Output.SaveToFile(Recorder.FileName);
    end;
    if Recorder.ReadsFileName <> '' then
    begin
      Output.Clear;
      WriteOccurrences(Recorder.Reads, Output);
      Output.SaveToFile(Recorder.ReadsFileName);
    end;
  finally
    Output.Free;
  end;
end;

end.
