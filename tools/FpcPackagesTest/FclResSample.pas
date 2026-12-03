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
  fcl-res and fcl-extra: version information as a resource, written as a .res file and read back.
  One of the samples make fpc-packages-test compiles against the
  system's units (tools/FpcPackagesTest).
}
program FclResSample;

{$mode objfpc}{$H+}

uses
  SysUtils, Classes, Resource, VersionResource, VersionTypes, ResReader, ResWriter, FileInfo, SampleChecks;

var
  Resources, ReadBack: TResources;
  Version: TVersionResource;
  Stream: TMemoryStream;
  FileVersion: TFileProductVersion;
begin
  Resources := TResources.Create;
  ReadBack := TResources.Create;
  Stream := TMemoryStream.Create;
  try
    Version := TVersionResource.Create(nil, nil);
    FileVersion[0] := 4;
    FileVersion[1] := 8;
    FileVersion[2] := 0;
    FileVersion[3] := 0;
    Version.FixedInfo.FileVersion := FileVersion;
    Resources.Add(Version);
    Resources.WriteToStream(Stream, TResResourceWriter.Create);
    CheckSample(Stream.Size > 0, 'resources written');
    Stream.Position := 0;
    ReadBack.LoadFromStream(Stream, TResResourceReader.Create);
    CheckSample(ReadBack.Count = 1, 'resources read');
  finally
    Stream.Free;
    ReadBack.Free;
    Resources.Free;
  end;
  CheckSample(TFileVersionInfo.ClassName = 'TFileVersionInfo', 'TFileVersionInfo');
  FinishSample('fcl-res');
end.
