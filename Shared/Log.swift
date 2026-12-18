//
//  Log.swift
//  FanGuard
//
//  Unified logging with public message text (NSLog content is redacted as <private>).
//  View with: log stream --predicate 'subsystem == "app.fanguard"'
//

import os

private let logger = Logger(subsystem: "app.fanguard", category: "fanguard")

func fgLog(_ message: String) {
    logger.notice("\(message, privacy: .public)")
}
