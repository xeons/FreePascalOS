{ The form of lclcontrols: labels, edits, buttons, check boxes, radio
  buttons, a list, a combo box, a memo, a group box, a scroll bar, a
  toggle box, a static text, a drawn TPaintBox, a check list, spin edits
  and a TBitBtn with its glyph. Every change is told
  on the standard output ("lclcontrols: ..."). }
unit MainForm;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Types, Forms, Controls, Graphics, StdCtrls, ExtCtrls, CheckLst, Spin, Buttons;

type

  { TControlsForm }

  TControlsForm = class(TForm)
    NameLabel: TLabel;
    NameEdit: TEdit;
    GreetButton: TButton;
    GreetingLabel: TLabel;
    BoldCheck: TCheckBox;
    OptionsGroup: TGroupBox;
    SmallRadio: TRadioButton;
    LargeRadio: TRadioButton;
    FruitList: TListBox;
    ColourCombo: TComboBox;
    NotesMemo: TMemo;
    LevelScroll: TScrollBar;
    ToggleBox: TToggleBox;
    InfoText: TStaticText;
    Swatch: TPaintBox;
    Checks: TCheckListBox;
    CountSpin: TSpinEdit;
    PriceSpin: TFloatSpinEdit;
    AllButton: TBitBtn;
    CloseButton: TButton;
    procedure FormShow(Sender: TObject);
    procedure GreetButtonClick(Sender: TObject);
    procedure BoldCheckChange(Sender: TObject);
    procedure RadioChange(Sender: TObject);
    procedure FruitListSelectionChange(Sender: TObject; User: boolean);
    procedure ColourComboChange(Sender: TObject);
    procedure NotesMemoChange(Sender: TObject);
    procedure LevelScrollChange(Sender: TObject);
    procedure ToggleBoxChange(Sender: TObject);
    procedure SwatchPaint(Sender: TObject);
    procedure SwatchMouseDown(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Integer);
    procedure ChecksClickCheck(Sender: TObject);
    procedure CountSpinChange(Sender: TObject);
    procedure AllButtonClick(Sender: TObject);
    procedure CloseButtonClick(Sender: TObject);
  private
    procedure Tell(const What: string);
    procedure TellPlace(const What: string; Control: TControl);
  end;

var
  ControlsForm: TControlsForm;

implementation

{$R *.lfm}

{ TControlsForm }

procedure TControlsForm.Tell(const What: string);
begin
  WriteLn('lclcontrols: ', What);
  Flush(Output);
end;

{ Where a control is on the screen, for tests that point at it. }
procedure TControlsForm.TellPlace(const What: string; Control: TControl);
var
  TopLeft: TPoint;
begin
  TopLeft := Control.ClientToScreen(Types.Point(0, 0));
  Tell(Format('place %s %d %d %d %d', [What, TopLeft.X, TopLeft.Y, Control.Width, Control.Height]));
end;

procedure TControlsForm.FormShow(Sender: TObject);
begin
  Tell('shown ' + IntToStr(ClientWidth) + 'x' + IntToStr(ClientHeight));
  TellPlace('name', NameEdit);
  TellPlace('greet', GreetButton);
  TellPlace('bold', BoldCheck);
  TellPlace('large', LargeRadio);
  TellPlace('fruits', FruitList);
  TellPlace('colour', ColourCombo);
  TellPlace('swatch', Swatch);
  TellPlace('notes', NotesMemo);
  TellPlace('level', LevelScroll);
  TellPlace('toggle', ToggleBox);
  TellPlace('checks', Checks);
  TellPlace('count', CountSpin);
  TellPlace('price', PriceSpin);
  TellPlace('all', AllButton);
  TellPlace('close', CloseButton);
end;

procedure TControlsForm.GreetButtonClick(Sender: TObject);
begin
  GreetingLabel.Caption := 'Hello, ' + NameEdit.Text + '!';
  Tell('greet ' + NameEdit.Text);
end;

procedure TControlsForm.BoldCheckChange(Sender: TObject);
begin
  if BoldCheck.Checked then
    GreetingLabel.Font.Style := [fsBold]
  else
    GreetingLabel.Font.Style := [];
  Tell('bold ' + BoolToStr(BoldCheck.Checked, True));
end;

procedure TControlsForm.RadioChange(Sender: TObject);
begin
  if not TRadioButton(Sender).Checked then
    Exit;
  if Sender = LargeRadio then
    GreetingLabel.Font.Size := 14
  else
    GreetingLabel.Font.Size := 0;
  Tell('size ' + TRadioButton(Sender).Caption);
end;

procedure TControlsForm.FruitListSelectionChange(Sender: TObject; User: boolean);
begin
  if FruitList.ItemIndex >= 0 then
    Tell('fruit ' + FruitList.Items[FruitList.ItemIndex]);
end;

procedure TControlsForm.ColourComboChange(Sender: TObject);
begin
  Swatch.Invalidate;
  Tell('colour ' + ColourCombo.Text);
end;

procedure TControlsForm.NotesMemoChange(Sender: TObject);
begin
  InfoText.Caption := IntToStr(NotesMemo.Lines.Count) + ' lines';
end;

procedure TControlsForm.LevelScrollChange(Sender: TObject);
begin
  Tell('level ' + IntToStr(LevelScroll.Position));
end;

procedure TControlsForm.ToggleBoxChange(Sender: TObject);
begin
  Tell('toggle ' + BoolToStr(ToggleBox.Checked, True));
end;

procedure TControlsForm.SwatchPaint(Sender: TObject);
var
  Fill: TColor;
begin
  case ColourCombo.ItemIndex of
    1: Fill := clGreen;
    2: Fill := clBlue;
  else
    Fill := clRed;
  end;
  with Swatch.Canvas do
  begin
    Brush.Color := Fill;
    Pen.Color := clBlack;
    Rectangle(0, 0, Swatch.Width, Swatch.Height);
    Brush.Color := clWhite;
    Ellipse(10, 10, Swatch.Width - 10, Swatch.Height - 10);
    Font.Color := clBlack;
    Brush.Style := bsClear;
    TextOut(14, Swatch.Height div 2 - 8, ColourCombo.Text);
  end;
end;

procedure TControlsForm.SwatchMouseDown(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Integer);
begin
  Tell('swatch ' + IntToStr(X) + ',' + IntToStr(Y));
end;

procedure TControlsForm.ChecksClickCheck(Sender: TObject);
begin
  if Checks.ItemIndex >= 0 then
    Tell('check ' + Checks.Items[Checks.ItemIndex] + ' ' + BoolToStr(Checks.Checked[Checks.ItemIndex], True));
end;

procedure TControlsForm.CountSpinChange(Sender: TObject);
begin
  Tell('count ' + IntToStr(CountSpin.Value));
end;

procedure TControlsForm.AllButtonClick(Sender: TObject);
var
  Index: Integer;
begin
  for Index := 0 to Checks.Items.Count - 1 do
    Checks.Checked[Index] := True;
  Tell('all ' + FloatToStrF(PriceSpin.Value, ffFixed, 8, 2));
end;

procedure TControlsForm.CloseButtonClick(Sender: TObject);
begin
  Tell('close');
  Close;
end;

end.
