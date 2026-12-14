import AppKit

// `WorkCleanBar --helper scan|clean` is the short-lived child that does the
// heavy work (see Helper.swift); it never touches the window server.
let arguments = CommandLine.arguments
if arguments.count >= 2, arguments[1] == "--helper" {
    Helper.run(Array(arguments.dropFirst(2)))
}

// Draw the popover's backing store on the CPU. Otherwise Core Animation
// renders partial window updates on the GPU: the first sizeable one (any
// confirmation screen) built a Metal context, ~50 MB for about a second,
// and ~5 MB of it stayed after the popover closed. A 500 × 560 popover
// draws in well under a frame on the CPU. Must be set before AppKit starts.
setenv("CA_ACCEL_BACKING", "0", 0)

let application = NSApplication.shared
let controller = AppController()
application.delegate = controller
// No Dock icon and no main menu, also when run outside a bundle (LSUIElement covers the bundle).
application.setActivationPolicy(.accessory)
application.run()
