import Foundation

/// The nearest ancestor process that isn't a shell, e.g. "claude" or "codex".
/// Programs can rename themselves, so this is a hint for the release log only.
func requesterName() -> String {
    let shells: Set<String> = ["sh", "bash", "zsh", "fish", "dash", "env", "timeout", "login", "sudo", "xargs", "nice", "nohup"]
    var pid = getppid()
    var name = processName(pid) ?? "unknown"
    for _ in 0..<8 {
        guard let current = processName(pid) else { break }
        name = current
        if !shells.contains(current.lowercased()) { break }
        let parent = parentPID(pid)
        if parent <= 1 { break }
        pid = parent
    }
    return name
}

private func kinfo(_ pid: pid_t) -> kinfo_proc? {
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
    return info
}

private func processName(_ pid: pid_t) -> String? {
    guard var info = kinfo(pid) else { return nil }
    let name = withUnsafePointer(to: &info.kp_proc.p_comm) {
        $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXCOMLEN) + 1) { String(cString: $0) }
    }
    return name.isEmpty ? nil : name
}

private func parentPID(_ pid: pid_t) -> pid_t {
    kinfo(pid)?.kp_eproc.e_ppid ?? 0
}
