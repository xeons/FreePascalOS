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
  The Raspberry Pi 5's fan connector (untested on the board).

  The fan's PWM input is RP1's GPIO 45 ("FAN_PWM"). Linux drives it with
  RP1's PWM1 channel 3, inverted (the device tree's cooling_fan node:
  pwms = <&rp1_pwm1 3 41566 PWM_POLARITY_INVERTED>, cooling level 0 is
  duty 0): the pin high stops the fan, low runs it at full speed. The
  firmware does not run the fan for the operating system; without a
  driver it stands still.

  Speeds between off and full go through the PWM block (Drivers.Rp1Pwm,
  which sets up RP1's clock generator for it): the pin then takes its
  first function, PWM1 channel 3 (as Linux's pinctrl-rp1 lists GPIO 45).
  Where the PWM cannot be set up (it does not read back as set), the
  pin is a plain output instead (function SYS_RIO): the fan is either
  off or at full speed (any speed above 0), as before.

  RP1's GPIO node ("raspberrypi,rp1-gpio") has three register ranges:
  the IO banks (each pin's STATUS and CTRL, 8 bytes per pin), the RIO
  blocks (OUT, OE, IN, with atomic XOR/SET/CLR aliases at +1000h,
  +2000h, +3000h) and the pads (one word per pin after a voltage
  word). GPIO 45 is pin 11 of bank 2 (GPIOs 34 to 53), whose IO, RIO
  and pads start at 8000h, 8000h and 8004h in their ranges. The banks,
  the function list, the pad bits and the CTRL fields were checked
  against Linux's pinctrl-rp1.

  Not done: Linux paces RP1 pin writes while PCIe ASPM is on (six writes
  to the root complex's Slot Control register before each one) so that
  pin changes arrive in order after the link wakes from L1. The fan's
  writes are few and far apart, so it goes without.

  Stopping (docs/architecture/stop-and-start.md): the fan is the
  kernel's (Power.BoardClocks and Power.Cooling set its speed, from no
  node), so the stop leaves it at full speed (the pin a plain output,
  low), the board cooled while nothing drives it, and calls meanwhile do
  nothing. RP1's peripherals whose pins it muxes (their "pinctrl-0") are
  its consumers and stop first. Started again, it runs the fan at the
  speed last asked for.
}
unit Drivers.Rp1Fan;

{$mode objfpc}
{$pointermath on}

interface

{ The driver of RP1's GPIO node (rp1-fan): its start maps the block. }
procedure RegisterRp1FanDriver;
{ With RP1's GPIO block started: the PWM too (Drivers.Rp1Pwm); True if
  the fan pin can be driven. }
function InitializeRp1Fan: Boolean;
function Rp1FanIsAvailable: Boolean;
{ Runs the fan at full speed or stops it. }
procedure SetRp1FanRunning(Running: Boolean);
{ Runs the fan at Percent of full speed (0 stops it); without the PWM,
  anything above 0 is full speed. Returns the speed it runs at. }
function SetRp1FanSpeed(Percent: LongWord): LongWord;
{ True if speeds between off and full can be had. }
function Rp1FanHasSpeeds: Boolean;

implementation

uses
  Runtime.Atomic,
  Kernel.Mutex,
  Memory.DeviceMapping,
  Io.PlatformDevices,
  Io.DeviceMatching,
  Io.DeviceTreeMatching,
  Io.DeviceNodes,
  Io.DeviceTreeDrivers,
  Drivers.Rp1Pwm,
  Debug.Output;

const
  FanPinInBank = 11;
  BankTwoInputOutput = $8000;
  BankTwoRegisteredInputOutput = $8000;
  BankTwoPads = $8004;
  ControlRegister = 4;
  FunctionSelectMask = $1F;
  { The output and output-enable overrides (0: the selected function
    drives the pin), cleared on every function change as Linux's
    pinctrl-rp1 does, so a value the firmware forced does not hold the
    pin. }
  OverridesMask = $F000;
  FunctionRegisteredInputOutput = 5;
  { Function 0 of GPIO 45: PWM1 channel 3. }
  FunctionPwm = 0;
  RegisteredOutput = $0;
  RegisteredOutputEnable = $4;
  AliasSet = $2000;
  AliasClear = $3000;
  PadOutputDisable = $80;
  PadInputEnable = $40;
  PadPullUp = $08;
  PadPullDown = $04;

var
  InputOutput: PByte = nil;
  InputOutputBytes: QWord = 0;
  RegisteredInputOutput: PByte = nil;
  RegisteredInputOutputBytes: QWord = 0;
  Pads: PByte = nil;
  PadsBytes: QWord = 0;
  Available: Boolean = False;
  { The speed last asked for (put back by a start after a stop). }
  LastPercent: LongWord = 0;
  { Held around the registers' use, the stop and the removal. }
  FanLock: TMutex;
  PinConfigured: Boolean = False;
  PinOnPwm: Boolean = False;

procedure WriteWord(Base: PByte; Offset: LongWord; Value: LongWord);
begin
  FullMemoryBarrier;
  PLongWord(Base + Offset)^ := Value;
end;

function ReadWord(Base: PByte; Offset: LongWord): LongWord;
begin
  Result := PLongWord(Base + Offset)^;
  FullMemoryBarrier;
end;

{ The pin as an output of the RIO block, its pad driving, no pulls. }
procedure ConfigurePin;
var
  Pad: LongWord;
  Control: LongWord;
  Mask: LongWord;
begin
  Mask := LongWord(1) shl FanPinInBank;
  Pad := ReadWord(Pads, BankTwoPads + FanPinInBank * 4);
  Pad := (Pad and not (PadOutputDisable or PadPullUp or PadPullDown)) or PadInputEnable;
  WriteWord(Pads, BankTwoPads + FanPinInBank * 4, Pad);
  WriteWord(RegisteredInputOutput, BankTwoRegisteredInputOutput + AliasSet + RegisteredOutputEnable, Mask);
  Control := ReadWord(InputOutput, BankTwoInputOutput + FanPinInBank * 8 + ControlRegister);
  Control := (Control and not (FunctionSelectMask or OverridesMask)) or FunctionRegisteredInputOutput;
  WriteWord(InputOutput, BankTwoInputOutput + FanPinInBank * 8 + ControlRegister, Control);
  PinConfigured := True;
end;

{ The pin given to the PWM (its pad driving, pulled down as the device
  tree's rp1_pwm1_gpio45 asks). }
procedure ConfigurePinForPwm;
var
  Pad: LongWord;
  Control: LongWord;
begin
  Pad := ReadWord(Pads, BankTwoPads + FanPinInBank * 4);
  Pad := (Pad and not (PadOutputDisable or PadPullUp)) or PadInputEnable or PadPullDown;
  WriteWord(Pads, BankTwoPads + FanPinInBank * 4, Pad);
  Control := ReadWord(InputOutput, BankTwoInputOutput + FanPinInBank * 8 + ControlRegister);
  Control := (Control and not (FunctionSelectMask or OverridesMask)) or FunctionPwm;
  WriteWord(InputOutput, BankTwoInputOutput + FanPinInBank * 8 + ControlRegister, Control);
  PinOnPwm := True;
  PinConfigured := False;
end;

function Rp1FanHasSpeeds: Boolean;
begin
  Result := Available and Rp1PwmIsAvailable;
end;

procedure DriveRunning(Running: Boolean); forward;

function DriveSpeed(Percent: LongWord): LongWord;
begin
  Result := 0;
  if not Available then
    Exit;
  if Percent > 100 then
    Percent := 100;
  if Rp1PwmIsAvailable then
  begin
    SetRp1PwmDuty(Percent);
    if not PinOnPwm then
      ConfigurePinForPwm;
    Exit(Percent);
  end;
  DriveRunning(Percent > 0);
  if Percent > 0 then
    Result := 100;
end;

{ The pin as a plain output, the fan on or off. }
procedure DriveRunningByPin(Running: Boolean);
var
  Mask: LongWord;
begin
  Mask := LongWord(1) shl FanPinInBank;
  { Low runs the fan (the line is inverted on the board). }
  if Running then
    WriteWord(RegisteredInputOutput, BankTwoRegisteredInputOutput + AliasClear + RegisteredOutput, Mask)
  else
    WriteWord(RegisteredInputOutput, BankTwoRegisteredInputOutput + AliasSet + RegisteredOutput, Mask);
  if not PinConfigured then
    ConfigurePin;
  PinOnPwm := False;
end;

procedure DriveRunning(Running: Boolean);
begin
  if not Available then
    Exit;
  if Rp1PwmIsAvailable then
  begin
    if Running then
      DriveSpeed(100)
    else
      DriveSpeed(0);
    Exit;
  end;
  DriveRunningByPin(Running);
end;

function SetRp1FanSpeed(Percent: LongWord): LongWord;
begin
  if Percent > 100 then
    Percent := 100;
  AcquireMutex(FanLock);
  LastPercent := Percent;
  Result := DriveSpeed(Percent);
  ReleaseMutex(FanLock);
end;

procedure SetRp1FanRunning(Running: Boolean);
begin
  AcquireMutex(FanLock);
  if Running then
    LastPercent := 100
  else
    LastPercent := 0;
  DriveRunning(Running);
  ReleaseMutex(FanLock);
end;

procedure UnmapBlocks;
begin
  if InputOutput <> nil then
    UnmapDeviceMemory(InputOutput, InputOutputBytes);
  if RegisteredInputOutput <> nil then
    UnmapDeviceMemory(RegisteredInputOutput, RegisteredInputOutputBytes);
  if Pads <> nil then
    UnmapDeviceMemory(Pads, PadsBytes);
  InputOutput := nil;
  RegisteredInputOutput := nil;
  Pads := nil;
end;

function ProbeGpio(Device: PPlatformDevice): Boolean;
begin
  Result := False;
  if Available then
    Exit;
  InputOutput := PByte(MapPlatformMemory(Device, 0, InputOutputBytes));
  RegisteredInputOutput := PByte(MapPlatformMemory(Device, 1, RegisteredInputOutputBytes));
  Pads := PByte(MapPlatformMemory(Device, 2, PadsBytes));
  if (InputOutput = nil) or (InputOutputBytes < BankTwoInputOutput + $1000) or (RegisteredInputOutput = nil) or
     (RegisteredInputOutputBytes < BankTwoRegisteredInputOutput + AliasClear + $10) or (Pads = nil) or
     (PadsBytes < BankTwoPads + $100) then
  begin
    UnmapBlocks;
    Exit;
  end;
  PinConfigured := False;
  PinOnPwm := False;
  Available := True;
  Result := True;
end;

const
  GpioIds: array[0..0] of PChar = ('raspberrypi,rp1-gpio');

var
  GpioMatches: array[0..1] of TDeviceMatch;
  GpioDescription: TDriverDescription;

function StartGpio(Node: PDeviceNode): TDeviceStartStatus;
begin
  AcquireMutex(FanLock);
  Result := StartWithPlatformProbe(Node, @ProbeGpio, 'its register ranges are missing or too short');
  { Started again: the speed last asked for (at boot the board's power
    sets it). }
  if (Result = DeviceStartOk) and (Node^.StopCount > 0) then
    DriveSpeed(LastPercent);
  ReleaseMutex(FanLock);
end;

{ The fan at full speed, by the pin, and left so. }
function StopGpio(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
begin
  AcquireMutex(FanLock);
  if Available then
    DriveRunningByPin(True);
  Available := False;
  ReleaseMutex(FanLock);
  Result := True;
end;

procedure RemoveGpio(Node: PDeviceNode);
begin
  NoteDeviceLetGo(Node);
  AcquireMutex(FanLock);
  UnmapBlocks;
  ReleaseMutex(FanLock);
end;

procedure RegisterRp1FanDriver;
begin
  FillCompatibleMatches(GpioMatches, GpioIds);
  RegisterDeviceTreeDriver(GpioDescription, 'rp1-fan', @GpioMatches[0], DeviceServicePlatform, @StartGpio);
  GpioDescription.StopDevice := @StopGpio;
  GpioDescription.RemoveDevice := @RemoveGpio;
  InitializeMutex(FanLock);
end;

function InitializeRp1Fan: Boolean;
begin
  Result := Available;
  if not Result then
    Exit;
  InitializeRp1Pwm;
  DebugBeginMessage;
  DebugWriteTag('fan');
  if Rp1PwmIsAvailable then
    DebugWriteLine('fan connector on RP1 GPIO 45 (PWM1 channel 3: speeds between off and full)')
  else
    DebugWriteLine('fan connector on RP1 GPIO 45 (switched on and off)');
  DebugEndMessage;
end;

function Rp1FanIsAvailable: Boolean;
begin
  Result := Available;
end;

end.
