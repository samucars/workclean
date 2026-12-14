import AppKit

// `WorkCleanBar --helper scan|clean` is the short-lived child that does the
// heavy work (see Helper.swift); it never touches the window server.
let arguments = CommandLine.arguments
if arguments.count >= 2, arguments[1] == "--helper" {
    Helper.run(Array(arguments.dropFirst(2)))
}

let application = NSApplication.shared
let controller = AppController()
application.delegate = controller
// No Dock icon and no main menu, also when run outside a bundle (LSUIElement covers the bundle).
application.setActivationPolicy(.accessory)
application.run()
