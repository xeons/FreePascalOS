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
  Who an HD Audio codec is: its identifiers as Linux's hda bus reads
  them (sound/hda/core/device.c: the root node's vendor and revision
  ids, the audio function group's subsystem id and type), and its name
  from Linux's codec tables (HDA_CODEC_ID entries of
  sound/hda/codecs/realtek/*.c and hdmi/*.c), so the codec's sub-node
  says "Realtek ALC295" and the HDMI codecs of the GPUs are known as
  such. Plain Pascal (tools/HdAudioTest).
}
unit Drivers.HdAudio.CodecIds;

{$mode objfpc}
{$pointermath on}

interface

uses
  Io.SubFunctionMatching,
  Drivers.HdAudio.Verbs;

const
  VendorRealtek = $10EC;
  VendorIntel = $8086;
  VendorAmd = $1002;
  VendorNvidia = $10DE;
  VendorQemu = $1AF4;

{ Reads the codec's identity (the function hd-audio.codec); False if it
  does not answer. }
function ReadCodecIdentity(constref Access: THdAudioCodecAccess; out Identity: TSubFunctionIdentity): Boolean;
{ "Realtek ALC295", "Intel Alderlake HDMI", "AMD HDMI/DP" or the vendor
  and device in hex. }
procedure FormatCodecName(constref Identity: TSubFunctionIdentity; Name: PChar; Capacity: PtrUInt);
{ The codec carries a GPU's HDMI and DisplayPort audio (Linux's
  intelhdmi, atihdmi and nvhdmi tables). }
function CodecIsDisplayAudio(VendorId, DeviceId: Word): Boolean;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Io.TextBuffers;

type
  TCodecName = record
    Id: LongWord;
    Name: PChar;
  end;

const
  CodecNames: array[0..62] of TCodecName = (
    (Id: $10EC0215; Name: 'ALC215'), (Id: $10EC0221; Name: 'ALC221'), (Id: $10EC0222; Name: 'ALC222'),
    (Id: $10EC0225; Name: 'ALC225'), (Id: $10EC0230; Name: 'ALC236'), (Id: $10EC0231; Name: 'ALC231'),
    (Id: $10EC0233; Name: 'ALC233'), (Id: $10EC0234; Name: 'ALC234'), (Id: $10EC0235; Name: 'ALC233'),
    (Id: $10EC0236; Name: 'ALC236'), (Id: $10EC0245; Name: 'ALC245'), (Id: $10EC0255; Name: 'ALC255'),
    (Id: $10EC0256; Name: 'ALC256'), (Id: $10EC0257; Name: 'ALC257'), (Id: $10EC0269; Name: 'ALC269'),
    (Id: $10EC0274; Name: 'ALC274'), (Id: $10EC0280; Name: 'ALC280'), (Id: $10EC0282; Name: 'ALC282'),
    (Id: $10EC0283; Name: 'ALC283'), (Id: $10EC0285; Name: 'ALC285'), (Id: $10EC0286; Name: 'ALC286'),
    (Id: $10EC0287; Name: 'ALC287'), (Id: $10EC0289; Name: 'ALC289'), (Id: $10EC0293; Name: 'ALC293'),
    (Id: $10EC0294; Name: 'ALC294'), (Id: $10EC0295; Name: 'ALC295'), (Id: $10EC0298; Name: 'ALC298'),
    (Id: $10EC0299; Name: 'ALC299'), (Id: $10EC0300; Name: 'ALC300'), (Id: $10EC0623; Name: 'ALC623'),
    (Id: $10EC0700; Name: 'ALC700'), (Id: $10EC0711; Name: 'ALC711'), (Id: $10EC0662; Name: 'ALC662'),
    (Id: $10EC0887; Name: 'ALC887'), (Id: $10EC0888; Name: 'ALC888'), (Id: $10EC0892; Name: 'ALC892'),
    (Id: $10EC0897; Name: 'ALC897'), (Id: $10EC0900; Name: 'ALC1150'), (Id: $10EC1168; Name: 'ALC1220'),
    (Id: $10EC1220; Name: 'ALC1220'), (Id: $10EC0B00; Name: 'ALCS1200A'),
    (Id: $80862807; Name: 'Haswell HDMI'), (Id: $80862808; Name: 'Broadwell HDMI'),
    (Id: $80862809; Name: 'Skylake HDMI'), (Id: $8086280B; Name: 'Kabylake HDMI'),
    (Id: $8086280C; Name: 'Cannonlake HDMI'), (Id: $8086280F; Name: 'Icelake HDMI'),
    (Id: $80862812; Name: 'Tigerlake HDMI'), (Id: $80862814; Name: 'DG1 HDMI'),
    (Id: $80862815; Name: 'Alderlake HDMI'), (Id: $80862816; Name: 'Rocketlake HDMI'),
    (Id: $80862818; Name: 'Raptorlake HDMI'), (Id: $80862819; Name: 'DG2 HDMI'),
    (Id: $8086281C; Name: 'Alderlake-P HDMI'), (Id: $8086281D; Name: 'Meteor Lake HDMI'),
    (Id: $8086281F; Name: 'Raptor Lake P HDMI'), (Id: $80862820; Name: 'Lunar Lake HDMI'),
    (Id: $80862822; Name: 'Panther Lake HDMI'), (Id: $1002AA01; Name: 'R6xx HDMI'),
    (Id: $1002791A; Name: 'RS690/780 HDMI'), (Id: $10DE009F; Name: 'GPU 9f HDMI/DP'),
    (Id: $10DE00A0; Name: 'GPU a0 HDMI/DP'), (Id: $10DE00A3; Name: 'GPU a3 HDMI/DP'));

function ReadCodecIdentity(constref Access: THdAudioCodecAccess; out Identity: TSubFunctionIdentity): Boolean;
var
  Vendor: LongWord;
  Group: LongWord;
  Subsystem: LongWord;
begin
  ZeroMemory(@Identity, SizeOf(Identity));
  CopyText(@Identity.Name[0], HdAudioCodecFunction, SizeOf(Identity.Name));
  Vendor := CodecParameter(Access, 0, ParameterVendorId);
  Result := (Vendor <> 0) and (Vendor <> $FFFFFFFF);
  if not Result then
    Exit;
  Identity.HasCodecIdentity := True;
  Identity.VendorId := Word(Vendor shr 16);
  Identity.DeviceId := Word(Vendor and $FFFF);
  Identity.Revision := CodecParameter(Access, 0, ParameterRevisionId);
  Group := AudioFunctionGroup(Access);
  if Group <> 0 then
  begin
    Identity.FunctionType := FunctionTypeAudio;
    Subsystem := CodecVerb(Access, Group, VerbGetSubsystemId, 0);
    Identity.SubsystemVendorId := Word(Subsystem shr 16);
    Identity.SubsystemId := Word(Subsystem and $FFFF);
  end
  else
    Identity.FunctionType := FunctionTypeModem;
end;

function VendorName(VendorId: Word): PChar;
begin
  case VendorId of
    VendorRealtek: Result := 'Realtek';
    VendorIntel: Result := 'Intel';
    VendorAmd: Result := 'AMD';
    VendorNvidia: Result := 'NVIDIA';
    VendorQemu: Result := 'QEMU';
    $1106: Result := 'VIA';
    $14F1: Result := 'Conexant';
    $1102: Result := 'Creative';
    $111D, $8384: Result := 'IDT';
    $11D4: Result := 'Analog Devices';
    $1013: Result := 'Cirrus Logic';
  else
    Result := nil;
  end;
end;

procedure FormatCodecName(constref Identity: TSubFunctionIdentity; Name: PChar; Capacity: PtrUInt);
var
  Index: LongInt;
  Id: LongWord;
  Vendor: PChar;
begin
  Name[0] := #0;
  Id := (LongWord(Identity.VendorId) shl 16) or Identity.DeviceId;
  Vendor := VendorName(Identity.VendorId);
  if Vendor <> nil then
  begin
    AppendText(Name, Capacity, Vendor);
    AppendText(Name, Capacity, ' ');
  end;
  for Index := 0 to High(CodecNames) do
    if CodecNames[Index].Id = Id then
    begin
      AppendText(Name, Capacity, CodecNames[Index].Name);
      Exit;
    end;
  if CodecIsDisplayAudio(Identity.VendorId, Identity.DeviceId) then
  begin
    AppendText(Name, Capacity, 'HDMI/DP audio');
    Exit;
  end;
  AppendText(Name, Capacity, 'HD Audio codec ');
  AppendHexText(Name, Capacity, Identity.VendorId, 4);
  AppendText(Name, Capacity, ':');
  AppendHexText(Name, Capacity, Identity.DeviceId, 4);
end;

function CodecIsDisplayAudio(VendorId, DeviceId: Word): Boolean;
begin
  case VendorId of
    VendorIntel: Result := ((DeviceId >= $2800) and (DeviceId <= $28FF)) or (DeviceId = $0054) or (DeviceId = $29FB);
    VendorAmd: Result := (DeviceId = $AA01) or (DeviceId = $793C) or (DeviceId = $7919) or (DeviceId = $791A);
    { Every NVIDIA codec is a GPU's HDMI and DisplayPort audio. }
    VendorNvidia: Result := True;
  else
    Result := False;
  end;
end;

end.
