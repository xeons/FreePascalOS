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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}
{
  The fingerprint service (docs/architecture/
  driver-framework-user-mode-u3.md, "Fingerprints"): the readers'
  drivers register on its port (a driver host, user "driver", or
  root), programs ask it to enrol, verify, list and delete
  (Fingerprint.Messages). It keeps who enrolled which of a reader's
  templates (FingerprintService.Store); a verification is the reader
  identifying the finger among its templates, and a match only if the
  template it names is one of the user's.

  Anyone may enrol, verify, list and delete their own fingers; another
  user's only root (login, which runs as root, verifies the user
  logging in). One request a reader at a time; a program that goes
  away, a verification's time running out or a cancel lets the
  reader's wait go. Deleting a finger takes it out of the user's file
  at once (a template no file names matches nobody), and off the
  readers when they are next idle.
}
unit FingerprintService.Server;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Classes,
  Abi.SystemCalls,
  Fingerprint.Messages;

type
  TFingerprintReader = class;

  TFingerprintPeer = class
  public
    Channel: Int64;
    UserId: LongWord;
    UserName: string;
    Reader: TFingerprintReader;
  end;

  TFingerprintReader = class
  public
    Peer: TFingerprintPeer;
    Name, Device, Firmware, Location, Serial: string;
    Templates, Stages: LongInt;
    { The program whose request the reader runs; nil when idle. }
    Busy: TFingerprintPeer;
    Asked: LongWord;
    Finger: LongInt;
    TargetUser: string;
    UserIdText: string;
    Deadline: QWord;
    { Answers still to come to requests let go (a cancel). }
    AnswersToSkip: LongInt;
    { "template-hex user-id" of templates to delete off the reader. }
    Deletes: TStringList;
    DeleteRunning: Boolean;
    constructor Create;
    destructor Destroy; override;
  end;

  TFingerprintServer = class
  private
    FPort: Int64;
    FPeers: TList;
    FReaders: TList;
    FReaderCount: LongInt;
    procedure Accept;
    procedure Drop(Peer: TFingerprintPeer);
    function Serve(Peer: TFingerprintPeer): Boolean;
    procedure HandleProgram(Peer: TFingerprintPeer; const Message: TFingerprintMessage);
    procedure HandleDriver(Peer: TFingerprintPeer; const Message: TFingerprintMessage);
    procedure Answer(Peer: TFingerprintPeer; Code: LongWord; Status, Value, Value2: LongInt; const Text: string);
    function IdleReader(out Reader: TFingerprintReader): LongInt;
    function TargetOf(Peer: TFingerprintPeer; const Message: TFingerprintMessage; out Target: string): Boolean;
    procedure LetGo(Reader: TFingerprintReader; Status: LongInt);
    procedure RunDeletes(Reader: TFingerprintReader);
    procedure QueueDeletes(const Fingers: array of string);
    procedure CheckDeadlines;
    procedure Enroll(Peer: TFingerprintPeer; const Message: TFingerprintMessage);
    procedure Verify(Peer: TFingerprintPeer; const Message: TFingerprintMessage);
    procedure ListFingers(Peer: TFingerprintPeer; const Message: TFingerprintMessage);
    procedure DeleteFingers(Peer: TFingerprintPeer; const Message: TFingerprintMessage);
    function ReadersText: string;
  public
    constructor Create;
    destructor Destroy; override;
    function OpenPort: Boolean;
    procedure Run;
  end;

implementation

uses
  Sys.Objects,
  Sys.Time,
  Sys.LogRecords,
  Sys.Logging,
  Util.Accounts,
  FingerprintService.Store;

const
  TickMilliseconds = 250;
  MaximumPeers = 60;
  DefaultVerifyMilliseconds = 15000;
  LongestVerifyMilliseconds = 60000;
  UserIdLength = 56;
  EventVerified = 1;
  EventRefused = 2;
  EventEnrolled = 3;

constructor TFingerprintReader.Create;
begin
  inherited Create;
  Deletes := TStringList.Create;
end;

destructor TFingerprintReader.Destroy;
begin
  Deletes.Free;
  inherited Destroy;
end;

constructor TFingerprintServer.Create;
begin
  inherited Create;
  FPeers := TList.Create;
  FReaders := TList.Create;
  FPort := -1;
end;

destructor TFingerprintServer.Destroy;
begin
  while FPeers.Count > 0 do
    Drop(TFingerprintPeer(FPeers[0]));
  FPeers.Free;
  FReaders.Free;
  inherited Destroy;
end;

function TFingerprintServer.OpenPort: Boolean;
begin
  FPort := CreatePort(FingerprintPortName);
  Result := FPort >= 0;
end;

procedure TFingerprintServer.Accept;
var
  Channel: Int64;
  Peer: TFingerprintPeer;
  Credentials: TAbiChannelPeer;
begin
  Channel := AcceptConnection(FPort);
  if Channel < 0 then
    Exit;
  if FPeers.Count >= MaximumPeers then
  begin
    CloseHandle(Channel);
    Exit;
  end;
  Peer := TFingerprintPeer.Create;
  Peer.Channel := Channel;
  if GetChannelPeer(Channel, Credentials) = ErrorNone then
    Peer.UserId := Credentials.UserId
  else
    Peer.UserId := 65534;
  Peer.UserName := UserNameOrNumber(Peer.UserId);
  FPeers.Add(Peer);
end;

procedure TFingerprintServer.Answer(Peer: TFingerprintPeer; Code: LongWord; Status, Value, Value2: LongInt;
  const Text: string);
var
  Message: TFingerprintMessage;
begin
  if Peer = nil then
    Exit;
  Message := NewFingerprintMessage(Code, Value, Text);
  Message.Status := Status;
  Message.Value2 := Value2;
  SendFingerprintMessage(Peer.Channel, Message);
end;

{ The reader's request is let go: its program answered Status, the
  driver told to stop waiting. }
procedure TFingerprintServer.LetGo(Reader: TFingerprintReader; Status: LongInt);
begin
  if Reader.Busy = nil then
    Exit;
  Answer(Reader.Busy, Reader.Asked, Status, 0, 0, '');
  SendFingerprintMessage(Reader.Peer.Channel, NewFingerprintMessage(FingerprintDriverCancel, 0, ''));
  Inc(Reader.AnswersToSkip);
  Reader.Busy := nil;
  Reader.Deadline := 0;
end;

procedure TFingerprintServer.Drop(Peer: TFingerprintPeer);
var
  Index: LongInt;
  Reader: TFingerprintReader;
begin
  FPeers.Remove(Peer);
  CloseHandle(Peer.Channel);
  if Peer.Reader <> nil then
  begin
    Reader := Peer.Reader;
    LogToChannel(ChannelSystem, 'fingerprintservice', SeverityInfo, 0, Reader.Name + ' is gone',
      ['Reader', Reader.Name]);
    if Reader.Busy <> nil then
      Answer(Reader.Busy, Reader.Asked, ErrorNoDevice, 0, 0, 'the reader went away');
    FReaders.Remove(Reader);
    Reader.Free;
  end
  else
    for Index := 0 to FReaders.Count - 1 do
      if TFingerprintReader(FReaders[Index]).Busy = Peer then
      begin
        TFingerprintReader(FReaders[Index]).Busy := nil;
        SendFingerprintMessage(TFingerprintReader(FReaders[Index]).Peer.Channel,
          NewFingerprintMessage(FingerprintDriverCancel, 0, ''));
        Inc(TFingerprintReader(FReaders[Index]).AnswersToSkip);
        TFingerprintReader(FReaders[Index]).Deadline := 0;
      end;
  Peer.Free;
end;

function TFingerprintServer.IdleReader(out Reader: TFingerprintReader): LongInt;
var
  Index: LongInt;
begin
  Reader := nil;
  if FReaders.Count = 0 then
    Exit(ErrorNoDevice);
  for Index := 0 to FReaders.Count - 1 do
    if (TFingerprintReader(FReaders[Index]).Busy = nil) and not TFingerprintReader(FReaders[Index]).DeleteRunning then
    begin
      Reader := TFingerprintReader(FReaders[Index]);
      Exit(ErrorNone);
    end;
  Result := ErrorBusy;
end;

function TFingerprintServer.TargetOf(Peer: TFingerprintPeer; const Message: TFingerprintMessage;
  out Target: string): Boolean;
begin
  Target := MessageText(Message);
  if Target = '' then
    Target := Peer.UserName;
  Result := (Target = Peer.UserName) or (Peer.UserId = 0);
  if not Result then
    Answer(Peer, Message.Code, ErrorAccessDenied, 0, 0, 'only root asks for another user''s fingers')
  else if not UsableUserName(Target) then
  begin
    Answer(Peer, Message.Code, ErrorInvalidArgument, 0, 0, 'no such user');
    Result := False;
  end;
end;

function TFingerprintServer.ReadersText: string;
var
  Index: LongInt;
  Reader: TFingerprintReader;
  State: string;
begin
  Result := '';
  for Index := 0 to FReaders.Count - 1 do
  begin
    Reader := TFingerprintReader(FReaders[Index]);
    if Reader.Busy <> nil then
      State := 'busy'
    else
      State := 'ready';
    Result := Result + Format('%s %s firmware=%s templates=%d touches=%d %s %s', [Reader.Name, Reader.Device,
      Reader.Firmware, Reader.Templates, Reader.Stages, Reader.Location, State]);
    if Reader.Serial <> '' then
      Result := Result + ' serial=' + Reader.Serial;
    Result := Result + #10;
  end;
end;

procedure TFingerprintServer.Enroll(Peer: TFingerprintPeer; const Message: TFingerprintMessage);
var
  Target, UserIdText: string;
  Reader: TFingerprintReader;
  Status: LongInt;
begin
  if not TargetOf(Peer, Message, Target) then
    Exit;
  if (Message.Value < 1) or (Message.Value > 10) then
  begin
    Answer(Peer, Message.Code, ErrorInvalidArgument, 0, 0, 'no such finger');
    Exit;
  end;
  if FindFinger(ReadFingers(Target), Message.Value) >= 0 then
  begin
    Answer(Peer, Message.Code, ErrorExists, 0, 0, FingerName(Message.Value) + ' is enrolled: delete it first');
    Exit;
  end;
  Status := IdleReader(Reader);
  if Status <> ErrorNone then
  begin
    Answer(Peer, Message.Code, Status, 0, 0, '');
    Exit;
  end;
  { libfprint's form of a user id: FP1-date-finger-random-user. }
  UserIdText := Format('FP1-%s-%d-%.8X-%s', [FormatDateTime('yyyymmdd', Now), Message.Value, Random($7FFFFFFF),
    Target]);
  if Length(UserIdText) > UserIdLength then
    SetLength(UserIdText, UserIdLength);
  Reader.Busy := Peer;
  Reader.Asked := Message.Code;
  Reader.Finger := Message.Value;
  Reader.TargetUser := Target;
  Reader.UserIdText := UserIdText;
  Reader.Deadline := 0;
  SendFingerprintMessage(Reader.Peer.Channel, NewFingerprintMessage(FingerprintDriverEnroll, 0, UserIdText));
end;

procedure TFingerprintServer.Verify(Peer: TFingerprintPeer; const Message: TFingerprintMessage);
var
  Target: string;
  Reader: TFingerprintReader;
  Status, Wait: LongInt;
begin
  if not TargetOf(Peer, Message, Target) then
    Exit;
  if Length(ReadFingers(Target)) = 0 then
  begin
    Answer(Peer, Message.Code, ErrorNotFound, 0, 0, Target + ' has no fingers enrolled');
    Exit;
  end;
  Status := IdleReader(Reader);
  if Status <> ErrorNone then
  begin
    Answer(Peer, Message.Code, Status, 0, 0, '');
    Exit;
  end;
  Wait := Message.Value;
  if Wait <= 0 then
    Wait := DefaultVerifyMilliseconds;
  if Wait > LongestVerifyMilliseconds then
    Wait := LongestVerifyMilliseconds;
  Reader.Busy := Peer;
  Reader.Asked := Message.Code;
  Reader.TargetUser := Target;
  Reader.Deadline := UptimeMilliseconds + QWord(Wait);
  SendFingerprintMessage(Reader.Peer.Channel, NewFingerprintMessage(FingerprintDriverIdentify, 0, ''));
end;

procedure TFingerprintServer.ListFingers(Peer: TFingerprintPeer; const Message: TFingerprintMessage);
var
  Target, Lines: string;
  Fingers: TEnrolledFingers;
  Index: LongInt;
begin
  if not TargetOf(Peer, Message, Target) then
    Exit;
  Fingers := ReadFingers(Target);
  Lines := '';
  for Index := 0 to High(Fingers) do
    Lines := Lines + FingerName(Fingers[Index].Finger) + #10;
  Answer(Peer, Message.Code, ErrorNone, Length(Fingers), 0, Lines);
end;

procedure TFingerprintServer.QueueDeletes(const Fingers: array of string);
var
  Index, Item: LongInt;
begin
  for Index := 0 to FReaders.Count - 1 do
  begin
    for Item := 0 to High(Fingers) do
      TFingerprintReader(FReaders[Index]).Deletes.Add(Fingers[Item]);
    RunDeletes(TFingerprintReader(FReaders[Index]));
  end;
end;

procedure TFingerprintServer.DeleteFingers(Peer: TFingerprintPeer; const Message: TFingerprintMessage);
var
  Target: string;
  Fingers, Kept: TEnrolledFingers;
  Gone: array of string;
  Index: LongInt;
begin
  if not TargetOf(Peer, Message, Target) then
    Exit;
  Fingers := ReadFingers(Target);
  Kept := nil;
  Gone := nil;
  for Index := 0 to High(Fingers) do
    if (Message.Value = 0) or (Fingers[Index].Finger = Message.Value) then
      Insert(Fingers[Index].TemplateHex + ' ' + Fingers[Index].UserId, Gone, Length(Gone))
    else
      Insert(Fingers[Index], Kept, Length(Kept));
  if Length(Gone) = 0 then
  begin
    Answer(Peer, Message.Code, ErrorNotFound, 0, 0, 'no such finger enrolled');
    Exit;
  end;
  Answer(Peer, Message.Code, WriteFingers(Target, Kept), Length(Gone), 0, '');
  QueueDeletes(Gone);
end;

procedure TFingerprintServer.RunDeletes(Reader: TFingerprintReader);
var
  Request: TFingerprintMessage;
  Space: LongInt;
begin
  if (Reader.Busy <> nil) or Reader.DeleteRunning or (Reader.Deletes.Count = 0) then
    Exit;
  Space := Pos(' ', Reader.Deletes[0]);
  Request := NewFingerprintMessage(FingerprintDriverDelete, 0, Copy(Reader.Deletes[0], Space + 1, MaxInt));
  SetMessageTemplate(Request, HexBytes(Copy(Reader.Deletes[0], 1, Space - 1)));
  Reader.Deletes.Delete(0);
  Reader.DeleteRunning := True;
  SendFingerprintMessage(Reader.Peer.Channel, Request);
end;

procedure TFingerprintServer.HandleProgram(Peer: TFingerprintPeer; const Message: TFingerprintMessage);
var
  Index: LongInt;
  Parts: TStringArray;
begin
  case Message.Code of
    FingerprintAskReaders:
      Answer(Peer, Message.Code, ErrorNone, FReaders.Count, 0, ReadersText);
    FingerprintAskEnroll:
      Enroll(Peer, Message);
    FingerprintAskVerify:
      Verify(Peer, Message);
    FingerprintAskList:
      ListFingers(Peer, Message);
    FingerprintAskDelete:
      DeleteFingers(Peer, Message);
    FingerprintAskCancel:
      for Index := 0 to FReaders.Count - 1 do
        if TFingerprintReader(FReaders[Index]).Busy = Peer then
          LetGo(TFingerprintReader(FReaders[Index]), ErrorCanceled);
    FingerprintDriverRegister:
      begin
        { Only a driver host (user "driver") or root registers a reader. }
        if (Peer.UserId <> 0) and (Peer.UserName <> 'driver') then
        begin
          Answer(Peer, Message.Code, ErrorAccessDenied, 0, 0, '');
          Exit;
        end;
        Peer.Reader := TFingerprintReader.Create;
        Peer.Reader.Peer := Peer;
        Peer.Reader.Name := Format('fingerprint%d', [FReaderCount]);
        Inc(FReaderCount);
        Parts := MessageText(Message).Split([#10]);
        if Length(Parts) > 0 then
          Peer.Reader.Device := Parts[0];
        if Length(Parts) > 1 then
          Peer.Reader.Firmware := Parts[1];
        if Length(Parts) > 2 then
          Peer.Reader.Location := Parts[2];
        if Length(Parts) > 3 then
          Peer.Reader.Serial := Parts[3];
        Peer.Reader.Templates := Message.Value;
        Peer.Reader.Stages := Message.Value2;
        FReaders.Add(Peer.Reader);
        LogToChannel(ChannelSystem, 'fingerprintservice', SeverityInfo, 0, Format('%s: reader %s at %s',
          [Peer.Reader.Name, Peer.Reader.Device, Peer.Reader.Location]), ['Reader', Peer.Reader.Name]);
      end;
  else
    Answer(Peer, Message.Code, ErrorUnsupported, 0, 0, 'unknown request');
  end;
end;

procedure TFingerprintServer.HandleDriver(Peer: TFingerprintPeer; const Message: TFingerprintMessage);
var
  Reader: TFingerprintReader;
  Fingers: TEnrolledFingers;
  Entry: TEnrolledFinger;
  Status, Matched: LongInt;
  Owner: string;
begin
  Reader := Peer.Reader;
  case Message.Code of
    FingerprintEventProgress, FingerprintEventTouch:
      if Reader.Busy <> nil then
        SendFingerprintMessage(Reader.Busy.Channel, Message);
    FingerprintDriverDelete, FingerprintDriverDeleteAll:
      begin
        Reader.DeleteRunning := False;
        RunDeletes(Reader);
      end;
    FingerprintDriverEnroll, FingerprintDriverIdentify, FingerprintDriverList:
      begin
        if Reader.AnswersToSkip > 0 then
        begin
          Dec(Reader.AnswersToSkip);
          RunDeletes(Reader);
          Exit;
        end;
        if Reader.Busy = nil then
          Exit;
        if Message.Code = FingerprintDriverEnroll then
        begin
          Status := Message.Status;
          Owner := '';
          if Status = ErrorNone then
          begin
            Fingers := ReadFingers(Reader.TargetUser);
            Entry.Finger := Reader.Finger;
            Entry.TemplateHex := HexText(MessageTemplate(Message));
            Entry.UserId := MessageText(Message);
            Insert(Entry, Fingers, Length(Fingers));
            Status := WriteFingers(Reader.TargetUser, Fingers);
            LogToChannel(ChannelSecurity, 'fingerprintservice', SeverityInfo, EventEnrolled,
              Format('%s enrolled for %s', [FingerName(Reader.Finger), Reader.TargetUser]), ['User',
              Reader.TargetUser]);
          end
          else if Status = ErrorExists then
            Owner := 'the finger is enrolled already (' + MessageText(Message) + ')';
          Answer(Reader.Busy, FingerprintAskEnroll, Status, Reader.Finger, 0, Owner);
        end
        else if Message.Code = FingerprintDriverIdentify then
        begin
          Matched := 0;
          if (Message.Status = ErrorNone) and (Message.Value = 1) and
            (FindTemplate(ReadFingers(Reader.TargetUser), HexText(MessageTemplate(Message))) >= 0) then
            Matched := 1;
          if (Message.Status = ErrorNone) and (Message.Value2 = 0) then
          begin
            if Matched = 1 then
              LogToChannel(ChannelSecurity, 'fingerprintservice', SeverityInfo, EventVerified,
                'fingerprint verified for ' + Reader.TargetUser, ['User', Reader.TargetUser])
            else
              LogToChannel(ChannelSecurity, 'fingerprintservice', SeverityWarning, EventRefused,
                'fingerprint not matched for ' + Reader.TargetUser, ['User', Reader.TargetUser]);
          end;
          Answer(Reader.Busy, FingerprintAskVerify, Message.Status, Matched, Message.Value2, '');
        end;
        Reader.Busy := nil;
        Reader.Deadline := 0;
        RunDeletes(Reader);
      end;
  end;
end;

procedure TFingerprintServer.CheckDeadlines;
var
  Index: LongInt;
  Reader: TFingerprintReader;
  Time: QWord;
begin
  Time := UptimeMilliseconds;
  for Index := 0 to FReaders.Count - 1 do
  begin
    Reader := TFingerprintReader(FReaders[Index]);
    if (Reader.Busy <> nil) and (Reader.Deadline <> 0) and (Time >= Reader.Deadline) then
      LetGo(Reader, ErrorTimedOut);
  end;
end;

function TFingerprintServer.Serve(Peer: TFingerprintPeer): Boolean;
var
  Message: TFingerprintMessage;
  Status: LongInt;
begin
  repeat
    Status := ReceiveFingerprintMessage(Peer.Channel, 0, Message);
    if (Status = ErrorTimedOut) or (Status = ErrorWouldBlock) then
      Exit(True);
    if Status <> ErrorNone then
    begin
      Drop(Peer);
      Exit(False);
    end;
    if Peer.Reader <> nil then
      HandleDriver(Peer, Message)
    else
      HandleProgram(Peer, Message);
  until False;
end;

procedure TFingerprintServer.Run;
var
  Handles: array of Int64;
  Which: Int64;
  Index: LongInt;
begin
  Randomize;
  repeat
    Handles := nil;
    SetLength(Handles, FPeers.Count + 1);
    Handles[0] := FPort;
    for Index := 0 to FPeers.Count - 1 do
      Handles[Index + 1] := TFingerprintPeer(FPeers[Index]).Channel;
    Which := WaitForHandles(Handles, TickMilliseconds);
    if Which = 0 then
      Accept
    else if (Which > 0) and (Which <= FPeers.Count) then
      Serve(TFingerprintPeer(FPeers[Which - 1]));
    CheckDeadlines;
  until False;
end;

end.
