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
  Finding one's way in a document (ISO 32000-1, 12.3 and 12.5.6.5):
  destinations (explicit, or named in the catalog's /Dests or the
  /Dests name tree), the outline, link annotations with GoTo, URI and
  Named actions, and page labels (12.4.2).

  Trees are walked with limits: outlines at most MaximumOutlineItems
  items and MaximumTreeDepth deep, name and number trees likewise, and
  every walk keeps the nodes it has seen so a loop ends it.
}
unit Pdf.Navigation;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Classes,
  Pdf.Objects,
  Pdf.Document,
  Pdf.Geometry;

const
  MaximumOutlineItems = 100000;
  MaximumTreeDepth = 64;

type
  TDestinationKind = (DestinationNone, DestinationXyz, DestinationFit, DestinationFitWidth, DestinationFitHeight,
    DestinationFitRectangle);

  { Where a destination goes. Coordinates are page space; NaN means
    "keep the current one" (XYZ with null). }
  TPdfDestination = record
    PageIndex: LongInt;
    Kind: TDestinationKind;
    Left: Double;
    Top: Double;
    Right: Double;
    Bottom: Double;
    Zoom: Double;
  end;

  TPdfOutlineItem = class
  private
    FChildren: TList;
    function GetChild(Index: LongInt): TPdfOutlineItem;
    function GetChildCount: LongInt;
  public
    Title: string;
    Destination: TPdfDestination;
    Uri: string;
    { Shown expanded at first. }
    Open: Boolean;
    Bold: Boolean;
    Italic: Boolean;
    constructor Create;
    destructor Destroy; override;
    property Children[Index: LongInt]: TPdfOutlineItem read GetChild; default;
    property ChildCount: LongInt read GetChildCount;
  end;

  TLinkKind = (LinkDestination, LinkUri, LinkNamedAction, LinkOther);

  TPdfLink = record
    { The active area in page space. }
    Area: TPdfRectangle;
    Kind: TLinkKind;
    Destination: TPdfDestination;
    Uri: string;
    { NextPage, PrevPage, FirstPage, LastPage. }
    ActionName: string;
  end;
  TPdfLinks = array of TPdfLink;

  TPdfDocumentProperties = record
    Title: string;
    Author: string;
    Subject: string;
    Keywords: string;
    Creator: string;
    Producer: string;
    Created: string;
    Modified: string;
    Version: string;
    PageCount: LongInt;
    Encrypted: Boolean;
    Linearized: Boolean;
    Tagged: Boolean;
    HasForms: Boolean;
    FileSize: Int64;
  end;

function NoDestination: TPdfDestination;
{ An explicit destination array, a name or a string (named), or an
  action dictionary with /D. }
function ResolveDestination(Document: TPdfDocument; Value: TPdfObject): TPdfDestination;
{ The outline's root (its children are the top level); nil if none. }
function LoadOutline(Document: TPdfDocument): TPdfOutlineItem;
function PageLinks(Document: TPdfDocument; PageIndex: LongInt): TPdfLinks;
{ The label of a page (1-based numbers when the document has none). }
function PageLabel(Document: TPdfDocument; PageIndex: LongInt): string;
{ The page with a label (or a 1-based number), -1 if none. }
function FindPageByLabel(Document: TPdfDocument; const Text: string): LongInt;
function DocumentProperties(Document: TPdfDocument): TPdfDocumentProperties;
{ D:YYYYMMDDHHmmSSOHH'mm' as YYYY-MM-DD HH:MM:SS +HH:MM; the text as is
  when it is not a date. }
function FormatPdfDate(const Text: string): string;

implementation

uses
  Math,
  Pdf.TextStrings,
  Pdf.Parser;

function NoDestination: TPdfDestination;
begin
  Result.PageIndex := -1;
  Result.Kind := DestinationNone;
  Result.Left := NaN;
  Result.Top := NaN;
  Result.Right := NaN;
  Result.Bottom := NaN;
  Result.Zoom := NaN;
end;

constructor TPdfOutlineItem.Create;
begin
  inherited Create;
  FChildren := TList.Create;
  Destination := NoDestination;
end;

destructor TPdfOutlineItem.Destroy;
var
  Index: LongInt;
begin
  for Index := 0 to FChildren.Count - 1 do
    TPdfOutlineItem(FChildren[Index]).Free;
  FChildren.Free;
  inherited Destroy;
end;

function TPdfOutlineItem.GetChild(Index: LongInt): TPdfOutlineItem;
begin
  Result := TPdfOutlineItem(FChildren[Index]);
end;

function TPdfOutlineItem.GetChildCount: LongInt;
begin
  Result := FChildren.Count;
end;

{ Looks Key up in a name tree (7.9.6). }
function NameTreeLookup(Document: TPdfDocument; Node: TPdfObject; const Key: RawByteString;
  Depth: LongInt): TPdfObject;
var
  Names, Kids, Limits, Kid: TPdfObject;
  Index: LongInt;
begin
  Result := nil;
  Node := Document.Resolve(Node);
  if (Node = nil) or not Node.IsDictionaryLike or (Depth > MaximumTreeDepth) then
    Exit;
  Names := Document.GetArray(Node, 'Names');
  if Names <> nil then
  begin
    Index := 0;
    while Index + 1 < Names.Count do
    begin
      if (Document.ArrayItem(Names, Index) <> nil) and (Document.ArrayItem(Names, Index).Text = Key) then
        Exit(Names[Index + 1]);
      Inc(Index, 2);
    end;
  end;
  Kids := Document.GetArray(Node, 'Kids');
  if Kids = nil then
    Exit;
  for Index := 0 to Min(Kids.Count, 10000) - 1 do
  begin
    Kid := Document.ArrayItem(Kids, Index);
    if (Kid = nil) or (Kid = Node) then
      Continue;
    Limits := Document.GetArray(Kid, 'Limits');
    if (Limits <> nil) and (Limits.Count >= 2) and (Document.ArrayItem(Limits, 0) <> nil) and
      (Document.ArrayItem(Limits, 1) <> nil) then
      if (Key < Document.ArrayItem(Limits, 0).Text) or (Key > Document.ArrayItem(Limits, 1).Text) then
        Continue;
    Result := NameTreeLookup(Document, Kid, Key, Depth + 1);
    if Result <> nil then
      Exit;
  end;
end;

function NamedDestination(Document: TPdfDocument; const Name: RawByteString): TPdfObject;
var
  Dests, Names: TPdfObject;
begin
  Result := nil;
  Dests := Document.GetDictionary(Document.Catalog, 'Dests');
  if Dests <> nil then
    Result := Document.Get(Dests, Name);
  if Result = nil then
  begin
    Names := Document.GetDictionary(Document.Catalog, 'Names');
    if Names <> nil then
      Result := NameTreeLookup(Document, Document.Get(Names, 'Dests'), Name, 0);
  end;
end;

function ResolveDestinationAt(Document: TPdfDocument; Value: TPdfObject; Depth: LongInt): TPdfDestination;
var
  Target: TPdfObject;
  Kind: string;

  function Coordinate(Index: LongInt): Double;
  var
    Item: TPdfObject;
  begin
    Item := Document.ArrayItem(Value, Index);
    if (Item = nil) or (Item.Kind <> PdfNumber) then
      Result := NaN
    else
      Result := Item.NumberValue;
  end;

begin
  Result := NoDestination;
  Value := Document.Resolve(Value);
  if (Value = nil) or (Depth > 4) then
    Exit;
  if (Value.Kind = PdfName) or (Value.Kind = PdfString) then
  begin
    Result := ResolveDestinationAt(Document, NamedDestination(Document, Value.Text), Depth + 1);
    Exit;
  end;
  if Value.IsDictionaryLike then
  begin
    Result := ResolveDestinationAt(Document, Document.Get(Value, 'D'), Depth + 1);
    Exit;
  end;
  if (Value.Kind <> PdfArray) or (Value.Count < 1) then
    Exit;
  Target := Value[0];
  if Target.Kind = PdfReference then
    Result.PageIndex := Document.PageIndexOfObject(Target.ReferenceNumber)
  else if Target.Kind = PdfNumber then
    { Remote-style page numbers (0-based), used by some writers. }
    Result.PageIndex := Trunc(Max(-1, Min(Document.PageCount - 1, Target.NumberValue)))
  else if Target.IsDictionaryLike then
    Result.PageIndex := Document.PageIndexOfDictionary(Target);
  if Result.PageIndex < 0 then
    Exit;
  Kind := '';
  if Document.ArrayItem(Value, 1) <> nil then
    Kind := Document.ArrayItem(Value, 1).Text;
  if Kind = 'XYZ' then
  begin
    Result.Kind := DestinationXyz;
    Result.Left := Coordinate(2);
    Result.Top := Coordinate(3);
    Result.Zoom := Coordinate(4);
    { Null (NaN here) or 0: keep the zoom. NaN is tested first, comparing
      it traps with invalid-operation exceptions unmasked. }
    if not IsNan(Result.Zoom) and (Result.Zoom = 0) then
      Result.Zoom := NaN;
  end
  else if (Kind = 'FitH') or (Kind = 'FitBH') then
  begin
    Result.Kind := DestinationFitWidth;
    Result.Top := Coordinate(2);
  end
  else if (Kind = 'FitV') or (Kind = 'FitBV') then
  begin
    Result.Kind := DestinationFitHeight;
    Result.Left := Coordinate(2);
  end
  else if Kind = 'FitR' then
  begin
    Result.Kind := DestinationFitRectangle;
    Result.Left := Coordinate(2);
    Result.Bottom := Coordinate(3);
    Result.Right := Coordinate(4);
    Result.Top := Coordinate(5);
  end
  else
    Result.Kind := DestinationFit;
end;

function ResolveDestination(Document: TPdfDocument; Value: TPdfObject): TPdfDestination;
begin
  Result := ResolveDestinationAt(Document, Value, 0);
end;

{ An action's destination or URI. }
procedure ReadAction(Document: TPdfDocument; Action: TPdfObject; var Destination: TPdfDestination; var Uri: string;
  var Kind: TLinkKind; var ActionName: string);
var
  ActionType: string;
begin
  Action := Document.Resolve(Action);
  Kind := LinkOther;
  if (Action = nil) or not Action.IsDictionaryLike then
    Exit;
  ActionType := Document.GetName(Action, 'S');
  if ActionType = 'GoTo' then
  begin
    Destination := ResolveDestination(Document, Document.Get(Action, 'D'));
    if Destination.PageIndex >= 0 then
      Kind := LinkDestination;
  end
  else if ActionType = 'URI' then
  begin
    Uri := Document.GetString(Action, 'URI');
    Kind := LinkUri;
  end
  else if ActionType = 'Named' then
  begin
    ActionName := Document.GetName(Action, 'N');
    Kind := LinkNamedAction;
  end
  else if ActionType = 'Launch' then
  begin
    { A file to open: only shown, never run. }
    Uri := Document.GetString(Action, 'F');
    Kind := LinkOther;
  end;
end;

procedure ReadOutlineChildren(Document: TPdfDocument; Parent: TPdfOutlineItem; Node: TPdfObject; Depth: LongInt;
  Seen: TList; var Total: LongInt);
var
  Child: TPdfObject;
  Item: TPdfOutlineItem;
  Kind: TLinkKind;
  ActionName: string;
  Flags: Int64;
begin
  if Depth > MaximumTreeDepth then
    Exit;
  Child := Document.GetDictionary(Node, 'First');
  while (Child <> nil) and (Total < MaximumOutlineItems) and (Seen.IndexOf(Child) < 0) do
  begin
    Seen.Add(Child);
    Inc(Total);
    Item := TPdfOutlineItem.Create;
    Parent.FChildren.Add(Item);
    Item.Title := PdfTextString(Document.GetString(Child, 'Title'));
    Item.Open := Document.GetInteger(Child, 'Count', 0) > 0;
    Flags := Document.GetInteger(Child, 'F', 0);
    Item.Italic := (Flags and 1) <> 0;
    Item.Bold := (Flags and 2) <> 0;
    if Document.Get(Child, 'Dest') <> nil then
      Item.Destination := ResolveDestination(Document, Document.Get(Child, 'Dest'))
    else
    begin
      ActionName := '';
      ReadAction(Document, Document.Get(Child, 'A'), Item.Destination, Item.Uri, Kind, ActionName);
    end;
    ReadOutlineChildren(Document, Item, Child, Depth + 1, Seen, Total);
    Child := Document.GetDictionary(Child, 'Next');
  end;
end;

function LoadOutline(Document: TPdfDocument): TPdfOutlineItem;
var
  Outlines: TPdfObject;
  Seen: TList;
  Total: LongInt;
begin
  Result := nil;
  Outlines := Document.GetDictionary(Document.Catalog, 'Outlines');
  if Outlines = nil then
    Exit;
  Result := TPdfOutlineItem.Create;
  Seen := TList.Create;
  try
    Total := 0;
    ReadOutlineChildren(Document, Result, Outlines, 0, Seen, Total);
  finally
    Seen.Free;
  end;
  if Result.ChildCount = 0 then
    FreeAndNil(Result);
end;

function PageLinks(Document: TPdfDocument; PageIndex: LongInt): TPdfLinks;
var
  Annotations, Annotation: TPdfObject;
  Index, Count: LongInt;
  Link: TPdfLink;
begin
  Result := nil;
  if (PageIndex < 0) or (PageIndex >= Document.PageCount) then
    Exit;
  Annotations := Document.GetArray(Document.Pages[PageIndex].Dictionary, 'Annots');
  if Annotations = nil then
    Exit;
  Count := 0;
  for Index := 0 to Min(Annotations.Count, 10000) - 1 do
  begin
    Annotation := Document.ArrayItem(Annotations, Index);
    if (Annotation = nil) or not Annotation.IsDictionaryLike or (Document.GetName(Annotation, 'Subtype') <> 'Link') then
      Continue;
    if not Document.GetRectangle(Annotation, 'Rect', Link.Area) then
      Continue;
    Link.Destination := NoDestination;
    Link.Uri := '';
    Link.ActionName := '';
    Link.Kind := LinkOther;
    if Document.Get(Annotation, 'Dest') <> nil then
    begin
      Link.Destination := ResolveDestination(Document, Document.Get(Annotation, 'Dest'));
      if Link.Destination.PageIndex >= 0 then
        Link.Kind := LinkDestination;
    end
    else
      ReadAction(Document, Document.Get(Annotation, 'A'), Link.Destination, Link.Uri, Link.Kind, Link.ActionName);
    if Link.Kind = LinkOther then
      Continue;
    SetLength(Result, Count + 1);
    Result[Count] := Link;
    Inc(Count);
  end;
end;

{ ---- Page labels ---- }

function RomanNumeral(Value: LongInt; Upper: Boolean): string;
const
  Values: array[0..12] of LongInt = (1000, 900, 500, 400, 100, 90, 50, 40, 10, 9, 5, 4, 1);
  Symbols: array[0..12] of string = ('m', 'cm', 'd', 'cd', 'c', 'xc', 'l', 'xl', 'x', 'ix', 'v', 'iv', 'i');
var
  Index: LongInt;
begin
  Result := '';
  if (Value <= 0) or (Value > 100000) then
    Exit(IntToStr(Value));
  for Index := 0 to High(Values) do
    while Value >= Values[Index] do
    begin
      Result := Result + Symbols[Index];
      Dec(Value, Values[Index]);
    end;
  if Upper then
    Result := UpperCase(Result);
end;

function LetterNumeral(Value: LongInt; Upper: Boolean): string;
var
  Letter: Char;
begin
  if (Value <= 0) or (Value > 26 * 1000) then
    Exit(IntToStr(Value));
  if Upper then
    Letter := Chr(Ord('A') + (Value - 1) mod 26)
  else
    Letter := Chr(Ord('a') + (Value - 1) mod 26);
  Result := StringOfChar(Letter, (Value - 1) div 26 + 1);
end;

{ The label dictionary in force for a page and the page it starts on. }
function FindLabelRange(Document: TPdfDocument; Node: TPdfObject; PageIndex, Depth: LongInt;
  var Start: LongInt; var Dictionary: TPdfObject): Boolean;
var
  Nums, Kids: TPdfObject;
  Index, Key: LongInt;
begin
  Result := False;
  Node := Document.Resolve(Node);
  if (Node = nil) or not Node.IsDictionaryLike or (Depth > MaximumTreeDepth) then
    Exit;
  Nums := Document.GetArray(Node, 'Nums');
  if Nums <> nil then
  begin
    Index := 0;
    while Index + 1 < Nums.Count do
    begin
      Key := Trunc(Max(-1, Min(MaxLongInt, Document.ArrayNumber(Nums, Index, -1))));
      if (Key <= PageIndex) and (Key >= Start) then
      begin
        Start := Key;
        Dictionary := Document.ArrayItem(Nums, Index + 1);
        Result := True;
      end;
      Inc(Index, 2);
    end;
  end;
  Kids := Document.GetArray(Node, 'Kids');
  if Kids <> nil then
    for Index := 0 to Min(Kids.Count, 10000) - 1 do
      if Document.ArrayItem(Kids, Index) <> Node then
        if FindLabelRange(Document, Kids[Index], PageIndex, Depth + 1, Start, Dictionary) then
          Result := True;
end;

function PageLabel(Document: TPdfDocument; PageIndex: LongInt): string;
var
  Labels, Dictionary: TPdfObject;
  Start, Number: LongInt;
  Style: string;
begin
  Result := IntToStr(PageIndex + 1);
  Labels := Document.GetDictionary(Document.Catalog, 'PageLabels');
  if Labels = nil then
    Exit;
  Start := -1;
  Dictionary := nil;
  if not FindLabelRange(Document, Labels, PageIndex, 0, Start, Dictionary) or (Dictionary = nil) or
    not Dictionary.IsDictionaryLike then
    Exit;
  Number := Trunc(Max(1, Min(1000000, Document.GetNumber(Dictionary, 'St', 1)))) + PageIndex - Start;
  Style := Document.GetName(Dictionary, 'S');
  Result := PdfTextString(Document.GetString(Dictionary, 'P'));
  if Style = 'D' then
    Result := Result + IntToStr(Number)
  else if Style = 'R' then
    Result := Result + RomanNumeral(Number, True)
  else if Style = 'r' then
    Result := Result + RomanNumeral(Number, False)
  else if Style = 'A' then
    Result := Result + LetterNumeral(Number, True)
  else if Style = 'a' then
    Result := Result + LetterNumeral(Number, False);
end;

function FindPageByLabel(Document: TPdfDocument; const Text: string): LongInt;
var
  Index, Number: LongInt;
begin
  for Index := 0 to Document.PageCount - 1 do
    if SameText(PageLabel(Document, Index), Trim(Text)) then
      Exit(Index);
  Number := StrToIntDef(Trim(Text), 0);
  if (Number >= 1) and (Number <= Document.PageCount) then
    Exit(Number - 1);
  Result := -1;
end;

{ ---- Properties ---- }

function FormatPdfDate(const Text: string): string;
var
  Digits: string;
  Position: LongInt;

  function Part(Count: LongInt; const Default: string): string;
  begin
    if (Position + Count - 1 <= Length(Digits)) and (Copy(Digits, Position, Count) <> '') then
    begin
      Result := Copy(Digits, Position, Count);
      Inc(Position, Count);
    end
    else
      Result := Default;
  end;

var
  Year, Month, Day, Hour, Minute, Second, Zone: string;
  Index: LongInt;
begin
  Result := Text;
  Digits := Text;
  if Copy(Digits, 1, 2) = 'D:' then
    Delete(Digits, 1, 2);
  if (Length(Digits) < 4) then
    Exit;
  for Index := 1 to 4 do
    if not (Digits[Index] in ['0'..'9']) then
      Exit;
  Position := 1;
  Year := Part(4, '');
  Month := Part(2, '01');
  Day := Part(2, '01');
  Hour := Part(2, '00');
  Minute := Part(2, '00');
  Second := Part(2, '00');
  Zone := '';
  if Position <= Length(Digits) then
  begin
    case Digits[Position] of
      'Z': Zone := ' UTC';
      '+', '-':
        Zone := ' ' + Digits[Position] + Copy(Digits, Position + 1, 2) + ':' +
          StringReplace(Copy(Digits, Position + 4, 2), '''', '', [rfReplaceAll]);
    end;
  end;
  Result := Year + '-' + Month + '-' + Day + ' ' + Hour + ':' + Minute + ':' + Second + Zone;
end;

function MetadataTitle(Document: TPdfDocument): string;
var
  Metadata: TPdfObject;
  Data: TBytes;
  Text: string;
  Start, Finish, Item: LongInt;
begin
  Result := '';
  Metadata := Document.Get(Document.Catalog, 'Metadata');
  if (Metadata = nil) or (Metadata.Kind <> PdfStream) then
    Exit;
  Data := Document.StreamData(Metadata);
  SetString(Text, PAnsiChar(PByte(Data)), Min(Length(Data), 1024 * 1024));
  { dc:title holds an rdf:Alt whose first rdf:li is the title. }
  Start := Pos('<dc:title', Text);
  if Start = 0 then
    Exit;
  Item := Pos('<rdf:li', Copy(Text, Start, 4096));
  if Item = 0 then
    Exit;
  Start := Start + Item - 1;
  Start := Start + Pos('>', Copy(Text, Start, 4096));
  Finish := Pos('</rdf:li>', Copy(Text, Start, 65536));
  if Finish = 0 then
    Exit;
  Result := Copy(Text, Start, Finish - 1);
  Result := StringReplace(Result, '&lt;', '<', [rfReplaceAll]);
  Result := StringReplace(Result, '&gt;', '>', [rfReplaceAll]);
  Result := StringReplace(Result, '&quot;', '"', [rfReplaceAll]);
  Result := StringReplace(Result, '&apos;', '''', [rfReplaceAll]);
  Result := StringReplace(Result, '&amp;', '&', [rfReplaceAll]);
end;

function DocumentProperties(Document: TPdfDocument): TPdfDocumentProperties;
var
  Info, MarkInfo: TPdfObject;

  function InfoText(const Key: string): string;
  begin
    if Info = nil then
      Result := ''
    else
      Result := PdfTextString(Document.GetString(Info, Key));
  end;

begin
  Info := Document.Info;
  Result.Title := InfoText('Title');
  if Result.Title = '' then
    Result.Title := MetadataTitle(Document);
  Result.Author := InfoText('Author');
  Result.Subject := InfoText('Subject');
  Result.Keywords := InfoText('Keywords');
  Result.Creator := InfoText('Creator');
  Result.Producer := InfoText('Producer');
  Result.Created := FormatPdfDate(InfoText('CreationDate'));
  Result.Modified := FormatPdfDate(InfoText('ModDate'));
  Result.Version := Document.Version;
  Result.PageCount := Document.PageCount;
  Result.Encrypted := Document.Security <> nil;
  Result.Linearized := FindBytes(PByte(Document.Data), 0, Min(Length(Document.Data), 2048), '/Linearized') >= 0;
  MarkInfo := Document.GetDictionary(Document.Catalog, 'MarkInfo');
  Result.Tagged := (MarkInfo <> nil) and Document.GetBoolean(MarkInfo, 'Marked', False);
  Result.HasForms := Document.GetDictionary(Document.Catalog, 'AcroForm') <> nil;
  Result.FileSize := Length(Document.Data);
end;

end.
