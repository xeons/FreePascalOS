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
  The SCO side of a USB Bluetooth controller as btusb drives it: the
  isochronous interface's alternate setting for the links up
  (btusb_work: CVSD with 16-bit samples alternate 2, 4 or 5 for one,
  two or three links, 8-bit samples the link count; transparent data
  alternate 6 if the interface has it, else 3 for Realtek parts with an
  SCO MTU of 72 or more, else 1; no link alternate 0), its endpoints
  in the configuration descriptor (the first isochronous IN and OUT of
  the setting, __set_isoc_interface), SCO packets put together from
  the IN stream (btusb_recv_isoc: the 3-byte header, then its length;
  a header whose handle is no link's drops the rest of the transfer)
  and the frames an outgoing packet goes in (__fill_isoc_descriptor:
  pieces of the endpoint's size, at most ten; with alternate 6, six or
  seven empty frames in turn before the packet, so one goes every
  7.5 ms, __fill_isoc_descriptor_msbc).

  Pure: Drivers.BluetoothUsb uses it.
}
unit Drivers.BluetoothUsbIsochronous;

{$mode objfpc}
{$pointermath on}

interface

const
  ScoHeaderLength = 3;
  MaximumScoPacket = 255 + ScoHeaderLength;
  { BTUSB_MAX_ISOC_FRAMES. }
  MaximumIsochronousFrames = 10;
  MaximumScoHandles = 4;
  AirModeCvsd = $02;
  AirModeTransparent = $03;

type
  TScoEndpoints = record
    InAddress: Byte;
    InRawPacket: Word;
    InInterval: Byte;
    OutAddress: Byte;
    OutRawPacket: Word;
    OutInterval: Byte;
  end;

  TScoReassembly = record
    Packet: array[0..MaximumScoPacket - 1] of Byte;
    Have: LongWord;
    Expect: LongWord;
    InPacket: Boolean;
  end;

  TScoHandles = record
    Count: Integer;
    Handles: array[0..MaximumScoHandles - 1] of Word;
  end;

  TScoDeliver = procedure(Context: Pointer; Packet: PByte; Length: LongWord);

  { The USB frames of one outgoing packet: Count lengths (0 for an
    empty frame), the bytes taken from the packet in order. }
  TScoFrames = record
    Count: Integer;
    Lengths: array[0..MaximumIsochronousFrames + 7] of Word;
  end;

{ btusb_work's choice. AirMode 0 (a link went away) gives alternate 0
  as long as links are left, as in Linux. }
function ScoAlternateFor(LinkCount: Integer; AirMode: Byte; VoiceSetting: Word; HasAlternate6,
  HasAlternate3: Boolean; ScoMtu: LongWord; UseAlternate3ForWbs: Boolean): Integer;
{ Whether the configuration descriptor has alternate setting Alternate
  of interface InterfaceNumber. }
function HasScoAlternate(Configuration: PByte; Length: LongWord; InterfaceNumber, Alternate: Byte): Boolean;
{ Its first isochronous IN and OUT endpoints; False if either is
  missing ("invalid SCO descriptors"). }
function FindScoEndpoints(Configuration: PByte; Length: LongWord; InterfaceNumber, Alternate: Byte;
  out Endpoints: TScoEndpoints): Boolean;
procedure ResetScoReassembly(out Reassembly: TScoReassembly);
function ScoHandleKnown(const Handles: TScoHandles; Handle: Word): Boolean;
{ Feeds the bytes of one isochronous frame; whole packets go to
  Deliver. False if a header named an unknown link (the rest dropped). }
function FeedScoReassembly(var Reassembly: TScoReassembly; const Handles: TScoHandles; Data: PByte;
  Count: LongWord; Deliver: TScoDeliver; Context: Pointer): Boolean;
{ The frames for an outgoing packet of Length bytes on an endpoint of
  MaximumPacket bytes. Alternate6Toggle is btusb's
  usb_alt6_packet_flow, kept between packets. }
procedure PlanScoFrames(IsAlternate6: Boolean; var Alternate6Toggle: Boolean; Length, MaximumPacket: LongWord;
  out Frames: TScoFrames);

implementation

const
  DescriptorInterface = 4;
  DescriptorEndpoint = 5;
  TransferIsochronous = 1;

function ScoAlternateFor(LinkCount: Integer; AirMode: Byte; VoiceSetting: Word; HasAlternate6,
  HasAlternate3: Boolean; ScoMtu: LongWord; UseAlternate3ForWbs: Boolean): Integer;
const
  SixteenBitAlternates: array[0..2] of Integer = (2, 4, 5);
var
  Index: Integer;
begin
  Result := 0;
  if LinkCount <= 0 then
    Exit;
  if AirMode = AirModeCvsd then
  begin
    if (VoiceSetting and $0020) <> 0 then
    begin
      Index := LinkCount - 1;
      if Index > 2 then
        Index := 2;
      Result := SixteenBitAlternates[Index];
    end
    else
      Result := LinkCount;
  end
  else if AirMode = AirModeTransparent then
  begin
    if HasAlternate6 then
      Result := 6
    else if HasAlternate3 and (ScoMtu >= 72) and UseAlternate3ForWbs then
      Result := 3
    else
      Result := 1;
  end;
end;

{ Walks the descriptors; Visit is told of each interface descriptor's
  number and setting and each endpoint descriptor after it. }
function FindSetting(Configuration: PByte; Length: LongWord; InterfaceNumber, Alternate: Byte;
  out Start, Finish: LongWord): Boolean;
var
  Position: LongWord;
  DescriptorLength: Byte;
begin
  Result := False;
  Start := 0;
  Finish := 0;
  Position := 0;
  while Position + 2 <= Length do
  begin
    DescriptorLength := Configuration[Position];
    if (DescriptorLength < 2) or (Position + DescriptorLength > Length) then
      Break;
    if Configuration[Position + 1] = DescriptorInterface then
    begin
      if Result then
      begin
        Finish := Position;
        Exit;
      end;
      if (DescriptorLength >= 9) and (Configuration[Position + 2] = InterfaceNumber) and
         (Configuration[Position + 3] = Alternate) then
      begin
        Result := True;
        Start := Position + DescriptorLength;
      end;
    end;
    Inc(Position, DescriptorLength);
  end;
  if Result then
    Finish := Position;
end;

function HasScoAlternate(Configuration: PByte; Length: LongWord; InterfaceNumber, Alternate: Byte): Boolean;
var
  Start, Finish: LongWord;
begin
  Result := FindSetting(Configuration, Length, InterfaceNumber, Alternate, Start, Finish);
end;

function FindScoEndpoints(Configuration: PByte; Length: LongWord; InterfaceNumber, Alternate: Byte;
  out Endpoints: TScoEndpoints): Boolean;
var
  Start, Finish, Position: LongWord;
  Address: Byte;
  HaveIn, HaveOut: Boolean;
begin
  Endpoints.InAddress := 0;
  Endpoints.InRawPacket := 0;
  Endpoints.InInterval := 0;
  Endpoints.OutAddress := 0;
  Endpoints.OutRawPacket := 0;
  Endpoints.OutInterval := 0;
  Result := False;
  if not FindSetting(Configuration, Length, InterfaceNumber, Alternate, Start, Finish) then
    Exit;
  HaveIn := False;
  HaveOut := False;
  Position := Start;
  while Position + 2 <= Finish do
  begin
    if Configuration[Position] < 2 then
      Break;
    if (Configuration[Position + 1] = DescriptorEndpoint) and (Configuration[Position] >= 7) and
       ((Configuration[Position + 3] and 3) = TransferIsochronous) then
    begin
      Address := Configuration[Position + 2];
      if ((Address and $80) <> 0) and not HaveIn then
      begin
        HaveIn := True;
        Endpoints.InAddress := Address;
        Endpoints.InRawPacket := Configuration[Position + 4] or (Word(Configuration[Position + 5]) shl 8);
        Endpoints.InInterval := Configuration[Position + 6];
      end
      else if ((Address and $80) = 0) and not HaveOut then
      begin
        HaveOut := True;
        Endpoints.OutAddress := Address;
        Endpoints.OutRawPacket := Configuration[Position + 4] or (Word(Configuration[Position + 5]) shl 8);
        Endpoints.OutInterval := Configuration[Position + 6];
      end;
    end;
    Inc(Position, Configuration[Position]);
  end;
  Result := HaveIn and HaveOut;
end;

procedure ResetScoReassembly(out Reassembly: TScoReassembly);
begin
  Reassembly.Have := 0;
  Reassembly.Expect := ScoHeaderLength;
  Reassembly.InPacket := False;
end;

function ScoHandleKnown(const Handles: TScoHandles; Handle: Word): Boolean;
var
  Index: Integer;
begin
  Result := False;
  for Index := 0 to Handles.Count - 1 do
    if Handles.Handles[Index] = (Handle and $0FFF) then
      Exit(True);
end;

function FeedScoReassembly(var Reassembly: TScoReassembly; const Handles: TScoHandles; Data: PByte;
  Count: LongWord; Deliver: TScoDeliver; Context: Pointer): Boolean;
var
  Part: LongWord;
  Index: LongWord;
begin
  Result := True;
  while Count > 0 do
  begin
    if not Reassembly.InPacket then
    begin
      Reassembly.InPacket := True;
      Reassembly.Have := 0;
      Reassembly.Expect := ScoHeaderLength;
    end;
    Part := Reassembly.Expect;
    if Part > Count then
      Part := Count;
    for Index := 1 to Part do
      Reassembly.Packet[Reassembly.Have + Index - 1] := Data[Index - 1];
    Inc(Reassembly.Have, Part);
    Dec(Reassembly.Expect, Part);
    Inc(Data, Part);
    Dec(Count, Part);
    if Reassembly.Have = ScoHeaderLength then
    begin
      Reassembly.Expect := Reassembly.Packet[2];
      if not ScoHandleKnown(Handles, Reassembly.Packet[0] or (Word(Reassembly.Packet[1]) shl 8)) then
      begin
        ResetScoReassembly(Reassembly);
        Exit(False);
      end;
    end;
    if Reassembly.Expect = 0 then
    begin
      Deliver(Context, @Reassembly.Packet[0], Reassembly.Have);
      ResetScoReassembly(Reassembly);
    end;
  end;
end;

procedure PlanScoFrames(IsAlternate6: Boolean; var Alternate6Toggle: Boolean; Length, MaximumPacket: LongWord;
  out Frames: TScoFrames);
var
  Empty, Index: Integer;
begin
  Frames.Count := 0;
  if IsAlternate6 then
  begin
    if Alternate6Toggle then
    begin
      Empty := 7;
      Alternate6Toggle := False;
    end
    else
    begin
      Empty := 6;
      Alternate6Toggle := True;
    end;
    for Index := 1 to Empty do
    begin
      Frames.Lengths[Frames.Count] := 0;
      Inc(Frames.Count);
    end;
    if (Length > 0) and (Frames.Count < MaximumIsochronousFrames) then
    begin
      Frames.Lengths[Frames.Count] := Length;
      Inc(Frames.Count);
    end;
    Exit;
  end;
  if MaximumPacket = 0 then
    Exit;
  while (Frames.Count < MaximumIsochronousFrames) and (Length >= MaximumPacket) do
  begin
    Frames.Lengths[Frames.Count] := MaximumPacket;
    Inc(Frames.Count);
    Dec(Length, MaximumPacket);
  end;
  if (Length > 0) and (Frames.Count < MaximumIsochronousFrames) then
  begin
    Frames.Lengths[Frames.Count] := Length;
    Inc(Frames.Count);
  end;
end;

end.
