import * as cheerio from 'cheerio';
import { BlockedAddress } from './safeFetch.js';

const selectors = {
  heading: 'h1, h2, h3, [role=heading]',
  form: 'form',
  input: 'input:not([type=hidden]), textarea, select',
  button: 'button, [role=button], input[type=submit], input[type=button]',
  link: 'a[href]',
  image: 'img, svg, picture',
  navigation: 'nav, [role=navigation]',
  table: 'table',
};

const normalize = (text) => text.replace(/\s+/g, ' ').trim();
const contains = (text, wanted) =>
  normalize(text).toLowerCase().includes(normalize(wanted).toLowerCase());

// Loads a page and records plain facts about it
export async function inspectWebsite(address, safeFetch) {
  let response;
  try {
    response = await safeFetch(address);
  } catch (error) {
    if (error instanceof BlockedAddress) return { status: 'blocked', problem: error.message };
    const missing = error.code === 'ENOTFOUND';
    return {
      status: 'unreachable',
      problem: missing ? 'The address does not exist.' : 'The website did not answer.',
      missing,
    };
  }
  const facts = {
    status: 'loaded',
    httpStatus: response.status,
    finalUrl: response.url,
    redirects: response.redirects,
    ms: response.ms,
    truncated: response.truncated,
    contentType: response.contentType.split(';')[0],
  };
  const isHtml = /html/i.test(response.contentType) || /^\s*<(!doctype|html)/i.test(response.body);
  if (!isHtml) {
    return { ...facts, title: null, text: response.body.slice(0, 20_000), counts: {} };
  }

  const $ = cheerio.load(response.body);
  const labels = (selector, limit) =>
    $(selector)
      .map((_, element) => normalize($(element).text() || $(element).attr('value') || ''))
      .get()
      .filter(Boolean)
      .slice(0, limit);
  const counts = Object.fromEntries(
    Object.entries(selectors).map(([name, selector]) => [name, $(selector).length]),
  );
  const scripts = $('script').length;
  const buttons = labels(selectors.button, 30);
  const links = labels(selectors.link, 50);
  const title = normalize($('title').first().text()).slice(0, 200) || null;
  $('script, style, noscript, template').remove();
  const text = normalize($('body').text());
  return {
    ...facts,
    title,
    text: text.slice(0, 20_000),
    counts,
    buttons,
    links,
    // Pages built by scripts look empty until a browser runs them
    needsBrowser: scripts > 0 && text.length < 200,
  };
}

const passed = (detail) => ({ result: 'passed', detail });
const failed = (detail) => ({ result: 'failed', detail });
const unavailable = (detail) => ({ result: 'unavailable', detail });

export function checkPage(check, page) {
  if (page.status === 'blocked') return failed(page.problem);
  if (check.kind === 'website_reachable') {
    if (page.status !== 'loaded') {
      return page.missing ? failed(page.problem) : unavailable(page.problem);
    }
    if (page.httpStatus >= 500 || page.httpStatus === 429) {
      return unavailable(`The website answered ${page.httpStatus}.`);
    }
    return page.httpStatus < 400
      ? passed(`The website answered ${page.httpStatus}.`)
      : failed(`The website answered ${page.httpStatus}.`);
  }
  if (page.status !== 'loaded' || page.httpStatus >= 400) {
    return unavailable('The page could not be loaded, so its content was not checked.');
  }
  const absent = (what) =>
    page.needsBrowser || page.truncated
      ? unavailable(`${what} was not in the page source, which is built by scripts or too long.`)
      : failed(`${what} was not found on the page.`);

  if (check.kind === 'website_text') {
    return contains(page.text, check.text) || contains(page.title ?? '', check.text)
      ? passed(`The page contains "${check.text}".`)
      : absent(`"${check.text}"`);
  }
  const count = page.counts[check.element] ?? 0;
  if (!check.text) {
    return count > 0
      ? passed(`The page has ${count} of this kind: ${check.element}.`)
      : absent(`An element of the kind "${check.element}"`);
  }
  const labels = { button: page.buttons, link: page.links }[check.element];
  const found = labels
    ? labels.some((label) => contains(label, check.text))
    : count > 0 && contains(page.text, check.text);
  return found
    ? passed(`The page has the ${check.element} "${check.text}".`)
    : absent(`The ${check.element} "${check.text}"`);
}
