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
  The streaming writer: a document written call by call, to a stream or
  into a string, always UTF-8, always well-formed.

    StartDocument, DocumentType, StartElement / StartElementNS,
    Attribute / AttributeNS, Namespace, Text, CData, Comment,
    ProcessingInstruction, CharacterReference, Raw, EndElement /
    FullEndElement, ElementString, EndDocument

  A start tag stays open until content or its end comes, so attributes
  can be added to it and its namespace declarations worked out last:
  the namespaces an element and its attributes are in are declared on
  it when they are not in scope already (xmlns="" when an element in no
  namespace is inside a default namespace), prefixes are made up for
  namespaced attributes that have none, and explicit xmlns attributes
  are kept. Text and attribute values are escaped; a CDATA section with
  "]]>" in it is split in two. With Indent, elements go on lines of
  their own, indented by depth, except inside an element that has text
  (mixed content keeps its white space as written).

  Misuse is refused with EXmlError (xeUsage): an attribute after
  content or outside a start tag, a second root element, text outside
  the root, an end tag with nothing open, a document type after the
  root, a bad name, a comment with "--", a PI with "?>", characters XML
  does not allow, or anything after EndDocument.
}
unit Xml.Writer;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  SysUtils,
  Xml.Errors,
  Xml.Characters,
  Xml.Escaping,
  Xml.Namespaces;

type
  TXmlStandalone = (xsOmit, xsYes, xsNo);

  TXmlWriterState = (wsStart, wsProlog, wsContent, wsEpilog, wsDone);

  TXmlPendingAttribute = record
    QualifiedName, Prefix, LocalName, NamespaceUri, Value: string;
    { Given with a namespace, to be resolved when the tag is written. }
    Namespaced: Boolean;
  end;

  TXmlWrittenElement = record
    QualifiedName: string;
    HasChildren, HasText: Boolean;
  end;

  TXmlWriter = class
  private
    FStream: TStream;
    FBuffer: TXmlTextBuffer;
    FState: TXmlWriterState;
    FScope: TXmlNamespaceScope;
    FElements: array of TXmlWrittenElement;
    FDepth: Integer;
    FTagOpen: Boolean;
    FPendingPrefix, FPendingLocalName, FPendingUri, FPendingName: string;
    FPendingNamespaced: Boolean;
    FPendingAttributes: array of TXmlPendingAttribute;
    FPendingCount: Integer;
    FDeclarations: TXmlNamespaceBindings;
    FDeclarationCount: Integer;
    FGeneratedPrefixes: Integer;
    FIndent: Boolean;
    FIndentText, FNewLine: string;
    FWroteAnything: Boolean;
    procedure Emit(const Markup: string);
    procedure Refuse(const Reason: string);
    procedure CheckCharacters(const Value, What: string);
    procedure CheckOpen;
    procedure BreakLine(Level: Integer);
    procedure BeforeChild(IsText: Boolean);
    procedure WriteStartTag(SelfClosing: Boolean);
    procedure AddDeclaration(const Prefix, Uri: string);
    function DeclaredHere(const Prefix: string; out Uri: string): Boolean;
    function ResolvePrefix(const Prefix, Uri: string; ForAttribute: Boolean): string;
    procedure BeginElement(const Prefix, LocalName, Uri: string; Namespaced: Boolean);
    procedure AddAttribute(const QualifiedName, Prefix, LocalName, Uri, Value: string; Namespaced: Boolean);
  public
    { Writes to Stream (not owned). }
    constructor Create(Stream: TStream);
    { Writes into Text. }
    constructor CreateText;
    destructor Destroy; override;
    procedure StartDocument(const Version: string = '1.0'; const Encoding: string = 'UTF-8';
      Standalone: TXmlStandalone = xsOmit);
    { Closes what is open and flushes; refuses a document without a root. }
    procedure EndDocument;
    procedure DocumentType(const Name, PublicId, SystemId: string; const InternalSubset: string = '');
    { An element by its name alone (no namespace processing). }
    procedure StartElement(const QualifiedName: string);
    { An element in NamespaceUri ('' for none) with Prefix ('' for the
      default namespace). }
    procedure StartElementNS(const Prefix, LocalName, NamespaceUri: string);
    { Closes the innermost element ("/>" when it is empty). }
    procedure EndElement;
    { Closes the innermost element with an end tag even when empty. }
    procedure FullEndElement;
    procedure Attribute(const QualifiedName, Value: string);
    procedure AttributeNS(const Prefix, LocalName, NamespaceUri, Value: string);
    { Declares Prefix ('' for the default) as Uri on the open start tag. }
    procedure Namespace(const Prefix, Uri: string);
    procedure Text(const Value: string);
    procedure CData(const Value: string);
    procedure Comment(const Value: string);
    procedure ProcessingInstruction(const Target, Data: string);
    procedure CharacterReference(CodePoint: LongWord);
    { Text written as it is (the caller answers for it). }
    procedure Raw(const Value: string);
    { <Name>Value</Name>. }
    procedure ElementString(const QualifiedName, Value: string);
    procedure Flush;
    { The text written (CreateText). }
    function Output: string;
    property Indent: Boolean read FIndent write FIndent;
    property IndentText: string read FIndentText write FIndentText;
    property NewLine: string read FNewLine write FNewLine;
    property Depth: Integer read FDepth;
  end;

implementation

const
  FlushSize = 64 * 1024;

constructor TXmlWriter.Create(Stream: TStream);
begin
  inherited Create;
  FStream := Stream;
  FBuffer.Clear;
  FScope := TXmlNamespaceScope.Create;
  FIndentText := '  ';
  FNewLine := #10;
end;

constructor TXmlWriter.CreateText;
begin
  Create(nil);
end;

destructor TXmlWriter.Destroy;
begin
  if FStream <> nil then
    Flush;
  FScope.Free;
  inherited Destroy;
end;

procedure TXmlWriter.Refuse(const Reason: string);
begin
  raise EXmlError.CreateKind(xeUsage, Reason);
end;

procedure TXmlWriter.Emit(const Markup: string);
begin
  FBuffer.Append(Markup);
  FWroteAnything := True;
  if (FStream <> nil) and (FBuffer.Length >= FlushSize) then
    Flush;
end;

procedure TXmlWriter.Flush;
var
  Pending: string;
begin
  if FStream = nil then
    Exit;
  Pending := FBuffer.ToString;
  FBuffer.Clear;
  if Pending <> '' then
    FStream.WriteBuffer(Pending[1], Length(Pending));
end;

function TXmlWriter.Output: string;
begin
  Result := FBuffer.ToString;
end;

procedure TXmlWriter.CheckCharacters(const Value, What: string);
var
  Bad: LongWord;
begin
  if not HasOnlyXmlCharacters(Value, Bad) then
  begin
    if Bad = $FFFFFFFF then
      Refuse(What + ' is not UTF-8')
    else
      Refuse(What + ' has the character U+' + IntToHex(Bad, 4) + ', which XML does not allow');
  end;
end;

procedure TXmlWriter.CheckOpen;
begin
  if FState = wsDone then
    Refuse('the document was ended');
end;

procedure TXmlWriter.BreakLine(Level: Integer);
var
  Index: Integer;
begin
  if not FWroteAnything then
    Exit;
  Emit(FNewLine);
  for Index := 1 to Level do
    Emit(FIndentText);
end;

{ Before a child of the innermost element (or of the document): the
  open start tag is closed, and with Indent a new line begins. }
procedure TXmlWriter.BeforeChild(IsText: Boolean);
begin
  if FTagOpen then
    WriteStartTag(False);
  if FDepth > 0 then
  begin
    if IsText then
      FElements[FDepth - 1].HasText := True
    else
    begin
      if FIndent and not FElements[FDepth - 1].HasText then
        BreakLine(FDepth);
      FElements[FDepth - 1].HasChildren := True;
    end;
  end
  else if FIndent and not IsText then
    BreakLine(0);
end;

procedure TXmlWriter.StartDocument(const Version, Encoding: string; Standalone: TXmlStandalone);
begin
  if FState <> wsStart then
    Refuse('the XML declaration must come first');
  if (Version <> '1.0') and (Version <> '1.1') then
    Refuse('"' + Version + '" is not an XML version');
  if (Encoding <> '') and (UpperCase(Encoding) <> 'UTF-8') then
    Refuse('the writer writes UTF-8, not ' + Encoding);
  Emit('<?xml version="' + Version + '"');
  if Encoding <> '' then
    Emit(' encoding="' + Encoding + '"');
  case Standalone of
    xsYes: Emit(' standalone="yes"');
    xsNo: Emit(' standalone="no"');
  end;
  Emit('?>');
  FState := wsProlog;
end;

procedure TXmlWriter.EndDocument;
begin
  CheckOpen;
  while FDepth > 0 do
    EndElement;
  if FState <> wsEpilog then
    Refuse('the document has no root element');
  if FIndent then
    Emit(FNewLine);
  FState := wsDone;
  Flush;
end;

procedure TXmlWriter.DocumentType(const Name, PublicId, SystemId, InternalSubset: string);
var
  Index: Integer;
begin
  CheckOpen;
  if FState in [wsContent, wsEpilog] then
    Refuse('the document type must come before the root element');
  if not IsValidName(Name) then
    Refuse('"' + Name + '" is not a valid document type name');
  for Index := 1 to Length(PublicId) do
    if not (PublicId[Index] in [' ', #13, #10, 'a'..'z', 'A'..'Z', '0'..'9', '-', '''', '(', ')', '+', ',', '.',
      '/', ':', '=', '?', ';', '!', '*', '#', '@', '$', '_', '%']) then
      Refuse('the public identifier has a character it cannot have');
  if (Pos('"', SystemId) > 0) and (Pos('''', SystemId) > 0) then
    Refuse('the system identifier cannot be quoted');
  if (PublicId <> '') and (SystemId = '') then
    Refuse('a public identifier needs a system identifier');
  BeforeChild(False);
  Emit('<!DOCTYPE ' + Name);
  if PublicId <> '' then
    Emit(' PUBLIC "' + PublicId + '"')
  else if SystemId <> '' then
    Emit(' SYSTEM');
  if SystemId <> '' then
  begin
    if Pos('"', SystemId) > 0 then
      Emit(' ''' + SystemId + '''')
    else
      Emit(' "' + SystemId + '"');
  end;
  if InternalSubset <> '' then
  begin
    CheckCharacters(InternalSubset, 'the internal subset');
    Emit(' [' + InternalSubset + ']');
  end;
  Emit('>');
  FState := wsProlog;
end;

procedure TXmlWriter.BeginElement(const Prefix, LocalName, Uri: string; Namespaced: Boolean);
begin
  CheckOpen;
  if FState = wsEpilog then
    Refuse('a document has one root element');
  BeforeChild(False);
  FState := wsContent;
  FTagOpen := True;
  FPendingPrefix := Prefix;
  FPendingLocalName := LocalName;
  FPendingUri := Uri;
  FPendingNamespaced := Namespaced;
  if Prefix <> '' then
    FPendingName := Prefix + ':' + LocalName
  else
    FPendingName := LocalName;
  FPendingCount := 0;
  FDeclarationCount := 0;
  if FDepth = Length(FElements) then
    SetLength(FElements, FDepth * 2 + 8);
  FElements[FDepth].QualifiedName := FPendingName;
  FElements[FDepth].HasChildren := False;
  FElements[FDepth].HasText := False;
  Inc(FDepth);
  FScope.PushElement;
end;

procedure TXmlWriter.StartElement(const QualifiedName: string);
begin
  if not IsValidName(QualifiedName) then
    Refuse('"' + QualifiedName + '" is not a valid element name');
  BeginElement('', QualifiedName, '', False);
end;

procedure TXmlWriter.StartElementNS(const Prefix, LocalName, NamespaceUri: string);
begin
  if not IsValidNCName(LocalName) then
    Refuse('"' + LocalName + '" is not a valid local name');
  if (Prefix <> '') and not IsValidNCName(Prefix) then
    Refuse('"' + Prefix + '" is not a valid prefix');
  if (Prefix <> '') and (NamespaceUri = '') then
    Refuse('the prefix "' + Prefix + '" needs a namespace');
  if (Prefix = 'xmlns') or (NamespaceUri = XmlnsNamespaceUri) then
    Refuse('an element cannot be in the xmlns namespace');
  BeginElement(Prefix, LocalName, NamespaceUri, True);
end;

function TXmlWriter.DeclaredHere(const Prefix: string; out Uri: string): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to FDeclarationCount - 1 do
    if FDeclarations[Index].Prefix = Prefix then
    begin
      Uri := FDeclarations[Index].Uri;
      Exit(True);
    end;
  Uri := '';
  Result := False;
end;

procedure TXmlWriter.AddDeclaration(const Prefix, Uri: string);
var
  Existing: string;
begin
  if DeclaredHere(Prefix, Existing) then
  begin
    if Existing <> Uri then
      Refuse('the prefix "' + Prefix + '" is declared twice on one element');
    Exit;
  end;
  if FDeclarationCount = Length(FDeclarations) then
    SetLength(FDeclarations, FDeclarationCount * 2 + 4);
  FDeclarations[FDeclarationCount].Prefix := Prefix;
  FDeclarations[FDeclarationCount].Uri := Uri;
  Inc(FDeclarationCount);
  FScope.Declare(Prefix, Uri);
end;

procedure TXmlWriter.AddAttribute(const QualifiedName, Prefix, LocalName, Uri, Value: string; Namespaced: Boolean);
var
  Index: Integer;
begin
  CheckOpen;
  if not FTagOpen then
    Refuse('an attribute can only be written right after its start tag, before any content');
  CheckCharacters(Value, 'the value of "' + QualifiedName + '"');
  for Index := 0 to FPendingCount - 1 do
    if ((FPendingAttributes[Index].QualifiedName = QualifiedName) and (QualifiedName <> '')) or
      (Namespaced and FPendingAttributes[Index].Namespaced and (Uri <> '') and
      (FPendingAttributes[Index].NamespaceUri = Uri) and (FPendingAttributes[Index].LocalName = LocalName)) then
      Refuse('the attribute "' + QualifiedName + LocalName + '" is written twice');
  if FPendingCount = Length(FPendingAttributes) then
    SetLength(FPendingAttributes, FPendingCount * 2 + 4);
  FPendingAttributes[FPendingCount].QualifiedName := QualifiedName;
  FPendingAttributes[FPendingCount].Prefix := Prefix;
  FPendingAttributes[FPendingCount].LocalName := LocalName;
  FPendingAttributes[FPendingCount].NamespaceUri := Uri;
  FPendingAttributes[FPendingCount].Value := Value;
  FPendingAttributes[FPendingCount].Namespaced := Namespaced;
  Inc(FPendingCount);
end;

procedure TXmlWriter.Attribute(const QualifiedName, Value: string);
begin
  if not IsValidName(QualifiedName) then
    Refuse('"' + QualifiedName + '" is not a valid attribute name');
  if not FTagOpen then
    Refuse('an attribute can only be written right after its start tag, before any content');
  if QualifiedName = 'xmlns' then
    Namespace('', Value)
  else if Copy(QualifiedName, 1, 6) = 'xmlns:' then
    Namespace(Copy(QualifiedName, 7, MaxInt), Value)
  else
    AddAttribute(QualifiedName, '', QualifiedName, '', Value, False);
end;

procedure TXmlWriter.AttributeNS(const Prefix, LocalName, NamespaceUri, Value: string);
begin
  if not IsValidNCName(LocalName) then
    Refuse('"' + LocalName + '" is not a valid local name');
  if (Prefix <> '') and not IsValidNCName(Prefix) then
    Refuse('"' + Prefix + '" is not a valid prefix');
  if NamespaceUri = XmlnsNamespaceUri then
  begin
    if Prefix = '' then
      Namespace('', Value)
    else
      Namespace(LocalName, Value);
    Exit;
  end;
  if (Prefix <> '') and (NamespaceUri = '') then
    Refuse('the prefix "' + Prefix + '" needs a namespace');
  if NamespaceUri = '' then
    AddAttribute(LocalName, '', LocalName, '', Value, False)
  else
    AddAttribute('', Prefix, LocalName, NamespaceUri, Value, True);
end;

procedure TXmlWriter.Namespace(const Prefix, Uri: string);
begin
  CheckOpen;
  if not FTagOpen then
    Refuse('a namespace can only be declared right after its start tag, before any content');
  if (Prefix <> '') and not IsValidNCName(Prefix) then
    Refuse('"' + Prefix + '" is not a valid prefix');
  if Prefix = 'xmlns' then
    Refuse('the prefix "xmlns" cannot be declared');
  if (Prefix = 'xml') <> (Uri = XmlNamespaceUri) then
  begin
    if Prefix = 'xml' then
      Refuse('the prefix "xml" is bound to ' + XmlNamespaceUri);
    if Uri = XmlNamespaceUri then
      Refuse('the namespace ' + XmlNamespaceUri + ' is bound to "xml" only');
  end;
  if Uri = XmlnsNamespaceUri then
    Refuse('the namespace ' + XmlnsNamespaceUri + ' cannot be declared');
  if (Prefix <> '') and (Uri = '') then
    Refuse('a prefix cannot be bound to the empty namespace name');
  CheckCharacters(Uri, 'the namespace name');
  if Prefix = 'xml' then
    Exit;
  AddDeclaration(Prefix, Uri);
end;

{ The prefix to write for a name in Uri wanting Prefix, declaring what
  is needed. }
function TXmlWriter.ResolvePrefix(const Prefix, Uri: string; ForAttribute: Boolean): string;
var
  Bound: string;
begin
  if Uri = XmlNamespaceUri then
    Exit('xml');
  if ForAttribute and (Prefix = '') then
  begin
    { An attribute's namespace needs a prefix: one in scope, or a new one. }
    if FScope.LookupPrefix(Uri, Result) and (Result <> '') then
      Exit;
    repeat
      Inc(FGeneratedPrefixes);
      Result := 'ns' + IntToStr(FGeneratedPrefixes);
    until not FScope.Lookup(Result, Bound) or (Bound = '');
    AddDeclaration(Result, Uri);
    Exit;
  end;
  Result := Prefix;
  if FScope.Lookup(Prefix, Bound) and (Bound = Uri) then
    Exit;
  if DeclaredHere(Prefix, Bound) then
  begin
    { Declared on this element for another namespace. }
    if ForAttribute then
      Exit(ResolvePrefix('', Uri, True));
    Refuse('the prefix "' + Prefix + '" is declared on this element for another namespace');
  end;
  AddDeclaration(Prefix, Uri);
end;

procedure TXmlWriter.WriteStartTag(SelfClosing: Boolean);
var
  Index: Integer;
  Uri, Prefix, Name: string;
  Seen: array of string;
  Other: Integer;
begin
  FTagOpen := False;
  Name := FPendingName;
  if FPendingNamespaced then
  begin
    if FPendingUri = '' then
    begin
      { No namespace: the default must be undeclared if one is in scope. }
      if FScope.Lookup('', Uri) and (Uri <> '') then
      begin
        if DeclaredHere('', Uri) then
          Refuse('the element "' + FPendingLocalName + '" in no namespace cannot be where the default ' +
            'namespace is declared');
        AddDeclaration('', '');
      end;
    end
    else
    begin
      Prefix := ResolvePrefix(FPendingPrefix, FPendingUri, False);
      if Prefix <> '' then
        Name := Prefix + ':' + FPendingLocalName
      else
        Name := FPendingLocalName;
    end;
    FElements[FDepth - 1].QualifiedName := Name;
  end;
  Seen := nil;
  SetLength(Seen, FPendingCount);
  for Index := 0 to FPendingCount - 1 do
    if FPendingAttributes[Index].Namespaced then
      FPendingAttributes[Index].QualifiedName := ResolvePrefix(FPendingAttributes[Index].Prefix,
        FPendingAttributes[Index].NamespaceUri, True) + ':' + FPendingAttributes[Index].LocalName;
  for Index := 0 to FPendingCount - 1 do
  begin
    Seen[Index] := FPendingAttributes[Index].QualifiedName;
    for Other := 0 to Index - 1 do
      if Seen[Other] = Seen[Index] then
        Refuse('the attribute "' + Seen[Index] + '" is written twice');
  end;
  Emit('<' + Name);
  for Index := 0 to FDeclarationCount - 1 do
    if FDeclarations[Index].Prefix = '' then
      Emit(' xmlns="' + EscapeXmlAttribute(FDeclarations[Index].Uri) + '"')
    else
      Emit(' xmlns:' + FDeclarations[Index].Prefix + '="' + EscapeXmlAttribute(FDeclarations[Index].Uri) + '"');
  for Index := 0 to FPendingCount - 1 do
    Emit(' ' + FPendingAttributes[Index].QualifiedName + '="' +
      EscapeXmlAttribute(FPendingAttributes[Index].Value) + '"');
  if SelfClosing then
    Emit('/>')
  else
    Emit('>');
  FPendingCount := 0;
end;

procedure TXmlWriter.EndElement;
begin
  CheckOpen;
  if FDepth = 0 then
    Refuse('there is no element to end');
  if FTagOpen then
    WriteStartTag(True)
  else
  begin
    if FIndent and FElements[FDepth - 1].HasChildren and not FElements[FDepth - 1].HasText then
      BreakLine(FDepth - 1);
    Emit('</' + FElements[FDepth - 1].QualifiedName + '>');
  end;
  Dec(FDepth);
  FScope.PopElement;
  if FDepth = 0 then
    FState := wsEpilog;
end;

procedure TXmlWriter.FullEndElement;
begin
  CheckOpen;
  if FDepth = 0 then
    Refuse('there is no element to end');
  if FTagOpen then
    WriteStartTag(False);
  EndElement;
end;

procedure TXmlWriter.Text(const Value: string);
begin
  CheckOpen;
  CheckCharacters(Value, 'the text');
  if FDepth = 0 then
  begin
    if not IsAllWhitespace(Value) then
      Refuse('text cannot be outside the root element');
    if FTagOpen then
      WriteStartTag(False);
    Emit(Value);
    Exit;
  end;
  if Value = '' then
  begin
    if FTagOpen then
      WriteStartTag(False);
    Exit;
  end;
  BeforeChild(True);
  Emit(EscapeXmlText(Value));
end;

procedure TXmlWriter.CData(const Value: string);
begin
  CheckOpen;
  if FDepth = 0 then
    Refuse('a CDATA section cannot be outside the root element');
  CheckCharacters(Value, 'the CDATA section');
  BeforeChild(True);
  Emit('<![CDATA[' + StringReplace(Value, ']]>', ']]]]><![CDATA[>', [rfReplaceAll]) + ']]>');
end;

procedure TXmlWriter.Comment(const Value: string);
begin
  CheckOpen;
  CheckCharacters(Value, 'the comment');
  if (Pos('--', Value) > 0) or ((Value <> '') and (Value[Length(Value)] = '-')) then
    Refuse('a comment cannot contain "--" or end with "-"');
  BeforeChild(False);
  if FState = wsStart then
    FState := wsProlog;
  Emit('<!--' + Value + '-->');
end;

procedure TXmlWriter.ProcessingInstruction(const Target, Data: string);
begin
  CheckOpen;
  if not IsValidName(Target) or (LowerCase(Target) = 'xml') then
    Refuse('"' + Target + '" cannot be a processing instruction target');
  CheckCharacters(Data, 'the processing instruction');
  if Pos('?>', Data) > 0 then
    Refuse('a processing instruction cannot contain "?>"');
  BeforeChild(False);
  if FState = wsStart then
    FState := wsProlog;
  if Data = '' then
    Emit('<?' + Target + '?>')
  else
    Emit('<?' + Target + ' ' + Data + '?>');
end;

procedure TXmlWriter.CharacterReference(CodePoint: LongWord);
begin
  CheckOpen;
  if FDepth = 0 then
    Refuse('a character reference cannot be outside the root element');
  if not IsXmlCharacter(CodePoint) then
    Refuse('U+' + IntToHex(CodePoint, 4) + ' is not a character XML allows');
  BeforeChild(True);
  Emit('&#x' + IntToHex(CodePoint, 1) + ';');
end;

procedure TXmlWriter.Raw(const Value: string);
begin
  CheckOpen;
  if FTagOpen then
    WriteStartTag(False);
  if FDepth > 0 then
    FElements[FDepth - 1].HasText := True;
  Emit(Value);
end;

procedure TXmlWriter.ElementString(const QualifiedName, Value: string);
begin
  StartElement(QualifiedName);
  Text(Value);
  EndElement;
end;

end.
