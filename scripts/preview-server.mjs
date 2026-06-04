// Tiny static server for the data-model diagram artifact.
// Serves docs/data-model-diagrams.html for any request, re-reading from disk
// each time so a rebuild (node scripts/build-diagrams.mjs) shows on refresh.
//   Started via .claude/launch.json -> Claude Desktop preview pane.
import { createServer } from 'node:http';
import { readFile } from 'node:fs/promises';

const FILE = process.argv[2] || 'docs/data-model-diagrams.html';
const PORT = process.argv[3] || process.env.PORT || 4173;

createServer(async (req, res) => {
  try {
    const html = await readFile(FILE);
    res.writeHead(200, { 'content-type': 'text/html; charset=utf-8', 'cache-control': 'no-store' });
    res.end(html);
  } catch (e) {
    res.writeHead(500, { 'content-type': 'text/plain; charset=utf-8' });
    res.end('Diagram file not built yet. Run: node scripts/build-diagrams.mjs\n\n' + e.message);
  }
}).listen(PORT, () => console.log(`Diagram preview on http://localhost:${PORT}`));
