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
  The engine's own additions to the HTML user agent style sheet: the
  looks of form controls (which the HTML Standard leaves to the user
  agent), the center element, and the like. A user agent origin sheet,
  after libcss's.
}
unit Web.Style.UserAgent;

{$mode objfpc}
{$H+}

interface

uses
  Css.Stylesheets;

{ The sheet (made once, shared, never freed by callers). }
function EngineUserAgentSheet: TCssStyleSheet;

implementation

uses
  Css.Parser;

const
  EngineUserAgentCss: PChar =
    '@namespace "http://www.w3.org/1999/xhtml";'#10 +
    'center { display: block; text-align: -webkit-center; }'#10 +
    'input, select, textarea, button { font: 13.333px sans-serif; color: FieldText; }'#10 +
    'input, textarea { background-color: Field; border: 2px inset ButtonBorder; padding: 1px 2px; }'#10 +
    'input:is([type=submit i], [type=reset i], [type=button i]), button {'#10 +
    '  background-color: ButtonFace; color: ButtonText; border: 2px outset ButtonBorder; padding: 1px 4px; }'#10 +
    'input:is([type=checkbox i], [type=radio i]) { margin: 3px 3px 3px 4px; padding: 0; border: none;'#10 +
    '  background-color: transparent; }'#10 +
    'input[type=radio i] { margin: 3px 3px 0 5px; }'#10 +
    'input[type=range i] { margin: 2px; padding: 0; border: none; background-color: transparent; }'#10 +
    'input[type=color i] { box-sizing: border-box; width: 64px; height: 32px; padding: 4px;'#10 +
    '  background-color: ButtonFace; border: 2px outset ButtonBorder; }'#10 +
    'select { background-color: ButtonFace; border: 2px solid ButtonBorder; padding: 1px 4px; }'#10 +
    { A file input is its button and a label (Firefox's metrics). }
    'input[type=file i] { padding: 0; border: none; background-color: transparent; color: inherit;'#10 +
    '  white-space: nowrap; overflow: clip; }'#10 +
    'input[type=file i]::file-selector-button { display: inline-block; margin-inline-end: 5px; font: 1em sans-serif;'#10 +
    '  background-color: ButtonFace; color: ButtonText; border: 2px outset ButtonBorder; padding: 1px 4px; }'#10 +
    'textarea { overflow: auto; font: medium monospace; padding: 2px; }'#10 +
    'option, optgroup { display: none; }'#10 +
    { List boxes (Firefox's metrics): the options are rows. }
    'select:is([multiple], [size]):not([size="0"], [size="1"]) { padding: 1px 0; background-color: Field;'#10 +
    '  overflow-y: auto; white-space: nowrap; }'#10 +
    'select:is([multiple], [size]):not([size="0"], [size="1"]) :is(option, optgroup) { display: block; }'#10 +
    'select:is([multiple], [size]):not([size="0"], [size="1"]) option { padding: 2px 4px; }'#10 +
    'select:is([multiple], [size]):not([size="0"], [size="1"]) optgroup { font-weight: bold; }'#10 +
    'select:is([multiple], [size]):not([size="0"], [size="1"]) optgroup::before { content: attr(label);'#10 +
    '  display: block; padding: 2px 4px; }'#10 +
    'select:is([multiple], [size]):not([size="0"], [size="1"]) optgroup > option { font-weight: normal;'#10 +
    '  padding-inline-start: 20px; }'#10 +
    'select:is([multiple], [size]):not([size="0"], [size="1"]) option:checked { background-color: SelectedItem;'#10 +
    '  color: SelectedItemText; }'#10 +
    'fieldset { min-inline-size: auto; }'#10 +
    'summary { cursor: default; }'#10 +
    'img { overflow: clip; }'#10 +
    { The Fullscreen API's rendering: the element fills the viewport,
      above everything (the top layer, by z-index). }
    ':not(:root):fullscreen { position: fixed !important; inset: 0 !important; margin: 0 !important;'#10 +
    '  box-sizing: border-box !important; min-width: 0 !important; max-width: none !important;'#10 +
    '  min-height: 0 !important; max-height: none !important; width: 100% !important; height: 100% !important;'#10 +
    '  transform: none !important; z-index: 2147483647 !important; object-fit: contain; }'#10 +
    'iframe:fullscreen { border: none !important; padding: 0 !important; }'#10 +
    'img:fullscreen, video:fullscreen, canvas:fullscreen { background-color: black; }'#10;

var
  Sheet: TCssStyleSheet = nil;

function EngineUserAgentSheet: TCssStyleSheet;
begin
  if Sheet = nil then
    Sheet := ParseStyleSheet(EngineUserAgentCss, coUserAgent);
  Result := Sheet;
end;

finalization
  Sheet.Free;
end.
