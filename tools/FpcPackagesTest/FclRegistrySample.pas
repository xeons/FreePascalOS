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
  fcl-registry: TRegistry kept in an XML file.
  One of the samples make fpc-packages-test compiles against the
  system's units (tools/FpcPackagesTest).
}
program FclRegistrySample;

{$mode objfpc}{$H+}

uses
  SysUtils, Classes, Registry, SampleChecks;

var
  Settings: TRegistry;
begin
  Settings := TRegistry.Create;
  try
    CheckSample(Settings.OpenKey('Software/FreePascalOS/Sample', True), 'OpenKey');
    Settings.WriteInteger('Answer', 42);
    CheckSample(Settings.ReadInteger('Answer') = 42, 'ReadInteger');
    Settings.CloseKey;
  finally
    Settings.Free;
  end;
  FinishSample('fcl-registry');
end.
