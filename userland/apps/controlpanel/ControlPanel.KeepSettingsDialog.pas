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
  "Keep these display settings?": asked after a display's mode or scale
  was changed, with a countdown (libcontrols' Controls.KeepChangesDialog).
  A display that shows nothing useful in its new mode cannot be
  answered, so unless Keep is pressed within the time, the settings go
  back as they were: Revert, Escape, closing the dialog and the time
  running out all mean no.

  It says "keep-asked SECONDS" when it appears, where its buttons are
  ("place keep-yes X Y", "place keep-revert X Y"), and "keep-countdown
  N" each second.
}
unit ControlPanel.KeepSettingsDialog;

{$mode objfpc}
{$H+}

interface

uses
  Windowing.Windows;

const
  KeepSettingsSeconds = 15;

{ True if the user chose to keep the new settings in time. }
function AskToKeepSettings(Owner: TWindow; Seconds: LongInt = KeepSettingsSeconds): Boolean;

implementation

uses
  Controls.KeepChangesDialog,
  ControlPanel.Report;

function AskToKeepSettings(Owner: TWindow; Seconds: LongInt): Boolean;
var
  Options: TKeepChangesOptions;
begin
  Options := DefaultKeepChangesOptions('Display Settings', 'Keep these display settings?');
  Options.CountdownText := 'They go back as they were in %d seconds.';
  Options.Seconds := Seconds;
  Options.Say := @Say;
  Options.SayPlace := @SayControlPlace;
  Result := AskToKeepChanges(Owner, Options);
end;

end.
