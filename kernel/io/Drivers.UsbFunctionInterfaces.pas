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
  What a function of a USB device is made of, from its configuration
  descriptor, for a grant that covers a whole function (a camera's
  video control and streaming interfaces, an audio device's control and
  streaming interfaces: docs/architecture/driver-framework-user-mode-u2.md)
  and for alternate settings selected through a grant:

    - FindUsbFunctionInterfaces: the interfaces that go with a control
      interface. The interface association descriptor that holds it
      (USB 3.2, 9.6.4) if there is one; else the class-specific header
      of a video control interface (UVC 1.5, 3.7.2: baInterfaceNr) or of
      an audio control interface (UAC 1.0, 4.3.2: baInterfaceNr), or the
      union functional descriptor of a communications interface (CDC
      1.2, 5.2.3.2: bControlInterface and bSubordinateInterface0..,
      a CDC ACM serial port's data interface); else the control
      interface alone.
    - FindUsbSettingEndpoints: the endpoints of one alternate setting of
      an interface, wMaxPacketSize as it is (bits 11-12: a high speed
      endpoint's extra transactions); False if the setting is not
      there.

  Anything cut short is not read past. Plain Pascal (make
  usb-descriptor-test).
}
unit Drivers.UsbFunctionInterfaces;

{$mode objfpc}
{$pointermath on}

interface

const
  UsbMaximumFunctionInterfaces = 8;
  UsbMaximumSettingEndpoints = 8;

type
  TUsbSettingEndpoint = record
    Address: Byte;
    Attributes: Byte;
    RawMaximumPacket: Word;
    Interval: Byte;
  end;

  TUsbFunctionInterfaces = record
    Count: Integer;
    { The control interface first. }
    Numbers: array[0..UsbMaximumFunctionInterfaces - 1] of Byte;
  end;

  TUsbSettingEndpoints = record
    Count: Integer;
    Endpoints: array[0..UsbMaximumSettingEndpoints - 1] of TUsbSettingEndpoint;
  end;

procedure FindUsbFunctionInterfaces(Data: PByte; Length: LongWord; ControlInterface: Byte;
  out Interfaces: TUsbFunctionInterfaces);
function FindUsbSettingEndpoints(Data: PByte; Length: LongWord; InterfaceNumber, Setting: Byte;
  out Endpoints: TUsbSettingEndpoints): Boolean;
{ How many alternate settings interface InterfaceNumber has (0: none). }
function CountUsbSettings(Data: PByte; Length: LongWord; InterfaceNumber: Byte): Integer;

implementation

const
  DescriptorInterface = 4;
  DescriptorEndpoint = 5;
  DescriptorInterfaceAssociation = 11;
  DescriptorClassInterface = $24;
  ClassAudio = $01;
  ClassCommunications = $02;
  ClassVideo = $0E;
  UnionSubtype = $06;
  SubclassControl = $01;
  HeaderSubtype = $01;

procedure AddNumber(var Interfaces: TUsbFunctionInterfaces; Number: Byte);
var
  Index: Integer;
begin
  for Index := 0 to Interfaces.Count - 1 do
    if Interfaces.Numbers[Index] = Number then
      Exit;
  if Interfaces.Count = UsbMaximumFunctionInterfaces then
    Exit;
  Interfaces.Numbers[Interfaces.Count] := Number;
  Inc(Interfaces.Count);
end;

{ The descriptor at Position is whole (False: the walk ends). }
function DescriptorIsWhole(Data: PByte; Length, Position: LongWord): Boolean;
begin
  Result := (Position + 2 <= Length) and (Data[Position] >= 2) and (Position + Data[Position] <= Length);
end;

procedure FindUsbFunctionInterfaces(Data: PByte; Length: LongWord; ControlInterface: Byte;
  out Interfaces: TUsbFunctionInterfaces);
var
  Position: LongWord;
  Size: Byte;
  Descriptor: PByte;
  First: Byte;
  Count: Byte;
  Index: Integer;
  InControl: Boolean;
  ControlClass: Byte;
  Listed: Integer;
  ListAt: Integer;
begin
  Interfaces.Count := 0;
  AddNumber(Interfaces, ControlInterface);
  if (Data = nil) or (Length < 9) then
    Exit;
  { An association that holds the control interface. }
  Position := 0;
  while DescriptorIsWhole(Data, Length, Position) do
  begin
    Descriptor := Data + Position;
    Size := Descriptor[0];
    if (Descriptor[1] = DescriptorInterfaceAssociation) and (Size >= 8) then
    begin
      First := Descriptor[2];
      Count := Descriptor[3];
      if (Count > 0) and (ControlInterface >= First) and (ControlInterface < Integer(First) + Count) then
      begin
        for Index := 0 to Count - 1 do
          AddNumber(Interfaces, Byte(First + Index));
        Exit;
      end;
    end;
    Position := Position + Size;
  end;
  { The control interface's class-specific header. }
  Position := 0;
  InControl := False;
  ControlClass := 0;
  while DescriptorIsWhole(Data, Length, Position) do
  begin
    Descriptor := Data + Position;
    Size := Descriptor[0];
    if (Descriptor[1] = DescriptorInterface) and (Size >= 9) then
    begin
      InControl := (Descriptor[2] = ControlInterface) and (Descriptor[3] = 0) and
        (((Descriptor[6] = SubclassControl) and ((Descriptor[5] = ClassVideo) or (Descriptor[5] = ClassAudio))) or
         (Descriptor[5] = ClassCommunications));
      ControlClass := Descriptor[5];
    end
    else if InControl and (ControlClass = ClassCommunications) and (Descriptor[1] = DescriptorClassInterface) and
            (Size >= 5) and (Descriptor[2] = UnionSubtype) then
    begin
      { The union names the control interface and its subordinates. }
      if Descriptor[3] = ControlInterface then
        for Index := 4 to Size - 1 do
          AddNumber(Interfaces, Descriptor[Index]);
      Exit;
    end
    else if InControl and (ControlClass <> ClassCommunications) and (Descriptor[1] = DescriptorClassInterface) and
            (Size >= 3) and (Descriptor[2] = HeaderSubtype) then
    begin
      { UVC: bInCollection at 11, the list at 12; UAC 1: at 7 and 8. }
      if ControlClass = ClassVideo then
        ListAt := 12
      else
        ListAt := 8;
      if Size < ListAt then
        Exit;
      Listed := Descriptor[ListAt - 1];
      for Index := 0 to Listed - 1 do
        if ListAt + Index < Size then
          AddNumber(Interfaces, Descriptor[ListAt + Index]);
      Exit;
    end;
    Position := Position + Size;
  end;
end;

function FindUsbSettingEndpoints(Data: PByte; Length: LongWord; InterfaceNumber, Setting: Byte;
  out Endpoints: TUsbSettingEndpoints): Boolean;
var
  Position: LongWord;
  Size: Byte;
  Descriptor: PByte;
  InSetting: Boolean;
  Endpoint: ^TUsbSettingEndpoint;
begin
  Endpoints.Count := 0;
  Result := False;
  if Data = nil then
    Exit;
  Position := 0;
  InSetting := False;
  while DescriptorIsWhole(Data, Length, Position) do
  begin
    Descriptor := Data + Position;
    Size := Descriptor[0];
    if (Descriptor[1] = DescriptorInterface) and (Size >= 9) then
    begin
      InSetting := (Descriptor[2] = InterfaceNumber) and (Descriptor[3] = Setting);
      if InSetting then
        Result := True;
    end
    else if InSetting and (Descriptor[1] = DescriptorEndpoint) and (Size >= 7) and
            (Endpoints.Count < UsbMaximumSettingEndpoints) then
    begin
      Endpoint := @Endpoints.Endpoints[Endpoints.Count];
      Endpoint^.Address := Descriptor[2];
      Endpoint^.Attributes := Descriptor[3];
      Endpoint^.RawMaximumPacket := Descriptor[4] or (Word(Descriptor[5]) shl 8);
      Endpoint^.Interval := Descriptor[6];
      Inc(Endpoints.Count);
    end;
    Position := Position + Size;
  end;
end;

function CountUsbSettings(Data: PByte; Length: LongWord; InterfaceNumber: Byte): Integer;
var
  Position: LongWord;
  Descriptor: PByte;
begin
  Result := 0;
  if Data = nil then
    Exit;
  Position := 0;
  while DescriptorIsWhole(Data, Length, Position) do
  begin
    Descriptor := Data + Position;
    if (Descriptor[1] = DescriptorInterface) and (Descriptor[0] >= 9) and (Descriptor[2] = InterfaceNumber) then
      Inc(Result);
    Position := Position + Descriptor[0];
  end;
end;

end.
