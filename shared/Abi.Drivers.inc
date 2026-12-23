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
  User-mode drivers: the protocol between the kernel's device relay and
  a driver host (/bin/driverhost), the kernel's port for the driver
  service, device grants and interrupt objects, and /dev/relays.
  Included at the end of Abi.SystemCalls.inc.
  docs/architecture/driver-framework-user-mode.md has the whole story.

  Versions. The protocol has a major and a minor version
  (DriverProtocolMajor, DriverProtocolMinor). The relay speaks majors
  DriverProtocolOldestMajor to DriverProtocolMajor; a host states its
  range in its answer to the hello, and the highest common major is
  used. Within a major, records only grow at the end and every record
  starts with its size (TAbiDriverMessageHeader.Size for messages),
  unknown fields are zero, an unknown message kind or ring operation is
  answered ErrorUnsupported, and unknown flags are refused.

  Three kinds of traffic:

  - The control channel: a channel whose relay end the kernel holds.
    Every message starts with TAbiDriverMessageHeader. The relay's
    messages (DriverMessageHello and on) are answered by the host with a
    message of the same kind whose Answers is the Sequence answered and
    whose Status is the result; the host's own messages
    (DriverMessagePublishClassDevice and on) need no answer.
  - Request rings: one section per class device (DriverRingSectionBytes)
    with a header page, a submission ring the relay writes, a
    completion ring the host writes, and a transfer pool. Entries are
    TAbiDriverRingEntry, 64 bytes. Each index is written by one side
    only. A consumer that is about to wait sets its Sleeping word, looks
    at the ring once more, and only then waits; a producer signals the
    other side's event only when that word is set (and clears it).
  - Grant calls: CallControlHandleWithData on the device grant
    (ControlGrant*) and on interrupt objects (ControlInterrupt*).

  The driver service connects to the kernel's port DriverServicePortName
  (root only, one connection at a time) and receives
  DriverServiceStartHost messages, each with the control channel end of
  a new host as its one handle; it answers with
  DriverServiceHostStarted naming the host's process.
}

const
  DriverProtocolMajor = 1;
  DriverProtocolMinor = 0;
  DriverProtocolOldestMajor = 1;

  DriverNameLength = 32;
  DriverVersionLength = 16;
  DriverIdentifierLength = 64;
  DriverTextLength = 128;

  { The kernel's port the driver service connects to. }
  DriverServicePortName = 'drivers';

  { --- The control channel ------------------------------------------- }

  { Relay to host; answered with the same kind. }
  DriverMessageHello = 1;
  DriverMessageAddDevice = 2;
  DriverMessageStartDevice = 3;
  DriverMessageStopDevice = 4;
  DriverMessageRemoveDevice = 5;
  DriverMessageSurpriseRemoved = 6;
  DriverMessageSuspend = 7;
  DriverMessageResume = 8;
  DriverMessagePowerDown = 9;
  DriverMessagePowerUp = 10;
  DriverMessageArmWake = 11;
  DriverMessageDisarmWake = 12;
  DriverMessageDiagnose = 13;
  DriverMessageDump = 14;
  DriverMessagePing = 15;
  DriverMessageOpenClient = 16;
  DriverMessageCloseClient = 17;
  DriverMessageSetupStream = 18;
  { Host to relay; not answered. }
  DriverMessagePublishClassDevice = 32;
  DriverMessageWithdrawClassDevice = 33;
  DriverMessageReportFailure = 34;
  DriverMessageSaveRestartRecord = 35;
  DriverMessageHoldPower = 36;
  DriverMessageReleasePower = 37;
  DriverMessageChildFound = 38;
  DriverMessageChildGone = 39;
  DriverMessageCounters = 40;

  { TAbiDriverStopDevice.Reason. }
  DriverStopUnload = 1;
  DriverStopSwap = 2;
  DriverStopPower = 3;
  DriverStopRecovery = 4;

  { TAbiDriverHello.CheckFlags: what the checker (driver.check=) turned
    on for this driver. }
  DriverCheckStrictProtocol = $01;
  DriverCheckTightDeadlines = $02;
  DriverCheckHeap = $04;

  { TAbiDriverReportFailure.Severity. }
  DriverFailureWarning = 1;
  DriverFailureDeviceBroken = 2;

  { Class devices a driver may publish (TAbiDriverStartAnswer.Classes). }
  DriverClassTest = 1;
  DriverMaximumClassDevices = 4;

  { The most a restart record holds (one message). }
  DriverRestartRecordBytes = 8192;

  { --- Request rings ------------------------------------------------- }

  DriverRingEntryBytes = 64;
  DriverRingEntries = 64;
  DriverRingMagic = $474E4952; { 'RING' }
  { The section: the header page, the submission ring's page, the
    completion ring's page, then the transfer pool. }
  DriverRingSubmissionOffset = 4096;
  DriverRingCompletionOffset = 8192;
  DriverRingPoolOffset = 12288;
  DriverRingPoolBytes = 65536;
  DriverRingSectionBytes = DriverRingPoolOffset + DriverRingPoolBytes;
  { The most entries a reader takes in one pass before it lets others
    run (and looks at its other work). }
  DriverRingBatch = 32;

  { TAbiDriverRingEntry.Operation, submissions. }
  DriverRequestRead = 1;
  DriverRequestWrite = 2;
  DriverRequestControl = 3;
  { RequestId names an earlier request to give up; the driver completes
    that one (cancelled, or normally if it had just finished) and never
    completes the cancel entry itself. }
  DriverRequestCancel = 4;
  { Completions carry the operation they complete. }

  { TAbiDriverRingEntry.Flags. }
  { A request sent again to a new instance after a restart. }
  DriverEntryReplayed = $0001;
  DriverEntryKnownFlags = $0001;

  { --- Device grants (CallControlHandleWithData on a grant) ---------- }

  { TAbiGrantDescription out. }
  ControlGrantDescribe = 1100;
  { TAbiGrantInterrupt in (the resource's index); returns the handle
    of a new interrupt object. }
  ControlGrantConnectInterrupt = 1101;
  { TAbiGrantMemoryAccess: a register read or write through the call
    (resources too small to map, or that share a page). }
  ControlGrantReadMemory = 1102;
  ControlGrantWriteMemory = 1103;

  { TAbiGrantResource.Kind. }
  GrantResourceMemory = 1;
  GrantResourcePorts = 2;
  GrantResourceInterrupt = 3;
  { TAbiGrantResource.Flags. }
  GrantResourceLevelTriggered = $01;
  GrantResourceMappable = $02;
  GrantMaximumResources = 8;

  { Interrupt objects (CallControlHandleWithData, TAbiInterruptState). }
  { Out: the interrupts counted since the last take (Count), cleared;
    the object stops being signalled. }
  ControlInterruptTake = 1120;
  { A level-triggered source: the driver quieted the device; the kernel
    unmasks it (and it fires again if the device still asserts). }
  ControlInterruptAcknowledge = 1121;

  { --- The driver service's port ------------------------------------- }

  { Kernel to service: start a host for a relay; one handle, the host's
    control channel end. }
  DriverServiceStartHost = 1;
  { Service to kernel: the host's process (or why there is none). }
  DriverServiceHostStarted = 2;
  { Service to kernel, first: who it is (the service's protocol). }
  DriverServiceHello = 3;

  { --- /dev/relays (root only) --------------------------------------- }

  { TAbiRelayList out: every relay. }
  ControlRelayList = 1140;
  { TAbiRelayCommand in. }
  ControlRelayTrace = 1141;
  { TAbiRelayTraceRead: the trace ring's entries from Next on. }
  ControlRelayReadTrace = 1142;
  { End the host now (drivers restart): it is restarted like after a
    crash, but the restart does not count against the limit. }
  ControlRelayRestart = 1143;
  { TAbiRelayCommand with Rules: fault injection (drivers inject). }
  ControlRelayInject = 1144;
  { A device marked failed is tried again. }
  ControlRelayEnable = 1145;

  RelayMaximumListed = 16;
  RelayTraceReadEntries = 64;
  RelayRulesLength = 64;

  { TAbiRelayStatus.State. }
  RelayStateWaitingForService = 1;
  RelayStateStarting = 2;
  RelayStateRunning = 3;
  RelayStateRecovering = 4;
  RelayStateFailed = 5;

  { TAbiRelayTraceEntry.Kind. }
  RelayTraceControlSent = 1;
  RelayTraceControlAnswered = 2;
  RelayTraceRequestSubmitted = 3;
  RelayTraceRequestCompleted = 4;
  RelayTraceInterruptDelivered = 5;
  RelayTraceInterruptAcknowledged = 6;
  RelayTraceGrantCall = 7;
  RelayTraceFailure = 8;
  RelayTraceRestart = 9;
  RelayTraceViolation = 10;

  { --- The test device (/dev/relaytest) ------------------------------ }

  { Handled by the relay itself: the class device's generation (bumped
    at every restart of its driver). }
  ControlRelayClassGeneration = 1160;
  { TAbiRelayClassStatistics out. }
  ControlRelayClassStatistics = 1161;
  { The test device's hardware: puts Argument in its data register and
    asserts its (level-triggered, software) interrupt line. }
  ControlRelayTestRaise = 1162;
  { Sent to the driver: answers Argument + 1 at once. }
  ControlRelayTestEcho = 1170;
  { Sent to the driver: completes after Argument milliseconds, or fails
    with ErrorTimedOut when its deadline comes first. }
  ControlRelayTestDelay = 1171;
  { Sent to the driver: never completes (until cancelled). }
  ControlRelayTestHold = 1172;
  { Sent to the driver: it crashes on purpose. }
  ControlRelayTestCrash = 1173;
  { Sent to the driver: it tries what its grant and its sandbox should
    refuse and answers a RelayProbe* bit for each refused. }
  ControlRelayTestProbe = 1174;
  { Sent to the driver: completes after Argument milliseconds, past its
    deadline (a driver that does not watch deadlines). }
  ControlRelayTestStall = 1175;
  { Sent to the driver: how many interrupts it handled, a count kept
    across its restarts in its restart record. }
  ControlRelayTestRecord = 1176;

  RelayProbeInterruptIndex = $0001;
  RelayProbeMemoryRange = $0002;
  RelayProbeGrantPassing = $0004;
  RelayProbeFileOpen = $0008;
  RelayProbePortConnection = $0010;
  RelayProbeNetwork = $0020;
  RelayProbeProcessCreation = $0040;
  RelayProbeNotRoot = $0080;
  RelayProbeLibraryLoad = $0100;
  RelayProbeAll = $01FF;

  { The test device's registers (resource 0, 16 bytes): }
  RelayTestRegisterStatus = 0;   { bit 0: the line is asserted; writing 1 clears it }
  RelayTestRegisterData = 4;     { the value raised }
  RelayTestRegisterCount = 8;    { interrupts raised so far }
  RelayTestRegisterBytes = 16;

type
  TAbiDriverMessageHeader = record
    { Bytes of the whole message. }
    Size: LongWord;
    { DriverMessage*. }
    Kind: LongWord;
    Sequence: LongWord;
    { The Sequence this answers; 0 for a message that is no answer. }
    Answers: LongWord;
    { In answers: ErrorNone or an Abi error code. }
    Status: LongInt;
    Reserved: LongWord;
  end;
  PAbiDriverMessageHeader = ^TAbiDriverMessageHeader;

  TAbiDriverHello = record
    Header: TAbiDriverMessageHeader;
    ProtocolMajor: LongWord;
    ProtocolMinor: LongWord;
    OldestMajor: LongWord;
    { DriverCheck*. }
    CheckFlags: LongWord;
    KernelBuild: array[0..31] of Char;
  end;

  TAbiDriverHelloAnswer = record
    Header: TAbiDriverMessageHeader;
    LowestMajor: LongWord;
    HighestMajor: LongWord;
    Minor: LongWord;
    Reserved: LongWord;
    DriverName: array[0..DriverNameLength - 1] of Char;
    DriverVersion: array[0..DriverVersionLength - 1] of Char;
  end;

  { Handles: the device grant. RestartRecordBytes of the last
    instance's record follow the record. }
  TAbiDriverAddDevice = record
    Header: TAbiDriverMessageHeader;
    RelayId: LongWord;
    { How many times the device's driver was restarted. }
    Generation: LongWord;
    RestartRecordBytes: LongWord;
    Reserved: LongWord;
    Identifier: array[0..DriverIdentifierLength - 1] of Char;
  end;

  TAbiDriverStartAnswer = record
    Header: TAbiDriverMessageHeader;
    ClassDeviceCount: LongWord;
    Classes: array[0..DriverMaximumClassDevices - 1] of LongWord;
    Reserved: LongWord;
  end;

  { Handles: the ring section, the event the relay signals (submissions
    waiting), the event the host signals (completions waiting). }
  TAbiDriverSetupStream = record
    Header: TAbiDriverMessageHeader;
    ClassDevice: LongWord;
    Queue: LongWord;
    SectionBytes: LongWord;
    EntryCount: LongWord;
  end;

  TAbiDriverStopDevice = record
    Header: TAbiDriverMessageHeader;
    { DriverStop*. }
    Reason: LongWord;
    Reserved: LongWord;
  end;

  TAbiDriverOpenClient = record
    Header: TAbiDriverMessageHeader;
    ClassDevice: LongWord;
    { Carried in each of the open's requests (TAbiDriverRingEntry.Context). }
    Context: LongWord;
    ProcessId: QWord;
    UserId: LongWord;
    Reserved: LongWord;
  end;

  TAbiDriverReportFailure = record
    Header: TAbiDriverMessageHeader;
    { DriverFailure*. }
    Severity: LongWord;
    Reserved: LongWord;
    Reporter: array[0..DriverNameLength - 1] of Char;
    Text: array[0..DriverTextLength - 1] of Char;
  end;

  { Bytes of the record follow (at most DriverRestartRecordBytes). }
  TAbiDriverSaveRestartRecord = record
    Header: TAbiDriverMessageHeader;
    Bytes: LongWord;
    Reserved: LongWord;
  end;

  TAbiDriverCounters = record
    Header: TAbiDriverMessageHeader;
    Values: array[0..7] of QWord;
  end;

  { One side's index of a ring, on a cache line of its own. }
  TAbiDriverRingIndex = record
    Index: LongWord;
    { Set by the consumer before it waits (on the consumer's line). }
    Sleeping: LongWord;
    Reserved: array[0..13] of LongWord;
  end;

  { The section's first page. The relay writes the fields after the
    indices once, before the host gets the section, and never reads them
    back. }
  TAbiDriverRingHeader = record
    SubmissionProducer: TAbiDriverRingIndex;
    SubmissionConsumer: TAbiDriverRingIndex;
    CompletionProducer: TAbiDriverRingIndex;
    CompletionConsumer: TAbiDriverRingIndex;
    Magic: LongWord;
    MajorVersion: LongWord;
    EntryCount: LongWord;
    EntryBytes: LongWord;
    SubmissionOffset: LongWord;
    CompletionOffset: LongWord;
    PoolOffset: LongWord;
    PoolBytes: LongWord;
  end;
  PAbiDriverRingHeader = ^TAbiDriverRingHeader;

  TAbiDriverRingEntry = record
    { The relay's identifier, unique per ring for the life of the relay. }
    RequestId: QWord;
    { DriverRequest*. }
    Operation: Word;
    { DriverEntry*. }
    Flags: Word;
    { The open it came from (TAbiDriverOpenClient.Context). }
    Context: LongWord;
    { When the request's class watchdog calls it a hang, in milliseconds
      since boot; 0 for none. }
    Deadline: QWord;
    Offset: QWord;
    { Control requests: the code. }
    Code: QWord;
    { Submissions: the control argument; completions: the information
      value (bytes moved, the control result). }
    Value: Int64;
    { Completions: ErrorNone or an Abi error code. }
    Status: LongInt;
    { The data, in the transfer pool. }
    BufferOffset: LongWord;
    BufferLength: LongWord;
    Reserved: LongWord;
  end;
  PAbiDriverRingEntry = ^TAbiDriverRingEntry;

  TAbiGrantResource = record
    { GrantResource*. }
    Kind: LongWord;
    Flags: LongWord;
    Length: QWord;
  end;

  TAbiGrantDescription = record
    Size: LongWord;
    ResourceCount: LongWord;
    Identifier: array[0..DriverIdentifierLength - 1] of Char;
    Resources: array[0..GrantMaximumResources - 1] of TAbiGrantResource;
  end;

  TAbiGrantInterrupt = record
    Size: LongWord;
    Index: LongWord;
    Flags: LongWord;
    Reserved: LongWord;
  end;

  TAbiGrantMemoryAccess = record
    Size: LongWord;
    Index: LongWord;
    Offset: QWord;
    { 1, 2 or 4. }
    Width: LongWord;
    Reserved: LongWord;
    Value: QWord;
  end;

  TAbiInterruptState = record
    Size: LongWord;
    Reserved: LongWord;
    Count: QWord;
  end;

  TAbiDriverServiceMessage = record
    Header: TAbiDriverMessageHeader;
    RelayId: LongWord;
    { DriverServiceStartHost: how many times it was started before. }
    Attempt: LongWord;
    { DriverServiceStartHost: DriverCheck* (the host runs with the page
      heap when DriverCheckHeap is set). }
    CheckFlags: LongWord;
    Reserved: LongWord;
    { DriverServiceHostStarted: the host's process. }
    ProcessId: QWord;
    DriverName: array[0..DriverNameLength - 1] of Char;
    { The driver library, under /lib/drivers. }
    LibraryName: array[0..DriverNameLength - 1] of Char;
    { The memory limit for the host's job. }
    MemoryLimit: QWord;
  end;

  TAbiRelayStatus = record
    RelayId: LongWord;
    { RelayState*. }
    State: LongWord;
    Generation: LongWord;
    Restarts: LongWord;
    HostProcessId: QWord;
    Submitted: QWord;
    Completed: QWord;
    Cancelled: QWord;
    Abandoned: QWord;
    Replayed: QWord;
    Violations: QWord;
    DeadlinesMissed: QWord;
    Interrupts: QWord;
    TraceOn: LongWord;
    Reserved: LongWord;
    DriverName: array[0..DriverNameLength - 1] of Char;
    DeviceName: array[0..DriverNameLength - 1] of Char;
    Rules: array[0..RelayRulesLength - 1] of Char;
  end;

  TAbiRelayList = record
    Count: LongWord;
    Reserved: LongWord;
    Relays: array[0..RelayMaximumListed - 1] of TAbiRelayStatus;
  end;

  TAbiRelayCommand = record
    RelayId: LongWord;
    { ControlRelayTrace: 1 on, 0 off. }
    Value: LongWord;
    { ControlRelayInject: rules as for driver.inject= (empty: none). }
    Rules: array[0..RelayRulesLength - 1] of Char;
  end;

  TAbiRelayTraceEntry = record
    { Microseconds since boot. }
    Time: QWord;
    { RelayTrace*. }
    Kind: LongWord;
    { A message kind, an operation, an interrupt's resource. }
    Detail: LongWord;
    RequestId: QWord;
    Value: Int64;
    Status: LongInt;
    Length: LongWord;
  end;

  TAbiRelayTraceRead = record
    RelayId: LongWord;
    { In: the first entry wanted (0: the oldest kept); out: the next. }
    Next: LongWord;
    Count: LongWord;
    { Entries overwritten before they were read. }
    Lost: LongWord;
    Entries: array[0..RelayTraceReadEntries - 1] of TAbiRelayTraceEntry;
  end;

  TAbiRelayClassStatistics = record
    Generation: LongWord;
    { RelayState*. }
    State: LongWord;
    Submitted: QWord;
    Completed: QWord;
    Cancelled: QWord;
    Abandoned: QWord;
    Replayed: QWord;
    Restarts: QWord;
  end;
