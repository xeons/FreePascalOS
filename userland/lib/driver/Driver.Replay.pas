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
  The replay bus: a recorded device (Driver.Recording) played back to a
  driver, which runs as if it had the device. Each register access must
  be the next recorded one (same kind, resource, offset and width; a
  write the same value) and gets the recorded answer; anything else is
  a divergence (EReplayDivergence, naming the recording's line), which
  is what a replay test looks for: a driver change that makes it treat
  the device differently.

  Recorded interrupts come when the replay reaches them: DeliverDue
  takes each due one and calls the driver's InterruptFired, as the host
  does for a real one. A test drives requests itself (Driver.Objects)
  between deliveries and checks at the end that the whole recording
  was played (Finished).
}
unit Driver.Replay;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  Driver.Bus,
  Driver.Objects,
  Driver.Recording;

type
  EReplayDivergence = class(Exception);

  TReplayBus = class(TDeviceBus)
  private
    FRecording: TBusRecording;
    FPosition: LongInt;
    FInterrupts: array[0..GrantMaximumResources - 1] of TDeviceInterrupt;
    function Expect(Kind: TBusEventKind; Index: LongWord; Offset: QWord; Width: LongWord): TBusEvent;
    procedure Diverge(const What: string);
  public
    constructor Create(Recording: TBusRecording);
    function Describe(out Description: TAbiGrantDescription): LongInt; override;
    function ReadRegister(Index: LongWord; Offset: QWord; Width: LongWord; out Value: QWord): LongInt; override;
    function WriteRegister(Index: LongWord; Offset: QWord; Width: LongWord; Value: QWord): LongInt; override;
    function ConnectInterrupt(Index: LongWord; out Interrupt: TDeviceInterrupt): LongInt; override;
    { The next event is an interrupt of a connected line. }
    function InterruptIsDue: Boolean;
    { Delivers every due interrupt to Driver; how many. }
    function DeliverDue(Driver: TDriver): LongInt;
    function Finished: Boolean;
    property Position: LongInt read FPosition;
  end;

implementation

type
  TReplayInterrupt = class(TDeviceInterrupt)
  private
    FBus: TReplayBus;
  public
    constructor Create(Bus: TReplayBus; AIndex: LongWord);
    function Take(out Count: QWord): LongInt; override;
    function Acknowledge: LongInt; override;
  end;

constructor TReplayBus.Create(Recording: TBusRecording);
begin
  inherited Create;
  FRecording := Recording;
end;

procedure TReplayBus.Diverge(const What: string);
var
  Expected: string;
begin
  if FPosition < FRecording.Count then
    Expected := Format('line %d: "%s"', [FRecording[FPosition].Line, BusEventText(FRecording[FPosition])])
  else
    Expected := 'the end of the recording';
  raise EReplayDivergence.CreateFmt('replay diverged: the driver did "%s", the recording has %s',
    [What, Expected]);
end;

function TReplayBus.Expect(Kind: TBusEventKind; Index: LongWord; Offset: QWord; Width: LongWord): TBusEvent;
var
  Wanted: TBusEvent;
begin
  Wanted := BusEvent(Kind, Index, Offset, Width, 0, 0);
  if FPosition >= FRecording.Count then
    Diverge(BusEventText(Wanted));
  Result := FRecording[FPosition];
  if (Result.Kind <> Kind) or (Result.Index <> Index) or (Result.Offset <> Offset) or (Result.Width <> Width) then
    Diverge(BusEventText(Wanted));
  Inc(FPosition);
end;

function TReplayBus.Describe(out Description: TAbiGrantDescription): LongInt;
begin
  Description := FRecording.Description;
  if FRecording.HasDescription then
    Result := ErrorNone
  else
    Result := ErrorNotFound;
end;

function TReplayBus.ReadRegister(Index: LongWord; Offset: QWord; Width: LongWord; out Value: QWord): LongInt;
var
  Event: TBusEvent;
begin
  Event := Expect(BusRead, Index, Offset, Width);
  Value := Event.Value;
  Result := Event.Status;
end;

function TReplayBus.WriteRegister(Index: LongWord; Offset: QWord; Width: LongWord; Value: QWord): LongInt;
var
  Event: TBusEvent;
begin
  if (FPosition < FRecording.Count) and (FRecording[FPosition].Kind = BusWrite) and
     (FRecording[FPosition].Value <> Value) then
    Diverge(BusEventText(BusEvent(BusWrite, Index, Offset, Width, Value, 0)));
  Event := Expect(BusWrite, Index, Offset, Width);
  Result := Event.Status;
end;

function TReplayBus.ConnectInterrupt(Index: LongWord; out Interrupt: TDeviceInterrupt): LongInt;
var
  Event: TBusEvent;
begin
  Interrupt := nil;
  Event := Expect(BusConnect, Index, 0, 0);
  Result := Event.Status;
  if Result <> ErrorNone then
    Exit;
  if Index >= GrantMaximumResources then
    Diverge('connect beyond the resources');
  Interrupt := TReplayInterrupt.Create(Self, Index);
  FInterrupts[Index] := Interrupt;
end;

function TReplayBus.InterruptIsDue: Boolean;
begin
  Result := (FPosition < FRecording.Count) and (FRecording[FPosition].Kind = BusInterrupt) and
    (FRecording[FPosition].Index < GrantMaximumResources) and (FInterrupts[FRecording[FPosition].Index] <> nil);
end;

function TReplayBus.DeliverDue(Driver: TDriver): LongInt;
var
  Interrupt: TDeviceInterrupt;
  Count: QWord;
begin
  Result := 0;
  while InterruptIsDue do
  begin
    Interrupt := FInterrupts[FRecording[FPosition].Index];
    Interrupt.Take(Count);
    Driver.InterruptFired(Interrupt, Count);
    Inc(Result);
  end;
end;

function TReplayBus.Finished: Boolean;
begin
  Result := FPosition >= FRecording.Count;
end;

constructor TReplayInterrupt.Create(Bus: TReplayBus; AIndex: LongWord);
begin
  inherited Create;
  FBus := Bus;
  Index := AIndex;
end;

function TReplayInterrupt.Take(out Count: QWord): LongInt;
begin
  Count := 0;
  Result := ErrorNone;
  if (FBus.FPosition < FBus.FRecording.Count) and (FBus.FRecording[FBus.FPosition].Kind = BusInterrupt) and
     (FBus.FRecording[FBus.FPosition].Index = Index) then
  begin
    Count := FBus.FRecording[FBus.FPosition].Value;
    Inc(FBus.FPosition);
  end;
end;

function TReplayInterrupt.Acknowledge: LongInt;
begin
  Result := FBus.Expect(BusAcknowledge, Index, 0, 0).Status;
end;

end.
