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
  The touchpad in the display server: the kernel's touch events
  (InputEventTouchContact, then InputEventTouchFrame) put back together
  into frames for the engine (Server.TouchpadEngine), the engine's timers,
  the settings (Windowing.TouchpadOptions), and whether the touchpad is on
  at all - off by its setting, or while a mouse is connected if the user
  asked for that (the kernel counts them: InputEventPointerDevices).

  Server.Input carries the engine's actions out (it owns the pointer,
  the buttons and the keyboard path).
}
unit Server.Touchpad;

{$mode objfpc}
{$H+}

interface

uses
  Abi.SystemCalls,
  Windowing.TouchpadOptions,
  Server.TouchpadTypes;

procedure TakeTouchContact(const Event: TAbiInputEvent);
{ A frame is complete: the engine's answer in Actions. }
procedure TakeTouchFrame(const Event: TAbiInputEvent; var Actions: TTouchpadActions);
{ The kernel counted the mice. }
procedure TakePointerDevices(Count: LongInt; var Actions: TTouchpadActions);
{ A key (not a modifier) was pressed at Time. }
procedure NoteKeyTyped(Time: QWord);
procedure ChangeTouchpadSettings(const Settings: TTouchpadSettings; var Actions: TTouchpadActions);
function CurrentTouchpadSettings: TTouchpadSettings;
function TouchpadsSeen: LongInt;
function ExternalPointerDevices: LongInt;
{ Milliseconds until StepTouchpad is needed (InfiniteWait: not). }
function TouchpadWaitTime: Int64;
procedure StepTouchpad(var Actions: TTouchpadActions);
{ The setting saying what a swipe of Fingers does. }
function SwipeSettingFor(Fingers: Integer): LongInt;

implementation

uses
  SysUtils,
  Sys.Kernel,
  Sys.Time,
  Sys.Streams,
  Server.TouchpadEngine;

const
  MaximumTouchpads = 4;
  KindNames: array[0..4] of string = ('clickpad', 'buttons', 'confidence', 'contact size', 'pressure');

var
  Engine: TTouchpadEngine;
  Settings: TTouchpadSettings;
  Frame: TTouchFrame;
  FrameSource: LongWord;
  Sources: array[0..MaximumTouchpads - 1] of LongWord;
  SourceCount: LongInt;
  ExternalPointers: LongInt;
  WasActive: Boolean;

procedure Say(const Text: string);
begin
  WriteString(StandardOutput, 'displayserver: ' + Text + #10);
  FlushStream(StandardOutput);
end;

function TouchpadActive: Boolean;
begin
  Result := (Settings[TouchpadOn] <> 0) and not ((Settings[TouchpadOffWithMouse] <> 0) and (ExternalPointers > 0));
end;

{ Off now (and on before): everything the touchpad held is let go. }
procedure FollowActive(var Actions: TTouchpadActions);
var
  Active: Boolean;
begin
  Active := TouchpadActive;
  if WasActive and not Active then
    Engine.Reset(Actions);
  WasActive := Active;
end;

procedure NoteSource(const Event: TAbiInputEvent);
var
  Index: LongInt;
  Kinds: string;
begin
  for Index := 0 to SourceCount - 1 do
    if Sources[Index] = Event.Source then
      Exit;
  if SourceCount = MaximumTouchpads then
    Exit;
  Sources[SourceCount] := Event.Source;
  Inc(SourceCount);
  Kinds := '';
  for Index := 0 to High(KindNames) do
    if (Event.Modifiers and (LongWord(1) shl Index)) <> 0 then
      Kinds := Kinds + ', ' + KindNames[Index];
  Say(Format('touchpad %d: %d x %d mm%s', [Event.Source, Event.X div 100, Event.Y div 100, Kinds]));
end;

procedure TakeTouchContact(const Event: TAbiInputEvent);
var
  Contact: ^TTouchContact;
begin
  if Event.Source <> FrameSource then
  begin
    { Another touchpad's: what was gathered is not this frame's. }
    Frame.ContactCount := 0;
    FrameSource := Event.Source;
  end;
  if Frame.ContactCount >= TouchpadSlots then
    Exit;
  Contact := @Frame.Contacts[Frame.ContactCount];
  Contact^.Slot := LongInt(Event.Code);
  Contact^.Touching := (Event.Value and TouchContactTouching) <> 0;
  Contact^.Confident := (Event.Value and TouchContactConfident) <> 0;
  Contact^.X := Event.X;
  Contact^.Y := Event.Y;
  Contact^.Width := LongInt(Event.Character);
  Contact^.Height := LongInt(Event.Modifiers);
  Contact^.Pressure := LongInt(Event.Reserved);
  Inc(Frame.ContactCount);
end;

procedure TakeTouchFrame(const Event: TAbiInputEvent; var Actions: TTouchpadActions);
begin
  NoteSource(Event);
  if Event.Source <> FrameSource then
    Frame.ContactCount := 0;
  Frame.Time := Event.Time;
  Frame.Buttons := Event.Code;
  Frame.PadWidth := Event.X;
  Frame.PadHeight := Event.Y;
  Frame.Kind := Event.Modifiers;
  if TouchpadActive then
    Engine.TakeFrame(Frame, Actions);
  Frame.ContactCount := 0;
  FrameSource := Event.Source;
end;

procedure TakePointerDevices(Count: LongInt; var Actions: TTouchpadActions);
begin
  if Count = ExternalPointers then
    Exit;
  ExternalPointers := Count;
  FollowActive(Actions);
  if (Settings[TouchpadOffWithMouse] <> 0) and (SourceCount > 0) then
    if TouchpadActive then
      Say('touchpad on: no mouse connected')
    else
      Say('touchpad off while a mouse is connected');
end;

procedure NoteKeyTyped(Time: QWord);
begin
  Engine.KeyTyped(Time);
end;

procedure ChangeTouchpadSettings(const Settings: TTouchpadSettings; var Actions: TTouchpadActions);
var
  Setting: TTouchpadSetting;
begin
  for Setting := Low(TTouchpadSetting) to High(TTouchpadSetting) do
    Server.Touchpad.Settings[Setting] := ClampTouchpadSetting(Setting, Settings[Setting]);
  Engine.ChangeSettings(Server.Touchpad.Settings);
  FollowActive(Actions);
end;

function CurrentTouchpadSettings: TTouchpadSettings;
begin
  Result := Settings;
end;

function TouchpadsSeen: LongInt;
begin
  Result := SourceCount;
end;

function ExternalPointerDevices: LongInt;
begin
  Result := ExternalPointers;
end;

function TouchpadWaitTime: Int64;
var
  Deadline: QWord;
  Now: QWord;
begin
  Deadline := Engine.NextDeadline;
  if Deadline = 0 then
    Exit(InfiniteWait);
  Now := UptimeMilliseconds;
  if Deadline <= Now then
    Exit(0);
  Result := Int64(Deadline - Now);
end;

procedure StepTouchpad(var Actions: TTouchpadActions);
var
  Deadline: QWord;
  Now: QWord;
begin
  Deadline := Engine.NextDeadline;
  if Deadline = 0 then
    Exit;
  Now := UptimeMilliseconds;
  if Now >= Deadline then
    Engine.Tick(Now, Actions);
end;

function SwipeSettingFor(Fingers: Integer): LongInt;
begin
  if Fingers = 3 then
    Result := Settings[TouchpadThreeFingerSwipes]
  else
    Result := Settings[TouchpadFourFingerSwipes];
end;

initialization
  Settings := DefaultTouchpadSettings;
  Engine := TTouchpadEngine.Create;
  Engine.ChangeSettings(Settings);
  FrameSource := High(LongWord);
  WasActive := True;
finalization
  Engine.Free;
end.
