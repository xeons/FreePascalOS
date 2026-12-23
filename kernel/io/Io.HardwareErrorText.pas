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
  Filling in a hardware error record (Abi.HardwareErrors.inc): its
  location, summary and the decoded fields, one "name: value" line each,
  and the raw bytes. No heap and no lock, so the decoders run anywhere -
  the machine check panic path too. Plain Pascal (host test).
}
unit Io.HardwareErrorText;

{$mode objfpc}

interface

uses
  Abi.SystemCalls;

type
  TBitName = record
    Mask: QWord;
    Name: PChar;
  end;

procedure StartHardwareErrorRecord(out Entry: TAbiHardwareErrorRecord; Source, Severity, Component: LongWord);

procedure AddLocation(var Entry: TAbiHardwareErrorRecord; Text: PChar);
procedure AddLocationHex(var Entry: TAbiHardwareErrorRecord; Value: QWord; Digits: LongWord);
procedure AddLocationDecimal(var Entry: TAbiHardwareErrorRecord; Value: QWord);
procedure AddSummary(var Entry: TAbiHardwareErrorRecord; Text: PChar);
procedure AddSummaryHex(var Entry: TAbiHardwareErrorRecord; Value: QWord; Digits: LongWord);
procedure AddSummaryDecimal(var Entry: TAbiHardwareErrorRecord; Value: QWord);

{ A line "Name: Value". }
procedure AddDetail(var Entry: TAbiHardwareErrorRecord; Name, Value: PChar);
procedure AddDetailHex(var Entry: TAbiHardwareErrorRecord; Name: PChar; Value: QWord; Digits: LongWord);
procedure AddDetailDecimal(var Entry: TAbiHardwareErrorRecord; Name: PChar; Value: QWord);
{ "Name: 0x.. (A B C)": the names of the bits of Value that are set. }
procedure AddDetailBits(var Entry: TAbiHardwareErrorRecord; Name: PChar; Value: QWord; Digits: LongWord;
  const Names: array of TBitName);
{ The start of a line, to finish with the Append* below and EndDetail. }
procedure BeginDetail(var Entry: TAbiHardwareErrorRecord; Name: PChar);
procedure AppendDetail(var Entry: TAbiHardwareErrorRecord; Text: PChar);
procedure AppendDetailHex(var Entry: TAbiHardwareErrorRecord; Value: QWord; Digits: LongWord);
{ The hexadecimal digits alone, without "0x" (bus numbers, register
  dumps). }
procedure AppendDetailDigits(var Entry: TAbiHardwareErrorRecord; Value: QWord; Digits: LongWord);
procedure AppendDetailDecimal(var Entry: TAbiHardwareErrorRecord; Value: QWord);
procedure EndDetail(var Entry: TAbiHardwareErrorRecord);

procedure SetRaw(var Entry: TAbiHardwareErrorRecord; Data: Pointer; Length: LongWord);
{ A PCI function: the record's fields and "ssss:bb:dd.f" as its location. }
procedure SetPciFunction(var Entry: TAbiHardwareErrorRecord; Segment: Word; Bus, Device, FunctionNumber: Byte);
procedure AppendPciAddress(Buffer: PChar; Capacity: PtrUInt; Segment: Word; Bus, Device, FunctionNumber: Byte);

function SeverityName(Severity: LongWord): PChar;
function SourceName(Source: LongWord): PChar;
function ComponentName(Component: LongWord): PChar;

implementation

uses
  Runtime.Memory,
  Io.TextBuffers;

procedure StartHardwareErrorRecord(out Entry: TAbiHardwareErrorRecord; Source, Severity, Component: LongWord);
begin
  ZeroMemory(@Entry, SizeOf(Entry));
  Entry.Source := Source;
  Entry.Severity := Severity;
  Entry.Component := Component;
  Entry.Processor := HardwareErrorNoProcessor;
end;

procedure AddLocation(var Entry: TAbiHardwareErrorRecord; Text: PChar);
begin
  AppendText(@Entry.Location[0], SizeOf(Entry.Location), Text);
end;

procedure AddLocationHex(var Entry: TAbiHardwareErrorRecord; Value: QWord; Digits: LongWord);
begin
  AppendHexText(@Entry.Location[0], SizeOf(Entry.Location), Value, Digits);
end;

procedure AddLocationDecimal(var Entry: TAbiHardwareErrorRecord; Value: QWord);
begin
  AppendDecimalText(@Entry.Location[0], SizeOf(Entry.Location), Value);
end;

procedure AddSummary(var Entry: TAbiHardwareErrorRecord; Text: PChar);
begin
  AppendText(@Entry.Summary[0], SizeOf(Entry.Summary), Text);
end;

procedure AddSummaryHex(var Entry: TAbiHardwareErrorRecord; Value: QWord; Digits: LongWord);
begin
  AppendHexText(@Entry.Summary[0], SizeOf(Entry.Summary), Value, Digits);
end;

procedure AddSummaryDecimal(var Entry: TAbiHardwareErrorRecord; Value: QWord);
begin
  AppendDecimalText(@Entry.Summary[0], SizeOf(Entry.Summary), Value);
end;

procedure BeginDetail(var Entry: TAbiHardwareErrorRecord; Name: PChar);
begin
  AppendText(@Entry.Details[0], SizeOf(Entry.Details), Name);
  AppendText(@Entry.Details[0], SizeOf(Entry.Details), ': ');
end;

procedure AppendDetail(var Entry: TAbiHardwareErrorRecord; Text: PChar);
begin
  AppendText(@Entry.Details[0], SizeOf(Entry.Details), Text);
end;

procedure AppendDetailHex(var Entry: TAbiHardwareErrorRecord; Value: QWord; Digits: LongWord);
begin
  AppendText(@Entry.Details[0], SizeOf(Entry.Details), '0x');
  AppendHexText(@Entry.Details[0], SizeOf(Entry.Details), Value, Digits);
end;

procedure AppendDetailDigits(var Entry: TAbiHardwareErrorRecord; Value: QWord; Digits: LongWord);
begin
  AppendHexText(@Entry.Details[0], SizeOf(Entry.Details), Value, Digits);
end;

procedure AppendDetailDecimal(var Entry: TAbiHardwareErrorRecord; Value: QWord);
begin
  AppendDecimalText(@Entry.Details[0], SizeOf(Entry.Details), Value);
end;

procedure EndDetail(var Entry: TAbiHardwareErrorRecord);
begin
  AppendText(@Entry.Details[0], SizeOf(Entry.Details), #10);
end;

procedure AddDetail(var Entry: TAbiHardwareErrorRecord; Name, Value: PChar);
begin
  BeginDetail(Entry, Name);
  AppendDetail(Entry, Value);
  EndDetail(Entry);
end;

procedure AddDetailHex(var Entry: TAbiHardwareErrorRecord; Name: PChar; Value: QWord; Digits: LongWord);
begin
  BeginDetail(Entry, Name);
  AppendDetailHex(Entry, Value, Digits);
  EndDetail(Entry);
end;

procedure AddDetailDecimal(var Entry: TAbiHardwareErrorRecord; Name: PChar; Value: QWord);
begin
  BeginDetail(Entry, Name);
  AppendDetailDecimal(Entry, Value);
  EndDetail(Entry);
end;

procedure AddDetailBits(var Entry: TAbiHardwareErrorRecord; Name: PChar; Value: QWord; Digits: LongWord;
  const Names: array of TBitName);
var
  Index: Integer;
  First: Boolean;
begin
  BeginDetail(Entry, Name);
  AppendDetailHex(Entry, Value, Digits);
  First := True;
  for Index := 0 to High(Names) do
    if (Names[Index].Mask <> 0) and ((Value and Names[Index].Mask) = Names[Index].Mask) then
    begin
      if First then
        AppendDetail(Entry, ' (')
      else
        AppendDetail(Entry, ', ');
      AppendDetail(Entry, Names[Index].Name);
      First := False;
    end;
  if not First then
    AppendDetail(Entry, ')');
  EndDetail(Entry);
end;

procedure SetRaw(var Entry: TAbiHardwareErrorRecord; Data: Pointer; Length: LongWord);
begin
  if Length > SizeOf(Entry.Raw) then
    Length := SizeOf(Entry.Raw);
  if (Data <> nil) and (Length > 0) then
    CopyMemory(@Entry.Raw[0], Data, Length);
  Entry.RawLength := Length;
end;

procedure AppendPciAddress(Buffer: PChar; Capacity: PtrUInt; Segment: Word; Bus, Device, FunctionNumber: Byte);
begin
  AppendHexText(Buffer, Capacity, Segment, 4);
  AppendText(Buffer, Capacity, ':');
  AppendHexText(Buffer, Capacity, Bus, 2);
  AppendText(Buffer, Capacity, ':');
  AppendHexText(Buffer, Capacity, Device, 2);
  AppendText(Buffer, Capacity, '.');
  AppendDecimalText(Buffer, Capacity, FunctionNumber);
end;

procedure SetPciFunction(var Entry: TAbiHardwareErrorRecord; Segment: Word; Bus, Device, FunctionNumber: Byte);
begin
  Entry.Flags := Entry.Flags or HardwareErrorFlagPciValid;
  Entry.PciSegment := Segment;
  Entry.PciBus := Bus;
  Entry.PciDevice := Device;
  Entry.PciFunction := FunctionNumber;
  Entry.Location[0] := #0;
  AppendPciAddress(@Entry.Location[0], SizeOf(Entry.Location), Segment, Bus, Device, FunctionNumber);
end;

function SeverityName(Severity: LongWord): PChar;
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

function SourceName(Source: LongWord): PChar;
begin
  case Source of
    HardwareErrorSourceMachineCheck: Result := 'machine check';
    HardwareErrorSourcePciExpress: Result := 'PCI Express';
    HardwareErrorSourcePortContainment: Result := 'port containment';
    HardwareErrorSourceFirmware: Result := 'firmware';
    HardwareErrorSourceBootRecord: Result := 'boot error record';
    HardwareErrorSourceStoredRecord: Result := 'stored record';
    HardwareErrorSourceDmaRemapping: Result := 'IOMMU';
  else
    Result := 'unknown';
  end;
end;

function ComponentName(Component: LongWord): PChar;
begin
  case Component of
    HardwareErrorComponentProcessor: Result := 'processor';
    HardwareErrorComponentCache: Result := 'cache';
    HardwareErrorComponentMemory: Result := 'memory';
    HardwareErrorComponentPciDevice: Result := 'PCI device';
    HardwareErrorComponentPlatform: Result := 'platform';
  else
    Result := 'unknown';
  end;
end;

end.
