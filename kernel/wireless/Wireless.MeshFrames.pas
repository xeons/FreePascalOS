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
  Mesh data frames (802.11-2020 9.3.5, 9.2.4.7.3): Ethernet frames as
  QoS data frames with a Mesh Control field. To a peer: four addresses
  (ToDS and FromDS; address 1 the receiver, 2 the transmitter, 3 the
  mesh destination, 4 the mesh source). To a group: three (FromDS;
  address 1 the group, 2 the transmitter, 3 the mesh source). The QoS
  control's Mesh Control Present bit, then flags, the time to live and
  the mesh sequence number, then the LLC/SNAP header (RFC 1042).

  Pure: works on buffers the caller gives, so the host tests use it.
}
unit Wireless.MeshFrames;

{$mode objfpc}
{$pointermath on}

interface

uses
  Wireless.Definitions;

const
  MeshDefaultTimeToLive = 31;
  { QoS control: the Mesh Control field follows (bit 8). }
  QosMeshControlPresent = $0100;

type
  TMeshDataInfo = record
    Group: Boolean;
    Transmitter: TWirelessAddress;
    Destination: TWirelessAddress;
    Source: TWirelessAddress;
    TimeToLive: Byte;
    Sequence: LongWord;
    { Where the LLC/SNAP header starts. }
    PayloadOffset: Integer;
  end;

{ Builds a mesh data frame from an Ethernet frame: to Receiver (a peer;
  ignored for a group destination) from Transmitter. 0 if it does not
  fit. }
function EthernetToMeshData(Ethernet: PByte; EthernetLength: Integer; const Receiver, Transmitter: TWirelessAddress;
  TimeToLive: Byte; MeshSequence: LongWord; Frame: PByte; Sequence: Word): Integer;
{ Takes a mesh data frame apart; False if it is not one. }
function ParseMeshData(Frame: PByte; Length: Integer; out Info: TMeshDataInfo): Boolean;
{ The Ethernet frame (destination, source, type, payload) of a parsed
  mesh data frame into Ethernet (1514 bytes at least); 0 if it has no
  LLC/SNAP header. }
function MeshDataToEthernet(Frame: PByte; Length: Integer; const Info: TMeshDataInfo; Ethernet: PByte): Integer;

implementation

uses
  Runtime.Memory;

const
  RfcSnapHeader: array[0..5] of Byte = ($AA, $AA, $03, $00, $00, $00);

procedure PutWord(Bytes: PByte; Value: Word);
begin
  Bytes[0] := Value and $FF;
  Bytes[1] := Value shr 8;
end;

function EthernetToMeshData(Ethernet: PByte; EthernetLength: Integer; const Receiver, Transmitter: TWirelessAddress;
  TimeToLive: Byte; MeshSequence: LongWord; Frame: PByte; Sequence: Word): Integer;
var
  PayloadLength, Position: Integer;
  Group: Boolean;
begin
  Result := 0;
  if EthernetLength < 14 then
    Exit;
  PayloadLength := EthernetLength - 14;
  if 32 + 6 + LlcSnapBytes + PayloadLength > MaximumWirelessFrameBytes then
    Exit;
  Group := (Ethernet[0] and 1) <> 0;
  Frame[0] := FrameQosData;
  PutWord(Frame + 2, 0);
  if Group then
  begin
    Frame[1] := FrameFlagFromDs;
    CopyMemory(Frame + 4, Ethernet, 6);
    CopyMemory(Frame + 10, @Transmitter[0], 6);
    CopyMemory(Frame + 16, Ethernet + 6, 6);
    PutWord(Frame + 22, (Sequence and $0FFF) shl 4);
    Position := 24;
  end
  else
  begin
    Frame[1] := FrameFlagToDs or FrameFlagFromDs;
    CopyMemory(Frame + 4, @Receiver[0], 6);
    CopyMemory(Frame + 10, @Transmitter[0], 6);
    CopyMemory(Frame + 16, Ethernet, 6);
    PutWord(Frame + 22, (Sequence and $0FFF) shl 4);
    CopyMemory(Frame + 24, Ethernet + 6, 6);
    Position := 30;
  end;
  PutWord(Frame + Position, QosMeshControlPresent);
  Inc(Position, 2);
  Frame[Position] := 0;
  Frame[Position + 1] := TimeToLive;
  Frame[Position + 2] := MeshSequence and $FF;
  Frame[Position + 3] := (MeshSequence shr 8) and $FF;
  Frame[Position + 4] := (MeshSequence shr 16) and $FF;
  Frame[Position + 5] := MeshSequence shr 24;
  Inc(Position, 6);
  CopyMemory(Frame + Position, @RfcSnapHeader[0], 6);
  Frame[Position + 6] := Ethernet[12];
  Frame[Position + 7] := Ethernet[13];
  Inc(Position, LlcSnapBytes);
  if PayloadLength > 0 then
    CopyMemory(Frame + Position, Ethernet + 14, PayloadLength);
  Result := Position + PayloadLength;
end;

function ParseMeshData(Frame: PByte; Length: Integer; out Info: TMeshDataInfo): Boolean;
var
  Position, ExtensionBytes: Integer;
  Flags: Byte;
  Qos: Word;
begin
  Result := False;
  FillMemory(@Info, SizeOf(Info), 0);
  if (Length < 24) or (Frame[0] <> FrameQosData) then
    Exit;
  Flags := Frame[1] and (FrameFlagToDs or FrameFlagFromDs);
  CopyMemory(@Info.Transmitter[0], Frame + 10, 6);
  if Flags = FrameFlagToDs or FrameFlagFromDs then
  begin
    if Length < 32 then
      Exit;
    CopyMemory(@Info.Destination[0], Frame + 16, 6);
    CopyMemory(@Info.Source[0], Frame + 24, 6);
    Position := 30;
  end
  else if Flags = FrameFlagFromDs then
  begin
    if (Length < 26) or ((Frame[4] and 1) = 0) then
      Exit;
    Info.Group := True;
    CopyMemory(@Info.Destination[0], Frame + 4, 6);
    CopyMemory(@Info.Source[0], Frame + 16, 6);
    Position := 24;
  end
  else
    Exit;
  Qos := Frame[Position] or (Word(Frame[Position + 1]) shl 8);
  if (Qos and QosMeshControlPresent) = 0 then
    Exit;
  Inc(Position, 2);
  { HT control (the order bit). }
  if (Frame[1] and $80) <> 0 then
    Inc(Position, 4);
  if Position + 6 > Length then
    Exit;
  { Address extension mode: 1 adds one address, 2 two. }
  ExtensionBytes := (Frame[Position] and 3) * 6;
  Info.TimeToLive := Frame[Position + 1];
  Info.Sequence := Frame[Position + 2] or (LongWord(Frame[Position + 3]) shl 8) or
    (LongWord(Frame[Position + 4]) shl 16) or (LongWord(Frame[Position + 5]) shl 24);
  Inc(Position, 6 + ExtensionBytes);
  if Position > Length then
    Exit;
  Info.PayloadOffset := Position;
  Result := True;
end;

function MeshDataToEthernet(Frame: PByte; Length: Integer; const Info: TMeshDataInfo; Ethernet: PByte): Integer;
var
  PayloadLength: Integer;
begin
  Result := 0;
  PayloadLength := Length - Info.PayloadOffset - LlcSnapBytes;
  if (PayloadLength < 0) or (PayloadLength > 1500) or
    not MemoryIsEqual(Frame + Info.PayloadOffset, @RfcSnapHeader[0], 6) then
    Exit;
  CopyMemory(Ethernet, @Info.Destination[0], 6);
  CopyMemory(Ethernet + 6, @Info.Source[0], 6);
  Ethernet[12] := Frame[Info.PayloadOffset + 6];
  Ethernet[13] := Frame[Info.PayloadOffset + 7];
  if PayloadLength > 0 then
    CopyMemory(Ethernet + 14, Frame + Info.PayloadOffset + LlcSnapBytes, PayloadLength);
  Result := 14 + PayloadLength;
end;

end.
