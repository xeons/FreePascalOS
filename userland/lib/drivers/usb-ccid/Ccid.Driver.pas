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
  The USB CCID smart card reader driver (docs/architecture/
  driver-framework-user-mode-u3.md, "Smart cards"): a class service
  driver; the smart card service shares the readers among programs. At
  the start it reads the CCID class descriptor (Ccid.Protocol), refuses
  a character-level reader, registers with the service and asks each
  slot's state; the interrupt endpoint's NotifySlotChange tells of cards
  put in and taken out.

  One command to the reader at a time (the service's requests wait in
  order):
    power on   IccPowerOn (the voltage the reader picks), the ATR
               parsed, the protocol chosen (the specific mode's, T=1 if
               both take it, else T=0); unless the reader sets the
               parameters from the ATR, a PPS exchange (below) and
               SetParameters;
    transmit   an APDU-level reader takes the APDU in an XfrBlock
               (longer than a message: chained, and an answer chained
               is fetched piece by piece); a TPDU-level one is driven
               in T=0 or T=1 (Ccid.Tpdu), each block an XfrBlock (a
               card's WTX the next one's BWI);
    power off  IccPowerOff.
  A "time extension" answer keeps the command waiting; a command
  unanswered (10 s, 60 s for a transmit) fails.

  PPS, as pcsc-lite's ccid driver does it (read for behaviour): a
  TPDU-level reader that does not negotiate itself (neither automatic
  PPS feature) sends the card a PPS request in an XfrBlock when the
  card offers a rate of its own in TA1 that the reader's default clock
  and highest rate allow (else the nearest lower one), or when the
  protocol chosen is not the card's first; the rate the card echoes
  goes to SetParameters. A card in a specific mode (TA2) gets no PPS:
  its TA1 holds unless TA2 says the rate is implicit. A refused or
  failed PPS powers the card off and on again (ISO/IEC 7816-3, 9.3)
  and it stays at the default rate with its first protocol. APDU-level
  readers that do not negotiate leave the card at the default rate.
}
unit Ccid.Driver;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  Driver.Objects,
  Driver.UsbBus,
  Driver.UsbClass,
  Ccid.Protocol,
  Ccid.Tpdu,
  Smartcard.Messages;

type
  TCcidStep = (CcidStepIdle, CcidStepSlotStatus, CcidStepPowerOn, CcidStepPps, CcidStepPpsPowerOff,
    CcidStepSetParameters, CcidStepPowerOff, CcidStepTransmit);

  TCcidSlot = record
    State: LongInt;
    Atr: TAtr;
    AtrBytes: TBytes;
    Protocol: LongInt;
    T1: TT1State;
    { The PPS request sent, and set after one failed: the next power
      on is at the default rate. }
    Pps: TBytes;
    PpsFailed: Boolean;
  end;

  TCcidDriver = class(TUsbClassDriver)
  private
    FDescriptor: TCcidDescriptor;
    FBulkIn, FBulkOut, FInterruptIn: Byte;
    FAssembler: TCcidAssembler;
    FReadPosted, FNotifyPosted: Boolean;
    FSequence: Byte;
    FSlots: array of TCcidSlot;
    FQueue: array of TSmartcardMessage;
    FRequest: TSmartcardMessage;
    FStep: TCcidStep;
    FStatusSlot: LongInt;
    FDeadline: QWord;
    FExchange: TTpduExchange;
    FApdu: TBytes;
    FApduSent: LongInt;
    FCollected: TBytes;
    FRegistered: Boolean;
    FCommandsSent: LongInt;
    function Level: LongWord;
    procedure PostReads;
    procedure SendCommand(MessageType, Slot, First, Second, Third: Byte; const Data: TBytes; Seconds: LongInt);
    procedure Register;
    procedure AskSlotStatus(Slot: LongInt);
    procedure TellSlot(Slot: LongInt);
    procedure NextRequest;
    procedure StartRequest_(const Request: TSmartcardMessage);
    procedure Answer(Status: LongInt; Value: LongInt; const Data: TBytes; const Text: string);
    procedure Take(const Reply: TCcidAnswer);
    procedure PoweredOn(const Reply: TCcidAnswer);
    procedure PpsAnswered(const Reply: TCcidAnswer);
    procedure SendParameters(Slot: LongInt; FiDi: Byte);
    procedure Transmitted(const Reply: TCcidAnswer);
    procedure SendApduPiece;
    procedure SendBlock(const Block: TBytes);
    procedure Notified(const Data: TBytes; Count: LongWord);
  protected
    function ClassKind: LongWord; override;
    function StartUsb: LongInt; override;
    procedure UsbCompleted(const Completion: TUsbCompletion); override;
  public
    constructor Create;
    destructor Destroy; override;
    function Name: string; override;
    function Version: string; override;
    procedure ServeService; override;
    function NextTimer: QWord; override;
    procedure TimerDue(Time: QWord); override;
    function SlotState(Slot: LongInt): LongInt;
    function SlotProtocol(Slot: LongInt): LongInt;
    property Descriptor: TCcidDescriptor read FDescriptor;
    property Registered: Boolean read FRegistered;
    property CommandsSent: LongInt read FCommandsSent;
  end;

implementation

uses
  Sys.Objects;

const
  TagOut = 1;
  TagIn = 2;
  TagNotify = 3;
  ReadBytes = 4096;
  NotifyBytes = 16;
  CommandSeconds = 10;
  TransmitSeconds = 60;
  QueueLimit = 32;

constructor TCcidDriver.Create;
begin
  inherited Create;
  FAssembler := TCcidAssembler.Create;
end;

destructor TCcidDriver.Destroy;
begin
  FExchange.Free;
  FAssembler.Free;
  inherited Destroy;
end;

function TCcidDriver.Name: string;
begin
  Result := 'usb-ccid';
end;

function TCcidDriver.Version: string;
begin
  Result := '1.0.0';
end;

function TCcidDriver.ClassKind: LongWord;
begin
  Result := DriverClassService;
end;

function TCcidDriver.Level: LongWord;
begin
  Result := FDescriptor.Features and CcidLevelMask;
end;

function TCcidDriver.SlotState(Slot: LongInt): LongInt;
begin
  if (Slot >= 0) and (Slot <= High(FSlots)) then
    Result := FSlots[Slot].State
  else
    Result := -1;
end;

function TCcidDriver.SlotProtocol(Slot: LongInt): LongInt;
begin
  if (Slot >= 0) and (Slot <= High(FSlots)) then
    Result := FSlots[Slot].Protocol
  else
    Result := -1;
end;

function TCcidDriver.StartUsb: LongInt;
var
  Configuration: TBytes;
  Found: TAbiGrantUsbEndpoint;
  Index: LongInt;
begin
  Result := FUsb.ReadConfiguration(Configuration);
  if Result <> ErrorNone then
  begin
    Say('the configuration descriptor cannot be read');
    Exit;
  end;
  FDescriptor := ParseCcidDescriptor(Configuration, FUsbDescription.InterfaceNumber);
  if not FDescriptor.Found then
  begin
    Say('no CCID class descriptor');
    Exit(ErrorNoDevice);
  end;
  if Level = CcidLevelCharacter then
  begin
    Say('a character-level reader: not supported');
    Exit(ErrorUnsupported);
  end;
  if not FindUsbEndpoint(FUsbDescription, 2, False, Found) then
    Exit(ErrorNoDevice);
  FBulkOut := Found.Address;
  if not FindUsbEndpoint(FUsbDescription, 2, True, Found) then
    Exit(ErrorNoDevice);
  FBulkIn := Found.Address;
  FInterruptIn := 0;
  if FindUsbEndpoint(FUsbDescription, 3, True, Found) then
    FInterruptIn := Found.Address;
  SetLength(FSlots, FDescriptor.MaximumSlot + 1);
  for Index := 0 to High(FSlots) do
  begin
    FSlots[Index].State := SmartcardStateAbsent;
    FSlots[Index].Protocol := -1;
  end;
  PostReads;
  Register;
  FStatusSlot := 0;
  AskSlotStatus(0);
  Result := ErrorNone;
end;

procedure TCcidDriver.PostReads;
var
  Transfer: TUsbTransfer;
begin
  if FGone then
    Exit;
  if not FReadPosted then
  begin
    Transfer := Default(TUsbTransfer);
    Transfer.Tag := TagIn;
    Transfer.Operation := DriverUsbBulkIn;
    Transfer.Endpoint := FBulkIn;
    Transfer.Length := ReadBytes;
    FReadPosted := Submit(Transfer);
  end;
  if (FInterruptIn <> 0) and not FNotifyPosted then
    FNotifyPosted := Submit(UsbInterruptInTransfer(TagNotify, FInterruptIn, NotifyBytes));
end;

procedure TCcidDriver.SendCommand(MessageType, Slot, First, Second, Third: Byte; const Data: TBytes;
  Seconds: LongInt);
var
  Transfer: TUsbTransfer;
begin
  Transfer := Default(TUsbTransfer);
  Transfer.Tag := TagOut;
  Transfer.Operation := DriverUsbBulkOut;
  Transfer.Endpoint := FBulkOut;
  Transfer.Data := BuildCcidMessage(MessageType, Slot, FSequence, First, Second, Third, Data);
  Transfer.Length := Length(Transfer.Data);
  Inc(FSequence);
  FDeadline := Now + QWord(Seconds) * 1000;
  Inc(FCommandsSent);
  if not Submit(Transfer) then
  begin
    FDeadline := 0;
    Answer(ErrorNoDevice, 0, nil, 'the reader is gone');
  end;
end;

procedure TCcidDriver.Register;
var
  Message: TSmartcardMessage;
  LevelName: string;
begin
  case Level of
    CcidLevelTpdu: LevelName := 'tpdu';
    CcidLevelShortApdu: LevelName := 'short-apdu';
  else
    LevelName := 'extended-apdu';
  end;
  Say(Format('CCID %x.%.2x reader, %d slot(s), %s level, features %.8x, messages up to %d bytes',
    [FDescriptor.Release shr 8, FDescriptor.Release and $FF, Length(FSlots), LevelName, FDescriptor.Features,
    FDescriptor.MaximumMessage]));
  if ServiceChannel < 0 then
  begin
    Say('no smart card service to register with');
    Exit;
  end;
  Message := NewSmartcardMessage(SmartcardDriverRegister, Length(FSlots), LowerCase(IntToHex(FUsbDescription.Vendor, 4)
    + ':' + IntToHex(FUsbDescription.Product, 4)) + #10 + string(PChar(@FUsbDescription.Location[0])) + #10 +
    LevelName);
  FRegistered := SendSmartcardMessage(ServiceChannel, Message) = ErrorNone;
end;

procedure TCcidDriver.AskSlotStatus(Slot: LongInt);
begin
  FStep := CcidStepSlotStatus;
  FStatusSlot := Slot;
  SendCommand(CcidGetSlotStatus, Slot, 0, 0, 0, nil, CommandSeconds);
end;

procedure TCcidDriver.TellSlot(Slot: LongInt);
var
  Message: TSmartcardMessage;
begin
  if ServiceChannel < 0 then
    Exit;
  Message := NewSmartcardMessage(SmartcardDriverSlotChange, Slot, '');
  Message.State := FSlots[Slot].State;
  SendSmartcardMessage(ServiceChannel, Message);
end;

procedure TCcidDriver.Answer(Status: LongInt; Value: LongInt; const Data: TBytes; const Text: string);
var
  Message: TSmartcardMessage;
begin
  if FStep in [CcidStepIdle, CcidStepSlotStatus] then
  begin
    FStep := CcidStepIdle;
    NextRequest;
    Exit;
  end;
  FStep := CcidStepIdle;
  FDeadline := 0;
  Message := NewSmartcardMessage(FRequest.Code, Value, Text);
  Message.Status := Status;
  Message.Value2 := FRequest.Value;
  if not SetSmartcardData(Message, Data) then
  begin
    Message.Status := ErrorNoSpace;
    Message.DataLength := 0;
  end;
  if ServiceChannel >= 0 then
    SendSmartcardMessage(ServiceChannel, Message);
  { Data may be the exchange's response: freed only now. }
  FreeAndNil(FExchange);
  NextRequest;
end;

procedure TCcidDriver.NextRequest;
var
  Request: TSmartcardMessage;
begin
  if (FStep <> CcidStepIdle) or (Length(FQueue) = 0) or FGone then
    Exit;
  Request := FQueue[0];
  Delete(FQueue, 0, 1);
  StartRequest_(Request);
end;

procedure TCcidDriver.StartRequest_(const Request: TSmartcardMessage);
var
  Slot: LongInt;
  Block: TBytes;
begin
  FRequest := Request;
  Slot := Request.Value;
  FStep := CcidStepTransmit;
  if (Slot < 0) or (Slot > High(FSlots)) then
  begin
    Answer(ErrorInvalidArgument, 0, nil, 'no such slot');
    Exit;
  end;
  case Request.Code of
    SmartcardDriverPowerOn:
      begin
        FStep := CcidStepPowerOn;
        SendCommand(CcidPowerOn, Slot, 0, 0, 0, nil, CommandSeconds);
      end;
    SmartcardDriverPowerOff:
      begin
        FStep := CcidStepPowerOff;
        SendCommand(CcidPowerOff, Slot, 0, 0, 0, nil, CommandSeconds);
      end;
    SmartcardDriverTransmit:
      begin
        if FSlots[Slot].State <> SmartcardStatePowered then
        begin
          Answer(SmartcardNoCard, 0, nil, 'the card is not powered');
          Exit;
        end;
        FApdu := SmartcardData(Request);
        FApduSent := 0;
        FCollected := nil;
        if Level = CcidLevelTpdu then
        begin
          if FSlots[Slot].Protocol = 1 then
            FExchange := TT1Exchange.Create(FSlots[Slot].T1)
          else
            FExchange := TT0Exchange.Create;
          case FExchange.Start(FApdu, Block) of
            StepSend: SendBlock(Block);
          else
            Answer(ErrorInvalidArgument, 0, nil, FExchange.Problem);
          end;
        end
        else
          SendApduPiece;
      end;
  else
    Answer(ErrorUnsupported, 0, nil, 'unknown request');
  end;
end;

procedure TCcidDriver.SendBlock(const Block: TBytes);
var
  Multiplier: Byte;
begin
  Multiplier := 0;
  if FExchange <> nil then
    Multiplier := FExchange.WaitMultiplier;
  SendCommand(CcidXfrBlock, FRequest.Value, Multiplier, 0, 0, Block, TransmitSeconds);
end;

{ An APDU-level reader: the APDU whole, or chained in pieces a message
  holds (wLevelParameter 1 begins, 3 goes on, 2 ends). }
procedure TCcidDriver.SendApduPiece;
var
  Room, Piece: LongInt;
  Chain: Word;
begin
  Room := LongInt(FDescriptor.MaximumMessage) - CcidHeaderBytes;
  if (Room <= 0) or (Room > SmartcardDataBytes) then
    Room := SmartcardDataBytes;
  Piece := Length(FApdu) - FApduSent;
  if Piece > Room then
    Piece := Room;
  if (FApduSent = 0) and (Piece = Length(FApdu)) then
    Chain := 0
  else if FApduSent = 0 then
    Chain := 1
  else if FApduSent + Piece >= Length(FApdu) then
    Chain := 2
  else
    Chain := 3;
  SendCommand(CcidXfrBlock, FRequest.Value, 0, Byte(Chain), Byte(Chain shr 8), Copy(FApdu, FApduSent, Piece),
    TransmitSeconds);
  Inc(FApduSent, Piece);
end;

function TCcidDriver.NextTimer: QWord;
begin
  Result := FDeadline;
end;

procedure TCcidDriver.TimerDue(Time: QWord);
begin
  if (FDeadline <> 0) and (Time >= FDeadline) then
  begin
    FDeadline := 0;
    Say('the reader did not answer');
    { What it may still send is not looked at: a new sequence number. }
    FAssembler.Clear;
    Answer(ErrorTimedOut, 0, nil, 'the reader did not answer');
  end;
end;

procedure TCcidDriver.Notified(const Data: TBytes; Count: LongWord);
var
  Slot: LongInt;
  Bits: Byte;
  Present: Boolean;
begin
  if (Count < 2) or (Data[0] <> CcidNotifySlotChange) then
    Exit;
  for Slot := 0 to High(FSlots) do
  begin
    if LongWord(1 + Slot div 4) >= Count then
      Break;
    Bits := (Data[1 + Slot div 4] shr ((Slot mod 4) * 2)) and 3;
    Present := (Bits and 1) <> 0;
    if Present and (FSlots[Slot].State = SmartcardStateAbsent) then
      FSlots[Slot].State := SmartcardStatePresent
    else if not Present and (FSlots[Slot].State <> SmartcardStateAbsent) then
    begin
      FSlots[Slot].State := SmartcardStateAbsent;
      FSlots[Slot].Protocol := -1;
      FSlots[Slot].AtrBytes := nil;
      FSlots[Slot].PpsFailed := False;
    end
    else if (Bits and 2) = 0 then
      Continue;
    Say(Format('slot %d: %s', [Slot, SmartcardStateName(FSlots[Slot].State)]));
    TellSlot(Slot);
  end;
end;

procedure TCcidDriver.UsbCompleted(const Completion: TUsbCompletion);
var
  Reply: TCcidAnswer;
begin
  case Completion.Tag of
    TagOut:
      if Completion.Status <> ErrorNone then
      begin
        if Completion.Status = ErrorNoDevice then
          FGone := True;
        FDeadline := 0;
        Answer(Completion.Status, 0, nil, 'the command was not taken');
      end;
    TagIn:
      begin
        FReadPosted := False;
        if Completion.Status = ErrorNoDevice then
        begin
          FGone := True;
          Exit;
        end;
        if (Completion.Status = ErrorNone) and (Completion.Moved > 0) then
        begin
          FAssembler.Add(Copy(Completion.Data, 0, Completion.Moved));
          while FAssembler.Take(Reply) do
            Take(Reply);
        end;
        PostReads;
      end;
    TagNotify:
      begin
        FNotifyPosted := False;
        if Completion.Status = ErrorNoDevice then
        begin
          FGone := True;
          Exit;
        end;
        if Completion.Status = ErrorNone then
          Notified(Completion.Data, Completion.Moved);
        PostReads;
      end;
  end;
end;

procedure TCcidDriver.Take(const Reply: TCcidAnswer);
var
  Slot: LongInt;
begin
  if (FStep = CcidStepIdle) or (Reply.Sequence <> Byte(FSequence - 1)) then
    Exit;
  if CcidCommandState(Reply.Status) = CcidTimeExtension then
  begin
    { More time: the same command still runs. }
    FDeadline := Now + TransmitSeconds * 1000;
    Exit;
  end;
  FDeadline := 0;
  Slot := Reply.Slot;
  if (Slot > High(FSlots)) then
    Exit;
  if CcidCardState(Reply.Status) = CcidCardAbsent then
  begin
    if FSlots[Slot].State <> SmartcardStateAbsent then
    begin
      FSlots[Slot].State := SmartcardStateAbsent;
      FSlots[Slot].Protocol := -1;
      FSlots[Slot].PpsFailed := False;
      TellSlot(Slot);
    end;
  end
  else if FSlots[Slot].State = SmartcardStateAbsent then
  begin
    FSlots[Slot].State := SmartcardStatePresent;
    TellSlot(Slot);
  end;
  case FStep of
    CcidStepSlotStatus:
      begin
        if FStatusSlot < High(FSlots) then
          AskSlotStatus(FStatusSlot + 1)
        else
        begin
          FStep := CcidStepIdle;
          NextRequest;
        end;
      end;
    CcidStepPowerOn, CcidStepSetParameters:
      PoweredOn(Reply);
    CcidStepPps:
      PpsAnswered(Reply);
    CcidStepPpsPowerOff:
      begin
        FStep := CcidStepPowerOn;
        SendCommand(CcidPowerOn, Slot, 0, 0, 0, nil, CommandSeconds);
      end;
    CcidStepPowerOff:
      begin
        if FSlots[Slot].State = SmartcardStatePowered then
          FSlots[Slot].State := SmartcardStatePresent;
        FSlots[Slot].Protocol := -1;
        Answer(ErrorNone, 0, nil, '');
      end;
    CcidStepTransmit:
      Transmitted(Reply);
  end;
end;

procedure TCcidDriver.PoweredOn(const Reply: TCcidAnswer);
var
  Slot, Protocol: LongInt;
  Atr: TAtr;
  FiDi: Byte;
  RetriedAfterPps: Boolean;
begin
  Slot := Reply.Slot;
  if CcidCommandState(Reply.Status) = CcidCommandFailed then
  begin
    if CcidCardState(Reply.Status) = CcidCardAbsent then
      Answer(SmartcardNoCard, 0, nil, 'no card in the reader')
    else if FStep = CcidStepSetParameters then
      Answer(ErrorIo, 0, nil, 'the reader refused the parameters: ' + CcidErrorText(Reply.Error))
    else
      Answer(ErrorIo, 0, nil, 'the card did not power on: ' + CcidErrorText(Reply.Error));
    Exit;
  end;
  if FStep = CcidStepSetParameters then
  begin
    FSlots[Slot].State := SmartcardStatePowered;
    Answer(ErrorNone, FSlots[Slot].Protocol, FSlots[Slot].AtrBytes, '');
    Exit;
  end;
  Atr := ParseAtr(Reply.Data);
  if not Atr.Valid then
  begin
    Answer(ErrorCorrupted, 0, Reply.Data, 'the card''s ATR does not parse');
    Exit;
  end;
  RetriedAfterPps := FSlots[Slot].PpsFailed;
  FSlots[Slot].PpsFailed := False;
  Protocol := ChooseProtocol(Atr, FDescriptor.Protocols);
  { After a failed PPS only the card's first protocol is left. }
  if RetriedAfterPps and not Atr.SpecificMode then
    if (FDescriptor.Protocols and (LongWord(1) shl Atr.FirstProtocol)) <> 0 then
      Protocol := Atr.FirstProtocol
    else
      Protocol := -1;
  if Protocol < 0 then
  begin
    Answer(ErrorUnsupported, 0, Reply.Data, 'the card and the reader have no protocol in common');
    Exit;
  end;
  FSlots[Slot].Atr := Atr;
  FSlots[Slot].AtrBytes := Reply.Data;
  FSlots[Slot].Protocol := Protocol;
  ResetT1State(FSlots[Slot].T1, Atr.Ifsc, Atr.UsesCrc, ((FDescriptor.Features and CcidAutoIfsd) <> 0) or
    (Level <> CcidLevelTpdu));
  if (FDescriptor.Features and CcidAutoParameters) <> 0 then
  begin
    FSlots[Slot].State := SmartcardStatePowered;
    Answer(ErrorNone, Protocol, Reply.Data, '');
    Exit;
  end;
  { The reader negotiates PPS itself: the ATR's rate. }
  if (FDescriptor.Features and (CcidAutoPpsByReader or CcidAutoPpsCurrent)) <> 0 then
  begin
    SendParameters(Slot, Atr.FiDi);
    Exit;
  end;
  if Atr.SpecificMode then
  begin
    if Atr.ImplicitParameters then
      SendParameters(Slot, $11)
    else
      SendParameters(Slot, Atr.FiDi);
    Exit;
  end;
  FiDi := ChooseFiDi(Atr, FDescriptor);
  if RetriedAfterPps or (Level <> CcidLevelTpdu) or ((FiDi = $11) and (Protocol = Atr.FirstProtocol)) then
  begin
    SendParameters(Slot, $11);
    Exit;
  end;
  FSlots[Slot].Pps := BuildPpsRequest(Protocol, FiDi);
  FStep := CcidStepPps;
  { wLevelParameter: the answer's length, as ccid gives it. }
  SendCommand(CcidXfrBlock, Slot, 0, Byte(Length(FSlots[Slot].Pps)), 0, FSlots[Slot].Pps, CommandSeconds);
end;

procedure TCcidDriver.SendParameters(Slot: LongInt; FiDi: Byte);
var
  Atr: TAtr;
begin
  Atr := FSlots[Slot].Atr;
  Atr.FiDi := FiDi;
  FStep := CcidStepSetParameters;
  SendCommand(CcidSetParameters, Slot, Byte(FSlots[Slot].Protocol), 0, 0, AtrParameters(Atr, FSlots[Slot].Protocol),
    CommandSeconds);
end;

procedure TCcidDriver.PpsAnswered(const Reply: TCcidAnswer);
var
  Slot: LongInt;
  FiDi: Byte;
begin
  Slot := Reply.Slot;
  if (CcidCommandState(Reply.Status) = CcidCommandFailed) and (CcidCardState(Reply.Status) = CcidCardAbsent) then
  begin
    Answer(SmartcardNoCard, 0, nil, 'no card in the reader');
    Exit;
  end;
  if (CcidCommandState(Reply.Status) <> CcidCommandFailed) and PpsAccepted(FSlots[Slot].Pps, Reply.Data, FiDi) then
  begin
    SendParameters(Slot, FiDi);
    Exit;
  end;
  Say(Format('the card refused PPS %s (%s): powered on again at the default rate',
    [HexOf(FSlots[Slot].Pps), HexOf(Reply.Data)]));
  FSlots[Slot].PpsFailed := True;
  FStep := CcidStepPpsPowerOff;
  SendCommand(CcidPowerOff, Slot, 0, 0, 0, nil, CommandSeconds);
end;

procedure TCcidDriver.Transmitted(const Reply: TCcidAnswer);
var
  Next: TBytes;
begin
  if CcidCommandState(Reply.Status) = CcidCommandFailed then
  begin
    if CcidCardState(Reply.Status) = CcidCardAbsent then
      Answer(SmartcardNoCard, 0, nil, 'the card was taken out')
    else
      Answer(ErrorIo, 0, nil, 'the exchange failed: ' + CcidErrorText(Reply.Error));
    Exit;
  end;
  if FExchange <> nil then
  begin
    case FExchange.Feed(Reply.Data, Next) of
      StepSend: SendBlock(Next);
      StepDone: Answer(ErrorNone, 0, FExchange.Response, '');
    else
      Answer(ErrorIo, 0, nil, FExchange.Problem);
    end;
    Exit;
  end;
  { APDU level: more of the command to go, or of the answer to fetch. }
  if FApduSent < Length(FApdu) then
  begin
    SendApduPiece;
    Exit;
  end;
  FCollected := Concat(FCollected, Reply.Data);
  if Reply.Third in [1, 3] then
  begin
    SendCommand(CcidXfrBlock, FRequest.Value, 0, $10, 0, nil, TransmitSeconds);
    Exit;
  end;
  Answer(ErrorNone, 0, FCollected, '');
end;

procedure TCcidDriver.ServeService;
var
  Request, Refusal: TSmartcardMessage;
  Status: LongInt;
begin
  if ServiceChannel < 0 then
    Exit;
  repeat
    Status := ReceiveSmartcardMessage(ServiceChannel, 0, Request);
    if (Status = ErrorTimedOut) or (Status = ErrorWouldBlock) then
      Break;
    if Status <> ErrorNone then
    begin
      Say('the smart card service closed its channel');
      CloseHandle(ServiceChannel);
      ServiceChannel := -1;
      Exit;
    end;
    if FGone or (Length(FQueue) >= QueueLimit) then
    begin
      Refusal := NewSmartcardMessage(Request.Code, 0, '');
      Refusal.Value2 := Request.Value;
      if FGone then
        Refusal.Status := ErrorNoDevice
      else
        Refusal.Status := ErrorBusy;
      SendSmartcardMessage(ServiceChannel, Refusal);
      Continue;
    end;
    Insert(Request, FQueue, Length(FQueue));
  until False;
  NextRequest;
end;

end.
