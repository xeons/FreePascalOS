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
  Compiles the content blocker's bundled default lists at build time:

    ContentBlockingCompile CATALOGUE LIST-DIRECTORY OUTPUT-DIRECTORY GPL-TEXT [UBO-SOURCES]

  CATALOGUE is userland/data/contentblocking/filter-lists.list; the
  lists it marks default and bundled are read from LIST-DIRECTORY
  (scripts/fetch-filter-lists.py's download) and compiled into
  OUTPUT-DIRECTORY/default-filters.image, which the system disk carries
  as /lib/contentblocking. Beside it go the catalogue, the lists' licence
  notes (licences/, with GPL-TEXT as GPL-3.0.txt), the MANIFEST of the
  download and the Public Suffix List. uBO's own lists are trusted (their
  "trusted-" scriptlets apply). Lists that are not there are left out.
  UBO-SOURCES is a checkout of uBO's sources (never in this repository):
  its redirect resources and scriptlet library go into the image
  (ContentBlocking.ResourceLoader); without it the image has none.
}
program ContentBlockingCompile;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Classes,
  DateUtils,
  ContentBlocking.Images,
  ContentBlocking.Resources,
  ContentBlocking.ResourceLoader,
  ContentBlocking.ListCompiler;

function ReadFile(const FileName: string): string;
var
  Stream: TFileStream;
begin
  Result := '';
  Stream := TFileStream.Create(FileName, fmOpenRead or fmShareDenyNone);
  try
    SetLength(Result, Stream.Size);
    if Length(Result) > 0 then
      Stream.ReadBuffer(Result[1], Length(Result));
  finally
    Stream.Free;
  end;
end;

procedure WriteFile(const FileName, Text: string);
var
  Stream: TFileStream;
begin
  Stream := TFileStream.Create(FileName, fmCreate);
  try
    if Length(Text) > 0 then
      Stream.WriteBuffer(Text[1], Length(Text));
  finally
    Stream.Free;
  end;
end;

procedure WriteBytes(const FileName: string; const Bytes: TBytes);
var
  Stream: TFileStream;
begin
  Stream := TFileStream.Create(FileName, fmCreate);
  try
    if Length(Bytes) > 0 then
      Stream.WriteBuffer(Bytes[0], Length(Bytes));
  finally
    Stream.Free;
  end;
end;

function LicenceNote(const Title, Licence, Url: string): string;
begin
  Result := Title + LineEnding + LineEnding + 'Downloaded from ' + Url + ' at build time and carried unmodified' +
    LineEnding + '(compiled into default-filters.image) under its licence: ' + Licence + '.' + LineEnding;
  if Pos('GPL-3.0', Licence) > 0 then
    Result := Result + 'The GNU General Public License, version 3, is in GPL-3.0.txt.' + LineEnding;
  if Pos('CC-BY-SA-3.0', Licence) > 0 then
    Result := Result + 'Creative Commons Attribution-ShareAlike 3.0: ' +
      'https://creativecommons.org/licenses/by-sa/3.0/' + LineEnding;
  if Pos('CC0-1.0', Licence) > 0 then
    Result := Result + 'Creative Commons Zero 1.0 (public domain dedication): ' +
      'https://creativecommons.org/publicdomain/zero/1.0/' + LineEnding;
end;

var
  Catalogue, Fields: TStringList;
  Compiler: TFilterListCompiler;
  ListDirectory, OutputDirectory, Line, Id, FileName: string;
  Index, Count: Integer;
  Bytes: TBytes;
  Started: TDateTime;
  Image: TFilterImage;
  Resources: TFilterResourceArray;
  ResourceError: string;
begin
  if (ParamCount < 4) or (ParamCount > 5) then
  begin
    WriteLn(StdErr, 'usage: ContentBlockingCompile CATALOGUE LIST-DIRECTORY OUTPUT-DIRECTORY GPL-TEXT [UBO-SOURCES]');
    Halt(2);
  end;
  ListDirectory := IncludeTrailingPathDelimiter(ParamStr(2));
  OutputDirectory := IncludeTrailingPathDelimiter(ParamStr(3));
  ForceDirectories(OutputDirectory + 'licences');
  ForceDirectories(OutputDirectory + 'lists');
  Catalogue := TStringList.Create;
  Fields := TStringList.Create;
  Compiler := TFilterListCompiler.Create;
  try
    Catalogue.LoadFromFile(ParamStr(1));
    { The catalogue goes with or without lists: the browser offers it. }
    WriteFile(OutputDirectory + 'filter-lists.list', ReadFile(ParamStr(1)));
    WriteFile(OutputDirectory + 'licences/GPL-3.0.txt', ReadFile(ParamStr(4)));
    Count := 0;
    for Index := 0 to Catalogue.Count - 1 do
    begin
      Line := Trim(Catalogue[Index]);
      if (Line = '') or (Line[1] = '#') then
        Continue;
      Fields.Text := StringReplace(Line, ' | ', LineEnding, [rfReplaceAll]);
      if Fields.Count <> 8 then
        Continue;
      Id := Fields[0];
      FileName := ListDirectory + Id + '.txt';
      if (Fields[2] <> 'yes') or (Fields[3] <> 'yes') or not FileExists(FileName) then
        Continue;
      Compiler.AddList(Id, ReadFile(FileName), Copy(Id, 1, 7) = 'ublock-');
      { The text too: the browser compiles the user's own image from the
        lists chosen, these until it has downloaded newer ones. }
      WriteFile(OutputDirectory + 'lists/' + Id + '.txt', ReadFile(FileName));
      WriteFile(OutputDirectory + 'licences/' + Id + '.txt', LicenceNote(Fields[5], Fields[4], Fields[6]));
      Inc(Count);
    end;
    if Count = 0 then
    begin
      WriteLn('ContentBlockingCompile: no lists in ', ListDirectory, ' (make filter-lists downloads them)');
      Exit;
    end;
    Started := Now;
    if (ParamCount = 5) and DirectoryExists(ParamStr(5)) then
    begin
      if LoadUboResources(ParamStr(5), Resources, ResourceError) then
      begin
        Compiler.AddResources(Resources);
        WriteLn('ContentBlockingCompile: ', Length(Resources), ' resources from ', ParamStr(5));
      end
      else
        WriteLn('ContentBlockingCompile: no resources: ', ResourceError);
    end;
    Bytes := Compiler.Compile;
    WriteBytes(OutputDirectory + 'default-filters.image', Bytes);
    Image := TFilterImage.FromBytes(Bytes);
    if Image = nil then
    begin
      WriteLn(StdErr, 'ContentBlockingCompile: the image does not read back');
      Halt(1);
    end;
    Image.Free;
    WriteLn(Format('ContentBlockingCompile: %d lists, %d network and %d extended filters, %d bytes, %d ms',
      [Count, Compiler.Statistics.NetworkFilters, Compiler.Statistics.CosmeticFilters, Length(Bytes),
      MilliSecondsBetween(Now, Started)]));
    if FileExists(ListDirectory + 'MANIFEST') then
      WriteFile(OutputDirectory + 'MANIFEST', ReadFile(ListDirectory + 'MANIFEST'));
    if FileExists(ListDirectory + 'public_suffix_list.dat') then
    begin
      WriteFile(OutputDirectory + 'public_suffix_list.dat', ReadFile(ListDirectory + 'public_suffix_list.dat'));
      WriteFile(OutputDirectory + 'licences/public_suffix_list.txt', 'The Public Suffix List' + LineEnding +
        LineEnding + 'https://publicsuffix.org/list/public_suffix_list.dat, carried unmodified under the' +
        LineEnding + 'Mozilla Public License 2.0: https://mozilla.org/MPL/2.0/' + LineEnding);
    end;
  finally
    Compiler.Free;
    Fields.Free;
    Catalogue.Free;
  end;
end.
