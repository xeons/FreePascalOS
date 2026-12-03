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
  The primary selection: what was last selected, in any program, which
  a click of the middle button pastes elsewhere (select to copy). It is
  kept apart from the clipboard (DataSourcePrimary) and works the same
  way: the program that selected last owns it and gives its formats when
  someone asks; another program's selection takes it over (that program
  is told, and forgets its offer). Nothing is pasted from it but by the
  middle button, and the clipboard is never touched.
}
unit Windowing.PrimarySelection;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Windowing.DataTransfer;

{ Offer becomes the primary selection (owned by this unit from now on). }
procedure WritePrimarySelection(Offer: TDataOffer);
procedure WritePrimarySelectionText(const Text: string);
{ Nothing selected here any more (only if this program owns it). }
procedure ClearPrimarySelection;
function OwnsPrimarySelection: Boolean;
function ReadPrimarySelection(Format: LongWord; out Data: TBytes): Boolean;
function ReadPrimarySelectionText(out Text: string): Boolean;

implementation

uses
  Windowing.Protocol;

procedure WritePrimarySelection(Offer: TDataOffer);
begin
  OfferData(DataSourcePrimary, Offer);
end;

procedure WritePrimarySelectionText(const Text: string);
var
  Offer: TDataOffer;
begin
  if Text = '' then
    Exit;
  Offer := TDataOffer.Create;
  Offer.Add(DataFormatText, TextToBytes(Text));
  WritePrimarySelection(Offer);
end;

procedure ClearPrimarySelection;
begin
  if OwnsPrimarySelection then
    OfferData(DataSourcePrimary, nil);
end;

function OwnsPrimarySelection: Boolean;
begin
  Result := CurrentOffer(DataSourcePrimary) <> nil;
end;

function ReadPrimarySelection(Format: LongWord; out Data: TBytes): Boolean;
begin
  Result := AskData(DataSourcePrimary, Format, Data);
end;

function ReadPrimarySelectionText(out Text: string): Boolean;
var
  Data: TBytes;
begin
  Result := ReadPrimarySelection(DataFormatText, Data);
  Text := BytesToText(Data);
end;

end.
