// Portal E2E hook (A19). ~six lines. No-op unless a test marks the page first
// by setting window.__MYCLICK_PORTAL_E2E__ before this script runs. Real admins
// never see a change — the marker is absent in production and local browsing.
(function () {
  if (!globalThis.__MYCLICK_PORTAL_E2E__) return;
  globalThis.__MYCLICK_PORTAL_TEST__ = { version: 1 };
})();
