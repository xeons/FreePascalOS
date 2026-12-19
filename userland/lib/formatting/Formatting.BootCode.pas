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
  The boot code of a FAT or exFAT volume that holds no system: started
  by a PC's BIOS, it says so, waits for a key and asks the BIOS to try
  the next device (int 19h). 16-bit real mode, loaded at 0000:7C00.
}
unit Formatting.BootCode;

{$mode objfpc}{$H+}
{$pointermath on}

interface

{ Puts the code at Offset of a boot sector loaded at 7C00h; it must
  fit before Limit. }
procedure PutNoSystemBootCode(Sector: PByte; Offset, Limit: Word);

implementation

uses
  Formatting.Bytes,
  Formatting.Targets;

const
  LoadAddress = $7C00;
  Message = 'This volume holds no operating system to start.'#13#10 +
    'Press a key to try again.'#13#10;
  Code: array[0..28] of Byte = (
    $0E, $1F,                { push cs; pop ds }
    $BE, $00, $00,           { mov si, message }
    $AC,                     { next: lodsb }
    $22, $C0,                { and al, al }
    $74, $0B,                { jz wait }
    $56,                     { push si }
    $B4, $0E,                { mov ah, 0Eh (teletype output) }
    $BB, $07, $00,           { mov bx, 0007h }
    $CD, $10,                { int 10h }
    $5E,                     { pop si }
    $EB, $F0,                { jmp next }
    $32, $E4,                { wait: xor ah, ah }
    $CD, $16,                { int 16h (read a key) }
    $CD, $19,                { int 19h (boot the next device) }
    $EB, $FE);               { jmp $ }

procedure PutNoSystemBootCode(Sector: PByte; Offset, Limit: Word);
var
  MessageOffset: Word;
begin
  MessageOffset := Offset + SizeOf(Code);
  if MessageOffset + Length(Message) + 1 > Limit then
    raise EFormatError.Create('the boot code does not fit');
  Move(Code[0], Sector[Offset], SizeOf(Code));
  PutLittle16(Sector, Offset + 3, LoadAddress + MessageOffset);
  PutText(Sector, MessageOffset, Message, Length(Message) + 1, 0);
end;

end.
