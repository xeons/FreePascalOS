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
  A small C interface declared in Pascal, the way a library's flat cdecl
  interface is (make c-header-example-test): scripts/make-c-headers.py
  writes example.h from this unit's interface, ExampleLibrary exports the
  routines under their C names, and ExampleClient.c calls them through the
  header.
}
unit ExampleInterface;

{$mode objfpc}

interface

const
  ExampleVersion = 3;
  ExampleNameCapacity = 32;
  ExampleGreeting = 'hello from Pascal';
  { The flags of ExampleCreateCounter. }
  ExampleCounterCountDown = $01;
  ExampleCounterSaturate = LongWord(1) shl 31;

type
  { A counter the library keeps; C sees only the handle. }
  TExampleCounter = type Pointer;

  TExamplePoint = record
    X, Y: LongInt;
    Name: array[0..ExampleNameCapacity - 1] of Char;
  end;
  PExamplePoint = ^TExamplePoint;

  { Called for each value ExampleVisitValues goes through; False stops. }
  TExampleVisitor = function(Value: Int64; Context: Pointer): Boolean; cdecl;

{ A counter starting at Start (with ExampleCounter* Flags). }
function ExampleCreateCounter(Start: Int64; Flags: LongWord): TExampleCounter; cdecl;
procedure ExampleDestroyCounter(Counter: TExampleCounter); cdecl;
{ Adds Step (subtracts it, with ExampleCounterCountDown) and returns the
  new value. }
function ExampleStep(Counter: TExampleCounter; Step: LongInt): Int64; cdecl;
{ Sum := First + Second, field by field, its name First's; returns the
  sum's X. }
function ExampleAddPoints(constref First, Second: TExamplePoint; out Sum: TExamplePoint): LongInt; cdecl;
{ Calls Visitor with 1 .. Limit until it returns False; returns how many
  values it was given. }
function ExampleVisitValues(Limit: Int64; Visitor: TExampleVisitor; Context: Pointer): Int64; cdecl;
{ Copies ExampleGreeting into Buffer (Capacity bytes, ended by a zero). }
procedure ExampleGreet(Buffer: PChar; Capacity: SizeUInt); cdecl;

implementation

type
  TCounterState = record
    Value: Int64;
    Flags: LongWord;
  end;
  PCounterState = ^TCounterState;

function ExampleCreateCounter(Start: Int64; Flags: LongWord): TExampleCounter; cdecl;
var
  State: PCounterState;
begin
  New(State);
  State^.Value := Start;
  State^.Flags := Flags;
  Result := TExampleCounter(State);
end;

procedure ExampleDestroyCounter(Counter: TExampleCounter); cdecl;
begin
  Dispose(PCounterState(Counter));
end;

function ExampleStep(Counter: TExampleCounter; Step: LongInt): Int64; cdecl;
var
  State: PCounterState;
begin
  State := PCounterState(Counter);
  if State^.Flags and ExampleCounterCountDown <> 0 then
    Dec(State^.Value, Step)
  else
    Inc(State^.Value, Step);
  Result := State^.Value;
end;

function ExampleAddPoints(constref First, Second: TExamplePoint; out Sum: TExamplePoint): LongInt; cdecl;
begin
  Sum := First;
  Sum.X := First.X + Second.X;
  Sum.Y := First.Y + Second.Y;
  Result := Sum.X;
end;

function ExampleVisitValues(Limit: Int64; Visitor: TExampleVisitor; Context: Pointer): Int64; cdecl;
var
  Value: Int64;
begin
  Result := 0;
  Value := 1;
  while Value <= Limit do
  begin
    Inc(Result);
    if not Visitor(Value, Context) then
      Exit;
    Inc(Value);
  end;
end;

procedure ExampleGreet(Buffer: PChar; Capacity: SizeUInt); cdecl;
var
  Count: SizeUInt;
begin
  if Capacity = 0 then
    Exit;
  Count := Length(ExampleGreeting);
  if Count > Capacity - 1 then
    Count := Capacity - 1;
  Move(PChar(ExampleGreeting)^, Buffer^, Count);
  Buffer[Count] := #0;
end;

end.
