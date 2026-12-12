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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}


{
  Regular expressions: a syntax tree (Js.RegExpNodes) to the matcher's
  program (Js.RegExpProgram).

  A lookbehind's body is compiled to match backwards: its terms in
  reverse order, each reading the character before the position.
  Counted repetition keeps a counter per quantifier; the body of a loop
  that matched the empty string ends the loop (no endless loops). A
  quantified single character (a literal, a class or the dot) reading
  forwards is one instruction: it never matches empty and has no
  captures to reset, so the matcher runs it as a plain loop. ?, * and +
  of a body that cannot match the empty string are splits and jumps,
  without the counter and the empty-iteration check.

  A character under the i flag is compared by its canonical case only
  when it has another case; otherwise it is an exact comparison (which
  the search's literal prefix can use).
}
unit Js.RegExpCodeGenerator;

{$mode objfpc}{$H+}

interface

uses
  Js.RegExpNodes,
  Js.RegExpProgram;

{ Appends the code of the whole pattern (with the match's start and end
  saved) to Target. }
procedure GenerateProgram(Root: TRxNode; Target: TRxProgram);

implementation

uses
  Js.UnicodeProperties;

type
  TRxCodeGenerator = class
  private
    FProgram: TRxProgram;
    FUnicode: Boolean;
    procedure Emit(Value: LongInt);
    procedure CharacterInstruction(Node: TRxNode; out Instruction, Operand: LongInt);
    function SingleCharacterAtom(Node: TRxNode; out Atom, Operand: LongInt): Boolean;
    function GenerateCharacterRepeat(Node: TRxNode): Boolean;
    procedure EmitCaptureReset(Body: TRxNode);
    function GenerateSimpleLoop(Node: TRxNode; Direction: Integer): Boolean;
    procedure GenerateRepeat(Node: TRxNode; Direction: Integer);
    procedure GenerateAlternation(Node: TRxNode; Direction: Integer);
    procedure Generate(Node: TRxNode; Direction: Integer);
  public
    constructor Create(Target: TRxProgram);
  end;

function GroupsIn(Node: TRxNode; out First, Last: Integer): Boolean;
var
  Index, ChildFirst, ChildLast: Integer;
begin
  First := MaxInt;
  Last := -1;
  if (Node.Kind = rnGroup) and (Node.Group > 0) then
  begin
    First := Node.Group;
    Last := Node.Group;
  end;
  for Index := 0 to High(Node.Children) do
    if GroupsIn(Node.Children[Index], ChildFirst, ChildLast) then
    begin
      if ChildFirst < First then
        First := ChildFirst;
      if ChildLast > Last then
        Last := ChildLast;
    end;
  Result := Last >= 0;
end;

{ Whether the node might match the empty string (assertions and back
  references count as might). }
function MayMatchEmpty(Node: TRxNode): Boolean;
var
  Index: Integer;
begin
  case Node.Kind of
    rnChar, rnAny, rnClass:
      Result := False;
    rnSequence:
      begin
        for Index := 0 to High(Node.Children) do
          if not MayMatchEmpty(Node.Children[Index]) then
            Exit(False);
        Result := True;
      end;
    rnAlternation:
      begin
        for Index := 0 to High(Node.Children) do
          if MayMatchEmpty(Node.Children[Index]) then
            Exit(True);
        Result := False;
      end;
    rnGroup:
      Result := (Length(Node.Children) = 0) or MayMatchEmpty(Node.Children[0]);
    rnRepeat:
      Result := (Node.Minimum = 0) or MayMatchEmpty(Node.Children[0]);
  else
    Result := True;
  end;
end;

constructor TRxCodeGenerator.Create(Target: TRxProgram);
begin
  inherited Create;
  FProgram := Target;
  FUnicode := Target.Unicode;
end;

procedure TRxCodeGenerator.Emit(Value: LongInt);
var
  Count: Integer;
begin
  Count := Length(FProgram.Code);
  SetLength(FProgram.Code, Count + 1);
  FProgram.Code[Count] := Value;
end;

procedure TRxCodeGenerator.CharacterInstruction(Node: TRxNode; out Instruction, Operand: LongInt);
begin
  if Node.IgnoreCase and HasCaseVariants(Node.Code, FUnicode) then
  begin
    Instruction := RxCharIgnoringCase;
    Operand := LongInt(CanonicalizeCase(Node.Code, FUnicode));
  end
  else
  begin
    Instruction := RxChar;
    Operand := LongInt(Node.Code);
  end;
end;

{ The single character a node matches (through non-capturing groups):
  its instruction and operand. }
function TRxCodeGenerator.SingleCharacterAtom(Node: TRxNode; out Atom, Operand: LongInt): Boolean;
begin
  while (Node.Kind = rnGroup) and (Node.Group <= 0) and (Length(Node.Children) = 1) do
    Node := Node.Children[0];
  Result := True;
  case Node.Kind of
    rnChar:
      CharacterInstruction(Node, Atom, Operand);
    rnAny:
      begin
        Atom := RxAny;
        Operand := Ord(Node.DotAll);
      end;
    rnClass:
      begin
        Atom := RxClass;
        Operand := Node.ClassIndex;
      end;
  else
    Result := False;
  end;
end;

{ A quantified single character reading forwards as one instruction;
  False for any other quantifier. }
function TRxCodeGenerator.GenerateCharacterRepeat(Node: TRxNode): Boolean;
var
  Atom, Operand: LongInt;
begin
  Result := SingleCharacterAtom(Node.Children[0], Atom, Operand);
  if not Result then
    Exit;
  Emit(RxCharRepeat);
  Emit(Atom);
  Emit(Operand);
  Emit(Node.Minimum);
  Emit(Node.Maximum);
  Emit(Ord(Node.Greedy));
end;

procedure TRxCodeGenerator.EmitCaptureReset(Body: TRxNode);
var
  First, Last: Integer;
begin
  if GroupsIn(Body, First, Last) then
  begin
    Emit(RxResetCaptures);
    Emit(First);
    Emit(Last);
  end;
end;

{ ?, * and + of a body that cannot match the empty string, as splits
  and jumps: no iteration can be empty, so the loop needs no counter
  and no empty check. False for any other quantifier. }
function TRxCodeGenerator.GenerateSimpleLoop(Node: TRxNode; Direction: Integer): Boolean;
var
  Body: TRxNode;
  Head, SplitAt: Integer;
begin
  Body := Node.Children[0];
  Result := (Node.Minimum <= 1) and ((Node.Maximum = -1) or ((Node.Minimum = 0) and (Node.Maximum = 1))) and
    not MayMatchEmpty(Body);
  if not Result then
    Exit;
  Head := Length(FProgram.Code);
  if Node.Minimum = 1 then
  begin
    { body, then another iteration or on }
    EmitCaptureReset(Body);
    Generate(Body, Direction);
    SplitAt := Length(FProgram.Code);
    Emit(RxSplit);
    if Node.Greedy then
    begin
      Emit(Head);
      Emit(SplitAt + 3);
    end
    else
    begin
      Emit(SplitAt + 3);
      Emit(Head);
    end;
    Exit;
  end;
  { a choice between an iteration and on (back to it after one for *) }
  Emit(RxSplit);
  Emit(0);
  Emit(0);
  EmitCaptureReset(Body);
  Generate(Body, Direction);
  if Node.Maximum = -1 then
  begin
    Emit(RxJump);
    Emit(Head);
  end;
  if Node.Greedy then
  begin
    FProgram.Code[Head + 1] := Head + 3;
    FProgram.Code[Head + 2] := Length(FProgram.Code);
  end
  else
  begin
    FProgram.Code[Head + 1] := Length(FProgram.Code);
    FProgram.Code[Head + 2] := Head + 3;
  end;
end;

procedure TRxCodeGenerator.GenerateRepeat(Node: TRxNode; Direction: Integer);
var
  Counter, PositionRegister, LoopHead, ExitPatch: Integer;
begin
  if (Node.Minimum = 1) and (Node.Maximum = 1) then
  begin
    Generate(Node.Children[0], Direction);
    Exit;
  end;
  if Node.Maximum = 0 then
    Exit;
  if (Direction = ForwardDirection) and GenerateCharacterRepeat(Node) then
    Exit;
  if GenerateSimpleLoop(Node, Direction) then
    Exit;
  Counter := FProgram.CounterCount;
  Inc(FProgram.CounterCount);
  PositionRegister := FProgram.PositionRegisterCount;
  Inc(FProgram.PositionRegisterCount);
  Emit(RxRepeatStart);
  Emit(Counter);
  LoopHead := Length(FProgram.Code);
  Emit(RxRepeatLoop);
  Emit(Counter);
  Emit(Node.Minimum);
  Emit(Node.Maximum);
  Emit(Ord(Node.Greedy));
  ExitPatch := Length(FProgram.Code);
  Emit(0);
  Emit(RxSavePosition);
  Emit(PositionRegister);
  EmitCaptureReset(Node.Children[0]);
  Generate(Node.Children[0], Direction);
  Emit(RxRepeatEnd);
  Emit(Counter);
  Emit(PositionRegister);
  Emit(LoopHead);
  FProgram.Code[ExitPatch] := Length(FProgram.Code);
end;

procedure TRxCodeGenerator.GenerateAlternation(Node: TRxNode; Direction: Integer);
var
  Index, SplitAt: Integer;
  Patches: array of Integer;
begin
  Patches := nil;
  for Index := 0 to High(Node.Children) do
  begin
    if Index < High(Node.Children) then
    begin
      Emit(RxSplit);
      SplitAt := Length(FProgram.Code);
      Emit(SplitAt + 2);
      Emit(0);
      Generate(Node.Children[Index], Direction);
      Emit(RxJump);
      SetLength(Patches, Length(Patches) + 1);
      Patches[High(Patches)] := Length(FProgram.Code);
      Emit(0);
      FProgram.Code[SplitAt + 1] := Length(FProgram.Code);
    end
    else
      Generate(Node.Children[Index], Direction);
  end;
  for Index := 0 to High(Patches) do
    FProgram.Code[Patches[Index]] := Length(FProgram.Code);
end;

procedure TRxCodeGenerator.Generate(Node: TRxNode; Direction: Integer);
var
  Index, JumpAt, First, Last: Integer;
  Instruction, Operand: LongInt;
begin
  case Node.Kind of
    rnEmpty: ;
    rnChar:
      begin
        CharacterInstruction(Node, Instruction, Operand);
        Emit(Instruction);
        Emit(Direction);
        Emit(Operand);
      end;
    rnAny:
      begin
        Emit(RxAny);
        Emit(Direction);
        Emit(Ord(Node.DotAll));
      end;
    rnClass:
      begin
        Emit(RxClass);
        Emit(Direction);
        Emit(Node.ClassIndex);
      end;
    rnSequence:
      if Direction = ForwardDirection then
        for Index := 0 to High(Node.Children) do
          Generate(Node.Children[Index], Direction)
      else
        for Index := High(Node.Children) downto 0 do
          Generate(Node.Children[Index], Direction);
    rnAlternation:
      GenerateAlternation(Node, Direction);
    rnGroup:
      begin
        if Node.Group > 0 then
        begin
          Emit(RxSave);
          if Direction = ForwardDirection then
            Emit(Node.Group * 2)
          else
            Emit(Node.Group * 2 + 1);
        end;
        Generate(Node.Children[0], Direction);
        if Node.Group > 0 then
        begin
          Emit(RxSave);
          if Direction = ForwardDirection then
            Emit(Node.Group * 2 + 1)
          else
            Emit(Node.Group * 2);
        end;
      end;
    rnRepeat:
      GenerateRepeat(Node, Direction);
    rnLineStart:
      begin
        Emit(RxLineStart);
        Emit(Ord(Node.Multiline));
      end;
    rnLineEnd:
      begin
        Emit(RxLineEnd);
        Emit(Ord(Node.Multiline));
      end;
    rnWordBoundary:
      begin
        Emit(RxWordBoundary);
        Emit(Ord(Node.Negated));
        Emit(Ord(Node.IgnoreCase and FUnicode));
      end;
    rnBackReference:
      begin
        Emit(RxBackReference);
        Emit(Direction);
        Emit(Node.Group);
        Emit(Ord(Node.IgnoreCase));
      end;
    rnNamedBackReference:
      begin
        First := MaxInt;
        Last := -1;
        for Index := 0 to High(FProgram.GroupNames) do
          if FProgram.GroupNames[Index].Name = Node.Name then
          begin
            if FProgram.GroupNames[Index].Group < First then
              First := FProgram.GroupNames[Index].Group;
            if FProgram.GroupNames[Index].Group > Last then
              Last := FProgram.GroupNames[Index].Group;
          end;
        Emit(RxNamedBackReference);
        Emit(Direction);
        Emit(First);
        Emit(Last);
        Emit(Ord(Node.IgnoreCase));
      end;
    rnLook:
      begin
        Emit(RxLook);
        Emit(Node.LookKind);
        JumpAt := Length(FProgram.Code);
        Emit(0);
        if Node.LookKind >= 2 then
          Generate(Node.Children[0], BackwardDirection)
        else
          Generate(Node.Children[0], ForwardDirection);
        Emit(RxMatch);
        FProgram.Code[JumpAt] := Length(FProgram.Code);
      end;
  end;
end;

procedure GenerateProgram(Root: TRxNode; Target: TRxProgram);
var
  Generator: TRxCodeGenerator;
begin
  Generator := TRxCodeGenerator.Create(Target);
  try
    Generator.Emit(RxSave);
    Generator.Emit(0);
    Generator.Generate(Root, ForwardDirection);
    Generator.Emit(RxSave);
    Generator.Emit(1);
    Generator.Emit(RxMatch);
  finally
    Generator.Free;
  end;
end;

end.
