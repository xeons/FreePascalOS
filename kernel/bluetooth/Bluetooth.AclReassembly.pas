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
  L2CAP packets over ACL: putting received fragments back together, and
  cutting a packet into fragments the controller's buffers take.

  A packet starts with a fragment whose boundary flag says "first"
  (flushable or not) and goes on with "continuing" fragments until the
  basic header's length is there. A start while a packet is half done
  drops the half (its fragments were lost, Core Vol 3 Part A 7.2); a
  continuing fragment with no packet started, a packet larger than the
  buffer, and fragments that run past the length are dropped and
  counted. The header itself may be split over the first fragments.
}
unit Bluetooth.AclReassembly;

{$mode objfpc}
{$pointermath on}

interface

type
  TReassemblyOutcome = (
    ReassemblyIncomplete,
    ReassemblyComplete,
    { Dropped: a continuation without a start, too long, overrun. }
    ReassemblyDropped,
    { A start cut short the packet before it (which was dropped); this
      fragment began a new one. }
    ReassemblyRestarted);

  TL2capReassembly = record
    Buffer: PByte;
    Capacity: LongWord;
    Received: LongWord;
    { The whole packet's length, header included, once known (0 until
      the header's length field came). }
    Expected: LongWord;
    Active: Boolean;
    Dropped: QWord;
  end;

procedure StartReassembly(out Reassembly: TL2capReassembly; Buffer: PByte; Capacity: LongWord);
{ Adds one ACL fragment (its boundary flag and data). With
  ReassemblyComplete the packet is Buffer[0..Received - 1], and the next
  fragment starts afresh. }
function AddAclFragment(var Reassembly: TL2capReassembly; Boundary: Byte; Data: PByte;
  Length: LongWord): TReassemblyOutcome;

{ How much of a packet of PacketLength bytes goes in the fragment at
  Offset (at most MaximumData), and its boundary flag: the first
  fragment's StartFlag (flushable for BR/EDR, not flushable for LE),
  the others continuing. }
procedure CutAclFragment(PacketLength, Offset, MaximumData: LongWord; StartFlag: Byte;
  out FragmentLength: LongWord; out Boundary: Byte);

implementation

uses
  Bluetooth.Definitions;

procedure StartReassembly(out Reassembly: TL2capReassembly; Buffer: PByte; Capacity: LongWord);
begin
  Reassembly.Buffer := Buffer;
  Reassembly.Capacity := Capacity;
  Reassembly.Received := 0;
  Reassembly.Expected := 0;
  Reassembly.Active := False;
  Reassembly.Dropped := 0;
end;

procedure Abandon(var Reassembly: TL2capReassembly);
begin
  Reassembly.Active := False;
  Reassembly.Received := 0;
  Reassembly.Expected := 0;
  Inc(Reassembly.Dropped);
end;

{ Appends Data and checks the length; Reassembly is active. }
function Append(var Reassembly: TL2capReassembly; Data: PByte; Length: LongWord): TReassemblyOutcome;
var
  Index: LongWord;
begin
  if Reassembly.Received + Length > Reassembly.Capacity then
  begin
    Abandon(Reassembly);
    Exit(ReassemblyDropped);
  end;
  if Length > 0 then
    for Index := 0 to Length - 1 do
      Reassembly.Buffer[Reassembly.Received + Index] := Data[Index];
  Inc(Reassembly.Received, Length);
  if (Reassembly.Expected = 0) and (Reassembly.Received >= 2) then
  begin
    Reassembly.Expected := L2capHeaderLength + (Reassembly.Buffer[0] or (LongWord(Reassembly.Buffer[1]) shl 8));
    if Reassembly.Expected > Reassembly.Capacity then
    begin
      Abandon(Reassembly);
      Exit(ReassemblyDropped);
    end;
  end;
  if Reassembly.Expected = 0 then
    Exit(ReassemblyIncomplete);
  if Reassembly.Received > Reassembly.Expected then
  begin
    Abandon(Reassembly);
    Exit(ReassemblyDropped);
  end;
  if Reassembly.Received = Reassembly.Expected then
  begin
    Reassembly.Active := False;
    Exit(ReassemblyComplete);
  end;
  Result := ReassemblyIncomplete;
end;

function AddAclFragment(var Reassembly: TL2capReassembly; Boundary: Byte; Data: PByte;
  Length: LongWord): TReassemblyOutcome;
var
  Restarted: Boolean;
begin
  if Boundary = AclContinuing then
  begin
    if not Reassembly.Active then
    begin
      Inc(Reassembly.Dropped);
      Exit(ReassemblyDropped);
    end;
    Exit(Append(Reassembly, Data, Length));
  end;
  Restarted := Reassembly.Active;
  if Restarted then
    Inc(Reassembly.Dropped);
  Reassembly.Active := True;
  Reassembly.Received := 0;
  Reassembly.Expected := 0;
  Result := Append(Reassembly, Data, Length);
  if Restarted and (Result = ReassemblyIncomplete) then
    Result := ReassemblyRestarted;
end;

procedure CutAclFragment(PacketLength, Offset, MaximumData: LongWord; StartFlag: Byte;
  out FragmentLength: LongWord; out Boundary: Byte);
begin
  FragmentLength := 0;
  if Offset < PacketLength then
    FragmentLength := PacketLength - Offset;
  if FragmentLength > MaximumData then
    FragmentLength := MaximumData;
  if Offset = 0 then
    Boundary := StartFlag
  else
    Boundary := AclContinuing;
end;

end.
