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
  Serial line settings, modem lines and errors as text, the way people
  write them:

    115200 8N1          speed, then data bits, parity (N, O, E, M, S)
                        and stop bits (1, 1.5, 2) in one word
    9600 7E2 rtscts     RTS/CTS flow control ("noflow" turns it off)

  Words may be separated by spaces or commas and come in any order;
  each changes only what it names. Plain Pascal over SysUtils, checked
  on the host (make serial-port-test).
}
unit Sys.SerialSettingsText;

{$mode objfpc}
{$H+}

interface

uses
  SerialLineSettings;

{ Applies the words of Text to Settings. False, with ErrorText naming the
  word, if one is not understood or the result is not valid (Settings
  then unchanged). }
function ParseSerialSettingsText(const Text: string; var Settings: TSerialLineSettings;
  out ErrorText: string): Boolean;
{ "115200 8N1", with " rtscts" for flow control. }
function FormatSerialSettingsText(constref Settings: TSerialLineSettings): string;
{ "8N1": data bits, parity letter and stop bits. }
function FormatSerialFrameText(constref Settings: TSerialLineSettings): string;
{ The modem lines (SerialModem* bits): "DTR RTS CTS DSR -RI DCD", a
  minus before each line that is off. }
function SerialModemStatusText(Status: LongWord): string;
{ SerialError* bits as words ("overrun parity"), or "none". }
function SerialErrorsText(Errors: LongWord): string;
{ A SerialKind* value's name ("16550", "PL011"...). }
function SerialKindText(Kind: LongWord): string;

implementation

uses
  SysUtils,
  Abi.SystemCalls;

const
  ParityLetters: array[SerialParityNone..SerialParitySpace] of Char = ('N', 'O', 'E', 'M', 'S');

function ParityOfLetter(Letter: Char; out Parity: Byte): Boolean;
var
  Index: Byte;
begin
  for Index := SerialParityNone to SerialParitySpace do
    if UpCase(Letter) = ParityLetters[Index] then
    begin
      Parity := Index;
      Exit(True);
    end;
  Parity := SerialParityNone;
  Result := False;
end;

{ "8N1", "7e2", "5n1.5". }
function ParseFrame(const Word: string; var Settings: TSerialLineSettings): Boolean;
var
  Parity: Byte;
  Stop: string;
begin
  Result := False;
  if (Length(Word) < 3) or not (Word[1] in ['5'..'8']) or not ParityOfLetter(Word[2], Parity) then
    Exit;
  Stop := Copy(Word, 3, MaxInt);
  if Stop = '1' then
    Settings.StopBits := SerialStopBitsOne
  else if Stop = '1.5' then
    Settings.StopBits := SerialStopBitsOneAndHalf
  else if Stop = '2' then
    Settings.StopBits := SerialStopBitsTwo
  else
    Exit;
  Settings.DataBits := Ord(Word[1]) - Ord('0');
  Settings.Parity := Parity;
  Result := True;
end;

function ParseWord(const Word: string; var Settings: TSerialLineSettings): Boolean;
var
  Speed: Int64;
  Lower: string;
begin
  Lower := LowerCase(Word);
  if TryStrToInt64(Lower, Speed) then
  begin
    Result := (Speed >= MinimumSerialBaudRate) and (Speed <= MaximumSerialBaudRate);
    if Result then
      Settings.BaudRate := LongWord(Speed);
    Exit;
  end;
  if (Lower = 'rtscts') or (Lower = 'crtscts') or (Lower = 'hardware') then
  begin
    Settings.FlowControl := SerialFlowRtsCts;
    Exit(True);
  end;
  if (Lower = 'noflow') or (Lower = 'none') or (Lower = '-rtscts') or (Lower = '-crtscts') then
  begin
    Settings.FlowControl := SerialFlowNone;
    Exit(True);
  end;
  Result := ParseFrame(Lower, Settings);
end;

function ParseSerialSettingsText(const Text: string; var Settings: TSerialLineSettings;
  out ErrorText: string): Boolean;
var
  Changed: TSerialLineSettings;
  Words: TStringArray;
  Word: string;
begin
  ErrorText := '';
  Changed := Settings;
  Words := StringReplace(Text, ',', ' ', [rfReplaceAll]).Split([' ', #9], TStringSplitOptions.ExcludeEmpty);
  for Word in Words do
    if not ParseWord(Word, Changed) then
    begin
      ErrorText := Format('"%s" is not a speed, a frame like 8N1 or a flow control', [Word]);
      Exit(False);
    end;
  if not SerialSettingsAreValid(Changed) then
  begin
    ErrorText := '1.5 stop bits need 5 data bits';
    Exit(False);
  end;
  Settings := Changed;
  Result := True;
end;

function FormatSerialFrameText(constref Settings: TSerialLineSettings): string;
const
  StopTexts: array[SerialStopBitsOne..SerialStopBitsTwo] of string = ('1', '1.5', '2');
begin
  if (Settings.Parity > SerialParitySpace) or (Settings.StopBits > SerialStopBitsTwo) then
    Exit('?');
  Result := IntToStr(Settings.DataBits) + ParityLetters[Settings.Parity] + StopTexts[Settings.StopBits];
end;

function FormatSerialSettingsText(constref Settings: TSerialLineSettings): string;
begin
  Result := IntToStr(Settings.BaudRate) + ' ' + FormatSerialFrameText(Settings);
  if Settings.FlowControl = SerialFlowRtsCts then
    Result := Result + ' rtscts';
end;

function SerialModemStatusText(Status: LongWord): string;
const
  Bits: array[0..5] of LongWord = (SerialModemDtr, SerialModemRts, SerialModemCts, SerialModemDsr,
    SerialModemRing, SerialModemCarrier);
  Names: array[0..5] of string = ('DTR', 'RTS', 'CTS', 'DSR', 'RI', 'DCD');
var
  Index: Integer;
begin
  Result := '';
  for Index := Low(Bits) to High(Bits) do
  begin
    if Result <> '' then
      Result := Result + ' ';
    if (Status and Bits[Index]) = 0 then
      Result := Result + '-';
    Result := Result + Names[Index];
  end;
end;

function SerialErrorsText(Errors: LongWord): string;
const
  Bits: array[0..4] of LongWord = (SerialErrorOverrun, SerialErrorParity, SerialErrorFraming, SerialErrorBreak,
    SerialErrorBufferFull);
  Names: array[0..4] of string = ('overrun', 'parity', 'framing', 'break', 'buffer-full');
var
  Index: Integer;
begin
  Result := '';
  for Index := Low(Bits) to High(Bits) do
    if (Errors and Bits[Index]) <> 0 then
    begin
      if Result <> '' then
        Result := Result + ' ';
      Result := Result + Names[Index];
    end;
  if Result = '' then
    Result := 'none';
end;

function SerialKindText(Kind: LongWord): string;
begin
  case Kind of
    SerialKind8250: Result := '8250';
    SerialKind16550: Result := '16550';
    SerialKindPl011: Result := 'PL011';
    SerialKindDesignWare: Result := 'DesignWare';
    SerialKindUsbCdcAcm: Result := 'USB ACM';
    SerialKindUsbFtdi: Result := 'USB FTDI';
    SerialKindUsbCp210x: Result := 'USB CP210x';
    SerialKindUsbCh34x: Result := 'USB CH34x';
    SerialKindUsbPl2303: Result := 'USB PL2303';
  else
    Result := 'unknown';
  end;
end;

end.
