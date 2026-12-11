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
  Http.ConnectionRace against scripted addresses on a virtual clock:
  each address connects after a given time, fails after one, or never
  answers (a dropped SYN). The race must take the first to connect,
  stagger the starts, start the next at once after a failure, abandon
  the losers, and spend the timeout once for the whole host (the
  freepascal.org page waited three timeouts on a banner host whose
  three addresses all dropped the SYN). Then the family interleaving.
}
unit HttpTest.ConnectionRace;

{$mode objfpc}
{$H+}

interface

procedure TestConnectionRace;

implementation

uses
  SysUtils,
  TestChecks,
  Http.Transports,
  Http.ConnectAborts,
  Http.ConnectionRace;

const
  Never = -1;

type
  TScriptedAddress = record
    { Milliseconds after its start that it connects or fails (Never). }
    ConnectsAfter: Int64;
    FailsAfter: Int64;
    FailsAtOnce: Boolean;
    StartedAt: Int64;
    Started: Boolean;
    Abandoned: Boolean;
  end;

  TScriptedRace = class(TConnectionRaceDriver)
  public
    Clock: Int64;
    Addresses: array of TScriptedAddress;
    procedure Add(ConnectsAfter, FailsAfter: Int64; FailsAtOnce: Boolean = False);
    function StartAttempt(Index: Integer): Boolean; override;
    function PollAttempt(Index: Integer; WaitMilliseconds: Int64): TConnectAttemptState; override;
    procedure AbandonAttempt(Index: Integer); override;
    function NowMilliseconds: Int64; override;
    function StateAt(Index: Integer; Time: Int64): TConnectAttemptState;
  end;

  { Canceled from CancelAt on (the fetch's cancel token). }
  TCanceledRace = class(TScriptedRace)
  public
    CancelAt: Int64;
    function Canceled: Boolean; override;
  end;

  { A transport that only notes Shutdown. }
  TNotedTransport = class(THttpTransport)
  public
    WasShutDown: Boolean;
    function Read(Buffer: Pointer; Count: PtrUInt): Int64; override;
    function Write(Buffer: Pointer; Count: PtrUInt): Boolean; override;
    procedure Shutdown; override;
    procedure Close; override;
  end;

function TCanceledRace.Canceled: Boolean;
begin
  Result := Clock >= CancelAt;
end;

function TNotedTransport.Read(Buffer: Pointer; Count: PtrUInt): Int64;
begin
  Result := 0;
end;

function TNotedTransport.Write(Buffer: Pointer; Count: PtrUInt): Boolean;
begin
  Result := False;
end;

procedure TNotedTransport.Shutdown;
begin
  WasShutDown := True;
end;

procedure TNotedTransport.Close;
begin
end;

{ A fetch canceled while it connects ends the race within a slice, and
  one canceled in its handshake shuts the watched transport down. }
procedure TestConnectCancel;
var
  Race: TCanceledRace;
  Winner: Integer;
  Outcome: TConnectionRaceOutcome;
  Abort: THttpConnectAbort;
  Transport, Later: TNotedTransport;
begin
  Race := TCanceledRace.Create;
  Race.CancelAt := 1000;
  Race.Add(Never, Never);
  Race.Add(Never, Never);
  Outcome := RaceConnections(Race, 2, 60000, 250, Winner);
  Check((Outcome = RaceCanceled) and (Race.Clock < 1000 + RaceCancelSliceMilliseconds) and
    Race.Addresses[0].Abandoned and Race.Addresses[1].Abandoned,
    'connection race: a cancel ends it within a slice (at ' + IntToStr(Race.Clock) + ' ms)');
  Race.Free;

  Abort := THttpConnectAbort.Create;
  Transport := TNotedTransport.Create;
  Later := TNotedTransport.Create;
  try
    Abort.Watch(Transport);
    Check(not Abort.Canceled and not Transport.WasShutDown, 'connect abort: watching does nothing by itself');
    Abort.Abort;
    Check(Abort.Canceled and Abort.CanceledFlag^ and Transport.WasShutDown,
      'connect abort: aborting shuts the watched transport down');
    Abort.Unwatch;
    Abort.Watch(Later);
    Check(Later.WasShutDown, 'connect abort: a transport watched after the abort is shut down at once');
    Abort.Unwatch;
    Check(ConnectAborted(Abort) and not ConnectAborted(nil), 'connect abort: ConnectAborted');
  finally
    Later.Free;
    Transport.Free;
    Abort.Free;
  end;
end;

procedure TScriptedRace.Add(ConnectsAfter, FailsAfter: Int64; FailsAtOnce: Boolean);
begin
  SetLength(Addresses, Length(Addresses) + 1);
  Addresses[High(Addresses)] := Default(TScriptedAddress);
  Addresses[High(Addresses)].ConnectsAfter := ConnectsAfter;
  Addresses[High(Addresses)].FailsAfter := FailsAfter;
  Addresses[High(Addresses)].FailsAtOnce := FailsAtOnce;
end;

function TScriptedRace.StartAttempt(Index: Integer): Boolean;
begin
  Addresses[Index].Started := True;
  Addresses[Index].StartedAt := Clock;
  Result := not Addresses[Index].FailsAtOnce;
end;

function TScriptedRace.StateAt(Index: Integer; Time: Int64): TConnectAttemptState;
var
  Elapsed: Int64;
begin
  Elapsed := Time - Addresses[Index].StartedAt;
  if (Addresses[Index].ConnectsAfter <> Never) and (Elapsed >= Addresses[Index].ConnectsAfter) then
    Exit(AttemptConnected);
  if (Addresses[Index].FailsAfter <> Never) and (Elapsed >= Addresses[Index].FailsAfter) then
    Exit(AttemptFailed);
  Result := AttemptPending;
end;

{ Advances the clock to when the attempt finishes, or by the wait. }
function TScriptedRace.PollAttempt(Index: Integer; WaitMilliseconds: Int64): TConnectAttemptState;
var
  Step: Int64;
begin
  Step := 0;
  repeat
    Result := StateAt(Index, Clock);
    if (Result <> AttemptPending) or (Step >= WaitMilliseconds) then
      Exit;
    Inc(Clock);
    Inc(Step);
  until False;
end;

procedure TScriptedRace.AbandonAttempt(Index: Integer);
begin
  Addresses[Index].Abandoned := True;
end;

function TScriptedRace.NowMilliseconds: Int64;
begin
  Result := Clock;
end;

procedure TestConnectionRace;
var
  Race: TScriptedRace;
  Winner: Integer;
  Outcome: TConnectionRaceOutcome;
  Families: TAddressFamilyList;
  Order: TAddressOrder;
  Text: string;
  Index: Integer;
begin
  { The first answers quickly: the second is never started. }
  Race := TScriptedRace.Create;
  Race.Add(40, Never);
  Race.Add(10, Never);
  Outcome := RaceConnections(Race, 2, 60000, 250, Winner);
  Check((Outcome = RaceConnected) and (Winner = 0) and not Race.Addresses[1].Started,
    'connection race: a quick first address wins alone');
  Race.Free;

  { The first drops the SYN: the second starts 250 ms later and wins. }
  Race := TScriptedRace.Create;
  Race.Add(Never, Never);
  Race.Add(30, Never);
  Outcome := RaceConnections(Race, 2, 60000, 250, Winner);
  Check((Outcome = RaceConnected) and (Winner = 1) and (Race.Addresses[1].StartedAt = 250) and
    (Race.Clock = 280) and Race.Addresses[0].Abandoned,
    'connection race: a silent address hands over after the attempt delay (at ' + IntToStr(Race.Clock) + ' ms)');
  Race.Free;

  { The first is slow but still wins over the second it overlapped. }
  Race := TScriptedRace.Create;
  Race.Add(400, Never);
  Race.Add(1000, Never);
  Outcome := RaceConnections(Race, 2, 60000, 250, Winner);
  Check((Outcome = RaceConnected) and (Winner = 0) and Race.Addresses[1].Started and
    Race.Addresses[1].Abandoned and (Race.Clock = 400),
    'connection race: an earlier attempt still pending can win; the later one is abandoned');
  Race.Free;

  { Refused at once, then refused later: the next starts right away. }
  Race := TScriptedRace.Create;
  Race.Add(Never, Never, True);
  Race.Add(Never, 20);
  Race.Add(15, Never);
  Outcome := RaceConnections(Race, 3, 60000, 250, Winner);
  Check((Outcome = RaceConnected) and (Winner = 2) and (Race.Addresses[2].StartedAt = 20) and (Race.Clock = 35),
    'connection race: failures start the next address without waiting (at ' + IntToStr(Race.Clock) + ' ms)');
  Race.Free;

  { Every address refuses: a failure, not a timeout. }
  Race := TScriptedRace.Create;
  Race.Add(Never, 5);
  Race.Add(Never, Never, True);
  Outcome := RaceConnections(Race, 2, 60000, 250, Winner);
  Check((Outcome = RaceFailed) and (Winner = -1) and (Race.Clock = 5), 'connection race: all refused fails at once');
  Race.Free;

  { Three silent addresses: one timeout for the host, every attempt
    started and abandoned. }
  Race := TScriptedRace.Create;
  Race.Add(Never, Never);
  Race.Add(Never, Never);
  Race.Add(Never, Never);
  Outcome := RaceConnections(Race, 3, 60000, 250, Winner);
  Check((Outcome = RaceTimedOut) and (Race.Clock = 60000) and Race.Addresses[2].Started and
    Race.Addresses[0].Abandoned and Race.Addresses[1].Abandoned and Race.Addresses[2].Abandoned,
    'connection race: silent addresses cost the timeout once (' + IntToStr(Race.Clock) + ' ms)');
  Race.Free;

  TestConnectCancel;

  { The families alternate, each in its own order. }
  Families := nil;
  SetLength(Families, 5);
  Families[0] := 10;
  Families[1] := 10;
  Families[2] := 10;
  Families[3] := 2;
  Families[4] := 2;
  Order := InterleaveAddressFamilies(Families);
  Text := '';
  for Index := 0 to High(Order) do
    Text := Text + IntToStr(Order[Index]);
  Check(Text = '03142', 'connection race: address families interleaved (' + Text + ')');
  Families[0] := 2;
  Families[1] := 10;
  Families[2] := 2;
  Families[3] := 2;
  Families[4] := 2;
  Order := InterleaveAddressFamilies(Families);
  Text := '';
  for Index := 0 to High(Order) do
    Text := Text + IntToStr(Order[Index]);
  Check(Text = '01234', 'connection race: a lone second family goes second (' + Text + ')');
end;

end.
