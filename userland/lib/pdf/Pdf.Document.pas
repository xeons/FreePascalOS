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
  A PDF document: the file's bytes, its cross-reference, its objects
  (read when first asked for and kept), decryption, and the pages.

  Opening reads the cross-reference (Pdf.CrossReference) and the
  catalog; if either is broken the cross-reference is rebuilt by
  scanning the file, and if a reference later leads to the wrong object
  it is rebuilt then (once). An encrypted file is tried with the empty
  user password, then with the passwords OnPassword gives; without one
  that works the document is OpenNeedsPassword and Authenticate may be
  called later.

  Objects are resolved under a lock, so a rendering thread and the
  interface may share a document. Objects never change once read and
  stay until the document is freed (pointers to them stay valid); after
  authentication the cache starts again so that strings read before are
  read decrypted, the old objects kept aside until the end.

  Indirect references are followed at most MaximumReferenceChain deep,
  and an object whose reading leads back to itself (a /Length pointing
  at its own stream) resolves to nothing.
}
unit Pdf.Document;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  SysUtils,
  Classes,
  Pdf.Objects,
  Pdf.CrossReference,
  Pdf.Security,
  Pdf.Filters,
  Pdf.Geometry;

const
  MaximumReferenceChain = 16;
  MaximumPages = 1000000;

type
  TPdfOpenResult = (OpenSucceeded, OpenNeedsPassword, OpenFailed, OpenUnsupportedEncryption);

  { Asked for a password; False to give up. Attempt counts from 1. }
  TPdfPasswordEvent = function(Attempt: LongInt; out Password: string): Boolean of object;

  TPdfPage = class
  public
    Dictionary: TPdfObject;
    ObjectNumber: LongInt;
    MediaBox: TPdfRectangle;
    CropBox: TPdfRectangle;
    { 0, 90, 180 or 270, clockwise. }
    Rotation: LongInt;
    Resources: TPdfObject;
    UserUnit: Double;
  end;

  TPdfDocument = class
  private
    FData: TBytes;
    FCrossReference: TCrossReference;
    FCache: array of TPdfObject;
    FResolving: array of Boolean;
    FObjectStreams: TList;
    FRetired: TList;
    FLock: TRTLCriticalSection;
    FRebuilt: Boolean;
    FSecurity: TPdfSecurityHandler;
    FEncryptNumber: LongInt;
    FCatalog: TPdfObject;
    FInfo: TPdfObject;
    FPages: TList;
    FOnPassword: TPdfPasswordEvent;
    FVersion: string;
    FOpenResult: TPdfOpenResult;
    procedure RetireCache;
    function ReadObject(Number, Generation: LongInt): TPdfObject;
    function ReadCompressedObject(StreamNumber, Index, Number: LongInt): TPdfObject;
    function ObjectStreamObjects(StreamNumber: LongInt): TList;
    procedure DecryptStrings(Value: TPdfObject; Number, Generation: LongInt; Depth: LongInt);
    function StreamLengthOf(LengthObject: TPdfObject): Int64;
    function FindCatalog: TPdfObject;
    procedure RebuildCrossReference;
    procedure BuildPages;
    function GetPage(Index: LongInt): TPdfPage;
    function GetPageCount: LongInt;
    function SetUpSecurity: TPdfOpenResult;
    procedure ReadCatalog;
  public
    constructor Create;
    destructor Destroy; override;
    { Opens a file in memory (the document keeps the bytes). }
    function OpenData(const Data: TBytes): TPdfOpenResult;
    function OpenFile(const Path: string): TPdfOpenResult;
    { Tries a password on an encrypted document; True opens it. }
    function Authenticate(const Password: string): Boolean;

    function ResolveReference(Number, Generation: LongInt): TPdfObject;
    { The object a value stands for: itself, or what it refers to. }
    function Resolve(Value: TPdfObject): TPdfObject;
    { Dictionary entries, resolved. }
    function Get(Dictionary: TPdfObject; const Key: string): TPdfObject;
    function GetDictionary(Dictionary: TPdfObject; const Key: string): TPdfObject;
    function GetArray(Dictionary: TPdfObject; const Key: string): TPdfObject;
    function GetNumber(Dictionary: TPdfObject; const Key: string; Default: Double): Double;
    function GetInteger(Dictionary: TPdfObject; const Key: string; Default: Int64): Int64;
    function GetName(Dictionary: TPdfObject; const Key: string): string;
    function GetString(Dictionary: TPdfObject; const Key: string): RawByteString;
    function GetBoolean(Dictionary: TPdfObject; const Key: string; Default: Boolean): Boolean;
    function ArrayItem(ArrayObject: TPdfObject; Index: LongInt): TPdfObject;
    function ArrayNumber(ArrayObject: TPdfObject; Index: LongInt; Default: Double): Double;
    { A rectangle entry ([x1 y1 x2 y2]); False if it is not one. }
    function GetRectangle(Dictionary: TPdfObject; const Key: string; out Rectangle: TPdfRectangle): Boolean;
    function GetMatrix(Dictionary: TPdfObject; const Key: string): TPdfMatrix;

    { A stream's bytes as stored (decrypted, not decoded). }
    function RawStreamData(Stream: TPdfObject): TBytes;
    { A stream decoded through its filters, image filters left for the caller. }
    function DecodeStream(Stream: TPdfObject; HeightHint: LongInt = 0): TFilterResult;
    { A stream decoded fully (image filters' input if any). }
    function StreamData(Stream: TPdfObject): TBytes;
    function FilterContext(HeightHint: LongInt): TFilterContext;

    { The index of the page with this object number, -1 if none. }
    function PageIndexOfObject(Number: LongInt): LongInt;
    function PageIndexOfDictionary(Dictionary: TPdfObject): LongInt;

    property Data: TBytes read FData;
    property CrossReference: TCrossReference read FCrossReference;
    property Catalog: TPdfObject read FCatalog;
    property Info: TPdfObject read FInfo;
    property PageCount: LongInt read GetPageCount;
    property Pages[Index: LongInt]: TPdfPage read GetPage;
    property Security: TPdfSecurityHandler read FSecurity;
    property OnPassword: TPdfPasswordEvent read FOnPassword write FOnPassword;
    property Version: string read FVersion;
    property OpenResult: TPdfOpenResult read FOpenResult;
    property Rebuilt: Boolean read FRebuilt;
  end;

implementation

uses
  Pdf.Lexer,
  Pdf.Parser,
  Pdf.PageTree;

type
  TObjectStreamEntry = class
  public
    Number: LongInt;
    Objects: TList;
    Numbers: array of LongInt;
    destructor Destroy; override;
  end;

destructor TObjectStreamEntry.Destroy;
var
  Index: LongInt;
begin
  if Objects <> nil then
    for Index := 0 to Objects.Count - 1 do
      TPdfObject(Objects[Index]).Free;
  Objects.Free;
  inherited Destroy;
end;

constructor TPdfDocument.Create;
begin
  inherited Create;
  InitCriticalSection(FLock);
  FObjectStreams := TList.Create;
  FRetired := TList.Create;
  FPages := TList.Create;
  FEncryptNumber := -1;
end;

destructor TPdfDocument.Destroy;
var
  Index: LongInt;
begin
  for Index := 0 to FPages.Count - 1 do
    TPdfPage(FPages[Index]).Free;
  FPages.Free;
  for Index := 0 to High(FCache) do
    FCache[Index].Free;
  for Index := 0 to FRetired.Count - 1 do
    TObject(FRetired[Index]).Free;
  FRetired.Free;
  for Index := 0 to FObjectStreams.Count - 1 do
    TObjectStreamEntry(FObjectStreams[Index]).Free;
  FObjectStreams.Free;
  FSecurity.Free;
  FCrossReference.Free;
  DoneCriticalSection(FLock);
  inherited Destroy;
end;

procedure TPdfDocument.RetireCache;
var
  Index: LongInt;
begin
  for Index := 0 to High(FCache) do
    if FCache[Index] <> nil then
    begin
      FRetired.Add(FCache[Index]);
      FCache[Index] := nil;
    end;
  for Index := 0 to FObjectStreams.Count - 1 do
    FRetired.Add(FObjectStreams[Index]);
  FObjectStreams.Clear;
end;

function TPdfDocument.StreamLengthOf(LengthObject: TPdfObject): Int64;
var
  Value: TPdfObject;
begin
  Result := -1;
  Value := Resolve(LengthObject);
  if (Value <> nil) and (Value.Kind = PdfNumber) then
    Result := Value.IntegerValue;
end;

procedure TPdfDocument.DecryptStrings(Value: TPdfObject; Number, Generation: LongInt; Depth: LongInt);
var
  Index: LongInt;
begin
  if (Value = nil) or (Depth > MaximumNesting) then
    Exit;
  case Value.Kind of
    PdfString:
      FSecurity.DecryptString(Value.Text, Number, Generation);
    PdfArray, PdfDictionary, PdfStream:
      for Index := 0 to Value.Count - 1 do
        DecryptStrings(Value[Index], Number, Generation, Depth + 1);
  end;
end;

function TPdfDocument.ReadObject(Number, Generation: LongInt): TPdfObject;
var
  Entry: TCrossReferenceEntry;
  FoundNumber, FoundGeneration: LongInt;
  TypeObject: TPdfObject;
begin
  Result := nil;
  Entry := FCrossReference.Entry(Number);
  case Entry.Kind of
    EntryInFile:
      begin
        Result := ParseIndirectObject(PByte(FData), Length(FData), Entry.Offset, @StreamLengthOf, FoundNumber,
          FoundGeneration);
        if (Result = nil) or (FoundNumber <> Number) then
        begin
          FreeAndNil(Result);
          Exit;
        end;
        if (FSecurity <> nil) and FSecurity.Authenticated and (Number <> FEncryptNumber) then
        begin
          TypeObject := Result.Find('Type');
          if not ((Result.Kind = PdfStream) and (TypeObject <> nil) and TypeObject.IsName('XRef')) then
            DecryptStrings(Result, Number, FoundGeneration, 0);
        end;
      end;
    EntryCompressed:
      Result := ReadCompressedObject(Entry.Offset, Entry.Generation, Number);
  end;
end;

function TPdfDocument.ObjectStreamObjects(StreamNumber: LongInt): TList;
var
  Index, Count, First, Pair: LongInt;
  Entry: TObjectStreamEntry;
  Stream: TPdfObject;
  Decoded: TBytes;
  Parser: TPdfParser;
  Token, OffsetToken: TPdfToken;
  Offsets: array of Int64;
  Value: TPdfObject;
begin
  for Index := 0 to FObjectStreams.Count - 1 do
    if TObjectStreamEntry(FObjectStreams[Index]).Number = StreamNumber then
      Exit(TObjectStreamEntry(FObjectStreams[Index]).Objects);
  Entry := TObjectStreamEntry.Create;
  Entry.Number := StreamNumber;
  Entry.Objects := TList.Create;
  FObjectStreams.Add(Entry);
  Result := Entry.Objects;
  Stream := ResolveReference(StreamNumber, 0);
  if (Stream = nil) or (Stream.Kind <> PdfStream) then
    Exit;
  Count := GetInteger(Stream, 'N', 0);
  First := GetInteger(Stream, 'First', 0);
  if (Count <= 0) or (Count > 1000000) or (First < 0) then
    Exit;
  Decoded := StreamData(Stream);
  if First > Length(Decoded) then
    Exit;
  SetLength(Entry.Numbers, Count);
  SetLength(Offsets, Count);
  StartParser(Parser, PByte(Decoded), First, 0);
  for Pair := 0 to Count - 1 do
  begin
    if not ParserToken(Parser, Token) or (Token.Kind <> TokenInteger) or (Token.IntegerValue < 0) or
      (Token.IntegerValue > High(LongInt)) or not ParserToken(Parser, OffsetToken) or
      (OffsetToken.Kind <> TokenInteger) then
    begin
      SetLength(Entry.Numbers, Pair);
      SetLength(Offsets, Pair);
      Break;
    end;
    Entry.Numbers[Pair] := Token.IntegerValue;
    Offsets[Pair] := OffsetToken.IntegerValue;
  end;
  for Pair := 0 to High(Offsets) do
  begin
    Value := nil;
    if (Offsets[Pair] >= 0) and (First + Offsets[Pair] < Length(Decoded)) then
    begin
      StartParser(Parser, PByte(Decoded), Length(Decoded), First + Offsets[Pair]);
      Value := ParseObject(Parser);
    end;
    if Value = nil then
      Value := MakeNull;
    Entry.Objects.Add(Value);
  end;
end;

function TPdfDocument.ReadCompressedObject(StreamNumber, Index, Number: LongInt): TPdfObject;
var
  Objects: TList;
  Entry: TObjectStreamEntry;
  Search: LongInt;
begin
  Result := nil;
  if StreamNumber = Number then
    Exit;
  Objects := ObjectStreamObjects(StreamNumber);
  Entry := nil;
  for Search := 0 to FObjectStreams.Count - 1 do
    if TObjectStreamEntry(FObjectStreams[Search]).Objects = Objects then
      Entry := TObjectStreamEntry(FObjectStreams[Search]);
  if Entry = nil then
    Exit;
  if (Index < 0) or (Index >= Length(Entry.Numbers)) or (Entry.Numbers[Index] <> Number) then
  begin
    Index := -1;
    for Search := 0 to High(Entry.Numbers) do
      if Entry.Numbers[Search] = Number then
      begin
        Index := Search;
        Break;
      end;
  end;
  if (Index < 0) or (Index >= Objects.Count) then
    Exit;
  { The cache owns what it is given, so hand it a copy. }
  Result := TPdfObject(Objects[Index]).Clone;
end;

function TPdfDocument.ResolveReference(Number, Generation: LongInt): TPdfObject;
begin
  Result := nil;
  if (Number <= 0) or (Number > MaximumObjectNumber) then
    Exit;
  EnterCriticalSection(FLock);
  try
    if Number >= Length(FCache) then
    begin
      if Number >= FCrossReference.Count then
        Exit;
      SetLength(FCache, FCrossReference.Count);
      SetLength(FResolving, FCrossReference.Count);
    end;
    if FCache[Number] <> nil then
      Exit(FCache[Number]);
    if FResolving[Number] then
      Exit;
    FResolving[Number] := True;
    try
      Result := ReadObject(Number, Generation);
      if (Result = nil) and not FRebuilt and (FCrossReference.Entry(Number).Kind = EntryInFile) then
      begin
        RebuildCrossReference;
        if Number < Length(FCache) then
        begin
          if FCache[Number] <> nil then
            Exit(FCache[Number]);
          Result := ReadObject(Number, Generation);
        end;
      end;
      if (Result <> nil) and (Number < Length(FCache)) then
      begin
        { A rebuild of the cross-reference table started while this
          object was being read (its stream's length was another
          object) may have read and cached it already: that copy stays,
          as something may hold it, and this one goes. }
        if (FCache[Number] <> nil) and (FCache[Number] <> Result) then
        begin
          Result.Free;
          Result := FCache[Number];
        end
        else
          FCache[Number] := Result;
      end;
    finally
      if Number < Length(FResolving) then
        FResolving[Number] := False;
    end;
  finally
    LeaveCriticalSection(FLock);
  end;
end;

function TPdfDocument.Resolve(Value: TPdfObject): TPdfObject;
var
  Chain: LongInt;
begin
  Result := Value;
  Chain := 0;
  while (Result <> nil) and (Result.Kind = PdfReference) do
  begin
    Inc(Chain);
    if Chain > MaximumReferenceChain then
      Exit(nil);
    Result := ResolveReference(Result.ReferenceNumber, Result.ReferenceGeneration);
  end;
  if (Result <> nil) and (Result.Kind = PdfNull) then
    Result := nil;
end;

procedure TPdfDocument.RebuildCrossReference;
var
  OldCount, Index, Stream, Pair: LongInt;
  Objects: TList;
  Entry: TObjectStreamEntry;
begin
  FRebuilt := True;
  RetireCache;
  FCrossReference.Rebuild;
  OldCount := FCrossReference.Count;
  SetLength(FCache, OldCount);
  SetLength(FResolving, OldCount);
  for Index := 0 to OldCount - 1 do
  begin
    FCache[Index] := nil;
    FResolving[Index] := False;
  end;
  { Objects inside object streams the scan found. }
  for Stream := 0 to FCrossReference.ObjectStreamCount - 1 do
  begin
    Objects := ObjectStreamObjects(FCrossReference.ObjectStreamNumber(Stream));
    for Index := 0 to FObjectStreams.Count - 1 do
    begin
      Entry := TObjectStreamEntry(FObjectStreams[Index]);
      if Entry.Objects = Objects then
        for Pair := 0 to High(Entry.Numbers) do
          FCrossReference.AddCompressedEntry(Entry.Numbers[Pair], Entry.Number, Pair);
    end;
  end;
  if FCrossReference.Count > Length(FCache) then
  begin
    OldCount := Length(FCache);
    SetLength(FCache, FCrossReference.Count);
    SetLength(FResolving, FCrossReference.Count);
    for Index := OldCount to High(FCache) do
    begin
      FCache[Index] := nil;
      FResolving[Index] := False;
    end;
  end;
end;

function TPdfDocument.Get(Dictionary: TPdfObject; const Key: string): TPdfObject;
begin
  if (Dictionary = nil) or not Dictionary.IsDictionaryLike then
    Exit(nil);
  Result := Resolve(Dictionary.Find(Key));
end;

function TPdfDocument.GetDictionary(Dictionary: TPdfObject; const Key: string): TPdfObject;
begin
  Result := Get(Dictionary, Key);
  if (Result <> nil) and not Result.IsDictionaryLike then
    Result := nil;
end;

function TPdfDocument.GetArray(Dictionary: TPdfObject; const Key: string): TPdfObject;
begin
  Result := Get(Dictionary, Key);
  if (Result <> nil) and (Result.Kind <> PdfArray) then
    Result := nil;
end;

function TPdfDocument.GetNumber(Dictionary: TPdfObject; const Key: string; Default: Double): Double;
var
  Value: TPdfObject;
begin
  Value := Get(Dictionary, Key);
  if (Value <> nil) and (Value.Kind = PdfNumber) then
    Result := Value.NumberValue
  else
    Result := Default;
end;

function TPdfDocument.GetInteger(Dictionary: TPdfObject; const Key: string; Default: Int64): Int64;
var
  Value: TPdfObject;
begin
  Value := Get(Dictionary, Key);
  if (Value <> nil) and (Value.Kind = PdfNumber) then
    Result := Value.IntegerValue
  else
    Result := Default;
end;

function TPdfDocument.GetName(Dictionary: TPdfObject; const Key: string): string;
var
  Value: TPdfObject;
begin
  Value := Get(Dictionary, Key);
  if (Value <> nil) and (Value.Kind = PdfName) then
    Result := Value.Text
  else
    Result := '';
end;

function TPdfDocument.GetString(Dictionary: TPdfObject; const Key: string): RawByteString;
var
  Value: TPdfObject;
begin
  Value := Get(Dictionary, Key);
  if (Value <> nil) and (Value.Kind in [PdfString, PdfName]) then
    Result := Value.Text
  else
    Result := '';
end;

function TPdfDocument.GetBoolean(Dictionary: TPdfObject; const Key: string; Default: Boolean): Boolean;
var
  Value: TPdfObject;
begin
  Value := Get(Dictionary, Key);
  if (Value <> nil) and (Value.Kind = PdfBoolean) then
    Result := Value.BooleanValue
  else
    Result := Default;
end;

function TPdfDocument.ArrayItem(ArrayObject: TPdfObject; Index: LongInt): TPdfObject;
begin
  if (ArrayObject = nil) or (ArrayObject.Kind <> PdfArray) then
    Exit(nil);
  Result := Resolve(ArrayObject[Index]);
end;

function TPdfDocument.ArrayNumber(ArrayObject: TPdfObject; Index: LongInt; Default: Double): Double;
var
  Value: TPdfObject;
begin
  Value := ArrayItem(ArrayObject, Index);
  if (Value <> nil) and (Value.Kind = PdfNumber) then
    Result := Value.NumberValue
  else
    Result := Default;
end;

function TPdfDocument.GetRectangle(Dictionary: TPdfObject; const Key: string; out Rectangle: TPdfRectangle): Boolean;
var
  Value: TPdfObject;
begin
  Rectangle := PdfRectangle(0, 0, 0, 0);
  Value := GetArray(Dictionary, Key);
  if (Value = nil) or (Value.Count < 4) then
    Exit(False);
  Rectangle := PdfRectangle(ArrayNumber(Value, 0, 0), ArrayNumber(Value, 1, 0), ArrayNumber(Value, 2, 0),
    ArrayNumber(Value, 3, 0));
  Result := True;
end;

function TPdfDocument.GetMatrix(Dictionary: TPdfObject; const Key: string): TPdfMatrix;
var
  Value: TPdfObject;
begin
  Value := GetArray(Dictionary, Key);
  if (Value = nil) or (Value.Count < 6) then
    Exit(IdentityMatrix);
  Result := PdfMatrix(ArrayNumber(Value, 0, 1), ArrayNumber(Value, 1, 0), ArrayNumber(Value, 2, 0),
    ArrayNumber(Value, 3, 1), ArrayNumber(Value, 4, 0), ArrayNumber(Value, 5, 0));
  if not IsFiniteMatrix(Result) then
    Result := IdentityMatrix;
end;

function TPdfDocument.RawStreamData(Stream: TPdfObject): TBytes;
var
  Offset, Count: Int64;
  TypeName, CryptName: string;
  Filters, Parameters: TPdfObject;
begin
  Result := nil;
  if (Stream = nil) or (Stream.Kind <> PdfStream) then
    Exit;
  if Stream.HasOwnBytes then
    Exit(Copy(Stream.StreamBytes));
  Offset := Stream.StreamOffset;
  Count := Stream.StreamLength;
  if (Offset < 0) or (Offset > Length(FData)) then
    Exit;
  if Count > Length(FData) - Offset then
    Count := Length(FData) - Offset;
  if Count <= 0 then
    Exit;
  SetLength(Result, Count);
  Move(FData[Offset], Result[0], Count);
  if (FSecurity = nil) or not FSecurity.Authenticated or (Stream.ObjectNumber = 0) then
    Exit;
  TypeName := GetName(Stream, 'Type');
  if TypeName = 'XRef' then
    Exit;
  if (TypeName = 'Metadata') and not FSecurity.EncryptMetadata then
    Exit;
  CryptName := '';
  Filters := Get(Stream, 'Filter');
  if (Filters <> nil) and (Filters.IsName('Crypt') or ((Filters.Kind = PdfArray) and (Filters.Count > 0) and
    Resolve(Filters[0]).IsName('Crypt'))) then
  begin
    Parameters := Get(Stream, 'DecodeParms');
    if (Parameters <> nil) and (Parameters.Kind = PdfArray) then
      Parameters := ArrayItem(Parameters, 0);
    CryptName := GetName(Parameters, 'Name');
    if CryptName = '' then
      CryptName := 'Identity';
  end;
  Result := FSecurity.DecryptStream(Result, Stream.ObjectNumber, Stream.ObjectGeneration, CryptName);
end;

function TPdfDocument.FilterContext(HeightHint: LongInt): TFilterContext;
begin
  Result.Resolve := @Resolve;
  Result.StreamData := @StreamData;
  Result.HeightHint := HeightHint;
end;

function TPdfDocument.DecodeStream(Stream: TPdfObject; HeightHint: LongInt): TFilterResult;
begin
  Result.Data := nil;
  Result.ImageFilter := ImageFilterNone;
  Result.ImageParameters := nil;
  Result.Complete := False;
  if (Stream = nil) or (Stream.Kind <> PdfStream) then
    Exit;
  Result := DecodeFilters(RawStreamData(Stream), Stream, FilterContext(HeightHint));
end;

function TPdfDocument.StreamData(Stream: TPdfObject): TBytes;
begin
  Result := DecodeStream(Stream, 0).Data;
end;

function TPdfDocument.FindCatalog: TPdfObject;
var
  Number: LongInt;
  Candidate: TPdfObject;
begin
  Result := nil;
  for Number := 1 to FCrossReference.Count - 1 do
  begin
    if FCrossReference.Entry(Number).Kind = EntryUnset then
      Continue;
    Candidate := ResolveReference(Number, 0);
    if (Candidate <> nil) and Candidate.IsDictionaryLike and (GetName(Candidate, 'Type') = 'Catalog') and
      (Get(Candidate, 'Pages') <> nil) then
      Result := Candidate;
  end;
end;

function TPdfDocument.SetUpSecurity: TPdfOpenResult;
var
  Encrypt, Identifiers, Identifier, Reference: TPdfObject;
  Attempt: LongInt;
  Password: string;
  FirstIdentifier: RawByteString;
begin
  Result := OpenSucceeded;
  Reference := FCrossReference.Trailer.Find('Encrypt');
  if Reference = nil then
    Exit;
  if Reference.Kind = PdfReference then
    FEncryptNumber := Reference.ReferenceNumber;
  Encrypt := Resolve(Reference);
  if (Encrypt = nil) or not Encrypt.IsDictionaryLike then
    Exit;
  FirstIdentifier := '';
  Identifiers := Resolve(FCrossReference.Trailer.Find('ID'));
  if (Identifiers <> nil) and (Identifiers.Kind = PdfArray) then
  begin
    Identifier := Resolve(Identifiers[0]);
    if (Identifier <> nil) and (Identifier.Kind = PdfString) then
      FirstIdentifier := Identifier.Text;
  end;
  FSecurity := TPdfSecurityHandler.Create(Encrypt, FirstIdentifier, @Resolve);
  if not FSecurity.Supported then
    Exit(OpenUnsupportedEncryption);
  if FSecurity.Authenticate('') then
  begin
    RetireCache;
    Exit(OpenSucceeded);
  end;
  Attempt := 1;
  while Assigned(FOnPassword) and (Attempt <= 5) and FOnPassword(Attempt, Password) do
  begin
    if FSecurity.Authenticate(Password) then
    begin
      RetireCache;
      Exit(OpenSucceeded);
    end;
    Inc(Attempt);
  end;
  Result := OpenNeedsPassword;
end;

procedure TPdfDocument.ReadCatalog;
begin
  FCatalog := Resolve(FCrossReference.Trailer.Find('Root'));
  if (FCatalog <> nil) and not FCatalog.IsDictionaryLike then
    FCatalog := nil;
  FInfo := Resolve(FCrossReference.Trailer.Find('Info'));
  if (FInfo <> nil) and not FInfo.IsDictionaryLike then
    FInfo := nil;
  if (FCatalog <> nil) and (GetName(FCatalog, 'Version') <> '') then
    FVersion := GetName(FCatalog, 'Version');
end;

function TPdfDocument.OpenData(const Data: TBytes): TPdfOpenResult;
var
  HeaderPosition: SizeInt;
begin
  FData := Data;
  FCrossReference := TCrossReference.Create(PByte(FData), Length(FData));
  HeaderPosition := FindBytes(PByte(FData), 0, Length(FData), '%PDF-');
  if (HeaderPosition >= 0) and (HeaderPosition < 1024) and (HeaderPosition + 8 <= Length(FData)) then
    SetString(FVersion, PAnsiChar(@FData[HeaderPosition + 5]), 3);
  try
    if not FCrossReference.Load then
      RebuildCrossReference;
    SetLength(FCache, FCrossReference.Count);
    SetLength(FResolving, FCrossReference.Count);
    ReadCatalog;
    if (FCatalog = nil) and not FRebuilt then
    begin
      RebuildCrossReference;
      ReadCatalog;
    end;
    Result := SetUpSecurity;
    if Result = OpenSucceeded then
    begin
      ReadCatalog;
      if FCatalog = nil then
        FCatalog := FindCatalog;
      if FCatalog = nil then
        Result := OpenFailed
      else
      begin
        BuildPages;
        if (FPages.Count = 0) and not FRebuilt then
        begin
          RebuildCrossReference;
          ReadCatalog;
          if FCatalog = nil then
            FCatalog := FindCatalog;
          BuildPages;
        end;
        if FPages.Count = 0 then
          Result := OpenFailed;
      end;
    end;
  except
    on Exception do
      Result := OpenFailed;
  end;
  FOpenResult := Result;
end;

function TPdfDocument.OpenFile(const Path: string): TPdfOpenResult;
var
  Stream: TFileStream;
  Bytes: TBytes;
begin
  Bytes := nil;
  try
    Stream := TFileStream.Create(Path, fmOpenRead or fmShareDenyNone);
    try
      SetLength(Bytes, Stream.Size);
      if Length(Bytes) > 0 then
        Stream.ReadBuffer(Bytes[0], Length(Bytes));
    finally
      Stream.Free;
    end;
  except
    on Exception do
    begin
      FOpenResult := OpenFailed;
      Exit(OpenFailed);
    end;
  end;
  Result := OpenData(Bytes);
end;

function TPdfDocument.Authenticate(const Password: string): Boolean;
begin
  Result := False;
  if (FSecurity = nil) or not FSecurity.Supported then
    Exit;
  if FSecurity.Authenticated then
    Exit(True);
  EnterCriticalSection(FLock);
  try
    Result := FSecurity.Authenticate(Password);
    if Result then
      RetireCache;
  finally
    LeaveCriticalSection(FLock);
  end;
  if not Result then
    Exit;
  try
    ReadCatalog;
    if FCatalog = nil then
      FCatalog := FindCatalog;
    if FCatalog <> nil then
      BuildPages;
  except
    on Exception do ;
  end;
  if FPages.Count > 0 then
    FOpenResult := OpenSucceeded
  else
    FOpenResult := OpenFailed;
  Result := FOpenResult = OpenSucceeded;
end;

procedure TPdfDocument.BuildPages;
var
  Index: LongInt;
begin
  for Index := 0 to FPages.Count - 1 do
    TPdfPage(FPages[Index]).Free;
  FPages.Clear;
  CollectPages(Self, FPages);
end;

function TPdfDocument.GetPage(Index: LongInt): TPdfPage;
begin
  if (Index >= 0) and (Index < FPages.Count) then
    Result := TPdfPage(FPages[Index])
  else
    Result := nil;
end;

function TPdfDocument.GetPageCount: LongInt;
begin
  Result := FPages.Count;
end;

function TPdfDocument.PageIndexOfObject(Number: LongInt): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to FPages.Count - 1 do
    if TPdfPage(FPages[Index]).ObjectNumber = Number then
      Exit(Index);
  Result := -1;
end;

function TPdfDocument.PageIndexOfDictionary(Dictionary: TPdfObject): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to FPages.Count - 1 do
    if TPdfPage(FPages[Index]).Dictionary = Dictionary then
      Exit(Index);
  Result := -1;
end;

end.
