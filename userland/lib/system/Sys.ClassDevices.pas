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
  The class devices drivers publish (/dev/devices' class requests,
  shared/Abi.Devices.inc; docs/architecture/device-classes.md): power
  supplies, thermal zones and cooling devices, hardware monitors,
  lights, sensors, radio switches, Type-C connectors, SCSI devices,
  card hosts and entropy sources, each with its attributes in its
  class's (Linux's) names and units, and the writable ones set.
}
unit Sys.ClassDevices;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls;

type
  TClassAttributeValue = record
    Name: string;
    Text: string;
    Value: Int64;
    IsText: Boolean;
    Writable: Boolean;
    AnyoneWrites: Boolean;
  end;
  TClassAttributeArray = array of TClassAttributeValue;

  TClassDeviceInfo = record
    Id: LongWord;
    ClassKind: LongWord;
    NodeId: QWord;
    Flags: LongWord;
    Generation: LongWord;
    Changes: LongWord;
    Name: string;
    KindText: string;
    Attributes: TClassAttributeArray;
  end;
  TClassDeviceArray = array of TClassDeviceInfo;

{ Every class device of ClassKind (0: all) on NodeId (0: all), with
  their attributes when WithAttributes. Empty if /dev/devices is not
  there. }
function ListClassDevices(ClassKind: LongWord; NodeId: QWord; WithAttributes: Boolean): TClassDeviceArray;
{ Device's attributes again: ErrorNone or an error code. }
function ReadClassAttributes(var Device: TClassDeviceInfo): LongInt;
function SetClassAttributeInteger(Id: LongWord; const Name: string; Value: Int64): LongInt;
function SetClassAttributeText(Id: LongWord; const Name, Text: string): LongInt;
{ An attribute's value (Default if it has none); for an enumerated one
  its number. }
function ClassAttributeInteger(constref Device: TClassDeviceInfo; const Name: string; Default: Int64): Int64;
{ Its words ('' if none): an enumerated one's or a text one's. }
function ClassAttributeText(constref Device: TClassDeviceInfo; const Name: string): string;
function HasClassAttribute(constref Device: TClassDeviceInfo; const Name: string): Boolean;
{ "power supply", "thermal zone", ... }
function ClassKindText(ClassKind: LongWord): string;
{ The class's attribute as text: "Charging", "45000", "4.2 V" left to
  the caller. }
function ClassAttributeDisplay(constref Attribute: TClassAttributeValue): string;

implementation

uses
  Math,
  Sys.Kernel,
  Sys.Errors;

const
  DevicesPath = '/dev/devices';

function Control(Handle: Int64; Code: QWord; var Data; Size: QWord): LongInt;
var
  Answer: Int64;
begin
  Answer := KernelControlHandleWithData(Handle, Code, @Data, Size, ControlDataIn or ControlDataOut);
  if Answer < 0 then
    Result := ErrorCodeOf(Answer)
  else
    Result := ErrorNone;
end;

function FixedText(Text: PChar; Capacity: Integer): string;
var
  Length_: Integer;
begin
  Length_ := 0;
  while (Length_ < Capacity) and (Text[Length_] <> #0) do
    Inc(Length_);
  SetString(Result, Text, Length_);
end;

procedure TakeSummary(constref Summary: TAbiClassDeviceSummary; out Device: TClassDeviceInfo);
begin
  Device.Id := Summary.Id;
  Device.ClassKind := Summary.ClassKind;
  Device.NodeId := Summary.NodeId;
  Device.Flags := Summary.Flags;
  Device.Generation := Summary.Generation;
  Device.Changes := Summary.Changes;
  Device.Name := FixedText(@Summary.Name[0], ClassDeviceNameLength);
  Device.KindText := FixedText(@Summary.KindText[0], ClassDeviceNameLength);
  Device.Attributes := nil;
end;

function ReadAttributesWith(Handle: Int64; var Device: TClassDeviceInfo): LongInt;
var
  Page: TAbiClassDeviceAttributes;
  Index: Integer;
  Count: Integer;
  Attribute: TClassAttributeValue;
begin
  Device.Attributes := nil;
  Count := 0;
  repeat
    FillChar(Page, SizeOf(Page), 0);
    Page.Id := Device.Id;
    Page.Skip := Count;
    Result := Control(Handle, ControlDevicesDescribeClassDevice, Page, SizeOf(Page));
    if Result <> ErrorNone then
      Exit;
    if Count = 0 then
      TakeSummary(Page.Device, Device);
    SetLength(Device.Attributes, Count + Integer(Page.Count));
    for Index := 0 to Integer(Page.Count) - 1 do
    begin
      Attribute.Name := FixedText(@Page.Attributes[Index].Name[0], ClassAttributeNameLength);
      Attribute.Text := FixedText(@Page.Attributes[Index].Text[0], ClassAttributeTextLength);
      Attribute.Value := Page.Attributes[Index].Value;
      Attribute.IsText := Page.Attributes[Index].Kind = ClassAttributeKindText;
      Attribute.Writable := Page.Attributes[Index].Flags and ClassAttributeWritable <> 0;
      Attribute.AnyoneWrites := Page.Attributes[Index].Flags and ClassAttributeAnyoneWrites <> 0;
      Device.Attributes[Count + Index] := Attribute;
    end;
    Inc(Count, Page.Count);
  until (Page.More = 0) or (Page.Count = 0);
  Result := ErrorNone;
end;

function ListClassDevices(ClassKind: LongWord; NodeId: QWord; WithAttributes: Boolean): TClassDeviceArray;
var
  Handle: Int64;
  List: TAbiClassDeviceList;
  Index: Integer;
  Count: Integer;
begin
  Result := nil;
  Handle := KernelOpen(DevicesPath, OpenRead);
  if Handle < 0 then
    Exit;
  Count := 0;
  FillChar(List, SizeOf(List), 0);
  repeat
    List.ClassKind := ClassKind;
    List.NodeId := NodeId;
    if Control(Handle, ControlDevicesListClassDevices, List, SizeOf(List)) <> ErrorNone then
      Break;
    SetLength(Result, Count + Integer(List.Count));
    for Index := 0 to Integer(List.Count) - 1 do
    begin
      TakeSummary(List.Devices[Index], Result[Count + Index]);
      if WithAttributes then
        ReadAttributesWith(Handle, Result[Count + Index]);
    end;
    Inc(Count, List.Count);
    if List.Count > 0 then
      List.AfterId := List.Devices[List.Count - 1].Id;
  until (List.More = 0) or (List.Count = 0);
  KernelClose(Handle);
end;

function ReadClassAttributes(var Device: TClassDeviceInfo): LongInt;
var
  Handle: Int64;
begin
  Handle := KernelOpen(DevicesPath, OpenRead);
  if Handle < 0 then
    Exit(ErrorCodeOf(Handle));
  Result := ReadAttributesWith(Handle, Device);
  KernelClose(Handle);
end;

function SetAttribute(Id: LongWord; const Name: string; Kind: LongWord; Value: Int64; const Text: string): LongInt;
var
  Handle: Int64;
  Write: TAbiClassAttributeWrite;
begin
  FillChar(Write, SizeOf(Write), 0);
  Write.Id := Id;
  Move(PChar(Name)^, Write.Attribute.Name[0], Min(Length(Name), ClassAttributeNameLength - 1));
  Write.Attribute.Kind := Kind;
  Write.Attribute.Value := Value;
  if Text <> '' then
    Move(PChar(Text)^, Write.Attribute.Text[0], Min(Length(Text), ClassAttributeTextLength - 1));
  Handle := KernelOpen(DevicesPath, OpenRead);
  if Handle < 0 then
    Exit(ErrorCodeOf(Handle));
  Result := Control(Handle, ControlDevicesSetClassAttribute, Write, SizeOf(Write));
  KernelClose(Handle);
end;

function SetClassAttributeInteger(Id: LongWord; const Name: string; Value: Int64): LongInt;
begin
  Result := SetAttribute(Id, Name, ClassAttributeKindInteger, Value, '');
end;

function SetClassAttributeText(Id: LongWord; const Name, Text: string): LongInt;
begin
  Result := SetAttribute(Id, Name, ClassAttributeKindText, 0, Text);
end;

function FindAttribute(constref Device: TClassDeviceInfo; const Name: string): Integer;
var
  Index: Integer;
begin
  for Index := 0 to High(Device.Attributes) do
    if Device.Attributes[Index].Name = Name then
      Exit(Index);
  Result := -1;
end;

function ClassAttributeInteger(constref Device: TClassDeviceInfo; const Name: string; Default: Int64): Int64;
var
  Index: Integer;
begin
  Index := FindAttribute(Device, Name);
  if Index < 0 then
    Exit(Default);
  if Device.Attributes[Index].IsText and (Device.Attributes[Index].Value = 0) and
     (Device.Attributes[Index].Text <> '') and TryStrToInt64(Device.Attributes[Index].Text, Result) then
    Exit;
  Result := Device.Attributes[Index].Value;
end;

function ClassAttributeText(constref Device: TClassDeviceInfo; const Name: string): string;
var
  Index: Integer;
begin
  Index := FindAttribute(Device, Name);
  if Index < 0 then
    Exit('');
  if Device.Attributes[Index].IsText then
    Result := Device.Attributes[Index].Text
  else
    Result := IntToStr(Device.Attributes[Index].Value);
end;

function HasClassAttribute(constref Device: TClassDeviceInfo; const Name: string): Boolean;
begin
  Result := FindAttribute(Device, Name) >= 0;
end;

function ClassKindText(ClassKind: LongWord): string;
begin
  case ClassKind of
    DeviceClassPowerSupply: Result := 'power supply';
    DeviceClassThermalZone: Result := 'thermal zone';
    DeviceClassCoolingDevice: Result := 'cooling device';
    DeviceClassHardwareMonitor: Result := 'hardware monitor';
    DeviceClassLight: Result := 'light';
    DeviceClassSensor: Result := 'sensor';
    DeviceClassRadioSwitch: Result := 'radio switch';
    DeviceClassTypecPort: Result := 'USB-C port';
    DeviceClassTypecPartner: Result := 'USB-C partner';
    DeviceClassTypecCable: Result := 'USB-C cable';
    DeviceClassTypecAltMode: Result := 'USB-C alternate mode';
    DeviceClassScsiDevice: Result := 'SCSI device';
    DeviceClassCardHost: Result := 'card host';
    DeviceClassMemoryCard: Result := 'memory card';
    DeviceClassEntropySource: Result := 'entropy source';
  else
    Result := 'class device';
  end;
end;

function ClassAttributeDisplay(constref Attribute: TClassAttributeValue): string;
begin
  if Attribute.IsText then
    Result := Attribute.Text
  else
    Result := IntToStr(Attribute.Value);
end;

end.
