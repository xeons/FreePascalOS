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
  Installed fonts that stand in for fonts a PDF does not embed.

  The standard 14 fonts (ISO 32000-1, 9.6.2.2) and their common aliases
  (Arial, TimesNewRoman, CourierNew and so on) map to the URW fonts the
  system ships, which have the same metrics: Nimbus Sans, Nimbus Roman,
  Nimbus Mono PS, Standard Symbols PS and D050000L. Other fonts are
  matched by what their name and descriptor say: fixed pitch, serif,
  bold, italic. CID-keyed fonts without a program use Noto Sans CJK.

  Font files are found under FontDirectory (/lib/fonts on the system)
  as <family folder>/<file>. Loaded programs are kept for the life of
  the process and shared (never free one).
}
unit Pdf.FontSubstitution;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Pdf.FontPrograms;

type
  TSubstituteStyle = record
    FixedPitch: Boolean;
    Serif: Boolean;
    Bold: Boolean;
    Italic: Boolean;
    Symbolic: Boolean;
  end;

  TSubstituteKind = (SubstituteSans, SubstituteSerif, SubstituteMono, SubstituteSymbol, SubstituteDingbats,
    SubstituteCjk);

var
  FontDirectory: string = '/lib/fonts';

{ The standard 14 font a base name means (after removing a subset tag
  like ABCDEF+), or '' if none. }
function StandardFontName(const BaseName: string): string;
{ What kind of substitute a font calls for. }
function SubstituteKindOf(const BaseName: string; const Style: TSubstituteStyle): TSubstituteKind;
{ The program standing in for a font: shared, never freed; nil if the
  file is missing. }
function SubstituteProgram(Kind: TSubstituteKind; Bold, Italic: Boolean): TPdfFontProgram;
{ The style a base name spells out (Bold, Italic, Oblique, ,Bold...). }
procedure StyleFromName(const BaseName: string; var Style: TSubstituteStyle);
function StripSubsetTag(const BaseName: string): string;

implementation

uses
  Classes,
  SyncObjs,
  Pdf.TrueTypeFonts;

type
  TAlias = record
    Alias: string;
    Standard: string;
  end;

const
  StandardAliases: array[0..37] of TAlias = (
    (Alias: 'Arial'; Standard: 'Helvetica'),
    (Alias: 'Arial,Bold'; Standard: 'Helvetica-Bold'),
    (Alias: 'Arial,Italic'; Standard: 'Helvetica-Oblique'),
    (Alias: 'Arial,BoldItalic'; Standard: 'Helvetica-BoldOblique'),
    (Alias: 'Arial-Bold'; Standard: 'Helvetica-Bold'),
    (Alias: 'Arial-Italic'; Standard: 'Helvetica-Oblique'),
    (Alias: 'Arial-BoldItalic'; Standard: 'Helvetica-BoldOblique'),
    (Alias: 'ArialMT'; Standard: 'Helvetica'),
    (Alias: 'Arial-BoldMT'; Standard: 'Helvetica-Bold'),
    (Alias: 'Arial-ItalicMT'; Standard: 'Helvetica-Oblique'),
    (Alias: 'Arial-BoldItalicMT'; Standard: 'Helvetica-BoldOblique'),
    (Alias: 'Helvetica,Bold'; Standard: 'Helvetica-Bold'),
    (Alias: 'Helvetica,Italic'; Standard: 'Helvetica-Oblique'),
    (Alias: 'Helvetica,BoldItalic'; Standard: 'Helvetica-BoldOblique'),
    (Alias: 'Helvetica-Italic'; Standard: 'Helvetica-Oblique'),
    (Alias: 'Helvetica-BoldItalic'; Standard: 'Helvetica-BoldOblique'),
    (Alias: 'TimesNewRoman'; Standard: 'Times-Roman'),
    (Alias: 'TimesNewRoman,Bold'; Standard: 'Times-Bold'),
    (Alias: 'TimesNewRoman,Italic'; Standard: 'Times-Italic'),
    (Alias: 'TimesNewRoman,BoldItalic'; Standard: 'Times-BoldItalic'),
    (Alias: 'TimesNewRomanPSMT'; Standard: 'Times-Roman'),
    (Alias: 'TimesNewRomanPS-BoldMT'; Standard: 'Times-Bold'),
    (Alias: 'TimesNewRomanPS-ItalicMT'; Standard: 'Times-Italic'),
    (Alias: 'TimesNewRomanPS-BoldItalicMT'; Standard: 'Times-BoldItalic'),
    (Alias: 'Times'; Standard: 'Times-Roman'),
    (Alias: 'Times,Bold'; Standard: 'Times-Bold'),
    (Alias: 'Times,Italic'; Standard: 'Times-Italic'),
    (Alias: 'Times,BoldItalic'; Standard: 'Times-BoldItalic'),
    (Alias: 'CourierNew'; Standard: 'Courier'),
    (Alias: 'CourierNew,Bold'; Standard: 'Courier-Bold'),
    (Alias: 'CourierNew,Italic'; Standard: 'Courier-Oblique'),
    (Alias: 'CourierNew,BoldItalic'; Standard: 'Courier-BoldOblique'),
    (Alias: 'CourierNewPSMT'; Standard: 'Courier'),
    (Alias: 'CourierNewPS-BoldMT'; Standard: 'Courier-Bold'),
    (Alias: 'Courier,Bold'; Standard: 'Courier-Bold'),
    (Alias: 'Courier,Italic'; Standard: 'Courier-Oblique'),
    (Alias: 'Courier,BoldItalic'; Standard: 'Courier-BoldOblique'),
    (Alias: 'Symbol,Bold'; Standard: 'Symbol'));

  StandardNames: array[0..13] of string = ('Times-Roman', 'Times-Bold', 'Times-Italic', 'Times-BoldItalic',
    'Helvetica', 'Helvetica-Bold', 'Helvetica-Oblique', 'Helvetica-BoldOblique', 'Courier', 'Courier-Bold',
    'Courier-Oblique', 'Courier-BoldOblique', 'Symbol', 'ZapfDingbats');

  { Folder and file for each kind, regular, bold, italic, bold italic. }
  SubstituteFiles: array[TSubstituteKind, 0..3] of string = (
    ('nimbus-sans/NimbusSans-Regular.otf', 'nimbus-sans/NimbusSans-Bold.otf', 'nimbus-sans/NimbusSans-Italic.otf',
      'nimbus-sans/NimbusSans-BoldItalic.otf'),
    ('nimbus-roman/NimbusRoman-Regular.otf', 'nimbus-roman/NimbusRoman-Bold.otf',
      'nimbus-roman/NimbusRoman-Italic.otf', 'nimbus-roman/NimbusRoman-BoldItalic.otf'),
    ('nimbus-mono-ps/NimbusMonoPS-Regular.otf', 'nimbus-mono-ps/NimbusMonoPS-Bold.otf',
      'nimbus-mono-ps/NimbusMonoPS-Italic.otf', 'nimbus-mono-ps/NimbusMonoPS-BoldItalic.otf'),
    ('standard-symbols-ps/StandardSymbolsPS.otf', 'standard-symbols-ps/StandardSymbolsPS.otf',
      'standard-symbols-ps/StandardSymbolsPS.otf', 'standard-symbols-ps/StandardSymbolsPS.otf'),
    ('d050000l/D050000L.otf', 'd050000l/D050000L.otf', 'd050000l/D050000L.otf', 'd050000l/D050000L.otf'),
    ('noto-sans-cjk/NotoSansCJK-Regular.ttc', 'noto-sans-cjk/NotoSansCJK-Bold.ttc',
      'noto-sans-cjk/NotoSansCJK-Regular.ttc', 'noto-sans-cjk/NotoSansCJK-Bold.ttc'));

var
  Programs: array[TSubstituteKind, 0..3] of TPdfFontProgram;
  Tried: array[TSubstituteKind, 0..3] of Boolean;
  ProgramLock: TCriticalSection;

function StripSubsetTag(const BaseName: string): string;
var
  Index: LongInt;
begin
  Result := BaseName;
  if (Length(Result) > 7) and (Result[7] = '+') then
  begin
    for Index := 1 to 6 do
      if not (Result[Index] in ['A'..'Z']) then
        Exit;
    Delete(Result, 1, 7);
  end;
end;

function StandardFontName(const BaseName: string): string;
var
  Name: string;
  Index: LongInt;
begin
  Name := StripSubsetTag(BaseName);
  for Index := 0 to High(StandardNames) do
    if StandardNames[Index] = Name then
      Exit(Name);
  for Index := 0 to High(StandardAliases) do
    if StandardAliases[Index].Alias = Name then
      Exit(StandardAliases[Index].Standard);
  Result := '';
end;

function Contains(const Text, Part: string): Boolean;
begin
  Result := Pos(LowerCase(Part), LowerCase(Text)) > 0;
end;

procedure StyleFromName(const BaseName: string; var Style: TSubstituteStyle);
begin
  if Contains(BaseName, 'bold') or Contains(BaseName, 'black') or Contains(BaseName, 'heavy') or
    Contains(BaseName, 'semibold') or Contains(BaseName, 'demi') then
    Style.Bold := True;
  if Contains(BaseName, 'italic') or Contains(BaseName, 'oblique') then
    Style.Italic := True;
end;

function SubstituteKindOf(const BaseName: string; const Style: TSubstituteStyle): TSubstituteKind;
var
  Name: string;
begin
  Name := StripSubsetTag(BaseName);
  if Contains(Name, 'dingbat') then
    Exit(SubstituteDingbats);
  if Contains(Name, 'symbol') and not Contains(Name, 'symbolmt') then
    Exit(SubstituteSymbol);
  if Name = 'SymbolMT' then
    Exit(SubstituteSymbol);
  if Style.FixedPitch or Contains(Name, 'courier') or Contains(Name, 'mono') or Contains(Name, 'consol') then
    Exit(SubstituteMono);
  if Contains(Name, 'arial') or Contains(Name, 'helvet') or Contains(Name, 'sans') or Contains(Name, 'verdana') or
    Contains(Name, 'tahoma') or Contains(Name, 'calibri') or Contains(Name, 'gothic') then
    Exit(SubstituteSans);
  if Style.Serif or Contains(Name, 'times') or Contains(Name, 'roman') or Contains(Name, 'serif') or
    Contains(Name, 'georgia') or Contains(Name, 'garamond') or Contains(Name, 'cambria') or
    Contains(Name, 'book') or Contains(Name, 'minion') or Contains(Name, 'palatino') then
    Exit(SubstituteSerif);
  Result := SubstituteSans;
end;

function SubstituteProgram(Kind: TSubstituteKind; Bold, Italic: Boolean): TPdfFontProgram;
var
  Variant: LongInt;
begin
  Variant := Ord(Bold) + 2 * Ord(Italic);
  ProgramLock.Enter;
  try
    if not Tried[Kind, Variant] then
    begin
      Tried[Kind, Variant] := True;
      Programs[Kind, Variant] := LoadSystemFontProgram(IncludeTrailingPathDelimiter(FontDirectory) +
        SubstituteFiles[Kind, Variant]);
      if (Programs[Kind, Variant] = nil) and (Variant <> 0) then
      begin
        ProgramLock.Leave;
        try
          Result := SubstituteProgram(Kind, False, False);
        finally
          ProgramLock.Enter;
        end;
        Exit;
      end;
    end;
    Result := Programs[Kind, Variant];
    if (Result = nil) and (Variant <> 0) and Tried[Kind, 0] then
      Result := Programs[Kind, 0];
  finally
    ProgramLock.Leave;
  end;
end;

procedure FreePrograms;
var
  Kind: TSubstituteKind;
  Variant, Other: LongInt;
  Duplicate: Boolean;
begin
  for Kind := Low(TSubstituteKind) to High(TSubstituteKind) do
    for Variant := 0 to 3 do
    begin
      Duplicate := False;
      for Other := 0 to Variant - 1 do
        if Programs[Kind, Other] = Programs[Kind, Variant] then
          Duplicate := True;
      if not Duplicate then
        Programs[Kind, Variant].Free;
    end;
end;

initialization
  ProgramLock := TCriticalSection.Create;

finalization
  FreePrograms;
  ProgramLock.Free;

end.
