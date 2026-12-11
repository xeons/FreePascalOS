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
  The file structure of a written PDF (ISO 32000-1, 7.5): indirect
  objects numbered from 1, each kept as its written text until the file
  is put together, then the header, the objects in order, a
  cross-reference table of 20-byte entries and the trailer.

  An object may be reserved first (its number is needed in other
  objects, a font's or a page's) and given its text later; one never
  given any is written as null. Streams are deflated (FlateDecode,
  through libcompression) unless asked not to be, or when deflating
  would not make them smaller.
}
unit Pdf.WriterFile;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  SysUtils;

type
  TPdfFileBuilder = class
  private
    FBodies: array of RawByteString;
    FCount: LongInt;
  public
    { A new object number, its text still to come. }
    function ReserveObject: LongInt;
    { The text of object Number (a dictionary, an array, a number...). }
    procedure SetObject(Number: LongInt; const Body: RawByteString);
    { A stream object: Entries are the dictionary's own entries without
      << >>, /Length and /Filter added here. }
    procedure SetStream(Number: LongInt; const Entries: RawByteString; const Data: RawByteString;
      Compress: Boolean = True);
    function AddObject(const Body: RawByteString): LongInt;
    function AddStream(const Entries: RawByteString; const Data: RawByteString; Compress: Boolean = True): LongInt;
    { The whole file, with Root as the catalog and Info as the document
      information dictionary (0: none); Identifier is the file's ID (16
      bytes, written twice). }
    procedure WriteTo(Output: TStream; Root, Info: LongInt; const Identifier: RawByteString);
    property Count: LongInt read FCount;
  end;

{ "n 0 R". }
function PdfReference(Number: LongInt): string;
{ Data deflated in the zlib format (what FlateDecode reads). }
function DeflateBytes(const Data: RawByteString): RawByteString;

implementation

uses
  Compression.Buffers,
  Pdf.WriterSyntax;

function PdfReference(Number: LongInt): string;
begin
  Result := IntToStr(Number) + ' 0 R';
end;

function DeflateBytes(const Data: RawByteString): RawByteString;
var
  Input, Output: TBytes;
begin
  Input := nil;
  SetLength(Input, Length(Data));
  if Length(Data) > 0 then
    Move(Data[1], Input[0], Length(Data));
  Output := CompressZlib(Input);
  Result := '';
  SetLength(Result, Length(Output));
  if Length(Output) > 0 then
    Move(Output[0], Result[1], Length(Output));
end;

function TPdfFileBuilder.ReserveObject: LongInt;
begin
  if FCount >= Length(FBodies) then
    SetLength(FBodies, FCount * 2 + 16);
  FBodies[FCount] := '';
  Inc(FCount);
  Result := FCount;
end;

procedure TPdfFileBuilder.SetObject(Number: LongInt; const Body: RawByteString);
begin
  if (Number >= 1) and (Number <= FCount) then
    FBodies[Number - 1] := Body;
end;

procedure TPdfFileBuilder.SetStream(Number: LongInt; const Entries: RawByteString; const Data: RawByteString;
  Compress: Boolean);
var
  Deflated: RawByteString;
  Filter: string;
begin
  Filter := '';
  Deflated := Data;
  if Compress and (Length(Data) > 64) then
  begin
    Deflated := DeflateBytes(Data);
    if (Deflated <> '') and (Length(Deflated) < Length(Data)) then
      Filter := '/Filter /FlateDecode '
    else
      Deflated := Data;
  end;
  SetObject(Number, '<< ' + Entries + ' ' + Filter + '/Length ' + IntToStr(Length(Deflated)) + ' >>'#10'stream'#10 +
    Deflated + #10'endstream');
end;

function TPdfFileBuilder.AddObject(const Body: RawByteString): LongInt;
begin
  Result := ReserveObject;
  SetObject(Result, Body);
end;

function TPdfFileBuilder.AddStream(const Entries: RawByteString; const Data: RawByteString;
  Compress: Boolean): LongInt;
begin
  Result := ReserveObject;
  SetStream(Result, Entries, Data, Compress);
end;

procedure WriteText(Output: TStream; const Text: RawByteString);
begin
  if Text <> '' then
    Output.WriteBuffer(Text[1], Length(Text));
end;

procedure TPdfFileBuilder.WriteTo(Output: TStream; Root, Info: LongInt; const Identifier: RawByteString);
var
  Start, CrossReferenceAt: Int64;
  Offsets: array of Int64;
  Index: LongInt;
  Trailer: string;
begin
  Start := Output.Position;
  Offsets := nil;
  SetLength(Offsets, FCount);
  { The binary comment marks the file as binary for transfer programs. }
  WriteText(Output, '%PDF-1.7'#10'%'#$E2#$E3#$CF#$D3#10);
  for Index := 0 to FCount - 1 do
  begin
    Offsets[Index] := Output.Position - Start;
    WriteText(Output, IntToStr(Index + 1) + ' 0 obj'#10);
    if FBodies[Index] = '' then
      WriteText(Output, 'null')
    else
      WriteText(Output, FBodies[Index]);
    WriteText(Output, #10'endobj'#10);
  end;
  CrossReferenceAt := Output.Position - Start;
  WriteText(Output, 'xref'#10'0 ' + IntToStr(FCount + 1) + #10'0000000000 65535 f'#13#10);
  for Index := 0 to FCount - 1 do
    WriteText(Output, Format('%.10d 00000 n'#13#10, [Offsets[Index]]));
  Trailer := 'trailer'#10'<< /Size ' + IntToStr(FCount + 1) + ' /Root ' + PdfReference(Root);
  if Info > 0 then
    Trailer := Trailer + ' /Info ' + PdfReference(Info);
  if Identifier <> '' then
    Trailer := Trailer + ' /ID [' + PdfHexString(Identifier) + ' ' + PdfHexString(Identifier) + ']';
  WriteText(Output, Trailer + ' >>'#10'startxref'#10 + IntToStr(CrossReferenceAt) + #10'%%EOF'#10);
end;

end.
