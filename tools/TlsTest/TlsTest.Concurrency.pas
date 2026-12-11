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
  A reader and a writer on one connection at once, as HTTP/2 uses it:
  the main thread reads a stream of KeyUpdates that each ask for an
  answer while a second thread writes application data. The connection
  is put straight into the open state with known traffic secrets (no
  handshake), the server's records are sealed here with the matching
  keys, and what the client sent is opened again afterwards, moving to
  the next client secret after each KeyUpdate answer. Every record must
  open in order, the transport must never be entered by two threads at
  once, and every answer and every write must be there.
}
unit TlsTest.Concurrency;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

procedure TestConcurrentKeyUpdates;

implementation

uses
  SysUtils,
  Classes,
  TestChecks,
  Tls.CipherSuites,
  Tls.Client,
  Tls.Connections,
  Tls.Constants,
  Tls.Errors,
  Tls.KeySchedule,
  Tls.RecordProtection,
  Tls.Transport;

const
  KeyUpdateCount = 400;
  WriteCount = 3000;
  WriteSize = 700;

type
  TScriptedPeer = record
    Incoming: TBytes;
    IncomingStart: PtrUInt;
    Outgoing: TBytes;
    OutgoingLength: PtrUInt;
    OutgoingLock: TRTLCriticalSection;
    Senders: LongInt;
    Overlaps: LongInt;
  end;
  PScriptedPeer = ^TScriptedPeer;

  TWriterThread = class(TThread)
  public
    Connection: PTlsConnection;
    Failures: Integer;
  protected
    procedure Execute; override;
  end;

procedure TWriterThread.Execute;
var
  Data: array[0..WriteSize - 1] of Byte;
  Index: Integer;
begin
  FillChar(Data, SizeOf(Data), $5A);
  for Index := 1 to WriteCount do
    if TlsWrite(Connection, @Data[0], WriteSize) <> WriteSize then
      Inc(Failures);
end;

function PeerSend(Context: Pointer; Buffer: PByte; Length: PtrUInt): Int64;
var
  Peer: PScriptedPeer;
  Spin: Integer;
begin
  Peer := PScriptedPeer(Context);
  if InterLockedIncrement(Peer^.Senders) > 1 then
    InterLockedIncrement(Peer^.Overlaps);
  { Widen the window another sender would fall into. }
  for Spin := 1 to 200 do
    ThreadSwitch;
  EnterCriticalSection(Peer^.OutgoingLock);
  if Peer^.OutgoingLength + Length > PtrUInt(System.Length(Peer^.Outgoing)) then
    SetLength(Peer^.Outgoing, (Peer^.OutgoingLength + Length) * 2);
  Move(Buffer^, Peer^.Outgoing[Peer^.OutgoingLength], Length);
  Inc(Peer^.OutgoingLength, Length);
  LeaveCriticalSection(Peer^.OutgoingLock);
  InterLockedDecrement(Peer^.Senders);
  Result := Int64(Length);
end;

function PeerReceive(Context: Pointer; Buffer: PByte; Length: PtrUInt): Int64;
var
  Peer: PScriptedPeer;
  Take: PtrUInt;
begin
  Peer := PScriptedPeer(Context);
  Take := PtrUInt(System.Length(Peer^.Incoming)) - Peer^.IncomingStart;
  if Take > Length then
    Take := Length;
  if Take > 0 then
    Move(Peer^.Incoming[Peer^.IncomingStart], Buffer^, Take);
  Inc(Peer^.IncomingStart, Take);
  Result := Int64(Take);
end;

{ A TLS 1.3 record of ContentType sealed with Protection. }
procedure AppendSealed(var Stream: TBytes; var Protection: TRecordProtection; ContentType: Byte; Data: PByte;
  Length: PtrUInt);
var
  Start, InnerLength: PtrUInt;
  Inner: TBytes;
begin
  InnerLength := Length + 1;
  Inner := nil;
  SetLength(Inner, InnerLength);
  if Length > 0 then
    Move(Data^, Inner[0], Length);
  Inner[Length] := ContentType;
  Start := System.Length(Stream);
  SetLength(Stream, Start + RecordHeaderLength + InnerLength + AeadTagLength);
  Stream[Start] := ContentApplicationData;
  Stream[Start + 1] := 3;
  Stream[Start + 2] := 3;
  Stream[Start + 3] := Byte((InnerLength + AeadTagLength) shr 8);
  Stream[Start + 4] := Byte(InnerLength + AeadTagLength);
  SealRecord(Protection, @Stream[Start], @Inner[0], InnerLength, @Stream[Start + RecordHeaderLength]);
end;

procedure FillSecret(out Secret: TTlsSecret; Marker: Byte);
var
  Index: Integer;
begin
  for Index := 0 to High(Secret) do
    Secret[Index] := Byte(Marker + Index * 7);
end;

procedure TestConcurrentKeyUpdates;
const
  UpdateRequested: array[0..4] of Byte = (HandshakeKeyUpdate, 0, 0, 1, 1);
var
  Peer: TScriptedPeer;
  Transport: TTlsTransport;
  Options: TTlsClientOptions;
  Connection: PTlsConnection;
  Suite: TCipherSuiteInfo;
  ServerSecret, ClientSecret: TTlsSecret;
  ServerWrite, ClientWrite: TRecordProtection;
  Writer: TWriterThread;
  Buffer: array[0..255] of Byte;
  Index: Integer;
  Position, RecordLength, PlainLength: PtrUInt;
  Answers, Writes, Unopened: Integer;
  InnerType: Byte;
begin
  Peer := Default(TScriptedPeer);
  InitCriticalSection(Peer.OutgoingLock);
  Check(FindCipherSuite($1301, Suite), 'concurrency: TLS_AES_128_GCM_SHA256 is known');
  FillSecret(ServerSecret, $40);
  FillSecret(ClientSecret, $90);
  SetRecordProtection(ServerWrite, Suite, ServerSecret);
  for Index := 1 to KeyUpdateCount do
  begin
    AppendSealed(Peer.Incoming, ServerWrite, ContentHandshake, @UpdateRequested[0], SizeOf(UpdateRequested));
    NextTrafficSecret(Suite.Hash, ServerSecret);
    SetRecordProtection(ServerWrite, Suite, ServerSecret);
  end;

  Transport := Default(TTlsTransport);
  Transport.Context := @Peer;
  Transport.Send := @PeerSend;
  Transport.Receive := @PeerReceive;
  Options := Default(TTlsClientOptions);
  Options.ServerName := 'example.test';
  Check(CreateTlsClient(Transport, Options, Connection) = TlsErrorNone, 'concurrency: a client is made');
  FillSecret(ServerSecret, $40);
  Connection^.Suite := Suite;
  Connection^.Version := VersionTls13;
  Connection^.Schedule.ServerApplicationTraffic := ServerSecret;
  Connection^.Schedule.ClientApplicationTraffic := ClientSecret;
  SetRecordProtection(Connection^.ReadProtection, Suite, ServerSecret);
  SetRecordProtection(Connection^.WriteProtection, Suite, ClientSecret);
  Connection^.State := ConnectionOpen;

  Writer := TWriterThread.Create(True);
  Writer.Connection := Connection;
  Writer.Start;
  while TlsRead(Connection, @Buffer[0], SizeOf(Buffer)) > 0 do
    ;
  Writer.WaitFor;
  Check(Writer.Failures = 0, 'concurrency: every write went out (' + IntToStr(Writer.Failures) + ' failed)');
  Check(Connection^.State = ConnectionOpen, 'concurrency: the reader handled every KeyUpdate (error ' +
    IntToStr(TlsLastError(Connection)) + ')');
  Check(Peer.Overlaps = 0, 'concurrency: no two threads were in the transport at once (' +
    IntToStr(Peer.Overlaps) + ' overlaps)');
  Writer.Free;
  FreeTlsClient(Connection);

  SetRecordProtection(ClientWrite, Suite, ClientSecret);
  Position := 0;
  Answers := 0;
  Writes := 0;
  Unopened := 0;
  while Position + RecordHeaderLength <= Peer.OutgoingLength do
  begin
    RecordLength := (PtrUInt(Peer.Outgoing[Position + 3]) shl 8) or Peer.Outgoing[Position + 4];
    if not OpenRecord(ClientWrite, @Peer.Outgoing[Position], @Peer.Outgoing[Position + RecordHeaderLength],
      RecordLength, PlainLength) or (PlainLength = 0) then
    begin
      Inc(Unopened);
      Break;
    end;
    InnerType := Peer.Outgoing[Position + RecordHeaderLength + PlainLength - 1];
    if (InnerType = ContentHandshake) and (Peer.Outgoing[Position + RecordHeaderLength] = HandshakeKeyUpdate) then
    begin
      Inc(Answers);
      NextTrafficSecret(Suite.Hash, ClientSecret);
      SetRecordProtection(ClientWrite, Suite, ClientSecret);
    end
    else if InnerType = ContentApplicationData then
      Inc(Writes);
    Inc(Position, RecordHeaderLength + RecordLength);
  end;
  Check(Unopened = 0, 'concurrency: every record the client sent opens with the keys of its turn');
  Check(Answers = KeyUpdateCount, 'concurrency: each KeyUpdate was answered (' + IntToStr(Answers) + ')');
  Check(Writes = WriteCount, 'concurrency: each write arrived (' + IntToStr(Writes) + ')');
  DoneCriticalSection(Peer.OutgoingLock);
end;

end.
