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
  Applying a module's relocations (docs/architecture/module-loader.md,
  "Relocations"), as Linux's apply_relocate_add does for each
  architecture (arch/x86/kernel/module.c, arch/arm64/kernel/module.c).

  The module is assembled in a block whose bytes are written at Buffer
  while it is to run at Base; every relocation of an allocated section
  is computed for Base and written into Buffer. Relocations of sections
  the module does not keep (debug information) are left alone, as
  Linux leaves them.

  x86-64: R_X86_64_64 and PC64, PC32 and PLT32, 32 and 32S. The module
  area lies in the top 2 GiB with the kernel image (as Linux's, for
  -mcmodel=kernel), so every 32-bit form reaches the kernel; a value
  that does not fit is refused with its relocation, never truncated
  (Linux checks 32 and 32S; here PC32 is checked too).

  AArch64: the absolute and PC-relative data forms, ADRP and the low
  12 bits of ADD and of loads and stores, the branches (CALL26 and
  JUMP26, CONDBR19, TSTBR14), LDR literal and ADR. Free Pascal reaches
  global data through the GOT (ADR_GOT_PAGE, LD64_GOT_LO12_NC), which
  Linux's modules never do: the module gets an address table of its
  own, one slot per symbol, at the end of its read-only data. A call
  whose target is beyond 128 MiB goes through a veneer at the end of
  the module's code (LDR X16 of a literal, BR X16: 16 bytes, any
  distance; Linux's module PLTs, arch/arm64/kernel/module-plts.c, use
  ADRP and ADD within 4 GiB).

  Plain Pascal: make module-loader-host-test checks it against GNU ld.
}
unit Modules.Relocation;

{$mode objfpc}
{$pointermath on}

interface

uses
  Elf64,
  Modules.ElfImage,
  Modules.Layout;

const
  RelocationX86None = 0;
  RelocationX86Absolute64 = 1;
  RelocationX86Relative32 = 2;
  RelocationX86ProcedureLinkage32 = 4;
  RelocationX86Absolute32 = 10;
  RelocationX86Absolute32Signed = 11;
  RelocationX86Relative64 = 24;

  RelocationArmNone = 0;
  RelocationArmNoneWithdrawn = 256;
  RelocationArmAbsolute64 = 257;
  RelocationArmAbsolute32 = 258;
  RelocationArmAbsolute16 = 259;
  RelocationArmRelative64 = 260;
  RelocationArmRelative32 = 261;
  RelocationArmRelative16 = 262;
  RelocationArmLoadLiteral19 = 273;
  RelocationArmAddressLow21 = 274;
  RelocationArmAddressPage21 = 275;
  RelocationArmAddressPage21Unchecked = 276;
  RelocationArmAddLow12 = 277;
  RelocationArmLoadStore8Low12 = 278;
  RelocationArmTestBranch14 = 279;
  RelocationArmConditionalBranch19 = 280;
  RelocationArmJump26 = 282;
  RelocationArmCall26 = 283;
  RelocationArmLoadStore16Low12 = 284;
  RelocationArmLoadStore32Low12 = 285;
  RelocationArmLoadStore64Low12 = 286;
  RelocationArmLoadStore128Low12 = 299;
  RelocationArmGotPage21 = 311;
  RelocationArmGotLoad64Low12 = 312;

  NoSlot = -1;

type
  { Per symbol index: its slot in the address table and its veneer
    (NoSlot when it needs none). }
  TModuleSlots = record
    AddressSlots: PLongInt;
    VeneerSlots: PLongInt;
    AddressSlotCount: LongWord;
    VeneerSlotCount: LongWord;
  end;

  { The address of a symbol the module does not define; False if there
    is none it may use. }
  TModuleSymbolResolver = function(Name: PChar; Context: Pointer; out Address: QWord): Boolean;

  TSymbolResolution = (SymbolsResolved, SymbolUnknown, SymbolCommon, SymbolInBadSection);

  TRelocationFailure = record
    Section: LongWord;
    Index: LongWord;
    RelocationType: LongWord;
    Symbol: LongWord;
    Reason: PChar;
  end;

{ Every symbol's final address into SymbolValues (SymbolCount entries,
  the caller's), as Linux's simplify_symbols: absolute ones as they
  are, defined ones at their section's place in the block at Base,
  undefined ones from Resolver (an undefined weak one that Resolver
  does not know is 0). Common symbols are refused, as Linux refuses
  them ("compile with -fno-common"). FailedSymbol: the symbol's index
  when the result is not SymbolsResolved. }
function ResolveModuleSymbols(constref Image: TModuleImage; SectionOffsets: PQWord; Base: QWord;
  Resolver: TModuleSymbolResolver; Context: Pointer; SymbolValues: PQWord;
  out FailedSymbol: LongWord): TSymbolResolution;
{ AArch64: which symbols need an address table slot (GOT relocations)
  and which a veneer (calls and jumps to symbols the module does not
  define). Slots receives one entry per symbol in each of its arrays
  (the caller's). x86-64 needs neither. }
procedure CountArchitectureSlots(constref Image: TModuleImage; var Slots: TModuleSlots);
{ Applies every relocation of every placed section. SymbolValues: each
  symbol's final address (defined ones: their section's place plus
  their value; the others resolved). False with Failure set at the
  first relocation that cannot be applied. }
function ApplyModuleRelocations(constref Image: TModuleImage; constref Layout: TModuleLayout;
  SectionOffsets: PQWord; SymbolValues: PQWord; constref Slots: TModuleSlots; Buffer: PByte; Base: QWord;
  out Failure: TRelocationFailure): Boolean;

implementation

uses
  Runtime.Memory;

{$push}{$Q-}{$R-}

function ResolveModuleSymbols(constref Image: TModuleImage; SectionOffsets: PQWord; Base: QWord;
  Resolver: TModuleSymbolResolver; Context: Pointer; SymbolValues: PQWord;
  out FailedSymbol: LongWord): TSymbolResolution;
var
  Index: LongInt;
  Symbol: PElf64Symbol;
  Address: QWord;
begin
  FailedSymbol := 0;
  if Image.SymbolCount > 0 then
    SymbolValues[0] := 0;
  for Index := 1 to LongInt(Image.SymbolCount) - 1 do
  begin
    Symbol := ModuleSymbol(Image, LongWord(Index));
    case Symbol^.SectionIndex of
      SymbolUndefinedSection:
        begin
          if Resolver(ModuleSymbolName(Image, LongWord(Index)), Context, Address) then
            SymbolValues[Index] := Address
          else if ModuleSymbolBinding(Symbol^) = ElfSymbolBindingWeak then
            SymbolValues[Index] := 0
          else
          begin
            FailedSymbol := LongWord(Index);
            Exit(SymbolUnknown);
          end;
        end;
      ElfSymbolSectionAbsolute:
        SymbolValues[Index] := Symbol^.Value;
      ElfSymbolSectionCommon:
        begin
          FailedSymbol := LongWord(Index);
          Exit(SymbolCommon);
        end;
    else
      begin
        if (Symbol^.SectionIndex >= Image.SectionCount) then
        begin
          FailedSymbol := LongWord(Index);
          Exit(SymbolInBadSection);
        end;
        if SectionOffsets[Symbol^.SectionIndex] = ModuleSectionNotPlaced then
          { A symbol of a section the module does not keep: only
            relocations of other such sections can use it. }
          SymbolValues[Index] := Symbol^.Value
        else
          SymbolValues[Index] := Base + SectionOffsets[Symbol^.SectionIndex] + Symbol^.Value;
      end;
    end;
  end;
  Result := SymbolsResolved;
end;

function ReadLongWord(Address: PByte): LongWord;
begin
  Result := LongWord(Address[0]) or (LongWord(Address[1]) shl 8) or (LongWord(Address[2]) shl 16) or
    (LongWord(Address[3]) shl 24);
end;

procedure WriteLongWord(Address: PByte; Value: LongWord);
begin
  Address[0] := Byte(Value);
  Address[1] := Byte(Value shr 8);
  Address[2] := Byte(Value shr 16);
  Address[3] := Byte(Value shr 24);
end;

procedure WriteQWord(Address: PByte; Value: QWord);
begin
  WriteLongWord(Address, LongWord(Value));
  WriteLongWord(Address + 4, LongWord(Value shr 32));
end;

procedure WriteWord(Address: PByte; Value: Word);
begin
  Address[0] := Byte(Value);
  Address[1] := Byte(Value shr 8);
end;

{ True if Value, read as signed, fits Bits bits signed. }
function FitsSigned(Value: Int64; Bits: LongWord): Boolean;
var
  Limit: Int64;
begin
  Limit := Int64(1) shl (Bits - 1);
  Result := (Value >= -Limit) and (Value < Limit);
end;

{ An absolute 16 or 32-bit field written from a 64-bit value: read as
  unsigned, as Linux's reloc_data checks RELOC_OP_ABS (0 to U16_MAX or
  U32_MAX; the psABI's range would take negative values too, but an
  overflow can only be told reliably with one reading). }
function FitsUnsigned(Value: QWord; Bits: LongWord): Boolean;
begin
  Result := Value < (QWord(1) shl Bits);
end;

procedure Fail(var Failure: TRelocationFailure; Reason: PChar);
begin
  Failure.Reason := Reason;
end;

{ --- x86-64 ------------------------------------------------------------ }

function X86FieldSize(Kind: LongWord): LongWord; forward;

{ RELA keeps the addend in the record: the field itself is zero until it
  is relocated (Linux's x86-64 apply_relocate_add refuses a field that
  is not, "existing value is nonzero": a relocation applied twice, or a
  file that is not what its relocations say). }
function X86FieldIsZero(Kind: LongWord; Location: PByte): Boolean;
var
  Index: LongInt;
begin
  Result := True;
  for Index := 0 to LongInt(X86FieldSize(Kind)) - 1 do
    if Location[Index] <> 0 then
      Exit(False);
end;

function ApplyX86(Kind: LongWord; Location: PByte; Place, Value: QWord; var Failure: TRelocationFailure): Boolean;
var
  Relative: Int64;
begin
  Result := False;
  if not X86FieldIsZero(Kind, Location) then
  begin
    Fail(Failure, 'the field a relocation writes is not zero (relocated already?)');
    Exit;
  end;
  case Kind of
    RelocationX86None: ;
    RelocationX86Absolute64:
      WriteQWord(Location, Value);
    RelocationX86Relative64:
      WriteQWord(Location, Value - Place);
    RelocationX86Relative32, RelocationX86ProcedureLinkage32:
      begin
        Relative := Int64(Value - Place);
        if not FitsSigned(Relative, 32) then
        begin
          Fail(Failure, 'a PC-relative value does not fit 32 bits (the target is more than 2 GiB away)');
          Exit;
        end;
        WriteLongWord(Location, LongWord(Relative));
      end;
    RelocationX86Absolute32:
      begin
        if Value > $FFFFFFFF then
        begin
          Fail(Failure, 'an address does not fit an unsigned 32-bit field');
          Exit;
        end;
        WriteLongWord(Location, LongWord(Value));
      end;
    RelocationX86Absolute32Signed:
      begin
        if not FitsSigned(Int64(Value), 32) then
        begin
          Fail(Failure, 'an address does not fit a signed 32-bit field (it is not in the top 2 GiB)');
          Exit;
        end;
        WriteLongWord(Location, LongWord(Value));
      end;
  else
    Fail(Failure, 'a relocation type the loader does not know');
    Exit;
  end;
  Result := True;
end;

function X86FieldSize(Kind: LongWord): LongWord;
begin
  case Kind of
    RelocationX86Absolute64, RelocationX86Relative64: Result := 8;
    RelocationX86None: Result := 0;
  else
    Result := 4;
  end;
end;

{ --- AArch64 ------------------------------------------------------------ }

function ArmFieldSize(Kind: LongWord): LongWord;
begin
  case Kind of
    RelocationArmNone, RelocationArmNoneWithdrawn: Result := 0;
    RelocationArmAbsolute64, RelocationArmRelative64: Result := 8;
    RelocationArmAbsolute16, RelocationArmRelative16: Result := 2;
  else
    Result := 4;
  end;
end;

function IsCall(Kind: LongWord): Boolean;
begin
  Result := (Kind = RelocationArmCall26) or (Kind = RelocationArmJump26);
end;

function IsAddressTableReference(Kind: LongWord): Boolean;
begin
  Result := (Kind = RelocationArmGotPage21) or (Kind = RelocationArmGotLoad64Low12);
end;

{ Instruction with the immediate field of Width bits at Shift set from
  Value. }
function InsertImmediate(Instruction: LongWord; Value: QWord; Shift, Width: LongWord): LongWord;
var
  Mask: LongWord;
begin
  Mask := LongWord((QWord(1) shl Width) - 1) shl Shift;
  Result := (Instruction and not Mask) or ((LongWord(Value) shl Shift) and Mask);
end;

{ ADR and ADRP: the low two bits of Value in bits 29 and 30, the next
  nineteen in bits 5 to 23. }
function InsertAddressImmediate(Instruction: LongWord; Value: QWord): LongWord;
begin
  Result := InsertImmediate(Instruction, Value and 3, 29, 2);
  Result := InsertImmediate(Result, (Value shr 2) and $7FFFF, 5, 19);
end;

function PageOf(Address: QWord): QWord;
begin
  Result := Address and not QWord($FFF);
end;

{ The scaled low 12 bits of a load or store's address. }
function LoadStoreShift(Kind: LongWord): LongWord;
begin
  case Kind of
    RelocationArmLoadStore16Low12: Result := 1;
    RelocationArmLoadStore32Low12: Result := 2;
    RelocationArmLoadStore64Low12, RelocationArmGotLoad64Low12: Result := 3;
    RelocationArmLoadStore128Low12: Result := 4;
  else
    Result := 0;
  end;
end;

function ApplyArm(Kind: LongWord; Location: PByte; Place, Value: QWord; var Failure: TRelocationFailure): Boolean;
var
  Instruction: LongWord;
  Relative: Int64;
  Pages: Int64;
begin
  Result := False;
  case Kind of
    RelocationArmNone, RelocationArmNoneWithdrawn: ;
    RelocationArmAbsolute64:
      WriteQWord(Location, Value);
    RelocationArmAbsolute32:
      begin
        if not FitsUnsigned(Value, 32) then
        begin
          Fail(Failure, 'an address does not fit a 32-bit field');
          Exit;
        end;
        WriteLongWord(Location, LongWord(Value));
      end;
    RelocationArmAbsolute16:
      begin
        if not FitsUnsigned(Value, 16) then
        begin
          Fail(Failure, 'an address does not fit a 16-bit field');
          Exit;
        end;
        WriteWord(Location, Word(Value));
      end;
    RelocationArmRelative64:
      WriteQWord(Location, Value - Place);
    RelocationArmRelative32:
      begin
        Relative := Int64(Value - Place);
        if not FitsSigned(Relative, 32) then
        begin
          Fail(Failure, 'a PC-relative value does not fit 32 bits');
          Exit;
        end;
        WriteLongWord(Location, LongWord(Relative));
      end;
    RelocationArmRelative16:
      begin
        Relative := Int64(Value - Place);
        if not FitsSigned(Relative, 16) then
        begin
          Fail(Failure, 'a PC-relative value does not fit 16 bits');
          Exit;
        end;
        WriteWord(Location, Word(Relative));
      end;
  else
    begin
      Instruction := ReadLongWord(Location);
      Relative := Int64(Value - Place);
      case Kind of
        RelocationArmCall26, RelocationArmJump26:
          begin
            if ((Relative and 3) <> 0) or not FitsSigned(Relative, 28) then
            begin
              Fail(Failure, 'a branch target is more than 128 MiB away');
              Exit;
            end;
            Instruction := InsertImmediate(Instruction, QWord(Relative shr 2), 0, 26);
          end;
        RelocationArmConditionalBranch19, RelocationArmLoadLiteral19:
          begin
            if ((Relative and 3) <> 0) or not FitsSigned(Relative, 21) then
            begin
              Fail(Failure, 'a branch or literal is more than 1 MiB away');
              Exit;
            end;
            Instruction := InsertImmediate(Instruction, QWord(Relative shr 2), 5, 19);
          end;
        RelocationArmTestBranch14:
          begin
            if ((Relative and 3) <> 0) or not FitsSigned(Relative, 16) then
            begin
              Fail(Failure, 'a test branch target is more than 32 KiB away');
              Exit;
            end;
            Instruction := InsertImmediate(Instruction, QWord(Relative shr 2), 5, 14);
          end;
        RelocationArmAddressLow21:
          begin
            if not FitsSigned(Relative, 21) then
            begin
              Fail(Failure, 'an ADR target is more than 1 MiB away');
              Exit;
            end;
            Instruction := InsertAddressImmediate(Instruction, QWord(Relative));
          end;
        RelocationArmAddressPage21, RelocationArmAddressPage21Unchecked, RelocationArmGotPage21:
          begin
            Pages := Int64(PageOf(Value) - PageOf(Place)) div 4096;
            if (Kind <> RelocationArmAddressPage21Unchecked) and not FitsSigned(Pages, 21) then
            begin
              Fail(Failure, 'an ADRP target is more than 4 GiB away');
              Exit;
            end;
            Instruction := InsertAddressImmediate(Instruction, QWord(Pages));
          end;
        RelocationArmAddLow12:
          Instruction := InsertImmediate(Instruction, Value and $FFF, 10, 12);
        RelocationArmLoadStore8Low12, RelocationArmLoadStore16Low12, RelocationArmLoadStore32Low12,
        RelocationArmLoadStore64Low12, RelocationArmLoadStore128Low12, RelocationArmGotLoad64Low12:
          Instruction := InsertImmediate(Instruction, (Value and $FFF) shr LoadStoreShift(Kind), 10, 12);
      else
        begin
          Fail(Failure, 'a relocation type the loader does not know');
          Exit;
        end;
      end;
      WriteLongWord(Location, Instruction);
    end;
  end;
  Result := True;
end;

procedure CountArchitectureSlots(constref Image: TModuleImage; var Slots: TModuleSlots);
var
  SectionIndex: LongInt;
  EntryIndex: QWord;
  Section: PElfSectionHeader;
  Target: PElfSectionHeader;
  Entries: PElf64Rela;
  Kind: LongWord;
  SymbolIndex: LongWord;
  Index: LongInt;
begin
  Slots.AddressSlotCount := 0;
  Slots.VeneerSlotCount := 0;
  for Index := 0 to LongInt(Image.SymbolCount) - 1 do
  begin
    Slots.AddressSlots[Index] := NoSlot;
    Slots.VeneerSlots[Index] := NoSlot;
  end;
  if Image.Header^.Machine <> ElfMachineAarch64 then
    Exit;
  for SectionIndex := 1 to LongInt(Image.SectionCount) - 1 do
  begin
    Section := ModuleSection(Image, LongWord(SectionIndex));
    if Section^.SectionType <> ElfSectionRelocationsWithAddends then
      Continue;
    Target := ModuleSection(Image, Section^.Info);
    if not SectionIsPlaced(Target^) then
      Continue;
    Entries := PElf64Rela(ModuleSectionContents(Image, LongWord(SectionIndex)));
    EntryIndex := 0;
    while EntryIndex < Section^.Size div ElfRelocationEntrySize do
    begin
      Kind := RelocationType(Entries[EntryIndex]);
      SymbolIndex := RelocationSymbolIndex(Entries[EntryIndex]);
      if SymbolIndex < Image.SymbolCount then
      begin
        if IsAddressTableReference(Kind) and (Slots.AddressSlots[SymbolIndex] = NoSlot) then
        begin
          Slots.AddressSlots[SymbolIndex] := LongInt(Slots.AddressSlotCount);
          Inc(Slots.AddressSlotCount);
        end;
        if IsCall(Kind) and (Image.Symbols[SymbolIndex].SectionIndex = SymbolUndefinedSection) and
           (Slots.VeneerSlots[SymbolIndex] = NoSlot) then
        begin
          Slots.VeneerSlots[SymbolIndex] := LongInt(Slots.VeneerSlotCount);
          Inc(Slots.VeneerSlotCount);
        end;
      end;
      Inc(EntryIndex);
    end;
  end;
end;

{ The veneers' code: LDR X16, [PC, #8]; BR X16; then the target. }
procedure WriteVeneer(Location: PByte; Target: QWord);
begin
  WriteLongWord(Location, $58000050);
  WriteLongWord(Location + 4, $D61F0200);
  WriteQWord(Location + 8, Target);
end;

function ApplyModuleRelocations(constref Image: TModuleImage; constref Layout: TModuleLayout;
  SectionOffsets: PQWord; SymbolValues: PQWord; constref Slots: TModuleSlots; Buffer: PByte; Base: QWord;
  out Failure: TRelocationFailure): Boolean;
var
  SectionIndex: LongInt;
  EntryIndex: QWord;
  Section: PElfSectionHeader;
  Target: PElfSectionHeader;
  Entries: PElf64Rela;
  Kind: LongWord;
  SymbolIndex: LongWord;
  FieldSize: LongWord;
  Offset: QWord;
  Place: QWord;
  Value: QWord;
  Slot: LongInt;
  IsArm: Boolean;
  Index: LongInt;
begin
  Result := False;
  ZeroMemory(@Failure, SizeOf(Failure));
  IsArm := Image.Header^.Machine = ElfMachineAarch64;
  if IsArm then
  begin
    { The address table and the veneers hold their symbols' final
      addresses before any instruction points at them. }
    for Index := 0 to LongInt(Image.SymbolCount) - 1 do
    begin
      if Slots.AddressSlots[Index] <> NoSlot then
        WriteQWord(Buffer + Layout.AddressTableOffset + QWord(Slots.AddressSlots[Index]) * ModuleAddressSlotSize,
          SymbolValues[Index]);
      if Slots.VeneerSlots[Index] <> NoSlot then
        WriteVeneer(Buffer + Layout.VeneerOffset + QWord(Slots.VeneerSlots[Index]) * ModuleVeneerSize,
          SymbolValues[Index]);
    end;
  end;
  for SectionIndex := 1 to LongInt(Image.SectionCount) - 1 do
  begin
    Section := ModuleSection(Image, LongWord(SectionIndex));
    if Section^.SectionType <> ElfSectionRelocationsWithAddends then
      Continue;
    Target := ModuleSection(Image, Section^.Info);
    if not SectionIsPlaced(Target^) or (SectionOffsets[Section^.Info] = ModuleSectionNotPlaced) then
      Continue;
    Entries := PElf64Rela(ModuleSectionContents(Image, LongWord(SectionIndex)));
    EntryIndex := 0;
    while EntryIndex < Section^.Size div ElfRelocationEntrySize do
    begin
      Failure.Section := Section^.Info;
      Failure.Index := LongWord(EntryIndex);
      Kind := RelocationType(Entries[EntryIndex]);
      SymbolIndex := RelocationSymbolIndex(Entries[EntryIndex]);
      Failure.RelocationType := Kind;
      Failure.Symbol := SymbolIndex;
      if SymbolIndex >= Image.SymbolCount then
      begin
        Fail(Failure, 'a relocation names a symbol that does not exist');
        Exit;
      end;
      if IsArm then
        FieldSize := ArmFieldSize(Kind)
      else
        FieldSize := X86FieldSize(Kind);
      Offset := Entries[EntryIndex].Offset;
      if (Target^.SectionType = ElfSectionNoBits) or (Offset > Target^.Size) or
         (FieldSize > Target^.Size - Offset) then
      begin
        Fail(Failure, 'a relocation lies outside its section');
        Exit;
      end;
      Place := Base + SectionOffsets[Section^.Info] + Offset;
      Value := SymbolValues[SymbolIndex] + QWord(Entries[EntryIndex].Addend);
      if IsArm then
      begin
        if IsAddressTableReference(Kind) then
        begin
          Slot := Slots.AddressSlots[SymbolIndex];
          if (Slot = NoSlot) or (Entries[EntryIndex].Addend <> 0) then
          begin
            Fail(Failure, 'an address table reference with an addend');
            Exit;
          end;
          Value := Base + Layout.AddressTableOffset + QWord(Slot) * ModuleAddressSlotSize;
        end
        else if IsCall(Kind) and not FitsSigned(Int64(Value - Place), 28) then
        begin
          Slot := Slots.VeneerSlots[SymbolIndex];
          if (Slot = NoSlot) or (Entries[EntryIndex].Addend <> 0) then
          begin
            Fail(Failure, 'a branch target is more than 128 MiB away and has no veneer');
            Exit;
          end;
          Value := Base + Layout.VeneerOffset + QWord(Slot) * ModuleVeneerSize;
        end;
        if not ApplyArm(Kind, Buffer + SectionOffsets[Section^.Info] + Offset, Place, Value, Failure) then
          Exit;
      end
      else if not ApplyX86(Kind, Buffer + SectionOffsets[Section^.Info] + Offset, Place, Value, Failure) then
        Exit;
      Inc(EntryIndex);
    end;
  end;
  Result := True;
end;

{$pop}

end.
