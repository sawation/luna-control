const assert = require('node:assert/strict');
const { mkdir } = require('node:fs/promises');
const { resolve } = require('node:path');
const { chromium } = require('playwright');

const url = new URL(process.env.LUNA_WEB_SMOKE_URL || 'http://127.0.0.1:7357/');
const screenshotDir = resolve(process.env.LUNA_WEB_SMOKE_SHOTS || '.local');

async function smoke(browser, width) {
  const page = await browser.newPage({
    viewport: { width, height: 844 },
    serviceWorkers: 'block',
  });
  const external = [];
  const errors = [];
  page.on('pageerror', error => errors.push(String(error)));
  await page.route('**/*', async route => {
    const target = new URL(route.request().url());
    if (target.origin === url.origin) return route.continue();
    external.push(target.origin);
    return route.abort();
  });

  try {
    await page.goto(url.href, { waitUntil: 'domcontentloaded' });
    await page.getByRole('button', { name: 'Enable accessibility' }).dispatchEvent('click');
    await page.getByText('本地数据库已就绪。').waitFor();
    await page.getByText('今日进度', { exact: true }).waitFor();
    assert.equal(await page.getByText('服务器地址').count(), 0);
    await page.screenshot({ path: resolve(screenshotDir, `v4-home-${width}.png`) });

    await page.getByText('计划与任务', { exact: true }).click({ force: true });
    await page.getByRole('group', { name: /N1 每日单词/ }).waitFor();
    await page.getByRole('tab', { name: '首页' }).click({ force: true });
    await page.getByText('管理本地数据').click({ force: true });
    await page.getByText('导入旧版 JSON').waitFor();
    await page.getByText('保存加密备份', { exact: true }).waitFor();

    if (width < 780) {
      await page.getByRole('tab', { name: '更多' }).click({ force: true });
      await page.getByText('设备', { exact: true }).last().click({ force: true });
    } else {
      await page.getByRole('tab', { name: '设备' }).click({ force: true });
    }
    await page.getByText('模拟设备', { exact: true }).first().click({ force: true });
    await page.getByText('连接', { exact: true }).first().click({ force: true });
    await page.getByText('电量 78%', { exact: true }).waitFor();
    assert.deepEqual(external, []);
    assert.deepEqual(errors, []);
    console.log(`PASS ${width}px: local home, task list, backup controls, and simulated BLE without external requests`);
  } finally {
    await page.close();
  }
}

async function main() {
  await mkdir(screenshotDir, { recursive: true });
  const browser = await chromium.launch({
    executablePath: process.env.LUNA_WEB_SMOKE_CHROMIUM || undefined,
  });
  try {
    for (const width of [390, 1280]) await smoke(browser, width);
  } finally {
    await browser.close();
  }
}

main().catch(error => {
  console.error(error);
  process.exitCode = 1;
});
