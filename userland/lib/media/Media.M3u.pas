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
  M3U playlists (and their UTF-8 form, M3U8): a file name per line,
  comments starting with #. An extended playlist starts with #EXTM3U
  and names each entry's length and title in an #EXTINF line before it:

    #EXTM3U
    #EXTINF:93,First clip
    /home/user/Videos/first.webm
    #EXTINF:-1,second.mkv
    second.mkv

  A relative name is read against the playlist's own folder; a URL
  (anything with "://") is kept as it is. Writing gives an extended
  playlist with full paths.
}
unit Media.M3u;

{$mode objfpc}
{$H+}

interface

uses
  Media.Playlists;

{ Adds Text's entries to Playlist (relative names under BaseFolder);
  how many were added. }
function ReadM3u(const Text, BaseFolder: string; Playlist: TPlaylist): LongInt;
function WriteM3u(Playlist: TPlaylist): string;
function LoadM3uFile(const Path: string; Playlist: TPlaylist): LongInt;
{ False if the file cannot be written. }
function SaveM3uFile(const Path: string; Playlist: TPlaylist): Boolean;

implementation

uses
  Classes,
  SysUtils;

function ResolvePath(const Name, BaseFolder: string): string;
begin
  if (Name = '') or (Name[1] = '/') or (Pos('://', Name) > 0) or (BaseFolder = '') then
    Exit(Name);
  Result := IncludeTrailingPathDelimiter(BaseFolder) + Name;
end;

{ "#EXTINF:93.5,Title" as microseconds and title. }
procedure ParseExtInf(const Line: string; out Duration: Int64; out Title: string);
var
  Body, Seconds: string;
  Comma: Integer;
  Value: Double;
  Settings: TFormatSettings;
begin
  Body := Copy(Line, Length('#EXTINF:') + 1, MaxInt);
  Comma := Pos(',', Body);
  if Comma = 0 then
  begin
    Seconds := Body;
    Title := '';
  end
  else
  begin
    Seconds := Copy(Body, 1, Comma - 1);
    Title := Trim(Copy(Body, Comma + 1, MaxInt));
  end;
  { Attributes (tvg-id="...") may follow the length after a space. }
  if Pos(' ', Trim(Seconds)) > 0 then
    Seconds := Copy(Trim(Seconds), 1, Pos(' ', Trim(Seconds)) - 1);
  Settings := DefaultFormatSettings;
  Settings.DecimalSeparator := '.';
  if TryStrToFloat(Trim(Seconds), Value, Settings) and (Value >= 0) then
    Duration := Round(Value * 1000000)
  else
    Duration := -1;
end;

function ReadM3u(const Text, BaseFolder: string; Playlist: TPlaylist): LongInt;
var
  Lines: TStringList;
  Index: Integer;
  Line, PendingTitle: string;
  PendingDuration: Int64;
begin
  Result := 0;
  Lines := TStringList.Create;
  try
    Lines.Text := Text;
    PendingTitle := '';
    PendingDuration := -1;
    for Index := 0 to Lines.Count - 1 do
    begin
      Line := Trim(Lines[Index]);
      { A byte order mark before the first line. }
      if (Index = 0) and (Copy(Line, 1, 3) = #$EF#$BB#$BF) then
        Line := Copy(Line, 4, MaxInt);
      if Line = '' then
        Continue;
      if Line[1] = '#' then
      begin
        if Copy(UpperCase(Line), 1, 8) = '#EXTINF:' then
          ParseExtInf(Line, PendingDuration, PendingTitle);
        Continue;
      end;
      Playlist.Add(ResolvePath(Line, BaseFolder), PendingTitle, PendingDuration);
      Inc(Result);
      PendingTitle := '';
      PendingDuration := -1;
    end;
  finally
    Lines.Free;
  end;
end;

function WriteM3u(Playlist: TPlaylist): string;
var
  Index: LongInt;
  Seconds: Int64;
begin
  Result := '#EXTM3U'#10;
  for Index := 0 to Playlist.Count - 1 do
  begin
    Seconds := -1;
    if Playlist[Index].Duration >= 0 then
      Seconds := (Playlist[Index].Duration + 500000) div 1000000;
    Result := Result + '#EXTINF:' + IntToStr(Seconds) + ',' + Playlist.DisplayName(Index) + #10 +
      Playlist[Index].Path + #10;
  end;
end;

function LoadM3uFile(const Path: string; Playlist: TPlaylist): LongInt;
var
  Stream: TFileStream;
  Text: string;
begin
  Stream := TFileStream.Create(Path, fmOpenRead or fmShareDenyWrite);
  try
    Text := '';
    SetLength(Text, Stream.Size);
    if Length(Text) > 0 then
      Stream.ReadBuffer(Text[1], Length(Text));
  finally
    Stream.Free;
  end;
  Result := ReadM3u(Text, ExtractFileDir(Path), Playlist);
end;

function SaveM3uFile(const Path: string; Playlist: TPlaylist): Boolean;
var
  Stream: TFileStream;
  Text: string;
begin
  Text := WriteM3u(Playlist);
  try
    Stream := TFileStream.Create(Path, fmCreate);
    try
      if Length(Text) > 0 then
        Stream.WriteBuffer(Text[1], Length(Text));
    finally
      Stream.Free;
    end;
    Result := True;
  except
    on EStreamError do
      Result := False;
  end;
end;

end.
