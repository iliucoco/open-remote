// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

package signal

import (
	"net/http"
	"os"
	"path"
	"regexp"
)

var webFontPath = regexp.MustCompile(`^/assets/packages/openremote_ui/assets/fonts/HarmonyOS_SansSC_(Regular|Medium|Semibold|Bold)[.]ttf$`)

func flutterWebHandler(dir string) http.Handler {
	files := http.FileServer(http.Dir(dir))
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		response := flutterResponse{ResponseWriter: w}
		if !webFontPath.MatchString(r.URL.Path) {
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
		response.publicFont = r.URL.EscapedPath() == r.URL.Path
		w.Header().Set("Content-Type", "font/ttf")
		http.ServeContent(response, r, name, info.ModTime(), file)
	})
}

type flutterResponse struct {
	http.ResponseWriter
	publicFont bool
}

func (w flutterResponse) WriteHeader(status int) {
	// ServeContent can remove Cache-Control on errors or return 412 directly.
	if w.publicFont && (status == http.StatusOK || status == http.StatusPartialContent || status == http.StatusNotModified) {
		w.Header().Set("Cache-Control", "public, max-age=3600, must-revalidate")
	} else if status >= 400 {
		w.Header().Set("Cache-Control", "no-store")
	}
	w.ResponseWriter.WriteHeader(status)
}
