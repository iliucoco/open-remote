// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

{{flutter_js}}
{{flutter_build_config}}

const startup = document.getElementById("startup");
const startupStatus = document.getElementById("startup-status");

function startupFailed(error) {
  console.error("Flutter startup failed", error);
  if (startup) {
    startup.classList.add("failed");
    startupStatus.textContent = "加载失败, 请检查网络后重试";
  }
}

window.addEventListener("flutter-first-frame", () => startup?.remove(), { once: true });

_flutter.loader.load({
  serviceWorkerSettings: {
    serviceWorkerVersion: {{flutter_service_worker_version}}
  },
  onEntrypointLoaded: async (initializer) => {
    try {
      if (startup) startupStatus.textContent = "正在准备渲染引擎和字体";
      const runner = await initializer.initializeEngine();
      if (startup) startupStatus.textContent = "正在打开界面";
      await runner.runApp();
    } catch (error) {
      startupFailed(error);
    }
  }
}).catch(startupFailed);
