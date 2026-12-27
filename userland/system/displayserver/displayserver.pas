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
  displayserver - owns the screen and the input, and draws the windows
  of the programs that connect to it

  displayserver [--check-moves] [--check-presents] [--statistics]

  Takes every display and the input devices (the text console gives
  them up meanwhile), creates the port "display" (Windowing.Protocol) and
  serves the programs that connect: their windows, framed and stacked,
  composed with the pointer on the desktop, the input routed to them.
  Gives each display the mode and scale the system's settings keep for
  it, and the mouse the system's settings (Server.RememberedSettings),
  with a line for each, and follows them while it runs
  (Server.LiveSettings): a display's mode or scale, and the mouse's and
  keyboards' settings, changed in the system's settings are applied at
  once. Prints a line for each display after the first, then
  "displayserver: ready" (with the first display's size, DPI and scale)
  once it serves, then how each display is presented (damaged rectangles
  copied to the framebuffer, or also flushed to a device that needs it;
  the pointer drawn by the device or by the server), then how many of
  the pointer's shapes it read from /lib/pointers; started by the service manager, it tells it it is
  ready then (Sys.ServiceControl). Ends when told to (killed); the console gets the
  screen and keyboards back, and each display the mode it had.

  --check-moves (for testing) draws every screen again after every
  window move and compares it with what copying the moved window's
  pixels left; it prints any difference, and a count after each drag
  of a title bar. --check-presents (for testing) counts and times what
  is put on the screens, and checks that no program draws in a surface
  the server shows (Server.PresentChecks); it prints the counts at most
  once a second. --statistics (for tests) also prints the ten-second
  statistics (Server.FrameStatistics), which otherwise go only to the
  system's log.

  The units are in userland/system/displayserver: Server.Theme (colours and
  metrics), Server.Screen (the displays and their back buffers),
  Server.Desktop (where they are, logical units and pixels),
  Server.Cursor, Server.Presentation and Server.PointerPresenting
  (putting what changed and the pointer on the screens),
  Server.Windows (the window list), Server.Frames, Server.Composer,
  Server.Actions (what is done to windows), Server.Clients (the
  protocol), Server.Input and Server.Scale (changing the scale);
  Server.WindowMoves (copying a moved window), Server.SurfaceReleases
  (answering programs that show a surface of a pair), Server.PresentChecks
  (--check-presents), Server.FrameStatistics (how it keeps up: frames,
  presents, the pointer's delay, every ten seconds in the system's log), Server.TitleButtons and
  Server.DoubleClicks (title bars), Server.MouseSettings,
  Server.PointerShapes, Server.PointerFiles, Server.PointerPictures and
  Server.PointerAreas (the pointer's shapes); Server.WindowStates (minimizing and the
  shell's commands), Server.Shell (the shell's list of windows),
  Server.WorkAreas (what the taskbar leaves), Server.Notifications
  (the notification area's icons), Server.ScreenLock (the screen lock
  and the idle time), Server.RememberedSettings (what it keeps in the
  system's settings) and Server.LiveSettings (following them).
}
program DisplayServer;

{$mode objfpc}{$H+}

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Objects,
  Sys.MemoryStatus,
  Sys.PriorityClasses,
  Sys.Threads,
  Sys.ServiceControl,
  Sys.Streams,
  Util.CommandLine,
  Util.Messages,
  Drawing.Rectangles,
  Windowing.Protocol,
  Windowing.ThemeSettings,
  Server.Screen,
  Server.ScreenPresence,
  Server.Cursor,
  Server.Composer,
  Server.PointerPresenting,
  Server.Clients,
  Server.Input,
  Server.Scale,
  Server.Shell,
  Server.PointerFiles,
  Server.PointerPictures,
  Server.RememberedSettings,
  Server.LiveSettings,
  Server.WindowMoves,
  Server.PresentChecks,
  Server.FrameStatistics,
  Server.SurfaceReleases,
  Server.WindowSettings,
  Server.Responsiveness,
  Server.TitleButtons,
  Server.Touchpad,
  Server.AutoRotation;

const
  Usage: PChar = 'Usage: displayserver [--check-moves] [--check-presents] [--statistics]'#10 +
    'Own the screen and the input, and draw the windows of the programs that connect.'#10;
  OptionCheckMoves = 1;
  OptionCheckPresents = 2;
  OptionStatistics = 3;

var
  Port: Int64;
  Error: LongInt;
  PointerFilesRead: LongInt;
  PointerPicturesRead: LongInt;

{ The shorter of two waits (InfiniteWait is the longest). }
function SoonerWaitTime(First, Second: Int64): Int64;
begin
  if First = InfiniteWait then
    Exit(Second);
  if (Second = InfiniteWait) or (First < Second) then
    Exit(First);
  Result := Second;
end;

{ Serves the handle at Index in the wait's list: the input device (0),
  the port (1), a client's channel (up to ClientsEnd) or a handle of the
  settings. A client is found by its channel: one that left meanwhile is
  not served. }
procedure ServeHandle(const Handles: array of Int64; Index, ClientsEnd: LongInt);
var
  Client: TClient;
begin
  if Index = 0 then
    ProcessInput
  else if Index = 1 then
    AcceptClients(Port)
  else if Index < ClientsEnd then
  begin
    Client := ClientWithChannel(Handles[Index]);
    if Client <> nil then
      ServeClient(Client);
  end
  else
    SettingsHandleReady(Handles[Index]);
end;

{ The place in Handles of the first of those from First on (up to Count)
  that is ready now, without waiting; -1 if none is. }
function NextReadyHandle(const Handles: array of Int64; First, Count: LongInt): LongInt;
var
  Rest: array[0..MaximumWaitHandles - 1] of Int64;
  Index: LongInt;
  Ready: Int64;
begin
  if First >= Count then
    Exit(-1);
  for Index := First to Count - 1 do
    Rest[Index - First] := Handles[Index];
  Ready := WaitForHandles(Slice(Rest, Count - First), 0);
  if Ready < 0 then
    Exit(-1);
  Result := First + LongInt(Ready);
end;

{ Serves the handle the wait named (Ready) and then every other one
  after it that is ready too, before the screen is composed again. The
  wait names only the first ready handle of its list, so serving that
  one alone would let a program that always has something to say (a
  renderer naming a frame damaged thousands of times a second) hold off
  every program after it for ever: a new program's hello and window
  would go unanswered and its answers to pings unread, and it would be
  called not responding. A client that leaves closes its channel, which
  makes the rest of the list stale: the next turn of the loop makes it
  again. }
procedure ServeReadyHandles(const Handles: array of Int64; Ready, ClientsEnd, Count: LongInt);
var
  ClientsBefore: LongInt;
begin
  while Ready >= 0 do
  begin
    ClientsBefore := ClientCount;
    ServeHandle(Handles, Ready, ClientsEnd);
    if ClientCount < ClientsBefore then
      Break;
    Ready := NextReadyHandle(Handles, Ready + 1, Count);
  end;
end;

procedure ServeForever;
var
  Handles: array[0..MaximumWaitHandles - 1] of Int64;
  Count: LongInt;
  Index: LongInt;
  Ready: Int64;
  ClientsEnd: LongInt;
begin
  repeat
    Handles[0] := InputHandle;
    Handles[1] := Port;
    Count := 2;
    for Index := 0 to ClientCount - 1 do
    begin
      Handles[Count] := Clients[Index].Channel;
      Inc(Count);
    end;
    ClientsEnd := Count;
    AddSettingsHandles(Handles, Count);
    ResendSurfaceReleases;
    NoteWaitBegins;
    Ready := WaitForHandles(Slice(Handles, Count), SoonerWaitTime(SoonerWaitTime(SoonerWaitTime(SoonerWaitTime(
      SettingsWaitTime, ResponsivenessWaitTime), TitleButtonFadeWaitTime), TouchpadWaitTime),
      SoonerWaitTime(SoonerWaitTime(SurfaceReleaseWaitTime, ScreenPresenceWaitTime), AutoRotationWaitTime)));
    NoteWaitEnds;
    if (Ready >= 0) and (Ready < Count) then
      ServeReadyHandles(Slice(Handles, Count), LongInt(Ready), ClientsEnd, Count)
    else if Ready = -ErrorInterrupted then
      Break;
    StepTouchpadTimers;
    FollowScreenPresence;
    StepAutoRotation;
    DeliverSettingsChanges;
    CheckClientsResponding;
    TellShellAboutWindows;
    TellProgramsWindowStates;
    RefreshPointerShape;
    StepTitleButtonFades;
    { The pointer's new place goes to the screen with the frame. }
    PresentPointer;
    Compose;
    CheckMovesAgainstFullRedraw;
    EndFrame;
    ReportPresentChecksNow;
  until False;
end;

procedure SayOtherScreens;
var
  Index: LongInt;
begin
  for Index := 1 to ScreenCount - 1 do
    WriteString(StandardOutput, Format('displayserver: display %d: %ux%u at %d,%d, %u DPI, scale %u%%'#10,
      [Index, Screens[Index].Device.Width, Screens[Index].Device.Height, Screens[Index].Bounds.Left,
       Screens[Index].Bounds.Top, Screens[Index].Dpi, Screens[Index].ScalePercent]));
end;

procedure SayPresentation;
var
  Index: LongInt;
begin
  for Index := 0 to ScreenCount - 1 do
    WriteString(StandardOutput, Format('displayserver: display %d presents %s'#10,
      [Index, DescribePresentation(@Screens[Index])]));
end;

procedure ReadOptions;
var
  CommandLine: TCommandLine;
  Code: Integer;
  Value: string;
begin
  CommandLine := TCommandLine.Create([CommandOption(#0, 'check-moves', False, OptionCheckMoves),
    CommandOption(#0, 'check-presents', False, OptionCheckPresents),
    CommandOption(#0, 'statistics', False, OptionStatistics)], Usage);
  while CommandLine.NextOption(Code, Value) do
    if Code = OptionCheckMoves then
      CheckingMoves := True
    else if Code = OptionCheckPresents then
      CheckingPresents := True
    else if Code = OptionStatistics then
      StatisticsOnOutput := True;
  if CommandLine.OperandCount > 0 then
    FailWithUsageHint('no operands are taken');
  CommandLine.Free;
end;

{ The screen must not go when memory runs out: the kernel ends the
  display server only if it is the one asking (needs root; otherwise it
  just stays an ordinary candidate). And it must keep drawing and
  taking input whatever programs do: the System priority class puts its
  threads above every program's (Kernel.PriorityClasses), and lets it
  use the memory kept in reserve. }
procedure ProtectFromMemoryShortage;
var
  Previous: LongInt;
begin
  SetOomScoreAdjust(OomScoreAdjustNever, Previous);
  SetPriorityClass(0, PriorityClassSystem);
  { Input and drawing the screen: interactive work, two levels up, the
    fast cores and the whole clock range (Kernel.ThreadQos). }
  SetThreadQos(ThreadQosInteractive, EveryThreadHandle);
end;

begin
  ProtectFromMemoryShortage;
  ReadOptions;
  Error := OpenScreens;
  if Error <> ErrorNone then
    FailWithError(1, Error, '/dev/display');
  SetUpScales;
  Error := OpenInput;
  if Error <> ErrorNone then
    FailWithError(1, Error, '/dev/events');
  Port := CreatePort(WindowingPortName);
  if Port < 0 then
    FailWithError(1, LongInt(-Port), Format('the port %s', [WindowingPortName]));
  InitializeCursor;
  PointerFilesRead := LoadPointerFiles;
  PointerPicturesRead := LoadPointerPictures;
  ApplyRememberedSettings;
  ApplySystemTheme;
  StartFollowingSettings;
  StartAutoRotation;
  AddDamage(DesktopBounds);
  PresentPointer;
  Compose;
  SayOtherScreens;
  WriteString(StandardOutput, Format('displayserver: ready (%ux%u, %u DPI, scale %u%%)'#10,
    [Screens[0].Device.Width, Screens[0].Device.Height, Screens[0].Dpi, Screens[0].ScalePercent]));
  WriteString(StandardOutput, Format('displayserver: %d of %d pointer shapes from %s, %d with pictures'#10,
    [PointerFilesRead, PointerShapeCount, PointerDirectory, PointerPicturesRead]));
  SayPresentation;
  WriteString(StandardOutput, 'displayserver: display 0 ' + DescribeAutoRotation + #10);
  FlushStream(StandardOutput);
  { Clients can connect now: the session waits for this (when the
    service manager started the server). }
  NotifyServiceReady;
  ServeForever;
  StopFollowingSettings;
  CloseInput;
  CloseScreens;
end.
