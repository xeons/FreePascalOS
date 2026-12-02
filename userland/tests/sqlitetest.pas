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
  sqlitetest - the ported sqlite3 (ports/databases/sqlite3, a C library
  in /usr/local/lib) used from a Pascal program, as Free Pascal programs
  use it on Linux

  First through dynlibs by hand (LoadLibrary of
  /usr/local/lib/libsqlite3.so, GetProcedureAddress), then through Free
  Pascal's own sqlite3dyn unit (InitializeSqlite, which loads
  libsqlite3.so by its bare name). Each time: opens an in-memory
  database, creates a table, inserts rows, queries them (a prepared
  statement, and sqlite3_exec with a Pascal row callback), registers
  Pascal functions as SQL functions (one returning a number, one a
  string sqlite copies) and uses them in queries, gets an error message
  sqlite allocated and frees it with sqlite3_free.

  Floating point exceptions are masked while sqlite runs, as Free Pascal
  programs do around C libraries on every system (the runtime unmasks
  them; C code expects them masked).

  Prints "ok NAME" or "FAIL NAME" per check and "sqlitetest: N checks, F
  failed"; exits with 1 if a check failed, 2 if sqlite3 is not there.
}
program sqlitetest;

{$mode objfpc}
{$H+}
{$pointermath on}

uses
  SysUtils,
  Math,
  dynlibs,
  ctypes,
  SQLite3Dyn,
  Sys.Streams;

const
  LibraryPath = '/usr/local/lib/libsqlite3.so';
  SqliteOk = 0;
  SqliteRow = 100;
  SqliteDone = 101;
  SqliteUtf8 = 1;
  { sqlite copies a result given with this destructor. }
  SqliteTransient = Pointer(-1);
  CreateAndFill =
    'CREATE TABLE numbers(n INTEGER, name TEXT);' +
    'INSERT INTO numbers VALUES (1, ''one''), (2, ''two''), (3, ''three''), (4, ''four''), (5, ''five'');';
  TripledSum = 'SELECT sum(pascal_triple(n)), count(*) FROM numbers';
  Greeting = 'SELECT pascal_greet(name) FROM numbers WHERE n = 2';

type
  { The part of sqlite's interface the first pass uses, found by hand. }
  TFunctionCallback = procedure(Context: Pointer; Count: LongInt; Values: PPointer); cdecl;
  TRowCallback = function(User: Pointer; Count: LongInt; Values, Names: PPChar): LongInt; cdecl;
  TRawSqlite = record
    LibVersion: function: PChar; cdecl;
    Open: function(Name: PChar; Database: PPointer): LongInt; cdecl;
    Close: function(Database: Pointer): LongInt; cdecl;
    Exec: function(Database: Pointer; Sql: PChar; Callback: TRowCallback; User: Pointer;
      ErrorMessage: PPChar): LongInt; cdecl;
    Free: procedure(Block: Pointer); cdecl;
    PrepareV2: function(Database: Pointer; Sql: PChar; Length: LongInt; Statement: PPointer;
      Tail: PPChar): LongInt; cdecl;
    Step: function(Statement: Pointer): LongInt; cdecl;
    ColumnInt: function(Statement: Pointer; Column: LongInt): LongInt; cdecl;
    ColumnText: function(Statement: Pointer; Column: LongInt): PChar; cdecl;
    Finalize: function(Statement: Pointer): LongInt; cdecl;
    CreateFunction: function(Database: Pointer; Name: PChar; ArgumentCount, TextEncoding: LongInt;
      User: Pointer; Call, Step: TFunctionCallback; Final: Pointer): LongInt; cdecl;
    ValueInt: function(Value: Pointer): LongInt; cdecl;
    ValueText: function(Value: Pointer): PChar; cdecl;
    ResultInt: procedure(Context: Pointer; Value: LongInt); cdecl;
    ResultText: procedure(Context: Pointer; Text: PChar; Length: LongInt; Destructor_: Pointer); cdecl;
  end;

var
  Checks: Integer = 0;
  Failures: Integer = 0;
  Raw: TRawSqlite;
  RowsSeen: string;

procedure Check(Passed: Boolean; const Name: string);
begin
  Inc(Checks);
  if Passed then
    PrintStringLine('ok ' + Name)
  else
  begin
    PrintStringLine('FAIL ' + Name);
    Inc(Failures);
  end;
end;

procedure Finish(ExitCode: LongInt);
begin
  PrintStringLine(Format('sqlitetest: %d checks, %d failed', [Checks, Failures]));
  FlushStandardStreams;
  if Failures > 0 then
    Halt(1);
  if ExitCode <> 0 then
    Halt(ExitCode);
end;

{ --- First pass: dynlibs by hand ------------------------------------------- }

procedure RawTriple(Context: Pointer; Count: LongInt; Values: PPointer); cdecl;
begin
  Raw.ResultInt(Context, 3 * Raw.ValueInt(Values[0]));
end;

{ A string made by Pascal; sqlite copies it (SqliteTransient) before the
  Pascal string goes. }
procedure RawGreet(Context: Pointer; Count: LongInt; Values: PPointer); cdecl;
var
  Text: string;
begin
  Text := 'hello ' + StrPas(Raw.ValueText(Values[0]));
  Raw.ResultText(Context, PChar(Text), Length(Text), SqliteTransient);
end;

function NoteRow(User: Pointer; Count: LongInt; Values, Names: PPChar): LongInt; cdecl;
begin
  RowsSeen := RowsSeen + StrPas(Values[0]) + ',';
  Result := 0;
end;

function FindRawEntryPoints(Handle: TLibHandle): Boolean;
begin
  Pointer(Raw.LibVersion) := GetProcedureAddress(Handle, 'sqlite3_libversion');
  Pointer(Raw.Open) := GetProcedureAddress(Handle, 'sqlite3_open');
  Pointer(Raw.Close) := GetProcedureAddress(Handle, 'sqlite3_close');
  Pointer(Raw.Exec) := GetProcedureAddress(Handle, 'sqlite3_exec');
  Pointer(Raw.Free) := GetProcedureAddress(Handle, 'sqlite3_free');
  Pointer(Raw.PrepareV2) := GetProcedureAddress(Handle, 'sqlite3_prepare_v2');
  Pointer(Raw.Step) := GetProcedureAddress(Handle, 'sqlite3_step');
  Pointer(Raw.ColumnInt) := GetProcedureAddress(Handle, 'sqlite3_column_int');
  Pointer(Raw.ColumnText) := GetProcedureAddress(Handle, 'sqlite3_column_text');
  Pointer(Raw.Finalize) := GetProcedureAddress(Handle, 'sqlite3_finalize');
  Pointer(Raw.CreateFunction) := GetProcedureAddress(Handle, 'sqlite3_create_function');
  Pointer(Raw.ValueInt) := GetProcedureAddress(Handle, 'sqlite3_value_int');
  Pointer(Raw.ValueText) := GetProcedureAddress(Handle, 'sqlite3_value_text');
  Pointer(Raw.ResultInt) := GetProcedureAddress(Handle, 'sqlite3_result_int');
  Pointer(Raw.ResultText) := GetProcedureAddress(Handle, 'sqlite3_result_text');
  Result := Assigned(Raw.LibVersion) and Assigned(Raw.Open) and Assigned(Raw.Close) and Assigned(Raw.Exec) and
    Assigned(Raw.Free) and Assigned(Raw.PrepareV2) and Assigned(Raw.Step) and Assigned(Raw.ColumnInt) and
    Assigned(Raw.ColumnText) and Assigned(Raw.Finalize) and Assigned(Raw.CreateFunction) and
    Assigned(Raw.ValueInt) and Assigned(Raw.ValueText) and Assigned(Raw.ResultInt) and Assigned(Raw.ResultText);
end;

procedure RunRawPass;
var
  Handle: TLibHandle;
  Database: Pointer;
  Statement: Pointer;
  ErrorMessage: PChar;
  Version: string;
begin
  Handle := LoadLibrary(LibraryPath);
  Check(Handle <> NilHandle, 'dynlibs: LoadLibrary ' + LibraryPath + ' ' + GetLoadErrorStr);
  if Handle = NilHandle then
    Finish(2);
  Check(FindRawEntryPoints(Handle), 'dynlibs: entry points found');
  if Failures > 0 then
    Finish(1);
  Version := StrPas(Raw.LibVersion());
  Check(Copy(Version, 1, 2) = '3.', 'dynlibs: sqlite3_libversion ' + Version);

  Database := nil;
  Check(Raw.Open(':memory:', @Database) = SqliteOk, 'dynlibs: in-memory database opened');
  ErrorMessage := nil;
  Check(Raw.Exec(Database, CreateAndFill, nil, nil, @ErrorMessage) = SqliteOk, 'dynlibs: table created and filled');
  Check(Raw.CreateFunction(Database, 'pascal_triple', 1, SqliteUtf8, nil, @RawTriple, nil, nil) = SqliteOk,
    'dynlibs: Pascal function registered');
  Check(Raw.CreateFunction(Database, 'pascal_greet', 1, SqliteUtf8, nil, @RawGreet, nil, nil) = SqliteOk,
    'dynlibs: Pascal string function registered');

  Statement := nil;
  Check(Raw.PrepareV2(Database, TripledSum, -1, @Statement, nil) = SqliteOk, 'dynlibs: query prepared');
  Check(Raw.Step(Statement) = SqliteRow, 'dynlibs: query gives a row');
  Check((Raw.ColumnInt(Statement, 0) = 45) and (Raw.ColumnInt(Statement, 1) = 5),
    'dynlibs: the Pascal function computed every row');
  Check(Raw.Step(Statement) = SqliteDone, 'dynlibs: one row only');
  Raw.Finalize(Statement);

  Statement := nil;
  if Raw.PrepareV2(Database, Greeting, -1, @Statement, nil) = SqliteOk then
  begin
    Check((Raw.Step(Statement) = SqliteRow) and (StrPas(Raw.ColumnText(Statement, 0)) = 'hello two'),
      'dynlibs: a string from a Pascal function');
    Raw.Finalize(Statement);
  end
  else
    Check(False, 'dynlibs: a string from a Pascal function');

  RowsSeen := '';
  Check((Raw.Exec(Database, 'SELECT n FROM numbers ORDER BY n DESC', @NoteRow, nil, nil) = SqliteOk) and
    (RowsSeen = '5,4,3,2,1,'), 'dynlibs: sqlite3_exec calls a Pascal row callback');

  ErrorMessage := nil;
  Check(Raw.Exec(Database, 'SELEC nonsense', nil, nil, @ErrorMessage) <> SqliteOk, 'dynlibs: bad SQL refused');
  Check((ErrorMessage <> nil) and (Pos('syntax error', StrPas(ErrorMessage)) > 0),
    'dynlibs: sqlite''s error message');
  Raw.Free(ErrorMessage);
  Check(Raw.Close(Database) = SqliteOk, 'dynlibs: database closed');
end;

{ --- Second pass: Free Pascal's sqlite3dyn ------------------------------ }

procedure UnitTriple(Context: psqlite3_context; Count: cint; Values: ppsqlite3_value); cdecl;
begin
  sqlite3_result_int(Context, 3 * sqlite3_value_int(Values[0]));
end;

procedure RunUnitPass;
var
  Database: psqlite3;
  Statement: psqlite3_stmt;
  Loaded: Boolean;
begin
  try
    InitializeSqlite;
    Loaded := True;
  except
    on E: Exception do
    begin
      PrintStringLine('sqlite3dyn: ' + E.Message);
      Loaded := False;
    end;
  end;
  Check(Loaded and Assigned(sqlite3_open), 'sqlite3dyn: InitializeSqlite loaded ' + SQLiteDefaultLibrary);
  if not Loaded then
    Exit;
  Database := nil;
  Check(sqlite3_open(':memory:', @Database) = SQLITE_OK, 'sqlite3dyn: in-memory database opened');
  Check(sqlite3_exec(Database, CreateAndFill, nil, nil, nil) = SQLITE_OK, 'sqlite3dyn: table created and filled');
  Check(sqlite3_create_function(Database, 'pascal_triple', 1, SQLITE_UTF8, nil, @UnitTriple, nil, nil) = SQLITE_OK,
    'sqlite3dyn: Pascal function registered');
  Statement := nil;
  Check(sqlite3_prepare_v2(Database, TripledSum, -1, @Statement, nil) = SQLITE_OK, 'sqlite3dyn: query prepared');
  Check((sqlite3_step(Statement) = SQLITE_ROW) and (sqlite3_column_int(Statement, 0) = 45) and
    (sqlite3_column_int(Statement, 1) = 5), 'sqlite3dyn: the Pascal function computed every row');
  sqlite3_finalize(Statement);
  Check(sqlite3_close(Database) = SQLITE_OK, 'sqlite3dyn: database closed');
  ReleaseSqlite;
end;

begin
  if not FileExists(LibraryPath) then
  begin
    PrintStringLine('sqlitetest: ' + LibraryPath + ' is not installed');
    Finish(2);
  end;
  SetExceptionMask([exInvalidOp, exDenormalized, exZeroDivide, exOverflow, exUnderflow, exPrecision]);
  RunRawPass;
  RunUnitPass;
  Finish(0);
end.
