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
  A player's playlist: files in order, the one playing, shuffle and
  repeat, and what comes next or before.

  Shuffle plays every entry once in an order drawn when it is switched
  on (or the list changes), the current entry first; repeat plays the
  list again from its start (RepeatPlaylist) or the same entry again
  (RepeatOne). The order is drawn with a generator of its own, seeded,
  so a test sees the same order every time.

  Plain logic (make media-test); Media.M3u reads and writes it.
}
unit Media.Playlists;

{$mode objfpc}
{$H+}

interface

type
  TPlaylistEntry = record
    Path: string;
    { As M3U's #EXTINF names it, or empty (the file name is shown). }
    Title: string;
    { Microseconds; -1 if not known. }
    Duration: Int64;
  end;

  TRepeatMode = (RepeatOff, RepeatPlaylist, RepeatOne);

  TPlaylist = class
  private
    FEntries: array of TPlaylistEntry;
    FCurrent: LongInt;
    FShuffle: Boolean;
    FRepeatMode: TRepeatMode;
    { The shuffled order: indices of FEntries. }
    FOrder: array of LongInt;
    FSeed: LongWord;
    function GetCount: LongInt;
    function GetEntry(Index: LongInt): TPlaylistEntry;
    procedure SetCurrent(Value: LongInt);
    procedure SetShuffle(Value: Boolean);
    function NextRandom(Limit: LongInt): LongInt;
    procedure DrawOrder;
    function OrderPosition(Index: LongInt): LongInt;
  public
    constructor Create;
    function Add(const Path: string; const Title: string = ''; Duration: Int64 = -1): LongInt;
    procedure Insert(Index: LongInt; const Path: string; const Title: string = ''; Duration: Int64 = -1);
    procedure Delete(Index: LongInt);
    { Moves entry FromIndex to ToIndex (the others close up); the
      current entry stays current. }
    procedure Move(FromIndex, ToIndex: LongInt);
    procedure Clear;
    procedure SetDuration(Index: LongInt; Duration: Int64);
    procedure SetTitle(Index: LongInt; const Title: string);
    { The first entry for Path, or -1. }
    function IndexOf(const Path: string): LongInt;
    { The entry after the current one (shuffled if Shuffle), -1 at the
      end without repeat. }
    function NextIndex: LongInt;
    function PreviousIndex: LongInt;
    { The entry shown: its title, else its file name. }
    function DisplayName(Index: LongInt): string;
    { The generator's seed (the order is drawn again). }
    procedure Reseed(Seed: LongWord);
    property Count: LongInt read GetCount;
    property Entries[Index: LongInt]: TPlaylistEntry read GetEntry; default;
    { -1: none. }
    property Current: LongInt read FCurrent write SetCurrent;
    property Shuffle: Boolean read FShuffle write SetShuffle;
    property RepeatMode: TRepeatMode read FRepeatMode write FRepeatMode;
  end;

implementation

uses
  SysUtils;

constructor TPlaylist.Create;
begin
  inherited Create;
  FCurrent := -1;
  FSeed := 2463534242;
end;

function TPlaylist.GetCount: LongInt;
begin
  Result := Length(FEntries);
end;

function TPlaylist.GetEntry(Index: LongInt): TPlaylistEntry;
begin
  Result := FEntries[Index];
end;

procedure TPlaylist.SetCurrent(Value: LongInt);
begin
  if (Value < -1) or (Value >= Count) then
    Value := -1;
  FCurrent := Value;
end;

procedure TPlaylist.SetShuffle(Value: Boolean);
begin
  FShuffle := Value;
  DrawOrder;
end;

procedure TPlaylist.Reseed(Seed: LongWord);
begin
  if Seed = 0 then
    Seed := 1;
  FSeed := Seed;
  DrawOrder;
end;

{ xorshift32, 0..Limit-1. }
function TPlaylist.NextRandom(Limit: LongInt): LongInt;
begin
  FSeed := FSeed xor (FSeed shl 13);
  FSeed := FSeed xor (FSeed shr 17);
  FSeed := FSeed xor (FSeed shl 5);
  Result := LongInt(FSeed mod LongWord(Limit));
end;

procedure TPlaylist.DrawOrder;
var
  Index, Other, Swap, Position: LongInt;
begin
  SetLength(FOrder, Count);
  for Index := 0 to Count - 1 do
    FOrder[Index] := Index;
  if not FShuffle then
    Exit;
  for Index := Count - 1 downto 1 do
  begin
    Other := NextRandom(Index + 1);
    Swap := FOrder[Index];
    FOrder[Index] := FOrder[Other];
    FOrder[Other] := Swap;
  end;
  { The entry playing comes first, the rest after it. }
  if FCurrent >= 0 then
  begin
    Position := OrderPosition(FCurrent);
    if Position > 0 then
    begin
      FOrder[Position] := FOrder[0];
      FOrder[0] := FCurrent;
    end;
  end;
end;

function TPlaylist.OrderPosition(Index: LongInt): LongInt;
var
  Position: LongInt;
begin
  for Position := 0 to High(FOrder) do
    if FOrder[Position] = Index then
      Exit(Position);
  Result := -1;
end;

function TPlaylist.Add(const Path: string; const Title: string; Duration: Int64): LongInt;
begin
  Result := Count;
  Insert(Result, Path, Title, Duration);
end;

procedure TPlaylist.Insert(Index: LongInt; const Path: string; const Title: string; Duration: Int64);
var
  Position: LongInt;
begin
  if Index < 0 then
    Index := 0;
  if Index > Count then
    Index := Count;
  SetLength(FEntries, Count + 1);
  for Position := High(FEntries) downto Index + 1 do
    FEntries[Position] := FEntries[Position - 1];
  FEntries[Index].Path := Path;
  FEntries[Index].Title := Title;
  FEntries[Index].Duration := Duration;
  if (FCurrent >= Index) and (FCurrent >= 0) then
    Inc(FCurrent);
  DrawOrder;
end;

procedure TPlaylist.Delete(Index: LongInt);
var
  Position: LongInt;
begin
  if (Index < 0) or (Index >= Count) then
    Exit;
  for Position := Index to High(FEntries) - 1 do
    FEntries[Position] := FEntries[Position + 1];
  SetLength(FEntries, Count - 1);
  if FCurrent = Index then
    FCurrent := -1
  else if FCurrent > Index then
    Dec(FCurrent);
  DrawOrder;
end;

procedure TPlaylist.Move(FromIndex, ToIndex: LongInt);
var
  Moved: TPlaylistEntry;
  Position: LongInt;
begin
  if (FromIndex < 0) or (FromIndex >= Count) or (ToIndex < 0) or (ToIndex >= Count) or (FromIndex = ToIndex) then
    Exit;
  Moved := FEntries[FromIndex];
  if FromIndex < ToIndex then
    for Position := FromIndex to ToIndex - 1 do
      FEntries[Position] := FEntries[Position + 1]
  else
    for Position := FromIndex downto ToIndex + 1 do
      FEntries[Position] := FEntries[Position - 1];
  FEntries[ToIndex] := Moved;
  if FCurrent = FromIndex then
    FCurrent := ToIndex
  else if (FromIndex < FCurrent) and (ToIndex >= FCurrent) then
    Dec(FCurrent)
  else if (FromIndex > FCurrent) and (ToIndex <= FCurrent) and (FCurrent >= 0) then
    Inc(FCurrent);
  DrawOrder;
end;

procedure TPlaylist.Clear;
begin
  FEntries := nil;
  FOrder := nil;
  FCurrent := -1;
end;

procedure TPlaylist.SetDuration(Index: LongInt; Duration: Int64);
begin
  if (Index >= 0) and (Index < Count) then
    FEntries[Index].Duration := Duration;
end;

procedure TPlaylist.SetTitle(Index: LongInt; const Title: string);
begin
  if (Index >= 0) and (Index < Count) then
    FEntries[Index].Title := Title;
end;

function TPlaylist.IndexOf(const Path: string): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to Count - 1 do
    if FEntries[Index].Path = Path then
      Exit(Index);
  Result := -1;
end;

function TPlaylist.NextIndex: LongInt;
var
  Position: LongInt;
begin
  if Count = 0 then
    Exit(-1);
  if FCurrent < 0 then
  begin
    if FShuffle then
      Exit(FOrder[0]);
    Exit(0);
  end;
  if FRepeatMode = RepeatOne then
    Exit(FCurrent);
  if FShuffle then
  begin
    Position := OrderPosition(FCurrent) + 1;
    if Position < Count then
      Exit(FOrder[Position]);
    if FRepeatMode = RepeatPlaylist then
      Exit(FOrder[0]);
    Exit(-1);
  end;
  if FCurrent + 1 < Count then
    Exit(FCurrent + 1);
  if FRepeatMode = RepeatPlaylist then
    Exit(0);
  Result := -1;
end;

function TPlaylist.PreviousIndex: LongInt;
var
  Position: LongInt;
begin
  if (Count = 0) or (FCurrent < 0) then
    Exit(-1);
  if FRepeatMode = RepeatOne then
    Exit(FCurrent);
  if FShuffle then
  begin
    Position := OrderPosition(FCurrent) - 1;
    if Position >= 0 then
      Exit(FOrder[Position]);
    if FRepeatMode = RepeatPlaylist then
      Exit(FOrder[Count - 1]);
    Exit(-1);
  end;
  if FCurrent > 0 then
    Exit(FCurrent - 1);
  if FRepeatMode = RepeatPlaylist then
    Exit(Count - 1);
  Result := -1;
end;

function TPlaylist.DisplayName(Index: LongInt): string;
begin
  Result := FEntries[Index].Title;
  if Result = '' then
    Result := ExtractFileName(FEntries[Index].Path);
end;

end.
