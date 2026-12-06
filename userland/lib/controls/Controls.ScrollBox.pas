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
  Scroll boxes: a flat panel whose children scroll up and down when
  they need more height than it has (TPanel with AutoScroll, without
  HorizontalScrolling).

  The children are laid out as wide as the box (less its vertical bar,
  when it shows) and at least as tall as it: anchored to both sides
  they stretch to the width, anchored to the top and the bottom (or
  docked to the client area) they fill the height there is, and once
  the box is smaller than they need (their Bounds, or a docked child's
  height) the vertical bar appears. The wheel over the box, its bar,
  Page Up, Page Down, the up and down arrows, Ctrl+Home and Ctrl+End
  (keys the focused control leaves alone) scroll it, and a control in
  it that gets the focus from the keyboard (by Tab, say) is scrolled
  into view.

  A page made for one size goes in docked to the client area, with its
  design size (TControl.SetDesignSize) and its Bounds that size, so its
  anchored children keep their distances as they were made.
}
unit Controls.ScrollBox;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Base,
  Controls.Panels;

type
  TScrollBox = class(TPanel)
  public
    constructor Create(AParent: TControl); override;
  end;

implementation

constructor TScrollBox.Create(AParent: TControl);
begin
  inherited Create(AParent);
  AutoScroll := True;
  HorizontalScrolling := False;
end;

end.
