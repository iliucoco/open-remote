// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package signal

import (
	"crypto/sha256"
	"fmt"
	"io"
	"net/http"
	"os"
	"path"
	"regexp"
)

var webFontPath = regexp.MustCompile(`^/assets/packages/openremote_ui/assets/fonts/HarmonyOS_SansSC_(Regular|Medium|Semibold|Bold)[.]ttf$`)
var webRuntimePath = regexp.MustCompile(`^/(main[.]dart[.]js|canvaskit/((chromium|webparagraph)/)?canvaskit[.](js|wasm))$`)

func flutterWebHandler(dir string) http.Handler {
	files := http.FileServer(http.Dir(dir))
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		response := flutterResponse{ResponseWriter: w}
		font := webFontPath.MatchString(r.URL.Path)
		if !font && !webRuntimePath.MatchString(r.URL.Path) {
			files.ServeHTTP(response, r)
			return
		}

		root, err := os.OpenRoot(dir)
		if err != nil {
			http.NotFound(w, r)
			return
		}
		defer root.Close()
		name := r.URL.Path[1:]
		// OpenRoot confines the lookup, but still allows links within the tree.
		for parent := path.Dir(name); parent != "."; parent = path.Dir(parent) {
			info, err := root.Lstat(parent)
			if err != nil || !info.IsDir() {
				http.NotFound(w, r)
				return
			}
		}
		info, err := root.Lstat(name)
		if err != nil || !info.Mode().IsRegular() {
			http.NotFound(w, r)
			return
		}
		file, err := root.Open(name)
		if err != nil {
			http.NotFound(w, r)
			return
		}
		defer file.Close()
		if opened, err := file.Stat(); err != nil || !os.SameFile(info, opened) {
			http.NotFound(w, r)
			return
		}
		if r.URL.EscapedPath() == r.URL.Path {
			if font {
				response.cacheControl = "public, max-age=3600, must-revalidate"
				w.Header().Set("Content-Type", "font/ttf")
			} else {
				// Validate the actual bytes, even when a release preserves timestamps.
				// A weak tag also works across the proxy's content encodings.
				hash := sha256.New()
				if n, err := io.Copy(hash, io.NewSectionReader(file, 0, info.Size())); err != nil || n != info.Size() {
					http.Error(w, "cannot read web asset", http.StatusInternalServerError)
					return
				}
				w.Header().Set("ETag", fmt.Sprintf(`W/"%x"`, hash.Sum(nil)))
				response.cacheControl = "private, no-cache"
			}
		}
		http.ServeContent(response, r, name, info.ModTime(), file)
	})
}

type flutterResponse struct {
	http.ResponseWriter
	cacheControl string
}

func (w flutterResponse) WriteHeader(status int) {
	// ServeContent can remove Cache-Control on errors or return 412 directly.
	if w.cacheControl != "" && (status == http.StatusOK || status == http.StatusPartialContent || status == http.StatusNotModified) {
		w.Header().Set("Cache-Control", w.cacheControl)
	} else if status >= 400 {
		w.Header().Set("Cache-Control", "no-store")
	}
	w.ResponseWriter.WriteHeader(status)
}
