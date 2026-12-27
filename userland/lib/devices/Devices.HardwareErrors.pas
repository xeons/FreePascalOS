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
  The kernel's hardware error records (/dev/hardwareerrors,
  Abi.HardwareErrors.inc, docs/architecture/hardware-errors.md): the
  summary, the records kept (this boot's and those found from the
  previous one), a device's counts, and their words.

  Anyone may read them; error injection (einj=on) is root's.
}
unit Devices.HardwareErrors;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Classes,
  Abi.SystemCalls;

const
  HardwareErrorsFile = '/dev/hardwareerrors';

type
  THardwareErrorRecords = array of TAbiHardwareErrorRecord;

function ReadHardwareErrorSummary(out Summary: TAbiHardwareErrorSummary): Boolean;
{ The records kept, oldest first (of NodeId only, unless 0). }
function ReadHardwareErrorRecords(NodeId: QWord): THardwareErrorRecords;
function ReadNodeHardwareErrorCounts(NodeId: QWord; out Counts: TAbiHardwareErrorNodeCounts): Boolean;
function InjectHardwareError(var Injection: TAbiHardwareErrorInjection): LongInt;

function HardwareErrorSeverityText(Severity: LongWord): string;
function HardwareErrorSourceText(Source: LongWord): string;
function MachineCheckFeaturesText(Features: LongWord): string;
function FirmwareTablesText(Tables: LongWord): string;
{ "corrected, 2 recoverable": what Counts holds, '' if nothing. }
function SeverityCountsText(const Counts: array of QWord): string;
{ A record in lines: "time  severity  source  location: summary", then
  its details indented by Indent. }
procedure DescribeHardwareErrorRecord(const Entry: TAbiHardwareErrorRecord; Lines: TStrings; const Indent: string);

implementation

uses
  DateUtils,
  Sys.Kernel;

function OpenErrors: Int64;
begin
  Result := KernelOpen(HardwareErrorsFile, OpenRead);
end;

function ControlErrors(Handle: Int64; Code: QWord; var Data; Size: QWord): Int64;
begin
  Result := KernelControlHandleWithData(Handle, Code, @Data, Size, ControlDataIn or ControlDataOut);
end;

function ReadHardwareErrorSummary(out Summary: TAbiHardwareErrorSummary): Boolean;
var
  Handle: Int64;
begin
  FillChar(Summary, SizeOf(Summary), 0);
  Handle := OpenErrors;
  if Handle < 0 then
    Exit(False);
  Result := ControlErrors(Handle, ControlHardwareErrorsGetSummary, Summary, SizeOf(Summary)) >= 0;
  KernelClose(Handle);
end;

function ReadHardwareErrorRecords(NodeId: QWord): THardwareErrorRecords;
var
  Handle: Int64;
  Query: TAbiHardwareErrorQuery;
  Count: Integer;
begin
  Result := nil;
  Handle := OpenErrors;
  if Handle < 0 then
    Exit;
  FillChar(Query, SizeOf(Query), 0);
  Query.NodeId := NodeId;
  Count := 0;
  while (Count < HardwareErrorRingSize) and
        (ControlErrors(Handle, ControlHardwareErrorsReadRecord, Query, SizeOf(Query)) >= 0) do
  begin
    SetLength(Result, Count + 1);
    Result[Count] := Query.Entry;
    Inc(Count);
    Query.AfterSequence := Query.Entry.Sequence;
    Query.NodeId := NodeId;
  end;
  KernelClose(Handle);
end;

function ReadNodeHardwareErrorCounts(NodeId: QWord; out Counts: TAbiHardwareErrorNodeCounts): Boolean;
var
  Handle: Int64;
begin
  FillChar(Counts, SizeOf(Counts), 0);
  Counts.NodeId := NodeId;
  Handle := OpenErrors;
  if Handle < 0 then
    Exit(False);
  Result := ControlErrors(Handle, ControlHardwareErrorsNodeCounts, Counts, SizeOf(Counts)) >= 0;
  KernelClose(Handle);
end;

function InjectHardwareError(var Injection: TAbiHardwareErrorInjection): LongInt;
var
  Handle: Int64;
begin
  Handle := OpenErrors;
  if Handle < 0 then
    Exit(LongInt(Handle));
  Result := LongInt(ControlErrors(Handle, ControlHardwareErrorsInject, Injection, SizeOf(Injection)));
  KernelClose(Handle);
end;

function HardwareErrorSeverityText(Severity: LongWord): string;
begin
  case Severity of
    HardwareErrorSeverityInformational: Result := 'informational';
    HardwareErrorSeverityCorrected: Result := 'corrected';
    HardwareErrorSeverityRecoverable: Result := 'recoverable';
    HardwareErrorSeverityFatal: Result := 'fatal';
  else
    Result := 'unknown';
  end;
end;

function HardwareErrorSourceText(Source: LongWord): string;
begin
  case Source of
    HardwareErrorSourceMachineCheck: Result := 'machine check';
    HardwareErrorSourcePciExpress: Result := 'PCIe AER';
    HardwareErrorSourcePortContainment: Result := 'PCIe DPC';
    HardwareErrorSourceFirmware: Result := 'firmware (GHES)';
    HardwareErrorSourceBootRecord: Result := 'boot error region (BERT)';
    HardwareErrorSourceStoredRecord: Result := 'error record store (ERST)';
    HardwareErrorSourceDmaRemapping: Result := 'DMA remapping';
  else
    Result := 'unknown';
  end;
end;

procedure AddWord(var Text: string; const Word: string);
begin
  if Text <> '' then
    Text := Text + ', ';
  Text := Text + Word;
end;

function MachineCheckFeaturesText(Features: LongWord): string;
begin
  Result := '';
  if (Features and MachineCheckFeatureGlobalControl) <> 0 then AddWord(Result, 'MCG_CTL');
  if (Features and MachineCheckFeatureCorrectedInterrupt) <> 0 then AddWord(Result, 'CMCI');
  if (Features and MachineCheckFeatureSoftwareRecovery) <> 0 then AddWord(Result, 'software recovery');
  if (Features and MachineCheckFeatureLocal) <> 0 then AddWord(Result, 'local machine checks');
  if (Features and MachineCheckFeatureScalable) <> 0 then AddWord(Result, 'scalable MCA');
  if (Features and MachineCheckFeatureThresholdInterrupt) <> 0 then AddWord(Result, 'threshold interrupt');
  if (Features and MachineCheckFeatureDeferredInterrupt) <> 0 then AddWord(Result, 'deferred error interrupt');
  if (Features and MachineCheckFeatureRecoverySupport) <> 0 then AddWord(Result, 'uncorrected error recovery');
  if Result = '' then
    Result := 'none';
end;

function FirmwareTablesText(Tables: LongWord): string;
begin
  Result := '';
  if (Tables and FirmwareErrorTableHest) <> 0 then AddWord(Result, 'HEST');
  if (Tables and FirmwareErrorTableBert) <> 0 then AddWord(Result, 'BERT');
  if (Tables and FirmwareErrorTableErst) <> 0 then
    if (Tables and FirmwareErrorTableErstWorks) <> 0 then
      AddWord(Result, 'ERST (in use)')
    else
      AddWord(Result, 'ERST (not usable)');
  if (Tables and FirmwareErrorTableEinj) <> 0 then
    if (Tables and FirmwareErrorTableEinjEnabled) <> 0 then
      AddWord(Result, 'EINJ (on)')
    else
      AddWord(Result, 'EINJ (off; einj=on)');
  if Result = '' then
    Result := 'none';
end;

function SeverityCountsText(const Counts: array of QWord): string;
var
  Severity: Integer;
begin
  Result := '';
  for Severity := High(Counts) downto 0 do
    if Counts[Severity] > 0 then
      AddWord(Result, Format('%d %s', [Counts[Severity], HardwareErrorSeverityText(Severity)]));
end;

function TimeText(const Entry: TAbiHardwareErrorRecord): string;
var
  Moment: TDateTime;
begin
  if Entry.WallSeconds > 0 then
  begin
    Moment := UnixToDateTime(Entry.WallSeconds);
    Result := FormatDateTime('yyyy-mm-dd hh:nn:ss', Moment);
  end
  else
    Result := Format('%.3fs', [Entry.TimeNanoseconds / 1e9]);
  if (Entry.Flags and HardwareErrorFlagPreviousBoot) <> 0 then
    Result := 'previous boot ' + Result;
end;

procedure DescribeHardwareErrorRecord(const Entry: TAbiHardwareErrorRecord; Lines: TStrings; const Indent: string);
var
  Details: TStringList;
  Index: Integer;
  Flags: string;
begin
  Lines.Add(Format('%s#%d  %s  %s  %s  %s: %s', [Indent, Entry.Sequence, TimeText(Entry),
    HardwareErrorSeverityText(Entry.Severity), HardwareErrorSourceText(Entry.Source), PChar(@Entry.Location[0]),
    PChar(@Entry.Summary[0])]));
  Flags := '';
  if (Entry.Flags and HardwareErrorFlagOverflow) <> 0 then AddWord(Flags, 'overflow (errors were lost)');
  if (Entry.Flags and HardwareErrorFlagStorm) <> 0 then AddWord(Flags, 'storm');
  if (Entry.Flags and HardwareErrorFlagProcessEnded) <> 0 then AddWord(Flags, 'a program was ended');
  if (Entry.Flags and HardwareErrorFlagDeviceRecovered) <> 0 then AddWord(Flags, 'the device recovered');
  if (Entry.Flags and HardwareErrorFlagPanicked) <> 0 then AddWord(Flags, 'the kernel panicked');
  if (Entry.Flags and HardwareErrorFlagPageRetired) <> 0 then AddWord(Flags, 'the page was retired');
  if (Entry.Flags and HardwareErrorFlagNotLogged) <> 0 then AddWord(Flags, 'not in the log (rate limit)');
  if Flags <> '' then
    Lines.Add(Indent + '    (' + Flags + ')');
  Details := TStringList.Create;
  try
    Details.Text := PChar(@Entry.Details[0]);
    for Index := 0 to Details.Count - 1 do
      if Trim(Details[Index]) <> '' then
        Lines.Add(Indent + '    ' + Trim(Details[Index]));
  finally
    Details.Free;
  end;
end;

end.
