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
  Compiles the predefined CMaps into compact CMaps (Pdf.CompactCMaps)
  at build time:

    CMapCompile OUTPUT-DIRECTORY SOURCE...

  Each SOURCE is a folder of text CMaps (a collection's CMap folder of
  cmap-resources, or poppler-data's flat cMap folder) or a collection's
  cid2code.txt. Every CMap in a folder is read with libpdf's own parser
  (a usecmap found in the same folder) and written to
  OUTPUT-DIRECTORY/<name> holding its own mappings and the name of the
  CMap it uses, which stays a reference: the vertical CMaps add a few
  hundred codes to their horizontal ones. A cid2code.txt gives the
  collection's CID to Unicode map (CMapCompile.CidTables), as
  Adobe-<Ordering>-UCS2. A name met twice keeps the first.

  It prints the sizes before and after.
}
program CMapCompile;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Classes,
  Pdf.CMaps,
  Pdf.CompactCMaps,
  Pdf.CompactCMapWriter,
  CMapCompile.CidTables;

var
  OutputDirectory: string;
  Written: TStringList;
  TextBytes: Int64;
  CompactBytes: Int64;
  Failures: LongInt;

function ReadBytes(const Path: string): TBytes;
var
  Stream: TFileStream;
begin
  Result := nil;
  Stream := TFileStream.Create(Path, fmOpenRead or fmShareDenyNone);
  try
    SetLength(Result, Stream.Size);
    if Length(Result) > 0 then
      Stream.ReadBuffer(Result[0], Length(Result));
  finally
    Stream.Free;
  end;
end;

procedure WriteBytes(const Path: string; const Bytes: TBytes);
var
  Stream: TFileStream;
begin
  Stream := TFileStream.Create(Path, fmCreate);
  try
    if Length(Bytes) > 0 then
      Stream.WriteBuffer(Bytes[0], Length(Bytes));
  finally
    Stream.Free;
  end;
end;

procedure Fail(const Message: string);
begin
  WriteLn(StdErr, 'CMapCompile: ', Message);
  Inc(Failures);
end;

function KeysRise(const Contents: TCompactCMap): Boolean;
var
  Index: LongInt;
begin
  Result := True;
  for Index := 1 to High(Contents.Cids) do
    if Contents.Cids[Index].Low <= Contents.Cids[Index - 1].High then
      Exit(False);
end;

procedure WriteCompact(const Name: string; const Contents: TCompactCMap; SourceSize: Int64);
var
  Compact: TBytes;
  Check: TCompactCMap;
begin
  if Written.IndexOf(Name) >= 0 then
    Exit;
  Compact := EncodeCompactCMap(Contents, True);
  if not DecodeCompactCMap(Compact, Check) then
  begin
    Fail(Name + ': the compact form does not read back');
    Exit;
  end;
  WriteBytes(IncludeTrailingPathDelimiter(OutputDirectory) + Name, Compact);
  Written.Add(Name);
  Inc(TextBytes, SourceSize);
  Inc(CompactBytes, Length(Compact));
end;

procedure CompileCMap(const Folder, Name: string);
var
  Data: TBytes;
  CMap: TPdfCMap;
  Contents: TCompactCMap;
begin
  Data := ReadBytes(IncludeTrailingPathDelimiter(Folder) + Name);
  if IsCompactCMap(Data) then
  begin
    Fail(Name + ': already compact');
    Exit;
  end;
  CMapDirectory := Folder;
  CMap := LoadCMapData(Data);
  if CMap = nil then
  begin
    Fail(Name + ': not a CMap');
    Exit;
  end;
  try
    CMap.GetCompactContents(Contents);
  finally
    CMap.Free;
  end;
  WriteCompact(Name, Contents, Length(Data));
end;

procedure CompileFolder(const Folder: string);
var
  Search: TSearchRec;
  Names: TStringList;
  Index: LongInt;
begin
  Names := TStringList.Create;
  try
    Names.Sorted := True;
    if FindFirst(IncludeTrailingPathDelimiter(Folder) + '*', faAnyFile, Search) = 0 then
    begin
      repeat
        if ((Search.Attr and faDirectory) = 0) and (Search.Name[1] <> '.') and
           (Search.Name <> 'README') and (Search.Name <> 'COPYING') then
          Names.Add(Search.Name);
      until FindNext(Search) <> 0;
      FindClose(Search);
    end;
    for Index := 0 to Names.Count - 1 do
      CompileCMap(Folder, Names[Index]);
  finally
    Names.Free;
  end;
end;

procedure CompileCidTable(const Path: string);
var
  Contents: TCompactCMap;
  Name: string;
begin
  Name := CidToUnicodeMapName(ExtractFileName(ExcludeTrailingPathDelimiter(ExtractFileDir(Path))));
  if not ReadCidToUnicodeTable(Path, Contents) then
  begin
    Fail(Path + ': no Unicode column');
    Exit;
  end;
  if not KeysRise(Contents) then
  begin
    Fail(Path + ': CIDs out of order');
    Exit;
  end;
  { Not a CMap before: only text CMaps count in the size before. }
  WriteCompact(Name, Contents, 0);
end;

var
  Index: LongInt;
  Source: string;

begin
  if ParamCount < 2 then
  begin
    WriteLn(StdErr, 'usage: CMapCompile OUTPUT-DIRECTORY SOURCE...');
    Halt(2);
  end;
  OutputDirectory := ParamStr(1);
  ForceDirectories(OutputDirectory);
  Written := TStringList.Create;
  Written.Sorted := True;
  Failures := 0;
  TextBytes := 0;
  CompactBytes := 0;
  try
    for Index := 2 to ParamCount do
    begin
      Source := ParamStr(Index);
      if DirectoryExists(Source) then
        CompileFolder(Source)
      else if ExtractFileName(Source) = 'cid2code.txt' then
        CompileCidTable(Source)
      else
        Fail(Source + ': not a folder or a cid2code.txt');
    end;
    WriteLn('CMapCompile: ', Written.Count, ' CMaps, ', TextBytes, ' bytes of text in ', CompactBytes,
      ' bytes compact (with the CID to Unicode maps)');
  finally
    Written.Free;
  end;
  if Failures > 0 then
    Halt(1);
end.
