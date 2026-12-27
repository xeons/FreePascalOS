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
  Kernel startup.

  The loader jumps to KernelEntryPoint with interrupts disabled, running on
  the boot stack with the loader's page tables. Initialization then runs in
  two phases:

    Phase 0 runs on the boot processor before any other thread exists, with
    interrupts disabled. It brings up debug output, the processor tables,
    memory management, the object and process managers, the HAL and the
    scheduler. At the end, the boot code becomes the idle thread.

    Phase 1 runs in its own system thread with interrupts and preemption
    enabled, so it can sleep and wait. It finishes initialization that
    needs a working scheduler and then runs the kernel self tests.
}
unit Kernel.Startup;

{$mode objfpc}

interface

uses
  Boot.Information;

procedure KernelEntryPoint(BootInformation: PBootInformation);

implementation

uses
  {$ifdef CPUX86_64}
  Iommu.Startup,
  Kernel.Arch.MachineChecks,
  {$endif}
  Kernel.RuntimeChecks,
  Io.DeviceManager,
  Modules.Loader,
  Modules.Requests,
  Abi.SystemCalls,
  Kernel.IdleStates,
  Io.AcpiPower,
  Power.PerformanceStates,
  Power.Platform,
  Kernel.BroadcastSelfTest,
  Kernel.AudioRegistrationTest,
  Kernel.BroadcastTimer,
  Kernel.ClockWatchdog,
  Firmware.Acpi,
  Firmware.BootFacts,
  Firmware.UefiRuntime,
  Firmware.SystemResources,
  Firmware.Capsules,
  Drivers.FirmwareUpdateDevices,
  Objects.Events,
  Objects.Semaphores,
  Objects.Timers,
  Objects.Sections,
  Processes.Channels,
  Processes.LocalSockets,
  Drivers.Displays,
  Memory.Layout,
  Boot.ProgressMarks,
  Memory.PhysicalPages,
  Memory.Arch.PageTables,
  Memory.VirtualRanges,
  Memory.KernelHeap,
  Memory.DeviceMapping,
  Hal.Platform,
  Kernel.Arch.Cpu,
  Kernel.Arch.PriorityLevel,
  Kernel.Arch.Processor,
  Kernel.PriorityLevel,
  Kernel.Threads,
  Kernel.Scheduler,
  Kernel.DeferredCalls,
  Kernel.Clock,
  Kernel.Options,
  Kernel.Random,
  Kernel.Panic,
  Kernel.SelfTest,
  Kernel.MemorySelfTest,
  Kernel.ObjectNamespaceSelfTest,
  Kernel.EventDescriptorSelfTest,
  Kernel.SynchronizationSelfTest,
  Kernel.HeldInterruptSelfTest,
  Kernel.SchedulerLatencySelfTest,
  Kernel.ProcessorTopology,
  Power.HardwareFeedback,
  Kernel.ProcessorIsolation,
  Kernel.RealTimePolicy,
  Kernel.PriorityInheritanceSelfTest,
  Kernel.ClockSelfTest,
  Kernel.BoundedRequestSelfTest,
  Kernel.BoundedRequestStressTest,
  Kernel.HeapCheckTest,
  Kernel.ProtectionSelfTest,
  Kernel.ProtectionFaultTest,
  Kernel.Arch.ProcessorProtection,
  Memory.BootDataReclaim,
  Kernel.SecondaryProcessors,
  Kernel.FileSystemTest,
  Kernel.FileSystemWriteTest,
  Kernel.SharedFolderSelfTest,
  Runtime.Checksums,
  Objects.Manager,
  Objects.Mutexes,
  Io.Startup,
  Io.BootLogFile,
  Network.Startup,
  Network.LogStreaming,
  Network.FallbackAddress,
  Kernel.NetworkShell,
  Kernel.NetworkSelfTest,
  Kernel.NetworkHardeningSelfTest,
  Io.BlockCache,
  Memory.Pressure,
  Io.AudioOutput,
  Io.AudioInput,
  Io.AcpiNamespace,
  Io.AcpiBus,
  Io.AcpiEvents,
  Processes.Shutdown,
  Kernel.DebugShell,
  FileSystem.Files,
  FileSystem.Watches,
  Io.DriverStartup,
  Processes.Process,
  Processes.Thread,
  Processes.ThreadReaper,
  Kernel.Events,
  Processes.SystemCalls,
  Processes.Termination,
  Processes.TerminalSignals,
  Processes.Init,
  Io.Console,
  Io.TerminalSignals,
  Io.Manager,
  Io.BoundedRequests,
  Io.DeviceFiles,
  Kernel.IoSelfTest,
  Kernel.WatchdogSelfTest,
  Kernel.PanicTest,
  Kernel.StackTraceSelfTest,
  Kernel.RandomSelfTest,
  Kernel.SignalSelfTest,
  Kernel.Arch.PlatformSelfTest,
  Kernel.Timers,
  Processes.ImageSections,
  Processes.MappedFiles,
  Processes.MappedFileChanges,
  Processes.MappedFileMappings,
  Processes.MappedFileEviction,
  Kernel.MappedFileSelfTest,
  Processes.VirtualMemory,
  Processes.HangWatch,
  Drivers.MemoryDevices,
  Drivers.UserLogDevice,
  Drivers.ConsoleDevice,
  Drivers.PseudoTerminalDevices,
  Drivers.DiskStatistics,
  Drivers.RamDisk,
  Modules.BootSet,
  Io.Pipes,
  Io.HardwareErrorRecords,
  Io.HardwareErrorService,
  Io.GenericErrorSources,
  Io.ErrorRecordStore,
  Io.ErrorInjection,
  Io.PciErrorReporting,
  Debug.Output,
  Debug.FramebufferConsole,
  SystemVersion,
  Relay.Devices,
  Relay.TestDevice,
  Relay.VirtualHidSensor,
  Modules.ProtectionKeys;

const
  KernelName = 'FreePascalOS';
  PhaseOneThreadPriority = DefaultThreadPriority + 4;
  { Above every user thread, boosts included (Kernel.PriorityBoosts):
    relieving memory pressure must never wait for the program causing
    it. }
  MemoryPressureThreadPriority = 17;

procedure ValidateBootInformation(BootInformation: PBootInformation);
begin
  if BootInformation^.Signature <> BootInformationSignature then
    KernelPanicWithCode(PanicInvalidBootInformation,
      'boot information signature does not match',
      BootInformation^.Signature, BootInformationSignature, 0, 0);

  if BootInformation^.Version <> BootInformationVersion then
    KernelPanicWithCode(PanicInvalidBootInformation,
      'boot information was written by an incompatible loader',
      BootInformation^.Version, BootInformationVersion, 0, 0);
end;

procedure ExitEmulatorAfterPanic;
begin
  HalExitEmulator(EmulatorExitPanic);
end;

procedure ApplyKernelOptions(BootInformation: PBootInformation);
begin
  InitializeKernelOptions(BootInformation^);
  if KernelOptionIsSet(OptionTestExit) then
    SetPanicHook(@ExitEmulatorAfterPanic);
end;

procedure WriteBanner;
begin
  DebugBeginMessage;
  DebugSetColor(ColorWhite);
  DebugWrite(KernelName);
  DebugWrite(' ');
  DebugWrite(SystemVersionText);
  DebugResetColor;
  DebugWriteLine(' - kernel starting');
  if KernelCommandLine^ <> #0 then
  begin
    DebugWrite('Options: ');
    DebugWriteLine(KernelCommandLine);
  end;
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure WriteBootSummary(BootInformation: PBootInformation);
begin
  DebugBeginMessage;
  DebugWriteTag('boot');
  DebugWrite('Kernel image ');
  DebugWriteSize(BootInformation^.KernelImage.SizeInBytes);
  DebugWrite(' at ');
  DebugWriteAddress(BootInformation^.KernelImage.VirtualBase);
  DebugWrite(', ');
  DebugWriteDecimal(BootInformation^.MemoryRegionCount);
  DebugWriteLine(' memory map regions');

  if FramebufferConsoleIsAvailable then
  begin
    DebugWriteTag('boot');
    DebugWrite('Framebuffer console ');
    DebugWriteDecimal(ConsoleColumnCount);
    DebugWrite(' x ');
    DebugWriteDecimal(ConsoleRowCount);
    DebugWrite(' characters (');
    DebugWriteDecimal(BootInformation^.Framebuffer.Width);
    DebugWrite(' x ');
    DebugWriteDecimal(BootInformation^.Framebuffer.Height);
    DebugWriteLine(' pixels)');
  end;
  DebugEndMessage;
end;

{ The console's framebuffer mapped again write-combined: through the
  physical memory window it has the memory type the firmware set (on
  the Framework Laptop 16, whose framebuffer is in the discrete GPU's
  memory, uncached: every log line's scroll rewrote 16 MiB in 52 ms,
  with the log lock held at the highest level, so a boot spent most of
  its time drawing and kept interrupts out for as long). }
procedure MapConsoleWriteCombined(PhysicalBase: QWord);
var
  Bytes: QWord;
begin
  Bytes := ConsoleFramebufferBytes;
  if (Bytes = 0) or (PhysicalBase = 0) then
    Exit;
  MoveConsoleFramebuffer(MapDeviceMemoryWriteCombined(PhysicalBase, Bytes));
end;

procedure InitializeMemoryManagement(BootInformation: PBootInformation);
begin
  InitializePhysicalMemory(BootInformation^);
  InitializeKernelPageTables;
  RemoveBootIdentityMapping;
  InitializeVirtualRanges;
  InitializeKernelHeap;
  { The console scrolls in ordinary memory from now on. }
  if FramebufferShadowSize > 0 then
    StartFramebufferShadow(PLongWord(AllocateKernelMemory(FramebufferShadowSize)));
  MapConsoleWriteCombined(BootInformation^.Framebuffer.PhysicalBase);
  WritePhysicalMemorySummary;
end;

procedure InitializeExecutiveServices;
begin
  InitializeObjectManager;
  InitializeProcessManager;
  InitializeThreadManager;
  InitializeFileObjects;
  InitializeWatches;
  InitializeImageSections;
  InitializeMappedFiles;
  InitializeMappedFileChanges;
  InitializeMappedFileMappings;
  InitializeMappedFileEviction;
  InitializeVirtualMemory;
  InitializeTerminalSignals;
  InitializeConsole;
  InitializeIoManager;
  { Before any driver starts (or Bluetooth's thread) registers sound. }
  InitializeAudioRegistration;
  InitializeBoundedRequests;
  InitializeDeviceFiles;
  InitializeMemoryDevices;
  InitializeUserLogDevice;
  InitializeConsoleDevice;
  { The module loader and /dev/modules; modules load once the system
    volume is there (Processes.Init). }
  InitializeModuleLoader;
  InitializeModuleRequests;
  InitializePseudoTerminalDevices;
  InitializePipes;
  InitializeEventObjects;
  InitializeSemaphoreObjects;
  InitializeMutexObjects;
  InitializeTimerObjects;
  InitializeSectionObjects;
  InitializeChannels;
  InitializeLocalSockets;
  InitializeSystemCalls;
end;

procedure RunIdleLoop; noreturn;
begin
  while True do
  begin
    { Exited threads are released by the reaper, which may wait. }
    WakeThreadReaperIfNeeded;
    { A thread this processor may run can be left in another's queue
      when that queue's lock was taken just as it looked: it looks again
      rather than halting. }
    if IdleProcessorFoundWork then
      Continue;
    { Checks again with interrupts off and waits for the next interrupt
      in the same step (Kernel.IdleStates). If it made a thread ready,
      the dispatch interrupt switches to it. }
    IdleProcessor;
  end;
end;

var
  { Set as the first program starts. A press before that is one the
    embedded controller kept from switching the machine on (the
    Framework's sends it as a query once ACPI events are on); on Linux it
    becomes a key press nobody reads yet, so it is dropped. }
  PowerButtonArmed: Boolean = False;

{ The power policy: the power button powers off. Only S5 can be
  entered, so the sleep button only says so. }
procedure HandlePowerEvent(Event: TPowerEvent);
begin
  case Event of
    PowerEventPowerButton:
      if PowerButtonArmed then
        RequestShutdown(PowerActionOff)
      else
      begin
        DebugBeginMessage;
        DebugWriteTag('power');
        DebugWriteLine('the power button was pressed before start-up ended: left alone');
        DebugEndMessage;
      end;
    PowerEventSleepButton:
      begin
        DebugBeginMessage;
        DebugWriteTag('power');
        DebugWriteLine('sleeping is not supported; the sleep button does nothing');
        DebugEndMessage;
      end;
  end;
end;

{ ACPI events (buttons, GPEs), handled by a thread that runs AML. }
procedure StartAcpiEvents;
const
  EventStackSize = 256 * 1024;
begin
  if InitializeAcpiEvents(@HandlePowerEvent) then
    CreateSystemThread(@RunAcpiEvents, nil, PhaseOneThreadPriority, 'AcpiEvents', False, EventStackSize);
end;

{ The AML interpreter recurses as the AML nests: it runs on a thread
  with a large stack, waited for. }
procedure LoadAcpiNamespaceOnLargeStack;
const
  InterpreterStackSize = 256 * 1024;
var
  Thread: PThread;
begin
  Thread := CreateSystemThread(@LoadAcpiNamespace, nil, PhaseOneThreadPriority, 'AcpiInterpreter', True,
    InterpreterStackSize);
  if Thread = nil then
    Exit;
  WaitForEvent(Thread^.ExitEvent);
  DereferenceObject(Thread);
end;

procedure RunCreateAcpiDeviceNodes(Context: Pointer);
begin
  CreateAcpiDeviceNodes;
end;

{ The ACPI devices as device nodes (Io.AcpiBus), on a large stack too:
  root bridges' _BBN and companions' _DEP may be methods, and the
  drivers of the buses' service bind as the nodes are offered. }
procedure CreateAcpiDeviceNodesOnLargeStack;
const
  NodeStackSize = 256 * 1024;
var
  Thread: PThread;
begin
  if not AcpiNamespaceIsLoaded then
    Exit;
  Thread := CreateSystemThread(@RunCreateAcpiDeviceNodes, nil, PhaseOneThreadPriority, 'AcpiDevices', True,
    NodeStackSize);
  if Thread = nil then
    Exit;
  WaitForEvent(Thread^.ExitEvent);
  DereferenceObject(Thread);
end;

{ The mixer and the capture thread, only where there are outputs and
  inputs: a thread that ended at once would free its stack under the
  self tests' feet. }
{ The audio mixer and capture threads feed and drain the devices every
  period: real-time, first in first out (Kernel.RealTimePolicy), above
  every program's threads; the real-time safety net still keeps a
  runaway one from taking a whole processor. }
procedure StartRealTimeAudioThread(Routine: TThreadStartRoutine; Name: PChar);
const
  AudioRealTimePriority = 24;
var
  Thread: PThread;
begin
  Thread := CreateSystemThread(Routine, nil, PhaseOneThreadPriority, Name, True);
  if Thread = nil then
    KernelPanicWithCode(PanicInitializationFailed, 'could not create an audio thread', 0, 0, 0, 0);
  SetThreadSchedulingPolicy(@Thread^.ControlBlock, PolicyFirstInFirstOut, AudioRealTimePriority, 0, 0, 0);
  DereferenceObject(Thread);
end;

procedure StartAudioThread(Kind: TAudioThreadKind);
begin
  case Kind of
    AudioThreadMixer: StartRealTimeAudioThread(@RunAudioMixer, 'AudioMixer');
    AudioThreadCapture: StartRealTimeAudioThread(@RunAudioCapture, 'AudioCapture');
  end;
end;

{ Now for the outputs and inputs there are, later as more register. }
procedure StartAudioThreads;
begin
  SetAudioThreadStarter(@StartAudioThread);
end;

procedure SystemInitializationPhaseOne(Context: Pointer);
var
  InitialProgramExitCode: LongInt;
  OptionValue: array[0..63] of Char;
begin
  DebugWriteTag('init');
  DebugWriteLine('Phase 1 started');

  StartThreadReaper;
  { The thread that turns what the machine check handler and the
    interrupts queued into records. }
  StartHardwareErrorService;
  {$ifdef CPUX86_64}
  StartMachineCheckService;
  {$endif}
  { The firmware's error interfaces (APEI): its error sources, the
    previous boot's errors (the boot error region and the kernel's own
    records in the error record store), error injection (einj=on). }
  StartGenericErrorSources;
  ReadBootErrorRegion;
  StartErrorRecordStore;
  StartErrorInjection;
  InitializePlatformTables(PBootInformation(Context)^);
  { The platform's timer (the HPET's comparator), now that its interrupt
    can be routed: the broadcast timer of deep idle states, before the
    other processors may enter them. }
  HalStartPlatformTimers;
  StartBroadcastDevice;
  StartClockWatchdog;
  { With the firmware's processor list read, the processors start before
    the drivers, so device interrupts can go to all of them. }
  { The memory nodes, and where the boot processor sits; each of the
    others describes itself as it starts (Kernel.ProcessorTopology). }
  InitializeProcessorTopology;
  InitializeProcessorIsolation;
  DescribeThisProcessor(0);
  { pks=on: what a switch costs here, before the others start. }
  MeasureProtectionKeySwitches;
  StartSecondaryProcessors(@RunIdleLoop);
  WriteProcessorTopology;
  RunEarlyKernelSelfTests;
  InitializeBuses;
  {$ifdef CPUX86_64}
  { DMA remapping, with the PCI functions known and before any driver
    gives a device an address (Io.DmaRemapping). }
  StartIommu;
  {$endif}
  { Bridges, a PCI watchdog, RP1: what needs only the buses (and, for
    DMA, the IOMMU above). }
  StartBusDrivers;
  LoadAcpiNamespaceOnLargeStack;
  { PCI Express error reporting and containment, where the host
    bridges' _OSC lets the kernel have them. }
  StartPciErrorReporting;
  { The namespace's devices as device nodes, bound by the drivers that
    need only the buses (the embedded controller, batteries, buttons,
    thermal zones...) before the threads that use them start. }
  CreateAcpiDeviceNodesOnLargeStack;
  { Hardware P-states where the processor has them (before ACPI's
    performance states are looked at). }
  StartHardwarePStates;
  { Hybrid processors' capacities as the hardware revises them. }
  StartHardwareFeedbackWatch;
  { Thermal zones, batteries and _CST's idle states, read on a thread of
    their own. }
  StartAcpiPower;
  { User-mode drivers before the buses: the driver index (dual-mode
    drivers' modes), the driver service's port and /dev/relays, so a USB
    interface found at boot can be bound to a relay that waits for its
    driver. }
  InitializeUserModeDrivers;
  InitializeIoSystem;
  { The kernel log in a file on the system volume, once the disks have
    it (bootlog=). }
  StartBootLogFile;
  { The network adapters registered with the drivers above. }
  StartNetworking;
  { Diagnostics over the network (netlog, netshell, netaddr, netdhcp). }
  StartNetworkLog;
  StartNetworkShell;
  StartFallbackAddressing(NetworkLogIsWanted or NetworkShellIsWanted);
  InitializeDisplays(PBootInformation(Context)^.Framebuffer);
  { Every device tree node, PCI function, USB device and interface with
    its driver, or why it has none. }
  WriteDeviceList(DeviceBusDeviceTree);
  WriteDeviceList(DeviceBusPci);
  WriteDeviceList(DeviceBusUsb);
  WriteDeviceList(DeviceBusAcpi);
  WriteDeviceList(DeviceBusI2c);
  WriteDeviceList(DeviceBusSubFunction);
  StartAcpiEvents;
  { The lid, the AC adapter, ACPI's backlight and a Framework laptop's
    embedded controller (Power.Platform). }
  StartPlatform;
  if CreateSystemThread(@RunBlockCacheWriter, nil, PhaseOneThreadPriority, 'CacheWriter', False) = nil then
    KernelPanicWithCode(PanicInitializationFailed, 'could not create the cache writer', 0, 0, 0, 0);
  if CreateSystemThread(@RunMemoryPressureWatcher, nil, MemoryPressureThreadPriority, 'MemoryPressure', False) = nil then
    KernelPanicWithCode(PanicInitializationFailed, 'could not create the memory pressure thread', 0, 0, 0, 0);
  { Drivers' own threads: one per xHCI controller (each ends with its
    driver's stop). }
  RunDriverStartup(DriverStageThreads);
  StartAudioThreads;
  RunAudioRegistrationTestIfAsked;
  StartTerminalSignalHandler;
  StartHangWatch;
  RunPanicTestIfAsked;

  RunKernelSelfTests;
  RunBroadcastSelfTest;
  RunMemorySelfTests;
  RunSynchronizationSelfTests;
  RunHeldInterruptSelfTest;
  RunObjectNamespaceSelfTests;
  RunEventDescriptorSelfTests;
  RunSchedulerLatencySelfTests;
  RunPriorityInheritanceSelfTests;
  RunClockSelfTests;
  RunStackTraceSelfTest;
  RunRandomSelfTest;
  RunSignalSelfTest;
  RunPlatformSelfTest;
  RunHeapCheckSelfTest;
  RunProtectionSelfTests;
  RunProtectionFaultTest;
  RunIoSelfTests;
  RunBoundedRequestSelfTests;
  RunBoundedRequestStressTest;
  RunWatchdogSelfTest;
  RunNetworkSelfTests;
  RunNetworkHardeningSelfTests;
  RunFileSystemSelfTests;
  RunMappedFileSelfTest;
  { Only when asked: the write tests change the test volumes, and end
    journaled ones with a simulated crash that leaves them read-only. }
  if KernelOptionIsSet(OptionFileSystemWriteTests) then
    RunFileSystemWriteTests;
  { sharedfolder.selftest=TAG: the 9P share's extended attributes and
    cache modes, in a thread of its own (its transport is a module
    loaded later). }
  StartSharedFolderSelfTestIfAsked;
  { The relay test device when asked (driver.test=on), the virtual USB
    devices of the user-mode USB drivers' tests (driver.test=usb-virtual),
    the virtual HID sensor hub (driver.test=hid-virtual). }
  StartRelayTestDeviceIfAsked;
  RunDriverStartup(DriverStageTestDevices);
  StartVirtualHidSensorIfAsked;
  { Start-up is done with the boot information (Context): its pages go
    back to the allocator. }
  ReclaimBootData(PBootInformation(Context));
  WriteBlockCacheSummary;
  WriteDiskStatistics;

  WriteKernelHeapSummary;
  WriteObjectManagerSummary;
  WritePhysicalMemorySummary;

  DebugBeginMessage;
  DebugWriteTag('init');
  DebugWrite('System ready after ');
  DebugWriteDecimal(UptimeMilliseconds);
  DebugWrite(' ms, ');
  DebugWriteDecimal(ContextSwitchCount);
  DebugWriteLine(' context switches so far');
  DebugEndMessage;

  PowerButtonArmed := True;
  if KernelOptionIsSet(OptionKernelShell) then
    RunDebugShell;

  InitialProgramExitCode := RunInitialProgram;
  { Shutting down ended the programs: the shutdown thread finishes. }
  if ShutdownIsInProgress then
    Exit;
  if InitialProgramExitCode <> InitialProgramNotStarted then
  begin
    { Everything the user programs used should have been given back. The
      last thread may still be finishing; give it a moment and free it. }
    SleepMilliseconds(50);
    ReapTerminatedThreads;
    WriteDiskStatistics;
    WriteKernelHeapSummary;
    WriteObjectManagerSummary;
    WritePhysicalMemorySummary;
  end;

  if KernelOptionIsSet(OptionTestExit) then
  begin
    { Leave the disks clean (journals empty) for the host's checks. }
    SyncAllVolumes;
    WriteKeyboardSummary;
    { Without a system disk no program runs; that is only a failure if a
      test program was asked for. }
    if (InitialProgramExitCode = 0) or
       ((InitialProgramExitCode = InitialProgramNotStarted) and
        not GetKernelOptionValue('init', @OptionValue[0], SizeOf(OptionValue))) then
      HalExitEmulator(EmulatorExitSuccess)
    else
      HalExitEmulator(EmulatorExitTestFailure);
  end;
end;

procedure StartPhaseOne(BootInformation: PBootInformation);
var
  PhaseOneThread: PThread;
begin
  PhaseOneThread := CreateSystemThread(@SystemInitializationPhaseOne, BootInformation,
    PhaseOneThreadPriority, 'Phase1Init', False);
  if PhaseOneThread = nil then
    KernelPanicWithCode(PanicInitializationFailed, 'could not create the phase 1 thread', 0, 0, 0, 0);
end;

{ A boot progress mark (Boot.ProgressMarks): what shows where a machine
  stopped before the console's first line. }
procedure MarkBootProgress(BootInformation: PBootInformation; Mark: LongWord);
begin
  DrawBootMark(BootInformation^.Framebuffer,
    PByte(PhysicalToVirtual(BootInformation^.Framebuffer.PhysicalBase)), Mark);
end;

procedure KernelEntryPoint(BootInformation: PBootInformation); [public, alias: 'KernelEntry'];
var
  BootStackBase: QWord;
  IdleThread: PThread;
begin
  { The loader left interrupts disabled, and they stay disabled for all of
    phase 0. The priority level starts at PassiveLevel so that ordinary
    spin locks (which raise to DispatchLevel) work as usual. }
  MarkBootProgress(BootInformation, BootMarkKernelEntry);
  ArchSetPriorityLevel(PassiveLevel);
  { The checked build's failed range and overflow checks panic. }
  InstallRuntimeCheckPanic;

  InitializeDebugOutput;
  MarkBootProgress(BootInformation, BootMarkDebugOutput);
  ValidateBootInformation(BootInformation);
  ApplyKernelOptions(BootInformation);
  MarkBootProgress(BootInformation, BootMarkOptionsRead);
  AttachFramebufferConsole(BootInformation^.Framebuffer,
    PhysicalToVirtual(BootInformation^.Framebuffer.PhysicalBase));

  WriteBanner;
  WriteBootSummary(BootInformation);
  InitializeChecksums;

  InitializeBootProcessor;
  WriteProcessorDescription;

  InitializeMemoryManagement(BootInformation);
  InitializeRandom(BootInformation^);
  { SMEP, UMIP, PAN: before the other processors start, which copy the
    boot processor's settings. }
  EnableProcessorProtection;
  RecordBootRamDisk(BootInformation^);
  { The boot set's modules the loader read (linked in InitializeBuses). }
  RecordBootSet(BootInformation^);
  { The memory map, the firmware's framebuffer and SMBIOS, for the
    hardware report once the boot data is gone. }
  KeepBootFacts(BootInformation^);
  { The firmware's runtime services (UEFI variables), mapped 1:1 in an
    address space of their own. }
  InitializeUefiRuntime(BootInformation^);
  { The ESRT's copy, before the boot data pages are reused; capsules. }
  InitializeSystemResources(BootInformation^);
  InitializeCapsules;
  InitializeExecutiveServices;
  InitializeFirmwareUpdateDevices;

  { The HAL looks up its timers in the ACPI tables (the HPET). }
  InitializeAcpi(BootInformation^.AcpiRootPointer);
  InitializeHal;
  HalWriteDescription;
  InitializeIdleStates;
  WriteIdleStates;

  BootStackBase := QWord(PhysicalToVirtual(BootInformation^.BootStackPhysicalBase));
  IdleThread := CreateIdleThreadFromBootContext(BootStackBase,
    BootStackBase + BootInformation^.BootStackSizeInBytes);
  InitializeDeferredCalls;
  InitializeTimers;
  { Hardware error records (docs/architecture/hardware-errors.md): the
    ring, then the boot processor's machine check banks, with what they
    held from before the reset (the others' as they start). }
  InitializeHardwareErrorRecords;
  {$ifdef CPUX86_64}
  InitializeMachineChecks;
  {$endif}
  InitializeScheduler(@IdleThread^.ControlBlock);
  { Caches shrink when memory runs short (deferred calls are ready). }
  InitializeMemoryPressure;

  StartPhaseOne(BootInformation);

  StartSystemClock;
  DebugWriteTag('init');
  DebugWriteLine('Phase 0 complete, enabling interrupts');

  EnableInterrupts;
  RunIdleLoop;
end;

end.
