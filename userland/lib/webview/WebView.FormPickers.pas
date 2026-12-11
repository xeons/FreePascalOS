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
  What a form control's picker is asked and answers, without controls
  (host tools and tests use it): the date, month, week, time and
  datetime-local pickers, the colour picker and the file chooser of
  <input type=file>.

  The engine describes the control (TFormPickerRequest: the kind, its
  value, min, max and step, multiple and accept, and its box in the
  view's pixels); whoever shows the picker (WebView.PickerWindows, in
  the browser for a page in a content process: IpcFormPicker) answers
  with a value or the files chosen (TFormPickerAnswer; IpcFormPickerAnswer).
  Files travel with their contents: a content process cannot open them.

  The values' conversions are WebView.PickerValues'.
}
unit WebView.FormPickers;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Web.Dom.FormControls,
  WebView.PickerValues;

type
  TFormPickerKind = WebView.PickerValues.TFormPickerKind;

  TFormPickerRequest = record
    PickerId: LongWord;
    Kind: TFormPickerKind;
    Value: string;
    Minimum: string;
    Maximum: string;
    Step: string;
    Multiple: Boolean;
    Accept: string;
    { The control's box, in the view's pixels. }
    X, Y, Width, Height: LongInt;
  end;

  TFormPickerAnswer = record
    PickerId: LongWord;
    { False: the picker was closed without a choice. }
    Chosen: Boolean;
    Value: string;
    Files: TSelectedFiles;
  end;

const
  { The most a file chooser hands a page at once (all files together):
    their contents are copied into the page. }
  PickedFilesLimit = 64 * 1024 * 1024;

{ For the browser's protocol. }
function EncodeFormPickerRequest(constref Request: TFormPickerRequest): TBytes;
function DecodeFormPickerRequest(const Payload: TBytes): TFormPickerRequest;
function EncodeFormPickerAnswer(constref Answer: TFormPickerAnswer): TBytes;
function DecodeFormPickerAnswer(const Payload: TBytes): TFormPickerAnswer;

implementation

uses
  WebIpc.Wire;

function EncodeFormPickerRequest(constref Request: TFormPickerRequest): TBytes;
var
  Writer: TIpcWriter;
begin
  Writer := TIpcWriter.Create;
  try
    Writer.WriteLongWord(Request.PickerId);
    Writer.WriteByte(Ord(Request.Kind));
    Writer.WriteString(Request.Value);
    Writer.WriteString(Request.Minimum);
    Writer.WriteString(Request.Maximum);
    Writer.WriteString(Request.Step);
    Writer.WriteBoolean(Request.Multiple);
    Writer.WriteString(Request.Accept);
    Writer.WriteLongInt(Request.X);
    Writer.WriteLongInt(Request.Y);
    Writer.WriteLongInt(Request.Width);
    Writer.WriteLongInt(Request.Height);
    Result := Writer.Data;
  finally
    Writer.Free;
  end;
end;

function DecodeFormPickerRequest(const Payload: TBytes): TFormPickerRequest;
var
  Reader: TIpcReader;
  Kind: Byte;
begin
  Reader := TIpcReader.Create(Payload);
  try
    Result.PickerId := Reader.ReadLongWord;
    Kind := Reader.ReadByte;
    if Kind > Ord(High(TFormPickerKind)) then
      raise EIpcMalformed.Create('an unknown picker');
    Result.Kind := TFormPickerKind(Kind);
    Result.Value := Reader.ReadString;
    Result.Minimum := Reader.ReadString;
    Result.Maximum := Reader.ReadString;
    Result.Step := Reader.ReadString;
    Result.Multiple := Reader.ReadBoolean;
    Result.Accept := Reader.ReadString;
    Result.X := Reader.ReadLongInt;
    Result.Y := Reader.ReadLongInt;
    Result.Width := Reader.ReadLongInt;
    Result.Height := Reader.ReadLongInt;
  finally
    Reader.Free;
  end;
end;

function EncodeFormPickerAnswer(constref Answer: TFormPickerAnswer): TBytes;
var
  Writer: TIpcWriter;
  Index: Integer;
begin
  Writer := TIpcWriter.Create;
  try
    Writer.WriteLongWord(Answer.PickerId);
    Writer.WriteBoolean(Answer.Chosen);
    Writer.WriteString(Answer.Value);
    Writer.WriteLongWord(Length(Answer.Files));
    for Index := 0 to High(Answer.Files) do
    begin
      Writer.WriteString(Answer.Files[Index].Name);
      Writer.WriteString(Answer.Files[Index].MediaType);
      Writer.WriteInt64(Answer.Files[Index].LastModified);
      Writer.WriteBytes(Answer.Files[Index].Contents);
    end;
    Result := Writer.Data;
  finally
    Writer.Free;
  end;
end;

function DecodeFormPickerAnswer(const Payload: TBytes): TFormPickerAnswer;
var
  Reader: TIpcReader;
  Count, Index: LongWord;
begin
  Reader := TIpcReader.Create(Payload);
  try
    Result.PickerId := Reader.ReadLongWord;
    Result.Chosen := Reader.ReadBoolean;
    Result.Value := Reader.ReadString;
    Count := Reader.ReadLongWord;
    { Each file takes at least 20 bytes. }
    if Count > LongWord(Reader.Remaining) div 20 then
      raise EIpcMalformed.Create('more files than the message holds');
    Result.Files := nil;
    SetLength(Result.Files, Count);
    Index := 0;
    while Index < Count do
    begin
      Result.Files[Index].Name := Reader.ReadString;
      Result.Files[Index].MediaType := Reader.ReadString;
      Result.Files[Index].LastModified := Reader.ReadInt64;
      Result.Files[Index].Contents := Reader.ReadBytes;
      Inc(Index);
    end;
  finally
    Reader.Free;
  end;
end;

end.
