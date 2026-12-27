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
  devices diff: what changed between two device trees (two reports, a
  report and now, two machines' reports): devices only in one, and for
  the ones in both, a changed name, status or driver.
}
unit Devices.Diff;

{$mode objfpc}{$H+}

interface

uses
  Classes,
  Devices.Model;

{ The differences as lines ("+ pci/0000:05:00.0 Intel network
  controller"); the number found. }
function DiffTrees(Before, After: TDeviceTree; Lines: TStrings): Integer;

implementation

uses
  SysUtils;

function Listed(Tree: TDeviceTree; Node: TDeviceNode): Boolean;
begin
  Result := (Node <> Tree.Root) and (Node.Bus <> BusGroup);
end;

function DiffTrees(Before, After: TDeviceTree; Lines: TStrings): Integer;
var
  Index: Integer;
  Old, New: TDeviceNode;
begin
  Result := 0;
  for Index := 0 to Before.Count - 1 do
  begin
    Old := Before[Index];
    if Listed(Before, Old) and (After.Find(Old.Id) = nil) then
    begin
      Lines.Add(Format('- %s  %s', [Old.Id, Old.Name]));
      Inc(Result);
    end;
  end;
  for Index := 0 to After.Count - 1 do
  begin
    New := After[Index];
    if not Listed(After, New) then
      Continue;
    Old := Before.Find(New.Id);
    if Old = nil then
    begin
      Lines.Add(Format('+ %s  %s', [New.Id, New.Name]));
      Inc(Result);
      Continue;
    end;
    if Old.Name <> New.Name then
    begin
      Lines.Add(Format('~ %s  name: %s -> %s', [New.Id, Old.Name, New.Name]));
      Inc(Result);
    end;
    if Old.Status <> New.Status then
    begin
      Lines.Add(Format('~ %s  status: %s -> %s', [New.Id, StatusName(Old.Status), StatusName(New.Status)]));
      Inc(Result);
    end;
    if Old.Driver <> New.Driver then
    begin
      Lines.Add(Format('~ %s  driver: %s -> %s', [New.Id, Old.Driver, New.Driver]));
      Inc(Result);
    end;
  end;
end;

end.
