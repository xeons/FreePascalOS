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
  The AtomBIOS interpreter (AmdGpu.AtomInterpreter, after Linux's
  atom.c) over a synthetic video BIOS: command tables assembled here
  with moves into whole registers and byte fields, PS and WS arithmetic,
  a counted loop, DIV's remainder, a nested call with its shifted
  parameter space, IIO read and write methods, a data block, the FB
  scratch, SWITCH, SHL on a field, MASK, CLEAR, MUL32, TEST with a
  conditional jump, PROCESSDS and a delay; a table that calls itself
  past 32 levels, one stuck in a loop for over 20 s and one running off
  the image.
}
unit AtomTests;

{$mode objfpc}

interface

procedure RunAtomTests;

implementation

uses
  SysUtils,
  AmdTestSupport,
  AmdGpu.AtomInterpreter;

const
  ImageBytes = 4096;

var
  Image: array[0..ImageBytes - 1] of Byte;
  Position: LongWord;
  Registers: array[0..$FFFF] of LongWord;
  Scratch: array[0..15] of LongWord;
  Delays: LongWord;
  Clock: QWord;
  Messages: LongInt;

procedure B(Value: LongWord);
begin
  Image[Position] := Byte(Value);
  Inc(Position);
end;

procedure W(Value: LongWord);
begin
  B(Value and $FF);
  B((Value shr 8) and $FF);
end;

procedure D(Value: LongWord);
begin
  W(Value and $FFFF);
  W(Value shr 16);
end;

procedure PutWord(Offset, Value: LongWord);
begin
  Image[Offset] := Byte(Value);
  Image[Offset + 1] := Byte(Value shr 8);
end;

procedure PutText(Offset: LongWord; const Text: string);
var
  Index: LongInt;
begin
  for Index := 1 to Length(Text) do
    Image[Offset + LongWord(Index) - 1] := Ord(Text[Index]);
end;

{ A command table's header at Base (WS dwords, PS bytes). }
procedure StartTable(Index, Base, Workspace, ParameterBytes: LongWord);
begin
  PutWord($200 + 4 + 2 * Index, Base);
  Position := Base;
  W(0);
  B(2);
  B(1);
  B(Workspace);
  B(ParameterBytes);
end;

function ReadRegister(Context: Pointer; Index: LongWord): LongWord;
begin
  Result := Registers[Index and $FFFF];
end;

procedure WriteRegister(Context: Pointer; Index, Value: LongWord);
begin
  Registers[Index and $FFFF] := Value;
end;

procedure Delay(Context: Pointer; Microseconds: LongWord);
begin
  Inc(Delays, Microseconds);
end;

function Milliseconds(Context: Pointer): QWord;
begin
  Inc(Clock, 1000);
  Result := Clock;
end;

procedure Message(Context: Pointer; Text: PChar; Value: LongWord);
begin
  Inc(Messages);
end;

procedure BuildImage;
var
  Base: LongWord;
  Loop: LongWord;
  CaseTable: LongWord;
  Case0, Case1, Done, Skip: LongWord;
  Patch0, Patch1, PatchDone, PatchSkip: LongWord;
begin
  FillChar(Image, SizeOf(Image), 0);
  PutWord(0, $AA55);
  PutText($30, ' 761295520');
  PutWord($48, $100);
  PutText($104, 'ATOM');
  PutWord($100 + $1E, $200);
  PutWord($100 + $20, $300);
  { The data tables: firmware info (4), a data block (5), the IIO list (23). }
  PutWord($300 + 4 + 2 * 4, $900);
  PutWord($900, 32);
  Image[$902] := 3;
  Image[$903] := 1;
  PutWord($300 + 4 + 2 * 5, $980);
  Position := $984;
  D($11223344);
  PutWord($300 + 4 + 2 * 23, $A00);
  { IIO method 1 reads register 50h; method 81h moves the data in and
    writes register 51h. }
  Position := $A04;
  B(1); B($01); B(2); W($50); B(9); B(0); B(0);
  B(1); B($81); B(8); B(32); B(0); B(0); B(3); W($51); B(9); B(0); B(0);

  { Table 0. }
  Base := $400;
  StartTable(0, Base, 4, 4);
  B(1); B($05); W($10); D($12345678);
  B(1); B($65); W($11); B($55);
  B(44); B($05); B(0); D(1);
  B(3); B($05); B(0); D(0);
  Loop := Position;
  B(45); B($05); B(0); D(1);
  B(62); B($05); B(0); D(3);
  B(69); W(Loop - Base);
  B(2); B($02); B(2); B(0);
  B(2); B($05); B(3); D(17);
  B(38); B($05); B(3); D(5);
  B(2); B($02); B(4); B($41);
  B(82); B(1);
  B(55); W($0001);
  B(2); B($00); B(5); W($99);
  B(1); B($05); W($77); D($BEEF);
  B(55); W($0000);
  B(102); B(5);
  B(2); B($04); B(6); W($0004);
  B(59); B($05); D(8);
  B(4); B($05); B(1); D($FEEDF00D);
  B(66); B($01); B(0);
  CaseTable := Position;
  B($63); D(0); Patch0 := Position; W(0);
  B($63); D(1); Patch1 := Position; W(0);
  W($5A5A);
  Case0 := Position;
  B(2); B($05); B(7); D(100);
  B(67); PatchDone := Position; W(0);
  Case1 := Position;
  B(2); B($05); B(7); D(200);
  Done := Position;
  PutWord(Patch0, Case0 - Base);
  PutWord(Patch1, Case1 - Base);
  PutWord(PatchDone, Done - Base);
  B(109); B($65); W($12); B(1);
  B(92); B($0D); W($13); W($00F0); W($0005);
  B(85); B($00); B(8);
  B(3); B($05); B(1); D($10000);
  B(124); B($05); B(1); D($10000);
  B(2); B($02); B(9); B($41);
  B(75); B($05); B(0); D(2);
  B(68); PatchSkip := Position; W(0);
  B(2); B($05); B(10); D(1);
  Skip := Position;
  PutWord(PatchSkip, Skip - Base);
  B(122); W(3); B($FF); B($FF); B($FF);
  B(81); B(5);
  B(91);
  if CaseTable = 0 then;

  { Table 1, called with the caller's PS shifted by the caller's PS/4
    (one dword); a workspace of its own. }
  StartTable(1, $600, 1, 0);
  B(2); B($05); B(0); D($77);
  B(3); B($05); B(0); D(9);
  B(91);

  { Table 2 calls itself. }
  StartTable(2, $700, 0, 0);
  B(82); B(2);
  B(91);

  { Table 3 jumps to itself. }
  StartTable(3, $780, 0, 0);
  B(67); W(6);
  B(91);

  { Table 4 runs off the image. }
  StartTable(4, ImageBytes - 8, 0, 0);
  B(1); B($05);
end;

procedure RunAtomTests;
var
  Context: ^TAtomContext;
  Parameters: array[0..15] of LongWord;
  Index: LongInt;
  FormatRevision, ContentRevision: Byte;
  Size, Start: Word;
begin
  BuildImage;
  New(Context);
  FillChar(Context^, SizeOf(Context^), 0);
  Check(ParseAtomContext(Context^, @Image[0], ImageBytes), 'atom: the image parses');
  CheckNumber(Context^.CommandTable, $200, 'atom: the command table');
  CheckNumber(Context^.DataTable, $300, 'atom: the data table');
  CheckNumber(Context^.Iio[1], $A06, 'atom: IIO read method 1');
  CheckNumber(Context^.Iio[$81], $A0E, 'atom: IIO write method 81h');
  Check(AtomCommandHeader(Context^, 0, FormatRevision, ContentRevision) and (FormatRevision = 2) and
    (ContentRevision = 1), 'atom: the ASIC init table''s revisions');
  Check(AtomDataHeader(Context^, 4, Size, FormatRevision, ContentRevision, Start) and (Size = 32) and
    (FormatRevision = 3) and (Start = $900), 'atom: the firmware info''s header');
  Check(not AtomCommandHeader(Context^, 9, FormatRevision, ContentRevision), 'atom: no table 9');
  Context^.Card.ReadRegister := @ReadRegister;
  Context^.Card.WriteRegister := @WriteRegister;
  Context^.Card.Delay := @Delay;
  Context^.Card.Milliseconds := @Milliseconds;
  Context^.Card.Message := @Message;
  Context^.Scratch := @Scratch[0];
  Context^.ScratchBytes := SizeOf(Scratch);
  FillChar(Registers, SizeOf(Registers), 0);
  Registers[$11] := $AABBCCDD;
  Registers[$12] := $180;
  Registers[$13] := $FFFF0000;
  Registers[$50] := $CAFE0001;
  for Index := 0 to 15 do
    Parameters[Index] := 0;
  Parameters[8] := $FFFFFFFF;
  Delays := 0;
  Messages := 0;
  Check(ExecuteAtomTable(Context^, 0, @Parameters[0], 16) = AtomOk, 'atom: table 0 runs');
  CheckNumber(Registers[$10], $12345678, 'atom: MOVE to a whole register');
  CheckNumber(Registers[$11], $AABB55DD, 'atom: MOVE into a byte field keeps the rest');
  CheckNumber(Parameters[0], 1, 'atom: ADD to PS');
  CheckNumber(Parameters[1], $77, 'atom: a called table''s PS is shifted by the caller''s PS/4');
  CheckNumber(Parameters[2], 3, 'atom: the counted loop (COMPARE, JUMP_BELOW)');
  CheckNumber(Parameters[4], 2, 'atom: DIV''s remainder through WS 41h');
  CheckNumber(Parameters[5], $CAFE0001, 'atom: a read through IIO method 1');
  CheckNumber(Registers[$51], $BEEF, 'atom: a write through IIO method 81h (io_mode and FFh)');
  CheckNumber(Registers[$77], 0, 'atom: the indirect write does not reach the register itself');
  CheckNumber(Parameters[6], $11223344, 'atom: a data block''s dword (SETDATABLOCK, ID)');
  CheckNumber(Scratch[3], $FEEDF00D, 'atom: FB scratch at the window''s base');
  CheckNumber(Parameters[7], 200, 'atom: SWITCH to its second case');
  CheckNumber(Registers[$12], $380, 'atom: SHL on the whole value, the field put back');
  CheckNumber(Registers[$13], $FFFF0005, 'atom: MASK on a word field');
  CheckNumber(Parameters[8], 0, 'atom: CLEAR');
  CheckNumber(Parameters[9], 1, 'atom: MUL32''s upper dword');
  CheckNumber(Parameters[10], 0, 'atom: TEST and JUMP_EQUAL skipped the move');
  CheckNumber(Delays, 5, 'atom: the microsecond delay (after PROCESSDS skipped its bytes)');
  CheckNumber(Messages, 0, 'atom: nothing said');
  CheckNumber(Context^.Depth, 0, 'atom: the depth back to 0');
  CheckNumber(Context^.WorkspaceUsed, 0, 'atom: the workspaces given back');

  Check(ExecuteAtomTable(Context^, 2, @Parameters[0], 16) = AtomAborted, 'atom: a table calling itself aborts');
  CheckNumber(Context^.Depth, 0, 'atom: ... unwound');
  Clock := 0;
  Check(ExecuteAtomTable(Context^, 3, @Parameters[0], 16) = AtomAborted, 'atom: a loop for over 20 s aborts');
  Check((Clock > 20000) and (Clock < 30000), 'atom: ... after 20 s');
  Check(ExecuteAtomTable(Context^, 4, @Parameters[0], 16) = AtomAborted, 'atom: a table off the image aborts');
  Check(ExecuteAtomTable(Context^, 5, @Parameters[0], 16) = AtomNoTable, 'atom: no table 5');
  { amdgpu_atomfirmware_asic_init's and amdgpu_atom_asic_init's
    parameters (Navi 33's boot clocks: 500 MHz and 96 MHz, in 10 kHz). }
  Check(MakeAsicInitParameters(True, True, 50000, 9600, @Parameters[0], Index) and (Index = 18) and
    (Parameters[0] = 50000) and (Parameters[1] = 9600), 'atom: asic_init v2.1, fb_reset');
  Check(MakeAsicInitParameters(True, False, $1234567, 9600, @Parameters[0], Index) and
    (Parameters[0] = $234567) and (Parameters[1] = $20000000 or 9600), 'atom: 24-bit clocks, self refresh exit');
  Check(MakeAsicInitParameters(False, True, 50000, 9600, @Parameters[0], Index) and (Index = 16),
    'atom: the older ASIC init''s 16 dwords');
  Check(not MakeAsicInitParameters(False, True, 0, 9600, @Parameters[0], Index), 'atom: no engine clock, no init');
  CheckNumber(AtomScratchBytes(True, 1, $00100000, 64), 64 * 1024, 'atom: scratch from v2.1''s driver part');
  CheckNumber(AtomScratchBytes(True, 1, $80100000, 64), 20 * 1024, 'atom: not for the SR-IOV reservation');
  CheckNumber(AtomScratchBytes(True, 2, 0, 64), 20 * 1024, 'atom: v2.2 takes the default');
  CheckNumber(AtomScratchBytes(False, 0, 0, 0), 20 * 1024, 'atom: no table, the default');
  Image[0] := 0;
  Check(not ParseAtomContext(Context^, @Image[0], ImageBytes), 'atom: no signature, no context');
  Dispose(Context);
end;

end.
