// Media Source Extensions (W3C, 2nd edition): MediaSource,
// SourceBuffer, SourceBufferList, and ManagedMediaSource with
// ManagedSourceBuffer. A MediaSource attached to a media element
// (srcObject, or the URL createObjectURL gives it) is a media session
// whose player reads the source's track buffers
// (Web.Script.NativeMediaSource over libwebmedia's segment parsers,
// coded frame processing and track buffers). Appends are parsed when
// appendBuffer is called; the events come in order afterwards, as the
// standard's asynchronous algorithms queue them.
(function (natives, global, internal) {
  "use strict";
  if (typeof natives.mediaSourceOpen !== "function" || typeof global.EventTarget !== "function") return;
  if (typeof natives.mediaAvailable !== "function" || !natives.mediaAvailable()) return;
  if (global.document === undefined) return;

  const sourceData = new WeakMap();
  const bufferData = new WeakMap();
  const listData = new WeakMap();
  const MEDIA_ERR_NETWORK = 2, MEDIA_ERR_DECODE = 3;

  function fire(target, type) {
    internal.fire(target, typeof type === "string" ? new Event(type) : type);
  }
  function queueFire(target, type) {
    internal.queueTask(function () { fire(target, type); });
  }
  function invalidState(message) {
    return internal.domException(message, "InvalidStateError");
  }
  function sourceState(object) {
    const state = sourceData.get(object);
    if (state === undefined) throw new TypeError("Illegal invocation");
    return state;
  }
  function bufferState(object) {
    const state = bufferData.get(object);
    if (state === undefined) throw new TypeError("Illegal invocation");
    return state;
  }
  function anyUpdating(source) {
    for (const buffer of source.buffers) if (bufferState(buffer).updating) return true;
    return false;
  }

  // ---- SourceBufferList ----

  class SourceBufferList extends EventTarget {
    constructor() {
      if (arguments[0] !== internal.token) internal.illegal();
      super();
      listData.set(this, { items: [] });
    }
    get length() {
      const state = listData.get(this);
      if (state === undefined) throw new TypeError("Illegal invocation");
      return state.items.length;
    }
  }
  for (const name of ["addsourcebuffer", "removesourcebuffer"]) internal.defineHandler(SourceBufferList.prototype, name);
  internal.finishInterface(SourceBufferList, "SourceBufferList");

  function listSet(list, items) {
    const state = listData.get(list);
    const old = state.items.length;
    state.items = items.slice();
    for (let index = 0; index < items.length; index++)
      Object.defineProperty(list, index, { value: items[index], enumerable: true, configurable: true });
    for (let index = items.length; index < old; index++) delete list[index];
  }
  function listAdd(list, buffer) {
    listSet(list, listData.get(list).items.concat([buffer]));
    queueFire(list, "addsourcebuffer");
  }
  function listRemove(list, buffer) {
    const items = listData.get(list).items;
    const index = items.indexOf(buffer);
    if (index < 0) return;
    const rest = items.slice();
    rest.splice(index, 1);
    listSet(list, rest);
    queueFire(list, "removesourcebuffer");
  }

  // ---- MediaSource ----

  // addSourceBuffer and changeType also take a WebM or MP4 type without
  // codecs (the init segment says which), as other engines do;
  // isTypeSupported does not.
  function bufferTypeSupported(text) {
    if (natives.mediaSourceTypeSupported(text)) return true;
    if (/codecs\s*=/i.test(text)) return false;
    const essence = text.split(";")[0].trim().toLowerCase();
    return ["video/webm", "audio/webm", "video/mp4", "audio/mp4"].indexOf(essence) >= 0;
  }

  // Opens a closed or ended source again (an append or a change after
  // endOfStream()).
  function reopen(source, state) {
    if (state.readyState !== "ended") return;
    state.readyState = "open";
    natives.mediaSourceReopen(state.session);
    queueFire(source, "sourceopen");
  }

  // The duration change algorithm's effect on the element.
  function durationChanged(state) {
    if (state.element !== null && internal.mediaDurationChanged)
      internal.mediaDurationChanged(state.element, natives.mediaSourceDuration(state.session));
  }

  function endOfStream(source, state, error) {
    state.readyState = "ended";
    queueFire(source, "sourceended");
    if (source instanceof ManagedMediaSource) setStreaming(source, state, false);
    if (error === undefined || error === null || error === "") {
      natives.mediaSourceEnd(state.session);
      durationChanged(state);
      for (const buffer of state.buffers) bufferedChanged(buffer, bufferState(buffer));
      return;
    }
    const element = state.element;
    if (element === null) return;
    if (error === "network") internal.mediaFail(element, MEDIA_ERR_NETWORK, "MSE network error");
    else internal.mediaFail(element, MEDIA_ERR_DECODE, "MSE decode error");
  }

  class MediaSource extends EventTarget {
    constructor() {
      super();
      sourceData.set(this, { readyState: "closed", session: 0, element: null, buffers: [],
        sourceBuffers: new SourceBufferList(internal.token), activeSourceBuffers: new SourceBufferList(internal.token),
        liveSeekable: null, streaming: false });
    }
    static isTypeSupported(type) {
      if (arguments.length < 1)
        throw new TypeError("Failed to execute 'isTypeSupported' on 'MediaSource': 1 argument required, but only 0 " +
          "present.");
      const text = String(type);
      if (text === "") return false;
      return natives.mediaSourceTypeSupported(text);
    }
    static get canConstructInDedicatedWorker() { return false; }
    get sourceBuffers() { return sourceState(this).sourceBuffers; }
    get activeSourceBuffers() { return sourceState(this).activeSourceBuffers; }
    get readyState() { return sourceState(this).readyState; }
    get duration() {
      const state = sourceState(this);
      if (state.readyState === "closed") return NaN;
      return natives.mediaSourceDuration(state.session);
    }
    set duration(value) {
      const state = sourceState(this);
      const duration = Number(value);
      if (isNaN(duration) || duration < 0)
        throw new TypeError("Failed to set the 'duration' property on 'MediaSource': The value provided (" +
          duration + ") is negative or NaN.");
      if (state.readyState !== "open")
        throw invalidState("Failed to set the 'duration' property on 'MediaSource': The MediaSource's readyState " +
          "is not 'open'.");
      if (anyUpdating(state))
        throw invalidState("Failed to set the 'duration' property on 'MediaSource': The 'updating' attribute is " +
          "true on one or more of this MediaSource's SourceBuffers.");
      // The duration change algorithm: never below a buffered frame.
      const highest = natives.mediaSourceHighestStart(state.session);
      if (duration < highest)
        throw invalidState("Failed to set the 'duration' property on 'MediaSource': The new duration (" + duration +
          ") is lower than the highest buffered presentation time.");
      if (duration === natives.mediaSourceDuration(state.session)) return;
      natives.mediaSourceSetDuration(state.session, duration);
      durationChanged(state);
    }
    addSourceBuffer(type) {
      const state = sourceState(this);
      if (arguments.length < 1)
        throw new TypeError("Failed to execute 'addSourceBuffer' on 'MediaSource': 1 argument required, but only 0 " +
          "present.");
      const text = String(type);
      if (text === "")
        throw new TypeError("Failed to execute 'addSourceBuffer' on 'MediaSource': The type provided is empty.");
      if (!bufferTypeSupported(text))
        throw internal.domException("Failed to execute 'addSourceBuffer' on 'MediaSource': The type provided ('" +
          text + "') is unsupported.", "NotSupportedError");
      if (state.readyState !== "open")
        throw invalidState("Failed to execute 'addSourceBuffer' on 'MediaSource': The MediaSource's readyState is " +
          "not 'open'.");
      const number = natives.mediaSourceAddBuffer(state.session, text);
      if (number < 0)
        throw internal.domException("Failed to execute 'addSourceBuffer' on 'MediaSource': This MediaSource has " +
          "reached the limit of SourceBuffer objects it can handle.", "QuotaExceededError");
      const Class = this instanceof ManagedMediaSource ? ManagedSourceBuffer : SourceBuffer;
      const buffer = new Class(internal.token);
      bufferData.set(buffer, { source: this, number: number, type: text, mode: "segments", updating: false,
        timestampOffset: 0, windowStart: 0, windowEnd: Infinity, removed: false, lastBuffered: [], ranges: null,
        rangesList: null });
      state.buffers.push(buffer);
      listAdd(state.sourceBuffers, buffer);
      return buffer;
    }
    removeSourceBuffer(sourceBuffer) {
      const state = sourceState(this);
      if (!(sourceBuffer instanceof SourceBuffer))
        throw new TypeError("Failed to execute 'removeSourceBuffer' on 'MediaSource': parameter 1 is not of type " +
          "'SourceBuffer'.");
      const index = state.buffers.indexOf(sourceBuffer);
      if (index < 0)
        throw internal.domException("Failed to execute 'removeSourceBuffer' on 'MediaSource': The SourceBuffer " +
          "provided is not contained in this MediaSource.", "NotFoundError");
      const buffer = bufferState(sourceBuffer);
      if (buffer.updating) {
        buffer.updating = false;
        queueFire(sourceBuffer, "abort");
        queueFire(sourceBuffer, "updateend");
      }
      buffer.removed = true;
      natives.mediaSourceRemoveBuffer(state.session, buffer.number);
      state.buffers.splice(index, 1);
      listRemove(state.activeSourceBuffers, sourceBuffer);
      listRemove(state.sourceBuffers, sourceBuffer);
    }
    endOfStream(error = undefined) {
      const state = sourceState(this);
      if (error !== undefined && error !== "network" && error !== "decode")
        throw new TypeError("Failed to execute 'endOfStream' on 'MediaSource': The provided value '" + error +
          "' is not a valid enum value of type EndOfStreamError.");
      if (state.readyState !== "open")
        throw invalidState("Failed to execute 'endOfStream' on 'MediaSource': The MediaSource's readyState is not " +
          "'open'.");
      if (anyUpdating(state))
        throw invalidState("Failed to execute 'endOfStream' on 'MediaSource': The 'updating' attribute is true on " +
          "one or more of this MediaSource's SourceBuffers.");
      endOfStream(this, state, error);
    }
    setLiveSeekableRange(start, end) {
      const state = sourceState(this);
      if (arguments.length < 2)
        throw new TypeError("Failed to execute 'setLiveSeekableRange' on 'MediaSource': 2 arguments required, but " +
          "only " + arguments.length + " present.");
      if (state.readyState !== "open")
        throw invalidState("Failed to execute 'setLiveSeekableRange' on 'MediaSource': The MediaSource's " +
          "readyState is not 'open'.");
      start = Number(start);
      end = Number(end);
      if (start < 0 || start > end)
        throw new TypeError("Failed to execute 'setLiveSeekableRange' on 'MediaSource': The start provided (" +
          start + ") is outside the range (0, " + end + ").");
      state.liveSeekable = [start, end];
    }
    clearLiveSeekableRange() {
      const state = sourceState(this);
      if (state.readyState !== "open")
        throw invalidState("Failed to execute 'clearLiveSeekableRange' on 'MediaSource': The MediaSource's " +
          "readyState is not 'open'.");
      state.liveSeekable = null;
    }
  }
  for (const name of ["sourceopen", "sourceended", "sourceclose"]) internal.defineHandler(MediaSource.prototype, name);
  internal.finishInterface(MediaSource, "MediaSource");
  Object.defineProperty(MediaSource, "isTypeSupported", { enumerable: true });
  Object.defineProperty(MediaSource, "canConstructInDedicatedWorker", { enumerable: true });

  // ---- ManagedMediaSource (the user agent may evict at will; here it
  // streams whenever it is open) ----

  function setStreaming(source, state, value) {
    if (state.streaming === value) return;
    state.streaming = value;
    queueFire(source, value ? "startstreaming" : "endstreaming");
  }

  class ManagedMediaSource extends MediaSource {
    constructor() {
      super();
    }
    get streaming() { return sourceState(this).streaming; }
  }
  for (const name of ["startstreaming", "endstreaming"]) internal.defineHandler(ManagedMediaSource.prototype, name);
  internal.finishInterface(ManagedMediaSource, "ManagedMediaSource");

  // ---- attaching to a media element (79-media-elements.js) ----

  internal.isMediaSource = function (object) {
    return object instanceof MediaSource && sourceData.has(object);
  };
  // The attach algorithm: a closed source opens; its session's id.
  internal.mediaSourceAttach = function (source, element) {
    const state = sourceState(source);
    if (state.readyState !== "closed") return -1;
    const id = natives.mediaSourceOpen(element);
    if (id < 0) return -1;
    state.session = id;
    state.element = element;
    state.readyState = "open";
    queueFire(source, "sourceopen");
    if (source instanceof ManagedMediaSource) setStreaming(source, state, true);
    return id;
  };
  internal.mediaSourceBuffered = function (source) {
    const state = sourceData.get(source);
    if (state === undefined || state.readyState === "closed") return [];
    return natives.mediaSourceBuffered(state.session, -1);
  };
  // HTMLMediaElement.seekable of an attached source (MSE's extension).
  internal.mediaSourceSeekable = function (source, duration) {
    const state = sourceData.get(source);
    if (state === undefined || state.readyState === "closed" || isNaN(duration)) return [];
    if (duration !== Infinity) return [0, duration];
    const buffered = natives.mediaSourceBuffered(state.session, -1);
    if (state.liveSeekable !== null) {
      let start = state.liveSeekable[0], end = state.liveSeekable[1];
      if (buffered.length > 0) {
        start = Math.min(start, buffered[0]);
        end = Math.max(end, buffered[buffered.length - 1]);
      }
      return [start, end];
    }
    if (buffered.length === 0) return [];
    return [0, buffered[buffered.length - 1]];
  };
  // The detach algorithm (the element's session is closed already).
  internal.mediaSourceDetach = function (source) {
    const state = sourceData.get(source);
    if (state === undefined || state.readyState === "closed") return;
    state.readyState = "closed";
    state.session = 0;
    state.element = null;
    for (const buffer of state.buffers) bufferState(buffer).removed = true;
    state.buffers = [];
    for (const list of [state.activeSourceBuffers, state.sourceBuffers]) {
      if (listData.get(list).items.length === 0) continue;
      listSet(list, []);
      queueFire(list, "removesourcebuffer");
    }
    if (source instanceof ManagedMediaSource) setStreaming(source, state, false);
    queueFire(source, "sourceclose");
  };

  // ---- SourceBuffer ----

  function usable(buffer, state, what) {
    if (state.removed)
      throw invalidState("Failed to " + what + " on 'SourceBuffer': This SourceBuffer has been removed from the " +
        "parent media source.");
  }
  function notUpdating(state, what) {
    if (state.updating)
      throw invalidState("Failed to " + what + " on 'SourceBuffer': This SourceBuffer is still processing an " +
        "'appendBuffer' or 'remove' operation.");
  }
  function sessionOf(state) {
    return sourceState(state.source).session;
  }

  // The append error algorithm: the parser starts again, error and
  // updateend, then endOfStream("decode").
  function appendError(buffer, state, message) {
    natives.mediaSourceAbort(sessionOf(state), state.number);
    state.updating = false;
    fire(buffer, "error");
    fire(buffer, "updateend");
    const source = state.source;
    const owner = sourceState(source);
    if (owner.readyState === "open") endOfStream(source, owner, "decode");
  }

  // After an init segment the buffer is active: activeSourceBuffers
  // keeps sourceBuffers' order.
  function activate(buffer, state) {
    const owner = sourceState(state.source);
    const active = listData.get(owner.activeSourceBuffers).items;
    if (active.indexOf(buffer) >= 0) return;
    if (!natives.mediaSourceBufferInfo(owner.session, state.number)[0]) return;
    const order = listData.get(owner.sourceBuffers).items;
    listSet(owner.activeSourceBuffers,
      order.filter(function (item) { return item === buffer || active.indexOf(item) >= 0; }));
    queueFire(owner.activeSourceBuffers, "addsourcebuffer");
  }

  // The parts of one list of ranges not in another.
  function subtractRanges(from, minus) {
    const out = [];
    for (let index = 0; index < from.length; index += 2) {
      let start = from[index];
      const end = from[index + 1];
      for (let other = 0; other < minus.length && start < end; other += 2) {
        const otherStart = minus[other], otherEnd = minus[other + 1];
        if (otherEnd <= start || otherStart >= end) continue;
        if (otherStart > start) out.push(start, otherStart);
        start = Math.max(start, otherEnd);
      }
      if (start < end) out.push(start, end);
    }
    return out;
  }

  // ManagedSourceBuffer's bufferedchange with what was added and removed.
  function bufferedChanged(buffer, state) {
    if (!(buffer instanceof ManagedSourceBuffer) || state.removed) return;
    const now = natives.mediaSourceBuffered(sessionOf(state), state.number);
    const before = state.lastBuffered;
    state.lastBuffered = now;
    if (now.length === before.length && now.every(function (value, index) { return value === before[index]; }))
      return;
    fire(buffer, new BufferedChangeEvent("bufferedchange", {
      addedRanges: internal.makeTimeRanges(subtractRanges(now, before)),
      removedRanges: internal.makeTimeRanges(subtractRanges(before, now)) }));
  }

  class SourceBuffer extends EventTarget {
    constructor() {
      if (arguments[0] !== internal.token) internal.illegal();
      super();
    }
    get mode() { return bufferState(this).mode; }
    set mode(value) {
      const state = bufferState(this);
      const mode = String(value);
      if (mode !== "segments" && mode !== "sequence") return;
      usable(this, state, "set the 'mode' property");
      notUpdating(state, "set the 'mode' property");
      reopen(state.source, sourceState(state.source));
      state.mode = mode;
      natives.mediaSourceSetSequence(sessionOf(state), state.number, mode === "sequence");
    }
    get updating() { return bufferState(this).updating; }
    get buffered() {
      const state = bufferState(this);
      usable(this, state, "read the 'buffered' property");
      const list = natives.mediaSourceBuffered(sessionOf(state), state.number);
      const old = state.rangesList;
      if (state.ranges === null || old.length !== list.length ||
          !list.every(function (value, index) { return value === old[index]; })) {
        state.ranges = internal.makeTimeRanges(list);
        state.rangesList = list;
      }
      return state.ranges;
    }
    get timestampOffset() {
      const state = bufferState(this);
      // The native side counts microseconds: what script set stays
      // exact unless sequence mode moved it.
      if (!state.removed && sessionOf(state) !== 0) {
        const offset = natives.mediaSourceOffset(sessionOf(state), state.number);
        if (Math.abs(offset - state.timestampOffset) > 0.000001) state.timestampOffset = offset;
      }
      return state.timestampOffset;
    }
    set timestampOffset(value) {
      const state = bufferState(this);
      const offset = Number(value);
      if (!Number.isFinite(offset))
        throw new TypeError("Failed to set the 'timestampOffset' property on 'SourceBuffer': The provided double " +
          "value is non-finite.");
      usable(this, state, "set the 'timestampOffset' property");
      notUpdating(state, "set the 'timestampOffset' property");
      reopen(state.source, sourceState(state.source));
      state.timestampOffset = offset;
      natives.mediaSourceSetOffset(sessionOf(state), state.number, offset);
    }
    get appendWindowStart() { return bufferState(this).windowStart; }
    set appendWindowStart(value) {
      const state = bufferState(this);
      const start = Number(value);
      if (!Number.isFinite(start))
        throw new TypeError("Failed to set the 'appendWindowStart' property on 'SourceBuffer': The provided double " +
          "value is non-finite.");
      usable(this, state, "set the 'appendWindowStart' property");
      notUpdating(state, "set the 'appendWindowStart' property");
      if (start < 0 || start >= state.windowEnd)
        throw new TypeError("Failed to set the 'appendWindowStart' property on 'SourceBuffer': The value provided (" +
          start + ") is outside the range [0, " + state.windowEnd + ").");
      state.windowStart = start;
      natives.mediaSourceSetWindow(sessionOf(state), state.number, state.windowStart, state.windowEnd);
    }
    get appendWindowEnd() { return bufferState(this).windowEnd; }
    set appendWindowEnd(value) {
      const state = bufferState(this);
      const end = Number(value);
      usable(this, state, "set the 'appendWindowEnd' property");
      notUpdating(state, "set the 'appendWindowEnd' property");
      if (isNaN(end))
        throw new TypeError("Failed to set the 'appendWindowEnd' property on 'SourceBuffer': The value provided is " +
          "NaN.");
      if (end <= state.windowStart)
        throw new TypeError("Failed to set the 'appendWindowEnd' property on 'SourceBuffer': The value provided (" +
          end + ") is less than or equal to the minimum value (" + state.windowStart + ").");
      state.windowEnd = end;
      natives.mediaSourceSetWindow(sessionOf(state), state.number, state.windowStart, state.windowEnd);
    }
    get audioTracks() { return []; }
    get videoTracks() { return []; }
    get textTracks() { return []; }
    appendBuffer(data) {
      const state = bufferState(this);
      if (arguments.length < 1)
        throw new TypeError("Failed to execute 'appendBuffer' on 'SourceBuffer': 1 argument required, but only 0 " +
          "present.");
      if (!internal.isBufferSource(data))
        throw new TypeError("Failed to execute 'appendBuffer' on 'SourceBuffer': The provided value is not of type " +
          "'(ArrayBuffer or ArrayBufferView)'.");
      usable(this, state, "execute 'appendBuffer'");
      notUpdating(state, "execute 'appendBuffer'");
      const owner = sourceState(state.source);
      if (owner.element !== null && owner.element.error !== null)
        throw invalidState("Failed to execute 'appendBuffer' on 'SourceBuffer': The HTMLMediaElement.error " +
          "attribute is not null.");
      reopen(state.source, owner);
      const position = owner.element !== null ? owner.element.currentTime : 0;
      const outcome = natives.mediaSourceAppend(owner.session, state.number, data, position);
      if (outcome === 1)
        throw internal.domException("Failed to execute 'appendBuffer' on 'SourceBuffer': The SourceBuffer is full, " +
          "and cannot free space to append additional buffers.", "QuotaExceededError");
      state.updating = true;
      const buffer = this;
      queueFire(buffer, "updatestart");
      internal.queueTask(function () {
        if (!state.updating) return;
        if (outcome !== 0) {
          appendError(buffer, state, outcome);
          return;
        }
        state.updating = false;
        activate(buffer, state);
        bufferedChanged(buffer, state);
        fire(buffer, "update");
        fire(buffer, "updateend");
      });
    }
    abort() {
      const state = bufferState(this);
      usable(this, state, "execute 'abort'");
      if (sourceState(state.source).readyState !== "open")
        throw invalidState("Failed to execute 'abort' on 'SourceBuffer': The MediaSource's readyState is not " +
          "'open'.");
      if (state.removing)
        throw invalidState("Failed to execute 'abort' on 'SourceBuffer': The SourceBuffer is removing.");
      if (state.updating) {
        state.updating = false;
        queueFire(this, "abort");
        queueFire(this, "updateend");
      }
      natives.mediaSourceAbort(sessionOf(state), state.number);
      state.windowStart = 0;
      state.windowEnd = Infinity;
      natives.mediaSourceSetWindow(sessionOf(state), state.number, 0, Infinity);
    }
    remove(start, end) {
      const state = bufferState(this);
      if (arguments.length < 2)
        throw new TypeError("Failed to execute 'remove' on 'SourceBuffer': 2 arguments required, but only " +
          arguments.length + " present.");
      start = Number(start);
      end = Number(end);
      usable(this, state, "execute 'remove'");
      notUpdating(state, "execute 'remove'");
      const owner = sourceState(state.source);
      const duration = natives.mediaSourceDuration(owner.session);
      if (isNaN(duration) || isNaN(start) || start < 0 || start > duration)
        throw new TypeError("Failed to execute 'remove' on 'SourceBuffer': The start provided (" + start +
          ") is outside the range (0, " + duration + ").");
      if (isNaN(end) || end <= start)
        throw new TypeError("Failed to execute 'remove' on 'SourceBuffer': The end value provided (" + end +
          ") must be greater than the start value provided (" + start + ").");
      reopen(state.source, owner);
      state.updating = true;
      state.removing = true;
      const buffer = this;
      queueFire(buffer, "updatestart");
      internal.queueTask(function () {
        state.removing = false;
        if (!state.updating) return;
        natives.mediaSourceRemove(owner.session, state.number, start, end);
        state.updating = false;
        bufferedChanged(buffer, state);
        fire(buffer, "update");
        fire(buffer, "updateend");
      });
    }
    changeType(type) {
      const state = bufferState(this);
      if (arguments.length < 1)
        throw new TypeError("Failed to execute 'changeType' on 'SourceBuffer': 1 argument required, but only 0 " +
          "present.");
      const text = String(type);
      if (text === "")
        throw new TypeError("Failed to execute 'changeType' on 'SourceBuffer': The type provided is empty.");
      usable(this, state, "execute 'changeType'");
      notUpdating(state, "execute 'changeType'");
      if (!bufferTypeSupported(text))
        throw internal.domException("Failed to execute 'changeType' on 'SourceBuffer': The type provided ('" + text +
          "') is not supported.", "NotSupportedError");
      reopen(state.source, sourceState(state.source));
      state.type = text;
    }
  }
  for (const name of ["updatestart", "update", "updateend", "error", "abort"])
    internal.defineHandler(SourceBuffer.prototype, name);
  internal.finishInterface(SourceBuffer, "SourceBuffer");

  // ---- BufferedChangeEvent ----

  const changeData = new WeakMap();
  class BufferedChangeEvent extends Event {
    constructor(type, eventInitDict) {
      if (arguments.length < 1)
        throw new TypeError("Failed to construct 'BufferedChangeEvent': 1 argument required, but only 0 present.");
      const init = eventInitDict == null ? {} : eventInitDict;
      for (const name of ["addedRanges", "removedRanges"])
        if (init[name] !== undefined && !(init[name] instanceof global.TimeRanges))
          throw new TypeError("Failed to construct 'BufferedChangeEvent': Failed to read the '" + name +
            "' property from 'BufferedChangeEventInit': Failed to convert value to 'TimeRanges'.");
      super(type, init);
      changeData.set(this, {
        added: init.addedRanges !== undefined ? init.addedRanges : internal.makeTimeRanges([]),
        removed: init.removedRanges !== undefined ? init.removedRanges : internal.makeTimeRanges([]) });
    }
    get addedRanges() {
      const data = changeData.get(this);
      if (data === undefined) throw new TypeError("Illegal invocation");
      return data.added;
    }
    get removedRanges() {
      const data = changeData.get(this);
      if (data === undefined) throw new TypeError("Illegal invocation");
      return data.removed;
    }
  }
  internal.finishInterface(BufferedChangeEvent, "BufferedChangeEvent");

  class ManagedSourceBuffer extends SourceBuffer {
    constructor() {
      super(arguments[0]);
    }
  }
  internal.defineHandler(ManagedSourceBuffer.prototype, "bufferedchange");
  internal.finishInterface(ManagedSourceBuffer, "ManagedSourceBuffer");
})
