{
  Subresource Integrity (W3C SRI, section 3.3): whether a body matches a
  request's integrity metadata. The metadata is a list of
  "algorithm-base64digest[?options]" items; items with an algorithm
  other than sha256, sha384 and sha512, or whose digest is empty or not
  base64, are ignored, metadata without a
  usable item matches anything, and otherwise the body must match one
  item of the strongest algorithm listed. The digests compare as
  base64 or base64url, with or without padding.
}
unit Web.Fetch.Integrity;

{$mode objfpc}
{$H+}

interface

function BodyMatchesIntegrity(const Body, Metadata: string): Boolean;

implementation

uses
  SysUtils,
  Web.Fetch.CspSources;

type
  TIntegrityItem = record
    Algorithm: string;
    Digest: string;
  end;

function AlgorithmStrength(const Algorithm: string): Integer;
begin
  if Algorithm = 'sha256' then
    Result := 1
  else if Algorithm = 'sha384' then
    Result := 2
  else if Algorithm = 'sha512' then
    Result := 3
  else
    Result := 0;
end;

{ base64url as base64, without padding. }
function ComparableBase64(const Value: string): string;
var
  Index: Integer;
begin
  Result := Value;
  for Index := 1 to Length(Result) do
    if Result[Index] = '-' then
      Result[Index] := '+'
    else if Result[Index] = '_' then
      Result[Index] := '/';
  while (Result <> '') and (Result[Length(Result)] = '=') do
    SetLength(Result, Length(Result) - 1);
end;

{ A digest an item may have: base64 or base64url, padding at the end. }
function IsBase64Digest(const Digest: string): Boolean;
var
  Index, Padding: Integer;
begin
  Padding := 0;
  for Index := 1 to Length(Digest) do
    if Digest[Index] = '=' then
      Inc(Padding)
    else if (Padding > 0) or not (Digest[Index] in ['A'..'Z', 'a'..'z', '0'..'9', '+', '/', '-', '_']) then
      Exit(False);
  Result := (Length(Digest) > Padding) and (Padding <= 2);
end;

function ParseItems(const Metadata: string): specialize TArray<TIntegrityItem>;
var
  Token: string;
  Dash, Question, Count: Integer;
  Item: TIntegrityItem;
begin
  Result := nil;
  Count := 0;
  for Token in Metadata.Split([' ', #9, #10, #12, #13], TStringSplitOptions.ExcludeEmpty) do
  begin
    Dash := Pos('-', Token);
    if Dash = 0 then
      Continue;
    Item.Algorithm := LowerCase(Copy(Token, 1, Dash - 1));
    if AlgorithmStrength(Item.Algorithm) = 0 then
      Continue;
    Item.Digest := Copy(Token, Dash + 1, MaxInt);
    Question := Pos('?', Item.Digest);
    if Question > 0 then
      Item.Digest := Copy(Item.Digest, 1, Question - 1);
    if not IsBase64Digest(Item.Digest) then
      Continue;
    SetLength(Result, Count + 1);
    Result[Count] := Item;
    Inc(Count);
  end;
end;

function BodyMatchesIntegrity(const Body, Metadata: string): Boolean;
var
  Items: specialize TArray<TIntegrityItem>;
  Index, Strongest: Integer;
  Actual: string;
begin
  Items := ParseItems(Metadata);
  if Length(Items) = 0 then
    Exit(True);
  Strongest := 0;
  for Index := 0 to High(Items) do
    if AlgorithmStrength(Items[Index].Algorithm) > Strongest then
      Strongest := AlgorithmStrength(Items[Index].Algorithm);
  Actual := '';
  for Index := 0 to High(Items) do
    if AlgorithmStrength(Items[Index].Algorithm) = Strongest then
    begin
      if Actual = '' then
        Actual := ComparableBase64(CspDigestBase64(Items[Index].Algorithm, Body));
      if ComparableBase64(Items[Index].Digest) = Actual then
        Exit(True);
    end;
  Result := False;
end;

end.
