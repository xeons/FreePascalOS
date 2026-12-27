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
  Sound registrations at once (docs/architecture/sound.md, "Registering
  and its lock"): with the audioregistrationtest option (a machine with
  no sound of its own: the test's inputs and outputs stay), three
  threads register together, released at the same moment, round after
  round: one a codec's input, one a headset's (which goes after every
  codec's, so the codecs' registering moves it along), one an output
  (which makes its monitor input, in the same table). Afterwards
  /dev/audioin, audioin1, ... are the inputs in their ranks' order, each
  once and with its own input; /dev/audio0, ... the outputs each once;
  every monitor there. scripts/test-audio-registration.py boots it.
}
unit Kernel.AudioRegistrationTest;

{$mode objfpc}
{$pointermath on}

interface

procedure RunAudioRegistrationTestIfAsked;

implementation

uses
  Runtime.Atomic,
  Runtime.Memory,
  Runtime.Text,
  Kernel.Threads,
  Kernel.Scheduler,
  Kernel.Events,
  Kernel.Options,
  Abi.SystemCalls,
  Processes.Thread,
  Io.Manager,
  Io.AudioOutput,
  Io.AudioInput,
  Kernel.SelfTest;

const
  OptionAudioRegistrationTest = 'audioregistrationtest';
  RoundCount = 3;
  WorkerCount = 3;
  WaitLimitMilliseconds = 30000;

type
  TWorkerKind = (WorkerCodecInput, WorkerHeadsetInput, WorkerOutput);

  TWorker = record
    Kind: TWorkerKind;
    Finished: TEvent;
    Inputs: array[0..RoundCount - 1] of PAudioInput;
    Outputs: array[0..RoundCount - 1] of PAudioOutput;
  end;
  PWorker = ^TWorker;

var
  Workers: array[0..WorkerCount - 1] of TWorker;
  { Each worker counts itself in here before every round, and goes once
    all are in. }
  Arrived: Int64;

procedure DoNothing(Context: Pointer);
begin
end;

function NoPosition(Context: Pointer): LongWord;
begin
  Result := 0;
end;

procedure NoGain(Context: Pointer; Percent: LongWord);
begin
end;

{ Waits until every worker arrived for Round: spinning, so that the
  workers on other processors go at the same instant, and now and then
  giving the processor to one that has not arrived. }
procedure MeetOthers(Round: Integer);
var
  Spins: LongWord;
begin
  AtomicIncrement(Arrived);
  Spins := 0;
  while AtomicFetchAndAdd(Arrived, 0) < Int64(WorkerCount) * (Round + 1) do
  begin
    Inc(Spins);
    if Spins mod 4096 = 0 then
      YieldExecution;
  end;
end;

procedure WorkerMain(Context: Pointer);
var
  Worker: PWorker;
  Round: Integer;
  InputRoutines: TAudioInputRoutines;
  OutputRoutines: TAudioDriverRoutines;
begin
  Worker := PWorker(Context);
  FillMemory(@InputRoutines, SizeOf(InputRoutines), 0);
  InputRoutines.Start := @DoNothing;
  InputRoutines.Stop := @DoNothing;
  InputRoutines.Position := @NoPosition;
  InputRoutines.SetGain := @NoGain;
  FillMemory(@OutputRoutines, SizeOf(OutputRoutines), 0);
  OutputRoutines.Start := @DoNothing;
  OutputRoutines.Stop := @DoNothing;
  OutputRoutines.Position := @NoPosition;
  for Round := 0 to RoundCount - 1 do
  begin
    MeetOthers(Round);
    case Worker^.Kind of
      WorkerCodecInput:
        Worker^.Inputs[Round] := RegisterAudioInput(InputRoutines, Worker, AudioInputRankCodec);
      WorkerHeadsetInput:
        Worker^.Inputs[Round] := RegisterAudioInput(InputRoutines, Worker, AudioInputRankHeadset);
      WorkerOutput:
        Worker^.Outputs[Round] := RegisterAudioOutput(OutputRoutines, Worker);
    end;
  end;
  SignalEvent(Worker^.Finished);
end;

{ Base, then Base followed by Number if it is not 0 (audioin, audioin1). }
procedure NameNumbered(Name: PChar; Capacity: Integer; Base: PChar; Number: Integer; ZeroBare: Boolean);
var
  Length: Integer;
begin
  CopyText(Name, Base, Capacity);
  if ZeroBare and (Number = 0) then
    Exit;
  Length := TextLength(Name);
  Name[Length] := Char(Ord('0') + Number);
  Name[Length + 1] := #0;
end;

function ExtensionOf(Name: PChar): Pointer;
var
  Device: PDeviceObject;
begin
  Device := FindDevice(Name);
  if Device = nil then
    Exit(nil);
  Result := Device^.Extension;
end;

{ Which worker registered Input; -1 if none did. }
function WorkerOfInput(Input: Pointer): Integer;
var
  Index: Integer;
  Round: Integer;
begin
  for Index := 0 to WorkerCount - 1 do
    for Round := 0 to RoundCount - 1 do
      if (Input <> nil) and (Workers[Index].Inputs[Round] = Input) then
        Exit(Index);
  Result := -1;
end;

function OutputWasRegistered(Output: Pointer): Boolean;
var
  Round: Integer;
begin
  for Round := 0 to RoundCount - 1 do
    if (Output <> nil) and (Workers[Ord(WorkerOutput)].Outputs[Round] = Output) then
      Exit(True);
  Result := False;
end;

procedure CheckTheInputs;
var
  Name: array[0..23] of Char;
  Seen: array[0..WorkerCount * RoundCount - 1] of Pointer;
  Number: Integer;
  Index: Integer;
  Worker: Integer;
  Input: Pointer;
begin
  FillMemory(@Seen[0], SizeOf(Seen), 0);
  Check(AudioInputCount = 2 * RoundCount, 'audio registration test: not every input was counted once');
  for Number := 0 to 2 * RoundCount - 1 do
  begin
    NameNumbered(@Name[0], SizeOf(Name), 'audioin', Number, True);
    Input := ExtensionOf(@Name[0]);
    Worker := WorkerOfInput(Input);
    Check(Worker >= 0, 'audio registration test: an /dev/audioinN is missing or not a registered input');
    { The codecs' first, then the headsets'. }
    if Number < RoundCount then
      Check(Worker = Ord(WorkerCodecInput), 'audio registration test: a headset''s input is before a codec''s')
    else
      Check(Worker = Ord(WorkerHeadsetInput), 'audio registration test: a codec''s input is after a headset''s');
    for Index := 0 to Number - 1 do
      Check(Seen[Index] <> Input, 'audio registration test: two /dev/audioinN are the same input');
    Seen[Number] := Input;
  end;
  NameNumbered(@Name[0], SizeOf(Name), 'audioin', 2 * RoundCount, True);
  Check(FindDevice(@Name[0]) = nil, 'audio registration test: an /dev/audioinN too many');
end;

procedure CheckTheOutputs;
var
  Name: array[0..23] of Char;
  Seen: array[0..RoundCount - 1] of Pointer;
  Number: Integer;
  Index: Integer;
  Output: Pointer;
begin
  FillMemory(@Seen[0], SizeOf(Seen), 0);
  Check(AudioOutputCount = RoundCount, 'audio registration test: not every output was counted once');
  for Number := 0 to RoundCount - 1 do
  begin
    NameNumbered(@Name[0], SizeOf(Name), 'audio', Number, False);
    Output := ExtensionOf(@Name[0]);
    Check(OutputWasRegistered(Output), 'audio registration test: an /dev/audioN is missing or not a registered output');
    for Index := 0 to Number - 1 do
      Check(Seen[Index] <> Output, 'audio registration test: two /dev/audioN are the same output');
    Seen[Number] := Output;
    NameNumbered(@Name[0], SizeOf(Name), 'audiomonitor', Number, False);
    Check(FindDevice(@Name[0]) <> nil, 'audio registration test: an output''s /dev/audiomonitorN is missing');
  end;
  Check(FindDevice('audio') <> nil, 'audio registration test: /dev/audio is missing');
  Check(FindDevice('audiomonitor') <> nil, 'audio registration test: /dev/audiomonitor is missing');
  NameNumbered(@Name[0], SizeOf(Name), 'audiomonitor', RoundCount, False);
  Check(FindDevice(@Name[0]) = nil, 'audio registration test: an /dev/audiomonitorN too many');
end;

procedure RunAudioRegistrationTestIfAsked;
var
  Index: Integer;
  Round: Integer;
begin
  if not KernelOptionIsSet(OptionAudioRegistrationTest) then
    Exit;
  Check((AudioInputCount = 0) and (AudioOutputCount = 0),
    'audio registration test: the machine has sound of its own');
  Arrived := 0;
  for Index := 0 to WorkerCount - 1 do
  begin
    FillMemory(@Workers[Index], SizeOf(TWorker), 0);
    Workers[Index].Kind := TWorkerKind(Index);
    InitializeEvent(Workers[Index].Finished, EventKindNotification, False);
  end;
  for Index := 0 to WorkerCount - 1 do
    Check(CreateSystemThread(@WorkerMain, @Workers[Index], DefaultThreadPriority, 'AudioRegistrationTest',
      False) <> nil, 'audio registration test: could not create a thread');
  for Index := 0 to WorkerCount - 1 do
    Check(WaitForEventWithOptions(Workers[Index].Finished, WaitLimitMilliseconds, False) = WaitSignaled,
      'audio registration test: a thread did not finish');
  for Round := 0 to RoundCount - 1 do
  begin
    Check(Workers[Ord(WorkerCodecInput)].Inputs[Round] <> nil, 'audio registration test: a codec''s input failed');
    Check(Workers[Ord(WorkerHeadsetInput)].Inputs[Round] <> nil, 'audio registration test: a headset''s input failed');
    Check(Workers[Ord(WorkerOutput)].Outputs[Round] <> nil, 'audio registration test: an output failed');
  end;
  CheckTheInputs;
  CheckTheOutputs;
  ReportPassed('audio inputs and outputs registered at once, from three threads');
end;

end.
