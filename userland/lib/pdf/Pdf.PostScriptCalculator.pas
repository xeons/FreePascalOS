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
  Type 4 functions' PostScript calculator (ISO 32000-1, 7.10.5): a
  program in braces of numbers and operators, compiled into a flat list
  of instructions where if and ifelse become jumps.

  The operators: arithmetic (abs add atan ceiling cos cvi cvr div exp
  floor idiv ln log mod mul neg round sin sqrt sub truncate), relational,
  boolean and bitwise ones (and bitshift eq false ge gt le lt ne not or
  true xor), conditionals (if ifelse) and the stack (copy dup exch index
  pop roll). Booleans are 1 and 0 on the stack. Angles are degrees.

  Running stops at the end, or on a stack overflow or underflow (the
  outputs are then what is on the stack, missing ones 0).
}
unit Pdf.PostScriptCalculator;

{$mode objfpc}
{$H+}

interface

type
  TCalculatorOperation = (OperationPush, OperationJump, OperationJumpIfFalse,
    OperationAbs, OperationAdd, OperationAtan, OperationCeiling, OperationCos, OperationCvi, OperationCvr,
    OperationDiv, OperationExp, OperationFloor, OperationIdiv, OperationLn, OperationLog, OperationMod,
    OperationMul, OperationNeg, OperationRound, OperationSin, OperationSqrt, OperationSub, OperationTruncate,
    OperationAnd, OperationBitshift, OperationEq, OperationFalse, OperationGe, OperationGt, OperationLe,
    OperationLt, OperationNe, OperationNot, OperationOr, OperationTrue, OperationXor,
    OperationCopy, OperationDup, OperationExch, OperationIndex, OperationPop, OperationRoll);

  TCalculatorInstruction = record
    Operation: TCalculatorOperation;
    { A number to push, or where a jump goes. }
    Operand: Double;
  end;

  TCalculatorProgram = array of TCalculatorInstruction;

function CompileCalculator(const Text: RawByteString; out Code: TCalculatorProgram): Boolean;
procedure RunCalculator(const Code: TCalculatorProgram; const Inputs: array of Double; InputCount: LongInt;
  var Outputs: array of Double; OutputCount: LongInt);

implementation

uses
  SysUtils,
  Math,
  Pdf.Lexer;

const
  StackSize = 100;
  MaximumInstructions = 65536;
  OperatorNames: array[OperationAbs..OperationRoll] of string = ('abs', 'add', 'atan', 'ceiling', 'cos', 'cvi',
    'cvr', 'div', 'exp', 'floor', 'idiv', 'ln', 'log', 'mod', 'mul', 'neg', 'round', 'sin', 'sqrt', 'sub',
    'truncate', 'and', 'bitshift', 'eq', 'false', 'ge', 'gt', 'le', 'lt', 'ne', 'not', 'or', 'true', 'xor', 'copy',
    'dup', 'exch', 'index', 'pop', 'roll');

type
  TCompiler = record
    Lexer: TPdfLexer;
    Code: TCalculatorProgram;
    Count: LongInt;
    Failed: Boolean;
  end;

procedure Emit(var Compiler: TCompiler; Operation: TCalculatorOperation; Operand: Double);
begin
  if Compiler.Count >= MaximumInstructions then
  begin
    Compiler.Failed := True;
    Exit;
  end;
  if Compiler.Count >= Length(Compiler.Code) then
    SetLength(Compiler.Code, Length(Compiler.Code) * 2 + 16);
  Compiler.Code[Compiler.Count].Operation := Operation;
  Compiler.Code[Compiler.Count].Operand := Operand;
  Inc(Compiler.Count);
end;

{ The instructions of one braced procedure, after its opening brace. }
procedure CompileProcedure(var Compiler: TCompiler; Depth: LongInt);
var
  Token: TPdfToken;
  Operation: TCalculatorOperation;
  Found: Boolean;
  FirstStart, FirstJump, SecondStart, SecondJump: LongInt;
  Next: TPdfToken;
  Saved: TPdfLexer;
begin
  if Depth > 64 then
  begin
    Compiler.Failed := True;
    Exit;
  end;
  while not Compiler.Failed and NextToken(Compiler.Lexer, Token) do
  begin
    case Token.Kind of
      TokenInteger, TokenReal:
        Emit(Compiler, OperationPush, Token.Number);
      TokenBraceClose:
        Exit;
      TokenBraceOpen:
        begin
          { A procedure and "if", or two procedures and "ifelse". }
          FirstJump := Compiler.Count;
          Emit(Compiler, OperationJumpIfFalse, 0);
          FirstStart := Compiler.Count;
          CompileProcedure(Compiler, Depth + 1);
          Saved := Compiler.Lexer;
          if NextToken(Compiler.Lexer, Next) and (Next.Kind = TokenBraceOpen) then
          begin
            SecondJump := Compiler.Count;
            Emit(Compiler, OperationJump, 0);
            SecondStart := Compiler.Count;
            CompileProcedure(Compiler, Depth + 1);
            if not NextToken(Compiler.Lexer, Next) or (Next.Kind <> TokenKeyword) or (Next.Text <> 'ifelse') then
            begin
              Compiler.Failed := True;
              Exit;
            end;
            if Compiler.Failed then
              Exit;
            Compiler.Code[FirstJump].Operand := SecondStart;
            Compiler.Code[SecondJump].Operand := Compiler.Count;
          end
          else if (Next.Kind = TokenKeyword) and (Next.Text = 'if') then
          begin
            if Compiler.Failed then
              Exit;
            Compiler.Code[FirstJump].Operand := Compiler.Count;
          end
          else
          begin
            Compiler.Lexer := Saved;
            Compiler.Failed := True;
            Exit;
          end;
          if FirstStart < 0 then
            Compiler.Failed := True;
        end;
      TokenKeyword:
        begin
          Found := False;
          for Operation := Low(OperatorNames) to High(OperatorNames) do
            if OperatorNames[Operation] = Token.Text then
            begin
              Emit(Compiler, Operation, 0);
              Found := True;
              Break;
            end;
          if not Found then
            Compiler.Failed := True;
        end;
    else
      Compiler.Failed := True;
    end;
  end;
end;

function CompileCalculator(const Text: RawByteString; out Code: TCalculatorProgram): Boolean;
var
  Compiler: TCompiler;
  Token: TPdfToken;
begin
  Code := nil;
  StartLexer(Compiler.Lexer, PByte(PAnsiChar(Text)), Length(Text));
  Compiler.Code := nil;
  Compiler.Count := 0;
  Compiler.Failed := False;
  if not NextToken(Compiler.Lexer, Token) or (Token.Kind <> TokenBraceOpen) then
    Exit(False);
  CompileProcedure(Compiler, 0);
  SetLength(Compiler.Code, Compiler.Count);
  Code := Compiler.Code;
  Result := not Compiler.Failed;
end;

procedure RunCalculator(const Code: TCalculatorProgram; const Inputs: array of Double; InputCount: LongInt;
  var Outputs: array of Double; OutputCount: LongInt);
var
  Stack: array[0..StackSize - 1] of Double;
  Top, Position, Steps, Index, Count, Shift: LongInt;
  A, B: Double;
  Swap: Double;
  Window: array[0..StackSize - 1] of Double;

  function Pop: Double;
  begin
    if Top > 0 then
    begin
      Dec(Top);
      Result := Stack[Top];
    end
    else
      Result := 0;
  end;

  procedure Push(Value: Double);
  begin
    if IsNan(Value) or IsInfinite(Value) then
      Value := 0;
    if Top < StackSize then
    begin
      Stack[Top] := Value;
      Inc(Top);
    end;
  end;

  function Truth(Value: Boolean): Double;
  begin
    if Value then
      Result := 1
    else
      Result := 0;
  end;

  function AsInteger(Value: Double): Int64;
  begin
    if Value > 2147483647 then
      Result := 2147483647
    else if Value < -2147483648 then
      Result := -2147483648
    else
      Result := Trunc(Value);
  end;

begin
  Top := 0;
  for Index := 0 to InputCount - 1 do
    Push(Inputs[Index]);
  Position := 0;
  Steps := 0;
  while (Position >= 0) and (Position < Length(Code)) and (Steps < 1000000) do
  begin
    Inc(Steps);
    with Code[Position] do
    begin
      Inc(Position);
      case Operation of
        OperationPush: Push(Operand);
        OperationJump: Position := Trunc(Operand);
        OperationJumpIfFalse: if Pop = 0 then Position := Trunc(Operand);
        OperationAbs: Push(Abs(Pop));
        OperationAdd: begin B := Pop; A := Pop; Push(A + B); end;
        OperationAtan:
          begin
            B := Pop;
            A := Pop;
            A := RadToDeg(ArcTan2(A, B));
            if A < 0 then
              A := A + 360;
            Push(A);
          end;
        OperationCeiling: Push(Ceil(Pop));
        OperationCos: Push(Cos(DegToRad(Pop)));
        OperationCvi: Push(AsInteger(Pop));
        OperationCvr: ;
        OperationDiv: begin B := Pop; A := Pop; if B <> 0 then Push(A / B) else Push(0); end;
        OperationExp:
          begin
            B := Pop;
            A := Pop;
            if (A < 0) and (Frac(B) <> 0) then
              Push(0)
            else if (A = 0) and (B < 0) then
              Push(0)
            else
              Push(Power(A, B));
          end;
        OperationFloor: Push(Floor(Pop));
        OperationIdiv:
          begin
            B := Pop;
            A := Pop;
            if AsInteger(B) <> 0 then
              Push(AsInteger(A) div AsInteger(B))
            else
              Push(0);
          end;
        OperationLn: begin A := Pop; if A > 0 then Push(Ln(A)) else Push(0); end;
        OperationLog: begin A := Pop; if A > 0 then Push(Log10(A)) else Push(0); end;
        OperationMod:
          begin
            B := Pop;
            A := Pop;
            if AsInteger(B) <> 0 then
              Push(AsInteger(A) mod AsInteger(B))
            else
              Push(0);
          end;
        OperationMul: begin B := Pop; A := Pop; Push(A * B); end;
        OperationNeg: Push(-Pop);
        OperationRound: Push(Floor(Pop + 0.5));
        OperationSin: Push(Sin(DegToRad(Pop)));
        OperationSqrt: begin A := Pop; if A >= 0 then Push(Sqrt(A)) else Push(0); end;
        OperationSub: begin B := Pop; A := Pop; Push(A - B); end;
        OperationTruncate: Push(Trunc(Pop));
        OperationAnd: begin B := Pop; A := Pop; Push(AsInteger(A) and AsInteger(B)); end;
        OperationBitshift:
          begin
            Shift := AsInteger(Pop);
            A := Pop;
            if (Shift > 0) and (Shift < 32) then
              Push(AsInteger(A) shl Shift)
            else if (Shift < 0) and (Shift > -32) then
              Push(AsInteger(A) shr (-Shift))
            else
              Push(AsInteger(A));
          end;
        OperationEq: begin B := Pop; A := Pop; Push(Truth(A = B)); end;
        OperationFalse: Push(0);
        OperationGe: begin B := Pop; A := Pop; Push(Truth(A >= B)); end;
        OperationGt: begin B := Pop; A := Pop; Push(Truth(A > B)); end;
        OperationLe: begin B := Pop; A := Pop; Push(Truth(A <= B)); end;
        OperationLt: begin B := Pop; A := Pop; Push(Truth(A < B)); end;
        OperationNe: begin B := Pop; A := Pop; Push(Truth(A <> B)); end;
        OperationNot:
          begin
            A := Pop;
            if (A = 0) or (A = 1) then
              Push(1 - A)
            else
              Push(not AsInteger(A));
          end;
        OperationOr: begin B := Pop; A := Pop; Push(AsInteger(A) or AsInteger(B)); end;
        OperationTrue: Push(1);
        OperationXor: begin B := Pop; A := Pop; Push(AsInteger(A) xor AsInteger(B)); end;
        OperationCopy:
          begin
            Count := AsInteger(Pop);
            if (Count > 0) and (Count <= Top) and (Top + Count <= StackSize) then
              for Index := 0 to Count - 1 do
                Push(Stack[Top - Count]);
          end;
        OperationDup: if Top > 0 then Push(Stack[Top - 1]);
        OperationExch:
          if Top >= 2 then
          begin
            Swap := Stack[Top - 1];
            Stack[Top - 1] := Stack[Top - 2];
            Stack[Top - 2] := Swap;
          end;
        OperationIndex:
          begin
            Index := AsInteger(Pop);
            if (Index >= 0) and (Index < Top) then
              Push(Stack[Top - 1 - Index])
            else
              Push(0);
          end;
        OperationPop: Pop;
        OperationRoll:
          begin
            Shift := AsInteger(Pop);
            Count := AsInteger(Pop);
            if (Count > 0) and (Count <= Top) then
            begin
              Shift := ((Shift mod Count) + Count) mod Count;
              for Index := 0 to Count - 1 do
                Window[(Index + Shift) mod Count] := Stack[Top - Count + Index];
              for Index := 0 to Count - 1 do
                Stack[Top - Count + Index] := Window[Index];
            end;
          end;
      end;
    end;
  end;
  { The outputs are the top OutputCount values, deepest first. }
  for Index := OutputCount - 1 downto 0 do
    Outputs[Index] := Pop;
end;

end.
