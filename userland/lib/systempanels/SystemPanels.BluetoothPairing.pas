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
  The questions of Bluetooth pairing, asked in a window (the Control
  Panel's Bluetooth page, the taskbar's Bluetooth menu): "does the
  device show 123456?" (Yes / No), "type 123456 on the keyboard" (OK,
  Cancel stops the pairing), and a passkey or PIN to type here (a box
  for it, OK and Cancel). The answer goes to the Bluetooth service.

  Removing a paired device needs an administrator: anyone but root is
  asked for the password (root's, or their own if in "wheel"), three
  times at most.
}
unit SystemPanels.BluetoothPairing;

{$mode objfpc}
{$H+}

interface

uses
  Windowing.Windows,
  Sys.BluetoothService;

{ Asks Question and gives the service the answer; False if the
  question was answered no (or cancelled). }
function AnswerBluetoothQuestion(Owner: TWindow; const Question: TBluetoothQuestion): Boolean;
{ Sends Request (a removal) with an administrator's password when the
  caller is not root; ErrorInterrupted when the question was cancelled. }
function SendBluetoothAsAdministrator(Owner: TWindow; var Request: TBluetoothServiceRequest;
  out Reply: TBluetoothServiceReply): LongInt;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Errors,
  Controls.Base,
  Controls.Labels,
  Controls.EditBox,
  Controls.Dialogs,
  Controls.CommonDialogs,
  Controls.MessageBoxes,
  SystemPanels.Report,
  SystemPanels.PasswordDialog,
  SystemPanels.Administrator;

const
  CodeDialogWidth = 320;
  CodeDialogHeight = 104;

type
  { A passkey or PIN typed here, shown as it is typed (the other side
    shows it, or it is written on the device). }
  TCodeDialog = class(TCommonDialog)
  private
    FCode: TEditBox;
  protected
    procedure Showing; override;
  public
    constructor CreateCodeDialog(AOwner: TWindow; const ATitle, Explanation, Caption: string; MaximumLength: LongInt);
    property Code: TEditBox read FCode;
  end;

constructor TCodeDialog.CreateCodeDialog(AOwner: TWindow; const ATitle, Explanation, Caption: string;
  MaximumLength: LongInt);
var
  Message, CaptionLabel: TLabel;
begin
  inherited CreateDialog(ATitle, CodeDialogWidth, CodeDialogHeight, AOwner);
  Message := TLabel.Create(Root);
  Message.ShowsMnemonic := False;
  Message.WordWrap := True;
  Message.Text := Explanation;
  Message.SetBounds(DialogMargin, DialogMargin, CodeDialogWidth - 2 * DialogMargin, 30);
  CaptionLabel := TLabel.Create(Root);
  CaptionLabel.Text := Caption;
  CaptionLabel.SetBounds(DialogMargin, DialogMargin + 38, 70, 18);
  FCode := TEditBox.Create(Root);
  FCode.MaximumLength := MaximumLength;
  FCode.SetBounds(DialogMargin + 74, DialogMargin + 35, 120, 22);
  AddOkAndCancel(CodeDialogWidth, CodeDialogHeight);
end;

procedure TCodeDialog.Showing;
begin
  FocusControl(FCode);
  inherited Showing;
  Say('bluetooth-code-asked ' + Title);
end;

function AskCode(Owner: TWindow; const Title, Explanation, Caption: string; MaximumLength: LongInt;
  out Code: string): Boolean;
var
  Dialog: TCodeDialog;
begin
  Code := '';
  Dialog := TCodeDialog.CreateCodeDialog(Owner, Title, Explanation, Caption, MaximumLength);
  try
    Result := Dialog.Execute;
    if Result then
      Code := Trim(Dialog.Code.Text);
  finally
    Dialog.Free;
  end;
end;

function AnswerBluetoothQuestion(Owner: TWindow; const Question: TBluetoothQuestion): Boolean;
var
  Request: TBluetoothServiceRequest;
  Reply: TBluetoothServiceReply;
  Title, Code: string;
  Passkey: LongInt;
begin
  Request := NewBluetoothRequest(BluetoothRequestAnswer);
  Request.Address := Question.Address;
  Request.AddressType := Question.AddressType;
  Title := 'Pair with ' + QuestionName(Question);
  Say(Format('bluetooth-question %d %s', [Question.Kind, QuestionName(Question)]));
  case Question.Kind of
    BluetoothEventConfirm:
      Request.Accept := Ord(ShowMessageBox(Title, BluetoothQuestionText(Question), MessageYesNo, SignQuestion,
        Owner) = ResultYes);
    BluetoothEventPasskeyDisplay:
      begin
        { Nothing to answer unless the pairing is to stop. }
        if ShowMessageBox(Title, BluetoothQuestionText(Question), MessageOkCancel, SignInformation, Owner) = ResultOk then
          Exit(True);
        Request.Accept := 0;
      end;
    BluetoothEventPasskeyRequest:
      if AskCode(Owner, Title, BluetoothQuestionText(Question), '&Passkey:', 6, Code) and
         TryStrToInt(Code, Passkey) and (Passkey >= 0) and (Passkey <= 999999) then
      begin
        Request.Accept := 1;
        Request.Value := Passkey;
      end;
    BluetoothEventPinRequest:
      if AskCode(Owner, Title, BluetoothQuestionText(Question), '&PIN:', 15, Code) and (Code <> '') then
      begin
        Request.Accept := 1;
        SetBluetoothText(Request.Text, Code);
      end;
  else
    Exit(False);
  end;
  AskBluetoothService(Request, Reply);
  Result := Request.Accept <> 0;
end;

var
  KeptPassword: string;

function SendBluetoothAsAdministrator(Owner: TWindow; var Request: TBluetoothServiceRequest;
  out Reply: TBluetoothServiceReply): LongInt;
var
  Saved: TBluetoothServiceRequest;
  Attempt: Integer;
  Password: string;
begin
  Saved := Request;
  if RunningAsRoot then
    Exit(AskBluetoothService(Request, Reply));
  if KeptPassword <> '' then
  begin
    SetBluetoothText(Request.Authorization, KeptPassword);
    Result := AskBluetoothService(Request, Reply);
    if Result <> ErrorAccessDenied then
      Exit;
    KeptPassword := '';
  end;
  for Attempt := 1 to 3 do
  begin
    if not AskForPassword(Owner, 'Administrator', 'Removing a paired device needs an administrator''s password.',
      Password) then
      Exit(ErrorInterrupted);
    Request := Saved;
    SetBluetoothText(Request.Authorization, Password);
    Result := AskBluetoothService(Request, Reply);
    if Result <> ErrorAccessDenied then
    begin
      if Result = ErrorNone then
        KeptPassword := Password;
      Exit;
    end;
  end;
end;

end.
