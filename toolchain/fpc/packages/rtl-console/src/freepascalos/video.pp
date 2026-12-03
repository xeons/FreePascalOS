{
    FreePascalOS
    Copyright (C) 2026 Brandon Scott

    The video unit (rtl-console) for FreePascalOS: the screen buffer drawn
    on the terminal (the console or a terminal window) with ANSI escape
    sequences, on the terminal's alternate screen while video is
    initialized. Cells hold the PC's code page 437 characters and colour
    attributes; the characters go out as UTF-8 (unix/convert.inc's
    tables, shared with the Unix video unit), the colours as the sixteen
    ANSI colours. UpdateScreen sends only the cells that changed. The
    screen is the window's size; no other modes. Part of the FreePascalOS
    patches to Free Pascal.

    See the file COPYING.FPC, included in the Free Pascal distribution,
    for details about the copyright.

    This program is distributed in the hope that it will be useful,
    but WITHOUT ANY WARRANTY; without even the implied warranty of
    MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.
 **********************************************************************}

unit Video;

interface

{$i videoh.inc}

implementation

uses
  TerminalIO;

{$i video.inc}
{$i convert.inc}

const
  Escape = #27;
  { The ANSI colour of each of the PC's eight. }
  AnsiColours: array[0..7] of Char = ('0', '4', '2', '6', '1', '5', '3', '7');

var
  CursorVisible: Boolean = True;
  CursorKind: Word = crUnderLine;

function NumberText(Value: LongInt): RawByteString;
begin
  Str(Value, NumberText);
end;

{ The SGR sequence of a cell's attribute. }
function AttributeSequence(Attribute: Byte): RawByteString;
var
  Foreground, Background: Byte;
begin
  Foreground := Attribute and $0F;
  Background := (Attribute shr 4) and $07;
  AttributeSequence := Escape + '[0';
  if Foreground >= 8 then
    AttributeSequence := AttributeSequence + ';9' + AnsiColours[Foreground - 8]
  else
    AttributeSequence := AttributeSequence + ';3' + AnsiColours[Foreground];
  AttributeSequence := AttributeSequence + ';4' + AnsiColours[Background];
  if (Attribute and $80) <> 0 then
    AttributeSequence := AttributeSequence + ';5';
  AttributeSequence := AttributeSequence + 'm';
end;

function Utf8Of(Code: Word): RawByteString;
begin
  if Code < $80 then
    Utf8Of := Chr(Code)
  else if Code < $800 then
    Utf8Of := Chr($C0 or (Code shr 6)) + Chr($80 or (Code and $3F))
  else
    Utf8Of := Chr($E0 or (Code shr 12)) + Chr($80 or ((Code shr 6) and $3F)) + Chr($80 or (Code and $3F));
end;

{ A code page 437 character as UTF-8. }
function CharacterText(Character: Char): RawByteString;
begin
  case Character of
    #0..#31: CharacterText := Utf8Of(Word(convert_lowascii_to_UTF8[Character]));
    #127..#255: CharacterText := Utf8Of(Word(convert_cp437_to_UTF8[Character]));
  else
    CharacterText := Character;
  end;
end;

function CursorSequence(Column, Row: LongInt): RawByteString;
begin
  CursorSequence := Escape + '[' + NumberText(Row + 1) + ';' + NumberText(Column + 1) + 'H';
end;

procedure SysInitVideo;
var
  Columns, Rows: LongInt;
begin
  GetTerminalSize(Columns, Rows);
  if Columns > FVMaxWidth then
    Columns := FVMaxWidth;
  ScreenWidth := Columns;
  ScreenHeight := Rows;
  ScreenColor := True;
  CursorX := 0;
  CursorY := 0;
  { The alternate screen, cleared. }
  WriteTerminal(Escape + '[?1049h' + Escape + '[0m' + Escape + '[2J');
end;

procedure SysDoneVideo;
begin
  WriteTerminal(Escape + '[0m' + Escape + '[?25h' + Escape + '[?1049l');
end;

procedure SysUpdateScreen(Force: Boolean);
var
  Output: RawByteString;
  Row, Column, Index: LongInt;
  Cell: TVideoCell;
  CurrentAttribute: LongInt;
  NextColumn, NextRow: LongInt;
begin
  if VideoBuf = nil then
    Exit;
  Output := '';
  CurrentAttribute := -1;
  NextColumn := -1;
  NextRow := -1;
  for Row := 0 to ScreenHeight - 1 do
    for Column := 0 to ScreenWidth - 1 do
    begin
      Index := Row * ScreenWidth + Column;
      Cell := VideoBuf^[Index];
      if not Force and (Cell = OldVideoBuf^[Index]) then
        Continue;
      { The terminal scrolls when the last cell is written: leave it. }
      if (Row = ScreenHeight - 1) and (Column = ScreenWidth - 1) then
        Continue;
      if (Row <> NextRow) or (Column <> NextColumn) then
        Output := Output + CursorSequence(Column, Row);
      if (Cell shr 8) <> CurrentAttribute then
      begin
        CurrentAttribute := Cell shr 8;
        Output := Output + AttributeSequence(CurrentAttribute);
      end;
      Output := Output + CharacterText(Chr(Cell and $FF));
      NextRow := Row;
      NextColumn := Column + 1;
    end;
  Move(VideoBuf^, OldVideoBuf^, VideoBufSize);
  Output := Output + CursorSequence(CursorX, CursorY);
  if CursorVisible then
    Output := Output + Escape + '[?25h'
  else
    Output := Output + Escape + '[?25l';
  WriteTerminal(Output);
end;

procedure SysClearScreen;
begin
  WriteTerminal(Escape + '[0m' + Escape + '[2J');
  SysUpdateScreen(True);
end;

function SysSetVideoMode(const Mode: TVideoMode): Boolean;
begin
  { Only the window's own size. }
  SysSetVideoMode := (Mode.Col = ScreenWidth) and (Mode.Row = ScreenHeight);
end;

function SysGetVideoModeCount: Word;
begin
  SysGetVideoModeCount := 1;
end;

function SysGetVideoModeData(Index: Word; var Data: TVideoMode): Boolean;
begin
  SysGetVideoModeData := Index = 0;
  if Index = 0 then
  begin
    Data.Col := ScreenWidth;
    Data.Row := ScreenHeight;
    Data.Color := True;
  end;
end;

procedure SysSetCursorPos(NewCursorX, NewCursorY: Word);
begin
  CursorX := NewCursorX;
  CursorY := NewCursorY;
  WriteTerminal(CursorSequence(NewCursorX, NewCursorY));
end;

function SysGetCursorType: Word;
begin
  if CursorVisible then
    SysGetCursorType := CursorKind
  else
    SysGetCursorType := crHidden;
end;

procedure SysSetCursorType(NewType: Word);
begin
  CursorVisible := NewType <> crHidden;
  if CursorVisible then
  begin
    CursorKind := NewType;
    WriteTerminal(Escape + '[?25h');
  end
  else
    WriteTerminal(Escape + '[?25l');
end;

function SysGetCapabilities: Word;
begin
  SysGetCapabilities := cpColor or cpChangeCursor or cpBlink;
end;

const
  SysVideoDriver : TVideoDriver = (
    InitDriver : @SysInitVideo;
    DoneDriver : @SysDoneVideo;
    UpdateScreen : @SysUpdateScreen;
    ClearScreen : @SysClearScreen;
    SetVideoMode : @SysSetVideoMode;
    GetVideoModeCount : @SysGetVideoModeCount;
    GetVideoModeData : @SysGetVideoModeData;
    SetCursorPos : @SysSetCursorPos;
    GetCursorType : @SysGetCursorType;
    SetCursorType : @SysSetCursorType;
    GetCapabilities : @SysGetCapabilities
  );

begin
  SetVideoDriver(SysVideoDriver);
end.
