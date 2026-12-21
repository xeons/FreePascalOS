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

{ HCI packets, ACL reassembly, the USB streams and the SMP functions. }
unit BluetoothTest.Core;

{$mode objfpc}
{$H+}

interface

procedure TestHciPackets;
procedure TestAclReassembly;
procedure TestUsbStreams;
procedure TestSmpCrypto;

implementation

uses
  SysUtils,
  TestChecks,
  Bluetooth.Definitions,
  Bluetooth.Packets,
  Bluetooth.AclReassembly,
  Bluetooth.SmpCrypto,
  Drivers.BluetoothUsbFrames;

procedure TestHciPackets;
var
  Buffer: array[0..299] of Byte;
  Parameters: array[0..7] of Byte;
  Length: LongWord;
  Event: TByteArray;
  Code: Byte;
  EventParameters: PByte;
  EventLength: LongWord;
  CommandResult: TCommandResult;
  Header: TAclHeader;
  Writer: TPacketWriter;
  Reader: TPacketReader;
  Address: TBluetoothAddress;
begin
  Length := BuildHciCommand(@Buffer[0], SizeOf(Buffer), OpReset, nil, 0);
  CheckBytes(@Buffer[0], Length, '030c00', 'HCI Reset command');
  Parameters[0] := $33;
  Parameters[1] := $8B;
  Parameters[2] := $9E;
  Parameters[3] := 8;
  Parameters[4] := 0;
  Length := BuildHciCommand(@Buffer[0], SizeOf(Buffer), OpInquiry, @Parameters[0], 5);
  CheckBytes(@Buffer[0], Length, '010405338b9e0800', 'HCI Inquiry command (GIAC, 10.24 s)');
  Check(BuildHciCommand(@Buffer[0], 4, OpInquiry, @Parameters[0], 5) = 0, 'a command that does not fit is refused');

  { Command Complete of Read BD_ADDR: credits 1, opcode 1009h, status 0, address. }
  Event := HexToBytes('0e0a01091000665544332211');
  Check(ParseHciEvent(@Event[0], System.Length(Event), Code, EventParameters, EventLength), 'Command Complete parses');
  Check(ParseCommandResult(Code, EventParameters, EventLength, CommandResult), 'its result parses');
  Check((CommandResult.Opcode = OpReadBdAddr) and (CommandResult.Credits = 1) and (CommandResult.Status = 0) and
    (CommandResult.ParameterLength = 7), 'Read BD_ADDR result: opcode, credits, status, length');
  StartReader(Reader, CommandResult.Parameters + 1, 6);
  TakeAddress(Reader, Address);
  Check((Address[0] = $66) and (Address[5] = $11), 'the address comes least significant octet first');

  Event := HexToBytes('0f04000105040b');
  Check(ParseHciEvent(@Event[0], System.Length(Event), Code, EventParameters, EventLength) and
    ParseCommandResult(Code, EventParameters, EventLength, CommandResult) and CommandResult.IsStatus and
    (CommandResult.Opcode = OpCreateConnection) and (CommandResult.Status = 0) and (CommandResult.Credits = 1),
    'Command Status of Create Connection');
  Event := HexToBytes('0e0501');
  Check(not ParseHciEvent(@Event[0], System.Length(Event), Code, EventParameters, EventLength),
    'an event shorter than its length is refused');
  Event := HexToBytes('0e020100');
  Check(ParseHciEvent(@Event[0], System.Length(Event), Code, EventParameters, EventLength) and
    not ParseCommandResult(Code, EventParameters, EventLength, CommandResult),
    'a Command Complete without an opcode is refused');

  WriteAclHeader(@Buffer[0], $0ABC, AclStartFlushable, 27);
  CheckBytes(@Buffer[0], 4, 'bc2a1b00', 'ACL header: handle, first flushable, length');
  Buffer[4] := 0;
  Check(not ParseAclHeader(@Buffer[0], 5, Header), 'an ACL packet shorter than its length is refused');
  FillChar(Buffer[4], 27, 1);
  Check(ParseAclHeader(@Buffer[0], 31, Header) and (Header.Handle = $0ABC) and (Header.Boundary = AclStartFlushable) and
    (Header.Length = 27), 'ACL header parses');

  StartWriter(Writer, @Buffer[0], 6);
  PutWord(Writer, $1234);
  PutLongWord(Writer, $89ABCDEF);
  Check(not Writer.Failed and (Writer.Length = 6), 'writer: little endian words');
  CheckBytes(@Buffer[0], 6, '3412efcdab89', 'writer bytes');
  PutByte(Writer, 1);
  Check(Writer.Failed, 'writer: past the end fails');
  StartReader(Reader, @Buffer[0], 6);
  Check((TakeWord(Reader) = $1234) and (TakeLongWord(Reader) = $89ABCDEF) and not Reader.Failed, 'reader reads back');
  TakeByte(Reader);
  Check(Reader.Failed, 'reader: past the end fails');
end;

procedure TestAclReassembly;
var
  Storage: array[0..63] of Byte;
  Reassembly: TL2capReassembly;
  Packet: TByteArray;
  Outcome: TReassemblyOutcome;
  FragmentLength, Offset: LongWord;
  Boundary: Byte;
  Pieces: Integer;
begin
  StartReassembly(Reassembly, @Storage[0], SizeOf(Storage));
  { An L2CAP packet of 10 bytes of payload on channel 0040h, in three
    fragments, the header itself split. }
  Packet := HexToBytes('0a004000' + '00112233445566778899');
  Outcome := AddAclFragment(Reassembly, AclStartFlushable, @Packet[0], 1);
  Check(Outcome = ReassemblyIncomplete, 'reassembly: one byte of the header');
  Outcome := AddAclFragment(Reassembly, AclContinuing, @Packet[1], 6);
  Check(Outcome = ReassemblyIncomplete, 'reassembly: header complete, payload not');
  Outcome := AddAclFragment(Reassembly, AclContinuing, @Packet[7], 7);
  Check((Outcome = ReassemblyComplete) and (Reassembly.Received = 14), 'reassembly: complete');
  CheckBytes(Reassembly.Buffer, 14, '0a00400000112233445566778899', 'reassembled bytes');

  Outcome := AddAclFragment(Reassembly, AclContinuing, @Packet[0], 4);
  Check((Outcome = ReassemblyDropped) and (Reassembly.Dropped = 1), 'a continuation without a start is dropped');

  AddAclFragment(Reassembly, AclStartFlushable, @Packet[0], 6);
  Outcome := AddAclFragment(Reassembly, AclStartNotFlushable, @Packet[0], 6);
  Check((Outcome = ReassemblyRestarted) and (Reassembly.Dropped = 2), 'a start drops the half packet before it');
  Outcome := AddAclFragment(Reassembly, AclContinuing, @Packet[6], 8);
  Check(Outcome = ReassemblyComplete, 'and the new one completes');

  Packet := HexToBytes('ff004000');
  Outcome := AddAclFragment(Reassembly, AclStartFlushable, @Packet[0], 4);
  Check(Outcome = ReassemblyDropped, 'a packet larger than the buffer is dropped');

  Packet := HexToBytes('02004000aabbcc');
  Outcome := AddAclFragment(Reassembly, AclStartFlushable, @Packet[0], 7);
  Check(Outcome = ReassemblyDropped, 'a fragment past the length is dropped');

  Pieces := 0;
  Offset := 0;
  repeat
    CutAclFragment(2500, Offset, 1021, AclStartFlushable, FragmentLength, Boundary);
    if FragmentLength = 0 then
      Break;
    if Offset = 0 then
      Check(Boundary = AclStartFlushable, 'fragmenting: the first is a start')
    else
      Check(Boundary = AclContinuing, 'fragmenting: the rest continue');
    Inc(Offset, FragmentLength);
    Inc(Pieces);
  until False;
  Check((Pieces = 3) and (Offset = 2500), 'fragmenting 2500 bytes into 1021-byte buffers: three fragments');
end;

var
  DeliveredCount: Integer;
  DeliveredLengths: array[0..7] of LongWord;
  DeliveredFirst: array[0..7] of Byte;

procedure RecordPacket(Context: Pointer; Kind: THciStreamKind; Packet: PByte; Length: LongWord);
begin
  if DeliveredCount < 8 then
  begin
    DeliveredLengths[DeliveredCount] := Length;
    DeliveredFirst[DeliveredCount] := Packet[0];
  end;
  Inc(DeliveredCount);
end;

procedure TestUsbStreams;
var
  Stream: THciStream;
  Data: TByteArray;
  Big: array[0..2999] of Byte;
begin
  StartHciStream(Stream, HciStreamEvents);
  DeliveredCount := 0;
  { A 20-byte event (code 2Fh, 18 bytes) in 16-byte interrupt packets. }
  Data := HexToBytes('2f12000102030405060708090a0b0c0d0e0f1011');
  FeedHciStream(Stream, @Data[0], 16, @RecordPacket, nil);
  Check(DeliveredCount = 0, 'events: half an event is held');
  FeedHciStream(Stream, @Data[16], 4, @RecordPacket, nil);
  Check((DeliveredCount = 1) and (DeliveredLengths[0] = 20) and (DeliveredFirst[0] = $2F), 'events: whole event');

  StartHciStream(Stream, HciStreamAcl);
  DeliveredCount := 0;
  { Two ACL packets in one transfer, the second cut in two. }
  Data := HexToBytes('01200200aabb' + '01200300ccddee');
  FeedHciStream(Stream, @Data[0], 9, @RecordPacket, nil);
  Check((DeliveredCount = 1) and (DeliveredLengths[0] = 6), 'ACL: the first of two packets in a transfer');
  FeedHciStream(Stream, @Data[9], 4, @RecordPacket, nil);
  Check((DeliveredCount = 2) and (DeliveredLengths[1] = 7), 'ACL: the second, finished by the next transfer');

  FillChar(Big, SizeOf(Big), 0);
  Big[0] := $01;
  Big[1] := $20;
  Big[2] := 2900 and $FF;
  Big[3] := 2900 shr 8;
  FeedHciStream(Stream, @Big[0], SizeOf(Big), @RecordPacket, nil);
  Check((Stream.Dropped = 1) and (DeliveredCount = 2), 'ACL: a packet longer than the buffer is dropped');
  Data := HexToBytes('01200100ff');
  FeedHciStream(Stream, @Data[0], 5, @RecordPacket, nil);
  Check(DeliveredCount = 3, 'ACL: the stream goes on after a drop');
end;

{ A value the specification prints most significant octet first, as
  SMP carries it (least significant first). }
function FromSpec(const Hex: string): TByteArray;
var
  Bytes: TByteArray;
  Index: Integer;
begin
  Bytes := HexToBytes(StringReplace(Hex, ' ', '', [rfReplaceAll]));
  Result := nil;
  SetLength(Result, Length(Bytes));
  for Index := 0 to High(Bytes) do
    Result[Index] := Bytes[High(Bytes) - Index];
end;

function SpecText(Bytes: PByte; Count: Integer): string;
var
  Index: Integer;
begin
  Result := '';
  for Index := Count - 1 downto 0 do
    Result := Result + IntToHex(Bytes[Index], 2).ToLower;
end;

procedure CheckSpec(Bytes: PByte; Count: Integer; const Expected, Name: string);
begin
  Check(SpecText(Bytes, Count) = StringReplace(Expected, ' ', '', [rfReplaceAll]),
    Name + ' (' + SpecText(Bytes, Count) + ')');
end;

function Block(const Hex: string): TSmpBlock;
var
  Bytes: TByteArray;
begin
  Bytes := FromSpec(Hex);
  Move(Bytes[0], Result[0], 16);
end;

procedure TestSmpCrypto;
var
  Key, Random, Confirm, MacKey, LongTermKey, Check6: TSmpBlock;
  Request, Response, Initiator, Responder, U, V, W, A1, A2, IoCap, Prand, Address: TByteArray;
  Hash: array[0..2] of Byte;
begin
  { c1 (Vol 3 Part H 2.2.3's example). }
  FillChar(Key, SizeOf(Key), 0);
  Random := Block('5783D52156AD6F0E6388274EC6702EE0');
  Request := FromSpec('07071000000101');
  Response := FromSpec('05000800000302');
  Initiator := FromSpec('A1A2A3A4A5A6');
  Responder := FromSpec('B1B2B3B4B5B6');
  SmpC1(Key, Random, @Request[0], @Response[0], 1, @Initiator[0], 0, @Responder[0], Confirm);
  CheckSpec(@Confirm[0], 16, '1e1e3fef878988ead2a74dc5bef13b86', 'SMP c1');
  { s1 (2.2.4's example). }
  SmpS1(Key, Block('000F0E0D0C0B0A091122334455667788'), Block('010203040506070899AABBCCDDEEFF00'), Confirm);
  CheckSpec(@Confirm[0], 16, '9a1fe1f0e8b0f49b5b4216ae796da062', 'SMP s1');

  { Appendix D. }
  U := FromSpec('20b003d2 f297be2c 5e2c83a7 e9f9a5b9 eff49111 acf4fddb cc030148 0e359de6');
  V := FromSpec('55188b3d 32f6bb9a 900afcfb eed4e72a 59cb9ac2 f19d7cfb 6b4fdd49 f47fc5fd');
  SmpF4(@U[0], @V[0], Block('d5cb8454 d177733e ffffb2ec 712baeab'), 0, Confirm);
  CheckSpec(@Confirm[0], 16, 'f2c916f107a9bd1cf1eda1bea974872d', 'SMP f4 (D.2)');

  W := FromSpec('ec0234a3 57c8ad05 341010a6 0a397d9b 99796b13 b4f866f1 868d34f3 73bfa698');
  A1 := FromSpec('00561237 37bfce');
  A2 := FromSpec('00a71370 2dcfc1');
  SmpF5(@W[0], Block('d5cb8454 d177733e ffffb2ec 712baeab'), Block('a6e8e7cc 25a75f6e 216583f7 ff3dc4cf'),
    @A1[0], @A2[0], MacKey, LongTermKey);
  CheckSpec(@MacKey[0], 16, '2965f176a1084a02fd3f6a20ce636e20', 'SMP f5 MacKey (D.3)');
  CheckSpec(@LongTermKey[0], 16, '6986791169d7cd23980522b594750a38', 'SMP f5 LTK (D.3)');

  IoCap := FromSpec('010102');
  SmpF6(Block('2965f176 a1084a02 fd3f6a20 ce636e20'), Block('d5cb8454 d177733e ffffb2ec 712baeab'),
    Block('a6e8e7cc 25a75f6e 216583f7 ff3dc4cf'), Block('12a3343b b453bb54 08da42d2 0c2d0fc8'), @IoCap[0],
    @A1[0], @A2[0], Check6);
  CheckSpec(@Check6[0], 16, 'e3c473989cd0e8c5d26c0b09da958f61', 'SMP f6 (D.4)');

  Check(SmpG2(@U[0], @V[0], Block('d5cb8454 d177733e ffffb2ec 712baeab'),
    Block('a6e8e7cc 25a75f6e 216583f7 ff3dc4cf')) = ($2f9ed5ba mod 1000000), 'SMP g2 (D.5)');

  Prand := FromSpec('708194');
  SmpAh(Block('ec0234a3 57c8ad05 341010a6 0a397d9b'), @Prand[0], @Hash[0]);
  CheckSpec(@Hash[0], 3, '0dfbaa', 'SMP ah (D.7)');
  { The resolvable private address 708194:0dfbaa resolves with that key,
    and not with another. }
  Address := FromSpec('708194 0dfbaa');
  Check(ResolvesPrivateAddress(Block('ec0234a3 57c8ad05 341010a6 0a397d9b'), @Address[0]),
    'a resolvable private address resolves with its key');
  Check(not ResolvesPrivateAddress(Block('ec0234a3 57c8ad05 341010a6 0a397d9c'), @Address[0]),
    'and not with another key');
end;

end.
