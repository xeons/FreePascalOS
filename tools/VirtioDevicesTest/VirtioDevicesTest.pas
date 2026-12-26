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
  Host test of the virtio devices' plain Pascal parts (make
  virtio-devices-test): the virtio-mmio command line form as Linux's
  vm_cmdline_set and memparse read it.

  Prints every failed check and exits with 1 if there was one.
}
program VirtioDevicesTest;

{$mode objfpc}

uses
  SysUtils,
  Drivers.VirtioMmioCommandLine;

var
  Failures: Integer = 0;
  Checks: Integer = 0;

procedure Check(Condition: Boolean; const What: string);
begin
  Inc(Checks);
  if not Condition then
  begin
    WriteLn('VIRTIO DEVICES TEST: failed: ', What);
    Inc(Failures);
  end;
end;

procedure CheckNumber(Actual, Expected: QWord; const What: string);
begin
  Check(Actual = Expected, What + ' is ' + IntToStr(Actual) + ', expected ' + IntToStr(Expected));
end;

procedure TestMemorySizes;
var
  Taken: LongWord;
begin
  CheckNumber(ParseMemorySize('512', Taken), 512, 'memparse 512');
  CheckNumber(Taken, 3, 'memparse 512 takes');
  CheckNumber(ParseMemorySize('0x200', Taken), 512, 'memparse 0x200');
  CheckNumber(ParseMemorySize('010', Taken), 8, 'memparse 010 (octal)');
  CheckNumber(ParseMemorySize('4K', Taken), 4096, 'memparse 4K');
  CheckNumber(Taken, 2, 'memparse 4K takes the suffix');
  CheckNumber(ParseMemorySize('1m', Taken), 1 shl 20, 'memparse 1m');
  CheckNumber(ParseMemorySize('2G', Taken), QWord(2) shl 30, 'memparse 2G');
  CheckNumber(ParseMemorySize('1T', Taken), QWord(1) shl 40, 'memparse 1T');
  CheckNumber(ParseMemorySize('1P', Taken), QWord(1) shl 50, 'memparse 1P');
  CheckNumber(ParseMemorySize('1E', Taken), QWord(1) shl 60, 'memparse 1E');
  CheckNumber(ParseMemorySize('32E', Taken), High(QWord), 'memparse 32E saturates');
  CheckNumber(ParseMemorySize('K', Taken), 0, 'memparse K alone');
  CheckNumber(Taken, 0, 'memparse K alone takes nothing');
  CheckNumber(ParseMemorySize('0', Taken), 0, 'memparse 0');
  CheckNumber(Taken, 1, 'memparse 0 takes one');
end;

procedure TestCommandLineDevices;
var
  Device: TVirtioMmioCommandLineDevice;
begin
  Check(ParseVirtioMmioDevice('512@0xfeb00000:5', Device), '512@0xfeb00000:5');
  CheckNumber(Device.Size, 512, 'its size');
  CheckNumber(Device.Base, $FEB00000, 'its base');
  CheckNumber(Device.Interrupt, 5, 'its interrupt');
  Check(not Device.HasId, 'no id');
  Check(ParseVirtioMmioDevice('0x200@0xfeb00200:6:3', Device), '0x200@0xfeb00200:6:3');
  Check(Device.HasId and (Device.Id = 3), 'id 3');
  Check(ParseVirtioMmioDevice('1K@0x10000000:48', Device), '1K@0x10000000:48');
  CheckNumber(Device.Size, 1024, '1K');
  Check(ParseVirtioMmioDevice('4096@268435456:9', Device), 'a decimal base');
  CheckNumber(Device.Base, 268435456, 'the decimal base');
  Check(ParseVirtioMmioDevice('512@0xfeb00000:5:-1', Device) and (Device.Id = -1), 'a negative id (%d)');
  Check(not ParseVirtioMmioDevice('512@0xfeb00000:0', Device), 'interrupt 0 refused');
  Check(not ParseVirtioMmioDevice('512@0xfeb00000', Device), 'no interrupt refused');
  Check(not ParseVirtioMmioDevice('512@0xfeb00000:5x', Device), 'characters after the interrupt refused');
  Check(not ParseVirtioMmioDevice('512@0xfeb00000:5:', Device), 'a colon without an id refused');
  Check(not ParseVirtioMmioDevice('512@0xfeb00000:5:2:1', Device), 'a fourth part refused');
  Check(not ParseVirtioMmioDevice('512:0xfeb00000:5', Device), 'no @ refused');
  Check(not ParseVirtioMmioDevice('512@:5', Device), 'no base refused');
  Check(not ParseVirtioMmioDevice('', Device), 'empty refused');
end;

begin
  TestMemorySizes;
  TestCommandLineDevices;
  if Failures > 0 then
  begin
    WriteLn('VIRTIO DEVICES TEST FAILED: ', Failures, ' of ', Checks, ' checks');
    Halt(1);
  end;
  WriteLn('VIRTIO DEVICES TEST PASSED: ', Checks, ' checks');
end.
