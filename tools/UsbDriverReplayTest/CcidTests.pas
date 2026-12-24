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
  usb-ccid on modelled CCID readers and cards (docs/architecture/
  driver-framework-user-mode-u3.md, "Smart cards"):

    - the protocol: a message's bytes, answers cut across reads, the
      class descriptor (QEMU's usb-ccid's values), ATRs (T=0 only; T=1
      with TA1, IFSC, BWI/CWI and its TCK; a wrong TCK; TA2's specific
      mode), SetParameters' data, the protocol chosen; PPS: the rates,
      TA1 or a lower Di the reader allows, the request and the card's
      answer (echoed, PPS1 left out, refusals);
    - T=0: 6Cxx (Le again) and 61xx (GET RESPONSE) on a modelled card;
    - T=1: the IFSD told, a command chained in IFSC pieces, an answer
      chained, a WTX request answered (and its BWI on the next
      XfrBlock), a block with a bad LRC asked again;
    - the driver on a TPDU reader: the registration, the slots' states,
      a card put in (NotifySlotChange), powered on (the ATR, T=1, no
      SetParameters when the reader sets them; when it does not, PPS
      and SetParameters at TA1's rate, a refused or unanswered PPS
      powering the card on again at the default rate), APDUs, a time extension, the card taken out, an
      answer that never comes, the unplug;
    - an APDU-level reader: an answer chained (bChainParameter);
    - a character-level reader refused.
}
unit CcidTests;

{$mode objfpc}{$H+}

interface

procedure TestCcid;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  TestChecks,
  Sys.Objects,
  Driver.Objects,
  Driver.UsbBus,
  Driver.UsbClass,
  Driver.UsbReplay,
  Ccid.Protocol,
  Ccid.Tpdu,
  Ccid.Driver,
  Smartcard.Messages,
  UsbDriverHarness;

const
  T1Atr = '3B94188131FE4546504F538D';

function Bytes(const Values: array of Byte): TBytes;
var
  Index: LongInt;
begin
  Result := nil;
  SetLength(Result, Length(Values));
  for Index := 0 to High(Values) do
    Result[Index] := Values[Index];
end;

function HexBytes(const Text: string): TBytes;
begin
  BytesOfHex(Text, Result);
end;

function Filled(Count: LongInt; Seed: Byte): TBytes;
var
  Index: LongInt;
begin
  Result := nil;
  SetLength(Result, Count);
  for Index := 0 to Count - 1 do
    Result[Index] := Byte(Index * 3 + Seed);
end;

{ --- A modelled T=1 card ----------------------------------------------------- }

type
  TT1Card = class
  public
    Ifsd: Byte;
    Ns, Nr: Byte;
    Command: TBytes;
    Pending: TBytes;
    PendingSent: LongInt;
    WtxAsked, CorruptOnce, Corrupted: Boolean;
    Blocks: string;
    function Answer(const Block: TBytes): TBytes;
    function ResponseFor(const Apdu: TBytes): TBytes;
    function NextPiece: TBytes;
  end;

function TT1Card.ResponseFor(const Apdu: TBytes): TBytes;
begin
  if (Length(Apdu) >= 4) and (Apdu[1] = $CA) then
    Result := Concat(Filled(300, 7), Bytes([$90, 0]))
  else
    Result := Concat(Bytes([Length(Apdu)]), Bytes([$90, 0]));
end;

function TT1Card.NextPiece: TBytes;
var
  Piece: LongInt;
  Pcb: Byte;
begin
  Piece := Length(Pending) - PendingSent;
  if Piece > Ifsd then
    Piece := Ifsd;
  Pcb := Ns shl 6;
  if PendingSent + Piece < Length(Pending) then
    Pcb := Pcb or $20;
  Result := MakeT1Block(Pcb, Copy(Pending, PendingSent, Piece), False);
  if CorruptOnce and not Corrupted then
  begin
    Corrupted := True;
    Result[High(Result)] := Result[High(Result)] xor $55;
  end;
end;

function TT1Card.Answer(const Block: TBytes): TBytes;
var
  Pcb: Byte;
  Information: TBytes;
begin
  Result := nil;
  if not ParseT1Block(Block, False, Pcb, Information) then
    Exit(MakeT1Block($81 or (Nr shl 4), nil, False));
  Blocks := Blocks + IntToHex(Pcb, 2) + ' ';
  if Pcb = $C1 then
  begin
    Ifsd := Information[0];
    Exit(MakeT1Block($E1, Information, False));
  end;
  if Pcb = $E3 then
  begin
    Pending := ResponseFor(Command);
    PendingSent := 0;
    Exit(NextPiece);
  end;
  if (Pcb and $80) = 0 then
  begin
    Command := Concat(Command, Information);
    Nr := Nr xor 1;
    if (Pcb and $20) <> 0 then
      Exit(MakeT1Block($80 or (Nr shl 4), nil, False));
    if (Length(Command) = 4) and (Command[1] = $10) and not WtxAsked then
    begin
      WtxAsked := True;
      Exit(MakeT1Block($C3, Bytes([3]), False));
    end;
    Pending := ResponseFor(Command);
    PendingSent := 0;
    Exit(NextPiece);
  end;
  if (Pcb and $C0) = $80 then
  begin
    if (Pcb and $0F) <> 0 then
      Exit(NextPiece);
    { The next piece of a chained answer. }
    Inc(PendingSent, Ifsd);
    Ns := Ns xor 1;
    Exit(NextPiece);
  end;
end;

{ After the card's last I-block of an answer: ready for the next command. }
procedure CardDone(Card: TT1Card);
begin
  Card.Ns := Card.Ns xor 1;
  Card.Command := nil;
end;

{ Runs Apdu through Exchange against Card; the response, or nil. }
function RunT1(Card: TT1Card; Exchange: TTpduExchange; const Apdu: TBytes; out Multipliers: string): TBytes;
var
  Block, Received: TBytes;
  Step: TExchangeStep;
  Rounds: LongInt;
begin
  Result := nil;
  Multipliers := '';
  Step := Exchange.Start(Apdu, Block);
  Rounds := 0;
  while (Step = StepSend) and (Rounds < 50) do
  begin
    Multipliers := Multipliers + IntToStr(Exchange.WaitMultiplier);
    Received := Card.Answer(Block);
    Step := Exchange.Feed(Received, Block);
    Inc(Rounds);
  end;
  if Step = StepDone then
  begin
    Result := Exchange.Response;
    CardDone(Card);
  end;
end;

procedure TestProtocolUnits;
var
  Message, Configuration, Parameters: TBytes;
  Assembler: TCcidAssembler;
  Reply: TCcidAnswer;
  Descriptor: TCcidDescriptor;
  Atr: TAtr;
  FiDi: Byte;
begin
  Message := BuildCcidMessage(CcidXfrBlock, 0, 5, 4, 0, 0, Bytes([0, $A4, 4, 0]));
  Check(HexOf(Message) = '6F04000000000504000000A40400', 'ccid: an XfrBlock''s bytes');
  Assembler := TCcidAssembler.Create;
  Message := BuildCcidMessage(CcidDataBlock, 0, 7, 0, 0, 0, Filled(100, 1));
  Assembler.Add(Copy(Message, 0, 64));
  Check(not Assembler.Take(Reply), 'ccid: half an answer waits');
  Assembler.Add(Copy(Message, 64, MaxInt));
  Check(Assembler.Take(Reply) and (Reply.MessageType = CcidDataBlock) and (Reply.Sequence = 7) and
    (Length(Reply.Data) = 100), 'ccid: an answer cut across reads');
  Assembler.Free;
  Configuration := Concat(HexBytes('09020000010100A032'), HexBytes('09040000030B000000'),
    HexBytes('36211001000701000000A00F000000000100008025000000C2010000FE0000000000000000000000FE04010012000100FFFF00000001'));
  Descriptor := ParseCcidDescriptor(Configuration, 0);
  Check(Descriptor.Found and (Descriptor.Release = $0110) and (Descriptor.MaximumSlot = 0) and
    (Descriptor.Protocols = 1) and (Descriptor.Features = $000104FE) and (Descriptor.MaximumMessage = $00010012) and
    ((Descriptor.Features and CcidLevelMask) = CcidLevelTpdu), 'ccid: QEMU''s class descriptor (TPDU, T=0, 65554)');
  Atr := ParseAtr(HexBytes('3B021450'));
  Check(Atr.Valid and (Atr.Protocols = 1) and (Atr.FirstProtocol = 0) and (Atr.FiDi = $11) and
    (Length(Atr.Historical) = 2), 'ccid: a T=0 ATR');
  Atr := ParseAtr(HexBytes(T1Atr));
  Check(Atr.Valid and (Atr.Protocols = 2) and (Atr.FiDi = $18) and (Atr.Ifsc = $FE) and (Atr.Bwi = 4) and
    (Atr.Cwi = 5) and not Atr.UsesCrc and (HexOf(Atr.Historical) = '46504F53'), 'ccid: a T=1 ATR (TA1, IFSC, BWI, CWI)');
  Check(not ParseAtr(HexBytes('3B94188131FE4546504F5300')).Valid, 'ccid: a wrong TCK is refused');
  Check((ChooseProtocol(Atr, 3) = 1) and (ChooseProtocol(Atr, 1) = -1), 'ccid: the protocol chosen');
  Parameters := AtrParameters(Atr, 1);
  Check(HexOf(Parameters) = '18100045' + '00FE00', 'ccid: SetParameters for T=1');
  Check(HexOf(AtrParameters(ParseAtr(HexBytes('3B021450')), 0)) = '1100000A00',
    'ccid: SetParameters for T=0');
  { PPS. }
  Check((CardBitRate($11, 4000) = 10752) and (CardBitRate($18, 4000) = 129032) and (CardBitRate($71, 4000) = 0),
    'ccid: a card''s bit rate from Fi, Di and the clock');
  Descriptor.DefaultClock := 4000;
  Descriptor.MaximumDataRate := 344086;
  Check(ChooseFiDi(Atr, Descriptor) = $18, 'ccid: TA1 taken when the reader is fast enough');
  Descriptor.MaximumDataRate := 50000;
  Check(ChooseFiDi(Atr, Descriptor) = $13, 'ccid: a lower Di when the reader is not');
  Descriptor.MaximumDataRate := 9600;
  Check(ChooseFiDi(Atr, Descriptor) = $11, 'ccid: the default rate when nothing fits');
  Check(HexOf(BuildPpsRequest(1, $18)) = 'FF1118F6', 'ccid: a PPS request with PPS1');
  Check(HexOf(BuildPpsRequest(1, $11)) = 'FF01FE', 'ccid: a PPS request for the protocol only');
  Check(PpsAccepted(HexBytes('FF1118F6'), HexBytes('FF1118F6'), FiDi) and (FiDi = $18), 'ccid: PPS echoed');
  Check(PpsAccepted(HexBytes('FF1118F6'), HexBytes('FF01FE'), FiDi) and (FiDi = $11),
    'ccid: PPS1 left out: the default rate');
  Check(not PpsAccepted(HexBytes('FF1118F6'), HexBytes('FF1113FD'), FiDi), 'ccid: another rate is a refusal');
  Check(not PpsAccepted(HexBytes('FF1118F6'), HexBytes('FF1018F7'), FiDi), 'ccid: another protocol is a refusal');
  Check(not PpsAccepted(HexBytes('FF1118F6'), HexBytes('FF1118F7'), FiDi), 'ccid: a wrong PCK is a refusal');
  Atr := ParseAtr(HexBytes('3B951810004546504F53'));
  Check(Atr.SpecificMode and not Atr.ImplicitParameters and (Atr.SpecificProtocol = 0), 'ccid: TA2''s specific mode');
end;

procedure TestT0;
var
  Exchange: TT0Exchange;
  Block, Response: TBytes;
  Sent: string;
begin
  Exchange := TT0Exchange.Create;
  Sent := '';
  Check(Exchange.Start(HexBytes('00CA000000'), Block) = StepSend, 'ccid T=0: case 2 starts');
  Sent := Sent + HexOf(Block) + ' ';
  Check(Exchange.Feed(HexBytes('6C10'), Block) = StepSend, 'ccid T=0: 6Cxx asks again');
  Sent := Sent + HexOf(Block) + ' ';
  Response := Concat(Filled(16, 1), Bytes([$90, 0]));
  Check((Exchange.Feed(Response, Block) = StepDone) and (Length(Exchange.Response) = 18) and
    (Sent = '00CA000000 00CA000010 '), 'ccid T=0: Le corrected, the data and 9000');
  Exchange.Free;
  Exchange := TT0Exchange.Create;
  Check(Exchange.Start(HexBytes('00A4040005A00000000300'), Block) = StepSend, 'ccid T=0: case 4 starts');
  Sent := HexOf(Block) + ' ';
  Check(Exchange.Feed(HexBytes('610A'), Block) = StepSend, 'ccid T=0: 61xx fetches');
  Sent := Sent + HexOf(Block) + ' ';
  Check((Exchange.Feed(Concat(Filled(10, 2), Bytes([$90, 0])), Block) = StepDone) and
    (Sent = '00A4040005A000000003 00C000000A ') and (Length(Exchange.Response) = 12),
    'ccid T=0: case 4 without Le, then GET RESPONSE');
  Exchange.Free;
end;

procedure TestT1;
var
  State: TT1State;
  Card: TT1Card;
  Exchange: TT1Exchange;
  Response: TBytes;
  Multipliers: string;
begin
  ResetT1State(State, 16, False, False);
  Card := TT1Card.Create;
  Card.Ifsd := 32;
  Exchange := TT1Exchange.Create(State);
  Response := RunT1(Card, Exchange, Concat(HexBytes('00DA0000'), Bytes([36]), Filled(36, 5)), Multipliers);
  Check((Length(Response) = 3) and (Response[0] = 41) and (Response[1] = $90), 'ccid T=1: a command chained in '
    + 'IFSC pieces, answered');
  Check(Copy(Card.Blocks, 1, 12) = 'C1 20 60 00 ', 'ccid T=1: the IFSD told first, then I-blocks chained');
  Check(Card.Ifsd = 254, 'ccid T=1: IFSD 254');
  Exchange.Free;
  Exchange := TT1Exchange.Create(State);
  Card.Blocks := '';
  Response := RunT1(Card, Exchange, HexBytes('00CA000000'), Multipliers);
  Check((Length(Response) = 302) and (Response[300] = $90), 'ccid T=1: an answer chained across I-blocks');
  Exchange.Free;
  Exchange := TT1Exchange.Create(State);
  Response := RunT1(Card, Exchange, HexBytes('80100000'), Multipliers);
  Check((Length(Response) = 3) and (Pos('3', Multipliers) > 0), 'ccid T=1: a WTX answered, its BWI on the next block');
  Exchange.Free;
  Exchange := TT1Exchange.Create(State);
  Card.CorruptOnce := True;
  Response := RunT1(Card, Exchange, HexBytes('00B0000010'), Multipliers);
  Check((Length(Response) = 3) and Card.Corrupted, 'ccid T=1: a block with a bad LRC asked again');
  Exchange.Free;
  Card.Free;
end;

{ --- A modelled reader -------------------------------------------------------- }

type
  TReaderModel = class(TModelUsbBus)
  protected
    function AnswerControl(Setup: QWord; const Data: TBytes; out Answer: TBytes): LongInt; override;
    function TakeOut(Endpoint: Byte; const Data: TBytes): LongInt; override;
  public
    Configuration: TBytes;
    Pending: TBytes;
    Messages: string;
    CardIn, Powered: Boolean;
    Card: TT1Card;
    ApduLevel, Silent, Extension: Boolean;
    LastParameters: TBytes;
    LastBwi: Byte;
    { PPS: 0 the card echoes it, 1 answers another rate, 2 mute. }
    PpsAnswer: LongInt;
    LastPps: TBytes;
    ChainStep: LongInt;
    procedure Reply(MessageType, Slot, Sequence, Status, Error, Third: Byte; const Data: TBytes);
  end;

function ReaderConfiguration(Features: LongWord): TBytes;
var
  Descriptor: TBytes;
begin
  Descriptor := HexBytes('36211001000703000000A00F000000000100008025000000C2010000FE00000000000000000000000000000012000100FFFF00000001');
  Descriptor[40] := Byte(Features);
  Descriptor[41] := Byte(Features shr 8);
  Descriptor[42] := Byte(Features shr 16);
  Descriptor[43] := Byte(Features shr 24);
  Result := Concat(HexBytes('09020000010100A032'), HexBytes('09040000030B000000'), Descriptor);
  Result[2] := Byte(Length(Result));
end;

function TReaderModel.AnswerControl(Setup: QWord; const Data: TBytes; out Answer: TBytes): LongInt;
begin
  Answer := nil;
  if (Byte(Setup) = $80) and (Byte(Setup shr 8) = 6) and (Word(Setup shr 16) = $0200) then
  begin
    Answer := Copy(Configuration, 0, Word(Setup shr 48));
    Exit(ErrorNone);
  end;
  Result := ErrorIo;
end;

procedure TReaderModel.Reply(MessageType, Slot, Sequence, Status, Error, Third: Byte; const Data: TBytes);
var
  Message: TBytes;
begin
  Message := BuildCcidMessage(MessageType, Slot, Sequence, Status, Error, Third, Data);
  Pending := Concat(Pending, Message);
end;

function TReaderModel.TakeOut(Endpoint: Byte; const Data: TBytes): LongInt;
var
  Kind, Sequence, CardState: Byte;
  Payload, Answer: TBytes;
begin
  Result := ErrorNone;
  if Length(Data) < CcidHeaderBytes then
    Exit(ErrorIo);
  Kind := Data[0];
  Sequence := Data[6];
  Payload := Copy(Data, CcidHeaderBytes, MaxInt);
  Messages := Messages + IntToHex(Kind, 2) + ' ';
  if Silent then
    Exit;
  if not CardIn then
    CardState := CcidCardAbsent
  else if Powered then
    CardState := CcidCardActive
  else
    CardState := CcidCardInactive;
  case Kind of
    CcidGetSlotStatus:
      Reply(CcidSlotStatus, 0, Sequence, CardState, 0, 0, nil);
    CcidPowerOn:
      if not CardIn then
        Reply(CcidDataBlock, 0, Sequence, CcidCardAbsent or $40, CcidErrorCardMute, 0, nil)
      else
      begin
        Powered := True;
        Card.Ns := 0;
        Card.Nr := 0;
        Card.Command := nil;
        Reply(CcidDataBlock, 0, Sequence, CcidCardActive, 0, 0, HexBytes(T1Atr));
      end;
    CcidPowerOff:
      begin
        Powered := False;
        Reply(CcidSlotStatus, 0, Sequence, CcidCardInactive, 0, 0, nil);
      end;
    CcidSetParameters:
      begin
        LastParameters := Payload;
        Reply(CcidParameters, 0, Sequence, CcidCardActive, 0, Data[7], Payload);
      end;
    CcidXfrBlock:
      begin
        LastBwi := Data[7];
        if not CardIn then
          Reply(CcidDataBlock, 0, Sequence, CcidCardAbsent or $40, CcidErrorCardMute, 0, nil)
        else if (Length(Payload) >= 3) and (Payload[0] = $FF) then
        begin
          LastPps := Payload;
          case PpsAnswer of
            0: Reply(CcidDataBlock, 0, Sequence, CcidCardActive, 0, 0, Payload);
            1: Reply(CcidDataBlock, 0, Sequence, CcidCardActive, 0, 0, HexBytes('FF1113FD'));
          else
            Reply(CcidDataBlock, 0, Sequence, CcidCardActive or $40, CcidErrorCardMute, 0, nil);
          end;
        end
        else if ApduLevel then
        begin
          if (Length(Payload) = 0) and (Data[8] = $10) then
            Reply(CcidDataBlock, 0, Sequence, CcidCardActive, 0, 2, Concat(Filled(50, 9), Bytes([$90, 0])))
          else
            Reply(CcidDataBlock, 0, Sequence, CcidCardActive, 0, 1, Filled(200, 3));
        end
        else
        begin
          if Extension then
          begin
            Extension := False;
            Reply(CcidDataBlock, 0, Sequence, CcidCardActive or $80, 1, 0, nil);
          end;
          Answer := Card.Answer(Payload);
          Reply(CcidDataBlock, 0, Sequence, CcidCardActive, 0, 0, Answer);
          { The card's last block of an answer: ready for the next command. }
          if (Length(Answer) > 1) and ((Answer[1] and $A0) = 0) then
            CardDone(Card);
        end;
      end;
  else
    Reply(CcidSlotStatus, 0, Sequence, CardState or $40, 0, 0, nil);
  end;
end;

type
  TCcidRun = record
    Model: TReaderModel;
    Driver: TCcidDriver;
    Completer: TListCompleter;
    Channel: Int64;
  end;

procedure Pump(var Run: TCcidRun);
var
  Rounds: LongInt;
begin
  Rounds := 0;
  Settle(Run.Driver);
  while (Length(Run.Model.Pending) > 0) and (Run.Model.WaitingReads($82) > 0) and (Rounds < 10000) do
  begin
    Run.Model.SendReport($82, Copy(Run.Model.Pending, 0, 64));
    Delete(Run.Model.Pending, 0, 64);
    Settle(Run.Driver);
    Inc(Rounds);
  end;
end;

function StartCcid(Features: LongWord; out Run: TCcidRun): Boolean;
var
  Description: TAbiGrantUsbDescription;
  Classes: TClassDeviceList;
begin
  Description := UsbInterface($08E6, $3437, 0, $0B, 0, 0, [Endpoint($01, 2, 64), Endpoint($82, 2, 64),
    Endpoint($83, 3, 8)]);
  Run.Model := TReaderModel.Create(Description);
  Run.Model.Configuration := ReaderConfiguration(Features);
  Run.Model.Card := TT1Card.Create;
  Run.Model.Card.Ifsd := 32;
  Run.Driver := TCcidDriver.Create;
  Run.Driver.Clock := @TestClock;
  Run.Completer := TListCompleter.Create;
  Run.Channel := NewStubChannel;
  Run.Driver.Completer := Run.Completer;
  Run.Driver.ServiceChannel := Run.Channel;
  Result := (Run.Driver.AddDevice(Run.Model, 'usb:2-1', 1, nil) = ErrorNone) and
    (Run.Driver.StartDevice(Classes) = ErrorNone) and (Classes.Count = 1);
  Pump(Run);
end;

procedure StopCcid(var Run: TCcidRun);
begin
  Run.Driver.Free;
  Run.Completer.Free;
  Run.Model.Card.Free;
  Run.Model.Free;
end;

function TakeMessage(Channel: Int64; out Message: TSmartcardMessage): Boolean;
var
  Data: TBytes;
begin
  Message := Default(TSmartcardMessage);
  Result := TakeStubMessage(Channel, Data) and (Length(Data) >= SizeOf(Message) - SmartcardDataBytes);
  if Result then
    Move(Data[0], Message, Length(Data));
end;

function AnswerOf(Channel: Int64; Code: LongWord; out Message: TSmartcardMessage): Boolean;
begin
  while TakeMessage(Channel, Message) do
    if Message.Code = Code then
      Exit(True);
  Result := False;
end;

procedure Ask(var Run: TCcidRun; Code: LongWord; const Data: TBytes);
var
  Message: TSmartcardMessage;
  Raw: TBytes;
begin
  Message := NewSmartcardMessage(Code, 0, '');
  SetSmartcardData(Message, Data);
  Raw := nil;
  SetLength(Raw, SizeOf(Message));
  Move(Message, Raw[0], SizeOf(Message));
  PutStubMessage(Run.Channel, Raw);
  Run.Driver.ServeService;
  Pump(Run);
end;

procedure TestTpduReader;
var
  Run: TCcidRun;
  Message: TSmartcardMessage;
  Lines: TStringArray;
begin
  Check(StartCcid($000104FE, Run), 'ccid: starts as a class service driver');
  Check(TakeMessage(Run.Channel, Message) and (Message.Code = SmartcardDriverRegister) and (Message.Value = 1),
    'ccid: registers one slot');
  Lines := SmartcardText(Message).Split([#10]);
  Check((Length(Lines) = 3) and (Lines[0] = '08e6:3437') and (Lines[2] = 'tpdu'), 'ccid: the reader and its level');
  Check((Run.Model.Messages = '65 ') and (Run.Driver.SlotState(0) = SmartcardStateAbsent),
    'ccid: asks the slot''s state (no card)');
  Ask(Run, SmartcardDriverPowerOn, nil);
  Check(AnswerOf(Run.Channel, SmartcardDriverPowerOn, Message) and (Message.Status = SmartcardNoCard),
    'ccid: powering an empty slot: no card');
  { A card put in. }
  Run.Model.CardIn := True;
  Run.Model.SendReport($83, Bytes([CcidNotifySlotChange, 3]));
  Settle(Run.Driver);
  Check(AnswerOf(Run.Channel, SmartcardDriverSlotChange, Message) and (Message.State = SmartcardStatePresent),
    'ccid: NotifySlotChange tells of the card');
  Run.Model.Messages := '';
  Ask(Run, SmartcardDriverPowerOn, nil);
  Check(AnswerOf(Run.Channel, SmartcardDriverPowerOn, Message) and (Message.Status = ErrorNone) and
    (Message.Value = 1) and (HexOf(SmartcardData(Message)) = T1Atr) and
    (Run.Model.Messages = '62 '), 'ccid: powered on: the ATR, T=1, no SetParameters (the reader sets them)');
  Run.Model.Messages := '';
  Ask(Run, SmartcardDriverTransmit, HexBytes('00A4040007A0000005272101'));
  Check(AnswerOf(Run.Channel, SmartcardDriverTransmit, Message) and (Message.Status = ErrorNone) and
    (HexOf(SmartcardData(Message)) = '0C9000'), 'ccid: an APDU over T=1');
  Check(Run.Model.Messages = '6F ', 'ccid: a block an XfrBlock (the reader tells the IFSD)');
  Run.Model.Extension := True;
  Ask(Run, SmartcardDriverTransmit, HexBytes('00CA000000'));
  Check(AnswerOf(Run.Channel, SmartcardDriverTransmit, Message) and (Message.DataLength = 302),
    'ccid: a time extension waited for, a chained answer');
  Ask(Run, SmartcardDriverTransmit, HexBytes('80100000'));
  Check(AnswerOf(Run.Channel, SmartcardDriverTransmit, Message) and (Message.Status = ErrorNone) and
    (Run.Model.LastBwi = 3), 'ccid: a WTX: the next XfrBlock''s BWI');
  { Taken out. }
  Run.Model.CardIn := False;
  Run.Model.SendReport($83, Bytes([CcidNotifySlotChange, 2]));
  Settle(Run.Driver);
  Check(AnswerOf(Run.Channel, SmartcardDriverSlotChange, Message) and (Message.State = SmartcardStateAbsent),
    'ccid: the card taken out');
  Ask(Run, SmartcardDriverTransmit, HexBytes('00B0000010'));
  Check(AnswerOf(Run.Channel, SmartcardDriverTransmit, Message) and (Message.Status = SmartcardNoCard),
    'ccid: an APDU without a card: no card');
  Run.Model.Silent := True;
  Ask(Run, SmartcardDriverPowerOn, nil);
  Inc(TestNow, 10001);
  Run.Driver.TimerDue(TestNow);
  Check(AnswerOf(Run.Channel, SmartcardDriverPowerOn, Message) and (Message.Status = ErrorTimedOut),
    'ccid: a command unanswered in 10 s');
  Run.Model.Unplug;
  Settle(Run.Driver);
  Check(Run.Model.Outstanding = 0, 'ccid: nothing outstanding after the unplug');
  StopCcid(Run);
end;

procedure TestOtherReaders;
var
  Run: TCcidRun;
  Message: TSmartcardMessage;
begin
  { No automatic parameters: SetParameters after the ATR. }
  StartCcid($00010000, Run);
  Run.Model.CardIn := True;
  Run.Model.Messages := '';
  Ask(Run, SmartcardDriverPowerOn, nil);
  Check(AnswerOf(Run.Channel, SmartcardDriverPowerOn, Message) and (Message.Status = ErrorNone) and
    (Run.Model.Messages = '62 6F 61 ') and (HexOf(Run.Model.LastPps) = 'FF1114FA') and
    (HexOf(Run.Model.LastParameters) = '14100045' + '00FE00'),
    'ccid: a reader that does not negotiate: PPS (TA1 18h is past its 115200 bit/s at 4 MHz: Di 8), ' +
    'then SetParameters at that rate');
  { The card answers another rate: off, on again, the default rate. }
  Ask(Run, SmartcardDriverPowerOff, nil);
  AnswerOf(Run.Channel, SmartcardDriverPowerOff, Message);
  Run.Model.PpsAnswer := 1;
  Run.Model.Messages := '';
  Ask(Run, SmartcardDriverPowerOn, nil);
  Check(AnswerOf(Run.Channel, SmartcardDriverPowerOn, Message) and (Message.Status = ErrorNone) and
    (Message.Value = 1) and (Run.Model.Messages = '62 6F 63 62 61 ') and
    (HexOf(Run.Model.LastParameters) = '11100045' + '00FE00'),
    'ccid: a PPS refused: powered on again and left at the default rate');
  { A mute card's PPS. }
  Ask(Run, SmartcardDriverPowerOff, nil);
  AnswerOf(Run.Channel, SmartcardDriverPowerOff, Message);
  Run.Model.PpsAnswer := 2;
  Run.Model.Messages := '';
  Ask(Run, SmartcardDriverPowerOn, nil);
  Check(AnswerOf(Run.Channel, SmartcardDriverPowerOn, Message) and (Message.Status = ErrorNone) and
    (Run.Model.Messages = '62 6F 63 62 61 '), 'ccid: a PPS unanswered by the card: the same');
  { And the next power on tries PPS again. }
  Ask(Run, SmartcardDriverPowerOff, nil);
  AnswerOf(Run.Channel, SmartcardDriverPowerOff, Message);
  Run.Model.PpsAnswer := 0;
  Run.Model.Messages := '';
  Ask(Run, SmartcardDriverPowerOn, nil);
  Check(AnswerOf(Run.Channel, SmartcardDriverPowerOn, Message) and (Run.Model.Messages = '62 6F 61 '),
    'ccid: PPS tried again at the next power on');
  StopCcid(Run);
  { An APDU-level reader chaining its answer. }
  StartCcid($000204BE, Run);
  Run.Model.ApduLevel := True;
  Run.Model.CardIn := True;
  Ask(Run, SmartcardDriverPowerOn, nil);
  AnswerOf(Run.Channel, SmartcardDriverPowerOn, Message);
  Run.Model.Messages := '';
  Ask(Run, SmartcardDriverTransmit, HexBytes('00CA000000'));
  Check(AnswerOf(Run.Channel, SmartcardDriverTransmit, Message) and (Message.DataLength = 252) and
    (Run.Model.Messages = '6F 6F '), 'ccid: an APDU-level reader''s chained answer fetched');
  StopCcid(Run);
  Check(not StartCcid($00000000, Run), 'ccid: a character-level reader is refused');
  StopCcid(Run);
end;

procedure TestCcid;
begin
  TestProtocolUnits;
  TestT0;
  TestT1;
  TestTpduReader;
  TestOtherReaders;
end;

end.
