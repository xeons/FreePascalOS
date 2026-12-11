// HTML Standard 4.11.1: the details element's toggle event. Adding or
// removing the open attribute (a script, the parser, the user's click on
// the summary) queues a task that fires a ToggleEvent at the element.
// While one is still queued, a second change cancels it and queues one
// that keeps the first one's old state (the "details toggle task
// tracker"), so opening and closing in one task fires a single event.
// TScriptDocumentObserver.AttributeChanged calls natives.onDetailsToggle.
(function (natives, global, internal) {
  "use strict";
  const toggleData = new WeakMap();

  class ToggleEvent extends Event {
    constructor(type, eventInitDict) {
      if (arguments.length < 1) throw new TypeError("ToggleEvent needs a type");
      super(type, eventInitDict);
      const init = eventInitDict === undefined || eventInitDict === null ? {} : eventInitDict;
      toggleData.set(this, {
        oldState: init.oldState === undefined ? "" : String(init.oldState),
        newState: init.newState === undefined ? "" : String(init.newState)
      });
    }
    get oldState() { return toggleState(this).oldState; }
    get newState() { return toggleState(this).newState; }
  }
  function toggleState(event) {
    const state = toggleData.get(event);
    if (state === undefined) throw new TypeError("Illegal invocation");
    return state;
  }
  internal.finishInterface(ToggleEvent, "ToggleEvent");

  const trackers = new WeakMap();
  natives.onDetailsToggle = function (details, wasOpen) {
    let oldState = wasOpen ? "open" : "closed";
    const newState = wasOpen ? "closed" : "open";
    const pending = trackers.get(details);
    if (pending !== undefined) {
      oldState = pending.oldState;
      pending.cancelled = true;
    }
    const tracker = { oldState: oldState, cancelled: false };
    trackers.set(details, tracker);
    internal.queueTask(function () {
      if (tracker.cancelled) return;
      trackers.delete(details);
      internal.fire(details, new ToggleEvent("toggle", { oldState: oldState, newState: newState }));
    });
  };
})
