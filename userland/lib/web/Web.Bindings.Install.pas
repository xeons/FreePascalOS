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
  Makes the interface objects of a context from the tables (WebIDL 3.7):
  per interface a host class (constructor on the global object, its
  prototype chained to the parent's), constants on both, attributes as
  accessor pairs and operations as methods on the prototype (static ones
  on the constructor), stringifiers, iterable declarations. The window's
  own members ([Global]) go on the global object, whose prototype becomes
  Window.prototype; its [LegacyUnforgeable] ones are not configurable.

  Interfaces are made when first needed (a wrapper of one, or a script
  reading its name on the global object, which holds an accessor until
  then): a page uses a few dozen of the hundred or so, and each costs
  its prototype, accessor pairs and functions.
}
unit Web.Bindings.Install;

{$mode objfpc}
{$H+}

interface

uses
  Web.Bindings.Context;

procedure InstallBindings(Context: TBindingContext);

implementation

uses
  SysUtils,
  Classes,
  Js.Values,
  Js.Symbols,
  Js.Shapes,
  Js.Objects,
  Js.Functions,
  Js.Operations,
  Js.Engine,
  Js.LazyMembers,
  Web.Atoms,
  Web.Bindings.Types,
  Web.Bindings.Tables,
  Web.Bindings.Dispatch,
  Web.Bindings.Exotic,
  Web.Bindings.CssProperties,
  Web.Bindings.WindowNames;

function NewFunction(Context: TBindingContext; const Name: string; Callback: TJsNativeCallback; Length: Integer;
  InterfaceId: Integer; Data: Pointer): TJsNativeFunction;
begin
  Result := NewNativeFunction(Context.Engine.Realm, Name, Callback, Length, InterfaceId);
  Result.HostData := Data;
end;

{ Defines one member on Target: the prototype, the constructor (static
  members and constants) or the global object (the window's members). }
procedure InstallMember(Context: TBindingContext; InterfaceId: Integer; Member: PBindingMember; Target: TJsObject;
  IsGlobal: Boolean);
var
  R: TJsRealm;
  Index: Integer;
  Getter, Setter: TJsValue;
  Flags: Byte;
  Length: Integer;
  Name: string;
begin
  R := Context.Engine.Realm;
  Name := string(Member^.Name);
  case Member^.Kind of
    mkConstant:
      Target.DefineData(R, R.Intern(Name), JsNumber(Member^.Value), PropertyEnumerable);
    mkEventHandler:
      begin
        { One pair of functions per handler name serves every interface
          (they work on any event target). }
        if Context.EventHandlerAccessors = nil then
        begin
          Context.EventHandlerAccessors := TStringList.Create;
          Context.EventHandlerAccessors.Sorted := True;
        end;
        Index := Context.EventHandlerAccessors.IndexOf(Name);
        if Index < 0 then
        begin
          Getter := JsObjectValue(NewFunction(Context, 'get ' + Name, @GetterEntry, 0, InterfaceEventTarget, Member));
          Setter := JsObjectValue(NewFunction(Context, 'set ' + Name, @SetterEntry, 1, InterfaceEventTarget, Member));
          Index := Context.EventHandlerAccessors.AddObject(Name, TObject(JsAsObject(Getter)));
          Context.EventHandlerAccessors.Objects[Index] := TObject(JsAsObject(Getter));
          Context.EventHandlerAccessors.AddObject(Name + '=', TObject(JsAsObject(Setter)));
        end
        else
        begin
          Getter := JsObjectValue(TJsObject(Context.EventHandlerAccessors.Objects[Index]));
          Setter := JsObjectValue(TJsObject(Context.EventHandlerAccessors.Objects[
            Context.EventHandlerAccessors.IndexOf(Name + '=')]));
        end;
        Flags := PropertyEnumerable or PropertyConfigurable;
        Target.DefineAccessor(R, R.Intern(Name), Getter, Setter, Flags);
      end;
    mkAttribute, mkReflected:
      begin
        Getter := JsObjectValue(NewFunction(Context, 'get ' + Name, @GetterEntry, 0, InterfaceId, Member));
        if ((Member^.Flags and MemberReadonly) = 0) or
          ((Member^.Flags and (MemberPutForwards or MemberReplaceable)) <> 0) then
          Setter := JsObjectValue(NewFunction(Context, 'set ' + Name, @SetterEntry, 1, InterfaceId, Member))
        else
          Setter := JsUndefined;
        Flags := PropertyEnumerable or PropertyConfigurable;
        if IsGlobal and ((Member^.Flags and MemberUnforgeable) <> 0) then
          Flags := PropertyEnumerable;
        Target.DefineAccessor(R, R.Intern(Name), Getter, Setter, Flags);
      end;
    mkOperation:
      begin
        { WebIDL 3.7.7: the shortest overload's required arguments. }
        Length := BindingOverloads[Member^.FirstOverload].RequiredCount;
        for Index := 1 to Member^.OverloadCount - 1 do
          if BindingOverloads[Member^.FirstOverload + Index].RequiredCount < Length then
            Length := BindingOverloads[Member^.FirstOverload + Index].RequiredCount;
        Target.DefineData(R, R.Intern(Name),
          JsObjectValue(NewFunction(Context, Name, @OperationEntry, Length, InterfaceId, Member)), PropertyDefault);
      end;
    mkStringifier:
      Target.DefineData(R, R.Intern('toString'),
        JsObjectValue(NewFunction(Context, 'toString', @StringifierEntry, 0, InterfaceId, Member)), PropertyDefault);
  end;
end;

{ The toString of a stringifier attribute. }
procedure InstallAttributeStringifier(Context: TBindingContext; InterfaceId: Integer; Member: PBindingMember;
  Prototype: TJsObject);
var
  R: TJsRealm;
begin
  R := Context.Engine.Realm;
  Prototype.DefineData(R, R.Intern('toString'),
    JsObjectValue(NewFunction(Context, 'toString', @GetterEntry, 0, InterfaceId, Member)), PropertyDefault);
end;

type
  { An interface's members on its prototype (the window's on the global
    object), made the first time a script looks one up. }
  TInterfaceMemberTable = class(TJsMemberTable)
  public
    InterfaceId: Integer;
    IsGlobal: Boolean;
    { Per entry: the member (an index into BindingMembers), and whether
      the entry is the toString of a stringifier attribute. }
    MemberIndexes: array of Integer;
    AttributeStringifiers: array of Boolean;
    procedure AddMember(const Name: AnsiString; MemberIndex: Integer; IsStringifier: Boolean);
    procedure Make(R: TJsRealm; Target: TJsObject; Index: Integer; const Members: TJsLazyMemberSet); override;
  end;

  { The interface objects on the global object, made the first time a
    script reads their name (or a wrapper needs one). }
  TInterfaceNameTable = class(TJsMemberTable)
  public
    InterfaceIds: array of Integer;
    procedure AddInterfaceName(const Name: AnsiString; InterfaceId: Integer);
    procedure Make(R: TJsRealm; Target: TJsObject; Index: Integer; const Members: TJsLazyMemberSet); override;
  end;

var
  { Built once for the process (they hold no realm's values). }
  InterfaceMemberTables: array of TInterfaceMemberTable;
  InterfaceNames: TInterfaceNameTable;

procedure TInterfaceMemberTable.AddMember(const Name: AnsiString; MemberIndex: Integer; IsStringifier: Boolean);
var
  Index: Integer;
begin
  Index := IndexOfName(Name);
  if Index < 0 then
  begin
    Index := AddName(Name);
    SetLength(MemberIndexes, Index + 1);
    SetLength(AttributeStringifiers, Index + 1);
  end;
  MemberIndexes[Index] := MemberIndex;
  AttributeStringifiers[Index] := IsStringifier;
end;

procedure TInterfaceMemberTable.Make(R: TJsRealm; Target: TJsObject; Index: Integer;
  const Members: TJsLazyMemberSet);
var
  Context: TBindingContext;
  Member: PBindingMember;
begin
  Context := ContextOfRealm(R);
  Member := @BindingMembers[MemberIndexes[Index]];
  if AttributeStringifiers[Index] then
    InstallAttributeStringifier(Context, InterfaceId, Member, Target)
  else
    InstallMember(Context, InterfaceId, Member, Target, IsGlobal);
end;

procedure TInterfaceNameTable.AddInterfaceName(const Name: AnsiString; InterfaceId: Integer);
var
  Index: Integer;
begin
  Index := AddName(Name);
  SetLength(InterfaceIds, Index + 1);
  InterfaceIds[Index] := InterfaceId;
end;

procedure TInterfaceNameTable.Make(R: TJsRealm; Target: TJsObject; Index: Integer;
  const Members: TJsLazyMemberSet);
begin
  ContextOfRealm(R).EnsureInterface(InterfaceIds[Index]);
end;

{ Whether the member goes on the prototype (or the global object) when
  first used, rather than on the constructor at once. }
function IsLazyMember(Member: PBindingMember; IsGlobal: Boolean): Boolean;
begin
  Result := ((Member^.Flags and (MemberHidden or MemberStatic)) = 0) and
    not (IsGlobal and (Member^.Kind = mkConstant));
end;

procedure BuildMemberTables;
var
  InterfaceId, MemberIndex: Integer;
  Info: PBindingInterface;
  Table: TInterfaceMemberTable;
  Member: PBindingMember;
begin
  SetLength(InterfaceMemberTables, InterfaceCount);
  InterfaceNames := TInterfaceNameTable.Create;
  for InterfaceId := 0 to InterfaceCount - 1 do
  begin
    Info := @BindingInterfaces[InterfaceId];
    Table := TInterfaceMemberTable.Create;
    Table.InterfaceId := InterfaceId;
    Table.IsGlobal := (Info^.Flags and InterfaceGlobal) <> 0;
    for MemberIndex := Info^.FirstMember to Info^.FirstMember + Info^.MemberCount - 1 do
    begin
      Member := @BindingMembers[MemberIndex];
      if not IsLazyMember(Member, Table.IsGlobal) then
        Continue;
      case Member^.Kind of
        mkStringifier:
          Table.AddMember('toString', MemberIndex, False);
        mkAttribute, mkReflected:
          begin
            Table.AddMember(AnsiString(Member^.Name), MemberIndex, False);
            if (Member^.Flags and MemberStringifier) <> 0 then
              Table.AddMember('toString', MemberIndex, True);
          end;
      else
        Table.AddMember(AnsiString(Member^.Name), MemberIndex, False);
      end;
    end;
    InterfaceMemberTables[InterfaceId] := Table;
    InterfaceNames.AddInterfaceName(AnsiString(Info^.Name), InterfaceId);
    if Info^.Alias <> nil then
      InterfaceNames.AddInterfaceName(AnsiString(Info^.Alias), InterfaceId);
  end;
end;

procedure FreeMemberTables;
var
  InterfaceId: Integer;
begin
  for InterfaceId := 0 to High(InterfaceMemberTables) do
    InterfaceMemberTables[InterfaceId].Free;
  InterfaceMemberTables := nil;
  FreeAndNil(InterfaceNames);
end;

function DefinesOwnIndexedGetter(Info: PBindingInterface): Boolean;
begin
  Result := (Info^.Flags and InterfaceIndexed) <> 0;
  if Result and (Info^.Parent >= 0) then
    Result := (BindingInterfaces[Info^.Parent].Flags and InterfaceIndexed) = 0;
end;

procedure InstallIterable(Context: TBindingContext; Info: PBindingInterface; InterfaceId: Integer;
  Prototype: TJsObject);
const
  PairNames: array[0..3] of string = ('entries', 'keys', 'values', 'forEach');
var
  R: TJsRealm;
  ArrayPrototype: TJsObject;
  Index: Integer;
  Method: TJsNativeFunction;
begin
  R := Context.Engine.Realm;
  if (Info^.Flags and InterfaceValueIterable) <> 0 then
  begin
    ArrayPrototype := R.Intrinsics[inArrayPrototype];
    for Index := 0 to 3 do
      Prototype.DefineData(R, R.Intern(PairNames[Index]), ArrayPrototype.GetValue(R, R.Intern(PairNames[Index])),
        PropertyDefault);
    Prototype.DefineData(R, R.Runtime.SymbolValue(wsIterator), JsObjectValue(R.Intrinsics[inArrayValues]),
      PropertyHidden);
  end
  else if (Info^.Flags and InterfacePairIterable) <> 0 then
  begin
    for Index := 0 to 3 do
    begin
      if Index = 3 then
        Method := NewFunction(Context, PairNames[Index], @PairIterationEntry, 1, InterfaceId, Pointer(PtrInt(Index)))
      else
        Method := NewFunction(Context, PairNames[Index], @PairIterationEntry, 0, InterfaceId, Pointer(PtrInt(Index)));
      Prototype.DefineData(R, R.Intern(PairNames[Index]), JsObjectValue(Method), PropertyDefault);
      if Index = 0 then
        Prototype.DefineData(R, R.Runtime.SymbolValue(wsIterator), JsObjectValue(Method), PropertyHidden);
    end;
  end
  else if DefinesOwnIndexedGetter(Info) then
    { WebIDL: an interface with its own indexed property getter (and a
      length) iterates as an array does: for...of over an HTMLCollection. }
    Prototype.DefineData(R, R.Runtime.SymbolValue(wsIterator), JsObjectValue(R.Intrinsics[inArrayValues]),
      PropertyHidden);
end;

procedure InstallInterface(Context: TBindingContext; InterfaceId: Integer); forward;

{ Makes the interface objects of InterfaceId (and its parents first). }
procedure InstallInterface(Context: TBindingContext; InterfaceId: Integer);
var
  R: TJsRealm;
  Index: Integer;
  Info: PBindingInterface;
  Binding: TBindingClass;
  Parent: TJsHostClass;
  Callback: TJsNativeCallback;
  Prototype, Global: TJsObject;
  Member: PBindingMember;
  IsGlobal: Boolean;
begin
  R := Context.Engine.Realm;
  Global := Context.Engine.GlobalObject;
  Info := @BindingInterfaces[InterfaceId];
  Binding := Context.InterfaceClasses[InterfaceId];
  if Binding.HostClass <> nil then
    Exit;
  if Info^.Parent >= 0 then
    Parent := Context.EnsureInterface(Info^.Parent).HostClass
  else
    Parent := nil;
  if (Info^.Flags and InterfaceHasConstructor) <> 0 then
    Callback := @ConstructorEntry
  else
    Callback := nil;
  { The constructor takes the place of the lazy name. }
  TJsLazyMembersObject(Global).MarkMemberMade(R.Intern(string(Info^.Name)));
  if Info^.Alias <> nil then
    TJsLazyMembersObject(Global).MarkMemberMade(R.Intern(string(Info^.Alias)));
  Binding.HostClass := Context.Engine.DefineClass(string(Info^.Name), Callback, Info^.ConstructorLength, Parent);
  Binding.HostClass.Tracer := @Binding.TraceNative;
  Binding.HostClass.Constructor_.Magic := InterfaceId;
  Prototype := Binding.HostClass.Prototype;
  if (Info^.Flags and InterfaceExceptionLike) <> 0 then
    Prototype.Proto := R.Intrinsics[inErrorPrototype];
  IsGlobal := (Info^.Flags and InterfaceGlobal) <> 0;
  { Static members and constants on the constructor now; the rest when
    first used (constants of the window's interface on its prototype). }
  for Index := Info^.FirstMember to Info^.FirstMember + Info^.MemberCount - 1 do
  begin
    Member := @BindingMembers[Index];
    if (Member^.Flags and MemberHidden) <> 0 then
      Continue;
    if ((Member^.Flags and MemberStatic) <> 0) or (Member^.Kind = mkConstant) then
      InstallMember(Context, InterfaceId, Member, Binding.HostClass.Constructor_, False);
    if IsGlobal and (Member^.Kind = mkConstant) then
      InstallMember(Context, InterfaceId, Member, Prototype, False);
  end;
  if IsGlobal then
    TJsLazyMembersObject(Global).AddMemberTable(InterfaceMemberTables[InterfaceId])
  else
    TJsLazyMembersObject(Prototype).AddMemberTable(InterfaceMemberTables[InterfaceId]);
  { CSSOM: the CSS properties are attributes of CSSStyleProperties. }
  if InterfaceId = InterfaceCSSStyleProperties then
    AddCssPropertyMembers(Context, Prototype);
  InstallIterable(Context, Info, InterfaceId, Prototype);
  if Info^.Alias <> nil then
    Global.DefineData(R, R.Intern(string(Info^.Alias)), JsObjectValue(Binding.HostClass.Constructor_),
      PropertyHidden);
  if IsGlobal then
  begin
    InstallWindowNamedProperties(Context, Prototype);
    Global.Proto := Prototype;
    R.Runtime.PrototypeEpoch := R.Runtime.PrototypeEpoch + 1;
  end;
end;

procedure InstallBindings(Context: TBindingContext);
var
  InterfaceId, Index: Integer;
  Info: PBindingInterface;
  Binding: TBindingClass;
  Atom: TAtom;
begin
  SetLength(Context.InterfaceClasses, InterfaceCount);
  SetLength(Context.InterfaceParents, InterfaceCount);
  Context.IndexedWrapperClass := TIndexedWrapper;
  Context.InterfaceInstaller := @InstallInterface;
  for InterfaceId := 0 to InterfaceCount - 1 do
  begin
    Info := @BindingInterfaces[InterfaceId];
    Context.InterfaceParents[InterfaceId] := Info^.Parent;
    Binding := TBindingClass.Create;
    Binding.Context := Context;
    Binding.InterfaceId := InterfaceId;
    Binding.Flags := Info^.Flags;
    Binding.CacheSlotCount := Info^.CacheSlotCount;
    Context.InterfaceClasses[InterfaceId] := Binding;
  end;
  TJsLazyMembersObject(Context.Engine.GlobalObject).AddMemberTable(InterfaceNames);
  { The window's members are the global object's own. }
  Context.EnsureInterface(InterfaceWindow);
  for Index := Low(BindingElementInterfaces) to High(BindingElementInterfaces) do
  begin
    Atom := Atomize(string(BindingElementInterfaces[Index].LocalName));
    if Atom >= LongWord(Length(Context.ElementInterfaces)) then
    begin
      InterfaceId := Length(Context.ElementInterfaces);
      SetLength(Context.ElementInterfaces, Atom + 64);
      while InterfaceId < Length(Context.ElementInterfaces) do
      begin
        Context.ElementInterfaces[InterfaceId] := -1;
        Inc(InterfaceId);
      end;
    end;
    Context.ElementInterfaces[Atom] := BindingElementInterfaces[Index].InterfaceId;
  end;
end;

initialization
  BuildMemberTables;
finalization
  FreeMemberTables;
end.
