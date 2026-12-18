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
  Tokenizer cases (CSS Syntax 3) and parse-and-serialize round trips of
  style sheets, values and shorthands.
}
unit CssTest.Syntax;

{$mode objfpc}
{$H+}

interface

procedure RunSyntaxTests;

implementation

uses
  SysUtils, TestChecks, Css.Tokens, Css.Tokenizer, Css.Serialization, Css.Values, Css.Colors, Css.PropertyIds,
  Css.Properties, Css.Grammar, Css.Declarations, Css.Stylesheets, Css.Parser, Css.Shorthands,
  Css.PropertyParsers, Css.Supports, Css.MediaQueries;

{ The tokens as "kind:text" words. }
function Describe(const Source: string): string;
const
  Names: array[TCssTokenKind] of string = ('ident', 'function', 'at', 'hash', 'string', 'bad-string', 'url',
    'bad-url', 'delim', 'number', 'percentage', 'dimension', 'ws', 'cdo', 'cdc', 'colon', 'semicolon', 'comma',
    '[', ']', '(', ')', '{', '}', 'eof');
var
  Tokens: TCssTokenArray;
  Index: Integer;
  Token: PCssToken;
  Text: string;
begin
  Tokens := TokenizeCss(Source);
  Result := '';
  for Index := 0 to High(Tokens) do
  begin
    Token := @Tokens[Index];
    if Token^.Kind = tkEof then
      Break;
    Text := Names[Token^.Kind];
    case Token^.Kind of
      tkIdent, tkFunction, tkAtKeyword, tkString, tkUrl, tkDelim:
        Text := Text + ':' + Token^.Text;
      tkHash:
        if tfIdHash in Token^.Flags then
          Text := Text + ':id:' + Token^.Text
        else
          Text := Text + ':' + Token^.Text;
      tkNumber, tkPercentage:
        begin
          Text := Text + ':' + SerializeNumber(Token^.Number);
          if tfInteger in Token^.Flags then
            Text := Text + 'i';
        end;
      tkDimension:
        Text := Text + ':' + SerializeNumber(Token^.Number) + ':' + Token^.Text;
    end;
    if Result <> '' then
      Result := Result + ' ';
    Result := Result + Text;
  end;
end;

procedure CheckTokens(const Source, Expected: string);
var
  Actual: string;
begin
  Actual := Describe(Source);
  Check(Actual = Expected, 'tokens of ' + Source);
  if Actual <> Expected then
    WriteLn('     got: ', Actual);
end;

procedure TestTokenizer;
begin
  CheckTokens('a{color:red}', 'ident:a { ident:color colon ident:red }');
  CheckTokens('#abc #1a', 'hash:id:abc ws hash:1a');
  CheckTokens('12 +3.5 -.5e2 10% 4px 1e3x', 'number:12i ws number:3.5 ws number:-50 ws percentage:10i ws ' +
    'dimension:4:px ws dimension:1000:x');
  CheckTokens('"a\"b" ''c\41 d''', 'string:a"b ws string:cAd');
  CheckTokens('"line'#10'x"', 'bad-string ws ident:x string:');
  CheckTokens('a\'#10, 'ident:a delim:\ ws');
  CheckTokens('url( a.png ) url("b") url(a b)', 'url:a.png ws function:url string:b ) ws bad-url');
  CheckTokens('/* c */ a /**/ b', 'ws ident:a ws ws ident:b');
  CheckTokens('<!-- --> @media -->', 'cdo ws cdc ws at:media ws cdc');
  CheckTokens('\31 23 -\-x --var', 'ident:123 ws ident:--x ws ident:--var');
  CheckTokens('a\', 'ident:a' + #$EF#$BF#$BD);
  CheckTokens('U+0-7F', 'ident:U number:0i dimension:-7:F');
  CheckTokens('1.0 2.', 'number:1 ws number:2i delim:.');
  CheckTokens('é', 'ident:é');
  CheckTokens('a'#0'b', 'ident:a' + #$EF#$BF#$BD + 'b');
  CheckTokens('x'#13#10'y', 'ident:x ws ident:y');
  CheckTokens(':not(a,b)[x]', 'colon function:not ident:a comma ident:b ) [ ident:x ]');
  Check(SerializeIdentifier('1a') = '\31 a', 'identifier starting with a digit is escaped');
  Check(SerializeIdentifier('a b') = 'a\ b', 'identifier with a space is escaped');
  Check(SerializeString('a"b\') = '"a\"b\\"', 'string escaping');
  Check(SerializeNumber(0.1 + 0.2) = '0.3', 'number serialization rounds to six decimals');
  Check(SerializeTokenArray(TokenizeCss('a /**/ b 1px  2')) = 'a b 1px 2', 'token serialization collapses spaces');
  Check(SerializeTokenArray(TokenizeCss('a/**/b')) = 'a/**/b', 'token serialization keeps idents apart');
end;

procedure CheckValue(const PropertyName, Text, Expected: string);
var
  Value: TCssValue;
  Actual: string;
begin
  Value := ParseLonghandValue(PropertyByName(PropertyName), TCssTokenCursor.Create(TokenizeCss(Text)));
  if Value = nil then
    Actual := '(invalid)'
  else
    Actual := Value.Serialize;
  Value.Release;
  Check(Actual = Expected, PropertyName + ': ' + Text);
  if Actual <> Expected then
    WriteLn('     got: ', Actual, ' expected: ', Expected);
end;

{ A color's value once resolved (its declared spelling aside). }
procedure CheckResolvedColor(const Text, Expected: string);
var
  Value: TCssValue;
  Actual: string;
begin
  Value := ParseLonghandValue(cpColor, TCssTokenCursor.Create(TokenizeCss(Text)));
  if Value = nil then
    Actual := '(invalid)'
  else if Value.Kind = vkColor then
    Actual := SerializeColor(Value.Color)
  else
    Actual := '(not resolved)';
  Value.Release;
  Check(Actual = Expected, 'resolved color: ' + Text);
  if Actual <> Expected then
    WriteLn('     got: ', Actual, ' expected: ', Expected);
end;

procedure TestValues;
begin
  CheckValue('width', '10px', '10px');
  CheckValue('width', '0', '0px');
  CheckValue('width', '-1px', '(invalid)');
  { The prefixed content sizes are the standard ones. }
  CheckValue('width', 'fit-content', 'fit-content');
  CheckValue('width', '-moz-fit-content', 'fit-content');
  CheckValue('width', '-webkit-fit-content', 'fit-content');
  CheckValue('min-width', '-webkit-min-content', 'min-content');
  CheckValue('max-width', '-moz-max-content', 'max-content');
  { Integers past the 32-bit range are clamped (hCaptcha's z-index:
    9999999999999), still invalid below a property's minimum. }
  CheckValue('z-index', '9999999999999', '2147483647');
  CheckValue('z-index', '-9999999999999', '-2147483648');
  CheckValue('column-count', '0', '(invalid)');
  CheckValue('column-count', '99999999999', '2147483647');
  CheckValue('margin-top', '-1px', '-1px');
  CheckValue('width', 'calc(100% - 2em + 3px)', 'calc(100% - 2em + 3px)');
  CheckValue('width', 'calc(2px * 3 + 1in)', 'calc(102px)');
  CheckValue('width', 'calc(1px+2px)', '(invalid)');
  CheckValue('width', 'min(10px, 2em)', 'min(10px, 2em)');
  CheckValue('width', 'clamp(10px, 50%, 1in)', 'clamp(10px, 50%, 96px)');
  CheckValue('width', 'calc(10px * 2px)', '(invalid)');
  CheckValue('opacity', 'calc(1 / 2)', 'calc(0.5)');
  CheckValue('rotate', 'calc(asin(1))', 'calc(90deg)');
  CheckValue('width', 'calc(round(up, 12px, 5px))', 'calc(15px)');
  CheckValue('width', 'fit-content(20%)', 'fit-content(20%)');
  { Legacy line clamping. }
  CheckValue('-webkit-line-clamp', '3', '3');
  CheckValue('-webkit-line-clamp', 'none', 'none');
  CheckValue('-webkit-line-clamp', '2px', '(invalid)');
  CheckValue('-webkit-box-orient', 'vertical', 'vertical');
  CheckValue('-webkit-box-orient', 'block-axis', 'block-axis');
  CheckValue('mask-composite', 'exclude', 'exclude');
  CheckValue('mask-composite', 'add, subtract', 'add, subtract');
  CheckValue('mask-composite', 'xor', '(invalid)');
  { A color with two positions is two stops: one is enough. }
  CheckValue('background-image', 'linear-gradient(#fff 0 0)', 'linear-gradient(rgb(255, 255, 255) 0px 0px)');
  CheckValue('background-image', 'linear-gradient(#fff 0)', '(invalid)');
  CheckValue('color', 'RED', 'red');
  CheckValue('color', '#0f08', 'rgba(0, 255, 0, 0.533)');
  CheckValue('color', 'rgb(255 0 0 / 50%)', 'rgba(255, 0, 0, 0.5)');
  CheckValue('color', 'rgb(255, 0%, 0)', '(invalid)');
  CheckValue('color', 'hsl(120deg 100% 25% / 0.5)', 'rgba(0, 128, 0, 0.5)');
  CheckValue('color', 'oklch(70% 0.1 200)', 'oklch(0.7 0.1 200)');
  CheckValue('color', 'lab(50 none -30)', 'lab(50 none -30)');
  CheckValue('color', 'color(display-p3 1 0 0 / 0.25)', 'color(display-p3 1 0 0 / 0.25)');
  CheckValue('color', 'currentColor', 'currentcolor');
  CheckValue('color', 'Canvas', 'canvas');
  CheckValue('color', 'color-mix(in oklch, currentcolor 30%, blue)', 'color-mix(in oklch, currentcolor 30%, blue)');
  { light-dark() waits for the element's color scheme. }
  CheckValue('color', 'light-dark(white, #000)', 'light-dark(white, rgb(0, 0, 0))');
  CheckValue('color', 'light-dark(white)', '(invalid)');
  CheckValue('color', 'light-dark(white, black, red)', '(invalid)');
  { Relative colors (CSS Color 5) of an absolute origin are resolved when parsed. }
  CheckResolvedColor('rgb(from #0f0 calc(g / 2) g b)', 'color(srgb 0.5 1 0)');
  { Declared, a relative color reads back as written; color-mix() of
    absolute colors as the function (its percentages completed); named
    colors keep their names, hex ones become rgb(). }
  CheckValue('color', 'rgb(from red r g b / 50%)', 'rgb(from red r g b / 50%)');
  CheckValue('color', 'color-mix(in srgb, red 30%, blue)', 'color-mix(in srgb, red 30%, blue 70%)');
  CheckValue('color', 'color-mix(in srgb, red, blue)', 'color-mix(in srgb, red, blue)');
  CheckResolvedColor('color-mix(in srgb, red, blue)', 'color(srgb 0.5 0 0.5)');
  CheckValue('color', 'Transparent', 'transparent');
  CheckValue('color', '#f00', 'rgb(255, 0, 0)');
  CheckResolvedColor('rgb(from red r g b / 50%)', 'color(srgb 1 0 0 / 0.5)');
  CheckResolvedColor('rgb(from rgb(255 0 0 / 0.25) r g b)', 'color(srgb 1 0 0 / 0.25)');
  CheckResolvedColor('rgb(from red r g b / calc(alpha / 2))', 'color(srgb 1 0 0 / 0.5)');
  CheckResolvedColor('hsl(from rgb(255 0 0) calc(h + 120) s l)', 'color(srgb 0 1 0)');
  CheckResolvedColor('oklch(from oklch(0.5 0.1 30) l c calc(h + 90))', 'oklch(0.5 0.1 120)');
  CheckResolvedColor('lab(from lab(50 10 20) l b a)', 'lab(50 20 10)');
  CheckResolvedColor('color(from color(display-p3 1 0 0) display-p3 g r b)', 'color(display-p3 0 1 0)');
  CheckResolvedColor('color(from color(xyz 0.1 0.2 0.3) xyz z y x)', 'color(xyz-d65 0.3 0.2 0.1)');
  CheckValue('color', 'rgb(from red r, g, b)', '(invalid)');
  CheckValue('color', 'rgb(from red r g x)', '(invalid)');
  CheckValue('color', 'rgb(from nonsense r g b)', '(invalid)');
  { 30% of 255 is 76.5, which rounds up. }
  CheckValue('color', 'rgb(10% 20% 30%)', 'rgb(26, 51, 77)');
  { Legacy keywords that stand for others. }
  CheckValue('overflow-x', 'overlay', 'auto');
  CheckValue('writing-mode', 'tb-rl', 'vertical-rl');
  CheckValue('writing-mode', 'lr', 'horizontal-tb');
  CheckValue('pointer-events', 'visiblePainted', 'visiblepainted');
  CheckValue('background-image', 'linear-gradient(to right, red 10%, blue)',
    'linear-gradient(to right, red 10%, blue)');
  CheckValue('background-image', 'radial-gradient(circle at top left, red, 30%, blue 50px), url(a.png)',
    'radial-gradient(circle at left top, red, 30%, blue 50px), url("a.png")');
  CheckValue('background-image', 'conic-gradient(from 45deg in oklch, red, blue 90deg)',
    'conic-gradient(from 45deg in oklch, red, blue 90deg)');
  CheckValue('background-image', 'linear-gradient(red)', '(invalid)');
  CheckValue('transform', 'translate(10px, 20%) rotate(45deg) scale(1.5)', 'translate(10px, 20%) rotate(45deg) scale(1.5)');
  CheckValue('transform', 'rotate(10px)', '(invalid)');
  CheckValue('display', 'inline flow-root', 'inline-block');
  CheckValue('display', 'block flex', 'flex');
  CheckValue('display', 'inline list-item', 'inline list-item');
  CheckValue('display', 'flex block', 'flex');
  CheckValue('display', 'block inline', '(invalid)');
  CheckValue('display', 'grid list-item', '(invalid)');
  CheckValue('grid-template-columns', '[a] repeat(auto-fill, minmax(100px, 1fr)) [b c] 20px',
    '[a] repeat(auto-fill, minmax(100px, 1fr)) [b c] 20px');
  CheckValue('grid-template-areas', '"a a b" "c c b"', '"a a b" "c c b"');
  CheckValue('grid-template-areas', '"a b a"', '(invalid)');
  CheckValue('grid-row-start', 'span 2 foo', 'span 2 foo');
  CheckValue('grid-row-start', '0', '(invalid)');
  CheckValue('box-shadow', '1px 2px 3px red inset, 0 0 black', 'red 1px 2px 3px inset, black 0px 0px');
  CheckValue('font-family', 'Helvetica Neue, "Arial", sans-serif', 'Helvetica Neue, "Arial", sans-serif');
  CheckValue('font-weight', '1001', '(invalid)');
  CheckValue('text-decoration-line', 'underline overline', 'underline overline');
  CheckValue('text-decoration-line', 'underline underline', '(invalid)');
  CheckValue('content', '"a" counter(x, upper-roman) attr(title) / "alt"', '"a" counter(x, upper-roman) attr(title) / "alt"');
  CheckValue('transition-timing-function', 'cubic-bezier(0.1, 2, 0.3, 1), steps(4, jump-end)',
    'cubic-bezier(0.1, 2, 0.3, 1), steps(4, jump-end)');
  CheckValue('transition-timing-function', 'cubic-bezier(2, 0, 0, 1)', '(invalid)');
  CheckValue('object-position', 'left 10px top', 'left 10px top');
  CheckValue('aspect-ratio', '16 / 9', '16 / 9');
  CheckValue('width', 'var(--x)', '(invalid)');
end;

procedure CheckShorthand(const Name, Text, Expected: string);
var
  Block: TCssDeclarationBlock;
  Actual: string;
begin
  Block := TCssDeclarationBlock.Create;
  try
    if Block.AddParsed(Name, TCssTokenCursor.Create(TokenizeCss(Text)), False) then
      Actual := Block.Serialize
    else
      Actual := '(invalid)';
  finally
    Block.Free;
  end;
  Check(Actual = Expected, Name + ': ' + Text);
  if Actual <> Expected then
    WriteLn('     got: ', Actual, #10'     expected: ', Expected);
end;

procedure CheckLonghand(const Name, Text, Longhand, Expected: string);
var
  Block: TCssDeclarationBlock;
  Actual: string;
begin
  Block := TCssDeclarationBlock.Create;
  try
    Block.AddParsed(Name, TCssTokenCursor.Create(TokenizeCss(Text)), False);
    Actual := Block.PropertyValue(Longhand);
  finally
    Block.Free;
  end;
  Check(Actual = Expected, Name + ': ' + Text + ' gives ' + Longhand);
  if Actual <> Expected then
    WriteLn('     got: ', Actual, ' expected: ', Expected);
end;

procedure TestShorthands;
begin
  { white-space and text-wrap are shorthands of white-space-collapse,
    text-wrap-mode and text-wrap-style (CSS Text 4). }
  { Shorthands written back as browsers write them: initial parts left
    out, in the shorthand's own order (answers from Firefox). }
  CheckShorthand('border', 'solid 1px red', 'border: 1px solid red;');
  CheckShorthand('border', 'dashed', 'border: dashed;');
  CheckShorthand('border', 'currentcolor', 'border: medium;');
  CheckShorthand('outline', '2px solid blue', 'outline: blue solid 2px;');
  CheckShorthand('outline', 'currentcolor', 'outline: none;');
  CheckShorthand('column-rule', '1px solid red', 'column-rule: 1px solid red;');
  CheckShorthand('border-radius', '1px 2px 3px 4px / 5px 6px', 'border-radius: 1px 2px 3px 4px / 5px 6px;');
  CheckShorthand('border-radius', '10px / 20px', 'border-radius: 10px / 20px;');
  CheckShorthand('border-radius', '50%', 'border-radius: 50%;');
  CheckShorthand('border-image', 'linear-gradient(red, blue) 1', 'border-image: linear-gradient(red, blue) 1;');
  CheckShorthand('background', 'bottom', 'background: center bottom;');
  CheckShorthand('background', 'url(a.png) no-repeat center / cover, blue',
    'background: url("a.png") center center / cover no-repeat, blue;');
  CheckShorthand('background', 'content-box', 'background: content-box;');
  CheckShorthand('background', 'padding-box border-box red', 'background: red;');
  CheckShorthand('background-position', 'left', 'background-position: left center;');
  CheckShorthand('list-style', 'square url(a.png)', 'list-style: url("a.png") square;');
  CheckShorthand('list-style', 'disc inside', 'list-style: inside;');
  CheckShorthand('list-style', 'outside', 'list-style: outside;');
  CheckShorthand('text-decoration', 'underline dotted red', 'text-decoration: underline dotted red;');
  CheckShorthand('text-decoration', 'underline wavy from-font', 'text-decoration: underline from-font wavy;');
  CheckShorthand('text-decoration', 'currentcolor', 'text-decoration: none;');
  CheckShorthand('transition', 'opacity 0.3s ease-in-out', 'transition: opacity 0.3s ease-in-out;');
  CheckShorthand('transition', 'all 1s', 'transition: 1s;');
  CheckShorthand('transition', 'ease', 'transition: all;');
  CheckShorthand('transition', 'color 1s 2s, opacity', 'transition: color 1s 2s, opacity;');
  CheckShorthand('animation', 'spin 1s linear infinite', 'animation: 1s linear infinite spin;');
  CheckShorthand('animation', 'a 1s, b 2s', 'animation: 1s a, 2s b;');
  CheckShorthand('animation', 'alternate', 'animation: alternate;');
  CheckShorthand('animation', 'ease 1s', 'animation: 1s;');
  CheckShorthand('columns', '2 100px', 'columns: 100px 2;');
  CheckShorthand('columns', 'auto', 'columns: auto;');
  CheckShorthand('text-emphasis', 'open circle red', 'text-emphasis: open circle red;');
  CheckShorthand('text-emphasis', 'filled dot', 'text-emphasis: dot;');
  CheckShorthand('marker', 'url(#m)', 'marker: url("#m");');
  CheckShorthand('font-synthesis', 'style weight', 'font-synthesis: weight style;');
  CheckShorthand('font-synthesis', 'none', 'font-synthesis: none;');
  CheckShorthand('font-synthesis', 'weight weight', '(invalid)');
  CheckShorthand('page-break-before', 'always', 'page-break-before: always;');
  CheckShorthand('page-break-inside', 'left', '(invalid)');
  CheckShorthand('contain-intrinsic-size', 'auto 10px', 'contain-intrinsic-size: auto 10px;');
  CheckShorthand('contain-intrinsic-size', '10px auto none', 'contain-intrinsic-size: 10px auto none;');
  CheckLonghand('page-break-after', 'always', 'break-after', 'page');
  CheckLonghand('font-synthesis', 'small-caps', 'font-synthesis-weight', 'none');
  CheckLonghand('marker', 'none', 'marker-mid', 'none');
  CheckShorthand('font', 'bold 1.2em/1.5 Arial, sans-serif', 'font: bold 1.2em / 1.5 Arial, sans-serif;');
  CheckShorthand('font', 'italic small-caps condensed 12px serif', 'font: italic small-caps condensed 12px serif;');
  CheckShorthand('font-variant', 'small-caps', 'font-variant: small-caps;');
  CheckShorthand('font-variant', 'none', 'font-variant: none;');
  CheckShorthand('mask', 'url(m.svg) no-repeat', 'mask: url("m.svg") no-repeat;');
  CheckShorthand('container', 'card / inline-size', 'container: card / inline-size;');
  CheckShorthand('grid-area', '2 / 1', 'grid-area: 2 / 1;');
  CheckShorthand('grid-area', 'a', 'grid-area: a;');
  CheckShorthand('grid-template', 'none', 'grid-template: none;');
  CheckShorthand('flex-flow', 'row wrap', 'flex-flow: wrap;');
  CheckLonghand('-webkit-text-stroke', 'red 2px', '-webkit-text-stroke-width', '2px');
  CheckLonghand('-webkit-text-stroke', 'red 2px', '-webkit-text-stroke-color', 'red');
  CheckValue('-webkit-text-fill-color', 'transparent', 'transparent');
  CheckLonghand('-webkit-background-clip', 'text', 'background-clip', 'text');
  CheckValue('background-image', '-webkit-linear-gradient(top, red, blue)', 'linear-gradient(to bottom, red, blue)');
  CheckValue('background-image', '-webkit-linear-gradient(left top, red, blue)',
    'linear-gradient(to right bottom, red, blue)');
  CheckValue('background-image', '-webkit-linear-gradient(0deg, red, blue)', 'linear-gradient(90deg, red, blue)');
  CheckValue('background-image', '-webkit-linear-gradient(red, blue)', 'linear-gradient(red, blue)');
  CheckValue('background-image', '-webkit-repeating-linear-gradient(45deg, red 0, blue 10px)',
    'repeating-linear-gradient(45deg, red 0px, blue 10px)');
  CheckValue('background-image', '-webkit-radial-gradient(center, circle cover, red, blue)',
    'radial-gradient(circle farthest-corner at center center, red, blue)');
  CheckValue('background-image', '-webkit-gradient(linear, left top, left bottom, from(red), to(blue))',
    'linear-gradient(180deg, red 0%, blue 100%)');
  CheckValue('background-image', '-webkit-gradient(linear, 0% 0%, 100% 0%, from(red), color-stop(0.5, lime), to(blue))',
    'linear-gradient(90deg, red 0%, lime 50%, blue 100%)');
  CheckValue('background-image', '-webkit-gradient(radial, 50% 50%, 0, 50% 50%, 40, from(red), to(blue))',
    'radial-gradient(circle 40px at 50% 50%, red 0%, blue 100%)');
  CheckValue('background-image', '-webkit-gradient(wavy, 0 0, 1 1, from(red))', '(invalid)');
  CheckValue('color', 'rgb(from currentcolor r g b / 50%)', 'rgb(from currentcolor r g b / 50%)');
  CheckValue('color', 'hsl(from rgb(from currentcolor r g b) h s l)', 'hsl(from rgb(from currentcolor r g b) h s l)');
  CheckValue('color', 'rgb(from currentcolor r g)', '(invalid)');
  CheckValue('color', 'rgb(from currentcolor r g q)', '(invalid)');
  CheckValue('break-before', 'avoid-page', 'avoid-page');
  CheckValue('break-inside', 'column', '(invalid)');
  CheckValue('box-decoration-break', 'clone', 'clone');
  CheckValue('zoom', '150%', '150%');
  CheckValue('zoom', '-1', '(invalid)');
  CheckValue('field-sizing', 'content', 'content');
  CheckValue('contain-intrinsic-width', 'auto 300px', 'auto 300px');
  CheckValue('contain-intrinsic-height', 'auto', '(invalid)');
  CheckValue('offset-path', 'path("M 0 0 L 10 10")', 'path("M 0 0 L 10 10")');
  CheckValue('offset-path', 'circle(10px)', 'circle(10px)');
  CheckValue('offset-rotate', 'reverse 30deg', 'reverse 30deg');
  CheckValue('offset-position', 'left top', 'left top');
  CheckValue('offset-distance', '50%', '50%');
  CheckValue('shape-outside', 'circle(50%) margin-box', 'circle(50%) margin-box');
  CheckValue('shape-margin', '-1px', '(invalid)');
  CheckValue('text-emphasis-style', 'sesame open', 'open sesame');
  CheckValue('text-emphasis-style', '"*"', '"*"');
  CheckValue('text-emphasis-position', 'right under', 'under');
  CheckValue('text-emphasis-position', 'left', '(invalid)');
  CheckValue('ruby-position', 'under', 'under');
  CheckValue('math-depth', 'auto-add', 'auto-add');
  CheckValue('font-variant-emoji', 'emoji', 'emoji');
  CheckValue('hyphenate-character', '"-"', '"-"');
  CheckValue('dominant-baseline', 'central', 'central');
  CheckValue('flood-opacity', '50%', '50%');
  CheckValue('marker-start', 'url(#a)', 'url("#a")');
  CheckValue('r', '-2px', '(invalid)');
  CheckValue('d', 'path("M0 0")', 'path("M0 0")');
  CheckValue('anchor-name', '--a, --b', '--a, --b');
  CheckValue('position-anchor', '--a', '--a');
  CheckValue('animation-timeline', '--scroll-tl, auto', '--scroll-tl, auto');
  CheckValue('anchor-name', 'red', '(invalid)');
  CheckValue('view-transition-name', 'hero', 'hero');
  CheckValue('scroll-snap-type', 'x mandatory', 'x mandatory');
  CheckValue('scroll-snap-type', 'y proximity', 'y');
  CheckValue('scroll-snap-type', 'mandatory', '(invalid)');
  CheckValue('scroll-snap-align', 'center center', 'center');
  CheckValue('scroll-snap-align', 'start end', 'start end');
  CheckValue('scroll-margin-top', '10%', '(invalid)');
  CheckShorthand('scroll-margin', '1px 2px 1px 2px', 'scroll-margin: 1px 2px;');
  CheckShorthand('scroll-padding', 'auto 10%', 'scroll-padding: auto 10%;');
  CheckShorthand('scroll-padding-inline', '5px 5px', 'scroll-padding-inline: 5px;');
  CheckShorthand('overscroll-behavior', 'contain none', 'overscroll-behavior: contain none;');
  CheckLonghand('overscroll-behavior', 'contain', 'overscroll-behavior-y', 'contain');
  CheckShorthand('white-space', 'pre', 'white-space: pre;');
  CheckShorthand('white-space', 'preserve nowrap', 'white-space: pre;');
  CheckShorthand('white-space', 'nowrap', 'white-space: nowrap;');
  CheckShorthand('white-space', 'pre-line', 'white-space: pre-line;');
  CheckShorthand('white-space', 'break-spaces', 'white-space: break-spaces;');
  CheckShorthand('white-space', 'preserve-breaks nowrap', 'white-space: preserve-breaks nowrap;');
  CheckShorthand('white-space', 'pre nowrap', '(invalid)');
  CheckShorthand('text-wrap', 'balance', 'text-wrap: balance;');
  CheckShorthand('text-wrap', 'nowrap', 'text-wrap: nowrap;');
  CheckShorthand('text-wrap', 'pretty nowrap', 'text-wrap: nowrap pretty;');
  CheckLonghand('white-space', 'pre-wrap', 'white-space-collapse', 'preserve');
  CheckLonghand('text-wrap', 'nowrap', 'text-wrap-mode', 'nowrap');
  { Vendor prefixed aliases are the same properties. }
  CheckLonghand('-webkit-transition-duration', '2s', 'transition-duration', '2s');
  CheckLonghand('-webkit-flex-direction', 'column', 'flex-direction', 'column');
  CheckLonghand('-webkit-justify-content', 'center', 'justify-content', 'center');
  CheckLonghand('-webkit-border-top-left-radius', '3px', 'border-top-left-radius', '3px');
  CheckLonghand('-moz-transform', 'scale(2)', 'transform', 'scale(2)');
  CheckLonghand('-moz-margin-start', '4px', 'margin-inline-start', '4px');
  CheckLonghand('-webkit-flex-flow', 'row wrap', 'flex-wrap', 'wrap');
  Check(PropertyByName('-webkit-nonsense') = cpInvalid, 'an unknown prefixed name is no property');
  CheckShorthand('margin', '1px 2px 1px 2px', 'margin: 1px 2px;');
  CheckShorthand('padding', '1px 2px 3px', 'padding: 1px 2px 3px;');
  CheckShorthand('margin', 'inherit', 'margin: inherit;');
  CheckShorthand('margin', '1px var(--x)', 'margin: 1px var(--x);');
  CheckShorthand('inset', '0 auto', 'inset: 0px auto;');
  CheckShorthand('gap', '1em', 'gap: 1em;');
  CheckShorthand('overflow', 'hidden auto', 'overflow: hidden auto;');
  CheckShorthand('border-top', 'solid 2px red', 'border-top: 2px solid red;');
  CheckShorthand('flex', '1', 'flex: 1 1 0%;');
  CheckShorthand('flex', 'none', 'flex: 0 0 auto;');
  CheckShorthand('flex', 'auto', 'flex: 1 1 auto;');
  CheckShorthand('flex', '2 30px', 'flex: 2 1 30px;');
  CheckShorthand('margin', '1px 2px 3px 4px 5px', '(invalid)');
  CheckShorthand('grid-row', 'a', 'grid-row: a;');
  CheckShorthand('grid-row', '2 / span 3', 'grid-row: 2 / span 3;');
  CheckShorthand('place-items', 'center', 'place-items: center;');
  CheckLonghand('border', '1px solid', 'border-left-color', 'currentcolor');
  CheckLonghand('border', '1px solid', 'border-image-slice', '100%');
  CheckLonghand('border-radius', '1px 2px / 3px', 'border-bottom-left-radius', '2px 3px');
  CheckLonghand('font', 'italic bold 12px/1.5 "Helvetica Neue", serif', 'line-height', '1.5');
  CheckLonghand('font', 'italic bold 12px/1.5 "Helvetica Neue", serif', 'font-family', '"Helvetica Neue", serif');
  CheckLonghand('font', 'small-caps 1em serif', 'font-variant-caps', 'small-caps');
  CheckLonghand('font', '12px', 'font-size', '');
  CheckLonghand('background', 'url(x.png) no-repeat center / cover, blue', 'background-size', 'cover, auto');
  CheckLonghand('background', 'url(x.png) no-repeat center / cover, blue', 'background-color', 'blue');
  CheckLonghand('background', 'url(x.png) no-repeat center / cover, blue', 'background-position-x', 'center, 0%');
  CheckLonghand('background', 'red, blue', 'background-color', '');
  CheckLonghand('mask', 'url(i.svg) no-repeat center / 20px, linear-gradient(red, blue)', 'mask-size', '20px, auto');
  CheckLonghand('mask', 'url(i.svg) no-repeat center / 20px', 'mask-repeat', 'no-repeat');
  CheckLonghand('mask', 'url(i.svg) content-box luminance', 'mask-clip', 'content-box');
  CheckLonghand('mask', 'url(i.svg) content-box luminance', 'mask-mode', 'luminance');
  CheckLonghand('-webkit-mask', 'url(i.svg) no-repeat', 'mask-repeat', 'no-repeat');
  CheckLonghand('mask-position', 'right 4px top', 'mask-position-x', 'right 4px');
  CheckLonghand('-webkit-mask-size', 'contain', 'mask-size', 'contain');
  CheckLonghand('transition', 'opacity 1s ease-in .5s, transform 2s', 'transition-delay', '0.5s, 0s');
  CheckLonghand('transition', 'opacity 1s ease-in .5s, transform 2s', 'transition-property', 'opacity, transform');
  CheckLonghand('animation', 'spin 2s infinite linear', 'animation-iteration-count', 'infinite');
  CheckLonghand('animation', 'spin 2s infinite linear', 'animation-name', 'spin');
  CheckLonghand('list-style', 'none', 'list-style-type', 'none');
  CheckLonghand('list-style', 'none', 'list-style-image', 'none');
  CheckLonghand('list-style', 'square inside', 'list-style-position', 'inside');
  CheckLonghand('text-decoration', 'underline dotted red', 'text-decoration-style', 'dotted');
  CheckLonghand('grid-template', '"a a" 40px "b c" 1fr / 1fr 2fr', 'grid-template-rows', '40px 1fr');
  CheckLonghand('grid-template', '"a a" 40px "b c" 1fr / 1fr 2fr', 'grid-template-columns', '1fr 2fr');
  CheckLonghand('grid', 'auto-flow dense 40px / 1fr 1fr', 'grid-auto-flow', 'dense');
  CheckLonghand('grid', 'auto-flow dense 40px / 1fr 1fr', 'grid-auto-rows', '40px');
  CheckLonghand('margin-inline', '1px 2px', 'margin-inline-end', '2px');
  CheckLonghand('columns', '3 10em', 'column-width', '10em');
  CheckLonghand('outline', 'dashed', 'outline-color', 'auto');
  CheckLonghand('all', 'unset', 'color', 'unset');
  CheckLonghand('all', 'unset', 'direction', '');
end;

procedure CheckSheet(const Source, Expected: string);
var
  Sheet: TCssStyleSheet;
  Actual: string;
begin
  Sheet := ParseStyleSheet(Source, coAuthor);
  try
    Actual := Trim(Sheet.Serialize);
  finally
    Sheet.Free;
  end;
  Check(Actual = Expected, 'sheet: ' + Source);
  if Actual <> Expected then
    WriteLn('     got: ', Actual, #10'     expected: ', Expected);
end;

procedure TestSheets;
begin
  CheckSheet('a { color : red ; ; }', 'a { color: red; }');
  CheckSheet('a{}b{color:blue', 'a { }'#10'b { color: blue; }');
  CheckSheet('bad { color: ; width: 10px; foo: bar }', 'bad { width: 10px; }');
  CheckSheet('a { color: red !important; color: blue }', 'a { color: red !important; }');
  CheckSheet('a { color: red; color: blue }', 'a { color: blue; }');
  CheckSheet('a::before:hover, :is(p, ..bad) { }', 'a::before:hover, :is(p) { }');
  CheckSheet('::highlight(found), ::target-text, ::details-content, ::cue { }',
    '::highlight(found), ::target-text, ::details-content, ::cue { }');
  CheckSheet('::view-transition, ::view-transition-old(*), ::view-transition-group(hero) { }',
    '::view-transition, ::view-transition-old(*), ::view-transition-group(hero) { }');
  CheckSheet('::highlight(*) { }', '');
  CheckSheet('::-moz-placeholder, ::-webkit-input-placeholder, ::-moz-selection { }',
    '::placeholder, ::placeholder, ::selection { }');
  CheckSheet(':muted, :seeking, :buffering, :stalled, :volume-locked, :picture-in-picture { }',
    ':muted, :seeking, :buffering, :stalled, :volume-locked, :picture-in-picture { }');
  CheckSheet(':-moz-focusring, :-moz-full-screen, :-moz-ui-invalid { }',
    ':focus-visible, :fullscreen, :user-invalid { }');
  CheckSheet('::-moz-range-thumb { }', '::-moz-range-thumb { }');
  CheckSheet(':has(:has(p)) { }', '');
  CheckSheet('@keyframes x { entry 0% { opacity: 0 } exit 100%, to { opacity: 1 } }',
    '@keyframes x {'#10'  entry 0% { opacity: 0; }'#10'  exit 100%, 100% { opacity: 1; }'#10'}');
  CheckSheet('@keyframes x { entry { opacity: 0 } }', '@keyframes x {'#10'}');
  CheckSheet('@page wide { size: A4 landscape; margin: 1cm; @top-center { content: "x" } }',
    '@page wide { size: a4 landscape; margin: 1cm; }');
  CheckSheet('@page { size: 8.5in 11in }', '@page { size: 8.5in 11in; }');
  CheckSheet('@page { size: landscape a4 a5 }', '@page { }');
  CheckSheet('@property --bad { syntax: "<length>"; inherits: false; }', '');
  CheckSheet('@property --rel { syntax: "<length>"; inherits: false; initial-value: 2em }', '');
  CheckSheet('@property --wrong { syntax: "<length>"; inherits: false; initial-value: red }', '');
  CheckSheet('@property --any { syntax: "*"; inherits: false }', '@property --any { syntax: "*"; inherits: false; }');
  CheckSheet('@property --ok { syntax: "<length>"; inherits: false; initial-value: 2px }',
    '@property --ok { syntax: "<length>"; inherits: false; initial-value: 2px; }');
  CheckSheet(':has(:is(:has(p))) { }', ':has(:is()) { }');
  CheckSheet('a, b:foo { color: red } c { color: red }', 'c { color: red; }');
  CheckSheet('@import "a.css" layer(x) supports(display: grid) print; a { }',
    '@import url("a.css") layer(x) supports(display: grid) print;'#10'a { }');
  CheckSheet('a { } @import "late.css";', 'a { }');
  CheckSheet('@media screen and (min-width:600px),print{p{margin:0}}',
    '@media screen and (min-width: 600px), print {'#10'  p { margin: 0px; }'#10'}');
  CheckSheet('@media (400px <= width < 700px) { }', '@media (400px <= width < 700px) {'#10'}');
  CheckSheet('@media garbage!{ a { } }', '@media not all {'#10'  a { }'#10'}');
  CheckSheet('@supports (display: grid) and (not (display: foo)) { a { } }',
    '@supports (display: grid) and (not (display: foo)) {'#10'  a { }'#10'}');
  CheckSheet('@layer a, b.c; @layer { x { } }', '@layer a, b.c;'#10'@layer {'#10'  x { }'#10'}');
  CheckSheet('.card { padding: 4px; & .t { color: red } > p { margin: 0 } color: blue }',
    '.card { padding: 4px;'#10'  & .t { color: red; }'#10'  & > p { margin: 0px; }'#10 +
    '  color: blue;'#10'}');
  CheckSheet('a { b:hover { color: red } }', 'a {'#10'  & b:hover { color: red; }'#10'}');
  CheckSheet('@keyframes spin { from { opacity: 0 } 50% { opacity: .5 !important; color: red } to { opacity: 1 } }',
    '@keyframes spin {'#10'  0% { opacity: 0; }'#10'  50% { color: red; }'#10'  100% { opacity: 1; }'#10'}');
  CheckSheet('@font-face { font-family: "My Font"; src: url(a.woff2) format("woff2"), local(Arial) }',
    '@font-face { font-family: "My Font"; src: url("a.woff2") format("woff2"), local(Arial); }');
  CheckSheet('@namespace svg url(http://www.w3.org/2000/svg); svg|rect, *|*, |p { }',
    '@namespace svg url("http://www.w3.org/2000/svg");'#10'svg|rect, *|*, |p { }');
  CheckSheet('undeclared|rect { }', '');
  CheckSheet('@page :first { margin: 1in }', '@page :first { margin: 1in; }');
  CheckSheet('@property --x { syntax: "<length>"; inherits: false; initial-value: 0px }',
    '@property --x { syntax: "<length>"; inherits: false; initial-value: 0px; }');
  CheckSheet('@container card (min-width: 400px) { a { } }', '@container card (min-width: 400px) {'#10'  a { }'#10'}');
  CheckSheet('@scope (.card) to (.content) { img { color: red } }',
    '@scope (.card) to (.content) {'#10'  img { color: red; }'#10'}');
  CheckSheet('@scope { :scope > p { color: red } }', '@scope {'#10'  :scope > p { color: red; }'#10'}');
  CheckSheet('@starting-style { p { opacity: 0 } }', '@starting-style {'#10'  p { opacity: 0; }'#10'}');
  CheckSheet('@counter-style thumbs { system: cyclic; symbols: "a" B; suffix: " "; bogus: 1 }',
    '@counter-style thumbs { system: cyclic; suffix: " "; symbols: "a" B; }');
  CheckSheet('@counter-style decimal { system: cyclic }', '');
  CheckSheet('@font-palette-values --x { font-family: Bixa; base-palette: 1; }',
    '@font-palette-values --x { font-family: Bixa; base-palette: 1; }');
  CheckSheet('@font-feature-values Font One { @styleset { nice-style: 12; bad: x; } }',
    '@font-feature-values Font One { @styleset { nice-style: 12; } }');
  CheckSheet('a { --x: { a: b }; --y:; --z:  1px  2px }', 'a { --x: { a: b }; --y: ; --z: 1px 2px; }');
  CheckSheet('<!-- a { } -->', 'a { }');
  CheckSheet('a[href^="http" i]:nth-child(2n+1 of .x):not(.y) ~ b { }',
    'a[href^="http" i]:nth-child(2n+1 of .x):not(.y) ~ b { }');
  CheckSheet(':nth-child( -n + 3 ), :nth-last-of-type(odd), :nth-child(+5) { }',
    ':nth-child(-n+3), :nth-last-of-type(2n+1), :nth-child(5) { }');
  CheckSheet(':nth-child(2n + - 1) { }', '');
  CheckSheet(':has(> img, + p) :lang(en, "fr-CA") :dir(rtl) { }', ':has(> img, + p) :lang(en, fr-CA) :dir(rtl) { }');
end;

function Repeated(const Piece: string; Count: Integer): string;
var
  Builder: TStringBuilder;
  Index: Integer;
begin
  Builder := TStringBuilder.Create;
  try
    for Index := 1 to Count do
      Builder.Append(Piece);
    Result := Builder.ToString;
  finally
    Builder.Free;
  end;
end;

{ The sheet parses (whatever it keeps) without running out of stack. }
procedure CheckDeepSheet(const What, Source: string);
var
  Sheet: TCssStyleSheet;
begin
  Sheet := ParseStyleSheet(Source, coAuthor);
  Check(Sheet <> nil, 'hostile nesting: ' + What + ' parses');
  Sheet.Free;
end;

procedure CheckDeepDeclarations(const What, Source: string);
var
  Block: TCssDeclarationBlock;
begin
  Block := ParseStyleAttribute(Source);
  Check(Block <> nil, 'hostile nesting: ' + What + ' parses');
  Block.Free;
end;

{ Nesting far deeper than any real sheet (a hostile page's) is dropped
  past CssNestingLimit instead of exhausting the stack; real depths
  still parse. }
procedure TestHostileNesting;
const
  Deep = 100000;
  Shallow = 12;
var
  Queries: TCssMediaQueryList;
  Sheet: TCssStyleSheet;
begin
  CheckDeepSheet('style rules in style rules', Repeated('a { ', Deep) + Repeated('}', Deep));
  CheckDeepSheet('@media in @media', Repeated('@media screen { ', Deep) + Repeated('}', Deep));
  CheckDeepSheet('@layer in @layer', Repeated('@layer x { ', Deep) + Repeated('}', Deep));
  CheckDeepSheet('& rules in & rules', 'a { ' + Repeated('& b { ', Deep) + Repeated('}', Deep) + ' }');
  CheckDeepSheet(':is() in :is()', Repeated(':is(', Deep) + 'a' + Repeated(')', Deep) + ' { color: red }');
  CheckDeepSheet(':not() in :not()', Repeated(':not(', Deep) + 'a' + Repeated(')', Deep) + ' { color: red }');
  CheckDeepSheet('@supports parentheses', '@supports ' + Repeated('(', Deep) + 'display: grid' + Repeated(')', Deep) +
    ' { a { color: red } }');
  CheckDeepSheet('@supports not', '@supports ' + Repeated('not (', Deep) + 'display: grid' + Repeated(')', Deep) +
    ' { a { } }');
  CheckDeepSheet('@media parentheses', '@media ' + Repeated('(', Deep) + 'width > 1px' + Repeated(')', Deep) +
    ' { a { } }');
  CheckDeepSheet('@container parentheses', '@container ' + Repeated('(', Deep) + 'width > 1px' + Repeated(')', Deep) +
    ' { a { } }');
  CheckDeepDeclarations('calc() in calc()', 'width: ' + Repeated('calc(', Deep) + '1px' + Repeated(')', Deep));
  CheckDeepDeclarations('parentheses in calc()', 'width: calc(' + Repeated('(', Deep) + '1px' + Repeated(')', Deep) +
    ')');
  Sheet := ParseStyleSheet(Repeated('a { ', Shallow) + 'color: red' + Repeated(' }', Shallow), coAuthor);
  Check(Pos('& a { color: red; }', Sheet.Serialize) > 0, 'hostile nesting: a real depth of style rules holds');
  Sheet.Free;
  CheckSheet(':is(' + Repeated(':is(', Shallow) + 'a' + Repeated(')', Shallow) + ') { }',
    ':is(' + Repeated(':is(', Shallow) + 'a' + Repeated(')', Shallow) + ') { }');
  CheckValue('width', Repeated('calc(', Shallow) + '1px + 2px' + Repeated(')', Shallow), 'calc(3px)');
  CheckValue('width', Repeated('calc(', 2 * CssNestingLimit) + '1px' + Repeated(')', 2 * CssNestingLimit), '(invalid)');
  Check(SupportsConditionText(Repeated('(', Shallow) + 'display: grid' + Repeated(')', Shallow)),
    'hostile nesting: a real depth of @supports parentheses holds');
  { A third "and" part that fails after the first two were joined. }
  Queries := ParseMediaQueryText('(min-width: 1px) and (min-height: 1px) and foo');
  Check((Queries <> nil) and (Queries.Serialize = 'not all'), 'media: a failing third "and" part leaves the query ' +
    'not all (' + Queries.Serialize + ')');
  Queries.Free;
end;

procedure RunSyntaxTests;
begin
  TestTokenizer;
  TestValues;
  TestShorthands;
  TestSheets;
  TestHostileNesting;
end;

end.
