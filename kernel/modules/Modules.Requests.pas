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
  Loading modules when devices need them (docs/architecture/
  module-loader.md, "Demand loading"): Linux's uevent, modalias and
  modprobe, in the kernel.

  The boot pass (RunModuleBootPass), once the system volume is chosen
  and before the first program starts (Processes.Init), as udev's
  coldplug before the login: /lib/modules/VERSION/modules.index is
  read, every module of class system loaded, then every node is looked
  up in the index and the modules whose rules match it loaded (those
  of class boot too: one the boot set did not bring, Modules.BootSet,
  as udev loads what an initramfs lacked); a module's library modules
  ("depends") are loaded before it; the
  nodes left without a driver that a new driver matches are offered
  again and bound.

  From then on each node a bus offers (Io.DeviceManager's offer hook)
  is queued, and the module thread (ModuleRequests) looks it up the
  same way: a USB device plugged in later brings its class driver's
  module. A module is loaded once; one that fails is not tried again
  for every device (Linux's modprobe would be, and fail the same way).

    driver.builtin-only   no module is loaded at all
    safemode              the boot set and the modules marked safe
                          (input and what it needs, Modules.Manifest)
                          only: no system class module, no other by
                          demand; their devices say DEVICE-DISABLED/
                          SAFE-MODE (the design's "the boot set only; no
                          demand loading except input and the display's
                          firmware framebuffer": the firmware's
                          framebuffer is the kernel's own)
    driver.disable=NAMES  these modules are never loaded (as their
                          drivers never bind)
    driver.last-known-good=on
                          the module the last boot was starting when it
                          stopped (Modules.LastKnownGood) is left out
                          for this boot (DEVICE-DISABLED/LAST-KNOWN-
                          GOOD); without it the module is only named

  Each module is loaded and its devices bound before the next one
  loads, with the last known good record written before each, so a
  machine that stops in a start names the module that stopped it. A
  device that more than one of the pass's modules match waits until the
  last of them is loaded (tried), then is bound by the best ranked of
  their drivers: which driver takes it does not depend on the order the
  modules load in (the record names the last of them).

  /dev/modules: reading it lists the modules (loaded, with their
  address, size and signature, or not), writing "load NAME" loads one
  by name (the drivers command, drivers modules and drivers load),
  "disable NAME" and "enable NAME" disable or enable a driver for the
  rest of this boot (drivers disable and enable, which also keep it in
  driver.disable= for the next boots; the devices are unbound by the
  command, after their impact). Its
  last lines say "safe-mode on" in safe mode and "last-known-good NAME
  disabled" (or "named") when the last boot stopped while NAME was
  starting.
}
unit Modules.Requests;

{$mode objfpc}
{$pointermath on}

interface

{ After the device manager and the I/O manager are up: the offer hook
  and /dev/modules. }
procedure InitializeModuleRequests;
{ Once the system volume is chosen: the boot pass, then the thread for
  the devices that come later. }
procedure RunModuleBootPass;
{ Loads the index's module Name (the debug shell, /dev/modules). }
function LoadModuleByName(Name: PChar): Boolean;
{ Linux's request_module, for what needs a driver no device brought:
  loads the index's module Name now, once the boot pass ran (the
  modules-loaded start stage and later). True if it is loaded (or was
  already); False before the boot pass, under driver.builtin-only or
  if there is no such module, and from a driver's start or with the
  binding lock held (refused: a module's entries register their drivers
  under it). Passive level, no locks held. }
function RequestModule(Name: PChar): Boolean;
{ The index's module Name's file, read into kernel memory (the caller
  frees it); nil if there is no such module or its file cannot be read.
  For a reload (Modules.Unload). }
function ReadIndexModuleImage(Name: PChar; out Size: QWord): PByte;
{ Name was unloaded (Modules.Unload): loadable again. }
procedure NoteModuleUnloaded(Name: PChar);
{ devices rescan's second half (after the hot plug ports): every node
  without a driver looked up in the index again, the modules found
  loaded, and the nodes offered to the drivers there now (as Linux's
  bus rescan probes the unbound devices). Returns how many nodes got a
  driver. Passive level. }
function RescanForDrivers: LongInt;

implementation

uses
  Abi.SystemCalls,
  SystemVersion,
  Runtime.Memory,
  Runtime.Text,
  Memory.KernelHeap,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.Events,
  Kernel.Mutex,
  Kernel.Options,
  Processes.Process,
  Processes.Thread,
  Processes.Paths,
  FileSystem.Types,
  FileSystem.Files,
  Io.Manager,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.DeviceManager,
  Io.ResourceLedger,
  Io.FaultInjection,
  Io.DeviceStopping,
  Io.TextBuffers,
  Io.DriverStartup,
  Modules.Manifest,
  Modules.Lifetime,
  Modules.Loader,
  Modules.Unload,
  Modules.LastKnownGood,
  Debug.Output;

var
  { The last change's outcome (/dev/modules' last line). }
  LastResult: array[0..255] of Char;

const
  ModulesDirectory = '/lib/modules/' + SystemVersionText + '/';
  IndexName = 'modules.index';
  MaximumIndexBytes = 1024 * 1024;
  MaximumModuleBytes = 64 * 1024 * 1024;
  QueueLength = 256;
  RequestThreadPriority = 8;
  BuiltinOnlyOption = 'driver.builtin-only';
  SafeModeOption = 'safemode';
  DisableOption = 'driver.disable';
  DisableListLength = 256;
  ModuleListTextCapacity = 16384;
  MaximumIndexModules = 512;
  NoNode = High(QWord);

type
  TModuleState = (ModuleStateAvailable, ModuleStateLoaded, ModuleStateFailed, ModuleStateDisabled);

var
  IndexText: PChar;
  Index: TModuleList;
  IndexRead: Boolean;
  { One per index module. }
  States: array[0..MaximumIndexModules - 1] of TModuleState;
  { A disabled module's stand-in driver (RegisterDisabledStandIn). }
  StandInRegistered: array[0..MaximumIndexModules - 1] of Boolean;
  IndexLock: TMutex;
  QueueLock: TSpinLock;
  Queue: array[0..QueueLength - 1] of QWord;
  QueueHead: LongInt;
  QueueCount: LongInt;
  QueueOverflowed: Boolean;
  QueueReady: Boolean;
  RequestsWaiting: TEvent;
  BootPassDone: Boolean;
  DisableList: array[0..DisableListLength - 1] of Char;
  SafeMode: Boolean;
  { The modules a pass wants loaded, in the order wanted (the index lock
    held while it fills). }
  Wanted: array[0..MaximumIndexModules - 1] of Boolean;
  WantedOrder: array[0..MaximumIndexModules - 1] of LongInt;
  WantedCount: LongInt;
  { Wanted by this pass and not loaded yet (tried): a node one of these
    matches is not offered to the drivers there are until it has been
    (NodeAwaitsWantedModule). }
  Pending: array[0..MaximumIndexModules - 1] of Boolean;
  { OfferToNewDrivers left a node for a pending module: a module that
    then fails to load still offers it. }
  NodesDeferred: Boolean;
  { A disabled module's stand-in registered while collecting: the nodes
    are offered again to say so. }
  StandInsAdded: Boolean;
  { What last known good found (/dev/modules says it). }
  LastStarting: array[0..LastKnownGoodNameLength - 1] of Char;
  LastStartingDisabled: Boolean;

procedure Say(Text: PChar; Detail: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('modules');
  DebugWrite(Text);
  if Detail <> nil then
    DebugWrite(Detail);
  DebugWriteLine('');
  DebugEndMessage;
end;

{ True if Name is one of driver.disable='s comma separated names. }
function NameIsDisabled(Name: PChar): Boolean;
var
  Start: LongInt;
  Position: LongInt;
  Length: LongInt;
begin
  Length := LongInt(TextLength(Name));
  Start := 0;
  while DisableList[Start] <> #0 do
  begin
    Position := 0;
    while (Position < Length) and (DisableList[Start + Position] = Name[Position]) do
      Inc(Position);
    if (Position = Length) and ((DisableList[Start + Position] = ',') or (DisableList[Start + Position] = #0)) then
      Exit(True);
    while (DisableList[Start] <> ',') and (DisableList[Start] <> #0) do
      Inc(Start);
    if DisableList[Start] = ',' then
      Inc(Start);
  end;
  Result := False;
end;

{ The file Name of the modules' folder in kernel memory; nil if it is
  not there. }
function ReadModuleFile(Name: PChar; Limit: QWord; out Size: QWord): PByte;
var
  RelativePath: array[0..255] of Char;
  KernelPath: array[0..ProcessPathCapacity - 1] of Char;
  OpenedFile: POpenFile;
  Information: TNodeInformation;
  BytesRead: QWord;
begin
  Result := nil;
  Size := 0;
  CopyText(@RelativePath[0], ModulesDirectory, SizeOf(RelativePath));
  AppendText(@RelativePath[0], SizeOf(RelativePath), Name);
  SystemVolumePath(@RelativePath[0], @KernelPath[0], ProcessPathCapacity);
  if OpenPath(@KernelPath[0], OpenedFile) <> StatusSuccess then
    Exit;
  if (GetFileInformation(OpenedFile, Information) = StatusSuccess) and (Information.SizeInBytes > 0) and
     (Information.SizeInBytes <= Limit) then
  begin
    Result := PByte(AllocateKernelMemory(Information.SizeInBytes + 1));
    if Result <> nil then
      if (ReadFromFile(OpenedFile, Result, Information.SizeInBytes, BytesRead) <> StatusSuccess) or
         (BytesRead <> Information.SizeInBytes) then
      begin
        FreeKernelMemory(Result);
        Result := nil;
      end;
    if Result <> nil then
    begin
      Size := Information.SizeInBytes;
      Result[Size] := 0;
    end;
  end;
  CloseFile(OpenedFile);
end;

{ What a failed ReadIndex took, given back (it is tried again by the
  next load by name). }
procedure ForgetIndex;
begin
  FreeKernelMemory(IndexText);
  FreeKernelMemory(Index.Modules);
  FreeKernelMemory(Index.Rules);
  IndexText := nil;
  ZeroMemory(@Index, SizeOf(Index));
end;

function ReadIndex: Boolean; forward;

{ "reindex": the index read again (a driver package was installed). The
  index before is kept in memory, never freed (what was loaded from it
  may point into it); if the new one cannot be read, it stays. }
function ReadIndexAgain: Boolean;
var
  OldIndex: TModuleList;
  OldText: PChar;
begin
  AcquireMutex(IndexLock);
  OldIndex := Index;
  OldText := IndexText;
  Result := False;
  IndexRead := False;
  IndexText := nil;
  ZeroMemory(@Index, SizeOf(Index));
  if ReadIndex then
    Result := True
  else
  begin
    Index := OldIndex;
    IndexText := OldText;
    IndexRead := OldText <> nil;
  end;
  ReleaseMutex(IndexLock);
end;

{ Reads the index (the index lock held). }
function ReadIndex: Boolean;
var
  Size: QWord;
  ModuleCount: LongInt;
  RuleCount: LongInt;
  Status: TModuleListStatus;
  Position: LongInt;
begin
  Result := IndexRead;
  if IndexRead then
    Exit;
  IndexText := PChar(ReadModuleFile(IndexName, MaximumIndexBytes, Size));
  if IndexText = nil then
  begin
    Say('no index, ' + ModulesDirectory + IndexName + ': only the built-in drivers', nil);
    Exit;
  end;
  CountModuleList(IndexText, ModuleCount, RuleCount);
  ZeroMemory(@Index, SizeOf(Index));
  if ModuleCount > MaximumIndexModules then
  begin
    Say('the index lists too many modules', nil);
    ForgetIndex;
    Exit;
  end;
  Index.Modules := AllocateZeroedKernelMemory(SizeOf(TModuleListEntry) * QWord(ModuleCount + 1));
  Index.Rules := AllocateZeroedKernelMemory(SizeOf(TModuleRule) * QWord(RuleCount + 1));
  if (Index.Modules = nil) or (Index.Rules = nil) then
  begin
    ForgetIndex;
    Exit;
  end;
  Index.ModuleCapacity := ModuleCount;
  Index.RuleCapacity := RuleCount;
  Status := ParseModuleList(IndexText, Index);
  if Status <> ModuleListValid then
  begin
    DebugBeginMessage;
    DebugWriteTag('modules');
    DebugWrite('the index cannot be read, line ');
    DebugWriteDecimal(QWord(Index.FailedLine));
    DebugWrite(': ');
    DebugWriteLine(ModuleListStatusText(Status));
    DebugEndMessage;
    ForgetIndex;
    Exit;
  end;
  for Position := 0 to Index.ModuleCount - 1 do
    if NameIsDisabled(Index.Modules[Position].Name) then
      States[Position] := ModuleStateDisabled
    else if ModuleIsLoaded(Index.Modules[Position].Name) then
      States[Position] := ModuleStateLoaded
    else
      States[Position] := ModuleStateAvailable;
  IndexRead := True;
  Result := True;
  DebugBeginMessage;
  DebugWriteTag('modules');
  DebugWrite('index: ');
  DebugWriteDecimal(QWord(Index.ModuleCount));
  DebugWrite(' modules, ');
  DebugWriteDecimal(QWord(Index.RuleCount));
  DebugWriteLine(' rules');
  DebugEndMessage;
end;

{ Loads index module Position (the index lock held). }
const
  { Library modules depending on library modules, at most this deep. }
  MaximumDependencyDepth = 4;

function LoadIndexModuleAtDepth(Position: LongInt; Depth: LongInt): Boolean;
var
  Entry: PModuleListEntry;
  Contents: PByte;
  Size: QWord;
  Status: TModuleLoadStatus;
  FileName: array[0..ModuleNameLength + 8] of Char;
  Dependency: LongInt;
  DependencyPosition: LongInt;
begin
  Entry := @Index.Modules[Position];
  Result := States[Position] = ModuleStateLoaded;
  if States[Position] <> ModuleStateAvailable then
    Exit;
  { The library modules it links against first, as modprobe loads a
    module's dependencies (modules.dep) before it. }
  for Dependency := 0 to Entry^.DependencyCount - 1 do
  begin
    DependencyPosition := FindListModule(Index, Entry^.Depends[Dependency]);
    if (DependencyPosition < 0) or (Depth >= MaximumDependencyDepth) or
       not LoadIndexModuleAtDepth(DependencyPosition, Depth + 1) then
    begin
      Say('a library module it depends on is not there: ', Entry^.Depends[Dependency]);
      States[Position] := ModuleStateFailed;
      Exit;
    end;
  end;
  if Entry^.FileName <> nil then
    CopyText(@FileName[0], Entry^.FileName, SizeOf(FileName))
  else
  begin
    CopyText(@FileName[0], Entry^.Name, SizeOf(FileName));
    AppendText(@FileName[0], SizeOf(FileName), '.fmod');
  end;
  Contents := ReadModuleFile(@FileName[0], MaximumModuleBytes, Size);
  if Contents = nil then
  begin
    Say('cannot read ' + ModulesDirectory, @FileName[0]);
    States[Position] := ModuleStateFailed;
    Exit;
  end;
  Status := LoadModuleFromMemory(Entry^.Name, Contents, Size);
  FreeKernelMemory(Contents);
  Result := (Status = ModuleLoaded) or (Status = ModuleAlreadyLoaded);
  if Result then
    States[Position] := ModuleStateLoaded
  else
    States[Position] := ModuleStateFailed;
end;

{ Position's file name (Name.fmod unless the index names it). }
procedure IndexFileName(Position: LongInt; FileName: PChar; Capacity: PtrUInt);
begin
  if Index.Modules[Position].FileName <> nil then
    CopyText(FileName, Index.Modules[Position].FileName, Capacity)
  else
  begin
    CopyText(FileName, Index.Modules[Position].Name, Capacity);
    AppendText(FileName, Capacity, '.fmod');
  end;
end;

function LoadIndexModule(Position: LongInt): Boolean;
begin
  Result := LoadIndexModuleAtDepth(Position, 0);
end;

procedure OfferToNewDrivers; forward;

{ A module driver.disable= names is never loaded, but a node it would
  have bound says so, as a disabled built-in driver's does: a stand-in
  description with its index rules on Bus, disabled, registers once
  (OfferNodeToNewDrivers then makes the node Disabled, naming it). True
  if it registered now. }
function RegisterDisabledStandIn(Position: LongInt; Bus: LongWord; UsbDevice: Boolean): Boolean;
var
  Driver: PDriverDescription;
  Table: PDeviceMatch;
  Entry: PModuleListEntry;
  Rule: LongInt;
  Count: LongInt;
begin
  Result := False;
  if StandInRegistered[Position] then
    Exit;
  StandInRegistered[Position] := True;
  Entry := @Index.Modules[Position];
  Driver := PDriverDescription(AllocateZeroedKernelMemory(SizeOf(TDriverDescription)));
  Table := PDeviceMatch(AllocateZeroedKernelMemory(SizeOf(TDeviceMatch) * QWord(Entry^.RuleCount + 1)));
  if (Driver = nil) or (Table = nil) then
  begin
    FreeKernelMemory(Driver);
    FreeKernelMemory(Table);
    Exit;
  end;
  Count := 0;
  for Rule := Entry^.FirstRule to Entry^.FirstRule + Entry^.RuleCount - 1 do
    if (Index.Rules[Rule].Match.Bus = Bus) and (Index.Rules[Rule].UsbDevice = UsbDevice) then
    begin
      Table[Count] := Index.Rules[Rule].Match;
      Inc(Count);
    end;
  Table[Count] := EndOfMatches;
  Driver^.Name := Entry^.Name;
  Driver^.Bus := Bus;
  if UsbDevice then
    Driver^.Flags := DriverFlagUsbDevice;
  Driver^.Matches := Table;
  { Registered disabled: driver.disable= names the module, which is its
    name (RegisterDeviceDriver reads the option). A driver of that name
    already there keeps it. }
  if not RegisterLateDeviceDriver(Driver) then
  begin
    FreeKernelMemory(Table);
    FreeKernelMemory(Driver);
    Exit;
  end;
  Result := True;
end;

{ Safe mode leaves Position out (it is not of the boot set's class and
  not marked safe). }
function SafeModeLeavesOut(Position: LongInt): Boolean;
begin
  Result := SafeMode and (Index.Modules[Position].LoadClass <> ModuleLoadBoot) and
    not Index.Modules[Position].SafeMode;
end;

procedure AddWanted(Position: LongInt);
begin
  if Wanted[Position] then
    Exit;
  Wanted[Position] := True;
  Pending[Position] := True;
  WantedOrder[WantedCount] := Position;
  Inc(WantedCount);
end;

{ The index's rule Rule matches Node (the index lock held). }
function RuleMatchesNode(Rule: LongInt; Node: PDeviceNode): Boolean;
var
  Table: array[0..1] of TDeviceMatch;
  Driver: TDriverDescription;
begin
  ZeroMemory(@Driver, SizeOf(Driver));
  Table[0] := Index.Rules[Rule].Match;
  Table[1] := EndOfMatches;
  Driver.Name := Index.Modules[Index.Rules[Rule].Module].Name;
  Driver.Bus := Table[0].Bus;
  if Index.Rules[Rule].UsbDevice then
    Driver.Flags := DriverFlagUsbDevice;
  Driver.Matches := @Table[0];
  Result := DriverMatchesNode(@Driver, Node);
end;

{ A module this pass wants and has not loaded yet matches Node: the
  node waits for it, so that its driver is chosen among all the
  drivers the pass brings for it (by rank, not by which module loaded
  first), as before modules were loaded one at a time and as udev
  loads every module a modalias names before the device is bound by
  the best of them. Takes the index lock. }
function NodeAwaitsWantedModule(Node: PDeviceNode): Boolean;
var
  Rule: LongInt;
begin
  Result := False;
  AcquireMutex(IndexLock);
  for Rule := 0 to Index.RuleCount - 1 do
    if Pending[Index.Rules[Rule].Module] and RuleMatchesNode(Rule, Node) then
    begin
      Result := True;
      Break;
    end;
  ReleaseMutex(IndexLock);
end;

{ Wants the modules whose rules match Node (the index lock held). True
  if one is wanted, or a disabled module's stand-in registered. }
function LoadModulesForNode(Node: PDeviceNode): Boolean;
var
  Rule: LongInt;
  Position: LongInt;
begin
  Result := False;
  for Rule := 0 to Index.RuleCount - 1 do
  begin
    Position := Index.Rules[Rule].Module;
    if ((States[Position] <> ModuleStateAvailable) and (States[Position] <> ModuleStateDisabled)) or
       not (Index.Modules[Position].LoadClass in [ModuleLoadDemand, ModuleLoadBoot]) then
      Continue;
    if not RuleMatchesNode(Rule, Node) then
      Continue;
    if (States[Position] = ModuleStateAvailable) and SafeModeLeavesOut(Position) then
    begin
      { Its devices say so, as a disabled module's do. }
      DisableDriverForThisBoot(Index.Modules[Position].Name, DriverDisabledBySafeMode);
      States[Position] := ModuleStateDisabled;
    end;
    if States[Position] = ModuleStateDisabled then
    begin
      if RegisterDisabledStandIn(Position, Index.Rules[Rule].Match.Bus, Index.Rules[Rule].UsbDevice) then
      begin
        Result := True;
        StandInsAdded := True;
      end;
      Continue;
    end;
    if Wanted[Position] then
      Continue;
    DebugBeginMessage;
    DebugWriteTag('modules');
    DebugWrite(Index.Modules[Position].Name);
    DebugWrite(' for ');
    DebugWrite(@Node^.Location[0]);
    DebugWrite(', ');
    DebugWrite(@Node^.Name[0]);
    DebugWrite(' (rule ');
    DebugWrite(Index.Rules[Rule].Text);
    DebugWriteLine(')');
    DebugEndMessage;
    AddWanted(Position);
    Result := True;
  end;
end;

{ Loads what the pass wanted, one module at a time, each with its
  devices bound before the next, the last known good record written
  before each (the index lock not held: binding starts drivers, and a
  start may ask for a module). True if one was loaded. }
function LoadWanted: Boolean;
var
  Item: LongInt;
  Position: LongInt;
  Loaded: Boolean;
begin
  Result := False;
  Item := 0;
  while Item < WantedCount do
  begin
    Position := WantedOrder[Item];
    Inc(Item);
    RecordModuleStarting(Index.Modules[Position].Name);
    AcquireMutex(IndexLock);
    Loaded := LoadIndexModule(Position);
    Pending[Position] := False;
    ReleaseMutex(IndexLock);
    if Loaded then
      Result := True;
    if Loaded or NodesDeferred then
    begin
      NodesDeferred := False;
      OfferToNewDrivers;
    end;
  end;
  AcquireMutex(IndexLock);
  for Item := 0 to WantedCount - 1 do
  begin
    Wanted[WantedOrder[Item]] := False;
    Pending[WantedOrder[Item]] := False;
  end;
  WantedCount := 0;
  ReleaseMutex(IndexLock);
  if StandInsAdded then
  begin
    StandInsAdded := False;
    OfferToNewDrivers;
  end;
  RecordModulesSettled;
end;

{ The nodes without a driver that a new driver matches are offered
  again; then binding runs. }
{ A node a generic driver holds (the HID driver's fallback rule) and a
  new driver's rule outranks is bound again (phase 3's rebind with no
  driver named: the best match, which may decline and leave it to the
  generic driver again), as Linux's HID bus reprobes what hid-generic
  holds when a driver matching it registers. A generic driver that
  cannot stop keeps it. }
procedure RebindFromGenericDrivers(Ids: PQWord; Count: LongInt);
var
  Position: LongInt;
  Node: PDeviceNode;
  Better: PDriverDescription;
  Action: PAbiDeviceAction;
  Done: Boolean;
begin
  for Position := 0 to Count - 1 do
  begin
    Node := FindDeviceNode(Ids[Position]);
    if (Node = nil) or (Node^.State <> DeviceStateStarted) then
      Continue;
    Better := NewDriverOutrankingGeneric(Node);
    if (Better = nil) or not NodeCanStop(Node) then
      Continue;
    if NodeAwaitsWantedModule(Node) then
    begin
      NodesDeferred := True;
      Continue;
    end;
    Action := PAbiDeviceAction(AllocateZeroedKernelMemory(SizeOf(TAbiDeviceAction)));
    if Action = nil then
      Exit;
    Action^.NodeId := QWord(Node^.Id);
    Action^.Action := DeviceActionRebind;
    Done := (RunDeviceAction(Action^, True) = ErrorNone) and (Action^.Done <> 0);
    FreeKernelMemory(Action);
    DebugBeginMessage;
    DebugWrite('[modules] ');
    DebugWrite(@Node^.Location[0]);
    DebugWrite(': ');
    DebugWrite(Better^.Name);
    if Done then
      DebugWrite(' outranks its generic driver: bound again, now ')
    else
      DebugWrite(' outranks its generic driver: binding it again failed, now ');
    if Node^.Driver <> nil then
      DebugWriteLine(Node^.Driver^.Name)
    else
      DebugWriteLine('no driver');
    DebugEndMessage;
    WriteDeviceNodeLine(Node);
  end;
end;

procedure OfferToNewDrivers;
var
  Ids: PQWord;
  Count: LongInt;
  Position: LongInt;
  Node: PDeviceNode;
begin
  Ids := AllocateKernelMemory(SizeOf(QWord) * MaximumDeviceNodes);
  if Ids = nil then
    Exit;
  LockDeviceTree;
  Count := DeviceNodeCount;
  if Count > MaximumDeviceNodes then
    Count := MaximumDeviceNodes;
  for Position := 0 to Count - 1 do
    Ids[Position] := QWord(DeviceNodeAt(Position)^.Id);
  UnlockDeviceTree;
  RebindFromGenericDrivers(Ids, Count);
  for Position := 0 to Count - 1 do
  begin
    Node := FindDeviceNode(Ids[Position]);
    if (Node <> nil) and (Node^.State = DeviceStateNoDriver) and NodeAwaitsWantedModule(Node) then
    begin
      NodesDeferred := True;
      Ids[Position] := NoNode;
    end
    else if (Node <> nil) and (Node^.State = DeviceStateNoDriver) then
      OfferNodeToNewDrivers(Node)
    else
      Ids[Position] := NoNode;
  end;
  BindDevices;
  { The nodes the new drivers took, offered or claimed with another
    (a USB function's other interfaces): their "[devices]" lines again,
    as the boot list wrote them before the modules were there. }
  for Position := 0 to Count - 1 do
    if Ids[Position] <> NoNode then
    begin
      Node := FindDeviceNode(Ids[Position]);
      if (Node <> nil) and (Node^.State <> DeviceStateNoDriver) then
        WriteDeviceNodeLine(Node);
    end;
  FreeKernelMemory(Ids);
end;

{ Every node looked up (the boot pass, and after a queue overflowed).
  True if a module was loaded. }
function LoadForEveryNode: Boolean;
var
  Ids: PQWord;
  Count: LongInt;
  Position: LongInt;
  Node: PDeviceNode;
begin
  Result := False;
  Ids := AllocateKernelMemory(SizeOf(QWord) * MaximumDeviceNodes);
  if Ids = nil then
    Exit;
  LockDeviceTree;
  Count := DeviceNodeCount;
  if Count > MaximumDeviceNodes then
    Count := MaximumDeviceNodes;
  for Position := 0 to Count - 1 do
    Ids[Position] := QWord(DeviceNodeAt(Position)^.Id);
  UnlockDeviceTree;
  for Position := 0 to Count - 1 do
  begin
    Node := FindDeviceNode(Ids[Position]);
    if (Node <> nil) and (Node^.State <> DeviceStateRemoved) and LoadModulesForNode(Node) then
      Result := True;
  end;
  FreeKernelMemory(Ids);
end;

{ The offer hook: only the queue's spin lock and the event. }
procedure NodeOffered(Node: PDeviceNode);
var
  PreviousLevel: TPriorityLevel;
begin
  if not QueueReady then
    Exit;
  PreviousLevel := AcquireSpinLock(QueueLock);
  if QueueCount < QueueLength then
  begin
    Queue[(QueueHead + QueueCount) mod QueueLength] := QWord(Node^.Id);
    Inc(QueueCount);
  end
  else
    QueueOverflowed := True;
  ReleaseSpinLock(QueueLock, PreviousLevel);
  SignalEvent(RequestsWaiting);
end;

function TakeRequest(out Id: QWord; out Overflowed: Boolean): Boolean;
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(QueueLock);
  Overflowed := QueueOverflowed;
  QueueOverflowed := False;
  Result := QueueCount > 0;
  if Result then
  begin
    Id := Queue[QueueHead];
    QueueHead := (QueueHead + 1) mod QueueLength;
    Dec(QueueCount);
  end
  else
    Id := 0;
  ReleaseSpinLock(QueueLock, PreviousLevel);
end;

procedure RequestThreadMain(Context: Pointer);
var
  Id: QWord;
  Overflowed: Boolean;
  EverOverflowed: Boolean;
  Node: PDeviceNode;
begin
  repeat
    WaitForEvent(RequestsWaiting);
    EverOverflowed := False;
    AcquireMutex(IndexLock);
    { Each take reads and clears the overflow: the one that saw it must
      be remembered, not only the last (which finds the queue empty). }
    while TakeRequest(Id, Overflowed) do
    begin
      if Overflowed then
        EverOverflowed := True;
      Node := FindDeviceNode(Id);
      if Node <> nil then
        LoadModulesForNode(Node);
    end;
    if Overflowed then
      EverOverflowed := True;
    if EverOverflowed then
      LoadForEveryNode;
    ReleaseMutex(IndexLock);
    if (WantedCount > 0) or StandInsAdded then
      LoadWanted;
  until False;
end;

function CountWithoutDriver: LongInt;
var
  Position: LongInt;
begin
  Result := 0;
  LockDeviceTree;
  for Position := 0 to DeviceNodeCount - 1 do
    if DeviceNodeAt(Position)^.State = DeviceStateNoDriver then
      Inc(Result);
  UnlockDeviceTree;
end;

function RescanForDrivers: LongInt;
var
  Before: LongInt;
begin
  Before := CountWithoutDriver;
  AcquireMutex(IndexLock);
  LoadForEveryNode;
  ReleaseMutex(IndexLock);
  if (WantedCount > 0) or StandInsAdded then
    LoadWanted;
  OfferToNewDrivers;
  Result := Before - CountWithoutDriver;
  if Result < 0 then
    Result := 0;
end;

procedure CheckLastKnownGood; forward;

procedure RunModuleBootPass;
const
  MaximumBootRounds = 8;
var
  Position: LongInt;
  Round: LongInt;
  Loaded: Boolean;
begin
  { Once: the first program may be started again. }
  if BootPassDone then
    Exit;
  BootPassDone := True;
  if KernelOptionIsSet(BuiltinOnlyOption) then
  begin
    Say('driver.builtin-only: no modules loaded', nil);
    RunDriverStartup(DriverStageModulesLoaded);
    Exit;
  end;
  AcquireMutex(IndexLock);
  if not ReadIndex then
  begin
    ReleaseMutex(IndexLock);
    RunDriverStartup(DriverStageModulesLoaded);
    Exit;
  end;
  CheckLastKnownGood;
  SafeMode := KernelOptionIsSet(SafeModeOption);
  if SafeMode then
    Say('safe mode: the boot set and the modules marked safe only (input and what it needs)', nil);
  for Position := 0 to Index.ModuleCount - 1 do
    { Class system, and a boot module no rule names that the boot set
      did not bring (i8042: no node of its own names it). Safe mode
      loads no system module. }
    if (((Index.Modules[Position].LoadClass = ModuleLoadSystem) and not SafeMode) or
        ((Index.Modules[Position].LoadClass = ModuleLoadBoot) and (Index.Modules[Position].RuleCount = 0))) and
       (States[Position] = ModuleStateAvailable) then
      AddWanted(Position);
  LoadForEveryNode;
  ReleaseMutex(IndexLock);
  { Until nothing more loads: a controller a module drives makes the
    nodes of the devices on it as it starts (an I2C controller's, an
    SMBus's, a sensor hub's collections), and their modules load in the
    pass too, as Linux's deferred probe and udev's coldplug settle
    before the first program runs. }
  Loaded := LoadWanted;
  Round := 0;
  while Loaded and (Round < MaximumBootRounds) do
  begin
    Inc(Round);
    AcquireMutex(IndexLock);
    LoadForEveryNode;
    ReleaseMutex(IndexLock);
    Loaded := LoadWanted;
  end;
  begin
    QueueReady := True;
    if CreateSystemThread(@RequestThreadMain, nil, RequestThreadPriority, 'ModuleRequests', False) = nil then
      Say('the module request thread could not be started: no modules for devices plugged in later', nil);
    { Nodes offered while the pass ran. }
    SignalEvent(RequestsWaiting);
  end;
  Say('boot pass done', nil);
  RunDriverStartup(DriverStageModulesLoaded);
end;

function RequestModule(Name: PChar): Boolean;
begin
  Result := False;
  if not BootPassDone then
    Exit;
  { From a driver's start (the binding lock held): the module thread
    may hold the index and loader locks and wait for the binding lock
    in an entry registering its drivers, so waiting for either here
    (ModuleIsLoaded takes the loader's) would close the circle. Linux's
    request_module from a probe waits for modprobe the same way, and is
    discouraged for it. }
  if DeviceBindingIsHeldHere then
  begin
    Say('a module asked for while a driver starts (the binding lock held) is not loaded: ', Name);
    Exit;
  end;
  if ModuleIsLoaded(Name) then
    Exit(True);
  Result := LoadModuleByName(Name);
end;

function LoadModuleByName(Name: PChar): Boolean;
var
  Position: LongInt;
begin
  Result := False;
  if KernelOptionIsSet(BuiltinOnlyOption) then
    Exit;
  AcquireMutex(IndexLock);
  if ReadIndex then
  begin
    Position := FindListModule(Index, Name);
    if Position < 0 then
      Say('no module in the index is named ', Name)
    else
    begin
      if States[Position] = ModuleStateFailed then
        States[Position] := ModuleStateAvailable;
      { Disabled at start, enabled since (drivers enable). }
      if (States[Position] = ModuleStateDisabled) and (DriverDisableReason(Name) = DriverNotDisabled) then
        States[Position] := ModuleStateAvailable;
      if States[Position] = ModuleStateAvailable then
      begin
        ReleaseMutex(IndexLock);
        RecordModuleStarting(Name);
        AcquireMutex(IndexLock);
      end;
      Result := LoadIndexModule(Position);
      if not Result and (States[Position] = ModuleStateDisabled) then
        Say('disabled for this boot (driver.disable=, safe mode or last known good): ', Name);
    end;
  end;
  ReleaseMutex(IndexLock);
  if Result then
    OfferToNewDrivers;
  RecordModulesSettled;
end;

{ What the last boot left (the index lock held, the index read): the
  module it was starting when it stopped is named and, with
  driver.last-known-good=on, disabled for this boot. }
procedure CheckLastKnownGood;
var
  Position: LongInt;
begin
  OpenLastKnownGood(@LastStarting[0], SizeOf(LastStarting));
  if LastStarting[0] = #0 then
    Exit;
  Position := FindListModule(Index, @LastStarting[0]);
  LastStartingDisabled := LastKnownGoodDisables and (Position >= 0);
  DebugBeginMessage;
  DebugWriteTag('modules');
  DebugWrite('last known good: the last boot stopped while ');
  DebugWrite(@LastStarting[0]);
  if LastStartingDisabled then
    DebugWriteLine(' was starting: left out for this boot (driver.last-known-good=on)')
  else if Position < 0 then
    DebugWriteLine(' was starting (no such module in the index now)')
  else
    DebugWriteLine(' was starting (driver.last-known-good=on would leave it out for one boot)');
  DebugEndMessage;
  if not LastStartingDisabled then
    Exit;
  DisableDriverForThisBoot(@LastStarting[0], DriverDisabledByLastKnownGood);
  if States[Position] = ModuleStateAvailable then
    States[Position] := ModuleStateDisabled;
end;

{ --- /dev/modules ------------------------------------------------------- }

function StateText(State: TModuleState): PChar;
begin
  case State of
    ModuleStateAvailable: Result := 'available';
    ModuleStateLoaded: Result := 'loaded';
    ModuleStateFailed: Result := 'failed';
  else
    Result := 'disabled';
  end;
end;

procedure WriteModuleList(Text: PChar; Capacity: PtrUInt);
var
  Position: LongInt;
  Info: TLoadedModuleInfo;
  Line: array[0..255] of Char;
  Number: array[0..31] of Char;
begin
  Text[0] := #0;
  for Position := 0 to LoadedModuleCount - 1 do
    if GetLoadedModule(Position, Info) then
    begin
      if Info.State in [ModuleCopyLive, ModuleCopyReplacing] then
        CopyText(@Line[0], 'loaded ', SizeOf(Line))
      else
        CopyText(@Line[0], 'unloaded ', SizeOf(Line));
      AppendText(@Line[0], SizeOf(Line), @Info.Name[0]);
      AppendText(@Line[0], SizeOf(Line), ' ');
      AppendHexText(@Line[0], SizeOf(Line), Info.Base, 16);
      AppendText(@Line[0], SizeOf(Line), ' ');
      AppendDecimalText(@Line[0], SizeOf(Line), Info.Size);
      if Info.Signed then
        AppendText(@Line[0], SizeOf(Line), ' signed ')
      else
        AppendText(@Line[0], SizeOf(Line), ' unsigned ');
      AppendDecimalText(@Line[0], SizeOf(Line), QWord(Info.DriverCount));
      AppendText(@Line[0], SizeOf(Line), ' drivers copy ');
      AppendDecimalText(@Line[0], SizeOf(Line), Info.Copy);
      AppendText(@Line[0], SizeOf(Line), ' ');
      AppendHexText(@Line[0], SizeOf(Line), Info.ImageHash, 16);
      AppendText(@Line[0], SizeOf(Line), ' ');
      AppendText(@Line[0], SizeOf(Line), ModuleCopyStateName(Info.State));
      AppendText(@Line[0], SizeOf(Line), ' references ');
      AppendDecimalText(@Line[0], SizeOf(Line), QWord(Info.References));
      if Info.Note[0] <> #0 then
      begin
        AppendText(@Line[0], SizeOf(Line), ' (');
        AppendText(@Line[0], SizeOf(Line), @Info.Note[0]);
        AppendText(@Line[0], SizeOf(Line), ')');
      end;
      AppendText(@Line[0], SizeOf(Line), #10);
      AppendText(Text, Capacity, @Line[0]);
    end;
  AcquireMutex(IndexLock);
  if IndexRead then
    for Position := 0 to Index.ModuleCount - 1 do
    begin
      if States[Position] = ModuleStateLoaded then
        Continue;
      CopyText(@Line[0], StateText(States[Position]), SizeOf(Line));
      AppendText(@Line[0], SizeOf(Line), ' ');
      AppendText(@Line[0], SizeOf(Line), Index.Modules[Position].Name);
      AppendText(@Line[0], SizeOf(Line), ' ');
      AppendText(@Line[0], SizeOf(Line), ModuleLoadClassText(Index.Modules[Position].LoadClass));
      AppendText(@Line[0], SizeOf(Line), ' ');
      Number[0] := #0;
      AppendDecimalText(@Number[0], SizeOf(Number), QWord(Index.Modules[Position].RuleCount));
      AppendText(@Line[0], SizeOf(Line), @Number[0]);
      AppendText(@Line[0], SizeOf(Line), ' rules'#10);
      AppendText(Text, Capacity, @Line[0]);
    end;
  if SafeMode then
    AppendText(Text, Capacity, 'safe-mode on'#10);
  if CheckedDriverList^ <> #0 then
  begin
    AppendText(Text, Capacity, 'checking ');
    AppendText(Text, Capacity, CheckedDriverList);
    AppendText(Text, Capacity, #10);
  end;
  WriteInjectionList(Text, Capacity);
  if LastStarting[0] <> #0 then
  begin
    AppendText(Text, Capacity, 'last-known-good ');
    AppendText(Text, Capacity, @LastStarting[0]);
    if LastStartingDisabled then
      AppendText(Text, Capacity, ' disabled'#10)
    else
      AppendText(Text, Capacity, ' named'#10);
  end;
  AppendText(Text, Capacity, @LastResult[0]);
  ReleaseMutex(IndexLock);
end;

function ReadModulesDevice(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Text: PChar;
  Length: QWord;
  Count: QWord;
begin
  Request.Information := 0;
  Text := PChar(AllocateKernelMemory(ModuleListTextCapacity));
  if Text = nil then
    Exit(ErrorOutOfMemory);
  WriteModuleList(Text, ModuleListTextCapacity);
  Length := TextLength(Text);
  if Request.Offset < Length then
  begin
    Count := Length - Request.Offset;
    if Count > Request.Length then
      Count := Request.Length;
    CopyMemory(Request.Buffer, Text + Request.Offset, Count);
    Request.Information := Int64(Count);
  end;
  FreeKernelMemory(Text);
  Result := ErrorNone;
end;

{ "VERB NAME [COUNT]": the word at Command and the rest. }
function SplitCommand(Command: PChar; out Name: PChar; out Count: LongWord): PChar;
var
  Position: LongInt;
  Number: LongWord;
begin
  Result := Command;
  Name := nil;
  Count := 0;
  Position := 0;
  while (Command[Position] <> #0) and (Command[Position] <> ' ') do
    Inc(Position);
  if Command[Position] <> ' ' then
    Exit;
  Command[Position] := #0;
  Inc(Position);
  Name := @Command[Position];
  while (Command[Position] <> #0) and (Command[Position] <> ' ') do
    Inc(Position);
  if Command[Position] <> ' ' then
    Exit;
  Command[Position] := #0;
  Inc(Position);
  Number := 0;
  while Command[Position] in ['0'..'9'] do
  begin
    Number := Number * 10 + LongWord(Ord(Command[Position]) - Ord('0'));
    Inc(Position);
  end;
  Count := Number;
end;

function OutcomeText(Outcome: LongWord): PChar;
begin
  case Outcome of
    ModuleOutcomeDone: Result := 'done';
    ModuleOutcomeRefused: Result := 'refused';
    ModuleOutcomeRolledBack: Result := 'rolled back';
    ModuleOutcomeKept: Result := 'kept';
    ModuleOutcomeNotLoaded: Result := 'not loaded';
  else
    Result := 'failed';
  end;
end;

{ The last change's outcome, for the list's last line. }
procedure KeepLastResult(Verb: PChar; constref Action: TAbiModuleAction);
begin
  AcquireMutex(IndexLock);
  CopyText(@LastResult[0], 'result ', SizeOf(LastResult));
  AppendText(@LastResult[0], SizeOf(LastResult), Verb);
  AppendText(@LastResult[0], SizeOf(LastResult), ' ');
  AppendText(@LastResult[0], SizeOf(LastResult), @Action.Name[0]);
  AppendText(@LastResult[0], SizeOf(LastResult), ': ');
  AppendText(@LastResult[0], SizeOf(LastResult), OutcomeText(Action.Outcome));
  if Action.Action = ModuleActionCycle then
  begin
    AppendText(@LastResult[0], SizeOf(LastResult), ', cycles ');
    AppendDecimalText(@LastResult[0], SizeOf(LastResult), Action.Cycles);
    AppendText(@LastResult[0], SizeOf(LastResult), ', pages before ');
    AppendDecimalText(@LastResult[0], SizeOf(LastResult), Action.MemoryBefore);
    AppendText(@LastResult[0], SizeOf(LastResult), ', after ');
    AppendDecimalText(@LastResult[0], SizeOf(LastResult), Action.MemoryAfter);
  end;
  if Action.Nodes > 0 then
  begin
    AppendText(@LastResult[0], SizeOf(LastResult), ', devices ');
    AppendDecimalText(@LastResult[0], SizeOf(LastResult), Action.Nodes);
  end;
  if Action.LeakedBlocks > 0 then
  begin
    AppendText(@LastResult[0], SizeOf(LastResult), ', leaked blocks ');
    AppendDecimalText(@LastResult[0], SizeOf(LastResult), Action.LeakedBlocks);
  end;
  if Action.NewCopy > 0 then
  begin
    AppendText(@LastResult[0], SizeOf(LastResult), ', copy ');
    AppendDecimalText(@LastResult[0], SizeOf(LastResult), Action.NewCopy);
  end;
  if Action.Reason[0] <> #0 then
  begin
    AppendText(@LastResult[0], SizeOf(LastResult), ' (');
    AppendText(@LastResult[0], SizeOf(LastResult), @Action.Reason[0]);
    AppendText(@LastResult[0], SizeOf(LastResult), ')');
  end;
  AppendText(@LastResult[0], SizeOf(LastResult), #10);
  ReleaseMutex(IndexLock);
end;

{ load NAME, unload NAME, reload NAME, reload-image NAME (from the bytes
  it was loaded from), rollback NAME, cycle NAME COUNT. The device's
  mode lets only root write. }
function WriteModulesDevice(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Command: array[0..ModuleNameLength + 255] of Char;
  Rest: PChar;
  Problem: array[0..63] of Char;
  Length: QWord;
  Verb: PChar;
  Name: PChar;
  Count: LongWord;
  Action: PAbiModuleAction;
begin
  Length := Request.Length;
  if Length >= SizeOf(Command) then
    Exit(ErrorInvalidArgument);
  CopyMemory(@Command[0], Request.Buffer, Length);
  Command[Length] := #0;
  while (Length > 0) and (Command[Length - 1] in [#10, #13, ' ']) do
  begin
    Dec(Length);
    Command[Length] := #0;
  end;
  if TextIsEqual(@Command[0], 'reindex') then
  begin
    Request.Information := Int64(Request.Length);
    if ReadIndexAgain then
      Exit(ErrorNone);
    Exit(ErrorNotFound);
  end;
  Verb := SplitCommand(@Command[0], Name, Count);
  if (Name = nil) or (Name^ = #0) then
    Exit(ErrorInvalidArgument);
  Request.Information := Int64(Request.Length);
  { What follows the name (check's on or off, inject's rules). }
  Rest := Name + TextLength(Name);
  if PtrUInt(Rest - PChar(@Command[0])) < Length then
    Inc(Rest);
  if TextIsEqual(Verb, 'check') then
  begin
    if not (TextIsEqual(Rest, 'on') or TextIsEqual(Rest, 'off')) then
      Exit(ErrorInvalidArgument);
    if not SetDriverChecking(Name, TextIsEqual(Rest, 'on')) then
      Exit(ErrorNoSpace);
    RefreshDriverChecking(Name);
    Exit(ErrorNone);
  end;
  if TextIsEqual(Verb, 'inject') then
    Exit(SetDriverInjection(Name, Rest, @Problem[0], SizeOf(Problem)));
  if TextIsEqual(Verb, 'load') then
  begin
    if LoadModuleByName(Name) then
      Exit(ErrorNone);
    Exit(ErrorNotFound);
  end;
  if TextIsEqual(Verb, 'disable') or TextIsEqual(Verb, 'enable') then
  begin
    if not SetDriverDisabledByAdministrator(Name, TextIsEqual(Verb, 'disable')) then
      Exit(ErrorOutOfMemory);
    { A module's driver enabled again: its module loaded if it is not,
      then the devices left disabled offered to its drivers. }
    if TextIsEqual(Verb, 'enable') and LoadModuleByName(Name) then
      SetDriverDisabledByAdministrator(Name, False);
    Exit(ErrorNone);
  end;
  Action := PAbiModuleAction(AllocateZeroedKernelMemory(SizeOf(TAbiModuleAction)));
  if Action = nil then
    Exit(ErrorOutOfMemory);
  CopyText(@Action^.Name[0], Name, SizeOf(Action^.Name));
  if TextIsEqual(Verb, 'unload') then
    Action^.Action := ModuleActionUnload
  else if TextIsEqual(Verb, 'reload') then
    Action^.Action := ModuleActionReload
  else if TextIsEqual(Verb, 'reload-image') then
  begin
    Action^.Action := ModuleActionReload;
    Action^.Flags := ModuleActionFromImage;
  end
  else if TextIsEqual(Verb, 'rollback') then
    Action^.Action := ModuleActionRollback
  else if TextIsEqual(Verb, 'cycle') then
  begin
    Action^.Action := ModuleActionCycle;
    Action^.Count := Count;
  end
  else
  begin
    FreeKernelMemory(Action);
    Exit(ErrorInvalidArgument);
  end;
  Result := RunModuleAction(Action^, True);
  KeepLastResult(Verb, Action^);
  if Result = ErrorNone then
    case Action^.Outcome of
      ModuleOutcomeDone, ModuleOutcomeKept, ModuleOutcomeRolledBack: Result := ErrorNone;
      ModuleOutcomeNotLoaded: Result := ErrorNotFound;
      ModuleOutcomeRefused: Result := ErrorBusy;
    else
      Result := ErrorIo;
    end;
  FreeKernelMemory(Action);
end;

function ReadIndexModuleImage(Name: PChar; out Size: QWord): PByte;
var
  Position: LongInt;
  FileName: array[0..ModuleNameLength + 8] of Char;
begin
  Result := nil;
  Size := 0;
  AcquireMutex(IndexLock);
  if ReadIndex then
  begin
    Position := FindListModule(Index, Name);
    if Position >= 0 then
    begin
      IndexFileName(Position, @FileName[0], SizeOf(FileName));
      Result := ReadModuleFile(@FileName[0], MaximumModuleBytes, Size);
    end;
  end;
  ReleaseMutex(IndexLock);
end;

procedure NoteModuleUnloaded(Name: PChar);
var
  Position: LongInt;
begin
  AcquireMutex(IndexLock);
  if IndexRead then
  begin
    Position := FindListModule(Index, Name);
    if (Position >= 0) and (States[Position] = ModuleStateLoaded) then
      States[Position] := ModuleStateAvailable;
  end;
  ReleaseMutex(IndexLock);
end;

procedure InitializeModuleRequests;
var
  Dispatch: TDispatchTable;
  ModulesDevice: PDeviceObject;
begin
  InitializeMutex(IndexLock);
  LastResult[0] := #0;
  InitializeModuleUnload;
  InitializeSpinLock(QueueLock);
  InitializeEvent(RequestsWaiting, EventKindSynchronization, False);
  QueueHead := 0;
  QueueCount := 0;
  if not GetKernelOptionValue(DisableOption, @DisableList[0], SizeOf(DisableList)) then
    DisableList[0] := #0;
  SetDeviceOfferHook(@NodeOffered);
  FillMemory(@Dispatch, SizeOf(Dispatch), 0);
  Dispatch[IoFunctionRead] := @ReadModulesDevice;
  Dispatch[IoFunctionWrite] := @WriteModulesDevice;
  { rw-r--r--: everyone reads the list, root loads. Seekable: a list
    longer than one read goes on from where the last stopped (the text
    is made again for each read, as Linux's seq_file). }
  ModulesDevice := CreateDevice(CreateDriver('modules', Dispatch), 'modules', DeviceKindCharacter, $1A4, 0);
  if ModulesDevice <> nil then
    ModulesDevice^.Seekable := True;
end;

end.
