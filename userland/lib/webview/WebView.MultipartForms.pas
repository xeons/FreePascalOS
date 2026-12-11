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
  A form's entry list as the bodies of multipart/form-data and
  text/plain (HTML Standard 4.10.21.8): each entry a part with its
  name, a file entry with its file name, type and contents. Names and
  file names escape line feeds, carriage returns and quotes (%0A, %0D,
  %22); values have their line breaks as CR LF.
}
unit WebView.MultipartForms;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Web.Dom.FormControls;

type
  { One entry of a form: a value, or a file (an empty file input gives
    a file with no name). }
  TFormEntry = record
    Name: string;
    Value: string;
    IsFile: Boolean;
    FileInfo: TSelectedFile;
  end;
  TFormEntries = array of TFormEntry;

procedure AddValueEntry(var Entries: TFormEntries; const Name, Value: string);
procedure AddFileEntry(var Entries: TFormEntries; const Name: string; constref FileInfo: TSelectedFile);
{ A boundary no body is likely to hold (random). }
function NewMultipartBoundary: string;
function EncodeMultipartForm(constref Entries: TFormEntries; const Boundary: string): TBytes;
{ name=value lines (a file: its name). }
function EncodePlainTextForm(constref Entries: TFormEntries): TBytes;
{ Line breaks (CR, LF, CR LF) as CR LF. }
function NormalizeLineBreaks(const Text: string): string;

implementation

procedure AddValueEntry(var Entries: TFormEntries; const Name, Value: string);
begin
  SetLength(Entries, Length(Entries) + 1);
  Entries[High(Entries)].Name := Name;
  Entries[High(Entries)].Value := Value;
  Entries[High(Entries)].IsFile := False;
end;

procedure AddFileEntry(var Entries: TFormEntries; const Name: string; constref FileInfo: TSelectedFile);
begin
  SetLength(Entries, Length(Entries) + 1);
  Entries[High(Entries)].Name := Name;
  Entries[High(Entries)].Value := FileInfo.Name;
  Entries[High(Entries)].IsFile := True;
  Entries[High(Entries)].FileInfo := FileInfo;
end;

function NewMultipartBoundary: string;
const
  Digits = '0123456789abcdef';
var
  Index: Integer;
begin
  Result := '----FormBoundary';
  for Index := 1 to 16 do
    Result := Result + Digits[Random(16) + 1];
end;

function NormalizeLineBreaks(const Text: string): string;
var
  Index: Integer;
begin
  Result := '';
  Index := 1;
  while Index <= Length(Text) do
  begin
    if Text[Index] = #13 then
    begin
      Result := Result + #13#10;
      if (Index < Length(Text)) and (Text[Index + 1] = #10) then
        Inc(Index);
    end
    else if Text[Index] = #10 then
      Result := Result + #13#10
    else
      Result := Result + Text[Index];
    Inc(Index);
  end;
end;

function EscapeHeaderValue(const Text: string): string;
var
  Index: Integer;
begin
  Result := '';
  for Index := 1 to Length(Text) do
    case Text[Index] of
      #10: Result := Result + '%0A';
      #13: Result := Result + '%0D';
      '"': Result := Result + '%22';
    else
      Result := Result + Text[Index];
    end;
end;

procedure AppendText(var Target: TBytes; var Used: SizeInt; const Text: string);
begin
  if Text = '' then
    Exit;
  if Used + Length(Text) > Length(Target) then
    SetLength(Target, (Used + Length(Text)) * 2);
  Move(Text[1], Target[Used], Length(Text));
  Inc(Used, Length(Text));
end;

procedure AppendBytes(var Target: TBytes; var Used: SizeInt; const Data: TBytes);
begin
  if Length(Data) = 0 then
    Exit;
  if Used + Length(Data) > Length(Target) then
    SetLength(Target, (Used + Length(Data)) * 2);
  Move(Data[0], Target[Used], Length(Data));
  Inc(Used, Length(Data));
end;

function EncodeMultipartForm(constref Entries: TFormEntries; const Boundary: string): TBytes;
var
  Used: SizeInt;
  Index: Integer;
  MediaType: string;
begin
  Result := nil;
  Used := 0;
  for Index := 0 to High(Entries) do
  begin
    AppendText(Result, Used, '--' + Boundary + #13#10 + 'Content-Disposition: form-data; name="' +
      EscapeHeaderValue(NormalizeLineBreaks(Entries[Index].Name)) + '"');
    if Entries[Index].IsFile then
    begin
      MediaType := Entries[Index].FileInfo.MediaType;
      if MediaType = '' then
        MediaType := 'application/octet-stream';
      AppendText(Result, Used, '; filename="' + EscapeHeaderValue(Entries[Index].FileInfo.Name) + '"'#13#10 +
        'Content-Type: ' + MediaType + #13#10#13#10);
      AppendBytes(Result, Used, Entries[Index].FileInfo.Contents);
      AppendText(Result, Used, #13#10);
    end
    else
      AppendText(Result, Used, #13#10#13#10 + NormalizeLineBreaks(Entries[Index].Value) + #13#10);
  end;
  AppendText(Result, Used, '--' + Boundary + '--' + #13#10);
  SetLength(Result, Used);
end;

function EncodePlainTextForm(constref Entries: TFormEntries): TBytes;
var
  Used: SizeInt;
  Index: Integer;
begin
  Result := nil;
  Used := 0;
  for Index := 0 to High(Entries) do
    AppendText(Result, Used, Entries[Index].Name + '=' + NormalizeLineBreaks(Entries[Index].Value) + #13#10);
  SetLength(Result, Used);
end;

end.
