package ohos_app_cangjie_entry.tests

import std.runtime.gc
import std.sync.*
import arkts_runtime.*

let callbackLifetimeMutex = Mutex()
var callbackLifetimeCount: Int64 = 0

func step12Scenarios(): Array<(String, Scenario)> {
    [
        ("step12.immediateLifetime", { _, _ => immediateLifetime() }),
        ("step12.scalarFromOtherThread", { _, _ => scalarFromOtherThread() }),
        ("step12.stringBoundaries", { _, _ => stringBoundaries() }),
        ("step12.numberArrayRead", { _, f => numberArrayRead(f) }),
        ("step12.numberArrayThrows", { _, _ => numberArrayThrows() }),
        ("step12.numberArrayShrinks", { _, _ => numberArrayShrinks() }),
        ("step12.numberArraySnapshot", { _, _ => numberArraySnapshot() }),
        ("step12.callbackLifetimeCreate", { _, f => callbackLifetimeCreate(f) }),
        ("step12.callbackLifetimeCount", { _, _ => callbackLifetimeCountRead() })
    ]
}

func immediateLifetime(): String {
    let copied = ArkTSRuntime.newScope {
        let array = to([ArkTSRuntime.undefined(), ArkTSRuntime.null(), to(true), to(false),
            to(-0.0), to(Float64.NaN), to(Float64.Inf), to(-Float64.Inf)])
        Array<E>(8) { i => array[i] }
    }
    for (_ in 0..100) { ArkTSRuntime.newScope { let _ = ArkTSRuntime.object() } }
    gc(heavy: true)
    ArkTSRuntime.newScope {
        let array = to(copied)
        firstFailure([
            expectEqual("undefined after scope", ArkTSRuntime.isUndefined(array[0]), true),
            expectEqual("null after scope", ArkTSRuntime.isNull(array[1]), true),
            expectEqual("true after scope", from<Bool>(array[2]), true),
            expectEqual("false after scope", from<Bool>(array[3]), false),
            expectEqual("negative zero after scope", 1.0 / number(array[4]), -Float64.Inf),
            expectEqual("NaN after scope", number(array[5]).isNaN(), true),
            expectEqual("infinity after scope", number(array[6]), Float64.Inf),
            expectEqual("negative infinity after scope", number(array[7]), -Float64.Inf)
        ])
    }
}

func scalarFromOtherThread(): String {
    let num = ArkTSRuntime.toExtern(42.0)
    let boolean = ArkTSRuntime.toExtern(true)
    let callerThread = Thread.currentThread.id
    let reader = spawn {
        let offThread = Thread.currentThread.id != callerThread
        (ArkTSRuntime.fromExtern<Float64>(num), ArkTSRuntime.fromExtern<Int32>(num),
            ArkTSRuntime.fromExtern<Bool>(boolean), offThread)
    }
    let result = try {
        reader.get(Duration.second * 2)
    } catch (_: TimeoutException) {
        return "copied-payload reads waited for the event loop this scenario blocks"
    }
    firstFailure([
        expectEqual("off-thread copied number", result[0], 42.0),
        expectEqual("off-thread copied integer", result[1], 42),
        expectEqual("off-thread copied boolean", result[2], true),
        expectEqual("reader uses a different thread", result[3], true)
    ])
}

func stringBoundaries(): String {
    let samples = ["", String.fromUtf8([UInt8(97), UInt8(0), UInt8(98)]),
        String(Array<Rune>(64, repeat: r'a')), String(Array<Rune>(65, repeat: r'a')),
        String(Array<Rune>(64, repeat: r'é')), String(Array<Rune>(65, repeat: r'é')),
        String(Array<Rune>(64, repeat: r'漢')), String(Array<Rune>(65, repeat: r'漢')),
        String(Array<Rune>(32, repeat: r'😀')), String(Array<Rune>(33, repeat: r'😀')),
        String(Array<Rune>(128, repeat: r'a')), String(Array<Rune>(129, repeat: r'a')),
        String(Array<Rune>(128, repeat: r'漢')), String(Array<Rune>(129, repeat: r'漢')),
        String(Array<Rune>(64, repeat: r'😀')), String(Array<Rune>(65, repeat: r'😀'))]
    let textResult = firstFailure(samples.map { sample =>
        expectEqual("string boundary ${sample.size}", from<String>(to(sample)), sample)
    })
    let stringClass = ArkTSRuntime.global().String
    let lone = stringClass.fromCharCode(97.0, 55296.0, 98.0)
    let loneLong = stringClass.prototype.repeat.call(lone, 50.0)
    let loneBytes = from<String>(lone).toArray()
    let loneResult = firstFailure([
        expectEqual("lone surrogate keeps the engine's bytes, short", loneBytes, [97u8, 237, 160, 128, 98]),
        expectEqual("lone surrogate, long", from<String>(loneLong).toArray(),
            Array<UInt8>(loneBytes.size * 50) { i => loneBytes[i % loneBytes.size] })
    ])
    let object = ArkTSRuntime.object()
    let names = ["", String.fromUtf8([UInt8(97), UInt8(0), UInt8(98)]), "é漢😀"]
    firstFailure([textResult, loneResult, firstFailure(names.map { name =>
        object[name] = name
        expectEqual("explicit-length property key", from<String>(object[name]), name)
    })])
}

func numberArrayRead(fixtures: Array<E>): String {
    let hook = fixture(fixtures, 0)
    let array = numberArrayWithGetter { _ =>
        hook()
        to(1.0)
    }
    let numbers = ArkTSRuntime.fromExtern<Array<Float64>>(array)
    let edge = ArkTSRuntime.fromExtern<Array<Float64>>(
        ArkTSRuntime.toExtern([-0.0, Float64.NaN, Float64.Inf, -Float64.Inf]))
    firstFailure([
        expectEqual("accessor numbers", numbers, [1.0, 2.0, 3.0]),
        expectEqual("numeric array negative zero", 1.0 / edge[0], -Float64.Inf),
        expectEqual("numeric array NaN", edge[1].isNaN(), true),
        expectEqual("numeric array infinity", edge[2], Float64.Inf),
        expectEqual("numeric array negative infinity", edge[3], -Float64.Inf)
    ])
}

func numberArrayThrows(): String {
    let array = numberArrayWithGetter { _ => throw Exception("numeric getter failed") }
    expectThrows<ForeignRuntimeException>("numeric array getter throw", "numeric getter failed",
        { => ArkTSRuntime.fromExtern<Array<Float64>>(array) })
}

func numberArrayShrinks(): String {
    let array = numberArrayWithGetter { arr =>
        arr.length = 1.0
        to(1.0)
    }
    let shrinking = to([0.0, 2.0, 3.0])
    let descriptor = ArkTSRuntime.object()
    descriptor.configurable = true
    descriptor.get = ArkTSRuntime.function { _ =>
        shrinking.length = 1.0
        ArkTSRuntime.undefined()
    }
    ArkTSRuntime.global().Object.defineProperty(shrinking, "2", descriptor)
    let element = shrinking[2]
    firstFailure([
        expectThrows<ArkTSNativeException>("numeric array getter shrink", "allowed: [0, 1), given: 1",
            { => ArkTSRuntime.fromExtern<Array<Float64>>(array) }),
        expectEqual("element getter that shrinks the array reads undefined", ArkTSRuntime.isUndefined(element), true)
    ])
}

func numberArraySnapshot(): String {
    let numbers = Array<Float64>(2000) { i => Float64(i) }
    let g = ArkTSRuntime.global()
    let prototype = g.Array.prototype
    if (ArkTSRuntime.objectHasProperty(prototype, "1024")) { return "Array.prototype[1024] already exists" }
    let descriptor = ArkTSRuntime.object()
    descriptor.configurable = true
    descriptor.set = ArkTSRuntime.function { _ =>
        numbers[1025] = -1.0
        gc(heavy: true)
        ArkTSRuntime.undefined()
    }
    g.Object.defineProperty(prototype, "1024", descriptor)
    try {
        let converted = ArkTSRuntime.toExtern(numbers)
        firstFailure([
            expectEqual("setter executed", numbers[1025], -1.0),
            expectEqual("conversion snapshots before setters", from<Float64>(converted[1025]), 1025.0)
        ])
    } finally {
        g.Reflect.deleteProperty(prototype, "1024")
    }
}

func callbackLifetimeCreate(fixtures: Array<E>): String {
    let token = CallbackLifetimeToken()
    let callback = ArkTSRuntime.function { args => to(from<Float64>(args[0]) + Float64(token.next())) }
    fixture(fixtures, 0).callback = callback
    ""
}

func callbackLifetimeCountRead(): String {
    gc(heavy: true)
    synchronized(callbackLifetimeMutex) { callbackLifetimeCount.toString() }
}

class CallbackLifetimeToken {
    var value: Int64 = 0
    func next(): Int64 { value++; value }
    ~init() { synchronized(callbackLifetimeMutex) { callbackLifetimeCount++ } }
}

func numberArrayWithGetter(body: (E) -> E): E {
    let array = to([0.0, 2.0, 3.0])
    let descriptor = ArkTSRuntime.object()
    descriptor.get = ArkTSRuntime.function { _ => body(array) }
    ArkTSRuntime.global().Object.defineProperty(array, "0", descriptor)
    array
}
