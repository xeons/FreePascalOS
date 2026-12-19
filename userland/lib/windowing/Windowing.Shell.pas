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
  Being the shell: the program that shows the desktop and the taskbar.

  RegisterAsShell asks the display server for the role (one program has
  it at a time). From then on the server tells the shell about every
  other program's top-level windows, the displays being laid out again,
  the notification icons and the keyboard layout the switching keys went
  on to (EventKeyboardSettings); the message loop (Windowing.Windows)
  hands those events to OnShellEvent, as they are about no window of the
  shell's own. The shell sets each display's work area (what its
  taskbar leaves), manages other programs' windows and may take keys
  for the whole desktop (RegisterHotkey: they reach OnShellEvent as
  EventHotkey whatever window is active). ManageWindow is also how any
  program minimizes or maximizes its own windows, or switches to and
  closes those of other programs of its user (a task manager).
}
unit Windowing.Shell;

{$mode objfpc}

interface

uses
  Windowing.Protocol;

type
  TShellEventHandler = procedure(const Message: TWindowMessage) of object;

var
  { Gets EventShellWindowChanged, EventShellWindowGone,
    EventDisplaysChanged, EventNotificationIconChanged, EventHotkey,
    EventShellEndTaskOffered, EventShellDesktops,
    EventNotificationShown (its section: TakeMessageHandle),
    EventShellWindowMenu, EventShellWindowOverlay and
    EventShellThumbnailButton. }
  OnShellEvent: TShellEventHandler;

{ Asks to be the shell; False if another program is (or no answer). The
  program must be connected (ConnectToDisplay). }
function RegisterAsShell: Boolean;
{ Makes Left, Top, Width, Height (logical units of the desktop) the work
  area of display Number; only the shell may. }
procedure SetWorkArea(Number: LongInt; Left, Top, Width, Height: LongInt);
{ Carries out a Manage* command on window Id (any program's for the
  shell; else one of this program's own, or of another program of the
  same user). }
procedure ManageWindow(Id: LongWord; Command: LongWord);
{ The shell only: takes the key Code (a scan code, as in key events)
  pressed with exactly Modifiers (Abi ModifierShift, ModifierControl,
  ModifierAlt, ModifierAltGr, ModifierSuper) for itself, or gives it back (Take False). }
procedure RegisterHotkey(Code, Modifiers: LongWord; Take: Boolean);
{ RegisterHotkey with Flags (HotkeyHoldsKeyboard: the keys after it are
  the shell's until its modifiers are let go). }
procedure RegisterHotkey(Code, Modifiers: LongWord; Take: Boolean; Flags: LongWord);
{ A Manage* command that takes a value (ManageMoveToDesktop,
  ManageAllDesktops). }
procedure ManageWindowWith(Id: LongWord; Command: LongWord; Value: LongInt);
{ ManagePlace: window Id's frame at Left, Top, Width x Height (logical
  units of the desktop). }
procedure PlaceWindow(Id: LongWord; Left, Top, Width, Height: LongInt);
{ The virtual desktops (the shell only): how many there are, one taken
  away (its windows join the one before), the one shown. The shell
  hears EventShellDesktops after each. }
procedure SetDesktopCount(Count: LongInt);
procedure RemoveDesktop(Number: LongInt);
procedure SwitchToDesktop(Number: LongInt);
{ Peeking (the shell only): window Id alone shown (0: the bare
  desktop), the others as outlines, until Peeking is False. }
procedure PeekAtWindow(Id: LongWord; Peeking: Boolean);
{ The shell only: the user pressed window Id's thumbnail button Number. }
procedure PressThumbnailButton(Id: LongWord; Number: LongWord);
{ The shell only: what became of notification Number
  (NotificationAnswer*). }
procedure AnswerNotification(Number: LongWord; Answer: LongWord);
{ The shell only: notification icon Number (the server's) was clicked
  with Button; its program hears it. }
procedure ClickNotificationIcon(Number: LongWord; Button: LongWord);
{ Whether an event of Kind is for the shell (and OnShellEvent). }
function IsShellEvent(Kind: LongWord): Boolean;
{ Hands Message to OnShellEvent, if set. }
procedure DeliverShellEvent(const Message: TWindowMessage);

implementation

uses
  Windowing.Connection;

const
  ReplyTimeout = 5000;

function RegisterAsShell: Boolean;
var
  Message: TWindowMessage;
begin
  Message := NewMessage(RequestRegisterShell, 0);
  SendRequest(Message, -1);
  Result := WaitForEvent(EventShellRegistered, ReplyTimeout, Message) and (Message.Value <> 0);
end;

procedure SetWorkArea(Number: LongInt; Left, Top, Width, Height: LongInt);
var
  Message: TWindowMessage;
begin
  Message := NewMessage(RequestSetWorkArea, 0);
  Message.Code := LongWord(Number);
  Message.Left := Left;
  Message.Top := Top;
  Message.Width := Width;
  Message.Height := Height;
  SendRequest(Message, -1);
end;

procedure ManageWindow(Id: LongWord; Command: LongWord);
var
  Message: TWindowMessage;
begin
  if Id = 0 then
    Exit;
  Message := NewMessage(RequestManageWindow, Id);
  Message.Code := Command;
  SendRequest(Message, -1);
end;

procedure RegisterHotkey(Code, Modifiers: LongWord; Take: Boolean);
var
  Message: TWindowMessage;
begin
  Message := NewMessage(RequestRegisterHotkey, 0);
  Message.Code := Code;
  Message.Modifiers := Modifiers;
  Message.Value := Ord(Take);
  SendRequest(Message, -1);
end;

function IsShellEvent(Kind: LongWord): Boolean;
begin
  Result := (Kind = EventShellWindowChanged) or (Kind = EventShellWindowGone) or (Kind = EventDisplaysChanged) or
    (Kind = EventNotificationIconChanged) or (Kind = EventHotkey) or (Kind = EventShellEndTaskOffered) or
    (Kind = EventShellDesktops) or (Kind = EventNotificationShown) or (Kind = EventShellWindowMenu) or
    (Kind = EventShellWindowOverlay) or (Kind = EventShellThumbnailButton) or (Kind = EventKeyboardSettings);
end;

procedure ManageWindowWith(Id: LongWord; Command: LongWord; Value: LongInt);
var
  Message: TWindowMessage;
begin
  if Id = 0 then
    Exit;
  Message := NewMessage(RequestManageWindow, Id);
  Message.Code := Command;
  Message.Value := Value;
  SendRequest(Message, -1);
end;

procedure PlaceWindow(Id: LongWord; Left, Top, Width, Height: LongInt);
var
  Message: TWindowMessage;
begin
  if Id = 0 then
    Exit;
  Message := NewMessage(RequestManageWindow, Id);
  Message.Code := ManagePlace;
  Message.Left := Left;
  Message.Top := Top;
  Message.Width := Width;
  Message.Height := Height;
  SendRequest(Message, -1);
end;

procedure RegisterHotkey(Code, Modifiers: LongWord; Take: Boolean; Flags: LongWord);
var
  Message: TWindowMessage;
begin
  Message := NewMessage(RequestRegisterHotkey, 0);
  Message.Code := Code;
  Message.Modifiers := Modifiers;
  Message.Value := Ord(Take);
  Message.Flags := Flags;
  SendRequest(Message, -1);
end;

procedure ChangeDesktops(Command: LongWord; Value: LongInt);
var
  Message: TWindowMessage;
begin
  Message := NewMessage(RequestDesktops, 0);
  Message.Code := Command;
  Message.Value := Value;
  SendRequest(Message, -1);
end;

procedure SetDesktopCount(Count: LongInt);
begin
  ChangeDesktops(DesktopsSetCount, Count);
end;

procedure RemoveDesktop(Number: LongInt);
begin
  ChangeDesktops(DesktopsRemove, Number);
end;

procedure SwitchToDesktop(Number: LongInt);
begin
  ChangeDesktops(DesktopsSwitch, Number);
end;

procedure PeekAtWindow(Id: LongWord; Peeking: Boolean);
var
  Message: TWindowMessage;
begin
  Message := NewMessage(RequestPeek, Id);
  Message.Value := Ord(Peeking);
  SendRequest(Message, -1);
end;

procedure PressThumbnailButton(Id: LongWord; Number: LongWord);
var
  Message: TWindowMessage;
begin
  Message := NewMessage(RequestPressThumbnailButton, Id);
  Message.Value := LongInt(Number);
  SendRequest(Message, -1);
end;

procedure AnswerNotification(Number: LongWord; Answer: LongWord);
var
  Message: TWindowMessage;
begin
  Message := NewMessage(RequestAnswerNotification, 0);
  Message.Value := LongInt(Number);
  Message.Code := Answer;
  SendRequest(Message, -1);
end;

procedure ClickNotificationIcon(Number: LongWord; Button: LongWord);
var
  Message: TWindowMessage;
begin
  Message := NewMessage(RequestClickNotificationIcon, 0);
  Message.Code := Number;
  Message.Value := LongInt(Button);
  SendRequest(Message, -1);
end;

procedure DeliverShellEvent(const Message: TWindowMessage);
begin
  if Assigned(OnShellEvent) then
    OnShellEvent(Message);
end;

end.
