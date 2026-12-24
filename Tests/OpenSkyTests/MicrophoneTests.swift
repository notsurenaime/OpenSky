// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import Testing
@testable import OpenSky

@Test func missingMicrophoneIsNotOpened() {
    #expect(Capture(0, queue: DispatchQueue(label: "test")) {} == nil)
}
@Test @MainActor func brokenMicrophoneIsShown() {
    #expect(Session.trouble(.on) == nil)
    #expect(Session.trouble(.starting) == nil)
    #expect(Session.trouble(.off) == nil)
    #expect(Session.trouble(.silent) != nil)
    #expect(Session.trouble(.failed("x"))?.contains("x") == true)
}
