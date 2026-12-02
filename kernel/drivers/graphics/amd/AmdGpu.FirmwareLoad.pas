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
  The AMD driver's firmware files (docs/Graphics.md, "Firmware: the PSP
  loads it"): which file each chip needs for each part (linux-firmware's
  names, as Linux's MODULE_FIRMWARE lines request them; the generation
  and the PSP and SMU versions pick them) and reading one from
  /lib/firmware with Io.Firmware, waiting on the bring-up thread until it
  arrives (at most 30 seconds: the system volume may still be mounting),
  its common header checked.
}
unit AmdGpu.FirmwareLoad;

{$mode objfpc}

interface

uses
  AmdGpu.Device,
  AmdGpu.FirmwareFiles;

type
  { The files the driver loads. }
  TAmdFirmwarePart = (AmdFirmwareSecureOs, AmdFirmwareSmu, AmdFirmwareDmcub, AmdFirmwareSdma, AmdFirmwareRlc,
    AmdFirmwareMe, AmdFirmwarePfp, AmdFirmwareCe, AmdFirmwareMec, AmdFirmwareMec2, AmdFirmwareMes,
    AmdFirmwareMesKiq, AmdFirmwareImu, AmdFirmwareToc);

  TAmdFirmwareFile = record
    Data: PByte;
    Bytes: LongWord;
    Header: TAmdFirmwareHeader;
  end;

{ The file's name under /lib/firmware for this GPU, or nil when its
  generation has none for Part (Navi 4x has no CE; Navi 2x no MES). }
function AmdFirmwareName(Gpu: PAmdGpu; Part: TAmdFirmwarePart): PChar;

{ Reads and checks it; False, logged, when it is missing or damaged. }
function LoadAmdFirmware(Gpu: PAmdGpu; Part: TAmdFirmwarePart; out FirmwareFile: TAmdFirmwareFile): Boolean;
procedure ReleaseAmdFirmware(var FirmwareFile: TAmdFirmwareFile);

implementation

uses
  Kernel.Threads,
  Kernel.Events,
  Memory.KernelHeap,
  Io.Firmware,
  Debug.Output,
  AmdGpu.Log;

const
  ArrivalTimeoutMilliseconds = 30000;

  { Navi 22 (Linux's navy_flounder names). }
  Navi22Names: array[TAmdFirmwarePart] of PChar = ('amdgpu/navy_flounder_sos.bin', 'amdgpu/navy_flounder_smc.bin',
    'amdgpu/navy_flounder_dmcub.bin', 'amdgpu/navy_flounder_sdma.bin', 'amdgpu/navy_flounder_rlc.bin',
    'amdgpu/navy_flounder_me.bin', 'amdgpu/navy_flounder_pfp.bin', 'amdgpu/navy_flounder_ce.bin',
    'amdgpu/navy_flounder_mec.bin', 'amdgpu/navy_flounder_mec2.bin', nil, nil, nil, nil);
  { Navi 48 (the IP-version names). }
  Navi48Names: array[TAmdFirmwarePart] of PChar = ('amdgpu/psp_14_0_3_sos.bin', 'amdgpu/smu_14_0_3.bin',
    'amdgpu/dcn_4_0_1_dmcub.bin', 'amdgpu/sdma_7_0_1.bin', 'amdgpu/gc_12_0_1_rlc.bin', 'amdgpu/gc_12_0_1_me.bin',
    'amdgpu/gc_12_0_1_pfp.bin', nil, 'amdgpu/gc_12_0_1_mec.bin', nil, 'amdgpu/gc_12_0_1_mes.bin',
    'amdgpu/gc_12_0_1_mes1.bin', 'amdgpu/gc_12_0_1_imu.bin', 'amdgpu/gc_12_0_1_toc.bin');

type
  TArrival = record
    Done: TEvent;
    Data: PByte;
    Size: QWord;
  end;
  PArrival = ^TArrival;

procedure Arrived(Context: Pointer; Data: PByte; Size: QWord);
var
  Arrival: PArrival;
begin
  Arrival := PArrival(Context);
  Arrival^.Data := Data;
  Arrival^.Size := Size;
  SignalEvent(Arrival^.Done);
end;

function AmdFirmwareName(Gpu: PAmdGpu; Part: TAmdFirmwarePart): PChar;
begin
  case Gpu^.Generation of
    AmdGenerationNavi2x: Result := Navi22Names[Part];
    AmdGenerationNavi4x: Result := Navi48Names[Part];
  else
    Result := nil;
  end;
end;

function LoadAmdFirmware(Gpu: PAmdGpu; Part: TAmdFirmwarePart; out FirmwareFile: TAmdFirmwareFile): Boolean;
var
  Name: PChar;
  Arrival: PArrival;
  Checked: TAmdFirmwareResult;
begin
  Result := False;
  FirmwareFile.Data := nil;
  FirmwareFile.Bytes := 0;
  Name := AmdFirmwareName(Gpu, Part);
  if Name = nil then
    Exit;
  { On the heap: if the wait gives up, the late answer still has
    somewhere to land (it is then let go of, never freed). }
  Arrival := AllocateZeroedKernelMemory(SizeOf(TArrival));
  if Arrival = nil then
    Exit;
  InitializeEvent(Arrival^.Done, EventKindNotification, False);
  RequestFirmware(Name, @Arrived, Arrival);
  if WaitForEventWithOptions(Arrival^.Done, ArrivalTimeoutMilliseconds, False) <> WaitSignaled then
  begin
    AmdLogBegin(Gpu);
    DebugWrite('/lib/firmware/');
    DebugWrite(Name);
    DebugWriteLine(' did not arrive in 30 s (no system volume?)');
    AmdLogEnd;
    Exit;
  end;
  if Arrival^.Data = nil then
  begin
    AmdLogBegin(Gpu);
    DebugWrite('/lib/firmware/');
    DebugWrite(Name);
    DebugWriteLine(' is missing: make system-disk installs it when ~/Downloads/sources/linux-firmware has it');
    AmdLogEnd;
    FreeKernelMemory(Arrival);
    Exit;
  end;
  FirmwareFile.Data := Arrival^.Data;
  FirmwareFile.Bytes := Arrival^.Size;
  FreeKernelMemory(Arrival);
  Checked := ParseAmdFirmwareHeader(FirmwareFile.Data, FirmwareFile.Bytes, FirmwareFile.Header);
  if Checked <> FirmwareParsed then
  begin
    AmdLogBegin(Gpu);
    DebugWrite(Name);
    DebugWrite(' is refused: ');
    DebugWriteLine(AmdFirmwareResultText(Checked));
    AmdLogEnd;
    ReleaseAmdFirmware(FirmwareFile);
    Exit;
  end;
  AmdLogBegin(Gpu);
  DebugWrite(Name);
  DebugWrite(': header v');
  DebugWriteDecimal(FirmwareFile.Header.HeaderVersionMajor);
  DebugWrite('.');
  DebugWriteDecimal(FirmwareFile.Header.HeaderVersionMinor);
  DebugWrite(', IP ');
  DebugWriteDecimal(FirmwareFile.Header.IpVersionMajor);
  DebugWrite('.');
  DebugWriteDecimal(FirmwareFile.Header.IpVersionMinor);
  DebugWrite(', version 0x');
  DebugWriteHex(FirmwareFile.Header.FirmwareVersion, 1);
  DebugWrite(', ');
  DebugWriteDecimal(FirmwareFile.Header.CodeBytes);
  DebugWriteLine(' bytes of code');
  AmdLogEnd;
  Result := True;
end;

procedure ReleaseAmdFirmware(var FirmwareFile: TAmdFirmwareFile);
begin
  if FirmwareFile.Data <> nil then
    FreeKernelMemory(FirmwareFile.Data);
  FirmwareFile.Data := nil;
  FirmwareFile.Bytes := 0;
end;

end.
