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

  Translated from uBlock Origin (https://github.com/gorhill/uBlock),
  Copyright (C) 2014-present Raymond Hill, under the GNU General Public
  License version 3 (contentscript-extra.js: styleTokenFromStyle).
}

{
  How procedural filters hide (uBO's way): an element they pick gets two
  attributes, the process's master token and the token of the style
  (display:none, or the style of the filter's :style() action), and the
  page's user sheet has a rule for "[master][style]" giving that style,
  for each style its procedural filters use. The tokens are random per
  process, so pages cannot target them ahead of time.
}
unit WebView.ProceduralHiding;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  ContentBlocking.CosmeticMatcher;

const
  HideStyle = 'display:none!important;';

function MasterToken: string;
{ The attribute standing for Style. }
function StyleToken(const Style: string): string;
{ The rules for the styles of Procedural's filters ('' for none). }
function ProceduralHidingCss(const Procedural: TCosmeticStrings): string;

implementation

uses
  WebView.ProceduralCompiler;

var
  Master: string;
  Salt: LongWord;

function MasterToken: string;
var
  Index: Integer;
begin
  if Master = '' then
  begin
    Randomize;
    Salt := LongWord(Random($7FFFFFFF));
    Master := 'x';
    for Index := 1 to 10 do
      Master := Master + Chr(Ord('a') + Random(26));
  end;
  Result := Master;
end;

function StyleToken(const Style: string): string;
var
  Hash: LongWord;
  Index: Integer;
begin
  MasterToken;
  Hash := 2166136261 xor Salt;
  for Index := 1 to Length(Style) do
    {$push}{$Q-}{$R-}
    Hash := (Hash xor Ord(Style[Index])) * 16777619;
    {$pop}
  Result := Master + '-' + LowerCase(IntToHex(Hash, 8));
end;

function ProceduralHidingCss(const Procedural: TCosmeticStrings): string;
var
  Index, Known: Integer;
  Selector: TProceduralSelector;
  Style: string;
  Styles: array of string;
  Seen: Boolean;
begin
  Result := '';
  if Length(Procedural) = 0 then
    Exit;
  Styles := nil;
  for Index := 0 to High(Procedural) do
  begin
    Selector := CompileProceduralSelector(Procedural[Index]);
    if Selector = nil then
      Continue;
    try
      if Selector.Action = ActionHide then
        Style := HideStyle
      else if Selector.Action = ActionStyle then
        Style := Selector.ActionText
      else
        Continue;
    finally
      Selector.Free;
    end;
    Seen := False;
    for Known := 0 to High(Styles) do
      if Styles[Known] = Style then
        Seen := True;
    if Seen then
      Continue;
    SetLength(Styles, Length(Styles) + 1);
    Styles[High(Styles)] := Style;
    Result := Result + '[' + MasterToken + '][' + StyleToken(Style) + ']{' + Style + '}' + LineEnding;
  end;
end;

end.
