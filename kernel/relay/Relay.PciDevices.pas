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
  PCI functions driven from user mode (docs/architecture/
  driver-framework-user-mode-u5.md): a function on a PCI bus bound to a
  relay, its registers, interrupts and DMA granted to the driver host
  through the kernel's checks (DriverBusPciFunction, protocol 1.5).

  The grant reaches:

    - configuration space: read whole, written through the policy table
      of Relay.PciPolicy (a refused register logged once);
    - memory BARs: mapped into the host whole pages at a time
      (ControlGrantMapMemory), uncached or write-combining, never the
      pages of the MSI-X table and pending bits, never a BAR that shares
      a page with something else; or read and written by call
      (ControlGrantReadMemory, ControlGrantWriteMemory) with the MSI-X
      structures refused for writes;
    - I/O BARs by call (ControlGrantPortRead, ControlGrantPortWrite,
      ControlGrantPortScript), with the policy's ports right;
    - its interrupts: the message interrupt (MSI-X entry 0, else MSI;
      edge) and the INTx line (level: masked with the command register's
      interrupt disable bit in the handler when the status register says
      the function asserts, unmasked by the driver's acknowledge), as
      interrupt objects (Relay.Interrupts). A function with neither MSI
      nor the disable bit (PCI before 2.3) gets no INTx: its line, which
      may be shared, could not be silenced for the driver;
    - decoding and bus mastering (ControlGrantEnableDevice,
      ControlGrantEnableDma), the command register being the kernel's;
    - DMA buffers (ControlGrantAllocateDma): zeroed pages, a section of
      them for the host, mapped in an IOMMU domain of the function's own
      (Io.DmaRemapping.EnterGrantDmaDomain: translated, never identity,
      nothing else in it; interrupt remapping on, so DMA cannot forge
      interrupts; the function alone in its group). Without such a
      domain the grant has no DMA unless driver.dma-without-iommu=
      unconfined (Drivers/DmaWithoutIommu) lets bus addresses of the
      pages be used, the device then not DMA-isolated;
    - its reset (ControlGrantResetDevice; Io.PciReset).

  When the instance fails (Relay.Recovery's fence): bus mastering is
  turned off, the function's DMA blocked (the IOMMU's blocking domain),
  every mapping of its BARs in any program redirected to a page of
  nothing, INTx masked. After the host has ended: the hardware
  interrupts are disconnected, the function reset (its strongest method
  but the bus's), then the DMA buffers are unmapped for the device and
  given back, and the DMA unblocked for the next instance. A buffer
  whose function could not be reset is unmapped but not given back: the
  device may still write there, so its pages are counted as leaked and
  never reused. An IOMMU fault from the function turns bus mastering off
  at once and ends the instance (FailureDmaFault).

  Linux's VFIO is the model (drivers/vfio/pci/vfio_pci_core.c,
  vfio_pci_config.c, vfio_pci_intrs.c; drivers/iommu/iommufd): the
  function reset at open and release, INTx masked by DisINTx after
  checking the status bit (vfio_pci_intx_mask, __pci_check_and_mask_intx),
  the MSI-X table not mappable, BARs mapped whole pages. Bindings are
  kept in a table, one per relay record, never freed.
}
unit Relay.PciDevices;

{$mode objfpc}
{$pointermath on}

interface

uses
  Io.DeviceNodes,
  Relay.Types,
  Relay.Index;

{ Binds Node (a PCI function) to a relay running DriverName (publishing
  ClassKind). False if the node is no PCI function or no relay could be
  made. DualMode: a built-in driver's user-mode build. }
function BindPciNodeToRelay(Node: PDeviceNode; DriverName: PChar; ClassKind: LongWord; DualMode: Boolean): Boolean;
{ The node's relay binding stops (its driver's stop): the relay is
  removed (waited for up to 5 s), the function left without decoding or
  bus mastering, back in its earlier DMA domain. }
function StopPciRelayBinding(Node: PDeviceNode): Boolean;
{ The driver service registered a user-mode only driver of PCI
  functions: its description is registered with the device manager. }
procedure RegisterUserModePciDriver(Driver: PIndexedDriver);
{ Whether Node's driver context is a relay binding of this unit (a
  dual-mode built-in's start chose user mode). }
function NodeIsBoundToPciRelay(Node: PDeviceNode): Boolean;
{ The driver service sent the PCI policy of the driver Name: a function
  bound before it came (a dual-mode built-in at boot, before the
  service ran) takes it now, with the DMA and ports it grants. }
procedure PciPolicyArrived(Name: PChar);

implementation

uses
  Abi.SystemCalls,
  PendingDriversAbi,
  Runtime.Memory,
  Runtime.Text,
  Runtime.Atomic,
  Io.TextBuffers,
  Kernel.Events,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.Mutex,
  Kernel.Options,
  Kernel.Clock,
  Kernel.Interrupts,
  Kernel.Arch.TrapFrame,
  Memory.Layout,
  Memory.KernelHeap,
  Memory.PhysicalPages,
  Memory.DeviceMapping,
  Objects.Manager,
  Objects.Sections,
  Processes.Handles,
  Processes.Process,
  Processes.Thread,
  Processes.AddressSpace,
  Processes.DeviceMappings,
  Hal.PortIo,
  Io.Pci,
  Io.PciBus,
  Io.PciReset,
  Io.PciMessageInterrupts,
  Io.PciLineInterrupts,
  Io.DmaRemapping,
  Io.Dma,
  Io.PlatformDevices,
  Io.DeviceMatching,
  Io.DeviceManager,
  Relay.Devices,
  Relay.Interrupts,
  Relay.PciPolicy,
  Relay.Buses,
  Relay.Trace,
  Debug.Output;

const
  MaximumBindings = RelayMaximumRelays;
  RemovalWaitMilliseconds = 5000;
  OptionDmaWithoutIommu = 'driver.dma-without-iommu';
  PciStatusInterrupt = $0008;
  PciCapabilityPowerManagement = $01;
  PciCapabilityVendor = $09;
  PciExtendedCapabilityVendor = $000B;
  PciCapabilityPointer = $34;
  PciStatusCapabilities = $0010;
  MsixTableOffsetRegister = 4;
  MsixPendingOffsetRegister = 8;
  MsixBarMask = $7;
  MsiControlRegister = 2;
  Msi64Bit = $0080;
  MsiPerVector = $0100;
  { Refusals logged once each: one bit per 4 bytes of configuration
    space. }
  RefusalBitsWords = 4096 div 4 div 32;

type
  PPciBinding = ^TPciBinding;

  TBindingBar = record
    Present: Boolean;
    Bar: TPciBar;
    { Memory BARs: the kernel's mapping (uncached), for calls. }
    Kernel: PByte;
    { Not page-exclusive: never mapped into a host. }
    Mappable: Boolean;
    Prefetchable: Boolean;
  end;

  TBindingInterrupt = record
    Binding: PPciBinding;
    Source: TInterruptSource;
    { Connected to the hardware (a vector or the line). }
    Hardware: Boolean;
    { INTx: masked for the driver (command bit 10 set by the kernel). }
    Masked: Boolean;
  end;
  PBindingInterrupt = ^TBindingInterrupt;

  TDmaGrantBuffer = record
    InUse: Boolean;
    DeviceAddress: QWord;
    PageCount: QWord;
    { Our reference of each page (the section has its own). }
    Pages: PQWord;
    { Unconfined DMA: the pages are one physical run. }
    Contiguous: Boolean;
  end;

  TPciBinding = record
    InUse: Boolean;
    Gone: Boolean;
    NodeId: QWord;
    Node: PDeviceNode;
    Pci: PPciDevice;
    Relay: PRelay;
    Bars: array[0..GrantPciBarCount - 1] of TBindingBar;
    Layout: TPciConfigLayout;
    Policy: TPciWritePolicy;
    MessageKind: LongWord;
    MsixTableBar: LongWord;
    MsixTableOffset: LongWord;
    MsixTableBytes: LongWord;
    MsixPendingBar: LongWord;
    MsixPendingOffset: LongWord;
    MsixPendingBytes: LongWord;
    HasLine: Boolean;
    Message: TBindingInterrupt;
    Line: TBindingInterrupt;
    { The command register as the kernel keeps it: decoding and bus
      mastering as granted (the interrupt disable bit is added while
      INTx is masked). }
    Command: Word;
    DmaMode: LongWord;
    DmaRefusal: LongWord;
    Remap: PDmaRemapDevice;
    Attributes: TDmaAttributes;
    BufferLock: TMutex;
    Buffers: array[0..GrantDmaMaximumBuffers - 1] of TDmaGrantBuffer;
    DmaBytes: QWord;
    LeakedPages: QWord;
    { The last reset failed: buffers are leaked, not given back. }
    ResetFailed: Boolean;
    ResetMethods: LongWord;
    { The page every redirected BAR mapping shows once fenced. }
    Nothing: TPhysicalAddress;
    MappedSomething: Boolean;
    Fenced: Boolean;
    Refused: array[0..RefusalBitsWords - 1] of LongWord;
    { The driver service's policy for it was there (else it is taken
      when it comes, before the driver's entry: PciPolicyArrived). }
    PolicyLoaded: Boolean;
  end;

var
  Bindings: array[0..MaximumBindings - 1] of TPciBinding;
  BindingsLock: TSpinLock;
  DescriptionLock: TMutex;
  BindingsReady: Boolean = False;
  MessageOperations: TInterruptSourceOperations;
  LineOperations: TInterruptSourceOperations;

procedure MakeBindingsReady; forward;

{ The kernel's mappings of the BARs (ReadBars'). }
procedure UnmapBars(Binding: PPciBinding);
var
  Index: LongInt;
begin
  for Index := 0 to GrantPciBarCount - 1 do
    if Binding^.Bars[Index].Present and (Binding^.Bars[Index].Kernel <> nil) then
    begin
      UnmapDeviceMemory(Binding^.Bars[Index].Kernel, RoundUpToPage(Binding^.Bars[Index].Bar.SizeInBytes));
      Binding^.Bars[Index].Kernel := nil;
    end;
end;
function GrantKindsOf(Binding: PPciBinding): LongWord; forward;

function RelayOfPciNode(NodeId: QWord): PRelay;
var
  Index: LongInt;
begin
  Result := nil;
  if not BindingsReady then
    Exit;
  for Index := 0 to MaximumBindings - 1 do
    if Bindings[Index].InUse and (Bindings[Index].NodeId = NodeId) and not Bindings[Index].Gone and
       (Bindings[Index].Relay <> nil) then
      Exit(Bindings[Index].Relay);
end;

var
  { Taken by a binding while it reads its policy and makes its relay,
    and by PciPolicyArrived. }
  PolicyLock: TMutex;

function ClaimBinding: PPciBinding;
var
  Index: LongInt;
  PreviousLevel: TPriorityLevel;
begin
  MakeBindingsReady;
  Result := nil;
  PreviousLevel := AcquireSpinLock(BindingsLock);
  for Index := 0 to MaximumBindings - 1 do
    if not Bindings[Index].InUse or (Bindings[Index].Gone and (Bindings[Index].Relay <> nil) and
       Bindings[Index].Relay^.WorkerEnded) then
    begin
      Bindings[Index].InUse := True;
      Result := @Bindings[Index];
      Break;
    end;
  ReleaseSpinLock(BindingsLock, PreviousLevel);
end;

{ --- The command register ------------------------------------------------------------- }

procedure WriteCommand(Binding: PPciBinding);
var
  Value: Word;
begin
  Value := Binding^.Command;
  if Binding^.Line.Masked or not Binding^.Line.Hardware then
    Value := Value or PciCommandInterruptDisable;
  PciWrite16(Binding^.Pci, PciConfigurationCommand, Value);
end;

{ --- Interrupts -------------------------------------------------------------------------- }

{ The message interrupt's handler: at interrupt level, nothing but
  InterruptSourceFired. }
procedure HandleMessageInterrupt(Frame: PTrapFrame; Context: Pointer);
begin
  InterruptSourceFired(@PBindingInterrupt(Context)^.Source);
end;

{ The INTx handler (the line may be shared): the function's interrupt
  status says whether it asserts; if so it is masked with the disable
  bit (InterruptSourceFired calls MaskLine) for the driver. }
procedure HandleLineInterrupt(Frame: PTrapFrame; Context: Pointer);
var
  Interrupt: PBindingInterrupt;
begin
  Interrupt := PBindingInterrupt(Context);
  if Interrupt^.Masked then
    Exit;
  if (PciRead16(Interrupt^.Binding^.Pci, PciConfigurationStatus) and PciStatusInterrupt) = 0 then
    Exit;
  InterruptSourceFired(@Interrupt^.Source);
end;

procedure NoMask(Context: Pointer);
begin
end;

function NeverAsserting(Context: Pointer): Boolean;
begin
  Result := False;
end;

{ Any level: one config write (the command register). Racing a passive
  write of the register at worst unmasks a line still asserting, which
  fires (and masks) again. }
procedure MaskLine(Context: Pointer);
var
  Interrupt: PBindingInterrupt;
begin
  Interrupt := PBindingInterrupt(Context);
  Interrupt^.Masked := True;
  PciWrite16(Interrupt^.Binding^.Pci, PciConfigurationCommand,
    Interrupt^.Binding^.Command or PciCommandInterruptDisable);
end;

procedure UnmaskLine(Context: Pointer);
var
  Interrupt: PBindingInterrupt;
begin
  Interrupt := PBindingInterrupt(Context);
  if Interrupt^.Binding^.Fenced then
    Exit;
  Interrupt^.Masked := False;
  WriteCommand(Interrupt^.Binding);
end;

function LineIsAsserting(Context: Pointer): Boolean;
begin
  Result := (PciRead16(PBindingInterrupt(Context)^.Binding^.Pci, PciConfigurationStatus) and
    PciStatusInterrupt) <> 0;
end;

function ConnectMessageHardware(Binding: PPciBinding): Boolean;
var
  Kind: TPciInterruptKind;
begin
  if Binding^.Message.Hardware then
    Exit(True);
  Kind := ConnectPciInterrupt(Binding^.Pci, @HandleMessageInterrupt, @Binding^.Message);
  Binding^.Message.Hardware := Kind <> PciInterruptNone;
  Result := Binding^.Message.Hardware;
end;

function ConnectLineHardware(Binding: PPciBinding): Boolean;
begin
  if Binding^.Line.Hardware then
    Exit(True);
  { Masked until the driver connects its object and acknowledges. }
  Binding^.Line.Masked := True;
  Binding^.Line.Hardware := ConnectPciLineInterrupt(Binding^.Pci, @HandleLineInterrupt, @Binding^.Line);
  Result := Binding^.Line.Hardware;
  if Result then
    Binding^.Line.Masked := False;
  WriteCommand(Binding);
end;

procedure DisconnectHardware(Binding: PPciBinding);
begin
  if Binding^.Message.Hardware then
  begin
    DisconnectPciMessageInterrupt(Binding^.Pci, @HandleMessageInterrupt, @Binding^.Message);
    Binding^.Message.Hardware := False;
  end;
  if Binding^.Line.Hardware then
  begin
    Binding^.Line.Masked := True;
    WriteCommand(Binding);
    DisconnectPciLineInterrupt(Binding^.Pci, @HandleLineInterrupt, @Binding^.Line);
    Binding^.Line.Hardware := False;
  end;
end;

function InterruptSourceOf(Context: Pointer; Index: LongWord): PInterruptSource;
var
  Binding: PPciBinding;
begin
  Result := nil;
  Binding := PPciBinding(Context);
  if Binding^.Gone or Binding^.Fenced then
    Exit;
  if (Index = GrantPciMessageResource) and (Binding^.MessageKind <> GrantPciMessageNone) then
  begin
    if ConnectMessageHardware(Binding) then
      Result := @Binding^.Message.Source;
  end
  else if (Index = GrantPciLineResource) and Binding^.HasLine then
  begin
    { One of the two: a function signalling by message has its line
      off (ConnectPciInterrupt turned it off). }
    if Binding^.Message.Hardware then
      Exit;
    if ConnectLineHardware(Binding) then
      Result := @Binding^.Line.Source;
  end;
end;

{ --- Description and registers ------------------------------------------------------- }

procedure DescribeDevice(Context: Pointer; var Description: TAbiGrantDescription);
var
  Binding: PPciBinding;
  Index: LongWord;
begin
  Binding := PPciBinding(Context);
  CopyText(@Description.Identifier[0], @Binding^.Relay^.Identifier[0], SizeOf(Description.Identifier));
  Description.ResourceCount := GrantMaximumResources;
  for Index := 0 to GrantPciBarCount - 1 do
    if Binding^.Bars[Index].Present then
    begin
      if Binding^.Bars[Index].Bar.IsIoPort then
        Description.Resources[Index].Kind := GrantResourcePorts
      else
        Description.Resources[Index].Kind := GrantResourceMemory;
      Description.Resources[Index].Length := Binding^.Bars[Index].Bar.SizeInBytes;
      if Binding^.Bars[Index].Mappable then
        Description.Resources[Index].Flags := Description.Resources[Index].Flags or GrantResourceMappable;
      if Binding^.Bars[Index].Prefetchable then
        Description.Resources[Index].Flags := Description.Resources[Index].Flags or GrantResourcePrefetchable;
      if Binding^.Bars[Index].Bar.Is64Bit then
        Description.Resources[Index].Flags := Description.Resources[Index].Flags or GrantResource64Bit;
    end;
  if Binding^.MessageKind <> GrantPciMessageNone then
  begin
    Description.Resources[GrantPciMessageResource].Kind := GrantResourceInterrupt;
    Description.Resources[GrantPciMessageResource].Length := 1;
  end;
  if Binding^.HasLine then
  begin
    Description.Resources[GrantPciLineResource].Kind := GrantResourceInterrupt;
    Description.Resources[GrantPciLineResource].Flags := GrantResourceLevelTriggered;
    Description.Resources[GrantPciLineResource].Length := 1;
  end;
end;

function RangesOverlap(First, Bytes, OtherFirst, OtherBytes: QWord): Boolean;
begin
  Result := (Bytes > 0) and (OtherBytes > 0) and (First < OtherFirst + OtherBytes) and (OtherFirst < First + Bytes);
end;

{ [Offset, Offset + Bytes) of BAR Index touches the MSI-X table or
  pending bits (rounded out to pages when Pages). }
function TouchesMessageTables(Binding: PPciBinding; Index: LongWord; Offset, Bytes: QWord; Pages: Boolean): Boolean;
var
  First: QWord;
  Size: QWord;
begin
  Result := False;
  if Binding^.MessageKind <> GrantPciMessageMsix then
    Exit;
  if Binding^.MsixTableBar = Index then
  begin
    First := Binding^.MsixTableOffset;
    Size := Binding^.MsixTableBytes;
    if Pages then
    begin
      Size := RoundUpToPage(First + Size) - (First and not QWord(PageOffsetMask));
      First := First and not QWord(PageOffsetMask);
    end;
    if RangesOverlap(Offset, Bytes, First, Size) then
      Exit(True);
  end;
  if Binding^.MsixPendingBar = Index then
  begin
    First := Binding^.MsixPendingOffset;
    Size := Binding^.MsixPendingBytes;
    if Pages then
    begin
      Size := RoundUpToPage(First + Size) - (First and not QWord(PageOffsetMask));
      First := First and not QWord(PageOffsetMask);
    end;
    if RangesOverlap(Offset, Bytes, First, Size) then
      Exit(True);
  end;
end;

function CheckBarAccess(Binding: PPciBinding; Index: LongWord; Offset: QWord; Width: LongWord;
  WantPorts: Boolean): LongInt;
begin
  if Binding^.Gone or Binding^.Fenced then
    Exit(ErrorNoDevice);
  if (Index >= GrantPciBarCount) or not Binding^.Bars[Index].Present then
    Exit(ErrorInvalidArgument);
  if Binding^.Bars[Index].Bar.IsIoPort <> WantPorts then
    Exit(ErrorInvalidArgument);
  if not (Width in [1, 2, 4]) or ((Offset mod Width) <> 0) or
     (Offset + Width > Binding^.Bars[Index].Bar.SizeInBytes) then
    Exit(ErrorInvalidArgument);
  if WantPorts and ((Binding^.Policy.Rights and DriverPciRightPorts) = 0) then
    Exit(ErrorAccessDenied);
  if not WantPorts and (Binding^.Bars[Index].Kernel = nil) then
    Exit(ErrorNoDevice);
  Result := ErrorNone;
end;

function ReadBar(Binding: PPciBinding; Index: LongWord; Offset: QWord; Width: LongWord): QWord;
var
  Port: Word;
  Address: PByte;
begin
  if Binding^.Bars[Index].Bar.IsIoPort then
  begin
    Port := Word(Binding^.Bars[Index].Bar.PhysicalAddress + Offset);
    case Width of
      1: Result := ReadPortByte(Port);
      2: Result := ReadPortWord(Port);
    else
      Result := ReadPortLongWord(Port);
    end;
  end
  else
  begin
    Address := Binding^.Bars[Index].Kernel + Offset;
    case Width of
      1: Result := PByte(Address)^;
      2: Result := PWord(Address)^;
    else
      Result := PLongWord(Address)^;
    end;
  end;
end;

procedure WriteBar(Binding: PPciBinding; Index: LongWord; Offset: QWord; Width: LongWord; Value: QWord);
var
  Port: Word;
  Address: PByte;
begin
  if Binding^.Bars[Index].Bar.IsIoPort then
  begin
    Port := Word(Binding^.Bars[Index].Bar.PhysicalAddress + Offset);
    case Width of
      1: WritePortByte(Port, Byte(Value));
      2: WritePortWord(Port, Word(Value));
    else
      WritePortLongWord(Port, LongWord(Value));
    end;
  end
  else
  begin
    Address := Binding^.Bars[Index].Kernel + Offset;
    case Width of
      1: PByte(Address)^ := Byte(Value);
      2: PWord(Address)^ := Word(Value);
    else
      PLongWord(Address)^ := LongWord(Value);
    end;
  end;
end;

function ReadRegisterOf(Context: Pointer; Index: LongWord; Offset: QWord; Width: LongWord; out Value: QWord): LongInt;
var
  Binding: PPciBinding;
begin
  Value := 0;
  Binding := PPciBinding(Context);
  Result := CheckBarAccess(Binding, Index, Offset, Width, False);
  if Result = ErrorNone then
    Value := ReadBar(Binding, Index, Offset, Width);
end;

function WriteRegisterOf(Context: Pointer; Index: LongWord; Offset: QWord; Width: LongWord; Value: QWord): LongInt;
var
  Binding: PPciBinding;
begin
  Binding := PPciBinding(Context);
  Result := CheckBarAccess(Binding, Index, Offset, Width, False);
  if Result <> ErrorNone then
    Exit;
  { The MSI-X table and pending bits are the kernel's. }
  if TouchesMessageTables(Binding, Index, Offset, Width, False) then
    Exit(ErrorAccessDenied);
  WriteBar(Binding, Index, Offset, Width, Value);
end;

{ --- DMA --------------------------------------------------------------------------------- }

procedure GiveBack(Binding: PPciBinding; var Buffer: TDmaGrantBuffer);
var
  Index: QWord;
begin
  for Index := 1 to Buffer.PageCount do
    FreePhysicalPage(Buffer.Pages[Index - 1]);
end;

procedure DropBuffer(Binding: PPciBinding; var Buffer: TDmaGrantBuffer; Leak: Boolean);
begin
  if not Buffer.InUse then
    Exit;
  if Binding^.DmaMode = GrantDmaTranslated then
    UnmapDmaPages(Binding^.Remap, Buffer.DeviceAddress, Buffer.PageCount * PageSize);
  if Leak then
    Inc(Binding^.LeakedPages, Buffer.PageCount)
  else
    GiveBack(Binding, Buffer);
  Dec(Binding^.DmaBytes, Buffer.PageCount * PageSize);
  FreeKernelMemory(Buffer.Pages);
  Buffer.Pages := nil;
  Buffer.InUse := False;
end;

procedure DropAllBuffers(Binding: PPciBinding; Leak: Boolean);
var
  Index: LongWord;
begin
  AcquireMutex(Binding^.BufferLock);
  for Index := 0 to GrantDmaMaximumBuffers - 1 do
    DropBuffer(Binding, Binding^.Buffers[Index], Leak);
  ReleaseMutex(Binding^.BufferLock);
end;

{ The pages of a buffer: one by one in a translated domain (below 4 GiB
  for a 32-bit engine is the device address's matter there), else one
  physical run the device reaches. 0 pages given: none. }
function AllocatePages(Binding: PPciBinding; PageCount: QWord; Below4GiB: Boolean; Pages: PQWord): Boolean;
var
  Index: QWord;
  Taken: QWord;
  Constraints: TPhysicalRunConstraints;
  First: TPhysicalAddress;
begin
  Result := False;
  if Binding^.DmaMode = GrantDmaTranslated then
  begin
    for Index := 1 to PageCount do
    begin
      Pages[Index - 1] := AllocateZeroedPhysicalPage(PageUsageGeneral);
      if Pages[Index - 1] = 0 then
      begin
        for Taken := 1 to Index - 1 do { unsigned-loop: Index is at least 1 here }
          FreePhysicalPage(Pages[Taken - 1]);
        Exit;
      end;
    end;
    Exit(True);
  end;
  SetPhysicalRunConstraints(Constraints, PageCount);
  Constraints.Limit := DmaPhysicalLimit(Binding^.Attributes) - 1;
  if Below4GiB and (Constraints.Limit > QWord($FFFFFFFF)) then
    Constraints.Limit := QWord($FFFFFFFF);
  First := AllocatePhysicalRun(Constraints, PageUsageGeneral, True);
  if First = 0 then
    Exit;
  for Index := 1 to PageCount do
    Pages[Index - 1] := First + (Index - 1) * PageSize;
  Result := True;
end;

function AllocateDmaOf(Binding: PPciBinding; var Request: TAbiGrantDmaBuffer; out Handle: Int64): LongInt;
var
  Slot: LongInt;
  Index: LongInt;
  PageCount: QWord;
  Pages: PQWord;
  Section: PSectionObject;
  DeviceAddress: QWord;
  Direction: TDmaDirection;
  Limit: QWord;
  Below4GiB: Boolean;
  Process: PProcess;
begin
  Handle := -1;
  if Binding^.DmaMode = GrantDmaNone then
    Exit(ErrorAccessDenied);
  if (Request.Bytes = 0) or (Request.Bytes > GrantDmaMaximumBytes) or
     ((Request.Flags and not (GrantDmaDeviceReadOnly or GrantDma32Bit)) <> 0) then
    Exit(ErrorInvalidArgument);
  PageCount := RoundUpToPage(Request.Bytes) shr PageShift;
  AcquireMutex(Binding^.BufferLock);
  Slot := -1;
  for Index := 0 to GrantDmaMaximumBuffers - 1 do
    if not Binding^.Buffers[Index].InUse then
    begin
      Slot := Index;
      Break;
    end;
  if (Slot < 0) or (Binding^.DmaBytes + PageCount * PageSize > GrantDmaMaximumTotal) then
  begin
    ReleaseMutex(Binding^.BufferLock);
    Exit(ErrorNoSpace);
  end;
  Pages := AllocateZeroedKernelMemory(PageCount * SizeOf(QWord));
  Below4GiB := (Request.Flags and GrantDma32Bit) <> 0;
  if (Pages = nil) or not AllocatePages(Binding, PageCount, Below4GiB, Pages) then
  begin
    ReleaseMutex(Binding^.BufferLock);
    if Pages <> nil then
      FreeKernelMemory(Pages);
    Exit(ErrorOutOfMemory);
  end;
  if (Request.Flags and GrantDmaDeviceReadOnly) <> 0 then
    Direction := DmaToDevice
  else
    Direction := DmaBidirectional;
  if Binding^.DmaMode = GrantDmaTranslated then
  begin
    Limit := Binding^.Attributes.BusAddressLimit;
    if Below4GiB and ((Limit = 0) or (Limit > QWord($100000000))) then
      Limit := QWord($100000000);
    if not MapDmaPageList(Binding^.Remap, Pages, PageCount, Direction, 0, Limit, DeviceAddress) then
    begin
      Binding^.Buffers[Slot].Pages := Pages;
      Binding^.Buffers[Slot].PageCount := PageCount;
      GiveBack(Binding, Binding^.Buffers[Slot]);
      Binding^.Buffers[Slot].Pages := nil;
      ReleaseMutex(Binding^.BufferLock);
      FreeKernelMemory(Pages);
      Exit(ErrorNoSpace);
    end;
  end
  else if not TranslateDmaAddress(Binding^.Attributes, Pages[0], PageCount * PageSize, DeviceAddress) then
  begin
    Binding^.Buffers[Slot].Pages := Pages;
    Binding^.Buffers[Slot].PageCount := PageCount;
    GiveBack(Binding, Binding^.Buffers[Slot]);
    Binding^.Buffers[Slot].Pages := nil;
    ReleaseMutex(Binding^.BufferLock);
    FreeKernelMemory(Pages);
    Exit(ErrorNoSpace);
  end;
  Binding^.Buffers[Slot].InUse := True;
  Binding^.Buffers[Slot].Pages := Pages;
  Binding^.Buffers[Slot].PageCount := PageCount;
  Binding^.Buffers[Slot].DeviceAddress := DeviceAddress;
  Binding^.Buffers[Slot].Contiguous := Binding^.DmaMode <> GrantDmaTranslated;
  Inc(Binding^.DmaBytes, PageCount * PageSize);
  ReleaseMutex(Binding^.BufferLock);
  { The host's view: a section of the same pages (each referenced
    again), which it maps. }
  Section := CreateSectionOverPages(Pages, PageCount);
  Result := ErrorOutOfMemory;
  if Section <> nil then
  begin
    Process := CurrentProcess;
    AcquireMutex(Process^.Lock);
    Handle := InsertHandle(Process^.Handles, HandleKindSection, Section, 0);
    ReleaseMutex(Process^.Lock);
    DereferenceObject(Section);
    if Handle >= 0 then
      Result := ErrorNone
    else
      Result := ErrorTooManyHandles;
  end;
  if Result <> ErrorNone then
  begin
    AcquireMutex(Binding^.BufferLock);
    DropBuffer(Binding, Binding^.Buffers[Slot], False);
    ReleaseMutex(Binding^.BufferLock);
    Handle := -1;
    Exit;
  end;
  Request.DeviceAddress := DeviceAddress;
  Request.Bytes := PageCount * PageSize;
end;

function FreeDmaOf(Binding: PPciBinding; constref Request: TAbiGrantDmaBuffer): LongInt;
var
  Index: LongWord;
begin
  Result := ErrorInvalidArgument;
  AcquireMutex(Binding^.BufferLock);
  for Index := 0 to GrantDmaMaximumBuffers - 1 do
    if Binding^.Buffers[Index].InUse and (Binding^.Buffers[Index].DeviceAddress = Request.DeviceAddress) then
    begin
      { Freed while bus mastering is on: the driver says the device is
        done with it; the IOMMU's caches are invalidated before the
        pages go (strict). }
      DropBuffer(Binding, Binding^.Buffers[Index], False);
      Result := ErrorNone;
      Break;
    end;
  ReleaseMutex(Binding^.BufferLock);
end;

procedure HandleDmaFault(Device: PDmaRemapDevice; Address: QWord; IsWrite: Boolean; Context: Pointer);
var
  Binding: PPciBinding;
  Relay: PRelay;
begin
  Binding := PPciBinding(Context);
  { At once: no more of its DMA. }
  Binding^.Command := Binding^.Command and not PciCommandBusMaster;
  WriteCommand(Binding);
  Relay := Binding^.Relay;
  if Relay = nil then
    Exit;
  Relay^.DmaFaulted := True;
  SignalEvent(Relay^.Work);
end;

{ The grant's DMA, at binding: a domain of its own, or unconfined where
  allowed, or none. }
procedure ChooseDma(Binding: PPciBinding);
var
  Value: array[0..15] of Char;
begin
  Binding^.DmaMode := GrantDmaNone;
  Binding^.Remap := nil;
  GetPciDmaAttributes(Binding^.Pci, Binding^.Attributes);
  if (Binding^.Policy.Rights and DriverPciRightDma) = 0 then
  begin
    Binding^.DmaRefusal := GrantDmaRefusedNotAsked;
    Exit;
  end;
  Binding^.Remap := EnterGrantDmaDomain(Binding^.Pci, Binding^.DmaRefusal);
  if Binding^.Remap <> nil then
  begin
    Binding^.DmaMode := GrantDmaTranslated;
    Binding^.Attributes.Remapping := Binding^.Remap;
    SetDmaFaultHandler(Binding^.Pci, @HandleDmaFault, Binding);
    Exit;
  end;
  { No domain of its own. A function in a translated domain shared with
    others (or whose IOMMU cannot remap interrupts) has no unconfined
    DMA either: its addresses are not bus addresses. }
  if DmaRemappingIsActive and (DmaRemapDeviceOf(Binding^.Pci) <> nil) and
     (DmaRemappingMode = DmaRemappingTranslated) then
    Exit;
  if GetKernelOptionValue(OptionDmaWithoutIommu, @Value[0], SizeOf(Value)) and
     TextIsEqual(@Value[0], 'unconfined') then
  begin
    Binding^.DmaMode := GrantDmaUnconfined;
    Binding^.DmaRefusal := 0;
  end;
end;

{ --- Configuration space ----------------------------------------------------------------- }

procedure AddRange(var Count: LongWord; var Ranges: array of TPciCapabilityRange; Offset, Bytes: LongWord);
begin
  if Count > LongWord(High(Ranges)) then
    Exit;
  Ranges[Count].Offset := Offset;
  Ranges[Count].Bytes := Bytes;
  Inc(Count);
end;

procedure ReadLayout(Binding: PPciBinding);
var
  Pci: PPciDevice;
  Offset: LongWord;
  Steps: LongWord;
  Id: Byte;
  Control: Word;
  Header: LongWord;
  Length: LongWord;
  Bytes: LongWord;
begin
  Pci := Binding^.Pci;
  FillMemory(@Binding^.Layout, SizeOf(Binding^.Layout), 0);
  Binding^.Layout.ConfigurationBytes := 256;
  if (PciRead16(Pci, PciConfigurationStatus) and PciStatusCapabilities) <> 0 then
  begin
    Offset := PciRead8(Pci, PciCapabilityPointer) and $FC;
    Steps := 0;
    while (Offset >= $40) and (Offset < $100) and (Steps < 48) do
    begin
      Id := PciRead8(Pci, Offset);
      AddRange(Binding^.Layout.HeaderCount, Binding^.Layout.Headers, Offset, 2);
      case Id of
        PciCapabilityPowerManagement: Binding^.Layout.PowerOffset := Offset;
        PciCapabilityMessageInterrupts:
          begin
            Binding^.Layout.MsiOffset := Offset;
            Control := PciRead16(Pci, Offset + MsiControlRegister);
            Bytes := 10;
            if (Control and Msi64Bit) <> 0 then
              Bytes := 14;
            if (Control and MsiPerVector) <> 0 then
              Inc(Bytes, 10);
            Binding^.Layout.MsiBytes := Bytes;
          end;
        PciCapabilityExtendedMessageInterrupts: Binding^.Layout.MsixOffset := Offset;
        PciCapabilityExpress: Binding^.Layout.ExpressOffset := Offset;
        PciCapabilityVendor:
          begin
            Length := PciRead8(Pci, Offset + 2);
            if Length > 2 then
              AddRange(Binding^.Layout.VendorCount, Binding^.Layout.Vendor, Offset + 2, Length - 2);
          end;
      end;
      Offset := PciRead8(Pci, Offset + 1) and $FC;
      Inc(Steps);
    end;
  end;
  if Binding^.Layout.ExpressOffset <> 0 then
  begin
    Binding^.Layout.ConfigurationBytes := 4096;
    Offset := $100;
    Steps := 0;
    while (Offset >= $100) and (Offset < $1000) and (Steps < 96) do
    begin
      Header := PciRead32(Pci, Offset);
      if (Header = 0) or (Header = $FFFFFFFF) then
        Break;
      AddRange(Binding^.Layout.HeaderCount, Binding^.Layout.Headers, Offset, 4);
      if (Header and $FFFF) = PciExtendedCapabilityVendor then
      begin
        { The vendor header (id, revision, length in its top 12 bits). }
        Length := PciRead32(Pci, Offset + 4) shr 20;
        AddRange(Binding^.Layout.HeaderCount, Binding^.Layout.Headers, Offset + 4, 4);
        if Length > 8 then
          AddRange(Binding^.Layout.ExtendedVendorCount, Binding^.Layout.ExtendedVendor, Offset + 8, Length - 8);
      end;
      Offset := (Header shr 20) and $FFC;
      Inc(Steps);
    end;
  end;
end;

procedure ReadMessageTables(Binding: PPciBinding);
var
  Pci: PPciDevice;
  Control: Word;
  Location: LongWord;
begin
  Pci := Binding^.Pci;
  Binding^.MessageKind := GrantPciMessageNone;
  if Binding^.Layout.MsixOffset <> 0 then
  begin
    Binding^.MessageKind := GrantPciMessageMsix;
    Control := PciRead16(Pci, Binding^.Layout.MsixOffset + 2);
    Location := PciRead32(Pci, Binding^.Layout.MsixOffset + MsixTableOffsetRegister);
    Binding^.MsixTableBar := Location and MsixBarMask;
    Binding^.MsixTableOffset := Location and not LongWord(MsixBarMask);
    Binding^.MsixTableBytes := ((Control and $7FF) + 1) * 16;
    Location := PciRead32(Pci, Binding^.Layout.MsixOffset + MsixPendingOffsetRegister);
    Binding^.MsixPendingBar := Location and MsixBarMask;
    Binding^.MsixPendingOffset := Location and not LongWord(MsixBarMask);
    Binding^.MsixPendingBytes := (((Control and $7FF) + 1 + 63) div 64) * 8;
  end
  else if Binding^.Layout.MsiOffset <> 0 then
    Binding^.MessageKind := GrantPciMessageMsi;
end;

procedure NoteConfigRefused(Binding: PPciBinding; Offset, Width: LongWord; Verdict: TPciConfigVerdict);
var
  Word32: LongWord;
  Bit: LongWord;
begin
  Word32 := Offset shr 2;
  if Word32 >= RefusalBitsWords * 32 then
    Exit;
  Bit := LongWord(1) shl (Word32 and 31);
  if (Binding^.Refused[Word32 shr 5] and Bit) <> 0 then
    Exit;
  Binding^.Refused[Word32 shr 5] := Binding^.Refused[Word32 shr 5] or Bit;
  DebugBeginMessage;
  DebugWriteTag('relay');
  DebugWrite(@Binding^.Relay^.DriverName[0]);
  DebugWrite(': configuration write at 0x');
  DebugWriteHex(Offset, 3);
  DebugWrite(' (');
  DebugWriteDecimal(Width);
  DebugWrite(' bytes) refused: ');
  DebugWriteLine(PciConfigVerdictText(Verdict));
  DebugEndMessage;
end;

function ReadConfigValue(Pci: PPciDevice; Offset, Width: LongWord): LongWord;
begin
  case Width of
    1: Result := PciRead8(Pci, Offset);
    2: Result := PciRead16(Pci, Offset);
  else
    Result := PciRead32(Pci, Offset);
  end;
end;

function AccessConfig(Binding: PPciBinding; Write: Boolean; var Request: TAbiGrantPciConfig): LongInt;
var
  Verdict: TPciConfigVerdict;
  Current: LongWord;
  Written: LongWord;
begin
  if not (Request.Width in [1, 2, 4]) or ((Request.Offset mod Request.Width) <> 0) or
     (Request.Offset + Request.Width > Binding^.Layout.ConfigurationBytes) then
    Exit(ErrorInvalidArgument);
  if not Write then
  begin
    Request.Value := ReadConfigValue(Binding^.Pci, Request.Offset, Request.Width);
    Exit(ErrorNone);
  end;
  Current := ReadConfigValue(Binding^.Pci, Request.Offset, Request.Width);
  Verdict := CheckPciConfigWrite(Binding^.Layout, Binding^.Policy, Request.Offset, Request.Width,
    LongWord(Request.Value), Current, Written);
  if not (Verdict in [PciWriteAllowed, PciWriteMasked]) then
  begin
    NoteConfigRefused(Binding, Request.Offset, Request.Width, Verdict);
    Exit(ErrorAccessDenied);
  end;
  case Request.Width of
    1: PciWrite8(Binding^.Pci, Request.Offset, Byte(Written));
    2: PciWrite16(Binding^.Pci, Request.Offset, Word(Written));
  else
    PciWrite32(Binding^.Pci, Request.Offset, Written);
  end;
  Result := ErrorNone;
end;

{ --- Mapping BARs into the host ------------------------------------------------------- }

function MapMemoryOf(Binding: PPciBinding; var Request: TAbiGrantMapMemory): LongInt;
var
  Bar: ^TBindingBar;
  Start: QWord;
begin
  Start := 0;
  if Binding^.Fenced or Binding^.Gone then
    Exit(ErrorNoDevice);
  if (Request.Index >= GrantPciBarCount) or ((Request.Flags and not GrantMapWriteCombining) <> 0) then
    Exit(ErrorInvalidArgument);
  Bar := @Binding^.Bars[Request.Index];
  if not Bar^.Present or Bar^.Bar.IsIoPort then
    Exit(ErrorInvalidArgument);
  if not Bar^.Mappable then
    Exit(ErrorAccessDenied);
  if (Request.Length = 0) or ((Request.Offset and PageOffsetMask) <> 0) or
     ((Request.Length and PageOffsetMask) <> 0) or (Request.Offset >= Bar^.Bar.SizeInBytes) or
     (Request.Length > Bar^.Bar.SizeInBytes - Request.Offset) then
    Exit(ErrorInvalidArgument);
  if TouchesMessageTables(Binding, Request.Index, Request.Offset, Request.Length, True) then
    Exit(ErrorAccessDenied);
  BeginDeviceMapping;
  Binding^.MappedSomething := True;
  Result := MapDeviceIntoAddressSpace(CurrentProcess^.AddressSpace, Bar^.Bar.PhysicalAddress + Request.Offset,
    Request.Length, True, (Request.Flags and GrantMapWriteCombining) <> 0, Start);
  EndDeviceMapping;
  if Result = ErrorNone then
    Request.Address := Start;
end;

{ --- Port I/O ---------------------------------------------------------------------------- }

function PortAccessOf(Binding: PPciBinding; Write: Boolean; var Access: TAbiGrantMemoryAccess): LongInt;
begin
  Result := CheckBarAccess(Binding, Access.Index, Access.Offset, Access.Width, True);
  if Result <> ErrorNone then
    Exit;
  if Write then
    WriteBar(Binding, Access.Index, Access.Offset, Access.Width, Access.Value)
  else
    Access.Value := ReadBar(Binding, Access.Index, Access.Offset, Access.Width);
end;

function PortScriptOf(Binding: PPciBinding; var Script: TAbiGrantPortScript): LongInt;
var
  Index: LongWord;
  Step: ^TAbiGrantPortStep;
  GiveUpAt: QWord;
  Value: LongWord;
begin
  if (Script.Count > GrantPortScriptMaximum) or (Script.TimeoutMicroseconds > GrantPortScriptMaximumMicroseconds) then
    Exit(ErrorInvalidArgument);
  { Every step is checked before any runs. }
  for Index := 1 to Script.Count do
  begin
    Step := @Script.Steps[Index - 1];
    if not (Step^.Kind in [GrantPortStepRead, GrantPortStepWrite, GrantPortStepWaitFor]) then
      Exit(ErrorInvalidArgument);
    Result := CheckBarAccess(Binding, Step^.Index, Step^.Offset, Step^.Width, True);
    if Result <> ErrorNone then
      Exit;
  end;
  GiveUpAt := ClockNanoseconds + QWord(Script.TimeoutMicroseconds) * 1000;
  Script.Failed := Script.Count;
  for Index := 1 to Script.Count do
  begin
    Step := @Script.Steps[Index - 1];
    case Step^.Kind of
      GrantPortStepRead:
        Script.Results[Index - 1] := LongWord(ReadBar(Binding, Step^.Index, Step^.Offset, Step^.Width));
      GrantPortStepWrite:
        WriteBar(Binding, Step^.Index, Step^.Offset, Step^.Width, Step^.Value);
      GrantPortStepWaitFor:
        begin
          repeat
            Value := LongWord(ReadBar(Binding, Step^.Index, Step^.Offset, Step^.Width));
          until ((Value and Step^.Mask) = Step^.Value) or (ClockNanoseconds >= GiveUpAt);
          Script.Results[Index - 1] := Value;
          if (Value and Step^.Mask) <> Step^.Value then
          begin
            Script.Failed := Index - 1;
            Exit(ErrorTimedOut);
          end;
        end;
    end;
  end;
  Result := ErrorNone;
end;

{ --- Enabling, reset ------------------------------------------------------------------ }

function HasBarKind(Binding: PPciBinding; Ports: Boolean): Boolean;
var
  Index: LongWord;
begin
  Result := True;
  for Index := 0 to GrantPciBarCount - 1 do
    if Binding^.Bars[Index].Present and (Binding^.Bars[Index].Bar.IsIoPort = Ports) then
      Exit;
  Result := False;
end;

function EnableDeviceOf(Binding: PPciBinding; constref Request: TAbiGrantPciEnable): LongInt;
var
  Command: Word;
begin
  if Binding^.Fenced or Binding^.Gone then
    Exit(ErrorNoDevice);
  if (Request.Flags and not (GrantEnableMemory or GrantEnablePorts)) <> 0 then
    Exit(ErrorInvalidArgument);
  if ((Request.Flags and GrantEnablePorts) <> 0) and
     (not HasBarKind(Binding, True) or ((Binding^.Policy.Rights and DriverPciRightPorts) = 0)) then
    Exit(ErrorAccessDenied);
  Command := Binding^.Command and not (PciCommandMemorySpace or PciCommandIoSpace);
  if (Request.Flags and GrantEnableMemory) <> 0 then
    Command := Command or PciCommandMemorySpace;
  if (Request.Flags and GrantEnablePorts) <> 0 then
    Command := Command or PciCommandIoSpace;
  Binding^.Command := Command;
  WriteCommand(Binding);
  Result := ErrorNone;
end;

function EnableDmaOf(Binding: PPciBinding; constref Request: TAbiGrantPciEnable): LongInt;
begin
  if Binding^.Fenced or Binding^.Gone then
    Exit(ErrorNoDevice);
  if (Request.Flags and not GrantEnableBusMaster) <> 0 then
    Exit(ErrorInvalidArgument);
  if (Request.Flags and GrantEnableBusMaster) <> 0 then
  begin
    if Binding^.DmaMode = GrantDmaNone then
      Exit(ErrorAccessDenied);
    Binding^.Command := Binding^.Command or PciCommandBusMaster;
  end
  else
    Binding^.Command := Binding^.Command and not PciCommandBusMaster;
  WriteCommand(Binding);
  Result := ErrorNone;
end;

{ Resets the function (not its bus: that would reset its neighbours
  too), the MSI-X table programmed again. }
function ResetFunction(Binding: PPciBinding; out Method: LongWord): Boolean;
var
  Used: TPciResetMethod;
  HadMessage: Boolean;
begin
  Method := GrantPciResetNone;
  Binding^.Command := Binding^.Command and not PciCommandBusMaster;
  WriteCommand(Binding);
  { MSI-X lives in BAR memory, which the reset clears. }
  HadMessage := Binding^.Message.Hardware;
  if HadMessage then
  begin
    DisconnectPciMessageInterrupt(Binding^.Pci, @HandleMessageInterrupt, @Binding^.Message);
    Binding^.Message.Hardware := False;
  end;
  Result := (Binding^.ResetMethods <> 0) and ResetPciFunction(Binding^.Node, False, Used);
  if Result then
    Method := LongWord(Ord(Used)) + 1;
  { Restored configuration: the kernel's command register again. }
  WriteCommand(Binding);
  if HadMessage then
    ConnectMessageHardware(Binding);
end;

function ResetDeviceOf(Binding: PPciBinding; var Request: TAbiGrantPciReset): LongInt;
var
  Method: LongWord;
begin
  if Binding^.Fenced or Binding^.Gone then
    Exit(ErrorNoDevice);
  if not ResetFunction(Binding, Method) then
    Exit(ErrorUnsupported);
  Request.Method := Method;
  Result := ErrorNone;
end;

procedure DescribePci(Binding: PPciBinding; out Description: TAbiGrantPciDescription);
var
  Pci: PPciDevice;
begin
  Pci := Binding^.Pci;
  FillMemory(@Description, SizeOf(Description), 0);
  Description.Size := SizeOf(Description);
  if Binding^.Layout.ExpressOffset <> 0 then
    Description.Flags := Description.Flags or GrantPciExpress;
  if Binding^.ResetMethods <> 0 then
    Description.Flags := Description.Flags or GrantPciCanReset;
  Description.VendorId := Pci^.VendorId;
  Description.DeviceId := Pci^.DeviceId;
  if (Pci^.HeaderType and $7F) = 0 then
  begin
    Description.SubsystemVendorId := PciRead16(Pci, $2C);
    Description.SubsystemId := PciRead16(Pci, $2E);
  end;
  Description.ClassCode := Pci^.ClassCode;
  Description.Subclass := Pci^.Subclass;
  Description.ProgrammingInterface := Pci^.ProgrammingInterface;
  Description.Revision := Pci^.Revision;
  Description.Segment := Pci^.Segment;
  Description.Bus := Pci^.Bus;
  Description.Device := Pci^.Device;
  Description.FunctionNumber := Pci^.FunctionNumber;
  Description.ConfigurationBytes := Binding^.Layout.ConfigurationBytes;
  Description.MessageKind := Binding^.MessageKind;
  Description.MsixTableBar := Binding^.MsixTableBar;
  Description.MsixTableOffset := Binding^.MsixTableOffset;
  Description.MsixTableBytes := Binding^.MsixTableBytes;
  Description.MsixPendingBar := Binding^.MsixPendingBar;
  Description.MsixPendingOffset := Binding^.MsixPendingOffset;
  Description.MsixPendingBytes := Binding^.MsixPendingBytes;
  Description.DmaMode := Binding^.DmaMode;
  Description.DmaRefusal := Binding^.DmaRefusal;
  Description.DmaAddressLimit := Binding^.Attributes.BusAddressLimit;
  Description.ResetMethods := Binding^.ResetMethods;
end;

{ The grant's PCI calls (Relay.Grants). }
function PciGrantCallOf(Context: Pointer; Code: QWord; Data: Pointer; DataBytes: QWord; ProcessId: QWord;
  out Handled: Boolean): Int64;
var
  Binding: PPciBinding;
  Error: LongInt;
  Description: TAbiGrantPciDescription;
  Config: TAbiGrantPciConfig;
  Map: TAbiGrantMapMemory;
  Access: TAbiGrantMemoryAccess;
  Script: ^TAbiGrantPortScript;
  Enable: TAbiGrantPciEnable;
  Buffer: TAbiGrantDmaBuffer;
  Reset: TAbiGrantPciReset;
  Handle: Int64;
begin
  Binding := PPciBinding(Context);
  Handled := True;
  Result := 0;
  Error := ErrorNone;
  case Code of
    ControlGrantPciDescribe:
      begin
        if DataBytes < SizeOf(Description) then
          Exit(-Int64(ErrorInvalidArgument));
        DescribePci(Binding, Description);
        CopyMemory(Data, @Description, SizeOf(Description));
      end;
    ControlGrantPciReadConfig, ControlGrantPciWriteConfig:
      begin
        if DataBytes < SizeOf(Config) then
          Exit(-Int64(ErrorInvalidArgument));
        CopyMemory(@Config, Data, SizeOf(Config));
        Error := AccessConfig(Binding, Code = ControlGrantPciWriteConfig, Config);
        if Error = ErrorNone then
          CopyMemory(Data, @Config, SizeOf(Config));
      end;
    ControlGrantMapMemory:
      begin
        if DataBytes < SizeOf(Map) then
          Exit(-Int64(ErrorInvalidArgument));
        CopyMemory(@Map, Data, SizeOf(Map));
        Error := MapMemoryOf(Binding, Map);
        if Error = ErrorNone then
          CopyMemory(Data, @Map, SizeOf(Map));
      end;
    ControlGrantPortRead, ControlGrantPortWrite:
      begin
        if DataBytes < SizeOf(Access) then
          Exit(-Int64(ErrorInvalidArgument));
        CopyMemory(@Access, Data, SizeOf(Access));
        Error := PortAccessOf(Binding, Code = ControlGrantPortWrite, Access);
        if Error = ErrorNone then
          CopyMemory(Data, @Access, SizeOf(Access));
      end;
    ControlGrantPortScript:
      begin
        if DataBytes < SizeOf(TAbiGrantPortScript) then
          Exit(-Int64(ErrorInvalidArgument));
        Script := Data;
        Error := PortScriptOf(Binding, Script^);
      end;
    ControlGrantEnableDevice, ControlGrantEnableDma:
      begin
        if DataBytes < SizeOf(Enable) then
          Exit(-Int64(ErrorInvalidArgument));
        CopyMemory(@Enable, Data, SizeOf(Enable));
        if Code = ControlGrantEnableDevice then
          Error := EnableDeviceOf(Binding, Enable)
        else
          Error := EnableDmaOf(Binding, Enable);
      end;
    ControlGrantAllocateDma, ControlGrantFreeDma:
      begin
        if DataBytes < SizeOf(Buffer) then
          Exit(-Int64(ErrorInvalidArgument));
        CopyMemory(@Buffer, Data, SizeOf(Buffer));
        if Binding^.Fenced or Binding^.Gone then
          Error := ErrorNoDevice
        else if Code = ControlGrantAllocateDma then
        begin
          Error := AllocateDmaOf(Binding, Buffer, Handle);
          if Error = ErrorNone then
          begin
            CopyMemory(Data, @Buffer, SizeOf(Buffer));
            Result := Handle;
          end;
        end
        else
          Error := FreeDmaOf(Binding, Buffer);
      end;
    ControlGrantResetDevice:
      begin
        if DataBytes < SizeOf(Reset) then
          Exit(-Int64(ErrorInvalidArgument));
        CopyMemory(@Reset, Data, SizeOf(Reset));
        Error := ResetDeviceOf(Binding, Reset);
        if Error = ErrorNone then
          CopyMemory(Data, @Reset, SizeOf(Reset));
      end;
  else
    Handled := False;
  end;
  if Error <> ErrorNone then
    Exit(-Int64(Error));
  if Handled and (Binding^.Relay <> nil) then
    AddTraceEntry(Binding^.Relay^.Trace, RelayTraceGrantCall, LongWord(Code), 0, Result, ErrorNone, 0);
end;

{ --- The relay's fence and reset ------------------------------------------------------- }

procedure FenceFunction(Context: Pointer);
var
  Binding: PPciBinding;
  Index: LongWord;
begin
  Binding := PPciBinding(Context);
  Binding^.Fenced := True;
  { Bus mastering off and the DMA blocked: nothing of the device
    reaches memory any more. }
  Binding^.Command := Binding^.Command and not PciCommandBusMaster;
  Binding^.Line.Masked := True;
  WriteCommand(Binding);
  if Binding^.DmaMode = GrantDmaTranslated then
    FenceDmaDevice(Binding^.Pci, 'its user-mode driver''s instance ended');
  { The host's mappings show nothing from now on. }
  if Binding^.MappedSomething and (Binding^.Nothing <> 0) then
    for Index := 0 to GrantPciBarCount - 1 do
      if Binding^.Bars[Index].Present and Binding^.Bars[Index].Mappable then
        RedirectDeviceMappings(Binding^.Bars[Index].Bar.PhysicalAddress,
          RoundUpToPage(Binding^.Bars[Index].Bar.SizeInBytes), Binding^.Nothing);
  Binding^.MappedSomething := False;
end;

procedure ReportLeak(Binding: PPciBinding; Pages: QWord);
begin
  DebugBeginMessage;
  DebugWriteTag('relay');
  DebugWrite(@Binding^.Node^.Location[0]);
  DebugWrite(' could not be reset: ');
  DebugWriteDecimal(Pages);
  DebugWriteLine(' DMA pages kept from use for good (the device may still write them)');
  DebugEndMessage;
end;

{ After the host ended (Relay.Recovery.Reclaim). }
procedure ResetAfterInstance(Context: Pointer);
var
  Binding: PPciBinding;
  Method: LongWord;
begin
  Binding := PPciBinding(Context);
  DisconnectHardware(Binding);
  Binding^.Command := 0;
  WriteCommand(Binding);
  { Without a reset method bus mastering off is what keeps the device
    from memory (VFIO frees the DMA then too); a reset that was tried
    and failed leaves the device's state unknown. }
  if Binding^.ResetMethods = 0 then
    Binding^.ResetFailed := False
  else
    Binding^.ResetFailed := not ResetFunction(Binding, Method);
end;

procedure ReleaseAfterReset(Context: Pointer);
var
  Binding: PPciBinding;
  Before: QWord;
begin
  Binding := PPciBinding(Context);
  Before := Binding^.LeakedPages;
  DropAllBuffers(Binding, Binding^.ResetFailed);
  if Binding^.LeakedPages <> Before then
    ReportLeak(Binding, Binding^.LeakedPages - Before);
  { The domain is empty now: the next instance's DMA may begin. }
  if Binding^.DmaMode = GrantDmaTranslated then
    UnfenceDmaDevice(Binding^.Pci);
  Binding^.Line.Masked := False;
  Binding^.Fenced := Binding^.Gone;
end;

{ --- Binding ------------------------------------------------------------------------- }

procedure ReadBars(Binding: PPciBinding);
var
  Index: LongInt;
  Bar: TPciBar;
  Low: LongWord;
begin
  Index := 0;
  while Index < GrantPciBarCount do
  begin
    FillMemory(@Binding^.Bars[Index], SizeOf(TBindingBar), 0);
    if ((Binding^.Pci^.HeaderType and $7F) = 0) and PciReadBar(Binding^.Pci, Index, Bar) and
       (Bar.SizeInBytes > 0) and (Bar.PhysicalAddress <> 0) then
    begin
      Binding^.Bars[Index].Present := True;
      Binding^.Bars[Index].Bar := Bar;
      if not Bar.IsIoPort then
      begin
        Low := PciRead32(Binding^.Pci, $10 + Index * 4);
        Binding^.Bars[Index].Prefetchable := (Low and $8) <> 0;
        Binding^.Bars[Index].Kernel := MapDeviceMemory(Bar.PhysicalAddress, RoundUpToPage(Bar.SizeInBytes));
        { Whole pages of its own only: nothing else is in a page it
          maps. }
        Binding^.Bars[Index].Mappable := ((Bar.PhysicalAddress and PageOffsetMask) = 0) and
          (Bar.SizeInBytes >= PageSize);
      end;
      if Bar.Is64Bit then
      begin
        Inc(Index);
        if Index < GrantPciBarCount then
          FillMemory(@Binding^.Bars[Index], SizeOf(TBindingBar), 0);
      end;
    end;
    Inc(Index);
  end;
end;

{ PCI 2.3's interrupt disable bit: it sticks if the function has it. }
function HasInterruptDisable(Pci: PPciDevice): Boolean;
var
  Command: Word;
begin
  Command := PciRead16(Pci, PciConfigurationCommand);
  PciWrite16(Pci, PciConfigurationCommand, Command or PciCommandInterruptDisable);
  Result := (PciRead16(Pci, PciConfigurationCommand) and PciCommandInterruptDisable) <> 0;
  PciWrite16(Pci, PciConfigurationCommand, Command);
end;

procedure ResetMethodsOf(Binding: PPciBinding);
var
  Methods: TPciResetMethods;
  Method: TPciResetMethod;
begin
  Binding^.ResetMethods := 0;
  Methods := PciResetMethodsOf(Binding^.Node);
  for Method := Low(TPciResetMethod) to High(TPciResetMethod) do
    if (Method in Methods) and (Method <> PciResetSecondaryBus) then
      Binding^.ResetMethods := Binding^.ResetMethods or (LongWord(1) shl Ord(Method));
end;

procedure ReportBound(Binding: PPciBinding; DriverName: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('relay');
  DebugWrite(@Binding^.Node^.Location[0]);
  DebugWrite(' (');
  case Binding^.MessageKind of
    GrantPciMessageMsix: DebugWrite('MSI-X');
    GrantPciMessageMsi: DebugWrite('MSI');
  else
    if Binding^.HasLine then
      DebugWrite('INTx')
    else
      DebugWrite('no interrupt');
  end;
  case Binding^.DmaMode of
    GrantDmaTranslated: DebugWrite(', DMA in a domain of its own');
    GrantDmaUnconfined: DebugWrite(', DMA not isolated (no IOMMU)');
  else
    case Binding^.DmaRefusal of
      GrantDmaRefusedNotAsked: DebugWrite(', no DMA');
      GrantDmaRefusedNoInterruptRemapping: DebugWrite(', no DMA: the IOMMU does not remap interrupts');
      GrantDmaRefusedSharedGroup: DebugWrite(', no DMA: its IOMMU group has other functions');
      GrantDmaRefusedNoDomain: DebugWrite(', no DMA: no domain could be made');
    else
      DebugWrite(', no DMA: no IOMMU translates it');
    end;
  end;
  if Binding^.ResetMethods = 0 then
    DebugWrite(', no function reset');
  DebugWrite(') bound to ');
  DebugWriteLine(DriverName);
  DebugEndMessage;
end;

function BindPciNodeToRelay(Node: PDeviceNode; DriverName: PChar; ClassKind: LongWord; DualMode: Boolean): Boolean;
var
  Binding: PPciBinding;
  Pci: PPciDevice;
  Setup: TRelaySetup;
  Identifier: array[0..DriverIdentifierLength - 1] of Char;
  DeviceName: array[0..DriverNameLength - 1] of Char;
  Indexed: PIndexedDriver;
  Relay: PRelay;
  Entry: TAbiDriverServicePciPolicy;
  Method: LongWord;
begin
  Result := False;
  Pci := PciOfNode(Node);
  if Pci = nil then
    Exit;
  Binding := ClaimBinding;
  if Binding = nil then
    Exit;
  Binding^.Gone := False;
  Binding^.Fenced := False;
  Binding^.Relay := nil;
  Binding^.NodeId := Node^.Id;
  Binding^.Node := Node;
  Binding^.Pci := Pci;
  Binding^.Command := 0;
  Binding^.DmaBytes := 0;
  Binding^.ResetFailed := False;
  Binding^.MappedSomething := False;
  FillMemory(@Binding^.Refused[0], SizeOf(Binding^.Refused), 0);
  FillMemory(@Binding^.Buffers[0], SizeOf(Binding^.Buffers), 0);
  InitializeMutex(Binding^.BufferLock);
  if Binding^.Nothing = 0 then
    Binding^.Nothing := AllocateZeroedPhysicalPage(PageUsageGeneral);
  { Nothing of it runs until the host enables it. }
  Binding^.Line.Masked := True;
  Binding^.Line.Hardware := False;
  Binding^.Message.Hardware := False;
  WriteCommand(Binding);
  FillMemory(@Binding^.Policy, SizeOf(Binding^.Policy), 0);
  AcquireMutex(PolicyLock);
  Binding^.PolicyLoaded := FindPciPolicy(DriverName, Entry);
  if Binding^.PolicyLoaded then
    LoadPciWritePolicy(Binding^.Policy, Entry);
  ReadLayout(Binding);
  ReadMessageTables(Binding);
  ReadBars(Binding);
  Binding^.HasLine := (PciRead8(Pci, PciConfigurationInterruptLine + 1) <> 0) and
    ((Binding^.MessageKind <> GrantPciMessageNone) or HasInterruptDisable(Pci));
  if (PciRead8(Pci, PciConfigurationInterruptLine + 1) <> 0) and not Binding^.HasLine then
  begin
    DebugBeginMessage;
    DebugWriteTag('relay');
    DebugWrite(@Node^.Location[0]);
    DebugWriteLine(': no INTx for user mode (no MSI and no interrupt disable bit: its line could not be silenced)');
    DebugEndMessage;
  end;
  ResetMethodsOf(Binding);
  ChooseDma(Binding);
  { As VFIO at open: the function starts from its reset. }
  if Binding^.ResetMethods <> 0 then
    ResetFunction(Binding, Method);
  Binding^.Message.Binding := Binding;
  Binding^.Message.Source.Operations := @MessageOperations;
  Binding^.Message.Source.Context := @Binding^.Message;
  Binding^.Message.Source.LevelTriggered := False;
  Binding^.Message.Source.Connected := nil;
  Binding^.Line.Binding := Binding;
  Binding^.Line.Source.Operations := @LineOperations;
  Binding^.Line.Source.Context := @Binding^.Line;
  Binding^.Line.Source.LevelTriggered := True;
  Binding^.Line.Source.Connected := nil;
  BlankRelaySetup(Setup);
  Setup.DriverName := DriverName;
  Setup.LibraryName := DriverName;
  CopyText(@Identifier[0], 'pci:', DriverIdentifierLength);
  AppendText(@Identifier[0], DriverIdentifierLength, @Node^.Location[0]);
  Setup.Identifier := @Identifier[0];
  Setup.NodeId := Node^.Id;
  Setup.BusKind := DriverBusPciFunction;
  Setup.ClassKind := ClassKind;
  Setup.DualMode := DualMode;
  Setup.WaitForDriver := not DriverIsInstalled(DriverName);
  Setup.GrantKinds := GrantKindsOf(Binding);
  Setup.Device.Context := Binding;
  Setup.Device.Describe := @DescribeDevice;
  Setup.Device.ReadRegister := @ReadRegisterOf;
  Setup.Device.WriteRegister := @WriteRegisterOf;
  Setup.Device.InterruptSource := @InterruptSourceOf;
  Setup.Device.Reset := @ResetAfterInstance;
  Setup.Device.Fence := @FenceFunction;
  Setup.Device.AfterReset := @ReleaseAfterReset;
  Setup.PciGrantCall := @PciGrantCallOf;
  if ClassKind = DriverClassTest then
  begin
    { Test programs open it: a device of its own (rtl8139test0). }
    CopyText(@DeviceName[0], DriverName, DriverNameLength - 4);
    AppendDecimalText(@DeviceName[0], DriverNameLength, LongWord((PtrUInt(Binding) - PtrUInt(@Bindings[0])) div
      SizeOf(TPciBinding)));
    Setup.DeviceName := @DeviceName[0];
  end;
  Indexed := FindIndexedDriver(DriverName);
  Relay := CreateRelayFromSetup(Setup);
  if Relay = nil then
  begin
    ReleaseMutex(PolicyLock);
    SetDmaFaultHandler(Pci, nil, nil);
    LeaveGrantDmaDomain(Pci);
    UnmapBars(Binding);
    Binding^.InUse := False;
    Exit;
  end;
  if (Indexed <> nil) and (Indexed^.MemoryLimit <> 0) then
    Relay^.MemoryLimit := Indexed^.MemoryLimit;
  if Indexed <> nil then
    Inc(Indexed^.BoundCount);
  Binding^.Relay := Relay;
  ReleaseMutex(PolicyLock);
  Node^.DriverContext := Binding;
  ReportBound(Binding, DriverName);
  Result := True;
end;

function GrantKindsOf(Binding: PPciBinding): LongWord;
begin
  Result := DriverGrantPci or DriverGrantRegisters;
  if (Binding^.MessageKind <> GrantPciMessageNone) or Binding^.HasLine then
    Result := Result or DriverGrantInterrupts;
  if Binding^.DmaMode <> GrantDmaNone then
    Result := Result or DriverGrantDma;
  if (Binding^.Policy.Rights and DriverPciRightPorts) <> 0 then
    Result := Result or DriverGrantPorts;
end;

procedure PciPolicyArrived(Name: PChar);
var
  Index: LongInt;
  Binding: PPciBinding;
  Entry: TAbiDriverServicePciPolicy;
begin
  if not BindingsReady or not FindPciPolicy(Name, Entry) then
    Exit;
  AcquireMutex(PolicyLock);
  for Index := 0 to MaximumBindings - 1 do
  begin
    Binding := @Bindings[Index];
    { Its relay waits for the driver (the entry comes after the policy):
      no host has the grant yet. }
    if Binding^.InUse and not Binding^.Gone and not Binding^.PolicyLoaded and (Binding^.Relay <> nil) and
       TextIsEqual(@Binding^.Relay^.DriverName[0], Name) then
    begin
      LoadPciWritePolicy(Binding^.Policy, Entry);
      Binding^.PolicyLoaded := True;
      if Binding^.DmaMode = GrantDmaNone then
        ChooseDma(Binding);
      Binding^.Relay^.GrantKinds := GrantKindsOf(Binding);
      ReportBound(Binding, Name);
    end;
  end;
  ReleaseMutex(PolicyLock);
end;

function StopPciRelayBinding(Node: PDeviceNode): Boolean;
var
  Binding: PPciBinding;
  Relay: PRelay;
  Events: array[0..0] of PEvent;
  Index: LongInt;
begin
  Result := True;
  Binding := PPciBinding(Node^.DriverContext);
  if (Binding = nil) or Binding^.Gone then
    Exit;
  Binding^.Gone := True;
  Relay := Binding^.Relay;
  if Relay <> nil then
  begin
    Relay^.RemovalAsked := True;
    SignalEvent(Relay^.Work);
    Events[0] := @Relay^.RemovalDone;
    WaitForAnyEvent(@Events[0], 1, RemovalWaitMilliseconds, False, Index);
  end;
  { The relay's removal fenced, reset and released it; what is left:
    the hardware, the domain. }
  DisconnectHardware(Binding);
  Binding^.Command := 0;
  WriteCommand(Binding);
  SetDmaFaultHandler(Binding^.Pci, nil, nil);
  if Binding^.DmaMode = GrantDmaTranslated then
  begin
    DropAllBuffers(Binding, Binding^.ResetFailed);
    UnfenceDmaDevice(Binding^.Pci);
    LeaveGrantDmaDomain(Binding^.Pci);
  end
  else
    DropAllBuffers(Binding, Binding^.ResetFailed);
  UnmapBars(Binding);
  Node^.DriverContext := nil;
end;

function NodeIsBoundToPciRelay(Node: PDeviceNode): Boolean;
var
  Context: PtrUInt;
begin
  Context := PtrUInt(Node^.DriverContext);
  Result := BindingsReady and (Context >= PtrUInt(@Bindings[0])) and
    (Context < PtrUInt(@Bindings[0]) + SizeOf(Bindings));
end;

{ --- User-mode only drivers ------------------------------------------------------------ }

function StartUserModePciNode(Node: PDeviceNode): TDeviceStartStatus;
var
  Driver: PIndexedDriver;
  Index: LongWord;
begin
  if (Node^.Driver = nil) or (Node^.Match = nil) then
    Exit(DeviceStartDeclined);
  Driver := FindIndexedDriver(Node^.Driver^.Name);
  if Driver = nil then
    Exit(DeviceStartDeclined);
  Index := LongWord(PtrUInt(Node^.Match^.Data));
  if not IndexedConditionHolds(Driver, Index, Node) then
  begin
    SetNodeReason(Node, 'the driver''s property condition does not hold');
    Exit(DeviceStartDeclined);
  end;
  if BindPciNodeToRelay(Node, @Driver^.Name[0], Driver^.ClassKind, False) then
    Result := DeviceStartOk
  else
    Result := DeviceStartFailed;
end;

function StopUserModePciNode(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
begin
  Result := StopPciRelayBinding(Node);
end;

procedure RemoveUserModePciNode(Node: PDeviceNode);
begin
  Node^.DriverContext := nil;
end;

procedure RegisterUserModePciDriver(Driver: PIndexedDriver);
begin
  MakeBindingsReady;
  if Driver^.DescriptionRegistered or ((Driver^.Flags and DriverIndexDualMode) <> 0) or (Driver^.MatchCount = 0) then
    Exit;
  AcquireMutex(DescriptionLock);
  if not Driver^.DescriptionRegistered then
  begin
    FillMemory(@Driver^.Description, SizeOf(Driver^.Description), 0);
    Driver^.Description.Name := @Driver^.Name[0];
    Driver^.Description.Bus := DeviceBusPci;
    Driver^.Description.Matches := @Driver^.Matches[0];
    Driver^.Description.Service := DeviceServiceIoSystem;
    Driver^.Description.StartDevice := @StartUserModePciNode;
    Driver^.Description.StopDevice := @StopUserModePciNode;
    Driver^.Description.RemoveDevice := @RemoveUserModePciNode;
    Driver^.DescriptionRegistered := RegisterLateDeviceDriver(@Driver^.Description);
    if Driver^.DescriptionRegistered then
    begin
      DebugBeginMessage;
      DebugWriteTag('relay');
      DebugWrite(@Driver^.Name[0]);
      DebugWriteLine(' (user mode) takes PCI functions from now on');
      DebugEndMessage;
    end;
  end;
  ReleaseMutex(DescriptionLock);
end;

procedure MakeBindingsReady;
begin
  if BindingsReady then
    Exit;
  InitializeSpinLock(BindingsLock);
  InitializeMutex(DescriptionLock);
  InitializeMutex(PolicyLock);
  MessageOperations.Mask := @NoMask;
  MessageOperations.Unmask := @NoMask;
  MessageOperations.IsAsserting := @NeverAsserting;
  LineOperations.Mask := @MaskLine;
  LineOperations.Unmask := @UnmaskLine;
  LineOperations.IsAsserting := @LineIsAsserting;
  AddRelayNodeLookup(@RelayOfPciNode);
  BindingsReady := True;
end;

end.
