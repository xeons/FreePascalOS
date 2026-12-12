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
  What the Intl objects share: the base of the service objects
  (Collator, NumberFormat... each a class of its own, the brand checks
  being "is" tests), the Intl.Locale object, and the parts that
  formatToParts and its kin give.
}
unit Js.Intl.Objects;

{$mode objfpc}{$H+}

interface

uses
  Js.Values,
  Js.Heap,
  Js.Objects,
  Js.Intl.LanguageTags;

type
  { An Intl service object. }
  TIntlService = class(TJsObject)
  public
    { The resolved locale (resolvedOptions().locale) and the locale whose
      data it formats with (Js.Intl.LocaleData). }
    Locale: string;
    DataLocale: string;
    { The bound format or compare function, made at the first get. }
    BoundFunction: TJsValue;
    procedure Trace(Tracer: TJsTracer); override;
  end;
  TIntlServiceClass = class of TIntlService;

  TIntlLocale = class(TJsObject)
  public
    Tag: TLanguageTag;
    Text: string;
  end;

  { A part of a formatted string. Source is the range part (startRange,
    endRange, shared) and UnitName the unit of DurationFormat's parts,
    when they are given. }
  TIntlPart = record
    PartType: string;
    Value: string;
    Source: string;
    UnitName: string;
  end;
  TIntlParts = array of TIntlPart;

procedure AddPart(var Parts: TIntlParts; const PartType, Value: string; const Source: string = '');
procedure AppendParts(var Parts: TIntlParts; const More: TIntlParts);
function PartsText(const Parts: TIntlParts): string;
{ The array of the parts' objects: type and value, source and unit when set. }
function PartsArray(R: TJsRealm; const Parts: TIntlParts): TJsValue;

{ OrdinaryCreateFromConstructor for a service object: the prototype from
  NewTarget, Fallback's intrinsic of NewTarget's realm without one. nil
  when getting the prototype threw. }
function NewService(R: TJsRealm; NewTarget: TJsValue; Fallback: TJsIntrinsic;
  ServiceClass: TIntlServiceClass): TIntlService;
{ The brand check of the methods: Value must be a ServiceClass object,
  else a TypeError naming Method. }
function ThisService(R: TJsRealm; Value: TJsValue; ServiceClass: TIntlServiceClass; const Method: string;
  out Service: TIntlService): Boolean;
{ ChainNumberFormat and ChainDateTimeFormat (ECMA-402 legacy
  constructor semantics): when called without new on an object that is
  an instance of Constructor_, the service is kept under the realm's
  fallback symbol of This and This is returned; else the service. }
function ChainLegacyService(R: TJsRealm; This, NewTarget, Constructor_, FallbackSymbol: TJsValue;
  Service: TIntlService): TJsValue;
{ UnwrapNumberFormat and UnwrapDateTimeFormat: This itself, or the
  service kept under the fallback symbol of an instance of Constructor_;
  else a TypeError naming Method. }
function UnwrapService(R: TJsRealm; This, Constructor_, FallbackSymbol: TJsValue; ServiceClass: TIntlServiceClass;
  const Method: string; out Service: TIntlService): Boolean;
{ Puts a string data property of resolvedOptions (none for '').}
procedure PutOption(R: TJsRealm; Target: TJsObject; const Name, Value: string);
procedure PutNumberOption(R: TJsRealm; Target: TJsObject; const Name: string; Value: Integer);
procedure PutBooleanOption(R: TJsRealm; Target: TJsObject; const Name: string; Value: Boolean);

implementation

uses
  Js.Shapes,
  Js.Conversions,
  Js.Operations;

function ChainLegacyService(R: TJsRealm; This, NewTarget, Constructor_, FallbackSymbol: TJsValue;
  Service: TIntlService): TJsValue;
var
  IsInstance: TJsValue;
begin
  Result := JsObjectValue(Service);
  if (NewTarget <> JsUndefined) or not JsIsObject(This) then
    Exit;
  IsInstance := OrdinaryHasInstance(R, Constructor_, This);
  if IsInstance = JsException then
    Exit(JsException);
  if IsInstance <> JsTrue then
    Exit;
  if JsAsObject(This).DefineOwnProperty(R, FallbackSymbol, DataDescriptor(Result, 0), True) < 0 then
    Exit(JsException);
  Result := This;
end;

function UnwrapService(R: TJsRealm; This, Constructor_, FallbackSymbol: TJsValue; ServiceClass: TIntlServiceClass;
  const Method: string; out Service: TIntlService): Boolean;
var
  IsInstance, Inner: TJsValue;
begin
  Service := nil;
  if JsIsObject(This) and not (JsAsObject(This) is ServiceClass) then
  begin
    IsInstance := OrdinaryHasInstance(R, Constructor_, This);
    if IsInstance = JsException then
      Exit(False);
    if IsInstance = JsTrue then
    begin
      Inner := JsAsObject(This).GetValue(R, FallbackSymbol);
      if Inner = JsException then
        Exit(False);
      Exit(ThisService(R, Inner, ServiceClass, Method, Service));
    end;
  end;
  Result := ThisService(R, This, ServiceClass, Method, Service);
end;

procedure TIntlService.Trace(Tracer: TJsTracer);
begin
  inherited Trace(Tracer);
  Tracer.MarkValue(BoundFunction);
end;

procedure AddPart(var Parts: TIntlParts; const PartType, Value: string; const Source: string);
begin
  if Value = '' then
    Exit;
  SetLength(Parts, Length(Parts) + 1);
  Parts[High(Parts)].PartType := PartType;
  Parts[High(Parts)].Value := Value;
  Parts[High(Parts)].Source := Source;
  Parts[High(Parts)].UnitName := '';
end;

procedure AppendParts(var Parts: TIntlParts; const More: TIntlParts);
var
  Index, Start: Integer;
begin
  Start := Length(Parts);
  SetLength(Parts, Start + Length(More));
  for Index := 0 to High(More) do
    Parts[Start + Index] := More[Index];
end;

function PartsText(const Parts: TIntlParts): string;
var
  Index: Integer;
begin
  Result := '';
  for Index := 0 to High(Parts) do
    Result := Result + Parts[Index].Value;
end;

function PartsArray(R: TJsRealm; const Parts: TIntlParts): TJsValue;
var
  Output: TJsArray;
  Item: TJsObject;
  Index: Integer;
begin
  Output := R.NewArray(0);
  for Index := 0 to High(Parts) do
  begin
    Item := R.NewPlainObject;
    Item.CreateDataProperty(R, R.Intern('type'), R.NewString(Parts[Index].PartType));
    Item.CreateDataProperty(R, R.Intern('value'), R.NewString(Parts[Index].Value));
    if Parts[Index].Source <> '' then
      Item.CreateDataProperty(R, R.Intern('source'), R.NewString(Parts[Index].Source));
    if Parts[Index].UnitName <> '' then
      Item.CreateDataProperty(R, R.Intern('unit'), R.NewString(Parts[Index].UnitName));
    Output.CreateDataProperty(R, JsInteger(Index), JsObjectValue(Item));
  end;
  Result := JsObjectValue(Output);
end;

function NewService(R: TJsRealm; NewTarget: TJsValue; Fallback: TJsIntrinsic;
  ServiceClass: TIntlServiceClass): TIntlService;
var
  Prototype: TJsObject;
begin
  Prototype := PrototypeFromConstructor(R, NewTarget, Fallback);
  if Prototype = nil then
    Exit(nil);
  Result := TIntlService(R.NewObjectOfClass(ServiceClass, Prototype, ocObject));
  Result.BoundFunction := JsUndefined;
end;

function ThisService(R: TJsRealm; Value: TJsValue; ServiceClass: TIntlServiceClass; const Method: string;
  out Service: TIntlService): Boolean;
begin
  Service := nil;
  if JsIsObject(Value) and (JsAsObject(Value) is ServiceClass) then
  begin
    Service := TIntlService(JsAsObject(Value));
    Exit(True);
  end;
  R.ThrowTypeError('Method ' + Method + ' called on incompatible receiver');
  Result := False;
end;

procedure PutOption(R: TJsRealm; Target: TJsObject; const Name, Value: string);
begin
  if Value <> '' then
    Target.CreateDataProperty(R, R.Intern(Name), R.NewString(Value));
end;

procedure PutNumberOption(R: TJsRealm; Target: TJsObject; const Name: string; Value: Integer);
begin
  Target.CreateDataProperty(R, R.Intern(Name), JsInteger(Value));
end;

procedure PutBooleanOption(R: TJsRealm; Target: TJsObject; const Name: string; Value: Boolean);
begin
  Target.CreateDataProperty(R, R.Intern(Name), JsBoolean(Value));
end;

end.
