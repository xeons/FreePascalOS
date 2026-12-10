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

  The grid follows uBlock Origin's popup (https://github.com/gorhill/uBlock),
  Copyright (C) 2014-present Raymond Hill, GPLv3.
}

{
  The dynamic filtering grid of the content blocker's pop-up, as uBO's
  "more" pane: a row for every request type (all, images, 3rd-party,
  inline scripts, 1st-party scripts, 3rd-party scripts and frames) and
  one for every domain the page connected to, with the requests counted
  (blocked / allowed) and two cells - the global rule (every site) and
  the local rule (this site). A cell is red where requests are blocked,
  green where allowed and grey for noop; strong where the cell has a
  rule of its own, pale where a broader rule decides. Pressing a cell's
  left third allows, its middle noop, its right third blocks; pressing
  the action the cell already has removes the rule.
}
unit Browser.BlockerGrid;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Classes,
  Drawing.Rectangles,
  Drawing.Canvas,
  Controls.Base,
  ContentBlocking.DynamicRules,
  Browser.BlockerPages;

type
  TFirewallGridRow = record
    Caption: string;
    { The rule's destination ("*" for a type row) and type. }
    Destination: string;
    TypeName: string;
    Blocked, Allowed: Integer;
    Indent: Boolean;
  end;

  TFirewallGrid = class(TControl)
  private
    FRows: array of TFirewallGridRow;
    FSiteHostname: string;
    FOnChanged: TControlEvent;
    function RowHeight: LongInt;
    function CellBox(Row, Column: Integer): TRectangle;
    procedure PaintCell(var Canvas: TCanvas; Row, Column: Integer);
  protected
    procedure Paint(var Canvas: TCanvas); override;
    procedure PointerDown(X, Y: LongInt; Button: LongWord); override;
  public
    { The rows for the page of SiteHostname with Stats (nil: none). }
    procedure Fill(const SiteHostname: string; Stats: TBlockerPageStats);
    { Logical units the rows need. }
    function NeededHeight: LongInt;
    { The destinations shown (for commit and revert). }
    function Destinations: TStringArray;
    property OnChanged: TControlEvent read FOnChanged write FOnChanged;
  end;

implementation

uses
  Drawing.Colors,
  Windowing.Theme,
  Windowing.Connection,
  Controls.Text,
  Controls.OutlinedParts,
  ContentBlocking.Hostnames,
  Browser.BlockerService;

const
  LogicalRowHeight = 20;
  CellWidth = 44;
  CountWidth = 64;

  TypeRows: array[0..6] of record
    Caption, TypeName: string;
  end = (
    (Caption: 'All'; TypeName: '*'),
    (Caption: 'Images'; TypeName: 'image'),
    (Caption: '3rd-party'; TypeName: '3p'),
    (Caption: 'Inline scripts'; TypeName: 'inline-script'),
    (Caption: '1st-party scripts'; TypeName: '1p-script'),
    (Caption: '3rd-party scripts'; TypeName: '3p-script'),
    (Caption: '3rd-party frames'; TypeName: '3p-frame'));

function TFirewallGrid.RowHeight: LongInt;
begin
  Result := Scaled(LogicalRowHeight);
end;

function TFirewallGrid.CellBox(Row, Column: Integer): TRectangle;
var
  Width: LongInt;
begin
  Width := RectangleWidth(PixelBounds);
  Result := MakeRectangle(Width - Scaled(CellWidth) * (2 - Column) - Scaled(4), Row * RowHeight + Scaled(1),
    Scaled(CellWidth) - Scaled(2), RowHeight - Scaled(2));
end;

{ A hostname's labels the other way round: sorting by it groups a
  domain with its subdomains. }
function ReversedLabels(const Hostname: string): string;
var
  Parts: TStringArray;
  Index: Integer;
begin
  Parts := Hostname.Split(['.']);
  Result := '';
  for Index := High(Parts) downto 0 do
  begin
    if Result <> '' then
      Result := Result + '.';
    Result := Result + Parts[Index];
  end;
end;

procedure TFirewallGrid.Fill(const SiteHostname: string; Stats: TBlockerPageStats);
var
  Index, Count: Integer;
  Names: TStringList;
  Domain: TDomainCount;
begin
  FSiteHostname := SiteHostname;
  FRows := nil;
  SetLength(FRows, Length(TypeRows));
  for Index := 0 to High(TypeRows) do
  begin
    FRows[Index].Caption := TypeRows[Index].Caption;
    FRows[Index].Destination := '*';
    FRows[Index].TypeName := TypeRows[Index].TypeName;
    FRows[Index].Indent := Index > 0;
  end;
  if Stats <> nil then
  begin
    FRows[0].Blocked := Stats.Blocked;
    FRows[0].Allowed := Stats.Allowed;
    Names := TStringList.Create;
    try
      Names.Sorted := True;
      for Index := 0 to Stats.DomainCount - 1 do
        Names.AddObject(ReversedLabels(Stats.Domain(Index).Hostname), TObject(PtrInt(Index)));
      Count := Length(FRows);
      SetLength(FRows, Count + Names.Count);
      for Index := 0 to Names.Count - 1 do
      begin
        Domain := Stats.Domain(PtrInt(Names.Objects[Index]));
        FRows[Count + Index].Caption := Domain.Hostname;
        FRows[Count + Index].Destination := Domain.Hostname;
        FRows[Count + Index].TypeName := '*';
        FRows[Count + Index].Blocked := Domain.Blocked;
        FRows[Count + Index].Allowed := Domain.Allowed;
      end;
    finally
      Names.Free;
    end;
  end;
  Invalidate;
end;

function TFirewallGrid.NeededHeight: LongInt;
begin
  Result := Length(FRows) * LogicalRowHeight + 2;
end;

function TFirewallGrid.Destinations: TStringArray;
var
  Index: Integer;
begin
  Result := nil;
  for Index := 0 to High(FRows) do
    if FRows[Index].Destination <> '*' then
      Insert(FRows[Index].Destination, Result, Length(Result));
end;

function ActionColor(Action: TDynamicAction; Own: Boolean): TColor;
begin
  case Action of
    DynamicBlock:
      if Own then Result := $FFD9372B else Result := $FFF2B8B2;
    DynamicAllow:
      if Own then Result := $FF2E9E3E else Result := $FFB8E2BE;
    DynamicNoop:
      if Own then Result := $FF7A808C else Result := $FFD5D8DE;
  else
    Result := Theme.Field;
  end;
end;

procedure TFirewallGrid.PaintCell(var Canvas: TCanvas; Row, Column: Integer);
var
  Source: string;
  Own, Decided: TDynamicAction;
  Box: TRectangle;
begin
  if Column = 0 then
    Source := '*'
  else
    Source := FSiteHostname;
  Box := CellBox(Row, Column);
  if (Column = 1) and (FSiteHostname = '') then
  begin
    FillRoundedBox(Canvas, Box, Scaled(3), Theme.Face);
    Exit;
  end;
  Own := BlockerService.CellAction(Source, FRows[Row].Destination, FRows[Row].TypeName);
  Decided := BlockerService.EvaluatedAction(Source, FRows[Row].Destination, FRows[Row].TypeName);
  { Rows of domains the page has no requests for from that source are
    still shown: the evaluation is what a request would meet. }
  FillRoundedBox(Canvas, Box, Scaled(3), ActionColor(Decided, Own <> DynamicNone));
  DrawRoundedOutline(Canvas, Box, Scaled(3), 1, Theme.Shadow);
end;

procedure TFirewallGrid.Paint(var Canvas: TCanvas);
var
  Row: Integer;
  Box, TextBox: TRectangle;
  Counts: string;
  Width: LongInt;
begin
  Width := RectangleWidth(PixelBounds);
  Box := MakeRectangle(0, 0, Width, RectangleHeight(PixelBounds));
  FillRectangle(Canvas, Box, Theme.Field);
  for Row := 0 to High(FRows) do
  begin
    if Row mod 2 = 1 then
      FillRectangle(Canvas, MakeRectangle(0, Row * RowHeight, Width, RowHeight), Theme.Face);
    TextBox := MakeRectangle(Scaled(6), Row * RowHeight, Width - Scaled(CellWidth * 2 + CountWidth + 12), RowHeight);
    if FRows[Row].Indent then
      Inc(TextBox.Left, Scaled(10));
    if Row = 0 then
      DrawTextInBox(Canvas, ControlBoldFace, FRows[Row].Caption, TextBox, AlignTextLeft, Theme.FieldText)
    else
      DrawTextInBox(Canvas, ControlFace, FRows[Row].Caption, TextBox, AlignTextLeft, Theme.FieldText);
    if (FRows[Row].Blocked > 0) or (FRows[Row].Allowed > 0) then
    begin
      Counts := IntToStr(FRows[Row].Blocked) + ' / ' + IntToStr(FRows[Row].Allowed);
      DrawTextInBox(Canvas, ControlFace, Counts, MakeRectangle(Width - Scaled(CellWidth * 2 + CountWidth + 6),
        Row * RowHeight, Scaled(CountWidth), RowHeight), AlignTextRight, Theme.DisabledText);
    end;
    PaintCell(Canvas, Row, 0);
    PaintCell(Canvas, Row, 1);
  end;
end;

procedure TFirewallGrid.PointerDown(X, Y: LongInt; Button: LongWord);
var
  Row, Column: Integer;
  Box: TRectangle;
  Source: string;
  Wanted: TDynamicAction;
begin
  inherited PointerDown(X, Y, Button);
  Row := Y div RowHeight;
  if (Row < 0) or (Row > High(FRows)) then
    Exit;
  for Column := 0 to 1 do
  begin
    Box := CellBox(Row, Column);
    if (X < Box.Left) or (X >= Box.Right) then
      Continue;
    if Column = 0 then
      Source := '*'
    else
      Source := FSiteHostname;
    if Source = '' then
      Exit;
    if X < Box.Left + RectangleWidth(Box) div 3 then
      Wanted := DynamicAllow
    else if X < Box.Left + RectangleWidth(Box) * 2 div 3 then
      Wanted := DynamicNoop
    else
      Wanted := DynamicBlock;
    if BlockerService.CellAction(Source, FRows[Row].Destination, FRows[Row].TypeName) = Wanted then
      Wanted := DynamicNone;
    BlockerService.SetCell(Source, FRows[Row].Destination, FRows[Row].TypeName, Wanted);
    Invalidate;
    if Assigned(FOnChanged) then
      FOnChanged(Self);
    Exit;
  end;
end;

end.
