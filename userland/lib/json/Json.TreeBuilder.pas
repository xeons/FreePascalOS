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
  Tokens to values: the scanner's tokens, one at a time, built into a
  tree with a stack of the containers still open (no recursion). A key
  that comes twice in an object is dealt with here, as the reader's
  options say: an error, the first value kept (the second built and
  thrown away), or the last value kept in the first one's place.
}
unit Json.TreeBuilder;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Json.Errors,
  Json.Options,
  Json.Scanner,
  Json.Values;

type
  TJsonTreeBuilder = class
  private
    FPolicy: TJsonDuplicateKeyPolicy;
    { Open containers; Detached ones are a duplicate's value, freed when
      they close. }
    FOpen: array of TJsonValue;
    FDetached: array of Boolean;
    FKeys: array of string;
    FDiscardNext: array of Boolean;
    FDepth: Integer;
    FDone: TJsonValue;
    procedure Attach(Value: TJsonValue; IsContainer: Boolean);
  public
    constructor Create(Policy: TJsonDuplicateKeyPolicy);
    destructor Destroy; override;
    { Builds the scanner's current token in; True when it completed a
      top-level value, which TakeValue then hands over. }
    function Take(Scanner: TJsonScanner): Boolean;
    function TakeValue: TJsonValue;
    { Throws away what is half built. }
    procedure Reset;
  end;

implementation

constructor TJsonTreeBuilder.Create(Policy: TJsonDuplicateKeyPolicy);
begin
  inherited Create;
  FPolicy := Policy;
end;

destructor TJsonTreeBuilder.Destroy;
begin
  Reset;
  inherited Destroy;
end;

procedure TJsonTreeBuilder.Reset;
var
  Level: Integer;
begin
  { The bottom of the stack holds everything attached; detached
    containers are freed on their own. }
  for Level := FDepth - 1 downto 1 do
    if FDetached[Level] then
      FOpen[Level].Free;
  if FDepth > 0 then
    FOpen[0].Free;
  FDepth := 0;
  FreeAndNil(FDone);
end;

function TJsonTreeBuilder.TakeValue: TJsonValue;
begin
  Result := FDone;
  FDone := nil;
end;

procedure TJsonTreeBuilder.Attach(Value: TJsonValue; IsContainer: Boolean);
var
  Parent: TJsonValue;
  Detached: Boolean;
begin
  Detached := False;
  if FDepth > 0 then
  begin
    Parent := FOpen[FDepth - 1];
    if Parent.Kind = jvkArray then
      TJsonArray(Parent).Add(Value)
    else if FDiscardNext[FDepth - 1] then
    begin
      FDiscardNext[FDepth - 1] := False;
      Detached := True;
    end
    else
      TJsonObject(Parent).Put(FKeys[FDepth - 1], Value);
  end;
  if IsContainer then
  begin
    if FDepth >= Length(FOpen) then
    begin
      SetLength(FOpen, FDepth * 2 + 16);
      SetLength(FDetached, FDepth * 2 + 16);
      SetLength(FKeys, FDepth * 2 + 16);
      SetLength(FDiscardNext, FDepth * 2 + 16);
    end;
    FOpen[FDepth] := Value;
    FDetached[FDepth] := Detached;
    FKeys[FDepth] := '';
    FDiscardNext[FDepth] := False;
    Inc(FDepth);
  end
  else if Detached then
    Value.Free
  else if FDepth = 0 then
    FDone := Value;
end;

function TJsonTreeBuilder.Take(Scanner: TJsonScanner): Boolean;
var
  Closed: TJsonValue;
  WasDetached: Boolean;
  Parent: TJsonObject;
begin
  Result := False;
  case Scanner.Token of
    jtBeginObject: Attach(TJsonObject.Create, True);
    jtBeginArray: Attach(TJsonArray.Create, True);
    jtEndObject, jtEndArray:
      begin
        Dec(FDepth);
        Closed := FOpen[FDepth];
        WasDetached := FDetached[FDepth];
        FOpen[FDepth] := nil;
        FKeys[FDepth] := '';
        if WasDetached then
          Closed.Free
        else if FDepth = 0 then
        begin
          FDone := Closed;
          Result := True;
        end;
      end;
    jtKey:
      begin
        Parent := TJsonObject(FOpen[FDepth - 1]);
        FKeys[FDepth - 1] := Scanner.StringValue;
        FDiscardNext[FDepth - 1] := False;
        if Parent.Contains(Scanner.StringValue) then
          case FPolicy of
            dkpError:
              raise EJsonParseError.CreateAt(Scanner.TokenPosition,
                Format('the key "%s" comes twice in an object', [Scanner.StringValue]));
            dkpKeepFirst:
              FDiscardNext[FDepth - 1] := True;
          end;
      end;
    jtString:
      begin
        Attach(TJsonString.Create(Scanner.StringValue), False);
        Result := FDepth = 0;
      end;
    jtNumber:
      begin
        Attach(TJsonNumber.Create(Scanner.Number), False);
        Result := FDepth = 0;
      end;
    jtTrue, jtFalse:
      begin
        Attach(TJsonBoolean.Create(Scanner.Token = jtTrue), False);
        Result := FDepth = 0;
      end;
    jtNull:
      begin
        Attach(TJsonNull.Create, False);
        Result := FDepth = 0;
      end;
  end;
end;

end.
