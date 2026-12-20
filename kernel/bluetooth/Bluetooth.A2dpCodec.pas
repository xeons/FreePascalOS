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
  The data of A2DP streaming that needs no state: AVDTP's stream end
  point lists and service capabilities (AVDTP 1.3, section 8), SBC's
  codec information elements (A2DP 1.3, 4.3.2) and the choice of a
  configuration from what a sink can do, and the media packets (an RTP
  header, the SBC payload header, the frames).

  The mixer plays 48 kHz stereo, so we take 48 kHz (every sink must
  have it), joint stereo if the sink has it, 16 blocks, 8 subbands,
  loudness allocation and a bitpool of at most 53 (A2DP's high quality
  setting, 328 kbit/s). The host tests check this unit.
}
unit Bluetooth.A2dpCodec;

{$mode objfpc}
{$pointermath on}

interface

uses
  Bluetooth.Packets,
  Bluetooth.SbcFrames;

const
  AvdtpDiscover = $01;
  AvdtpGetCapabilities = $02;
  AvdtpSetConfiguration = $03;
  AvdtpGetConfiguration = $04;
  AvdtpReconfigure = $05;
  AvdtpOpen = $06;
  AvdtpStart = $07;
  AvdtpClose = $08;
  AvdtpSuspend = $09;
  AvdtpAbort = $0A;
  AvdtpSecurityControl = $0B;
  AvdtpGetAllCapabilities = $0C;
  AvdtpDelayReport = $0D;

  AvdtpCommand = 0;
  AvdtpGeneralReject = 1;
  AvdtpAccept = 2;
  AvdtpReject = 3;

  CapabilityMediaTransport = $01;
  CapabilityMediaCodec = $07;
  CapabilityDelayReporting = $08;

  MediaTypeAudio = $00;
  CodecSbc = $00;

  { Our source's stream end point. }
  OurStreamEndPoint = 1;
  PreferredBitpool = 53;
  RtpHeaderLength = 12;
  MediaHeaderLength = RtpHeaderLength + 1;

type
  TSbcCodecBytes = array[0..3] of Byte;

  TStreamEndPoint = record
    Identifier: Byte;
    InUse: Boolean;
    MediaType: Byte;
    IsSink: Boolean;
  end;

{ The stream end points of a Discover response's parameters. }
function ParseStreamEndPoints(Data: PByte; Length: LongWord; out Points: array of TStreamEndPoint): Integer;
{ The SBC codec information (4 bytes) in a list of service capabilities;
  False if there is no audio SBC codec capability. }
function FindSbcCapability(Data: PByte; Length: LongWord; out Codec: TSbcCodecBytes): Boolean;
{ Picks our configuration from what the sink can do. }
function ChooseSbcConfiguration(const Capability: TSbcCodecBytes; out Configuration: TSbcConfiguration;
  out Chosen: TSbcCodecBytes): Boolean;
{ A configuration the sink chose (one value per field); False if it is
  not one we can stream (not 48 kHz, or mono). }
function ReadSbcConfiguration(const Bytes: TSbcCodecBytes; out Configuration: TSbcConfiguration): Boolean;
{ What our source can do, as SBC codec information. }
procedure OurSbcCapability(out Bytes: TSbcCodecBytes);
{ Media transport and media codec capabilities (for Set Configuration
  and our Get Capabilities answer). }
procedure PutStreamCapabilities(var Writer: TPacketWriter; const Codec: TSbcCodecBytes; DelayReporting: Boolean);
{ The RTP and SBC payload headers of a media packet carrying Frames
  frames; Timestamp counts samples. }
procedure PutMediaHeader(var Writer: TPacketWriter; Sequence: Word; Timestamp: LongWord; Frames: Byte);
{ How many frames of FrameLength fit a media packet within Mtu (at most
  15). }
function FramesPerPacket(Mtu, FrameLength: LongWord): LongWord;

implementation

uses
  Runtime.Memory;

function ParseStreamEndPoints(Data: PByte; Length: LongWord; out Points: array of TStreamEndPoint): Integer;
var
  Offset: LongWord;
begin
  Result := 0;
  Offset := 0;
  while (Offset + 2 <= Length) and (Result <= High(Points)) do
  begin
    Points[Result].Identifier := Data[Offset] shr 2;
    Points[Result].InUse := (Data[Offset] and $02) <> 0;
    Points[Result].MediaType := Data[Offset + 1] shr 4;
    Points[Result].IsSink := (Data[Offset + 1] and $08) <> 0;
    Inc(Result);
    Inc(Offset, 2);
  end;
end;

function FindSbcCapability(Data: PByte; Length: LongWord; out Codec: TSbcCodecBytes): Boolean;
var
  Offset: LongWord;
  Category, CategoryLength: Byte;
begin
  Result := False;
  ZeroMemory(@Codec, SizeOf(Codec));
  Offset := 0;
  while Offset + 2 <= Length do
  begin
    Category := Data[Offset];
    CategoryLength := Data[Offset + 1];
    if Offset + 2 + CategoryLength > Length then
      Exit;
    if (Category = CapabilityMediaCodec) and (CategoryLength >= 6) and
       ((Data[Offset + 2] shr 4) = MediaTypeAudio) and (Data[Offset + 3] = CodecSbc) then
    begin
      Move(Data[Offset + 4], Codec[0], 4);
      Exit(True);
    end;
    Inc(Offset, 2 + CategoryLength);
  end;
end;

function ChooseSbcConfiguration(const Capability: TSbcCodecBytes; out Configuration: TSbcConfiguration;
  out Chosen: TSbcCodecBytes): Boolean;
var
  Minimum, Maximum: Byte;
begin
  Result := False;
  ZeroMemory(@Configuration, SizeOf(Configuration));
  ZeroMemory(@Chosen, SizeOf(Chosen));
  if (Capability[0] and $10) = 0 then
    Exit;
  Configuration.FrequencyIndex := 3;
  Chosen[0] := $10;
  if (Capability[0] and $01) <> 0 then
  begin
    Configuration.ChannelMode := SbcModeJointStereo;
    Chosen[0] := Chosen[0] or $01;
  end
  else if (Capability[0] and $02) <> 0 then
  begin
    Configuration.ChannelMode := SbcModeStereo;
    Chosen[0] := Chosen[0] or $02;
  end
  else if (Capability[0] and $04) <> 0 then
  begin
    Configuration.ChannelMode := SbcModeDualChannel;
    Chosen[0] := Chosen[0] or $04;
  end
  else
    Exit;
  if (Capability[1] and $10) <> 0 then
  begin
    Configuration.Blocks := 16;
    Chosen[1] := $10;
  end
  else if (Capability[1] and $20) <> 0 then
  begin
    Configuration.Blocks := 12;
    Chosen[1] := $20;
  end
  else if (Capability[1] and $40) <> 0 then
  begin
    Configuration.Blocks := 8;
    Chosen[1] := $40;
  end
  else if (Capability[1] and $80) <> 0 then
  begin
    Configuration.Blocks := 4;
    Chosen[1] := $80;
  end
  else
    Exit;
  if (Capability[1] and $04) <> 0 then
  begin
    Configuration.Subbands := 8;
    Chosen[1] := Chosen[1] or $04;
  end
  else if (Capability[1] and $08) <> 0 then
  begin
    Configuration.Subbands := 4;
    Chosen[1] := Chosen[1] or $08;
  end
  else
    Exit;
  if (Capability[1] and $01) <> 0 then
  begin
    Configuration.Allocation := SbcAllocationLoudness;
    Chosen[1] := Chosen[1] or $01;
  end
  else if (Capability[1] and $02) <> 0 then
  begin
    Configuration.Allocation := SbcAllocationSnr;
    Chosen[1] := Chosen[1] or $02;
  end
  else
    Exit;
  Minimum := Capability[2];
  Maximum := Capability[3];
  if Minimum < 2 then
    Minimum := 2;
  if Maximum < Minimum then
    Exit;
  Configuration.Bitpool := PreferredBitpool;
  if Configuration.Bitpool > Maximum then
    Configuration.Bitpool := Maximum;
  if Configuration.Bitpool < Minimum then
    Configuration.Bitpool := Minimum;
  { The bitpool's limit for the channel mode (16 per subband per
    channel for dual channel). }
  while (Configuration.Bitpool > Minimum) and not SbcConfigurationValid(Configuration) do
    Dec(Configuration.Bitpool);
  if not SbcConfigurationValid(Configuration) then
    Exit;
  Chosen[2] := Minimum;
  Chosen[3] := Configuration.Bitpool;
  Result := True;
end;

function ReadSbcConfiguration(const Bytes: TSbcCodecBytes; out Configuration: TSbcConfiguration): Boolean;
begin
  ZeroMemory(@Configuration, SizeOf(Configuration));
  Result := False;
  if Bytes[0] and $F0 <> $10 then
    Exit;
  Configuration.FrequencyIndex := 3;
  case Bytes[0] and $0F of
    $01: Configuration.ChannelMode := SbcModeJointStereo;
    $02: Configuration.ChannelMode := SbcModeStereo;
    $04: Configuration.ChannelMode := SbcModeDualChannel;
  else
    Exit;
  end;
  case Bytes[1] and $F0 of
    $10: Configuration.Blocks := 16;
    $20: Configuration.Blocks := 12;
    $40: Configuration.Blocks := 8;
    $80: Configuration.Blocks := 4;
  else
    Exit;
  end;
  case Bytes[1] and $0C of
    $04: Configuration.Subbands := 8;
    $08: Configuration.Subbands := 4;
  else
    Exit;
  end;
  case Bytes[1] and $03 of
    $01: Configuration.Allocation := SbcAllocationLoudness;
    $02: Configuration.Allocation := SbcAllocationSnr;
  else
    Exit;
  end;
  { The largest bitpool allowed is the one used. }
  Configuration.Bitpool := Bytes[3];
  if Configuration.Bitpool > PreferredBitpool then
    Configuration.Bitpool := PreferredBitpool;
  if Configuration.Bitpool < Bytes[2] then
    Configuration.Bitpool := Bytes[2];
  Result := SbcConfigurationValid(Configuration);
end;

procedure OurSbcCapability(out Bytes: TSbcCodecBytes);
begin
  { 48 kHz; joint stereo, stereo, dual channel; every block length,
    both subband counts and allocations; bitpool 2 to 53. }
  Bytes[0] := $10 or $07;
  Bytes[1] := $FF;
  Bytes[2] := 2;
  Bytes[3] := PreferredBitpool;
end;

procedure PutStreamCapabilities(var Writer: TPacketWriter; const Codec: TSbcCodecBytes; DelayReporting: Boolean);
begin
  PutByte(Writer, CapabilityMediaTransport);
  PutByte(Writer, 0);
  PutByte(Writer, CapabilityMediaCodec);
  PutByte(Writer, 6);
  PutByte(Writer, MediaTypeAudio shl 4);
  PutByte(Writer, CodecSbc);
  PutBytes(Writer, @Codec[0], 4);
  if DelayReporting then
  begin
    PutByte(Writer, CapabilityDelayReporting);
    PutByte(Writer, 0);
  end;
end;

procedure PutMediaHeader(var Writer: TPacketWriter; Sequence: Word; Timestamp: LongWord; Frames: Byte);
begin
  { Version 2, no padding, extension or contributors; payload type 96
    (dynamic). }
  PutByte(Writer, $80);
  PutByte(Writer, 96);
  PutWordBigEndian(Writer, Sequence);
  PutLongWordBigEndian(Writer, Timestamp);
  PutLongWordBigEndian(Writer, 1);
  PutByte(Writer, Frames and $0F);
end;

function FramesPerPacket(Mtu, FrameLength: LongWord): LongWord;
begin
  Result := 0;
  if (FrameLength = 0) or (Mtu <= MediaHeaderLength) then
    Exit;
  Result := (Mtu - MediaHeaderLength) div FrameLength;
  if Result > 15 then
    Result := 15;
end;

end.
