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
  The Japanese decoders of the Encoding Standard: EUC-JP (index jis0208,
  JIS X 0212 after 0x8F, half-width katakana after 0x8E), Shift_JIS
  (index jis0208 and the user-defined area) and ISO-2022-JP (the escape
  sequences switching between ASCII, JIS X 0201 Roman and katakana, and
  JIS X 0208).
}
unit Web.Encoding.JapaneseDecoders;

{$mode objfpc}
{$H+}

interface

uses
  Web.TextBuffers,
  Web.Encoding.Labels,
  Web.Encoding.MultiByteDecoder;

type
  TEucJpDecoder = class(TMultiByteDecoder)
  private
    FJis0212: Boolean;
  protected
    procedure HandleByte(Value: Byte; Output: TTextBuffer); override;
    function HandleEnd(Output: TTextBuffer): Boolean; override;
  public
    procedure Reset; override;
  end;

  TShiftJisDecoder = class(TMultiByteDecoder)
  protected
    procedure HandleByte(Value: Byte; Output: TTextBuffer); override;
    function HandleEnd(Output: TTextBuffer): Boolean; override;
  end;

  TIso2022JpState = (Iso2022JpAscii, Iso2022JpRoman, Iso2022JpKatakana, Iso2022JpLeadByte,
    Iso2022JpTrailByte, Iso2022JpEscapeStart, Iso2022JpEscape);

  TIso2022JpDecoder = class(TMultiByteDecoder)
  private
    FState, FOutputState: TIso2022JpState;
    FIsoLead: Byte;
    FOutputFlag: Boolean;
  protected
    procedure HandleByte(Value: Byte; Output: TTextBuffer); override;
    function HandleEnd(Output: TTextBuffer): Boolean; override;
  public
    constructor Create(DecodedEncoding: TTextEncoding); override;
    procedure Reset; override;
  end;

implementation

uses
  Web.Encoding.MultiByteIndexes;

procedure TEucJpDecoder.HandleByte(Value: Byte; Output: TTextBuffer);
var
  Lead: Byte;
  CodePoint, Pointer: LongWord;
begin
  if (FLead = $8E) and (Value >= $A1) and (Value <= $DF) then
  begin
    FLead := 0;
    Output.AppendCodePoint($FF61 - $A1 + Value);
    Exit;
  end;
  if (FLead = $8F) and (Value >= $A1) and (Value <= $FE) then
  begin
    FJis0212 := True;
    FLead := Value;
    Exit;
  end;
  if FLead <> 0 then
  begin
    Lead := FLead;
    FLead := 0;
    CodePoint := 0;
    if (Lead >= $A1) and (Lead <= $FE) and (Value >= $A1) and (Value <= $FE) then
    begin
      Pointer := LongWord(Lead - $A1) * 94 + Value - $A1;
      if FJis0212 then
        CodePoint := Jis0212CodePoint(Pointer)
      else
        CodePoint := Jis0208CodePoint(Pointer);
    end;
    FJis0212 := False;
    if CodePoint <> 0 then
    begin
      Output.AppendCodePoint(CodePoint);
      Exit;
    end;
    if Value < $80 then
      Restore([Value]);
    EmitError(Output);
    Exit;
  end;
  if Value < $80 then
    Output.AppendChar(Chr(Value))
  else if (Value = $8E) or (Value = $8F) or ((Value >= $A1) and (Value <= $FE)) then
    FLead := Value
  else
    EmitError(Output);
end;

function TEucJpDecoder.HandleEnd(Output: TTextBuffer): Boolean;
begin
  if FLead <> 0 then
  begin
    FLead := 0;
    FJis0212 := False;
    EmitError(Output);
  end;
  Result := False;
end;

procedure TEucJpDecoder.Reset;
begin
  inherited Reset;
  FJis0212 := False;
end;

procedure TShiftJisDecoder.HandleByte(Value: Byte; Output: TTextBuffer);
var
  Lead, Offset, LeadOffset: Byte;
  CodePoint, Pointer: LongWord;
begin
  if FLead <> 0 then
  begin
    Lead := FLead;
    FLead := 0;
    if Value < $7F then
      Offset := $40
    else
      Offset := $41;
    if Lead < $A0 then
      LeadOffset := $81
    else
      LeadOffset := $C1;
    CodePoint := 0;
    if ((Value >= $40) and (Value <= $7E)) or ((Value >= $80) and (Value <= $FC)) then
    begin
      Pointer := LongWord(Lead - LeadOffset) * 188 + Value - Offset;
      if (Pointer >= 8836) and (Pointer <= 10715) then
      begin
        Output.AppendCodePoint($E000 - 8836 + Pointer);
        Exit;
      end;
      CodePoint := Jis0208CodePoint(Pointer);
    end;
    if CodePoint <> 0 then
    begin
      Output.AppendCodePoint(CodePoint);
      Exit;
    end;
    if Value < $80 then
      Restore([Value]);
    EmitError(Output);
    Exit;
  end;
  if Value <= $80 then
    Output.AppendCodePoint(Value)
  else if (Value >= $A1) and (Value <= $DF) then
    Output.AppendCodePoint($FF61 - $A1 + Value)
  else if ((Value >= $81) and (Value <= $9F)) or ((Value >= $E0) and (Value <= $FC)) then
    FLead := Value
  else
    EmitError(Output);
end;

function TShiftJisDecoder.HandleEnd(Output: TTextBuffer): Boolean;
begin
  if FLead <> 0 then
  begin
    FLead := 0;
    EmitError(Output);
  end;
  Result := False;
end;

constructor TIso2022JpDecoder.Create(DecodedEncoding: TTextEncoding);
begin
  inherited Create(DecodedEncoding);
  FAsciiPassesThrough := False;
end;

procedure TIso2022JpDecoder.Reset;
begin
  inherited Reset;
  FState := Iso2022JpAscii;
  FOutputState := Iso2022JpAscii;
  FIsoLead := 0;
  FOutputFlag := False;
end;

procedure TIso2022JpDecoder.HandleByte(Value: Byte; Output: TTextBuffer);
var
  Lead: Byte;
  NewState: TIso2022JpState;
  HasNewState, WasOutput: Boolean;
  CodePoint: LongWord;
begin
  case FState of
    Iso2022JpAscii, Iso2022JpRoman:
      if Value = $1B then
        FState := Iso2022JpEscapeStart
      else if (Value <= $7F) and not (Value in [$0E, $0F]) then
      begin
        FOutputFlag := False;
        if (FState = Iso2022JpRoman) and (Value = $5C) then
          Output.AppendCodePoint($00A5)
        else if (FState = Iso2022JpRoman) and (Value = $7E) then
          Output.AppendCodePoint($203E)
        else
          Output.AppendChar(Chr(Value));
      end
      else
      begin
        FOutputFlag := False;
        EmitError(Output);
      end;
    Iso2022JpKatakana:
      if Value = $1B then
        FState := Iso2022JpEscapeStart
      else if (Value >= $21) and (Value <= $5F) then
      begin
        FOutputFlag := False;
        Output.AppendCodePoint($FF61 - $21 + Value);
      end
      else
      begin
        FOutputFlag := False;
        EmitError(Output);
      end;
    Iso2022JpLeadByte:
      if Value = $1B then
        FState := Iso2022JpEscapeStart
      else if (Value >= $21) and (Value <= $7E) then
      begin
        FOutputFlag := False;
        FIsoLead := Value;
        FState := Iso2022JpTrailByte;
      end
      else
      begin
        FOutputFlag := False;
        EmitError(Output);
      end;
    Iso2022JpTrailByte:
      if Value = $1B then
      begin
        FState := Iso2022JpEscapeStart;
        EmitError(Output);
      end
      else if (Value >= $21) and (Value <= $7E) then
      begin
        FState := Iso2022JpLeadByte;
        CodePoint := Jis0208CodePoint(LongWord(FIsoLead - $21) * 94 + Value - $21);
        if CodePoint = 0 then
          EmitError(Output)
        else
          Output.AppendCodePoint(CodePoint);
      end
      else
      begin
        FState := Iso2022JpLeadByte;
        EmitError(Output);
      end;
    Iso2022JpEscapeStart:
      if (Value = $24) or (Value = $28) then
      begin
        FIsoLead := Value;
        FState := Iso2022JpEscape;
      end
      else
      begin
        Restore([Value]);
        FOutputFlag := False;
        FState := FOutputState;
        EmitError(Output);
      end;
    Iso2022JpEscape:
      begin
        Lead := FIsoLead;
        FIsoLead := 0;
        HasNewState := True;
        NewState := Iso2022JpAscii;
        if (Lead = $28) and (Value = $42) then
          NewState := Iso2022JpAscii
        else if (Lead = $28) and (Value = $4A) then
          NewState := Iso2022JpRoman
        else if (Lead = $28) and (Value = $49) then
          NewState := Iso2022JpKatakana
        else if (Lead = $24) and ((Value = $40) or (Value = $42)) then
          NewState := Iso2022JpLeadByte
        else
          HasNewState := False;
        if HasNewState then
        begin
          FState := NewState;
          FOutputState := NewState;
          WasOutput := FOutputFlag;
          FOutputFlag := True;
          if WasOutput then
            EmitError(Output);
          Exit;
        end;
        Restore([Lead, Value]);
        FOutputFlag := False;
        FState := FOutputState;
        EmitError(Output);
      end;
  end;
end;

function TIso2022JpDecoder.HandleEnd(Output: TTextBuffer): Boolean;
begin
  Result := False;
  case FState of
    Iso2022JpTrailByte:
      begin
        FState := Iso2022JpLeadByte;
        EmitError(Output);
      end;
    Iso2022JpEscapeStart:
      begin
        FOutputFlag := False;
        FState := FOutputState;
        EmitError(Output);
      end;
    Iso2022JpEscape:
      begin
        Restore([FIsoLead]);
        FIsoLead := 0;
        FOutputFlag := False;
        FState := FOutputState;
        EmitError(Output);
        Result := True;
      end;
  end;
end;

end.
