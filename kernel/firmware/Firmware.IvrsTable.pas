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
  The ACPI IVRS table (AMD I/O Virtualization Reporting Structure,
  AMD IOMMU specification 48882, chapter 5) read into plain records:
  the IOMMUs (IVHD blocks), the device ids each one covers with their
  device table settings, the aliases (devices whose requests carry
  another id), the special devices (I/O APICs and HPETs, by handle),
  the ACPI-named devices (HID and UID), and the memory definitions
  (IVMD blocks: ranges a device must keep reaching one to one).

  A firmware lists each IOMMU several times, once per block type it
  speaks (10h, 11h, 40h). As Linux does (get_highest_supported_ivhd_type),
  the blocks of one type are taken: the last type, up to 40h, given for
  the first block's IOMMU; the others are passed over.

  The device entries follow Linux's reading (init_iommu_from_acpi):
  4-byte entries below 40h, 8-byte ones from 40h to 7Fh, the
  variable-length ACPI device entry F0h; a range starts with 03h, 43h
  (an alias range) or 47h (extended) and ends with 04h; "all devices"
  (01h) covers 0 to FFFFh. The last device id (what the device table
  must cover) is the largest one named by a select, range end, alias
  or extended select entry, or FFFFh with an "all" entry
  (find_last_devid_from_ivhd).

  Plain Pascal: the host test tools/IommuTableTest reads the Framework
  16's real table with it.
}
unit Firmware.IvrsTable;

{$mode objfpc}
{$pointermath on}

interface

const
  MaximumIvrsUnits = 8;
  MaximumIvrsRanges = 256;
  MaximumIvrsSpecialDevices = 32;
  MaximumIvrsAcpiDevices = 32;
  MaximumIvrsMemoryDefinitions = 32;
  IvrsAcpiIdLength = 8;
  IvrsAcpiUidLength = 32;

  { IVinfo (the table's offset 36). }
  IvrsInfoExtendedFeatures = LongWord(1) shl 0;
  { The platform protected DMA before the operating system ran (AMD's
    "DMA remap support" bit: the equivalent of the DMAR's opt-in). }
  IvrsInfoDmaProtection = LongWord(1) shl 1;

  { IVHD flags. }
  IvhdFlagHyperTransportTunnel = $01;
  IvhdFlagPassPostedWrites = $02;
  IvhdFlagResponsePassPostedWrites = $04;
  IvhdFlagIsochronous = $08;
  IvhdFlagIotlb = $10;
  IvhdFlagCoherent = $20;
  IvhdFlagPrefetch = $40;
  IvhdFlagPageRequests = $80;

  { A device entry's data setting byte. }
  IvrsSettingInitPass = $01;
  IvrsSettingExternalInterruptPass = $02;
  IvrsSettingNmiPass = $04;
  IvrsSettingSystemManagementMask = $30;
  IvrsSettingSystemManagementShift = 4;
  IvrsSettingLint0Pass = $40;
  IvrsSettingLint1Pass = $80;

  { Special device varieties. }
  IvrsSpecialIoApic = 1;
  IvrsSpecialHpet = 2;

  { IVMD flags. }
  IvmdFlagUnity = $01;
  IvmdFlagRead = $02;
  IvmdFlagWrite = $04;
  IvmdFlagExclusionRange = $08;

  NoIvrsAlias = -1;

type
  TIvrsUnit = record
    BlockType: Byte;
    Flags: Byte;
    { The IOMMU's own PCI function. }
    DeviceId: Word;
    CapabilityOffset: Word;
    RegisterBase: QWord;
    Segment: Word;
    Info: Word;
    { Feature reporting (10h) or IOMMU attributes (11h, 40h). }
    Attributes: LongWord;
    { The extended feature register's image (11h, 40h; 0 for 10h). }
    ExtendedFeatures: QWord;
  end;

  { Device ids First..Last of IOMMU UnitIndex, with their settings;
    AliasId (NoIvrsAlias if none) is the id their requests carry. }
  TIvrsRange = record
    UnitIndex: Integer;
    First: Word;
    Last: Word;
    Settings: Byte;
    ExtendedSettings: LongWord;
    AliasId: LongInt;
  end;

  TIvrsSpecialDevice = record
    UnitIndex: Integer;
    Variety: Byte;
    Handle: Byte;
    DeviceId: Word;
    Settings: Byte;
  end;

  TIvrsAcpiDevice = record
    UnitIndex: Integer;
    DeviceId: Word;
    Settings: Byte;
    HardwareId: array[0..IvrsAcpiIdLength] of Char;
    CompatibleId: array[0..IvrsAcpiIdLength] of Char;
    UniqueId: array[0..IvrsAcpiUidLength - 1] of Char;
  end;

  { Memory [Start, Start + Length) device ids First..Last reach one to
    one (IVMD 20h: all devices, 21h: one, 22h: a range). }
  TIvrsMemoryDefinition = record
    BlockType: Byte;
    Flags: Byte;
    Segment: Word;
    First: Word;
    Last: Word;
    Start: QWord;
    Length: QWord;
  end;

  TIvrsInformation = record
    Info: LongWord;
    { The IVHD type read (10h, 11h or 40h). }
    TargetBlockType: Byte;
    UnitCount: Integer;
    Units: array[0..MaximumIvrsUnits - 1] of TIvrsUnit;
    RangeCount: Integer;
    Ranges: array[0..MaximumIvrsRanges - 1] of TIvrsRange;
    SpecialCount: Integer;
    Specials: array[0..MaximumIvrsSpecialDevices - 1] of TIvrsSpecialDevice;
    AcpiDeviceCount: Integer;
    AcpiDevices: array[0..MaximumIvrsAcpiDevices - 1] of TIvrsAcpiDevice;
    MemoryDefinitionCount: Integer;
    MemoryDefinitions: array[0..MaximumIvrsMemoryDefinitions - 1] of TIvrsMemoryDefinition;
    { The largest device id named: the device table covers 0 to it. }
    LastDeviceId: LongInt;
    { Entries that did not fit or could not be read. }
    Dropped: Integer;
  end;

{ Reads the IVRS of Length bytes at Table. False if it is too short to
  be one or names no IOMMU. }
type
  PIvrsInformation = ^TIvrsInformation;

function ParseIvrs(Table: PByte; Length: LongWord; out Information: TIvrsInformation): Boolean;
{ The settings byte the table gives DeviceId (0 if none), and whether
  any entry names it. }
function IvrsSettingsOf(constref Information: TIvrsInformation; DeviceId: Word; out Settings: Byte): Boolean;
{ The id DeviceId's requests carry by the table's alias entries, or
  NoIvrsAlias. }
function IvrsAliasOf(constref Information: TIvrsInformation; DeviceId: Word): LongInt;
{ The IOMMU (an index in Units) that covers DeviceId, or -1. }
function IvrsUnitOf(constref Information: TIvrsInformation; DeviceId: Word): Integer;
{ The requester id the table gives the special device of this variety
  and handle, or -1. }
function IvrsSpecialDeviceId(constref Information: TIvrsInformation; Variety, Handle: Byte): LongInt;

implementation

uses
  Runtime.Memory;

const
  HeaderLength = 48;
  InfoOffset = 36;
  MaximumSupportedBlockType = $40;
  BlockLegacy = $10;
  BlockExtended = $11;
  BlockMixed = $40;
  MemoryAll = $20;
  MemorySelect = $21;
  MemoryRange = $22;

  EntryPad = $00;
  EntryAll = $01;
  EntrySelect = $02;
  EntryRangeStart = $03;
  EntryRangeEnd = $04;
  EntryAlias = $42;
  EntryAliasRange = $43;
  EntryExtendedSelect = $46;
  EntryExtendedRange = $47;
  EntrySpecial = $48;
  EntryAcpiDevice = $F0;
  AcpiDeviceFixedLength = 22;

function Read16(Address: PByte): Word;
begin
  Result := Word(Address[0]) or (Word(Address[1]) shl 8);
end;

function Read32(Address: PByte): LongWord;
begin
  Result := LongWord(Read16(Address)) or (LongWord(Read16(Address + 2)) shl 16);
end;

function Read64(Address: PByte): QWord;
begin
  Result := QWord(Read32(Address)) or (QWord(Read32(Address + 4)) shl 32);
end;

function BlockHeaderLength(BlockType: Byte): LongWord;
begin
  case BlockType of
    BlockLegacy: Result := 24;
    BlockExtended, BlockMixed: Result := 40;
  else
    Result := 0;
  end;
end;

{ The length of the device entry at Entry, or 0 for one that cannot be
  stepped over. }
function EntryLength(Entry: PByte; Left: LongWord): LongWord;
begin
  if Entry[0] < $40 then
    Result := 4
  else if Entry[0] < $80 then
    Result := 8
  else if (Entry[0] = EntryAcpiDevice) and (Left > 21) then
    Result := AcpiDeviceFixedLength + Entry[21]
  else
    Result := 0;
end;

procedure NoteLastDeviceId(var Information: TIvrsInformation; DeviceId: LongInt);
begin
  if DeviceId > Information.LastDeviceId then
    Information.LastDeviceId := DeviceId;
end;

procedure AddRange(var Information: TIvrsInformation; UnitIndex: Integer; First, Last: Word; Settings: Byte;
  ExtendedSettings: LongWord; AliasId: LongInt);
var
  Range: ^TIvrsRange;
begin
  if Information.RangeCount >= MaximumIvrsRanges then
  begin
    Inc(Information.Dropped);
    Exit;
  end;
  Range := @Information.Ranges[Information.RangeCount];
  Range^.UnitIndex := UnitIndex;
  Range^.First := First;
  Range^.Last := Last;
  Range^.Settings := Settings;
  Range^.ExtendedSettings := ExtendedSettings;
  Range^.AliasId := AliasId;
  Inc(Information.RangeCount);
end;

procedure CopyId(Source: PByte; Length: Integer; var Text: array of Char);
var
  Index: Integer;
begin
  Index := 0;
  while (Index < Length) and (Index < High(Text)) and (Source[Index] <> 0) do
  begin
    Text[Index] := Char(Source[Index]);
    Inc(Index);
  end;
  Text[Index] := #0;
end;

procedure AddAcpiDevice(var Information: TIvrsInformation; UnitIndex: Integer; Entry: PByte; Length: LongWord);
var
  Device: ^TIvrsAcpiDevice;
  UidLength: Integer;
begin
  if Information.AcpiDeviceCount >= MaximumIvrsAcpiDevices then
  begin
    Inc(Information.Dropped);
    Exit;
  end;
  Device := @Information.AcpiDevices[Information.AcpiDeviceCount];
  ZeroMemory(@Device^, SizeOf(Device^));
  Device^.UnitIndex := UnitIndex;
  Device^.DeviceId := Read16(Entry + 1);
  Device^.Settings := Entry[3];
  CopyId(Entry + 4, IvrsAcpiIdLength, Device^.HardwareId);
  CopyId(Entry + 12, IvrsAcpiIdLength, Device^.CompatibleId);
  UidLength := Entry[21];
  if AcpiDeviceFixedLength + LongWord(UidLength) <= Length then
    CopyId(Entry + AcpiDeviceFixedLength, UidLength, Device^.UniqueId);
  Inc(Information.AcpiDeviceCount);
end;

procedure AddSpecial(var Information: TIvrsInformation; UnitIndex: Integer; Entry: PByte);
var
  Special: ^TIvrsSpecialDevice;
begin
  if Information.SpecialCount >= MaximumIvrsSpecialDevices then
  begin
    Inc(Information.Dropped);
    Exit;
  end;
  Special := @Information.Specials[Information.SpecialCount];
  Special^.UnitIndex := UnitIndex;
  Special^.Settings := Entry[3];
  Special^.Handle := Entry[4];
  Special^.DeviceId := Read16(Entry + 5);
  Special^.Variety := Entry[7];
  Inc(Information.SpecialCount);
end;

{ The device entries of the block at Block (of BlockLength bytes),
  from Start. }
procedure ReadDeviceEntries(var Information: TIvrsInformation; UnitIndex: Integer; Block: PByte;
  Start, BlockLength: LongWord);
var
  Offset: LongWord;
  Entry: PByte;
  Length: LongWord;
  RangeOpen: Boolean;
  RangeFirst: Word;
  RangeSettings: Byte;
  RangeExtended: LongWord;
  RangeAlias: LongInt;
  DeviceId: Word;
begin
  Offset := Start;
  RangeOpen := False;
  RangeFirst := 0;
  RangeSettings := 0;
  RangeExtended := 0;
  RangeAlias := NoIvrsAlias;
  while Offset + 4 <= BlockLength do
  begin
    Entry := Block + Offset;
    Length := EntryLength(Entry, BlockLength - Offset);
    if (Length = 0) or (Offset + Length > BlockLength) then
    begin
      Inc(Information.Dropped);
      Exit;
    end;
    DeviceId := Read16(Entry + 1);
    case Entry[0] of
      EntryPad: ;
      EntryAll:
        begin
          AddRange(Information, UnitIndex, 0, $FFFF, Entry[3], 0, NoIvrsAlias);
          NoteLastDeviceId(Information, $FFFF);
        end;
      EntrySelect:
        begin
          AddRange(Information, UnitIndex, DeviceId, DeviceId, Entry[3], 0, NoIvrsAlias);
          NoteLastDeviceId(Information, DeviceId);
        end;
      EntryExtendedSelect:
        begin
          AddRange(Information, UnitIndex, DeviceId, DeviceId, Entry[3], Read32(Entry + 4), NoIvrsAlias);
          NoteLastDeviceId(Information, DeviceId);
        end;
      EntryAlias:
        begin
          { The device and the id it uses both get the settings. }
          AddRange(Information, UnitIndex, DeviceId, DeviceId, Entry[3], 0, Read16(Entry + 5));
          AddRange(Information, UnitIndex, Read16(Entry + 5), Read16(Entry + 5), Entry[3], 0, NoIvrsAlias);
          NoteLastDeviceId(Information, DeviceId);
        end;
      EntryRangeStart, EntryAliasRange, EntryExtendedRange:
        begin
          RangeOpen := True;
          RangeFirst := DeviceId;
          RangeSettings := Entry[3];
          RangeExtended := 0;
          RangeAlias := NoIvrsAlias;
          if Entry[0] = EntryExtendedRange then
            RangeExtended := Read32(Entry + 4)
          else if Entry[0] = EntryAliasRange then
            RangeAlias := Read16(Entry + 5);
        end;
      EntryRangeEnd:
        begin
          if RangeOpen and (DeviceId >= RangeFirst) then
          begin
            AddRange(Information, UnitIndex, RangeFirst, DeviceId, RangeSettings, RangeExtended, RangeAlias);
            if RangeAlias <> NoIvrsAlias then
              AddRange(Information, UnitIndex, Word(RangeAlias), Word(RangeAlias), RangeSettings, RangeExtended,
                NoIvrsAlias);
          end
          else
            Inc(Information.Dropped);
          RangeOpen := False;
          NoteLastDeviceId(Information, DeviceId);
        end;
      EntrySpecial:
        begin
          AddSpecial(Information, UnitIndex, Entry);
          AddRange(Information, UnitIndex, Read16(Entry + 5), Read16(Entry + 5), Entry[3], 0, NoIvrsAlias);
        end;
      EntryAcpiDevice:
        begin
          AddAcpiDevice(Information, UnitIndex, Entry, Length);
          AddRange(Information, UnitIndex, DeviceId, DeviceId, Entry[3], 0, NoIvrsAlias);
        end;
    else
      { Reserved kinds of a known length are stepped over. }
    end;
    Offset := Offset + Length;
  end;
end;

procedure AddMemoryDefinition(var Information: TIvrsInformation; Block: PByte);
var
  Definition: ^TIvrsMemoryDefinition;
begin
  if Information.MemoryDefinitionCount >= MaximumIvrsMemoryDefinitions then
  begin
    Inc(Information.Dropped);
    Exit;
  end;
  Definition := @Information.MemoryDefinitions[Information.MemoryDefinitionCount];
  Definition^.BlockType := Block[0];
  Definition^.Flags := Block[1];
  Definition^.Segment := Read16(Block + 8);
  Definition^.Start := Read64(Block + 16);
  Definition^.Length := Read64(Block + 24);
  case Block[0] of
    MemoryAll:
      begin
        Definition^.First := 0;
        Definition^.Last := $FFFF;
      end;
    MemorySelect:
      begin
        Definition^.First := Read16(Block + 4);
        Definition^.Last := Definition^.First;
      end;
  else
    begin
      Definition^.First := Read16(Block + 4);
      Definition^.Last := Read16(Block + 6);
    end;
  end;
  Inc(Information.MemoryDefinitionCount);
end;

{ The block type to read: the last one, up to 40h, given for the first
  block's IOMMU. }
function TargetBlockType(Table: PByte; Length: LongWord): Byte;
var
  Offset: LongWord;
  BlockLength: Word;
  FirstDeviceId: Word;
begin
  Result := 0;
  Offset := HeaderLength;
  if Offset + 8 > Length then
    Exit;
  Result := Table[Offset];
  FirstDeviceId := Read16(Table + Offset + 4);
  while (Offset + 8 <= Length) and (Table[Offset] <= MaximumSupportedBlockType) do
  begin
    BlockLength := Read16(Table + Offset + 2);
    if (BlockLength < 8) or (Offset + BlockLength > Length) then
      Break;
    if (BlockHeaderLength(Table[Offset]) > 0) and (Read16(Table + Offset + 4) = FirstDeviceId) then
      Result := Table[Offset];
    Offset := Offset + BlockLength;
  end;
end;

function ParseIvrs(Table: PByte; Length: LongWord; out Information: TIvrsInformation): Boolean;
var
  Offset: LongWord;
  BlockType: Byte;
  BlockLength: Word;
  Header: LongWord;
  TheUnit: ^TIvrsUnit;
begin
  ZeroMemory(@Information, SizeOf(Information));
  Information.LastDeviceId := -1;
  Result := False;
  if (Table = nil) or (Length < HeaderLength) then
    Exit;
  Information.Info := Read32(Table + InfoOffset);
  Information.TargetBlockType := TargetBlockType(Table, Length);
  Offset := HeaderLength;
  while Offset + 8 <= Length do
  begin
    BlockType := Table[Offset];
    BlockLength := Read16(Table + Offset + 2);
    if (BlockLength < 8) or (Offset + BlockLength > Length) then
      Break;
    Header := BlockHeaderLength(BlockType);
    if (BlockType = Information.TargetBlockType) and (Header > 0) and (BlockLength >= Header) then
    begin
      if Information.UnitCount < MaximumIvrsUnits then
      begin
        TheUnit := @Information.Units[Information.UnitCount];
        TheUnit^.BlockType := BlockType;
        TheUnit^.Flags := Table[Offset + 1];
        TheUnit^.DeviceId := Read16(Table + Offset + 4);
        TheUnit^.CapabilityOffset := Read16(Table + Offset + 6);
        TheUnit^.RegisterBase := Read64(Table + Offset + 8);
        TheUnit^.Segment := Read16(Table + Offset + 16);
        TheUnit^.Info := Read16(Table + Offset + 18);
        TheUnit^.Attributes := Read32(Table + Offset + 20);
        if BlockType <> BlockLegacy then
          TheUnit^.ExtendedFeatures := Read64(Table + Offset + 24);
        ReadDeviceEntries(Information, Information.UnitCount, Table + Offset, Header, BlockLength);
        Inc(Information.UnitCount);
      end
      else
        Inc(Information.Dropped);
    end
    else if (BlockType in [MemoryAll, MemorySelect, MemoryRange]) and (BlockLength >= 32) then
      AddMemoryDefinition(Information, Table + Offset);
    Offset := Offset + BlockLength;
  end;
  Result := Information.UnitCount > 0;
end;

function IvrsSettingsOf(constref Information: TIvrsInformation; DeviceId: Word; out Settings: Byte): Boolean;
var
  Index: Integer;
begin
  Settings := 0;
  Result := False;
  for Index := 0 to Information.RangeCount - 1 do
    if (DeviceId >= Information.Ranges[Index].First) and (DeviceId <= Information.Ranges[Index].Last) then
    begin
      { A later entry for the same device wins, as in Linux. }
      Settings := Information.Ranges[Index].Settings;
      Result := True;
    end;
end;

function IvrsAliasOf(constref Information: TIvrsInformation; DeviceId: Word): LongInt;
var
  Index: Integer;
begin
  Result := NoIvrsAlias;
  for Index := 0 to Information.RangeCount - 1 do
    if (DeviceId >= Information.Ranges[Index].First) and (DeviceId <= Information.Ranges[Index].Last) and
       (Information.Ranges[Index].AliasId <> NoIvrsAlias) then
      Result := Information.Ranges[Index].AliasId;
end;

function IvrsUnitOf(constref Information: TIvrsInformation; DeviceId: Word): Integer;
var
  Index: Integer;
begin
  Result := -1;
  for Index := 0 to Information.RangeCount - 1 do
    if (DeviceId >= Information.Ranges[Index].First) and (DeviceId <= Information.Ranges[Index].Last) then
      Result := Information.Ranges[Index].UnitIndex;
end;

function IvrsSpecialDeviceId(constref Information: TIvrsInformation; Variety, Handle: Byte): LongInt;
var
  Index: Integer;
begin
  Result := -1;
  for Index := 0 to Information.SpecialCount - 1 do
    if (Information.Specials[Index].Variety = Variety) and (Information.Specials[Index].Handle = Handle) then
      Exit(Information.Specials[Index].DeviceId);
end;

end.
