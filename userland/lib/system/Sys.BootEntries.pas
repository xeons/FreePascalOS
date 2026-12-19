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
  The firmware's boot entries as a whole (Boot#### and BootOrder in the
  global variables, Sys.FirmwareVariables, built by Sys.LoadOptions):
  listing them, reading and writing the order, and making an entry for
  a file on a GPT partition, first or last in the order. bootentries
  and the installer make their entries through CreateBootEntry.

  Each returns ErrorNone or the firmware's error (ErrorUnsupported
  without runtime services: a device tree boot).
}
unit Sys.BootEntries;

{$mode objfpc}
{$H+}

interface

uses
  Sys.FirmwareGuids,
  Sys.LoadOptions;

const
  { CreateBootEntry: the first number no entry has. }
  FirstFreeBootEntry = -1;

{ BootOrder (empty when the firmware has none); ErrorInvalidArgument
  when it is malformed. }
function ReadBootOrder(out Order: TBootOrder): LongInt;
function WriteBootOrder(const Order: TBootOrder): LongInt;
{ The numbers of every Boot#### variable, in the firmware's order. }
function ListBootEntryNumbers(out Numbers: TBootOrder): LongInt;
function BootOrderContains(const Order: TBootOrder; Number: Word): Boolean;
{ Writes Boot#### (active, non-volatile, boot service and runtime
  access) for FilePath ("\EFI\VENDOR\X.EFI" or with slashes) on Drive
  and puts it first in BootOrder (last with AtEnd); Number is the one
  used (RequestedNumber, or the first free). }
function CreateBootEntry(const Description: string; constref Drive: THardDrivePath; const FilePath: string;
  RequestedNumber: LongInt; AtEnd: Boolean; out Number: Word; out Option: TLoadOption): LongInt;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.FirmwareVariables;

const
  BootOrderName = 'BootOrder';

function ReadBootOrder(out Order: TBootOrder): LongInt;
var
  Data: TFirmwareData;
  Attributes: LongWord;
begin
  Order := nil;
  Result := GetFirmwareVariable(BootOrderName, GlobalVariableGuid, Attributes, Data);
  if Result = ErrorNotFound then
    Exit(ErrorNone);
  if (Result = ErrorNone) and not ParseBootOrder(Data, Order) then
    Result := ErrorInvalidArgument;
end;

function WriteBootOrder(const Order: TBootOrder): LongInt;
begin
  Result := SetFirmwareVariable(BootOrderName, GlobalVariableGuid, BootVariableAttributes, BuildBootOrder(Order));
end;

function ListBootEntryNumbers(out Numbers: TBootOrder): LongInt;
var
  Name: UnicodeString;
  Vendor: TFirmwareGuid;
  Number: Word;
begin
  Numbers := nil;
  Name := '';
  FillChar(Vendor, SizeOf(Vendor), 0);
  repeat
    Result := NextFirmwareVariable(Name, Vendor);
    if Result = ErrorNotFound then
      Exit(ErrorNone);
    if Result <> ErrorNone then
      Exit;
    if FirmwareGuidsEqual(Vendor, GlobalVariableGuid) and ParseBootOptionName(Name, Number) then
    begin
      SetLength(Numbers, Length(Numbers) + 1);
      Numbers[High(Numbers)] := Number;
    end;
  until False;
end;

function BootOrderContains(const Order: TBootOrder; Number: Word): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(Order) do
    if Order[Index] = Number then
      Exit(True);
  Result := False;
end;

function CreateBootEntry(const Description: string; constref Drive: THardDrivePath; const FilePath: string;
  RequestedNumber: LongInt; AtEnd: Boolean; out Number: Word; out Option: TLoadOption): LongInt;
var
  All, Order, NewOrder: TBootOrder;
  Index: Integer;
begin
  Number := 0;
  Option := Default(TLoadOption);
  Result := ListBootEntryNumbers(All);
  if Result <> ErrorNone then
    Exit;
  if RequestedNumber >= 0 then
    Number := Word(RequestedNumber)
  else
    while BootOrderContains(All, Number) do
      Inc(Number);
  Option.Attributes := LoadOptionActive;
  Option.Description := UTF8Decode(Description);
  Option.FilePath := BuildHardDriveFilePath(Drive, UTF8Decode(StringReplace(FilePath, '/', '\', [rfReplaceAll])));
  Result := SetFirmwareVariable(BootOptionName(Number), GlobalVariableGuid, BootVariableAttributes,
    BuildLoadOption(Option));
  if Result <> ErrorNone then
    Exit;
  Result := ReadBootOrder(Order);
  if Result <> ErrorNone then
    Exit;
  NewOrder := nil;
  if not AtEnd then
  begin
    SetLength(NewOrder, 1);
    NewOrder[0] := Number;
  end;
  for Index := 0 to High(Order) do
    if Order[Index] <> Number then
    begin
      SetLength(NewOrder, Length(NewOrder) + 1);
      NewOrder[High(NewOrder)] := Order[Index];
    end;
  if AtEnd then
  begin
    SetLength(NewOrder, Length(NewOrder) + 1);
    NewOrder[High(NewOrder)] := Number;
  end;
  Result := WriteBootOrder(NewOrder);
end;

end.
