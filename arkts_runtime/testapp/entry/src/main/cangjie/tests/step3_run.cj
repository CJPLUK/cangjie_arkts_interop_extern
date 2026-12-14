package ohos_app_cangjie_entry.tests

import std.collection.*
import std.sync.*
import arkts_runtime.*

func step3OffThreadScenarios(): Array<(String, OffThreadScenario)> {
    [
        ("step3.runFromManyThreads", runFromManyThreads)
    ]
}

func runFromManyThreads(): String {
    let threads = 16
    let callsPerThread = 100
    let active = AtomicInt64(0)
    let overlaps = AtomicInt64(0)
    let echo = ArkTSRuntime.function { args =>
        if (active.fetchAdd(1) != 0) {
            overlaps.fetchAdd(1)
        }
        let id = args[0]
        active.fetchSub(1)
        id
    }
    let start = Barrier(threads)
    let futures = ArrayList<Future<String>>()
    for (id in 0..threads) {
        futures.add(spawn {
            start.wait()
            for (call in 0..callsPerThread) {
                let result = from<Int64>(echo(id))
                if (result != id) {
                    return "thread ${id} call ${call}: got ${result}"
                }
            }
            ""
        })
    }
    let failures = futures.toArray().map({ f => f.get() })
    firstFailure([
        firstFailure(failures),
        expectEqual("overlapping operations", overlaps.load(), 0)
    ])
}
