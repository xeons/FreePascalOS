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
  The contents of liblogging.so: the log's journals on the disk
  (segments, their indexes, a channel's rotation and retention), the
  filters readers ask with, records as text, JSON and CSV, and the
  client that reads the log service (writing is libsystem's
  Sys.Logging).

  Compiling this unit compiles every unit of the library; programs use
  the individual units. All but the client build on the host too
  (tools/LoggingTest).
}
unit Logging.Contents;

{$mode objfpc}

interface

uses
  Logging.FileSync,
  Logging.JournalFormat,
  Logging.JournalSegment,
  Logging.Filters,
  Logging.Journal,
  Logging.Export,
  Logging.Client,
  Logging.TimeRanges;

implementation

end.
