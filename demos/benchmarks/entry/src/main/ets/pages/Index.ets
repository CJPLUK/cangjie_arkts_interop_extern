import { hidebug, hilog } from '@kit.PerformanceAnalysisKit';
import { benchmarkNames, iterations, runBenchmark } from 'libohos_app_cangjie_entry.so';
import '../Bench';

const DOMAIN = 0x0b01;
const TAG_RUN_SH_COLLECTS = 'ArkTSBench';
const RUNS = 5;
const PAUSE_THAT_KEEPS_WATCHDOG_QUIET_MS = 20;
const VARIANTS = ['arkInterop', 'arktsRuntime'];

interface Row {
  name: string;
  iterations: number;
  arkInterop: number;
  arktsRuntime: number;
  arkInteropHeapKB: string;
  arktsRuntimeHeapKB: string;
}

function measure(name: string, variant: string): Promise<number> {
  return new Promise<number>((resolve, reject) => {
    runBenchmark(name, variant, (ns: number, error: string) => {
      if (ns < 0) {
        reject(new Error(error));
      } else {
        resolve(ns);
      }
    });
  });
}

async function measureAfterUntimedRunSinceCpuSlowsDuringPause(name: string, variant: string): Promise<number> {
  await measure(name, variant);
  return measure(name, variant);
}

function sleep(ms: number): Promise<void> {
  return new Promise<void>((resolve) => setTimeout(resolve, ms));
}

async function fullCollection(): Promise<void> {
  for (let i = 0; i < 2; i++) {
    await sleep(100);
    hidebug.dumpJsHeapData('arkts-benchmarks-gc');
  }
  await sleep(100);
}

async function heapGrowthKB(name: string, variant: string): Promise<string> {
  try {
    await fullCollection();
    const before = Number(hidebug.getAppVMObjectUsedSize());
    await measure(name, variant);
    await fullCollection();
    return String(Number(hidebug.getAppVMObjectUsedSize()) - before);
  } catch (e) {
    return 'n/a';
  }
}

function median(values: number[]): number {
  const sorted = values.slice().sort((a: number, b: number) => a - b);
  return sorted[Math.floor(sorted.length / 2)];
}

function format(row: Row): string {
  const speedup = row.arkInterop / row.arktsRuntime;
  return `${row.name}|${row.iterations}|${row.arkInterop.toFixed(1)}|${row.arktsRuntime.toFixed(1)}|` +
    `${speedup.toFixed(2)}|${row.arkInteropHeapKB}|${row.arktsRuntimeHeapKB}`;
}

@Entry
@Component
struct Index {
  @State status: string = 'running';
  @State lines: string[] = [];
  @State header: string = 'benchmark | N | ark_interop ns/op | arkts_runtime ns/op | speedup | heap KB';

  aboutToAppear(): void {
    setTimeout(() => this.runAll(), 500);
  }

  async runAll(): Promise<void> {
    hilog.info(DOMAIN, TAG_RUN_SH_COLLECTS, 'START');
    const speedups: number[] = [];
    for (const name of benchmarkNames()) {
      this.status = `running ${name}`;
      try {
        const n = iterations(name);
        const perOp: number[] = [];
        for (const variant of VARIANTS) {
          const runs: number[] = [];
          for (let i = 0; i < RUNS; i++) {
            const elapsed = await measureAfterUntimedRunSinceCpuSlowsDuringPause(name, variant);
            runs.push(elapsed);
            await sleep(PAUSE_THAT_KEEPS_WATCHDOG_QUIET_MS);
          }
          hilog.info(DOMAIN, TAG_RUN_SH_COLLECTS, 'SAMPLES|%{public}s', `${name}|${variant}|${n}|${runs.join(',')}`);
          perOp.push(median(runs) / n);
        }
        const heap = name.startsWith('handles.');
        const row: Row = {
          name: name,
          iterations: n,
          arkInterop: perOp[0],
          arktsRuntime: perOp[1],
          arkInteropHeapKB: heap ? await heapGrowthKB(name, VARIANTS[0]) : '',
          arktsRuntimeHeapKB: heap ? await heapGrowthKB(name, VARIANTS[1]) : ''
        };
        speedups.push(row.arkInterop / row.arktsRuntime);
        const line = format(row);
        hilog.info(DOMAIN, TAG_RUN_SH_COLLECTS, 'RESULT|%{public}s', line);
        this.lines.push(line);
      } catch (e) {
        hilog.error(DOMAIN, TAG_RUN_SH_COLLECTS, 'ERROR|%{public}s|%{public}s', name, String(e));
        this.lines.push(`${name}: ${String(e)}`);
      }
    }
    if (speedups.length > 0) {
      this.status = `done — median speedup ${median(speedups).toFixed(2)}x (>1.00x = arkts_runtime faster)`;
    } else {
      this.status = 'done';
    }
    hilog.info(DOMAIN, TAG_RUN_SH_COLLECTS, 'DONE');
  }

  build() {
    Column() {
      Text(this.status).fontSize(16).margin({ bottom: 8 })
      Text(this.header).fontSize(10).fontFamily('monospace')
      List() {
        ForEach(this.lines, (line: string) => {
          ListItem() {
            Text(line).fontSize(10).fontFamily('monospace')
          }
        })
      }
      .layoutWeight(1)
    }
    .height('100%')
    .width('100%')
    .padding(12)
  }
}
