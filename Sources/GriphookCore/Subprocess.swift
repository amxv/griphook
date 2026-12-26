import Foundation
import os

public struct ProcessResult: Sendable {
    public let status: Int32
    public let stdout: Data
    public let stderr: Data

    public var stdoutText: String { String(decoding: stdout, as: UTF8.self) }
    public var stderrText: String { String(decoding: stderr, as: UTF8.self) }
}

/// Runs a program with captured stdout and stderr. stdin is `stdin` through a
/// pipe, or /dev/null. `fd3` is written to a pipe the child inherits as
/// descriptor 3. Either way a secret never appears in arguments or the environment.
public func runProcess(_ executable: String, _ arguments: [String], environment: [String: String], fd3: Data? = nil, stdin: Data? = nil) throws -> ProcessResult {
    var outPipe: [Int32] = [-1, -1]
    var errPipe: [Int32] = [-1, -1]
    var secretPipe: [Int32] = [-1, -1]
    var inPipe: [Int32] = [-1, -1]
    guard pipe(&outPipe) == 0, pipe(&errPipe) == 0 else { throw GriphookError.io("could not create pipes") }
    if fd3 != nil, pipe(&secretPipe) != 0 { throw GriphookError.io("could not create pipes") }
    if stdin != nil, pipe(&inPipe) != 0 { throw GriphookError.io("could not create pipes") }

    var actions: posix_spawn_file_actions_t? = nil
    posix_spawn_file_actions_init(&actions)
    defer { posix_spawn_file_actions_destroy(&actions) }
    if stdin != nil {
        posix_spawn_file_actions_adddup2(&actions, inPipe[0], 0)
    } else {
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
    }
    posix_spawn_file_actions_adddup2(&actions, outPipe[1], 1)
    posix_spawn_file_actions_adddup2(&actions, errPipe[1], 2)
    if fd3 != nil { posix_spawn_file_actions_adddup2(&actions, secretPipe[0], 3) }

    var attr: posix_spawnattr_t? = nil
    posix_spawnattr_init(&attr)
    defer { posix_spawnattr_destroy(&attr) }
    // Inherit only the descriptors set up above.
    posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT))

    var cArgs = ([executable] + arguments).map { strdup($0) } + [nil]
    var cEnv = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
    defer {
        cArgs.forEach { free($0) }
        cEnv.forEach { free($0) }
    }

    var pid: pid_t = 0
    let rc = posix_spawn(&pid, executable, &actions, &attr, &cArgs, &cEnv)
    close(outPipe[1])
    close(errPipe[1])
    if fd3 != nil { close(secretPipe[0]) }
    if stdin != nil { close(inPipe[0]) }
    guard rc == 0 else {
        close(outPipe[0]); close(errPipe[0])
        if fd3 != nil { close(secretPipe[1]) }
        if stdin != nil { close(inPipe[1]) }
        throw GriphookError.bitwarden("could not run \(executable): \(String(cString: strerror(rc)))")
    }

    // Ignore SIGPIPE from a child that exits without reading.
    if fd3 != nil || stdin != nil { signal(SIGPIPE, SIG_IGN) }
    if let fd3 {
        writeAll(fd3, to: secretPipe[1])
        close(secretPipe[1])
    }

    let group = DispatchGroup()
    let stderrData = OSAllocatedUnfairLock(initialState: Data())
    let errorFD = errPipe[0]
    if let stdin {
        // Written on another thread so a child that writes output before
        // reading all of its input cannot deadlock against us.
        let fd = inPipe[1]
        group.enter()
        DispatchQueue.global().async {
            writeAll(stdin, to: fd)
            close(fd)
            group.leave()
        }
    }
    group.enter()
    DispatchQueue.global().async {
        let data = readAll(errorFD)
        stderrData.withLock { $0 = data }
        group.leave()
    }
    let stdoutData = readAll(outPipe[0])
    group.wait()
    close(outPipe[0])
    close(errPipe[0])

    var status: Int32 = 0
    while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
    let exitCode: Int32 = (status & 0x7f) == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f)
    return ProcessResult(status: exitCode, stdout: stdoutData, stderr: stderrData.withLock { $0 })
}

private func writeAll(_ data: Data, to fd: Int32) {
    data.withUnsafeBytes { buffer in
        var offset = 0
        while offset < buffer.count {
            let n = write(fd, buffer.baseAddress! + offset, buffer.count - offset)
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { break }
            offset += n
        }
    }
}

private func readAll(_ fd: Int32) -> Data {
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 65536)
    while true {
        let n = read(fd, &buffer, buffer.count)
        if n > 0 {
            data.append(buffer, count: n)
        } else if n < 0 && errno == EINTR {
            continue
        } else {
            break
        }
    }
    return data
}

/// Runs a program attached to this terminal (for `bw login`).
public func runAttached(_ executable: String, _ arguments: [String], environment: [String: String]) throws -> Int32 {
    var cArgs = ([executable] + arguments).map { strdup($0) } + [nil]
    var cEnv = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
    defer {
        cArgs.forEach { free($0) }
        cEnv.forEach { free($0) }
    }
    var pid: pid_t = 0
    let rc = posix_spawn(&pid, executable, nil, nil, &cArgs, &cEnv)
    guard rc == 0 else { throw GriphookError.bitwarden("could not run \(executable): \(String(cString: strerror(rc)))") }
    var status: Int32 = 0
    while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
    return (status & 0x7f) == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f)
}
