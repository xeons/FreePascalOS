{
    FreePascalOS
    Copyright (C) 2026 Brandon Scott

    The terminal under rtl-console's units on FreePascalOS (crt,
    keyboard, video): the console or a terminal window, which carries out
    the ANSI/VT100 escape sequences and sends them for the keys. Raw mode
    through termio, waiting for input on the handle (Sys.Objects), the
    window's size, writing, and the keys decoded from what the terminal
    sends into the PC's character and scan code pairs the units deal in.
    Part of the FreePascalOS patches to Free Pascal.

    See the file COPYING.FPC, included in the Free Pascal distribution,
    for details about the copyright.

    This program is distributed in the hope that it will be useful,
    but WITHOUT ANY WARRANTY; without even the implied warranty of
    MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.
 **********************************************************************}

unit TerminalIO;

{$mode objfpc}

interface

const
  TerminalInput = 0;
  TerminalOutput = 1;

  { Scan codes of the PC keyboard, as DOS programs see them. }
  ScanEscape = $01;
  ScanBackspace = $0E;
  ScanTab = $0F;
  ScanEnter = $1C;
  ScanF1 = $3B;
  ScanHome = $47;
  ScanUp = $48;
  ScanPageUp = $49;
  ScanLeft = $4B;
  ScanRight = $4D;
  ScanEnd = $4F;
  ScanDown = $50;
  ScanPageDown = $51;
  ScanInsert = $52;
  ScanDelete = $53;
  ScanF11 = $85;
  ScanF12 = $86;

  { Shift states (the keyboard unit's kbShift, kbCtrl, kbAlt). }
  ShiftStateShift = 1;
  ShiftStateControl = 4;
  ShiftStateAlt = 8;

type
  { A key: Character with ScanCode for keys that type one (ScanCode may
    be 0), Character #0 for the others (cursor keys, function keys, Alt
    with a letter); Unicode for a character beyond ASCII (Character #0,
    ScanCode 0). }
  TTerminalKey = record
    Character: Char;
    ScanCode: Byte;
    ShiftState: Byte;
    Unicode: Word;
  end;

{ Raw mode on the input: keys as they are typed, without echo or line
  editing; LeaveRawMode puts the settings back. }
procedure EnterRawMode;
procedure LeaveRawMode;
function InRawMode: Boolean;
{ True once input waits, within Milliseconds (negative: no limit). }
function InputWaiting(Milliseconds: LongInt): Boolean;
{ Waits for the next key and decodes it. }
procedure ReadTerminalKey(out Key: TTerminalKey);
procedure WriteTerminal(const Text: RawByteString);
{ The window's size; 80 by 25 when it cannot be asked. }
procedure GetTerminalSize(out Columns, Rows: LongInt);
function OutputIsTerminal: Boolean;
{ Where the terminal's cursor is (1-based), asked with "ESC [ 6 n" in
  raw mode; False when the terminal did not answer. }
function QueryCursorPosition(out Column, Row: LongInt): Boolean;

implementation

uses
  termio, Abi.SystemCalls, Sys.Kernel, Sys.Objects;

const
  { How long the rest of an escape sequence may take to come: a lone
    Escape is followed by nothing. }
  SequenceMilliseconds = 50;

var
  SavedSettings: Termios;
  RawModeOn: Boolean = False;

procedure EnterRawMode;
var
  Settings: Termios;
begin
  if RawModeOn or (IsATTY(TerminalInput) = 0) then
    Exit;
  if TCGetAttr(TerminalInput, SavedSettings) <> 0 then
    Exit;
  Settings := SavedSettings;
  CFMakeRaw(Settings);
  if TCSetAttr(TerminalInput, TCSANOW, Settings) = 0 then
    RawModeOn := True;
end;

procedure LeaveRawMode;
begin
  if RawModeOn then
    TCSetAttr(TerminalInput, TCSANOW, SavedSettings);
  RawModeOn := False;
end;

function InRawMode: Boolean;
begin
  Result := RawModeOn;
end;

function InputWaiting(Milliseconds: LongInt): Boolean;
var
  Timeout: Int64;
begin
  if Milliseconds < 0 then
    Timeout := InfiniteWait
  else
    Timeout := Milliseconds;
  Result := WaitForHandle(TerminalInput, Timeout) = ErrorNone;
end;

function ReadInputByte(out Value: Byte): Boolean;
begin
  Result := KernelRead(TerminalInput, @Value, 1) = 1;
end;

{ The next byte if one comes within the time a sequence takes. }
function ReadSequenceByte(out Value: Byte): Boolean;
begin
  Result := InputWaiting(SequenceMilliseconds) and ReadInputByte(Value);
end;

{ The scan code of a key that types Character (US layout). }
function ScanCodeOf(Character: Char): Byte;
const
  LetterScans: array['a'..'z'] of Byte = (
    $1E, $30, $2E, $20, $12, $21, $22, $23, $17, $24, $25, $26, $32,
    $31, $18, $19, $10, $13, $1F, $14, $16, $2F, $11, $2D, $15, $2C);
  DigitScans: array['0'..'9'] of Byte = ($0B, $02, $03, $04, $05, $06, $07, $08, $09, $0A);
begin
  case Character of
    'a'..'z': Result := LetterScans[Character];
    'A'..'Z': Result := LetterScans[Chr(Ord(Character) + 32)];
    '0'..'9': Result := DigitScans[Character];
    ' ': Result := $39;
    #8, #127: Result := ScanBackspace;
    #9: Result := ScanTab;
    #13, #10: Result := ScanEnter;
    #27: Result := ScanEscape;
    #1..#7, #11, #12, #14..#26: Result := LetterScans[Chr(Ord(Character) + 96)];
  else
    Result := 0;
  end;
end;

{ The modifiers of an xterm sequence's parameter (2 Shift, 3 Alt, 5
  Control, ...). }
function ModifierState(Parameter: LongInt): Byte;
begin
  Result := 0;
  if Parameter < 2 then
    Exit;
  Dec(Parameter);
  if (Parameter and 1) <> 0 then
    Result := Result or ShiftStateShift;
  if (Parameter and 2) <> 0 then
    Result := Result or ShiftStateAlt;
  if (Parameter and 4) <> 0 then
    Result := Result or ShiftStateControl;
end;

{ The key of "ESC [ ... Final" or "ESC O Final". }
procedure DecodeSequence(Introducer: Char; const Parameters: array of LongInt; ParameterCount: LongInt;
  Final: Char; var Key: TTerminalKey);
var
  Number: LongInt;
begin
  if ParameterCount > 1 then
    Key.ShiftState := ModifierState(Parameters[1]);
  case Final of
    'A': Key.ScanCode := ScanUp;
    'B': Key.ScanCode := ScanDown;
    'C': Key.ScanCode := ScanRight;
    'D': Key.ScanCode := ScanLeft;
    'H': Key.ScanCode := ScanHome;
    'F': Key.ScanCode := ScanEnd;
    'P'..'S': Key.ScanCode := ScanF1 + Ord(Final) - Ord('P');
    'Z':
      begin
        Key.ScanCode := ScanTab;
        Key.ShiftState := ShiftStateShift;
      end;
    '~':
      begin
        if ParameterCount = 0 then
          Exit;
        Number := Parameters[0];
        case Number of
          1, 7: Key.ScanCode := ScanHome;
          2: Key.ScanCode := ScanInsert;
          3: Key.ScanCode := ScanDelete;
          4, 8: Key.ScanCode := ScanEnd;
          5: Key.ScanCode := ScanPageUp;
          6: Key.ScanCode := ScanPageDown;
          11..15: Key.ScanCode := ScanF1 + Number - 11;
          17..21: Key.ScanCode := ScanF1 + 5 + Number - 17;
          23: Key.ScanCode := ScanF11;
          24: Key.ScanCode := ScanF12;
        end;
      end;
  end;
end;

procedure ReadEscapeSequence(var Key: TTerminalKey);
var
  Value: Byte;
  Introducer: Char;
  Parameters: array[0..3] of LongInt;
  ParameterCount: LongInt;
begin
  { A lone Escape. }
  if not ReadSequenceByte(Value) then
  begin
    Key.Character := #27;
    Key.ScanCode := ScanEscape;
    Exit;
  end;
  if (Value <> Ord('[')) and (Value <> Ord('O')) then
  begin
    { Alt with a key: Escape then what the key types. }
    Key.ShiftState := ShiftStateAlt;
    Key.ScanCode := ScanCodeOf(Chr(Value));
    Exit;
  end;
  Introducer := Chr(Value);
  ParameterCount := 0;
  FillChar(Parameters, SizeOf(Parameters), 0);
  repeat
    if not ReadSequenceByte(Value) then
      Exit;
    case Chr(Value) of
      '0'..'9':
        begin
          if ParameterCount = 0 then
            ParameterCount := 1;
          if ParameterCount <= Length(Parameters) then
            Parameters[ParameterCount - 1] := Parameters[ParameterCount - 1] * 10 + Value - Ord('0');
        end;
      ';':
        Inc(ParameterCount);
    else
      Break;
    end;
  until False;
  if ParameterCount > Length(Parameters) then
    ParameterCount := Length(Parameters);
  DecodeSequence(Introducer, Parameters, ParameterCount, Chr(Value), Key);
end;

{ The rest of a UTF-8 character that began with Lead. }
procedure ReadUtf8Character(Lead: Byte; var Key: TTerminalKey);
var
  Count, Index: LongInt;
  Value: Byte;
  CodePoint: LongWord;
begin
  if (Lead and $E0) = $C0 then
  begin
    Count := 1;
    CodePoint := Lead and $1F;
  end
  else if (Lead and $F0) = $E0 then
  begin
    Count := 2;
    CodePoint := Lead and $0F;
  end
  else
  begin
    Count := 3;
    CodePoint := Lead and $07;
  end;
  for Index := 1 to Count do
  begin
    if not ReadSequenceByte(Value) then
      Break;
    CodePoint := (CodePoint shl 6) or (Value and $3F);
  end;
  if CodePoint > $FFFF then
    CodePoint := Ord('?');
  Key.Unicode := CodePoint;
end;

procedure ReadTerminalKey(out Key: TTerminalKey);
var
  Value: Byte;
begin
  FillChar(Key, SizeOf(Key), 0);
  if not ReadInputByte(Value) then
    Exit;
  case Value of
    27: ReadEscapeSequence(Key);
    127:
      begin
        Key.Character := #8;
        Key.ScanCode := ScanBackspace;
      end;
    10:
      begin
        Key.Character := #13;
        Key.ScanCode := ScanEnter;
      end;
    $80..$FF:
      if Value >= $C0 then
        ReadUtf8Character(Value, Key);
  else
    begin
      Key.Character := Chr(Value);
      Key.ScanCode := ScanCodeOf(Chr(Value));
      if Value < 27 then
        if not (Value in [8, 9, 13]) then
          Key.ShiftState := ShiftStateControl;
    end;
  end;
end;

procedure WriteTerminal(const Text: RawByteString);
var
  Done, Written: Int64;
begin
  Done := 0;
  while Done < Length(Text) do
  begin
    Written := KernelWrite(TerminalOutput, @Text[Done + 1], Length(Text) - Done);
    if Written <= 0 then
      Break;
    Inc(Done, Written);
  end;
end;

procedure GetTerminalSize(out Columns, Rows: LongInt);
var
  Size: WinSize;
begin
  Columns := 80;
  Rows := 25;
  if (TCGetWinSize(TerminalOutput, Size) = 0) and (Size.ws_col > 0) and (Size.ws_row > 0) then
  begin
    Columns := Size.ws_col;
    Rows := Size.ws_row;
  end;
end;

function OutputIsTerminal: Boolean;
begin
  Result := IsATTY(TerminalOutput) <> 0;
end;

function QueryCursorPosition(out Column, Row: LongInt): Boolean;
var
  Value: Byte;
  Numbers: array[0..1] of LongInt;
  Index: LongInt;
begin
  Column := 1;
  Row := 1;
  Result := False;
  if not RawModeOn or not OutputIsTerminal then
    Exit;
  WriteTerminal(#27'[6n');
  { The answer: ESC [ row ; column R. }
  repeat
    if not (InputWaiting(200) and ReadInputByte(Value)) then
      Exit;
  until Value = 27;
  if not (ReadSequenceByte(Value) and (Value = Ord('['))) then
    Exit;
  Numbers[0] := 0;
  Numbers[1] := 0;
  Index := 0;
  repeat
    if not ReadSequenceByte(Value) then
      Exit;
    case Chr(Value) of
      '0'..'9': Numbers[Index] := Numbers[Index] * 10 + Value - Ord('0');
      ';':
        if Index = 0 then
          Index := 1
        else
          Exit;
      'R': Break;
    else
      Exit;
    end;
  until False;
  if (Numbers[0] < 1) or (Numbers[1] < 1) then
    Exit;
  Row := Numbers[0];
  Column := Numbers[1];
  Result := True;
end;

end.
