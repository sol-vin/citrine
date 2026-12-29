// =============================================================================
// Wavellite Cross-Origin Isolation Service Worker (`coi-serviceworker.js`)
// =============================================================================
// Enables `SharedArrayBuffer` & `Atomics.wait` on static GitHub Pages and local
// HTTP servers by injecting `Cross-Origin-Opener-Policy: same-origin` and
// `Cross-Origin-Embedder-Policy: require-corp` ONLY on same-origin document
// navigations and Worker entry scripts, leaving binary `.wasm.gz`, `.zip`,
// module subresources, and external CORS fetches completely untouched.
// =============================================================================
'use strict';

if (typeof window === 'undefined') {
  self.addEventListener('install', () => self.skipWaiting());
  self.addEventListener('activate', (event) => event.waitUntil(self.clients.claim()));

  self.addEventListener('fetch', (event) => {
    const req = event.request;
    if (req.cache === 'only-if-cached' && req.mode !== 'same-origin') {
      return;
    }

    let url;
    try {
      url = new URL(req.url);
    } catch (_) {
      return;
    }

    // Only intercept same-origin document navigations and top-level Worker entry scripts.
    // All subresources (.wasm.gz, .zip, Emscripten .js, .css, .svg) and external CORS APIs
    // bypass the ServiceWorker directly so streaming, caching, and content decoding stay native.
    if (url.origin !== self.location.origin) {
      return;
    }
    const dest = req.destination || '';
    const needsIsolationHeaders =
      req.mode === 'navigate' ||
      dest === 'document' ||
      dest === 'iframe' ||
      dest === 'worker' ||
      dest === 'sharedworker' ||
      dest === 'audioworklet' ||
      dest === 'paintworklet';

    if (!needsIsolationHeaders) {
      return;
    }

    event.respondWith(
      fetch(req)
        .then((response) => {
          if (
            !response ||
            response.status === 0 ||
            response.type === 'opaque' ||
            response.status === 204 ||
            response.status === 205 ||
            (response.status >= 300 && response.status < 400)
          ) {
            return response;
          }

          const headers = new Headers(response.headers);
          // `fetch()` has already decoded any HTTP Content-Encoding on `response.body`.
          // Stripping encoding/length prevents double-decompression or length mismatch errors.
          headers.delete('content-encoding');
          headers.delete('content-length');
          headers.delete('transfer-encoding');

          headers.set('Cross-Origin-Opener-Policy', 'same-origin');
          headers.set('Cross-Origin-Embedder-Policy', 'require-corp');
          headers.set('Cross-Origin-Resource-Policy', 'same-origin');

          return new Response(response.body, {
            status: response.status,
            statusText: response.statusText,
            headers,
          });
        })
        .catch(() => fetch(req))
    );
  });
} else {
  (function registerCoiServiceWorker() {
    if (!window.isSecureContext || !('serviceWorker' in navigator)) return;
    const swUrl = new URL('./coi-serviceworker.js', window.location.href).href;

    if (window.crossOriginIsolated) {
      try { sessionStorage.removeItem('wavellite_coi_reloaded'); } catch (_) {}
      // Always check for coi-serviceworker updates bypassing HTTP max-age cache
      navigator.serviceWorker
        .register(swUrl, { updateViaCache: 'none' })
        .then((reg) => { try { reg.update(); } catch (_) {} })
        .catch(() => {});
      return;
    }

    let alreadyReloaded = false;
    try {
      alreadyReloaded = sessionStorage.getItem('wavellite_coi_reloaded') === '1';
    } catch (_) {}

    if (!alreadyReloaded) {
      window.__wavelliteCoiPromise = new Promise((resolve) => {
        let settled = false;
        let reloading = false;

        const finishWithoutReload = () => {
          if (settled || reloading) return;
          settled = true;
          clearTimeout(fallbackTimer);
          navigator.serviceWorker.removeEventListener('controllerchange', triggerReloadOnce);
          resolve();
        };

        const triggerReloadOnce = () => {
          if (settled || reloading) return;
          if (window.crossOriginIsolated) {
            finishWithoutReload();
            return;
          }
          try {
            if (sessionStorage.getItem('wavellite_coi_reloaded') === '1') {
              finishWithoutReload();
              return;
            }
            sessionStorage.setItem('wavellite_coi_reloaded', '1');
          } catch (_) {}
          reloading = true;
          window.__wavelliteReloading = true;
          clearTimeout(fallbackTimer);
          // Keep `__wavelliteCoiPromise` pending while unloading so the compiler
          // Worker never starts a 25 MB download that gets aborted mid-reload.
          window.location.reload();
        };

        const fallbackTimer = setTimeout(finishWithoutReload, 5000);
        navigator.serviceWorker.addEventListener('controllerchange', triggerReloadOnce);

        navigator.serviceWorker
          .register(swUrl, { updateViaCache: 'none' })
          .then((reg) => {
            try { reg.update(); } catch (_) {}
            if (reg.active && !navigator.serviceWorker.controller) {
              triggerReloadOnce();
              return;
            }
            const trackInstalling = (sw) => {
              if (!sw) return;
              sw.addEventListener('statechange', () => {
                if (sw.state === 'activated') {
                  triggerReloadOnce();
                }
              });
            };
            if (reg.installing || reg.waiting) {
              trackInstalling(reg.installing || reg.waiting);
            }
            reg.addEventListener('updatefound', () => trackInstalling(reg.installing));
          })
          .catch((err) => {
            console.warn('[WavelliteCOI] Service worker registration skipped:', err);
            finishWithoutReload();
          });
      });
    }
  })();
}
