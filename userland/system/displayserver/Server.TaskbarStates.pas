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
  What a program asks the shell's taskbar to show of its window: that
  it wants the user's attention (the button flashes until the window is
  activated), a progress bar along the button (a copy, a download), a
  small overlay picture over its corner (a name of the icon theme), and
  up to MaximumThumbnailButtons buttons under the window's thumbnail
  (a media player's play and pause).

  The server keeps them with the window (TServerWindow.TaskbarState) so
  a shell that starts later hears them too. The attention and the
  progress travel with the window's state (EventShellWindowChanged,
  Server.Shell); an overlay or a button is told when it changes
  (EventShellWindowOverlay, EventShellThumbnailButton). A thumbnail
  button the user presses (the shell says which, RequestPressThumbnailButton)
  is told to the program (EventThumbnailButtonPressed).
}
unit Server.TaskbarStates;

{$mode objfpc}
{$H+}

interface

uses
  Windowing.Protocol,
  Server.Clients,
  Server.Windows;

{ Carries out RequestSetTaskbarProgress, RequestSetTaskbarOverlay,
  RequestFlashWindow, RequestSetThumbnailButton (Window is the client's)
  and RequestPressThumbnailButton (from the shell); False if Message is
  none of them. }
function CarryOutTaskbarRequest(Client: TClient; Window: TServerWindow; const Message: TWindowMessage): Boolean;
{ Asks for attention for the window (a program activating a window of
  another desktop, which does not switch). }
procedure AskForAttention(Window: TServerWindow);
{ Whether the window still asks for attention; Active (it, or its
  dialog, has the keyboard) ends the asking. }
function WantsAttention(Window: TServerWindow; Active: Boolean): Boolean;
{ The progress as the shell hears it: the state in the high word, the
  value in the low one. }
function PackedProgress(Window: TServerWindow): LongInt;
{ Tells the shell (just registered) every overlay and thumbnail button. }
procedure TellShellAllTaskbarStates;

implementation

uses
  SysUtils,
  Server.Actions,
  Server.Shell;

type
  TThumbnailButton = record
    { The program's number for it (0: no button there). }
    Number: LongWord;
    Flags: LongWord;
    { The icon's name, a tab and the tooltip, as the program gave it. }
    Text: string;
  end;

  TTaskbarState = class
  public
    Attention: Boolean;
    ProgressState: LongWord;
    ProgressValue: LongInt;
    OverlayName: string;
    Buttons: array[0..MaximumThumbnailButtons - 1] of TThumbnailButton;
  end;

function StateOf(Window: TServerWindow): TTaskbarState;
begin
  if Window.TaskbarState = nil then
    Window.TaskbarState := TTaskbarState.Create;
  Result := TTaskbarState(Window.TaskbarState);
end;

procedure AskForAttention(Window: TServerWindow);
begin
  StateOf(Window).Attention := True;
end;

function WantsAttention(Window: TServerWindow; Active: Boolean): Boolean;
begin
  if Window.TaskbarState = nil then
    Exit(False);
  if Active then
    TTaskbarState(Window.TaskbarState).Attention := False;
  Result := TTaskbarState(Window.TaskbarState).Attention;
end;

function PackedProgress(Window: TServerWindow): LongInt;
var
  State: TTaskbarState;
begin
  if Window.TaskbarState = nil then
    Exit(0);
  State := TTaskbarState(Window.TaskbarState);
  Result := LongInt((State.ProgressState shl 16) or LongWord(State.ProgressValue));
end;

procedure TellOverlay(Window: TServerWindow);
var
  Message: TWindowMessage;
begin
  Message := NewMessage(EventShellWindowOverlay, Window.Id);
  SetMessageText(Message, StateOf(Window).OverlayName);
  SendToShell(Message);
end;

procedure TellButton(Window: TServerWindow; Place: LongInt);
var
  Message: TWindowMessage;
  Button: TThumbnailButton;
begin
  Button := StateOf(Window).Buttons[Place];
  Message := NewMessage(EventShellThumbnailButton, Window.Id);
  Message.Code := LongWord(Place);
  Message.Value := LongInt(Button.Number);
  Message.Flags := Button.Flags;
  SetMessageText(Message, Button.Text);
  SendToShell(Message);
end;

procedure SetProgress(Window: TServerWindow; State: LongWord; Value: LongInt);
begin
  if State > TaskbarProgressIndeterminate then
    State := TaskbarProgressNone;
  if Value < 0 then
    Value := 0;
  if Value > TaskbarProgressMaximum then
    Value := TaskbarProgressMaximum;
  StateOf(Window).ProgressState := State;
  StateOf(Window).ProgressValue := Value;
end;

procedure SetOverlay(Window: TServerWindow; const Name: string);
begin
  if (Name <> '') and not IsValidIconName(Name) then
    Exit;
  if StateOf(Window).OverlayName = Name then
    Exit;
  StateOf(Window).OverlayName := Name;
  TellOverlay(Window);
end;

procedure SetThumbnailButton(Window: TServerWindow; Place: LongWord; Number: LongWord; Flags: LongWord;
  const Text: string);
var
  State: TTaskbarState;
begin
  if Place >= MaximumThumbnailButtons then
    Exit;
  State := StateOf(Window);
  State.Buttons[Place].Number := Number;
  if Number = 0 then
  begin
    State.Buttons[Place].Flags := 0;
    State.Buttons[Place].Text := '';
  end
  else
  begin
    State.Buttons[Place].Flags := Flags and ThumbnailButtonDisabled;
    State.Buttons[Place].Text := Text;
  end;
  TellButton(Window, Place);
end;

{ The program hears its button was pressed, if it has one by that
  number and it is enabled. }
procedure PressThumbnailButton(Window: TServerWindow; Number: LongWord);
var
  Place: LongInt;
  State: TTaskbarState;
  Message: TWindowMessage;
begin
  if (Window.TaskbarState = nil) or (Number = 0) then
    Exit;
  State := TTaskbarState(Window.TaskbarState);
  for Place := 0 to MaximumThumbnailButtons - 1 do
    if (State.Buttons[Place].Number = Number) and ((State.Buttons[Place].Flags and ThumbnailButtonDisabled) = 0) then
    begin
      Message := NewMessage(EventThumbnailButtonPressed, Window.Id);
      Message.Value := LongInt(Number);
      SendToProgram(Window, Message);
      Exit;
    end;
end;

function CarryOutTaskbarRequest(Client: TClient; Window: TServerWindow; const Message: TWindowMessage): Boolean;
begin
  Result := True;
  case Message.Kind of
    RequestSetTaskbarProgress:
      if Window.Client = Client then
        SetProgress(Window, Message.Code, Message.Value);
    RequestSetTaskbarOverlay:
      if Window.Client = Client then
        SetOverlay(Window, MessageText(Message));
    RequestFlashWindow:
      if Window.Client = Client then
        StateOf(Window).Attention := Message.Value <> 0;
    RequestSetThumbnailButton:
      if Window.Client = Client then
        SetThumbnailButton(Window, Message.Code, LongWord(Message.Value), Message.Flags, MessageText(Message));
    RequestPressThumbnailButton:
      if IsShell(Client) then
        PressThumbnailButton(Window, LongWord(Message.Value));
  else
    Result := False;
  end;
end;

procedure TellShellAllTaskbarStates;
var
  Index: LongInt;
  Place: LongInt;
  State: TTaskbarState;
begin
  for Index := 0 to WindowCount - 1 do
  begin
    State := TTaskbarState(Windows[Index].TaskbarState);
    if State = nil then
      Continue;
    if State.OverlayName <> '' then
      TellOverlay(Windows[Index]);
    for Place := 0 to MaximumThumbnailButtons - 1 do
      if State.Buttons[Place].Number <> 0 then
        TellButton(Windows[Index], Place);
  end;
end;

end.
