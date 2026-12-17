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
  webbrowse: the browser engine on the Linux host, for debugging real
  sites. It loads a URL with the real pipeline (TWebPage over libhttp
  and libtls on host sockets with the host's roots, the layout sink,
  page scripting, the event loop driven like the web view), waits for
  the load event and quiet (or the timeout), and writes what is asked:

    webbrowse [options] URL

    -o FILE.png    a PNG of the viewport (--full: the whole page)
    -w WIDTH       viewport width in CSS pixels (1280)
    -h HEIGHT      viewport height (800)
    -s SCALE       device pixel ratio (1)
    -y OFFSET      scroll the viewport down this far before painting
    --resize WxH   resize the viewport once the page is quiet, then wait again
    --full         paint the whole document height (up to 30000 px)
    -l FILE        the layout tree ("-": standard output)
    --dom FILE     the document serialized as HTML ("-": standard output)
    -c             console messages
    -n             network requests (timing, status, protocol, bytes)
    -b IMAGE       the content blocker with this filter image (a system
                   disk's build/ARCH/user/filters/default-filters.image)
    --live         each request as it ends, on standard error
    --capture PATTERN FILE  the requests whose URL contains PATTERN, with
                   their request bodies and the start of their responses,
                   as JSON (base64 bodies) in FILE at the end
    -p             time in each phase (parse, style, layout, paint, script)
    -m             peak memory
    -t SECONDS     give up after this long (60)
    -q MS          quiet time after load that counts as done (500)
    --stall SECONDS  the watchdog reports a page thread stuck this long (5)
    --script-limit MS  the slow script limit (10000)
    --no-script    scripting off
    --every-frame  lay out at every frame as soon as anything is due (no
                   render-blocking style sheets, no parser batches)
    -e JS          evaluate JS once the page is quiet; print the result
    --missing FILE what page scripts looked for on platform objects (the
                   window, wrappers, interface prototypes) and did not
                   find, with counts (features a site probes and lacks),
                   and the errors the engine threw
    --reads FILE   every property page scripts read on platform objects
    --preload FILE run this script in every document (frames too) before
                   the page's own scripts (watching a site from inside)
    --do STEP      then what a user does, each step once the page is quiet
                   again (or after 10 s): eval:JS, type:TEXT (\n is Enter),
                   key:NAME (Enter, ArrowDown, ctrl+KeyA), click:SELECTOR,
                   wait:MS, shot:FILE.png; the pointer as the web view
                   moves it (viewport CSS px): scroll:DY, hover:X,Y,
                   press:X,Y, move:X,Y, release:X,Y, drag:X1,Y1,X2,Y2,
                   dblclick:X,Y, tripleclick:X,Y, selectall, copy;
                   scroll:top|bottom, scrollby:DY (the viewport itself),
                   hover:SELECTOR (to its middle), hoverat:X,Y, back, forward
    --patience MS  how long a step waits for quiet before it goes on (10000)
    --echo-console each console message on standard output as it comes
    --finish-on PREFIX  done at the first console message starting with
                   PREFIX (a test harness's report), not when quiet
    --map-host DOMAIN=ADDRESS  DOMAIN and its subdomains connect to
                   ADDRESS without a lookup (a local test server)
    --trust-ca FILE  also trust the PEM certificate authorities in FILE
                   (a local test server's CA)
    -f FONTDIR     font directory (userland/data/fonts)
    --user-fonts DIR  families beside the system's (one subdirectory each)
    --hover N      once quiet, move the pointer down the viewport in N steps
                   (:hover on the chain under it) and time each move
    --profile      sample the page thread every millisecond; print the
                   functions it spent its time in
    --profile-stacks FILE  with --profile: every sample's time and
                   functions, one line each (for windows and call trees)
    --script-cache DIR  keep big scripts' compiled code in DIR and use
                   it on later runs (the code cache; Web.Script.CodeCache)
    --heap-profile where the page thread's memory still in use at the
                   end was allocated (sampled)
    -v             progress on standard error

  A Pascal exception the script engine turns into an InternalError (an
  engine bug) prints its back trace on standard error (the first five).

  Exit status: 0 loaded, 1 navigation failed, 2 timed out, 3 hung
  (the watchdog gave up).
}
program WebBrowse;

{$mode objfpc}
{$H+}

uses
  cthreads,
  SysUtils,
  Js.Runtime,
  Web.Bindings.Context,
  Web.MemoryPressure,
  Web.Script.Watchdog,
  Web.Script.CodeCache,
  WebView.ContentBlocking,
  WebView.ContentBlocking.Pages,
  Web.UserAgent,
  WebBrowse.HostNetwork,
  WebBrowse.Preload,
  WebBrowse.MissingProperties,
  WebBrowse.Sampler,
  WebBrowse.Session;

var
  Options: TBrowseOptions;
  Index: Integer;
  Argument: string;
  ScriptFaultsReported: Integer = 0;
  BrowseResult: Integer;

{ A Pascal exception the script engine turned into an InternalError is
  an engine bug: its back trace on standard error (the first few). }
procedure ReportScriptFault(Fault: Exception);
var
  Frame: Integer;
  Frames: PCodePointer;
begin
  Inc(ScriptFaultsReported);
  if ScriptFaultsReported > 5 then
    Exit;
  WriteLn(StdErr, 'webbrowse: a Pascal exception under a script: ', Fault.ClassName, ': ', Fault.Message);
  WriteLn(StdErr, BackTraceStrFunc(ExceptAddr));
  Frames := ExceptFrames;
  for Frame := 0 to ExceptFrameCount - 1 do
    WriteLn(StdErr, BackTraceStrFunc(Frames[Frame]));
end;

procedure Usage(const Problem: string = '');
begin
  { What was wrong first: an option and its value given as one argument
    ("-b FILE" quoted, or a shell variable zsh does not split) reads as
    an unknown option. }
  if Problem <> '' then
    WriteLn(StdErr, 'webbrowse: ', Problem);
  WriteLn(StdErr, 'usage: webbrowse [-o OUT.png] [-w W] [-h H] [-s SCALE] [-y Y] [--full] [-l FILE] [--dom FILE] [-c] [-n] [-b FILTER-IMAGE]');
  WriteLn(StdErr, '         [--live] [--capture PATTERN FILE] [-p] [-m] [-t SECONDS] [-q MS] [--stall S] [--memory-limit MIB] [--no-script] [--every-frame] [-e JS] [--do STEP]... [-f FONTDIR] [--user-fonts DIR] [--user-agent NAME] [-v] URL');
  Halt(2);
end;

function NextArgument: string;
begin
  if Index >= ParamCount then
    Usage(ParamStr(Index) + ' needs a value');
  Inc(Index);
  Result := ParamStr(Index);
end;

begin
  PascalExceptionReporter := @ReportScriptFault;
  Options := DefaultBrowseOptions;
  Index := 1;
  while Index <= ParamCount do
  begin
    Argument := ParamStr(Index);
    if Argument = '-o' then
      Options.PngFile := NextArgument
    else if Argument = '-w' then
      Options.Width := StrToFloatDef(NextArgument, 1280)
    else if Argument = '-h' then
      Options.Height := StrToFloatDef(NextArgument, 800)
    else if Argument = '-s' then
      Options.Scale := StrToFloatDef(NextArgument, 1)
    else if Argument = '-y' then
      Options.ScrollY := StrToFloatDef(NextArgument, 0)
    else if Argument = '--resize' then
    begin
      Argument := NextArgument;
      Options.ResizeWidth := StrToFloatDef(Copy(Argument, 1, Pos('x', Argument) - 1), 0);
      Options.ResizeHeight := StrToFloatDef(Copy(Argument, Pos('x', Argument) + 1, MaxInt), 0);
    end
    else if Argument = '--full' then
      Options.WholePage := True
    else if Argument = '-l' then
      Options.LayoutFile := NextArgument
    else if Argument = '--dom' then
      Options.DomFile := NextArgument
    else if Argument = '-c' then
      Options.ShowConsole := True
    else if Argument = '-n' then
      Options.ShowNetwork := True
    else if Argument = '-b' then
    begin
      { The content blocker, with a filter image (a system disk's
        build/ARCH/user/filters/default-filters.image). }
      Argument := NextArgument;
      if not FileExists(Argument) then
        Usage('no filter image "' + Argument + '" (make system-disk builds it)');
      StartContentBlocking(Argument);
    end
    else if Argument = '--live' then
      Options.LiveNetwork := True
    else if Argument = '--capture' then
    begin
      Options.CapturePattern := NextArgument;
      Options.CaptureFile := NextArgument;
    end
    else if Argument = '-p' then
      Options.ShowPhases := True
    else if Argument = '-m' then
      Options.ShowMemory := True
    else if Argument = '-t' then
      Options.TimeoutSeconds := StrToFloatDef(NextArgument, 60)
    else if Argument = '-q' then
      Options.QuietMilliseconds := StrToFloatDef(NextArgument, 500)
    else if Argument = '--stall' then
      Options.StallSeconds := StrToIntDef(NextArgument, 5)
    else if Argument = '--memory-limit' then
    begin
      { As a content process with this limit (MiB): the script heap's
        share and new frames without scripts near it. }
      ProcessMemoryLimit := StrToInt64Def(NextArgument, 0) * 1024 * 1024;
      ContextHeapLimit := ProcessMemoryLimit div 8 * 5;
    end
    else if Argument = '--script-limit' then
      ScriptRunLimitMilliseconds := StrToQWordDef(NextArgument, DefaultScriptRunLimitMilliseconds)
    else if Argument = '--no-script' then
      Options.Scripting := False
    else if Argument = '--every-frame' then
      Options.EveryFrame := True
    else if Argument = '-e' then
      Options.EvalSource := NextArgument
    else if Argument = '--echo-console' then
      Options.EchoConsole := True
    else if Argument = '--finish-on' then
      Options.FinishMarker := NextArgument
    else if Argument = '--map-host' then
    begin
      Argument := NextArgument;
      if Pos('=', Argument) < 2 then
        Usage('--map-host takes DOMAIN=ADDRESS');
      MapHostToAddress(Copy(Argument, 1, Pos('=', Argument) - 1), Copy(Argument, Pos('=', Argument) + 1, MaxInt));
    end
    else if Argument = '--trust-ca' then
      TrustCertificateFile(NextArgument)
    else if Argument = '--missing' then
      InstallMissingPropertyLog(NextArgument)
    else if Argument = '--reads' then
      InstallPropertyReadLog(NextArgument)
    else if Argument = '--preload' then
      InstallPreloadScript(NextArgument)
    else if Argument = '--do' then
    begin
      SetLength(Options.Steps, Length(Options.Steps) + 1);
      Options.Steps[High(Options.Steps)] := NextArgument;
    end
    else if Argument = '--patience' then
      Options.StepPatienceMilliseconds := StrToFloatDef(NextArgument, 10000)
    else if Argument = '-f' then
      Options.FontDirectory := NextArgument
    else if Argument = '--user-fonts' then
      Options.UserFontDirectory := NextArgument
    else if Argument = '--hover' then
      Options.HoverMoves := StrToIntDef(NextArgument, 0)
    else if Argument = '--profile' then
      Options.Profile := True
    else if Argument = '--profile-stacks' then
    begin
      Options.Profile := True;
      ProfileStacksFile := NextArgument;
    end
    else if Argument = '--script-cache' then
      ScriptCodeStore := TFolderScriptCodeStore.Create(NextArgument)
    else if Argument = '--heap-profile' then
      Options.HeapProfile := True
    else if Argument = '--user-agent' then
    begin
      Argument := NextArgument;
      Options.UserAgent := EngineUserAgentVariant(Argument);
      if Options.UserAgent = '' then
        Usage('--user-agent takes one of: ' + EngineUserAgentVariantNames);
    end
    else if Argument = '-v' then
      Options.Verbose := True
    else if (Argument <> '') and (Argument[1] = '-') then
      Usage('unknown option "' + Argument + '"')
    else if Options.Url = '' then
      Options.Url := Argument
    else
      Usage('a second URL "' + Argument + '" (the first: "' + Options.Url + '")');
    Inc(Index);
  end;
  if Options.Url = '' then
    Usage('no URL');
  { JS_GC_STRESS: the script engines collect every 16 KiB (finds values
    the collector does not see). }
  if GetEnvironmentVariable('JS_GC_STRESS') <> '' then
    ContextHeapThreshold := 16 * 1024;
  BrowseResult := RunBrowse(Options);
  WriteMissingPropertyLog;
  FreeAndNil(ScriptCodeStore);
  Halt(BrowseResult);
end.
