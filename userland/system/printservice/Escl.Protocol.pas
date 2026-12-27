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
  eSCL (Mopria's "AirScan" protocol, eSCL 2.x as scanners serve it
  over HTTP, and over IPP over USB on a multifunction printer): the
  scanner's capabilities read from ScannerCapabilities (its flatbed's
  and feeder's sizes, colour modes, document formats and resolutions)
  and the ScanSettings a job is posted with. The XML is read by element
  name with its namespace prefix dropped, which is all eSCL needs.
}
unit Escl.Protocol;

{$mode objfpc}{$H+}

interface

uses
  SysUtils;

const
  EsclNamespace = 'http://schemas.hp.com/imaging/escl/2011/05/03';
  PwgNamespace = 'http://www.pwg.org/schemas/2010/12/sm';

type
  TScanCapabilities = record
    MakeAndModel: string;
    HasPlaten, HasFeeder: Boolean;
    { In 300ths of an inch. }
    MaximumWidth, MaximumHeight: LongInt;
    ColorModes: TStringArray;
    Formats: TStringArray;
    Resolutions: array of LongInt;
  end;

  TScanSettings = record
    { RGB24, Grayscale8, BlackAndWhite1. }
    ColorMode: string;
    Resolution: LongInt;
    Format: string;
    { Platen or Feeder. }
    Source: string;
    Width, Height: LongInt;
  end;

{ The text of every element named Name (prefix ignored), in order. }
function XmlElements(const Xml, Name: string): TStringArray;
function XmlElement(const Xml, Name: string): string;
function ParseScanCapabilities(const Xml: string; out Capabilities: TScanCapabilities): Boolean;
function ScanSettingsXml(const Settings: TScanSettings): string;
{ The settings closest to what is asked that the scanner has: the
  resolution it offers nearest to Resolution, the colour mode
  (RGB24 for 'color', Grayscale8 for 'gray'), the format if offered
  (else image/jpeg, else its first), the whole flatbed. }
function ChooseScanSettings(const Capabilities: TScanCapabilities; Resolution: LongInt; const Mode, Format: string)
  : TScanSettings;
{ The path of a job's Location (an absolute URL or a path). }
function LocationPath(const Location: string): string;
function TextHas(const List: TStringArray; const Text: string): Boolean;

implementation

function XmlElements(const Xml, Name: string): TStringArray;
var
  Position, Close, NameEnd, ContentStart, EndTag: LongInt;
  Tag, TagName: string;
begin
  Result := nil;
  Position := 1;
  while Position <= Length(Xml) do
  begin
    if Xml[Position] <> '<' then
    begin
      Inc(Position);
      Continue;
    end;
    Close := Position + 1;
    while (Close <= Length(Xml)) and (Xml[Close] <> '>') do
      Inc(Close);
    Tag := Copy(Xml, Position + 1, Close - Position - 1);
    Position := Close + 1;
    if (Tag = '') or (Tag[1] in ['/', '?', '!']) then
      Continue;
    NameEnd := 1;
    while (NameEnd <= Length(Tag)) and not (Tag[NameEnd] in [' ', #9, #10, #13, '/']) do
      Inc(NameEnd);
    TagName := Copy(Tag, 1, NameEnd - 1);
    if Pos(':', TagName) > 0 then
      TagName := Copy(TagName, Pos(':', TagName) + 1, MaxInt);
    if (TagName <> Name) or (Tag[Length(Tag)] = '/') then
      Continue;
    ContentStart := Position;
    { The first closing tag of that name ends it (eSCL nests no element
      in one of its own name). }
    EndTag := ContentStart;
    while EndTag <= Length(Xml) do
    begin
      if (Xml[EndTag] = '<') and (EndTag < Length(Xml)) and (Xml[EndTag + 1] = '/') then
      begin
        Close := EndTag + 2;
        while (Close <= Length(Xml)) and (Xml[Close] <> '>') do
          Inc(Close);
        Tag := Copy(Xml, EndTag + 2, Close - EndTag - 2);
        if Pos(':', Tag) > 0 then
          Tag := Copy(Tag, Pos(':', Tag) + 1, MaxInt);
        if Trim(Tag) = Name then
          Break;
      end;
      Inc(EndTag);
    end;
    Insert(Trim(Copy(Xml, ContentStart, EndTag - ContentStart)), Result, Length(Result));
  end;
end;

function XmlElement(const Xml, Name: string): string;
var
  Found: TStringArray;
begin
  Found := XmlElements(Xml, Name);
  if Length(Found) > 0 then
    Result := Found[0]
  else
    Result := '';
end;

function TextHas(const List: TStringArray; const Text: string): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to High(List) do
    if SameText(List[Index], Text) then
      Exit(True);
  Result := False;
end;

procedure AddUnique(var List: TStringArray; const Text: string);
begin
  if (Text <> '') and not TextHas(List, Text) then
    Insert(Text, List, Length(List));
end;

function ParseScanCapabilities(const Xml: string; out Capabilities: TScanCapabilities): Boolean;
var
  Caps, Profiles, Values: TStringArray;
  Index, Value, Known: LongInt;
  Source: string;
  Seen: Boolean;
begin
  Capabilities := Default(TScanCapabilities);
  Result := Pos('ScannerCapabilities', Xml) > 0;
  if not Result then
    Exit;
  Capabilities.MakeAndModel := XmlElement(Xml, 'MakeAndModel');
  Source := XmlElement(Xml, 'Platen');
  Capabilities.HasPlaten := Source <> '';
  if Source = '' then
    Source := XmlElement(Xml, 'Adf');
  Capabilities.HasFeeder := XmlElement(Xml, 'Adf') <> '';
  Caps := XmlElements(Source, 'MaxWidth');
  if Length(Caps) > 0 then
    Capabilities.MaximumWidth := StrToIntDef(Caps[0], 2550);
  Caps := XmlElements(Source, 'MaxHeight');
  if Length(Caps) > 0 then
    Capabilities.MaximumHeight := StrToIntDef(Caps[0], 3300);
  Profiles := XmlElements(Source, 'SettingProfile');
  for Index := 0 to High(Profiles) do
  begin
    for Source in XmlElements(Profiles[Index], 'ColorMode') do
      AddUnique(Capabilities.ColorModes, Source);
    for Source in XmlElements(Profiles[Index], 'DocumentFormatExt') do
      AddUnique(Capabilities.Formats, Source);
    for Source in XmlElements(Profiles[Index], 'DocumentFormat') do
      AddUnique(Capabilities.Formats, Source);
    Values := XmlElements(Profiles[Index], 'XResolution');
    for Source in Values do
    begin
      Value := StrToIntDef(Source, 0);
      Seen := False;
      for Known in Capabilities.Resolutions do
        if Known = Value then
          Seen := True;
      if (Value > 0) and not Seen then
        Insert(Value, Capabilities.Resolutions, Length(Capabilities.Resolutions));
    end;
  end;
  if Capabilities.MaximumWidth <= 0 then
    Capabilities.MaximumWidth := 2550;
  if Capabilities.MaximumHeight <= 0 then
    Capabilities.MaximumHeight := 3300;
end;

function ChooseScanSettings(const Capabilities: TScanCapabilities; Resolution: LongInt; const Mode, Format: string)
  : TScanSettings;
var
  Offered: LongInt;
begin
  Result := Default(TScanSettings);
  Result.Resolution := Resolution;
  if Length(Capabilities.Resolutions) > 0 then
  begin
    Result.Resolution := Capabilities.Resolutions[0];
    for Offered in Capabilities.Resolutions do
      if Abs(Offered - Resolution) < Abs(Result.Resolution - Resolution) then
        Result.Resolution := Offered;
  end;
  if SameText(Mode, 'gray') or SameText(Mode, 'grey') then
    Result.ColorMode := 'Grayscale8'
  else if SameText(Mode, 'lineart') then
    Result.ColorMode := 'BlackAndWhite1'
  else
    Result.ColorMode := 'RGB24';
  if (Length(Capabilities.ColorModes) > 0) and not TextHas(Capabilities.ColorModes, Result.ColorMode) then
    Result.ColorMode := Capabilities.ColorModes[0];
  if TextHas(Capabilities.Formats, Format) then
    Result.Format := Format
  else if TextHas(Capabilities.Formats, 'image/jpeg') or (Length(Capabilities.Formats) = 0) then
    Result.Format := 'image/jpeg'
  else
    Result.Format := Capabilities.Formats[0];
  if Capabilities.HasPlaten or not Capabilities.HasFeeder then
    Result.Source := 'Platen'
  else
    Result.Source := 'Feeder';
  Result.Width := Capabilities.MaximumWidth;
  Result.Height := Capabilities.MaximumHeight;
end;

function ScanSettingsXml(const Settings: TScanSettings): string;
begin
  Result := '<?xml version="1.0" encoding="UTF-8"?>'#10 +
    '<scan:ScanSettings xmlns:scan="' + EsclNamespace + '" xmlns:pwg="' + PwgNamespace + '">'#10 +
    '  <pwg:Version>2.63</pwg:Version>'#10 +
    '  <scan:Intent>Document</scan:Intent>'#10 +
    '  <pwg:ScanRegions>'#10 +
    '    <pwg:ScanRegion>'#10 +
    Format('      <pwg:Height>%d</pwg:Height>'#10, [Settings.Height]) +
    '      <pwg:ContentRegionUnits>escl:ThreeHundredthsOfInches</pwg:ContentRegionUnits>'#10 +
    Format('      <pwg:Width>%d</pwg:Width>'#10, [Settings.Width]) +
    '      <pwg:XOffset>0</pwg:XOffset>'#10 +
    '      <pwg:YOffset>0</pwg:YOffset>'#10 +
    '    </pwg:ScanRegion>'#10 +
    '  </pwg:ScanRegions>'#10 +
    '  <pwg:InputSource>' + Settings.Source + '</pwg:InputSource>'#10 +
    '  <scan:ColorMode>' + Settings.ColorMode + '</scan:ColorMode>'#10 +
    Format('  <scan:XResolution>%d</scan:XResolution>'#10, [Settings.Resolution]) +
    Format('  <scan:YResolution>%d</scan:YResolution>'#10, [Settings.Resolution]) +
    '  <pwg:DocumentFormat>' + Settings.Format + '</pwg:DocumentFormat>'#10 +
    '  <scan:DocumentFormatExt>' + Settings.Format + '</scan:DocumentFormatExt>'#10 +
    '</scan:ScanSettings>'#10;
end;

function LocationPath(const Location: string): string;
var
  Start: LongInt;
begin
  Result := Trim(Location);
  Start := Pos('://', Result);
  if Start > 0 then
  begin
    Result := Copy(Result, Start + 3, MaxInt);
    Start := Pos('/', Result);
    if Start > 0 then
      Result := Copy(Result, Start, MaxInt)
    else
      Result := '/';
  end;
  while (Length(Result) > 1) and (Result[Length(Result)] = '/') do
    Delete(Result, Length(Result), 1);
end;

end.
