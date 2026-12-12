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
  bytes), as Firefox keeps a script's bytecode with its HTTP cache
  entry: by the script's URL and the SHA-256 of its text, so a script
  whose text changed is compiled again, and only for the engine build
  that wrote it (the bytes' identity).

  The embedder sets ScriptCodeStore before pages load (nil: no code
  cache). A memory store keeps the bytes for the process (the browser's
  content processes, which write no files); a folder store keeps them in
  files across runs (webbrowse --script-cache). A file holds a header -
  magic, the engine's identity, the URL, the text's digest, the length
  and SHA-256 of the bytes - and the bytes; any mismatch is a miss, so
  bytes cut short or changed never reach the engine. Lookups come from
  the preparation threads (Web.Script.Preparations) and stores from the
  pages' threads: the stores lock.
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
    { The bytes kept for the script at Url whose text has Digest. }
    function Lookup(const Url, Digest: string; out Bytes: TBytes): Boolean; virtual; abstract;
    procedure Store(const Url, Digest: string; const Bytes: TBytes); virtual; abstract;
  end;

  { Kept in memory, the least recently used going past Budget bytes. }
  TMemoryScriptCodeStore = class(TScriptCodeStore)
  private
    FLock: TRTLCriticalSection;
    FEntries: TList;
    FBudget: Int64;
    FSize: Int64;
    FClock: QWord;
    function IndexOf(const Key: string): Integer;
  public
    constructor Create(Budget: Int64);
    destructor Destroy; override;
    function Lookup(const Url, Digest: string; out Bytes: TBytes): Boolean; override;
    procedure Store(const Url, Digest: string; const Bytes: TBytes); override;
  end;

  { Kept in files of Directory (made when missing). }
  TFolderScriptCodeStore = class(TScriptCodeStore)
  private
    FDirectory: string;
    FLock: TRTLCriticalSection;
    FWriteNumber: QWord;
    function FileOf(const Url, Digest: string): string;
  public
    constructor Create(const Directory: string);
    destructor Destroy; override;
    function Lookup(const Url, Digest: string; out Bytes: TBytes): Boolean; override;
    procedure Store(const Url, Digest: string; const Bytes: TBytes); override;
    property Directory: string read FDirectory;
  end;

const
  DefaultScriptCodeMemoryBudget = 64 * 1024 * 1024;

var
  { The process's code cache (the embedder's; nil: none). }
  ScriptCodeStore: TScriptCodeStore = nil;

{ The digest a script's text is kept by: SHA-256, in hexadecimal. }
function ScriptTextDigest(const Text: string): string;

implementation

uses
  Crypto.Digests,
  Js.CodeSerialization;

const
  FileMagic = 'FPJSCODECACHE1';
  { A header field longer than this is not one of ours. }
  MaximumHeaderText = 64 * 1024;

type
  TMemoryEntry = class
  public
    Key: string;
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

function BytesDigest(const Bytes: TBytes): string;
var
  Output: TDigestOutput;
begin
  ComputeDigest(DigestSha256, PByte(Bytes), Length(Bytes), Output);
  Result := HexText(@Output[0], 32);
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
var
  Index: Integer;
begin
  for Index := 0 to FEntries.Count - 1 do
    TMemoryEntry(FEntries[Index]).Free;
  FEntries.Free;
  DoneCriticalSection(FLock);
  inherited Destroy;
end;

function TMemoryScriptCodeStore.IndexOf(const Key: string): Integer;
var
  Index: Integer;
begin
  for Index := 0 to FEntries.Count - 1 do
    if TMemoryEntry(FEntries[Index]).Key = Key then
      Exit(Index);
  Result := -1;
end;

function TMemoryScriptCodeStore.Lookup(const Url, Digest: string; out Bytes: TBytes): Boolean;
var
  Index: Integer;
begin
  Bytes := nil;
  EnterCriticalSection(FLock);
  try
    Index := IndexOf(Url + #10 + Digest);
    Result := Index >= 0;
    if Result then
    begin
      Inc(FClock);
      TMemoryEntry(FEntries[Index]).LastUse := FClock;
      Bytes := TMemoryEntry(FEntries[Index]).Bytes;
    end;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

procedure TMemoryScriptCodeStore.Store(const Url, Digest: string; const Bytes: TBytes);
var
  Index, Oldest: Integer;
  Entry: TMemoryEntry;
begin
  if Length(Bytes) > FBudget then
    Exit;
  EnterCriticalSection(FLock);
  try
    Index := IndexOf(Url + #10 + Digest);
    if Index >= 0 then
    begin
      Entry := TMemoryEntry(FEntries[Index]);
      Dec(FSize, Length(Entry.Bytes));
    end
    else
    begin
      Entry := TMemoryEntry.Create;
      Entry.Key := Url + #10 + Digest;
      FEntries.Add(Entry);
    end;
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

{ TFolderScriptCodeStore }

constructor TFolderScriptCodeStore.Create(const Directory: string);
begin
  inherited Create;
  InitCriticalSection(FLock);
  FDirectory := IncludeTrailingPathDelimiter(Directory);
  ForceDirectories(FDirectory);
end;

destructor TFolderScriptCodeStore.Destroy;
begin
  DoneCriticalSection(FLock);
  inherited Destroy;
end;

function TFolderScriptCodeStore.FileOf(const Url, Digest: string): string;
begin
  Result := FDirectory + ScriptTextDigest(Url + #10 + Digest) + '.jscode';
end;

procedure WriteField(Stream: TStream; const Text: string);
var
  Size: LongWord;
begin
  Size := NtoLE(LongWord(Length(Text)));
  Stream.WriteBuffer(Size, SizeOf(Size));
  if Text <> '' then
    Stream.WriteBuffer(Text[1], Length(Text));
end;

function ReadField(Stream: TStream; out Text: string): Boolean;
var
  Size: LongWord;
begin
  Text := '';
  Result := False;
  if Stream.Read(Size, SizeOf(Size)) <> SizeOf(Size) then
    Exit;
  Size := LEtoN(Size);
  if (Size > MaximumHeaderText) or (Size > Stream.Size - Stream.Position) then
    Exit;
  SetLength(Text, Size);
  if Size > 0 then
    Result := Stream.Read(Text[1], Size) = Size
  else
    Result := True;
end;

function TFolderScriptCodeStore.Lookup(const Url, Digest: string; out Bytes: TBytes): Boolean;
var
  Stream: TFileStream;
  Magic, Identity, KeptUrl, KeptDigest, KeptLength, Checksum: string;
  Size: Int64;
begin
  Result := False;
  Bytes := nil;
  try
    Stream := TFileStream.Create(FileOf(Url, Digest), fmOpenRead or fmShareDenyNone);
  except
    Exit;
  end;
  try
    try
      if not ReadField(Stream, Magic) or (Magic <> FileMagic) or not ReadField(Stream, Identity) or
        (Identity <> CodeCacheIdentity) or not ReadField(Stream, KeptUrl) or (KeptUrl <> Url) or
        not ReadField(Stream, KeptDigest) or (KeptDigest <> Digest) or not ReadField(Stream, KeptLength) or
        not ReadField(Stream, Checksum) then
        Exit;
      Size := StrToInt64Def(KeptLength, -1);
      if (Size <= 0) or (Size <> Stream.Size - Stream.Position) then
        Exit;
      SetLength(Bytes, Size);
      Stream.ReadBuffer(Bytes[0], Size);
      Result := BytesDigest(Bytes) = Checksum;
      if not Result then
        Bytes := nil;
    except
      Bytes := nil;
      Result := False;
    end;
  finally
    Stream.Free;
  end;
end;

procedure TFolderScriptCodeStore.Store(const Url, Digest: string; const Bytes: TBytes);
var
  Target, Temporary: string;
  Stream: TFileStream;
  Written: Boolean;
begin
  if Length(Bytes) = 0 then
    Exit;
  Target := FileOf(Url, Digest);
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
      WriteField(Stream, FileMagic);
      WriteField(Stream, CodeCacheIdentity);
      WriteField(Stream, Url);
      WriteField(Stream, Digest);
      WriteField(Stream, IntToStr(Length(Bytes)));
      WriteField(Stream, BytesDigest(Bytes));
      Stream.WriteBuffer(Bytes[0], Length(Bytes));
      Written := True;
    finally
      Stream.Free;
    end;
  except
    Written := False;
  end;
  { A reader sees the old file or the whole new one. }
  if not Written or not RenameFile(Temporary, Target) then
    DeleteFile(Temporary);
end;

end.
