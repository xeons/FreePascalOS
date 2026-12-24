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
  acer-wmi's model tables, as Linux 7.3.7's acer-wmi.c has them:
  acer_blacklist (the Aspire One's dummy interface), amw0_whitelist
  (Acer, Gateway, Packard Bell: needed with AMW0_GUID1 unless a quirk
  matched), acer_quirks and non_acer_quirks (dmi_matched: the first
  matching entry of each table, the second table's winning), the
  force_caps entries (set_force_caps: the keyboard dock of the Switch
  10 models), and the capability bits (ACER_CAP_*). The interface
  record is what every part of the driver shares (Linux's static
  interface, quirks, commun_func_bitmap, commun_fn_key_number,
  has_type_aa and max_brightness).
}
unit Drivers.AcerWmiQuirks;

{$mode objfpc}

interface

uses
  Firmware.SystemIdentity;

const
  AcerCapMailLed = $0001;
  AcerCapWireless = $0002;
  AcerCapBluetooth = $0004;
  AcerCapBrightness = $0008;
  AcerCapThreeG = $0010;
  AcerCapSetFunctionMode = $0020;
  AcerCapKeyboardDock = $0040;
  AcerCapTurboOverclock = $0080;
  AcerCapTurboLed = $0100;
  AcerCapTurboFan = $0200;
  AcerCapPlatformProfile = $0400;
  AcerCapHardwareMonitor = $0800;
  AcerCapPwm = $1000;

  AcerNoForcedCaps = -1;

type
  { enum interface_flags. }
  TAcerInterfaceKind = (AcerInterfaceNone, AcerInterfaceAmw0, AcerInterfaceAmw0Version2, AcerInterfaceWmid,
    AcerInterfaceWmidVersion2);

  { struct quirk_entry. }
  TAcerQuirks = record
    Wireless: Byte;
    MailLed: Byte;
    Brightness: ShortInt;
    Bluetooth: Byte;
    Turbo: Byte;
    CpuFans: Byte;
    GpuFans: Byte;
    PredatorV4: Byte;
    Pwm: Byte;
  end;

  PAcerInterface = ^TAcerInterface;
  TAcerInterface = record
    Kind: TAcerInterfaceKind;
    Capability: LongWord;
    Quirks: TAcerQuirks;
    { quirks != &quirk_unknown. }
    QuirksKnown: Boolean;
    QuirkName: PChar;
    ForcedCaps: LongInt;
    ForcedName: PChar;
    HasTypeAa: Boolean;
    FunctionBitmap: Word;
    KeyNumber: Byte;
    MaxBrightness: LongWord;
  end;

{ acer_blacklist: the name of the matching model, nil for none. }
function AcerBlacklistMatch(constref Identity: TSystemIdentity): PChar;
{ amw0_whitelist. }
function AcerAmw0Whitelisted(constref Identity: TSystemIdentity): Boolean;
{ find_quirks with no module option, and the force_caps entries of
  acer_quirks: Acer^.Quirks, QuirksKnown, QuirkName, ForcedCaps and
  ForcedName set (ForcedCaps AcerNoForcedCaps when none). }
procedure FindAcerQuirks(constref Identity: TSystemIdentity; Acer: PAcerInterface);
{ set_quirks. }
procedure ApplyAcerQuirks(Acer: PAcerInterface);

implementation

uses
  Runtime.Memory;

const
  QuirkKindMailLed = 1;       { quirk_acer_travelmate_2490 }
  QuirkKindNoBrightness = 2;  { quirk_acer_aspire_1520 }
  QuirkKindNitro = 3;         { quirk_acer_nitro_an515_58 }
  QuirkKindPh315 = 4;         { quirk_acer_predator_ph315_53 }
  QuirkKindPh16 = 5;          { quirk_acer_predator_ph16_72 }
  QuirkKindPt14 = 6;          { quirk_acer_predator_pt14_51 }
  QuirkKindPredatorV4 = 7;    { quirk_acer_predator_v4 }
  QuirkKindMedion = 8;        { quirk_medion_md_98300 }
  QuirkKindAmilo = 9;         { quirk_fujitsu_amilo_li_1718 }
  QuirkKindIdeapad = 10;      { quirk_lenovo_ideapad_s205 }

type
  TModelEntry = record
    Name: PChar;
    Vendor: PChar;
    Product: PChar;
    Exact: Boolean;
    Kind: Byte;
  end;

const
  BlacklistCount = 2;
  Blacklist: array[0..BlacklistCount - 1] of TModelEntry = (
    (Name: 'Acer Aspire One (SSD)'; Vendor: 'Acer'; Product: 'AOA110'; Exact: False; Kind: 0),
    (Name: 'Acer Aspire One (HDD)'; Vendor: 'Acer'; Product: 'AOA150'; Exact: False; Kind: 0));

  WhitelistCount = 3;
  Whitelist: array[0..WhitelistCount - 1] of PChar = ('Acer', 'Gateway', 'Packard Bell');

  AcerQuirkCount = 20;
  AcerQuirkModels: array[0..AcerQuirkCount - 1] of TModelEntry = (
    (Name: 'Acer Aspire 1360'; Vendor: 'Acer'; Product: 'Aspire 1360'; Exact: False; Kind: QuirkKindNoBrightness),
    (Name: 'Acer Aspire 1520'; Vendor: 'Acer'; Product: 'Aspire 1520'; Exact: False; Kind: QuirkKindNoBrightness),
    (Name: 'Acer Aspire 3100'; Vendor: 'Acer'; Product: 'Aspire 3100'; Exact: False; Kind: QuirkKindMailLed),
    (Name: 'Acer Aspire 3610'; Vendor: 'Acer'; Product: 'Aspire 3610'; Exact: False; Kind: QuirkKindMailLed),
    (Name: 'Acer Aspire 5100'; Vendor: 'Acer'; Product: 'Aspire 5100'; Exact: False; Kind: QuirkKindMailLed),
    (Name: 'Acer Aspire 5610'; Vendor: 'Acer'; Product: 'Aspire 5610'; Exact: False; Kind: QuirkKindMailLed),
    (Name: 'Acer Aspire 5630'; Vendor: 'Acer'; Product: 'Aspire 5630'; Exact: False; Kind: QuirkKindMailLed),
    (Name: 'Acer Aspire 5650'; Vendor: 'Acer'; Product: 'Aspire 5650'; Exact: False; Kind: QuirkKindMailLed),
    (Name: 'Acer Aspire 5680'; Vendor: 'Acer'; Product: 'Aspire 5680'; Exact: False; Kind: QuirkKindMailLed),
    (Name: 'Acer Aspire 9110'; Vendor: 'Acer'; Product: 'Aspire 9110'; Exact: False; Kind: QuirkKindMailLed),
    (Name: 'Acer TravelMate 2490'; Vendor: 'Acer'; Product: 'TravelMate 2490'; Exact: False; Kind: QuirkKindMailLed),
    (Name: 'Acer TravelMate 4200'; Vendor: 'Acer'; Product: 'TravelMate 4200'; Exact: False; Kind: QuirkKindMailLed),
    (Name: 'Acer Nitro AN515-58'; Vendor: 'Acer'; Product: 'Nitro AN515-58'; Exact: False; Kind: QuirkKindNitro),
    (Name: 'Acer Predator PH315-53'; Vendor: 'Acer'; Product: 'Predator PH315-53'; Exact: False;
      Kind: QuirkKindPh315),
    (Name: 'Acer Predator PHN16-71'; Vendor: 'Acer'; Product: 'Predator PHN16-71'; Exact: False;
      Kind: QuirkKindPredatorV4),
    (Name: 'Acer Predator PH16-71'; Vendor: 'Acer'; Product: 'Predator PH16-71'; Exact: False;
      Kind: QuirkKindPredatorV4),
    (Name: 'Acer Predator PH16-72'; Vendor: 'Acer'; Product: 'Predator PH16-72'; Exact: False; Kind: QuirkKindPh16),
    (Name: 'Acer Predator Helios Neo 16'; Vendor: 'Acer'; Product: 'Predator PHN16-72'; Exact: False;
      Kind: QuirkKindPh16),
    (Name: 'Acer Predator PH18-71'; Vendor: 'Acer'; Product: 'Predator PH18-71'; Exact: False;
      Kind: QuirkKindPredatorV4),
    (Name: 'Acer Predator PT14-51'; Vendor: 'Acer'; Product: 'Predator PT14-51'; Exact: False; Kind: QuirkKindPt14));

  ForcedCapsCount = 4;
  ForcedCapsModels: array[0..ForcedCapsCount - 1] of TModelEntry = (
    (Name: 'Acer Aspire Switch 10E SW3-016'; Vendor: 'Acer'; Product: 'Aspire SW3-016'; Exact: False; Kind: 0),
    (Name: 'Acer Aspire Switch 10 SW5-012'; Vendor: 'Acer'; Product: 'Aspire SW5-012'; Exact: False; Kind: 0),
    (Name: 'Acer Aspire Switch V 10 SW5-017'; Vendor: 'Acer'; Product: 'SW5-017'; Exact: True; Kind: 0),
    (Name: 'Acer One 10 (S1003)'; Vendor: 'Acer'; Product: 'One S1003'; Exact: True; Kind: 0));

  NonAcerQuirkCount = 7;
  NonAcerQuirkModels: array[0..NonAcerQuirkCount - 1] of TModelEntry = (
    (Name: 'Fujitsu Siemens Amilo Li 1718'; Vendor: 'FUJITSU SIEMENS'; Product: 'AMILO Li 1718'; Exact: False;
      Kind: QuirkKindAmilo),
    (Name: 'Medion MD 98300'; Vendor: 'MEDION'; Product: 'WAM2030'; Exact: False; Kind: QuirkKindMedion),
    (Name: 'Lenovo Ideapad S205'; Vendor: 'LENOVO'; Product: '10382LG'; Exact: False; Kind: QuirkKindIdeapad),
    (Name: 'Lenovo Ideapad S205 (Brazos)'; Vendor: 'LENOVO'; Product: 'Brazos'; Exact: False;
      Kind: QuirkKindIdeapad),
    (Name: 'Lenovo 3000 N200'; Vendor: 'LENOVO'; Product: '0687A31'; Exact: False; Kind: QuirkKindAmilo),
    (Name: 'Lenovo Ideapad S205-10382JG'; Vendor: 'LENOVO'; Product: '10382JG'; Exact: False;
      Kind: QuirkKindIdeapad),
    (Name: 'Lenovo Ideapad S205-1038DPG'; Vendor: 'LENOVO'; Product: '1038DPG'; Exact: False;
      Kind: QuirkKindIdeapad));

function EntryMatches(constref Identity: TSystemIdentity; constref Entry: TModelEntry): Boolean;
begin
  Result := (Entry.Vendor <> nil) and SystemMatches(Identity, Entry.Vendor, Entry.Product, nil, Entry.Exact);
end;

function AcerBlacklistMatch(constref Identity: TSystemIdentity): PChar;
var
  Index: Integer;
begin
  for Index := 0 to BlacklistCount - 1 do
    if EntryMatches(Identity, Blacklist[Index]) then
      Exit(Blacklist[Index].Name);
  Result := nil;
end;

function AcerAmw0Whitelisted(constref Identity: TSystemIdentity): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to WhitelistCount - 1 do
    if SystemMatches(Identity, Whitelist[Index], nil, nil, False) then
      Exit(True);
  Result := False;
end;

procedure SetQuirkKind(var Quirks: TAcerQuirks; Kind: Byte);
begin
  ZeroMemory(@Quirks, SizeOf(Quirks));
  case Kind of
    QuirkKindNoBrightness: Quirks.Brightness := -1;
    QuirkKindMailLed: Quirks.MailLed := 1;
    QuirkKindNitro:
      begin
        Quirks.PredatorV4 := 1;
        Quirks.Pwm := 1;
      end;
    QuirkKindPh315:
      begin
        Quirks.Turbo := 1;
        Quirks.CpuFans := 1;
        Quirks.GpuFans := 1;
      end;
    QuirkKindPh16, QuirkKindPt14:
      begin
        Quirks.Turbo := 1;
        Quirks.CpuFans := 1;
        Quirks.GpuFans := 1;
        Quirks.PredatorV4 := 1;
        Quirks.Pwm := 1;
      end;
    QuirkKindPredatorV4: Quirks.PredatorV4 := 1;
    QuirkKindMedion: Quirks.Wireless := 1;
    QuirkKindAmilo: Quirks.Wireless := 2;
    QuirkKindIdeapad: Quirks.Wireless := 3;
  end;
end;

procedure FindAcerQuirks(constref Identity: TSystemIdentity; Acer: PAcerInterface);
var
  Index: Integer;
begin
  ZeroMemory(@Acer^.Quirks, SizeOf(Acer^.Quirks));
  Acer^.QuirksKnown := False;
  Acer^.QuirkName := nil;
  Acer^.ForcedCaps := AcerNoForcedCaps;
  Acer^.ForcedName := nil;
  { dmi_check_system(acer_quirks): its first match stops the walk, a
    dmi_matched entry or a set_force_caps one alike. }
  for Index := 0 to AcerQuirkCount - 1 do
    if EntryMatches(Identity, AcerQuirkModels[Index]) then
    begin
      SetQuirkKind(Acer^.Quirks, AcerQuirkModels[Index].Kind);
      Acer^.QuirksKnown := True;
      Acer^.QuirkName := AcerQuirkModels[Index].Name;
      Break;
    end;
  if not Acer^.QuirksKnown then
    for Index := 0 to ForcedCapsCount - 1 do
      if EntryMatches(Identity, ForcedCapsModels[Index]) then
      begin
        Acer^.ForcedCaps := AcerCapKeyboardDock;
        Acer^.ForcedName := ForcedCapsModels[Index].Name;
        Break;
      end;
  for Index := 0 to NonAcerQuirkCount - 1 do
    if EntryMatches(Identity, NonAcerQuirkModels[Index]) then
    begin
      SetQuirkKind(Acer^.Quirks, NonAcerQuirkModels[Index].Kind);
      Acer^.QuirksKnown := True;
      Acer^.QuirkName := NonAcerQuirkModels[Index].Name;
      Break;
    end;
end;

procedure ApplyAcerQuirks(Acer: PAcerInterface);
begin
  if Acer^.Quirks.MailLed <> 0 then
    Acer^.Capability := Acer^.Capability or AcerCapMailLed;
  { Linux tests the field for non-zero: the -1 of quirk_acer_aspire_1520
    sets it too. }
  if Acer^.Quirks.Brightness <> 0 then
    Acer^.Capability := Acer^.Capability or AcerCapBrightness;
  if Acer^.Quirks.Turbo <> 0 then
    Acer^.Capability := Acer^.Capability or AcerCapTurboOverclock or AcerCapTurboLed or AcerCapTurboFan;
  if Acer^.Quirks.PredatorV4 <> 0 then
    Acer^.Capability := Acer^.Capability or AcerCapPlatformProfile or AcerCapHardwareMonitor;
  if Acer^.Quirks.Pwm <> 0 then
    Acer^.Capability := Acer^.Capability or AcerCapPwm;
end;

end.
