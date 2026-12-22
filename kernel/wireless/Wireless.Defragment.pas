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
  Reassembly of fragmented data frames (802.11-2020 10.6), with the
  checks the standard asks of a receiver and that Linux's mac80211
  makes (its behaviour, net/mac80211/rx.c ieee80211_rx_h_defragment;
  this code is our own):
    - group-addressed fragments are refused;
    - four frames are put together at a time, each by its transmitter,
      receiver, sequence number and TID; a frame not finished 2 seconds
      after its first fragment is given up;
    - each fragment must follow the last one taken of its frame;
    - a frame begun protected takes only protected fragments, under the
      same key (its generation), and with CCMP or GCMP their packet
      numbers must go up in steps of one (802.11-2020 12.5.3.4.4 d,
      12.5.5.4.4 d), so fragments of different frames or keys cannot be
      mixed;
    - what does not fit the buffer is dropped.
  The fragments come decrypted; each one's security header and MIC are
  left out, the whole frame keeps the first one's 802.11 header with
  More Fragments, the fragment number and Protected cleared. Pure:
  checked by the host test.
}
unit Wireless.Defragment;

{$mode objfpc}
{$pointermath on}

interface

uses
  Wireless.Definitions;

const
  FragmentCacheEntries = 4;
  FragmentLifetimeMilliseconds = 2000;
  { The TID slot of non-QoS data. }
  FragmentNonQosSlot = 16;

type
  TFragmentVerdict = (
    { Not a fragment: the frame goes on as it is. }
    FragmentNone,
    { Kept: more fragments to come. }
    FragmentHeld,
    { The last fragment: the whole frame is in Whole. }
    FragmentComplete,
    { Refused (group-addressed, no frame it follows, mixed keys or packet
      numbers out of step, too long). }
    FragmentDropped);

  { What the receive path knows of a fragment besides its bytes. }
  TFragmentInfo = record
    { Protected and decrypted. }
    Protected: Boolean;
    { Its CCMP or GCMP packet number, when HasPacketNumber. }
    HasPacketNumber: Boolean;
    PacketNumber: QWord;
    { Which key it was decrypted with: a number that changes whenever a
      key is installed. }
    KeyGeneration: Int64;
    { The security header after the 802.11 header and the MIC at the end,
      left out of the whole frame. }
    SecurityHeaderBytes: Integer;
    TrailerBytes: Integer;
  end;

  TFragmentEntry = record
    Used: Boolean;
    Sequence: Word;
    Slot: Integer;
    LastFragment: Integer;
    Started: QWord;
    Protected: Boolean;
    CheckSequential: Boolean;
    KeyGeneration: Int64;
    LastPacketNumber: QWord;
    Length: Integer;
    Data: array[0..MaximumWirelessFrameBytes - 1] of Byte;
  end;

  TFragmentCache = record
    Next: Integer;
    Entries: array[0..FragmentCacheEntries - 1] of TFragmentEntry;
  end;
  PFragmentCache = ^TFragmentCache;

procedure ResetFragmentCache(out Cache: TFragmentCache);
{ Whether a data frame is a fragment (More Fragments or a fragment
  number). }
function IsFragment(Frame: PByte): Boolean;
{ Takes a data frame of Length bytes received at Now (milliseconds).
  With FragmentComplete Whole points into the cache (valid until the
  next call) and WholeProtected says whether its first fragment was
  protected. }
function Defragment(var Cache: TFragmentCache; Frame: PByte; Length: Integer; const Info: TFragmentInfo; Now: QWord;
  out Whole: PByte; out WholeLength: Integer; out WholeProtected: Boolean): TFragmentVerdict;

implementation

const
  FrameFlagsMoreFragments = $04;
  FrameFlagsProtectedBit = $40;
  QosSubtypeBit = $80;

function HeaderLengthOf(Frame: PByte; Length: Integer): Integer;
begin
  { A data frame: 24 bytes, the fourth address, the QoS control, the HT
    control (802.11-2020 9.3.2.1). }
  Result := 24;
  if (Frame[1] and $03) = $03 then
    Inc(Result, 6);
  if (Frame[0] and QosSubtypeBit) <> 0 then
  begin
    Inc(Result, 2);
    if (Frame[1] and $80) <> 0 then
      Inc(Result, 4);
  end;
  if Result > Length then
    Result := 0;
end;

function SlotOf(Frame: PByte; HeaderLength: Integer): Integer;
begin
  if (Frame[0] and QosSubtypeBit) = 0 then
    Exit(FragmentNonQosSlot);
  if (Frame[1] and $80) <> 0 then
    Result := Frame[HeaderLength - 6] and $0F
  else
    Result := Frame[HeaderLength - 2] and $0F;
end;

function SameAddresses(First, Frame: PByte): Boolean;
var
  Index: Integer;
begin
  { Addresses 1 and 2. }
  for Index := 4 to 15 do
    if First[Index] <> Frame[Index] then
      Exit(False);
  Result := True;
end;

procedure ResetFragmentCache(out Cache: TFragmentCache);
var
  Index: Integer;
begin
  Cache.Next := 0;
  for Index := 0 to FragmentCacheEntries - 1 do
  begin
    Cache.Entries[Index].Used := False;
    Cache.Entries[Index].Length := 0;
  end;
end;

function IsFragment(Frame: PByte): Boolean;
begin
  Result := ((Frame[1] and FrameFlagsMoreFragments) <> 0) or ((Frame[22] and $0F) <> 0);
end;

function Defragment(var Cache: TFragmentCache; Frame: PByte; Length: Integer; const Info: TFragmentInfo; Now: QWord;
  out Whole: PByte; out WholeLength: Integer; out WholeProtected: Boolean): TFragmentVerdict;
var
  HeaderLength, BodyStart, BodyLength, Fragment, Slot, Index, Found, Step: Integer;
  Sequence: Word;
  Entry: ^TFragmentEntry;
begin
  Whole := nil;
  WholeLength := 0;
  WholeProtected := False;
  if Length < 24 then
    Exit(FragmentDropped);
  if not IsFragment(Frame) then
    Exit(FragmentNone);
  if (Frame[4] and 1) <> 0 then
    Exit(FragmentDropped);
  HeaderLength := HeaderLengthOf(Frame, Length);
  if HeaderLength = 0 then
    Exit(FragmentDropped);
  BodyStart := HeaderLength + Info.SecurityHeaderBytes;
  BodyLength := Length - BodyStart - Info.TrailerBytes;
  if BodyLength < 0 then
    Exit(FragmentDropped);
  Fragment := Frame[22] and $0F;
  Sequence := (Frame[22] shr 4) or (Word(Frame[23]) shl 4);
  Slot := SlotOf(Frame, HeaderLength);
  if Fragment = 0 then
  begin
    { A new frame: the oldest entry makes room. }
    Entry := @Cache.Entries[Cache.Next];
    Cache.Next := (Cache.Next + 1) mod FragmentCacheEntries;
    Entry^.Used := False;
    if HeaderLength + BodyLength > SizeOf(Entry^.Data) then
      Exit(FragmentDropped);
    Move(Frame^, Entry^.Data[0], HeaderLength);
    Move(Frame[BodyStart], Entry^.Data[HeaderLength], BodyLength);
    Entry^.Length := HeaderLength + BodyLength;
    Entry^.Used := True;
    Entry^.Sequence := Sequence;
    Entry^.Slot := Slot;
    Entry^.LastFragment := 0;
    Entry^.Started := Now;
    Entry^.Protected := Info.Protected;
    Entry^.CheckSequential := Info.Protected and Info.HasPacketNumber;
    Entry^.KeyGeneration := Info.KeyGeneration;
    Entry^.LastPacketNumber := Info.PacketNumber;
    { A frame of one fragment numbered 0 without More Fragments is not
      a fragment; this one has More Fragments. }
    Exit(FragmentHeld);
  end;
  { The frame it follows, the newest first. }
  Found := -1;
  Index := Cache.Next;
  for Step := 1 to FragmentCacheEntries do
  begin
    Index := (Index + FragmentCacheEntries - 1) mod FragmentCacheEntries;
    Entry := @Cache.Entries[Index];
    if not Entry^.Used or (Entry^.Sequence <> Sequence) or (Entry^.Slot <> Slot) or
      (Entry^.LastFragment + 1 <> Fragment) or (((Entry^.Data[0] xor Frame[0]) and $0C) <> 0) or
      not SameAddresses(@Entry^.Data[0], Frame) then
      Continue;
    if (Now > Entry^.Started) and (Now - Entry^.Started > FragmentLifetimeMilliseconds) then
    begin
      Entry^.Used := False;
      Continue;
    end;
    Found := Index;
    Break;
  end;
  if Found < 0 then
    Exit(FragmentDropped);
  Entry := @Cache.Entries[Found];
  if Entry^.CheckSequential then
  begin
    if not Info.Protected or not Info.HasPacketNumber or (Info.KeyGeneration <> Entry^.KeyGeneration) or
      (Info.PacketNumber <> Entry^.LastPacketNumber + 1) then
      Exit(FragmentDropped);
    Entry^.LastPacketNumber := Info.PacketNumber;
  end
  else if Entry^.Protected and (not Info.Protected or (Info.KeyGeneration <> Entry^.KeyGeneration)) then
    Exit(FragmentDropped);
  if Entry^.Length + BodyLength > SizeOf(Entry^.Data) then
  begin
    Entry^.Used := False;
    Exit(FragmentDropped);
  end;
  Move(Frame[BodyStart], Entry^.Data[Entry^.Length], BodyLength);
  Inc(Entry^.Length, BodyLength);
  Entry^.LastFragment := Fragment;
  if (Frame[1] and FrameFlagsMoreFragments) <> 0 then
    Exit(FragmentHeld);
  Entry^.Used := False;
  Entry^.Data[1] := Entry^.Data[1] and not (FrameFlagsMoreFragments or FrameFlagsProtectedBit);
  Entry^.Data[22] := Entry^.Data[22] and $F0;
  Whole := @Entry^.Data[0];
  WholeLength := Entry^.Length;
  WholeProtected := Entry^.Protected;
  Result := FragmentComplete;
end;

end.
