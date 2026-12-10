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

  The filter semantics are translated from uBlock Origin
  (https://github.com/gorhill/uBlock), Copyright (C) 2014-present
  Raymond Hill, under the GNU General Public License version 3.
}

{
  Extended filters put into the image: element hiding ("##", "#@#"),
  procedural cosmetic filters (":has-text()", ":upward()"... and the
  ABP/AdGuard "#?#" forms), ":style()" (and AdGuard's "#$#", a selector
  with declarations in braces),
  scriptlets ("##+js(...)") and HTML filters ("##^...",
  "##^responseheader(...)").

  A filter for some sites is filed under each hostname or entity it
  names (a "~" one becomes an exception filed under that hostname); a
  generic one (no sites, or only "~" ones) goes to the generic
  selectors, or under "*" for an exception or a filter that applies
  everywhere. Generic procedural, style, scriptlet and HTML filters are
  not allowed (uBO's rule): too costly or too dangerous on every page.
  Trusted-only scriptlets ("trusted-...") come only from trusted lists.
}
unit ContentBlocking.CosmeticCompiler;

{$mode objfpc}
{$H+}

interface

uses
  ContentBlocking.ImageBuilder,
  ContentBlocking.StringSets;

type
  { What the compiler remembers across lists: the generic selectors and
    the lines filed already (several lists share many). }
  TCosmeticCompileState = record
    GenericSeen: TStringSet;
    LinesSeen: TStringSet;
  end;

const
  { The category cosmetic records are keyed under (with a hostname,
    "example.*" or "*"). }
  CosmeticCategory = $C05;

function CosmeticKey(const Hostname: string): QWord;
procedure StartCosmeticFilters(out State: TCosmeticCompileState);
function CompileExtendedFilter(Builder: TImageBuilder; var State: TCosmeticCompileState; const Line: string;
  AnchorStart, AnchorLength: Integer; ListNumber: Integer; Trusted: Boolean): Boolean;
procedure FinishCosmeticFilters(var State: TCosmeticCompileState);
{ The body has procedural operators that CSS cannot express. }
function IsProceduralSelector(const Selector: string): Boolean;

implementation

uses
  SysUtils,
  ContentBlocking.Hashing,
  ContentBlocking.ImageFormat;

function CosmeticKey(const Hostname: string): QWord;
begin
  Result := CategoryKey(CosmeticCategory, HashString64(Hostname));
end;

const
  ProceduralOperators: array[0..22] of string = (':has-text(', ':matches-css(', ':matches-css-before(',
    ':matches-css-after(', ':upward(', ':xpath(', ':min-text-length(', ':watch-attr(', ':others(',
    ':matches-attr(', ':matches-path(', ':matches-prop(', ':-abp-contains(', ':-abp-has(', ':contains(',
    ':if(', ':if-not(', ':nth-ancestor(', ':matches-media(', ':remove(', ':remove-attr(', ':remove-class(',
    ':shadow(');

function IsProceduralSelector(const Selector: string): Boolean;
var
  Index: Integer;
begin
  for Index := Low(ProceduralOperators) to High(ProceduralOperators) do
    if Pos(ProceduralOperators[Index], Selector) > 0 then
      Exit(True);
  Result := False;
end;

{ ":style(...)" at the end of Selector (outside brackets and quotes). }
function HasStyleAction(const Selector: string): Boolean;
var
  Place: Integer;
begin
  Place := Pos(':style(', Selector);
  Result := (Place > 1) and (Selector[Length(Selector)] = ')');
end;

type
  TDomainEntries = array of string;

{ Splits "a.com,~b.a.com,c.*" ('' or "*" means none). }
function SplitDomains(const Text: string; out Entries: TDomainEntries): Boolean;
var
  Start, Index, Count: Integer;
  Entry: string;
begin
  Entries := nil;
  Count := 0;
  Start := 1;
  for Index := 1 to Length(Text) + 1 do
    if (Index > Length(Text)) or (Text[Index] = ',') then
    begin
      Entry := LowerAscii(Trim(Copy(Text, Start, Index - Start)));
      Start := Index + 1;
      if (Entry = '') or (Entry = '*') then
        Continue;
      { Regex sites are not done; their filter is dropped. }
      if (Pos('/', Entry) > 0) then
        Exit(False);
      SetLength(Entries, Count + 1);
      Entries[Count] := Entry;
      Inc(Count);
    end;
  Result := True;
end;

{ AdGuard's selector followed by declarations in braces, as uBO's
  "selector:style(...)". }
function AdGuardStyleToUbo(const Body: string; out Converted: string): Boolean;
var
  Open: Integer;
begin
  Open := Pos('{', Body);
  Result := (Open > 1) and (Body[Length(Body)] = '}');
  if Result then
    Converted := Trim(Copy(Body, 1, Open - 1)) + ':style(' + Trim(Copy(Body, Open + 1, Length(Body) - Open - 1)) + ')';
end;

{ Converts the ABP/AdGuard spellings to uBO's. }
function NormalizeProcedural(const Selector: string): string;
begin
  Result := StringReplace(Selector, ':-abp-contains(', ':has-text(', [rfReplaceAll]);
  Result := StringReplace(Result, ':-abp-has(', ':has(', [rfReplaceAll]);
  Result := StringReplace(Result, ':contains(', ':has-text(', [rfReplaceAll]);
end;

procedure StartCosmeticFilters(out State: TCosmeticCompileState);
begin
  State.GenericSeen := TStringSet.Create;
  State.LinesSeen := TStringSet.Create;
end;

function CompileExtendedFilter(Builder: TImageBuilder; var State: TCosmeticCompileState; const Line: string;
  AnchorStart, AnchorLength: Integer; ListNumber: Integer; Trusted: Boolean): Boolean;
var
  Anchor, DomainText, Body, Converted, Name, Prefix, Shown: string;
  Exception, Generic, HasPositive, HasNegated, Everywhere: Boolean;
  Entries: TDomainEntries;
  Rec: TImageCosmetic;
  Kind: Byte;
  Number: LongWord;
  Index: Integer;
  Comma: Integer;
begin
  Result := False;
  Anchor := Copy(Line, AnchorStart, AnchorLength);
  DomainText := Copy(Line, 1, AnchorStart - 1);
  Body := Trim(Copy(Line, AnchorStart + AnchorLength, MaxInt));
  if Body = '' then
    Exit;
  Exception := Pos('@', Anchor) > 0;
  { "#%#": AdGuard's scriptlets and JavaScript, not done. }
  if Pos('%', Anchor) > 0 then
    Exit;
  if Pos('$', Anchor) > 0 then
  begin
    if not AdGuardStyleToUbo(Body, Converted) then
      Exit;
    Body := Converted;
  end;
  if not SplitDomains(DomainText, Entries) then
    Exit;
  if not State.LinesSeen.Add(Line) then
    Exit(True);
  { The kind of body. }
  if (Copy(Body, 1, 4) = '+js(') and (Body[Length(Body)] = ')') then
  begin
    Kind := CosmeticScriptlet;
    Body := Trim(Copy(Body, 5, Length(Body) - 5));
    Comma := Pos(',', Body);
    if Comma = 0 then
      Name := Trim(Body)
    else
      Name := Trim(Copy(Body, 1, Comma - 1));
    if (Copy(Name, 1, 8) = 'trusted-') and not Trusted and not Exception then
      Exit;
  end
  else if Body[1] = '^' then
  begin
    Delete(Body, 1, 1);
    if (Copy(Body, 1, 15) = 'responseheader(') and (Body[Length(Body)] = ')') then
    begin
      Kind := CosmeticResponseHeader;
      Body := LowerAscii(Trim(Copy(Body, 16, Length(Body) - 16)));
    end
    else
      Kind := CosmeticHtml;
  end
  else
  begin
    Body := NormalizeProcedural(Body);
    if IsProceduralSelector(Body) then
      Kind := CosmeticProcedural
    else if HasStyleAction(Body) then
      Kind := CosmeticStyle
    else
      Kind := CosmeticHide;
  end;
  { "#@#+js()" (no arguments) excepts every scriptlet. }
  if (Body = '') and not ((Kind = CosmeticScriptlet) and Exception) then
    Exit;
  HasPositive := False;
  for Index := 0 to High(Entries) do
    if Entries[Index][1] <> '~' then
      HasPositive := True;
  Generic := not HasPositive;
  { "*##" (and a scriptlet with no sites): a specific filter for every
    site, which may be procedural, a style or a scriptlet. }
  Everywhere := Generic and ((Trim(DomainText) = '*') or ((Kind = CosmeticScriptlet) and (DomainText = '')));
  Rec := Default(TImageCosmetic);
  Rec.Kind := Kind;
  Rec.ListNumber := ListNumber;
  if Trusted then
    Rec.Flags := Rec.Flags or CosmeticFlagTrusted;
  Rec.Body := Builder.AddString(Body);
  { The raw line: the sites and anchor (shared by many filters) when the
    body rebuilt after them gives the line back. }
  Prefix := Copy(Line, 1, AnchorStart + AnchorLength - 1);
  case Kind of
    CosmeticScriptlet: Shown := '+js(' + Body + ')';
    CosmeticHtml: Shown := '^' + Body;
    CosmeticResponseHeader: Shown := '^responseheader(' + Body + ')';
  else
    Shown := Body;
  end;
  if Prefix + Shown = Line then
  begin
    Rec.Raw := Builder.AddString(Prefix);
    Rec.Flags := Rec.Flags or CosmeticFlagRawPrefix;
  end
  else
    Rec.Raw := Builder.AddLongString(Line);
  if Exception then
  begin
    Rec.Flags := Rec.Flags or CosmeticFlagException;
    Number := Builder.AddCosmetic(Rec);
    if Generic then
      Builder.AddCosmeticAtom(CosmeticKey('*'), Number)
    else
      for Index := 0 to High(Entries) do
        if Entries[Index][1] <> '~' then
          Builder.AddCosmeticAtom(CosmeticKey(Entries[Index]), Number);
    Exit(True);
  end;
  if Generic and (Kind <> CosmeticHide) and not Everywhere then
    Exit;
  if Generic and Everywhere and (Kind <> CosmeticHide) then
  begin
    Number := Builder.AddCosmetic(Rec);
    Builder.AddCosmeticAtom(CosmeticKey('*'), Number);
  end
  else if Generic then
  begin
    if State.GenericSeen.Add(Body) then
    begin
      Number := Builder.AddCosmetic(Rec);
      Builder.AddGenericSelector(Number);
    end;
  end
  else
  begin
    Number := Builder.AddCosmetic(Rec);
    for Index := 0 to High(Entries) do
      if Entries[Index][1] <> '~' then
        Builder.AddCosmeticAtom(CosmeticKey(Entries[Index]), Number);
  end;
  { "~site": the filter does not apply there. }
  HasNegated := False;
  for Index := 0 to High(Entries) do
    if Entries[Index][1] = '~' then
      HasNegated := True;
  if HasNegated then
  begin
    Rec.Flags := Rec.Flags or CosmeticFlagException;
    Number := Builder.AddCosmetic(Rec);
    for Index := 0 to High(Entries) do
      if Entries[Index][1] = '~' then
        Builder.AddCosmeticAtom(CosmeticKey(Copy(Entries[Index], 2, MaxInt)), Number);
  end;
  Result := True;
end;

procedure FinishCosmeticFilters(var State: TCosmeticCompileState);
begin
  FreeAndNil(State.GenericSeen);
  FreeAndNil(State.LinesSeen);
end;

end.
