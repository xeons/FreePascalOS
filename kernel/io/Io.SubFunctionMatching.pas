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
  Matching drivers to function sub-nodes and composite nodes
  (docs/architecture/device-nodes.md, "Function sub-nodes and composite
  nodes").

  A function sub-node is named by its parent's driver and the function,
  as Linux's auxiliary devices are ("modname.devname": hd-audio.codec,
  cros-ec.hwmon); a composite node by its kind (display-audio). A rule
  names that, and may name more for an HD Audio codec, as Linux's
  hda_device_id does: the codec's vendor and device (its 32-bit vendor
  id), its revision (0 or MatchAny: any), and its subsystem (the codec's
  subsystem id, for a machine's fix-ups). Every field a rule names must
  be equal. Ranks follow the PCI ones: a subsystem names a machine
  (DeviceRankSubsystem), a vendor and device a codec
  (DeviceRankVendorDevice), a vendor alone a family (DeviceRankClass),
  the name alone a function (DeviceRankCompatible, or the rank the rule
  gives: the generic codec driver is a fallback). Of one driver's rules
  the best ranked that applies is its candidate's rule.

  Identifiers, most specific first: Linux's modalias of a codec
  ("hdaudio:v10EC0256r00100002a01"), its vendor and device with the
  subsystem ("hdaudio:v10EC0256s10431D42") and without, then the
  function ("sub:hd-audio.codec"); a composite's kind
  ("composite:display-audio").

  Plain Pascal: make device-nodes-test runs it on the build machine.
}
unit Io.SubFunctionMatching;

{$mode objfpc}
{$pointermath on}

interface

uses
  Abi.SystemCalls,
  Io.DeviceMatching;

const
  SubFunctionNameLength = DeviceRoleLength;
  { TDeviceMatch.TextKind of these rules (Io.AcpiMatching's are 1-4). }
  MatchTextSubFunction = 8;
  { A WMI block's GUID (Text, as Linux's wmi_device_id guid_string). }
  MatchTextWmiGuid = 9;
  WmiGuidIdentityLength = 40;
  { The function of an ACPI-WMI device's GUID blocks (Drivers.AcpiWmi). }
  WmiBlockFunction = 'acpi-wmi.block';
  { Linux's HD Audio modalias "a" field for a codec on a legacy
    (HD Audio) controller. }
  HdAudioLegacyApi = 1;
  HdAudioCodecFunction = 'hd-audio.codec';
  { An SDIO card's function (Drivers.Mmc.SdioBus): its vendor and
    device as a codec's are (HasCodecIdentity), its interface class in
    FunctionType; Linux's modalias "sdio:c07v02D0dA9BF". }
  SdioFunctionName = 'mmc.sdio';

type
  TSubFunctionIdentity = record
    { "hd-audio.codec", "cros-ec.hwmon"; a composite: its kind. }
    Name: array[0..SubFunctionNameLength - 1] of Char;
    { An HD Audio codec's: its vendor id's halves, revision id,
      subsystem id's halves and its first function group's type. }
    HasCodecIdentity: Boolean;
    VendorId: Word;
    DeviceId: Word;
    Revision: LongWord;
    SubsystemVendorId: Word;
    SubsystemId: Word;
    FunctionType: Byte;
    { A WMI block's GUID, upper case (empty for other functions). }
    WmiGuid: array[0..WmiGuidIdentityLength - 1] of Char;
  end;

{ A rule naming a function sub-node's function (Bus DeviceBusSubFunction)
  or a composite's kind (DeviceBusComposite); Rank 0 for the default
  (DeviceRankCompatible). }
function SubFunctionNameMatch(Bus: LongWord; Name: PChar; Rank: LongWord; Data: Pointer): TDeviceMatch;
{ An HD Audio codec by vendor and device (its 32-bit vendor id);
  Revision MatchAny (or 0, as Linux's rev_id) for any. }
function HdAudioCodecMatch(VendorId, DeviceId: Word; Revision: LongWord; Data: Pointer): TDeviceMatch;
{ An SDIO function by vendor and device (sdio_device_id; SDIO_ANY_ID is
  MatchAny). }
function SdioFunctionMatch(VendorId, DeviceId: LongWord; Data: Pointer): TDeviceMatch;
{ Every codec of a vendor. }
function HdAudioVendorMatch(VendorId: Word; Data: Pointer): TDeviceMatch;
{ A WMI block by its GUID (upper or lower case). }
function WmiGuidMatch(Guid: PChar; Data: Pointer): TDeviceMatch;

function SubFunctionMatchApplies(constref Match: TDeviceMatch; constref Identity: TSubFunctionIdentity): Boolean;
function SubFunctionMatchRank(constref Match: TDeviceMatch): LongWord;
{ The best ranked entry of Table for Bus that applies (the first among
  equals), nil if none. }
function BestSubFunctionMatch(Table: PDeviceMatch; Bus: LongWord; constref Identity: TSubFunctionIdentity): PDeviceMatch;

procedure FormatSubFunctionRule(constref Match: TDeviceMatch; out Text: TMatchText);
{ Identity's identifiers, most specific first (at most Capacity). }
function FormatSubFunctionIdentifiers(Bus: LongWord; constref Identity: TSubFunctionIdentity; Identifiers: PChar;
  Capacity: Integer): Integer;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Io.TextBuffers;

function SubFunctionNameMatch(Bus: LongWord; Name: PChar; Rank: LongWord; Data: Pointer): TDeviceMatch;
begin
  Result := BlankDeviceMatch;
  Result.Bus := Bus;
  Result.Text := Name;
  Result.TextKind := MatchTextSubFunction;
  Result.Rank := Rank;
  Result.Data := Data;
end;

function HdAudioCodecMatch(VendorId, DeviceId: Word; Revision: LongWord; Data: Pointer): TDeviceMatch;
begin
  Result := SubFunctionNameMatch(DeviceBusSubFunction, HdAudioCodecFunction, 0, Data);
  Result.VendorId := VendorId;
  Result.DeviceId := DeviceId;
  if Revision <> 0 then
  begin
    Result.BcdDeviceLow := Revision;
    Result.BcdDeviceHigh := Revision;
  end;
end;

function SdioFunctionMatch(VendorId, DeviceId: LongWord; Data: Pointer): TDeviceMatch;
begin
  Result := SubFunctionNameMatch(DeviceBusSubFunction, SdioFunctionName, 0, Data);
  Result.VendorId := VendorId;
  Result.DeviceId := DeviceId;
end;

function HdAudioVendorMatch(VendorId: Word; Data: Pointer): TDeviceMatch;
begin
  Result := SubFunctionNameMatch(DeviceBusSubFunction, HdAudioCodecFunction, 0, Data);
  Result.VendorId := VendorId;
end;

function WmiGuidMatch(Guid: PChar; Data: Pointer): TDeviceMatch;
begin
  Result := BlankDeviceMatch;
  Result.Bus := DeviceBusSubFunction;
  Result.Text := Guid;
  Result.TextKind := MatchTextWmiGuid;
  Result.Data := Data;
end;

function UpperCharacter(Character: Char): Char;
begin
  if Character in ['a'..'z'] then
    Result := Char(Ord(Character) - 32)
  else
    Result := Character;
end;

function GuidTextsEqual(First, Second: PChar): Boolean;
var
  Index: Integer;
begin
  Index := 0;
  while (First[Index] <> #0) and (Second[Index] <> #0) do
  begin
    if UpperCharacter(First[Index]) <> UpperCharacter(Second[Index]) then
      Exit(False);
    Inc(Index);
  end;
  Result := First[Index] = Second[Index];
end;

function FieldApplies(Wanted: LongWord; Value: LongWord): Boolean;
begin
  Result := (Wanted = MatchAny) or (Wanted = Value);
end;

function NamesCodec(constref Match: TDeviceMatch): Boolean;
begin
  Result := (Match.VendorId <> MatchAny) or (Match.DeviceId <> MatchAny) or (Match.BcdDeviceLow <> MatchAny) or
    (Match.SubsystemVendorId <> MatchAny) or (Match.SubsystemId <> MatchAny);
end;

function SubFunctionMatchApplies(constref Match: TDeviceMatch; constref Identity: TSubFunctionIdentity): Boolean;
begin
  Result := False;
  if Match.TextKind = MatchTextWmiGuid then
    Exit((Match.Text <> nil) and (Identity.WmiGuid[0] <> #0) and TextIsEqual(@Identity.Name[0], WmiBlockFunction) and
      GuidTextsEqual(Match.Text, @Identity.WmiGuid[0]));
  if (Match.TextKind <> MatchTextSubFunction) or (Match.Text = nil) or not TextIsEqual(Match.Text, @Identity.Name[0]) then
    Exit;
  if not NamesCodec(Match) then
    Exit(True);
  if not Identity.HasCodecIdentity then
    Exit;
  if not FieldApplies(Match.VendorId, Identity.VendorId) then
    Exit;
  if Match.DeviceId <> MatchAny then
  begin
    if Match.DeviceIdLast = 0 then
    begin
      if Identity.DeviceId <> Match.DeviceId then
        Exit;
    end
    else if (Identity.DeviceId < Match.DeviceId) or (Identity.DeviceId > Match.DeviceIdLast) then
      Exit;
  end;
  if (Match.BcdDeviceLow <> MatchAny) and (Identity.Revision <> Match.BcdDeviceLow) then
    Exit;
  Result := FieldApplies(Match.SubsystemVendorId, Identity.SubsystemVendorId) and
    FieldApplies(Match.SubsystemId, Identity.SubsystemId);
end;

function SubFunctionMatchRank(constref Match: TDeviceMatch): LongWord;
begin
  if Match.Rank <> 0 then
    Exit(Match.Rank);
  if Match.TextKind = MatchTextWmiGuid then
    Exit(DeviceRankVendorDevice);
  if (Match.SubsystemVendorId <> MatchAny) or (Match.SubsystemId <> MatchAny) then
    Result := DeviceRankSubsystem
  else if Match.DeviceId <> MatchAny then
    Result := DeviceRankVendorDevice
  else if Match.VendorId <> MatchAny then
    Result := DeviceRankClass
  else
    Result := DeviceRankCompatible;
end;

function BestSubFunctionMatch(Table: PDeviceMatch; Bus: LongWord; constref Identity: TSubFunctionIdentity): PDeviceMatch;
var
  Entry: PDeviceMatch;
begin
  Result := nil;
  if Table = nil then
    Exit;
  Entry := Table;
  while Entry^.Bus <> 0 do
  begin
    if (Entry^.Bus = Bus) and SubFunctionMatchApplies(Entry^, Identity) and
       ((Result = nil) or (SubFunctionMatchRank(Entry^) > SubFunctionMatchRank(Result^))) then
      Result := Entry;
    Inc(Entry);
  end;
end;

procedure AppendCodecPart(var Text: TMatchText; VendorId, DeviceId: LongWord);
begin
  AppendText(@Text[0], SizeOf(Text), 'hdaudio:v');
  AppendHexText(@Text[0], SizeOf(Text), VendorId, 4);
  if DeviceId <> MatchAny then
    AppendHexText(@Text[0], SizeOf(Text), DeviceId, 4);
end;

procedure AppendSdioPart(var Text: TMatchText; VendorId, DeviceId: LongWord);
begin
  AppendText(@Text[0], SizeOf(Text), 'sdio:');
  if VendorId <> MatchAny then
  begin
    AppendText(@Text[0], SizeOf(Text), 'v');
    AppendHexText(@Text[0], SizeOf(Text), VendorId, 4);
  end;
  if DeviceId <> MatchAny then
  begin
    AppendText(@Text[0], SizeOf(Text), 'd');
    AppendHexText(@Text[0], SizeOf(Text), DeviceId, 4);
  end;
end;

function IsSdioName(Name: PChar): Boolean;
begin
  Result := (Name <> nil) and TextIsEqual(Name, SdioFunctionName);
end;

procedure FormatSubFunctionRule(constref Match: TDeviceMatch; out Text: TMatchText);
begin
  Text[0] := #0;
  if (Match.TextKind = MatchTextSubFunction) and IsSdioName(Match.Text) and NamesCodec(Match) then
  begin
    AppendSdioPart(Text, Match.VendorId, Match.DeviceId);
    Exit;
  end;
  if Match.TextKind = MatchTextWmiGuid then
  begin
    AppendText(@Text[0], SizeOf(Text), 'wmi:');
    if Match.Text <> nil then
      AppendText(@Text[0], SizeOf(Text), Match.Text);
    Exit;
  end;
  if not NamesCodec(Match) then
  begin
    if Match.Bus = DeviceBusComposite then
      AppendText(@Text[0], SizeOf(Text), 'composite:')
    else
      AppendText(@Text[0], SizeOf(Text), 'sub:');
    if Match.Text <> nil then
      AppendText(@Text[0], SizeOf(Text), Match.Text);
    Exit;
  end;
  if Match.VendorId = MatchAny then
    AppendText(@Text[0], SizeOf(Text), 'hdaudio:')
  else
    AppendCodecPart(Text, Match.VendorId, Match.DeviceId);
  if (Match.DeviceId <> MatchAny) and (Match.DeviceIdLast <> 0) then
  begin
    AppendText(@Text[0], SizeOf(Text), '-');
    AppendHexText(@Text[0], SizeOf(Text), Match.DeviceIdLast, 4);
  end;
  if Match.BcdDeviceLow <> MatchAny then
  begin
    AppendText(@Text[0], SizeOf(Text), 'r');
    AppendHexText(@Text[0], SizeOf(Text), Match.BcdDeviceLow, 8);
  end;
  if (Match.SubsystemVendorId <> MatchAny) or (Match.SubsystemId <> MatchAny) then
  begin
    AppendText(@Text[0], SizeOf(Text), 's');
    if Match.SubsystemVendorId <> MatchAny then
      AppendHexText(@Text[0], SizeOf(Text), Match.SubsystemVendorId, 4)
    else
      AppendText(@Text[0], SizeOf(Text), '****');
    if Match.SubsystemId <> MatchAny then
      AppendHexText(@Text[0], SizeOf(Text), Match.SubsystemId, 4)
    else
      AppendText(@Text[0], SizeOf(Text), '****');
  end;
end;

procedure AddIdentifier(Identifiers: PChar; Capacity: Integer; var Count: Integer; const Text: TMatchText);
begin
  if Count >= Capacity then
    Exit;
  CopyMemory(Identifiers + Count * MatchTextLength, @Text[0], MatchTextLength);
  Inc(Count);
end;

function FormatSubFunctionIdentifiers(Bus: LongWord; constref Identity: TSubFunctionIdentity; Identifiers: PChar;
  Capacity: Integer): Integer;
var
  Text: TMatchText;
begin
  Result := 0;
  if Identity.HasCodecIdentity and IsSdioName(@Identity.Name[0]) then
  begin
    { sdio_bus_uevent's modalias, then without the class. }
    Text[0] := #0;
    AppendText(@Text[0], SizeOf(Text), 'sdio:c');
    AppendHexText(@Text[0], SizeOf(Text), Identity.FunctionType, 2);
    AppendText(@Text[0], SizeOf(Text), 'v');
    AppendHexText(@Text[0], SizeOf(Text), Identity.VendorId, 4);
    AppendText(@Text[0], SizeOf(Text), 'd');
    AppendHexText(@Text[0], SizeOf(Text), Identity.DeviceId, 4);
    AddIdentifier(Identifiers, Capacity, Result, Text);
    Text[0] := #0;
    AppendSdioPart(Text, Identity.VendorId, Identity.DeviceId);
    AddIdentifier(Identifiers, Capacity, Result, Text);
  end
  else if Identity.HasCodecIdentity then
  begin
    Text[0] := #0;
    AppendCodecPart(Text, Identity.VendorId, Identity.DeviceId);
    AppendText(@Text[0], SizeOf(Text), 'r');
    AppendHexText(@Text[0], SizeOf(Text), Identity.Revision, 8);
    AppendText(@Text[0], SizeOf(Text), 'a');
    AppendHexText(@Text[0], SizeOf(Text), HdAudioLegacyApi, 2);
    AddIdentifier(Identifiers, Capacity, Result, Text);
    if (Identity.SubsystemVendorId <> 0) or (Identity.SubsystemId <> 0) then
    begin
      Text[0] := #0;
      AppendCodecPart(Text, Identity.VendorId, Identity.DeviceId);
      AppendText(@Text[0], SizeOf(Text), 's');
      AppendHexText(@Text[0], SizeOf(Text), Identity.SubsystemVendorId, 4);
      AppendHexText(@Text[0], SizeOf(Text), Identity.SubsystemId, 4);
      AddIdentifier(Identifiers, Capacity, Result, Text);
    end;
    Text[0] := #0;
    AppendCodecPart(Text, Identity.VendorId, Identity.DeviceId);
    AddIdentifier(Identifiers, Capacity, Result, Text);
  end;
  if Identity.WmiGuid[0] <> #0 then
  begin
    { Linux's modalias of a WMI device. }
    Text[0] := #0;
    AppendText(@Text[0], SizeOf(Text), 'wmi:');
    AppendText(@Text[0], SizeOf(Text), @Identity.WmiGuid[0]);
    AddIdentifier(Identifiers, Capacity, Result, Text);
  end;
  Text[0] := #0;
  if Bus = DeviceBusComposite then
    AppendText(@Text[0], SizeOf(Text), 'composite:')
  else
    AppendText(@Text[0], SizeOf(Text), 'sub:');
  AppendText(@Text[0], SizeOf(Text), @Identity.Name[0]);
  AddIdentifier(Identifiers, Capacity, Result, Text);
end;

end.
