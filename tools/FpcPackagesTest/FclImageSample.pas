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
  fcl-image: an image drawn on a canvas, written as PNG and JPEG and read back.
  One of the samples make fpc-packages-test compiles against the
  system's units (tools/FpcPackagesTest).
}
program FclImageSample;

{$mode objfpc}{$H+}

uses
  SysUtils, Classes, FPImage, FPCanvas, FPImgCanv, FPReadPNG, FPWritePNG, FPReadJPEG, FPWriteJPEG,
  FPReadBMP, FPWriteBMP, SampleChecks;

var
  Image, ReadBack: TFPMemoryImage;
  Canvas: TFPImageCanvas;
  Stream: TMemoryStream;
  Pixel: TFPColor;
begin
  Image := TFPMemoryImage.Create(16, 8);
  Canvas := TFPImageCanvas.Create(Image);
  Stream := TMemoryStream.Create;
  ReadBack := TFPMemoryImage.Create(0, 0);
  try
    Canvas.Brush.FPColor := colRed;
    Canvas.Brush.Style := bsSolid;
    Canvas.FillRect(0, 0, 16, 8);
    Image.SaveToStream(Stream, TFPWriterPNG.Create);
    CheckSample(Stream.Size > 8, 'PNG written');
    Stream.Position := 0;
    ReadBack.LoadFromStream(Stream, TFPReaderPNG.Create);
    CheckSample((ReadBack.Width = 16) and (ReadBack.Height = 8), 'PNG read: size');
    Pixel := ReadBack.Colors[3, 3];
    CheckSample((Pixel.Red = $FFFF) and (Pixel.Green = 0) and (Pixel.Blue = 0), 'PNG read: colour');
    Stream.Clear;
    Image.SaveToStream(Stream, TFPWriterJPEG.Create);
    Stream.Position := 0;
    ReadBack.LoadFromStream(Stream, TFPReaderJPEG.Create);
    CheckSample(ReadBack.Width = 16, 'JPEG round trip');
    Stream.Clear;
    Image.SaveToStream(Stream, TFPWriterBMP.Create);
    Stream.Position := 0;
    ReadBack.LoadFromStream(Stream, TFPReaderBMP.Create);
    CheckSample(ReadBack.Height = 8, 'BMP round trip');
  finally
    ReadBack.Free;
    Stream.Free;
    Canvas.Free;
    Image.Free;
  end;
  FinishSample('fcl-image');
end.
