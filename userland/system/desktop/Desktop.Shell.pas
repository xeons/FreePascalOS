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
  The shell: puts the desktop together and keeps it in step with the
  display server.

  A desktop window covers each display (the icons on the first), the
  taskbar runs along an edge of the first display (Desktop.Taskbar,
  which keeps its strip out of the display's work area). What the server
  tells the shell (Windowing.Shell) goes to the window list, which the
  taskbar follows, to the notification area, to the virtual desktops
  (Desktop.VirtualDesktops) and the overview of them
  (Desktop.TaskView); when the displays are laid out again (a new scale
  or mode) the desktops and the taskbar are placed again. A right click
  on a window's title bar (Alt+Space) opens its menu from the taskbar
  (Desktop.WindowMenu).

  The keys it takes for the whole desktop are Desktop.ShellKeys':
  Ctrl+Shift+Escape opens the task manager (or brings the one it opened
  before forward, as do the Start menu's entry and the taskbar's own
  menu), Super+L and Ctrl+Alt+L lock the screen (Desktop.Locking), the
  Super keys work the taskbar, the windows and the virtual desktops,
  and Alt+Tab shows the window switcher (Desktop.WindowSwitcher) while
  Alt is held; a keyboard's volume, brightness, airplane mode, sleep and
  program keys are Desktop.SystemKeyActions'.

  Asked to end (the user logs off, the system shuts down), the shell
  simply ends: its windows hold nothing to save, and its end tells the
  session manager the session is over.
}
unit Desktop.Shell;

{$mode objfpc}
{$H+}

interface

uses
  Windowing.Protocol,
  Desktop.WindowList,
  Desktop.DesktopWindow,
  Desktop.VirtualDesktops,
  Desktop.WindowSwitcher,
  Desktop.TaskView,
  Desktop.ShellKeys,
  Desktop.SystemKeyActions,
  Desktop.Taskbar;

type
  TShell = class
  private
    FWindowList: TWindowList;
    FDesktops: TVirtualDesktops;
    FTaskbar: TTaskbarWindow;
    FDesktopWindows: array of TDesktopWindow;
    FSwitcher: TWindowSwitcher;
    FTaskView: TTaskView;
    { What the shell's key that holds the keyboard does with the keys
      while held (Super+T, Alt+Tab). }
    FHeldCommand: TShellCommand;
    { The task manager the shell started last (0: none). }
    FTaskManagerProcessId: QWord;
    { The keyboard's volume, brightness and other system keys. }
    FSystemKeys: TSystemKeyActions;
    procedure LayOut;
    procedure PlaceDesktop(Number: LongInt; Left, Top, Width, Height: LongInt);
    procedure ShellEvent(const Message: TWindowMessage);
    procedure HotkeyPressed(const Message: TWindowMessage);
    procedure HeldKey(const Message: TWindowMessage);
    procedure Carry(Command: TShellCommand; Number: LongInt);
    procedure WindowsChanged;
    procedure DesktopsChanged;
    procedure TaskbarPlaced;
    procedure EndRequested(Reason: LongWord);
    procedure OpenTaskManager;
    procedure OpenProperties;
    procedure OpenStartMenuProperties;
    procedure CustomizeIcons;
    procedure OpenSwitcher(Back: Boolean);
    procedure SwitcherClosed;
    procedure ToggleTaskView;
    procedure TaskViewClosed;
    function ActiveWindow(out Entry: TTaskWindow): Boolean;
    procedure MoveActiveWindow(Step: LongInt);
  public
    { Builds the desktop; the program is the shell already. }
    constructor Create;
    destructor Destroy; override;
  end;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Drawing.Rectangles,
  Sys.Notifications,
  Sys.PriorityClasses,
  Windowing.Displays,
  Windowing.Shell,
  Windowing.EndRequests,
  Windowing.Windows,
  Controls.Keys,
  Desktop.Programs,
  Desktop.Locking,
  Desktop.EndTask,
  Desktop.CrashDialogs,
  Desktop.ShowDesktop,
  Desktop.TaskbarOptions,
  Desktop.TaskbarSettings,
  Desktop.TaskbarProperties,
  Desktop.RunDialog,
  Desktop.NotificationIconsDialog,
  Desktop.Report;

procedure TShell.EndRequested(Reason: LongWord);
begin
  Say('desktop: asked to end (' + EndReasonName(Reason) + ')');
  QuitMessageLoop(0);
end;

constructor TShell.Create;
begin
  inherited Create;
  FWindowList := TWindowList.Create;
  FWindowList.OnChange := @WindowsChanged;
  FDesktops := TVirtualDesktops.Create(ReadTaskbarOptions);
  FDesktops.OnChange := @DesktopsChanged;
  OnShellEvent := @ShellEvent;
  OnEndRequested := @EndRequested;
  RegisterShellKeys;
  { The programs offered on the desktop and in the Start menu. }
  LoadDesktopPrograms;
  LayOut;
  FTaskbar.OnTaskManagerChosen := @OpenTaskManager;
  FTaskbar.OnPropertiesChosen := @OpenProperties;
  FTaskbar.OnStartMenuPropertiesChosen := @OpenStartMenuProperties;
  FTaskbar.OnTaskViewChosen := @ToggleTaskView;
  FTaskbar.OnPlaced := @TaskbarPlaced;
  TaskbarPlaced;
  FSystemKeys := TSystemKeyActions.Create(FTaskbar);
  { Programs that stop working (Desktop.CrashDialogs). }
  StartCrashMonitor(FWindowList);
end;

destructor TShell.Destroy;
var
  Index: LongInt;
begin
  OnShellEvent := nil;
  OnEndRequested := nil;
  StopCrashMonitor;
  FSystemKeys.Free;
  FSwitcher.Free;
  FTaskView.Free;
  FTaskbar.Free;
  for Index := 0 to High(FDesktopWindows) do
    FDesktopWindows[Index].Free;
  FDesktops.Free;
  FWindowList.Free;
  inherited Destroy;
end;

procedure TShell.PlaceDesktop(Number: LongInt; Left, Top, Width, Height: LongInt);
var
  Desktop: TDesktopWindow;
begin
  if Number >= Length(FDesktopWindows) then
  begin
    SetLength(FDesktopWindows, Number + 1);
    Desktop := TDesktopWindow.CreateDesktop(Number, Left, Top, Width, Height, Number = 0);
    FDesktopWindows[Number] := Desktop;
    Desktop.Show;
    Desktop.TellPlaces;
    Exit;
  end;
  Desktop := FDesktopWindows[Number];
  Desktop.MoveTo(Left, Top);
  if (Desktop.ClientWidth <> Width) or (Desktop.ClientHeight <> Height) then
    Desktop.SetClientSize(Width, Height);
end;

procedure TShell.LayOut;
var
  Number: LongInt;
  Display: TDisplayInformation;
  First: TDisplayInformation;
  Bounds: TRectangle;
begin
  if not DescribeDisplay(0, First) then
    Exit;
  Number := 0;
  while DescribeDisplay(Number, Display) do
  begin
    PlaceDesktop(Number, Display.Left, Display.Top, Display.LogicalWidth, Display.LogicalHeight);
    Inc(Number);
  end;
  Bounds := MakeRectangle(First.Left, First.Top, First.LogicalWidth, First.LogicalHeight);
  if FTaskbar = nil then
  begin
    FTaskbar := TTaskbarWindow.CreateTaskbar(FWindowList, FDesktops, Bounds);
    FTaskbar.Show;
  end
  else
    FTaskbar.PlaceOnDisplay(Bounds);
end;

procedure TShell.ShellEvent(const Message: TWindowMessage);
begin
  case Message.Kind of
    EventShellWindowChanged:
      FWindowList.TakeChange(Message);
    EventShellWindowGone:
      FWindowList.Remove(Message.Window);
    EventShellWindowOverlay, EventShellThumbnailButton:
      FWindowList.TakeExtras(Message);
    EventShellEndTaskOffered:
      OfferToEndTask(Message);
    EventDisplaysChanged:
      LayOut;
    EventShellDesktops:
      FDesktops.TakeChange(Message);
    EventNotificationIconChanged:
      if FTaskbar <> nil then
        FTaskbar.NotificationIconChanged(Message);
    EventNotificationShown:
      if FTaskbar <> nil then
        FTaskbar.NotificationShown(Message);
    EventKeyboardSettings:
      if FTaskbar <> nil then
        FTaskbar.KeyboardChanged;
    EventShellWindowMenu:
      if FTaskbar <> nil then
      begin
        Say(Format('window-menu %u', [Message.Window]));
        FTaskbar.OpenWindowMenu(Message.Window, Message.Left, Message.Top);
      end;
    EventHotkey:
      if (Message.Flags and (HotkeyHeldKey or HotkeyReleased)) <> 0 then
        HeldKey(Message)
      else
        HotkeyPressed(Message);
  end;
end;

procedure TShell.HotkeyPressed(const Message: TWindowMessage);
var
  Number: LongInt;
  Command: TShellCommand;
begin
  Command := CommandOfKey(Message.Code, Message.Modifiers, Number);
  if Command = ShellCommandNone then
    Exit;
  if (FSystemKeys <> nil) and FSystemKeys.Carry(Command) then
    Exit;
  Carry(Command, Number);
end;

{ A key while Super+T or Alt+Tab is held, or the hold's end. }
procedure TShell.HeldKey(const Message: TWindowMessage);
var
  Back: Boolean;
begin
  if (Message.Flags and HotkeyReleased) <> 0 then
  begin
    case FHeldCommand of
      ShellCommandSwitchWindows:
        if FSwitcher <> nil then
          FSwitcher.Choose;
      ShellCommandCycleButtons:
        FTaskbar.FinishCycling;
    end;
    FHeldCommand := ShellCommandNone;
    Exit;
  end;
  if Message.Value = 0 then
    Exit;
  Back := (Message.Modifiers and ModifierShift) <> 0;
  case FHeldCommand of
    ShellCommandSwitchWindows:
      if FSwitcher <> nil then
        case Message.Code of
          KeyTab:
            if Back then
              FSwitcher.Step(-1)
            else
              FSwitcher.Step(1);
          KeyArrowLeft:
            FSwitcher.Step(-1);
          KeyArrowRight:
            FSwitcher.Step(1);
          KeyArrowUp:
            FSwitcher.Step(-1, True);
          KeyArrowDown:
            FSwitcher.Step(1, True);
          KeyEscape:
            begin
              FSwitcher.Cancel;
              FHeldCommand := ShellCommandNone;
            end;
          KeyEnter:
            FSwitcher.Choose;
        end;
    ShellCommandCycleButtons:
      case Message.Code of
        KeyT:
          if Back then
            FTaskbar.CycleButtons(-1)
          else
            FTaskbar.CycleButtons(1);
        KeyArrowLeft, KeyArrowUp:
          FTaskbar.CycleButtons(-1);
        KeyArrowRight, KeyArrowDown:
          FTaskbar.CycleButtons(1);
      end;
  end;
end;

{ The active window of the other programs, if there is one. }
function TShell.ActiveWindow(out Entry: TTaskWindow): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to FWindowList.Count - 1 do
    if (FWindowList[Index].Flags and ShellWindowActive) <> 0 then
    begin
      Entry := FWindowList[Index];
      Exit(True);
    end;
  Result := False;
end;

{ The active window to the desktop Step away, which is shown. }
procedure TShell.MoveActiveWindow(Step: LongInt);
var
  Entry: TTaskWindow;
  Target: LongInt;
begin
  Target := FDesktops.Current + Step;
  if not ActiveWindow(Entry) or (Target < 0) or (Target >= FDesktops.Count) then
    Exit;
  ManageWindowWith(Entry.Id, ManageMoveToDesktop, Target);
  FDesktops.Switch(Target);
  ManageWindow(Entry.Id, ManageActivate);
end;

procedure TShell.Carry(Command: TShellCommand; Number: LongInt);
var
  Entry: TTaskWindow;
begin
  case Command of
    ShellCommandTaskManager:
      begin
        Say('hotkey task manager');
        OpenTaskManager;
      end;
    ShellCommandLock:
      begin
        Say('hotkey lock');
        LockDesktop;
      end;
    ShellCommandButton, ShellCommandNewInstance:
      begin
        Say(Format('hotkey button %d', [Number + 1]));
        FTaskbar.ActivateButton(Number, Command = ShellCommandNewInstance);
      end;
    ShellCommandCycleButtons, ShellCommandCycleButtonsBack:
      begin
        FHeldCommand := ShellCommandCycleButtons;
        if Command = ShellCommandCycleButtons then
          FTaskbar.CycleButtons(1)
        else
          FTaskbar.CycleButtons(-1);
      end;
    ShellCommandNotificationArea:
      FTaskbar.OpenNotificationOverflow;
    ShellCommandShowDesktop:
      FTaskbar.ToggleShowDesktop;
    ShellCommandMinimizeOthers:
      ToggleMinimizeOthers(FWindowList, FDesktops.Current);
    ShellCommandSnapLeft, ShellCommandSnapRight, ShellCommandMaximize, ShellCommandRestoreOrMinimize,
    ShellCommandMaximizeVertically:
      if ActiveWindow(Entry) then
        case Command of
          ShellCommandSnapLeft:
            ManageWindow(Entry.Id, ManageSnapLeft);
          ShellCommandSnapRight:
            ManageWindow(Entry.Id, ManageSnapRight);
          ShellCommandMaximize:
            ManageWindow(Entry.Id, ManageMaximize);
          ShellCommandMaximizeVertically:
            ManageWindow(Entry.Id, ManageMaximizeVertically);
        else
          if (Entry.Flags and (ShellWindowMaximized or ShellWindowSnapped)) <> 0 then
            ManageWindow(Entry.Id, ManageRestore)
          else
            ManageWindow(Entry.Id, ManageMinimize);
        end;
    ShellCommandTaskView:
      ToggleTaskView;
    ShellCommandStartMenu:
      begin
        Say('hotkey start menu');
        FTaskbar.ToggleStartMenu;
      end;
    ShellCommandRun:
      begin
        Say('hotkey run');
        OpenRunDialog;
      end;
    ShellCommandPreviousDesktop:
      FDesktops.SwitchBy(-1);
    ShellCommandNextDesktop:
      FDesktops.SwitchBy(1);
    ShellCommandNewDesktop:
      FDesktops.Add(True);
    ShellCommandRemoveDesktop:
      FDesktops.Remove(FDesktops.Current);
    ShellCommandWindowToPreviousDesktop:
      MoveActiveWindow(-1);
    ShellCommandWindowToNextDesktop:
      MoveActiveWindow(1);
    ShellCommandSwitchWindows, ShellCommandSwitchWindowsBack:
      begin
        FHeldCommand := ShellCommandSwitchWindows;
        OpenSwitcher(Command = ShellCommandSwitchWindowsBack);
      end;
  end;
end;

procedure TShell.OpenSwitcher(Back: Boolean);
var
  Ordered: TLongWordArray;
  Ids: TLongWordArray;
  Index: LongInt;
  Place: LongInt;
  Entry: TTaskWindow;
begin
  FreeAndNil(FSwitcher);
  Ordered := FWindowList.WindowsByActivation;
  Ids := nil;
  for Index := 0 to High(Ordered) do
  begin
    Place := FWindowList.IndexOf(Ordered[Index]);
    if Place < 0 then
      Continue;
    Entry := FWindowList[Place];
    if ((Entry.Flags and ShellWindowAllDesktops) <> 0) or (Entry.Desktop = FDesktops.Current) then
      Insert(Entry.Id, Ids, Length(Ids));
  end;
  FSwitcher := TWindowSwitcher.CreateSwitcher(FWindowList, Ids, Back);
  FSwitcher.OnClosed := @SwitcherClosed;
  FSwitcher.Open;
end;

{ Freed when the next one opens or the shell ends (it may still be in one
  of its own events now). }
procedure TShell.SwitcherClosed;
begin
  FHeldCommand := ShellCommandNone;
end;

procedure TShell.ToggleTaskView;
var
  Left: LongInt;
  Top: LongInt;
  Width: LongInt;
  Height: LongInt;
begin
  if (FTaskView <> nil) and not FTaskView.Closing then
  begin
    FTaskView.Close;
    Exit;
  end;
  FreeAndNil(FTaskView);
  if not DescribeWorkArea(0, Left, Top, Width, Height) then
    Exit;
  FTaskView := TTaskView.CreateTaskView(FWindowList, FDesktops, MakeRectangle(Left, Top, Width, Height));
  FTaskView.OnClosed := @TaskViewClosed;
  FTaskView.Open;
end;

procedure TShell.TaskViewClosed;
begin
  { Freed when it opens again or the shell ends. }
end;

procedure TShell.OpenTaskManager;
var
  Index: LongInt;
begin
  { One is enough: the one already open comes forward. }
  if FTaskManagerProcessId <> 0 then
  begin
    Index := FWindowList.IndexOfProcess(FTaskManagerProcessId);
    if Index >= 0 then
    begin
      ManageWindow(FWindowList[Index].Id, ManageActivate);
      Exit;
    end;
  end;
  { It must get the processor and memory whatever a runaway program
    takes: the desktop's own Interactive class (Kernel.PriorityClasses),
    which the desktop may pass on to it. }
  if StartCommand('taskmanager', '', 'Task Manager', FTaskManagerProcessId) then
    SetPriorityClass(FTaskManagerProcessId, PriorityClassInteractive);
end;

procedure TShell.OpenProperties;
begin
  ShowTaskbarProperties(@CustomizeIcons);
end;

procedure TShell.OpenStartMenuProperties;
begin
  ShowTaskbarProperties(@CustomizeIcons, PropertiesStartMenuPage);
end;

procedure TShell.CustomizeIcons;
begin
  FTaskbar.CustomizeNotificationIcons;
end;

procedure TShell.WindowsChanged;
begin
  if FTaskbar <> nil then
    FTaskbar.WindowsChanged;
  if (FTaskView <> nil) and not FTaskView.Closing then
    FTaskView.Refresh;
end;

{ The icons stand where the taskbar leaves room on the first display. }
procedure TShell.TaskbarPlaced;
var
  Area: TRectangle;
  Display: TDisplayInformation;
begin
  if (FTaskbar = nil) or (Length(FDesktopWindows) = 0) or not DescribeDisplay(0, Display) then
    Exit;
  Area := FTaskbar.WorkArea;
  FDesktopWindows[0].SetIconArea(MakeRectangle(Area.Left - Display.Left, Area.Top - Display.Top,
    RectangleWidth(Area), RectangleHeight(Area)));
end;

procedure TShell.DesktopsChanged;
begin
  if FTaskbar <> nil then
    FTaskbar.DesktopsChanged;
  if (FTaskView <> nil) and not FTaskView.Closing then
    FTaskView.Refresh;
end;

end.
