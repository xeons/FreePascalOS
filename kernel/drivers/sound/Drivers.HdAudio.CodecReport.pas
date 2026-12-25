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
  The HD Audio controllers whose codecs the hardware report may dump
  (HardwareDataHdAudioCodec): a controller is listed once it is set up
  and taken off before it is stopped. A dump holds the list's mutex,
  so a controller being stopped waits for a dump of its codecs to end
  before its registers go. The dump itself is Drivers.HdAudio.CodecDump
  through the controller's own command routine.
}
unit Drivers.HdAudio.CodecReport;

{$mode objfpc}
{$pointermath on}

interface

uses
  Drivers.HdAudio.CodecDump;

type
  { Dumps the codec at Address of Controller into Sink. }
  THdAudioControllerDump = procedure(Controller: Pointer; Address: LongWord; var Sink: THdAudioDumpSink);

procedure InitializeCodecReports;
procedure AddReportedController(Controller: Pointer; Segment, Bus, Device, FunctionNumber: LongWord; CodecMask: Word;
  Dump: THdAudioControllerDump);
procedure RemoveReportedController(Controller: Pointer);

{ Codec Index (from 0, every listed controller's codecs by address)
  dumped into Buffer (kernel memory of Capacity bytes: a
  TAbiHdAudioCodecDump and the answers); its size, or -1 past the last
  codec. Passive level. }
function DumpReportedCodec(Index: LongInt; Buffer: Pointer; Capacity: QWord): Int64;
{ Io.BuiltinDrivers: the dumps as the codec reports (Io.HardwareReports). }
procedure RegisterCodecReports;


implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Kernel.Mutex,
  Io.HardwareReports;

const
  MaximumControllers = 8;
  MaximumCodecs = 15;

type
  TReportedController = record
    Controller: Pointer;
    Segment: LongWord;
    Bus: LongWord;
    Device: LongWord;
    FunctionNumber: LongWord;
    CodecMask: Word;
    Dump: THdAudioControllerDump;
  end;

var
  ListLock: TMutex;
  Controllers: array[0..MaximumControllers - 1] of TReportedController;

procedure InitializeCodecReports;
begin
  InitializeMutex(ListLock);
end;

procedure AddReportedController(Controller: Pointer; Segment, Bus, Device, FunctionNumber: LongWord; CodecMask: Word;
  Dump: THdAudioControllerDump);
var
  Index: LongInt;
begin
  AcquireMutex(ListLock);
  for Index := 0 to MaximumControllers - 1 do
    if Controllers[Index].Controller = nil then
    begin
      Controllers[Index].Controller := Controller;
      Controllers[Index].Segment := Segment;
      Controllers[Index].Bus := Bus;
      Controllers[Index].Device := Device;
      Controllers[Index].FunctionNumber := FunctionNumber;
      Controllers[Index].CodecMask := CodecMask;
      Controllers[Index].Dump := Dump;
      Break;
    end;
  ReleaseMutex(ListLock);
end;

procedure RemoveReportedController(Controller: Pointer);
var
  Index: LongInt;
begin
  AcquireMutex(ListLock);
  for Index := 0 to MaximumControllers - 1 do
    if Controllers[Index].Controller = Controller then
      Controllers[Index].Controller := nil;
  ReleaseMutex(ListLock);
end;

function DumpReportedCodec(Index: LongInt; Buffer: Pointer; Capacity: QWord): Int64;
var
  Slot: LongInt;
  Address: LongInt;
  Seen: LongInt;
  Header: PAbiHdAudioCodecDump;
  Sink: THdAudioDumpSink;
begin
  Result := -1;
  if (Index < 0) or (Capacity < SizeOf(TAbiHdAudioCodecDump)) then
    Exit;
  Seen := 0;
  AcquireMutex(ListLock);
  for Slot := 0 to MaximumControllers - 1 do
  begin
    if Controllers[Slot].Controller = nil then
      Continue;
    for Address := 0 to MaximumCodecs - 1 do
    begin
      if (Controllers[Slot].CodecMask and (Word(1) shl Address)) = 0 then
        Continue;
      if Seen <> Index then
      begin
        Inc(Seen);
        Continue;
      end;
      Header := PAbiHdAudioCodecDump(Buffer);
      ZeroMemory(Header, SizeOf(TAbiHdAudioCodecDump));
      Header^.Segment := Controllers[Slot].Segment;
      Header^.Bus := Controllers[Slot].Bus;
      Header^.Device := Controllers[Slot].Device;
      Header^.FunctionNumber := Controllers[Slot].FunctionNumber;
      Header^.Address := LongWord(Address);
      Sink.Answers := PAbiHdAudioVerbAnswer(PByte(Buffer) + SizeOf(TAbiHdAudioCodecDump));
      Sink.Capacity := LongInt((Capacity - SizeOf(TAbiHdAudioCodecDump)) div SizeOf(TAbiHdAudioVerbAnswer));
      if Sink.Capacity > HdAudioCodecDumpMaximumEntries then
        Sink.Capacity := HdAudioCodecDumpMaximumEntries;
      Sink.Count := 0;
      Sink.Truncated := False;
      Controllers[Slot].Dump(Controllers[Slot].Controller, LongWord(Address), Sink);
      Header^.EntryCount := LongWord(Sink.Count);
      if Sink.Truncated then
        Header^.Flags := HdAudioCodecDumpTruncated;
      Result := SizeOf(TAbiHdAudioCodecDump) + Int64(Sink.Count) * SizeOf(TAbiHdAudioVerbAnswer);
      ReleaseMutex(ListLock);
      Exit;
    end;
  end;
  ReleaseMutex(ListLock);
end;

procedure RegisterCodecReports;
begin
  Io.HardwareReports.RegisterCodecReports(@DumpReportedCodec);
end;

end.
