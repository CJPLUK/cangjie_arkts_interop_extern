package ohos_app_cangjie_entry.tests

import std.sync.*
import arkts_runtime.*

func step2Scenarios(): Array<(String, Scenario)> {
    [
        ("step2.runtimeIsBound", { _, _ => runtimeIsBound() }),
        ("step2.runtimeRebindThrows", { env, _ => runtimeRebindThrows(env) }),
        ("step2.concurrentRebindAllThrow", { env, _ => concurrentRebindAllThrow(env) })
    ]
}

const ALREADY_BOUND = "ArkTS runtime is already associated with a host ArkTS environment"

func runtimeIsBound(): String {
    expectEqual("ArkTSRuntime.isBound()", ArkTSRuntime.isBound(), true)
}

func runtimeRebindThrows(env: CPointer<Unit>): String {
    firstFailure([
        expectThrows<ArkTSContextAlreadyBoundException>("bind again", ALREADY_BOUND,
            { => ArkTSRuntime.bind(env) }),
        expectEqual("still bound", ArkTSRuntime.isBound(), true),
        expectEqual("still usable", number(to(7.0)), 7.0)
    ])
}

func concurrentRebindAllThrow(env: CPointer<Unit>): String {
    let threads = 8
    for (round in 0..50) {
        let outcomes = outcomesWithoutFutureGetBecauseOfSdkCompletionRace(threads) {
            try {
                ArkTSRuntime.bind(env)
                "a rebind succeeded"
            } catch (_: ArkTSContextAlreadyBoundException) {
                ""
            }
        }
        for (outcome in outcomes) {
            if (!outcome.isEmpty()) { return "round ${round}: ${outcome}" }
        }
    }
    expectEqual("still bound", ArkTSRuntime.isBound(), true)
}

func outcomesWithoutFutureGetBecauseOfSdkCompletionRace(threads: Int64, worker: () -> String): Array<String> {
    let barrier = Barrier(threads)
    let completed = SyncCounter(threads)
    let outcomes = Array<String>(threads, repeat: "worker did not complete")
    for (index in 0..threads) {
        spawn {
            try {
                barrier.wait()
                outcomes[index] = worker()
            } catch (e: Exception) {
                outcomes[index] = "unexpected exception ${e}"
            } catch (e: Error) {
                outcomes[index] = "unexpected error ${e}"
            } finally { completed.dec() }
        }
    }
    completed.waitUntilZero()
    outcomes
}
