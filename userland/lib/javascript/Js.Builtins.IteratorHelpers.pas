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
  The lazy iterator helpers: Iterator.prototype.map, filter, take, drop,
  flatMap, chunks and windows, and Iterator.concat, zip and zipKeyed.

  Each is a generator written in JavaScript (Js.Builtins.SelfHosted's
  RunSelfHosted) whose object becomes the helper: makeHelper runs it to
  its first yield, then gives it %IteratorHelperPrototype% and the
  iterator class as its brand, so Generator.prototype's methods refuse
  it and the helper prototype's next and return resume it. A generator
  already running refuses to be resumed (a TypeError), as a helper
  must. Stopped at that first yield, return() closes the underlying
  iterators as a helper not yet started does.
}
unit Js.Builtins.IteratorHelpers;

{$mode objfpc}{$H+}
{$R-}{$Q-}

interface

uses
  Js.Interpreter;

procedure InstallIteratorHelpers(R: TJsInterpreterRealm);

implementation

uses
  Js.Values,
  Js.Symbols,
  Js.Atoms,
  Js.Shapes,
  Js.Runtime,
  Js.Objects,
  Js.Functions,
  Js.Conversions,
  Js.Operations,
  Js.Builtins.SelfHosted;

const
  HelpersText =
    '(function (isObject, isCallable, call, makeHelper, closeIterator, closeIteratorQuietly, append, sliceList,'#10 +
    '  createNullObject, createDataProperty, ownKeys, isEnumerableOwn, TypeError, RangeError, iteratorSymbol) {'#10 +
    '  "use strict";'#10 +
    '  const done = createNullObject();'#10 +
    #10 +
    '  function getIteratorDirect(iterator) {'#10 +
    '    return { iterator, next: iterator.next };'#10 +
    '  }'#10 +
    #10 +
    '  function stepValue(record) {'#10 +
    '    const result = call(record.next, record.iterator);'#10 +
    '    if (!isObject(result))'#10 +
    '      throw new TypeError("Iterator result is not an object");'#10 +
    '    if (result.done)'#10 +
    '      return done;'#10 +
    '    return result.value;'#10 +
    '  }'#10 +
    #10 +
    '  function step(record) {'#10 +
    '    const result = call(record.next, record.iterator);'#10 +
    '    if (!isObject(result))'#10 +
    '      throw new TypeError("Iterator result is not an object");'#10 +
    '    return !result.done;'#10 +
    '  }'#10 +
    #10 +
    '  function getIterator(value) {'#10 +
    '    const method = value[iteratorSymbol];'#10 +
    '    if (method === undefined || method === null)'#10 +
    '      throw new TypeError("The value is not iterable");'#10 +
    '    if (!isCallable(method))'#10 +
    '      throw new TypeError("Symbol.iterator is not a function");'#10 +
    '    const iterator = call(method, value);'#10 +
    '    if (!isObject(iterator))'#10 +
    '      throw new TypeError("Result of the Symbol.iterator method is not an object");'#10 +
    '    return getIteratorDirect(iterator);'#10 +
    '  }'#10 +
    #10 +
    '  function getIteratorFlattenable(value, allowStrings) {'#10 +
    '    if (!isObject(value) && !(allowStrings && typeof value === "string"))'#10 +
    '      throw new TypeError("The value is neither an iterator nor an iterable object");'#10 +
    '    const method = value[iteratorSymbol];'#10 +
    '    let iterator = value;'#10 +
    '    if (method !== undefined && method !== null) {'#10 +
    '      if (!isCallable(method))'#10 +
    '        throw new TypeError("Symbol.iterator is not a function");'#10 +
    '      iterator = call(method, value);'#10 +
    '    }'#10 +
    '    if (!isObject(iterator))'#10 +
    '      throw new TypeError("The iterator is not an object");'#10 +
    '    return getIteratorDirect(iterator);'#10 +
    '  }'#10 +
    #10 +
    '  function closeAll(records) {'#10 +
    '    let failed = false, error;'#10 +
    '    for (let i = records.length - 1; i >= 0; i--) {'#10 +
    '      if (failed) {'#10 +
    '        closeIteratorQuietly(records[i].iterator);'#10 +
    '        continue;'#10 +
    '      }'#10 +
    '      try {'#10 +
    '        closeIterator(records[i].iterator);'#10 +
    '      } catch (e) {'#10 +
    '        failed = true;'#10 +
    '        error = e;'#10 +
    '      }'#10 +
    '    }'#10 +
    '    if (failed)'#10 +
    '      throw error;'#10 +
    '  }'#10 +
    #10 +
    '  function closeAllQuietly(records) {'#10 +
    '    for (let i = records.length - 1; i >= 0; i--)'#10 +
    '      closeIteratorQuietly(records[i].iterator);'#10 +
    '  }'#10 +
    #10 +
    '  function without(records, record) {'#10 +
    '    const kept = [];'#10 +
    '    for (let i = 0; i < records.length; i++)'#10 +
    '      if (records[i] !== record)'#10 +
    '        append(kept, records[i]);'#10 +
    '    return kept;'#10 +
    '  }'#10 +
    #10 +
    '  function requireObject(value, name) {'#10 +
    '    if (!isObject(value))'#10 +
    '      throw new TypeError("Iterator.prototype." + name + " called on non-object");'#10 +
    '  }'#10 +
    #10 +
    '  function requireCallable(iterator, value, name) {'#10 +
    '    if (!isCallable(value)) {'#10 +
    '      closeIteratorQuietly(iterator);'#10 +
    '      throw new TypeError("Iterator.prototype." + name + ": the argument is not a function");'#10 +
    '    }'#10 +
    '  }'#10 +
    #10 +
    '  function isIntegral(value) {'#10 +
    '    return typeof value === "number" && value - value === 0 && value % 1 === 0;'#10 +
    '  }'#10 +
    #10 +
    '  /* The limit of take and drop: ToNumber, not NaN, finite ones at most'#10 +
    '     2^53 - 1, ToIntegerOrInfinity, not negative. */'#10 +
    '  function toLimit(iterator, limit) {'#10 +
    '    let number;'#10 +
    '    try {'#10 +
    '      number = +limit;'#10 +
    '    } catch (e) {'#10 +
    '      closeIteratorQuietly(iterator);'#10 +
    '      throw e;'#10 +
    '    }'#10 +
    '    if (number !== number || (number - number === 0 && number > 9007199254740991)) {'#10 +
    '      closeIteratorQuietly(iterator);'#10 +
    '      throw new RangeError("The limit must be a number from 0 to 2^53 - 1");'#10 +
    '    }'#10 +
    '    if (number - number === 0)'#10 +
    '      number = number - number % 1;'#10 +
    '    if (number < 0) {'#10 +
    '      closeIteratorQuietly(iterator);'#10 +
    '      throw new RangeError("The limit must be a number from 0 to 2^53 - 1");'#10 +
    '    }'#10 +
    '    return number + 0;'#10 +
    '  }'#10 +
    #10 +
    '  /* chunks and windows: an integral Number from 1 to 2^32 - 1. */'#10 +
    '  function toSize(iterator, size, name) {'#10 +
    '    if (!isIntegral(size)) {'#10 +
    '      closeIteratorQuietly(iterator);'#10 +
    '      throw new TypeError(name + " must be an integral number");'#10 +
    '    }'#10 +
    '    if (size < 1 || size > 4294967295) {'#10 +
    '      closeIteratorQuietly(iterator);'#10 +
    '      throw new RangeError(name + " must be from 1 to 2^32 - 1");'#10 +
    '    }'#10 +
    '    return size;'#10 +
    '  }'#10 +
    #10 +
    '  /* Each generator below first yields once (makeHelper runs it to that'#10 +
    '     point), so that return() before the first next() closes the'#10 +
    '     underlying iterator as a helper in its suspended-start state does.'#10 +
    '     A yield left by return() closes the underlying iterator. */'#10 +
    #10 +
    '  function* mapBody(iterated, mapper) {'#10 +
    '    let returning = true;'#10 +
    '    try { yield; returning = false; } finally { if (returning) closeIterator(iterated.iterator); }'#10 +
    '    for (let counter = 0; ; counter++) {'#10 +
    '      const value = stepValue(iterated);'#10 +
    '      if (value === done)'#10 +
    '        return;'#10 +
    '      let mapped;'#10 +
    '      try {'#10 +
    '        mapped = mapper(value, counter);'#10 +
    '      } catch (e) {'#10 +
    '        closeIteratorQuietly(iterated.iterator);'#10 +
    '        throw e;'#10 +
    '      }'#10 +
    '      returning = true;'#10 +
    '      try { yield mapped; returning = false; } finally { if (returning) closeIterator(iterated.iterator); }'#10 +
    '    }'#10 +
    '  }'#10 +
    #10 +
    '  function* filterBody(iterated, predicate) {'#10 +
    '    let returning = true;'#10 +
    '    try { yield; returning = false; } finally { if (returning) closeIterator(iterated.iterator); }'#10 +
    '    for (let counter = 0; ; counter++) {'#10 +
    '      const value = stepValue(iterated);'#10 +
    '      if (value === done)'#10 +
    '        return;'#10 +
    '      let selected;'#10 +
    '      try {'#10 +
    '        selected = predicate(value, counter);'#10 +
    '      } catch (e) {'#10 +
    '        closeIteratorQuietly(iterated.iterator);'#10 +
    '        throw e;'#10 +
    '      }'#10 +
    '      if (selected) {'#10 +
    '        returning = true;'#10 +
    '        try { yield value; returning = false; } finally { if (returning) closeIterator(iterated.iterator); }'#10 +
    '      }'#10 +
    '    }'#10 +
    '  }'#10 +
    #10 +
    '  function* takeBody(iterated, remaining) {'#10 +
    '    let returning = true;'#10 +
    '    try { yield; returning = false; } finally { if (returning) closeIterator(iterated.iterator); }'#10 +
    '    while (true) {'#10 +
    '      if (remaining === 0) {'#10 +
    '        closeIterator(iterated.iterator);'#10 +
    '        return;'#10 +
    '      }'#10 +
    '      if (remaining !== Infinity)'#10 +
    '        remaining--;'#10 +
    '      const value = stepValue(iterated);'#10 +
    '      if (value === done)'#10 +
    '        return;'#10 +
    '      returning = true;'#10 +
    '      try { yield value; returning = false; } finally { if (returning) closeIterator(iterated.iterator); }'#10 +
    '    }'#10 +
    '  }'#10 +
    #10 +
    '  function* dropBody(iterated, remaining) {'#10 +
    '    let returning = true;'#10 +
    '    try { yield; returning = false; } finally { if (returning) closeIterator(iterated.iterator); }'#10 +
    '    while (remaining > 0) {'#10 +
    '      if (remaining !== Infinity)'#10 +
    '        remaining--;'#10 +
    '      if (!step(iterated))'#10 +
    '        return;'#10 +
    '    }'#10 +
    '    while (true) {'#10 +
    '      const value = stepValue(iterated);'#10 +
    '      if (value === done)'#10 +
    '        return;'#10 +
    '      returning = true;'#10 +
    '      try { yield value; returning = false; } finally { if (returning) closeIterator(iterated.iterator); }'#10 +
    '    }'#10 +
    '  }'#10 +
    #10 +
    '  function* flatMapBody(iterated, mapper) {'#10 +
    '    let returning = true;'#10 +
    '    try { yield; returning = false; } finally { if (returning) closeIterator(iterated.iterator); }'#10 +
    '    for (let counter = 0; ; counter++) {'#10 +
    '      const value = stepValue(iterated);'#10 +
    '      if (value === done)'#10 +
    '        return;'#10 +
    '      let inner;'#10 +
    '      try {'#10 +
    '        inner = getIteratorFlattenable(mapper(value, counter), false);'#10 +
    '      } catch (e) {'#10 +
    '        closeIteratorQuietly(iterated.iterator);'#10 +
    '        throw e;'#10 +
    '      }'#10 +
    '      while (true) {'#10 +
    '        let innerValue;'#10 +
    '        try {'#10 +
    '          innerValue = stepValue(inner);'#10 +
    '        } catch (e) {'#10 +
    '          closeIteratorQuietly(iterated.iterator);'#10 +
    '          throw e;'#10 +
    '        }'#10 +
    '        if (innerValue === done)'#10 +
    '          break;'#10 +
    '        returning = true;'#10 +
    '        try {'#10 +
    '          yield innerValue;'#10 +
    '          returning = false;'#10 +
    '        } finally {'#10 +
    '          if (returning) {'#10 +
    '            try {'#10 +
    '              closeIterator(inner.iterator);'#10 +
    '            } catch (e) {'#10 +
    '              closeIteratorQuietly(iterated.iterator);'#10 +
    '              throw e;'#10 +
    '            }'#10 +
    '            closeIterator(iterated.iterator);'#10 +
    '          }'#10 +
    '        }'#10 +
    '      }'#10 +
    '    }'#10 +
    '  }'#10 +
    #10 +
    '  function* chunksBody(iterated, chunkSize) {'#10 +
    '    let returning = true;'#10 +
    '    try { yield; returning = false; } finally { if (returning) closeIterator(iterated.iterator); }'#10 +
    '    let buffer = [];'#10 +
    '    while (true) {'#10 +
    '      const value = stepValue(iterated);'#10 +
    '      if (value === done) {'#10 +
    '        if (buffer.length > 0)'#10 +
    '          yield buffer;'#10 +
    '        return;'#10 +
    '      }'#10 +
    '      append(buffer, value);'#10 +
    '      if (buffer.length === chunkSize) {'#10 +
    '        returning = true;'#10 +
    '        try { yield buffer; returning = false; } finally { if (returning) closeIterator(iterated.iterator); }'#10 +
    '        buffer = [];'#10 +
    '      }'#10 +
    '    }'#10 +
    '  }'#10 +
    #10 +
    '  function* windowsBody(iterated, windowSize, allowPartial) {'#10 +
    '    let returning = true;'#10 +
    '    try { yield; returning = false; } finally { if (returning) closeIterator(iterated.iterator); }'#10 +
    '    let window = [];'#10 +
    '    while (true) {'#10 +
    '      const value = stepValue(iterated);'#10 +
    '      if (value === done) {'#10 +
    '        if (allowPartial && window.length > 0 && window.length < windowSize)'#10 +
    '          yield sliceList(window, 0);'#10 +
    '        return;'#10 +
    '      }'#10 +
    '      if (window.length === windowSize)'#10 +
    '        window = sliceList(window, 1);'#10 +
    '      append(window, value);'#10 +
    '      if (window.length === windowSize) {'#10 +
    '        const full = sliceList(window, 0);'#10 +
    '        returning = true;'#10 +
    '        try { yield full; returning = false; } finally { if (returning) closeIterator(iterated.iterator); }'#10 +
    '      }'#10 +
    '    }'#10 +
    '  }'#10 +
    #10 +
    '  function* concatBody(iterables) {'#10 +
    '    yield;'#10 +
    '    for (let i = 0; i < iterables.length; i += 2) {'#10 +
    '      const iterator = call(iterables[i + 1], iterables[i]);'#10 +
    '      if (!isObject(iterator))'#10 +
    '        throw new TypeError("Result of the Symbol.iterator method is not an object");'#10 +
    '      const record = getIteratorDirect(iterator);'#10 +
    '      while (true) {'#10 +
    '        const value = stepValue(record);'#10 +
    '        if (value === done)'#10 +
    '          break;'#10 +
    '        let returning = true;'#10 +
    '        try { yield value; returning = false; } finally { if (returning) closeIterator(record.iterator); }'#10 +
    '      }'#10 +
    '    }'#10 +
    '  }'#10 +
    #10 +
    '  /* IteratorZip: state.open is the list of iterators still open (what'#10 +
    '     return() closes). */'#10 +
    '  function* zipBody(iters, state, mode, padding, keys) {'#10 +
    '    let returning = true;'#10 +
    '    try { yield; returning = false; } finally { if (returning) closeAll(state.open); }'#10 +
    '    const count = iters.length;'#10 +
    '    if (count === 0)'#10 +
    '      return;'#10 +
    '    while (true) {'#10 +
    '      const results = [];'#10 +
    '      for (let i = 0; i < count; i++) {'#10 +
    '        const iter = iters[i];'#10 +
    '        let result;'#10 +
    '        if (iter === null) {'#10 +
    '          result = padding[i];'#10 +
    '        } else {'#10 +
    '          try {'#10 +
    '            result = stepValue(iter);'#10 +
    '          } catch (e) {'#10 +
    '            state.open = without(state.open, iter);'#10 +
    '            closeAllQuietly(state.open);'#10 +
    '            throw e;'#10 +
    '          }'#10 +
    '          if (result === done) {'#10 +
    '            state.open = without(state.open, iter);'#10 +
    '            if (mode === "shortest") {'#10 +
    '              closeAll(state.open);'#10 +
    '              return;'#10 +
    '            }'#10 +
    '            if (mode === "strict") {'#10 +
    '              if (i !== 0) {'#10 +
    '                closeAllQuietly(state.open);'#10 +
    '                throw new TypeError("Iterator.zip: the iterators are of different lengths");'#10 +
    '              }'#10 +
    '              for (let k = 1; k < count; k++) {'#10 +
    '                let open;'#10 +
    '                try {'#10 +
    '                  open = step(iters[k]);'#10 +
    '                } catch (e) {'#10 +
    '                  state.open = without(state.open, iters[k]);'#10 +
    '                  closeAllQuietly(state.open);'#10 +
    '                  throw e;'#10 +
    '                }'#10 +
    '                if (open) {'#10 +
    '                  closeAllQuietly(state.open);'#10 +
    '                  throw new TypeError("Iterator.zip: the iterators are of different lengths");'#10 +
    '                }'#10 +
    '                state.open = without(state.open, iters[k]);'#10 +
    '              }'#10 +
    '              return;'#10 +
    '            }'#10 +
    '            if (state.open.length === 0)'#10 +
    '              return;'#10 +
    '            iters[i] = null;'#10 +
    '            result = padding[i];'#10 +
    '          }'#10 +
    '        }'#10 +
    '        append(results, result);'#10 +
    '      }'#10 +
    '      let value = results;'#10 +
    '      if (keys !== null) {'#10 +
    '        value = createNullObject();'#10 +
    '        for (let i = 0; i < count; i++)'#10 +
    '          createDataProperty(value, keys[i], results[i]);'#10 +
    '      }'#10 +
    '      returning = true;'#10 +
    '      try { yield value; returning = false; } finally { if (returning) closeAll(state.open); }'#10 +
    '    }'#10 +
    '  }'#10 +
    #10 +
    '  function getOptionsObject(options) {'#10 +
    '    if (options === undefined)'#10 +
    '      return createNullObject();'#10 +
    '    if (isObject(options))'#10 +
    '      return options;'#10 +
    '    throw new TypeError("The options must be an object");'#10 +
    '  }'#10 +
    #10 +
    '  function readMode(options) {'#10 +
    '    let mode = options.mode;'#10 +
    '    if (mode === undefined)'#10 +
    '      mode = "shortest";'#10 +
    '    if (mode !== "shortest" && mode !== "longest" && mode !== "strict")'#10 +
    '      throw new TypeError("mode must be \"shortest\", \"longest\" or \"strict\"");'#10 +
    '    return mode;'#10 +
    '  }'#10 +
    #10 +
    '  function readPadding(options, mode) {'#10 +
    '    if (mode !== "longest")'#10 +
    '      return undefined;'#10 +
    '    const padding = options.padding;'#10 +
    '    if (padding !== undefined && !isObject(padding))'#10 +
    '      throw new TypeError("padding must be an object");'#10 +
    '    return padding;'#10 +
    '  }'#10 +
    #10 +
    '  function iteratorZip(iters, mode, padding, keys) {'#10 +
    '    const state = { open: sliceList(iters, 0) };'#10 +
    '    return makeHelper(zipBody(iters, state, mode, padding, keys));'#10 +
    '  }'#10 +
    #10 +
    '  const prototypeMethods = {'#10 +
    '    map(mapper) {'#10 +
    '      requireObject(this, "map");'#10 +
    '      requireCallable(this, mapper, "map");'#10 +
    '      return makeHelper(mapBody(getIteratorDirect(this), mapper));'#10 +
    '    },'#10 +
    '    filter(predicate) {'#10 +
    '      requireObject(this, "filter");'#10 +
    '      requireCallable(this, predicate, "filter");'#10 +
    '      return makeHelper(filterBody(getIteratorDirect(this), predicate));'#10 +
    '    },'#10 +
    '    take(limit) {'#10 +
    '      requireObject(this, "take");'#10 +
    '      const remaining = toLimit(this, limit);'#10 +
    '      return makeHelper(takeBody(getIteratorDirect(this), remaining));'#10 +
    '    },'#10 +
    '    drop(limit) {'#10 +
    '      requireObject(this, "drop");'#10 +
    '      const remaining = toLimit(this, limit);'#10 +
    '      return makeHelper(dropBody(getIteratorDirect(this), remaining));'#10 +
    '    },'#10 +
    '    flatMap(mapper) {'#10 +
    '      requireObject(this, "flatMap");'#10 +
    '      requireCallable(this, mapper, "flatMap");'#10 +
    '      return makeHelper(flatMapBody(getIteratorDirect(this), mapper));'#10 +
    '    },'#10 +
    '    chunks(chunkSize) {'#10 +
    '      requireObject(this, "chunks");'#10 +
    '      const size = toSize(this, chunkSize, "chunkSize");'#10 +
    '      return makeHelper(chunksBody(getIteratorDirect(this), size));'#10 +
    '    },'#10 +
    '    windows(windowSize, undersized = undefined) {'#10 +
    '      requireObject(this, "windows");'#10 +
    '      const size = toSize(this, windowSize, "windowSize");'#10 +
    '      if (undersized === undefined)'#10 +
    '        undersized = "only-full";'#10 +
    '      if (undersized !== "only-full" && undersized !== "allow-partial") {'#10 +
    '        closeIteratorQuietly(this);'#10 +
    '        throw new TypeError("undersized must be \"only-full\" or \"allow-partial\"");'#10 +
    '      }'#10 +
    '      return makeHelper(windowsBody(getIteratorDirect(this), size, undersized === "allow-partial"));'#10 +
    '    }'#10 +
    '  };'#10 +
    #10 +
    '  const constructorMethods = {'#10 +
    '    concat(...items) {'#10 +
    '      const iterables = [];'#10 +
    '      for (let i = 0; i < items.length; i++) {'#10 +
    '        const item = items[i];'#10 +
    '        if (!isObject(item))'#10 +
    '          throw new TypeError("Iterator.concat: the argument is not an object");'#10 +
    '        const method = item[iteratorSymbol];'#10 +
    '        if (method === undefined || method === null)'#10 +
    '          throw new TypeError("Iterator.concat: the argument is not iterable");'#10 +
    '        if (!isCallable(method))'#10 +
    '          throw new TypeError("Symbol.iterator is not a function");'#10 +
    '        append(iterables, item);'#10 +
    '        append(iterables, method);'#10 +
    '      }'#10 +
    '      return makeHelper(concatBody(iterables));'#10 +
    '    },'#10 +
    '    zip(iterables, options = undefined) {'#10 +
    '      if (!isObject(iterables))'#10 +
    '        throw new TypeError("Iterator.zip: the iterables are not an object");'#10 +
    '      options = getOptionsObject(options);'#10 +
    '      const mode = readMode(options);'#10 +
    '      const paddingOption = readPadding(options, mode);'#10 +
    '      const iters = [];'#10 +
    '      const input = getIterator(iterables);'#10 +
    '      while (true) {'#10 +
    '        let next;'#10 +
    '        try {'#10 +
    '          next = stepValue(input);'#10 +
    '        } catch (e) {'#10 +
    '          closeAllQuietly(iters);'#10 +
    '          throw e;'#10 +
    '        }'#10 +
    '        if (next === done)'#10 +
    '          break;'#10 +
    '        let iter;'#10 +
    '        try {'#10 +
    '          iter = getIteratorFlattenable(next, false);'#10 +
    '        } catch (e) {'#10 +
    '          closeAllQuietly(iters);'#10 +
    '          closeIteratorQuietly(input.iterator);'#10 +
    '          throw e;'#10 +
    '        }'#10 +
    '        append(iters, iter);'#10 +
    '      }'#10 +
    '      const padding = [];'#10 +
    '      if (mode === "longest") {'#10 +
    '        if (paddingOption === undefined) {'#10 +
    '          for (let i = 0; i < iters.length; i++)'#10 +
    '            append(padding, undefined);'#10 +
    '        } else {'#10 +
    '          let paddingIter;'#10 +
    '          try {'#10 +
    '            paddingIter = getIterator(paddingOption);'#10 +
    '          } catch (e) {'#10 +
    '            closeAllQuietly(iters);'#10 +
    '            throw e;'#10 +
    '          }'#10 +
    '          let usingIterator = true;'#10 +
    '          for (let i = 0; i < iters.length; i++) {'#10 +
    '            if (usingIterator) {'#10 +
    '              let next;'#10 +
    '              try {'#10 +
    '                next = stepValue(paddingIter);'#10 +
    '              } catch (e) {'#10 +
    '                closeAllQuietly(iters);'#10 +
    '                throw e;'#10 +
    '              }'#10 +
    '              if (next === done)'#10 +
    '                usingIterator = false;'#10 +
    '              else'#10 +
    '                append(padding, next);'#10 +
    '            }'#10 +
    '            if (!usingIterator)'#10 +
    '              append(padding, undefined);'#10 +
    '          }'#10 +
    '          if (usingIterator) {'#10 +
    '            try {'#10 +
    '              closeIterator(paddingIter.iterator);'#10 +
    '            } catch (e) {'#10 +
    '              closeAllQuietly(iters);'#10 +
    '              throw e;'#10 +
    '            }'#10 +
    '          }'#10 +
    '        }'#10 +
    '      }'#10 +
    '      return iteratorZip(iters, mode, padding, null);'#10 +
    '    },'#10 +
    '    zipKeyed(iterables, options = undefined) {'#10 +
    '      if (!isObject(iterables))'#10 +
    '        throw new TypeError("Iterator.zipKeyed: the iterables are not an object");'#10 +
    '      options = getOptionsObject(options);'#10 +
    '      const mode = readMode(options);'#10 +
    '      const paddingOption = readPadding(options, mode);'#10 +
    '      const iters = [];'#10 +
    '      const keys = [];'#10 +
    '      const allKeys = ownKeys(iterables);'#10 +
    '      for (let i = 0; i < allKeys.length; i++) {'#10 +
    '        const key = allKeys[i];'#10 +
    '        let value;'#10 +
    '        try {'#10 +
    '          if (!isEnumerableOwn(iterables, key))'#10 +
    '            continue;'#10 +
    '          value = iterables[key];'#10 +
    '          if (value === undefined)'#10 +
    '            continue;'#10 +
    '          append(iters, getIteratorFlattenable(value, false));'#10 +
    '        } catch (e) {'#10 +
    '          closeAllQuietly(iters);'#10 +
    '          throw e;'#10 +
    '        }'#10 +
    '        append(keys, key);'#10 +
    '      }'#10 +
    '      const padding = [];'#10 +
    '      if (mode === "longest") {'#10 +
    '        for (let i = 0; i < keys.length; i++) {'#10 +
    '          if (paddingOption === undefined) {'#10 +
    '            append(padding, undefined);'#10 +
    '            continue;'#10 +
    '          }'#10 +
    '          try {'#10 +
    '            append(padding, paddingOption[keys[i]]);'#10 +
    '          } catch (e) {'#10 +
    '            closeAllQuietly(iters);'#10 +
    '            throw e;'#10 +
    '          }'#10 +
    '        }'#10 +
    '      }'#10 +
    '      return iteratorZip(iters, mode, padding, keys);'#10 +
    '    }'#10 +
    '  };'#10 +
    #10 +
    '  return { prototypeMethods, constructorMethods };'#10 +
    '})'#10;

var
  HelpersSource: UnicodeString;

function IsHelper(const Value: TJsValue): Boolean;
begin
  Result := JsIsObject(Value) and (JsAsObject(Value) is TJsSuspension) and
    (JsAsObject(Value).ObjectClass = ocIterator);
end;

{ %IteratorHelperPrototype%.next (Magic ResumeNext) and return (Magic
  ResumeReturn). }
function HelperResume(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Generator: TJsSuspension;
  Realm: TJsInterpreterRealm;
  Outcome: TJsValue;
begin
  if not IsHelper(This) then
    Exit(R.ThrowTypeError('Iterator helper method called on incompatible receiver ' + ValueToPascal(R, This)));
  Generator := TJsSuspension(JsAsObject(This));
  if Generator.HelperClosing then
    Exit(CreateIterResult(R, JsUndefined, True));
  case Generator.State of
    ssExecuting:
      Exit(R.ThrowTypeError('The iterator helper is already running'));
    ssCompleted:
      Exit(CreateIterResult(R, JsUndefined, True));
  end;
  Realm := TJsInterpreterRealm(R);
  if Callee.Magic = ResumeNext then
    Generator.HelperStarted := True
  else if not Generator.HelperStarted then
    Generator.HelperClosing := True;
  Outcome := Realm.ResumeSuspension(Generator, Callee.Magic, JsUndefined);
  Generator.HelperClosing := False;
  if Outcome = JsException then
    Exit(JsException);
  Result := CreateIterResult(R, Outcome, not Realm.LastExitSuspended);
end;

{ makeHelper(generator): runs it to its first yield and brands it. }
function MakeHelper(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Generator: TJsSuspension;
begin
  Result := Args^[0];
  Generator := TJsSuspension(JsAsObject(Result));
  if TJsInterpreterRealm(R).ResumeSuspension(Generator, ResumeNext, JsUndefined) = JsException then
    Exit(JsException);
  Generator.ObjectClass := ocIterator;
  Generator.SetPrototype(R, R.Intrinsics[inIteratorHelperPrototype]);
end;

function HelperIsObject(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
begin
  Result := JsBoolean(JsIsObject(Arg(Args, ArgCount, 0)));
end;

function HelperIsCallable(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
begin
  Result := JsBoolean(JsIsCallable(Arg(Args, ArgCount, 0)));
end;

{ call(f, thisValue, ...arguments) }
function HelperCall(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
begin
  if ArgCount > 2 then
    Result := R.Call(Args^[0], Args^[1], @Args^[2], ArgCount - 2)
  else
    Result := R.Call(Arg(Args, ArgCount, 0), Arg(Args, ArgCount, 1), nil, 0);
end;

{ closeIterator (Magic 0) and closeIteratorQuietly (Magic 1, for a throw
  completion: whatever return() does is ignored). }
function HelperClose(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
begin
  if not IteratorClose(R, Arg(Args, ArgCount, 0), Callee.Magic = 1) then
    Exit(JsException);
  Result := JsUndefined;
end;

{ append(list, value): CreateDataProperty at the list's length. }
function HelperAppend(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
begin
  AppendElement(R, TJsArray(JsAsObject(Args^[0])), Arg(Args, ArgCount, 1));
  Result := JsUndefined;
end;

{ sliceList(list, start): a new array of a list's elements from start. }
function HelperSliceList(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  List, Slice: TJsArray;
  Index: Integer;
begin
  List := TJsArray(JsAsObject(Args^[0]));
  Slice := R.NewArray(0);
  for Index := JsAsInteger(Args^[1]) to List.ElementCount - 1 do
    AppendElement(R, Slice, List.Elements^[Index]);
  Result := JsObjectValue(Slice);
end;

function HelperCreateNullObject(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
begin
  Result := JsObjectValue(R.NewObject(nil));
end;

function HelperCreateDataProperty(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
begin
  if not JsAsObject(Args^[0]).CreateDataProperty(R, ToPropertyKey(R, Args^[1]), Args^[2]) then
    Exit(JsException);
  Result := JsUndefined;
end;

{ ownKeys(object): [[OwnPropertyKeys]] as an array. }
function HelperOwnKeys(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Keys: TJsValueList;
  Index: Integer;
  List: TJsArray;
begin
  if not JsAsObject(Args^[0]).OwnPropertyKeys(R, KeysAll, Keys) then
    Exit(JsException);
  List := R.NewArray(0);
  for Index := 0 to High(Keys) do
    AppendElement(R, List, Keys[Index]);
  Result := JsObjectValue(List);
end;

{ isEnumerableOwn(object, key): [[GetOwnProperty]] gives an enumerable
  property. }
function HelperIsEnumerableOwn(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Descriptor: TJsPropertyDescriptor;
  Found: Integer;
begin
  Found := JsAsObject(Args^[0]).GetOwnProperty(R, ToPropertyKey(R, Args^[1]), Descriptor);
  if Found < 0 then
    Exit(JsException);
  Result := JsBoolean((Found > 0) and ((Descriptor.Flags and PropertyEnumerable) <> 0));
end;

procedure InstallIteratorHelpers(R: TJsInterpreterRealm);
var
  Helpers: array[0..14] of TJsValue;
  Builtins: TJsValue;
  Mark: Integer;
  HelperPrototype, IteratorConstructor: TJsObject;

  function Native(const Name: string; Callback: TJsNativeCallback; Length: Integer;
    Magic: Integer = 0): TJsValue;
  begin
    { A root at once: the next helper's allocation can collect. }
    Result := JsObjectValue(NewNativeFunction(R, Name, Callback, Length, Magic));
    R.Runtime.PushRoot(Result);
  end;

  { Every method of the object Builtins.Name onto Target. }
  procedure DefineMethods(const Name: string; Target: TJsObject);
  var
    Methods, Value: TJsValue;
    Keys: TJsValueList;
    Index: Integer;
  begin
    Methods := JsAsObject(Builtins).GetValue(R, R.Intern(Name));
    if not JsAsObject(Methods).OwnPropertyKeys(R, KeysAll, Keys) then
      Exit;
    for Index := 0 to High(Keys) do
    begin
      Value := JsAsObject(Methods).GetValue(R, Keys[Index]);
      Target.DefineData(R, Keys[Index], Value, PropertyHidden);
    end;
  end;

begin
  HelperPrototype := R.Intrinsics[inIteratorHelperPrototype];
  DefineMethod(R, HelperPrototype, 'next', @HelperResume, 0, ResumeNext);
  DefineMethod(R, HelperPrototype, 'return', @HelperResume, 0, ResumeReturn);
  HelperPrototype.DefineData(R, R.Runtime.SymbolValue(wsToStringTag), R.NewString('Iterator Helper'),
    PropertyConfigurable);
  Mark := R.Runtime.RootMark;
  try
    Helpers[0] := Native('isObject', @HelperIsObject, 1);
    Helpers[1] := Native('isCallable', @HelperIsCallable, 1);
    Helpers[2] := Native('call', @HelperCall, 2);
    Helpers[3] := Native('makeHelper', @MakeHelper, 1);
    Helpers[4] := Native('closeIterator', @HelperClose, 1, 0);
    Helpers[5] := Native('closeIteratorQuietly', @HelperClose, 1, 1);
    Helpers[6] := Native('append', @HelperAppend, 2);
    Helpers[7] := Native('sliceList', @HelperSliceList, 2);
    Helpers[8] := Native('createNullObject', @HelperCreateNullObject, 0);
    Helpers[9] := Native('createDataProperty', @HelperCreateDataProperty, 3);
    Helpers[10] := Native('ownKeys', @HelperOwnKeys, 1);
    Helpers[11] := Native('isEnumerableOwn', @HelperIsEnumerableOwn, 2);
    Helpers[12] := R.GlobalObject.GetValue(R, R.Intern('TypeError'));
    Helpers[13] := R.GlobalObject.GetValue(R, R.Intern('RangeError'));
    Helpers[14] := R.Runtime.SymbolValue(wsIterator);
    Builtins := RunSelfHosted(R, HelpersSource, '<iterator helpers>', Helpers);
    if Builtins = JsException then
      Exit;
    R.Runtime.PushRoot(Builtins);
    DefineMethods('prototypeMethods', R.Intrinsics[inIteratorPrototype]);
    IteratorConstructor := JsAsObject(R.GlobalObject.GetValue(R, R.Intern('Iterator')));
    DefineMethods('constructorMethods', IteratorConstructor);
  finally
    R.Runtime.PopRoots(Mark);
  end;
end;

initialization
  HelpersSource := UnicodeString(HelpersText);
end.
