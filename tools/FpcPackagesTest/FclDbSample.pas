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
  fcl-db: an in-memory dataset and a CSV dataset.
  One of the samples make fpc-packages-test compiles against the
  system's units (tools/FpcPackagesTest).
}
program FclDbSample;

{$mode objfpc}{$H+}

uses
  SysUtils, Classes, DB, BufDataset, MemDS, CsvDataset, SampleChecks;

var
  Data: TBufDataset;
  Memory: TMemDataset;
begin
  Data := TBufDataset.Create(nil);
  try
    Data.FieldDefs.Add('Name', ftString, 20);
    Data.FieldDefs.Add('Answer', ftInteger);
    Data.CreateDataset;
    Data.Append;
    Data.FieldByName('Name').AsString := 'FreePascalOS';
    Data.FieldByName('Answer').AsInteger := 42;
    Data.Post;
    Data.First;
    CheckSample(Data.FieldByName('Answer').AsInteger = 42, 'TBufDataset');
    CheckSample(Data.RecordCount = 1, 'RecordCount');
  finally
    Data.Free;
  end;
  Memory := TMemDataset.Create(nil);
  try
    Memory.FieldDefs.Add('Value', ftInteger);
    Memory.CreateTable;
    Memory.Open;
    Memory.AppendRecord([7]);
    CheckSample(Memory.Fields[0].AsInteger = 7, 'TMemDataset');
  finally
    Memory.Free;
  end;
  CheckSample(TCSVDataset.ClassName = 'TCSVDataset', 'TCSVDataset');
  FinishSample('fcl-db');
end.
