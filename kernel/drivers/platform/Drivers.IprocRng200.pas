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
  iproc-rng200: the Broadcom random number generator of the BCM2711
  and BCM2712 (the Raspberry Pi 4's and 5's; Linux's drivers/char/
  hw_random/iproc-rng200.c): its generator turned on (RNG_CTRL's RBG
  enable), then words taken from its FIFO while RNG_FIFO_COUNT says
  there are some; a generator that reports a NIST or lockout failure
  is reset once per read (both soft resets, interrupt status cleared,
  as iproc_rng200_restart does). An entropy source "iproc-rng200" of
  the default quality.
}
unit Drivers.IprocRng200;

{$mode objfpc}

interface

procedure RegisterIprocRng200Driver;

implementation

uses
  Runtime.Memory,
  Memory.DeviceMapping,
  Memory.KernelHeap,
  Kernel.Clock,
  Kernel.Scheduler,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.DeviceManager,
  Io.PlatformDevices,
  Io.DeviceTreeMatching,
  Io.DeviceTreeBus,
  Io.DeviceTreeDrivers,
  Io.EntropySources;

const
  RngControl = $00;
  RngControlGeneratorMask = $00001FFF;
  RngControlGeneratorEnable = $00000001;
  RngSoftReset = $04;
  RbgSoftReset = $08;
  RngInterruptStatus = $18;
  RngStatusLockoutFailure = LongWord($80000000);
  RngStatusNistFailure = $00000020;
  RngFifoData = $20;
  RngFifoCount = $24;
  RngFifoCountMask = $FF;
  IdleMilliseconds = 1000;
  RegisterSpan = $28;

type
  PRng200 = ^TRng200;
  TRng200 = record
    Registers: PByte;
    Bytes: QWord;
    Source: PEntropySource;
  end;

  PLongWordRegister = ^LongWord;

var
  Matches: array[0..4] of TDeviceMatch;
  Description: TDriverDescription;

const
  Compatibles: array[0..3] of PChar = ('brcm,bcm2711-rng200', 'brcm,bcm7211-rng200', 'brcm,bcm7278-rng200',
    'brcm,iproc-rng200');

function ReadRegister(Rng: PRng200; Offset: LongWord): LongWord;
begin
  Result := PLongWordRegister(Rng^.Registers + Offset)^;
end;

procedure WriteRegister(Rng: PRng200; Offset, Value: LongWord);
begin
  PLongWordRegister(Rng^.Registers + Offset)^ := Value;
end;

procedure SetGenerator(Rng: PRng200; Enabled: Boolean);
var
  Value: LongWord;
begin
  Value := ReadRegister(Rng, RngControl) and not LongWord(RngControlGeneratorMask);
  if Enabled then
    Value := Value or RngControlGeneratorEnable;
  WriteRegister(Rng, RngControl, Value);
end;

procedure Restart(Rng: PRng200);
begin
  SetGenerator(Rng, False);
  WriteRegister(Rng, RngInterruptStatus, LongWord($FFFFFFFF));
  WriteRegister(Rng, RbgSoftReset, ReadRegister(Rng, RbgSoftReset) or 1);
  WriteRegister(Rng, RngSoftReset, ReadRegister(Rng, RngSoftReset) or 1);
  WriteRegister(Rng, RngSoftReset, ReadRegister(Rng, RngSoftReset) and not LongWord(1));
  WriteRegister(Rng, RbgSoftReset, ReadRegister(Rng, RbgSoftReset) and not LongWord(1));
  SetGenerator(Rng, True);
end;

function ReadRandom(Context: Pointer; Buffer: PByte; Capacity: LongWord; Wait: Boolean): LongInt;
var
  Rng: PRng200;
  Remaining: LongWord;
  Resets: LongInt;
  Idle: QWord;
  Word_: LongWord;
  Count: LongWord;
begin
  Rng := PRng200(Context);
  Remaining := Capacity;
  Resets := 0;
  Idle := UptimeMilliseconds + IdleMilliseconds;
  while (Remaining > 0) and (UptimeMilliseconds < Idle) do
  begin
    if (ReadRegister(Rng, RngInterruptStatus) and (RngStatusLockoutFailure or RngStatusNistFailure)) <> 0 then
    begin
      if Resets >= 1 then
        Break;
      Restart(Rng);
      Inc(Resets);
    end;
    if (ReadRegister(Rng, RngFifoCount) and RngFifoCountMask) > 0 then
    begin
      Word_ := ReadRegister(Rng, RngFifoData);
      Count := 4;
      if Remaining < 4 then
        Count := Remaining;
      CopyMemory(Buffer + (Capacity - Remaining), @Word_, Count);
      Dec(Remaining, Count);
      Idle := UptimeMilliseconds + IdleMilliseconds;
    end
    else if not Wait then
      Break
    else
      SleepMilliseconds(1);
  end;
  Result := LongInt(Capacity - Remaining);
end;

function StartRng(Node: PDeviceNode): TDeviceStartStatus;
var
  Device: PPlatformDevice;
  Rng: PRng200;
begin
  Result := DeviceStartFailed;
  Device := Io.DeviceTreeBus.PlatformDeviceOfNode(Node);
  if Device = nil then
    Exit;
  Rng := AllocateZeroedKernelMemory(SizeOf(TRng200));
  if Rng = nil then
    Exit;
  Rng^.Registers := PByte(MapPlatformMemory(Device, 0, Rng^.Bytes));
  if (Rng^.Registers = nil) or (Rng^.Bytes < RegisterSpan) then
  begin
    if Rng^.Registers <> nil then
      UnmapDeviceMemory(Rng^.Registers, Rng^.Bytes);
    FreeKernelMemory(Rng);
    Exit;
  end;
  SetGenerator(Rng, True);
  Node^.DriverContext := Rng;
  Rng^.Source := RegisterEntropySource(Node, 'iproc-rng200', 0, @ReadRandom, Rng);
  Result := DeviceStartOk;
end;

function StopRng(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Rng: PRng200;
begin
  Rng := PRng200(Node^.DriverContext);
  if Rng <> nil then
  begin
    UnregisterEntropySource(Rng^.Source);
    Rng^.Source := nil;
    SetGenerator(Rng, False);
  end;
  Result := True;
end;

procedure RemoveRng(Node: PDeviceNode);
var
  Rng: PRng200;
begin
  Rng := PRng200(Node^.DriverContext);
  if Rng = nil then
    Exit;
  UnmapDeviceMemory(Rng^.Registers, Rng^.Bytes);
  FreeKernelMemory(Rng);
  Node^.DriverContext := nil;
end;

procedure RegisterIprocRng200Driver;
begin
  FillCompatibleMatches(Matches, Compatibles);
  RegisterDeviceTreeDriver(Description, 'iproc-rng200', @Matches[0], DeviceServiceIoSystem, @StartRng);
  Description.StopDevice := @StopRng;
  Description.RemoveDevice := @RemoveRng;
end;

end.
