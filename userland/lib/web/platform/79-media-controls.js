// HTML Standard 4.8.11.13: the user interface of a media element with
// the controls attribute. The native side draws the controls
// (Web.Media.Controls for the geometry, Web.Paint.MediaControls for the
// look); this script keeps what they show (natives.mediaControls) from
// the element and the pointer, and does what they ask: play and pause,
// seeking by the seek bar (dragged), mute, the volume bar (dragged),
// fullscreen, and the keys while the element has the focus (Space or
// K, the arrows, Home and End, M, F). Clicking the picture plays or
// pauses, as in Firefox. The bar of a playing video hides 2.5 s after
// the pointer last moved over it.
(function (natives, global, internal) {
  "use strict";
  const MediaElement = global.HTMLMediaElement;
  if (typeof MediaElement !== "function" || typeof natives.mediaControlsHit !== "function") return;
  if (global.document === undefined) return;
  const document = global.document;
  const setTimer = global.setTimeout;
  const clearTimer = global.clearTimeout;
  const getStyle = global.getComputedStyle;

  const PART_NONE = 0, PART_PICTURE = 1, PART_BAR = 2, PART_PLAY = 3, PART_SEEK = 4, PART_TIME = 5,
    PART_MUTE = 6, PART_VOLUME = 7, PART_FULLSCREEN = 8, PART_CENTER_PLAY = 9;
  const HIDE_DELAY = 2500, SEEK_INTERVAL = 120, SEEK_STEP = 5, VOLUME_STEP = 0.1;

  const controlsData = new WeakMap();
  let dragging = null;

  function pointerState(element) {
    let data = controlsData.get(element);
    if (data === undefined) {
      data = { hover: PART_NONE, hovered: false, hideTimer: null, drag: PART_NONE, focused: false,
        lastSeek: 0, pendingSeek: null };
      controlsData.set(element, data);
    }
    return data;
  }

  function hasControls(element) {
    return element instanceof MediaElement && element.hasAttribute("controls");
  }

  function mediaFrom(target) {
    for (let node = target; node !== null && node !== undefined; node = node.parentNode)
      if (node instanceof MediaElement) return hasControls(node) ? node : null;
    return null;
  }

  function bufferedEnd(data, position) {
    const list = data.buffered;
    for (let index = 0; index < list.length; index += 2)
      if (position >= list[index] && position <= list[index + 1]) return list[index + 1];
    return 0;
  }

  // What the controls show now, to the native side.
  function update(element, data) {
    if (data === undefined) data = internal.mediaState(element);
    if (data.session === 0) return;
    const pointer = pointerState(element);
    const isAudio = !(element instanceof global.HTMLVideoElement);
    const position = element.currentTime;
    natives.mediaControls(data.session, {
      shown: hasControls(element),
      playing: !data.paused,
      position: position,
      duration: data.duration,
      bufferedEnd: bufferedEnd(data, position),
      volume: data.volume,
      muted: element.muted,
      hasAudio: data.hasAudio || data.readyState === 0,
      fullscreen: document.fullscreenElement === element,
      hover: pointer.hover,
      barVisible: isAudio || data.paused || pointer.hovered || pointer.focused || pointer.drag !== PART_NONE,
      drag: pointer.drag,
      focused: pointer.focused
    });
  }
  internal.mediaControlsUpdate = function (element, data) {
    if (hasControls(element)) update(element, data);
  };

  // The point in the element's content box, and that box's size.
  function contentPoint(element, event) {
    const rect = element.getBoundingClientRect();
    const style = getStyle(element);
    const left = parseFloat(style.borderLeftWidth) + parseFloat(style.paddingLeft) || 0;
    const top = parseFloat(style.borderTopWidth) + parseFloat(style.paddingTop) || 0;
    const right = parseFloat(style.borderRightWidth) + parseFloat(style.paddingRight) || 0;
    const bottom = parseFloat(style.borderBottomWidth) + parseFloat(style.paddingBottom) || 0;
    return { x: event.clientX - rect.left - left, y: event.clientY - rect.top - top,
      width: rect.width - left - right, height: rect.height - top - bottom };
  }

  function hitTest(element, event) {
    const point = contentPoint(element, event);
    const hit = natives.mediaControlsHit(element, point.x, point.y, point.width, point.height);
    if (hit === null) return { part: PART_NONE, fraction: 0 };
    return { part: hit[0], fraction: hit[1], track: { left: hit[2], width: hit[3] } };
  }

  function showBar(element, pointer) {
    pointer.hovered = true;
    if (pointer.hideTimer !== null) clearTimer(pointer.hideTimer);
    pointer.hideTimer = setTimer(function () {
      pointer.hideTimer = null;
      if (pointer.drag !== PART_NONE) return;
      pointer.hovered = false;
      update(element);
    }, HIDE_DELAY);
  }

  function togglePlay(element) {
    if (element.paused || element.ended) internal.mediaPlay(element);
    else internal.mediaPause(element);
  }

  function seekToFraction(element, pointer, fraction, final) {
    const duration = element.duration;
    if (!isFinite(duration) || duration <= 0) return;
    const now = Date.now();
    pointer.pendingSeek = fraction * duration;
    if (!final && now - pointer.lastSeek < SEEK_INTERVAL) return;
    pointer.lastSeek = now;
    const target = pointer.pendingSeek;
    pointer.pendingSeek = null;
    internal.mediaSeek(element, target);
  }

  function setVolume(element, fraction) {
    element.volume = Math.min(1, Math.max(0, fraction));
    if (element.muted && fraction > 0) element.muted = false;
  }

  function toggleFullscreen(element) {
    if (document.fullscreenElement === element) {
      document.exitFullscreen().catch(function () {});
    } else if (typeof element.requestFullscreen === "function") {
      element.requestFullscreen().catch(function () {});
    }
  }

  // ---- the pointer ----

  document.addEventListener("mousemove", function (event) {
    if (dragging !== null) {
      const element = dragging;
      const pointer = pointerState(element);
      const fraction = dragFraction(pointer, contentPoint(element, event));
      if (pointer.drag === PART_SEEK) seekToFraction(element, pointer, fraction, false);
      else if (pointer.drag === PART_VOLUME) setVolume(element, fraction);
      return;
    }
    const element = mediaFrom(event.target);
    if (element === null) return;
    const pointer = pointerState(element);
    const hit = hitTest(element, event);
    const wasHidden = !pointer.hovered;
    showBar(element, pointer);
    if (hit.part !== pointer.hover || wasHidden) {
      pointer.hover = hit.part;
      update(element);
    }
  }, true);

  // Where along the dragged track a point is (beyond it: an end).
  function dragFraction(pointer, point) {
    const track = pointer.track;
    if (track === undefined || track.width <= 0) return 0;
    return Math.min(1, Math.max(0, (point.x - track.left) / track.width));
  }

  document.addEventListener("mouseout", function (event) {
    const element = mediaFrom(event.target);
    if (element === null) return;
    const related = event.relatedTarget;
    if (related !== null && related !== undefined && element.contains(related)) return;
    const pointer = pointerState(element);
    pointer.hover = PART_NONE;
    pointer.hovered = false;
    update(element);
  }, true);

  document.addEventListener("mousedown", function (event) {
    if (event.button !== 0) return;
    const element = mediaFrom(event.target);
    if (element === null) return;
    const pointer = pointerState(element);
    const hit = hitTest(element, event);
    pointer.pressed = hit.part;
    if (hit.part !== PART_SEEK && hit.part !== PART_VOLUME) return;
    pointer.drag = hit.part;
    pointer.track = hit.track;
    dragging = element;
    event.preventDefault();
    if (hit.part === PART_SEEK) seekToFraction(element, pointer, hit.fraction, true);
    else setVolume(element, hit.fraction);
    update(element);
  }, true);

  document.addEventListener("mouseup", function (event) {
    if (dragging === null) return;
    const element = dragging;
    const pointer = pointerState(element);
    dragging = null;
    if (pointer.drag === PART_SEEK && pointer.pendingSeek !== null) {
      internal.mediaSeek(element, pointer.pendingSeek);
      pointer.pendingSeek = null;
    }
    pointer.drag = PART_NONE;
    pointer.pressed = PART_NONE;
    update(element);
  }, true);

  // Clicks act after the page's own listeners, unless they cancelled.
  document.addEventListener("click", function (event) {
    if (event.button !== 0 || event.defaultPrevented) return;
    const element = mediaFrom(event.target);
    if (element === null) return;
    const pointer = pointerState(element);
    const hit = hitTest(element, event);
    if (hit.part !== pointer.pressed) return;
    switch (hit.part) {
      case PART_PLAY:
      case PART_CENTER_PLAY:
      case PART_PICTURE:
        togglePlay(element);
        break;
      case PART_MUTE:
        element.muted = !element.muted;
        break;
      case PART_FULLSCREEN:
        toggleFullscreen(element);
        break;
      default:
        return;
    }
    update(element);
  });

  document.addEventListener("dblclick", function (event) {
    if (event.defaultPrevented) return;
    const element = mediaFrom(event.target);
    if (element === null || !(element instanceof global.HTMLVideoElement)) return;
    if (hitTest(element, event).part === PART_PICTURE) toggleFullscreen(element);
  });

  // ---- the keys ----

  document.addEventListener("keydown", function (event) {
    if (event.defaultPrevented || event.ctrlKey || event.altKey || event.metaKey) return;
    const element = mediaFrom(event.target);
    if (element === null || element !== event.target) return;
    const duration = element.duration;
    switch (event.key) {
      case " ":
      case "k":
      case "K":
        togglePlay(element);
        break;
      case "ArrowLeft":
        internal.mediaSeek(element, Math.max(0, element.currentTime - SEEK_STEP));
        break;
      case "ArrowRight":
        internal.mediaSeek(element, isFinite(duration) ? Math.min(duration, element.currentTime + SEEK_STEP)
          : element.currentTime + SEEK_STEP);
        break;
      case "ArrowUp":
        setVolume(element, element.volume + VOLUME_STEP);
        break;
      case "ArrowDown":
        setVolume(element, element.volume - VOLUME_STEP);
        break;
      case "Home":
        internal.mediaSeek(element, 0);
        break;
      case "End":
        if (isFinite(duration)) internal.mediaSeek(element, duration);
        break;
      case "m":
      case "M":
        element.muted = !element.muted;
        break;
      case "f":
      case "F":
        if (!(element instanceof global.HTMLVideoElement)) return;
        toggleFullscreen(element);
        break;
      default:
        return;
    }
    event.preventDefault();
    update(element);
  });

  document.addEventListener("focusin", function (event) {
    const element = mediaFrom(event.target);
    if (element === null) return;
    pointerState(element).focused = true;
    update(element);
  }, true);
  document.addEventListener("focusout", function (event) {
    const element = mediaFrom(event.target);
    if (element === null) return;
    pointerState(element).focused = false;
    update(element);
  }, true);
  document.addEventListener("fullscreenchange", function () {
    for (const element of document.querySelectorAll("video[controls]")) update(element);
  });
})
