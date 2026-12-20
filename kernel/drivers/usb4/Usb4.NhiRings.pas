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
  The host interface's descriptor rings (USB4 specification 13.3), the
  bookkeeping without the hardware so it is host tested.

  A ring is an array of 16 byte descriptors:

    bytes 0-7    physical address of the frame buffer
    bits 11:0    length (transmit: what to send; receive: what came)
    bits 15:12   end of frame PDF
    bits 19:16   start of frame PDF
    bits 31:20   flags: 20 CRC error (receive), 21 descriptor done,
                 22 request status / buffer overrun (receive),
                 23 interrupt when done
    bytes 12-15  time stamp, written 0

  The driver posts descriptors at the producer index (Head) and tells
  the controller through the ring's index register (transmit rings: the
  producer index in bits 31:16; receive rings: in bits 15:0); the
  controller marks each descriptor done in order, from the consumer
  index (Tail) on. One slot is always left empty so a full ring is
  different from an empty one.
}
unit Usb4.NhiRings;

{$mode objfpc}
{$pointermath on}

interface

const
  NhiDescriptorLengthMask = $FFF;
  NhiDescriptorEofShift = 12;
  NhiDescriptorSofShift = 16;
  NhiDescriptorPdfMask = $F;
  NhiDescriptorCrcError = $00100000;
  NhiDescriptorDone = $00200000;
  NhiDescriptorRequestStatus = $00400000;
  NhiDescriptorBufferOverrun = $00400000;
  NhiDescriptorInterrupt = $00800000;

type
  TNhiDescriptor = packed record
    Address: QWord;
    Control: LongWord;
    Time: LongWord;
  end;
  PNhiDescriptor = ^TNhiDescriptor;

  TNhiRingState = record
    Size: Integer;
    Head: Integer;
    Tail: Integer;
    Transmit: Boolean;
  end;

  TNhiCompletion = record
    Index: Integer;
    Length: Integer;
    Sof: Byte;
    Eof: Byte;
    Flags: LongWord;
  end;

procedure InitializeRingState(out State: TNhiRingState; Size: Integer; Transmit: Boolean);
function RingIsFull(constref State: TNhiRingState): Boolean;
function RingIsEmpty(constref State: TNhiRingState): Boolean;
{ Fills the descriptor at Head (transmit: Length, Sof, Eof; receive:
  only the buffer) and moves Head on. The descriptor's index, or -1
  when the ring is full. }
function PostDescriptor(var State: TNhiRingState; Descriptors: PNhiDescriptor; Address: QWord; Length: Integer;
  Sof, Eof: Byte): Integer;
{ The next descriptor the controller is done with, moving Tail on. }
function TakeCompletedDescriptor(var State: TNhiRingState; Descriptors: PNhiDescriptor;
  out Completion: TNhiCompletion): Boolean;
{ What to write to the ring's index register after posting. }
function RingDoorbellValue(constref State: TNhiRingState): LongWord;
{ The controller's side, for tests: marks a posted descriptor done (and
  for receive rings fills in what arrived). }
procedure CompleteDescriptor(Descriptor: PNhiDescriptor; Length: Integer; Sof, Eof: Byte; Flags: LongWord);

implementation

uses
  Runtime.Memory;

procedure InitializeRingState(out State: TNhiRingState; Size: Integer; Transmit: Boolean);
begin
  State.Size := Size;
  State.Head := 0;
  State.Tail := 0;
  State.Transmit := Transmit;
end;

function RingIsFull(constref State: TNhiRingState): Boolean;
begin
  Result := ((State.Head + 1) mod State.Size) = State.Tail;
end;

function RingIsEmpty(constref State: TNhiRingState): Boolean;
begin
  Result := State.Head = State.Tail;
end;

function PostDescriptor(var State: TNhiRingState; Descriptors: PNhiDescriptor; Address: QWord; Length: Integer;
  Sof, Eof: Byte): Integer;
var
  Descriptor: PNhiDescriptor;
  Control: LongWord;
begin
  if (State.Size < 2) or RingIsFull(State) then
    Exit(-1);
  Result := State.Head;
  Descriptor := Descriptors + State.Head;
  Control := NhiDescriptorRequestStatus or NhiDescriptorInterrupt;
  if State.Transmit then
    Control := Control or (LongWord(Length) and NhiDescriptorLengthMask) or
      ((LongWord(Eof) and NhiDescriptorPdfMask) shl NhiDescriptorEofShift) or
      ((LongWord(Sof) and NhiDescriptorPdfMask) shl NhiDescriptorSofShift);
  Descriptor^.Address := Address;
  Descriptor^.Time := 0;
  Descriptor^.Control := Control;
  State.Head := (State.Head + 1) mod State.Size;
end;

function TakeCompletedDescriptor(var State: TNhiRingState; Descriptors: PNhiDescriptor;
  out Completion: TNhiCompletion): Boolean;
var
  Control: LongWord;
begin
  ZeroMemory(@Completion, SizeOf(Completion));
  if RingIsEmpty(State) then
    Exit(False);
  Control := PLongWord(@(Descriptors + State.Tail)^.Control)^;
  if (Control and NhiDescriptorDone) = 0 then
    Exit(False);
  Completion.Index := State.Tail;
  Completion.Length := Control and NhiDescriptorLengthMask;
  Completion.Eof := (Control shr NhiDescriptorEofShift) and NhiDescriptorPdfMask;
  Completion.Sof := (Control shr NhiDescriptorSofShift) and NhiDescriptorPdfMask;
  Completion.Flags := Control and $FFF00000;
  State.Tail := (State.Tail + 1) mod State.Size;
  Result := True;
end;

function RingDoorbellValue(constref State: TNhiRingState): LongWord;
begin
  if State.Transmit then
    Result := LongWord(State.Head) shl 16
  else
    Result := LongWord(State.Head);
end;

procedure CompleteDescriptor(Descriptor: PNhiDescriptor; Length: Integer; Sof, Eof: Byte; Flags: LongWord);
begin
  Descriptor^.Control := (Descriptor^.Control and $FFF00000) or NhiDescriptorDone or Flags;
  if Length >= 0 then
    Descriptor^.Control := (Descriptor^.Control and not LongWord($000FFFFF)) or
      (LongWord(Length) and NhiDescriptorLengthMask) or
      ((LongWord(Eof) and NhiDescriptorPdfMask) shl NhiDescriptorEofShift) or
      ((LongWord(Sof) and NhiDescriptorPdfMask) shl NhiDescriptorSofShift);
end;

end.
