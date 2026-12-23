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
  Realtek codecs' machine fix-ups: what Linux's quirk tables
  (sound/hda/codecs/realtek/alc269.c and alc882.c, SND_PCI_QUIRK by the
  codec's subsystem id) do for the machines this system is meant for,
  as values: pin configurations used instead of the codec's, GPIO lines
  driven high (amplifier enables), a processing coefficient updated.

  - Framework laptops (subsystem f111:0001, 0006, 0009, 000b, 000c;
    0010 and the PTL boards' 000f and 010f with the internal microphone
    boost limited): ALC295_FIXUP_FRAMEWORK_LAPTOP_MIC_NO_PRESENCE, the
    headset microphone pin 19h configured 02a1112c (a jack without its
    own presence detect), with the headset mode Linux chains on it
    (ALC269_FIXUP_HEADSET_MODE_NO_HP_MIC: Drivers.HdAudio.HeadsetMode,
    the combo jack's coefficients for each plug).
  - MSI GE63, GP63, GP73, GL63, GL73, GP65 (ALC1220,
    ALC1220_FIXUP_CLEVO_P950): coefficient 7 gets 3c3; Linux also
    rewires pins 14h and 1bh to DAC 0ch, not done here.
  - Every other MSI board with an ALC882-family codec
    (ALC882_FIXUP_GPIO3): GPIO 0 and 1 high.

  Plain Pascal (tools/HdAudioTest).
}
unit Drivers.HdAudio.Fixups;

{$mode objfpc}
{$pointermath on}

interface

uses
  Io.SubFunctionMatching,
  Drivers.HdAudio.Verbs,
  Drivers.HdAudio.Codecs;

const
  { GPIO of the function group; Realtek's processing coefficients (four-bit
    verbs 5, C and 4 with a sixteen-bit payload, 500h, C00h and 400h in
    Linux's hda_verbs.h). }
  VerbSetGpioData = $715;
  VerbSetGpioMask = $716;
  VerbSetGpioDirection = $717;
  VerbSetCoefficientIndex = $5;
  VerbGetProcessingCoefficient = $C;
  VerbSetProcessingCoefficient = $4;
  RealtekVendorNode = $20;

type
  TCodecFixup = record
    { The fix-up's name in Linux's tables. }
    Name: PChar;
    Pins: TPinOverrides;
    GpioMask: LongWord;
    HasCoefficient: Boolean;
    CoefficientIndex: LongWord;
    CoefficientMask: LongWord;
    CoefficientBits: LongWord;
    { The combo jack's headset mode (alc_fixup_headset_mode_no_hp_mic). }
    HeadsetMode: Boolean;
  end;

{ The fix-up for the codec on this machine; False if none. }
function FindCodecFixup(constref Identity: TSubFunctionIdentity; out Fixup: TCodecFixup): Boolean;
{ What the fix-up does to the codec itself (GPIO, coefficient); the pin
  overrides are passed to the path search. }
procedure ApplyCodecFixup(constref Access: THdAudioCodecAccess; constref Fixup: TCodecFixup);
{ One of the ALC882 family (alc882.c's codec table). }
function IsAlc882Family(DeviceId: Word): Boolean;

implementation

uses
  Runtime.Memory;

const
  VendorFramework = $F111;
  VendorMsi = $1462;

  FrameworkMicrophoneBoards: array[0..7] of Word = ($0001, $0006, $0009, $000B, $000C, $000F, $010F, $0010);
  MsiClevoP950Boards: array[0..5] of Word = ($11F7, $1228, $1229, $1275, $1276, $1293);
  { MSI boards Linux gives something else, before its vendor-wide
    GPIO3 entry. }
  MsiOtherBoards: array[0..3] of Word = ($7350, $CC34, $DA57, $1150);

function InList(Value: Word; const List: array of Word): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to High(List) do
    if List[Index] = Value then
      Exit(True);
  Result := False;
end;

function IsAlc882Family(DeviceId: Word): Boolean;
begin
  case DeviceId of
    $0882, $0883, $0885, $0887, $0888, $0889, $0899, $0900, $0B00, $1168, $1220:
      Result := True;
  else
    Result := False;
  end;
end;

function IsAlc269Family(DeviceId: Word): Boolean;
begin
  Result := ((DeviceId >= $0215) and (DeviceId <= $0300)) or (DeviceId = $0623) or
    ((DeviceId >= $0700) and (DeviceId <= $0711));
end;

function FindCodecFixup(constref Identity: TSubFunctionIdentity; out Fixup: TCodecFixup): Boolean;
begin
  ZeroMemory(@Fixup, SizeOf(Fixup));
  Result := False;
  if not Identity.HasCodecIdentity or (Identity.VendorId <> $10EC) then
    Exit;
  if (Identity.SubsystemVendorId = VendorFramework) and IsAlc269Family(Identity.DeviceId) and
     InList(Identity.SubsystemId, FrameworkMicrophoneBoards) then
  begin
    Fixup.Name := 'ALC295_FIXUP_FRAMEWORK_LAPTOP_MIC_NO_PRESENCE';
    Fixup.Pins.Count := 1;
    Fixup.Pins.Items[0].Pin := $19;
    Fixup.Pins.Items[0].Configuration := $02A1112C;
    Fixup.HeadsetMode := True;
    Exit(True);
  end;
  if (Identity.SubsystemVendorId = VendorMsi) and IsAlc882Family(Identity.DeviceId) then
  begin
    if InList(Identity.SubsystemId, MsiClevoP950Boards) then
    begin
      Fixup.Name := 'ALC1220_FIXUP_CLEVO_P950';
      Fixup.HasCoefficient := True;
      Fixup.CoefficientIndex := 7;
      Fixup.CoefficientMask := 0;
      Fixup.CoefficientBits := $3C3;
      Exit(True);
    end;
    if InList(Identity.SubsystemId, MsiOtherBoards) then
      Exit;
    Fixup.Name := 'ALC882_FIXUP_GPIO3';
    Fixup.GpioMask := 3;
    Exit(True);
  end;
end;

procedure ApplyCodecFixup(constref Access: THdAudioCodecAccess; constref Fixup: TCodecFixup);
var
  Group: LongWord;
  Value: LongWord;
begin
  Group := AudioFunctionGroup(Access);
  if (Fixup.GpioMask <> 0) and (Group <> 0) then
  begin
    { alc_setup_gpio: the lines are outputs, driven high. }
    CodecVerb(Access, Group, VerbSetGpioMask, Fixup.GpioMask);
    CodecVerb(Access, Group, VerbSetGpioDirection, Fixup.GpioMask);
    CodecVerb(Access, Group, VerbSetGpioData, Fixup.GpioMask);
  end;
  if Fixup.HasCoefficient then
  begin
    { alc_update_coef_idx: read, clear Mask, set Bits, write back. }
    CodecShortVerb(Access, RealtekVendorNode, VerbSetCoefficientIndex, Fixup.CoefficientIndex);
    Value := CodecShortVerb(Access, RealtekVendorNode, VerbGetProcessingCoefficient, 0);
    Value := (Value and not Fixup.CoefficientMask) or Fixup.CoefficientBits;
    CodecShortVerb(Access, RealtekVendorNode, VerbSetCoefficientIndex, Fixup.CoefficientIndex);
    CodecShortVerb(Access, RealtekVendorNode, VerbSetProcessingCoefficient, Value and $FFFF);
  end;
end;

end.
