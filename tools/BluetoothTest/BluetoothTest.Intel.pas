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

{ The Intel controllers' version answers, firmware names and Secure
  Send fragmenting. }
unit BluetoothTest.Intel;

{$mode objfpc}
{$H+}

interface

procedure TestIntelVersions;
procedure TestIntelSecureSend(const FirmwareDirectory: string);

implementation

uses
  SysUtils,
  Classes,
  TestChecks,
  IntelBluetooth.Version,
  IntelBluetooth.SecureSend;

procedure AddItem(var Reply: TByteArray; ItemType: Byte; Value: LongWord; Count: Integer);
var
  Start, Index: Integer;
begin
  Start := Length(Reply);
  SetLength(Reply, Start + 2 + Count);
  Reply[Start] := ItemType;
  Reply[Start + 1] := Count;
  for Index := 0 to Count - 1 do
    Reply[Start + 2 + Index] := Byte(Value shr (8 * Index));
end;

function TlvReply(CnviTop, CnvrTop, CnviBt: LongWord; ImageType, Engine: Byte): TByteArray;
begin
  Result := nil;
  SetLength(Result, 1);
  Result[0] := 0;
  AddItem(Result, $10, CnviTop, 4);
  AddItem(Result, $11, CnvrTop, 4);
  AddItem(Result, $12, CnviBt, 4);
  AddItem(Result, $13, $00170000, 4);
  AddItem(Result, $16, 2, 2);
  AddItem(Result, $1C, ImageType, 1);
  AddItem(Result, $1D, $0A13, 2);
  AddItem(Result, $1E, 1, 1);
  AddItem(Result, $1F, 38, 4);
  AddItem(Result, $28, 1, 1);
  AddItem(Result, $2D, $0E0A01, 3);
  AddItem(Result, $2E, 0, 1);
  AddItem(Result, $2F, Engine, 1);
  AddItem(Result, $30, $33221100, 4);
  { The OTP address is six bytes; the item above was cut, so add it
    whole. }
  SetLength(Result, Length(Result) - 6);
  AddItem(Result, $30, $33221100, 6);
  { An item this parser does not know is skipped. }
  AddItem(Result, $60, $41424344, 4);
end;

procedure TestIntelVersions;
var
  Reply: TByteArray;
  Version: TIntelTlvVersion;
  Legacy: TIntelLegacyVersion;
  Name: TIntelFirmwareName;
begin
  { The Framework 16's AX210 (8087:0032) in its bootloader. }
  Reply := TlvReply($00000410, $00000410, $00170200, IntelImageBootloader, 1);
  Check(not IsLegacyIntelVersion(@Reply[0], Length(Reply)), 'a TLV answer is not the legacy record');
  Check(ParseIntelTlvVersion(@Reply[0], Length(Reply), Version), 'AX210 TLV answer parses');
  Check((IntelHardwareVariant(Version.CnviBt) = $17) and (Version.ImageType = IntelImageBootloader) and
    (Version.SecureBootEngine = 1) and (Version.MinimumBuildNumber = 1) and (Version.MinimumBuildWeek = 10) and
    (Version.MinimumBuildYear = 14) and Version.HasOtpAddress and (Version.DeviceRevision = 2),
    'AX210: variant 17h, bootloader, ECDSA, minimum build 1 week 10 2014, OTP address');
  IntelTlvFirmwareName(Version, 'sfi', Name);
  Check(StrPas(@Name[0]) = 'intel/ibt-0041-0041.sfi', 'AX210 firmware: ' + StrPas(@Name[0]));
  IntelTlvFirmwareName(Version, 'ddc', Name);
  Check(StrPas(@Name[0]) = 'intel/ibt-0041-0041.ddc', 'AX210 DDC: ' + StrPas(@Name[0]));

  { The MSI Raider GE76's 8087:0026: Linux loads ibt-0040-4150 on it. }
  Reply := TlvReply($00000400, $01000504, $00190200, IntelImageBootloader, 0);
  Check(ParseIntelTlvVersion(@Reply[0], Length(Reply), Version), 'GE76 TLV answer parses');
  IntelTlvFirmwareName(Version, 'sfi', Name);
  Check(StrPas(@Name[0]) = 'intel/ibt-0040-4150.sfi', 'GE76 firmware: ' + StrPas(@Name[0]));

  Reply := TlvReply($00000410, $00000410, $00170200, IntelImageOperational, 1);
  Check(ParseIntelTlvVersion(@Reply[0], Length(Reply), Version) and (Version.ImageType = IntelImageOperational),
    'an operational image is told apart');

  Reply := HexToBytes('00101004');
  Check(not ParseIntelTlvVersion(@Reply[0], Length(Reply), Version), 'an item running past the end is refused');
  { Linux's parser wants no item in particular, but each known item at
    least as long as its type. }
  Reply := HexToBytes('00' + '1c0101');
  Check(ParseIntelTlvVersion(@Reply[0], Length(Reply), Version), 'an answer without the CNV registers parses');
  Reply := HexToBytes('00' + '100110');
  Check(not ParseIntelTlvVersion(@Reply[0], Length(Reply), Version), 'a CNVi item of one byte is refused');

  { An AX201 (HrP) with the legacy record: ibt-19-0-4. }
  Reply := HexToBytes('00' + '37' + '13' + '00' + '06' + '04' + '01' + '0a' + '14' + '00');
  Check(IsLegacyIntelVersion(@Reply[0], Length(Reply)), 'the legacy record is recognised (platform 37h)');
  Check(ParseLegacyIntelVersion(@Reply[0], Length(Reply), Legacy) and (Legacy.HardwareVariant = $13) and
    (Legacy.FirmwareVariant = IntelLegacyFirmwareBootloader), 'legacy record parses');
  Check(IntelLegacyFirmwareName(Legacy, 0, 'sfi', Name) and (StrPas(@Name[0]) = 'intel/ibt-19-0-4.sfi'),
    'legacy firmware name: ' + StrPas(@Name[0]));
  Legacy.HardwareVariant := $0B;
  Check(IntelLegacyFirmwareName(Legacy, 5, 'sfi', Name) and (StrPas(@Name[0]) = 'intel/ibt-11-5.sfi'),
    'SfP: variant and the boot parameters'' device revision: ' + StrPas(@Name[0]));
  Legacy.HardwareVariant := $10;
  Check(not IntelLegacyFirmwareName(Legacy, 5, 'sfi', Name), 'no legacy name rule for variant 10h');
end;

{ Header bytes that walk as commands from Start to exactly Stop (Linux
  finds Write Boot Params walking the file as commands from its first
  byte, the headers too; real files are built so). }
procedure Chain(var Data: TByteArray; Start, Stop: Integer);
var
  Position: Integer;
begin
  Position := Start;
  while Stop - Position > 258 do
  begin
    Data[Position + 2] := 200;
    Inc(Position, 203);
  end;
  Data[Position + 2] := Stop - Position - 3;
end;

{ A made-up .sfi: the RSA header (CSS version 00010000h), with
  WithEcdsa the ECDSA header (06h, version 00020000h), then a payload
  of commands: Write Boot Params and a 3-byte command (16 bytes), then
  a 5-byte command (8 bytes). }
function MadeUpFirmware(WithEcdsa: Boolean): TByteArray;
var
  Header: Integer;
  Payload: TByteArray;
begin
  Header := 644;
  if WithEcdsa then
    Header := 644 + 320;
  Payload := HexToBytes('0efc07' + '00081000' + '181d1a' + '02fc03' + 'aabbcc' + '8bfc05' + '0102030405');
  Result := nil;
  SetLength(Result, Header + Length(Payload));
  FillChar(Result[0], Header, $5A);
  Result[2] := 5;
  Result[8] := $00;
  Result[9] := $00;
  Result[10] := $01;
  Result[11] := $00;
  Chain(Result, 12, 644);
  if WithEcdsa then
  begin
    Result[644] := $06;
    Result[646] := 5;
    Result[652] := $00;
    Result[653] := $00;
    Result[654] := $02;
    Result[655] := $00;
    Chain(Result, 657, 964);
  end;
  Move(Payload[0], Result[Header], Length(Payload));
end;

function DescribeFragments(const Plan: TIntelFirmwarePlan; const Data: TByteArray; out Failed: Boolean): string;
var
  Cursor: TIntelSendCursor;
  Fragment: TIntelFragment;
begin
  Result := '';
  StartIntelSend(Cursor);
  while NextIntelFragment(Plan, @Data[0], Length(Data), Cursor, Fragment, Failed) do
    Result := Result + Format('%d@%d+%d ', [Fragment.FragmentType, Fragment.Offset, Fragment.Length]);
  Result := Trim(Result);
end;

procedure CheckRealFile(const Path: string; Variant: Byte);
var
  Stream: TFileStream;
  Data: TByteArray;
  Plan: TIntelFirmwarePlan;
  Reason: PChar;
  Cursor: TIntelSendCursor;
  Fragment: TIntelFragment;
  Failed: Boolean;
  Sent: Int64;
  Fragments: Integer;
  Aligned: Boolean;
  Engine: Byte;
begin
  if not FileExists(Path) then
  begin
    WriteLn('skipped (not downloaded): ', Path);
    Exit;
  end;
  Stream := TFileStream.Create(Path, fmOpenRead);
  try
    SetLength(Data, Stream.Size);
    Stream.ReadBuffer(Data[0], Stream.Size);
  finally
    Stream.Free;
  end;
  for Engine := 0 to 1 do
  begin
    Check(PlanIntelFirmware(@Data[0], Length(Data), Variant, Engine, Plan, Reason),
      ExtractFileName(Path) + ': its headers check out');
    Check(Plan.HasBootParameters and (Plan.BootAddress <> 0),
      Format('%s: Write Boot Params found (boot address %xh, build %d-%d.%d)', [ExtractFileName(Path),
      Plan.BootAddress, Plan.BuildNumber, Plan.BuildWeek, Plan.BuildYear]));
    StartIntelSend(Cursor);
    Sent := 0;
    Fragments := 0;
    Aligned := True;
    while NextIntelFragment(Plan, @Data[0], Length(Data), Cursor, Fragment, Failed) do
    begin
      if Fragment.FragmentType = IntelFragmentData then
      begin
        Inc(Sent, Fragment.Length);
        if (Fragment.Length mod 4) <> 0 then
          Aligned := False;
      end;
      Inc(Fragments);
    end;
    Check(not Failed and Aligned and (Sent = Length(Data) - Plan.PayloadOffset),
      Format('%s: engine %d, %d fragments, every payload byte sent in runs of whole commands four-aligned',
      [ExtractFileName(Path), Engine, Fragments]));
  end;
end;

procedure TestIntelSecureSend(const FirmwareDirectory: string);
var
  Data: TByteArray;
  Plan: TIntelFirmwarePlan;
  Reason: PChar;
  Failed: Boolean;
begin
  Data := MadeUpFirmware(True);
  Check(PlanIntelFirmware(@Data[0], Length(Data), $17, 1, Plan, Reason) and (Plan.Engine = IntelSecureBootEcdsa),
    'ECDSA file, ECDSA engine: planned');
  Check(Plan.HasBootParameters and (Plan.BootAddress = $100800) and (Plan.BuildNumber = 24) and
    (Plan.BuildWeek = 29) and (Plan.BuildYear = 26), 'Write Boot Params: address 100800h, build 24-29.26');
  Check(DescribeFragments(Plan, Data, Failed) = '0@644+128 3@772+96 2@868+96 1@964+16 1@980+8',
    'ECDSA fragments: ' + DescribeFragments(Plan, Data, Failed));
  Check(IntelFirmwareAlreadyRunning(Plan, 24, 29, 26) and not IntelFirmwareAlreadyRunning(Plan, 24, 29, 25),
    'the running build is compared with the file''s');

  Check(PlanIntelFirmware(@Data[0], Length(Data), $17, 0, Plan, Reason) and (Plan.Engine = IntelSecureBootRsa),
    'ECDSA file, RSA engine: planned');
  Check(DescribeFragments(Plan, Data, Failed) = '0@0+128 3@128+256 2@388+256 1@964+16 1@980+8',
    'RSA fragments skip the ECDSA header: ' + DescribeFragments(Plan, Data, Failed));

  Data := MadeUpFirmware(False);
  Check(not PlanIntelFirmware(@Data[0], Length(Data), $17, 1, Plan, Reason), 'variant 17h needs the ECDSA header');
  Check(PlanIntelFirmware(@Data[0], Length(Data), $13, 0, Plan, Reason) and
    (DescribeFragments(Plan, Data, Failed) = '0@0+128 3@128+256 2@388+256 1@644+16 1@660+8'),
    'RSA-only file for an older variant');
  Check(not PlanIntelFirmware(@Data[0], Length(Data), $13, 1, Plan, Reason), 'an ECDSA engine on an RSA-only variant is refused');

  Data[8] := $FF;
  Check(not PlanIntelFirmware(@Data[0], Length(Data), $13, 0, Plan, Reason), 'a wrong CSS version is refused');
  Data := MadeUpFirmware(False);
  SetLength(Data, Length(Data) - 2);
  Check(PlanIntelFirmware(@Data[0], Length(Data), $13, 0, Plan, Reason), 'a cut file still plans');
  DescribeFragments(Plan, Data, Failed);
  Check(Failed, 'but its last command, running past the end, fails the download');

  if FirmwareDirectory <> '' then
  begin
    CheckRealFile(IncludeTrailingPathDelimiter(FirmwareDirectory) + 'intel/ibt-0041-0041.sfi', $17);
    CheckRealFile(IncludeTrailingPathDelimiter(FirmwareDirectory) + 'intel/ibt-0040-0041.sfi', $19);
  end;
end;

end.
