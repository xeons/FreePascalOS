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
  RFCOMM frames (TS 07.10 as the Bluetooth RFCOMM specification uses
  it): the address byte (DLCI, C/R, EA), the control byte (SABM, UA,
  DM, DISC, UIH, with the P/F bit), the length (one byte, or two from
  128 on), the credit byte of credit based flow control, and the FCS
  (CRC-8, polynomial x^8 + x^2 + x + 1 reflected, over the address and
  control bytes for UIH and over the length too for the others). The
  multiplexer's commands on DLCI 0 (PN, MSC, RPN, RLS, Test, NSC) are
  UIH frames whose payload is a type byte, a length and the values.
  Pure: built and parsed here, sent by Bluetooth.Rfcomm.
}
unit Bluetooth.RfcommFrames;

{$mode objfpc}
{$pointermath on}

interface

const
  RfcommSabm = $2F;
  RfcommUa = $63;
  RfcommDm = $0F;
  RfcommDisc = $43;
  RfcommUih = $EF;
  RfcommPollFinal = $10;
  { Multiplexer command types (the type byte's upper six bits). }
  RfcommTest = $08;
  RfcommFlowOn = $28;
  RfcommFlowOff = $18;
  RfcommModemStatus = $38;
  RfcommNotSupported = $04;
  RfcommRemotePortNegotiation = $24;
  RfcommRemoteLineStatus = $14;
  RfcommParameterNegotiation = $20;
  { PN's convergence layer field: credit based flow control asked for
    (F0h) and granted (E0h). }
  RfcommCreditsRequest = $F0;
  RfcommCreditsGranted = $E0;
  { V.24 signals Linux sends in MSC: RTC, RTR, DV and EA. }
  RfcommModemSignals = $8D;
  RfcommFrameOverhead = 6;

type
  TRfcommFrame = record
    Dlci: Byte;
    CommandResponse: Boolean;
    { The control byte without P/F. }
    Control: Byte;
    PollFinal: Boolean;
    { A UIH frame with P/F under credit based flow control: Credits
      came before the data. }
    Credits: Byte;
    Data: PByte;
    Length: LongWord;
  end;

  TRfcommCommand = record
    CommandType: Byte;
    IsCommand: Boolean;
    Data: PByte;
    Length: LongWord;
  end;

  TRfcommParameters = record
    Dlci: Byte;
    FlowControl: Byte;
    Priority: Byte;
    MaximumFrame: Word;
    Credits: Byte;
  end;

function RfcommFcs(Data: PByte; Count: LongWord): Byte;
{ The DLCI of server channel Channel: the direction bit is 0 when the
  server is on the side that did not start the session (__dlci). }
function RfcommDlci(Channel: Byte; WeStartedSession: Boolean): Byte;
{ A whole frame in Output (at least Length + 6 bytes); its length.
  CommandResponse is the C/R bit as it goes in the address. Credits
  (with HasCredits) only on UIH. }
function BuildRfcommFrame(Output: PByte; Dlci: Byte; CommandResponse: Boolean; Control: Byte; PollFinal: Boolean;
  HasCredits: Boolean; Credits: Byte; Data: PByte; Length: LongWord): LongWord;
{ Parses a frame; False if it is cut short or its FCS is wrong.
  CreditsInUse: a UIH with P/F set carries a credit byte. }
function ParseRfcommFrame(Data: PByte; Length: LongWord; CreditsInUse: Boolean; out Frame: TRfcommFrame): Boolean;
{ A multiplexer command's payload (type, length, values) in Output;
  its length. }
function BuildRfcommCommand(Output: PByte; CommandType: Byte; IsCommand: Boolean; Values: PByte;
  Length: LongWord): LongWord;
function ParseRfcommCommand(Data: PByte; Length: LongWord; out Command: TRfcommCommand): Boolean;
procedure BuildRfcommParameters(const Parameters: TRfcommParameters; Output: PByte);
function ParseRfcommParameters(Data: PByte; Length: LongWord; out Parameters: TRfcommParameters): Boolean;

implementation

function RfcommFcs(Data: PByte; Count: LongWord): Byte;
var
  Crc: Byte;
  Index: LongWord;
  Bit: Integer;
begin
  Crc := $FF;
  for Index := 1 to Count do
  begin
    Crc := Crc xor Data[Index - 1];
    for Bit := 1 to 8 do
      if (Crc and 1) <> 0 then
        Crc := (Crc shr 1) xor $E0
      else
        Crc := Crc shr 1;
  end;
  Result := $FF - Crc;
end;

function RfcommDlci(Channel: Byte; WeStartedSession: Boolean): Byte;
begin
  Result := (Channel and $1F) shl 1;
  if not WeStartedSession then
    Result := Result or 1;
end;

function BuildRfcommFrame(Output: PByte; Dlci: Byte; CommandResponse: Boolean; Control: Byte; PollFinal: Boolean;
  HasCredits: Boolean; Credits: Byte; Data: PByte; Length: LongWord): LongWord;
var
  Position: LongWord;
  Index: LongWord;
begin
  Output[0] := (Dlci shl 2) or 1;
  if CommandResponse then
    Output[0] := Output[0] or 2;
  Output[1] := Control;
  if PollFinal then
    Output[1] := Output[1] or RfcommPollFinal;
  if Length < 128 then
  begin
    Output[2] := (Length shl 1) or 1;
    Position := 3;
  end
  else
  begin
    Output[2] := Byte(Length shl 1);
    Output[3] := Byte(Length shr 7);
    Position := 4;
  end;
  if HasCredits and (Control = RfcommUih) then
  begin
    Output[Position] := Credits;
    Inc(Position);
  end;
  for Index := 1 to Length do
    Output[Position + Index - 1] := Data[Index - 1];
  Inc(Position, Length);
  if Control = RfcommUih then
    Output[Position] := RfcommFcs(Output, 2)
  else
    Output[Position] := RfcommFcs(Output, 3);
  Result := Position + 1;
end;

function ParseRfcommFrame(Data: PByte; Length: LongWord; CreditsInUse: Boolean; out Frame: TRfcommFrame): Boolean;
var
  Position: LongWord;
  PayloadLength: LongWord;
  Expected: Byte;
begin
  Result := False;
  Frame.Dlci := 0;
  Frame.CommandResponse := False;
  Frame.Control := 0;
  Frame.PollFinal := False;
  Frame.Credits := 0;
  Frame.Data := nil;
  Frame.Length := 0;
  if Length < 4 then
    Exit;
  Frame.Dlci := Data[0] shr 2;
  Frame.CommandResponse := (Data[0] and 2) <> 0;
  Frame.Control := Data[1] and not RfcommPollFinal;
  Frame.PollFinal := (Data[1] and RfcommPollFinal) <> 0;
  if (Data[2] and 1) <> 0 then
  begin
    PayloadLength := Data[2] shr 1;
    Position := 3;
  end
  else
  begin
    PayloadLength := (Data[2] shr 1) or (LongWord(Data[3]) shl 7);
    Position := 4;
  end;
  if (Frame.Control = RfcommUih) and Frame.PollFinal and CreditsInUse then
  begin
    if Position >= Length then
      Exit;
    Frame.Credits := Data[Position];
    Inc(Position);
  end;
  if Position + PayloadLength + 1 > Length then
    Exit;
  if Frame.Control = RfcommUih then
    Expected := RfcommFcs(Data, 2)
  else
    Expected := RfcommFcs(Data, 3);
  if Data[Position + PayloadLength] <> Expected then
    Exit;
  Frame.Data := Data + Position;
  Frame.Length := PayloadLength;
  Result := True;
end;

function BuildRfcommCommand(Output: PByte; CommandType: Byte; IsCommand: Boolean; Values: PByte;
  Length: LongWord): LongWord;
var
  Index: LongWord;
begin
  Output[0] := (CommandType shl 2) or 1;
  if IsCommand then
    Output[0] := Output[0] or 2;
  Output[1] := (Length shl 1) or 1;
  for Index := 1 to Length do
    Output[1 + Index] := Values[Index - 1];
  Result := Length + 2;
end;

function ParseRfcommCommand(Data: PByte; Length: LongWord; out Command: TRfcommCommand): Boolean;
var
  Position: LongWord;
  ValueLength: LongWord;
begin
  Result := False;
  Command.CommandType := 0;
  Command.IsCommand := False;
  Command.Data := nil;
  Command.Length := 0;
  if Length < 2 then
    Exit;
  Command.CommandType := Data[0] shr 2;
  Command.IsCommand := (Data[0] and 2) <> 0;
  ValueLength := Data[1] shr 1;
  Position := 2;
  if (Data[1] and 1) = 0 then
  begin
    if Length < 3 then
      Exit;
    ValueLength := ValueLength or (LongWord(Data[2]) shl 7);
    Position := 3;
  end;
  if Position + ValueLength > Length then
    Exit;
  Command.Data := Data + Position;
  Command.Length := ValueLength;
  Result := True;
end;

procedure BuildRfcommParameters(const Parameters: TRfcommParameters; Output: PByte);
begin
  Output[0] := Parameters.Dlci;
  Output[1] := Parameters.FlowControl;
  Output[2] := Parameters.Priority;
  Output[3] := 0;
  Output[4] := Byte(Parameters.MaximumFrame);
  Output[5] := Byte(Parameters.MaximumFrame shr 8);
  Output[6] := 0;
  Output[7] := Parameters.Credits;
end;

function ParseRfcommParameters(Data: PByte; Length: LongWord; out Parameters: TRfcommParameters): Boolean;
begin
  Result := Length >= 8;
  if not Result then
  begin
    Parameters.Dlci := 0;
    Parameters.FlowControl := 0;
    Parameters.Priority := 0;
    Parameters.MaximumFrame := 0;
    Parameters.Credits := 0;
    Exit;
  end;
  Parameters.Dlci := Data[0] and $3F;
  Parameters.FlowControl := Data[1];
  Parameters.Priority := Data[2] and $3F;
  Parameters.MaximumFrame := Data[4] or (Word(Data[5]) shl 8);
  Parameters.Credits := Data[7] and 7;
end;

end.
