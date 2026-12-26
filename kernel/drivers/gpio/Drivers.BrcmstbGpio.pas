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
  The BCM2712's "gio" GPIO controllers (Linux 7.3.7's
  drivers/gpio/gpio-brcmstb.c, "brcm,brcmstb-gpio"), for the lines the
  Pi 5's board wires to the Wi-Fi and Bluetooth chip: WL_ON (gio 28,
  the wl-on-reg regulator's) and BT_ON (gio 29, the Bluetooth node's
  shutdown-gpios).

  Banks of eight 32-bit registers (ODEN, DATA, IODIR, EC, EI, MASK,
  LEVEL, STAT), one bank per entry of brcm,gpio-bank-widths, 32 pins
  apart (gc->offset = bank * 32; brcmstb_gpio_of_xlate takes the tree's
  pin less the bank's offset). Lines are gpio-mmio's: the level in
  DATA, the direction in IODIR (1 input, 0 output), an output's level
  set before its direction. The bank interrupts (the EC/EI/LEVEL and
  MASK/STAT pair) are not connected here: the Pi 5's Wi-Fi and
  Bluetooth use none of them (no host-wake line in its tree).
}
unit Drivers.BrcmstbGpio;

{$mode objfpc}

interface

procedure RegisterBrcmstbGpioDriver;

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  Memory.DeviceMapping,
  Kernel.PriorityLevel,
  Kernel.SpinLock,
  DeviceTree.Blob,
  Firmware.AcpiConnections,
  Firmware.DeviceTree,
  Io.PlatformDevices,
  Io.DeviceMatching,
  Io.DeviceTreeMatching,
  Io.DeviceNodes,
  Io.DeviceTreeBus,
  Io.DeviceTreeDrivers,
  Io.GpioControllers,
  Debug.Output;

const
  RegisterData = $04;
  RegisterDirection = $08;
  BankBytes = 8 * 4;
  PinsPerBank = 32;
  MaximumBanks = 4;

type
  PBrcmstbGpio = ^TBrcmstbGpio;
  TBrcmstbGpio = record
    Registers: PByte;
    Length: QWord;
    BankCount: Integer;
    Widths: array[0..MaximumBanks - 1] of LongWord;
    Lock: TSpinLock;
    Controller: TGpioController;
    Node: PDeviceNode;
  end;

const
  GpioIds: array[0..0] of PChar = ('brcm,brcmstb-gpio');

var
  GpioMatches: array[0..1] of TDeviceMatch;
  GpioDescription: TDriverDescription;
  Controllers: array[0..3] of PBrcmstbGpio;

function GpioOf(Controller: PGpioController): PBrcmstbGpio;
begin
  Result := PBrcmstbGpio(Controller^.Context);
end;

function PinIsValid(Gpio: PBrcmstbGpio; Pin: LongWord): Boolean;
var
  Bank: LongWord;
begin
  Bank := Pin div PinsPerBank;
  Result := (Bank < LongWord(Gpio^.BankCount)) and ((Pin mod PinsPerBank) < Gpio^.Widths[Bank]);
end;

function ReadRegister(Gpio: PBrcmstbGpio; Bank: LongWord; Offset: LongWord): LongWord;
begin
  Result := PLongWord(Gpio^.Registers + Bank * BankBytes + Offset)^;
end;

procedure WriteRegister(Gpio: PBrcmstbGpio; Bank: LongWord; Offset: LongWord; Value: LongWord);
begin
  PLongWord(Gpio^.Registers + Bank * BankBytes + Offset)^ := Value;
end;

function ReadGpioPin(Controller: PGpioController; Pin: LongWord): Boolean;
var
  Gpio: PBrcmstbGpio;
begin
  Gpio := GpioOf(Controller);
  if not PinIsValid(Gpio, Pin) then
    Exit(False);
  Result := (ReadRegister(Gpio, Pin div PinsPerBank, RegisterData) and (LongWord(1) shl (Pin mod PinsPerBank))) <> 0;
end;

procedure WriteGpioPin(Controller: PGpioController; Pin: LongWord; High: Boolean);
var
  Gpio: PBrcmstbGpio;
  Bit: LongWord;
  Value: LongWord;
  Bank: LongWord;
  Level: TPriorityLevel;
begin
  Gpio := GpioOf(Controller);
  if not PinIsValid(Gpio, Pin) then
    Exit;
  Bank := Pin div PinsPerBank;
  Bit := LongWord(1) shl (Pin mod PinsPerBank);
  Level := AcquireSpinLock(Gpio^.Lock);
  Value := ReadRegister(Gpio, Bank, RegisterData);
  if High then
    Value := Value or Bit
  else
    Value := Value and not Bit;
  WriteRegister(Gpio, Bank, RegisterData, Value);
  ReleaseSpinLock(Gpio^.Lock, Level);
end;

function SetGpioDirection(Controller: PGpioController; Pin: LongWord; Output, High: Boolean): Boolean;
var
  Gpio: PBrcmstbGpio;
  Bit: LongWord;
  Value: LongWord;
  Bank: LongWord;
  Level: TPriorityLevel;
begin
  Gpio := GpioOf(Controller);
  if not PinIsValid(Gpio, Pin) then
    Exit(False);
  Bank := Pin div PinsPerBank;
  Bit := LongWord(1) shl (Pin mod PinsPerBank);
  { bgpio_dir_out: the level first, then the direction. }
  if Output then
    WriteGpioPin(Controller, Pin, High);
  Level := AcquireSpinLock(Gpio^.Lock);
  Value := ReadRegister(Gpio, Bank, RegisterDirection);
  if Output then
    Value := Value and not Bit
  else
    Value := Value or Bit;
  WriteRegister(Gpio, Bank, RegisterDirection, Value);
  ReleaseSpinLock(Gpio^.Lock, Level);
  Result := True;
end;

function ConnectGpioPin(Controller: PGpioController; Pin: LongWord; constref Connection: TAcpiGpioConnection;
  Handler: TGpioInterruptHandler; Context: Pointer): Boolean;
begin
  Result := False;
end;

procedure DisconnectGpioPin(Controller: PGpioController; Pin: LongWord);
begin
end;

procedure MaskGpioPin(Controller: PGpioController; Pin: LongWord; Masked: Boolean);
begin
end;

function StartGpioDevice(Node: PDeviceNode): TDeviceStartStatus;
var
  Device: PPlatformDevice;
  Gpio: PBrcmstbGpio;
  Tree: PDeviceTree;
  Prop: TDeviceTreeProperty;
  Index: Integer;
  Slot: Integer;
begin
  Device := PlatformDeviceOfNode(Node);
  Slot := -1;
  for Index := 0 to High(Controllers) do
    if Controllers[Index] = nil then
    begin
      Slot := Index;
      Break;
    end;
  if Slot < 0 then
  begin
    SetNodeReason(Node, 'too many GPIO controllers');
    Exit(DeviceStartDeclined);
  end;
  Gpio := PBrcmstbGpio(AllocateZeroedKernelMemory(SizeOf(TBrcmstbGpio)));
  if Gpio = nil then
    Exit(DeviceStartFailed);
  Gpio^.Registers := PByte(MapPlatformMemory(Device, 0, Gpio^.Length));
  if Gpio^.Registers = nil then
  begin
    FreeKernelMemory(Gpio);
    SetNodeReason(Node, 'its registers are missing');
    Exit(DeviceStartFailed);
  end;
  { brcmstb_gpio_sanity_check_banks: the banks the widths name, as many
    as the registers hold. }
  Tree := SystemDeviceTree;
  Gpio^.BankCount := 0;
  if FindProperty(Tree^, Device^.DeviceTreeNode, 'brcm,gpio-bank-widths', Prop) then
    for Index := 0 to Integer(PropertyCellCount(Prop)) - 1 do
      if Gpio^.BankCount < MaximumBanks then
      begin
        Gpio^.Widths[Gpio^.BankCount] := PropertyCell(Prop, Index);
        if Gpio^.Widths[Gpio^.BankCount] > PinsPerBank then
          Gpio^.Widths[Gpio^.BankCount] := PinsPerBank;
        Inc(Gpio^.BankCount);
      end;
  if QWord(Gpio^.BankCount) * BankBytes > Gpio^.Length then
    Gpio^.BankCount := Gpio^.Length div BankBytes;
  if Gpio^.BankCount = 0 then
  begin
    UnmapDeviceMemory(Gpio^.Registers, Gpio^.Length);
    FreeKernelMemory(Gpio);
    SetNodeReason(Node, 'no banks (brcm,gpio-bank-widths)');
    Exit(DeviceStartFailed);
  end;
  InitializeSpinLock(Gpio^.Lock);
  Gpio^.Node := Node;
  Gpio^.Controller.Name := 'brcmstb-gpio';
  Gpio^.Controller.Device := Device;
  Gpio^.Controller.PinCount := LongWord(Gpio^.BankCount) * PinsPerBank;
  Gpio^.Controller.Connect := @ConnectGpioPin;
  Gpio^.Controller.Disconnect := @DisconnectGpioPin;
  Gpio^.Controller.SetMasked := @MaskGpioPin;
  Gpio^.Controller.ReadPin := @ReadGpioPin;
  Gpio^.Controller.WritePin := @WriteGpioPin;
  Gpio^.Controller.SetDirection := @SetGpioDirection;
  Gpio^.Controller.Context := Gpio;
  RegisterGpioController(@Gpio^.Controller);
  Controllers[Slot] := Gpio;
  NoteDeviceTaken(Node);
  DebugBeginMessage;
  DebugWriteTag('gpio');
  DebugWrite(@Device^.Path[0]);
  DebugWrite(': brcmstb-gpio, ');
  DebugWriteDecimal(Gpio^.BankCount);
  DebugWriteLine(' banks');
  DebugEndMessage;
  Result := DeviceStartOk;
end;

function SlotOfNode(Node: PDeviceNode): Integer;
var
  Index: Integer;
begin
  for Index := 0 to High(Controllers) do
    if (Controllers[Index] <> nil) and (Controllers[Index]^.Node = Node) then
      Exit(Index);
  Result := -1;
end;

function StopGpioDevice(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Slot: Integer;
begin
  Slot := SlotOfNode(Node);
  Result := (Slot < 0) or UnregisterGpioController(@Controllers[Slot]^.Controller);
end;

procedure RemoveGpioDevice(Node: PDeviceNode);
var
  Slot: Integer;
begin
  Slot := SlotOfNode(Node);
  NoteDeviceLetGo(Node);
  if Slot < 0 then
    Exit;
  UnmapDeviceMemory(Controllers[Slot]^.Registers, Controllers[Slot]^.Length);
  FreeKernelMemory(Controllers[Slot]);
  Controllers[Slot] := nil;
end;

procedure RegisterBrcmstbGpioDriver;
begin
  FillCompatibleMatches(GpioMatches, GpioIds);
  RegisterDeviceTreeDriver(GpioDescription, 'brcmstb-gpio', @GpioMatches[0], DeviceServicePlatform,
    @StartGpioDevice);
  GpioDescription.StopDevice := @StopGpioDevice;
  GpioDescription.RemoveDevice := @RemoveGpioDevice;
end;

end.
