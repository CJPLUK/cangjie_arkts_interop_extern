package ohos_app_cangjie_entry.tests

import arkts_runtime.*

func step1Scenarios(): Array<(String, Scenario)> {
    [
        ("step1.notBoundExceptionNames", { _, _ => notBoundExceptionNames() }),
        ("step1.alreadyBoundExceptionNames", { _, _ => alreadyBoundExceptionNames() }),
        ("step1.dynamicSyntaxReachesRuntime", { _, _ => dynamicSyntaxReachesRuntime() }),
        ("step1.extendHelperReachable", { _, _ => extendHelperReachable() })
    ]
}

func notBoundExceptionNames(): String {
    firstFailure([
        expectEqual("with message", ArkTSContextNotBoundException("m").toString(),
            "ArkTSContextNotBoundException: m"),
        expectEqual("without message", ArkTSContextNotBoundException().toString(),
            "ArkTSContextNotBoundException"),
        expectEqual("message", ArkTSContextNotBoundException("m").message, "m")
    ])
}

func alreadyBoundExceptionNames(): String {
    firstFailure([
        expectEqual("with message", ArkTSContextAlreadyBoundException("m").toString(),
            "ArkTSContextAlreadyBoundException: m"),
        expectEqual("without message", ArkTSContextAlreadyBoundException().toString(),
            "ArkTSContextAlreadyBoundException"),
        expectEqual("message", ArkTSContextAlreadyBoundException("m").message, "m")
    ])
}

func dynamicSyntaxReachesRuntime(): String {
    let e = payload()
    expectThrows<ExternConversionException>("e.f", "Extern payload was not produced by ArkTSRuntime", { => e.f })
}

func extendHelperReachable(): String {
    expectEqual("isUndefined(undefined())", ArkTSRuntime.isUndefined(ArkTSRuntime.undefined()), true)
}
