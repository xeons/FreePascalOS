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
  A played ME for MeiTest: the host and ME control registers with the
  two circular buffers, the link reset (H_RST with H_IG: the ME resets
  its side and comes ready at once, raising an interrupt), and a
  firmware that answers the bus messages (start, capabilities,
  enumeration, properties, connect, disconnect, flow control) and
  the fixed address MKHI client's version query. It runs when the
  host sets H_IG, as the hardware interrupts the ME.
}

const
  Depth = 32;
  MkhiAddress = 7;
  DynamicAddress = 3;
  OtherAddress = 9;

type
  TPlayedMe = record
    HostFlags: LongWord;       { RST, RDY, IE, D0i3 IE as written }
    HostStatusBits: LongWord;  { IS, D0i3 IS }
    HostWrite, HostRead: Byte;
    HostBuffer: array[0..Depth - 1] of LongWord;
    MeWrite, MeRead: Byte;
    MeBuffer: array[0..Depth - 1] of LongWord;
    MeReady: Boolean;
    D0i3: LongWord;
    D0i3Supported: Boolean;
    Status1: LongWord;
    Dead: Boolean;
    Silent: Boolean;
    VersionMajor, VersionMinor: Byte;
    Granted: Byte;
    ClientMap: array[0..31] of Byte;
    { What the firmware saw. }
    Sent: array[0..63] of array[0..7] of LongWord;
    SentCount: Integer;
    LastCapabilities: Byte;
    LastEnumerateFlags: Byte;
    OsVersionSeen: Boolean;
    OsVersionInternal: Boolean;
    VersionBlocks: Integer;
    FlowCredits: Integer;
    StopSeen: Boolean;
    ResetCount: Integer;
    Unsupported: Boolean;
    { A flow control credit back after each client message; the first
      byte of each, in order. }
    GrantCredits: Boolean;
    ClientBytes: array[0..63] of Byte;
    ClientByteCount: Integer;
  end;

var
  Me: TPlayedMe;

procedure RaiseInterrupt;
begin
  Me.HostStatusBits := Me.HostStatusBits or MeiHostInterruptStatus;
end;

procedure PushWord(Value: LongWord);
begin
  Me.MeBuffer[Me.MeWrite mod Depth] := Value;
  Inc(Me.MeWrite);
end;

procedure Answer(MeAddress, HostAddress: Byte; const Data: array of Byte; Length: Integer);
var
  Index: Integer;
  Value: LongWord;
begin
  PushWord(MeiHeader(MeAddress, HostAddress, Length, True));
  Index := 0;
  while Index < Length do
  begin
    Value := 0;
    Move(Data[Index], Value, Min(4, Length - Index));
    PushWord(Value);
    Inc(Index, 4);
  end;
  RaiseInterrupt;
end;

procedure ClientProperties(Address: Byte; out Props: array of Byte);
begin
  FillChar(Props[0], 24, 0);
  if Address = MkhiAddress then
  begin
    Move(MkhiFixUuid, Props[0], 16);
    Props[18] := 1;               { fixed_address }
  end
  else
    Props[0] := Address;          { a uuid of its own }
  Props[16] := 1;                 { protocol_version }
  Props[17] := 1;                 { max_number_of_connections }
  Props[20] := $00; Props[21] := $02; { max_msg_length 512 }
end;

procedure BusMessage(Data: PByte; Length: Integer);
var
  Reply: array[0..63] of Byte;
  Props: array[0..23] of Byte;
begin
  FillChar(Reply, SizeOf(Reply), 0);
  if Me.Silent then
    Exit;
  case Data[0] of
    HbmHostStartRequest:
      begin
        Reply[0] := HbmHostStartAnswer;
        Reply[1] := Ord((Me.VersionMajor > Data[3]) or ((Me.VersionMajor = Data[3]) and (Me.VersionMinor >= Data[2])));
        if Me.Unsupported then
          Reply[1] := 0;
        Reply[2] := Me.VersionMinor;
        Reply[3] := Me.VersionMajor;
        Answer(0, 0, Reply, 4);
      end;
    HbmCapabilitiesRequest:
      begin
        Me.LastCapabilities := Data[1];
        Reply[0] := HbmCapabilitiesAnswer;
        Reply[1] := Data[1] and Me.Granted;
        Answer(0, 0, Reply, 4);
      end;
    HbmEnumerateRequest:
      begin
        Me.LastEnumerateFlags := Data[1];
        Reply[0] := HbmEnumerateAnswer;
        Move(Me.ClientMap, Reply[4], 32);
        Answer(0, 0, Reply, 36);
      end;
    HbmPropertiesRequest:
      begin
        Reply[0] := HbmPropertiesAnswer;
        Reply[1] := Data[1];
        ClientProperties(Data[1], Props);
        Move(Props, Reply[4], 24);
        Answer(0, 0, Reply, 28);
      end;
    HbmConnectRequest:
      begin
        Reply[0] := HbmConnectAnswer;
        Reply[1] := Data[1];
        Reply[2] := Data[2];
        Answer(0, 0, Reply, 4);
        { A credit for the host to write. }
        Reply[0] := HbmFlowControl;
        Answer(0, 0, Reply, 8);
      end;
    HbmDisconnectRequest:
      begin
        Reply[0] := HbmDisconnectAnswer;
        Reply[1] := Data[1];
        Reply[2] := Data[2];
        Answer(0, 0, Reply, 4);
      end;
    HbmFlowControl: Inc(Me.FlowCredits);
    HbmHostStopRequest:
      begin
        Me.StopSeen := True;
        Reply[0] := HbmHostStopAnswer;
        Answer(0, 0, Reply, 4);
      end;
  end;
end;

procedure ClientMessage(Header: LongWord; Data: PByte; Length: Integer);
var
  Reply: array[0..63] of Byte;
begin
  FillChar(Reply, SizeOf(Reply), 0);
  if (MeiHeaderMe(Header) <> MkhiAddress) and (Me.ClientByteCount <= High(Me.ClientBytes)) then
  begin
    Me.ClientBytes[Me.ClientByteCount] := Data[0];
    Inc(Me.ClientByteCount);
  end;
  if Me.GrantCredits and (MeiHeaderMe(Header) <> MkhiAddress) then
  begin
    Reply[0] := HbmFlowControl;
    Reply[1] := MeiHeaderMe(Header);
    Reply[2] := MeiHeaderHost(Header);
    Answer(0, 0, Reply, 8);
    Reply[0] := 0; Reply[1] := 0; Reply[2] := 0;
  end;
  if (MeiHeaderMe(Header) = MkhiAddress) and (Length = 4) and (Data[0] = $FF) and (Data[1] = $02) then
  begin
    Reply[0] := $FF;
    Reply[1] := $82;
    { Block 0: minor 0, major 4, platform 0, build 1316, hotfix 30. }
    Reply[4] := 0; Reply[5] := 0; Reply[6] := 4; Reply[7] := 0;
    Reply[8] := $24; Reply[9] := $05; Reply[10] := 30; Reply[11] := 0;
    { Block 1: 1.2.3.4 on platform 5. }
    Reply[12] := 2; Reply[14] := 1; Reply[15] := 5; Reply[16] := 4; Reply[18] := 3;
    Answer(MkhiAddress, 0, Reply, 4 + 8 * Me.VersionBlocks);
  end
  else if (MeiHeaderMe(Header) = MkhiAddress) and (Length = MkhiOsVersionBytes) and (Data[0] = $03) then
  begin
    Me.OsVersionSeen := (Data[1] = 6) and (Data[6] = $10) and (Data[8] = 8) and (Data[13] = 2);
    Me.OsVersionInternal := (Header and MeiHeaderInternal) <> 0;
  end
  else if (MeiHeaderMe(Header) = DynamicAddress) and (Me.FlowCredits > 0) then
  begin
    { An echo, reversed, as the answer to the read the host asked. }
    Dec(Me.FlowCredits);
    Reply[0] := Data[Length - 1];
    Reply[1] := Data[0];
    Answer(DynamicAddress, MeiHeaderHost(Header), Reply, 2);
  end;
end;

procedure ConsumeHostBuffer;
var
  Header, Length: LongWord;
  Words: array[0..15] of LongWord;
  Count, Index: Integer;
begin
  while Me.HostRead <> Me.HostWrite do
  begin
    Header := Me.HostBuffer[Me.HostRead mod Depth];
    Inc(Me.HostRead);
    Length := MeiHeaderLength(Header);
    Count := (Length + 3) div 4;
    for Index := 0 to Count - 1 do
    begin
      Words[Index] := Me.HostBuffer[Me.HostRead mod Depth];
      Inc(Me.HostRead);
    end;
    if Me.SentCount <= High(Me.Sent) then
    begin
      Me.Sent[Me.SentCount][0] := Header;
      for Index := 0 to Min(Count, 7) - 1 do
        Me.Sent[Me.SentCount][Index + 1] := Words[Index];
      Inc(Me.SentCount);
    end;
    if (MeiHeaderMe(Header) = 0) and (MeiHeaderHost(Header) = 0) then
      BusMessage(@Words[0], Length)
    else
      ClientMessage(Header, @Words[0], Length);
  end;
  { The host buffer is free again. }
  RaiseInterrupt;
end;

procedure InterruptMe;
begin
  if Me.Dead then
    Exit;
  if (Me.HostFlags and MeiHostReset) <> 0 then
  begin
    { The link reset: both buffers empty, the ME ready again. }
    Inc(Me.ResetCount);
    Me.HostWrite := 0; Me.HostRead := 0; Me.MeWrite := 0; Me.MeRead := 0;
    Me.MeReady := True;
    RaiseInterrupt;
    Exit;
  end;
  if Me.MeReady and ((Me.HostFlags and MeiHostReady) <> 0) and (Me.HostRead <> Me.HostWrite) then
    ConsumeHostBuffer;
end;

function PlayedRead(Context: Pointer; Offset: LongWord): LongWord;
begin
  case Offset of
    MeiHostStatus:
      Result := (LongWord(Depth) shl 24) or (LongWord(Me.HostWrite) shl 16) or (LongWord(Me.HostRead) shl 8) or
        Me.HostFlags or Me.HostStatusBits;
    MeiMeStatus:
      Result := (LongWord(Depth) shl 24) or (LongWord(Me.MeWrite) shl 16) or (LongWord(Me.MeRead) shl 8) or
        (LongWord(Ord(Me.MeReady)) * MeiMeReady);
    MeiMeBufferWindow:
      begin
        Result := Me.MeBuffer[Me.MeRead mod Depth];
        Inc(Me.MeRead);
      end;
    MeiD0i3Control: Result := Me.D0i3;
  else
    Result := 0;
  end;
end;

procedure PlayedWrite(Context: Pointer; Offset, Value: LongWord);
begin
  case Offset of
    MeiHostStatus:
      begin
        Me.HostStatusBits := Me.HostStatusBits and not (Value and MeiHostStatusMask);
        Me.HostFlags := Value and (MeiHostReset or MeiHostReady or MeiHostEnableMask);
        { H_RST takes H_RDY down. }
        if (Value and MeiHostReset) <> 0 then
          Me.HostFlags := Me.HostFlags and not LongWord(MeiHostReady);
        if (Value and MeiHostInterruptGenerate) <> 0 then
          InterruptMe;
      end;
    MeiHostBufferWindow:
      begin
        Me.HostBuffer[Me.HostWrite mod Depth] := Value;
        Inc(Me.HostWrite);
      end;
    MeiD0i3Control:
      begin
        if ((Me.D0i3 and MeiD0i3Entered) <> 0) and ((Value and MeiD0i3Entered) = 0) then
        begin
          { Leaving D0i3 takes a moment: in progress, then an interrupt. }
          Me.D0i3 := MeiD0i3InProgress;
          Me.HostStatusBits := Me.HostStatusBits or MeiD0i3InterruptStatus;
        end
        else
          Me.D0i3 := Value and (MeiD0i3Entered or MeiD0i3InterruptRequest);
      end;
  end;
end;

function PlayedConfig(Context: Pointer; Offset: LongWord; out Value: LongWord): LongInt;
begin
  Value := 0;
  if Offset = MeiFirmwareStatus1 then
    Value := Me.Status1;
  if Offset = MeiFirmwareStatus2 then
    Value := $00010000 + Offset;
  Result := 0;
end;

procedure ResetPlayedMe;
begin
  FillChar(Me, SizeOf(Me), 0);
  Me.VersionMajor := 2;
  Me.VersionMinor := 0;
  Me.VersionBlocks := 2;
  { Clients 3, 7 and 9. }
  Me.ClientMap[0] := (1 shl DynamicAddress) or (1 shl MkhiAddress);
  Me.ClientMap[1] := 1 shl (OtherAddress - 8);
end;
