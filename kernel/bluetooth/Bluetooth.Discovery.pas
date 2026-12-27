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
  Looking for devices: a BR/EDR inquiry (10.24 s, results with RSSI and
  extended inquiry data) and an LE active scan at the same time, then
  Remote Name Request for each BR/EDR device whose name did not come
  with it. Every device found or renamed is told to the service
  (Bluetooth.UserEvents).

  Under the stack's lock.
}
unit Bluetooth.Discovery;

{$mode objfpc}
{$pointermath on}

interface

uses
  Bluetooth.Definitions;

function IsScanning: Boolean;
procedure StartScan;
procedure StopScan;
procedure HandleInquiryResult(Code: Byte; Parameters: PByte; Length: LongWord);
procedure HandleInquiryComplete;
procedure HandleAdvertisingReports(Parameters: PByte; Length: LongWord);
procedure HandleRemoteName(Parameters: PByte; Length: LongWord);
{ The LE scan's end, and asking names one at a time. }
procedure CheckScan;
{ The LE scan is stopped while an LE connection is being made. }
procedure PauseLeScan;

implementation

uses
  Runtime.Memory,
  Abi.SystemCalls,
  Kernel.Clock,
  Bluetooth.Packets,
  Bluetooth.Controller,
  Bluetooth.Devices,
  Bluetooth.AdvertisingData,
  Bluetooth.ConnectRules,
  Bluetooth.UserEvents;

const
  ScanMilliseconds = 12000;
  NameTimeoutMilliseconds = 6000;

var
  Scanning: Boolean;
  InquiryRunning: Boolean;
  LeScanning: Boolean;
  ScanStarted: QWord;
  { The device whose name is being asked (nil: none). }
  NameAsked: PKnownDevice;
  NameAskedTime: QWord;

function IsScanning: Boolean;
begin
  Result := Scanning;
end;

procedure PostFound(Device: PKnownDevice);
begin
  Device^.Flags := Device^.Flags or BluetoothDeviceFound;
  Device^.LastSeen := UptimeMilliseconds;
  PostBluetoothEvent(BluetoothEventDeviceFound, Device^.Address, Device^.AddressType, 0, Device^.Flags,
    LongWord(Device^.Rssi), @Device^.Name[0]);
end;

procedure SetLeScan(Enabled: Boolean);
var
  Parameters: array[0..6] of Byte;
begin
  if Enabled then
  begin
    { Active, 60 ms every 60 ms (interval and window 0060h), our public
      address, everyone. }
    Parameters[0] := 1;
    WriteWordAt(@Parameters[1], $0060);
    WriteWordAt(@Parameters[3], $0060);
    Parameters[5] := 0;
    Parameters[6] := 0;
    QueueCommand(OpLeSetScanParameters, @Parameters[0], 7);
  end;
  Parameters[0] := Ord(Enabled);
  Parameters[1] := 0;
  QueueCommand(OpLeSetScanEnable, @Parameters[0], 2);
  LeScanning := Enabled;
end;

procedure StartScan;
var
  Parameters: array[0..4] of Byte;
begin
  if Scanning then
    Exit;
  ClearFoundDevices;
  Scanning := True;
  ScanStarted := UptimeMilliseconds;
  { The general inquiry access code, 8 x 1.28 s, any number. }
  Parameters[0] := $33;
  Parameters[1] := $8B;
  Parameters[2] := $9E;
  Parameters[3] := 8;
  Parameters[4] := 0;
  QueueCommand(OpInquiry, @Parameters[0], 5);
  InquiryRunning := True;
  SetLeScan(True);
  PostBluetoothStateEvent;
end;

procedure FinishScan;
var
  Nowhere: TBluetoothAddress;
begin
  if not Scanning then
    Exit;
  Scanning := False;
  ZeroMemory(@Nowhere, SizeOf(Nowhere));
  PostBluetoothEvent(BluetoothEventScanFinished, Nowhere, 0, 0, 0, 0, nil);
  PostBluetoothStateEvent;
end;

procedure StopScan;
begin
  { hci_stop_discovery_sync: the inquiry, the LE scan, and a name
    request that is paging (the controller pages one device at a time,
    so a Create Connection behind it waits or times out). }
  if InquiryRunning then
    QueueCommand(OpInquiryCancel, nil, 0);
  InquiryRunning := False;
  if NameAsked <> nil then
  begin
    QueueCommand(OpRemoteNameRequestCancel, @NameAsked^.Address[0], 6);
    NameAsked^.NameAsked := False;
    NameAsked := nil;
  end;
  if LeScanning then
    SetLeScan(False);
  FinishScan;
end;

procedure PauseLeScan;
begin
  if LeScanning then
    SetLeScan(False);
end;

procedure TakeInquiryDevice(Address: PByte; PageScanRepetition: Byte; ClassOfDevice: LongWord; ClockOffset: Word;
  Rssi: LongInt; Eir: PByte; EirLength: LongWord);
var
  Device: PKnownDevice;
  Info: TAdvertisedInfo;
  Target: TBluetoothAddress;
  Index: Integer;
begin
  Move(Address^, Target[0], 6);
  Device := FindOrAddKnownDevice(Target, BluetoothAddressBrEdr);
  if Device = nil then
    Exit;
  Device^.ClassOfDevice := ClassOfDevice;
  Device^.PageScanRepetition := PageScanRepetition;
  Device^.ClockOffset := ClockOffset;
  Device^.InquiryAt := UptimeMilliseconds;
  Device^.Rssi := Rssi;
  ClassifyByClassOfDevice(Device);
  if EirLength > 0 then
  begin
    ParseAdvertisingData(Eir, EirLength, Info);
    if Info.HasName then
    begin
      for Index := 0 to BluetoothNameLength - 1 do
        Device^.Name[Index] := Info.Name[Index];
      Device^.NameAsked := Info.CompleteName;
    end;
    if Info.OffersHid then
      Device^.Flags := Device^.Flags or BluetoothDeviceIsHid;
    if Info.OffersAudio then
      Device^.Flags := Device^.Flags or BluetoothDeviceIsAudio;
  end;
  PostFound(Device);
end;

procedure HandleInquiryResult(Code: Byte; Parameters: PByte; Length: LongWord);
var
  Count, Index: LongWord;
  Entry: PByte;
begin
  if Length < 1 then
    Exit;
  Count := Parameters[0];
  Entry := Parameters + 1;
  for Index := 1 to Count do
    case Code of
      EventInquiryResult:
        begin
          { Address, repetition, two reserved, class, clock offset. }
          if Entry + 14 > Parameters + Length then
            Exit;
          TakeInquiryDevice(Entry, Entry[6], Entry[9] or (LongWord(Entry[10]) shl 8) or (LongWord(Entry[11]) shl 16),
            ReadWordAt(Entry + 12), 0, nil, 0);
          Inc(Entry, 14);
        end;
      EventInquiryResultWithRssi:
        begin
          if Entry + 14 > Parameters + Length then
            Exit;
          TakeInquiryDevice(Entry, Entry[6], Entry[8] or (LongWord(Entry[9]) shl 8) or (LongWord(Entry[10]) shl 16),
            ReadWordAt(Entry + 11), ShortInt(Entry[13]), nil, 0);
          Inc(Entry, 14);
        end;
      EventExtendedInquiryResult:
        begin
          if Length < 1 + 14 then
            Exit;
          TakeInquiryDevice(Entry, Entry[6], Entry[8] or (LongWord(Entry[9]) shl 8) or (LongWord(Entry[10]) shl 16),
            ReadWordAt(Entry + 11), ShortInt(Entry[13]), Entry + 14, Length - 15);
          Exit;
        end;
    end;
end;

procedure HandleInquiryComplete;
begin
  InquiryRunning := False;
end;

procedure HandleAdvertisingReports(Parameters: PByte; Length: LongWord);
var
  Count, Index, DataLength: LongWord;
  Entry, Limit: PByte;
  Target: TBluetoothAddress;
  Device: PKnownDevice;
  Info: TAdvertisedInfo;
  NameIndex: Integer;
  AddressType: Byte;
begin
  if Length < 1 then
    Exit;
  Count := Parameters[0];
  Entry := Parameters + 1;
  Limit := Parameters + Length;
  for Index := 1 to Count do
  begin
    if Entry + 10 > Limit then
      Exit;
    DataLength := Entry[8];
    if Entry + 10 + DataLength > Limit then
      Exit;
    AddressType := AbiLeAddressType(Entry[1]);
    Move(Entry[2], Target[0], 6);
    Device := ResolveLeDevice(Target, AddressType);
    if Device = nil then
      Device := FindOrAddKnownDevice(Target, AddressType);
    if Device <> nil then
    begin
      ParseAdvertisingData(Entry + 9, DataLength, Info);
      if Info.HasName and (not Device^.NameAsked or Info.CompleteName) then
      begin
        for NameIndex := 0 to BluetoothNameLength - 1 do
          Device^.Name[NameIndex] := Info.Name[NameIndex];
        Device^.NameAsked := Info.CompleteName;
      end;
      if Info.HasAppearance then
        Device^.Appearance := Info.Appearance;
      if Info.OffersHid or (Info.HasAppearance and ((Info.Appearance shr 6) = $0F)) then
        Device^.Flags := Device^.Flags or BluetoothDeviceIsHid;
      Device^.Rssi := ShortInt(Entry[9 + DataLength]);
      { Only connectable advertising (types 0 and 1) and scan answers
        are worth listing; a device advertising without a name is listed
        once one comes. }
      if (Entry[0] in [0, 1, 4]) and (Device^.Name[0] <> #0) then
        PostFound(Device);
    end;
    Inc(Entry, 10 + DataLength);
  end;
end;

procedure HandleRemoteName(Parameters: PByte; Length: LongWord);
var
  Target: TBluetoothAddress;
  Device: PKnownDevice;
begin
  if Length < 7 then
    Exit;
  Move(Parameters[1], Target[0], 6);
  Device := FindKnownDevice(Target, BluetoothAddressBrEdr);
  if NameAsked = Device then
    NameAsked := nil;
  if Device = nil then
    Exit;
  Device^.NameAsked := True;
  if Parameters[0] <> 0 then
    Exit;
  SetDeviceName(Device, Parameters + 7, Length - 7);
  if (Device^.Flags and BluetoothDeviceFound) <> 0 then
    PostFound(Device)
  else
    PostBluetoothEvent(BluetoothEventProfiles, Device^.Address, Device^.AddressType, 0, Device^.Flags, 0,
      @Device^.Name[0]);
end;

procedure AskNextName;
var
  Index: Integer;
  Device: PKnownDevice;
  Parameters: array[0..9] of Byte;
begin
  if NameAsked <> nil then
  begin
    if UptimeMilliseconds - NameAskedTime < NameTimeoutMilliseconds then
      Exit;
    NameAsked := nil;
  end;
  for Index := 0 to MaximumKnownDevices - 1 do
  begin
    Device := @KnownDevices[Index];
    if Device^.InUse and (Device^.AddressType = BluetoothAddressBrEdr) and not Device^.NameAsked and
       ((Device^.Flags and BluetoothDeviceFound) <> 0) then
    begin
      Device^.NameAsked := True;
      Move(Device^.Address[0], Parameters[0], 6);
      Parameters[6] := Device^.PageScanRepetition;
      Parameters[7] := 0;
      WriteWordAt(@Parameters[8], Device^.ClockOffset or ClockOffsetValid);
      QueueCommand(OpRemoteNameRequest, @Parameters[0], 10);
      NameAsked := Device;
      NameAskedTime := UptimeMilliseconds;
      Exit;
    end;
  end;
end;

procedure CheckScan;
begin
  if not Scanning then
    Exit;
  if LeScanning and (UptimeMilliseconds - ScanStarted > ScanMilliseconds) then
    SetLeScan(False);
  { Names are asked once the inquiry is over (paging during an inquiry
    slows both). }
  if not InquiryRunning then
    AskNextName;
  if not InquiryRunning and not LeScanning and (NameAsked = nil) then
    FinishScan;
end;

end.
