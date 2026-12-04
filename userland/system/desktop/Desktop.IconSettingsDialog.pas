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
  Desktop icon settings: which of the system's icons stand on the
  desktop (the computer, the user's files, the network, the recycle bin,
  the Control Panel), a check box each. Says where the boxes are (place
  icon-setting-NAME X Y).
}
unit Desktop.IconSettingsDialog;

{$mode objfpc}
{$H+}

interface

uses
  Desktop.DesktopItems;

{ Asks which system icons to show, starting from Icons; False if
  cancelled. }
function AskSystemIcons(var Icons: TSystemIcons): Boolean;

implementation

uses
  Drawing.Rectangles,
  Windowing.Windows,
  Windowing.Connection,
  Controls.Base,
  Controls.Dialogs,
  Controls.Labels,
  Controls.Toggles,
  Desktop.Report;

const
  Captions: array[TSystemIcon] of string = ('&Computer', '&Home (your files)', '&Network', '&Recycle bin',
    'Control &Panel');

function AskSystemIcons(var Icons: TSystemIcons): Boolean;
var
  Dialog: TDialog;
  Heading: TLabel;
  Boxes: array[TSystemIcon] of TCheckBox;
  Icon: TSystemIcon;
  Top: LongInt;
  Bounds: TRectangle;
begin
  Dialog := TDialog.CreateDialog('Desktop icon settings', 320, 210);
  try
    Heading := TLabel.Create(Dialog.Root);
    Heading.Text := 'Desktop icons';
    Heading.SetBounds(12, 12, 296, 18);
    Top := 36;
    for Icon := Low(TSystemIcon) to High(TSystemIcon) do
    begin
      Boxes[Icon] := TCheckBox.Create(Dialog.Root);
      Boxes[Icon].Text := Captions[Icon];
      Boxes[Icon].Checked := Icon in Icons;
      Boxes[Icon].SetBounds(20, Top, 280, 22);
      Inc(Top, 26);
    end;
    Dialog.AddButton('OK', ResultOk, 148, 172, 76, 26, True);
    Dialog.AddButton('Cancel', ResultCancel, 232, 172, 76, 26, False, True);
    Dialog.PrepareToReceive;
    for Icon := Low(TSystemIcon) to High(TSystemIcon) do
    begin
      Bounds := Boxes[Icon].PixelBounds;
      SayPlace('icon-setting-' + SystemIconNames[Icon], Dialog, Bounds.Left + Scaled(8),
        (Bounds.Top + Bounds.Bottom) div 2);
    end;
    Say('icon-settings');
    Result := Dialog.ShowModal = ResultOk;
    if Result then
    begin
      Icons := [];
      for Icon := Low(TSystemIcon) to High(TSystemIcon) do
        if Boxes[Icon].Checked then
          Include(Icons, Icon);
    end;
  finally
    Dialog.Free;
  end;
end;

end.
