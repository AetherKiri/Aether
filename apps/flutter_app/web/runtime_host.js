(() => {
  "use strict";

  const storage = "/userfs/aether-flutter";
  const kirikiriStorage = "/userfs/aetherkiri";
  const shellKey = "aether-flutter-web-shell";
  const font = "/aetherkiri-runtime-cjk.otf";
  const rangeRuntimes = {
    kirikiri: "KiriKiri", systemc: "SystemC", kaguya: "KaGuYa", escude: "Escu:de", yuris: "YU-RIS",
  };
  const escudeDialogs = [
    ["1:OK", "1"],
    ["1:OK|2:Cancel", "2"],
    ["3:Abort|4:Retry|5:Ignore", "2"],
    ["6:Yes|7:No|2:Cancel", "2"],
    ["6:Yes|7:No", "7"],
    ["4:Retry|2:Cancel", "2"],
  ];
  let modulePromise;
  let storagePromise;
  let releaseStorage;
  let fontPromise;
  let rangePromise;
  let rangeDatabase;
  let persistTail = Promise.resolve();
  let playing;
  let generation = 0;
  let animation;
  let canvas;
  let latest;
  let eventHandler;
  let requests;
  let lastPersist = 0;

  function providers(module) {
    return JSON.parse(call(module, "providers", "string"));
  }

  function canMountRangeGames(runtimeIds) {
    return Object.keys(rangeRuntimes).some((runtime) => runtimeIds.includes(runtime));
  }

  function synchronize(module, populate) {
    return new Promise((resolve, reject) => {
      module.FS.syncfs(populate, (error) => error ? reject(error) : resolve());
    });
  }

  function persist(module) {
    const stored = persistTail.catch(() => {}).then(() => synchronize(module, false));
    persistTail = stored;
    return stored;
  }

  async function acquireStorage() {
    return new Promise((resolve, reject) => {
      navigator.locks.request(storage, { ifAvailable: true }, (lock) => {
        if (!lock) {
          reject(new Error("The Aether library is open in another browser tab."));
          return;
        }
        return new Promise((release) => resolve(release));
      }).catch(reject);
    });
  }

  function available() {
    if (!crossOriginIsolated || typeof SharedArrayBuffer !== "function") {
      throw new Error("Serve the Web player over HTTPS or localhost with COOP and COEP headers.");
    }
    if (!navigator.locks || !globalThis.indexedDB) {
      throw new Error("This browser does not provide Aether’s persistent game storage.");
    }
    if (typeof createAetherRuntime !== "function") {
      throw new Error("The WebAssembly runtime is missing from this build.");
    }
  }

  async function loadRuntime() {
    available();
    modulePromise ??= createAetherRuntime().catch((error) => {
      modulePromise = undefined;
      throw error;
    });
    const module = await modulePromise;
    if (!storagePromise) {
      storagePromise = (async () => {
        releaseStorage = await acquireStorage();
        const mounted = [];
        try {
          const storagePaths = canMountRangeGames(providers(module)) ? [storage, kirikiriStorage] : [storage];
          for (const path of storagePaths) {
            module.FS.mkdirTree(path);
            module.FS.mount(module.IDBFS, {}, path);
            mounted.push(path);
          }
          await synchronize(module, true);
        } catch (error) {
          for (const path of mounted) module.FS.unmount(path);
          releaseStorage();
          releaseStorage = undefined;
          throw error;
        }
      })().catch((error) => {
        storagePromise = undefined;
        throw error;
      });
    }
    await storagePromise;
    return module;
  }

  function call(module, name, type = "number", args = [], values = []) {
    return module.ccall("aether_web_" + name, type, args, values);
  }

  function chooseFiles(archive) {
    const picker = document.createElement("input");
    picker.type = "file";
    if (archive) picker.accept = ".xp3";
    else picker.webkitdirectory = true;
    picker.hidden = true;
    document.body.append(picker);
    return new Promise((resolve, reject) => {
      const complete = (files) => {
        picker.remove();
        resolve(files);
      };
      picker.addEventListener("change", () => complete(Array.from(picker.files)), { once: true });
      picker.addEventListener("cancel", () => complete([]), { once: true });
      try {
        picker.click();
      } catch (error) {
        picker.remove();
        reject(error);
      }
    });
  }

  function inspect(module, path) {
    return JSON.parse(call(module, "inspect", "string", ["string"], [path]));
  }

  function openRangeDatabase() {
    rangeDatabase ??= new Promise((resolve, reject) => {
      const request = indexedDB.open("aether-flutter-web-range-games", 1);
      request.onupgradeneeded = () => request.result.createObjectStore("games");
      request.onsuccess = () => resolve(request.result);
      request.onerror = () => reject(request.error);
    }).catch((error) => {
      rangeDatabase = undefined;
      throw error;
    });
    return rangeDatabase;
  }

  async function rangeRecord(key, value) {
    const store = await openRangeDatabase();
    return new Promise((resolve, reject) => {
      const writing = value !== undefined;
      const transaction = store.transaction("games", writing ? "readwrite" : "readonly");
      const games = transaction.objectStore("games");
      const request = writing ? games.put(value, key) : games.get(key);
      transaction.oncomplete = () => resolve(request.result);
      transaction.onabort = () => reject(transaction.error);
      transaction.onerror = () => reject(transaction.error);
    });
  }

  function ranges(module) {
    rangePromise ??= (async () => {
      const { createRangeLibrary } = await import("./runtime/range_games.js");
      if (supportsKirikiri(module)) {
        await loadFont(module);
        const fs = module.FS;
        fs.mkdirTree("/fonts");
        if (!fs.analyzePath("/fonts/default.ttf").exists) fs.symlink(font, "/fonts/default.ttf");
        const symbols = await fetch("runtime/aetherkiri-runtime-symbols.ttf");
        if (!symbols.ok) throw new Error("The bundled KiriKiri symbol font is unavailable.");
        fs.writeFile("/fonts/symbols.ttf", new Uint8Array(await symbols.arrayBuffer()), { canOwn: true });
      }
      return createRangeLibrary(module, () => persist(module), storage, rangeRecord);
    })().catch((error) => {
      rangePromise = undefined;
      throw error;
    });
    return rangePromise;
  }

  function unavailableRangeRuntime(runtime) {
    const error = new Error(rangeRuntimes[runtime] + " is unavailable in this build.");
    error.details = { runtime, host: "legacy", reason: "native_session_unavailable" };
    return error;
  }

  function knownRangeRuntime(...hints) {
    return hints.find((runtime) => runtime !== "kirikiri" &&
      Object.hasOwn(rangeRuntimes, runtime)) ?? "kirikiri";
  }

  async function restoreRange(module, path, cardRuntime) {
    if (typeof path !== "string" || !path.startsWith("/webgames/")) return;
    const id = /^\/webgames\/(local-[0-9a-f]+)(?:\/|$)/.exec(path)?.[1];
    // Use a separate key in the existing store so earlier builds can still read
    // their game records and shell updates cannot overwrite a verified identity.
    const verifiedKey = id && "verified-runtime/" + id;
    const verified = verifiedKey && await rangeRecord(verifiedKey);
    const runtimeIds = providers(module);
    if (!canMountRangeGames(runtimeIds)) {
      throw unavailableRangeRuntime(knownRangeRuntime(verified, cardRuntime));
    }
    if (!id) return;
    const inspectAvailable = (restored) => {
      const detected = inspect(module, restored);
      const runtime = detected?.runtime;
      if (runtime !== "kirikiri" && Object.hasOwn(rangeRuntimes, runtime) && !runtimeIds.includes(runtime)) {
        throw unavailableRangeRuntime(runtime);
      }
      return detected;
    };
    const library = await ranges(module);
    const saved = await library.restore(id, path, (restored) => inspectAvailable(restored)?.runtime);
    const detected = inspectAvailable(path);
    const effective = detected?.runtime;
    if (path === "/webgames/" + id && detected?.canPlay && effective !== verified &&
        effective !== "kirikiri" && Object.hasOwn(rangeRuntimes, effective)) {
      await rangeRecord(verifiedKey, effective);
    }
    const known = knownRangeRuntime(verified, saved, cardRuntime);
    // The common XP3 heuristic survives when a specific provider is disabled.
    if (detected?.runtime === "kirikiri" && detected.metadataSignals?.includes("kirikiri-xp3-or-default") &&
        !runtimeIds.includes(known)) {
      throw unavailableRangeRuntime(known);
    }
    return detected;
  }

  function supportsKirikiri(module) {
    return providers(module).includes("kirikiri");
  }

  function removeDirectory(fs, path) {
    for (const file of fs.readdir(path)) {
      if (file === "." || file === "..") continue;
      const child = path + "/" + file;
      if (fs.isDir(fs.stat(child).mode)) {
        removeDirectory(fs, child);
      } else {
        fs.unlink(child);
      }
    }
    fs.rmdir(path);
  }

  async function importFolder() {
    available();
    const files = await chooseFiles(false);
    if (!files.length) return null;
    const entries = files.map((file) => {
      const components = file.webkitRelativePath.split("/");
      if (components.length < 2 || components.some(
        (part) => !part || part === "." || part === ".." || /[\\\0]/.test(part),
      )) {
        throw new Error("The selected folder contains an invalid relative path.");
      }
      return [file, components];
    });
    const folderName = entries[0][1][0];
    if (entries.some(([, components]) => components[0] !== folderName)) {
      throw new Error("Select one game folder.");
    }

    const module = await loadRuntime();
    const runtimeIds = providers(module);
    const candidates = [];
    if (runtimeIds.includes("kirikiri") && entries.some(
      ([, parts]) => /(?:\.xp3$|^startup\.tjs$)/i.test(parts.at(-1)),
    )) candidates.push("kirikiri");
    if (runtimeIds.includes("systemc") && entries.some(
      ([, parts]) => /^(?:id\.ddf|bmp\.tbl)$/i.test(parts.at(-1)) ||
        (parts.length === 2 && /\.(?:fpk|exe)$/i.test(parts[1])),
    )) candidates.push("systemc");
    if (runtimeIds.includes("kaguya")) {
      const rootFiles = new Set(entries.filter(([, parts]) => parts.length === 2).map(([, parts]) => parts[1]));
      if (["params.dat", "message.dat", "scr.arc"].every((file) => rootFiles.has(file))) candidates.push("kaguya");
    }
    if (runtimeIds.includes("escude")) {
      const rootFiles = entries.filter(([, parts]) => parts.length === 2)
        .map(([, parts]) => parts[1].toLowerCase());
      if ((rootFiles.includes("main.c") && rootFiles.includes("acpx.h")) ||
          rootFiles.some((file) => /\.(?:bin|pk2|exe)$/.test(file))) candidates.push("escude");
    }
    if (runtimeIds.includes("yuris") && entries.some(([, parts]) =>
      /^(?:(?:system|システム)\/)?(?:yu-ris\.exe|ysconfig\.txt|(?:ysbin\/)?ysc(?:fg)?\.ybn|(?:pac\/)?[^/]+\.ypf|data\/script\/system_start\.(?:yst|txt))$/i
        .test(parts.slice(1).join("/")),
    )) candidates.push("yuris");
    if (candidates.length) {
      const library = await ranges(module);
      const picked = await library.add(folderName, "Directory",
        entries.map(([file, parts]) => ({ file, path: parts.slice(1).join("/") })),
        (path) => {
          const runtime = inspect(module, path)?.runtime;
          return candidates.includes(runtime) ? runtime : null;
        });
      if (picked) return picked;
    }
    const imported = storage + "/games/" + crypto.randomUUID();
    module.FS.mkdirTree(imported);
    try {
      for (const [file, components] of entries) {
        const directory = [imported, ...components.slice(0, -1)].join("/");
        module.FS.mkdirTree(directory);
        module.FS.writeFile(directory + "/" + components.at(-1),
                            new Uint8Array(await file.arrayBuffer()), { canOwn: true });
      }
      await persist(module);
    } catch (error) {
      removeDirectory(module.FS, imported);
      throw error;
    }
    return { path: imported + "/" + folderName };
  }

  async function importArchive() {
    available();
    const [file] = await chooseFiles(true);
    if (!file) return null;
    if (!/\.xp3$/i.test(file.name) || /[\\/\0]/.test(file.name)) {
      throw new Error("Choose a KiriKiri XP3 archive.");
    }
    const module = await loadRuntime();
    if (!supportsKirikiri(module)) throw new Error("KiriKiri is unavailable in this build.");
    const library = await ranges(module);
    const picked = await library.add(file.name.slice(0, -4), "Archive",
      [{ file, path: file.name }], (path) => inspect(module, path)?.runtime === "kirikiri" ? "kirikiri" : null);
    if (!picked) throw new Error("Could not read this KiriKiri archive.");
    return picked;
  }

  function loadFont(module) {
    fontPromise ??= (async () => {
      const response = await fetch("runtime/aetherkiri-runtime-cjk.otf");
      if (!response.ok) throw new Error("The bundled runtime font is unavailable.");
      module.FS.writeFile(font, new Uint8Array(await response.arrayBuffer()), { canOwn: true });
    })().catch((error) => {
      fontPromise = undefined;
      throw error;
    });
    return fontPromise;
  }

  function emit(method, value) {
    return Promise.resolve(eventHandler?.(method, JSON.stringify(value)));
  }

  function notify(method, value) {
    emit(method, value).catch(() => {});
  }

  function submitResponse(module, operation, argument) {
    if (!call(module, "submit_response", "boolean",
              ["string", "string"], [operation, argument])) {
      throw new Error("The game could not accept the " + operation + " response.");
    }
  }

  function requestPrompt(module, operation, method, payload, answer) {
    const current = requests;
    current.prompt = true;
    emit(method, { ...payload, session: current.session }).then((result) => {
      if (requests !== current) return;
      submitResponse(module, operation, answer(result == null ? null : JSON.parse(result)));
      current.prompt = false;
    }).catch((error) => {
      if (requests === current) endPlayback(error.message);
    });
  }

  function requestEscudeDialog(module, argument) {
    const fields = argument.split("\t");
    if (fields.length !== 3) {
      submitResponse(module, "escude.dialog", "2");
      return false;
    }
    const [flags, title, message] = fields;
    const [buttons, dismissed] = escudeDialogs[Number(flags) & 15] ?? escudeDialogs[1];
    const form = new URLSearchParams({ title, message, buttons }).toString();
    requestPrompt(module, "escude.dialog", "runtimePlatformDialog", { argument: form },
      (value) => /^result=([1-7])(?:&|$)/.exec(value)?.[1] ?? dismissed);
    return true;
  }

  function requestYurisDialog(module, argument) {
    const fields = /^([^\t]*)\t([\s\S]*)\t([^\t]*)\t([^\t]*)$/.exec(argument);
    if (!fields) {
      submitResponse(module, "yuris.dialog", "result=cancel");
      return false;
    }
    const [, title, message, , rawMode] = fields;
    const mode = rawMode.toLowerCase();
    const yesNo = mode === "yesno" || mode === "yesnocancel";
    const buttons = (yesNo ? "1:Yes|2:No" : "1:OK") + (mode.endsWith("cancel") ? "|3:Cancel" : "");
    const form = new URLSearchParams({ title, message, buttons }).toString();
    requestPrompt(module, "yuris.dialog", "runtimePlatformDialog", { argument: form }, (value) => {
      if (value?.startsWith("result=1&")) return yesNo ? "result=ok\tYES" : "result=ok\tOK";
      if (value?.startsWith("result=2&") && yesNo) return "result=ok\tNO";
      return "result=cancel";
    });
    return true;
  }

  function openRuntimeUrl(argument) {
    let url;
    try {
      url = new URL(argument);
    } catch {
      return;
    }
    if (url.protocol === "https:" || url.protocol === "http:") {
      window.open(url.href, "_blank", "noopener,noreferrer");
    }
  }

  function setRuntimeTitle(title) {
    requests.originalTitle ??= document.title;
    document.title = title;
  }

  function setWindowMode(mode) {
    if (mode === "fullscreen" && !document.fullscreenElement) {
      document.documentElement.requestFullscreen?.().catch(() => {});
    } else if (mode === "windowed" && document.fullscreenElement === document.documentElement) {
      document.exitFullscreen().catch(() => {});
    }
  }

  function pollRequests(module) {
    if (!requests?.ready || requests.prompt) return;
    for (let i = 0; i < 16; i++) {
      const request = JSON.parse(call(module, "poll_request", "string"));
      if (!request) return;
      const { operation, argument } = request;
      if (operation === "runtime_overlay") {
        notify("runtimeOverlay", { ...JSON.parse(argument), session: requests.session });
      } else if (operation === "minori_select") {
        requestPrompt(module, operation, "choices", JSON.parse(argument),
          (value) => "index=" + (Number.isInteger(value) ? value : -1));
        return;
      } else if (operation === "text_input") {
        const fields = /^([^\t]*)\t([^\t]*)\t([\s\S]*)$/.exec(argument);
        if (!fields) {
          submitResponse(module, operation, "result=cancel");
          continue;
        }
        const [, title, prompt, initial] = fields;
        requestPrompt(module, operation, "textInput", { title, prompt, initial },
          (value) => typeof value === "string" ? "result=ok\t" + value : "result=cancel");
        return;
      } else if (operation === "dialog") {
        requestPrompt(module, operation, "runtimeDialog", { argument },
          (value) => value === true ? "result=1&text=" : "result=0&text=");
        return;
      } else if (operation === "runtime_popup_menu") {
        requestPrompt(module, operation, "runtimePopupMenu", { entries: JSON.parse(argument) },
          (value) => typeof value === "string" ? value : "");
        return;
      } else if (operation === "runtime_form") {
        requestPrompt(module, operation, "runtimeForm", { argument },
          (value) => typeof value === "string" ? value : '{"result":"2","values":{}}');
        return;
      } else if (operation === "runtime_aspect_mode") {
        notify("runtimeAspectMode", { mode: argument, session: requests.session });
      } else if (operation === "runtime_window_mode") {
        setWindowMode(argument);
      } else if (operation === "escude.dialog") {
        if (requestEscudeDialog(module, argument)) return;
      } else if (operation === "escude.caption") {
        setRuntimeTitle(argument);
      } else if (operation === "yuris.dialog") {
        if (requestYurisDialog(module, argument)) return;
      } else if (operation === "yuris.window") {
        const fields = argument.split("\t");
        if (fields.length < 17 || fields[0] !== "0") continue;
        if (fields[12]) setRuntimeTitle(fields[12]);
        const mode = fields[8] === "0" ? "windowed" : "fullscreen";
        if (mode !== (requests.windowMode ?? "windowed")) setWindowMode(mode);
        requests.windowMode = mode;
      } else if (operation === "yuris.toolbar") {
        submitResponse(module, operation, argument);
      } else if (operation === "yuris.flash.play") {
        // The original Godot Web target also omits the Flash player.
        submitResponse(module, "yuris.flash.ended", "result=error&message=flash_playback_unavailable");
      } else if (operation === "escude.shell" ||
                 (operation === "open_browser" && requests.runtime === "yuris")) {
        openRuntimeUrl(argument);
      } else if (operation === "clipboard.set" && requests.runtime === "yuris") {
        navigator.clipboard?.writeText(argument).catch(() => {});
      } else if (operation === "runtime_end" || operation === "escude.end" || operation === "yuris.end") {
        endPlayback(null);
        return;
      } else if (!operation.startsWith("escude.") && !operation.startsWith("yuris.")) {
        throw new Error("This runtime requested an unavailable Web service (" + operation + ").");
      }
    }
  }

  function paint() {
    if (!canvas || !latest) return;
    if (canvas.width !== latest.width || canvas.height !== latest.height) {
      canvas.width = latest.width;
      canvas.height = latest.height;
    }
    canvas.getContext("2d", { alpha: false }).putImageData(latest, 0, 0);
  }

  function copyFrame(module) {
    const address = call(module, "frame");
    if (!address) return;
    const width = call(module, "width");
    const height = call(module, "height");
    const stride = call(module, "stride");
    const rowBytes = width * 4;
    const image = new ImageData(width, height);
    for (let row = 0; row < height; row++) {
      const offset = address + row * stride;
      image.data.set(module.HEAPU8.subarray(offset, offset + rowBytes), row * rowBytes);
    }
    const resized = !latest || latest.width !== width || latest.height !== height;
    latest = image;
    paint();
    if (resized) notify("frameSize", { width, height });
  }

  async function stopPlayback() {
    cancelAnimationFrame(animation);
    if (requests?.originalTitle !== undefined) document.title = requests.originalTitle;
    requests = undefined;
    if (!playing) return;
    const module = playing;
    playing = undefined;
    call(module, "close", null);
    canvas = undefined;
    latest = undefined;
    await persist(module);
  }

  function endPlayback(message) {
    const ending = ++generation;
    stopPlayback().then(
      () => { if (generation === ending) notify("ended", message); },
      (error) => { if (generation === ending) notify("ended", error.message); },
    );
  }

  function tick(now) {
    const module = playing;
    if (!module) return;
    try {
      const state = call(module, "tick");
      if (state === 3 || state === 4) {
        const message = state === 3 ? call(module, "error", "string") : null;
        endPlayback(message);
        return;
      }
      if (state === 2) {
        copyFrame(module);
        pollRequests(module);
      }
      if (now - lastPersist >= 2000) {
        lastPersist = now;
        // A close or pause retries a failed background save before reporting it.
        persist(module).catch(() => {});
      }
      animation = requestAnimationFrame(tick);
    } catch (error) {
      endPlayback(error.message);
    }
  }

  async function open(path, selected, runtime) {
    const requested = ++generation;
    function requireCurrent() {
      if (requested !== generation) throw new Error("Playback was cancelled.");
    }
    let module;
    try {
      await stopPlayback();
      await persistTail.catch(() => {});
      module = await loadRuntime();
      requireCurrent();
      await restoreRange(module, path, runtime);
      requireCurrent();
      if (typeof path === "string" && path.startsWith(storage + "/games/") &&
          supportsKirikiri(module) && inspect(module, path)?.runtime === "kirikiri") {
        await ranges(module);
      }
      await loadFont(module);
    } catch (error) {
      requireCurrent();
      throw error;
    }
    requireCurrent();
    const result = JSON.parse(selected
      ? call(module, "open_selected", "string", ["string", "string", "string", "string"],
          [path, storage, font, selected])
      : call(module, "open", "string", ["string", "string", "string"], [path, storage, font]));
    if (result?.error) {
      const error = new Error(result.error);
      error.details = result.route;
      throw error;
    }
    playing = module;
    lastPersist = performance.now();
    animation = requestAnimationFrame(tick);
    const session = { textureId: requested, session: requested, route: result?.route };
    if (["minori", "systemc", "kaguya", "escude", "yuris"].includes(session.route?.runtime)) {
      requests = { session: requested, runtime: session.route.runtime, ready: false, prompt: false };
      session.requiresPlatformReady = true;
      if (session.route.runtime === "minori") session.overlayFontPath = font;
    }
    return session;
  }

  async function dispatch(method, args) {
    switch (method) {
      case "loadShell":
        return localStorage.getItem(shellKey);
      case "saveShell":
        if (typeof args !== "string") throw new Error("Shell settings must be a JSON string.");
        localStorage.setItem(shellKey, args);
        return null;
      case "chooseFolder":
        return importFolder();
      case "chooseArchive":
        return importArchive();
      case "launchFileOptions": {
        const module = await loadRuntime();
        const detected = await restoreRange(module, args.path, args.runtime);
        const options = JSON.parse(call(module, "launch_file_options", "string", ["string"], [args.path]));
        if (detected) options.canPlay = detected.canPlay;
        return options;
      }
      case "validateLaunchFile": {
        const module = await loadRuntime();
        const detected = await restoreRange(module, args.path, args.runtime);
        if (detected && detected.runtime !== "kirikiri") return { reason: "unsupported_entry", launchFile: "" };
        return JSON.parse(call(module, "validate_launch_file", "string",
          ["string", "string"], [args.path, args.suggestion ?? args.selectedPath]));
      }
      case "nativeSessions":
        return JSON.parse(call(await loadRuntime(), "providers", "string"));
      case "inspect": {
        const module = await loadRuntime();
        return await restoreRange(module, args.path, args.runtime) ?? inspect(module, args.path);
      }
      case "open":
        return open(args.path, args.launchFile, args.runtime);
      case "runtimePlatformReady":
        if (requests?.session === args) requests.ready = true;
        return null;
      case "close":
        generation++;
        await stopPlayback();
        return null;
      case "setPaused":
        if (playing && !call(playing, "pause", "boolean", ["boolean"], [args])) {
          throw new Error(call(playing, "error", "string"));
        }
        if (args && playing) await persist(playing);
        return null;
      case "input":
        if (playing) call(playing, "input", null, Array(10).fill("number"), [
          args.type, args.key, args.unicode, args.x, args.y, args.scroll,
          args.button, args.pointer, args.cancelled, args.modifiers,
        ].map(Number).map((value) => Number.isFinite(value) ? value : 0));
        return null;
      default:
        return undefined;
    }
  }

  window.aetherWeb = {
    subscribe(callback) {
      eventHandler = callback;
    },
    readRuntimeFile(path) {
      if (!playing || (path !== font && (!path.startsWith(storage + "/cache/") ||
          path.split("/").includes("..")))) return null;
      try {
        return playing.FS.readFile(path);
      } catch {
        return null;
      }
    },
    canvas(nearest) {
      canvas = document.createElement("canvas");
      canvas.dataset.aetherRuntime = "";
      canvas.style.width = "100%";
      canvas.style.height = "100%";
      canvas.style.pointerEvents = "none";
      canvas.style.imageRendering = nearest ? "pixelated" : "auto";
      paint();
      return canvas;
    },
    async dispatch(method, json) {
      try {
        const value = await dispatch(method, JSON.parse(json));
        return JSON.stringify(value === undefined ? { missing: true } : { value });
      } catch (error) {
        return JSON.stringify({
          error: error.message ?? String(error),
          details: error.details ?? null,
        });
      }
    },
  };
})();
