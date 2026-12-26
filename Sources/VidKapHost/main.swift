// Chrome starts this helper when the extension wants to talk to VidKap. It carries bytes between
// Chrome (standard input and output) and the app (a socket), and opens the app if it is closed.
import Darwin
import Foundation
import VidKapBridge

signal(SIGPIPE, SIG_IGN)

func openApp() {
    let bundle = Bundle.main.bundleURL
    guard bundle.pathExtension == "app" else { return }
    let open = Process()
    open.executableURL = URL(filePath: "/usr/bin/open")
    // -g: stay behind the browser, the user is watching a video.
    open.arguments = ["-g"]
    // An app opened this way does not inherit the environment, and tests must stay in their own folder.
    if AppPaths.isOverridden { open.arguments! += ["--env", "VIDKAP_HOME=\(AppPaths.standard().base.path)"] }
    open.arguments!.append(bundle.path)
    try? open.run()
    open.waitUntilExit()
}

func connectToApp() -> Int32? {
    let path = AppPaths.standard().socket.path
    if let connection = UnixSocket.connect(to: path) { return connection }
    openApp()
    let deadline = Date.now.addingTimeInterval(15)
    while Date.now < deadline {
        usleep(100_000)
        if let connection = UnixSocket.connect(to: path) { return connection }
    }
    return nil
}

func carry(from source: Int32, to destination: Int32) {
    while true {
        let data = UnixSocket.read(from: source)
        guard !data.isEmpty, UnixSocket.write(data, to: destination) else { return }
    }
}

guard let app = connectToApp() else {
    UnixSocket.write(frameMessage(Data(#"{"event":"unreachable"}"#.utf8)), to: STDOUT_FILENO)
    exit(1)
}

Thread.detachNewThread {
    carry(from: STDIN_FILENO, to: app)
    // The extension disconnected; let the app finish its side, which ends the loop below.
    shutdown(app, SHUT_WR)
}
carry(from: app, to: STDOUT_FILENO)
exit(0)
