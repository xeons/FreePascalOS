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
  The ELD (EDID-like data) of a monitor: what a display driver hands its
  audio function (Intel's AUD_EDID_DATA, AMD's azalia endpoint) and the
  HD Audio HDMI codec reads back, built from the monitor's EDID as
  Linux's drm_edid_to_eld does (drivers/gpu/drm/drm_edid.c,
  include/drm/drm_eld.h): version 2 (CEA-861-D), the CTA extension's
  revision, the monitor's name (its FCh descriptor, 13 characters at
  most), manufacturer and product, up to 15 short audio descriptors from
  the CTA audio data blocks, the speaker allocation, the connection type
  (HDMI or DisplayPort) and "supports AI" from the HDMI vendor block.
  The port id and HDCP fields are the display driver's. Plain Pascal
  (tools/HdAudioTest).
}
unit Graphics.Eld;

{$mode objfpc}
{$pointermath on}

interface

const
  MaximumEldBytes = 128;
  EldVersionOffset = 0;
  EldBaselineLengthOffset = 2;
  EldEdidVersionAndNameLengthOffset = 4;
  EldSadCountAndConnectionOffset = 5;
  EldSpeakerOffset = 7;
  EldManufacturerOffset = 16;
  EldProductOffset = 18;
  EldMonitorNameOffset = 20;
  EldVersionCea861D = 2 shl 3;
  EldConnectionDisplayPort = 1 shl 2;
  EldSupportsAi = 1 shl 1;
  EldHeaderBytes = 4;
  MaximumShortAudioDescriptors = 15;

type
  PEld = ^TEld;
  TEld = record
    Bytes: array[0..MaximumEldBytes - 1] of Byte;
    { The whole ELD: header and baseline block, 0 if none. }
    Length: LongWord;
  end;

{ The ELD of the monitor with Edid (EdidBytes, the base block and its
  extensions); False (Eld.Length 0) if the EDID is too short or says no
  audio (no CTA extension with an audio block). }
function BuildEld(Edid: PByte; EdidBytes: LongWord; DisplayPort: Boolean; out Eld: TEld): Boolean;
function EldMonitorNameLength(constref Eld: TEld): LongWord;
function EldSadCount(constref Eld: TEld): LongWord;
{ The ELD's monitor name (Name holds Capacity characters). }
procedure EldMonitorName(constref Eld: TEld; Name: PChar; Capacity: PtrUInt);

implementation

uses
  Runtime.Memory;

const
  EdidBlockBytes = 128;
  CtaExtensionTag = $02;
  DescriptorMonitorName = $FC;
  DataBlockAudio = 1;
  DataBlockVendor = 3;
  DataBlockSpeaker = 4;
  HdmiOui = $000C03;

{ The monitor name descriptor's text, its length (to 13, ended by 0Ah). }
function CopyMonitorName(Edid: PByte; Target: PByte): LongWord;
var
  Descriptor: LongWord;
  Base: PByte;
begin
  Result := 0;
  for Descriptor := 0 to 3 do
  begin
    Base := Edid + 54 + Descriptor * 18;
    if (Base[0] <> 0) or (Base[1] <> 0) or (Base[3] <> DescriptorMonitorName) then
      Continue;
    while (Result < 13) and (Base[5 + Result] <> $0A) do
    begin
      Target[Result] := Base[5 + Result];
      Inc(Result);
    end;
    Exit;
  end;
end;

function BuildEld(Edid: PByte; EdidBytes: LongWord; DisplayPort: Boolean; out Eld: TEld): Boolean;
var
  NameLength: LongWord;
  SadCount: LongWord;
  Count: LongWord;
  Extension: LongWord;
  Block: PByte;
  Position: LongWord;
  DataEnd: LongWord;
  Tag: LongWord;
  PayloadLength: LongWord;
  HasAudio: Boolean;
  CtaRevision: LongWord;
begin
  ZeroMemory(@Eld, SizeOf(Eld));
  Result := False;
  if (Edid = nil) or (EdidBytes < EdidBlockBytes) then
    Exit;
  NameLength := CopyMonitorName(Edid, @Eld.Bytes[EldMonitorNameOffset]);
  Eld.Bytes[EldVersionOffset] := EldVersionCea861D;
  Eld.Bytes[EldManufacturerOffset] := Edid[8];
  Eld.Bytes[EldManufacturerOffset + 1] := Edid[9];
  Eld.Bytes[EldProductOffset] := Edid[10];
  Eld.Bytes[EldProductOffset + 1] := Edid[11];
  SadCount := 0;
  HasAudio := False;
  CtaRevision := 0;
  Extension := 1;
  while (Extension <= Edid[126]) and ((Extension + 1) * EdidBlockBytes <= EdidBytes) do
  begin
    Block := Edid + Extension * EdidBlockBytes;
    Inc(Extension);
    if Block[0] <> CtaExtensionTag then
      Continue;
    if CtaRevision = 0 then
      CtaRevision := Block[1];
    { Data blocks from byte 4 to the detailed timings' offset. }
    DataEnd := Block[2];
    if (DataEnd < 4) or (DataEnd > EdidBlockBytes - 1) then
      Continue;
    Position := 4;
    while Position < DataEnd do
    begin
      Tag := Block[Position] shr 5;
      PayloadLength := Block[Position] and $1F;
      if Position + 1 + PayloadLength > DataEnd then
        Break;
      case Tag of
        DataBlockAudio:
          begin
            HasAudio := True;
            Count := PayloadLength div 3;
            if Count > MaximumShortAudioDescriptors - SadCount then
              Count := MaximumShortAudioDescriptors - SadCount;
            if Count > 0 then
              CopyMemory(@Eld.Bytes[EldMonitorNameOffset + NameLength + 3 * SadCount], Block + Position + 1, Count * 3);
            Inc(SadCount, Count);
          end;
        DataBlockSpeaker:
          if PayloadLength >= 1 then
            Eld.Bytes[EldSpeakerOffset] := Block[Position + 1];
        DataBlockVendor:
          if (PayloadLength >= 3) and ((LongWord(Block[Position + 1]) or (LongWord(Block[Position + 2]) shl 8) or
             (LongWord(Block[Position + 3]) shl 16)) = HdmiOui) then
            if (PayloadLength >= 6) and ((Block[Position + 6] and $80) <> 0) then
              Eld.Bytes[EldSadCountAndConnectionOffset] := Eld.Bytes[EldSadCountAndConnectionOffset] or EldSupportsAi;
      end;
      Inc(Position, 1 + PayloadLength);
    end;
  end;
  Eld.Bytes[EldEdidVersionAndNameLengthOffset] := Byte(((CtaRevision and 7) shl 5) or NameLength);
  Eld.Bytes[EldSadCountAndConnectionOffset] := Eld.Bytes[EldSadCountAndConnectionOffset] or Byte(SadCount shl 4);
  if DisplayPort then
    Eld.Bytes[EldSadCountAndConnectionOffset] := Eld.Bytes[EldSadCountAndConnectionOffset] or EldConnectionDisplayPort;
  { The baseline block's length in four-byte words. }
  Eld.Bytes[EldBaselineLengthOffset] :=
    Byte((EldMonitorNameOffset - EldHeaderBytes + NameLength + SadCount * 3 + 3) div 4);
  Eld.Length := EldHeaderBytes + LongWord(Eld.Bytes[EldBaselineLengthOffset]) * 4;
  Result := HasAudio;
  if not Result then
    Eld.Length := 0;
end;

function EldMonitorNameLength(constref Eld: TEld): LongWord;
begin
  Result := Eld.Bytes[EldEdidVersionAndNameLengthOffset] and $1F;
end;

function EldSadCount(constref Eld: TEld): LongWord;
begin
  Result := Eld.Bytes[EldSadCountAndConnectionOffset] shr 4;
end;

procedure EldMonitorName(constref Eld: TEld; Name: PChar; Capacity: PtrUInt);
var
  Index: LongWord;
begin
  if Capacity = 0 then
    Exit;
  Index := 0;
  while (Index < EldMonitorNameLength(Eld)) and (Index + 1 < Capacity) do
  begin
    Name[Index] := Char(Eld.Bytes[EldMonitorNameOffset + Index]);
    Inc(Index);
  end;
  Name[Index] := #0;
end;

end.
