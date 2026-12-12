import Foundation

@MainActor
enum GreetingLogoSelftest {
    static func require(_ value: Bool, _ message: String) throws {
        if !value { throw NativeTaskFixture.Failure.assertion("Greeting logo: " + message) }
    }

    static func run() throws {
        try require(ConversationPresence.greetingFigure(companionThread: false) == .mark,
                    "a fresh ordinary chat greets with the Tandem logo")
        try require(ConversationPresence.greetingFigure(companionThread: true) == .companion,
                    "the companion's conversation keeps the companion's own figure")
        try require(ConversationPresence.replyFigure(companionThread: false) == .none, "replies in ordinary chats still carry no logo")

        try require(!GreetingHello.plays(nil, visible: true, greeted: []), "with no chat selected nothing plays")
        try require(GreetingHello.plays("fresh-a", visible: true, greeted: []), "a fresh chat's greeting says hello when it is seen")
        try require(!GreetingHello.plays("fresh-a", visible: false, greeted: []), "a greeting nobody can see yet doesn't play")
        try require(!GreetingHello.plays("fresh-a", visible: true, greeted: ["fresh-a"]), "the same fresh chat never says hello twice")

        var greeted: Set<String> = []
        let hidden = TandemMotionController(reduceMotion: false, manualClock: true)
        try require(!GreetingHello.greet("fresh-a", visible: false, controller: hidden, greeted: &greeted)
                    && hidden.activeSequence == nil && greeted.isEmpty,
                    "a greeting drawn in a hidden window queues nothing and spends nothing")
        hidden.isVisible = true
        try require(GreetingHello.greet("fresh-a", visible: true, controller: hidden, greeted: &greeted)
                    && hidden.activeSequence == GreetingHello.sequence, "when the greeting first becomes visible, Hello plays once")
        hidden.advance(by: 2)
        try require(hidden.pose == .rest && hidden.activeSequence == nil, "after Hello the logo returns to rest, with no idle loop")
        try require(!GreetingHello.greet("fresh-a", visible: true, controller: hidden, greeted: &greeted) && hidden.activeSequence == nil,
                    "being reported visible again, a redraw or a resize does not replay it")

        let second = TandemMotionController(reduceMotion: false, manualClock: true)
        second.isVisible = true
        try require(GreetingHello.greet("fresh-b", visible: true, controller: second, greeted: &greeted), "another new chat gets its own hello")
        second.advance(by: 0.5)
        let back = TandemMotionController(reduceMotion: false, manualClock: true)
        back.isVisible = true
        try require(!GreetingHello.greet("fresh-a", visible: true, controller: back, greeted: &greeted) && back.pose == .rest
                    && back.activeSequence == nil,
                    "going back to the first new chat mid-way through the second one's hello shows it at rest, with none of the other hello")

        var many: Set<String> = ["oldest"]
        for index in 0..<200 { many.insert("chat-\(index)") }
        try require(!GreetingHello.plays("oldest", visible: true, greeted: many),
                    "however many new chats are opened, an older empty chat never says hello again")

        let still = TandemMotionController(reduceMotion: true, manualClock: true)
        still.isVisible = true
        var stillGreeted: Set<String> = []
        GreetingHello.greet("fresh-c", visible: true, controller: still, greeted: &stillGreeted)
        try require(still.pose == .rest, "with Reduce Motion the logo stays at rest")
    }
}
