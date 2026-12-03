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
  fcl-json: JSON parsed, changed and written.
  One of the samples make fpc-packages-test compiles against the
  system's units (tools/FpcPackagesTest).
}
program FclJsonSample;

{$mode objfpc}{$H+}

uses
  SysUtils, Classes, fpjson, jsonparser, SampleChecks;

var
  Data: TJSONData;
  ObjectData: TJSONObject;
begin
  Data := GetJSON('{"name": "FreePascalOS", "numbers": [1, 2, 3], "nested": {"ok": true}}');
  try
    ObjectData := Data as TJSONObject;
    CheckSample(ObjectData.Strings['name'] = 'FreePascalOS', 'string member');
    CheckSample(ObjectData.Arrays['numbers'].Count = 3, 'array member');
    CheckSample(ObjectData.FindPath('nested.ok').AsBoolean, 'FindPath');
    ObjectData.Add('added', 42);
    CheckSample(Pos('"added" : 42', ObjectData.AsJSON) > 0, 'AsJSON');
  finally
    Data.Free;
  end;
  FinishSample('fcl-json');
end.
