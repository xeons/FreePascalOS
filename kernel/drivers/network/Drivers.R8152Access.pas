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
  Realtek RTL8152/8153/8156/8157 USB Ethernet (Linux 7.3.7's
  drivers/net/usb/r8152.c): struct r8152's state as the chip code needs
  it, and the register access (r8152_control_msg, get_registers and
  set_registers, generic_ocp_read and generic_ocp_write with their byte
  enables, the OCP word, byte and dword helpers, the PHY's OCP window,
  MDIO, SRAM, SRAM2 and the BMU and IP indirect registers).

  Pure: every request reaches the device through TR8152Host's routines
  (the vendor request 5, wValue the address, wIndex the MCU type with
  the byte enables), so the code runs against the device in
  Drivers.UsbR8152 and against a replay of Linux's requests in make
  usb-descriptor-test. Each routine is the Linux function its comment
  names, with the same requests in the same order.
}
unit Drivers.R8152Access;

{$mode objfpc}
{$pointermath on}

interface

uses
  Drivers.R8152Registers;

const
  { errno values r8152.c returns (negated). }
  ErrorNoDevice = -19;
  ErrorPermission = -1;
  ErrorNoMemory = -12;
  ErrorTimedOut = -110;
  ErrorTime = -62;
  ErrorInvalid = -22;
  ErrorNotSupported = -95;
  ErrorFault = -14;
  ErrorAddressNotAvailable = -99;
  ErrorNoEntry = -2;

  { REGISTER_ACCESS_MAX_RESETS. }
  RegisterAccessMaximumResets = 3;
  { The firmware version text (RTL_VER_SIZE). }
  FirmwareVersionBytes = RtlVerSize;

type
  PR8152 = ^TR8152;

  { The device's side, given by the driver (or the test's replay). }
  TR8152Host = record
    Context: Pointer;
    { usb_control_msg with request 5: RequestType C0h (read) or 40h
      (write); the bytes moved, or below 0 (ErrorNoDevice when the
      device is gone). }
    Control: function(Context: Pointer; RequestType: Byte; Value, Index, Size: Word; Data: PByte): LongInt;
    { msleep (Milliseconds) and usleep_range. }
    SleepMilliseconds: procedure(Context: Pointer; Milliseconds: LongWord);
    SleepRange: procedure(Context: Pointer; Minimum, Maximum: LongWord);
    { ktime_get in microseconds (the poll timeouts). }
    Microseconds: function(Context: Pointer): QWord;
    { usb_queue_reset_device; nil: none. }
    QueueReset: procedure(Context: Pointer);
    { usb_enable_lpm; nil: none. }
    EnableLpm: procedure(Context: Pointer);
    { device_set_wakeup_enable; nil: none. }
    SetWakeup: procedure(Context: Pointer; Enable: Boolean);
    { A dev_info/dev_err line; nil: none. }
    Log: procedure(Context: Pointer; Text: PChar; Number: LongInt);
    { The receive side's URBs (rtl_start_rx, rtl_stop_rx), the
      transmit queue (rtl_drop_queued_tx, usb_kill_urb of the transmit
      aggregates); nil: none. }
    StartRx: function(Context: Pointer): LongInt;
    StopRx: procedure(Context: Pointer);
    StopTx: procedure(Context: Pointer);
    { set_carrier's netif_carrier_on/off; the receive filter sent again
      (_rtl8152_set_rx_mode with the network class's addresses); the
      link work scheduled again (RTL8152_LINK_CHG). nil: none. }
    Carrier: procedure(Context: Pointer; IsOn: Boolean);
    ApplyRxMode: procedure(Context: Pointer);
    ScheduleLinkChange: procedure(Context: Pointer);
    { vendor_mac_passthru_addr_read's ACPI part: Path evaluated, a string
      (IsString) or buffer of exactly Length bytes, parsed
      (ParsePassthruAddress) into Address (6 bytes). nil: no ACPI. }
    ReadPassthruAddress: function(Context: Pointer; Path: PChar; IsString: Boolean; Length: LongWord;
      Address: PByte): Boolean;
    { eth_hw_addr_random into Address (6 bytes). }
    RandomAddress: procedure(Context: Pointer; Address: PByte);
  end;

  { struct ups_info. }
  TR8152UpsInfo = record
    RTune: Boolean;
    TenMegabitClockDivide: Boolean;
    Clock250MDivide: Boolean;
    Aldps: Boolean;
    LiteMode: Byte;
    SpeedDuplex: Byte;
    Eee: Boolean;
    EeeLite: Boolean;
    EeeClockDivide: Boolean;
    EeePllOff100: Boolean;
    EeePllOffGiga: Boolean;
    EeeCmodLv: Boolean;
    Green: Boolean;
    FlowControl: Boolean;
    CtapShortOff: Boolean;
  end;

  { The descriptor kinds (desc_info and desc_ops: RTL_VER_16 and 17
    have the second, 16-byte, ones). }
  TR8152DescriptorKind = (R8152DescriptorV1, R8152DescriptorV2);

  TR8152Ops = (R8152OpsNone, R8152Ops8152, R8152Ops8153, R8152Ops8153B, R8152Ops8153C, R8152Ops8156,
    R8152Ops8156B, R8152Ops8157);

  { rtl_fw's pre_fw and post_fw (rtl_fw_init). }
  TR8152FirmwareHook = (R8152HookNone, R8152Hook8153Pre1, R8152Hook8153Post1, R8152Hook8153Pre2,
    R8152Hook8153Post2, R8152Hook8153Post3, R8152Hook8153BPre1, R8152Hook8153BPost1, R8152Hook8153CPost1,
    R8152Hook8156APost1);

  { struct rtl_fw. }
  TR8152Firmware = record
    Name: PChar;
    Data: PByte;
    Size: LongWord;
    Version: array[0..FirmwareVersionBytes - 1] of Char;
    PreFirmware: TR8152FirmwareHook;
    PostFirmware: TR8152FirmwareHook;
    Retry: Boolean;
  end;

  { struct r8152, what the chip code reads and writes. }
  TR8152 = record
    Host: TR8152Host;
    { The flags' bits (Flag* bit numbers). }
    Flags: LongWord;
    Version: Byte;
    { udev->speed (UsbSpeed*Value). }
    UsbSpeed: Byte;
    { The configuration's bmAttributes has remote wakeup. }
    CanWakeup: Boolean;
    Ops: TR8152Ops;
    UpsInfo: TR8152UpsInfo;
    RxDescKind: TR8152DescriptorKind;
    RxDescAlign: Byte;
    RxDescSize: Byte;
    TxDescAlign: Byte;
    TxDescSize: Byte;
    Firmware: TR8152Firmware;
    EeeEnabled: Boolean;
    SavedWolOptions: LongWord;
    TxQueueLength: LongWord;
    Coalesce: LongWord;
    Advertising: LongWord;
    RxBufferSize: LongWord;
    RxCopyBreak: LongWord;
    RxPending: LongWord;
    FlowControlPauseOn: LongWord;
    FlowControlPauseOff: LongWord;
    Support2500Full: Boolean;
    Support5000Full: Boolean;
    Support10000Full: Boolean;
    LenovoMacPassthrough: Boolean;
    DellTbRxAggregationBug: Boolean;
    OcpBase: Word;
    { tp->speed, tp->duplex, tp->autoneg (the link settings asked). }
    Speed: LongWord;
    Duplex: Byte;
    Autoneg: Byte;
    EeeAdvertise: Word;
    EeeAdvertise2: Word;
    RegisterAccessResetCount: LongWord;
    { netdev: the MTU, the address, the carrier, receive features. }
    Mtu: LongWord;
    MaximumMtu: LongWord;
    Address: array[0..5] of Byte;
    CarrierOk: Boolean;
    RxChecksumOffload: Boolean;
    RxVlanOffload: Boolean;
    InterfaceUp: Boolean;
    { mii.supports_gmii. }
    SupportsGmii: Boolean;
  end;

function TestFlag(Chip: PR8152; Bit: LongWord): Boolean;
procedure SetFlag(Chip: PR8152; Bit: LongWord);
procedure ClearFlag(Chip: PR8152; Bit: LongWord);
function TestAndClearFlag(Chip: PR8152; Bit: LongWord): Boolean;
procedure RtlSetInaccessible(Chip: PR8152);
procedure RtlSetAccessible(Chip: PR8152);
procedure ChipLog(Chip: PR8152; Text: PChar; Number: LongInt);
procedure ChipSleepMilliseconds(Chip: PR8152; Milliseconds: LongWord);
procedure ChipSleepRange(Chip: PR8152; Minimum, Maximum: LongWord);
function ChipMicroseconds(Chip: PR8152): QWord;

{ r8152_control_msg, get_registers, set_registers. }
function R8152ControlMessage(Chip: PR8152; RequestType: Byte; Value, Index: Word; Data: PByte;
  Size: Word): LongInt;
function GetRegisters(Chip: PR8152; Value, Index, Size: Word; Data: PByte): LongInt;
function SetRegisters(Chip: PR8152; Value, Index, Size: Word; Data: PByte): LongInt;
{ generic_ocp_read, generic_ocp_write and their PLA/USB forms. }
function GenericOcpRead(Chip: PR8152; Index, Size: Word; Data: PByte; McuType: Word): LongInt;
function GenericOcpWrite(Chip: PR8152; Index, ByteEnable, Size: Word; Data: PByte; McuType: Word): LongInt;
function PlaOcpRead(Chip: PR8152; Index, Size: Word; Data: PByte): LongInt;
function PlaOcpWrite(Chip: PR8152; Index, ByteEnable, Size: Word; Data: PByte): LongInt;
function UsbOcpWrite(Chip: PR8152; Index, ByteEnable, Size: Word; Data: PByte): LongInt;
function OcpReadDword(Chip: PR8152; McuType, Index: Word): LongWord;
procedure OcpWriteDword(Chip: PR8152; McuType, Index: Word; Data: LongWord);
function OcpReadWord(Chip: PR8152; McuType, Index: Word): Word;
procedure OcpWriteWord(Chip: PR8152; McuType, Index: Word; Data: LongWord);
function OcpReadByte(Chip: PR8152; McuType, Index: Word): Byte;
procedure OcpWriteByte(Chip: PR8152; McuType, Index: Word; Data: LongWord);
{ ocp_reg_read and ocp_reg_write: the PHY's registers through the
  PLA_OCP_GPHY_BASE window. }
function OcpRegRead(Chip: PR8152; Address: Word): Word;
procedure OcpRegWrite(Chip: PR8152; Address, Data: Word);
procedure R8152MdioWrite(Chip: PR8152; RegisterAddress, Value: LongWord);
function R8152MdioRead(Chip: PR8152; RegisterAddress: LongWord): LongInt;
{ ocp_adv_read and ocp_adv_write, the BMU and IP registers. }
function OcpAdvRead(Chip: PR8152; Command, Address: Word; out Data: LongWord): LongInt;
function OcpAdvWrite(Chip: PR8152; Command, Address: Word; Data: LongWord): LongInt;
function RtlBmuRead(Chip: PR8152; Address: Word; out Data: LongWord): LongInt;
function RtlBmuWrite(Chip: PR8152; Address: Word; Data: LongWord): LongInt;
function RtlBmuW0W1(Chip: PR8152; Address: Word; Clear, SetBits: LongWord): LongInt;
function RtlBmuClearBits(Chip: PR8152; Address: Word; Clear: LongWord): LongInt;
function RtlIpRead(Chip: PR8152; Address: Word; out Data: LongWord): LongInt;
function RtlIpWrite(Chip: PR8152; Address: Word; Data: LongWord): LongInt;
function RtlIpW0W1(Chip: PR8152; Address: Word; Clear, SetBits: LongWord): LongInt;
function RtlIpClearBits(Chip: PR8152; Address: Word; Clear: LongWord): LongInt;
function RtlIpSetBits(Chip: PR8152; Address: Word; SetBits: LongWord): LongInt;
procedure SramWrite(Chip: PR8152; Address, Data: Word);
function SramRead(Chip: PR8152; Address: Word): Word;
{ read_mii_word and write_mii_word (phy_id R8152_PHY_ID). }
function ReadMiiWord(Chip: PR8152; PhyId, RegisterNumber: LongInt): LongInt;
procedure WriteMiiWord(Chip: PR8152; PhyId, RegisterNumber, Value: LongInt);
procedure OcpDwordW0W1(Chip: PR8152; McuType, Index: Word; Clear, SetBits: LongWord);
procedure OcpWordW0W1(Chip: PR8152; McuType, Index: Word; Clear, SetBits: Word);
procedure OcpByteW0W1(Chip: PR8152; McuType, Index: Word; Clear, SetBits: Byte);
procedure OcpDwordClearBits(Chip: PR8152; McuType, Index: Word; Clear: LongWord);
procedure OcpDwordSetBits(Chip: PR8152; McuType, Index: Word; SetBits: LongWord);
procedure OcpWordClearBits(Chip: PR8152; McuType, Index: Word; Clear: Word);
procedure OcpWordSetBits(Chip: PR8152; McuType, Index: Word; SetBits: Word);
function OcpWordTestAndClearBits(Chip: PR8152; McuType, Index: Word; Clear: Word): Word;
procedure OcpByteClearBits(Chip: PR8152; McuType, Index: Word; Clear: Byte);
procedure OcpByteSetBits(Chip: PR8152; McuType, Index: Word; SetBits: Byte);
procedure OcpRegW0W1(Chip: PR8152; Address, Clear, SetBits: Word);
procedure OcpRegClearBits(Chip: PR8152; Address, Clear: Word);
procedure OcpRegSetBits(Chip: PR8152; Address, SetBits: Word);
procedure SramWriteW0W1(Chip: PR8152; Address, Clear, SetBits: Word);
procedure SramClearBits(Chip: PR8152; Address, Clear: Word);
procedure SramSetBits(Chip: PR8152; Address, SetBits: Word);
procedure Sram2Write(Chip: PR8152; Address, Data: Word);
function Sram2Read(Chip: PR8152; Address: Word): Word;
procedure Sram2WriteW0W1(Chip: PR8152; Address, Clear, SetBits: Word);
procedure R8152MdioClearBit(Chip: PR8152; Address, Clear: Word);
procedure R8152MdioSetBit(Chip: PR8152; Address, SetBits: Word);
function R8152MdioTestAndClearBit(Chip: PR8152; Address, Clear: Word): LongInt;
{ rtl_reset_ocp_base. }
procedure RtlResetOcpBase(Chip: PR8152);

implementation

function TestFlag(Chip: PR8152; Bit: LongWord): Boolean;
begin
  Result := (Chip^.Flags and (LongWord(1) shl Bit)) <> 0;
end;

procedure SetFlag(Chip: PR8152; Bit: LongWord);
begin
  Chip^.Flags := Chip^.Flags or (LongWord(1) shl Bit);
end;

procedure ClearFlag(Chip: PR8152; Bit: LongWord);
begin
  Chip^.Flags := Chip^.Flags and not (LongWord(1) shl Bit);
end;

function TestAndClearFlag(Chip: PR8152; Bit: LongWord): Boolean;
begin
  Result := TestFlag(Chip, Bit);
  ClearFlag(Chip, Bit);
end;

procedure RtlSetInaccessible(Chip: PR8152);
begin
  SetFlag(Chip, FlagInaccessible);
end;

procedure RtlSetAccessible(Chip: PR8152);
begin
  ClearFlag(Chip, FlagInaccessible);
end;

procedure ChipLog(Chip: PR8152; Text: PChar; Number: LongInt);
begin
  if Assigned(Chip^.Host.Log) then
    Chip^.Host.Log(Chip^.Host.Context, Text, Number);
end;

procedure ChipSleepMilliseconds(Chip: PR8152; Milliseconds: LongWord);
begin
  Chip^.Host.SleepMilliseconds(Chip^.Host.Context, Milliseconds);
end;

procedure ChipSleepRange(Chip: PR8152; Minimum, Maximum: LongWord);
begin
  Chip^.Host.SleepRange(Chip^.Host.Context, Minimum, Maximum);
end;

function ChipMicroseconds(Chip: PR8152): QWord;
begin
  Result := Chip^.Host.Microseconds(Chip^.Host.Context);
end;

function R8152ControlMessage(Chip: PR8152; RequestType: Byte; Value, Index: Word; Data: PByte;
  Size: Word): LongInt;
begin
  if TestFlag(Chip, FlagInaccessible) then
    Exit(ErrorNoDevice);
  Result := Chip^.Host.Control(Chip^.Host.Context, RequestType, Value, Index, Size, Data);
  { No reset to report an error if the device got unplugged. }
  if Result = ErrorNoDevice then
    Exit;
  if Result >= 0 then
  begin
    Chip^.RegisterAccessResetCount := 0;
    Exit;
  end;
  ChipLog(Chip, 'Failed to access registers at ', Value);
  { Block all register access until the reset: much of the code does a
    read, modify and write without checking the read. }
  RtlSetInaccessible(Chip);
  { Before probe finished: the whole probe is retried. }
  if not TestFlag(Chip, FlagProbedWithNoErrors) then
  begin
    SetFlag(Chip, FlagProbeShouldRetry);
    Exit;
  end;
  { In pre-reset the post-reset is already coming. }
  if TestFlag(Chip, FlagInPreReset) then
    Exit;
  if Chip^.RegisterAccessResetCount < RegisterAccessMaximumResets then
  begin
    if Assigned(Chip^.Host.QueueReset) then
      Chip^.Host.QueueReset(Chip^.Host.Context);
    Inc(Chip^.RegisterAccessResetCount);
  end
  else if Chip^.RegisterAccessResetCount = RegisterAccessMaximumResets then
    ChipLog(Chip, 'Tried to reset times; giving up: ', RegisterAccessMaximumResets);
end;

function GetRegisters(Chip: PR8152; Value, Index, Size: Word; Data: PByte): LongInt;
var
  Position: LongWord;
begin
  Result := R8152ControlMessage(Chip, Rtl8152ReqtRead, Value, Index, Data, Size);
  if Result < 0 then
    for Position := 1 to Size do
      Data[Position - 1] := $FF;
end;

function SetRegisters(Chip: PR8152; Value, Index, Size: Word; Data: PByte): LongInt;
begin
  Result := R8152ControlMessage(Chip, Rtl8152ReqtWrite, Value, Index, Data, Size);
end;

{ rtl_set_unplug: the device's state is "not attached" when a request
  says it is gone. }
procedure RtlSetUnplug(Chip: PR8152);
begin
  RtlSetInaccessible(Chip);
end;

function GenericOcpRead(Chip: PR8152; Index, Size: Word; Data: PByte; McuType: Word): LongInt;
const
  Limit = 64;
begin
  Result := 0;
  if TestFlag(Chip, FlagInaccessible) then
    Exit(ErrorNoDevice);
  { Both size and index must be 4 bytes aligned. }
  if ((Size and 3) <> 0) or (Size = 0) or ((Index and 3) <> 0) or (Data = nil) then
    Exit(ErrorPermission);
  if LongWord(Index) + LongWord(Size) > $FFFF then
    Exit(ErrorPermission);
  while Size <> 0 do
  begin
    if Size > Limit then
    begin
      Result := GetRegisters(Chip, Index, McuType, Limit, Data);
      if Result < 0 then
        Break;
      Inc(Index, Limit);
      Inc(Data, Limit);
      Dec(Size, Limit);
    end
    else
    begin
      Result := GetRegisters(Chip, Index, McuType, Size, Data);
      if Result < 0 then
        Break;
      Size := 0;
    end;
  end;
  if Result = ErrorNoDevice then
    RtlSetUnplug(Chip);
end;

function GenericOcpWrite(Chip: PR8152; Index, ByteEnable, Size: Word; Data: PByte; McuType: Word): LongInt;
const
  Limit = 512;
var
  ByteEnableStart, ByteEnableEnd, Enables: Word;
begin
  if TestFlag(Chip, FlagInaccessible) then
    Exit(ErrorNoDevice);
  if ((Size and 3) <> 0) or (Size = 0) or ((Index and 3) <> 0) or (Data = nil) then
    Exit(ErrorPermission);
  if LongWord(Index) + LongWord(Size) > $FFFF then
    Exit(ErrorPermission);
  ByteEnableStart := ByteEnable and ByteEnStartMask;
  ByteEnableEnd := ByteEnable and ByteEnEndMask;
  Enables := ByteEnableStart or (ByteEnableStart shl 4);
  Result := 0;
  { The first dword split off if its byte enables are not all set. }
  if Enables <> ByteEnDword then
  begin
    Result := SetRegisters(Chip, Index, McuType or Enables, 4, Data);
    if Result < 0 then
    begin
      if Result = ErrorNoDevice then
        RtlSetUnplug(Chip);
      Exit;
    end;
    Inc(Index, 4);
    Inc(Data, 4);
    Dec(Size, 4);
  end;
  if Size <> 0 then
  begin
    Enables := ByteEnableEnd or (ByteEnableEnd shr 4);
    { And the last one. }
    if Enables <> ByteEnDword then
      Dec(Size, 4);
    while Size <> 0 do
    begin
      if Size > Limit then
      begin
        Result := SetRegisters(Chip, Index, McuType or ByteEnDword, Limit, Data);
        if Result < 0 then
        begin
          if Result = ErrorNoDevice then
            RtlSetUnplug(Chip);
          Exit;
        end;
        Inc(Index, Limit);
        Inc(Data, Limit);
        Dec(Size, Limit);
      end
      else
      begin
        Result := SetRegisters(Chip, Index, McuType or ByteEnDword, Size, Data);
        if Result < 0 then
        begin
          if Result = ErrorNoDevice then
            RtlSetUnplug(Chip);
          Exit;
        end;
        Inc(Index, Size);
        Inc(Data, Size);
        Size := 0;
      end;
    end;
    if Enables <> ByteEnDword then
      Result := SetRegisters(Chip, Index, McuType or Enables, 4, Data);
  end;
  if Result = ErrorNoDevice then
    RtlSetUnplug(Chip);
end;

function PlaOcpRead(Chip: PR8152; Index, Size: Word; Data: PByte): LongInt;
begin
  Result := GenericOcpRead(Chip, Index, Size, Data, McuTypePla);
end;

function PlaOcpWrite(Chip: PR8152; Index, ByteEnable, Size: Word; Data: PByte): LongInt;
begin
  Result := GenericOcpWrite(Chip, Index, ByteEnable, Size, Data, McuTypePla);
end;

function UsbOcpWrite(Chip: PR8152; Index, ByteEnable, Size: Word; Data: PByte): LongInt;
begin
  Result := GenericOcpWrite(Chip, Index, ByteEnable, Size, Data, McuTypeUsb);
end;

function LoadLe32(Data: PByte): LongWord;
begin
  Result := Data[0] or (LongWord(Data[1]) shl 8) or (LongWord(Data[2]) shl 16) or (LongWord(Data[3]) shl 24);
end;

procedure StoreLe32(Data: PByte; Value: LongWord);
begin
  Data[0] := Byte(Value);
  Data[1] := Byte(Value shr 8);
  Data[2] := Byte(Value shr 16);
  Data[3] := Byte(Value shr 24);
end;

function OcpReadDword(Chip: PR8152; McuType, Index: Word): LongWord;
var
  Data: array[0..3] of Byte;
begin
  GenericOcpRead(Chip, Index, 4, @Data[0], McuType);
  Result := LoadLe32(@Data[0]);
end;

procedure OcpWriteDword(Chip: PR8152; McuType, Index: Word; Data: LongWord);
var
  Bytes: array[0..3] of Byte;
begin
  StoreLe32(@Bytes[0], Data);
  GenericOcpWrite(Chip, Index, ByteEnDword, 4, @Bytes[0], McuType);
end;

function OcpReadWord(Chip: PR8152; McuType, Index: Word): Word;
var
  Bytes: array[0..3] of Byte;
  Enables: Word;
  Shift: Byte;
  Data: LongWord;
begin
  Enables := ByteEnWord;
  Shift := Index and 2;
  Index := Index and not Word(3);
  Enables := Enables shl Shift;
  GenericOcpRead(Chip, Index, 4, @Bytes[0], McuType or Enables);
  Data := LoadLe32(@Bytes[0]);
  Data := Data shr (Shift * 8);
  Result := Word(Data and $FFFF);
end;

procedure OcpWriteWord(Chip: PR8152; McuType, Index: Word; Data: LongWord);
var
  Bytes: array[0..3] of Byte;
  Enables: Word;
  Shift: Byte;
begin
  Enables := ByteEnWord;
  Shift := Index and 2;
  Data := Data and $FFFF;
  if (Index and 2) <> 0 then
  begin
    Enables := Enables shl Shift;
    Data := Data shl (Shift * 8);
    Index := Index and not Word(3);
  end;
  StoreLe32(@Bytes[0], Data);
  GenericOcpWrite(Chip, Index, Enables, 4, @Bytes[0], McuType);
end;

function OcpReadByte(Chip: PR8152; McuType, Index: Word): Byte;
var
  Bytes: array[0..3] of Byte;
  Shift: Byte;
  Data: LongWord;
begin
  Shift := Index and 3;
  Index := Index and not Word(3);
  GenericOcpRead(Chip, Index, 4, @Bytes[0], McuType);
  Data := LoadLe32(@Bytes[0]);
  Data := Data shr (Shift * 8);
  Result := Byte(Data and $FF);
end;

procedure OcpWriteByte(Chip: PR8152; McuType, Index: Word; Data: LongWord);
var
  Bytes: array[0..3] of Byte;
  Enables: Word;
  Shift: Byte;
begin
  Enables := ByteEnByte;
  Shift := Index and 3;
  Data := Data and $FF;
  if (Index and 3) <> 0 then
  begin
    Enables := Enables shl Shift;
    Data := Data shl (Shift * 8);
    Index := Index and not Word(3);
  end;
  StoreLe32(@Bytes[0], Data);
  GenericOcpWrite(Chip, Index, Enables, 4, @Bytes[0], McuType);
end;

function OcpRegRead(Chip: PR8152; Address: Word): Word;
var
  Base, OcpIndex: Word;
begin
  Base := Address and $F000;
  if Base <> Chip^.OcpBase then
  begin
    OcpWriteWord(Chip, McuTypePla, PlaOcpGphyBase, Base);
    Chip^.OcpBase := Base;
  end;
  OcpIndex := (Address and $0FFF) or $B000;
  Result := OcpReadWord(Chip, McuTypePla, OcpIndex);
end;

procedure OcpRegWrite(Chip: PR8152; Address, Data: Word);
var
  Base, OcpIndex: Word;
begin
  Base := Address and $F000;
  if Base <> Chip^.OcpBase then
  begin
    OcpWriteWord(Chip, McuTypePla, PlaOcpGphyBase, Base);
    Chip^.OcpBase := Base;
  end;
  OcpIndex := (Address and $0FFF) or $B000;
  OcpWriteWord(Chip, McuTypePla, OcpIndex, Data);
end;

procedure R8152MdioWrite(Chip: PR8152; RegisterAddress, Value: LongWord);
begin
  OcpRegWrite(Chip, Word(OcpBaseMii + RegisterAddress * 2), Word(Value));
end;

function R8152MdioRead(Chip: PR8152; RegisterAddress: LongWord): LongInt;
begin
  Result := OcpRegRead(Chip, Word(OcpBaseMii + RegisterAddress * 2));
end;

{ wait_cmd_ready: poll_timeout_us(ocp_read_word(USB, cmd), !BUSY, 2000,
  20000, false). }
function WaitCommandReady(Chip: PR8152; Command: Word): LongInt;
var
  Deadline: QWord;
  Expired: Boolean;
begin
  Deadline := ChipMicroseconds(Chip) + 20000;
  repeat
    Expired := ChipMicroseconds(Chip) > Deadline;
    if (OcpReadWord(Chip, McuTypeUsb, Command) and AdvCmdBusy) = 0 then
      Exit(0);
    if Expired then
      Exit(ErrorTimedOut);
    ChipSleepRange(Chip, (2000 shr 2) + 1, 2000);
  until False;
end;

function OcpAdvRead(Chip: PR8152; Command, Address: Word; out Data: LongWord): LongInt;
begin
  Data := 0;
  Result := WaitCommandReady(Chip, UsbAdvCmd);
  if Result < 0 then
    Exit;
  OcpWriteWord(Chip, McuTypeUsb, UsbAdvAddr, Address);
  Command := Command or AdvCmdBusy;
  OcpWriteWord(Chip, McuTypeUsb, UsbAdvCmd, Command);
  Result := WaitCommandReady(Chip, UsbAdvCmd);
  if Result < 0 then
    Exit;
  Data := OcpReadDword(Chip, McuTypeUsb, UsbAdvData);
end;

function OcpAdvWrite(Chip: PR8152; Command, Address: Word; Data: LongWord): LongInt;
begin
  Result := WaitCommandReady(Chip, UsbAdvCmd);
  if Result < 0 then
    Exit;
  Command := Command or AdvCmdWr;
  OcpWriteDword(Chip, McuTypeUsb, UsbAdvData, Data);
  OcpWriteWord(Chip, McuTypeUsb, UsbAdvAddr, Address);
  Command := Command or AdvCmdBusy;
  OcpWriteWord(Chip, McuTypeUsb, UsbAdvCmd, Command);
end;

function RtlBmuRead(Chip: PR8152; Address: Word; out Data: LongWord): LongInt;
begin
  Result := OcpAdvRead(Chip, AdvCmdBmu, Address, Data);
end;

function RtlBmuWrite(Chip: PR8152; Address: Word; Data: LongWord): LongInt;
begin
  Result := OcpAdvWrite(Chip, AdvCmdBmu, Address, Data);
end;

function RtlBmuW0W1(Chip: PR8152; Address: Word; Clear, SetBits: LongWord): LongInt;
var
  Bmu: LongWord;
begin
  Result := RtlBmuRead(Chip, Address, Bmu);
  if Result < 0 then
    Exit;
  Bmu := (Bmu and not Clear) or SetBits;
  Result := RtlBmuWrite(Chip, Address, Bmu);
end;

function RtlBmuClearBits(Chip: PR8152; Address: Word; Clear: LongWord): LongInt;
begin
  Result := RtlBmuW0W1(Chip, Address, Clear, 0);
end;

function RtlIpRead(Chip: PR8152; Address: Word; out Data: LongWord): LongInt;
begin
  Result := OcpAdvRead(Chip, AdvCmdIp, Address, Data);
end;

function RtlIpWrite(Chip: PR8152; Address: Word; Data: LongWord): LongInt;
begin
  Result := OcpAdvWrite(Chip, AdvCmdIp, Address, Data);
end;

function RtlIpW0W1(Chip: PR8152; Address: Word; Clear, SetBits: LongWord): LongInt;
var
  Ip: LongWord;
begin
  Result := RtlIpRead(Chip, Address, Ip);
  if Result < 0 then
    Exit;
  Ip := (Ip and not Clear) or SetBits;
  Result := RtlIpWrite(Chip, Address, Ip);
end;

function RtlIpClearBits(Chip: PR8152; Address: Word; Clear: LongWord): LongInt;
begin
  Result := RtlIpW0W1(Chip, Address, Clear, 0);
end;

function RtlIpSetBits(Chip: PR8152; Address: Word; SetBits: LongWord): LongInt;
begin
  Result := RtlIpW0W1(Chip, Address, 0, SetBits);
end;

procedure SramWrite(Chip: PR8152; Address, Data: Word);
begin
  OcpRegWrite(Chip, OcpSramAddr, Address);
  OcpRegWrite(Chip, OcpSramData, Data);
end;

function SramRead(Chip: PR8152; Address: Word): Word;
begin
  OcpRegWrite(Chip, OcpSramAddr, Address);
  Result := OcpRegRead(Chip, OcpSramData);
end;

function ReadMiiWord(Chip: PR8152; PhyId, RegisterNumber: LongInt): LongInt;
begin
  if TestFlag(Chip, FlagInaccessible) then
    Exit(ErrorNoDevice);
  if PhyId <> R8152PhyId then
    Exit(ErrorInvalid);
  Result := R8152MdioRead(Chip, RegisterNumber);
end;

procedure WriteMiiWord(Chip: PR8152; PhyId, RegisterNumber, Value: LongInt);
begin
  if TestFlag(Chip, FlagInaccessible) then
    Exit;
  if PhyId <> R8152PhyId then
    Exit;
  R8152MdioWrite(Chip, RegisterNumber, Value);
end;

procedure OcpDwordW0W1(Chip: PR8152; McuType, Index: Word; Clear, SetBits: LongWord);
var
  Data: LongWord;
begin
  Data := OcpReadDword(Chip, McuType, Index);
  Data := (Data and not Clear) or SetBits;
  OcpWriteDword(Chip, McuType, Index, Data);
end;

procedure OcpWordW0W1(Chip: PR8152; McuType, Index: Word; Clear, SetBits: Word);
var
  Data: Word;
begin
  Data := OcpReadWord(Chip, McuType, Index);
  Data := (Data and not Clear) or SetBits;
  OcpWriteWord(Chip, McuType, Index, Data);
end;

procedure OcpByteW0W1(Chip: PR8152; McuType, Index: Word; Clear, SetBits: Byte);
var
  Data: Byte;
begin
  Data := OcpReadByte(Chip, McuType, Index);
  Data := (Data and not Clear) or SetBits;
  OcpWriteByte(Chip, McuType, Index, Data);
end;

procedure OcpDwordClearBits(Chip: PR8152; McuType, Index: Word; Clear: LongWord);
begin
  OcpDwordW0W1(Chip, McuType, Index, Clear, 0);
end;

procedure OcpDwordSetBits(Chip: PR8152; McuType, Index: Word; SetBits: LongWord);
begin
  OcpDwordW0W1(Chip, McuType, Index, 0, SetBits);
end;

procedure OcpWordClearBits(Chip: PR8152; McuType, Index: Word; Clear: Word);
begin
  OcpWordW0W1(Chip, McuType, Index, Clear, 0);
end;

procedure OcpWordSetBits(Chip: PR8152; McuType, Index: Word; SetBits: Word);
begin
  OcpWordW0W1(Chip, McuType, Index, 0, SetBits);
end;

function OcpWordTestAndClearBits(Chip: PR8152; McuType, Index: Word; Clear: Word): Word;
var
  Data: Word;
begin
  Data := OcpReadWord(Chip, McuType, Index);
  if (Data and Clear) <> 0 then
    OcpWriteWord(Chip, McuType, Index, Data and not Clear);
  Result := Data and Clear;
end;

procedure OcpByteClearBits(Chip: PR8152; McuType, Index: Word; Clear: Byte);
begin
  OcpByteW0W1(Chip, McuType, Index, Clear, 0);
end;

procedure OcpByteSetBits(Chip: PR8152; McuType, Index: Word; SetBits: Byte);
begin
  OcpByteW0W1(Chip, McuType, Index, 0, SetBits);
end;

procedure OcpRegW0W1(Chip: PR8152; Address, Clear, SetBits: Word);
var
  Data: Word;
begin
  Data := OcpRegRead(Chip, Address);
  Data := (Data and not Clear) or SetBits;
  OcpRegWrite(Chip, Address, Data);
end;

procedure OcpRegClearBits(Chip: PR8152; Address, Clear: Word);
begin
  OcpRegW0W1(Chip, Address, Clear, 0);
end;

procedure OcpRegSetBits(Chip: PR8152; Address, SetBits: Word);
begin
  OcpRegW0W1(Chip, Address, 0, SetBits);
end;

procedure SramWriteW0W1(Chip: PR8152; Address, Clear, SetBits: Word);
var
  Data: Word;
begin
  Data := SramRead(Chip, Address);
  Data := (Data and not Clear) or SetBits;
  OcpRegWrite(Chip, OcpSramData, Data);
end;

procedure SramClearBits(Chip: PR8152; Address, Clear: Word);
begin
  SramWriteW0W1(Chip, Address, Clear, 0);
end;

procedure SramSetBits(Chip: PR8152; Address, SetBits: Word);
begin
  SramWriteW0W1(Chip, Address, 0, SetBits);
end;

procedure Sram2Write(Chip: PR8152; Address, Data: Word);
begin
  OcpRegWrite(Chip, OcpSram2Addr, Address);
  OcpRegWrite(Chip, OcpSram2Data, Data);
end;

function Sram2Read(Chip: PR8152; Address: Word): Word;
begin
  OcpRegWrite(Chip, OcpSram2Addr, Address);
  Result := OcpRegRead(Chip, OcpSram2Data);
end;

procedure Sram2WriteW0W1(Chip: PR8152; Address, Clear, SetBits: Word);
var
  Data: Word;
begin
  Data := Sram2Read(Chip, Address);
  Data := (Data and not Clear) or SetBits;
  OcpRegWrite(Chip, OcpSram2Data, Data);
end;

procedure R8152MdioClearBit(Chip: PR8152; Address, Clear: Word);
var
  Data: LongInt;
begin
  Data := R8152MdioRead(Chip, Address);
  R8152MdioWrite(Chip, Address, LongWord(Data and not LongInt(Clear)));
end;

procedure R8152MdioSetBit(Chip: PR8152; Address, SetBits: Word);
var
  Data: LongInt;
begin
  Data := R8152MdioRead(Chip, Address);
  R8152MdioWrite(Chip, Address, LongWord(Data or SetBits));
end;

function R8152MdioTestAndClearBit(Chip: PR8152; Address, Clear: Word): LongInt;
var
  Data: LongInt;
begin
  Data := R8152MdioRead(Chip, Address);
  if (Data and Clear) <> 0 then
    R8152MdioWrite(Chip, Address, LongWord(Data and not LongInt(Clear)));
  Result := Data and Clear;
end;

procedure RtlResetOcpBase(Chip: PR8152);
begin
  Chip^.OcpBase := $FFFF;
end;

end.
