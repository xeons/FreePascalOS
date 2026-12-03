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
  How JSON is read and written. Reading is strict RFC 8259 unless an
  option says otherwise; the limits are always on, so hostile text
  costs at most what they allow. Writing is compact UTF-8 unless the
  options ask for indentation or escapes.
}
unit Json.Options;

{$mode objfpc}
{$H+}

interface

type
  { What an object with the same key twice becomes: an error, or the
    first or the last of the values (JavaScript's JSON.parse keeps the
    last). }
  TJsonDuplicateKeyPolicy = (dkpKeepLast, dkpKeepFirst, dkpError);

  TJsonReaderOptions = record
    { // and /* */ comments where white space may be. }
    AllowComments: Boolean;
    { A comma before the end of an array or an object. }
    AllowTrailingCommas: Boolean;
    { NaN, Infinity and -Infinity as numbers. }
    AllowNonFiniteNumbers: Boolean;
    { A \u escape of a surrogate without its other half becomes U+FFFD
      instead of an error. }
    ReplaceLoneSurrogates: Boolean;
    DuplicateKeys: TJsonDuplicateKeyPolicy;
    { Newline-delimited JSON: one value per line, any number of lines
      (blank ones are skipped); a value may not span lines. }
    LineDelimited: Boolean;
    { Containers inside one another, the top one counting 1. }
    MaxDepth: Integer;
    { Bytes of a string or a key once decoded, and of a number's text. }
    MaxStringLength: Integer;
    { Bytes of the whole text. }
    MaxDocumentSize: Int64;
  end;

  TJsonWriterOptions = record
    { Line breaks and indentation, one member or element per line. }
    Pretty: Boolean;
    { One level of indentation when Pretty (spaces or a tab). }
    Indent: string;
    { Every character past ASCII as \uXXXX (two for one past U+FFFF). }
    EscapeNonAscii: Boolean;
    { Objects written from values (not through Key) in the byte order of
      their keys. }
    SortKeys: Boolean;
    { /, <, >, &, ' and U+2028, U+2029 escaped, so that the text may sit
      inside an HTML script element or attribute. }
    EscapeForHtml: Boolean;
    { NaN and the infinities written as NaN, Infinity and -Infinity
      (which only readers allowing them take); otherwise refused. }
    AllowNonFiniteNumbers: Boolean;
    { Several top-level values, each on a line of its own (newline-
      delimited JSON); Pretty is ignored then. }
    LineDelimited: Boolean;
  end;

const
  DefaultMaxDepth = 512;
  DefaultMaxStringLength = 64 * 1024 * 1024;
  DefaultMaxDocumentSize = Int64(1024) * 1024 * 1024;

{ Strict RFC 8259 with the default limits. }
function DefaultJsonReaderOptions: TJsonReaderOptions;
{ JSON with comments and trailing commas, as editors' settings files
  are written. }
function JsoncReaderOptions: TJsonReaderOptions;
{ Compact output, no extra escapes. }
function DefaultJsonWriterOptions: TJsonWriterOptions;
{ Indented by two spaces. }
function PrettyJsonWriterOptions: TJsonWriterOptions;

implementation

function DefaultJsonReaderOptions: TJsonReaderOptions;
begin
  Result.AllowComments := False;
  Result.AllowTrailingCommas := False;
  Result.AllowNonFiniteNumbers := False;
  Result.ReplaceLoneSurrogates := False;
  Result.DuplicateKeys := dkpKeepLast;
  Result.LineDelimited := False;
  Result.MaxDepth := DefaultMaxDepth;
  Result.MaxStringLength := DefaultMaxStringLength;
  Result.MaxDocumentSize := DefaultMaxDocumentSize;
end;

function JsoncReaderOptions: TJsonReaderOptions;
begin
  Result := DefaultJsonReaderOptions;
  Result.AllowComments := True;
  Result.AllowTrailingCommas := True;
end;

function DefaultJsonWriterOptions: TJsonWriterOptions;
begin
  Result.Pretty := False;
  Result.Indent := '  ';
  Result.EscapeNonAscii := False;
  Result.SortKeys := False;
  Result.EscapeForHtml := False;
  Result.AllowNonFiniteNumbers := False;
  Result.LineDelimited := False;
end;

function PrettyJsonWriterOptions: TJsonWriterOptions;
begin
  Result := DefaultJsonWriterOptions;
  Result.Pretty := True;
end;

end.
