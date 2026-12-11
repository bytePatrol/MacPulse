// ProcessArguments: names interpreter processes after the script they run, so the UI can
// show "node (server.js)" instead of several identical "node" rows.
//
// Privacy: only the argument list (argv) is read, never environment variables, and inline
// code (`node -e "…"`, `python -c "…"`) is never reported, since it may contain secrets.
import Foundation
import Darwin

/// Namespace for detecting interpreters and extracting their script name from argv.
enum ProcessArguments {
    // MARK: - Interpreter detection

    /// True for executables that run a script given as an argument (node, python3.11, ruby…).
    static func isInterpreter(_ name: String) -> Bool {
        ["node", "bun", "deno", "python", "ruby", "perl", "java", "php"].contains(name)
            || name.hasPrefix("python3")
    }

    /// The executable's file name ("node"), falling back to the process name.
    static func executableName(_ process: ProcessSample) -> String {
        process.executablePath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? process.name
    }

    // MARK: - Reading argv from the kernel

    /// Largest possible argument block (kern.argmax), used to size the read buffer.
    private static let argumentCapacity: Int = {
        var limit: Int32 = 0
        var size = MemoryLayout<Int32>.size
        var mib = [CTL_KERN, KERN_ARGMAX]
        guard sysctl(&mib, u_int(mib.count), &limit, &size, nil, 0) == 0, limit > 0 else { return 0 }
        return Int(limit)
    }()

    /// Reads `pid`'s argv with `sysctl(KERN_PROCARGS2)` and returns its script name.
    /// Returns nil for non-interpreters, unreadable processes, or no script argument.
    static func scriptName(pid: pid_t, executableName: String) -> String? {
        guard isInterpreter(executableName), argumentCapacity > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: argumentCapacity)
        var size = bytes.count
        var mib = [CTL_KERN, KERN_PROCARGS2, pid]
        let result = bytes.withUnsafeMutableBytes {
            sysctl(&mib, u_int(mib.count), $0.baseAddress, &size, nil, 0)
        }
        guard result == 0, size > MemoryLayout<Int32>.size else { return nil }
        var argc: Int32 = 0
        withUnsafeMutableBytes(of: &argc) { $0.copyBytes(from: bytes.prefix(MemoryLayout<Int32>.size)) }
        guard argc > 0, argc <= size else { return nil }
        var index = MemoryLayout<Int32>.size
        // Kernel format: argc, executable path, NUL padding, then argc argv
        // strings. Stop at argc so environment strings are never interpreted.
        while index < size && bytes[index] != 0 { index += 1 }
        while index < size && bytes[index] == 0 { index += 1 }
        var arguments: [String] = []
        for _ in 0..<argc {
            guard index < size else { return nil }
            let start = index
            while index < size && bytes[index] != 0 { index += 1 }
            guard index < size else { return nil }
            arguments.append(String(decoding: bytes[start..<index], as: UTF8.self))
            index += 1
        }
        return scriptName(in: arguments, executableName: executableName)
    }

    // MARK: - Parsing argv

    /// Finds the script in an interpreter's argv: the first positional argument after
    /// skipping options (and their values), or the module after `-m`. Returns only the file
    /// name ("cpu-load.ts"), and nil for inline code (`-e`, `-c`, `-p`) or stdin (`-`).
    static func scriptName(in arguments: [String], executableName: String) -> String? {
        guard isInterpreter(executableName) else { return nil }
        // Options whose next argument is a value, not the script.
        let takesOperand: Set<String> = [
            "-r", "--require", "--import", "--loader", "--experimental-loader", "--conditions", "-C",
            "-W", "-X", "-I", "-E", "--encoding", "-cp", "-classpath", "--class-path",
            "--module-path", "--add-opens", "--add-exports", "--add-reads", "--patch-module",
        ]
        var index = 1 // argv[0] is the interpreter, not its script.
        var positional = false
        while index < arguments.count {
            let argument = arguments[index]
            if !positional && argument == "--" { positional = true; index += 1; continue }
            if !positional && argument == "-m" {
                return index + 1 < arguments.count ? nonempty(arguments[index + 1]) : nil
            }
            if !positional && ["-e", "--eval", "-c", "-p", "--print"].contains(argument) {
                // Inline source is not a script identity and may contain secrets.
                return nil
            }
            if !positional && argument.hasPrefix("--eval=") { return nil }
            if !positional && takesOperand.contains(argument) { index += 2; continue }
            if !positional && argument.hasPrefix("-") {
                if argument == "-" { return nil } // stdin
                index += 1
                continue
            }
            if (executableName == "bun" || executableName == "deno") && ["run", "task"].contains(argument) {
                index += 1
                continue
            }
            return nonempty(URL(fileURLWithPath: argument).lastPathComponent)
        }
        return nil
    }

    /// nil for empty strings, so callers never get "" as a script name.
    private static func nonempty(_ value: String) -> String? { value.isEmpty ? nil : value }
}
