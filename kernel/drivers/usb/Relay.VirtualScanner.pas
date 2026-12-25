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
}
{
  The virtual printer's scanner (Relay.VirtualPrinter): eSCL (Mopria
  eSCL 2.x) over the same IPP over USB pipe, as a multifunction
  printer has it. A flatbed of 8.5 x 11.69 inches (in 300ths of an
  inch, as eSCL counts), RGB24 and Grayscale8 at 75, 150 and 300 dpi,
  pages as JPEG; ScannerCapabilities, ScannerStatus, ScanJobs (POST:
  201 Created and the job's Location), the job's NextDocument (one
  page: a 64 x 48 JPEG drawn for the test, then 404, as a scanner whose
  flatbed is done), DELETE of a job.
}
unit Relay.VirtualScanner;

{$mode objfpc}
{$pointermath on}

interface

type
  TVirtualScanAnswer = record
    Status: LongInt;
    Reason, ContentType, Location: PChar;
    { The content's bytes, written at the Output given. }
    Length: LongWord;
  end;

{ The eSCL answer to Method Path (Body: the request's content); False
  if Path is no eSCL one. }
function AnswerVirtualScanner(Method, Path: PChar; Body: PByte; BodyLength: QWord; Output: PByte; Capacity: LongWord;
  out Answer: TVirtualScanAnswer): Boolean;

implementation

uses
  Runtime.Memory;

const
  ScannedPage: array[0..1379 - 1] of Byte = (
    $FF, $D8, $FF, $E0, $00, $10, $4A, $46, $49, $46, $00, $01, $01, $00, $00, $01,
    $00, $01, $00, $00, $FF, $DB, $00, $43, $00, $0D, $09, $0A, $0B, $0A, $08, $0D,
    $0B, $0A, $0B, $0E, $0E, $0D, $0F, $13, $20, $15, $13, $12, $12, $13, $27, $1C,
    $1E, $17, $20, $2E, $29, $31, $30, $2E, $29, $2D, $2C, $33, $3A, $4A, $3E, $33,
    $36, $46, $37, $2C, $2D, $40, $57, $41, $46, $4C, $4E, $52, $53, $52, $32, $3E,
    $5A, $61, $5A, $50, $60, $4A, $51, $52, $4F, $FF, $DB, $00, $43, $01, $0E, $0E,
    $0E, $13, $11, $13, $26, $15, $15, $26, $4F, $35, $2D, $35, $4F, $4F, $4F, $4F,
    $4F, $4F, $4F, $4F, $4F, $4F, $4F, $4F, $4F, $4F, $4F, $4F, $4F, $4F, $4F, $4F,
    $4F, $4F, $4F, $4F, $4F, $4F, $4F, $4F, $4F, $4F, $4F, $4F, $4F, $4F, $4F, $4F,
    $4F, $4F, $4F, $4F, $4F, $4F, $4F, $4F, $4F, $4F, $4F, $4F, $4F, $4F, $FF, $C0,
    $00, $11, $08, $00, $30, $00, $40, $03, $01, $22, $00, $02, $11, $01, $03, $11,
    $01, $FF, $C4, $00, $1F, $00, $00, $01, $05, $01, $01, $01, $01, $01, $01, $00,
    $00, $00, $00, $00, $00, $00, $00, $01, $02, $03, $04, $05, $06, $07, $08, $09,
    $0A, $0B, $FF, $C4, $00, $B5, $10, $00, $02, $01, $03, $03, $02, $04, $03, $05,
    $05, $04, $04, $00, $00, $01, $7D, $01, $02, $03, $00, $04, $11, $05, $12, $21,
    $31, $41, $06, $13, $51, $61, $07, $22, $71, $14, $32, $81, $91, $A1, $08, $23,
    $42, $B1, $C1, $15, $52, $D1, $F0, $24, $33, $62, $72, $82, $09, $0A, $16, $17,
    $18, $19, $1A, $25, $26, $27, $28, $29, $2A, $34, $35, $36, $37, $38, $39, $3A,
    $43, $44, $45, $46, $47, $48, $49, $4A, $53, $54, $55, $56, $57, $58, $59, $5A,
    $63, $64, $65, $66, $67, $68, $69, $6A, $73, $74, $75, $76, $77, $78, $79, $7A,
    $83, $84, $85, $86, $87, $88, $89, $8A, $92, $93, $94, $95, $96, $97, $98, $99,
    $9A, $A2, $A3, $A4, $A5, $A6, $A7, $A8, $A9, $AA, $B2, $B3, $B4, $B5, $B6, $B7,
    $B8, $B9, $BA, $C2, $C3, $C4, $C5, $C6, $C7, $C8, $C9, $CA, $D2, $D3, $D4, $D5,
    $D6, $D7, $D8, $D9, $DA, $E1, $E2, $E3, $E4, $E5, $E6, $E7, $E8, $E9, $EA, $F1,
    $F2, $F3, $F4, $F5, $F6, $F7, $F8, $F9, $FA, $FF, $C4, $00, $1F, $01, $00, $03,
    $01, $01, $01, $01, $01, $01, $01, $01, $01, $00, $00, $00, $00, $00, $00, $01,
    $02, $03, $04, $05, $06, $07, $08, $09, $0A, $0B, $FF, $C4, $00, $B5, $11, $00,
    $02, $01, $02, $04, $04, $03, $04, $07, $05, $04, $04, $00, $01, $02, $77, $00,
    $01, $02, $03, $11, $04, $05, $21, $31, $06, $12, $41, $51, $07, $61, $71, $13,
    $22, $32, $81, $08, $14, $42, $91, $A1, $B1, $C1, $09, $23, $33, $52, $F0, $15,
    $62, $72, $D1, $0A, $16, $24, $34, $E1, $25, $F1, $17, $18, $19, $1A, $26, $27,
    $28, $29, $2A, $35, $36, $37, $38, $39, $3A, $43, $44, $45, $46, $47, $48, $49,
    $4A, $53, $54, $55, $56, $57, $58, $59, $5A, $63, $64, $65, $66, $67, $68, $69,
    $6A, $73, $74, $75, $76, $77, $78, $79, $7A, $82, $83, $84, $85, $86, $87, $88,
    $89, $8A, $92, $93, $94, $95, $96, $97, $98, $99, $9A, $A2, $A3, $A4, $A5, $A6,
    $A7, $A8, $A9, $AA, $B2, $B3, $B4, $B5, $B6, $B7, $B8, $B9, $BA, $C2, $C3, $C4,
    $C5, $C6, $C7, $C8, $C9, $CA, $D2, $D3, $D4, $D5, $D6, $D7, $D8, $D9, $DA, $E2,
    $E3, $E4, $E5, $E6, $E7, $E8, $E9, $EA, $F2, $F3, $F4, $F5, $F6, $F7, $F8, $F9,
    $FA, $FF, $DA, $00, $0C, $03, $01, $00, $02, $11, $03, $11, $00, $3F, $00, $EF,
    $75, $0B, $EB, $B8, $75, $0B, $6B, $2B, $1B, $48, $27, $92, $68, $A4, $94, $99,
    $A7, $31, $05, $08, $50, $76, $46, $C9, $3E, $60, $F4, $E9, $4D, $F3, $F5, $EF,
    $FA, $06, $E9, $BF, $F8, $30, $93, $FF, $00, $8C, $D1, $71, $FF, $00, $23, $55,
    $87, $FD, $79, $5C, $FF, $00, $E8, $70, $57, $2D, $E2, $5F, $10, $EA, $D6, $3A,
    $F5, $CD, $B5, $AD, $DF, $97, $0A, $6D, $DA, $BE, $5A, $1C, $65, $41, $3C, $91,
    $EA, $6A, $67, $35, $15, $76, $6F, $87, $C3, $CA, $BC, $B9, $62, $75, $3E, $7E,
    $BD, $FF, $00, $40, $DD, $37, $FF, $00, $06, $12, $7F, $F1, $9A, $3C, $FD, $7B,
    $FE, $81, $BA, $6F, $FE, $0C, $24, $FF, $00, $E3, $35, $C1, $7F, $C2, $5B, $AE,
    $FF, $00, $CF, $F7, $FE, $41, $4F, $FE, $26, $AD, $69, $7E, $27, $D6, $AE, $35,
    $5B, $38, $26, $BC, $DD, $1C, $93, $A2, $30, $F2, $90, $64, $16, $00, $F6, $AC,
    $D5, $68, $B3, $AA, $59, $65, $54, $AF, $75, $F8, $FF, $00, $91, $D9, $F9, $FA,
    $F7, $FD, $03, $74, $DF, $FC, $18, $49, $FF, $00, $C6, $68, $F3, $F5, $EF, $FA,
    $06, $E9, $BF, $F8, $30, $93, $FF, $00, $8C, $D6, $9D, $15, $B1, $E7, $19, $9E,
    $7E, $BD, $FF, $00, $40, $DD, $37, $FF, $00, $06, $12, $7F, $F1, $9A, $76, $9F,
    $7D, $77, $36, $A1, $73, $65, $7D, $69, $04, $12, $43, $14, $72, $83, $0C, $E6,
    $50, $C1, $CB, $8E, $E8, $B8, $23, $CB, $3E, $BD, $6B, $46, $B3, $2D, $FF, $00,
    $E4, $6A, $BF, $FF, $00, $AF, $2B, $6F, $FD, $0E, $7A, $00, $2E, $3F, $E4, $6A,
    $B0, $FF, $00, $AF, $2B, $9F, $FD, $0E, $0A, $C0, $D7, $FC, $27, $A8, $6A, $7A,
    $CD, $C5, $E4, $13, $5B, $2C, $72, $6D, $C0, $76, $60, $78, $50, $3B, $03, $E9,
    $5B, $F7, $1F, $F2, $35, $58, $7F, $D7, $95, $CF, $FE, $87, $05, $49, $2E, $B5,
    $A5, $41, $71, $2D, $BD, $C6, $A3, $6B, $0C, $D1, $10, $AE, $92, $CA, $10, $8C,
    $80, $47, $5E, $A3, $04, $72, $29, $3A, $7C, $FA, $58, $DA, $8D, $79, $51, $97,
    $34, $0E, $2F, $FE, $10, $5D, $57, $FE, $7E, $2C, $FF, $00, $EF, $B6, $FF, $00,
    $E2, $6A, $CE, $9D, $E0, $CD, $4A, $D7, $52, $B5, $B9, $92, $7B, $42, $90, $CC,
    $8E, $C1, $5D, $B2, $40, $20, $F1, $F2, $D7, $75, $45, $67, $EC, $62, $74, $3C,
    $C6, $BB, $56, $76, $0A, $28, $A2, $B5, $38, $42, $B3, $2D, $FF, $00, $E4, $6A,
    $BF, $FF, $00, $AF, $2B, $6F, $FD, $0E, $7A, $D3, $AC, $CB, $7F, $F9, $1A, $AF,
    $FF, $00, $EB, $CA, $DB, $FF, $00, $43, $9E, $80, $0B, $8F, $F9, $1A, $AC, $3F,
    $EB, $CA, $E7, $FF, $00, $43, $82, $B4, $EB, $3B, $50, $B1, $BB, $9B, $50, $B6,
    $BD, $B1, $BB, $82, $09, $21, $8A, $48, $88, $9A, $03, $28, $60, $E5, $0F, $67,
    $5C, $11, $E5, $8F, $5E, $B4, $DF, $23, $5E, $FF, $00, $A0, $96, $9B, $FF, $00,
    $82, $F9, $3F, $F8, $F5, $00, $0D, $E1, $FD, $1C, $B2, $3C, $7A, $7C, $36, $F2,
    $21, $DC, $B2, $5B, $0F, $21, $C7, $04, $7D, $E4, $C1, $C6, $09, $E3, $34, $EF,
    $EC, $B7, $8F, $8B, $5D, $4F, $50, $81, $3A, $95, $F3, $16, $5C, $9F, $5C, $CA,
    $AC, $DF, $86, $71, $ED, $D6, $9B, $E4, $6B, $DF, $F4, $12, $D3, $7F, $F0, $5F,
    $27, $FF, $00, $1E, $A3, $C8, $D7, $BF, $E8, $25, $A6, $FF, $00, $E0, $BE, $4F,
    $FE, $3D, $57, $ED, $25, $D5, $85, $82, $38, $B5, $B8, $23, $5D, $D7, $76, $37,
    $85, $00, $05, $5A, $06, $84, $C9, $EE, $58, $33, $00, $7B, $F0, $BE, $DC, $76,
    $05, $F6, $A9, $1C, $8C, $97, $1A, $33, $48, $30, $0A, $BD, $A5, $CA, $38, $EF,
    $90, $77, $EC, $20, $F4, $E8, $0F, $5A, $3C, $8D, $7B, $FE, $82, $5A, $6F, $FE,
    $0B, $E4, $FF, $00, $E3, $D4, $79, $1A, $F7, $FD, $04, $B4, $DF, $FC, $17, $C9,
    $FF, $00, $C7, $A8, $E7, $EE, $BF, $AF, $90, $0E, $1A, $CD, $A8, $74, $49, $A2,
    $BC, $85, $D9, $D6, $3C, $49, $6B, $20, $55, $76, $21, $40, $2E, $17, $6F, $52,
    $06, $41, $23, $D0, $D3, $6D, $FF, $00, $E4, $6A, $BF, $FF, $00, $AF, $2B, $6F,
    $FD, $0E, $7A, $3C, $8D, $7B, $FE, $82, $5A, $6F, $FE, $0B, $E4, $FF, $00, $E3,
    $D4, $ED, $3E, $C6, $EE, $1D, $42, $E6, $F6, $FA, $EE, $09, $E4, $9A, $28, $E2,
    $02, $18, $0C, $41, $42, $17, $3D, $DD, $B2, $4F, $98, $7D, $3A, $54, $BB, $74,
    $03, $FF, $D9);

  Capabilities: PChar =
    '<?xml version="1.0" encoding="UTF-8"?>'#10 +
    '<scan:ScannerCapabilities xmlns:scan="http://schemas.hp.com/imaging/escl/2011/05/03" ' +
    'xmlns:pwg="http://www.pwg.org/schemas/2010/12/sm">'#10 +
    '<pwg:Version>2.63</pwg:Version><pwg:MakeAndModel>FreePascalOS Virtual Scanner</pwg:MakeAndModel>' +
    '<pwg:SerialNumber>VP0001</pwg:SerialNumber>'#10 +
    '<scan:Platen><scan:PlatenInputCaps><scan:MinWidth>16</scan:MinWidth><scan:MaxWidth>2550</scan:MaxWidth>' +
    '<scan:MinHeight>16</scan:MinHeight><scan:MaxHeight>3508</scan:MaxHeight>'#10 +
    '<scan:SettingProfiles><scan:SettingProfile><scan:ColorModes><scan:ColorMode>RGB24</scan:ColorMode>' +
    '<scan:ColorMode>Grayscale8</scan:ColorMode></scan:ColorModes>'#10 +
    '<scan:DocumentFormats><pwg:DocumentFormat>image/jpeg</pwg:DocumentFormat>' +
    '<scan:DocumentFormatExt>image/jpeg</scan:DocumentFormatExt></scan:DocumentFormats>'#10 +
    '<scan:SupportedResolutions><scan:DiscreteResolutions>' +
    '<scan:DiscreteResolution><scan:XResolution>75</scan:XResolution><scan:YResolution>75</scan:YResolution></scan:DiscreteResolution>' +
    '<scan:DiscreteResolution><scan:XResolution>150</scan:XResolution><scan:YResolution>150</scan:YResolution></scan:DiscreteResolution>' +
    '<scan:DiscreteResolution><scan:XResolution>300</scan:XResolution><scan:YResolution>300</scan:YResolution></scan:DiscreteResolution>' +
    '</scan:DiscreteResolutions></scan:SupportedResolutions>'#10 +
    '</scan:SettingProfile></scan:SettingProfiles></scan:PlatenInputCaps></scan:Platen>'#10 +
    '</scan:ScannerCapabilities>'#10;

  StatusIdle: PChar =
    '<?xml version="1.0" encoding="UTF-8"?>'#10 +
    '<scan:ScannerStatus xmlns:scan="http://schemas.hp.com/imaging/escl/2011/05/03" ' +
    'xmlns:pwg="http://www.pwg.org/schemas/2010/12/sm"><pwg:Version>2.63</pwg:Version>' +
    '<pwg:State>Idle</pwg:State></scan:ScannerStatus>'#10;

var
  JobNumber: LongWord;
  PagesLeft: LongInt;
  JobLocation: array[0..63] of Char;

function TextLength(Text: PChar): LongWord;
begin
  Result := 0;
  while Text[Result] <> #0 do
    Inc(Result);
end;

function StartsWith(Text, Prefix: PChar): Boolean;
var
  Index: LongWord;
begin
  Index := 0;
  while (Prefix[Index] <> #0) and (Text[Index] = Prefix[Index]) do
    Inc(Index);
  Result := Prefix[Index] = #0;
end;

function Same(Text, Other: PChar): Boolean;
begin
  Result := StartsWith(Text, Other) and (Text[TextLength(Other)] = #0);
end;

procedure Give(Output: PByte; Capacity: LongWord; Data: Pointer; Count: LongWord; var Answer: TVirtualScanAnswer);
begin
  if Count > Capacity then
    Count := Capacity;
  CopyMemory(Output, Data, Count);
  Answer.Length := Count;
end;

{ /eSCL/ScanJobs/<JobNumber> }
procedure MakeLocation;
var
  Prefix: PChar;
  Index, Count: LongWord;
  Digits: array[0..11] of Char;
  Value: LongWord;
begin
  Prefix := '/eSCL/ScanJobs/';
  Index := 0;
  while Prefix[Index] <> #0 do
  begin
    JobLocation[Index] := Prefix[Index];
    Inc(Index);
  end;
  Value := JobNumber;
  Count := 0;
  repeat
    Digits[Count] := Char(Ord('0') + Value mod 10);
    Value := Value div 10;
    Inc(Count);
  until Value = 0;
  while Count > 0 do
  begin
    Dec(Count);
    JobLocation[Index] := Digits[Count];
    Inc(Index);
  end;
  JobLocation[Index] := #0;
end;

function AnswerVirtualScanner(Method, Path: PChar; Body: PByte; BodyLength: QWord; Output: PByte; Capacity: LongWord;
  out Answer: TVirtualScanAnswer): Boolean;
begin
  FillMemory(@Answer, SizeOf(Answer), 0);
  Result := StartsWith(Path, '/eSCL/');
  if not Result then
    Exit;
  Answer.Status := 200;
  Answer.Reason := 'OK';
  Answer.ContentType := 'text/xml';
  if Same(Method, 'GET') and Same(Path, '/eSCL/ScannerCapabilities') then
    Give(Output, Capacity, Capabilities, TextLength(Capabilities), Answer)
  else if Same(Method, 'GET') and Same(Path, '/eSCL/ScannerStatus') then
    Give(Output, Capacity, StatusIdle, TextLength(StatusIdle), Answer)
  else if Same(Method, 'POST') and Same(Path, '/eSCL/ScanJobs') then
  begin
    Inc(JobNumber);
    PagesLeft := 1;
    MakeLocation;
    Answer.Status := 201;
    Answer.Reason := 'Created';
    Answer.ContentType := nil;
    Answer.Location := @JobLocation[0];
  end
  else if Same(Method, 'GET') and (JobNumber > 0) and StartsWith(Path, @JobLocation[0]) and
          Same(Path + TextLength(@JobLocation[0]), '/NextDocument') then
  begin
    if PagesLeft > 0 then
    begin
      Dec(PagesLeft);
      Answer.ContentType := 'image/jpeg';
      Give(Output, Capacity, @ScannedPage[0], SizeOf(ScannedPage), Answer);
    end
    else
    begin
      Answer.Status := 404;
      Answer.Reason := 'Not Found';
      Answer.ContentType := nil;
    end;
  end
  else if Same(Method, 'DELETE') and (JobNumber > 0) and Same(Path, @JobLocation[0]) then
  begin
    PagesLeft := 0;
    Answer.ContentType := nil;
  end
  else
  begin
    Answer.Status := 404;
    Answer.Reason := 'Not Found';
    Answer.ContentType := nil;
  end;
end;

end.
