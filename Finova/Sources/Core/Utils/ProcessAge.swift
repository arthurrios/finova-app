//
//  ProcessAge.swift
//  Finova
//
//  How long this process has run. In the scene logs it tells a new process (iOS ended the app and
//  started it again: a few seconds) from a new scene in a live process (minutes or hours).
//

import Darwin
import Foundation

enum ProcessAge {
    /// When the kernel started this process. Falls back to the first use if the kernel says nothing.
    static let startedAt: Date = {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return Date() }
        let start = info.kp_proc.p_un.__p_starttime
        return Date(timeIntervalSince1970: TimeInterval(start.tv_sec) + TimeInterval(start.tv_usec) / 1_000_000)
    }()

    static func seconds(now: Date = Date()) -> Int { max(0, Int(now.timeIntervalSince(startedAt))) }

    /// "pid 123, up 45 s".
    static var summary: String { "pid \(getpid()), up \(seconds()) s" }
}
