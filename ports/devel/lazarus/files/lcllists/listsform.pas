{ The form of lcllists. Every action is told on the standard output
  ("lcllists: ..."):

  - a list box drawn by the program (lbOwnerDrawVariable) whose items
    are as high as OnMeasureItem says: "variable N" when one is picked;
  - a list box in three columns (Columns): "column NAME";
  - a list box wider than itself (ScrollWidth): "wide N";
  - a combo box drawn by the program with items of varying heights
    (csOwnerDrawVariable): "combo NAME";
  - a check list with a header and a disabled item, which neither click
    nor Space toggles: "check NAME True|False"; Sort sorts it and tells
    every item's state ("sorted A=..,B=..");
  - a memo whose lines are added, appended, inserted and deleted when
    the form shows: "memo N: line|line|...". }
unit ListsForm;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Types, Forms, Controls, Graphics, StdCtrls, CheckLst, LCLType;

type

  { TListsForm }

  TListsForm = class(TForm)
    procedure FormCreate(Sender: TObject);
    procedure FormShow(Sender: TObject);
  private
    FVariable: TListBox;
    FColumns: TListBox;
    FWide: TListBox;
    FCombo: TComboBox;
    FChecks: TCheckListBox;
    FSort: TButton;
    FMemo: TMemo;
    procedure Tell(const What: string);
    procedure TellPlace(const ControlName: string; Control: TControl);
    procedure VariableMeasure(Control: TWinControl; Index: Integer; var AHeight: Integer);
    procedure VariableDraw(Control: TWinControl; Index: Integer; ARect: TRect; State: TOwnerDrawState);
    procedure VariableClick(Sender: TObject);
    procedure ColumnsClick(Sender: TObject);
    procedure WideClick(Sender: TObject);
    procedure ComboMeasure(Control: TWinControl; Index: Integer; var AHeight: Integer);
    procedure ComboDraw(Control: TWinControl; Index: Integer; ARect: TRect; State: TOwnerDrawState);
    procedure ComboChange(Sender: TObject);
    procedure ChecksClickCheck(Sender: TObject);
    procedure SortClick(Sender: TObject);
    function MemoText: string;
  end;

var
  MainListsForm: TListsForm;

implementation

{$R *.lfm}

const
  Colours: array[0..5] of TColor = (clRed, clGreen, clBlue, clOlive, clPurple, clTeal);

{ TListsForm }

procedure TListsForm.Tell(const What: string);
begin
  WriteLn('lcllists: ', What);
  Flush(Output);
end;

procedure TListsForm.TellPlace(const ControlName: string; Control: TControl);
var
  TopLeft: TPoint;
begin
  TopLeft := Control.ClientToScreen(Types.Point(0, 0));
  Tell(Format('place %s %d %d %d %d', [ControlName, TopLeft.X, TopLeft.Y, Control.Width, Control.Height]));
end;

procedure TListsForm.FormCreate(Sender: TObject);
var
  Index: Integer;

  function MakeLabel(X, Y: Integer; const Text: string): TLabel;
  begin
    Result := TLabel.Create(Self);
    Result.Parent := Self;
    Result.SetBounds(X, Y, 180, 16);
    Result.Caption := Text;
  end;

begin
  MakeLabel(10, 8, 'Own heights');
  FVariable := TListBox.Create(Self);
  FVariable.Parent := Self;
  FVariable.SetBounds(10, 28, 190, 170);
  FVariable.Style := lbOwnerDrawVariable;
  FVariable.OnMeasureItem := @VariableMeasure;
  FVariable.OnDrawItem := @VariableDraw;
  for Index := 0 to 9 do
    FVariable.Items.Add('Item ' + IntToStr(Index));
  FVariable.OnClick := @VariableClick;

  MakeLabel(220, 8, 'Columns');
  FColumns := TListBox.Create(Self);
  FColumns.Parent := Self;
  FColumns.SetBounds(220, 28, 250, 110);
  FColumns.Columns := 3;
  for Index := 1 to 30 do
    FColumns.Items.Add('Name ' + IntToStr(Index));
  FColumns.OnClick := @ColumnsClick;

  MakeLabel(220, 146, 'Wider than itself');
  FWide := TListBox.Create(Self);
  FWide.Parent := Self;
  FWide.SetBounds(220, 166, 250, 90);
  for Index := 1 to 4 do
    FWide.Items.Add(IntToStr(Index) + ': a line of text far too long to fit across the list box it is in');
  FWide.ScrollWidth := 600;
  FWide.OnClick := @WideClick;

  MakeLabel(10, 208, 'Combo of own heights');
  FCombo := TComboBox.Create(Self);
  FCombo.Parent := Self;
  FCombo.SetBounds(10, 228, 190, 26);
  FCombo.Style := csOwnerDrawVariable;
  FCombo.OnMeasureItem := @ComboMeasure;
  FCombo.OnDrawItem := @ComboDraw;
  FCombo.Items.CommaText := 'Small,Medium,Large';
  FCombo.ItemIndex := 0;
  FCombo.OnChange := @ComboChange;

  MakeLabel(490, 8, 'Check list');
  FChecks := TCheckListBox.Create(Self);
  FChecks.Parent := Self;
  FChecks.SetBounds(490, 28, 140, 170);
  FChecks.Items.CommaText := 'Fruit,Pear,Apple,Damson,Cherry';
  FChecks.Header[0] := True;
  FChecks.ItemEnabled[3] := False;
  FChecks.Checked[2] := True;
  FChecks.OnClickCheck := @ChecksClickCheck;
  FSort := TButton.Create(Self);
  FSort.Parent := Self;
  FSort.SetBounds(490, 206, 140, 28);
  FSort.Caption := '&Sort';
  FSort.OnClick := @SortClick;

  MakeLabel(10, 266, 'Memo');
  FMemo := TMemo.Create(Self);
  FMemo.Parent := Self;
  FMemo.SetBounds(10, 286, 460, 100);
end;

function TListsForm.MemoText: string;
var
  Index: Integer;
begin
  Result := '';
  for Index := 0 to FMemo.Lines.Count - 1 do
  begin
    if Index > 0 then
      Result := Result + '|';
    Result := Result + FMemo.Lines[Index];
  end;
end;

procedure TListsForm.FormShow(Sender: TObject);
begin
  Tell('shown ' + IntToStr(ClientWidth) + 'x' + IntToStr(ClientHeight));
  TellPlace('variable', FVariable);
  TellPlace('columns', FColumns);
  TellPlace('wide', FWide);
  TellPlace('combo', FCombo);
  TellPlace('checks', FChecks);
  TellPlace('sort', FSort);
  TellPlace('memo', FMemo);
  { A memo's lines through the widget set's strings. }
  FMemo.Lines.Text := 'Notes go here.' + LineEnding + 'A second line.';
  FMemo.Lines.Add('Added');
  FMemo.Append('Appended');
  FMemo.Lines.Insert(1, 'Inserted');
  FMemo.Lines.Delete(0);
  Tell(Format('memo %d: %s', [FMemo.Lines.Count, MemoText]));
end;

procedure TListsForm.VariableMeasure(Control: TWinControl; Index: Integer; var AHeight: Integer);
begin
  AHeight := 18 + (Index mod 4) * 8;
end;

procedure TListsForm.VariableDraw(Control: TWinControl; Index: Integer; ARect: TRect; State: TOwnerDrawState);
begin
  with FVariable.Canvas do
  begin
    if odSelected in State then
      Brush.Color := clHighlight
    else
      Brush.Color := clWindow;
    FillRect(ARect);
    Brush.Color := Colours[Index mod Length(Colours)];
    FillRect(Rect(ARect.Left + 2, ARect.Top + 2, ARect.Left + 10, ARect.Bottom - 2));
    Brush.Style := bsClear;
    if odSelected in State then
      Font.Color := clHighlightText
    else
      Font.Color := clWindowText;
    TextOut(ARect.Left + 16, ARect.Top + (ARect.Bottom - ARect.Top - TextHeight('Ag')) div 2,
      FVariable.Items[Index] + Format(' (%d px)', [ARect.Bottom - ARect.Top]));
  end;
end;

procedure TListsForm.VariableClick(Sender: TObject);
begin
  if FVariable.ItemIndex >= 0 then
    Tell('variable ' + IntToStr(FVariable.ItemIndex));
end;

procedure TListsForm.ColumnsClick(Sender: TObject);
begin
  if FColumns.ItemIndex >= 0 then
    Tell('column ' + FColumns.Items[FColumns.ItemIndex]);
end;

procedure TListsForm.WideClick(Sender: TObject);
begin
  if FWide.ItemIndex >= 0 then
    Tell('wide ' + IntToStr(FWide.ItemIndex));
end;

procedure TListsForm.ComboMeasure(Control: TWinControl; Index: Integer; var AHeight: Integer);
begin
  AHeight := 18 + Index * 10;
end;

procedure TListsForm.ComboDraw(Control: TWinControl; Index: Integer; ARect: TRect; State: TOwnerDrawState);
begin
  with FCombo.Canvas do
  begin
    if odSelected in State then
      Brush.Color := clHighlight
    else
      Brush.Color := clWindow;
    FillRect(ARect);
    Brush.Color := Colours[Index mod Length(Colours)];
    Ellipse(ARect.Left + 2, ARect.Top + 2, ARect.Left + 2 + ARect.Bottom - ARect.Top - 4, ARect.Bottom - 2);
    Brush.Style := bsClear;
    TextOut(ARect.Left + ARect.Bottom - ARect.Top + 4, ARect.Top + 2, FCombo.Items[Index]);
  end;
end;

procedure TListsForm.ComboChange(Sender: TObject);
begin
  if FCombo.ItemIndex >= 0 then
    Tell('combo ' + FCombo.Items[FCombo.ItemIndex]);
end;

procedure TListsForm.ChecksClickCheck(Sender: TObject);
begin
  if FChecks.ItemIndex >= 0 then
    Tell('check ' + FChecks.Items[FChecks.ItemIndex] + ' ' + BoolToStr(FChecks.Checked[FChecks.ItemIndex], True));
end;

procedure TListsForm.SortClick(Sender: TObject);
var
  Index: Integer;
  States: string;
begin
  FChecks.Sorted := True;
  States := '';
  for Index := 0 to FChecks.Items.Count - 1 do
  begin
    if Index > 0 then
      States := States + ',';
    States := States + FChecks.Items[Index] + '=' + BoolToStr(FChecks.Checked[Index], True);
    if FChecks.Header[Index] then
      States := States + '/header';
    if not FChecks.ItemEnabled[Index] then
      States := States + '/disabled';
  end;
  Tell('sorted ' + States);
end;

end.
