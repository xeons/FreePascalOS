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
  The driver host's dispatcher: one thread that answers the relay's
  control channel and serves the request stream for a TDriver.

  It waits on the control channel, the submission ring's event (after
  telling the ring it sleeps), the driver's interrupt objects and the
  driver's next timer and its bus's completions (a USB interface's bus
  ring), then: reads every control message (Hello, AddDevice,
  StartDevice, SetupStream, StopDevice, SurpriseRemoved, Ping,
  OpenClient, CloseClient; anything else is answered ErrorUnsupported),
  takes the submitted requests and cancels to the driver, takes
  interrupts, the bus's completions, runs due timers, sends completions
  that waited for room and the driver's new restart record.

  AddDevice's bus kind says which bus the grant is: a device's
  resources (TGrantBus), a USB interface (TGrantUsbBus, its ring
  opened at once), an I2C device (TGrantI2cBus, the same), a HID
  collection (TGrantHidBus, the same) or a PCI function (TGrantPciBus,
  protocol 1.5).

  Under DriverCheckStrictProtocol (driver.check=) a malformed message
  from the relay ends the host instead of being answered with an error.
  The host ends (Run returns) when the channel breaks or after a
  StopDevice it answered; the relay ends the process itself if it hangs.
}
unit Driver.Host;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  Driver.Bus,
  Driver.Objects,
  Driver.Stream;

type
  TDriverHost = class
  private
    FChannel: Int64;
    FDriver: TDriver;
    FBus: TDeviceBus;
    FStream: TRequestStream;
    FBuffer: array of Byte;
    FNextSequence: LongWord;
    FCheckFlags: LongWord;
    FEnding: Boolean;
    FExitCode: LongInt;
    procedure Answer(const Header: TAbiDriverMessageHeader; Status: LongInt; Body: Pointer; BodyBytes: LongWord);
    procedure Send(Kind: LongWord; Body: Pointer; Bytes: LongWord);
    procedure Malformed(const What: string);
    procedure TakeHello(const Header: TAbiDriverMessageHeader; Length: QWord);
    procedure TakeAddDevice(const Header: TAbiDriverMessageHeader; Length: QWord; const Handles: array of Int64;
      HandleCount: QWord);
    procedure TakeStartDevice(const Header: TAbiDriverMessageHeader);
    procedure TakeSetupStream(const Header: TAbiDriverMessageHeader; Length: QWord; const Handles: array of Int64;
      HandleCount: QWord);
    procedure TakeStopDevice(const Header: TAbiDriverMessageHeader; Length: QWord);
    procedure TakeClient(const Header: TAbiDriverMessageHeader; Length: QWord);
    procedure ReadControlMessages;
    procedure ServeRequests;
    procedure TakeInterrupts;
    procedure SaveRecordIfChanged;
    function WaitTimeout: Int64;
  public
    constructor Create(Channel: Int64; Driver: TDriver);
    destructor Destroy; override;
    { Serves until the channel breaks or the device is stopped; the
      host's exit code. }
    function Run: LongInt;
    property CheckFlags: LongWord read FCheckFlags;
  end;

{ The host's clock: uptime in milliseconds, as request deadlines are. }
function HostUptime: QWord;

implementation

uses
  DriverRings,
  Sys.Objects,
  Sys.Time,
  Driver.GrantBus,
  Driver.GrantUsbBus,
  Driver.GrantI2cBus,
  Driver.GrantHidBus,
  Driver.GrantPciBus;

const
  OurLowestMajor = 1;
  OurHighestMajor = 1;
  OurMinor = 1;
  MaximumWaitMilliseconds = 1000;

function HostUptime: QWord;
begin
  Result := UptimeMilliseconds;
end;

constructor TDriverHost.Create(Channel: Int64; Driver: TDriver);
begin
  inherited Create;
  FChannel := Channel;
  FDriver := Driver;
  SetLength(FBuffer, MaximumMessageBytes);
end;

destructor TDriverHost.Destroy;
begin
  FStream.Free;
  FBus.Free;
  inherited Destroy;
end;

procedure TDriverHost.Send(Kind: LongWord; Body: Pointer; Bytes: LongWord);
var
  Header: PAbiDriverMessageHeader;
begin
  Header := PAbiDriverMessageHeader(Body);
  Header^.Size := Bytes;
  Header^.Kind := Kind;
  Inc(FNextSequence);
  Header^.Sequence := FNextSequence;
  if SendMessage(FChannel, Body, Bytes, []) <> ErrorNone then
    FEnding := True;
end;

procedure TDriverHost.Answer(const Header: TAbiDriverMessageHeader; Status: LongInt; Body: Pointer;
  BodyBytes: LongWord);
var
  Plain: TAbiDriverMessageHeader;
  Reply: PAbiDriverMessageHeader;
begin
  if Body = nil then
  begin
    Plain := Default(TAbiDriverMessageHeader);
    Body := @Plain;
    BodyBytes := SizeOf(Plain);
  end;
  Reply := PAbiDriverMessageHeader(Body);
  Reply^.Answers := Header.Sequence;
  Reply^.Status := Status;
  Send(Header.Kind, Body, BodyBytes);
end;

procedure TDriverHost.Malformed(const What: string);
begin
  if (FCheckFlags and DriverCheckStrictProtocol) <> 0 then
  begin
    WriteLn(StdErr, 'driverhost: malformed message from the relay: ', What);
    FEnding := True;
    FExitCode := 3;
  end;
end;

procedure TDriverHost.TakeHello(const Header: TAbiDriverMessageHeader; Length: QWord);
var
  Hello: TAbiDriverHello;
  Reply: TAbiDriverHelloAnswer;
begin
  if Length < SizeOf(Hello) then
  begin
    Malformed('short hello');
    Answer(Header, ErrorInvalidArgument, nil, 0);
    Exit;
  end;
  Move(FBuffer[0], Hello, SizeOf(Hello));
  FCheckFlags := Hello.CheckFlags;
  FDriver.CheckFlags := Hello.CheckFlags;
  Reply := Default(TAbiDriverHelloAnswer);
  Reply.LowestMajor := OurLowestMajor;
  Reply.HighestMajor := OurHighestMajor;
  Reply.Minor := OurMinor;
  StrPLCopy(@Reply.DriverName[0], FDriver.Name, DriverNameLength - 1);
  StrPLCopy(@Reply.DriverVersion[0], FDriver.Version, DriverVersionLength - 1);
  if ChooseProtocolMajor(OurLowestMajor, OurHighestMajor, Hello.OldestMajor, Hello.ProtocolMajor) = 0 then
  begin
    Answer(Header, ErrorUnsupported, @Reply, SizeOf(Reply));
    FEnding := True;
    Exit;
  end;
  Answer(Header, ErrorNone, @Reply, SizeOf(Reply));
end;

procedure TDriverHost.TakeAddDevice(const Header: TAbiDriverMessageHeader; Length: QWord;
  const Handles: array of Int64; HandleCount: QWord);
var
  Add: TAbiDriverAddDevice;
  RestartRecord: TBytes;
  Status: LongInt;
begin
  if (Length < SizeOf(Add)) or (HandleCount <> 1) or (Handles[0] < 0) or (FBus <> nil) then
  begin
    Malformed('add device');
    Answer(Header, ErrorInvalidArgument, nil, 0);
    Exit;
  end;
  Move(FBuffer[0], Add, SizeOf(Add));
  if Add.RestartRecordBytes > Length - SizeOf(Add) then
  begin
    Malformed('restart record');
    Answer(Header, ErrorInvalidArgument, nil, 0);
    Exit;
  end;
  RestartRecord := nil;
  if Add.RestartRecordBytes > 0 then
  begin
    SetLength(RestartRecord, Add.RestartRecordBytes);
    Move(FBuffer[SizeOf(Add)], RestartRecord[0], Add.RestartRecordBytes);
  end;
  Add.Identifier[DriverIdentifierLength - 1] := #0;
  if Add.BusKind = DriverBusUsbInterface then
  begin
    FBus := TGrantUsbBus.Create(Handles[0]);
    Status := TGrantUsbBus(FBus).Open;
    if Status <> ErrorNone then
    begin
      WriteLn(StdErr, 'driverhost: the USB interface''s bus ring could not be opened (error ', Status, ')');
      Answer(Header, Status, nil, 0);
      Exit;
    end;
  end
  else if Add.BusKind = DriverBusI2cDevice then
  begin
    FBus := TGrantI2cBus.Create(Handles[0]);
    Status := TGrantI2cBus(FBus).Open;
    if Status <> ErrorNone then
    begin
      WriteLn(StdErr, 'driverhost: the I2C device''s bus ring could not be opened (error ', Status, ')');
      Answer(Header, Status, nil, 0);
      Exit;
    end;
  end
  else if Add.BusKind = DriverBusHidCollection then
  begin
    FBus := TGrantHidBus.Create(Handles[0]);
    Status := TGrantHidBus(FBus).Open;
    if Status <> ErrorNone then
    begin
      WriteLn(StdErr, 'driverhost: the HID collection''s bus ring could not be opened (error ', Status, ')');
      Answer(Header, Status, nil, 0);
      Exit;
    end;
  end
  else if Add.BusKind = DriverBusResources then
    FBus := TGrantBus.Create(Handles[0])
  else if Add.BusKind = DriverBusPciFunction then
    FBus := TGrantPciBus.Create(Handles[0])
  else
  begin
    CloseHandle(Handles[0]);
    Answer(Header, ErrorUnsupported, nil, 0);
    Exit;
  end;
  Status := FDriver.AddDevice(FBus, StrPas(@Add.Identifier[0]), Add.Generation, RestartRecord);
  Answer(Header, Status, nil, 0);
end;

procedure TDriverHost.TakeStartDevice(const Header: TAbiDriverMessageHeader);
var
  Classes: TClassDeviceList;
  Reply: TAbiDriverStartAnswer;
  Status: LongInt;
  Index: LongInt;
begin
  Classes := Default(TClassDeviceList);
  if FBus = nil then
    Status := ErrorNoDevice
  else
    Status := FDriver.StartDevice(Classes);
  Reply := Default(TAbiDriverStartAnswer);
  if Classes.Count > DriverMaximumClassDevices then
    Classes.Count := DriverMaximumClassDevices;
  Reply.ClassDeviceCount := Classes.Count;
  for Index := 0 to LongInt(Classes.Count) - 1 do
    Reply.Classes[Index] := Classes.Classes[Index];
  Answer(Header, Status, @Reply, SizeOf(Reply));
end;

procedure TDriverHost.TakeSetupStream(const Header: TAbiDriverMessageHeader; Length: QWord;
  const Handles: array of Int64; HandleCount: QWord);
var
  Setup: TAbiDriverSetupStream;
  Index: LongInt;
begin
  if (Length < SizeOf(Setup)) or (HandleCount <> 3) or (Handles[0] < 0) or (Handles[1] < 0) or (Handles[2] < 0) or
     (FStream <> nil) then
  begin
    Malformed('setup stream');
    for Index := 0 to LongInt(HandleCount) - 1 do
      if Handles[Index] >= 0 then
        CloseHandle(Handles[Index]);
    Answer(Header, ErrorInvalidArgument, nil, 0);
    Exit;
  end;
  Move(FBuffer[0], Setup, SizeOf(Setup));
  FStream := TRequestStream.Create;
  if not FStream.Open(Handles[0], Handles[1], Handles[2], Setup.SectionBytes, Setup.EntryCount) then
  begin
    FreeAndNil(FStream);
    Malformed('ring section');
    Answer(Header, ErrorInvalidArgument, nil, 0);
    Exit;
  end;
  FDriver.Completer := FStream;
  Answer(Header, ErrorNone, nil, 0);
end;

procedure TDriverHost.TakeStopDevice(const Header: TAbiDriverMessageHeader; Length: QWord);
var
  Stop: TAbiDriverStopDevice;
begin
  Stop := Default(TAbiDriverStopDevice);
  if Length >= SizeOf(Stop) then
    Move(FBuffer[0], Stop, SizeOf(Stop));
  FDriver.StopDevice(Stop.Reason);
  SaveRecordIfChanged;
  if FStream <> nil then
    FStream.Flush;
  Answer(Header, ErrorNone, nil, 0);
  FEnding := True;
end;

procedure TDriverHost.TakeClient(const Header: TAbiDriverMessageHeader; Length: QWord);
var
  Client: TAbiDriverOpenClient;
begin
  if Length < SizeOf(Client) then
  begin
    Malformed('client');
    Answer(Header, ErrorInvalidArgument, nil, 0);
    Exit;
  end;
  Move(FBuffer[0], Client, SizeOf(Client));
  if Header.Kind = DriverMessageOpenClient then
    FDriver.OpenClient(Client.Context, Client.ProcessId, Client.UserId)
  else
    FDriver.CloseClient(Client.Context);
  Answer(Header, ErrorNone, nil, 0);
end;

procedure TDriverHost.ReadControlMessages;
var
  Length: QWord;
  Handles: array[0..MaximumMessageHandles - 1] of Int64;
  HandleCount: QWord;
  Status: LongInt;
  Header: TAbiDriverMessageHeader;
  Index: LongInt;
begin
  while not FEnding do
  begin
    Status := ReceiveMessage(FChannel, @FBuffer[0], System.Length(FBuffer), Length, Handles, HandleCount);
    if Status = ErrorWouldBlock then
      Exit;
    if Status <> ErrorNone then
    begin
      FEnding := True;
      Exit;
    end;
    if (Length < SizeOf(Header)) then
    begin
      Malformed('short header');
      Continue;
    end;
    Move(FBuffer[0], Header, SizeOf(Header));
    case Header.Kind of
      DriverMessageHello: TakeHello(Header, Length);
      DriverMessageAddDevice: TakeAddDevice(Header, Length, Handles, HandleCount);
      DriverMessageStartDevice: TakeStartDevice(Header);
      DriverMessageSetupStream: TakeSetupStream(Header, Length, Handles, HandleCount);
      DriverMessageStopDevice: TakeStopDevice(Header, Length);
      DriverMessageSurpriseRemoved:
        begin
          FDriver.SurpriseRemoved;
          if FStream <> nil then
            FStream.Flush;
          Answer(Header, ErrorNone, nil, 0);
          FEnding := True;
        end;
      DriverMessagePing: Answer(Header, ErrorNone, nil, 0);
      DriverMessageSuspend: Answer(Header, FDriver.Suspend, nil, 0);
      DriverMessageResume:
        begin
          FDriver.Resume;
          Answer(Header, ErrorNone, nil, 0);
        end;
      DriverMessageOpenClient, DriverMessageCloseClient: TakeClient(Header, Length);
    else
      begin
        for Index := 0 to LongInt(HandleCount) - 1 do
          if Handles[Index] >= 0 then
            CloseHandle(Handles[Index]);
        Answer(Header, ErrorUnsupported, nil, 0);
      end;
    end;
  end;
end;

procedure TDriverHost.ServeRequests;
var
  Request: TDriverRequest;
  BadBuffer: Boolean;
  Taken: LongInt;
begin
  if FStream = nil then
    Exit;
  Taken := 0;
  while (Taken < DriverRingEntries) and (FStream.Take(Request, BadBuffer) = RingTaken) do
  begin
    Inc(Taken);
    if Request.Entry.Operation = DriverRequestCancel then
      FDriver.Cancel(Request.Entry.RequestId)
    else if BadBuffer or not (Request.Entry.Operation in [DriverRequestRead, DriverRequestWrite,
      DriverRequestControl]) then
      FStream.Complete(Request, ErrorInvalidArgument, 0)
    else
      FDriver.StartRequest(Request);
  end;
  if FStream.Violation then
  begin
    Malformed('submission ring index');
    FEnding := FEnding or ((FCheckFlags and DriverCheckStrictProtocol) <> 0);
  end;
end;

procedure TDriverHost.TakeInterrupts;
var
  Index: LongInt;
  Interrupt: TDeviceInterrupt;
  Count: QWord;
begin
  for Index := 0 to FDriver.InterruptCount - 1 do
  begin
    Interrupt := FDriver.InterruptAt(Index);
    if (Interrupt <> nil) and (Interrupt.Take(Count) = ErrorNone) and (Count > 0) then
      FDriver.InterruptFired(Interrupt, Count);
  end;
end;

procedure TDriverHost.SaveRecordIfChanged;
var
  RecordBytes: TBytes;
  Message: TBytes;
  Save: TAbiDriverSaveRestartRecord;
begin
  if not FDriver.RecordChanged or not FDriver.TakeRestartRecord(RecordBytes) then
    Exit;
  if Length(RecordBytes) > DriverRestartRecordBytes then
    Exit;
  Save := Default(TAbiDriverSaveRestartRecord);
  Save.Bytes := Length(RecordBytes);
  SetLength(Message, SizeOf(Save) + Length(RecordBytes));
  Move(Save, Message[0], SizeOf(Save));
  if Length(RecordBytes) > 0 then
    Move(RecordBytes[0], Message[SizeOf(Save)], Length(RecordBytes));
  Send(DriverMessageSaveRestartRecord, @Message[0], Length(Message));
end;

function TDriverHost.WaitTimeout: Int64;
var
  Due: QWord;
  Now: QWord;
begin
  Result := MaximumWaitMilliseconds;
  Due := FDriver.NextTimer;
  if Due = 0 then
    Exit;
  Now := HostUptime;
  if Due <= Now then
    Exit(0);
  if Due - Now < QWord(Result) then
    Result := Int64(Due - Now);
end;

function TDriverHost.Run: LongInt;
var
  Handles: array of Int64;
  Count: LongInt;
  Index: LongInt;
  Interrupt: TDeviceInterrupt;
  Timeout: Int64;
  Now: QWord;
begin
  FExitCode := 0;
  while not FEnding do
  begin
    SetLength(Handles, 4 + FDriver.InterruptCount);
    Count := 0;
    Handles[Count] := FChannel;
    Inc(Count);
    Timeout := WaitTimeout;
    if FStream <> nil then
    begin
      Handles[Count] := FStream.SubmitEvent;
      Inc(Count);
      if not FStream.PrepareToSleep then
        Timeout := 0;
    end;
    if (FBus <> nil) and (FBus.EventHandle >= 0) then
    begin
      Handles[Count] := FBus.EventHandle;
      Inc(Count);
      if not FBus.PrepareToSleep then
        Timeout := 0;
    end;
    if FDriver.ServiceWaitHandle >= 0 then
    begin
      Handles[Count] := FDriver.ServiceWaitHandle;
      Inc(Count);
    end;
    for Index := 0 to FDriver.InterruptCount - 1 do
    begin
      Interrupt := FDriver.InterruptAt(Index);
      if (Interrupt <> nil) and (Interrupt.WaitHandle >= 0) then
      begin
        Handles[Count] := Interrupt.WaitHandle;
        Inc(Count);
      end;
    end;
    if (FStream <> nil) and (FStream.WaitingCount > 0) and (Timeout > 1) then
      Timeout := 1;
    if Timeout > 0 then
      WaitForHandles(Copy(Handles, 0, Count), Timeout);
    NoteHostWake;
    if FStream <> nil then
      FStream.Woken;
    if FBus <> nil then
      FBus.Woken;
    ReadControlMessages;
    if FEnding then
      Break;
    TakeInterrupts;
    ServeRequests;
    if FBus <> nil then
      FDriver.ServeBus;
    FDriver.ServeService;
    Now := HostUptime;
    if (FDriver.NextTimer <> 0) and (FDriver.NextTimer <= Now) then
      FDriver.TimerDue(Now);
    if FStream <> nil then
      FStream.Flush;
    SaveRecordIfChanged;
  end;
  Result := FExitCode;
end;

end.
