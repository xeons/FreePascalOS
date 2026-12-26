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
  A line of text asked for in a small dialog (a driver's fault
  injection rules, a module's name): the question, a caption and an
  edit box with OK and Cancel.
}
unit Controls.TextQuestion;

{$mode objfpc}
{$H+}

interface

uses
  Windowing.Windows;

{ True with Answer (trimmed) when OK was chosen; Answer starts as
  Initial. }
function AskForText(Owner: TWindow; const Title, Question, Caption, Initial: string; MaximumLength: LongInt;
  out Answer: string): Boolean;

implementation

uses
  SysUtils,
  Controls.Base,
  Controls.Labels,
  Controls.EditBox,
  Controls.Dialogs,
  Controls.CommonDialogs;

const
  QuestionDialogWidth = 420;
  QuestionDialogHeight = 120;
  CaptionWidth = 80;

type
  TTextQuestionDialog = class(TCommonDialog)
  private
    FAnswer: TEditBox;
  protected
    procedure Showing; override;
  public
    constructor CreateQuestion(AOwner: TWindow; const ATitle, Question, Caption, Initial: string;
      MaximumLength: LongInt);
    property Answer: TEditBox read FAnswer;
  end;

constructor TTextQuestionDialog.CreateQuestion(AOwner: TWindow; const ATitle, Question, Caption, Initial: string;
  MaximumLength: LongInt);
var
  Message, CaptionLabel: TLabel;
begin
  inherited CreateDialog(ATitle, QuestionDialogWidth, QuestionDialogHeight, AOwner);
  Message := TLabel.Create(Root);
  Message.ShowsMnemonic := False;
  Message.WordWrap := True;
  Message.Text := Question;
  Message.SetBounds(DialogMargin, DialogMargin, QuestionDialogWidth - 2 * DialogMargin, 44);
  CaptionLabel := TLabel.Create(Root);
  CaptionLabel.Text := Caption;
  CaptionLabel.SetBounds(DialogMargin, DialogMargin + 52, CaptionWidth, 18);
  FAnswer := TEditBox.Create(Root);
  FAnswer.MaximumLength := MaximumLength;
  FAnswer.Text := Initial;
  FAnswer.SetBounds(DialogMargin + CaptionWidth + 4, DialogMargin + 49,
    QuestionDialogWidth - 2 * DialogMargin - CaptionWidth - 4, 22);
  AddOkAndCancel(QuestionDialogWidth, QuestionDialogHeight);
end;

procedure TTextQuestionDialog.Showing;
begin
  FocusControl(FAnswer);
  inherited Showing;
end;

function AskForText(Owner: TWindow; const Title, Question, Caption, Initial: string; MaximumLength: LongInt;
  out Answer: string): Boolean;
var
  Dialog: TTextQuestionDialog;
begin
  Answer := '';
  Dialog := TTextQuestionDialog.CreateQuestion(Owner, Title, Question, Caption, Initial, MaximumLength);
  try
    Result := Dialog.Execute;
    if Result then
      Answer := Trim(Dialog.Answer.Text);
  finally
    Dialog.Free;
  end;
end;

end.
