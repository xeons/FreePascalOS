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
  browser - Tuxcat, the web browser

  browser [ADDRESS...]

  A tab per ADDRESS (as typed in the location bar: a URL, a host, a
  path), else the home page (about:home unless set), or the session of
  last time after a crash or when the startup setting says so. Tabs (Ctrl+T,
  Ctrl+W, Ctrl+Tab, a middle click on a link), the address bar
  (Ctrl+L; not an address: the search URL if one is set, else a page
  saying so), back, forward, reload and stop, home, the bookmarks bar
  and menu (Ctrl+D), the history (about:history, Ctrl+H), downloads to
  ~/Downloads (about:downloads, Ctrl+J), find (Ctrl+F, F3), zoom
  (Ctrl++, Ctrl+-, Ctrl+0) and settings (Tools > Settings: home page,
  search URL, HTTP/3, JavaScript, the bookmarks bar). HTTP/3 comes from
  libquic. Prints what happens, a line each, for tests:

    tabs N               the number of tabs changed
    go URL               an address was gone to
    not-an-address TEXT  the address bar's text is no address
    location URL         a tab's page is now at URL
    title TEXT           a page's title
    state STATE          requesting, receiving, interactive, complete
    loaded URL           a page finished loading
    icon WxH             a page's icon arrived
    link URL             a link was followed
    found TEXT / not-found TEXT   find in page
    zoom PERCENT         the zoom changed
    bookmarked URL / unbookmarked URL
    download NAME started|done|failed|cancelled
    alert TEXT / confirm TEXT / prompt TEXT   a page's prompts
    console LEVEL TEXT   a page's console
    failed URL REASON    a page could not be loaded
    process WHAT N tab I a tab's content process: started PID, crashed
                         STATUS, hung, responsive, wait, stop,
                         script-interrupted COUNT
    exit                 the browser ends

  Pages run in content processes (/bin/webcontent, one per site,
  sandboxed). about:crash crashes the tab's process, about:kill ends it
  and about:hang makes it stop answering: for tests of what the browser
  does then (the tab shows it crashed, or a bar to wait or stop it).

  The units are in userland/apps/browser (Browser.MainWindow and its parts).
}
program Browser;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Windowing.Windows,
  Http3.SystemConnections,
  WebView.Types,
  WebView.Network,
  WebView.Control,
  WebView.ContentProcesses,
  WebView.ContentBlocking,
  { Media playback for pages shown in this process. }
  WebMedia.Contents,
  Configuration.ProgramMenuLists,
  Configuration.ProgramMenus,
  Browser.Settings,
  Browser.BlockerService,
  Browser.Application;

var
  Index: Integer;
  Settings: TBrowserSettings;
  Addresses: TStringArray;
{ What the browser's menu on the taskbar offers besides its pages. }
procedure OfferTasks;
var
  Tasks: TProgramTasks;
begin
  Tasks := nil;
  Insert(ProgramTask('New window', 'about:home', 'action-new'), Tasks, Length(Tasks));
  Insert(ProgramTask('Downloads', 'about:downloads', 'folder-downloads'), Tasks, Length(Tasks));
  Insert(ProgramTask('History', 'about:history', 'recent'), Tasks, Length(Tasks));
  SetProgramTasksHere(Tasks);
end;

begin
  EnableHttp3;
  OfferTasks;
  Settings := LoadBrowserSettings;
  if not Settings.SeparateProcesses then
    DefaultWebViewProcessModel := ProcessModelInProcess;
  ContentProcesses.Sandboxed := Settings.Sandbox;
  { Pages loaded in this process (no separate processes) are filtered
    here; content processes start their own blocker. }
  ContentProcesses.BlockContent := Settings.BlockContent;
  if Settings.BlockContent then
    StartContentBlocking;
  ContentProcesses.HangTimeoutMilliseconds := QWord(Settings.HangTimeoutSeconds) * 1000;
  ContentProcesses.ScriptRunLimitMilliseconds := QWord(Settings.ScriptRunLimitSeconds) * 1000;
  BrowserApp := TBrowserApplication.Create;
  Addresses := nil;
  SetLength(Addresses, ParamCount);
  for Index := 1 to ParamCount do
    Addresses[Index - 1] := ParamStr(Index);
  { The user's lists, rules and filters, for every page from the first. }
  if Settings.BlockContent then
    BlockerService.Start(True);
  BrowserApp.Start(Addresses);
  BrowserApp.ApplySettings;
  RunMessageLoop;
  FreeBlockerService;
  FreeContentProcesses;
end.
