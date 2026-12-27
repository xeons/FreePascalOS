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
  camera - list cameras, set their controls, take a picture

  camera [-d DEVICE]                      list cameras: modes and controls
  camera [-d DEVICE] get                  print every control's value and range
  camera [-d DEVICE] set NAME=VALUE...    set controls (brightness=10,
                                          exposure-auto=0, exposure-time=300)
  camera [-d DEVICE] [-m MODE | -s WxH] [-f FORMAT] [-r FPS] [-k N]
         capture FILE                     take a picture: PNG, or JPEG if
                                          FILE ends in .jpg or .jpeg
  camera [-d DEVICE] [-m MODE | -s WxH] [-n] stream SECONDS
                                          stream and count: frames a
                                          second, damaged, dropped, lost

  -d, --device=PATH   the camera (default: the first, /dev/camera0)
  -m, --mode=N        the mode, by its number in the list
  -s, --size=WxH      the mode of this size (the largest if not given)
  -f, --format=NAME   prefer this format: yuy2, nv12, mjpg
  -r, --rate=FPS      frames a second (default: the mode's)
  -k, --skip=N        frames to let pass first, while the exposure
                      settles (default 10)
  -o, --raw=FILE      also write the frame as it came (YUY2, NV12 or the
                      JPEG itself)

  -n, --numbered      the frames carry their number in their first 4
                      bytes (the test camera): count the numbers missed

  Capturing prints the frame and the stream's counts:

    /dev/camera0: 1280 x 720 MJPG, frame 11 of 61234 bytes, 0 bad, 0 dropped, 0 packets lost -> shot.png

  Streaming prints what came in SECONDS: the frames, the rate, damaged
  frames, the sequence's gaps (frames dropped on the way), the camera's
  own counts and, if a wait failed (the stream interrupted, a driver
  restart that did not take the stream up again), how often the stream
  was started again:

    /dev/camera0: stream 160 x 120 YUY2: 300 frames in 10003 ms (29.9 fps), 0 bad, 0 gaps, 0 numbers missed,
      camera 302 frames 0 bad 0 dropped 0 packets lost, 0 waits failed, 0 restarts, processors 1.2% busy (of 4)

  (how busy all the processors were while it streamed: what the stream
  costs, the driver's part with it)
}
program camera;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Classes,
  Abi.SystemCalls,
  Util.CommandLine,
  Util.Messages,
  Sys.Errors,
  Sys.Streams,
  Sys.Cameras,
  Sys.SystemUsage,
  Image.Errors,
  Image.Model,
  Image.Codecs,
  Image.Files,
  Image.Yuv;

const
  Usage = 'Usage: camera [-d DEVICE] [get | set NAME=VALUE... | capture FILE | stream SECONDS]'#10 +
    'List cameras, read and set their controls, take a picture.'#10 +
    '  -d, --device=PATH   the camera (default /dev/camera0)'#10 +
    '  -m, --mode=N        capture in mode N'#10 +
    '  -s, --size=WxH      capture in the mode of this size'#10 +
    '  -f, --format=NAME   prefer yuy2, nv12 or mjpg'#10 +
    '  -r, --rate=FPS      frames a second'#10 +
    '  -k, --skip=N        frames to let pass first (default 10)'#10 +
    '  -o, --raw=FILE      also write the frame as it came'#10 +
    '  -n, --numbered      frames carry their number (stream)'#10;
  OptionDevice = 1;
  OptionMode = 2;
  OptionSize = 3;
  OptionFormat = 4;
  OptionRate = 5;
  OptionSkip = 6;
  OptionRaw = 7;
  OptionNumbered = 8;
  FrameTimeoutMilliseconds = 3000;

var
  DevicePath: string = '';
  ModeWanted: LongInt = -1;
  WidthWanted: LongInt = 0;
  HeightWanted: LongInt = 0;
  FormatWanted: LongWord = 0;
  RateWanted: LongInt = 0;
  FramesToSkip: LongInt = 10;
  RawPath: string = '';
  Numbered: Boolean = False;

function ErrorText(Code: LongInt): string;
begin
  Result := StrPas(ErrorMessage(Code));
end;

function OpenCamera(const Path: string): TCameraDevice;
var
  Code: LongInt;
begin
  Result := TCameraDevice.Create;
  Code := Result.Open(Path);
  if Code <> ErrorNone then
  begin
    Result.Free;
    FailWithError(1, Code, Path);
  end;
end;

function IntervalText(Interval: LongWord): string;
begin
  if Interval = 0 then
    Exit('?');
  Result := Format('%.1f', [10000000 / Interval]);
end;

function RatesText(const Mode: TAbiCameraMode): string;
var
  Index: Integer;
begin
  if Mode.IntervalCount = 0 then
    Exit(IntervalText(Mode.DefaultInterval) + ' fps');
  if Mode.IntervalsAreRange <> 0 then
    Exit(IntervalText(Mode.Intervals[1]) + '-' + IntervalText(Mode.Intervals[0]) + ' fps');
  Result := '';
  for Index := 0 to Mode.IntervalCount - 1 do
  begin
    if Index > 0 then
      Result := Result + ', ';
    Result := Result + IntervalText(Mode.Intervals[Index]);
  end;
  Result := Result + ' fps';
end;

function ControlsText(Controls: LongWord): string;
var
  Control: LongWord;
begin
  Result := '';
  for Control := 1 to CameraControlCount do
    if (Controls and (LongWord(1) shl Control)) <> 0 then
    begin
      if Result <> '' then
        Result := Result + ' ';
      Result := Result + CameraControlName(Control);
    end;
  if Result = '' then
    Result := 'none';
end;

procedure ListCamera(const Path: string);
var
  Camera: TCameraDevice;
  Description: TAbiCameraDescription;
  Mode: TAbiCameraMode;
  Index: Integer;
  Code: LongInt;
begin
  Camera := OpenCamera(Path);
  try
    Code := Camera.Describe(Description);
    if Code <> ErrorNone then
    begin
      Report(Path + ': ' + ErrorText(Code));
      Exit;
    end;
    PrintStringLine(Format('%s: USB camera %.4x:%.4x, UVC %d.%.2x, %s%s', [Path, Description.Vendor,
      Description.Product, Description.Version shr 8, Description.Version and $FF,
      StrPas(PChar(@Description.Location[0])), BoolToStr(Description.Streaming <> 0, ', streaming', '')]));
    PrintStringLine('  controls: ' + ControlsText(Description.Controls));
    if Description.ModeCount = 0 then
      Exit;
    for Index := 0 to Description.ModeCount - 1 do
      if Camera.GetMode(Index, Mode) = ErrorNone then
        PrintStringLine(Format('  mode %d: %s %d x %d, %s', [Index, CameraFormatName(Mode.Format), Mode.Width,
          Mode.Height, RatesText(Mode)]));
  finally
    Camera.Free;
  end;
end;

procedure ListCameras;
var
  Paths: TCameraPaths;
  Path: string;
begin
  if DevicePath <> '' then
  begin
    ListCamera(DevicePath);
    Exit;
  end;
  Paths := ListCameraPaths;
  if Length(Paths) = 0 then
  begin
    PrintStringLine('no cameras');
    Exit;
  end;
  for Path in Paths do
    ListCamera(Path);
end;

function ChosenDevice: string;
var
  Paths: TCameraPaths;
begin
  if DevicePath <> '' then
    Exit(DevicePath);
  Paths := ListCameraPaths;
  if Length(Paths) = 0 then
    Fail(1, 'no cameras');
  Result := Paths[0];
end;

procedure PrintControls(Camera: TCameraDevice);
var
  Description: TAbiCameraDescription;
  Control: LongWord;
  Value: TAbiCameraControl;
  Code: LongInt;
begin
  Code := Camera.Describe(Description);
  if Code <> ErrorNone then
    FailWithError(1, Code, Camera.Path);
  for Control := 1 to CameraControlCount do
    if (Description.Controls and (LongWord(1) shl Control)) <> 0 then
    begin
      Code := Camera.GetControl(Control, Value);
      if Code <> ErrorNone then
        PrintStringLine(Format('%s: %s', [CameraControlName(Control), ErrorText(Code)]))
      else
        PrintStringLine(Format('%s = %d (%d to %d, step %d, default %d)', [CameraControlName(Control), Value.Value,
          Value.Minimum, Value.Maximum, Value.Step, Value.DefaultValue]));
    end;
end;

procedure SetControls(Camera: TCameraDevice; const Settings: array of string);
var
  Setting: string;
  Equals: LongInt;
  Control: LongWord;
  Value: LongInt;
  Code: LongInt;
begin
  if Length(Settings) = 0 then
    FailWithUsageHint('set needs NAME=VALUE');
  for Setting in Settings do
  begin
    Equals := Pos('=', Setting);
    if Equals < 2 then
      FailWithUsageHint('not NAME=VALUE: ' + Setting);
    Control := CameraControlOfName(Copy(Setting, 1, Equals - 1));
    if Control = 0 then
      FailWithUsageHint('no such control: ' + Copy(Setting, 1, Equals - 1));
    if not TryStrToInt(Copy(Setting, Equals + 1, MaxInt), Value) then
      FailWithUsageHint('not a number: ' + Setting);
    Code := Camera.SetControl(Control, Value);
    if Code <> ErrorNone then
      FailWithError(1, Code, Setting);
  end;
end;

{ The mode to capture in: asked by number, or by size, or the largest;
  the format asked for first among equals, then MJPEG (smaller, faster
  at large sizes), then the rest. }
function ChooseMode(Camera: TCameraDevice): LongWord;
var
  Description: TAbiCameraDescription;
  Mode: TAbiCameraMode;
  Index: Integer;
  Best: LongInt;
  BestScore, Score: Int64;
  Code: LongInt;
begin
  Code := Camera.Describe(Description);
  if Code <> ErrorNone then
    FailWithError(1, Code, Camera.Path);
  if ModeWanted >= 0 then
  begin
    if LongWord(ModeWanted) >= Description.ModeCount then
      Fail(1, Format('%s has no mode %d', [Camera.Path, ModeWanted]));
    Exit(LongWord(ModeWanted));
  end;
  Best := -1;
  BestScore := -1;
  if Description.ModeCount = 0 then
    Fail(1, Camera.Path + ' has no modes');
  for Index := 0 to Description.ModeCount - 1 do
  begin
    if Camera.GetMode(Index, Mode) <> ErrorNone then
      Continue;
    if (WidthWanted > 0) and ((LongInt(Mode.Width) <> WidthWanted) or (LongInt(Mode.Height) <> HeightWanted)) then
      Continue;
    Score := Int64(Mode.Width) * Mode.Height * 4;
    if Mode.Format = FormatWanted then
      Inc(Score, 3)
    else if Mode.Format = CameraFormatMjpeg then
      Inc(Score, 2)
    else if (Mode.Format = CameraFormatYuy2) or (Mode.Format = CameraFormatNv12) then
      Inc(Score, 1)
    else
      Continue;
    if Score > BestScore then
    begin
      BestScore := Score;
      Best := Index;
    end;
  end;
  if Best < 0 then
    Fail(1, Camera.Path + ': no mode of that size in a format this program reads');
  Result := LongWord(Best);
end;

function FrameImage(Data: PByte; Length: LongWord; const Stream: TAbiCameraStream): TImage;
var
  Bytes: TBytes;
begin
  case Stream.Format of
    CameraFormatYuy2:
      Result := ImageFromYuy2(Data, Length, Stream.Width, Stream.Height);
    CameraFormatNv12:
      Result := ImageFromNv12(Data, Length, Stream.Width, Stream.Height);
    CameraFormatMjpeg:
      begin
        SetLength(Bytes, Length);
        if Length > 0 then
          Move(Data^, Bytes[0], Length);
        Result := LoadImage(Bytes);
      end;
  else
    Result := nil;
  end;
end;

procedure WriteRaw(Data: PByte; Length: LongWord);
var
  Output: TFileStream;
begin
  Output := TFileStream.Create(RawPath, fmCreate);
  try
    if Length > 0 then
      Output.WriteBuffer(Data^, Length);
  finally
    Output.Free;
  end;
end;

procedure Capture(Camera: TCameraDevice; const Target: string);
var
  ModeIndex: LongWord;
  Interval: LongWord;
  Stream: TAbiCameraStream;
  Frame: TAbiCameraFrame;
  Statistics: TAbiCameraStatistics;
  Image: TImage;
  Code: LongInt;
  Taken: LongInt;
  Data: PByte;
  Extension: string;
  ImageFormat: TImageFormat;
begin
  ModeIndex := ChooseMode(Camera);
  Interval := 0;
  if RateWanted > 0 then
    Interval := 10000000 div LongWord(RateWanted);
  Code := Camera.SetMode(ModeIndex, Interval, Stream);
  if Code <> ErrorNone then
    FailWithError(1, Code, Camera.Path + ': setting mode ' + IntToStr(ModeIndex));
  Code := Camera.Start;
  if Code <> ErrorNone then
    FailWithError(1, Code, Camera.Path + ': starting the stream');
  Taken := 0;
  Image := nil;
  repeat
    Code := Camera.WaitFrame(FrameTimeoutMilliseconds, Frame);
    if Code <> ErrorNone then
    begin
      Camera.GetStatistics(Statistics);
      FailWithError(1, Code, Format('%s: waiting for a frame (%d frames, %d packets, %d lost)', [Camera.Path,
        Statistics.Frames, Statistics.Packets, Statistics.LostPackets]));
    end;
    Inc(Taken);
    { A damaged frame does not count; the last one is kept. }
    if (Taken > FramesToSkip) and ((Frame.Flags and (CameraFrameError or CameraFrameTruncated)) = 0) then
      Break;
    if Taken > FramesToSkip + 100 then
      Fail(1, Camera.Path + ': no undamaged frame in 100');
    Camera.ReleaseFrame(Frame);
  until False;
  Data := Camera.FrameData(Frame);
  if Data = nil then
    Fail(1, Camera.Path + ': the frame is outside the mapped buffers');
  if RawPath <> '' then
    WriteRaw(Data, Frame.BytesUsed);
  try
    Image := FrameImage(Data, Frame.BytesUsed, Stream);
  except
    on Error: EImageError do
      Fail(1, Camera.Path + ': the frame does not decode: ' + Error.Message);
  end;
  Camera.ReleaseFrame(Frame);
  Camera.GetStatistics(Statistics);
  Camera.Stop;
  if Image = nil then
    Fail(1, Camera.Path + ': the frame is too short for its size or in a format this program does not read');
  try
    Extension := LowerCase(ExtractFileExt(Target));
    if (Extension = '.jpg') or (Extension = '.jpeg') then
      ImageFormat := ImageFormatJpeg
    else
      ImageFormat := ImageFormatPng;
    SaveImage(Image, Target, ImageFormat);
  finally
    Image.Free;
  end;
  PrintStringLine(Format('%s: %d x %d %s, frame %d of %d bytes, %d bad, %d dropped, %d packets lost -> %s',
    [Camera.Path, Stream.Width, Stream.Height, CameraFormatName(Stream.Format), Frame.Sequence, Frame.BytesUsed,
    Statistics.BadFrames, Statistics.DroppedFrames, Statistics.LostPackets, Target]));
end;

procedure StreamFor(Camera: TCameraDevice; Seconds: LongInt);
var
  ModeIndex: LongWord;
  Interval: LongWord;
  Stream: TAbiCameraStream;
  Frame: TAbiCameraFrame;
  Statistics: TAbiCameraStatistics;
  Code: LongInt;
  Started: QWord;
  Elapsed: QWord;
  Frames, Bad, Gaps, Missed, WaitsFailed, Restarts: QWord;
  LastSequence: QWord;
  HaveSequence: Boolean;
  Number, LastNumber: LongWord;
  HaveNumber: Boolean;
  Data: PByte;
  Rate: Double;
  UsageBefore, UsageAfter: TSystemUsage;
  Busy: LongWord;
begin
  ModeIndex := ChooseMode(Camera);
  Interval := 0;
  if RateWanted > 0 then
    Interval := 10000000 div LongWord(RateWanted);
  Code := Camera.SetMode(ModeIndex, Interval, Stream);
  if Code <> ErrorNone then
    FailWithError(1, Code, Camera.Path + ': setting mode ' + IntToStr(ModeIndex));
  Code := Camera.Start;
  if Code <> ErrorNone then
    FailWithError(1, Code, Camera.Path + ': starting the stream');
  Frames := 0;
  Bad := 0;
  Gaps := 0;
  Missed := 0;
  WaitsFailed := 0;
  Restarts := 0;
  LastSequence := 0;
  LastNumber := 0;
  HaveSequence := False;
  HaveNumber := False;
  GetSystemUsage(UsageBefore);
  Started := GetTickCount64;
  repeat
    Code := Camera.WaitFrame(FrameTimeoutMilliseconds, Frame);
    if Code <> ErrorNone then
    begin
      { The stream was interrupted: started again, as a program does. }
      Inc(WaitsFailed);
      Camera.Stop;
      Code := Camera.SetMode(ModeIndex, Interval, Stream);
      if Code = ErrorNone then
        Code := Camera.Start;
      if Code = ErrorNone then
        Inc(Restarts)
      else
        Sleep(200);
      HaveSequence := False;
      Continue;
    end;
    Inc(Frames);
    if (Frame.Flags and (CameraFrameError or CameraFrameTruncated)) <> 0 then
      Inc(Bad);
    if HaveSequence and (Frame.Sequence > LastSequence + 1) then
      Inc(Gaps, Frame.Sequence - LastSequence - 1);
    LastSequence := Frame.Sequence;
    HaveSequence := True;
    Data := Camera.FrameData(Frame);
    if Numbered and (Data <> nil) and (Frame.BytesUsed >= 4) and
       ((Frame.Flags and (CameraFrameError or CameraFrameTruncated)) = 0) then
    begin
      Number := PLongWord(Data)^;
      if HaveNumber and (Number > LastNumber + 1) then
        Inc(Missed, Number - LastNumber - 1);
      LastNumber := Number;
      HaveNumber := True;
    end;
    Camera.ReleaseFrame(Frame);
  until GetTickCount64 - Started >= QWord(Seconds) * 1000;
  Elapsed := GetTickCount64 - Started;
  GetSystemUsage(UsageAfter);
  Busy := AllProcessorsBusyTenths(UsageBefore, UsageAfter);
  Camera.GetStatistics(Statistics);
  Camera.Stop;
  Rate := 0;
  if Elapsed > 0 then
    Rate := Frames * 1000 / Elapsed;
  PrintStringLine(Format('%s: stream %d x %d %s: %d frames in %d ms (%.1f fps), %d bad, %d gaps, %d numbers missed, ' +
    'camera %d frames %d bad %d dropped %d packets lost, %d waits failed, %d restarts, processors %d.%d%% busy ' +
    '(of %d)', [Camera.Path, Stream.Width, Stream.Height, CameraFormatName(Stream.Format), Frames, Elapsed, Rate, Bad,
    Gaps, Missed, Statistics.Frames, Statistics.BadFrames, Statistics.DroppedFrames, Statistics.LostPackets,
    WaitsFailed, Restarts, Busy div 10, Busy mod 10, OnlineProcessors(UsageAfter)]));
end;

function FormatOfName(const Name: string): LongWord;
begin
  case LowerCase(Name) of
    'yuy2', 'yuyv': Result := CameraFormatYuy2;
    'nv12': Result := CameraFormatNv12;
    'mjpg', 'mjpeg', 'jpeg': Result := CameraFormatMjpeg;
  else
    Result := 0;
  end;
end;

function ParseSize(const Text: string): Boolean;
var
  Cross: LongInt;
begin
  Cross := Pos('x', LowerCase(Text));
  Result := (Cross > 1) and TryStrToInt(Copy(Text, 1, Cross - 1), WidthWanted) and
    TryStrToInt(Copy(Text, Cross + 1, MaxInt), HeightWanted) and (WidthWanted > 0) and (HeightWanted > 0);
end;

var
  CommandLine: TCommandLine;
  Code: Integer;
  Value: string;
  Operands: TStringArray;
  Chosen: TCameraDevice;
begin
  CommandLine := TCommandLine.Create([CommandOption('d', 'device', True, OptionDevice),
    CommandOption('m', 'mode', True, OptionMode), CommandOption('s', 'size', True, OptionSize),
    CommandOption('f', 'format', True, OptionFormat), CommandOption('r', 'rate', True, OptionRate),
    CommandOption('k', 'skip', True, OptionSkip), CommandOption('o', 'raw', True, OptionRaw),
    CommandOption('n', 'numbered', False, OptionNumbered)], Usage);
  while CommandLine.NextOption(Code, Value) do
    case Code of
      OptionDevice: DevicePath := Value;
      OptionMode:
        if not TryStrToInt(Value, ModeWanted) or (ModeWanted < 0) then
          FailWithUsageHint('not a mode number: ' + Value);
      OptionSize:
        if not ParseSize(Value) then
          FailWithUsageHint('not a size (WxH): ' + Value);
      OptionFormat:
        begin
          FormatWanted := FormatOfName(Value);
          if FormatWanted = 0 then
            FailWithUsageHint('not a format (yuy2, nv12, mjpg): ' + Value);
        end;
      OptionRate:
        if not TryStrToInt(Value, RateWanted) or (RateWanted <= 0) then
          FailWithUsageHint('not a rate: ' + Value);
      OptionSkip:
        if not TryStrToInt(Value, FramesToSkip) or (FramesToSkip < 0) then
          FailWithUsageHint('not a frame count: ' + Value);
      OptionRaw: RawPath := Value;
      OptionNumbered: Numbered := True;
    end;
  Operands := CommandLine.Operands;
  if Length(Operands) = 0 then
  begin
    ListCameras;
    Halt(0);
  end;
  Chosen := OpenCamera(ChosenDevice);
  try
    case Operands[0] of
      'get':
        PrintControls(Chosen);
      'set':
        SetControls(Chosen, Copy(Operands, 1, Length(Operands) - 1));
      'capture':
        begin
          if Length(Operands) <> 2 then
            FailWithUsageHint('capture needs one file');
          Capture(Chosen, Operands[1]);
        end;
      'stream':
        begin
          if (Length(Operands) <> 2) or not TryStrToInt(Operands[1], Code) or (Code <= 0) then
            FailWithUsageHint('stream needs a number of seconds');
          StreamFor(Chosen, Code);
        end;
    else
      FailWithUsageHint('unknown command: ' + Operands[0]);
    end;
  finally
    Chosen.Free;
  end;
end.
