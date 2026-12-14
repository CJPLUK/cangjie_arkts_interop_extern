package ohos_app_cangjie_entry.tests

import arkts_runtime.*

func step7Scenarios(): Array<(String, Scenario)> {
    [
        ("step7.jsThrowsBecomeForeignRuntimeException", { _, f => jsThrowsBecomeForeignRuntimeException(f) }),
        ("step7.ownExceptionsNotWrapped", { _, f => ownExceptionsNotWrapped(f) }),
        ("step7.usableAfterJSException", { _, f => usableAfterJSException(f) })
    ]
}

func step7OffThreadScenarios(): Array<(String, OffThreadScenario)> {
    [("step7.jsExceptionFromOtherThread", jsExceptionFromOtherThread)]
}

func jsThrowsBecomeForeignRuntimeException(fixtures: Array<E>): String {
    let thrower = fixture(fixtures, 0)
    func fails(what: String, fragment: String, block: () -> Any): String {
        expectThrows<ForeignRuntimeException>(what, fragment, block)
    }
    firstFailure([
        fails("thrower.boom()", "Error\nboom", { => thrower.boom() }),
        fails("thrower.throwString()", "message: boom string", { => thrower.throwString() }),
        fails("thrower.typeError()", "TypeError\nmissing is not callable", { => thrower.typeError() }),
        fails("thrower.failingGetter", "boom getter", { => thrower.failingGetter })
    ])
}

func ownExceptionsNotWrapped(fixtures: Array<E>): String {
    let target = fixture(fixtures, 0)
    firstFailure([
        expectThrows<ExternIndexedAccessException>("target[UInt8(1)]", "Unsupported ArkTS index type",
            { => target[UInt8(1)] }),
        expectThrows<ExternMemberAccessException>("target.nothing.x", "expect: object, given: undefined",
            { => target.nothing.x }),
        expectThrows<ExternFunctionAccessException>("target.num()", "ArkTS value is not a function",
            { => target.num() }),
        expectThrows<ExternConversionException>("Bool from a number", "Cannot convert ArkTS number to Bool",
            { => from<Bool>(target.num) })
    ])
}

func usableAfterJSException(fixtures: Array<E>): String {
    let thrower = fixture(fixtures, 0)
    let first = expectThrows<ForeignRuntimeException>("first call", "boom", { => thrower.boom() })
    let second = expectThrows<ForeignRuntimeException>("second call", "boom", { => thrower.boom() })
    firstFailure([
        first,
        second,
        expectEqual("thrower.calls", from<Float64>(thrower.calls), 2.0),
        expectEqual("toExtern", from<String>(to("still works")), "still works")
    ])
}

func jsExceptionFromOtherThread(): String {
    let json = ArkTSRuntime.global().JSON
    firstFailure([
        expectThrows<ForeignRuntimeException>("JSON.parse(\"{\")", "SyntaxError", { => json.parse("{") }),
        expectEqual("JSON.parse(\"1\") afterwards", from<Float64>(json.parse("1")), 1.0)
    ])
}
