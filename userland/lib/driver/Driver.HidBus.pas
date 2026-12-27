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
  A HID device's collection as its driver reaches it (DriverBusHidCollection,
  U4): the report descriptor, GET_REPORT and SET_REPORT of the
  collection's reports, and its input reports (posted reads, taken in
  ServeBus). The host gives a driver a TGrantHidBus (Driver.GrantHidBus);
  a test a TModelHidBus (a descriptor, feature reports kept as written,
  inputs the test queues). Nothing here calls the kernel.
}
unit Driver.HidBus;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  Driver.Bus;

type
  THidCollectionBus = class(TDeviceBus)
  public
    function Describe(out Description: TAbiGrantDescription): LongInt; override;
    function ReadRegister(Index: LongWord; Offset: QWord; Width: LongWord; out Value: QWord): LongInt; override;
    function WriteRegister(Index: LongWord; Offset: QWord; Width: LongWord; Value: QWord): LongInt; override;
    function ConnectInterrupt(Index: LongWord; out Interrupt: TDeviceInterrupt): LongInt; override;
    function DescribeHid(out Description: TAbiGrantHidDescription): LongInt; virtual; abstract;
    function ReadDescriptor(out Data: TBytes): LongInt; virtual; abstract;
    { The report (its id first when numbered). }
    function GetReport(Kind, Id: Byte; Capacity: LongWord; out Data: TBytes): LongInt; virtual; abstract;
    function SetReport(Kind, Id: Byte; const Data: TBytes): LongInt; virtual; abstract;
    { Keeps Count input reads posted. }
    function PostInputReads(Count: LongInt): LongInt; virtual; abstract;
    { The next input report that came, False if none. }
    function TakeInput(out Report: TBytes; out ReportTime: QWord): Boolean; virtual; abstract;
  end;

  TModelHidBus = class(THidCollectionBus)
  private
    FInputs: array of TBytes;
  public
    Description: TAbiGrantHidDescription;
    Descriptor: TBytes;
    Features: array[0..255] of TBytes;
    FeatureWrites: LongInt;
    Posted: LongInt;
    constructor Create(const ADescriptor: array of Byte; NumberedReports: Boolean);
    procedure QueueInput(const Report: array of Byte);
    function DescribeHid(out Value: TAbiGrantHidDescription): LongInt; override;
    function ReadDescriptor(out Data: TBytes): LongInt; override;
    function GetReport(Kind, Id: Byte; Capacity: LongWord; out Data: TBytes): LongInt; override;
    function SetReport(Kind, Id: Byte; const Data: TBytes): LongInt; override;
    function PostInputReads(Count: LongInt): LongInt; override;
    function TakeInput(out Report: TBytes; out ReportTime: QWord): Boolean; override;
  end;

implementation

function THidCollectionBus.Describe(out Description: TAbiGrantDescription): LongInt;
begin
  Description := Default(TAbiGrantDescription);
  Description.Size := SizeOf(Description);
  Result := ErrorNone;
end;

function THidCollectionBus.ReadRegister(Index: LongWord; Offset: QWord; Width: LongWord; out Value: QWord): LongInt;
begin
  Value := 0;
  Result := ErrorUnsupported;
end;

function THidCollectionBus.WriteRegister(Index: LongWord; Offset: QWord; Width: LongWord; Value: QWord): LongInt;
begin
  Result := ErrorUnsupported;
end;

function THidCollectionBus.ConnectInterrupt(Index: LongWord; out Interrupt: TDeviceInterrupt): LongInt;
begin
  Interrupt := nil;
  Result := ErrorUnsupported;
end;

constructor TModelHidBus.Create(const ADescriptor: array of Byte; NumberedReports: Boolean);
var
  Index: LongInt;
begin
  inherited Create;
  SetLength(Descriptor, Length(ADescriptor));
  for Index := 0 to High(ADescriptor) do
    Descriptor[Index] := ADescriptor[Index];
  Description := Default(TAbiGrantHidDescription);
  Description.Size := SizeOf(Description);
  Description.DescriptorLength := Length(ADescriptor);
  Description.NumberedReports := Ord(NumberedReports);
end;

procedure TModelHidBus.QueueInput(const Report: array of Byte);
var
  Index: LongInt;
begin
  SetLength(FInputs, Length(FInputs) + 1);
  SetLength(FInputs[High(FInputs)], Length(Report));
  for Index := 0 to High(Report) do
    FInputs[High(FInputs)][Index] := Report[Index];
end;

function TModelHidBus.DescribeHid(out Value: TAbiGrantHidDescription): LongInt;
begin
  Value := Description;
  Result := ErrorNone;
end;

function TModelHidBus.ReadDescriptor(out Data: TBytes): LongInt;
begin
  Data := Copy(Descriptor);
  Result := ErrorNone;
end;

function TModelHidBus.GetReport(Kind, Id: Byte; Capacity: LongWord; out Data: TBytes): LongInt;
begin
  Data := nil;
  if (Kind <> DriverHidReportFeature) or (Length(Features[Id]) = 0) then
    Exit(ErrorIo);
  Data := Copy(Features[Id]);
  Result := ErrorNone;
end;

function TModelHidBus.SetReport(Kind, Id: Byte; const Data: TBytes): LongInt;
begin
  if Kind <> DriverHidReportFeature then
    Exit(ErrorUnsupported);
  Features[Id] := Copy(Data);
  Inc(FeatureWrites);
  Result := ErrorNone;
end;

function TModelHidBus.PostInputReads(Count: LongInt): LongInt;
begin
  Posted := Count;
  Result := ErrorNone;
end;

function TModelHidBus.TakeInput(out Report: TBytes; out ReportTime: QWord): Boolean;
begin
  Report := nil;
  ReportTime := 0;
  Result := (Posted > 0) and (Length(FInputs) > 0);
  if not Result then
    Exit;
  Report := FInputs[0];
  Delete(FInputs, 0, 1);
end;

end.
