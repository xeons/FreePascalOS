{
  The blob URL store (File API, section 8): URL.createObjectURL's
  entries, for every fetch of the process - an image, a script, a
  worker, a frame, a font or a style sheet at a blob: URL reads the
  blob's bytes and type from here. An entry remembers the script
  context that made it, so a window or worker that goes takes its
  entries along (they are revoked when their environment ends). Locked:
  workers register and fetch on their own threads.
}
unit Web.Fetch.BlobUrls;

{$mode objfpc}
{$H+}

interface

procedure RegisterBlobUrl(const Url, Bytes, MimeType: string; Owner: Pointer);
procedure RevokeBlobUrl(const Url: string);
{ Every entry Owner made (its environment ended). }
procedure RevokeBlobUrlsOf(Owner: Pointer);
{ The blob of Url (its fragment ignored): False when there is none. }
function ResolveBlobUrl(const Url: string; out Bytes, MimeType: string): Boolean;

implementation

uses
  Classes,
  SysUtils;

type
  TBlobEntry = class
    Bytes: string;
    MimeType: string;
    Owner: Pointer;
  end;

var
  Entries: TStringList;
  EntriesLock: TRTLCriticalSection;

function WithoutFragment(const Url: string): string;
var
  Hash: SizeInt;
begin
  Hash := Pos('#', Url);
  if Hash > 0 then
    Result := Copy(Url, 1, Hash - 1)
  else
    Result := Url;
end;

procedure RegisterBlobUrl(const Url, Bytes, MimeType: string; Owner: Pointer);
var
  Entry: TBlobEntry;
  Index: Integer;
begin
  Entry := TBlobEntry.Create;
  Entry.Bytes := Bytes;
  Entry.MimeType := MimeType;
  Entry.Owner := Owner;
  EnterCriticalSection(EntriesLock);
  try
    if Entries.Find(Url, Index) then
    begin
      Entries.Objects[Index].Free;
      Entries.Objects[Index] := Entry;
    end
    else
      Entries.AddObject(Url, Entry);
  finally
    LeaveCriticalSection(EntriesLock);
  end;
end;

procedure RevokeBlobUrl(const Url: string);
var
  Index: Integer;
begin
  EnterCriticalSection(EntriesLock);
  try
    if Entries.Find(WithoutFragment(Url), Index) then
    begin
      Entries.Objects[Index].Free;
      Entries.Delete(Index);
    end;
  finally
    LeaveCriticalSection(EntriesLock);
  end;
end;

procedure RevokeBlobUrlsOf(Owner: Pointer);
var
  Index: Integer;
begin
  EnterCriticalSection(EntriesLock);
  try
    for Index := Entries.Count - 1 downto 0 do
      if TBlobEntry(Entries.Objects[Index]).Owner = Owner then
      begin
        Entries.Objects[Index].Free;
        Entries.Delete(Index);
      end;
  finally
    LeaveCriticalSection(EntriesLock);
  end;
end;

function ResolveBlobUrl(const Url: string; out Bytes, MimeType: string): Boolean;
var
  Index: Integer;
begin
  Bytes := '';
  MimeType := '';
  EnterCriticalSection(EntriesLock);
  try
    Result := Entries.Find(WithoutFragment(Url), Index);
    if Result then
    begin
      Bytes := TBlobEntry(Entries.Objects[Index]).Bytes;
      UniqueString(Bytes);
      MimeType := TBlobEntry(Entries.Objects[Index]).MimeType;
      UniqueString(MimeType);
    end;
  finally
    LeaveCriticalSection(EntriesLock);
  end;
end;

procedure FreeEntries;
var
  Index: Integer;
begin
  for Index := 0 to Entries.Count - 1 do
    Entries.Objects[Index].Free;
  Entries.Free;
end;

initialization
  InitCriticalSection(EntriesLock);
  Entries := TStringList.Create;
  Entries.Sorted := True;
  Entries.CaseSensitive := True;
  Entries.Duplicates := dupIgnore;

finalization
  FreeEntries;
  DoneCriticalSection(EntriesLock);

end.
