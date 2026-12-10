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

  Translated from uBlock Origin (https://github.com/gorhill/uBlock,
  src/js/dynamic-net-filtering.js), Copyright (C) 2014-present Raymond
  Hill, under the GNU General Public License version 3.
}

{
  Dynamic filtering rules (uBO's "My rules", its DynamicHostRuleFiltering):
  "source destination type action", one a line.

    source       the site of the page ("*": every site)
    destination  the host a request goes to ("*": every host)
    type         *, 3p, image, inline-script, 1p-script, 3p-script,
                 3p-frame (with a destination other than "*" only "*")
    action       block, allow or noop

  The rules of a source and destination pair are one bitmap, two bits a
  type. A request is judged as uBO does: the destination and each of its
  broader names (not "*") with type "*", each against the source and its
  broader names; then with destination "*" the types that fit the request
  (3p-script or 3p-frame then 3p for a third party, 1p-script for a first
  party script, the request's own type), then "*". The first rule found
  decides: block, allow (static filters are not consulted), or noop
  (static filters decide, but broader dynamic rules do not apply).
}
unit ContentBlocking.DynamicRules;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Classes;

type
  TDynamicAction = (DynamicNone, DynamicBlock, DynamicAllow, DynamicNoop);

  TDynamicRules = class
  private
    { "source destination" -> the bitmap (in Objects), sorted. }
    FCells: TStringList;
    FChanged: Boolean;
    { What the last evaluation found (uBO's registers). }
    FResult: TDynamicAction;
    FType: string;
    FSourceFound: string;
    FDestinationFound: string;
    function Bitmap(const Key: string): LongWord;
    procedure SetBitmap(const Key: string; Value: LongWord);
    function EvaluateSources(const SourceHostname, DestinationHostname, TypeName: string): TDynamicAction;
  public
    constructor Create;
    destructor Destroy; override;
    procedure Clear;
    { Becomes a copy of Other's rules. }
    procedure Assign(Other: TDynamicRules);
    { Sets one cell (DynamicNone removes it); False when it already was. }
    function SetCell(const SourceHostname, DestinationHostname, TypeName: string; Action: TDynamicAction): Boolean;
    { The cell's own action (no broader names tried). }
    function EvaluateCell(const SourceHostname, DestinationHostname, TypeName: string): TDynamicAction;
    { Removes the rule that decides for the cell, if it is this cell's. }
    function UnsetCell(const SourceHostname, DestinationHostname, TypeName: string): Boolean;
    { uBO's evaluateCellZY: the action for a request of type TypeName (a
      uBO request type: "script", "sub_frame", "image"...) from a page
      of SourceHostname to DestinationHostname. }
    function Evaluate(const SourceHostname, DestinationHostname, TypeName: string): TDynamicAction;
    { The rule the last evaluation found, as text ('' when none). }
    function LastRuleText: string;
    { Copies from Other the cells of SourceHostname with "*" and the given
      destinations, "*" with them, and "* *" (the cells a site's
      pop-up shows: uBO's copyRules, for commit and revert). }
    function CopyRulesFor(Other: TDynamicRules; const SourceHostname: string;
      const DestinationHostnames: array of string): Boolean;
    { The same cells are the same in both. }
    function HasSameRulesFor(Other: TDynamicRules; const SourceHostname: string;
      const DestinationHostnames: array of string): Boolean;
    { One rule given by its four words; False when it is not one. }
    function AddRuleLine(const Line: string): Boolean;
    function RemoveRuleLine(const Line: string): Boolean;
    { Every rule as uBO writes them, sorted. }
    function ToLines: TStringArray;
    function ToText: string;
    { Adds the rules of Text (one a line; other lines are left out). }
    procedure AddText(const Text: string);
    property Changed: Boolean read FChanged write FChanged;
    property LastAction: TDynamicAction read FResult;
    property LastSource: string read FSourceFound;
    property LastDestination: string read FDestinationFound;
    property LastType: string read FType;
  end;

const
  DynamicActionNames: array[TDynamicAction] of string = ('', 'block', 'allow', 'noop');
  DynamicTypeCount = 7;
  DynamicTypeNames: array[0..DynamicTypeCount - 1] of string =
    ('*', 'inline-script', '1p-script', '3p-script', '3p-frame', 'image', '3p');

{ The bit offset of a dynamic rule type (-1: not one). }
function DynamicTypeOffset(const TypeName: string): Integer;
function DynamicActionOf(const Name: string; out Action: TDynamicAction): Boolean;
{ Splits a line into its words (runs of spaces and tabs between). }
function SplitWords(const Line: string): TStringArray;
{ A hostname as rules may name it: lower case letters, digits, ".", "-",
  "_", "[", "]", ":" and "%" ("*" too). }
function IsRuleHostname(const Hostname: string): Boolean;

implementation

uses
  ContentBlocking.HostnameParts;

function DynamicTypeOffset(const TypeName: string): Integer;
var
  Index: Integer;
begin
  for Index := 0 to DynamicTypeCount - 1 do
    if DynamicTypeNames[Index] = TypeName then
      Exit(Index * 2);
  Result := -1;
end;

function DynamicActionOf(const Name: string; out Action: TDynamicAction): Boolean;
begin
  Result := True;
  if Name = 'block' then
    Action := DynamicBlock
  else if Name = 'allow' then
    Action := DynamicAllow
  else if Name = 'noop' then
    Action := DynamicNoop
  else
  begin
    Action := DynamicNone;
    Result := False;
  end;
end;

function SplitWords(const Line: string): TStringArray;
var
  Index, Start, Count: Integer;
begin
  Result := nil;
  Count := 0;
  Index := 1;
  while Index <= Length(Line) do
  begin
    while (Index <= Length(Line)) and (Line[Index] in [' ', #9, #13]) do
      Inc(Index);
    if Index > Length(Line) then
      Break;
    Start := Index;
    while (Index <= Length(Line)) and not (Line[Index] in [' ', #9, #13]) do
      Inc(Index);
    SetLength(Result, Count + 1);
    Result[Count] := Copy(Line, Start, Index - Start);
    Inc(Count);
  end;
end;

function IsRuleHostname(const Hostname: string): Boolean;
var
  Index: Integer;
begin
  if Hostname = '*' then
    Exit(True);
  if Hostname = '' then
    Exit(False);
  for Index := 1 to Length(Hostname) do
    if not (Hostname[Index] in ['0'..'9', 'a'..'z', '_', '.', '[', ']', ':', '%', '-']) then
      Exit(False);
  Result := True;
end;

constructor TDynamicRules.Create;
begin
  inherited Create;
  FCells := TStringList.Create;
  FCells.CaseSensitive := True;
  FCells.Sorted := True;
  FCells.Duplicates := dupIgnore;
end;

destructor TDynamicRules.Destroy;
begin
  FCells.Free;
  inherited Destroy;
end;

procedure TDynamicRules.Clear;
begin
  if FCells.Count > 0 then
    FChanged := True;
  FCells.Clear;
end;

procedure TDynamicRules.Assign(Other: TDynamicRules);
var
  Index: Integer;
begin
  if FCells.Count = Other.FCells.Count then
  begin
    Index := 0;
    while (Index < FCells.Count) and (FCells[Index] = Other.FCells[Index]) and
          (FCells.Objects[Index] = Other.FCells.Objects[Index]) do
      Inc(Index);
    if Index = FCells.Count then
      Exit;
  end;
  FCells.Assign(Other.FCells);
  FChanged := True;
end;

function TDynamicRules.Bitmap(const Key: string): LongWord;
var
  Index: Integer;
begin
  if FCells.Find(Key, Index) then
    Result := LongWord(PtrUInt(FCells.Objects[Index]))
  else
    Result := 0;
end;

procedure TDynamicRules.SetBitmap(const Key: string; Value: LongWord);
var
  Index: Integer;
begin
  if FCells.Find(Key, Index) then
  begin
    if Value = 0 then
      FCells.Delete(Index)
    else
      FCells.Objects[Index] := TObject(PtrUInt(Value));
  end
  else if Value <> 0 then
    FCells.AddObject(Key, TObject(PtrUInt(Value)));
end;

function TDynamicRules.SetCell(const SourceHostname, DestinationHostname, TypeName: string;
  Action: TDynamicAction): Boolean;
var
  Offset: Integer;
  Key: string;
  Old, New: LongWord;
begin
  Offset := DynamicTypeOffset(TypeName);
  if Offset < 0 then
    Exit(False);
  Key := SourceHostname + ' ' + DestinationHostname;
  Old := Bitmap(Key);
  New := (Old and not (LongWord(3) shl Offset)) or (LongWord(Ord(Action)) shl Offset);
  if New = Old then
    Exit(False);
  SetBitmap(Key, New);
  FChanged := True;
  Result := True;
end;

function TDynamicRules.EvaluateCell(const SourceHostname, DestinationHostname, TypeName: string): TDynamicAction;
var
  Offset: Integer;
begin
  Offset := DynamicTypeOffset(TypeName);
  if Offset < 0 then
    Exit(DynamicNone);
  Result := TDynamicAction((Bitmap(SourceHostname + ' ' + DestinationHostname) shr Offset) and 3);
end;

function TDynamicRules.UnsetCell(const SourceHostname, DestinationHostname, TypeName: string): Boolean;
begin
  Evaluate(SourceHostname, DestinationHostname, TypeName);
  if FResult = DynamicNone then
    Exit(False);
  SetCell(SourceHostname, DestinationHostname, TypeName, DynamicNone);
  FChanged := True;
  Result := True;
end;

{ uBO's evaluateCellZ: the source and its broader names against one
  destination and type. }
function TDynamicRules.EvaluateSources(const SourceHostname, DestinationHostname, TypeName: string): TDynamicAction;
var
  Sources: TStringArray;
  Index, Offset: Integer;
  Value: LongWord;
begin
  FType := TypeName;
  Offset := DynamicTypeOffset(TypeName);
  Sources := DecomposeHostname(SourceHostname);
  if Length(Sources) = 0 then
    Sources := TStringArray.Create('*');
  for Index := 0 to High(Sources) do
  begin
    FSourceFound := Sources[Index];
    Value := (Bitmap(Sources[Index] + ' ' + DestinationHostname) shr Offset) and 3;
    if Value = 0 then
      Continue;
    FResult := TDynamicAction(Value);
    Exit(FResult);
  end;
  FResult := DynamicNone;
  Result := DynamicNone;
end;

function TDynamicRules.Evaluate(const SourceHostname, DestinationHostname, TypeName: string): TDynamicAction;
var
  Destinations: TStringArray;
  Index: Integer;
  ThirdParty: Boolean;
begin
  FResult := DynamicNone;
  FType := '';
  FSourceFound := '';
  FDestinationFound := '';
  if (DestinationHostname = '') or (FCells.Count = 0) then
    Exit(DynamicNone);
  Destinations := DecomposeHostname(DestinationHostname);
  for Index := 0 to High(Destinations) do
  begin
    if Destinations[Index] = '*' then
      Break;
    FDestinationFound := Destinations[Index];
    if EvaluateSources(SourceHostname, Destinations[Index], '*') <> DynamicNone then
      Exit(FResult);
  end;
  ThirdParty := IsThirdPartyTo(SourceHostname, DestinationHostname);
  FDestinationFound := '*';
  if ThirdParty then
  begin
    if TypeName = 'script' then
    begin
      if EvaluateSources(SourceHostname, '*', '3p-script') <> DynamicNone then
        Exit(FResult);
    end
    else if (TypeName = 'sub_frame') or (TypeName = 'object') then
    begin
      if EvaluateSources(SourceHostname, '*', '3p-frame') <> DynamicNone then
        Exit(FResult);
    end;
    if EvaluateSources(SourceHostname, '*', '3p') <> DynamicNone then
      Exit(FResult);
  end
  else if TypeName = 'script' then
  begin
    if EvaluateSources(SourceHostname, '*', '1p-script') <> DynamicNone then
      Exit(FResult);
  end;
  if (TypeName <> '*') and (DynamicTypeOffset(TypeName) >= 0) then
  begin
    if EvaluateSources(SourceHostname, '*', TypeName) <> DynamicNone then
      Exit(FResult);
    if Copy(TypeName, 1, 3) = '3p-' then
      if EvaluateSources(SourceHostname, '*', '3p') <> DynamicNone then
        Exit(FResult);
  end;
  if EvaluateSources(SourceHostname, '*', '*') <> DynamicNone then
    Exit(FResult);
  FType := '';
  Result := DynamicNone;
end;

function TDynamicRules.LastRuleText: string;
begin
  if (FResult = DynamicNone) or (FType = '') then
    Exit('');
  Result := FSourceFound + ' ' + FDestinationFound + ' ' + FType + ' ' + DynamicActionNames[FResult];
end;

function TDynamicRules.CopyRulesFor(Other: TDynamicRules; const SourceHostname: string;
  const DestinationHostnames: array of string): Boolean;

  procedure CopyKey(const Key: string);
  var
    Mine, Theirs: LongWord;
  begin
    Mine := Bitmap(Key);
    Theirs := Other.Bitmap(Key);
    if Mine <> Theirs then
    begin
      SetBitmap(Key, Theirs);
      FChanged := True;
    end;
  end;

var
  Index: Integer;
begin
  FChanged := False;
  CopyKey('* *');
  CopyKey(SourceHostname + ' *');
  for Index := 0 to High(DestinationHostnames) do
  begin
    CopyKey('* ' + DestinationHostnames[Index]);
    CopyKey(SourceHostname + ' ' + DestinationHostnames[Index]);
  end;
  Result := FChanged;
end;

function TDynamicRules.HasSameRulesFor(Other: TDynamicRules; const SourceHostname: string;
  const DestinationHostnames: array of string): Boolean;
var
  Index: Integer;
begin
  if Bitmap('* *') <> Other.Bitmap('* *') then
    Exit(False);
  if Bitmap(SourceHostname + ' *') <> Other.Bitmap(SourceHostname + ' *') then
    Exit(False);
  for Index := 0 to High(DestinationHostnames) do
  begin
    if Bitmap('* ' + DestinationHostnames[Index]) <> Other.Bitmap('* ' + DestinationHostnames[Index]) then
      Exit(False);
    if Bitmap(SourceHostname + ' ' + DestinationHostnames[Index]) <>
       Other.Bitmap(SourceHostname + ' ' + DestinationHostnames[Index]) then
      Exit(False);
  end;
  Result := True;
end;

{ uBO's validateRuleParts: four words, the first not a switch name, no
  "/" in the destination, a known type and action, a hostname-specific
  rule only of type "*", and hostnames of the allowed characters. }
function ValidRuleWords(const Words: TStringArray; out Action: TDynamicAction): Boolean;
begin
  Result := False;
  Action := DynamicNone;
  if Length(Words) < 4 then
    Exit;
  if (Words[0] <> '') and (Words[0][Length(Words[0])] = ':') then
    Exit;
  if Pos('/', Words[1]) > 0 then
    Exit;
  if DynamicTypeOffset(Words[2]) < 0 then
    Exit;
  if not DynamicActionOf(Words[3], Action) then
    Exit;
  if (Words[1] <> '*') and (Words[2] <> '*') then
    Exit;
  Result := IsRuleHostname(Words[0]) and IsRuleHostname(Words[1]);
end;

function TDynamicRules.AddRuleLine(const Line: string): Boolean;
var
  Words: TStringArray;
  Action: TDynamicAction;
begin
  Words := SplitWords(Trim(Line));
  Result := ValidRuleWords(Words, Action);
  if Result then
    SetCell(Words[0], Words[1], Words[2], Action);
end;

function TDynamicRules.RemoveRuleLine(const Line: string): Boolean;
var
  Words: TStringArray;
  Action: TDynamicAction;
begin
  Words := SplitWords(Trim(Line));
  Result := ValidRuleWords(Words, Action);
  if Result then
    SetCell(Words[0], Words[1], Words[2], DynamicNone);
end;

function TDynamicRules.ToLines: TStringArray;
var
  Index, TypeIndex, Count: Integer;
  Value: LongWord;
begin
  Result := nil;
  Count := 0;
  for Index := 0 to FCells.Count - 1 do
  begin
    Value := LongWord(PtrUInt(FCells.Objects[Index]));
    for TypeIndex := 0 to DynamicTypeCount - 1 do
      if (Value shr (TypeIndex * 2)) and 3 <> 0 then
      begin
        SetLength(Result, Count + 1);
        Result[Count] := FCells[Index] + ' ' + DynamicTypeNames[TypeIndex] + ' ' +
          DynamicActionNames[TDynamicAction((Value shr (TypeIndex * 2)) and 3)];
        Inc(Count);
      end;
  end;
end;

function TDynamicRules.ToText: string;
var
  Lines: TStringArray;
  Index: Integer;
begin
  Result := '';
  Lines := ToLines;
  for Index := 0 to High(Lines) do
  begin
    if Index > 0 then
      Result := Result + #10;
    Result := Result + Lines[Index];
  end;
end;

procedure TDynamicRules.AddText(const Text: string);
var
  Lines: TStringList;
  Index: Integer;
begin
  Lines := TStringList.Create;
  try
    Lines.Text := Text;
    for Index := 0 to Lines.Count - 1 do
      AddRuleLine(Lines[Index]);
  finally
    Lines.Free;
  end;
end;

end.
