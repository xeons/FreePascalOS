// HTML Standard 4.8.11: the media elements (audio and video). The model
// is the standard's: the load algorithm, resource selection over the
// src attribute or source children, networkState and readyState with
// their events, play() and pause() with their promises, autoplay,
// seeking, the official playback position, ended and loop, volume,
// muted and playbackRate. The resource is played natively (a session
// of Web.Media.Elements over a media backend, libwebmedia): its player
// reports a snapshot (natives.mediaState) whenever it changed, and
// onMediaChanged turns the differences into the standard's transitions.
// Without a backend every source fails as an unsupported one does.
(function (natives, global, internal) {
  "use strict";
  const MediaElement = global.HTMLMediaElement;
  if (typeof MediaElement !== "function") return;
  const prototype = MediaElement.prototype;
  const backend = typeof natives.mediaAvailable === "function" && natives.mediaAvailable();
  const mediaData = new WeakMap();
  // Session id -> element, while a session is open.
  const sessions = new Map();

  const NETWORK_EMPTY = 0, NETWORK_IDLE = 1, NETWORK_LOADING = 2, NETWORK_NO_SOURCE = 3;
  const HAVE_NOTHING = 0, HAVE_METADATA = 1, HAVE_CURRENT_DATA = 2, HAVE_FUTURE_DATA = 3, HAVE_ENOUGH_DATA = 4;
  const MEDIA_ERR_ABORTED = 1, MEDIA_ERR_NETWORK = 2, MEDIA_ERR_DECODE = 3, MEDIA_ERR_SRC_NOT_SUPPORTED = 4;
  const TIMEUPDATE_INTERVAL = 250, PROGRESS_INTERVAL = 350;

  // ---- MediaError, TimeRanges, VideoPlaybackQuality ----

  class MediaError {
    constructor(token, code, message) {
      if (token !== internal.token) internal.illegal();
      mediaData.set(this, { code: code, message: message });
    }
    get code() { return errorState(this).code; }
    get message() { return errorState(this).message; }
  }
  function errorState(object) {
    const state = mediaData.get(object);
    if (state === undefined || !(object instanceof MediaError)) throw new TypeError("Illegal invocation");
    return state;
  }
  const errorCodes = { MEDIA_ERR_ABORTED: 1, MEDIA_ERR_NETWORK: 2, MEDIA_ERR_DECODE: 3, MEDIA_ERR_SRC_NOT_SUPPORTED: 4 };
  for (const name in errorCodes) {
    Object.defineProperty(MediaError, name, { value: errorCodes[name], enumerable: true });
    Object.defineProperty(MediaError.prototype, name, { value: errorCodes[name], enumerable: true });
  }
  internal.finishInterface(MediaError, "MediaError");

  const rangesData = new WeakMap();
  class TimeRanges {
    constructor(token, list) {
      if (token !== internal.token) internal.illegal();
      rangesData.set(this, list || []);
    }
    get length() { return rangeList(this).length / 2; }
    start(index) { return rangeAt(this, index, 0, "start"); }
    end(index) { return rangeAt(this, index, 1, "end"); }
  }
  function rangeList(object) {
    const list = rangesData.get(object);
    if (list === undefined) throw new TypeError("Illegal invocation");
    return list;
  }
  function rangeAt(object, index, part, name) {
    const list = rangeList(object);
    index = index >>> 0;
    if (index >= list.length / 2)
      throw internal.domException("Failed to execute '" + name + "' on 'TimeRanges': The index provided (" + index +
        ") is greater than or equal to the maximum bound (" + list.length / 2 + ").", "IndexSizeError");
    return list[index * 2 + part];
  }
  internal.finishInterface(TimeRanges, "TimeRanges");
  internal.makeTimeRanges = function (list) { return new TimeRanges(internal.token, list); };

  const qualityData = new WeakMap();
  class VideoPlaybackQuality {
    constructor(token, values) {
      if (token !== internal.token) internal.illegal();
      qualityData.set(this, values);
    }
    get creationTime() { return qualityData.get(this).creationTime; }
    get droppedVideoFrames() { return qualityData.get(this).dropped; }
    get totalVideoFrames() { return qualityData.get(this).total; }
    get corruptedVideoFrames() { return 0; }
  }
  internal.finishInterface(VideoPlaybackQuality, "VideoPlaybackQuality");

  // ---- the element's state ----

  function state(element) {
    if (!(element instanceof MediaElement)) throw new TypeError("Illegal invocation");
    let data = mediaData.get(element);
    if (data === undefined) {
      data = {
        networkState: NETWORK_EMPTY, readyState: HAVE_NOTHING, error: null, currentSrc: "",
        paused: true, seeking: false, seekTarget: 0, seekRequests: 0, autoplaying: true,
        volume: 1, muted: null, playbackRate: 1, defaultPlaybackRate: 1, preservesPitch: true,
        pendingPlays: [], generation: 0, session: 0, duration: NaN, videoWidth: 0, videoHeight: 0,
        position: 0, defaultStart: 0, lastTimeUpdate: 0, lastProgress: 0, loadedData: false,
        endedHandled: false, ended: false, buffered: [], seekable: [], complete: false, suspended: false,
        hasAudio: false, hasVideo: false, mode: null, candidate: null, waitingForSource: false,
        playedEnd: 0, presented: 0, dropped: 0, srcObject: null, mediaSource: null, showPoster: true
      };
      mediaData.set(element, data);
    }
    return data;
  }
  internal.mediaState = state;

  function fire(element, type) {
    internal.fire(element, new Event(type));
  }

  // A media element task (HTML 4.8.11.1): dropped when the element
  // loaded something else meanwhile.
  function queueTask(element, data, callback) {
    const generation = data.generation;
    internal.queueTask(function () {
      if (data.generation === generation) callback();
    });
  }
  function queueEvent(element, data, type) {
    queueTask(element, data, function () { fire(element, type); });
  }

  function notSupported(message) {
    return internal.domException(message || "The element has no supported sources.", "NotSupportedError");
  }
  function aborted(message) {
    return internal.domException(message, "AbortError");
  }

  function takePendingPlays(data) {
    const pending = data.pendingPlays;
    data.pendingPlays = [];
    return pending;
  }
  function rejectPendingPlays(element, data, error) {
    const pending = takePendingPlays(data);
    if (pending.length === 0) return;
    queueTask(element, data, function () {
      for (const promise of pending) promise.reject(error);
    });
  }
  function resolvePendingPlays(element, data) {
    const pending = takePendingPlays(data);
    if (pending.length === 0) return;
    queueTask(element, data, function () {
      for (const promise of pending) promise.resolve(undefined);
    });
  }

  function effectiveMuted(element, data) {
    return data.muted === null ? element.hasAttribute("muted") : data.muted;
  }

  function closeSession(data) {
    if (data.session !== 0) {
      sessions.delete(data.session);
      if (visibilityObserver !== null && data.observed) visibilityObserver.unobserve(data.observed);
      data.observed = null;
      natives.mediaClose(data.session);
      data.session = 0;
    }
    if (data.mediaSource !== null && internal.mediaSourceDetach) internal.mediaSourceDetach(data.mediaSource);
    data.mediaSource = null;
  }

  function setShowPoster(data, value) {
    data.showPoster = value;
    if (data.session !== 0) natives.mediaShowPoster(data.session, value);
  }

  function potentiallyPlaying(data) {
    return !data.paused && !data.ended && data.error === null && data.readyState >= HAVE_FUTURE_DATA;
  }

  // ---- the load algorithm and resource selection (4.8.11.5) ----

  function loadAlgorithm(element, data) {
    data.generation++;
    data.waitingForSource = false;
    if (data.networkState === NETWORK_LOADING || data.networkState === NETWORK_IDLE) fire(element, "abort");
    if (data.networkState !== NETWORK_EMPTY) {
      fire(element, "emptied");
      closeSession(data);
      data.networkState = NETWORK_EMPTY;
      data.readyState = HAVE_NOTHING;
      if (!data.paused) {
        data.paused = true;
        rejectPendingPlays(element, data, aborted("The play() request was interrupted by a new load request."));
      }
      data.seeking = false;
      const hadPosition = data.position !== 0;
      data.position = 0;
      data.defaultStart = 0;
      if (hadPosition) fire(element, "timeupdate");
      data.duration = NaN;
      data.videoWidth = 0;
      data.videoHeight = 0;
    } else {
      closeSession(data);
    }
    data.playbackRate = data.defaultPlaybackRate;
    data.error = null;
    data.autoplaying = true;
    data.loadedData = false;
    data.ended = false;
    data.endedHandled = false;
    data.buffered = [];
    data.seekable = [];
    data.complete = false;
    data.suspended = false;
    data.playedEnd = 0;
    selectResource(element, data);
  }

  function selectResource(element, data) {
    data.networkState = NETWORK_NO_SOURCE;
    data.showPoster = true;
    const generation = data.generation;
    // Await a stable state.
    Promise.resolve().then(function () {
      if (data.generation !== generation) return;
      let mode = null;
      if (data.srcObject !== null) mode = "object";
      else if (element.hasAttribute("src")) mode = "attribute";
      else if (firstSourceChild(element) !== null) mode = "children";
      if (mode === null) {
        data.networkState = NETWORK_EMPTY;
        return;
      }
      data.mode = mode;
      data.networkState = NETWORK_LOADING;
      queueEvent(element, data, "loadstart");
      if (mode === "object") {
        data.currentSrc = "";
        startObject(element, data, data.srcObject);
      } else if (mode === "attribute") {
        const value = element.getAttribute("src");
        if (value === "") {
          queueTask(element, data, function () { dedicatedFailure(element, data, "Empty src attribute"); });
          return;
        }
        const url = element.src;
        data.currentSrc = url;
        if (!startUrl(element, data, url)) {
          queueTask(element, data, function () {
            dedicatedFailure(element, data, "MEDIA_ELEMENT_ERROR: Format error");
          });
        }
      } else {
        data.candidate = null;
        tryNextSource(element, data);
      }
    });
  }

  function firstSourceChild(element) {
    for (let child = element.firstElementChild; child !== null; child = child.nextElementSibling)
      if (child.localName === "source") return child;
    return null;
  }

  function nextSourceAfter(element, current) {
    let child = current === null ? element.firstElementChild : current.nextElementSibling;
    for (; child !== null; child = child.nextElementSibling)
      if (child.localName === "source") return child;
    return null;
  }

  function sourceMatches(source) {
    const media = source.getAttribute("media");
    if (media !== null && media.trim() !== "" && typeof global.matchMedia === "function") {
      try {
        if (!global.matchMedia(media).matches) return false;
      } catch (error) {
        return false;
      }
    }
    return true;
  }

  // Children mode: the next source child that may play; its error event
  // when it may not or failed.
  function tryNextSource(element, data) {
    const generation = data.generation;
    for (;;) {
      const source = nextSourceAfter(element, data.candidate);
      if (source === null) {
        // Waiting for a new source child (4.8.11.5, step "waiting").
        data.networkState = NETWORK_NO_SOURCE;
        setShowPoster(data, true);
        data.waitingForSource = true;
        return;
      }
      data.candidate = source;
      if (!source.hasAttribute("src") || source.getAttribute("src") === "") {
        queueSourceError(source, data);
        continue;
      }
      const type = source.getAttribute("type");
      if (type !== null && type.trim() !== "" && canPlay(type) === "") {
        queueSourceError(source, data);
        continue;
      }
      if (!sourceMatches(source)) continue;
      const url = source.src;
      data.currentSrc = url;
      if (startUrl(element, data, url)) return;
      queueSourceError(source, data);
      if (data.generation !== generation) return;
    }
  }

  function queueSourceError(source, data) {
    const generation = data.generation;
    internal.queueTask(function () {
      if (data.generation === generation) fire(source, "error");
    });
  }

  function dedicatedFailure(element, data, message) {
    closeSession(data);
    data.error = new MediaError(internal.token, MEDIA_ERR_SRC_NOT_SUPPORTED, message);
    data.networkState = NETWORK_NO_SOURCE;
    setShowPoster(data, true);
    fire(element, "error");
    rejectPendingPlays(element, data, notSupported());
  }

  function openSession(element, data, id) {
    if (id < 0) return false;
    data.session = id;
    sessions.set(id, element);
    natives.mediaSetVolume(id, data.volume, effectiveMuted(element, data));
    if (data.playbackRate !== 1) natives.mediaSetRate(id, data.playbackRate);
    if (!data.showPoster) natives.mediaShowPoster(id, false);
    if (!data.paused) natives.mediaPlay(id);
    observeVisibility(element, data);
    return true;
  }

  function startUrl(element, data, url) {
    if (!backend) return false;
    if (url.startsWith("blob:") && internal.blobUrls !== undefined) {
      const object = internal.blobUrls.get(url);
      if (object === undefined) return false;
      return startObject(element, data, object);
    }
    if (element.getAttribute("preload") === "none" && data.paused && !element.hasAttribute("autoplay")) {
      // preload=none: fetching waits for play() or a seek.
      data.networkState = NETWORK_IDLE;
      data.deferredUrl = url;
      queueEvent(element, data, "suspend");
      return true;
    }
    return openSession(element, data, natives.mediaOpen(element, url));
  }

  function startDeferred(element, data) {
    if (data.deferredUrl === undefined || data.session !== 0) return;
    const url = data.deferredUrl;
    data.deferredUrl = undefined;
    data.networkState = NETWORK_LOADING;
    if (!openSession(element, data, natives.mediaOpen(element, url)))
      dedicatedFailure(element, data, "MEDIA_ELEMENT_ERROR: Format error");
  }

  function startObject(element, data, object) {
    if (!backend) return false;
    if (internal.mediaSourceAttach && internal.isMediaSource && internal.isMediaSource(object)) {
      const id = internal.mediaSourceAttach(object, element);
      if (id < 0) return false;
      data.mediaSource = object;
      return openSession(element, data, id);
    }
    if (object instanceof Blob) {
      return openSession(element, data, natives.mediaOpenBytes(element, internal.blobBytes(object)));
    }
    return false;
  }

  // A source failed before its metadata (4.8.11.5: the fetch failed or
  // the media cannot be rendered).
  function resourceFailed(element, data, message) {
    closeSession(data);
    if (data.mode === "children") {
      queueSourceError(data.candidate, data);
      tryNextSource(element, data);
    } else {
      dedicatedFailure(element, data, message);
    }
  }

  // A MediaSource's endOfStream("decode" or "network") (MSE 3.5.?):
  // before metadata the resource failed, after it a media error.
  internal.mediaFail = function (element, code, message) {
    const data = state(element);
    if (data.error !== null) return;
    if (data.readyState === HAVE_NOTHING) {
      resourceFailed(element, data, message);
      return;
    }
    data.error = new MediaError(internal.token, code, message);
    data.networkState = NETWORK_IDLE;
    fire(element, "error");
  };

  // A MediaSource's duration change (MSE 3.5.? "duration change"): the
  // element's duration now, durationchange queued.
  internal.mediaDurationChanged = function (element, duration) {
    const data = state(element);
    if (data.readyState === HAVE_NOTHING || Object.is(data.duration, duration)) return;
    data.duration = duration;
    queueEvent(element, data, "durationchange");
    if (data.position > duration) seek(element, data, duration, false);
  };

  // ---- the snapshot to the standard's transitions ----

  function readyStateChanged(element, data, newState) {
    const old = data.readyState;
    if (old === newState) return;
    data.readyState = newState;
    if (old >= HAVE_FUTURE_DATA && newState <= HAVE_CURRENT_DATA) {
      if (!data.paused && !data.ended && data.error === null) {
        fire(element, "timeupdate");
        fire(element, "waiting");
      }
      return;
    }
    if (newState >= HAVE_CURRENT_DATA && !data.loadedData) {
      data.loadedData = true;
      fire(element, "loadeddata");
    }
    if (old <= HAVE_CURRENT_DATA && newState >= HAVE_FUTURE_DATA) {
      fire(element, "canplay");
      if (!data.paused) notifyAboutPlaying(element, data);
    }
    if (newState === HAVE_ENOUGH_DATA) {
      if (data.autoplaying && data.paused && element.hasAttribute("autoplay") && autoplayAllowed(element, data)) {
        data.paused = false;
        setShowPoster(data, false);
        fire(element, "play");
        if (data.session !== 0) natives.mediaPlay(data.session);
        notifyAboutPlaying(element, data);
      }
      fire(element, "canplaythrough");
    }
  }

  // HTML "allowed to play" under the user agent's autoplay policy: muted
  // or silent media always; media with sound when the environment
  // allows it at once, else once the user activated the window or the
  // page above it (sticky activation).
  function allowedToPlay(element, data) {
    if (effectiveMuted(element, data) || data.volume === 0) return true;
    if (natives.audibleAutoplayAllowed()) return true;
    return internal.hasStickyActivation();
  }

  function autoplayAllowed(element, data) {
    return allowedToPlay(element, data);
  }

  function notifyAboutPlaying(element, data) {
    fire(element, "playing");
    resolvePendingPlays(element, data);
  }

  function sameRanges(first, second) {
    if (first.length !== second.length) return false;
    for (let index = 0; index < first.length; index++) if (first[index] !== second[index]) return false;
    return true;
  }

  function apply(element, data, snapshot) {
    if (snapshot === null) return;
    if (snapshot.error !== 0 && data.error === null) {
      if (data.readyState === HAVE_NOTHING) {
        resourceFailed(element, data, snapshot.errorMessage || "MEDIA_ELEMENT_ERROR: Format error");
        return;
      }
      data.error = new MediaError(internal.token, snapshot.error, snapshot.errorMessage);
      data.networkState = NETWORK_IDLE;
      fire(element, "error");
      return;
    }
    data.hasAudio = snapshot.hasAudio;
    data.hasVideo = snapshot.hasVideo;
    data.presented = snapshot.presented;
    data.dropped = snapshot.dropped;
    const bufferedGrew = snapshot.buffered.length > 0 &&
      (data.buffered.length === 0 || snapshot.buffered[snapshot.buffered.length - 1] > data.buffered[data.buffered.length - 1]);
    if (!sameRanges(data.buffered, snapshot.buffered)) data.buffered = snapshot.buffered;
    if (!sameRanges(data.seekable, snapshot.seekable)) data.seekable = snapshot.seekable;
    if (data.readyState === HAVE_NOTHING) {
      if (snapshot.readyState < HAVE_METADATA) return;
      data.duration = snapshot.duration;
      data.videoWidth = snapshot.videoWidth;
      data.videoHeight = snapshot.videoHeight;
      data.readyState = HAVE_METADATA;
      fire(element, "durationchange");
      if (element instanceof global.HTMLVideoElement && (data.videoWidth > 0 || data.videoHeight > 0))
        fire(element, "resize");
      fire(element, "loadedmetadata");
      if (data.generation !== data.generationAtApply) return;
      if (data.defaultStart > 0) {
        const start = data.defaultStart;
        data.defaultStart = 0;
        seek(element, data, start, false);
      }
    } else {
      if (!Object.is(snapshot.duration, data.duration) && !(isNaN(snapshot.duration) && isNaN(data.duration))) {
        data.duration = snapshot.duration;
        fire(element, "durationchange");
      }
      if (snapshot.videoWidth !== data.videoWidth || snapshot.videoHeight !== data.videoHeight) {
        data.videoWidth = snapshot.videoWidth;
        data.videoHeight = snapshot.videoHeight;
        if (element instanceof global.HTMLVideoElement) fire(element, "resize");
      }
    }
    if (data.generation !== data.generationAtApply) return;
    // The data at the new position comes before seeked.
    const seekDone = data.seeking && snapshot.seeksDone >= data.seekRequests && !snapshot.seeking;
    let ready = snapshot.readyState;
    if (data.seeking && !seekDone && ready > HAVE_METADATA) ready = HAVE_METADATA;
    readyStateChanged(element, data, ready);
    if (data.generation !== data.generationAtApply) return;
    // A seek done.
    if (seekDone && data.seeking) {
      data.seeking = false;
      data.position = snapshot.position;
      data.lastTimeUpdate = Date.now();
      fire(element, "timeupdate");
      fire(element, "seeked");
      if (data.generation !== data.generationAtApply) return;
    }
    // The playback position moves on while playing.
    if (!data.seeking && !data.paused && snapshot.position !== data.position && !data.ended) {
      data.position = snapshot.position;
      if (data.position > data.playedEnd) data.playedEnd = data.position;
      const now = Date.now();
      if (now - data.lastTimeUpdate >= TIMEUPDATE_INTERVAL) {
        data.lastTimeUpdate = now;
        fire(element, "timeupdate");
        if (data.generation !== data.generationAtApply) return;
      }
    }
    // The end, going forwards.
    if (snapshot.ended && !data.seeking && !data.endedHandled && data.playbackRate >= 0) {
      data.endedHandled = true;
      if (element.hasAttribute("loop")) {
        seek(element, data, 0, false);
      } else {
        data.ended = true;
        if (!isNaN(data.duration) && isFinite(data.duration)) data.position = data.duration;
        else data.position = snapshot.position;
        data.playedEnd = data.position;
        fire(element, "timeupdate");
        if (!data.paused) {
          data.paused = true;
          fire(element, "pause");
          rejectPendingPlays(element, data, aborted("The play() request was interrupted because the media ended."));
          if (data.session !== 0) natives.mediaPause(data.session);
        }
        fire(element, "ended");
      }
      if (data.generation !== data.generationAtApply) return;
    }
    // Fetching.
    const now = Date.now();
    if (bufferedGrew && now - data.lastProgress >= PROGRESS_INTERVAL && data.networkState === NETWORK_LOADING) {
      data.lastProgress = now;
      fire(element, "progress");
    }
    if (snapshot.complete && data.networkState === NETWORK_LOADING && !data.suspended) {
      data.suspended = true;
      data.networkState = NETWORK_IDLE;
      fire(element, "progress");
      fire(element, "suspend");
    }
    if (internal.mediaControlsUpdate) internal.mediaControlsUpdate(element, data);
  }

  natives.onMediaChanged = function (id) {
    const element = sessions.get(id);
    if (element === undefined) return;
    const data = state(element);
    if (data.session !== id) return;
    data.generationAtApply = data.generation;
    apply(element, data, natives.mediaState(id));
  };

  // ---- DOM changes (Web.Media.Mutations) ----

  natives.onMediaMutation = function (element, kind) {
    if (!(element instanceof MediaElement)) return;
    const data = state(element);
    if (kind === "src") {
      loadAlgorithm(element, data);
    } else if (kind === "connected") {
      if (data.networkState === NETWORK_EMPTY) selectResource(element, data);
    } else if (kind === "source") {
      if (data.networkState === NETWORK_EMPTY) selectResource(element, data);
      else if (data.waitingForSource) {
        data.waitingForSource = false;
        data.networkState = NETWORK_LOADING;
        tryNextSource(element, data);
      }
    } else if (kind === "disconnected") {
      if (!element.isConnected) internalPause(element, data);
    }
  };

  // ---- visibility: pictures of hidden or off-screen videos ----

  let visibilityObserver = null;
  function observeVisibility(element, data) {
    if (!(element instanceof global.HTMLVideoElement)) return;
    if (visibilityObserver === null && typeof global.IntersectionObserver === "function") {
      visibilityObserver = new global.IntersectionObserver(function (entries) {
        for (const entry of entries) {
          const target = entry.target;
          const targetData = mediaData.get(target);
          if (targetData === undefined || targetData.session === 0) continue;
          targetData.intersecting = entry.isIntersecting;
          updateVisible(target, targetData);
        }
      });
    }
    if (visibilityObserver !== null) {
      data.observed = element;
      data.intersecting = true;
      visibilityObserver.observe(element);
    }
    updateVisible(element, data);
  }
  function updateVisible(element, data) {
    const shown = global.document === undefined || global.document.visibilityState !== "hidden";
    const visible = shown && data.intersecting !== false;
    if (data.visible === visible) return;
    data.visible = visible;
    natives.mediaSetVisible(data.session, visible);
  }
  if (global.document !== undefined) {
    global.document.addEventListener("visibilitychange", function () {
      for (const [id, element] of sessions) updateVisible(element, state(element));
    });
  }

  // ---- playing, pausing, seeking ----

  function internalPlay(element, data) {
    if (data.networkState === NETWORK_EMPTY) selectResource(element, data);
    else if (data.deferredUrl !== undefined) startDeferred(element, data);
    if (data.ended && data.playbackRate >= 0) {
      data.ended = false;
      seek(element, data, 0, false);
    }
    if (data.paused) {
      data.paused = false;
      setShowPoster(data, false);
      queueEvent(element, data, "play");
      if (data.readyState <= HAVE_CURRENT_DATA) queueEvent(element, data, "waiting");
      else queueTask(element, data, function () { notifyAboutPlaying(element, data); });
    } else if (data.readyState >= HAVE_FUTURE_DATA) {
      resolvePendingPlays(element, data);
    }
    data.autoplaying = false;
    if (data.session !== 0) natives.mediaPlay(data.session);
    if (internal.mediaControlsUpdate) internal.mediaControlsUpdate(element, data);
  }

  function internalPause(element, data) {
    if (data.networkState === NETWORK_EMPTY) selectResource(element, data);
    data.autoplaying = false;
    if (!data.paused) {
      data.paused = true;
      const pending = takePendingPlays(data);
      queueTask(element, data, function () {
        fire(element, "timeupdate");
        fire(element, "pause");
        for (const promise of pending)
          promise.reject(aborted("The play() request was interrupted by a call to pause()."));
      });
      if (data.session !== 0) natives.mediaPause(data.session);
      data.position = currentPosition(data);
    }
    if (internal.mediaControlsUpdate) internal.mediaControlsUpdate(element, data);
  }

  function currentPosition(data) {
    if (data.seeking) return data.seekTarget;
    if (data.readyState === HAVE_NOTHING) return data.defaultStart;
    return data.position;
  }

  function seekableRangeFor(data, time) {
    const list = data.seekable;
    if (list.length === 0) return time;
    let best = null, bestDistance = Infinity;
    for (let index = 0; index < list.length; index += 2) {
      if (time >= list[index] && time <= list[index + 1]) return time;
      const candidate = time < list[index] ? list[index] : list[index + 1];
      const distance = Math.abs(candidate - time);
      if (distance < bestDistance) {
        bestDistance = distance;
        best = candidate;
      }
    }
    return best === null ? time : best;
  }

  function seek(element, data, time, fast) {
    if (data.readyState === HAVE_NOTHING) {
      data.defaultStart = time;
      return;
    }
    if (data.deferredUrl !== undefined) startDeferred(element, data);
    setShowPoster(data, false);
    if (isFinite(data.duration) && time > data.duration) time = data.duration;
    if (time < 0) time = 0;
    time = seekableRangeFor(data, time);
    data.seeking = true;
    data.seekTarget = time;
    data.position = time;
    data.ended = false;
    data.endedHandled = false;
    data.seekRequests++;
    queueEvent(element, data, "seeking");
    if (data.session !== 0) natives.mediaSeek(data.session, time, !!fast);
    if (internal.mediaControlsUpdate) internal.mediaControlsUpdate(element, data);
  }
  internal.mediaSeek = function (element, time) { seek(element, state(element), time, false); };
  internal.mediaPlay = function (element) {
    element.play().catch(function () {});
  };
  internal.mediaPause = function (element) { internalPause(element, state(element)); };

  // ---- the IDL members ----

  function canPlay(type) {
    if (!backend) return "";
    return natives.mediaCanPlayType(String(type));
  }

  const members = {
    load() {
      loadAlgorithm(this, state(this));
    },
    play() {
      const data = state(this);
      if (data.error !== null && data.error.code === MEDIA_ERR_SRC_NOT_SUPPORTED)
        return Promise.reject(notSupported());
      if (!allowedToPlay(this, data))
        return Promise.reject(internal.domException("play() with sound needs the user to interact with the " +
          "page first.", "NotAllowedError"));
      const element = this;
      return new Promise(function (resolve, reject) {
        data.pendingPlays.push({ resolve: resolve, reject: reject });
        internalPlay(element, data);
      });
    },
    pause() {
      internalPause(this, state(this));
    },
    canPlayType(type) {
      state(this);
      return canPlay(type);
    },
    fastSeek(time) {
      const data = state(this);
      seek(this, data, Number(time), true);
    },
    addTextTrack(kind, label, language) {
      throw internal.domException("Text tracks are not supported.", "NotSupportedError");
    }
  };
  for (const name in members) internal.define(prototype, name, members[name]);

  function accessor(target, name, getter, setter) {
    Object.defineProperty(target, name, { get: getter, set: setter, enumerable: true, configurable: true });
  }
  accessor(prototype, "error", function () { return state(this).error; });
  accessor(prototype, "networkState", function () { return state(this).networkState; });
  accessor(prototype, "readyState", function () { return state(this).readyState; });
  accessor(prototype, "currentSrc", function () { return state(this).currentSrc; });
  accessor(prototype, "seeking", function () { return state(this).seeking; });
  accessor(prototype, "paused", function () { return state(this).paused; });
  accessor(prototype, "ended", function () {
    const data = state(this);
    return data.ended && !this.hasAttribute("loop");
  });
  accessor(prototype, "duration", function () { return state(this).duration; });
  accessor(prototype, "currentTime", function () { return currentPosition(state(this)); }, function (value) {
    const data = state(this);
    const time = Number(value);
    if (!Number.isFinite(time))
      throw new TypeError("Failed to set the 'currentTime' property on 'HTMLMediaElement': The provided double " +
        "value is non-finite.");
    seek(this, data, time, false);
  });
  accessor(prototype, "buffered", function () {
    const data = state(this);
    // A MediaSource's buffered ranges are what was appended, now.
    if (data.mediaSource !== null && internal.mediaSourceBuffered)
      return new TimeRanges(internal.token, internal.mediaSourceBuffered(data.mediaSource));
    return new TimeRanges(internal.token, data.buffered.slice());
  });
  accessor(prototype, "played", function () {
    const data = state(this);
    return new TimeRanges(internal.token, data.playedEnd > 0 ? [0, data.playedEnd] : []);
  });
  accessor(prototype, "seekable", function () {
    const data = state(this);
    if (data.mediaSource !== null && internal.mediaSourceSeekable)
      return new TimeRanges(internal.token, internal.mediaSourceSeekable(data.mediaSource, data.duration));
    return new TimeRanges(internal.token, data.seekable.slice());
  });
  accessor(prototype, "volume", function () { return state(this).volume; }, function (value) {
    const data = state(this);
    const volume = Number(value);
    if (!Number.isFinite(volume))
      throw new TypeError("Failed to set the 'volume' property on 'HTMLMediaElement': The provided double value " +
        "is non-finite.");
    if (volume < 0 || volume > 1)
      throw internal.domException("Failed to set the 'volume' property on 'HTMLMediaElement': The volume " +
        "provided (" + volume + ") is outside the range [0, 1].", "IndexSizeError");
    if (data.volume === volume) return;
    data.volume = volume;
    if (data.session !== 0) natives.mediaSetVolume(data.session, volume, effectiveMuted(this, data));
    queueEvent(this, data, "volumechange");
    if (internal.mediaControlsUpdate) internal.mediaControlsUpdate(this, data);
  });
  accessor(prototype, "muted", function () {
    return effectiveMuted(this, state(this));
  }, function (value) {
    const data = state(this);
    const muted = !!value;
    const old = effectiveMuted(this, data);
    data.muted = muted;
    if (old === muted) return;
    if (data.session !== 0) natives.mediaSetVolume(data.session, data.volume, muted);
    queueEvent(this, data, "volumechange");
    if (internal.mediaControlsUpdate) internal.mediaControlsUpdate(this, data);
  });
  accessor(prototype, "playbackRate", function () { return state(this).playbackRate; }, function (value) {
    const data = state(this);
    const rate = Number(value);
    if (!Number.isFinite(rate))
      throw new TypeError("Failed to set the 'playbackRate' property on 'HTMLMediaElement': The provided double " +
        "value is non-finite.");
    if (data.playbackRate === rate) return;
    data.playbackRate = rate;
    if (data.session !== 0) natives.mediaSetRate(data.session, rate);
    queueEvent(this, data, "ratechange");
  });
  accessor(prototype, "defaultPlaybackRate", function () { return state(this).defaultPlaybackRate; }, function (value) {
    const data = state(this);
    const rate = Number(value);
    if (!Number.isFinite(rate))
      throw new TypeError("Failed to set the 'defaultPlaybackRate' property on 'HTMLMediaElement': The provided " +
        "double value is non-finite.");
    if (data.defaultPlaybackRate === rate) return;
    data.defaultPlaybackRate = rate;
    queueEvent(this, data, "ratechange");
  });
  accessor(prototype, "preservesPitch", function () { return state(this).preservesPitch; }, function (value) {
    state(this).preservesPitch = !!value;
  });
  accessor(prototype, "srcObject", function () { return state(this).srcObject; }, function (value) {
    const data = state(this);
    data.srcObject = value === undefined ? null : value;
    loadAlgorithm(this, data);
  });

  // HTML 4.8.11.2: a video's intrinsic size, 0 x 0 without metadata.
  const VideoElement = global.HTMLVideoElement;
  if (typeof VideoElement === "function") {
    accessor(VideoElement.prototype, "videoWidth", function () {
      if (!(this instanceof VideoElement)) throw new TypeError("Illegal invocation");
      const data = state(this);
      return data.readyState === HAVE_NOTHING ? 0 : data.videoWidth;
    });
    accessor(VideoElement.prototype, "videoHeight", function () {
      if (!(this instanceof VideoElement)) throw new TypeError("Illegal invocation");
      const data = state(this);
      return data.readyState === HAVE_NOTHING ? 0 : data.videoHeight;
    });
    internal.define(VideoElement.prototype, "getVideoPlaybackQuality", function getVideoPlaybackQuality() {
      if (!(this instanceof VideoElement)) throw new TypeError("Illegal invocation");
      const data = state(this);
      return new VideoPlaybackQuality(internal.token, {
        creationTime: global.performance !== undefined ? global.performance.now() : 0,
        dropped: data.dropped, total: data.presented + data.dropped
      });
    });
  }

  const constants = { NETWORK_EMPTY: NETWORK_EMPTY, NETWORK_IDLE: NETWORK_IDLE, NETWORK_LOADING: NETWORK_LOADING,
    NETWORK_NO_SOURCE: NETWORK_NO_SOURCE, HAVE_NOTHING: HAVE_NOTHING, HAVE_METADATA: HAVE_METADATA,
    HAVE_CURRENT_DATA: HAVE_CURRENT_DATA, HAVE_FUTURE_DATA: HAVE_FUTURE_DATA, HAVE_ENOUGH_DATA: HAVE_ENOUGH_DATA };
  for (const name in constants) {
    Object.defineProperty(MediaElement, name, { value: constants[name], enumerable: true });
    Object.defineProperty(prototype, name, { value: constants[name], enumerable: true });
  }
})
