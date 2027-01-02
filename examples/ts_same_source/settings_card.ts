// Single Same-Source TypeScript Component for ZUI Dual-Target Verification (Workstream W5).
// Consumed identically by:
//   - Target 1: Web DOM Target (`tools/ts_dual_target/dom_target.mjs`)
//   - Target 2: Native ZUI Desktop Target, ZERO WebView (`apps/ts_native_host/` + `tools/ts_dual_target/native_target.mjs`)
//
// Strictly uses ZUI's portable ZIT+ZSS subset (`defineComponent`, `sig`, `calc`, `h`, `zss`).
// ZERO target-specific forks (`isWeb`, `window`, `document`, `innerHTML`, `getBoundingClientRect`).

import { defineComponent, sig, calc, h, zss } from '../../tools/ts_dual_target/portable_runtime.mjs';

export interface SettingsCardProps {
  initialHighRefresh?: boolean;
  initialQuery?: string;
  initialSampleWidth?: number;
  initialPowerLock?: boolean;
}

export interface ControlledInputEvent {
  value: string;
  editSeq: number;
}

const MIN_SAMPLE_WIDTH: number = 120;
const MAX_SAMPLE_WIDTH: number = 360;
const STEP_SAMPLE_WIDTH: number = 20;

function clampSampleWidth(raw: number): number {
  if (raw < MIN_SAMPLE_WIDTH) return MIN_SAMPLE_WIDTH;
  if (raw > MAX_SAMPLE_WIDTH) return MAX_SAMPLE_WIDTH;
  return raw;
}

const SettingsCard = defineComponent({
  name: 'SettingsCard',
  setup(props: SettingsCardProps = {}) {
    const highRefresh = sig<boolean>(Boolean(props.initialHighRefresh ?? false));
    const filterQuery = sig<string>(String(props.initialQuery ?? ''));
    const sampleWidth = sig<number>(clampSampleWidth(Number(props.initialSampleWidth ?? 200)));
    const powerLock = sig<boolean>(Boolean(props.initialPowerLock ?? false));

    const derivedStatus = calc<string>(() => {
      const rate: string = highRefresh.get() ? '120Hz' : '60Hz';
      const query: string = filterQuery.get().length > 0 ? filterQuery.get() : '无';
      const widthPx: number = sampleWidth.get();
      const locked: string = powerLock.get() ? '是' : '否';
      return `状态: ${rate} | 关键字=${query} | 宽度=${widthPx}px | 锁定=${locked}`;
    });

    const onToggleHighRefresh = (): void => {
      if (powerLock.get()) return;
      highRefresh.set(!highRefresh.get());
    };

    const onFilterInput = (evt: ControlledInputEvent): void => {
      if (powerLock.get()) return;
      filterQuery.set(String(evt?.value ?? ''));
    };

    const onDecSampleWidth = (): void => {
      if (powerLock.get()) return;
      sampleWidth.set(clampSampleWidth(sampleWidth.get() - STEP_SAMPLE_WIDTH));
    };

    const onIncSampleWidth = (): void => {
      if (powerLock.get()) return;
      sampleWidth.set(clampSampleWidth(sampleWidth.get() + STEP_SAMPLE_WIDTH));
    };

    const onTogglePowerLock = (): void => {
      powerLock.set(!powerLock.get());
    };

    return () => {
      const locked: boolean = powerLock.get();
      const hrOn: boolean = highRefresh.get();
      const queryVal: string = filterQuery.get();
      const widthVal: number = sampleWidth.get();
      const statusText: string = derivedStatus.get();

      return h(
        'section',
        {
          key: 'settings_root',
          class: zss('Panel col p-16 gap-10'),
          width: 560,
          height: 360,
        },
        h(
          'span',
          {
            key: 'title',
            class: zss('tx-ink fs-16 lh-22'),
            width: 520,
            height: 28,
          },
          '渲染与语言设置',
        ),
        h(
          'switch',
          {
            key: 'high_refresh_switch',
            ariaLabel: '高刷新率 (120Hz)',
            checked: hrOn,
            disabled: locked,
            class: zss('px-8 py-6 r-6 fs-13 lh-18 dis:bg-dis dis:tx-dis dis:bd-dis'),
            width: 360,
            height: 32,
            onClick: onToggleHighRefresh,
          },
          hrOn ? '高刷新率 (120Hz): 开启' : '高刷新率 (120Hz): 关闭',
        ),
        h('input', {
          key: 'filter_input',
          ariaLabel: '搜索关键字',
          placeholder: '搜索关键字（支持中文 UTF-8）',
          value: queryVal,
          disabled: locked,
          class: zss('Ctl px-8 py-6 fs-13 lh-18 dis:bg-dis dis:tx-dis dis:bd-dis'),
          width: 380,
          height: 34,
          onInput: onFilterInput,
        }),
        h(
          'div',
          {
            key: 'stepper_row',
            class: zss('row gap-8 items-center'),
            width: 520,
            height: 34,
          },
          h(
            'span',
            {
              key: 'stepper_label',
              class: zss('tx-ink fs-13 lh-18'),
              width: 150,
              height: 28,
            },
            `采样宽度: ${widthVal}px`,
          ),
          h(
            'button',
            {
              key: 'stepper_dec',
              ariaLabel: '减小采样宽度',
              disabled: locked,
              class: zss('Sec px-10 py-4 fs-13 lh-18 dis:bg-dis dis:tx-dis dis:bd-dis'),
              width: 68,
              height: 30,
              onClick: onDecSampleWidth,
            },
            '-20',
          ),
          h(
            'button',
            {
              key: 'stepper_inc',
              ariaLabel: '增大采样宽度',
              disabled: locked,
              class: zss('Act px-10 py-4 fs-13 lh-18 dis:bg-dis dis:tx-dis dis:bd-dis'),
              width: 68,
              height: 30,
              onClick: onIncSampleWidth,
            },
            '+20',
          ),
        ),
        h(
          'div',
          {
            key: 'stepper_bar_track',
            class: zss('row bg-back bd-line bw-1 r-4 items-center'),
            width: 364,
            height: 28,
          },
          h(
            'span',
            {
              key: 'stepper_bar',
              ariaLabel: '采样宽度指示条',
              class: zss('bg-main tx-back dk:tx-ink px-8 py-4 r-4 fs-12 lh-16'),
              width: widthVal,
              height: 24,
            },
            `${widthVal}px`,
          ),
        ),
        h(
          'switch',
          {
            key: 'power_lock_switch',
            ariaLabel: '节能锁定',
            checked: locked,
            disabled: false,
            class: zss('px-8 py-6 r-6 fs-13 lh-18'),
            width: 360,
            height: 32,
            onClick: onTogglePowerLock,
          },
          locked ? '节能锁定: 已启用' : '节能锁定: 未启用',
        ),
        h(
          'span',
          {
            key: 'status_label',
            class: zss('tx-mut fs-13 lh-18'),
            width: 520,
            height: 28,
          },
          statusText,
        ),
      );
    };
  },
});

export default SettingsCard;
