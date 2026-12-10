import Testing
@testable import FreeDeskCore

@Suite("Bringing Settings forward")
struct ActivationRequestTests {
    @Test("Activated, then the user switched away: no retry")
    func userSwitchedAway() {
        var r = ActivationRequest()
        r.sent()
        r.didBecomeActive()
        // The user switched to another app before the check: FreeDesk is not
        // active now, but it was; the check must not take focus back.
        #expect(r.check() == .done)
    }

    @Test("Never activated: one retry, then it gives up")
    func neverActivated() {
        var r = ActivationRequest()
        r.sent()
        #expect(r.check() == .retry)
        r.sent()
        #expect(r.check() == .giveUp)
    }
}
