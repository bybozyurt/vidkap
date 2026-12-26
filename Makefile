.PHONY: app test test-tools test-browser install clean

# Builds dist/VidKap.app.
app:
	./scripts/build-app.sh release dist

# Fast tests, no network and no tools needed.
test:
	swift test --skip RealToolTests --skip LostConnectionTests

# The same plus real downloads with yt-dlp and ffmpeg from a local test site.
test-tools:
	./scripts/with-test-site.sh swift test --skip LostConnectionTests
	VIDKAP_TEST_OFFLINE=1 ./scripts/with-test-site.sh swift test --skip-build --filter LostConnectionTests

# Drives a Chrome of its own (never yours) with the extension and the debug app, on a local test site.
test-browser:
	./e2e/make-media.sh e2e/.media
	./scripts/build-app.sh debug .build/debug-app
	node --test e2e/run.mjs

# Opened without this terminal's environment, which may hold secrets, as if from the Dock.
install: app
	@! pgrep -f /Applications/VidKap.app/Contents/MacOS/VidKap >/dev/null || { echo "VidKap açık. Önce uygulamadan çık (⌘Q)."; exit 1; }
	rm -rf /Applications/VidKap.app
	cp -R dist/VidKap.app /Applications/
	env -i HOME="$$HOME" /usr/bin/open /Applications/VidKap.app

clean:
	rm -rf .build dist e2e/.media

# The file for a GitHub release.
package:
	UNIVERSAL=1 ./scripts/build-app.sh release dist
	rm -f dist/VidKap.zip
	ditto -c -k --keepParent --norsrc dist/VidKap.app dist/VidKap.zip
