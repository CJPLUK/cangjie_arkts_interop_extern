package ohos_app_cangjie_entry.tests

import std.collection.*
import arkts_runtime.*

public type FailureMessage = String

type E = Extern<ArkTSRuntime>

type Scenario = (CPointer<Unit>, Array<E>) -> FailureMessage

public type OffThreadScenario = () -> FailureMessage

func allScenarios(): Array<(String, Scenario)> {
    concat([step0Scenarios(), step1Scenarios(), step2Scenarios(), step4Scenarios(), step5Scenarios(),
        step6Scenarios(), step7Scenarios(), step8Scenarios(), step9Scenarios(), step10Scenarios(), step12Scenarios()])
}

func concat<T>(groups: Array<Array<T>>): Array<T> {
    let all = ArrayList<T>()
    for (group in groups) {
        all.add(all: group)
    }
    all.toArray()
}

func allOffThreadScenarios(): Array<(String, OffThreadScenario)> {
    concat([step3OffThreadScenarios(), step4OffThreadScenarios(), step5OffThreadScenarios(), step6OffThreadScenarios(),
        step7OffThreadScenarios(), step8OffThreadScenarios(), step9OffThreadScenarios(), step10OffThreadScenarios()])
}

public func scenarioNames(): Array<String> {
    let names = ArrayList<String>(allScenarios().map({ entry => entry[0] }))
    names.add(all: allOffThreadScenarios().map({ entry => entry[0] }))
    names.toArray()
}

public func runScenario(env: CPointer<Unit>, name: String): FailureMessage {
    let fixtures = from<Array<E>>(ArkTSRuntime.global().__arkts_test_fixtures)
    for ((scenarioName, scenario) in concat([allScenarios(), lifetimeScenarios()])) {
        if (scenarioName == name) {
            return try {
                scenario(env, fixtures)
            } catch (e: Exception) {
                "unexpected exception ${e}"
            }
        }
    }
    "unknown scenario '${name}'"
}

public func runOffThreadScenario(name: String): FailureMessage {
    for ((scenarioName, scenario) in allOffThreadScenarios()) {
        if (scenarioName == name) {
            return try {
                scenario()
            } catch (e: Exception) {
                "unexpected exception ${e}"
            }
        }
    }
    "unknown scenario '${name}'"
}

func from<T>(e: E): T {
    ArkTSRuntime.fromExtern<T>(e)
}

func to<T>(value: T): E {
    ArkTSRuntime.toExtern(value)
}

func number(e: E): Float64 {
    from<Float64>(e)
}

func text(e: E): String {
    from<String>(e)
}

func payload(): E {
    Extern<ArkTSRuntime>(1)
}

func expectEqual<T>(what: String, actual: T, expected: T): String where T <: Equatable<T> & ToString {
    if (actual == expected) { "" } else { "${what}: expected ${expected}, got ${actual}" }
}

func expectThrows<X>(what: String, fragment: String, block: () -> Any): String where X <: Exception {
    try {
        let result = block()
        "${what}: expected an exception, returned ${(result as ToString)?.toString() ?? "a value"}"
    } catch (e: Exception) {
        match (e) {
            case _: X where e.toString().contains(fragment) => ""
            case _: X => "${what}: expected '${fragment}' in '${e}'"
            case _ => "${what}: wrong exception '${e}'"
        }
    }
}

func firstFailure(results: Array<String>): String {
    for (r in results) {
        if (!r.isEmpty()) { return r }
    }
    ""
}

func fixture(fixtures: Array<E>, index: Int64): E {
    if (index >= fixtures.size) {
        throw IllegalArgumentException("scenario expects fixture #${index}, got ${fixtures.size} fixtures")
    }
    fixtures[index]
}
