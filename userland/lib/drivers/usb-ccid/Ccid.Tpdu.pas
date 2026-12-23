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
  APDUs over a TPDU-level CCID reader (ISO/IEC 7816-3, 10 and 11;
  pcsc-lite's ccid read for behaviour): the reader moves the bytes, the
  host speaks the card's protocol. Each exchange is a step machine: Start
  gives the first block to send in an XfrBlock, Feed each answer, until
  it is done (Response: the data and the status word) or failed.

  T=0 (TT0Exchange): the APDU's case (1-4, short) made a TPDU; 6Cxx asks
  again with Le xx, 61xx fetches the rest with GET RESPONSE.

  T=1 (TT1Exchange): blocks of NAD, PCB, LEN, INF and the EDC (LRC, or
  CRC when the ATR says): the APDU in I-blocks of at most IFSC bytes
  (chained, each acknowledged by an R-block), the card's answer in
  I-blocks (chained ones acknowledged), its WTX and IFS requests
  answered, a bad block asked again (an R-block with the error) up to
  three times. Before the first exchange the host tells the card its
  IFSD (an S-block) unless the reader does.
}
unit Ccid.Tpdu;

{$mode objfpc}{$H+}

interface

uses
  SysUtils;

type
  TExchangeStep = (StepSend, StepDone, StepFailed);

  TTpduExchange = class
  protected
    FResponse: TBytes;
    FProblem: string;
    FWaitMultiplier: Byte;
  public
    function Start(const Apdu: TBytes; out Block: TBytes): TExchangeStep; virtual; abstract;
    function Feed(const Received: TBytes; out Block: TBytes): TExchangeStep; virtual; abstract;
    property Response: TBytes read FResponse;
    property Problem: string read FProblem;
    { BWI multiplier for the next XfrBlock (a WTX), 0 by default. }
    property WaitMultiplier: Byte read FWaitMultiplier;
  end;

  TT0Exchange = class(TTpduExchange)
  private
    FApdu: TBytes;
    FCase: LongInt;
    FLe: LongInt;
    FData: TBytes;
    FFetching: Boolean;
    function GetResponse(Count: Byte): TBytes;
  public
    function Start(const Apdu: TBytes; out Block: TBytes): TExchangeStep; override;
    function Feed(const Received: TBytes; out Block: TBytes): TExchangeStep; override;
  end;

  { One T=1 session's state (sequence numbers, IFSC), kept between
    exchanges while the card is powered. }
  TT1State = record
    SendSequence: Byte;
    ReceiveSequence: Byte;
    Ifsc: Byte;
    Ifsd: Byte;
    UsesCrc: Boolean;
    IfsdTold: Boolean;
  end;

  TT1Exchange = class(TTpduExchange)
  private
    FState: ^TT1State;
    FApdu: TBytes;
    FSent: LongInt;
    FPiece: LongInt;
    FLastBlock: TBytes;
    FRetries: LongInt;
    FTellingIfsd: Boolean;
    FReceiving: Boolean;
    function NextIBlock: TBytes;
    function Block(Pcb: Byte; const Information: TBytes): TBytes;
    function Retry(out Next: TBytes): TExchangeStep;
  public
    constructor Create(var State: TT1State);
    function Start(const Apdu: TBytes; out Block_: TBytes): TExchangeStep; override;
    function Feed(const Received: TBytes; out Block_: TBytes): TExchangeStep; override;
  end;

procedure ResetT1State(out State: TT1State; Ifsc: Byte; UsesCrc, ReaderTellsIfsd: Boolean);
function T1Lrc(const Data: TBytes; Count: LongInt): Byte;
function T1Crc(const Data: TBytes; Count: LongInt): Word;
{ A T=1 block (NAD 0) with its EDC. }
function MakeT1Block(Pcb: Byte; const Information: TBytes; UsesCrc: Boolean): TBytes;
{ Checks Data's EDC and length: its PCB and INF. }
function ParseT1Block(const Data: TBytes; UsesCrc: Boolean; out Pcb: Byte; out Information: TBytes): Boolean;

implementation

const
  MaximumRetries = 3;
  BlockIfsRequest = $C1;
  BlockIfsResponse = $E1;
  BlockAbortRequest = $C2;
  BlockWtxRequest = $C3;
  BlockWtxResponse = $E3;
  BlockResynchResponse = $E0;

function Bytes(const Values: array of Byte): TBytes;
var
  Index: LongInt;
begin
  Result := nil;
  SetLength(Result, Length(Values));
  for Index := 0 to High(Values) do
    Result[Index] := Values[Index];
end;

{ --- T=0 --------------------------------------------------------------------- }

function TT0Exchange.GetResponse(Count: Byte): TBytes;
begin
  Result := Bytes([FApdu[0], $C0, 0, 0, Count]);
end;

function TT0Exchange.Start(const Apdu: TBytes; out Block: TBytes): TExchangeStep;
var
  Lc: LongInt;
begin
  FApdu := Apdu;
  FData := nil;
  FResponse := nil;
  FFetching := False;
  FWaitMultiplier := 0;
  Block := nil;
  if Length(Apdu) < 4 then
  begin
    FProblem := 'an APDU is at least 4 bytes';
    Exit(StepFailed);
  end;
  if Length(Apdu) = 4 then
  begin
    FCase := 1;
    Block := Concat(Apdu, Bytes([0]));
  end
  else if Length(Apdu) = 5 then
  begin
    FCase := 2;
    FLe := Apdu[4];
    if FLe = 0 then
      FLe := 256;
    Block := Apdu;
  end
  else
  begin
    Lc := Apdu[4];
    if (Lc = 0) or (Length(Apdu) < 5 + Lc) or (Length(Apdu) > 6 + Lc) then
    begin
      FProblem := 'an extended APDU over T=0 (ENVELOPE) is not supported';
      Exit(StepFailed);
    end;
    if Length(Apdu) = 5 + Lc then
      FCase := 3
    else
    begin
      FCase := 4;
      FLe := Apdu[5 + Lc];
      if FLe = 0 then
        FLe := 256;
    end;
    Block := Copy(Apdu, 0, 5 + Lc);
  end;
  Result := StepSend;
end;

function TT0Exchange.Feed(const Received: TBytes; out Block: TBytes): TExchangeStep;
var
  Sw1, Sw2: Byte;
  Count: LongInt;
begin
  Block := nil;
  if Length(Received) < 2 then
  begin
    FProblem := 'the card answered no status word';
    Exit(StepFailed);
  end;
  Sw1 := Received[High(Received) - 1];
  Sw2 := Received[High(Received)];
  FData := Concat(FData, Copy(Received, 0, Length(Received) - 2));
  if (Sw1 = $6C) and (Length(Received) = 2) and ((FCase = 2) or FFetching) then
  begin
    { Wrong Le: the same command again with the card's. }
    if FFetching then
      Block := GetResponse(Sw2)
    else
      Block := Concat(Copy(FApdu, 0, 4), Bytes([Sw2]));
    Exit(StepSend);
  end;
  if (Sw1 = $61) and (FCase in [2, 4]) then
  begin
    Count := Sw2;
    if Count = 0 then
      Count := 256;
    if (FCase = 4) and not FFetching and (Count > FLe) then
      Count := FLe;
    FFetching := True;
    Block := GetResponse(Byte(Count));
    Exit(StepSend);
  end;
  FResponse := Concat(FData, Bytes([Sw1, Sw2]));
  Result := StepDone;
end;

{ --- T=1 --------------------------------------------------------------------- }

procedure ResetT1State(out State: TT1State; Ifsc: Byte; UsesCrc, ReaderTellsIfsd: Boolean);
begin
  State.SendSequence := 0;
  State.ReceiveSequence := 0;
  State.Ifsc := Ifsc;
  if State.Ifsc = 0 then
    State.Ifsc := 32;
  State.Ifsd := 254;
  State.UsesCrc := UsesCrc;
  State.IfsdTold := ReaderTellsIfsd;
end;

function T1Lrc(const Data: TBytes; Count: LongInt): Byte;
var
  Index: LongInt;
begin
  Result := 0;
  for Index := 0 to Count - 1 do
    Result := Result xor Data[Index];
end;

function T1Crc(const Data: TBytes; Count: LongInt): Word;
var
  Index, Bit: LongInt;
begin
  { ISO/IEC 13239's CRC (x^16 + x^12 + x^5 + 1, from FFFFh). }
  Result := $FFFF;
  for Index := 0 to Count - 1 do
  begin
    Result := Result xor (Word(Data[Index]) shl 8);
    for Bit := 1 to 8 do
      if (Result and $8000) <> 0 then
        Result := Word((Result shl 1) xor $1021)
      else
        Result := Word(Result shl 1);
  end;
end;

function MakeT1Block(Pcb: Byte; const Information: TBytes; UsesCrc: Boolean): TBytes;
var
  Crc: Word;
begin
  Result := Concat(Bytes([0, Pcb, Length(Information)]), Information);
  if UsesCrc then
  begin
    Crc := T1Crc(Result, Length(Result));
    Result := Concat(Result, Bytes([Byte(Crc shr 8), Byte(Crc)]));
  end
  else
    Result := Concat(Result, Bytes([T1Lrc(Result, Length(Result))]));
end;

function ParseT1Block(const Data: TBytes; UsesCrc: Boolean; out Pcb: Byte; out Information: TBytes): Boolean;
var
  Count, Edc: LongInt;
  Crc: Word;
begin
  Pcb := 0;
  Information := nil;
  if UsesCrc then
    Edc := 2
  else
    Edc := 1;
  if Length(Data) < 3 + Edc then
    Exit(False);
  Count := Data[2];
  if (Count = 255) or (Length(Data) <> 3 + Count + Edc) then
    Exit(False);
  if UsesCrc then
  begin
    Crc := T1Crc(Data, 3 + Count);
    if (Data[3 + Count] <> Byte(Crc shr 8)) or (Data[4 + Count] <> Byte(Crc)) then
      Exit(False);
  end
  else if T1Lrc(Data, 3 + Count) <> Data[3 + Count] then
    Exit(False);
  Pcb := Data[1];
  Information := Copy(Data, 3, Count);
  Result := True;
end;

constructor TT1Exchange.Create(var State: TT1State);
begin
  inherited Create;
  FState := @State;
end;

function TT1Exchange.Block(Pcb: Byte; const Information: TBytes): TBytes;
begin
  Result := MakeT1Block(Pcb, Information, FState^.UsesCrc);
  FLastBlock := Result;
end;

function TT1Exchange.NextIBlock: TBytes;
var
  Pcb: Byte;
begin
  FPiece := Length(FApdu) - FSent;
  if FPiece > FState^.Ifsc then
    FPiece := FState^.Ifsc;
  Pcb := FState^.SendSequence shl 6;
  if FSent + FPiece < Length(FApdu) then
    Pcb := Pcb or $20;
  Result := Block(Pcb, Copy(FApdu, FSent, FPiece));
end;

function TT1Exchange.Start(const Apdu: TBytes; out Block_: TBytes): TExchangeStep;
begin
  FApdu := Apdu;
  FSent := 0;
  FResponse := nil;
  FRetries := 0;
  FReceiving := False;
  FWaitMultiplier := 0;
  if not FState^.IfsdTold then
  begin
    FTellingIfsd := True;
    Block_ := Block(BlockIfsRequest, Bytes([FState^.Ifsd]));
    Exit(StepSend);
  end;
  FTellingIfsd := False;
  Block_ := NextIBlock;
  Result := StepSend;
end;

{ A bad block or one out of place: ask again (an R-block naming the error),
  three times at most. }
function TT1Exchange.Retry(out Next: TBytes): TExchangeStep;
begin
  Inc(FRetries);
  if FRetries > MaximumRetries then
  begin
    FProblem := 'the card''s blocks stay wrong (T=1)';
    Exit(StepFailed);
  end;
  Next := MakeT1Block($80 or (FState^.ReceiveSequence shl 4) or 1, nil, FState^.UsesCrc);
  Result := StepSend;
end;

function TT1Exchange.Feed(const Received: TBytes; out Block_: TBytes): TExchangeStep;
var
  Pcb: Byte;
  Information: TBytes;
begin
  Block_ := nil;
  FWaitMultiplier := 0;
  if not ParseT1Block(Received, FState^.UsesCrc, Pcb, Information) then
    Exit(Retry(Block_));
  if (Pcb and $80) = 0 then
  begin
    { An I-block: the card's answer (or a piece of it). }
    if FSent + FPiece < Length(FApdu) then
    begin
      FProblem := 'the card answered before the command was whole';
      Exit(StepFailed);
    end;
    if not FReceiving then
    begin
      FState^.SendSequence := FState^.SendSequence xor 1;
      FReceiving := True;
    end;
    if ((Pcb shr 6) and 1) <> FState^.ReceiveSequence then
      Exit(Retry(Block_));
    FState^.ReceiveSequence := FState^.ReceiveSequence xor 1;
    FRetries := 0;
    FResponse := Concat(FResponse, Information);
    if (Pcb and $20) <> 0 then
    begin
      Block_ := Block($80 or (FState^.ReceiveSequence shl 4), nil);
      Exit(StepSend);
    end;
    if Length(FResponse) < 2 then
    begin
      FProblem := 'the card answered no status word';
      Exit(StepFailed);
    end;
    Exit(StepDone);
  end;
  if (Pcb and $C0) = $80 then
  begin
    { An R-block: the next piece wanted, or the last block again. }
    if (Pcb and $0F) = 0 then
    begin
      if ((Pcb shr 4) and 1) = FState^.SendSequence then
      begin
        { It did not take the block: again. }
        Inc(FRetries);
        if FRetries > MaximumRetries then
        begin
          FProblem := 'the card keeps asking for a block again (T=1)';
          Exit(StepFailed);
        end;
        Block_ := FLastBlock;
        Exit(StepSend);
      end;
      if FSent + FPiece >= Length(FApdu) then
        Exit(Retry(Block_));
      FState^.SendSequence := FState^.SendSequence xor 1;
      Inc(FSent, FPiece);
      FRetries := 0;
      Block_ := NextIBlock;
      Exit(StepSend);
    end;
    Inc(FRetries);
    if FRetries > MaximumRetries then
    begin
      FProblem := 'the card keeps asking for a block again (T=1)';
      Exit(StepFailed);
    end;
    Block_ := FLastBlock;
    Exit(StepSend);
  end;
  { An S-block. }
  case Pcb of
    BlockIfsResponse:
      begin
        if FTellingIfsd then
        begin
          FTellingIfsd := False;
          FState^.IfsdTold := True;
          Block_ := NextIBlock;
          Exit(StepSend);
        end;
        Exit(Retry(Block_));
      end;
    BlockIfsRequest:
      begin
        if (Length(Information) = 1) and (Information[0] > 0) and (Information[0] < 255) then
          FState^.Ifsc := Information[0];
        Block_ := MakeT1Block(BlockIfsResponse, Information, FState^.UsesCrc);
        Exit(StepSend);
      end;
    BlockWtxRequest:
      begin
        if Length(Information) = 1 then
          FWaitMultiplier := Information[0];
        Block_ := MakeT1Block(BlockWtxResponse, Information, FState^.UsesCrc);
        Exit(StepSend);
      end;
    BlockAbortRequest:
      begin
        FProblem := 'the card aborted the exchange';
        Exit(StepFailed);
      end;
    BlockResynchResponse:
      begin
        FProblem := 'the card resynchronized';
        Exit(StepFailed);
      end;
  end;
  Result := Retry(Block_);
end;

end.
