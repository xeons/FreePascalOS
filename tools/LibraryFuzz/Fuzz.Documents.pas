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
  Targets for the text formats: JSON (parsed, written back, parsed
  again), XML (parsed with namespaces and DTD validation collected,
  serialized, canonicalized, a few XPath expressions) and SVG (decoded
  and drawn by libimage's SVG codec).
}
unit Fuzz.Documents;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils;

procedure FuzzJson(const Data: TBytes);
procedure FuzzXml(const Data: TBytes);
procedure FuzzSvg(const Data: TBytes);

implementation

uses
  Fuzz.Runner, Json.Values, Json.Parsing, Json.Writer, Xml.Options, Xml.Dom, Xml.DomBuilder, Xml.Serializer,
  Xml.Canonical, Xml.XPath, Image.Model, Image.Errors, Svg.Images;

function BytesText(const Data: TBytes): RawByteString;
begin
  SetLength(Result, Length(Data));
  if Length(Data) > 0 then
    Move(Data[0], Result[1], Length(Data));
end;

procedure FuzzJson(const Data: TBytes);
var
  Value, Again: TJsonValue;
begin
  if not TryParseJson(BytesText(Data), Value) then
    Exit;
  try
    if TryParseJson(Value.ToJson, Again) then
      Again.Free;
  finally
    Value.Free;
  end;
end;

procedure FuzzXml(const Data: TBytes);
const
  Expressions: array[0..3] of string = ('//*', '//@*', 'count(//text())', 'string(/*[1]/*[last()])');
var
  Options: TXmlParserOptions;
  Document: TXmlDocument;
  Expression: string;
  Evaluator: TXPathEvaluator;
begin
  Options := DefaultXmlParserOptions;
  Options.Validate := True;
  Options.CollectValidityErrors := True;
  Document := nil;
  try
    Document := ParseXmlDocument(BytesText(Data), Options);
  except
    on E: Exception do
      if IsFinding(E) then
        raise
      else
        Exit;
  end;
  try
    SerializeXml(Document);
    CanonicalizeXml(Document, cmInclusive, True);
    Evaluator := TXPathEvaluator.Create;
    try
      for Expression in Expressions do
        try
          Evaluator.EvaluateString(Expression, Document);
        except
          on E: Exception do
            if IsFinding(E) then
              raise;
        end;
    finally
      Evaluator.Free;
    end;
  finally
    Document.Free;
  end;
end;

procedure FuzzSvg(const Data: TBytes);
var
  Picture: TImage;
begin
  Picture := DecodeSvgImage(Data);
  Picture.Free;
end;

end.
