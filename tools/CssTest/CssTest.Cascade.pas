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
  The cascade and computed values through the style engine: origins,
  !important, layers, inline styles, revert, inheritance, em, rem,
  percentages, calc(), var(), media queries and colors.
}
unit CssTest.Cascade;

{$mode objfpc}
{$H+}

interface

procedure RunCascadeTests;

implementation

uses
  SysUtils, Math, TestChecks, Css.Atoms, Css.Keywords, Css.Tokens, Css.Tokenizer, Css.Colors, Css.ColorParser,
  Css.Values, Css.PropertyIds, Css.Properties, Css.Stylesheets, Css.Parser, Css.MediaQueries,
  Css.ElementAdapter, Css.ComputedValues, Css.ComputedStyle, Css.StyleEngine, Css.Supports, Css.Selectors,
  Css.CustomProperties, Css.Serialization, Css.NameInvalidation, Css.RuleIndex, Css.CounterStyles, CssTest.Tree;

type
  TStyler = record
    Adapter: TTestAdapter;
    Engine: TCssStyleEngine;
    Sheets: array of TCssStyleSheet;
    Root: TTestElement;
  end;

procedure KeepStyle(Element: TCssElement; Style: TCssComputedStyle; Data: Pointer);
begin
  TTestElement(Element).Style.Release;
  TTestElement(Element).Style := Style.AddRef;
end;

procedure StartStyler(out Styler: TStyler; UserAgent: Boolean);
begin
  Styler.Adapter := TTestAdapter.Create;
  Styler.Engine := TCssStyleEngine.Create(Styler.Adapter, UserAgent);
  Styler.Sheets := nil;
  Styler.Root := nil;
end;

procedure AddSheet(var Styler: TStyler; const Source: string; Origin: TCssOrigin);
var
  Sheet: TCssStyleSheet;
begin
  Sheet := ParseStyleSheet(Source, Origin);
  SetLength(Styler.Sheets, Length(Styler.Sheets) + 1);
  Styler.Sheets[High(Styler.Sheets)] := Sheet;
  Styler.Engine.AddStyleSheet(Sheet);
end;

procedure StyleAll(var Styler: TStyler);
begin
  Styler.Engine.StyleTree(Styler.Root, nil, @KeepStyle, nil);
end;

procedure StopStyler(var Styler: TStyler);
var
  Index: Integer;
begin
  Styler.Root.Free;
  Styler.Engine.Free;
  for Index := 0 to High(Styler.Sheets) do
    Styler.Sheets[Index].Free;
  Styler.Adapter.Free;
end;

function Computed(Element: TTestElement; const PropertyName: string): string;
begin
  Result := Element.Style.SerializeProperty(PropertyByName(PropertyName));
end;

procedure CheckComputed(Element: TTestElement; const PropertyName, Expected, Name: string);
var
  Actual: string;
begin
  Actual := Computed(Element, PropertyName);
  Check(Actual = Expected, Name + ': ' + PropertyName + ' is ' + Expected);
  if Actual <> Expected then
    WriteLn('     got: ', Actual);
end;

procedure TestOrigins;
var
  S: TStyler;
  Html, Target: TTestElement;
begin
  StartStyler(S, False);
  try
    Html := AddElement(nil, 'html', []);
    S.Root := Html;
    Target := AddElement(Html, 'p', ['id', 't', 'class', 'c', 'style', 'margin-top: 7px; margin-bottom: 1px !important']);
    AddSheet(S, 'p { color: red; padding-top: 1px !important; margin-left: 1px; border-top-style: solid !important; }',
      coUserAgent);
    AddSheet(S, 'p { color: green; padding-top: 2px !important; margin-left: 2px; }', coUser);
    AddSheet(S,
      '#t { color: blue; padding-top: 3px !important; border-top-style: dotted !important; margin-top: 9px !important; }'#10 +
      'p.c { color: yellow; margin-bottom: 9px !important }'#10 +
      'p { margin-right: 1px } p { margin-right: 2px }'#10 +
      'p { margin-left: 3px }', coAuthor);
    StyleAll(S);
    CheckComputed(Target, 'color', 'rgb(0, 0, 255)', 'author beats user and user agent; id beats class');
    CheckComputed(Target, 'padding-top', '1px', 'important user agent beats important user and author');
    CheckComputed(Target, 'border-top-style', 'solid', 'important user agent beats important author');
    CheckComputed(Target, 'margin-left', '3px', 'normal author beats normal user');
    CheckComputed(Target, 'margin-right', '2px', 'later rule wins at equal specificity');
    CheckComputed(Target, 'margin-top', '9px', 'important rule beats normal style attribute');
    CheckComputed(Target, 'margin-bottom', '1px', 'important style attribute beats important rule');
  finally
    StopStyler(S);
  end;
end;

procedure TestLayers;
var
  S: TStyler;
  Html, Target: TTestElement;
begin
  StartStyler(S, False);
  try
    Html := AddElement(nil, 'html', []);
    S.Root := Html;
    Target := AddElement(Html, 'div', ['id', 'x', 'class', 'k']);
    AddSheet(S,
      '@layer base, theme;'#10 +
      '@layer theme { div { color: red; padding-top: 1px !important; margin-top: 1px } }'#10 +
      '@layer base { #x { color: blue; padding-top: 2px !important; margin-top: 2px; border-top-style: solid } }'#10 +
      '@layer theme.sub { div { margin-left: 4px; border-top-style: dashed } }'#10 +
      '@layer theme { div { margin-left: 5px } }'#10 +
      'div { margin-top: 3px }'#10 +
      '@layer { div { margin-bottom: 1px } } @layer { div { margin-bottom: 2px } }'#10 +
      '.k { margin-right: 6px } @layer z { #x.k { margin-right: 7px !important } }'#10 +
      '@layer revert { div { padding-left: 1px } div { padding-left: revert-layer } }', coAuthor);
    StyleAll(S);
    CheckComputed(Target, 'color', 'rgb(255, 0, 0)', 'a later layer beats an earlier one despite specificity');
    CheckComputed(Target, 'padding-top', '2px', 'important declarations: the earlier layer wins');
    CheckComputed(Target, 'margin-top', '3px', 'unlayered beats layered');
    CheckComputed(Target, 'margin-left', '5px', 'a layer''s own rules beat its sublayers''');
    CheckComputed(Target, 'border-top-style', 'dashed', 'a sublayer of a later layer beats an earlier layer');
    CheckComputed(Target, 'margin-bottom', '2px', 'anonymous layers are ordered by appearance');
    CheckComputed(Target, 'margin-right', '7px', 'an important layered declaration beats a normal unlayered one');
    CheckComputed(Target, 'padding-left', '0px', 'revert-layer rolls back to the previous layer');
  finally
    StopStyler(S);
  end;
end;

procedure TestRevertAndKeywords;
var
  S: TStyler;
  Html, Body, Target, Child: TTestElement;
begin
  StartStyler(S, False);
  try
    Html := AddElement(nil, 'html', []);
    S.Root := Html;
    Body := AddElement(Html, 'body', []);
    Target := AddElement(Body, 'div', []);
    Child := AddElement(Target, 'span', []);
    AddSheet(S, 'div { display: block; margin-top: 4px } span { display: inline }', coUserAgent);
    AddSheet(S,
      'body { color: rgb(1, 2, 3); border-top-color: rgb(9, 9, 9); padding-top: 5px; font-size: 20px }'#10 +
      'div { display: flex; margin-top: revert; color: initial; border-top-color: inherit; padding-top: inherit }'#10 +
      'span { color: unset; padding-top: unset; display: revert; letter-spacing: 1em }'#10 +
      'div { --c: 1px }', coAuthor);
    StyleAll(S);
    CheckComputed(Target, 'margin-top', '4px', 'revert rolls back to the user agent origin');
    CheckComputed(Target, 'color', 'rgb(0, 0, 0)', 'initial color is canvastext');
    CheckComputed(Target, 'border-top-color', 'rgb(9, 9, 9)', 'inherit on a reset property');
    CheckComputed(Target, 'padding-top', '5px', 'inherit padding');
    CheckComputed(Child, 'color', 'rgb(0, 0, 0)', 'unset inherits an inherited property');
    CheckComputed(Child, 'padding-top', '0px', 'unset resets a reset property');
    CheckComputed(Child, 'display', 'block', 'revert to the user agent display (inline), blockified as a flex item');
    CheckComputed(Child, 'letter-spacing', '20px', 'em is the element''s font size');
    CheckComputed(Body, 'display', 'inline', 'nothing sets body''s display');
    CheckComputed(Html, 'display', 'block', 'the root is blockified');
  finally
    StopStyler(S);
  end;
end;

procedure TestComputedValues;
var
  S: TStyler;
  Html, Body, Outer, Inner, Leaf, Floated: TTestElement;
begin
  StartStyler(S, False);
  try
    Html := AddElement(nil, 'html', []);
    S.Root := Html;
    Body := AddElement(Html, 'body', []);
    Outer := AddElement(Body, 'div', ['class', 'outer']);
    Inner := AddElement(Outer, 'div', ['class', 'inner', 'style', '--local: 3px; margin-left: var(--local)']);
    Leaf := AddElement(Inner, 'span', ['class', 'leaf']);
    Floated := AddElement(Body, 'span', ['class', 'floated']);
    S.Engine.SetEnvironment(DefaultMediaEnvironment);
    AddSheet(S,
      ':root { font-size: 20px; --gap: 1rem; --double: calc(var(--gap) * 2); --a: var(--b); --b: var(--a);'#10 +
      '  --color: rgb(10, 20, 30) }'#10 +
      'body { font-size: 0.8em; line-height: 1.5 }'#10 +
      '.outer { font-size: 150%; width: calc(50% - 2em); padding: var(--gap) var(--double);'#10 +
      '  margin-top: var(--a, 7px); margin-bottom: var(--missing, 11px); border: medium solid var(--color);'#10 +
      '  height: 10vh; min-width: 2in; line-height: 2em; outline: 3px dashed }'#10 +
      '.inner { font-size: larger; margin-right: 1rem; padding-left: calc(10px + 5%); text-indent: 2ch;'#10 +
      '  border-top-style: solid; border-top-width: 0.3px; font-weight: bolder; opacity: 150%;'#10 +
      '  grid-area: a / b / a / b; z-index: 9999999999999; overflow-x: scroll; overflow-y: visible }'#10 +
      '.leaf { font-weight: lighter; font-size: calc(1em + 2px); width: min(10px, 5%); color: currentcolor;'#10 +
      '  border-left-color: currentcolor; margin: var(--gap); grid-row: calc(2 * sign(1em) - 1) }'#10 +
      '.floated { float: left; display: inline-flex; position: relative; overflow: clip auto }'#10 +
      '@media (min-width: 1000px) { .floated { z-index: 3 } }'#10 +
      '@media (max-width: 500px) { .floated { z-index: 4 } }'#10 +
      '@media (prefers-color-scheme: dark) { .floated { order: 9 } }', coAuthor);
    StyleAll(S);
    CheckComputed(Html, 'font-size', '20px', 'root font size');
    CheckComputed(Body, 'font-size', '16px', 'em against the parent');
    CheckComputed(Outer, 'font-size', '24px', 'percentage against the parent');
    CheckComputed(Outer, 'width', 'calc(50% - 48px)', 'calc with em made absolute, percentage kept');
    CheckComputed(Outer, 'padding-top', '20px', 'var() with rem');
    CheckComputed(Outer, 'padding-right', '40px', 'var() inside a var() inside calc()');
    CheckComputed(Outer, 'margin-top', '7px', 'a property in a var() cycle is invalid: the fallback applies');
    Check(Html.Style.CustomProperty('--a') = '', 'custom properties in a cycle are invalid');
    CheckComputed(Outer, 'margin-bottom', '11px', 'var() fallback');
    CheckComputed(Outer, 'border-top-width', '3px', 'medium border');
    CheckComputed(Outer, 'border-left-color', 'rgb(10, 20, 30)', 'var() in a shorthand');
    CheckComputed(Outer, 'height', '80px', 'vh against the viewport');
    CheckComputed(Outer, 'min-width', '192px', 'inches');
    CheckComputed(Outer, 'line-height', '48px', 'line-height in em is a length');
    Check(Body.Style.Value(cpLineHeight)^.Kind = cvNumber, 'a line-height number stays a number');
    CheckComputed(Body, 'line-height', '24px', 'a line-height number reads back in px (resolved value)');
    CheckComputed(Outer, 'outline-width', '3px', 'outline width');
    CheckComputed(Outer, 'border-bottom-width', '3px', 'border widths of every side');
    CheckComputed(Inner, 'font-size', '28.8px', 'larger');
    CheckComputed(Inner, 'margin-right', '20px', 'rem');
    CheckComputed(Inner, 'margin-left', '3px', 'a custom property from the style attribute');
    CheckComputed(Inner, 'padding-left', 'calc(5% + 10px)', 'length plus percentage');
    CheckComputed(Inner, 'text-indent', '28.8px', 'ch is half an em');
    CheckComputed(Inner, 'border-top-width', '1px', 'a thin border snaps to a device pixel');
    CheckComputed(Inner, 'border-bottom-width', '0px', 'no border style, no border width');
    CheckComputed(Inner, 'font-weight', '700', 'bolder');
    CheckComputed(Inner, 'opacity', '1', 'opacity is clamped');
    CheckComputed(Inner, 'z-index', '2147483647', 'an integer past 32 bits is clamped to the highest');
    CheckComputed(Leaf, 'font-weight', '400', 'lighter');
    CheckComputed(Leaf, 'font-size', '30.8px', 'calc with em against the parent');
    CheckComputed(Leaf, 'width', 'min(10px, 5%)', 'min() with a percentage stays a calculation');
    Check(Leaf.Style.Value(cpBorderLeftColor)^.Kind = cvCurrentColor, 'currentcolor stays');
    CheckComputed(Leaf, 'border-left-color', 'rgb(0, 0, 0)', 'currentcolor reads back as the color');
    CheckComputed(Leaf, 'margin-top', '20px', 'an inherited custom property');
    CheckComputed(Leaf, 'line-height', '48px', 'line-height inherits its computed length');
    CheckComputed(Floated, 'display', 'flex', 'a float is blockified');
    CheckComputed(Floated, 'z-index', '3', '@media (min-width) matches');
    CheckComputed(Floated, 'order', '0', 'prefers-color-scheme: dark does not match by default');
    Check(Abs(Leaf.Style.Length(cpWidth, 100) - 5) < 1E-4, 'min(10px, 5%) resolves against 100px to 5px');
    Check(Abs(Outer.Style.Length(cpWidth, 200) - 52) < 1E-4, 'calc(50% - 48px) resolves against 200px to 52px');
    Check(Inner.Style.CustomProperty('--double') = 'calc(1rem * 2)', 'custom properties hold substituted tokens');
    { Shorthands and logical properties (getComputedStyle asks for any). }
    CheckComputed(Outer, 'padding', '20px 40px', 'a shorthand from its longhands');
    CheckComputed(Outer, 'border-top', '3px solid rgb(10, 20, 30)', 'a border side');
    CheckComputed(Outer, 'border', '3px solid rgb(10, 20, 30)', 'border with four equal sides');
    CheckComputed(Inner, 'border', '', 'a shorthand that cannot be written is empty');
    CheckComputed(Leaf, 'margin', '20px', 'four equal sides');
    CheckComputed(Outer, 'overflow', 'visible', 'a pair of equal values');
    CheckComputed(Inner, 'overflow', 'scroll auto', 'visible beside scroll computes to auto');
    CheckComputed(Floated, 'overflow', 'hidden auto', 'clip beside auto computes to hidden');
    CheckComputed(Inner, 'margin-inline-end', '20px', 'a logical longhand is its physical one');
    CheckComputed(Inner, 'padding-inline', 'calc(5% + 10px) 0px', 'a logical pair');
    CheckComputed(Leaf, 'grid-row', '1', 'grid lines leave out an auto end');
    CheckComputed(Inner, 'grid-area', 'a / b', 'grid lines leave out ends repeating a line name');
    CheckComputed(Outer, 'grid-column', 'auto', 'grid lines all auto');
  finally
    StopStyler(S);
  end;
end;

{ CSS Values 4, 10.9: a top-level calculation that comes to NaN is 0,
  one that comes to infinity the largest finite length (a video page's
  player box whose aspect ratio a script set to NaN). }
procedure TestCalcCensoring;
var
  S: TStyler;
  Html, Box: TTestElement;
begin
  StartStyler(S, False);
  try
    Html := AddElement(nil, 'html', []);
    S.Root := Html;
    Box := AddElement(Html, 'div', ['style', '--ratio: NaN; padding-top: calc(var(--ratio) / 1 * 100%);' +
      ' margin-left: calc(NaN * 1px); width: calc(infinity * 1px); height: calc(-infinity * 1em)']);
    S.Engine.SetEnvironment(DefaultMediaEnvironment);
    StyleAll(S);
    Check(Abs(Box.Style.Length(cpPaddingTop, 200)) < 1E-4, 'calc() of NaN percent resolves to 0 (' +
      FloatToStr(Box.Style.Length(cpPaddingTop, 200)) + ')');
    Check(Abs(Box.Style.Length(cpMarginLeft, 200)) < 1E-4, 'calc() of NaN px resolves to 0 (' +
      FloatToStr(Box.Style.Length(cpMarginLeft, 200)) + ')');
    Check(Abs(Box.Style.Length(cpWidth, 200) - 17895697) < 2, 'calc() of infinity px is the largest length (' +
      FloatToStr(Box.Style.Length(cpWidth, 200)) + ')');
    Check(Abs(Box.Style.Length(cpHeight, 200) + 17895697) < 2, 'calc() of -infinity em is the most negative (' +
      FloatToStr(Box.Style.Length(cpHeight, 200)) + ')');
  finally
    StopStyler(S);
  end;
end;

procedure TestUserAgentSheet;
var
  S: TStyler;
  Html, Body, Heading, Link, Item, Table, Hidden: TTestElement;
  BeforeStyle: TCssComputedStyle;
begin
  StartStyler(S, True);
  try
    Html := AddElement(nil, 'html', []);
    S.Root := Html;
    AddElement(Html, 'head', []);
    Body := AddElement(Html, 'body', []);
    Heading := AddElement(Body, 'h1', []);
    Link := AddElement(Body, 'a', ['href', 'x']);
    Link.States := [esLink];
    Item := AddElement(AddElement(Body, 'ul', []), 'li', []);
    Table := AddElement(Body, 'table', []);
    Hidden := AddElement(Body, 'div', ['hidden', '']);
    AddSheet(S, 'q::before { color: red }', coAuthor);
    StyleAll(S);
    CheckComputed(Body, 'margin-top', '8px', 'body margin');
    CheckComputed(Heading, 'font-size', '32px', 'h1 font size');
    CheckComputed(Heading, 'margin-top', '21.44px', 'h1 margin');
    CheckComputed(Heading, 'font-weight', '700', 'h1 weight');
    CheckComputed(Link, 'color', 'rgb(0, 0, 238)', 'link color');
    CheckComputed(Link, 'text-decoration-line', 'underline', 'link underline');
    CheckComputed(Item, 'display', 'list-item', 'li display');
    CheckComputed(Item.Parent, 'padding-left', '40px', 'list padding (logical to physical)');
    CheckComputed(Item.Parent, 'list-style-type', 'disc', 'list style');
    CheckComputed(Table, 'display', 'table', 'table display');
    CheckComputed(Table, 'border-spacing', '2px', 'table border spacing');
    CheckComputed(Hidden, 'display', 'none', '[hidden]');
    CheckComputed(Html.Child(0), 'display', 'none', 'head');
    BeforeStyle := S.Engine.ResolvePseudoStyle(Link, Link.Style, peBefore);
    Check(BeforeStyle = nil, 'no rule for a::before, no style');
    BeforeStyle.Release;
  finally
    StopStyler(S);
  end;
end;

procedure CheckMedia(const Query: string; const Environment: TCssMediaEnvironment; Expected: Boolean);
var
  List: TCssMediaQueryList;
begin
  List := ParseMediaQueryText(Query);
  try
    Check(List.Matches(Environment) = Expected, '@media ' + Query);
  finally
    List.Free;
  end;
end;

procedure TestMediaQueries;
var
  Environment: TCssMediaEnvironment;
  Queries: TCssMediaQueryList;
begin
  Environment := DefaultMediaEnvironment;
  Environment.Width := 800;
  Environment.Height := 600;
  Environment.Resolution := 2;
  CheckMedia('screen', Environment, True);
  CheckMedia('print', Environment, False);
  CheckMedia('not print', Environment, True);
  CheckMedia('only screen and (min-width: 600px)', Environment, True);
  CheckMedia('(width >= 800px)', Environment, True);
  CheckMedia('(width > 800px)', Environment, False);
  CheckMedia('(400px <= width <= 900px)', Environment, True);
  CheckMedia('(900px > width > 400px)', Environment, True);
  CheckMedia('(max-width: 50em)', Environment, True);
  CheckMedia('(max-width: 49em)', Environment, False);
  { calc() with relative units (developer.mozilla.org's layout): 50rem
    is 800px. }
  CheckMedia('(width < calc(1rem * 2 + 15rem + 2rem + 31rem))', Environment, False);
  CheckMedia('(width <= calc(1rem * 2 + 15rem + 2rem + 31rem))', Environment, True);
  CheckMedia('(width < calc(50vw + 401px))', Environment, True);
  CheckMedia('(orientation: landscape)', Environment, True);
  CheckMedia('(aspect-ratio: 4/3)', Environment, True);
  CheckMedia('(min-aspect-ratio: 16/9)', Environment, False);
  CheckMedia('(min-resolution: 2dppx)', Environment, True);
  CheckMedia('(resolution: 192dpi)', Environment, True);
  CheckMedia('(resolution > 2x)', Environment, False);
  CheckMedia('(hover) and (pointer: fine)', Environment, True);
  CheckMedia('(any-pointer: coarse)', Environment, False);
  CheckMedia('(prefers-reduced-motion)', Environment, False);
  CheckMedia('(prefers-reduced-motion: no-preference)', Environment, True);
  CheckMedia('(prefers-color-scheme: light)', Environment, True);
  CheckMedia('(color)', Environment, True);
  CheckMedia('(monochrome)', Environment, False);
  CheckMedia('(color-gamut: srgb)', Environment, True);
  CheckMedia('(color-gamut: p3)', Environment, False);
  CheckMedia('(width > 100px) or (unknown-feature)', Environment, True);
  CheckMedia('not (unknown-feature)', Environment, False);
  CheckMedia('(width: garbage)', Environment, False);
  CheckMedia('(width < 100px), (height < 700px)', Environment, True);
  CheckMedia('foo and', Environment, False);
  CheckMedia('', Environment, True);
  Environment.DarkColorScheme := True;
  Environment.ReducedMotion := True;
  CheckMedia('(prefers-color-scheme: dark) and (prefers-reduced-motion: reduce)', Environment, True);
  { WebKit's prefixed pixel ratio puts its prefix before min- and max-. }
  CheckMedia('(-webkit-min-device-pixel-ratio: 2)', Environment, True);
  CheckMedia('(-webkit-max-device-pixel-ratio: 1.5)', Environment, False);
  CheckMedia('(min--moz-device-pixel-ratio: 1.5)', Environment, True);
  CheckMedia('(-webkit-transform-3d)', Environment, True);
  CheckMedia('(video-dynamic-range: standard)', Environment, True);
  Queries := ParseMediaQueryText('(-webkit-min-device-pixel-ratio: 2)');
  Check(Queries.Serialize = '(-webkit-min-device-pixel-ratio: 2)', '-webkit-min-device-pixel-ratio serializes as written');
  Queries.Free;
  Check(SupportsConditionText('(display: grid)'), '@supports (display: grid)');
  Check(not SupportsConditionText('(display: nonsense)'), '@supports (display: nonsense) is false');
  Check(SupportsConditionText('(not (color: nonsense)) and selector(a > b:has(c))'), '@supports with not, and, selector()');
  Check(not SupportsConditionText('not (color: nonsense) and (color: red)'), '@supports: not cannot be followed by and');
  Check(SupportsConditionText('(--x: anything)'), '@supports a custom property');
  Check(not SupportsConditionText('(display: grid) and (foo)'), '@supports with an unknown part is false');
  Check(SupportsConditionText('font-format(woff2)'), '@supports font-format(woff2)');
  Check(not SupportsConditionText('font-format(embedded-opentype)'), '@supports font-format(embedded-opentype) is false');
  Check(SupportsConditionText('at-rule(@layer) and at-rule(@CONTAINER)'), '@supports at-rule() of known rules');
  Check(not SupportsConditionText('at-rule(@nonsense)'), '@supports at-rule() of an unknown rule is false');
  Check(SupportsConditionText('(color: light-dark(red, blue)) and (color: rgb(from red r g b))'),
    '@supports light-dark() and relative colors');
end;

{ light-dark() follows the used color scheme: the environment's
  preference where color-scheme allows dark, light otherwise; inside a
  shadow or a gradient it computes to a color too. scrollbar-color and
  text-underline-offset inherit. }
{ white-space is a shorthand: text-wrap changes its wrapping part only. }
{ getComputedStyle's resolved values (answers from Firefox): the color
  for currentcolor, px line heights, matrices for transforms, seconds,
  percentages for position keywords, computed shorthands. }
procedure TestResolvedValues;
var
  S: TStyler;
  Html, Box: TTestElement;
begin
  StartStyler(S, False);
  try
    Html := AddElement(nil, 'html', []);
    S.Root := Html;
    Box := AddElement(Html, 'div', []);
    AddSheet(S, 'div { color: rgb(1, 2, 3); font-size: 20px; line-height: 1.5; caret-color: auto;'#10 +
      ' transform: translateX(10px) scale(2); transition: opacity 200ms; font-stretch: condensed;'#10 +
      ' background: url(a.png) right 10px bottom no-repeat; object-position: left; transform-origin: top;'#10 +
      ' rotate: 0.5turn; background-size: 10px; border-top: 2px solid; outline: dashed;'#10 +
      ' scroll-margin-inline-start: 4px; scroll-padding-block: 2em; overscroll-behavior-inline: none;'#10 +
      ' column-rule-color: rgb(from currentcolor r g b / 50%);'#10 +
      ' text-decoration-color: hsl(from rgb(from currentcolor r g b) h s l); page-break-after: always;'#10 +
      ' offset-position: left }', coAuthor);
    StyleAll(S);
    CheckComputed(Box, 'caret-color', 'rgb(1, 2, 3)', 'caret-color: auto is the color');
    CheckComputed(Box, 'border-top-color', 'rgb(1, 2, 3)', 'currentcolor is the color');
    CheckComputed(Box, 'line-height', '30px', 'line-height 1.5 at 20px');
    CheckComputed(Box, 'transform', 'matrix(2, 0, 0, 2, 10, 0)', 'transform functions as one matrix');
    CheckComputed(Box, 'transition-duration', '0.2s', 'times in seconds');
    CheckComputed(Box, 'font-stretch', '75%', 'font-stretch keywords as percentages');
    CheckComputed(Box, 'background-position-x', 'calc(100% - 10px)', 'right 10px');
    CheckComputed(Box, 'background-position-y', '100%', 'bottom');
    CheckComputed(Box, 'object-position', '0% 50%', 'object-position: left');
    CheckComputed(Box, 'transform-origin', '50% 0%', 'transform-origin: top');
    CheckComputed(Box, 'rotate', '180deg', 'rotate in degrees');
    CheckComputed(Box, 'background-size', '10px auto', 'one background-size value');
    CheckComputed(Box, 'border-top', '2px solid rgb(1, 2, 3)', 'a computed border side');
    CheckComputed(Box, 'outline', 'rgb(1, 2, 3) dashed 3px', 'a computed outline');
    CheckComputed(Box, 'transition', 'opacity 0.2s', 'a computed transition');
    CheckComputed(Box, 'column-rule-color', 'rgba(1, 2, 3, 0.5)',
      'a relative color from currentcolor');
    CheckComputed(Box, 'text-decoration-color', 'rgb(1, 2, 3)',
      'a relative color from a relative color from currentcolor');
    CheckComputed(Box, 'scroll-margin-left', '4px', 'scroll-margin-inline-start is the left side');
    CheckComputed(Box, 'scroll-padding-top', '40px', 'scroll-padding in px');
    CheckComputed(Box, 'overscroll-behavior-x', 'none', 'overscroll-behavior-inline is x');
    CheckComputed(Box, 'text-emphasis-color', 'rgb(1, 2, 3)', 'text-emphasis-color starts as the color');
    CheckComputed(Box, 'zoom', '1', 'zoom starts at 1');
    CheckComputed(Box, 'offset-position', '0% 50%', 'offset-position as percentages');
    CheckComputed(Box, 'shape-margin', '0px', 'shape-margin starts at 0px');
    CheckComputed(Box, 'break-after', 'page', 'page-break-after: always is break-after: page');
  finally
    StopStyler(S);
  end;
end;

{ The monospace family's medium size is 13px: keyword sizes and em of
  them follow the family; explicit lengths do not. }
procedure TestMonospaceFontSize;
var
  S: TStyler;
  Html, Pre, Code, Big, Fixed, Inner, Sans: TTestElement;
begin
  StartStyler(S, False);
  try
    Html := AddElement(nil, 'html', []);
    S.Root := Html;
    Pre := AddElement(Html, 'pre', []);
    Code := AddElement(Pre, 'code', []);
    Big := AddElement(Html, 'tt', ['class', 'big']);
    Fixed := AddElement(Html, 'kbd', []);
    Inner := AddElement(Fixed, 'span', []);
    Sans := AddElement(Pre, 'span', ['class', 'sans']);
    AddSheet(S, 'pre, tt, code { font-family: monospace } .big { font-size: 2em }'#10 +
      'kbd { font-family: Courier, monospace; font-size: 20px } kbd span { font-family: monospace }'#10 +
      '.sans { font-family: sans-serif }', coAuthor);
    StyleAll(S);
    CheckComputed(Pre, 'font-size', '13px', 'monospace at medium');
    CheckComputed(Code, 'font-size', '13px', 'monospace inside monospace');
    CheckComputed(Big, 'font-size', '26px', '2em of the monospace medium size');
    CheckComputed(Fixed, 'font-size', '20px', 'an explicit size stays');
    CheckComputed(Inner, 'font-size', '20px', 'a size inherited from a length stays');
    CheckComputed(Sans, 'font-size', '16px', 'back to 16px in another family');
  finally
    StopStyler(S);
  end;
end;

{ @scope: rules reach elements under a scoping root and not at or under
  its limit; :scope and '&' are the root; @starting-style rules only
  give the starting style. }
procedure TestScopesAndStartingStyle;
var
  S: TStyler;
  Html, Card, Inside, Content, Below, Outside: TTestElement;
  Starting: TCssComputedStyle;
begin
  StartStyler(S, False);
  try
    Html := AddElement(nil, 'html', []);
    S.Root := Html;
    Card := AddElement(Html, 'div', ['class', 'card']);
    Inside := AddElement(Card, 'p', []);
    Content := AddElement(Card, 'div', ['class', 'content']);
    Below := AddElement(Content, 'p', []);
    Outside := AddElement(Html, 'p', []);
    AddSheet(S, '@scope (.card) to (.content) { p { margin-top: 5px } :scope { margin-left: 3px }'#10 +
      ' & > p { margin-right: 2px } .content { margin-bottom: 4px } }'#10 +
      '@starting-style { p { opacity: 0 } }', coAuthor);
    StyleAll(S);
    CheckComputed(Inside, 'margin-top', '5px', 'scope: an element in the scope');
    CheckComputed(Below, 'margin-top', '0px', 'scope: under the limit');
    CheckComputed(Outside, 'margin-top', '0px', 'scope: outside the root');
    CheckComputed(Card, 'margin-left', '3px', 'scope: :scope is the root');
    CheckComputed(Card, 'margin-top', '0px', 'scope: the root is not under itself');
    CheckComputed(Inside, 'margin-right', '2px', 'scope: & is the root');
    CheckComputed(Content, 'margin-bottom', '0px', 'scope: the limit element is out of scope');
    CheckComputed(Inside, 'opacity', '1', 'starting style: not in the normal cascade');
    Starting := S.Engine.ResolveStartingStyle(Inside, Card.Style);
    Check((Starting <> nil) and (Starting.SerializeProperty(cpOpacity) = '0'), 'starting style: the @starting-style rule');
    Starting.Release;
    Starting := S.Engine.ResolveStartingStyle(Card, Html.Style);
    Check(Starting = nil, 'starting style: none without a matching rule');
  finally
    StopStyler(S);
  end;
end;

{ attr() in any property, typed by type(), a unit, or a string. }
procedure TestAttrFunction;
var
  S: TStyler;
  Html, First, Second: TTestElement;
begin
  StartStyler(S, False);
  try
    Html := AddElement(nil, 'html', []);
    S.Root := Html;
    First := AddElement(Html, 'div', ['data-w', '12', 'data-c', 'red']);
    Second := AddElement(Html, 'div', ['data-w', '30', 'title', 'x']);
    AddSheet(S, 'div { width: attr(data-w px); color: attr(data-c type(<color>), blue);'#10 +
      ' margin-left: attr(data-missing px, 3px); padding-left: attr(data-c px); content: "a" attr(title) }', coAuthor);
    StyleAll(S);
    CheckComputed(First, 'width', '12px', 'attr(): a number with a unit');
    CheckComputed(Second, 'width', '30px', 'attr(): each element its own attribute');
    CheckComputed(First, 'color', 'rgb(255, 0, 0)', 'attr(): type(<color>)');
    CheckComputed(Second, 'color', 'rgb(0, 0, 255)', 'attr(): the fallback without the attribute');
    CheckComputed(First, 'margin-left', '3px', 'attr(): a fallback');
    CheckComputed(First, 'padding-left', '0px', 'attr(): not a number: invalid at computed-value time');
    CheckComputed(First, 'content', '"a" ""', 'attr(): no attribute: the empty string');
    CheckComputed(Second, 'content', '"a" "x"', 'attr(): the attribute as a string');
  finally
    StopStyler(S);
  end;
end;

{ @counter-style systems, ranges, padding, negatives and fallbacks. }
procedure TestCounterStyles;
var
  Sheet: TCssStyleSheet;
  Index: TCssRuleIndex;

  procedure CheckMarker(Value: Integer; const Name, Expected: string);
  var
    Actual: string;
  begin
    Actual := CounterMarkerText(Value, Name, @Index.FindCounterStyle);
    Check(Actual = Expected, 'counter style: ' + Name + ' ' + IntToStr(Value) + ' is "' + Expected + '"');
    if Actual <> Expected then
      WriteLn('     got: "', Actual, '"');
  end;

begin
  Sheet := ParseStyleSheet('@counter-style thumbs { system: cyclic; symbols: "a" "b"; suffix: " "; }'#10 +
    '@counter-style paren { system: extends decimal; prefix: "("; suffix: ") "; }'#10 +
    '@counter-style two { system: fixed 1; symbols: x y; }'#10 +
    '@counter-style letters { system: alphabetic; symbols: a b c; }'#10 +
    '@counter-style binary { system: numeric; symbols: "0" "1"; pad: 4 "0"; negative: "(" ")"; }'#10 +
    '@counter-style stars { system: symbolic; symbols: "*"; range: 1 3; }'#10 +
    '@counter-style coins { system: additive; additive-symbols: 10 X, 5 V, 1 I; }', coAuthor);
  Index := TCssRuleIndex.Create;
  try
    Index.Build([Sheet], DefaultMediaEnvironment);
    CheckMarker(3, 'thumbs', 'a ');
    CheckMarker(4, 'thumbs', 'b ');
    CheckMarker(7, 'paren', '(7) ');
    CheckMarker(2, 'two', 'y. ');
    CheckMarker(3, 'two', '3. ');
    CheckMarker(4, 'letters', 'aa. ');
    CheckMarker(5, 'binary', '0101. ');
    CheckMarker(-2, 'binary', '(0010). ');
    CheckMarker(2, 'stars', '**. ');
    CheckMarker(4, 'stars', '4. ');
    CheckMarker(17, 'coins', 'XVII. ');
    CheckMarker(3, 'disc', #$E2#$80#$A2' ');
    CheckMarker(3, 'unknown', '3. ');
    Check(CounterText(4, 'lower-roman', @Index.FindCounterStyle) = 'iv', 'counter style: lower-roman 4 is iv');
  finally
    Index.Free;
    Sheet.Free;
  end;
end;

procedure TestWhiteSpace;
var
  S: TStyler;
  Html, Pre, Inner: TTestElement;
begin
  StartStyler(S, False);
  try
    Html := AddElement(nil, 'html', []);
    S.Root := Html;
    Pre := AddElement(Html, 'pre', []);
    Inner := AddElement(Pre, 'span', ['style', 'text-wrap: wrap']);
    AddSheet(S, 'pre { white-space: pre }', coAuthor);
    StyleAll(S);
    CheckComputed(Pre, 'white-space', 'pre', 'white-space: pre');
    Check(Pre.Style.WhiteSpace = kwPre, 'white-space: pre as a keyword');
    CheckComputed(Inner, 'white-space', 'pre-wrap', 'text-wrap: wrap inside white-space: pre');
    Check(Inner.Style.WhiteSpace = kwPreWrap, 'text-wrap: wrap inside white-space: pre as a keyword');
    CheckComputed(Inner, 'text-wrap', 'wrap', 'text-wrap computed');
  finally
    StopStyler(S);
  end;
end;

{ @container rules apply where their query container (the nearest
  ancestor with a fitting container-type and name) has the size; before
  layout no size query holds. style() asks a container's custom
  properties. Siblings under different containers do not share styles. }
procedure TestContainerQueries;
var
  S: TStyler;
  Html, Wide, Narrow, WideCard, NarrowCard, WideText, NarrowText, Unnamed, Plain, Twin, TwinCard: TTestElement;
begin
  StartStyler(S, False);
  try
    Html := AddElement(nil, 'html', []);
    S.Root := Html;
    Wide := AddElement(Html, 'div', ['class', 'box', 'style', '--theme: dark']);
    Narrow := AddElement(Html, 'div', ['class', 'box']);
    WideCard := AddElement(Wide, 'p', []);
    NarrowCard := AddElement(Narrow, 'p', []);
    WideText := AddElement(WideCard, 'span', []);
    NarrowText := AddElement(NarrowCard, 'span', []);
    Twin := AddElement(Html, 'div', ['class', 'box']);
    TwinCard := AddElement(Twin, 'p', []);
    Unnamed := AddElement(Html, 'section', []);
    Plain := AddElement(Unnamed, 'p', []);
    Wide.ContentWidth := 800;
    Wide.ContentHeight := 100;
    Narrow.ContentWidth := 300;
    Narrow.ContentHeight := 100;
    Unnamed.ContentWidth := 800;
    Unnamed.ContentHeight := 100;
    AddSheet(S, '.box { container: card / inline-size } section { container-type: size }'#10 +
      'p { margin-top: 1px }'#10 +
      '@container card (min-width: 500px) { p { margin-top: 2px } span { margin-left: 5px } }'#10 +
      '@container (inline-size < 400px) { p { margin-bottom: 3px } }'#10 +
      '@container card (width > 60em) { p { padding-top: 4px } }'#10 +
      '@container (height > 50px) { p { padding-left: 6px } }'#10 +
      '@container style(--theme: dark) { span { color: rgb(1, 2, 3) } }'#10 +
      '@container card (min-width: 500px) { @container (min-width: 900px) { p { padding-right: 7px } } }'#10 +
      'span { width: 50cqw; height: 10cqh }', coAuthor);
    StyleAll(S);
    CheckComputed(WideCard, 'margin-top', '1px', 'no size query holds before layout');
    Wide.LaidOut := True;
    Narrow.LaidOut := True;
    Unnamed.LaidOut := True;
    Twin.LaidOut := True;
    Twin.ContentWidth := 900;
    S.Engine.TreeChanged;
    StyleAll(S);
    CheckComputed(WideCard, 'margin-top', '2px', '@container card (min-width: 500px) in a wide container');
    CheckComputed(NarrowCard, 'margin-top', '1px', '@container card (min-width: 500px) in a narrow container');
    CheckComputed(TwinCard, 'margin-top', '2px', 'containers sharing a style have children styled apart');
    CheckComputed(WideText, 'margin-left', '5px', 'the query container is the nearest one, not the parent');
    CheckComputed(NarrowText, 'margin-left', '0px', 'a sibling subtree in a narrow container shares nothing');
    CheckComputed(NarrowCard, 'margin-bottom', '3px', 'inline-size in an unnamed query');
    CheckComputed(WideCard, 'padding-top', '0px', 'em in a container query is the container''s');
    CheckComputed(WideCard, 'padding-left', '0px', 'an inline-size container cannot answer height');
    CheckComputed(Plain, 'padding-left', '6px', 'a size container answers height');
    CheckComputed(WideText, 'color', 'rgb(1, 2, 3)', 'style() of a custom property');
    CheckComputed(NarrowText, 'color', 'rgb(0, 0, 0)', 'style() not matching');
    CheckComputed(WideCard, 'padding-right', '0px', 'nested @container rules must all hold');
    CheckComputed(WideText, 'width', '400px', 'cqw against the nearest inline-size container');
    CheckComputed(NarrowText, 'width', '150px', 'cqw against another container (no shared style)');
    CheckComputed(WideText, 'height', '80px', 'cqh without a size container is the small viewport''s');
  finally
    StopStyler(S);
  end;
end;

procedure TestColorSchemes;
var
  S: TStyler;
  Html, Light, Dark, Child: TTestElement;
  Environment: TCssMediaEnvironment;
begin
  StartStyler(S, False);
  try
    Environment := DefaultMediaEnvironment;
    Environment.DarkColorScheme := True;
    S.Engine.SetEnvironment(Environment);
    Html := AddElement(nil, 'html', []);
    S.Root := Html;
    Light := AddElement(Html, 'p', ['class', 'light']);
    Dark := AddElement(Html, 'p', ['class', 'dark']);
    Child := AddElement(Dark, 'span', []);
    AddSheet(S, 'p { color: light-dark(rgb(1, 2, 3), rgb(4, 5, 6)); box-shadow: 1px 1px light-dark(red, lime); ' +
      'background-color: color-mix(in srgb, light-dark(white, black) 50%, red); scrollbar-color: red blue; ' +
      'text-underline-offset: 3px }'#10 +
      '.dark { color-scheme: light dark }', coAuthor);
    StyleAll(S);
    CheckComputed(Light, 'color', 'rgb(1, 2, 3)', 'light-dark() without a dark color scheme');
    CheckComputed(Dark, 'color', 'rgb(4, 5, 6)', 'light-dark() with color-scheme: light dark in a dark environment');
    CheckComputed(Light, 'box-shadow', 'rgb(255, 0, 0) 1px 1px', 'light-dark() in a shadow (light)');
    CheckComputed(Dark, 'box-shadow', 'rgb(0, 255, 0) 1px 1px', 'light-dark() in a shadow (dark)');
    CheckComputed(Dark, 'background-color', 'rgb(128, 0, 0)', 'light-dark() inside color-mix()');
    CheckComputed(Child, 'color', 'rgb(4, 5, 6)', 'the color inherits');
    CheckComputed(Child, 'scrollbar-color', 'rgb(255, 0, 0) rgb(0, 0, 255)', 'scrollbar-color inherits');
    CheckComputed(Child, 'text-underline-offset', '3px', 'text-underline-offset inherits');
  finally
    StopStyler(S);
  end;
end;

procedure CheckColorVector(const Text: string; Red, Green, Blue: Double);
var
  Value: TCssValue;
  Color: TCssColor;
begin
  Value := ParseColorText(Text);
  if (Value = nil) or not ResolveColor(Value, TransparentColor, False, Color) then
  begin
    Check(False, 'color parses: ' + Text);
    Value.Release;
    Exit;
  end;
  Value.Release;
  Color := ConvertColor(Color, csSrgb);
  Check((Abs(Color.Components[0] - Red) < 2E-4) and (Abs(Color.Components[1] - Green) < 2E-4) and
    (Abs(Color.Components[2] - Blue) < 2E-4), Format('%s is srgb(%.4f %.4f %.4f)', [Text, Red, Green, Blue]));
  if not ((Abs(Color.Components[0] - Red) < 2E-4) and (Abs(Color.Components[1] - Green) < 2E-4) and
    (Abs(Color.Components[2] - Blue) < 2E-4)) then
    WriteLn(Format('     got %.6f %.6f %.6f', [Color.Components[0], Color.Components[1], Color.Components[2]]));
end;

procedure TestColors;
var
  Color, Back: TCssColor;
  Space: TCssColorSpace;
begin
  {$I CssTest.ColorVectors.inc}
  { Round trips through every space. }
  Color := MakeRgbColor(0.2, 0.4, 0.6, 1);
  for Space := Low(TCssColorSpace) to High(TCssColorSpace) do
  begin
    Back := ConvertColor(ConvertColor(Color, Space), csSrgb);
    Check((Abs(Back.Components[0] - 0.2) < 1E-6) and (Abs(Back.Components[1] - 0.4) < 1E-6) and
      (Abs(Back.Components[2] - 0.6) < 1E-6), 'sRGB round trip through ' + ColorSpaceName(Space));
  end;
  Check(ColorToRgba8(ConvertColor(MakeColor(csDisplayP3, 1, 0, 0, 1), csSrgb)).Red = 255,
    'display-p3 red clips to sRGB red');
end;

function TokensText(Properties: TCssCustomProperties; const Name: string): string;
var
  Tokens: TCssTokenArray;
begin
  if Properties.Find(InternAtom(Name), Tokens) then
    Result := SerializeTokenArray(Tokens)
  else
    Result := '(none)';
end;

{ Layered custom property sets: a child set holds only its differences
  from the flat set below, is flattened past a few dozen, and a set
  equal to its parent's is the parent's. }
procedure TestCustomPropertySets;
var
  Root, Child, Grandchild, Same: TCssCustomProperties;
  Index: Integer;
begin
  Root := TCssCustomProperties.Over(nil);
  for Index := 0 to 99 do
    Root.Put(InternAtom('--root-' + IntToStr(Index)), TokenizeCss(IntToStr(Index) + 'px'));
  Root := Root.Finish(nil);
  Check(Root.Count = 100, 'custom properties: a flat set has its entries');

  Child := TCssCustomProperties.Over(Root);
  Child.Put(InternAtom('--root-5'), TokenizeCss('red'));
  Child.Put(InternAtom('--own'), TokenizeCss('1'));
  Child.Remove(InternAtom('--root-7'));
  Child := Child.Finish(Root);
  Check(Child <> Root, 'custom properties: a set with differences is its own');
  Check(TokensText(Child, '--root-5') = 'red', 'custom properties: a difference hides the base value');
  Check(TokensText(Child, '--root-6') = '6px', 'custom properties: the rest comes from the base');
  Check(TokensText(Child, '--root-7') = '(none)', 'custom properties: a removed name is gone');
  Check(Child.Count = 100, 'custom properties: one added, one removed');

  Grandchild := TCssCustomProperties.Over(Child);
  Grandchild.Put(InternAtom('--deeper'), TokenizeCss('2'));
  Grandchild := Grandchild.Finish(Child);
  Check(TokensText(Grandchild, '--root-5') = 'red', 'custom properties: differences are carried down');
  Check(TokensText(Grandchild, '--root-7') = '(none)', 'custom properties: removals are carried down');
  Check(TokensText(Grandchild, '--deeper') = '2', 'custom properties: and the set''s own');

  Same := TCssCustomProperties.Over(Child);
  Same := Same.Finish(Child);
  Check(Same = Child, 'custom properties: a set with nothing changed is the parent''s');
  Same.Release;

  Same := TCssCustomProperties.Over(Root);
  Same.Put(InternAtom('--root-5'), TokenizeCss('red'));
  Same.Put(InternAtom('--own'), TokenizeCss('1'));
  Same.Remove(InternAtom('--root-7'));
  Same := Same.Finish(Root);
  Check(Same.Equals(Child) and Child.Equals(Same), 'custom properties: equal sets made apart are equal');
  Check(not Grandchild.Equals(Child), 'custom properties: a set with one more is not equal');
  Same.Release;

  Same := TCssCustomProperties.Over(Grandchild);
  for Index := 0 to 49 do
    Same.Put(InternAtom('--many-' + IntToStr(Index)), TokenizeCss(IntToStr(Index)));
  Same := Same.Finish(Grandchild);
  Check(Same.Count = 151, 'custom properties: a set with many differences, flattened, has them all');
  Check((TokensText(Same, '--root-5') = 'red') and (TokensText(Same, '--root-7') = '(none)') and
    (TokensText(Same, '--many-49') = '49') and (TokensText(Same, '--root-99') = '99px'),
    'custom properties: flattening keeps every value');
  Same.Release;

  Grandchild.Release;
  Child.Release;
  Root.Release;
end;

{ Elements declaring no custom property share their parent's set, also
  with registered properties that do not inherit (their initial values
  are what the parent has). }
procedure TestCustomPropertySharing;
var
  S: TStyler;
  Html, Body, Plain, Declaring, Below: TTestElement;
begin
  StartStyler(S, False);
  try
    Html := AddElement(nil, 'html', []);
    S.Root := Html;
    Body := AddElement(Html, 'body', []);
    Plain := AddElement(Body, 'div', []);
    Declaring := AddElement(Body, 'div', ['class', 'declaring']);
    Below := AddElement(Declaring, 'span', []);
    AddSheet(S,
      '@property --local { syntax: "<length>"; inherits: false; initial-value: 4px }'#10 +
      '@property --shared { syntax: "<color>"; inherits: true; initial-value: red }'#10 +
      ':root { --a: 1px; --b: 2px }'#10 +
      '.declaring { --a: 9px; --local: 7px; --shared: blue; width: var(--local); height: var(--a) }'#10 +
      'span { width: var(--local); height: var(--b) }', coAuthor);
    StyleAll(S);
    Check(Body.Style.Custom = Html.Style.Custom, 'custom property sharing: an element declaring none shares');
    Check(Plain.Style.Custom = Html.Style.Custom, 'custom property sharing: also with registered properties');
    Check(Declaring.Style.Custom <> Html.Style.Custom, 'custom property sharing: a declaring element has its own');
    CheckComputed(Declaring, 'width', '7px', 'custom property sharing: a non-inherited registered value');
    CheckComputed(Below, 'width', '4px', 'custom property sharing: not inherited, the initial value below');
    CheckComputed(Below, 'height', '2px', 'custom property sharing: the root''s value through the layer');
    Check(TokensText(Below.Style.Custom, '--shared') = 'blue', 'custom property sharing: an inherited registered value');
    Check(TokensText(Plain.Style.Custom, '--local') = '4px', 'custom property sharing: the initial value everywhere');
  finally
    StopStyler(S);
  end;
end;

{ What a class, id or attribute change asks to be styled again, by
  where the selectors have the name. }
procedure TestNameInvalidation;
var
  S: TStyler;

  procedure CheckName(Kind: TCssSelectorNameKind; const Name: string; Expected: TCssNameInvalidation;
    const What: string);
  begin
    Check(S.Engine.NameInvalidation(Kind, InternAtom(Name)) = Expected, 'name invalidation: ' + What);
  end;

begin
  StartStyler(S, False);
  try
    S.Root := AddElement(nil, 'html', []);
    AddSheet(S,
      '.a .b { color: red } .c + .d { color: red } #x { color: red } [data-y] > p { color: red }'#10 +
      ':is(.e .f) { color: red } .g:has(.h) { color: red } li:nth-child(2 of .k) { color: red }'#10 +
      '.Mixed { color: red } :not(.n) { color: red } .s ~ div .t { color: red }', coAuthor);
    CheckName(snClass, 'a', [niDescendants], 'left of a descendant combinator');
    CheckName(snClass, 'b', [niSelf], 'the subject');
    CheckName(snClass, 'c', [niSiblings], 'left of a sibling combinator');
    CheckName(snId, 'x', [niSelf], 'an id');
    CheckName(snAttribute, 'data-y', [niDescendants], 'an attribute');
    CheckName(snClass, 'e', [niSelf, niDescendants, niSiblings], 'in a complex argument');
    CheckName(snClass, 'f', [niSelf], 'the subject of an argument');
    CheckName(snClass, 'h', [niEverywhere], 'inside :has()');
    CheckName(snClass, 'k', [niEverywhere], 'the selector of :nth-child(of)');
    CheckName(snClass, 'mixed', [niSelf], 'any case');
    CheckName(snClass, 'n', [niSelf], 'inside :not()');
    CheckName(snClass, 's', [niSiblings], 'left of siblings and descendants');
    CheckName(snClass, 'unknown', [], 'a name no selector has');
  finally
    StopStyler(S);
  end;
end;

procedure RunCascadeTests;
begin
  TestOrigins;
  TestLayers;
  TestRevertAndKeywords;
  TestComputedValues;
  TestCalcCensoring;
  TestUserAgentSheet;
  TestMediaQueries;
  TestColorSchemes;
  TestWhiteSpace;
  TestScopesAndStartingStyle;
  TestCounterStyles;
  TestAttrFunction;
  TestContainerQueries;
  TestResolvedValues;
  TestMonospaceFontSize;
  TestColors;
  TestCustomPropertySets;
  TestCustomPropertySharing;
  TestNameInvalidation;
end;

end.
