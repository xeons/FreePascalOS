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
  Printing's script side: window.print() reaches the host (the
  executor's OnPrint), once per call, and beforeprint and afterprint
  fired at the window reach both an onbeforeprint handler and an
  afterprint listener (WebView.Engine.Printing fires them around the
  print layout).
}
unit WebLoadTest.Printing;

{$mode objfpc}
{$H+}

interface

procedure RunPrintingTests;

implementation

uses
  SysUtils,
  TestChecks,
  Web.Dom,
  Web.Loading.Contexts,
  Web.Loading.ResourceSink,
  Web.Navigation.Navigables,
  Web.Script.PageScripting,
  WebLoadTest.Server;

const
  PrintingPage = '<!doctype html><title>t</title><body><script>' +
    'onbeforeprint = function () { document.title = "before" };' +
    'addEventListener("afterprint", function () { document.body.setAttribute("data-after", "1") });' +
    'window.print(); window.print(); document.body.setAttribute("data-printed", "1");' +
    '</script></body>';

type
  TPrintConditions = class
  public
    Navigable: TNavigable;
    PrintCalls: Integer;
    function Loaded: Boolean;
    procedure Printed;
  end;

function TPrintConditions.Loaded: Boolean;
begin
  Result := (Navigable.ActiveDocument <> nil) and (Navigable.State = LoadingComplete);
end;

procedure TPrintConditions.Printed;
begin
  Inc(PrintCalls);
end;

procedure CheckPrintingScripts;
var
  Environment: TTestEnvironment;
  Conditions: TPrintConditions;
  Sink: TNullResourceSink;
  Navigable: TNavigable;
  Executor: TPageScriptExecutor;
  Document: TDocument;
begin
  Environment := TTestEnvironment.Create;
  Conditions := TPrintConditions.Create;
  Sink := TNullResourceSink.Create;
  Navigable := TNavigable.Create(Environment.Fetcher, Sink, DefaultLoadingSettings);
  Executor := TPageScriptExecutor.Create(Navigable);
  Executor.OnPrint := @Conditions.Printed;
  Navigable.Executor := Executor;
  Conditions.Navigable := Navigable;
  try
    Environment.Site.AddRoute('p.test/', 200, 'Content-Type: text/html', PrintingPage);
    Navigable.NavigateTo('https://p.test/');
    Check(Environment.RunUntil(@Conditions.Loaded), 'printing: the page loaded');
    Document := Navigable.ActiveDocument;
    if Document = nil then
      Exit;
    Check((Conditions.PrintCalls = 2) and (Document.Body.GetAttribute('data-printed') = '1'),
      'printing: window.print() reaches the host for each call and returns (' + IntToStr(Conditions.PrintCalls) + ')');
    Executor.FireWindowEvent(Document, 'beforeprint');
    Check(Document.Title = 'before', 'printing: onbeforeprint runs (' + Document.Title + ')');
    Check(Document.Body.GetAttribute('data-after') = '', 'printing: afterprint not yet');
    Executor.FireWindowEvent(Document, 'afterprint');
    Check(Document.Body.GetAttribute('data-after') = '1', 'printing: an afterprint listener runs');
  finally
    Navigable.Free;
    Executor.Free;
    Sink.Free;
    Conditions.Free;
    Environment.Free;
  end;
end;

procedure RunPrintingTests;
begin
  CheckPrintingScripts;
end;

end.
