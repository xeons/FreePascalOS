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
  The contents of libjavascript.so: the ECMAScript engine and its
  embedding API (Js.Engine). Compiling this unit compiles all of them.
}
unit Js.Contents;

{$mode objfpc}

interface

uses
  Js.Values,
  Js.Heap,
  Js.Strings,
  Js.Symbols,
  Js.Atoms,
  Js.Shapes,
  Js.Runtime,
  Js.BigIntegers,
  Js.Objects,
  Js.Functions,
  Js.Lexer,
  Js.Ast,
  Js.Parser,
  Js.Scopes,
  Js.Bytecode,
  Js.CodeBuilder,
  Js.ExpressionCompiler,
  Js.StatementCompiler,
  Js.Compiler,
  Js.Conversions,
  Js.Operations,
  Js.Promises,
  Js.Interpreter,
  Js.Inspect,
  Js.Platform,
  Js.SystemClock,
  Js.RegExpCompiler,
  Js.RegExpMatcher,
  Js.Builtins.Objects,
  Js.Builtins.Functions,
  Js.Builtins.Error,
  Js.Builtins.Global,
  Js.Builtins.Console,
  Js.Builtins.Symbol,
  Js.Builtins.Iterators,
  Js.Disposal,
  Js.Builtins.Disposal,
  Js.Builtins.Arrays,
  Js.Builtins.Strings,
  Js.CaseMapping,
  Js.Builtins.Number,
  Js.FloatWords,
  Js.FloatRemainder,
  Js.ShortestDigits,
  Js.MathTrigonometry,
  Js.MathInverseTrigonometry,
  Js.MathExponential,
  Js.MathHyperbolic,
  Js.MathRoots,
  Js.MathPowerTables,
  Js.MathPower,
  Js.Builtins.Math,
  Js.Builtins.BigInt,
  Js.Builtins.Json,
  Js.Builtins.Collections,
  Js.Builtins.Promise,
  Js.Builtins.Generators,
  Js.Builtins.Reflect,
  Js.Builtins.Date,
  Js.Builtins.RegExp,
  Js.ArrayBuffers,
  Js.Builtins.ArrayBuffer,
  Js.Builtins.TypedArrays,
  Js.Builtins.Atomics,
  Js.Builtins.Base64,
  Js.ModuleRecords,
  Js.Modules,
  Js.EvalScopes,
  Js.Arguments,
  Js.DirectEval,
  Js.Builtins.AnnexB,
  Js.Normalization,
  Js.Builtins.Intl,
  Js.Builtins.SelfHosted,
  Js.Builtins.IteratorHelpers,
  Js.Builtins.SumPrecise,
  Js.Intrinsics,
  Js.BuiltinShapes,
  Js.PreparedScripts,
  Js.CodeSerialization,
  Js.Engine;

implementation

end.
