package ohos_app_cangjie_entry.tests

import std.runtime.gc
import arkts_runtime.*

func step4Scenarios(): Array<(String, Scenario)> {
    [
        ("step4.retainedValueOutlivesScope", { _, _ => retainedValueOutlivesScope() }),
        ("step4.rejectsForeignPayload", { _, _ => rejectsForeignPayload() }),
        ("step4.keepObject", { _, f => keepObject(f) }),
        ("step4.checkKeptObject", { _, f => checkKeptObject(f) }),
        ("step4.dropKeptObject", { _, _ => dropKeptObject() }),
        ("step4.releaseManyHandles", { _, _ => releaseManyHandles() })
    ]
}

func step4OffThreadScenarios(): Array<(String, OffThreadScenario)> {
    [
        ("step4.retainedValueCrossesThreads", retainedValueCrossesThreads),
        ("step4.releaseHandlesFromOtherThread", releaseHandlesFromOtherThread)
    ]
}

const FOREIGN_PAYLOAD = "Extern payload was not produced by ArkTSRuntime"

func retainedValueOutlivesScope(): String {
    let (keptObject, keptString, keptBigInt, keptSymbol) = ArkTSRuntime.newScope {
        let o = ArkTSRuntime.object()
        o.marker = "kept"
        (o, to("héllo 🦀"), to(123456789), ArkTSRuntime.symbol(description: "kept symbol"))
    }
    for (_ in 0..10000) {
        ArkTSRuntime.newScope {
            let junk = ArkTSRuntime.object()
            junk.junk = "junk"
        }
    }
    gc(heavy: true)
    firstFailure([
        expectEqual("object marker", text(keptObject.marker), "kept"),
        expectEqual("string", text(keptString), "héllo 🦀"),
        expectEqual("bigint", from<Int64>(keptBigInt), 123456789),
        expectEqual("symbol description", text(ArkTSRuntime.global().String(keptSymbol)), "Symbol(kept symbol)")
    ])
}

func rejectsForeignPayload(): String {
    let notOurs = Extern<ArkTSRuntime>(42)
    firstFailure([
        expectThrows<ExternConversionException>("Extern(42).x", FOREIGN_PAYLOAD, { => notOurs.x }),
        expectThrows<ExternConversionException>("Extern(42) called", FOREIGN_PAYLOAD, { => notOurs(1.0) }),
        expectThrows<ExternConversionException>("fromExtern(Extern(42))", FOREIGN_PAYLOAD,
            { => from<Int64>(notOurs) }),
        expectThrows<ExternConversionException>("isUndefined(Extern(42))", FOREIGN_PAYLOAD,
            { => ArkTSRuntime.isUndefined(notOurs) })
    ])
}

var keptObject: ?E = None
var keptPrimitives: ?Array<E> = None

func keepObject(fixtures: Array<E>): String {
    keptObject = fixture(fixtures, 0)
    keptPrimitives = Some([
        to(String(Array<Rune>(4096, repeat: r'é'))),
        to(123456789),
        ArkTSRuntime.symbol(description: "survives JS GC")
    ])
    ""
}

func checkKeptObject(fixtures: Array<E>): String {
    let kept = keptObject ?? return "step4.keepObject has not run"
    let result = expectEqual("kept === object behind the WeakRef",
        ArkTSRuntime.strictEqual(kept, fixture(fixtures, 0)), true)
    kept.width = 7.0
    let primitives = keptPrimitives.getOrThrow()
    firstFailure([
        result,
        expectEqual("string after JS GC", from<String>(primitives[0]),
            String(Array<Rune>(4096, repeat: r'é'))),
        expectEqual("bigint after JS GC", from<Int64>(primitives[1]), 123456789),
        expectEqual("symbol after JS GC", text(ArkTSRuntime.global().String(primitives[2])), "Symbol(survives JS GC)")
    ])
}

func dropKeptObject(): String {
    keptObject = None
    keptPrimitives = None
    gc(heavy: true)
    ""
}

func retainedValueCrossesThreads(): String {
    let kept = ArkTSRuntime.object()
    kept.marker = "crossed"
    let marker = spawn { text(kept.marker) }.get()
    expectEqual("marker read on another thread", marker, "crossed")
}

func releaseHandlesFromOtherThread(): String {
    for (_ in 0..10000) {
        let _ = ArkTSRuntime.object()
    }
    gc(heavy: true)
    expectEqual("engine after release", text(to("still working")), "still working")
}

func releaseManyHandles(): String {
    for (_ in 0..100000) {
        ArkTSRuntime.newScope {
            let _ = ArkTSRuntime.object()
        }
    }
    gc(heavy: true)
    ""
}
