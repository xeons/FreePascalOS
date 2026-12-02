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
  Virtual desktops: several sets of windows, one shown at a time.

  The server is the authority on which windows show: every window is on
  one desktop (the one shown when it was made) or on all of them, and
  only the windows of the desktop shown are drawn, are under the
  pointer, take keys and can be active (WindowUsable, Server.ScreenLock,
  asks IsOnCurrentDesktop). A window owned by another is where its
  owner is; the shell's windows (its desktops, the taskbar and its
  pop-ups), desktop windows and topmost ones are on every desktop.
  Programs are not told: a window on another desktop is still shown as
  far as its program knows.

  The shell decides how many there are and which is shown
  (RequestDesktops) and moves windows between them (RequestManageWindow:
  ManageMoveToDesktop, ManageAllDesktops); it hears EventShellDesktops
  after each change. Switching remembers the active window of the
  desktop left and gives the keyboard back to the one the new desktop
  had (else to its top window). The rules of numbering are
  Server.DesktopRules.
}
unit Server.VirtualDesktops;

{$mode objfpc}
{$H+}

interface

uses
  Windowing.Protocol,
  Server.Clients,
  Server.Windows;

var
  { How many desktops there are, and the one shown. }
  DesktopCount: LongInt = 1;
  CurrentDesktop: LongInt = 0;

{ The window its desktop is decided by: its owner's owner's... }
function DesktopHolder(Window: TServerWindow): TServerWindow;
{ Whether the window is on every desktop. }
function IsOnEveryDesktop(Window: TServerWindow): Boolean;
{ The desktop the window is on (for one on every desktop, the one shown). }
function DesktopOfWindow(Window: TServerWindow): LongInt;
function IsOnCurrentDesktop(Window: TServerWindow): Boolean;
{ A new window goes on the desktop shown. }
procedure PutOnCurrentDesktop(Window: TServerWindow);
procedure SwitchToDesktop(Number: LongInt);
{ Switches to the window's desktop if it is not shown (it is to be
  activated). }
procedure ShowDesktopOfWindow(Window: TServerWindow);
procedure MoveWindowToDesktop(Window: TServerWindow; Number: LongInt);
procedure SetOnEveryDesktop(Window: TServerWindow; Every: Boolean);
{ Carries out RequestDesktops (from the shell). }
procedure CarryOutDesktopsRequest(Client: TClient; const Message: TWindowMessage);
{ Tells the shell how many desktops there are and which is shown. }
procedure TellShellDesktops;
{ No shell any more: one desktop, every window on it. }
procedure ForgetDesktops;

implementation

uses
  Server.DesktopRules,
  Server.Screen,
  Server.Composer,
  Server.Actions,
  Server.Input,
  Server.Shell;

var
  { The window that was active on each desktop when it was left. }
  LastActive: array[0..MaximumDesktops - 1] of LongWord;

function DesktopHolder(Window: TServerWindow): TServerWindow;
begin
  Result := Window;
  while (Result <> nil) and (Result.OwnerWindow <> nil) do
    Result := Result.OwnerWindow;
end;

function IsOnEveryDesktop(Window: TServerWindow): Boolean;
var
  Holder: TServerWindow;
begin
  Holder := DesktopHolder(Window);
  if Holder = nil then
    Exit(True);
  Result := Holder.OnAllDesktops or ((Holder.Flags and (WindowDesktop or WindowTopmost)) <> 0) or
    IsShell(TClient(Holder.Client));
end;

function DesktopOfWindow(Window: TServerWindow): LongInt;
begin
  if IsOnEveryDesktop(Window) then
    Result := CurrentDesktop
  else
    Result := DesktopHolder(Window).DesktopNumber;
end;

function IsOnCurrentDesktop(Window: TServerWindow): Boolean;
begin
  if Window = nil then
    Exit(True);
  Result := ShownOnDesktop(DesktopHolder(Window).DesktopNumber, IsOnEveryDesktop(Window), CurrentDesktop);
end;

procedure PutOnCurrentDesktop(Window: TServerWindow);
begin
  Window.DesktopNumber := CurrentDesktop;
end;

procedure TellShellDesktops;
var
  Message: TWindowMessage;
begin
  Message := NewMessage(EventShellDesktops, 0);
  Message.Code := LongWord(CurrentDesktop);
  Message.Value := DesktopCount;
  SendToShell(Message);
end;

{ The keyboard goes to the window the desktop shown had last, else to
  its top window. }
procedure ActivateOnCurrentDesktop;
var
  Window: TServerWindow;
begin
  Window := FindWindow(LastActive[CurrentDesktop]);
  if (Window <> nil) and Window.Visible and not Window.Disabled and IsOnCurrentDesktop(Window) then
    ActivateWindow(Window)
  else
    ActivateTopWindow;
end;

{ Shows desktop Number (already a valid one) and gives it the keyboard. }
procedure ShowDesktop(Number: LongInt);
begin
  if (ActiveWindow <> nil) and not IsOnEveryDesktop(ActiveWindow) then
    LastActive[CurrentDesktop] := ActiveWindow.Id;
  { No drag or hover goes on with a window that leaves the screen. }
  ReleasePointer;
  CurrentDesktop := Number;
  AddDamage(DesktopBounds);
  ActivateOnCurrentDesktop;
end;

procedure SwitchToDesktop(Number: LongInt);
begin
  if (Number < 0) or (Number >= DesktopCount) or (Number = CurrentDesktop) then
    Exit;
  ShowDesktop(Number);
  TellShellDesktops;
end;

procedure ShowDesktopOfWindow(Window: TServerWindow);
begin
  if not IsOnCurrentDesktop(Window) then
    SwitchToDesktop(DesktopHolder(Window).DesktopNumber);
end;

procedure MoveWindowToDesktop(Window: TServerWindow; Number: LongInt);
var
  WasShown: Boolean;
begin
  if (Number < 0) or (Number >= DesktopCount) then
    Exit;
  Window := DesktopHolder(Window);
  WasShown := IsOnCurrentDesktop(Window);
  Window.DesktopNumber := Number;
  Window.OnAllDesktops := False;
  if WasShown = IsOnCurrentDesktop(Window) then
    Exit;
  AddDamage(DesktopBounds);
  if WasShown and (ActiveWindow <> nil) and not IsOnCurrentDesktop(ActiveWindow) then
    ActivateTopWindow;
end;

procedure SetOnEveryDesktop(Window: TServerWindow; Every: Boolean);
begin
  Window := DesktopHolder(Window);
  if Window.OnAllDesktops = Every then
    Exit;
  { Back on one desktop: the one it is seen on. }
  if not Every then
    Window.DesktopNumber := CurrentDesktop;
  Window.OnAllDesktops := Every;
end;

procedure SetDesktopCount(Count: LongInt);
var
  Index: LongInt;
begin
  Count := ValidDesktopCount(Count, MaximumDesktops);
  if Count = DesktopCount then
    Exit;
  for Index := 0 to WindowCount - 1 do
    Windows[Index].DesktopNumber := DesktopAfterShrinking(Windows[Index].DesktopNumber, Count);
  for Index := Count to MaximumDesktops - 1 do
    LastActive[Index] := 0;
  DesktopCount := Count;
  if CurrentDesktop >= Count then
    ShowDesktop(Count - 1)
  else
    { The windows of the desktops that went may show now. }
    AddDamage(DesktopBounds);
  TellShellDesktops;
end;

procedure RemoveDesktop(Removed: LongInt);
var
  Index: LongInt;
begin
  if (DesktopCount <= 1) or (Removed < 0) or (Removed >= DesktopCount) then
    Exit;
  for Index := 0 to WindowCount - 1 do
    Windows[Index].DesktopNumber := DesktopAfterRemoval(Windows[Index].DesktopNumber, Removed);
  for Index := Removed to DesktopCount - 2 do
    LastActive[Index] := LastActive[Index + 1];
  LastActive[DesktopCount - 1] := 0;
  Dec(DesktopCount);
  CurrentDesktop := DesktopAfterRemoval(CurrentDesktop, Removed);
  AddDamage(DesktopBounds);
  if (ActiveWindow = nil) or not IsOnCurrentDesktop(ActiveWindow) then
    ActivateOnCurrentDesktop;
  TellShellDesktops;
end;

procedure CarryOutDesktopsRequest(Client: TClient; const Message: TWindowMessage);
begin
  if not IsShell(Client) then
    Exit;
  case Message.Code of
    DesktopsSetCount:
      SetDesktopCount(Message.Value);
    DesktopsRemove:
      RemoveDesktop(Message.Value);
    DesktopsSwitch:
      SwitchToDesktop(Message.Value);
  end;
end;

procedure ForgetDesktops;
var
  Index: LongInt;
begin
  for Index := 0 to WindowCount - 1 do
  begin
    Windows[Index].DesktopNumber := 0;
    Windows[Index].OnAllDesktops := False;
  end;
  for Index := 0 to MaximumDesktops - 1 do
    LastActive[Index] := 0;
  if (DesktopCount = 1) and (CurrentDesktop = 0) then
    Exit;
  DesktopCount := 1;
  CurrentDesktop := 0;
  AddDamage(DesktopBounds);
end;

end.
