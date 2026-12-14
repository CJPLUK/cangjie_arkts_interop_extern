package ohos_app_cangjie_entry

import ohos.ark_interop.JSModule
import ohos.ark_interop.JSContext
import ohos.ark_interop.JSCallInfo
import ohos.ark_interop.JSValue
import arkts_runtime.ArkTSRuntime
import ohos_app_cangjie_entry.tests.*

func testCJ(runtime: JSContext, callInfo: JSCallInfo): JSValue {
    let result = "Hello ${callInfo[0].toString()}"
    runtime.string(result).toJSValue()
}

func runArkTSTest(runtime: JSContext, callInfo: JSCallInfo): JSValue {
    let name = callInfo[0].toString()
    let fixtures = Array<JSValue>(callInfo.count - 1) { i => callInfo[i + 1] }
    let previous = runtime.global["__arkts_test_fixtures"]
    runtime.global["__arkts_test_fixtures"] = runtime.array(fixtures).toJSValue()
    let result = try {
        runScenario(runtime.getNapiEnv(), name)
    } finally {
        runtime.global["__arkts_test_fixtures"] = previous
    }
    runtime.string(result).toJSValue()
}

func runArkTSTestOffThread(runtime: JSContext, callInfo: JSCallInfo): JSValue {
    let name = callInfo[0].toString()
    let promise = runtime.promiseCapability()
    spawn {
        let result = runOffThreadScenario(name)
        runtime.postJSTask {
            runtime.newScope {
                promise.resolve(runtime.string(result).toJSValue())
            }
        }
    }
    promise.toJSValue()
}

func listArkTSTests(runtime: JSContext, _: JSCallInfo): JSValue {
    let names = scenarioNames()
    runtime.array(Array<JSValue>(names.size) { i => runtime.string(names[i]).toJSValue() }).toJSValue()
}

func bindRuntimeToFirstRegisteringEngineInstance(runtime: JSContext): Unit {
    if (!ArkTSRuntime.isBound()) {
        ArkTSRuntime.bind(runtime.getNapiEnv())
    }
}

let EXPORT_MODULE = JSModule.registerModule {
    runtime, exports =>
    bindRuntimeToFirstRegisteringEngineInstance(runtime)
    exports["testCJ"] = runtime.function(testCJ).toJSValue()
    exports["runArkTSTest"] = runtime.function(runArkTSTest).toJSValue()
    exports["runArkTSTestOffThread"] = runtime.function(runArkTSTestOffThread).toJSValue()
    exports["listArkTSTests"] = runtime.function(listArkTSTests).toJSValue()
    registerDiffExports(runtime, exports)
}
