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
  A codec driver's jacks as properties of its node (Drivers.HdAudio.Jacks
  finds and reads them): each jack's state is the property named after
  it (jack.headphone = "plugged in"), read when the driver starts and,
  when a jack can detect presence, every second by the codec's thread
  (Linux's jack polling: unsolicited responses would need the command
  rings). A change sets the property, posts DeviceEventPropertyChanged
  ("jack.headphone=unplugged") and calls the driver's Changed routine
  (from the thread, at passive level).
}
unit Drivers.HdAudio.JackWatch;

{$mode objfpc}

interface

uses
  Kernel.Events,
  Io.DeviceNodes,
  Drivers.HdAudio.Verbs,
  Drivers.HdAudio.Codecs,
  Drivers.HdAudio.Jacks;

type
  TJackChanged = procedure(Context: Pointer; Jack: LongInt);
  { Called by the thread each second after the jacks were read (the
    HDMI codec asks the display driver about its monitors there). }
  TJackPolled = procedure(Context: Pointer);

  TJackWatch = record
    Node: PDeviceNode;
    Access: THdAudioCodecAccess;
    Jacks: TCodecJacks;
    Changed: TJackChanged;
    ChangedContext: Pointer;
    Polled: TJackPolled;
    { The owner sets the jacks' presence (SetJackPresence): the pins'
      sense is not read (an HDMI codec whose display driver tells it
      about the monitors, as Linux's audio component does). Set before
      StartJackWatch, which reads the pins once all the same. }
    External: Boolean;
    HasWatcher: Boolean;
    Stopping: Boolean;
    Wake: TEvent;
    Ended: TEvent;
  end;
  PJackWatch = ^TJackWatch;

{ Finds the codec's jacks, publishes them, and starts the thread if one
  detects presence or Polled is given (called with ChangedContext).
  Watch must stay where it is until StopJackWatch. }
procedure StartJackWatch(var Watch: TJackWatch; Node: PDeviceNode; constref Access: THdAudioCodecAccess;
  Overrides: PPinOverrides; Changed: TJackChanged; ChangedContext: Pointer; Polled: TJackPolled = nil);
{ The owner's presence for Jack (External): published and announced
  when it changed. }
procedure SetJackPresence(var Watch: TJackWatch; Jack: LongInt; Present, EldValid: Boolean);
{ The thread ended (False if it did not in time). }
function StopJackWatch(var Watch: TJackWatch): Boolean;

implementation

uses
  Abi.SystemCalls,
  Kernel.Threads,
  Processes.Thread,
  Io.TextBuffers,
  Io.DeviceEvents;

const
  JackPollMilliseconds = 1000;
  JackWatcherEndMilliseconds = 5000;

procedure PublishJack(var Watch: TJackWatch; Index: LongInt; Announce: Boolean);
var
  Text: array[0..DeviceEventTextLength - 1] of Char;
  State: PChar;
begin
  State := JackStateText(Watch.Jacks.Items[Index]);
  SetNodeTextProperty(Watch.Node, @Watch.Jacks.Items[Index].Name[0], State);
  if not Announce then
    Exit;
  Text[0] := #0;
  AppendText(@Text[0], SizeOf(Text), @Watch.Jacks.Items[Index].Name[0]);
  AppendText(@Text[0], SizeOf(Text), '=');
  AppendText(@Text[0], SizeOf(Text), State);
  if Watch.Node^.Driver <> nil then
    PostDeviceEvent(Watch.Node, DeviceEventPropertyChanged, Watch.Node^.Driver^.Name, @Text[0])
  else
    PostDeviceEvent(Watch.Node, DeviceEventPropertyChanged, nil, @Text[0]);
  if Assigned(Watch.Changed) then
    Watch.Changed(Watch.ChangedContext, Index);
end;

procedure ReadJacks(var Watch: TJackWatch; Announce: Boolean);
var
  Index: LongInt;
begin
  if Watch.External and Announce then
    Exit;
  for Index := 0 to Watch.Jacks.Count - 1 do
    if ReadJackPresence(Watch.Access, Watch.Jacks.Items[Index]) or not Announce then
      PublishJack(Watch, Index, Announce);
end;

procedure WatchJacks(Context: Pointer);
var
  Watch: PJackWatch;
begin
  Watch := PJackWatch(Context);
  while not Watch^.Stopping do
  begin
    WaitForEventWithOptions(Watch^.Wake, JackPollMilliseconds, False);
    if Watch^.Stopping then
      Break;
    ReadJacks(Watch^, True);
    if Assigned(Watch^.Polled) then
      Watch^.Polled(Watch^.ChangedContext);
  end;
  SignalEvent(Watch^.Ended);
end;

procedure StartJackWatch(var Watch: TJackWatch; Node: PDeviceNode; constref Access: THdAudioCodecAccess;
  Overrides: PPinOverrides; Changed: TJackChanged; ChangedContext: Pointer; Polled: TJackPolled);
begin
  Watch.Node := Node;
  Watch.Access := Access;
  Watch.Changed := Changed;
  Watch.ChangedContext := ChangedContext;
  Watch.Polled := Polled;
  Watch.Stopping := False;
  Watch.HasWatcher := False;
  FindCodecJacks(Access, Overrides, Watch.Jacks);
  ReadJacks(Watch, False);
  SetNodeIntegerProperty(Node, 'jacks', Watch.Jacks.Count);
  if (DetectableJackCount(Watch.Jacks) = 0) and not Assigned(Polled) then
    Exit;
  InitializeEvent(Watch.Wake, EventKindSynchronization, False);
  InitializeEvent(Watch.Ended, EventKindNotification, False);
  Watch.HasWatcher := CreateSystemThread(@WatchJacks, @Watch, DefaultThreadPriority, 'HdAudioJacks', False) <> nil;
end;

procedure SetJackPresence(var Watch: TJackWatch; Jack: LongInt; Present, EldValid: Boolean);
var
  Presence: TJackPresence;
begin
  if (Jack < 0) or (Jack >= Watch.Jacks.Count) then
    Exit;
  if Present then
    Presence := JackPresent
  else
    Presence := JackAbsent;
  EldValid := Present and EldValid;
  if (Watch.Jacks.Items[Jack].Presence = Presence) and (Watch.Jacks.Items[Jack].EldValid = EldValid) then
    Exit;
  Watch.Jacks.Items[Jack].Presence := Presence;
  Watch.Jacks.Items[Jack].EldValid := EldValid;
  PublishJack(Watch, Jack, True);
end;

function StopJackWatch(var Watch: TJackWatch): Boolean;
begin
  Result := True;
  if not Watch.HasWatcher then
    Exit;
  Watch.Stopping := True;
  SignalEvent(Watch.Wake);
  if WaitForEventWithOptions(Watch.Ended, JackWatcherEndMilliseconds, False) <> WaitSignaled then
    Exit(False);
  Watch.HasWatcher := False;
end;

end.
