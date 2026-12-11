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
  The Chinese decoders of the Encoding Standard: gb18030 (which GBK
  decodes with too: two-byte sequences through index gb18030, four-byte
  ones through the index's ranges) and Big5 (index Big5, with the four
  pointers that decode to two code points).
}
unit Web.Encoding.ChineseDecoders;

{$mode objfpc}
{$H+}

interface

uses
  Web.TextBuffers,
  Web.Encoding.MultiByteDecoder;

type
  TGb18030Decoder = class(TMultiByteDecoder)
  private
    { FLead is gb18030 first. }
    FSecond, FThird: Byte;
  protected
    procedure HandleByte(Value: Byte; Output: TTextBuffer); override;
    function HandleEnd(Output: TTextBuffer): Boolean; override;
  public
    procedure Reset; override;
  end;

  TBig5Decoder = class(TMultiByteDecoder)
  protected
    procedure HandleByte(Value: Byte; Output: TTextBuffer); override;
    function HandleEnd(Output: TTextBuffer): Boolean; override;
  end;

implementation

uses
  Web.Encoding.MultiByteIndexes;

procedure TGb18030Decoder.HandleByte(Value: Byte; Output: TTextBuffer);
var
  Pointer, CodePoint: LongWord;
  Lead, Offset: Byte;
begin
  if FThird <> 0 then
  begin
    if (Value < $30) or (Value > $39) then
    begin
      Restore([FSecond, FThird, Value]);
      FLead := 0;
      FSecond := 0;
      FThird := 0;
      EmitError(Output);
      Exit;
    end;
    CodePoint := Gb18030RangesCodePoint(
      (((LongWord(FLead - $81) * 10 + FSecond - $30) * 126 + FThird - $81) * 10) + Value - $30);
    FLead := 0;
    FSecond := 0;
    FThird := 0;
    if CodePoint = 0 then
      EmitError(Output)
    else
      Output.AppendCodePoint(CodePoint);
    Exit;
  end;
  if FSecond <> 0 then
  begin
    if (Value >= $81) and (Value <= $FE) then
    begin
      FThird := Value;
      Exit;
    end;
    Restore([FSecond, Value]);
    FLead := 0;
    FSecond := 0;
    EmitError(Output);
    Exit;
  end;
  if FLead <> 0 then
  begin
    if (Value >= $30) and (Value <= $39) then
    begin
      FSecond := Value;
      Exit;
    end;
    Lead := FLead;
    FLead := 0;
    if Value < $7F then
      Offset := $40
    else
      Offset := $41;
    CodePoint := 0;
    if ((Value >= $40) and (Value <= $7E)) or ((Value >= $80) and (Value <= $FE)) then
    begin
      Pointer := LongWord(Lead - $81) * 190 + (Value - Offset);
      CodePoint := Gb18030CodePoint(Pointer);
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
  if Value < $80 then
    Output.AppendChar(Chr(Value))
  else if Value = $80 then
    Output.AppendCodePoint($20AC)
  else if Value <= $FE then
    FLead := Value
  else
    EmitError(Output);
end;

function TGb18030Decoder.HandleEnd(Output: TTextBuffer): Boolean;
begin
  if (FLead <> 0) or (FSecond <> 0) or (FThird <> 0) then
  begin
    FLead := 0;
    FSecond := 0;
    FThird := 0;
    EmitError(Output);
  end;
  Result := False;
end;

procedure TGb18030Decoder.Reset;
begin
  inherited Reset;
  FSecond := 0;
  FThird := 0;
end;

procedure TBig5Decoder.HandleByte(Value: Byte; Output: TTextBuffer);
var
  Pointer, CodePoint: LongWord;
  Lead, Offset: Byte;
begin
  if FLead <> 0 then
  begin
    Lead := FLead;
    FLead := 0;
    if Value < $7F then
      Offset := $40
    else
      Offset := $62;
    CodePoint := 0;
    if ((Value >= $40) and (Value <= $7E)) or ((Value >= $A1) and (Value <= $FE)) then
    begin
      Pointer := LongWord(Lead - $81) * 157 + (Value - Offset);
      case Pointer of
        1133, 1135:
          begin
            Output.AppendCodePoint($00CA);
            if Pointer = 1133 then
              Output.AppendCodePoint($0304)
            else
              Output.AppendCodePoint($030C);
            Exit;
          end;
        1164, 1166:
          begin
            Output.AppendCodePoint($00EA);
            if Pointer = 1164 then
              Output.AppendCodePoint($0304)
            else
              Output.AppendCodePoint($030C);
            Exit;
          end;
      end;
      CodePoint := Big5CodePoint(Pointer);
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
  if Value < $80 then
    Output.AppendChar(Chr(Value))
  else if (Value >= $81) and (Value <= $FE) then
    FLead := Value
  else
    EmitError(Output);
end;

function TBig5Decoder.HandleEnd(Output: TTextBuffer): Boolean;
begin
  if FLead <> 0 then
  begin
    FLead := 0;
    EmitError(Output);
  end;
  Result := False;
end;

end.
