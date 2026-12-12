// Prioritized Task Scheduling: window.scheduler (Scheduler: postTask
// with a priority, a signal and a delay; yield), TaskController,
// TaskSignal (priority, prioritychange, TaskSignal.any) and
// TaskPriorityChangeEvent.
//
// Each posted task waits in one of six queues: continuations (yield) and
// tasks for each priority, user-blocking first, then user-visible, then
// background, a priority's continuations before its tasks. Posting a
// task queues one environment task on the event loop
// (internal.queueEnvironmentTask); when it runs, it runs the oldest task
// of the first queue that has one, so tasks run in priority order and
// in posting order within a priority. A task whose signal's priority
// changes moves to the new priority's queue; one whose signal aborts
// leaves its queue and its promise rejects with the reason.
(function (natives, global, internal) {
  "use strict";
  const token = internal.token;
  const priorities = ["user-blocking", "user-visible", "background"];

  function checkPriority(value, what) {
    const priority = String(value);
    if (priorities.indexOf(priority) < 0)
      throw new TypeError("Failed to " + what + ": '" + priority + "' is not a valid TaskPriority.");
    return priority;
  }

  // ---- TaskPriorityChangeEvent ----

  const changeEventData = new WeakMap();
  class TaskPriorityChangeEvent extends Event {
    constructor(type, priorityChangeEventInitDict) {
      if (arguments.length < 2)
        throw new TypeError("Failed to construct 'TaskPriorityChangeEvent': 2 arguments required.");
      const init = priorityChangeEventInitDict;
      if (init === null || typeof init !== "object" || init.previousPriority === undefined)
        throw new TypeError("Failed to construct 'TaskPriorityChangeEvent': previousPriority is required.");
      const previous = checkPriority(init.previousPriority, "construct 'TaskPriorityChangeEvent'");
      super(type, init);
      changeEventData.set(this, previous);
    }
    get previousPriority() {
      if (!changeEventData.has(this)) throw new TypeError("Illegal invocation");
      return changeEventData.get(this);
    }
  }
  internal.finishInterface(TaskPriorityChangeEvent, "TaskPriorityChangeEvent");

  // ---- TaskSignal ----

  const taskSignalData = new WeakMap();
  function taskSignalState(object) {
    const state = taskSignalData.get(object);
    if (state === undefined) throw new TypeError("Illegal invocation");
    return state;
  }

  class TaskSignal extends AbortSignal {
    constructor(key, priority) {
      if (key !== token) internal.illegal();
      super(token);
      taskSignalData.set(this, { priority: priority, changing: false, algorithms: [], dependents: [],
        prioritySource: null });
    }
    get priority() { return taskSignalState(this).priority; }
    static any(signals, init) {
      const list = Array.from(signals);
      const options = init == null ? {} : init;
      const source = options.priority === undefined ? "user-visible" : options.priority;
      const result = new TaskSignal(token, "user-visible");
      internal.followSignals(result, list);
      if (source instanceof TaskSignal) {
        // A signal that follows another's priority follows its source.
        const sourceState = taskSignalState(source);
        const prioritySource = sourceState.prioritySource === null ? source : sourceState.prioritySource;
        const state = taskSignalState(result);
        state.priority = prioritySource.priority;
        state.prioritySource = prioritySource;
        taskSignalState(prioritySource).dependents.push(result);
      } else {
        taskSignalState(result).priority = checkPriority(source, "execute 'any' on 'TaskSignal'");
      }
      return result;
    }
  }
  internal.defineHandler(TaskSignal.prototype, "prioritychange");
  internal.finishInterface(TaskSignal, "TaskSignal");

  // "Signal priority change": the algorithms (queued tasks moving), the
  // prioritychange event, then the signals that follow this one.
  function changePriority(signal, priority) {
    const state = taskSignalState(signal);
    if (state.changing)
      throw internal.domException("The signal's priority is already changing.", "NotAllowedError");
    if (state.priority === priority) return;
    state.changing = true;
    const previous = state.priority;
    state.priority = priority;
    try {
      for (const algorithm of state.algorithms.slice()) algorithm();
      internal.fire(signal, new TaskPriorityChangeEvent("prioritychange", { previousPriority: previous }));
      for (const dependent of state.dependents.slice()) changePriority(dependent, priority);
    } finally {
      state.changing = false;
    }
  }

  // ---- TaskController ----

  class TaskController extends AbortController {
    constructor(init) {
      const options = init == null ? {} : init;
      const priority = options.priority === undefined ? "user-visible" :
        checkPriority(options.priority, "construct 'TaskController'");
      super();
      internal.setControllerSignal(this, new TaskSignal(token, priority));
    }
    setPriority(priority) {
      const signal = this.signal;
      if (!(signal instanceof TaskSignal)) throw new TypeError("Illegal invocation");
      changePriority(signal, checkPriority(priority, "execute 'setPriority' on 'TaskController'"));
    }
  }
  internal.finishInterface(TaskController, "TaskController");

  // ---- Scheduler ----

  // Queues by rank: 2 * priority index, plus 1 for tasks (continuations
  // come first).
  const queues = [[], [], [], [], [], []];
  function rankOf(priority, continuation) {
    return priorities.indexOf(priority) * 2 + (continuation ? 0 : 1);
  }

  // What scheduler.yield() inherits: the running task's scheduling
  // state, kept in the realm's continuation-preserved data so that it
  // follows the task's code across await and then().
  const schedulingStates = new WeakSet();
  function currentSchedulingState() {
    const state = natives.continuationData();
    return schedulingStates.has(state) ? state : null;
  }

  let nextSequence = 1;
  function enqueue(task) {
    task.sequence = nextSequence++;
    task.rank = rankOf(task.prioritySource(), task.continuation);
    task.queued = true;
    queues[task.rank].push(task);
    internal.queueEnvironmentTask(runNextTask);
  }

  // A queued task whose priority changed goes to its new queue in the
  // order it was first queued (no new event loop task: the one it has
  // runs whichever task is first).
  function requeue(task) {
    dequeue(task);
    task.rank = rankOf(task.prioritySource(), task.continuation);
    task.queued = true;
    const queue = queues[task.rank];
    let index = queue.length;
    while (index > 0 && queue[index - 1].sequence > task.sequence) index--;
    queue.splice(index, 0, task);
  }

  function dequeue(task) {
    if (!task.queued) return;
    const queue = queues[task.rank];
    const index = queue.indexOf(task);
    if (index >= 0) queue.splice(index, 1);
    task.queued = false;
  }

  function runNextTask() {
    for (const queue of queues)
      if (queue.length > 0) {
        const task = queue.shift();
        task.queued = false;
        task.run();
        return;
      }
  }

  // A task for Callback (run with no arguments) or a continuation
  // (resolving the promise), at the priority of PrioritySource().
  function scheduleTask(options) {
    let resolveResult, rejectResult;
    const promise = new Promise(function (resolve, reject) {
      resolveResult = resolve;
      rejectResult = reject;
    });
    const signal = options.signal;
    if (signal !== null && signal.aborted) {
      rejectResult(signal.reason);
      return promise;
    }
    const task = {
      continuation: options.continuation, prioritySource: options.prioritySource, queued: false, rank: 0,
      done: false, aborted: false, finished: false, sequence: 0,
      run: function () {
        if (task.done) return;
        task.done = true;
        if (task.continuation) {
          task.finished = true;
          resolveResult(undefined);
          return;
        }
        const saved = natives.continuationData();
        const state = { signal: signal, fixedPriority: options.fixedPriority };
        schedulingStates.add(state);
        natives.setContinuationData(state);
        try {
          const result = options.callback.call(undefined);
          if (!task.aborted) resolveResult(result);
        } catch (error) {
          if (!task.aborted) rejectResult(error);
        } finally {
          task.finished = true;
          natives.setContinuationData(saved);
        }
      }
    };
    if (signal !== null) {
      internal.onAbort(signal, function () {
        if (task.aborted || task.finished) return;
        task.aborted = true;
        task.done = true;
        dequeue(task);
        rejectResult(signal.reason);
      });
      if (signal instanceof TaskSignal && options.followsSignal)
        taskSignalState(signal).algorithms.push(function () {
          if (task.queued) requeue(task);
        });
    }
    if (options.delay > 0)
      global.setTimeout(function () { if (!task.done) enqueue(task); }, options.delay);
    else
      enqueue(task);
    return promise;
  }

  class Scheduler {
    constructor(key) {
      if (key !== token) internal.illegal();
    }
    postTask(callback, options) {
      if (!(this instanceof Scheduler)) return Promise.reject(new TypeError("Illegal invocation"));
      if (typeof callback !== "function")
        throw new TypeError("Failed to execute 'postTask' on 'Scheduler': parameter 1 is not of type " +
          "'Function'.");
      const init = options == null ? {} : options;
      const signal = init.signal === undefined ? null : init.signal;
      if (signal !== null && !(signal instanceof AbortSignal))
        throw new TypeError("Failed to execute 'postTask' on 'Scheduler': member signal is not of type " +
          "'AbortSignal'.");
      const priority = init.priority === undefined ? undefined :
        checkPriority(init.priority, "execute 'postTask' on 'Scheduler'");
      const delayNumber = init.delay === undefined ? 0 : Number(init.delay);
      const delay = isFinite(delayNumber) ? Math.max(0, Math.trunc(delayNumber)) : 0;
      const followsSignal = priority === undefined && signal instanceof TaskSignal;
      const prioritySource = followsSignal ? function () { return signal.priority; } :
        function () { return priority === undefined ? "user-visible" : priority; };
      return scheduleTask({ callback: callback, signal: signal, delay: delay, continuation: false,
        prioritySource: prioritySource, followsSignal: followsSignal, fixedPriority: priority });
    }
    yield() {
      if (!(this instanceof Scheduler)) return Promise.reject(new TypeError("Illegal invocation"));
      // The continuation inherits the running task's signal and priority.
      const state = currentSchedulingState();
      const signal = state === null ? null : state.signal;
      const fixed = state === null ? undefined : state.fixedPriority;
      const followsSignal = fixed === undefined && signal instanceof TaskSignal;
      const prioritySource = followsSignal ? function () { return signal.priority; } :
        function () { return fixed === undefined ? "user-visible" : fixed; };
      return scheduleTask({ signal: signal, delay: 0, continuation: true, prioritySource: prioritySource,
        followsSignal: followsSignal });
    }
  }
  internal.finishInterface(Scheduler, "Scheduler");

  // [Replaceable] readonly attribute Scheduler scheduler.
  const scheduler = new Scheduler(token);
  const holder = {
    get scheduler() { return scheduler; },
    set scheduler(value) {
      Object.defineProperty(this, "scheduler", { value: value, writable: true, configurable: true,
        enumerable: true });
    }
  };
  const descriptor = Object.getOwnPropertyDescriptor(holder, "scheduler");
  descriptor.enumerable = true;
  Object.defineProperty(global, "scheduler", descriptor);
})
