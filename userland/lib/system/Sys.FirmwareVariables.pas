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
  UEFI variables: reading, writing and listing the firmware's variables
  (CallFirmwareVariable; root only). Boot entries (Boot####,
  BootOrder) are variables of the global vendor GUID; Sys.LoadOptions
  reads and builds their contents.

  Every function returns ErrorNone or an error code: ErrorUnsupported
  when the system did not start through UEFI runtime services (a device
  tree boot), ErrorNotFound for a variable that does not exist (or past
  the last name), and the others Abi.FirmwareVariables.inc lists.
}
unit Sys.FirmwareVariables;

{$mode objfpc}{$H+}

interface

uses
  Abi.SystemCalls,
  Sys.FirmwareGuids;

const
  { What boot entries are written with. }
  BootVariableAttributes = FirmwareVariableNonVolatile or FirmwareVariableBootServiceAccess or
    FirmwareVariableRuntimeAccess;

function GetFirmwareVariable(const Name: UnicodeString; const Vendor: TFirmwareGuid;
  out Attributes: LongWord; out Data: TFirmwareData): LongInt;
function SetFirmwareVariable(const Name: UnicodeString; const Vendor: TFirmwareGuid;
  Attributes: LongWord; const Data: TFirmwareData): LongInt;
function DeleteFirmwareVariable(const Name: UnicodeString; const Vendor: TFirmwareGuid): LongInt;
{ The variable after Name and Vendor; an empty Name starts the list. }
function NextFirmwareVariable(var Name: UnicodeString; var Vendor: TFirmwareGuid): LongInt;
{ Whether the firmware's variables can be reached at all. }
function FirmwareVariablesAvailable: Boolean;

implementation

uses
  Sys.Errors;

function Request(var Call: TAbiFirmwareVariableRequest): LongInt;
begin
  Result := ErrorCodeOf(SystemCall(CallFirmwareVariable, QWord(@Call), 0, 0, 0, 0, 0));
end;

{ Name with its terminating zero. }
function TerminatedName(const Name: UnicodeString): UnicodeString;
begin
  Result := Name + WideChar(0);
end;

function GetFirmwareVariable(const Name: UnicodeString; const Vendor: TFirmwareGuid;
  out Attributes: LongWord; out Data: TFirmwareData): LongInt;
var
  Call: TAbiFirmwareVariableRequest;
  Terminated: UnicodeString;
  Capacity: QWord;
begin
  Attributes := 0;
  Data := nil;
  Terminated := TerminatedName(Name);
  Capacity := 1024;
  repeat
    SetLength(Data, Capacity);
    Call := Default(TAbiFirmwareVariableRequest);
    Call.Operation := FirmwareVariableGet;
    Move(Vendor[0], Call.VendorGuid[0], 16);
    Call.NameAddress := QWord(PWideChar(Terminated));
    Call.NameSize := 2 * QWord(Length(Terminated));
    Call.DataAddress := QWord(@Data[0]);
    Call.DataSize := Capacity;
    Result := Request(Call);
    if (Result = ErrorOverflow) and (Call.DataSize > Capacity) then
      Capacity := Call.DataSize
    else
      Break;
  until False;
  if Result <> ErrorNone then
  begin
    Data := nil;
    Exit;
  end;
  SetLength(Data, Call.DataSize);
  Attributes := Call.Attributes;
end;

function SetFirmwareVariable(const Name: UnicodeString; const Vendor: TFirmwareGuid;
  Attributes: LongWord; const Data: TFirmwareData): LongInt;
var
  Call: TAbiFirmwareVariableRequest;
  Terminated: UnicodeString;
begin
  Terminated := TerminatedName(Name);
  Call := Default(TAbiFirmwareVariableRequest);
  Call.Operation := FirmwareVariableSet;
  Call.Attributes := Attributes;
  Move(Vendor[0], Call.VendorGuid[0], 16);
  Call.NameAddress := QWord(PWideChar(Terminated));
  Call.NameSize := 2 * QWord(Length(Terminated));
  if Length(Data) > 0 then
    Call.DataAddress := QWord(@Data[0]);
  Call.DataSize := Length(Data);
  Result := Request(Call);
end;

function DeleteFirmwareVariable(const Name: UnicodeString; const Vendor: TFirmwareGuid): LongInt;
begin
  Result := SetFirmwareVariable(Name, Vendor, 0, nil);
end;

function NextFirmwareVariable(var Name: UnicodeString; var Vendor: TFirmwareGuid): LongInt;
var
  Call: TAbiFirmwareVariableRequest;
  Buffer: array of WideChar;
  Capacity, Index: QWord;
begin
  Capacity := 256;
  repeat
    SetLength(Buffer, Capacity);
    FillChar(Buffer[0], 2 * Capacity, 0);
    if QWord(Length(Name)) >= Capacity then
    begin
      Capacity := Length(Name) + 1;
      Continue;
    end;
    if Length(Name) > 0 then
      Move(Name[1], Buffer[0], 2 * Length(Name));
    Call := Default(TAbiFirmwareVariableRequest);
    Call.Operation := FirmwareVariableNext;
    Move(Vendor[0], Call.VendorGuid[0], 16);
    Call.NameAddress := QWord(@Buffer[0]);
    Call.NameSize := 2 * Capacity;
    Result := Request(Call);
    if (Result = ErrorOverflow) and (Call.NameSize > 2 * Capacity) then
      Capacity := (Call.NameSize + 1) div 2
    else
      Break;
  until False;
  if Result <> ErrorNone then
    Exit;
  Index := 0;
  while (Index < Capacity) and (Buffer[Index] <> WideChar(0)) do
    Inc(Index);
  SetLength(Name, Index);
  if Index > 0 then
    Move(Buffer[0], Name[1], 2 * Index);
  Move(Call.VendorGuid[0], Vendor[0], 16);
end;

function FirmwareVariablesAvailable: Boolean;
var
  Name: UnicodeString;
  Vendor: TFirmwareGuid;
begin
  Name := '';
  FillChar(Vendor, SizeOf(Vendor), 0);
  Result := NextFirmwareVariable(Name, Vendor) <> ErrorUnsupported;
end;

end.
