// 自定义 bootstrap:canvaskit 用本地 web/canvaskit/,避免 gstatic CDN 抽风白屏
{{flutter_js}}
{{flutter_build_config}}

_flutter.loader.load({
  config: {
    canvasKitBaseUrl: "/canvaskit/",
  },
  serviceWorkerSettings: {
    serviceWorkerVersion: {{flutter_service_worker_version}}
  }
});
