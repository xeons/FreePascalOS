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
  The checker and fault injection for user-mode drivers, from the
  kernel options:

    driver.check=NAME[,NAME...]   (or "all") runs those drivers under
        the checker: strict protocol (the first violation ends the
        host), deadlines a quarter as long, every refused grant call
        logged, and the page heap in the host (the driver service starts
        it with HEAP_CHECKS=pages).
    driver.inject=NAME:RULE[,RULE...][;NAME:...]   faults the relay
        makes for that driver:
          crash-every=SECONDS    end the host on a timer
          hang-at=MESSAGE        drop the answer to that control message
                                 (hello, add, start, setup, stop, ping,
                                 open, close, or its number)
          request-fail=N         the Nth request fails (ErrorIo)
          interrupt-lose=N       drop the Nth interrupt delivery
          interrupt-spurious=N   deliver one more after the Nth

  The same rules can be set while the system runs (drivers inject,
  ControlRelayInject).
}
unit Relay.Options;

{$mode objfpc}

interface

uses
  Relay.Types;

{ Sets Relay's checking flags and injection from the kernel options. }
procedure ApplyDriverOptions(Relay: PRelay);
{ Rules as above (no NAME:); False if one is not understood (nothing is
  changed then). Empty rules clear the injection. }
function SetInjectionRules(Relay: PRelay; Rules: PChar): Boolean;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Abi.SystemCalls,
  Kernel.Clock,
  Kernel.Options;

const
  OptionCapacity = 256;

function IsSeparator(Character: Char; Separators: PChar): Boolean;
var
  Index: Integer;
begin
  Index := 0;
  while Separators[Index] <> #0 do
  begin
    if Character = Separators[Index] then
      Exit(True);
    Inc(Index);
  end;
  Result := Character = #0;
end;

{ The next item of Text from Position up to one of Separators, into
  Item; False at the end. }
function NextItem(Text: PChar; var Position: Integer; Separators: PChar; Item: PChar; Capacity: Integer): Boolean;
var
  Length: Integer;
begin
  if Text[Position] = #0 then
    Exit(False);
  Length := 0;
  while not IsSeparator(Text[Position], Separators) do
  begin
    if Length < Capacity - 1 then
    begin
      Item[Length] := Text[Position];
      Inc(Length);
    end;
    Inc(Position);
  end;
  Item[Length] := #0;
  if Text[Position] <> #0 then
    Inc(Position);
  Result := True;
end;

function ParseNumber(Text: PChar; out Value: QWord): Boolean;
var
  Index: Integer;
begin
  Value := 0;
  Index := 0;
  if Text[0] = #0 then
    Exit(False);
  while Text[Index] <> #0 do
  begin
    { Up to 15 digits: no overflow. }
    if not (Text[Index] in ['0'..'9']) or (Index >= 15) then
      Exit(False);
    Value := Value * 10 + QWord(Ord(Text[Index]) - Ord('0'));
    Inc(Index);
  end;
  Result := True;
end;

function MessageKindOfName(Name: PChar; out Kind: LongWord): Boolean;
var
  Number: QWord;
begin
  Result := True;
  if TextIsEqual(Name, 'hello') then
    Kind := DriverMessageHello
  else if TextIsEqual(Name, 'add') then
    Kind := DriverMessageAddDevice
  else if TextIsEqual(Name, 'start') then
    Kind := DriverMessageStartDevice
  else if TextIsEqual(Name, 'stop') then
    Kind := DriverMessageStopDevice
  else if TextIsEqual(Name, 'setup') then
    Kind := DriverMessageSetupStream
  else if TextIsEqual(Name, 'ping') then
    Kind := DriverMessagePing
  else if TextIsEqual(Name, 'open') then
    Kind := DriverMessageOpenClient
  else if TextIsEqual(Name, 'close') then
    Kind := DriverMessageCloseClient
  else if ParseNumber(Name, Number) and (Number > 0) and (Number < 256) then
    Kind := LongWord(Number)
  else
    Result := False;
end;

function ParseRule(Rule: PChar; var Injection: TRelayInjection): Boolean;
var
  Name: array[0..31] of Char;
  Value: array[0..31] of Char;
  Position: Integer;
  Number: QWord;
begin
  Position := 0;
  if not NextItem(Rule, Position, '=', @Name[0], SizeOf(Name)) or
     not NextItem(Rule, Position, '', @Value[0], SizeOf(Value)) then
    Exit(False);
  if TextIsEqual(@Name[0], 'hang-at') then
    Exit(MessageKindOfName(@Value[0], Injection.HangAtMessage));
  if not ParseNumber(@Value[0], Number) then
    Exit(False);
  Result := True;
  if TextIsEqual(@Name[0], 'crash-every') then
    Injection.CrashEverySeconds := Number
  else if TextIsEqual(@Name[0], 'request-fail') then
    Injection.RequestFailAt := Number
  else if TextIsEqual(@Name[0], 'interrupt-lose') then
    Injection.InterruptLoseAt := Number
  else if TextIsEqual(@Name[0], 'interrupt-spurious') then
    Injection.InterruptSpuriousAt := Number
  else
    Result := False;
end;

function SetInjectionRules(Relay: PRelay; Rules: PChar): Boolean;
var
  Injection: TRelayInjection;
  Rule: array[0..63] of Char;
  Position: Integer;
begin
  FillMemory(@Injection, SizeOf(Injection), 0);
  Position := 0;
  while NextItem(Rules, Position, ',', @Rule[0], SizeOf(Rule)) do
    if (Rule[0] <> #0) and not ParseRule(@Rule[0], Injection) then
      Exit(False);
  Relay^.Injection := Injection;
  CopyText(@Relay^.Rules[0], Rules, RelayRulesLength);
  if Injection.CrashEverySeconds > 0 then
    Relay^.NextInjectedCrash := UptimeMilliseconds + Injection.CrashEverySeconds * 1000
  else
    Relay^.NextInjectedCrash := 0;
  Result := True;
end;

{ NAME is in List (names separated by commas, or "all"). }
function NameIsListed(List: PChar; Name: PChar): Boolean;
var
  Item: array[0..DriverNameLength - 1] of Char;
  Position: Integer;
begin
  Position := 0;
  while NextItem(List, Position, ',', @Item[0], SizeOf(Item)) do
    if TextIsEqual(@Item[0], 'all') or TextIsEqual(@Item[0], Name) then
      Exit(True);
  Result := False;
end;

procedure ApplyDriverOptions(Relay: PRelay);
var
  Value: array[0..OptionCapacity - 1] of Char;
  Entry: array[0..OptionCapacity - 1] of Char;
  Name: array[0..DriverNameLength - 1] of Char;
  Position: Integer;
  EntryPosition: Integer;
begin
  if GetKernelOptionValue('driver.check', @Value[0], SizeOf(Value)) and
     NameIsListed(@Value[0], @Relay^.DriverName[0]) then
    Relay^.CheckFlags := DriverCheckStrictProtocol or DriverCheckTightDeadlines or DriverCheckHeap;
  if not GetKernelOptionValue('driver.inject', @Value[0], SizeOf(Value)) then
    Exit;
  Position := 0;
  while NextItem(@Value[0], Position, ';', @Entry[0], SizeOf(Entry)) do
  begin
    EntryPosition := 0;
    if NextItem(@Entry[0], EntryPosition, ':', @Name[0], SizeOf(Name)) and
       TextIsEqual(@Name[0], @Relay^.DriverName[0]) then
      SetInjectionRules(Relay, @Entry[EntryPosition]);
  end;
end;

end.
