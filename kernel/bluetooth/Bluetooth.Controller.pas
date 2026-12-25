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
  A Bluetooth controller as the stack sees it: the transport that
  carries its HCI packets (Drivers.BluetoothUsb), the packets received
  and not yet handled, the commands and ACL fragments waiting to go,
  and the flow control of both.

  Received packets are queued by the transport at dispatch level (a
  ring under a spin lock) and handled by the controller's thread
  ("Bluetooth", Bluetooth.Thread), which also does all the sending: a
  transport's sends wait for the USB transfer. Everything else in the
  stack (devices, connections, channels, profiles) is under one mutex
  (Lock), taken by that thread and by requests from /dev/bluetooth.

  Commands: the controller says in every Command Complete and Command
  Status how many commands it takes (Num_HCI_Command_Packets); queued
  commands go while it takes any. While the controller is being set up
  (the vendor's firmware download, then the standard initialization)
  commands are instead run one at a time and waited for
  (RunControllerCommand), the thread taking the received packets itself.

  ACL: the controller has AclTotal buffers of AclMaximumLength bytes (and
  LE ones, unless it shares them); a fragment goes when a buffer is
  free, and Number Of Completed Packets frees them. Fragments still in
  the controller when a connection goes are freed with it.

  The stack drives the first controller only (BluetoothController).
}
unit Bluetooth.Controller;

{$mode objfpc}
{$pointermath on}

interface

uses
  Kernel.SpinLock,
  Kernel.Events,
  Kernel.Mutex,
  Bluetooth.Definitions,
  Bluetooth.InitSequence;

const
  ReceiveSlots = 48;
  ReceiveSlotBytes = 2056;
  CommandSlots = 32;
  AclSlots = 48;
  AclSlotBytes = 1024;
  InFlightHandles = 8;
  { The command timer (Linux's HCI_CMD_TIMEOUT): a command not answered
    in 2 s is given up, the transport is asked to reset the controller
    (hdev->reset) and one command may go again. }
  CommandTimeoutMilliseconds = 2000;

  { Quirks (Linux's HCI_QUIRK_*) a vendor setup sets. }
  BluetoothQuirkWidebandSpeech = $0001;
  BluetoothQuirkBrokenLeCoded = $0002;
  BluetoothQuirkInvalidAddress = $0004;
  BluetoothQuirkStrictDuplicateFilter = $0008;
  BluetoothQuirkSimultaneousDiscovery = $0010;
  BluetoothQuirkNonPersistentDiagnostics = $0020;
  { HCI_QUIRK_BROKEN_ENHANCED_SETUP_SYNC_CONN: SCO uses Setup
    Synchronous Connection though the controller lists the enhanced
    command (Qualcomm ROME: it does not work with HSP/HFP mSBC). }
  BluetoothQuirkBrokenEnhancedSetupSync = $0040;

type
  PBluetoothController = ^TBluetoothController;

  TBluetoothTransport = record
    { Sends a whole HCI command (opcode, length, parameters). Passive
      level, the controller's thread only. }
    SendCommand: function(Context: Pointer; Packet: PByte; Length: LongWord): Boolean;
    { Sends an ACL packet (its 4-byte header first). }
    SendAcl: function(Context: Pointer; Packet: PByte; Length: LongWord): Boolean;
    { Intel's bootloader takes Secure Send on the bulk endpoint and
      answers there too; nil for transports without it. }
    SetBootloaderMode: procedure(Context: Pointer; Enabled: Boolean);
    { Resets the controller after a command timed out (hdev->reset); nil
      if the transport cannot. Passive level, the controller's thread. }
    Reset: procedure(Context: Pointer);
    { Sends an SCO packet (its 3-byte header first); nil without SCO. }
    SendSco: function(Context: Pointer; Packet: PByte; Length: LongWord): Boolean;
    { The SCO links changed (their count and handles, and the air mode
      of this change: 2 CVSD, 3 transparent, 0 a link went): the
      transport picks its isochronous alternate setting (btusb_notify
      and btusb_work). Nil without SCO. }
    ScoLinksChanged: procedure(Context: Pointer; Count: Integer; AirMode: Byte; VoiceSetting: Word;
      Handles: PWord);
    Context: Pointer;
  end;

  { The vendor's part of bringing the controller up (a firmware
    download), before the standard initialization; False if it failed
    (Message says why). }
  TVendorSetupRoutine = function(Controller: PBluetoothController): Boolean;
  { A vendor event (FFh) during the setup. }
  TVendorEventRoutine = procedure(Controller: PBluetoothController; Parameters: PByte; Length: LongWord);
  { The vendor's part of a hardware error (hdev->hw_error), before the
    controller is closed and opened again. }
  TVendorHardwareErrorRoutine = procedure(Controller: PBluetoothController; Code: Byte);

  PReceivedPacket = ^TReceivedPacket;
  TReceivedPacket = record
    Kind: Byte;
    Length: Word;
    Data: array[0..ReceiveSlotBytes - 1] of Byte;
  end;

  TQueuedCommand = record
    Opcode: Word;
    Length: Byte;
    Parameters: array[0..254] of Byte;
  end;

  TQueuedAcl = record
    Handle: Word;
    Boundary: Byte;
    IsLe: Boolean;
    Length: Word;
    Data: array[0..AclSlotBytes - 1] of Byte;
  end;

  TInFlight = record
    Handle: Word;
    IsLe: Boolean;
    Count: LongWord;
  end;

  TBluetoothController = record
    Transport: TBluetoothTransport;
    { The transport's device node (a PDeviceNode: the USB interface's),
      for the radio switch; nil if it has none. }
    Node: Pointer;
    VendorSetup: TVendorSetupRoutine;
    VendorEvent: TVendorEventRoutine;
    { Closing the controller (hdev->shutdown); nil: nothing but what the
      stack does. }
    VendorShutdown: TVendorSetupRoutine;
    VendorHardwareError: TVendorHardwareErrorRoutine;
    VendorState: Pointer;
    { BluetoothQuirk*. }
    Quirks: LongWord;
    { The MSFT extension's opcode (0: none). }
    MicrosoftOpcode: Word;
    { A command the transport has to be told about timed out. }
    CommandTimedOut: Boolean;
    { During the setup: a command timed out and the transport reset the
      controller (it is set up again from the start), so what is being
      set up now is given up. }
    ResetDuringSetup: Boolean;
    { The standard initialization's Reset is waited for (Linux's
      HCI_RESET flag: no command timer, so no transport reset). }
    CoreReset: Boolean;
    VendorId: Word;
    ProductId: Word;
    Adapter: array[0..63] of Char;
    Firmware: array[0..63] of Char;
    { While being set up (Setup BluetoothSetupFirmware): what is being
      done ('loading the firmware', 'initializing the controller',
      SetSetupMessage); after a failure: why. }
    Message: array[0..95] of Char;
    { BluetoothSetup*: Firmware for the whole setup (the vendor's
      firmware and the standard initialization), then Ready or Failed. }
    Setup: LongWord;
    { Unplugged: the thread ends. }
    Gone: Boolean;
    { Set up again (at start, after waking from suspend, after a reset of
      the USB device): the vendor's setup, then the standard one. }
    NeedsSetup: Boolean;
    { Closed and opened again without the vendor's setup (a hardware
      error; turning the radio off and on). }
    NeedsClose: Boolean;
    NeedsOpen: Boolean;
    { A Hardware Error event came (its code): the vendor's part, then
      closed and opened again. }
    NeedsHardwareError: Boolean;
    HardwareErrorCode: Byte;
    { When a close waiting for links to go gives up waiting. }
    CloseDeadline: QWord;
    { The thread ended (after Gone), or never started: the record may
      be used again. Ended is signalled with it (a transport's stop
      waits on it). }
    ThreadDone: Boolean;
    Ended: TEvent;

    ReceiveLock: TSpinLock;
    Received: array[0..ReceiveSlots - 1] of TReceivedPacket;
    ReceiveFirst: LongWord;
    ReceiveCount: LongWord;
    ReceiveDropped: QWord;
    Work: TEvent;

    { The stack's lock. }
    Lock: TMutex;
    CommandCredits: LongWord;
    Commands: array[0..CommandSlots - 1] of TQueuedCommand;
    CommandFirst: LongWord;
    CommandCount: LongWord;
    WaitingOpcode: Word;
    CommandSentTime: QWord;

    Acl: array[0..AclSlots - 1] of TQueuedAcl;
    AclFirst: LongWord;
    AclCount: LongWord;
    AclMaximumLength: LongWord;
    AclTotal: LongWord;
    AclCredits: LongWord;
    LeMaximumLength: LongWord;
    LeTotal: LongWord;
    LeCredits: LongWord;
    SharedLeBuffers: Boolean;
    InFlight: array[0..InFlightHandles - 1] of TInFlight;
    AclSent: QWord;
    AclReceived: QWord;

    Address: TBluetoothAddress;
    HciVersion: Byte;
    HciRevision: Word;
    LmpVersion: Byte;
    Manufacturer: Word;
    LmpSubversion: Word;
    Features: array[0..7] of Byte;
    Commands64: array[0..63] of Byte;
    { SCO buffers (Read Buffer Size; none without Read Voice Setting). }
    ScoMaximumLength: LongWord;
    ScoTotal: LongWord;
    ScoCredits: LongWord;
    { What the initialization learnt and the host's settings
      (Bluetooth.InitSequence). }
    Init: TInitState;

    Powered: Boolean;
    Discoverable: Boolean;
    { Soft blocked through the radio switch class (rfkill): kept off. }
    RadioBlocked: Boolean;
    RadioSwitch: Pointer;
    { Scratch for a packet being built or sent (the thread's). }
    SendBuffer: array[0..1031] of Byte;
  end;

{ The controller the stack drives (nil until one is registered). }
function BluetoothController: PBluetoothController;
{ Makes the record for a controller found by a transport; nil if the
  stack already drives one or memory is short. Its thread starts with
  StartBluetoothController. }
function CreateBluetoothController(const Transport: TBluetoothTransport; VendorId, ProductId: Word;
  Adapter: PChar): PBluetoothController;

{ For the transport, at dispatch level or below: a whole packet came. }
procedure QueueReceivedPacket(Controller: PBluetoothController; Kind: Byte; Packet: PByte; Length: LongWord);
{ Takes the oldest received packet; False if there is none. }
function TakeReceivedPacket(Controller: PBluetoothController; out Packet: TReceivedPacket): Boolean;
procedure WakeController(Controller: PBluetoothController);

{ During the setup (the controller's thread, no Lock): sends a command
  and waits for its Command Complete or Command Status, handing vendor
  events to the vendor routine meanwhile. ReplyLength 0 and the status
  FFh if none came in time; else the status, and the return
  parameters (status first) in Reply. }
function RunControllerCommand(Controller: PBluetoothController; Opcode: Word; Parameters: PByte;
  ParameterLength: LongWord; Reply: PByte; ReplyCapacity: LongWord; out ReplyLength: LongWord;
  TimeoutMilliseconds: QWord): Byte;
{ Sends a command without waiting for an answer (Intel Reset, which
  boots the firmware and is answered by nothing). }
function SendControllerCommand(Controller: PBluetoothController; Opcode: Word; Parameters: PByte;
  ParameterLength: LongWord): Boolean;
{ During the setup: takes packets until Flag is set (by the vendor
  routine) or the time is up. }
function WaitForSetupFlag(Controller: PBluetoothController; var Flag: Boolean; TimeoutMilliseconds: QWord): Boolean;

{ Lock held: queues a command; False if the queue is full. }
function QueueCommand(Opcode: Word; Parameters: PByte; Length: LongWord): Boolean;
{ Lock held: queues an ACL fragment for Handle; False if full. }
function QueueAclFragment(Handle: Word; Boundary: Byte; IsLe: Boolean; Data: PByte; Length: LongWord): Boolean;
{ Free slots in the ACL queue (an audio stream does not queue past
  them). }
function FreeAclSlots: LongWord;
{ ACL fragments of Handle waiting in the queue (not yet given to the
  controller). }
function QueuedAclFragments(Handle: Word): LongWord;
{ The largest ACL fragment the controller takes on that kind of link. }
function AclFragmentLimit(IsLe: Boolean): LongWord;
{ The thread: sends what the credits allow. }
procedure SendQueuedCommands(Controller: PBluetoothController);
procedure SendQueuedAcl(Controller: PBluetoothController);
{ A Command Complete or Status gave Credits. }
procedure TakeCommandCredits(Controller: PBluetoothController; Credits: Byte; Opcode: Word);
{ Number Of Completed Packets: Count of Handle's fragments are done. }
procedure CompleteAclPackets(Controller: PBluetoothController; Handle: Word; Count: LongWord);
{ Handle's connection went: its fragments still in the controller are
  done, and the queued ones dropped. }
procedure ForgetAclHandle(Controller: PBluetoothController; Handle: Word);
{ Gives back a command credit when the controller never answered. }
procedure CheckCommandTimeout(Controller: PBluetoothController);
{ Copies Text into one of the controller's text fields. }
procedure SetControllerText(var Field: array of Char; Text: PChar);
{ During the setup: Message becomes Text, and the user's side is told
  (SetupProgressChanged). }
procedure SetSetupMessage(Controller: PBluetoothController; Text: PChar);
{ The controller can carry wideband speech (mSBC): its vendor says so,
  the host wants it and the controller has transparent SCO. }
function WidebandSpeechAvailable: Boolean;

var
  { Called by SetSetupMessage (Bluetooth.Thread: the state event to
    the device file's readers); nil: nobody is told. }
  SetupProgressChanged: procedure = nil;
{ Takes the stack's lock unless this thread holds it already (a
  routine the input stack calls back from under it); True if taken, to
  be given to UnlockStack. False also when there is no controller. }
function LockStack: Boolean;
procedure UnlockStack(Taken: Boolean);

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  Kernel.PriorityLevel,
  Kernel.Clock,
  Bluetooth.Packets,
  Debug.Output;

var
  TheController: PBluetoothController;

function BluetoothController: PBluetoothController;
begin
  Result := TheController;
end;

function LockStack: Boolean;
begin
  Result := (TheController <> nil) and not MutexIsOwnedByCurrentThread(TheController^.Lock);
  if Result then
    AcquireMutex(TheController^.Lock);
end;

procedure UnlockStack(Taken: Boolean);
begin
  if Taken then
    ReleaseMutex(TheController^.Lock);
end;

procedure SetControllerText(var Field: array of Char; Text: PChar);
var
  Index: Integer;
begin
  Index := 0;
  if Text <> nil then
    while (Text[Index] <> #0) and (Index < High(Field)) do
    begin
      Field[Index] := Text[Index];
      Inc(Index);
    end;
  Field[Index] := #0;
end;

procedure SetSetupMessage(Controller: PBluetoothController; Text: PChar);
begin
  SetControllerText(Controller^.Message, Text);
  if Assigned(SetupProgressChanged) then
    SetupProgressChanged();
end;

function WidebandSpeechAvailable: Boolean;
var
  Controller: PBluetoothController;
begin
  Controller := TheController;
  Result := (Controller <> nil) and ((Controller^.Quirks and BluetoothQuirkWidebandSpeech) <> 0) and
    Controller^.Init.WidebandSpeechEnabled and ((Controller^.Init.Features[0, 2] and $08) <> 0);
end;

function CreateBluetoothController(const Transport: TBluetoothTransport; VendorId, ProductId: Word;
  Adapter: PChar): PBluetoothController;
begin
  Result := nil;
  if TheController <> nil then
  begin
    { A controller plugged in again once the last one's thread ended. }
    if not TheController^.Gone or not TheController^.ThreadDone then
      Exit;
    Result := TheController;
    ZeroMemory(@Result^, SizeOf(TBluetoothController));
  end
  else
    Result := PBluetoothController(AllocateZeroedKernelMemory(SizeOf(TBluetoothController)));
  if Result = nil then
    Exit;
  Result^.Transport := Transport;
  Result^.VendorId := VendorId;
  Result^.ProductId := ProductId;
  SetControllerText(Result^.Adapter, Adapter);
  Result^.Setup := 0;
  Result^.NeedsSetup := True;
  Result^.CommandCredits := 1;
  InitializeSpinLock(Result^.ReceiveLock);
  InitializeEvent(Result^.Work, EventKindSynchronization, False);
  InitializeEvent(Result^.Ended, EventKindNotification, False);
  InitializeMutex(Result^.Lock);
  TheController := Result;
end;

procedure WakeController(Controller: PBluetoothController);
begin
  SignalEvent(Controller^.Work);
end;

procedure QueueReceivedPacket(Controller: PBluetoothController; Kind: Byte; Packet: PByte; Length: LongWord);
var
  PreviousLevel: TPriorityLevel;
  Slot: LongWord;
begin
  if Length > ReceiveSlotBytes then
  begin
    Inc(Controller^.ReceiveDropped);
    Exit;
  end;
  PreviousLevel := AcquireSpinLock(Controller^.ReceiveLock);
  if Controller^.ReceiveCount = ReceiveSlots then
    Inc(Controller^.ReceiveDropped)
  else
  begin
    Slot := (Controller^.ReceiveFirst + Controller^.ReceiveCount) mod ReceiveSlots;
    Controller^.Received[Slot].Kind := Kind;
    Controller^.Received[Slot].Length := Length;
    CopyMemory(@Controller^.Received[Slot].Data[0], Packet, Length);
    Inc(Controller^.ReceiveCount);
  end;
  ReleaseSpinLock(Controller^.ReceiveLock, PreviousLevel);
  SignalEvent(Controller^.Work);
end;

function TakeReceivedPacket(Controller: PBluetoothController; out Packet: TReceivedPacket): Boolean;
var
  PreviousLevel: TPriorityLevel;
  Slot: LongWord;
begin
  Result := False;
  PreviousLevel := AcquireSpinLock(Controller^.ReceiveLock);
  if Controller^.ReceiveCount > 0 then
  begin
    Slot := Controller^.ReceiveFirst;
    Packet.Kind := Controller^.Received[Slot].Kind;
    Packet.Length := Controller^.Received[Slot].Length;
    CopyMemory(@Packet.Data[0], @Controller^.Received[Slot].Data[0], Packet.Length);
    Controller^.ReceiveFirst := (Slot + 1) mod ReceiveSlots;
    Dec(Controller^.ReceiveCount);
    Result := True;
  end;
  ReleaseSpinLock(Controller^.ReceiveLock, PreviousLevel);
end;

function SendControllerCommand(Controller: PBluetoothController; Opcode: Word; Parameters: PByte;
  ParameterLength: LongWord): Boolean;
var
  Length: LongWord;
begin
  Length := BuildHciCommand(@Controller^.SendBuffer[0], SizeOf(Controller^.SendBuffer), Opcode, Parameters,
    ParameterLength);
  Result := (Length > 0) and not Controller^.Gone and
    Controller^.Transport.SendCommand(Controller^.Transport.Context, @Controller^.SendBuffer[0], Length);
end;

{ A setup-time packet: the answer to Opcode (True, Reply filled), a
  vendor event (to the vendor routine) or anything else (dropped). }
function HandleSetupPacket(Controller: PBluetoothController; var Packet: TReceivedPacket; Opcode: Word;
  Reply: PByte; ReplyCapacity: LongWord; out ReplyLength: LongWord; out Status: Byte): Boolean;
var
  Code: Byte;
  Parameters: PByte;
  ParameterLength: LongWord;
  CommandResult: TCommandResult;
begin
  Result := False;
  ReplyLength := 0;
  Status := $FF;
  if (Packet.Kind <> HciEventPacket) or not ParseHciEvent(@Packet.Data[0], Packet.Length, Code, Parameters,
    ParameterLength) then
    Exit;
  if Code = EventVendor then
  begin
    if Assigned(Controller^.VendorEvent) then
      Controller^.VendorEvent(Controller, Parameters, ParameterLength);
    Exit;
  end;
  if not ParseCommandResult(Code, Parameters, ParameterLength, CommandResult) then
    Exit;
  Controller^.CommandCredits := CommandResult.Credits;
  if CommandResult.Opcode <> Opcode then
    Exit;
  Status := CommandResult.Status;
  if CommandResult.ParameterLength < ReplyCapacity then
    ReplyLength := CommandResult.ParameterLength
  else
    ReplyLength := ReplyCapacity;
  if ReplyLength > 0 then
    CopyMemory(Reply, CommandResult.Parameters, ReplyLength);
  Result := True;
end;

procedure CommandTimerExpired(Controller: PBluetoothController; Opcode: Word; ResetTransport: Boolean);
begin
  DebugBeginMessage;
  DebugWriteTag('bluetooth');
  DebugWrite('command ');
  DebugWriteHex(Opcode, 4);
  if ResetTransport and Assigned(Controller^.Transport.Reset) then
    DebugWriteLine(' tx timeout; resetting the controller')
  else
    DebugWriteLine(' tx timeout');
  DebugEndMessage;
  Controller^.CommandCredits := 1;
  if ResetTransport and Assigned(Controller^.Transport.Reset) then
  begin
    Controller^.ResetDuringSetup := True;
    Controller^.Transport.Reset(Controller^.Transport.Context);
  end;
end;

function RunControllerCommand(Controller: PBluetoothController; Opcode: Word; Parameters: PByte;
  ParameterLength: LongWord; Reply: PByte; ReplyCapacity: LongWord; out ReplyLength: LongWord;
  TimeoutMilliseconds: QWord): Byte;
var
  Packet: ^TReceivedPacket;
  Deadline, Now: QWord;
  Status: Byte;
begin
  ReplyLength := 0;
  Result := $FF;
  if not SendControllerCommand(Controller, Opcode, Parameters, ParameterLength) then
    Exit;
  Packet := AllocateKernelMemory(SizeOf(TReceivedPacket));
  if Packet = nil then
    Exit;
  { The command timer bounds every wait (Linux arms it for each command
    whatever its caller waits). }
  if TimeoutMilliseconds > CommandTimeoutMilliseconds then
    TimeoutMilliseconds := CommandTimeoutMilliseconds;
  Deadline := UptimeMilliseconds + TimeoutMilliseconds;
  repeat
    { The deadline holds while packets keep coming too (a controller
      sending other events without end). }
    while (UptimeMilliseconds < Deadline) and TakeReceivedPacket(Controller, Packet^) do
      if HandleSetupPacket(Controller, Packet^, Opcode, Reply, ReplyCapacity, ReplyLength, Status) then
      begin
        FreeKernelMemory(Packet);
        Exit(Status);
      end;
    Now := UptimeMilliseconds;
    if (Now >= Deadline) or Controller^.Gone then
      Break;
    WaitForEventWithOptions(Controller^.Work, Deadline - Now, False);
  until False;
  FreeKernelMemory(Packet);
  if not Controller^.Gone then
    CommandTimerExpired(Controller, Opcode, not Controller^.CoreReset);
end;

function WaitForSetupFlag(Controller: PBluetoothController; var Flag: Boolean; TimeoutMilliseconds: QWord): Boolean;
var
  Packet: ^TReceivedPacket;
  Deadline, Now: QWord;
  ReplyLength: LongWord;
  Status: Byte;
begin
  Packet := AllocateKernelMemory(SizeOf(TReceivedPacket));
  if Packet = nil then
    Exit(False);
  Deadline := UptimeMilliseconds + TimeoutMilliseconds;
  repeat
    while not Flag and (UptimeMilliseconds < Deadline) and TakeReceivedPacket(Controller, Packet^) do
      HandleSetupPacket(Controller, Packet^, 0, nil, 0, ReplyLength, Status);
    Now := UptimeMilliseconds;
    if Flag or (Now >= Deadline) or Controller^.Gone then
      Break;
    WaitForEventWithOptions(Controller^.Work, Deadline - Now, False);
  until False;
  FreeKernelMemory(Packet);
  Result := Flag;
end;

function QueueCommand(Opcode: Word; Parameters: PByte; Length: LongWord): Boolean;
var
  Controller: PBluetoothController;
  Slot: LongWord;
begin
  Controller := TheController;
  Result := False;
  if (Controller = nil) or (Length > 255) or (Controller^.CommandCount = CommandSlots) then
    Exit;
  Slot := (Controller^.CommandFirst + Controller^.CommandCount) mod CommandSlots;
  Controller^.Commands[Slot].Opcode := Opcode;
  Controller^.Commands[Slot].Length := Length;
  if Length > 0 then
    CopyMemory(@Controller^.Commands[Slot].Parameters[0], Parameters, Length);
  Inc(Controller^.CommandCount);
  SignalEvent(Controller^.Work);
  Result := True;
end;

function QueueAclFragment(Handle: Word; Boundary: Byte; IsLe: Boolean; Data: PByte; Length: LongWord): Boolean;
var
  Controller: PBluetoothController;
  Slot: LongWord;
begin
  Controller := TheController;
  Result := False;
  if (Controller = nil) or (Length > AclSlotBytes) or (Controller^.AclCount = AclSlots) then
    Exit;
  Slot := (Controller^.AclFirst + Controller^.AclCount) mod AclSlots;
  Controller^.Acl[Slot].Handle := Handle;
  Controller^.Acl[Slot].Boundary := Boundary;
  Controller^.Acl[Slot].IsLe := IsLe;
  Controller^.Acl[Slot].Length := Length;
  if Length > 0 then
    CopyMemory(@Controller^.Acl[Slot].Data[0], Data, Length);
  Inc(Controller^.AclCount);
  SignalEvent(Controller^.Work);
  Result := True;
end;

function FreeAclSlots: LongWord;
begin
  if TheController = nil then
    Exit(0);
  Result := AclSlots - TheController^.AclCount;
end;

function QueuedAclFragments(Handle: Word): LongWord;
var
  Controller: PBluetoothController;
  Index: LongWord;
begin
  Result := 0;
  Controller := TheController;
  if Controller = nil then
    Exit;
  Index := 0;
  while Index < Controller^.AclCount do
  begin
    if Controller^.Acl[(Controller^.AclFirst + Index) mod AclSlots].Handle = Handle then
      Inc(Result);
    Inc(Index);
  end;
end;

function AclFragmentLimit(IsLe: Boolean): LongWord;
var
  Controller: PBluetoothController;
begin
  Controller := TheController;
  Result := 27;
  if Controller = nil then
    Exit;
  if IsLe and not Controller^.SharedLeBuffers then
    Result := Controller^.LeMaximumLength
  else
    Result := Controller^.AclMaximumLength;
  if Result > AclSlotBytes then
    Result := AclSlotBytes;
  if Result = 0 then
    Result := 27;
end;

procedure SendQueuedCommands(Controller: PBluetoothController);
var
  Command: ^TQueuedCommand;
begin
  while (Controller^.CommandCount > 0) and (Controller^.CommandCredits > 0) and not Controller^.Gone do
  begin
    Command := @Controller^.Commands[Controller^.CommandFirst];
    Controller^.CommandFirst := (Controller^.CommandFirst + 1) mod CommandSlots;
    Dec(Controller^.CommandCount);
    Dec(Controller^.CommandCredits);
    Controller^.WaitingOpcode := Command^.Opcode;
    Controller^.CommandSentTime := UptimeMilliseconds;
    if not SendControllerCommand(Controller, Command^.Opcode, @Command^.Parameters[0], Command^.Length) then
    begin
      DebugBeginMessage;
      DebugWriteTag('bluetooth');
      DebugWrite('command ');
      DebugWriteHex(Command^.Opcode, 4);
      DebugWriteLine(' could not be sent');
      DebugEndMessage;
      Controller^.CommandCredits := 1;
      Controller^.WaitingOpcode := 0;
    end;
  end;
end;

procedure TakeCommandCredits(Controller: PBluetoothController; Credits: Byte; Opcode: Word);
begin
  Controller^.CommandCredits := Credits;
  if (Opcode <> 0) and (Opcode = Controller^.WaitingOpcode) then
    Controller^.WaitingOpcode := 0;
end;

procedure CheckCommandTimeout(Controller: PBluetoothController);
var
  Opcode: Word;
begin
  if (Controller^.WaitingOpcode = 0) or (Controller^.CommandCredits > 0) or
     (UptimeMilliseconds - Controller^.CommandSentTime < CommandTimeoutMilliseconds) then
    Exit;
  Opcode := Controller^.WaitingOpcode;
  Controller^.WaitingOpcode := 0;
  { The transport's reset waits for USB: the thread does it once the
    stack's lock is let go. }
  Controller^.CommandTimedOut := True;
  DebugBeginMessage;
  DebugWriteTag('bluetooth');
  DebugWrite('command ');
  DebugWriteHex(Opcode, 4);
  DebugWriteLine(' tx timeout');
  DebugEndMessage;
  Controller^.CommandCredits := 1;
end;

function InFlightOf(Controller: PBluetoothController; Handle: Word; Create: Boolean; IsLe: Boolean): Integer;
var
  Index: Integer;
begin
  for Index := 0 to InFlightHandles - 1 do
    if (Controller^.InFlight[Index].Count > 0) and (Controller^.InFlight[Index].Handle = Handle) then
      Exit(Index);
  Result := -1;
  if not Create then
    Exit;
  for Index := 0 to InFlightHandles - 1 do
    if Controller^.InFlight[Index].Count = 0 then
    begin
      Controller^.InFlight[Index].Handle := Handle;
      Controller^.InFlight[Index].IsLe := IsLe;
      Exit(Index);
    end;
end;

function UsesLeCredits(Controller: PBluetoothController; IsLe: Boolean): Boolean;
begin
  Result := IsLe and not Controller^.SharedLeBuffers;
end;

procedure SendQueuedAcl(Controller: PBluetoothController);
var
  Fragment: ^TQueuedAcl;
  Index: Integer;
  LeCredits: Boolean;
begin
  while (Controller^.AclCount > 0) and not Controller^.Gone do
  begin
    Fragment := @Controller^.Acl[Controller^.AclFirst];
    LeCredits := UsesLeCredits(Controller, Fragment^.IsLe);
    if LeCredits and (Controller^.LeCredits = 0) then
      Exit;
    if not LeCredits and (Controller^.AclCredits = 0) then
      Exit;
    WriteAclHeader(@Controller^.SendBuffer[0], Fragment^.Handle, Fragment^.Boundary, Fragment^.Length);
    CopyMemory(@Controller^.SendBuffer[HciAclHeaderLength], @Fragment^.Data[0], Fragment^.Length);
    Controller^.AclFirst := (Controller^.AclFirst + 1) mod AclSlots;
    Dec(Controller^.AclCount);
    if not Controller^.Transport.SendAcl(Controller^.Transport.Context, @Controller^.SendBuffer[0],
      HciAclHeaderLength + Fragment^.Length) then
      Continue;
    Inc(Controller^.AclSent);
    if LeCredits then
      Dec(Controller^.LeCredits)
    else
      Dec(Controller^.AclCredits);
    Index := InFlightOf(Controller, Fragment^.Handle, True, Fragment^.IsLe);
    if Index >= 0 then
      Inc(Controller^.InFlight[Index].Count);
  end;
end;

procedure GiveCredits(Controller: PBluetoothController; IsLe: Boolean; Count: LongWord);
begin
  if UsesLeCredits(Controller, IsLe) then
  begin
    Controller^.LeCredits := Controller^.LeCredits + Count;
    if Controller^.LeCredits > Controller^.LeTotal then
      Controller^.LeCredits := Controller^.LeTotal;
  end
  else
  begin
    Controller^.AclCredits := Controller^.AclCredits + Count;
    if Controller^.AclCredits > Controller^.AclTotal then
      Controller^.AclCredits := Controller^.AclTotal;
  end;
end;

procedure CompleteAclPackets(Controller: PBluetoothController; Handle: Word; Count: LongWord);
var
  Index: Integer;
  IsLe: Boolean;
begin
  Index := InFlightOf(Controller, Handle, False, False);
  IsLe := False;
  if Index >= 0 then
  begin
    IsLe := Controller^.InFlight[Index].IsLe;
    if Count > Controller^.InFlight[Index].Count then
      Count := Controller^.InFlight[Index].Count;
    Dec(Controller^.InFlight[Index].Count, Count);
  end;
  GiveCredits(Controller, IsLe, Count);
  SignalEvent(Controller^.Work);
end;

procedure ForgetAclHandle(Controller: PBluetoothController; Handle: Word);
var
  Index: Integer;
  Slot: Integer;
  Kept, Source: LongWord;
begin
  Index := InFlightOf(Controller, Handle, False, False);
  if Index >= 0 then
  begin
    GiveCredits(Controller, Controller^.InFlight[Index].IsLe, Controller^.InFlight[Index].Count);
    Controller^.InFlight[Index].Count := 0;
  end;
  { Drop its queued fragments, keeping the order of the others. }
  Kept := 0;
  if Controller^.AclCount = 0 then
    Exit;
  for Slot := 0 to Controller^.AclCount - 1 do
  begin
    Source := (Controller^.AclFirst + Slot) mod AclSlots;
    if Controller^.Acl[Source].Handle = Handle then
      Continue;
    if Kept <> Slot then
      Controller^.Acl[(Controller^.AclFirst + Kept) mod AclSlots] := Controller^.Acl[Source];
    Inc(Kept);
  end;
  Controller^.AclCount := Kept;
end;

end.
