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

{ WebIpcTest: the drag and composition messages of protocol version 8
  (a drag over the view, leaving it or dropped with its text, address
  and files; text being composed; the page starting a drag): both ways,
  and refused when cut short or of an unknown kind. }
unit WebIpcTest.DragDrop;

{$mode objfpc}
{$H+}

interface

procedure RunDragDropChecks;

implementation

uses
  SysUtils,
  TestChecks,
  WebIpc.Wire,
  WebIpc.Messages,
  WebIpc.ViewMessages;

type
  TPayloadDecoder = procedure(const Payload: TBytes);

procedure DecodeDragOnly(const Payload: TBytes);
begin
  DecodeDragEvent(Payload);
end;

procedure DecodeCompositionOnly(const Payload: TBytes);
begin
  DecodeComposition(Payload);
end;

function Refuses(Decoder: TPayloadDecoder; const Payload: TBytes): Boolean;
begin
  Result := False;
  try
    Decoder(Payload);
  except
    on EIpcMalformed do
      Result := True;
  end;
end;

function RefusesEveryCut(Decoder: TPayloadDecoder; const Payload: TBytes): Boolean;
var
  Size: Integer;
begin
  Result := True;
  for Size := 0 to Length(Payload) - 1 do
    if not Refuses(Decoder, Copy(Payload, 0, Size)) then
      Exit(False);
end;

procedure CheckDragEvent;
var
  Event, Back: TIpcDragEvent;
  Payload: TBytes;
begin
  Event.Kind := IpcDragDrop;
  Event.X := 120;
  Event.Y := -4;
  Event.Text := 'words é';
  Event.Url := 'https://x.test/';
  Event.Files := TBytes.Create(1, 2, 3, 4);
  Payload := EncodeDragEvent(Event);
  Back := DecodeDragEvent(Payload);
  Check((Back.Kind = IpcDragDrop) and (Back.X = 120) and (Back.Y = -4) and (Back.Text = 'words é') and
    (Back.Url = 'https://x.test/') and (Length(Back.Files) = 4) and (Back.Files[3] = 4),
    'drag and drop: a drop with its text, address and files');
  Check(RefusesEveryCut(@DecodeDragOnly, Payload), 'drag and drop: a drag event cut short is refused');
  Payload[0] := 9;
  Check(Refuses(@DecodeDragOnly, Payload), 'drag and drop: an unknown kind of drag event is refused');
end;

procedure CheckComposition;
var
  Composition, Back: TIpcComposition;
  Payload: TBytes;
begin
  Composition.Kind := IpcCompositionCommit;
  Composition.Text := 'かな';
  Payload := EncodeComposition(Composition);
  Back := DecodeComposition(Payload);
  Check((Back.Kind = IpcCompositionCommit) and (Back.Text = 'かな'), 'composition: committed text');
  Check(RefusesEveryCut(@DecodeCompositionOnly, Payload), 'composition: a composition cut short is refused');
  Payload[0] := 7;
  Check(Refuses(@DecodeCompositionOnly, Payload), 'composition: an unknown kind is refused');
end;

procedure RunDragDropChecks;
var
  Dragged, Address: string;
begin
  Check((IpcKindName(IpcDragEvent) = 'drag-event') and (IpcKindName(IpcComposition) = 'composition') and
    (IpcKindName(IpcStartDrag) = 'start-drag'), 'drag and drop: the kinds are named');
  Check(WebIpcProtocolVersion >= 8, 'drag and drop: the protocol version counts the drag messages');
  CheckDragEvent;
  CheckComposition;
  DecodeTexts(EncodeTexts('changed', 'https://d.test/next'), Dragged, Address);
  Check((Dragged = 'changed') and (Address = 'https://d.test/next'), 'drag and drop: a drag the page started');
end;

end.
