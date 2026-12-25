'use strict';

// Reserve one cell for the rail and one physical guard cell so the rail never
// prints in the terminal's bottom-right cell and scrolls the viewport.
function safeWidth(columns) { return Math.max(0, (columns || 0) - 2); }

function page(rows, height, offset) {
  const body = Math.max(0, height - 1);
  const max = Math.max(0, rows.length - body);
  const at = Math.max(0, Math.min(max, offset));
  return {at, max, body, rows: rows.slice(at, at + body)};
}

function rail(position, total, height) {
  if (height <= 0) return () => false;
  if (total <= height) return () => true;
  const first = Math.floor(position * height / total);
  const last = Math.max(first + 1, Math.ceil((position + height) * height / total));
  return row => row >= first && row < last;
}

module.exports = {page, rail, safeWidth};
