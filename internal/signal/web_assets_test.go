// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package signal

import (
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestEmbeddedWebBundleAndAuthorizationPage(t *testing.T) {
	server := httptest.NewServer(NewServer(ServerConfig{}))
	defer server.Close()
	get := func(path string) (string, http.Header) {
		t.Helper()
		response, err := http.Get(server.URL + path)
		if err != nil {
			t.Fatal(err)
		}
		defer response.Body.Close()
		if response.StatusCode != http.StatusOK {
			t.Fatalf("%s: HTTP %d", path, response.StatusCode)
		}
		data, err := io.ReadAll(response.Body)
		if err != nil {
			t.Fatal(err)
		}
		return string(data), response.Header
	}
	index, headers := get("/")
	if !strings.Contains(index, "flutter-web-dir") || headers.Get("Cache-Control") != "no-store" {
		t.Fatal("missing placeholder page or cache policy")
	}
	get("/icon-192.png")
	authorize, _ := get("/authorize")
	if !strings.Contains(authorize, "authorize.js") {
		t.Fatal("standalone authorization page changed")
	}
	get("/authorize.js")
	get("/authorize.css")
}

func TestFlutterWebIsServedAtRoot(t *testing.T) {
	dir := t.TempDir()
	if err := os.WriteFile(filepath.Join(dir, "index.html"), []byte("flutter-fixture"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "flutter_bootstrap.js"), []byte("fixture-script"), 0600); err != nil {
		t.Fatal(err)
	}
	broker := NewServer(ServerConfig{FlutterWebDirectory: dir})
	get := func(path string) *httptest.ResponseRecorder {
		t.Helper()
		rec := httptest.NewRecorder()
		broker.ServeHTTP(rec, httptest.NewRequest("GET", path, nil))
		if got := rec.Result().Header.Get("Cache-Control"); got != "no-store" {
			t.Errorf("%s: Cache-Control = %q", path, got)
		}
		return rec
	}
	root := get("/")
	if root.Code != 200 || root.Body.String() != "flutter-fixture" ||
		!strings.Contains(root.Header().Get("Content-Security-Policy"), "'wasm-unsafe-eval'") ||
		!strings.Contains(root.Header().Get("Content-Security-Policy"), "base-uri 'self'") {
		t.Fatal("Flutter app or policy missing at /")
	}
	if asset := get("/flutter_bootstrap.js"); asset.Code != 200 || asset.Body.String() != "fixture-script" {
		t.Fatal("Flutter script unavailable")
	}
	authorize := get("/authorize")
	if !strings.Contains(authorize.Body.String(), "authorize.js") ||
		strings.Contains(authorize.Header().Get("Content-Security-Policy"), "'wasm-unsafe-eval'") ||
		!strings.Contains(authorize.Header().Get("Content-Security-Policy"), "base-uri 'none'") {
		t.Fatal("QR approval page or its strict policy changed")
	}
	if css := get("/authorize.css"); css.Code != 200 {
		t.Fatal("QR approval styles unavailable")
	}
	for _, old := range []string{"/app", "/app/"} {
		if redir := get(old); redir.Code != http.StatusPermanentRedirect || redir.Header().Get("Location") != "/" {
			t.Fatalf("%s does not redirect to /", old)
		}
	}
	off := httptest.NewRecorder()
	NewServer(ServerConfig{}).ServeHTTP(off, httptest.NewRequest("GET", "/app/", nil))
	if off.Code != http.StatusNotFound {
		t.Fatal("app route unexpectedly enabled")
	}
}

const fontDir = "/assets/packages/openremote_ui/assets/fonts/"

func TestFlutterFontCache(t *testing.T) {
	dir := t.TempDir()
	if err := os.MkdirAll(filepath.Join(dir, fontDir), 0700); err != nil {
		t.Fatal(err)
	}
	handler := NewServer(ServerConfig{FlutterWebDirectory: dir})
	request := func(method, path, header, value string, status int) *httptest.ResponseRecorder {
		t.Helper()
		req := httptest.NewRequest(method, path, nil)
		if header != "" {
			req.Header.Set(header, value)
		}
		rec := httptest.NewRecorder()
		handler.ServeHTTP(rec, req)
		want := "public, max-age=3600, must-revalidate"
		if status >= 400 {
			want = "no-store"
		}
		if got := rec.Result().Header.Get("Cache-Control"); rec.Code != status || got != want {
			t.Fatalf("%s %s (%s): HTTP %d, Cache-Control %q, want %d, %q", method, path, header, rec.Code, got, status, want)
		}
		return rec
	}
	for _, weight := range []string{"Regular", "Medium", "Semibold", "Bold"} {
		path := fontDir + "HarmonyOS_SansSC_" + weight + ".ttf"
		request("GET", path, "", "", 404)
		if err := os.WriteFile(filepath.Join(dir, path), []byte("fixture"), 0600); err != nil {
			t.Fatal(err)
		}
		get := request("GET", path, "", "", 200)
		modified := get.Header().Get("Last-Modified")
		if get.Body.String() != "fixture" || modified == "" || get.Header().Get("Content-Type") != "font/ttf" {
			t.Fatalf("unexpected font response: %v", get.Header())
		}
		head := request("HEAD", path, "", "", 200)
		if head.Body.Len() != 0 || head.Header().Get("Content-Length") != "7" {
			t.Fatal("incorrect font HEAD response")
		}
		request("GET", path, "If-Modified-Since", modified, 304)
		request("GET", path, "If-Match", `"stale"`, 412)
		request("GET", path, "Range", "bytes=8-", 416)
		if part := request("GET", path, "Range", "bytes=1-3", 206); part.Body.String() != "ixt" {
			t.Fatal("incorrect partial font response")
		}
	}
}

func TestFlutterFontCacheExclusions(t *testing.T) {
	dir := t.TempDir()
	fonts := filepath.Join(dir, fontDir)
	if err := os.MkdirAll(fonts, 0700); err != nil {
		t.Fatal(err)
	}
	const regular = fontDir + "HarmonyOS_SansSC_Regular.ttf"
	handler := NewServer(ServerConfig{FlutterWebDirectory: dir})
	check := func(h http.Handler, path string) {
		t.Helper()
		rec := httptest.NewRecorder()
		h.ServeHTTP(rec, httptest.NewRequest("GET", path, nil))
		if got := rec.Result().Header.Get("Cache-Control"); got != "no-store" {
			t.Errorf("%s: HTTP %d, Cache-Control = %q", path, rec.Code, got)
		}
	}
	for _, path := range []string{
		regular, fontDir + "HarmonyOS_SansSC_Light.ttf", "/HarmonyOS_SansSC_Regular.ttf",
		"/version.json", "/main.dart.js.map", "/other.wasm", "/assets/FontManifest.json",
	} {
		if err := os.WriteFile(filepath.Join(dir, path), []byte("fixture"), 0600); err != nil {
			t.Fatal(err)
		}
		if path != regular {
			check(handler, path)
		}
	}
	check(NewServer(ServerConfig{}), regular)
	for _, path := range []string{
		"/admin", "/authorize", "/api/account", "/api/account/devices", "/api/compatibility",
		"/x/.." + regular, "/%2e" + regular, strings.Replace(regular, "Regular", "%52egular", 1),
	} {
		check(handler, path)
	}
	if err := os.Mkdir(filepath.Join(fonts, "HarmonyOS_SansSC_Bold.ttf"), 0700); err != nil {
		t.Fatal(err)
	}
	check(handler, fontDir+"HarmonyOS_SansSC_Bold.ttf")
	if err := os.Symlink(filepath.Base(regular), filepath.Join(fonts, "HarmonyOS_SansSC_Medium.ttf")); err != nil {
		t.Skipf("symlinks unavailable: %v", err)
	}
	check(handler, fontDir+"HarmonyOS_SansSC_Medium.ttf")
	if err := os.Rename(fonts, fonts+"-real"); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink("fonts-real", fonts); err != nil {
		t.Fatal(err)
	}
	check(handler, regular)
}

func TestFlutterRuntimeRevalidation(t *testing.T) {
	dir := t.TempDir()
	handler := NewServer(ServerConfig{FlutterWebDirectory: dir})
	for _, path := range []string{
		"/main.dart.js",
		"/canvaskit/canvaskit.js", "/canvaskit/canvaskit.wasm",
		"/canvaskit/chromium/canvaskit.js", "/canvaskit/chromium/canvaskit.wasm",
		"/canvaskit/webparagraph/canvaskit.js", "/canvaskit/webparagraph/canvaskit.wasm",
	} {
		t.Run(path, func(t *testing.T) {
			name := filepath.Join(dir, path)
			if err := os.MkdirAll(filepath.Dir(name), 0700); err != nil {
				t.Fatal(err)
			}
			request := func(method, etag string, status int) *httptest.ResponseRecorder {
				t.Helper()
				req := httptest.NewRequest(method, path, nil)
				if etag != "" {
					req.Header.Set("If-None-Match", etag)
				}
				rec := httptest.NewRecorder()
				handler.ServeHTTP(rec, req)
				want := "private, no-cache"
				if status == 404 {
					want = "no-store"
				}
				if got := rec.Result().Header.Get("Cache-Control"); rec.Code != status || got != want {
					t.Fatalf("%s: HTTP %d, Cache-Control %q, want %d, %q", method, rec.Code, got, status, want)
				}
				return rec
			}
			request("GET", "", 404)
			if err := os.WriteFile(name, []byte("first"), 0600); err != nil {
				t.Fatal(err)
			}
			get := request("GET", "", 200)
			tag := get.Header().Get("ETag")
			if tag == "" || get.Body.String() != "first" {
				t.Fatalf("missing validator or incorrect body: %v", get.Header())
			}
			for _, method := range []string{"GET", "HEAD"} {
				cached := request(method, tag, 304)
				if cached.Body.Len() != 0 || cached.Header().Get("ETag") != tag {
					t.Fatalf("%s: unexpected 304 response", method)
				}
			}
			// A release can replace a file without changing its length or timestamp.
			info, err := os.Stat(name)
			if err != nil {
				t.Fatal(err)
			}
			if err := os.WriteFile(name, []byte("later"), 0600); err != nil {
				t.Fatal(err)
			}
			if err := os.Chtimes(name, info.ModTime(), info.ModTime()); err != nil {
				t.Fatal(err)
			}
			updated := request("GET", tag, 200)
			if updated.Body.String() != "later" || updated.Header().Get("ETag") == tag {
				t.Fatal("stale runtime asset after replacement")
			}
		})
	}
}
