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
  The Report button and devices report: today's hardware report
  (HardwareReport.Run: report.txt with the tables and dumps beside it)
  and the device tree with it (devices.txt, devices.json), in one
  folder to attach to a bug.

  Unless identifiers are asked for, what identifies this very machine is
  replaced by placeholders (Devices.Placeholders) in every text file of
  the folder, the EDID dumps in report.txt are left out, and the binary
  files that hold serial numbers (smbios*.bin, edid*.bin, the USB
  descriptors and storage identify data: usb/*.bin, storage/*.bin) are
  not kept.
}
unit Devices.Report;

{$mode objfpc}{$H+}

interface

uses
  Classes,
  SysUtils,
  Devices.Model,
  HardwareReport.Run;

type
  TDeviceReportOptions = record
    IncludeIdentifiers: Boolean;
    Hardware: THardwareReportOptions;
  end;

function DefaultDeviceReportOptions: TDeviceReportOptions;
{ Writes the report into Folder; False if report.txt could not be
  written. ReportPath: devices.txt's path. }
function WriteDeviceReport(const Folder: string; Tree: TDeviceTree; constref Options: TDeviceReportOptions;
  out ReportPath: string): Boolean;
{ Placeholders for the identifiers in the text files of Folder; the
  binary files that hold serial numbers removed. }
procedure ScrubReportFolder(const Folder: string);
{ devices.txt's lines: the summary, every view and every device
  (Placeholders nil: identifiers kept). The caller frees them. }
function DeviceTreeLines(Tree: TDeviceTree; Placeholders: TObject): TStringList;
{ devices.json's text. }
function DeviceTreeJson(Tree: TDeviceTree; IncludeIdentifiers: Boolean): string;

implementation

uses
  Json.Values,
  HardwareReport.Writer,
  Devices.Views,
  Devices.Json,
  Devices.Placeholders,
  Devices.TextOutput;

function DefaultDeviceReportOptions: TDeviceReportOptions;
begin
  Result.IncludeIdentifiers := False;
  Result.Hardware := DefaultHardwareReportOptions;
end;

function IsHexDumpLine(const Line: string): Boolean;
var
  Text: string;
  Index: Integer;
begin
  Text := Trim(Line);
  Result := (Length(Text) > 5) and (Text[5] = ':');
  if Result then
    for Index := 1 to 4 do
      if not (Text[Index] in ['0'..'9', 'a'..'f', 'A'..'F']) then
        Exit(False);
end;

procedure ScrubFile(const Path: string; Placeholders: TPlaceholders);
var
  Lines: TStringList;
  Index: Integer;
  InEdid: Boolean;
begin
  Lines := TStringList.Create;
  try
    try
      Lines.LoadFromFile(Path);
    except
      on EStreamError do
        Exit;
    end;
    InEdid := False;
    Index := 0;
    while Index < Lines.Count do
    begin
      if Pos('EDID ', Lines[Index]) > 0 then
        InEdid := True
      else if InEdid and IsHexDumpLine(Lines[Index]) then
      begin
        Lines.Delete(Index);
        Continue;
      end
      else if InEdid and (Copy(Lines[Index], 1, 6) <> '      ') then
        InEdid := False;
      Lines[Index] := Placeholders.ScrubLine(Lines[Index]);
      Inc(Index);
    end;
    Lines.SaveToFile(Path);
  finally
    Lines.Free;
  end;
end;

procedure ScrubFolder(const Folder: string; Placeholders: TPlaceholders);
var
  Search: TSearchRec;
  Path: string;
  Extension: string;
begin
  if FindFirst(IncludeTrailingPathDelimiter(Folder) + '*', faAnyFile, Search) <> 0 then
    Exit;
  repeat
    if (Search.Name = '.') or (Search.Name = '..') then
      Continue;
    Path := IncludeTrailingPathDelimiter(Folder) + Search.Name;
    if (Search.Attr and faDirectory) <> 0 then
      ScrubFolder(Path, Placeholders)
    else
    begin
      Extension := LowerCase(ExtractFileExt(Search.Name));
      if (Copy(Search.Name, 1, 6) = 'smbios') or (Copy(Search.Name, 1, 4) = 'edid') or
         ((Extension = '.bin') and ((ExtractFileName(ExcludeTrailingPathDelimiter(Folder)) = 'usb') or
         (ExtractFileName(ExcludeTrailingPathDelimiter(Folder)) = 'storage'))) then
        DeleteFile(Path)
      else if (Extension = '.txt') or (Extension = '.log') then
        ScrubFile(Path, Placeholders);
    end;
  until FindNext(Search) <> 0;
  FindClose(Search);
end;

procedure ScrubReportFolder(const Folder: string);
var
  Placeholders: TPlaceholders;
begin
  Placeholders := TPlaceholders.Create;
  try
    ScrubFolder(Folder, Placeholders);
  finally
    Placeholders.Free;
  end;
end;

procedure SaveText(const Path: string; const Text: string);
var
  Lines: TStringList;
begin
  Lines := TStringList.Create;
  try
    Lines.Text := Text;
    Lines.SaveToFile(Path);
  finally
    Lines.Free;
  end;
end;

function DeviceTreeLines(Tree: TDeviceTree; Placeholders: TObject): TStringList;
var
  View: TDeviceView;
  Root: TDeviceViewItem;
  Index: Integer;
begin
  Result := TStringList.Create;
  WriteSummary(Tree, Result);
  for View := Low(TDeviceView) to High(TDeviceView) do
  begin
    Result.Add('');
    Result.Add('== ' + ViewName(View));
    Root := BuildView(Tree, View, NoFilter);
    try
      WriteView(Root, View, Result);
    finally
      Root.Free;
    end;
  end;
  Result.Add('');
  Result.Add('== Devices');
  for Index := 0 to Tree.Count - 1 do
  begin
    Result.Add('');
    WriteNode(Tree[Index], Result, TPlaceholders(Placeholders), True);
  end;
end;

function DeviceTreeJson(Tree: TDeviceTree; IncludeIdentifiers: Boolean): string;
var
  Json: TJsonObject;
  JsonOptions: TDeviceJsonOptions;
begin
  JsonOptions.IncludeIdentifiers := IncludeIdentifiers;
  JsonOptions.IncludeDetails := True;
  Json := TreeToJson(Tree, JsonOptions);
  try
    Result := Json.ToPrettyJson;
  finally
    Json.Free;
  end;
end;

function WriteDeviceReport(const Folder: string; Tree: TDeviceTree; constref Options: TDeviceReportOptions;
  out ReportPath: string): Boolean;
var
  Writer: TReportWriter;
  HardwarePath: string;
  Lines: TStringList;
  Placeholders: TPlaceholders;
  Hardware: THardwareReportOptions;
begin
  ReportPath := '';
  Hardware := Options.Hardware;
  if Hardware.Tree = nil then
    Hardware.Tree := Tree;
  Result := WriteHardwareReport(Folder, Hardware, Writer, HardwarePath);
  if not Result then
    Exit;
  Writer.Free;
  Placeholders := nil;
  if not Options.IncludeIdentifiers then
    Placeholders := TPlaceholders.Create;
  Lines := nil;
  try
    Lines := DeviceTreeLines(Tree, Placeholders);
    ReportPath := IncludeTrailingPathDelimiter(Folder) + 'devices.txt';
    Lines.SaveToFile(ReportPath);
  finally
    Lines.Free;
    Placeholders.Free;
  end;
  SaveText(IncludeTrailingPathDelimiter(Folder) + 'devices.json', DeviceTreeJson(Tree, Options.IncludeIdentifiers));
  if not Options.IncludeIdentifiers then
    ScrubReportFolder(Folder);
end;

end.
