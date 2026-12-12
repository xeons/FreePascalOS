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
  The code cache's bytes: a script's compiled code written out and made
  again in another realm, another page or another run, as Firefox keeps
  a script's bytecode with its cache entry. What is written is the tree
  of TJsCode the script compiled to as it is when written: its top level,
  every function compiled so far (lazily, on a call) and the stubs of
  those not compiled yet, with their source positions and the chains of
  scopes they are compiled against later (TJsLazyFunction,
  TJsEvalChain), so lazy compilation goes on as before. The source text
  is not written: the caller has it (it checked the text is the same)
  and the code is made for it.

    bytes = magic "FPJSCODE", identity, counts, strings, names, chains,
            codes (the script's own first)

  The identity names the format and the build of every unit that shapes
  compiled code (Js.Bytecode's NoteCodeShapingUnit): bytes of another
  build are refused. Constants are numbers, strings (atoms interned
  again), BigInts and tagged templates' strings arrays (made again in
  the realm); code holding anything else (a module's) is not written.
  Reading checks every count and index against the bytes it has, and
  refuses (nil) rather than fails; the caller checks a checksum of the
  bytes before (Web.Script.CodeCache).
}
unit Js.CodeSerialization;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Js.Values,
  Js.Objects,
  Js.Functions;

{ What bytes of this build start with after the magic. }
function CodeCacheIdentity: string;
{ The bytes of Code (a script's), False when it holds what cannot be
  written. CompiledCount: its functions compiled so far. }
function SerializeScriptCode(Realm: TJsRealm; Code: TJsCode; out Bytes: TBytes; out CompiledCount: Integer): Boolean;
{ Code made again in Realm from Bytes for the script whose text is
  Source; nil when the bytes are not this build's or do not read. }
function DeserializeScriptCode(Realm: TJsRealm; const Bytes: TBytes; const Source: UnicodeString;
  const FileName: string; out CompiledCount: Integer): TJsCode;

implementation

uses
  Js.Heap,
  Js.Strings,
  Js.Atoms,
  Js.Runtime,
  Js.BigIntegers,
  Js.Lexer,
  Js.Ast,
  Js.Bytecode,
  Js.EvalScopes,
  Js.ExpressionCompiler;

const
  Magic = 'FPJSCODE';
  FormatVersion = 1;

  { Constant kinds. }
  ConstantPlain = 0;
  ConstantString = 1;
  ConstantBigInt = 2;
  ConstantTemplate = 3;

  StringIsAtom = 1;
  StringIsWide = 2;

function CodeCacheIdentity: string;
begin
  Result := 'format ' + IntToStr(FormatVersion) + '; opcodes ' + IntToStr(Ord(High(TJsOpcode))) + '; ' +
    CodeShapingUnits;
end;

type
  { Pointers to their order of first sight (open addressing). }
  TPointerIndex = object
  private
    FKeys: array of Pointer;
    FValues: array of Integer;
    FCount: Integer;
    procedure Grow;
  public
    procedure Init;
    function Find(Key: Pointer): Integer;
    { The index of Key, added as Count when new (Added). }
    function Add(Key: Pointer; out Added: Boolean): Integer;
    property Count: Integer read FCount;
  end;

  { UTF-16 names by their text. }
  TNameIndex = object
  private
    FKeys: array of UnicodeString;
    FValues: array of Integer;
    FCount: Integer;
    procedure Grow;
  public
    Names: array of UnicodeString;
    procedure Init;
    function Add(const Name: UnicodeString): Integer;
    property Count: Integer read FCount;
  end;

{$push}{$R-}{$Q-}
function PointerHash(Key: Pointer): LongWord; inline;
var
  Value: QWord;
begin
  Value := QWord(PtrUInt(Key)) shr 3;
  Value := Value * QWord($9E3779B97F4A7C15);
  Result := LongWord(Value shr 32);
end;
{$pop}

procedure TPointerIndex.Init;
begin
  SetLength(FKeys, 1024);
  SetLength(FValues, 1024);
  FCount := 0;
end;

procedure TPointerIndex.Grow;
var
  OldKeys: array of Pointer;
  OldValues: array of Integer;
  Index: Integer;
  Mask, Slot: LongWord;
begin
  OldKeys := FKeys;
  OldValues := FValues;
  FKeys := nil;
  FValues := nil;
  SetLength(FKeys, Length(OldKeys) * 2);
  SetLength(FValues, Length(OldKeys) * 2);
  Mask := LongWord(Length(FKeys) - 1);
  for Index := 0 to High(OldKeys) do
    if OldKeys[Index] <> nil then
    begin
      Slot := PointerHash(OldKeys[Index]) and Mask;
      while FKeys[Slot] <> nil do
        Slot := (Slot + 1) and Mask;
      FKeys[Slot] := OldKeys[Index];
      FValues[Slot] := OldValues[Index];
    end;
end;

function TPointerIndex.Find(Key: Pointer): Integer;
var
  Mask, Slot: LongWord;
begin
  Mask := LongWord(Length(FKeys) - 1);
  Slot := PointerHash(Key) and Mask;
  while FKeys[Slot] <> nil do
  begin
    if FKeys[Slot] = Key then
      Exit(FValues[Slot]);
    Slot := (Slot + 1) and Mask;
  end;
  Result := -1;
end;

function TPointerIndex.Add(Key: Pointer; out Added: Boolean): Integer;
var
  Mask, Slot: LongWord;
begin
  if (FCount + 1) * 2 > Length(FKeys) then
    Grow;
  Mask := LongWord(Length(FKeys) - 1);
  Slot := PointerHash(Key) and Mask;
  while FKeys[Slot] <> nil do
  begin
    if FKeys[Slot] = Key then
    begin
      Added := False;
      Exit(FValues[Slot]);
    end;
    Slot := (Slot + 1) and Mask;
  end;
  FKeys[Slot] := Key;
  FValues[Slot] := FCount;
  Result := FCount;
  Inc(FCount);
  Added := True;
end;

procedure TNameIndex.Init;
begin
  SetLength(FKeys, 1024);
  SetLength(FValues, 1024);
  FCount := 0;
  Names := nil;
end;

function NameSlotHash(const Name: UnicodeString): LongWord; inline;
begin
  Result := Js.Lexer.NameHash(PWideChar(Name), Length(Name));
end;

procedure TNameIndex.Grow;
var
  OldKeys: array of UnicodeString;
  OldValues: array of Integer;
  Index: Integer;
  Mask, Slot: LongWord;
begin
  OldKeys := FKeys;
  OldValues := FValues;
  FKeys := nil;
  FValues := nil;
  SetLength(FKeys, Length(OldKeys) * 2);
  SetLength(FValues, Length(OldKeys) * 2);
  for Index := 0 to High(FValues) do
    FValues[Index] := -1;
  Mask := LongWord(Length(FKeys) - 1);
  for Index := 0 to High(OldKeys) do
    if OldValues[Index] >= 0 then
    begin
      Slot := NameSlotHash(OldKeys[Index]) and Mask;
      while FValues[Slot] >= 0 do
        Slot := (Slot + 1) and Mask;
      FKeys[Slot] := OldKeys[Index];
      FValues[Slot] := OldValues[Index];
    end;
end;

function TNameIndex.Add(const Name: UnicodeString): Integer;
var
  Mask, Slot: LongWord;
  Index: Integer;
begin
  if FCount = 0 then
    for Index := 0 to High(FValues) do
      FValues[Index] := -1;
  if (FCount + 1) * 2 > Length(FKeys) then
    Grow;
  Mask := LongWord(Length(FKeys) - 1);
  Slot := NameSlotHash(Name) and Mask;
  while FValues[Slot] >= 0 do
  begin
    if FKeys[Slot] = Name then
      Exit(FValues[Slot]);
    Slot := (Slot + 1) and Mask;
  end;
  FKeys[Slot] := Name;
  FValues[Slot] := FCount;
  if FCount >= Length(Names) then
    SetLength(Names, FCount * 2 + 256);
  Names[FCount] := Name;
  Result := FCount;
  Inc(FCount);
end;

{ Writing }

type
  TByteWriter = object
  private
    FBytes: TBytes;
    FCount: Integer;
    procedure Reserve(Size: Integer); inline;
  public
    procedure Init;
    procedure WriteByte(Value: Byte);
    { Unsigned LEB128. }
    procedure WriteNumber(Value: QWord);
    { Zigzag, then LEB128. }
    procedure WriteSigned(Value: Int64);
    procedure WriteRaw(const Data; Size: Integer);
    procedure WriteText(const Text: string);
    function Finish: TBytes;
  end;

procedure TByteWriter.Init;
begin
  SetLength(FBytes, 65536);
  FCount := 0;
end;

procedure TByteWriter.Reserve(Size: Integer);
var
  Capacity: Integer;
begin
  if FCount + Size <= Length(FBytes) then
    Exit;
  Capacity := Length(FBytes) * 2;
  while Capacity < FCount + Size do
    Capacity := Capacity * 2;
  SetLength(FBytes, Capacity);
end;

procedure TByteWriter.WriteByte(Value: Byte);
begin
  Reserve(1);
  FBytes[FCount] := Value;
  Inc(FCount);
end;

procedure TByteWriter.WriteNumber(Value: QWord);
begin
  Reserve(10);
  while Value >= $80 do
  begin
    FBytes[FCount] := Byte(Value and $7F) or $80;
    Inc(FCount);
    Value := Value shr 7;
  end;
  FBytes[FCount] := Byte(Value);
  Inc(FCount);
end;

{$push}{$R-}{$Q-}
procedure TByteWriter.WriteSigned(Value: Int64);
begin
  { (shr is a logical shift in Pascal: SarInt64 copies the sign.) }
  WriteNumber(QWord(Value shl 1) xor QWord(SarInt64(Value, 63)));
end;
{$pop}

procedure TByteWriter.WriteRaw(const Data; Size: Integer);
begin
  if Size <= 0 then
    Exit;
  Reserve(Size);
  Move(Data, FBytes[FCount], Size);
  Inc(FCount, Size);
end;

procedure TByteWriter.WriteText(const Text: string);
begin
  WriteNumber(Length(Text));
  if Text <> '' then
    WriteRaw(Text[1], Length(Text));
end;

function TByteWriter.Finish: TBytes;
begin
  SetLength(FBytes, FCount);
  Result := FBytes;
  FBytes := nil;
end;

type
  TCodeWriter = class
  private
    FRealm: TJsRealm;
    FCodes: TPointerIndex;
    FCodeList: array of TJsCode;
    FChains: TPointerIndex;
    FChainList: array of TJsEvalChain;
    FStrings: TPointerIndex;
    FStringList: array of TJsString;
    FNames: TNameIndex;
    FOut: TByteWriter;
    FCompiledCount: Integer;
    function NoteCode(Code: TJsCode): Boolean;
    procedure NoteChain(Chain: TJsEvalChain);
    function NoteString(Text: TJsString): Integer;
    function NoteValue(Value: TJsValue): Boolean;
    function Collect(Root: TJsCode): Boolean;
    procedure WriteStrings;
    procedure WriteNames;
    procedure WriteChains;
    procedure WriteCode(Code: TJsCode);
    procedure WriteConstant(Value: TJsValue);
    function TemplateParts(Value: TJsValue; out Cooked, Raw: TJsValueList): Boolean;
  public
    constructor Create(Realm: TJsRealm);
    function Write(Root: TJsCode; out Bytes: TBytes): Boolean;
    property CompiledCount: Integer read FCompiledCount;
  end;

constructor TCodeWriter.Create(Realm: TJsRealm);
begin
  inherited Create;
  FRealm := Realm;
  FCodes.Init;
  FChains.Init;
  FStrings.Init;
  FNames.Init;
end;

function TCodeWriter.NoteString(Text: TJsString): Integer;
var
  Added: Boolean;
begin
  Text.Flatten(FRealm.Heap);
  Result := FStrings.Add(Text, Added);
  if Added then
  begin
    if Result >= Length(FStringList) then
      SetLength(FStringList, Result * 2 + 256);
    FStringList[Result] := Text;
  end;
end;

procedure TCodeWriter.NoteChain(Chain: TJsEvalChain);
var
  Added: Boolean;
  Index, Variable: Integer;
begin
  while Chain <> nil do
  begin
    Index := FChains.Add(Chain, Added);
    if not Added then
      Exit;
    if Index >= Length(FChainList) then
      SetLength(FChainList, Index * 2 + 64);
    FChainList[Index] := Chain;
    for Variable := 0 to High(Chain.Level.Variables) do
      FNames.Add(Chain.Level.Variables[Variable].Name);
    Chain := Chain.Outer;
  end;
end;

function TCodeWriter.TemplateParts(Value: TJsValue; out Cooked, Raw: TJsValueList): Boolean;
var
  Strings, Raws: TJsObject;
  RawValue: TJsValue;
  Index: Integer;
begin
  Result := False;
  Cooked := nil;
  Raw := nil;
  Strings := JsAsObject(Value);
  if (Strings.ObjectClass <> ocArray) or ((Strings.ObjectFlags and ObjectElementsFrozen) = 0) then
    Exit;
  RawValue := Strings.GetValue(FRealm, FRealm.Atom(anRaw));
  if not JsIsObject(RawValue) or (JsAsObject(RawValue).ObjectClass <> ocArray) then
    Exit;
  Raws := JsAsObject(RawValue);
  if Raws.ElementCount <> Strings.ElementCount then
    Exit;
  SetLength(Cooked, Strings.ElementCount);
  SetLength(Raw, Strings.ElementCount);
  for Index := 0 to Strings.ElementCount - 1 do
  begin
    Cooked[Index] := Strings.Elements^[Index];
    Raw[Index] := Raws.Elements^[Index];
    if not (JsIsString(Cooked[Index]) or (Cooked[Index] = JsUndefined)) or not JsIsString(Raw[Index]) then
      Exit;
  end;
  Result := True;
end;

function TCodeWriter.NoteValue(Value: TJsValue): Boolean;
var
  Cooked, Raw: TJsValueList;
  Index: Integer;
begin
  Result := True;
  if not JsIsCell(Value) then
    Exit;
  if JsIsString(Value) then
    NoteString(JsAsString(Value))
  else if JsIsBigInt(Value) then
    { Written as text. }
  else if JsIsObject(Value) and TemplateParts(Value, Cooked, Raw) then
  begin
    for Index := 0 to High(Cooked) do
    begin
      if JsIsString(Cooked[Index]) then
        NoteString(JsAsString(Cooked[Index]));
      NoteString(JsAsString(Raw[Index]));
    end;
  end
  else
    Result := False;
end;

function TCodeWriter.NoteCode(Code: TJsCode): Boolean;
var
  Index: Integer;
  Lazy: TJsLazyFunction;
begin
  Result := False;
  if (Code.Module <> nil) or ((Code.Flags and CodeShared) <> 0) then
    Exit;
  if Code.Name <> nil then
    NoteString(Code.Name);
  for Index := 0 to High(Code.Constants) do
    if not NoteValue(Code.Constants[Index]) then
      Exit;
  for Index := 0 to High(Code.EvalChains) do
    if not (Code.EvalChains[Index] is TJsEvalChain) then
      Exit
    else
      NoteChain(TJsEvalChain(Code.EvalChains[Index]));
  if Code.Lazy <> nil then
  begin
    if not (Code.Lazy is TJsLazyFunction) then
      Exit;
    Lazy := TJsLazyFunction(Code.Lazy);
    NoteChain(Lazy.Chain);
    FNames.Add(Lazy.Name);
  end
  else
    Inc(FCompiledCount);
  Result := True;
end;

function TCodeWriter.Collect(Root: TJsCode): Boolean;
var
  Added: Boolean;
  Next, Index, Child: Integer;
  Code: TJsCode;
begin
  Result := False;
  FCodes.Add(Root, Added);
  SetLength(FCodeList, 1024);
  FCodeList[0] := Root;
  Next := 0;
  { Breadth first, so the order is the codes' first sight. }
  while Next < FCodes.Count do
  begin
    Code := FCodeList[Next];
    Inc(Next);
    if not NoteCode(Code) then
      Exit;
    for Child := 0 to High(Code.Functions) do
    begin
      if Code.Functions[Child] = nil then
        Exit;
      Index := FCodes.Add(Code.Functions[Child], Added);
      if Added then
      begin
        if Index >= Length(FCodeList) then
          SetLength(FCodeList, Index * 2);
        FCodeList[Index] := Code.Functions[Child];
      end;
    end;
  end;
  Result := True;
end;

procedure TCodeWriter.WriteStrings;
var
  Index: Integer;
  Text: TJsString;
  Flags: Byte;
begin
  FOut.WriteNumber(FStrings.Count);
  for Index := 0 to FStrings.Count - 1 do
  begin
    Text := FStringList[Index];
    Flags := 0;
    if Text.IsAtom then
      Flags := Flags or StringIsAtom;
    if Text.IsWide then
      Flags := Flags or StringIsWide;
    FOut.WriteByte(Flags);
    FOut.WriteNumber(Text.Length);
    if Text.IsWide then
      FOut.WriteRaw(Text.Chars16^, Text.Length * 2)
    else
      FOut.WriteRaw(Text.Chars8^, Text.Length);
  end;
end;

procedure TCodeWriter.WriteNames;
var
  Index: Integer;
begin
  FOut.WriteNumber(FNames.Count);
  for Index := 0 to FNames.Count - 1 do
  begin
    FOut.WriteNumber(Length(FNames.Names[Index]));
    if FNames.Names[Index] <> '' then
      FOut.WriteRaw(FNames.Names[Index][1], Length(FNames.Names[Index]) * 2);
  end;
end;

procedure TCodeWriter.WriteChains;
var
  Index, Variable: Integer;
  Chain: TJsEvalChain;
  Flags: Byte;
begin
  FOut.WriteNumber(FChains.Count);
  for Index := 0 to FChains.Count - 1 do
  begin
    Chain := FChainList[Index];
    if Chain.Outer = nil then
      FOut.WriteNumber(0)
    else
      FOut.WriteNumber(FChains.Find(Chain.Outer) + 1);
    Flags := 0;
    if Chain.IsStrict then
      Flags := Flags or 1;
    if Chain.Level.IsStrict then
      Flags := Flags or 2;
    if Chain.Level.EnvironmentProvided then
      Flags := Flags or 4;
    if Chain.InParameters then
      Flags := Flags or 8;
    if Chain.Level.IsFunctionBody then
      Flags := Flags or 16;
    FOut.WriteByte(Flags);
    FOut.WriteByte(Ord(Chain.Level.Kind));
    FOut.WriteByte(Ord(Chain.Level.FunctionKind));
    FOut.WriteSigned(Chain.Level.EnvironmentSize);
    FOut.WriteSigned(Chain.Level.WithVariable);
    FOut.WriteSigned(Chain.Level.EvalVarsVariable);
    FOut.WriteNumber(Length(Chain.Level.Variables));
    for Variable := 0 to High(Chain.Level.Variables) do
    begin
      FOut.WriteNumber(FNames.Add(Chain.Level.Variables[Variable].Name));
      Flags := 0;
      if Chain.Level.Variables[Variable].IsGlobal then
        Flags := Flags or 1;
      if Chain.Level.Variables[Variable].Captured then
        Flags := Flags or 2;
      FOut.WriteByte(Flags);
      FOut.WriteByte(Ord(Chain.Level.Variables[Variable].Kind));
      FOut.WriteSigned(Chain.Level.Variables[Variable].Index);
    end;
  end;
end;

procedure TCodeWriter.WriteConstant(Value: TJsValue);
var
  Cooked, Raw: TJsValueList;
  Index: Integer;
  Number: TJsBigInt;
begin
  if not JsIsCell(Value) then
  begin
    FOut.WriteByte(ConstantPlain);
    FOut.WriteRaw(Value, SizeOf(Value));
  end
  else if JsIsString(Value) then
  begin
    FOut.WriteByte(ConstantString);
    FOut.WriteNumber(FStrings.Find(JsAsString(Value)));
  end
  else if JsIsBigInt(Value) then
  begin
    Number := TJsBigInt(JsAsCell(Value));
    FOut.WriteByte(ConstantBigInt);
    FOut.WriteByte(Ord(Number.Negative));
    FOut.WriteText(BigIntToText(Number, 16));
  end
  else
  begin
    TemplateParts(Value, Cooked, Raw);
    FOut.WriteByte(ConstantTemplate);
    FOut.WriteNumber(Length(Cooked));
    for Index := 0 to High(Cooked) do
    begin
      if JsIsString(Cooked[Index]) then
        FOut.WriteNumber(FStrings.Find(JsAsString(Cooked[Index])) + 1)
      else
        FOut.WriteNumber(0);
      FOut.WriteNumber(FStrings.Find(JsAsString(Raw[Index])));
    end;
  end;
end;

procedure TCodeWriter.WriteCode(Code: TJsCode);
var
  Index: Integer;
  Lazy: TJsLazyFunction;
  Flags: Byte;
begin
  FOut.WriteNumber(Code.Flags);
  if Code.Name = nil then
    FOut.WriteNumber(0)
  else
    FOut.WriteNumber(FStrings.Find(Code.Name) + 1);
  FOut.WriteSigned(Code.SourceStart);
  FOut.WriteSigned(Code.SourceFinish);
  FOut.WriteSigned(Code.RegisterCount);
  FOut.WriteSigned(Code.ParameterCount);
  FOut.WriteSigned(Code.Length);
  FOut.WriteSigned(Code.ArgumentsRegister);
  FOut.WriteSigned(Code.RestRegister);
  FOut.WriteSigned(Code.CacheCount);
  FOut.WriteNumber(Length(Code.TemplateObjects));
  FOut.WriteNumber(Length(Code.Instructions));
  if Length(Code.Instructions) > 0 then
    FOut.WriteRaw(Code.Instructions[0], Length(Code.Instructions) * SizeOf(LongInt));
  FOut.WriteNumber(Length(Code.Constants));
  for Index := 0 to High(Code.Constants) do
    WriteConstant(Code.Constants[Index]);
  FOut.WriteNumber(Length(Code.Functions));
  for Index := 0 to High(Code.Functions) do
    FOut.WriteNumber(FCodes.Find(Code.Functions[Index]));
  FOut.WriteNumber(Length(Code.Handlers));
  for Index := 0 to High(Code.Handlers) do
  begin
    FOut.WriteSigned(Code.Handlers[Index].StartPC);
    FOut.WriteSigned(Code.Handlers[Index].EndPC);
    FOut.WriteSigned(Code.Handlers[Index].HandlerPC);
    FOut.WriteSigned(Code.Handlers[Index].Register);
    FOut.WriteSigned(Code.Handlers[Index].EnvironmentDepth);
    FOut.WriteByte(Ord(Code.Handlers[Index].IsFinally));
  end;
  FOut.WriteNumber(Length(Code.Lines));
  for Index := 0 to High(Code.Lines) do
  begin
    FOut.WriteSigned(Code.Lines[Index].PC);
    FOut.WriteSigned(Code.Lines[Index].Line);
    FOut.WriteSigned(Code.Lines[Index].Column);
  end;
  FOut.WriteNumber(Length(Code.EvalChains));
  for Index := 0 to High(Code.EvalChains) do
    FOut.WriteNumber(FChains.Find(Code.EvalChains[Index]));
  FOut.WriteNumber(Length(Code.ParameterSlots));
  for Index := 0 to High(Code.ParameterSlots) do
    FOut.WriteSigned(Code.ParameterSlots[Index]);
  if Code.Lazy = nil then
    FOut.WriteByte(0)
  else
  begin
    Lazy := TJsLazyFunction(Code.Lazy);
    Flags := 1;
    if Lazy.IsAsync then
      Flags := Flags or 2;
    if Lazy.IsGenerator then
      Flags := Flags or 4;
    if Lazy.IsStrict then
      Flags := Flags or 8;
    if Lazy.HasSelfName then
      Flags := Flags or 16;
    FOut.WriteByte(Flags);
    if Lazy.Chain = nil then
      FOut.WriteNumber(0)
    else
      FOut.WriteNumber(FChains.Find(Lazy.Chain) + 1);
    FOut.WriteSigned(Lazy.Start);
    FOut.WriteSigned(Lazy.Line);
    FOut.WriteSigned(Lazy.Column);
    FOut.WriteByte(Ord(Lazy.FunctionKind));
    FOut.WriteNumber(FNames.Add(Lazy.Name));
  end;
end;

function TCodeWriter.Write(Root: TJsCode; out Bytes: TBytes): Boolean;
var
  Index: Integer;
begin
  Bytes := nil;
  Result := Collect(Root);
  if not Result then
    Exit;
  FOut.Init;
  FOut.WriteRaw(Magic[1], System.Length(Magic));
  FOut.WriteText(CodeCacheIdentity);
  WriteStrings;
  WriteNames;
  WriteChains;
  FOut.WriteNumber(FCodes.Count);
  for Index := 0 to FCodes.Count - 1 do
    WriteCode(FCodeList[Index]);
  Bytes := FOut.Finish;
end;

function SerializeScriptCode(Realm: TJsRealm; Code: TJsCode; out Bytes: TBytes; out CompiledCount: Integer): Boolean;
var
  Writer: TCodeWriter;
begin
  Writer := TCodeWriter.Create(Realm);
  try
    Result := Writer.Write(Code, Bytes);
    CompiledCount := Writer.CompiledCount;
  finally
    Writer.Free;
  end;
end;

{ Reading }

type
  ECodeBytes = class(Exception);

  TByteReader = object
  private
    FData: PByte;
    FPosition: SizeInt;
    FLength: SizeInt;
  public
    procedure Init(const Bytes: TBytes);
    procedure Fail;
    function ReadByte: Byte;
    function ReadNumber: QWord;
    function ReadSigned: Int64;
    { A count of items of at least MinimumSize bytes each that can still
      be in the bytes. }
    function ReadCount(MinimumSize: Integer): Integer;
    { An index below Limit. }
    function ReadIndex(Limit: Integer): Integer;
    function ReadInteger: LongInt;
    procedure ReadRaw(out Data; Size: SizeInt);
    function ReadText: string;
  end;

procedure TByteReader.Init(const Bytes: TBytes);
begin
  FData := PByte(Bytes);
  FPosition := 0;
  FLength := System.Length(Bytes);
end;

procedure TByteReader.Fail;
begin
  raise ECodeBytes.CreateFmt('the code cache bytes do not read at %d of %d', [FPosition, FLength]);
end;

function TByteReader.ReadByte: Byte;
begin
  if FPosition >= FLength then
    Fail;
  Result := FData[FPosition];
  Inc(FPosition);
end;

function TByteReader.ReadNumber: QWord;
var
  Shift: Integer;
  Part: Byte;
begin
  Result := 0;
  Shift := 0;
  repeat
    if Shift > 63 then
      Fail;
    Part := ReadByte;
    Result := Result or (QWord(Part and $7F) shl Shift);
    Inc(Shift, 7);
  until Part < $80;
end;

{$push}{$R-}{$Q-}
function TByteReader.ReadSigned: Int64;
var
  Value: QWord;
begin
  Value := ReadNumber;
  Result := Int64(Value shr 1) xor -Int64(Value and 1);
end;
{$pop}

function TByteReader.ReadCount(MinimumSize: Integer): Integer;
var
  Value: QWord;
begin
  Value := ReadNumber;
  if (MinimumSize > 0) and (Value > QWord(FLength - FPosition) div QWord(MinimumSize)) then
    Fail;
  if Value > High(LongInt) then
    Fail;
  Result := Integer(Value);
end;

function TByteReader.ReadIndex(Limit: Integer): Integer;
var
  Value: QWord;
begin
  Value := ReadNumber;
  if Value >= QWord(Limit) then
    Fail;
  Result := Integer(Value);
end;

function TByteReader.ReadInteger: LongInt;
var
  Value: Int64;
begin
  Value := ReadSigned;
  if (Value < Low(LongInt)) or (Value > High(LongInt)) then
    Fail;
  Result := LongInt(Value);
end;

procedure TByteReader.ReadRaw(out Data; Size: SizeInt);
begin
  if (Size < 0) or (Size > FLength - FPosition) then
    Fail;
  if Size > 0 then
    Move(FData[FPosition], Data, Size);
  Inc(FPosition, Size);
end;

function TByteReader.ReadText: string;
var
  Count: Integer;
begin
  Result := '';
  Count := ReadCount(1);
  SetLength(Result, Count);
  if Count > 0 then
    ReadRaw(Result[1], Count);
end;

type
  TCodeReader = class
  private
    FRealm: TJsRealm;
    FHeap: TJsHeap;
    FIn: TByteReader;
    FSource: TJsSource;
    FStrings: array of TJsString;
    FNames: array of UnicodeString;
    FChains: array of TJsEvalChain;
    FCodes: array of TJsCode;
    FCompiledCount: Integer;
    procedure ReadStrings;
    procedure ReadNames;
    procedure ReadChains;
    procedure ReadCode(Code: TJsCode);
    function ReadConstant: TJsValue;
    function ReadString: TJsString;
    function ReadName: UnicodeString;
  public
    constructor Create(Realm: TJsRealm);
    function Read(const Bytes: TBytes; const Source: UnicodeString; const FileName: string): TJsCode;
    property CompiledCount: Integer read FCompiledCount;
  end;

constructor TCodeReader.Create(Realm: TJsRealm);
begin
  inherited Create;
  FRealm := Realm;
  FHeap := Realm.Heap;
end;

procedure TCodeReader.ReadStrings;
var
  Count, Index, Size: Integer;
  Flags: Byte;
  Units: UnicodeString;
  Narrow: RawByteString;
  Text: TJsString;
begin
  Count := FIn.ReadCount(2);
  SetLength(FStrings, Count);
  for Index := 0 to Count - 1 do
  begin
    Flags := FIn.ReadByte;
    Size := FIn.ReadCount(1);
    if (Flags and StringIsWide) <> 0 then
    begin
      SetLength(Units, Size);
      FIn.ReadRaw(PWideChar(Units)^, SizeInt(Size) * 2);
      if (Flags and StringIsAtom) <> 0 then
      begin
        Text := FRealm.Runtime.Atoms.Intern(NewUtf16String(FHeap, PWord(PWideChar(Units)), Size));
      end
      else
        Text := NewUtf16String(FHeap, PWord(PWideChar(Units)), Size);
    end
    else
    begin
      SetLength(Narrow, Size);
      FIn.ReadRaw(PAnsiChar(Narrow)^, Size);
      if (Flags and StringIsAtom) <> 0 then
        Text := FRealm.Runtime.Atoms.InternLatin1(PByte(PAnsiChar(Narrow)), Size)
      else
        Text := NewLatin1String(FHeap, PByte(PAnsiChar(Narrow)), Size);
    end;
    FStrings[Index] := Text;
  end;
end;

procedure TCodeReader.ReadNames;
var
  Count, Index, Size: Integer;
begin
  Count := FIn.ReadCount(1);
  SetLength(FNames, Count);
  for Index := 0 to Count - 1 do
  begin
    Size := FIn.ReadCount(2);
    SetLength(FNames[Index], Size);
    if Size > 0 then
      FIn.ReadRaw(FNames[Index][1], SizeInt(Size) * 2);
  end;
end;

function TCodeReader.ReadString: TJsString;
begin
  Result := FStrings[FIn.ReadIndex(Length(FStrings))];
end;

function TCodeReader.ReadName: UnicodeString;
begin
  Result := FNames[FIn.ReadIndex(Length(FNames))];
end;

procedure TCodeReader.ReadChains;
var
  Count, Index, Variable, Outer: Integer;
  Chain: TJsEvalChain;
  Flags, Kind: Byte;
begin
  Count := FIn.ReadCount(8);
  SetLength(FChains, Count);
  for Index := 0 to Count - 1 do
  begin
    FChains[Index] := TJsEvalChain.Create;
    FHeap.Register(FChains[Index], ckOther);
  end;
  for Index := 0 to Count - 1 do
  begin
    Chain := FChains[Index];
    Outer := FIn.ReadIndex(Count + 1);
    if Outer > 0 then
      Chain.Outer := FChains[Outer - 1];
    Flags := FIn.ReadByte;
    Chain.IsStrict := (Flags and 1) <> 0;
    Chain.Level.IsStrict := (Flags and 2) <> 0;
    Chain.Level.EnvironmentProvided := (Flags and 4) <> 0;
    Chain.InParameters := (Flags and 8) <> 0;
    Chain.Level.IsFunctionBody := (Flags and 16) <> 0;
    Kind := FIn.ReadByte;
    if Kind > Ord(High(TJsScopeKind)) then
      FIn.Fail;
    Chain.Level.Kind := TJsScopeKind(Kind);
    Kind := FIn.ReadByte;
    if Kind > Ord(High(TJsFunctionKind)) then
      FIn.Fail;
    Chain.Level.FunctionKind := TJsFunctionKind(Kind);
    Chain.Level.EnvironmentSize := FIn.ReadInteger;
    Chain.Level.WithVariable := FIn.ReadInteger;
    Chain.Level.EvalVarsVariable := FIn.ReadInteger;
    SetLength(Chain.Level.Variables, FIn.ReadCount(4));
    for Variable := 0 to High(Chain.Level.Variables) do
    begin
      Chain.Level.Variables[Variable].Name := ReadName;
      Flags := FIn.ReadByte;
      Chain.Level.Variables[Variable].IsGlobal := (Flags and 1) <> 0;
      Chain.Level.Variables[Variable].Captured := (Flags and 2) <> 0;
      Kind := FIn.ReadByte;
      if Kind > Ord(High(TJsDeclarationKind)) then
        FIn.Fail;
      Chain.Level.Variables[Variable].Kind := TJsDeclarationKind(Kind);
      Chain.Level.Variables[Variable].Index := FIn.ReadInteger;
    end;
    if (Chain.Level.WithVariable >= Length(Chain.Level.Variables)) or
      (Chain.Level.EvalVarsVariable >= Length(Chain.Level.Variables)) then
      FIn.Fail;
    FHeap.Account(Chain.MemorySize - Chain.InstanceSize);
  end;
  { Outer links that loop would hang BuildScopes. }
  for Index := 0 to Count - 1 do
  begin
    Chain := FChains[Index];
    Variable := 0;
    while Chain <> nil do
    begin
      Inc(Variable);
      if Variable > Count then
        FIn.Fail;
      Chain := Chain.Outer;
    end;
  end;
end;

function TCodeReader.ReadConstant: TJsValue;
var
  Kind: Byte;
  Negative: Boolean;
  Text: string;
  Count, Index, Cooked: Integer;
  CookedValues, RawValues: TJsValueList;
begin
  Kind := FIn.ReadByte;
  case Kind of
    ConstantPlain:
      begin
        FIn.ReadRaw(Result, SizeOf(Result));
        if JsIsCell(Result) then
          FIn.Fail;
      end;
    ConstantString:
      Result := JsStringValue(ReadString);
    ConstantBigInt:
      begin
        Negative := FIn.ReadByte <> 0;
        Text := FIn.ReadText;
        if Text = '' then
          FIn.Fail;
        for Index := 1 to Length(Text) do
          if not (Text[Index] in ['0'..'9', 'a'..'f', 'A'..'F']) then
            FIn.Fail;
        Result := JsCellValue(JsBigIntBase, BigIntFromText(FHeap, Text, 16, Negative));
      end;
    ConstantTemplate:
      begin
        Count := FIn.ReadCount(2);
        SetLength(CookedValues, Count);
        SetLength(RawValues, Count);
        for Index := 0 to Count - 1 do
        begin
          Cooked := FIn.ReadIndex(Length(FStrings) + 1);
          if Cooked = 0 then
            CookedValues[Index] := JsUndefined
          else
            CookedValues[Index] := JsStringValue(FStrings[Cooked - 1]);
          RawValues[Index] := JsStringValue(ReadString);
        end;
        Result := JsObjectValue(NewTemplateObject(FRealm, CookedValues, RawValues));
      end;
  else
    FIn.Fail;
    Result := JsUndefined;
  end;
end;

procedure TCodeReader.ReadCode(Code: TJsCode);
var
  Index, Count, NameIndex, ChainIndex: Integer;
  Flags, Kind: Byte;
  Lazy: TJsLazyFunction;
begin
  Code.Source := FSource;
  Code.Flags := LongWord(FIn.ReadNumber);
  NameIndex := FIn.ReadIndex(Length(FStrings) + 1);
  if NameIndex > 0 then
    Code.Name := FStrings[NameIndex - 1];
  Code.SourceStart := FIn.ReadInteger;
  Code.SourceFinish := FIn.ReadInteger;
  if (Code.SourceStart < 0) or (Code.SourceFinish > FSource.Length + 1) or (Code.SourceStart > Code.SourceFinish) then
    FIn.Fail;
  Code.RegisterCount := FIn.ReadInteger;
  Code.ParameterCount := FIn.ReadInteger;
  Code.Length := FIn.ReadInteger;
  Code.ArgumentsRegister := FIn.ReadInteger;
  Code.RestRegister := FIn.ReadInteger;
  Code.CacheCount := FIn.ReadInteger;
  if (Code.RegisterCount < 0) or (Code.ParameterCount < 0) or (Code.CacheCount < 0) then
    FIn.Fail;
  { (No site has one yet: kept for the format.) }
  SetLength(Code.TemplateObjects, FIn.ReadIndex(65536));
  Count := FIn.ReadCount(SizeOf(LongInt));
  SetLength(Code.Instructions, Count);
  if Count > 0 then
    FIn.ReadRaw(Code.Instructions[0], SizeInt(Count) * SizeOf(LongInt));
  Count := FIn.ReadCount(2);
  SetLength(Code.Constants, Count);
  for Index := 0 to Count - 1 do
    Code.Constants[Index] := ReadConstant;
  Count := FIn.ReadCount(1);
  SetLength(Code.Functions, Count);
  for Index := 0 to Count - 1 do
    Code.Functions[Index] := FCodes[FIn.ReadIndex(Length(FCodes))];
  Count := FIn.ReadCount(6);
  SetLength(Code.Handlers, Count);
  for Index := 0 to Count - 1 do
  begin
    Code.Handlers[Index].StartPC := FIn.ReadInteger;
    Code.Handlers[Index].EndPC := FIn.ReadInteger;
    Code.Handlers[Index].HandlerPC := FIn.ReadInteger;
    Code.Handlers[Index].Register := FIn.ReadInteger;
    Code.Handlers[Index].EnvironmentDepth := FIn.ReadInteger;
    Code.Handlers[Index].IsFinally := FIn.ReadByte <> 0;
  end;
  Count := FIn.ReadCount(3);
  SetLength(Code.Lines, Count);
  for Index := 0 to Count - 1 do
  begin
    Code.Lines[Index].PC := FIn.ReadInteger;
    Code.Lines[Index].Line := FIn.ReadInteger;
    Code.Lines[Index].Column := FIn.ReadInteger;
  end;
  Count := FIn.ReadCount(1);
  SetLength(Code.EvalChains, Count);
  for Index := 0 to Count - 1 do
    Code.EvalChains[Index] := FChains[FIn.ReadIndex(Length(FChains))];
  Count := FIn.ReadCount(1);
  SetLength(Code.ParameterSlots, Count);
  for Index := 0 to Count - 1 do
    Code.ParameterSlots[Index] := FIn.ReadInteger;
  Flags := FIn.ReadByte;
  if (Flags and 1) = 0 then
  begin
    if (Code.Flags and CodeLazy) <> 0 then
      FIn.Fail;
    Inc(FCompiledCount);
  end
  else
  begin
    if (Code.Flags and CodeLazy) = 0 then
      FIn.Fail;
    Lazy := TJsLazyFunction.Create;
    FHeap.Register(Lazy, ckOther);
    Code.Lazy := Lazy;
    Lazy.IsAsync := (Flags and 2) <> 0;
    Lazy.IsGenerator := (Flags and 4) <> 0;
    Lazy.IsStrict := (Flags and 8) <> 0;
    Lazy.HasSelfName := (Flags and 16) <> 0;
    ChainIndex := FIn.ReadIndex(Length(FChains) + 1);
    if ChainIndex > 0 then
      Lazy.Chain := FChains[ChainIndex - 1];
    Lazy.Start := FIn.ReadInteger;
    Lazy.Line := FIn.ReadInteger;
    Lazy.Column := FIn.ReadInteger;
    if (Lazy.Start < 1) or (Lazy.Start > Code.SourceFinish) then
      FIn.Fail;
    Kind := FIn.ReadByte;
    if Kind > Ord(High(TJsFunctionKind)) then
      FIn.Fail;
    Lazy.FunctionKind := TJsFunctionKind(Kind);
    Lazy.Name := ReadName;
  end;
  FHeap.Account(Code.MemorySize - Code.InstanceSize);
end;

function TCodeReader.Read(const Bytes: TBytes; const Source: UnicodeString; const FileName: string): TJsCode;
var
  Head: string;
  Count, Index: Integer;
begin
  FIn.Init(Bytes);
  SetLength(Head, System.Length(Magic));
  FIn.ReadRaw(Head[1], System.Length(Magic));
  if (Head <> Magic) or (FIn.ReadText <> CodeCacheIdentity) then
    Exit(nil);
  FSource := TJsSource.Create;
  FHeap.Register(FSource, ckOther);
  FSource.FileName := FileName;
  FSource.Text := Source;
  FHeap.Account(FSource.MemorySize - FSource.InstanceSize);
  ReadStrings;
  ReadNames;
  ReadChains;
  Count := FIn.ReadCount(16);
  if Count = 0 then
    FIn.Fail;
  SetLength(FCodes, Count);
  for Index := 0 to Count - 1 do
  begin
    FCodes[Index] := TJsCode.Create;
    FHeap.Register(FCodes[Index], ckCode);
  end;
  for Index := 0 to Count - 1 do
    ReadCode(FCodes[Index]);
  if (FIn.FPosition <> FIn.FLength) or ((FCodes[0].Flags and CodeScript) = 0) then
    FIn.Fail;
  Result := FCodes[0];
end;

function DeserializeScriptCode(Realm: TJsRealm; const Bytes: TBytes; const Source: UnicodeString;
  const FileName: string; out CompiledCount: Integer): TJsCode;
var
  Reader: TCodeReader;
begin
  CompiledCount := 0;
  Reader := TCodeReader.Create(Realm);
  try
    try
      Result := Reader.Read(Bytes, Source, FileName);
      CompiledCount := Reader.CompiledCount;
    except
      { What was made is garbage for the collector. }
      on ECodeBytes do
        Result := nil;
    end;
  finally
    Reader.Free;
  end;
end;

initialization
  NoteCodeShapingUnit('Js.CodeSerialization', {$I %DATE%} + ' ' + {$I %TIME%});
end.
