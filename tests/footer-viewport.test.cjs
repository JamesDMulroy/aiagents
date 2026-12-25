'use strict';
const {test} = require('node:test');
const assert = require('node:assert/strict');
const {page, rail, safeWidth} = require('../src/footer-viewport.cjs');

test('footer starts at its first row and pages through every row', () => {
  const rows = Array.from({length: 31}, (_, i) => `row ${i}`);
  assert.deepEqual(page(rows, 6, 0).rows, rows.slice(0, 5));
  assert.deepEqual(page(rows, 6, 5).rows, rows.slice(5, 10));
  assert.deepEqual(page(rows, 6, 100).rows, rows.slice(26));
});

test('footer rail marks top and bottom correctly', () => {
  assert.equal(rail(0, 31, 5)(0), true);
  assert.equal(rail(26, 31, 5)(4), true);
  assert.equal(rail(0, 3, 5)(2), true);
});

test('footer rail stays clear of the physical last column', () => {
  for (const columns of [40, 80, 198])
    assert.equal(safeWidth(columns) + 1, columns - 1);
});

test('no drawable body or rail when the physical pane has at most two columns', () => {
  assert.equal(safeWidth(1), 0);
  assert.equal(safeWidth(2), 0);
  assert.equal(safeWidth(3), 1);
});
