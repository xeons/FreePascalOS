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
  Where the Control Panel's window was, kept in the user's settings
  (libconfiguration), group ControlPanel, from one run to the next:

    [Window]
    Left, Top        the client area's top left (logical units)
    Width, Height    its size when neither maximized nor snapped
    Maximized        it was maximized when it closed
    ListWidth        the list of pages' width (dragged at the splitter)

  Values not set, or out of range, are the defaults (Known is False
  when no place was kept: the window is centred).
}
unit ControlPanel.WindowPlacement;

{$mode objfpc}
{$H+}

interface

type
  TWindowPlacement = record
    Known: Boolean;
    Left: LongInt;
    Top: LongInt;
    Width: LongInt;
    Height: LongInt;
    Maximized: Boolean;
    ListWidth: LongInt;
  end;

{ The place remembered: Width and Height at least the minimum given
  (DefaultWidth x DefaultHeight when none was kept), ListWidth
  DefaultList when none was. }
function RememberedPlacement(MinimumWidth, MinimumHeight, DefaultWidth, DefaultHeight,
  DefaultList: LongInt): TWindowPlacement;
procedure RememberPlacement(const Placement: TWindowPlacement);

implementation

uses
  Configuration.Settings,
  Configuration.Locations;

const
  WindowPrefix = 'ControlPanel/Window/';
  { Logical units: farther than any desktop reaches. }
  Farthest = 16000;

function RememberedPlacement(MinimumWidth, MinimumHeight, DefaultWidth, DefaultHeight,
  DefaultList: LongInt): TWindowPlacement;
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    Result.Known := Store.ReadInteger(WindowPrefix + 'Width', 0) > 0;
    Result.Left := Store.ReadIntegerWithin(WindowPrefix + 'Left', 0, -Farthest, Farthest);
    Result.Top := Store.ReadIntegerWithin(WindowPrefix + 'Top', 0, -Farthest, Farthest);
    Result.Width := Store.ReadIntegerWithin(WindowPrefix + 'Width', DefaultWidth, MinimumWidth, Farthest);
    Result.Height := Store.ReadIntegerWithin(WindowPrefix + 'Height', DefaultHeight, MinimumHeight, Farthest);
    Result.Maximized := Store.ReadBoolean(WindowPrefix + 'Maximized', False);
    Result.ListWidth := Store.ReadIntegerWithin(WindowPrefix + 'ListWidth', DefaultList, 60, 1000);
  finally
    Store.Free;
  end;
end;

procedure RememberPlacement(const Placement: TWindowPlacement);
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    Store.WriteInteger(WindowPrefix + 'Left', Placement.Left);
    Store.WriteInteger(WindowPrefix + 'Top', Placement.Top);
    Store.WriteInteger(WindowPrefix + 'Width', Placement.Width);
    Store.WriteInteger(WindowPrefix + 'Height', Placement.Height);
    Store.WriteBoolean(WindowPrefix + 'Maximized', Placement.Maximized);
    Store.WriteInteger(WindowPrefix + 'ListWidth', Placement.ListWidth);
  finally
    Store.Free;
  end;
end;

end.
