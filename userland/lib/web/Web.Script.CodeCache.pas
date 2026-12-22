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
  Where the code cache keeps compiled scripts (Js.CodeSerialization's
  bytes), as Firefox keeps a script's bytecode with its cache entry: one
  entry per script URL, holding the SHA-256 of the text it was compiled
  from, so a script whose text changed is compiled again, and only for
  the engine build that wrote it (the bytes' identity).

  The embedder sets ScriptCodeStore before pages load (nil: no code
  cache):
  - TMemoryScriptCodeStore keeps the bytes for the process;
  - TFolderScriptCodeStore keeps entries in files (webbrowse
    --script-cache, and the browser process's profile, where an entry's
    key also names the site of the process that wrote it);
  - the content process's store (WebContent.ScriptCode) keeps them in
    memory and asks the browser process for the rest (its sandbox
    writes no files).

  An entry (EncodeCodeEntry) is a header - magic, the engine's identity,
  the URL, the text's digest, the length and SHA-256 of the bytes - and
  the bytes. DecodeCodeEntry checks all of it against what the reader
  expects, and anything that does not match is a miss: bytes cut short,
  changed, of another build or of another text never reach the engine.
  Lookups come from the preparation threads (Web.Script.Preparations)
  and stores from the pages' threads: the stores lock.
}
unit Web.Script.CodeCache;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  SysUtils;

type
  TScriptCodeStore = class
  public
    { A script at Url is about to be looked up (the page's thread): a
      store that asks elsewhere starts asking. }
    procedure Prefetch(const Url: string); virtual;
    { The bytes kept for the script at Url whose text has Digest (any
      thread). }
    function Lookup(const Url, Digest: string; out Bytes: TBytes): Boolean; virtual; abstract;
    procedure Store(const Url, Digest: string; const Bytes: TBytes); virtual; abstract;
    { Forgets every entry. }
    procedure Clear; virtual; abstract;
  end;

  { Kept in memory, one entry per URL, the least recently used going
    past Budget bytes. }
  TMemoryScriptCodeStore = class(TScriptCodeStore)
  private
    FLock: TRTLCriticalSection;
    FEntries: TList;
    FBudget: Int64;
    FSize: Int64;
    FClock: QWord;
    function IndexOf(const Url: string): Integer;
    function GetCount: Integer;
    function GetSize: Int64;
  public
    constructor Create(Budget: Int64);
    destructor Destroy; override;
    function Lookup(const Url, Digest: string; out Bytes: TBytes): Boolean; override;
    procedure Store(const Url, Digest: string; const Bytes: TBytes); override;
    procedure Clear; override;
    { Whether an entry for Url is kept (of any text). }
    function Holds(const Url: string): Boolean;
    property Count: Integer read GetCount;
    property Size: Int64 read GetSize;
  end;

  { Kept in files of Directory (made when missing), a file per key, the
    oldest going past Budget bytes. }
  TFolderScriptCodeStore = class(TScriptCodeStore)
  private
    FDirectory: string;
    FBudget: Int64;
    FLock: TRTLCriticalSection;
    FWriteNumber: QWord;
    function FileOf(const Key: string): string;
    procedure Trim;
  public
    constructor Create(const Directory: string; Budget: Int64 = High(Int64));
    destructor Destroy; override;
    { Keyed by the URL. }
    function Lookup(const Url, Digest: string; out Bytes: TBytes): Boolean; override;
    procedure Store(const Url, Digest: string; const Bytes: TBytes); override;
    procedure Clear; override;
    { The entry kept as Key, whole (nil: none); the reader checks it
      (DecodeCodeEntry). }
    function ReadEntry(const Key: string): TBytes;
    { Keeps Entry as Key (written whole, then renamed into place). }
    procedure WriteEntry(const Key: string; const Entry: TBytes);
    property Directory: string read FDirectory;
  end;

const
  DefaultScriptCodeMemoryBudget = 64 * 1024 * 1024;
  { The most one entry's bytes may be. }
  MaximumScriptCodeBytes = 128 * 1024 * 1024;

var
  { The process's code cache (the embedder's; nil: none). }
  ScriptCodeStore: TScriptCodeStore = nil;
  { Scripts that ran from the code cache, and entries written (the
    pages' threads count them; for tests and measurements). }
  ScriptCodeUses: LongInt = 0;
  ScriptCodeWrites: LongInt = 0;

{ The digest a script's text is kept by: SHA-256, in hexadecimal. }
function ScriptTextDigest(const Text: string): string;
{ An entry: the header and Bytes. }
function EncodeCodeEntry(const Url, Digest: string; const Bytes: TBytes): TBytes;
{ The bytes of Entry when it is whole, of this engine build and for the
  script at Url whose text has Digest. }
function DecodeCodeEntry(const Entry: TBytes; const Url, Digest: string; out Bytes: TBytes): Boolean;

implementation

uses
  Crypto.Digests,
  Js.CodeSerialization;

const
  EntryMagic = 'FPJSCODECACHE2';
  { A header field longer than this is not one of ours. }
  MaximumHeaderText = 64 * 1024;
  EntryExtension = '.jscode';

type
  TMemoryEntry = class
  public
    Url: string;
    Digest: string;
    Bytes: TBytes;
    LastUse: QWord;
  end;

function ScriptTextDigest(const Text: string): string;
var
  Output: TDigestOutput;
begin
  ComputeDigest(DigestSha256, PByte(PChar(Text)), Length(Text), Output);
  Result := HexText(@Output[0], 32);
end;

function BytesDigest(Data: PByte; Count: SizeInt): string;
var
  Output: TDigestOutput;
begin
  ComputeDigest(DigestSha256, Data, Count, Output);
  Result := HexText(@Output[0], 32);
end;

procedure TScriptCodeStore.Prefetch(const Url: string);
begin
end;

{ Entries }

procedure PutField(var Entry: TBytes; var Position: SizeInt; const Text: string);
var
  Size: LongWord;
begin
  Size := NtoLE(LongWord(Length(Text)));
  Move(Size, Entry[Position], SizeOf(Size));
  Inc(Position, SizeOf(Size));
  if Text <> '' then
    Move(Text[1], Entry[Position], Length(Text));
  Inc(Position, Length(Text));
end;

function TakeField(const Entry: TBytes; var Position: SizeInt; out Text: string): Boolean;
var
  Size: LongWord;
begin
  Text := '';
  Result := False;
  if Length(Entry) - Position < SizeOf(Size) then
    Exit;
  Move(Entry[Position], Size, SizeOf(Size));
  Inc(Position, SizeOf(Size));
  Size := LEtoN(Size);
  if (Size > MaximumHeaderText) or (Size > Length(Entry) - Position) then
    Exit;
  SetLength(Text, Size);
  if Size > 0 then
    Move(Entry[Position], Text[1], Size);
  Inc(Position, Size);
  Result := True;
end;

function EncodeCodeEntry(const Url, Digest: string; const Bytes: TBytes): TBytes;
var
  Fields: array[0..5] of string;
  Index: Integer;
  Size, Position: SizeInt;
begin
  Fields[0] := EntryMagic;
  Fields[1] := CodeCacheIdentity;
  Fields[2] := Url;
  Fields[3] := Digest;
  Fields[4] := IntToStr(Length(Bytes));
  Fields[5] := BytesDigest(PByte(Bytes), Length(Bytes));
  Size := Length(Bytes);
  for Index := 0 to High(Fields) do
    Inc(Size, 4 + Length(Fields[Index]));
  Result := nil;
  SetLength(Result, Size);
  Position := 0;
  for Index := 0 to High(Fields) do
    PutField(Result, Position, Fields[Index]);
  if Length(Bytes) > 0 then
    Move(Bytes[0], Result[Position], Length(Bytes));
end;

function DecodeCodeEntry(const Entry: TBytes; const Url, Digest: string; out Bytes: TBytes): Boolean;
var
  Position: SizeInt;
  Magic, Identity, KeptUrl, KeptDigest, KeptLength, Checksum: string;
  Size: Int64;
begin
  Result := False;
  Bytes := nil;
  Position := 0;
  if not TakeField(Entry, Position, Magic) or (Magic <> EntryMagic) or not TakeField(Entry, Position, Identity) or
    (Identity <> CodeCacheIdentity) or not TakeField(Entry, Position, KeptUrl) or (KeptUrl <> Url) or
    not TakeField(Entry, Position, KeptDigest) or (KeptDigest <> Digest) or
    not TakeField(Entry, Position, KeptLength) or not TakeField(Entry, Position, Checksum) then
    Exit;
  Size := StrToInt64Def(KeptLength, -1);
  if (Size <= 0) or (Size > MaximumScriptCodeBytes) or (Size <> Length(Entry) - Position) then
    Exit;
  if BytesDigest(@Entry[Position], Size) <> Checksum then
    Exit;
  Bytes := Copy(Entry, Position, Size);
  Result := True;
end;

{ TMemoryScriptCodeStore }

constructor TMemoryScriptCodeStore.Create(Budget: Int64);
begin
  inherited Create;
  InitCriticalSection(FLock);
  FEntries := TList.Create;
  FBudget := Budget;
end;

destructor TMemoryScriptCodeStore.Destroy;
begin
  Clear;
  FEntries.Free;
  DoneCriticalSection(FLock);
  inherited Destroy;
end;

function TMemoryScriptCodeStore.IndexOf(const Url: string): Integer;
var
  Index: Integer;
begin
  for Index := 0 to FEntries.Count - 1 do
    if TMemoryEntry(FEntries[Index]).Url = Url then
      Exit(Index);
  Result := -1;
end;

function TMemoryScriptCodeStore.Holds(const Url: string): Boolean;
begin
  EnterCriticalSection(FLock);
  try
    Result := IndexOf(Url) >= 0;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TMemoryScriptCodeStore.GetCount: Integer;
begin
  EnterCriticalSection(FLock);
  try
    Result := FEntries.Count;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TMemoryScriptCodeStore.GetSize: Int64;
begin
  EnterCriticalSection(FLock);
  try
    Result := FSize;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TMemoryScriptCodeStore.Lookup(const Url, Digest: string; out Bytes: TBytes): Boolean;
var
  Index: Integer;
  Entry: TMemoryEntry;
begin
  Bytes := nil;
  Result := False;
  EnterCriticalSection(FLock);
  try
    Index := IndexOf(Url);
    if Index < 0 then
      Exit;
    Entry := TMemoryEntry(FEntries[Index]);
    if Entry.Digest <> Digest then
      Exit;
    Inc(FClock);
    Entry.LastUse := FClock;
    Bytes := Entry.Bytes;
    Result := True;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

procedure TMemoryScriptCodeStore.Store(const Url, Digest: string; const Bytes: TBytes);
var
  Index, Oldest: Integer;
  Entry: TMemoryEntry;
begin
  if (Length(Bytes) = 0) or (Length(Bytes) > FBudget) then
    Exit;
  EnterCriticalSection(FLock);
  try
    Index := IndexOf(Url);
    if Index >= 0 then
    begin
      Entry := TMemoryEntry(FEntries[Index]);
      Dec(FSize, Length(Entry.Bytes));
    end
    else
    begin
      Entry := TMemoryEntry.Create;
      Entry.Url := Url;
      FEntries.Add(Entry);
    end;
    Entry.Digest := Digest;
    Entry.Bytes := Bytes;
    Inc(FClock);
    Entry.LastUse := FClock;
    Inc(FSize, Length(Bytes));
    while FSize > FBudget do
    begin
      Oldest := 0;
      for Index := 1 to FEntries.Count - 1 do
        if TMemoryEntry(FEntries[Index]).LastUse < TMemoryEntry(FEntries[Oldest]).LastUse then
          Oldest := Index;
      Dec(FSize, Length(TMemoryEntry(FEntries[Oldest]).Bytes));
      TMemoryEntry(FEntries[Oldest]).Free;
      FEntries.Delete(Oldest);
    end;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

procedure TMemoryScriptCodeStore.Clear;
var
  Index: Integer;
begin
  EnterCriticalSection(FLock);
  try
    for Index := 0 to FEntries.Count - 1 do
      TMemoryEntry(FEntries[Index]).Free;
    FEntries.Clear;
    FSize := 0;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

{ TFolderScriptCodeStore }

constructor TFolderScriptCodeStore.Create(const Directory: string; Budget: Int64);
begin
  inherited Create;
  InitCriticalSection(FLock);
  FDirectory := IncludeTrailingPathDelimiter(Directory);
  FBudget := Budget;
  ForceDirectories(FDirectory);
end;

destructor TFolderScriptCodeStore.Destroy;
begin
  DoneCriticalSection(FLock);
  inherited Destroy;
end;

function TFolderScriptCodeStore.FileOf(const Key: string): string;
begin
  Result := FDirectory + ScriptTextDigest(Key) + EntryExtension;
end;

function TFolderScriptCodeStore.ReadEntry(const Key: string): TBytes;
var
  Stream: TFileStream;
begin
  Result := nil;
  try
    Stream := TFileStream.Create(FileOf(Key), fmOpenRead or fmShareDenyNone);
  except
    Exit;
  end;
  try
    try
      if (Stream.Size > 0) and (Stream.Size <= MaximumScriptCodeBytes + 8 * MaximumHeaderText) then
      begin
        SetLength(Result, Stream.Size);
        Stream.ReadBuffer(Result[0], Stream.Size);
      end;
    except
      Result := nil;
    end;
  finally
    Stream.Free;
  end;
end;

procedure TFolderScriptCodeStore.WriteEntry(const Key: string; const Entry: TBytes);
var
  Target, Temporary: string;
  Stream: TFileStream;
  Written: Boolean;
begin
  if (Length(Entry) = 0) or (Length(Entry) > MaximumScriptCodeBytes + 8 * MaximumHeaderText) then
    Exit;
  Target := FileOf(Key);
  EnterCriticalSection(FLock);
  try
    Inc(FWriteNumber);
    Temporary := Target + '.' + IntToStr(GetProcessID) + '-' + IntToStr(FWriteNumber) + '.part';
  finally
    LeaveCriticalSection(FLock);
  end;
  Written := False;
  try
    Stream := TFileStream.Create(Temporary, fmCreate);
    try
      Stream.WriteBuffer(Entry[0], Length(Entry));
      Written := True;
    finally
      Stream.Free;
    end;
  except
    Written := False;
  end;
  { A reader sees the old file or the whole new one. }
  if not Written or not RenameFile(Temporary, Target) then
    DeleteFile(Temporary)
  else
    Trim;
end;

function TFolderScriptCodeStore.Lookup(const Url, Digest: string; out Bytes: TBytes): Boolean;
begin
  Result := DecodeCodeEntry(ReadEntry(Url), Url, Digest, Bytes);
end;

procedure TFolderScriptCodeStore.Store(const Url, Digest: string; const Bytes: TBytes);
begin
  if (Length(Bytes) > 0) and (Length(Bytes) <= MaximumScriptCodeBytes) then
    WriteEntry(Url, EncodeCodeEntry(Url, Digest, Bytes));
end;

type
  TFolderFile = class
  public
    Name: string;
    Time: TDateTime;
    Size: Int64;
  end;

procedure TFolderScriptCodeStore.Trim;
var
  Search: TSearchRec;
  Files: TList;
  Total: Int64;
  Index, Oldest: Integer;
  Entry: TFolderFile;
begin
  if FBudget = High(Int64) then
    Exit;
  Files := TList.Create;
  EnterCriticalSection(FLock);
  try
    Total := 0;
    if FindFirst(FDirectory + '*' + EntryExtension, faAnyFile, Search) = 0 then
    begin
      repeat
        Entry := TFolderFile.Create;
        Entry.Name := Search.Name;
        Entry.Time := Search.TimeStamp;
        Entry.Size := Search.Size;
        Files.Add(Entry);
        Inc(Total, Search.Size);
      until FindNext(Search) <> 0;
      FindClose(Search);
    end;
    while (Total > FBudget) and (Files.Count > 0) do
    begin
      Oldest := 0;
      for Index := 1 to Files.Count - 1 do
        if TFolderFile(Files[Index]).Time < TFolderFile(Files[Oldest]).Time then
          Oldest := Index;
      Entry := TFolderFile(Files[Oldest]);
      Dec(Total, Entry.Size);
      DeleteFile(FDirectory + Entry.Name);
      Entry.Free;
      Files.Delete(Oldest);
    end;
  finally
    LeaveCriticalSection(FLock);
    for Index := 0 to Files.Count - 1 do
      TFolderFile(Files[Index]).Free;
    Files.Free;
  end;
end;

procedure TFolderScriptCodeStore.Clear;
var
  Search: TSearchRec;
  Names: TStringList;
  Index: Integer;
begin
  Names := TStringList.Create;
  EnterCriticalSection(FLock);
  try
    if FindFirst(FDirectory + '*' + EntryExtension, faAnyFile, Search) = 0 then
    begin
      repeat
        Names.Add(Search.Name);
      until FindNext(Search) <> 0;
      FindClose(Search);
    end;
    for Index := 0 to Names.Count - 1 do
      DeleteFile(FDirectory + Names[Index]);
  finally
    LeaveCriticalSection(FLock);
    Names.Free;
  end;
end;

end.
