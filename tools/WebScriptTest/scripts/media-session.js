// Media Session: MediaMetadata, playbackState, action handlers (run by
// the host's media controls), setPositionState and what the host is told.
var session = navigator.mediaSession;
check("navigator.mediaSession", session instanceof MediaSession && navigator.mediaSession === session);
check("no metadata at first", session.metadata === null);
check("playbackState none at first", session.playbackState === "none");
check("no state told at first", mediaSessionState() === "");

var metadata = new MediaMetadata({ title: "Song", artist: "Band", album: "Record",
  artwork: [{ src: "cover.png", sizes: "96x96", type: "image/png" }],
  chapterInfo: [{ title: "Intro", startTime: 0 }, { title: "Verse", startTime: 12.5 }] });
check("metadata fields", metadata.title === "Song" && metadata.artist === "Band" && metadata.album === "Record");
check("artwork resolved", metadata.artwork.length === 1 && /\/cover\.png$/.test(metadata.artwork[0].src) &&
  metadata.artwork[0].sizes === "96x96" && metadata.artwork[0].type === "image/png");
check("artwork frozen", Object.isFrozen(metadata.artwork));
check("chapters", metadata.chapterInfo.length === 2 && metadata.chapterInfo[1] instanceof ChapterInformation &&
  metadata.chapterInfo[1].title === "Verse" && metadata.chapterInfo[1].startTime === 12.5);
check("empty metadata", new MediaMetadata().title === "" && new MediaMetadata({}).artwork.length === 0);
var threw = false;
try { new MediaMetadata(42); } catch (error) { threw = error instanceof TypeError; }
check("non-dictionary init throws", threw);
threw = false;
try { new MediaMetadata({ artwork: [{ sizes: "1x1" }] }); } catch (error) { threw = error instanceof TypeError; }
check("artwork without src throws", threw);

session.metadata = metadata;
check("metadata set", session.metadata === metadata);
var lines = mediaSessionState().split("\n");
check("host told the metadata", lines[1] === "Song" && lines[2] === "Band" && lines[3] === "Record");
metadata.title = "Other";
check("metadata change told", mediaSessionState().split("\n")[1] === "Other");
threw = false;
try { session.metadata = {}; } catch (error) { threw = error instanceof TypeError; }
check("metadata must be MediaMetadata", threw);

session.playbackState = "playing";
check("playbackState playing", session.playbackState === "playing" && mediaSessionState().split("\n")[0] === "playing");
session.playbackState = "bogus";
check("bad playbackState ignored", session.playbackState === "playing");

var ran = [];
session.setActionHandler("play", function (details) { ran.push(details.action); });
session.setActionHandler("pause", function (details) { ran.push(details.action); });
session.setActionHandler("nexttrack", function (details) { ran.push(details.action); });
check("actions told", mediaSessionState().split("\n")[4] === "play,pause,nexttrack");
mediaSessionAction("pause");
mediaSessionAction("nexttrack");
mediaSessionAction("previoustrack");
check("host actions ran", ran.join(" ") === "pause nexttrack");
session.setActionHandler("nexttrack", null);
check("handler removed", mediaSessionState().split("\n")[4] === "play,pause");
threw = false;
try { session.setActionHandler("dance", function () {}); } catch (error) { threw = error instanceof TypeError; }
check("unknown action throws", threw);
threw = false;
try { session.setActionHandler("play", 5); } catch (error) { threw = error instanceof TypeError; }
check("non-function handler throws", threw);

session.setPositionState({ duration: 60, position: 10, playbackRate: 2 });
lines = mediaSessionState().split("\n");
check("position told", lines[5] === "60" && lines[6] === "10" && lines[7] === "2");
session.setPositionState({ duration: Infinity });
check("infinite duration", mediaSessionState().split("\n")[5] === "Infinity");
session.setPositionState();
check("position cleared", mediaSessionState().split("\n")[5] === "");
function positionThrows(state) {
  try { session.setPositionState(state); } catch (error) { return error instanceof TypeError; }
  return false;
}
check("position over duration throws", positionThrows({ duration: 10, position: 11 }));
check("negative duration throws", positionThrows({ duration: -1 }));
check("zero rate throws", positionThrows({ duration: 10, playbackRate: 0 }));
check("missing duration throws", positionThrows({ position: 1 }));
check("NaN duration throws", positionThrows({ duration: NaN }));

session.metadata = null;
check("metadata reset", session.metadata === null && mediaSessionState().split("\n")[1] === "");
check("setCameraActive promise", session.setCameraActive(true) instanceof Promise);
threw = false;
try { new MediaSession(); } catch (error) { threw = error instanceof TypeError; }
check("MediaSession not constructible", threw);
