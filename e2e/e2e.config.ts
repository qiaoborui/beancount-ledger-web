import type { E2EConfig } from 'e2e';
import { mobile } from '@e2e-dev/mobile';

// run-ios.sh builds the app and passes its path and the simulator in; run
// `npx e2e run` directly by setting them yourself.
const appPath = process.env.E2E_IOS_APP;
const device = process.env.E2E_IOS_DEVICE;

export default {
  targets: [
    {
      name: 'iphone',
      engine: mobile({ platform: 'ios', device }),
      app: {
        bundleId: 'com.qiaoborui.ledger',
        appPath,
        // The safe preview ledger, in Chinese, at the default text size.
        launchArguments: ['--safe-preview', '-AppleLanguages', '(zh-Hans)', '-AppleLocale', 'zh_CN',
          '-UIPreferredContentSizeCategoryName', 'UICTContentSizeCategoryL'],
      },
    },
  ],
  // One simulator: tests share it, and parallel clones were no faster on a laptop.
  workers: 1,
  // CI's Mac is shared with the other iOS jobs; one retry there absorbs a
  // tap lost to a slow frame. Locally a failure shows at once.
  retries: process.env.CI ? 1 : 0,
} satisfies E2EConfig;
