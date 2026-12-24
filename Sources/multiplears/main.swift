import AudioIO
import Darwin
import EngineCore
import Foundation

let usage = """
Usage:
  multiplears list
  multiplears serve --device <name or UID> [--device ...] [--duration seconds]
  multiplears play --device <name or UID> [--gain 0..1] [--delay ms] [--device ...]
                   [--source system|tone] [--buffer ms] [--duration seconds]

serve adds a "Multiplears" output to the system sound list and shares while it is selected.
--gain and --delay apply to the --device before them.
While it plays, type: gain <device number> <0..1>, delay <device number> <ms>, status, quit
"""

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func say(_ message: String) {
    print(message)
    fflush(stdout)
}

func list() throws {
    for device in try OutputDevice.all() {
        let kind = device.isBluetooth ? "Bluetooth" : device.isBuiltIn ? "Built-in" : "Other"
        say("\(device.name)  [\(kind), \(Int(device.sampleRate)) Hz]\n    UID: \(device.printableUID)")
    }
}

func play(_ arguments: [String]) throws {
    var requests: [OutputRequest] = []
    var kind = SourceKind.system
    var buffer = 0.06
    var duration: Double?

    var rest = arguments[...]
    while let option = rest.popFirst() {
        guard let value = rest.popFirst() else { fail("\(option) needs a value\n\n\(usage)") }
        func number(_ range: ClosedRange<Double>) -> Double {
            guard let number = Double(value), range.contains(number) else {
                fail("\(option) must be between \(range.lowerBound) and \(range.upperBound)")
            }
            return number
        }
        switch option {
        case "--device":
            let device = try OutputDevice.find(value)
            if requests.contains(where: { $0.device.uid == device.uid }) { fail("\(device.name) is listed twice") }
            requests.append(OutputRequest(device: device))
        case "--gain", "--delay":
            guard !requests.isEmpty else { fail("\(option) must follow a --device") }
            if option == "--gain" {
                requests[requests.count - 1].gain = number(0...1)
            } else {
                requests[requests.count - 1].delaySeconds = number(0...1000) / 1000
            }
        case "--buffer": buffer = number(10...500) / 1000
        case "--duration": duration = number(1...86_400)
        case "--source":
            switch value {
            case "system": kind = .system
            case "tone": kind = .tone
            default: fail("--source must be system or tone")
            }
        default: fail("Unknown option \(option)\n\n\(usage)")
        }
    }
    guard !requests.isEmpty else { fail("Name at least one --device\n\n\(usage)") }

    let lock = kind == .system ? try CaptureLock() : nil

    let session = Session(kind: kind, requests: requests, bufferSeconds: buffer, log: say)
    try session.start()
    say("Playing on \(requests.map(\.device.name).joined(separator: ", ")). Press Ctrl-C to stop.")

    func finish() -> Never {
        session.status.forEach(say)
        session.stop()
        exit(0)
    }

    // Everything below runs on the main queue, so the session needs no locks.
    var sources: [DispatchSourceProtocol] = []
    // A suspended process would keep other apps muted, so Ctrl-Z ends playback too. Ignoring
    // SIGTTIN and SIGTTOU lets the program run in the background without being suspended.
    signal(SIGTTIN, SIG_IGN)
    signal(SIGTTOU, SIG_IGN)
    for signalNumber in [SIGINT, SIGTERM, SIGHUP, SIGQUIT, SIGTSTP] {
        signal(signalNumber, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: .main)
        source.setEventHandler { finish() }
        source.resume()
        sources.append(source)
    }

    let started = DispatchTime.now().uptimeNanoseconds
    var ticks = 0
    let timer = DispatchSource.makeTimerSource(queue: .main)
    timer.schedule(deadline: .now() + 1, repeating: 1)
    timer.setEventHandler {
        ticks += 1
        session.tick(elapsed: 1)
        if ticks % 10 == 0 { session.status.forEach(say) }
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - started) / 1e9
        if let duration, elapsed >= duration { finish() }
    }
    timer.resume()
    sources.append(timer)

    Thread.detachNewThread {
        while let line = readLine() {
            let words = line.split(separator: " ").map(String.init)
            DispatchQueue.main.async {
                switch (words.first, words.count) {
                case ("quit", 1): finish()
                case ("status", 1): session.status.forEach(say)
                case ("gain", 3), ("delay", 3):
                    guard let index = Int(words[1]), (1...requests.count).contains(index), let value = Double(words[2]) else {
                        return say("Example: \(words[0]) 1 \(words[0] == "gain" ? "0.5" : "80")")
                    }
                    if words[0] == "gain" { session.setGain(index - 1, value) } else { session.setDelay(index - 1, seconds: value / 1000) }
                case (nil, _): break
                default: say("Commands: gain <n> <0..1>, delay <n> <ms>, status, quit")
                }
            }
        }
    }
    withExtendedLifetime((sources, lock)) { dispatchMain() }
}

/// Shares audio whenever "Multiplears" is the output chosen in the system sound list.
func serve(_ arguments: [String]) throws {
    var devices: [OutputDevice] = []
    var duration = Double.infinity
    var rest = arguments[...]
    while let option = rest.popFirst() {
        guard let value = rest.popFirst() else { fail("\(option) needs a value\n\n\(usage)") }
        switch option {
        case "--device": devices.append(try OutputDevice.find(value))
        case "--duration":
            guard let seconds = Double(value), seconds >= 1 else { fail("--duration must be at least 1") }
            duration = seconds
        default: fail("Unknown option \(option)\n\n\(usage)")
        }
    }
    let wanted = devices.map(\.uid)
    guard !wanted.isEmpty, Set(wanted).count == wanted.count else { fail("Name each --device once\n\n\(usage)") }

    let lock = try CaptureLock()
    let output = try SystemOutput(members: wanted)
    var follower = SelectionFollower()
    var session: Session?
    say("Choose \"Multiplears\" in the sound list. Press Ctrl-C to stop.")

    func finish() -> Never {
        // The entry goes last: until then macOS plays to the headphones, not the speakers.
        session?.stop()
        output.remove()
        exit(0)
    }

    var sources: [DispatchSourceProtocol] = []
    signal(SIGTTIN, SIG_IGN)
    signal(SIGTTOU, SIG_IGN)
    for signalNumber in [SIGINT, SIGTERM, SIGHUP, SIGQUIT, SIGTSTP] {
        signal(signalNumber, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: .main)
        source.setEventHandler { finish() }
        source.resume()
        sources.append(source)
    }

    let interval = 0.5
    var elapsed = 0.0
    let timer = DispatchSource.makeTimerSource(queue: .main)
    timer.schedule(deadline: .now(), repeating: interval)
    timer.setEventHandler {
        elapsed += interval
        if elapsed >= duration { finish() }
        guard let all = try? OutputDevice.all() else { return }
        let present = Set(all.map(\.uid))
        do {
            switch follower.update(selected: output.isSelected, sharing: session != nil, wanted: Set(wanted),
                                   present: present, elapsed: interval) {
            case .none: break
            case .start:
                let requests = all.filter { wanted.contains($0.uid) }.map { OutputRequest(device: $0) }
                let new = Session(kind: .system, requests: requests, bufferSeconds: 0.06, log: say)
                try new.start()
                session = new
                say("Multiplears selected, sharing.")
            case .stop:
                session?.stop()
                session = nil
                say("Another output selected, sharing stopped.")
            case .reselect:
                try output.select()
                say("Output changed with the headphones, selecting Multiplears again.")
            }
            // A pair that was missing at the start joins when it appears.
            if let session, !present.intersection(wanted).isSubset(of: session.requestedUIDs) {
                let requests = session.requests + all.filter {
                    wanted.contains($0.uid) && !session.requestedUIDs.contains($0.uid)
                }.map { OutputRequest(device: $0) }
                try session.setOutputs(requests)
            }
        } catch {
            say("\(error)")
        }
        session?.tick(elapsed: interval)
    }
    timer.resume()
    sources.append(timer)
    withExtendedLifetime((sources, lock)) { dispatchMain() }
}

let arguments = Array(CommandLine.arguments.dropFirst())
do {
    switch arguments.first {
    case "list": try list()
    case "serve": try serve(Array(arguments.dropFirst()))
    case "play": try play(Array(arguments.dropFirst()))
    default: fail(usage)
    }
} catch {
    fail("\(error)")
}
