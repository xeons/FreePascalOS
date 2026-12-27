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
  The USB CCID protocol (Integrated Circuit(s) Cards Interface Devices
  1.1, usb.org; pcsc-lite's ccid driver read for behaviour, nothing
  translated): the class descriptor, the messages and their answers,
  and the card's answer to reset (ISO/IEC 7816-3, 8) with the
  parameters a reader is given for T=0 or T=1, and the PPS exchange
  (ISO/IEC 7816-3, 9) that moves a card to the rate of its TA1 when
  the reader does not do it itself.

  A message on bulk OUT and an answer on bulk IN are a 10-byte header
  (the message type, the data's length little-endian in 4 bytes, the
  slot, a sequence number, three bytes the message's own) and the data.
  An answer's three are its status (bits 0-1 the card: present and
  active, present and inactive, absent; bits 6-7 the command: done,
  failed, more time needed), the error and a third (the chain
  parameter, clock status or protocol). The reader tells of a card put
  in or taken out on its interrupt endpoint (NotifySlotChange: two bits
  a slot, present and changed).
}
unit Ccid.Protocol;

{$mode objfpc}{$H+}

interface

uses
  SysUtils;

const
  CcidHeaderBytes = 10;
  CcidClassDescriptor = $21;

  CcidSetParameters = $61;
  CcidPowerOn = $62;
  CcidPowerOff = $63;
  CcidGetSlotStatus = $65;
  CcidEscape = $6B;
  CcidGetParameters = $6C;
  CcidResetParameters = $6D;
  CcidXfrBlock = $6F;
  CcidAbort = $72;

  CcidDataBlock = $80;
  CcidSlotStatus = $81;
  CcidParameters = $82;
  CcidEscapeAnswer = $83;

  CcidNotifySlotChange = $50;
  CcidHardwareError = $51;

  CcidCardActive = 0;
  CcidCardInactive = 1;
  CcidCardAbsent = 2;
  CcidCommandDone = 0;
  CcidCommandFailed = 1;
  CcidTimeExtension = 2;

  CcidErrorCardMute = $FE;
  CcidErrorXfrParity = $FD;
  CcidErrorOverrun = $FC;
  CcidErrorHardware = $FB;
  CcidErrorBadAtrTs = $F8;
  CcidErrorBadAtrTck = $F7;
  CcidErrorProtocolNotSupported = $F6;
  CcidErrorClassNotSupported = $F5;
  CcidErrorProcedureByteConflict = $F4;
  CcidErrorDeactivatedProtocol = $F3;
  CcidErrorBusyWithAutoSequence = $F2;
  CcidErrorPinTimeout = $F0;
  CcidErrorPinCanceled = $EF;
  CcidErrorSlotBusy = $E0;
  CcidErrorCommandNotSupported = $00;

  { dwFeatures' exchange level. }
  CcidLevelMask = $00070000;
  CcidLevelCharacter = $00000000;
  CcidLevelTpdu = $00010000;
  CcidLevelShortApdu = $00020000;
  CcidLevelExtendedApdu = $00040000;
  CcidAutoParameters = $00000002;
  CcidAutoPpsByReader = $00000040;
  CcidAutoPpsCurrent = $00000080;
  CcidAutoIfsd = $00000400;

  { The class requests. }
  CcidRequestAbort = 1;

type
  TCcidDescriptor = record
    Found: Boolean;
    Release: Word;
    MaximumSlot: Byte;
    Voltages: Byte;
    Protocols: LongWord;
    DefaultClock, MaximumClock: LongWord;
    DataRate, MaximumDataRate: LongWord;
    MaximumIfsd: LongWord;
    Features: LongWord;
    MaximumMessage: LongWord;
    PinSupport: Byte;
    BusySlots: Byte;
  end;

  TCcidAnswer = record
    MessageType: Byte;
    Slot, Sequence: Byte;
    Status, Error, Third: Byte;
    Data: TBytes;
  end;

  TCcidAssembler = class
  private
    FPending: TBytes;
  public
    procedure Add(const Data: TBytes);
    function Take(out Answer: TCcidAnswer): Boolean;
    procedure Clear;
  end;

  TAtr = record
    Valid: Boolean;
    Inverse: Boolean;
    { The protocols offered (bit T), the first one offered. }
    Protocols: LongWord;
    FirstProtocol: LongInt;
    { TA1 (Fi and Di), 11h if absent. }
    FiDi: Byte;
    HasTa1: Boolean;
    { TA2: a specific mode (the reader must use its protocol). }
    SpecificMode: Boolean;
    SpecificProtocol: LongInt;
    { TA2's bit 5: the specific mode's rate is implicit, not TA1's. }
    ImplicitParameters: Boolean;
    GuardTime: Byte;
    { TC2 for T=0. }
    WaitingInteger: Byte;
    { T=1: IFSC, CWI and BWI, CRC (not LRC). }
    Ifsc: Byte;
    Cwi, Bwi: Byte;
    UsesCrc: Boolean;
    Historical: TBytes;
  end;

function BuildCcidMessage(MessageType, Slot, Sequence, First, Second, Third: Byte; const Data: TBytes): TBytes;
function CcidCardState(Status: Byte): LongInt;
function CcidCommandState(Status: Byte): LongInt;
function CcidErrorText(Error: Byte): string;
{ The CCID class descriptor of interface InterfaceNumber in a
  configuration descriptor. }
function ParseCcidDescriptor(const Configuration: TBytes; InterfaceNumber: Byte): TCcidDescriptor;
function ParseAtr(const Data: TBytes): TAtr;
{ SetParameters' data for Protocol (0 or 1) from the ATR. }
function AtrParameters(const Atr: TAtr; Protocol: LongInt): TBytes;
{ The protocol to use: the specific mode's, else T=1 if offered and the
  reader takes it, else T=0. -1: none in common. }
function ChooseProtocol(const Atr: TAtr; ReaderProtocols: LongWord): LongInt;
{ Bits a second at FiDi on a clock of ClockKhz (0: Fi or Di reserved). }
function CardBitRate(FiDi: Byte; ClockKhz: LongWord): LongWord;
{ The rate to ask the card for: its TA1 if the reader's default clock
  takes it within the reader's highest rate, else TA1's Fi with the
  largest lower Di that fits; 11h (the default) without TA1, or with
  none that fits or a clock not known. }
function ChooseFiDi(const Atr: TAtr; const Descriptor: TCcidDescriptor): Byte;
{ PPSS, PPS0 (the protocol, and PPS1 present if FiDi is not 11h),
  PPS1, PCK. }
function BuildPpsRequest(Protocol: LongInt; FiDi: Byte): TBytes;
{ The card's PPS answer: the same protocol, PPS1 echoed or left out
  (then the default rate), the check byte right. FiDi: the rate taken. }
function PpsAccepted(const Request, Response: TBytes; out FiDi: Byte): Boolean;
function HexOf(const Data: TBytes): string;
function BytesOfHex(const Text: string; out Data: TBytes): Boolean;

implementation

function HexOf(const Data: TBytes): string;
var
  Index: LongInt;
begin
  Result := '';
  for Index := 0 to High(Data) do
    Result := Result + IntToHex(Data[Index], 2);
end;

function BytesOfHex(const Text: string; out Data: TBytes): Boolean;
var
  Clean: string;
  Index, Value: LongInt;
begin
  Data := nil;
  Clean := '';
  for Index := 1 to Length(Text) do
    if not (Text[Index] in [' ', ':', #9]) then
      Clean := Clean + Text[Index];
  Result := not Odd(Length(Clean));
  if not Result then
    Exit;
  SetLength(Data, Length(Clean) div 2);
  for Index := 0 to High(Data) do
  begin
    if not TryStrToInt('$' + Copy(Clean, Index * 2 + 1, 2), Value) then
      Exit(False);
    Data[Index] := Byte(Value);
  end;
end;

function BuildCcidMessage(MessageType, Slot, Sequence, First, Second, Third: Byte; const Data: TBytes): TBytes;
var
  Count: LongWord;
begin
  Count := Length(Data);
  Result := nil;
  SetLength(Result, CcidHeaderBytes + Count);
  Result[0] := MessageType;
  Result[1] := Byte(Count);
  Result[2] := Byte(Count shr 8);
  Result[3] := Byte(Count shr 16);
  Result[4] := Byte(Count shr 24);
  Result[5] := Slot;
  Result[6] := Sequence;
  Result[7] := First;
  Result[8] := Second;
  Result[9] := Third;
  if Count > 0 then
    Move(Data[0], Result[CcidHeaderBytes], Count);
end;

function CcidCardState(Status: Byte): LongInt;
begin
  Result := Status and 3;
end;

function CcidCommandState(Status: Byte): LongInt;
begin
  Result := (Status shr 6) and 3;
end;

function CcidErrorText(Error: Byte): string;
begin
  case Error of
    CcidErrorCardMute: Result := 'the card does not answer';
    CcidErrorXfrParity: Result := 'a parity error';
    CcidErrorOverrun: Result := 'an overrun';
    CcidErrorHardware: Result := 'a hardware error';
    CcidErrorBadAtrTs: Result := 'a bad ATR (TS)';
    CcidErrorBadAtrTck: Result := 'a bad ATR (TCK)';
    CcidErrorProtocolNotSupported: Result := 'the protocol is not supported';
    CcidErrorClassNotSupported: Result := 'the voltage class is not supported';
    CcidErrorProcedureByteConflict: Result := 'a procedure byte conflict';
    CcidErrorDeactivatedProtocol: Result := 'the protocol is deactivated';
    CcidErrorBusyWithAutoSequence: Result := 'busy with an automatic sequence';
    CcidErrorPinTimeout: Result := 'the PIN entry timed out';
    CcidErrorPinCanceled: Result := 'the PIN entry was canceled';
    CcidErrorSlotBusy: Result := 'the slot is busy';
    CcidErrorCommandNotSupported: Result := 'the command is not supported';
  else
    Result := Format('error %.2Xh', [Error]);
  end;
end;

function GetLong(const Data: TBytes; Offset: LongInt): LongWord;
begin
  Result := LongWord(Data[Offset]) or (LongWord(Data[Offset + 1]) shl 8) or (LongWord(Data[Offset + 2]) shl 16) or
    (LongWord(Data[Offset + 3]) shl 24);
end;

function ParseCcidDescriptor(const Configuration: TBytes; InterfaceNumber: Byte): TCcidDescriptor;
var
  Offset, Size: LongInt;
  InOurs: Boolean;
begin
  Result := Default(TCcidDescriptor);
  Offset := 0;
  InOurs := False;
  while Offset + 2 <= Length(Configuration) do
  begin
    Size := Configuration[Offset];
    if (Size < 2) or (Offset + Size > Length(Configuration)) then
      Break;
    if (Configuration[Offset + 1] = 4) and (Size >= 9) then
      InOurs := (Configuration[Offset + 2] = InterfaceNumber) and (Configuration[Offset + 3] = 0)
    else if InOurs and (Configuration[Offset + 1] = CcidClassDescriptor) and (Size >= 54) then
    begin
      Result.Found := True;
      Result.Release := Word(Configuration[Offset + 2]) or (Word(Configuration[Offset + 3]) shl 8);
      Result.MaximumSlot := Configuration[Offset + 4];
      Result.Voltages := Configuration[Offset + 5];
      Result.Protocols := GetLong(Configuration, Offset + 6);
      Result.DefaultClock := GetLong(Configuration, Offset + 10);
      Result.MaximumClock := GetLong(Configuration, Offset + 14);
      Result.DataRate := GetLong(Configuration, Offset + 19);
      Result.MaximumDataRate := GetLong(Configuration, Offset + 23);
      Result.MaximumIfsd := GetLong(Configuration, Offset + 28);
      Result.Features := GetLong(Configuration, Offset + 40);
      Result.MaximumMessage := GetLong(Configuration, Offset + 44);
      Result.PinSupport := Configuration[Offset + 52];
      Result.BusySlots := Configuration[Offset + 53];
      Exit;
    end;
    Inc(Offset, Size);
  end;
end;

procedure TCcidAssembler.Add(const Data: TBytes);
begin
  FPending := Concat(FPending, Data);
end;

function TCcidAssembler.Take(out Answer: TCcidAnswer): Boolean;
var
  Count: LongWord;
begin
  Answer := Default(TCcidAnswer);
  if Length(FPending) < CcidHeaderBytes then
    Exit(False);
  Count := GetLong(FPending, 1);
  if Count > LongWord(Length(FPending) - CcidHeaderBytes) then
    Exit(False);
  Answer.MessageType := FPending[0];
  Answer.Slot := FPending[5];
  Answer.Sequence := FPending[6];
  Answer.Status := FPending[7];
  Answer.Error := FPending[8];
  Answer.Third := FPending[9];
  Answer.Data := Copy(FPending, CcidHeaderBytes, Count);
  Delete(FPending, 0, CcidHeaderBytes + LongInt(Count));
  Result := True;
end;

procedure TCcidAssembler.Clear;
begin
  FPending := nil;
end;

function ParseAtr(const Data: TBytes): TAtr;
var
  Offset, Level, Index, HistoricalCount, Protocol: LongInt;
  Y: Byte;
  Check: Byte;
  NeedsTck: Boolean;
  Ta, Tb, Tc: array[1..8] of LongInt;
  LevelProtocol: array[1..8] of LongInt;
begin
  Result := Default(TAtr);
  Result.FiDi := $11;
  Result.WaitingInteger := 10;
  Result.Ifsc := 32;
  Result.Cwi := 13;
  Result.Bwi := 4;
  Result.FirstProtocol := -1;
  Result.SpecificProtocol := -1;
  if Length(Data) < 2 then
    Exit;
  if Data[0] = $3B then
    Result.Inverse := False
  else if Data[0] = $3F then
    Result.Inverse := True
  else
    Exit;
  for Level := 1 to 8 do
  begin
    Ta[Level] := -1;
    Tb[Level] := -1;
    Tc[Level] := -1;
    LevelProtocol[Level] := 0;
  end;
  HistoricalCount := Data[1] and $0F;
  Y := Data[1] shr 4;
  Offset := 2;
  Level := 1;
  NeedsTck := False;
  repeat
    if (Y and 1) <> 0 then
    begin
      if Offset >= Length(Data) then
        Exit;
      Ta[Level] := Data[Offset];
      Inc(Offset);
    end;
    if (Y and 2) <> 0 then
    begin
      if Offset >= Length(Data) then
        Exit;
      Tb[Level] := Data[Offset];
      Inc(Offset);
    end;
    if (Y and 4) <> 0 then
    begin
      if Offset >= Length(Data) then
        Exit;
      Tc[Level] := Data[Offset];
      Inc(Offset);
    end;
    if (Y and 8) = 0 then
      Break;
    if Offset >= Length(Data) then
      Exit;
    Y := Data[Offset] shr 4;
    Protocol := Data[Offset] and $0F;
    Inc(Offset);
    if Level < 8 then
      LevelProtocol[Level + 1] := Protocol;
    Result.Protocols := Result.Protocols or (LongWord(1) shl Protocol);
    if Result.FirstProtocol < 0 then
      Result.FirstProtocol := Protocol;
    if Protocol <> 0 then
      NeedsTck := True;
    Inc(Level);
  until Level > 8;
  if Result.FirstProtocol < 0 then
  begin
    Result.FirstProtocol := 0;
    Result.Protocols := 1;
  end;
  if Offset + HistoricalCount > Length(Data) then
    Exit;
  Result.Historical := Copy(Data, Offset, HistoricalCount);
  Inc(Offset, HistoricalCount);
  if NeedsTck then
  begin
    if Offset >= Length(Data) then
      Exit;
    Check := 0;
    for Index := 1 to Offset do
      Check := Check xor Data[Index];
    if Check <> 0 then
      Exit;
  end;
  if Ta[1] >= 0 then
  begin
    Result.FiDi := Ta[1];
    Result.HasTa1 := True;
  end;
  if Tc[1] >= 0 then
    Result.GuardTime := Tc[1];
  if Ta[2] >= 0 then
  begin
    Result.SpecificMode := True;
    Result.SpecificProtocol := Ta[2] and $0F;
    Result.ImplicitParameters := (Ta[2] and $10) <> 0;
  end;
  if Tc[2] >= 0 then
    Result.WaitingInteger := Tc[2];
  { T=1's bytes: those of the first level after a TD naming T=1, from
    level 3 on. }
  for Level := 3 to 8 do
    if LevelProtocol[Level] = 1 then
    begin
      if Ta[Level] >= 0 then
        Result.Ifsc := Ta[Level];
      if Tb[Level] >= 0 then
      begin
        Result.Cwi := Tb[Level] and $0F;
        Result.Bwi := Tb[Level] shr 4;
      end;
      if Tc[Level] >= 0 then
        Result.UsesCrc := (Tc[Level] and 1) <> 0;
      Break;
    end;
  Result.Valid := True;
end;

function ChooseProtocol(const Atr: TAtr; ReaderProtocols: LongWord): LongInt;
begin
  if Atr.SpecificMode then
  begin
    if (ReaderProtocols and (LongWord(1) shl Atr.SpecificProtocol)) <> 0 then
      Exit(Atr.SpecificProtocol);
    Exit(-1);
  end;
  { The first offered is the default (ISO/IEC 7816-3, 8.2.3). }
  if ((Atr.Protocols and 1) <> 0) and ((ReaderProtocols and 1) <> 0) and (Atr.FirstProtocol = 0) then
    Exit(0);
  if ((Atr.Protocols and 2) <> 0) and ((ReaderProtocols and 2) <> 0) then
    Exit(1);
  if ((Atr.Protocols and 1) <> 0) and ((ReaderProtocols and 1) <> 0) then
    Exit(0);
  Result := -1;
end;

const
  { ISO/IEC 7816-3 tables 7 and 8 (0: reserved). }
  ClockRateFactors: array[0..15] of LongWord = (372, 372, 558, 744, 1116, 1488, 1860, 0, 0, 512, 768, 1024, 1536,
    2048, 0, 0);
  BaudRateFactors: array[0..15] of LongWord = (0, 1, 2, 4, 8, 16, 32, 64, 12, 20, 0, 0, 0, 0, 0, 0);

function CardBitRate(FiDi: Byte; ClockKhz: LongWord): LongWord;
var
  Fi, Di: LongWord;
begin
  Fi := ClockRateFactors[FiDi shr 4];
  Di := BaudRateFactors[FiDi and $0F];
  if (Fi = 0) or (Di = 0) then
    Exit(0);
  Result := LongWord((QWord(ClockKhz) * 1000 * Di) div Fi);
end;

function ChooseFiDi(const Atr: TAtr; const Descriptor: TCcidDescriptor): Byte;
var
  Best, Candidate: Byte;
  BestFactor, Factor, Rate: LongWord;
  Index: Integer;
begin
  Result := $11;
  if not Atr.HasTa1 or (Atr.FiDi = $11) or (Descriptor.DefaultClock = 0) or (Descriptor.MaximumDataRate = 0) then
    Exit;
  if CardBitRate(Atr.FiDi, Descriptor.DefaultClock) = 0 then
    Exit;
  Best := 0;
  BestFactor := 0;
  for Index := 1 to 15 do
  begin
    Factor := BaudRateFactors[Index];
    if (Factor = 0) or (Factor > BaudRateFactors[Atr.FiDi and $0F]) or (Factor <= BestFactor) then
      Continue;
    Candidate := (Atr.FiDi and $F0) or Byte(Index);
    Rate := CardBitRate(Candidate, Descriptor.DefaultClock);
    if Rate <= Descriptor.MaximumDataRate then
    begin
      Best := Candidate;
      BestFactor := Factor;
    end;
  end;
  if Best <> 0 then
    Result := Best;
end;

function BuildPpsRequest(Protocol: LongInt; FiDi: Byte): TBytes;
var
  Index: Integer;
begin
  Result := nil;
  if FiDi = $11 then
    Result := [$FF, Byte(Protocol and $0F), 0]
  else
    Result := [$FF, $10 or Byte(Protocol and $0F), FiDi, 0];
  for Index := 0 to High(Result) - 1 do
    Result[High(Result)] := Result[High(Result)] xor Result[Index];
end;

function PpsAccepted(const Request, Response: TBytes; out FiDi: Byte): Boolean;
var
  Index: Integer;
  Check: Byte;
  Expected: Integer;
begin
  FiDi := $11;
  Result := False;
  if (Length(Request) < 3) or (Length(Response) < 3) or (Response[0] <> $FF) then
    Exit;
  { The same protocol, and no PPS2 or PPS3 the request did not have. }
  if ((Response[1] and $0F) <> (Request[1] and $0F)) or ((Response[1] and $60) <> 0) then
    Exit;
  Expected := 3;
  if (Response[1] and $10) <> 0 then
  begin
    if ((Request[1] and $10) = 0) or (Response[2] <> Request[2]) then
      Exit;
    FiDi := Response[2];
    Expected := 4;
  end;
  if Length(Response) <> Expected then
    Exit;
  Check := 0;
  for Index := 0 to High(Response) do
    Check := Check xor Response[Index];
  Result := Check = 0;
end;

function AtrParameters(const Atr: TAtr; Protocol: LongInt): TBytes;
var
  Convention: Byte;
begin
  Result := nil;
  if Atr.Inverse then
    Convention := 2
  else
    Convention := 0;
  if Protocol = 0 then
  begin
    SetLength(Result, 5);
    Result[0] := Atr.FiDi;
    Result[1] := Convention;
    Result[2] := Atr.GuardTime;
    Result[3] := Atr.WaitingInteger;
    Result[4] := 0;
  end
  else
  begin
    SetLength(Result, 7);
    Result[0] := Atr.FiDi;
    Result[1] := $10 or Convention or Ord(Atr.UsesCrc);
    Result[2] := Atr.GuardTime;
    Result[3] := (Atr.Bwi shl 4) or Atr.Cwi;
    Result[4] := 0;
    Result[5] := Atr.Ifsc;
    Result[6] := 0;
  end;
end;

end.
