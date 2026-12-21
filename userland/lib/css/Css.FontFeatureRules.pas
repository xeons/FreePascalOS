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
  The font rules beside @font-face (CSS Fonts 4): @font-palette-values
  (a named palette: font-family, base-palette, override-colors) and
  @font-feature-values (names for a family's alternate glyph indices,
  in @styleset, @swash ... blocks).
}
unit Css.FontFeatureRules;

{$mode objfpc}
{$H+}

interface

uses
  Css.Tokens, Css.Stylesheets;

type
  TCssFontPaletteValuesRule = class(TCssDescriptorRule)
  public
    function Serialize(const Indent: string = ''): string; override;
  end;

  TCssFeatureValue = record
    Name: string;
    Values: array of Integer;
  end;

  (* One @styleset { name: index ...; } block. *)
  TCssFeatureValueBlock = record
    { Lowercase, without the '@'. }
    Kind: string;
    Entries: array of TCssFeatureValue;
  end;

  TCssFontFeatureValuesRule = class(TCssRule)
  public
    { The family names, serialized. }
    Families: array of string;
    Blocks: array of TCssFeatureValueBlock;
    function FamilyText: string;
    { The indices a name has in a kind of block (styleset ...); False
      when it has none. }
    function Lookup(const BlockKind, FeatureName: string; out Values: array of Integer; out Count: Integer): Boolean;
    function Serialize(const Indent: string = ''): string; override;
  end;

function ParseFontPaletteValuesRule(Prelude, Block: TCssTokenCursor): TCssFontPaletteValuesRule;
function ParseFontFeatureValuesRule(Prelude, Block: TCssTokenCursor): TCssFontFeatureValuesRule;

implementation

uses
  SysUtils, Css.Atoms, Css.Values, Css.Serialization, Css.Declarations, Css.TextParsers, Css.ValueParser;

const
  PaletteDescriptors: array[0..2] of string = ('font-family', 'base-palette', 'override-colors');
  BlockKinds: array[0..6] of string = ('stylistic', 'historical-forms', 'styleset', 'character-variant', 'swash',
    'ornaments', 'annotation');

function TCssFontPaletteValuesRule.Serialize(const Indent: string): string;
begin
  Result := '@font-palette-values ' + Name + ' {' + SerializeDescriptors(PaletteDescriptors) + ' }';
end;

function ParseFontPaletteValuesRule(Prelude, Block: TCssTokenCursor): TCssFontPaletteValuesRule;
var
  Token: PCssToken;
begin
  Result := nil;
  Prelude.SkipWhitespace;
  if Prelude.AtEnd then
    Exit;
  Token := Prelude.Next;
  if (Token^.Kind <> tkIdent) or (Copy(Token^.Text, 1, 2) <> '--') or not Prelude.AtEndIgnoringWhitespace then
    Exit;
  Result := TCssFontPaletteValuesRule.Create(rkFontPaletteValues);
  Result.Name := Token^.Text;
  Result.Descriptors := ParseDescriptors(Block, PaletteDescriptors);
end;

function TCssFontFeatureValuesRule.FamilyText: string;
var
  Index: Integer;
begin
  Result := '';
  for Index := 0 to High(Families) do
  begin
    if Index > 0 then
      Result := Result + ', ';
    Result := Result + Families[Index];
  end;
end;

function TCssFontFeatureValuesRule.Lookup(const BlockKind, FeatureName: string; out Values: array of Integer;
  out Count: Integer): Boolean;
var
  BlockIndex, EntryIndex, Index: Integer;
begin
  Count := 0;
  for BlockIndex := High(Blocks) downto 0 do
    if Blocks[BlockIndex].Kind = BlockKind then
      for EntryIndex := High(Blocks[BlockIndex].Entries) downto 0 do
        if Blocks[BlockIndex].Entries[EntryIndex].Name = FeatureName then
        begin
          for Index := 0 to High(Blocks[BlockIndex].Entries[EntryIndex].Values) do
            if Count <= High(Values) then
            begin
              Values[Count] := Blocks[BlockIndex].Entries[EntryIndex].Values[Index];
              Inc(Count);
            end;
          Exit(True);
        end;
  Result := False;
end;

function TCssFontFeatureValuesRule.Serialize(const Indent: string): string;
var
  BlockIndex, EntryIndex, Index: Integer;
begin
  Result := '@font-feature-values ' + FamilyText + ' {';
  for BlockIndex := 0 to High(Blocks) do
  begin
    Result := Result + ' @' + Blocks[BlockIndex].Kind + ' {';
    for EntryIndex := 0 to High(Blocks[BlockIndex].Entries) do
    begin
      Result := Result + ' ' + Blocks[BlockIndex].Entries[EntryIndex].Name + ':';
      for Index := 0 to High(Blocks[BlockIndex].Entries[EntryIndex].Values) do
        Result := Result + ' ' + IntToStr(Blocks[BlockIndex].Entries[EntryIndex].Values[Index]);
      Result := Result + ';';
    end;
    Result := Result + ' }';
  end;
  Result := Result + ' }';
end;

{ name: <integer>+; ... inside one block. }
procedure ParseFeatureEntries(Block: TCssTokenCursor; var Target: TCssFeatureValueBlock);
var
  Token: PCssToken;
  Entry: TCssFeatureValue;
  Valid: Boolean;
  Index, Found: Integer;
begin
  while not Block.AtEnd do
  begin
    Block.SkipWhitespace;
    if Block.AtEnd then
      Break;
    Token := Block.Next;
    Entry.Name := '';
    Entry.Values := nil;
    Valid := Token^.Kind = tkIdent;
    if Valid then
    begin
      Entry.Name := Token^.Text;
      Block.SkipWhitespace;
      Valid := Block.PeekKind = tkColon;
      if Valid then
        Inc(Block.Position);
    end;
    while not Block.AtEnd and (Block.PeekKind <> tkSemicolon) do
    begin
      Token := Block.Next;
      if Token^.Kind = tkWhitespace then
        Continue;
      if Valid and (Token^.Kind = tkNumber) and (tfInteger in Token^.Flags) and (Token^.Number >= 0) then
      begin
        SetLength(Entry.Values, Length(Entry.Values) + 1);
        Entry.Values[High(Entry.Values)] := Round(Token^.Number);
      end
      else
        Valid := False;
    end;
    if Block.PeekKind = tkSemicolon then
      Inc(Block.Position);
    if not Valid or (Length(Entry.Values) = 0) then
      Continue;
    Found := -1;
    for Index := 0 to High(Target.Entries) do
      if Target.Entries[Index].Name = Entry.Name then
        Found := Index;
    if Found < 0 then
    begin
      Found := Length(Target.Entries);
      SetLength(Target.Entries, Found + 1);
    end;
    Target.Entries[Found] := Entry;
  end;
end;

function ParseFontFeatureValuesRule(Prelude, Block: TCssTokenCursor): TCssFontFeatureValuesRule;
var
  Family: TCssValue;
  Token: PCssToken;
  Kind: string;
  Index: Integer;
  Known: Boolean;
  Target: TCssFeatureValueBlock;
begin
  Result := TCssFontFeatureValuesRule.Create(rkFontFeatureValues);
  repeat
    Family := ParseFamilyName(Prelude);
    if Family = nil then
    begin
      FreeAndNil(Result);
      Exit;
    end;
    SetLength(Result.Families, Length(Result.Families) + 1);
    Result.Families[High(Result.Families)] := Family.Serialize;
    Family.Release;
  until not SkipComma(Prelude);
  if not Prelude.AtEndIgnoringWhitespace then
  begin
    FreeAndNil(Result);
    Exit;
  end;
  while not Block.AtEnd do
  begin
    Block.SkipWhitespace;
    if Block.AtEnd then
      Break;
    Token := Block.Next;
    if Token^.Kind <> tkAtKeyword then
    begin
      { A descriptor (font-display) or junk: up to the semicolon. }
      while not Block.AtEnd and (Block.Next^.Kind <> tkSemicolon) do
        ;
      Continue;
    end;
    Kind := AsciiLowercase(Token^.Text);
    Block.SkipWhitespace;
    if Block.PeekKind <> tkOpenCurly then
      Continue;
    Token := Block.Next;
    Known := False;
    for Index := 0 to High(BlockKinds) do
      if BlockKinds[Index] = Kind then
        Known := True;
    if not Known then
      Continue;
    Target.Kind := Kind;
    Target.Entries := nil;
    { Blocks of a kind merge. }
    for Index := 0 to High(Result.Blocks) do
      if Result.Blocks[Index].Kind = Kind then
      begin
        ParseFeatureEntries(Block.Contents(Token), Result.Blocks[Index]);
        Known := False;
      end;
    if not Known then
      Continue;
    ParseFeatureEntries(Block.Contents(Token), Target);
    SetLength(Result.Blocks, Length(Result.Blocks) + 1);
    Result.Blocks[High(Result.Blocks)] := Target;
  end;
end;

end.
