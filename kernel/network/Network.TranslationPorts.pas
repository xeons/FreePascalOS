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
  Choosing the outside port (or ICMP echo identifier) a new flow of a
  shared network appears with:

    1. an inside endpoint that already has an outside port keeps it for
       every remote (endpoint-independent mapping, RFC 4787 REQ-1), so
       peer-to-peer programs see one address and port;
    2. else the inside port itself, if it is in the translation range
       and nobody has it (RFC 4787 REQ-3's port preservation where it
       costs nothing);
    3. else the first free port of the range from a place picked by a
       keyed hash of the inside endpoint and a counter that moves on
       with each use (as RFC 6056's algorithm 3), so the ports say
       little about the hosts behind.

  An outside port belongs to one inside endpoint at a time. The range
  (32768-49151) lies below the dynamic ports this machine's own
  sockets take (49152-65535), so a translated flow never meets one of
  its own connections.
  Self-contained, so the host tests use it as it is.
}
unit Network.TranslationPorts;

{$mode objfpc}

interface

uses
  Network.ConnectionTracking;

const
  FirstTranslationPort = 32768;
  LastTranslationPort = 49151;
  TranslationPortCount = LastTranslationPort - FirstTranslationPort + 1;

{ The outside port for a new flow of the inside endpoint on
  OutsideAddress; 0 if every port of the range is taken. Counter is
  the caller's, moved on by each search. }
function ChooseOutsidePort(constref Table: TConnectionTable; Protocol: Byte; InsideAddress: LongWord;
  InsidePort: Word; OutsideAddress: LongWord; var Counter: LongWord): Word;

implementation

function PortIsFree(constref Table: TConnectionTable; Protocol: Byte; OutsideAddress: LongWord; Port: Word): Boolean;
begin
  Result := FindOutsidePortOwner(Table, Protocol, OutsideAddress, Port) = NoConnection;
end;

function ChooseOutsidePort(constref Table: TConnectionTable; Protocol: Byte; InsideAddress: LongWord;
  InsidePort: Word; OutsideAddress: LongWord; var Counter: LongWord): Word;
var
  Mapping: Integer;
  Start: LongWord;
  Step: LongWord;
  Candidate: Word;
begin
  Mapping := FindInsideMapping(Table, Protocol, InsideAddress, InsidePort, OutsideAddress);
  if Mapping <> NoConnection then
    Exit(Table.Connections[Mapping].OutsidePort);
  if (InsidePort >= FirstTranslationPort) and (InsidePort <= LastTranslationPort) and
     PortIsFree(Table, Protocol, OutsideAddress, InsidePort) then
    Exit(InsidePort);
  Start := HashEndpoint(Table.Seed xor $5A17C0DE, Protocol, InsideAddress, InsidePort) + Counter;
  Counter := Counter + 1;
  for Step := 0 to TranslationPortCount - 1 do
  begin
    Candidate := Word(FirstTranslationPort + (Start + Step) mod TranslationPortCount);
    if PortIsFree(Table, Protocol, OutsideAddress, Candidate) then
    begin
      Counter := Counter + Step;
      Exit(Candidate);
    end;
  end;
  Result := 0;
end;

end.
