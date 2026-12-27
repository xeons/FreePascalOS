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
  The AtomBIOS interpreter: runs the video BIOS's command tables (ASIC
  init and the others) as Linux 7.3.7's drivers/gpu/drm/amd/amdgpu/
  atom.c does, opcode for opcode:

  - a table's header: size, workspace dwords (WS), parameter bytes (PS,
    low 7 bits), code from byte 6; the parameter space is shared with
    the tables it calls, shifted by PS/4 dwords (ATOM_OP_CALLTABLE);
  - operands by attribute: argument kind (register, PS, WS, FB scratch,
    data table, immediate, PLL, MC) and alignment (dword, the three words,
    the four bytes), destinations through atom_dst_to_src, the saved
    value so only the field changes;
  - the 126 opcodes of opcode_table, with MOVE's dword skip, CLEAR's and
    SHIFT_LEFT/RIGHT's default destination, SHL/SHR on the whole value,
    MASK, SWITCH with its 63h cases ending in 5A5Ah, the seven jumps (a
    jump back to the same target for over 20 s aborts the table),
    DIV32/MUL32 with the 64-bit quotient, SETDATABLOCK (0, 255: this
    table, or a data table), SETPORT, SETREGBLOCK, SETFBBASE; REPEAT,
    SAVEREG and RESTOREREG do nothing (Linux: "unimplemented");
  - indirect I/O methods from the data table's IIO list
    (atom_index_iio: only well-formed methods), run for a register
    access while the port is one of them;
  - the workspace's special indices 40h to 48h (quotient, remainder,
    data pointer, shift, OR and AND masks, FB window, attributes,
    register block);
  - nesting at most 32 deep, each execute resetting the data block,
    register block, FB window, I/O mode and divmul first.

  Plain Pascal over the card's register access, so the host test runs
  it. Differences: every byte read of the image is bounds checked (a
  table running past the image aborts, where Linux reads beyond);
  parameter space is counted in dwords (Linux's callers pass bytes for
  atomfirmware tables); a register write to index 0 is shifted left by
  two as Linux does (MM_INDEX).

  Translated from Linux's atom.c, atom.h and atom-bits.h, which carry
  this notice:

  Copyright 2008 Advanced Micro Devices, Inc.

  Permission is hereby granted, free of charge, to any person obtaining a
  copy of this software and associated documentation files (the "Software"),
  to deal in the Software without restriction, including without limitation
  the rights to use, copy, modify, merge, publish, distribute, sublicense,
  and/or sell copies of the Software, and to permit persons to whom the
  Software is furnished to do so, subject to the following conditions:

  The above copyright notice and this permission notice shall be included in
  all copies or substantial portions of the Software.

  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL
  THE COPYRIGHT HOLDER(S) OR AUTHOR(S) BE LIABLE FOR ANY CLAIM, DAMAGES OR
  OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE,
  ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR
  OTHER DEALINGS IN THE SOFTWARE.

  Author: Stanislaw Skowronek
}
unit AmdGpu.AtomInterpreter;

{$mode objfpc}
{$pointermath on}

interface

const
  AtomCommandAsicInit = 0;
  AtomMaximumDepth = 32;
  { The workspace dwords all nested tables may use at once. }
  AtomWorkspaceDwords = 4096;
  AtomLoopTimeoutMilliseconds = 20000;

type
  TAtomRegisterRead = function(Context: Pointer; Index: LongWord): LongWord;
  TAtomRegisterWrite = procedure(Context: Pointer; Index, Value: LongWord);
  TAtomDelay = procedure(Context: Pointer; Microseconds: LongWord);
  TAtomMilliseconds = function(Context: Pointer): QWord;
  TAtomMessage = procedure(Context: Pointer; Text: PChar; Value: LongWord);

  { card_info: the driver's register access (dword indices); PLL and MC
    are amdgpu's cail_pll_* and cail_mc_*: reads give 0, writes go
    nowhere. }
  TAtomCard = record
    Context: Pointer;
    ReadRegister: TAtomRegisterRead;
    WriteRegister: TAtomRegisterWrite;
    Delay: TAtomDelay;
    Milliseconds: TAtomMilliseconds;
    { What Linux says with pr_info and DRM_ERROR (nil: nothing). }
    Message: TAtomMessage;
  end;

  TAtomResult = (AtomOk, AtomNoTable, AtomTooDeep, AtomAborted, AtomNoWorkspace);

  PAtomContext = ^TAtomContext;
  TAtomContext = record
    Card: TAtomCard;
    Bios: PByte;
    BiosBytes: LongWord;
    CommandTable: LongWord;
    DataTable: LongWord;
    { The IIO methods' starts by index (0: none). }
    Iio: array[0..255] of Word;
    DataBlock: Word;
    FbBase: LongWord;
    DivMul: array[0..1] of LongWord;
    IoAttributes: Word;
    RegisterBlock: Word;
    Shift: Byte;
    CompareEqual: Boolean;
    CompareAbove: Boolean;
    IoMode: LongWord;
    { The firmware's scratch (amdgpu_atomfirmware_allocate_fb_scratch). }
    Scratch: PLongWord;
    ScratchBytes: LongWord;
    Depth: LongWord;
    { The nested tables' workspaces, as a stack. }
    Workspace: array[0..AtomWorkspaceDwords - 1] of LongWord;
    WorkspaceUsed: LongWord;
  end;

{ amdgpu_atom_parse: the ROM header, the command and data tables and the
  IIO methods; False if the image is not ATOM's. The caller sets Card
  and Scratch. }
function ParseAtomContext(var Context: TAtomContext; Bios: PByte; BiosBytes: LongWord): Boolean;
{ amdgpu_atom_execute_table. Parameters: Count dwords. }
function ExecuteAtomTable(var Context: TAtomContext; Index: LongInt; Parameters: PLongWord; Count: LongInt): TAtomResult;
{ amdgpu_atom_parse_cmd_header and _data_header. }
function AtomCommandHeader(constref Context: TAtomContext; Index: LongInt; out FormatRevision, ContentRevision: Byte): Boolean;
function AtomDataHeader(constref Context: TAtomContext; Index: LongInt; out Size: Word;
  out FormatRevision, ContentRevision: Byte; out Start: Word): Boolean;
function AtomResultText(Value: TAtomResult): PChar;

{ ASIC init's parameter space: amdgpu_atomfirmware_asic_init's
  asic_init_ps_allocation_v2_1 (GC 11 and later: 24-bit clocks with
  b3NORMAL_ENGINE_INIT, the memory flag b3DRAM_SELF_REFRESH_EXIT unless
  fb_reset, 18 dwords) or amdgpu_atom_asic_init's (the two clocks of 16
  dwords, False if either is 0). Parameters holds 18 dwords. }
function MakeAsicInitParameters(Gc11OrLater, FramebufferReset: Boolean; EngineClock10Khz, MemoryClock10Khz: LongWord;
  Parameters: PLongWord; out Count: LongInt): Boolean;
{ amdgpu_atomfirmware_allocate_fb_scratch's size: vram_usagebyfirmware
  v2.1's driver part (not for the SR-IOV message reservation), else 20
  KiB. }
function AtomScratchBytes(HasUsage: Boolean; ContentRevision: Byte; StartAddress, DriverKib: LongWord): LongWord;

implementation

const
  ArgRegister = 0;
  ArgParameter = 1;
  ArgWorkspace = 2;
  ArgFramebuffer = 3;
  ArgDataTable = 4;
  ArgImmediate = 5;
  ArgPll = 6;
  ArgMc = 7;

  SourceDword = 0;
  SourceWord0 = 1;
  SourceWord8 = 2;
  SourceWord16 = 3;
  SourceByte0 = 4;
  SourceByte8 = 5;
  SourceByte16 = 6;
  SourceByte24 = 7;

  WsQuotient = $40;
  WsRemainder = $41;
  WsDataPointer = $42;
  WsShift = $43;
  WsOrMask = $44;
  WsAndMask = $45;
  WsFbWindow = $46;
  WsAttributes = $47;
  WsRegisterPointer = $48;

  IioNop = 0;
  IioStart = 1;
  IioRead = 2;
  IioWrite = 3;
  IioClear = 4;
  IioSet = 5;
  IioMoveIndex = 6;
  IioMoveAttributes = 7;
  IioMoveData = 8;
  IioEnd = 9;

  IoMemoryMapped = 0;
  IoPci = 1;
  IoSystem = 2;
  IoIndirect = $80;

  CondAbove = 0;
  CondAboveOrEqual = 1;
  CondAlways = 2;
  CondBelow = 3;
  CondBelowOrEqual = 4;
  CondEqual = 5;
  CondNotEqual = 6;

  PortAti = 0;
  PortPci = 1;
  PortSystem = 2;

  UnitMicroseconds = 0;
  UnitMilliseconds = 1;

  CaseMagic = $63;
  CaseEnd = $5A5A;
  OpEndOfTable = 91;
  OpCount = 127;

  RomTablePointer = $48;
  RomCommandPointer = $1E;
  RomDataPointer = $20;
  DataIioPointer = $32;

  ArgMask: array[0..7] of LongWord = ($FFFFFFFF, $FFFF, $FFFF00, $FFFF0000, $FF, $FF00, $FF0000, $FF000000);
  ArgShift: array[0..7] of Byte = (0, 0, 8, 16, 0, 8, 16, 24);
  DestinationToSource: array[0..7, 0..3] of Byte = (
    (0, 0, 0, 0), (1, 2, 3, 0), (1, 2, 3, 0), (1, 2, 3, 0),
    (4, 5, 6, 7), (4, 5, 6, 7), (4, 5, 6, 7), (4, 5, 6, 7));
  DefaultDestination: array[0..7] of Byte = (0, 0, 1, 2, 0, 1, 2, 3);
  IioLength: array[0..9] of Byte = (1, 2, 3, 3, 3, 3, 4, 4, 4, 3);

type
  TOperation = (OpNone, OpMove, OpAnd, OpOr, OpShiftLeft, OpShiftRight, OpMul, OpDiv, OpAdd, OpSub, OpSetPort,
    OpSetRegisterBlock, OpSetFbBase, OpCompare, OpSwitch, OpJump, OpTest, OpDelay, OpCallTable, OpRepeat, OpClear,
    OpNop, OpEot, OpMask, OpPostCard, OpBeep, OpSaveRegister, OpRestoreRegister, OpSetDataBlock, OpXor, OpShl,
    OpShr, OpDebug, OpProcessDs, OpMul32, OpDiv32);

  { atom_exec_context. }
  TExecution = record
    Context: PAtomContext;
    Parameters: PLongWord;
    ParameterCount: LongInt;
    Workspace: PLongWord;
    WorkspaceCount: LongInt;
    ParameterShift: LongInt;
    Start: LongWord;
    LastJump: LongWord;
    LastJumpTime: QWord;
    Abort: Boolean;
  end;

{ opcode_table: the operation of opcode Op and its argument. }
procedure Decode(Op: Byte; out Operation: TOperation; out Argument: LongInt);
const
  Sixfold: array[0..15] of TOperation = (OpMove, OpAnd, OpOr, OpShiftLeft, OpShiftRight, OpMul, OpDiv, OpAdd,
    OpSub, OpNone, OpNone, OpNone, OpNone, OpNone, OpNone, OpNone);
begin
  Operation := OpNone;
  Argument := 0;
  case Op of
    1..54:
      begin
        Operation := Sixfold[(Op - 1) div 6];
        Argument := (Op - 1) mod 6;
        { ATOM_ARG_REG, PS, WS, FB, PLL, MC: PLL and MC are 6 and 7. }
        if Argument >= 4 then
          Argument := Argument + 2;
      end;
    55: begin Operation := OpSetPort; Argument := PortAti; end;
    56: begin Operation := OpSetPort; Argument := PortPci; end;
    57: begin Operation := OpSetPort; Argument := PortSystem; end;
    58: Operation := OpSetRegisterBlock;
    59: Operation := OpSetFbBase;
    60..65:
      begin
        Operation := OpCompare;
        Argument := Op - 60;
      end;
    66: Operation := OpSwitch;
    67: begin Operation := OpJump; Argument := CondAlways; end;
    68: begin Operation := OpJump; Argument := CondEqual; end;
    69: begin Operation := OpJump; Argument := CondBelow; end;
    70: begin Operation := OpJump; Argument := CondAbove; end;
    71: begin Operation := OpJump; Argument := CondBelowOrEqual; end;
    72: begin Operation := OpJump; Argument := CondAboveOrEqual; end;
    73: begin Operation := OpJump; Argument := CondNotEqual; end;
    74..79:
      begin
        Operation := OpTest;
        Argument := Op - 74;
      end;
    80: begin Operation := OpDelay; Argument := UnitMilliseconds; end;
    81: begin Operation := OpDelay; Argument := UnitMicroseconds; end;
    82: Operation := OpCallTable;
    83: Operation := OpRepeat;
    84..89:
      begin
        Operation := OpClear;
        Argument := Op - 84;
      end;
    90: Operation := OpNop;
    91: Operation := OpEot;
    92..97:
      begin
        Operation := OpMask;
        Argument := Op - 92;
      end;
    98: Operation := OpPostCard;
    99: Operation := OpBeep;
    100: Operation := OpSaveRegister;
    101: Operation := OpRestoreRegister;
    102: Operation := OpSetDataBlock;
    103..108:
      begin
        Operation := OpXor;
        Argument := Op - 103;
      end;
    109..114:
      begin
        Operation := OpShl;
        Argument := Op - 109;
      end;
    115..120:
      begin
        Operation := OpShr;
        Argument := Op - 115;
      end;
    121: Operation := OpDebug;
    122: Operation := OpProcessDs;
    123: begin Operation := OpMul32; Argument := ArgParameter; end;
    124: begin Operation := OpMul32; Argument := ArgWorkspace; end;
    125: begin Operation := OpDiv32; Argument := ArgParameter; end;
    126: begin Operation := OpDiv32; Argument := ArgWorkspace; end;
  end;
  { The six-way groups after the arithmetic: REG, PS, WS, FB, PLL, MC. }
  if (Operation in [OpCompare, OpTest, OpClear, OpMask, OpXor, OpShl, OpShr]) and (Argument >= 4) then
    Argument := Argument + 2;
end;

procedure Say(var Context: TAtomContext; Text: PChar; Value: LongWord);
begin
  if Assigned(Context.Card.Message) then
    Context.Card.Message(Context.Card.Context, Text, Value);
end;

{ get_u8 and friends, bounds checked. }
function ByteAt(var Execution: TExecution; Offset: LongWord): Byte;
begin
  if Offset >= Execution.Context^.BiosBytes then
  begin
    if not Execution.Abort then
      Say(Execution.Context^, 'atombios read past the image at', Offset);
    Execution.Abort := True;
    Exit(0);
  end;
  Result := Execution.Context^.Bios[Offset];
end;

function WordAt(var Execution: TExecution; Offset: LongWord): Word;
begin
  Result := ByteAt(Execution, Offset) or (Word(ByteAt(Execution, Offset + 1)) shl 8);
end;

function DwordAt(var Execution: TExecution; Offset: LongWord): LongWord;
begin
  Result := WordAt(Execution, Offset) or (LongWord(WordAt(Execution, Offset + 2)) shl 16);
end;

function ImageByte(constref Context: TAtomContext; Offset: LongWord): Byte;
begin
  if Offset >= Context.BiosBytes then
    Exit(0);
  Result := Context.Bios[Offset];
end;

function ImageWord(constref Context: TAtomContext; Offset: LongWord): Word;
begin
  Result := ImageByte(Context, Offset) or (Word(ImageByte(Context, Offset + 1)) shl 8);
end;

function ImageDword(constref Context: TAtomContext; Offset: LongWord): LongWord;
begin
  Result := ImageWord(Context, Offset) or (LongWord(ImageWord(Context, Offset + 2)) shl 16);
end;

function FieldMask(Bits: Byte): LongWord;
begin
  { 0xFFFFFFFF >> (32 - n): n = 0 gives C's undefined shift by 32; x86
    masks it to 0, so the whole word. }
  if (Bits = 0) or (Bits >= 32) then
    Result := $FFFFFFFF
  else
    Result := $FFFFFFFF shr (32 - Bits);
end;

{ atom_iio_execute. }
function RunIio(var Context: TAtomContext; Base: LongWord; Index, Data: LongWord): LongWord;
var
  Temporary: LongWord;
  Start: LongWord;
  Mask: LongWord;
begin
  Temporary := $CDCDCDCD;
  Start := Base;
  while Base + 3 < Context.BiosBytes do
    case ImageByte(Context, Base) of
      IioNop:
        Inc(Base);
      IioRead:
        begin
          Temporary := Context.Card.ReadRegister(Context.Card.Context, ImageWord(Context, Base + 1));
          Inc(Base, 3);
        end;
      IioWrite:
        begin
          Context.Card.WriteRegister(Context.Card.Context, ImageWord(Context, Base + 1), Temporary);
          Inc(Base, 3);
        end;
      IioClear:
        begin
          Temporary := Temporary and not (FieldMask(ImageByte(Context, Base + 1)) shl ImageByte(Context, Base + 2));
          Inc(Base, 3);
        end;
      IioSet:
        begin
          Temporary := Temporary or (FieldMask(ImageByte(Context, Base + 1)) shl ImageByte(Context, Base + 2));
          Inc(Base, 3);
        end;
      IioMoveIndex, IioMoveData, IioMoveAttributes:
        begin
          Mask := FieldMask(ImageByte(Context, Base + 1));
          Temporary := Temporary and not (Mask shl ImageByte(Context, Base + 3));
          case ImageByte(Context, Base) of
            IioMoveIndex:
              Temporary := Temporary or (((Index shr ImageByte(Context, Base + 2)) and Mask) shl
                ImageByte(Context, Base + 3));
            IioMoveData:
              Temporary := Temporary or (((Data shr ImageByte(Context, Base + 2)) and Mask) shl
                ImageByte(Context, Base + 3));
          else
            Temporary := Temporary or (((LongWord(Context.IoAttributes) shr ImageByte(Context, Base + 2)) and Mask) shl
              ImageByte(Context, Base + 3));
          end;
          Inc(Base, 4);
        end;
      IioEnd:
        Exit(Temporary);
    else
      Say(Context, 'Unknown IIO opcode at', Base);
      Exit(0);
    end;
  Say(Context, 'IIO method runs past the BIOS image, starting at', Start);
  Result := 0;
end;

function ReadPll(var Context: TAtomContext; Index: LongWord): LongWord;
begin
  { cail_pll_read. }
  Result := 0;
end;

function ReadMc(var Context: TAtomContext; Index: LongWord): LongWord;
begin
  { cail_mc_read. }
  Result := 0;
end;

{ atom_get_src_int. }
function GetSourceInt(var Execution: TExecution; Attribute: Byte; var Position: LongWord; Saved: PLongWord): LongWord;
var
  Index: LongWord;
  Value: LongWord;
  Align: LongWord;
  Argument: LongWord;
  Context: PAtomContext;
begin
  Context := Execution.Context;
  Value := $CDCDCDCD;
  Argument := Attribute and 7;
  Align := (Attribute shr 3) and 7;
  case Argument of
    ArgRegister:
      begin
        Index := WordAt(Execution, Position);
        Inc(Position, 2);
        Index := Index + Context^.RegisterBlock;
        case Context^.IoMode of
          IoMemoryMapped:
            Value := Context^.Card.ReadRegister(Context^.Card.Context, Index);
          IoPci:
            begin
              Say(Context^, 'PCI registers are not implemented', 0);
              Exit(0);
            end;
          IoSystem:
            begin
              Say(Context^, 'SYSIO registers are not implemented', 0);
              Exit(0);
            end;
        else
          if (Context^.IoMode and IoIndirect) = 0 then
          begin
            Say(Context^, 'Bad IO mode', Context^.IoMode);
            Exit(0);
          end;
          if Context^.Iio[Context^.IoMode and $7F] = 0 then
          begin
            Say(Context^, 'Undefined indirect IO read method', Context^.IoMode and $7F);
            Exit(0);
          end;
          Value := RunIio(Context^, Context^.Iio[Context^.IoMode and $7F], Index, 0);
        end;
      end;
    ArgParameter:
      begin
        Index := ByteAt(Execution, Position);
        Inc(Position);
        if LongInt(Index) < Execution.ParameterCount then
          Value := Execution.Parameters[Index]
        else
          Say(Context^, 'PS index out of range:', Index);
      end;
    ArgWorkspace:
      begin
        Index := ByteAt(Execution, Position);
        Inc(Position);
        case Index of
          WsQuotient: Value := Context^.DivMul[0];
          WsRemainder: Value := Context^.DivMul[1];
          WsDataPointer: Value := Context^.DataBlock;
          WsShift: Value := Context^.Shift;
          WsOrMask: Value := LongWord(1) shl (Context^.Shift and 31);
          WsAndMask: Value := not (LongWord(1) shl (Context^.Shift and 31));
          WsFbWindow: Value := Context^.FbBase;
          WsAttributes: Value := Context^.IoAttributes;
          WsRegisterPointer: Value := Context^.RegisterBlock;
        else
          if LongInt(Index) < Execution.WorkspaceCount then
            Value := Execution.Workspace[Index]
          else
            Say(Context^, 'WS index out of range:', Index);
        end;
      end;
    ArgDataTable:
      begin
        Index := WordAt(Execution, Position);
        Inc(Position, 2);
        Value := DwordAt(Execution, Index + Context^.DataBlock);
      end;
    ArgFramebuffer:
      begin
        Index := ByteAt(Execution, Position);
        Inc(Position);
        if QWord(Context^.FbBase) + Index * 4 > Context^.ScratchBytes then
        begin
          Say(Context^, 'ATOM: fb read beyond scratch region:', Context^.FbBase + Index * 4);
          Value := 0;
        end
        else if QWord(Context^.FbBase) + Index * 4 + 4 > Context^.ScratchBytes then
          { Linux reads the dword at the region's end too; nothing there. }
          Value := 0
        else
          Value := Context^.Scratch[Context^.FbBase div 4 + Index];
      end;
    ArgImmediate:
      begin
        case Align of
          SourceDword:
            begin
              Value := DwordAt(Execution, Position);
              Inc(Position, 4);
            end;
          SourceWord0, SourceWord8, SourceWord16:
            begin
              Value := WordAt(Execution, Position);
              Inc(Position, 2);
            end;
        else
          Value := ByteAt(Execution, Position);
          Inc(Position);
        end;
        Exit(Value);
      end;
    ArgPll:
      begin
        Index := ByteAt(Execution, Position);
        Inc(Position);
        Value := ReadPll(Context^, Index);
      end;
    ArgMc:
      begin
        Index := ByteAt(Execution, Position);
        Inc(Position);
        Value := ReadMc(Context^, Index);
      end;
  end;
  if Saved <> nil then
    Saved^ := Value;
  Value := Value and ArgMask[Align];
  Result := Value shr ArgShift[Align];
end;

procedure SkipSourceInt(var Execution: TExecution; Attribute: Byte; var Position: LongWord);
var
  Align: LongWord;
begin
  Align := (Attribute shr 3) and 7;
  case Attribute and 7 of
    ArgRegister, ArgDataTable:
      Inc(Position, 2);
    ArgPll, ArgMc, ArgParameter, ArgWorkspace, ArgFramebuffer:
      Inc(Position);
    ArgImmediate:
      case Align of
        SourceDword: Inc(Position, 4);
        SourceWord0, SourceWord8, SourceWord16: Inc(Position, 2);
      else
        Inc(Position);
      end;
  end;
end;

function GetSource(var Execution: TExecution; Attribute: Byte; var Position: LongWord): LongWord;
begin
  Result := GetSourceInt(Execution, Attribute, Position, nil);
end;

function GetSourceDirect(var Execution: TExecution; Align: Byte; var Position: LongWord): LongWord;
begin
  Result := $CDCDCDCD;
  case Align of
    SourceDword:
      begin
        Result := DwordAt(Execution, Position);
        Inc(Position, 4);
      end;
    SourceWord0, SourceWord8, SourceWord16:
      begin
        Result := WordAt(Execution, Position);
        Inc(Position, 2);
      end;
    SourceByte0, SourceByte8, SourceByte16, SourceByte24:
      begin
        Result := ByteAt(Execution, Position);
        Inc(Position);
      end;
  end;
end;

function DestinationAlign(Attribute: Byte): Byte;
begin
  Result := DestinationToSource[(Attribute shr 3) and 7][(Attribute shr 6) and 3];
end;

function GetDestination(var Execution: TExecution; Argument: LongInt; Attribute: Byte; var Position: LongWord;
  Saved: PLongWord): LongWord;
begin
  Result := GetSourceInt(Execution, Byte(Argument or (DestinationAlign(Attribute) shl 3)), Position, Saved);
end;

procedure SkipDestination(var Execution: TExecution; Argument: LongInt; Attribute: Byte; var Position: LongWord);
begin
  SkipSourceInt(Execution, Byte(Argument or (DestinationAlign(Attribute) shl 3)), Position);
end;

{ atom_put_dst. }
procedure PutDestination(var Execution: TExecution; Argument: LongInt; Attribute: Byte; var Position: LongWord;
  Value, Saved: LongWord);
var
  Align: Byte;
  Index: LongWord;
  Context: PAtomContext;
begin
  Context := Execution.Context;
  Align := DestinationAlign(Attribute);
  Value := (Value shl ArgShift[Align]) and ArgMask[Align];
  Saved := Saved and not ArgMask[Align];
  Value := Value or Saved;
  case Argument of
    ArgRegister:
      begin
        Index := WordAt(Execution, Position);
        Inc(Position, 2);
        Index := Index + Context^.RegisterBlock;
        case Context^.IoMode of
          IoMemoryMapped:
            if Index = 0 then
              Context^.Card.WriteRegister(Context^.Card.Context, Index, Value shl 2)
            else
              Context^.Card.WriteRegister(Context^.Card.Context, Index, Value);
          IoPci:
            begin
              Say(Context^, 'PCI registers are not implemented', 0);
              Exit;
            end;
          IoSystem:
            begin
              Say(Context^, 'SYSIO registers are not implemented', 0);
              Exit;
            end;
        else
          if (Context^.IoMode and IoIndirect) = 0 then
          begin
            Say(Context^, 'Bad IO mode', Context^.IoMode);
            Exit;
          end;
          { Linux indexes the write method by io_mode & 0xFF. }
          if Context^.Iio[Context^.IoMode and $FF] = 0 then
          begin
            Say(Context^, 'Undefined indirect IO write method', Context^.IoMode and $7F);
            Exit;
          end;
          RunIio(Context^, Context^.Iio[Context^.IoMode and $FF], Index, Value);
        end;
      end;
    ArgParameter:
      begin
        Index := ByteAt(Execution, Position);
        Inc(Position);
        if LongInt(Index) >= Execution.ParameterCount then
        begin
          Say(Context^, 'PS index out of range:', Index);
          Exit;
        end;
        Execution.Parameters[Index] := Value;
      end;
    ArgWorkspace:
      begin
        Index := ByteAt(Execution, Position);
        Inc(Position);
        case Index of
          WsQuotient: Context^.DivMul[0] := Value;
          WsRemainder: Context^.DivMul[1] := Value;
          WsDataPointer: Context^.DataBlock := Word(Value);
          WsShift: Context^.Shift := Byte(Value);
          WsOrMask, WsAndMask: ;
          WsFbWindow: Context^.FbBase := Value;
          WsAttributes: Context^.IoAttributes := Word(Value);
          WsRegisterPointer: Context^.RegisterBlock := Word(Value);
        else
          if LongInt(Index) >= Execution.WorkspaceCount then
          begin
            Say(Context^, 'WS index out of range:', Index);
            Exit;
          end;
          Execution.Workspace[Index] := Value;
        end;
      end;
    ArgFramebuffer:
      begin
        Index := ByteAt(Execution, Position);
        Inc(Position);
        if QWord(Context^.FbBase) + Index * 4 + 4 > Context^.ScratchBytes then
          Say(Context^, 'ATOM: fb write beyond scratch region:', Context^.FbBase + Index * 4)
        else
          Context^.Scratch[Context^.FbBase div 4 + Index] := Value;
      end;
    ArgPll:
      begin
        { cail_pll_write: nowhere. }
        Inc(Position);
      end;
    ArgMc:
      begin
        { cail_mc_write: nowhere. }
        Inc(Position);
      end;
  end;
end;

function ExecuteLocked(var Context: TAtomContext; Index: LongInt; Parameters: PLongWord; Count: LongInt): TAtomResult; forward;

{ The arithmetic and logic operations on a destination and a source. }
procedure RunBinary(var Execution: TExecution; Operation: TOperation; Argument: LongInt; var Position: LongWord);
var
  Attribute: Byte;
  Destination: LongWord;
  Source: LongWord;
  Saved: LongWord;
  DestinationPosition: LongWord;
  Mask: LongWord;
  Value64: QWord;
begin
  Attribute := ByteAt(Execution, Position);
  Inc(Position);
  DestinationPosition := Position;
  Saved := 0;
  case Operation of
    OpAdd, OpAnd, OpOr, OpSub, OpXor:
      begin
        Destination := GetDestination(Execution, Argument, Attribute, Position, @Saved);
        Source := GetSource(Execution, Attribute, Position);
        case Operation of
          OpAdd: Destination := Destination + Source;
          OpAnd: Destination := Destination and Source;
          OpOr: Destination := Destination or Source;
          OpSub: Destination := Destination - Source;
        else
          Destination := Destination xor Source;
        end;
        PutDestination(Execution, Argument, Attribute, DestinationPosition, Destination, Saved);
      end;
    OpMask:
      begin
        Destination := GetDestination(Execution, Argument, Attribute, Position, @Saved);
        Mask := GetSourceDirect(Execution, (Attribute shr 3) and 7, Position);
        Source := GetSource(Execution, Attribute, Position);
        Destination := (Destination and Mask) or Source;
        PutDestination(Execution, Argument, Attribute, DestinationPosition, Destination, Saved);
      end;
    OpMove:
      begin
        if ((Attribute shr 3) and 7) <> SourceDword then
          GetDestination(Execution, Argument, Attribute, Position, @Saved)
        else
        begin
          SkipDestination(Execution, Argument, Attribute, Position);
          Saved := $CDCDCDCD;
        end;
        Source := GetSource(Execution, Attribute, Position);
        PutDestination(Execution, Argument, Attribute, DestinationPosition, Source, Saved);
      end;
    OpClear:
      begin
        Attribute := Attribute and $38;
        Attribute := Attribute or (DefaultDestination[Attribute shr 3] shl 6);
        GetDestination(Execution, Argument, Attribute, Position, @Saved);
        PutDestination(Execution, Argument, Attribute, DestinationPosition, 0, Saved);
      end;
    OpShiftLeft, OpShiftRight:
      begin
        Attribute := Attribute and $38;
        Attribute := Attribute or (DefaultDestination[Attribute shr 3] shl 6);
        Destination := GetDestination(Execution, Argument, Attribute, Position, @Saved);
        Source := GetSourceDirect(Execution, SourceByte0, Position) and $FF;
        if Source >= 32 then
          Destination := 0
        else if Operation = OpShiftLeft then
          Destination := Destination shl Source
        else
          Destination := Destination shr Source;
        PutDestination(Execution, Argument, Attribute, DestinationPosition, Destination, Saved);
      end;
    OpShl, OpShr:
      begin
        GetDestination(Execution, Argument, Attribute, Position, @Saved);
        { The operation is on the whole value. }
        Destination := Saved;
        Source := GetSource(Execution, Attribute, Position) and $FF;
        if Source >= 32 then
          Destination := 0
        else if Operation = OpShl then
          Destination := Destination shl Source
        else
          Destination := Destination shr Source;
        Destination := (Destination and ArgMask[DestinationAlign(Attribute)]) shr ArgShift[DestinationAlign(Attribute)];
        PutDestination(Execution, Argument, Attribute, DestinationPosition, Destination, Saved);
      end;
    OpCompare, OpTest, OpMul, OpDiv, OpMul32, OpDiv32:
      begin
        Destination := GetDestination(Execution, Argument, Attribute, Position, nil);
        Source := GetSource(Execution, Attribute, Position);
        case Operation of
          OpCompare:
            begin
              Execution.Context^.CompareEqual := Destination = Source;
              Execution.Context^.CompareAbove := Destination > Source;
            end;
          OpTest:
            Execution.Context^.CompareEqual := (Destination and Source) = 0;
          OpMul:
            Execution.Context^.DivMul[0] := Destination * Source;
          OpMul32:
            begin
              Value64 := QWord(Destination) * QWord(Source);
              Execution.Context^.DivMul[0] := LongWord(Value64);
              Execution.Context^.DivMul[1] := LongWord(Value64 shr 32);
            end;
          OpDiv:
            if Source <> 0 then
            begin
              Execution.Context^.DivMul[0] := Destination div Source;
              Execution.Context^.DivMul[1] := Destination mod Source;
            end
            else
            begin
              Execution.Context^.DivMul[0] := 0;
              Execution.Context^.DivMul[1] := 0;
            end;
        else
          if Source <> 0 then
          begin
            Value64 := QWord(Destination) or (QWord(Execution.Context^.DivMul[1]) shl 32);
            Value64 := Value64 div Source;
            Execution.Context^.DivMul[0] := LongWord(Value64);
            Execution.Context^.DivMul[1] := LongWord(Value64 shr 32);
          end
          else
          begin
            Execution.Context^.DivMul[0] := 0;
            Execution.Context^.DivMul[1] := 0;
          end;
        end;
      end;
  end;
end;

procedure RunJump(var Execution: TExecution; Condition: LongInt; var Position: LongWord);
var
  Target: LongWord;
  Taken: Boolean;
  Context: PAtomContext;
  Now: QWord;
begin
  Context := Execution.Context;
  Target := WordAt(Execution, Position);
  Inc(Position, 2);
  case Condition of
    CondAbove: Taken := Context^.CompareAbove;
    CondAboveOrEqual: Taken := Context^.CompareAbove or Context^.CompareEqual;
    CondAlways: Taken := True;
    CondBelow: Taken := not (Context^.CompareAbove or Context^.CompareEqual);
    CondBelowOrEqual: Taken := not Context^.CompareAbove;
    CondEqual: Taken := Context^.CompareEqual;
    CondNotEqual: Taken := not Context^.CompareEqual;
  else
    Taken := False;
  end;
  if not Taken then
    Exit;
  Now := 0;
  if Assigned(Context^.Card.Milliseconds) then
    Now := Context^.Card.Milliseconds(Context^.Card.Context);
  if Execution.LastJump = Execution.Start + Target then
  begin
    if Now > Execution.LastJumpTime then
    begin
      if Now - Execution.LastJumpTime > AtomLoopTimeoutMilliseconds then
      begin
        Say(Context^, 'atombios stuck in loop for more than 20 s, aborting at', Execution.Start + Target);
        Execution.Abort := True;
      end;
    end
    else
      Execution.LastJumpTime := Now;
  end
  else
  begin
    Execution.LastJump := Execution.Start + Target;
    Execution.LastJumpTime := Now;
  end;
  Position := Execution.Start + Target;
end;

procedure RunSwitch(var Execution: TExecution; var Position: LongWord);
var
  Attribute: Byte;
  Source: LongWord;
  Value: LongWord;
  Target: LongWord;
begin
  Attribute := ByteAt(Execution, Position);
  Inc(Position);
  Source := GetSource(Execution, Attribute, Position);
  while (WordAt(Execution, Position) <> CaseEnd) and not Execution.Abort do
    if ByteAt(Execution, Position) = CaseMagic then
    begin
      Inc(Position);
      Value := GetSource(Execution, (Attribute and $38) or ArgImmediate, Position);
      Target := WordAt(Execution, Position);
      if Value = Source then
      begin
        Position := Execution.Start + Target;
        Exit;
      end;
      Inc(Position, 2);
    end
    else
    begin
      Say(Execution.Context^, 'Bad case at', Position);
      Exit;
    end;
  Inc(Position, 2);
end;

procedure RunOther(var Execution: TExecution; Operation: TOperation; Argument: LongInt; var Position: LongWord);
var
  Context: PAtomContext;
  Index: LongWord;
  Count: LongWord;
  Attribute: Byte;
  Port: LongWord;
begin
  Context := Execution.Context;
  case Operation of
    OpDelay:
      begin
        Count := ByteAt(Execution, Position);
        Inc(Position);
        if Assigned(Context^.Card.Delay) then
          if Argument = UnitMicroseconds then
            Context^.Card.Delay(Context^.Card.Context, Count)
          else
            Context^.Card.Delay(Context^.Card.Context, Count * 1000);
      end;
    OpCallTable:
      begin
        Index := ByteAt(Execution, Position);
        Inc(Position);
        if WordAt(Execution, Context^.CommandTable + 4 + 2 * Index) <> 0 then
          if ExecuteLocked(Context^, Index, Execution.Parameters + Execution.ParameterShift,
               Execution.ParameterCount - Execution.ParameterShift) <> AtomOk then
            Execution.Abort := True;
      end;
    OpBeep:
      Say(Context^, 'ATOM BIOS beeped!', 0);
    OpRepeat, OpSaveRegister, OpRestoreRegister:
      Say(Context^, 'unimplemented opcode at', Position - 1);
    OpPostCard, OpDebug:
      Inc(Position);
    OpProcessDs:
      Position := Position + WordAt(Execution, Position) + 2;
    OpSetDataBlock:
      begin
        Index := ByteAt(Execution, Position);
        Inc(Position);
        if Index = 0 then
          Context^.DataBlock := 0
        else if Index = 255 then
          Context^.DataBlock := Word(Execution.Start)
        else
          Context^.DataBlock := WordAt(Execution, Context^.DataTable + 4 + 2 * Index);
      end;
    OpSetFbBase:
      begin
        Attribute := ByteAt(Execution, Position);
        Inc(Position);
        Context^.FbBase := GetSource(Execution, Attribute, Position);
      end;
    OpSetPort:
      case Argument of
        PortAti:
          begin
            Port := WordAt(Execution, Position);
            if Port = 0 then
              Context^.IoMode := IoMemoryMapped
            else
              Context^.IoMode := IoIndirect or Port;
            Inc(Position, 2);
          end;
        PortPci:
          begin
            Context^.IoMode := IoPci;
            Inc(Position);
          end;
        PortSystem:
          begin
            Context^.IoMode := IoSystem;
            Inc(Position);
          end;
      end;
    OpSetRegisterBlock:
      begin
        Context^.RegisterBlock := WordAt(Execution, Position);
        Inc(Position, 2);
      end;
  end;
end;

{ amdgpu_atom_execute_table_locked. }
function ExecuteLocked(var Context: TAtomContext; Index: LongInt; Parameters: PLongWord; Count: LongInt): TAtomResult;
var
  Base: LongWord;
  WorkspaceDwords: LongWord;
  ParameterBytes: LongWord;
  Position: LongWord;
  Execution: TExecution;
  Op: Byte;
  Operation: TOperation;
  Argument: LongInt;
  Index2: LongWord;
begin
  if (Index < 0) or (Index > 255) then
    Exit(AtomNoTable);
  Base := ImageWord(Context, Context.CommandTable + 4 + 2 * LongWord(Index));
  if Base = 0 then
    Exit(AtomNoTable);
  if Context.Depth >= AtomMaximumDepth then
  begin
    Say(Context, 'atombios command table nesting exceeded limit', AtomMaximumDepth);
    Exit(AtomTooDeep);
  end;
  WorkspaceDwords := ImageByte(Context, Base + 4);
  ParameterBytes := ImageByte(Context, Base + 5) and $7F;
  if Context.WorkspaceUsed + WorkspaceDwords > AtomWorkspaceDwords then
    Exit(AtomNoWorkspace);
  Inc(Context.Depth);
  Position := Base + 6;
  Execution.Context := @Context;
  Execution.ParameterShift := ParameterBytes div 4;
  Execution.Start := Base;
  Execution.Parameters := Parameters;
  Execution.ParameterCount := Count;
  if Count < 0 then
    Execution.ParameterCount := 0;
  Execution.Abort := False;
  Execution.LastJump := 0;
  Execution.LastJumpTime := 0;
  Execution.Workspace := @Context.Workspace[Context.WorkspaceUsed];
  Execution.WorkspaceCount := WorkspaceDwords;
  for Index2 := 1 to WorkspaceDwords do
    Execution.Workspace[Index2 - 1] := 0;
  Inc(Context.WorkspaceUsed, WorkspaceDwords);
  Result := AtomOk;
  while True do
  begin
    Op := ByteAt(Execution, Position);
    Inc(Position);
    if Execution.Abort then
    begin
      Say(Context, 'atombios stuck executing table at', Base);
      Result := AtomAborted;
      Break;
    end;
    if (Op = 0) or (Op >= OpCount) then
      Break;
    Decode(Op, Operation, Argument);
    case Operation of
      OpMove, OpAnd, OpOr, OpShiftLeft, OpShiftRight, OpMul, OpDiv, OpAdd, OpSub, OpCompare, OpTest, OpClear,
      OpMask, OpXor, OpShl, OpShr, OpMul32, OpDiv32:
        RunBinary(Execution, Operation, Argument, Position);
      OpJump:
        RunJump(Execution, Argument, Position);
      OpSwitch:
        RunSwitch(Execution, Position);
      OpNop, OpEot:
        ;
    else
      RunOther(Execution, Operation, Argument, Position);
    end;
    if Op = OpEndOfTable then
      Break;
  end;
  Dec(Context.WorkspaceUsed, WorkspaceDwords);
  Dec(Context.Depth);
end;

function ExecuteAtomTable(var Context: TAtomContext; Index: LongInt; Parameters: PLongWord; Count: LongInt): TAtomResult;
begin
  Context.DataBlock := 0;
  Context.RegisterBlock := 0;
  Context.FbBase := 0;
  Context.IoMode := IoMemoryMapped;
  Context.DivMul[0] := 0;
  Context.DivMul[1] := 0;
  Context.Depth := 0;
  Context.WorkspaceUsed := 0;
  Result := ExecuteLocked(Context, Index, Parameters, Count);
end;

{ atom_index_iio. }
procedure IndexIio(var Context: TAtomContext; Base: LongWord);
var
  Index: Byte;
  Start: LongWord;
  Op: Byte;
begin
  while (Base + 1 < Context.BiosBytes) and (ImageByte(Context, Base) = IioStart) do
  begin
    Index := ImageByte(Context, Base + 1);
    Start := Base + 2;
    Inc(Base, 2);
    while (Base < Context.BiosBytes) and (ImageByte(Context, Base) <> IioEnd) do
    begin
      Op := ImageByte(Context, Base);
      if Op >= Length(IioLength) then
        Exit;
      Inc(Base, IioLength[Op]);
    end;
    if Base >= Context.BiosBytes then
      Exit;
    Context.Iio[Index] := Word(Start);
    Inc(Base, 3);
  end;
end;

function TextAt(constref Context: TAtomContext; Offset: LongWord; Text: PChar): Boolean;
var
  Index: LongWord;
begin
  Index := 0;
  while Text[Index] <> #0 do
  begin
    if (Offset + Index >= Context.BiosBytes) or (Char(Context.Bios[Offset + Index]) <> Text[Index]) then
      Exit(False);
    Inc(Index);
  end;
  Result := True;
end;

function ParseAtomContext(var Context: TAtomContext; Bios: PByte; BiosBytes: LongWord): Boolean;
var
  Base: LongWord;
  Index: LongInt;
begin
  Result := False;
  Context.Bios := Bios;
  Context.BiosBytes := BiosBytes;
  for Index := 0 to 255 do
    Context.Iio[Index] := 0;
  if (Bios = nil) or (ImageWord(Context, 0) <> $AA55) or not TextAt(Context, $30, ' 761295520') then
    Exit;
  Base := ImageWord(Context, RomTablePointer);
  if not TextAt(Context, Base + 4, 'ATOM') then
    Exit;
  Context.CommandTable := ImageWord(Context, Base + RomCommandPointer);
  Context.DataTable := ImageWord(Context, Base + RomDataPointer);
  IndexIio(Context, LongWord(ImageWord(Context, Context.DataTable + DataIioPointer)) + 4);
  Context.Depth := 0;
  Context.WorkspaceUsed := 0;
  Result := True;
end;

function AtomCommandHeader(constref Context: TAtomContext; Index: LongInt; out FormatRevision, ContentRevision: Byte): Boolean;
var
  Offset: LongWord;
begin
  FormatRevision := 0;
  ContentRevision := 0;
  Offset := ImageWord(Context, Context.CommandTable + 4 + 2 * LongWord(Index));
  Result := (Index >= 0) and (Offset <> 0);
  if not Result then
    Exit;
  FormatRevision := ImageByte(Context, Offset + 2);
  ContentRevision := ImageByte(Context, Offset + 3);
end;

function AtomDataHeader(constref Context: TAtomContext; Index: LongInt; out Size: Word;
  out FormatRevision, ContentRevision: Byte; out Start: Word): Boolean;
var
  Offset: LongWord;
begin
  Size := 0;
  FormatRevision := 0;
  ContentRevision := 0;
  Start := 0;
  Offset := ImageWord(Context, Context.DataTable + 4 + 2 * LongWord(Index));
  Result := (Index >= 0) and (Offset <> 0);
  if not Result then
    Exit;
  Size := ImageWord(Context, Offset);
  FormatRevision := ImageByte(Context, Offset + 2);
  ContentRevision := ImageByte(Context, Offset + 3);
  Start := Word(Offset);
end;

function MakeAsicInitParameters(Gc11OrLater, FramebufferReset: Boolean; EngineClock10Khz, MemoryClock10Khz: LongWord;
  Parameters: PLongWord; out Count: LongInt): Boolean;
const
  NormalEngineInit = $00;
  DramSelfRefreshExit = $20;
var
  Index: LongInt;
begin
  for Index := 0 to 17 do
    Parameters[Index] := 0;
  Count := 0;
  if Gc11OrLater then
  begin
    Parameters[0] := (EngineClock10Khz and $FFFFFF) or (LongWord(NormalEngineInit) shl 24);
    Parameters[1] := MemoryClock10Khz and $FFFFFF;
    if not FramebufferReset then
      Parameters[1] := Parameters[1] or (LongWord(DramSelfRefreshExit) shl 24);
    Count := 18;
    Exit(True);
  end;
  if (EngineClock10Khz = 0) or (MemoryClock10Khz = 0) then
    Exit(False);
  Parameters[0] := EngineClock10Khz;
  Parameters[1] := MemoryClock10Khz;
  Count := 16;
  Result := True;
end;

function AtomScratchBytes(HasUsage: Boolean; ContentRevision: Byte; StartAddress, DriverKib: LongWord): LongWord;
begin
  Result := 0;
  if HasUsage and (ContentRevision = 1) and ((StartAddress and $C0000000) <> $80000000) then
    Result := DriverKib shl 10;
  if Result = 0 then
    Result := 20 * 1024;
end;

function AtomResultText(Value: TAtomResult): PChar;
begin
  case Value of
    AtomOk: Result := 'done';
    AtomNoTable: Result := 'the video BIOS has no such command table';
    AtomTooDeep: Result := 'command tables nested more than 32 deep';
    AtomAborted: Result := 'the command table aborted (stuck in a loop or ran past the image)';
  else
    Result := 'the command tables'' workspace ran out';
  end;
end;

end.
