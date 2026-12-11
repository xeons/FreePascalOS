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
  libpdf's parser checks: the lexer's tokens, objects, cross-reference
  tables and streams, incremental updates, repair of broken files,
  object streams, linearized files, every filter (streams carrying
  /Expected, the bytes they must decode to) and decryption of RC4 and
  AES files with user, owner and wrong passwords.
}
unit PdfTest.Parser;

{$mode objfpc}
{$H+}

interface

procedure RunParserChecks(const FilesFolder: string);

implementation

uses
  SysUtils,
  Classes,
  TestChecks,
  Pdf.Objects,
  Pdf.Lexer,
  Pdf.Parser,
  Pdf.Document,
  Pdf.TextStrings;

function ParseText(const Text: RawByteString): TPdfObject;
var
  Parser: TPdfParser;
begin
  StartParser(Parser, PByte(PAnsiChar(Text)), Length(Text), 0);
  Result := ParseObject(Parser);
end;

procedure CheckLexer;
var
  Value: TPdfObject;
begin
  Value := ParseText('(a\(b\)c\\\101\n(nested)) ');
  Check((Value <> nil) and (Value.Kind = PdfString) and (Value.Text = 'a(b)c\A'#10'(nested)'), 'literal string escapes');
  Value.Free;
  Value := ParseText('<48 65 6c6C 6>');
  Check((Value <> nil) and (Value.Text = 'Hell`'), 'hex string with odd digit');
  Value.Free;
  Value := ParseText('/A#20B');
  Check((Value <> nil) and Value.IsName('A B'), 'name escape');
  Value.Free;
  Value := ParseText('[1 -2.5 .5 4. --3 true null /N 7 0 R]');
  Check((Value <> nil) and (Value.Kind = PdfArray) and (Value.Count = 9), 'array items');
  if (Value <> nil) and (Value.Count = 9) then
  begin
    Check(Value[0].IsInteger and (Value[0].NumberValue = 1), 'integer');
    Check(Value[1].NumberValue = -2.5, 'negative real');
    Check(Value[2].NumberValue = 0.5, 'real without leading digit');
    Check(Value[3].NumberValue = 4, 'real with trailing point');
    Check(Value[4].NumberValue = 3, 'double minus');
    Check(Value[5].Kind = PdfBoolean, 'boolean');
    Check((Value[8].Kind = PdfReference) and (Value[8].ReferenceNumber = 7), 'reference');
  end;
  Value.Free;
  Value := ParseText('<< /Type /Page /Kids [1 0 R] /Null null /Sub << /A 1 >> >>');
  Check((Value <> nil) and Value.IsDictionaryLike and (Value.Find('Null') = nil) and (Value.Count = 3),
    'dictionary drops null entries');
  Value.Free;
  Value := ParseText(StringOfChar('[', 5000) + StringOfChar(']', 5000));
  Check(Value <> nil, 'deep nesting is bounded');
  Value.Free;
  Value := ParseText('(unterminated');
  Check((Value <> nil) and (Value.Text = 'unterminated'), 'string running off the end');
  Value.Free;
end;

function OpenDocument(const Path: string; out Document: TPdfDocument): TPdfOpenResult;
begin
  Document := TPdfDocument.Create;
  Result := Document.OpenFile(Path);
end;

procedure CheckBasic(const Folder, Name: string; ExpectedPages: LongInt);
var
  Document: TPdfDocument;
  OpenResult: TPdfOpenResult;
  Content: TBytes;
  Page: TPdfPage;
begin
  OpenResult := OpenDocument(Folder + Name, Document);
  try
    Check(OpenResult = OpenSucceeded, Name + ' opens');
    Check(Document.PageCount = ExpectedPages, Name + ' page count');
    if Document.PageCount > 0 then
    begin
      Page := Document.Pages[0];
      Check((Page.MediaBox.Right = 200) and (Page.MediaBox.Top = 200), Name + ' inherited MediaBox');
      Content := Document.StreamData(Document.Get(Page.Dictionary, 'Contents'));
      Check((Length(Content) >= 10) and (Content[0] = Ord('0')), Name + ' content stream');
    end;
    if Document.Info <> nil then
      Check(PdfTextString(Document.GetString(Document.Info, 'Title')) = 'Test Document', Name + ' title');
  finally
    Document.Free;
  end;
end;

procedure CheckIncremental(const Folder: string);
var
  Document: TPdfDocument;
  Content: TBytes;
  Text: string;
begin
  OpenDocument(Folder + 'incremental.pdf', Document);
  try
    Check(Document.PageCount = 2, 'incremental update pages');
    if Document.PageCount = 2 then
    begin
      Content := Document.StreamData(Document.Get(Document.Pages[0].Dictionary, 'Contents'));
      SetString(Text, PAnsiChar(PByte(Content)), Length(Content));
      Check(Pos('0 1 0 rg', Text) = 1, 'incremental update replaces the object');
    end;
    Check(PdfTextString(Document.GetString(Document.Info, 'Author')) = #$C3#$84'nna', 'UTF-16 text string');
  finally
    Document.Free;
  end;
end;

procedure CheckFilters(const Folder, Name: string);
var
  Document: TPdfDocument;
  Streams, Stream: TPdfObject;
  Index: LongInt;
  Decoded: TBytes;
  Expected: RawByteString;
  Matching: Boolean;
begin
  OpenDocument(Folder + Name, Document);
  try
    Streams := Document.GetArray(Document.Catalog, 'TestStreams');
    Check((Streams <> nil) and (Streams.Count = 14), Name + ' has its test streams');
    if Streams = nil then
      Exit;
    for Index := 0 to Streams.Count - 1 do
    begin
      Stream := Document.ArrayItem(Streams, Index);
      if Stream = nil then
      begin
        Check(False, Name + ' stream ' + IntToStr(Index) + ' resolves');
        Continue;
      end;
      Expected := Document.GetString(Stream, 'Expected');
      Decoded := Document.StreamData(Stream);
      Matching := (Length(Decoded) = Length(Expected)) and ((Length(Expected) = 0) or
        (CompareByte(Decoded[0], Expected[1], Length(Expected)) = 0));
      Check(Matching, Name + ' stream ' + IntToStr(Index) + ' (' + Document.GetName(Stream, 'Filter') +
        ') decodes: ' + IntToStr(Length(Decoded)) + ' of ' + IntToStr(Length(Expected)));
      if not Matching and (Length(Decoded) >= 64) and (Length(Expected) >= 64) then
        WriteLn('  got ', BytesToHex(@Decoded[0], 64), LineEnding, '  want ', BytesToHex(@Expected[1], 64));
    end;
  finally
    Document.Free;
  end;
end;

type
  TPasswordSupplier = class
    Passwords: array of string;
    function Supply(Attempt: LongInt; out Password: string): Boolean;
  end;

function TPasswordSupplier.Supply(Attempt: LongInt; out Password: string): Boolean;
begin
  Result := Attempt <= Length(Passwords);
  if Result then
    Password := Passwords[Attempt - 1];
end;

procedure CheckEncrypted(const Folder, Name: string);
var
  Document: TPdfDocument;
  Supplier: TPasswordSupplier;
begin
  { No password: it asks. }
  OpenDocument(Folder + Name, Document);
  Check(Document.OpenResult = OpenNeedsPassword, Name + ' needs a password');
  Check(not Document.Authenticate('wrong'), Name + ' refuses a wrong password');
  Check(Document.Authenticate('user'), Name + ' takes the user password');
  Check((Document.PageCount = 2) and (Document.Info <> nil) and
    (PdfTextString(Document.GetString(Document.Info, 'Title')) = 'Test Document'), Name + ' decrypts strings');
  if Document.PageCount > 0 then
    Check(Length(Document.StreamData(Document.Get(Document.Pages[0].Dictionary, 'Contents'))) > 10,
      Name + ' decrypts streams');
  Document.Free;
  { The owner password through the prompt hook, after a wrong one. }
  Supplier := TPasswordSupplier.Create;
  Supplier.Passwords := ['nope', 'owner'];
  Document := TPdfDocument.Create;
  Document.OnPassword := @Supplier.Supply;
  Check(Document.OpenFile(Folder + Name) = OpenSucceeded, Name + ' opens with the owner password');
  Check((Document.Security <> nil) and Document.Security.OwnerAuthenticated, Name + ' knows it was the owner');
  Document.Free;
  Supplier.Free;
end;

procedure CheckEmptyUserPassword(const Folder: string);
var
  Document: TPdfDocument;
begin
  OpenDocument(Folder + 'encrypted-empty-user.pdf', Document);
  Check(Document.OpenResult = OpenSucceeded, 'empty user password opens without asking');
  Check(PdfTextString(Document.GetString(Document.Info, 'Title')) = 'Test Document', 'AES-256 strings');
  Document.Free;
end;

procedure RunParserChecks(const FilesFolder: string);
var
  Folder: string;
begin
  Folder := IncludeTrailingPathDelimiter(FilesFolder);
  CheckLexer;
  CheckBasic(Folder, 'basic.pdf', 2);
  CheckBasic(Folder, 'broken-offsets.pdf', 2);
  CheckBasic(Folder, 'no-xref.pdf', 2);
  CheckBasic(Folder, 'object-streams.pdf', 2);
  CheckBasic(Folder, 'linearized.pdf', 2);
  CheckIncremental(Folder);
  CheckFilters(Folder, 'filters.pdf');
  CheckFilters(Folder, 'encrypted-filters.pdf');
  CheckEncrypted(Folder, 'encrypted-rc4-40.pdf');
  CheckEncrypted(Folder, 'encrypted-rc4-128.pdf');
  CheckEncrypted(Folder, 'encrypted-aes-128.pdf');
  CheckEncrypted(Folder, 'encrypted-aes-256.pdf');
  CheckEmptyUserPassword(Folder);
end;

end.
