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
  What an HD Audio controller hands down to each of its codecs' sub-nodes
  (hd-audio.codec, Io.SubFunctions), as Linux's hda bus gives a codec
  driver its hdac_bus: the codec's address and the routine that sends it
  a verb (Access), the controller's DMA attributes (the codec driver's
  audio rings are the controller's to read), and the controller's
  streams: a codec driver opens one per output or input it registers,
  gets its stream tag for its converter, and runs and halts it; the
  controller calls Elapsed (as a deferred call, never from its
  interrupt handler) each time periods are done.

  The record is the controller's (in its ledger, freed by its removal,
  after its codecs' drivers stopped).
}
unit Drivers.HdAudio.Bus;

{$mode objfpc}

interface

uses
  Io.Dma,
  Drivers.HdAudio.Verbs;

type
  { Periods of a stream are done (passive or deferred-call level). }
  THdAudioStreamElapsed = procedure(Context: Pointer);
  PHdAudioStreamHandle = Pointer;

  PHdAudioBus = ^THdAudioBus;
  THdAudioBus = record
    Access: THdAudioCodecAccess;
    Dma: PDmaAttributes;
    Controller: Pointer;
    { A stream for an output (IsInput False) or an input whose ring is
      Pages (the ring's bus addresses, one a period); nil if the
      controller has none left. }
    OpenStream: function(Controller: Pointer; IsInput: Boolean; const Pages: array of QWord;
      Elapsed: THdAudioStreamElapsed; Context: Pointer): PHdAudioStreamHandle;
    CloseStream: procedure(Controller: Pointer; Stream: PHdAudioStreamHandle);
    StreamTag: function(Stream: PHdAudioStreamHandle): LongWord;
    RunStream: procedure(Controller: Pointer; Stream: PHdAudioStreamHandle);
    { Stops it and puts it back at the ring's start. }
    HaltStream: procedure(Controller: Pointer; Stream: PHdAudioStreamHandle);
    { Bytes into the ring (any level: a register read). }
    StreamPosition: function(Stream: PHdAudioStreamHandle): LongWord;
  end;

{ The bus of a codec's sub-node, nil while it is detached. }
function HdAudioBusOf(Node: Pointer): PHdAudioBus;

implementation

uses
  Io.DeviceNodes,
  Io.SubFunctions;

function HdAudioBusOf(Node: Pointer): PHdAudioBus;
begin
  Result := PHdAudioBus(SubFunctionInterface(PDeviceNode(Node)));
end;

end.
