{
    FreePascalOS
    Copyright (C) 2026 Brandon Scott

    The crt unit (rtl-console) for FreePascalOS, on the terminal (the
    console or a terminal window) with ANSI escape sequences: Output and
    Input go through crt's own text drivers once the unit starts, as in
    Turbo Pascal. Output keeps to the window (Window), wrapping at its
    right edge and scrolling it at the bottom (a window as wide as the
    screen scrolls through the terminal's scrolling region; a narrower
    one stays on its last line), in TextAttr's colours. The keyboard is
    read in raw mode: ReadKey gives #0 and then the scan code for a key
    that types nothing, as DOS did, and ReadLn reads a line with echo and
    Backspace. The terminal is put back when the program ends. Sound
    makes no sound: programs have no speaker. Part of the FreePascalOS
    patches to Free Pascal.

    See the file COPYING.FPC, included in the Free Pascal distribution,
    for details about the copyright.

    This program is distributed in the hope that it will be useful,
    but WITHOUT ANY WARRANTY; without even the implied warranty of
    MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.
 **********************************************************************}

unit Crt;

interface

{$i crth.inc}

implementation

uses
  TerminalIO, Sys.Kernel;

const
  Escape = #27;
  AnsiColours: array[0..7] of Char = ('0', '4', '2', '6', '1', '5', '3', '7');

var
  { The cursor, 1-based screen coordinates. }
  CursorColumn: LongInt = 1;
  CursorRow: LongInt = 1;
  ScreenColumns: LongInt = 80;
  ScreenRows: LongInt = 25;
  { The attribute last sent to the terminal (-1: none yet). }
  SentAttribute: LongInt = -1;
  { The scan code ReadKey gives after the #0 of a key that types nothing. }
  PendingScanCode: Char = #0;
  OutputRedirected: Boolean = False;
  NormalAttribute: Byte = $07;

function NumberText(Value: LongInt): RawByteString;
begin
  Str(Value, NumberText);
end;

procedure SendCursor;
begin
  WriteTerminal(Escape + '[' + NumberText(CursorRow) + ';' + NumberText(CursorColumn) + 'H');
end;

{ TextAttr as the terminal's colours, if it changed. }
function AttributeText: RawByteString;
var
  Foreground, Background: Byte;
begin
  AttributeText := '';
  if TextAttr = SentAttribute then
    Exit;
  SentAttribute := TextAttr;
  Foreground := TextAttr and $0F;
  Background := (TextAttr shr 4) and $07;
  AttributeText := Escape + '[0';
  if Foreground >= 8 then
    AttributeText := AttributeText + ';9' + AnsiColours[Foreground - 8]
  else
    AttributeText := AttributeText + ';3' + AnsiColours[Foreground];
  AttributeText := AttributeText + ';4' + AnsiColours[Background];
  if (TextAttr and Blink) <> 0 then
    AttributeText := AttributeText + ';5';
  AttributeText := AttributeText + 'm';
end;

function WindowIsFullWidth: Boolean;
begin
  WindowIsFullWidth := (WindMinX = 1) and (LongInt(WindMaxX) = ScreenColumns);
end;

{ Scrolls the window up a line (the cursor stays on its last line). }
function ScrollWindowText: RawByteString;
begin
  ScrollWindowText := '';
  if not WindowIsFullWidth then
    Exit;
  ScrollWindowText := Escape + '[' + NumberText(WindMinY) + ';' + NumberText(WindMaxY) + 'r' +
    Escape + '[' + NumberText(WindMaxY) + ';1H' + Escape + 'D' + Escape + '[r';
end;

procedure NewLine(var Output: RawByteString);
begin
  CursorColumn := WindMinX;
  if CursorRow < LongInt(WindMaxY) then
    Inc(CursorRow)
  else
    Output := Output + ScrollWindowText;
  Output := Output + Escape + '[' + NumberText(CursorRow) + ';' + NumberText(CursorColumn) + 'H';
end;

{ Writes Count bytes through the window. }
procedure WriteThroughWindow(Buffer: PChar; Count: LongInt);
var
  Output: RawByteString;
  Index: LongInt;
  Character: Char;
begin
  Output := AttributeText;
  for Index := 0 to Count - 1 do
  begin
    Character := Buffer[Index];
    case Character of
      #7: Output := Output + #7;
      #8:
        if CursorColumn > LongInt(WindMinX) then
        begin
          Dec(CursorColumn);
          Output := Output + #8;
        end;
      #10: NewLine(Output);
      #13:
        begin
          CursorColumn := WindMinX;
          Output := Output + Escape + '[' + NumberText(CursorRow) + ';' + NumberText(CursorColumn) + 'H';
        end;
      #$80..#$BF:
        { A UTF-8 continuation byte: the character took its column already. }
        Output := Output + Character;
    else
      begin
        if CursorColumn > LongInt(WindMaxX) then
          NewLine(Output);
        Output := Output + Character;
        Inc(CursorColumn);
      end;
    end;
  end;
  WriteTerminal(Output);
end;

{ ---------------------------------------------------------------------
    The text drivers of Output and Input
  ---------------------------------------------------------------------}

procedure CrtWrite(var F: TextRec);
begin
  if F.BufPos > 0 then
  begin
    if OutputRedirected then
      WriteTerminal(Copy(PChar(F.BufPtr), 1, F.BufPos))
    else
      WriteThroughWindow(PChar(F.BufPtr), F.BufPos);
  end;
  F.BufPos := 0;
end;

procedure CrtRead(var F: TextRec);
var
  Line: RawByteString;
  Key: TTerminalKey;
begin
  Line := '';
  repeat
    ReadTerminalKey(Key);
    case Key.Character of
      #13: Break;
      #8:
        if Line <> '' then
        begin
          { Drop the last character, all of its UTF-8 bytes. }
          while (Length(Line) > 1) and ((Ord(Line[Length(Line)]) and $C0) = $80) do
            SetLength(Line, Length(Line) - 1);
          SetLength(Line, Length(Line) - 1);
          WriteThroughWindow(#8' '#8, 3);
        end;
      #3: Halt(130);
      #26:
        if CheckEOF then
          Break;
      #32..#126:
        begin
          Line := Line + Key.Character;
          WriteThroughWindow(@Key.Character, 1);
        end;
    else
      if Key.Unicode <> 0 then
      begin
        if Key.Unicode < $800 then
          Line := Line + Chr($C0 or (Key.Unicode shr 6)) + Chr($80 or (Key.Unicode and $3F))
        else
          Line := Line + Chr($E0 or (Key.Unicode shr 12)) + Chr($80 or ((Key.Unicode shr 6) and $3F)) +
            Chr($80 or (Key.Unicode and $3F));
        WriteThroughWindow(@Line[Length(Line) - 1], 1);
      end;
    end;
  until False;
  WriteThroughWindow(#10, 1);
  Line := Line + #10;
  if Length(Line) > F.BufSize then
    SetLength(Line, F.BufSize);
  Move(Line[1], F.BufPtr^, Length(Line));
  F.BufPos := 0;
  F.BufEnd := Length(Line);
end;

procedure CrtReturn(var F: TextRec);
begin
end;

procedure CrtClose(var F: TextRec);
begin
  F.Mode := fmClosed;
end;

procedure CrtOpen(var F: TextRec);
begin
  if F.Mode = fmOutput then
  begin
    F.InOutFunc := @CrtWrite;
    F.FlushFunc := @CrtWrite;
  end
  else
  begin
    F.Mode := fmInput;
    F.InOutFunc := @CrtRead;
    F.FlushFunc := @CrtReturn;
  end;
  F.CloseFunc := @CrtClose;
end;

procedure AssignCrt(var F: Text);
begin
  Assign(F, '');
  TextRec(F).OpenFunc := @CrtOpen;
end;

{ ---------------------------------------------------------------------
    The window, the cursor and the colours
  ---------------------------------------------------------------------}

procedure SetWindowVariables(X1, Y1, X2, Y2: LongInt);
begin
  WindMinX := X1;
  WindMinY := Y1;
  WindMaxX := X2;
  WindMaxY := Y2;
  WindMin := ((Y1 - 1) shl 8) or (X1 - 1);
  WindMax := ((Y2 - 1) shl 8) or (X2 - 1);
end;

procedure Window(X1, Y1, X2, Y2: Byte);
begin
  if (X1 < 1) or (Y1 < 1) or (X1 > X2) or (Y1 > Y2) or (X2 > ScreenColumns) or (Y2 > ScreenRows) then
    Exit;
  SetWindowVariables(X1, Y1, X2, Y2);
  GotoXY(1, 1);
end;

procedure GotoXY(X, Y: tcrtcoord);
begin
  if (X > LongInt(WindMaxX) - LongInt(WindMinX) + 1) or (Y > LongInt(WindMaxY) - LongInt(WindMinY) + 1) then
    Exit;
  Flush(Output);
  CursorColumn := LongInt(WindMinX) + X - 1;
  CursorRow := LongInt(WindMinY) + Y - 1;
  SendCursor;
end;

function WhereX: tcrtcoord;
begin
  Flush(Output);
  WhereX := CursorColumn - LongInt(WindMinX) + 1;
end;

function WhereY: tcrtcoord;
begin
  Flush(Output);
  WhereY := CursorRow - LongInt(WindMinY) + 1;
end;

{ Blanks columns From..WindMaxX of Row in the text background. }
function BlankText(Row, From: LongInt): RawByteString;
begin
  BlankText := Escape + '[' + NumberText(Row) + ';' + NumberText(From) + 'H';
  if LongInt(WindMaxX) = ScreenColumns then
    BlankText := BlankText + Escape + '[K'
  else
    BlankText := BlankText + StringOfChar(' ', LongInt(WindMaxX) - From + 1);
end;

procedure ClrScr;
var
  Sequence: RawByteString;
  Row: LongInt;
begin
  Flush(Output);
  Sequence := AttributeText;
  if WindowIsFullWidth and (WindMinY = 1) and (LongInt(WindMaxY) = ScreenRows) then
    Sequence := Sequence + Escape + '[2J'
  else
    for Row := WindMinY to WindMaxY do
      Sequence := Sequence + BlankText(Row, WindMinX);
  WriteTerminal(Sequence);
  GotoXY(1, 1);
end;

procedure ClrEol;
begin
  Flush(Output);
  WriteTerminal(AttributeText + BlankText(CursorRow, CursorColumn));
  SendCursor;
end;

procedure InsLine;
begin
  Flush(Output);
  if not WindowIsFullWidth then
    Exit;
  WriteTerminal(AttributeText + Escape + '[' + NumberText(WindMinY) + ';' + NumberText(WindMaxY) + 'r' +
    Escape + '[' + NumberText(CursorRow) + ';1H' + Escape + '[L' + Escape + '[r');
  SendCursor;
end;

procedure DelLine;
begin
  Flush(Output);
  if not WindowIsFullWidth then
    Exit;
  WriteTerminal(AttributeText + Escape + '[' + NumberText(WindMinY) + ';' + NumberText(WindMaxY) + 'r' +
    Escape + '[' + NumberText(CursorRow) + ';1H' + Escape + '[M' + Escape + '[r');
  SendCursor;
end;

procedure TextColor(Color: Byte);
begin
  Flush(Output);
  TextAttr := (Color and $8F) or (TextAttr and $70);
end;

procedure TextBackground(Color: Byte);
begin
  Flush(Output);
  TextAttr := ((Color shl 4) and $70) or (TextAttr and $8F);
end;

procedure LowVideo;
begin
  TextColor(TextAttr and $77);
end;

procedure HighVideo;
begin
  TextColor(TextAttr or $08);
end;

procedure NormVideo;
begin
  Flush(Output);
  TextAttr := NormalAttribute;
end;

procedure TextMode(Mode: Word);
begin
  LastMode := Mode;
  GetTerminalSize(ScreenColumns, ScreenRows);
  SetWindowVariables(1, 1, ScreenColumns, ScreenRows);
  NormVideo;
  ClrScr;
end;

procedure cursoron;
begin
  WriteTerminal(Escape + '[?25h');
end;

procedure cursoroff;
begin
  WriteTerminal(Escape + '[?25l');
end;

procedure cursorbig;
begin
  WriteTerminal(Escape + '[?25h');
end;

{ ---------------------------------------------------------------------
    The keyboard and the rest
  ---------------------------------------------------------------------}

function KeyPressed: Boolean;
begin
  Flush(Output);
  KeyPressed := (PendingScanCode <> #0) or InputWaiting(0);
end;

function ReadKey: Char;
var
  Key: TTerminalKey;
begin
  Flush(Output);
  if PendingScanCode <> #0 then
  begin
    ReadKey := PendingScanCode;
    PendingScanCode := #0;
    Exit;
  end;
  repeat
    ReadTerminalKey(Key);
    if Key.Unicode <> 0 then
      Continue;
    if (Key.Character = #3) and CheckBreak then
      Halt(130);
    if Key.Character <> #0 then
      Exit(Key.Character);
    if Key.ScanCode <> 0 then
    begin
      PendingScanCode := Chr(Key.ScanCode);
      Exit(#0);
    end;
  until False;
end;

procedure Delay(MS: Word);
begin
  Flush(Output);
  KernelSleep(MS);
end;

procedure Sound(Hz: Word);
begin
end;

procedure NoSound;
begin
end;

var
  PreviousExitProc: CodePointer;

procedure RestoreTerminal;
begin
  ExitProc := PreviousExitProc;
  if not OutputRedirected then
  begin
    Flush(Output);
    WriteTerminal(Escape + '[0m');
  end;
  LeaveRawMode;
end;

initialization
  CheckBreak := True;
  CheckEOF := False;
  OutputRedirected := not OutputIsTerminal;
  GetTerminalSize(ScreenColumns, ScreenRows);
  SetWindowVariables(1, 1, ScreenColumns, ScreenRows);
  EnterRawMode;
  { Where the cursor is, or else the bottom line, where a shell's prompt
    left it. }
  if not QueryCursorPosition(CursorColumn, CursorRow) then
  begin
    CursorRow := ScreenRows;
    CursorColumn := 1;
  end;
  AssignCrt(Output);
  Rewrite(Output);
  TextRec(Output).Handle := StdOutputHandle;
  if InRawMode then
  begin
    AssignCrt(Input);
    Reset(Input);
    TextRec(Input).Handle := StdInputHandle;
  end;
  PreviousExitProc := ExitProc;
  ExitProc := @RestoreTerminal;
end.
