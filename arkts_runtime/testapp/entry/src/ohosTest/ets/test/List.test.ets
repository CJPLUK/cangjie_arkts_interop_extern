import arkTSRuntimeTest from './ArkTSRuntime.test';
import lifetimeTest from './Lifetime.test';
import diffTest from './Diff.test';

export default function testsuite() {
  arkTSRuntimeTest();
  lifetimeTest();
  diffTest();
}
