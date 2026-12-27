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
  Audio output: the part of sound that does not depend on the hardware.

  A sound driver registers each output it has (RegisterAudioOutput) with
  the routines that start and stop playing, report where the hardware is
  in the ring, and set the volume. The output gets a ring of
  AudioPeriodCount pages ("periods") that the hardware plays round and
  round, 16-bit stereo at AudioOutputRate, and a device file of its own:
  /dev/audio0 for the first, then audio1, audio2...

  Mixing. Every open of the device is a stream of its own
  (Io.AudioStreams), with its own format and volume, so any number of
  programs play at once. The mixer thread (RunAudioMixer) keeps
  MixAheadPeriods periods ahead of the hardware: for each it adds up
  every stream's next frames (converted to the output's format and
  rate), clips the sum to 16 bits and writes the period. The hardware
  starts when a stream has something to play and stops after a while of
  silence. Each period the hardware finishes (it interrupts, and the
  driver calls AudioPeriodsElapsed) wakes the mixer.

  A write waits while its stream's queue is full; draining (on request,
  and when the file is closed) waits until everything the stream wrote
  has been played. The output's volume (the hardware's, or the mixer's
  own scaling for hardware without one) applies to every stream; each
  stream also has its own. A muted output plays silence
  (the mixer writes zeros, so it is silent whatever the hardware's
  amplifier can do) and keeps its volume for when it is unmuted.

  One output is the default (the first, until someone chooses another:
  ControlAudioGetDefaultOutput and ...Set on any file), and /dev/audio
  is the default's alias, like a sound server's default sink: a stream
  opened there plays on whichever output is the default, and follows
  it. When the default changes the mixer moves every such stream to the
  new output's list at the top of its next pass (FollowDefaultOutput),
  queue, format, volume and rate conversion kept: the old output plays
  out the periods it had mixed ahead, the new one mixes on from the
  next frame (starting at once, MixAheadPeriods mixed, if it was
  stopped), so the sound moves without a gap. Streams opened on
  /dev/audioN stay on output N. A stream's controls act on the output
  it plays on now (ControlAudioGetOutputNumber says which). The
  monitor /dev/audiomonitor likewise records the output /dev/audio
  plays on; audiomonitorN records output N.

  Locks: the placement lock (a mutex) guards which list a stream is in
  and its Output; it is taken before an output's streams lock, by the
  mixer thread when it moves streams and by opening, closing and
  changing a stream's format. Nothing here runs at interrupt level: the
  driver's interrupt queues a deferred call that calls
  AudioPeriodsElapsed (a spin lock and events), the rest is threads.

  An output whose device goes (a USB headset unplugged) is unregistered
  (UnregisterAudioOutput): the hardware is left alone from then on, its
  ring is freed and /dev/audioN leaves /dev; the streams that follow
  the default move to another output, if there is one, and writes on
  the others fail (ErrorNoDevice). Its place, records and monitor stay
  for the next output registered, which takes them again (audioN once
  more): what an output's driver holds (its ring, its /dev entry and
  the audio ledger entry) is given back, the rest is the system's (the
  resource ledger, docs/architecture/resource-ledger.md).

  Kept across a restart or a swap (migration phase 7, the design's open
  question 4: docs/architecture/driver-framework-recovery.md, "As built
  (phase 7)"): when its node stops to start again (a restart, a
  recovery, a module's reload) the output is held (the class hold,
  Io.DeviceClassHolds) before its driver's removal unregisters it. A held
  output that goes keeps everything but the driver's: its streams stay
  on it (/dev/audio's too: the default does not move), its /dev entry
  stays listed, writes wait instead of failing, and the next output the
  same node registers takes it back (same number, streams, volume and
  monitor) and plays on from the streams' queues. If the node's start
  does not register it again (SettleClassDevicesOfNode), it goes as
  above: the streams that follow the default move, the others fail.

  Equalizer. Each output has an equalizer for each of its routes
  (AudioRoute*: an HD Audio codec's speakers, headphones and line out;
  the main route for an output with one), off until the system settings
  service gives the one kept (ControlAudioSetEqualizer); the driver
  says which route sounds now (SetAudioOutputRoute: headphones plugged
  in) and the mixer runs that route's equalizer (Io.AudioEqualizer) on
  the sum of the streams, before the output's volume and the clip.

  Everyone may change the volumes, the mute and the default, as anyone
  at the machine could turn its knobs; the system settings service
  gives the remembered ones at start, and the Bluetooth service makes
  headphones the default while they stream (so what plays on
  /dev/audio moves to them and back).
}
unit Io.AudioOutput;

{$mode objfpc}
{$pointermath on}

interface

uses
  Io.Manager,
  Io.Dma;

const
  AudioPeriodCount = 16;
  AudioPeriodBytes = 4096;
  AudioPeriodFrames = AudioPeriodBytes div 4;
  AudioOutputRate = 48000;

type
  TAudioDriverRoutines = record
    { Starts playing the ring from its beginning. }
    Start: procedure(Context: Pointer);
    Stop: procedure(Context: Pointer);
    { Bytes into the ring the hardware has played. }
    Position: function(Context: Pointer): LongWord;
    { 0-100 percent, on the curve of Io.AudioVolume (100% is 0 dB: the
      driver turns VolumeMillibels into its amplifier's steps); nil for
      hardware without a volume control (HDMI): the mixer then scales
      the samples itself. }
    SetVolume: procedure(Context: Pointer; Percent: LongWord);
    { What the output is (AudioOutputKind*), for programs to name it. }
    Kind: LongWord;
    { nil, or called after the mixer wrote period Index mod
      AudioPeriodCount (Index counts the periods since Start; the first
      MixAheadPeriods come before Start): for hardware that plays its
      own copy of the ring or needs the period cleaned out of the
      caches. On the mixer's thread. }
    PeriodWritten: procedure(Context: Pointer; Index: QWord);
  end;

  PAudioOutput = ^TAudioOutput;
  TAudioOutput = record
    Routines: TAudioDriverRoutines;
    Context: Pointer;
    { The ring's pages, for the driver to describe to the hardware. }
    Periods: array[0..AudioPeriodCount - 1] of PByte;
    PeriodsPhysical: array[0..AudioPeriodCount - 1] of QWord;
    { What the device that plays the ring is given for each page: its
      bus address (Io.Dma) when the output was registered with the
      device's DMA attributes, else the physical address. }
    PeriodsDeviceAddress: array[0..AudioPeriodCount - 1] of QWord;
    { Private to this unit. }
    Device: PDeviceObject;
    State: Pointer;
  end;

{ Creates an output with its ring and device file (/dev/audio0 for the
  first, audio1, ... after that; the first also makes /dev/audio, the
  default's alias). With Dma (the attributes of the device
  that reads the ring itself) the pages are shared DMA memory that
  device can reach (mapped uncached when it does not snoop, so the
  mixer's writes need no cache maintenance) and PeriodsDeviceAddress
  holds its bus addresses. Without (nil: a driver that copies the ring,
  or translates and cleans it itself) they are ordinary cached pages.
  nil if memory is short. }
function RegisterAudioOutput(const Routines: TAudioDriverRoutines; Context: Pointer;
  Dma: PDmaAttributes = nil): PAudioOutput;
{ The output's device went (its driver's removal; passive level): see
  the unit's comment. The driver's routines are not called once this
  returns, so its context may be freed. }
procedure UnregisterAudioOutput(Output: PAudioOutput);
{ One zeroed page of a ring, with or without Dma as RegisterAudioOutput
  says (Io.AudioInput's rings too). False if memory is short. }
function AllocateAudioPeriod(Dma: PDmaAttributes; out Address: PByte; out Physical: QWord;
  out DeviceAddress: QWord): Boolean;
{ Gives back a page AllocateAudioPeriod took (IsDma: it was given Dma). }
procedure FreeAudioPeriod(IsDma: Boolean; Address: PByte; Physical, DeviceAddress: QWord);
{ For the driver, at dispatch level or below: the hardware went on (it
  interrupted). }
procedure AudioPeriodsElapsed(Output: PAudioOutput);
{ For a driver that reads the ring itself as its clock goes (Bluetooth):
  how many frames the mixer has written since the output started (it
  must not read past them: the ring holds older sound there). }
function AudioFramesMixed(Output: PAudioOutput): QWord;
{ How many outputs registered. }
function AudioOutputCount: Integer;
{ The mixer: a system thread runs this, if there are outputs; it never
  returns. }
procedure RunAudioMixer(Context: Pointer);

type
  TAudioThreadKind = (AudioThreadMixer, AudioThreadCapture);
  TAudioThreadStarter = procedure(Kind: TAudioThreadKind);

{ The start-up's (Kernel.Startup), once threads can be made: starts the
  mixer if there are outputs and the capture thread if there are
  inputs; an output or input registered later (its driver a module
  loaded once the system volume is there, a Bluetooth headset) has its
  thread started as it registers. }
procedure SetAudioThreadStarter(Starter: TAudioThreadStarter);
{ For Io.AudioInput: Kind's thread runs, if threads can be made yet. }
procedure AskForAudioThread(Kind: TAudioThreadKind);
{ The sound registration lock (docs/architecture/sound.md, "Registering
  and its lock"), as Linux's sound_mutex over snd_minors[]: it keeps the
  outputs' and inputs' tables, their numbers and the /dev names that
  move with them (/dev/audioN, audiomonitorN, audioinN) one
  registration's at a time. RegisterAudioOutput, UnregisterAudioOutput,
  RegisterAudioInput and DetachAudioInput take it; an open takes it to
  find its device's output or input. It nests inside the binding lock
  (a driver's start registers under it) and outside the device table's
  and namespace's locks and every lock of the mixer and the capture
  thread (the placement lock, an output's or input's streams lock),
  which never take it. Recursive (an output's registration makes its
  monitor input under it). The start-up's, before any driver starts. }
procedure InitializeAudioRegistration;
procedure AcquireAudioRegistration;
procedure ReleaseAudioRegistration;
{ For the driver: where the output sounds now (AudioRoute*), so the
  mixer runs that route's equalizer. At dispatch level or below. }
procedure SetAudioOutputRoute(Output: PAudioOutput; Route: LongWord);
{ For the driver: what the hardware is (ControlAudioGetHardwareId). }
procedure SetAudioOutputHardwareId(Output: PAudioOutput; HardwareId: QWord);

implementation

uses
  Io.PowerManagement,
  Runtime.Memory,
  Runtime.Text,
  Abi.SystemCalls,
  Memory.Layout,
  Memory.PhysicalPages,
  Memory.KernelHeap,
  Kernel.LedgerOwners,
  Io.ResourceLedger,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.Threads,
  Kernel.Events,
  Kernel.PriorityBoosts,
  Kernel.Mutex,
  Runtime.Atomic,
  Io.AudioStreams,
  Io.AudioInput,
  Io.AudioVolume,
  Io.AudioEqualizer,
  Io.Lights,
  Io.RuntimePower,
  Io.DeviceClassHolds,
  Debug.Output;

type
  PSmallInt = ^SmallInt;

const
  MaximumOutputs = 4;
  MixAheadPeriods = 4;
  { Silent periods after which the hardware stops. }
  StopAfterSilentPeriods = 24;
  { Unity: 0 dB on every output, as loud as the samples are (the system
    settings service gives the volume people chose, at start). }
  DefaultMasterVolume = 100;
  MixerIntervalMilliseconds = 50;

type
  POutputState = ^TOutputState;
  TOutputState = record
    { The streams; taken by the mixer while it mixes. }
    StreamsLock: TMutex;
    Streams: PAudioStream;
    { Guards Played and IsPlaying against the driver's deferred call. }
    Lock: TSpinLock;
    Played: QWord;      { periods the hardware moved past }
    Mixed: QWord;       { periods written }
    IsPlaying: Boolean;
    { The node of the driver that registered it (its ledger owner):
      held while the output plays (runtime power). }
    OwnerNode: LongWord;
    SilentPeriods: LongWord;
    PeriodDone: TEvent;
    MasterVolume: LongWord;
    Muted: Boolean;
    Mix: PInt64;
    { Recording what is played (/dev/audiomonitorN). }
    Monitor: PAudioInput;
    { N of /dev/audioN. }
    Number: Integer;
    { Its device went (UnregisterAudioOutput): nothing plays, its place
      is taken by the next output registered. }
    IsGone: Boolean;
    { Its node stopped to start again: gone, it waits for that node's
      next registration (see the unit's comment). }
    Held: Boolean;
    { The ring's pages are DMA buffers (registered with attributes). }
    RingIsDma: Boolean;
    { Guards Equalizers, Route and EqualizerChanged (the controls and the
      driver against the mixer). }
    EqualizerLock: TSpinLock;
    { What each route's equalizer is set to. }
    Equalizers: array[0..AudioRouteCount - 1] of TAbiAudioEqualizer;
    Route: LongWord;
    { The mixer is to load the route's equalizer (it, or the route,
      changed); RouteChanged: start it afresh. }
    EqualizerChanged: Boolean;
    RouteChanged: Boolean;
    HardwareId: QWord;
    { The mixer's own: the equalizer that runs. }
    Equalizer: TAudioEqualizerState;
  end;

var
  AudioDriver: PDriverObject;
  Outputs: array[0..MaximumOutputs - 1] of PAudioOutput;
  { How many of Outputs are there (OutputCount): the mixer, suspend and
    the controls read it without the registration lock, so it is stored
    with release once the entry and its records are written, and read
    with acquire (Linux's smp_store_release / smp_load_acquire). }
  PublishedOutputCount: PtrUInt;
  MixerWake: TEvent;
  { Suspend to RAM: the mixer leaves the hardware alone meanwhile. }
  MixingSuspended: Boolean;
  { The default output's number (what was chosen), and the output the
    streams opened on /dev/audio were last moved to: the mixer catches
    the second up with the first. }
  DefaultOutput: Integer;
  FollowedOutput: PAudioOutput;
  PlacementLock: TMutex;
  { The monitor of what plays on /dev/audio (/dev/audiomonitor). }
  DefaultMonitor: PAudioInput;
  RegistrationLock: TMutex;

function OutputCount: Integer;
begin
  Result := Integer(AtomicLoad(PublishedOutputCount));
end;

procedure RegisterOutputHolds; forward;

procedure InitializeAudioRegistration;
begin
  InitializeMutex(RegistrationLock);
  RegisterOutputHolds;
end;

procedure AcquireAudioRegistration;
begin
  AcquireMutex(RegistrationLock);
end;

procedure ReleaseAudioRegistration;
begin
  ReleaseMutex(RegistrationLock);
end;

function StateOf(Output: PAudioOutput): POutputState;
begin
  Result := POutputState(Output^.State);
end;

{ --- The hardware ring --------------------------------------------------- }

function AllocateAudioPeriod(Dma: PDmaAttributes; out Address: PByte; out Physical: QWord;
  out DeviceAddress: QWord): Boolean;
var
  Buffer: TDmaBuffer;
begin
  Result := False;
  Address := nil;
  Physical := 0;
  DeviceAddress := 0;
  if Dma = nil then
  begin
    Physical := AllocateZeroedPhysicalPage(PageUsageGeneral);
    if Physical = 0 then
      Exit;
    Address := PByte(PhysicalToVirtual(Physical));
    DeviceAddress := Physical;
    Exit(True);
  end;
  if not AllocateDmaBuffer(Dma^, AudioPeriodBytes, DmaShared, Buffer) then
    Exit;
  Address := Buffer.Address;
  Physical := Buffer.Physical;
  DeviceAddress := Buffer.DeviceAddress;
  Result := True;
end;

procedure AudioPeriodsElapsed(Output: PAudioOutput);
var
  State: POutputState;
  PreviousLevel: TPriorityLevel;
  Playing: LongWord;
begin
  State := StateOf(Output);
  PreviousLevel := AcquireSpinLock(State^.Lock);
  if State^.IsPlaying then
  begin
    Playing := (Output^.Routines.Position(Output^.Context) div AudioPeriodBytes) mod AudioPeriodCount;
    while (State^.Played mod AudioPeriodCount) <> Playing do
      Inc(State^.Played);
  end;
  ReleaseSpinLock(State^.Lock, PreviousLevel);
  SignalEvent(State^.PeriodDone);
  SignalEvent(MixerWake);
end;

function AudioFramesMixed(Output: PAudioOutput): QWord;
begin
  { Written by the mixer only; a 64-bit read is whole. }
  Result := StateOf(Output)^.Mixed * AudioPeriodFrames;
end;

{ Takes the route's equalizer into the one the mixer runs, if it or the
  route changed. On the mixer's thread. }
procedure FollowEqualizer(State: POutputState);
var
  PreviousLevel: TPriorityLevel;
  Settings: TAbiAudioEqualizer;
  Changed, Restart: Boolean;
begin
  PreviousLevel := AcquireSpinLock(State^.EqualizerLock);
  Changed := State^.EqualizerChanged;
  Restart := State^.RouteChanged;
  if Changed then
    Settings := State^.Equalizers[State^.Route];
  State^.EqualizerChanged := False;
  State^.RouteChanged := False;
  ReleaseSpinLock(State^.EqualizerLock, PreviousLevel);
  if not Changed then
    Exit;
  LoadAudioEqualizer(State^.Equalizer, Settings);
  if Restart then
    ResetAudioEqualizer(State^.Equalizer);
end;

{ Mixes every stream into period Index of the ring. Caller holds the
  streams lock. }
procedure MixPeriod(Output: PAudioOutput; Index: QWord);
var
  State: POutputState;
  Stream: PAudioStream;
  Samples: PSmallInt;
  Position: LongWord;
  Value: Int64;
  SoftwareGain: Int64;
  UsesSoftwareVolume: Boolean;
  HadSound: Boolean;
begin
  State := StateOf(Output);
  FillMemory(State^.Mix, AudioPeriodFrames * 2 * SizeOf(Int64), 0);
  HadSound := False;
  Stream := State^.Streams;
  while Stream <> nil do
  begin
    if not Stream^.Paused and MixStream(Stream, State^.Mix, AudioPeriodFrames) then
    begin
      HadSound := True;
      Stream^.LastSoundPeriod := Index;
    end;
    { A program feeding a stream must be in time: the sound boost. }
    SignalEventWithBoost(Stream^.SpaceFreed, BoostSound);
    Stream := Stream^.Next;
  end;
  FollowEqualizer(State);
  RunAudioEqualizer(State^.Equalizer, State^.Mix, AudioPeriodFrames);
  Samples := PSmallInt(Output^.Periods[Index mod AudioPeriodCount]);
  { Hardware without a volume control: the master volume scales the
    sum, by the curve every output's volume follows (Io.AudioVolume). }
  UsesSoftwareVolume := Output^.Routines.SetVolume = nil;
  SoftwareGain := VolumeAmplitude(State^.MasterVolume);
  for Position := 0 to AudioPeriodFrames * 2 - 1 do
  begin
    Value := State^.Mix[Position] div 65536;
    if UsesSoftwareVolume then
      Value := Value * SoftwareGain div 65536;
    if State^.Muted then
      Value := 0;
    if Value > High(SmallInt) then
      Value := High(SmallInt)
    else if Value < Low(SmallInt) then
      Value := Low(SmallInt);
    Samples[Position] := SmallInt(Value);
  end;
  if State^.Monitor <> nil then
    FeedAudioMonitor(State^.Monitor, Samples, AudioPeriodFrames);
  if (DefaultMonitor <> nil) and (Output = FollowedOutput) then
    FeedAudioMonitor(DefaultMonitor, Samples, AudioPeriodFrames);
  if Assigned(Output^.Routines.PeriodWritten) then
    Output^.Routines.PeriodWritten(Output^.Context, Index);
  if HadSound then
    State^.SilentPeriods := 0
  else
    Inc(State^.SilentPeriods);
end;

function AnyStreamHasData(State: POutputState): Boolean;
var
  Stream: PAudioStream;
begin
  Stream := State^.Streams;
  while Stream <> nil do
  begin
    if not Stream^.Paused and (StreamQueuedBytes(Stream) > 0) then
      Exit(True);
    Stream := Stream^.Next;
  end;
  Result := False;
end;

procedure SetPlaying(State: POutputState; Playing: Boolean);
var
  PreviousLevel: TPriorityLevel;
  Changed: Boolean;
begin
  PreviousLevel := AcquireSpinLock(State^.Lock);
  Changed := State^.IsPlaying <> Playing;
  State^.IsPlaying := Playing;
  ReleaseSpinLock(State^.Lock, PreviousLevel);
  { A stream playing holds the device. }
  if Changed then
    if Playing then
      HoldDeviceForClass(State^.OwnerNode)
    else
      ReleaseDeviceForClass(State^.OwnerNode);
end;

{ Keeps the ring ahead of the hardware; starts and stops it. }
procedure ServiceOutput(Output: PAudioOutput);
var
  State: POutputState;
  Played: QWord;
begin
  State := StateOf(Output);
  AcquireMutex(State^.StreamsLock);
  { Its driver went while the mixer came here (UnregisterAudioOutput
    freed the ring under this lock): nothing to mix into. }
  if State^.IsGone then
  begin
    ReleaseMutex(State^.StreamsLock);
    Exit;
  end;
  if not State^.IsPlaying then
  begin
    if AnyStreamHasData(State) then
    begin
      State^.Played := 0;
      State^.Mixed := 0;
      State^.SilentPeriods := 0;
      { What the filters held from the last time is long past. }
      ResetAudioEqualizer(State^.Equalizer);
      while State^.Mixed < MixAheadPeriods do
      begin
        MixPeriod(Output, State^.Mixed);
        Inc(State^.Mixed);
      end;
      SetPlaying(State, True);
      Output^.Routines.Start(Output^.Context);
    end;
    ReleaseMutex(State^.StreamsLock);
    Exit;
  end;
  Played := State^.Played;
  { Fell behind: the hardware is past what was mixed. }
  if State^.Mixed <= Played then
  begin
    DebugBeginMessage;
    DebugWriteTag('audio');
    DebugWrite('the mixer fell behind by ');
    DebugWriteDecimal(Played + 1 - State^.Mixed);
    DebugWriteLine(' periods (they played what the ring held)');
    DebugEndMessage;
    State^.Mixed := Played + 1;
  end;
  while State^.Mixed < Played + MixAheadPeriods do
  begin
    MixPeriod(Output, State^.Mixed);
    Inc(State^.Mixed);
  end;
  if (State^.SilentPeriods >= StopAfterSilentPeriods) and not AnyStreamHasData(State) then
  begin
    Output^.Routines.Stop(Output^.Context);
    SetPlaying(State, False);
    SignalEvent(State^.PeriodDone);
  end;
  ReleaseMutex(State^.StreamsLock);
end;

{ Takes the streams that follow the default off every other output's
  list (in any order: the order of a list does not matter) and puts them
  on Target's. Caller holds the placement lock. }
procedure MoveFollowingStreams(Target: PAudioOutput);
var
  Index: Integer;
  State: POutputState;
  Link: ^PAudioStream;
  Stream: PAudioStream;
  Moving: PAudioStream;
begin
  Moving := nil;
  for Index := 0 to OutputCount - 1 do
  begin
    if Outputs[Index] = Target then
      Continue;
    State := StateOf(Outputs[Index]);
    AcquireMutex(State^.StreamsLock);
    Link := @State^.Streams;
    while Link^ <> nil do
      if Link^^.FollowsDefault then
      begin
        Stream := Link^;
        Link^ := Stream^.Next;
        Stream^.Next := Moving;
        Moving := Stream;
      end
      else
        Link := @Link^^.Next;
    ReleaseMutex(State^.StreamsLock);
  end;
  State := StateOf(Target);
  AcquireMutex(State^.StreamsLock);
  while Moving <> nil do
  begin
    Stream := Moving;
    Moving := Stream^.Next;
    Stream^.Output := Target;
    { Its last sound was counted in the old output's periods. }
    Stream^.LastSoundPeriod := 0;
    Stream^.Next := State^.Streams;
    State^.Streams := Stream;
  end;
  ReleaseMutex(State^.StreamsLock);
  { A drain waiting on the old output looks again, at the new one (after
    Output changed: DrainStream checks it after resetting the event). }
  for Index := 0 to OutputCount - 1 do
    SignalEvent(StateOf(Outputs[Index])^.PeriodDone);
end;

{ The default changed since the streams on /dev/audio were placed: they
  move to it (before any output mixes, so no period is missed). }
procedure FollowDefaultOutput;
var
  Target: PAudioOutput;
begin
  Target := Outputs[DefaultOutput];
  if Target = FollowedOutput then
    Exit;
  AcquireMutex(PlacementLock);
  MoveFollowingStreams(Target);
  FollowedOutput := Target;
  ReleaseMutex(PlacementLock);
end;

procedure RunAudioMixer(Context: Pointer);
var
  Index: Integer;
begin
  while True do
  begin
    WaitForEventWithOptions(MixerWake, MixerIntervalMilliseconds, False);
    if not MixingSuspended then
    begin
      FollowDefaultOutput;
      for Index := 0 to OutputCount - 1 do
        if not StateOf(Outputs[Index])^.IsGone then
          ServiceOutput(Outputs[Index]);
    end;
  end;
end;

{ --- Suspend to RAM ------------------------------------------------------- }

{ Every output stops (each takes the streams lock, so the mixer is not
  in the middle of one); the mixer stays away until resume. }
procedure SuspendOutputs(Context: Pointer);
var
  Index: Integer;
  State: POutputState;
begin
  for Index := 0 to OutputCount - 1 do
  begin
    State := StateOf(Outputs[Index]);
    AcquireMutex(State^.StreamsLock);
    if Index = 0 then
      MixingSuspended := True;
    if State^.IsPlaying then
    begin
      Outputs[Index]^.Routines.Stop(Outputs[Index]^.Context);
      SetPlaying(State, False);
      SignalEvent(State^.PeriodDone);
    end;
    ReleaseMutex(State^.StreamsLock);
  end;
end;

{ The drivers set their hardware up again: the volumes go back, and the
  mixer starts each output again when a stream has something. }
procedure ResumeOutputs(Context: Pointer);
var
  Index: Integer;
begin
  for Index := 0 to OutputCount - 1 do
    if Assigned(Outputs[Index]^.Routines.SetVolume) then
      Outputs[Index]^.Routines.SetVolume(Outputs[Index]^.Context, StateOf(Outputs[Index])^.MasterVolume);
  MixingSuspended := False;
  SignalEvent(MixerWake);
end;

function AudioOutputCount: Integer;
begin
  Result := OutputCount;
end;

{ --- Streams ---------------------------------------------------------------- }

{ Waits until everything Stream wrote has been played (on the output it
  plays on, which may change meanwhile). }
procedure DrainStream(Stream: PAudioStream);
const
  { A device that plays nothing for this many waits of a second has
    stopped: closing does not wait for it any longer. }
  StalledWaitLimit = 3;
var
  Output: PAudioOutput;
  State: POutputState;
  PlayedBefore: QWord;
  StalledWaits: Integer;
begin
  SignalEvent(MixerWake);
  StalledWaits := 0;
  repeat
    Output := PAudioOutput(Stream^.Output);
    State := StateOf(Output);
    ResetEvent(State^.PeriodDone);
    { Moved meanwhile: wait on the new output. }
    if PAudioOutput(Stream^.Output) <> Output then
      Continue;
    { A paused stream would never empty, nor one whose output went. }
    if Stream^.Paused or (State^.IsGone and not State^.Held) then
      Exit;
    if (StreamQueuedBytes(Stream) = 0) and
       (not State^.IsPlaying or (State^.Played > Stream^.LastSoundPeriod)) then
      Exit;
    PlayedBefore := State^.Played;
    if WaitForEventWithOptions(State^.PeriodDone, 1000, True) = WaitAlerted then
      Exit;
    if State^.Played = PlayedBefore then
      Inc(StalledWaits)
    else
      StalledWaits := 0;
  until StalledWaits >= StalledWaitLimit;
end;

function StreamOf(var Request: TIoRequest): PAudioStream;
begin
  Result := PAudioStream(Request.OpenFile^.Context);
end;

{ The output Device is the file of; nil for /dev/audio, the default's
  alias. }
function OutputOfDevice(Device: PDeviceObject): PAudioOutput;
begin
  Result := PAudioOutput(Device^.Extension);
end;

function OutputOfStream(Stream: PAudioStream): PAudioOutput;
begin
  Result := PAudioOutput(Stream^.Output);
end;

function OpenAudioDevice(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Output: PAudioOutput;
  State: POutputState;
  Stream: PAudioStream;
begin
  Stream := CreateAudioStream(AudioOutputRate);
  if Stream = nil then
    Exit(ErrorOutOfMemory);
  { /dev/audioN is found once CreateDevice listed it, before its
    registration gave it its output (and let go of this lock). }
  AcquireAudioRegistration;
  Output := OutputOfDevice(Device);
  ReleaseAudioRegistration;
  AcquireMutex(PlacementLock);
  Stream^.FollowsDefault := Output = nil;
  if Output = nil then
    Output := Outputs[DefaultOutput];
  Stream^.Output := Output;
  State := StateOf(Output);
  AcquireMutex(State^.StreamsLock);
  Stream^.Next := State^.Streams;
  State^.Streams := Stream;
  ReleaseMutex(State^.StreamsLock);
  ReleaseMutex(PlacementLock);
  Request.OpenFile^.Context := Stream;
  Result := ErrorNone;
end;

function CloseAudioDevice(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  State: POutputState;
  Stream: PAudioStream;
  Link: ^PAudioStream;
begin
  Stream := StreamOf(Request);
  Result := ErrorNone;
  if Stream = nil then
    Exit;
  DrainStream(Stream);
  AcquireMutex(PlacementLock);
  State := StateOf(OutputOfStream(Stream));
  AcquireMutex(State^.StreamsLock);
  Link := @State^.Streams;
  while (Link^ <> nil) and (Link^ <> Stream) do
    Link := @Link^^.Next;
  if Link^ = Stream then
    Link^ := Stream^.Next;
  ReleaseMutex(State^.StreamsLock);
  ReleaseMutex(PlacementLock);
  DestroyAudioStream(Stream);
  Request.OpenFile^.Context := nil;
end;

function WriteAudioDevice(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Stream: PAudioStream;
  Done: QWord;
  Taken: QWord;
begin
  Stream := StreamOf(Request);
  Done := 0;
  Result := ErrorNone;
  while Done + Stream^.BytesPerFrame <= Request.Length do
  begin
    { Its output went (a stream of /dev/audio is moved off it by the
      mixer, if there is another output). }
    if StateOf(OutputOfStream(Stream))^.IsGone then
    begin
      { Held for its node's next driver: the write waits for it. }
      if StateOf(OutputOfStream(Stream))^.Held then
      begin
        if WaitForEventWithOptions(Stream^.SpaceFreed, 100, True) = WaitAlerted then
        begin
          if Done = 0 then
            Result := ErrorInterrupted;
          Break;
        end;
        Continue;
      end;
      if Done = 0 then
        Result := ErrorNoDevice;
      Break;
    end;
    ResetEvent(Stream^.SpaceFreed);
    Taken := QueueStreamData(Stream, PByte(Request.Buffer) + Done, Request.Length - Done);
    Done := Done + Taken;
    SignalEvent(MixerWake);
    if (Taken = 0) and (WaitForEventWithOptions(Stream^.SpaceFreed, 1000, True) = WaitAlerted) then
    begin
      if Done = 0 then
        Result := ErrorInterrupted;
      Break;
    end;
  end;
  Request.Information := Int64(Done);
end;

{ ControlAudioGetEqualizer and ...Set: the record is the request's
  buffer. }
function ControlEqualizer(State: POutputState; var Request: TIoRequest): LongInt;
var
  Settings: PAbiAudioEqualizer;
  PreviousLevel: TPriorityLevel;
begin
  if (Request.Buffer = nil) or (Request.Length <> SizeOf(TAbiAudioEqualizer)) then
    Exit(ErrorInvalidArgument);
  Settings := PAbiAudioEqualizer(Request.Buffer);
  if Settings^.Route >= AudioRouteCount then
    Exit(ErrorInvalidArgument);
  if Request.ControlCode = ControlAudioGetEqualizer then
  begin
    PreviousLevel := AcquireSpinLock(State^.EqualizerLock);
    Settings^ := State^.Equalizers[Settings^.Route];
    ReleaseSpinLock(State^.EqualizerLock, PreviousLevel);
    Exit(ErrorNone);
  end;
  if not AudioEqualizerSettingsValid(Settings^) then
    Exit(ErrorInvalidArgument);
  PreviousLevel := AcquireSpinLock(State^.EqualizerLock);
  State^.Equalizers[Settings^.Route] := Settings^;
  if Settings^.Route = State^.Route then
    State^.EqualizerChanged := True;
  ReleaseSpinLock(State^.EqualizerLock, PreviousLevel);
  Result := ErrorNone;
end;

function ControlAudioDevice(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Output: PAudioOutput;
  State: POutputState;
  Stream: PAudioStream;
  Argument: QWord;
begin
  Stream := StreamOf(Request);
  { The output the stream plays on now: on /dev/audio, the default (or
    the one it is about to leave, if the mixer has not moved it yet). }
  Output := OutputOfStream(Stream);
  State := StateOf(Output);
  Argument := Request.ControlArgument;
  Result := ErrorNone;
  case Request.ControlCode of
    ControlAudioGetFormat:
      Request.Information := (Int64(Stream^.Rate) shl 16) or (Int64(Stream^.Channels) shl 8) or Stream^.Kind;
    ControlAudioSetFormat:
      begin
        DrainStream(Stream);
        { Held so no mixer takes the stream while its format changes. }
        AcquireMutex(PlacementLock);
        State := StateOf(OutputOfStream(Stream));
        AcquireMutex(State^.StreamsLock);
        if not SetStreamFormat(Stream, LongWord(Argument shr 16), LongWord((Argument shr 8) and $FF),
          LongWord(Argument and $FF), AudioOutputRate) then
          Result := ErrorInvalidArgument;
        ReleaseMutex(State^.StreamsLock);
        ReleaseMutex(PlacementLock);
      end;
    ControlAudioGetVolume:
      Request.Information := Stream^.Volume;
    ControlAudioSetVolume:
      if Argument > 100 then
        Result := ErrorInvalidArgument
      else
        SetStreamVolume(Stream, LongWord(Argument));
    ControlAudioDrain:
      DrainStream(Stream);
    ControlAudioGetMasterVolume:
      Request.Information := State^.MasterVolume;
    ControlAudioSetMasterVolume:
      if Argument > 100 then
        Result := ErrorInvalidArgument
      else
      begin
        State^.MasterVolume := LongWord(Argument);
        { Under the streams lock: an output being unregistered no longer
          calls its driver. }
        AcquireMutex(State^.StreamsLock);
        if Assigned(Output^.Routines.SetVolume) then
          Output^.Routines.SetVolume(Output^.Context, State^.MasterVolume);
        ReleaseMutex(State^.StreamsLock);
      end;
    ControlAudioGetMute:
      Request.Information := Ord(State^.Muted);
    ControlAudioSetMute:
      if Argument > 1 then
        Result := ErrorInvalidArgument
      else
      begin
        State^.Muted := Argument = 1;
        { ledtrig-audio's audio-mute: the mute lights follow it. }
        SetLightTriggerState('audio-mute', State^.Muted);
      end;
    ControlAudioGetDefaultOutput:
      Request.Information := DefaultOutput;
    ControlAudioSetDefaultOutput:
      if (Argument >= QWord(OutputCount)) or StateOf(Outputs[Argument])^.IsGone then
        Result := ErrorNotFound
      else
      begin
        DefaultOutput := Integer(Argument);
        { The mixer moves the streams of /dev/audio at once. }
        SignalEvent(MixerWake);
      end;
    ControlAudioGetOutputNumber:
      Request.Information := State^.Number;
    ControlAudioGetKind:
      Request.Information := Output^.Routines.Kind;
    ControlAudioGetEqualizer, ControlAudioSetEqualizer:
      Result := ControlEqualizer(State, Request);
    ControlAudioGetRoute:
      Request.Information := State^.Route;
    ControlAudioGetHardwareId:
      Request.Information := Int64(State^.HardwareId);
    ControlAudioGetQueued:
      Request.Information := StreamQueuedBytes(Stream);
    ControlAudioGetPosition:
      Request.Information := Int64(Stream^.FramesTaken);
    ControlAudioDiscard:
      Request.Information := DiscardStreamData(Stream);
    ControlAudioSetPaused:
      if Argument > 1 then
        Result := ErrorInvalidArgument
      else
      begin
        Stream^.Paused := Argument = 1;
        SignalEvent(MixerWake);
      end;
    ControlAudioGetLatency:
      if State^.IsPlaying and (State^.Mixed > State^.Played) then
        Request.Information := Int64(State^.Mixed - State^.Played) * AudioPeriodFrames * 1000000 div AudioOutputRate
      else
        Request.Information := 0;
  else
    Result := ErrorInvalidArgument;
  end;
end;

{ An output's records and the mixer's buffer (nil if memory is short). }
function CreateOutputRecords: PAudioOutput;
var
  State: POutputState;
begin
  State := POutputState(AllocateZeroedKernelMemory(SizeOf(TOutputState)));
  Result := PAudioOutput(AllocateZeroedKernelMemory(SizeOf(TAudioOutput)));
  if State <> nil then
    State^.Mix := PInt64(AllocateKernelMemory(AudioPeriodFrames * 2 * SizeOf(Int64)));
  if (State = nil) or (Result = nil) or (State^.Mix = nil) then
  begin
    if State <> nil then
      FreeKernelMemory(State^.Mix);
    FreeKernelMemory(State);
    FreeKernelMemory(Result);
    Exit(nil);
  end;
  Result^.State := State;
end;

{ Routines for an output whose device went: nothing to call. }
procedure DoNothing(Context: Pointer);
begin
end;

function NoPosition(Context: Pointer): LongWord;
begin
  Result := 0;
end;

procedure FreeAudioPeriod(IsDma: Boolean; Address: PByte; Physical, DeviceAddress: QWord);
var
  Buffer: TDmaBuffer;
begin
  if IsDma then
  begin
    ZeroMemory(@Buffer, SizeOf(Buffer));
    Buffer.Address := Address;
    Buffer.Physical := Physical;
    Buffer.DeviceAddress := DeviceAddress;
    Buffer.SizeInBytes := AudioPeriodBytes;
    FreeDmaBuffer(Buffer);
  end
  else
    FreePhysicalPage(Physical);
end;

{ The ring's pages given back (as AllocateAudioPeriod took them). }
procedure FreeAudioRing(Output: PAudioOutput; IsDma: Boolean);
var
  Index: Integer;
begin
  for Index := 0 to AudioPeriodCount - 1 do
  begin
    if Output^.Periods[Index] = nil then
      Continue;
    FreeAudioPeriod(IsDma, Output^.Periods[Index], Output^.PeriodsPhysical[Index],
      Output^.PeriodsDeviceAddress[Index]);
    Output^.Periods[Index] := nil;
    Output^.PeriodsPhysical[Index] := 0;
    Output^.PeriodsDeviceAddress[Index] := 0;
  end;
end;

procedure FinishGoneOutput(Output: PAudioOutput); forward;

procedure UnregisterAudioOutputLocked(Output: PAudioOutput);
var
  State: POutputState;
begin
  State := StateOf(Output);
  AcquireMutex(PlacementLock);
  AcquireMutex(State^.StreamsLock);
  if State^.IsGone then
  begin
    ReleaseMutex(State^.StreamsLock);
    ReleaseMutex(PlacementLock);
    Exit;
  end;
  if State^.IsPlaying then
  begin
    Output^.Routines.Stop(Output^.Context);
    SetPlaying(State, False);
  end;
  State^.IsGone := True;
  Output^.Routines.Start := @DoNothing;
  Output^.Routines.Stop := @DoNothing;
  Output^.Routines.Position := @NoPosition;
  Output^.Routines.SetVolume := nil;
  Output^.Routines.PeriodWritten := nil;
  Output^.Context := nil;
  FreeAudioRing(Output, State^.RingIsDma);
  ReleaseMutex(State^.StreamsLock);
  ReleaseMutex(PlacementLock);
  LedgerGive(DeviceLedgerAudio, PtrUInt(Output));
  if State^.Held then
  begin
    { Its streams and /dev entry wait for its node's next driver: the
      entry is the kernel's meanwhile (the check after the removal
      finds nothing of the node's left), the next driver's again. }
    if Output^.Device <> nil then
      LedgerHandOver(DeviceLedgerDeviceFile, PtrUInt(Output^.Device), LedgerOwnerKernel);
    DebugBeginMessage;
    DebugWriteTag('audio');
    DebugWrite('audio');
    DebugWriteDecimal(State^.Number);
    DebugWriteLine(' held for its driver''s return');
    DebugEndMessage;
    Exit;
  end;
  FinishGoneOutput(Output);
end;

{ What follows an output's going (the registration lock held): the
  default moves, /dev/audioN leaves, its streams' writes fail. }
procedure FinishGoneOutput(Output: PAudioOutput);
var
  State: POutputState;
  Index: Integer;
begin
  State := StateOf(Output);
  AcquireMutex(PlacementLock);
  { The default moves to another output (the mixer moves the streams of
    /dev/audio to it at its next pass). }
  if Outputs[DefaultOutput] = Output then
    for Index := 0 to OutputCount - 1 do
      if not StateOf(Outputs[Index])^.IsGone then
      begin
        DefaultOutput := Index;
        Break;
      end;
  ReleaseMutex(PlacementLock);
  if Output^.Device <> nil then
    UnlistDevice(Output^.Device);
  Output^.Device := nil;
  SignalEvent(State^.PeriodDone);
  SignalEvent(MixerWake);
  DebugBeginMessage;
  DebugWriteTag('audio');
  DebugWrite('audio');
  DebugWriteDecimal(State^.Number);
  DebugWriteLine(' went');
  DebugEndMessage;
end;

procedure UnregisterAudioOutput(Output: PAudioOutput);
begin
  if Output = nil then
    Exit;
  AcquireAudioRegistration;
  UnregisterAudioOutputLocked(Output);
  ReleaseAudioRegistration;
end;

{ The place of an output that went, -1 if none. }
function GoneOutputPlace: Integer;
var
  Index: Integer;
begin
  for Index := 0 to OutputCount - 1 do
    if StateOf(Outputs[Index])^.IsGone and not StateOf(Outputs[Index])^.Held then
      Exit(Index);
  Result := -1;
end;

{ The place of an output held for Node, -1 if none. }
function HeldOutputPlace(Node: LongWord): Integer;
var
  Index: Integer;
begin
  for Index := 0 to OutputCount - 1 do
    if StateOf(Outputs[Index])^.IsGone and StateOf(Outputs[Index])^.Held and
       (StateOf(Outputs[Index])^.OwnerNode = Node) then
      Exit(Index);
  Result := -1;
end;

{ The class hold (Io.DeviceClassHolds): for a restart, Node's outputs are
  held (their going keeps their streams); for an unbind nothing changes
  (they go when the driver's removal unregisters them). }
function HoldOutputsOfNode(Node: LongWord; Mode: TClassHoldMode; Milliseconds: QWord): Boolean;
var
  Index: Integer;
begin
  Result := True;
  if Mode <> ClassHoldWait then
    Exit;
  AcquireAudioRegistration;
  for Index := 0 to OutputCount - 1 do
    if not StateOf(Outputs[Index])^.IsGone and (StateOf(Outputs[Index])^.OwnerNode = Node) then
      StateOf(Outputs[Index])^.Held := True;
  ReleaseAudioRegistration;
end;

{ Node's driver started (or none will): an output still held for it
  goes as an unplugged one; one its driver kept (it did not go) is no
  longer held. }
procedure SettleOutputsOfNode(Node: LongWord);
var
  Index: Integer;
  State: POutputState;
begin
  AcquireAudioRegistration;
  for Index := 0 to OutputCount - 1 do
  begin
    State := StateOf(Outputs[Index]);
    if not State^.Held or (State^.OwnerNode <> Node) then
      Continue;
    State^.Held := False;
    if State^.IsGone then
    begin
      DebugBeginMessage;
      DebugWriteTag('audio');
      DebugWrite('audio');
      DebugWriteDecimal(State^.Number);
      DebugWriteLine(': its node''s driver did not register it again');
      DebugEndMessage;
      FinishGoneOutput(Outputs[Index]);
    end;
  end;
  ReleaseAudioRegistration;
end;

const
  OutputHoldRoutines: TClassHoldRoutines = (
    Name: 'audio outputs';
    Hold: @HoldOutputsOfNode;
    Settle: @SettleOutputsOfNode;
    DescribeUsers: nil;
    Flush: nil);

procedure RegisterOutputHolds;
begin
  RegisterClassHolds(@OutputHoldRoutines);
end;

{ Every route's equalizer off, the main route sounding. }
procedure ResetEqualizers(State: POutputState);
var
  PreviousLevel: TPriorityLevel;
  Route: LongWord;
begin
  PreviousLevel := AcquireSpinLock(State^.EqualizerLock);
  for Route := 0 to AudioRouteCount - 1 do
  begin
    ZeroMemory(@State^.Equalizers[Route], SizeOf(TAbiAudioEqualizer));
    State^.Equalizers[Route].Route := Route;
    State^.Equalizers[Route].Preamp := LongWord(1) shl AudioEqualizerGainShift;
  end;
  State^.Route := AudioRouteMain;
  State^.HardwareId := 0;
  State^.EqualizerChanged := True;
  State^.RouteChanged := True;
  ReleaseSpinLock(State^.EqualizerLock, PreviousLevel);
end;

procedure SetAudioOutputRoute(Output: PAudioOutput; Route: LongWord);
var
  State: POutputState;
  PreviousLevel: TPriorityLevel;
begin
  if (Output = nil) or (Route >= AudioRouteCount) then
    Exit;
  State := StateOf(Output);
  PreviousLevel := AcquireSpinLock(State^.EqualizerLock);
  if State^.Route <> Route then
  begin
    State^.Route := Route;
    State^.EqualizerChanged := True;
    State^.RouteChanged := True;
  end;
  ReleaseSpinLock(State^.EqualizerLock, PreviousLevel);
end;

procedure SetAudioOutputHardwareId(Output: PAudioOutput; HardwareId: QWord);
var
  State: POutputState;
  PreviousLevel: TPriorityLevel;
begin
  if Output = nil then
    Exit;
  State := StateOf(Output);
  PreviousLevel := AcquireSpinLock(State^.EqualizerLock);
  State^.HardwareId := HardwareId;
  ReleaseSpinLock(State^.EqualizerLock, PreviousLevel);
end;

{ An output that went takes the new one's routines and ring (its
  streams lock held, so the mixer is not in it). False if memory is
  short (it stays gone). }
function TakeGoneOutput(Output: PAudioOutput; const Routines: TAudioDriverRoutines; Context: Pointer;
  Dma: PDmaAttributes): Boolean;
var
  State: POutputState;
  Index: Integer;
begin
  State := StateOf(Output);
  Result := True;
  for Index := 0 to AudioPeriodCount - 1 do
    if Result and not AllocateAudioPeriod(Dma, Output^.Periods[Index], Output^.PeriodsPhysical[Index],
         Output^.PeriodsDeviceAddress[Index]) then
      Result := False;
  State^.RingIsDma := Dma <> nil;
  if not Result then
  begin
    FreeAudioRing(Output, State^.RingIsDma);
    Exit;
  end;
  Output^.Routines := Routines;
  Output^.Context := Context;
  State^.Played := 0;
  State^.Mixed := 0;
  State^.SilentPeriods := 0;
  { Another device: its driver says its route and what it is; its
    equalizers are given again by the settings service. }
  ResetEqualizers(State);
  State^.IsGone := False;
end;

{ A new output in a place an output that went left (audioN again). }
function ReuseGoneOutput(Place: Integer; const Routines: TAudioDriverRoutines; Context: Pointer;
  Dma: PDmaAttributes): PAudioOutput;
const
  EveryoneReadWrite = $1B6; { rw-rw-rw- }
var
  Output: PAudioOutput;
  State: POutputState;
  Taken: Boolean;
  WasHeld: Boolean;
  Name: array[0..15] of Char;
begin
  Result := nil;
  Output := Outputs[Place];
  State := StateOf(Output);
  AcquireMutex(State^.StreamsLock);
  WasHeld := State^.Held;
  Taken := TakeGoneOutput(Output, Routines, Context, Dma);
  if Taken then
  begin
    State^.OwnerNode := CurrentLedgerOwner;
    State^.Held := False;
  end;
  ReleaseMutex(State^.StreamsLock);
  if not Taken then
    Exit;
  if WasHeld and (Output^.Device <> nil) then
  begin
    { Its /dev entry stayed: the streams on it play on. }
    LedgerHandOver(DeviceLedgerDeviceFile, PtrUInt(Output^.Device), CurrentLedgerOwner);
    if Assigned(Routines.SetVolume) then
      Routines.SetVolume(Context, State^.MasterVolume);
    DebugBeginMessage;
    DebugWriteTag('audio');
    DebugWrite('audio');
    DebugWriteDecimal(State^.Number);
    DebugWriteLine(' taken back by its node''s driver');
    DebugEndMessage;
    SignalEvent(MixerWake);
    Exit(Output);
  end;
  CopyText(@Name[0], 'audio', SizeOf(Name));
  Name[5] := Char(Ord('0') + Place);
  Name[6] := #0;
  Output^.Device := CreateDevice(AudioDriver, @Name[0], DeviceKindCharacter, EveryoneReadWrite, 0);
  if Output^.Device <> nil then
    Output^.Device^.Extension := Output;
  if Assigned(Routines.SetVolume) then
    Routines.SetVolume(Context, State^.MasterVolume);
  Result := Output;
end;

function RegisterAudioOutputLocked(const Routines: TAudioDriverRoutines; Context: Pointer;
  Dma: PDmaAttributes): PAudioOutput;
const
  EveryoneReadWrite = $1B6; { rw-rw-rw- }
var
  Dispatch: TDispatchTable;
  State: POutputState;
  Index: Integer;
  Name: array[0..15] of Char;
  Owner: TLedgerOwner;
  PreviousOwner: TLedgerOwner;
begin
  Result := nil;
  Owner := CurrentLedgerOwner;
  if (OutputCount = MaximumOutputs) and (GoneOutputPlace < 0) and (HeldOutputPlace(Owner) < 0) then
    Exit;
  if AudioDriver = nil then
  begin
    FillMemory(@Dispatch, SizeOf(Dispatch), 0);
    Dispatch[IoFunctionOpen] := @OpenAudioDevice;
    Dispatch[IoFunctionClose] := @CloseAudioDevice;
    Dispatch[IoFunctionWrite] := @WriteAudioDevice;
    Dispatch[IoFunctionControl] := @ControlAudioDevice;
    AudioDriver := CreateDriver('audio', Dispatch);
    InitializeEvent(MixerWake, EventKindSynchronization, False);
    InitializeMutex(PlacementLock);
  end;
  if HeldOutputPlace(Owner) >= 0 then
  begin
    Result := ReuseGoneOutput(HeldOutputPlace(Owner), Routines, Context, Dma);
    if Result <> nil then
      LedgerTakeFor(Owner, DeviceLedgerAudio, PtrUInt(Result), 0, 'audio output');
    Exit;
  end;
  if GoneOutputPlace >= 0 then
  begin
    Result := ReuseGoneOutput(GoneOutputPlace, Routines, Context, Dma);
    if Result <> nil then
      LedgerTakeFor(Owner, DeviceLedgerAudio, PtrUInt(Result), 0, 'audio output');
    Exit;
  end;
  { The records, the mixer's buffer and the monitor are the system's
    (kept for the next output in this place); the ring and /dev/audioN
    are the driver's node's. }
  PreviousOwner := EnterLedgerOwner(LedgerOwnerKernel);
  Result := CreateOutputRecords;
  LeaveLedgerOwner(PreviousOwner);
  if Result = nil then
    Exit;
  State := StateOf(Result);
  { audio0, audio1, ... (MaximumOutputs is under ten). }
  CopyText(@Name[0], 'audio', SizeOf(Name));
  Name[5] := Char(Ord('0') + OutputCount);
  Name[6] := #0;
  State^.RingIsDma := Dma <> nil;
  for Index := 0 to AudioPeriodCount - 1 do
    if not AllocateAudioPeriod(Dma, Result^.Periods[Index], Result^.PeriodsPhysical[Index],
         Result^.PeriodsDeviceAddress[Index]) then
      Exit(nil);
  Result^.Routines := Routines;
  Result^.Context := Context;
  InitializeMutex(State^.StreamsLock);
  InitializeSpinLock(State^.Lock);
  InitializeSpinLock(State^.EqualizerLock);
  ResetEqualizers(State);
  InitializeEvent(State^.PeriodDone, EventKindNotification, False);
  State^.MasterVolume := DefaultMasterVolume;
  State^.Number := OutputCount;
  State^.OwnerNode := Owner;
  Result^.Device := CreateDevice(AudioDriver, @Name[0], DeviceKindCharacter, EveryoneReadWrite, 0);
  if Result^.Device = nil then
    Exit(nil);
  Result^.Device^.Extension := Result;
  if Assigned(Routines.SetVolume) then
    Routines.SetVolume(Context, DefaultMasterVolume);
  PreviousOwner := EnterLedgerOwner(LedgerOwnerKernel);
  State^.Monitor := RegisterAudioMonitor(OutputCount);
  Outputs[OutputCount] := Result;
  if OutputCount = 0 then
  begin
    RegisterPowerHandler('audio outputs', PowerStageServices, @SuspendOutputs, @ResumeOutputs, nil);
    { /dev/audio: no output of its own (nil extension); its streams play
      on the default, which starts as this one. }
    FollowedOutput := Result;
    CreateDevice(AudioDriver, 'audio', DeviceKindCharacter, EveryoneReadWrite, 0);
    DefaultMonitor := RegisterDefaultAudioMonitor;
  end;
  LeaveLedgerOwner(PreviousOwner);
  { Last: whoever reads the count then sees the entry, its records,
    the monitor and, for the first, /dev/audio's. }
  AtomicStore(PublishedOutputCount, PtrUInt(OutputCount + 1));
  LedgerTakeFor(Owner, DeviceLedgerAudio, PtrUInt(Result), 0, 'audio output');
  AskForAudioThread(AudioThreadMixer);
end;

{ Two at once (a Bluetooth headset's from its thread, an HDMI port's from
  a driver's start) would take the same number and place. }
function RegisterAudioOutput(const Routines: TAudioDriverRoutines; Context: Pointer;
  Dma: PDmaAttributes): PAudioOutput;
begin
  AcquireAudioRegistration;
  Result := RegisterAudioOutputLocked(Routines, Context, Dma);
  ReleaseAudioRegistration;
end;

var
  ThreadStarter: TAudioThreadStarter;
  ThreadStarted: array[TAudioThreadKind] of PtrUInt;

{ The thread is the system's, not the node's whose driver registered
  the first output (its stop must not find it in its ledger). }
procedure AskForAudioThread(Kind: TAudioThreadKind);
var
  PreviousOwner: TLedgerOwner;
begin
  if not Assigned(ThreadStarter) then
    Exit;
  if AtomicExchange(ThreadStarted[Kind], 1) <> 0 then
    Exit;
  PreviousOwner := EnterLedgerOwner(LedgerOwnerKernel);
  ThreadStarter(Kind);
  LeaveLedgerOwner(PreviousOwner);
end;

procedure SetAudioThreadStarter(Starter: TAudioThreadStarter);
begin
  ThreadStarter := Starter;
  if AudioOutputCount > 0 then
    AskForAudioThread(AudioThreadMixer);
  if AudioInputCount > 0 then
    AskForAudioThread(AudioThreadCapture);
end;

end.
