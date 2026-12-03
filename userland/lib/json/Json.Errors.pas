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
  What goes wrong with JSON: text that is not JSON (with where: the
  line, the column and the byte offset), a writer used out of order, a
  value of another kind than asked for, a pointer that names nothing, a
  patch that cannot be applied, an object that does not map.
}
unit Json.Errors;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils;

type
  EJsonError = class(Exception);

  { Where a reader stopped: Line and Column count from 1 (the column in
    characters, not bytes), Offset from 0 in bytes. }
  TJsonTextPosition = record
    Line: Integer;
    Column: Integer;
    Offset: Int64;
  end;

  { Text that is not JSON, or not under the reader's options and limits.
    Message says where ("line 3, column 7: ..."); Reason says only what. }
  EJsonParseError = class(EJsonError)
  private
    FPosition: TJsonTextPosition;
    FReason: string;
  public
    constructor CreateAt(const Where: TJsonTextPosition; const Why: string);
    property Position: TJsonTextPosition read FPosition;
    property Line: Integer read FPosition.Line;
    property Column: Integer read FPosition.Column;
    property Offset: Int64 read FPosition.Offset;
    property Reason: string read FReason;
  end;

  { The streaming writer used out of order (a value where a key belongs,
    an end without a beginning), or a value JSON cannot hold. }
  EJsonWriteError = class(EJsonError);

  { A value asked for as a kind it is not, or an edit a value refuses. }
  EJsonValueError = class(EJsonError);

  { A JSON Pointer that is malformed or names nothing. }
  EJsonPointerError = class(EJsonError);

  { A JSON Patch that is malformed, or whose operation failed (the
    document is then left as it was). }
  EJsonPatchError = class(EJsonError);

  { An object or a value that does not map to or from JSON. }
  EJsonMappingError = class(EJsonError);

function JsonTextPosition(Line, Column: Integer; Offset: Int64): TJsonTextPosition;

implementation

function JsonTextPosition(Line, Column: Integer; Offset: Int64): TJsonTextPosition;
begin
  Result.Line := Line;
  Result.Column := Column;
  Result.Offset := Offset;
end;

constructor EJsonParseError.CreateAt(const Where: TJsonTextPosition; const Why: string);
begin
  inherited CreateFmt('line %d, column %d (byte %d): %s', [Where.Line, Where.Column, Where.Offset, Why]);
  FPosition := Where;
  FReason := Why;
end;

end.
