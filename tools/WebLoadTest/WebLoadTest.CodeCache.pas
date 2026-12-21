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
  The code cache's page side (Web.Script.CodeCache, CodeSaving,
  Preparations): the memory store's entries and eviction, entries
  checked on the way in (cut, changed, of another build, URL or text),
  the folder store's files, budget and clearing; and pages: a big
  script's code written by the saver after it ran, the next load
  running from it (a function left lazy compiling from its stub on that
  load), and bytes that do not read or a script whose text changed
  compiled from the text as before.
}
unit WebLoadTest.CodeCache;

{$mode objfpc}
{$H+}

interface

procedure RunCodeCacheTests;

implementation

uses
  SysUtils,
  TestChecks,
  Web.Dom,
  Web.Loading.Contexts,
  Web.Loading.ResourceSink,
  Web.Navigation.Navigables,
  Web.Script.PageScripting,
  Web.Script.CodeCache,
  Web.Script.CodeSaving,
  WebLoadTest.Server;

function BytesOf(const Text: string): TBytes;
begin
  Result := nil;
  SetLength(Result, Length(Text));
  if Text <> '' then
    Move(Text[1], Result[0], Length(Text));
end;

procedure CheckMemoryStore;
var
  Store: TMemoryScriptCodeStore;
  Bytes: TBytes;
begin
  Store := TMemoryScriptCodeStore.Create(100);
  try
    Store.Store('https://a.test/a.js', 'da', BytesOf(StringOfChar('a', 60)));
    Store.Store('https://a.test/b.js', 'db', BytesOf(StringOfChar('b', 30)));
    Check(Store.Lookup('https://a.test/a.js', 'da', Bytes) and (Length(Bytes) = 60),
      'code cache: the memory store finds an entry');
    Check(not Store.Lookup('https://a.test/a.js', 'other', Bytes), 'code cache: another text''s digest misses');
    Store.Store('https://a.test/c.js', 'dc', BytesOf(StringOfChar('c', 30)));
    Check(Store.Lookup('https://a.test/a.js', 'da', Bytes) and Store.Lookup('https://a.test/c.js', 'dc', Bytes) and
      not Store.Lookup('https://a.test/b.js', 'db', Bytes) and (Store.Size = 90),
      'code cache: past its budget the least recently used entry goes');
    Store.Store('https://a.test/a.js', 'da2', BytesOf('new'));
    Check(not Store.Lookup('https://a.test/a.js', 'da', Bytes) and Store.Lookup('https://a.test/a.js', 'da2', Bytes) and
      (Store.Count = 2), 'code cache: one entry per URL, the new text''s replacing the old');
    Store.Store('https://a.test/big.js', 'dx', BytesOf(StringOfChar('x', 200)));
    Check(not Store.Holds('https://a.test/big.js') and (Store.Count = 2), 'code cache: bytes over the budget are not kept');
    Store.Clear;
    Check((Store.Count = 0) and (Store.Size = 0), 'code cache: the memory store clears');
  finally
    Store.Free;
  end;
end;

procedure CheckEntries;
const
  Url = 'https://e.test/app.js';
  Digest = '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
var
  Payload, Entry, Changed, Bytes: TBytes;
begin
  Payload := BytesOf('compiled code bytes');
  Entry := EncodeCodeEntry(Url, Digest, Payload);
  Check(DecodeCodeEntry(Entry, Url, Digest, Bytes) and (Length(Bytes) = Length(Payload)) and
    CompareMem(@Bytes[0], @Payload[0], Length(Payload)), 'code cache: an entry reads back');
  Check(not DecodeCodeEntry(Entry, 'https://e.test/other.js', Digest, Bytes),
    'code cache: an entry of another URL is refused');
  Check(not DecodeCodeEntry(Entry, Url, StringOfChar('f', 64), Bytes), 'code cache: an entry of another text is refused');
  Changed := Copy(Entry);
  Changed[High(Changed)] := Changed[High(Changed)] xor $40;
  Check(not DecodeCodeEntry(Changed, Url, Digest, Bytes), 'code cache: changed bytes fail the checksum');
  Changed := Copy(Entry, 0, Length(Entry) - 1);
  Check(not DecodeCodeEntry(Changed, Url, Digest, Bytes), 'code cache: an entry cut short is refused');
  { The identity: the second field, after the magic's. }
  Changed := Copy(Entry);
  Changed[4 + 14 + 4 + 2] := Changed[4 + 14 + 4 + 2] xor 1;
  Check(not DecodeCodeEntry(Changed, Url, Digest, Bytes), 'code cache: an entry of another engine build is refused');
  Check(not DecodeCodeEntry(nil, Url, Digest, Bytes) and not DecodeCodeEntry(BytesOf('garbage'), Url, Digest, Bytes),
    'code cache: no entry and garbage are misses');
end;

procedure CheckFolderStore;
var
  Folder: string;
  Store: TFolderScriptCodeStore;
  Bytes, Entry: TBytes;
  Search: TSearchRec;
  Files: Integer;
begin
  Folder := IncludeTrailingPathDelimiter(GetTempDir(False)) + 'webloadtest-codecache-' + IntToStr(GetProcessID);
  Store := TFolderScriptCodeStore.Create(Folder, 3000);
  try
    Store.Store('https://f.test/a.js', StringOfChar('a', 64), BytesOf(StringOfChar('a', 1000)));
    Check(Store.Lookup('https://f.test/a.js', StringOfChar('a', 64), Bytes) and (Length(Bytes) = 1000),
      'code cache: the folder store keeps an entry in a file');
    Check(not Store.Lookup('https://f.test/a.js', StringOfChar('b', 64), Bytes),
      'code cache: the folder store misses another text');
    Entry := Store.ReadEntry('https://f.test/a.js');
    Entry[Length(Entry) - 10] := Entry[Length(Entry) - 10] xor 1;
    Store.WriteEntry('https://f.test/a.js', Entry);
    Check(not Store.Lookup('https://f.test/a.js', StringOfChar('a', 64), Bytes),
      'code cache: a changed file is a miss');
    Store.Store('https://f.test/b.js', StringOfChar('b', 64), BytesOf(StringOfChar('b', 1000)));
    { File times are kept to two seconds. }
    Sleep(2100);
    Store.Store('https://f.test/c.js', StringOfChar('c', 64), BytesOf(StringOfChar('c', 1000)));
    { File times are kept to two seconds. }
    Sleep(2100);
    Store.Store('https://f.test/d.js', StringOfChar('d', 64), BytesOf(StringOfChar('d', 1000)));
    Check(not Store.Lookup('https://f.test/b.js', StringOfChar('b', 64), Bytes) and
      Store.Lookup('https://f.test/d.js', StringOfChar('d', 64), Bytes),
      'code cache: past its budget the folder store drops its oldest files');
    Store.Clear;
    Files := 0;
    if FindFirst(IncludeTrailingPathDelimiter(Folder) + '*', faAnyFile, Search) = 0 then
    begin
      repeat
        if (Search.Name <> '.') and (Search.Name <> '..') then
          Inc(Files);
      until FindNext(Search) <> 0;
      FindClose(Search);
    end;
    Check(Files = 0, 'code cache: the folder store clears (' + IntToStr(Files) + ' files left)');
  finally
    Store.Free;
    RemoveDir(Folder);
  end;
end;

type
  TCacheConditions = class
  public
    Navigable: TNavigable;
    Wanted: string;
    Writes: LongInt;
    function Loaded: Boolean;
    function Written: Boolean;
  end;

function TCacheConditions.Loaded: Boolean;
begin
  Result := (Navigable.ActiveDocument <> nil) and (Navigable.State = LoadingComplete) and
    (Navigable.ActiveDocument.Title = Wanted);
end;

function TCacheConditions.Written: Boolean;
begin
  Result := ScriptCodeWrites > Writes;
end;

function TitleOf(Navigable: TNavigable): string;
begin
  if Navigable.ActiveDocument = nil then
    Result := '(no document)'
  else
    Result := Navigable.ActiveDocument.Title;
end;

{ A script of more than 48 KiB (prepared on a thread): a function run
  on every load, one only on the second page, and filler functions left
  lazy. }
function BigScript(const Mark: string): string;
var
  Index: Integer;
begin
  Result := 'function twice(n) { var total = 0; for (var i = 0; i < 2; i++) total += n; return total; }' + #10 +
    'function secondOnly(text) { var parts = []; for (var i = 0; i < text.length; i++) parts.push(text[i]); ' +
    'return parts.join("-"); }' + #10;
  for Index := 1 to 700 do
    Result := Result + 'function filler' + IntToStr(Index) + '(a, b) { var c = a * ' + IntToStr(Index) +
      '; return { sum: a + b + c, text: "filler" + c }; }' + #10;
  Result := Result + 'document.title = "' + Mark + ' " + twice(21) + (location.pathname == "/second.html" ? ' +
    '" " + secondOnly("ab") : "");' + #10;
end;

procedure CheckPageCodeCache;
var
  Environment: TTestEnvironment;
  Conditions: TCacheConditions;
  Sink: TNullResourceSink;
  Navigable: TNavigable;
  Executor: TPageScriptExecutor;
  Store: TMemoryScriptCodeStore;
  Route: TTestRoute;
  Uses_: LongInt;
  Bytes: TBytes;
  Text: string;
  SavedDelay: Double;
begin
  Environment := TTestEnvironment.Create;
  Conditions := TCacheConditions.Create;
  Sink := TNullResourceSink.Create;
  Store := TMemoryScriptCodeStore.Create(DefaultScriptCodeMemoryBudget);
  ScriptCodeStore := Store;
  SavedDelay := ScriptCodeSaveDelay;
  ScriptCodeSaveDelay := 50;
  Navigable := TNavigable.Create(Environment.Fetcher, Sink, DefaultLoadingSettings);
  Executor := TPageScriptExecutor.Create(Navigable);
  Navigable.Executor := Executor;
  Conditions.Navigable := Navigable;
  try
    Text := BigScript('first');
    Check(Length(Text) > 48 * 1024, 'code cache: the test script is big enough to be prepared');
    Route := Environment.Site.AddRoute('c.test/big.js', 200, 'Content-Type: text/javascript|Cache-Control: no-store',
      Text);
    Environment.Site.AddRoute('c.test/first.html', 200, 'Content-Type: text/html|Cache-Control: no-store',
      '<!doctype html><title>x</title><script src="big.js"></script>');
    Environment.Site.AddRoute('c.test/second.html', 200, 'Content-Type: text/html|Cache-Control: no-store',
      '<!doctype html><title>x</title><script src="big.js"></script>');

    Conditions.Writes := ScriptCodeWrites;
    Uses_ := ScriptCodeUses;
    Conditions.Wanted := 'first 42';
    Navigable.NavigateTo('https://c.test/first.html');
    Check(Environment.RunUntil(@Conditions.Loaded), 'code cache: the page ran its big script');
    Check(Environment.RunUntil(@Conditions.Written), 'code cache: the saver wrote the script''s code after it ran');
    Check(Store.Lookup('https://c.test/big.js', ScriptTextDigest(Text), Bytes) and (Length(Bytes) > 0),
      'code cache: the store holds it by URL and the text''s digest');
    Check(ScriptCodeUses = Uses_, 'code cache: the first load compiled the script');

    Conditions.Writes := ScriptCodeWrites;
    Conditions.Wanted := 'first 42 a-b';
    Navigable.NavigateTo('https://c.test/second.html');
    Check(Environment.RunUntil(@Conditions.Loaded),
      'code cache: the next load runs from the cached code, a function left lazy compiling from its stub (' +
      TitleOf(Navigable) + ')');
    Check(ScriptCodeUses = Uses_ + 1, 'code cache: the next load used the cache');
    { More functions were compiled: written again. }
    Check(Environment.RunUntil(@Conditions.Written), 'code cache: code with more compiled functions is written again');

    Store.Store('https://c.test/big.js', ScriptTextDigest(Text), Copy(Bytes, 0, Length(Bytes) - 7));
    Uses_ := ScriptCodeUses;
    Conditions.Wanted := 'first 42';
    Navigable.NavigateTo('https://c.test/first.html');
    Check(Environment.RunUntil(@Conditions.Loaded) and (ScriptCodeUses = Uses_),
      'code cache: bytes that do not read are refused and the script is compiled from its text');

    Text := BigScript('changed');
    Route.Body := Text;
    Conditions.Wanted := 'changed 42 a-b';
    Navigable.NavigateTo('https://c.test/second.html');
    Check(Environment.RunUntil(@Conditions.Loaded) and (ScriptCodeUses = Uses_),
      'code cache: a script whose text changed is compiled again (' + TitleOf(Navigable) + ')');
  finally
    Navigable.Free;
    Executor.Free;
    ScriptCodeStore := nil;
    ScriptCodeSaveDelay := SavedDelay;
    Store.Free;
    Sink.Free;
    Conditions.Free;
    Environment.Free;
  end;
end;

procedure RunCodeCacheTests;
begin
  CheckMemoryStore;
  CheckEntries;
  CheckFolderStore;
  CheckPageCodeCache;
end;

end.
