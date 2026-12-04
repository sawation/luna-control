const assert = require('node:assert/strict');
const { mkdir, readFile } = require('node:fs/promises');
const { resolve } = require('node:path');
const { chromium } = require('playwright');

const url = new URL(process.env.LUNA_WEB_SMOKE_URL || 'http://127.0.0.1:7357/');
const screenshotDir = resolve(process.env.LUNA_WEB_SMOKE_SHOTS || '.local');

function listeningWav() {
  const sampleRate = 8000;
  const bytes = Buffer.alloc(44 + sampleRate * 2 * 5);
  bytes.write('RIFF', 0);
  bytes.writeUInt32LE(bytes.length - 8, 4);
  bytes.write('WAVEfmt ', 8);
  bytes.writeUInt32LE(16, 16);
  bytes.writeUInt16LE(1, 20);
  bytes.writeUInt16LE(1, 22);
  bytes.writeUInt32LE(sampleRate, 24);
  bytes.writeUInt32LE(sampleRate * 2, 28);
  bytes.writeUInt16LE(2, 32);
  bytes.writeUInt16LE(16, 34);
  bytes.write('data', 36);
  bytes.writeUInt32LE(bytes.length - 44, 40);
  return bytes;
}

async function smoke(browser, width) {
  const page = await browser.newPage({
    viewport: { width, height: 844 },
    serviceWorkers: 'block',
  });
  page.setDefaultTimeout(60_000);
  const external = [];
  const errors = [];
  page.on('pageerror', error => errors.push(String(error)));
  await page.route('**/*', async route => {
    const target = new URL(route.request().url());
    if (target.origin === url.origin) return route.continue();
    external.push(target.origin);
    return route.abort();
  });
  await page.addInitScript(() => {
    const play = HTMLMediaElement.prototype.play;
    window.listeningStarts = [];
    HTMLMediaElement.prototype.play = function () {
      window.listeningStarts.push(this);
      return play.call(this);
    };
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
    if (width >= 780) {
      const [chooser] = await Promise.all([
        page.waitForEvent('filechooser'),
        page.getByText('导入题库 JSON', { exact: true }).click({ force: true }),
      ]);
      await chooser.setFiles({
        name: 'n1-smoke.json',
        mimeType: 'application/json',
        buffer: Buffer.from(JSON.stringify([
          { kind: 'mock', prompt: '第一問', answer: '一' },
          { kind: 'mock', prompt: '第二問', answer: '二' },
          { kind: 'listening', prompt: '何時ですか。', answer: '一時' },
        ])),
      });
      await page.getByText('新增 3 道题。', { exact: true }).waitFor();
      const listening = page.getByRole('alertdialog');
      const listeningEntry = page.getByRole('button', { name: '听力练习' });
      const selectWav = async (buffer) => {
        const [audioPicker] = await Promise.all([
          page.waitForEvent('filechooser'),
          listening.getByRole('button', { name: '导入 WAV' }).click(),
        ]);
        await audioPicker.setFiles({ name: 'local.wav', mimeType: 'audio/wav', buffer });
      };
      await listeningEntry.click();
      await listening.getByText(/尚未添加本地音频/).waitFor();
      for (const control of await listening.getByRole('button', { name: '播放' }).all()) {
        assert.equal(await control.isDisabled(), true);
      }
      await selectWav(listeningWav());
      await listening.getByText('本地音频已就绪。', { exact: true }).waitFor();
      await selectWav(Buffer.from('invalid wave'));
      await listening.getByText(/请选择完整的 16 位 PCM WAV/).waitFor();
      assert.equal(await page.evaluate(() => window.listeningStarts.length), 0);
      await listening.getByRole('button', { name: '播放' }).click();
      await page.waitForFunction(() => {
        const audio = window.listeningStarts.at(-1);
        return audio && audio.src.startsWith('blob:') && !audio.paused && audio.currentTime > 0;
      });
      await listening.getByRole('button', { name: '取消' }).click();
      await listening.waitFor({ state: 'hidden' });
      await page.waitForFunction(() => window.listeningStarts.at(-1).paused);
      await listeningEntry.click();
      await listening.getByText('本地音频已就绪。', { exact: true }).waitFor();
      assert.equal(await page.evaluate(() => window.listeningStarts.length), 1);
      await listening.getByRole('textbox', { name: /答案/ }).click();
      await page.keyboard.insertText('一時');
      await listening.getByRole('button', { name: '提交答案' }).click();
      await page.getByText('答对了。', { exact: true }).waitFor();
      await page.getByText('N1 模拟练习', { exact: true }).click({ force: true });
      await page.getByRole('textbox', { name: /第 1 题答案/ }).click();
      await page.keyboard.insertText('一');
      await page.getByText('提交并评分', { exact: true }).click({ force: true });
      await page.getByText('参考答案：二', { exact: false }).waitFor();
      await page.getByText('关闭', { exact: true }).click({ force: true });
      await page.getByText('今日答对 1 / 2', { exact: false }).waitFor();

      await page.getByRole('tab', { name: '应用时间' }).click({ force: true });
      await page.getByText('建立时间池', { exact: true }).click({ force: true });
      const dialogText = page.getByRole('alertdialog').getByRole('textbox');
      await dialogText.click();
      await page.keyboard.insertText('测试影音池');
      await page.getByText('确定', { exact: true }).click({ force: true });
      await page.getByText('每日基础额度（分钟）', { exact: true }).waitFor();
      await page.getByText('确定', { exact: true }).click({ force: true });
      await page.getByText('最低额度（分钟）', { exact: true }).waitFor();
      await page.getByText('确定', { exact: true }).click({ force: true });
      const pool = page.getByRole('group', { name: /测试影音池 已用 0 分钟/ });
      await pool.waitFor();
      await page.getByText(/今日各时间池用量/).waitFor();
      await page.getByText(/近七日用量/).waitFor();
      assert.equal(await page.getByRole('progressbar').count(), 8);
      await page.screenshot({ path: resolve(screenshotDir, `v4-usage-${width}.png`) });
      await pool.getByRole('button', { name: '时间池操作' }).click();
      await page.getByRole('menuitem', { name: '申请额外时间' }).click();
      await dialogText.click();
      await page.keyboard.insertText('10');
      await page.getByText('确定', { exact: true }).click({ force: true });
      await page.getByText('理由', { exact: true }).waitFor();
      await dialogText.click();
      await page.keyboard.insertText('已完成模拟练习');
      await page.getByText('确定', { exact: true }).click({ force: true });
      const reviewButton = page.getByRole('button', { name: 'AI 审批' });
      await reviewButton.click();
      const preview = page.getByRole('alertdialog');
      await preview.getByText('预览审批资料', { exact: true }).waitFor();
      await preview.getByRole('button', { name: '复制' }).waitFor();
      await preview.getByRole('button', { name: '取消' }).click();
      await reviewButton.waitFor();
      assert.match(await pool.ariaSnapshot(), /奖励 0/);

      await page.getByRole('button', { name: '作息限制', exact: true }).click();
      const bedtimeSwitch = page.getByRole('switch', { name: '启用本机作息' });
      await bedtimeSwitch.waitFor();
      assert.equal(await bedtimeSwitch.getAttribute('aria-checked'), 'false');
      await page.getByRole('button', { name: '填入工作日示例' }).click();
      await page.getByRole('button', { name: '星期一 23:30 – 07:30' }).waitFor();
      await page.screenshot({ path: resolve(screenshotDir, `v4-bedtime-${width}.png`) });
      await page.getByRole('button', { name: 'Back', exact: true }).click();

      await page.getByRole('tab', { name: '聊天' }).click({ force: true });
      await page.getByRole('button', { name: '角色对话设置' }).click();
      await page.getByRole('switch', { name: '启用 RP Engine' }).waitFor();
      const [cardPicker] = await Promise.all([
        page.waitForEvent('filechooser'),
        page.getByRole('button', { name: '导入角色卡 JSON / PNG' }).click({ force: true }),
      ]);
      await cardPicker.setFiles({
        name: 'luna-character.json',
        mimeType: 'application/json',
        buffer: Buffer.from(JSON.stringify({
          spec: 'chara_card_v2',
          spec_version: '2.0',
          data: { name: '离线验收角色', description: '一个喜欢讨论天文学的角色' },
        })),
      });
      const cardDialog = page.getByRole('alertdialog');
      await cardDialog.getByText('导入本地人物', { exact: true }).waitFor();
      await cardDialog.getByRole('button', { name: '导入并采用' }).click();
      await cardDialog.waitFor({ state: 'hidden' });
      await page.getByRole('button', { name: 'Show menu', exact: true }).click();
      const [cardDownload] = await Promise.all([
        page.waitForEvent('download'),
        page.getByRole('menuitem', { name: 'V2 JSON' }).click(),
      ]);
      const exportedCard = JSON.parse(await readFile(await cardDownload.path(), 'utf8'));
      await cardDownload.delete();
      assert.equal(exportedCard.data.name, '离线验收角色');
      await page.screenshot({ path: resolve(screenshotDir, `v4-roleplay-${width}.png`) });
      await page.getByRole('button', { name: 'Back', exact: true }).click();
    }
    await page.getByRole('tab', { name: '首页' }).click({ force: true });
    await page.getByText('管理本地数据').click({ force: true });
    await page.getByRole('button', { name: '导入旧版 JSON', exact: true }).waitFor();
    await page.getByText('保存加密备份', { exact: true }).waitFor();
    if (width >= 780) {
      const password = 'offline learning exchange fixture';
      const dialog = page.getByRole('alertdialog');
      await page.getByRole('button', { name: '导出学习交换包' }).click();
      await dialog.getByRole('textbox').click();
      await page.keyboard.insertText(password);
      const [download] = await Promise.all([
        page.waitForEvent('download'),
        dialog.getByRole('button', { name: '确定' }).click(),
      ]);
      const contents = await readFile(await download.path());
      await download.delete();
      assert.equal(contents.subarray(0, 16).toString(), 'LUNA-EXCHANGE-1\n');
      const [picker] = await Promise.all([
        page.waitForEvent('filechooser'),
        page.getByRole('button', { name: '合并学习交换包' }).click(),
      ]);
      await picker.setFiles({
        name: 'luna-learning.lunasync',
        mimeType: 'application/octet-stream',
        buffer: contents,
      });
      await dialog.getByRole('textbox').click();
      await page.keyboard.insertText(password);
      await dialog.getByRole('button', { name: '确定' }).click();
      await page.locator('span').filter({ hasText: /跳过重复 3 项/ }).waitFor();
    }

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
    const extra = width >= 780 ? ', N1 listening playback and scoring, usage charts, AI review preview, bedtime schedule, character card import and encrypted learning exchange' : '';
    console.log(`PASS ${width}px: local home, task list, backup controls, simulated BLE${extra} without external requests`);
  } catch (error) {
    console.error((await page.locator('body').ariaSnapshot()).slice(0, 5000));
    throw error;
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
