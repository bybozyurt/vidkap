import Foundation
import Testing
import VidKapBridge

@Suite struct AppPathsTests {
    @Test func keepsEverythingInOneFolderWhenTesting() {
        let paths = AppPaths.standard(environment: ["VIDKAP_HOME": "/tmp/vidkap-test"])
        for place in [paths.work, paths.history, paths.preferences, paths.socket, paths.chromeExtension, paths.downloads] {
            #expect(place.path.hasPrefix("/tmp/vidkap-test/"))
        }
    }

    @Test func savesToTheDownloadsFolderOtherwise() {
        let paths = AppPaths.standard(environment: [:])
        #expect(paths.downloads == .downloadsDirectory)
        #expect(paths.base.path.hasSuffix("/Library/Application Support/VidKap"))
    }
}
