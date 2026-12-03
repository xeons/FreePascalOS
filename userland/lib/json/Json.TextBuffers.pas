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
  Text built a piece at a time: a string with room to spare that doubles
  when it fills, so that appending is linear however the text grows.
}
unit Json.TextBuffers;

{$mode objfpc}
{$H+}
{$modeswitch advancedrecords}

interface

type
  TJsonTextBuffer = record
  private
    FData: string;
    FCount: SizeInt;
    procedure Reserve(Extra: SizeInt);
  public
    procedure Clear;
    procedure AppendChar(Character: Char); inline;
    procedure Append(const Text: string);
    procedure AppendBytes(Bytes: Pointer; Count: SizeInt);
    { The text so far; the buffer keeps it. }
    function Text: string;
    property Count: SizeInt read FCount;
  end;

implementation

procedure TJsonTextBuffer.Reserve(Extra: SizeInt);
var
  Capacity: SizeInt;
begin
  if FCount + Extra <= Length(FData) then
    Exit;
  Capacity := Length(FData) * 2;
  if Capacity < 64 then
    Capacity := 64;
  if Capacity < FCount + Extra then
    Capacity := FCount + Extra;
  SetLength(FData, Capacity);
end;

procedure TJsonTextBuffer.Clear;
begin
  FData := '';
  FCount := 0;
end;

procedure TJsonTextBuffer.AppendChar(Character: Char);
begin
  if FCount >= Length(FData) then
    Reserve(1);
  Inc(FCount);
  FData[FCount] := Character;
end;

procedure TJsonTextBuffer.Append(const Text: string);
begin
  if Text <> '' then
    AppendBytes(@Text[1], Length(Text));
end;

procedure TJsonTextBuffer.AppendBytes(Bytes: Pointer; Count: SizeInt);
begin
  if Count <= 0 then
    Exit;
  Reserve(Count);
  Move(Bytes^, FData[FCount + 1], Count);
  Inc(FCount, Count);
end;

function TJsonTextBuffer.Text: string;
begin
  Result := Copy(FData, 1, FCount);
end;

end.
