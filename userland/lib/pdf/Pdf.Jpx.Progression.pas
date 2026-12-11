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
  The order of a tile's packets (T.800 B.12): the five progression
  orders, layer-resolution-component-position, resolution-layer-
  component-position, resolution-position-component-layer, position-
  component-resolution-layer and component-position-resolution-layer,
  each over the ranges a POC marker gives (or the whole tile). The orders
  that walk positions sort the precincts by where on the reference grid
  they start instead of stepping through every grid point, so the work
  stays bounded by the number of precincts. Each precinct remembers how
  many layers it has had, so a packet is never read twice.
}
unit Pdf.Jpx.Progression;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils, Pdf.Jpx.Types;

{ Reads the tile's packets into its code-blocks; stops quietly where the
  data ends. }
procedure DecodeTilePackets(const Codestream: TJpxCodestream; var Tile: TJpxTile;
  const Headers: TBytes; HeaderLength: SizeInt; SeparateHeaders: Boolean);

implementation

uses
  Pdf.Jpx.Packets;

type
  TPrecinctVisit = record
    Component, Resolution, Precinct: LongInt;
    PositionX, PositionY: Int64;
  end;
  TPrecinctVisits = array of TPrecinctVisit;

  TProgressionState = record
    Reader: TJpxPacketReader;
    Finished: Boolean;
    { Loop steps left before the tile is given up as hostile. }
    Budget: Int64;
  end;

function VisitBefore(const A, B: TPrecinctVisit; Order: LongInt): Boolean;

  function Compare(X, Y: Int64): LongInt; inline;
  begin
    if X < Y then
      Result := -1
    else if X > Y then
      Result := 1
    else
      Result := 0;
  end;

var
  Difference: LongInt;
begin
  case Order of
    JpxOrderResolutionPositionComponentLayer:
      begin
        Difference := Compare(A.Resolution, B.Resolution);
        if Difference = 0 then Difference := Compare(A.PositionY, B.PositionY);
        if Difference = 0 then Difference := Compare(A.PositionX, B.PositionX);
        if Difference = 0 then Difference := Compare(A.Component, B.Component);
      end;
    JpxOrderPositionComponentResolutionLayer:
      begin
        Difference := Compare(A.PositionY, B.PositionY);
        if Difference = 0 then Difference := Compare(A.PositionX, B.PositionX);
        if Difference = 0 then Difference := Compare(A.Component, B.Component);
        if Difference = 0 then Difference := Compare(A.Resolution, B.Resolution);
      end;
  else
    begin
      Difference := Compare(A.Component, B.Component);
      if Difference = 0 then Difference := Compare(A.PositionY, B.PositionY);
      if Difference = 0 then Difference := Compare(A.PositionX, B.PositionX);
      if Difference = 0 then Difference := Compare(A.Resolution, B.Resolution);
    end;
  end;
  if Difference = 0 then
    Difference := Compare(A.Precinct, B.Precinct);
  Result := Difference < 0;
end;

{ Bottom-up merge sort: stable, and no deep recursion. }
procedure SortVisits(var Visits: TPrecinctVisits; Count, Order: LongInt);
var
  Scratch: TPrecinctVisits;
  Width, Start, Middle, Finish, Left, Right, Target: LongInt;
begin
  if Count < 2 then
    Exit;
  SetLength(Scratch, Count);
  Width := 1;
  while Width < Count do
  begin
    Start := 0;
    while Start < Count do
    begin
      Middle := Start + Width;
      if Middle > Count then Middle := Count;
      Finish := Start + 2 * Width;
      if Finish > Count then Finish := Count;
      Left := Start;
      Right := Middle;
      Target := Start;
      while Target < Finish do
      begin
        if (Left < Middle) and ((Right >= Finish) or not VisitBefore(Visits[Right], Visits[Left], Order)) then
        begin
          Scratch[Target] := Visits[Left];
          Inc(Left);
        end
        else
        begin
          Scratch[Target] := Visits[Right];
          Inc(Right);
        end;
        Inc(Target);
      end;
      Start := Finish;
    end;
    for Start := 0 to Count - 1 do
      Visits[Start] := Scratch[Start];
    Width := Width * 2;
  end;
end;

{ Reads the packet for one layer of one precinct if it is the next one. }
procedure VisitPacket(var State: TProgressionState; var Tile: TJpxTile; Component, Resolution, Precinct,
  Layer: LongInt);
var
  Index: LongInt;
begin
  Dec(State.Budget);
  if State.Budget <= 0 then
    State.Finished := True;
  if State.Finished then
    Exit;
  Index := Tile.Components[Component].Resolutions[Resolution].FirstPrecinct + Precinct;
  if Tile.Precincts[Index].LayersDone <> Layer then
    Exit;
  if not ReadPacket(State.Reader, Tile, Component, Resolution, Precinct, Layer) then
    State.Finished := True;
  Inc(Tile.Precincts[Index].LayersDone);
end;

function PrecinctCount(const Tile: TJpxTile; Component, Resolution: LongInt): LongInt;
begin
  Result := 0;
  if Resolution > Tile.Components[Component].DecompositionLevels then
    Exit;
  with Tile.Components[Component].Resolutions[Resolution] do
    Result := PrecinctsAcross * PrecinctsDown;
end;

{ The lowest layer any precinct in the ranges still waits for. }
function LowestLayerWaiting(const Tile: TJpxTile; const Change: TJpxProgressionChange;
  Resolution: LongInt): LongInt;
var
  Component, ResolutionIndex, Precinct, First: LongInt;
begin
  Result := High(LongInt);
  for ResolutionIndex := Change.ResolutionStart to Change.ResolutionEnd - 1 do
  begin
    if (Resolution >= 0) and (ResolutionIndex <> Resolution) then
      Continue;
    for Component := Change.ComponentStart to Change.ComponentEnd - 1 do
    begin
      if PrecinctCount(Tile, Component, ResolutionIndex) = 0 then
        Continue;
      First := Tile.Components[Component].Resolutions[ResolutionIndex].FirstPrecinct;
      for Precinct := 0 to PrecinctCount(Tile, Component, ResolutionIndex) - 1 do
        if Tile.Precincts[First + Precinct].LayersDone < Result then
          Result := Tile.Precincts[First + Precinct].LayersDone;
    end;
  end;
end;

{ Layer, then resolution, component, precinct; or with Resolution >= 0
  the inner part of resolution-layer-component-position. }
procedure WalkLayersOuter(var State: TProgressionState; var Tile: TJpxTile; const Change: TJpxProgressionChange;
  Resolution: LongInt);
var
  Layer, ResolutionIndex, Component, Precinct, Lowest: LongInt;
begin
  Layer := 0;
  while (Layer < Change.LayerEnd) and not State.Finished do
  begin
    Lowest := LowestLayerWaiting(Tile, Change, Resolution);
    if Lowest > Layer then
      Layer := Lowest;
    if Layer >= Change.LayerEnd then
      Break;
    for ResolutionIndex := Change.ResolutionStart to Change.ResolutionEnd - 1 do
    begin
      if (Resolution >= 0) and (ResolutionIndex <> Resolution) then
        Continue;
      for Component := Change.ComponentStart to Change.ComponentEnd - 1 do
        for Precinct := 0 to PrecinctCount(Tile, Component, ResolutionIndex) - 1 do
        begin
          VisitPacket(State, Tile, Component, ResolutionIndex, Precinct, Layer);
          if State.Finished then
            Exit;
        end;
    end;
    Inc(Layer);
  end;
end;

procedure WalkPositions(var State: TProgressionState; var Tile: TJpxTile; const Change: TJpxProgressionChange);
var
  Visits: TPrecinctVisits;
  Count, Component, Resolution, Precinct, Index, Layer, First: LongInt;
begin
  Count := 0;
  for Component := Change.ComponentStart to Change.ComponentEnd - 1 do
    for Resolution := Change.ResolutionStart to Change.ResolutionEnd - 1 do
      Inc(Count, PrecinctCount(Tile, Component, Resolution));
  Dec(State.Budget, Count);
  if State.Budget <= 0 then
  begin
    State.Finished := True;
    Exit;
  end;
  SetLength(Visits, Count);
  Index := 0;
  for Component := Change.ComponentStart to Change.ComponentEnd - 1 do
    for Resolution := Change.ResolutionStart to Change.ResolutionEnd - 1 do
    begin
      if PrecinctCount(Tile, Component, Resolution) = 0 then
        Continue;
      First := Tile.Components[Component].Resolutions[Resolution].FirstPrecinct;
      for Precinct := 0 to PrecinctCount(Tile, Component, Resolution) - 1 do
      begin
        Visits[Index].Component := Component;
        Visits[Index].Resolution := Resolution;
        Visits[Index].Precinct := Precinct;
        Visits[Index].PositionX := Tile.Precincts[First + Precinct].PositionX;
        Visits[Index].PositionY := Tile.Precincts[First + Precinct].PositionY;
        Inc(Index);
      end;
    end;
  SortVisits(Visits, Count, Change.Order);
  for Index := 0 to Count - 1 do
    with Visits[Index] do
    begin
      First := Tile.Components[Component].Resolutions[Resolution].FirstPrecinct;
      Layer := Tile.Precincts[First + Precinct].LayersDone;
      while (Layer < Change.LayerEnd) and not State.Finished do
      begin
        VisitPacket(State, Tile, Component, Resolution, Precinct, Layer);
        Inc(Layer);
      end;
      if State.Finished then
        Exit;
    end;
end;

procedure WalkChange(var State: TProgressionState; var Tile: TJpxTile; Change: TJpxProgressionChange;
  ComponentCount, LayerCount: LongInt);
var
  Resolution, MaxResolutions, Component: LongInt;
begin
  MaxResolutions := 0;
  for Component := 0 to ComponentCount - 1 do
    if Tile.Components[Component].DecompositionLevels + 1 > MaxResolutions then
      MaxResolutions := Tile.Components[Component].DecompositionLevels + 1;
  if Change.ResolutionEnd > MaxResolutions then
    Change.ResolutionEnd := MaxResolutions;
  if Change.ComponentEnd > ComponentCount then
    Change.ComponentEnd := ComponentCount;
  if Change.LayerEnd > LayerCount then
    Change.LayerEnd := LayerCount;
  if (Change.ResolutionStart >= Change.ResolutionEnd) or (Change.ComponentStart >= Change.ComponentEnd) or
    (Change.LayerEnd <= 0) then
    Exit;
  case Change.Order of
    JpxOrderLayerResolutionComponentPosition:
      WalkLayersOuter(State, Tile, Change, -1);
    JpxOrderResolutionLayerComponentPosition:
      for Resolution := Change.ResolutionStart to Change.ResolutionEnd - 1 do
      begin
        WalkLayersOuter(State, Tile, Change, Resolution);
        if State.Finished then
          Exit;
      end;
  else
    WalkPositions(State, Tile, Change);
  end;
end;

procedure DecodeTilePackets(const Codestream: TJpxCodestream; var Tile: TJpxTile;
  const Headers: TBytes; HeaderLength: SizeInt; SeparateHeaders: Boolean);
var
  State: TProgressionState;
  Change: TJpxProgressionChange;
  Index: LongInt;
begin
  StartPacketReader(State.Reader, Tile, Headers, HeaderLength, SeparateHeaders);
  State.Finished := False;
  State.Budget := 1 shl 27;
  if Length(Tile.Parameters.ProgressionChanges) > 0 then
  begin
    for Index := 0 to High(Tile.Parameters.ProgressionChanges) do
    begin
      WalkChange(State, Tile, Tile.Parameters.ProgressionChanges[Index], Codestream.ComponentCount,
        Tile.Parameters.LayerCount);
      if State.Finished then
        Break;
    end;
  end
  else
  begin
    Change.ResolutionStart := 0;
    Change.ComponentStart := 0;
    Change.LayerEnd := Tile.Parameters.LayerCount;
    Change.ResolutionEnd := JpxMaxDecompositionLevels + 1;
    Change.ComponentEnd := Codestream.ComponentCount;
    Change.Order := Tile.Parameters.ProgressionOrder;
    WalkChange(State, Tile, Change, Codestream.ComponentCount, Tile.Parameters.LayerCount);
  end;
end;

end.
