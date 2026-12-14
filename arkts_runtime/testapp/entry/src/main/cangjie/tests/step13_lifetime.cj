package ohos_app_cangjie_entry.tests

import arkts_runtime.*

func lifetimeScenarios(): Array<(String, Scenario)> {
    [
        ("lifetime.newScope", { _, f => newScopeBehavior(f) }),
        ("lifetime.repeatedRead", { _, f => repeatedRead(f) }),
        ("lifetime.textCopies", { _, f => textCopies(f) }),
        ("lifetime.userInterfaceOnScalar", { _, f => userInterfaceOnScalar(f) }),
        ("lifetime.optionImmediates", { _, f => optionImmediates(f) })
    ]
}

func newScopeBehavior(fixtures: Array<E>): String {
    let e = fixture(fixtures, 0)
    let kept = ArkTSRuntime.newScope {
        var last = e.a
        for (_ in 0..1000) { last = e.a }
        last
    }
    let thrown = try {
        ArkTSRuntime.newScope<Unit> {
            let _ = e.a
            throw IllegalStateException("inside newScope")
        }
        "no exception"
    } catch (x: IllegalStateException) { x.message }
    let nested = ArkTSRuntime.newScope {
        ArkTSRuntime.newScope { e.a.b.c }
    }
    firstFailure([
        expectEqual("value made inside, read after", number(kept.b.c), 42.0),
        expectEqual("body's exception", thrown, "inside newScope"),
        expectEqual("nested newScope", number(nested), 42.0)
    ])
}

func repeatedRead(fixtures: Array<E>): String {
    let e = fixture(fixtures, 0)
    let first = e.a
    let second = e.a
    let original = first
    e.a = e.a.b
    let changed = e.a
    e.a = original
    firstFailure([
        expectEqual("repeated read returns equal object", ArkTSRuntime.strictEqual(first, second), true),
        expectEqual("changed value", number(changed.c), 42.0),
        expectEqual("changed value differs from old", ArkTSRuntime.strictEqual(changed, first), false)
    ])
}

func textCopies(fixtures: Array<E>): String {
    let e = fixture(fixtures, 0)
    let s = e.str
    let lone = ArkTSRuntime.global().String.fromCharCode(55296.0)
    e.copy = s
    e.lone = lone
    let charCodeAt = ArkTSRuntime.global().String.prototype.charCodeAt.call
    firstFailure([
        expectEqual("text", from<String>(s), "h\u{e9}llo"),
        expectEqual("written back", from<String>(e.copy), "h\u{e9}llo"),
        expectEqual("lone surrogate round trip", number(charCodeAt(e.lone, 0.0)), 55296.0),
        expectEqual("copied string as an argument", from<String>(ArkTSRuntime.global().String(s)), "h\u{e9}llo")
    ])
}

interface UserShape { func area(): Float64 }

extend Float64 <: UserShape { public func area(): Float64 { this * this } }

func userInterfaceOnScalar(fixtures: Array<E>): String {
    let e = fixture(fixtures, 0)
    let shape = from<UserShape>(e.num)
    expectEqual("area of e.num as UserShape", shape.area(), 1.5 * 1.5)
}

func optionImmediates(fixtures: Array<E>): String {
    let e = fixture(fixtures, 0)
    let shown = { x: E =>
        e.copy = x
        from<String>(ArkTSRuntime.global().String(e.copy))
    }
    firstFailure([
        expectEqual("Some(1.5)", shown(to(Some(1.5))), "1.5"),
        expectEqual("None<Float64>", shown(to(None<Float64>)), "undefined"),
        expectEqual("Some(true)", shown(to(Some(true))), "true"),
        expectEqual("None<Bool>", shown(to(None<Bool>)), "undefined"),
        expectEqual("None<String>", shown(to(None<String>)), "undefined"),
        expectEqual("Some(text)", shown(to(Some("h\u{e9}"))), "h\u{e9}"),
        expectEqual("Some(Int32)", shown(to(Some(Int32(7)))), "7"),
        expectEqual("read back", from<?Float64>(to(Some(2.5))), Some(2.5)),
        expectEqual("written Some(1.5)", { => e.copy = Some(1.5); from<?Float64>(e.copy) }(), Some(1.5)),
        expectEqual("written None<Float64>", { => e.copy = None<Float64>; from<String>(ArkTSRuntime.global().String(e.copy)) }(), "undefined"),
        expectEqual("written Some(text)", { => e.copy = Some("h\u{e9}"); from<String>(e.copy) }(), "h\u{e9}"),
        expectEqual("written None<String>", { => e.copy = None<String>; from<String>(ArkTSRuntime.global().String(e.copy)) }(), "undefined"),
        expectEqual("argument Some(true)", from<String>(ArkTSRuntime.global().String(Some(true))), "true"),
        expectEqual("argument Some(text)", from<String>(ArkTSRuntime.global().String(Some("h\u{e9}"))), "h\u{e9}"),
        expectEqual("argument None<Bool>", from<String>(ArkTSRuntime.global().String(None<Bool>)), "undefined")
    ])
}
