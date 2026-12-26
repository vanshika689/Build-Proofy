import { BlockedAddress } from './safeFetch.js';

const passed = (detail) => ({ result: 'passed', detail });
const failed = (detail) => ({ result: 'failed', detail });
const unavailable = (detail) => ({ result: 'unavailable', detail });
const pause = 600;
const sample = 'Build Proof test';

const escape = (text) => text.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
const simple = (text) => text.replace(/\s+/g, ' ').trim().toLowerCase();

async function findByLabel(page, roles, label) {
  const exact = new RegExp(`^\\s*${escape(label)}\\s*$`, 'i');
  for (const name of [exact, new RegExp(escape(label), 'i')]) {
    for (const role of roles) {
      const match = page.getByRole(role, { name }).first();
      if (await match.isVisible().catch(() => false)) return match;
    }
  }
  return null;
}

// Whole numbers shown on the page, in document order. This function runs inside the page
/* global document, window */
const collectNumbers = () =>
  [...document.querySelectorAll('body *')]
    .filter((element) => !element.childElementCount || element.matches('input, output'))
    .map((element) => (element.matches('input') ? element.value : element.textContent).trim())
    .map((text) => /^[^\d-]{0,20}(-?\d{1,9})$/.exec(text)?.[1])
    .map((number) => (number === undefined ? null : Number(number)));

const visibleText = async (page) => simple(await page.locator('body').innerText());

async function waitForText(page, text) {
  for (let attempt = 0; attempt < 10; attempt++) {
    if ((await visibleText(page)).includes(simple(text))) return true;
    await page.waitForTimeout(300);
  }
  return false;
}

async function pressAndCompare(page, label, test) {
  const button = await findByLabel(page, ['button', 'link'], label);
  if (!button) return { problem: failed(`No button named "${label}" was found.`) };
  const before = await page.evaluate(collectNumbers);
  await button.click({ timeout: 5000 });
  await page.waitForTimeout(pause);
  const after = await page.evaluate(collectNumbers);
  if (before.length !== after.length) {
    return { problem: unavailable('The page changed too much to compare its numbers.') };
  }
  return { changed: before.some((value, index) => value !== null && test(value, after[index])) };
}

const templates = {
  async counter(page, check) {
    const steps = [
      ['increment', (before, after) => after === before + 1, 'raises the number by one'],
      ['decrement', (before, after) => after === before - 1, 'lowers the number by one'],
    ];
    const details = [];
    for (const [name, test, wording] of steps) {
      if (!check[name]) continue;
      const { problem, changed } = await pressAndCompare(page, check[name], test);
      if (problem) return problem;
      if (!changed) return failed(`"${check[name]}" does not change the number by one.`);
      details.push(`"${check[name]}" ${wording}`);
    }
    if (check.reset) {
      // Moves the number away from zero first, so the reset can be seen
      const label = check.increment ?? check.decrement;
      for (let press = 0; press < 2; press++) {
        const button = await findByLabel(page, ['button', 'link'], label);
        await button.click({ timeout: 5000 });
      }
      await page.waitForTimeout(pause);
      const { problem, changed } = await pressAndCompare(
        page,
        check.reset,
        (before, after) => before !== 0 && after === 0,
      );
      if (problem) return problem;
      if (!changed) return failed(`"${check.reset}" does not set the number to zero.`);
      details.push(`"${check.reset}" sets it to zero`);
    }
    return passed(`${details.join(', ')}.`);
  },

  async form(page, check) {
    const submit = await findByLabel(page, ['button'], check.submit);
    if (!submit) return failed(`No button named "${check.submit}" was found.`);
    if ((await visibleText(page)).includes(simple(check.expect))) {
      return unavailable('The expected text was already visible before the form was sent.');
    }
    const form = page.locator('form').filter({ has: submit }).first();
    const area = (await form.count()) ? form : page.locator('body');
    if (await area.locator('input[type=password], input[autocomplete^=cc-]').count()) {
      return unavailable('Forms that ask for passwords or payment details are not tested.');
    }
    const fields = await area.locator('input:visible, textarea:visible, select:visible').all();
    const values = {
      email: 'buildproof.test@example.com',
      tel: '5550100',
      number: '1',
      url: 'https://example.com',
      date: '2030-01-15',
      text: sample,
      search: sample,
      textarea: sample,
    };
    for (const field of fields.slice(0, 15)) {
      const type = await field.evaluate((element) =>
        element.tagName === 'INPUT' ? element.type : element.tagName.toLowerCase(),
      );
      if (type === 'checkbox' || type === 'radio') await field.check({ timeout: 3000 });
      else if (type === 'select') await field.selectOption({ index: 1 }).catch(() => {});
      else if (values[type]) await field.fill(values[type], { timeout: 3000 });
    }
    await submit.click({ timeout: 5000 });
    return (await waitForText(page, check.expect))
      ? passed(`Sending the form with test data shows "${check.expect}".`)
      : failed(`"${check.expect}" did not appear after sending the form with test data.`);
  },

  async navigation(page, check) {
    const link = await findByLabel(page, ['link', 'button', 'tab', 'menuitem'], check.link);
    if (!link) return failed(`No link named "${check.link}" was found.`);
    const already = (await visibleText(page)).includes(simple(check.expect));
    const address = page.url();
    await link.click({ timeout: 5000 });
    if (!(await waitForText(page, check.expect))) {
      return failed(`"${check.expect}" did not appear after opening "${check.link}".`);
    }
    if (already && page.url().split('#')[0] === address.split('#')[0]) {
      return unavailable('The expected text was already visible, so the link proves nothing.');
    }
    return passed(`Opening "${check.link}" shows "${check.expect}".`);
  },

  async input(page, check) {
    const fields = await page
      .locator(
        'input:visible:is(:not([type]), [type=text], [type=search]):enabled, textarea:visible:enabled',
      )
      .all();
    if (!fields.length) return failed('No text field was found.');
    // The button may belong to any of them
    for (const item of fields.slice(0, check.button ? 10 : 1)) {
      await item.fill(sample, { timeout: 5000 });
    }
    const [field] = fields;
    if (!check.button) {
      return (await field.inputValue()) === sample
        ? passed('The text field accepts input.')
        : failed('The text field does not keep what is typed.');
    }
    const button = await findByLabel(page, ['button'], check.button);
    if (!button) return failed(`No button named "${check.button}" was found.`);
    await button.click({ timeout: 5000 });
    return (await waitForText(page, sample))
      ? passed(`Text typed before pressing "${check.button}" appears on the page.`)
      : failed(`Text typed before pressing "${check.button}" does not appear on the page.`);
  },

  async responsive(page) {
    await page.setViewportSize({ width: 390, height: 844 });
    await page.waitForTimeout(pause);
    const { content, screen } = await page.evaluate(() => ({
      content: document.documentElement.scrollWidth,
      screen: window.innerWidth,
    }));
    return content <= Math.max(screen, 390) + 4 && screen <= 394
      ? passed('The page fits a 390-pixel phone screen without sideways scrolling.')
      : failed(`The page is ${content} pixels wide on a 390-pixel phone screen.`);
  },
};

async function protect(context, { guard, address, allowForm }) {
  const verified = new Map();
  const isPublic = (url) => {
    if (!verified.has(url.hostname)) {
      const answer = guard.resolvePublic(url).then(
        () => true,
        () => false,
      );
      verified.set(url.hostname, answer);
    }
    return verified.get(url.hostname);
  };
  await context.route('**/*', async (route) => {
    const request = route.request();
    try {
      const url = guard.checkUrl(request.url());
      const writes = !['GET', 'HEAD', 'OPTIONS'].includes(request.method());
      const sameSite = url.host === new URL(address).host;
      const allowed = (!writes || (allowForm && sameSite)) && (await isPublic(url));
      await (allowed ? route.continue() : route.abort('blockedbyclient'));
    } catch {
      await route.abort('blockedbyclient').catch(() => {});
    }
  });
  await context.routeWebSocket('**/*', (socket) => socket.close());
}

async function runCheck(browser, { guard, address, check }) {
  const context = await browser.newContext({
    viewport: { width: 1280, height: 800 },
    acceptDownloads: false,
    serviceWorkers: 'block',
  });
  try {
    context.setDefaultTimeout(8000);
    guard.checkUrl(address);
    await protect(context, { guard, address, allowForm: check.kind === 'form' });
    const page = await context.newPage();
    page.on('dialog', (dialog) => dialog.dismiss().catch(() => {}));
    const response = await page.goto(address, { waitUntil: 'load', timeout: 20_000 });
    if (!response || response.status() >= 400) {
      return unavailable('The page could not be opened in the browser.');
    }
    await page.waitForTimeout(pause);
    return await templates[check.kind](page, check);
  } catch (error) {
    return error instanceof BlockedAddress
      ? failed(error.message)
      : unavailable('The interaction could not be finished, so it proves nothing.');
  } finally {
    await context.close().catch(() => {});
  }
}

// Runs fixed, harmless interactions. Nothing written by a user is ever executed
export function runBrowserChecks({ runner, guard, address, checks }) {
  return runner.use(async (browser) => {
    const results = [];
    for (const check of checks) results.push(await runCheck(browser, { guard, address, check }));
    return results;
  });
}
