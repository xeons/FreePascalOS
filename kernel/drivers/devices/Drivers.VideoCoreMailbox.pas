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
  The Raspberry Pi's VideoCore mailbox: the property channel to the GPU
  firmware (board model, revision, serial number and Ethernet address,
  clock rates, temperature, power domains).

  The mailbox is the ACPI device BCM2849 (RPIQ, at FE00B880h on the Pi
  4), or the device tree's "brcm,bcm2835-mbox" (at 10_7C01_3880 on the
  Pi 5). Mailbox 0 carries the firmware's answers to the processors, mailbox
  1 the processors' requests:

    00h  mailbox 0 read      18h  mailbox 0 status (bit 30: empty)
    20h  mailbox 1 write     38h  mailbox 1 status (bit 31: full)

  A request is the bus address of a message (16-byte aligned) with the
  channel in its low four bits (8: properties from the processors). The
  message: its length in bytes, a code (0 for a request; 80000000h when
  the firmware answered), then tags (an id, the size of its value
  buffer, a code that the answer sets to 80000000h + the answer's length,
  the value) and a zero end tag.

  The message lives in one page below 1 GiB, mapped uncached: the
  firmware reads and writes RAM without looking at the processors'
  caches. Its bus address is what the device's _DMA says (the GPU sees
  RAM at C0000000h on the Pi 4); without _DMA that alias is used. After
  a native boot (the Pi 5) the tree gives the mailbox no dma-ranges and
  the firmware takes physical addresses as they are (as Linux's
  raspberrypi firmware driver gives them), so the page's bus address is
  its physical address.
  Requests are polled, one at a time.
}
unit Drivers.VideoCoreMailbox;

{$mode objfpc}
{$pointermath on}

interface

const
  { Tags. }
  FirmwareTagFirmwareRevision = $00000001;
  FirmwareTagBoardModel = $00010001;
  FirmwareTagBoardRevision = $00010002;
  FirmwareTagBoardMacAddress = $00010003;
  FirmwareTagBoardSerial = $00010004;
  FirmwareTagArmMemory = $00010005;
  FirmwareTagSetPowerState = $00028001;
  FirmwareTagClockRate = $00030002;
  FirmwareTagMaximumClockRate = $00030004;
  FirmwareTagMinimumClockRate = $00030007;
  FirmwareTagSetClockRate = $00038002;
  { A clock's state (bit 0: on), and setting it (clk-raspberrypi's
    prepare and unprepare). }
  FirmwareTagClockState = $00030001;
  FirmwareTagSetClockState = $00038001;
  FirmwareClockStateEnabled = $00000001;
  { The kernel's display driver has taken the display over (vc4_drv's
    bind): the firmware lets go of the HVS and the HDMI ports. }
  FirmwareTagNotifyDisplayDone = $00030066;
  { Under-voltage, frequency capping and throttling, now and since
    start (bits 0-3 and 16-19). }
  FirmwareTagThrottledState = $00030046;
  FirmwareTagTemperature = $00030006;
  FirmwareTagMaximumTemperature = $0003000A;
  FirmwareTagNotifyXhciReset = $00030058;

  { Clock ids. }
  FirmwareClockEmmc = 1;
  FirmwareClockUart = 2;
  FirmwareClockArm = 3;
  FirmwareClockCore = 4;
  FirmwareClockV3d = 5;
  FirmwareClockPixel = 9;
  FirmwareClockEmmc2 = 12;
  { The HDMI state machine clock (M2MC) and the pixel valves' clock: the
    Pi 4/5 trees' "hdmi" and "bvb" clocks of their HDMI nodes. }
  FirmwareClockHdmiStateMachine = 13;
  FirmwareClockPixelBvb = 14;
  { The display (HVS) clock of the BCM2712. }
  FirmwareClockDisplay = 16;

  { Power domain ids. }
  FirmwarePowerSdCard = 0;
  FirmwarePowerUsb = 3;

  { The most 32-bit words a tag's value may take here. }
  MaximumTagWords = 64;

{ The drivers of the device tree's mailbox node (bcm2835-mbox: its
  start fails if the firmware does not answer) and of the ACPI
  namespace's (BCM2849, the Pi 4's), binding as the nodes are made,
  before the I/O system starts (Io.BuiltinDrivers). }
procedure RegisterVideoCoreMailboxDriver;
{ True if a mailbox driver took the mailbox (only on a Raspberry Pi);
  the first call asks an ACPI one's firmware for its revision. }
function InitializeVideoCoreMailbox: Boolean;
function VideoCoreMailboxIsAvailable: Boolean;
{ The physical address of the mailbox's registers (0 without one): the
  other peripherals are found from it (the Pi's PM watchdog). }
function VideoCoreMailboxPhysicalAddress: QWord;

{ Sends one tag: Words holds RequestWords words of request and room for
  ValueWords words of answer (at most MaximumTagWords). True if the
  firmware answered it; AnswerBytes is how long the answer is. }
function QueryFirmwareTag(Tag: LongWord; Words: PLongWord; RequestWords, ValueWords: LongWord;
  out AnswerBytes: LongWord): Boolean;

{ Convenience queries; each False if there is no mailbox or no answer. }
function QueryFirmwareWord(Tag: LongWord; out Value: LongWord): Boolean;
function QueryClockRate(ClockId: LongWord; out Hertz: LongWord): Boolean;
function QueryMaximumClockRate(ClockId: LongWord; out Hertz: LongWord): Boolean;
function QueryMinimumClockRate(ClockId: LongWord; out Hertz: LongWord): Boolean;
{ Asks the firmware to run clock ClockId at Hertz (it picks the nearest
  rate it can, and the voltage for it); Actual is the rate it set. }
function SetClockRate(ClockId: LongWord; Hertz: LongWord; out Actual: LongWord): Boolean;
{ A clock on or off (SET_CLOCK_STATE), and whether it is on. }
function SetClockState(ClockId: LongWord; TurnOn: Boolean): Boolean;
function QueryClockIsOn(ClockId: LongWord; out IsOn: Boolean): Boolean;
{ clk-raspberrypi's prepare: the clock on, and for a clock Linux marks
  "maximize" (the V3D's) its rate set to the firmware's maximum. }
function PrepareFirmwareClock(ClockId: LongWord; Maximize: Boolean): Boolean;
{ clk-raspberrypi's unprepare: the rate set to the firmware's minimum
  (the state alone does not stop it on current firmware), then off. }
procedure UnprepareFirmwareClock(ClockId: LongWord);
{ The display driver has the display (RPI_FIRMWARE_NOTIFY_DISPLAY_DONE). }
function NotifyFirmwareDisplayDone: Boolean;
{ Thousandths of a degree Celsius. }
function QueryTemperature(out MilliCelsius: LongWord): Boolean;
function QueryBoardSerial(out Serial: QWord): Boolean;
function QueryBoardMacAddress(Address: PByte): Boolean;
function QueryArmMemory(out Base, Size: LongWord): Boolean;
{ Switches power domain DeviceId on or off and waits for it. }
function SetFirmwarePowerState(DeviceId: LongWord; TurnOn: Boolean): Boolean;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Runtime.Atomic,
  Kernel.Mutex,
  Kernel.Clock,
  Kernel.Arch.Cpu,
  Io.Dma,
  Io.PlatformDevices,
  Io.DeviceMatching,
  Io.DeviceTreeMatching,
  Io.DeviceNodes,
  Io.DeviceTreeDrivers,
  Io.AcpiPlatformDrivers,
  Debug.Output;

const
  MailboxRead = $00;
  MailboxReadStatus = $18;
  MailboxWrite = $20;
  MailboxWriteStatus = $38;
  MailboxRegisterSpan = $40;
  StatusFull = LongWord($80000000);
  StatusEmpty = LongWord($40000000);

  PropertyChannel = 8;
  CodeRequest = 0;
  CodeSuccess = LongWord($80000000);
  TagAnswered = LongWord($80000000);

  TimeoutMilliseconds = 1000;
  { Message pages: one is used at a time; one the firmware did not answer
    in time is set aside until its late answer comes, so a late answer
    never lands in the next question. }
  MessagePageCount = 2;
  { Old answers drained before a question, at most (a mailbox that
    never reads empty must not hold the processor). }
  MaximumDrainedAnswers = 64;

  { How the GPU sees the low gigabyte of RAM on the BCM2711 (the alias
    that bypasses its L2 cache). }
  DefaultBusOffset = QWord($C0000000);
  DefaultWindowLength = QWord($40000000);

var
  Registers: PByte;
  RegistersPhysical: QWord;
  MessagePages: array[0..MessagePageCount - 1] of TDmaBuffer;
  { The page asked with now, and the pages set aside. }
  Message: TDmaBuffer;
  CurrentPage: Integer;
  SetAside: array[0..MessagePageCount - 1] of Boolean;
  { The mailbox's DMA: never coherent, through the GPU's window. }
  MailboxDma: TDmaAttributes;
  Lock: TMutex;
  Available: Boolean;
  FoundInDeviceTree: Boolean;

function ReadRegister(Offset: LongWord): LongWord;
begin
  Result := PLongWord(Registers + Offset)^;
  FullMemoryBarrier;
end;

procedure WriteRegister(Offset: LongWord; Value: LongWord);
begin
  FullMemoryBarrier;
  PLongWord(Registers + Offset)^ := Value;
end;

function WaitWhileSet(Offset: LongWord; Bit: LongWord): Boolean;
var
  Deadline: QWord;
begin
  Deadline := ClockTickCount + MillisecondsToTicks(TimeoutMilliseconds);
  while (ReadRegister(Offset) and Bit) <> 0 do
  begin
    if ClockTickCount > Deadline then
      Exit(False);
    CpuRelax;
  end;
  Result := True;
end;

function RequestWordOf(Page: Integer): LongWord;
begin
  Result := LongWord(MessagePages[Page].DeviceAddress and not QWord($F)) or PropertyChannel;
end;

{ A late answer for a page set aside gives the page back. }
procedure NoteLateAnswer(Answer: LongWord);
var
  Page: Integer;
begin
  for Page := 0 to MessagePageCount - 1 do
    if SetAside[Page] and (Answer = RequestWordOf(Page)) then
      SetAside[Page] := False;
end;

{ Old answers nobody waited for are taken (bounded). }
procedure DrainAnswers;
var
  Drained: Integer;
begin
  Drained := 0;
  while ((ReadRegister(MailboxReadStatus) and StatusEmpty) = 0) and (Drained < MaximumDrainedAnswers) do
  begin
    NoteLateAnswer(ReadRegister(MailboxRead));
    Inc(Drained);
  end;
end;

{ A page not set aside for the next question; False if every page waits
  for a late answer. }
function ChooseMessagePage: Boolean;
var
  Page: Integer;
begin
  for Page := 0 to MessagePageCount - 1 do
    if not SetAside[Page] then
    begin
      CurrentPage := Page;
      Message := MessagePages[Page];
      Exit(True);
    end;
  Result := False;
end;

{ Sends the message (written to the current page) and waits for the
  firmware's answer to it. A question not answered in time sets its
  page aside: the firmware may still write it. }
function Exchange: Boolean;
var
  Request: LongWord;
  Answer: LongWord;
begin
  Result := False;
  Request := RequestWordOf(CurrentPage);
  if not WaitWhileSet(MailboxWriteStatus, StatusFull) then
    Exit;
  WriteRegister(MailboxWrite, Request);
  repeat
    if not WaitWhileSet(MailboxReadStatus, StatusEmpty) then
    begin
      SetAside[CurrentPage] := True;
      Exit;
    end;
    Answer := ReadRegister(MailboxRead);
    if Answer <> Request then
      NoteLateAnswer(Answer);
  until Answer = Request;
  Result := PLongWord(Message.Address)[1] = CodeSuccess;
end;

function QueryFirmwareTag(Tag: LongWord; Words: PLongWord; RequestWords, ValueWords: LongWord;
  out AnswerBytes: LongWord): Boolean;
var
  Body: PLongWord;
  Index: LongWord;
  TagCode: LongWord;
begin
  Result := False;
  AnswerBytes := 0;
  if not Available or (ValueWords > MaximumTagWords) or (RequestWords > ValueWords) then
    Exit;
  AcquireMutex(Lock);
  DrainAnswers;
  if not ChooseMessagePage then
  begin
    ReleaseMutex(Lock);
    Exit;
  end;
  Body := PLongWord(Message.Address);
  Body[0] := (5 + ValueWords + 1) * 4;
  Body[1] := CodeRequest;
  Body[2] := Tag;
  Body[3] := ValueWords * 4;
  Body[4] := RequestWords * 4;
  for Index := 1 to ValueWords do
    if Index <= RequestWords then
      Body[4 + Index] := Words[Index - 1]
    else
      Body[4 + Index] := 0;
  Body[5 + ValueWords] := 0;
  { The page is uncached, so this only orders the writes before the
    doorbell (and keeps a cached mapping correct too). }
  PrepareDmaToDevice(MailboxDma, Message.Address, Body[0]);
  if Exchange then
  begin
    FinishDmaFromDevice(MailboxDma, Message.Address, Body[0]);
    TagCode := Body[4];
    if (TagCode and TagAnswered) <> 0 then
    begin
      AnswerBytes := TagCode and not TagAnswered;
      for Index := 1 to ValueWords do
        Words[Index - 1] := Body[4 + Index];
      Result := True;
    end;
  end;
  ReleaseMutex(Lock);
end;

function QueryFirmwareWord(Tag: LongWord; out Value: LongWord): Boolean;
var
  Words: array[0..1] of LongWord;
  AnswerBytes: LongWord;
begin
  Words[0] := 0;
  Words[1] := 0;
  Result := QueryFirmwareTag(Tag, @Words[0], 0, 2, AnswerBytes) and (AnswerBytes >= 4);
  Value := Words[0];
end;

{ A tag whose request is an id and whose answer is the id and a value. }
function QueryIdAndValue(Tag: LongWord; Id: LongWord; out Value: LongWord): Boolean;
var
  Words: array[0..1] of LongWord;
  AnswerBytes: LongWord;
begin
  Words[0] := Id;
  Words[1] := 0;
  Result := QueryFirmwareTag(Tag, @Words[0], 1, 2, AnswerBytes) and (AnswerBytes >= 8) and (Words[0] = Id);
  Value := Words[1];
end;

function QueryClockRate(ClockId: LongWord; out Hertz: LongWord): Boolean;
begin
  Result := QueryIdAndValue(FirmwareTagClockRate, ClockId, Hertz) and (Hertz <> 0);
end;

function QueryMaximumClockRate(ClockId: LongWord; out Hertz: LongWord): Boolean;
begin
  Result := QueryIdAndValue(FirmwareTagMaximumClockRate, ClockId, Hertz) and (Hertz <> 0);
end;

function QueryMinimumClockRate(ClockId: LongWord; out Hertz: LongWord): Boolean;
begin
  Result := QueryIdAndValue(FirmwareTagMinimumClockRate, ClockId, Hertz) and (Hertz <> 0);
end;

function SetClockRate(ClockId: LongWord; Hertz: LongWord; out Actual: LongWord): Boolean;
var
  Words: array[0..2] of LongWord;
  AnswerBytes: LongWord;
begin
  Words[0] := ClockId;
  Words[1] := Hertz;
  { 0: let the firmware set the turbo state (and voltage) to go with it. }
  Words[2] := 0;
  Result := QueryFirmwareTag(FirmwareTagSetClockRate, @Words[0], 3, 3, AnswerBytes) and (AnswerBytes >= 8) and
    (Words[0] = ClockId) and (Words[1] <> 0);
  Actual := Words[1];
end;

function SetClockState(ClockId: LongWord; TurnOn: Boolean): Boolean;
var
  Words: array[0..2] of LongWord;
  AnswerBytes: LongWord;
begin
  Words[0] := ClockId;
  Words[1] := 0;
  if TurnOn then
    Words[1] := FirmwareClockStateEnabled;
  Words[2] := 0;
  Result := QueryFirmwareTag(FirmwareTagSetClockState, @Words[0], 3, 3, AnswerBytes) and (AnswerBytes >= 8) and
    (Words[0] = ClockId);
end;

function QueryClockIsOn(ClockId: LongWord; out IsOn: Boolean): Boolean;
var
  State: LongWord;
begin
  Result := QueryIdAndValue(FirmwareTagClockState, ClockId, State);
  IsOn := Result and ((State and FirmwareClockStateEnabled) <> 0);
end;

function PrepareFirmwareClock(ClockId: LongWord; Maximize: Boolean): Boolean;
var
  Maximum: LongWord;
  Actual: LongWord;
begin
  Result := SetClockState(ClockId, True);
  if Result and Maximize then
    Result := QueryMaximumClockRate(ClockId, Maximum) and SetClockRate(ClockId, Maximum, Actual);
end;

procedure UnprepareFirmwareClock(ClockId: LongWord);
var
  Minimum: LongWord;
  Actual: LongWord;
begin
  if QueryMinimumClockRate(ClockId, Minimum) then
    SetClockRate(ClockId, Minimum, Actual);
  SetClockState(ClockId, False);
end;

function NotifyFirmwareDisplayDone: Boolean;
var
  Words: array[0..0] of LongWord;
  AnswerBytes: LongWord;
begin
  Words[0] := 0;
  { No value, as rpi_firmware_property(..., NULL, 0) sends it. }
  Result := QueryFirmwareTag(FirmwareTagNotifyDisplayDone, @Words[0], 0, 0, AnswerBytes);
end;

function QueryTemperature(out MilliCelsius: LongWord): Boolean;
begin
  Result := QueryIdAndValue(FirmwareTagTemperature, 0, MilliCelsius);
end;

function QueryBoardSerial(out Serial: QWord): Boolean;
var
  Words: array[0..1] of LongWord;
  AnswerBytes: LongWord;
begin
  Words[0] := 0;
  Words[1] := 0;
  Result := QueryFirmwareTag(FirmwareTagBoardSerial, @Words[0], 0, 2, AnswerBytes) and (AnswerBytes >= 8);
  Serial := Words[0] or (QWord(Words[1]) shl 32);
end;

function QueryBoardMacAddress(Address: PByte): Boolean;
var
  Words: array[0..1] of LongWord;
  AnswerBytes: LongWord;
begin
  Words[0] := 0;
  Words[1] := 0;
  Result := QueryFirmwareTag(FirmwareTagBoardMacAddress, @Words[0], 0, 2, AnswerBytes) and (AnswerBytes >= 6);
  if Result then
    CopyMemory(Address, @Words[0], 6);
end;

function QueryArmMemory(out Base, Size: LongWord): Boolean;
var
  Words: array[0..1] of LongWord;
  AnswerBytes: LongWord;
begin
  Words[0] := 0;
  Words[1] := 0;
  Result := QueryFirmwareTag(FirmwareTagArmMemory, @Words[0], 0, 2, AnswerBytes) and (AnswerBytes >= 8);
  Base := Words[0];
  Size := Words[1];
end;

function SetFirmwarePowerState(DeviceId: LongWord; TurnOn: Boolean): Boolean;
const
  StateOn = 1;
  StateWait = 2;
  StateMissing = 2;
var
  Words: array[0..1] of LongWord;
  AnswerBytes: LongWord;
begin
  Words[0] := DeviceId;
  Words[1] := StateWait;
  if TurnOn then
    Words[1] := Words[1] or StateOn;
  Result := QueryFirmwareTag(FirmwareTagSetPowerState, @Words[0], 2, 2, AnswerBytes) and
    ((Words[1] and StateMissing) = 0) and (((Words[1] and StateOn) <> 0) = TurnOn);
end;

{ --- Finding it --------------------------------------------------------------- }

function ProbeMailbox(Device: PPlatformDevice): Boolean;
var
  Start: QWord;
  Length: QWord;
  Page: Integer;
begin
  Result := False;
  if Available or not PlatformMemoryRange(Device, 0, Start, Length) then
    Exit;
  Registers := PByte(MapPlatformMemory(Device, 0, Length));
  if Registers = nil then
    Exit;
  RegistersPhysical := Start;
  { (The _CRS may name only the first 24h bytes; the page is mapped.) }
  MailboxDma := Device^.Dma;
  { The GPU never looks at the processors' caches. }
  MailboxDma.Coherent := False;
  if (MailboxDma.WindowCount = 0) and (Device^.DeviceTreeNode <> NoDeviceTreeNode) then
  begin
    { Physical addresses as they are, in the low gigabyte as on the
      Pi 4 (a request is a 32-bit word). }
    MailboxDma.WindowCount := 1;
    MailboxDma.Windows[0].PhysicalStart := 0;
    MailboxDma.Windows[0].BusStart := 0;
    MailboxDma.Windows[0].Length := DefaultWindowLength;
    FoundInDeviceTree := True;
  end
  else if MailboxDma.WindowCount = 0 then
  begin
    MailboxDma.WindowCount := 1;
    MailboxDma.Windows[0].PhysicalStart := 0;
    MailboxDma.Windows[0].BusStart := DefaultBusOffset;
    MailboxDma.Windows[0].Length := DefaultWindowLength;
  end;
  for Page := 0 to MessagePageCount - 1 do
    if not AllocateDmaBuffer(MailboxDma, (5 + MaximumTagWords + 1) * 4, DmaShared, MessagePages[Page]) then
      Exit;
  ChooseMessagePage;
  InitializeMutex(Lock);
  Available := True;
  Result := True;
end;

const
  AcpiMailboxIds: array[0..1] of PChar = ('BCM2849', nil);
  MailboxDriver: TPlatformDriver = (
    Name: 'videocore-mailbox';
    Ids: @AcpiMailboxIds[0];
    Probe: @ProbeMailbox);
  DeviceTreeMailboxIds: array[0..0] of PChar = ('brcm,bcm2835-mbox');

var
  MailboxMatches: array[0..1] of TDeviceMatch;
  MailboxDescription: TDriverDescription;
  { The device tree's mailbox was tried (InitializeVideoCoreMailbox
    then looks no further). }
  DeviceTreeMailboxTried: Boolean;
  { InitializeVideoCoreMailbox asked an ACPI mailbox's firmware. }
  AcpiFirmwareAsked: Boolean;

{ Asks for the firmware's revision; False (the mailbox given up) if a
  device tree's firmware does not answer. }
function CheckFirmwareAnswers: Boolean;
var
  Revision: LongWord;
  Answered: Boolean;
begin
  Result := True;
  { Asked before the message is begun: a message holds the debug
    output's spin lock, and a question takes the mailbox's mutex. }
  Answered := QueryFirmwareWord(FirmwareTagFirmwareRevision, Revision);
  DebugBeginMessage;
  DebugWriteTag('mailbox');
  DebugWrite('VideoCore mailbox, message at bus address ');
  DebugWriteHex(Message.DeviceAddress, 8);
  if Answered then
  begin
    DebugWrite(', firmware revision ');
    DebugWriteHex(Revision, 8);
  end
  else if FoundInDeviceTree then
  begin
    { Every later question would wait a second for nothing. }
    DebugWrite(', the firmware does not answer: mailbox not used');
    Available := False;
    Result := False;
  end
  else
    DebugWrite(', the firmware does not answer');
  DebugWriteLine('');
  DebugEndMessage;
end;

function StartMailbox(Node: PDeviceNode): TDeviceStartStatus;
begin
  DeviceTreeMailboxTried := True;
  if Available then
  begin
    SetNodeReason(Node, 'another mailbox is in use');
    Exit(DeviceStartDeclined);
  end;
  Result := StartWithPlatformProbe(Node, @ProbeMailbox, 'its registers or message pages could not be set up');
  if (Result = DeviceStartOk) and not CheckFirmwareAnswers then
  begin
    SetNodeReason(Node, 'the firmware does not answer');
    Result := DeviceStartFailed;
  end;
end;

procedure RegisterVideoCoreMailboxDriver;
begin
  FillCompatibleMatches(MailboxMatches, DeviceTreeMailboxIds);
  RegisterDeviceTreeDriver(MailboxDescription, 'bcm2835-mbox', @MailboxMatches[0], DeviceServicePlatform,
    @StartMailbox);
  { docs/architecture/stop-and-start.md }
  MailboxDescription.StopRefusal := 'the firmware''s mailbox: the kernel asks the firmware through it at any ' +
    'time (clocks, power, board revision, the framebuffer, the watchdog''s board check), from no node that ' +
    'could be stopped first';
  RegisterAcpiPlatformDriver(MailboxDriver, nil, DeviceBusAcpi, DeviceServiceBuses);
end;

function InitializeVideoCoreMailbox: Boolean;
begin
  { A device tree's mailbox was checked as it started; an ACPI one was
    bound as its node was made. }
  if DeviceTreeMailboxTried or AcpiFirmwareAsked or not Available then
    Exit(Available);
  AcpiFirmwareAsked := True;
  Result := CheckFirmwareAnswers;
end;

function VideoCoreMailboxIsAvailable: Boolean;
begin
  Result := Available;
end;

function VideoCoreMailboxPhysicalAddress: QWord;
begin
  if Available then
    Result := RegistersPhysical
  else
    Result := 0;
end;

end.
