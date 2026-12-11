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
  The Encoding Standard's multi-byte encoders: gb18030 and GBK, Big5,
  EUC-JP, ISO-2022-JP (with its escape sequences, back to ASCII at the
  end), Shift_JIS and EUC-KR, through the reverse index tables of
  Web.Encoding.MultiByteIndexes.
}
unit Web.Encoding.MultiByteEncoders;

{$mode objfpc}
{$H+}

interface

uses
  Web.TextBuffers,
  Web.Encoding.Labels,
  Web.Encoding.Encoders;

type
  TGb18030Encoder = class(TTextEncoder)
  public
    function Encode(CodePoint: LongWord; Output: TTextBuffer; out ErrorCodePoint: LongWord): Boolean; override;
  end;

  TBig5Encoder = class(TTextEncoder)
  public
    function Encode(CodePoint: LongWord; Output: TTextBuffer; out ErrorCodePoint: LongWord): Boolean; override;
  end;

  TEucJpEncoder = class(TTextEncoder)
  public
    function Encode(CodePoint: LongWord; Output: TTextBuffer; out ErrorCodePoint: LongWord): Boolean; override;
  end;

  TIso2022JpEncoderState = (Iso2022JpEncoderAscii, Iso2022JpEncoderRoman, Iso2022JpEncoderJis0208);

  TIso2022JpEncoder = class(TTextEncoder)
  private
    FState: TIso2022JpEncoderState;
    procedure SwitchTo(NewState: TIso2022JpEncoderState; Output: TTextBuffer);
  public
    function Encode(CodePoint: LongWord; Output: TTextBuffer; out ErrorCodePoint: LongWord): Boolean; override;
    procedure Finish(Output: TTextBuffer); override;
  end;

  TShiftJisEncoder = class(TTextEncoder)
  public
    function Encode(CodePoint: LongWord; Output: TTextBuffer; out ErrorCodePoint: LongWord): Boolean; override;
  end;

  TEucKrEncoder = class(TTextEncoder)
  public
    function Encode(CodePoint: LongWord; Output: TTextBuffer; out ErrorCodePoint: LongWord): Boolean; override;
  end;

{ The encoder of a multi-byte encoding (nil for any other). }
function CreateMultiByteEncoder(Encoding: TTextEncoding): TTextEncoder;

implementation

uses
  Web.Encoding.MultiByteIndexes;

procedure AppendBytes(Output: TTextBuffer; First, Second: LongWord); inline;
begin
  Output.AppendChar(Chr(First));
  Output.AppendChar(Chr(Second));
end;

function TGb18030Encoder.Encode(CodePoint: LongWord; Output: TTextBuffer; out ErrorCodePoint: LongWord): Boolean;
var
  Pointer, Trail: LongWord;
begin
  ErrorCodePoint := CodePoint;
  if CodePoint < $80 then
  begin
    Output.AppendChar(Chr(CodePoint));
    Exit(True);
  end;
  if CodePoint = $E5E5 then
    Exit(False);
  if (FEncoding = TextEncodingGbk) and (CodePoint = $20AC) then
  begin
    Output.AppendChar(#$80);
    Exit(True);
  end;
  Pointer := IndexPointer(ReverseGb18030, CodePoint);
  if Pointer <> NoPointer then
  begin
    Trail := Pointer mod 190;
    if Trail < $3F then
      AppendBytes(Output, Pointer div 190 + $81, Trail + $40)
    else
      AppendBytes(Output, Pointer div 190 + $81, Trail + $41);
    Exit(True);
  end;
  if FEncoding = TextEncodingGbk then
    Exit(False);
  Pointer := Gb18030RangesPointer(CodePoint);
  Output.AppendChar(Chr(Pointer div (10 * 126 * 10) + $81));
  Pointer := Pointer mod (10 * 126 * 10);
  Output.AppendChar(Chr(Pointer div (10 * 126) + $30));
  Pointer := Pointer mod (10 * 126);
  Output.AppendChar(Chr(Pointer div 10 + $81));
  Output.AppendChar(Chr(Pointer mod 10 + $30));
  Result := True;
end;

function TBig5Encoder.Encode(CodePoint: LongWord; Output: TTextBuffer; out ErrorCodePoint: LongWord): Boolean;
var
  Pointer, Trail: LongWord;
begin
  ErrorCodePoint := CodePoint;
  if CodePoint < $80 then
  begin
    Output.AppendChar(Chr(CodePoint));
    Exit(True);
  end;
  case CodePoint of
    $2550, $255E, $2561, $256A, $5341, $5345:
      Pointer := IndexPointer(ReverseBig5, CodePoint, True);
  else
    Pointer := IndexPointer(ReverseBig5, CodePoint);
  end;
  if Pointer = NoPointer then
    Exit(False);
  Trail := Pointer mod 157;
  if Trail < $3F then
    AppendBytes(Output, Pointer div 157 + $81, Trail + $40)
  else
    AppendBytes(Output, Pointer div 157 + $81, Trail + $62);
  Result := True;
end;

function TEucJpEncoder.Encode(CodePoint: LongWord; Output: TTextBuffer; out ErrorCodePoint: LongWord): Boolean;
var
  Pointer: LongWord;
begin
  ErrorCodePoint := CodePoint;
  Result := True;
  if CodePoint < $80 then
    Output.AppendChar(Chr(CodePoint))
  else if CodePoint = $A5 then
    Output.AppendChar(#$5C)
  else if CodePoint = $203E then
    Output.AppendChar(#$7E)
  else if (CodePoint >= $FF61) and (CodePoint <= $FF9F) then
    AppendBytes(Output, $8E, CodePoint - $FF61 + $A1)
  else
  begin
    if CodePoint = $2212 then
      CodePoint := $FF0D;
    Pointer := IndexPointer(ReverseJis0208, CodePoint);
    if Pointer = NoPointer then
      Exit(False);
    AppendBytes(Output, Pointer div 94 + $A1, Pointer mod 94 + $A1);
  end;
end;

procedure TIso2022JpEncoder.SwitchTo(NewState: TIso2022JpEncoderState; Output: TTextBuffer);
begin
  Output.AppendChar(#$1B);
  case NewState of
    Iso2022JpEncoderAscii: AppendBytes(Output, $28, $42);
    Iso2022JpEncoderRoman: AppendBytes(Output, $28, $4A);
    Iso2022JpEncoderJis0208: AppendBytes(Output, $24, $42);
  end;
  FState := NewState;
end;

function TIso2022JpEncoder.Encode(CodePoint: LongWord; Output: TTextBuffer; out ErrorCodePoint: LongWord): Boolean;
var
  Pointer: LongWord;
begin
  ErrorCodePoint := CodePoint;
  { The standard's "restore code point" steps are the loop. }
  while True do
  begin
    if (FState in [Iso2022JpEncoderAscii, Iso2022JpEncoderRoman]) and ((CodePoint = $0E) or (CodePoint = $0F) or (CodePoint = $1B)) then
    begin
      ErrorCodePoint := $FFFD;
      Exit(False);
    end;
    if (FState = Iso2022JpEncoderAscii) and (CodePoint < $80) then
    begin
      Output.AppendChar(Chr(CodePoint));
      Exit(True);
    end;
    if FState = Iso2022JpEncoderRoman then
    begin
      if (CodePoint < $80) and (CodePoint <> $5C) and (CodePoint <> $7E) then
      begin
        Output.AppendChar(Chr(CodePoint));
        Exit(True);
      end;
      if CodePoint = $A5 then
      begin
        Output.AppendChar(#$5C);
        Exit(True);
      end;
      if CodePoint = $203E then
      begin
        Output.AppendChar(#$7E);
        Exit(True);
      end;
    end;
    if (CodePoint < $80) and (FState <> Iso2022JpEncoderAscii) then
    begin
      SwitchTo(Iso2022JpEncoderAscii, Output);
      Continue;
    end;
    if ((CodePoint = $A5) or (CodePoint = $203E)) and (FState <> Iso2022JpEncoderRoman) then
    begin
      SwitchTo(Iso2022JpEncoderRoman, Output);
      Continue;
    end;
    if CodePoint = $2212 then
      CodePoint := $FF0D;
    if (CodePoint >= $FF61) and (CodePoint <= $FF9F) then
      CodePoint := IndexIso2022JpKatakana[CodePoint - $FF61];
    Pointer := IndexPointer(ReverseJis0208, CodePoint);
    if Pointer = NoPointer then
    begin
      if FState = Iso2022JpEncoderJis0208 then
      begin
        SwitchTo(Iso2022JpEncoderAscii, Output);
        Continue;
      end;
      Exit(False);
    end;
    if FState <> Iso2022JpEncoderJis0208 then
    begin
      SwitchTo(Iso2022JpEncoderJis0208, Output);
      Continue;
    end;
    AppendBytes(Output, Pointer div 94 + $21, Pointer mod 94 + $21);
    Exit(True);
  end;
end;

procedure TIso2022JpEncoder.Finish(Output: TTextBuffer);
begin
  if FState <> Iso2022JpEncoderAscii then
    SwitchTo(Iso2022JpEncoderAscii, Output);
end;

function TShiftJisEncoder.Encode(CodePoint: LongWord; Output: TTextBuffer; out ErrorCodePoint: LongWord): Boolean;
var
  Pointer, Lead, Trail: LongWord;
begin
  ErrorCodePoint := CodePoint;
  Result := True;
  if CodePoint <= $80 then
    Output.AppendChar(Chr(CodePoint))
  else if CodePoint = $A5 then
    Output.AppendChar(#$5C)
  else if CodePoint = $203E then
    Output.AppendChar(#$7E)
  else if (CodePoint >= $FF61) and (CodePoint <= $FF9F) then
    Output.AppendChar(Chr(CodePoint - $FF61 + $A1))
  else
  begin
    if CodePoint = $2212 then
      CodePoint := $FF0D;
    Pointer := IndexPointer(ReverseJis0208ShiftJis, CodePoint);
    if Pointer = NoPointer then
      Exit(False);
    Lead := Pointer div 188;
    Trail := Pointer mod 188;
    if Lead < $1F then
      Lead := Lead + $81
    else
      Lead := Lead + $C1;
    if Trail < $3F then
      AppendBytes(Output, Lead, Trail + $40)
    else
      AppendBytes(Output, Lead, Trail + $41);
  end;
end;

function TEucKrEncoder.Encode(CodePoint: LongWord; Output: TTextBuffer; out ErrorCodePoint: LongWord): Boolean;
var
  Pointer: LongWord;
begin
  ErrorCodePoint := CodePoint;
  if CodePoint < $80 then
  begin
    Output.AppendChar(Chr(CodePoint));
    Exit(True);
  end;
  Pointer := IndexPointer(ReverseEucKr, CodePoint);
  if Pointer = NoPointer then
    Exit(False);
  AppendBytes(Output, Pointer div 190 + $81, Pointer mod 190 + $41);
  Result := True;
end;

function CreateMultiByteEncoder(Encoding: TTextEncoding): TTextEncoder;
begin
  case Encoding of
    TextEncodingGbk, TextEncodingGb18030:
      Result := TGb18030Encoder.Create(Encoding);
    TextEncodingBig5:
      Result := TBig5Encoder.Create(Encoding);
    TextEncodingEucJp:
      Result := TEucJpEncoder.Create(Encoding);
    TextEncodingIso2022Jp:
      Result := TIso2022JpEncoder.Create(Encoding);
    TextEncodingShiftJis:
      Result := TShiftJisEncoder.Create(Encoding);
    TextEncodingEucKr:
      Result := TEucKrEncoder.Create(Encoding);
  else
    Result := nil;
  end;
end;

end.
