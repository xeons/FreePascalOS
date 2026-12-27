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
  Where an Intel PCH GPIO pad's registers are (the community and pad
  group model of Intel's pin controllers since Sunrise Point; FreeBSD's
  and OpenBSD's drivers and Linux's pinctrl-intel describe the same).

  The controller is a few *communities*, each a memory range of its own
  (the ACPI device's _CRS lists them in order). A community holds pad
  *groups* of up to 32 pads (GPP_B, GPP_E, ...); per group it has a
  32-bit host software ownership register (HOSTSW_OWN: a pad's bit set
  means the GPIO driver owns it, clear means ACPI does and its GPI_IS
  never sets), interrupt status (GPI_IS, write 1 to clear) and enable
  (GPI_IE) registers, a pair of lock registers (PADCFGLOCK and
  PADCFGLOCKTX), and pad ownership registers of four bits a pad (PAD_OWN:
  0 is the host, else the security or management engine). Each pad has
  its configuration registers (PADCFG0, PADCFG1 and, from revision 0x92,
  PADCFG2 and a reserved one) at the community's PADBAR (register 0x0C)
  plus the pad's number in the community times 8 (16 from 0x92).

  ACPI numbers GPIOs (GpioInt's pin) by group: each numbered group
  starts at its own base, a multiple of 32, whatever its size; some
  groups (JTAG, SPI, HVCMOS) have no numbers. On Alder Lake-P the
  touchpad's line is GPIO 332: GPP_E (base 320) pad 12, pad 238 of the
  controller, in its third community.

  The tables are hardware facts as Linux's pinctrl-tigerlake and
  pinctrl-meteorlake list them (read for the data): Tiger Lake-LP's
  layout is Alder Lake-P's and Raptor Lake-P's too (ACPI INT34C5 and
  INTC1055); Meteor Lake-P's is its own (INTC105E, INTC1083).

  The Broxton class SoCs (Linux's pinctrl-broxton and
  pinctrl-geminilake) are older: each community is an ACPI device of
  its own, all with the same _HID, told apart by _UID (Linux's
  intel_pinctrl_probe_by_uid), with one memory range. Their groups are
  all 32 pads (the last one what is left), group N's registers the
  Nth, four PAD_OWN registers a group, and a pad's ACPI GPIO number is
  its pad number in the community (Linux's gpio_base = base):

    INT3452 Apollo Lake  _UID 1 north 78 pads, 2 northwest 77,
                         3 west 47, 4 southwest 43
    INT34D1 Broxton      _UID 1 north 83, 2 northwest 72, 3 west 42,
                         4 southwest 31, 5 south 20
    INT3453 Gemini Lake  _UID 1 northwest 80, 2 north 80, 3 audio 20,
                         4 SCC 35

  Apollo Lake and Broxton have PAD_OWN at 0x20, PADCFGLOCK at 0x60,
  HOSTSW_OWN at 0x80, GPI_IS at 0x100 and GPI_IE at 0x110; Gemini Lake
  has its PADCFGLOCK at 0x80 and HOSTSW_OWN at 0xB0.

  Plain Pascal, host tested (tools/IntelTouchpadTest).
}
unit Drivers.IntelGpioLayout;

{$mode objfpc}

interface

const
  { Not numbered for ACPI. }
  IntelGpioNoNumbers = -1;
  MaximumIntelCommunities = 6;
  MaximumIntelGroupPads = 32;

  { From a community's base. }
  IntelGpioRevision = $000;
  IntelGpioCapabilities = $004;
  IntelGpioPadBase = $00C;
  { The revision field of IntelGpioRevision (bits 16-31) from which pads
    have four configuration registers. }
  IntelGpioRevisionFourRegisters = $92;

type
  TIntelPadGroup = record
    Name: PChar;
    { The group's index in its community's per-group registers. }
    RegisterIndex: Byte;
    { The controller's pad number of its first pad. }
    FirstPad: Word;
    PadCount: Byte;
    { The ACPI GPIO number of its first pad, IntelGpioNoNumbers if none. }
    GpioBase: SmallInt;
  end;
  PIntelPadGroup = ^TIntelPadGroup;

  TIntelCommunity = record
    FirstPad: Word;
    LastPad: Word;
    { Its groups: these entries of the SoC's group table. }
    FirstGroup: Byte;
    GroupCount: Byte;
  end;
  PIntelCommunity = ^TIntelCommunity;

  { The per-group register blocks' offsets (the same in every community
    of the SoCs here). }
  TIntelCommunityRegisters = record
    PadOwnership: Word;
    PadLock: Word;
    HostOwnership: Word;
    InterruptStatus: Word;
    InterruptEnable: Word;
  end;

  TIntelGpioSoc = record
    Name: PChar;
    Registers: TIntelCommunityRegisters;
    CommunityCount: Integer;
    Communities: PIntelCommunity;
    GroupCount: Integer;
    Groups: PIntelPadGroup;
  end;
  PIntelGpioSoc = ^TIntelGpioSoc;

  { Everything about one pad's registers. Offsets are from its
    community's base (the pad's configuration: from PADBAR). }
  TIntelPadLocation = record
    GpioNumber: LongInt;
    Community: Integer;
    { Index in the SoC's group table. }
    Group: Integer;
    Pad: LongWord;
    PadInCommunity: LongWord;
    BitInGroup: LongWord;
    PadOwnershipOffset: LongWord;
    PadOwnershipShift: LongWord;
    HostOwnershipOffset: LongWord;
    LockOffset: LongWord;
    TransmitLockOffset: LongWord;
    InterruptStatusOffset: LongWord;
    InterruptEnableOffset: LongWord;
  end;

  { A community as the driver found it. }
  TIntelCommunityWindow = record
    Registers: PByte;
    PhysicalStart: QWord;
    Length: QWord;
    Revision: LongWord;
    { Its pads' configuration registers: from the base, apart. }
    PadBase: LongWord;
    Stride: LongWord;
  end;
  PIntelCommunityWindow = ^TIntelCommunityWindow;
  TIntelCommunityWindows = array[0..MaximumIntelCommunities - 1] of TIntelCommunityWindow;

{ The layout for an ACPI id (INTC1055, ...), nil if none here (or if
  the id's layouts are told apart by _UID). }
function FindIntelGpioSoc(HardwareId: PChar): PIntelGpioSoc;
{ The same with the device's _UID, which picks the community of the
  Broxton class SoCs (INT3452 _UID 1: Apollo Lake's north one). }
function FindIntelGpioSocOfUnique(HardwareId: PChar; UniqueId: QWord): PIntelGpioSoc;
function IntelGpioGroup(Soc: PIntelGpioSoc; Index: Integer): PIntelPadGroup;
function IntelGpioCommunity(Soc: PIntelGpioSoc; Index: Integer): PIntelCommunity;
{ One past the highest ACPI GPIO number. }
function IntelGpioNumberLimit(Soc: PIntelGpioSoc): LongWord;
{ Where ACPI GPIO GpioNumber is; False if no group numbers it. }
function LocateIntelGpio(Soc: PIntelGpioSoc; GpioNumber: LongWord; out Location: TIntelPadLocation): Boolean;
{ Where bit Bit of group Group is (GpioNumber -1 in a group without
  numbers); False if the group has no such pad. }
function LocateIntelPad(Soc: PIntelGpioSoc; Group: Integer; Bit: LongWord; out Location: TIntelPadLocation): Boolean;
{ Bytes between two pads' configurations, from the revision register. }
function IntelPadConfigStride(RevisionRegister: LongWord): LongWord;
{ The pad's PADCFG0 offset from its community's base. }
function IntelPadConfigOffset(constref Location: TIntelPadLocation; PadBase, Stride: LongWord): LongWord;

implementation

uses
  Runtime.Memory;

const
  TigerLakeLpGroups: array[0..14] of TIntelPadGroup = (
    (Name: 'GPP_B'; RegisterIndex: 0; FirstPad: 0; PadCount: 26; GpioBase: 0),
    (Name: 'GPP_T'; RegisterIndex: 1; FirstPad: 26; PadCount: 16; GpioBase: 32),
    (Name: 'GPP_A'; RegisterIndex: 2; FirstPad: 42; PadCount: 25; GpioBase: 64),
    (Name: 'GPP_S'; RegisterIndex: 0; FirstPad: 67; PadCount: 8; GpioBase: 96),
    (Name: 'GPP_H'; RegisterIndex: 1; FirstPad: 75; PadCount: 24; GpioBase: 128),
    (Name: 'GPP_D'; RegisterIndex: 2; FirstPad: 99; PadCount: 21; GpioBase: 160),
    (Name: 'GPP_U'; RegisterIndex: 3; FirstPad: 120; PadCount: 24; GpioBase: 192),
    (Name: 'vGPIO'; RegisterIndex: 4; FirstPad: 144; PadCount: 27; GpioBase: 224),
    (Name: 'GPP_C'; RegisterIndex: 0; FirstPad: 171; PadCount: 24; GpioBase: 256),
    (Name: 'GPP_F'; RegisterIndex: 1; FirstPad: 195; PadCount: 25; GpioBase: 288),
    (Name: 'HVCMOS'; RegisterIndex: 2; FirstPad: 220; PadCount: 6; GpioBase: IntelGpioNoNumbers),
    (Name: 'GPP_E'; RegisterIndex: 3; FirstPad: 226; PadCount: 25; GpioBase: 320),
    (Name: 'JTAG'; RegisterIndex: 4; FirstPad: 251; PadCount: 9; GpioBase: IntelGpioNoNumbers),
    (Name: 'GPP_R'; RegisterIndex: 0; FirstPad: 260; PadCount: 8; GpioBase: 352),
    (Name: 'SPI'; RegisterIndex: 1; FirstPad: 268; PadCount: 9; GpioBase: IntelGpioNoNumbers));

  TigerLakeLpCommunities: array[0..3] of TIntelCommunity = (
    (FirstPad: 0; LastPad: 66; FirstGroup: 0; GroupCount: 3),
    (FirstPad: 67; LastPad: 170; FirstGroup: 3; GroupCount: 5),
    (FirstPad: 171; LastPad: 259; FirstGroup: 8; GroupCount: 5),
    (FirstPad: 260; LastPad: 276; FirstGroup: 13; GroupCount: 2));

  MeteorLakePGroups: array[0..14] of TIntelPadGroup = (
    (Name: 'CPU'; RegisterIndex: 0; FirstPad: 0; PadCount: 5; GpioBase: 0),
    (Name: 'GPP_V'; RegisterIndex: 1; FirstPad: 5; PadCount: 24; GpioBase: 32),
    (Name: 'GPP_C'; RegisterIndex: 2; FirstPad: 29; PadCount: 24; GpioBase: 64),
    (Name: 'GPP_A'; RegisterIndex: 0; FirstPad: 53; PadCount: 25; GpioBase: 96),
    (Name: 'GPP_E'; RegisterIndex: 1; FirstPad: 78; PadCount: 25; GpioBase: 128),
    (Name: 'GPP_H'; RegisterIndex: 0; FirstPad: 103; PadCount: 26; GpioBase: 160),
    (Name: 'GPP_F'; RegisterIndex: 1; FirstPad: 129; PadCount: 26; GpioBase: 192),
    (Name: 'SPI0'; RegisterIndex: 2; FirstPad: 155; PadCount: 15; GpioBase: 224),
    (Name: 'vGPIO_3'; RegisterIndex: 3; FirstPad: 170; PadCount: 14; GpioBase: 256),
    (Name: 'GPP_S'; RegisterIndex: 0; FirstPad: 184; PadCount: 8; GpioBase: 288),
    (Name: 'JTAG'; RegisterIndex: 1; FirstPad: 192; PadCount: 12; GpioBase: 320),
    (Name: 'GPP_B'; RegisterIndex: 0; FirstPad: 204; PadCount: 25; GpioBase: 352),
    (Name: 'GPP_D'; RegisterIndex: 1; FirstPad: 229; PadCount: 25; GpioBase: 384),
    (Name: 'vGPIO_0'; RegisterIndex: 2; FirstPad: 254; PadCount: 32; GpioBase: 416),
    (Name: 'vGPIO_1'; RegisterIndex: 3; FirstPad: 286; PadCount: 3; GpioBase: 448));

  MeteorLakePCommunities: array[0..4] of TIntelCommunity = (
    (FirstPad: 0; LastPad: 52; FirstGroup: 0; GroupCount: 3),
    (FirstPad: 53; LastPad: 102; FirstGroup: 3; GroupCount: 2),
    (FirstPad: 103; LastPad: 183; FirstGroup: 5; GroupCount: 4),
    (FirstPad: 184; LastPad: 203; FirstGroup: 9; GroupCount: 2),
    (FirstPad: 204; LastPad: 288; FirstGroup: 11; GroupCount: 4));

  ApolloLakeNorthGroups: array[0..2] of TIntelPadGroup = (
    (Name: 'north 0-31'; RegisterIndex: 0; FirstPad: 0; PadCount: 32; GpioBase: 0),
    (Name: 'north 32-63'; RegisterIndex: 1; FirstPad: 32; PadCount: 32; GpioBase: 32),
    (Name: 'north 64-77'; RegisterIndex: 2; FirstPad: 64; PadCount: 14; GpioBase: 64));

  ApolloLakeNorthCommunity: array[0..0] of TIntelCommunity = (
    (FirstPad: 0; LastPad: 77; FirstGroup: 0; GroupCount: 3));

  ApolloLakeNorthwestGroups: array[0..2] of TIntelPadGroup = (
    (Name: 'northwest 0-31'; RegisterIndex: 0; FirstPad: 0; PadCount: 32; GpioBase: 0),
    (Name: 'northwest 32-63'; RegisterIndex: 1; FirstPad: 32; PadCount: 32; GpioBase: 32),
    (Name: 'northwest 64-76'; RegisterIndex: 2; FirstPad: 64; PadCount: 13; GpioBase: 64));

  ApolloLakeNorthwestCommunity: array[0..0] of TIntelCommunity = (
    (FirstPad: 0; LastPad: 76; FirstGroup: 0; GroupCount: 3));

  ApolloLakeWestGroups: array[0..1] of TIntelPadGroup = (
    (Name: 'west 0-31'; RegisterIndex: 0; FirstPad: 0; PadCount: 32; GpioBase: 0),
    (Name: 'west 32-46'; RegisterIndex: 1; FirstPad: 32; PadCount: 15; GpioBase: 32));

  ApolloLakeWestCommunity: array[0..0] of TIntelCommunity = (
    (FirstPad: 0; LastPad: 46; FirstGroup: 0; GroupCount: 2));

  ApolloLakeSouthwestGroups: array[0..1] of TIntelPadGroup = (
    (Name: 'southwest 0-31'; RegisterIndex: 0; FirstPad: 0; PadCount: 32; GpioBase: 0),
    (Name: 'southwest 32-42'; RegisterIndex: 1; FirstPad: 32; PadCount: 11; GpioBase: 32));

  ApolloLakeSouthwestCommunity: array[0..0] of TIntelCommunity = (
    (FirstPad: 0; LastPad: 42; FirstGroup: 0; GroupCount: 2));

  BroxtonNorthGroups: array[0..2] of TIntelPadGroup = (
    (Name: 'north 0-31'; RegisterIndex: 0; FirstPad: 0; PadCount: 32; GpioBase: 0),
    (Name: 'north 32-63'; RegisterIndex: 1; FirstPad: 32; PadCount: 32; GpioBase: 32),
    (Name: 'north 64-82'; RegisterIndex: 2; FirstPad: 64; PadCount: 19; GpioBase: 64));

  BroxtonNorthCommunity: array[0..0] of TIntelCommunity = (
    (FirstPad: 0; LastPad: 82; FirstGroup: 0; GroupCount: 3));

  BroxtonNorthwestGroups: array[0..2] of TIntelPadGroup = (
    (Name: 'northwest 0-31'; RegisterIndex: 0; FirstPad: 0; PadCount: 32; GpioBase: 0),
    (Name: 'northwest 32-63'; RegisterIndex: 1; FirstPad: 32; PadCount: 32; GpioBase: 32),
    (Name: 'northwest 64-71'; RegisterIndex: 2; FirstPad: 64; PadCount: 8; GpioBase: 64));

  BroxtonNorthwestCommunity: array[0..0] of TIntelCommunity = (
    (FirstPad: 0; LastPad: 71; FirstGroup: 0; GroupCount: 3));

  BroxtonWestGroups: array[0..1] of TIntelPadGroup = (
    (Name: 'west 0-31'; RegisterIndex: 0; FirstPad: 0; PadCount: 32; GpioBase: 0),
    (Name: 'west 32-41'; RegisterIndex: 1; FirstPad: 32; PadCount: 10; GpioBase: 32));

  BroxtonWestCommunity: array[0..0] of TIntelCommunity = (
    (FirstPad: 0; LastPad: 41; FirstGroup: 0; GroupCount: 2));

  BroxtonSouthwestGroups: array[0..0] of TIntelPadGroup = (
    (Name: 'southwest 0-30'; RegisterIndex: 0; FirstPad: 0; PadCount: 31; GpioBase: 0));

  BroxtonSouthwestCommunity: array[0..0] of TIntelCommunity = (
    (FirstPad: 0; LastPad: 30; FirstGroup: 0; GroupCount: 1));

  BroxtonSouthGroups: array[0..0] of TIntelPadGroup = (
    (Name: 'south 0-19'; RegisterIndex: 0; FirstPad: 0; PadCount: 20; GpioBase: 0));

  BroxtonSouthCommunity: array[0..0] of TIntelCommunity = (
    (FirstPad: 0; LastPad: 19; FirstGroup: 0; GroupCount: 1));

  GeminiLakeNorthwestGroups: array[0..2] of TIntelPadGroup = (
    (Name: 'northwest 0-31'; RegisterIndex: 0; FirstPad: 0; PadCount: 32; GpioBase: 0),
    (Name: 'northwest 32-63'; RegisterIndex: 1; FirstPad: 32; PadCount: 32; GpioBase: 32),
    (Name: 'northwest 64-79'; RegisterIndex: 2; FirstPad: 64; PadCount: 16; GpioBase: 64));

  GeminiLakeNorthwestCommunity: array[0..0] of TIntelCommunity = (
    (FirstPad: 0; LastPad: 79; FirstGroup: 0; GroupCount: 3));

  GeminiLakeNorthGroups: array[0..2] of TIntelPadGroup = (
    (Name: 'north 0-31'; RegisterIndex: 0; FirstPad: 0; PadCount: 32; GpioBase: 0),
    (Name: 'north 32-63'; RegisterIndex: 1; FirstPad: 32; PadCount: 32; GpioBase: 32),
    (Name: 'north 64-79'; RegisterIndex: 2; FirstPad: 64; PadCount: 16; GpioBase: 64));

  GeminiLakeNorthCommunity: array[0..0] of TIntelCommunity = (
    (FirstPad: 0; LastPad: 79; FirstGroup: 0; GroupCount: 3));

  GeminiLakeAudioGroups: array[0..0] of TIntelPadGroup = (
    (Name: 'audio 0-19'; RegisterIndex: 0; FirstPad: 0; PadCount: 20; GpioBase: 0));

  GeminiLakeAudioCommunity: array[0..0] of TIntelCommunity = (
    (FirstPad: 0; LastPad: 19; FirstGroup: 0; GroupCount: 1));

  GeminiLakeSccGroups: array[0..1] of TIntelPadGroup = (
    (Name: 'SCC 0-31'; RegisterIndex: 0; FirstPad: 0; PadCount: 32; GpioBase: 0),
    (Name: 'SCC 32-34'; RegisterIndex: 1; FirstPad: 32; PadCount: 3; GpioBase: 32));

  GeminiLakeSccCommunity: array[0..0] of TIntelCommunity = (
    (FirstPad: 0; LastPad: 34; FirstGroup: 0; GroupCount: 2));

  Socs: array[0..14] of TIntelGpioSoc = (
    (Name: 'Tiger Lake-LP / Alder Lake-P';
     Registers: (PadOwnership: $020; PadLock: $080; HostOwnership: $0B0; InterruptStatus: $100;
       InterruptEnable: $120);
     CommunityCount: Length(TigerLakeLpCommunities); Communities: @TigerLakeLpCommunities[0];
     GroupCount: Length(TigerLakeLpGroups); Groups: @TigerLakeLpGroups[0]),
    (Name: 'Meteor Lake-P';
     Registers: (PadOwnership: $0B0; PadLock: $110; HostOwnership: $140; InterruptStatus: $200;
       InterruptEnable: $210);
     CommunityCount: Length(MeteorLakePCommunities); Communities: @MeteorLakePCommunities[0];
     GroupCount: Length(MeteorLakePGroups); Groups: @MeteorLakePGroups[0]),
    (Name: 'Apollo Lake north community';
     Registers: (PadOwnership: $020; PadLock: $060; HostOwnership: $080; InterruptStatus: $100;
       InterruptEnable: $110);
     CommunityCount: 1; Communities: @ApolloLakeNorthCommunity[0];
     GroupCount: Length(ApolloLakeNorthGroups); Groups: @ApolloLakeNorthGroups[0]),
    (Name: 'Apollo Lake northwest community';
     Registers: (PadOwnership: $020; PadLock: $060; HostOwnership: $080; InterruptStatus: $100;
       InterruptEnable: $110);
     CommunityCount: 1; Communities: @ApolloLakeNorthwestCommunity[0];
     GroupCount: Length(ApolloLakeNorthwestGroups); Groups: @ApolloLakeNorthwestGroups[0]),
    (Name: 'Apollo Lake west community';
     Registers: (PadOwnership: $020; PadLock: $060; HostOwnership: $080; InterruptStatus: $100;
       InterruptEnable: $110);
     CommunityCount: 1; Communities: @ApolloLakeWestCommunity[0];
     GroupCount: Length(ApolloLakeWestGroups); Groups: @ApolloLakeWestGroups[0]),
    (Name: 'Apollo Lake southwest community';
     Registers: (PadOwnership: $020; PadLock: $060; HostOwnership: $080; InterruptStatus: $100;
       InterruptEnable: $110);
     CommunityCount: 1; Communities: @ApolloLakeSouthwestCommunity[0];
     GroupCount: Length(ApolloLakeSouthwestGroups); Groups: @ApolloLakeSouthwestGroups[0]),
    (Name: 'Broxton north community';
     Registers: (PadOwnership: $020; PadLock: $060; HostOwnership: $080; InterruptStatus: $100;
       InterruptEnable: $110);
     CommunityCount: 1; Communities: @BroxtonNorthCommunity[0];
     GroupCount: Length(BroxtonNorthGroups); Groups: @BroxtonNorthGroups[0]),
    (Name: 'Broxton northwest community';
     Registers: (PadOwnership: $020; PadLock: $060; HostOwnership: $080; InterruptStatus: $100;
       InterruptEnable: $110);
     CommunityCount: 1; Communities: @BroxtonNorthwestCommunity[0];
     GroupCount: Length(BroxtonNorthwestGroups); Groups: @BroxtonNorthwestGroups[0]),
    (Name: 'Broxton west community';
     Registers: (PadOwnership: $020; PadLock: $060; HostOwnership: $080; InterruptStatus: $100;
       InterruptEnable: $110);
     CommunityCount: 1; Communities: @BroxtonWestCommunity[0];
     GroupCount: Length(BroxtonWestGroups); Groups: @BroxtonWestGroups[0]),
    (Name: 'Broxton southwest community';
     Registers: (PadOwnership: $020; PadLock: $060; HostOwnership: $080; InterruptStatus: $100;
       InterruptEnable: $110);
     CommunityCount: 1; Communities: @BroxtonSouthwestCommunity[0];
     GroupCount: Length(BroxtonSouthwestGroups); Groups: @BroxtonSouthwestGroups[0]),
    (Name: 'Broxton south community';
     Registers: (PadOwnership: $020; PadLock: $060; HostOwnership: $080; InterruptStatus: $100;
       InterruptEnable: $110);
     CommunityCount: 1; Communities: @BroxtonSouthCommunity[0];
     GroupCount: Length(BroxtonSouthGroups); Groups: @BroxtonSouthGroups[0]),
    (Name: 'Gemini Lake northwest community';
     Registers: (PadOwnership: $020; PadLock: $080; HostOwnership: $0B0; InterruptStatus: $100;
       InterruptEnable: $110);
     CommunityCount: 1; Communities: @GeminiLakeNorthwestCommunity[0];
     GroupCount: Length(GeminiLakeNorthwestGroups); Groups: @GeminiLakeNorthwestGroups[0]),
    (Name: 'Gemini Lake north community';
     Registers: (PadOwnership: $020; PadLock: $080; HostOwnership: $0B0; InterruptStatus: $100;
       InterruptEnable: $110);
     CommunityCount: 1; Communities: @GeminiLakeNorthCommunity[0];
     GroupCount: Length(GeminiLakeNorthGroups); Groups: @GeminiLakeNorthGroups[0]),
    (Name: 'Gemini Lake audio community';
     Registers: (PadOwnership: $020; PadLock: $080; HostOwnership: $0B0; InterruptStatus: $100;
       InterruptEnable: $110);
     CommunityCount: 1; Communities: @GeminiLakeAudioCommunity[0];
     GroupCount: Length(GeminiLakeAudioGroups); Groups: @GeminiLakeAudioGroups[0]),
    (Name: 'Gemini Lake SCC community';
     Registers: (PadOwnership: $020; PadLock: $080; HostOwnership: $0B0; InterruptStatus: $100;
       InterruptEnable: $110);
     CommunityCount: 1; Communities: @GeminiLakeSccCommunity[0];
     GroupCount: Length(GeminiLakeSccGroups); Groups: @GeminiLakeSccGroups[0]));

type
  TSocId = record
    Id: PChar;
    { The _UID it needs, AnyUniqueId if none. }
    UniqueId: QWord;
    Soc: Integer;
  end;

const
  AnyUniqueId = 0;

  SocIds: array[0..16] of TSocId = (
    (Id: 'INT34C5'; UniqueId: 0; Soc: 0),
    (Id: 'INTC1055'; UniqueId: 0; Soc: 0),
    (Id: 'INTC105E'; UniqueId: 0; Soc: 1),
    (Id: 'INTC1083'; UniqueId: 0; Soc: 1),
    (Id: 'INT3452'; UniqueId: 1; Soc: 2),
    (Id: 'INT3452'; UniqueId: 2; Soc: 3),
    (Id: 'INT3452'; UniqueId: 3; Soc: 4),
    (Id: 'INT3452'; UniqueId: 4; Soc: 5),
    (Id: 'INT34D1'; UniqueId: 1; Soc: 6),
    (Id: 'INT34D1'; UniqueId: 2; Soc: 7),
    (Id: 'INT34D1'; UniqueId: 3; Soc: 8),
    (Id: 'INT34D1'; UniqueId: 4; Soc: 9),
    (Id: 'INT34D1'; UniqueId: 5; Soc: 10),
    (Id: 'INT3453'; UniqueId: 1; Soc: 11),
    (Id: 'INT3453'; UniqueId: 2; Soc: 12),
    (Id: 'INT3453'; UniqueId: 3; Soc: 13),
    (Id: 'INT3453'; UniqueId: 4; Soc: 14));

function UpperCase(Character: Char): Char;
begin
  if (Character >= 'a') and (Character <= 'z') then
    Result := Char(Ord(Character) - 32)
  else
    Result := Character;
end;

function IdIsEqual(First, Second: PChar): Boolean;
var
  Index: Integer;
begin
  Index := 0;
  while (First[Index] <> #0) and (Second[Index] <> #0) do
  begin
    if UpperCase(First[Index]) <> UpperCase(Second[Index]) then
      Exit(False);
    Inc(Index);
  end;
  Result := First[Index] = Second[Index];
end;

function FindIntelGpioSocOfUnique(HardwareId: PChar; UniqueId: QWord): PIntelGpioSoc;
var
  Index: Integer;
begin
  Result := nil;
  if HardwareId = nil then
    Exit;
  for Index := Low(SocIds) to High(SocIds) do
    if IdIsEqual(HardwareId, SocIds[Index].Id) and
       ((SocIds[Index].UniqueId = AnyUniqueId) or (SocIds[Index].UniqueId = UniqueId)) then
      Exit(@Socs[SocIds[Index].Soc]);
end;

function FindIntelGpioSoc(HardwareId: PChar): PIntelGpioSoc;
var
  Index: Integer;
begin
  Result := nil;
  if HardwareId = nil then
    Exit;
  for Index := Low(SocIds) to High(SocIds) do
    if IdIsEqual(HardwareId, SocIds[Index].Id) and (SocIds[Index].UniqueId = AnyUniqueId) then
      Exit(@Socs[SocIds[Index].Soc]);
end;

function IntelGpioGroup(Soc: PIntelGpioSoc; Index: Integer): PIntelPadGroup;
begin
  if (Soc = nil) or (Index < 0) or (Index >= Soc^.GroupCount) then
    Exit(nil);
  Result := @Soc^.Groups[Index];
end;

function IntelGpioCommunity(Soc: PIntelGpioSoc; Index: Integer): PIntelCommunity;
begin
  if (Soc = nil) or (Index < 0) or (Index >= Soc^.CommunityCount) then
    Exit(nil);
  Result := @Soc^.Communities[Index];
end;

function IntelGpioNumberLimit(Soc: PIntelGpioSoc): LongWord;
var
  Index: Integer;
  Group: PIntelPadGroup;
begin
  Result := 0;
  for Index := 0 to Soc^.GroupCount - 1 do
  begin
    Group := @Soc^.Groups[Index];
    if (Group^.GpioBase <> IntelGpioNoNumbers) and (LongWord(Group^.GpioBase) + Group^.PadCount > Result) then
      Result := LongWord(Group^.GpioBase) + Group^.PadCount;
  end;
end;

function CommunityOfGroup(Soc: PIntelGpioSoc; Group: Integer): Integer;
var
  Index: Integer;
begin
  for Index := 0 to Soc^.CommunityCount - 1 do
    if (Group >= Soc^.Communities[Index].FirstGroup) and
       (Group < Soc^.Communities[Index].FirstGroup + Soc^.Communities[Index].GroupCount) then
      Exit(Index);
  Result := -1;
end;

{ The group's first pad ownership register in its community: each group
  before it in the community takes one per eight pads. }
function PadOwnershipIndex(Soc: PIntelGpioSoc; Community, Group: Integer): LongWord;
var
  Index: Integer;
begin
  Result := 0;
  Index := Soc^.Communities[Community].FirstGroup;
  while Index < Group do
  begin
    Inc(Result, (LongWord(Soc^.Groups[Index].PadCount) + 7) div 8);
    Inc(Index);
  end;
end;

function LocateIntelPad(Soc: PIntelGpioSoc; Group: Integer; Bit: LongWord; out Location: TIntelPadLocation): Boolean;
var
  Entry: PIntelPadGroup;
  Community: Integer;
begin
  ZeroMemory(@Location, SizeOf(Location));
  Result := False;
  Entry := IntelGpioGroup(Soc, Group);
  if (Entry = nil) or (Bit >= Entry^.PadCount) then
    Exit;
  Community := CommunityOfGroup(Soc, Group);
  if Community < 0 then
    Exit;
  Location.Community := Community;
  Location.Group := Group;
  Location.BitInGroup := Bit;
  Location.Pad := Entry^.FirstPad + Bit;
  Location.PadInCommunity := Location.Pad - Soc^.Communities[Community].FirstPad;
  if Entry^.GpioBase = IntelGpioNoNumbers then
    Location.GpioNumber := -1
  else
    Location.GpioNumber := Entry^.GpioBase + LongInt(Bit);
  Location.PadOwnershipOffset := Soc^.Registers.PadOwnership +
    (PadOwnershipIndex(Soc, Community, Group) + Bit div 8) * 4;
  Location.PadOwnershipShift := (Bit mod 8) * 4;
  Location.HostOwnershipOffset := Soc^.Registers.HostOwnership + LongWord(Entry^.RegisterIndex) * 4;
  Location.LockOffset := Soc^.Registers.PadLock + LongWord(Entry^.RegisterIndex) * 8;
  Location.TransmitLockOffset := Location.LockOffset + 4;
  Location.InterruptStatusOffset := Soc^.Registers.InterruptStatus + LongWord(Entry^.RegisterIndex) * 4;
  Location.InterruptEnableOffset := Soc^.Registers.InterruptEnable + LongWord(Entry^.RegisterIndex) * 4;
  Result := True;
end;

function LocateIntelGpio(Soc: PIntelGpioSoc; GpioNumber: LongWord; out Location: TIntelPadLocation): Boolean;
var
  Index: Integer;
  Group: PIntelPadGroup;
begin
  ZeroMemory(@Location, SizeOf(Location));
  Result := False;
  if Soc = nil then
    Exit;
  for Index := 0 to Soc^.GroupCount - 1 do
  begin
    Group := @Soc^.Groups[Index];
    if (Group^.GpioBase <> IntelGpioNoNumbers) and (GpioNumber >= LongWord(Group^.GpioBase)) and
       (GpioNumber < LongWord(Group^.GpioBase) + Group^.PadCount) then
      Exit(LocateIntelPad(Soc, Index, GpioNumber - LongWord(Group^.GpioBase), Location));
  end;
end;

function IntelPadConfigStride(RevisionRegister: LongWord): LongWord;
begin
  if (RevisionRegister shr 16) >= IntelGpioRevisionFourRegisters then
    Result := 16
  else
    Result := 8;
end;

function IntelPadConfigOffset(constref Location: TIntelPadLocation; PadBase, Stride: LongWord): LongWord;
begin
  Result := PadBase + Location.PadInCommunity * Stride;
end;

end.
