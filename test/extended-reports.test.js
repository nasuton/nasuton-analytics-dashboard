import { test } from 'node:test';
import assert from 'node:assert/strict';
import { validateRows, pageViewComparison } from '../js/model.js';
import { dataConfig } from '../js/config.js';
import { buildApiUrl, loadMonthDetails, clearDataCache } from '../js/data-source.js';

const month = '2026-08';
const article = { MonthYear: month, Rank: 1, PageTitle: null, PageURL: 'https://nasuton.net/blog/test/', PageViews: 100, PreviousMonthPageViews: 50 };
const search = { MonthYear: month, SiteURL: dataConfig.search.siteURL, SearchType: 'web', QueryText: 'ナストン', Clicks: 3, Impressions: 20, CTR: 0.15, AveragePosition: 1.5 };
const fixtures = {
  device: { MonthYear: month, DeviceCategory: 'mobile', ActiveUsers: 10, Sessions: null, ScreenPageViews: 0 },
  browser: { MonthYear: month, Browser: 'Chrome', ActiveUsers: 10, Sessions: 12, ScreenPageViews: null },
  os: { MonthYear: month, OperatingSystem: 'Android', ActiveUsers: 10, Sessions: null, ScreenPageViews: null },
  traffic: { MonthYear: month, SessionSource: 'google', SessionMedium: 'organic', Sessions: 12, ActiveUsers: null },
  article, search,
};
test('追加6種類の応答はNULLと0を区別し、欠落項目・負数・重複を拒否', () => {
  for (const [kind, row] of Object.entries(fixtures)) {
    assert.deepEqual(validateRows(kind, [row]), [row]);
    assert.throws(() => validateRows(kind, [row, row]));
    assert.throws(() => validateRows(kind, [{ ...row, MonthYear: '2026-13' }]));
    const countField = kind === 'article' ? 'PageViews' : kind === 'traffic' ? 'Sessions' : kind === 'search' ? 'Clicks' : 'ActiveUsers';
    for (const value of [-1, '10', Number.MAX_SAFE_INTEGER + 1, undefined]) {
      assert.throws(() => validateRows(kind, [{ ...row, [countField]: value }]));
    }
  }
  assert.throws(() => validateRows('device', [{ ...fixtures.device, Sessions: undefined }]));
  assert.throws(() => validateRows('article', [{ ...article, Rank: 0 }]));
  assert.throws(() => validateRows('article', [article, { ...article, PageURL: 'https://example.com/' }]));
  assert.equal(validateRows('traffic', [fixtures.traffic, { ...fixtures.traffic, SessionMedium: 'referral' }]).length, 2);
});
test('記事PVの前月未取得・0PV・増減を区別', () => {
  assert.deepEqual(pageViewComparison(article), { change: 50, percent: 100 });
  assert.deepEqual(pageViewComparison({ ...article, PageViews: 0 }), { change: -50, percent: -100 });
  assert.deepEqual(pageViewComparison({ ...article, PreviousMonthPageViews: 100 }), { change: 0, percent: 0 });
  assert.deepEqual(pageViewComparison({ ...article, PreviousMonthPageViews: 0 }), { change: 100, percent: null });
  assert.deepEqual(pageViewComparison({ ...article, PreviousMonthPageViews: null }), { change: null, percent: null });
});
test('検索のCTR・平均順位・クリック数の整合性を検証', () => {
  validateRows('search', [{ ...search, Clicks: 0, Impressions: 0, CTR: null, AveragePosition: null }]);
  for (const changes of [{ CTR: 15 }, { CTR: 0.3 }, { Clicks: 21 }, { SearchType: 'discover' }, { AveragePosition: 0.5 },
    { Impressions: 0, Clicks: 0, CTR: 0, AveragePosition: null }, { AveragePosition: null }]) {
    assert.throws(() => validateRows('search', [{ ...search, ...changes }]));
  }
});
test('追加APIの月別取得、サイト条件・キャッシュ分離、応答範囲の検証', async t => {
  const originalFetch = globalThis.fetch, originalSearch = { ...dataConfig.search };
  dataConfig.auth.encryptedBearerToken = 'encrypted-token';
  t.after(() => { globalThis.fetch = originalFetch; Object.assign(dataConfig.search, originalSearch); dataConfig.auth.encryptedBearerToken = ''; clearDataCache(); });
  clearDataCache();
  const calls = [];
  globalThis.fetch = async url => {
    calls.push(url);
    const path = new URL(url).pathname;
    const kind = Object.keys(fixtures).find(key => new URL(dataConfig.api[key]).pathname === path);
    return Response.json(kind ? [fixtures[kind]] : []);
  };
  const url = new URL(buildApiUrl('search', month));
  assert.equal(url.searchParams.get('siteURL'), search.SiteURL);
  assert.equal(url.searchParams.get('searchType'), 'web');
  assert.equal(url.searchParams.get('endDate'), '2026-08-31');
  const now = new Date('2026-08-20T00:00:00Z');
  const result = await loadMonthDetails(month, now);
  assert.deepEqual(result.errors, {});
  for (const [kind, row] of Object.entries(fixtures)) assert.deepEqual(result.data[kind], [row]);
  assert.equal(calls.length, 10);
  await loadMonthDetails(month, now);
  assert.equal(calls.length, 10);

  dataConfig.search.siteURL = 'sc-domain:nasuton.net';
  const otherSite = await loadMonthDetails(month, now);
  assert.equal(calls.length, 11);
  assert.match(otherSite.errors.search, /指定サイト/);
  assert.deepEqual(otherSite.data.search, []);
  globalThis.fetch = async url => {
    calls.push(url);
    return Response.json([{ ...search, SiteURL: dataConfig.search.siteURL, SearchType: dataConfig.search.searchType }]);
  };
  assert.deepEqual((await loadMonthDetails(month, now)).errors, {});
  assert.equal(calls.length, 12);
  dataConfig.search.searchType = 'image';
  assert.deepEqual((await loadMonthDetails(month, now)).errors, {});
  assert.equal(calls.length, 13);
});
