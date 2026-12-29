import Darwin
import DuoIPC
import Foundation

let help = """
Usage: duo <command>

The app starts in the background if it isn't running. Coordinates are CSS pixels in the page's viewport.

Page
  open <url>                       Load a site, localhost:3000, :3000 or duo://demo
  back | forward | reload
  tabs                             Open tabs as JSON; tabs show|hide for Safari's overview
  tab <number>                     Switch to a tab
  tab new [url] | tab close [number]
  wait [selector]                  Wait for loading to finish, or for an element to appear
  state                            URL, pose, viewport and keyboard as JSON
  inspect                          Interactive elements with selectors and positions as JSON
  text                             The page's visible text
  eval <javascript>                Run JavaScript in the page's console and print the result; await works
  console [clear]                  Console output and errors since the page was opened

  inspect, text, eval and console take --tab <number> to reach a tab that isn't on screen.

Touch
  tap <selector> | tap <x> <y>     Tap with a real click
  hold <selector> [milliseconds]   Press and hold
  swipe <selector> up|down|left|right [distance]
  swipe <x1> <y1> <x2> <y2>        Drag a finger, with momentum
  scroll <selector> | scroll <dx> <dy>

Forms
  fill <selector> <text>           Replace a field's contents; dates as 2027-01-31
  select <selector> <option>...    Choose from a dropdown
  upload <selector> <file>...
  focus <selector>                 Focus a field and raise the keyboard
  type <text>                      Type into the focused field
  key <key>                        A character, Enter, Backspace, Tab, shift+Tab, Escape, Space, ArrowDown...
  dismiss-keyboard
  dialog [accept [text]|dismiss]   Answer the page's alert, confirm or prompt

  A selector is CSS, 'text=Sign in' for the words on something, or 'iframe >> button' to go
  inside a frame or shadow root.

Passwords
  Test sign-ins, kept in plain text. The person can edit them in Settings too.

  passwords [site]                 Saved sign-ins as JSON, with their passwords
  passwords add <site> <name> [password]
                                   Save one, or change its password; makes up a strong one if you leave it out
  passwords remove <site> [name]
  passwords use [name]             Fill in the focused sign-in form, as the bar above the keyboard does,
                                   or accept the strong password the phone is offering
  passwords save | dismiss         Answer the card on the phone; see passwordCard in state
  passwords generate               Print a strong password

Phone
  device [duo|iphone-13]           Which phone; keeps the open tabs
  pose closed|book|open|split      iPhone Duo only
  fold <0-180>                     Hinge angle in degrees, iPhone Duo only
  rotate portrait|landscape
  look <yaw> <pitch>               Turn the phone; look 0 0 faces front
  toolbar expanded|minimised       Safari's bar, which sets svh or lvh

Capture
  screenshot <file.png>            The phone, on a transparent background
  screenshot --screen <file.png>   The display, flat, at 3x
  screenshot --website <file.png>  The visible page alone

  record start [file.mp4]          Film the phone; saves to the Desktop without a file name
  record stop                      Finish, and print where the recording is

  quit
"""

func fail(_ message: String, _ code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data(("duo: " + message + "\n").utf8))
    exit(code)
}

func isAbsent(_ error: NSError) -> Bool {
    if error.domain == NSPOSIXErrorDomain { return [ENOENT, ECONNREFUSED].contains(Int32(error.code)) }
    return error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError
}

func launch() throws {
    var size = UInt32(4096)
    var buffer = [CChar](repeating: 0, count: Int(size))
    _NSGetExecutablePath(&buffer, &size)
    let command = URL(fileURLWithPath: String(cString: buffer)).resolvingSymlinksInPath(), folder = command.deletingLastPathComponent()
    // Either inside the app, in Contents/Helpers, or beside it after a build.
    let app = folder.lastPathComponent == "Helpers" ? folder.deletingLastPathComponent().deletingLastPathComponent()
        : folder.appendingPathComponent("Duo Preview.app")
    guard FileManager.default.fileExists(atPath: app.path) else { fail("Duo Preview isn't running and wasn't found next to this command. Build it with scripts/build.") }
    let open = Process()
    open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    open.arguments = ["-g", app.path, "--args", "--background"]
    try open.run()
    open.waitUntilExit()
}

var arguments = Array(CommandLine.arguments.dropFirst())
if arguments.count > 2, arguments[0] == "--tab" { arguments = [arguments[2]] + arguments[..<2] + arguments[3...] }
guard let command = arguments.first, !["help", "--help", "-h"].contains(command) else {
    print(help)
    exit(0)
}
arguments.removeFirst()
// The app wants --tab first, but it reads naturally anywhere.
if ["inspect", "text", "eval", "console"].contains(command), let at = arguments.firstIndex(of: "--tab"), at + 1 < arguments.count {
    let pair = Array(arguments[at...at + 1])
    arguments.removeSubrange(at...at + 1)
    arguments = pair + arguments
}
if command == "screenshot" {
    var shot = "device"
    if let flag = arguments.first, ["--screen", "--website"].contains(flag) {
        shot = String(flag.dropFirst(2))
        arguments.removeFirst()
    }
    guard arguments.count == 1, !arguments[0].hasPrefix("--") else { fail("Usage: duo screenshot [--screen|--website] <file.png>", 2) }
    arguments = [shot, URL(fileURLWithPath: arguments[0]).standardizedFileURL.path]
}

if command == "record", arguments.count == 2, arguments[0] == "start" {
    arguments[1] = URL(fileURLWithPath: arguments[1]).standardizedFileURL.path
}

if command == "upload" {
    // Relative to where the terminal is, which the app doesn't know.
    arguments = arguments.prefix(1) + arguments.dropFirst().map { URL(fileURLWithPath: $0).standardizedFileURL.path }
}

let request = Request(command: command, arguments: arguments)
var started = false
let deadline = Date.now.addingTimeInterval(20)
while true {
    do {
        let reply = try IPC.exchange(request)
        guard reply.ok else { fail(reply.message) }
        if !reply.message.isEmpty { print(reply.message) }
        exit(0)
    } catch let error as NSError {
        guard isAbsent(error), command != "quit" else { fail(command == "quit" ? "Duo Preview isn't running." : error.localizedDescription) }
        guard Date.now < deadline else { fail("Duo Preview did not start.") }
        if !started {
            started = true
            do { try launch() } catch { fail(error.localizedDescription) }
        }
        usleep(150_000)
    }
}
