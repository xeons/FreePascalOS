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
  A classic script's work done before it runs, on any thread: its text
  decoded from UTF-8 and parsed, its identifiers resolved. The syntax
  tree touches no runtime, heap or atom table (the lexer interns names
  per source), so a page can parse a big script on another thread while
  its own thread does other work, and compile the tree when the script
  runs (TJsEngine.EvaluatePrepared): only the compiler needs the realm.

  A script that does not parse keeps no tree: the engine compiles its
  text again when it runs, which reports the error as usual.
}
unit Js.PreparedScripts;

{$mode objfpc}
{$H+}

interface

uses
  Js.Ast,
  Js.Parser;

type
  TJsPreparedScript = class
  private
    FUtf8Source: string;
    FSource: UnicodeString;
    FArena: TJsAstArena;
    FParser: TJsParser;
    FProgram: TJsNode;
  public
    { Source: the script's UTF-8 text (copied). }
    constructor Create(const Utf8Source: string);
    destructor Destroy; override;
    { Decodes and parses (any thread, once). }
    procedure Parse;
    { Gives the tree to the compiler: Parsed is False afterwards. }
    procedure TakeProgram(out Program_: TJsNode);
    function Parsed: Boolean;
    property Source: UnicodeString read FSource;
    property Utf8Source: string read FUtf8Source;
  end;

implementation

uses
  SysUtils,
  Js.Compiler;

constructor TJsPreparedScript.Create(const Utf8Source: string);
begin
  inherited Create;
  FUtf8Source := Utf8Source;
end;

destructor TJsPreparedScript.Destroy;
begin
  FParser.Free;
  FArena.Free;
  inherited Destroy;
end;

procedure TJsPreparedScript.Parse;
begin
  if FArena <> nil then
    Exit;
  FSource := UTF8Decode(FUtf8Source);
  FArena := TJsAstArena.Create;
  FParser := TJsParser.Create(FSource, FArena);
  try
    FProgram := FParser.ParseProgram(False);
    ResolveScriptProgram(FProgram);
  except
    { Not parsed: compiled again from the text when it runs. }
    FProgram := nil;
  end;
end;

procedure TJsPreparedScript.TakeProgram(out Program_: TJsNode);
begin
  Program_ := FProgram;
  FProgram := nil;
end;

function TJsPreparedScript.Parsed: Boolean;
begin
  Result := FProgram <> nil;
end;

end.
