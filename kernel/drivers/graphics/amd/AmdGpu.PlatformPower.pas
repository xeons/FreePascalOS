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
  What the platform's ACPI says about an AMD GPU's power, and what the
  driver asks of it (docs/architecture/amd-graphics.md, "A discrete GPU on a laptop"):

  - the GPU's and its root port's device nodes, with their power
    resources for D0 (_PR0) and D3hot (_PR3: the platform can cut the
    power, D3cold) and the _PS0/_PS3 methods; amdgpu's ATPX, ATRM, ATIF
    and ATCS methods, which say a laptop with two GPUs. Found by name
    only: nothing is evaluated to describe them;
  - bringing a GPU that is not in D0 up when the options ask for its
    registers, as Linux's pci_set_power_state(D0) does through
    acpi_device_set_power: the D0 power resources on, _PS0, then the
    function's own power state D0, the 10 ms a function needs after
    D3hot, and its BARs and command register written back if the
    transition reset it. The driver never turns a GPU off and never asks
    the platform to cut its power;
  - the video BIOS of a GPU that has no ROM of its own (a laptop's
    discrete GPU, whose image is in the system firmware), through ATRM
    in 4 KiB pieces.

  ATRM follows Linux's drivers/gpu/drm/amd/amdgpu/amdgpu_bios.c
  (amdgpu_atrm_call, amdgpu_atrm_get_bios) and the methods' names
  amdgpu_acpi.c and amdgpu_atpx_handler.c, which carry this notice:

  Copyright 2008 Advanced Micro Devices, Inc.
  Copyright 2008 Red Hat Inc.
  Copyright 2009 Jerome Glisse.

  Permission is hereby granted, free of charge, to any person obtaining a
  copy of this software and associated documentation files (the "Software"),
  to deal in the Software without restriction, including without limitation
  the rights to use, copy, modify, merge, publish, distribute, sublicense,
  and/or sell copies of the Software, and to permit persons to whom the
  Software is furnished to do so, subject to the following conditions:

  The above copyright notice and this permission notice shall be included in
  all copies or substantial portions of the Software.

  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL
  THE COPYRIGHT HOLDER(S) OR AUTHOR(S) BE LIABLE FOR ANY CLAIM, DAMAGES OR
  OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE,
  ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR
  OTHER DEALINGS IN THE SOFTWARE.
}
unit AmdGpu.PlatformPower;

{$mode objfpc}

interface

uses
  AmdGpu.Device;

{ Fills Gpu^.Platform from the namespace (after AmdGpu.PciPath found
  the root port) and logs it. }
procedure DescribeAmdPlatformPower(Gpu: PAmdGpu);

{ Brings a GPU that is not in D0 to D0; False (logged) when it is still
  not there or does not answer afterwards. }
function PowerUpAmdGpu(Gpu: PAmdGpu): Boolean;

{ The GPU's video BIOS through its ATRM method into Buffer (at most
  Capacity bytes); the bytes read, 0 when there is no ATRM or it gave
  nothing. }
function ReadAmdAtrmBios(Gpu: PAmdGpu; Buffer: PByte; Capacity: LongWord): LongWord;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Kernel.Scheduler,
  Kernel.Options,
  Io.Pci,
  Io.AcpiNamespace,
  Io.AcpiPciDevices,
  Firmware.AmlValues,
  Firmware.AmlNamespace,
  Firmware.AmlInterpreter,
  Firmware.AcpiDeviceWalk,
  Debug.Output,
  AmdGpu.BusPath,
  AmdGpu.PciPath,
  AmdGpu.Log;

const
  PciCapabilityPowerManagement = 1;
  { PCI Power Management: a function needs 10 ms after D3hot to D0
    before it is accessed (Linux's pci_pm_d3hot_delay). }
  D3HotRecoveryMilliseconds = 10;
  { After the platform turned power resources on: the link needs up to
    100 ms before the function answers (PCI Express's Trhfa). }
  PowerOnRecoveryMilliseconds = 100;
  BarCount = 6;
  { ATRM gives the image in pieces of this size (ATRM_BIOS_PAGE). }
  AtrmPage = 4096;

function NodeOf(Device: PPciDevice): PAmlNode;
begin
  Result := FindPciDeviceNode(Device^.Segment, Device^.Bus, Device^.Device, Device^.FunctionNumber);
end;

function HasChild(Node: PAmlNode; Name: PChar): Boolean;
begin
  Result := (Node <> nil) and (FindChild(Node, SegmentOf(Name)) <> nil);
end;

function RootPortOf(Gpu: PAmdGpu): PPciDevice;
begin
  Result := nil;
  if Gpu^.UpstreamBridgeCount > 0 then
    Result := Gpu^.UpstreamBridges[Gpu^.UpstreamBridgeCount - 1];
end;

procedure WriteYesNo(Name: PChar; Value: Boolean);
begin
  DebugWrite(Name);
  if Value then
    DebugWrite(' yes')
  else
    DebugWrite(' no');
end;

{ amdgpu_device_detect_runtime_pm_mode with runpm's default (-1, auto):
  ATPX's PX, else BOCO when the link partner (the root port) has _PR3,
  else BACO. Only said: the GPU is never runtime suspended, as resuming
  it from BOCO's power off (or BACO) needs what this driver does not
  have: the video BIOS's ASIC init through the ATOM interpreter, the
  PSP's bootloader steps and the SMU's firmware run again, the IP blocks
  set up again (amdgpu_device_resume) and the display lit again; and the
  idle check needs the display and its users counted
  (amdgpu_pmops_runtime_checks). With it, BOCO would be: 5000 ms
  autosuspend, allowed, only a GPU that is not the console's. }
procedure DescribeRuntimePowerMode(Gpu: PAmdGpu);
const
  OptionLength = 8;
var
  Option: array[0..OptionLength - 1] of Char;
begin
  if GetKernelOptionValue('amdgpu.runpm', @Option[0], OptionLength) and TextIsEqual(@Option[0], '0') then
  begin
    AmdLog(Gpu, 'runtime pm is manually disabled (amdgpu.runpm=0)');
    Exit;
  end;
  if Gpu^.Integrated then
    AmdLog(Gpu, 'runtime pm: not for an integrated GPU (the platform''s)')
  else if Gpu^.Platform.HasAtpx then
    AmdLog(Gpu, 'runtime pm: Linux would use ATPX (PX); not done: the driver cannot bring the GPU back from ' +
      'power off (no ASIC init, PSP and SMU bootloading or display setup on resume)')
  else if Gpu^.Platform.RootPortHasPowerResourcesD3 then
    AmdLog(Gpu, 'runtime pm: Linux would use BOCO (the root port''s _PR3, 5000 ms); not done: the driver cannot ' +
      'bring the GPU back from power off (no ASIC init, PSP and SMU bootloading or display setup on resume)')
  else
    AmdLog(Gpu, 'runtime pm: Linux would use BACO where the SMU supports it; not done (no SMU BACO messages)');
end;

procedure DescribeAmdPlatformPower(Gpu: PAmdGpu);
var
  Node: PAmlNode;
  RootNode: PAmlNode;
  Facts: ^TAmdPlatformFacts;
begin
  Facts := @Gpu^.Platform;
  ZeroMemory(Facts, SizeOf(TAmdPlatformFacts));
  if not AcpiNamespaceIsLoaded then
  begin
    AmdLog(Gpu, 'ACPI: no namespace; nothing known of the platform''s power control');
    Exit;
  end;
  LockAmlInterpreter;
  Node := NodeOf(Gpu^.Pci);
  RootNode := nil;
  if RootPortOf(Gpu) <> nil then
    RootNode := NodeOf(RootPortOf(Gpu));
  Facts^.HasNode := Node <> nil;
  Facts^.HasRootPortNode := RootNode <> nil;
  if Node <> nil then
    BuildPath(Node, Facts^.NodePath);
  Facts^.HasPowerResourcesD0 := HasChild(Node, '_PR0');
  Facts^.HasPowerResourcesD3 := HasChild(Node, '_PR3');
  Facts^.HasPs0 := HasChild(Node, '_PS0');
  Facts^.HasPs3 := HasChild(Node, '_PS3');
  Facts^.RootPortHasPowerResourcesD0 := HasChild(RootNode, '_PR0');
  Facts^.RootPortHasPowerResourcesD3 := HasChild(RootNode, '_PR3');
  Facts^.HasAtpx := HasChild(Node, 'ATPX');
  Facts^.HasAtrm := HasChild(Node, 'ATRM');
  Facts^.HasAtif := HasChild(Node, 'ATIF');
  Facts^.HasAtcs := HasChild(Node, 'ATCS');
  UnlockAmlInterpreter;

  AmdLogBegin(Gpu);
  DebugWrite('ACPI: ');
  if not Facts^.HasNode then
    DebugWrite('no device node')
  else
  begin
    DebugWrite(@Facts^.NodePath[0]);
    DebugWrite(':');
    WriteYesNo(' _PR0', Facts^.HasPowerResourcesD0);
    WriteYesNo(', _PR3', Facts^.HasPowerResourcesD3);
    WriteYesNo(', _PS0', Facts^.HasPs0);
    WriteYesNo(', _PS3', Facts^.HasPs3);
    WriteYesNo(', ATPX', Facts^.HasAtpx);
    WriteYesNo(', ATRM', Facts^.HasAtrm);
    WriteYesNo(', ATIF', Facts^.HasAtif);
    WriteYesNo(', ATCS', Facts^.HasAtcs);
  end;
  if Facts^.HasRootPortNode then
  begin
    WriteYesNo('; root port _PR0', Facts^.RootPortHasPowerResourcesD0);
    WriteYesNo(', _PR3', Facts^.RootPortHasPowerResourcesD3);
  end;
  DebugWriteLine('');
  AmdLogEnd;
  if Facts^.HasPowerResourcesD3 or Facts^.RootPortHasPowerResourcesD3 or Facts^.HasAtpx then
    AmdLog(Gpu, 'the platform can cut this GPU''s power (D3cold, a laptop''s second GPU); the driver never asks it ' +
      'to, and only powers the GPU up');
  DescribeRuntimePowerMode(Gpu);
end;

{ The node a power resource list's element names. }
function ResolveNode(const Value: TAmlValue): PAmlNode;
begin
  case Value.Kind of
    AmlNodeReference:
      Result := PAmlNode(Value.Node);
    AmlNamePath:
      Result := LookupNameString(PAmlNode(Value.Node), Value.Bytes^.Data, Value.Bytes^.Length);
    AmlString:
      Result := LookupText(NamespaceRoot, PChar(Value.Bytes^.Data));
  else
    Result := nil;
  end;
end;

function Run(Node: PAmlNode; Name: PChar): Boolean;
var
  Ignored: TAmlValue;
begin
  Result := HasChild(Node, Name) and EvaluatePath(Node, Name, nil, 0, Ignored);
  if Result then
    ReleaseValue(Ignored);
end;

{ acpi_device_set_power(D0): every power resource of _PR0 on, then
  _PS0. True when anything was run. }
function EnterD0(Gpu: PAmdGpu; Node: PAmlNode): Boolean;
var
  List: TAmlValue;
  Index: LongWord;
  Resource: PAmlNode;
begin
  Result := False;
  if Node = nil then
    Exit;
  if EvaluateChild(Node, '_PR0', List) then
  begin
    Index := 0;
    while (List.Kind = AmlPackage) and (Index < List.Package^.Count) do
    begin
      Resource := ResolveNode(List.Package^.Elements[Index]);
      Inc(Index);
      if (Resource = nil) or (Resource^.Kind <> NodePowerResource) then
        Continue;
      { A resource already on (_STA 1) is left as it is. }
      if HasChild(Resource, '_STA') and ((ChildInteger(Resource, '_STA', 0) and 1) <> 0) then
        Continue;
      AmdLog(Gpu, 'ACPI: turning a D0 power resource on (_ON)');
      Result := Run(Resource, '_ON') or Result;
    end;
    ReleaseValue(List);
  end;
  if HasChild(Node, '_PS0') then
  begin
    AmdLog(Gpu, 'ACPI: running _PS0');
    Result := Run(Node, '_PS0') or Result;
  end;
end;

function PowerUpAmdGpu(Gpu: PAmdGpu): Boolean;
var
  Capability: Word;
  ControlStatus: Word;
  Bars: array[0..BarCount - 1] of LongWord;
  Command: Word;
  Index: LongInt;
  RanAcpi: Boolean;
  WasD3Hot: Boolean;
begin
  Result := False;
  Capability := FindPciCapability(Gpu^.Pci, PciCapabilityPowerManagement);
  for Index := 0 to BarCount - 1 do
    Bars[Index] := PciRead32(Gpu^.Pci, PciConfigurationBar0 + Index * 4);
  Command := PciRead16(Gpu^.Pci, PciConfigurationCommand);
  RanAcpi := False;
  if AcpiNamespaceIsLoaded then
  begin
    LockAmlInterpreter;
    RanAcpi := EnterD0(Gpu, NodeOf(Gpu^.Pci));
    UnlockAmlInterpreter;
  end;
  if RanAcpi then
    SleepMilliseconds(PowerOnRecoveryMilliseconds);
  if Capability <> 0 then
  begin
    ControlStatus := PciRead16(Gpu^.Pci, Capability + PowerManagementControlStatus);
    WasD3Hot := PciPowerStateOf(ControlStatus) = 3;
    if PciPowerStateOf(ControlStatus) <> 0 then
    begin
      AmdLog(Gpu, 'setting the PCI power state to D0');
      PciWrite16(Gpu^.Pci, Capability + PowerManagementControlStatus, ControlStatus and not Word(PowerStateMask));
      SleepMilliseconds(D3HotRecoveryMilliseconds);
      { Without No_Soft_Reset, D3hot to D0 reset the function: its BARs
        and command register are written back (pci_restore_state). }
      if WasD3Hot and ((ControlStatus and PowerNoSoftReset) = 0) then
      begin
        AmdLog(Gpu, 'the GPU was reset by leaving D3hot: its BARs and command register are written back');
        for Index := 0 to BarCount - 1 do
          PciWrite32(Gpu^.Pci, PciConfigurationBar0 + Index * 4, Bars[Index]);
        PciWrite16(Gpu^.Pci, PciConfigurationCommand, Command);
      end;
    end;
  end;
  if not PciFunctionAnswers(PciRead32(Gpu^.Pci, PciConfigurationVendorId)) then
  begin
    AmdLog(Gpu, 'the GPU does not answer after powering it up; left alone');
    Exit;
  end;
  Gpu^.PowerState := ReadAmdPowerState(Gpu);
  if Gpu^.PowerState <> 0 then
  begin
    AmdLogBegin(Gpu);
    DebugWrite('the GPU stays in D');
    DebugWriteDecimal(Gpu^.PowerState);
    DebugWriteLine(' after powering it up; left alone');
    AmdLogEnd;
    Exit;
  end;
  AmdLog(Gpu, 'the GPU is in D0 now');
  Result := True;
end;

{ amdgpu_atrm_call: ATRM(offset, length) gives a buffer. }
function CallAtrm(Method: PAmlNode; Buffer: PByte; Offset, Length: LongWord): LongWord;
var
  Arguments: array[0..1] of TAmlValue;
  Value: TAmlValue;
begin
  Result := 0;
  Arguments[0] := MakeInteger(Offset);
  Arguments[1] := MakeInteger(Length);
  if EvaluateNode(Method, @Arguments[0], 2, Value) then
  begin
    if Value.Kind = AmlBuffer then
    begin
      Result := ValueLength(Value);
      if Result > Length then
        Result := Length;
      CopyMemory(Buffer + Offset, ValueData(Value), Result);
    end;
    ReleaseValue(Value);
  end;
  ReleaseValue(Arguments[0]);
  ReleaseValue(Arguments[1]);
end;

function ReadAmdAtrmBios(Gpu: PAmdGpu; Buffer: PByte; Capacity: LongWord): LongWord;
var
  Node: PAmlNode;
  Method: PAmlNode;
  Got: LongWord;
begin
  Result := 0;
  if not Gpu^.Platform.HasAtrm or not AcpiNamespaceIsLoaded then
    Exit;
  LockAmlInterpreter;
  Node := NodeOf(Gpu^.Pci);
  Method := nil;
  if Node <> nil then
    Method := FindChild(Node, SegmentOf('ATRM'));
  if Method <> nil then
    while Result + AtrmPage <= Capacity do
    begin
      Got := CallAtrm(Method, Buffer, Result, AtrmPage);
      Inc(Result, Got);
      if Got < AtrmPage then
        Break;
    end;
  UnlockAmlInterpreter;
end;

end.
