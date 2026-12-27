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
  PCI Express hot plug after boot: what is behind a hot plug capable
  root or downstream port when its link comes up (a USB4 PCIe tunnel,
  a Thunderbolt dock) is found, given bus numbers and memory, and
  offered to the drivers; when the link goes down it is marked removed.

  Rescanning a port:
  1. Bus numbers: the port's secondary bus is scanned (Io.Pci maps its
     configuration space). Each bridge found gets the next free bus as
     its secondary bus; what is below it is scanned the same way, depth
     first, within the port's bus range (secondary to subordinate, which
     the firmware reserved); a bridge's subordinate bus is then the last
     one used below it, except the last bridge of each bus, which keeps
     the rest of the range for what may be plugged into it later.
     Hot plug capable bridges found below get at least 2 MiB of each
     window for the same reason.
  2. Memory: every function's BARs are sized (all ones written, the
     answer read, the value put back, decoding off meanwhile). Each
     bridge needs a window as large as what is below it, laid out
     largest alignment first, in 1 MiB steps. Prefetchable BARs go into
     the prefetchable window, the others into the memory window; both
     windows come from the port's, which the firmware set up for hot
     plug (on the laptops: 194 MiB and 448 MiB). I/O BARs are left
     unassigned (no hot plugged device here needs them).
  3. The bridges get their windows and memory decoding and bus
     mastering on; every function found gets a device node (Io.PciBus)
     and the device manager binds drivers to them as at boot
     (Io.DeviceManager: NVMe, xHCI, a dock's network card...).

  When the firmware left the port no windows, or not enough, nothing
  below it is given memory and the log says so.

  Removal (a link down, or the slot's attention button, after which the
  slot is powered off as Linux's pciehp does) stops the drivers of the
  functions below first,
  children first, with what depends on them (Io.DeviceStopping's
  StopNodesGoingAway, Linux's pci_stop_and_remove_bus_device); then the
  functions are marked gone (Io.Pci no longer finds them) and their
  nodes removed. A driver that cannot stop is left with registers that
  read as all ones.

  Rescans are serialized (a mutex): the USB4 connection manager's
  threads and /dev/devices's rescan may ask at once.
}
unit Io.PciHotplug;

{$mode objfpc}
{$pointermath on}

interface

uses
  Io.Pci;

procedure InitializePciHotplug;
{ Ports whose link is up but nothing is known below: rescanned. Ports
  whose link went down with functions below: those marked removed.
  Returns how many functions arrived. }
function RescanPciHotplugPorts: Integer;
{ True if any hot plug capable port has its link up with nothing
  recorded below it (what a PCIe tunnel brings, before the rescan). }
function PciHotplugLinkWaiting: Boolean;
{ Marks removed what is recorded below every hot plug port whose link is
  down, and nothing else: after suspend to RAM, before the drivers
  resume, so the drivers of devices behind a PCIe tunnel (gone with the
  power until the USB4 connection manager makes it again) leave them
  alone. Returns how many ports had functions below. }
function ForgetPciHotplugFunctionsWithoutLink: Integer;
{ A secondary bus reset (Io.PciReset) begins and ends: a port's link
  seen down meanwhile is the reset's, not a removal (Linux's
  pciehp_reset_slot keeps the slot's link events from pciehp for the
  same reason), and the functions below are left as they are. Passive
  level. }
procedure BeginPciLinkReset;
procedure EndPciLinkReset;
{ The hot plug capable port whose slot Pci is behind (nil if none): a
  function there is removable (eject). }
function HotplugPortAbove(Pci: PPciDevice): PPciDevice;
{ Eject's last step, its drivers already stopped (Linux's
  pciehp_disable_slot after the stop): the slot below Port powered off
  with its power indicator out when it has a power controller, and the
  functions below gone. True if the slot was powered off. Passive
  level; no device action may be running (it takes the rescan lock). }
function PowerOffHotplugSlot(Port: PPciDevice): Boolean;

implementation

uses
  Runtime.Memory,
  Runtime.Atomic,
  Abi.SystemCalls,
  Io.DmaRemapping,
  Io.DeviceNodes,
  Io.DeviceManager,
  Io.PciBus,
  Io.DeviceStopping,
  Kernel.Mutex,
  Kernel.Scheduler,
  Debug.Output;

const
  MaximumNodes = 64;
  MaximumFound = 32;
  OneMegabyte = QWord(1) shl 20;
  HotplugReserve = 2 * OneMegabyte;

  PciClassBridge = $06;
  PciSubclassPciBridge = $04;
  HeaderTypeBridge = 1;

  BridgeBusNumbers = $18;
  BridgeIoBase = $1C;
  BridgeMemoryBase = $20;
  BridgePrefetchBase = $24;
  BridgePrefetchBaseUpper = $28;
  BridgePrefetchLimitUpper = $2C;
  BridgeIoUpper = $30;

  ExpressCapabilities = $02;
  ExpressSlotImplemented = $0100;
  ExpressLinkStatus = $12;
  ExpressLinkActive = $2000;
  ExpressSlotCapabilities = $14;
  ExpressSlotHotPlugCapable = $00000040;
  ExpressSlotPowerControllerPresent = $00000002;
  ExpressSlotControl = $18;
  { Power controller control: set is off. }
  ExpressSlotPowerOff = $0400;
  ExpressSlotPowerIndicatorMask = $0300;
  ExpressSlotPowerIndicatorOn = $0100;
  ExpressSlotPowerIndicatorOff = $0300;
  ExpressSlotStatus = $1A;
  ExpressSlotAttentionPressed = $0001;
  ExpressSlotPresenceDetected = $0040;
  { As Linux's pciehp: up to a second for the link after power on, then
    100 ms before the functions are read. }
  LinkWaitMilliseconds = 1000;
  LinkPollMilliseconds = 20;
  LinkSettleMilliseconds = 100;

  BarIo = $1;
  Bar64Bit = $4;
  BarPrefetchable = $8;

type
  TResourceKind = (ResourceMemory, ResourcePrefetch);

  TBarNeed = record
    Offset: Word;
    Size: QWord;
    Is64Bit: Boolean;
    Kind: TResourceKind;
  end;

  TNode = record
    Pci: PPciDevice;
    Parent: Integer;
    IsBridge: Boolean;
    SecondaryBus: Byte;
    SubordinateBus: Byte;
    BarCount: Integer;
    Bars: array[0..5] of TBarNeed;
    IoBars: Integer;
    { Bridges: the window each kind needs and its alignment. }
    Need: array[TResourceKind] of QWord;
    Align: array[TResourceKind] of QWord;
    Base: array[TResourceKind] of QWord;
  end;

  TRescan = record
    Port: PPciDevice;
    Count: Integer;
    Nodes: array[0..MaximumNodes - 1] of TNode;
    UnassignedIo: Integer;
  end;
  PRescan = ^TRescan;

var
  Scratch: TRescan;
  RescanLock: TMutex;
  { Secondary bus resets begun and ended this boot. }
  LinkResetsBegun: Int64;
  LinkResetsEnded: Int64;

procedure BeginPciLinkReset;
begin
  AtomicIncrement(LinkResetsBegun);
end;

procedure EndPciLinkReset;
begin
  AtomicIncrement(LinkResetsEnded);
end;

function LinkResetCount(var Counter: Int64): Int64;
begin
  Result := AtomicFetchAndAdd(Counter, 0);
end;

procedure InitializePciHotplug;
begin
  InitializeMutex(RescanLock);
end;

procedure SayDevice(Pci: PPciDevice; Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('pci');
  DebugWriteHex(Pci^.Bus, 2);
  DebugWrite(':');
  DebugWriteHex(Pci^.Device, 2);
  DebugWrite('.');
  DebugWriteDecimal(Pci^.FunctionNumber);
  DebugWrite(' ');
  DebugWriteLine(Text);
  DebugEndMessage;
end;

function IsHotplugPort(Pci: PPciDevice): Boolean;
var
  Capability: Word;
begin
  Result := False;
  if Pci^.Removed or (Pci^.ClassCode <> PciClassBridge) or (Pci^.Subclass <> PciSubclassPciBridge) or
     (Pci^.HeaderType <> HeaderTypeBridge) then
    Exit;
  Capability := FindPciCapability(Pci, PciCapabilityExpress);
  if Capability = 0 then
    Exit;
  if (PciRead16(Pci, Capability + ExpressCapabilities) and ExpressSlotImplemented) = 0 then
    Exit;
  Result := (PciRead32(Pci, Capability + ExpressSlotCapabilities) and ExpressSlotHotPlugCapable) <> 0;
end;

function LinkIsActive(Pci: PPciDevice): Boolean;
var
  Capability: Word;
begin
  Capability := FindPciCapability(Pci, PciCapabilityExpress);
  Result := (Capability <> 0) and ((PciRead16(Pci, Capability + ExpressLinkStatus) and ExpressLinkActive) <> 0);
end;

function SecondaryBus(Pci: PPciDevice): Byte;
begin
  Result := PciRead8(Pci, BridgeBusNumbers + 1);
end;

function SubordinateBus(Pci: PPciDevice): Byte;
begin
  Result := PciRead8(Pci, BridgeBusNumbers + 2);
end;

function AnythingBelow(Pci: PPciDevice): Boolean;
var
  Index: Integer;
  Other: PPciDevice;
  First: Byte;
  Last: Byte;
begin
  First := SecondaryBus(Pci);
  Last := SubordinateBus(Pci);
  Result := False;
  if First = 0 then
    Exit;
  for Index := 0 to PciDeviceCount - 1 do
  begin
    Other := PciDeviceAt(Index);
    if not Other^.Removed and (Other^.Segment = Pci^.Segment) and (Other^.Bus >= First) and (Other^.Bus <= Last) then
      Exit(True);
  end;
end;

function PciHotplugLinkWaiting: Boolean;
var
  Index: Integer;
  Pci: PPciDevice;
begin
  for Index := 0 to PciDeviceCount - 1 do
  begin
    Pci := PciDeviceAt(Index);
    if IsHotplugPort(Pci) and LinkIsActive(Pci) and not AnythingBelow(Pci) then
      Exit(True);
  end;
  Result := False;
end;

{ --- Sizing ------------------------------------------------------------- }

procedure SizeBars(var Node: TNode);
var
  BarLimit: Integer;
  Index: Integer;
  Offset: Word;
  Original: LongWord;
  OriginalHigh: LongWord;
  Low: LongWord;
  High_: LongWord;
  Mask: QWord;
  Command: Word;
begin
  Node.BarCount := 0;
  Node.IoBars := 0;
  if Node.IsBridge then
    BarLimit := 2
  else
    BarLimit := 6;
  Command := PciRead16(Node.Pci, PciConfigurationCommand);
  PciWrite16(Node.Pci, PciConfigurationCommand, Command and not (PciCommandMemorySpace or PciCommandIoSpace));
  Index := 0;
  while Index < BarLimit do
  begin
    Offset := PciConfigurationBar0 + Index * 4;
    Original := PciRead32(Node.Pci, Offset);
    PciWrite32(Node.Pci, Offset, $FFFFFFFF);
    Low := PciRead32(Node.Pci, Offset);
    PciWrite32(Node.Pci, Offset, Original);
    if (Original and BarIo) <> 0 then
    begin
      if (Low and $FFFFFFFC) <> 0 then
        Inc(Node.IoBars);
      Inc(Index);
      Continue;
    end;
    if (Original and Bar64Bit) <> 0 then
    begin
      OriginalHigh := PciRead32(Node.Pci, Offset + 4);
      PciWrite32(Node.Pci, Offset + 4, $FFFFFFFF);
      High_ := PciRead32(Node.Pci, Offset + 4);
      PciWrite32(Node.Pci, Offset + 4, OriginalHigh);
      Mask := (QWord(High_) shl 32) or (Low and $FFFFFFF0);
    end
    else
      Mask := QWord($FFFFFFFF00000000) or (Low and $FFFFFFF0);
    if (Low and $FFFFFFF0) <> 0 then
    begin
      Node.Bars[Node.BarCount].Offset := Offset;
      Node.Bars[Node.BarCount].Size := (not Mask) + 1;
      Node.Bars[Node.BarCount].Is64Bit := (Original and Bar64Bit) <> 0;
      if (Original and BarPrefetchable) <> 0 then
        Node.Bars[Node.BarCount].Kind := ResourcePrefetch
      else
        Node.Bars[Node.BarCount].Kind := ResourceMemory;
      Inc(Node.BarCount);
    end;
    if (Original and Bar64Bit) <> 0 then
      Inc(Index, 2)
    else
      Inc(Index);
  end;
end;

{ --- Bus numbers -------------------------------------------------------- }

procedure WriteBusNumbers(Pci: PPciDevice; Primary, Secondary, Subordinate: Byte);
var
  Value: LongWord;
begin
  Value := PciRead32(Pci, BridgeBusNumbers);
  Value := (Value and $FF000000) or Primary or (LongWord(Secondary) shl 8) or (LongWord(Subordinate) shl 16);
  PciWrite32(Pci, BridgeBusNumbers, Value);
end;

procedure CloseWindows(Pci: PPciDevice);
begin
  { Base above limit: closed. }
  PciWrite16(Pci, BridgeIoBase, $00F0);
  PciWrite32(Pci, BridgeIoUpper, 0);
  PciWrite32(Pci, BridgeMemoryBase, $0000FFF0);
  PciWrite32(Pci, BridgePrefetchBase, $0000FFF0);
  PciWrite32(Pci, BridgePrefetchBaseUpper, 0);
  PciWrite32(Pci, BridgePrefetchLimitUpper, 0);
end;

{ Scans Bus (below node Parent, -1 for the port), numbering bridges from
  NextBus within Limit. }
procedure Enumerate(var Rescan: TRescan; Bus, Limit: Byte; Parent: Integer; var NextBus: Integer);
var
  Found: array[0..MaximumFound - 1] of PPciDevice;
  Count: Integer;
  Index: Integer;
  Bridges: Integer;
  BridgesDone: Integer;
  Node: Integer;
  Secondary: Byte;
begin
  Count := ScanPciBusAfterBoot(Rescan.Port^.Segment, Bus, Found);
  Bridges := 0;
  for Index := 0 to Count - 1 do
    if Found[Index]^.HeaderType = HeaderTypeBridge then
      Inc(Bridges);
  BridgesDone := 0;
  for Index := 0 to Count - 1 do
  begin
    if Rescan.Count >= MaximumNodes then
      Exit;
    Node := Rescan.Count;
    Inc(Rescan.Count);
    ZeroMemory(@Rescan.Nodes[Node], SizeOf(TNode));
    Rescan.Nodes[Node].Pci := Found[Index];
    Rescan.Nodes[Node].Parent := Parent;
    Rescan.Nodes[Node].IsBridge := Found[Index]^.HeaderType = HeaderTypeBridge;
    SizeBars(Rescan.Nodes[Node]);
    Inc(Rescan.UnassignedIo, Rescan.Nodes[Node].IoBars);
    if not Rescan.Nodes[Node].IsBridge then
      Continue;
    Inc(BridgesDone);
    CloseWindows(Found[Index]);
    if NextBus > Limit then
    begin
      SayDevice(Found[Index], 'bridge left without buses: the range the firmware reserved is used up');
      WriteBusNumbers(Found[Index], Bus, 0, 0);
      Continue;
    end;
    Secondary := NextBus;
    Inc(NextBus);
    WriteBusNumbers(Found[Index], Bus, Secondary, Limit);
    Rescan.Nodes[Node].SecondaryBus := Secondary;
    Enumerate(Rescan, Secondary, Limit, Node, NextBus);
    if BridgesDone = Bridges then
      Rescan.Nodes[Node].SubordinateBus := Limit
    else
      Rescan.Nodes[Node].SubordinateBus := NextBus - 1;
    WriteBusNumbers(Found[Index], Bus, Secondary, Rescan.Nodes[Node].SubordinateBus);
  end;
end;

{ --- Memory layout ------------------------------------------------------ }

function AlignUp(Value, Alignment: QWord): QWord;
begin
  if Alignment <= 1 then
    Exit(Value);
  Result := (Value + Alignment - 1) and not (Alignment - 1);
end;

type
  TItem = record
    Node: Integer;
    Bar: Integer;
    Size: QWord;
    Align: QWord;
  end;

{ The children of Parent of Kind (BARs of its functions on the bus below
  it, and the windows of bridges there), largest alignment first. }
function ListItems(constref Rescan: TRescan; Parent: Integer; Kind: TResourceKind; PrefetchWindow: Boolean;
  var Items: array of TItem): Integer;
var
  Index: Integer;
  Bar: Integer;
  Swap: TItem;
  Sorted: Boolean;
  BarKind: TResourceKind;
begin
  Result := 0;
  for Index := 0 to Rescan.Count - 1 do
  begin
    if Rescan.Nodes[Index].Parent <> Parent then
      Continue;
    for Bar := 0 to Rescan.Nodes[Index].BarCount - 1 do
    begin
      BarKind := Rescan.Nodes[Index].Bars[Bar].Kind;
      { Without a prefetchable window prefetchable BARs share the
        memory window (only 32-bit addresses there). }
      if not PrefetchWindow then
        BarKind := ResourceMemory;
      if (BarKind = Kind) and (Result <= High(Items)) then
      begin
        Items[Result].Node := Index;
        Items[Result].Bar := Bar;
        Items[Result].Size := Rescan.Nodes[Index].Bars[Bar].Size;
        Items[Result].Align := Rescan.Nodes[Index].Bars[Bar].Size;
        Inc(Result);
      end;
    end;
    if Rescan.Nodes[Index].IsBridge and (Rescan.Nodes[Index].Need[Kind] > 0) and (Result <= High(Items)) then
    begin
      Items[Result].Node := Index;
      Items[Result].Bar := -1;
      Items[Result].Size := Rescan.Nodes[Index].Need[Kind];
      Items[Result].Align := Rescan.Nodes[Index].Align[Kind];
      Inc(Result);
    end;
  end;
  repeat
    Sorted := True;
    for Index := 1 to Result - 1 do
      if Items[Index].Align > Items[Index - 1].Align then
      begin
        Swap := Items[Index];
        Items[Index] := Items[Index - 1];
        Items[Index - 1] := Swap;
        Sorted := False;
      end;
  until Sorted;
end;

{ Bottom up: each bridge's window sizes. }
procedure MeasureWindows(var Rescan: TRescan; PrefetchWindow: Boolean);
var
  Index: Integer;
  Kind: TResourceKind;
  Items: array[0..MaximumNodes * 2 - 1] of TItem;
  Count: Integer;
  Item: Integer;
  Offset: QWord;
  Largest: QWord;
begin
  for Index := Rescan.Count - 1 downto 0 do
  begin
    if not Rescan.Nodes[Index].IsBridge then
      Continue;
    for Kind := Low(TResourceKind) to High(TResourceKind) do
    begin
      Count := ListItems(Rescan, Index, Kind, PrefetchWindow, Items);
      Offset := 0;
      Largest := OneMegabyte;
      for Item := 0 to Count - 1 do
      begin
        Offset := AlignUp(Offset, Items[Item].Align) + Items[Item].Size;
        if Items[Item].Align > Largest then
          Largest := Items[Item].Align;
      end;
      Rescan.Nodes[Index].Need[Kind] := AlignUp(Offset, OneMegabyte);
      { A hot plug port further down (a dock's own Thunderbolt port)
        gets room for what may be plugged in later, as Linux gives. }
      if IsHotplugPort(Rescan.Nodes[Index].Pci) and (Rescan.Nodes[Index].Need[Kind] < HotplugReserve) and
         ((Kind = ResourceMemory) or PrefetchWindow) then
        Rescan.Nodes[Index].Need[Kind] := HotplugReserve;
      Rescan.Nodes[Index].Align[Kind] := Largest;
    end;
  end;
end;

procedure WriteBar(Pci: PPciDevice; constref Bar: TBarNeed; Address: QWord);
var
  Original: LongWord;
begin
  Original := PciRead32(Pci, Bar.Offset);
  PciWrite32(Pci, Bar.Offset, (LongWord(Address) and $FFFFFFF0) or (Original and $F));
  if Bar.Is64Bit then
    PciWrite32(Pci, Bar.Offset + 4, LongWord(Address shr 32));
end;

procedure WriteWindow(Pci: PPciDevice; Kind: TResourceKind; Base, Size: QWord);
var
  Limit: QWord;
begin
  if Size = 0 then
    Exit;
  Limit := Base + Size - 1;
  if Kind = ResourceMemory then
    PciWrite32(Pci, BridgeMemoryBase, ((Base shr 16) and $FFF0) or (((Limit shr 16) and $FFF0) shl 16))
  else
  begin
    PciWrite32(Pci, BridgePrefetchBaseUpper, LongWord(Base shr 32));
    PciWrite32(Pci, BridgePrefetchLimitUpper, LongWord(Limit shr 32));
    PciWrite32(Pci, BridgePrefetchBase, ((Base shr 16) and $FFF0) or $1 or ((((Limit shr 16) and $FFF0) or $1) shl 16));
  end;
end;

{ Top down: the children of Parent laid out from Base. }
procedure Place(var Rescan: TRescan; Parent: Integer; Kind: TResourceKind; PrefetchWindow: Boolean; Base: QWord);
var
  Items: array[0..MaximumNodes * 2 - 1] of TItem;
  Count: Integer;
  Item: Integer;
  Offset: QWord;
  Node: Integer;
begin
  Count := ListItems(Rescan, Parent, Kind, PrefetchWindow, Items);
  Offset := Base;
  for Item := 0 to Count - 1 do
  begin
    Offset := AlignUp(Offset, Items[Item].Align);
    Node := Items[Item].Node;
    if Items[Item].Bar >= 0 then
      WriteBar(Rescan.Nodes[Node].Pci, Rescan.Nodes[Node].Bars[Items[Item].Bar], Offset)
    else
    begin
      Rescan.Nodes[Node].Base[Kind] := Offset;
      WriteWindow(Rescan.Nodes[Node].Pci, Kind, Offset, Items[Item].Size);
      Place(Rescan, Node, Kind, PrefetchWindow, Offset);
    end;
    Inc(Offset, Items[Item].Size);
  end;
end;

{ The port's own window of Kind, from its registers. }
function PortWindow(Pci: PPciDevice; Kind: TResourceKind; out Base, Limit: QWord): Boolean;
var
  Value: LongWord;
begin
  if Kind = ResourceMemory then
  begin
    Value := PciRead32(Pci, BridgeMemoryBase);
    Base := QWord(Value and $FFF0) shl 16;
    Limit := (QWord((Value shr 16) and $FFF0) shl 16) or $FFFFF;
  end
  else
  begin
    Value := PciRead32(Pci, BridgePrefetchBase);
    Base := QWord(Value and $FFF0) shl 16;
    Limit := (QWord((Value shr 16) and $FFF0) shl 16) or $FFFFF;
    if (Value and $F) = 1 then
    begin
      Base := Base or (QWord(PciRead32(Pci, BridgePrefetchBaseUpper)) shl 32);
      Limit := Limit or (QWord(PciRead32(Pci, BridgePrefetchLimitUpper)) shl 32);
    end;
  end;
  Result := Limit > Base;
end;

{ The whole of what is below the port, laid out in the port's windows.
  The port is node -1: its children are found by Parent = -1. }
function AssignMemory(var Rescan: TRescan): Boolean;
var
  Kind: TResourceKind;
  Base: array[TResourceKind] of QWord;
  Limit: array[TResourceKind] of QWord;
  Present: array[TResourceKind] of Boolean;
  Items: array[0..MaximumNodes * 2 - 1] of TItem;
  Count: Integer;
  Item: Integer;
  Offset: QWord;
  PrefetchWindow: Boolean;
begin
  Result := True;
  for Kind := Low(TResourceKind) to High(TResourceKind) do
    Present[Kind] := PortWindow(Rescan.Port, Kind, Base[Kind], Limit[Kind]);
  PrefetchWindow := Present[ResourcePrefetch];
  MeasureWindows(Rescan, PrefetchWindow);
  for Kind := Low(TResourceKind) to High(TResourceKind) do
  begin
    Count := ListItems(Rescan, -1, Kind, PrefetchWindow, Items);
    if Count = 0 then
      Continue;
    Offset := 0;
    for Item := 0 to Count - 1 do
      Offset := AlignUp(Offset, Items[Item].Align) + Items[Item].Size;
    if not Present[Kind] or (AlignUp(Base[Kind], Items[0].Align) + Offset - 1 > Limit[Kind]) then
    begin
      DebugBeginMessage;
      DebugWriteTag('pci');
      DebugWrite('hot plug: ');
      DebugWriteDecimal(Offset shr 10);
      if Kind = ResourceMemory then
        DebugWrite(' KiB of memory')
      else
        DebugWrite(' KiB of prefetchable memory');
      DebugWrite(' needed but the port''s window is ');
      if Present[Kind] then
      begin
        DebugWriteDecimal((Limit[Kind] - Base[Kind] + 1) shr 10);
        DebugWriteLine(' KiB');
      end
      else
        DebugWriteLine('closed');
      DebugEndMessage;
      Result := False;
      Continue;
    end;
    Place(Rescan, -1, Kind, PrefetchWindow, AlignUp(Base[Kind], Items[0].Align));
  end;
end;

procedure EnableBridges(var Rescan: TRescan);
var
  Index: Integer;
  Command: Word;
begin
  for Index := 0 to Rescan.Count - 1 do
    if Rescan.Nodes[Index].IsBridge then
    begin
      Command := PciRead16(Rescan.Nodes[Index].Pci, PciConfigurationCommand);
      PciWrite16(Rescan.Nodes[Index].Pci, PciConfigurationCommand,
        Command or PciCommandMemorySpace or PciCommandBusMaster);
    end;
end;

procedure WriteArrival(Pci: PPciDevice; Taken: Boolean);
begin
  DebugBeginMessage;
  DebugWriteTag('pci');
  DebugWrite('hot plugged ');
  DebugWriteHex(Pci^.Bus, 2);
  DebugWrite(':');
  DebugWriteHex(Pci^.Device, 2);
  DebugWrite('.');
  DebugWriteDecimal(Pci^.FunctionNumber);
  DebugWrite(' ');
  DebugWriteHex(Pci^.VendorId, 4);
  DebugWrite(':');
  DebugWriteHex(Pci^.DeviceId, 4);
  DebugWrite(' class ');
  DebugWriteHex(Pci^.ClassCode, 2);
  DebugWriteHex(Pci^.Subclass, 2);
  DebugWriteHex(Pci^.ProgrammingInterface, 2);
  if Taken then
    DebugWriteLine(', driver started')
  else
    DebugWriteLine(', no driver');
  DebugEndMessage;
end;

{ Nodes for what arrived; those left without memory are held (not
  started), then the device manager binds the rest. }
procedure BindArrivedFunctions(MemoryOk: Boolean);
var
  Index: Integer;
  Node: PDeviceNode;
begin
  CreatePciDeviceNodes(True);
  if not MemoryOk then
    for Index := 0 to Scratch.Count - 1 do
    begin
      Node := FindPciNode(Scratch.Nodes[Index].Pci);
      if (Node <> nil) and not Scratch.Nodes[Index].IsBridge then
        HoldDeviceNode(Node, DeviceStatusStartFailedResources, 'hot plugged, left without memory');
    end;
  BindDevices;
end;

function DriverStarted(Pci: PPciDevice): Boolean;
var
  Node: PDeviceNode;
begin
  Node := FindPciNode(Pci);
  Result := (Node <> nil) and (Node^.State = DeviceStateStarted);
end;

procedure AddHotplugFunctionsToDmaRemapping;
var
  Functions: array[0..MaximumNodes - 1] of PPciDevice;
  Index: Integer;
begin
  for Index := 0 to Scratch.Count - 1 do
    Functions[Index] := Scratch.Nodes[Index].Pci;
  AddDmaRemapFunctions(Functions, Scratch.Count, True);
end;

function RescanPort(Port: PPciDevice): Integer;
var
  NextBus: Integer;
  Index: Integer;
  MemoryOk: Boolean;
begin
  Result := 0;
  if (SecondaryBus(Port) = 0) or (SubordinateBus(Port) < SecondaryBus(Port)) then
  begin
    SayDevice(Port, 'hot plug: the port has no bus range; nothing scanned');
    Exit;
  end;
  ZeroMemory(@Scratch, SizeOf(Scratch));
  Scratch.Port := Port;
  NextBus := SecondaryBus(Port) + 1;
  Enumerate(Scratch, SecondaryBus(Port), SubordinateBus(Port), -1, NextBus);
  if Scratch.Count = 0 then
    Exit;
  MemoryOk := AssignMemory(Scratch);
  EnableBridges(Scratch);
  DebugBeginMessage;
  DebugWriteTag('pci');
  DebugWrite('hot plug below ');
  DebugWriteHex(Port^.Bus, 2);
  DebugWrite(':');
  DebugWriteHex(Port^.Device, 2);
  DebugWrite('.');
  DebugWriteDecimal(Port^.FunctionNumber);
  DebugWrite(': ');
  DebugWriteDecimal(Scratch.Count);
  DebugWrite(' functions, buses ');
  DebugWriteHex(SecondaryBus(Port), 2);
  DebugWrite('-');
  DebugWriteHex(NextBus - 1, 2);
  if Scratch.UnassignedIo > 0 then
  begin
    DebugWrite(', ');
    DebugWriteDecimal(Scratch.UnassignedIo);
    DebugWrite(' I/O BARs left unassigned');
  end;
  DebugWriteLine('');
  DebugEndMessage;
  { Behind a hot plugged link (USB4, Thunderbolt): in translated
    domains of their own whatever the mode, before any driver starts
    them. }
  AddHotplugFunctionsToDmaRemapping;
  BindArrivedFunctions(MemoryOk);
  for Index := 0 to Scratch.Count - 1 do
  begin
    if Scratch.Nodes[Index].IsBridge then
      Continue;
    if MemoryOk then
      WriteArrival(Scratch.Nodes[Index].Pci, DriverStarted(Scratch.Nodes[Index].Pci))
    else
      SayDevice(Scratch.Nodes[Index].Pci, 'hot plugged, left without memory: not started');
  end;
  Result := Scratch.Count;
end;

function ForgetPciHotplugFunctionsWithoutLink: Integer;
var
  Index: Integer;
  Port: PPciDevice;
begin
  Result := 0;
  for Index := 0 to PciDeviceCount - 1 do
  begin
    Port := PciDeviceAt(Index);
    if IsHotplugPort(Port) and AnythingBelow(Port) and not LinkIsActive(Port) then
    begin
      MarkPciBusesRemoved(Port^.Segment, SecondaryBus(Port), SubordinateBus(Port));
      Inc(Result);
    end;
  end;
end;

{ A slot with a power controller (QEMU's root ports, a PC's hot plug
  slots; a USB4 tunnel's downstream ports have none) leaves a card in it
  unpowered until told: as Linux's pciehp does, the slot is powered and
  its power indicator lit, then the link waited for. True if it was
  powered and the link is up. }
function PowerOnOccupiedSlot(Port: PPciDevice): Boolean;
var
  Capability: Word;
  Control: Word;
  Waited: LongWord;
begin
  Result := False;
  Capability := FindPciCapability(Port, PciCapabilityExpress);
  if (Capability = 0) or
     ((PciRead32(Port, Capability + ExpressSlotCapabilities) and ExpressSlotPowerControllerPresent) = 0) or
     ((PciRead16(Port, Capability + ExpressSlotStatus) and ExpressSlotPresenceDetected) = 0) then
    Exit;
  Control := PciRead16(Port, Capability + ExpressSlotControl);
  if (Control and ExpressSlotPowerOff) = 0 then
    Exit;
  Control := (Control and not (ExpressSlotPowerOff or ExpressSlotPowerIndicatorMask)) or ExpressSlotPowerIndicatorOn;
  PciWrite16(Port, Capability + ExpressSlotControl, Control);
  SayDevice(Port, 'hot plug: a card in the slot, power on');
  Waited := 0;
  while not LinkIsActive(Port) and (Waited < LinkWaitMilliseconds) do
  begin
    SleepMilliseconds(LinkPollMilliseconds);
    Inc(Waited, LinkPollMilliseconds);
  end;
  if not LinkIsActive(Port) then
  begin
    SayDevice(Port, 'hot plug: no link after power on');
    Exit;
  end;
  SleepMilliseconds(LinkSettleMilliseconds);
  Result := True;
end;

{ The drivers of the functions below Port stop, the topmost first (the
  plan of each takes what is below it). }
procedure StopFunctionsBelow(Port: PPciDevice);
var
  Index: LongInt;
  Node: PDeviceNode;
  Pci: PPciDevice;
  Parent: PPciDevice;
  First: Byte;
  Last: Byte;
begin
  First := SecondaryBus(Port);
  Last := SubordinateBus(Port);
  if First = 0 then
    Exit;
  for Index := 0 to DeviceNodeCount - 1 do
  begin
    Node := DeviceNodeAt(Index);
    Pci := PciOfNode(Node);
    if (Pci = nil) or (Node^.State <> DeviceStateStarted) or (Pci^.Segment <> Port^.Segment) or
       (Pci^.Bus < First) or (Pci^.Bus > Last) then
      Continue;
    Parent := PciOfNode(Node^.Parent);
    if (Parent <> nil) and (Parent^.Segment = Port^.Segment) and (Parent^.Bus >= First) and
       (Parent^.Bus <= Last) then
      Continue;
    StopNodesGoingAway(Node);
  end;
end;

{ The slot's attention button was pressed (QEMU's device_del, a button
  by the slot): as Linux's pciehp_disable_slot, the drivers of what is
  below stop, then the slot is powered off and its power indicator put
  out (the card may be pulled), and the functions are gone. True if it
  was pressed. }
function RemoveOnAttention(Port: PPciDevice; Below: Boolean): Boolean;
var
  Capability: Word;
  Control: Word;
begin
  Result := False;
  Capability := FindPciCapability(Port, PciCapabilityExpress);
  if (Capability = 0) or ((PciRead16(Port, Capability + ExpressSlotStatus) and ExpressSlotAttentionPressed) = 0) then
    Exit;
  { Write one to clear. }
  PciWrite16(Port, Capability + ExpressSlotStatus, ExpressSlotAttentionPressed);
  if not Below then
    Exit;
  Result := True;
  SayDevice(Port, 'hot plug: the attention button, the functions below stop and the slot is powered off');
  StopFunctionsBelow(Port);
  if (PciRead32(Port, Capability + ExpressSlotCapabilities) and ExpressSlotPowerControllerPresent) <> 0 then
  begin
    Control := PciRead16(Port, Capability + ExpressSlotControl);
    Control := (Control and not ExpressSlotPowerIndicatorMask) or ExpressSlotPowerOff or ExpressSlotPowerIndicatorOff;
    PciWrite16(Port, Capability + ExpressSlotControl, Control);
  end;
  MarkPciBusesRemoved(Port^.Segment, SecondaryBus(Port), SubordinateBus(Port));
end;

function HotplugPortAbove(Pci: PPciDevice): PPciDevice;
var
  Index: LongInt;
  Port: PPciDevice;
begin
  Result := nil;
  if Pci = nil then
    Exit;
  for Index := 0 to PciDeviceCount - 1 do
  begin
    Port := PciDeviceAt(Index);
    if (Port <> Pci) and (Port^.Segment = Pci^.Segment) and IsHotplugPort(Port) and (SecondaryBus(Port) <> 0) and
       (Pci^.Bus >= SecondaryBus(Port)) and (Pci^.Bus <= SubordinateBus(Port)) then
      { The innermost: the port nearest to Pci. }
      if (Result = nil) or (SecondaryBus(Port) > SecondaryBus(Result)) then
        Result := Port;
  end;
end;

function PowerOffHotplugSlot(Port: PPciDevice): Boolean;
var
  Capability: Word;
  Control: Word;
begin
  Result := False;
  if Port = nil then
    Exit;
  AcquireMutex(RescanLock);
  Capability := FindPciCapability(Port, PciCapabilityExpress);
  if (Capability <> 0) and
     ((PciRead32(Port, Capability + ExpressSlotCapabilities) and ExpressSlotPowerControllerPresent) <> 0) then
  begin
    Control := PciRead16(Port, Capability + ExpressSlotControl);
    Control := (Control and not ExpressSlotPowerIndicatorMask) or ExpressSlotPowerOff or ExpressSlotPowerIndicatorOff;
    PciWrite16(Port, Capability + ExpressSlotControl, Control);
    SayDevice(Port, 'hot plug: ejected, the slot is powered off (the card may be pulled)');
    MarkPciBusesRemoved(Port^.Segment, SecondaryBus(Port), SubordinateBus(Port));
    Result := True;
  end;
  ReleaseMutex(RescanLock);
end;

function RescanPciHotplugPorts: Integer;
var
  Index: Integer;
  Port: PPciDevice;
  Up: Boolean;
  Below: Boolean;
  ResetsBegun: Int64;
  ResetsEnded: Int64;
begin
  Result := 0;
  AcquireMutex(RescanLock);
  Index := 0;
  { The list grows while scanning; ports found below are looked at too. }
  while Index < PciDeviceCount do
  begin
    Port := PciDeviceAt(Index);
    Inc(Index);
    if not IsHotplugPort(Port) then
      Continue;
    Below := AnythingBelow(Port);
    if RemoveOnAttention(Port, Below) then
      Continue;
    { QEMU's root ports have the link up with the slot's power off,
      the card hidden until it is powered. }
    if not Below then
      PowerOnOccupiedSlot(Port);
    { A link down while a bus reset runs (one running when the link was
      read, or begun since) is the reset's. }
    ResetsBegun := LinkResetCount(LinkResetsBegun);
    ResetsEnded := LinkResetCount(LinkResetsEnded);
    Up := LinkIsActive(Port);
    if Up and not Below then
      Inc(Result, RescanPort(Port))
    else if not Up and Below and
            ((ResetsBegun <> ResetsEnded) or (LinkResetCount(LinkResetsBegun) <> ResetsBegun)) then
      SayDevice(Port, 'hot plug: link down during a bus reset, the functions below are kept')
    else if not Up and Below then
    begin
      { Gone already (a surprise removal, a tunnel taken down): marked
        first, so their drivers stop without waiting on the hardware. }
      MarkPciBusesRemoved(Port^.Segment, SecondaryBus(Port), SubordinateBus(Port));
      SayDevice(Port, 'hot plug: link down, the functions below are gone');
      StopFunctionsBelow(Port);
    end;
  end;
  MarkRemovedPciNodes;
  ReleaseMutex(RescanLock);
end;

end.
