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

  The resource semantics are translated from uBlock Origin
  (https://github.com/gorhill/uBlock), Copyright (C) 2014-present
  Raymond Hill, under the GNU General Public License version 3.
}

{
  Reads uBO's resources from a checkout of its sources (never part of
  this repository: ~/Downloads/sources/ublock-origin/uBlock), on the
  build machine, for the image compiler:

  - its redirect resources: src/js/redirect-resources.js names them,
    with their aliases; the files are in src/web_accessible_resources;
  - its scriptlet library, src/js/resources/: the modules are run in
    libjavascript (as uBO's own build runs them) and each registered
    scriptlet's function is taken with its source text
    (Function.prototype.toString, which is what uBO injects), its
    aliases, the helper functions it depends on, its world and whether
    only trusted lists may use it.

  The image then carries them all; the browser needs no uBO files.
}
unit ContentBlocking.ResourceLoader;

{$mode objfpc}
{$H+}

interface

uses
  ContentBlocking.Resources;

{ uBO's resources from UboDirectory (the checkout's top). False, with
  ErrorText, when they cannot be read. }
function LoadUboResources(const UboDirectory: string; out Resources: TFilterResourceArray;
  out ErrorText: string): Boolean;

{ uBO's MIME type for a resource name (its mimeFromName). }
function MimeTypeOfResource(const Name: string): string;

implementation

uses
  SysUtils,
  Classes,
  Js.Modules,
  Js.Engine,
  ContentBlocking.ImageFormat;

type
  TModuleFiles = class
  public
    procedure Fetch(Fetch: TJsModuleFetch);
  end;

function ReadWholeFile(const FileName: string; out Text: string): Boolean;
var
  Stream: TFileStream;
begin
  Text := '';
  Result := False;
  try
    Stream := TFileStream.Create(FileName, fmOpenRead or fmShareDenyNone);
    try
      SetLength(Text, Stream.Size);
      if Length(Text) > 0 then
        Stream.ReadBuffer(Text[1], Length(Text));
      Result := True;
    finally
      Stream.Free;
    end;
  except
    on Exception do
      Result := False;
  end;
end;

procedure TModuleFiles.Fetch(Fetch: TJsModuleFetch);
var
  Source: string;
begin
  if ReadWholeFile(Fetch.Key, Source) then
    Fetch.Succeed(Source)
  else
    Fetch.Fail('cannot read ' + Fetch.Key);
end;

function MimeTypeOfResource(const Name: string): string;
var
  Extension: string;
begin
  Extension := LowerCase(ExtractFileExt(Name));
  case Extension of
    '.gif': Result := 'image/gif';
    '.html': Result := 'text/html';
    '.js': Result := 'text/javascript';
    '.json': Result := 'application/json';
    '.mp3': Result := 'audio/mp3';
    '.mp4': Result := 'video/mp4';
    '.png': Result := 'image/png';
    '.css': Result := 'text/css';
    '.xml': Result := 'text/xml';
  else
    Result := 'text/plain';
  end;
end;

const
  { Run as a module beside uBO's: lists what it registers, one record
    per line, fields separated by U+0001 (none of them has either). }
  BootstrapSource =
    'import redirectable from ''./redirect-resources.js'';' + LineEnding +
    'import { builtinScriptlets } from ''./resources/scriptlets.js'';' + LineEnding +
    'const names = a => a === undefined ? '''' : (Array.isArray(a) ? a : [ a ]).join('','');' + LineEnding +
    'const lines = [];' + LineEnding +
    'for ( const [ name, details ] of redirectable ) {' + LineEnding +
    '  lines.push([ ''R'', name, names(details.alias), details.params ? ''p'' : '''',' + LineEnding +
    '    details.requiresTrust ? ''t'' : '''' ].join(''\u0001''));' + LineEnding +
    '}' + LineEnding +
    'for ( const s of builtinScriptlets ) {' + LineEnding +
    '  lines.push([ ''S'', s.name, names(s.aliases), s.fn.name, names(s.dependencies),' + LineEnding +
    '    s.world === ''ISOLATED'' ? ''i'' : '''', s.requiresTrust ? ''t'' : '''',' + LineEnding +
    '    encodeURIComponent(s.fn.toString()) ].join(''\u0001''));' + LineEnding +
    '}' + LineEnding +
    'globalThis.uboResourceListing = lines.join(''\n'');' + LineEnding;

function SplitFields(const Line: string): TStringArray;
var
  Start, Index: Integer;
begin
  Result := nil;
  Start := 1;
  for Index := 1 to Length(Line) + 1 do
    if (Index > Length(Line)) or (Line[Index] = #1) then
    begin
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := Copy(Line, Start, Index - Start);
      Start := Index + 1;
    end;
end;

function DecodeComponent(const Text: string): string;
var
  Index, Place: Integer;
begin
  Result := '';
  SetLength(Result, Length(Text));
  Place := 0;
  Index := 1;
  while Index <= Length(Text) do
  begin
    Inc(Place);
    if (Text[Index] = '%') and (Index + 2 <= Length(Text)) then
    begin
      Result[Place] := Chr(StrToInt('$' + Copy(Text, Index + 1, 2)));
      Inc(Index, 3);
    end
    else
    begin
      Result[Place] := Text[Index];
      Inc(Index);
    end;
  end;
  SetLength(Result, Place);
end;

function LoadUboResources(const UboDirectory: string; out Resources: TFilterResourceArray;
  out ErrorText: string): Boolean;
var
  Engine: TJsEngine;
  Files: TModuleFiles;
  Listing: string;
  Lines: TStringList;
  Fields: TStringArray;
  Index: Integer;
  Resource: TFilterResource;
  SourceDirectory, Body: string;
begin
  Resources := nil;
  ErrorText := '';
  Result := False;
  SourceDirectory := IncludeTrailingPathDelimiter(UboDirectory) + 'src' + PathDelim;
  if not FileExists(SourceDirectory + 'js' + PathDelim + 'redirect-resources.js') then
  begin
    ErrorText := 'no uBO sources in ' + UboDirectory;
    Exit;
  end;
  Engine := TJsEngine.Create(TJsEngine.DefaultOptions);
  Files := TModuleFiles.Create;
  Lines := TStringList.Create;
  try
    Engine.ModuleFetcher := @Files.Fetch;
    try
      Engine.EvaluateModule(BootstrapSource, SourceDirectory + 'js' + PathDelim + 'resource-listing.js');
      Engine.RunJobs;
      Listing := Engine.ToText(Engine.Evaluate('globalThis.uboResourceListing', '<listing>'));
    except
      on Error: Exception do
      begin
        ErrorText := 'uBO''s resource modules: ' + Error.Message;
        Exit;
      end;
    end;
    if (Listing = '') or (Listing = 'undefined') then
    begin
      ErrorText := 'uBO''s resource modules registered nothing';
      Exit;
    end;
    Lines.Text := Listing;
    for Index := 0 to Lines.Count - 1 do
    begin
      Fields := SplitFields(Lines[Index]);
      Resource := Default(TFilterResource);
      if (Length(Fields) = 5) and (Fields[0] = 'R') then
      begin
        { "click2load.html" needs an extension page of its own. }
        if Fields[3] = 'p' then
          Continue;
        if not ReadWholeFile(SourceDirectory + 'web_accessible_resources' + PathDelim + Fields[1], Body) then
          Continue;
        Resource.Name := Fields[1];
        Resource.Aliases := Fields[2];
        Resource.MimeType := MimeTypeOfResource(Fields[1]);
        Resource.Body := Body;
        Resource.Flags := ResourceRedirectable;
        if Fields[4] = 't' then
          Resource.Flags := Resource.Flags or ResourceRequiresTrust;
      end
      else if (Length(Fields) = 8) and (Fields[0] = 'S') then
      begin
        Resource.Name := Fields[1];
        Resource.Aliases := Fields[2];
        Resource.FunctionName := Fields[3];
        Resource.Dependencies := Fields[4];
        Resource.MimeType := 'text/javascript';
        Resource.Body := DecodeComponent(Fields[7]);
        Resource.Flags := ResourceScriptlet;
        if Fields[5] = 'i' then
          Resource.Flags := Resource.Flags or ResourceIsolatedWorld;
        if Fields[6] = 't' then
          Resource.Flags := Resource.Flags or ResourceRequiresTrust;
      end
      else
        Continue;
      SetLength(Resources, Length(Resources) + 1);
      Resources[High(Resources)] := Resource;
    end;
    Result := Length(Resources) > 0;
    if not Result then
      ErrorText := 'no resources read';
  finally
    Lines.Free;
    Files.Free;
    Engine.Free;
  end;
end;

end.
