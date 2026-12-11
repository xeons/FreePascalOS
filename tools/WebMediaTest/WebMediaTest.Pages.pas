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
  A page with media on the test site (WebLoadTest.Server): its script
  writes what happened into #out and ends it with "done"; the fixtures
  (make-fixtures.sh) are served from m.test, with byte ranges.
}
unit WebMediaTest.Pages;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  SysUtils,
  Web.Dom,
  Web.Loading.Contexts,
  Web.Loading.LayoutSink,
  Web.Navigation.Navigables,
  Web.Script.PageScripting,
  WebLoadTest.Server;

type
  TMediaPage = class
  private
    FConsole: string;
    procedure ConsoleMessage(const Level, Text: string);
    function Done: Boolean;
  public
    Environment: TTestEnvironment;
    Sink: TLayoutResourceSink;
    Navigable: TNavigable;
    Executor: TPageScriptExecutor;
    constructor Create;
    destructor Destroy; override;
    { Serves Name from the fixtures at https://m.test/<Name>. }
    procedure Serve(const Name, ContentType: string; Ranges: Boolean = True);
    { Loads Html as https://m.test/page.html and runs it until "done"
      (False on time out); Output is #out's text. }
    function Run(const Html: string; out Output: string; TimeoutMilliseconds: Integer = 15000): Boolean;
    function Evaluate(const Script: string): string;
    function Document: TDocument;
    property Console: string read FConsole;
  end;

var
  FixtureDirectory: string = 'build/tools/web-media-fixtures';

function FixtureText(const Name: string): string;

implementation

uses
  Web.Layout.Resources;

function FixtureText(const Name: string): string;
var
  Stream: TFileStream;
begin
  Result := '';
  Stream := TFileStream.Create(IncludeTrailingPathDelimiter(FixtureDirectory) + Name, fmOpenRead or fmShareDenyNone);
  try
    SetLength(Result, Stream.Size);
    if Stream.Size > 0 then
      Stream.ReadBuffer(Result[1], Stream.Size);
  finally
    Stream.Free;
  end;
end;

constructor TMediaPage.Create;
begin
  inherited Create;
  Environment := TTestEnvironment.Create;
  Sink := TLayoutResourceSink.Create;
  Navigable := TNavigable.Create(Environment.Fetcher, Sink, DefaultLoadingSettings);
  Sink.AttachNavigable(Navigable);
  Executor := TPageScriptExecutor.Create(Navigable);
  Executor.OnConsoleMessage := @ConsoleMessage;
  Navigable.Executor := Executor;
end;

destructor TMediaPage.Destroy;
begin
  if Navigable.ActiveDocument <> nil then
  begin
    Sink.DocumentGoing(Navigable.ActiveDocument);
    FreeDocumentResources(Navigable.ActiveDocument);
  end;
  Navigable.Free;
  Executor.Free;
  Sink.Free;
  Environment.Free;
  inherited Destroy;
end;

procedure TMediaPage.ConsoleMessage(const Level, Text: string);
begin
  FConsole := FConsole + Level + ': ' + Text + LineEnding;
end;

function TMediaPage.Document: TDocument;
begin
  Result := Navigable.ActiveDocument;
end;

function TMediaPage.Done: Boolean;
var
  Output: TElement;
begin
  Result := False;
  if Document = nil then
    Exit;
  Output := Document.GetElementById('out');
  Result := (Output <> nil) and (Pos('done', Output.TextContent) > 0);
end;

procedure TMediaPage.Serve(const Name, ContentType: string; Ranges: Boolean);
var
  Route: TTestRoute;
begin
  Route := Environment.Site.AddRoute('m.test/' + Name, 200, 'Content-Type: ' + ContentType,
    FixtureText(Name));
  Route.Ranges := Ranges;
end;

function TMediaPage.Run(const Html: string; out Output: string; TimeoutMilliseconds: Integer): Boolean;
var
  Element: TElement;
begin
  FConsole := '';
  Environment.Site.AddRoute('m.test/page.html', 200, 'Content-Type: text/html',
    '<!DOCTYPE html><body><p id=out></p>' + Html + '</body>');
  Navigable.NavigateTo('https://m.test/page.html');
  Result := Environment.RunUntil(@Done, TimeoutMilliseconds);
  Output := '';
  if Document <> nil then
  begin
    Element := Document.GetElementById('out');
    if Element <> nil then
      Output := Element.TextContent;
  end;
end;

function TMediaPage.Evaluate(const Script: string): string;
begin
  Result := '';
  if Document <> nil then
    with Executor.ContextOf(Document) do
      Result := Engine.ToText(Engine.Evaluate(Script, 'test'));
end;

end.
