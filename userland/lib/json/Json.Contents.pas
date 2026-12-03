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
  The contents of libjson.so: JSON read strictly by RFC 8259 (or with
  comments, trailing commas, non-finite numbers and line-delimited
  values when asked), into a document model, through a pull reader or
  fed in pieces to a push parser; written by a streaming writer; JSON
  Pointer, JSON Patch, JSON Merge Patch, and objects mapped to and from
  JSON through RTTI.

  Compiling this unit compiles every unit of the library; programs use
  the individual units. The units build on the host too (tools/JsonTest).
}
unit Json.Contents;

{$mode objfpc}

interface

uses
  Json.Errors,
  Json.Options,
  Json.Utf8,
  Json.TextBuffers,
  Json.Numbers,
  Json.Scanner,
  Json.KeyIndex,
  Json.Values,
  Json.ValueTrees,
  Json.ValuePaths,
  Json.Pointer,
  Json.Escaping,
  Json.Writer,
  Json.Serialization,
  Json.TreeBuilder,
  Json.Parsing,
  Json.PushParser,
  Json.Reader,
  Json.Patch,
  Json.MergePatch,
  Json.ObjectMapping;

implementation

end.
