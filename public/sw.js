/*
 * Osteria Dei Rossi - service worker (M20, ADR-022).
 *
 * Hand-written, a classic script, no dependency. It does five things and nothing else:
 *   1. static files under /_next/static/        cache-first (their names carry a hash and never change);
 *   2. three shell pages (/, /tavoli, /tavoli/comanda)  network-first with a short timeout, then the cached page, so the
 *      comanda opens with no connection; any other page needs the network and shows a plain Italian page when it is missing;
 *   3. four cost-free waiter reads (API_PATHS)  network-first with a short timeout, then the cached copy. A read is stored only if
 *      its path is on that list AND the 200 response carries `x-offline-cache: 1`, which only those four routes set. Nothing
 *      else under /api is ever intercepted, so JSON with costs cannot reach this cache;
 *   4. the message `clear-user-data` (logout, PIN login, demo purge) deletes the read cache and replaces each shell page with a fresh
 *      fetch for whoever is signed in now (also done at activation). The shell HTML carries no user data, so a page whose fetch
 *      fails or is refused (login, redirect, 5xx) keeps its old copy.
 *
 *   5. web push (ADR-051): `push` shows a notification built from the type and the venue, `notificationclick` opens its same-origin link.
 *
 * It never touches a write, a cross-origin request or a React Server Components request. It does not take over a page on its own:
 * a new version waits until the old tabs are closed, so a page never runs against another version's caches in the middle of service.
 */
"use strict";

(function () {
  const VERSION = new URL(self.location.href).searchParams.get("v") || "dev";
  const STATIC = "static-" + VERSION;
  const SHELL = "shell-" + VERSION;
  const API = "api-user";
  const META = "sw-meta";
  // Bumped by every clear-user-data: a read or a shell page that began before the clear must not put its answer in the cache afterwards.
  let generation = 0;
  // The delete started by the latest clear-user-data. A read that began after that clear stores with the new generation, but must not
  // put before the delete has finished, or the delete would take the fresh copy with it.
  let clearing = Promise.resolve();
  // Every read of a cache key takes the next number when it starts; a number is only stored if no later read of that key has stored
  // already, so an older answer that lands late cannot overwrite a newer copy.
  let readCounter = 0;
  const storedSeq = new Map();
  const VERSIONS_KEY = self.location.origin + "/__sw/versions";

  // Mirrors SW_TIMEOUT_MS (src/server/sync/constants.ts) and OFFLINE_CACHE_PATHS (src/lib/api/offline-cache.ts); tests keep them equal.
  const SW_TIMEOUT_MS = 3000;
  // A read that outlived SW_TIMEOUT_MS is still allowed to finish and be stored, but only until this long after it started, so the
  // worker (kept alive by waitUntil) is not held for minutes by a hung request.
  const LATE_READ_MAX_MS = 15000;
  // How long a store waits for the delete of an earlier clear-user-data. Past it the copy is skipped (never put on top of a delete
  // that may still land), so a delete that never settles cannot hold every read.
  const CLEAR_WAIT_MS = 2000;
  const SHELL_PAGES = ["/", "/tavoli", "/tavoli/comanda"];
  // Waits before the second and third try of a shell page that could not be fetched (network error, timeout or 5xx).
  const RETRY_DELAYS_MS = [500, 1500];
  const API_PATHS = ["/api/me", "/api/menu", "/api/tables", "/api/table-sessions/:id/lines"];

  const UUID = "[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}";
  const API_PATTERNS = API_PATHS.map(function (path) {
    return new RegExp("^" + path.replace(":id", UUID) + "$");
  });

  const OFFLINE_PAGE =
    '<!doctype html><html lang="it"><head><meta charset="utf-8">' +
    '<meta name="viewport" content="width=device-width, initial-scale=1">' +
    "<title>Sei offline</title></head>" +
    '<body style="font-family:system-ui,sans-serif;margin:2rem;line-height:1.5">' +
    "<p>Sei offline. Questa pagina serve la connessione.</p>" +
    '<p><a href="/tavoli">Torna ai tavoli</a></p>' +
    "</body></html>";

  function normalize(pathname) {
    return pathname.replace(/\/+$/, "") || "/";
  }

  /** True when the latest clear's delete has finished; false when it had not within CLEAR_WAIT_MS. */
  function clearFinished() {
    return new Promise(function (resolve) {
      const timer = setTimeout(function () {
        resolve(false);
      }, CLEAR_WAIT_MS);
      clearing.then(function () {
        clearTimeout(timer);
        resolve(true);
      });
    });
  }

  function withTimeout(promise, ms) {
    return new Promise(function (resolve, reject) {
      const timer = setTimeout(function () {
        reject(new Error("timeout"));
      }, ms);
      promise.then(
        function (value) {
          clearTimeout(timer);
          resolve(value);
        },
        function (error) {
          clearTimeout(timer);
          reject(error);
        },
      );
    });
  }

  /** A page worth keeping: 200, HTML, not a redirect and not the login or PIN page (a signed-out phone). */
  function isShellPage(response) {
    if (!response || response.status !== 200 || response.redirected) return false;
    const type = response.headers.get("content-type") || "";
    if (type.indexOf("text/html") === -1) return false;
    const path = response.url ? normalize(new URL(response.url).pathname) : "";
    return path !== "/login" && path !== "/pin";
  }

  /** The same-origin /_next/static/ URLs named in src and href attributes (and nowhere else). */
  function assetUrls(text) {
    const found = [];
    const pattern = /(?:src|href)=["']([^"']+)["']/g;
    let match;
    while ((match = pattern.exec(text)) !== null) {
      let url;
      try {
        url = new URL(match[1], self.location.origin);
      } catch {
        continue;
      }
      if (url.origin === self.location.origin && url.pathname.indexOf("/_next/static/") === 0) {
        if (found.indexOf(url.href) === -1) found.push(url.href);
      }
    }
    return found;
  }

  /** Stores a shell page unless a clear-user-data came since its fetch began (an older answer never replaces a newer copy). */
  async function putShell(key, response, started) {
    const shell = await caches.open(SHELL);
    if (started === generation) await shell.put(key, response);
  }

  /**
   * Replaces each shell page with a fresh fetch for whoever is signed in now (install, activation, every user change): a page is
   * swapped in only when its answer is a valid shell page and no newer clear has come meanwhile; otherwise the old copy stays, so the
   * shell is replaced on every user change and never emptied. `delays` are the waits before each retry of a failed fetch.
   */
  async function refreshShell(delays) {
    const started = generation;
    const files = await caches.open(STATIC);
    const wanted = [];
    await Promise.all(
      SHELL_PAGES.map(async function (path) {
        for (let attempt = 0; ; attempt++) {
          try {
            const response = await withTimeout(
              fetch(self.location.origin + path, { credentials: "include" }),
              SW_TIMEOUT_MS,
            );
            if (response.status < 500) {
              if (!isShellPage(response)) return;
              const text = await response.clone().text();
              await putShell(self.location.origin + path, response, started);
              assetUrls(text).forEach(function (url) {
                if (wanted.indexOf(url) === -1) wanted.push(url);
              });
              return;
            }
          } catch {
            // offline or blocked: try again below, then keep the old copy
          }
          if (attempt >= delays.length || started !== generation) return;
          await new Promise(function (resolve) {
            setTimeout(resolve, delays[attempt]);
          });
          if (started !== generation) return; // overtaken by a newer clear while waiting: no more fetches
        }
      }),
    );
    await Promise.all(
      wanted.map(async function (url) {
        try {
          if (await files.match(url)) return; // hashed names never change: no second download
          const response = await fetch(url);
          if (response.status === 200) await files.put(url, response);
        } catch {
          // the file is cached the first time it is used online
        }
      }),
    );
  }

  async function readVersions() {
    const meta = await caches.open(META);
    const stored = await meta.match(VERSIONS_KEY);
    if (!stored) return [];
    try {
      const list = await stored.json();
      return Array.isArray(list) ? list : [];
    } catch {
      return [];
    }
  }

  /** Keeps this version's caches and the previous version's (an old open tab still loads its own chunks); deletes the rest. */
  async function cleanup() {
    const meta = await caches.open(META);
    const history = (await readVersions()).filter(function (version) {
      return version !== VERSION;
    });
    history.push(VERSION);
    const keep = history.slice(-2);
    await meta.put(
      VERSIONS_KEY,
      new Response(JSON.stringify(keep), { headers: { "content-type": "application/json" } }),
    );
    const names = await caches.keys();
    await Promise.all(
      names.map(function (name) {
        const match = /^(static|shell)-(.+)$/.exec(name);
        if (match && keep.indexOf(match[2]) === -1) return caches.delete(name);
        return undefined;
      }),
    );
  }

  async function cacheFirst(request) {
    const hit = await caches.match(request);
    if (hit) return hit;
    const response = await fetch(request);
    if (response.status === 200) {
      const files = await caches.open(STATIC);
      await files.put(request.url, response.clone());
    }
    return response;
  }

  // The offline page has no script and one inline style, so its own policy allows no script at all (ADR-028): every document of
  // our origin carries a policy. Cached shell pages are never touched; they keep the policy (and nonce) they were served with.
  const OFFLINE_CSP =
    "default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'";

  function offlinePage() {
    return new Response(OFFLINE_PAGE, {
      status: 200,
      headers: {
        "content-type": "text/html; charset=utf-8",
        "cache-control": "no-store",
        "content-security-policy": OFFLINE_CSP,
      },
    });
  }

  async function shellNavigation(request, url) {
    const key = self.location.origin + normalize(url.pathname);
    const started = generation;
    try {
      const response = await withTimeout(fetch(request), SW_TIMEOUT_MS);
      if (isShellPage(response)) await putShell(key, response.clone(), started);
      return response;
    } catch {
      const shell = await caches.open(SHELL);
      const cached = await shell.match(key);
      return cached || offlinePage();
    }
  }

  async function otherNavigation(request) {
    try {
      return await fetch(request);
    } catch {
      return offlinePage();
    }
  }

  async function apiRead(request, url, keepAlive) {
    const key = self.location.origin + url.pathname;
    const started = generation;
    const seq = ++readCounter;
    const controller = new AbortController();
    const network = fetch(request, { signal: controller.signal });

    /** Stores a cacheable 200 (allowlisted path AND `x-offline-cache: 1`), unless the cache was cleared since this read began or a newer read of the key has stored. */
    async function store(response) {
      if (response.status !== 200 || response.headers.get("x-offline-cache") !== "1") return;
      const headers = new Headers(response.headers);
      headers.set("x-offline-cached-at", new Date().toISOString());
      const copy = new Response(await response.clone().arrayBuffer(), {
        status: 200,
        statusText: response.statusText,
        headers: headers,
      });
      if (started === generation) {
        if (!(await clearFinished())) return;
        const reads = await caches.open(API);
        // The check and the mark are one synchronous step, right before the put.
        if (started === generation && seq > (storedSeq.get(key) || 0)) {
          storedSeq.set(key, seq);
          await reads.put(key, copy);
        }
      }
    }

    try {
      const response = await withTimeout(network, SW_TIMEOUT_MS);
      await store(response);
      return response;
    } catch (error) {
      if (error && error.message === "timeout") {
        // Too slow for this read, but still the freshest answer there is: keep it for the next one.
        const abortTimer = setTimeout(function () {
          controller.abort();
        }, LATE_READ_MAX_MS - SW_TIMEOUT_MS);
        const late = network
          .then(function (response) {
            return store(response);
          })
          .catch(function () {})
          .then(function () {
            clearTimeout(abortTimer);
          });
        if (keepAlive) keepAlive(late);
      }
      const reads = await caches.open(API);
      const cached = await reads.match(key);
      if (cached) return cached;
      throw error;
    }
  }

  function isApiRead(pathname) {
    return API_PATTERNS.some(function (pattern) {
      return pattern.test(pathname);
    });
  }

  self.addEventListener("install", function (event) {
    event.waitUntil(refreshShell([]));
  });

  self.addEventListener("activate", function (event) {
    event.waitUntil(
      cleanup().then(function () {
        return self.clients.claim();
      }),
    );
    // The cookies may have changed since install: replace the shell pages (a failed fetch keeps what install stored).
    event.waitUntil(refreshShell(RETRY_DELAYS_MS));
  });

  self.addEventListener("fetch", function (event) {
    const request = event.request;
    if (request.method !== "GET") return;
    const url = new URL(request.url);
    if (url.origin !== self.location.origin) return;
    if (request.headers.get("RSC") === "1" || url.searchParams.has("_rsc")) return;

    if (url.pathname.indexOf("/_next/static/") === 0) {
      event.respondWith(cacheFirst(request));
    } else if (request.mode === "navigate") {
      if (SHELL_PAGES.indexOf(normalize(url.pathname)) !== -1) {
        event.respondWith(shellNavigation(request, url));
      } else {
        event.respondWith(otherNavigation(request));
      }
    } else if (isApiRead(url.pathname)) {
      event.respondWith(
        apiRead(request, url, function (promise) {
          event.waitUntil(promise);
        }),
      );
    }
  });

  const MAX_WARM_READS = 8;

  /**
   * The page asks the worker to store the allowlisted reads it made before the worker controlled it. The worker fetches them itself,
   * so the page makes no request of its own at that moment. Only same-origin paths on the allowlist, with no query, at most eight.
   */
  async function warmReads(urls) {
    if (!Array.isArray(urls)) return;
    await Promise.all(
      urls.slice(0, MAX_WARM_READS).map(async function (raw) {
        if (typeof raw !== "string") return;
        let url;
        try {
          url = new URL(raw, self.location.origin);
        } catch {
          return;
        }
        if (url.origin !== self.location.origin || url.search || !isApiRead(url.pathname)) return;
        try {
          const request = new Request(url.href, {
            credentials: "same-origin",
            headers: { accept: "application/json" },
          });
          const response = await apiRead(request, url);
          if (response.body) await response.body.cancel();
        } catch {
          // offline or refused: it is stored the next time it is read through the worker
        }
      }),
    );
  }

  self.addEventListener("message", function (event) {
    const data = event.data;
    if (!data) return;
    if (data.type === "clear-user-data") {
      generation += 1;
      clearing = caches.delete(API).then(
        function () {},
        function () {},
      );
      // The shell pages are replaced, not deleted: a login or PIN page, a redirect or a failure keeps the old copy (isShellPage).
      // Both are awaited: the worker must live until the read cache is gone, even if the refill ends first (`clearing` never rejects).
      event.waitUntil(Promise.all([clearing, refreshShell(RETRY_DELAYS_MS)]));
    } else if (data.type === "warm-reads") {
      event.waitUntil(warmReads(data.urls));
    }
  });
  // Web push (ADR-051). A push carries only {v, type, venue, url}: the title comes from the type, the body is the venue's name, and a tap opens the
  // link on this site. Every push shows a notification (iOS withdraws the permission of a site that receives one silently); a payload this version
  // cannot read still shows a plain one. The link is used only when it is a path on this origin. Nothing here touches the caches.
  const PUSH_TITLES = {
    "reservation.request": "Nuova richiesta di prenotazione",
    "reservation.new": "Nuova prenotazione",
    "reservation.cancelled": "Prenotazione annullata dal cliente", // (da approvare)
    "reservation.request_cancelled": "Richiesta annullata dal cliente", // (da approvare)
    test: "Notifica di prova",
  };
  const PUSH_DEFAULT_URL = "/prenotazioni";

  function samePath(value) {
    return (
      typeof value === "string" &&
      value.charAt(0) === "/" &&
      value.charAt(1) !== "/" &&
      value.indexOf("\\") === -1 &&
      new URL(value, self.location.origin).origin === self.location.origin
    );
  }

  self.addEventListener("push", function (event) {
    let data = null;
    try {
      data = event.data ? event.data.json() : null;
    } catch {
      data = null;
    }
    const type = data && typeof data.type === "string" ? data.type : "";
    const title = Object.prototype.hasOwnProperty.call(PUSH_TITLES, type)
      ? PUSH_TITLES[type]
      : "Costì";
    const venue = data && typeof data.venue === "string" ? data.venue.slice(0, 100) : "";
    const url = data && samePath(data.url) ? data.url : PUSH_DEFAULT_URL;
    event.waitUntil(
      self.registration.showNotification(title, {
        body: venue,
        tag: type + "|" + url,
        // A later booking for the same day replaces the earlier notification but must still alert.
        renotify: true,
        data: { url: url },
      }),
    );
  });

  self.addEventListener("notificationclick", function (event) {
    event.notification.close();
    const wanted =
      event.notification.data && samePath(event.notification.data.url)
        ? event.notification.data.url
        : PUSH_DEFAULT_URL;
    const target = new URL(wanted, self.location.origin).href;
    event.waitUntil(
      self.clients.matchAll({ type: "window", includeUncontrolled: true }).then(function (windows) {
        for (let i = 0; i < windows.length; i += 1) {
          const client = windows[i];
          if (new URL(client.url).origin === self.location.origin && "focus" in client) {
            // A window this worker does not control cannot be navigated: then a new window opens on the link.
            return client
              .focus()
              .then(function (focused) {
                const win = focused || client;
                return win.navigate ? win.navigate(target) : null;
              })
              .then(function (moved) {
                return moved || self.clients.openWindow(target);
              })
              .catch(function () {
                return self.clients.openWindow(target);
              });
          }
        }
        return self.clients.openWindow(target);
      }),
    );
  });
})();
