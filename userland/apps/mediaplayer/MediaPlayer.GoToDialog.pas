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
}

{
  Navigate > Go To (Ctrl+G): a time to go to, typed as "1:23",
  "0:01:23.500" or seconds (Media.TimeText), or a frame number when the
  frame rate is known ("frame" chosen). The current position is filled
  in to start with.
}
unit MediaPlayer.GoToDialog;

{$mode objfpc}
{$H+}

interface

uses
  Windowing.Windows;

{ True (and Target set, microseconds) when a time was given. FrameTime:
  one frame's length (0: frames cannot be given). }
function AskGoToTime(Owner: TWindow; Current, Duration, FrameTime: Int64; out Target: Int64): Boolean;

implementation

uses
  SysUtils,
  Controls.Base,
  Controls.Labels,
  Controls.EditBox,
  Controls.Toggles,
  Controls.Dialogs,
  Controls.CommonDialogs,
  Controls.MessageBoxes,
  Media.TimeText;

const
  DialogWidth = 340;
  DialogHeight = 140;

type
  TGoToDialog = class(TCommonDialog)
  private
    FEdit: TEditBox;
    FByFrame: TCheckBox;
    FFrameTime: Int64;
    FTarget: Int64;
  protected
    procedure Showing; override;
    function Accept: Boolean; override;
  end;

procedure TGoToDialog.Showing;
begin
  FocusControl(FEdit);
  FEdit.SelectAll;
  inherited Showing;
end;

function TGoToDialog.Accept: Boolean;
var
  Frame: Int64;
begin
  if (FByFrame <> nil) and FByFrame.Checked then
    Result := TryStrToInt64(Trim(FEdit.Text), Frame) and (Frame >= 0)
  else
    Result := ParsePlaybackTime(FEdit.Text, FTarget);
  if Result and (FByFrame <> nil) and FByFrame.Checked then
    FTarget := Frame * FFrameTime;
  if not Result then
    ShowMessageBox('Go To', 'Type a time such as 1:23 or 0:01:23.5, or a number of seconds.', MessageOk,
      SignWarning, Self);
end;

function AskGoToTime(Owner: TWindow; Current, Duration, FrameTime: Int64; out Target: Int64): Boolean;
var
  Dialog: TGoToDialog;
  Caption: TLabel;
begin
  Target := 0;
  Dialog := TGoToDialog.CreateDialog('Go To', DialogWidth, DialogHeight, Owner);
  try
    Dialog.FFrameTime := FrameTime;
    Caption := TLabel.Create(Dialog.Root);
    if Duration > 0 then
      Caption.Text := 'Time (up to ' + FormatPlaybackTime(Duration, TimesNeedHours(Duration)) + '):'
    else
      Caption.Text := 'Time:';
    Caption.SetBounds(DialogMargin, DialogMargin, DialogWidth - 2 * DialogMargin, 18);
    Dialog.FEdit := TEditBox.Create(Dialog.Root);
    Dialog.FEdit.SetBounds(DialogMargin, DialogMargin + 22, DialogWidth - 2 * DialogMargin, 22);
    Dialog.FEdit.Text := FormatPreciseTime(Current);
    if FrameTime > 0 then
    begin
      Dialog.FByFrame := TCheckBox.Create(Dialog.Root);
      Dialog.FByFrame.Text := 'A &frame number instead';
      Dialog.FByFrame.SetBounds(DialogMargin, DialogMargin + 52, 220, 20);
    end;
    Dialog.AddOkAndCancel(DialogWidth, DialogHeight);
    Result := Dialog.Execute;
    if Result then
      Target := Dialog.FTarget;
  finally
    Dialog.Free;
  end;
end;

end.
