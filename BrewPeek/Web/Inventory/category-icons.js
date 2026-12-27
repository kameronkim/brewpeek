// Original 24-unit glyphs. Each pair contains an outline and a solid accent.
const categoryIcons = new Map([
  ['AI', ['M10 3Q11 12 19 13Q11 14 10 22Q9 14 1 13Q9 12 10 3Z', 'M19 1L20.4 4.6L24 6L20.4 7.4L19 11L17.6 7.4L14 6L17.6 4.6Z']],
  ['Font', ['M2 19L9 3L16 19M5 13H13M2 19H6M12 19H16', 'M16 6H23V8H16ZM18.5 7H20.5V15H18.5Z']],
  ['CLI', ['M2 4H22V20H2Z M6 9l3 3-3 3m6 0h5', 'M2 4h20v3H2z']],
  ['Development', ['M7 6l-5 6 5 6M17 6l5 6-5 6M14 3l-4 18', 'M13 3h2l-4 18H9z']],
  ['Version Control', ['M6 7v10M6 15c0-6 12-1 12-8M3.5 4.5a2.5 2.5 0 1 0 5 0 2.5 2.5 0 1 0-5 0M3.5 19.5a2.5 2.5 0 1 0 5 0 2.5 2.5 0 1 0-5 0', 'M15 2h6v6h-6z']],
  ['Runtime', ['M12 2l9 5v10l-9 5-9-5V7z', 'M10 7.6l6.8 4.4-6.8 4.4Z']],
  ['Build', ['M3 12l9 5 9-5M3 17l9 5 9-5', 'M1.5 7l10.5-5.8L22.5 7 12 12.8z']],
  ['Library', ['M3 4h4v16H3zM7 7h4v13H7zM3 16h8', 'M12.5 4l4.6-1.2 4.5 16.6-4.6 1.2z']],
  ['Database', ['M3.5 6v12c0 4.6 17 4.6 17 0V6M3.5 12c0 4.6 17 4.6 17 0M3.5 6c0 4.6 17 4.6 17 0S3.5 1.4 3.5 6Z', 'M4 6C4 2 20 2 20 6S4 10 4 6']],
  ['Network', ['M2 12a10 10 0 1 0 20 0 10 10 0 1 0-20 0M2 12h20M12 2c-6 5-6 15 0 20 6-5 6-15 0-20', 'M14 9.8h4.4v4.4H14z']],
  ['Media', ['M6 3h16v14H6zM2 7v14h16', 'M12 6.4l5.6 3.6-5.6 3.6Z']],
  ['Utility', ['M2 7h20M2 17h20', 'M5 4h6v6H5zM13 14h6v6h-6z']],
  ['Productivity', ['M19 12v9H3V5h11M7 11l4 4L22 4', 'M3 3h5v4H3z']],
  ['Other', ['M3 7l9-5 9 5v10l-9 5-9-5zM3 7l9 5 9-5M12 12v10', 'M7 4.8l3-1.6 9.1 5V13l-3 1.6V9.8z']],
  ['Security', ['M12 2l8 3v6c0 5-4 9-8 11-4-2-8-6-8-11V5z', 'M10.6 12a2.4 2.4 0 1 1 2.8 0l.6 4h-4z']],
  ['Compression', ['M4 3h16v18H4zM10 14h4v4h-4z', 'M10 3h3v3h-3zM13 6h3v3h-3zM10 9h3v3h-3z']],
  ['Graphics & Design', ['M4 17L17 4l3 3-13 13-4 1zM14 7l3 3', 'M3 2l1.5 3L8 6.5 4.5 8 3 11 2 8 0 6.5 2 5z']],
  ['Health & Fitness', ['M3 9C2 3 9 1 12 6c4-6 11-2 9 4M4 15l8 7 7-7', 'M1 11h6l2-5 4 8 2-3h8v2h-7l-3 5-4-8-1 3H1z']],
  ['Social Networking', ['M3 4h18v13H10l-5 4v-4H3z', 'M6 9h3v3H6zm5 0h3v3h-3zm5 0h3v3h-3z']],
  ['Games', ['M8 6h8q4 0 5 6l1 6q-1 4-6-2H8q-5 6-6 2l1-6q1-6 5-6zM6 11h4M8 9v4', 'M14 11h2v2h-2zM17 9h2v2h-2z']],
  ['Books', ['M12 6Q8 3 2 4v14q6-1 10 2 4-3 10-2V4Q16 3 12 6v14', 'M16 4h3v8l-1.5-1.5L16 12z']],
  ['Business', ['M2 7h20v13H2zM9 7V4h6v3M2 12h20', 'M10 10h4v5h-4z']],
  ['Education', ['M6 13v5l6 3 6-3v-5M21 9v8', 'M1 8l11-6 11 6-11 6z']],
  ['Entertainment', ['M2 3h20v18H2zM6 3v18M18 3v18M2 9h4m12 0h4M2 15h4m12 0h4', 'M10 8l6 4-6 4z']],
  ['Finance', ['M2 20h20M4 15V9m5 6V6m5 9v-4m5 4V3', 'M3 10h2v6H3zM18 3h2v13h-2z']],
  ['Lifestyle', ['M2 11L12 2l10 9M5 9v12h14V9', 'M10 13h4v8h-4z']],
  ['Medical', ['M3 3h18v18H3z', 'M10 6h4v4h4v4h-4v4h-4v-4H6v-4h4z']],
  ['News', ['M3 4h16v15q0 2 2 2H5q-2 0-2-2zM21 21q1 0 1-2V8M6 16h10M13 8h3m-3 4h3', 'M6 7h5v6H6z']],
  ['Reference', ['M4 4h10v16H4zM7 8h4M7 12h3', 'M16 3h4v18l-2-2-2 2z']],
  ['Sports', ['M2 12a10 10 0 1 0 20 0 10 10 0 1 0-20 0M2 12h20M12 2v20M5 5q8 7 0 14M19 5q-8 7 0 14', 'M10 10h4v4h-4z']],
  ['Travel', ['M4 6h16v14H4zM9 6V3h6v3M7 20v2m10-2v2', 'M8 6h2v14H8zM14 6h2v14h-2z']],
  ['Weather', ['M10 10a5 5 0 1 1 7 6M15 1v2M4 11h2M7 3l2 2M21 5l2-2', 'M5 21a4 4 0 1 1 1-8 5 5 0 0 1 9 2 3 3 0 1 1 1 6z']],
]);

function packageSymbol(p) {
  const type = p.type === 'cask' ? 'Cask' : 'Formula';
  const category = categoryIcons.has(p.category) ? p.category : 'Other';
  const [outline, accent] = categoryIcons.get(category);
  const label = esc(type + ' · ' + category);
  return `<svg class="package-symbol" viewBox="0 0 24 24" role="img" aria-label="${label}">
    <title>${label}</title><path d="${outline}"/><path fill="currentColor" stroke="none" d="${accent}"/></svg>`;
}
