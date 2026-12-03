{ The form of lclsynedit: a TSynEdit with the Pascal highlighter, line
  numbers and the folding gutter, on a piece of Pascal source. What the
  user does is told on the standard output ("lclsynedit: ..."): where
  the caret is, how much is selected, the text's length and lines, and
  how many folds are closed. }
unit EditorForm;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Types, LCLType, LCLIntf, Forms, Controls, Graphics, StdCtrls, ExtCtrls,
  SynEdit, SynHighlighterPas, SynEditTypes;

type

  { TEditorForm }

  TEditorForm = class(TForm)
    StatusLabel: TLabel;
    BottomPanel: TPanel;
    procedure FormCreate(Sender: TObject);
    procedure FormShow(Sender: TObject);
  private
    FEditor: TSynEdit;
    FHighlighter: TSynPasSyn;
    FFoldState: string;
    procedure Tell(const What: string);
    procedure TellPlace(const ControlName: string; Control: TControl);
    procedure EditorStatusChange(Sender: TObject; Changes: TSynStatusChanges);
    procedure EditorChange(Sender: TObject);
    procedure EditorMouseUp(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Integer);
    procedure EditorKeyUp(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure TellFolds;
    procedure TellWindowsAt;
  end;

var
  MainEditorForm: TEditorForm;

implementation

{$R *.lfm}

const
  SampleSource =
    'program Example;' + LineEnding +
    '' + LineEnding +
    '{ A program to fold, select and edit. }' + LineEnding +
    '' + LineEnding +
    'uses' + LineEnding +
    '  SysUtils;' + LineEnding +
    '' + LineEnding +
    'procedure Greet(const Name: string);' + LineEnding +
    'var' + LineEnding +
    '  Index: Integer;' + LineEnding +
    'begin' + LineEnding +
    '  for Index := 1 to 3 do' + LineEnding +
    '    WriteLn(''Hello, '', Name, ''!'');' + LineEnding +
    'end;' + LineEnding +
    '' + LineEnding +
    'function Twice(Value: Integer): Integer;' + LineEnding +
    'begin' + LineEnding +
    '  Result := Value * 2;' + LineEnding +
    'end;' + LineEnding +
    '' + LineEnding +
    'begin' + LineEnding +
    '  Greet(''world'');' + LineEnding +
    '  WriteLn(Twice(21));' + LineEnding +
    'end.';

{ TEditorForm }

procedure TEditorForm.Tell(const What: string);
begin
  WriteLn('lclsynedit: ', What);
  Flush(Output);
  StatusLabel.Caption := What;
end;

procedure TEditorForm.TellPlace(const ControlName: string; Control: TControl);
var
  TopLeft: TPoint;
begin
  TopLeft := Control.ClientToScreen(Types.Point(0, 0));
  Tell(Format('place %s %d %d %d %d', [ControlName, TopLeft.X, TopLeft.Y, Control.Width, Control.Height]));
end;

procedure TEditorForm.FormCreate(Sender: TObject);
var
  Index: Integer;
  More: string;
begin
  FHighlighter := TSynPasSyn.Create(Self);
  FEditor := TSynEdit.Create(Self);
  FEditor.Parent := Self;
  FEditor.Align := alClient;
  FEditor.Highlighter := FHighlighter;
  FEditor.Font.Name := 'monospace';
  FEditor.Font.Size := 10;
  FEditor.Gutter.Visible := True;
  { Long enough to scroll. }
  More := '';
  for Index := 1 to 40 do
    More := More + LineEnding + '{ line ' + IntToStr(Index) + ' of a long comment to scroll through }';
  FEditor.Text := SampleSource + More;
  FEditor.OnStatusChange := @EditorStatusChange;
  FEditor.OnChange := @EditorChange;
  FEditor.OnMouseUp := @EditorMouseUp;
  FEditor.OnKeyUp := @EditorKeyUp;
  FFoldState := '';
end;

procedure TEditorForm.FormShow(Sender: TObject);
var
  Index, PartLeft: Integer;
begin
  Tell('shown ' + IntToStr(ClientWidth) + 'x' + IntToStr(ClientHeight));
  TellPlace('editor', FEditor);
  Tell(Format('metrics line %d char %d gutter %d', [FEditor.LineHeight, FEditor.CharWidth, FEditor.Gutter.Width]));
  { Where each part of the gutter is: the folding part is clicked on. }
  PartLeft := 0;
  for Index := 0 to FEditor.Gutter.Parts.Count - 1 do
    if FEditor.Gutter.Parts[Index].Visible then
    begin
      Tell(Format('gutter %s %d %d', [FEditor.Gutter.Parts[Index].ClassName, PartLeft, FEditor.Gutter.Parts[Index].Width]));
      Inc(PartLeft, FEditor.Gutter.Parts[Index].Width);
    end;
  FEditor.SetFocus;
end;

{ What WindowFromPoint finds over the editor (the editor) and over the
  desktop's top right corner (no window of the program's: 0), when F2
  is pressed (once the window is on the screen: OnShow comes before). }
procedure TEditorForm.TellWindowsAt;
var
  Found: HWND;
begin
  Found := WindowFromPoint(FEditor.ClientToScreen(Types.Point(FEditor.Width div 2, FEditor.Height div 2)));
  Tell('window at editor ' + BoolToStr(Found = FEditor.Handle, 'editor', 'other'));
  Found := WindowFromPoint(Types.Point(Screen.Width - 20, 20));
  Tell('window at corner ' + BoolToStr(Found = 0, 'none', 'some'));
end;

procedure TEditorForm.EditorStatusChange(Sender: TObject; Changes: TSynStatusChanges);
begin
  if Changes * [scCaretX, scCaretY] <> [] then
    Tell(Format('caret %d,%d', [FEditor.CaretY, FEditor.CaretX]));
  if scSelection in Changes then
    Tell(Format('selection %d', [Length(FEditor.SelText)]));
  if scTopLine in Changes then
    Tell(Format('top %d', [FEditor.TopLine]));
  TellFolds;
end;

{ Folding is not a status change: looked at after every click and key. }
procedure TEditorForm.TellFolds;
var
  State: string;
begin
  State := FEditor.FoldState;
  if State <> FFoldState then
  begin
    FFoldState := State;
    { FoldState names the closed folds; empty when none is. }
    if State = '' then
      Tell('folds open')
    else
      Tell('folds closed');
  end;
end;

procedure TEditorForm.EditorMouseUp(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Integer);
begin
  TellFolds;
end;

procedure TEditorForm.EditorKeyUp(Sender: TObject; var Key: Word; Shift: TShiftState);
begin
  TellFolds;
  if Key = VK_F2 then
    TellWindowsAt;
end;

procedure TEditorForm.EditorChange(Sender: TObject);
begin
  Tell(Format('length %d lines %d', [Length(FEditor.Text), FEditor.Lines.Count]));
end;

end.
