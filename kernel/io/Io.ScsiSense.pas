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
  The SCSI midlayer's decisions (Linux's drivers/scsi/scsi_error.c,
  scsi_lib.c's scsi_io_completion_action, scsi_common.c and
  constants.c), for every driver that speaks SCSI (USB mass storage,
  AHCI's ATAPI drives):

  - sense data in either format (fixed 70h/71h, descriptor 72h/73h)
    normalized to a key, an additional sense code and its qualifier
    (scsi_normalize_sense), deferred errors told apart;
  - what to do with a command that ended in CHECK CONDITION, as
    scsi_check_sense and then scsi_io_completion_action decide:
    succeeded after all (no sense, recovered error, a filemark),
    retry at once (an aborted command, a unit attention on a fixed
    disk, "becoming ready"), retry after a while (the other "not ready,
    in progress" codes), fail (medium errors, illegal requests, data
    protection, a removable medium changed or gone), or call the error
    handler (a drive that wants a START UNIT: 04h/02h);
  - the names: sense keys (scsi_sense_key_string), the common
    additional sense codes, and peripheral device types
    (scsi_device_type).

  Plain Pascal; the host test (make device-classes-test) builds it.
}
unit Io.ScsiSense;

{$mode objfpc}

interface

const
  SenseNoSense = $0;
  SenseRecoveredError = $1;
  SenseNotReady = $2;
  SenseMediumError = $3;
  SenseHardwareError = $4;
  SenseIllegalRequest = $5;
  SenseUnitAttention = $6;
  SenseDataProtect = $7;
  SenseBlankCheck = $8;
  SenseVendorSpecific = $9;
  SenseCopyAborted = $A;
  SenseAbortedCommand = $B;
  SenseVolumeOverflow = $D;
  SenseMiscompare = $E;
  SenseCompleted = $F;

  ScsiTypeDisk = $00;
  ScsiTypeTape = $01;
  ScsiTypeRom = $05;
  ScsiTypeNoDevice = $1F;

type
  TScsiSense = record
    Valid: Boolean;
    ResponseCode: Byte;
    Key: Byte;
    Code: Byte;
    Qualifier: Byte;
    Deferred: Boolean;
    { Fixed format's filemark, end-of-medium or incorrect length bits. }
    StreamBits: Boolean;
  end;

  TScsiAction = (ScsiActionSucceed, ScsiActionRetry, ScsiActionDelayedRetry, ScsiActionFail,
    ScsiActionErrorHandler);

{ scsi_normalize_sense: False if Data holds no usable sense. }
function DecodeScsiSense(Data: PByte; Length: LongWord; out Sense: TScsiSense): Boolean;
{ What becomes of a command that ended in CHECK CONDITION with Sense
  (Removable: a removable medium's device). }
function ScsiSenseAction(constref Sense: TScsiSense; Removable: Boolean): TScsiAction;
function ScsiSenseKeyName(Key: Byte): PChar;
{ The text of the additional sense code and qualifier, or nil if not
  one of the common ones. }
function ScsiAdditionalSenseText(Code, Qualifier: Byte): PChar;
function ScsiDeviceTypeName(DeviceType: Byte): PChar;
function ScsiActionName(Action: TScsiAction): PChar;

implementation

procedure Clear(out Sense: TScsiSense);
begin
  Sense.Valid := False;
  Sense.ResponseCode := 0;
  Sense.Key := 0;
  Sense.Code := 0;
  Sense.Qualifier := 0;
  Sense.Deferred := False;
  Sense.StreamBits := False;
end;

function DecodeScsiSense(Data: PByte; Length: LongWord; out Sense: TScsiSense): Boolean;
begin
  Clear(Sense);
  Result := False;
  if (Data = nil) or (Length = 0) then
    Exit;
  Sense.ResponseCode := Data[0] and $7F;
  if (Sense.ResponseCode and $70) <> $70 then
    Exit;
  if Sense.ResponseCode >= $72 then
  begin
    { Descriptor format. }
    if Length > 1 then
      Sense.Key := Data[1] and $0F;
    if Length > 2 then
      Sense.Code := Data[2];
    if Length > 3 then
      Sense.Qualifier := Data[3];
  end
  else
  begin
    if Length > 2 then
    begin
      Sense.Key := Data[2] and $0F;
      Sense.StreamBits := (Data[2] and $E0) <> 0;
    end;
    { The additional length decides how much of the rest is there. }
    if (Length > 7) and (Data[7] + 8 < Length) then
      Length := Data[7] + 8;
    if Length > 12 then
      Sense.Code := Data[12];
    if Length > 13 then
      Sense.Qualifier := Data[13];
  end;
  Sense.Deferred := (Sense.ResponseCode = $71) or (Sense.ResponseCode = $73);
  Sense.Valid := True;
  Result := True;
end;

function ScsiSenseAction(constref Sense: TScsiSense; Removable: Boolean): TScsiAction;
begin
  if not Sense.Valid then
    Exit(ScsiActionFail);
  if Sense.Deferred then
    Exit(ScsiActionRetry);
  if Sense.StreamBits and (Sense.ResponseCode = $70) then
    Exit(ScsiActionSucceed);
  case Sense.Key of
    SenseNoSense, SenseRecoveredError:
      Result := ScsiActionSucceed;
    SenseAbortedCommand:
      { 10h: a protection information error, not worth another try. }
      if Sense.Code = $10 then
        Result := ScsiActionFail
      else
        Result := ScsiActionRetry;
    SenseNotReady:
      if (Sense.Code = $04) and ((Sense.Qualifier = $01) or (Sense.Qualifier = $0A)) then
        Result := ScsiActionRetry
      else if (Sense.Code = $04) and (Sense.Qualifier = $02) then
        { Needs a START UNIT: the error handler's scsi_eh_try_stu. }
        Result := ScsiActionErrorHandler
      else if (Sense.Code = $04) and (Sense.Qualifier in [$04..$09, $14, $1A, $1B, $1D, $24, $25]) then
        Result := ScsiActionDelayedRetry
      else
        Result := ScsiActionFail;
    SenseUnitAttention:
      { A removable medium changed: what was read of it is gone. }
      if Removable then
        Result := ScsiActionFail
      else
        Result := ScsiActionRetry;
    SenseMediumError, SenseHardwareError, SenseIllegalRequest, SenseDataProtect, SenseBlankCheck,
    SenseCopyAborted, SenseVolumeOverflow, SenseMiscompare:
      Result := ScsiActionFail;
  else
    Result := ScsiActionFail;
  end;
end;

function ScsiSenseKeyName(Key: Byte): PChar;
begin
  case Key of
    SenseNoSense: Result := 'No Sense';
    SenseRecoveredError: Result := 'Recovered Error';
    SenseNotReady: Result := 'Not Ready';
    SenseMediumError: Result := 'Medium Error';
    SenseHardwareError: Result := 'Hardware Error';
    SenseIllegalRequest: Result := 'Illegal Request';
    SenseUnitAttention: Result := 'Unit Attention';
    SenseDataProtect: Result := 'Data Protect';
    SenseBlankCheck: Result := 'Blank Check';
    SenseVendorSpecific: Result := 'Vendor Specific';
    SenseCopyAborted: Result := 'Copy Aborted';
    SenseAbortedCommand: Result := 'Aborted Command';
    $C: Result := 'Equal';
    SenseVolumeOverflow: Result := 'Volume Overflow';
    SenseMiscompare: Result := 'Miscompare';
    SenseCompleted: Result := 'Completed';
  else
    Result := 'Unknown';
  end;
end;

function ScsiAdditionalSenseText(Code, Qualifier: Byte): PChar;
var
  Both: Word;
begin
  Both := (Word(Code) shl 8) or Qualifier;
  case Both of
    $0000: Result := 'No additional sense information';
    $0401: Result := 'Logical unit is in process of becoming ready';
    $0402: Result := 'Logical unit not ready, initializing command required';
    $0403: Result := 'Logical unit not ready, manual intervention required';
    $0404: Result := 'Logical unit not ready, format in progress';
    $0407: Result := 'Logical unit not ready, operation in progress';
    $1100: Result := 'Unrecovered read error';
    $1401: Result := 'Record not found';
    $2000: Result := 'Invalid command operation code';
    $2100: Result := 'Logical block address out of range';
    $2400: Result := 'Invalid field in cdb';
    $2500: Result := 'Logical unit not supported';
    $2600: Result := 'Invalid field in parameter list';
    $2700: Result := 'Write protected';
    $2800: Result := 'Not ready to ready change, medium may have changed';
    $2900: Result := 'Power on, reset, or bus device reset occurred';
    $2A01: Result := 'Mode parameters changed';
    $3000: Result := 'Incompatible medium installed';
    $3100: Result := 'Medium format corrupted';
    $3A00: Result := 'Medium not present';
    $3A01: Result := 'Medium not present - tray closed';
    $3A02: Result := 'Medium not present - tray open';
    $3F0E: Result := 'Reported luns data has changed';
    $4400: Result := 'Internal target failure';
    $5302: Result := 'Medium removal prevented';
    $6400: Result := 'Illegal mode for this track';
  else
    Result := nil;
  end;
end;

function ScsiDeviceTypeName(DeviceType: Byte): PChar;
begin
  case DeviceType of
    $00: Result := 'Direct-Access';
    $01: Result := 'Sequential-Access';
    $02: Result := 'Printer';
    $03: Result := 'Processor';
    $04: Result := 'WORM';
    $05: Result := 'CD-ROM';
    $06: Result := 'Scanner';
    $07: Result := 'Optical Device';
    $08: Result := 'Medium Changer';
    $09: Result := 'Communications';
    $0C: Result := 'RAID';
    $0D: Result := 'Enclosure';
    $0E: Result := 'Direct-Access-RBC';
    $0F: Result := 'Optical card';
    $10: Result := 'Bridge controller';
    $11: Result := 'Object storage';
    $12: Result := 'Automation/Drive';
    $13: Result := 'Security Manager';
    $14: Result := 'Direct-Access-ZBC';
    $1E: Result := 'Well-known LUN';
    $1F: Result := 'No Device';
  else
    Result := 'Unknown';
  end;
end;

function ScsiActionName(Action: TScsiAction): PChar;
begin
  case Action of
    ScsiActionSucceed: Result := 'succeeded';
    ScsiActionRetry: Result := 'retry';
    ScsiActionDelayedRetry: Result := 'retry later';
    ScsiActionFail: Result := 'fail';
    ScsiActionErrorHandler: Result := 'error handler';
  else
    Result := '?';
  end;
end;

end.
