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
  Matching drivers to device tree nodes, as Linux's of_match_device
  does (drivers/of/base.c, __of_match_node and
  __of_device_is_compatible):

  - An entry names one "compatible" string. It applies to a node whose
    compatible list holds that string, compared without regard to case
    (of_compat_cmp is strcasecmp).
  - Its score is better the earlier the string comes in the node's
    list: Linux's INT_MAX / 2 - (position shl 2), so a driver for the
    node's most specific string ("brcm,bcm2712-sdhci") beats one for a
    generic string after it ("brcm,sdhci-brcmstb").
  - Of a driver's table the entry with the best score is its rule (the
    first among equals), whatever order the table has.

  Across drivers the device manager ranks as for every bus (an entry is
  DeviceRankCompatible unless it says otherwise, DeviceRankGenericFallback
  for a driver that should lose to anything better) and, among equal
  ranks, by the score: the driver of the more specific string wins, then
  the probe score, then registration order. Linux has no ranking across
  drivers (the first registered platform driver that matches binds); the
  score is what of_match_device would prefer within one table, applied
  to the candidates.

  A node's identifiers are its compatible strings, in order, as
  "dt:brcm,bcm2712-sdhci"; a rule prints the same way.

  Plain Pascal: make device-nodes-test runs it on the build machine.
}
unit Io.DeviceTreeMatching;

{$mode objfpc}
{$pointermath on}

interface

uses
  Abi.SystemCalls,
  Io.DeviceMatching;

const
  { A node's compatible strings kept (Pi 5 nodes have at most three). }
  MaximumCompatibleStrings = DeviceMaximumIdentifiers;
  { Linux's INT_MAX / 2: the score of the first string. }
  CompatibleFirstScore = LongInt($3FFFFFFF);
  DeviceTreeIdentifierPrefix = 'dt:';

type
  { A node's "compatible", most specific first. }
  TCompatibleList = record
    Count: LongInt;
    Strings: array[0..MaximumCompatibleStrings - 1] of TMatchText;
  end;

{ An entry for Compatible (kept as given: the text must stay). }
function DeviceTreeCompatibleMatch(Compatible: PChar; Data: Pointer): TDeviceMatch;
{ Fills Table with an entry per string of Compatibles and the end. }
procedure FillCompatibleMatches(var Table: array of TDeviceMatch; const Compatibles: array of PChar);

{ Appends Text to List (cut to the room there is); False when full. }
function AddCompatibleString(var List: TCompatibleList; Text: PChar): Boolean;
{ The score of Entry for a node with List (0: it does not apply). }
function CompatibleMatchScore(constref Entry: TDeviceMatch; constref List: TCompatibleList): LongInt;
{ The best scoring entry of Table for List (the first among equals),
  nil if none applies; its score in Score. }
function BestCompatibleMatch(Table: PDeviceMatch; constref List: TCompatibleList; out Score: LongInt): PDeviceMatch;

{ "dt:brcm,bcm2712-sdhci" }
procedure FormatCompatibleRule(constref Match: TDeviceMatch; out Text: TMatchText);
{ The identifiers of List, in order; returns how many (at most
  Capacity). }
function FormatCompatibleIdentifiers(constref List: TCompatibleList; Identifiers: PChar; Capacity: Integer): Integer;

implementation

uses
  Runtime.Memory,
  Io.TextBuffers;

function DeviceTreeCompatibleMatch(Compatible: PChar; Data: Pointer): TDeviceMatch;
begin
  Result := BlankDeviceMatch;
  Result.Bus := DeviceBusDeviceTree;
  Result.Compatible := Compatible;
  Result.Data := Data;
end;

procedure FillCompatibleMatches(var Table: array of TDeviceMatch; const Compatibles: array of PChar);
var
  Index: Integer;
begin
  for Index := 0 to High(Compatibles) do
    if Index < High(Table) then
      Table[Index] := DeviceTreeCompatibleMatch(Compatibles[Index], nil);
  if Length(Compatibles) <= High(Table) then
    Table[Length(Compatibles)] := EndOfMatches
  else
    Table[High(Table)] := EndOfMatches;
end;

function AddCompatibleString(var List: TCompatibleList; Text: PChar): Boolean;
var
  Index: Integer;
begin
  if List.Count >= MaximumCompatibleStrings then
    Exit(False);
  Index := 0;
  while (Text[Index] <> #0) and (Index < MatchTextLength - 1) do
  begin
    List.Strings[List.Count][Index] := Text[Index];
    Inc(Index);
  end;
  List.Strings[List.Count][Index] := #0;
  Inc(List.Count);
  Result := True;
end;

function LowerCase(Character: Char): Char;
begin
  if (Character >= 'A') and (Character <= 'Z') then
    Result := Char(Ord(Character) + 32)
  else
    Result := Character;
end;

{ strcasecmp's equality. }
function TextIsEqualIgnoringCase(First, Second: PChar): Boolean;
var
  Index: Integer;
begin
  Index := 0;
  while (First[Index] <> #0) and (Second[Index] <> #0) do
  begin
    if LowerCase(First[Index]) <> LowerCase(Second[Index]) then
      Exit(False);
    Inc(Index);
  end;
  Result := First[Index] = Second[Index];
end;

function CompatibleMatchScore(constref Entry: TDeviceMatch; constref List: TCompatibleList): LongInt;
var
  Index: LongInt;
begin
  Result := 0;
  if (Entry.Bus <> DeviceBusDeviceTree) or (Entry.Compatible = nil) or (Entry.Compatible[0] = #0) then
    Exit;
  for Index := 0 to List.Count - 1 do
    if TextIsEqualIgnoringCase(@List.Strings[Index][0], Entry.Compatible) then
      Exit(CompatibleFirstScore - (Index shl 2));
end;

function BestCompatibleMatch(Table: PDeviceMatch; constref List: TCompatibleList; out Score: LongInt): PDeviceMatch;
var
  Entry: PDeviceMatch;
  EntryScore: LongInt;
begin
  Result := nil;
  Score := 0;
  if Table = nil then
    Exit;
  Entry := Table;
  while Entry^.Bus <> 0 do
  begin
    EntryScore := CompatibleMatchScore(Entry^, List);
    if EntryScore > Score then
    begin
      Result := Entry;
      Score := EntryScore;
    end;
    Inc(Entry);
  end;
end;

procedure FormatCompatibleRule(constref Match: TDeviceMatch; out Text: TMatchText);
begin
  Text[0] := #0;
  AppendText(@Text[0], SizeOf(Text), DeviceTreeIdentifierPrefix);
  if Match.Compatible <> nil then
    AppendText(@Text[0], SizeOf(Text), Match.Compatible);
end;

function FormatCompatibleIdentifiers(constref List: TCompatibleList; Identifiers: PChar; Capacity: Integer): Integer;
var
  Index: Integer;
  Text: TMatchText;
begin
  Result := 0;
  for Index := 0 to List.Count - 1 do
  begin
    if Result >= Capacity then
      Exit;
    Text[0] := #0;
    AppendText(@Text[0], SizeOf(Text), DeviceTreeIdentifierPrefix);
    AppendText(@Text[0], SizeOf(Text), @List.Strings[Index][0]);
    CopyMemory(Identifiers + Result * MatchTextLength, @Text[0], MatchTextLength);
    Inc(Result);
  end;
end;

end.
