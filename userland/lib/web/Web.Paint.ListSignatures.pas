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
  What changed on the screen between two display lists: after a layout
  only what looks different is painted again, as Gecko invalidates by
  comparing the display items of one paint with the next.

  A list's signature is worked out when the list is built (while its
  boxes, texts and images are alive): one unit per item, with a hash of
  everything drawing reads from it (kind, bounds, colour, radii, border
  sides, the text itself, the image and its tile, a gradient's
  serialization, shadow, transform, filter) and the rectangle its ink
  covers. A group that draws at an origin of its own - fixed, sticky,
  transformed, filtered or masked - is one unit for all it holds, its
  rectangle what the group shows. Hit areas draw nothing and are left
  out; a control and a control's text are drawn from state the hash does
  not see, so they never match.

  Comparing the signature of the list the screen shows with that of the
  new list pairs units in order by their key (what an item draws and the
  node it is for, not where: a unit pairs with one of the same key later
  than the last pair), as Gecko pairs the display items of a frame from
  one paint to the next. A pair that draws the same is left alone; one
  that moved or changed damages where it was and where it is (a plain
  rectangle of one colour only the area between: the page's background
  growing with the page repaints nothing in view). What is left without
  a pair on either side is damaged. Where no damage reaches, the same
  items are drawn in the same order: the pixels are the same.
}
unit Web.Paint.ListSignatures;

{$mode objfpc}
{$H+}

interface

uses
  Web.Paint.DisplayList, Web.Layout.Damage;

type
  { Where a unit's rectangle is: in the document, in the viewport (a
    fixed group), at a sticky group's offset of the moment, or nowhere
    known (the whole viewport may change). }
  TSignatureAnchor = (saDocument, saViewport, saSticky, saUnknown);

  TSignatureUnit = record
    { Everything drawing reads; Key: the same without where it is (and
      with the node it is for), which pairs the unit with its
      counterpart in the other list. }
    Hash: QWord;
    Key: QWord;
    { A rectangle of one colour without corners (or a clip without
      corners): moved or resized, only the area it newly covers or
      uncovers looks different. }
    Plain: Boolean;
    { A border: it draws only within Ring of its rectangle's edges (its
      corners' curves included); 0 for anything else. }
    Ring: Single;
    Left, Top, Right, Bottom: Single;
    Anchor: TSignatureAnchor;
    { saSticky: its entry in Stickies. }
    Sticky: Integer;
  end;

  TStickyAnchor = record
    Run: TStickyRun;
    X, Y, Width, Height: Single;
  end;

  TListSignature = record
    Units: array of TSignatureUnit;
    Count: Integer;
    Stickies: array of TStickyAnchor;
    { False for no list (nothing to compare with). }
    Known: Boolean;
  end;

{ The signature of List as it is now. }
function SignDisplayList(List: TDisplayList): TListSignature;
{ The rectangles (document CSS px, with the viewport scrolled to
  ScrollX, ScrollY) where a list signed Old and one signed New may
  draw differently. False when that cannot be told: everything. }
function SignatureDamage(constref Old, New: TListSignature; ScrollX, ScrollY, ViewportWidth,
  ViewportHeight: Single; out Rectangles: TDamageRectangleArray): Boolean;

implementation

uses
  Math, Image.Model, Web.Layout.Boxes, Css.Values, Web.Paint.Filters, Web.Paint.GroupExtents, Web.Paint.Sticky;

const
  HashSeed = QWord($CBF29CE484222325);
  { A match further on than this must be followed by the next few units
    matching too (else a common item far away would skip, and damage,
    everything between). }
  NearMatch = 32;
  ConfirmUnits = 3;
  { Damage rectangles beyond this many are joined into one. }
  MaximumRectangles = 64;

var
  { Units that must never match get a hash of their own. }
  UniqueCounter: QWord = 0;

{$push}{$Q-} { FNV multiplies modulo 2^64 }
procedure Mix(var Hash: QWord; Value: QWord); inline;
begin
  Hash := (Hash xor Value) * QWord($100000001B3);
  Hash := Hash xor (Hash shr 29);
end;
{$pop}

procedure MixSingle(var Hash: QWord; Value: Single); inline;
var
  Bits: LongWord;
begin
  Move(Value, Bits, SizeOf(Bits));
  Mix(Hash, Bits);
end;

procedure MixBytes(var Hash: QWord; const Data; Size: SizeInt);
var
  Bytes: PByte;
  Index: SizeInt;
  Word8: QWord;
begin
  Bytes := @Data;
  Index := 0;
  while Index + 8 <= Size do
  begin
    Move(Bytes[Index], Word8, 8);
    Mix(Hash, Word8);
    Inc(Index, 8);
  end;
  while Index < Size do
  begin
    Mix(Hash, Bytes[Index]);
    Inc(Index);
  end;
  Mix(Hash, QWord(Size));
end;

procedure MixText(var Hash: QWord; const Text: string; Start, Count: Integer);
begin
  if (Start < 1) or (Count <= 0) or (Start > Length(Text)) then
  begin
    Mix(Hash, 0);
    Exit;
  end;
  if Start + Count - 1 > Length(Text) then
    Count := Length(Text) - Start + 1;
  MixBytes(Hash, Text[Start], Count);
end;

procedure MixRadii(var Hash: QWord; List: TDisplayList; RadiiIndex: Integer);
begin
  if (RadiiIndex >= 0) and (RadiiIndex < List.RadiusCount) then
    MixBytes(Hash, List.Radii[RadiiIndex], SizeOf(List.Radii[RadiiIndex]))
  else
    Mix(Hash, $FFFF);
end;

{ Everything drawing reads from the item. }
function ItemHash(List: TDisplayList; const Item: TDisplayItem): QWord;
var
  Border: TBorderSides;
  Shadow: TShadowRun;
  Run: ^TTextRun;
  Image: ^TImageRun;
  Gradient: ^TGradientRun;
  Index: Integer;
  FontSize: Double;
begin
  Result := HashSeed;
  Mix(Result, Ord(Item.Kind));
  MixSingle(Result, Item.X);
  MixSingle(Result, Item.Y);
  MixSingle(Result, Item.Width);
  MixSingle(Result, Item.Height);
  Mix(Result, Item.Color);
  MixSingle(Result, Item.Value);
  case Item.Kind of
    diRectangle, diPushClip: MixRadii(Result, List, Item.Index);
    diBorder:
      begin
        { The sides field by field (not padding, nor where in the list
          their corners are). }
        Border := List.Borders[Item.Index];
        for Index := 0 to 3 do
        begin
          MixSingle(Result, Border.Widths[Index]);
          Mix(Result, Border.Colors[Index]);
          Mix(Result, Ord(Border.Styles[Index]));
        end;
        MixRadii(Result, List, Border.Radii);
      end;
    diText:
      begin
        Run := @List.Texts[Item.Index];
        Mix(Result, QWord(PtrUInt(Run^.Font)));
        if Run^.Font <> nil then
        begin
          FontSize := Run^.Font.Size;
          MixBytes(Result, FontSize, SizeOf(FontSize));
        end;
        if Run^.Literal >= 0 then
          MixText(Result, List.Strings[Run^.Literal], 1, Length(List.Strings[Run^.Literal]))
        else if Run^.Box <> nil then
          MixText(Result, Run^.Box.Text, Run^.TextStart, Run^.TextLength);
        MixSingle(Result, Run^.Baseline);
        MixSingle(Result, Run^.SpaceExtra);
        MixSingle(Result, Run^.LetterExtra);
      end;
    diImage:
      begin
        Image := @List.Images[Item.Index];
        Mix(Result, QWord(PtrUInt(Image^.Image)));
        if Image^.Image <> nil then
        begin
          Mix(Result, QWord(Image^.Image.Width));
          Mix(Result, QWord(Image^.Image.Height));
          { New pixels in the same image (a canvas). }
          Mix(Result, QWord(Image^.Image.PixelGeneration));
        end;
        MixSingle(Result, Image^.TileX);
        MixSingle(Result, Image^.TileY);
        MixSingle(Result, Image^.TileWidth);
        MixSingle(Result, Image^.TileHeight);
        Mix(Result, Ord(Image^.RepeatX) or (Ord(Image^.RepeatY) shl 1) or (Ord(Image^.Pixelated) shl 2));
      end;
    diGradient:
      begin
        Gradient := @List.Gradients[Item.Index];
        MixText(Result, SerializeValueOrEmpty(Gradient^.Gradient), 1, MaxInt);
        Mix(Result, Gradient^.CurrentColor);
        MixSingle(Result, Gradient^.BoxX);
        MixSingle(Result, Gradient^.BoxY);
        MixSingle(Result, Gradient^.BoxWidth);
        MixSingle(Result, Gradient^.BoxHeight);
      end;
    diShadow:
      begin
        Shadow := List.Shadows[Item.Index];
        MixSingle(Result, Shadow.OffsetX);
        MixSingle(Result, Shadow.OffsetY);
        MixSingle(Result, Shadow.Blur);
        MixSingle(Result, Shadow.Spread);
        Mix(Result, Ord(Shadow.Inset));
        MixSingle(Result, Shadow.BoxX);
        MixSingle(Result, Shadow.BoxY);
        MixSingle(Result, Shadow.BoxWidth);
        MixSingle(Result, Shadow.BoxHeight);
        MixRadii(Result, List, Shadow.Radii);
      end;
    diControl, diControlText:
      begin
        Inc(UniqueCounter);
        Mix(Result, UniqueCounter);
      end;
    diFrame: Mix(Result, QWord(PtrUInt(List.Frames[Item.Index])));
    diPushSticky:
      with List.Stickies[Item.Index] do
      begin
        MixSingle(Result, LimitLeft);
        MixSingle(Result, LimitTop);
        MixSingle(Result, LimitRight);
        MixSingle(Result, LimitBottom);
        MixSingle(Result, InsetLeft);
        MixSingle(Result, InsetTop);
        MixSingle(Result, InsetRight);
        MixSingle(Result, InsetBottom);
        Mix(Result, Ord(HasLeft) or (Ord(HasTop) shl 1) or (Ord(HasRight) shl 2) or (Ord(HasBottom) shl 3));
      end;
    diPushTransform: MixBytes(Result, List.Transforms[Item.Index], SizeOf(List.Transforms[Item.Index]));
    diPushFilter, diBackdropFilter:
      for Index := 0 to High(List.Filters[Item.Index]) do
      begin
        Mix(Result, Ord(List.Filters[Item.Index][Index].Kind));
        MixSingle(Result, List.Filters[Item.Index][Index].Amount);
        MixSingle(Result, List.Filters[Item.Index][Index].OffsetX);
        MixSingle(Result, List.Filters[Item.Index][Index].OffsetY);
        Mix(Result, List.Filters[Item.Index][Index].Color);
      end;
    diPushMask, diPushMaskLayer: Mix(Result, QWord(Item.Index));
  end;
end;

{ What the item draws, not where, and the node it is for. }
function ItemKey(List: TDisplayList; const Item: TDisplayItem): QWord;
var
  Run: ^TTextRun;
  Shadow: ^TShadowRun;
  FontSize: Double;
begin
  Result := HashSeed;
  Mix(Result, Ord(Item.Kind));
  { The node the box is for: boxes are built again when style changes,
    the node stays. }
  if (Item.Box <> nil) and (Item.Box.Node <> nil) then
    Mix(Result, QWord(PtrUInt(Item.Box.Node)))
  else
    Mix(Result, QWord(PtrUInt(Item.Box)));
  Mix(Result, Item.Color);
  case Item.Kind of
    diRectangle, diPushClip: MixRadii(Result, List, Item.Index);
    diBorder: Mix(Result, List.Borders[Item.Index].Colors[0]);
    diText:
      begin
        Run := @List.Texts[Item.Index];
        Mix(Result, QWord(PtrUInt(Run^.Font)));
        if Run^.Font <> nil then
        begin
          FontSize := Run^.Font.Size;
          MixBytes(Result, FontSize, SizeOf(FontSize));
        end;
        if Run^.Literal >= 0 then
          MixText(Result, List.Strings[Run^.Literal], 1, Length(List.Strings[Run^.Literal]))
        else if Run^.Box <> nil then
          MixText(Result, Run^.Box.Text, Run^.TextStart, Run^.TextLength);
      end;
    diImage: Mix(Result, QWord(PtrUInt(List.Images[Item.Index].Image)));
    diShadow:
      begin
        Shadow := @List.Shadows[Item.Index];
        MixSingle(Result, Shadow^.Blur);
        MixSingle(Result, Shadow^.Spread);
        Mix(Result, Ord(Shadow^.Inset));
      end;
    diControl, diControlText, diFrame, diPushSticky, diPushTransform, diPushFilter, diPushMask,
      diPushMaskLayer: Result := ItemHash(List, Item);
  end;
end;

function IsPush(Kind: TDisplayItemKind): Boolean;
begin
  Result := Kind in [diPushClip, diPushOpacity, diPushFixed, diPushSticky, diPushMask, diPushMaskLayer,
    diPushFilter, diPushTransform];
end;

function IsPop(Kind: TDisplayItemKind): Boolean;
begin
  Result := Kind in [diPopClip, diPopOpacity, diPopFixed, diPopSticky, diPopMask, diPopMaskLayer, diPopFilter,
    diPopTransform];
end;

{ Groups drawn at an origin of their own or spreading what they hold:
  one unit each. }
function IsOwnOrigin(Kind: TDisplayItemKind): Boolean;
begin
  Result := Kind in [diPushFixed, diPushSticky, diPushMask, diPushFilter, diPushTransform];
end;

{ How far in from its edges a border draws. }
function BorderRing(List: TDisplayList; const Item: TDisplayItem): Single;
var
  Sides: ^TBorderSides;
  Side: Integer;
begin
  Sides := @List.Borders[Item.Index];
  Result := 0;
  for Side := 0 to 3 do
    Result := Max(Result, Sides^.Widths[Side]);
  if (Sides^.Radii >= 0) and (Sides^.Radii < List.RadiusCount) then
    for Side := 0 to 3 do
      Result := Max(Result, Sides^.Widths[Side] + Max(List.Radii[Sides^.Radii][Side].X,
        List.Radii[Sides^.Radii][Side].Y));
  { Antialiased edges reach a pixel further. }
  Result := Result + 1;
end;

procedure AddUnit(var Signature: TListSignature; Hash, Key: QWord; Plain: Boolean; const Extent: TGroupExtent;
  Anchor: TSignatureAnchor; Sticky: Integer; Ring: Single = 0);
var
  Entry: ^TSignatureUnit;
begin
  if Signature.Count >= Length(Signature.Units) then
    SetLength(Signature.Units, Signature.Count * 2 + 256);
  Entry := @Signature.Units[Signature.Count];
  Entry^.Hash := Hash;
  Entry^.Key := Key;
  Entry^.Plain := Plain;
  Entry^.Ring := Ring;
  Entry^.Anchor := Anchor;
  Entry^.Sticky := Sticky;
  if not Extent.Bounded then
    Entry^.Anchor := saUnknown;
  if Extent.Bounded and (Extent.Left < Extent.Right) and (Extent.Top < Extent.Bottom) then
  begin
    Entry^.Left := Extent.Left;
    Entry^.Top := Extent.Top;
    Entry^.Right := Extent.Right;
    Entry^.Bottom := Extent.Bottom;
  end
  else
  begin
    Entry^.Left := 0;
    Entry^.Top := 0;
    Entry^.Right := 0;
    Entry^.Bottom := 0;
  end;
  Inc(Signature.Count);
end;

{ The unit of a group drawn at its own origin, from Push to its pop:
  one hash for all it holds. Index ends at the pop. }
procedure AddGroupUnit(var Signature: TListSignature; List: TDisplayList; Push: Integer; out Index: Integer);
var
  Hash: QWord;
  Pop, Inner: Integer;
  Item: PDisplayItem;
  Extent: TGroupExtent;
  Anchor: TSignatureAnchor;
  Sticky: Integer;
  Nested: Boolean;
begin
  Item := @List.Items[Push];
  Pop := List.GroupExtents[Push].PopIndex;
  if Pop < 0 then
    Pop := List.Count - 1;
  Hash := HashSeed;
  Nested := False;
  for Inner := Push to Pop do
    if List.Items[Inner].Kind <> diHitArea then
    begin
      Mix(Hash, ItemHash(List, List.Items[Inner]));
      if (Inner > Push) and (List.Items[Inner].Kind in [diPushFixed, diPushSticky]) then
        Nested := True;
    end;
  Sticky := -1;
  case Item^.Kind of
    diPushFixed:
      begin
        Extent := List.GroupExtents[Push];
        Anchor := saViewport;
      end;
    diPushSticky:
      begin
        Extent := List.GroupExtents[Push];
        Anchor := saSticky;
        Sticky := Length(Signature.Stickies);
        SetLength(Signature.Stickies, Sticky + 1);
        Signature.Stickies[Sticky].Run := List.Stickies[Item^.Index];
        Signature.Stickies[Sticky].X := Item^.X;
        Signature.Stickies[Sticky].Y := Item^.Y;
        Signature.Stickies[Sticky].Width := Item^.Width;
        Signature.Stickies[Sticky].Height := Item^.Height;
      end;
  else
    begin
      { A transform, filter or mask shows its content where the group
        around it does. }
      Extent := GroupContribution(List, Item^, List.GroupExtents[Push]);
      if Item^.Kind = diPushMask then
        Extent := List.GroupExtents[Push];
      Anchor := saDocument;
    end;
  end;
  { A fixed or sticky group inside another moves within it. }
  if Nested then
    Anchor := saUnknown;
  AddUnit(Signature, Hash, Hash, False, Extent, Anchor, Sticky);
  Index := Pop;
end;

function SignDisplayList(List: TDisplayList): TListSignature;
var
  Hash: QWord;
  Index: Integer;
  Item: PDisplayItem;
  Extent: TGroupExtent;
begin
  Result := Default(TListSignature);
  Result.Known := True;
  EnsureGroupExtents(List);
  { The canvas colour fills everything the list does not cover. }
  Extent.Left := -1.0e9;
  Extent.Top := -1.0e9;
  Extent.Right := 1.0e9;
  Extent.Bottom := 1.0e9;
  Extent.Bounded := True;
  Extent.PopIndex := -1;
  Hash := 0;
  Mix(Hash, List.CanvasColor);
  AddUnit(Result, Hash, 1, False, Extent, saDocument, -1);
  Index := 0;
  while Index < List.Count do
  begin
    Item := @List.Items[Index];
    if Item^.Kind = diHitArea then
    begin
      Inc(Index);
      Continue;
    end;
    if IsOwnOrigin(Item^.Kind) then
      AddGroupUnit(Result, List, Index, Index)
    else if IsPush(Item^.Kind) then
    begin
      { A clip changes what shows of its content within its rectangle
        (nothing, if it holds nothing); an opacity group what its
        content covers. }
      if Item^.Kind = diPushClip then
        Extent := GroupContribution(List, Item^, List.GroupExtents[Index])
      else
        Extent := List.GroupExtents[Index];
      AddUnit(Result, ItemHash(List, Item^), ItemKey(List, Item^), (Item^.Kind = diPushClip) and
        (Item^.Index < 0), Extent, saDocument, -1);
    end
    else if IsPop(Item^.Kind) or (Item^.Kind = diMaskContent) then
    begin
      Extent.Left := 0;
      Extent.Top := 0;
      Extent.Right := 0;
      Extent.Bottom := 0;
      Extent.Bounded := True;
      AddUnit(Result, ItemHash(List, Item^), ItemHash(List, Item^), False, Extent, saDocument, -1);
    end
    else if Item^.Kind = diBorder then
    begin
      { The ring measured from the ink's edges, past the item's. }
      Extent := ItemInkExtent(List, Item^);
      AddUnit(Result, ItemHash(List, Item^), ItemKey(List, Item^), False, Extent, saDocument, -1,
        BorderRing(List, Item^) + 2 * Max(0, Max(Item^.X - Extent.Left, Item^.Y - Extent.Top)));
    end
    else
      AddUnit(Result, ItemHash(List, Item^), ItemKey(List, Item^), (Item^.Kind = diRectangle) and (Item^.Index < 0),
        ItemInkExtent(List, Item^), saDocument, -1);
    Inc(Index);
  end;
end;

type
  { Old units by hash, each chain in the order of the list, read from a
    cursor that only moves on (the matches only move on). }
  THashChains = record
    Slots: array of Integer;
    Mask: Integer;
    Next: array of Integer;
  end;

procedure BuildChains(constref Old: TListSignature; out Chains: THashChains);
var
  Size, Index, Slot: Integer;
  Tail: array of Integer;
begin
  Size := 16;
  while Size < Old.Count * 2 do
    Size := Size * 2;
  Chains.Mask := Size - 1;
  SetLength(Chains.Slots, Size);
  FillChar(Chains.Slots[0], Size * SizeOf(Integer), $FF);
  Tail := nil;
  SetLength(Tail, Size);
  SetLength(Chains.Next, Max(1, Old.Count));
  for Index := 0 to Old.Count - 1 do
  begin
    Chains.Next[Index] := -1;
    { Slots keep the chain's first unit of one hash; linear probing
      past slots of other hashes. }
    Slot := Integer(Old.Units[Index].Key and QWord(Chains.Mask));
    while (Chains.Slots[Slot] >= 0) and (Old.Units[Chains.Slots[Slot]].Key <> Old.Units[Index].Key) do
      Slot := (Slot + 1) and Chains.Mask;
    if Chains.Slots[Slot] < 0 then
      Chains.Slots[Slot] := Index
    else
      Chains.Next[Tail[Slot]] := Index;
    Tail[Slot] := Index;
  end;
end;

{ The first old unit at or after From with Hash (-1: none); the chain's
  slot moves past units before From for good. }
function NextOldUnit(var Chains: THashChains; constref Old: TListSignature; Key: QWord; From: Integer): Integer;
var
  Slot: Integer;
begin
  Slot := Integer(Key and QWord(Chains.Mask));
  while (Chains.Slots[Slot] >= 0) and (Old.Units[Chains.Slots[Slot]].Key <> Key) do
    Slot := (Slot + 1) and Chains.Mask;
  Result := Chains.Slots[Slot];
  while (Result >= 0) and (Result < From) do
    Result := Chains.Next[Result];
  { The units before From never match again. }
  if Chains.Slots[Slot] >= 0 then
  begin
    if Result >= 0 then
      Chains.Slots[Slot] := Result
    else
      { The chain is used up: its slot stays (so probing goes past it)
        and points at its last unit. }
      while Chains.Next[Chains.Slots[Slot]] >= 0 do
        Chains.Slots[Slot] := Chains.Next[Chains.Slots[Slot]];
  end;
end;

type
  TDamageCollector = record
    Rectangles: TDamageRectangleArray;
    Count: Integer;
    Unknown: Boolean;
    ScrollX, ScrollY, ViewportWidth, ViewportHeight: Single;
  end;

procedure CollectRectangle(var Collector: TDamageCollector; Left, Top, Right, Bottom: Single); forward;

{ An unpaired unit: where it draws. }
procedure CollectUnit(var Collector: TDamageCollector; constref Signature: TListSignature; Index: Integer);
var
  Entry: ^TSignatureUnit;
  Rectangle: TDamageRectangle;
  OffsetX, OffsetY: Single;
  Sticky: ^TStickyAnchor;
begin
  Entry := @Signature.Units[Index];
  if Entry^.Anchor = saUnknown then
  begin
    Collector.Unknown := True;
    Exit;
  end;
  if (Entry^.Left >= Entry^.Right) or (Entry^.Top >= Entry^.Bottom) then
    Exit;
  Rectangle.Left := Entry^.Left;
  Rectangle.Top := Entry^.Top;
  Rectangle.Right := Entry^.Right;
  Rectangle.Bottom := Entry^.Bottom;
  case Entry^.Anchor of
    saViewport:
      begin
        OffsetX := Collector.ScrollX;
        OffsetY := Collector.ScrollY;
      end;
    saSticky:
      begin
        Sticky := @Signature.Stickies[Entry^.Sticky];
        StickyOffset(Sticky^.Run, Sticky^.X, Sticky^.Y, Sticky^.Width, Sticky^.Height, Collector.ScrollX,
          Collector.ScrollY, Collector.ViewportWidth, Collector.ViewportHeight, OffsetX, OffsetY);
      end;
  else
    begin
      OffsetX := 0;
      OffsetY := 0;
    end;
  end;
  CollectRectangle(Collector, Rectangle.Left + OffsetX, Rectangle.Top + OffsetY, Rectangle.Right + OffsetX,
    Rectangle.Bottom + OffsetY);
end;

{ A rectangle in document CSS px, if it is in sight. }
procedure CollectRectangle(var Collector: TDamageCollector; Left, Top, Right, Bottom: Single);
var
  Rectangle: TDamageRectangle;
  Joined: Integer;
begin
  if (Left >= Right) or (Top >= Bottom) then
    Exit;
  Rectangle.Left := Left;
  Rectangle.Top := Top;
  Rectangle.Right := Right;
  Rectangle.Bottom := Bottom;
  { Out of sight: nothing to paint. }
  if (Rectangle.Right <= Collector.ScrollX) or (Rectangle.Left >= Collector.ScrollX + Collector.ViewportWidth) or
     (Rectangle.Bottom <= Collector.ScrollY) or (Rectangle.Top >= Collector.ScrollY + Collector.ViewportHeight) then
    Exit;
  if Collector.Count >= MaximumRectangles then
  begin
    for Joined := 1 to Collector.Count - 1 do
      Collector.Rectangles[0] := UniteDamage(Collector.Rectangles[0], Collector.Rectangles[Joined]);
    Collector.Count := 1;
  end;
  if Collector.Count >= Length(Collector.Rectangles) then
    SetLength(Collector.Rectangles, MaximumRectangles + 1);
  Collector.Rectangles[Collector.Count] := Rectangle;
  Inc(Collector.Count);
end;

{ The four strips along a border's edges, as wide as it draws. }
procedure CollectRing(var Collector: TDamageCollector; const Entry: TSignatureUnit);
var
  Width: Single;
begin
  Width := Min(Entry.Ring, Min(Entry.Right - Entry.Left, Entry.Bottom - Entry.Top));
  CollectRectangle(Collector, Entry.Left, Entry.Top, Entry.Right, Entry.Top + Width);
  CollectRectangle(Collector, Entry.Left, Entry.Bottom - Width, Entry.Right, Entry.Bottom);
  CollectRectangle(Collector, Entry.Left, Entry.Top + Width, Entry.Left + Width, Entry.Bottom - Width);
  CollectRectangle(Collector, Entry.Right - Width, Entry.Top + Width, Entry.Right, Entry.Bottom - Width);
end;

{ A pair that moved or changed: where it was and where it is; for a
  plain rectangle of one colour only what lies between (the strips of
  the two rectangles' bounds outside their common part); for a border
  the strips along its edges, before and after. }
procedure CollectChanged(var Collector: TDamageCollector; constref Old: TListSignature; OldIndex: Integer;
  constref New: TListSignature; NewIndex: Integer);
var
  Before, After: ^TSignatureUnit;
  Left, Top, Right, Bottom, InnerLeft, InnerTop, InnerRight, InnerBottom: Single;
begin
  Before := @Old.Units[OldIndex];
  After := @New.Units[NewIndex];
  if (Before^.Ring > 0) and (After^.Ring > 0) and (Before^.Anchor = saDocument) and
    (After^.Anchor = saDocument) then
  begin
    CollectRing(Collector, Before^);
    CollectRing(Collector, After^);
    Exit;
  end;
  if not Before^.Plain or not After^.Plain or (Before^.Anchor <> saDocument) or (After^.Anchor <> saDocument) then
  begin
    CollectUnit(Collector, Old, OldIndex);
    CollectUnit(Collector, New, NewIndex);
    Exit;
  end;
  InnerLeft := Max(Before^.Left, After^.Left);
  InnerTop := Max(Before^.Top, After^.Top);
  InnerRight := Min(Before^.Right, After^.Right);
  InnerBottom := Min(Before^.Bottom, After^.Bottom);
  if (InnerLeft >= InnerRight) or (InnerTop >= InnerBottom) then
  begin
    CollectUnit(Collector, Old, OldIndex);
    CollectUnit(Collector, New, NewIndex);
    Exit;
  end;
  Left := Min(Before^.Left, After^.Left);
  Top := Min(Before^.Top, After^.Top);
  Right := Max(Before^.Right, After^.Right);
  Bottom := Max(Before^.Bottom, After^.Bottom);
  CollectRectangle(Collector, Left, Top, Right, InnerTop);
  CollectRectangle(Collector, Left, InnerBottom, Right, Bottom);
  CollectRectangle(Collector, Left, InnerTop, InnerLeft, InnerBottom);
  CollectRectangle(Collector, InnerRight, InnerTop, Right, InnerBottom);
end;

function ConfirmedMatch(constref Old, New: TListSignature; OldIndex, NewIndex: Integer): Boolean;
var
  Step: Integer;
begin
  for Step := 1 to ConfirmUnits do
  begin
    if (OldIndex + Step >= Old.Count) or (NewIndex + Step >= New.Count) then
      Exit(True);
    if Old.Units[OldIndex + Step].Key <> New.Units[NewIndex + Step].Key then
      Exit(False);
  end;
  Result := True;
end;

function SignatureDamage(constref Old, New: TListSignature; ScrollX, ScrollY, ViewportWidth,
  ViewportHeight: Single; out Rectangles: TDamageRectangleArray): Boolean;
var
  Chains: THashChains;
  Collector: TDamageCollector;
  NewIndex, NextOld, Candidate, Skipped: Integer;
begin
  Rectangles := nil;
  if not Old.Known or not New.Known then
    Exit(False);
  Collector := Default(TDamageCollector);
  Collector.ScrollX := ScrollX;
  Collector.ScrollY := ScrollY;
  Collector.ViewportWidth := ViewportWidth;
  Collector.ViewportHeight := ViewportHeight;
  BuildChains(Old, Chains);
  NextOld := 0;
  for NewIndex := 0 to New.Count - 1 do
  begin
    Candidate := NextOldUnit(Chains, Old, New.Units[NewIndex].Key, NextOld);
    if (Candidate >= 0) and ((Candidate - NextOld <= NearMatch) or ConfirmedMatch(Old, New, Candidate, NewIndex)) then
    begin
      { The old units passed over are gone. }
      for Skipped := NextOld to Candidate - 1 do
        CollectUnit(Collector, Old, Skipped);
      if Old.Units[Candidate].Hash <> New.Units[NewIndex].Hash then
        CollectChanged(Collector, Old, Candidate, New, NewIndex);
      NextOld := Candidate + 1;
    end
    else
      CollectUnit(Collector, New, NewIndex);
    if Collector.Unknown then
      Exit(False);
  end;
  for Skipped := NextOld to Old.Count - 1 do
    CollectUnit(Collector, Old, Skipped);
  if Collector.Unknown then
    Exit(False);
  Rectangles := Copy(Collector.Rectangles, 0, Collector.Count);
  Result := True;
end;

end.
