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
  WebLoadTest - checks libweb's loading side on the host (make
  web-load-test): the event loop and timers, the fetch layer, document
  loading, subresources and navigation.

  Prints one line per check and the totals; exits with 1 if any failed.
}
program WebLoadTest;

{$mode objfpc}
{$H+}

uses
  {$ifdef unix}cthreads,{$endif}
  TestChecks,
  WebLoadTest.EventLoop,
  WebLoadTest.FetchRules,
  WebLoadTest.Fetching,
  WebLoadTest.Loading,
  WebLoadTest.Rendering,
  WebLoadTest.Scripting,
  WebLoadTest.Xhtml,
  WebLoadTest.Editing,
  WebLoadTest.Pointer,
  WebLoadTest.Frames,
  WebLoadTest.LazyFrames,
  WebLoadTest.FileSubmission,
  WebLoadTest.Feeds,
  WebLoadTest.CodeCache,
  WebLoadTest.IsolatedWorlds,
  WebLoadTest.Printing,
  WebLoadTest.BrowserFeatures,
  WebLoadTest.Workers,
  WebLoadTest.Security,
  WebLoadTest.Canvas,
  SysUtils,
  Web.Bindings.Context,
  Web.Navigation.Pages;

begin
  { JS_GC_STRESS: the script engines collect every 16 KiB. }
  if GetEnvironmentVariable('JS_GC_STRESS') <> '' then
    ContextHeapThreshold := 16 * 1024;
  { "editing": only the editing fuzz test (to debug it). }
  if ParamStr(1) = 'editing' then
  begin
    RunEditingTests;
    FinishChecks('web load test (editing)');
    Exit;
  end;
  { "workers": only the worker tests. }
  if ParamStr(1) = 'workers' then
  begin
    RunWorkerTests;
    FinishChecks('web load test (workers)');
    Exit;
  end;
  { "pointer": only the pointer fuzz test. }
  if ParamStr(1) = 'pointer' then
  begin
    RunPointerTests;
    FinishChecks('web load test (pointer)');
    Exit;
  end;
  { "security": only the WebSocket and CSP tests. }
  if ParamStr(1) = 'security' then
  begin
    RunSecurityTests;
    FinishChecks('web load test (security)');
    Exit;
  end;
  { "canvas": only the canvas page test. }
  if ParamStr(1) = 'canvas' then
  begin
    RunCanvasTests;
    FinishChecks('web load test (canvas)');
    Exit;
  end;
  { "isolated": only the isolated world tests. }
  if ParamStr(1) = 'isolated' then
  begin
    RunIsolatedWorldTests;
    FinishChecks('web load test (isolated worlds)');
    Exit;
  end;
  { "codecache": only the code cache tests. }
  if ParamStr(1) = 'codecache' then
  begin
    RunCodeCacheTests;
    FinishChecks('web load test (code cache)');
    Exit;
  end;
  RunEventLoopTests;
  RunFetchRuleTests;
  RunFetchingTests;
  RunLoadingTests;
  RunRenderingTests;
  RunScriptingTests;
  RunXhtmlTests;
  RunFrameTests;
  RunLazyFrameTests;
  RunFileSubmissionTests;
  RunFeedTests;
  RunCodeCacheTests;
  RunIsolatedWorldTests;
  RunPrintingTests;
  RunEditingTests;
  RunPointerTests;
  RunBrowserFeatureTests;
  RunWorkerTests;
  RunSecurityTests;
  RunCanvasTests;
  FinishChecks('web load test');
end.
