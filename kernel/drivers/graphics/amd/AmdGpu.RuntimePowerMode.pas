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
  amdgpu's runtime power (Linux 7.3.7's amdgpu_device_detect_runtime_
  pm_mode, amdgpu_device_supports_boco, amdgpu_pmops_runtime_idle,
  _suspend and _resume, amdgpu_driver_load_kms's 5000 ms autosuspend
  and pm_runtime_allow): with amdgpu.runpm at its default, ATPX's PX
  first, else BOCO when the root port has _PR3, else BACO.

  BOCO is taken when the driver can bring the GPU back: while the
  driver holds nothing in the GPU (it stopped at stage 0 or 1, as it
  does unless amdgpu.stage asks for more) and the GPU shows nothing
  (not the console's, no pipe lit), the GPU's function is let go to D3
  after 5000 ms idle; the PCI bus then takes it down and, once every
  function below the root port is down too, the root port's _PR3 cuts
  its power. Resume: the bus brings it to D0; with its registers mapped
  the card is posted again (amdgpu_device_resume's need_post, AmdGpu.
  AsicInit). Past stage 1 (the PSP's ring, the TMR and the SMU's
  firmware in the GPU) resuming would need amdgpu_device_ip_resume's
  blocks, which are not built: runtime power stays off and the log says
  so; PX (ATPX's power control) and BACO (the SMU's messages) likewise.
}
unit AmdGpu.RuntimePowerMode;

{$mode objfpc}

interface

uses
  Io.DeviceNodes,
  Io.RuntimePowerEngine,
  AmdGpu.Device;

type
  TAmdRuntimePowerMode = (AmdRuntimePowerNone, AmdRuntimePowerPx, AmdRuntimePowerBoco, AmdRuntimePowerBaco);

function DetectAmdRuntimePowerMode(Gpu: PAmdGpu): TAmdRuntimePowerMode;
{ After the bring-up: takes part in runtime power when it can. }
procedure EnableAmdRuntimePower(Gpu: PAmdGpu);
function AmdGpuRuntimeIdle(Node: PDeviceNode): Boolean;
function AmdGpuRuntimeSuspend(Node: PDeviceNode): TRuntimePowerAnswer;
function AmdGpuRuntimeResume(Node: PDeviceNode): TRuntimePowerAnswer;

implementation

uses
  Runtime.Text,
  Kernel.Options,
  Io.RuntimePower,
  Debug.Output,
  AmdGpu.Log,
  AmdGpu.Identify,
  AmdGpu.AsicInit;

const
  AutosuspendMilliseconds = 5000;
  OptionLength = 8;

function RuntimePowerOption: LongInt;
var
  Option: array[0..OptionLength - 1] of Char;
begin
  Result := -1;
  if GetKernelOptionValue('amdgpu.runpm', @Option[0], OptionLength) then
    if TextIsEqual(@Option[0], '0') then
      Result := 0
    else if TextIsEqual(@Option[0], '1') then
      Result := 1
    else if TextIsEqual(@Option[0], '2') then
      Result := 2
    else if TextIsEqual(@Option[0], '-2') then
      Result := -2;
end;

function DetectAmdRuntimePowerMode(Gpu: PAmdGpu): TAmdRuntimePowerMode;
var
  Option: LongInt;
begin
  Result := AmdRuntimePowerNone;
  if Gpu^.Integrated then
    Exit;
  Option := RuntimePowerOption;
  case Option of
    -1, -2:
      if Gpu^.Platform.HasAtpx then
        Result := AmdRuntimePowerPx
      else if Gpu^.Platform.RootPortHasPowerResourcesD3 then
        Result := AmdRuntimePowerBoco
      else
        Result := AmdRuntimePowerBaco;
    1, 2:
      Result := AmdRuntimePowerBaco;
  end;
end;

{ amdgpu_runtime_idle_check_display, as far as the driver knows its
  displays: not the console's GPU, no pipe lit. }
function ShowsNothing(Gpu: PAmdGpu): Boolean;
begin
  Result := not AmdFirmwareFramebufferIsOurs(Gpu) and (Gpu^.Kms = nil);
  if Result and (Gpu^.Registers <> nil) then
    Result := AmdLitPipeCount(Gpu) = 0;
end;

function HoldsNothing(Gpu: PAmdGpu): Boolean;
begin
  Result := Gpu^.StageReached <= AmdStageProbe;
end;

procedure EnableAmdRuntimePower(Gpu: PAmdGpu);
var
  Node: PDeviceNode;
begin
  Node := PDeviceNode(Gpu^.Node);
  case DetectAmdRuntimePowerMode(Gpu) of
    AmdRuntimePowerNone:
      begin
        if not Gpu^.Integrated then
          AmdLog(Gpu, 'runtime pm: off (amdgpu.runpm=0)');
        Exit;
      end;
    AmdRuntimePowerPx:
      begin
        AmdLog(Gpu, 'runtime pm: Linux would use ATPX (PX); not done: ATPX''s power control is not built');
        Exit;
      end;
    AmdRuntimePowerBaco:
      begin
        AmdLog(Gpu, 'runtime pm: Linux would use BACO where the SMU supports it; not done (no SMU BACO messages)');
        Exit;
      end;
  end;
  if not HoldsNothing(Gpu) then
  begin
    AmdLog(Gpu, 'runtime pm: BOCO (the root port''s _PR3) is not used: past stage 1 the GPU holds the PSP''s and ' +
      'the SMU''s state, and bringing them back (amdgpu_device_ip_resume) is not built');
    Exit;
  end;
  if not ShowsNothing(Gpu) then
  begin
    AmdLog(Gpu, 'runtime pm: BOCO is not used while this GPU shows the console or a lit pipe');
    Exit;
  end;
  if Node = nil then
    Exit;
  AmdLog(Gpu, 'runtime pm: using BOCO (the root port''s _PR3), powered off after 5000 ms idle');
  SetDevicePowerDelay(Node, AutosuspendMilliseconds);
  DeviceSupportsRuntimePower(Node);
  AllowDevicePowerDown(Node);
end;

function GpuOf(Node: PDeviceNode): PAmdGpu;
begin
  Result := nil;
  if Node <> nil then
    Result := PAmdGpu(Node^.DriverContext);
end;

function AmdGpuRuntimeIdle(Node: PDeviceNode): Boolean;
var
  Gpu: PAmdGpu;
begin
  Gpu := GpuOf(Node);
  Result := (Gpu <> nil) and not Gpu^.BringUpRunning and HoldsNothing(Gpu) and ShowsNothing(Gpu);
end;

function AmdGpuRuntimeSuspend(Node: PDeviceNode): TRuntimePowerAnswer;
begin
  { amdgpu_pmops_runtime_checks; with no IP block running there is
    nothing to suspend (amdgpu_device_suspend), and BOCO itself is the
    bus's (D3, then the root port's _PR3). }
  if not AmdGpuRuntimeIdle(Node) then
    Exit(RuntimePowerBusy);
  AmdLog(GpuOf(Node), 'runtime suspend (BOCO)');
  Result := RuntimePowerDone;
end;

function AmdGpuRuntimeResume(Node: PDeviceNode): TRuntimePowerAnswer;
var
  Gpu: PAmdGpu;
begin
  Result := RuntimePowerDone;
  Gpu := GpuOf(Node);
  if Gpu = nil then
    Exit;
  AmdLog(Gpu, 'runtime resume (BOCO)');
  { amdgpu_device_resume: posted again when it needs it; without the
    registers mapped (stage 0) nothing of the GPU is used. }
  if (Gpu^.Registers <> nil) and AmdGpuNeedsPost(Gpu) then
  begin
    Gpu^.AsicInitDone := False;
    if not PostAmdGpu(Gpu) then
      AmdLog(Gpu, 'runtime resume: the card could not be posted again; it stays unposted until used');
  end;
end;

end.
