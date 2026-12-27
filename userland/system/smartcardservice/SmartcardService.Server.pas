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
  The smart card service (docs/architecture/
  driver-framework-user-mode-u3.md, "Smart cards"): CCID readers'
  drivers register on its port (a driver host, user "driver", or root),
  each slot a reader; programs list the readers, connect to a card
  (shared, or exclusive: nobody else while connected), transmit APDUs,
  disconnect, ask a reader's state or wait for it to change, a PC/SC-
  like model. A program connected first powers the card on (those that
  connect while it powers on wait for the same power on); the last
  to go (or one that disconnects with "unpower") powers it off. The
  drivers answer in the order they were asked, which is how answers
  find their programs.
}
unit SmartcardService.Server;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Classes,
  Abi.SystemCalls,
  Smartcard.Messages;

type
  TCardReader = class;
  TReaderDriver = class;

  TSmartcardPeer = class
  public
    Channel: Int64;
    UserId: LongWord;
    Connected: TCardReader;
    Driver: TReaderDriver;
  end;

  TPendingAnswer = record
    Peer: TSmartcardPeer;
    Code: LongWord;
    Reader: TCardReader;
  end;

  TReaderDriver = class
  public
    Peer: TSmartcardPeer;
    Device, Location, Level: string;
    Pending: array of TPendingAnswer;
  end;

  TWaiter = record
    Peer: TSmartcardPeer;
    State: LongInt;
    Deadline: QWord;
  end;

  TCardReader = class
  public
    Driver: TReaderDriver;
    Slot: LongInt;
    Name: string;
    State: LongInt;
    Atr: TBytes;
    Protocol: LongInt;
    Holders: TList;
    Exclusive: TSmartcardPeer;
    Waiters: array of TWaiter;
    { A power on asked of the driver and not answered yet, and the
      programs connecting meanwhile: one power on for them all. }
    Powering: Boolean;
    PowerWaiters: array of TSmartcardPeer;
    constructor Create;
    destructor Destroy; override;
  end;

  TSmartcardServer = class
  private
    FPort: Int64;
    FPeers: TList;
    FReaders: TList;
    FReaderNumber: LongInt;
    procedure Accept;
    procedure Drop(Peer: TSmartcardPeer);
    procedure Serve(Peer: TSmartcardPeer);
    procedure HandleProgram(Peer: TSmartcardPeer; const Message: TSmartcardMessage);
    procedure HandleDriver(Peer: TSmartcardPeer; const Message: TSmartcardMessage);
    procedure Answer(Peer: TSmartcardPeer; Code: LongWord; Status, Value: LongInt; const Data: TBytes;
      const Text: string; State: LongInt = 0);
    procedure AskDriver(Reader: TCardReader; Code: LongWord; Peer: TSmartcardPeer; const Data: TBytes);
    function ReaderAt(Index: LongInt): TCardReader;
    procedure Release(Peer: TSmartcardPeer; Disposition: LongInt);
    procedure StateChanged(Reader: TCardReader);
    procedure CheckWaiters;
    procedure Connect(Peer: TSmartcardPeer; const Message: TSmartcardMessage);
    procedure PoweredOn(Reader: TCardReader; const Message: TSmartcardMessage);
    procedure ForgetPowerWaiter(Reader: TCardReader; Peer: TSmartcardPeer);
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
  Util.Accounts;

const
  TickMilliseconds = 250;
  MaximumPeers = 60;

function HexOf(const Data: TBytes): string;
var
  Index: LongInt;
begin
  Result := '';
  for Index := 0 to High(Data) do
    Result := Result + IntToHex(Data[Index], 2);
end;

constructor TCardReader.Create;
begin
  inherited Create;
  Holders := TList.Create;
  Protocol := -1;
end;

destructor TCardReader.Destroy;
begin
  Holders.Free;
  inherited Destroy;
end;

constructor TSmartcardServer.Create;
begin
  inherited Create;
  FPeers := TList.Create;
  FReaders := TList.Create;
  FPort := -1;
end;

destructor TSmartcardServer.Destroy;
begin
  while FPeers.Count > 0 do
    Drop(TSmartcardPeer(FPeers[0]));
  FPeers.Free;
  FReaders.Free;
  inherited Destroy;
end;

function TSmartcardServer.OpenPort: Boolean;
begin
  FPort := CreatePort(SmartcardPortName);
  Result := FPort >= 0;
end;

procedure TSmartcardServer.Accept;
var
  Channel: Int64;
  Peer: TSmartcardPeer;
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
  Peer := TSmartcardPeer.Create;
  Peer.Channel := Channel;
  if GetChannelPeer(Channel, Credentials) = ErrorNone then
    Peer.UserId := Credentials.UserId
  else
    Peer.UserId := 65534;
  FPeers.Add(Peer);
end;

procedure TSmartcardServer.Answer(Peer: TSmartcardPeer; Code: LongWord; Status, Value: LongInt; const Data: TBytes;
  const Text: string; State: LongInt);
var
  Message: TSmartcardMessage;
begin
  if Peer = nil then
    Exit;
  Message := NewSmartcardMessage(Code, Value, Text);
  Message.Status := Status;
  Message.State := State;
  SetSmartcardData(Message, Data);
  SendSmartcardMessage(Peer.Channel, Message);
end;

procedure TSmartcardServer.AskDriver(Reader: TCardReader; Code: LongWord; Peer: TSmartcardPeer; const Data: TBytes);
var
  Message: TSmartcardMessage;
  Entry: TPendingAnswer;
begin
  Message := NewSmartcardMessage(Code, Reader.Slot, '');
  SetSmartcardData(Message, Data);
  Entry.Peer := Peer;
  Entry.Code := Code;
  Entry.Reader := Reader;
  Insert(Entry, Reader.Driver.Pending, Length(Reader.Driver.Pending));
  SendSmartcardMessage(Reader.Driver.Peer.Channel, Message);
end;

function TSmartcardServer.ReaderAt(Index: LongInt): TCardReader;
begin
  if (Index >= 0) and (Index < FReaders.Count) then
    Result := TCardReader(FReaders[Index])
  else
    Result := nil;
end;

{ Peer lets go of its card; the last to go powers it off. }
procedure TSmartcardServer.Release(Peer: TSmartcardPeer; Disposition: LongInt);
var
  Reader: TCardReader;
begin
  Reader := Peer.Connected;
  if Reader = nil then
    Exit;
  Peer.Connected := nil;
  Reader.Holders.Remove(Peer);
  ForgetPowerWaiter(Reader, Peer);
  if Reader.Exclusive = Peer then
    Reader.Exclusive := nil;
  if (Reader.State = SmartcardStatePowered) and ((Reader.Holders.Count = 0) or (Disposition <> SmartcardLeave)) then
  begin
    AskDriver(Reader, SmartcardDriverPowerOff, nil, nil);
    Reader.State := SmartcardStatePresent;
    StateChanged(Reader);
  end;
end;

procedure TSmartcardServer.Drop(Peer: TSmartcardPeer);
var
  Index, Item: LongInt;
  Reader: TCardReader;
begin
  FPeers.Remove(Peer);
  CloseHandle(Peer.Channel);
  Release(Peer, SmartcardLeave);
  for Index := 0 to FReaders.Count - 1 do
  begin
    Reader := TCardReader(FReaders[Index]);
    for Item := High(Reader.Waiters) downto 0 do
      if Reader.Waiters[Item].Peer = Peer then
        Delete(Reader.Waiters, Item, 1);
    ForgetPowerWaiter(Reader, Peer);
    if Reader.Driver.Peer <> Peer then
      for Item := 0 to High(Reader.Driver.Pending) do
        if Reader.Driver.Pending[Item].Peer = Peer then
          Reader.Driver.Pending[Item].Peer := nil;
  end;
  if Peer.Driver <> nil then
  begin
    LogToChannel(ChannelSystem, 'smartcardservice', SeverityInfo, 0, 'reader ' + Peer.Driver.Device + ' is gone',
      ['Reader', Peer.Driver.Device]);
    for Index := 0 to FReaders.Count - 1 do
    begin
      Reader := TCardReader(FReaders[Index]);
      if Reader.Driver = Peer.Driver then
        for Item := 0 to High(Reader.PowerWaiters) do
          Answer(Reader.PowerWaiters[Item], SmartcardAskConnect, ErrorNoDevice, 0, nil, 'the reader went away');
    end;
    for Item := 0 to High(Peer.Driver.Pending) do
      if Peer.Driver.Pending[Item].Code = SmartcardDriverTransmit then
        Answer(Peer.Driver.Pending[Item].Peer, SmartcardAskTransmit, ErrorNoDevice, 0, nil, 'the reader went away');
    for Index := FReaders.Count - 1 downto 0 do
    begin
      Reader := TCardReader(FReaders[Index]);
      if Reader.Driver = Peer.Driver then
      begin
        for Item := 0 to Reader.Holders.Count - 1 do
          TSmartcardPeer(Reader.Holders[Item]).Connected := nil;
        Reader.State := SmartcardStateAbsent;
        StateChanged(Reader);
        FReaders.Delete(Index);
        Reader.Free;
      end;
    end;
    Peer.Driver.Free;
  end;
  Peer.Free;
end;

procedure TSmartcardServer.StateChanged(Reader: TCardReader);
var
  Index: LongInt;
begin
  for Index := High(Reader.Waiters) downto 0 do
    if Reader.Waiters[Index].State <> Reader.State then
    begin
      Answer(Reader.Waiters[Index].Peer, SmartcardAskWaitChange, ErrorNone, 0, Reader.Atr, '', Reader.State);
      Delete(Reader.Waiters, Index, 1);
    end;
end;

procedure TSmartcardServer.CheckWaiters;
var
  Index, Item: LongInt;
  Reader: TCardReader;
  Time: QWord;
begin
  Time := UptimeMilliseconds;
  for Index := 0 to FReaders.Count - 1 do
  begin
    Reader := TCardReader(FReaders[Index]);
    for Item := High(Reader.Waiters) downto 0 do
      if Time >= Reader.Waiters[Item].Deadline then
      begin
        Answer(Reader.Waiters[Item].Peer, SmartcardAskWaitChange, ErrorTimedOut, 0, nil, '', Reader.State);
        Delete(Reader.Waiters, Item, 1);
      end;
  end;
end;

function TSmartcardServer.ReadersText: string;
var
  Index: LongInt;
  Reader: TCardReader;
  Protocol: string;
begin
  Result := '';
  for Index := 0 to FReaders.Count - 1 do
  begin
    Reader := TCardReader(FReaders[Index]);
    if Reader.Protocol >= 0 then
      Protocol := 'T=' + IntToStr(Reader.Protocol)
    else
      Protocol := '-';
    Result := Result + Format('%d %s %s %s %s'#10, [Index, Reader.Name, SmartcardStateName(Reader.State), Protocol,
      HexOf(Reader.Atr)]);
  end;
end;

procedure TSmartcardServer.Connect(Peer: TSmartcardPeer; const Message: TSmartcardMessage);
var
  Reader: TCardReader;
begin
  Reader := ReaderAt(Message.Value);
  if Reader = nil then
  begin
    Answer(Peer, Message.Code, ErrorNotFound, 0, nil, 'no such reader');
    Exit;
  end;
  if Peer.Connected <> nil then
  begin
    Answer(Peer, Message.Code, ErrorAlreadyConnected, 0, nil, 'connected already');
    Exit;
  end;
  if Reader.State = SmartcardStateAbsent then
  begin
    Answer(Peer, Message.Code, SmartcardNoCard, 0, nil, 'no card in the reader');
    Exit;
  end;
  if (Reader.Exclusive <> nil) or ((Message.Value2 = SmartcardShareExclusive) and (Reader.Holders.Count > 0)) then
  begin
    Answer(Peer, Message.Code, ErrorBusy, 0, nil, 'another program has the card');
    Exit;
  end;
  Peer.Connected := Reader;
  Reader.Holders.Add(Peer);
  if Message.Value2 = SmartcardShareExclusive then
    Reader.Exclusive := Peer;
  if Reader.State = SmartcardStatePowered then
  begin
    Answer(Peer, Message.Code, ErrorNone, Reader.Protocol, Reader.Atr, '');
    Exit;
  end;
  Insert(Peer, Reader.PowerWaiters, Length(Reader.PowerWaiters));
  if not Reader.Powering then
  begin
    Reader.Powering := True;
    AskDriver(Reader, SmartcardDriverPowerOn, nil, nil);
  end;
end;

procedure TSmartcardServer.ForgetPowerWaiter(Reader: TCardReader; Peer: TSmartcardPeer);
var
  Index: LongInt;
begin
  for Index := High(Reader.PowerWaiters) downto 0 do
    if Reader.PowerWaiters[Index] = Peer then
      Delete(Reader.PowerWaiters, Index, 1);
end;

{ The driver's answer to the power on: every program that connected
  meanwhile gets the ATR, or the failure. }
procedure TSmartcardServer.PoweredOn(Reader: TCardReader; const Message: TSmartcardMessage);
var
  Waiters: array of TSmartcardPeer;
  Index: LongInt;
begin
  Reader.Powering := False;
  Waiters := Reader.PowerWaiters;
  Reader.PowerWaiters := nil;
  if Message.Status <> ErrorNone then
  begin
    for Index := 0 to High(Waiters) do
    begin
      if Waiters[Index].Connected = Reader then
        Release(Waiters[Index], SmartcardLeave);
      Answer(Waiters[Index], SmartcardAskConnect, Message.Status, 0, nil, SmartcardText(Message));
    end;
    Exit;
  end;
  Reader.State := SmartcardStatePowered;
  Reader.Atr := SmartcardData(Message);
  Reader.Protocol := Message.Value;
  StateChanged(Reader);
  for Index := 0 to High(Waiters) do
    if Waiters[Index].Connected = Reader then
      Answer(Waiters[Index], SmartcardAskConnect, ErrorNone, Reader.Protocol, Reader.Atr, '');
  { Everyone left while it powered on. }
  if Reader.Holders.Count = 0 then
  begin
    AskDriver(Reader, SmartcardDriverPowerOff, nil, nil);
    Reader.State := SmartcardStatePresent;
    StateChanged(Reader);
  end;
end;

procedure TSmartcardServer.HandleProgram(Peer: TSmartcardPeer; const Message: TSmartcardMessage);
var
  Reader: TCardReader;
  Parts: TStringArray;
  Index: LongInt;
  Waiter: TWaiter;
begin
  case Message.Code of
    SmartcardAskReaders:
      Answer(Peer, Message.Code, ErrorNone, FReaders.Count, nil, ReadersText);
    SmartcardAskConnect:
      Connect(Peer, Message);
    SmartcardAskTransmit:
      if Peer.Connected = nil then
        Answer(Peer, Message.Code, ErrorNotConnected, 0, nil, 'not connected to a card')
      else if Peer.Connected.State <> SmartcardStatePowered then
        Answer(Peer, Message.Code, SmartcardNoCard, 0, nil, 'the card is not there')
      else
        AskDriver(Peer.Connected, SmartcardDriverTransmit, Peer, SmartcardData(Message));
    SmartcardAskDisconnect:
      begin
        Release(Peer, Message.Value);
        Answer(Peer, Message.Code, ErrorNone, 0, nil, '');
      end;
    SmartcardAskStatus:
      begin
        Reader := ReaderAt(Message.Value);
        if Reader = nil then
          Answer(Peer, Message.Code, ErrorNotFound, 0, nil, 'no such reader')
        else
          Answer(Peer, Message.Code, ErrorNone, Reader.Protocol, Reader.Atr, Reader.Name, Reader.State);
      end;
    SmartcardAskWaitChange:
      begin
        Reader := ReaderAt(Message.Value);
        if Reader = nil then
          Answer(Peer, Message.Code, ErrorNotFound, 0, nil, 'no such reader')
        else if Reader.State <> Message.State then
          Answer(Peer, Message.Code, ErrorNone, 0, Reader.Atr, '', Reader.State)
        else
        begin
          Waiter.Peer := Peer;
          Waiter.State := Message.State;
          Waiter.Deadline := UptimeMilliseconds + QWord(Message.Value2);
          Insert(Waiter, Reader.Waiters, Length(Reader.Waiters));
        end;
      end;
    SmartcardDriverRegister:
      begin
        if (Peer.UserId <> 0) and (UserNameOrNumber(Peer.UserId) <> 'driver') then
        begin
          Answer(Peer, Message.Code, ErrorAccessDenied, 0, nil, '');
          Exit;
        end;
        Peer.Driver := TReaderDriver.Create;
        Peer.Driver.Peer := Peer;
        Parts := SmartcardText(Message).Split([#10]);
        if Length(Parts) > 0 then
          Peer.Driver.Device := Parts[0];
        if Length(Parts) > 1 then
          Peer.Driver.Location := Parts[1];
        if Length(Parts) > 2 then
          Peer.Driver.Level := Parts[2];
        for Index := 0 to Message.Value - 1 do
        begin
          Reader := TCardReader.Create;
          Reader.Driver := Peer.Driver;
          Reader.Slot := Index;
          Reader.Name := Format('ccid%d:%s:slot%d', [FReaderNumber, Peer.Driver.Device, Index]);
          FReaders.Add(Reader);
        end;
        Inc(FReaderNumber);
        LogToChannel(ChannelSystem, 'smartcardservice', SeverityInfo, 0, Format('reader %s at %s (%s, %d slot(s))',
          [Peer.Driver.Device, Peer.Driver.Location, Peer.Driver.Level, Message.Value]), ['Reader', Peer.Driver.Device]);
      end;
  else
    Answer(Peer, Message.Code, ErrorUnsupported, 0, nil, 'unknown request');
  end;
end;

procedure TSmartcardServer.HandleDriver(Peer: TSmartcardPeer; const Message: TSmartcardMessage);
var
  Index: LongInt;
  Reader: TCardReader;
  Entry: TPendingAnswer;
begin
  if Message.Code = SmartcardDriverSlotChange then
  begin
    for Index := 0 to FReaders.Count - 1 do
    begin
      Reader := TCardReader(FReaders[Index]);
      if (Reader.Driver = Peer.Driver) and (Reader.Slot = Message.Value) then
      begin
        if Message.State = SmartcardStateAbsent then
        begin
          Reader.Atr := nil;
          Reader.Protocol := -1;
          Reader.Exclusive := nil;
          while Reader.Holders.Count > 0 do
          begin
            TSmartcardPeer(Reader.Holders[0]).Connected := nil;
            Reader.Holders.Delete(0);
          end;
        end;
        if (Message.State <> SmartcardStatePresent) or (Reader.State = SmartcardStateAbsent) then
          Reader.State := Message.State;
        StateChanged(Reader);
      end;
    end;
    Exit;
  end;
  if Length(Peer.Driver.Pending) = 0 then
    Exit;
  Entry := Peer.Driver.Pending[0];
  Delete(Peer.Driver.Pending, 0, 1);
  Reader := Entry.Reader;
  case Message.Code of
    SmartcardDriverPowerOn:
      PoweredOn(Reader, Message);
    SmartcardDriverTransmit:
      Answer(Entry.Peer, SmartcardAskTransmit, Message.Status, 0, SmartcardData(Message), SmartcardText(Message));
  end;
end;

procedure TSmartcardServer.Serve(Peer: TSmartcardPeer);
var
  Message: TSmartcardMessage;
  Status: LongInt;
begin
  repeat
    Status := ReceiveSmartcardMessage(Peer.Channel, 0, Message);
    if (Status = ErrorTimedOut) or (Status = ErrorWouldBlock) then
      Exit;
    if Status <> ErrorNone then
    begin
      Drop(Peer);
      Exit;
    end;
    if Peer.Driver <> nil then
      HandleDriver(Peer, Message)
    else
      HandleProgram(Peer, Message);
  until False;
end;

procedure TSmartcardServer.Run;
var
  Handles: array of Int64;
  Which: Int64;
  Index: LongInt;
begin
  repeat
    Handles := nil;
    SetLength(Handles, FPeers.Count + 1);
    Handles[0] := FPort;
    for Index := 0 to FPeers.Count - 1 do
      Handles[Index + 1] := TSmartcardPeer(FPeers[Index]).Channel;
    Which := WaitForHandles(Handles, TickMilliseconds);
    if Which = 0 then
      Accept
    else if (Which > 0) and (Which <= FPeers.Count) then
      Serve(TSmartcardPeer(FPeers[Which - 1]));
    CheckWaiters;
  until False;
end;

end.
