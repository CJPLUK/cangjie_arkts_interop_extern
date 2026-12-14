package ohos_app_cangjie_entry.tests

func step0Scenarios(): Array<(String, Scenario)> {
    [
        ("step0.trivial", { _, _ => "" }),
        ("step0.readFixture", { _, f => readFixture(f) }),
        ("step0.writeFixture", { _, f => writeFixture(f) }),
        ("step0.reportsFailure", { _, _ => expectEqual("deliberate", 1, 2) }),
        ("step0.reportsException", { _, _ => throw IllegalStateException("deliberate") }),
        ("step0.expectThrowsHelper", { _, _ => expectThrowsHelper() })
    ]
}

func expectThrowsHelper(): String {
    firstFailure([
        expectEqual("matching exception",
            expectThrows<IllegalStateException>("x", "boom", { => throw IllegalStateException("boom") }), ""),
        expectEqual("no exception",
            expectThrows<IllegalStateException>("x", "boom", { => 42 }), "x: expected an exception, returned 42"),
        expectEqual("wrong type",
            expectThrows<IllegalStateException>("x", "boom", { => throw IllegalArgumentException("boom") }),
            "x: wrong exception 'IllegalArgumentException: boom'"),
        expectEqual("wrong message",
            expectThrows<IllegalStateException>("x", "boom", { => throw IllegalStateException("bang") }),
            "x: expected 'boom' in 'IllegalStateException: bang'")
    ])
}

func readFixture(fixtures: Array<E>): String {
    let rect = fixture(fixtures, 0)
    firstFailure([
        expectEqual("width", number(rect.width), 3.0),
        expectEqual("height", number(rect.height), 4.0)
    ])
}

func writeFixture(fixtures: Array<E>): String {
    let rect = fixture(fixtures, 0)
    rect.width = 5.0
    ""
}
