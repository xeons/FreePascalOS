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
  The target for libimage: LoadImage with orientation and conversion to
  sRGB. LoadImage wraps anything but EImageError as ImageErrorInternal
  (and running out of memory as ImageErrorTooLarge, 'out of memory');
  both are findings here (a size the decoder refuses on its own is not).
}
unit Fuzz.Image;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils;

const
  ImageExtensions = '.bmp,.dib,.ico,.cur,.gif,.png,.apng,.jpg,.jpeg,.tif,.tiff,.webp,.jxl';

procedure FuzzImage(const Data: TBytes);

implementation

uses
  Fuzz.Runner, Image.Errors, Image.Model, Image.Files, Image.StandardCodecs;

procedure FuzzImage(const Data: TBytes);
var
  Picture: TImage;
begin
  try
    Picture := LoadImage(Data, [ImageLoadApplyOrientation, ImageLoadConvertToSrgb]);
    Picture.Free;
  except
    on E: EImageError do
      if (E.Reason = ImageErrorInternal) or (Pos('out of memory', E.Message) > 0) then
        raise EFuzzFinding.Create(E.Message);
  end;
end;

end.
