// Media Session API: navigator.mediaSession (MediaSession: metadata,
// playbackState, setActionHandler, setPositionState, setMicrophoneActive,
// setCameraActive, setScreenshareActive), MediaMetadata and
// ChapterInformation. Each change goes to the host's media controls
// (natives.mediaSessionChanged; the browser shows the active tab's
// session as its taskbar button's previous, play/pause and next
// buttons), and their presses come back as actions
// (natives.onMediaSessionAction) that run the page's handlers.
(function (natives, global, internal) {
  "use strict";
  const token = internal.token;
  const playbackStates = ["none", "paused", "playing"];
  const actions = ["play", "pause", "seekbackward", "seekforward", "previoustrack", "nexttrack", "skipad", "stop",
    "seekto", "togglemicrophone", "togglecamera", "togglescreenshare", "hangup", "previousslide", "nextslide",
    "enterpictureinpicture", "voiceactivity"];

  function enumValue(value, list, typeName, method) {
    const text = String(value);
    if (list.indexOf(text) < 0)
      throw new TypeError("Failed to execute '" + method + "' on 'MediaSession': The provided value '" + text +
        "' is not a valid enum value of type " + typeName + ".");
    return text;
  }
  function dictionary(value, what) {
    if (value === undefined || value === null) return {};
    if (typeof value !== "object" && typeof value !== "function") throw new TypeError(what + " is not an object.");
    return value;
  }
  function sequence(value, what) {
    if (value === undefined) return [];
    if (value === null || typeof value !== "object" || typeof value[Symbol.iterator] !== "function")
      throw new TypeError(what + " is not iterable.");
    return Array.from(value);
  }

  // MediaImage: src resolved against the document's URL (a bad URL is a
  // TypeError), sizes and type as given.
  function convertImages(value) {
    return Object.freeze(sequence(value, "artwork").map(function (item) {
      const image = dictionary(item, "A MediaImage");
      if (image.src === undefined) throw new TypeError("member src is required in MediaImage.");
      const sizes = image.sizes === undefined ? "" : String(image.sizes);
      const src = String(image.src);
      const type = image.type === undefined ? "" : String(image.type);
      let resolved;
      try {
        resolved = new URL(src, global.document ? global.document.baseURI : undefined).href;
      } catch (error) {
        throw new TypeError("Failed to construct 'MediaMetadata': '" + src + "' is not a valid URL.");
      }
      return Object.freeze({ src: resolved, sizes: sizes, type: type });
    }));
  }

  const chapterData = new WeakMap();
  class ChapterInformation {
    constructor() { internal.illegal(); }
    get title() { return chapter(this).title; }
    get startTime() { return chapter(this).startTime; }
    get artwork() { return chapter(this).artwork; }
  }
  function chapter(object) {
    const record = chapterData.get(object);
    if (record === undefined) throw new TypeError("Illegal invocation");
    return record;
  }
  internal.finishInterface(ChapterInformation, "ChapterInformation");

  const metadataData = new WeakMap();
  class MediaMetadata {
    constructor() {
      const init = arguments[0];
      if (init !== undefined && init !== null && typeof init !== "object" && typeof init !== "function")
        throw new TypeError("Failed to construct 'MediaMetadata': The provided value is not of type " +
          "'MediaMetadataInit'.");
      const settings = dictionary(init, "The init");
      const album = settings.album === undefined ? "" : String(settings.album);
      const artwork = convertImages(settings.artwork);
      const artist = settings.artist === undefined ? "" : String(settings.artist);
      const chapters = sequence(settings.chapterInfo, "chapterInfo").map(function (item) {
        const value = dictionary(item, "A ChapterInformationInit");
        const information = Object.create(ChapterInformation.prototype);
        const startTime = value.startTime === undefined ? 0 : Number(value.startTime);
        if (!Number.isFinite(startTime)) throw new TypeError("startTime is not a finite number.");
        chapterData.set(information, { title: value.title === undefined ? "" : String(value.title),
          startTime: startTime, artwork: convertImages(value.artwork) });
        return Object.freeze(information);
      });
      const title = settings.title === undefined ? "" : String(settings.title);
      metadataData.set(this, { title: title, artist: artist, album: album, artwork: artwork,
        chapterInfo: Object.freeze(chapters) });
    }
    get title() { return metadata(this).title; }
    set title(value) { metadata(this).title = String(value); changed(this); }
    get artist() { return metadata(this).artist; }
    set artist(value) { metadata(this).artist = String(value); changed(this); }
    get album() { return metadata(this).album; }
    set album(value) { metadata(this).album = String(value); changed(this); }
    get artwork() { return metadata(this).artwork; }
    set artwork(value) { metadata(this).artwork = convertImages(value); changed(this); }
    get chapterInfo() { return metadata(this).chapterInfo; }
  }
  function metadata(object) {
    const record = metadataData.get(object);
    if (record === undefined) throw new TypeError("Illegal invocation");
    return record;
  }
  internal.finishInterface(MediaMetadata, "MediaMetadata");

  // The session (one per window).
  const state = { metadata: null, playbackState: "none", handlers: new Map(), position: null };
  function changed(source) {
    if (source !== undefined && source !== state.metadata) return;
    if (typeof natives.mediaSessionChanged !== "function") return;
    const record = state.metadata === null ? null : metadataData.get(state.metadata);
    const position = state.position;
    const lines = [state.playbackState, record === null ? "" : record.title, record === null ? "" : record.artist,
      record === null ? "" : record.album, Array.from(state.handlers.keys()).join(","),
      position === null ? "" : String(position.duration), position === null ? "" : String(position.position),
      position === null ? "" : String(position.playbackRate)];
    natives.mediaSessionChanged(lines.map(function (line) { return line.replace(/[\r\n]/g, " "); }).join("\n"));
  }

  class MediaSession {
    constructor() {
      if (arguments[0] !== token) internal.illegal();
    }
    get metadata() { check(this); return state.metadata; }
    set metadata(value) {
      check(this);
      if (value !== null && !metadataData.has(value))
        throw new TypeError("Failed to set the 'metadata' property on 'MediaSession': The provided value is not " +
          "of type 'MediaMetadata'.");
      state.metadata = value;
      changed();
    }
    get playbackState() { check(this); return state.playbackState; }
    set playbackState(value) {
      check(this);
      const text = String(value);
      if (playbackStates.indexOf(text) < 0) return;
      state.playbackState = text;
      changed();
    }
    setActionHandler(action, handler) {
      check(this);
      if (arguments.length < 2)
        throw new TypeError("Failed to execute 'setActionHandler' on 'MediaSession': 2 arguments required.");
      const name = enumValue(action, actions, "MediaSessionAction", "setActionHandler");
      if (handler !== null && typeof handler !== "function")
        throw new TypeError("Failed to execute 'setActionHandler' on 'MediaSession': The callback provided as " +
          "parameter 2 is not a function.");
      if (handler === null) state.handlers.delete(name);
      else state.handlers.set(name, handler);
      changed();
    }
    setPositionState() {
      check(this);
      const value = dictionary(arguments[0], "The position state");
      const duration = value.duration === undefined ? undefined : Number(value.duration);
      const playbackRate = value.playbackRate === undefined ? undefined : Number(value.playbackRate);
      const position = value.position === undefined ? undefined : Number(value.position);
      const method = "Failed to execute 'setPositionState' on 'MediaSession': ";
      if (Number.isNaN(duration)) throw new TypeError(method + "The duration is not a number.");
      if (playbackRate !== undefined && !Number.isFinite(playbackRate))
        throw new TypeError(method + "The playback rate is not a finite number.");
      if (position !== undefined && !Number.isFinite(position))
        throw new TypeError(method + "The position is not a finite number.");
      if (duration === undefined && playbackRate === undefined && position === undefined) {
        state.position = null;
        changed();
        return;
      }
      if (duration === undefined) throw new TypeError(method + "The duration must be provided.");
      if (duration < 0) throw new TypeError(method + "The duration must be non-negative.");
      const at = position === undefined ? 0 : position;
      if (at < 0 || at > duration) throw new TypeError(method + "The position must be between 0 and the duration.");
      const rate = playbackRate === undefined ? 1 : playbackRate;
      if (rate === 0) throw new TypeError(method + "The playback rate must not be zero.");
      state.position = { duration: duration, position: at, playbackRate: rate };
      changed();
    }
    setMicrophoneActive(active) {
      return deviceActive(this, arguments.length, "setMicrophoneActive");
    }
    setCameraActive(active) {
      return deviceActive(this, arguments.length, "setCameraActive");
    }
    setScreenshareActive(active) {
      return deviceActive(this, arguments.length, "setScreenshareActive");
    }
  }
  // Nothing here captures the camera, microphone or screen: the promise
  // just settles (failures reject, as for any promise operation).
  function deviceActive(object, count, method) {
    try {
      check(object);
      if (count < 1)
        throw new TypeError("Failed to execute '" + method + "' on 'MediaSession': 1 argument required.");
      return Promise.resolve(undefined);
    } catch (error) {
      return Promise.reject(error);
    }
  }
  let session = null;
  function check(object) {
    if (object !== session || session === null) throw new TypeError("Illegal invocation");
  }
  internal.finishInterface(MediaSession, "MediaSession");

  // The host's controls: run the handler, with the action's details.
  natives.onMediaSessionAction = function (action) {
    const handler = state.handlers.get(String(action));
    if (handler === undefined) return;
    try {
      handler.call(undefined, { action: String(action) });
    } catch (error) {
      natives.reportError(error);
    }
  };

  const NavigatorPrototype = global.Navigator === undefined ? null : global.Navigator.prototype;
  if (NavigatorPrototype !== null)
    Object.defineProperty(NavigatorPrototype, "mediaSession", {
      get: function () {
        if (this === null || typeof this !== "object" || this === NavigatorPrototype)
          throw new TypeError("Illegal invocation");
        if (session === null) session = new MediaSession(token);
        return session;
      },
      configurable: true,
      enumerable: true
    });
})
