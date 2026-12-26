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
  virtio-sound (virtio 1.x section 5.14; Linux 7.3.7's sound/virtio/:
  virtio_card.c, virtio_ctl_msg.c, virtio_pcm.c, virtio_pcm_msg.c,
  virtio_pcm_ops.c, virtio_jack.c, virtio_chmap.c, virtio_kctl.c and
  uapi/linux/virtio_snd.h), into the sound class (Io.AudioOutput,
  Io.AudioInput): QEMU's virtio-sound-pci and virtio-sound-device.

  A legacy transport (virtio-mmio version 1) is refused ("device does
  not comply with spec version 1.x", virtsnd_validate). Feature:
  VIRTIO_SND_F_CTLS (0). Queues: control 0, event 1, tx 2, rx 3.
  The configuration's jacks (0), streams (4), chmaps (8) and controls
  (12, with CTLS) are read; each is queried with its *_INFO request
  (struct virtio_snd_query_info: start 0, all of them, the entry's
  size), as virtsnd_build_devs: jacks (24 bytes: the HD Audio function
  node, features, pin default configuration and capabilities, connected),
  streams (32 bytes: features, the formats' and rates' bit maps,
  direction, the channel range; "invalid channel range", "no supported
  PCM sample formats found", "no supported PCM frame rates found" and
  "unknown direction" refused as Linux does), channel maps (24 bytes:
  direction, channels, up to 18 positions) and controls (96 bytes: role,
  type, access, count, index, name, the integer range or enumerated
  item count; an unknown type, a count above the value's room or an
  enumerated control without items refused, "control #N: ..."), with
  CTL_ENUM_ITEMS for enumerated ones (64 bytes an item).

  Control messages go one at a time, waited for up to msg_timeout_ms
  (1000 ms, "control message (0x...) timeout"), their status mapped as
  virtsnd_ctl_msg_send (OK, NOT_SUPP, IO_ERR, anything else invalid).
  The event queue is filled with one 8-byte event a descriptor
  (virtsnd_find_vqs) and enabled once everything is built: JACK_CONNECTED
  and _DISCONNECTED (a headphone jack's default configuration, device 2,
  makes the output's route headphones while it is connected),
  PCM_PERIOD_ELAPSED (nothing, as Linux), PCM_XRUN (logged and counted:
  Linux stops the stream with an xrun, the mixer here plays on) and
  CTL_NOTIFY (the control read again).

  The sound class plays and records 16-bit stereo at 48 kHz in rings of
  AudioPeriodCount pages: the first output stream and the first input
  stream that take S16 (5), 48000 (rate 7) and two channels become
  /dev/audioN and /dev/audioinN; their SET_PARAMS (buffer 64 KiB, period
  4 KiB, MSG_POLLING and EVT_XRUNS when the stream has them) and PREPARE
  are sent at start, START when the mixer starts, STOP then RELEASE
  (messages waited back, "SID N: failed to flush I/O queue") then PREPARE
  again when it stops (trigger, sync_stop and prepare). A period is one
  I/O message (virtio_pcm_msg: the xfer header with the stream id, the
  period's page, the status), offered as the mixer writes it
  (PeriodWritten; Linux sends as the application's pointer moves) and
  counted played when the device gives it back; capture offers every
  period at start and each again once the capture thread had it. The
  output's volume is the device's VOLUME control when it has a writable
  integer one (scaled linearly over its range), else the mixer's; MUTE
  is not used (the mixer plays silence). The other streams, jacks,
  channel maps and controls are listed in the log and the node's
  properties.

  Left: streams in other formats, rates or channel counts (the sound
  class is 16-bit stereo 48 kHz), JACK_REMAP, the TLV requests, SHMEM
  features (Linux has none either). There is no output kind for virtio
  in the ABI yet: the output says "Sound output" (kind 0).
}
unit Drivers.VirtioSound;

{$mode objfpc}
{$pointermath on}

interface

procedure RegisterVirtioSoundDriver;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Runtime.Text,
  Memory.KernelHeap,
  Kernel.Arch.TrapFrame,
  Kernel.Clock,
  Kernel.Events,
  Kernel.Mutex,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.Scheduler,
  Kernel.DeferredCalls,
  Kernel.Threads,
  Processes.Thread,
  Io.Dma,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.DeviceManager,
  Io.SubFunctionMatching,
  Io.AudioOutput,
  Io.AudioInput,
  Io.TextBuffers,
  Debug.Output,
  Drivers.VirtioPci;

const
  DriverName = 'virtio-snd';
  ModernSoundDeviceId = $1040 + 25;

  FeatureControls = 0;

  ConfigurationJacks = 0;
  ConfigurationStreams = 4;
  ConfigurationChannelMaps = 8;
  ConfigurationControls = 12;

  QueueControl = 0;
  QueueEvent = 1;
  QueueTransmit = 2;
  QueueReceive = 3;
  QueueCount = 4;

  DirectionOutput = 0;
  DirectionInput = 1;

  RequestJackInfo = 1;
  RequestPcmInfo = $0100;
  RequestPcmSetParameters = $0101;
  RequestPcmPrepare = $0102;
  RequestPcmRelease = $0103;
  RequestPcmStart = $0104;
  RequestPcmStop = $0105;
  RequestChannelMapInfo = $0200;
  RequestControlInfo = $0300;
  RequestControlEnumItems = $0301;
  RequestControlRead = $0302;
  RequestControlWrite = $0303;

  EventJackConnected = $1000;
  EventJackDisconnected = $1001;
  EventPcmPeriodElapsed = $1100;
  EventPcmXrun = $1101;
  EventControlNotify = $1200;

  StatusOk = $8000;
  StatusBadMessage = $8001;
  StatusNotSupported = $8002;
  StatusIoError = $8003;

  PcmFeatureMessagePolling = 2;
  PcmFeatureEventXruns = 4;
  FormatS16 = 5;
  Rate48000 = 7;
  { VIRTIO_SND_PCM_FMT_IMA_ADPCM to _IEC958_SUBFRAME. }
  FormatCount = 25;
  RateValues: array[0..13] of LongWord = (5512, 8000, 11025, 16000, 22050, 32000, 44100, 48000, 64000, 88200,
    96000, 176400, 192000, 384000);

  ControlRoleVolume = 1;
  ControlRoleMute = 2;
  ControlTypeBoolean = 0;
  ControlTypeInteger = 1;
  ControlTypeInteger64 = 2;
  ControlTypeEnumerated = 3;
  ControlTypeBytes = 4;
  ControlTypeIec958 = 5;
  ControlAccessWrite = 1;
  { g_v2a_count_map: the values a virtio_snd_ctl_value holds. }
  ControlCounts: array[0..5] of LongWord = (128, 128, 64, 128, 512, 1);
  ControlValueBytes = 512;

  JackInfoBytes = 24;
  PcmInfoBytes = 32;
  ChannelMapInfoBytes = 24;
  ControlInfoBytes = 96;
  EnumItemBytes = 64;
  EventBytes = 8;
  MaximumChannelMapPositions = 18;
  HeadphoneDevice = 2;

  MessageTimeoutMilliseconds = 1000;
  MaximumEvents = 512;
  MaximumStreams = 64;
  MaximumJacks = 64;
  MaximumControls = 128;
  RingBytes = AudioPeriodCount * AudioPeriodBytes;
  { A period's message: the xfer header, the page, the status. }
  DescriptorsPerPeriod = 3;
  ThreadPriority = 8;
  EndMilliseconds = 5000;

type
  PSoundCard = ^TSoundCard;

  TPcmStream = record
    Card: PSoundCard;
    Id: LongWord;
    Direction: Byte;
    Features: LongWord;
    Formats: QWord;
    Rates: QWord;
    ChannelsMinimum: Byte;
    ChannelsMaximum: Byte;
    FunctionNode: LongWord;
    Queue: PVirtqueue;
    { The message headers and statuses: 16 bytes a period (xfer at 0,
      status at 8). }
    Headers: TDmaBuffer;
    PeriodsDeviceAddress: array[0..AudioPeriodCount - 1] of QWord;
    { Messages with the device; periods it gave back since the start. }
    Outstanding: LongWord;
    Completed: QWord;
    Enabled: Boolean;
    Prepared: Boolean;
    Xruns: LongWord;
  end;
  PPcmStream = ^TPcmStream;

  TJack = record
    FunctionNode: LongWord;
    Features: LongWord;
    DefaultConfiguration: LongWord;
    Capabilities: LongWord;
    Connected: Boolean;
  end;

  TControl = record
    Role: LongWord;
    ControlType: LongWord;
    Access: LongWord;
    Count: LongWord;
    Index: LongWord;
    Name: array[0..44] of Char;
    Minimum: Int64;
    Maximum: Int64;
    Step: Int64;
    Items: LongWord;
  end;

  TSoundCard = record
    Node: PDeviceNode;
    Virtio: TVirtioDevice;
    Queues: array[0..QueueCount - 1] of TVirtqueue;
    QueuePointers: array[0..QueueCount - 1] of PVirtqueue;
    HasControls: Boolean;
    StreamCount: LongWord;
    Streams: array[0..MaximumStreams - 1] of TPcmStream;
    JackCount: LongWord;
    Jacks: array[0..MaximumJacks - 1] of TJack;
    ChannelMapCount: LongWord;
    ControlCount: LongWord;
    Controls: array[0..MaximumControls - 1] of TControl;
    { The control queue: one message at a time. }
    ControlLock: TMutex;
    Request: TDmaBuffer;
    Response: TDmaBuffer;
    Events: TDmaBuffer;
    EventCount: Word;
    { The tx and rx queues: offered from the mixer's and capture's
      threads, taken in the deferred call. }
    QueueLock: TSpinLock;
    Playback: PPcmStream;
    Capture: PPcmStream;
    Output: PAudioOutput;
    Input: PAudioInput;
    VolumeControl: Integer;
    HeadphoneJack: Integer;
    Interrupt: TDeferredCall;
    Wake: TEvent;
    Ended: TEvent;
    Stopping: Boolean;
    ThreadStarted: Boolean;
  end;

var
  Matches: array[0..1] of TDeviceMatch;
  Description: TDriverDescription;
  MmioMatches: array[0..1] of TDeviceMatch;
  MmioDescription: TDriverDescription;

procedure Say(Card: PSoundCard; Text: PChar; Value: Int64; Tail: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag(DriverName);
  DebugWrite(@Card^.Node^.Location[0]);
  DebugWrite(': ');
  DebugWrite(Text);
  if Value >= 0 then
    DebugWriteDecimal(QWord(Value));
  DebugWriteLine(Tail);
  DebugEndMessage;
end;

{ --- Control messages ------------------------------------------------------------ }

{ virtsnd_ctl_msg_send: RequestBytes of Card^.Request out, the status
  (and ResponseBytes - 4 more) into Card^.Response, Info (InfoBytes) in
  after it; waited for. The caller holds ControlLock. }
function SendControlLocked(Card: PSoundCard; RequestBytes, ResponseBytes: LongWord; Info: PDmaBuffer;
  InfoBytes: LongWord): LongInt;
var
  Queue: PVirtqueue;
  Head: Word;
  Length: LongWord;
  Started: QWord;
  Code: LongWord;
begin
  Queue := @Card^.Queues[QueueControl];
  PLongWord(Card^.Response.Address)^ := StatusIoError;
  Queue^.Descriptors[0].Address := Card^.Request.DeviceAddress;
  Queue^.Descriptors[0].Length := RequestBytes;
  Queue^.Descriptors[0].Flags := VirtqueueDescriptorNext;
  Queue^.Descriptors[0].Next := 1;
  Queue^.Descriptors[1].Address := Card^.Response.DeviceAddress;
  Queue^.Descriptors[1].Length := ResponseBytes;
  Queue^.Descriptors[1].Flags := VirtqueueDescriptorWrite;
  Queue^.Descriptors[1].Next := 0;
  if Info <> nil then
  begin
    Queue^.Descriptors[1].Flags := VirtqueueDescriptorWrite or VirtqueueDescriptorNext;
    Queue^.Descriptors[1].Next := 2;
    Queue^.Descriptors[2].Address := Info^.DeviceAddress;
    Queue^.Descriptors[2].Length := InfoBytes;
    Queue^.Descriptors[2].Flags := VirtqueueDescriptorWrite;
    Queue^.Descriptors[2].Next := 0;
  end;
  OfferVirtqueueChain(Queue^, 0);
  NotifyVirtqueue(Queue^);
  Started := UptimeMilliseconds;
  while not TakeVirtqueueUsedChain(Queue^, Head, Length) do
  begin
    if UptimeMilliseconds - Started > MessageTimeoutMilliseconds then
    begin
      DebugBeginMessage;
      DebugWriteTag(DriverName);
      DebugWrite('control message (0x');
      DebugWriteHex(PLongWord(Card^.Request.Address)^, 8);
      DebugWriteLine(') timeout');
      DebugEndMessage;
      Exit(ErrorTimedOut);
    end;
    SleepMilliseconds(1);
  end;
  Code := PLongWord(Card^.Response.Address)^;
  case Code of
    StatusOk: Result := ErrorNone;
    StatusNotSupported: Result := ErrorUnsupported;
    StatusIoError: Result := ErrorIo;
  else
    Result := ErrorInvalidArgument;
  end;
end;

{ A request of RequestBytes the caller wrote at Card^.Request after
  taking ControlLock. }
function SendControl(Card: PSoundCard; RequestBytes: LongWord): LongInt;
begin
  Result := SendControlLocked(Card, RequestBytes, 4, nil, 0);
  ReleaseMutex(Card^.ControlLock);
end;

function BeginRequest(Card: PSoundCard; Code: LongWord): PByte;
begin
  AcquireMutex(Card^.ControlLock);
  Result := Card^.Request.Address;
  FillMemory(Result, 32, 0);
  PLongWord(Result)^ := Code;
end;

{ A PCM request (struct virtio_snd_pcm_hdr) for Stream. }
function SendPcmRequest(Stream: PPcmStream; Code: LongWord): LongInt;
var
  Request: PByte;
begin
  Request := BeginRequest(Stream^.Card, Code);
  PLongWord(Request + 4)^ := Stream^.Id;
  Result := SendControl(Stream^.Card, 8);
end;

{ virtsnd_ctl_query_info into a DMA buffer of Count * Size bytes. }
function QueryInfo(Card: PSoundCard; Code, StartId, Count, Size: LongWord; out Info: TDmaBuffer): LongInt;
var
  Request: PByte;
begin
  if not AllocateDmaBuffer(Card^.Virtio.Dma, Count * Size, DmaShared, Info) then
    Exit(ErrorOutOfMemory);
  FillMemory(Info.Address, Count * Size, 0);
  Request := BeginRequest(Card, Code);
  PLongWord(Request + 4)^ := StartId;
  PLongWord(Request + 8)^ := Count;
  PLongWord(Request + 12)^ := Size;
  Result := SendControlLocked(Card, 16, 4, @Info, Count * Size);
  ReleaseMutex(Card^.ControlLock);
  if Result <> ErrorNone then
  begin
    FreeDmaBuffer(Info);
    DebugBeginMessage;
    DebugWriteTag(DriverName);
    DebugWrite(@Card^.Node^.Location[0]);
    DebugWrite(': request 0x');
    DebugWriteHex(Code, 4);
    DebugWrite(' refused, status 0x');
    DebugWriteHex(PLongWord(Card^.Response.Address)^, 4);
    DebugWriteLine('');
    DebugEndMessage;
  end;
end;

{ --- Streams --------------------------------------------------------------------- }

{ virtsnd_pcm_build_hw's checks. }
function StreamIsValid(Card: PSoundCard; constref Stream: TPcmStream): Boolean;
var
  Index: Integer;
  Any: Boolean;
begin
  Result := False;
  if (Stream.ChannelsMinimum = 0) or (Stream.ChannelsMinimum > Stream.ChannelsMaximum) then
  begin
    Say(Card, 'invalid channel range on SID ', Stream.Id, '');
    Exit;
  end;
  Any := False;
  for Index := 0 to FormatCount - 1 do
    if (Stream.Formats and (QWord(1) shl Index)) <> 0 then
      Any := True;
  if not Any then
  begin
    Say(Card, 'no supported PCM sample formats found on SID ', Stream.Id, '');
    Exit;
  end;
  Any := False;
  for Index := 0 to High(RateValues) do
    if (Stream.Rates and (QWord(1) shl Index)) <> 0 then
      Any := True;
  if not Any then
  begin
    Say(Card, 'no supported PCM frame rates found on SID ', Stream.Id, '');
    Exit;
  end;
  if Stream.Direction > DirectionInput then
  begin
    Say(Card, 'unknown direction on SID ', Stream.Id, '');
    Exit;
  end;
  Result := True;
end;

function StreamFitsClass(constref Stream: TPcmStream): Boolean;
begin
  Result := ((Stream.Formats and (QWord(1) shl FormatS16)) <> 0) and
    ((Stream.Rates and (QWord(1) shl Rate48000)) <> 0) and (Stream.ChannelsMinimum <= 2) and
    (Stream.ChannelsMaximum >= 2);
end;

{ virtsnd_pcm_dev_set_params. }
function SetStreamParameters(Stream: PPcmStream): LongInt;
var
  Request: PByte;
  Features: LongWord;
begin
  Request := BeginRequest(Stream^.Card, RequestPcmSetParameters);
  PLongWord(Request + 4)^ := Stream^.Id;
  PLongWord(Request + 8)^ := RingBytes;
  PLongWord(Request + 12)^ := AudioPeriodBytes;
  Features := 0;
  if (Stream^.Features and (1 shl PcmFeatureMessagePolling)) <> 0 then
    Features := Features or (1 shl PcmFeatureMessagePolling);
  if (Stream^.Features and (1 shl PcmFeatureEventXruns)) <> 0 then
    Features := Features or (1 shl PcmFeatureEventXruns);
  PLongWord(Request + 16)^ := Features;
  Request[20] := 2;
  Request[21] := FormatS16;
  Request[22] := Rate48000;
  Result := SendControl(Stream^.Card, 24);
end;

{ virtsnd_pcm_prepare. }
function PrepareStream(Stream: PPcmStream): LongInt;
var
  Level: TPriorityLevel;
begin
  Level := AcquireSpinLock(Stream^.Card^.QueueLock);
  Stream^.Completed := 0;
  Stream^.Enabled := False;
  ReleaseSpinLock(Stream^.Card^.QueueLock, Level);
  Result := SendPcmRequest(Stream, RequestPcmPrepare);
  Stream^.Prepared := Result = ErrorNone;
end;

{ A period's message on the stream's queue (virtsnd_pcm_msg_send): the
  caller holds QueueLock. }
procedure OfferPeriodLocked(Stream: PPcmStream; Slot: LongWord);
var
  Queue: PVirtqueue;
  First: Word;
  Header: QWord;
begin
  Queue := Stream^.Queue;
  First := Word(Slot * DescriptorsPerPeriod);
  Header := Stream^.Headers.DeviceAddress + Slot * 16;
  PLongWord(Stream^.Headers.Address + Slot * 16)^ := Stream^.Id;
  FillMemory(Stream^.Headers.Address + Slot * 16 + 8, 8, 0);
  Queue^.Descriptors[First].Address := Header;
  Queue^.Descriptors[First].Length := 4;
  Queue^.Descriptors[First].Flags := VirtqueueDescriptorNext;
  Queue^.Descriptors[First].Next := First + 1;
  Queue^.Descriptors[First + 1].Address := Stream^.PeriodsDeviceAddress[Slot];
  Queue^.Descriptors[First + 1].Length := AudioPeriodBytes;
  if Stream^.Direction = DirectionOutput then
    Queue^.Descriptors[First + 1].Flags := VirtqueueDescriptorNext
  else
    Queue^.Descriptors[First + 1].Flags := VirtqueueDescriptorNext or VirtqueueDescriptorWrite;
  Queue^.Descriptors[First + 1].Next := First + 2;
  Queue^.Descriptors[First + 2].Address := Header + 8;
  Queue^.Descriptors[First + 2].Length := 8;
  Queue^.Descriptors[First + 2].Flags := VirtqueueDescriptorWrite;
  Queue^.Descriptors[First + 2].Next := 0;
  OfferVirtqueueChain(Queue^, First);
  Inc(Stream^.Outstanding);
end;

{ The messages the device gave back (virtsnd_pcm_notify_cb). True if a
  period of an enabled stream completed. }
function TakePeriods(Stream: PPcmStream): Boolean;
var
  Head: Word;
  Length: LongWord;
  Level: TPriorityLevel;
  Offered: Boolean;
begin
  Result := False;
  if Stream = nil then
    Exit;
  Offered := False;
  Level := AcquireSpinLock(Stream^.Card^.QueueLock);
  while TakeVirtqueueUsedChain(Stream^.Queue^, Head, Length) do
  begin
    if Stream^.Outstanding > 0 then
      Dec(Stream^.Outstanding);
    if not Stream^.Enabled then
      Continue;
    Inc(Stream^.Completed);
    Result := True;
    { Capture: the period again, for its next turn round the ring. }
    if Stream^.Direction = DirectionInput then
    begin
      OfferPeriodLocked(Stream, (Head div DescriptorsPerPeriod) mod AudioPeriodCount);
      Offered := True;
    end;
  end;
  ReleaseSpinLock(Stream^.Card^.QueueLock, Level);
  if Offered then
    NotifyVirtqueue(Stream^.Queue^);
end;

{ virtsnd_pcm_sync_stop: STOP, RELEASE, the messages waited back. }
procedure StopStream(Stream: PPcmStream);
var
  Level: TPriorityLevel;
  Started: QWord;
begin
  Level := AcquireSpinLock(Stream^.Card^.QueueLock);
  Stream^.Enabled := False;
  ReleaseSpinLock(Stream^.Card^.QueueLock, Level);
  SendPcmRequest(Stream, RequestPcmStop);
  SendPcmRequest(Stream, RequestPcmRelease);
  Stream^.Prepared := False;
  Started := UptimeMilliseconds;
  repeat
    TakePeriods(Stream);
    if Stream^.Outstanding = 0 then
      Break;
    if UptimeMilliseconds - Started > MessageTimeoutMilliseconds then
    begin
      Say(Stream^.Card, 'failed to flush I/O queue of SID ', Stream^.Id, '');
      Break;
    end;
    SleepMilliseconds(1);
  until False;
end;

{ --- The sound class's routines -------------------------------------------------- }

procedure StartPlaying(Context: Pointer);
var
  Card: PSoundCard;
begin
  Card := PSoundCard(Context);
  Card^.Playback^.Enabled := True;
  SendPcmRequest(Card^.Playback, RequestPcmStart);
end;

procedure StopPlaying(Context: Pointer);
var
  Card: PSoundCard;
begin
  Card := PSoundCard(Context);
  StopStream(Card^.Playback);
  PrepareStream(Card^.Playback);
end;

function PlayingPosition(Context: Pointer): LongWord;
begin
  Result := LongWord((PSoundCard(Context)^.Playback^.Completed mod AudioPeriodCount) * AudioPeriodBytes);
end;

{ The mixer wrote period Index: its message goes to the device. }
procedure PeriodWritten(Context: Pointer; Index: QWord);
var
  Card: PSoundCard;
  Level: TPriorityLevel;
begin
  Card := PSoundCard(Context);
  if not Card^.Playback^.Prepared then
    Exit;
  Level := AcquireSpinLock(Card^.QueueLock);
  OfferPeriodLocked(Card^.Playback, LongWord(Index mod AudioPeriodCount));
  ReleaseSpinLock(Card^.QueueLock, Level);
  NotifyVirtqueue(Card^.Playback^.Queue^);
end;

{ CTL_WRITE of the VOLUME control, Percent over its range. }
procedure SetVolume(Context: Pointer; Percent: LongWord);
var
  Card: PSoundCard;
  Control: ^TControl;
  Request: PByte;
  Value: Int64;
  Index: LongWord;
begin
  Card := PSoundCard(Context);
  if Card^.VolumeControl < 0 then
    Exit;
  Control := @Card^.Controls[Card^.VolumeControl];
  if Percent > 100 then
    Percent := 100;
  Value := Control^.Minimum + ((Control^.Maximum - Control^.Minimum) * Int64(Percent)) div 100;
  if Control^.Step > 1 then
    Value := Control^.Minimum + ((Value - Control^.Minimum) div Control^.Step) * Control^.Step;
  Request := BeginRequest(Card, RequestControlWrite);
  PLongWord(Request + 4)^ := LongWord(Card^.VolumeControl);
  FillMemory(Request + 8, ControlValueBytes, 0);
  Index := 0;
  while Index < Control^.Count do
  begin
    PLongWord(Request + 8)[Index] := LongWord(Value);
    Inc(Index);
  end;
  SendControl(Card, 8 + ControlValueBytes);
end;

procedure StartCapturing(Context: Pointer);
var
  Card: PSoundCard;
  Stream: PPcmStream;
  Level: TPriorityLevel;
  Slot: LongWord;
begin
  Card := PSoundCard(Context);
  Stream := Card^.Capture;
  if not Stream^.Prepared then
    PrepareStream(Stream);
  Level := AcquireSpinLock(Card^.QueueLock);
  Stream^.Completed := 0;
  { virtsnd_pcm_trigger: capture sends the whole buffer. }
  for Slot := 0 to AudioPeriodCount - 1 do
    OfferPeriodLocked(Stream, Slot);
  Stream^.Enabled := True;
  ReleaseSpinLock(Card^.QueueLock, Level);
  NotifyVirtqueue(Stream^.Queue^);
  SendPcmRequest(Stream, RequestPcmStart);
end;

procedure StopCapturing(Context: Pointer);
var
  Card: PSoundCard;
begin
  Card := PSoundCard(Context);
  StopStream(Card^.Capture);
  PrepareStream(Card^.Capture);
end;

function CapturingPosition(Context: Pointer): LongWord;
begin
  Result := LongWord((PSoundCard(Context)^.Capture^.Completed mod AudioPeriodCount) * AudioPeriodBytes);
end;

procedure SetGain(Context: Pointer; Percent: LongWord);
begin
end;

{ --- Events ---------------------------------------------------------------------- }

procedure OfferEvent(Card: PSoundCard; Index: Word);
var
  Queue: PVirtqueue;
begin
  Queue := @Card^.Queues[QueueEvent];
  Queue^.Descriptors[Index].Address := Card^.Events.DeviceAddress + LongWord(Index) * EventBytes;
  Queue^.Descriptors[Index].Length := EventBytes;
  Queue^.Descriptors[Index].Flags := VirtqueueDescriptorWrite;
  Queue^.Descriptors[Index].Next := 0;
  OfferVirtqueueChain(Queue^, Index);
end;

procedure UpdateRoute(Card: PSoundCard);
begin
  if (Card^.Output = nil) or (Card^.HeadphoneJack < 0) then
    Exit;
  if Card^.Jacks[Card^.HeadphoneJack].Connected then
    SetAudioOutputRoute(Card^.Output, AudioRouteHeadphones)
  else
    SetAudioOutputRoute(Card^.Output, AudioRouteMain);
end;

{ virtsnd_event_dispatch. }
procedure HandleEvent(Card: PSoundCard; Event: PByte);
var
  Code: LongWord;
  Data: LongWord;
begin
  Code := PLongWord(Event)^;
  Data := PLongWord(Event + 4)^;
  case Code of
    EventJackConnected, EventJackDisconnected:
      begin
        if Data >= Card^.JackCount then
          Exit;
        Card^.Jacks[Data].Connected := Code = EventJackConnected;
        if Card^.Jacks[Data].Connected then
          Say(Card, 'jack ', Data, ' connected')
        else
          Say(Card, 'jack ', Data, ' disconnected');
        UpdateRoute(Card);
      end;
    EventPcmPeriodElapsed: ;
    EventPcmXrun:
      if Data < Card^.StreamCount then
      begin
        Inc(Card^.Streams[Data].Xruns);
        Say(Card, 'xrun on SID ', Data, '');
      end;
    EventControlNotify:
      { struct virtio_snd_ctl_event: the control id in the data's low
        half. }
      Say(Card, 'control changed: #', Data and $FFFF, '');
  end;
end;

procedure HandleEvents(Card: PSoundCard);
var
  Head: Word;
  Length: LongWord;
  Offered: Boolean;
begin
  Offered := False;
  while TakeVirtqueueUsedChain(Card^.Queues[QueueEvent], Head, Length) do
  begin
    if Head >= Card^.EventCount then
      Continue;
    if Length >= EventBytes then
      HandleEvent(Card, Card^.Events.Address + LongWord(Head) * EventBytes);
    OfferEvent(Card, Head);
    Offered := True;
  end;
  if Offered then
    NotifyVirtqueue(Card^.Queues[QueueEvent]);
end;

procedure HandleQueuesLater(Context: Pointer);
var
  Card: PSoundCard;
begin
  Card := PSoundCard(Context);
  if TakePeriods(Card^.Playback) and (Card^.Output <> nil) then
    AudioPeriodsElapsed(Card^.Output);
  if TakePeriods(Card^.Capture) and (Card^.Input <> nil) then
    AudioInputPeriodsElapsed(Card^.Input);
  SignalEvent(Card^.Wake);
end;

procedure HandleSoundInterrupt(Frame: PTrapFrame; Context: Pointer);
begin
  QueueDeferredCall(PSoundCard(Context)^.Interrupt);
end;

procedure RunSoundCard(Context: Pointer);
const
  PollMilliseconds = 20;
var
  Card: PSoundCard;
begin
  Card := PSoundCard(Context);
  while not Card^.Stopping do
  begin
    ResetEvent(Card^.Wake);
    HandleEvents(Card);
    { Polled too: a device without interrupts, or one missed. }
    if not Card^.Virtio.UsesInterrupts then
      HandleQueuesLater(Card);
    WaitForEventWithOptions(Card^.Wake, PollMilliseconds, False);
  end;
  SignalEvent(Card^.Ended);
end;

{ --- Configuration ---------------------------------------------------------------- }

function ReadJacks(Card: PSoundCard): Boolean;
var
  Info: TDmaBuffer;
  Index: LongWord;
  Entry: PByte;
begin
  Result := True;
  Card^.HeadphoneJack := -1;
  Card^.JackCount := PLongWord(Card^.Virtio.DeviceConfiguration + ConfigurationJacks)^;
  if Card^.JackCount = 0 then
    Exit;
  if Card^.JackCount > MaximumJacks then
    Card^.JackCount := MaximumJacks;
  if QueryInfo(Card, RequestJackInfo, 0, Card^.JackCount, JackInfoBytes, Info) <> ErrorNone then
    Exit(False);
  for Index := 0 to Card^.JackCount - 1 do { unsigned-loop: the count is not 0 here (Exit above) }
  begin
    Entry := Info.Address + Index * JackInfoBytes;
    Card^.Jacks[Index].FunctionNode := PLongWord(Entry)^;
    Card^.Jacks[Index].Features := PLongWord(Entry + 4)^;
    Card^.Jacks[Index].DefaultConfiguration := PLongWord(Entry + 8)^;
    Card^.Jacks[Index].Capabilities := PLongWord(Entry + 12)^;
    Card^.Jacks[Index].Connected := Entry[16] <> 0;
    if (Card^.HeadphoneJack < 0) and (((Card^.Jacks[Index].DefaultConfiguration shr 20) and $F) = HeadphoneDevice) then
      Card^.HeadphoneJack := Integer(Index);
    DebugBeginMessage;
    DebugWriteTag(DriverName);
    DebugWrite('jack ');
    DebugWriteDecimal(Index);
    DebugWrite(': default configuration 0x');
    DebugWriteHex(Card^.Jacks[Index].DefaultConfiguration, 8);
    if Card^.Jacks[Index].Connected then
      DebugWriteLine(', connected')
    else
      DebugWriteLine(', not connected');
    DebugEndMessage;
  end;
  FreeDmaBuffer(Info);
end;

function ReadStreams(Card: PSoundCard): Boolean;
var
  Info: TDmaBuffer;
  Index: LongWord;
  Entry: PByte;
  Stream: PPcmStream;
begin
  Result := True;
  Card^.StreamCount := PLongWord(Card^.Virtio.DeviceConfiguration + ConfigurationStreams)^;
  if Card^.StreamCount = 0 then
    Exit;
  if Card^.StreamCount > MaximumStreams then
    Card^.StreamCount := MaximumStreams;
  if QueryInfo(Card, RequestPcmInfo, 0, Card^.StreamCount, PcmInfoBytes, Info) <> ErrorNone then
    Exit(False);
  for Index := 0 to Card^.StreamCount - 1 do { unsigned-loop: the count is not 0 here (Exit above) }
  begin
    Entry := Info.Address + Index * PcmInfoBytes;
    Stream := @Card^.Streams[Index];
    Stream^.Card := Card;
    Stream^.Id := Index;
    Stream^.FunctionNode := PLongWord(Entry)^;
    Stream^.Features := PLongWord(Entry + 4)^;
    Stream^.Formats := PQWord(Entry + 8)^;
    Stream^.Rates := PQWord(Entry + 16)^;
    Stream^.Direction := Entry[24];
    Stream^.ChannelsMinimum := Entry[25];
    Stream^.ChannelsMaximum := Entry[26];
    if not StreamIsValid(Card, Stream^) then
    begin
      FreeDmaBuffer(Info);
      Exit(False);
    end;
    if Stream^.Direction = DirectionOutput then
      Stream^.Queue := @Card^.Queues[QueueTransmit]
    else
      Stream^.Queue := @Card^.Queues[QueueReceive];
    DebugBeginMessage;
    DebugWriteTag(DriverName);
    DebugWrite('SID ');
    DebugWriteDecimal(Index);
    if Stream^.Direction = DirectionOutput then
      DebugWrite(': output, formats 0x')
    else
      DebugWrite(': input, formats 0x');
    DebugWriteHex(Stream^.Formats, 8);
    DebugWrite(', rates 0x');
    DebugWriteHex(Stream^.Rates, 4);
    DebugWrite(', channels ');
    DebugWriteDecimal(Stream^.ChannelsMinimum);
    DebugWrite('-');
    DebugWriteDecimal(Stream^.ChannelsMaximum);
    if StreamFitsClass(Stream^) and (((Stream^.Direction = DirectionOutput) and (Card^.Playback = nil)) or
      ((Stream^.Direction = DirectionInput) and (Card^.Capture = nil))) then
    begin
      if Stream^.Direction = DirectionOutput then
        Card^.Playback := Stream
      else
        Card^.Capture := Stream;
      DebugWriteLine(' (used: 16-bit stereo, 48 kHz)');
    end
    else
      DebugWriteLine('');
    DebugEndMessage;
  end;
  FreeDmaBuffer(Info);
end;

function ReadChannelMaps(Card: PSoundCard): Boolean;
var
  Info: TDmaBuffer;
  Index: LongWord;
  Entry: PByte;
  Position: LongWord;
  Name: array[0..15] of Char;
  Text: array[0..95] of Char;
begin
  Result := True;
  Card^.ChannelMapCount := PLongWord(Card^.Virtio.DeviceConfiguration + ConfigurationChannelMaps)^;
  if Card^.ChannelMapCount = 0 then
    Exit;
  if Card^.ChannelMapCount > MaximumStreams then
    Card^.ChannelMapCount := MaximumStreams;
  if QueryInfo(Card, RequestChannelMapInfo, 0, Card^.ChannelMapCount, ChannelMapInfoBytes, Info) <> ErrorNone then
    Exit(False);
  for Index := 0 to Card^.ChannelMapCount - 1 do { unsigned-loop: the count is not 0 here (Exit above) }
  begin
    Entry := Info.Address + Index * ChannelMapInfoBytes;
    { "direction channels: positions" as the node's chmapN. }
    Text[0] := #0;
    if Entry[4] = DirectionOutput then
      AppendText(@Text[0], SizeOf(Text), 'output ')
    else
      AppendText(@Text[0], SizeOf(Text), 'input ');
    AppendDecimalText(@Text[0], SizeOf(Text), Entry[5]);
    AppendText(@Text[0], SizeOf(Text), ':');
    Position := 0;
    while (Position < Entry[5]) and (Position < MaximumChannelMapPositions) do
    begin
      AppendText(@Text[0], SizeOf(Text), ' ');
      AppendDecimalText(@Text[0], SizeOf(Text), Entry[6 + Position]);
      Inc(Position);
    end;
    Name[0] := #0;
    AppendText(@Name[0], SizeOf(Name), 'chmap');
    AppendDecimalText(@Name[0], SizeOf(Name), Index);
    SetNodeTextProperty(Card^.Node, @Name[0], @Text[0]);
  end;
  FreeDmaBuffer(Info);
end;

{ virtsnd_kctl_info_validate. }
function ControlIsValid(Card: PSoundCard; Id: LongWord; constref Control: TControl): Boolean;
begin
  Result := False;
  if Control.ControlType > ControlTypeIec958 then
  begin
    Say(Card, 'control #', Id, ': unknown type');
    Exit;
  end;
  if (Control.Count > ControlCounts[Control.ControlType]) or
     ((Control.ControlType = ControlTypeIec958) and (Control.Count <> 1)) then
  begin
    Say(Card, 'control #', Id, ': invalid count');
    Exit;
  end;
  if (Control.ControlType = ControlTypeEnumerated) and (Control.Items = 0) then
  begin
    Say(Card, 'control #', Id, ': no items for enumerated control');
    Exit;
  end;
  Result := True;
end;

function ReadControls(Card: PSoundCard): Boolean;
var
  Info: TDmaBuffer;
  Items: TDmaBuffer;
  Index: LongWord;
  Entry: PByte;
  Control: ^TControl;
begin
  Result := True;
  Card^.VolumeControl := -1;
  if not Card^.HasControls then
    Exit;
  Card^.ControlCount := PLongWord(Card^.Virtio.DeviceConfiguration + ConfigurationControls)^;
  if Card^.ControlCount = 0 then
    Exit;
  if Card^.ControlCount > MaximumControls then
    Card^.ControlCount := MaximumControls;
  if QueryInfo(Card, RequestControlInfo, 0, Card^.ControlCount, ControlInfoBytes, Info) <> ErrorNone then
    Exit(False);
  for Index := 0 to Card^.ControlCount - 1 do { unsigned-loop: the count is not 0 here (Exit above) }
  begin
    Entry := Info.Address + Index * ControlInfoBytes;
    Control := @Card^.Controls[Index];
    Control^.Role := PLongWord(Entry + 4)^;
    Control^.ControlType := PLongWord(Entry + 8)^;
    Control^.Access := PLongWord(Entry + 12)^;
    Control^.Count := PLongWord(Entry + 16)^;
    Control^.Index := PLongWord(Entry + 20)^;
    CopyMemory(@Control^.Name[0], Entry + 24, 44);
    Control^.Name[44] := #0;
    case Control^.ControlType of
      ControlTypeInteger:
        begin
          Control^.Minimum := LongInt(PLongWord(Entry + 72)^);
          Control^.Maximum := LongInt(PLongWord(Entry + 76)^);
          Control^.Step := LongInt(PLongWord(Entry + 80)^);
        end;
      ControlTypeInteger64:
        begin
          Control^.Minimum := Int64(PQWord(Entry + 72)^);
          Control^.Maximum := Int64(PQWord(Entry + 80)^);
          Control^.Step := Int64(PQWord(Entry + 88)^);
        end;
      ControlTypeEnumerated:
        Control^.Items := PLongWord(Entry + 72)^;
    end;
    if not ControlIsValid(Card, Index, Control^) then
    begin
      FreeDmaBuffer(Info);
      Exit(False);
    end;
    { virtsnd_kctl_get_enum_items. }
    if Control^.ControlType = ControlTypeEnumerated then
    begin
      if QueryInfo(Card, RequestControlEnumItems, Index, Control^.Items, EnumItemBytes, Items) = ErrorNone then
        FreeDmaBuffer(Items);
    end;
    if (Card^.VolumeControl < 0) and (Control^.Role = ControlRoleVolume) and
       (Control^.ControlType = ControlTypeInteger) and ((Control^.Access and (1 shl ControlAccessWrite)) <> 0) and
       (Control^.Maximum > Control^.Minimum) then
      Card^.VolumeControl := Integer(Index);
    DebugBeginMessage;
    DebugWriteTag(DriverName);
    DebugWrite('control #');
    DebugWriteDecimal(Index);
    DebugWrite(': ');
    DebugWrite(@Control^.Name[0]);
    case Control^.Role of
      ControlRoleVolume: DebugWriteLine(' (volume)');
      ControlRoleMute: DebugWriteLine(' (mute)');
    else
      DebugWriteLine('');
    end;
    DebugEndMessage;
  end;
  FreeDmaBuffer(Info);
end;

{ --- Start and stop ---------------------------------------------------------------- }

function SetUpStream(Card: PSoundCard; Stream: PPcmStream): Boolean;
begin
  Result := False;
  if Stream^.Queue^.Size < AudioPeriodCount * DescriptorsPerPeriod then
  begin
    Say(Card, 'the I/O queue is too small for the ring: ', Stream^.Queue^.Size, ' descriptors');
    Exit;
  end;
  if not AllocateDmaBuffer(Card^.Virtio.Dma, AudioPeriodCount * 16, DmaShared, Stream^.Headers) then
    Exit;
  if (SetStreamParameters(Stream) <> ErrorNone) or (PrepareStream(Stream) <> ErrorNone) then
  begin
    Say(Card, 'SET_PARAMS or PREPARE refused on SID ', Stream^.Id, '');
    FreeDmaBuffer(Stream^.Headers);
    Exit;
  end;
  Result := True;
end;

procedure RegisterClassDevices(Card: PSoundCard);
var
  Routines: TAudioDriverRoutines;
  InputRoutines: TAudioInputRoutines;
  Index: Integer;
begin
  if (Card^.Playback <> nil) and SetUpStream(Card, Card^.Playback) then
  begin
    FillMemory(@Routines, SizeOf(Routines), 0);
    Routines.Start := @StartPlaying;
    Routines.Stop := @StopPlaying;
    Routines.Position := @PlayingPosition;
    if Card^.VolumeControl >= 0 then
      Routines.SetVolume := @SetVolume;
    Routines.Kind := 0;
    Routines.PeriodWritten := @PeriodWritten;
    Card^.Output := RegisterAudioOutput(Routines, Card, @Card^.Virtio.Dma);
    if Card^.Output <> nil then
    begin
      for Index := 0 to AudioPeriodCount - 1 do
        Card^.Playback^.PeriodsDeviceAddress[Index] := Card^.Output^.PeriodsDeviceAddress[Index];
      UpdateRoute(Card);
    end
    else
      FreeDmaBuffer(Card^.Playback^.Headers);
  end;
  if (Card^.Capture <> nil) and SetUpStream(Card, Card^.Capture) then
  begin
    InputRoutines.Start := @StartCapturing;
    InputRoutines.Stop := @StopCapturing;
    InputRoutines.Position := @CapturingPosition;
    InputRoutines.SetGain := @SetGain;
    Card^.Input := RegisterAudioInput(InputRoutines, Card, AudioInputRankCodec, @Card^.Virtio.Dma);
    if Card^.Input <> nil then
    begin
      for Index := 0 to AudioPeriodCount - 1 do
        Card^.Capture^.PeriodsDeviceAddress[Index] := Card^.Input^.PeriodsDeviceAddress[Index];
    end
    else
      FreeDmaBuffer(Card^.Capture^.Headers);
  end;
end;

procedure FreeCard(Card: PSoundCard);
var
  Index: Integer;
begin
  for Index := 0 to MaximumStreams - 1 do
    FreeDmaBuffer(Card^.Streams[Index].Headers);
  FreeDmaBuffer(Card^.Request);
  FreeDmaBuffer(Card^.Response);
  FreeDmaBuffer(Card^.Events);
  for Index := 0 to QueueCount - 1 do
    FreeVirtqueue(Card^.Queues[Index]);
  CloseVirtioDevice(Card^.Virtio);
  FreeKernelMemory(Card);
end;

function StartSoundCard(Node: PDeviceNode): TDeviceStartStatus;
var
  Card: PSoundCard;
  Accepted: QWord;
  Index: Integer;
begin
  Result := DeviceStartFailed;
  Card := AllocateZeroedKernelMemory(SizeOf(TSoundCard));
  if Card = nil then
    Exit;
  Card^.Node := Node;
  Card^.VolumeControl := -1;
  Card^.HeadphoneJack := -1;
  if not OpenVirtioNodeDevice(Node, Card^.Virtio) then
  begin
    FreeKernelMemory(Card);
    Exit;
  end;
  { virtsnd_validate. }
  if VirtioDeviceIsLegacy(Card^.Virtio) then
  begin
    Say(Card, 'device does not comply with spec version 1.x', -1, '');
    CloseVirtioDevice(Card^.Virtio);
    FreeKernelMemory(Card);
    Exit(DeviceStartDeclined);
  end;
  if not NegotiateVirtioFeatures(Card^.Virtio, QWord(1) shl FeatureControls, Accepted) then
  begin
    FailVirtioDevice(Card^.Virtio);
    CloseVirtioDevice(Card^.Virtio);
    FreeKernelMemory(Card);
    Exit;
  end;
  Card^.HasControls := (Accepted and (QWord(1) shl FeatureControls)) <> 0;
  for Index := 0 to QueueCount - 1 do
  begin
    if not SetUpVirtqueue(Card^.Virtio, Word(Index), Card^.Queues[Index]) then
    begin
      Say(Card, 'failed to initialize virtqueues', -1, '');
      FailVirtioDevice(Card^.Virtio);
      FreeCard(Card);
      Exit;
    end;
    Card^.QueuePointers[Index] := @Card^.Queues[Index];
  end;
  Card^.EventCount := Card^.Queues[QueueEvent].Size;
  if Card^.EventCount > MaximumEvents then
    Card^.EventCount := MaximumEvents;
  if not AllocateDmaBuffer(Card^.Virtio.Dma, 4096, DmaShared, Card^.Request) or
     not AllocateDmaBuffer(Card^.Virtio.Dma, 4096, DmaShared, Card^.Response) or
     not AllocateDmaBuffer(Card^.Virtio.Dma, LongWord(Card^.EventCount) * EventBytes, DmaShared, Card^.Events) then
  begin
    FailVirtioDevice(Card^.Virtio);
    FreeCard(Card);
    Exit;
  end;
  InitializeMutex(Card^.ControlLock);
  InitializeSpinLock(Card^.QueueLock);
  InitializeEvent(Card^.Wake, EventKindNotification, False);
  InitializeEvent(Card^.Ended, EventKindNotification, False);
  InitializeDeferredCall(Card^.Interrupt, @HandleQueuesLater, Card);
  for Index := 0 to Card^.EventCount - 1 do
    OfferEvent(Card, Word(Index));
  ConnectVirtioQueuesInterrupt(Card^.Virtio, @Card^.QueuePointers[0], QueueCount, False, @HandleSoundInterrupt,
    Card);
  { virtio_device_ready, then virtsnd_build_devs. }
  StartVirtioDevice(Card^.Virtio);
  if not ReadJacks(Card) or not ReadStreams(Card) or not ReadChannelMaps(Card) or not ReadControls(Card) then
  begin
    StopVirtioDevice(Card^.Virtio, @HandleSoundInterrupt, Card);
    CancelDeferredCall(Card^.Interrupt);
    FreeCard(Card);
    Exit;
  end;
  SetNodeIntegerProperty(Node, 'virtio-snd.jacks', Card^.JackCount);
  SetNodeIntegerProperty(Node, 'virtio-snd.streams', Card^.StreamCount);
  SetNodeIntegerProperty(Node, 'virtio-snd.chmaps', Card^.ChannelMapCount);
  SetNodeIntegerProperty(Node, 'virtio-snd.controls', Card^.ControlCount);
  Node^.DriverContext := Card;
  RegisterClassDevices(Card);
  { virtsnd_enable_event_vq. }
  NotifyVirtqueue(Card^.Queues[QueueEvent]);
  if CreateSystemThread(@RunSoundCard, Card, ThreadPriority, 'VirtioSound', False) = nil then
    Say(Card, 'no thread: events are not handled', -1, '')
  else
    Card^.ThreadStarted := True;
  DebugBeginMessage;
  DebugWriteTag(DriverName);
  DebugWrite(@Node^.Location[0]);
  DebugWrite(': ');
  DebugWriteDecimal(Card^.StreamCount);
  DebugWrite(' streams, ');
  DebugWriteDecimal(Card^.JackCount);
  DebugWrite(' jacks, ');
  DebugWriteDecimal(Card^.ChannelMapCount);
  DebugWrite(' channel maps, ');
  DebugWriteDecimal(Card^.ControlCount);
  DebugWrite(' controls');
  if Card^.Output <> nil then
    DebugWrite(', playback');
  if Card^.Input <> nil then
    DebugWrite(', capture');
  if Card^.Virtio.UsesInterrupts then
    DebugWriteLine(', interrupts')
  else
    DebugWriteLine(', polled');
  DebugEndMessage;
  Result := DeviceStartOk;
end;

{ virtsnd_remove: the streams stopped, the class devices gone, the
  device reset. }
function StopSoundCard(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Card: PSoundCard;
begin
  Card := PSoundCard(Node^.DriverContext);
  if Card = nil then
    Exit(True);
  if Card^.Output <> nil then
    UnregisterAudioOutput(Card^.Output);
  Card^.Output := nil;
  if Card^.Input <> nil then
  begin
    DetachAudioInput(Card^.Input);
  end;
  Card^.Input := nil;
  if (Card^.Playback <> nil) and Card^.Playback^.Prepared then
    StopStream(Card^.Playback);
  if (Card^.Capture <> nil) and Card^.Capture^.Prepared then
    StopStream(Card^.Capture);
  Card^.Stopping := True;
  SignalEvent(Card^.Wake);
  if Card^.ThreadStarted and (WaitForEventWithOptions(Card^.Ended, EndMilliseconds, False) <> WaitSignaled) then
    Exit(False);
  StopVirtioDevice(Card^.Virtio, @HandleSoundInterrupt, Card);
  CancelDeferredCall(Card^.Interrupt);
  Result := True;
end;

procedure RemoveSoundCard(Node: PDeviceNode);
var
  Card: PSoundCard;
begin
  Card := PSoundCard(Node^.DriverContext);
  if Card = nil then
    Exit;
  Node^.DriverContext := nil;
  FreeCard(Card);
end;

procedure RegisterVirtioSoundDriver;
begin
  Matches[0] := PciDeviceMatch(VirtioVendorId, ModernSoundDeviceId, nil);
  Matches[1] := EndOfMatches;
  RegisterPciDriver(Description, DriverName, @Matches[0], DeviceServiceIoSystem, @StartSoundCard);
  Description.StopDevice := @StopSoundCard;
  Description.RemoveDevice := @RemoveSoundCard;
  MmioMatches[0] := SubFunctionNameMatch(DeviceBusSubFunction, 'virtio-mmio.sound', 0, nil);
  MmioMatches[1] := EndOfMatches;
  RegisterBusDriver(MmioDescription, DeviceBusSubFunction, 'virtio-snd-mmio', @MmioMatches[0],
    DeviceServiceIoSystem, @StartSoundCard);
  MmioDescription.StopDevice := @StopSoundCard;
  MmioDescription.RemoveDevice := @RemoveSoundCard;
end;

end.
