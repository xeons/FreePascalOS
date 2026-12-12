// Media Capabilities: navigator.mediaCapabilities (MediaCapabilities:
// decodingInfo and encodingInfo). A configuration is checked as the
// specification asks (its type, an audio or video part, MIME types
// naming one codec of the right kind, framerates, the HDR enums), then
// answered from the media backend's own decoders: a "file" from what
// canPlayType says, a "media-source" from MediaSource.isTypeSupported;
// "webrtc" and every encoding are unsupported (there are no encoders).
// Decoding is in software: smooth up to 1080p at 60 frames a second,
// never power efficient.
(function (natives, global, internal) {
  "use strict";
  const token = internal.token;
  const decodingTypes = ["file", "media-source", "webrtc"];
  const encodingTypes = ["record", "webrtc", "transmission"];
  const hdrMetadataTypes = ["smpteSt2086", "smpteSt2094-10", "smpteSt2094-40"];
  const colorGamuts = ["srgb", "p3", "rec2020"];
  const transferFunctions = ["srgb", "pq", "hlg"];
  const smoothPixelRate = 1920 * 1080 * 60;

  // The codecs of a kind (by their names' first part).
  const videoCodecs = ["vp8", "vp9", "vp08", "vp09", "av01", "avc1", "avc3", "hev1", "hvc1", "theora", "dvh1",
    "dvhe", "mp4v"];
  const audioCodecs = ["opus", "vorbis", "flac", "mp3", "mp4a", "aac", "alac", "pcm", "ulaw", "alaw", "1", "ac-3",
    "ec-3", "mhm1"];
  // Containers that hold one audio codec, so need no codecs parameter.
  const singleCodecAudio = ["audio/mp3", "audio/mpeg", "audio/flac", "audio/x-flac", "audio/wav", "audio/wave",
    "audio/x-wav", "audio/aac"];

  function codecKind(codec) {
    const name = codec.toLowerCase().split(".")[0];
    if (videoCodecs.indexOf(name) >= 0) return "video";
    if (audioCodecs.indexOf(name) >= 0) return "audio";
    return "unknown";
  }

  function fail(method, message) {
    throw new TypeError("Failed to execute '" + method + "' on 'MediaCapabilities': " + message);
  }

  // A valid audio or video MIME type (Media Capabilities 2.1.4, 2.1.5).
  function checkContentType(method, contentType, kind) {
    const text = String(contentType);
    const parts = text.split(";");
    const essence = parts[0].trim().toLowerCase();
    const slash = essence.indexOf("/");
    if (slash <= 0 || slash === essence.length - 1 || !/^[!#$%&'*+.^_`|~0-9a-z-]+\/[!#$%&'*+.^_`|~0-9a-z-]+$/.test(essence))
      fail(method, "'" + text + "' is not a valid MIME type.");
    const topLevel = essence.slice(0, slash);
    if (topLevel !== kind && essence !== "application/ogg")
      fail(method, "'" + text + "' is not of type " + kind + ".");
    const parameters = parts.slice(1).filter(function (part) { return part.trim() !== ""; });
    if (parameters.length > 1) fail(method, "'" + text + "' has more than one parameter.");
    if (parameters.length === 0) {
      if (kind === "audio" && singleCodecAudio.indexOf(essence) >= 0) return;
      fail(method, "'" + text + "' does not name a single codec.");
    }
    const parameter = parameters[0];
    const equals = parameter.indexOf("=");
    if (equals < 0 || parameter.slice(0, equals).trim().toLowerCase() !== "codecs")
      fail(method, "'" + text + "' has a parameter that is not codecs.");
    const codecs = parameter.slice(equals + 1).trim().replace(/^"|"$/g, "").split(",")
      .map(function (codec) { return codec.trim(); }).filter(function (codec) { return codec !== ""; });
    if (codecs.length !== 1) fail(method, "'" + text + "' does not name a single codec.");
    const found = codecKind(codecs[0]);
    if (found !== "unknown" && found !== kind) fail(method, "'" + text + "' names a codec that is not " + kind + ".");
  }

  function checkEnum(method, value, list, name) {
    if (value === undefined) return;
    if (list.indexOf(String(value)) < 0) fail(method, "The provided value '" + String(value) + "' is not a valid " +
      "enum value of type " + name + ".");
  }

  function checkVideo(method, video) {
    if (video === null || typeof video !== "object") fail(method, "video is not a VideoConfiguration.");
    for (const member of ["contentType", "width", "height", "bitrate", "framerate"])
      if (video[member] === undefined) fail(method, "member " + member + " is required in VideoConfiguration.");
    const framerate = Number(video.framerate);
    if (!isFinite(framerate)) fail(method, "The framerate is not a finite number.");
    if (!(framerate > 0)) fail(method, "The framerate must be greater than 0.");
    checkContentType(method, video.contentType, "video");
    checkEnum(method, video.hdrMetadataType, hdrMetadataTypes, "HdrMetadataType");
    checkEnum(method, video.colorGamut, colorGamuts, "ColorGamut");
    checkEnum(method, video.transferFunction, transferFunctions, "TransferFunction");
  }

  function checkAudio(method, audio) {
    if (audio === null || typeof audio !== "object") fail(method, "audio is not an AudioConfiguration.");
    if (audio.contentType === undefined) fail(method, "member contentType is required in AudioConfiguration.");
    checkContentType(method, audio.contentType, "audio");
  }

  function checkConfiguration(method, configuration, types) {
    if (configuration === null || typeof configuration !== "object")
      fail(method, "The configuration is not a MediaConfiguration.");
    if (configuration.type === undefined) fail(method, "member type is required.");
    checkEnum(method, configuration.type, types, method === "decodingInfo" ? "MediaDecodingType" :
      "MediaEncodingType");
    if (configuration.video === undefined && configuration.audio === undefined)
      fail(method, "The configuration has neither audio nor video.");
    if (configuration.video !== undefined) checkVideo(method, configuration.video);
    if (configuration.audio !== undefined) checkAudio(method, configuration.audio);
  }

  function decodable(type, contentType) {
    const text = String(contentType);
    if (type === "file")
      return typeof natives.mediaCanPlayType === "function" && natives.mediaCanPlayType(text) !== "";
    if (type === "media-source")
      return typeof natives.mediaSourceTypeSupported === "function" && natives.mediaSourceTypeSupported(text);
    return false;
  }

  function copyConfiguration(configuration) {
    const copy = { type: String(configuration.type) };
    if (configuration.video !== undefined) copy.video = Object.assign({}, configuration.video);
    if (configuration.audio !== undefined) copy.audio = Object.assign({}, configuration.audio);
    if (configuration.keySystemConfiguration !== undefined)
      copy.keySystemConfiguration = configuration.keySystemConfiguration;
    return copy;
  }

  class MediaCapabilities {
    constructor(key) {
      if (key !== token) internal.illegal();
    }
    decodingInfo(configuration) {
      try {
        if (!(this instanceof MediaCapabilities)) throw new TypeError("Illegal invocation");
        if (arguments.length < 1) fail("decodingInfo", "1 argument required.");
        checkConfiguration("decodingInfo", configuration, decodingTypes);
      } catch (error) {
        return Promise.reject(error);
      }
      const type = String(configuration.type);
      let supported = true;
      if (configuration.video !== undefined) supported = supported && decodable(type, configuration.video.contentType);
      if (configuration.audio !== undefined) supported = supported && decodable(type, configuration.audio.contentType);
      if (configuration.keySystemConfiguration !== undefined) supported = false;
      let smooth = supported;
      if (supported && configuration.video !== undefined)
        smooth = Number(configuration.video.width) * Number(configuration.video.height) *
          Number(configuration.video.framerate) <= smoothPixelRate;
      return Promise.resolve({ supported: supported, smooth: smooth, powerEfficient: false, keySystemAccess: null,
        configuration: copyConfiguration(configuration) });
    }
    encodingInfo(configuration) {
      try {
        if (!(this instanceof MediaCapabilities)) throw new TypeError("Illegal invocation");
        if (arguments.length < 1) fail("encodingInfo", "1 argument required.");
        checkConfiguration("encodingInfo", configuration, encodingTypes);
      } catch (error) {
        return Promise.reject(error);
      }
      return Promise.resolve({ supported: false, smooth: false, powerEfficient: false,
        configuration: copyConfiguration(configuration) });
    }
  }
  internal.finishInterface(MediaCapabilities, "MediaCapabilities");

  let capabilities = null;
  const holder = { get mediaCapabilities() {
    if (capabilities === null) capabilities = new MediaCapabilities(token);
    return capabilities;
  } };
  const descriptor = Object.getOwnPropertyDescriptor(holder, "mediaCapabilities");
  descriptor.enumerable = true;
  Object.defineProperty(global.Navigator.prototype, "mediaCapabilities", descriptor);
})
