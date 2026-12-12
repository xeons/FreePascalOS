// Media Capabilities: configurations checked, answers from the media
// backend (none in the test bed: nothing is supported).
var capabilities = navigator.mediaCapabilities;
check("navigator.mediaCapabilities", capabilities instanceof MediaCapabilities &&
  navigator.mediaCapabilities === capabilities);
var video = { contentType: 'video/webm; codecs="vp09.00.10.08"', width: 800, height: 600, bitrate: 3000, framerate: 24 };
var outcomes = {};
function note(name, promise) {
  promise.then(function (info) { outcomes[name] = info; }, function (error) { outcomes[name] = error.name; });
}
note("valid", capabilities.decodingInfo({ type: "file", video: video, audio: { contentType: 'audio/webm; codecs="opus"' } }));
note("noType", capabilities.decodingInfo({ video: video }));
note("noParts", capabilities.decodingInfo({ type: "file" }));
note("badFramerate", capabilities.decodingInfo({ type: "file", video: Object.assign({}, video, { framerate: 0 }) }));
note("twoCodecs", capabilities.decodingInfo({ type: "file",
  video: Object.assign({}, video, { contentType: 'video/webm; codecs="vp8, vp9"' }) }));
note("audioCodecInVideo", capabilities.decodingInfo({ type: "file",
  video: Object.assign({}, video, { contentType: 'video/webm; codecs="opus"' }) }));
note("noCodec", capabilities.decodingInfo({ type: "file", video: Object.assign({}, video, { contentType: "video/webm" }) }));
note("mp3", capabilities.decodingInfo({ type: "file", audio: { contentType: "audio/mp3" } }));
note("badGamut", capabilities.decodingInfo({ type: "file", video: Object.assign({}, video, { colorGamut: true }) }));
note("encoding", capabilities.encodingInfo({ type: "record", video: video }));

function after() {
  var valid = outcomes.valid;
  check("a valid configuration is answered", typeof valid === "object" && typeof valid.supported === "boolean" &&
    typeof valid.smooth === "boolean" && valid.powerEfficient === false && valid.keySystemAccess === null &&
    valid.configuration.video.width === 800);
  check("invalid configurations are refused", outcomes.noType === "TypeError" && outcomes.noParts === "TypeError" &&
    outcomes.badFramerate === "TypeError" && outcomes.twoCodecs === "TypeError" &&
    outcomes.audioCodecInVideo === "TypeError" && outcomes.noCodec === "TypeError" && outcomes.badGamut === "TypeError");
  check("a single-codec container needs no codecs", typeof outcomes.mp3 === "object");
  check("nothing is encoded", typeof outcomes.encoding === "object" && outcomes.encoding.supported === false);
}
