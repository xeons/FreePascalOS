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
  What the machine is made of, as the kernel found it
  (CallReadHardwareData, Abi.HardwareData.inc): the kernel log, the PCI
  functions, the ACPI and SMBIOS tables, expansion ROMs, Intel's
  OpRegion, the memory map and the displays.

  ReadHardwareRecord fills a record of the kind's type; ReadHardwareBytes
  reads an item of any size whole, in pieces; ReadLiveHardwareBytes an
  item made at each read, in one go. Both give the error code
  (ErrorNotFound past the end of a list, ErrorNotPermitted for what only
  root may read).
}
unit Sys.HardwareData;

{$mode objfpc}{$H+}

interface

uses
  SysUtils;

{ Item Index of Kind into Destination (Size bytes; the rest of a shorter
  item is zero). Returns ErrorNone or an error code. }
function ReadHardwareRecord(Kind, Index: QWord; out Destination; Size: QWord): LongInt;

{ Item Index of Kind, all of it. Returns ErrorNone or an error code. }
function ReadHardwareBytes(Kind, Index: QWord; out Bytes: TBytes): LongInt;

{ An item the kernel makes afresh at each read (a codec dump, a USB
  descriptor asked for now): read once into Capacity bytes, so it is
  asked only once; Bytes holds what came (at most Capacity). }
function ReadLiveHardwareBytes(Kind, Index, Capacity: QWord; out Bytes: TBytes): LongInt;

implementation

uses
  Abi.SystemCalls;

const
  PieceBytes = 1024 * 1024;

function ReadPiece(Kind, Index: QWord; Buffer: Pointer; Capacity, Offset: QWord): Int64;
begin
  Result := SystemCall(CallReadHardwareData, Kind, Index, QWord(Buffer), Capacity, Offset, 0);
end;

function ReadHardwareRecord(Kind, Index: QWord; out Destination; Size: QWord): LongInt;
var
  Answer: Int64;
begin
  FillChar(Destination, Size, 0);
  Answer := ReadPiece(Kind, Index, @Destination, Size, 0);
  if Answer < 0 then
    Exit(LongInt(-Answer));
  Result := ErrorNone;
end;

function ReadHardwareBytes(Kind, Index: QWord; out Bytes: TBytes): LongInt;
var
  Answer: Int64;
  Total: QWord;
  Offset: QWord;
  Piece: QWord;
begin
  Bytes := nil;
  Answer := ReadPiece(Kind, Index, nil, 0, 0);
  if Answer < 0 then
    Exit(LongInt(-Answer));
  Total := QWord(Answer);
  SetLength(Bytes, Total);
  Offset := 0;
  while Offset < Total do
  begin
    Piece := Total - Offset;
    if Piece > PieceBytes then
      Piece := PieceBytes;
    Answer := ReadPiece(Kind, Index, @Bytes[Offset], Piece, Offset);
    if Answer < 0 then
    begin
      Bytes := nil;
      Exit(LongInt(-Answer));
    end;
    Inc(Offset, Piece);
  end;
  Result := ErrorNone;
end;

function ReadLiveHardwareBytes(Kind, Index, Capacity: QWord; out Bytes: TBytes): LongInt;
var
  Answer: Int64;
begin
  Bytes := nil;
  SetLength(Bytes, Capacity);
  Answer := ReadPiece(Kind, Index, @Bytes[0], Capacity, 0);
  if Answer < 0 then
  begin
    Bytes := nil;
    Exit(LongInt(-Answer));
  end;
  if QWord(Answer) < Capacity then
    SetLength(Bytes, Answer);
  Result := ErrorNone;
end;

end.
