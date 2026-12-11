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
  The Encoding Standard's EUC-KR decoder (index EUC-KR: KS X 1001 and
  the Unified Hangul Code extension windows-949 has).
}
unit Web.Encoding.KoreanDecoder;

{$mode objfpc}
{$H+}

interface

uses
  Web.TextBuffers,
  Web.Encoding.MultiByteDecoder;

type
  TEucKrDecoder = class(TMultiByteDecoder)
  protected
    procedure HandleByte(Value: Byte; Output: TTextBuffer); override;
    function HandleEnd(Output: TTextBuffer): Boolean; override;
  end;

implementation

uses
  Web.Encoding.MultiByteIndexes;

procedure TEucKrDecoder.HandleByte(Value: Byte; Output: TTextBuffer);
var
  Lead: Byte;
  CodePoint: LongWord;
begin
  if FLead <> 0 then
  begin
    Lead := FLead;
    FLead := 0;
    CodePoint := 0;
    if (Value >= $41) and (Value <= $FE) then
      CodePoint := EucKrCodePoint(LongWord(Lead - $81) * 190 + (Value - $41));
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

function TEucKrDecoder.HandleEnd(Output: TTextBuffer): Boolean;
begin
  if FLead <> 0 then
  begin
    FLead := 0;
    EmitError(Output);
  end;
  Result := False;
end;

end.
