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

  Translated in part from Linux's iwlwifi driver
  (drivers/net/wireless/intel/iwlwifi), dual licensed GPL-2.0 OR
  BSD-3-Clause, used here under its BSD licence:

  Copyright (C) 2005-2014, 2018-2025 Intel Corporation
  Copyright (C) 2013-2015 Intel Mobile Communications GmbH
  Copyright (C) 2016-2017 Intel Deutschland GmbH
  All rights reserved.

  Redistribution and use in source and binary forms, with or without
  modification, are permitted provided that the following conditions
  are met:

   * Redistributions of source code must retain the above copyright
     notice, this list of conditions and the following disclaimer.
   * Redistributions in binary form must reproduce the above copyright
     notice, this list of conditions and the following disclaimer in
     the documentation and/or other materials provided with the
     distribution.
   * Neither the name Intel Corporation nor the names of its
     contributors may be used to endorse or promote products derived
     from this software without specific prior written permission.

  THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
  "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
  LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
  A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
  OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
  SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
  LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
  DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
  THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
  (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
  OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
}

{
  The Intel Wi-Fi platform tables read from ACPI with the system's AML
  interpreter (iwlwifi's fw/acpi.c): the methods WRDS, EWRD, WGDS, PPAG,
  WTAS and WRDD under the adapter's ACPI device node (the PCI function's
  companion, Io.AcpiPciDevices), and _DSM with Intel's GUID, revision 0,
  every function the query (function 0) marks valid. Each method's Wi-Fi
  package (the one whose first element is domain 7) is flattened for
  IntelWireless.PowerTables, which parses it. The system's and board's
  makers come from SMBIOS (PPAG and TAS are only for approved makers).

  Runs on the bring-up thread (its stack is large enough for AML), the
  interpreter's lock held while it evaluates.
}
unit IntelWireless.PlatformAcpi;

{$mode objfpc}
{$pointermath on}

interface

uses
  Io.Pci,
  IntelWireless.PowerTables;

type
  TPlatformFacts = record
    NodeFound: Boolean;
    WrdsResult, EwrdResult, WgdsResult, PpagResult, WtasResult, WrddResult: Integer;
    DsmQuery: LongWord;
    SystemVendor: array[0..63] of Char;
    BoardVendor: array[0..63] of Char;
    NodePath: array[0..63] of Char;
  end;

{ Reads every table the platform has for the adapter at Pci. }
procedure ReadPlatformTables(Pci: PPciDevice; out Tables: TPowerTables; out Facts: TPlatformFacts);

implementation

uses
  Abi.SystemCalls,
  Firmware.AmlValues,
  Firmware.AmlNamespace,
  Firmware.AmlInterpreter,
  Firmware.AcpiDeviceWalk,
  Firmware.ReportTables,
  Firmware.SmbiosStrings,
  Io.AcpiNamespace,
  Io.AcpiPciDevices,
  IntelWireless.Bytes;

const
  WifiDomain = 7;
  { F21202BF-8F78-4DC6-A5B3-1F738E285ADE as _DSM takes it (the GUID's
    byte order). }
  IntelDsmGuid: array[0..15] of Byte = ($BF, $02, $12, $F2, $78, $8F, $C6, $4D, $A5, $B3, $1F, $73, $8E, $28,
    $5A, $DE);

function MethodOf(Node: PAmlNode; Name: PChar): PAmlNode;
begin
  { As acpi_get_handle from the device: its own child, no search
    upwards. }
  Result := FindChild(Node, SegmentOf(Name));
end;

{ Evaluates Name under Node and flattens its Wi-Fi package. }
procedure ReadPackage(Node: PAmlNode; Name: PChar; out Package: TPlatformPackage);
var
  Method: PAmlNode;
  Value: TAmlValue;
  Outer, Inner: PAmlPackage;
  Index, Element: Integer;
  Number: QWord;
begin
  FillChar(Package, SizeOf(Package), 0);
  Method := MethodOf(Node, Name);
  if (Method = nil) or not EvaluateNode(Method, nil, 0, Value) then
    Exit;
  if (Value.Kind = AmlPackage) and (Value.Package <> nil) and (Value.Package^.Count >= 2) and
    (Value.Package^.Elements[0].Kind = AmlInteger) then
  begin
    Outer := Value.Package;
    for Index := 1 to Integer(Outer^.Count) - 1 do
    begin
      if (Outer^.Elements[Index].Kind <> AmlPackage) or (Outer^.Elements[Index].Package = nil) then
        Continue;
      Inner := Outer^.Elements[Index].Package;
      if (Inner^.Count < 2) or (Inner^.Elements[0].Kind <> AmlInteger) or
        (Inner^.Elements[0].Integer <> WifiDomain) then
        Continue;
      Package.Present := True;
      Package.Revision := Int64(Outer^.Elements[0].Integer);
      Package.Count := Inner^.Count;
      if Package.Count > MaximumPackageValues then
        Package.Count := MaximumPackageValues;
      for Element := 0 to Package.Count - 1 do
        if (Inner^.Elements[Element].Kind = AmlInteger) and
          ValueToInteger(Inner^.Elements[Element], False, Number) then
        begin
          Package.Values[Element] := Int64(Number);
          Package.IsInteger[Element] := True;
        end;
      Break;
    end;
  end;
  ReleaseValue(Value);
end;

{ _DSM(GUID, 0, Func, empty package): an integer, or a buffer's first
  Bytes bytes (little endian). }
function EvaluateDsm(Node: PAmlNode; Func: Integer; Bytes: Integer; out Number: QWord): Boolean;
var
  Method: PAmlNode;
  Arguments: array[0..3] of TAmlValue;
  Value: TAmlValue;
  Data: PByte;
  Index, Length: Integer;
begin
  Result := False;
  Number := 0;
  Method := MethodOf(Node, '_DSM');
  if Method = nil then
    Exit;
  Arguments[0] := MakeBufferFrom(@IntelDsmGuid[0], SizeOf(IntelDsmGuid));
  Arguments[1] := MakeInteger(0);
  Arguments[2] := MakeInteger(Func);
  Arguments[3] := MakePackage(0);
  if EvaluateNode(Method, @Arguments[0], 4, Value) then
  begin
    if Value.Kind = AmlInteger then
    begin
      Number := Value.Integer;
      Result := True;
    end
    else if Value.Kind = AmlBuffer then
    begin
      Data := ValueData(Value);
      Length := ValueLength(Value);
      if Length > Bytes then
        Length := Bytes;
      for Index := Length - 1 downto 0 do
        Number := (Number shl 8) or Data[Index];
      Result := True;
    end;
    ReleaseValue(Value);
  end;
  for Index := 0 to 3 do
    ReleaseValue(Arguments[Index]);
end;

procedure ReadDsm(Node: PAmlNode; var Tables: TPowerTables; var Facts: TPlatformFacts);
var
  Query, Number: QWord;
  Func: Integer;
begin
  if not EvaluateDsm(Node, DsmQuery, 4, Query) then
    Exit;
  Facts.DsmQuery := LongWord(Query);
  for Func := 1 to DsmFunctionCount - 1 do
  begin
    if ((Query and (QWord(1) shl Func)) = 0) or (DsmFunctionBytes[Func] = 0) then
      Continue;
    if EvaluateDsm(Node, Func, DsmFunctionBytes[Func], Number) then
      StoreDsmValue(Tables, Func, Number);
  end;
end;

procedure ReadVendors(var Facts: TPlatformFacts);
var
  Header: TAbiSmbiosTables;
  Table: PByte;
begin
  Table := ReportedSmbiosTable(Header);
  if Table = nil then
    Exit;
  FindSmbiosString(Table, Header.TableLength, SmbiosTypeSystem, SmbiosManufacturerField, @Facts.SystemVendor[0],
    SizeOf(Facts.SystemVendor));
  FindSmbiosString(Table, Header.TableLength, SmbiosTypeBoard, SmbiosManufacturerField, @Facts.BoardVendor[0],
    SizeOf(Facts.BoardVendor));
end;

procedure ReadPlatformTables(Pci: PPciDevice; out Tables: TPowerTables; out Facts: TPlatformFacts);
var
  Node: PAmlNode;
  Package: TPlatformPackage;
begin
  ClearPowerTables(Tables);
  FillChar(Facts, SizeOf(Facts), 0);
  Facts.WrdsResult := TableMissing;
  Facts.EwrdResult := TableMissing;
  Facts.WgdsResult := TableMissing;
  Facts.PpagResult := TableMissing;
  Facts.WtasResult := TableMissing;
  Facts.WrddResult := TableMissing;
  ReadVendors(Facts);
  if not AcpiNamespaceIsLoaded then
    Exit;
  LockAmlInterpreter;
  Node := FindPciDeviceNode(Pci^.Segment, Pci^.Bus, Pci^.Device, Pci^.FunctionNumber);
  if Node <> nil then
  begin
    Facts.NodeFound := True;
    BuildPath(Node, Facts.NodePath);
    { iwl_mvm_get_bios_tables' order: PPAG, WRDS, then EWRD and WGDS. }
    ReadPackage(Node, 'PPAG', Package);
    Facts.PpagResult := ParsePpag(Package, Tables);
    ReadPackage(Node, 'WRDS', Package);
    Facts.WrdsResult := ParseWrds(Package, Tables);
    if Facts.WrdsResult = TableOk then
    begin
      ReadPackage(Node, 'EWRD', Package);
      Facts.EwrdResult := ParseEwrd(Package, Tables);
      ReadPackage(Node, 'WGDS', Package);
      Facts.WgdsResult := ParseWgds(Package, Tables);
    end;
    ReadPackage(Node, 'WTAS', Package);
    Facts.WtasResult := ParseWtas(Package, Tables);
    ReadPackage(Node, 'WRDD', Package);
    Facts.WrddResult := ParseWrdd(Package, Tables);
    ReadDsm(Node, Tables, Facts);
  end;
  UnlockAmlInterpreter;
end;

end.
