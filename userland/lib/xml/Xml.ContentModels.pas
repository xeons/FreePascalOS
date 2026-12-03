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
  Element content models: the content particles of an element type
  declaration (names, sequences and choices, each once, optional (?),
  repeated (*) or at least once (+)) and the automaton a validator
  matches an element's children against.

  The automaton is Glushkov's: one position per name in the model,
  with first, last and follow sets. A state is a set of positions, so
  models that are not deterministic (which XML only asks of documents
  "for compatibility") are matched correctly too, child by child as
  the children arrive, which the pull reader needs.
}
unit Xml.ContentModels;

{$mode objfpc}
{$H+}

interface

uses
  Xml.Errors;

const
  { Follow set entries a model may need (its size squared, at worst). }
  MaximumFollowEntries = 4 * 1024 * 1024;

type
  TXmlOccurrence = (occOnce, occOptional, occZeroOrMore, occOneOrMore);
  TXmlParticleKind = (pkName, pkSequence, pkChoice);

  TXmlContentParticle = class
  private
    FChildren: array of TXmlContentParticle;
    function GetChild(Index: Integer): TXmlContentParticle;
  public
    Kind: TXmlParticleKind;
    Name: string;
    Occurrence: TXmlOccurrence;
    constructor Create(AKind: TXmlParticleKind; const AName: string = '');
    destructor Destroy; override;
    procedure AddChild(Child: TXmlContentParticle);
    function ChildCount: Integer;
    { The particle in DTD syntax. }
    function Describe: string;
    property Children[Index: Integer]: TXmlContentParticle read GetChild;
  end;

  TXmlPositionSet = array of Integer;

  { Where a match stands: before the first child, or after the
    positions in Positions; Failed once a child did not fit. }
  TXmlContentState = record
    AtStart, Failed: Boolean;
    Positions: TXmlPositionSet;
  end;

  TXmlContentAutomaton = class
  private
    FNames: array of string;
    FFollow: array of TXmlPositionSet;
    FFirst, FLast: TXmlPositionSet;
    FNullable: Boolean;
    FIsLast: array of Boolean;
    FMarks: array of LongWord;
    FMarkGeneration: LongWord;
    FFollowEntries: Int64;
    function Unique(const Positions: TXmlPositionSet): TXmlPositionSet;
    procedure Build(Particle: TXmlContentParticle; out Nullable: Boolean; out First, Last: TXmlPositionSet);
  public
    { Raises EXmlError (xeLimit) for a model too big to match. }
    constructor Create(Root: TXmlContentParticle);
    function Start: TXmlContentState;
    { Moves State over a child element named Name; False (and State
      failed) when the model has no place for it. }
    function Step(var State: TXmlContentState; const Name: string): Boolean;
    { The content may end here. }
    function Accepts(const State: TXmlContentState): Boolean;
    { The names that could come next, for messages. }
    function Expected(const State: TXmlContentState): string;
  end;

implementation

{ Positions are unique per name in the model, so first and last sets
  never share one; follow sets may get one twice and are made unique
  once built. }
procedure AddPositions(var Target: TXmlPositionSet; const Source: TXmlPositionSet);
var
  Start, Index: Integer;
begin
  if Source = nil then
    Exit;
  Start := Length(Target);
  SetLength(Target, Start + Length(Source));
  for Index := 0 to High(Source) do
    Target[Start + Index] := Source[Index];
end;

constructor TXmlContentParticle.Create(AKind: TXmlParticleKind; const AName: string);
begin
  inherited Create;
  Kind := AKind;
  Name := AName;
end;

destructor TXmlContentParticle.Destroy;
var
  Index: Integer;
begin
  for Index := 0 to High(FChildren) do
    FChildren[Index].Free;
  inherited Destroy;
end;

function TXmlContentParticle.GetChild(Index: Integer): TXmlContentParticle;
begin
  Result := FChildren[Index];
end;

procedure TXmlContentParticle.AddChild(Child: TXmlContentParticle);
begin
  SetLength(FChildren, Length(FChildren) + 1);
  FChildren[High(FChildren)] := Child;
end;

function TXmlContentParticle.ChildCount: Integer;
begin
  Result := Length(FChildren);
end;

function TXmlContentParticle.Describe: string;
const
  Suffixes: array[TXmlOccurrence] of string = ('', '?', '*', '+');
var
  Index: Integer;
  Separator: string;
begin
  if Kind = pkName then
    Result := Name
  else
  begin
    if Kind = pkSequence then
      Separator := ','
    else
      Separator := '|';
    Result := '(';
    for Index := 0 to High(FChildren) do
    begin
      if Index > 0 then
        Result := Result + Separator;
      Result := Result + FChildren[Index].Describe;
    end;
    Result := Result + ')';
  end;
  Result := Result + Suffixes[Occurrence];
end;

constructor TXmlContentAutomaton.Create(Root: TXmlContentParticle);
var
  Index: Integer;
begin
  inherited Create;
  Build(Root, FNullable, FFirst, FLast);
  SetLength(FMarks, Length(FNames));
  for Index := 0 to High(FFollow) do
    FFollow[Index] := Unique(FFollow[Index]);
  SetLength(FIsLast, Length(FNames));
  for Index := 0 to High(FLast) do
    FIsLast[FLast[Index]] := True;
end;

function TXmlContentAutomaton.Unique(const Positions: TXmlPositionSet): TXmlPositionSet;
var
  Index, Count: Integer;
begin
  Inc(FMarkGeneration);
  Result := nil;
  SetLength(Result, Length(Positions));
  Count := 0;
  for Index := 0 to High(Positions) do
    if FMarks[Positions[Index]] <> FMarkGeneration then
    begin
      FMarks[Positions[Index]] := FMarkGeneration;
      Result[Count] := Positions[Index];
      Inc(Count);
    end;
  SetLength(Result, Count);
end;

procedure TXmlContentAutomaton.Build(Particle: TXmlContentParticle; out Nullable: Boolean;
  out First, Last: TXmlPositionSet);
var
  Index, Position, Later: Integer;
  ChildNullable: array of Boolean;
  ChildFirst, ChildLast: array of TXmlPositionSet;
  AllNullable: Boolean;
begin
  First := nil;
  Last := nil;
  if Particle.Kind = pkName then
  begin
    Position := Length(FNames);
    SetLength(FNames, Position + 1);
    SetLength(FFollow, Position + 1);
    FNames[Position] := Particle.Name;
    Nullable := False;
    SetLength(First, 1);
    First[0] := Position;
    SetLength(Last, 1);
    Last[0] := Position;
  end
  else
  begin
    SetLength(ChildNullable, Particle.ChildCount);
    SetLength(ChildFirst, Particle.ChildCount);
    SetLength(ChildLast, Particle.ChildCount);
    for Index := 0 to Particle.ChildCount - 1 do
      Build(Particle.Children[Index], ChildNullable[Index], ChildFirst[Index], ChildLast[Index]);
    if Particle.Kind = pkChoice then
    begin
      Nullable := Particle.ChildCount = 0;
      for Index := 0 to Particle.ChildCount - 1 do
      begin
        Nullable := Nullable or ChildNullable[Index];
        AddPositions(First, ChildFirst[Index]);
        AddPositions(Last, ChildLast[Index]);
      end;
    end
    else
    begin
      AllNullable := True;
      for Index := 0 to Particle.ChildCount - 1 do
      begin
        if AllNullable then
          AddPositions(First, ChildFirst[Index]);
        AllNullable := AllNullable and ChildNullable[Index];
      end;
      Nullable := AllNullable;
      for Index := Particle.ChildCount - 1 downto 0 do
      begin
        AddPositions(Last, ChildLast[Index]);
        if not ChildNullable[Index] then
          Break;
      end;
      { What follows the last positions of each child: the first
        positions of the children after it, up to one not nullable. }
      for Index := 0 to Particle.ChildCount - 2 do
        for Later := Index + 1 to Particle.ChildCount - 1 do
        begin
          for Position := 0 to High(ChildLast[Index]) do
          begin
            AddPositions(FFollow[ChildLast[Index][Position]], ChildFirst[Later]);
            Inc(FFollowEntries, Length(ChildFirst[Later]));
          end;
          if not ChildNullable[Later] then
            Break;
        end;
    end;
  end;
  if FFollowEntries > MaximumFollowEntries then
    raise EXmlError.CreateKind(xeLimit, 'a content model is too large to validate against');
  case Particle.Occurrence of
    occOptional:
      Nullable := True;
    occZeroOrMore, occOneOrMore:
      begin
        if Particle.Occurrence = occZeroOrMore then
          Nullable := True;
        for Index := 0 to High(Last) do
        begin
          AddPositions(FFollow[Last[Index]], First);
          Inc(FFollowEntries, Length(First));
        end;
      end;
  end;
  if FFollowEntries > MaximumFollowEntries then
    raise EXmlError.CreateKind(xeLimit, 'a content model is too large to validate against');
end;

function TXmlContentAutomaton.Start: TXmlContentState;
begin
  Result.AtStart := True;
  Result.Failed := False;
  Result.Positions := nil;
end;

function TXmlContentAutomaton.Step(var State: TXmlContentState; const Name: string): Boolean;
var
  Candidates, Next: TXmlPositionSet;
  Index: Integer;
begin
  if State.Failed then
    Exit(False);
  Candidates := nil;
  if State.AtStart then
    Candidates := Copy(FFirst)
  else
  begin
    for Index := 0 to High(State.Positions) do
      AddPositions(Candidates, FFollow[State.Positions[Index]]);
    Candidates := Unique(Candidates);
  end;
  Next := nil;
  for Index := 0 to High(Candidates) do
    if FNames[Candidates[Index]] = Name then
    begin
      SetLength(Next, Length(Next) + 1);
      Next[High(Next)] := Candidates[Index];
    end;
  State.AtStart := False;
  State.Positions := Next;
  State.Failed := Next = nil;
  Result := not State.Failed;
end;

function TXmlContentAutomaton.Accepts(const State: TXmlContentState): Boolean;
var
  Index: Integer;
begin
  if State.Failed then
    Exit(False);
  if State.AtStart then
    Exit(FNullable);
  for Index := 0 to High(State.Positions) do
    if FIsLast[State.Positions[Index]] then
      Exit(True);
  Result := False;
end;

function TXmlContentAutomaton.Expected(const State: TXmlContentState): string;
var
  Candidates: TXmlPositionSet;
  Index, Other: Integer;
  Seen: Boolean;
begin
  Candidates := nil;
  if State.AtStart then
    Candidates := Copy(FFirst)
  else
  begin
    for Index := 0 to High(State.Positions) do
      AddPositions(Candidates, FFollow[State.Positions[Index]]);
    Candidates := Unique(Candidates);
  end;
  Result := '';
  for Index := 0 to High(Candidates) do
  begin
    Seen := False;
    for Other := 0 to Index - 1 do
      if FNames[Candidates[Other]] = FNames[Candidates[Index]] then
        Seen := True;
    if Seen then
      Continue;
    if Result <> '' then
      Result := Result + ', ';
    Result := Result + FNames[Candidates[Index]];
  end;
  if Accepts(State) then
  begin
    if Result <> '' then
      Result := Result + ' or ';
    Result := Result + 'the end';
  end;
end;

end.
