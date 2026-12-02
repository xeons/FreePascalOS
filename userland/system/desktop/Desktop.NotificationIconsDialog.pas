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
  The user's choices about the notification icons: for each icon there
  is now (its picture's tooltip and its program), shown on the taskbar,
  hidden behind the chevron with its notifications, or hidden with its
  notifications shown. OK keeps them (Taskbar/Icons in the settings,
  Desktop.TaskbarSettings), which the taskbar takes at once.

  It says "place icon-choice-N X Y" for each icon's choice (N: the
  server's number), "icons-dialog" when it opens and "icons-kept" when
  OK keeps the choices.
}
unit Desktop.NotificationIconsDialog;

{$mode objfpc}
{$H+}

interface

uses
  Desktop.NotificationArea;

{ Asks about Area's icons; True if the choices were kept. }
function EditNotificationIcons(Area: TNotificationArea): Boolean;

implementation

uses
  SysUtils,
  Windowing.Connection,
  Controls.Base,
  Controls.Dialogs,
  Controls.Labels,
  Controls.ComboBox,
  Desktop.TaskbarOptions,
  Desktop.TaskbarSettings,
  Desktop.ProgramIdentity,
  Desktop.Report;

const
  { Logical units. }
  DialogWidth = 460;
  RowHeight = 30;
  Margin = 12;
  ChoiceWidth = 200;
  { The most icons listed (the dialog does not scroll). }
  MostRows = 14;

function EditNotificationIcons(Area: TNotificationArea): Boolean;
var
  Dialog: TDialog;
  Caption: TLabel;
  Choices: array of TComboBox;
  Count: LongInt;
  Index: LongInt;
  Top: LongInt;
  Height: LongInt;
  Visibility: TIconVisibility;
begin
  Count := Area.IconCount;
  if Count > MostRows then
    Count := MostRows;
  Height := Margin + 22 + Count * RowHeight + Margin + 26 + Margin;
  Dialog := TDialog.CreateDialog('Notification area icons', DialogWidth, Height);
  try
    Caption := TLabel.Create(Dialog.Root);
    Caption.ShowsMnemonic := False;
    Caption.Text := 'Choose which icons and notifications show on the taskbar:';
    Caption.SetBounds(Margin, Margin, DialogWidth - 2 * Margin, 20);
    SetLength(Choices, Count);
    for Index := 0 to Count - 1 do
    begin
      Top := Margin + 22 + Index * RowHeight;
      Caption := TLabel.Create(Dialog.Root);
      Caption.ShowsMnemonic := False;
      Caption.Text := Area.Icons[Index].Tooltip;
      if Caption.Text = '' then
        Caption.Text := ProgramNameOfProcess(Area.Icons[Index].ProcessId);
      Caption.SetBounds(Margin, Top + 4, DialogWidth - 3 * Margin - ChoiceWidth, 20);
      Choices[Index] := TComboBox.Create(Dialog.Root);
      Choices[Index].Items.Add('Show icon and notifications');
      Choices[Index].Items.Add('Hide icon and notifications');
      Choices[Index].Items.Add('Only show notifications');
      Choices[Index].ItemIndex := Ord(Area.Icons[Index].Visibility);
      Choices[Index].SetBounds(DialogWidth - Margin - ChoiceWidth, Top, ChoiceWidth, 24);
    end;
    Dialog.AddButton('OK', ResultOk, DialogWidth - Margin - 2 * 80 - 8, Height - Margin - 26, 80, 26, True);
    Dialog.AddButton('Cancel', ResultCancel, DialogWidth - Margin - 80, Height - Margin - 26, 80, 26, False, True);
    Dialog.PrepareToReceive;
    Say('icons-dialog');
    for Index := 0 to Count - 1 do
      SayPlace(Format('icon-choice-%u', [Area.Icons[Index].Number]), Dialog,
        (Choices[Index].PixelBounds.Left + Choices[Index].PixelBounds.Right) div 2,
        (Choices[Index].PixelBounds.Top + Choices[Index].PixelBounds.Bottom) div 2);
    Result := Dialog.ShowModal = ResultOk;
    if not Result then
      Exit;
    for Index := 0 to Count - 1 do
    begin
      Visibility := IconShown;
      if (Choices[Index].ItemIndex >= 0) and (Choices[Index].ItemIndex <= Ord(High(TIconVisibility))) then
        Visibility := TIconVisibility(Choices[Index].ItemIndex);
      WriteIconVisibility(Area.Icons[Index].Key, Visibility);
    end;
    Say('icons-kept');
  finally
    Dialog.Free;
  end;
end;

end.
