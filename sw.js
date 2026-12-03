/* 클라이짐 회원관리 — 오프라인 캐시 (network-first: 온라인이면 항상 최신, 끊기면 캐시) */
var CACHE = "klygym-member-v11";
var ASSETS = ["./", "./index.html", "./membership/", "./membership/index.html", "./manifest.json", "./icon-192.png", "./icon-512.png", "./apple-touch-icon-180.png"];

self.addEventListener("install", function (e) {
  e.waitUntil(
    caches.open(CACHE).then(function (c) {
      return c.addAll(ASSETS).catch(function () {});
    }).then(function () { return self.skipWaiting(); })
  );
});

self.addEventListener("activate", function (e) {
  e.waitUntil(
    caches.keys().then(function (keys) {
      return Promise.all(keys.filter(function (k) { return k !== CACHE; }).map(function (k) { return caches.delete(k); }));
    }).then(function () { return self.clients.claim(); })
  );
});

self.addEventListener("fetch", function (e) {
  var req = e.request;
  if (req.method !== "GET") return;
  var url = new URL(req.url);
  if (url.origin !== self.location.origin) return;
  /* 운동 BGM(mp3)은 브라우저 캐시에 맡긴다 — Cache Storage에 음원을 쌓지 않는다 */
  if (url.pathname.indexOf("/bgm/") >= 0) return;
  /* 체험권 랜딩(/trial/)은 회원앱 캐시·오프라인 폴백과 무관하게 그대로 네트워크로 둔다 */
  if (url.pathname.indexOf("/trial/") >= 0) return;
  e.respondWith(
    fetch(req).then(function (res) {
      var copy = res.clone();
      caches.open(CACHE).then(function (c) { c.put(req, copy); }).catch(function () {});
      return res;
    }).catch(function () {
      return caches.match(req).then(function (hit) {
        return hit || caches.match("./index.html");
      });
    })
  );
});
