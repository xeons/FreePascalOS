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
  A device node's DMA attributes, and DMA memory taken for a node.

  The attributes (Io.Dma's TDmaAttributes: coherency, the windows the
  device's bus addresses go through, its addressing limit and boundary,
  its IOMMU domain) are the node's: worked out the first time they are
  asked for, from the bus the node is on, and kept with it.

    a PCI function     its host bridge's (Io.PlatformDevices'
                       GetPciDmaAttributes: _CCA and _DMA, or
                       dma-ranges), with the function's own IOMMU
                       domain
    an ACPI or device  the platform device's (_CCA, _DMA;
    tree device        dma-coherent, dma-ranges)
    anything else      its parent's (a USB device's: its xHCI
                       controller's, which does its DMA)

  A driver narrows them for what its device can do
  (LimitNodeDmaAddresses: a device that puts out 32-bit addresses;
  LimitNodeDmaBoundary) before taking memory, and takes the
  attributes (GetNodeDmaAttributes) or allocates through the node
  (AllocateNodeDma...): such memory is the node's in the resource
  ledger whichever thread asks (a worker, a deferred call), so a
  removal finds what is left (docs/architecture/resource-ledger.md).
}
unit Io.NodeDma;

{$mode objfpc}

interface

uses
  Io.Pci,
  Io.Dma,
  Io.DeviceNodes;

{ Node's attributes (worked out on first use; never nil for a node). }
function NodeDmaAttributes(Node: PDeviceNode): PDmaAttributes;
procedure GetNodeDmaAttributes(Node: PDeviceNode; out Attributes: TDmaAttributes);
{ A PCI function's: its node's (the host bridge's if it has none yet). }
procedure GetPciFunctionDmaAttributes(Pci: PPciDevice; out Attributes: TDmaAttributes);
{ A bus driver that knows better (a bridge that translates, a parent
  that does its children's DMA) sets them before the node's driver
  starts. }
procedure SetNodeDmaAttributes(Node: PDeviceNode; constref Attributes: TDmaAttributes);
{ The device puts out bus addresses below Limit only (a 32-bit DMA
  engine: 1 shl 32); the lower of this and what it had. }
procedure LimitNodeDmaAddresses(Node: PDeviceNode; Limit: QWord);
{ No buffer may cross a multiple of Boundary (a power of two). }
procedure LimitNodeDmaBoundary(Node: PDeviceNode; Boundary: QWord);

{ Io.Dma's routines with the node's attributes, the memory the node's. }
function AllocateNodeDma(Node: PDeviceNode; SizeInBytes: QWord; Kind: TDmaBufferKind;
  out Buffer: TDmaBuffer): Boolean;
function AllocateAlignedNodeDma(Node: PDeviceNode; SizeInBytes, Alignment: QWord; Kind: TDmaBufferKind;
  out Buffer: TDmaBuffer): Boolean;
procedure FreeNodeDma(Node: PDeviceNode; var Buffer: TDmaBuffer);
function MapNodeDmaPhysical(Node: PDeviceNode; Physical, SizeInBytes: QWord; Direction: TDmaMapDirection;
  out DeviceAddress: QWord): Boolean;
procedure UnmapNodeDmaPhysical(Node: PDeviceNode; DeviceAddress, SizeInBytes: QWord);

implementation

uses
  Abi.SystemCalls,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.LedgerOwners,
  Memory.KernelHeap,
  Io.PlatformDevices;

var
  { By node identifier (index Id - 1); the kernel's memory. }
  Attributes: array[0..MaximumDeviceNodes - 1] of PDmaAttributes;
  AttributesLock: TSpinLock;

{ What the node's bus says. }
procedure WorkOutAttributes(Node: PDeviceNode; out Found: TDmaAttributes);
begin
  if (Node^.Bus = DeviceBusPci) and (Node^.BusDevice <> nil) then
    GetPciDmaAttributes(PPciDevice(Node^.BusDevice), Found)
  else if (Node^.Bus in [DeviceBusAcpi, DeviceBusDeviceTree]) and (Node^.BusDevice <> nil) then
    Found := PPlatformDevice(Node^.BusDevice)^.Dma
  else if Node^.Parent <> nil then
    Found := NodeDmaAttributes(Node^.Parent)^
  else
    SetDefaultDmaAttributes(Found);
end;

function SlotOf(Node: PDeviceNode): LongInt;
begin
  Result := -1;
  if (Node <> nil) and (Node^.Id >= 1) and (Node^.Id <= MaximumDeviceNodes) then
    Result := LongInt(Node^.Id - 1);
end;

{ Installs Value as the node's (if it has none yet, or Replace); the
  record installed. }
function Install(Slot: LongInt; constref Value: TDmaAttributes; Replace: Boolean): PDmaAttributes;
var
  Made: PDmaAttributes;
  PreviousLevel: TPriorityLevel;
  PreviousOwner: TLedgerOwner;
begin
  PreviousOwner := EnterLedgerOwner(LedgerOwnerKernel);
  Made := PDmaAttributes(AllocateKernelMemory(SizeOf(TDmaAttributes)));
  LeaveLedgerOwner(PreviousOwner);
  if Made <> nil then
    Made^ := Value;
  PreviousLevel := AcquireSpinLock(AttributesLock);
  if Attributes[Slot] = nil then
  begin
    Attributes[Slot] := Made;
    Made := nil;
  end
  else if Replace and (Made <> nil) then
    Attributes[Slot]^ := Value;
  Result := Attributes[Slot];
  ReleaseSpinLock(AttributesLock, PreviousLevel);
  { Another thread was first (or the value was copied in place). }
  FreeKernelMemory(Made);
end;

var
  { For a node without a place (none, or out of memory): the defaults. }
  FallbackAttributes: TDmaAttributes;
  FallbackReady: Boolean;

function NodeDmaAttributes(Node: PDeviceNode): PDmaAttributes;
var
  Slot: LongInt;
  Found: TDmaAttributes;
begin
  Slot := SlotOf(Node);
  if (Slot >= 0) and (Attributes[Slot] <> nil) then
    Exit(Attributes[Slot]);
  if Slot >= 0 then
  begin
    WorkOutAttributes(Node, Found);
    Result := Install(Slot, Found, False);
    if Result <> nil then
      Exit;
  end;
  if not FallbackReady then
  begin
    SetDefaultDmaAttributes(FallbackAttributes);
    FallbackReady := True;
  end;
  Result := @FallbackAttributes;
end;

procedure GetNodeDmaAttributes(Node: PDeviceNode; out Attributes: TDmaAttributes);
begin
  Attributes := NodeDmaAttributes(Node)^;
end;

procedure GetPciFunctionDmaAttributes(Pci: PPciDevice; out Attributes: TDmaAttributes);
var
  Node: PDeviceNode;
begin
  Node := FindDeviceNodeOfBusDevice(DeviceBusPci, Pci);
  if Node <> nil then
    GetNodeDmaAttributes(Node, Attributes)
  else
    GetPciDmaAttributes(Pci, Attributes);
end;

procedure SetNodeDmaAttributes(Node: PDeviceNode; constref Attributes: TDmaAttributes);
var
  Slot: LongInt;
begin
  Slot := SlotOf(Node);
  if Slot >= 0 then
    Install(Slot, Attributes, True);
end;

procedure LimitNodeDmaAddresses(Node: PDeviceNode; Limit: QWord);
var
  Narrowed: TDmaAttributes;
begin
  GetNodeDmaAttributes(Node, Narrowed);
  if (Limit <> 0) and ((Narrowed.BusAddressLimit = 0) or (Limit < Narrowed.BusAddressLimit)) then
    Narrowed.BusAddressLimit := Limit;
  SetNodeDmaAttributes(Node, Narrowed);
end;

procedure LimitNodeDmaBoundary(Node: PDeviceNode; Boundary: QWord);
var
  Narrowed: TDmaAttributes;
begin
  GetNodeDmaAttributes(Node, Narrowed);
  if (Boundary <> 0) and ((Narrowed.BoundaryBytes = 0) or (Boundary < Narrowed.BoundaryBytes)) then
    Narrowed.BoundaryBytes := Boundary;
  SetNodeDmaAttributes(Node, Narrowed);
end;

{ The node as the ledger's owner of what is taken (its identifier; the
  kernel's without a node). }
function EnterNodeOwner(Node: PDeviceNode): TLedgerOwner;
begin
  if Node <> nil then
    Result := EnterLedgerOwner(TLedgerOwner(Node^.Id))
  else
    Result := EnterLedgerOwner(CurrentLedgerOwner);
end;

function AllocateNodeDma(Node: PDeviceNode; SizeInBytes: QWord; Kind: TDmaBufferKind;
  out Buffer: TDmaBuffer): Boolean;
var
  PreviousOwner: TLedgerOwner;
begin
  PreviousOwner := EnterNodeOwner(Node);
  Result := AllocateDmaBuffer(NodeDmaAttributes(Node)^, SizeInBytes, Kind, Buffer);
  LeaveLedgerOwner(PreviousOwner);
end;

function AllocateAlignedNodeDma(Node: PDeviceNode; SizeInBytes, Alignment: QWord; Kind: TDmaBufferKind;
  out Buffer: TDmaBuffer): Boolean;
var
  PreviousOwner: TLedgerOwner;
begin
  PreviousOwner := EnterNodeOwner(Node);
  Result := AllocateAlignedDmaBuffer(NodeDmaAttributes(Node)^, SizeInBytes, Alignment, Kind, Buffer);
  LeaveLedgerOwner(PreviousOwner);
end;

procedure FreeNodeDma(Node: PDeviceNode; var Buffer: TDmaBuffer);
var
  PreviousOwner: TLedgerOwner;
begin
  PreviousOwner := EnterNodeOwner(Node);
  FreeDmaBuffer(Buffer);
  LeaveLedgerOwner(PreviousOwner);
end;

function MapNodeDmaPhysical(Node: PDeviceNode; Physical, SizeInBytes: QWord; Direction: TDmaMapDirection;
  out DeviceAddress: QWord): Boolean;
var
  PreviousOwner: TLedgerOwner;
begin
  PreviousOwner := EnterNodeOwner(Node);
  Result := MapDmaPhysical(NodeDmaAttributes(Node)^, Physical, SizeInBytes, Direction, DeviceAddress);
  LeaveLedgerOwner(PreviousOwner);
end;

procedure UnmapNodeDmaPhysical(Node: PDeviceNode; DeviceAddress, SizeInBytes: QWord);
var
  PreviousOwner: TLedgerOwner;
begin
  PreviousOwner := EnterNodeOwner(Node);
  UnmapDmaPhysical(NodeDmaAttributes(Node)^, DeviceAddress, SizeInBytes);
  LeaveLedgerOwner(PreviousOwner);
end;

end.
