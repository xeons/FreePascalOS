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
  The clipboard's and drags' formats beyond the built-in ones: named
  by programs (RequestRegisterDataFormat: "text/html", a toolkit's own
  "application/x-..."), numbered by the server from
  DataFormatFirstRegistered up to DataFormatLast, the same number for
  the same name to every program for as long as the server runs, so
  data offered in a format one program named is found by another that
  names it too. A number can be asked back for its name. Names are
  ASCII letters, digits and "/.+-_", at most MaximumDataFormatNameLength
  long, compared without regard to case.
}
unit Server.DataFormats;

{$mode objfpc}
{$H+}

interface

uses
  Server.Clients;

{ Whether Format is built in or was registered. }
function IsKnownDataFormat(Format: LongWord): Boolean;
{ The bits of every known format (DataFormatBit of each). }
function KnownDataFormats: LongWord;
{ RequestRegisterDataFormat: registers Message's name (or, with no
  name, describes its Code) and answers Client. }
procedure CarryOutFormatRequest(Client: TClient; const Text: string; Code: LongWord);

implementation

uses
  SysUtils,
  Windowing.Protocol;

var
  Names: array[DataFormatFirstRegistered..DataFormatLast] of string;

function BuiltInName(Format: LongWord): string;
begin
  case Format of
    DataFormatText: Result := 'text/plain';
    DataFormatPng: Result := 'image/png';
    DataFormatBgra: Result := 'image/x-bgra';
    DataFormatFileList: Result := 'text/uri-list';
  else
    Result := '';
  end;
end;

function IsKnownDataFormat(Format: LongWord): Boolean;
begin
  if (Format >= 1) and (Format <= DataFormatCount) then
    Exit(True);
  Result := (Format >= DataFormatFirstRegistered) and (Format <= DataFormatLast) and (Names[Format] <> '');
end;

function KnownDataFormats: LongWord;
var
  Format: LongWord;
begin
  Result := (LongWord(1) shl DataFormatCount) - 1;
  for Format := DataFormatFirstRegistered to DataFormatLast do
    if Names[Format] <> '' then
      Result := Result or DataFormatBit(Format);
end;

function NameIsValid(const Name: string): Boolean;
var
  Index: LongInt;
begin
  Result := False;
  if (Name = '') or (Length(Name) > MaximumDataFormatNameLength) then
    Exit;
  for Index := 1 to Length(Name) do
    if not (Name[Index] in ['a'..'z', 'A'..'Z', '0'..'9', '/', '.', '+', '-', '_']) then
      Exit;
  Result := True;
end;

{ The number Name has (0 if it has none and there is no room for it, or
  it is no name). }
function NumberFor(const Name: string): LongWord;
var
  Format: LongWord;
begin
  if not NameIsValid(Name) then
    Exit(0);
  for Format := 1 to DataFormatCount do
    if SameText(BuiltInName(Format), Name) then
      Exit(Format);
  for Format := DataFormatFirstRegistered to DataFormatLast do
    if SameText(Names[Format], Name) then
      Exit(Format);
  for Format := DataFormatFirstRegistered to DataFormatLast do
    if Names[Format] = '' then
    begin
      Names[Format] := Name;
      Exit(Format);
    end;
  Result := 0;
end;

function NameOf(Format: LongWord): string;
begin
  if (Format >= 1) and (Format <= DataFormatCount) then
    Exit(BuiltInName(Format));
  if (Format >= DataFormatFirstRegistered) and (Format <= DataFormatLast) then
    Exit(Names[Format]);
  Result := '';
end;

procedure CarryOutFormatRequest(Client: TClient; const Text: string; Code: LongWord);
var
  Answer: TWindowMessage;
begin
  Answer := NewMessage(EventDataFormatRegistered, 0);
  if Text <> '' then
  begin
    Answer.Code := NumberFor(Text);
    if Answer.Code <> 0 then
      SetMessageText(Answer, NameOf(Answer.Code));
  end
  else
  begin
    if NameOf(Code) <> '' then
      Answer.Code := Code;
    SetMessageText(Answer, NameOf(Code));
  end;
  SendToClient(Client, Answer);
end;

end.
