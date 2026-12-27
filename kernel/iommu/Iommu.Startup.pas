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
  DMA remapping's start (after the PCI buses are known, before any
  driver): the mode from iommu= or the default, then the IOMMU the
  firmware describes (an IVRS: AMD-Vi; a DMAR: VT-d; a VIOT or a
  device tree naming one: the virtio IOMMU, whose built-in driver
  registered its start with Io.DmaRemapping).

  The default is decided here and nowhere else: translated in checked
  builds and under a hypervisor (the QEMU tests), off on real hardware
  in normal builds until it has been tried on the target machines
  (iommu=on turns it on there; iommu=pt gives every device physical
  memory except those behind hot plugged links).
}
unit Iommu.Startup;

{$mode objfpc}

interface

procedure StartIommu;

implementation

uses
  Kernel.Arch.Cpu,
  Firmware.Acpi,
  Firmware.DeviceTree,
  Io.DmaRemapping,
  Iommu.AmdDomains,
  Iommu.IntelDomains,
  Debug.Output;

function UnderHypervisor: Boolean;
var
  Registers: TCpuidResult;
begin
  ExecuteCpuid(1, 0, Registers);
  Result := (Registers.Ecx and (LongWord(1) shl 31)) <> 0;
end;

function DefaultMode: TDmaRemappingMode;
begin
  {$ifopt R+}
  Result := DmaRemappingTranslated;
  {$else}
  if UnderHypervisor then
    Result := DmaRemappingTranslated
  else
    Result := DmaRemappingOff;
  {$endif}
end;

procedure WriteOffLine;
begin
  DebugBeginMessage;
  DebugWriteTag('iommu');
  DebugWriteLine('DMA remapping off (iommu=on to turn it on)');
  DebugEndMessage;
end;

procedure StartIommu;
var
  Mode: TDmaRemappingMode;
  HasIvrs: Boolean;
  HasDmar: Boolean;
  HasViot: Boolean;
begin
  HasIvrs := FindAcpiTable('IVRS', 0) <> nil;
  HasDmar := FindAcpiTable('DMAR', 0) <> nil;
  HasViot := FindAcpiTable('VIOT', 0) <> nil;
  if not HasIvrs and not HasDmar and not HasViot and not DeviceTreeIsAvailable then
    Exit;
  Mode := DmaRemappingModeFromOptions(DefaultMode);
  if not HasIvrs and not HasDmar then
  begin
    { A virtio IOMMU (VIOT or the device tree): its driver looks. }
    if Mode <> DmaRemappingOff then
      StartVirtualIommu(Mode)
    else if HasViot then
      WriteOffLine;
    Exit;
  end;
  if Mode = DmaRemappingOff then
  begin
    WriteOffLine;
    Exit;
  end;
  if HasIvrs then
    StartAmdDmaRemapping(Ord(Mode))
  else
    StartIntelDmaRemapping(Ord(Mode));
end;

end.
