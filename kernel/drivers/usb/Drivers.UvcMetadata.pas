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
  A UVC function's second stream: a video streaming interface of the
  function other than the one carrying the pictures, whose format is
  stream based (VS_FORMAT_STREAM_BASED, UVC 1.5 3.9.2.6) - metadata
  sent beside the video (UVC 1.5 cameras' per-frame metadata), or any
  other stream of the same function on an isochronous IN endpoint of
  its own. Both builds of the USB video driver find it the same way;
  the user-mode one streams it at the same time as the video, through
  a queue of its own (docs/architecture/driver-framework-user-mode-u2.md).

    - FindUvcMetadataStream: the interface, the alternate setting with
      the least bandwidth that has an isochronous IN endpoint, the
      endpoint and the bytes it moves an interval.
    - UvcMetadataPayloadArrived: counts a payload. Each has the UVC
      payload header (bHeaderLength, bmHeaderInfo: FID, EOF, ERR); a
      block is the payloads up to one with EOF, and the next block must
      toggle FID (a block that does not is counted out of step, as a
      lost end).

  Plain Pascal (make camera-test).
}
unit Drivers.UvcMetadata;

{$mode objfpc}
{$pointermath on}

interface

const
  UvcFormatStreamBased = $12;

type
  TUvcMetadataStream = record
    InterfaceNumber: Byte;
    Setting: Byte;
    Endpoint: Byte;
    RawMaximumPacket: Word;
    Interval: Byte;
    { The bytes the endpoint moves a service interval. }
    PacketBytes: LongWord;
  end;

  TUvcMetadataCounts = record
    Payloads: QWord;
    Bytes: QWord;
    Blocks: QWord;
    OutOfStep: QWord;
    Errors: QWord;
    Invalid: QWord;
    LastFid: Integer;
    InBlock: Boolean;
  end;

{ The second stream of the function whose control interface is
  ControlInterface and whose pictures go on VideoInterface. }
function FindUvcMetadataStream(Data: PByte; Length: LongWord; ControlInterface, VideoInterface: Byte;
  out Stream: TUvcMetadataStream): Boolean;
procedure ResetUvcMetadataCounts(out Counts: TUvcMetadataCounts);
procedure UvcMetadataPayloadArrived(var Counts: TUvcMetadataCounts; Data: PByte; Length: LongWord);

implementation

uses
  Runtime.Memory,
  Drivers.UsbFunctionInterfaces;

const
  DescriptorInterface = 4;
  DescriptorClassInterface = $24;
  ClassVideo = $0E;
  SubclassStreaming = $02;
  EndpointIsochronous = 1;
  HeaderFid = $01;
  HeaderEof = $02;
  HeaderError = $40;

function DescriptorIsWhole(Data: PByte; Length, Position: LongWord): Boolean;
begin
  Result := (Position + 2 <= Length) and (Data[Position] >= 2) and (Position + Data[Position] <= Length);
end;

{ InterfaceNumber is a video streaming interface whose setting 0 has a
  stream based format. }
function HasStreamBasedFormat(Data: PByte; Length: LongWord; InterfaceNumber: Byte): Boolean;
var
  Position: LongWord;
  Descriptor: PByte;
  Inside: Boolean;
begin
  Result := False;
  Inside := False;
  Position := 0;
  while DescriptorIsWhole(Data, Length, Position) do
  begin
    Descriptor := Data + Position;
    if (Descriptor[1] = DescriptorInterface) and (Descriptor[0] >= 9) then
      Inside := (Descriptor[2] = InterfaceNumber) and (Descriptor[3] = 0) and (Descriptor[5] = ClassVideo) and
        (Descriptor[6] = SubclassStreaming)
    else if Inside and (Descriptor[1] = DescriptorClassInterface) and (Descriptor[0] >= 3) and
            (Descriptor[2] = UvcFormatStreamBased) then
      Exit(True);
    Position := Position + Descriptor[0];
  end;
end;

function IntervalBytes(RawMaximumPacket: Word): LongWord;
begin
  Result := LongWord(RawMaximumPacket and $7FF) * (((RawMaximumPacket shr 11) and 3) + 1);
end;

function FindUvcMetadataStream(Data: PByte; Length: LongWord; ControlInterface, VideoInterface: Byte;
  out Stream: TUvcMetadataStream): Boolean;
var
  Interfaces: TUsbFunctionInterfaces;
  Index: Integer;
  Number: Byte;
  Settings: Integer;
  Setting: Integer;
  Endpoints: TUsbSettingEndpoints;
  Endpoint: Integer;
  Bytes: LongWord;
begin
  Result := False;
  FillMemory(@Stream, SizeOf(Stream), 0);
  if (Data = nil) or (Length < 9) then
    Exit;
  FindUsbFunctionInterfaces(Data, Length, ControlInterface, Interfaces);
  for Index := 0 to Interfaces.Count - 1 do
  begin
    Number := Interfaces.Numbers[Index];
    if (Number = ControlInterface) or (Number = VideoInterface) or not HasStreamBasedFormat(Data, Length, Number) then
      Continue;
    Settings := CountUsbSettings(Data, Length, Number);
    for Setting := 1 to Settings - 1 do
      if FindUsbSettingEndpoints(Data, Length, Number, Byte(Setting), Endpoints) then
        for Endpoint := 0 to Endpoints.Count - 1 do
          if ((Endpoints.Endpoints[Endpoint].Attributes and 3) = EndpointIsochronous) and
             ((Endpoints.Endpoints[Endpoint].Address and $80) <> 0) then
          begin
            Bytes := IntervalBytes(Endpoints.Endpoints[Endpoint].RawMaximumPacket);
            if (Bytes > 0) and (not Result or (Bytes < Stream.PacketBytes)) then
            begin
              Stream.InterfaceNumber := Number;
              Stream.Setting := Byte(Setting);
              Stream.Endpoint := Endpoints.Endpoints[Endpoint].Address;
              Stream.RawMaximumPacket := Endpoints.Endpoints[Endpoint].RawMaximumPacket;
              Stream.Interval := Endpoints.Endpoints[Endpoint].Interval;
              Stream.PacketBytes := Bytes;
              Result := True;
            end;
          end;
    if Result then
      Exit;
  end;
end;

procedure ResetUvcMetadataCounts(out Counts: TUvcMetadataCounts);
begin
  FillMemory(@Counts, SizeOf(Counts), 0);
  Counts.LastFid := -1;
end;

procedure UvcMetadataPayloadArrived(var Counts: TUvcMetadataCounts; Data: PByte; Length: LongWord);
var
  HeaderLength: Byte;
  Flags: Byte;
  Fid: Integer;
begin
  if (Data = nil) or (Length < 2) or (Data[0] < 2) or (Data[0] > Length) then
  begin
    Inc(Counts.Invalid);
    Exit;
  end;
  HeaderLength := Data[0];
  Flags := Data[1];
  Inc(Counts.Payloads);
  if (Flags and HeaderError) <> 0 then
  begin
    Inc(Counts.Errors);
    Exit;
  end;
  if Length = HeaderLength then
    Exit;
  Inc(Counts.Bytes, Length - HeaderLength);
  Fid := Flags and HeaderFid;
  if not Counts.InBlock then
  begin
    if (Counts.LastFid >= 0) and (Fid = Counts.LastFid) then
      Inc(Counts.OutOfStep);
    Counts.InBlock := True;
    Counts.LastFid := Fid;
  end;
  if (Flags and HeaderEof) <> 0 then
  begin
    Inc(Counts.Blocks);
    Counts.InBlock := False;
  end;
end;

end.
