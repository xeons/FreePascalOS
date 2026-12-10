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

  Translated from uBlock Origin (https://github.com/gorhill/uBlock),
  Copyright (C) 2014-present Raymond Hill, under the GNU General Public
  License version 3 (static-filtering-parser.js: ExtSelectorCompiler).
}

{
  Procedural cosmetic selectors compiled (uBO's ExtSelectorCompiler):
  "div.ad:has-text(/Sponsored/):upward(2)" is the CSS "div.ad", then a
  task keeping the nodes whose text matches, then one taking their
  grandparents. CSS between operators becomes a "spath" task (a query
  from each node); ":has()" and ":not()" stay CSS unless what they hold
  is procedural. The action at the end (":remove()", ":style()",
  ":remove-attr()", ":remove-class()") says what is done with the
  nodes; without one they are hidden.

  The operators: has-text, if/has, if-not/not, matches-attr,
  matches-css (-before, -after), matches-media, matches-path,
  matches-prop, min-text-length, others, shadow, spath, upward,
  watch-attr, xpath; and the ABP/AdGuard names uBO takes
  (-abp-has, -abp-contains, contains, nth-ancestor, watch-attrs).
}
unit WebView.ProceduralCompiler;

{$mode objfpc}
{$H+}
{$modeswitch advancedrecords}

interface

uses
  SysUtils,
  ContentBlocking.RegexFilters;

type
  TProceduralTaskKind = (TaskVoid, TaskHasText, TaskIf, TaskIfNot, TaskMatchesAttr, TaskMatchesCss,
    TaskMatchesMedia, TaskMatchesPath, TaskMatchesProp, TaskMinTextLength, TaskOthers, TaskShadow,
    TaskSpath, TaskUpward, TaskWatchAttr, TaskXpath);

  TProceduralAction = (ActionHide, ActionStyle, ActionRemove, ActionRemoveAttr, ActionRemoveClass);

  { uBO's regexFromString: "/source/flags" is a regex, other text a
    literal (the whole text when Exact). }
  TTextPattern = record
    Literal: string;
    Exact: Boolean;
    MatchesAll: Boolean;
    Regex: TCompiledRegex;
    function Matches(const Text: string): Boolean;
  end;

  TProceduralSelector = class;

  TProceduralTask = record
    Kind: TProceduralTaskKind;
    { The selector (spath, shadow, upward), media query, XPath, CSS
      property name, or the attribute list (watch-attr). }
    Text: string;
    { ::before or ::after for matches-css. }
    Pseudo: string;
    { Upward's count, min-text-length's minimum. }
    Number: Integer;
    { has-text, matches-path, matches-css's value; matches-attr's and
      matches-prop's name. }
    Pattern: TTextPattern;
    { matches-attr's and matches-prop's value. }
    ValuePattern: TTextPattern;
    { if and if-not. }
    Nested: TProceduralSelector;
  end;
  TProceduralTaskArray = array of TProceduralTask;

  TProceduralSelector = class
  private
    FSelector: string;
    FTasks: TProceduralTaskArray;
    FAction: TProceduralAction;
    FActionText: string;
    FActionPattern: TTextPattern;
    FRaw: string;
  public
    destructor Destroy; override;
    { The CSS the nodes start from ('': the root itself). }
    property Selector: string read FSelector;
    property Tasks: TProceduralTaskArray read FTasks;
    property Action: TProceduralAction read FAction;
    { :style()'s declarations, :remove-attr()'s and :remove-class()'s
      argument. }
    property ActionText: string read FActionText;
    property ActionPattern: TTextPattern read FActionPattern;
    property Raw: string read FRaw;
    { A task watches attributes (watch-attr): attribute changes run the
      selector again. }
    function WatchesAttributes: Boolean;
    { It needs styles (matches-css). }
    function NeedsStyles: Boolean;
  end;

{ The selector Raw compiles to; nil when it is not a valid one. Nested
  selectors (inside :has()) may start with a combinator. }
function CompileProceduralSelector(const Raw: string; Nested: Boolean = False): TProceduralSelector;
{ uBO's regexFromString. }
function TextPatternOf(const Text: string; Exact: Boolean): TTextPattern;
procedure FreeTextPattern(var Pattern: TTextPattern);
{ Whether Raw holds a procedural operator or action (else it is CSS). }
function HasProceduralOperator(const Raw: string): Boolean;

implementation

const
  IdentifierCharacters = ['a'..'z', 'A'..'Z', '0'..'9', '-', '_'];

function EscapeForRegex(const Text: string): string;
var
  Index: Integer;
begin
  Result := '';
  for Index := 1 to Length(Text) do
  begin
    if Text[Index] in ['.', '*', '+', '?', '^', '$', '{', '}', '(', ')', '|', '[', ']', '\'] then
      Result := Result + '\';
    Result := Result + Text[Index];
  end;
end;

function TTextPattern.Matches(const Text: string): Boolean;
begin
  if MatchesAll then
    Exit(True);
  if Regex <> nil then
    Exit(Regex.Test(Text));
  if Exact then
    Result := Text = Literal
  else
    Result := Pos(Literal, Text) > 0;
end;

function TextPatternOf(const Text: string; Exact: Boolean): TTextPattern;
var
  Last: Integer;
  Flags: string;
begin
  Result := Default(TTextPattern);
  if Text = '' then
  begin
    Result.MatchesAll := True;
    Exit;
  end;
  if (Length(Text) > 2) and (Text[1] = '/') then
  begin
    Last := Length(Text);
    while (Last > 1) and (Text[Last] in ['i', 'm', 'u']) do
      Dec(Last);
    if (Last > 2) and (Text[Last] = '/') then
    begin
      Flags := Copy(Text, Last + 1, MaxInt);
      Result.Regex := TCompiledRegex.Compile(Copy(Text, 2, Last - 2), Pos('i', Flags) > 0);
      if Result.Regex <> nil then
        Exit;
    end;
  end;
  Result.Literal := Text;
  Result.Exact := Exact;
end;

procedure FreeTextPattern(var Pattern: TTextPattern);
begin
  FreeAndNil(Pattern.Regex);
end;

destructor TProceduralSelector.Destroy;
var
  Index: Integer;
begin
  for Index := 0 to High(FTasks) do
  begin
    FreeTextPattern(FTasks[Index].Pattern);
    FreeTextPattern(FTasks[Index].ValuePattern);
    FTasks[Index].Nested.Free;
  end;
  FreeTextPattern(FActionPattern);
  inherited Destroy;
end;

function TProceduralSelector.WatchesAttributes: Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(FTasks) do
    if (FTasks[Index].Kind = TaskWatchAttr) or
      ((FTasks[Index].Nested <> nil) and FTasks[Index].Nested.WatchesAttributes) then
      Exit(True);
  Result := False;
end;

function TProceduralSelector.NeedsStyles: Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(FTasks) do
    if (FTasks[Index].Kind = TaskMatchesCss) or
      ((FTasks[Index].Nested <> nil) and FTasks[Index].Nested.NeedsStyles) then
      Exit(True);
  Result := False;
end;

{ The normalized name of a procedural operator or action; '' for one
  that is neither (CSS's own pseudo-classes). }
function OperatorName(const Name: string): string;
begin
  Result := LowerCase(Name);
  if (Result = '-abp-contains') or (Result = 'contains') then
    Exit('has-text');
  if Result = '-abp-has' then
    Exit('has');
  if Result = 'nth-ancestor' then
    Exit('upward');
  if Result = 'watch-attrs' then
    Exit('watch-attr');
  case Result of
    'has', 'not', 'has-text', 'if', 'if-not', 'matches-attr', 'matches-css', 'matches-css-after',
    'matches-css-before', 'matches-media', 'matches-path', 'matches-prop', 'min-text-length', 'others',
    'shadow', 'upward', 'watch-attr', 'xpath', 'remove', 'remove-attr', 'remove-class', 'style':
      ;
  else
    Result := '';
  end;
end;

function IsActionName(const Name: string): Boolean;
begin
  Result := (Name = 'remove') or (Name = 'remove-attr') or (Name = 'remove-class') or (Name = 'style');
end;

{ The end of the bracketed run opening at Start (its "(" or "["): the
  index of its closing character, quotes and backslashes heeded; 0 when
  it does not close. }
function ClosingIndex(const Text: string; Start: Integer): Integer;
var
  Depth, Index: Integer;
  Quote: Char;
begin
  Depth := 0;
  Quote := #0;
  Index := Start;
  while Index <= Length(Text) do
  begin
    if Text[Index] = '\' then
      Inc(Index)
    else if Quote <> #0 then
    begin
      if Text[Index] = Quote then
        Quote := #0;
    end
    else
      case Text[Index] of
        '"', '''':
          Quote := Text[Index];
        '(', '[':
          Inc(Depth);
        ')', ']':
          begin
            Dec(Depth);
            if Depth = 0 then
              Exit(Index);
          end;
      end;
    Inc(Index);
  end;
  Result := 0;
end;

function HasProceduralOperator(const Raw: string): Boolean;
var
  Index, NameEnd, Closing: Integer;
  Name: string;
begin
  Index := 1;
  while Index <= Length(Raw) do
  begin
    case Raw[Index] of
      '\':
        Inc(Index);
      '"', '''', '[':
        begin
          if Raw[Index] = '[' then
            Closing := ClosingIndex(Raw, Index)
          else
          begin
            Closing := Index + 1;
            while (Closing <= Length(Raw)) and (Raw[Closing] <> Raw[Index]) do
              Inc(Closing);
          end;
          if Closing = 0 then
            Exit(False);
          Index := Closing;
        end;
      ':':
        begin
          NameEnd := Index + 1;
          while (NameEnd <= Length(Raw)) and (Raw[NameEnd] in IdentifierCharacters) do
            Inc(NameEnd);
          Name := OperatorName(Copy(Raw, Index + 1, NameEnd - Index - 1));
          if (NameEnd <= Length(Raw)) and (Raw[NameEnd] = '(') and (Name <> '') then
          begin
            Closing := ClosingIndex(Raw, NameEnd);
            if Closing = 0 then
              Exit(False);
            if (Name <> 'has') and (Name <> 'not') then
              Exit(True);
            if HasProceduralOperator(Copy(Raw, NameEnd + 1, Closing - NameEnd - 1)) then
              Exit(True);
            Index := Closing;
          end;
        end;
    end;
    Inc(Index);
  end;
  Result := False;
end;

{ uBO's unquoteString: a quoted argument's text (with its escapes
  undone); False when something follows the closing quote. }
function UnquoteArgument(const Text: string; out Unquoted: string): Boolean;
var
  Index: Integer;
  Quote: Char;
begin
  Unquoted := Text;
  if (Text = '') or not (Text[1] in ['"', '''']) then
    Exit(True);
  Quote := Text[1];
  Unquoted := '';
  Index := 2;
  while Index <= Length(Text) do
  begin
    if Text[Index] = Quote then
      Exit(Index = Length(Text));
    if (Text[Index] = '\') and (Index < Length(Text)) then
    begin
      Inc(Index);
      if not (Text[Index] in ['\', Quote]) then
        Unquoted := Unquoted + '\';
    end;
    Unquoted := Unquoted + Text[Index];
    Inc(Index);
  end;
  Result := True;
end;

{ uBO's compileMatchAttrArgument: "name=value", quotes allowed. }
function SplitAttributeArgument(const Text: string; out Name, Value: string): Boolean;
var
  Unquoted: string;
  Equals, Index: Integer;
begin
  Name := '';
  Value := '';
  if Text = '' then
    Exit(False);
  if UnquoteArgument(Text, Unquoted) then
  begin
    Equals := Pos('=', Unquoted);
    if Equals = 0 then
      Name := Unquoted
    else
    begin
      Name := Copy(Unquoted, 1, Equals - 1);
      Value := Copy(Unquoted, Equals + 1, MaxInt);
    end;
  end
  else
  begin
    { "name"=value: the quoted name's end. }
    Index := 2;
    while (Index <= Length(Text)) and (Text[Index] <> Text[1]) do
    begin
      if Text[Index] = '\' then
        Inc(Index);
      Inc(Index);
    end;
    if (Index >= Length(Text)) or (Text[Index + 1] <> '=') then
      Exit(False);
    UnquoteArgument(Copy(Text, 1, Index), Name);
    Value := Copy(Text, Index + 2, MaxInt);
    if not UnquoteArgument(Value, Unquoted) then
      Exit(False);
    Value := Unquoted;
    Exit(Name <> '');
  end;
  if Value <> '' then
  begin
    if not UnquoteArgument(Value, Unquoted) then
      Exit(False);
    Value := Unquoted;
  end;
  Result := Name <> '';
end;

{ uBO's compileCSSDeclaration: "[pseudo,] name: value". }
function CompileCssArgument(const Text: string; var Task: TProceduralTask): Boolean;
var
  Rest, Value: string;
  Comma, Colon, Last: Integer;
  Flags: string;
begin
  Rest := Trim(Text);
  Comma := Pos(',', Rest);
  Colon := Pos(':', Rest);
  if (Comma > 0) and ((Colon = 0) or (Comma < Colon)) then
  begin
    Task.Pseudo := '::' + Trim(Copy(Rest, 1, Comma - 1));
    Rest := Trim(Copy(Rest, Comma + 1, MaxInt));
    Colon := Pos(':', Rest);
  end;
  if Colon = 0 then
    Exit(False);
  Task.Text := LowerCase(Trim(Copy(Rest, 1, Colon - 1)));
  Value := Trim(Copy(Rest, Colon + 1, MaxInt));
  Last := Length(Value);
  while (Last > 1) and (Value[Last] in ['i', 'm', 'u']) do
    Dec(Last);
  if (Length(Value) > 2) and (Value[1] = '/') and (Value[Last] = '/') and (Last > 2) then
  begin
    Flags := Copy(Value, Last + 1, MaxInt);
    Task.Pattern.Regex := TCompiledRegex.Compile(Copy(Value, 2, Last - 2), Pos('i', Flags) > 0);
    Exit(Task.Pattern.Regex <> nil);
  end;
  Task.Pattern.Regex := TCompiledRegex.Compile('^' + EscapeForRegex(Value) + '$', False);
  Result := Task.Pattern.Regex <> nil;
end;

function CompileInteger(const Text: string; Min, Max: Integer; out Value: Integer): Boolean;
var
  Index: Integer;
begin
  Result := False;
  Value := 0;
  if (Text = '') or (Length(Text) > 9) then
    Exit;
  for Index := 1 to Length(Text) do
    if not (Text[Index] in ['0'..'9']) then
      Exit;
  Value := StrToInt(Text);
  Result := (Value >= Min) and (Value < Max);
end;

{ uBO's compileStyleProperties: no url(), image-set(), "//", "/*" or
  backslashes. }
function IsSafeStyle(const Text: string): Boolean;
var
  Lower: string;
begin
  Lower := LowerCase(Text);
  Result := (Trim(Text) <> '') and (Pos('url(', Lower) = 0) and (Pos('image-set(', Lower) = 0) and
    (Pos('\', Lower) = 0) and (Pos('/*', Lower) = 0) and (Pos('//', StringReplace(Lower, ' ', '', [rfReplaceAll])) = 0) and
    (Pos('{', Lower) = 0) and (Pos('}', Lower) = 0);
end;

function CompileTask(const Name, Argument: string; out Task: TProceduralTask): Boolean;
var
  Unquoted, AttributeName, AttributeValue: string;
begin
  Task := Default(TProceduralTask);
  Result := True;
  case Name of
    'has', 'if', 'not', 'if-not':
      begin
        if (Name = 'has') or (Name = 'if') then
          Task.Kind := TaskIf
        else
          Task.Kind := TaskIfNot;
        Task.Nested := CompileProceduralSelector(Argument, True);
        Result := Task.Nested <> nil;
      end;
    'has-text', 'matches-path':
      begin
        if Name = 'has-text' then
          Task.Kind := TaskHasText
        else
          Task.Kind := TaskMatchesPath;
        Result := (Argument <> '') and UnquoteArgument(Argument, Unquoted);
        if Result then
          Task.Pattern := TextPatternOf(Unquoted, False);
      end;
    'matches-attr', 'matches-prop':
      begin
        if Name = 'matches-attr' then
          Task.Kind := TaskMatchesAttr
        else
          Task.Kind := TaskMatchesProp;
        Result := SplitAttributeArgument(Argument, AttributeName, AttributeValue);
        if Result then
        begin
          Task.Text := AttributeName;
          Task.Pattern := TextPatternOf(AttributeName, True);
          if (AttributeValue <> '') or (Task.Kind = TaskMatchesAttr) then
            Task.ValuePattern := TextPatternOf(AttributeValue, True)
          else
            Task.ValuePattern.MatchesAll := False;
        end;
      end;
    'matches-css':
      begin
        Task.Kind := TaskMatchesCss;
        Result := CompileCssArgument(Argument, Task);
      end;
    'matches-css-before', 'matches-css-after':
      begin
        Task.Kind := TaskMatchesCss;
        Result := CompileCssArgument(Argument, Task);
        if Name = 'matches-css-before' then
          Task.Pseudo := '::before'
        else
          Task.Pseudo := '::after';
      end;
    'matches-media':
      begin
        Task.Kind := TaskMatchesMedia;
        Task.Text := Trim(Argument);
        Result := Task.Text <> '';
      end;
    'min-text-length':
      begin
        Task.Kind := TaskMinTextLength;
        Result := CompileInteger(Trim(Argument), 0, MaxInt, Task.Number);
      end;
    'others':
      begin
        Task.Kind := TaskOthers;
        Result := Trim(Argument) = '';
      end;
    'shadow':
      begin
        Task.Kind := TaskShadow;
        Task.Text := Trim(Argument);
        Result := Task.Text <> '';
      end;
    'upward':
      begin
        Task.Kind := TaskUpward;
        if not CompileInteger(Trim(Argument), 1, 256, Task.Number) then
        begin
          Task.Number := 0;
          Task.Text := Trim(Argument);
          Result := (Task.Text <> '') and not HasProceduralOperator(Task.Text);
        end;
      end;
    'watch-attr':
      begin
        Task.Kind := TaskWatchAttr;
        Task.Text := StringReplace(Argument, ' ', '', [rfReplaceAll]);
      end;
    'xpath':
      begin
        Task.Kind := TaskXpath;
        Result := UnquoteArgument(Trim(Argument), Task.Text) and (Task.Text <> '');
      end;
  else
    Result := False;
  end;
end;

{ Adds the CSS gathered so far: the starting selector, or a spath task. }
procedure FlushPrelude(Selector: TProceduralSelector; var Prelude: string; var Started: Boolean);
var
  Spath: string;
  Count: Integer;
begin
  if Prelude = '' then
  begin
    Started := True;
    Exit;
  end;
  Spath := Prelude;
  Prelude := '';
  if Spath[Length(Spath)] = ' ' then
    Spath := Spath + '*';
  if not Started then
    Selector.FSelector := Spath
  else
  begin
    Count := Length(Selector.FTasks);
    SetLength(Selector.FTasks, Count + 1);
    Selector.FTasks[Count] := Default(TProceduralTask);
    Selector.FTasks[Count].Kind := TaskSpath;
    Selector.FTasks[Count].Text := Spath;
  end;
  Started := True;
end;

function CompileProceduralSelector(const Raw: string; Nested: Boolean): TProceduralSelector;
var
  Selector: TProceduralSelector;
  Prelude, Name, Argument: string;
  Index, NameEnd, Closing, Count: Integer;
  Started, Done, Valid: Boolean;
  Task: TProceduralTask;
begin
  Result := nil;
  if Trim(Raw) = '' then
    Exit;
  if not Nested and (TrimLeft(Raw)[1] in ['>', '+', '~']) then
    Exit;
  Selector := TProceduralSelector.Create;
  Selector.FRaw := Raw;
  Prelude := '';
  Started := False;
  Done := False;
  Valid := True;
  Index := 1;
  while Valid and (Index <= Length(Raw)) do
  begin
    if Done and (Raw[Index] <> ' ') then
      Valid := False
    else
      case Raw[Index] of
        '\':
          begin
            Prelude := Prelude + Copy(Raw, Index, 2);
            Inc(Index);
          end;
        '"', '''', '[', '(':
          begin
            if Raw[Index] in ['[', '('] then
              Closing := ClosingIndex(Raw, Index)
            else
            begin
              Closing := Index + 1;
              while (Closing <= Length(Raw)) and (Raw[Closing] <> Raw[Index]) do
                Inc(Closing);
              if Closing > Length(Raw) then
                Closing := 0;
            end;
            if Closing = 0 then
              Valid := False
            else
            begin
              Prelude := Prelude + Copy(Raw, Index, Closing - Index + 1);
              Index := Closing;
            end;
          end;
        ':':
          begin
            NameEnd := Index + 1;
            if (NameEnd <= Length(Raw)) and (Raw[NameEnd] = ':') then
              Inc(NameEnd);
            while (NameEnd <= Length(Raw)) and (Raw[NameEnd] in IdentifierCharacters) do
              Inc(NameEnd);
            Name := OperatorName(Copy(Raw, Index + 1, NameEnd - Index - 1));
            if (Name = '') or (NameEnd > Length(Raw)) or (Raw[NameEnd] <> '(') then
            begin
              Prelude := Prelude + Copy(Raw, Index, NameEnd - Index);
              Index := NameEnd - 1;
            end
            else
            begin
              Closing := ClosingIndex(Raw, NameEnd);
              if Closing = 0 then
                Valid := False
              else
              begin
                Argument := Copy(Raw, NameEnd + 1, Closing - NameEnd - 1);
                if ((Name = 'has') or (Name = 'not')) and not HasProceduralOperator(Argument) then
                  { Plain CSS: the engine's own :has() and :not(). }
                  Prelude := Prelude + Copy(Raw, Index, Closing - Index + 1)
                else if IsActionName(Name) then
                begin
                  if Nested then
                    Valid := False
                  else
                  begin
                    FlushPrelude(Selector, Prelude, Started);
                    Done := True;
                    if Name = 'remove' then
                    begin
                      Selector.FAction := ActionRemove;
                      Valid := Trim(Argument) = '';
                    end
                    else if Name = 'style' then
                    begin
                      Selector.FAction := ActionStyle;
                      Selector.FActionText := Trim(Argument);
                      Valid := IsSafeStyle(Argument);
                    end
                    else
                    begin
                      if Name = 'remove-attr' then
                        Selector.FAction := ActionRemoveAttr
                      else
                        Selector.FAction := ActionRemoveClass;
                      Valid := (Argument <> '') and UnquoteArgument(Argument, Selector.FActionText);
                      if Valid then
                        Selector.FActionPattern := TextPatternOf(Selector.FActionText, True);
                    end;
                  end;
                end
                else
                begin
                  FlushPrelude(Selector, Prelude, Started);
                  Valid := CompileTask(Name, Argument, Task);
                  Count := Length(Selector.FTasks);
                  SetLength(Selector.FTasks, Count + 1);
                  Selector.FTasks[Count] := Task;
                end;
                Index := Closing;
              end;
            end;
          end;
      else
        Prelude := Prelude + Raw[Index];
      end;
    Inc(Index);
  end;
  if Valid and (Prelude <> '') then
  begin
    if not Started then
      Selector.FSelector := Trim(Prelude)
    else if Trim(Prelude) <> '' then
      FlushPrelude(Selector, Prelude, Started);
  end;
  if not Valid then
  begin
    Selector.Free;
    Exit;
  end;
  Result := Selector;
end;

end.
