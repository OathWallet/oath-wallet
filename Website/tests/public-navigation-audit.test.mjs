import test from 'node:test';
import assert from 'node:assert/strict';
import {verifyPublicNavigation} from '../scripts/public-navigation-audit.mjs';

const archive = 'https://articles.oathwallet.org/';
test('navigation audit permits archive bindings while still rejecting broken navigation', () => {
  const bindings = '<a href="{{ featured.href }}">Featured</a><a href="{{ a.href }}">Article</a>';
  const valid = '<a href="https://articles.oathwallet.org/guide">Guide</a><a href="#section">Section</a>';
  assert.doesNotThrow(() => verifyPublicNavigation(bindings + valid, archive));
  for (const href of ['/guide', '../guide', 'guide', '{{ unknown.href }}',
    'https://articles.oathwallet.org/%7B%7B%20featured.href%20%7D%7D']) {
    assert.throws(() => verifyPublicNavigation(bindings + `<a href="${href}">Broken</a>`, archive), href);
  }
  for (const url of ['https://help.oathwallet.org/', 'https://news.oathwallet.org/']) {
    assert.doesNotThrow(() => verifyPublicNavigation(valid, url));
    assert.throws(() => verifyPublicNavigation(bindings, url), url);
  }
});
