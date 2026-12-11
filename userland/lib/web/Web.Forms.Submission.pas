{
  The encoding side of form submission (HTML "Form submission
  algorithm"): the form's method and enctype (the submitter's formmethod
  and formenctype first), the encoding it submits in (accept-charset,
  else the document's), and an entry list turned into a query or a
  body: application/x-www-form-urlencoded (percent-encoded after
  encoding), multipart/form-data (RFC 7578, names and values in the
  encoding with character references for what it lacks, files as they
  are) and text/plain. Building the entry list is the caller's: the web
  view and the script bindings keep control state differently.
}
unit Web.Forms.Submission;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Web.Dom,
  Web.Encoding.Labels;

type
  TFormEnctype = (FormEnctypeUrlEncoded, FormEnctypeMultipart, FormEnctypeTextPlain);

  TFormEntry = record
    Name: string;
    { The value of a string entry. }
    Value: string;
    { A file entry (an input type=file): its name, type and bytes. }
    IsFile: Boolean;
    FileName: string;
    FileType: string;
    FileData: string;
  end;

  TFormEntryList = array of TFormEntry;

  TFormBody = record
    { The query (GET) or the body (POST), and the body's Content-Type. }
    Bytes: string;
    ContentType: string;
  end;

procedure AddFormEntry(var List: TFormEntryList; const Name, Value: string);
{ A file input's entry: with no file chosen, an empty file named "" of
  type application/octet-stream. }
procedure AddFormFileEntry(var List: TFormEntryList; const Name, FileName, FileType, FileData: string);
{ "get" (the default), "post" or "dialog". }
function FormMethodOf(Form, Submitter: TElement): string;
function FormEnctypeOf(Form, Submitter: TElement): TFormEnctype;
{ Picking an encoding for the form: the first accept-charset label that
  names an encoding, else the document's; UTF-8 for UTF-16. }
function FormEncodingOf(Form: TElement): TTextEncoding;
{ The entry list encoded for the enctype (a GET form's query is always
  urlencoded: the caller asks for that). }
function EncodeFormEntries(constref List: TFormEntryList; Enctype: TFormEnctype;
  Encoding: TTextEncoding): TFormBody;
{ CR and LF alone or together as CR LF (the entry list's newlines). }
function NormalizeNewlines(const Text: string): string;

implementation

uses
  Url.PercentEncoding,
  Web.Atoms,
  Web.Encoding.Encoders;

procedure AddFormEntry(var List: TFormEntryList; const Name, Value: string);
begin
  SetLength(List, Length(List) + 1);
  List[High(List)] := Default(TFormEntry);
  List[High(List)].Name := Name;
  List[High(List)].Value := Value;
end;

procedure AddFormFileEntry(var List: TFormEntryList; const Name, FileName, FileType, FileData: string);
begin
  SetLength(List, Length(List) + 1);
  List[High(List)] := Default(TFormEntry);
  List[High(List)].Name := Name;
  List[High(List)].IsFile := True;
  List[High(List)].FileName := FileName;
  if FileType = '' then
    List[High(List)].FileType := 'application/octet-stream'
  else
    List[High(List)].FileType := FileType;
  List[High(List)].FileData := FileData;
end;

function SubmitterAttribute(Submitter: TElement; const Name: string; out Value: string): Boolean;
begin
  Result := (Submitter <> nil) and Submitter.HasAttribute(Name);
  if Result then
    Value := Submitter.GetAttribute(Name)
  else
    Value := '';
end;

function FormMethodOf(Form, Submitter: TElement): string;
var
  Value: string;
begin
  if not SubmitterAttribute(Submitter, 'formmethod', Value) then
    Value := Form.AttributeValueOf(AtomMethod);
  Value := LowerCase(Trim(Value));
  if (Value = 'post') or (Value = 'dialog') then
    Result := Value
  else
    Result := 'get';
end;

function FormEnctypeOf(Form, Submitter: TElement): TFormEnctype;
var
  Value: string;
begin
  if not SubmitterAttribute(Submitter, 'formenctype', Value) then
    Value := Form.GetAttribute('enctype');
  Value := LowerCase(Trim(Value));
  if Value = 'multipart/form-data' then
    Result := FormEnctypeMultipart
  else if Value = 'text/plain' then
    Result := FormEnctypeTextPlain
  else
    Result := FormEnctypeUrlEncoded;
end;

function FormEncodingOf(Form: TElement): TTextEncoding;
var
  Labels: string;
  Piece: string;
begin
  Labels := Form.GetAttribute('accept-charset');
  for Piece in Labels.Split([' ', #9, #10, #12, #13], TStringSplitOptions.ExcludeEmpty) do
    if EncodingForLabel(Piece, Result) then
      Exit(OutputEncoding(Result));
  if (Form.OwnerDocument = nil) or not EncodingForLabel(Form.OwnerDocument.CharacterSet, Result) then
    Result := TextEncodingUtf8;
  Result := OutputEncoding(Result);
end;

function NormalizeNewlines(const Text: string): string;
var
  Index: SizeInt;
begin
  if (Pos(#13, Text) = 0) and (Pos(#10, Text) = 0) then
    Exit(Text);
  Result := '';
  Index := 1;
  while Index <= Length(Text) do
  begin
    if Text[Index] = #13 then
    begin
      Result := Result + #13#10;
      if (Index < Length(Text)) and (Text[Index + 1] = #10) then
        Inc(Index);
    end
    else if Text[Index] = #10 then
      Result := Result + #13#10
    else
      Result := Result + Text[Index];
    Inc(Index);
  end;
end;

{ The multipart/form-data escaping of names and file names. }
function EscapeMultipartName(const Text: string): string;
begin
  Result := StringReplace(Text, #10, '%0A', [rfReplaceAll]);
  Result := StringReplace(Result, #13, '%0D', [rfReplaceAll]);
  Result := StringReplace(Result, '"', '%22', [rfReplaceAll]);
end;

function NewBoundary: string;
const
  Digits = '0123456789abcdef';
var
  Index: Integer;
begin
  Result := '----formdata-libweb-';
  for Index := 1 to 24 do
    Result := Result + Digits[Random(16) + 1];
end;

function EncodeUrlEncoded(constref List: TFormEntryList; Encoding: TTextEncoding): string;
var
  Index: Integer;
  Value: string;
begin
  Result := '';
  for Index := 0 to High(List) do
  begin
    if List[Index].IsFile then
      Value := List[Index].FileName
    else
      Value := List[Index].Value;
    if Index > 0 then
      Result := Result + '&';
    Result := Result + PercentEncodeAfterEncoding(Encoding, NormalizeNewlines(List[Index].Name), EncodeForm, True) +
      '=' + PercentEncodeAfterEncoding(Encoding, NormalizeNewlines(Value), EncodeForm, True);
  end;
end;

function EncodeMultipart(constref List: TFormEntryList; Encoding: TTextEncoding; const Boundary: string): string;
var
  Index: Integer;
begin
  Result := '';
  for Index := 0 to High(List) do
  begin
    Result := Result + '--' + Boundary + #13#10'Content-Disposition: form-data; name="' +
      EscapeMultipartName(EncodeText(NormalizeNewlines(List[Index].Name), Encoding)) + '"';
    if List[Index].IsFile then
      Result := Result + '; filename="' + EscapeMultipartName(EncodeText(List[Index].FileName, Encoding)) +
        '"'#13#10'Content-Type: ' + List[Index].FileType + #13#10#13#10 + List[Index].FileData + #13#10
    else
      Result := Result + #13#10#13#10 + EncodeText(NormalizeNewlines(List[Index].Value), Encoding) + #13#10;
  end;
  Result := Result + '--' + Boundary + '--'#13#10;
end;

function EncodeTextPlain(constref List: TFormEntryList; Encoding: TTextEncoding): string;
var
  Index: Integer;
  Value: string;
begin
  Result := '';
  for Index := 0 to High(List) do
  begin
    if List[Index].IsFile then
      Value := List[Index].FileName
    else
      Value := List[Index].Value;
    Result := Result + NormalizeNewlines(List[Index].Name) + '=' + NormalizeNewlines(Value) + #13#10;
  end;
  Result := EncodeText(Result, Encoding);
end;

function EncodeFormEntries(constref List: TFormEntryList; Enctype: TFormEnctype;
  Encoding: TTextEncoding): TFormBody;
var
  Boundary: string;
begin
  case Enctype of
    FormEnctypeMultipart:
      begin
        Boundary := NewBoundary;
        Result.Bytes := EncodeMultipart(List, Encoding, Boundary);
        Result.ContentType := 'multipart/form-data; boundary=' + Boundary;
      end;
    FormEnctypeTextPlain:
      begin
        Result.Bytes := EncodeTextPlain(List, Encoding);
        Result.ContentType := 'text/plain';
      end;
  else
    Result.Bytes := EncodeUrlEncoded(List, Encoding);
    Result.ContentType := 'application/x-www-form-urlencoded';
  end;
end;

end.
