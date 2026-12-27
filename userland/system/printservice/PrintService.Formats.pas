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
  What goes to the printer, decided from its attributes (IPP Everywhere,
  PWG 5100.14): the document as it is when the printer takes its format
  (document-format-supported), else rendered (Print.Render) and sent as
  PWG raster (image/pwg-raster: pwg-raster-document-resolution-supported,
  pwg-raster-document-type-supported) or Apple raster (image/urf:
  urf-supported's RSn and SRGB24/W8), else PDF made from text; on the
  media the printer defaults to (media-default: A4 when it names a4,
  else US letter). A legacy USB printer takes only what its device ID's
  command set names (PDF, PostScript, PWG raster) or raw data.
}
unit PrintService.Formats;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Ipp.Messages,
  Pwg.Raster,
  Print.Render;

type
  TPrintPlan = record
    { What is sent, its MIME type. }
    Data: TBytes;
    Format: string;
    Problem: string;
  end;

{ Data (of Format, or sniffed when Format is ''/octet-stream) made into
  what the printer whose attributes are Attributes takes. False with
  Plan.Problem if it cannot be. }
function PlanForIppPrinter(const Data: TBytes; Format: string; Attributes: TIppMessage; out Plan: TPrintPlan): Boolean;
function PlanForLegacyPrinter(const Data: TBytes; Format: string; const DeviceId: string;
  out Plan: TPrintPlan): Boolean;
{ The raster settings the printer asks for (resolution, colour). }
procedure ChooseRaster(Attributes: TIppMessage; const RasterFormat: string; out Resolution: LongInt;
  out IsColor: Boolean);
function ChooseMedia(Attributes: TIppMessage): TRasterMedia;

implementation

function Supports(Attributes: TIppMessage; const Format: string): Boolean;
var
  Attribute: TIppAttribute;
begin
  Attribute := nil;
  if Attributes <> nil then
    Attribute := Attributes.Find('document-format-supported');
  Result := (Attribute <> nil) and Attribute.HasText(Format);
end;

function ChooseMedia(Attributes: TIppMessage): TRasterMedia;
var
  Attribute: TIppAttribute;
begin
  Result := LetterMedia;
  if Attributes = nil then
    Exit;
  Attribute := Attributes.Find('media-default');
  if (Attribute <> nil) and (Pos('a4', LowerCase(Attribute.AsText)) > 0) then
    Result := A4Media;
end;

procedure ChooseRaster(Attributes: TIppMessage; const RasterFormat: string; out Resolution: LongInt;
  out IsColor: Boolean);
var
  Attribute: TIppAttribute;
  Index, Value, Code: LongInt;
  Text: string;
begin
  Resolution := 0;
  IsColor := False;
  if RasterFormat = FormatPwgRaster then
  begin
    Attribute := Attributes.Find('pwg-raster-document-resolution-supported');
    if Attribute <> nil then
      for Index := 0 to Attribute.Count - 1 do
        if (Attribute.Values[Index].Tag = IppTagResolution) and (Length(Attribute.Values[Index].Data) >= 9) then
        begin
          { The lowest at or above 300 dpi, else the highest. }
          Value := Attribute.AsInteger(Index);
          if Attribute.Values[Index].Data[8] = 4 then
            Value := Value * 254 div 100;
          if (Resolution = 0) or ((Value >= 300) and ((Resolution < 300) or (Value < Resolution))) or
             ((Resolution < 300) and (Value > Resolution)) then
            Resolution := Value;
        end;
    Attribute := Attributes.Find('pwg-raster-document-type-supported');
    IsColor := (Attribute <> nil) and Attribute.HasText('srgb_8');
  end
  else
  begin
    Attribute := Attributes.Find('urf-supported');
    if Attribute <> nil then
      for Index := 0 to Attribute.Count - 1 do
      begin
        Text := Attribute.AsText(Index);
        if Copy(Text, 1, 2) = 'RS' then
        begin
          { RS300-600: the first given. }
          Text := Copy(Text, 3, MaxInt);
          if Pos('-', Text) > 0 then
            Text := Copy(Text, 1, Pos('-', Text) - 1);
          Val(Text, Value, Code);
          if (Code = 0) and (Resolution = 0) then
            Resolution := Value;
        end
        else if Text = 'SRGB24' then
          IsColor := True;
      end;
  end;
  if Resolution <= 0 then
    Resolution := 300;
  { Wanted gray when the printer prints only that. }
  Attribute := Attributes.Find('print-color-mode-supported');
  if (Attribute <> nil) and not Attribute.HasText('color') then
    IsColor := False;
end;

function NormalFormat(const Data: TBytes; const Format: string): string;
begin
  if (Format = '') or (Format = FormatOctetStream) or (Format = 'auto') then
    Result := SniffDocumentFormat(Data)
  else
    Result := Format;
end;

function PlanForIppPrinter(const Data: TBytes; Format: string; Attributes: TIppMessage; out Plan: TPrintPlan): Boolean;
var
  Source: TBytes;
  RasterFormat: string;
  Resolution: LongInt;
  IsColor: Boolean;
  Pages: TRasterPages;
  Media: TRasterMedia;
begin
  Plan := Default(TPrintPlan);
  Format := NormalFormat(Data, Format);
  if Supports(Attributes, Format) then
  begin
    Plan.Data := Data;
    Plan.Format := Format;
    Exit(True);
  end;
  Media := ChooseMedia(Attributes);
  Source := Data;
  if Format = FormatText then
  begin
    SetLength(RasterFormat, Length(Data));
    if Length(Data) > 0 then
      Move(Data[0], RasterFormat[1], Length(Data));
    Source := TextToPdf(RasterFormat, Media);
    Format := FormatPdf;
    if Supports(Attributes, FormatPdf) then
    begin
      Plan.Data := Source;
      Plan.Format := FormatPdf;
      Exit(True);
    end;
  end;
  if Supports(Attributes, FormatPwgRaster) then
    RasterFormat := FormatPwgRaster
  else if Supports(Attributes, FormatUrf) then
    RasterFormat := FormatUrf
  else
  begin
    Plan.Problem := 'the printer takes none of PDF, PWG raster and URF, nor ' + Format;
    Exit(False);
  end;
  ChooseRaster(Attributes, RasterFormat, Resolution, IsColor);
  if not RenderDocument(Source, Format, Media, Resolution, IsColor, Pages, Plan.Problem) then
    Exit(False);
  if RasterFormat = FormatPwgRaster then
    Plan.Data := EncodePwgRaster(Pages, Media)
  else
    Plan.Data := EncodeUrf(Pages);
  Plan.Format := RasterFormat;
  Result := True;
end;

function PlanForLegacyPrinter(const Data: TBytes; Format: string; const DeviceId: string;
  out Plan: TPrintPlan): Boolean;
var
  Commands: string;
begin
  Plan := Default(TPrintPlan);
  Plan.Data := Data;
  if Format = FormatOctetStream then
  begin
    { Raw: the caller knows the printer's language. }
    Plan.Format := Format;
    Exit(True);
  end;
  Format := NormalFormat(Data, Format);
  Plan.Format := Format;
  Commands := UpperCase(DeviceId);
  if Format = FormatPdf then
    Result := Pos('PDF', Commands) > 0
  else if Format = FormatPostScript then
    Result := (Pos('POSTSCRIPT', Commands) > 0) or (Pos('PS', Commands) > 0)
  else if Format = FormatPwgRaster then
    Result := Pos('PWG', Commands) > 0
  else if Format = FormatUrf then
    Result := Pos('URF', Commands) > 0
  else
    { Text and what was asked to go as it is. }
    Result := (Format = FormatText) or (Format = FormatOctetStream);
  if not Result then
    Plan.Problem := 'this printer''s command set (' + DeviceId + ') takes no ' + Format;
end;

end.
