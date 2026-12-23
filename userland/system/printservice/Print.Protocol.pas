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
  The print service's messages (port "print"): each a header and its
  payload (text lines, or a document's bytes), answered with the same
  header kind, a status and a value.

  From programs (print, scan, the print dialog):
    PrintListPrinters        the printers, one line each (name, URI,
                             state, the formats it takes)
    PrintAddPrinter          "name\nuri" (ipp://host[:port]/path)
    PrintRemovePrinter       "name"
    PrintPrinterAttributes   "name": its IPP attributes, one a line
    PrintStartJob            "printer\ntitle\nformat\ncopies\nuser";
                             Value of the answer: the job's number
    PrintJobData             Value: the job; the payload, its next bytes
    PrintEndJob              Value: the job: it is queued
    PrintListJobs            the queue, one job a line
    PrintCancelJob           Value: the job
    PrintWaitJob             Value: the job; answered when it ended
                             (Status: ErrorNone if completed), or after
                             Value2 milliseconds with ErrorTimedOut
    PrintHttp                "printer\nmethod\npath\ncontent type\n" and
                             the body: an HTTP exchange with the printer
                             (eSCL scanning on the same device); the
                             answer: "status\ncontent type\nlocation\n"
                             and the body

  From the usb-printer driver (its host connected by the driver service):
    PrintUsbRegister         "device id\nipp-usb|legacy\nlocation"
    PrintUsbData             both ways: bytes of the HTTP stream (IPP
                             over USB) or of a legacy printer's data
    PrintUsbReset            service to driver: drop what is buffered
}
unit Print.Protocol;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Objects;

const
  PrintPortName = 'print';

  PrintListPrinters = 1;
  PrintAddPrinter = 2;
  PrintRemovePrinter = 3;
  PrintPrinterAttributes = 4;
  PrintStartJob = 5;
  PrintJobData = 6;
  PrintEndJob = 7;
  PrintListJobs = 8;
  PrintCancelJob = 9;
  PrintWaitJob = 10;
  PrintHttp = 11;

  PrintUsbRegister = 100;
  PrintUsbData = 101;
  PrintUsbReset = 102;

  PrintMessageBytes = MaximumMessageBytes;

type
  TPrintMessageHeader = packed record
    Kind: LongWord;
    Status: LongInt;
    Value: Int64;
    Value2: Int64;
    Length: LongWord;
    Reserved: LongWord;
  end;

const
  PrintPayloadBytes = PrintMessageBytes - SizeOf(TPrintMessageHeader);

type
  TPrintMessage = record
    Header: TPrintMessageHeader;
    Payload: TBytes;
  end;

function MakePrintMessage(Kind: LongWord; Value: Int64; const Payload: TBytes): TPrintMessage;
function TextBytes(const Text: string): TBytes;
function BytesText(const Bytes: TBytes): string;
function SendPrintMessage(Channel: Int64; const Message: TPrintMessage): LongInt;
{ Waits up to Timeout for one (InfiniteWait). }
function ReceivePrintMessage(Channel: Int64; Timeout: Int64; out Message: TPrintMessage): LongInt;
{ Sends Request and waits for the answer of its kind. }
function CallPrintService(Channel: Int64; const Request: TPrintMessage; Timeout: Int64;
  out Answer: TPrintMessage): LongInt;
{ The payload's lines (split at #10). }
function PayloadLines(const Message: TPrintMessage): TStringArray;

implementation

function MakePrintMessage(Kind: LongWord; Value: Int64; const Payload: TBytes): TPrintMessage;
begin
  Result := Default(TPrintMessage);
  Result.Header.Kind := Kind;
  Result.Header.Value := Value;
  Result.Header.Length := Length(Payload);
  Result.Payload := Payload;
end;

function TextBytes(const Text: string): TBytes;
begin
  Result := nil;
  SetLength(Result, Length(Text));
  if Text <> '' then
    Move(Text[1], Result[0], Length(Text));
end;

function BytesText(const Bytes: TBytes): string;
begin
  Result := '';
  SetLength(Result, Length(Bytes));
  if Length(Bytes) > 0 then
    Move(Bytes[0], Result[1], Length(Bytes));
end;

function SendPrintMessage(Channel: Int64; const Message: TPrintMessage): LongInt;
var
  Buffer: TBytes;
  Header: TPrintMessageHeader;
begin
  if Length(Message.Payload) > PrintPayloadBytes then
    Exit(ErrorInvalidArgument);
  Header := Message.Header;
  Header.Length := Length(Message.Payload);
  Buffer := nil;
  SetLength(Buffer, SizeOf(Header) + Length(Message.Payload));
  Move(Header, Buffer[0], SizeOf(Header));
  if Length(Message.Payload) > 0 then
    Move(Message.Payload[0], Buffer[SizeOf(Header)], Length(Message.Payload));
  Result := SendMessage(Channel, @Buffer[0], Length(Buffer), []);
end;

function ReceivePrintMessage(Channel: Int64; Timeout: Int64; out Message: TPrintMessage): LongInt;
var
  Buffer: TBytes;
  Received, HandleCount: QWord;
  Handles: array[0..MaximumMessageHandles - 1] of Int64;
  Index: QWord;
begin
  Message := Default(TPrintMessage);
  Buffer := nil;
  SetLength(Buffer, PrintMessageBytes);
  Result := WaitForMessage(Channel, @Buffer[0], Length(Buffer), Received, Handles, HandleCount, Timeout);
  if Result <> ErrorNone then
    Exit;
  { Handles are not part of this protocol. }
  for Index := 1 to HandleCount do
    CloseHandle(Handles[Index - 1]);
  if Received < SizeOf(TPrintMessageHeader) then
    Exit(ErrorInvalidArgument);
  Move(Buffer[0], Message.Header, SizeOf(TPrintMessageHeader));
  if QWord(Message.Header.Length) > Received - SizeOf(TPrintMessageHeader) then
    Exit(ErrorInvalidArgument);
  Message.Payload := Copy(Buffer, SizeOf(TPrintMessageHeader), Message.Header.Length);
end;

function CallPrintService(Channel: Int64; const Request: TPrintMessage; Timeout: Int64;
  out Answer: TPrintMessage): LongInt;
begin
  Result := SendPrintMessage(Channel, Request);
  if Result <> ErrorNone then
    Exit;
  repeat
    Result := ReceivePrintMessage(Channel, Timeout, Answer);
  until (Result <> ErrorNone) or (Answer.Header.Kind = Request.Header.Kind);
end;

function PayloadLines(const Message: TPrintMessage): TStringArray;
begin
  Result := BytesText(Message.Payload).Split([#10]);
end;

end.
