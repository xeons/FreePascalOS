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
  r8152's probe, open, close, link work, suspend and resume, address
  and framing (Linux 7.3.7's drivers/net/usb/r8152.c): rtl_ops_init's
  per-version settings, rtl_fw_init, __rtl_get_hw_ver's version
  numbers, rtl8152_probe_once's settings in its order, the address
  (determine_ethernet_addr with vendor_mac_passthru_addr_read's
  checks, set_ethernet_addr), rtl8152_open and rtl8152_close's chip
  part, rtl_work_func_t and rtl_hw_phy_work_func_t, intr_callback's
  link decision, rtl8152_system_suspend, rtl8152_system_resume and
  rtl8152_reset_resume, rtl8152_pre_reset and post_reset, rx_bottom's
  walk of an aggregated transfer and r8152_tx_agg_fill's packing.

  Pure: the device is reached through TR8152Host, so the same routines
  run in the driver (Drivers.UsbR8152) and against the chip model of
  make usb-descriptor-test.

  What the network class does not have is left out and said here:
  receive VLAN offload is off (a tagged frame comes up with its tag,
  as a chip without the offload gives it) and the frames go out
  without checksum or segmentation offload (opts2 0, as an skb without
  CHECKSUM_PARTIAL or gso_size); the received checksum bits are given
  with the frame.
}
unit Drivers.R8152Setup;

{$mode objfpc}
{$pointermath on}

interface

uses
  Drivers.R8152Registers,
  Drivers.R8152Access,
  Drivers.UsbNetFraming;

const
  { r8152's id table (rtl8152_table): vendor and product. }
  R8152DeviceCount = 34;
  R8152Devices: array[0..R8152DeviceCount - 1] of array[0..1] of Word = (
    { Realtek }
    ($0BDA, $8050), ($0BDA, $8053), ($0BDA, $8152), ($0BDA, $8153), ($0BDA, $8155), ($0BDA, $8156),
    ($0BDA, $8157), ($0BDA, $815A),
    { Microsoft }
    ($045E, $07AB), ($045E, $07C6), ($045E, $0927), ($045E, $0C5E),
    ($04E8, $A101),
    { Lenovo }
    ($17EF, $304F), ($17EF, $3054), ($17EF, $3062), ($17EF, $3069), ($17EF, $3082), ($17EF, $3098),
    ($17EF, $7205), ($17EF, $720C), ($17EF, $7214), ($17EF, $721E), ($17EF, $A359), ($17EF, $A387),
    ($13B1, $0041),
    ($0955, $09FF),
    ($2357, $0601), ($2357, $0602),
    ($2001, $B301),
    ($413C, $B097),
    ($0B05, $1976),
    ($20F4, $E02B), ($20F4, $E02C));

  VendorIdRealtek = $0BDA;
  VendorIdLenovo = $17EF;

  { rtl_fw_init's names. }
  Firmware8153A2 = 'rtl_nic/rtl8153a-2.fw';
  Firmware8153A3 = 'rtl_nic/rtl8153a-3.fw';
  Firmware8153A4 = 'rtl_nic/rtl8153a-4.fw';
  Firmware8153B2 = 'rtl_nic/rtl8153b-2.fw';
  Firmware8153C1 = 'rtl_nic/rtl8153c-1.fw';
  Firmware8156A2 = 'rtl_nic/rtl8156a-2.fw';
  Firmware8156B2 = 'rtl_nic/rtl8156b-2.fw';
  Firmware8157_1 = 'rtl_nic/rtl8157-1.fw';
  Firmware8159_1 = 'rtl_nic/rtl8159-1.fw';

type
  { What rtl8152_probe_once reads of the USB device. }
  TR8152Identity = record
    VendorId: Word;
    ProductId: Word;
    ParentVendorId: Word;
    BcdDevice: Word;
    { usb_device's serial, '' for none. }
    Serial: array[0..31] of Char;
    { rtl_can_wakeup: the configuration's remote wakeup attribute. }
    RemoteWakeup: Boolean;
  end;

  { One frame of a received transfer: its bytes (without the FCS) and
    the descriptor's checksum verdict (CHECKSUM_UNNECESSARY). }
  TR8152Deliver = procedure(Context: Pointer; Frame: PByte; Length: LongWord; ChecksumOk: Boolean);

{ __rtl_get_hw_ver: the version of PLA_TCR0's upper half (the dword read
  at PLA_TCR0, shifted right 16, masked with VERSION_MASK); 0 unknown. }
function RtlVersionOfTcr0(Tcr0: LongWord): Byte;
{ The id table, as the cfgselector's and the driver's. }
function R8152DeviceListed(VendorId, ProductId: Word): Boolean;
{ rtl_ops_init and r8152_desc_init/r8157_desc_init: False for an
  unknown version (-ENODEV). }
function RtlOpsInitSettings(Chip: PR8152): Boolean;
procedure RtlFirmwareInit(Chip: PR8152);
function Rtl8152SupportsLenovoMacPassthru(const Identity: TR8152Identity): Boolean;
{ rtl8152_probe_once from rtl_ops_init to the hw_phy_work queued:
  the settings, the wake options and rtl_ops.init. The firmware
  request and the PHY work are the caller's (RtlHwPhyWork). }
function R8152ProbeSettings(Chip: PR8152; const Identity: TR8152Identity): Boolean;
procedure R8152ProbeInit(Chip: PR8152);
{ rtl_hw_phy_work_func_t after the firmware request. }
procedure RtlHwPhyWork(Chip: PR8152);
{ set_ethernet_addr (determine_ethernet_addr, __rtl8152_set_mac_address):
  the address into Chip^.Address and PLA_IDR. Negative: failed. }
function SetEthernetAddress(Chip: PR8152; InResume: Boolean): LongInt;
function Rtl8152SetMacAddress(Chip: PR8152; const Address: array of Byte): LongInt;
{ vendor_mac_passthru_addr_read's chip checks: the ACPI object to
  read (\MACA, a string of 16h bytes; \_SB.AMAC, a buffer of 17h), or
  False for none. }
function VendorMacPassthruObject(Chip: PR8152; out Path: PChar; out IsString: Boolean;
  out Length: LongWord): Boolean;
{ The object's "_AUXMAC_#AABBCCDDEEFF#": the address, False if not. }
function ParsePassthruAddress(Data: PByte; Length: LongWord; var Address: array of Byte): Boolean;
function IsValidEthernetAddress(const Address: array of Byte): Boolean;
{ rtl8152_open and rtl8152_close: rtl_ops.up, carrier off, WORK_ENABLE;
  WORK_ENABLE off, rtl_ops.down (or the queue dropped if gone). }
procedure Rtl8152Open(Chip: PR8152);
procedure Rtl8152Close(Chip: PR8152);
{ intr_callback's decision for a status report: True when the link
  work is to run (RTL8152_LINK_CHG set). }
function R8152InterruptNeedsWork(Chip: PR8152; Data: PByte; Length: LongWord): Boolean;
{ rtl_work_func_t's link part: set_carrier for RTL8152_LINK_CHG. The
  receive mode is the caller's (Rtl8152SetRxMode). }
procedure RtlLinkWork(Chip: PR8152);
{ rtl8152_system_suspend, and the resume paths: rtl8152_system_resume
  (after rtl_reset_ocp_base) and rtl8152_reset_resume (init, PHY work,
  address, then resume). }
procedure Rtl8152SystemSuspend(Chip: PR8152);
procedure Rtl8152SystemResume(Chip: PR8152);
procedure Rtl8152ResetResumeInit(Chip: PR8152);
procedure Rtl8152PreReset(Chip: PR8152);
procedure Rtl8152PostReset(Chip: PR8152);
{ rx_bottom's walk of one transfer: each frame to Deliver; the count. }
function R8152ParseReceive(Chip: PR8152; Data: PByte; Length: LongWord; Deliver: TR8152Deliver;
  Context: Pointer): LongWord;
{ r8152_tx_agg_fill: frames packed into Buffer (agg_buf_sz at most);
  the transfer's length and the frames taken. }
function R8152FillTransmit(Chip: PR8152; const Frames: array of TNcmFrame; Count: Integer; Buffer: PByte;
  Capacity: LongWord; out Taken: Integer): LongWord;

implementation

uses
  Drivers.R8152Hardware,
  Drivers.R8152Chips;

function RtlVersionOfTcr0(Tcr0: LongWord): Byte;
begin
  case (Tcr0 shr 16) and VersionMask of
    $4C00: Result := RtlVer01;
    $4C10: Result := RtlVer02;
    $5C00: Result := RtlVer03;
    $5C10: Result := RtlVer04;
    $5C20: Result := RtlVer05;
    $5C30: Result := RtlVer06;
    $4800: Result := RtlVer07;
    $6000: Result := RtlVer08;
    $6010: Result := RtlVer09;
    $7010: Result := RtlTest01;
    $7020: Result := RtlVer10;
    $7030: Result := RtlVer11;
    $7400: Result := RtlVer12;
    $7410: Result := RtlVer13;
    $6400: Result := RtlVer14;
    $7420: Result := RtlVer15;
    $1030: Result := RtlVer16;
    $2020: Result := RtlVer17;
  else
    Result := RtlVerUnknown;
  end;
end;

function R8152DeviceListed(VendorId, ProductId: Word): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to R8152DeviceCount - 1 do
    if (R8152Devices[Index][0] = VendorId) and (R8152Devices[Index][1] = ProductId) then
      Exit(True);
  Result := False;
end;

procedure DescriptorsV1(Chip: PR8152);
begin
  Chip^.RxDescKind := R8152DescriptorV1;
  Chip^.RxDescSize := RxDescBytes;
  Chip^.RxDescAlign := 8;
  Chip^.TxDescSize := TxDescBytes;
  Chip^.TxDescAlign := 4;
end;

procedure DescriptorsV2(Chip: PR8152);
begin
  Chip^.RxDescKind := R8152DescriptorV2;
  Chip^.RxDescSize := RxDescV2Bytes;
  Chip^.RxDescAlign := 16;
  Chip^.TxDescSize := TxDescV2Bytes;
  Chip^.TxDescAlign := 16;
end;

function RtlOpsInitSettings(Chip: PR8152): Boolean;
begin
  Result := True;
  case Chip^.Version of
    RtlVer01, RtlVer02, RtlVer07:
      begin
        Chip^.Ops := R8152Ops8152;
        Chip^.RxBufferSize := 16 * 1024;
        Chip^.EeeEnabled := True;
        Chip^.EeeAdvertise := MdioEee100tx;
        DescriptorsV1(Chip);
      end;
    RtlVer03, RtlVer04, RtlVer05, RtlVer06:
      begin
        Chip^.Ops := R8152Ops8153;
        if Chip^.UsbSpeed < UsbSpeedSuperValue then
          Chip^.RxBufferSize := 16 * 1024
        else
          Chip^.RxBufferSize := 32 * 1024;
        Chip^.EeeEnabled := True;
        Chip^.EeeAdvertise := MdioEee1000t or MdioEee100tx;
        DescriptorsV1(Chip);
      end;
    RtlVer08, RtlVer09:
      begin
        Chip^.Ops := R8152Ops8153B;
        Chip^.RxBufferSize := 32 * 1024;
        Chip^.EeeEnabled := True;
        Chip^.EeeAdvertise := MdioEee1000t or MdioEee100tx;
        DescriptorsV1(Chip);
      end;
    RtlVer10, RtlVer11:
      begin
        if Chip^.Version = RtlVer11 then
        begin
          Chip^.EeeEnabled := True;
          Chip^.EeeAdvertise := MdioEee1000t or MdioEee100tx;
          Chip^.EeeAdvertise2 := MdioEee2500T;
        end;
        Chip^.Ops := R8152Ops8156;
        Chip^.RxBufferSize := 48 * 1024;
        Chip^.Support2500Full := True;
        DescriptorsV1(Chip);
      end;
    RtlVer12, RtlVer13, RtlVer15:
      begin
        if Chip^.Version <> RtlVer15 then
          Chip^.Support2500Full := True;
        Chip^.EeeEnabled := True;
        Chip^.EeeAdvertise := MdioEee1000t or MdioEee100tx;
        Chip^.EeeAdvertise2 := MdioEee2500T;
        Chip^.Ops := R8152Ops8156B;
        Chip^.RxBufferSize := 48 * 1024;
        DescriptorsV1(Chip);
      end;
    RtlVer14:
      begin
        Chip^.Ops := R8152Ops8153C;
        Chip^.RxBufferSize := 32 * 1024;
        Chip^.EeeEnabled := True;
        Chip^.EeeAdvertise := MdioEee1000t or MdioEee100tx;
        DescriptorsV1(Chip);
      end;
    RtlVer16:
      begin
        Chip^.EeeEnabled := True;
        Chip^.EeeAdvertise := MdioEee1000t or MdioEee100tx;
        Chip^.EeeAdvertise2 := MdioEee2500T or MdioEee5gt;
        Chip^.Ops := R8152Ops8157;
        Chip^.RxBufferSize := 32 * 1024;
        Chip^.Support2500Full := True;
        Chip^.Support5000Full := True;
        DescriptorsV2(Chip);
      end;
    RtlVer17:
      begin
        Chip^.EeeEnabled := True;
        Chip^.EeeAdvertise := MdioEee100tx or MdioEee1000t or MdioEee10gt;
        Chip^.EeeAdvertise2 := MdioEee2500T or MdioEee5gt;
        Chip^.Ops := R8152Ops8157;
        Chip^.RxBufferSize := 48 * 1024;
        Chip^.Support2500Full := True;
        Chip^.Support5000Full := True;
        Chip^.Support10000Full := True;
        DescriptorsV2(Chip);
      end;
  else
    ChipLog(Chip, 'Unknown Device', Chip^.Version);
    Result := False;
  end;
end;

procedure SetFirmware(Chip: PR8152; Name: PChar; Pre, Post: TR8152FirmwareHook);
begin
  Chip^.Firmware.Name := Name;
  Chip^.Firmware.PreFirmware := Pre;
  Chip^.Firmware.PostFirmware := Post;
end;

procedure RtlFirmwareInit(Chip: PR8152);
begin
  case Chip^.Version of
    RtlVer04: SetFirmware(Chip, Firmware8153A2, R8152Hook8153Pre1, R8152Hook8153Post1);
    RtlVer05: SetFirmware(Chip, Firmware8153A3, R8152Hook8153Pre2, R8152Hook8153Post2);
    RtlVer06: SetFirmware(Chip, Firmware8153A4, R8152HookNone, R8152Hook8153Post3);
    RtlVer09: SetFirmware(Chip, Firmware8153B2, R8152Hook8153BPre1, R8152Hook8153BPost1);
    RtlVer11: SetFirmware(Chip, Firmware8156A2, R8152HookNone, R8152Hook8156APost1);
    RtlVer13, RtlVer15: SetFirmware(Chip, Firmware8156B2, R8152HookNone, R8152HookNone);
    RtlVer14: SetFirmware(Chip, Firmware8153C1, R8152Hook8153BPre1, R8152Hook8153CPost1);
    RtlVer16: SetFirmware(Chip, Firmware8157_1, R8152HookNone, R8152HookNone);
    RtlVer17: SetFirmware(Chip, Firmware8159_1, R8152HookNone, R8152HookNone);
  end;
end;

function Rtl8152SupportsLenovoMacPassthru(const Identity: TR8152Identity): Boolean;
begin
  Result := False;
  if Identity.VendorId = VendorIdLenovo then
    case Identity.ProductId of
      $721E, $3054, $3082, $A387, $3062, $720C, $A359: Result := True;
    end
  else if (Identity.VendorId = VendorIdRealtek) and (Identity.ParentVendorId = VendorIdLenovo) then
    Result := Identity.ProductId = $8153;
end;

function SerialIs(const Identity: TR8152Identity; Text: PChar): Boolean;
var
  Index: Integer;
begin
  Index := 0;
  while (Index < High(Identity.Serial)) and (Text[Index] <> #0) and (Identity.Serial[Index] = Text[Index]) do
    Inc(Index);
  Result := (Text[Index] = #0) and (Identity.Serial[Index] = #0);
end;

function R8152ProbeSettings(Chip: PR8152; const Identity: TR8152Identity): Boolean;
begin
  Chip^.SupportsGmii := not (Chip^.Version in [RtlVer01, RtlVer02, RtlVer07]);
  Result := RtlOpsInitSettings(Chip);
  if not Result then
    Exit;
  RtlFirmwareInit(Chip);
  { Receive checksums (not on RTL_VER_01); receive VLAN offload off
    (the unit's header). }
  Chip^.RxChecksumOffload := Chip^.Version <> RtlVer01;
  Chip^.RxVlanOffload := False;
  Chip^.LenovoMacPassthrough := Rtl8152SupportsLenovoMacPassthru(Identity);
  if (Identity.BcdDevice = $3011) and (SerialIs(Identity, '000001000000') or SerialIs(Identity, '000002000000')) then
  begin
    ChipLog(Chip, 'Dell TB16 Dock, disable RX aggregation', 0);
    Chip^.DellTbRxAggregationBug := True;
  end;
  { MTU range: 68 to 1500 or more. }
  case Chip^.Version of
    RtlVer03, RtlVer04, RtlVer05, RtlVer06, RtlVer08, RtlVer09, RtlVer14:
      Chip^.MaximumMtu := SizeToMtu(9 * 1024);
    RtlVer10, RtlVer11:
      Chip^.MaximumMtu := SizeToMtu(15 * 1024);
    RtlVer12, RtlVer13, RtlVer15, RtlVer16, RtlVer17:
      Chip^.MaximumMtu := SizeToMtu(16 * 1024);
  else
    Chip^.MaximumMtu := EthDataLen;
  end;
  if Chip^.Mtu = 0 then
    Chip^.Mtu := EthDataLen;
  Chip^.Autoneg := AutonegEnable;
  Chip^.Speed := Speed100;
  Chip^.Advertising := RtlAdvertised10Half or RtlAdvertised10Full or RtlAdvertised100Half or RtlAdvertised100Full;
  if Chip^.SupportsGmii then
  begin
    if Chip^.Support2500Full and (Chip^.UsbSpeed >= UsbSpeedSuperValue) then
    begin
      Chip^.Speed := Speed2500;
      Chip^.Advertising := Chip^.Advertising or RtlAdvertised2500Full;
    end
    else
      Chip^.Speed := Speed1000;
    if Chip^.Support5000Full and (Chip^.UsbSpeed >= UsbSpeedSuperValue) then
    begin
      Chip^.Speed := Speed5000;
      Chip^.Advertising := Chip^.Advertising or RtlAdvertised5000Full;
    end;
    if Chip^.Support10000Full and (Chip^.UsbSpeed >= UsbSpeedSuperValue) then
    begin
      Chip^.Speed := Speed10000;
      Chip^.Advertising := Chip^.Advertising or RtlAdvertised10000Full;
    end;
    Chip^.Advertising := Chip^.Advertising or RtlAdvertised1000Full;
  end;
  Chip^.Duplex := DuplexFull;
  Chip^.RxCopyBreak := Rtl8152RxfgHeadsz;
  Chip^.RxPending := 10 * Rtl8152MaxRx;
  Chip^.CanWakeup := Identity.RemoteWakeup;
end;

procedure R8152ProbeInit(Chip: PR8152);
begin
  if not Chip^.CanWakeup then
    RtlSetWol(Chip, 0)
  else
    Chip^.SavedWolOptions := RtlGetWol(Chip);
  RtlOpsInit(Chip);
end;

procedure RtlHwPhyWork(Chip: PR8152);
begin
  if TestFlag(Chip, FlagInaccessible) then
    Exit;
  RtlOpsHwPhyCfg(Chip);
  Rtl8152SetSpeed(Chip, Chip^.Autoneg, Chip^.Speed, Chip^.Duplex, Chip^.Advertising);
end;

function IsValidEthernetAddress(const Address: array of Byte): Boolean;
var
  Index: Integer;
  AnyBit: Boolean;
begin
  AnyBit := False;
  for Index := 0 to 5 do
    if Address[Index] <> 0 then
      AnyBit := True;
  { not zero, not multicast (which broadcast is) }
  Result := AnyBit and ((Address[0] and 1) = 0);
end;

function VendorMacPassthruObject(Chip: PR8152; out Path: PChar; out IsString: Boolean;
  out Length: LongWord): Boolean;
var
  Value: LongWord;
begin
  Result := False;
  Path := nil;
  IsString := False;
  Length := 0;
  if Chip^.LenovoMacPassthrough then
  begin
    Path := '\MACA';
    IsString := True;
    Length := $16;
    Exit(True);
  end;
  { the -AD variant of the RTL8153 }
  Value := OcpReadWord(Chip, McuTypeUsb, UsbMisc0);
  if (Value and AdMask) = $1000 then
  begin
    { its MAC address pass-through bit }
    Value := OcpReadByte(Chip, McuTypeUsb, Efuse);
    if (Value and PassThruMask) <> 1 then
      Exit;
  end
  else
  begin
    { the RTL8153-BND and RTL8153-BD }
    Value := OcpReadByte(Chip, McuTypeUsb, UsbMisc1);
    if ((Value and BndMask) = 0) and ((Value and BdMask) = 0) then
      Exit;
  end;
  Path := '\_SB.AMAC';
  Length := $17;
  Result := True;
end;

function HexDigit(Character: Byte; out Value: Byte): Boolean;
begin
  Result := True;
  case Chr(Character) of
    '0'..'9': Value := Character - Ord('0');
    'a'..'f': Value := Character - Ord('a') + 10;
    'A'..'F': Value := Character - Ord('A') + 10;
  else
    Result := False;
  end;
end;

function ParsePassthruAddress(Data: PByte; Length: LongWord; var Address: array of Byte): Boolean;
const
  Header: PChar = '_AUXMAC_#';
var
  Index: Integer;
  High, Low: Byte;
begin
  Result := False;
  for Index := 0 to 5 do
    Address[Index] := 0;
  if Length < $16 then
    Exit;
  for Index := 0 to 8 do
    if Data[Index] <> Ord(Header[Index]) then
      Exit;
  if Data[$15] <> Ord('#') then
    Exit;
  for Index := 0 to 5 do
  begin
    if not HexDigit(Data[9 + Index * 2], High) or not HexDigit(Data[10 + Index * 2], Low) then
      Exit;
    Address[Index] := (High shl 4) or Low;
  end;
  Result := IsValidEthernetAddress(Address);
end;

function Rtl8152SetMacAddress(Chip: PR8152; const Address: array of Byte): LongInt;
var
  Bytes: array[0..7] of Byte;
  Index: Integer;
begin
  if not IsValidEthernetAddress(Address) then
    Exit(ErrorAddressNotAvailable);
  for Index := 0 to 5 do
  begin
    Chip^.Address[Index] := Address[Index];
    Bytes[Index] := Address[Index];
  end;
  Bytes[6] := 0;
  Bytes[7] := 0;
  OcpWriteByte(Chip, McuTypePla, PlaCrwecr, CrwecrConfig);
  PlaOcpWrite(Chip, PlaIdr, ByteEnSixBytes, 8, @Bytes[0]);
  OcpWriteByte(Chip, McuTypePla, PlaCrwecr, CrwecrNoraml);
  Result := 0;
end;

{ determine_ethernet_addr: the platform's address (none here: no device
  tree local-mac-address for a USB device), the pass-through one, the
  chip's. }
function DetermineEthernetAddress(Chip: PR8152; var Address: array of Byte): LongInt;
var
  Bytes: array[0..7] of Byte;
  Index: Integer;
  Path: PChar;
  IsString: Boolean;
  Length: LongWord;
begin
  for Index := 0 to 7 do
    Bytes[Index] := 0;
  Result := ErrorNoDevice;
  if Chip^.Version = RtlVer01 then
    Result := PlaOcpRead(Chip, PlaIdr, 8, @Bytes[0])
  else
  begin
    if VendorMacPassthruObject(Chip, Path, IsString, Length) and Assigned(Chip^.Host.ReadPassthruAddress) and
       Chip^.Host.ReadPassthruAddress(Chip^.Host.Context, Path, IsString, Length, @Bytes[0]) then
    begin
      ChipLog(Chip, 'Using pass-thru MAC addr', 0);
      Result := 0;
    end
    else
      Result := ErrorNoDevice;
    if Result < 0 then
      Result := PlaOcpRead(Chip, PlaBackup, 8, @Bytes[0]);
  end;
  for Index := 0 to 5 do
    Address[Index] := Bytes[Index];
  if Result < 0 then
    ChipLog(Chip, 'Get ether addr fail', Result)
  else if not IsValidEthernetAddress(Address) then
  begin
    ChipLog(Chip, 'Invalid ether addr', 0);
    if Assigned(Chip^.Host.RandomAddress) then
      begin
      Chip^.Host.RandomAddress(Chip^.Host.Context, @Bytes[0]);
      for Index := 0 to 5 do
        Address[Index] := Bytes[Index];
    end;
    ChipLog(Chip, 'Random ether addr', 0);
    Result := 0;
  end;
end;

function SetEthernetAddress(Chip: PR8152; InResume: Boolean): LongInt;
var
  Address: array[0..5] of Byte;
  Index: Integer;
begin
  Result := DetermineEthernetAddress(Chip, Address);
  if Result < 0 then
    Exit;
  if Chip^.Version = RtlVer01 then
  begin
    for Index := 0 to 5 do
      Chip^.Address[Index] := Address[Index];
  end
  else
    Result := Rtl8152SetMacAddress(Chip, Address);
end;

procedure Rtl8152Open(Chip: PR8152);
begin
  RtlOpsUp(Chip);
  Chip^.CarrierOk := False;
  if Assigned(Chip^.Host.Carrier) then
    Chip^.Host.Carrier(Chip^.Host.Context, False);
  SetFlag(Chip, FlagWorkEnable);
  Chip^.InterfaceUp := True;
end;

procedure Rtl8152Close(Chip: PR8152);
begin
  ClearFlag(Chip, FlagWorkEnable);
  Chip^.InterfaceUp := False;
  if TestFlag(Chip, FlagInaccessible) then
  begin
    if Assigned(Chip^.Host.StopTx) then
      Chip^.Host.StopTx(Chip^.Host.Context);
    if Assigned(Chip^.Host.StopRx) then
      Chip^.Host.StopRx(Chip^.Host.Context);
  end
  else
    RtlOpsDown(Chip);
end;

function R8152InterruptNeedsWork(Chip: PR8152; Data: PByte; Length: LongWord): Boolean;
var
  Status: Word;
begin
  Result := False;
  if not TestFlag(Chip, FlagWorkEnable) or TestFlag(Chip, FlagInaccessible) or (Length < 2) then
    Exit;
  Status := Data[0] or (Word(Data[1]) shl 8);
  if (Status and IntrLink) <> 0 then
    Result := not Chip^.CarrierOk
  else
    Result := Chip^.CarrierOk;
end;

procedure RtlLinkWork(Chip: PR8152);
begin
  if TestFlag(Chip, FlagInaccessible) or not Chip^.InterfaceUp then
    Exit;
  if not TestFlag(Chip, FlagWorkEnable) then
    Exit;
  if TestAndClearFlag(Chip, FlagLinkChange) then
    SetCarrier(Chip);
end;

procedure Rtl8152SystemSuspend(Chip: PR8152);
begin
  if Chip^.InterfaceUp and TestFlag(Chip, FlagWorkEnable) then
  begin
    ClearFlag(Chip, FlagWorkEnable);
    RtlOpsDown(Chip);
  end;
end;

procedure Rtl8152SystemResume(Chip: PR8152);
begin
  RtlResetOcpBase(Chip);
  if Chip^.InterfaceUp then
  begin
    RtlOpsUp(Chip);
    Chip^.CarrierOk := False;
    if Assigned(Chip^.Host.Carrier) then
      Chip^.Host.Carrier(Chip^.Host.Context, False);
    SetFlag(Chip, FlagWorkEnable);
  end;
end;

procedure Rtl8152ResetResumeInit(Chip: PR8152);
begin
  ClearFlag(Chip, FlagSelectiveSuspend);
  RtlResetOcpBase(Chip);
  RtlOpsInit(Chip);
end;

procedure Rtl8152PreReset(Chip: PR8152);
begin
  if not TestFlag(Chip, FlagProbedWithNoErrors) or not Chip^.InterfaceUp then
    Exit;
  ClearFlag(Chip, FlagWorkEnable);
  if Chip^.CarrierOk then
  begin
    SetFlag(Chip, FlagInPreReset);
    RtlOpsDisable(Chip);
    ClearFlag(Chip, FlagInPreReset);
  end;
end;

procedure Rtl8152PostReset(Chip: PR8152);
begin
  if not TestFlag(Chip, FlagProbedWithNoErrors) then
    Exit;
  RtlSetAccessible(Chip);
  { the address again in case of a policy change }
  SetEthernetAddress(Chip, True);
  if not Chip^.InterfaceUp then
    Exit;
  SetFlag(Chip, FlagWorkEnable);
  if Chip^.CarrierOk then
  begin
    RtlOpsEnable(Chip);
    if Assigned(Chip^.Host.StartRx) then
      Chip^.Host.StartRx(Chip^.Host.Context);
    if Assigned(Chip^.Host.ApplyRxMode) then
      Chip^.Host.ApplyRxMode(Chip^.Host.Context);
  end;
end;

function ReadDword(Data: PByte): LongWord;
begin
  Result := Data[0] or (LongWord(Data[1]) shl 8) or (LongWord(Data[2]) shl 16) or (LongWord(Data[3]) shl 24);
end;

procedure WriteDword(Data: PByte; Value: LongWord);
begin
  Data[0] := Byte(Value);
  Data[1] := Byte(Value shr 8);
  Data[2] := Byte(Value shr 16);
  Data[3] := Byte(Value shr 24);
end;

function AlignOffset(Offset, Alignment: LongWord): LongWord;
begin
  Result := (Offset + Alignment - 1) and not (Alignment - 1);
end;

{ r8152_rx_csum and r8157_rx_csum: CHECKSUM_UNNECESSARY. }
function ReceiveChecksumOk(Chip: PR8152; Descriptor: PByte): Boolean;
var
  Opts2, Opts3: LongWord;
begin
  Result := False;
  if not Chip^.RxChecksumOffload then
    Exit;
  if Chip^.RxDescKind = R8152DescriptorV1 then
  begin
    Opts2 := ReadDword(Descriptor + 4);
    Opts3 := ReadDword(Descriptor + 8);
    if (Opts2 and RdIpv4Cs) <> 0 then
    begin
      if (Opts3 and Ipf) <> 0 then
        Result := False
      else if ((Opts2 and RdUdpCs) <> 0) and ((Opts3 and Udpf) = 0) then
        Result := True
      else if ((Opts2 and RdTcpCs) <> 0) and ((Opts3 and Tcpf) = 0) then
        Result := True;
    end
    else if (Opts2 and RdIpv6Cs) <> 0 then
    begin
      if ((Opts2 and RdUdpCs) <> 0) and ((Opts3 and Udpf) = 0) then
        Result := True
      else if ((Opts2 and RdTcpCs) <> 0) and ((Opts3 and Tcpf) = 0) then
        Result := True;
    end;
  end
  else
  begin
    Opts3 := ReadDword(Descriptor + 8);
    if (Opts3 and (RdIpv4Cs2 or Ipf2)) = (RdIpv4Cs2 or Ipf2) then
      Result := False
    else if (Opts3 and (RdIpv4Cs2 or RdIpv6Cs2)) <> 0 then
    begin
      if (Opts3 and (RdUdpCs2 or Udpf2)) = RdUdpCs2 then
        Result := True
      else if (Opts3 and (RdTcpCs2 or Tcpf2)) = RdTcpCs2 then
        Result := True;
    end;
  end;
end;

function ReceiveLength(Chip: PR8152; Descriptor: PByte): LongWord;
begin
  if Chip^.RxDescKind = R8152DescriptorV1 then
    Result := ReadDword(Descriptor) and RxLenMask
  else
    Result := RxV2GetLength(ReadDword(Descriptor));
end;

function R8152ParseReceive(Chip: PR8152; Data: PByte; Length: LongWord; Deliver: TR8152Deliver;
  Context: Pointer): LongWord;
var
  LengthUsed, Offset, PacketLength: LongWord;
begin
  Result := 0;
  if Length < EthZlen then
    Exit;
  Offset := 0;
  LengthUsed := Chip^.RxDescSize;
  while Length > LengthUsed do
  begin
    PacketLength := ReceiveLength(Chip, Data + Offset);
    if PacketLength < EthZlen then
      Break;
    Inc(LengthUsed, PacketLength);
    if Length < LengthUsed then
      Break;
    if Assigned(Deliver) then
      Deliver(Context, Data + Offset + Chip^.RxDescSize, PacketLength - EthFcsLen,
        ReceiveChecksumOk(Chip, Data + Offset));
    Inc(Result);
    { find_next_rx }
    Offset := AlignOffset(Offset + Chip^.RxDescSize + PacketLength, Chip^.RxDescAlign);
    LengthUsed := Offset + Chip^.RxDescSize;
  end;
end;

function R8152FillTransmit(Chip: PR8152; const Frames: array of TNcmFrame; Count: Integer; Buffer: PByte;
  Capacity: LongWord; out Taken: Integer): LongWord;
var
  Remain: LongInt;
  Offset, FrameLength, Index: LongWord;
  Descriptor: PByte;
begin
  Taken := 0;
  Offset := 0;
  if Capacity > AggBufferBytes then
    Capacity := AggBufferBytes;
  Remain := Capacity;
  while (Taken < Count) and (Remain >= LongInt(EthZlen + Chip^.TxDescSize)) do
  begin
    FrameLength := Frames[Taken].Length;
    if LongInt(FrameLength + Chip^.TxDescSize) > Remain then
      Break;
    Offset := AlignOffset(Offset, Chip^.TxDescAlign);
    Descriptor := Buffer + Offset;
    for Index := 0 to Chip^.TxDescSize - 1 do
      Descriptor[Index] := 0;
    { r8152_tx_csum (no offload): opts1 the length and both segment
      bits, opts2 0; r8157_tx_len: opts3 and the signature. }
    WriteDword(Descriptor, FrameLength or TxFs or TxLs);
    if Chip^.TxDescSize = TxDescV2Bytes then
    begin
      WriteDword(Descriptor + 8, TxV2SetLength(FrameLength));
      WriteDword(Descriptor + 12, TxSig);
    end;
    Inc(Offset, Chip^.TxDescSize);
    Move(Frames[Taken].Data^, Buffer[Offset], FrameLength);
    Inc(Offset, FrameLength);
    Inc(Taken);
    Remain := LongInt(Capacity) - LongInt(AlignOffset(Offset, Chip^.TxDescAlign));
    if Chip^.DellTbRxAggregationBug then
      Break;
  end;
  Result := Offset;
end;

end.
