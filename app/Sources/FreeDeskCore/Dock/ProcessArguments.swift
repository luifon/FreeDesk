import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// Reads the start arguments of a process with `sysctl` `KERN_PROCARGS2`.
///
/// This works for processes of the same user without any permission. The
/// Dock uses it to tell an instance of an app (for example a browser started
/// with its own profile folder) from the app's other processes.
public enum ProcessArguments {
    /// The arguments of `pid` without the executable path, or `nil` when the
    /// process does not exist or belongs to another user.
    public static func read(pid: Int32) -> [String]? {
        #if canImport(Darwin)
        var argMax: Int32 = 0
        var size = MemoryLayout<Int32>.size
        var mibMax: [Int32] = [CTL_KERN, KERN_ARGMAX]
        guard sysctl(&mibMax, 2, &argMax, &size, nil, 0) == 0, argMax > 0 else { return nil }

        var buffer = [UInt8](repeating: 0, count: Int(argMax))
        var length = buffer.count
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        let status = buffer.withUnsafeMutableBytes { raw in
            sysctl(&mib, 3, raw.baseAddress, &length, nil, 0)
        }
        guard status == 0 else { return nil }
        return parse(Array(buffer.prefix(length)))
        #else
        return nil
        #endif
    }

    /// Parses a `KERN_PROCARGS2` buffer: a 32-bit argument count (`argc`),
    /// the executable path, padding zero bytes, then `argc` zero-terminated
    /// strings (the first one is `argv[0]`), then the environment.
    ///
    /// Returns `argv[1...]`, or `nil` when the buffer is malformed.
    public static func parse(_ bytes: [UInt8]) -> [String]? {
        guard bytes.count >= 4 else { return nil }
        let argc = Int(UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 24)
        guard argc >= 0, argc < 1 << 16 else { return nil }
        var index = 4
        // Executable path.
        while index < bytes.count, bytes[index] != 0 { index += 1 }
        // Padding after the path.
        while index < bytes.count, bytes[index] == 0 { index += 1 }

        var args: [String] = []
        while args.count < argc, index < bytes.count {
            let start = index
            while index < bytes.count, bytes[index] != 0 { index += 1 }
            args.append(String(decoding: bytes[start..<index], as: UTF8.self))
            index += 1
        }
        guard args.count == argc else { return nil }
        return Array(args.dropFirst())
    }
}
