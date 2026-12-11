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
  The frame of the multi-byte decoders (GBK and gb18030, Big5, EUC-JP,
  ISO-2022-JP, Shift_JIS, EUC-KR): the Encoding Standard writes them as
  handlers that take one byte at a time and may "restore" bytes to the
  front of the stream. A decoder here keeps the restored bytes in a
  small queue it takes from before its input, and runs ASCII straight
  through while no sequence is open.
}
unit Web.Encoding.MultiByteDecoder;

{$mode objfpc}
{$H+}

interface

uses
  Web.TextBuffers,
  Web.Encoding.Labels,
  Web.Encoding.Decoders;

type
  TMultiByteDecoder = class(TTextDecoder)
  private
    FRestored: array[0..7] of Byte;
    FRestoredCount: Integer;
    function TakeRestored: Byte;
  protected
    { The open sequence's lead byte (0 while none is open); while it is 0
      and AsciiPassesThrough, ASCII bytes need no handler. }
    FLead: Byte;
    FAsciiPassesThrough: Boolean;
    { Puts Bytes back at the front of the stream, in order. }
    procedure Restore(const Bytes: array of Byte);
    procedure HandleByte(Value: Byte; Output: TTextBuffer); virtual; abstract;
    { The end of the stream: True when it restored bytes and wants to be
      called again after they are handled. }
    function HandleEnd(Output: TTextBuffer): Boolean; virtual; abstract;
  public
    constructor Create(DecodedEncoding: TTextEncoding); override;
    procedure Decode(Input: PByte; Count: SizeInt; Output: TTextBuffer; Flush: Boolean); override;
    procedure Reset; override;
  end;

implementation

constructor TMultiByteDecoder.Create(DecodedEncoding: TTextEncoding);
begin
  inherited Create(DecodedEncoding);
  FAsciiPassesThrough := True;
end;

function TMultiByteDecoder.TakeRestored: Byte;
var
  Index: Integer;
begin
  Result := FRestored[0];
  Dec(FRestoredCount);
  for Index := 0 to FRestoredCount - 1 do
    FRestored[Index] := FRestored[Index + 1];
end;

procedure TMultiByteDecoder.Restore(const Bytes: array of Byte);
var
  Index: Integer;
begin
  for Index := FRestoredCount - 1 downto 0 do
    FRestored[Index + Length(Bytes)] := FRestored[Index];
  for Index := 0 to High(Bytes) do
    FRestored[Index] := Bytes[Index];
  Inc(FRestoredCount, Length(Bytes));
end;

procedure TMultiByteDecoder.Decode(Input: PByte; Count: SizeInt; Output: TTextBuffer; Flush: Boolean);
var
  Position, RunStart: SizeInt;
begin
  Position := 0;
  while True do
  begin
    if FRestoredCount > 0 then
      HandleByte(TakeRestored, Output)
    else if Position < Count then
    begin
      if FAsciiPassesThrough and (FLead = 0) and (Input[Position] < $80) then
      begin
        RunStart := Position;
        repeat
          Inc(Position);
        until (Position >= Count) or (Input[Position] >= $80);
        Output.Append(PChar(Input) + RunStart, Position - RunStart);
      end
      else
      begin
        Inc(Position);
        HandleByte(Input[Position - 1], Output);
      end;
    end
    else
      Break;
  end;
  if Flush then
    while HandleEnd(Output) do
      while FRestoredCount > 0 do
        HandleByte(TakeRestored, Output);
end;

procedure TMultiByteDecoder.Reset;
begin
  FRestoredCount := 0;
  FLead := 0;
end;

end.
