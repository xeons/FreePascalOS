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
  A USB printer's interfaces as its configuration descriptor gives them
  (USB printer class 1.1; IPP over USB 1.0): every alternate setting of
  class 07h/01h with its protocol (1 unidirectional, 2 bidirectional,
  3 IEEE 1284.4, 4 IPP over USB) and its bulk endpoints; and the IEEE
  1284 device ID (GET_DEVICE_ID: two bytes of length, big-endian, then
  "KEY:value;" pairs: MFG, MDL, CMD, SN...).
}
unit UsbPrinter.Interfaces;

{$mode objfpc}{$H+}

interface

uses
  SysUtils;

const
  PrinterProtocolUnidirectional = 1;
  PrinterProtocolBidirectional = 2;
  PrinterProtocol1284Dot4 = 3;
  PrinterProtocolIppUsb = 4;
  PrinterRequestGetDeviceId = 0;
  PrinterRequestGetPortStatus = 1;

type
  TPrinterSetting = record
    InterfaceNumber, Setting, Protocol: Byte;
    BulkIn, BulkOut: Byte;
  end;
  TPrinterSettings = array of TPrinterSetting;

{ The printer settings of the interfaces in Granted. }
function FindPrinterSettings(const Configuration: TBytes; const Granted: array of Byte): TPrinterSettings;
{ The setting to drive: the first IPP over USB one, else the first
  bidirectional, else unidirectional one; False if none. }
function ChoosePrinterSetting(const Settings: TPrinterSettings; out Chosen: TPrinterSetting): Boolean;
{ The device ID's text from GET_DEVICE_ID's answer. }
function DeviceIdText(const Answer: TBytes; Moved: LongInt): string;
{ The value of Key (or of its long form: MFG/MANUFACTURER, MDL/MODEL,
  CMD/COMMAND SET) in a device ID, '' if absent. }
function DeviceIdField(const DeviceId, Key: string): string;

implementation

function FindPrinterSettings(const Configuration: TBytes; const Granted: array of Byte): TPrinterSettings;
var
  Offset, Index: LongInt;
  Current: TPrinterSetting;
  InPrinter, IsGranted: Boolean;
  Address: Byte;

  procedure Keep;
  begin
    if InPrinter and ((Current.BulkOut <> 0) or (Current.BulkIn <> 0)) then
      Insert(Current, Result, Length(Result));
  end;

begin
  Result := nil;
  InPrinter := False;
  Current := Default(TPrinterSetting);
  Offset := 0;
  while (Offset + 2 <= Length(Configuration)) and (Configuration[Offset] >= 2) and
        (Offset + Configuration[Offset] <= Length(Configuration)) do
  begin
    if (Configuration[Offset + 1] = 4) and (Configuration[Offset] >= 9) then
    begin
      Keep;
      IsGranted := False;
      for Index := 0 to High(Granted) do
        if Granted[Index] = Configuration[Offset + 2] then
          IsGranted := True;
      InPrinter := IsGranted and (Configuration[Offset + 5] = $07) and (Configuration[Offset + 6] = $01);
      Current := Default(TPrinterSetting);
      Current.InterfaceNumber := Configuration[Offset + 2];
      Current.Setting := Configuration[Offset + 3];
      Current.Protocol := Configuration[Offset + 7];
    end
    else if InPrinter and (Configuration[Offset + 1] = 5) and (Configuration[Offset] >= 7) and
            ((Configuration[Offset + 3] and 3) = 2) then
    begin
      Address := Configuration[Offset + 2];
      if (Address and $80) <> 0 then
      begin
        if Current.BulkIn = 0 then
          Current.BulkIn := Address;
      end
      else if Current.BulkOut = 0 then
        Current.BulkOut := Address;
    end;
    Inc(Offset, Configuration[Offset]);
  end;
  Keep;
end;

function ChoosePrinterSetting(const Settings: TPrinterSettings; out Chosen: TPrinterSetting): Boolean;
const
  Preference: array[0..2] of Byte = (PrinterProtocolIppUsb, PrinterProtocolBidirectional,
    PrinterProtocolUnidirectional);
var
  Rank, Index: LongInt;
begin
  Chosen := Default(TPrinterSetting);
  for Rank := 0 to High(Preference) do
    for Index := 0 to High(Settings) do
      if (Settings[Index].Protocol = Preference[Rank]) and (Settings[Index].BulkOut <> 0) and
         ((Settings[Index].BulkIn <> 0) or (Preference[Rank] = PrinterProtocolUnidirectional)) then
      begin
        Chosen := Settings[Index];
        Exit(True);
      end;
  Result := False;
end;

function DeviceIdText(const Answer: TBytes; Moved: LongInt): string;
var
  Count: LongInt;
begin
  Result := '';
  if Moved < 2 then
    Exit;
  Count := (Answer[0] shl 8) or Answer[1];
  { Some printers count the two length bytes, some do not, a few give
    it little-endian: never past what came. }
  if (Count > Moved) or (Count < 2) then
    Count := Moved;
  SetLength(Result, Count - 2);
  if Count > 2 then
    Move(Answer[2], Result[1], Count - 2);
  Result := Trim(Result);
end;

function DeviceIdField(const DeviceId, Key: string): string;
var
  Pairs: TStringArray;
  Index, Colon: LongInt;
  Name, LongName: string;
begin
  if Key = 'MFG' then
    LongName := 'MANUFACTURER'
  else if Key = 'MDL' then
    LongName := 'MODEL'
  else if Key = 'CMD' then
    LongName := 'COMMAND SET'
  else
    LongName := Key;
  Pairs := DeviceId.Split([';']);
  for Index := 0 to High(Pairs) do
  begin
    Colon := Pos(':', Pairs[Index]);
    if Colon = 0 then
      Continue;
    Name := UpperCase(Trim(Copy(Pairs[Index], 1, Colon - 1)));
    if (Name = Key) or (Name = LongName) then
      Exit(Trim(Copy(Pairs[Index], Colon + 1, MaxInt)));
  end;
  Result := '';
end;

end.
